import Foundation

/// 拍题的两路模型可能分别用 ring、采样折线和贝塞尔曲线描述同一对象。
/// 在落笔前把对同一椭圆的重复描述对齐到题面，保留新辅助线和确实要比较的其他图形。
enum LessonDiagramReconciliation {
    private typealias Point = LessonPoint

    /// 题面的点、线和后续讲解的锚点必须共用同一组坐标，避免高亮仍落在修正前的位置。
    static func alignGivenGeometry(in state: inout LessonState) {
        guard state.source.photoLayout == .vectorBoard, state.source.directPhoto != true,
              !state.source.anchors.contains(where: { $0.origin == .userConfirmed }),
              !state.objects.values.contains(where: { $0.origin == .user || $0.origin == .aiRetained })
        else { return }
        let old = state.originalPoints
        let corrected = LessonRotatedTriangleDiagram.correctedPoints(statement: state.problemText, points: old)
        let changed = corrected.filter { old[$0.key] != $0.value }
        guard !changed.isEmpty else { return }
        state.originalPoints = corrected
        state.visiblePoints.merge(changed) { _, point in point }
        for i in state.source.anchors.indices where state.source.anchors[i].origin == .problem {
            if let point = changed[state.source.anchors[i].name] { state.source.anchors[i].boardPoint = point }
        }
        let names = Dictionary(grouping: old.keys, by: { old[$0]! })
        func adjusted(_ point: Point, name: String? = nil) -> Point {
            if let name, let new = changed[name], old[name] == point { return new }
            guard let group = names[point], group.count == 1, let key = group.first else { return point }
            return changed[key] ?? point
        }
        for id in state.objectOrder {
            guard var item = state.objects[id], item.origin == .problem,
                  [.point, .line, .poly, .chain, .right].contains(item.kind) else { continue }
            var g = item.geometry
            for i in g.points.indices {
                g.points[i] = adjusted(g.points[i], name: g.vertexNames.indices.contains(i) ? g.vertexNames[i] : nil)
            }
            if let end = g.currentEnd { g.currentEnd = adjusted(end) }
            item.geometry = g
            state.objects[id] = item
        }
    }

    private struct Oval {
        let center: Point
        let rx: Double
        let ry: Double

        init?(_ center: Point, _ rx: Double, _ ry: Double) {
            guard center.isFinite, rx.isFinite, ry.isFinite, min(rx, ry) > 4 else { return nil }
            self.center = center
            self.rx = rx
            self.ry = ry
        }

        func coincides(with other: Oval, allowEstimate: Bool) -> Bool {
            if center.distance(to: other.center) < 1 && max(abs(rx - other.rx), abs(ry - other.ry)) < 1 {
                return true
            }
            return allowEstimate && center.distance(to: other.center) < min(rx, ry) * 0.18 &&
                abs(rx - other.rx) < rx * 0.22 && abs(ry - other.ry) < ry * 0.22
        }

        func snapVertex(_ point: Point, to actual: Oval) -> Point? {
            for axis in [Point(x: 1, y: 0), Point(x: -1, y: 0), Point(x: 0, y: 1), Point(x: 0, y: -1)] {
                let vertex = center + Point(x: rx * axis.x, y: ry * axis.y)
                if point.distance(to: vertex) < 1 {
                    return actual.center + Point(x: actual.rx * axis.x, y: actual.ry * axis.y)
                }
            }
            return nil
        }

        /// 只识别完整单圈，曲线片段、相交折线与同包围盒的矩形不能被当作椭圆。
        static func fit(_ points: [Point]) -> Oval? {
            guard (13...513).contains(points.count), let first = points.first, let last = points.last,
                  first.distance(to: last) < 2, points.allSatisfy(\.isFinite),
                  let left = points.map(\.x).min(), let right = points.map(\.x).max(),
                  let top = points.map(\.y).min(), let bottom = points.map(\.y).max(),
                  let oval = Oval(Point(x: (left + right) / 2, y: (top + bottom) / 2),
                                  (right - left) / 2, (bottom - top) / 2) else { return nil }
            var previous: Double?
            var turn = 0.0, travel = 0.0
            for p in points {
                let x = (p.x - oval.center.x) / oval.rx, y = (p.y - oval.center.y) / oval.ry
                guard abs(hypot(x, y) - 1) < 0.09 else { return nil }
                let angle = atan2(y, x)
                if let prior = previous {
                    let delta = atan2(sin(angle - prior), cos(angle - prior))
                    guard abs(delta) < 0.85 else { return nil }
                    turn += delta
                    travel += abs(delta)
                }
                previous = angle
            }
            guard abs(abs(turn) - 2 * .pi) < 0.15, travel < 2 * .pi + 0.2 else { return nil }
            return oval
        }

        static func path(_ commands: [LessonPathCommand]) -> Oval? {
            guard (3...34).contains(commands.count) else { return nil }
            var samples: [Point] = []
            for command in commands {
                let start = samples.last ?? Point(x: 0, y: 0)
                func coord(_ x: Double, _ y: Double, _ relative: Bool) -> Point {
                    relative ? start + Point(x: x, y: y) : Point(x: x, y: y)
                }
                switch command {
                case .moveTo(let rel, let x, let y) where samples.isEmpty:
                    samples.append(coord(x, y, rel))
                case .cubicCurveTo(let rel, let x1, let y1, let x2, let y2, let x, let y):
                    let c1 = coord(x1, y1, rel), c2 = coord(x2, y2, rel), end = coord(x, y, rel)
                    for n in 1...12 {
                        let t = Double(n) / 12, u = 1 - t
                        let head = start * (u * u * u) + c1 * (3 * u * u * t)
                        let tail = c2 * (3 * u * t * t) + end * (t * t * t)
                        samples.append(head + tail)
                    }
                case .lineTo(let rel, let x, let y): samples.append(coord(x, y, rel))
                case .closePath:
                    guard let first = samples.first else { return nil }
                    samples.append(first)
                default: return nil
                }
            }
            return fit(samples)
        }
    }

