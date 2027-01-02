import InkBridgeKit
import PencilKit
import UIKit

/// Authoring coordinates stay immutable, including in undo entries. The displayed copy alone
/// follows each pane's CSS scroll and reflow. Old layers without anchors remain in document space.
struct CoursewareScrollLayout {
    fileprivate struct StrokeKey: Hashable {
        let created: Date
        let seed: UInt32
        init(_ stroke: PKStroke) {
            created = stroke.path.creationDate
            seed = stroke.randomSeed
        }
    }

    struct StrokeAnchorSnapshot: Equatable {
        fileprivate let anchors: [StrokeKey: HTMLScrollAnchor]
    }

    private static let boundaryTolerance: CGFloat = 6.0
    private static let maxStrokeVoteSamples = 32
    private static let maxAnchorOverflowDistance: CGFloat = 10.0
    private static let maxAnchorOverflowRatio: CGFloat = 0.12
    private static let cohesiveGroupRegionThreshold: CGFloat = 0.75
    /// 无真实滚动且 `containerRect` 亚像素/微抖动漂移 `< 1.5pt` 时保持原 `contentOrigin` 不变，消除双滚动卡片书写上下抖动。
    private static let layoutJitterDeadzone: CGFloat = 1.5
    private static let scrollDeltaDeadzone: Double = 0.25

    private var strokes: [StrokeKey: HTMLScrollAnchor] = [:]
    private var items: [UUID: HTMLScrollAnchor] = [:]
    private var previewUnclippedStrokeKeys: Set<StrokeKey> = []
    private var previewUnclippedItemIDs: Set<UUID> = []
    private var lastKnownOrigins: [String: CGPoint] = [:]
    private var hiddenContainerIds: Set<String> = []
    var regions: [HTMLBridgeScrollRegion]
    var hasInkAnchors: Bool { !strokes.isEmpty }
    var hasAnchors: Bool { hasInkAnchors || !items.isEmpty }
    var strokeAnchorSnapshot: StrokeAnchorSnapshot { StrokeAnchorSnapshot(anchors: strokes) }

    init(regions: [HTMLBridgeScrollRegion] = [], drawing: PKDrawing = PKDrawing(),
         stored: [String: HTMLScrollAnchor] = [:]) {
        self.regions = regions
        for pane in regions where pane.containerRect.width >= 1 && pane.containerRect.height >= 1 {
            lastKnownOrigins[pane.containerId] = pane.contentOrigin
        }
        guard !stored.isEmpty else { return }
        let ink = drawing.strokes
        for (key, anchor) in stored {
            if let index = Int(key), ink.indices.contains(index) {
                strokes[StrokeKey(ink[index])] = anchor
            } else if let id = UUID(uuidString: key) {
                items[id] = anchor
            }
        }
    }

