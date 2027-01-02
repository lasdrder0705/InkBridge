import Foundation

// MARK: - 协议与资源上限常量（规范第 08.3 节）

public enum LessonProtocolLimits {
    public static let maxStepsPerTurn = 18
    public static let maxLineLength = 85
    public static let maxSayLength = 320
    public static let maxTitleLength = 36
    public static let maxCueLength = 50
    public static let maxFocusCount = 10
    public static let maxAnchorCount = 32
    public static let maxExternalOpsPerStep = 32
    public static let minPolygonVertices = 3
    public static let maxPolygonVertices = 12
    public static let minChainVertices = 2
    public static let maxChainVertices = 48
    public static let maxPathCharacters = 768
    public static let maxPathCommands = 72
    public static let maxPointExprDepth = 8
    public static let maxPointExprNodes = 160
    public static let maxTextLabelLength = 64
    public static let maxIdentifierLength = 32
    public static let maxCoordinateMagnitude = 16_384.0
    public static let maxStreamBufferBytes = 196_608
    public static let maxOpSerializedBytes = 2_550
    public static let maxJSONNestingDepth = 16
    public static let boardWidth = 550.0
    public static let boardHeight = 548.0
}

// MARK: - Sync-Beat IR 内联语音锚点剥离器与符号坐标解析器

/// 从口播文本中剥离 `[#a1]`、`[#a2]` 等同步锚点，输出纯 TTS 朗读文本与精确 UTF-16 偏移映射表。
public enum LessonSpeechAnchorParser {
    private static let anchorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[#([A-Za-z0-9_-]{1,24})\]"#
    )

    public static func stripAnchors(from rawSpeech: String) -> (cleanText: String, anchors: [LessonSpeechAnchorMark]) {
        guard !rawSpeech.isEmpty, rawSpeech.contains("[#"), let regex = anchorRegex else {
            return (rawSpeech, [])
        }
        let ns = rawSpeech as NSString
        let matches = regex.matches(in: rawSpeech, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return (rawSpeech, [])
        }

        var clean = ""
        clean.reserveCapacity(rawSpeech.count)
        var anchors: [LessonSpeechAnchorMark] = []
        anchors.reserveCapacity(matches.count)

        var cursor = 0
        var cleanUTF16Offset = 0
        for m in matches {
            let fullRange = m.range
            if fullRange.location > cursor {
                let piece = ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
                clean.append(piece)
                cleanUTF16Offset += piece.utf16.count
            }
            if m.numberOfRanges >= 2 {
                let idRange = m.range(at: 1)
                if idRange.location != NSNotFound && idRange.length > 0 {
                    let anchorID = ns.substring(with: idRange)
                    anchors.append(LessonSpeechAnchorMark(anchorID: anchorID, utf16Offset: cleanUTF16Offset))
                }
            }
            cursor = fullRange.location + fullRange.length
        }
        if cursor < ns.length {
            clean.append(ns.substring(from: cursor))
        }
        return (clean, anchors)
    }

    public static func normalizedAnchorID(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("[#") && s.hasSuffix("]") {
            s = String(s.dropFirst(2).dropLast())
        } else if s.hasPrefix("#") {
            s = String(s.dropFirst())
        }
        let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

/// 将小学线段图相对坐标语法（如 `row_1(x:0->60%)`、`x:40%(row_2->row_1)`、`row_2(x:40%->80%)`）与几何点名解析为 `board550` 坐标。
public enum LessonSymbolicTargetResolver {
    private static let marginLeft: Double = 58.0
    private static let marginRight: Double = 492.0
    private static let spanX: Double = marginRight - marginLeft

    /// 只有显式声明的题图坐标才按原图换算。普通画板坐标不会因数值大小被当成像素。
    public static func isSourceImageTarget(_ target: String?) -> Bool {
        guard let prefix = target?.prefix(11).lowercased() else { return false }
        return prefix.hasPrefix("sourceuv:") || prefix.hasPrefix("source1000:")
    }

    private static func yForRow(_ row: Int) -> Double {
        let clampedRow = max(1, min(row, 4))
        return 148.0 + Double(clampedRow - 1) * 102.0
    }

    private static func xForPercent(_ pct: Double) -> Double {
        let clamped = min(max(pct, 0.0), 100.0) / 100.0
        return marginLeft + spanX * clamped
    }

    public static func resolve(
        target: String?,
        op: LessonSyncPrimitiveOp,
        zone: LessonCanvasZone,
        actionIndex: Int,
        anchors: [LessonAnchorSpec] = [],
        knownPoints: [String: LessonPoint] = [:],
        sourceImagePosition: LessonRect? = nil
    ) -> (points: [LessonPoint], rect: LessonRect?) {
        guard let rawTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty else {
            return defaultFallbackLayout(op: op, zone: zone, actionIndex: actionIndex)
        }

        // 1. 水平线段图范围：`row_1(x:0->60%)` / `row_2(x:40%->80%)`
        if let m = firstMatch(#"(?i)row_?(\d+)\s*\(\s*x\s*:\s*([0-9.]+)%?\s*(?:->|→|to|-)\s*([0-9.]+)%?\s*\)"#, in: rawTarget),
           m.count >= 4,
           let row = Int(m[1]), let p1 = Double(m[2]), let p2 = Double(m[3]) {
            let y = yForRow(row)
            let x1 = xForPercent(p1)
            let x2 = xForPercent(p2)
            let loX = min(x1, x2), hiX = max(x1, x2)
            let rect = LessonRect(x: loX, y: y - 24, width: max(18, hiX - loX), height: 48)
            return ([LessonPoint(x: x1, y: y), LessonPoint(x: x2, y: y)], rect)
        }

        // 2. 竖直对齐虚线：`x:40%(row_2->row_1)`
        if let m = firstMatch(#"(?i)x\s*:\s*([0-9.]+)%?\s*\(\s*row_?(\d+)\s*(?:->|→|to|-)\s*row_?(\d+)\s*\)"#, in: rawTarget),
           m.count >= 4,
           let pct = Double(m[1]), let r1 = Int(m[2]), let r2 = Int(m[3]) {
            let x = xForPercent(pct)
            let y1 = yForRow(r1)
            let y2 = yForRow(r2)
            let rect = LessonRect(x: x - 8, y: min(y1, y2), width: 16, height: max(12, abs(y2 - y1)))
            return ([LessonPoint(x: x, y: y1), LessonPoint(x: x, y: y2)], rect)
        }

        // 3. 单点行定位：`row_1(x:60%)`
        if let m = firstMatch(#"(?i)row_?(\d+)\s*\(\s*x\s*:\s*([0-9.]+)%?\s*\)"#, in: rawTarget),
           m.count >= 3,
           let row = Int(m[1]), let pct = Double(m[2]) {
            let x = xForPercent(pct)
            let y = yForRow(row)
            return ([LessonPoint(x: x, y: y)], LessonRect(x: x - 26, y: y - 26, width: 52, height: 52))
        }

        // 4. 数值坐标对：`[120,200]->[380,200]` 或 `[275,180]`
        let coordPairs = allMatches(#"\[\s*(-?[0-9.]+)\s*,\s*(-?[0-9.]+)\s*\]"#, in: rawTarget)
        let onPhoto = isSourceImageTarget(rawTarget)
        if onPhoto || !coordPairs.isEmpty {
            // 流式解码尚无底图，待入队时使用实际图像的等比显示范围换算并存入步骤。
            if onPhoto && sourceImagePosition == nil { return ([], nil) }
            let unit = rawTarget.lowercased().hasPrefix("source1000:") ? 1_000.0 : 1.0
            let pts: [LessonPoint] = coordPairs.compactMap { g in
                guard g.count >= 3, let x = Double(g[1]), let y = Double(g[2]),
                      abs(x) <= LessonProtocolLimits.maxCoordinateMagnitude,
                      abs(y) <= LessonProtocolLimits.maxCoordinateMagnitude else { return nil }
                if onPhoto, let image = sourceImagePosition {
                    guard image.isValidPositive, (0...unit).contains(x), (0...unit).contains(y) else { return nil }
                    return LessonPoint(x: image.x + x / unit * image.width, y: image.y + y / unit * image.height)
                }
                // 保持整条线的方向和长度，由显示层等比取景，绝不把一组越界的点压成右下角的一个点。
                return LessonPoint(x: x, y: y)
            }
            guard !pts.isEmpty, pts.count == coordPairs.count else { return ([], nil) }
            return (pts, boundingRect(for: pts))
        }

        // 5. 几何点名映射（如 `"A->D"`, `"AD"`, `"B"`）
        var pointMap = knownPoints
        for a in anchors { pointMap[a.name] = a.point }
        let name = LessonSafetyValidator.canonicalPointName(rawTarget)
        if let pair = firstMatch(#"^(?:线段|边)?([A-Za-z][0-9']{0,2})\s*(?:->|→|-)?\s*([A-Za-z][0-9']{0,2})$"#, in: name) {
            // 流式解码只看得到本拍锚点。前一拍的 A、A′ 等在入队或播放时才能定位，
            // 此时返回空值以便二次求值，不能预先写入一条固定的水平线。
            guard let p1 = lookupPoint(pair[1], in: pointMap),
                  let p2 = lookupPoint(pair[2], in: pointMap) else { return ([], nil) }
            return ([p1, p2], boundingRect(for: [p1, p2]))
        }
        if let p = lookupPoint(name, in: pointMap) {
            return ([p], LessonRect(x: p.x - 24, y: p.y - 24, width: 48, height: 48))
        }
        if VertexLabelAllocator.isVertexName(name) { return ([], nil) }

        return defaultFallbackLayout(op: op, zone: zone, actionIndex: actionIndex)
    }

    private static func lookupPoint(_ name: String, in map: [String: LessonPoint]) -> LessonPoint? {
        if let direct = map[name] { return direct }
        let canon = LessonSafetyValidator.canonicalPointName(name)
        return map.first { LessonSafetyValidator.canonicalPointName($0.key) == canon }?.value
    }

    private static func boundingRect(for points: [LessonPoint]) -> LessonRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return LessonRect(x: minX - 16, y: minY - 16, width: max(32, maxX - minX + 32), height: max(32, maxY - minY + 32))
    }

    private static func defaultFallbackLayout(
        op: LessonSyncPrimitiveOp,
        zone: LessonCanvasZone,
        actionIndex: Int
    ) -> (points: [LessonPoint], rect: LessonRect?) {
        guard zone == .zoneVisual else { return ([], nil) }
        let row = (actionIndex % 3) + 1
        let y = yForRow(row)
        switch op {
        case .drawSegment, .drawAuxLine, .arcLabel, .highlighterStroke, .laserSweep:
            let p1 = LessonPoint(x: 96, y: y)
            let p2 = LessonPoint(x: 420, y: y)
            return ([p1, p2], LessonRect(x: 96, y: y - 22, width: 324, height: 44))
        case .dashedAlign:
            let x = 260.0 + Double((actionIndex % 3) - 1) * 70.0
            return ([LessonPoint(x: x, y: yForRow(1)), LessonPoint(x: x, y: yForRow(2))], LessonRect(x: x - 8, y: yForRow(1), width: 16, height: 102))
        case .pointerTap, .tempCircle, .tempBox, .tempUnderline, .badgeTag:
            let cx = 180.0 + Double(actionIndex % 3) * 105.0
            let pt = LessonPoint(x: cx, y: y)
            return ([pt], LessonRect(x: cx - 34, y: y - 22, width: 68, height: 44))
        case .writeFormulaTokens, .commitMilestone,
             .clearAI, .erase, .eraseGroup, .eraseRegion, .lassoGroup, .translate, .rotate, .scale:
            return ([], nil)
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { idx in
            let r = m.range(at: idx)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    private static func allMatches(_ pattern: String, in text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { idx in
                let r = m.range(at: idx)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }
}

// MARK: - 标识符与数值安全工具

public enum LessonSafetyValidator {
    private static let forbiddenIdentifierKeys: Set<String> = [
        "__proto__", "prototype", "constructor", "tostring", "valueof",
        "hasownproperty", "__definegetter__", "__definesetter__",
        "__lookupgetter__", "__lookupsetter__", "isprototypeof", "propertyisenumerable"
    ]

    /// 判断 `Any` 是否为 JSON 布尔值（防止 Foundation 把 `true`/`false` 误当成 `Double` 1/0）。
    public static func isJSONBoolean(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    public static func finiteDouble(_ value: Any?) -> Double? {
        guard let value, !isJSONBoolean(value) else { return nil }
        let d: Double
        if let v = value as? Double {
            d = v
        } else if let v = value as? Int {
            d = Double(v)
        } else if let v = value as? Int64 {
            d = Double(v)
        } else if let v = value as? Float {
            d = Double(v)
        } else if let v = value as? NSNumber {
            d = v.doubleValue
        } else {
            return nil
        }
        guard d.isFinite, abs(d) <= LessonProtocolLimits.maxCoordinateMagnitude else { return nil }
        return d
    }

    public static func positiveDouble(_ value: Any?, max maxValue: Double = LessonProtocolLimits.maxCoordinateMagnitude) -> Double? {
        guard let d = finiteDouble(value), d > 1e-9, d <= maxValue else { return nil }
        return d
    }

    public static func boolValue(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if isJSONBoolean(value), let b = value as? Bool { return b }
        if let s = value as? String {
            let l = s.lowercased()
            if l == "true" { return true }
            if l == "false" { return false }
        }
        return nil
    }

    /// 校验点名或图元 ID：拒绝原型链污染键、控制字符、双向欺骗字符、路径穿越和超长名。
    public static func isValidIdentifier(_ raw: String, maxLength: Int = LessonProtocolLimits.maxIdentifierLength) -> Bool {
        guard !raw.isEmpty, raw.count <= maxLength else { return false }
        let lower = raw.lowercased()
        if forbiddenIdentifierKeys.contains(lower) || raw.hasPrefix("__") { return false }
        if raw.contains("..") || raw.contains("/") || raw.contains("\\") { return false }
        var scalars = raw.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return false }
        guard CharacterSet.letters.contains(first) || CharacterSet.decimalDigits.contains(first) || first == "_" else {
            return false
        }
        let allowedExtra: Set<Unicode.Scalar> = ["_", "'", "′", "″", "-", "₀", "₁", "₂", "₃", "₄", "₅", "₆", "₇", "₈", "₉"]
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) { return false }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return false }
            let ok = CharacterSet.letters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || allowedExtra.contains(scalar)
            if !ok { return false }
        }
        return true
    }

    /// 校验用于标签或文字字段的安全字符串（拒绝控制符和双向覆盖字符）。
    public static func isValidLabelText(_ raw: String, maxLength: Int = LessonProtocolLimits.maxTextLabelLength) -> Bool {
        guard !raw.isEmpty, raw.count <= maxLength else { return false }
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || (0x7F...0x9F).contains(v) { return false }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { return false }
        }
        return true
    }

    /// 清洗字符串并在不截断数学复合记号（如 `∠ABC`、`△PQR`、`A₁`）的前提下控制长度。
    public static func cleanedText(_ raw: Any?, limit: Int) -> String {
        guard let str = raw as? String else { return "" }
        var filtered = ""
        filtered.reserveCapacity(min(str.count, limit))
        for scalar in str.unicodeScalars {
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (0x80...0x9F).contains(v) {
                filtered.append(" ")
            } else if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) {
                continue
            } else {
                filtered.unicodeScalars.append(scalar)
            }
        }
        let collapsed = filtered.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        // 尽量在边界截断，避免从数学复合记号中间切开
        let prefix = String(collapsed.prefix(limit))
        if let lastBoundary = prefix.lastIndex(where: { " ，。；！？,.;!?\t=+-×÷".contains($0) }),
           prefix.distance(from: prefix.startIndex, to: lastBoundary) >= max(8, limit - 12) {
            return String(prefix[..<lastBoundary]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix
    }

    public static func isBoardPoint(_ point: LessonPoint) -> Bool {
        point.isFinite
            && point.x >= 0 && point.x <= LessonProtocolLimits.boardWidth
            && point.y >= 0 && point.y <= LessonProtocolLimits.boardHeight
    }

    /// 将常见 LaTeX 下标点名（如 `A_{1}`、`B_{12}`）规整为标准合法点名（如 `A1`、`B12`），不放宽非法标识符校验。
    public static func normalizedPointIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("{") else { return trimmed }
        if let m = trimmed.wholeMatch(of: #/^([A-Z])_\{([0-9]{1,2})\}(['′″]{0,2})$/#) {
            return String(m.1) + String(m.2) + String(m.3)
        }
        return trimmed
    }

    /// 归一化点名（全半角、LaTeX 花括号下标、下划线、撇号统一）。
    public static func canonicalPointName(_ raw: String) -> String {
        let unwrapped: String
        if raw.contains("{") {
            unwrapped = raw.replacingOccurrences(of: #"([A-Z])_\{([0-9]{1,2})\}"#, with: "$1$2", options: .regularExpression)
        } else {
            unwrapped = raw
        }
        return unwrapped
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "′", with: "'")
    }
}

// MARK: - 受控 SVG 路径逐命令解析与安全重建（规范第 08.2 & 08.3 节）

public struct SanitizedSVGPath: Hashable, Sendable {
    public var commands: [LessonPathCommand]
    public var canonicalData: String
    /// 仅当路径为单个完全由直线组成的闭合轮廓（3...12 点）时提取几何多边形顶点。
    public var closedPolygon: [LessonPoint]?
}

public enum LessonPathSanitizer {
    private static let commandArity: [Character: Int] = [
        "M": 2, "L": 2, "H": 1, "V": 1,
        "Q": 4, "T": 2, "C": 6, "S": 4,
        "A": 7, "Z": 0
    ]

    public static func parseAndRebuild(_ raw: String) -> Result<SanitizedSVGPath, LessonErrorCode> {
        guard !raw.isEmpty, raw.count <= LessonProtocolLimits.maxPathCharacters else {
            return .failure(.invalidPath)
        }
        let lower = raw.lowercased()
        let forbiddenSubstrings = ["<", ">", "script", "javascript:", "url(", "onload", "onclick", "onerror", "http:", "https:", "data:"]
        for bad in forbiddenSubstrings where lower.contains(bad) {
            return .failure(.invalidPath)
        }

        enum Token {
            case command(Character)
            case number(Double)
        }

        var tokens: [Token] = []
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == " " || ch == "," || ch == "\t" || ch == "\r" || ch == "\n" {
                i += 1
                continue
            }
            let upper = Character(String(ch).uppercased())
            if commandArity[upper] != nil {
                tokens.append(.command(ch))
                i += 1
                continue
            }
            // 解析有限十进制数（可选符号、小数、科学计数法）
            let start = i
            if ch == "+" || ch == "-" { i += 1 }
            var sawDigit = false
            while i < chars.count, chars[i].isASCII, chars[i].isNumber {
                sawDigit = true
                i += 1
            }
            if i < chars.count, chars[i] == "." {
                i += 1
                while i < chars.count, chars[i].isASCII, chars[i].isNumber {
                    sawDigit = true
                    i += 1
                }
            }
            guard sawDigit else { return .failure(.invalidPath) }
            if i < chars.count, chars[i] == "e" || chars[i] == "E" {
                let expStart = i
                i += 1
                if i < chars.count, chars[i] == "+" || chars[i] == "-" { i += 1 }
                var expDigits = 0
                while i < chars.count, chars[i].isASCII, chars[i].isNumber {
                    expDigits += 1
                    i += 1
                }
                if expDigits == 0 || expDigits > 3 {
                    // 回退非法指数直接拒绝
                    _ = expStart
                    return .failure(.invalidPath)
                }
            }
            let tokenStr = String(chars[start..<i])
            guard tokenStr.count <= 32,
                  let val = Double(tokenStr),
                  val.isFinite,
                  abs(val) <= LessonProtocolLimits.maxCoordinateMagnitude else {
                return .failure(.invalidPath)
            }
            tokens.append(.number(val))
        }

        guard let first = tokens.first, case .command(let firstCmd) = first,
              firstCmd == "M" || firstCmd == "m" else {
            return .failure(.invalidPath)
        }

        var commands: [LessonPathCommand] = []
        var rebuilt: [String] = []
        var currentCmd: Character? = nil
        var idx = 0

        // 检测单个纯直边闭合轮廓
        var polyPoints: [LessonPoint]? = []
        var curX = 0.0
        var curY = 0.0
        var subStartX = 0.0
        var subStartY = 0.0
        var isClosed = false

        func fmt(_ v: Double) -> String {
            let rounded = (v * 10000).rounded() / 10000
            if rounded == rounded.rounded() && abs(rounded) < 1e9 {
                return String(Int64(rounded))
            }
            return String(rounded)
        }

        while idx < tokens.count {
            if case .command(let c) = tokens[idx] {
                currentCmd = c
                idx += 1
            }
            guard let cmd = currentCmd, commands.count < LessonProtocolLimits.maxPathCommands else {
                return .failure(.invalidPath)
            }
            let upper = Character(String(cmd).uppercased())
            let relative = (cmd != upper)
            guard let arity = commandArity[upper] else { return .failure(.invalidPath) }
            guard idx + arity <= tokens.count else { return .failure(.invalidPath) }

            var args: [Double] = []
            args.reserveCapacity(arity)
            for k in 0..<arity {
                guard case .number(let num) = tokens[idx + k] else { return .failure(.invalidPath) }
                args.append(num)
            }
            idx += arity

            let parsed: LessonPathCommand
            switch upper {
            case "M":
                parsed = .moveTo(relative: relative, x: args[0], y: args[1])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1]))")
                if var pts = polyPoints {
                    if isClosed || !pts.isEmpty {
                        polyPoints = nil
                    } else {
                        curX = (relative ? curX : 0) + args[0]
                        curY = (relative ? curY : 0) + args[1]
                        subStartX = curX
                        subStartY = curY
                        if abs(curX) > LessonProtocolLimits.maxCoordinateMagnitude || abs(curY) > LessonProtocolLimits.maxCoordinateMagnitude {
                            polyPoints = nil
                        } else {
                            pts.append(LessonPoint(x: curX, y: curY))
                            polyPoints = pts
                        }
                    }
                }
                currentCmd = relative ? "l" : "L"

            case "L":
                parsed = .lineTo(relative: relative, x: args[0], y: args[1])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1]))")
                if var pts = polyPoints {
                    if isClosed {
                        polyPoints = nil
                    } else {
                        curX = (relative ? curX : 0) + args[0]
                        curY = (relative ? curY : 0) + args[1]
                        if abs(curX) > LessonProtocolLimits.maxCoordinateMagnitude || abs(curY) > LessonProtocolLimits.maxCoordinateMagnitude {
                            polyPoints = nil
                        } else {
                            pts.append(LessonPoint(x: curX, y: curY))
                            polyPoints = pts
                        }
                    }
                }

            case "H":
                parsed = .horizontalLineTo(relative: relative, x: args[0])
                rebuilt.append("\(cmd)\(fmt(args[0]))")
                if var pts = polyPoints {
                    if isClosed {
                        polyPoints = nil
                    } else {
                        curX = (relative ? curX : 0) + args[0]
                        if abs(curX) > LessonProtocolLimits.maxCoordinateMagnitude {
                            polyPoints = nil
                        } else {
                            pts.append(LessonPoint(x: curX, y: curY))
                            polyPoints = pts
                        }
                    }
                }

            case "V":
                parsed = .verticalLineTo(relative: relative, y: args[0])
                rebuilt.append("\(cmd)\(fmt(args[0]))")
                if var pts = polyPoints {
                    if isClosed {
                        polyPoints = nil
                    } else {
                        curY = (relative ? curY : 0) + args[0]
                        if abs(curY) > LessonProtocolLimits.maxCoordinateMagnitude {
                            polyPoints = nil
                        } else {
                            pts.append(LessonPoint(x: curX, y: curY))
                            polyPoints = pts
                        }
                    }
                }

            case "Q":
                parsed = .quadCurveTo(relative: relative, cx: args[0], cy: args[1], x: args[2], y: args[3])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1])) \(fmt(args[2])) \(fmt(args[3]))")
                polyPoints = nil

            case "T":
                parsed = .smoothQuadTo(relative: relative, x: args[0], y: args[1])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1]))")
                polyPoints = nil

            case "C":
                parsed = .cubicCurveTo(relative: relative, c1x: args[0], c1y: args[1], c2x: args[2], c2y: args[3], x: args[4], y: args[5])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1])) \(fmt(args[2])) \(fmt(args[3])) \(fmt(args[4])) \(fmt(args[5]))")
                polyPoints = nil

            case "S":
                parsed = .smoothCubicTo(relative: relative, c2x: args[0], c2y: args[1], x: args[2], y: args[3])
                rebuilt.append("\(cmd)\(fmt(args[0])) \(fmt(args[1])) \(fmt(args[2])) \(fmt(args[3]))")
                polyPoints = nil

            case "A":
                let rx = args[0], ry = args[1], rot = args[2], laf = args[3], sf = args[4], ex = args[5], ey = args[6]
                guard rx >= 0, ry >= 0, (laf == 0 || laf == 1), (sf == 0 || sf == 1) else {
                    return .failure(.invalidPath)
                }
                parsed = .arcTo(relative: relative, rx: rx, ry: ry, xAxisRotation: rot, largeArc: laf == 1, sweep: sf == 1, x: ex, y: ey)
                rebuilt.append("\(cmd)\(fmt(rx)) \(fmt(ry)) \(fmt(rot)) \(laf == 1 ? 1 : 0) \(sf == 1 ? 1 : 0) \(fmt(ex)) \(fmt(ey))")
                polyPoints = nil

            case "Z":
                parsed = .closePath(relative: relative)
                rebuilt.append(String(cmd))
                isClosed = true
                curX = subStartX
                curY = subStartY
                currentCmd = nil

            default:
                return .failure(.invalidPath)
            }

            commands.append(parsed)
        }

        var finalPoly: [LessonPoint]? = nil
        if var pts = polyPoints, pts.count >= 3 {
            if let firstPt = pts.first, let lastPt = pts.last, firstPt.distance(to: lastPt) < 1e-6 {
                pts.removeLast()
                isClosed = true
            }
            if isClosed && pts.count >= LessonProtocolLimits.minPolygonVertices && pts.count <= LessonProtocolLimits.maxPolygonVertices {
                finalPoly = pts
            }
        }

        return .success(SanitizedSVGPath(
            commands: commands,
            canonicalData: rebuilt.joined(separator: " "),
            closedPolygon: finalPoly
        ))
    }
}