    private static func oval(_ object: LessonObject) -> Oval? {
        let g = object.geometry
        guard object.kind == .ring, let center = g.points.first, let rx = g.rx, let ry = g.ry else { return nil }
        return Oval(center, rx, ry)
    }

    static func align(_ input: LessonStep, with scene: LessonState, preparing: Bool = false) -> LessonStep {
        guard scene.source.photoLayout == .vectorBoard, !input.ops.isEmpty || !input.anchors.isEmpty else { return input }
        var step = input
        var changed = false
        if !preparing {
            if LessonStepNormalizer.stripAnchorsShadowedBySymbolicConstructions(
                in: &step, protectedCanons: scene.readOnlyPointNames
            ) {
                changed = true
            }
            if alignDeclaredMidpoints(in: &step, with: scene) {
                changed = true
            }
        }
        guard !step.ops.isEmpty else { return changed ? step : input }
        let known = scene.objects.values.filter {
            $0.status == .completed || $0.status == .retained
        }
        var points = scene.visiblePoints
        for a in step.anchors where points[a.name] == nil { points[a.name] = a.point }
        func evaluate(_ expr: LessonPointExpr) -> Point? {
            if case .success(let point) = LessonPointEvaluator.evaluate(expr, points: points) { return point }
            return nil
        }
        var rings = known.compactMap(oval)
        let explicit = step.ops.compactMap { item -> Oval? in
            guard case .ring(let expr, let rx, let ry, _, _) = item.op, let p = evaluate(expr) else { return nil }
            return Oval(p, rx, ry)
        }
        let context = [scene.activeQuestion ?? "", step.say, step.line, scene.problemText].joined(separator: " ")
        let comparing = ["另一个椭圆", "另一条椭圆", "再画", "新椭圆", "第二个椭圆", "两个椭圆", "两条椭圆",
                         "第二条椭圆", "椭圆组", "同心", "平移", "旋转", "比较", "对比", "椭圆一", "椭圆二"]
            .contains(where: context.contains)
        let single = !comparing && context.contains("椭圆") && rings.count <= 1 && explicit.count <= 1
        var removed = Set<String>()
        var snapped: [(Oval, Oval)] = []
        for item in step.ops {
            guard case .ring(let expr, let rx, let ry, _, _) = item.op, let p = evaluate(expr),
                  let shape = Oval(p, rx, ry) else { continue }
            if let base = rings.first(where: { $0.coincides(with: shape, allowEstimate: single) }) {
                removed.insert(item.opID)
                snapped.append((shape, base))
            } else { rings.append(shape) }
        }
        if !rings.isEmpty {
            for item in step.ops {
                let shape: Oval?
                switch item.op {
                case .path(let commands, _, _, _, _): shape = Oval.path(commands)
                case .chain(let samples, _, _): shape = Oval.fit(samples.compactMap(evaluate))
                default: continue
                }
                if let shape, let base = rings.first(where: { $0.coincides(with: shape, allowEstimate: single) }) {
                    removed.insert(item.opID)
                    snapped.append((shape, base))
                }
            }
        }
        for i in step.anchors.indices where !scene.readOnlyPointNames.contains(LessonSafetyValidator.canonicalPointName(step.anchors[i].name)) {
            let anchor = step.anchors[i]
            for (approximation, base) in snapped {
                if let corrected = approximation.snapVertex(anchor.point, to: base) {
                    step.anchors[i].point = corrected
                    points[anchor.name] = corrected
                    changed = true
                    break
                }
            }
        }
        if !preparing {
            let existing = known.filter { $0.origin == .problem && $0.kind == .line && $0.geometry.points.count == 2 }
            for item in step.ops {
                guard case .line(let from, let to, _, _) = item.op, let a = evaluate(from), let b = evaluate(to) else { continue }
                if existing.contains(where: { line in
                    let p = line.geometry.points
                    return (p[0].distance(to: a) < 0.5 && p[1].distance(to: b) < 0.5) ||
                           (p[1].distance(to: a) < 0.5 && p[0].distance(to: b) < 0.5)
                }) { removed.insert(item.opID) }
            }
        }
        if !removed.isEmpty {
            step.ops.removeAll { removed.contains($0.opID) }
            step.assignedVertices = []
            changed = true
        }
        if !preparing && augmentExtensionSegments(in: &step, with: scene) {
            changed = true
        }
        return changed ? step : input
    }

    // MARK: - 延长线虚线自动补齐（foot / along / cross 与 line/focus 二字母线段双重兜底）

    /// 当步骤通过 `.foot` / `.along(t<0 || t>1)` / `.cross` 构造落在已有实线段延长线上的新点（如 `G` 落在 `BC` 延长线上），
    /// 或 `step.line` / `step.focus` 提及与已有实线段共线但尚未连接的线段（如 `FG⊥BG`、`CG`）时，
    /// 自动定位较近实线段端点（如 `C`），在同一步补画虚线延长段 `C -> G`（`dashed: true`），避免辅助点悬空。
    @discardableResult
    static func augmentExtensionSegments(in step: inout LessonStep, with scene: LessonState) -> Bool {
        guard !step.ops.isEmpty || !step.line.isEmpty || !step.focus.isEmpty else { return false }
        guard !step.ops.contains(where: {
            [.clearAI, .erase, .eraseGroup, .eraseRegion, .translate, .rotate, .scale].contains($0.op.kind)
        }), !step.syncActions.contains(where: { $0.op.isCanvasManipulationTool }) else { return false }

        let canon = LessonSafetyValidator.canonicalPointName
        var workingPoints: [String: Point] = [:]
        for (name, pt) in scene.originalPoints where pt.isFinite {
            workingPoints[name] = pt
            workingPoints[canon(name)] = pt
        }
        for (name, pt) in scene.visiblePoints where pt.isFinite {
            workingPoints[name] = pt
            workingPoints[canon(name)] = pt
        }
        for anchor in step.anchors where anchor.point.isFinite {
            let key = canon(anchor.name)
            if workingPoints[anchor.name] == nil { workingPoints[anchor.name] = anchor.point }
            if workingPoints[key] == nil { workingPoints[key] = anchor.point }
        }

        func evaluate(_ expr: LessonPointExpr) -> Point? {
            if case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: workingPoints), pt.isFinite {
                return pt
            }
            return nil
        }

