import Foundation

/// 在讲解步骤入队时把口播指代绑定到题图。只产生同步视觉，不修改题图和几何构造。
public enum LessonDiagramCues {
    /// 题干里的条件属于题面。先定出各图中对应的真实对象，同一条边不重复贴字。
    public static func givenVisuals(in state: LessonState) -> [LessonActiveSyncVisual] {
        guard state.source.photoLayout == .vectorBoard, !state.problemText.isEmpty else { return [] }
        let facts = LessonDiagramMeasurements.facts(in: state.problemText)
        guard !facts.isEmpty else { return [] }
        var scene = Diagram(step: LessonStep(say: ""), state: state)
        var result: [LessonActiveSyncVisual] = []
        let numbers = scene.scope.groups.isEmpty ? [1] : scene.scope.groups.keys.sorted()
        for number in numbers {
            scene.figure = number
            for fact in facts {
                guard let target = scene.target(fact.target), let p = target.annotationPosition,
                      !scene.printed(fact.value, at: p) else { continue }
                let visual = LessonActiveSyncVisual(
                    id: "given_\(number)_\(target.label)", beatID: 0, stepIndex: -1, op: .badgeTag,
                    zone: .zoneVisual, colorRole: .focus, points: target.placement(at: p),
                    targetText: target.label, contentText: fact.value)
                LessonActiveSyncVisual.merge(visual, into: &result)
            }
        }
        return result
    }