// MARK: - 确定性点表达式求值器（最大深度 8，支持 mid/foot/cross/offset/along/perp）

public struct LessonPointEvalError: Error, Equatable, Sendable {
    public var code: LessonErrorCode
    public var detail: String

    public init(code: LessonErrorCode, detail: String) {
        self.code = code
        self.detail = detail
    }
}

public enum LessonPointEvaluator {
    public static func evaluate(
        _ expr: LessonPointExpr,
        points: [String: LessonPoint]
    ) -> Result<LessonPoint, LessonPointEvalError> {
        var nodesVisited = 0
        return evalNode(expr, points: points, depth: 0, nodesVisited: &nodesVisited)
    }

    private static func evalNode(
        _ expr: LessonPointExpr,
        points: [String: LessonPoint],
        depth: Int,
        nodesVisited: inout Int
    ) -> Result<LessonPoint, LessonPointEvalError> {
        guard depth <= LessonProtocolLimits.maxPointExprDepth else {
            return .failure(LessonPointEvalError(code: .resourceLimitExceeded, detail: "点表达式递归深度超过 \(LessonProtocolLimits.maxPointExprDepth)"))
        }
        nodesVisited += 1
        guard nodesVisited <= LessonProtocolLimits.maxPointExprNodes else {
            return .failure(LessonPointEvalError(code: .resourceLimitExceeded, detail: "点表达式节点数超限"))
        }

        func checkedPoint(_ x: Double, _ y: Double) -> Result<LessonPoint, LessonPointEvalError> {
            guard x.isFinite, y.isFinite,
                  abs(x) <= LessonProtocolLimits.maxCoordinateMagnitude,
                  abs(y) <= LessonProtocolLimits.maxCoordinateMagnitude else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "坐标超出安全有限范围"))
            }
            return .success(LessonPoint(x: x, y: y))
        }

        func unitVector(from a: LessonPoint, to b: LessonPoint) -> Result<LessonPoint, LessonPointEvalError> {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let d = hypot(dx, dy)
            guard d > 1e-9 else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "两点重合，无法确定方向"))
            }
            return .success(LessonPoint(x: dx / d, y: dy / d))
        }

        switch expr {
        case .named(let name):
            guard LessonSafetyValidator.isValidIdentifier(name) else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "非法点名：\(name)"))
            }
            if let exact = points[name] {
                return checkedPoint(exact.x, exact.y)
            }
            let canon = LessonSafetyValidator.canonicalPointName(name)
            if let matched = points.first(where: { LessonSafetyValidator.canonicalPointName($0.key) == canon })?.value {
                return checkedPoint(matched.x, matched.y)
            }
            return .failure(LessonPointEvalError(code: .missingPoint, detail: "未定义的点 \(name)"))

        case .coordinate(let pt):
            return checkedPoint(pt.x, pt.y)

        case .offset(let baseExpr, let dx, let dy):
            guard dx.isFinite, dy.isFinite,
                  abs(dx) <= LessonProtocolLimits.maxCoordinateMagnitude,
                  abs(dy) <= LessonProtocolLimits.maxCoordinateMagnitude else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "offset 位移非法"))
            }
            return evalNode(baseExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited)
                .flatMap { p in checkedPoint(p.x + dx, p.y + dy) }

        case .mid(let aExpr, let bExpr):
            return evalNode(aExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { a in
                evalNode(bExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { b in
                    checkedPoint((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
                }
            }

        case .along(let aExpr, let bExpr, let t):
            guard t.isFinite, abs(t) <= LessonProtocolLimits.maxCoordinateMagnitude else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "along 比例非法"))
            }
            return evalNode(aExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { a in
                evalNode(bExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { b in
                    checkedPoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                }
            }

        case .perp(let aExpr, let bExpr, let dist):
            guard dist.isFinite, abs(dist) <= LessonProtocolLimits.maxCoordinateMagnitude else {
                return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "perp 距离非法"))
            }
            return evalNode(aExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { a in
                evalNode(bExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { b in
                    unitVector(from: a, to: b).flatMap { u in
                        // board550 的 y 轴向下，正距离沿向量 AB 顺时针旋转 90° 即 (-u.y, u.x)
                        checkedPoint(a.x - u.y * dist, a.y + u.x * dist)
                    }
                }
            }

        case .foot(let pExpr, let aExpr, let bExpr):
            return evalNode(pExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { p in
                evalNode(aExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { a in
                    evalNode(bExpr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { b in
                        unitVector(from: a, to: b).flatMap { u in
                            let proj = (p.x - a.x) * u.x + (p.y - a.y) * u.y
                            return checkedPoint(a.x + u.x * proj, a.y + u.y * proj)
                        }
                    }
                }
            }

        case .cross(let p1Expr, let p2Expr, let p3Expr, let p4Expr):
            return evalNode(p1Expr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { p in
                evalNode(p2Expr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { p2 in
                    evalNode(p3Expr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { r in
                        evalNode(p4Expr, points: points, depth: depth + 1, nodesVisited: &nodesVisited).flatMap { r2 in
                            unitVector(from: p, to: p2).flatMap { u in
                                unitVector(from: r, to: r2).flatMap { w in
                                    let den = u.x * w.y - u.y * w.x
                                    guard abs(den) > 1e-10 else {
                                        return .failure(LessonPointEvalError(code: .invalidGeometry, detail: "两条直线平行或重合，无唯一交点"))
                                    }
                                    let dx = r.x - p.x
                                    let dy = r.y - p.y
                                    let t = (dx * w.y - dy * w.x) / den
                                    return checkedPoint(p.x + u.x * t, p.y + u.y * t)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 归一化步骤解码与安全校验

public struct LessonStepRejection: Error, Equatable, Sendable {
    public var errorCode: LessonErrorCode
    public var detail: String
    public var failedField: String?
    public var excerpt: String

    public init(errorCode: LessonErrorCode, detail: String, failedField: String? = nil, excerpt: String = "") {
        self.errorCode = errorCode
        self.detail = detail
        self.failedField = failedField
        self.excerpt = excerpt
    }
}

public enum LessonStepDecodeOutcome: Equatable, Sendable {
    case validated(LessonStep)
    case rejected(LessonStepRejection)
}

public enum LessonStepNormalizer {
    /// 解码一次工具调用（仅接受 `board_step`）。
    public static func decodeToolCall(
        name: String,
        argumentsJSON: String,
        capabilities: LessonProviderCapabilities = LessonProviderCapabilities()
    ) -> LessonStepDecodeOutcome {
        guard name == LessonPrompts.boardStepToolName else {
            return .rejected(LessonStepRejection(
                errorCode: .unsupportedAction,
                detail: "不支持的工具名：\(name)",
                failedField: "tool.name",
                excerpt: name
            ))
        }
        guard argumentsJSON.utf8.count <= LessonProtocolLimits.maxStreamBufferBytes,
              let data = argumentsJSON.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "工具参数不是合法的 JSON 对象",
                failedField: "tool.arguments",
                excerpt: String(argumentsJSON.prefix(160))
            ))
        }
        return normalizeStepDictionary(raw, capabilities: capabilities, rawExcerpt: String(argumentsJSON.prefix(240)))
    }

    /// 归一化任意单步字典（兼容工具参数、JSONL、别名、单动作及聚焦折算，冲突拒绝）。
    public static func normalizeStepDictionary(
        _ dict: [String: Any],
        capabilities: LessonProviderCapabilities = LessonProviderCapabilities(),
        rawExcerpt: String = "",
        isPhotoPreparation: Bool = false
    ) -> LessonStepDecodeOutcome {
        // 1. 别名冲突检查（禁止同一步出现相互矛盾的两套字段导致双发；兼容 Sync-Beat IR 的 speech）
        let sayAliases = ["say", "speech", "speak", "narration", "text"].compactMap { key -> (String, String)? in
            guard let s = dict[key] as? String else { return nil }
            let c = LessonSafetyValidator.cleanedText(s, limit: LessonProtocolLimits.maxSayLength)
            return c.isEmpty ? nil : (key, c)
        }
        if sayAliases.count > 1 {
            let distinct = Set(sayAliases.map(\.1))
            if distinct.count > 1 {
                return .rejected(LessonStepRejection(
                    errorCode: .protocolViolation,
                    detail: "同一步同时包含冲突的朗读字段：\(sayAliases.map(\.0).joined(separator: ", "))",
                    failedField: "say",
                    excerpt: rawExcerpt
                ))
            }
        }

        let lineAliases = ["line", "write"].compactMap { key -> (String, String)? in
            guard let s = dict[key] as? String else { return nil }
            let c = LessonSafetyValidator.cleanedText(s, limit: LessonProtocolLimits.maxLineLength)
            return c.isEmpty ? nil : (key, c)
        }
        if lineAliases.count > 1 && Set(lineAliases.map(\.1)).count > 1 {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "同一步同时包含冲突的板书字段（line / write）",
                failedField: "line",
                excerpt: rawExcerpt
            ))
        }

        // 判断 `actions` 是否为 Sync-Beat IR 同步原语数组（可与几何 `ops` 合法并存）
        let rawActionsArray = dict["actions"] as? [Any]
        let isSyncBeatActionsArray: Bool = {
            guard let arr = rawActionsArray, !arr.isEmpty else { return false }
            return arr.contains { item in
                guard let d = item as? [String: Any], let opStr = d["op"] as? String else { return false }
                return LessonSyncPrimitiveOp(rawValue: opStr.lowercased()) != nil
            }
        }()

        let presentActionKeys = ["ops", "actions", "draw"].filter { key in
            if key == "actions" && isSyncBeatActionsArray { return false }
            guard let v = dict[key] else { return false }
            if v is NSNull { return false }
            if let arr = v as? [Any], arr.isEmpty { return false }
            return true
        }
        if presentActionKeys.count > 1 {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "同一步同时包含多套动作字段（\(presentActionKeys.joined(separator: "/"))），已拒绝防重复执行",
                failedField: "ops",
                excerpt: rawExcerpt
            ))
        }

        let rawSayWithAnchors = sayAliases.first?.1 ?? ""
        let strippedSpeech = LessonSpeechAnchorParser.stripAnchors(from: rawSayWithAnchors)
        let rawSay = LessonSafetyValidator.cleanedText(strippedSpeech.cleanText, limit: LessonProtocolLimits.maxSayLength)
        let speechAnchors = strippedSpeech.anchors
        let rawLine = lineAliases.first?.1 ?? ""
        guard isPhotoPreparation || !rawSay.isEmpty || !rawLine.isEmpty else {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "步骤缺少有效的 say 或 line 内容",
                failedField: "say",
                excerpt: rawExcerpt
            ))
        }

        let say = rawSay.isEmpty ? rawLine : rawSay
        var line = rawLine
        let titleRaw = LessonSafetyValidator.cleanedText(dict["title"], limit: LessonProtocolLimits.maxTitleLength)
        let title: String? = titleRaw.isEmpty ? nil : titleRaw
        let cueRaw = LessonSafetyValidator.cleanedText(dict["cue"], limit: LessonProtocolLimits.maxCueLength)
        let cue: String? = cueRaw.isEmpty ? nil : cueRaw
        let lineCueRaw = LessonSafetyValidator.cleanedText(dict["lineCue"], limit: LessonProtocolLimits.maxCueLength)
        let lineCue: String? = lineCueRaw.isEmpty ? nil : lineCueRaw
        let waitForStudent = LessonSafetyValidator.boolValue(dict["waitForStudent"] ?? dict["wait_for_student"]) ?? false

        // Sync-Beat IR 元数据解析
        let beatID = (dict["beat_id"] as? Int) ?? (dict["beatId"] as? Int)
        let stage = (dict["stage"] as? String).flatMap { LessonBeatStage(rawValue: $0.lowercased()) }
        let syncMode = ((dict["sync_mode"] ?? dict["syncMode"]) as? String).flatMap { LessonSyncMode(rawValue: $0.lowercased()) }
        let pauseAfterMs = min(max((dict["pause_after_ms"] as? Int) ?? (dict["pauseAfterMs"] as? Int) ?? 0, 0), 3000)
        let rawProblemText = LessonSafetyValidator.cleanedText(dict["problem_text"] ?? dict["problemText"], limit: 1200)
        let problemText: String? = rawProblemText.isEmpty ? nil : rawProblemText
        let gradeLevel = ((dict["grade_level"] ?? dict["gradeLevel"]) as? String).flatMap { LessonGradeLevel(rawValue: $0.lowercased()) }
        let canvasTheme: LessonCanvasTheme? = {
            guard let raw = (dict["canvas_theme"] ?? dict["canvasTheme"]) as? String else { return nil }
            switch raw.lowercased() {
            case "warmivory", "warm_ivory", "ivory", "light": return .warmIvory
            case "blackboarddark", "blackboard_dark", "blackboard", "dark": return .blackboardDark
            default: return LessonCanvasTheme(rawValue: raw)
            }
        }()
        var formulaDockText: String? = {
            let s = LessonSafetyValidator.cleanedText(dict["formula_dock"] ?? dict["formulaDockText"], limit: 120)
            return s.isEmpty ? nil : s
        }()

        let view: LessonViewDirective
        if let rawView = dict["view"] as? String {
            view = LessonViewDirective(rawValue: rawView) ?? .keep
        } else {
            view = .keep
        }

        // 2. 锚点解析（严格检查 0...550, 0...548、禁止布尔值与原型链键、上限 32）
        var anchors: [LessonAnchorSpec] = []
        var anchorSeen = Set<String>()
        if let rawAnchors = dict["anchors"] {
            var pairs: [(String?, Any?)] = []
            if let map = rawAnchors as? [String: Any] {
                for (k, v) in map.sorted(by: { $0.key < $1.key }) {
                    pairs.append((k, v))
                }
            } else if let list = rawAnchors as? [Any] {
                if list.count > LessonProtocolLimits.maxAnchorCount {
                    return .rejected(LessonStepRejection(
                        errorCode: .resourceLimitExceeded,
                        detail: "anchors 数量超过上限 \(LessonProtocolLimits.maxAnchorCount)",
                        failedField: "anchors",
                        excerpt: rawExcerpt
                    ))
                }
                for item in list {
                    if let d = item as? [String: Any] {
                        pairs.append((d["name"] as? String, d["point"] ?? d["at"] ?? d))
                    } else if let tuple = item as? [Any], let name = tuple.first as? String {
                        if tuple.count == 2 { pairs.append((name, tuple[1])) }
                        if tuple.count == 3 { pairs.append((name, [tuple[1], tuple[2]])) }
                    }
                }
            }
            for (nameOpt, posVal) in pairs {
                guard anchors.count < LessonProtocolLimits.maxAnchorCount else { break }
                guard let rawName = nameOpt else { continue }
                let name = LessonSafetyValidator.normalizedPointIdentifier(rawName)
                guard LessonSafetyValidator.isValidIdentifier(name, maxLength: 24),
                      let pt = extractBoardPoint(posVal) else {
                    continue
                }
                let canon = LessonSafetyValidator.canonicalPointName(name)
                if anchorSeen.insert(canon).inserted {
                    anchors.append(LessonAnchorSpec(name: name, point: pt))
                }
            }
        }

        // 3. 聚焦引用收集（兼容 focus / highlights / highlight）
        var focusSpecs: [LessonFocusSpec] = []
        let rawFocusValue = dict["focus"] ?? dict["highlights"] ?? dict["highlight"]
        if let rawFocusValue {
            let focusItems: [Any] = (rawFocusValue as? [Any]) ?? [rawFocusValue]
            for item in focusItems.prefix(LessonProtocolLimits.maxFocusCount) {
                if let spec = parseFocusSpec(item) {
                    focusSpecs.append(spec)
                }
            }
        }

        // 4. 动作数组解析与白名单校验（传统几何 ops 与 Sync-Beat IR syncActions 分轨协同解析）
        let rawActionContainer: Any? = isSyncBeatActionsArray
            ? (dict["ops"] ?? dict["draw"])
            : (dict["ops"] ?? dict["actions"] ?? dict["draw"])
        var syncActions: [LessonSyncBeatAction] = []
        var geometryActions: [Any] = []
        if isSyncBeatActionsArray, let rawSyncList = rawActionsArray {
            guard rawSyncList.count <= LessonProtocolLimits.maxExternalOpsPerStep else {
                return .rejected(LessonStepRejection(
                    errorCode: .resourceLimitExceeded, detail: "单步同步动作数超限", failedField: "actions", excerpt: rawExcerpt
                ))
            }
            for (aIdx, item) in rawSyncList.enumerated() {
                guard let aDict = item as? [String: Any],
                      let opRaw = (aDict["op"] as? String)?.lowercased(),
                      let primOp = LessonSyncPrimitiveOp(rawValue: opRaw),
                      !primOp.isCanvasManipulationTool else {
                    // 有同步标注不代表 actions 中每一项都是标注。其余项仍走几何白名单，
                    // 保留夹在激光笔、公式等动作之间的多边形、线段与画布变换。
                    geometryActions.append(item)
                    continue
                }
                let zoneRaw = (aDict["zone"] as? String)?.lowercased() ?? ""
                let zone = LessonCanvasZone(rawValue: zoneRaw) ?? (
                    (primOp == .writeFormulaTokens || primOp == .commitMilestone) ? .zoneDerivation : .zoneVisual
                )
                let colorRaw = ((aDict["color_role"] ?? aDict["colorRole"]) as? String)?.lowercased() ?? "default"
                let colorRole = LessonSemanticColorRole(rawValue: colorRaw) ?? .default
                let lineStyleRaw = ((aDict["line_style"] ?? aDict["lineStyle"]) as? String)?.lowercased()
                let lineStyle = lineStyleRaw.flatMap(LessonLineStyle.init(rawValue:))
                let ephemeral = LessonSafetyValidator.boolValue(aDict["ephemeral"])
                let durationMs = (aDict["duration_ms"] as? Int) ?? (aDict["durationMs"] as? Int) ?? 550
                let anchor = LessonSpeechAnchorParser.normalizedAnchorID(aDict["anchor"] as? String)
                let targetStr: String? = {
                    let t = LessonSafetyValidator.cleanedText(aDict["target"], limit: 120)
                    if !t.isEmpty { return t }
                    guard primOp == .drawSegment || primOp == .drawAuxLine else { return nil }
                    if let a = aDict["from"] as? String, let b = aDict["to"] as? String,
                       LessonSafetyValidator.isValidIdentifier(a), LessonSafetyValidator.isValidIdentifier(b) {
                        return "\(a)->\(b)"
                    }
                    if let a = extractBoardPoint(aDict["from"]), let b = extractBoardPoint(aDict["to"]) {
                        return "[\(a.x),\(a.y)]->[\(b.x),\(b.y)]"
                    }
                    return nil
                }()
                var contentText: String? = {
                    let s = LessonSafetyValidator.cleanedText(aDict["content"] ?? aDict["text"] ?? aDict["label"], limit: 120)
                    return s.isEmpty ? nil : s
                }()
                var contentTokens: [String] = []
                if let rawTokens = (aDict["tokens"] ?? aDict["content_tokens"] ?? aDict["contentTokens"]) as? [Any] {
                    contentTokens = rawTokens.compactMap { tok -> String? in
                        let s = LessonSafetyValidator.cleanedText(tok, limit: 64)
                        return s.isEmpty ? nil : s
                    }
                } else if primOp == .writeFormulaTokens, let ct = contentText, !ct.isEmpty {
                    contentTokens = [ct]
                }
                if contentText == nil && !contentTokens.isEmpty {
                    contentText = contentTokens.joined()
                }
                let resolved = LessonSymbolicTargetResolver.resolve(
                    target: targetStr,
                    op: primOp,
                    zone: zone,
                    actionIndex: aIdx,
                    anchors: anchors
                )
                let built = LessonSyncBeatAction(
                    anchor: anchor,
                    op: primOp,
                    zone: zone,
                    target: targetStr,
                    contentText: contentText,
                    contentTokens: contentTokens,
                    colorRole: colorRole,
                    lineStyle: lineStyle,
                    ephemeral: ephemeral,
                    durationMs: durationMs,
                    resolvedPoints: resolved.points,
                    resolvedRect: resolved.rect
                )
                syncActions.append(built)

                if zone == .zoneFormulaDock, let text = built.contentText, !text.isEmpty, formulaDockText == nil {
                    formulaDockText = text
                }
                if line.isEmpty && (primOp == .writeFormulaTokens || primOp == .commitMilestone),
                   let text = built.contentText, !text.isEmpty {
                    line = LessonSafetyValidator.cleanedText(text, limit: LessonProtocolLimits.maxLineLength)
                }
            }
        }
        var actionList: [Any]
        if let arr = rawActionContainer as? [Any] {
            if let firstStr = arr.first as? String, !firstStr.isEmpty {
                // 单条紧凑数组形式 `["line", "P", "Q"]`
                actionList = [arr]
            } else {
                actionList = arr
            }
        } else if let singleDict = rawActionContainer as? [String: Any] {
            actionList = [singleDict]
        } else if rawActionContainer == nil || rawActionContainer is NSNull {
            actionList = []
        } else {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "动作字段格式无效",
                failedField: "ops",
                excerpt: rawExcerpt
            ))
        }

        let primaryActionCount = actionList.count
        actionList.append(contentsOf: geometryActions)
        if actionList.count > LessonProtocolLimits.maxExternalOpsPerStep {
            return .rejected(LessonStepRejection(
                errorCode: .resourceLimitExceeded,
                detail: "单步动作数 \(actionList.count) 超过上限 \(LessonProtocolLimits.maxExternalOpsPerStep)",
                failedField: "ops",
                excerpt: rawExcerpt
            ))
        }

        let stepCues = (dict["cues"] as? [Any]) ?? []
        var ops: [LessonStepOperation] = []
        var skipped = 0
        var firstBlockingError: LessonStepRejection? = nil
        let allowedSet = Set(capabilities.allowedOps)

        for (index, item) in actionList.enumerated() {
            var localCue = index < stepCues.count ? LessonSafetyValidator.cleanedText(stepCues[index], limit: LessonProtocolLimits.maxCueLength) : ""
            var rawOp: Any = item
            if let wrapper = item as? [String: Any] {
                if let c = wrapper["cue"] ?? wrapper["when"] ?? wrapper["at"] {
                    let cleaned = LessonSafetyValidator.cleanedText(c, limit: LessonProtocolLimits.maxCueLength)
                    if !cleaned.isEmpty { localCue = cleaned }
                }
                if let typeStr = (wrapper["type"] as? String)?.lowercased(),
                   typeStr == "focus" || typeStr == "highlight" {
                    if let spec = parseFocusSpec(wrapper), focusSpecs.count < LessonProtocolLimits.maxFocusCount {
                        focusSpecs.append(spec)
                        continue
                    }
                }
                if let nestedOp = wrapper["op"] as? [Any] {
                    rawOp = nestedOp
                } else {
                    rawOp = wrapper
                }
            }

            // 兼容内联聚焦指令 `["focus", ...]` / `["highlight", ...]` -> 仅转为临时 focus，绝不生成永久画线
            if let arr = rawOp as? [Any], (2...3).contains(arr.count),
               let head = (arr[0] as? String)?.lowercased(),
               head == "focus" || head == "highlight" {
                var focusDict: [String: Any] = ["target": arr[1]]
                if arr.count == 3 {
                    focusDict["cue"] = arr[2]
                } else if !localCue.isEmpty {
                    focusDict["cue"] = localCue
                }
                if let spec = parseFocusSpec(focusDict), focusSpecs.count < LessonProtocolLimits.maxFocusCount {
                    focusSpecs.append(spec)
                    continue
                }
            }

            switch parseSingleOperation(rawOp, cue: localCue.isEmpty ? nil : localCue, allowedOps: allowedSet) {
            case .success(let operation):
                // 两个通道同时出现时，actions 中的清板应先于 ops 作图，而套索和变换
                // 需要等本拍新对象存在后执行。单通道维持原顺序。
                if primaryActionCount > 0, index >= primaryActionCount, operation.op.kind == .clearAI {
                    ops.insert(operation, at: 0)
                } else {
                    ops.append(operation)
                }
            case .failure(let rejection):
                skipped += 1
                if firstBlockingError == nil {
                    firstBlockingError = rejection
                }
            }
        }

        // 若单步显式仅给出了一个动作（例如 tool draw），且该唯一动作是非法/越权/越界/不支持，直接报告明确错误码
        if actionList.count == 1 && ops.isEmpty && skipped == 1 && focusSpecs.isEmpty,
           let blocking = firstBlockingError,
           dict["draw"] != nil || blocking.errorCode == .invalidPath || blocking.errorCode == .cyclicDependency || blocking.errorCode == .resourceLimitExceeded || blocking.errorCode == .unsupportedAction {
            // 若原 dict 是 JSONL 混有多条动作（actionList.count > 1），保留有效动作并记录 skipped；
            // 若是单动作 draw 或单条恶意/非法动作，直接拒绝该步以触发一次性纠错。
            if dict["draw"] != nil {
                return .rejected(blocking)
            }
        }

        // 检测本步内部 `let` 循环依赖
        if let cycleError = detectCyclicLetDependencies(in: ops) {
            return .rejected(cycleError)
        }

        // 备图是独立的静默请求，模型只返回题干、锚点和向量也可以成立。
        if isPhotoPreparation, problemText == nil, ops.isEmpty, anchors.isEmpty {
            return .rejected(LessonStepRejection(
                errorCode: .protocolViolation,
                detail: "备图缺少有效的题干、锚点和绘图动作",
                failedField: "problem_text",
                excerpt: rawExcerpt
            ))
        }
        var step = LessonStep(
            say: say,
            line: line,
            title: title,
            view: view,
            cue: cue,
            lineCue: lineCue,
            ops: ops,
            anchors: anchors,
            focus: focusSpecs,
            waitForStudent: waitForStudent,
            skippedOpCount: skipped,
            beatID: beatID,
            stage: stage,
            syncMode: syncMode,
            speechAnchors: speechAnchors,
            syncActions: syncActions,
            pauseAfterMs: pauseAfterMs,
            problemText: problemText,
            gradeLevel: gradeLevel,
            canvasTheme: canvasTheme,
            formulaDockText: formulaDockText
        )
        if let hasFigure = dict["has_figure"] ?? dict["hasFigure"], LessonSafetyValidator.isJSONBoolean(hasFigure) {
            step.hasFigure = hasFigure as? Bool
        }
        stripAnchorsShadowedBySymbolicConstructions(in: &step)
        return .validated(step)
    }

    /// 判断某点表达式是否为依托其他命名点的相对几何构造（如 `mid`/`foot`/`cross`/`along`/`perp`/`offset`），而非绝对坐标或自引用。
    static func isSymbolicConstruction(of pointName: String, expr: LessonPointExpr) -> Bool {
        if case .coordinate = expr { return false }
        let refs = expr.referencedNames.map(LessonSafetyValidator.canonicalPointName)
        guard !refs.isEmpty else { return false }
        let selfCanon = LessonSafetyValidator.canonicalPointName(pointName)
        return !refs.contains(selfCanon)
    }

    /// 收集本步中首次出现即以相对几何表达式（非绝对坐标、非自引用）定义的点名集合。
    static func symbolicallyDefinedPointCanons(in step: LessonStep) -> Set<String> {
        var referencedBeforeDefine = Set<String>()
        var constructed = Set<String>()
        for item in step.ops {
            switch item.op {
            case .define(let name, let expr), .point(let name, let expr, _, _, _):
                let canon = LessonSafetyValidator.canonicalPointName(name)
                if isSymbolicConstruction(of: name, expr: expr) && !referencedBeforeDefine.contains(canon) {
                    constructed.insert(canon)
                }
            default:
                break
            }
            referencedBeforeDefine.formUnion(item.op.referencedPointNames.map(LessonSafetyValidator.canonicalPointName))
        }
        return constructed
    }

    /// 同一拍先连线后声明端点时，只提前它实际依赖的声明。不同拍、清板和变换之间不借点。
    /// 有歧义或循环依赖时仍交给原有校验，不为缺点臆造坐标。
    static func orderPointDefinitions(in step: inout LessonStep, known: [String: LessonPoint]) {
        guard step.ops.count > 1, step.ops.count <= LessonProtocolLimits.maxExternalOpsPerStep else { return }
        let canonical = LessonSafetyValidator.canonicalPointName
        let fixed = Set(known.keys.map(canonical) + step.anchors.map { canonical($0.name) })
        var declarations: [String: Int] = [:]
        for (i, item) in step.ops.enumerated() {
            switch item.op {
            case .define(let name, let expr), .point(let name, let expr, _, _, _):
                let key = canonical(name)
                guard !fixed.contains(key) else { continue }
                if case .named(let ref) = expr, canonical(ref) == key { continue }
                guard declarations.updateValue(i, forKey: key) == nil else { return }
            case .line, .arrow, .poly, .chain, .circle, .arc, .rightAngle, .ring, .rect, .text, .path:
                continue
            default: return
            }
        }
        guard !declarations.isEmpty else { return }
        let ops = step.ops
        var order: [Int] = [], active = Set<Int>(), done = Set<Int>()
        func emit(_ i: Int) -> Bool {
            if done.contains(i) { return true }
            guard active.insert(i).inserted else { return false }
            for name in ops[i].op.referencedPointNames {
                if let j = declarations[canonical(name)], !emit(j) { return false }
            }
            active.remove(i)
            done.insert(i)
            order.append(i)
            return true
        }
        guard ops.indices.allSatisfy(emit), !order.elementsEqual(ops.indices) else { return }
        step.ops = order.map { ops[$0] }
        step.assignedVertices = []
    }

    /// 若同一步对同一非只读点既给了手估 `anchors` 坐标，又用相对点表达式（`let`/`point`）精确构造，剥离冗余锚点避免覆盖或校验冲突。
    @discardableResult
    static func stripAnchorsShadowedBySymbolicConstructions(
        in step: inout LessonStep,
        protectedCanons: Set<String> = []
    ) -> Bool {
        guard !step.anchors.isEmpty, !step.ops.isEmpty else { return false }
        let shadowed = symbolicallyDefinedPointCanons(in: step).subtracting(protectedCanons)
        guard !shadowed.isEmpty else { return false }
        let before = step.anchors.count
        step.anchors.removeAll { shadowed.contains(LessonSafetyValidator.canonicalPointName($0.name)) }
        return step.anchors.count != before
    }

    /// 结合当前场景校验步骤权限、只读保护、点存在性与依赖有效性（不污染当前画面）。
    public static func validateStepAgainstScene(
        _ step: LessonStep,
        knownPoints: [String: LessonPoint],
        readOnlyPointNames: Set<String>,
        existingObjects: [String: LessonObject],
        baseRevision: Int,
        expectedRevision: Int
    ) -> Result<[ActionReceipt], LessonStepRejection> {
        if baseRevision != expectedRevision {
            return .failure(LessonStepRejection(
                errorCode: .staleRevision,
                detail: "步骤基准场景版本 \(baseRevision) 已过期（当前 \(expectedRevision)）",
                failedField: "baseRevision"
            ))
        }

        var workingPoints = knownPoints
        let knownCanonNames = Set(knownPoints.keys.map(LessonSafetyValidator.canonicalPointName))
        let symbolicCanons = symbolicallyDefinedPointCanons(in: step)
        var stepOnlyAnchorCanons = Set<String>()
        var workingObjects = existingObjects
        var receipts: [ActionReceipt] = []

        // 应用本步新锚点（不得悄悄篡改已有只读点或确认点坐标）
        for anchor in step.anchors {
            let canon = LessonSafetyValidator.canonicalPointName(anchor.name)
            if let existing = workingPoints.first(where: { LessonSafetyValidator.canonicalPointName($0.key) == canon })?.value {
                if existing.distance(to: anchor.point) > 1.0 && readOnlyPointNames.contains(canon) {
                    return .failure(LessonStepRejection(
                        errorCode: .readOnlyObject,
                        detail: "禁止修改原题或用户已确认的点 \(anchor.name)",
                        failedField: "anchors.\(anchor.name)"
                    ))
                }
            } else {
                workingPoints[anchor.name] = anchor.point
                if !knownCanonNames.contains(canon) && !readOnlyPointNames.contains(canon) {
                    stepOnlyAnchorCanons.insert(canon)
                }
            }
        }

        for opItem in step.ops {
            // 若带 objectID，核查是否试图覆盖只读对象
            if let oid = opItem.objectID, let existing = workingObjects[oid], existing.origin.isReadOnlyForAI {
                return .failure(LessonStepRejection(
                    errorCode: .readOnlyObject,
                    detail: "图元 \(oid) 为只读对象（\(existing.origin.rawValue)），禁止 AI 覆盖",
                    failedField: "ops.id"
                ))
            }

            switch opItem.op {
            case .define(let name, let expr):
                let canon = LessonSafetyValidator.canonicalPointName(name)
                if readOnlyPointNames.contains(canon) {
                    return .failure(LessonStepRejection(
                        errorCode: .readOnlyObject,
                        detail: "点 \(name) 属于原题或用户手写，禁止重定义",
                        failedField: "let.\(name)"
                    ))
                }
                switch LessonPointEvaluator.evaluate(expr, points: workingPoints) {
                case .success(let pt):
                    workingPoints[name] = pt
                case .failure(let err):
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "let.\(name)"))
                }

            case .point(let name, let expr, _, _, _):
                let canon = LessonSafetyValidator.canonicalPointName(name)
                switch LessonPointEvaluator.evaluate(expr, points: workingPoints) {
                case .success(let pt):
                    if let existing = workingPoints.first(where: { LessonSafetyValidator.canonicalPointName($0.key) == canon })?.value,
                       existing.distance(to: pt) > 1.0 {
                        // 仅当本步新声明的临时锚点尚未被前置图元引用，且首次出现即为相对几何构造时，以构造表达式为准
                        if !(stepOnlyAnchorCanons.contains(canon) && symbolicCanons.contains(canon) && isSymbolicConstruction(of: name, expr: expr)) {
                            return .failure(LessonStepRejection(
                                errorCode: .readOnlyObject,
                                detail: "点 \(name) 已存在，禁止更改其坐标",
                                failedField: "point.\(name)"
                            ))
                        }
                    }
                    workingPoints[name] = pt
                    stepOnlyAnchorCanons.remove(canon)
                case .failure(let err):
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "point.\(name)"))
                }

            case .line(let a, let b, _, _), .arrow(let a, let b, _, _):
                if case .failure(let err) = LessonPointEvaluator.evaluate(a, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "from"))
                }
                if case .failure(let err) = LessonPointEvaluator.evaluate(b, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "to"))
                }

            case .poly(let exprs, _, _):
                var pts: [LessonPoint] = []
                for e in exprs {
                    switch LessonPointEvaluator.evaluate(e, points: workingPoints) {
                    case .success(let p): pts.append(p)
                    case .failure(let err):
                        return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "poly.points"))
                    }
                }
                // 校验非退化（至少面积 > 0）
                if pts.count >= 3 {
                    var area2 = 0.0
                    for idx in 0..<pts.count {
                        let p1 = pts[idx]
                        let p2 = pts[(idx + 1) % pts.count]
                        area2 += (p1.x - pts[0].x) * (p2.y - pts[0].y) - (p1.y - pts[0].y) * (p2.x - pts[0].x)
                    }
                    if abs(area2) < 1e-4 {
                        return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "多边形顶点共线或退化", failedField: "poly.points"))
                    }
                }

            case .chain(let exprs, _, _):
                for e in exprs {
                    if case .failure(let err) = LessonPointEvaluator.evaluate(e, points: workingPoints) {
                        return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "chain.points"))
                    }
                }

            case .circle(let center, let rad, _, _):
                guard case .success(let cPt) = LessonPointEvaluator.evaluate(center, points: workingPoints) else {
                    return .failure(LessonStepRejection(errorCode: .missingPoint, detail: "圆心未定义", failedField: "circle.center"))
                }
                switch rad {
                case .value(let r):
                    if !r.isFinite || r <= 1e-6 {
                        return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "圆半径必须为正", failedField: "circle.radius"))
                    }
                case .through(let pExpr):
                    switch LessonPointEvaluator.evaluate(pExpr, points: workingPoints) {
                    case .success(let p):
                        if cPt.distance(to: p) <= 1e-6 {
                            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "圆心与圆上点重合", failedField: "circle.radius"))
                        }
                    case .failure(let err):
                        return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "circle.radius"))
                    }
                }

            case .arc(let center, let r, let fromDeg, let toDeg, _, _):
                if case .failure(let err) = LessonPointEvaluator.evaluate(center, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "arc.center"))
                }
                let delta = toDeg - fromDeg
                if r <= 1e-6 || abs(delta) < 1e-6 || abs(delta) > 360 {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "圆弧参数无效", failedField: "arc"))
                }

            case .rightAngle(let pExpr, let oExpr, let qExpr, _, _):
                guard case .success(let p) = LessonPointEvaluator.evaluate(pExpr, points: workingPoints),
                      case .success(let o) = LessonPointEvaluator.evaluate(oExpr, points: workingPoints),
                      case .success(let q) = LessonPointEvaluator.evaluate(qExpr, points: workingPoints) else {
                    return .failure(LessonStepRejection(errorCode: .missingPoint, detail: "直角标记引用了未定义的点", failedField: "right"))
                }
                let d1 = o.distance(to: p)
                let d2 = o.distance(to: q)
                guard d1 > 1e-6, d2 > 1e-6 else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "直角顶点与射线端点重合", failedField: "right"))
                }
                let dot = ((p.x - o.x) / d1) * ((q.x - o.x) / d2) + ((p.y - o.y) / d1) * ((q.y - o.y) / d2)
                if abs(dot) > 1e-3 {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "指定的两条射线不垂直", failedField: "right"))
                }

            case .ring(let center, let rx, let ry, _, _):
                if case .failure(let err) = LessonPointEvaluator.evaluate(center, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "ring.center"))
                }
                if rx <= 0 || ry <= 0 {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "圈选半径必须为正", failedField: "ring"))
                }

            case .rect(let origin, let w, let h, _, _):
                if case .failure(let err) = LessonPointEvaluator.evaluate(origin, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "rect.origin"))
                }
                if w <= 0 || h <= 0 {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "矩形宽高必须为正", failedField: "rect"))
                }

            case .text(let at, _, _, _):
                if case .failure(let err) = LessonPointEvaluator.evaluate(at, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "text.position"))
                }

            case .path:
                break

            case .complete(let id):
                guard let target = workingObjects[id] else {
                    return .failure(LessonStepRejection(errorCode: .missingPoint, detail: "找不到待续画图元 \(id)", failedField: "complete.id"))
                }
                if target.origin.isReadOnlyForAI {
                    return .failure(LessonStepRejection(errorCode: .readOnlyObject, detail: "禁止对只读对象 \(id) 执行 complete", failedField: "complete.id"))
                }
                // 检查父点是否依然有效
                for parent in target.parents {
                    let canon = LessonSafetyValidator.canonicalPointName(parent)
                    let exists = workingPoints.keys.contains { LessonSafetyValidator.canonicalPointName($0) == canon }
                    if !exists {
                        return .failure(LessonStepRejection(errorCode: .missingPoint, detail: "续画对象 \(id) 的父点 \(parent) 已失效", failedField: "complete.id"))
                    }
                }

            case .erase(let id):
                guard let target = workingObjects[id] else {
                    return .failure(LessonStepRejection(errorCode: .missingPoint, detail: "找不到要擦除的图元 \(id)", failedField: "erase.id"))
                }
                if target.origin.isReadOnlyForAI {
                    return .failure(LessonStepRejection(errorCode: .readOnlyObject, detail: "对象 \(id) 属于原题/用户手写/已保留内容，禁止擦除", failedField: "erase.id"))
                }
                workingObjects.removeValue(forKey: id)

            case .eraseIDs(let ids):
                for id in ids {
                    if let target = workingObjects[id], target.origin.isReadOnlyForAI {
                        return .failure(LessonStepRejection(errorCode: .readOnlyObject, detail: "对象 \(id) 为只读内容，禁止擦除", failedField: "erase.ids"))
                    }
                    workingObjects.removeValue(forKey: id)
                }

            case .clearAI:
                let removable = workingObjects.values.filter { !$0.origin.isReadOnlyForAI }.map(\.objectID)
                for id in removable { workingObjects.removeValue(forKey: id) }
                workingPoints = workingPoints.filter { readOnlyPointNames.contains(LessonSafetyValidator.canonicalPointName($0.key)) }
                // anchors 声明的是本拍的新图。清除旧板后同拍 poly/line 仍可引用这些点。
                for anchor in step.anchors where !readOnlyPointNames.contains(LessonSafetyValidator.canonicalPointName(anchor.name)) {
                    workingPoints[anchor.name] = anchor.point
                }

            case .eraseGroup(let groupID):
                let removable = workingObjects.values.filter { !$0.origin.isReadOnlyForAI && $0.groupID == groupID }.map(\.objectID)
                for id in removable { workingObjects.removeValue(forKey: id) }

            case .eraseRegion:
                break

            case .lassoGroup(let groupID, let targetIDs, _):
                for id in targetIDs {
                    if var obj = workingObjects[id], !obj.origin.isReadOnlyForAI {
                        obj.groupID = groupID
                        workingObjects[id] = obj
                    }
                }

            case .translate(_, _, let dx, let dy):
                guard dx.isFinite && dy.isFinite && abs(dx) <= 1200 && abs(dy) <= 1200 else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "平移位移越界", failedField: "translate"))
                }

            case .rotate(_, _, let center, let angleDeg, _):
                guard angleDeg.isFinite && abs(angleDeg) <= 720 else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "旋转角度越界", failedField: "rotate.angleDeg"))
                }
                if case .failure(let err) = LessonPointEvaluator.evaluate(center, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "rotate.center"))
                }

            case .scale(_, _, let center, let factor, _):
                guard factor.isFinite && factor >= 0.1 && factor <= 5.0 else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "缩放倍率需在 0.1...5.0 之间", failedField: "scale.factor"))
                }
                if case .failure(let err) = LessonPointEvaluator.evaluate(center, points: workingPoints) {
                    return .failure(LessonStepRejection(errorCode: err.code, detail: err.detail, failedField: "scale.center"))
                }
            }

            receipts.append(ActionReceipt(
                opID: opItem.opID,
                objectID: opItem.objectID,
                baseRevision: baseRevision,
                status: .queued,
                visibleFraction: 0
            ))
        }

        return .success(receipts)
    }

    // MARK: - 内部解析辅助

    private static func extractBoardPoint(_ raw: Any?) -> LessonPoint? {
        if let arr = raw as? [Any], arr.count == 2,
           let x = LessonSafetyValidator.finiteDouble(arr[0]),
           let y = LessonSafetyValidator.finiteDouble(arr[1]) {
            let pt = LessonPoint(x: x, y: y)
            return LessonSafetyValidator.isBoardPoint(pt) ? pt : nil
        }
        if let dict = raw as? [String: Any],
           let x = LessonSafetyValidator.finiteDouble(dict["x"]),
           let y = LessonSafetyValidator.finiteDouble(dict["y"]) {
            let pt = LessonPoint(x: x, y: y)
            return LessonSafetyValidator.isBoardPoint(pt) ? pt : nil
        }
        return nil
    }

    private static func parsePointExpr(_ raw: Any?, depth: Int = 0) -> Result<LessonPointExpr, LessonStepRejection> {
        guard depth <= LessonProtocolLimits.maxPointExprDepth else {
            return .failure(LessonStepRejection(errorCode: .resourceLimitExceeded, detail: "点表达式嵌套超过最大深度 \(LessonProtocolLimits.maxPointExprDepth)", failedField: "pointExpr"))
        }
        guard let raw else {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "缺少点参数", failedField: "pointExpr"))
        }
        if let rawName = raw as? String {
            let name = LessonSafetyValidator.normalizedPointIdentifier(rawName)
            guard LessonSafetyValidator.isValidIdentifier(name) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "点名非法：\(rawName)", failedField: "pointExpr"))
            }
            return .success(.named(name))
        }
        if let dict = raw as? [String: Any],
           let x = LessonSafetyValidator.finiteDouble(dict["x"]),
           let y = LessonSafetyValidator.finiteDouble(dict["y"]) {
            return .success(.coordinate(LessonPoint(x: x, y: y)))
        }
        guard let arr = raw as? [Any], (2...5).contains(arr.count) else {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "点表达式格式无效", failedField: "pointExpr"))
        }
        if arr.count == 2,
           let x = LessonSafetyValidator.finiteDouble(arr[0]),
           let y = LessonSafetyValidator.finiteDouble(arr[1]) {
            return .success(.coordinate(LessonPoint(x: x, y: y)))
        }
        guard let kind = (arr[0] as? String)?.lowercased() else {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "无效的点表达式运算符", failedField: "pointExpr"))
        }
        switch kind {
        case "mid":
            guard arr.count == 3 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "mid 需要 2 个点参数", failedField: "mid"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).flatMap { a in
                parsePointExpr(arr[2], depth: depth + 1).map { b in .mid(a, b) }
            }
        case "foot":
            guard arr.count == 4 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "foot 需要 3 个点参数", failedField: "foot"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).flatMap { p in
                parsePointExpr(arr[2], depth: depth + 1).flatMap { a in
                    parsePointExpr(arr[3], depth: depth + 1).map { b in .foot(point: p, lineA: a, lineB: b) }
                }
            }
        case "cross":
            guard arr.count == 5 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "cross 需要 4 个点参数", failedField: "cross"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).flatMap { p1 in
                parsePointExpr(arr[2], depth: depth + 1).flatMap { p2 in
                    parsePointExpr(arr[3], depth: depth + 1).flatMap { p3 in
                        parsePointExpr(arr[4], depth: depth + 1).map { p4 in .cross(p1: p1, p2: p2, p3: p3, p4: p4) }
                    }
                }
            }
        case "offset":
            guard arr.count == 4,
                  let dx = LessonSafetyValidator.finiteDouble(arr[2]),
                  let dy = LessonSafetyValidator.finiteDouble(arr[3]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "offset 参数无效", failedField: "offset"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).map { p in .offset(p, dx: dx, dy: dy) }
        case "along":
            guard arr.count == 4, let t = LessonSafetyValidator.finiteDouble(arr[3]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "along 参数无效", failedField: "along"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).flatMap { a in
                parsePointExpr(arr[2], depth: depth + 1).map { b in .along(a, b, t: t) }
            }
        case "perp":
            guard arr.count == 4, let d = LessonSafetyValidator.finiteDouble(arr[3]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "perp 参数无效", failedField: "perp"))
            }
            return parsePointExpr(arr[1], depth: depth + 1).flatMap { a in
                parsePointExpr(arr[2], depth: depth + 1).map { b in .perp(a, b, distance: d) }
            }
        default:
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "未知点表达式：\(kind)", failedField: "pointExpr"))
        }
    }

    private static func parseColorAndDash(_ colorRaw: Any?, _ dashRaw: Any?) -> Result<(LessonColor?, Bool), LessonStepRejection> {
        var color: LessonColor? = nil
        var dashed = false

        if let cStr = colorRaw as? String, !cStr.isEmpty {
            if cStr.lowercased() == "dash" {
                dashed = true
            } else if cStr.lowercased() != "solid" {
                guard let parsed = LessonColor.parse(cStr) else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "非法颜色值：\(cStr)", failedField: "color"))
                }
                color = parsed
            }
        } else if colorRaw != nil && !(colorRaw is NSNull) {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "颜色字段类型无效", failedField: "color"))
        }

        if let dStr = dashRaw as? String, !dStr.isEmpty {
            let l = dStr.lowercased()
            if l == "dash" || l == "dashed" {
                dashed = true
            } else if l != "solid" {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "非法线型：\(dStr)", failedField: "dash"))
            }
        } else if let b = LessonSafetyValidator.boolValue(dashRaw) {
            dashed = b
        } else if dashRaw != nil && !(dashRaw is NSNull) {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "线型字段类型无效", failedField: "dash"))
        }

        return .success((color, dashed))
    }

    private static func parseSingleOperation(
        _ raw: Any,
        cue: String?,
        allowedOps: Set<LessonOpKind>
    ) -> Result<LessonStepOperation, LessonStepRejection> {
        if let dict = raw as? [String: Any] {
            return parseNamedActionDict(dict, cue: cue, allowedOps: allowedOps)
        }
        guard let arr = raw as? [Any], !arr.isEmpty, let head = (arr[0] as? String)?.lowercased() else {
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "动作格式无效", failedField: "ops"))
        }

        // 序列化体积保护
        if let encoded = try? JSONSerialization.data(withJSONObject: arr),
           encoded.count > LessonProtocolLimits.maxOpSerializedBytes {
            return .failure(LessonStepRejection(errorCode: .resourceLimitExceeded, detail: "单条动作体积超过限制", failedField: "ops"))
        }

        // 拒绝模型直接请求 clear（规范第 8.2 节）
        if head == "clear" {
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "模型无权执行 clear 清屏动作", failedField: "ops.clear"))
        }

        // 处理 id 包装：`["id", "aux_AD", innerOp]`
        if head == "id" {
            guard allowedOps.contains(.id) else {
                return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "当前端点未开放 id 动作", failedField: "ops.id"))
            }
            guard arr.count == 3,
                  let ident = arr[1] as? String,
                  LessonSafetyValidator.isValidIdentifier(ident),
                  let inner = arr[2] as? [Any],
                  let innerHead = (inner.first as? String)?.lowercased() else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "id 包装格式或图元编号无效", failedField: "ops.id"))
            }
            // 规范 8.3：id 包装禁止再套 id、erase、clear、complete
            if ["id", "erase", "clear", "complete"].contains(innerHead) {
                return .failure(LessonStepRejection(errorCode: .protocolViolation, detail: "id 包装禁止嵌套 \(innerHead)", failedField: "ops.id"))
            }
            return parseArrayOperation(inner, objectID: ident, cue: cue, allowedOps: allowedOps)
        }

        return parseArrayOperation(arr, objectID: nil, cue: cue, allowedOps: allowedOps)
    }

    private static func parseNamedActionDict(
        _ dict: [String: Any],
        cue: String?,
        allowedOps: Set<LessonOpKind>
    ) -> Result<LessonStepOperation, LessonStepRejection> {
        let rawKind = LessonSafetyValidator.cleanedText(dict["type"] ?? dict["op"] ?? dict["kind"], limit: 16).lowercased()
        let identRaw = dict["id"] as? String
        if let identRaw, !identRaw.isEmpty, !LessonSafetyValidator.isValidIdentifier(identRaw) {
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "非法图元编号：\(identRaw)", failedField: "draw.id"))
        }
        let objectID = (identRaw?.isEmpty == false) ? identRaw : nil
        let colorVal = dict["color"]
        let dashVal = dict["dash"]
        let posVal: Any? = dict["position"] ?? dict["point"] ?? dict["at"] ?? ((dict["x"] != nil && dict["y"] != nil) ? dict : nil)
        let centerVal = dict["center"] ?? posVal
        let transformTarget = dict["group"] ?? dict["groupID"] ?? dict["targets"] ?? dict["ids"] ?? dict["target"] ?? dict["id"]

        switch rawKind {
        case "line", "arrow":
            var arr: [Any] = [rawKind, dict["from"] ?? dict["start"] ?? NSNull(), dict["to"] ?? dict["end"] ?? NSNull()]
            if let colorVal { arr.append(colorVal) } else if dashVal != nil { arr.append(NSNull()) }
            if let dashVal { arr.append(dashVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "polygon", "poly", "triangle", "chain":
            let opKind = (rawKind == "chain") ? "chain" : "poly"
            let verts = dict["points"] ?? dict["vertices"] ?? NSNull()
            var arr: [Any] = [opKind, verts]
            if let colorVal { arr.append(colorVal) } else if dashVal != nil { arr.append(NSNull()) }
            if let dashVal { arr.append(dashVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "point":
            var arr: [Any] = ["point", dict["name"] ?? dict["label"] ?? NSNull(), posVal ?? NSNull()]
            if let colorVal { arr.append(colorVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "text":
            var arr: [Any] = ["text", posVal ?? NSNull(), dict["text"] ?? NSNull()]
            if let colorVal { arr.append(colorVal) } else if dict["size"] != nil { arr.append(NSNull()) }
            if let sizeVal = dict["size"] { arr.append(sizeVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "circle":
            var arr: [Any] = ["circle", centerVal ?? NSNull(), dict["radius"] ?? dict["r"] ?? NSNull()]
            if let colorVal { arr.append(colorVal) } else if dashVal != nil { arr.append(NSNull()) }
            if let dashVal { arr.append(dashVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "ring":
            var arr: [Any] = ["ring", centerVal ?? NSNull(), dict["rx"] ?? NSNull(), dict["ry"] ?? NSNull()]
            if let colorVal { arr.append(colorVal) } else if dashVal != nil { arr.append(NSNull()) }
            if let dashVal { arr.append(dashVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "rect":
            var arr: [Any] = ["rect", posVal ?? NSNull(), dict["width"] ?? NSNull(), dict["height"] ?? NSNull()]
            if let colorVal { arr.append(colorVal) } else if dashVal != nil { arr.append(NSNull()) }
            if let dashVal { arr.append(dashVal) }
            return parseArrayOperation(arr, objectID: objectID, cue: cue, allowedOps: allowedOps)

        case "erase":
            if let ids = dict["ids"] as? [Any] {
                return parseArrayOperation(["erase", ids], objectID: nil, cue: cue, allowedOps: allowedOps)
            }
            return parseArrayOperation(["erase", dict["id"] ?? NSNull()], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "clear_ai", "clear_board":
            return parseArrayOperation(["clear_ai"], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "erase_group":
            return parseArrayOperation(["erase_group", dict["group"] ?? dict["groupID"] ?? dict["id"] ?? NSNull()], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "erase_region":
            let rectVal = dict["rect"] ?? [dict["x"] ?? NSNull(), dict["y"] ?? NSNull(), dict["width"] ?? dict["w"] ?? NSNull(), dict["height"] ?? dict["h"] ?? NSNull()]
            return parseArrayOperation(["erase_region", rectVal], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "lasso_group":
            let grp = dict["group"] ?? dict["groupID"] ?? dict["id"] ?? "g1"
            var arr: [Any] = ["lasso_group", grp]
            if let targets = dict["targets"] ?? dict["ids"] { arr.append(targets) }
            if let rect = dict["rect"] { arr.append(rect) }
            return parseArrayOperation(arr, objectID: nil, cue: cue, allowedOps: allowedOps)

        case "translate":
            let dx = dict["dx"] ?? 0.0
            let dy = dict["dy"] ?? 0.0
            return parseArrayOperation(["translate", transformTarget ?? NSNull(), dx, dy], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "rotate":
            let center = dict["center"] ?? [275.0, 274.0]
            let angle = dict["angleDeg"] ?? dict["angle_deg"] ?? dict["angle"] ?? NSNull()
            let copy = dict["copy"] ?? false
            return parseArrayOperation(["rotate", transformTarget ?? NSNull(), center, angle, copy], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "scale":
            let center = dict["center"] ?? [275.0, 274.0]
            let factor = dict["factor"] ?? dict["scaleFactor"] ?? dict["scale_factor"] ?? NSNull()
            let copy = dict["copy"] ?? false
            return parseArrayOperation(["scale", transformTarget ?? NSNull(), center, factor, copy], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "complete":
            return parseArrayOperation(["complete", dict["id"] ?? NSNull()], objectID: nil, cue: cue, allowedOps: allowedOps)

        case "clear":
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "模型无权执行 clear 清屏动作", failedField: "draw.type"))

        default:
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "不支持的绘图动作类型：\(rawKind)", failedField: "draw.type"))
        }
    }

    private static func parseArrayOperation(
        _ arr: [Any],
        objectID: String?,
        cue: String?,
        allowedOps: Set<LessonOpKind>
    ) -> Result<LessonStepOperation, LessonStepRejection> {
        guard let rawHead = (arr.first as? String)?.lowercased() else {
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "未知绘图动作：\(arr.first ?? "nil")", failedField: "ops"))
        }
        let head: String
        switch rawHead {
        case "clear_board": head = "clear_ai"
        case "polygon", "triangle": head = "poly"
        default: head = rawHead
        }
        guard let opKind = LessonOpKind(rawValue: head) else {
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "未知绘图动作：\(arr.first ?? "nil")", failedField: "ops"))
        }
        guard allowedOps.contains(opKind) else {
            return .failure(LessonStepRejection(errorCode: .unsupportedAction, detail: "动作 \(opKind.rawValue) 未在当前端点白名单中开放", failedField: "ops.\(opKind.rawValue)"))
        }

        if [.translate, .rotate, .scale].contains(opKind), arr.count > 1 {
            let target = extractGroupOrTargetIDs(arr[1])
            guard target.groupID != nil || !target.targetIDs.isEmpty else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "变换必须指定目标图元或组，不能将无效目标当作全选", failedField: "\(head).target"))
            }
        }

        switch opKind {
        case .let:
            guard arr.count == 3, let rawName = arr[1] as? String else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "let 参数无效或点名非法", failedField: "let"))
            }
            let name = LessonSafetyValidator.normalizedPointIdentifier(rawName)
            guard LessonSafetyValidator.isValidIdentifier(name) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "let 参数无效或点名非法", failedField: "let"))
            }
            return parsePointExpr(arr[2]).map { expr in
                LessonStepOperation(objectID: objectID, cue: cue, op: .define(name: name, expr: expr))
            }

        case .point:
            guard (3...6).contains(arr.count),
                  let rawName = arr[1] as? String else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "point 缺少合法点名或位置", failedField: "point"))
            }
            let name = LessonSafetyValidator.normalizedPointIdentifier(rawName)
            guard LessonSafetyValidator.isValidIdentifier(name) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "point 缺少合法点名或位置", failedField: "point"))
            }
            let colorRes = parseColorAndDash(arr.count > 3 ? arr[3] : nil, nil)
            guard case .success(let (color, _)) = colorRes else {
                if case .failure(let err) = colorRes { return .failure(err) }
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "point 颜色无效", failedField: "point.color"))
            }
            let dx = arr.count > 4 ? LessonSafetyValidator.finiteDouble(arr[4]) : nil
            let dy = arr.count > 5 ? LessonSafetyValidator.finiteDouble(arr[5]) : nil
            if (arr.count > 4 && !(arr[4] is NSNull) && dx == nil) || (arr.count > 5 && !(arr[5] is NSNull) && dy == nil) {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "point 偏移参数非法", failedField: "point"))
            }
            return parsePointExpr(arr[2]).map { expr in
                LessonStepOperation(objectID: objectID, cue: cue, op: .point(name: name, at: expr, color: color, dx: dx, dy: dy))
            }

        case .line, .arrow:
            guard (3...5).contains(arr.count) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "\(opKind.rawValue) 需要起止两点", failedField: opKind.rawValue))
            }
            return parsePointExpr(arr[1]).flatMap { a in
                parsePointExpr(arr[2]).flatMap { b in
                    parseColorAndDash(arr.count > 3 ? arr[3] : nil, arr.count > 4 ? arr[4] : nil).map { (color, dashed) in
                        let op: LessonDrawOp = (opKind == .line)
                            ? .line(from: a, to: b, color: color, dashed: dashed)
                            : .arrow(from: a, to: b, color: color, dashed: dashed)
                        return LessonStepOperation(objectID: objectID, cue: cue, op: op)
                    }
                }
            }

        case .poly, .chain:
            guard (2...4).contains(arr.count), let rawVerts = arr[1] as? [Any] else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "\(opKind.rawValue) 缺少顶点数组", failedField: opKind.rawValue))
            }
            let minV = (opKind == .poly) ? LessonProtocolLimits.minPolygonVertices : LessonProtocolLimits.minChainVertices
            let maxV = (opKind == .poly) ? LessonProtocolLimits.maxPolygonVertices : LessonProtocolLimits.maxChainVertices
            guard rawVerts.count >= minV, rawVerts.count <= maxV else {
                return .failure(LessonStepRejection(
                    errorCode: .resourceLimitExceeded,
                    detail: "\(opKind.rawValue) 顶点数 \(rawVerts.count) 不在合法范围 \(minV)...\(maxV) 内",
                    failedField: "\(opKind.rawValue).points"
                ))
            }
            var parsedVerts: [LessonPointExpr] = []
            parsedVerts.reserveCapacity(rawVerts.count)
            for item in rawVerts {
                switch parsePointExpr(item) {
                case .success(let expr): parsedVerts.append(expr)
                case .failure(let err): return .failure(err)
                }
            }
            return parseColorAndDash(arr.count > 2 ? arr[2] : nil, arr.count > 3 ? arr[3] : nil).map { (color, dashed) in
                let op: LessonDrawOp = (opKind == .poly)
                    ? .poly(points: parsedVerts, color: color, dashed: dashed)
                    : .chain(points: parsedVerts, color: color, dashed: dashed)
                return LessonStepOperation(objectID: objectID, cue: cue, op: op)
            }

        case .circle:
            guard (3...5).contains(arr.count) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "circle 需要圆心与半径或圆上点", failedField: "circle"))
            }
            return parsePointExpr(arr[1]).flatMap { center in
                let radiusRes: Result<LessonCircleRadius, LessonStepRejection>
                if let r = LessonSafetyValidator.positiveDouble(arr[2]) {
                    radiusRes = .success(.value(r))
                } else if LessonSafetyValidator.finiteDouble(arr[2]) != nil {
                    radiusRes = .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "圆半径必须为有限正数", failedField: "circle.radius"))
                } else {
                    radiusRes = parsePointExpr(arr[2]).map { .through($0) }
                }
                return radiusRes.flatMap { rad in
                    parseColorAndDash(arr.count > 3 ? arr[3] : nil, arr.count > 4 ? arr[4] : nil).map { (color, dashed) in
                        LessonStepOperation(objectID: objectID, cue: cue, op: .circle(center: center, radius: rad, color: color, dashed: dashed))
                    }
                }
            }

        case .arc:
            guard (5...7).contains(arr.count),
                  let r = LessonSafetyValidator.positiveDouble(arr[2]),
                  let startDeg = LessonSafetyValidator.finiteDouble(arr[3]),
                  let endDeg = LessonSafetyValidator.finiteDouble(arr[4]),
                  abs(endDeg - startDeg) > 1e-6,
                  abs(endDeg - startDeg) <= 360 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "arc 半径或角度范围无效", failedField: "arc"))
            }
            return parsePointExpr(arr[1]).flatMap { center in
                parseColorAndDash(arr.count > 5 ? arr[5] : nil, arr.count > 6 ? arr[6] : nil).map { (color, dashed) in
                    LessonStepOperation(objectID: objectID, cue: cue, op: .arc(center: center, radius: r, startDeg: startDeg, endDeg: endDeg, color: color, dashed: dashed))
                }
            }

        case .right:
            guard (4...6).contains(arr.count) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "right 需要三点定义直角", failedField: "right"))
            }
            let size: Double?
            if arr.count > 5, !(arr[5] is NSNull) {
                guard let s = LessonSafetyValidator.positiveDouble(arr[5], max: 128) else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "right 尺寸无效", failedField: "right.size"))
                }
                size = s
            } else {
                size = nil
            }
            return parsePointExpr(arr[1]).flatMap { p in
                parsePointExpr(arr[2]).flatMap { o in
                    parsePointExpr(arr[3]).flatMap { q in
                        parseColorAndDash(arr.count > 4 ? arr[4] : nil, nil).map { (color, _) in
                            LessonStepOperation(objectID: objectID, cue: cue, op: .rightAngle(p: p, vertex: o, q: q, color: color, size: size))
                        }
                    }
                }
            }

        case .ring:
            guard (4...6).contains(arr.count),
                  let rx = LessonSafetyValidator.positiveDouble(arr[2]),
                  let ry = LessonSafetyValidator.positiveDouble(arr[3]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "ring 半径参数必须为正数", failedField: "ring"))
            }
            return parsePointExpr(arr[1]).flatMap { center in
                parseColorAndDash(arr.count > 4 ? arr[4] : nil, arr.count > 5 ? arr[5] : nil).map { (color, dashed) in
                    LessonStepOperation(objectID: objectID, cue: cue, op: .ring(center: center, rx: rx, ry: ry, color: color, dashed: dashed))
                }
            }

        case .rect:
            guard (4...6).contains(arr.count),
                  let w = LessonSafetyValidator.positiveDouble(arr[2]),
                  let h = LessonSafetyValidator.positiveDouble(arr[3]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "rect 宽高必须为正数", failedField: "rect"))
            }
            return parsePointExpr(arr[1]).flatMap { origin in
                parseColorAndDash(arr.count > 4 ? arr[4] : nil, arr.count > 5 ? arr[5] : nil).map { (color, dashed) in
                    LessonStepOperation(objectID: objectID, cue: cue, op: .rect(origin: origin, width: w, height: h, color: color, dashed: dashed))
                }
            }

        case .text:
            guard (3...5).contains(arr.count),
                  let text = arr[2] as? String,
                  LessonSafetyValidator.isValidLabelText(text) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "text 标签为空、过长或含非法字符", failedField: "text"))
            }
            let size: Double?
            if arr.count > 4, !(arr[4] is NSNull) {
                guard let s = LessonSafetyValidator.finiteDouble(arr[4]), s >= 8, s <= 56 else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "text 字号须在 8...56 之间", failedField: "text.size"))
                }
                size = s
            } else {
                size = nil
            }
            return parsePointExpr(arr[1]).flatMap { at in
                parseColorAndDash(arr.count > 3 ? arr[3] : nil, nil).map { (color, _) in
                    LessonStepOperation(objectID: objectID, cue: cue, op: .text(at: at, text: text, color: color, size: size))
                }
            }

        case .path:
            guard (2...4).contains(arr.count), let rawPath = arr[1] as? String else {
                return .failure(LessonStepRejection(errorCode: .invalidPath, detail: "path 缺少有效路径字符串", failedField: "path"))
            }
            switch LessonPathSanitizer.parseAndRebuild(rawPath) {
            case .failure(let err):
                return .failure(LessonStepRejection(errorCode: err, detail: "path 包含非法命令、脚本、URL 或超出上限", failedField: "path"))
            case .success(let sanitized):
                return parseColorAndDash(arr.count > 2 ? arr[2] : nil, arr.count > 3 ? arr[3] : nil).map { (color, dashed) in
                    LessonStepOperation(
                        objectID: objectID,
                        cue: cue,
                        op: .path(
                            commands: sanitized.commands,
                            canonicalData: sanitized.canonicalData,
                            closedPolygon: sanitized.closedPolygon,
                            color: color,
                            dashed: dashed
                        )
                    )
                }
            }

        case .complete:
            guard arr.count == 2,
                  let targetID = arr[1] as? String,
                  LessonSafetyValidator.isValidIdentifier(targetID) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "complete 缺少合法图元编号", failedField: "complete.id"))
            }
            return .success(LessonStepOperation(objectID: targetID, cue: cue, op: .complete(id: targetID)))

        case .erase:
            guard arr.count == 2 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "erase 参数数量无效", failedField: "erase"))
            }
            if let targetID = arr[1] as? String, LessonSafetyValidator.isValidIdentifier(targetID) {
                return .success(LessonStepOperation(objectID: targetID, cue: cue, op: .erase(id: targetID)))
            }
            if let rawIDs = arr[1] as? [Any] {
                let ids = rawIDs.compactMap { $0 as? String }.filter { LessonSafetyValidator.isValidIdentifier($0) }
                guard !ids.isEmpty else {
                    return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "erase 列表缺少合法图元编号", failedField: "erase.ids"))
                }
                return .success(LessonStepOperation(objectID: nil, cue: cue, op: .eraseIDs(ids: Array(ids.prefix(32)))))
            }
            return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "erase 缺少合法图元编号", failedField: "erase.id"))

        case .clearAI:
            return .success(LessonStepOperation(objectID: nil, cue: cue, op: .clearAI))

        case .eraseGroup:
            guard arr.count == 2, let grp = arr[1] as? String, LessonSafetyValidator.isValidIdentifier(grp) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "erase_group 缺少合法组名", failedField: "erase_group"))
            }
            return .success(LessonStepOperation(objectID: nil, cue: cue, op: .eraseGroup(groupID: grp)))

        case .eraseRegion:
            guard arr.count >= 2, let rect = extractRect(arr[1]) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "erase_region 需要合法矩形 [x,y,w,h]", failedField: "erase_region"))
            }
            return .success(LessonStepOperation(objectID: nil, cue: cue, op: .eraseRegion(rect: rect)))

        case .lassoGroup:
            guard arr.count >= 2, let grp = arr[1] as? String, LessonSafetyValidator.isValidIdentifier(grp) else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "lasso_group 缺少合法组名", failedField: "lasso_group"))
            }
            var targetIDs: [String] = []
            var rect: LessonRect? = nil
            for extra in arr.dropFirst(2) {
                if let r = extractRect(extra) {
                    rect = r
                } else if let list = extra as? [Any] {
                    let ids = list.compactMap { $0 as? String }.filter { LessonSafetyValidator.isValidIdentifier($0) }
                    targetIDs.append(contentsOf: ids)
                } else if let single = extra as? String, LessonSafetyValidator.isValidIdentifier(single) {
                    targetIDs.append(single)
                }
            }
            return .success(LessonStepOperation(objectID: nil, cue: cue, op: .lassoGroup(groupID: grp, targetIDs: Array(targetIDs.prefix(32)), rect: rect)))

        case .translate:
            guard arr.count == 4,
                  let dx = LessonSafetyValidator.finiteDouble(arr[2]),
                  let dy = LessonSafetyValidator.finiteDouble(arr[3]),
                  abs(dx) <= 1200, abs(dy) <= 1200 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "translate 需要目标组/ID 及有效位移 dx, dy", failedField: "translate"))
            }
            let (grp, ids) = extractGroupOrTargetIDs(arr[1])
            return .success(LessonStepOperation(objectID: nil, cue: cue, op: .translate(groupID: grp, targetIDs: ids, dx: dx, dy: dy)))

        case .rotate:
            guard (4...5).contains(arr.count),
                  let angleDeg = LessonSafetyValidator.finiteDouble(arr[3]),
                  abs(angleDeg) <= 720 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "rotate 需要目标、旋转中心和合法角度", failedField: "rotate"))
            }
            let (grp, ids) = extractGroupOrTargetIDs(arr[1])
            let copy = (arr.count >= 5 ? LessonSafetyValidator.boolValue(arr[4]) : nil) ?? false
            return parsePointExpr(arr[2]).map { centerExpr in
                LessonStepOperation(objectID: nil, cue: cue, op: .rotate(groupID: grp, targetIDs: ids, center: centerExpr, angleDeg: angleDeg, copy: copy))
            }

        case .scale:
            guard (4...5).contains(arr.count),
                  let factor = LessonSafetyValidator.finiteDouble(arr[3]),
                  factor >= 0.1, factor <= 5.0 else {
                return .failure(LessonStepRejection(errorCode: .invalidGeometry, detail: "scale 需要目标、缩放中心和 0.1...5.0 倍率", failedField: "scale"))
            }
            let (grp, ids) = extractGroupOrTargetIDs(arr[1])
            let copy = (arr.count >= 5 ? LessonSafetyValidator.boolValue(arr[4]) : nil) ?? false
            return parsePointExpr(arr[2]).map { centerExpr in
                LessonStepOperation(objectID: nil, cue: cue, op: .scale(groupID: grp, targetIDs: ids, center: centerExpr, factor: factor, copy: copy))
            }

        case .id:
            return .failure(LessonStepRejection(errorCode: .protocolViolation, detail: "id 包装不可嵌套", failedField: "ops.id"))
        }
    }

    private static func extractRect(_ raw: Any?) -> LessonRect? {
        if let arr = raw as? [Any], arr.count == 4,
           let x = LessonSafetyValidator.finiteDouble(arr[0]),
           let y = LessonSafetyValidator.finiteDouble(arr[1]),
           let w = LessonSafetyValidator.positiveDouble(arr[2], max: 2048),
           let h = LessonSafetyValidator.positiveDouble(arr[3], max: 2048) {
            return LessonRect(x: x, y: y, width: w, height: h)
        }
        if let dict = raw as? [String: Any],
           let x = LessonSafetyValidator.finiteDouble(dict["x"]),
           let y = LessonSafetyValidator.finiteDouble(dict["y"]),
           let w = LessonSafetyValidator.positiveDouble(dict["width"] ?? dict["w"], max: 2048),
           let h = LessonSafetyValidator.positiveDouble(dict["height"] ?? dict["h"], max: 2048) {
            return LessonRect(x: x, y: y, width: w, height: h)
        }
        return nil
    }

    private static func extractGroupOrTargetIDs(_ raw: Any?) -> (groupID: String?, targetIDs: [String]) {
        if let str = raw as? String, LessonSafetyValidator.isValidIdentifier(str) {
            return (str, [])
        }
        if let list = raw as? [Any] {
            let ids = list.compactMap { $0 as? String }.filter { LessonSafetyValidator.isValidIdentifier($0) }
            return (nil, Array(ids.prefix(32)))
        }
        return (nil, [])
    }

    private static func parseFocusSpec(_ raw: Any) -> LessonFocusSpec? {
        if let str = raw as? String {
            let cleaned = LessonSafetyValidator.cleanedText(str, limit: LessonProtocolLimits.maxLineLength)
            return cleaned.isEmpty ? nil : LessonFocusSpec(target: cleaned)
        }
        guard let dict = raw as? [String: Any] else { return nil }
        let targetRaw = LessonSafetyValidator.cleanedText(
            dict["target"] ?? dict["ref"] ?? dict["label"] ?? dict["name"],
            limit: LessonProtocolLimits.maxLineLength
        )
        let cueRaw = LessonSafetyValidator.cleanedText(dict["cue"] ?? dict["when"], limit: LessonProtocolLimits.maxCueLength)
        let idRaw = LessonSafetyValidator.cleanedText(dict["id"], limit: LessonProtocolLimits.maxIdentifierLength)
        let typeRaw = LessonSafetyValidator.cleanedText(dict["type"] ?? dict["kind"], limit: 24).lowercased()

        let kindMap: [String: LessonReferenceKind] = [
            "point": .point, "vertex": .point,
            "segment": .segment, "line": .segment, "side": .segment,
            "angle": .angle,
            "polygon": .polygon, "poly": .polygon, "triangle": .polygon, "quadrilateral": .polygon,
            "chain": .chain,
            "circle": .circle, "arc": .arc, "sector": .sector,
            "rect": .rect, "ring": .ring, "object": .object, "path": .object
        ]

        var pts: [LessonPointExpr]? = nil
        if let rawPts = dict["points"] as? [Any], (1...12).contains(rawPts.count) {
            var parsed: [LessonPointExpr] = []
            for p in rawPts {
                if case .success(let expr) = parsePointExpr(p) {
                    parsed.append(expr)
                }
            }
            if parsed.count == rawPts.count {
                pts = parsed
            }
        }

        let target: String? = targetRaw.isEmpty ? nil : targetRaw
        let cue: String? = cueRaw.isEmpty ? nil : cueRaw
        let objectID: String? = (!idRaw.isEmpty && LessonSafetyValidator.isValidIdentifier(idRaw)) ? idRaw : nil
        guard target != nil || objectID != nil || pts != nil else { return nil }

        return LessonFocusSpec(
            target: target,
            cue: cue,
            objectID: objectID,
            kind: kindMap[typeRaw],
            points: pts,
            radius: LessonSafetyValidator.positiveDouble(dict["radius"], max: 2048),
            rx: LessonSafetyValidator.positiveDouble(dict["rx"], max: 2048),
            ry: LessonSafetyValidator.positiveDouble(dict["ry"], max: 2048),
            width: LessonSafetyValidator.positiveDouble(dict["width"], max: 2048),
            height: LessonSafetyValidator.positiveDouble(dict["height"], max: 2048),
            fromDeg: LessonSafetyValidator.finiteDouble(dict["from"]),
            toDeg: LessonSafetyValidator.finiteDouble(dict["to"])
        )
    }

    private static func detectCyclicLetDependencies(in ops: [LessonStepOperation]) -> LessonStepRejection? {
        var deps: [String: Set<String>] = [:]
        for item in ops {
            if case .define(let name, let expr) = item.op {
                let canon = LessonSafetyValidator.canonicalPointName(name)
                let refs = Set(expr.referencedNames.map(LessonSafetyValidator.canonicalPointName))
                if refs.contains(canon) {
                    return LessonStepRejection(errorCode: .cyclicDependency, detail: "点 \(name) 存在自引用循环依赖", failedField: "let.\(name)")
                }
                deps[canon, default: []].formUnion(refs)
            }
        }
        var visiting = Set<String>()
        var visited = Set<String>()
        func dfs(_ node: String) -> Bool {
            if visiting.contains(node) { return true }
            if visited.contains(node) { return false }
            visiting.insert(node)
            for next in deps[node] ?? [] {
                if dfs(next) { return true }
            }
            visiting.remove(node)
            visited.insert(node)
            return false
        }
        for key in deps.keys where dfs(key) {
            return LessonStepRejection(errorCode: .cyclicDependency, detail: "点定义存在循环依赖", failedField: "ops.let")
        }
        return nil
    }
}

