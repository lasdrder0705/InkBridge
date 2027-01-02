import Foundation

/// 备图阶段只构造题面给出的关系。几何图元和后续高亮引用同一组画板点。
public enum LessonDiagramReconstruction {
    /// 直传拍题只给模型明确提供的坐标排布点名，不解析题干，也不补点、补线或改坐标。
    static func labelSuppliedPoints(_ draft: LessonStep, known: [String: LessonPoint]) -> LessonStep {
        var diagram = Diagram(draft, knownPoints: known)
        let names = Set(diagram.points.keys)
        diagram.labels = names
        diagram.step.ops.removeAll { item in
            guard case .text(_, let label, _, _) = item.op else { return false }
            return names.contains(LessonSafetyValidator.canonicalPointName(label))
        }
        diagram.indexEdges()
        diagram.labelPoints()
        if diagram.step.ops != draft.ops { diagram.step.assignedVertices = [] }
        return diagram.step
    }

    public static func rebuild(_ draft: LessonStep, statement: String) -> LessonStep {
        let source = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = normalized(source.isEmpty ? draft.problemText ?? "" : source)
        guard !text.isEmpty else { return draft }
        let references = LessonReferenceResolver.scanReferences(in: text)
        var diagram = Diagram(draft)
        if let chord = FocalChord(text, references: references, diagram: diagram) {
            diagram.apply(chord)
        }
        diagram.complete(references, text: text)
        diagram.labelPoints()
        guard diagram.step.ops.count <= LessonProtocolLimits.maxExternalOpsPerStep,
              diagram.step.anchors.count <= LessonProtocolLimits.maxAnchorCount else { return draft }
        if diagram.step.ops != draft.ops { diagram.step.assignedVertices = [] }
        return diagram.step
    }

    private static let name = #"[A-Z](?:[0-9]{1,2}|['′″]{1,2})?"#
    private static let pair = "(\(name))(?:、|,|和|与|及)?(\(name))"
    private static let board = LessonRect.board550
    typealias Point = LessonPoint