    public static func synchronize(_ step: LessonStep, in state: LessonState) -> LessonStep {
        let scene = Diagram(step: step, state: state)
        var output = step
        output.figureAliases = scene.scope.active > 1 ? scene.scope.groups[scene.scope.active] : nil
        var mentions = scene.mentions(in: step.say)
        let speech = step.say as NSString
        let vector = state.source.photoLayout == .vectorBoard
        let spoken = vector ? LessonDiagramMeasurements.facts(in: step.say) : []
        let written = vector ? LessonDiagramMeasurements.facts(in: step.line) : []
        let lineMentions = step.line.isEmpty ? [] : scene.mentions(in: step.line)
        // 有的讲稿说“焦点三角形”或“这个角”，几何名只出现在板书里。
        // 这时可从本拍板书补指，不能让整条椭圆盖住真正要讲的角和三角形。
        if vector, !step.line.isEmpty {
            for item in lineMentions where item.target.path.count >= 3 {
                let keys: [String]
                if item.target.label.hasPrefix("∠") { keys = ["角", "夹角", "西塔"] }
                else if item.target.label.hasPrefix("△") { keys = ["焦点三角形", "三角形", "面积"] }
                else { continue }
                guard !mentions.contains(where: { $0.target.matches(item.target) }),
                      let range = keys.lazy.map({ speech.range(of: $0) }).first(where: { $0.location != NSNotFound })
                else { continue }
                mentions.append(Mention(target: item.target, range: range))
            }
        }
        var focusOffsets = [String: Int]()
        for focus in step.focus {
            guard let target = scene.focusTarget(focus) else { continue }
            if let cue = focus.cue, !cue.isEmpty {
                let start = focusOffsets[cue] ?? 0
                let range = speech.range(of: cue, range: NSRange(location: start, length: speech.length - start))
                guard range.location != NSNotFound else { continue }
                focusOffsets[cue] = NSMaxRange(range)
                mentions.append(Mention(target: target, range: range))
            } else if !mentions.contains(where: { $0.target.matches(target) }) {
                let cue = step.cue.map { speech.range(of: $0) }
                let range = cue.flatMap { $0.location == NSNotFound ? nil : $0 } ?? NSRange(location: 0, length: 0)
                mentions.append(Mention(target: target, range: range))
            }
        }
        // 只写了板书而口播使用代词时，绑定实际的指代词或板书提示词，不把板书下标当作语音位置。
        if mentions.isEmpty, !step.line.isEmpty {
            let labels = lineMentions
            let cues = [step.lineCue, step.cue].compactMap { $0 } + ["这条边", "这条线", "这个角", "这个点", "这个图", "这里"]
            if let range = cues.map({ speech.range(of: $0) }).first(where: { $0.location != NSNotFound && $0.length > 0 }),
               let first = labels.first, labels.allSatisfy({ $0.target.matches(first.target) }) {
                mentions.append(Mention(target: first.target, range: range))
            }
        }

        mentions.sort { $0.range.location < $1.range.location }
        var hits = [Mention]()
        for item in mentions {
            if let last = hits.last, last.target.matches(item.target), item.range.location <= NSMaxRange(last.range) {
                continue
            }
            hits.append(item)
        }
        var offsets = Dictionary(step.speechAnchors.map { ($0.anchorID, $0.utf16Offset) },
                                 uniquingKeysWith: { first, _ in first })
        func mark(_ position: Int) -> String {
            if let existing = output.speechAnchors.first(where: {
                $0.utf16Offset == position && offsets[$0.anchorID] == position
            }) { return existing.anchorID }
            var number = output.speechAnchors.count
            while offsets["diagram_\(number)"] != nil { number += 1 }
            let id = "diagram_\(number)"
            output.speechAnchors.append(LessonSpeechAnchorMark(anchorID: id, utf16Offset: position))
            offsets[id] = position
            return id
        }

        var used = Set<Int>()
        var tags = [(Target, String)]()
        var actions = [LessonSyncBeatAction]()
        for (index, original) in step.syncActions.enumerated() {
            guard original.zone == .zoneVisual, cueOps.contains(original.op), !isLayout(original.target) else {
                var resolved = original
                // 已经在画的边不再同时叠一条荧光笔。
                if original.zone == .zoneVisual, original.op == .drawSegment || original.op == .drawAuxLine,
                   let text = original.target, !isLayout(text), let drawn = scene.target(text) {
                    if vector, drawn.path.count == 2 {
                        resolved.target = drawn.label
                        resolved.resolvedPoints = drawn.path
                        resolved.resolvedRect = nil
                    }
                    if let match = hits.indices.first(where: { !used.contains($0) && hits[$0].target.matches(drawn) }) {
                        used.insert(match)
                    }
                }
                actions.append(resolved)
                continue
            }
            var action = original
            let raw = original.target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let offset = action.anchor.flatMap { offsets[$0] }.flatMap { (0...speech.length).contains($0) ? $0 : nil }
            guard let target = scene.target(raw) else {
                // 解码器对未知语义会生成占位坐标，不能把它们当作题图上的真实点。直接提供的坐标仍有效。
                let placeholder = LessonSymbolicTargetResolver.resolve(
                    target: nil, op: action.op, zone: action.zone, actionIndex: index)
                if !action.resolvedPoints.isEmpty && action.resolvedPoints != placeholder.points {
                    actions.append(action)
                }
                continue
            }
            let matching = hits.indices.filter { hits[$0].target.matches(target) }
            let chosen = matching.filter { action.op == .badgeTag || !used.contains($0) }.min {
                abs(hits[$0].range.location - (offset ?? 0)) < abs(hits[$1].range.location - (offset ?? 0))
            }
            action.resolvedRect = nil
            if !scene.scope.groups.isEmpty { action.target = target.label }
            if action.op == .badgeTag {
                // 优先使用能与真实口播或已公开板书对齐的数值，替换模型给的占位坐标与早到的标注。
                if vector, (spoken + written).contains(where: { scene.target($0.target)?.matches(target) == true }) {
                    if original.afterLineUTF16 != nil {
                        action.resolvedPoints = target.annotationPosition.map { target.placement(at: $0) } ?? []
                        if let text = action.contentText, !action.resolvedPoints.isEmpty {
                            actions.append(action)
                            tags.append((target, text))
                        }
                    }
                    continue
                }
                guard let point = target.annotationPosition ?? (target.path.count == 1 ? target.path.first : nil),
                      var text = action.contentText?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { continue }
                // 只接受该对象自己的短标签。不能把等式、两条边的和或整行推导盖到一条边上。
                if let split = text.firstIndex(where: { "=＝".contains($0) }) {
                    let lhs = String(text[..<split]).trimmingCharacters(in: .whitespaces)
                    guard scene.target(lhs)?.matches(target) == true else { continue }
                    text = String(text[text.index(after: split)...]).trimmingCharacters(in: .whitespaces)
                }
                guard !text.isEmpty, text.count <= 10, !text.contains(where: { "=＝＋+×÷".contains($0) }),
                      !tags.contains(where: { $0.0.matches(target) && $0.1 == text }) else { continue }
                action.resolvedPoints = vector ? target.placement(at: point) : [point]
                action.contentText = text
                action.contentTokens = []
                if let value = matching.lazy.compactMap({ hits[$0].measurement(in: speech) }).first {
                    action.contentText = value.text
                    if (offset ?? -1) < value.offset { action.anchor = mark(value.offset) }
                } else if text.first?.isNumber == true {
                    let spokenValue = speech.range(of: text)
                    guard spokenValue.location != NSNotFound else { continue }
                    let end = NSMaxRange(spokenValue) - 1
                    if (offset ?? -1) < end { action.anchor = mark(end) }
                } else if offset == nil, let chosen {
                    action.anchor = mark(hits[chosen].range.location)
                }
                tags.append((target, action.contentText ?? text))
            } else {
                if let chosen {
                    if offset == nil { action.anchor = mark(hits[chosen].range.location) }
                    used.insert(chosen)
                } else if !matching.isEmpty && offset == nil {
                    continue
                }
                action.resolvedPoints = target.path
                action.ephemeral = true
                if target.path.count > 1 {
                    if action.op != .laserSweep || target.path.count > 2 { action.op = .highlighterStroke }
                } else if action.op == .highlighterStroke || action.op == .laserSweep {
                    action.op = .pointerTap
                }
                if action.colorRole == .default {
                    action.colorRole = target.path.count == 1 ? .focus : .highlighter
                }
                if actions.contains(where: {
                    $0.anchor == action.anchor && $0.op == action.op && $0.resolvedPoints == action.resolvedPoints
                }) { continue }
            }
            actions.append(action)
        }
        for (index, hit) in hits.enumerated() {
            guard actions.count < LessonProtocolLimits.maxExternalOpsPerStep else { break }
            let target = hit.target
            if !used.contains(index) {
                let point = target.path.count == 1
                actions.append(LessonSyncBeatAction(
                    anchor: mark(hit.range.location), op: point ? .pointerTap : .highlighterStroke,
                    target: target.label, colorRole: point ? .focus : .highlighter,
                    ephemeral: true, durationMs: point ? 360 : 520, resolvedPoints: target.path))
            }
            guard actions.count < LessonProtocolLimits.maxExternalOpsPerStep,
                  !vector || !spoken.contains(where: { scene.target($0.target)?.matches(target) == true }),
                  let position = target.tagPoint, let value = hit.measurement(in: speech),
                  !tags.contains(where: { $0.0.matches(target) }),
                  !state.persistentSyncVisuals.contains(where: {
                      $0.op == .badgeTag && $0.contentText == value.text && $0.points.first == position
                  }) else { continue }
            actions.append(LessonSyncBeatAction(
                anchor: mark(value.offset), op: .badgeTag, target: target.label, contentText: value.text,
                colorRole: .focus, ephemeral: false, durationMs: 280,
                resolvedPoints: vector ? target.placement(at: position) : [position]))
            tags.append((target, value.text))
        }
        if vector {
            func addNote(_ target: Target, value: String, speechOffset: Int? = nil, afterLine: Int? = nil) {
                guard actions.count < LessonProtocolLimits.maxExternalOpsPerStep,
                      let p = target.annotationPosition, !scene.printed(value, at: p),
                      !tags.contains(where: { $0.0.matches(target) && $0.1 == value }),
                      !state.persistentSyncVisuals.contains(where: {
                          $0.op == .badgeTag && $0.points.first == p && $0.contentText == value
                      }) else { return }
                var action = LessonSyncBeatAction(
                    anchor: speechOffset.map(mark), op: .badgeTag, target: target.label, contentText: value,
                    colorRole: .focus, ephemeral: false, durationMs: 220, resolvedPoints: target.placement(at: p))
                action.afterLineUTF16 = afterLine
                actions.append(action)
                tags.append((target, value))
            }
            for fact in spoken {
                guard let target = scene.target(fact.target) else { continue }
                addNote(target, value: fact.value, speechOffset: fact.utf16Offset)
            }
            for fact in written {
                guard let target = scene.target(fact.target) else { continue }
                if let spoken = spoken.last(where: { scene.target($0.target)?.matches(target) == true }),
                   spoken.value == fact.value { continue }
                // 只说“代入就得到答案”时，在右栏写到对象名时先指它，写完数值才留字。
                if actions.count + 1 < LessonProtocolLimits.maxExternalOpsPerStep,
                   !hits.contains(where: { $0.target.matches(target) }),
                   !actions.contains(where: { $0.op == .highlighterStroke && $0.resolvedPoints == target.path }),
                   let label = lineMentions.last(where: {
                       NSMaxRange($0.range) <= fact.utf16Offset && $0.target.matches(target)
                   }) {
                    var cue = LessonSyncBeatAction(op: .highlighterStroke, target: target.label,
                        colorRole: .highlighter, ephemeral: true, durationMs: 460, resolvedPoints: target.path)
                    cue.afterLineUTF16 = NSMaxRange(label.range)
                    actions.append(cue)
                }
                addNote(target, value: fact.value, afterLine: fact.utf16Offset + 1)
            }
            // 只写 S=πab 时也要能从图上直接读出 a、b 各指哪一段。
            if let measure = (written + spoken).first(where: { $0.target == "椭圆" && $0.value.hasPrefix("S=") }) {
                let line = written.contains(measure)
                for axis in ["a", "b"] {
                    guard let target = scene.axisTarget(axis), let p = target.tagPoint,
                          !tags.contains(where: { $0.0.matches(target) }),
                          !state.persistentSyncVisuals.contains(where: { $0.op == .badgeTag && $0.points.first == p })
                    else { continue }
                    addNote(target, value: axis, speechOffset: line ? nil : measure.utf16Offset,
                            afterLine: line ? measure.utf16Offset + 1 : nil)
                }
            }
            // 用 m、n 推导焦点三角形面积时，将两个代号分别落在对应的焦半径旁。
            let compact = step.line.filter { !$0.isWhitespace }
            if compact.contains("mn"), compact.contains("cos") || compact.contains("sin"),
               state.plan.steps.contains(where: { $0.say.contains("焦点三角形") || $0.line.contains("焦点三角形") }),
               let point = scene.index.points["P"], let ellipse = scene.ellipse,
               let center = ellipse.geometry.points.first, let rx = ellipse.geometry.rx, let ry = ellipse.geometry.ry,
               abs(pow((point.x - center.x) / rx, 2) + pow((point.y - center.y) / ry, 2) - 1) < 0.03 {
                for (side, symbol) in [("PF1", "m"), ("PF2", "n")] {
                    guard let target = scene.target(side), let p = target.tagPoint,
                          !tags.contains(where: { $0.0.matches(target) }),
                          !state.persistentSyncVisuals.contains(where: { $0.op == .badgeTag && $0.points.first == p })
                    else { continue }
                    let range = (step.line as NSString).range(of: symbol)
                    if range.location != NSNotFound { addNote(target, value: symbol, afterLine: NSMaxRange(range)) }
                }
            }
        }
        if !actions.isEmpty, actions.allSatisfy({ $0.anchor.flatMap { offsets[$0] } != nil }) {
            // 语音调度以后一动作的时间裁剪笔画，补齐动作后也必须维持时间顺序。
            actions.sort { (offsets[$0.anchor ?? ""] ?? 0) < (offsets[$1.anchor ?? ""] ?? 0) }
        }
        output.syncActions = actions
        return output
    }