// MARK: - 增量流式解码器（支持分裂 UTF-8、跨包 JSONL、工具缓冲、思考过滤与 speechPreview）

public enum LessonDecodeEvent: Equatable, Sendable {
    /// 实时字符级流式口语文本增量（JSON 尚未闭合时即逐字吐出，已剥离 `[#a1]` 锚点，彻底消除干等白屏）。
    case streamingSpeechDelta(index: Int, partialSay: String)
    /// 仅当 `say` 字符串完整闭合且稳定时发出的本机预热事件（绝不触发播音或改图）。
    case speechPreview(index: Int, say: String)
    /// 经归一化与白名单校验通过的完整步骤。
    case stepValidated(index: Int, step: LessonStep)
    /// 未通过协议或安全校验的步骤/动作。
    case stepRejected(index: Int, rejection: LessonStepRejection)
}

/// 逐字节安全缓冲 UTF-8（正确拼接跨分包的多字节中文字符，绝不乱码）。
public struct IncrementalUTF8Decoder: Sendable {
    private var pendingBytes: [UInt8] = []

    public init() {}

    public mutating func decode(_ chunk: Data, final: Bool = false) -> String {
        guard !chunk.isEmpty || (final && !pendingBytes.isEmpty) else { return "" }
        pendingBytes.append(contentsOf: chunk)
        if final {
            let text = String(decoding: pendingBytes, as: UTF8.self)
            pendingBytes.removeAll(keepingCapacity: false)
            return text
        }
        // 查找尾部可能不完整的 UTF-8 多字节序列起始位置（最多尾部 3 字节）
        let count = pendingBytes.count
        var validEnd = count
        let scanStart = max(0, count - 4)
        var i = count - 1
        while i >= scanStart {
            let b = pendingBytes[i]
            if b & 0x80 == 0 {
                // ASCII 字节完整结束
                break
            } else if b & 0xC0 == 0xC0 {
                // 多字节起始字节，计算期望长度
                let expected: Int
                if b & 0xE0 == 0xC0 { expected = 2 }
                else if b & 0xF0 == 0xE0 { expected = 3 }
                else if b & 0xF8 == 0xF0 { expected = 4 }
                else { expected = 1 }
                if count - i < expected {
                    validEnd = i
                }
                break
            }
            i -= 1
        }
        guard validEnd > 0 else { return "" }
        let ready = Array(pendingBytes[0..<validEnd])
        let text = String(decoding: ready, as: UTF8.self)
        pendingBytes.removeFirst(validEnd)
        return text
    }

