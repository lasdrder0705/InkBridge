import Foundation
import InkBridgeKit
import PencilKit

/// 坐标系的落点取自当前图层里的两支原生箭头，不能沿用模型生成时的屏幕矩形。
struct LiveVoicePlot {
    let id: String
    let bounds: CGRect
    let clip: CGRect
    let pageIndex: Int?
    var info: RealtimePlotDescription?

    static func id(of stroke: PKStroke) -> String {
        "G\(Int64((stroke.path.creationDate.timeIntervalSinceReferenceDate * 1000).rounded()))"
    }

    func promptEntry(in viewport: CGRect) -> [String: Any] {
        var entry: [String: Any] = [
            "id": id, "bbox_1000": SpatialLayoutSceneSummary.bbox1000(for: bounds, in: viewport)
        ]
        if let pageIndex { entry["page"] = pageIndex + 1 }
        if let info {
            entry["kind"] = info.name
            entry["equation"] = info.equation
        }
        return entry
    }

    static func read(_ strokes: [PKStroke], toViewport: CGAffineTransform, clip: CGRect,
                     pageIndex: Int? = nil) -> [Self] {
        guard !clip.isEmpty, strokes.count >= 2 else { return [] }
        func arrow(_ stroke: PKStroke) -> (CGPoint, CGPoint)? {
            let path = stroke.path
            guard (15...4096).contains(path.count), stroke.mask == nil,
                  path[0].location == path[1].location, path[1].location == path[2].location,
                  case .arrow(let start, let end, _) = ShapeGeometry.shape(of: stroke) else { return nil }
            return (start.applying(toViewport), end.applying(toViewport))
        }

        var plots: [Self] = []
        for i in strokes.indices.dropLast().reversed() {
            // draw_axes_plot 的前两笔是相交的横纵轴，依次从左至右、从下至上。
            guard let (left, right) = arrow(strokes[i]),
                  right.x - left.x >= 20, abs(left.y - right.y) < 1,
                  let (bottom, top) = arrow(strokes[i + 1]),
                  bottom.y - top.y >= 20, abs(top.x - bottom.x) < 1,
                  (left.x - 1...right.x + 1).contains(bottom.x),
                  (top.y - 1...bottom.y + 1).contains(left.y) else { continue }
            let rect = CGRect(x: left.x, y: top.y, width: right.x - left.x, height: bottom.y - top.y)
            guard rect.intersects(clip) else { continue }
            plots.append(Self(id: id(of: strokes[i]), bounds: rect, clip: clip, pageIndex: pageIndex))
            if plots.count == 12 { break }
        }
        return plots
    }

    /// 先按行、再按横坐标排列，允许同一排图的高度略有差异。
    static func readingOrder(_ plots: [Self]) -> [Self] {
        var remaining = plots.sorted { $0.bounds.minY < $1.bounds.minY }
        var sorted: [Self] = []
        while let first = remaining.first {
            let next = remaining.prefix { $0.bounds.minY < first.bounds.midY }
            sorted += next.sorted { $0.bounds.midX < $1.bounds.midX }
            remaining.removeFirst(next.count)
        }
        return sorted
    }
}

/// 只记住本会话最近的作图参数与图注笔画。用创建时间关联，移动、缩放、撤销后仍以画布实物为准。
struct LiveVoicePlotInkIndex {
    private var plots: [String: RealtimePlotDescription] = [:]
    private struct Revision {
        let key: String
        let dates: Set<Date>
    }
    private var revisions: [Revision] = []

    func description(for id: String) -> RealtimePlotDescription? { plots[id] }

    mutating func register(_ strokes: [PKStroke], plot: DrawAxesPlotCommand?, captions: [String: Range<Int>]) {
        if let plot, let axis = strokes.first {
            plots[LiveVoicePlot.id(of: axis)] = RealtimePlotDescription(command: plot)
            if plots.count > 64, let oldest = plots.keys.min() { plots[oldest] = nil }
        }
        for (key, range) in captions where !range.isEmpty && range.upperBound <= strokes.count {
            revisions.append(Revision(key: key, dates: Set(strokes[range].map(\.path.creationDate))))
        }
        if revisions.count > 96 { revisions.removeFirst(revisions.count - 96) }
    }