    private static let cueOps: Set<LessonSyncPrimitiveOp> = [
        .pointerTap, .highlighterStroke, .tempCircle, .tempUnderline, .tempBox, .laserSweep, .badgeTag
    ]

    private static func isLayout(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return LessonSymbolicTargetResolver.isSourceImageTarget(raw) || raw.contains("[") || raw.contains("%")
            || raw.lowercased().hasPrefix("row")
    }

    private struct Target {
        let label: String
        let path: [LessonPoint]
        var tagPoint: LessonPoint?
        var vertex: LessonPoint?

        // 首点始终为兼容旧记录的建议字位。渲染器还可用真实边和顶点放置短引线。
        func placement(at point: LessonPoint) -> [LessonPoint] {
            if let vertex { return [point, vertex] }
            return path.count == 2 ? [point] + path : [point]
        }

        var annotationPosition: LessonPoint? {
            if let tagPoint { return tagPoint }
            guard path.count >= 4, path.first == path.last else { return nil }
            let vertices = path.dropLast()
            let center = vertices.reduce(LessonPoint(x: 0, y: 0), +) * (1 / Double(vertices.count))
            // 椭圆中心通常已有坐标原点，将面积写在上半部的留白区。
            if path.count > 16, let y = vertices.map(\.y).min() {
                return LessonPoint(x: center.x, y: center.y + (y - center.y) * 0.52)
            }
            return center
        }