    public mutating func reset() {
        pendingBytes.removeAll(keepingCapacity: false)
    }
}

/// 统一流式步骤解码器（同时承载 JSONL 文本流、分裂 UTF-8、工具调用分片和整段纯文本回退）。
public struct LessonStreamDecoder: Sendable {
    private let capabilities: LessonProviderCapabilities
    private let isPhotoPreparation: Bool
    private var utf8 = IncrementalUTF8Decoder()
    private var buffer: String = ""
    private var inThinkBlock = false
    private var emittedSteps = 0
    private var previewedIndex = -1
    private var lastStreamedDraftStepIndex = -1
    private var lastStreamedDraftText = ""
    // 支持外层 `{"grade_level":...,"initial_board":...,"beats":[{...},{...}]}` 边流式到达边逐拍解码
    private var insideBeatsArray = false
    private var streamingGradeLevel: LessonGradeLevel?
    private var streamingCanvasTheme: LessonCanvasTheme?
    private var streamingProblemText: String?
    private var streamingFormulaDock: String?

    // 工具调用分片缓冲（按 callID 隔离并防重复完成）
    private struct PendingToolCall: Sendable {
        var name: String
        var arguments: String
        var completed: Bool
    }
    private var toolCalls: [String: PendingToolCall] = [:]

