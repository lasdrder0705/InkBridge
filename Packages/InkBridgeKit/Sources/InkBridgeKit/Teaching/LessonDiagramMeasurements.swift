import Foundation

/// 只提取题面、板书或口播明确给出的量，不从方程推算答案。坐标和图号由题图解析器确认。
public enum LessonDiagramMeasurements {
    public struct Fact: Equatable, Sendable {
        public let target: String
        public let value: String
        /// 原文中数值或数学符号末字的 UTF-16 偏移，不包含后面的单位、度或排版定界符。
        public let utf16Offset: Int

        public init(target: String, value: String, utf16Offset: Int) {
            self.target = target
            self.value = value
            self.utf16Offset = utf16Offset
        }
    }

    public static func facts(in text: String) -> [Fact] {
        guard !text.isEmpty else { return [] }
        let source = Source(text)
        let ns = source.text as NSString
        let heads = assignment.matches(in: source.text, range: NSRange(location: 0, length: ns.length))
        var facts = [Fact]()
        var consumed = 0
        for (index, head) in heads.enumerated() {
            guard head.range.location >= consumed,
                  head.range.location == consumed || !isOperand(in: ns, before: head.range.location) else { continue }
            var names = targets(ns.substring(with: head.range(at: 1)))
            var start = NSMaxRange(head.range)
            // CA=CB=4 的每条边共享同一处值末字。AP=x=√14−√2 的 x 则只是中间结果。
            for next in heads.dropFirst(index + 1) {
                guard next.range.location == start else { break }
                names += targets(ns.substring(with: next.range(at: 1)))
                start = NSMaxRange(next.range)
            }
            guard !names.isEmpty, start < ns.length else { continue }
            let rest = NSRange(location: start, length: ns.length - start)
            var end = boundary.firstMatch(in: source.text, range: rest)?.range.location ?? ns.length
            // 板书常用空格并排写几个等式。不能把后一角的值当成前一角的连等结果。
            // 只在完整右值之后切分，保留 CA = CB = 4、2 AB = 8 和原始口播字界。
            if let next = heads.dropFirst(index + 1).first(where: { $0.range.location > start }),
               next.range.location < end, source.spaces.contains(next.range.location),
               let previous = ns.substring(to: next.range.location).last,
               !"=+−×·*/^√(".contains(previous) {
                end = next.range.location
            }
            guard end > start else { continue }
            let rhs = ns.substring(with: NSRange(location: start, length: end - start))
            let chain = rhs.components(separatedBy: "=")
            guard let last = chain.last, !last.isEmpty, chain.allSatisfy({ !$0.isEmpty }) else { continue }
            let measure = splitUnit(last)
            var core = measure.number
            while core.last == "}" { core.removeLast() }
            guard !core.isEmpty, let number = value(measure.number) else { continue }
            let offset = source.offsets[end - last.utf16.count + core.utf16.count - 1]
            var emitted = Set<String>()
            for initialName in names {
                // S=πab=15π 可以定位椭圆。单独的 S=15π 无法判断对应哪个图形。
                let name = initialName == "S" ? areaTarget(for: chain.first ?? "") : initialName
                guard let item = label(name: name, number: number, unit: measure.unit),
                      emitted.insert(item.target).inserted else { continue }
                facts.append(Fact(target: item.target, value: item.value, utf16Offset: offset))
            }
            consumed = end
        }
        return facts
    }