        func matches(_ other: Target) -> Bool {
            path == other.path || path.elementsEqual(other.path.reversed())
        }
    }

    private struct Mention {
        let target: Target
        let range: NSRange

        // 只接受完整口述的单边或角度数。AF₁+AF₂=10 中的 10 绝不能被贴到 AF₂ 上。
        func measurement(in speech: NSString) -> (text: String, offset: Int)? {
            guard target.tagPoint != nil, range.length > 0 else { return nil }
            let before = speech.substring(to: range.location).trimmingCharacters(in: .whitespaces)
            if let last = before.last, "+＋-−×÷*/=＝:：²^".contains(last) { return nil }
            if ["加", "加上", "减", "减去", "乘", "乘以", "除以", "等于", "倍", "求"].contains(where: before.hasSuffix) { return nil }
            let start = NSMaxRange(range)
            let tail = speech.substring(from: start)
            let ns = tail as NSString
            guard let m = valuePattern.firstMatch(in: tail, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let number = ns.substring(with: m.range(at: 1))
            let unit = ns.substring(with: m.range(at: 2))
            let angle = target.label.hasPrefix("∠")
            guard angle == (unit == "度" || unit == "°") else { return nil }
            var text = number
            if Double(number) == nil {
                let formatter = NumberFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.numberStyle = .spellOut
                guard let value = formatter.number(from: number) else { return nil }
                text = value.stringValue
            }
            let axis = ["a", "b", "c"].contains(target.label) ? target.label + "=" : ""
            let tag = axis + text + (angle ? "°" : unit)
            guard tag.count <= 10 else { return nil }
            return (tag, start + NSMaxRange(m.range(at: 1)) - 1)
        }
    }