    public init(capabilities: LessonProviderCapabilities = LessonProviderCapabilities(), isPhotoPreparation: Bool = false) {
        self.capabilities = capabilities
        self.isPhotoPreparation = isPhotoPreparation
    }

    public var completedStepCount: Int { emittedSteps }

    /// 追加原始 UTF-8 字节流（正确处理多字节中文分裂）。
    public mutating func append(data: Data, final: Bool = false) -> [LessonDecodeEvent] {
        let text = utf8.decode(data, final: final)
        return append(text: text, final: final)
    }

    /// 追加流式文本片段并产出所有就绪事件。
    public mutating func append(text: String, final: Bool = false) -> [LessonDecodeEvent] {
        var events: [LessonDecodeEvent] = []
        if !text.isEmpty {
            let stripped = stripThinkingBlocks(text)
            buffer.append(stripped)
        }
        if buffer.utf8.count > LessonProtocolLimits.maxStreamBufferBytes {
            events.append(.stepRejected(
                index: emittedSteps,
                rejection: LessonStepRejection(
                    errorCode: .resourceLimitExceeded,
                    detail: "流式板书输出超过字节上限，请拆分提问",
                    failedField: "stream"
                )
            ))
            buffer.removeAll()
            return events
        }

        // 优先探测外层 `{"grade_level":...,"initial_board":...,"beats":[` 结构，不等整包结束即逐拍流式拆出每一个 Beat
        if !isPhotoPreparation, !insideBeatsArray,
           let beatsMarker = buffer.range(of: #""beats"\s*:\s*\["#, options: .regularExpression) {
            let prefix = String(buffer[..<beatsMarker.lowerBound])
            extractOuterSyncBeatHeader(from: prefix)
            buffer = String(buffer[beatsMarker.upperBound...])
            insideBeatsArray = true
        }

        // 循环提取完整 JSON 对象（跨行、单行、带围栏、以及 beats 数组内的逐拍对象均兼容；遇数学集合 {4}/{1,2} 等非 JSON 对象时不吞掉前序文本）
        var searchFrom = buffer.startIndex
        while emittedSteps < LessonProtocolLimits.maxStepsPerTurn && searchFrom < buffer.endIndex {
            if insideBeatsArray {
                let trimmedPrefix = buffer[searchFrom...].drop(while: { $0.isWhitespace || $0 == "," })
                if let first = trimmedPrefix.first, first == "]" {
                    insideBeatsArray = false
                    let afterBracket = buffer.index(after: trimmedPrefix.startIndex)
                    buffer = String(buffer[afterBracket...])
                    searchFrom = buffer.startIndex
                    continue
                }
            }
            guard let braceStart = buffer[searchFrom...].firstIndex(of: "{") else { break }
            if let sliceEnd = findBalancedJSONObjectEnd(in: buffer, from: braceStart) {
                let jsonStr = String(buffer[braceStart...sliceEnd])
                let afterEnd = buffer.index(after: sliceEnd)
                if let data = jsonStr.data(using: .utf8),
                   let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    buffer = String(buffer[afterEnd...])
                    searchFrom = buffer.startIndex
                    handleParsedJSONObject(raw, rawString: jsonStr, into: &events)
                } else {
                    searchFrom = afterEnd
                }
            } else {
                // 尚未闭合：非 final 继续等待后续分片；final 仅在后面另有 `\n{` 时跳过损坏行，绝不自动补括号执行半截几何！
                if !final { break }
                let afterStart = buffer.index(after: braceStart)
                if let nextLineBrace = buffer[afterStart...].range(of: #"\n\s*\{"#, options: .regularExpression) {
                    let nextBrace = buffer.index(before: nextLineBrace.upperBound)
                    searchFrom = nextBrace
                    continue
                }
                break
            }
        }

