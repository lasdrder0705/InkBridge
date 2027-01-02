import CoreGraphics
import InkBridgeKit

/// 原题保留完整几何，入场进度由播放时钟提供。不能沿用备图完成时缓存的终点。
enum LessonVectorBoardGeometry {
    /// 将题图上独立的坐标文字交给同一套实测排版。原始图元仍用于保存、取景和命中测试。
    static func arrangingCoordinates(in input: LessonPresentationSnapshot) -> LessonPresentationSnapshot {
        let snapshot = LessonDiagramMark.preparing(input)
        guard snapshot.photoLayout == .vectorBoard else { return snapshot }
        var tags: [LessonActiveSyncVisual] = []
        var moved = Set<String>()
        for obj in snapshot.visibleObjects where obj.kind == .text && obj.visibleFraction > 0 &&
            obj.status != .erased && obj.status != .rejected {
            guard let p = obj.geometry.points.first, p.isFinite, let text = obj.geometry.text,
                  text.hasPrefix("(") || text.hasPrefix("（"), text.hasSuffix(")") || text.hasSuffix("）"),
                  text.contains(",") || text.contains("，"), text.contains(where: \.isNumber) else { continue }
            moved.insert(obj.objectID)
            tags.append(.init(
                id: "coordinate_" + obj.objectID, beatID: 0, stepIndex: obj.stepIndex, op: .badgeTag, zone: .zoneVisual,
                colorRole: .focus, progress: obj.visibleFraction, opacity: obj.style.opacity, points: [p], contentText: text
            ))
        }
        guard !tags.isEmpty else { return snapshot }
        var result = snapshot
        result.visibleObjects.removeAll { moved.contains($0.objectID) }
        result.activeSyncVisuals.append(contentsOf: tags)
        return result
    }

    /// 模型与几何索引用 F1、F2 作标识，板图用题干中的数学下标。
    static func vertexTitle(_ name: String) -> String {
        if (2...3).contains(name.count), let initial = name.first, initial.isASCII, initial.isUppercase,
           name.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
            return LessonMathTextFormatter.formatPlainMath("\(initial)_\(name.dropFirst())")
        }
        return LessonMathTextFormatter.formatPlainMath(name)
    }

    static func polylines(for object: LessonObject) -> [[CGPoint]] {
        var stroke = object
        if stroke.kind == .line || stroke.kind == .arrow, stroke.geometry.points.count >= 2 {
            let start = stroke.geometry.points[0], end = stroke.geometry.points[1]
            let t = min(1, max(0, stroke.visibleFraction))
            stroke.geometry.currentEnd = LessonPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
        } else if stroke.kind == .poly {
            stroke.geometry.isClosed = true
        }
        return LessonSavePayloadBuilder.samplePolylines(for: stroke)
    }

    /// 完整图形和指向它的整圈高亮使用同一椭圆。两者都从当前画板上读取圆心和半轴。
    static func completedEllipse(_ object: LessonObject) -> LessonRect? {
        guard object.kind == .ring, object.visibleFraction >= 1,
              object.status != .erased, object.status != .rejected,
              let center = object.geometry.points.first, center.isFinite,
              let rx = object.geometry.rx, let ry = object.geometry.ry,
              rx > 0, ry > 0, rx.isFinite, ry.isFinite else { return nil }
        return LessonRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
    }

    static func targetEllipse(_ visual: LessonActiveSyncVisual, in objects: [LessonObject]) -> LessonRect? {
        guard let target = visual.targetText, target.hasPrefix("#"), visual.points.count >= 5,
              let first = visual.points.first, let last = visual.points.last, first.distance(to: last) < 0.001 else { return nil }
        let id = target.dropFirst()
        guard let named = objects.first(where: { $0.objectID == id }) else { return nil }
        return completedEllipse(named)
    }

    /// 路径与笔头共用一次按弧长截取，拐点密集的角弧或椭圆不会出现笔头跑在笔迹前面。
    static func highlightedPoints(_ points: [LessonPoint], progress: Double) -> [CGPoint] {
        guard progress > 0, points.count >= 2, points.allSatisfy(\.isFinite) else { return [] }
        return LessonSavePayloadBuilder.trimPolyline(
            points.map { CGPoint(x: $0.x, y: $0.y) }, fraction: min(1, progress)
        )
    }
}

