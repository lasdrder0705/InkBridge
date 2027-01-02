import Foundation

/// 角标只依赖同一顶点发出的两条射线，取有符号的小角。画板坐标的 y 向下。
public struct LessonAngleMark: Hashable, Sendable {
    public let vertex: LessonPoint
    public let start: Double
    public let sweep: Double
    public private(set) var radius: Double
    private let length: Double

    public init?(vertex: LessonPoint, from a: LessonPoint, to b: LessonPoint) {
        let u = a - vertex, v = b - vertex
        let turn = atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
        let length = min(hypot(u.x, u.y), hypot(v.x, v.y))
        guard vertex.isFinite, a.isFinite, b.isFinite, length.isFinite, length * 0.3 > 1,
              abs(turn) > 0.002, abs(turn) < .pi - 0.002 else { return nil }
        self.vertex = vertex
        self.length = length
        start = atan2(u.y, u.x)
        sweep = turn
        radius = min(26, length * 0.3)
    }

    init?(_ visual: LessonActiveSyncVisual) {
        guard visual.op == .badgeTag, visual.zone == .zoneVisual,
              visual.targetText?.hasPrefix("∠") == true, visual.points.count == 4 else { return nil }
        self.init(vertex: visual.points[1], from: visual.points[2], to: visual.points[3])
    }

    public func point(_ fraction: Double, offset: Double = 0) -> LessonPoint {
        let t = start + sweep * fraction
        return vertex + LessonPoint(x: cos(t), y: sin(t)) * (radius + offset)
    }

    fileprivate func deviation(_ direction: Double) -> Double {
        let d = direction - (start + sweep * 0.5)
        return abs(atan2(sin(d), cos(d)))
    }

    /// 反向书写、同射线上的另一个点和能唯一解析的单字母角名指向同一角。
    func coincides(with other: Self) -> Bool {
        vertex.distance(to: other.vertex) < 0.01 && abs(abs(sweep) - abs(other.sweep)) < 0.001 &&
            deviation(other.start + other.sweep * 0.5) < 0.001
    }

    fileprivate var maxRadius: Double { length * 0.72 }

    fileprivate mutating func setRadius(_ value: Double) {
        radius = min(maxRadius, value)
    }

    fileprivate func containsSector(of other: Self) -> Bool {
        vertex.distance(to: other.vertex) < 1 &&
            deviation(other.start) <= abs(sweep) * 0.5 + 0.04 &&
            deviation(other.start + other.sweep) <= abs(sweep) * 0.5 + 0.04 &&
            deviation(other.start + other.sweep * 0.5) <= abs(sweep) * 0.5 + 0.04
    }

    fileprivate mutating func separate(from other: Self) {
        guard vertex.distance(to: other.vertex) < 1,
              deviation(other.start + other.sweep * 0.5) <= (abs(sweep) + abs(other.sweep)) / 2 + 0.02 else { return }
        radius = min(length * 0.72, max(radius, other.radius + 12))
    }
}

/// 只加工当前公开帧，不写回题图和用户笔迹。历史回放、讲解与投屏复用同一组标记。
public struct LessonDiagramMark: Hashable, Sendable {
    public enum Shape: Hashable, Sendable {
        case angle(LessonAngleMark)
        case segment(LessonPoint, LessonPoint)
        case region([LessonPoint])
    }

    public enum Ink: CaseIterable, Hashable, Sendable {
        case orange, teal, violet, rose, blue
    }

    public let shape: Shape
    public let ink: Ink

    public static func resolve(_ visuals: [LessonActiveSyncVisual]) -> [String: Self] {
        var result = [String: Self]()
        var angles = [(String, LessonAngleMark)]()
        var used = [(LessonPoint, Ink)]()
        for v in visuals where v.zone == .zoneVisual && v.op == .badgeTag &&
            v.opacity > 0.01 && v.progress > 0 && v.points.allSatisfy(\.isFinite) {
            let p = v.points
            let center: LessonPoint
            let shape: Shape
            if let angle = LessonAngleMark(v) {
                shape = .angle(angle)
                center = angle.vertex
                angles.append((v.id, angle))
            } else if p.count == 3, v.targetText?.hasPrefix("∠") != true, p[1] != p[2] {
                shape = .segment(p[1], p[2])
                center = p[0]
            } else if p.count >= 5, p[1] == p.last {
                shape = .region(Array(p.dropFirst()))
                center = p[0]
            } else { continue }
            // 已出现的颜色不随下一拍重新洗牌。同一顶点和彼此靠近的标记优先错色。
            let inks = Ink.allCases
            let near = Set(used.compactMap { $0.0.distance(to: center) < 100 ? $0.1 : nil })
            let ink = (0..<inks.count).map { inks[(used.count + $0) % inks.count] }
                .first(where: { !near.contains($0) }) ?? inks[used.count % inks.count]
            result[v.id] = Self(shape: shape, ink: ink)
            used.append((center, ink))
        }
        // 小角在内，大角在外，和讲解先后无关；同扫角按标识稳定排序。
        var placed = [LessonAngleMark]()
        for (id, initial) in angles.sorted(by: {
            if abs($0.1.sweep) != abs($1.1.sweep) { return abs($0.1.sweep) < abs($1.1.sweep) }
            return $0.0 < $1.0
        }) {
            guard let ink = result[id]?.ink else { continue }
            var arc = initial
            for other in placed { arc.separate(from: other) }
            result[id] = Self(shape: .angle(arc), ink: ink)
            placed.append(arc)
        }
        return result
    }
}