        struct Segment {
            let a: Point
            let b: Point
            let isSolid: Bool
        }

        var solidSegments: [(a: Point, b: Point)] = []
        var allSegments: [Segment] = []

        func recordSegment(_ a: Point, _ b: Point, isSolid: Bool) {
            guard a.isFinite, b.isFinite, a.distance(to: b) >= 4.0 else { return }
            allSegments.append(Segment(a: a, b: b, isSolid: isSolid))
            if isSolid {
                solidSegments.append((a, b))
            }
        }

        for obj in scene.objects.values where obj.status == .completed || obj.status == .retained {
            let pts = obj.geometry.points
            let isSolid = !obj.style.dashed
            switch obj.kind {
            case .line where pts.count >= 2, .arrow where pts.count >= 2:
                recordSegment(pts[0], pts[1], isSolid: isSolid)
            case .poly where pts.count >= 3, .rect where pts.count >= 3:
                for i in pts.indices {
                    recordSegment(pts[i], pts[(i + 1) % pts.count], isSolid: isSolid)
                }
            case .chain where pts.count >= 2:
                for i in 0..<(pts.count - 1) {
                    recordSegment(pts[i], pts[i + 1], isSolid: isSolid)
                }
            default:
                break
            }
        }

        // 先按序推演本步点定义与已有画线，收集所有候选延长构造与已覆盖线段
        var extensionColor: LessonColor = LessonColor(token: .orange)
        struct ConstructionCandidate {
            let name: String
            let point: Point
            let carriers: [(Point, Point)]
        }
        var candidates: [ConstructionCandidate] = []

        for item in step.ops {
            switch item.op {
            case .define(let name, let expr):
                if let pt = evaluate(expr) {
                    workingPoints[name] = pt
                    workingPoints[canon(name)] = pt
                    let carriers = carrierLines(for: expr, evaluate: evaluate)
                    if !carriers.isEmpty {
                        candidates.append(ConstructionCandidate(name: name, point: pt, carriers: carriers))
                    }
                }
            case .point(let name, let expr, let color, _, _):
                if let color { extensionColor = color }
                if let pt = evaluate(expr) {
                    workingPoints[name] = pt
                    workingPoints[canon(name)] = pt
                    let carriers = carrierLines(for: expr, evaluate: evaluate)
                    if !carriers.isEmpty {
                        candidates.append(ConstructionCandidate(name: name, point: pt, carriers: carriers))
                    }
                }
            case .line(let from, let to, let color, let dashed):
                if let color, dashed { extensionColor = color }
                if let a = evaluate(from), let b = evaluate(to) {
                    recordSegment(a, b, isSolid: !dashed)
                }
            case .arrow(let from, let to, _, let dashed):
                if let a = evaluate(from), let b = evaluate(to) {
                    recordSegment(a, b, isSolid: !dashed)
                }
            case .poly(let exprs, _, let dashed):
                let pts = exprs.compactMap(evaluate)
                if pts.count >= 3 {
                    for i in pts.indices {
                        recordSegment(pts[i], pts[(i + 1) % pts.count], isSolid: !dashed)
                    }
                }
            case .chain(let exprs, _, let dashed):
                let pts = exprs.compactMap(evaluate)
                if pts.count >= 2 {
                    for i in 0..<(pts.count - 1) {
                        recordSegment(pts[i], pts[i + 1], isSolid: !dashed)
                    }
                }
            default:
                break
            }
        }

        guard !solidSegments.isEmpty else { return false }