    /// 含亚像素防抖死区的滚动区域增量更新：无真实滚动且 `containerRect` 漂移 `< 1.5pt` 时沿用旧几何，避免书写期上下抖动；
    /// 同时追踪显式隐藏容器，避免临时未上报容器的已落盘笔迹被误裁消失。
    @discardableResult
    mutating func update(regions nextRegions: [HTMLBridgeScrollRegion], explicitlyHiddenIds: Set<String> = []) -> Bool {
        let prevById = Dictionary(uniqueKeysWithValues: regions.map { ($0.containerId, $0) })
        var stabilized: [HTMLBridgeScrollRegion] = []
        stabilized.reserveCapacity(nextRegions.count)
        var nextHidden = explicitlyHiddenIds

        for incoming in nextRegions {
            let isEffectivelyHidden = incoming.isHidden || incoming.containerRect.width < 1 || incoming.containerRect.height < 1
            if isEffectivelyHidden {
                nextHidden.insert(incoming.containerId)
            } else {
                nextHidden.remove(incoming.containerId)
            }
            if let prev = prevById[incoming.containerId], !isEffectivelyHidden, !prev.isHidden, prev.containerRect.width >= 1, prev.containerRect.height >= 1 {
                let noRealScroll = abs(incoming.scrollX - prev.scrollX) < Self.scrollDeltaDeadzone
                    && abs(incoming.scrollY - prev.scrollY) < Self.scrollDeltaDeadzone
                let withinJitter = abs(incoming.containerRect.minX - prev.containerRect.minX) < Self.layoutJitterDeadzone
                    && abs(incoming.containerRect.minY - prev.containerRect.minY) < Self.layoutJitterDeadzone
                    && abs(incoming.containerRect.width - prev.containerRect.width) < Self.layoutJitterDeadzone
                    && abs(incoming.containerRect.height - prev.containerRect.height) < Self.layoutJitterDeadzone
                if noRealScroll && withinJitter {
                    stabilized.append(prev)
                    lastKnownOrigins[prev.containerId] = prev.contentOrigin
                    continue
                }
            }
            stabilized.append(incoming)
            if !isEffectivelyHidden {
                lastKnownOrigins[incoming.containerId] = incoming.contentOrigin
            }
        }

        let hiddenChanged = hiddenContainerIds != nextHidden
        hiddenContainerIds = nextHidden
        if stabilized == regions && !hiddenChanged {
            return false
        }
        regions = stabilized
        return true
    }

    /// 检查新上报区域相对当前区域是否存在真实滚动量变化（用于书写期冻结非滚动几何微抖动）。
    func hasRealScrollDelta(comparedTo nextRegions: [HTMLBridgeScrollRegion]) -> Bool {
        let prevById = Dictionary(uniqueKeysWithValues: regions.map { ($0.containerId, $0) })
        for incoming in nextRegions {
            guard let prev = prevById[incoming.containerId] else { continue }
            if abs(incoming.scrollX - prev.scrollX) >= 0.5 || abs(incoming.scrollY - prev.scrollY) >= 0.5 {
                return true
            }
        }
        return false
    }

    private static func area(of rect: CGRect) -> CGFloat {
        max(0, rect.width) * max(0, rect.height)
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx: CGFloat
        if point.x < rect.minX {
            dx = rect.minX - point.x
        } else if point.x > rect.maxX {
            dx = point.x - rect.maxX
        } else {
            dx = 0
        }
        let dy: CGFloat
        if point.y < rect.minY {
            dy = rect.minY - point.y
        } else if point.y > rect.maxY {
            dy = point.y - rect.maxY
        } else {
            dy = 0
        }
        return hypot(dx, dy)
    }

    /// 优先选择最内层命中的分栏（过滤掉严格包裹另一已命中子栏的外层容器，保留桥接按 z-index/DOM 深度排好的优先序）。
    private func selectInnermost(from matches: [HTMLBridgeScrollRegion]) -> HTMLBridgeScrollRegion? {
        guard !matches.isEmpty else { return nil }
        if matches.count == 1 { return matches[0] }
        let innermost = matches.filter { outer in
            let outerArea = Self.area(of: outer.containerRect)
            let expandedOuter = outer.containerRect.insetBy(dx: -1, dy: -1)
            return !matches.contains { inner in
                inner.containerId != outer.containerId
                    && Self.area(of: inner.containerRect) < outerArea - 1
                    && expandedOuter.contains(inner.containerRect)
            }
        }
        return innermost.first ?? matches.first
    }

    func region(at point: CGPoint, tolerance: CGFloat = 0) -> HTMLBridgeScrollRegion? {
        guard !regions.isEmpty else { return nil }
        let exact = regions.filter { $0.containerRect.contains(point) }
        if let hit = selectInnermost(from: exact) {
            return hit
        }
        guard tolerance > 0 else { return nil }
        var bestDistance = CGFloat.greatestFiniteMagnitude
        var nearMatches: [HTMLBridgeScrollRegion] = []
        for pane in regions {
            let d = Self.distance(from: point, to: pane.containerRect)
            guard d <= tolerance else { continue }
            if d < bestDistance - 0.5 {
                bestDistance = d
                nearMatches = [pane]
            } else if abs(d - bestDistance) <= 0.5 {
                nearMatches.append(pane)
            }
        }
        return selectInnermost(from: nearMatches)
    }