extension LessonDiagramMark {
    /// 兼容只存了建议字位 / 顶点的旧历史，以及把几何角误写为小学线段图括号的动作。
    /// 图上数值和同值的手工图元只显示一份，保留原始图元供存档、命中与回退。
    public static func preparing(_ snapshot: LessonPresentationSnapshot) -> LessonPresentationSnapshot {
        guard snapshot.photoLayout == .vectorBoard else { return snapshot }
        var result = snapshot
        func needsGeometry(_ v: LessonActiveSyncVisual) -> Bool {
            guard v.zone == .zoneVisual, let target = v.targetText, !target.hasPrefix("row") else { return false }
            return v.op == .arcLabel || (v.op == .badgeTag && v.points.count < 3 && target.count >= 2)
        }
        var candidates: LessonSceneIndex?
        if snapshot.activeSyncVisuals.contains(where: needsGeometry) {
            let scene = index(snapshot)
            candidates = scene
            var visuals = [LessonActiveSyncVisual]()
            for var visual in snapshot.activeSyncVisuals {
                if needsGeometry(visual) { upgrade(&visual, in: scene) }
                if visual.op == .badgeTag, visual.zone == .zoneVisual {
                    LessonActiveSyncVisual.merge(visual, into: &visuals)
                } else { visuals.append(visual) }
            }
            result.activeSyncVisuals = visuals
        }

        let badges = result.activeSyncVisuals.filter {
            $0.zone == .zoneVisual && $0.op == .badgeTag && $0.points.count >= 3 && $0.opacity > 0.01 && $0.progress > 0
        }
        let angles = badges.compactMap(LessonAngleMark.init)
        var hidden = Set<String>()
        func alreadyMarked(_ label: String, _ at: LessonPoint) -> Bool {
            !label.isEmpty && badges.contains {
                $0.contentText == label && ($0.points[0].distance(to: at) < 38 ||
                    (LessonAngleMark($0)?.vertex.distance(to: at) ?? .infinity) < 50)
            }
        }
        // 有的模型既写了点旁的 x，又写了 ∠ABC = x。只有同值且同处的游离文字需要去掉。
        result.activeSyncVisuals.removeAll {
            $0.zone == .zoneVisual && $0.op == .badgeTag && $0.points.count == 1 &&
                alreadyMarked($0.contentText ?? "", $0.points[0])
        }
        var fragments = [(id: String, color: String, a: LessonPoint, b: LessonPoint)]()
        var fittedMarks = [LessonAngleMark]()
        for i in result.visibleObjects.indices {
            let object = result.visibleObjects[i]
            guard object.origin != .user, object.visibleFraction > 0,
                  let first = object.geometry.points.first else { continue }
            if object.kind == .text, let label = object.geometry.text?.filter({ !$0.isWhitespace }),
               alreadyMarked(label, first) {
                hidden.insert(object.objectID)
            } else if object.kind == .arc, let r = object.geometry.radius, r <= 50,
                      let start = object.geometry.startDeg, let end = object.geometry.endDeg, abs(end - start) < 180 {
                if angles.contains(where: {
                    $0.vertex.distance(to: first) < 2 &&
                        $0.deviation(start * .pi / 180) < abs($0.sweep) * 0.5 + 0.14 &&
                        $0.deviation(end * .pi / 180) < abs($0.sweep) * 0.5 + 0.14
                }) { hidden.insert(object.objectID) }
            } else if object.kind == .line, !angles.isEmpty, object.geometry.points.count == 2,
                      first.distance(to: object.geometry.points[1]) < 40,
                      !object.geometry.vertexNames.contains(where: { $0 != nil }) {
                fragments.append((object.objectID, object.style.colorHex, first, object.geometry.points[1]))
            } else if object.kind == .chain, !object.geometry.isClosed,
                      (3...12).contains(object.geometry.points.count),
                      !object.geometry.vertexNames.contains(where: { $0 != nil }) {
                let points = object.geometry.points
                if angles.contains(where: { $0.covers(points) }) {
                    hidden.insert(object.objectID)
                } else {
                    // 尚未讲到数值时也把原题上用少量采样点画的角弧吸附回两条真实射线。
                    if candidates == nil { candidates = index(snapshot) }
                    if let scene = candidates, let fitted = fittedArc(points, in: scene, placed: &fittedMarks) {
                        if angles.contains(where: { $0.containsSector(of: fitted.mark) }) {
                            hidden.insert(object.objectID)
                            fittedMarks.removeLast()
                        } else {
                            result.visibleObjects[i].kind = .arc
                            result.visibleObjects[i].geometry = fitted.geometry
                        }
                    }
                }
            }
        }
        // 有些短角标是相接的两三笔 line。孤立短线、不同色图元和有点名的边仍然保留。
        for (i, first) in fragments.enumerated() {
            for second in fragments.dropFirst(i + 1) where first.color == second.color {
                let start = min(first.a.distance(to: second.a), first.a.distance(to: second.b)) < 1
                let joint = start ? first.a : first.b
                guard min(joint.distance(to: second.a), joint.distance(to: second.b)) < 1 else { continue }
                let path = [start ? first.b : first.a, joint, joint.distance(to: second.a) < 1 ? second.b : second.a]
                if angles.contains(where: { $0.covers(path) }) {
                    hidden.insert(first.id)
                    hidden.insert(second.id)
                }
            }
        }
        result.visibleObjects.removeAll { hidden.contains($0.objectID) }
        result.penTips.removeAll { hidden.contains($0.objectID) }
        return result
    }

