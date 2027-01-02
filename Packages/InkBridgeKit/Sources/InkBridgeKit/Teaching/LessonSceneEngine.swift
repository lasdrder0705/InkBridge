import Foundation

// MARK: - 双向引用扫描、解析与高亮（规范第 10.3 & 10.4 节）

/// 文本中扫描到的单条几何引用词元。
public struct ScannedGeometryReference: Hashable, Sendable {
    public var kind: LessonReferenceKind
    public var pointNames: [String]
    public var objectID: String?
    public var utf16Range: LessonUTF16Range
    public var prefix: String

    public init(
        kind: LessonReferenceKind,
        pointNames: [String] = [],
        objectID: String? = nil,
        utf16Range: LessonUTF16Range,
        prefix: String = ""
    ) {
        self.kind = kind
        self.pointNames = pointNames
        self.objectID = objectID
        self.utf16Range = utf16Range
        self.prefix = prefix
    }
}

/// 场景几何索引（只记录当前已公开或原题确认可见的几何对象、边与圆）。
public struct LessonSceneIndex: Hashable, Sendable {
    public struct EdgeRecord: Hashable, Sendable {
        public var objectID: String?
        public var a: LessonPoint
        public var b: LessonPoint
        /// 若正在画中，记录已完成比例（0...1）；仅当 `progress >= 1` 视为完整边。
        public var progress: Double

        public init(objectID: String? = nil, a: LessonPoint, b: LessonPoint, progress: Double = 1.0) {
            self.objectID = objectID
            self.a = a
            self.b = b
            self.progress = progress
        }
    }

    public struct CircleRecord: Hashable, Sendable {
        public var objectID: String?
        public var center: LessonPoint
        public var radius: Double
        public var progress: Double

        public init(objectID: String? = nil, center: LessonPoint, radius: Double, progress: Double = 1.0) {
            self.objectID = objectID
            self.center = center
            self.radius = radius
            self.progress = progress
        }
    }

    public var points: [String: LessonPoint]
    public var objects: [String: LessonObject]
    public var edges: [EdgeRecord]
    public var circles: [CircleRecord]
    /// 是否强制线段/多边形必须命中场景中已构造的边（默认 `true`，绝不偷画未构造的辅助线如 `AD`）。
    public var requireConstructedEdges: Bool

    public init(
        points: [String: LessonPoint] = [:],
        objects: [String: LessonObject] = [:],
        edges: [EdgeRecord] = [],
        circles: [CircleRecord] = [],
        requireConstructedEdges: Bool = true
    ) {
        self.points = points
        self.objects = objects
        self.edges = edges
        self.circles = circles
        self.requireConstructedEdges = requireConstructedEdges
    }

    public func point(named raw: String) -> LessonPoint? {
        if let p = points[raw] { return p }
        let canon = LessonSafetyValidator.canonicalPointName(raw)
        return points.first(where: { LessonSafetyValidator.canonicalPointName($0.key) == canon })?.value
    }
}

/// 引用解析后的可绘制几何结果。
public struct ResolvedReferenceGeometry: Hashable, Sendable {
    public var kind: LessonReferenceKind
    public var certainty: LessonReferenceCertainty
    public var targetObjectID: String?
    public var points: [LessonPoint]
    public var radius: Double?
    public var rx: Double?
    public var ry: Double?
    public var width: Double?
    public var height: Double?
    public var startDeg: Double?
    public var endDeg: Double?
    /// 针对正在绘制的边/图元，高亮严格裁剪到的已画比例（绝不提前露线）。
    public var clippedFraction: Double

    public init(
        kind: LessonReferenceKind,
        certainty: LessonReferenceCertainty = .exact,
        targetObjectID: String? = nil,
        points: [LessonPoint] = [],
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        startDeg: Double? = nil,
        endDeg: Double? = nil,
        clippedFraction: Double = 1.0
    ) {
        self.kind = kind
        self.certainty = certainty
        self.targetObjectID = targetObjectID
        self.points = points
        self.radius = radius
        self.rx = rx
        self.ry = ry
        self.width = width
        self.height = height
        self.startDeg = startDeg
        self.endDeg = endDeg
        self.clippedFraction = clippedFraction
    }
}

/// 双向引用与高亮解析器（规范第 10.3 & 10.4 节）。
public enum LessonReferenceResolver {
    private static let leadPattern = #"(?:三角形|四边形|多边形|正方形|矩形|长方形|菱形|梯形|平行四边形|扇形|圆弧|劣弧|优弧|圆心|线段|直线|射线|顶点|角|边|点|弧|圆|[∠∡△▲Δ⊙○◯▱□⌒⌢])\s*$"#
    private static let unitPattern = #"[A-ZＡ-Ｚ](?:_?[0-9₀-₉]{1,2}|['′’″]{1,2})?"#
    private static let sequencePattern = #"#[\p{L}0-9_′'-]{1,32}|"# + unitPattern + #"(?:[ \t\u3000]*"# + unitPattern + #")*|[a-z]+"#

    public static func canonicalIdentity(kind: LessonReferenceKind, pointNames: [String], objectID: String?) -> String {
        if let oid = objectID, !oid.isEmpty {
            return "object:\(oid)"
        }
        let names = pointNames.map(LessonSafetyValidator.canonicalPointName)
        guard !names.isEmpty else { return "\(kind.rawValue):" }
        switch kind {
        case .polygon:
            let ring = names + names
            var candidates: [String] = []
            for i in 0..<names.count {
                let forward = Array(ring[i..<(i + names.count)])
                candidates.append(forward.joined(separator: "|"))
                candidates.append(forward.reversed().joined(separator: "|"))
            }
            return "polygon:\(candidates.min() ?? names.joined(separator: "|"))"
        case .segment, .angle, .chain, .arc:
            let fwd = names.joined(separator: "|")
            let rev = names.reversed().joined(separator: "|")
            return "\(kind.rawValue):\(min(fwd, rev))"
        default:
            return "\(kind.rawValue):\(names.joined(separator: "|"))"
        }
    }

    public static func displayLabel(kind: LessonReferenceKind, pointNames: [String], objectID: String?) -> String {
        if let oid = objectID, !oid.isEmpty { return "#\(oid)" }
        let joined = pointNames.joined()
        switch kind {
        case .angle: return "∠\(joined)"
        case .circle: return "圆\(joined)"
        case .polygon: return pointNames.count == 3 ? "△\(joined)" : joined
        case .arc: return "弧\(joined)"
        case .sector: return "扇形\(joined)"
        default: return joined
        }
    }

    /// 一次性扫描完整几何记号（`∠ABC` 绝不拆分成三角形或两条边；排除普通英文与未登记变量）。
    public static func scanReferences(in text: String) -> [ScannedGeometryReference] {
        guard !text.isEmpty,
              let seqRegex = try? NSRegularExpression(pattern: sequencePattern),
              let leadRegex = try? NSRegularExpression(pattern: leadPattern),
              let singleRegex = try? NSRegularExpression(pattern: unitPattern) else {
            return []
        }

        let ns = text as NSString
        let matches = seqRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var found: [ScannedGeometryReference] = []

        for m in matches {
            let raw = ns.substring(with: m.range)
            let at = m.range.location
            let end = at + m.range.length
            if raw.hasPrefix("#") {
                let oid = String(raw.dropFirst())
                if LessonSafetyValidator.isValidIdentifier(oid) {
                    found.append(ScannedGeometryReference(
                        kind: .object,
                        objectID: oid,
                        utf16Range: LessonUTF16Range(start: at, end: end)
                    ))
                }
                continue
            }

            let prefixStart = max(0, at - 9)
            let beforeStr = ns.substring(with: NSRange(location: prefixStart, length: at - prefixStart))
            let beforeNS = beforeStr as NSString
            let prefixMatch = leadRegex.firstMatch(in: beforeStr, range: NSRange(location: 0, length: beforeNS.length))
            let prefixRaw = prefixMatch.map { beforeNS.substring(with: $0.range) } ?? ""
            let mark = prefixRaw.trimmingCharacters(in: .whitespacesAndNewlines)

            // 小写单字母（例如平行线 a ∥ b），避免误伤英文单词
            if let firstChar = raw.first, firstChar.isLowercase {
                if raw.count == 1 {
                    let prevCh: String = at > 0 ? ns.substring(with: NSRange(location: at - 1, length: 1)) : ""
                    let nextCh: String = end < ns.length ? ns.substring(with: NSRange(location: end, length: 1)) : ""
                    let adj = prevCh + nextCh
                    if adj.range(of: "[A-Za-z]", options: .regularExpression) == nil {
                        found.append(ScannedGeometryReference(
                            kind: .point,
                            pointNames: [raw],
                            utf16Range: LessonUTF16Range(start: at, end: end),
                            prefix: mark
                        ))
                    }
                }
                continue
            }

            let rawNS = raw as NSString
            var pts = singleRegex.matches(in: raw, range: NSRange(location: 0, length: rawNS.length))
                .map { rawNS.substring(with: $0.range) }
            var startOffset = at - (prefixRaw as NSString).length

            let nextCharStr = end < ns.length ? ns.substring(with: NSRange(location: end, length: 1)) : ""
            if mark.isEmpty && pts.count == 1 && ["S", "L", "P"].contains(raw)
                && nextCharStr.range(of: "[△Δ∠⊙▱]", options: .regularExpression) != nil {
                continue
            }
            // S△ABC 或无空格四字母 SXYZ（面积简写）
            if mark.isEmpty && pts.count == 4 && raw.hasPrefix("S") && !raw.contains(" ") {
                startOffset += 1
                pts = Array(pts.dropFirst())
            }
            guard (1...10).contains(pts.count) else { continue }

            let kind = inferKind(prefix: mark, count: pts.count)
            if kind == .angle && pts.count != 3 && pts.count != 1 { continue }

            found.append(ScannedGeometryReference(
                kind: kind,
                pointNames: pts,
                utf16Range: LessonUTF16Range(start: max(0, startOffset), end: end),
                prefix: mark
            ))
        }
        return found
    }

    private static func inferKind(prefix: String, count: Int) -> LessonReferenceKind {
        if ["角", "∠", "∡"].contains(prefix) { return .angle }
        if ["圆", "⊙", "○", "◯"].contains(prefix) { return .circle }
        if prefix.hasSuffix("弧") || prefix.contains("⌒") || prefix.contains("⌢") { return .arc }
        if prefix == "扇形" { return .sector }
        if prefix == "圆心" || prefix == "点" || prefix == "顶点" { return .point }
        if count == 1 { return .point }
        if count == 2 { return .segment }
        return .polygon
    }

    /// 合并 `focus -> line -> say` 生成统一的引用表与语义色分配。
    public static func mergeReferences(
        step: LessonStep,
        findVoiceTime: (_ query: String, _ fromIndex: Int) -> (time: Double, nextCursor: Int)?,
        voiceTimeForSayOffset: (_ utf16Start: Int, _ utf16End: Int) -> Double?
    ) -> [LessonReference] {
        var items: [LessonReference] = []
        var indexByKey: [String: Int] = [:]

        func upsert(
            kind: LessonReferenceKind,
            pointNames: [String],
            objectID: String?,
            label: String?,
            prefix: String?,
            explicit: Bool,
            cueText: String?
        ) -> Int? {
            let key = canonicalIdentity(kind: kind, pointNames: pointNames, objectID: objectID)
            if let idx = indexByKey[key] {
                if explicit { items[idx].isExplicit = true }
                if items[idx].cueText == nil, let cueText { items[idx].cueText = cueText }
                return idx
            }
            guard items.count < 20 else { return nil }
            let idx = items.count
            let ref = LessonReference(
                key: key,
                label: label ?? displayLabel(kind: kind, pointNames: pointNames, objectID: objectID),
                targetID: objectID,
                kind: kind,
                pointNames: pointNames,
                directionPreservedPoints: pointNames,
                prefix: prefix,
                spokenRanges: [],
                lineRanges: [],
                cueTimes: [],
                group: idx,
                colorHex: LessonHighlightPalette.color(at: idx),
                certainty: .exact,
                isExplicit: explicit,
                cueText: cueText
            )
            items.append(ref)
            indexByKey[key] = idx
            return idx
        }

        // 展开显式 focus
        struct ExplicitRef {
            var kind: LessonReferenceKind
            var pointNames: [String]
            var objectID: String?
            var target: String?
            var cue: String?
            var prefix: String?
        }

        var requested: [ExplicitRef] = []
        for spec in step.focus {
            if let oid = spec.objectID {
                requested.append(ExplicitRef(kind: .object, pointNames: [], objectID: oid, target: spec.target, cue: spec.cue, prefix: nil))
            } else if let pts = spec.points, !pts.isEmpty {
                let names = pts.compactMap { expr -> String? in
                    if case .named(let n) = expr { return n }
                    return nil
                }
                let k = spec.kind ?? inferKind(prefix: "", count: names.count)
                requested.append(ExplicitRef(kind: k, pointNames: names, objectID: nil, target: spec.target, cue: spec.cue, prefix: nil))
            } else if let target = spec.target {
                let scanned = scanReferences(in: target)
                if scanned.isEmpty {
                    requested.append(ExplicitRef(kind: .object, pointNames: [], objectID: target, target: target, cue: spec.cue, prefix: nil))
                } else {
                    for s in scanned {
                        requested.append(ExplicitRef(kind: s.kind, pointNames: s.pointNames, objectID: s.objectID, target: target, cue: spec.cue, prefix: s.prefix))
                    }
                }
            }
        }

        // 1. 扫描右栏 line，并将单字母角优先绑定到显式三字母角
        let lineTokens = scanReferences(in: step.line)
        let lineNS = step.line as NSString
        for tok in lineTokens {
            let tokenSlice = lineNS.substring(with: NSRange(location: tok.utf16Range.start, length: tok.utf16Range.length))
            let matchedExplicit = requested.first { exp in
                if let t = exp.target, t == tokenSlice { return true }
                if tok.kind == .angle && tok.pointNames.count == 1
                    && exp.kind == .angle && exp.pointNames.count == 3
                    && LessonSafetyValidator.canonicalPointName(exp.pointNames[1]) == LessonSafetyValidator.canonicalPointName(tok.pointNames[0]) {
                    return true
                }
                return false
            }
            let idx: Int?
            if let exp = matchedExplicit {
                idx = upsert(kind: exp.kind, pointNames: exp.pointNames, objectID: exp.objectID, label: exp.target, prefix: exp.prefix, explicit: true, cueText: exp.cue)
            } else {
                idx = upsert(kind: tok.kind, pointNames: tok.pointNames, objectID: tok.objectID, label: nil, prefix: tok.prefix, explicit: false, cueText: nil)
            }
            if let idx {
                items[idx].lineRanges.append(tok.utf16Range)
            }
        }

        // 2. 合并显式 focus（处理口播代词 cue，如 `{"target":"∠ABC","cue":"左边这个角"}`）
        var cueCursors: [String: Int] = [:]
        for exp in requested {
            guard let idx = upsert(
                kind: exp.kind,
                pointNames: exp.pointNames,
                objectID: exp.objectID,
                label: exp.target,
                prefix: exp.prefix,
                explicit: true,
                cueText: exp.cue
            ) else { continue }
            if let cueStr = exp.cue, !cueStr.isEmpty {
                let from = cueCursors[cueStr] ?? 0
                if let hit = findVoiceTime(cueStr, from) {
                    items[idx].cueTimes.append(hit.time)
                    cueCursors[cueStr] = hit.nextCursor
                }
            }
            if let target = exp.target, !target.isEmpty, items[idx].lineRanges.isEmpty {
                let nsRange = (step.line as NSString).range(of: target)
                if nsRange.location != NSNotFound {
                    items[idx].lineRanges.append(LessonUTF16Range(start: nsRange.location, end: nsRange.location + nsRange.length))
                }
            }
        }

        // 3. 扫描口播 say，补齐未列在 focus/line 中的引用与真实发声时间
        for tok in scanReferences(in: step.say) {
            let key = canonicalIdentity(kind: tok.kind, pointNames: tok.pointNames, objectID: tok.objectID)
            var idx = indexByKey[key]
            if idx == nil && tok.prefix.isEmpty {
                let alias = tok.objectID.map { "#\($0)" } ?? tok.pointNames.map(LessonSafetyValidator.canonicalPointName).joined()
                idx = items.firstIndex { ref in
                    let refAlias = ref.targetID.map { "#\($0)" } ?? ref.pointNames.map(LessonSafetyValidator.canonicalPointName).joined()
                    return refAlias == alias
                }
            }
            if idx == nil && tok.kind == .angle && tok.pointNames.count == 1 {
                let v = LessonSafetyValidator.canonicalPointName(tok.pointNames[0])
                let matching = items.indices.filter {
                    items[$0].kind == .angle && items[$0].pointNames.count == 3
                        && LessonSafetyValidator.canonicalPointName(items[$0].pointNames[1]) == v
                }
                if matching.count == 1 {
                    idx = matching[0]
                }
            }
            if idx == nil {
                idx = upsert(kind: tok.kind, pointNames: tok.pointNames, objectID: tok.objectID, label: nil, prefix: tok.prefix, explicit: false, cueText: nil)
            }
            if let idx {
                items[idx].spokenRanges.append(tok.utf16Range)
                if let t = voiceTimeForSayOffset(tok.utf16Range.start, tok.utf16Range.end) {
                    items[idx].cueTimes.append(t)
                }
            }
        }

        // 排序并去重过近时间点
        for i in items.indices {
            if let aliases = step.figureAliases, items[i].targetID == nil {
                items[i].pointNames = items[i].pointNames.map { aliases[$0] ?? $0 }
                items[i].directionPreservedPoints = items[i].directionPreservedPoints.map { aliases[$0] ?? $0 }
            }
            items[i].cueTimes.sort()
            var dedup: [Double] = []
            for t in items[i].cueTimes {
                if let last = dedup.last, t - last <= 0.15 { continue }
                dedup.append(t)
            }
            items[i].cueTimes = dedup
        }

        return items
    }

    // MARK: - 结合当前场景解析几何实体（含共线分段定位、未画不偷画、歧义单字母角降级）

