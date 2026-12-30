import Foundation

/// 拍题的两路模型可能分别用 ring、采样折线和贝塞尔曲线描述同一对象。
/// 在落笔前把对同一椭圆的重复描述对齐到题面，保留新辅助线和确实要比较的其他图形。
enum LessonDiagramReconciliation {
    private typealias Point = LessonPoint

    /// 题面的点、线和后续讲解的锚点必须共用同一组坐标，避免高亮仍落在修正前的位置。
    static func alignGivenGeometry(in state: inout LessonState) {
        guard state.source.photoLayout == .vectorBoard,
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
        guard scene.source.photoLayout == .vectorBoard, !input.ops.isEmpty else { return input }
        let known = scene.objects.values.filter {
            $0.status == .completed || $0.status == .retained
        }
        var points = scene.visiblePoints
        for a in input.anchors where points[a.name] == nil { points[a.name] = a.point }
        func evaluate(_ expr: LessonPointExpr) -> Point? {
            if case .success(let point) = LessonPointEvaluator.evaluate(expr, points: points) { return point }
            return nil
        }
        var rings = known.compactMap(oval)
        let explicit = input.ops.compactMap { item -> Oval? in
            guard case .ring(let expr, let rx, let ry, _, _) = item.op, let p = evaluate(expr) else { return nil }
            return Oval(p, rx, ry)
        }
        let context = [scene.activeQuestion ?? "", input.say, input.line, scene.problemText].joined(separator: " ")
        let comparing = ["另一个椭圆", "另一条椭圆", "再画", "新椭圆", "第二个椭圆", "两个椭圆", "两条椭圆",
                         "第二条椭圆", "椭圆组", "同心", "平移", "旋转", "比较", "对比", "椭圆一", "椭圆二"]
            .contains(where: context.contains)
        let single = !comparing && context.contains("椭圆") && rings.count <= 1 && explicit.count <= 1
        var removed = Set<String>()
        var snapped: [(Oval, Oval)] = []
        for item in input.ops {
            guard case .ring(let expr, let rx, let ry, _, _) = item.op, let p = evaluate(expr),
                  let shape = Oval(p, rx, ry) else { continue }
            if let base = rings.first(where: { $0.coincides(with: shape, allowEstimate: single) }) {
                removed.insert(item.opID)
                snapped.append((shape, base))
            } else { rings.append(shape) }
        }
        if !rings.isEmpty {
            for item in input.ops {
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
        var step = input
        for i in step.anchors.indices where !scene.readOnlyPointNames.contains(step.anchors[i].name) {
            let anchor = step.anchors[i]
            for (approximation, base) in snapped {
                if let corrected = approximation.snapVertex(anchor.point, to: base) {
                    step.anchors[i].point = corrected
                    points[anchor.name] = corrected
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
        guard !removed.isEmpty else { return input }
        step.ops.removeAll { removed.contains($0.opID) }
        step.assignedVertices = []
        return step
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