    /// 只有新图注实际到达落盘队列，才替换同一图、同一侧的旧图注。普通笔画及坐标轴永不按区域擦除。
    func captionUpdate(_ incoming: [PKStroke]) -> (adding: [PKStroke], removing: Set<Date>) {
        guard !revisions.isEmpty else { return (incoming, []) }
        let dates = Set(incoming.map(\.path.creationDate))
        var replaced: Set<String> = []
        var removing: Set<Date> = []
        for revision in revisions.reversed() {
            if replaced.contains(revision.key) {
                removing.formUnion(revision.dates)
            } else if !revision.dates.isDisjoint(with: dates) {
                replaced.insert(revision.key)
            }
        }
        guard !removing.isEmpty else { return (incoming, []) }
        return (incoming.filter { !removing.contains($0.path.creationDate) }, removing)
    }
}

extension LiveVoicePlot {
    struct Caption {
        let plot: LiveVoicePlot
        let above: Bool
        let text: String
        var key: String { plot.id + (above ? ":above" : ":below") }
    }

    /// 有 ID 时严格按 ID 寻址。兼容旧模型的一条多行输出、逐图多次调用和只给大致落点的输出。
    static func captions(for command: WriteInkCommand, utterance: String, intent: PlotCaptionIntent,
                         plots: [Self], viewport: CGRect, placed: Set<String>) -> [Caption]? {
        let lines = command.text.replacingOccurrences(of: #"\\n(?![a-zA-Z])"#, with: "\n", options: .regularExpression)
            .split(whereSeparator: { $0.isNewline || $0 == "；" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let isEquation = command.text.contains("=") || command.text.contains("＝") || command.text.contains("frac")
        let isTitle = !isEquation && !lines.isEmpty && (intent.wantsTitle ||
            ["椭圆", "双曲线", "抛物线"].contains(lines[0]))
        let above = (intent.above && !intent.below) || (isTitle && (!intent.below || intent.above))
        func key(_ p: Self) -> String { p.id + (above ? ":above" : ":below") }
        let target = command.targetPlotID
        let all = target == "all"
        if let target, !all {
            guard let matched = plots.first(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame }),
                  lines.count == 1 else { return nil }
            if placed.contains(key(matched)) { return [] }
            return [Caption(plot: matched, above: above, text: lines[0])]
        }
        let available = plots.filter { !placed.contains(key($0)) }
        if available.isEmpty { return [] }

        // 只在要求逐图补原解析式时使用作图参数。用户指定的新式子和模型单独给的图 ID 优先。
        if all || (intent.canFillFromPlots && !isTitle && lines.count <= 1) {
            let exact = available.compactMap { plot -> Caption? in
                guard let text = plot.info?.equation else { return nil }
                return Caption(plot: plot, above: above, text: text)
            }
            if exact.count == available.count { return exact }
            if all && lines.isEmpty { return nil }
        }

        guard !lines.isEmpty, lines.count <= available.count else { return nil }
        var remaining = available
        var captions: [Caption] = []
        for line in lines {
            let reference = (intent.wantsEach || lines.count > 1) ? line : utterance + " " + line
            let named = remaining.filter { plot in
                guard let name = plot.info?.name, name != "坐标系", name != "函数" else { return false }
                return name == "圆" ? reference.contains("圆") && !reference.contains("椭圆") : reference.contains(name)
            }
            var chosen: Self?
            if named.count == 1 {
                chosen = named[0]
            } else if lines.count == 1 && !intent.wantsEach {
                if ["最左", "左边", "左侧", "第一个", "第一幅"].contains(where: reference.contains) { chosen = plots.first }
                if ["最右", "右边", "右侧"].contains(where: reference.contains) { chosen = plots.last }
                if reference.contains("中间") { chosen = plots[plots.count / 2] }
                if plots.count >= 2 && (reference.contains("第二个") || reference.contains("第二幅")) { chosen = plots[1] }
                if plots.count >= 3 && (reference.contains("第三个") || reference.contains("第三幅")) { chosen = plots[2] }
            }
            if chosen == nil, lines.count == 1, let point = command.anchor?.toPoint(in: viewport) {
                func distance(_ plot: Self) -> CGFloat {
                    let dx = max(0, abs(point.x - plot.bounds.midX) - plot.bounds.width / 2)
                    return hypot(dx, point.y - (above ? plot.bounds.minY : plot.bounds.maxY))
                }
                chosen = remaining.min { distance($0) < distance($1) }
            }
            if chosen == nil, lines.count == 1, !intent.wantsEach, !intent.correctingFraction, plots.count > 1 {
                return nil // 单图指代不清，不默认选最左边。
            }
            guard let plot = chosen ?? remaining.first else { return nil }
            if placed.contains(key(plot)) { continue }
            captions.append(Caption(plot: plot, above: above, text: line))
            remaining.removeAll { $0.id == plot.id }
        }
        return captions
    }
}
