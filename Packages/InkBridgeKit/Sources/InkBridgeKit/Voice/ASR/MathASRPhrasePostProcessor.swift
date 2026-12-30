import Foundation

// MARK: - 数学与中英混排语音识别后处理器（专攻带口音普通话 + 课堂几何/函数口语）

/// 面向课堂教学与实时语音协同的后处理引擎：
/// 1. 剥离 SenseVoice 可能残余的语种/情感/事件特殊标签（如 `<|zh|>`, `<|NEUTRAL|>`, `<|Speech|>`, `<|withitn|>`）；
/// 2. 规范化几何顶点、点/线段/角/三角形等孤立字母组合（如 `三角形 a b c` → `三角形 ABC`、`点 p` → `点 P`、`直线 l` 保持小写）；
/// 3. 规范化常见数学口语表达式（如 `f x` / `f括号x` → `f(x)`、`把点 p 移到 3 4` → `把点 P 移到 (3, 4)`）；
/// 4. 结合画布上下文词表 `contextHints` 动态纠正字母大小写及易混同音词，同时严格保护日常英文单词不被误改。
public enum MathASRPhrasePostProcessor: Sendable {

    // MARK: - 公开入口

    /// 剥离 SenseVoice 模型输出中可能残余的 `<|...|>` 标签并整理首尾空白。
    public static func stripSpecialTags(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let stripped = replaceRegex(
            in: text,
            pattern: #"<\|[^|]*\|>"#,
            with: ""
        )
        return normalizeBasicWhitespace(stripped)
    }