    private static func index(_ snapshot: LessonPresentationSnapshot) -> LessonSceneIndex {
        var scene = LessonSceneIndex(requireConstructedEdges: false)
        for label in snapshot.visibleVertexLabels {
            scene.points[LessonSafetyValidator.canonicalPointName(label.name)] = label.vertex
        }
        for object in snapshot.visibleObjects where object.visibleFraction >= 1 &&
            object.status != .rejected && object.status != .erased && object.origin != .user {
            var p = object.geometry.points
            for (name, point) in zip(object.geometry.vertexNames, p) {
                if let name { scene.points[LessonSafetyValidator.canonicalPointName(name)] = point }
            }
            guard [.line, .arrow, .poly, .chain, .rect].contains(object.kind), p.count >= 2 else { continue }
            if object.kind == .poly || object.kind == .rect { p.append(p[0]) }
            for (a,b) in zip(p, p.dropFirst()) { scene.edges.append(.init(a: a, b: b)) }
        }
        return scene
    }

    private static func upgrade(_ visual: inout LessonActiveSyncVisual, in scene: LessonSceneIndex) {
        guard var target = visual.targetText, !target.isEmpty, !target.hasPrefix("row") else { return }
        if target.lowercased().hasPrefix("angle:") { target = "∠" + target.dropFirst(6) }
        let tokens = LessonReferenceResolver.scanReferences(in: target)
        guard tokens.count == 1, let token = tokens.first,
              token.kind == .angle || (visual.op == .badgeTag && [.segment, .polygon].contains(token.kind)) else { return }
        let names = token.pointNames
        let label = LessonReferenceResolver.displayLabel(kind: token.kind, pointNames: names, objectID: nil)
        let ref = LessonReference(key: label, label: label, kind: token.kind, pointNames: names)
        guard let resolved = LessonReferenceResolver.resolve(ref, in: scene), resolved.certainty == .exact else { return }
        let p = resolved.points
        if token.kind == .angle, p.count == 3, let arc = LessonAngleMark(vertex: p[1], from: p[0], to: p[2]) {
            visual.points = [arc.point(0.5, offset: 15), p[1], p[0], p[2]]
            visual.op = .badgeTag
            visual.targetText = label
        } else if let preferred = visual.points.first {
            if token.kind == .segment, p.count == 2 { visual.points = [preferred] + p }
            if token.kind == .polygon, p.count >= 3 { visual.points = [preferred] + p + [p[0]] }
        }
    }