        func pointToLineDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
            let len = a.distance(to: b)
            guard len > 1e-6 else { return .infinity }
            return abs((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / len
        }

        func alreadyConnected(_ p1: Point, _ p2: Point) -> Bool {
            let len = p1.distance(to: p2)
            guard len >= 2.0 else { return true }
            let ux = (p2.x - p1.x) / len
            let uy = (p2.y - p1.y) / len
            // 收集所有与 p1-p2 共线的已有线段投影区间，合并后判断 [0, len] 是否已被完全覆盖
            var intervals: [(Double, Double)] = []
            for seg in allSegments {
                guard pointToLineDistance(seg.a, p1, p2) <= 2.0,
                      pointToLineDistance(seg.b, p1, p2) <= 2.0 else { continue }
                let ta = (seg.a.x - p1.x) * ux + (seg.a.y - p1.y) * uy
                let tb = (seg.b.x - p1.x) * ux + (seg.b.y - p1.y) * uy
                intervals.append((min(ta, tb), max(ta, tb)))
            }
            guard !intervals.isEmpty else { return false }
            intervals.sort { $0.0 < $1.0 }
            var coverStart = -Double.infinity
            var coverEnd = -Double.infinity
            for (lo, hi) in intervals {
                if hi < -2.0 { continue }
                if lo > len + 2.0 { break }
                if coverStart == -Double.infinity {
                    coverStart = lo
                    coverEnd = hi
                } else if lo <= coverEnd + 2.5 {
                    coverEnd = max(coverEnd, hi)
                }
            }
            return coverStart <= 2.0 && coverEnd >= len - 2.0
        }

        func nearestCollinearSolidEndpoint(for newPoint: Point, along carrierA: Point, _ carrierB: Point) -> Point? {
            let len = carrierA.distance(to: carrierB)
            guard len >= 4.0, pointToLineDistance(newPoint, carrierA, carrierB) <= 2.0 else { return nil }
            let ux = (carrierB.x - carrierA.x) / len
            let uy = (carrierB.y - carrierA.y) / len
            let tNew = (newPoint.x - carrierA.x) * ux + (newPoint.y - carrierA.y) * uy

            var collinearSolidEndpoints: [Point] = []
            for seg in solidSegments {
                guard pointToLineDistance(seg.a, carrierA, carrierB) <= 2.0,
                      pointToLineDistance(seg.b, carrierA, carrierB) <= 2.0 else { continue }
                let ta = (seg.a.x - carrierA.x) * ux + (seg.a.y - carrierA.y) * uy
                let tb = (seg.b.x - carrierA.x) * ux + (seg.b.y - carrierA.y) * uy
                let lo = min(ta, tb), hi = max(ta, tb)
                // 若新点落在该实线段内部（非延长线），则无需补画延长线
                if tNew >= lo - 1.5 && tNew <= hi + 1.5 {
                    return nil
                }
                collinearSolidEndpoints.append(seg.a)
                collinearSolidEndpoints.append(seg.b)
            }
            guard !collinearSolidEndpoints.isEmpty else { return nil }
            let nearest = collinearSolidEndpoints.min { $0.distance(to: newPoint) < $1.distance(to: newPoint) }
            guard let endpoint = nearest, endpoint.distance(to: newPoint) >= 4.0 else { return nil }
            return endpoint
        }

        let sortedKnownNames = workingPoints.keys.sorted()
        func exprForPoint(_ pt: Point, preferredName: String? = nil) -> LessonPointExpr {
            if let preferredName, let existing = workingPoints[preferredName], existing.distance(to: pt) < 1.0 {
                return .named(preferredName)
            }
            if let hit = sortedKnownNames.first(where: { (workingPoints[$0]?.distance(to: pt) ?? .infinity) < 1.0 }) {
                return .named(hit)
            }
            return .coordinate(pt)
        }

        var addedOps: [LessonStepOperation] = []

        func appendExtensionIfNeeded(from nearEndpoint: Point, to targetPoint: Point, targetName: String?) {
            guard step.ops.count + addedOps.count < LessonProtocolLimits.maxExternalOpsPerStep else { return }
            guard !alreadyConnected(nearEndpoint, targetPoint) else { return }
            let fromExpr = exprForPoint(nearEndpoint)
            let toExpr = exprForPoint(targetPoint, preferredName: targetName)
            addedOps.append(
                LessonStepOperation(
                    op: .line(from: fromExpr, to: toExpr, color: extensionColor, dashed: true)
                )
            )
            recordSegment(nearEndpoint, targetPoint, isSolid: false)
        }

        // 1. 构造式自动补齐（.foot / .along(t<0 || t>1) / .cross）
        for candidate in candidates {
            for (carrierA, carrierB) in candidate.carriers {
                if let nearEnd = nearestCollinearSolidEndpoint(for: candidate.point, along: carrierA, carrierB) {
                    appendExtensionIfNeeded(from: nearEnd, to: candidate.point, targetName: candidate.name)
                }
            }
        }

        // 2. 双重兜底：解析 step.line 与 step.focus 中的二字母线段引用（如 FG⊥BG、CG、BG）
        var referenceSources: [String] = []
        if !step.line.isEmpty { referenceSources.append(step.line) }
        for focus in step.focus {
            if let t = focus.target, !t.isEmpty { referenceSources.append(t) }
        }
        let scope = LessonFigureScope(state: scene, step: step, points: workingPoints)
        for text in referenceSources {
            for ref in LessonReferenceResolver.scanReferences(in: text)
            where ref.kind == .segment && ref.pointNames.count == 2 {
                let n1 = scope.resolve(canon(ref.pointNames[0]))
                let n2 = scope.resolve(canon(ref.pointNames[1]))
                guard n1 != n2, let p1 = workingPoints[n1], let p2 = workingPoints[n2],
                      p1.distance(to: p2) >= 4.0, !alreadyConnected(p1, p2) else { continue }
                if let nearEnd = nearestCollinearSolidEndpoint(for: p2, along: p1, p2) {
                    appendExtensionIfNeeded(from: nearEnd, to: p2, targetName: n2)
                }
                if let nearEnd = nearestCollinearSolidEndpoint(for: p1, along: p1, p2) {
                    appendExtensionIfNeeded(from: nearEnd, to: p1, targetName: n1)
                }
            }
        }

        guard !addedOps.isEmpty else { return false }
        step.ops.append(contentsOf: addedOps)
        step.assignedVertices = []
        return true
    }

    private static func carrierLines(
        for expr: LessonPointExpr,
        evaluate: (LessonPointExpr) -> Point?
    ) -> [(Point, Point)] {
        switch expr {
        case .foot(_, let lineA, let lineB):
            if let a = evaluate(lineA), let b = evaluate(lineB), a.distance(to: b) >= 4.0 {
                return [(a, b)]
            }
            return []
        case .along(let from, let to, let t) where t < -0.02 || t > 1.02:
            if let a = evaluate(from), let b = evaluate(to), a.distance(to: b) >= 4.0 {
                return [(a, b)]
            }
            return []
        case .cross(let p1, let p2, let p3, let p4):
            var result: [(Point, Point)] = []
            if let a = evaluate(p1), let b = evaluate(p2), a.distance(to: b) >= 4.0 {
                result.append((a, b))
            }
            if let c = evaluate(p3), let d = evaluate(p4), c.distance(to: d) >= 4.0 {
                result.append((c, d))
            }
            return result
        default:
            return []
        }
    }

    // MARK: - 中点仿射不变性确定性纠偏（平面与立体几何均严格成立）