    private static let point = #"[A-Z](?:[0-9]{1,2}|[零一二三四五六七八九]|['′″]{1,2})?"#
    private static let edge = point + point
    private static let triangle = edge + point
    private static let target = "(?:"
        + #"S_?\{?△?"# + triangle + #"\}?|(?:△"# + triangle + #"|椭圆|圆)的?(?:面积S?|周长)|S"#
        + #"|(?:∠|角)(?:"# + triangle + "|" + point + ")"
        + #"|(?:半长轴|长半轴)a?|(?:半短轴|短半轴)b?|半焦距c?|(?:焦距|两焦点间距)(?:2c)?|2c|[abc]"#
        + #"|\|"# + edge + #"\||"# + edge + ")"
    private static let assignment = try! NSRegularExpression(
        pattern: "(" + target + "(?:[和与及、]" + target + #"){0,5})"#
            + #"(?:的?(?:长度|长|度数|大小|角度))?(?:也|都|均|同样|恰好|就)?(?:=|是|为|长|记作|设为)"#)
    private static let boundary = try! NSRegularExpression(
        pattern: #"[，,。；;！!？?、…\r\n]|\.(?![0-9])|(?:所以|因此|于是|进而|从而|可得|得到|又知|又有|且|并且|时|如图|则|那么|再看|而|故)"#)

    /// 左边必须是一个完整几何量，不能截取 AF₁+AF₂、2AB、AB² 或 AB/CD 的最后一个操作数。
    private static func isOperand(in text: NSString, before location: Int) -> Bool {
        guard location > 0 else { return false }
        let prefix = text.substring(with: NSRange(location: max(0, location - 8), length: min(location, 8)))
        guard let last = prefix.last else { return false }
        if (last.isASCII && (last.isLetter || last.isNumber)) || "+−×·*/=^√∠△²³(_|".contains(last) { return true }
        return ["加", "加上", "减", "减去", "乘", "除", "乘以", "除以", "倍", "分之", "不是", "不等于"].contains(where: prefix.hasSuffix)
    }

    private static func targets(_ raw: String) -> [String] {
        raw.split(whereSeparator: { "和与及、".contains($0) }).map { token in
            let name = String(token)
            switch name {
            case "半长轴", "长半轴", "半长轴a", "长半轴a": return "a"
            case "半短轴", "短半轴", "半短轴b", "短半轴b": return "b"
            case "半焦距", "半焦距c": return "c"
            case "焦距", "焦距2c", "两焦点间距", "两焦点间距2c", "2c": return "F1F2"
            default: break
            }
            let perimeter = name.hasSuffix("周长")
            let base = (name.contains("面积") || perimeter) ? String(name.prefix(while: { !"的面周".contains($0) })) : name
            let normalized = base.filter { !"_|{}".contains($0) }.map { ch -> String in
                if ch == "角" { return "∠" }
                if let digit = ch.wholeNumberValue { return String(digit) }
                return String(ch)
            }.joined()
            if normalized.hasPrefix("S△") { return String(normalized.dropFirst()) }
            if normalized.hasPrefix("S"), normalized.filter(\.isUppercase).count == 4 {
                return "△" + normalized.dropFirst()
            }
            return perimeter ? normalized + "周长" : normalized
        }
    }

    private static func areaTarget(for expression: String) -> String {
        let compact = expression.filter { !"×·*".contains($0) }
        if compact == "πab" || compact == "πba" { return "椭圆" }
        if compact == "πr²" { return "圆" }
        return "S"
    }

    private static func label(name: String, number: String, unit: String) -> (target: String, value: String)? {
        let dimension = number + unit
        if name.hasPrefix("∠") {
            guard unit.isEmpty || unit == "°" || unit == "rad" else { return nil }
            return (name, unit.isEmpty && Double(number) != nil ? number + "°" : dimension)
        }
        guard unit != "°", unit != "rad" else { return nil }
        if name.hasSuffix("周长") {
            guard !unit.hasSuffix("²"), !unit.hasPrefix("平方") else { return nil }
            return (String(name.dropLast(2)), "周长=" + dimension)
        }
        if ["a", "b", "c"].contains(name) { return (name, name == dimension ? name : name + "=" + dimension) }
        if name == "S" { return nil }
        if name.hasPrefix("△") || name == "椭圆" || name == "圆" { return (name, "S=" + dimension) }
        guard !unit.hasSuffix("²"), !unit.hasPrefix("平方") else { return nil }
        return (name, dimension)
    }

    private static let units = try! NSRegularExpression(
        pattern: #"(?:度|°|rad|(?:平方)?(?:厘米|毫米|分米|千米|米)|(?:cm|mm|dm|km|m)²?)$"#)

    private static func splitUnit(_ raw: String) -> (number: String, unit: String) {
        let ns = raw as NSString
        guard let match = units.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
              match.range.location > 0 else { return (raw, "") }
        let suffix = ns.substring(with: match.range)
        return (ns.substring(to: match.range.location), suffix == "度" ? "°" : suffix)
    }

    private static let chineseNumber = try! NSRegularExpression(pattern: #"[零〇一二两三四五六七八九十百千万]+(?:点[零〇一二三四五六七八九]+)?"#)
    private static let mathAtom = #"(?:√?[0-9]+(?:\.[0-9]+)?|[a-zα-ωπ])"#
    private static let spokenFraction = try! NSRegularExpression(pattern: "(" + mathAtom + ")分之(" + mathAtom + ")")
    private static let root = try! NSRegularExpression(pattern: #"√\{([^{}]+)\}"#)
    private static let fraction = try! NSRegularExpression(pattern: #"\\[td]?frac\{([^{}]+)\}\{([^{}]+)\}"#)
    private static let words = [
        ("倍根号", "√"), ("根号下", "√"), ("根号", "√"), ("加上", "+"), ("加", "+"),
        ("减去", "−"), ("减", "−"), ("乘以", "·"), ("乘", "·"), ("除以", "/"),
        ("的平方", "²"), ("平方", "²"), ("圆周率", "π"), ("派", "π"), ("西塔", "θ"),
        ("正切", "tan"), ("正弦", "sin"), ("余弦", "cos"), ("艾克斯", "x"), ("埃克斯", "x"),
        ("sqrt", "√"), ("*", "·"), ("÷", "/"), ("·√", "√"), ("×√", "√")
    ]

    private static func value(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.utf16.count <= 100 else { return nil }
        var s = raw
        for (word, symbol) in words where s.contains(word) { s = s.replacingOccurrences(of: word, with: symbol) }
        let original = s as NSString
        let numerals = chineseNumber.matches(in: s, range: NSRange(location: 0, length: original.length))
        if !numerals.isEmpty {
            let result = NSMutableString(string: s)
            let reader = NumberFormatter()
            reader.locale = Locale(identifier: "zh_CN")
            reader.numberStyle = .spellOut
            for m in numerals.reversed() {
                let token = original.substring(with: m.range).replacingOccurrences(of: "两", with: "二")
                guard let value = reader.number(from: token) else { return nil }
                result.replaceCharacters(in: m.range, with: value.stringValue)
            }
            s = result as String
        }
        if s.contains("分之") {
            s = spokenFraction.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: s.utf16.count),
                                                        withTemplate: "$2/$1")
        }
        // 从最内层开始收成可读短式。保留分子、分母及根号下复合表达式的分组。
        func grouped(_ text: String) -> String {
            text.contains(where: { "+−/·×".contains($0) }) ? "(" + text + ")" : text
        }
        for _ in 0..<8 where s.contains("{") {
            let ns = s as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let match = root.firstMatch(in: s, range: full) {
                let content = grouped(ns.substring(with: match.range(at: 1)))
                s = ns.replacingCharacters(in: match.range, with: "√" + content)
            } else if let match = fraction.firstMatch(in: s, range: full) {
                let num = grouped(ns.substring(with: match.range(at: 1)))
                let den = grouped(ns.substring(with: match.range(at: 2)))
                s = ns.replacingCharacters(in: match.range, with: num + "/" + den)
            } else { return nil }
        }
        s = s.replacingOccurrences(of: #"(tan|sin|cos)([α-ωπ]/[0-9]+)"#, with: "$1($2)", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[²³0-9)])(?=(?:tan|sin|cos)\()"#, with: "·", options: .regularExpression)
        guard !s.isEmpty, s.count <= 24,
              s.range(of: #"^[0-9a-zα-ωπ²³°√+−/×·().]+$"#, options: .regularExpression) != nil,
              s.range(of: #"^[+−/×·²³]|[+−/×·√.]$|[+−/×·√(][+−/×·²³)]|(?<!\d)\.|\.(?!\d)"#,
                      options: .regularExpression) == nil else { return nil }
        let simple = s.replacingOccurrences(of: #"(?:tan|sin|cos)(?=\()"#, with: "", options: .regularExpression)
        guard simple.range(of: #"[a-z]{3,}"#, options: .regularExpression) == nil else { return nil }
        var depth = 0
        for character in s {
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
            if depth < 0 { return nil }
        }
        guard depth == 0 else { return nil }
        // 把单边的符号长度 x+2√2 保留在图上，纯数字未算完的算式留在推导区。
        if s.contains(where: { "+−×·".contains($0) }) && !s.contains(where: { $0.isLetter || $0 == "√" }) { return nil }
        return s
    }

    /// 下标与口语点名先统一，但所有归一化字符仍映射回原始 TTS 字界。
    private struct Source {
        var text = ""
        var offsets = [Int]()
        var spaces = Set<Int>()

        static let tokens = try! NSRegularExpression(
            pattern: #"\[#[\w-]+\]|\^\{?\\circ\}?|\^\{?[23]\}?|_\{?[0-9]{1,2}\}?|\\(?:text|mathrm|overline)\{[\p{L}0-9]{1,16}\}|\\[A-Za-z]+|\\.|三角形|等于|\R|."#)
        static let replacements: [String: String] = [
            "等于": "=", "＝": "=", "三角形": "△", "Δ": "△", "▲": "△", "∡": "∠",
            "－": "−", "-": "−", "＋": "+", "⁄": "/", "／": "/", "∕": "/", "（": "(", "）": ")",
            "\\triangle": "△", "\\Delta": "△", "\\angle": "∠", "\\sqrt": "√", "\\pi": "π",
            "\\theta": "θ", "\\alpha": "α", "\\beta": "β", "\\gamma": "γ", "\\circ": "°", "\\degree": "°",
            "\\times": "×", "\\cdot": "·", "\\div": "/", "\\tan": "tan", "\\cos": "cos", "\\sin": "sin",
            "\\left": "", "\\right": "", "\\(": "", "\\)": "", "\\[": "", "\\]": "", "$": "",
            "\\quad": "，", "\\qquad": "，", "\\,": "", "\\;": "", "\\!": "", "\\ ": ""
        ]

        init(_ raw: String) {
            let ns = raw as NSString
            for token in Self.tokens.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
                let part = ns.substring(with: token.range)
                let item: String
                if let replacement = Self.replacements[part] { item = replacement }
                else if part.hasPrefix("[#") { continue }
                else if part.hasPrefix("\\"), let brace = part.firstIndex(of: "{"), part.last == "}" {
                    let inner = String(part[part.index(after: brace)...].dropLast())
                    let end = NSMaxRange(token.range) - 1
                    text += inner
                    offsets.append(contentsOf: (end - inner.utf16.count)..<end)
                    continue
                }
                else if part.first?.isNewline == true { item = "；" }
                else if part.first?.isWhitespace == true { spaces.insert(offsets.count); continue }
                else if part.hasPrefix("^") && part.count > 1 { item = part.contains("circ") ? "°" : part.contains("2") ? "²" : "³" }
                else if part.hasPrefix("_") && part.count > 1 { item = part.filter(\.isNumber) }
                else if let ch = part.first, "₀₁₂₃₄₅₆₇₈₉".contains(ch) || ("！"..."～").contains(ch) {
                    item = part.precomposedStringWithCompatibilityMapping
                } else { item = part }
                text += item
                offsets.append(contentsOf: repeatElement(NSMaxRange(token.range) - 1, count: item.utf16.count))
            }
        }
    }
}