    public static func resolve(
        _ ref: LessonReference,
        in scene: LessonSceneIndex
    ) -> ResolvedReferenceGeometry? {
        // 1. 显式 `#id` 对象查找
        if let oid = ref.targetID, !oid.isEmpty {
            guard let obj = scene.objects[oid],
                  obj.visibleFraction > 0,
                  obj.status != .erased, obj.status != .rejected, obj.status != .cancelled else {
                return nil
            }
            return ResolvedReferenceGeometry(
                kind: .object,
                certainty: .exact,
                targetObjectID: oid,
                points: visiblePoints(of: obj),
                radius: obj.geometry.radius,
                rx: obj.geometry.rx,
                ry: obj.geometry.ry,
                width: obj.geometry.width,
                height: obj.geometry.height,
                startDeg: obj.geometry.startDeg,
                endDeg: obj.geometry.endDeg,
                clippedFraction: obj.visibleFraction
            )
        }

        // 单字母若不是已知点但匹配命名对象（例如 `a ∥ b` 的直线对象 `a`）
        if ref.kind == .point && ref.pointNames.count == 1,
           scene.point(named: ref.pointNames[0]) == nil,
           let obj = scene.objects[ref.pointNames[0]],
           obj.visibleFraction > 0, obj.status != .erased {
            return ResolvedReferenceGeometry(
                kind: .object,
                certainty: .exact,
                targetObjectID: obj.objectID,
                points: visiblePoints(of: obj),
                clippedFraction: obj.visibleFraction
            )
        }

        let resolvedPts = ref.pointNames.compactMap { scene.point(named: $0) }
        guard resolvedPts.count == ref.pointNames.count, !resolvedPts.isEmpty else { return nil }

        switch ref.kind {
        case .point:
            return ResolvedReferenceGeometry(kind: .point, certainty: .exact, points: [resolvedPts[0]])

        case .segment:
            guard resolvedPts.count == 2 else { return nil }
            let a = resolvedPts[0], b = resolvedPts[1]
            if let match = matchSegmentInScene(a: a, b: b, scene: scene) {
                if match.progress < 1.0 {
                    // 未画完的边严格裁剪到已画端点，绝不提前露线！
                    let clippedEnd = match.startedFromA
                        ? LessonPoint(x: a.x + (b.x - a.x) * match.progress, y: a.y + (b.y - a.y) * match.progress)
                        : LessonPoint(x: b.x + (a.x - b.x) * match.progress, y: b.y + (a.y - b.y) * match.progress)
                    let startPt = match.startedFromA ? a : b
                    return ResolvedReferenceGeometry(
                        kind: .segment,
                        certainty: .exact,
                        targetObjectID: match.objectID,
                        points: [startPt, clippedEnd],
                        clippedFraction: match.progress
                    )
                }
                return ResolvedReferenceGeometry(
                    kind: .segment,
                    certainty: .exact,
                    targetObjectID: match.objectID,
                    points: [a, b],
                    clippedFraction: 1.0
                )
            }
            if !scene.requireConstructedEdges {
                return ResolvedReferenceGeometry(kind: .segment, certainty: .exact, points: [a, b])
            }
            return nil

        case .angle:
            if resolvedPts.count == 1 {
                let o = resolvedPts[0]
                let rays = distinctIncidentRays(at: o, edges: scene.edges.filter { $0.progress >= 1.0 })
                if rays.count == 2 {
                    return ResolvedReferenceGeometry(kind: .angle, certainty: .exact, points: [rays[0], o, rays[1]])
                }
                // 多条射线或不足两条射线：禁止乱猜，降级为圈顶点
                return ResolvedReferenceGeometry(
                    kind: .point,
                    certainty: rays.count > 2 ? .ambiguous : .vertexOnly,
                    points: [o]
                )
            }
            guard resolvedPts.count == 3 else { return nil }
            let a = resolvedPts[0], o = resolvedPts[1], b = resolvedPts[2]
            if scene.requireConstructedEdges {
                let hasRayA = hasVisibleRayOrCollinearSegment(from: o, toward: a, scene: scene)
                let hasRayB = hasVisibleRayOrCollinearSegment(from: o, toward: b, scene: scene)
                guard hasRayA && hasRayB else { return nil }
            }
            return ResolvedReferenceGeometry(kind: .angle, certainty: .exact, points: [a, o, b])

        case .polygon:
            guard resolvedPts.count >= 3 else { return nil }
            if scene.requireConstructedEdges {
                for i in 0..<resolvedPts.count {
                    let p1 = resolvedPts[i]
                    let p2 = resolvedPts[(i + 1) % resolvedPts.count]
                    guard let seg = matchSegmentInScene(a: p1, b: p2, scene: scene), seg.progress >= 1.0 else {
                        // 任一边尚未画完或不存在时，绝不提前用多边形填色泄露未画部分
                        return nil
                    }
                }
            }
            return ResolvedReferenceGeometry(kind: .polygon, certainty: .exact, points: resolvedPts)

        case .chain:
            guard resolvedPts.count >= 2 else { return nil }
            if scene.requireConstructedEdges {
                for i in 0..<(resolvedPts.count - 1) {
                    guard let seg = matchSegmentInScene(a: resolvedPts[i], b: resolvedPts[i + 1], scene: scene), seg.progress >= 1.0 else {
                        return nil
                    }
                }
            }
            return ResolvedReferenceGeometry(kind: .chain, certainty: .exact, points: resolvedPts)

        case .circle:
            let center = resolvedPts[0]
            let hits = scene.circles.filter { $0.progress >= 1.0 && $0.center.distance(to: center) < 1.0 }
            if let first = hits.first, hits.allSatisfy({ abs($0.radius - first.radius) < 1.0 }) {
                return ResolvedReferenceGeometry(kind: .circle, certainty: .exact, targetObjectID: first.objectID, points: [center], radius: first.radius)
            }
            return ResolvedReferenceGeometry(kind: .point, certainty: .centerOnly, points: [center])

        case .arc:
            guard resolvedPts.count == 2 else { return nil }
            let a = resolvedPts[0], b = resolvedPts[1]
            let hits = scene.circles.filter { c in
                c.progress >= 1.0
                    && abs(c.center.distance(to: a) - c.radius) < 1.5
                    && abs(c.center.distance(to: b) - c.radius) < 1.5
            }
            guard let first = hits.first, hits.allSatisfy({ $0.center.distance(to: first.center) < 1.0 && abs($0.radius - first.radius) < 1.0 }) else {
                return nil
            }
            let fromDeg = atan2(a.y - first.center.y, a.x - first.center.x) * 180 / .pi
            let toRaw = atan2(b.y - first.center.y, b.x - first.center.x) * 180 / .pi
            var sweep = ((toRaw - fromDeg + 540).truncatingRemainder(dividingBy: 360)) - 180
            if sweep < -180 { sweep += 360 }
            // 半圆存在方向歧义，需中间点或显式说明
            if abs(abs(sweep) - 180) < 0.05 { return nil }
            if ref.prefix == "优弧" {
                sweep -= (sweep >= 0 ? 360 : -360)
            }
            return ResolvedReferenceGeometry(
                kind: .arc,
                certainty: .exact,
                targetObjectID: first.objectID,
                points: [first.center],
                radius: first.radius,
                startDeg: fromDeg,
                endDeg: fromDeg + sweep
            )

        case .sector:
            guard resolvedPts.count == 3 else { return nil }
            let a = resolvedPts[0], o = resolvedPts[1], b = resolvedPts[2]
            let ra = o.distance(to: a), rb = o.distance(to: b)
            guard ra > 1.0, abs(ra - rb) <= max(2.0, 0.03 * ra) else { return nil }
            return ResolvedReferenceGeometry(kind: .sector, certainty: .exact, points: [a, o, b], radius: ra)

        case .rect, .ring, .object:
            return ResolvedReferenceGeometry(kind: ref.kind, certainty: .exact, points: resolvedPts)
        }
    }

    /// 计算每组激活高亮对顶点颜色的覆写（共用顶点返回空串表示保留原色，不偏向任一方）。
    public static func vertexColorOverrides(for refs: [(ref: LessonReference, resolved: ResolvedReferenceGeometry)]) -> [String: String] {
        var overrides: [String: String] = [:]
        for (ref, _) in refs {
            let labels: [String]
            if ref.kind == .angle && ref.pointNames.count == 3 {
                labels = [ref.pointNames[1]]
            } else {
                labels = ref.pointNames
            }
            for raw in labels {
                let canon = LessonSafetyValidator.canonicalPointName(raw)
                if let existing = overrides[canon], existing != ref.colorHex {
                    overrides[canon] = "" // 共用顶点恢复默认墨色
                } else {
                    overrides[canon] = ref.colorHex
                }
            }
        }
        return overrides
    }

    // MARK: - 双向反查（点右栏查左图 & 点左图查右栏）

    /// 点选右栏字符偏移，反查命中的单个几何引用（支持跨步骤回点）。
    public static func referenceAtLineOffset(
        utf16Offset: Int,
        in references: [LessonReference]
    ) -> LessonReference? {
        references.first { ref in
            ref.lineRanges.contains { $0.contains(utf16Offset) }
        }
    }

    /// 点选左图坐标，反查命中的对象、顶点、边及对应的右栏引用。
    public struct BoardPickResult: Hashable, Sendable {
        public var objectIDs: [String]
        public var matchedPointNames: [String]
        public var matchedReferences: [LessonReference]
    }

    public static func pickAtBoardPoint(
        _ tap: LessonPoint,
        in scene: LessonSceneIndex,
        references: [LessonReference],
        tolerance: Double = 14.0
    ) -> BoardPickResult {
        var matchedPts: [String] = []
        for (name, pt) in scene.points.sorted(by: { $0.key < $1.key }) {
            if pt.distance(to: tap) <= tolerance {
                matchedPts.append(name)
            }
        }

        var matchedObjIDs: [String] = []
        for obj in scene.objects.values where obj.visibleFraction > 0 && obj.status != .erased {
            if hitTestObject(obj, tap: tap, tolerance: tolerance) {
                matchedObjIDs.append(obj.objectID)
            }
        }

        var matchedRefs: [LessonReference] = []
        for ref in references {
            guard let resolved = resolve(ref, in: scene) else { continue }
            if hitTestResolved(resolved, tap: tap, tolerance: tolerance) {
                matchedRefs.append(ref)
            }
        }

        return BoardPickResult(
            objectIDs: matchedObjIDs.sorted(),
            matchedPointNames: matchedPts,
            matchedReferences: matchedRefs
        )
    }

    // MARK: - 几何线段匹配与共线分段检查

    private struct SegmentMatch {
        var objectID: String?
        var progress: Double
        var startedFromA: Bool
    }

    private static func matchSegmentInScene(a: LessonPoint, b: LessonPoint, scene: LessonSceneIndex) -> SegmentMatch? {
        let abLen = a.distance(to: b)
        guard abLen > 1e-6 else { return nil }
        let tol = 1.5

        // 先查找精确端点匹配（含未画完半笔，返回其真实 progress）
        var bestPartial: SegmentMatch? = nil
        for edge in scene.edges {
            let direct = edge.a.distance(to: a) <= tol && edge.b.distance(to: b) <= tol
            let reverse = edge.a.distance(to: b) <= tol && edge.b.distance(to: a) <= tol
            if direct || reverse {
                if edge.progress >= 1.0 {
                    return SegmentMatch(objectID: edge.objectID, progress: 1.0, startedFromA: direct)
                }
                if bestPartial == nil || edge.progress > bestPartial!.progress {
                    bestPartial = SegmentMatch(objectID: edge.objectID, progress: edge.progress, startedFromA: direct)
                }
            }
        }

        // 再查找共线分段（例如 BC 上已有中点 D 时定位 BD 与 DC；仅支持已完成边，绝不从半笔中凭空切出）
        for edge in scene.edges where edge.progress >= 1.0 {
            if pointLiesOnSegment(a, segStart: edge.a, segEnd: edge.b, tol: tol)
                && pointLiesOnSegment(b, segStart: edge.a, segEnd: edge.b, tol: tol) {
                return SegmentMatch(objectID: edge.objectID, progress: 1.0, startedFromA: true)
            }
        }

        return bestPartial
    }

    private static func hasVisibleRayOrCollinearSegment(from o: LessonPoint, toward p: LessonPoint, scene: LessonSceneIndex) -> Bool {
        if let seg = matchSegmentInScene(a: o, b: p, scene: scene), seg.progress >= 1.0 {
            return true
        }
        // 检查是否存在从 o 出发且同方向经过 p 的已知已完成边
        let opLen = o.distance(to: p)
        guard opLen > 1e-6 else { return false }
        let ux = (p.x - o.x) / opLen
        let uy = (p.y - o.y) / opLen
        for edge in scene.edges where edge.progress >= 1.0 {
            let candidates: [(LessonPoint, LessonPoint)] = [(edge.a, edge.b), (edge.b, edge.a)]
            for (start, end) in candidates {
                guard start.distance(to: o) <= 1.5 || pointLiesOnSegment(o, segStart: start, segEnd: end, tol: 1.5) else { continue }
                let vx = end.x - o.x
                let vy = end.y - o.y
                let vl = hypot(vx, vy)
                guard vl > 1e-6 else { continue }
                let cosAngle = (vx / vl) * ux + (vy / vl) * uy
                if cosAngle > 0.999 {
                    return true
                }
            }
        }
        return false
    }

    public static func pointLiesOnSegment(_ p: LessonPoint, segStart a: LessonPoint, segEnd b: LessonPoint, tol: Double = 1.5) -> Bool {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-9 else { return p.distance(to: a) <= tol }
        let t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq
        if t < -tol / sqrt(lenSq) || t > 1.0 + tol / sqrt(lenSq) { return false }
        let clampedT = min(1.0, max(0.0, t))
        let proj = LessonPoint(x: a.x + clampedT * dx, y: a.y + clampedT * dy)
        return p.distance(to: proj) <= tol
    }

    private static func distinctIncidentRays(at o: LessonPoint, edges: [LessonSceneIndex.EdgeRecord]) -> [LessonPoint] {
        var rays: [LessonPoint] = []
        for edge in edges {
            // 若 o 是边端点，直接取另一端；若 o 在边内部（如底边中点 D 在 BC 上），产生两条相反方向射线
            var targets: [LessonPoint] = []
            if edge.a.distance(to: o) < 1.0 && edge.b.distance(to: o) >= 1.0 {
                targets.append(edge.b)
            } else if edge.b.distance(to: o) < 1.0 && edge.a.distance(to: o) >= 1.0 {
                targets.append(edge.a)
            } else if pointLiesOnSegment(o, segStart: edge.a, segEnd: edge.b, tol: 1.0) {
                if edge.a.distance(to: o) >= 1.0 { targets.append(edge.a) }
                if edge.b.distance(to: o) >= 1.0 { targets.append(edge.b) }
            }
            for v in targets {
                let ang = atan2(v.y - o.y, v.x - o.x) * 180 / .pi
                if let idx = rays.firstIndex(where: { existing in
                    let eAng = atan2(existing.y - o.y, existing.x - o.x) * 180 / .pi
                    let diff = abs(((ang - eAng + 540).truncatingRemainder(dividingBy: 360)) - 180)
                    return diff < 0.8 || abs(diff - 360) < 0.8
                }) {
                    if o.distance(to: v) > o.distance(to: rays[idx]) {
                        rays[idx] = v
                    }
                } else {
                    rays.append(v)
                }
            }
        }
        return rays
    }

    private static func visiblePoints(of obj: LessonObject) -> [LessonPoint] {
        if obj.visibleFraction < 1.0, let end = obj.geometry.currentEnd, let first = obj.geometry.points.first {
            return [first, end]
        }
        return obj.geometry.points
    }

    private static func hitTestObject(_ obj: LessonObject, tap: LessonPoint, tolerance: Double) -> Bool {
        let pts = visiblePoints(of: obj)
        switch obj.kind {
        case .line, .arrow:
            guard pts.count >= 2 else { return false }
            return pointLiesOnSegment(tap, segStart: pts[0], segEnd: pts[1], tol: tolerance)
        case .poly:
            guard pts.count >= 3 else { return false }
            for i in 0..<pts.count {
                if pointLiesOnSegment(tap, segStart: pts[i], segEnd: pts[(i + 1) % pts.count], tol: tolerance) { return true }
            }
            return pointInPolygon(tap, polygon: pts)
        case .chain:
            guard pts.count >= 2 else { return false }
            for i in 0..<(pts.count - 1) {
                if pointLiesOnSegment(tap, segStart: pts[i], segEnd: pts[i + 1], tol: tolerance) { return true }
            }
            return false
        case .circle:
            guard let c = pts.first, let r = obj.geometry.radius else { return false }
            return abs(c.distance(to: tap) - r) <= tolerance
        case .point, .text:
            return pts.first.map { $0.distance(to: tap) <= tolerance } ?? false
        default:
            return pts.contains { $0.distance(to: tap) <= tolerance }
        }
    }

    private static func hitTestResolved(_ resolved: ResolvedReferenceGeometry, tap: LessonPoint, tolerance: Double) -> Bool {
        let pts = resolved.points
        switch resolved.kind {
        case .point:
            return pts.first.map { $0.distance(to: tap) <= tolerance } ?? false
        case .segment:
            guard pts.count >= 2 else { return false }
            return pointLiesOnSegment(tap, segStart: pts[0], segEnd: pts[1], tol: tolerance)
        case .polygon:
            guard pts.count >= 3 else { return false }
            for i in 0..<pts.count {
                if pointLiesOnSegment(tap, segStart: pts[i], segEnd: pts[(i + 1) % pts.count], tol: tolerance) { return true }
            }
            return pointInPolygon(tap, polygon: pts)
        case .angle:
            guard pts.count == 3 else { return false }
            return pts[1].distance(to: tap) <= tolerance * 1.8
                || pointLiesOnSegment(tap, segStart: pts[1], segEnd: pts[0], tol: tolerance)
                || pointLiesOnSegment(tap, segStart: pts[1], segEnd: pts[2], tol: tolerance)
        case .circle:
            guard let c = pts.first, let r = resolved.radius else { return false }
            return abs(c.distance(to: tap) - r) <= tolerance
        default:
            return pts.contains { $0.distance(to: tap) <= tolerance }
        }
    }