    private static let valuePattern = try! NSRegularExpression(
        pattern: #"^\s*(?:的)?(?:长度|长|度数|大小)?\s*(?:等于|为|是|=|＝|长)\s*([0-9]{1,5}(?:\.[0-9]{1,3})?|[一二三四五六七八九十百千万零两点]{1,8})\s*(度|°|厘米|毫米|分米|千米|米|cm|mm|dm|km|m|)(?=\s*(?:$|[,，。；;！!、]|所以|因此))"#)
}

private extension LessonDiagramCues {
    private struct Diagram {
        let index: LessonSceneIndex
        let original: Set<String>
        let ellipse: LessonObject?
        let scope: LessonFigureScope
        var figure: Int?

        init(step: LessonStep, state: LessonState) {
            var frame = state
            let cleared = step.ops.contains { $0.op.kind == .clearAI }
            frame.objectOrder = state.objects.compactMap { id, object in
                guard object.visibleFraction >= 1 - 1e-6, object.status == .completed || object.status == .retained,
                      !cleared || object.origin.isReadOnlyForAI else { return nil }
                return id
            }.sorted()
            var scene = LessonReducer.buildSceneIndex(from: frame)
            var points = [String: LessonPoint]()
            for (name, point) in state.originalPoints where point.isFinite {
                points[canonical(name)] = point
            }
            original = Set(points.keys)
            if !cleared {
                for (name, point) in state.visiblePoints where point.isFinite { points[canonical(name)] = point }
            }
            for item in step.anchors where item.point.isFinite && points[canonical(item.name)] == nil {
                points[canonical(item.name)] = item.point
            }
            for object in scene.objects.values {
                let geometry = object.geometry
                for (name, point) in zip(geometry.vertexNames, geometry.points) {
                    if let name, point.isFinite, points[canonical(name)] == nil { points[canonical(name)] = point }
                }
                if object.kind == .rect, geometry.points.count == 4 {
                    for i in 0..<4 {
                        scene.edges.append(.init(objectID: object.objectID, a: geometry.points[i], b: geometry.points[(i + 1) % 4]))
                    }
                }
            }
            scene.points = points
            index = scene
            scope = LessonFigureScope(state: state, step: step, points: points)
            let rings = scene.objects.values.filter { $0.kind == .ring }
            let isEllipse = state.problemText.contains("椭圆") || step.problemText?.contains("椭圆") == true
                || step.say.contains("椭圆") || step.line.contains("椭圆") || state.activeQuestion?.contains("椭圆") == true
                || step.line.contains("πab") || step.line.contains(#"\pi ab"#)
                || (points["F1"] != nil && points["F2"] != nil)
            ellipse = isEllipse && rings.count == 1 ? rings.first : nil
        }

        func printed(_ value: String, at point: LessonPoint) -> Bool {
            index.objects.values.contains { item in
                item.kind == .text && item.geometry.text?.filter({ !$0.isWhitespace }) == value &&
                    (item.geometry.points.first?.distance(to: point) ?? .infinity) < 38
            }
        }

        func mentions(in text: String) -> [Mention] {
            guard !text.isEmpty, !index.points.isEmpty || !index.objects.isEmpty else { return [] }
            let spoken = normalizedSpeech(text)
            let ns = spoken as NSString
            var found = [Mention]()
            for token in LessonReferenceResolver.scanReferences(in: spoken) {
                let range = NSRange(location: token.utf16Range.start, length: token.utf16Range.end - token.utf16Range.start)
                // 小写字母多为方程变量，只有口播明确指明点/边时才解析。
                if token.kind == .point && token.prefix.isEmpty, let name = token.pointNames.first {
                    if name.first?.isLowercase == true { continue }
                    let prior = ns.substring(to: range.location).trimmingCharacters(in: .whitespaces)
                    let next = ns.substring(from: NSMaxRange(range)).trimmingCharacters(in: .whitespaces)
                    if let c = prior.last, c.isASCII && c.isLetter { continue }
                    if let c = next.first, (c.isASCII && c.isLetter) || "=＝²^".contains(c) { continue }
                }
                if token.prefix == "圆", ns.substring(to: range.location).hasSuffix("椭") { continue }
                if let target = resolved(token) {
                    found.append(Mention(target: target, range: range))
                }
            }
            // 不带字母的指代只在图中唯一可定位时成立。
            for match in semanticWords.matches(in: spoken, range: NSRange(location: 0, length: ns.length)) {
                let range = match.range
                if found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) { continue }
                let word = ns.substring(with: range)
                if let target = semanticTarget(word) { found.append(Mention(target: target, range: range)) }
            }
            if ellipse != nil {
                for match in axisWords.matches(in: spoken, range: NSRange(location: 0, length: ns.length)) {
                    let word = ns.substring(with: match.range).replacingOccurrences(of: " ", with: "")
                    if let target = axisTarget(word) { found.append(Mention(target: target, range: match.range)) }
                }
            }
            return found.sorted { $0.range.location < $1.range.location }
        }

