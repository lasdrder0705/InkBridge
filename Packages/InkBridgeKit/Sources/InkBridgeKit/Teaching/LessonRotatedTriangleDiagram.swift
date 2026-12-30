import Foundation

/// 两块共用直角顶点的等腰直角三角板。只在题干明确给出转轴、四条边长及内点时校正。
public enum LessonRotatedTriangleDiagram {
    private typealias Point = LessonPoint

    public static func correctedPoints(
        statement: String, points: [String: LessonPoint]
    ) -> [String: LessonPoint] {
        guard points.count >= 5, statement.contains("旋转"), statement.count <= 2400 else { return points }
        let text = LessonDiagramReconstruction.normalized(statement)
        guard let turn = text.firstMatch(of: #/绕着?点?([A-Z])点?旋转/#),
              let inside = text.firstMatch(of: #/([A-Z])(?:始终|一直)?(?:在|位于)(?:Rt)?(?:△|三角形)([A-Z]{3})的?内/#)
        else { return points }
        let c = String(turn.1), p = String(inside.1)
        let outer = inside.2.map(String.init).filter { $0 != c }
        guard outer.count == 2, Set(outer + [c, p]).count == 4 else { return points }
        var a = outer[0], b = outer[1]
        let facts = LessonDiagramMeasurements.facts(in: statement)
        var radii = [String: Double](), units = Set<String>()
        for fact in facts where fact.target.count == 2 && fact.target.contains(c) {
            let name = fact.target.replacingOccurrences(of: c, with: "")
            guard name.count == 1, VertexLabelAllocator.isVertexName(name),
                  let measure = fact.value.wholeMatch(of: #/([0-9]+(?:\.[0-9]+)?)(cm|mm|dm|km|m|厘米|毫米|分米|千米|米)?/#),
                  let r = Double(measure.1), r.isFinite, r > 0, radii[name] == nil || radii[name] == r else { return points }
            radii[name] = r
            units.insert(String(measure.2 ?? ""))
        }
        guard units.count == 1, radii.count == 4, let major = radii[a], major == radii[b],
              let minor = radii[p], minor < major,
              let q = radii.keys.first(where: { ![a, b, p].contains($0) }), radii[q] == minor else { return points }

        func angles(_ first: String, _ last: String) -> Set<String> {
            let names = ["∠" + first + c + last, "∠" + last + c + first]
            return Set(facts.filter { names.contains($0.target) }.map(\.value))
        }
        let smallAngles = angles(p, q)
        let pivot = text.firstMatch(of: #/直角顶点(?:放在|放到|位于|落在|在|为|是)点?([A-Z])/#)
        let rightBoard = text.contains("等腰直角三角板") && (pivot.map { String($0.1) == c } ??
            text.matches(of: #/三角板([A-Z]{3})/#).contains { Set($0.1.map(String.init)) == [c, p, q] })
        guard angles(a, b) == ["90°"], smallAngles == ["90°"] || (smallAngles.isEmpty && rightBoard) else { return points }

        // 共线是分图条件。只对它所在的图号生效，不能把后一道小问提前画在第一幅图上。
        let figures = text.matches(of: #/图\(?([一二三四五六七八九]|[0-9]{1,2})\)?/#)
        func groupNumber(_ digits: Substring) -> String { digits.compactMap(\.wholeNumberValue).map(String.init).joined() }
        let lines = text.matches(of: #/([A-Z])[、,与和]?([A-Z])[、,与和]?([A-Z])(?:三?点)?(?:共线|(?:在|位于)同一条?直线上?)/#)
        guard lines.count <= 1 else { return points }
        var lineFigure: String?
        if let line = lines.first {
            let names = Set([String(line.1), String(line.2), String(line.3)])
            if names == [b, p, q] { swap(&a, &b) }
            guard names == [a, p, q] else { return points }
            lineFigure = figures.last(where: { $0.range.upperBound <= line.range.lowerBound }).map { groupNumber($0.1) }
            guard lineFigure != nil || figures.isEmpty else { return points }
        }
        let keys = Dictionary(grouping: points.keys, by: LessonSafetyValidator.canonicalPointName)
        var result = points
        for suffix in Set(figures.map { groupNumber($0.1) }).union([""]) {
            let names = [a, b, c, p, q].compactMap { name -> String? in
                guard let matches = keys[name + suffix], matches.count == 1 else { return nil }
                return matches.first
            }
            let group = names.compactMap { points[$0] }
            let collinear = !lines.isEmpty && (figures.isEmpty || lineFigure == (suffix.isEmpty ? "1" : suffix))
            guard group.count == 5, group.allSatisfy({ LessonRect.board550.contains($0) }),
                  let corrected = fit(group, ratio: minor / major, collinear: collinear) else { continue }
            for (name, value) in zip(names.dropFirst(2), corrected) {
                if let old = points[name], old.distance(to: value) > 1e-8 { result[name] = value }
            }
        }
        return result
    }

    private static func fit(_ group: [Point], ratio: Double, collinear: Bool) -> [Point]? {
        let a = group[0], b = group[1], oldCenter = group[2]
        func dot(_ x: Point, _ y: Point) -> Double { x.x * y.x + x.y * y.y }
        func quarter(_ x: Point) -> Point { Point(x: -x.y, y: x.x) }
        // 保留原斜边和顶点所在一侧。斜边中点到直角顶点的长度恰为斜边的一半。
        let midpoint = (a + b) * 0.5, normal = quarter(b - a) * 0.5
        let side = dot(oldCenter - midpoint, normal)
        guard abs(side) > 1 else { return nil }
        let center = midpoint + normal * (side > 0 ? 1 : -1)
        let leg = center.distance(to: a), radius = leg * ratio
        guard radius > 1 else { return nil }
        let u = (a - center) * (1 / leg), v = (b - center) * (1 / leg)
        func inside(_ point: Point) -> Bool {
            let x = dot(point - center, u), y = dot(point - center, v)
            return x > 0 && y > 0 && x + y < leg
        }

        let p: Point, q: Point
        if collinear {
            // 垂足 H 是小斜边中点。CH ⟂ AH，故 CH 在 CA 方向的投影为 CH²/CA。
            let h = radius / sqrt(2), t = h / leg
            let foot = center + (u * t + v * sqrt(1 - t * t)) * h
            let half = (foot - a) * (h / foot.distance(to: a))
            p = foot - half
            q = foot + half
        } else {
            // 将第二条半径反转 90° 后与第一条求和，最小化原图两向量的总平方偏差。
            let x = group[3] - oldCenter, y = group[4] - oldCenter
            let cross = dot(quarter(x), y)
            guard abs(cross) > 1 else { return nil }
            let sign = cross > 0 ? 1.0 : -1.0
            let average = x - quarter(y) * sign
            let direction = average * (radius / average.distance(to: .zero))
            p = center + direction
            q = center + quarter(direction) * sign
        }
        let corrected = [center, p, q]
        guard inside(p), corrected.allSatisfy({ LessonRect.board550.contains($0) }) else { return nil }
        return corrected
    }
}