    private static func pointInPolygon(_ p: LessonPoint, polygon: [LessonPoint]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i], pj = polygon[j]
            if ((pi.y > p.y) != (pj.y > p.y)) &&
                (p.x < (pj.x - pi.x) * (p.y - pi.y) / ((pj.y - pi.y) == 0 ? 1e-12 : (pj.y - pi.y)) + pi.x) {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

// MARK: - 顶点自动命名与共享合并（规范第 10.1 & 16.1 节）

public enum VertexLabelAllocator {
    public static let defaultMergeTolerance: Double = 1.0

    public static func isVertexName(_ s: String) -> Bool {
        s.range(of: #"^[A-Z][0-9'′″₀-₉]{0,5}$"#, options: .regularExpression) != nil
    }

    /// 确定性空闲字母生成：`A...Z`, `A1...Z1`, `A2...`。
    public static func freeName(at index: Int) -> String {
        let letter = String(UnicodeScalar(65 + (index % 26))!)
        return index >= 26 ? "\(letter)\(index / 26)" : letter
    }

    /// 沿路径累计弧长计算当前进度 `t` 笔尖已到达的顶点子集（绝不提前显露未到达顶点）。
    public static func reachedVertices(
        _ vertices: [LessonPoint],
        closed: Bool,
        progress t: Double
    ) -> [LessonPoint] {
        guard !vertices.isEmpty else { return [] }
        if t <= 0 { return [] }
        if t >= 1 { return vertices }
        if vertices.count == 1 { return vertices }

        var segLengths: [Double] = []
        segLengths.reserveCapacity(vertices.count)
        var total = 0.0
        for i in 1..<vertices.count {
            let d = vertices[i - 1].distance(to: vertices[i])
            segLengths.append(d)
            total += d
        }
        if closed, let first = vertices.first, let last = vertices.last {
            total += first.distance(to: last)
        }
        guard total > 1e-9 else { return [vertices[0]] }

        var count = 1
        var remaining = total * t
        for len in segLengths {
            remaining -= len
            if remaining < -0.01 { break }
            count += 1
        }
        return Array(vertices.prefix(min(count, vertices.count)))
    }

    /// 为单步中的几何图元确定性分配并合并顶点名（同一构造容差 `1.0` 逻辑单位共享字母）。
    public static func assignVertices(
        for step: inout LessonStep,
        knownPoints: [String: LessonPoint],
        isPhotoBase: Bool = false,
        onBaseDiagram: Bool = false,
        mergeTolerance: Double = defaultMergeTolerance
    ) -> [String: LessonPoint] {
        var workingPoints = knownPoints
        var knownCanons = Set(workingPoints.keys.map(LessonSafetyValidator.canonicalPointName))
        for anchor in step.anchors {
            let canon = LessonSafetyValidator.canonicalPointName(anchor.name)
            if knownCanons.insert(canon).inserted {
                workingPoints[anchor.name] = anchor.point
            }
        }

        // 已命名顶点表（仅记录合法顶点字母）
        var places: [(name: String, point: LessonPoint)] = workingPoints
            .filter { isVertexName($0.key) }
            .sorted(by: { $0.key < $1.key })
            .map { ($0.key, $0.value) }
        var used = Set(workingPoints.keys.map(LessonSafetyValidator.canonicalPointName))

        func locatedName(near p: LessonPoint) -> String? {
            places.first { $0.point.distance(to: p) <= mergeTolerance }?.name
        }

        // 收集显式 text 单字母标签作为候选
        var nearbyTexts: [(value: String, point: LessonPoint)] = []
        // 预先顺序求值本步所有图元在完整状态下的顶点
        struct EvaluatedFigure {
            var opIndex: Int
            var kind: LessonOpKind
            var points: [LessonPoint]
            var closed: Bool
            var sourceExprNames: [String?]
        }

        var figures: [EvaluatedFigure] = []
        for (idx, item) in step.ops.enumerated() {
            switch item.op {
            case .define(let name, let expr):
                if case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: workingPoints) {
                    workingPoints[name] = pt
                    let canon = LessonSafetyValidator.canonicalPointName(name)
                    used.insert(canon)
                    if isVertexName(name) {
                        if let i = places.firstIndex(where: { LessonSafetyValidator.canonicalPointName($0.name) == canon }) {
                            places[i] = (places[i].name, pt)
                        } else {
                            places.append((name, pt))
                        }
                    }
                }
            case .point(let name, let expr, _, _, _):
                if case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: workingPoints) {
                    workingPoints[name] = pt
                    let canon = LessonSafetyValidator.canonicalPointName(name)
                    used.insert(canon)
                    if isVertexName(name) {
                        if let i = places.firstIndex(where: { LessonSafetyValidator.canonicalPointName($0.name) == canon }) {
                            places[i] = (places[i].name, pt)
                        } else {
                            places.append((name, pt))
                        }
                    }
                }
            case .text(let expr, let text, _, _):
                if isVertexName(text), case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: workingPoints) {
                    nearbyTexts.append((text, pt))
                }
            case .line(let a, let b, _, _):
                if case .success(let pa) = LessonPointEvaluator.evaluate(a, points: workingPoints),
                   case .success(let pb) = LessonPointEvaluator.evaluate(b, points: workingPoints) {
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .line, points: [pa, pb], closed: false,
                        sourceExprNames: [exprName(a), exprName(b)]
                    ))
                }
            case .poly(let exprs, _, _):
                let pts = exprs.compactMap { e -> LessonPoint? in
                    if case .success(let p) = LessonPointEvaluator.evaluate(e, points: workingPoints) { return p }
                    return nil
                }
                if pts.count == exprs.count {
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .poly, points: pts, closed: true,
                        sourceExprNames: exprs.map(exprName)
                    ))
                }
            case .chain(let exprs, _, _):
                let pts = exprs.compactMap { e -> LessonPoint? in
                    if case .success(let p) = LessonPointEvaluator.evaluate(e, points: workingPoints) { return p }
                    return nil
                }
                if pts.count == exprs.count {
                    let isClosedLoop = pts.count >= 4 && pts[0].distance(to: pts[pts.count - 1]) < 0.1
                    let uniquePts = isClosedLoop ? Array(pts.dropLast()) : pts
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .chain, points: uniquePts, closed: isClosedLoop,
                        sourceExprNames: Array(exprs.prefix(uniquePts.count)).map(exprName)
                    ))
                }
            case .path(_, _, let closedPoly, _, _):
                if let poly = closedPoly, !poly.isEmpty {
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .path, points: poly, closed: true,
                        sourceExprNames: Array(repeating: nil, count: poly.count)
                    ))
                }
            case .circle(let centerExpr, _, _, _):
                if case .success(let c) = LessonPointEvaluator.evaluate(centerExpr, points: workingPoints) {
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .circle, points: [c], closed: false,
                        sourceExprNames: [exprName(centerExpr)]
                    ))
                }
            case .rect(let originExpr, let w, let h, _, _):
                if case .success(let o) = LessonPointEvaluator.evaluate(originExpr, points: workingPoints) {
                    let corners = [o, LessonPoint(x: o.x + w, y: o.y), LessonPoint(x: o.x + w, y: o.y + h), LessonPoint(x: o.x, y: o.y + h)]
                    figures.append(EvaluatedFigure(
                        opIndex: idx, kind: .rect, points: corners, closed: true,
                        sourceExprNames: Array(repeating: nil, count: 4)
                    ))
                }
            default:
                break
            }
        }

        // 从 focus / line / say 提取命名提示
        var refs: [ScannedGeometryReference] = []
        for f in step.focus {
            if let t = f.target { refs.append(contentsOf: LessonReferenceResolver.scanReferences(in: t)) }
        }
        refs.append(contentsOf: LessonReferenceResolver.scanReferences(in: step.line))
        refs.append(contentsOf: LessonReferenceResolver.scanReferences(in: step.say))

        // 若多条连续 line 围成一个闭合多边形，匹配对应多边形命名提示
        var lineLoopHints: [Int: [String]] = [:]
        let lineFigs = figures.filter { $0.kind == .line }
        for ref in refs where ref.kind == .polygon && (3...12).contains(ref.pointNames.count) {
            let n = ref.pointNames.count
            guard lineFigs.count >= n else { continue }
            for k in 0...(lineFigs.count - n) {
                let loop = Array(lineFigs[k..<(k + n)])
                var validLoop = true
                for i in 0..<n {
                    let cur = loop[i]
                    let next = loop[(i + 1) % n]
                    if lineLoopHints[cur.opIndex] != nil || cur.points[1].distance(to: next.points[0]) > mergeTolerance {
                        validLoop = false
                        break
                    }
                    if let existing = places.first(where: { $0.name == ref.pointNames[i] })?.point,
                       existing.distance(to: cur.points[0]) > mergeTolerance {
                        validLoop = false
                        break
                    }
                }
                if validLoop {
                    for i in 0..<n {
                        lineLoopHints[loop[i].opIndex] = [ref.pointNames[i], ref.pointNames[(i + 1) % n]]
                    }
                    break
                }
            }
        }

        var serial = 0
        func bind(_ p: LessonPoint, suggestion: String?) -> String {
            if let existing = locatedName(near: p) { return existing }
            let near = nearbyTexts
                .filter { $0.point.distance(to: p) < 30 }
                .sorted { $0.point.distance(to: p) < $1.point.distance(to: p) }
            let wanted = near.first(where: { !used.contains(LessonSafetyValidator.canonicalPointName($0.value)) })?.value ?? suggestion
            var name = wanted ?? ""
            if !isVertexName(name) || used.contains(LessonSafetyValidator.canonicalPointName(name)) {
                while used.contains(LessonSafetyValidator.canonicalPointName(freeName(at: serial))) {
                    serial += 1
                }
                name = freeName(at: serial)
                serial += 1
            }
            used.insert(LessonSafetyValidator.canonicalPointName(name))
            places.append((name, p))
            workingPoints[name] = p
            return name
        }

        var assignments: [[String?]?] = Array(repeating: nil, count: step.ops.count)
        var claimedHints = Set<String>()
        let saysQuadOrRect = step.say.range(of: "矩形|长方形|正方形|四边形", options: .regularExpression) != nil

        for fig in figures {
            let refKind: LessonReferenceKind
            if fig.closed || fig.kind == .rect { refKind = .polygon }
            else if fig.kind == .line { refKind = .segment }
            else if fig.kind == .circle { refKind = .circle }
            else { refKind = .chain }

            let count = fig.points.count
            guard count <= 12 else { continue }

            let hintPoints: [String]?
            if let loopHint = lineLoopHints[fig.opIndex] {
                hintPoints = loopHint
            } else if let matched = refs.first(where: { r in
                guard r.kind == refKind && r.pointNames.count == count else { return false }
                let sig = r.pointNames.joined(separator: "|")
                guard !claimedHints.contains(sig) else { return false }
                return r.pointNames.enumerated().allSatisfy { (i, n) in
                    guard let existing = places.first(where: { $0.name == n })?.point else { return true }
                    return existing.distance(to: fig.points[i]) <= mergeTolerance
                }
            }) {
                claimedHints.insert(matched.pointNames.joined(separator: "|"))
                hintPoints = matched.pointNames
            } else {
                hintPoints = nil
            }

            let autoLabel = !isPhotoBase && (
                fig.closed
                    || (refKind == .segment && (!onBaseDiagram || hintPoints != nil))
                    || (refKind == .circle && (!onBaseDiagram || hintPoints != nil))
                    || (fig.kind == .rect && (hintPoints != nil || saysQuadOrRect))
            )

            var names: [String?] = []
            names.reserveCapacity(count)
            for (j, p) in fig.points.enumerated() {
                if let srcName = fig.sourceExprNames[j], isVertexName(srcName),
                   let existing = places.first(where: { $0.name == srcName })?.point,
                   existing.distance(to: p) <= mergeTolerance {
                    names.append(srcName)
                    continue
                }
                if let existing = locatedName(near: p) {
                    names.append(existing)
                    continue
                }
                if !autoLabel && hintPoints == nil {
                    names.append(nil)
                    continue
                }
                let suggestion = (j < (hintPoints?.count ?? 0) ? hintPoints?[j] : nil) ?? (refKind == .circle ? "O" : nil)
                names.append(bind(p, suggestion: suggestion))
            }
            if names.contains(where: { $0 != nil }) {
                assignments[fig.opIndex] = names
            }
        }

        step.assignedVertices = assignments
        return workingPoints
    }

    private static func exprName(_ expr: LessonPointExpr) -> String? {
        if case .named(let n) = expr { return n }
        return nil
    }
}

// MARK: - 顶点标签外侧扇区与碰撞避让排版（规范第 10.2 & 16.1 节）

public struct VertexLabelInput: Hashable, Sendable {
    public var name: String
    public var point: LessonPoint
    public var colorHex: String

    public init(name: String, point: LessonPoint, colorHex: String = LessonColor.vertexInk.hex) {
        self.name = name
        self.point = point
        self.colorHex = colorHex
    }
}

/// 每个答疑窗口只保留最近一次顶点排版。笔尖、口播或板书进度变化不影响排版。
public final class LessonVertexLayoutCache {
    private var lessonID: UUID?
    private var vertices: [VertexLabelInput] = []
    private var edges: [(LessonPoint, LessonPoint)] = []
    private var obstacles: [LessonRect] = []
    private var labels: [PlacedVertexLabel] = []

    public init() {}

    fileprivate func resolve(
        lessonID: UUID,
        vertices: [VertexLabelInput],
        edges: [(LessonPoint, LessonPoint)],
        obstacles: [LessonRect]
    ) -> [PlacedVertexLabel] {
        if self.lessonID == lessonID, self.vertices == vertices, self.obstacles == obstacles,
           self.edges.elementsEqual(edges, by: ==) {
            return labels
        }
        self.lessonID = lessonID
        self.vertices = vertices
        self.edges = edges
        self.obstacles = obstacles
        labels = VertexLabelLayout.layout(vertices: vertices, edges: edges, obstacles: obstacles)
        return labels
    }
}

public enum VertexLabelLayout {
    public static let boardWidth: Double = 550
    public static let boardHeight: Double = 548
    public static let padding: Double = 3
    public static let fontSize: Double = 21

    private struct Box {
        var x: Double
        var y: Double
        var hw: Double
        var hh: Double
    }

    private struct Seg {
        var x: Double
        var y: Double
        var dx: Double
        var dy: Double
        var left: Double
        var right: Double
        var top: Double
        var bottom: Double
    }

    private struct Candidate {
        var box: Box
        var score: Double
        var leader: Seg?
    }

    private struct Direction {
        var u: Double
        var w: Double
        var score: Double
    }

    private struct VertexPlan {
        var name: String
        var x: Double
        var y: Double
        var colorHex: String
        var hw: Double
        var hh: Double
        var origin: Box
        var options: [Candidate]
        var freeCount: Int
        var chosen: Candidate?
    }

    /// 针对整图一次性计算全部顶点位置；`visibleNames` 仅作显隐蒙版，绝不引起已显示标签跳动！
    public static func layout(
        vertices: [VertexLabelInput],
        edges: [(LessonPoint, LessonPoint)],
        obstacles: [LessonRect] = [],
        visibleNames: Set<String>? = nil
    ) -> [PlacedVertexLabel] {
        if let mask = visibleNames, mask.isEmpty { return [] }

        var validPoints: [(name: String, x: Double, y: Double, colorHex: String, box: Box)] = []
        for v in vertices {
            guard v.point.isFinite,
                  v.point.x >= 0, v.point.x <= boardWidth,
                  v.point.y >= 0, v.point.y <= boardHeight else { continue }
            let cleanName = LessonSafetyValidator.cleanedText(v.name, limit: 24)
            guard !cleanName.isEmpty else { continue }
            let safeColor = LessonColor.isValidHexColor(v.colorHex) ? v.colorHex : LessonColor.vertexInk.hex
            validPoints.append((cleanName, v.point.x, v.point.y, safeColor, Box(x: v.point.x, y: v.point.y, hw: 0, hh: 0)))
        }
        guard !validPoints.isEmpty else { return [] }

        let segments: [Seg] = edges.compactMap { makeSegment($0.0, $0.1) }
        let blocked: [Box] = obstacles.compactMap { rect -> Box? in
            guard rect.isFiniteNonNegative else { return nil }
            return Box(x: rect.x + rect.width * 0.5, y: rect.y + rect.height * 0.5, hw: rect.width * 0.5, hh: rect.height * 0.5)
        }

        let allPointBoxes = validPoints.map(\.box)

        // 先为所有顶点计算局部可行方向，按最拥挤（freeCount 最少）优先排布
        var plans: [VertexPlan] = validPoints.map { vp in
            let sz = labelHalfSize(vp.name)
            let reach = max(140.0, 2.0 * sz.hw + 105.0)
            let local = Box(x: vp.x, y: vp.y, hw: reach, hh: reach)
            let nearEdges = segments.filter { touches($0, box: local, gap: 0) }
            let nearPoints = allPointBoxes.filter { overlap(local, $0, gap: reach) }
            let nearBlocks = blocked.filter { overlap(local, $0, gap: 3) }
            let opts = buildChoices(x: vp.x, y: vp.y, hw: sz.hw, hh: sz.hh, origin: vp.box, points: nearPoints, edges: nearEdges, blocked: nearBlocks)
            let free = opts.filter { $0.score < 30 }.count
            return VertexPlan(
                name: vp.name, x: vp.x, y: vp.y, colorHex: vp.colorHex,
                hw: sz.hw, hh: sz.hh, origin: vp.box,
                options: opts, freeCount: free, chosen: nil
            )
        }

        let order = plans.indices.sorted { a, b in
            if plans[a].freeCount != plans[b].freeCount { return plans[a].freeCount < plans[b].freeCount }
            return plans[a].options.count < plans[b].options.count
        }

        var placed: [Candidate] = []
        for idx in order {
            let chosen = chooseBest(for: plans[idx], placed: placed, allPoints: allPointBoxes, allEdges: segments, allBlocked: blocked)
            plans[idx].chosen = chosen
            if let chosen { placed.append(chosen) }
        }

        // 按输入顺序恢复输出并应用显隐蒙版
        var output: [PlacedVertexLabel] = []
        for p in plans {
            if let mask = visibleNames, !mask.contains(p.name) { continue }
            guard let chosen = p.chosen else { continue }
            let rect = LessonRect(
                x: chosen.box.x - chosen.box.hw,
                y: chosen.box.y - chosen.box.hh,
                width: chosen.box.hw * 2,
                height: chosen.box.hh * 2
            )
            let lStart = chosen.leader.map { LessonPoint(x: $0.x, y: $0.y) }
            let lEnd = chosen.leader.map { LessonPoint(x: $0.x + $0.dx, y: $0.y + $0.dy) }
            output.append(PlacedVertexLabel(
                name: p.name,
                vertex: LessonPoint(x: p.x, y: p.y),
                labelCenter: LessonPoint(x: chosen.box.x, y: chosen.box.y),
                box: rect,
                colorHex: p.colorHex,
                leaderStart: lStart,
                leaderEnd: lEnd
            ))
        }
        return output
    }

    private static func labelHalfSize(_ name: String) -> (hw: Double, hh: Double) {
        var width = 0.0
        for ch in name {
            if "MW@".contains(ch) { width += fontSize * 1.01 }
            else if "ilI1.'′".contains(ch) { width += fontSize * 0.47 }
            else if ch.isASCII && ch.isUppercase { width += fontSize * 0.78 }
            else if ch.isASCII && (ch.isLowercase || ch.isNumber) { width += fontSize * 0.66 }
            else { width += fontSize }
        }
        let hw = min(263.0, max(11.0, ceil(width * 0.5 + 2.6)))
        return (hw, 13.0)
    }

    private static func makeSegment(_ a: LessonPoint, _ b: LessonPoint) -> Seg? {
        guard a.isFinite && b.isFinite else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        guard hypot(dx, dy) >= 0.001 else { return nil }
        return Seg(
            x: a.x, y: a.y, dx: dx, dy: dy,
            left: min(a.x, b.x), right: max(a.x, b.x),
            top: min(a.y, b.y), bottom: max(a.y, b.y)
        )
    }

    private static func overlap(_ a: Box, _ b: Box, gap: Double = 0) -> Bool {
        abs(a.x - b.x) < a.hw + b.hw + gap && abs(a.y - b.y) < a.hh + b.hh + gap
    }

    private static func inside(_ b: Box) -> Bool {
        b.x - b.hw >= padding && b.y - b.hh >= padding
            && b.x + b.hw <= boardWidth - padding && b.y + b.hh <= boardHeight - padding
    }

    private static func touches(_ s: Seg, box: Box, gap: Double) -> Bool {
        let w = box.hw + gap, h = box.hh + gap
        if s.left > box.x + w || s.right < box.x - w || s.top > box.y + h || s.bottom < box.y - h {
            return false
        }
        let cross = s.dx * (box.y - s.y) - s.dy * (box.x - s.x)
        return abs(cross) <= w * abs(s.dy) + h * abs(s.dx)
    }

    private static func directions(vx: Double, vy: Double, origin: Box, edges: [Seg]) -> [Direction] {
        let tau = 2.0 * Double.pi
        var rays: [Double] = []
        for s in edges {
            guard touches(s, box: origin, gap: 1.25) else { continue }
            for (ex, ey) in [(s.x, s.y), (s.x + s.dx, s.y + s.dy)] {
                let dx = ex - vx, dy = ey - vy
                guard hypot(dx, dy) >= 1.5 else { continue }
                let angle = atan2(dy, dx)
                if !rays.contains(where: { cos($0 - angle) > 0.99999 }) {
                    rays.append(angle)
                }
            }
        }
        rays.sort()
        var angles: [Double] = []
        for i in 0..<rays.count {
            let next = (i + 1 < rays.count) ? rays[i + 1] : (rays[0] + tau)
            angles.append((rays[i] + next) * 0.5)
        }
        for i in 0..<16 {
            angles.append(Double(i - 2) * tau / 16.0)
        }
        var dirs: [Direction] = []
        for angle in angles {
            let u = cos(angle), w = sin(angle)
            if dirs.contains(where: { $0.u * u + $0.w * w > 0.99999 }) { continue }
            var clearance = Double.pi
            for ray in rays {
                let c = max(-1.0, min(1.0, cos(ray - angle)))
                clearance = min(clearance, acos(c))
            }
            var ahead = Double.infinity
            for s in edges {
                let det = u * s.dy - w * s.dx
                if abs(det) < 1e-6 { continue }
                let dx = s.x - vx, dy = s.y - vy
                let dist = (dx * s.dy - dy * s.dx) / det
                let t = (dx * w - dy * u) / det
                if t >= 0 && t <= 1 && dist > 2 {
                    ahead = min(ahead, dist)
                }
            }
            let score = (Double.pi - clearance) * 6.0 + (ahead < 135.0 ? 11.0 : 0.0) + 0.22 * (w - u)
            dirs.append(Direction(u: u, w: w, score: score))
        }
        return dirs
    }

    private static func makeCandidate(
        vx: Double, vy: Double, hw: Double, hh: Double, origin: Box,
        cx: Double, cy: Double, baseScore: Double,
        allPoints: [Box], edges: [Seg], blocked: [Box]
    ) -> Candidate? {
        let b = Box(x: cx, y: cy, hw: hw, hh: hh)
        if !inside(b) || blocked.contains(where: { overlap(b, $0, gap: 2) }) { return nil }
        let dist = hypot(cx - vx, cy - vy)
        guard dist >= 1.0 else { return nil }

        var ambiguous = false
        for p in allPoints {
            if overlap(b, p, gap: 6) { return nil }
            let isOwn = abs(p.x - origin.x) < 1e-6 && abs(p.y - origin.y) < 1e-6
            if !isOwn && hypot(cx - p.x, cy - p.y) < dist + 1.0 {
                ambiguous = true
            }
        }

        var edgeCost = 0.0
        for s in edges {
            if touches(s, box: b, gap: 2.6) { edgeCost += 150 }
            else if touches(s, box: b, gap: 5.0) { edgeCost += 3 }
        }

        let dx = (cx - vx) / dist, dy = (cy - vy) / dist
        let stopX = abs(dx) > 1e-9 ? b.hw / abs(dx) : Double.infinity
        let stopY = abs(dy) > 1e-9 ? b.hh / abs(dy) : Double.infinity
        let stop = dist - min(stopX, stopY) - 1.0

        var score = baseScore
        var leader: Seg? = nil
        if (stop > 17.0 || ambiguous) && stop > 6.0 {
            if let l = makeSegment(
                LessonPoint(x: vx + dx * 4.8, y: vy + dy * 4.8),
                LessonPoint(x: vx + dx * stop, y: vy + dy * stop)
            ) {
                leader = l
                score += 5.0 + (ambiguous ? 14.0 : 0.0)
                if blocked.contains(where: { !overlap($0, origin, gap: 1) && touches(l, box: $0, gap: 1) }) { score += 80 }
                if allPoints.contains(where: {
                    let isOwn = abs($0.x - origin.x) < 1e-6 && abs($0.y - origin.y) < 1e-6
                    return !isOwn && touches(l, box: $0, gap: 4)
                }) { score += 45 }
                for s in edges {
                    let det = l.dx * s.dy - l.dy * s.dx
                    if abs(det) < 1e-6 { continue }
                    let ax = s.x - l.x, ay = s.y - l.y
                    let t = (ax * s.dy - ay * s.dx) / det
                    let k = (ax * l.dy - ay * l.dx) / det
                    if t > 0 && t < 1 && k >= 0 && k <= 1 { score += 6 }
                }
            }
        }
        return Candidate(box: b, score: score + edgeCost, leader: leader)
    }

