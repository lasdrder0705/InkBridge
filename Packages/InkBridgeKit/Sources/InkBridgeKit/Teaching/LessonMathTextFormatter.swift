import Foundation

/// 答疑台板书的文本与分式排版。所有点击位置沿用原始板书的 UTF-16 坐标。
public enum LessonMathTextFormatter {
    private static let superMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ"
    ]
    private static let subMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "(": "₍", ")": "₎"
    ]

    /// 将常见 ASCII / LaTeX 数学算符与上下标转为标准数学 Unicode 排版。
    public static func formatPlainMath(_ raw: String) -> String {
        guard raw.contains(where: { "\\^_<>!+-|".contains($0) }) || raw.contains("log2") || raw.contains("√{") else { return raw }
        var s = raw
        let replacements: [(String, String)] = [
            ("<==>", "⇔"), ("<=>", "⇔"), ("<=", "≤"), (">=", "≥"), ("!=", "≠"),
            ("+-", "±"), ("->", "→"), ("log2", "log₂"),
            ("\\times", "×"), ("\\cdot", "·"), ("\\div", "÷"),
            ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"), ("\\approx", "≈"),
            ("\\pm", "±"), ("\\pi", "π"), ("\\alpha", "α"), ("\\beta", "β"),
            ("\\theta", "θ"), ("\\gamma", "γ"), ("\\degree", "°"), ("^\\circ", "°"), ("^{\\circ}", "°"),
            ("\\sqrt", "√"), ("\\sin", "sin"), ("\\cos", "cos"), ("\\tan", "tan"), ("\\cot", "cot"),
            ("\\left(", "("), ("\\right)", ")"), ("\\(", ""), ("\\)", ""), ("\\[", ""), ("\\]", ""),
            ("\\perp", "⊥"), ("\\parallel", "∥"),
            ("\\angle", "∠"), ("\\triangle", "△"), ("\\cong", "≌"), ("\\sim", "∽")
        ]
        for (k, v) in replacements where s.contains(k) {
            s = s.replacingOccurrences(of: k, with: v)
        }
        if s.contains("√{"), let root = simpleRadical {
            s = root.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: s.utf16.count), withTemplate: "√$1")
        }
        // `^{...}` / `^2` / `^n` 转为标准上标
        if s.contains("^") { s = replaceScript(s, using: superscriptPattern, map: superMap) }
        // `_{...}` / `_1` 转为标准下标（保护程序标识符如 `sys_read`）
        if s.contains("_") { s = replaceScript(s, using: subscriptPattern, map: subMap) }
        // 大写几何直线名之间的双竖线转为标准平行号 `∥`，保护小写程序逻辑与普通标识符
        if s.contains("||"), let parallel = parallelLinePattern {
            s = parallel.stringByReplacingMatches(
                in: s,
                range: NSRange(location: 0, length: s.utf16.count),
                withTemplate: "$1$2∥$3"
            )
        }
        return s
    }

    private static let simpleRadical = try? NSRegularExpression(pattern: #"√\{([0-9]+(?:\.[0-9]+)?|[a-zα-ω])\}"#)
    private static let parallelLinePattern = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])([A-Z][₀-₉0-9′']?[A-Z][₀-₉0-9′']?)(\h*)\|\|(\h*)(?=[A-Z][₀-₉0-9′']?[A-Z][₀-₉0-9′']?(?![A-Za-z0-9_]))"#
    )
    private static let superscriptPattern = try? NSRegularExpression(
        pattern: #"(?<=[A-Za-z0-9\)\]])\^(?:\{([0-9ni+\-()]{1,8})\}|\(([0-9ni+\-]{1,8})\)|([0-9ni]{1,2}))"#
    )
    private static let subscriptPattern = try? NSRegularExpression(
        pattern: #"(?<=[A-Za-z0-9\)\]])_(?:\{([0-9+\-()]{1,6})\}|([0-9]{1,2})(?![A-Za-z_]))"#
    )

    private static func replaceScript(_ input: String, using regex: NSRegularExpression?, map: [Character: Character]) -> String {
        guard let regex else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        for m in matches.reversed() {
            var content = ""
            for g in 1..<m.numberOfRanges {
                let r = m.range(at: g)
                if r.location != NSNotFound {
                    content = ns.substring(with: r)
                    break
                }
            }
            guard !content.isEmpty, content.allSatisfy({ map[$0] != nil }) else { continue }
            let converted = String(content.compactMap { map[$0] })
            if let swiftRange = Range(m.range, in: result) {
                result.replaceSubrange(swiftRange, with: converted)
            }
        }
        return result
    }

    public struct Part: Equatable, Sendable {
        public let text: String
        public let utf16Start: Int
        public let highlight: LessonLineHighlightRange?

        public var tapOffset: Int { max(utf16Start, highlight?.range.start ?? 0) }
    }

    public enum Segment: Identifiable, Equatable, Sendable {
        case text(Part)
        case fraction(numerator: Part, denominator: Part)

        public var id: Int {
            switch self {
            case .text(let part): part.utf16Start
            case .fraction(let numerator, _): numerator.utf16Start
            }
        }
    }

    /// 字符串可能按「AC」「/」「BD」拆成多个同步词。若内容相同，保留原行的空格和高亮下标。
    public static func revealedTokenText(_ tokens: [String], count: Int, sourceLine: String) -> String {
        let shown = tokens.prefix(max(0, count))
        guard !shown.isEmpty else { return "" }
        guard !sourceLine.isEmpty,
              sourceLine.filter({ !$0.isWhitespace }) == tokens.joined().filter({ !$0.isWhitespace }) else {
            return shown.joined(separator: " ")
        }
        if shown.count == tokens.count { return sourceLine }
        let visibleCount = shown.joined().filter { !$0.isWhitespace }.count
        var consumed = 0
        return String(sourceLine.prefix { character in
            guard consumed < visibleCount else { return false }
            if !character.isWhitespace { consumed += 1 }
            return true
        })
    }

    private static let fractionPattern: NSRegularExpression? = {
        // 允许带空格、全角除线、带上下标与度数后缀的线段比、数字系数及带一层括号的表达式。
        let script = #"(?:\^[0-9ni]|\^\{[0-9ni+\-()]{1,8}\}|[⁰¹²³⁴⁵⁶⁷⁸⁹ⁿⁱ]+)?"#
        let degree = #"(?:°|\\degree(?![A-Za-z])|\^\\circ(?![A-Za-z])|\^\{\\circ\})?"#
        let subscriptOrPrime = #"(?:[′'″]|_[0-9]{1,2}|_\{[0-9]{1,2}\}|[₀-₉]{1,2})?"#
        let variable = #"(?:(?:[A-Z]\#(subscriptOrPrime)){1,2}|[a-zα-ωΑ-Ω]\#(subscriptOrPrime))\#(script)\#(degree)(?![a-zA-Z0-9_])"#
        let number = #"[0-9]+(?:\.[0-9]+)?"#
        let atom = #"(?:\#(number)\#(script)\#(degree)|\#(variable)|\([^()\r\n]{1,48}\)\#(script)\#(degree)|（[^（）\r\n]{1,48}）\#(script)\#(degree))"#
        // 「2x/y」的系数留在分子中，「3/4x」按分数乘 x 处理。
        let slash = #"(?<![a-zA-Z0-9_.:/／∕⁄\\])(\#(number)\#(variable)|\#(atom))\h*[/／∕⁄]\h*(\#(atom))(?![0-9_/／∕⁄]|\.[0-9])"#
        let group = #"\{((?:[^{}\r\n]|\{[^{}\r\n]*\})+)\}"#
        let latex = #"\\[dt]?frac\h*\#(group)\h*\#(group)"#
        return try? NSRegularExpression(pattern: latex + "|" + slash + "|([¼½¾⅐-⅞])")
    }()

    private static let nonMathRatios: Set<String> = ["I/O", "B/S", "m/s", "C/S"]
    private static let ratioSeparators: Set<Character> = ["/", "／", "∕", "⁄"]

    /// 每个自然段独立换行。不能让局部 Text 跨行后与相邻分句并排，否则下一行会跑到上一行中间。
    /// 行内分式和高亮仍使用题干全文中的 UTF-16 位置，包括被拆掉的 CRLF。
    public static func tokenizeProseRows(
        _ text: String, highlights: [LessonLineHighlightRange] = []
    ) -> [[Segment]] {
        text.split(whereSeparator: \.isNewline).map { row in
            tokens(String(row), highlights: highlights, wrapProse: true,
                   offset: row.startIndex.utf16Offset(in: text))
        }
    }

    /// 先在完整行识别分式，再对普通文字、分子、分母分别应用高亮。
    public static func tokenizeLine(
        _ text: String, highlights: [LessonLineHighlightRange] = [], wrapProse: Bool = false
    ) -> [Segment] {
        tokens(text, highlights: highlights, wrapProse: wrapProse, offset: 0)
    }

    private static func tokens(
        _ text: String, highlights: [LessonLineHighlightRange], wrapProse: Bool, offset: Int
    ) -> [Segment] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let length = ns.length
        var output: [Segment] = []

        func part(_ range: NSRange) -> Part {
            let highlight = highlights.first {
                $0.range.start < offset + NSMaxRange(range) && $0.range.end > offset + range.location
            }
            let value = ns.substring(with: range)
            return Part(text: formatPlainMath(value), utf16Start: offset + range.location, highlight: highlight)
        }

        func addText(from lower: Int, to upper: Int) {
            guard lower < upper else { return }
            var boundaries = [lower, upper]
            for h in highlights {
                if offset + lower < h.range.start, h.range.start < offset + upper { boundaries.append(h.range.start - offset) }
                if offset + lower < h.range.end, h.range.end < offset + upper { boundaries.append(h.range.end - offset) }
            }
            // 长题干按分句换行，给分式后的等号和常数留在同一行的机会。保留原始 UTF-16 标注位置。
            if wrapProse {
                var tuple: (start: Int, boundaryCount: Int)?
                var hasComma = false
                for i in lower..<upper {
                    switch ns.character(at: i) {
                    case 0x28, 0xFF08: // ( 或 （
                        tuple = (i, boundaries.count)
                        hasComma = false
                    case 0x2C, 0xFF0C:
                        hasComma = true
                        if ns.character(at: i) == 0xFF0C { boundaries.append(i + 1) }
                    case 0x29, 0xFF09:
                        // （0，-8）作为整体参与换行。只撤销括号内的断句点，不改高亮下标。
                        if let tuple, hasComma, i - tuple.start <= 32 {
                            boundaries.removeLast(boundaries.count - tuple.boundaryCount)
                            boundaries.append(tuple.start)
                            if i + 1 == upper || ![0xFF0C, 0x3002, 0xFF1B, 0xFF1F, 0xFF1A, 0xFF01].contains(ns.character(at: i + 1)) {
                                boundaries.append(i + 1)
                            }
                        }
                        tuple = nil
                    case 0x3002, 0xFF1B, 0xFF1F, 0xFF1A, 0xFF01:
                        tuple = nil
                        boundaries.append(i + 1)
                    case 0x4E00...0x9FFF: tuple = nil // 中文括注仍按原来的分句规则换行
                    default: break
                    }
                }
            }
            boundaries.sort()
            for (a, b) in zip(boundaries, boundaries.dropFirst()) where a < b {
                output.append(.text(part(NSRange(location: a, length: b - a))))
            }
        }

        var cursor = 0
        let hasFraction = text.unicodeScalars.contains { (0xBC...0xBE).contains($0.value) || (0x2150...0x215E).contains($0.value) }
        if let fractionPattern, hasFraction || text.contains(where: ratioSeparators.contains) || text.contains("frac") {
            for match in fractionPattern.matches(in: text, range: NSRange(location: 0, length: length)) {
                // 模型也会直接写 “½mn”。两层都指向同一个原字符，后面的图文联动下标不移动。
                if match.range(at: 5).location != NSNotFound {
                    let source = part(match.range)
                    let ratio = ns.substring(with: match.range).decomposedStringWithCompatibilityMapping.split(separator: "⁄")
                    guard ratio.count == 2 else { continue }
                    addText(from: cursor, to: match.range.location)
                    let parts = ratio.map { Part(text: String($0), utf16Start: source.utf16Start, highlight: source.highlight) }
                    output.append(.fraction(numerator: parts[0], denominator: parts[1]))
                    cursor = NSMaxRange(match.range)
                    continue
                }
                let isLatex = match.range(at: 1).location != NSNotFound
                let num = match.range(at: isLatex ? 1 : 3)
                let den = match.range(at: isLatex ? 2 : 4)
                if !isLatex {
                    let ratio = "\(ns.substring(with: num))/\(ns.substring(with: den))"
                    let preceding = ns.substring(to: match.range.location).last { !$0.isWhitespace }
                    let suffix = ns.substring(from: NSMaxRange(match.range)).drop(while: \.isWhitespace)
                    guard !nonMathRatios.contains(ratio), preceding != "第",
                          !(ratio == "A/B" && suffix.hasPrefix("测试")),
                          preceding.map(ratioSeparators.contains) != true,
                          suffix.first.map(ratioSeparators.contains) != true else { continue }
                }
                addText(from: cursor, to: match.range.location)
                output.append(.fraction(numerator: part(num), denominator: part(den)))
                cursor = NSMaxRange(match.range)
            }
        }
        addText(from: cursor, to: length)
        return output
    }
}