        func target(_ raw: String) -> Target? {
            guard !raw.isEmpty else { return nil }
            if raw.first?.isUppercase == true, VertexLabelAllocator.isVertexName(canonical(raw)) {
                let name = scope.resolve(canonical(raw), in: figure)
                if let point = index.points[name] { return Target(label: name, path: [point]) }
            }
            if let object = namedObject(raw) { return contour(of: object) }
            if let target = semanticTarget(raw) { return target }
            let cleaned = normalizedSpeech(raw.replacingOccurrences(of: #"(?i)^(?:segment|point|angle|polygon|object)\s*[:：]\s*"#,
                                                                  with: "", options: .regularExpression))
                .replacingOccurrences(of: #"(?<=[A-Z0-9₀-₉′'])\s*(?:->|→|-|到|至)\s*(?=[A-Z])"#,
                                      with: "", options: .regularExpression)
            let tokens = LessonReferenceResolver.scanReferences(in: cleaned)
            guard tokens.count == 1, var token = tokens.first else { return nil }
            if raw.lowercased().hasPrefix("angle:") { token.kind = .angle }
            return resolved(token)
        }

        func focusTarget(_ focus: LessonFocusSpec) -> Target? {
            if let id = focus.objectID, let object = namedObject(id) { return contour(of: object) }
            if let expressions = focus.points, !expressions.isEmpty {
                let names = expressions.compactMap { expr -> String? in
                    if case .named(let name) = expr { return canonical(name) }
                    return nil
                }
                if names.count == expressions.count {
                    let kind = focus.kind ?? (names.count == 1 ? .point : names.count == 2 ? .segment : .polygon)
                    return resolved(ScannedGeometryReference(kind: kind, pointNames: names,
                                                              utf16Range: LessonUTF16Range(start: 0, end: 0)))
                }
            }
            if let raw = focus.target { return target(raw) }
            return nil
        }

        func resolved(_ token: ScannedGeometryReference) -> Target? {
            if let id = token.objectID { return namedObject(id).flatMap(contour) }
            let names = token.pointNames.map { scope.resolve(canonical($0), in: figure) }
            guard names.allSatisfy({ index.points[$0] != nil }) else { return nil }
            var scene = index
            // 原照已有的边通常只有点名锚点，没有独立的矢量对象。高亮只用确认过的端点。
            scene.requireConstructedEdges = !scene.edges.isEmpty && !names.allSatisfy(original.contains)
            let label = LessonReferenceResolver.displayLabel(kind: token.kind, pointNames: names, objectID: nil)
            let ref = LessonReference(key: label, label: label, kind: token.kind, pointNames: names, prefix: token.prefix)
            guard let geometry = LessonReferenceResolver.resolve(ref, in: scene), geometry.certainty == .exact else { return nil }
            let p = geometry.points
            switch geometry.kind {
            case .point: return Target(label: label, path: p)
            case .segment: return segment(label, p)
            case .angle: return angle(label, p)
            case .polygon, .chain: return polyline(label, p, closed: geometry.kind == .polygon)
            case .circle, .arc:
                guard let center = p.first, let r = geometry.radius else { return nil }
                return curve(label, center: center, rx: r, ry: r, start: geometry.startDeg, end: geometry.endDeg)
            default: return nil
            }
        }