    private static func buildChoices(
        x: Double, y: Double, hw: Double, hh: Double, origin: Box,
        points: [Box], edges: [Seg], blocked: [Box]
    ) -> [Candidate] {
        var options: [Candidate] = []
        for dir in directions(vx: x, vy: y, origin: origin, edges: edges) {
            let radius = hw * abs(dir.u) + hh * abs(dir.w) + 8.0
            for extra in [0.0, 5.0, 11.0, 19.0, 29.0, 43.0, 60.0] {
                let d = radius + extra
                if let cand = makeCandidate(
                    vx: x, vy: y, hw: hw, hh: hh, origin: origin,
                    cx: x + d * dir.u, cy: y + d * dir.w,
                    baseScore: dir.score + extra,
                    allPoints: points, edges: edges, blocked: blocked
                ) {
                    options.append(cand)
                }
            }
        }
        options.sort { $0.score < $1.score }
        return options
    }

    private static func fit(_ cand: Candidate, placed: [Candidate]) -> Double {
        var cost = cand.score
        for b in placed {
            if overlap(cand.box, b.box, gap: 3) { return .infinity }
            if let l = b.leader, touches(l, box: cand.box, gap: 1.5) { cost += 80 }
            if let l = cand.leader, touches(l, box: b.box, gap: 1.5) { cost += 80 }
        }
        return cost
    }

    private static func chooseBest(
        for v: VertexPlan,
        placed: [Candidate],
        allPoints: [Box],
        allEdges: [Seg],
        allBlocked: [Box]
    ) -> Candidate? {
        var best: Candidate? = nil
        var bestScore = Double.infinity
        for cand in v.options {
            if cand.score >= bestScore { break }
            let cost = fit(cand, placed: placed)
            if cost < bestScore {
                best = cand
                bestScore = cost
            }
        }
        if bestScore < 145.0 { return best }
        // 极窄拥挤时全板网格搜寻合法空位并保留引导线
        var y = v.hh + padding
        while y <= boardHeight - v.hh - padding {
            var x = v.hw + padding
            while x <= boardWidth - v.hw - padding {
                let d = hypot(x - v.x, y - v.y)
                if d < bestScore,
                   let cand = makeCandidate(
                    vx: v.x, vy: v.y, hw: v.hw, hh: v.hh, origin: v.origin,
                    cx: x, cy: y, baseScore: d,
                    allPoints: allPoints, edges: allEdges, blocked: allBlocked
                   ) {
                    let cost = fit(cand, placed: placed)
                    if cost < bestScore {
                        best = cand
                        bestScore = cost
                    }
                }
                x += 8.0
            }
            y += 8.0
        }
        return best
    }
}

// MARK: - 安全静态 SVG 导出器（规范第 12.3 节：零脚本、零外链、零未公开内容）

public enum LessonSVGExporter {
    public struct ExportOptions: Hashable, Sendable {
        public var includeBoardLines: Bool
        public var includeHighlights: Bool
        /// 仅允许已获授权的裁切底图（base64 PNG/JPEG），绝不嵌入未裁切整页原图。
        public var authorizedCroppedBackdropDataURI: String?
        public var backdropRect: LessonRect?

        public init(
            includeBoardLines: Bool = false,
            includeHighlights: Bool = true,
            authorizedCroppedBackdropDataURI: String? = nil,
            backdropRect: LessonRect? = nil
        ) {
            self.includeBoardLines = includeBoardLines
            self.includeHighlights = includeHighlights
            self.authorizedCroppedBackdropDataURI = authorizedCroppedBackdropDataURI
            self.backdropRect = backdropRect
        }
    }

