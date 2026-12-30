import Foundation

/// 仅补本拍已提及、能在原椭圆上确定的构造。既不读将来的步骤，也不另起一张图。
public enum LessonDiagramContinuation {
    private typealias Diagram = LessonDiagramReconstruction.Diagram
    private typealias Ellipse = LessonDiagramReconstruction.Ellipse
    private typealias Point = LessonPoint

    public static func augment(_ step: LessonStep, in state: LessonState) -> LessonStep {
        guard state.objects.values.contains(where: { $0.kind == .ring }) || step.ops.contains(where: { $0.op.kind == .ring }),
              !step.ops.contains(where: { [.clearAI, .erase, .eraseGroup, .eraseRegion, .translate, .rotate, .scale].contains($0.op.kind) }),
              !step.syncActions.contains(where: { $0.op.isCanvasManipulationTool }),
              let request = Request(step) else { return step }

        // 排队中的已知对象只注入在私有副本里，未必出现在公开的 objectOrder 中。
        var frame = state
        frame.visiblePoints.merge(state.originalPoints) { visible, _ in visible }
        frame.objectOrder = state.objects.compactMap { id, object in
            guard object.visibleFraction >= 1 - 1e-6, object.status == .completed || object.status == .retained else { return nil }
            return id
        }
        let scene = LessonReducer.buildSceneIndex(from: frame)
        var diagram = Diagram(step, knownPoints: scene.points)
        for object in scene.objects.values where object.kind == .ring {
            let g = object.geometry
            guard let center = g.points.first, let rx = g.rx, let ry = g.ry else { continue }
            diagram.rings.append(Ellipse(center: center, rx: rx, ry: ry))
        }
        guard let ring = diagram.rings.first, min(ring.rx, ring.ry) > 8, abs(ring.rx - ring.ry) > 0.1,
              diagram.rings.allSatisfy({ $0.center.distance(to: ring.center) < 1 &&
                  abs($0.rx - ring.rx) < 1 && abs($0.ry - ring.ry) < 1 }) else { return step }
        let extent = Point(x: ring.rx, y: ring.ry)
        guard LessonRect.board550.contains(ring.center - extent), LessonRect.board550.contains(ring.center + extent) else { return step }
        // 箭头是坐标轴。落在整条轴上的底边、半轴仍可单独用一段彩色线标明。
        diagram.edges = scene.edges.compactMap { edge in
            if let id = edge.objectID, scene.objects[id]?.kind == .arrow { return nil }
            return (edge.a, edge.b)
        }
        for visual in state.persistentSyncVisuals where !visual.ephemeral && visual.points.count == 2 &&
            (visual.op == .drawSegment || visual.op == .drawAuxLine) {
            diagram.edges.append((visual.points[0], visual.points[1]))
        }
        switch request {
        case .area:
            diagram.indexEdges()
            addSemiaxes(ring, to: &diagram)
        case .triangle(let vertex, let markAngle):
            guard addTriangle(vertex: vertex, markAngle: markAngle, ellipse: ring, in: scene, to: &diagram) else { return step }
        }
        guard diagram.step.ops.count <= LessonProtocolLimits.maxExternalOpsPerStep,
              diagram.step.anchors.count <= LessonProtocolLimits.maxAnchorCount else { return step }
        if step.ops != diagram.step.ops { diagram.step.assignedVertices = [] }
        return diagram.step
    }

    private enum Request {
        case area
        case triangle(vertex: String?, markAngle: Bool)