    /// 剥离 SenseVoice 单个 token 文本中的特殊标签与 SentencePiece 前导空格符 `▁`。
    public static func cleanTokenText(_ rawToken: String) -> String {
        guard !rawToken.isEmpty else { return "" }
        if rawToken.hasPrefix("<|") && rawToken.hasSuffix("|>") {
            return ""
        }
        let withoutTags = replaceRegex(in: rawToken, pattern: #"<\|[^|]*\|>"#, with: "")
        return withoutTags.replacingOccurrences(of: "\u{2581}", with: "")
    }

    /// 对识别原文执行完整后处理。
    /// - Parameters:
    ///   - rawText: 模型解码原始文本。
    ///   - contextHints: 当前画布或课堂上下文词表（例如已有顶点名 `["ABC", "P", "Q", "f(x)", "l", "导数"]`）。
    ///   - enabled: 为 `false` 时仅剥离 SenseVoice 特殊标签并整理空白，不做数学改写。
    public static func process(
        _ rawText: String,
        contextHints: [String] = [],
        enabled: Bool = true
    ) -> String {
        let base = stripSpecialTags(rawText)
        guard !base.isEmpty else { return "" }
        guard enabled else { return base }

        var text = base
        let hintProfile = ContextHintProfile(hints: contextHints)

        // 1. 基础中文/标点/函数括号空白归一化
        text = normalizeParenthesizedFunctions(text)

        // 2. 常见三角/对数函数名大小写还原（防止误改大写）
        text = normalizeMathOperators(text)

        // 3. 结合上下文与数学语境纠正易混同音字（如“导数/倒数”、带口音几何点名）
        text = applyContextualHomophoneCorrections(text, hints: hintProfile)

        // 4. 数学口语函数表达式：f括号x / f x / f 一撇 x → f(x) / f'(x)
        text = normalizeSpokenFunctions(text)

        // 5. 几何前缀后的顶点与直线字母规范化（直线 l 保持小写，点 P / 三角形 ABC / 线段 AB / 角 ABC 合并大写）
        text = normalizeGeometryPrefixes(text, hints: hintProfile)

        // 6. 中文语境下独立的连续单字母序列（如“求 a b 的长度”“a b c 共线”→“AB”“ABC”），严防误伤英文单词（如 `a book`）
        text = normalizeStandaloneChineseContextLetters(text, hints: hintProfile)

        // 7. 坐标表达规范化（如“把点 P 移到 3 4” / “坐标 3, 4” / “三逗号四” → “(3, 4)”）
        text = normalizeCoordinates(text)

        // 8. 基于画布已有符号的精准大小写对齐（如画布已有 `P`、`Q`、`l`、`ABC`、`f(x)`）
        text = applyHintCaseCorrections(text, hints: hintProfile)

        // 9. 最终空白收口（保留英文单词间空格，清理多余双空格与标点前空格）
        return finalizeSpacing(text)
    }

    // MARK: - 上下文词表画像

    private struct ContextHintProfile: Sendable {
        /// 画布中明确出现过的精确大小写 ASCII 标识符（按长度降序，优先匹配长符号如 `ABC`、`f(x)`）。
        let exactSymbols: [String]
        /// 小写键 → 期望大小写（若同一键同时有大小写则忽略避免歧义）。
        let caseByLowercased: [String: String]
        /// 画布中出现过的单字母大写顶点集合（A...Z）。
        let hintedUppercasePoints: Set<Character>
        /// 画布中出现过的单字母小写符号集合（如 `l`, `m`, `n`, `x`, `y`, `t`）。
        let hintedLowercaseSymbols: Set<Character>
        /// 原始中文术语集合。
        let chineseTerms: Set<String>

        init(hints: [String]) {
            var exactList: [String] = []
            var seenExact = Set<String>()
            var caseMap: [String: String] = [:]
            var ambiguousKeys = Set<String>()
            var upperPoints = Set<Character>()
            var lowerSyms = Set<Character>()
            var zhTerms = Set<String>()

            for raw in hints {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if trimmed.unicodeScalars.contains(where: isCJK) {
                    zhTerms.insert(trimmed)
                }
                // 提取其中的 ASCII 字母 / 函数 token（如 "△ABC" → "ABC", "f(x)" → "f(x)"）
                let extracted = MathASRPhrasePostProcessor.extractASCIISymbols(from: trimmed)
                for sym in extracted {
                    if seenExact.insert(sym).inserted {
                        exactList.append(sym)
                    }
                    let key = sym.lowercased()
                    if let prev = caseMap[key], prev != sym {
                        ambiguousKeys.insert(key)
                    } else {
                        caseMap[key] = sym
                    }
                    if sym.count == 1, let ch = sym.first {
                        if ch.isUppercase {
                            upperPoints.insert(ch)
                        } else if ch.isLowercase {
                            lowerSyms.insert(ch)
                        }
                    } else if sym.count >= 2 && sym.count <= 4 && sym.allSatisfy({ $0.isASCII && $0.isUppercase }) {
                        for ch in sym {
                            upperPoints.insert(ch)
                        }
                    }
                }
            }

            for key in ambiguousKeys {
                caseMap.removeValue(forKey: key)
            }
            self.exactSymbols = exactList.sorted { $0.count > $1.count }
            self.caseByLowercased = caseMap
            self.hintedUppercasePoints = upperPoints
            self.hintedLowercaseSymbols = lowerSyms
            self.chineseTerms = zhTerms
        }
    }

    // MARK: - 常用英文单词保护表（严禁误改大写或合并）

    private static let protectedShortEnglishWords: Set<String> = [
        "a", "an", "am", "as", "at", "be", "by", "do", "go", "he", "hi", "if",
        "in", "is", "it", "me", "my", "no", "of", "oh", "ok", "on", "or", "so",
        "to", "up", "us", "we", "and", "are", "but", "can", "day", "did", "for",
        "get", "had", "has", "her", "him", "his", "how", "its", "let", "may",
        "new", "not", "now", "off", "old", "one", "our", "out", "put", "run",
        "say", "see", "she", "the", "too", "try", "two", "use", "was", "way",
        "who", "why", "yes", "yet", "you", "sin", "cos", "tan", "cot", "sec",
        "csc", "log", "ln", "exp", "lim", "max", "min", "mod", "sum", "det",
        "abs", "arg", "deg", "rad", "inf", "sup", "gcd", "lcm"
    ]

    /// 常见小写直线与坐标轴字母。
    private static let lowercaseLineLetters: Set<String> = ["l", "m", "n"]

    /// 几何顶点前缀（长词优先，匹配后其后的孤立字母合并大写）。
    private static let uppercaseGeometryPrefixes: [String] = [
        "直角三角形", "等腰三角形", "等边三角形", "全等三角形", "相似三角形", "锐角三角形", "钝角三角形",
        "平行四边形", "角平分线", "三角形", "四边形", "正方形", "长方形", "多边形", "五边形", "六边形",
        "对角线", "中垂线", "抛物线", "双曲线", "Rt△",
        "矩形", "菱形", "梯形", "线段", "射线", "向量", "平面", "直径", "半径", "切线", "垂线", "中线",
        "交点", "中点", "顶点", "端点", "焦点", "圆心", "垂足", "动点", "定点", "椭圆", "连接", "连结",
        "△", "∠", "⊙", "点", "角", "弧", "弦", "边", "棱", "面", "圆"
    ]

    /// 坐标引导词（长词优先）。
    private static let coordinateTriggers: [String] = [
        "的坐标为", "的坐标是", "坐标为", "坐标是", "移动到", "平移到", "移到", "放到", "定在", "落在",
        "经过点", "经过", "过点", "坐标", "定点", "动点", "交点", "中点", "圆心"
    ]

    // MARK: - 阶段实现

    private static func normalizeBasicWhitespace(_ input: String) -> String {
        var s = input
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: " ")
        s = replaceRegex(in: s, pattern: #" {2,}"#, with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeParenthesizedFunctions(_ input: String) -> String {
        var s = input
        // 统一全角括号在单字母函数周围的写法：`f（x）` / `f ( x )` → `f(x)`
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])([fghFGH])\s*[（(]\s*([xyztunabXYZTUNAB])\s*[）)]"#,
            transform: { match in
                let fn = match[1].lowercased()
                let arg = match[2].lowercased()
                return "\(fn)(\(arg))"
            }
        )
        // `f'( x )` / `f’（x）` → `f'(x)`
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])([fghFGH])\s*['’′]\s*[（(]\s*([xyztunabXYZTUNAB])\s*[）)]"#,
            transform: { match in
                "\(match[1].lowercased())'(\(match[2].lowercased()))"
            }
        )
        return s
    }

    private static func normalizeMathOperators(_ input: String) -> String {
        var s = input
        // `Sin x` / `SIN  x` / `Cos x` / `Tan x` / `Log x` / `Ln x` → 小写标准函数名
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])(sin|cos|tan|cot|sec|csc|log|ln)\s+([xyzXYZθθαβγ])(?![A-Za-z])"#,
            options: [.caseInsensitive],
            transform: { match in
                let op = match[1].lowercased()
                let v = match[2].lowercased()
                return "\(op) \(v)"
            }
        )
        // `x 的平方` / `X 的平方` → `x 的平方`；`x 轴` / `X轴` → `x 轴`
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])([XYZxyz])\s*(的平方|的立方|的导数|轴)"#,
            transform: { match in
                let v = match[1].lowercased()
                let tail = match[2]
                return tail == "轴" ? "\(v) 轴" : "\(v) \(tail)"
            }
        )
        return s
    }

    private static func applyContextualHomophoneCorrections(
        _ input: String,
        hints: ContextHintProfile
    ) -> String {
        var s = input

        // 1) 微积分语境下 “倒数” → “导数”（例如“求 f(x) 的倒数”、“函数倒数”、“一阶倒数”或上下文提示了“导数”）
        let hasCalculusCue = hints.chineseTerms.contains("导数")
            || s.contains("函数")
            || s.contains("f(x)") || s.contains("f x") || s.contains("f括号x")
            || s.contains("一阶") || s.contains("二阶") || s.contains("偏") || s.contains("求导")
        if hasCalculusCue && s.contains("倒数") {
            s = replaceRegex(
                in: s,
                pattern: #"(函数|的|一阶|二阶|三阶|偏)倒数"#,
                with: "$1导数"
            )
        }

        // 2) 中文带口音/音译常见数学字母短语（无歧义多字音译）：
        //    `艾弗艾克斯` / `埃弗艾克斯` / `艾夫艾克斯` → `f(x)`；孤立 `艾克斯` / `爱克斯` / `埃克斯` → `x`
        s = replaceRegex(
            in: s,
            pattern: #"(?:艾弗|埃弗|艾夫)\s*(?:括号\s*)?(?:艾克斯|爱克斯|埃克斯|[xX])"#,
            with: "f(x)"
        )
        s = replaceRegex(
            in: s,
            pattern: #"(?:艾克斯|爱克斯|埃克斯)"#,
            with: "x"
        )

        // 3) 几何点/线段/三角形中字母 `B` 被口音听写为“比”（仅在紧邻 A/C/D 且后非数字/比例/比较时还原）
        s = replaceRegex(
            in: s,
            pattern: #"(三角形|四边形|线段|射线|直线|角|△|∠)\s*([A-Za-z])比([A-Za-z])(?![A-Za-z])"#,
            transform: { groups in
                let prefix = groups[1]
                let sep = prefixNeedsLeadingSpace(prefix) ? " " : ""
                return "\(prefix)\(sep)\(groups[2].uppercased())B\(groups[3].uppercased())"
            }
        )
        s = replaceRegex(
            in: s,
            pattern: #"(三角形|四边形|线段|射线|直线|角|△|∠)\s*([AaCcDd])比(?=$|[\u4E00-\u9FFF，。、；：！？\s])(?!例|较|值|率|分|重|\d)"#,
            transform: { groups in
                let prefix = groups[1]
                let sep = prefixNeedsLeadingSpace(prefix) ? " " : ""
                return "\(prefix)\(sep)\(groups[2].uppercased())B"
            }
        )

        // 4) 带口音中文里“点 P 到线段/直线/平面”被误识为“点皮道”
        s = replaceRegex(
            in: s,
            pattern: #"(点)\s*(?:批|皮)\s*道(?=\s*(?:线段|直线|射线|平面|圆|点|三角形))"#,
            with: "$1 P 到"
        )

        // 5) 带口音中文里“点 P/A/B/C/D/O/Q”被误识为单字同音汉字（仅在几何点语境触发）
        let pointHomophones: [(char: Character, homophones: [String])] = [
            ("P", ["批", "皮", "屁", "辟"]),
            ("A", ["哎", "诶", "唉"]),
            ("B", ["必", "毕"]),
            ("C", ["西", "系"]),
            ("D", ["低"]),
            ("O", ["偶", "欧"]),
            ("Q", ["秋"])
        ]
        for entry in pointHomophones {
            let allowWithoutHint = (entry.char == "P")
            guard allowWithoutHint || hints.hintedUppercasePoints.contains(entry.char) else { continue }
            let joined = entry.homophones.joined(separator: "|")
            // 仅在“把点<同音>移到/放到/坐标”或“点<同音>(的坐标|移到|和点|到)”这类极明确几何语境下替换
            let pattern = #"(把点|点)\s*(?:"# + joined + #")(?=\s*(?:移到|移动到|平移到|放到|定在|的坐标|坐标|到|和点|与点|在|$|，|。))"#
            s = replaceRegex(in: s, pattern: pattern, with: "$1 \(entry.char) ")
        }

        return s
    }

    private static func normalizeSpokenFunctions(_ input: String) -> String {
        var s = input

        // 1) `f 一撇 x` / `f 撇 x` / `f prime x` / `f撇括号x` → `f'(x)`
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])([fghFGH])\s*(?:一撇|撇|prime)\s*(?:括号|of)?\s*([xyztunXYZTUN])(?![A-Za-z])"#,
            options: [.caseInsensitive],
            transform: { match in
                "\(match[1].lowercased())'(\(match[2].lowercased()))"
            }
        )

        // 2) `f括号x` / `f 括号 x` / `f of x` → `f(x)`
        s = replaceRegex(
            in: s,
            pattern: #"(?<![A-Za-z])([fghFGH])\s*(?:括号|左括号|of)\s*([xyztunabXYZTUNAB])(?:\s*右括号)?(?![A-Za-z])"#,
            options: [.caseInsensitive],
            transform: { match in
                "\(match[1].lowercased())(\(match[2].lowercased()))"
            }
        )

        // 3) 中文数学语境下的 `f x` / `g x` / `f t` → `f(x)` / `g(x)` / `f(t)`
        // 仅当前面是句首/中文/标点/空格，且后面是中文/标点/运算符/句尾（绝不误伤纯英文句子）
        s = replaceRegex(
            in: s,
            pattern: #"(^|[\u4E00-\u9FFF，。、；：！？=+×÷\-（(]\s*)([fghFGH])\s+([xyztXYZT])(?=$|\s*[\u4E00-\u9FFF，。、；：！？=+×÷\-）)])"#,
            transform: { match in
                "\(match[1])\(match[2].lowercased())(\(match[3].lowercased()))"
            }
        )

        return s
    }

    private static func normalizeGeometryPrefixes(
        _ input: String,
        hints: ContextHintProfile
    ) -> String {
        var s = input

        // 1) 特殊处理 `直线`：
        // - `直线 l` / `直线 L` / `直线 m` / `直线 n`（带可选数字下标如 `l1`）保持小写 `直线 l`
        // - `直线 a b` / `直线 ab`（2 个字母）合并为大写 `直线 AB`
        s = replaceRegex(
            in: s,
            pattern: #"直线\s*([A-Za-z])\s*([A-Za-z])(?![A-Za-z])"#,
            transform: { match in
                let a = match[1].uppercased()
                let b = match[2].uppercased()
                return "直线 \(a)\(b)"
            }
        )
        s = replaceRegex(
            in: s,
            pattern: #"直线\s*([lmnLMN])(\d?)(?![A-Za-z])"#,
            transform: { match in
                let letter = match[1].lowercased()
                let digit = match[2]
                return "直线 \(letter)\(digit)"
            }
        )
        // `直线 a`（非 l/m/n 且非两字母时，若画布提示小写则保持小写，否则若非英文单词则按提示）
        s = replaceRegex(
            in: s,
            pattern: #"直线\s*([A-Za-z])(?![A-Za-z])"#,
            transform: { match in
                let raw = match[1]
                let lower = raw.lowercased()
                if lowercaseLineLetters.contains(lower) {
                    return "直线 \(lower)"
                }
                if let hinted = hints.caseByLowercased[lower], hinted.count == 1 {
                    return "直线 \(hinted)"
                }
                return "直线 \(raw)"
            }
        )

        // 2) 其余几何前缀（三角形 / 线段 / 角 / 四边形 / 点 / 向量 / 平面 / 连接 等）
        let prefixAlternation = uppercaseGeometryPrefixes
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")

        // 2a) 前缀 + 2~4 个由空格/顿号/逗号分隔的单字母（如 `三角形 a b c` / `线段 a b` / `角 a, b, c`）
        let spacedLettersPattern = "(" + prefixAlternation + #")\s*([A-Za-z])(?:\s*[,，、\s]\s*([A-Za-z])){1,3}(?![A-Za-z])"#
        s = replaceRegexWithFullMatch(in: s, pattern: spacedLettersPattern) { full, groups in
            let prefix = groups[1]
            let tail = String(full.dropFirst(prefix.count))
            let letters = tail.filter { $0.isASCII && $0.isLetter }.uppercased()
            // 保护：`点 a book` 不会命中因为后面有 `(?![A-Za-z])`；若前缀是单字“点”且有 2+ 字母仍按需判断
            if letters.count >= 2 && letters.count <= 4 {
                let sep = prefixNeedsLeadingSpace(prefix) ? " " : ""
                return "\(prefix)\(sep)\(letters)"
            }
            return full
        }

        // 2b) 前缀 + 连续 2~4 个英文字母（如 `三角形 abc` / `线段 ab` / `角 abc`），排除常见英文词
        let compactLettersPattern = "(" + prefixAlternation + #")\s*([a-zA-Z]{2,4})(?![A-Za-z])"#
        s = replaceRegex(in: s, pattern: compactLettersPattern) { groups in
            let prefix = groups[1]
            let token = groups[2]
            if protectedShortEnglishWords.contains(token.lowercased()) && !hints.caseByLowercased.keys.contains(token.lowercased()) {
                return "\(prefix) \(token)"
            }
            let sep = prefixNeedsLeadingSpace(prefix) ? " " : ""
            return "\(prefix)\(sep)\(token.uppercased())"
        }

        // 2c) 前缀 + 单个字母 + 可选数字下标（如 `点 p` → `点 P`、`角 a` → `角 A`、`点 p 1` → `点 P1`）
        let singleLetterPattern = "(" + prefixAlternation + #")\s*([A-Za-z])(?:\s*([0-9])(?!\s*[0-9,，]))?(?![A-Za-z])"#
        s = replaceRegex(in: s, pattern: singleLetterPattern) { groups in
            let prefix = groups[1]
            let letter = groups[2]
            let subDigit = groups.count > 3 ? groups[3] : ""
            // 保护：如果原句是 “点 a book” 之类的英文词，前面已靠 `(?![A-Za-z])` 拦截单字母后的连续字母，
            // 再检查 `x`/`y`/`z` 在 “点 x” 等一般不会指坐标轴（坐标轴是 `x 轴`），但 “点 p” 必然是顶点 `P`
            let sep = prefixNeedsLeadingSpace(prefix) ? " " : ""
            return "\(prefix)\(sep)\(letter.uppercased())\(subDigit)"
        }

        // 2d) `<字母>点`（如 `把p点移到` / `过a点` → `把 P 点移到` / `过 A 点`，跳过 `一点` 等汉字）
        s = replaceRegex(
            in: s,
            pattern: #"(^|[\u4E00-\u9FFF，。、；：\s])([a-zA-Z])点"#,
            transform: { groups in
                let before = groups[1]
                let letter = groups[2].uppercased()
                let pad = before.isEmpty || before.hasSuffix(" ") ? "" : " "
                return "\(before)\(pad)\(letter) 点"
            }
        )

        return s
    }

    private static func normalizeStandaloneChineseContextLetters(
        _ input: String,
        hints: ContextHintProfile
    ) -> String {
        var s = input

        // 仅当整段文本包含中文字符时，才将中文语境中孤立的 2~4 个单字母序列合并大写
        // （如 `求 a b 的长度` → `求 AB 的长度`，`a b 平行于 c d` → `AB 平行于 CD`；
        // 但 `I have a book`、`a good idea` 等不含中文或紧邻多字母英文词时完全不触碰）。
        guard s.unicodeScalars.contains(where: isCJK) else {
            return s
        }

        // 匹配：前导是句首/中文/标点/空格，中间是 2~4 个以空格分隔的单字母，后继是句尾/中文/标点/空格（且不能紧跟多字母英文词）
        let pattern = #"(^|[\u4E00-\u9FFF，。、；：！？（(]\s*)([A-Za-z](?:\s+[A-Za-z]){1,3})(?=$|\s*(?:[\u4E00-\u9FFF，。、；：！？）)=+×÷\-]|$))"#
        s = replaceRegex(in: s, pattern: pattern) { groups in
            let prefix = groups[1]
            let lettersRaw = groups[2]
            let parts = lettersRaw.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 && parts.count <= 4 && parts.allSatisfy({ $0.count == 1 }) else {
                return "\(prefix)\(lettersRaw)"
            }
            // 若是 `f x` / `g x` / `h x` 已在前面转为 `f(x)`；若像 `x y` 紧跟 `平面`/`轴` 保持原样或合并？
            // 若画布提示里全是小写（如 `l m`），保留提示大小写
            let lowerJoined = parts.joined().lowercased()
            if let hinted = hints.caseByLowercased[lowerJoined] {
                return "\(prefix)\(hinted)"
            }
            // `a b c` → `ABC`
            return "\(prefix)\(parts.joined().uppercased())"
        }

        // “连接 A 和 B” / “过 a 和 b” 中单独被中文包围的单字母（且不是 x/y/z/t/n/k 等常见代数变量）
        let geomPairPattern = #"(连接|连结|过|从|到|与|和)\s*([a-hj-mp-wA-HJ-MP-W])\s*(和|与|到)\s*([a-hj-mp-wA-HJ-MP-W])(?=$|\s*[\u4E00-\u9FFF，。、；：！？])"#
        s = replaceRegex(in: s, pattern: geomPairPattern) { groups in
            let w1 = groups[1]
            let c1 = groups[2].uppercased()
            let mid = groups[3]
            let c2 = groups[4].uppercased()
            return "\(w1) \(c1) \(mid) \(c2)"
        }

        return s
    }

    private static func normalizeCoordinates(_ input: String) -> String {
        var s = input

        // 1) 显式口语“逗号”连接两个数字：`3 逗号 4` / `三逗号四` / `负2逗号5` → `3, 4` / `-2, 5`
        s = replaceRegex(
            in: s,
            pattern: #"(-?\d+(?:\.\d+)?|[负\-]?[零一二两三四五六七八九十]+)\s*逗号\s*(-?\d+(?:\.\d+)?|[负\-]?[零一二两三四五六七八九十]+)"#,
            transform: { groups in
                let x = chineseOrArabicNumberToString(groups[1]) ?? groups[1]
                let y = chineseOrArabicNumberToString(groups[2]) ?? groups[2]
                return "\(x), \(y)"
            }
        )

        // 2) 坐标引导词后紧跟两个数字（空格、中英文逗号或顿号分隔，尚未加括号）：
        // 如 `把点 P 移到 3 4` / `把点 P 移到 3, 4` / `把点 P 移到 3，4` / `坐标是 -1 2.5` → `把点 P 移到 (3, 4)`
        let triggerAlt = coordinateTriggers
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")

        // 先规范化已带全角或多余空格的括号坐标：`移到（3， 4）` → `移到 (3, 4)`
        let existingParenPattern = "(" + triggerAlt + #")\s*[（(]\s*(-?\d+(?:\.\d+)?)\s*[,，、\s]\s*(-?\d+(?:\.\d+)?)\s*[）)]"#
        s = replaceRegex(in: s, pattern: existingParenPattern) { groups in
            "\(groups[1]) (\(groups[2]), \(groups[3]))"
        }

        // 未带括号的二维坐标：`移到 3 4` / `移到 3, 4` / `移到 3，4` → `移到 (3, 4)`
        // 注意：若第二个数字紧跟量词（如“个”“厘米”“米”“倍”“次”“题”）则不视为坐标！
        let bareCoordPattern = "(" + triggerAlt + #")\s*(-?\d+(?:\.\d+)?)\s*(?:[,，、]\s*|\s+)(-?\d+(?:\.\d+)?)(?!\s*(?:\d|个|厘米|毫米|分米|米|千米|度|倍|次|题|页|秒|分|小时|元|块|点|项|条|步))"#
        s = replaceRegex(in: s, pattern: bareCoordPattern) { groups in
            "\(groups[1]) (\(groups[2]), \(groups[3]))"
        }

        return s
    }

    private static func applyHintCaseCorrections(
        _ input: String,
        hints: ContextHintProfile
    ) -> String {
        guard !hints.exactSymbols.isEmpty else { return input }
        var s = input

        // 仅针对画布中出现的符号（如 `P`, `Q`, `ABC`, `l`, `f(x)`），在非英文单词边界下对齐大小写
        for symbol in hints.exactSymbols {
            let lower = symbol.lowercased()
            // 保护常规英文高频词（除非它本身含括号如 `f(x)`）
            if protectedShortEnglishWords.contains(lower) && !symbol.contains("(") {
                continue
            }
            guard let target = hints.caseByLowercased[lower] else { continue }
            guard target.count <= 6 else { continue }

            let escaped = NSRegularExpression.escapedPattern(for: lower)
            // 单字母仅在两侧都不是英文字母、且前后至少一侧是中文/标点/边界时纠正，避免干扰纯英文语句
            if target.count == 1 {
                guard s.unicodeScalars.contains(where: isCJK) else { continue }
                let pattern = #"(^|[\u4E00-\u9FFF，。、；：！？（(\s])("# + escaped + #")(?=$|[\u4E00-\u9FFF，。、；：！？）)\s])"#
                s = replaceRegex(in: s, pattern: pattern, options: [.caseInsensitive]) { groups in
                    let before = groups[1]
                    let matched = groups[2]
                    // 跳过 `a book` 类场景：若后面实际跟着英文单词，前面的 lookahead 已拦截
                    // 跳过 `直线 l`：如果画布有大写 `L` 但句子明确写着 `直线 l`，不强改直线名
                    if target == "L" && before.hasSuffix("直线 ") {
                        return "\(before)\(matched)"
                    }
                    return "\(before)\(target)"
                }
            } else {
                let pattern = #"(?<![A-Za-z])("# + escaped + #")(?![A-Za-z])"#
                s = replaceRegex(in: s, pattern: pattern, options: [.caseInsensitive]) { _ in
                    target
                }
            }
        }
        return s
    }

    private static func finalizeSpacing(_ input: String) -> String {
        var s = input
        // 清理中文标点前的多余空格（保留中文与英文/数字/括号间的自然空格）
        s = replaceRegex(in: s, pattern: #"\s+([，。、；：！？）])"#, with: "$1")
        s = replaceRegex(in: s, pattern: #"([（])\s+"#, with: "$1")
        s = replaceRegex(in: s, pattern: #" {2,}"#, with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 辅助工具

    private static func prefixNeedsLeadingSpace(_ prefix: String) -> Bool {
        // 数学符号前缀 `△` / `∠` / `⊙` / `Rt△` 紧贴顶点不加空格（如 `△ABC`、`∠ABC`）；汉字前缀加 1 个空格（如 `三角形 ABC`、`点 P`）
        switch prefix {
        case "△", "∠", "⊙", "Rt△":
            return false
        default:
            return true
        }
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func extractASCIISymbols(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"[A-Za-z](?:\([A-Za-z]\))?|[A-Za-z]{2,6}"#) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.map { ns.substring(with: $0.range) }
    }

    private static func chineseOrArabicNumberToString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if Double(trimmed) != nil {
            return trimmed
        }
        var negative = false
        var body = trimmed
        if body.hasPrefix("负") || body.hasPrefix("-") {
            negative = true
            body = String(body.dropFirst())
        }
        let digitMap: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        guard !body.isEmpty else { return nil }
        let value: Int
        if body == "十" {
            value = 10
        } else if body.contains("十") {
            let parts = body.split(separator: "十", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let tens: Int
            if parts[0].isEmpty {
                tens = 1
            } else if parts[0].count == 1, let ch = parts[0].first, let d = digitMap[ch] {
                tens = d
            } else {
                return nil
            }
            let ones: Int
            if parts[1].isEmpty {
                ones = 0
            } else if parts[1].count == 1, let ch = parts[1].first, let d = digitMap[ch] {
                ones = d
            } else {
                return nil
            }
            value = tens * 10 + ones
        } else if body.count == 1, let ch = body.first, let d = digitMap[ch] {
            value = d
        } else {
            return nil
        }
        return negative ? "-\(value)" : "\(value)"
    }

    private static func replaceRegex(
        in input: String,
        pattern: String,
        with template: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return input
        }
        let range = NSRange(location: 0, length: (input as NSString).length)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func replaceRegex(
        in input: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        transform: ([String]) -> String
    ) -> String {
        replaceRegexWithFullMatch(in: input, pattern: pattern, options: options) { _, groups in
            transform(groups)
        }
    }

    private static func replaceRegexWithFullMatch(
        in input: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        transform: (_ fullMatch: String, _ groups: [String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let result = NSMutableString(string: input)
        for match in matches.reversed() {
            var groups: [String] = []
            groups.reserveCapacity(match.numberOfRanges)
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                if r.location != NSNotFound {
                    groups.append(ns.substring(with: r))
                } else {
                    groups.append("")
                }
            }
            let replacement = transform(groups[0], groups)
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }
}