/// 椭圆的 a、c 位于同一条轴线上，分别标在两侧。端线与真实端点对齐，不能用单点引线代替。
struct LessonAxisMeasurement: Equatable {
    let start: CGPoint
    let end: CGPoint
    let normal: CGPoint

    init?(target: String?, points: [CGPoint]) {
        guard target == "a" || target == "c", points.count == 3 else { return nil }
        let left = points[1], right = points[2]
        let dx = right.x - left.x, dy = right.y - left.y
        let length = hypot(dx, dy)
        guard length > 1 else { return nil }
        let orientation: CGFloat = (abs(dx) >= abs(dy) ? dx : dy) < 0 ? -1 : 1
        let sign = target == "a" ? orientation : -orientation
        normal = CGPoint(x: sign * dy / length, y: -sign * dx / length)
        start = CGPoint(x: left.x + normal.x * 9, y: left.y + normal.y * 9)
        end = CGPoint(x: right.x + normal.x * 9, y: right.y + normal.y * 9)
    }
}

struct LessonVectorBadgeRequest: Equatable {
    let id: String
    let size: CGSize
    /// 屏幕坐标。首点是建议字位，随后是角顶点，或线段的两个端点。
    let points: [CGPoint]
    let isArea: Bool
    var measurement: LessonAxisMeasurement?
    var arc: LessonVectorAngle?
}

/// 画弧、避让和引线使用同一个屏幕坐标系，投屏和分屏时不依赖固定的字号比例。
struct LessonVectorAngle: Equatable {
    let center: CGPoint
    let radius: CGFloat
    let start: Double
    let sweep: Double

    init?(_ mark: LessonDiagramMark?, scale: CGFloat, map: (LessonPoint) -> CGPoint) {
        guard case .angle(let arc) = mark?.shape else { return nil }
        center = map(arc.vertex)
        radius = scale * arc.radius
        start = arc.start
        sweep = arc.sweep
    }

    func point(_ fraction: Double, offset: CGFloat = 0) -> CGPoint {
        let angle = start + fraction * sweep
        return CGPoint(x: center.x + cos(angle) * (radius + offset), y: center.y + sin(angle) * (radius + offset))
    }
}

struct LessonVectorBadgeFrame {
    let box: CGRect
    let anchor: CGPoint
    let leaderEnd: CGPoint?
}

/// 每块画板只缓存最近一次排版。口播、笔尖和临时高亮的逐帧变化不参与排版。
final class LessonVectorBadgeLayoutCache {
    private struct Shape: Equatable {
        let kind: LessonOpKind
        var geometry: LessonObjectGeometry
    }

    private struct Key: Equatable {
        let canvasSize: CGSize
        let scale: CGFloat
        let origin: CGPoint
        let labels: [PlacedVertexLabel]
        let shapes: [Shape]
        let lines: [[LessonPoint]]
        let badges: [LessonVectorBadgeRequest]
    }

    private var key: Key?
    private var frames: [String: LessonVectorBadgeFrame] = [:]