        init?(_ step: LessonStep) {
            var parts = [step.say, step.line]
            func includeTriangle(_ points: [LessonPointExpr], angle: Bool) {
                guard points.count == 3 else { return }
                let names = points.compactMap { expr -> String? in
                    if case .named(let name) = expr { return name }
                    return nil
                }
                if names.count == 3 { parts.append((angle ? "∠" : "△") + names.joined()) }
            }
            for focus in step.focus {
                if let target = focus.target { parts.append(target) }
                if let points = focus.points { includeTriangle(points, angle: focus.kind == .angle) }
            }
            for item in step.ops {
                if case .poly(let points, _, _) = item.op { includeTriangle(points, angle: false) }
            }
            for action in step.syncActions {
                if action.zone == .zoneVisual, let target = action.target { parts.append(target) }
                if action.op == .writeFormulaTokens { parts.append(action.contentText ?? action.contentTokens.joined()) }
            }
            // 题干、旧板书与后续预告都不是本拍的绘图指令。
            let text = LessonDiagramReconstruction.normalized(parts.joined(separator: "；"))
                .replacingOccurrences(of: #"(?:下一步|稍后|待会|后面再|先不|暂不|不用画|不要画)[^;。]*"#,
                                      with: "", options: .regularExpression)
                .replacingOccurrences(of: #"F(?:下标|_)?一"#, with: "F1", options: .regularExpression)
                .replacingOccurrences(of: #"F(?:下标|_)?二"#, with: "F2", options: .regularExpression)
                .replacingOccurrences(of: "angle:", with: "∠")
            guard !text.contains("双曲线") && !text.contains("抛物线") else { return nil }
            var vertices = Set<String>()
            var angle = false
            for ref in LessonReferenceResolver.scanReferences(in: text) where ref.pointNames.count == 3 {
                let names = ref.pointNames
                guard names.contains("F1"), names.contains("F2"),
                      let vertex = names.first(where: { $0 != "F1" && $0 != "F2" }),
                      VertexLabelAllocator.isVertexName(vertex) else { continue }
                if ref.kind == .angle && names[1] == vertex {
                    angle = true
                } else if ref.kind != .polygon { continue }
                vertices.insert(vertex)
            }
            guard vertices.count <= 1 else { return nil }
            if let vertex = vertices.first {
                self = .triangle(vertex: vertex, markAngle: angle)
            } else if text.contains("焦点三角形") || (text.contains("两个焦点") &&
                        (text.contains("围成的三角形") || text.contains("组成的三角形"))) {
                let point = LessonReferenceResolver.scanReferences(in: text).first {
                    $0.kind == .point && $0.prefix == "点" && $0.pointNames.first != "F1" && $0.pointNames.first != "F2"
                }
                self = .triangle(vertex: point?.pointNames.first, markAngle: false)
            } else if text.range(of: #"椭圆(?:本身)?的?面积|(?:π|\\pi)(?:[·×*]|\\times)?a(?:[·×*]|\\times)?b"#,
                                 options: .regularExpression) != nil {
                self = .area
            } else { return nil }
        }
    }

    private static func addSemiaxes(_ ring: Ellipse, to diagram: inout Diagram) {
        for vector in [Point(x: ring.rx, y: 0), Point(x: 0, y: -ring.ry)] {
            let ends = [ring.center + vector, ring.center - vector]
            guard !ends.contains(where: { diagram.hasEdge(ring.center, $0) }) else { continue }
            let end = ends.first { p in diagram.points.values.contains { $0.distance(to: p) < 1 } } ?? ends[0]
            // 两点折线不会让自动命名器为无名轴端凭空分配字母。
            diagram.add(.chain(points: [.coordinate(ring.center), .coordinate(end)], color: .defaultBlue, dashed: false))
        }
    }

    private static func addTriangle(
        vertex requested: String?, markAngle: Bool, ellipse ring: Ellipse, in scene: LessonSceneIndex, to diagram: inout Diagram
    ) -> Bool {
        let horizontal = ring.rx > ring.ry
        let c = sqrt(abs(ring.rx * ring.rx - ring.ry * ring.ry))
        let offset = horizontal ? Point(x: c, y: 0) : Point(x: 0, y: c)
        var f1 = ring.center - offset, f2 = ring.center + offset
        // 焦点的编号顺序可以与常见约定相反，沿用已经作出的标记。
        if let p = diagram.points["F1"] ?? diagram.points["F2"].map({ ring.center * 2 - $0 }),
           p.distance(to: f2) < p.distance(to: f1) { swap(&f1, &f2) }
        for (name, focus) in [("F1", f1), ("F2", f2)] {
            if let p = diagram.points[name], p.distance(to: focus) > 1 { return false }
        }
        f1 = diagram.points["F1"] ?? f1
        f2 = diagram.points["F2"] ?? f2
        func onCurve(_ p: Point) -> Bool {
            let v = p - ring.center
            let radius = hypot(v.x / ring.rx, v.y / ring.ry)
            let height = horizontal ? v.y : v.x
            return abs(radius - 1) * max(ring.rx, ring.ry) <= 1 && abs(height) > 1
        }
        var vertex = requested ?? "P"
        let apex: Point
        if let p = diagram.points[vertex] {
            // 已经指明的点既不能强行移位，也不能误拿别的图里的同名点。
            guard onCurve(p) else { return false }
            apex = p
        } else {
            // 没有指定顶点名时，优先复用已存在的焦点三角形。不能把已命名的 Q 也标为 P。
            var candidates = Set<Point>()
            let existing = diagram.edges
            diagram.indexEdges()
            for (a, b) in diagram.edges {
                if onCurve(a) && min(b.distance(to: f1), b.distance(to: f2)) <= 1 { candidates.insert(a) }
                if onCurve(b) && min(a.distance(to: f1), a.distance(to: f2)) <= 1 { candidates.insert(b) }
            }
            diagram.edges = existing
            if candidates.count == 1, let p = candidates.first,
               let name = diagram.points.first(where: { $0.value.distance(to: p) < 1 })?.key {
                if requested == nil && VertexLabelAllocator.isVertexName(name) { vertex = name }
                else { candidates.removeAll() }
            }
            if candidates.count == 1, let p = candidates.first { apex = p }
            else { apex = illustrationPoint(on: ring, avoiding: Array(diagram.points.values)) }
        }
        for (name, point) in [(vertex, apex), ("F1", f1), ("F2", f2)] {
            guard scene.point(named: name) == nil else { continue }
            if !diagram.step.anchors.contains(where: { diagram.canonical($0.name) == name }) {
                diagram.step.anchors.append(.init(name: name, point: point))
            }
            diagram.points[name] = point
            diagram.labels.insert(name)
        }
        diagram.indexEdges()
        diagram.labelPoints()
        diagram.connect(vertex, "F1")
        diagram.connect("F1", "F2")
        diagram.connect("F2", vertex)
        guard markAngle else { return true }
        let hasArc = scene.objects.values.contains {
            $0.kind == .arc && ($0.geometry.points.first?.distance(to: apex) ?? .infinity) < 1
        } || diagram.step.ops.contains {
            if case .arc(let center, _, _, _, _, _) = $0.op, let p = diagram.value(center) { return p.distance(to: apex) < 1 }
            return false
        }
        if !hasArc && !diagram.step.syncActions.contains(where: { $0.op == .arcLabel }) {
            let a = f1 - apex, b = f2 - apex
            let start = atan2(a.y, a.x)
            let sweep = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
            let radius = min(26, min(apex.distance(to: f1), apex.distance(to: f2)) * 0.3)
            if radius > 1 && abs(sweep) > 0.002 && abs(sweep) < .pi - 0.002 {
                diagram.add(.arc(center: .named(vertex), radius: radius, startDeg: start * 180 / .pi,
                                 endDeg: (start + sweep) * 180 / .pi, color: LessonColor(token: .orange), dashed: false))
            }
        }
        return true
    }

    /// 没有指定 P 时，在椭圆上选择一个不退化、与既有点及画板边缘留有空隙的示意位置。
    private static func illustrationPoint(on ring: Ellipse, avoiding points: [Point]) -> Point {
        let board = LessonRect.board550
        var best = -Double.infinity, chosen = ring.center
        for i in 0..<24 where !i.isMultiple(of: 6) {
            let t = Double(i) * .pi / 12
            let p = ring.center + Point(x: ring.rx * cos(t), y: ring.ry * sin(t))
            let margin = min(p.x, p.y, board.maxX - p.x, board.maxY - p.y)
            let clearance = points.map { $0.distance(to: p) }.min() ?? .infinity
            let height = abs(ring.rx > ring.ry ? sin(t) : cos(t))
            let score = min(margin, 35) + min(clearance, 80) + 30 * height * abs(sin(2 * t))
            if score > best { best = score; chosen = p }
        }
        return chosen
    }
}