    private static func fittedArc(
        _ points: [LessonPoint], in scene: LessonSceneIndex, placed: inout [LessonAngleMark]
    ) -> (geometry: LessonObjectGeometry, mark: LessonAngleMark)? {
        guard points.count >= 3, let a = points.first, let b = points.last, a.distance(to: b) < 120 else { return nil }
        let vertices = scene.points.compactMap { name, vertex -> (name: String, point: LessonPoint, distance: Double)? in
            let distance = points.map { $0.distance(to: vertex) }.min() ?? .infinity
            return (distance >= 4 && distance <= 52) ? (name, vertex, distance) : nil
        }.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.name < $1.name
        }
        for (_, vertex, near) in vertices {
            guard let sample = LessonAngleMark(vertex: vertex, from: a, to: b),
                  sample.covers(points) else { continue }
            let radii = points.map { vertex.distance(to: $0) }
            let far = radii.max() ?? near
            let average = radii.reduce(0, +) / Double(radii.count)
            // 两端都必须在可见射线上；平行箭头、普通折线和直角小方框不能变成圆弧。
            func snap(_ point: LessonPoint) -> LessonPoint? {
                let targetAngle = atan2(point.y - vertex.y, point.x - vertex.x)
                var best = 0.34
                var found: LessonPoint?
                for edge in scene.edges where edge.a.distance(to: vertex) + edge.b.distance(to: vertex) <
                    edge.a.distance(to: edge.b) + 0.25 {
                    for end in [edge.a, edge.b] where end.distance(to: vertex) > near {
                        let direction = atan2(end.y - vertex.y, end.x - vertex.x)
                        let error = abs(atan2(sin(direction - targetAngle), cos(direction - targetAngle)))
                        if error < best { best = error; found = end }
                    }
                }
                return found
            }
            guard let start = snap(a), let end = snap(b),
                  var arc = LessonAngleMark(vertex: vertex, from: start, to: end) else { continue }
            let baseRadius = far > near * 1.45 ? near : average
            var radius = min(max(baseRadius, 12), min(36, arc.maxRadius))
            // 同角双弧或同顶点重叠弧保持清晰同心间距，避免重合粘连。
            for existing in placed where existing.vertex.distance(to: vertex) < 1 &&
                existing.deviation(arc.start + arc.sweep * 0.5) <= (abs(existing.sweep) + abs(arc.sweep)) * 0.5 + 0.02 {
                if abs(radius - existing.radius) < 6 {
                    radius = min(arc.maxRadius, existing.radius + 6)
                }
            }
            arc.setRadius(radius)
            placed.append(arc)
            return (
                .init(points: [vertex], radius: radius, startDeg: arc.start * 180 / .pi,
                      endDeg: (arc.start + arc.sweep) * 180 / .pi),
                arc
            )
        }
        return nil
    }
}

private extension LessonAngleMark {
    /// 识别 3 点构成的 90° 直角方框 `∟`，避免在放宽短弧半径容差时误吞或误转为圆弧。
    static func isRightAngleSquare(_ points: [LessonPoint], around vertex: LessonPoint) -> Bool {
        guard points.count == 3 else { return false }
        let p0 = points[0], p1 = points[1], p2 = points[2]
        let u = p0 - vertex, v = p2 - vertex
        let lu = hypot(u.x, u.y), lv = hypot(v.x, v.y)
        guard lu > 2, lv > 2 else { return false }
        let vertexCos = abs(u.x * v.x + u.y * v.y) / (lu * lv)
        guard vertexCos < 0.16 else { return false }
        let e0 = p0 - p1, e2 = p2 - p1
        let le0 = hypot(e0.x, e0.y), le2 = hypot(e2.x, e2.y)
        guard le0 > 2, le2 > 2 else { return false }
        let cornerCos = abs(e0.x * e2.x + e0.y * e2.y) / (le0 * le2)
        guard cornerCos < 0.20 else { return false }
        let expectedCorner = vertex + u + v
        return p1.distance(to: expectedCorner) <= max(2.5, (lu + lv) * 0.14)
    }

    /// 只认以角顶点为圆心、沿角域单向扫过的短折线。保留平行箭头、普通连线与直角方框。
    func covers(_ points: [LessonPoint]) -> Bool {
        guard points.count >= 3, !Self.isRightAngleSquare(points, around: vertex) else { return false }
        let radii = points.map { vertex.distance(to: $0) }
        guard let near = radii.min(), let far = radii.max(),
              near >= 4, near <= 52, far <= 72, far <= near * 2.6 else { return false }
        var previous: Double?
        var turn = 0.0
        for p in points {
            let direction = atan2(p.y - vertex.y, p.x - vertex.x)
            guard deviation(direction) <= abs(sweep) * 0.5 + 0.34 else { return false }
            if let previous {
                let delta = atan2(sin(direction - previous), cos(direction - previous))
                if delta * turn < -0.002 { return false }
                turn += delta
            }
            previous = direction
        }
        return abs(turn) >= 0.1 && abs(turn) <= .pi
    }
}