    func resolve(_ requests: [LessonVectorBadgeRequest], snapshot: LessonPresentationSnapshot,
                 canvasSize: CGSize, scale: CGFloat, origin: CGPoint) -> [String: LessonVectorBadgeFrame] {
        let shapes = snapshot.visibleObjects.compactMap { object -> Shape? in
            guard object.status != .erased, object.status != .rejected else { return nil }
            var shape = Shape(kind: object.kind, geometry: object.geometry)
            shape.geometry.currentEnd = nil
            return shape
        }
        let lines = snapshot.activeSyncVisuals.compactMap { v -> [LessonPoint]? in
            guard v.zone == .zoneVisual, [.drawSegment, .drawAuxLine, .dashedAlign].contains(v.op) else { return nil }
            return v.points
        }
        let next = Key(canvasSize: canvasSize, scale: scale, origin: origin, labels: snapshot.visibleVertexLabels,
                       shapes: shapes, lines: lines, badges: requests)
        if key == next { return frames }
        var solver = LessonVectorBadgePlacement(snapshot: snapshot, canvasSize: canvasSize, scale: scale, origin: origin)
        for request in requests {
            if let guide = request.measurement { solver.reserve(guide) }
            if let arc = request.arc { solver.reserve(arc) }
        }
        // 角标先占角内的小块空白，面积和较长的根式优先于容易挪动的单字母。
        let ordered = requests.sorted { a, b in
            if (a.arc != nil) != (b.arc != nil) { return a.arc != nil }
            if let l = a.arc, let r = b.arc, abs(l.sweep) != abs(r.sweep) { return abs(l.sweep) < abs(r.sweep) }
            if (a.points.count == 2) != (b.points.count == 2) { return a.points.count == 2 }
            if a.isArea != b.isArea { return a.isArea }
            return a.size.width > b.size.width
        }
        frames.removeAll(keepingCapacity: true)
        for request in ordered where !request.points.isEmpty {
            frames[request.id] = solver.arrange(request)
        }
        key = next
        return frames
    }
}

/// 按左图实际可见区域摆放短注。只避让图形、点名和已排好的标注，临时光标不会推动文字。
struct LessonVectorBadgePlacement {
    private let bounds: CGRect
    private var occupied: [CGRect] = []
    private var segments: [(CGPoint, CGPoint)] = []
    private var ellipses: [CGRect] = []