    private static let midpointPointUnit = #"[A-Z](?:[0-9]{1,2}|'{1,2})?"#
    private static let midpointPointTokenRegex = try! NSRegularExpression(pattern: midpointPointUnit)
    private static let midpointSegmentPrefixRegex = try! NSRegularExpression(
        pattern: #"^(?:线段|侧棱|底边|斜边|对角线|棱|弦|边)"#
    )
    private static let midpointPointItem = "(?:点)?\(midpointPointUnit)"
    private static let midpointPointList = "\(midpointPointItem)(?:(?:[、,，]|和|与|及)\(midpointPointItem)){0,5}"
    private static let midpointSegmentItem = "(?:线段|侧棱|底边|斜边|对角线|棱|弦|边)?\(midpointPointUnit)\(midpointPointUnit)"
    private static let midpointSegmentList = "\(midpointSegmentItem)(?:(?:[、,，]|和|与|及)\(midpointSegmentItem)){0,5}"
    private static let midpointPointsFirstRegex = try! NSRegularExpression(
        pattern: "(?<![A-Z0-9'])(\(midpointPointList))(?:分别)?(?:取为|取作|设为|作为|记为|记作|为|是|[:=])(?<![A-Z0-9'△面])(\(midpointSegmentList))(?:边上的?|边|上的?|的)?中点(?![位A-Z0-9'])"
    )
    private static let midpointSegmentsFirstRegex = try! NSRegularExpression(
        pattern: "(?<![A-Z0-9'△面])(\(midpointSegmentList))(?:边上的?|边|上的?|的)?中点(?:分别)?(?:记为|记作|设为|称为|为|是|点)?(\(midpointPointList))(?![A-Z0-9'])"
    )
    private static let midpointSpokenDigitRegex = try! NSRegularExpression(pattern: #"([A-Z])[ \t]*([一二三四五六七八九])"#)
    private static let midpointNegationMarkers = [
        "不是", "不为", "并非", "而非", "非中点", "未必", "不一定", "是否"
    ]
    private static let midpointNonConstructiveMarkers = [
        "假设", "假定", "如果", "证明", "求证", "验证", "判断"
    ]

    /// 当步骤明确声明新增辅助点为已知线段中点，却因拍题双路并行而给出了手估绝对坐标时，
    /// 按仿射不变性对齐到精确中点 `(A + B) * 0.5`；绝不触碰原题/已有点、相对构造点或存在歧义的声明。
    private static func alignDeclaredMidpoints(in step: inout LessonStep, with scene: LessonState) -> Bool {
        guard !step.line.isEmpty || !step.say.isEmpty else { return false }
        let canon = LessonSafetyValidator.canonicalPointName

        var existingPoints: [String: Point] = [:]
        for (name, pt) in scene.visiblePoints where pt.isFinite {
            existingPoints[canon(name)] = pt
        }
        let protectedCanons = Set(existingPoints.keys).union(scene.readOnlyPointNames)
        let symbolicCanons = LessonStepNormalizer.symbolicallyDefinedPointCanons(in: step)

        var workingPoints = existingPoints
        for anchor in step.anchors where anchor.point.isFinite {
            let key = canon(anchor.name)
            if workingPoints[key] == nil { workingPoints[key] = anchor.point }
        }

        let scope = LessonFigureScope(state: scene, step: step, points: scene.visiblePoints)
        let declared = extractDeclaredMidpoints(
            from: [step.line, step.say],
            knownCanons: Set(workingPoints.keys)
        )
        guard !declared.isEmpty else { return false }

        let originalWorkingPoints = workingPoints
        // 仅对本步以绝对坐标（或仅含数字常量的非命名表达式）引入的新点做中点纠偏；支持任意深度链式中点并清除中间脏值。
        var replacements: [String: (old: Point, exact: Point)] = [:]
        let maxPasses = max(2, declared.count)
        for _ in 0..<maxPasses {
            var updatedInPass = false
            for (rawPoint, segment) in declared.sorted(by: { $0.key < $1.key }) {
                let targetCanon = canon(rawPoint)
                guard !protectedCanons.contains(targetCanon), !symbolicCanons.contains(targetCanon) else { continue }
                let endA = canon(scope.resolve(segment.0))
                let endB = canon(scope.resolve(segment.1))
                guard endA != endB, targetCanon != endA, targetCanon != endB,
                      let pA = workingPoints[endA], let pB = workingPoints[endB],
                      pA.distance(to: pB) > 1.0 else { continue }
                let exactMid = (pA + pB) * 0.5
                guard exactMid.isFinite, LessonRect.board550.contains(exactMid) else { continue }

                var currentPoint: Point?
                if let prior = replacements[targetCanon] {
                    currentPoint = prior.old
                } else if let anchor = step.anchors.first(where: { canon($0.name) == targetCanon }) {
                    currentPoint = anchor.point
                } else {
                    for item in step.ops {
                        switch item.op {
                        case .point(let name, let expr, _, _, _) where canon(name) == targetCanon,
                             .define(let name, let expr) where canon(name) == targetCanon:
                            guard !LessonStepNormalizer.isSymbolicConstruction(of: name, expr: expr) else { continue }
                            if case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: originalWorkingPoints) {
                                currentPoint = pt
                            }
                        default: break
                        }
                        if currentPoint != nil { break }
                    }
                }
                guard let oldPoint = currentPoint else { continue }
                if oldPoint.distance(to: exactMid) <= 1.0 {
                    if replacements.removeValue(forKey: targetCanon) != nil {
                        workingPoints[targetCanon] = oldPoint
                        updatedInPass = true
                    }
                    continue
                }
                if replacements[targetCanon]?.exact != exactMid {
                    replacements[targetCanon] = (oldPoint, exactMid)
                    workingPoints[targetCanon] = exactMid
                    updatedInPass = true
                }
            }
            if !updatedInPass { break }
        }
        guard !replacements.isEmpty else { return false }

        for i in step.anchors.indices {
            let key = canon(step.anchors[i].name)
            if let fix = replacements[key] {
                step.anchors[i].point = fix.exact
            }
        }

        // 若某条图元里把旧估算坐标硬编码成了 .coordinate，仅在该坐标不与其他已知点冲突时同步修正。
        let allOtherPoints = originalWorkingPoints.filter { replacements[$0.key] == nil }.values
        let uniqueCoordinateFixes: [(old: Point, exact: Point)] = replacements.values.filter { fix in
            !allOtherPoints.contains { $0.distance(to: fix.old) <= 2.0 }
                && replacements.values.filter({ $0.old.distance(to: fix.old) <= 2.0 }).count == 1
        }
        func rewriteExpr(_ expr: LessonPointExpr) -> LessonPointExpr {
            switch expr {
            case .coordinate(let p):
                if let hit = uniqueCoordinateFixes.first(where: { $0.old.distance(to: p) <= 1.0 }) {
                    return .coordinate(hit.exact)
                }
                return expr
            case .mid(let a, let b): return .mid(rewriteExpr(a), rewriteExpr(b))
            case .foot(let p, let a, let b): return .foot(point: rewriteExpr(p), lineA: rewriteExpr(a), lineB: rewriteExpr(b))
            case .cross(let a, let b, let c, let d): return .cross(p1: rewriteExpr(a), p2: rewriteExpr(b), p3: rewriteExpr(c), p4: rewriteExpr(d))
            case .offset(let p, let dx, let dy): return .offset(rewriteExpr(p), dx: dx, dy: dy)
            case .along(let a, let b, let t): return .along(rewriteExpr(a), rewriteExpr(b), t: t)
            case .perp(let a, let b, let d): return .perp(rewriteExpr(a), rewriteExpr(b), distance: d)
            case .named: return expr
            }
        }

        var opsChanged = false
        for i in step.ops.indices {
            let original = step.ops[i].op
            let updated: LessonDrawOp
            switch original {
            case .define(let name, let expr):
                let key = canon(name)
                if let fix = replacements[key], !LessonStepNormalizer.isSymbolicConstruction(of: name, expr: expr) {
                    updated = .define(name: name, expr: .coordinate(fix.exact))
                } else {
                    updated = .define(name: name, expr: rewriteExpr(expr))
                }
            case .point(let name, let expr, let color, let dx, let dy):
                let key = canon(name)
                if let fix = replacements[key], !LessonStepNormalizer.isSymbolicConstruction(of: name, expr: expr) {
                    if case .named(let ref) = expr, canon(ref) == key,
                       step.anchors.contains(where: { canon($0.name) == key }) {
                        updated = original
                    } else {
                        updated = .point(name: name, at: .coordinate(fix.exact), color: color, dx: dx, dy: dy)
                    }
                } else {
                    updated = .point(name: name, at: rewriteExpr(expr), color: color, dx: dx, dy: dy)
                }
            case .line(let a, let b, let c, let d):
                updated = .line(from: rewriteExpr(a), to: rewriteExpr(b), color: c, dashed: d)
            case .arrow(let a, let b, let c, let d):
                updated = .arrow(from: rewriteExpr(a), to: rewriteExpr(b), color: c, dashed: d)
            case .poly(let pts, let c, let d):
                updated = .poly(points: pts.map(rewriteExpr), color: c, dashed: d)
            case .chain(let pts, let c, let d):
                updated = .chain(points: pts.map(rewriteExpr), color: c, dashed: d)
            case .rightAngle(let p, let v, let q, let c, let s):
                updated = .rightAngle(p: rewriteExpr(p), vertex: rewriteExpr(v), q: rewriteExpr(q), color: c, size: s)
            case .circle(let p, let r, let c, let d):
                let radius: LessonCircleRadius
                if case .through(let q) = r { radius = .through(rewriteExpr(q)) } else { radius = r }
                updated = .circle(center: rewriteExpr(p), radius: radius, color: c, dashed: d)
            case .arc(let p, let r, let a, let b, let c, let d):
                updated = .arc(center: rewriteExpr(p), radius: r, startDeg: a, endDeg: b, color: c, dashed: d)
            case .ring(let p, let rx, let ry, let c, let d):
                updated = .ring(center: rewriteExpr(p), rx: rx, ry: ry, color: c, dashed: d)
            case .rect(let p, let w, let h, let c, let d):
                updated = .rect(origin: rewriteExpr(p), width: w, height: h, color: c, dashed: d)
            case .text(let p, let t, let c, let s):
                updated = .text(at: rewriteExpr(p), text: t, color: c, size: s)
            default:
                updated = original
            }
            if updated != original {
                step.ops[i].op = updated
                opsChanged = true
            }
        }
        if opsChanged { step.assignedVertices = [] }

        for i in step.syncActions.indices where step.syncActions[i].zone == .zoneVisual {
            let target = step.syncActions[i].target
            let isCoordTarget = target?.contains("[") == true
            let hasNameTarget = !isCoordTarget && (target?.range(of: #"[A-Z∠△⊙]"#, options: .regularExpression) != nil)
            if hasNameTarget {
                step.syncActions[i].resolvedPoints = []
                step.syncActions[i].resolvedRect = nil
                continue
            }
            var pointsUpdated = false
            var updatedPoints = step.syncActions[i].resolvedPoints
            for j in updatedPoints.indices {
                if let hit = uniqueCoordinateFixes.first(where: { $0.old.distance(to: updatedPoints[j]) <= 1.0 }) {
                    updatedPoints[j] = hit.exact
                    pointsUpdated = true
                }
            }
            if pointsUpdated {
                step.syncActions[i].resolvedPoints = updatedPoints
                if step.syncActions[i].resolvedRect != nil {
                    step.syncActions[i].resolvedRect = updatedSyncRect(for: updatedPoints)
                }
                if isCoordTarget, let rawTarget = target, !LessonSymbolicTargetResolver.isSourceImageTarget(rawTarget) {
                    step.syncActions[i].target = rewriteCoordinateTarget(rawTarget, fixes: uniqueCoordinateFixes)
                }
            } else if isCoordTarget, let rawTarget = target, !LessonSymbolicTargetResolver.isSourceImageTarget(rawTarget) {
                let rewritten = rewriteCoordinateTarget(rawTarget, fixes: uniqueCoordinateFixes)
                if rewritten != rawTarget {
                    step.syncActions[i].target = rewritten
                }
            }
        }
        return true
    }

    private static let coordPairRegex = try! NSRegularExpression(pattern: #"\[\s*(-?[0-9.]+)\s*,\s*(-?[0-9.]+)\s*\]"#)

    private static func updatedSyncRect(for points: [Point]) -> LessonRect? {
        guard let first = points.first else { return nil }
        if points.count == 1 {
            return LessonRect(x: first.x - 24, y: first.y - 24, width: 48, height: 48)
        }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return LessonRect(x: minX - 16, y: minY - 16, width: max(32, maxX - minX + 32), height: max(32, maxY - minY + 32))
    }

    private static func rewriteCoordinateTarget(_ target: String, fixes: [(old: Point, exact: Point)]) -> String {
        guard !fixes.isEmpty else { return target }
        func fmt(_ v: Double) -> String {
            let r = (v * 100).rounded() / 100
            return r == r.rounded() ? String(Int64(r)) : String(r)
        }
        let result = NSMutableString(string: target)
        let matches = coordPairRegex.matches(in: target, range: NSRange(location: 0, length: result.length))
        for m in matches.reversed() {
            guard let x = Double(result.substring(with: m.range(at: 1))),
                  let y = Double(result.substring(with: m.range(at: 2))) else { continue }
            let pt = Point(x: x, y: y)
            if let hit = fixes.first(where: { $0.old.distance(to: pt) <= 1.0 }) {
                result.replaceCharacters(in: m.range, with: "[\(fmt(hit.exact.x)),\(fmt(hit.exact.y))]")
            }
        }
        return result as String
    }

    private static func splitSentencesPreservingQuestion(_ text: String) -> [(body: String, isQuestion: Bool)] {
        var result: [(String, Bool)] = []
        var current = ""
        for ch in text {
            if "。；;！!\r\n".contains(ch) {
                if !current.isEmpty { result.append((current, false)); current = "" }
            } else if "？?".contains(ch) {
                if !current.isEmpty { result.append((current, true)); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append((current, false)) }
        return result
    }

    private static func extractDeclaredMidpoints(
        from texts: [String],
        knownCanons: Set<String>
    ) -> [String: (String, String)] {
        var resolved: [String: (String, String)] = [:]
        var conflicted = Set<String>()

        func record(point: String, segment: (String, String)) {
            let pair = segment.0 <= segment.1 ? segment : (segment.1, segment.0)
            if let existing = resolved[point] {
                if existing != pair { conflicted.insert(point) }
            } else {
                resolved[point] = pair
            }
        }

        for raw in texts where raw.contains("中点") {
            let normalized = normalizeMidpointText(raw, knownCanons: knownCanons)
            for sentence in splitSentencesPreservingQuestion(normalized) where sentence.body.contains("中点") {
                let compact = sentence.body.filter { !$0.isWhitespace }
                // 疑问句（以 ？/?/吗/呢 结尾）不是作图构造，直接跳过。
                if sentence.isQuestion || compact.hasSuffix("吗") || compact.hasSuffix("呢") { continue }
                let covered = scanMidpointClause(compact, into: record)
                if compact.contains("，") {
                    let ns = compact as NSString
                    var start = 0
                    while start < ns.length {
                        let rest = NSRange(location: start, length: ns.length - start)
                        let comma = ns.range(of: "，", range: rest)
                        let end = comma.location == NSNotFound ? ns.length : comma.location
                        let subRange = NSRange(location: start, length: end - start)
                        if subRange.length > 0 && !covered.contains(where: { NSIntersectionRange($0, subRange).length > 0 }) {
                            let sub = ns.substring(with: subRange)
                            if sub.contains("中点") && !sub.hasSuffix("吗") && !sub.hasSuffix("呢") {
                                _ = scanMidpointClause(sub, into: record)
                            }
                        }
                        start = comma.location == NSNotFound ? ns.length : NSMaxRange(comma)
                    }
                }
            }
        }

        for key in conflicted { resolved.removeValue(forKey: key) }
        return resolved
    }

    private static func normalizeMidpointText(_ raw: String, knownCanons: Set<String>) -> String {
        var s = String(raw.prefix(1200))
            .replacingOccurrences(of: #"\\(?:mathrm|text|mathbf|overline)\{([^{}]+)\}"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\\(?:left|right|[,;!])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "′", with: "'")
            .replacingOccurrences(of: "″", with: "''")
        // 保留全角逗号“，”以区分中文分句与成对枚举；其余全角/下标走 NFKC 统一。
        let placeholder = "\u{E000}"
        s = s.replacingOccurrences(of: "，", with: placeholder)
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: placeholder, with: "，")
        s = s.replacingOccurrences(of: #"([A-Z])_\{?([0-9]{1,2})\}?"#, with: "$1$2", options: .regularExpression)
        let digits = Array("零一二三四五六七八九")
        let ns = NSMutableString(string: s)
        for m in midpointSpokenDigitRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let letter = ns.substring(with: m.range(at: 1))
            let zh = ns.substring(with: m.range(at: 2))
            if let ch = zh.first, let d = digits.firstIndex(of: ch) {
                let candidate = letter + String(d)
                if knownCanons.contains(candidate) {
                    ns.replaceCharacters(in: m.range, with: candidate)
                }
            }
        }
        return ns as String
    }

    @discardableResult
    private static func scanMidpointClause(
        _ clause: String,
        into record: (_ point: String, _ segment: (String, String)) -> Void
    ) -> [NSRange] {
        let ns = clause as NSString
        let full = NSRange(location: 0, length: ns.length)
        var covered: [NSRange] = []

        func hasForbiddenPrefix(before location: Int) -> Bool {
            let prefix = ns.substring(to: location)
            let local = String(prefix.split(separator: "，", omittingEmptySubsequences: false).last ?? Substring(prefix))
            let tail = String(local.suffix(12))
            if midpointNegationMarkers.contains(where: { tail.contains($0) }) { return true }
            if local.hasPrefix("若") || tail.hasSuffix("若") { return true }
            for marker in midpointNonConstructiveMarkers {
                if let range = tail.range(of: marker, options: .backwards) {
                    let after = tail[range.upperBound...]
                    // 若在证明/假设词之后紧跟显式作图动词（如“为证明平行取 F 为中点”），仍视为有效构造。
                    let hasConstructiveAfter = after.contains { "取作令记标".contains($0) }
                        || (marker != "假设" && after.contains("设"))
                    if !hasConstructiveAfter { return true }
                }
            }
            return false
        }

        func hasQuestionSuffix(after range: NSRange) -> Bool {
            let end = NSMaxRange(range)
            guard end < ns.length else { return false }
            let next = ns.substring(with: NSRange(location: end, length: 1))
            return "吗呢？?".contains(next)
        }

        for m in midpointPointsFirstRegex.matches(in: clause, range: full) {
            guard !hasForbiddenPrefix(before: m.range.location), !hasQuestionSuffix(after: m.range) else { continue }
            let pts = parsePointList(ns.substring(with: m.range(at: 1)))
            let segs = parseSegmentList(ns.substring(with: m.range(at: 2)))
            guard !pts.isEmpty, pts.count == segs.count, Set(pts).count == pts.count else { continue }
            covered.append(m.range)
            for (pt, seg) in zip(pts, segs) { record(pt, seg) }
        }

        for m in midpointSegmentsFirstRegex.matches(in: clause, range: full) {
            guard !hasForbiddenPrefix(before: m.range.location), !hasQuestionSuffix(after: m.range) else { continue }
            let segs = parseSegmentList(ns.substring(with: m.range(at: 1)))
            let rawPts = ns.substring(with: m.range(at: 2))
            let pts = parsePointList(rawPts)
            guard !segs.isEmpty, !pts.isEmpty else { continue }
            if pts.count == segs.count && Set(pts).count == pts.count {
                covered.append(m.range)
                for (pt, seg) in zip(pts, segs) { record(pt, seg) }
            } else if segs.count == 1 && pts.count == 2 {
                // 兼容“连接 A₁B₁ 的中点 F 和 D”：仅当动作以连接起头且分隔符为和/与/及时取紧随中点的首个点。
                let before = ns.substring(to: m.range.location)
                let local = String(before.split(separator: "，", omittingEmptySubsequences: false).last ?? Substring(before))
                let isConnect = local.contains("连接") || local.contains("连结")
                if isConnect && !rawPts.contains("、") && !rawPts.contains(",") && !rawPts.contains("，") {
                    covered.append(m.range)
                    record(pts[0], segs[0])
                }
            }
        }
        return covered
    }

    private static func splitMathList(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in raw {
            if "、,，和与及".contains(ch) {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func parsePointList(_ raw: String) -> [String] {
        var result: [String] = []
        for item in splitMathList(raw) {
            let trimmed = item.hasPrefix("点") ? String(item.dropFirst()) : item
            let ns = trimmed as NSString
            let matches = midpointPointTokenRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
            guard matches.count == 1, matches[0].range.length == ns.length else { return [] }
            let name = LessonSafetyValidator.canonicalPointName(trimmed)
            guard VertexLabelAllocator.isVertexName(name) else { return [] }
            result.append(name)
        }
        return result
    }

    private static func parseSegmentList(_ raw: String) -> [(String, String)] {
        var result: [(String, String)] = []
        for item in splitMathList(raw) {
            let nsItem = item as NSString
            let stripped = midpointSegmentPrefixRegex.stringByReplacingMatches(
                in: item, range: NSRange(location: 0, length: nsItem.length), withTemplate: ""
            )
            let ns = stripped as NSString
            let matches = midpointPointTokenRegex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
            guard matches.count == 2,
                  matches[0].range.location == 0,
                  NSMaxRange(matches[0].range) == matches[1].range.location,
                  NSMaxRange(matches[1].range) == ns.length else { return [] }
            let a = LessonSafetyValidator.canonicalPointName(ns.substring(with: matches[0].range))
            let b = LessonSafetyValidator.canonicalPointName(ns.substring(with: matches[1].range))
            guard a != b, VertexLabelAllocator.isVertexName(a), VertexLabelAllocator.isVertexName(b) else { return [] }
            result.append((a, b))
        }
        return result
    }

    /// 旧会话可能只保存了上一轮留下的轮廓，没有保存产生它的动作。只处理 AI 临时层，
    /// 老师的笔迹、保留对象和有意并列的图形都不参与移除。
    static func removeOverlays(in state: inout LessonState) {
        var repeated = Set<String>()
        var base = state
        base.objects = state.objects.filter { $0.value.origin == .problem }
        for item in state.objects.values where item.origin == .aiTemporary {
            let g = item.geometry
            let op: LessonDrawOp
            switch item.kind {
            case .ring:
                guard let c = g.points.first, let rx = g.rx, let ry = g.ry else { continue }
                op = .ring(center: .coordinate(c), rx: rx, ry: ry, color: nil, dashed: false)
            case .path:
                guard let path = g.pathData, case .success(let svg) = LessonPathSanitizer.parseAndRebuild(path) else { continue }
                op = .path(commands: svg.commands, canonicalData: svg.canonicalData,
                           closedPolygon: svg.closedPolygon, color: nil, dashed: false)
            case .line where g.points.count == 2:
                op = .line(from: .coordinate(g.points[0]), to: .coordinate(g.points[1]), color: nil, dashed: false)
            default: continue
            }
            let possible = LessonStep(say: "", ops: [.init(op: op)])
            if align(possible, with: base).ops.isEmpty { repeated.insert(item.objectID) }
        }
        state.objects = state.objects.filter { !repeated.contains($0.key) }
        state.objectOrder.removeAll(where: repeated.contains)
    }
}