        // 未完成时实时吐出流式口播草稿（边收字边显示），并在 say 完整闭合后发出 speechPreview 本机预热
        if !isPhotoPreparation && !final && emittedSteps < LessonProtocolLimits.maxStepsPerTurn {
            if let partial = extractStreamingPartialSay(from: buffer), !partial.isEmpty {
                if lastStreamedDraftStepIndex != emittedSteps || partial != lastStreamedDraftText {
                    lastStreamedDraftStepIndex = emittedSteps
                    lastStreamedDraftText = partial
                    events.append(.streamingSpeechDelta(index: emittedSteps, partialSay: partial))
                }
            }
            if previewedIndex < emittedSteps, let previewSay = extractCompleteSayPreview(from: buffer) {
                previewedIndex = emittedSteps
                events.append(.speechPreview(index: emittedSteps, say: previewSay))
            }
        }

        // 整段自然语言回退（仅当 final == true 且尚未产出任何 JSON 步骤；过滤纯 JSON 碎片、思考块与 HTML/脚本，兼容纯文本模型分步讲题）
        if !isPhotoPreparation && final && emittedSteps == 0 {
            let stripped = stripCodeFences(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty && !looksLikeUnsafeOrBrokenProtocolPayload(stripped) {
                let segments = splitNaturalExplanationIntoSteps(stripped)
                for seg in segments {
                    guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { break }
                    let say = LessonSafetyValidator.cleanedText(seg.say, limit: min(180, LessonProtocolLimits.maxSayLength))
                    guard !say.isEmpty else { continue }
                    let line = LessonSafetyValidator.cleanedText(seg.line, limit: min(56, LessonProtocolLimits.maxLineLength))
                    let step = LessonStep(say: say, line: line)
                    let idx = emittedSteps
                    emittedSteps += 1
                    events.append(.stepValidated(index: idx, step: step))
                }
                buffer.removeAll()
            }
        }

        return events
    }