        func namedObject(_ raw: String) -> LessonObject? {
            let id = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
            if let object = index.objects[id] { return object }
            let matches = index.objects.values.filter { $0.localName == id }
            return matches.count == 1 ? matches.first : nil
        }

        // 参数 a/b/c 与图中的点 A/B/C 大小写敏感。只有唯一确定的椭圆才可从几何量推出轴上位置。
        func axisTarget(_ word: String) -> Target? {
            guard let g = ellipse?.geometry, let center = g.points.first, let rx = g.rx, let ry = g.ry,
                  rx > 0, ry > 0, rx.isFinite, ry.isFinite, abs(rx - ry) > 1e-6 else { return nil }
            let name: String
            let length: Double
            switch word {
            case "a", "长半轴", "半长轴", "长半轴a", "半长轴a": name = "a"; length = max(rx, ry)
            case "b", "短半轴", "半短轴", "短半轴b", "半短轴b": name = "b"; length = min(rx, ry)
            case "c", "半焦距", "半焦距c": name = "c"; length = sqrt(abs(rx * rx - ry * ry))
            default: return nil
            }
            let horizontal = (rx > ry) != (name == "b")
            let d = horizontal ? LessonPoint(x: length, y: 0) : LessonPoint(x: 0, y: -length)
            // 例如题面画了由 O 向下的短半轴 OB，标注 b 应贴在 OB 旁，不应去找对面的顶点。
            func evidence(_ end: LessonPoint) -> Int {
                let line = index.edges.contains {
                    ($0.a.distance(to: center) < 1 && $0.b.distance(to: end) < 1) ||
                    ($0.b.distance(to: center) < 1 && $0.a.distance(to: end) < 1)
                }
                // 整条轴都已经画出时，优先标题面给了坐标的那个顶点。
                let labelled = index.objects.values.contains {
                    $0.kind == .text && ($0.geometry.points.first?.distance(to: end) ?? .infinity) < 38 &&
                    $0.geometry.text?.range(of: #"[（(].*[,，].*[)）]"#, options: .regularExpression) != nil
                }
                return (line ? 2 : 0) + (labelled ? 1 : 0)
            }
            let end = evidence(center - d) > evidence(center + d) ? center - d : center + d
            return segment(name, [center, end])
        }

        func semanticTarget(_ word: String) -> Target? {
            if let axis = axisTarget(word) { return axis }
            let kind: LessonOpKind
            switch word.lowercased() {
            case "左焦点", "右焦点", "上焦点", "下焦点":
                guard let first = index.points["F1"], let second = index.points["F2"] else { return nil }
                let horizontal = word == "左焦点" || word == "右焦点"
                let delta = horizontal ? first.x - second.x : first.y - second.y
                guard abs(delta) > 1 else { return nil }
                let useFirst = (word == "左焦点" || word == "上焦点") == (delta < 0)
                return Target(label: useFirst ? "F1" : "F2", path: [useFirst ? first : second])
            case "椭圆", "ellipse", "ring": kind = .ring
            case "圆", "圆周", "圆心", "circle": kind = .circle
            case "三角形", "四边形", "多边形", "triangle", "polygon": kind = .poly
            case "矩形", "长方形", "rectangle": kind = .rect
            case "圆弧", "arc": kind = .arc
            default: return nil
            }
            let candidates = index.objects.values.filter {
                guard $0.kind == kind else { return false }
                if word == "三角形" || word == "triangle" { return $0.geometry.points.count == 3 }
                if word == "四边形" { return $0.geometry.points.count == 4 }
                return true
            }
            guard candidates.count == 1, let object = candidates.first else { return nil }
            if word == "圆心", let center = object.geometry.points.first { return Target(label: word, path: [center]) }
            return contour(of: object)
        }

        func contour(of object: LessonObject) -> Target? {
            let label = "#" + object.objectID
            let g = object.geometry
            guard let first = g.points.first, g.points.allSatisfy(\.isFinite) else { return nil }
            switch object.kind {
            case .point: return Target(label: label, path: [first])
            case .line, .arrow: return segment(label, g.points)
            case .circle, .ring, .arc:
                guard let rx = g.rx ?? g.radius, let ry = g.ry ?? g.radius else { return nil }
                return curve(label, center: first, rx: rx, ry: ry, start: g.startDeg, end: g.endDeg)
            case .chain, .right, .poly, .path, .rect:
                return polyline(label, g.points, closed: g.isClosed || object.kind == .poly || object.kind == .rect)
            default: return nil
            }
        }

        // 不改变原字符串的 UTF-16 长度，保留 TTS 字界。只有图中真的存在对应下标时才将“一”解作 1。
        func normalizedSpeech(_ text: String) -> String {
            let result = NSMutableString(string: text)
            for match in spokenSuffix.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
                let raw = result.substring(with: match.range)
                let name = canonical(raw)
                guard index.points[name] != nil else { continue }
                let padding = String(repeating: " ", count: max(0, match.range.length - name.utf16.count))
                result.replaceCharacters(in: match.range, with: name + padding)
            }
            return result as String
        }
    }