    public static func exportStaticSVG(
        from snapshot: LessonPresentationSnapshot,
        options: ExportOptions = ExportOptions()
    ) -> String {
        let width: Double = options.includeBoardLines ? 1120 : snapshot.boardSize.width
        let height: Double = snapshot.boardSize.height
        var parts: [String] = []
        parts.append(#"<svg xmlns="http://www.w3.org/2000/svg" width="\#(fmt(width))" height="\#(fmt(height))" viewBox="0 0 \#(fmt(width)) \#(fmt(height))">"#)
        parts.append(##"<rect x="0" y="0" width="\##(fmt(width))" height="\##(fmt(height))" fill="#FFFFFF"/>"##)

        // 可选授权裁切底图（严格拒绝外链与非图像 URI）
        if let uri = options.authorizedCroppedBackdropDataURI,
           isSafeInlineImageDataURI(uri),
           let rect = options.backdropRect, rect.isValidPositive {
            parts.append(#"<image x="\#(fmt(rect.x))" y="\#(fmt(rect.y))" width="\#(fmt(rect.width))" height="\#(fmt(rect.height))" href="\#(escapeXML(uri))" preserveAspectRatio="xMidYMid meet"/>"#)
        }

        // 左图公开已画图元（严格过滤 visibleFraction > 0 且未擦除）
        parts.append(#"<g data-layer="geometry">"#)
        for obj in snapshot.visibleObjects where obj.visibleFraction > 0 && obj.status != .erased && obj.status != .rejected {
            let color = safeHex(obj.style.colorHex)
            let dashAttr = obj.style.dashed ? #" stroke-dasharray="8 6""# : ""
            let opacityAttr = obj.style.opacity < 0.999 ? #" opacity="\#(fmt(obj.style.opacity))""# : ""
            let pts = obj.geometry.points

            switch obj.kind {
            case .line, .arrow:
                guard pts.count >= 2 else { continue }
                let endPt = (obj.visibleFraction < 1.0 ? obj.geometry.currentEnd : nil) ?? pts[1]
                parts.append(#"<path d="M\#(fmt(pts[0].x)) \#(fmt(pts[0].y)) L\#(fmt(endPt.x)) \#(fmt(endPt.y))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))" stroke-linecap="round"\#(dashAttr)\#(opacityAttr)/>"#)
                if obj.kind == .arrow && obj.visibleFraction > 0.78 {
                    let dx = pts[1].x - pts[0].x, dy = pts[1].y - pts[0].y
                    let len = hypot(dx, dy)
                    if len > 1e-6 {
                        let ux = dx / len, uy = dy / len
                        let frac = min(1.0, max(0.0, (obj.visibleFraction - 0.78) / 0.22))
                        let k = min(14.0, len * 0.4) * frac
                        let bx = endPt.x - ux * k, by = endPt.y - uy * k
                        for sign in [-1.0, 1.0] {
                            let wx = bx - uy * sign * k * 0.48
                            let wy = by + ux * sign * k * 0.48
                            parts.append(#"<path d="M\#(fmt(endPt.x)) \#(fmt(endPt.y)) L\#(fmt(wx)) \#(fmt(wy))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))" stroke-linecap="round"\#(opacityAttr)/>"#)
                        }
                    }
                }
            case .poly, .chain:
                guard pts.count >= 2 else { continue }
                let d = "M" + pts.map { "\(fmt($0.x)) \(fmt($0.y))" }.joined(separator: " L") + (obj.geometry.isClosed ? " Z" : "")
                let progAttr = obj.visibleFraction < 1.0 ? #" pathLength="1" stroke-dasharray="\#(fmt(obj.visibleFraction)) 1""# : dashAttr
                parts.append(#"<path d="\#(d)" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))" stroke-linecap="round" stroke-linejoin="round"\#(progAttr)\#(opacityAttr)/>"#)
            case .circle:
                guard let c = pts.first, let r = obj.geometry.radius, r > 0 else { continue }
                let progAttr = obj.visibleFraction < 1.0 ? #" pathLength="1" stroke-dasharray="\#(fmt(obj.visibleFraction)) 1""# : dashAttr
                parts.append(#"<circle cx="\#(fmt(c.x))" cy="\#(fmt(c.y))" r="\#(fmt(r))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))"\#(progAttr)\#(opacityAttr)/>"#)
            case .ring:
                guard let c = pts.first, let rx = obj.geometry.rx, let ry = obj.geometry.ry else { continue }
                parts.append(#"<ellipse cx="\#(fmt(c.x))" cy="\#(fmt(c.y))" rx="\#(fmt(rx))" ry="\#(fmt(ry))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))"\#(dashAttr)\#(opacityAttr)/>"#)
            case .rect:
                guard let o = pts.first, let w = obj.geometry.width, let h = obj.geometry.height else { continue }
                parts.append(#"<rect x="\#(fmt(o.x))" y="\#(fmt(o.y))" width="\#(fmt(w))" height="\#(fmt(h))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))"\#(dashAttr)\#(opacityAttr)/>"#)
            case .point:
                guard let p = pts.first else { continue }
                parts.append(##"<circle cx="\##(fmt(p.x))" cy="\##(fmt(p.y))" r="5.3" fill="\##(color)" stroke="#FFFFFF" stroke-width="1.6"\##(opacityAttr)/>"##)
            case .right:
                guard pts.count == 3 else { continue }
                let d = "M\(fmt(pts[0].x)) \(fmt(pts[0].y)) L\(fmt(pts[1].x)) \(fmt(pts[1].y)) L\(fmt(pts[2].x)) \(fmt(pts[2].y))"
                parts.append(#"<path d="\#(d)" fill="none" stroke="\#(color)" stroke-width="2.5" stroke-linejoin="round"\#(opacityAttr)/>"#)
            case .arc:
                guard let c = pts.first, let r = obj.geometry.radius,
                      let startDeg = obj.geometry.startDeg, let endDeg = obj.geometry.endDeg else { continue }
                let delta = (endDeg - startDeg) * obj.visibleFraction
                guard abs(delta) > 1e-6 else { continue }
                let a1 = startDeg * .pi / 180.0
                let a2 = (startDeg + delta) * .pi / 180.0
                let sx = c.x + r * cos(a1), sy = c.y + r * sin(a1)
                let ex = c.x + r * cos(a2), ey = c.y + r * sin(a2)
                let largeArc = abs(delta) > 180 ? 1 : 0
                let sweep = delta > 0 ? 1 : 0
                parts.append(#"<path d="M\#(fmt(sx)) \#(fmt(sy)) A\#(fmt(r)) \#(fmt(r)) 0 \#(largeArc) \#(sweep) \#(fmt(ex)) \#(fmt(ey))" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))" stroke-linecap="round"\#(opacityAttr)/>"#)
            case .path:
                guard let data = obj.geometry.pathData,
                      case .success(let verified) = LessonPathSanitizer.parseAndRebuild(data) else { continue }
                let progAttr = obj.visibleFraction < 1.0 ? #" pathLength="1" stroke-dasharray="\#(fmt(obj.visibleFraction)) 1""# : dashAttr
                parts.append(#"<path d="\#(verified.canonicalData)" fill="none" stroke="\#(color)" stroke-width="\#(fmt(obj.style.lineWidth))" stroke-linecap="round" stroke-linejoin="round"\#(progAttr)\#(opacityAttr)/>"#)
            case .text:
                guard let p = pts.first, let text = obj.geometry.text else { continue }
                let fs = obj.geometry.fontSize ?? 20
                parts.append(##"<text x="\##(fmt(p.x))" y="\##(fmt(p.y))" fill="\##(color)" font-size="\##(fmt(fs))" font-family="-apple-system, 'PingFang SC', sans-serif" paint-order="stroke" stroke="#FFFFFF" stroke-width="3.4">\##(escapeXML(text))</text>"##)
            case .let, .id, .complete, .erase,
                 .clearAI, .eraseGroup, .eraseRegion, .lassoGroup, .translate, .rotate, .scale:
                continue
            }
        }
        parts.append("</g>")

        // 可选已激活高亮层（严格使用已裁剪坐标）
        if options.includeHighlights && !snapshot.activeHighlights.isEmpty {
            parts.append(#"<g data-layer="highlights" fill="none" stroke-linecap="round" stroke-linejoin="round">"#)
            for h in snapshot.activeHighlights {
                let c = safeHex(h.colorHex)
                switch h.kind {
                case .segment where h.points.count >= 2:
                    let d = "M\(fmt(h.points[0].x)) \(fmt(h.points[0].y)) L\(fmt(h.points[1].x)) \(fmt(h.points[1].y))"
                    parts.append(#"<path data-focus="\#(escapeXML(h.label))" d="\#(d)" stroke="\#(c)" stroke-width="13" stroke-opacity="0.22"/>"#)
                    parts.append(#"<path d="\#(d)" stroke="\#(c)" stroke-width="2.6" stroke-opacity="0.96"/>"#)
                case .polygon where h.points.count >= 3:
                    let d = "M" + h.points.map { "\(fmt($0.x)) \(fmt($0.y))" }.joined(separator: " L") + " Z"
                    parts.append(#"<path data-focus="\#(escapeXML(h.label))" d="\#(d)" fill="\#(c)" fill-opacity="0.11" stroke="\#(c)" stroke-width="10" stroke-opacity="0.22"/>"#)
                case .point where !h.points.isEmpty:
                    let p = h.points[0]
                    parts.append(#"<circle data-focus="\#(escapeXML(h.label))" cx="\#(fmt(p.x))" cy="\#(fmt(p.y))" r="10" fill="\#(c)" fill-opacity="0.16" stroke="\#(c)" stroke-width="2.5"/>"#)
                case .angle where h.points.count == 3:
                    let a = h.points[0], o = h.points[1], b = h.points[2]
                    let d = "M\(fmt(a.x)) \(fmt(a.y)) L\(fmt(o.x)) \(fmt(o.y)) L\(fmt(b.x)) \(fmt(b.y))"
                    parts.append(#"<path data-focus="\#(escapeXML(h.label))" d="\#(d)" stroke="\#(c)" stroke-width="8" stroke-opacity="0.25"/>"#)
                case .circle where !h.points.isEmpty && (h.radius ?? 0) > 0:
                    let o = h.points[0]
                    parts.append(#"<circle data-focus="\#(escapeXML(h.label))" cx="\#(fmt(o.x))" cy="\#(fmt(o.y))" r="\#(fmt(h.radius!))" fill="\#(c)" fill-opacity="0.09" stroke="\#(c)" stroke-width="8" stroke-opacity="0.25"/>"#)
                default:
                    break
                }
            }
            parts.append("</g>")
        }

        // 顶点字母与圆点（仅已显露顶点）
        if !snapshot.visibleVertexLabels.isEmpty {
            parts.append(#"<g data-layer="vertices" text-anchor="middle" dominant-baseline="central" font-family="Avenir Next, Helvetica Neue, Arial, sans-serif" font-size="21" font-weight="700">"#)
            for v in snapshot.visibleVertexLabels {
                let c = safeHex(v.colorHex)
                if let ls = v.leaderStart, let le = v.leaderEnd {
                    parts.append(#"<path d="M\#(fmt(ls.x)) \#(fmt(ls.y)) L\#(fmt(le.x)) \#(fmt(le.y))" fill="none" stroke="\#(c)" stroke-width="1.35" stroke-dasharray="2 2.4" stroke-opacity="0.72"/>"#)
                }
                parts.append(##"<circle cx="\##(fmt(v.vertex.x))" cy="\##(fmt(v.vertex.y))" r="3.5" fill="\##(c)" stroke="#FFFFFF" stroke-width="2.5" paint-order="stroke fill"/>"##)
                parts.append(##"<text data-vertex="\##(escapeXML(v.name))" x="\##(fmt(v.labelCenter.x))" y="\##(fmt(v.labelCenter.y))" fill="\##(c)" stroke="#FFFFFF" stroke-width="4" stroke-linejoin="round" paint-order="stroke fill">\##(escapeXML(v.name))</text>"##)
            }
            parts.append("</g>")
        }

        // 可选右侧已公开板书行
        if options.includeBoardLines {
            parts.append(##"<line x1="558" y1="48" x2="558" y2="500" stroke="#DCE5F1" stroke-width="1.3"/>"##)
            if let title = snapshot.title, !title.isEmpty {
                parts.append(##"<text x="610" y="84" fill="#1C2A42" font-size="28" font-weight="650" font-family="-apple-system, 'PingFang SC', sans-serif">\##(escapeXML(title))</text>"##)
            }
            for (idx, line) in snapshot.revealedLines.enumerated() where !line.visibleText.isEmpty {
                let y = 160.0 + Double(idx) * 58.0
                parts.append(##"<text x="610" y="\##(fmt(y))" fill="#1C2A42" font-size="24" font-family="-apple-system, 'PingFang SC', sans-serif">\##(escapeXML(line.visibleText))</text>"##)
            }
        }

        parts.append("</svg>")
        return parts.joined(separator: "\n")
    }

    private static func isSafeInlineImageDataURI(_ uri: String) -> Bool {
        let lower = uri.lowercased()
        guard lower.hasPrefix("data:image/png;base64,") || lower.hasPrefix("data:image/jpeg;base64,") else {
            return false
        }
        return !uri.contains("<") && !uri.contains(">") && !uri.contains("\"")
    }

    private static func safeHex(_ raw: String) -> String {
        LessonColor.isValidHexColor(raw) ? raw : LessonColor.defaultInk.hex
    }

    private static func fmt(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        if r == r.rounded() && abs(r) < 1e9 { return String(Int64(r)) }
        return String(r)
    }

    private static func escapeXML(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.append(ch)
            }
        }
        return out
    }
}

// MARK: - 串行状态机 LessonReducer（规范第 05.2、05.3、11.2 & 11.3 节）

/// 讲题会话显式阶段（非单布尔 `isLoading`）。
public enum LessonPhase: String, Codable, Hashable, Sendable {
    case idle
    case selecting
    case ready
    case listening
    case transcribing
    case requesting
    case buffering
    case playing
    case waiting
    case paused
    case interrupted
    case answeringBranch
    case awaitingAnchor
    case recoverableError
    case ended
}

/// 打断原因。
public enum LessonInterruptReason: String, Codable, Hashable, Sendable {
    case tapPause
    case voiceBargeIn
    case serverInterrupt
    case selectFormula
    case startTyping
    case startDragging
    case sourceChanged
    case backgrounded
    case audioRouteChanged
    case userStop
}

/// 串行状态机副作用指令（由外层适配器在对应隔离域执行）。
public enum LessonEffect: Equatable, Sendable {
    case stopAudioAndFreezePen(playbackToken: UUID)
    case cancelRemoteTurn(identity: LessonSessionIdentity)
    case preheatSpeech(identity: LessonSessionIdentity, stepIndex: Int, say: String)
    case prepareStepPlayback(identity: LessonSessionIdentity, stepIndex: Int, step: LessonStep)
    case saveCheckpoint(LessonCheckpoint)
    case emitPresentationSnapshot(LessonPresentationSnapshot)
    case requestSingleRepair(identity: LessonSessionIdentity, rejection: LessonStepRejection)
    case discardStaleEvent(reason: String)
}

/// 讲题核心状态（单一事实来源）。
public struct LessonState: Codable, Hashable, Sendable {
    public var identity: LessonSessionIdentity
    public var phase: LessonPhase
    public var source: LessonSource
    public var plan: LessonPlan
    public var sceneRevision: Int
    public var playbackToken: UUID
    public var currentStepIndex: Int
    public var currentStepProgress: Double
    public var currentOpProgresses: [Double]
    public var activeVoiceClip: LessonVoiceClip?
    public var objects: [String: LessonObject]
    public var objectOrder: [String]
    public var originalPoints: [String: LessonPoint]
    public var visiblePoints: [String: LessonPoint]
    public var readOnlyPointNames: Set<String>
    public var receipts: [String: ActionReceipt]
    public var shownHistory: [LessonShownEntry]
    public var partialInks: [String: LessonPartialInkState]
    public var branchStack: [LessonBranchFrame]
    public var speechPreviews: [Int: String]
    public var renderingErrors: [String]
    public var lastCheckpoint: LessonCheckpoint?
    public var selectedReferenceKey: String?
    public var activeTurnExpectedBaseRevision: Int
    public var activeTurnIsBranch: Bool
    public var activeQuestion: String?
    public var lastErrorMessage: String?
    // Sync-Beat IR 持久视觉状态（快进/回退/恢复时 10ms 无损重放，自动跳过瞬态 ephemeral 动作）
    public var persistentSyncVisuals: [LessonActiveSyncVisual]
    public var problemText: String
    public var formulaDockItems: [String]
    // AI 画布操控分组、套索选框反馈、归档旧板与单步变换基准快照（防逐帧复利漂移）
    public var objectGroups: [String: [String]]
    public var activeLassoOverlay: LessonLassoOverlay?
    public var archivedBoardCheckpoints: [LessonCheckpoint]
    public var stepBaseObjects: [String: LessonObject]?
    public var stepBaseVisiblePoints: [String: LessonPoint]?
    public var stepBaseSyncVisuals: [LessonActiveSyncVisual]?

    public init(
        identity: LessonSessionIdentity = LessonSessionIdentity(),
        source: LessonSource = .blank(),
        teachingStyle: LessonTeachingStyle = .detailed
    ) {
        self.identity = identity
        self.phase = .idle
        self.source = source
        self.plan = LessonPlan(lessonID: identity.lessonID, sourceID: source.sourceID, mode: teachingStyle)
        self.sceneRevision = 0
        self.playbackToken = UUID()
        self.currentStepIndex = 0
        self.currentStepProgress = 0
        self.currentOpProgresses = []
        self.activeVoiceClip = nil
        self.objects = [:]
        self.objectOrder = []
        var origPts: [String: LessonPoint] = [:]
        var roNames = Set<String>()
        for a in source.anchors {
            origPts[a.name] = a.boardPoint
            if a.origin == .problem || a.origin == .userConfirmed {
                roNames.insert(LessonSafetyValidator.canonicalPointName(a.name))
            }
        }
        self.originalPoints = origPts
        self.visiblePoints = origPts
        self.readOnlyPointNames = roNames
        self.receipts = [:]
        self.shownHistory = []
        self.partialInks = [:]
        self.branchStack = []
        self.speechPreviews = [:]
        self.renderingErrors = []
        self.lastCheckpoint = nil
        self.selectedReferenceKey = nil
        self.activeTurnExpectedBaseRevision = 0
        self.activeTurnIsBranch = false
        self.lastErrorMessage = nil
        self.persistentSyncVisuals = []
        self.problemText = source.summary.isEmpty ? (source.ocrText ?? "") : source.summary
        self.formulaDockItems = []
        self.objectGroups = [:]
        self.activeLassoOverlay = nil
        self.archivedBoardCheckpoints = []
        self.stepBaseObjects = nil
        self.stepBaseVisiblePoints = nil
        self.stepBaseSyncVisuals = nil
    }

    public var currentStep: LessonStep? {
        guard currentStepIndex >= 0 && currentStepIndex < plan.steps.count else { return nil }
        return plan.steps[currentStepIndex]
    }
}

/// 串行状态机事件（所有异步回调均在源头携带 `identity` 与版本信息）。
public enum LessonEvent: Equatable, Sendable {
    case freezeSource(LessonSource, initialObjects: [LessonObject])
    case beginListening
    case beginTranscribing
    case submitQuestion(question: String, newTurnID: UUID, isBranch: Bool)
    case remoteAccepted(identity: LessonSessionIdentity, baseRevision: Int)
    case speechPreviewReceived(identity: LessonSessionIdentity, stepIndex: Int, say: String)
    case stepReceived(identity: LessonSessionIdentity, stepIndex: Int, step: LessonStep, baseRevision: Int)
    case stepRejected(identity: LessonSessionIdentity, rejection: LessonStepRejection)
    case remoteTurnCompleted(identity: LessonSessionIdentity)
    case stepMediaPrepared(identity: LessonSessionIdentity, stepIndex: Int, clip: LessonVoiceClip)
    case playbackTick(playbackToken: UUID, mediaTime: Double, stepProgress: Double, opProgresses: [Double], heardText: String, writtenText: String)
    case stepPlaybackCompleted(playbackToken: UUID, stepIndex: Int)
    case interrupt(reason: LessonInterruptReason, sourceTurnID: UUID?, mediaTime: Double, stepProgress: Double, opProgresses: [Double], heardText: String, writtenText: String)
    case resumeFromPause
    case returnToParentBranch
    case returnToMainline
    case addUserObject(LessonObject)
    case retainTemporaryObjects(objectIDs: [String])
    case sourceInvalidated(newSourceRevision: Int)
    case selectReference(key: String?)
    case failRecoverable(identity: LessonSessionIdentity, message: String)
    case endLesson
}

/// 串行讲题状态归约器（零 UIKit 依赖，支持确定性重放与单测）。
public enum LessonReducer {
    /// 只推进场景。播放时间轴还需合成高亮、字幕和板书，在最终画面就绪后才排版一次。
    static func applyPlaybackProgress(
        state: inout LessonState,
        step: LessonStep,
        stepProgress: Double,
        opProgresses: [Double]
    ) {
        state.currentStepProgress = min(1.0, max(0.0, stepProgress))
        let merged = mergeMonotonicProgresses(
            existing: state.currentOpProgresses, incoming: opProgresses, step: step, state: state
        )
        state.currentOpProgresses = merged
        applyStepOpsProgress(step: step, stepIndex: state.currentStepIndex, opProgresses: merged, frozen: false, state: &state)
    }

    public static func reduce(
        state: inout LessonState,
        event: LessonEvent,
        now: Date = Date()
    ) -> [LessonEffect] {
        switch event {
        case .freezeSource(let source, let initialObjects):
            state.source = source
            state.plan.sourceID = source.sourceID
            state.phase = source.anchors.contains(where: \.needsUserConfirmation) ? .awaitingAnchor : .ready
            state.originalPoints = [:]
            state.visiblePoints = [:]
            state.readOnlyPointNames = []
            for a in source.anchors {
                state.originalPoints[a.name] = a.boardPoint
                state.visiblePoints[a.name] = a.boardPoint
                if a.origin == .problem || a.origin == .userConfirmed {
                    state.readOnlyPointNames.insert(LessonSafetyValidator.canonicalPointName(a.name))
                }
            }
            for obj in initialObjects {
                state.objects[obj.objectID] = obj
                if !state.objectOrder.contains(obj.objectID) {
                    state.objectOrder.append(obj.objectID)
                }
            }
            state.problemText = source.summary.isEmpty ? (source.ocrText ?? "") : source.summary
            state.sceneRevision += 1
            return [.emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: false))]

        case .beginListening:
            state.phase = .listening
            return []

        case .beginTranscribing:
            state.phase = .transcribing
            return []

        case .submitQuestion(let question, let newTurnID, let isBranch):
            let oldIdentity = state.identity
            if isBranch && !state.plan.steps.isEmpty {
                // 压入当前主线/父分支栈帧，完整保留半笔进度与回执
                let frame = LessonBranchFrame(
                    parentTurnID: state.identity.turnID,
                    question: question,
                    plan: state.plan,
                    stepCursor: state.currentStepIndex,
                    stepProgress: state.currentStepProgress,
                    opProgresses: state.currentOpProgresses,
                    partialInks: Array(state.partialInks.values),
                    shownHistory: state.shownHistory,
                    baseSceneRevision: state.sceneRevision,
                    objectReceipts: state.receipts,
                    savedVisuals: state.persistentSyncVisuals,
                    savedFormulaDock: state.formulaDockItems
                )
                state.branchStack.append(frame)
            } else if !isBranch && (!state.shownHistory.isEmpty || !state.objects.isEmpty) {
                // 开启新一轮非分支问答时归档上一板状态并重置本轮右栏展示，防止新旧轮编号混拼（如 9/9 下挂出 10..21）
                let archived = makeCheckpoint(from: state, heardText: state.shownHistory.last?.say ?? "", writtenText: state.shownHistory.last?.line ?? "", now: now)
                state.archivedBoardCheckpoints.append(archived)
            }
            // stepIndex 每轮从零开始。上一轮的公式、令牌和步骤不能进入新一轮的同号板书。
            state.shownHistory.removeAll()
            state.persistentSyncVisuals.removeAll { $0.zone == .zoneDerivation || $0.zone == .zoneFormulaDock }
            for i in state.persistentSyncVisuals.indices where state.persistentSyncVisuals[i].zone == .zoneVisual {
                state.persistentSyncVisuals[i].stepIndex = -1
            }
            state.formulaDockItems.removeAll()
            state.lastCheckpoint = nil
            state.activeVoiceClip = nil
            // 递增 epoch 令所有旧异步任务失效
            state.identity.turnID = newTurnID
            state.identity.epoch += 1
            state.identity.requestID = UUID()
            state.playbackToken = UUID()
            state.activeTurnIsBranch = isBranch
            state.activeQuestion = question
            state.activeTurnExpectedBaseRevision = state.sceneRevision
            state.speechPreviews.removeAll()
            state.selectedReferenceKey = nil
            state.activeLassoOverlay = nil
            state.stepBaseObjects = nil
            state.stepBaseVisiblePoints = nil
            state.stepBaseSyncVisuals = nil
            state.lastErrorMessage = nil
            state.plan = LessonPlan(
                lessonID: state.identity.lessonID,
                sourceID: state.source.sourceID,
                planRevision: state.plan.planRevision + 1,
                mode: state.plan.mode,
                steps: [],
                mainCursor: 0
            )
            state.currentStepIndex = 0
            state.currentStepProgress = 0
            state.currentOpProgresses = []
            state.phase = isBranch ? .answeringBranch : .requesting
            return [
                .stopAudioAndFreezePen(playbackToken: state.playbackToken),
                .cancelRemoteTurn(identity: oldIdentity),
                .emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: false))
            ]

        case .remoteAccepted(let identity, _):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "remoteAccepted 身份或代次已过期")]
            }
            if state.phase == .requesting || state.phase == .answeringBranch {
                state.phase = .buffering
            }
            return []

        case .speechPreviewReceived(let identity, let stepIndex, let say):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "speechPreview 身份或代次已过期")]
            }
            state.speechPreviews[stepIndex] = say
            return [.preheatSpeech(identity: identity, stepIndex: stepIndex, say: say)]

        case .stepReceived(let identity, _, var step, let baseRevision):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "stepReceived 身份或代次已过期")]
            }
            // 同轮流内后续步骤按该轮预期基准版本核验，避免第一步推进 sceneRevision 后误丢第二步
            guard baseRevision == state.activeTurnExpectedBaseRevision || baseRevision == state.sceneRevision else {
                return [.discardStaleEvent(reason: "stepReceived baseRevision \(baseRevision) 已过期")]
            }

            // 首步之外忽略 view 变更请求
            if !state.plan.steps.isEmpty && step.view != .keep {
                step.view = .keep
            }

            // 首步执行 view == .base（仅撤回本课临时 AI 图元，绝不删原题与用户手写）
            if state.plan.steps.isEmpty && step.view == .base {
                removeAllAITemporaryObjects(in: &state)
            }

            // 在候选中校验权限与依赖：结合前面已排队但尚未播完步骤的点位与对象（绝不提前泄露到公开 visiblePoints/objects）
            var projected = projectedQueuedScene(for: state)
            LessonStepNormalizer.orderPointDefinitions(in: &step, known: projected.visiblePoints)
            LessonStepNormalizer.stripAnchorsShadowedBySymbolicConstructions(
                in: &step, protectedCanons: state.readOnlyPointNames
            )
            let diagram = state.source.photoLayout == .vectorBoard && (!step.say.isEmpty || !step.line.isEmpty)
            if diagram {
                if !step.ops.isEmpty {
                    let scope = LessonFigureScope(state: state, step: step, points: projected.visiblePoints)
                    scope.bindDrawing(&step)
                }
                step = LessonDiagramReconciliation.align(step, with: projected)
            } else if !step.say.isEmpty || !step.line.isEmpty || !step.ops.isEmpty {
                LessonDiagramReconciliation.augmentExtensionSegments(in: &step, with: projected)
            }
            let supplied = step
            if diagram { step = LessonDiagramContinuation.augment(step, in: projected) }
            func validate(_ candidate: LessonStep) -> Result<[ActionReceipt], LessonStepRejection> {
                LessonStepNormalizer.validateStepAgainstScene(
                    candidate, knownPoints: projected.visiblePoints,
                    readOnlyPointNames: state.readOnlyPointNames, existingObjects: projected.objects,
                    baseRevision: state.sceneRevision, expectedRevision: state.sceneRevision)
            }
            var validation = validate(step)
            // 自动补图不应吞掉原本可以正常讲解的回复。
            if case .failure = validation, step != supplied {
                step = supplied
                validation = validate(step)
            }
            switch validation {
            case .failure(let rej):
                state.renderingErrors.append("\(rej.errorCode.rawValue): \(rej.detail)")
                return [.requestSingleRepair(identity: identity, rejection: rej)]
            case .success(let queuedReceipts):
                for r in queuedReceipts {
                    state.receipts[r.opID] = r
                }
            }

            // 预分配稳定顶点名（结合前序排队点位避免跨步重名，但不提前暴露到公开 visiblePoints，待笔尖抵达再显露！）
            let known = step.ops.contains { $0.op.kind == .clearAI } ? state.originalPoints : projected.visiblePoints
            let resolvedKnown = VertexLabelAllocator.assignVertices(
                for: &step,
                knownPoints: known,
                isPhotoBase: state.source.hasExistingPhotoLabels,
                onBaseDiagram: !state.originalPoints.isEmpty
            )
            for idx in step.syncActions.indices {
                let action = step.syncActions[idx]
                guard action.zone == .zoneVisual, action.resolvedPoints.isEmpty, let target = action.target else { continue }
                let resolved = LessonSymbolicTargetResolver.resolve(
                    target: target, op: action.op, zone: action.zone, actionIndex: idx,
                    anchors: step.anchors, knownPoints: resolvedKnown, sourceImagePosition: state.source.sourceImagePosition
                )
                step.syncActions[idx].resolvedPoints = resolved.points
                step.syncActions[idx].resolvedRect = resolved.rect
            }

            // 流式生成可能领先播放多拍。只用私有副本解析口语目标，不把尚未到达的点提前显示给学生。
            if diagram || (!step.say.isEmpty && state.source.sourceImagePosition == nil &&
                            (!known.isEmpty || !projected.objects.isEmpty)) {
                if diagram, !step.ops.isEmpty {
                    // 本拍补的三角形也应能被本拍口播指到。仅推演私有副本，不提前画在学生白板上。
                    applyStepOpsProgress(step: step, stepIndex: state.plan.steps.count,
                        opProgresses: Array(repeating: 1, count: step.ops.count), frozen: true,
                        projecting: true, state: &projected)
                }
                step = LessonDiagramCues.synchronize(step, in: projected)
            }

            let appendedIndex = state.plan.steps.count
            state.plan.steps.append(step)
            if appendedIndex == 0 {
                if let p = step.problemText, !p.isEmpty {
                    state.problemText = p
                }
                if let dock = step.formulaDockText, !dock.isEmpty, !state.formulaDockItems.contains(dock) {
                    state.formulaDockItems.append(dock)
                }
                state.currentStepIndex = 0
                state.currentStepProgress = 0
                state.currentOpProgresses = initialOpProgresses(for: step, state: state)
                return [.prepareStepPlayback(identity: identity, stepIndex: 0, step: step)]
            } else if state.phase == .waiting
                        && state.currentStepProgress >= 1.0 - 1e-6
                        && state.currentStepIndex == appendedIndex - 1
                        && !state.plan.steps[appendedIndex - 1].waitForStudent {
                // 流式后续步晚于前一步播完到达时，立即接续当前步并准备播放
                state.currentStepIndex = appendedIndex
                state.currentStepProgress = 0
                state.currentOpProgresses = initialOpProgresses(for: step, state: state)
                return [.prepareStepPlayback(identity: identity, stepIndex: appendedIndex, step: step)]
            }
            return []

        case .stepRejected(let identity, let rej):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "stepRejected 身份已过期")]
            }
            state.renderingErrors.append("\(rej.errorCode.rawValue): \(rej.detail)")
            return [.requestSingleRepair(identity: identity, rejection: rej)]

        case .remoteTurnCompleted(let identity):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "remoteTurnCompleted 身份已过期")]
            }
            if state.plan.steps.isEmpty {
                state.phase = .waiting
            }
            return []

        case .stepMediaPrepared(let identity, let stepIndex, let clip):
            guard identity.matchesTurn(state.identity),
                  stepIndex == state.currentStepIndex,
                  let step = state.currentStep else {
                return [.discardStaleEvent(reason: "stepMediaPrepared 与当前步骤不匹配")]
            }
            state.activeVoiceClip = clip
            state.playbackToken = UUID()
            // 锁定本步起始场景快照作为平移/旋转/缩放 0..1 动画的唯一基准（仅首启时捕获，暂停后继续不覆写）
            if state.stepBaseObjects == nil {
                state.stepBaseObjects = state.objects
                state.stepBaseVisiblePoints = state.visiblePoints
                state.stepBaseSyncVisuals = state.persistentSyncVisuals
            }
            state.activeLassoOverlay = nil
            // 仅同步起播；未播完则沿用已有 opProgresses（例如回主线继续未完成半笔）
            if state.currentOpProgresses.count != step.ops.count {
                state.currentOpProgresses = Array(repeating: 0, count: step.ops.count)
            }
            state.phase = .playing
            return [.emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true))]

        case .playbackTick(let token, _, let stepProgress, let opProgresses, let heard, _):
            guard token == state.playbackToken,
                  state.phase == .playing,
                  let step = state.currentStep else {
                return [.discardStaleEvent(reason: "playbackTick 令牌已失效")]
            }
            applyPlaybackProgress(state: &state, step: step, stepProgress: stepProgress, opProgresses: opProgresses)
            let snap = buildPresentationSnapshot(from: state, showSubtitles: true, currentSubtitle: heard)
            return [.emitPresentationSnapshot(snap)]

        case .stepPlaybackCompleted(let token, let stepIndex):
            guard token == state.playbackToken,
                  stepIndex == state.currentStepIndex,
                  !(state.phase == .waiting && state.currentStepProgress >= 1),
                  let step = state.currentStep else {
                return [.discardStaleEvent(reason: "stepPlaybackCompleted 令牌已失效")]
            }
            let fullOps = Array(repeating: 1.0, count: step.ops.count)
            state.currentStepProgress = 1.0
            state.currentOpProgresses = fullOps
            applyStepOpsProgress(step: step, stepIndex: stepIndex, opProgresses: fullOps, frozen: true, state: &state)
            state.stepBaseObjects = nil
            state.stepBaseVisiblePoints = nil
            state.stepBaseSyncVisuals = nil
            state.activeLassoOverlay = nil

            // 记录已完整公开的步骤与持久态 Sync-Beat 视觉（跳过瞬态 ephemeral 动作以支持 10ms 无损重放）
            commitPersistentSyncActions(for: step, stepIndex: stepIndex, into: &state)
            let shownEntry = LessonShownEntry(stepID: step.stepID, say: step.say, line: step.line, percent: 100)
            upsertShown(shownEntry, into: &state.shownHistory)
            state.sceneRevision += 1

            let checkpoint = makeCheckpoint(from: state, heardText: step.say, writtenText: step.line, now: now)
            state.lastCheckpoint = checkpoint

            var effects: [LessonEffect] = [
                .saveCheckpoint(checkpoint),
                .emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true, currentSubtitle: step.say))
            ]

            if step.waitForStudent {
                state.phase = .waiting
                return effects
            }

            let nextIndex = stepIndex + 1
            if nextIndex < state.plan.steps.count {
                state.currentStepIndex = nextIndex
                state.currentStepProgress = 0
                let nextStep = state.plan.steps[nextIndex]
                state.currentOpProgresses = initialOpProgresses(for: nextStep, state: state)
                effects.append(.prepareStepPlayback(identity: state.identity, stepIndex: nextIndex, step: nextStep))
            } else {
                state.phase = .waiting
            }
            return effects

        case .interrupt(let reason, let sourceTurnID, _, let stepProgress, let opProgresses, let heardText, let writtenText):
            if let sourceTurnID, sourceTurnID != state.identity.turnID {
                return [.discardStaleEvent(reason: "interrupt 归属轮次不匹配")]
            }
            if state.phase == .interrupted && reason == .voiceBargeIn {
                return []
            }

            let oldIdentity = state.identity
            let oldToken = state.playbackToken
            state.playbackToken = UUID()

            // 冻结当前可见画面，剥离笔尖，记录半笔状态与已公开进度
            if let step = state.currentStep, state.currentStepProgress < 1 || state.phase == .playing {
                let merged = mergeMonotonicProgresses(existing: state.currentOpProgresses, incoming: opProgresses, step: step, state: state)
                state.currentStepProgress = max(state.currentStepProgress, min(1.0, max(0.0, stepProgress)))
                state.currentOpProgresses = merged
                applyStepOpsProgress(step: step, stepIndex: state.currentStepIndex, opProgresses: merged, frozen: true, state: &state)
                let pct = Int((state.currentStepProgress * 100.0).rounded())
                if pct > 0 {
                    upsertShown(LessonShownEntry(stepID: step.stepID, say: heardText, line: writtenText, percent: pct), into: &state.shownHistory)
                }
                state.sceneRevision += 1
            }

            state.activeLassoOverlay = nil
            let checkpoint = makeCheckpoint(from: state, heardText: heardText, writtenText: writtenText, now: now)
            state.lastCheckpoint = checkpoint

            var effects: [LessonEffect] = [
                .stopAudioAndFreezePen(playbackToken: oldToken),
                .saveCheckpoint(checkpoint),
                .emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true, currentSubtitle: heardText))
            ]

            switch reason {
            case .tapPause, .selectFormula, .backgrounded, .audioRouteChanged, .sourceChanged:
                state.phase = .paused
            case .voiceBargeIn, .serverInterrupt, .startTyping, .startDragging:
                state.stepBaseObjects = nil
                state.stepBaseVisiblePoints = nil
                state.stepBaseSyncVisuals = nil
                state.identity.epoch += 1
                state.phase = (reason == .voiceBargeIn) ? .listening : .interrupted
                effects.append(.cancelRemoteTurn(identity: oldIdentity))
            case .userStop:
                state.stepBaseObjects = nil
                state.stepBaseVisiblePoints = nil
                state.stepBaseSyncVisuals = nil
                state.identity.epoch += 1
                state.phase = .ended
                effects.append(.cancelRemoteTurn(identity: oldIdentity))
            }
            return effects

        case .resumeFromPause:
            guard state.phase == .paused || state.phase == .interrupted || state.phase == .waiting else { return [] }
            guard let step = state.currentStep else {
                state.phase = .waiting
                return []
            }
            state.playbackToken = UUID()
            // 若该步所有动作均已在分支中补完，则自动核验进度（不重画已完成对象）
            state.currentOpProgresses = reconcileProgressesWithReceipts(step: step, current: state.currentOpProgresses, state: state)
            state.phase = .buffering
            return [.prepareStepPlayback(identity: state.identity, stepIndex: state.currentStepIndex, step: step)]

        case .returnToParentBranch:
            guard let parent = state.branchStack.popLast() else {
                state.phase = .waiting
                return []
            }
            return restoreBranchFrame(parent, into: &state)

        case .returnToMainline:
            guard !state.branchStack.isEmpty else {
                state.phase = .waiting
                return []
            }
            let root = state.branchStack.removeFirst()
            state.branchStack.removeAll()
            return restoreBranchFrame(root, into: &state)

        case .addUserObject(var userObj):
            userObj.origin = .user
            userObj.status = .retained
            userObj.visibleFraction = 1.0
            state.objects[userObj.objectID] = userObj
            if !state.objectOrder.contains(userObj.objectID) {
                state.objectOrder.append(userObj.objectID)
            }
            state.sceneRevision += 1
            return [.emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: false))]

        case .retainTemporaryObjects(let ids):
            let idSet = Set(ids)
            for id in idSet {
                if var obj = state.objects[id], obj.origin == .aiTemporary, obj.visibleFraction > 0 {
                    obj.origin = .aiRetained
                    obj.status = .retained
                    state.objects[id] = obj
                    state.receipts[id] = ActionReceipt(
                        opID: id,
                        objectID: id,
                        baseRevision: state.sceneRevision,
                        status: .retained,
                        visibleFraction: obj.visibleFraction
                    )
                }
            }
            state.sceneRevision += 1
            return []

        case .sourceInvalidated(let newRev):
            guard newRev != state.source.sourceRevision else { return [] }
            state.source.sourceRevision = newRev
            let oldToken = state.playbackToken
            state.playbackToken = UUID()
            state.identity.epoch += 1
            state.phase = .paused
            return [
                .stopAudioAndFreezePen(playbackToken: oldToken),
                .cancelRemoteTurn(identity: state.identity)
            ]

        case .selectReference(let key):
            if state.selectedReferenceKey == key {
                state.selectedReferenceKey = nil
            } else {
                state.selectedReferenceKey = key
            }
            if state.selectedReferenceKey != nil && state.phase == .playing {
                let oldToken = state.playbackToken
                state.playbackToken = UUID()
                state.phase = .paused
                return [
                    .stopAudioAndFreezePen(playbackToken: oldToken),
                    .emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true))
                ]
            }
            return [.emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true))]

        case .failRecoverable(let identity, let message):
            guard identity.matchesTurn(state.identity) else {
                return [.discardStaleEvent(reason: "failRecoverable 身份已过期")]
            }
            state.lastErrorMessage = message
            state.phase = .recoverableError
            return []

        case .endLesson:
            let oldIdentity = state.identity
            let oldToken = state.playbackToken
            state.playbackToken = UUID()
            state.identity.epoch += 1
            state.stepBaseObjects = nil
            state.stepBaseVisiblePoints = nil
            state.stepBaseSyncVisuals = nil
            state.activeLassoOverlay = nil
            state.phase = .ended
            return [
                .stopAudioAndFreezePen(playbackToken: oldToken),
                .cancelRemoteTurn(identity: oldIdentity)
            ]
        }
    }

    // MARK: - 场景对象应用与分支恢复

    private static func restoreBranchFrame(_ frame: LessonBranchFrame, into state: inout LessonState) -> [LessonEffect] {
        let oldIdentity = state.identity
        state.identity.turnID = frame.parentTurnID
        state.identity.epoch += 1
        state.playbackToken = UUID()
        state.plan = frame.plan
        state.shownHistory = frame.shownHistory
        let completed = frame.stepCursor + (frame.stepProgress >= 1 ? 1 : 0)
        state.persistentSyncVisuals = frame.savedVisuals ?? rebuildPersistentSyncVisuals(
            from: frame.plan.steps, upToExclusive: completed, knownPoints: state.visiblePoints)
        state.formulaDockItems = frame.savedFormulaDock ?? frame.plan.steps.prefix(completed).compactMap(\.formulaDockText)
        state.lastCheckpoint = nil
        state.activeVoiceClip = nil
        state.currentStepIndex = frame.stepCursor
        state.currentStepProgress = frame.stepProgress
        state.selectedReferenceKey = nil
        state.stepBaseObjects = nil
        state.stepBaseVisiblePoints = nil
        state.stepBaseSyncVisuals = nil
        state.activeLassoOverlay = nil
        state.activeTurnIsBranch = !state.branchStack.isEmpty
        state.activeTurnExpectedBaseRevision = state.sceneRevision

        // 核对每个对象的最新权威回执：
        // - 若分支中已把原半笔（如 aux_AD）补完，回主线时自动标记该 op 为 1.0（跳过重画，全图仍只有一条 AD！）
        // - 若分支中未补完，保留冻结时的 0.42 进度向前续画（绝不退回 0 也不画第二条！）
        if let step = state.currentStep {
            let reconciled = reconcileProgressesWithReceipts(step: step, current: frame.opProgresses, state: state)
            state.currentOpProgresses = reconciled
            // 若该步所有可见动作已全部补完且没有待讲文本，可推进到下一步或停在 ready/paused
            let allOpsCompleted = !step.ops.isEmpty && reconciled.allSatisfy { $0 >= 1.0 - 1e-6 }
            if allOpsCompleted && state.currentStepIndex + 1 < state.plan.steps.count {
                state.currentStepIndex += 1
                state.currentStepProgress = 0
                let nextStep = state.plan.steps[state.currentStepIndex]
                state.currentOpProgresses = initialOpProgresses(for: nextStep, state: state)
            }
        } else {
            state.currentOpProgresses = frame.opProgresses
        }

        state.phase = .paused
        return [
            .cancelRemoteTurn(identity: oldIdentity),
            .emitPresentationSnapshot(buildPresentationSnapshot(from: state, showSubtitles: true))
        ]
    }

    private static func initialOpProgresses(for step: LessonStep, state: LessonState) -> [Double] {
        if step.ops.contains(where: { $0.op.kind == .clearAI }) {
            return Array(repeating: 0, count: step.ops.count)
        }
        return step.ops.map { opItem in
            if let oid = opItem.objectID, let existing = state.objects[oid], existing.status == .completed {
                return 1.0
            }
            return 0.0
        }
    }

    /// 推演队列中尚未播完的前序步骤将产生的点位与对象（仅用于校验同轮后续流式步骤，绝不提前写入公开 `state.visiblePoints` / `state.objects`）。
    private static func projectedQueuedScene(for state: LessonState) -> LessonState {
        // 使用同一个求值器在私有副本上快进。重放已完成步骤会把移动后的顶点还原到旧位置，
        // 略过变换则无法验证下一拍引用的 A′、B′ 等新顶点。
        var projected = state
        for index in state.plan.steps.indices where index >= state.currentStepIndex {
            let step = state.plan.steps[index]
            if index == state.currentStepIndex, state.currentStepProgress >= 1,
               state.shownHistory.contains(where: { $0.stepID == step.stepID && $0.percent == 100 }) {
                continue
            }
            applyStepOpsProgress(
                step: step,
                stepIndex: index,
                opProgresses: Array(repeating: 1, count: step.ops.count),
                frozen: true,
                projecting: true,
                state: &projected
            )
            projected.stepBaseObjects = nil
            projected.stepBaseVisiblePoints = nil
            projected.stepBaseSyncVisuals = nil
        }
        projected.objects = projected.objects.filter { $0.value.status != .erased }
        return projected
    }

    private static func reconcileProgressesWithReceipts(
        step: LessonStep,
        current: [Double],
        state: LessonState
    ) -> [Double] {
        var result = current.count == step.ops.count ? current : Array(repeating: 0.0, count: step.ops.count)
        for (idx, opItem) in step.ops.enumerated() {
            let targetID = opItem.objectID ?? (opItem.op.kind == .complete ? extractCompleteID(opItem.op) : nil)
            if let oid = targetID, let obj = state.objects[oid] {
                if obj.status == .completed || obj.status == .retained || obj.visibleFraction >= 1.0 - 1e-6 {
                    result[idx] = 1.0
                } else if obj.visibleFraction > result[idx] {
                    result[idx] = obj.visibleFraction
                }
            }
        }
        return result
    }

    private static func mergeMonotonicProgresses(
        existing: [Double],
        incoming: [Double],
        step: LessonStep,
        state: LessonState
    ) -> [Double] {
        let count = step.ops.count
        var out = Array(repeating: 0.0, count: count)
        for i in 0..<count {
            let prev = i < existing.count ? existing[i] : 0.0
            let next = i < incoming.count ? min(1.0, max(0.0, incoming[i])) : prev
            // 续画保护：对于已有半笔的对象，总进度从 frozen 比例平滑插值到 1.0，绝不退回 0
            if case .complete(let targetID) = step.ops[i].op,
               let partial = state.partialInks[targetID] {
                let startFrac = partial.progress
                out[i] = max(prev, startFrac + (1.0 - startFrac) * next)
            } else {
                out[i] = max(prev, next)
            }
        }
        return out
    }

    private static func applyStepOpsProgress(
        step: LessonStep,
        stepIndex: Int,
        opProgresses: [Double],
        frozen: Bool,
        projecting: Bool = false,
        state: inout LessonState
    ) {
        // 变换是从本步起点按绝对进度求值。每帧只重放本步已触发的操作，上一帧的副本
        // 不得回流到源组、区域套索或全选集合。手写与本步中途保留的图元不受回放影响。
        if let base = state.stepBaseObjects,
           step.ops.contains(where: { [.rotate, .scale, .translate].contains($0.op.kind) }) {
            let protected = state.objects.filter { $0.value.origin.isReadOnlyForAI }
            state.objects = base
            if !protected.isEmpty { state.objects.merge(protected) { _, live in live } }
            if let points = state.stepBaseVisiblePoints { state.visiblePoints = points }
            if let visuals = state.stepBaseSyncVisuals { state.persistentSyncVisuals = visuals }
        }

        let constructedCanons = LessonStepNormalizer.symbolicallyDefinedPointCanons(in: step)
        var visibleCanons = Set(state.visiblePoints.keys.map(LessonSafetyValidator.canonicalPointName))
        for anchor in step.anchors {
            let canon = LessonSafetyValidator.canonicalPointName(anchor.name)
            guard !visibleCanons.contains(canon), !constructedCanons.contains(canon) else { continue }
            // 新图顶点仅在有动作开始落笔（或无动作步）时公开；若该步有动作且全部为 0 则不提前泄漏
            if !step.hasVisibleDrawingAction || opProgresses.contains(where: { $0 > 0 }) {
                state.visiblePoints[anchor.name] = anchor.point
                visibleCanons.insert(canon)
            }
        }

        for (idx, opItem) in step.ops.enumerated() {
            let rawT = idx < opProgresses.count ? min(1.0, max(0.0, opProgresses[idx])) : 0.0
            if rawT <= 0 { continue }

            // 处理 complete：原对象续画，绝不创建重复对象！
            if case .complete(let targetID) = opItem.op {
                guard var existing = state.objects[targetID], !existing.origin.isReadOnlyForAI else { continue }
                if existing.status == .completed || existing.visibleFraction >= 1.0 - 1e-6 {
                    state.receipts[opItem.opID] = ActionReceipt(
                        opID: opItem.opID, objectID: targetID, baseRevision: state.sceneRevision,
                        status: .completed, visibleFraction: 1.0
                    )
                    continue
                }
                let effectiveFraction = max(existing.visibleFraction, rawT)
                existing.visibleFraction = effectiveFraction
                if existing.geometry.points.count >= 2 {
                    let a = existing.geometry.points[0], b = existing.geometry.points[1]
                    existing.geometry.currentEnd = (effectiveFraction >= 1.0 - 1e-6)
                        ? b
                        : LessonPoint(x: a.x + (b.x - a.x) * effectiveFraction, y: a.y + (b.y - a.y) * effectiveFraction)
                }
                if effectiveFraction >= 1.0 - 1e-6 {
                    existing.visibleFraction = 1.0
                    existing.status = .completed
                    state.partialInks.removeValue(forKey: targetID)
                } else {
                    existing.status = frozen ? .pausedPartial : .drawing
                    state.partialInks[targetID] = LessonPartialInkState(
                        objectID: targetID, kind: existing.kind,
                        fromName: existing.parents.first, toName: existing.parents.dropFirst().first,
                        progress: effectiveFraction, visibleEnd: existing.geometry.currentEnd,
                        stepIndex: existing.stepIndex, opIndex: existing.opIndex
                    )
                }
                state.objects[targetID] = existing
                state.receipts[opItem.opID] = ActionReceipt(
                    opID: opItem.opID, objectID: targetID, baseRevision: state.sceneRevision,
                    status: existing.status == .completed ? .completed : (frozen ? .paused : .executing),
                    visibleFraction: existing.visibleFraction
                )
                continue
            }

            // 处理 clear_ai：清空本课 AI 临时图元、附属角弧/标签、孤立 AI 顶点与持久 syncVisuals（自动留存旧板，绝不动用户手写与原题）
            if case .clearAI = opItem.op {
                // 清板是一次性操作。后续帧不能再擦掉同一拍紧跟着画出的新图。
                if (state.receipts[opItem.opID]?.visibleFraction ?? 0) == 0 {
                    let hasTemporary = state.objects.values.contains { !$0.origin.isReadOnlyForAI && $0.status != .erased && $0.visibleFraction > 0 }
                        || !state.persistentSyncVisuals.isEmpty
                    if hasTemporary && !projecting {
                        let cp = makeCheckpoint(from: state, heardText: state.shownHistory.last?.say ?? "", writtenText: state.shownHistory.last?.line ?? "", now: Date())
                        if state.archivedBoardCheckpoints.last?.sceneRevision != cp.sceneRevision {
                            state.archivedBoardCheckpoints.append(cp)
                        }
                    }
                    removeAllAITemporaryObjects(in: &state)
                    state.persistentSyncVisuals.removeAll()
                    state.formulaDockItems.removeAll()
                    state.objectGroups.removeAll()
                    state.activeLassoOverlay = nil
                    var resetCanons = Set(state.visiblePoints.keys.map(LessonSafetyValidator.canonicalPointName))
                    for anchor in step.anchors {
                        let canon = LessonSafetyValidator.canonicalPointName(anchor.name)
                        guard !resetCanons.contains(canon), !constructedCanons.contains(canon) else { continue }
                        state.visiblePoints[anchor.name] = anchor.point
                        resetCanons.insert(canon)
                    }
                    if state.stepBaseObjects != nil {
                        state.stepBaseObjects = state.objects
                        state.stepBaseVisiblePoints = state.visiblePoints
                        state.stepBaseSyncVisuals = state.persistentSyncVisuals
                    }
                }
                state.receipts[opItem.opID] = ActionReceipt(
                    opID: opItem.opID, objectID: nil, baseRevision: state.sceneRevision,
                    status: rawT >= 1.0 - 1e-6 ? .completed : .executing, visibleFraction: rawT
                )
                continue
            }

            // 处理单/多 ID 擦除、按组擦除、按矩形区域擦除（严格仅作用于 AI 临时对象 + 联动清理附属角弧/标签与孤立 AI 顶点）
            switch opItem.op {
            case .erase(let targetID):
                applyErase(targetIDs: [targetID], region: nil, progress: rawT, opID: opItem.opID, in: &state)
                continue
            case .eraseIDs(let ids):
                applyErase(targetIDs: ids, region: nil, progress: rawT, opID: opItem.opID, in: &state)
                continue
            case .eraseGroup(let grp):
                let ids = resolveTargetObjectIDs(groupID: grp, targetIDs: [], rect: nil, in: state.objects, groups: state.objectGroups)
                applyErase(targetIDs: ids, region: nil, progress: rawT, opID: opItem.opID, in: &state)
                if rawT >= 1.0 - 1e-6 { state.objectGroups.removeValue(forKey: grp) }
                continue
            case .eraseRegion(let rect):
                let ids = resolveTargetObjectIDs(groupID: nil, targetIDs: [], rect: rect, in: state.objects, groups: state.objectGroups)
                applyErase(targetIDs: ids, region: rect, progress: rawT, opID: opItem.opID, in: &state)
                continue
            case .lassoGroup(let grp, let targetIDs, let rect):
                let selected = resolveTargetObjectIDs(groupID: nil, targetIDs: targetIDs, rect: rect, in: state.objects, groups: state.objectGroups)
                for id in selected {
                    if var obj = state.objects[id], !obj.origin.isReadOnlyForAI {
                        obj.groupID = grp
                        state.objects[id] = obj
                    }
                }
                state.objectGroups[grp] = selected
                if let box = rect ?? boundingBox(forObjectIDs: selected, in: state.objects) {
                    let opAlpha = rawT < 0.85 ? 1.0 : max(0.0, (1.0 - rawT) / 0.15)
                    state.activeLassoOverlay = opAlpha > 0.02
                        ? LessonLassoOverlay(groupID: grp, rect: box, label: "套索选中", opacity: opAlpha)
                        : nil
                }
                state.receipts[opItem.opID] = ActionReceipt(
                    opID: opItem.opID, objectID: grp, baseRevision: state.sceneRevision,
                    status: rawT >= 1.0 - 1e-6 ? .completed : .executing, visibleFraction: rawT
                )
                continue
            case .translate(let grp, let targetIDs, let dx, let dy):
                applyTransform(
                    mode: .translate(dx: dx, dy: dy),
                    groupID: grp, targetIDs: targetIDs, copy: false,
                    progress: rawT, stepIndex: stepIndex, opIndex: idx, opID: opItem.opID,
                    label: "平移", in: &state
                )
                continue
            case .rotate(let grp, let targetIDs, let centerExpr, let angleDeg, let copy):
                if case .success(let centerPt) = LessonPointEvaluator.evaluate(centerExpr, points: state.visiblePoints) {
                    applyTransform(
                        mode: .rotate(center: centerPt, angleDeg: angleDeg),
                        groupID: grp, targetIDs: targetIDs, copy: copy,
                        progress: rawT, stepIndex: stepIndex, opIndex: idx, opID: opItem.opID,
                        label: copy ? "复制旋转 \(Int(angleDeg.rounded()))°" : "旋转 \(Int(angleDeg.rounded()))°",
                        in: &state
                    )
                }
                continue
            case .scale(let grp, let targetIDs, let centerExpr, let factor, let copy):
                if case .success(let centerPt) = LessonPointEvaluator.evaluate(centerExpr, points: state.visiblePoints) {
                    applyTransform(
                        mode: .scale(center: centerPt, factor: factor),
                        groupID: grp, targetIDs: targetIDs, copy: copy,
                        progress: rawT, stepIndex: stepIndex, opIndex: idx, opID: opItem.opID,
                        label: copy ? String(format: "缩放复制 %.1f×", factor) : String(format: "缩放 %.1f×", factor),
                        in: &state
                    )
                }
                continue
            default:
                break
            }

            // 常规求值并写入场景对象
            let stableID = opItem.objectID ?? state.receipts[opItem.opID]?.objectID ?? "step\(stepIndex)_op\(idx)_\(opItem.opID.prefix(8))"
            if let existing = state.objects[stableID], existing.origin.isReadOnlyForAI {
                continue
            }
            // 若该对象此前已在分支中补完，绝不覆盖回更小进度
            if let existing = state.objects[stableID], existing.status == .completed && rawT < 1.0 {
                continue
            }

            var evalPoints = state.visiblePoints
            var currentCanons = Set(evalPoints.keys.map(LessonSafetyValidator.canonicalPointName))
            for anchor in step.anchors {
                let canon = LessonSafetyValidator.canonicalPointName(anchor.name)
                if !currentCanons.contains(canon) && !constructedCanons.contains(canon) {
                    evalPoints[anchor.name] = anchor.point
                    currentCanons.insert(canon)
                }
            }

            let assignedNames: [String?] = (idx < step.assignedVertices.count ? step.assignedVertices[idx] : nil) ?? []
            guard let evaluated = evaluateObject(
                op: opItem.op,
                objectID: stableID,
                sceneID: state.source.sourceID.isEmpty ? "default" : state.source.sourceID,
                stepIndex: stepIndex,
                opIndex: idx,
                progress: rawT,
                frozen: frozen,
                assignedNames: assignedNames,
                points: &evalPoints
            ) else { continue }

            // 仅把笔尖已经抵达的顶点写入公开 visiblePoints（绝不提前泄露未画顶点！）
            for (name, pt) in evaluated.newlyRevealedPoints {
                state.visiblePoints[name] = pt
            }

            if opItem.op.kind != .let {
                state.objects[stableID] = evaluated.object
                if !state.objectOrder.contains(stableID) {
                    state.objectOrder.append(stableID)
                }
                if evaluated.object.visibleFraction > 0 && evaluated.object.visibleFraction < 1.0 - 1e-6 {
                    state.partialInks[stableID] = LessonPartialInkState(
                        objectID: stableID,
                        kind: evaluated.object.kind,
                        fromName: evaluated.object.parents.first,
                        toName: evaluated.object.parents.dropFirst().first,
                        progress: evaluated.object.visibleFraction,
                        visibleEnd: evaluated.object.geometry.currentEnd,
                        stepIndex: stepIndex,
                        opIndex: idx
                    )
                } else if evaluated.object.visibleFraction >= 1.0 - 1e-6 {
                    state.partialInks.removeValue(forKey: stableID)
                }
            }

            state.receipts[opItem.opID] = ActionReceipt(
                opID: opItem.opID,
                objectID: stableID,
                baseRevision: state.sceneRevision,
                status: rawT >= 1.0 - 1e-6 ? .completed : (frozen ? .paused : .executing),
                visibleFraction: rawT
            )
        }
    }

    private static func evaluateObject(
        op: LessonDrawOp,
        objectID: String,
        sceneID: String,
        stepIndex: Int,
        opIndex: Int,
        progress t: Double,
        frozen: Bool,
        assignedNames: [String?],
        points: inout [String: LessonPoint]
    ) -> (object: LessonObject, newlyRevealedPoints: [(String, LessonPoint)])? {
        let status: LessonObjectStatus = (t >= 1.0 - 1e-6) ? .completed : (frozen ? .pausedPartial : .drawing)
        var revealed: [(String, LessonPoint)] = []

        switch op {
        case .define(let name, let expr):
            guard case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: points) else { return nil }
            points[name] = pt
            revealed.append((name, pt))
            let obj = LessonObject(
                objectID: objectID, localName: name, sceneID: sceneID, origin: .aiTemporary,
                kind: .let, parents: expr.referencedNames,
                geometry: LessonObjectGeometry(points: [pt]),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .point(let name, let expr, let color, _, _):
            guard case .success(let pt) = LessonPointEvaluator.evaluate(expr, points: points) else { return nil }
            points[name] = pt
            revealed.append((name, pt))
            let obj = LessonObject(
                objectID: objectID, localName: name, sceneID: sceneID, origin: .aiTemporary,
                kind: .point, parents: expr.referencedNames,
                geometry: LessonObjectGeometry(points: [pt], vertexNames: [name]),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .line(let aExpr, let bExpr, let color, let dashed),
             .arrow(let aExpr, let bExpr, let color, let dashed):
            guard case .success(let a) = LessonPointEvaluator.evaluate(aExpr, points: points),
                  case .success(let b) = LessonPointEvaluator.evaluate(bExpr, points: points) else { return nil }
            let cur = (t >= 1.0 - 1e-6) ? b : LessonPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            let kind: LessonOpKind = (op.kind == .arrow) ? .arrow : .line
            if assignedNames.count >= 1, let n0 = assignedNames[0] { revealed.append((n0, a)) }
            if t >= 1.0 - 1e-6, assignedNames.count >= 2, let n1 = assignedNames[1] { revealed.append((n1, b)) }
            let parents = [aExpr.referencedNames.first, bExpr.referencedNames.first].compactMap { $0 }
            let obj = LessonObject(
                objectID: objectID, localName: nil, sceneID: sceneID, origin: .aiTemporary,
                kind: kind, parents: parents,
                geometry: LessonObjectGeometry(points: [a, b], currentEnd: cur, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .poly(let exprs, let color, let dashed):
            let pts = exprs.compactMap { e -> LessonPoint? in
                if case .success(let p) = LessonPointEvaluator.evaluate(e, points: points) { return p }
                return nil
            }
            guard pts.count == exprs.count else { return nil }
            let reached = VertexLabelAllocator.reachedVertices(pts, closed: true, progress: t)
            for i in 0..<min(reached.count, assignedNames.count) {
                if let n = assignedNames[i] { revealed.append((n, pts[i])) }
            }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .poly,
                parents: exprs.flatMap(\.referencedNames),
                geometry: LessonObjectGeometry(points: pts, currentEnd: reached.last, isClosed: true, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .chain(let exprs, let color, let dashed):
            let pts = exprs.compactMap { e -> LessonPoint? in
                if case .success(let p) = LessonPointEvaluator.evaluate(e, points: points) { return p }
                return nil
            }
            guard pts.count == exprs.count else { return nil }
            let isClosed = pts.count >= 4 && pts[0].distance(to: pts[pts.count - 1]) < 0.1
            let reached = VertexLabelAllocator.reachedVertices(pts, closed: false, progress: t)
            for i in 0..<min(reached.count, assignedNames.count) {
                if let n = assignedNames[i] { revealed.append((n, pts[i])) }
            }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .chain,
                parents: exprs.flatMap(\.referencedNames),
                geometry: LessonObjectGeometry(points: pts, currentEnd: reached.last, isClosed: isClosed, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .circle(let centerExpr, let rad, let color, let dashed):
            guard case .success(let c) = LessonPointEvaluator.evaluate(centerExpr, points: points) else { return nil }
            let r: Double
            switch rad {
            case .value(let val): r = val
            case .through(let pExpr):
                guard case .success(let p) = LessonPointEvaluator.evaluate(pExpr, points: points) else { return nil }
                r = c.distance(to: p)
            }
            guard r > 1e-6 else { return nil }
            if let n0 = assignedNames.first ?? nil { revealed.append((n0, c)) }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .circle,
                parents: centerExpr.referencedNames,
                geometry: LessonObjectGeometry(points: [c], radius: r, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .arc(let centerExpr, let r, let startDeg, let endDeg, let color, let dashed):
            guard case .success(let c) = LessonPointEvaluator.evaluate(centerExpr, points: points) else { return nil }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .arc,
                parents: centerExpr.referencedNames,
                geometry: LessonObjectGeometry(points: [c], radius: r, startDeg: startDeg, endDeg: endDeg),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .rightAngle(let pExpr, let oExpr, let qExpr, let color, let sizeOpt):
            guard case .success(let p) = LessonPointEvaluator.evaluate(pExpr, points: points),
                  case .success(let o) = LessonPointEvaluator.evaluate(oExpr, points: points),
                  case .success(let q) = LessonPointEvaluator.evaluate(qExpr, points: points) else { return nil }
            let d1 = o.distance(to: p), d2 = o.distance(to: q)
            guard d1 > 1e-6, d2 > 1e-6 else { return nil }
            let u = LessonPoint(x: (p.x - o.x) / d1, y: (p.y - o.y) / d1)
            let v = LessonPoint(x: (q.x - o.x) / d2, y: (q.y - o.y) / d2)
            let s = sizeOpt ?? min(16.0, min(d1, d2) * 0.4)
            let c1 = LessonPoint(x: o.x + u.x * s, y: o.y + u.y * s)
            let c2 = LessonPoint(x: c1.x + v.x * s, y: c1.y + v.y * s)
            let c3 = LessonPoint(x: o.x + v.x * s, y: o.y + v.y * s)
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .right,
                parents: pExpr.referencedNames + oExpr.referencedNames + qExpr.referencedNames,
                geometry: LessonObjectGeometry(points: [c1, c2, c3]),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .ring(let centerExpr, let rx, let ry, let color, let dashed):
            guard case .success(let c) = LessonPointEvaluator.evaluate(centerExpr, points: points) else { return nil }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .ring,
                parents: centerExpr.referencedNames,
                geometry: LessonObjectGeometry(points: [c], rx: rx, ry: ry),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .rect(let originExpr, let w, let h, let color, let dashed):
            guard case .success(let o) = LessonPointEvaluator.evaluate(originExpr, points: points) else { return nil }
            let corners = [o, LessonPoint(x: o.x + w, y: o.y), LessonPoint(x: o.x + w, y: o.y + h), LessonPoint(x: o.x, y: o.y + h)]
            let reached = VertexLabelAllocator.reachedVertices(corners, closed: true, progress: t)
            for i in 0..<min(reached.count, assignedNames.count) {
                if let n = assignedNames[i] { revealed.append((n, corners[i])) }
            }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .rect,
                parents: originExpr.referencedNames,
                geometry: LessonObjectGeometry(points: corners, width: w, height: h, isClosed: true, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .text(let atExpr, let text, let color, let size):
            guard case .success(let pt) = LessonPointEvaluator.evaluate(atExpr, points: points) else { return nil }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .text,
                parents: atExpr.referencedNames,
                geometry: LessonObjectGeometry(points: [pt], text: text, fontSize: size ?? 20),
                style: LessonObjectStyle(colorHex: (color ?? .defaultInk).hex),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .path(_, let canonicalData, let closedPoly, let color, let dashed):
            let pts = closedPoly ?? []
            if !pts.isEmpty {
                let reached = VertexLabelAllocator.reachedVertices(pts, closed: true, progress: t)
                for i in 0..<min(reached.count, assignedNames.count) {
                    if let n = assignedNames[i] { revealed.append((n, pts[i])) }
                }
            }
            let obj = LessonObject(
                objectID: objectID, sceneID: sceneID, origin: .aiTemporary, kind: .path,
                geometry: LessonObjectGeometry(points: pts, pathData: canonicalData, isClosed: closedPoly != nil, vertexNames: assignedNames),
                style: LessonObjectStyle(colorHex: (color ?? .defaultBlue).hex, dashed: dashed),
                visibleFraction: t, status: status, stepIndex: stepIndex, opIndex: opIndex
            )
            return (obj, revealed)

        case .complete, .erase, .eraseIDs, .clearAI, .eraseGroup, .eraseRegion, .lassoGroup, .translate, .rotate, .scale:
            return nil
        }
    }

    private enum CanvasTransformMode {
        case translate(dx: Double, dy: Double)
        case rotate(center: LessonPoint, angleDeg: Double)
        case scale(center: LessonPoint, factor: Double)
    }

    private static func objectBoundingRect(_ obj: LessonObject) -> LessonRect? {
        var pts = obj.geometry.points
        if let end = obj.geometry.currentEnd { pts.append(end) }
        guard let first = pts.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        if let r = obj.geometry.radius {
            minX = min(minX, first.x - r); maxX = max(maxX, first.x + r)
            minY = min(minY, first.y - r); maxY = max(maxY, first.y + r)
        }
        if let rx = obj.geometry.rx, let ry = obj.geometry.ry {
            minX = min(minX, first.x - rx); maxX = max(maxX, first.x + rx)
            minY = min(minY, first.y - ry); maxY = max(maxY, first.y + ry)
        }
        return LessonRect(x: minX - 4, y: minY - 4, width: max(8, maxX - minX + 8), height: max(8, maxY - minY + 8))
    }

    private static func objectIntersectsRect(_ obj: LessonObject, rect: LessonRect) -> Bool {
        guard obj.status != .erased && obj.visibleFraction > 0,
              let box = objectBoundingRect(obj) else { return false }
        return !(box.maxX < rect.minX || box.minX > rect.maxX || box.maxY < rect.minY || box.minY > rect.maxY)
    }

    private static func boundingBox(forObjectIDs ids: [String], in objects: [String: LessonObject]) -> LessonRect? {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for id in ids {
            guard let obj = objects[id], let box = objectBoundingRect(obj) else { continue }
            minX = min(minX, box.minX); minY = min(minY, box.minY)
            maxX = max(maxX, box.maxX); maxY = max(maxY, box.maxY)
        }
        guard minX.isFinite && maxX.isFinite else { return nil }
        return LessonRect(x: max(4, minX - 8), y: max(4, minY - 8), width: min(542, maxX - minX + 16), height: min(540, maxY - minY + 16))
    }

    private static func resolveTargetObjectIDs(
        groupID: String?,
        targetIDs: [String],
        rect: LessonRect?,
        in objects: [String: LessonObject],
        groups: [String: [String]]
    ) -> [String] {
        var chosen = Set<String>()
        if let grp = groupID {
            if let list = groups[grp] {
                for id in list {
                    if let obj = objects[id], !obj.origin.isReadOnlyForAI, obj.status != .erased {
                        chosen.insert(id)
                    }
                }
            }
            for obj in objects.values where !obj.origin.isReadOnlyForAI && obj.status != .erased && obj.groupID == grp {
                chosen.insert(obj.objectID)
            }
            // 若模型直接把单个 objectID 当 group 参数传入，友好兼容
            if chosen.isEmpty, let direct = objects[grp], !direct.origin.isReadOnlyForAI, direct.status != .erased {
                chosen.insert(grp)
            }
        }
        for id in targetIDs {
            if let obj = objects[id], !obj.origin.isReadOnlyForAI, obj.status != .erased {
                chosen.insert(id)
            }
        }
        if let rect {
            for obj in objects.values where !obj.origin.isReadOnlyForAI && objectIntersectsRect(obj, rect: rect) {
                chosen.insert(obj.objectID)
            }
        }
        if chosen.isEmpty && groupID == nil && targetIDs.isEmpty && rect == nil {
            for obj in objects.values where !obj.origin.isReadOnlyForAI && obj.status != .erased && obj.visibleFraction > 0 {
                chosen.insert(obj.objectID)
            }
        }
        return chosen.sorted()
    }

    private static func applyErase(
        targetIDs: [String],
        region: LessonRect?,
        progress rawT: Double,
        opID: String,
        in state: inout LessonState
    ) {
        var expanded = Set(targetIDs.filter { id in
            guard let obj = state.objects[id] else { return false }
            return !obj.origin.isReadOnlyForAI
        })

        // 收集被擦除图元涉及的点名与局部区域，联动清理悬浮的 AI 角弧 / 直角标 / 附着短标签
        var affectedVertexCanons = Set<String>()
        var affectedPoints: [LessonPoint] = []
        for id in expanded {
            if let obj = state.objects[id] {
                for p in obj.parents { affectedVertexCanons.insert(LessonSafetyValidator.canonicalPointName(p)) }
                for vn in obj.geometry.vertexNames.compactMap({ $0 }) { affectedVertexCanons.insert(LessonSafetyValidator.canonicalPointName(vn)) }
                affectedPoints.append(contentsOf: obj.geometry.points)
            }
        }

        // 查找仅依附于已擦除图元/区域的 AI 附属弧线、直角标与边长标签
        for candidate in state.objects.values where !candidate.origin.isReadOnlyForAI && candidate.status != .erased && !expanded.contains(candidate.objectID) {
            if candidate.kind == .arc || candidate.kind == .right || candidate.kind == .text || candidate.kind == .ring {
                let parentsMatch = !candidate.parents.isEmpty && candidate.parents.allSatisfy {
                    affectedVertexCanons.contains(LessonSafetyValidator.canonicalPointName($0))
                }
                let pointNearErased = candidate.geometry.points.first.map { pt in
                    affectedPoints.contains { $0.distance(to: pt) < 28.0 }
                } ?? false
                if parentsMatch || (region != nil && objectIntersectsRect(candidate, rect: region!)) || (candidate.kind == .arc && pointNearErased) {
                    expanded.insert(candidate.objectID)
                }
            }
        }

        for id in expanded {
            guard var existing = state.objects[id], !existing.origin.isReadOnlyForAI else { continue }
            if rawT >= 1.0 - 1e-6 {
                existing.status = .erased
                existing.visibleFraction = 0
                state.objects[id] = existing
                state.partialInks.removeValue(forKey: id)
            } else {
                existing.style.opacity = max(0, 1.0 - rawT)
                state.objects[id] = existing
            }
        }

        if rawT >= 1.0 - 1e-6 {
            // 同步清理落入被擦除区域或同 ID 的持久 Sync-Beat 视觉元素
            state.persistentSyncVisuals.removeAll { visual in
                if expanded.contains(visual.id) { return true }
                if let region {
                    if let r = visual.rect, !(r.maxX < region.minX || r.minX > region.maxX || r.maxY < region.minY || r.minY > region.maxY) {
                        return true
                    }
                    if visual.points.contains(where: { $0.x >= region.minX && $0.x <= region.maxX && $0.y >= region.minY && $0.y <= region.maxY }) {
                        return true
                    }
                }
                return false
            }
            pruneOrphanAIVertices(in: &state)
        }

        state.receipts[opID] = ActionReceipt(
            opID: opID, objectID: targetIDs.first, baseRevision: state.sceneRevision,
            status: rawT >= 1.0 - 1e-6 ? .completed : .executing, visibleFraction: rawT
        )
    }

    /// 回收不再被任何可见图元引用的孤立 AI 顶点（绝对保留原题与用户只读点）。
    private static func pruneOrphanAIVertices(in state: inout LessonState) {
        let activeObjects = state.objects.values.filter {
            $0.status != .erased && $0.status != .rejected && $0.status != .cancelled && $0.visibleFraction > 0
        }
        var referencedCanons = Set<String>()
        var activePoints: [LessonPoint] = []
        for obj in activeObjects {
            if let ln = obj.localName { referencedCanons.insert(LessonSafetyValidator.canonicalPointName(ln)) }
            for p in obj.parents { referencedCanons.insert(LessonSafetyValidator.canonicalPointName(p)) }
            for vn in obj.geometry.vertexNames.compactMap({ $0 }) { referencedCanons.insert(LessonSafetyValidator.canonicalPointName(vn)) }
            activePoints.append(contentsOf: obj.geometry.points)
        }

        state.visiblePoints = state.visiblePoints.filter { (name, pt) in
            let canon = LessonSafetyValidator.canonicalPointName(name)
            if state.readOnlyPointNames.contains(canon) || state.originalPoints[name] != nil {
                return true
            }
            if referencedCanons.contains(canon) { return true }
            return activePoints.contains { $0.distance(to: pt) <= 2.0 }
        }
    }

    private static func applyTransform(
        mode: CanvasTransformMode,
        groupID: String?,
        targetIDs: [String],
        copy: Bool,
        progress rawT: Double,
        stepIndex: Int,
        opIndex: Int,
        opID: String,
        label: String,
        in state: inout LessonState
    ) {
        // 本帧前序操作已执行，直接取这次操作的输入，支持同一拍先作图/平移再复制旋转。
        let baseObjects = state.objects
        let basePoints = state.visiblePoints
        let baseSyncVisuals = state.persistentSyncVisuals
        let t = min(1.0, max(0.0, rawT))

        let suffix: String
        switch mode {
        case .translate: suffix = "tr"
        case .rotate: suffix = "rot"
        case .scale: suffix = "scl"
        }
        // opID 在同一步回放时稳定，下一轮从第 0 步重新编号也不会覆盖上一轮的副本。
        let cloneSuffix = "_\(suffix)_\(opID.prefix(8))"
        let baseOrder = state.objectOrder
        func cloneID(for source: String) -> String {
            // 即使原 ID 已达上限，副本也必须能在后续轮次被工具直接引用。
            if source.count + cloneSuffix.count > LessonProtocolLimits.maxIdentifierLength {
                return "copy_\(baseOrder.firstIndex(of: source) ?? 0)" + cloneSuffix
            }
            return source + cloneSuffix
        }
        let resolvedIDs = resolveTargetObjectIDs(
            groupID: groupID, targetIDs: targetIDs, rect: nil, in: baseObjects, groups: state.objectGroups
        ).filter { !copy || (!$0.hasSuffix(cloneSuffix) && baseObjects[cloneID(for: $0)]?.origin.isReadOnlyForAI != true) }
        guard !resolvedIDs.isEmpty else {
            state.receipts[opID] = ActionReceipt(opID: opID, objectID: groupID, baseRevision: state.sceneRevision, status: .completed, visibleFraction: rawT)
            return
        }

        // 边界保护：计算全量平移时确保图形主体留在 board550 安全区内（12...538, 12...536）
        let clampedDX: Double
        let clampedDY: Double
        if case .translate(let dx, let dy) = mode, let box = boundingBox(forObjectIDs: resolvedIDs, in: baseObjects) {
            let minDX = 12.0 - box.minX
            let maxDX = 538.0 - box.maxX
            let minDY = 12.0 - box.minY
            let maxDY = 536.0 - box.maxY
            clampedDX = minDX <= maxDX ? min(max(dx, minDX), maxDX) : dx
            clampedDY = minDY <= maxDY ? min(max(dy, minDY), maxDY) : dy
        } else {
            clampedDX = 0
            clampedDY = 0
        }

        func mapPoint(_ p: LessonPoint) -> LessonPoint {
            switch mode {
            case .translate:
                return LessonPoint(x: p.x + clampedDX * t, y: p.y + clampedDY * t)
            case .rotate(let center, let angleDeg):
                let rad = (angleDeg * t) * Double.pi / 180.0
                let c = cos(rad), s = sin(rad)
                let vx = p.x - center.x, vy = p.y - center.y
                return LessonPoint(x: center.x + vx * c - vy * s, y: center.y + vx * s + vy * c)
            case .scale(let center, let factor):
                let curFactor = 1.0 + (factor - 1.0) * t
                return LessonPoint(x: center.x + (p.x - center.x) * curFactor, y: center.y + (p.y - center.y) * curFactor)
            }
        }

        // 同一个顶点可能被组内多条边共用。先统一分配副本点名，再用同一映射更新图元、
        // 父点和可见点表。旋转或缩放的中心保持原名，已有的 A′ 不会被下一次复制覆盖。
        var movedNames = Set<String>()
        var aliases: [String: String] = [:]
        var occupied = Set(basePoints.keys.map(LessonSafetyValidator.canonicalPointName))
        for id in resolvedIDs {
            guard let src = baseObjects[id] else { continue }
            let names = src.parents + src.geometry.vertexNames.compactMap { $0 } + [src.localName].compactMap { $0 }
            movedNames.formUnion(names.map(LessonSafetyValidator.canonicalPointName))
            if copy, let existing = baseObjects[cloneID(for: id)] {
                for (from, to) in zip(src.geometry.vertexNames, existing.geometry.vertexNames) {
                    if let from, let to, from != to { aliases[LessonSafetyValidator.canonicalPointName(from)] = to }
                }
            }
        }
        for (name, pt) in basePoints.sorted(by: { $0.key < $1.key }) {
            let canon = LessonSafetyValidator.canonicalPointName(name)
            guard movedNames.contains(canon) else { continue }
            let mapped = mapPoint(pt)
            if copy {
                guard pt.distance(to: mapped) > 1e-6 else { continue }
                if aliases[canon] == nil {
                    var alias = canon + "'"
                    if occupied.contains(alias) { alias += "'" }
                    var index = 0
                    while occupied.contains(alias) || !LessonSafetyValidator.isValidIdentifier(alias) {
                        alias = VertexLabelAllocator.freeName(at: index)
                        index += 1
                    }
                    aliases[canon] = alias
                    occupied.insert(alias)
                }
                if let alias = aliases[canon] { state.visiblePoints[alias] = mapped }
            } else if !state.readOnlyPointNames.contains(canon) && state.originalPoints[name] == nil {
                state.visiblePoints[name] = mapped
            }
        }

        func renamed(_ name: String) -> String {
            aliases[LessonSafetyValidator.canonicalPointName(name)] ?? name
        }

        func transformObject(_ src: LessonObject) -> LessonObject {
            var out = src
            if copy {
                out.objectID = cloneID(for: src.objectID)
                out.groupID = nil
                out.localName = src.localName.map(renamed)
                out.parents = src.parents.map(renamed)
                out.geometry.vertexNames = src.geometry.vertexNames.map { $0.map(renamed) }
                out.origin = .aiTemporary
                out.status = t >= 1.0 - 1e-6 ? .completed : .drawing
                out.visibleFraction = 1.0
                out.stepIndex = stepIndex
                out.opIndex = opIndex
            }
            out.geometry.points = src.geometry.points.map(mapPoint)
            if let ce = src.geometry.currentEnd {
                out.geometry.currentEnd = mapPoint(ce)
            }
            switch mode {
            case .translate:
                break
            case .rotate(_, let angleDeg):
                if let sDeg = src.geometry.startDeg, let eDeg = src.geometry.endDeg {
                    out.geometry.startDeg = sDeg + angleDeg * t
                    out.geometry.endDeg = eDeg + angleDeg * t
                }
            case .scale(_, let factor):
                let curFactor = 1.0 + (factor - 1.0) * t
                if let r = src.geometry.radius { out.geometry.radius = r * curFactor }
                if let rx = src.geometry.rx { out.geometry.rx = rx * curFactor }
                if let ry = src.geometry.ry { out.geometry.ry = ry * curFactor }
                if let w = src.geometry.width { out.geometry.width = w * curFactor }
                if let h = src.geometry.height { out.geometry.height = h * curFactor }
            }
            return out
        }

        var displayedIDs: [String] = []

        for id in resolvedIDs {
            guard let src = baseObjects[id], !src.origin.isReadOnlyForAI else { continue }
            let transformed = transformObject(src)
            state.objects[transformed.objectID] = transformed
            if !state.objectOrder.contains(transformed.objectID) {
                state.objectOrder.append(transformed.objectID)
            }
            displayedIDs.append(transformed.objectID)
        }

        // 若为原地变换（!copy），同步平移/旋转/缩放关联区域内的持久 Sync-Beat 视觉
        if !copy, let srcBox = boundingBox(forObjectIDs: resolvedIDs, in: baseObjects) {
            state.persistentSyncVisuals = baseSyncVisuals.map { v in
                let hits = v.points.contains { $0.x >= srcBox.minX && $0.x <= srcBox.maxX && $0.y >= srcBox.minY && $0.y <= srcBox.maxY }
                guard hits else { return v }
                var copyV = v
                copyV.points = v.points.map(mapPoint)
                if let r = v.rect {
                    let p0 = mapPoint(LessonPoint(x: r.minX, y: r.minY))
                    let p1 = mapPoint(LessonPoint(x: r.maxX, y: r.maxY))
                    copyV.rect = LessonRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: max(8, abs(p1.x - p0.x)), height: max(8, abs(p1.y - p0.y)))
                }
                return copyV
            }
        }

        if t < 1.0 - 1e-6, let box = boundingBox(forObjectIDs: displayedIDs, in: state.objects) {
            state.activeLassoOverlay = LessonLassoOverlay(groupID: groupID, rect: box, label: label, opacity: 0.92)
        } else {
            state.activeLassoOverlay = nil
        }

        state.receipts[opID] = ActionReceipt(
            opID: opID, objectID: groupID ?? resolvedIDs.first, baseRevision: state.sceneRevision,
            status: t >= 1.0 - 1e-6 ? .completed : .executing, visibleFraction: rawT
        )
    }

    private static func removeAllAITemporaryObjects(in state: inout LessonState) {
        let toRemove = state.objects.values.filter { $0.origin == .aiTemporary }.map(\.objectID)
        for id in toRemove {
            state.objects.removeValue(forKey: id)
            state.partialInks.removeValue(forKey: id)
        }
        state.objectOrder.removeAll { id in toRemove.contains(id) }
        state.visiblePoints = state.originalPoints
        state.sceneRevision += 1
    }

    private static func extractCompleteID(_ op: LessonDrawOp) -> String? {
        if case .complete(let id) = op { return id }
        return nil
    }

    private static func upsertShown(_ entry: LessonShownEntry, into list: inout [LessonShownEntry]) {
        if let idx = list.firstIndex(where: { $0.stepID == entry.stepID }) {
            list[idx] = entry
        } else {
            list.append(entry)
        }
    }

    private static func makeCheckpoint(
        from state: LessonState,
        heardText: String,
        writtenText: String,
        now: Date
    ) -> LessonCheckpoint {
        let activeIdx = state.currentOpProgresses.firstIndex(where: { $0 > 0 && $0 < 1 }) ?? max(0, state.currentOpProgresses.count - 1)
        let activeProg = activeIdx < state.currentOpProgresses.count ? state.currentOpProgresses[activeIdx] : state.currentStepProgress
        return LessonCheckpoint(
            savedAt: now,
            lessonID: state.identity.lessonID,
            source: state.source,
            planRevision: state.plan.planRevision,
            sceneRevision: state.sceneRevision,
            mainCursor: state.currentStepIndex,
            branchStack: state.branchStack,
            cueID: state.activeVoiceClip?.cueID,
            heardRange: LessonUTF16Range(start: 0, end: heardText.utf16.count),
            writtenRange: LessonUTF16Range(start: 0, end: writtenText.utf16.count),
            currentOpIndex: activeIdx,
            currentOpProgress: activeProg,
            opProgresses: state.currentOpProgresses,
            objects: state.objectOrder.compactMap { state.objects[$0] },
            visiblePoints: state.visiblePoints,
            shownHistory: state.shownHistory,
            partialInks: Array(state.partialInks.values),
            receipts: state.receipts,
            diagramBaseVisuals: state.persistentSyncVisuals.filter { $0.zone == .zoneVisual && $0.stepIndex < 0 }
        )
    }

    /// 从当前状态构建场景几何索引（仅含已公开可见的图元与点）。
    public static func buildSceneIndex(from state: LessonState, requireConstructedEdges: Bool = true) -> LessonSceneIndex {
        var edges: [LessonSceneIndex.EdgeRecord] = []
        var circles: [LessonSceneIndex.CircleRecord] = []
        var publicObjects: [String: LessonObject] = [:]

        for oid in state.objectOrder {
            guard let obj = state.objects[oid],
                  obj.visibleFraction > 0,
                  obj.status != .erased, obj.status != .rejected, obj.status != .cancelled else { continue }
            publicObjects[oid] = obj
            let pts = obj.geometry.points
            switch obj.kind {
            case .line where pts.count >= 2, .arrow where pts.count >= 2:
                edges.append(LessonSceneIndex.EdgeRecord(objectID: oid, a: pts[0], b: pts[1], progress: obj.visibleFraction))
            case .poly where pts.count >= 3 && obj.visibleFraction >= 1.0 - 1e-6:
                for i in 0..<pts.count {
                    edges.append(LessonSceneIndex.EdgeRecord(objectID: oid, a: pts[i], b: pts[(i + 1) % pts.count], progress: 1.0))
                }
            case .chain where pts.count >= 2 && obj.visibleFraction >= 1.0 - 1e-6:
                for i in 0..<(pts.count - 1) {
                    edges.append(LessonSceneIndex.EdgeRecord(objectID: oid, a: pts[i], b: pts[i + 1], progress: 1.0))
                }
            case .path where pts.count >= 3 && obj.geometry.isClosed && obj.visibleFraction >= 1.0 - 1e-6:
                for i in 0..<pts.count {
                    edges.append(LessonSceneIndex.EdgeRecord(objectID: oid, a: pts[i], b: pts[(i + 1) % pts.count], progress: 1.0))
                }
            case .circle where !pts.isEmpty && (obj.geometry.radius ?? 0) > 0:
                circles.append(LessonSceneIndex.CircleRecord(objectID: oid, center: pts[0], radius: obj.geometry.radius!, progress: obj.visibleFraction))
            default:
                break
            }
        }

        return LessonSceneIndex(
            points: state.visiblePoints,
            objects: publicObjects,
            edges: edges,
            circles: circles,
            requireConstructedEdges: requireConstructedEdges
        )
    }

    /// 生成纯净投屏与公开画面快照（严格排除未公开步骤、未揭晓答案、未来顶点与私密数据）。
    public static func buildPresentationSnapshot(
        from state: LessonState,
        showSubtitles: Bool,
        currentSubtitle: String? = nil,
        activeHighlights: [LessonActiveHighlight] = [],
        vertexColorOverrides: [String: String] = [:],
        vertexLayoutCache: LessonVertexLayoutCache? = nil
    ) -> LessonPresentationSnapshot {
        let visibleObjs = state.objectOrder.compactMap { oid -> LessonObject? in
            guard let obj = state.objects[oid],
                  obj.visibleFraction > 0,
                  obj.status != .erased, obj.status != .rejected, obj.status != .cancelled else { return nil }
            return obj
        }

        // 笔尖仅在正在绘制（非冻结、非暂停、0 < progress < 1）时可见
        let tips: [LessonPenTip] = visibleObjs.compactMap { obj in
            guard obj.status == .drawing,
                  obj.visibleFraction > 0 && obj.visibleFraction < 1.0 - 1e-6,
                  let tipPt = obj.geometry.currentEnd else { return nil }
            return LessonPenTip(objectID: obj.objectID, position: tipPt, colorHex: obj.style.colorHex)
        }

        // 顶点排版使用已公开点和边（若存在题图自带标签则不重复贴标）
        var layoutEdges: [(LessonPoint, LessonPoint)] = []
        var obstacles: [LessonRect] = []
        for obj in visibleObjs {
            let pts = obj.geometry.points
            if obj.kind == .line || obj.kind == .arrow, pts.count >= 2 {
                layoutEdges.append((pts[0], (obj.visibleFraction < 1 ? obj.geometry.currentEnd : nil) ?? pts[1]))
            } else if (obj.kind == .poly || obj.kind == .path) && pts.count >= 3 {
                for i in 0..<pts.count {
                    layoutEdges.append((pts[i], pts[(i + 1) % pts.count]))
                }
            } else if obj.kind == .chain && pts.count >= 2 {
                for i in 0..<(pts.count - 1) {
                    layoutEdges.append((pts[i], pts[i + 1]))
                }
            } else if obj.kind == .text, let p = pts.first, let t = obj.geometry.text {
                let fs = obj.geometry.fontSize ?? 20
                obstacles.append(LessonRect(x: p.x - 3, y: p.y - fs - 3, width: Double(t.count) * fs + 6, height: fs + 9))
            }
        }

        let vertexInputs: [VertexLabelInput] = state.visiblePoints
            .filter { VertexLabelAllocator.isVertexName($0.key) }
            .sorted(by: { $0.key < $1.key })
            .compactMap { (name, pt) in
                if state.source.hasExistingPhotoLabels && state.originalPoints[name] != nil {
                    return nil
                }
                let canon = LessonSafetyValidator.canonicalPointName(name)
                let override = vertexColorOverrides[canon]
                let color = (override?.isEmpty == false) ? override! : LessonColor.vertexInk.hex
                return VertexLabelInput(name: name, point: pt, colorHex: color)
            }

        let placedLabels = vertexLayoutCache?.resolve(
            lessonID: state.identity.lessonID,
            vertices: vertexInputs,
            edges: layoutEdges,
            obstacles: obstacles
        ) ?? VertexLabelLayout.layout(
            vertices: vertexInputs,
            edges: layoutEdges,
            obstacles: obstacles
        )

        // 右栏仅包含当前活跃轮次（state.plan.steps）内已公开的步骤，确保编号 1...N 与底栏 k / N 100% 一致
        let shownByID = Dictionary(state.shownHistory.map { ($0.stepID, $0) }, uniquingKeysWith: { _, latest in latest })
        let revealedLines: [LessonRevealedBoardLine]
        if !state.plan.steps.isEmpty {
            revealedLines = state.plan.steps.enumerated().compactMap { (idx, step) -> LessonRevealedBoardLine? in
                guard let entry = shownByID[step.stepID] else { return nil }
                return LessonRevealedBoardLine(
                    stepID: entry.stepID,
                    stepIndex: idx,
                    fullTextLength: max(entry.line.count, step.line.count),
                    visibleText: entry.line,
                    revealFraction: Double(entry.percent) / 100.0
                )
            }
        } else {
            revealedLines = state.shownHistory.enumerated().map { (idx, entry) in
                LessonRevealedBoardLine(
                    stepID: entry.stepID,
                    stepIndex: idx,
                    fullTextLength: entry.line.count,
                    visibleText: entry.line,
                    revealFraction: Double(entry.percent) / 100.0
                )
            }
        }

        let subtitle: String?
        if showSubtitles {
            subtitle = currentSubtitle ?? state.shownHistory.last?.say
        } else {
            subtitle = nil
        }

        // 原题上的连线和圈注保留在原位。独立作图从第一笔起使用完整的演示板。
        // 兼容未输出 view 的模型，只对没有引用原题锚点的新主体图形启用分区。
        let useReference = state.source.sourceImagePosition != nil && (
            state.plan.steps.first?.view == .new ||
            (state.source.photoLayout != .extractedFigure && visibleObjs.contains { object in
                object.origin == .aiTemporary && [.poly, .chain, .circle, .path].contains(object.kind) &&
                    !object.parents.contains { state.originalPoints[$0] != nil }
            })
        )
        return LessonPresentationSnapshot(
            lessonID: state.identity.lessonID,
            sceneRevision: state.sceneRevision,
            title: state.plan.steps.first?.title,
            boardSize: .board550,
            sourceImageAsReference: useReference,
            photoLayout: state.source.photoLayout,
            visibleObjects: visibleObjs,
            visibleVertexLabels: placedLabels,
            penTips: tips,
            activeHighlights: activeHighlights,
            revealedLines: revealedLines,
            publicSubtitle: subtitle,
            activeSyncVisuals: state.persistentSyncVisuals,
            problemText: state.problemText,
            formulaDockItems: state.formulaDockItems,
            currentStage: state.currentStep?.stage,
            currentSyncMode: state.currentStep?.syncMode,
            laserCursorPoint: nil,
            activeLassoOverlay: state.activeLassoOverlay
        )
    }

    /// 按 `beat_id` 顺序无损重放指定步骤之前的全部持久态 Sync-Beat 视觉（自动跳过 `ephemeral: true` 瞬态动作，<10ms）。
    public static func rebuildPersistentSyncVisuals(
        from steps: [LessonStep],
        upToExclusive count: Int,
        knownPoints: [String: LessonPoint] = [:],
        baseVisuals: [LessonActiveSyncVisual] = []
    ) -> [LessonActiveSyncVisual] {
        let upper = min(max(0, count), steps.count)
        var visuals = baseVisuals
        var ptsMap = knownPoints
        for idx in 0..<upper {
            let step = steps[idx]
            if step.ops.contains(where: { $0.op.kind == .clearAI }) {
                visuals.removeAll()
                ptsMap = knownPoints
            }
            for a in step.anchors { ptsMap[a.name] = a.point }
            let beatNum = step.beatID ?? (idx + 1)
            for (aIdx, action) in step.syncActions.enumerated() where !action.ephemeral && !action.op.isCanvasManipulationTool {
                var pts = action.resolvedPoints
                var rect = action.resolvedRect
                if pts.isEmpty, let t = action.target {
                    let r = LessonSymbolicTargetResolver.resolve(target: t, op: action.op, zone: action.zone, actionIndex: aIdx, anchors: step.anchors, knownPoints: ptsMap)
                    pts = r.points
                    rect = rect ?? r.rect
                }
                let v = LessonActiveSyncVisual(
                    id: action.id,
                    beatID: beatNum,
                    stepIndex: idx,
                    op: action.op,
                    zone: action.zone,
                    colorRole: action.colorRole,
                    lineStyle: action.lineStyle,
                    ephemeral: false,
                    progress: 1.0,
                    opacity: 1.0,
                    points: pts,
                    rect: rect,
                    targetText: action.target,
                    contentText: action.contentText,
                    tokens: action.contentTokens,
                    revealedTokenCount: action.contentTokens.count
                )
                LessonActiveSyncVisual.merge(v, into: &visuals)
            }
        }
        return visuals
    }

    private static func commitPersistentSyncActions(
        for step: LessonStep,
        stepIndex: Int,
        into state: inout LessonState
    ) {
        if let p = step.problemText, !p.isEmpty,
           state.source.photoLayout == nil || state.problemText.isEmpty {
            state.problemText = p
        }
        if let dock = step.formulaDockText, !dock.isEmpty, !state.formulaDockItems.contains(dock) {
            state.formulaDockItems.append(dock)
        }
        let beatNum = step.beatID ?? (stepIndex + 1)
        for (aIdx, action) in step.syncActions.enumerated() where !action.ephemeral && !action.op.isCanvasManipulationTool {
            var pts = action.resolvedPoints
            var rect = action.resolvedRect
            if pts.isEmpty, let t = action.target {
                let r = LessonSymbolicTargetResolver.resolve(target: t, op: action.op, zone: action.zone, actionIndex: aIdx, anchors: step.anchors, knownPoints: state.visiblePoints)
                pts = r.points
                rect = rect ?? r.rect
            }
            let v = LessonActiveSyncVisual(
                id: action.id,
                beatID: beatNum,
                stepIndex: stepIndex,
                op: action.op,
                zone: action.zone,
                colorRole: action.colorRole,
                lineStyle: action.lineStyle,
                ephemeral: false,
                progress: 1.0,
                opacity: 1.0,
                points: pts,
                rect: rect,
                targetText: action.target,
                contentText: action.contentText,
                tokens: action.contentTokens,
                revealedTokenCount: action.contentTokens.count
            )
            LessonActiveSyncVisual.merge(v, into: &state.persistentSyncVisuals)
            if action.zone == .zoneFormulaDock, let ct = action.contentText, !ct.isEmpty, !state.formulaDockItems.contains(ct) {
                state.formulaDockItems.append(ct)
            }
        }
    }
}