    // MARK: - 工具调用按 callID 缓冲与完成解析

    /// 缓冲单个工具调用的分片参数（到达碎片时不提前执行）。
    public mutating func appendToolCallFragment(callID: String, name: String?, argumentsDelta: String) -> [LessonDecodeEvent] {
        guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { return [] }
        if var existing = toolCalls[callID] {
            if existing.completed {
                // 重复 callID 忽略防双发
                return []
            }
            if let name, !name.isEmpty, existing.name.isEmpty {
                existing.name = name
            }
            existing.arguments.append(argumentsDelta)
            if existing.arguments.utf8.count > LessonProtocolLimits.maxStreamBufferBytes {
                existing.completed = true
                toolCalls[callID] = existing
                return [.stepRejected(
                    index: emittedSteps,
                    rejection: LessonStepRejection(errorCode: .resourceLimitExceeded, detail: "工具参数超长", failedField: "tool.arguments")
                )]
            }
            toolCalls[callID] = existing
        } else {
            toolCalls[callID] = PendingToolCall(name: name ?? "", arguments: argumentsDelta, completed: false)
        }
        return []
    }

    /// 收到工具调用完成信号后才解析该 `callID` 的完整参数。
    public mutating func completeToolCall(callID: String, fallbackName: String? = nil) -> [LessonDecodeEvent] {
        guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { return [] }
        guard var pending = toolCalls[callID], !pending.completed else { return [] }
        pending.completed = true
        toolCalls[callID] = pending

        let toolName = pending.name.isEmpty ? (fallbackName ?? "") : pending.name
        let outcome = LessonStepNormalizer.decodeToolCall(
            name: toolName,
            argumentsJSON: pending.arguments,
            capabilities: capabilities
        )
        switch outcome {
        case .validated(let step):
            let idx = emittedSteps
            emittedSteps += 1
            return [.stepValidated(index: idx, step: step)]
        case .rejected(let rej):
            return [.stepRejected(index: emittedSteps, rejection: rej)]
        }
    }