    static let semanticWords = try! NSRegularExpression(
        pattern: #"[左右上下]焦点|椭圆|圆心|圆周|圆弧|(?<![椭半])圆(?![心周弧柱锥形]|[A-Z])|(?:三角形|四边形|多边形|矩形|长方形)(?!\s*[A-ZＡ-Ｚ])"#)
    static let axisWords = try! NSRegularExpression(
        pattern: #"(?:长半轴|半长轴)(?: *a)?|(?:短半轴|半短轴)(?: *b)?|半焦距(?: *c)?|(?<![A-Za-z0-9])[abc](?=\s*(?:等于|为|是|=|＝))"#)
    static let spokenSuffix = try! NSRegularExpression(pattern: #"[A-ZＡ-Ｚ][ _]?\{?[零一二三四五六七八九0-9₀-₉]{1,2}\}?"#)

    static func canonical(_ name: String) -> String {
        let digits = Array("零一二三四五六七八九")
        let normalized = LessonSafetyValidator.canonicalPointName(name)
        return normalized.filter { !"{} ".contains($0) }.map { ch in
            digits.firstIndex(of: ch).map(String.init) ?? String(ch)
        }.joined()
    }

    private static func segment(_ label: String, _ points: [LessonPoint]) -> Target? {
        guard points.count == 2 else { return nil }
        let d = points[1] - points[0]
        let length = hypot(d.x, d.y)
        guard length > 1 else { return nil }
        let midpoint = (points[0] + points[1]) * 0.5
        var normal = LessonPoint(x: d.y / length, y: -d.x / length)
        // AB 与 BA 的旁注位置应相同，贴边时移到另一侧。
        if normal.y > 0 || (normal.y == 0 && normal.x < 0) { normal = normal * -1 }
        let above = midpoint + normal * 16
        let below = midpoint - normal * 16
        let position = (15...535).contains(above.x) && (12...536).contains(above.y) ? above : below
        return Target(label: label, path: points, tagPoint: position)
    }

    private static func polyline(_ label: String, _ points: [LessonPoint], closed: Bool) -> Target? {
        guard points.count >= (closed ? 3 : 2), let first = points.first, Set(points).count >= (closed ? 3 : 2) else { return nil }
        return Target(label: label, path: closed && points.last != first ? points + [first] : points)
    }

    private static func angle(_ label: String, _ points: [LessonPoint]) -> Target? {
        guard points.count == 3 else { return nil }
        let center = points[1]
        let a = points[0] - center
        let b = points[2] - center
        let radius = min(26, min(hypot(a.x, a.y), hypot(b.x, b.y)) * 0.3)
        let start = atan2(a.y, a.x)
        let sweep = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
        guard radius > 1, abs(sweep) > 0.002, abs(sweep) < .pi - 0.002 else { return nil }
        let path = (0...16).map { i -> LessonPoint in
            let t = start + sweep * Double(i) / 16
            return center + LessonPoint(x: cos(t), y: sin(t)) * radius
        }
        let mid = start + sweep * 0.5
        let position = center + LessonPoint(x: cos(mid), y: sin(mid)) * (radius + 15)
        return Target(label: label, path: path, tagPoint: position, vertex: center)
    }

    private static func curve(
        _ label: String, center: LessonPoint, rx: Double, ry: Double, start: Double?, end: Double?
    ) -> Target? {
        let from = start ?? 0
        let sweep = (end ?? 360) - from
        guard rx.isFinite, ry.isFinite, rx > 0, ry > 0, sweep.isFinite, abs(sweep) > 0 else { return nil }
        let count = 64
        var path = (0...count).map { i -> LessonPoint in
            let t = (from + sweep * Double(i) / Double(count)) * .pi / 180
            return center + LessonPoint(x: rx * cos(t), y: ry * sin(t))
        }
        if abs(abs(sweep) - 360) < 1e-6 { path[count] = path[0] }
        return Target(label: label, path: path)
    }
}