    static func normalized(_ source: String) -> String {
        var s = String(source.prefix(2400)).replacingOccurrences(of: "²", with: "^2")
            .precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace && $0 != "$" }
        for (pattern, replacement) in [
            (#"\\(?:triangle|Delta)"#, "△"), (#"\\angle"#, "∠"), (#"\\odot"#, "⊙"),
            (#"\\parallel|//"#, "∥"), (#"\\perp"#, "⊥"),
            (#"\\(?:left|right|[,;!()\[\]])"#, ""), (#"\\(?:mathrm|text|mathbf)\{([A-Za-z0-9]+)\}"#, "$1"),
            (#"[／∕⁄]"#, "/"), (#"−"#, "-"), (#"\^\{2\}"#, "^2"),
            (#"([A-Z])_\{?([0-9]{1,2})\}?"#, "$1$2"),
            (#"\\[dt]?frac\{([xy]\^2)\}\{([0-9.]+)\}"#, "$1/$2")
        ] { s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
        return s
    }

    private static func match(_ pattern: String, in text: String) -> [String]? {
        let string = text as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let hit = regex.firstMatch(in: text, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (0..<hit.numberOfRanges).map {
            let range = hit.range(at: $0)
            return range.location == NSNotFound ? "" : string.substring(with: range)
        }
    }

    struct Ellipse {
        var center: Point
        var rx: Double
        var ry: Double

        /// 将过焦点的直线 f + td 代入椭圆，两个实根分别对应焦点两侧的端点。
        func chord(through focus: Point, direction d: Point) -> (Point, Point)? {
            let f = focus - center
            let a = d.x * d.x / (rx * rx) + d.y * d.y / (ry * ry)
            let b = f.x * d.x / (rx * rx) + f.y * d.y / (ry * ry)
            let c = f.x * f.x / (rx * rx) + f.y * f.y / (ry * ry) - 1
            let discriminant = b * b - a * c
            guard a > 0, c < 0, discriminant > 0 else { return nil }
            let p = focus + d * ((-b + sqrt(discriminant)) / a)
            let q = focus + d * ((-b - sqrt(discriminant)) / a)
            guard board.contains(p), board.contains(q) else { return nil }
            return (p, q)
        }
    }

    fileprivate struct FocalChord {
        var ellipse: Ellipse
        var ends: [String]
        var points: [String: Point]
        var axes: Bool

        init?(_ text: String, references: [ScannedGeometryReference], diagram: Diagram) {
            guard text.contains("椭圆"), text.contains("焦点"), diagram.rings.count <= 1,
                  let intersections = match("(?:交(?:椭圆[A-Z]?)?于|交点(?:分别)?[为是]|弦)" + pair, in: text),
                  let through = match("(?:经过|过)(?:椭圆(?:[A-Z])?的?)?([左右上下]?)焦点(\(name))?", in: text)
                    ?? match("(?:经过|过)(\(name))的?直线", in: text).map({ [$0[0], "", $0[1]] }) else { return nil }
            let ends = [intersections[1], intersections[2]]
            let triangle = references.first {
                $0.kind == .polygon && !$0.prefix.isEmpty && $0.pointNames.count == 3 && Set(ends).isSubset(of: $0.pointNames)
            }
            let third = triangle?.pointNames.first { !ends.contains($0) }
            let focusPair = match("([左右上下]{0,2})(?:两个?)?焦点(?:分别)?(?:为|是|记为|记作|:)?" + pair, in: text)
            let foci: [String]
            if let focusPair {
                foci = [focusPair[2], focusPair[3]]
            } else if !through[2].isEmpty, let other = match("(?:另一个|另一|[左右上下])焦点(?:为|是)?(?!\(through[2]))(\(name))", in: text)?.last {
                foci = [through[2], other]
            } else if let third, through[2].count == 2, third.count == 2, third.first == through[2].first,
                      Set([third.last, through[2].last]) == ["1", "2"] {
                foci = [through[2], third]
            } else { return nil }
            guard Set(ends + foci).count == 4 else { return nil }

            let previous = diagram.rings.first
            let term = #"([xy])\^2(?:/([0-9]+(?:\.[0-9]+)?))?"#
            let equation = match(#"(?<![0-9a-z.+\-])"# + term + #"\+"# + term + #"=1(?![0-9.+\-*/])"#, in: text)
            let radiusX: Double, radiusY: Double
            if let equation, equation[1] != equation[3],
               let first = Double(equation[2].isEmpty ? "1" : equation[2]),
               let second = Double(equation[4].isEmpty ? "1" : equation[4]), first > 0, second > 0 {
                radiusX = sqrt(equation[1] == "x" ? first : second)
                radiusY = sqrt(equation[1] == "y" ? first : second)
            } else if let previous, !text.contains("^2"), !text.contains("frac") {
                // 无标准方程时只复用草图中唯一、已明确给出的椭圆比例。
                radiusX = previous.rx
                radiusY = previous.ry
            } else { return nil }
            let major = max(radiusX, radiusY)
            guard major.isFinite, min(radiusX, radiusY) > 0, radiusX != radiusY else { return nil }
            let horizontal = radiusX > radiusY
            let side = through[1]
            let low = horizontal ? "左" : "上", high = horizontal ? "右" : "下"
            guard side.isEmpty || side == low || side == high else { return nil }
            let passed: String
            if foci.contains(through[2]) {
                passed = through[2]
            } else if through[2].isEmpty, let third, foci.contains(third), !side.isEmpty {
                passed = foci[0] == third ? foci[1] : foci[0]
            } else { return nil }
            let other = foci[0] == passed ? foci[1] : foci[0]
            guard third == nil || third == other else { return nil }

            let nominalCenter = Point(x: board.midX, y: board.midY)
            let center = previous?.center ?? diagram.points["O"] ?? nominalCenter
            let rx = radiusX / major, ry = radiusY / major
            let desired = previous.map { max($0.rx, $0.ry) } ?? min(board.width, board.height) * 0.35
            let extent = min(desired, (min(center.x, board.maxX - center.x) - 54) / rx,
                             (min(center.y, board.maxY - center.y) - 54) / ry)
            let scale = extent >= 65 ? extent : min(board.width, board.height) * 0.35
            let ring = Ellipse(center: extent >= 65 ? center : nominalCenter, rx: rx * scale, ry: ry * scale)
            guard min(ring.rx, ring.ry) > 2 else { return nil }
            let axis = horizontal ? Point(x: 1, y: 0) : Point(x: 0, y: 1)
            let focalDistance = sqrt(abs(ring.rx * ring.rx - ring.ry * ring.ry))
            let atLow: Bool
            if !side.isEmpty { atLow = side == low }
            else if let order = focusPair?[1], order.count == 2 {
                atLow = (order.hasPrefix(low)) == (foci[0] == passed)
            } else if let p = diagram.points[passed], let q = diagram.points[other] {
                atLow = horizontal ? p.x < q.x : p.y < q.y
            } else { return nil }
            let shift = axis * (atLow ? -focalDistance : focalDistance)
            let focus = ring.center + shift
            let a = diagram.points[ends[0]], b = diagram.points[ends[1]]
            let hint = (a ?? diagram.points[passed] ?? focus) - (b ?? diagram.points[passed] ?? focus)
            var direction: Point
            if let slope = match(#"斜率(?:为|是|=)?([+-]?[0-9]+(?:\.[0-9]+)?)(?![\d./])"#, in: text), let m = Double(slope[1]) {
                direction = Point(x: 1, y: -m)
            } else if let degrees = match(#"倾斜角(?:为|是|=)?([0-9]+(?:\.[0-9]+)?)(?:°|度|\\circ|\^\\circ)"#, in: text),
                      let angle = Double(degrees[1]) {
                direction = Point(x: cos(angle * .pi / 180), y: -sin(angle * .pi / 180))
            } else if text.contains("垂直于x轴") || text.contains("平行于y轴") {
                direction = Point(x: 0, y: -1)
            } else if text.contains("垂直于y轴") || text.contains("平行于x轴") {
                direction = Point(x: 1, y: 0)
            } else if text.contains("斜率") || text.contains("倾斜角") {
                return nil
            } else if hint.distance(to: .zero) > 1 && (third == nil || abs(horizontal ? hint.y : hint.x) > 1) {
                direction = hint
            } else {
                // 题面未指定方向且草图无法给出非退化的弦，取一条一般位置的示意直线。
                direction = Point(x: atLow ? 0.72 : -0.72, y: -1)
            }
            if direction.x * hint.x + direction.y * hint.y < 0 { direction = direction * -1 }
            guard let (p, q) = ring.chord(through: focus, direction: direction),
                  third == nil || abs(horizontal ? (p.y - q.y) : (p.x - q.x)) > 1 else { return nil }
            self.ellipse = ring
            self.ends = ends
            self.axes = equation != nil || text.contains("坐标系")
            self.points = [passed: focus, other: ring.center - shift, ends[0]: p, ends[1]: q]
            if self.points["O"] == nil, self.axes || diagram.points["O"] != nil || text.contains("原点O") {
                self.points["O"] = ring.center
            }
        }
    }

    struct Diagram {
        var step: LessonStep
        var points: [String: Point] = [:]
        var rings: [Ellipse] = []
        var labels = Set<String>()
        var edges: [(Point, Point)] = []

        init(_ draft: LessonStep, knownPoints: [String: Point] = [:]) {
            step = draft
            for anchor in draft.anchors where board.contains(anchor.point) {
                points[canonical(anchor.name)] = anchor.point
            }
            for (name, point) in knownPoints where board.contains(point) {
                points[canonical(name)] = point
            }
            for item in draft.ops {
                switch item.op {
                case .define(let name, let at), .point(let name, let at, _, _, _):
                    if let p = value(at), points[canonical(name)] == nil { points[canonical(name)] = p }
                case .ring(let at, let rx, let ry, _, _):
                    if let p = value(at), rx.isFinite, ry.isFinite, rx > 0, ry > 0 {
                        rings.append(Ellipse(center: p, rx: rx, ry: ry))
                    }
                default: break
                }
            }
        }

        func canonical(_ name: String) -> String { LessonSafetyValidator.canonicalPointName(name) }

        func value(_ expr: LessonPointExpr) -> Point? {
            guard case .success(let point) = LessonPointEvaluator.evaluate(expr, points: points), board.contains(point) else { return nil }
            return point
        }

        mutating func add(_ op: LessonDrawOp) {
            step.ops.append(LessonStepOperation(op: op))
        }

        /// 保留模型选定的中心、大小、颜色和命名连线。把仍引用旧坐标的弦端点改为引用校正后的点。
        fileprivate mutating func apply(_ chord: FocalChord) {
            let ring = chord.ellipse
            let old = points
            let center = ring.center
            let oldCenter = rings.first?.center ?? old["O"] ?? center
            func corrected(_ expr: LessonPointExpr) -> LessonPointExpr {
                guard case .coordinate(let point) = expr else { return expr }
                let matches = chord.points.keys.filter { (old[$0]?.distance(to: point) ?? .infinity) < 1 }
                return matches.count == 1 ? .named(matches[0]) : expr
            }
            for name in chord.points.keys.sorted() {
                guard let p = chord.points[name] else { continue }
                if let i = step.anchors.firstIndex(where: { canonical($0.name) == name }) {
                    step.anchors[i].point = p
                } else { step.anchors.append(LessonAnchorSpec(name: name, point: p)) }
                points[name] = p
                labels.insert(name)
            }
            let centerExpr: LessonPointExpr = chord.points["O"] == center ? .named("O") : .coordinate(center)
            let xAxis = (Point(x: 26, y: center.y), Point(x: board.maxX - 26, y: center.y))
            let yAxis = (Point(x: center.x, y: board.maxY - 28), Point(x: center.x, y: 28))
            var drawnAxes = Set<String>(), axisLabels = Set<String>()
            var hasRing = false
            for i in step.ops.indices {
                switch step.ops[i].op {
                case .ring(_, _, _, let color, let dashed):
                    step.ops[i].op = .ring(center: centerExpr, rx: ring.rx, ry: ring.ry, color: color, dashed: dashed)
                    hasRing = true
                case .point(let n, _, let color, let dx, let dy) where chord.points[canonical(n)] != nil:
                    step.ops[i].op = .point(name: n, at: .named(n), color: color, dx: dx, dy: dy)
                case .define(let n, _) where chord.points[canonical(n)] != nil:
                    step.ops[i].op = .define(name: n, expr: .named(n))
                case .line(let a, let b, let color, let dashed), .arrow(let a, let b, let color, let dashed):
                    let arrow = step.ops[i].op.kind == .arrow
                    if chord.axes, case .coordinate(let p) = a, case .coordinate(let q) = b,
                       p.distance(to: q) > 90, LessonReferenceResolver.pointLiesOnSegment(oldCenter, segStart: p, segEnd: q, tol: 5),
                       min(abs(p.x - q.x), abs(p.y - q.y)) < 3 {
                        let horizontal = abs(p.y - q.y) < 3
                        let axis = horizontal ? xAxis : yAxis
                        drawnAxes.insert(horizontal ? "x" : "y")
                        step.ops[i].op = .arrow(from: .coordinate(axis.0), to: .coordinate(axis.1), color: color, dashed: dashed)
                    } else {
                        step.ops[i].op = arrow
                            ? .arrow(from: corrected(a), to: corrected(b), color: color, dashed: dashed)
                            : .line(from: corrected(a), to: corrected(b), color: color, dashed: dashed)
                    }
                case .poly(let vertices, let color, let dashed):
                    step.ops[i].op = .poly(points: vertices.map(corrected), color: color, dashed: dashed)
                case .chain(let vertices, let color, let dashed):
                    step.ops[i].op = .chain(points: vertices.map(corrected), color: color, dashed: dashed)
                case .text(let expr, let label, let color, let size):
                    if label == "x" || label == "y" { axisLabels.insert(label) }
                    if let newPoint = chord.points[canonical(label)], case .coordinate(let p) = expr,
                       let previous = old[canonical(label)], previous.distance(to: p) < 44 {
                        step.ops[i].op = .text(at: .coordinate(newPoint + (p - previous)), text: label, color: color, size: size)
                    }
                default: break
                }
            }
            rings = [ring]
            if chord.axes {
                let axes = [("x", xAxis, xAxis.1 + Point(x: -8, y: 19)), ("y", yAxis, yAxis.1 + Point(x: -18, y: 6))]
                for (label, axis, position) in axes {
                    if !drawnAxes.contains(label) {
                        add(.arrow(from: .coordinate(axis.0), to: .coordinate(axis.1), color: LessonColor(token: .gray), dashed: false))
                    }
                    if !axisLabels.contains(label) {
                        add(.text(at: .coordinate(position), text: label, color: .defaultInk, size: 18))
                    }
                }
            }
            if !hasRing { add(.ring(center: centerExpr, rx: ring.rx, ry: ring.ry, color: .defaultBlue, dashed: false)) }
            indexEdges()
            connect(chord.ends[0], chord.ends[1], color: LessonColor(token: .orange))
        }

        mutating func indexEdges() {
            for item in step.ops {
                var path: [Point] = []
                switch item.op {
                case .line(let a, let b, _, _), .arrow(let a, let b, _, _):
                    path = [a,b].compactMap(value)
                case .poly(let vertices, _, _), .chain(let vertices, _, _):
                    path = vertices.compactMap(value)
                    guard path.count == vertices.count else { continue }
                    if item.op.kind == .poly, let first = path.first { path.append(first) }
                case .path(_, _, let closed?, _, _):
                    path = closed + closed.prefix(1)
                default: continue
                }
                edges.append(contentsOf: zip(path, path.dropFirst()))
            }
        }

        func hasEdge(_ p: Point, _ q: Point) -> Bool {
            edges.contains { edge in
                LessonReferenceResolver.pointLiesOnSegment(p, segStart: edge.0, segEnd: edge.1, tol: 0.8)
                    && LessonReferenceResolver.pointLiesOnSegment(q, segStart: edge.0, segEnd: edge.1, tol: 0.8)
            }
        }

        mutating func connect(_ a: String, _ b: String, color: LessonColor = .defaultBlue) {
            guard let p = points[a], let q = points[b], p.distance(to: q) > 1 else { return }
            if !hasEdge(p, q) {
                add(.line(from: .named(a), to: .named(b), color: color, dashed: false))
                edges.append((p, q))
            }
        }

        mutating func complete(_ references: [ScannedGeometryReference], text: String) {
            if edges.isEmpty { indexEdges() }
            for ref in references {
                let names = ref.pointNames.map(canonical)
                let known = names.filter { points[$0] != nil && VertexLabelAllocator.isVertexName($0) }
                labels.formUnion(known)
                guard known.count == names.count, Set(names).count == names.count, !names.isEmpty else { continue }
                switch ref.kind {
                case .polygon where !ref.prefix.isEmpty && names.count >= 3:
                    let vertices = names.compactMap { points[$0] }
                    let twiceArea = zip(vertices, vertices.dropFirst() + vertices.prefix(1)).reduce(0.0) {
                        $0 + $1.0.x * $1.1.y - $1.0.y * $1.1.x
                    }
                    guard abs(twiceArea) > 1 else { continue }
                    for i in names.indices { connect(names[i], names[(i + 1) % names.count]) }
                case .angle where names.count == 3:
                    connect(names[0], names[1])
                    connect(names[1], names[2])
                case .segment where names.count == 2:
                    let start = ref.utf16Range.start
                    let before = (text as NSString).substring(with: NSRange(location: max(0, start - 3), length: min(3, start)))
                    let end = ref.utf16Range.end
                    let after = (text as NSString).substring(with: NSRange(location: end, length: min(1, (text as NSString).length - end)))
                    if ["线段", "直线", "射线", "边"].contains(ref.prefix)
                        || before.hasSuffix("∥") || before.hasSuffix("⊥") || after == "∥" || after == "⊥"
                        || match("(?<![不勿未])连[接结]$", in: before) != nil {
                        connect(names[0], names[1])
                    }
                case .circle where names.count == 1 && !text.contains("椭圆"):
                    completeCircle(center: names[0], text: text)
                case .point where names.count == 1 && text.contains("以\(names[0])为圆心"):
                    completeCircle(center: names[0], text: text)
                default: break
                }
            }
        }

        mutating func completeCircle(center name: String, text: String) {
            guard let c = points[name] else { return }
            let circle = "(?:圆|⊙|○|◯)" + NSRegularExpression.escapedPattern(for: name)
            let rim = match("(?:点)?(\(LessonDiagramReconstruction.name))在\(circle)上", in: text)?[1]
                ?? match("\(circle)(?:经过|过)(?:点)?(\(LessonDiagramReconstruction.name))", in: text)?[1]
                ?? match("\(circle)的?半径(?:为|是)?\(name)(\(LessonDiagramReconstruction.name))", in: text)?[1]
                ?? match("以\(name)为圆心[,、]?以?\(name)(\(LessonDiagramReconstruction.name))为半径", in: text)?[1]
            guard let rim, let p = points[rim], c.distance(to: p) > 1 else { return }
            let radius = c.distance(to: p)
            guard radius <= min(c.x, c.y, board.maxX - c.x, board.maxY - c.y) else { return }
            for item in step.ops {
                if case .circle(let existing, _, _, _) = item.op, let center = value(existing), center.distance(to: c) <= 1 { return }
            }
            add(.circle(center: .named(name), radius: .through(.named(rim)), color: .defaultBlue, dashed: false))
        }

        mutating func labelPoints() {
            var taken = Set<String>()
            var occupied: [Point] = []
            for item in step.ops {
                switch item.op {
                case .point(let label, _, _, _, _): taken.insert(canonical(label))
                case .text(let at, let label, _, _):
                    taken.insert(canonical(label))
                    if let p = value(at) { occupied.append(p) }
                default: break
                }
            }
            let positions = labels.sorted().compactMap { points[$0] }
            guard !positions.isEmpty else { return }
            let center = rings.first?.center ?? positions.reduce(.zero, +) * (1 / Double(positions.count))
            for name in labels.subtracting(taken).sorted() {
                guard step.ops.count < LessonProtocolLimits.maxExternalOpsPerStep else { break }
                guard let point = points[name], VertexLabelAllocator.isVertexName(name) else { continue }
                let angle = atan2(point.y - center.y, point.x - center.x)
                var best = -Double.infinity, offset = Point.zero
                for i in 0..<12 {
                    let delta = Double(i) * .pi / 6
                    let shift = Point(x: 19 * cos(angle + delta), y: 19 * sin(angle + delta))
                    let label = point + shift
                    guard min(label.x, label.y, board.maxX - label.x, board.maxY - label.y) > 10 else { continue }
                    var clearance = (occupied + positions).map { $0.distance(to: label) }.min() ?? 19
                    for (a, b) in edges {
                        let ab = b - a, ap = label - a
                        let t = (ab.x * ap.x + ab.y * ap.y) / max(ab.x * ab.x + ab.y * ab.y, 1e-6)
                        clearance = min(clearance, label.distance(to: a + ab * min(1, max(0, t))))
                    }
                    for ring in rings {
                        let v = label - ring.center
                        clearance = min(clearance, abs(hypot(v.x / ring.rx, v.y / ring.ry) - 1) * min(ring.rx, ring.ry))
                    }
                    let score = clearance + 4 * cos(delta)
                    if score > best { best = score; offset = shift }
                }
                occupied.append(point + offset)
                add(.point(name: name, at: .named(name), color: .vertexInk, dx: offset.x, dy: offset.y))
            }
        }
    }
}

extension LessonDiagramReconstruction {
    /// 旧记录或重试后仍只有题干时，按已知角比与共线关系作图。坐标仅作示意，
    /// 不从示意长度反推条件，也不覆盖模型及学生已经确认的布局。
    static func parallelRayOutline(statement: String) -> LessonStep? {
        let text = normalized(statement).replacingOccurrences(of: "∶", with: ":")
        let label = "(\(name))"
        guard let parallel = match("\(label)\(label)∥\(label)\(label)", in: text),
              !text.contains("不平行"), !text.contains("垂直"), !text.contains("⊥") else { return nil }
        let (left, right, lowerLeft, lowerRight) = (parallel[1], parallel[2], parallel[3], parallel[4])
        // 从平行线各取一条射线。两个邻角必须共用同一条分割射线，外侧两边交于同一点。
        let ratio = "∠\(label)\(label)\(label):∠\\3\\2"
        let weight = #"=([0-9]+(?:\.[0-9]+)?):([0-9]+(?:\.[0-9]+)?)"#
        guard let top = match(ratio + right + weight, in: text),
              let bottom = match(ratio + lowerLeft + weight, in: text),
              top[1] == bottom[1] else { return nil }
        let (apex, upper, outer, lower, joint) = (top[1], top[2], top[3], bottom[2], bottom[3])
        let names = [left,right,lowerLeft,lowerRight,apex,upper,outer,lower,joint]
        guard Set(names).count == names.count,
              text.contains("\(upper)在\(left)\(right)上"),
              text.contains("\(lower)在\(lowerLeft)\(lowerRight)上"),
              text.contains("\(joint)在射线\(outer)\(upper)的延长线"),
              text.contains("\(left)\(right)上方"), text.contains("之间"),
              let apexAngle = match("∠\(upper)\(apex)\(lower)=([α-ωa-z]|[0-9.]+°)", in: text)?[1] else { return nil }
        let value = apexAngle.hasSuffix("°") ? String(apexAngle.dropLast())
            : match(apexAngle + #"=([0-9.]+)°"#, in: text)?[1]
        guard let value, let degrees = Double(value), (5...135).contains(degrees),
              let a = Double(top[4]), let b = Double(top[5]), let c = Double(bottom[4]), let d = Double(bottom[5]),
              [a,b,c,d].allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }

        // 两个相对水平线的整角之和为 180° 加顶角，分割射线按各自给出的比例确定。
        func direction(_ angle: Double) -> Point {
            Point(x: cos(angle * .pi / 180), y: sin(angle * .pi / 180))
        }
        func cross(_ p: Point, _ q: Point) -> Double { p.x * q.y - p.y * q.x }
        let upperAngle = 90 + degrees / 4
        let lowerAngle = 180 + degrees - upperAngle
        let topSplit = upperAngle * (b / (a+b)), bottomSplit = lowerAngle * (d / (c+d))
        guard lowerAngle < 175, (4...80).contains(topSplit), (4...80).contains(bottomSplit) else { return nil }
        let axis = direction(topSplit)
        let bend = axis * -1
        let foot = bend + direction(-bottomSplit) * 0.25
        let first = direction(upperAngle), second = direction(180 - lowerAngle)
        let t = cross(foot, second) / cross(first, second)
        let tip = first * t, end = axis * 0.43
        guard tip.isFinite, tip.y > 0, foot.y < bend.y, tip.x > foot.x else { return nil }
        let xMin = min(bend.x, foot.x, tip.x) - 0.15, xMax = end.x + 0.12
        let yMax = max(tip.y, end.y), scale = min(450 / (xMax - xMin), 420 / (yMax - foot.y))
        let center = Point(x: (xMin + xMax) / 2, y: (yMax + foot.y) / 2)
        let positions: [Point] = [.init(x: xMin, y: 0), .init(x: xMax, y: 0),
            .init(x: xMin, y: foot.y), .init(x: xMax, y: foot.y), tip, .zero, end, foot, bend]
        let anchors = zip(names, positions).map { name, point in
            let delta = (point - center) * scale
            return LessonAnchorSpec(name: name, point: Point(x: 275 + delta.x, y: 274 - delta.y))
        }
        for (i, anchor) in anchors.enumerated() {
            guard anchors.dropFirst(i + 1).allSatisfy({ $0.point.distance(to: anchor.point) >= 21 }) else { return nil }
        }
        let pairs = [(left,right), (lowerLeft,lowerRight), (outer,joint), (upper,apex), (apex,lower), (lower,joint)]
        let ops = pairs.map { a, b in
            LessonStepOperation(op: .line(from: .named(a), to: .named(b), color: .defaultBlue, dashed: false))
        }
        return LessonStep(say: "", ops: ops, anchors: anchors, problemText: statement)
    }
}