    private func region(
        forPoints points: [CGPoint],
        tieBreakerPoint: CGPoint? = nil,
        tolerance: CGFloat = CoursewareScrollLayout.boundaryTolerance
    ) -> HTMLBridgeScrollRegion? {
        guard !regions.isEmpty, !points.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        var exactCounts: [String: Int] = [:]
        var regionById: [String: HTMLBridgeScrollRegion] = [:]
        var outsideCount = 0

        for pt in points {
            if let exact = region(at: pt, tolerance: 0) {
                counts[exact.containerId, default: 0] += 1
                exactCounts[exact.containerId, default: 0] += 1
                regionById[exact.containerId] = exact
            } else if let near = region(at: pt, tolerance: tolerance) {
                counts[near.containerId, default: 0] += 1
                regionById[near.containerId] = near
            } else {
                outsideCount += 1
            }
        }

        guard let maxVotes = counts.values.max(), maxVotes > 0 else { return nil }
        let fallbackPt = tieBreakerPoint ?? points[0]
        let startRegion = region(at: fallbackPt, tolerance: tolerance)

        if outsideCount > maxVotes {
            return nil
        }
        if outsideCount == maxVotes && startRegion == nil {
            return nil
        }

        let tiedIds = counts.compactMap { $0.value == maxVotes ? $0.key : nil }
        if tiedIds.count == 1, let only = regionById[tiedIds[0]] {
            return only
        }
        let maxExact = tiedIds.map { exactCounts[$0, default: 0] }.max() ?? 0
        let bestExactIds = tiedIds.filter { exactCounts[$0, default: 0] == maxExact }
        if bestExactIds.count == 1, let only = regionById[bestExactIds[0]] {
            return only
        }
        if let startRegion, bestExactIds.contains(startRegion.containerId) {
            return startRegion
        }
        let tiedRegions = regions.filter { bestExactIds.contains($0.containerId) }
        return selectInnermost(from: tiedRegions) ?? regionById[bestExactIds[0]]
    }

    private static func samplePoints(of stroke: PKStroke) -> [CGPoint] {
        let path = stroke.path
        let count = path.count
        guard count > 0 else { return [] }
        let t = stroke.transform
        if count <= maxStrokeVoteSamples {
            return (0..<count).map { path[$0].location.applying(t) }
        }
        var samples: [CGPoint] = []
        samples.reserveCapacity(maxStrokeVoteSamples)
        let lastIndex = count - 1
        let denominator = max(1, maxStrokeVoteSamples - 1)
        for i in 0..<maxStrokeVoteSamples {
            let idx = (i * lastIndex) / denominator
            samples.append(path[idx].location.applying(t))
        }
        return samples
    }

    /// 校验笔迹是否严格落在目标分栏内：允许轻微贴边 `boundaryTolerance` 6pt，
    /// 拒绝明显伸出 `> 10pt`、超界占比 `> 12%` 或横跨另一兄弟滚动卡片的笔迹被单卡裁切/吞没，跨界笔迹自动归属页面根坐标（`nil`）。
    private static func strokeFitsWithinRegion(
        _ stroke: PKStroke,
        pane: HTMLBridgeScrollRegion,
        allRegions: [HTMLBridgeScrollRegion]
    ) -> Bool {
        let points = samplePoints(of: stroke)
        guard !points.isEmpty else { return pane.containerRect.intersects(stroke.renderBounds) }
        let siblingPanes = allRegions.filter { other in
            other.containerId != pane.containerId
                && other.containerRect.width >= 1 && other.containerRect.height >= 1
                && !other.containerRect.insetBy(dx: -1, dy: -1).contains(pane.containerRect)
                && !pane.containerRect.insetBy(dx: -1, dy: -1).contains(other.containerRect)
        }
        var overflowCount = 0
        for pt in points {
            let d = distance(from: pt, to: pane.containerRect)
            // 允许 <= boundaryTolerance（6pt）内的轻微边缘起笔/落笔贴边，仅拒绝深入跨入另一兄弟滚动卡片的笔迹
            if d > boundaryTolerance && siblingPanes.contains(where: { $0.containerRect.contains(pt) }) {
                return false
            }
            if d > maxAnchorOverflowDistance {
                return false
            }
            if d > boundaryTolerance {
                overflowCount += 1
            }
        }
        return (CGFloat(overflowCount) / CGFloat(points.count)) <= maxAnchorOverflowRatio
    }