    init(snapshot: LessonPresentationSnapshot, canvasSize: CGSize, scale: CGFloat, origin: CGPoint) {
        let margin = min(8, min(canvasSize.width, canvasSize.height) * 0.05)
        bounds = CGRect(origin: .zero, size: canvasSize).insetBy(dx: margin, dy: margin)
        func mapped(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
        func dot(_ p: LessonPoint) -> CGRect {
            let point = mapped(p.x, p.y)
            return CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
        }
        for label in snapshot.visibleVertexLabels {
            let box = label.box
            // 缩小到多图视图时，点名字号仍有 12pt 下限，避让区也要保留。
            let center = mapped(label.labelCenter.x, label.labelCenter.y)
            let width = max(box.width * scale, 9 * CGFloat(label.name.count))
            let height = max(box.height * scale, 15)
            occupied.append(CGRect(x: center.x - width / 2, y: center.y - height / 2,
                                   width: width, height: height).insetBy(dx: -3, dy: -3))
            occupied.append(dot(label.vertex))
        }
        for var object in snapshot.visibleObjects where object.status != .erased && object.status != .rejected {
            guard let start = object.geometry.points.first else { continue }
            object.visibleFraction = 1
            if object.kind == .point {
                occupied.append(dot(start))
            } else if object.kind == .text, let text = object.geometry.text {
                let font = max(12, (object.geometry.fontSize ?? 20) * scale)
                let p = mapped(start.x, start.y)
                occupied.append(CGRect(x: p.x, y: p.y - font * 1.3, width: font * CGFloat(text.count), height: font * 1.3))
            } else if let oval = LessonVectorBoardGeometry.completedEllipse(object) {
                ellipses.append(CGRect(origin: mapped(oval.x, oval.y),
                                       size: CGSize(width: oval.width * scale, height: oval.height * scale)))
            } else {
                for polyline in LessonVectorBoardGeometry.polylines(for: object) {
                    let line = polyline.map { mapped($0.x, $0.y) }
                    segments.append(contentsOf: zip(line, line.dropFirst()))
                }
            }
        }
        for visual in snapshot.activeSyncVisuals where visual.zone == .zoneVisual &&
            [.drawSegment, .drawAuxLine, .dashedAlign].contains(visual.op) {
            let line = visual.points.map { mapped($0.x, $0.y) }
            segments.append(contentsOf: zip(line, line.dropFirst()))
        }
    }

    mutating func place(size: CGSize, by anchor: CGPoint) -> CGRect {
        arrange(.init(id: "", size: size, points: [anchor], isArea: false)).box
    }

    mutating func reserve(_ dimension: LessonAxisMeasurement) {
        segments.append((dimension.start, dimension.end))
    }

    mutating func reserve(_ arc: LessonVectorAngle) {
        // 这里只计算文字碰撞，屏幕实际描边走原生圆弧。
        let curve = (0...16).map { arc.point(Double($0) / 16) }
        segments.append(contentsOf: zip(curve, curve.dropFirst()))
    }

    mutating func arrange(_ badge: LessonVectorBadgeRequest) -> LessonVectorBadgeFrame {
        let width = min(badge.size.width, bounds.width)
        let height = min(badge.size.height, bounds.height)
        let preferred = badge.points[0]
        var best = LessonVectorBadgeFrame(box: .zero, anchor: preferred, leaderEnd: nil)
        var bestCost = CGFloat.infinity

        func consider(_ center: CGPoint, source: CGPoint, cost: CGFloat, leader: Bool = true) {
            guard cost < bestCost else { return }
            let box = CGRect(
                x: min(max(bounds.minX, center.x - width / 2), bounds.maxX - width),
                y: min(max(bounds.minY, center.y - height / 2), bounds.maxY - height),
                width: width, height: height
            )
            let pad = box.insetBy(dx: -3, dy: -3)
            var score = cost + hypot(center.x - box.midX, center.y - box.midY)
            for obstacle in occupied where pad.intersects(obstacle) {
                let overlap = pad.intersection(obstacle)
                score += 20_000 + overlap.width * overlap.height
            }
            if score >= bestCost { return }
            if crossesGeometry(pad) { score += 10_000 }
            if score >= bestCost { return }
            let end = CGPoint(x: min(max(source.x, box.minX), box.maxX),
                              y: min(max(source.y, box.minY), box.maxY))
            let distance = hypot(source.x - end.x, source.y - end.y)
            let draw = leader && distance > (badge.arc != nil || badge.isArea || width > 48 ? 7 : 12)
            if draw && occupied.contains(where: { !$0.contains(source) && Self.crosses(source, end, $0) }) {
                score += 500
            }
            if score < bestCost {
                bestCost = score
                best = .init(box: box, anchor: source, leaderEnd: draw ? end : nil)
            }
        }

        var focus = preferred
        if let arc = badge.arc {
            // 先沿角平分线贴住弧，再沿弧和径向让开其它线。窄角放不下时，
            // 退到弧附近并指回该弧，不能把同一顶点的多个角全部指向顶点。
            focus = arc.point(0.5)
            for fraction in [0.5, 0.4, 0.6, 0.3, 0.7, 0.2, 0.8] {
                let angle = arc.start + fraction * arc.sweep
                let projection = (abs(cos(angle)) * width + abs(sin(angle)) * height) / 2
                let source = arc.point(fraction)
                let shift = abs(fraction - 0.5) * abs(arc.sweep) * arc.radius
                for extra: CGFloat in [0, 6, 12, 20, 30, 42, 56, 72, 90] {
                    consider(arc.point(fraction, offset: projection + 5 + extra), source: source, cost: shift + extra)
                }
                if bestCost == 0 { break }
            }
        } else if badge.points.count == 3 {
            let a = badge.measurement?.start ?? badge.points[1]
            let b = badge.measurement?.end ?? badge.points[2]
            focus = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max(0.001, hypot(dx, dy))
            let side: CGFloat = (preferred.x - focus.x) * dy - (preferred.y - focus.y) * dx >= 0 ? 1 : -1
            let nx = badge.measurement?.normal.x ?? (side * dy / length)
            let ny = badge.measurement?.normal.y ?? (-side * dx / length)
            // 文字的投影半径决定离边的最小距离。优先沿本边滑动，否则移到本边另一侧。
            let radius = (abs(nx) * width + abs(ny) * height) / 2 + 5
            for t: CGFloat in [0, -0.075, 0.075, -0.15, 0.15, -0.24, 0.24, -0.32, 0.32] {
                let source = CGPoint(x: focus.x + t * dx, y: focus.y + t * dy)
                for direction: CGFloat in [1, -1] where badge.measurement == nil || direction > 0 {
                    for extra: CGFloat in [0, 7, 15] {
                        let offset = (radius + extra) * direction
                        let cost = abs(t) * length * 0.72 + extra + (direction < 0 ? 7 : 0)
                        consider(CGPoint(x: source.x + nx * offset, y: source.y + ny * offset),
                                 source: source, cost: cost, leader: badge.measurement == nil)
                    }
                }
                if bestCost == 0 { break }
            }
        } else if badge.points.count == 2 {
            focus = badge.points[1]
            // 角内能放下就紧贴角弧。角内被其它线穿过时，向顶点附近找空位并引回该顶点。
            consider(preferred, source: focus, cost: 0, leader: false)
        } else {
            consider(preferred, source: preferred, cost: 0)
        }

        // 大公式常常需要斜向挪到坐标轴一侧，仅试八个方向会漏掉整片可用留白。
        // 从近到远扩展方格边界，找到无碰撞且更近的候选已不可能时立即停止。
        if bestCost >= 500 {
            let step: CGFloat = badge.points.count == 2 ? 7 : 12
            let limit = Int(ceil(min(264, max(bounds.width, bounds.height)) / step))
            for ring in 1...max(1, limit) {
                if CGFloat(ring) * step >= bestCost { break }
                for n in -ring...ring {
                    for sign: CGFloat in [1, -1] {
                        let major = CGFloat(ring) * step * sign, minor = CGFloat(n) * step
                        let distance = hypot(major, minor)
                        consider(CGPoint(x: focus.x + major, y: focus.y + minor), source: focus, cost: distance)
                        if abs(n) < ring {
                            consider(CGPoint(x: focus.x + minor, y: focus.y + major), source: focus, cost: distance)
                        }
                    }
                }
            }
        }
        occupied.append(best.box)
        if let end = best.leaderEnd { segments.append((best.anchor, end)) }
        return best
    }

    private func crossesGeometry(_ box: CGRect) -> Bool {
        if segments.contains(where: { a, b in Self.crosses(a, b, box) }) { return true }
        // 矩形离圆心最近与最远的点跨越归一化半径 1 时才压到椭圆轮廓，内部仍可用来放面积。
        for oval in ellipses where oval.intersects(box) {
            let x = abs(box.midX - oval.midX), y = abs(box.midY - oval.midY)
            let nearX = max(0, 2 * x - box.width) / oval.width
            let nearY = max(0, 2 * y - box.height) / oval.height
            let farX = (2 * x + box.width) / oval.width
            let farY = (2 * y + box.height) / oval.height
            if nearX * nearX + nearY * nearY <= 1 && farX * farX + farY * farY >= 1 { return true }
        }
        return false
    }

    private static func crosses(_ a: CGPoint, _ b: CGPoint, _ box: CGRect) -> Bool {
        guard min(a.x, b.x) <= box.maxX, max(a.x, b.x) >= box.minX,
              min(a.y, b.y) <= box.maxY, max(a.y, b.y) >= box.minY else { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        let distance = abs((box.midX - a.x) * dy - (box.midY - a.y) * dx)
        return distance <= (box.width * abs(dy) + box.height * abs(dx)) / 2
    }
}