    /// 便捷入口：一次性提交完整工具调用（适用于非流式或单包工具响应）。
    public mutating func submitCompletedToolCall(callID: String = UUID().uuidString, name: String, argumentsJSON: String) -> [LessonDecodeEvent] {
        _ = appendToolCallFragment(callID: callID, name: name, argumentsDelta: argumentsJSON)
        return completeToolCall(callID: callID, fallbackName: name)
    }

    // MARK: - 内部扫描与提取

    private mutating func stripThinkingBlocks(_ input: String) -> String {
        var text = input
        // 处理流式跨包 `<think>...</think>` 块
        var out = ""
        while !text.isEmpty {
            if inThinkBlock {
                if let endRange = text.range(of: "</think>", options: .caseInsensitive) {
                    inThinkBlock = false
                    text = String(text[endRange.upperBound...])
                } else {
                    return out
                }
            } else {
                if let startRange = text.range(of: "<think>", options: .caseInsensitive) {
                    out.append(contentsOf: text[..<startRange.lowerBound])
                    inThinkBlock = true
                    text = String(text[startRange.upperBound...])
                } else {
                    out.append(contentsOf: text)
                    break
                }
            }
        }
        return out
    }

    private func stripCodeFences(_ input: String) -> String {
        input
            .replacingOccurrences(of: #"```[a-zA-Z0-9_-]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "```", with: "")
    }

    private func findBalancedJSONObjectEnd(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                    if depth > LessonProtocolLimits.maxJSONNestingDepth {
                        return nil
                    }
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return i
                    }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private mutating func extractOuterSyncBeatHeader(from prefix: String) {
        if let m = firstRegexGroup(#""grade_level"\s*:\s*"([^"]+)""#, in: prefix),
           let level = LessonGradeLevel(rawValue: m.lowercased()) {
            streamingGradeLevel = level
        }
        if let m = firstRegexGroup(#""canvas_theme"\s*:\s*"([^"]+)""#, in: prefix) {
            switch m.lowercased() {
            case "warm_ivory", "warmivory", "ivory", "light": streamingCanvasTheme = .warmIvory
            case "blackboard_dark", "blackboarddark", "blackboard", "dark": streamingCanvasTheme = .blackboardDark
            default: break
            }
        }
        if let m = firstRegexGroup(#""problem_text"\s*:\s*"((?:[^"\\]|\\.)*)""#, in: prefix) {
            let unescaped = unescapeJSONStringLiteral("\"\(m)\"") ?? m
            let clean = LessonSafetyValidator.cleanedText(unescaped, limit: 360)
            if !clean.isEmpty { streamingProblemText = clean }
        }
        if let m = firstRegexGroup(#""formula_dock"\s*:\s*"((?:[^"\\]|\\.)*)""#, in: prefix) {
            let unescaped = unescapeJSONStringLiteral("\"\(m)\"") ?? m
            let clean = LessonSafetyValidator.cleanedText(unescaped, limit: 120)
            if !clean.isEmpty { streamingFormulaDock = clean }
        }
    }

    private func firstRegexGroup(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        let r = m.range(at: 1)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
    }

    private func unescapeJSONStringLiteral(_ literal: String) -> String? {
        let wrapped = "{\"v\":\(literal)}"
        guard let data = wrapped.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let decoded = parsed["v"] as? String else { return nil }
        return decoded
    }

    private mutating func handleParsedJSONObject(_ raw: [String: Any], rawString jsonStr: String, into events: inout [LessonDecodeEvent]) {
        if isPhotoPreparation, var board = raw["initial_board"] as? [String: Any] {
            if board["has_figure"] == nil && board["hasFigure"] == nil {
                board["has_figure"] = raw["has_figure"] ?? raw["hasFigure"]
            }
            emitNormalized(board, excerpt: String(jsonStr.prefix(240)), into: &events)
            return
        }
        // 支持整包 Sync-Beat IR `{"grade_level":...,"initial_board":...,"beats":[...]}`
        if let beatsArray = raw["beats"] as? [Any] {
            if let gl = (raw["grade_level"] as? String).flatMap({ LessonGradeLevel(rawValue: $0.lowercased()) }) {
                streamingGradeLevel = gl
            }
            if let ct = raw["canvas_theme"] as? String {
                if ct.lowercased().contains("dark") || ct.lowercased().contains("blackboard") {
                    streamingCanvasTheme = .blackboardDark
                } else {
                    streamingCanvasTheme = .warmIvory
                }
            }
            if let initBoard = raw["initial_board"] as? [String: Any] {
                let p = LessonSafetyValidator.cleanedText(initBoard["problem_text"] ?? initBoard["problemText"], limit: 360)
                if !p.isEmpty { streamingProblemText = p }
                let fd = LessonSafetyValidator.cleanedText(initBoard["formula_dock"] ?? initBoard["formulaDock"], limit: 120)
                if !fd.isEmpty { streamingFormulaDock = fd }
            }
            for item in beatsArray.prefix(LessonProtocolLimits.maxStepsPerTurn) {
                guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { break }
                guard let beatDict = item as? [String: Any] else { continue }
                emitNormalized(beatDict, excerpt: String(jsonStr.prefix(200)), into: &events)
            }
            return
        }

        // 支持 `{"steps":[...]}`
        if let stepsArray = raw["steps"] as? [Any] {
            for item in stepsArray.prefix(LessonProtocolLimits.maxStepsPerTurn) {
                guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { break }
                guard let stepDict = item as? [String: Any] else { continue }
                emitNormalized(stepDict, excerpt: String(jsonStr.prefix(200)), into: &events)
            }
            return
        }

        // 支持 `{"tool_calls":[{"function":{"name":"board_step","arguments":...}}]}`
        if let toolCallsArr = raw["tool_calls"] as? [Any] {
            for item in toolCallsArr.prefix(LessonProtocolLimits.maxStepsPerTurn) {
                guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { break }
                guard let callDict = item as? [String: Any] else { continue }
                let fn = (callDict["function"] as? [String: Any]) ?? callDict
                guard let name = fn["name"] as? String else { continue }
                if let argStr = fn["arguments"] as? String {
                    switch LessonStepNormalizer.decodeToolCall(name: name, argumentsJSON: argStr, capabilities: capabilities) {
                    case .validated(let step):
                        let idx = emittedSteps
                        emittedSteps += 1
                        events.append(.stepValidated(index: idx, step: step))
                    case .rejected(let rej):
                        events.append(.stepRejected(index: emittedSteps, rejection: rej))
                    }
                } else if let argDict = fn["arguments"] as? [String: Any], name == LessonPrompts.boardStepToolName {
                    emitNormalized(argDict, excerpt: String(jsonStr.prefix(200)), into: &events)
                }
            }
            return
        }

        // 支持 `{"name":"board_step","arguments":...}`
        if let name = raw["name"] as? String, let args = raw["arguments"] {
            if let argStr = args as? String {
                switch LessonStepNormalizer.decodeToolCall(name: name, argumentsJSON: argStr, capabilities: capabilities) {
                case .validated(let step):
                    let idx = emittedSteps
                    emittedSteps += 1
                    events.append(.stepValidated(index: idx, step: step))
                case .rejected(let rej):
                    events.append(.stepRejected(index: emittedSteps, rejection: rej))
                }
            } else if let argDict = args as? [String: Any] {
                if name == LessonPrompts.boardStepToolName {
                    emitNormalized(argDict, excerpt: String(jsonStr.prefix(200)), into: &events)
                } else {
                    events.append(.stepRejected(
                        index: emittedSteps,
                        rejection: LessonStepRejection(errorCode: .unsupportedAction, detail: "不支持的工具：\(name)", failedField: "name")
                    ))
                }
            }
            return
        }

        emitNormalized(raw, excerpt: String(jsonStr.prefix(200)), into: &events)
    }

    private mutating func emitNormalized(_ dict: [String: Any], excerpt: String, into events: inout [LessonDecodeEvent]) {
        guard emittedSteps < LessonProtocolLimits.maxStepsPerTurn else { return }
        switch LessonStepNormalizer.normalizeStepDictionary(dict, capabilities: capabilities, rawExcerpt: excerpt, isPhotoPreparation: isPhotoPreparation) {
        case .validated(var step):
            if step.gradeLevel == nil { step.gradeLevel = streamingGradeLevel }
            if step.canvasTheme == nil { step.canvasTheme = streamingCanvasTheme }
            if step.problemText == nil, emittedSteps == 0 { step.problemText = streamingProblemText }
            if step.formulaDockText == nil, emittedSteps == 0 { step.formulaDockText = streamingFormulaDock }
            if step.beatID == nil { step.beatID = emittedSteps + 1 }
            let idx = emittedSteps
            emittedSteps += 1
            lastStreamedDraftStepIndex = -1
            lastStreamedDraftText = ""
            events.append(.stepValidated(index: idx, step: step))
        case .rejected(let rej):
            events.append(.stepRejected(index: emittedSteps, rejection: rej))
        }
    }

    /// 从尚未闭合的 JSON 缓冲中实时提取正在流式到达的 `say` / `speech` 文本增量（自动反转义并剥离 `[#a1]` 及尾部半截 `[#...` 标记）。
    private func extractStreamingPartialSay(from text: String) -> String? {
        guard let keyRange = text.range(of: #""(?:say|speech|speak|narration)"\s*:\s*""#, options: .regularExpression) else {
            return nil
        }
        var out = ""
        var i = keyRange.upperBound
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\"" {
                break
            }
            if ch == "\\" {
                let next = text.index(after: i)
                guard next < text.endIndex else { break }
                let esc = text[next]
                switch esc {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "n": out.append(" ")
                case "r": break
                case "t": out.append(" ")
                case "u":
                    let hexStart = text.index(after: next)
                    if let hexEnd = text.index(hexStart, offsetBy: 4, limitedBy: text.endIndex),
                       let code = UInt32(text[hexStart..<hexEnd], radix: 16),
                       let scalar = UnicodeScalar(code) {
                        out.unicodeScalars.append(scalar)
                        i = hexEnd
                        continue
                    } else {
                        break
                    }
                default:
                    out.append(esc)
                }
                i = text.index(after: next)
                continue
            }
            out.append(ch)
            i = text.index(after: i)
        }
        // 剥离完整 `[#a1]` 锚点，并裁掉尾部尚未到达闭合 `]` 的半截 `[#...`
        var cleaned = LessonSpeechAnchorParser.stripAnchors(from: out).cleanText
        if let trailingTag = cleaned.range(of: #"\[#?[A-Za-z0-9_-]{0,24}$"#, options: .regularExpression) {
            cleaned.removeSubrange(trailingTag)
        }
        cleaned = LessonSafetyValidator.cleanedText(cleaned, limit: LessonProtocolLimits.maxSayLength)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// 仅当缓冲中出现完整闭合的 `"say"|"speech"|"speak"|"narration": "..."` 字符串字面量时提取纯净预热文本（剥离 `[#a1]` 锚点）。
    private func extractCompleteSayPreview(from text: String) -> String? {
        guard let keyRange = text.range(of: #""(?:say|speech|speak|narration)"\s*:\s*""#, options: .regularExpression) else {
            return nil
        }
        let openQuote = text.index(before: keyRange.upperBound)
        var i = keyRange.upperBound
        var escaped = false
        while i < text.endIndex {
            let ch = text[i]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                let literal = String(text[openQuote...i])
                guard let decoded = unescapeJSONStringLiteral(literal) else { return nil }
                let stripped = LessonSpeechAnchorParser.stripAnchors(from: decoded).cleanText
                let cleaned = LessonSafetyValidator.cleanedText(stripped, limit: LessonProtocolLimits.maxSayLength)
                return cleaned.isEmpty ? nil : cleaned
            }
            i = text.index(after: i)
        }
        return nil
    }

    private func looksLikeUnsafeOrBrokenProtocolPayload(_ text: String) -> Bool {
        let lower = text.lowercased()
        let forbiddenTokens = [
            "<script", "</script", "<svg", "<iframe", "<object", "<embed",
            "<html", "<body", "<!doctype", "javascript:", "onerror=", "onload="
        ]
        if forbiddenTokens.contains(where: { lower.contains($0) }) {
            return true
        }
        // 严禁把半截或损坏的 JSON 协议碎片当成老师讲稿念出来
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            let jsonProtocolMarkers = ["\"say\"", "\"ops\"", "\"anchors\"", "\"draw\"", "\"focus\"", "\"tool_calls\"", "\"steps\""]
            if jsonProtocolMarkers.contains(where: { trimmed.contains($0) }) {
                return true
            }
            if trimmed.hasPrefix("{") && !trimmed.hasSuffix("}") {
                return true
            }
        }
        return false
    }

    private func cleanMarkdownForSpokenStep(_ text: String) -> String {
        var s = text
        // 去掉 Markdown 标题井号、加粗/斜体星号与行首无序列表符
        s = s.replacingOccurrences(of: #"(?m)^\s{0,3}#{1,6}\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractConciseBoardLine(from stepText: String) -> String {
        let cleaned = cleanMarkdownForSpokenStep(stepText)
        guard !cleaned.isEmpty else { return "" }
        // 优先提取包含等号、不等号或几何关系符号的短子句作为右栏要点
        let clauses = cleaned
            .components(separatedBy: CharacterSet(charactersIn: "。！？!?；;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let mathClause = clauses.first(where: { clause in
            clause.count <= 48 && clause.contains(where: { "=≈≠≤≥<>∠△⟂⊥∥√+-×÷".contains($0) })
        }) {
            return mathClause
        }
        let firstClause = clauses.first ?? cleaned
        if firstClause.count <= 32 {
            return firstClause
        }
        let commaSplit = firstClause
            .components(separatedBy: CharacterSet(charactersIn: "，,：:"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let best = commaSplit.first(where: { $0.count >= 4 && $0.count <= 32 }) {
            return best
        }
        return String(firstClause.prefix(30))
    }

    private func splitNaturalExplanationIntoSteps(_ text: String) -> [(say: String, line: String)] {
        let rawLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { cleanMarkdownForSpokenStep($0) }
            .filter { !$0.isEmpty }

        // 按段落/显式编号项聚合
        var blocks: [String] = []
        let numberedPrefix = #"^(?:第[一二三四五六七八九十\d]+[步点条]|步骤\s*\d+|[\(（]\d+[\)）]|\d+[.、\)）])"#
        for line in rawLines {
            let startsNewStep = line.range(of: numberedPrefix, options: .regularExpression) != nil
            if blocks.isEmpty || startsNewStep {
                blocks.append(line)
            } else if (blocks.last?.count ?? 0) < 24 {
                blocks[blocks.count - 1] += " " + line
            } else {
                blocks.append(line)
            }
        }

        // 若整体只有 1 大段，按中文句末标点拆分为 1～6 步连贯递进短句
        var stepChunks: [String] = []
        for block in blocks {
            if block.count <= 135 && blocks.count > 1 {
                stepChunks.append(block)
            } else {
                let sentences = splitChineseSentences(block)
                var acc = ""
                for s in sentences {
                    if acc.isEmpty {
                        acc = s
                    } else if acc.count + s.count <= 110 && stepChunks.count + 1 < LessonProtocolLimits.maxStepsPerTurn {
                        acc += s
                    } else {
                        stepChunks.append(acc)
                        acc = s
                    }
                }
                if !acc.isEmpty { stepChunks.append(acc) }
            }
        }

        // 超出 6 步上限时将末尾并入第 6 步，避免丢失收尾结论
        if stepChunks.count > LessonProtocolLimits.maxStepsPerTurn {
            let head = Array(stepChunks.prefix(LessonProtocolLimits.maxStepsPerTurn - 1))
            let tail = stepChunks.dropFirst(LessonProtocolLimits.maxStepsPerTurn - 1).joined(separator: " ")
            stepChunks = head + [tail]
        }

        return stepChunks.compactMap { chunk in
            let say = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !say.isEmpty else { return nil }
            return (say: say, line: extractConciseBoardLine(from: say))
        }
    }

    private func splitChineseSentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？!?".contains(ch) {
                let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { result.append(t) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }
}