    private func anchor(for stroke: PKStroke) -> HTMLScrollAnchor? {
        let points = Self.samplePoints(of: stroke)
        guard let pane = region(forPoints: points, tieBreakerPoint: points.first),
              Self.strokeFitsWithinRegion(stroke, pane: pane, allRegions: regions) else {
            return nil
        }
        return HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
    }

    /// 校验悬浮注释/便签外框是否完整落入目标滚动分栏内（允许轻微贴边 `boundaryTolerance` 6pt），
    /// 严禁把左右/上下伸出分栏边界的便签绑定到该分栏导致 `mask()` 静默削切首列文字。
    private static func rectFitsWithinRegion(_ rect: CGRect, pane: HTMLBridgeScrollRegion) -> Bool {
        let expanded = pane.containerRect.insetBy(dx: -boundaryTolerance, dy: -boundaryTolerance)
        return expanded.contains(rect)
    }

    private func anchor(for rect: CGRect) -> HTMLScrollAnchor? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard rect.width > 2 && rect.height > 2 else {
            guard let pane = region(at: center, tolerance: Self.boundaryTolerance) else { return nil }
            return HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
        }
        let samples = [
            center,
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ]
        guard let pane = region(forPoints: samples, tieBreakerPoint: center),
              Self.rectFitsWithinRegion(rect, pane: pane) else {
            return nil
        }
        return HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
    }

    mutating func registerNew(_ created: [PKStroke], cohesiveGroup: Bool = false) {
        guard !regions.isEmpty, !created.isEmpty else { return }
        if !cohesiveGroup || created.count == 1 {
            for stroke in created {
                guard let a = anchor(for: stroke) else { continue }
                strokes[StrokeKey(stroke)] = a
            }
            return
        }

        // 整组一致投票（用于 Skydive 等程序化多笔批次）：仅当整批笔迹全部干净落入同一分栏且无明显越界时
        // 才统一绑定该分栏，否则整批保持文档空间（nil），杜绝跨分栏边缘时被静默裁切或劈成两半。
        let candidates: [(stroke: PKStroke, key: StrokeKey, anchor: HTMLScrollAnchor?)] = created.map { stroke in
            (stroke, StrokeKey(stroke), anchor(for: stroke))
        }
        guard !candidates.contains(where: { $0.anchor == nil }) else { return }
        let distinctRegionIds = Set(candidates.compactMap { $0.anchor?.containerId })
        guard distinctRegionIds.count == 1,
              let targetId = distinctRegionIds.first,
              let pane = regions.first(where: { $0.containerId == targetId }),
              candidates.allSatisfy({ Self.strokeFitsWithinRegion($0.stroke, pane: pane, allRegions: regions) }) else {
            return
        }
        let targetAnchor = HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
        for item in candidates {
            strokes[item.key] = targetAnchor
        }
    }

    mutating func restoreStrokeAnchors(_ snapshot: StrokeAnchorSnapshot) {
        strokes = snapshot.anchors
        previewUnclippedStrokeKeys.removeAll(keepingCapacity: false)
    }

    mutating func setPreviewUnclipped(_ previewStrokes: [PKStroke]) {
        previewUnclippedStrokeKeys = Set(previewStrokes.map(StrokeKey.init))
    }

    mutating func clearPreviewUnclipped() {
        previewUnclippedStrokeKeys.removeAll(keepingCapacity: false)
    }

    func scrollAnchor(for stroke: PKStroke) -> HTMLScrollAnchor? {
        strokes[StrokeKey(stroke)]
    }

    /// 套索移动/缩放/旋转/复制或图形控制点拖拽提交后，按目标落点（当前显示坐标系）重算滚动分栏锚点：
    /// - 移出旧分栏落到文档空间时，清除旧分栏绑定与旧裁剪框；
    /// - 移入新分栏时，绑定到新分栏的当前 `contentOrigin`；
    /// - 多笔整组拖动跨分栏/文档边界时执行整组一致投票，杜绝同一图形/坐标轴被劈裂或局部裁切。
    mutating func reanchor(_ movedStrokes: [PKStroke]) {
        guard !movedStrokes.isEmpty else { return }
        if regions.isEmpty {
            for stroke in movedStrokes {
                strokes.removeValue(forKey: StrokeKey(stroke))
            }
            return
        }

        if movedStrokes.count == 1 {
            let stroke = movedStrokes[0]
            let key = StrokeKey(stroke)
            if let next = anchor(for: stroke) {
                strokes[key] = next
            } else {
                strokes.removeValue(forKey: key)
            }
            return
        }

        let candidates: [(stroke: PKStroke, key: StrokeKey, anchor: HTMLScrollAnchor?)] = movedStrokes.map { stroke in
            (stroke, StrokeKey(stroke), anchor(for: stroke))
        }
        let nonNilContainerIds = Set(candidates.compactMap { $0.anchor?.containerId })
        let hasDocumentStroke = candidates.contains { $0.anchor == nil }

        // 1. 全组均落在文档空间：统一清除旧分栏绑定
        if nonNilContainerIds.isEmpty {
            for item in candidates {
                strokes.removeValue(forKey: item.key)
            }
            return
        }

        // 2. 全组一致落入同一分栏且每笔均与该分栏相交：统一绑定至该分栏当前 contentOrigin
        if !hasDocumentStroke, nonNilContainerIds.count == 1,
           let targetId = nonNilContainerIds.first,
           let pane = regions.first(where: { $0.containerId == targetId }) {
            let allIntersect = candidates.allSatisfy { pane.containerRect.intersects($0.stroke.renderBounds) }
            if allIntersect {
                let targetAnchor = HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
                for item in candidates {
                    strokes[item.key] = targetAnchor
                }
                return
            }
        }

        // 3. 整组跨分栏与文档边界：仅当绝大多数采样与笔画落入单一分栏且全组均与该分栏相交时整体归属该分栏，
        // 否则整组归为文档空间（nil），防止曲线与坐标轴分离或被旧/局部卡片边界截断。
        if hasDocumentStroke {
            var regionStrokeCounts: [String: Int] = [:]
            var regionPointCounts: [String: Int] = [:]
            var totalPoints = 0
            for item in candidates {
                if let cid = item.anchor?.containerId {
                    regionStrokeCounts[cid, default: 0] += 1
                }
                let pts = Self.samplePoints(of: item.stroke)
                totalPoints += pts.count
                for pt in pts {
                    if let hit = region(at: pt, tolerance: Self.boundaryTolerance) {
                        regionPointCounts[hit.containerId, default: 0] += 1
                    }
                }
            }
            if let bestRegionId = regionPointCounts.max(by: { $0.value < $1.value })?.key,
               let pane = regions.first(where: { $0.containerId == bestRegionId }),
               totalPoints > 0 {
                let pointRatio = CGFloat(regionPointCounts[bestRegionId, default: 0]) / CGFloat(totalPoints)
                let strokeRatio = CGFloat(regionStrokeCounts[bestRegionId, default: 0]) / CGFloat(candidates.count)
                let allFit = candidates.allSatisfy { Self.strokeFitsWithinRegion($0.stroke, pane: pane, allRegions: regions) }
                if pointRatio >= Self.cohesiveGroupRegionThreshold
                    && strokeRatio >= Self.cohesiveGroupRegionThreshold
                    && allFit {
                    let targetAnchor = HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
                    for item in candidates {
                        strokes[item.key] = targetAnchor
                    }
                    return
                }
            }
            for item in candidates {
                strokes.removeValue(forKey: item.key)
            }
            return
        }

        // 4. 多分栏无文档笔画（例如跨左右双栏的独立批注轻微平移）：各自按落点分栏重锚定
        for item in candidates {
            if let next = item.anchor {
                strokes[item.key] = next
            } else {
                strokes.removeValue(forKey: item.key)
            }
        }
    }

    mutating func registerItem(_ id: UUID, rect: CGRect) {
        if items[id] == nil { items[id] = anchor(for: rect) }
    }

    /// 按长按/落点坐标将贴图归属到所在滚动卡片窗口（支持贴图边缘略超出卡片时仍准确归属该卡片）。
    @discardableResult
    mutating func registerItem(_ id: UUID, atAnchorPoint point: CGPoint) -> HTMLScrollAnchor? {
        if let pane = region(at: point, tolerance: Self.boundaryTolerance) {
            let anchor = HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
            items[id] = anchor
            return anchor
        }
        items.removeValue(forKey: id)
        return nil
    }

    /// 跨滚动窗口拖拽贴图落手后重算贴图与附着笔迹的滚动窗口归属。
    @discardableResult
    mutating func reanchorItem(_ id: UUID, toDropPoint point: CGPoint) -> HTMLScrollAnchor? {
        if let pane = region(at: point, tolerance: Self.boundaryTolerance) {
            let anchor = HTMLScrollAnchor(containerId: pane.containerId, origin: pane.contentOrigin)
            items[id] = anchor
            return anchor
        }
        items.removeValue(forKey: id)
        return nil
    }

    /// 将附着在贴图上的笔迹同步迁移至目标滚动窗口（`anchor == nil` 时迁回页面根坐标）。
    mutating func assignStrokes(_ targetStrokes: [PKStroke], to anchor: HTMLScrollAnchor?) {
        for stroke in targetStrokes {
            let key = StrokeKey(stroke)
            if let anchor {
                strokes[key] = anchor
            } else {
                strokes.removeValue(forKey: key)
            }
        }
    }

    mutating func setPreviewUnclippedItem(_ id: UUID?) {
        if let id {
            previewUnclippedItemIDs = [id]
        } else {
            previewUnclippedItemIDs.removeAll(keepingCapacity: false)
        }
    }

    func itemAnchor(for id: UUID) -> HTMLScrollAnchor? {
        items[id]
    }

    mutating func setItemAnchor(_ anchor: HTMLScrollAnchor?, for id: UUID) {
        if let anchor {
            items[id] = anchor
        } else {
            items.removeValue(forKey: id)
        }
    }

    /// 便签/文本框拖动、缩放或自动增高后重算分栏锚点：若越出旧分栏边界则解除绑定归回文档空间，彻底杜绝残留分栏裁切。
    mutating func reanchorItem(_ id: UUID, rect: CGRect) {
        if let next = anchor(for: rect) {
            items[id] = next
        } else {
            items.removeValue(forKey: id)
        }
    }

    mutating func unregisterItem(_ id: UUID) {
        items.removeValue(forKey: id)
        previewUnclippedItemIDs.remove(id)
    }

    func saved(drawing: PKDrawing, layer: HTMLSceneLayerState, extraItemIDs: [UUID] = []) -> [String: HTMLScrollAnchor] {
        guard hasAnchors else { return [:] }
        var saved: [String: HTMLScrollAnchor] = [:]
        if hasInkAnchors {
            for (i, stroke) in drawing.strokes.enumerated() {
                if let a = strokes[StrokeKey(stroke)] { saved[String(i)] = a }
            }
        }
        for id in layer.tapes.map(\.id) + layer.textBoxes.map(\.id) + layer.pinnedAICards.map(\.id) + layer.stickyNotes.map(\.id) + extraItemIDs {
            if let a = items[id] { saved[id.uuidString] = a }
        }
        return saved
    }

    private func offset(_ a: HTMLScrollAnchor) -> CGPoint {
        if let pane = regions.first(where: { $0.containerId == a.containerId }),
           !pane.isHidden, pane.containerRect.width >= 1, pane.containerRect.height >= 1 {
            return CGPoint(x: pane.contentOrigin.x - a.origin.x, y: pane.contentOrigin.y - a.origin.y)
        }
        if let lastOrigin = lastKnownOrigins[a.containerId] {
            return CGPoint(x: lastOrigin.x - a.origin.x, y: lastOrigin.y - a.origin.y)
        }
        return .zero
    }

    private func clip(_ a: HTMLScrollAnchor?) -> CGRect? {
        guard let a else { return nil }
        if let pane = regions.first(where: { $0.containerId == a.containerId }) {
            if pane.isHidden || pane.containerRect.width < 1 || pane.containerRect.height < 1 {
                return .null
            }
            return pane.containerRect
        }
        // 仅当容器明确处于隐藏页签态时才裁为空矩形；容器临时缺失/未上报时回退返回 nil（不裁切），杜绝已落盘笔迹凭空消失。
        if hiddenContainerIds.contains(a.containerId) {
            return .null
        }
        return nil
    }

    /// nil 表示文档根坐标或不裁切；仅显式隐藏的容器返回 `.null`。
    func clip(for stroke: PKStroke) -> CGRect? {
        guard hasInkAnchors else { return nil }
        let key = StrokeKey(stroke)
        if previewUnclippedStrokeKeys.contains(key) {
            return nil
        }
        return clip(strokes[key])
    }

    func clip(for id: UUID) -> CGRect? {
        if previewUnclippedItemIDs.contains(id) {
            return nil
        }
        return clip(items[id])
    }

    func projected(_ drawing: PKDrawing) -> PKDrawing { translated(drawing, direction: 1) }
    func stored(_ drawing: PKDrawing) -> PKDrawing { translated(drawing, direction: -1) }

    private func translated(_ drawing: PKDrawing, direction: CGFloat) -> PKDrawing {
        guard hasInkAnchors else { return drawing }
        var changed = false
        var ink = drawing.strokes
        for i in ink.indices {
            guard let a = strokes[StrokeKey(ink[i])] else { continue }
            let d = offset(a)
            if d == .zero { continue }
            ink[i].transform = ink[i].transform.concatenating(
                CGAffineTransform(translationX: d.x * direction, y: d.y * direction)
            )
            changed = true
        }
        return changed ? PKDrawing(strokes: ink) : drawing
    }

    func displayed(_ rect: CGRect, id: UUID) -> CGRect {
        guard let a = items[id] else { return rect }
        let d = offset(a)
        return rect.offsetBy(dx: d.x, dy: d.y)
    }

    func stored(_ rect: CGRect, id: UUID) -> CGRect {
        guard let a = items[id] else { return rect }
        let d = offset(a)
        return rect.offsetBy(dx: -d.x, dy: -d.y)
    }

    @MainActor
    func place(_ view: UIView?, id: UUID, rect: CGRect, transform: CGAffineTransform) {
        guard let view else { return }
        view.frame = displayed(rect, id: id).applying(transform)
        mask(view, id: id, transform: transform)
    }

    @MainActor
    func mask(_ view: UIView, id: UUID, transform: CGAffineTransform) {
        guard let clip = clip(for: id) else {
            view.layer.mask = nil
            return
        }
        let frame = view.frame
        let visible = clip.applying(transform).intersection(frame)
        let mask = (view.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        mask.path = visible.isEmpty ? CGMutablePath() :
            CGPath(rect: visible.offsetBy(dx: -frame.minX, dy: -frame.minY), transform: nil)
        if view.layer.mask !== mask { view.layer.mask = mask }
    }
}

private extension HTMLBridgeScrollRegion {
    var contentOrigin: CGPoint {
        CGPoint(x: containerRect.minX - CGFloat(scrollX), y: containerRect.minY - CGFloat(scrollY))
    }
}
