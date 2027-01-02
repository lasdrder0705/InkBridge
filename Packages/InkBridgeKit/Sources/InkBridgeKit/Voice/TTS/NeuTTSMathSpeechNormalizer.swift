import Foundation

// MARK: - 面向 NeuTTS 中英同音色分段合成的结构化片段类型

/// 单个待读标准英文字母及其在原文中的精确 UTF-16 区间。
public struct NeuTTSLetterUnit: Equatable, Hashable, Sendable {
    /// 大写 ASCII 单字母（`A`..`Z`），用于零延迟检索同音色 26 字母音频库。
    public let uppercaseLetter: Character
    /// 原文 UTF-16 范围（`NSRange`），供词级时间戳精确回映至原文。
    public let rawUTF16Range: NSRange

    public init(uppercaseLetter: Character, rawUTF16Range: NSRange) {
        self.uppercaseLetter = uppercaseLetter
        self.rawUTF16Range = rawUTF16Range
    }
}

/// 单个紧随字母后的编号/下标中文数字（`0`..`9`）及其在原文中的精确 UTF-16 区间。
public struct NeuTTSDigitUnit: Equatable, Hashable, Sendable {
    /// ASCII 单数字字符（`0`..`9`），用于零延迟检索同音色 0~9 稳态中文数字库。
    public let digit: Character
    /// 中文单字读法（`零`..`九`）。
    public let spokenChinese: String
    /// 原文 UTF-16 范围（`NSRange`），供词级时间戳精确回映至原文。
    public let rawUTF16Range: NSRange

    public init(digit: Character, spokenChinese: String, rawUTF16Range: NSRange) {
        self.digit = digit
        self.spokenChinese = spokenChinese
        self.rawUTF16Range = rawUTF16Range
    }
}

/// 面向 NeuTTS 同音色双语伴侣分段合成的结构化语音片段。
public enum NeuTTSSpeechSegment: Equatable, Hashable, Sendable {
    /// 中文正文与数学口语片段（交由中文参考音色 `zh` 模式合成），保留原文 UTF-16 范围及子段可逆映射。
    case chinese(spoken: String, rawUTF16Range: NSRange, mappingSegments: [LessonTextMappingSegment])
    /// 一个或多个标准英文字母（交由同音色英文伴侣 26 字母零延迟库 0ms 取样拼接）；`trailingPauseMs` 为尾随柔和停顿。
    case englishLetters(letters: [NeuTTSLetterUnit], trailingPauseMs: Int)
    /// 紧随英文字母后的编号/下标单数字序列（如 `B2`/`A₁`/`x1`/`P2` 中的数字），
    /// 交由同音色 0~9 稳态中文数字库 0ms 取样拼接；`leadingPauseMs` / `trailingPauseMs` 为前后清晰气口停顿。
    case chineseDigits(digits: [NeuTTSDigitUnit], leadingPauseMs: Int, trailingPauseMs: Int)
    /// 常见多字母英文专词或英文短语（如 `iPad`/`Swift`/`Python`/`API`，交由同音色英文伴侣 `.mtv` `en` 模式动态合成）。
    case englishPhrase(phrase: String, rawUTF16Range: NSRange, trailingPauseMs: Int)
}

// MARK: - 数学与英文字母双语口播规范化器（零中文拟音 + 同音色中英分段 + 可逆 UTF-16 映射）

/// 面向中文数学教学与中英混排朗读的专用规范化器与分段路由器。
///
/// 架构原则（经 NeuTTS Mini 1 真音频与 SenseVoice ASR 实测验证）：
/// 1. **彻底废除中文拟音汉字**（不再把 `F/H/L/M/R/S/W/X/Z` 转写为割裂的“艾弗/艾奇/艾勒/艾姆/艾尔/艾斯/达不溜/艾克斯/贼”），
///    改由 `segmentForNeuTTS(_:)` 将单字母与几何顶点串路由至 `.englishLetters`，由同音色英文伴侣 26 字母库零延迟标准读出；
/// 2. **保留全部数学与物理语境拦截**：
///    - 数学项 `2x`→`二倍` + `X`、`3F`→`三` + `F`、`3A`→`三` + `A`、`2m`→`二倍` + `M`，杜绝 `ChineseUnits` 误判安培/米；
///    - 真实物理单位（`5kg`/`10cm`/`30km`/`10 m/s`/计量语境下 `身高长5m`、`电流3A`）完整按中文单位读出；
///    - `f(x)`→`[F, X]`、`f'(x)`→`[F]` + `撇` + `[X]`、`A₁B₁C₁`→`[A]+一+[B]+一+[C]+一`、`|AB|`→`[A, B]+的长度`、`(x, y)`→`[X]+逗号+[Y]`；
///    - `A - B` / `x - y` 中的连字符显式转为 `减`，避免 `ChineseRanges` 误读为 `到`；
///    - `△`/`∠`/`⊥`/`∥`/`≤`/`≥`/`≠`/`≈`/`√`/希腊字母与数学函数词（`sin`/`cos`/`tan`/`log`/`ln`/`lim` 等）全部口语化为自然中文；
/// 3. **常见多字母英文专词**（`iPad`/`Swift`/`Python`/`API` 等）路由至 `.englishPhrase` 交由同音色英文伴侣 `.mtv` 动态合成；
/// 4. **可逆 `raw ↔ spoken` UTF-16 映射**：`normalizeForLesson(_:target:)` 与 `segmentForNeuTTS(_:)` 共用同一套词法解析器，
///    确保 AI 讲题 `[#a1]` Sync-Beat 边说边画与逐字高亮毫秒级严丝合缝。
public enum NeuTTSMathSpeechNormalizer: Sendable {

    /// 目标播报引擎类型。
    public enum TargetEngine: String, Sendable {
        /// NeuTTS Mini 1 本地神经引擎（保留拉丁字母并空格分隔几何顶点，由分段路由器交给同音色英文伴侣标准朗读）。
        case neuTTSChinese
        /// 系统 `AVSpeechSynthesizer` 中文语音兜底（将连续大写字母拆为空格分隔防拼读成英文词，保留系统可读拉丁字母）。
        case systemVoice
    }

    /// 常见数学函数词白名单（严禁逐字母拆读，统一读标准中文数学名）。
    public static let mathFunctionWords: [String: String] = [
        "arcsin": "反正弦",
        "arccos": "反余弦",
        "arctan": "反正切",
        "arccot": "反余切",
        "sinh": "双曲正弦",
        "cosh": "双曲余弦",
        "tanh": "双曲正切",
        "sin": "正弦",
        "cos": "余弦",
        "tan": "正切",
        "cot": "余切",
        "csc": "余割",
        "log": "对数",
        "lg": "常用对数",
        "ln": "自然对数",
        "lim": "极限",
        "exp": "指数",
        "max": "最大值",
        "min": "最小值",
        "mod": "模",
        "gcd": "最大公约数",
        "lcm": "最小公倍数",
        "det": "行列式"
    ]

    /// 真实多字符物理/信息单位白名单（跟在数字后始终按真实中文单位朗读，不拆成字母）。
    private static let multiCharPhysicalUnits: [(token: String, spoken: String)] = [
        ("km/h", "千米每小时"), ("km/s", "千米每秒"), ("m/s", "米每秒"),
        ("cm²", "平方厘米"), ("cm2", "平方厘米"), ("mm²", "平方毫米"), ("mm2", "平方毫米"),
        ("dm²", "平方分米"), ("dm2", "平方分米"), ("km²", "平方千米"), ("km2", "平方千米"),
        ("cm³", "立方厘米"), ("cm3", "立方厘米"), ("mm³", "立方毫米"), ("mm3", "立方毫米"),
        ("dm³", "立方分米"), ("dm3", "立方分米"), ("km³", "立方千米"), ("km3", "立方千米"),
        ("kWh", "千瓦时"), ("GHz", "吉赫兹"), ("MHz", "兆赫兹"), ("kHz", "千赫兹"),
        ("kPa", "千帕"), ("kcal", "千卡"), ("ppm", "百万分之"),
        ("°C", "摄氏度"), ("°F", "华氏度"), ("°K", "开尔文"),
        ("km", "千米"), ("KM", "千米"), ("cm", "厘米"), ("CM", "厘米"),
        ("mm", "毫米"), ("dm", "分米"), ("kg", "千克"), ("KG", "千克"),
        ("mg", "毫克"), ("MG", "毫克"), ("mL", "毫升"), ("ml", "毫升"),
        ("kV", "千伏"), ("mV", "毫伏"), ("mA", "毫安"), ("kW", "千瓦"), ("MW", "兆瓦"),
        ("Hz", "赫兹"), ("TB", "太字节"), ("GB", "吉字节"), ("MB", "兆字节"), ("KB", "千字节"),
        ("ms", "毫秒"), ("dB", "分贝"), ("db", "分贝"), ("kJ", "千焦"),
        ("m²", "平方米"), ("m³", "立方米")
    ]

    /// 明确触发单字母物理单位语境的前置计量词（仅在紧邻此类语境时才将 `5m`/`3A` 读作米/安培）。
    private static let measurementLeadHints: [String] = [
        "长", "宽", "高", "深", "厚", "距", "距离", "海拔", "身高", "周长", "半径", "直径",
        "重", "质量", "净重", "载重", "电流", "电压", "功率", "容积", "容量", "电量", "用时", "耗时"
    ]

    private static let singleCharPhysicalUnits: [Character: String] = [
        "m": "米", "g": "克", "t": "吨", "L": "升", "l": "升",
        "V": "伏", "A": "安培", "W": "瓦"
    ]

    private static let subscriptDigits: [Character: String] = [
        "₀": "零", "₁": "一", "₂": "二", "₃": "三", "₄": "四",
        "₅": "五", "₆": "六", "₇": "七", "₈": "八", "₉": "九"
    ]

    private static let subscriptToASCIIDigit: [Character: Character] = [
        "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
        "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9"
    ]

    private static let asciiDigitToChinese: [Character: String] = [
        "0": "零", "1": "一", "2": "二", "3": "三", "4": "四",
        "5": "五", "6": "六", "7": "七", "8": "八", "9": "九"
    ]

    /// 常见不应拆成“字母+几何下标”的固定字母数字专词/编码（小写索引）。
    private static let preservedAlphanumericPhrases: Set<String> = [
        "mp3", "mp4", "k12", "h5", "ps5", "ps4", "utf8", "h264", "h265",
        "b2b", "c2c", "o2o", "http2", "http3", "webgl2", "covid19", "gpt4", "gpt5"
    ]

    private static let superscriptDigits: [Character: String] = [
        "⁰": "零", "¹": "一", "²": "二", "³": "三", "⁴": "四",
        "⁵": "五", "⁶": "六", "⁷": "七", "⁸": "八", "⁹": "九"
    ]

    private static let latexCommands: [String: String] = [
        "alpha": "阿尔法", "beta": "贝塔", "gamma": "伽马",
        "delta": "德尔塔", "Delta": "德尔塔", "theta": "西塔",
        "lambda": "兰姆达", "omega": "欧米伽", "Omega": "欧米伽",
        "pi": "派", "sigma": "西格玛", "Sigma": "西格玛",
        "phi": "斐", "mu": "缪", "kappa": "卡帕", "rho": "柔",
        "infty": "无穷大", "angle": "角", "triangle": "三角形",
        "perp": "垂直于", "parallel": "平行于", "cong": "全等于", "sim": "相似于",
        "leq": "小于等于", "le": "小于等于", "geq": "大于等于", "ge": "大于等于",
        "neq": "不等于", "ne": "不等于", "approx": "约等于",
        "times": "乘以", "cdot": "乘", "div": "除以", "pm": "正负", "mp": "负正",
        "rightarrow": "到", "to": "趋近于", "Rightarrow": "推出", "Leftrightarrow": "等价于",
        "sqrt": "根号", "sin": "正弦", "cos": "余弦", "tan": "正切", "cot": "余切",
        "log": "对数", "ln": "自然对数", "lg": "常用对数", "lim": "极限",
        "therefore": "所以", "because": "因为", "in": "属于", "notin": "不属于",
        "subset": "真包含于", "subseteq": "包含于", "cup": "并", "cap": "交",
        "emptyset": "空集", "forall": "对任意", "exists": "存在",
        "left": "", "right": "", "cdotp": "乘", "quad": " ", "qquad": " "
    ]

    private static let singleSymbolSpeech: [Character: String] = [
        "∠": "角", "∡": "角", "△": "三角形", "Δ": "德尔塔",
        "⊥": "垂直于", "⟂": "垂直于", "∥": "平行于",
        "≌": "全等于", "≅": "全等于", "∽": "相似于",
        "≤": "小于等于", "≥": "大于等于", "≠": "不等于", "≈": "约等于",
        "⇔": "等价于", "⇒": "推出", "→": "到",
        "×": "乘以", "÷": "除以", "±": "正负", "°": "度", "∞": "无穷大",
        "√": "根号", "⊙": "圆", "−": "减",
        "α": "阿尔法", "β": "贝塔", "γ": "伽马", "δ": "德尔塔",
        "θ": "西塔", "λ": "兰姆达", "π": "派", "σ": "西格玛",
        "ω": "欧米伽", "φ": "斐", "μ": "缪", "κ": "卡帕",
        "∴": "所以", "∵": "因为", "∈": "属于", "∉": "不属于",
        "⊂": "真包含于", "⊆": "包含于", "∪": "并", "∩": "交",
        "∅": "空集", "∀": "对任意", "∃": "存在"
    ]

    /// 需要整体送入英文伴侣 `.mtv` 动态朗读的常见多字母英文专词 / 专有缩写（小写索引）。
    private static let preservedEnglishPhrases: Set<String> = [
        "ipad", "iphone", "ipados", "macos", "ios", "apple", "pencil",
        "inkbridge", "owlluna", "neutts", "sensevoice", "sherpa",
        "gemini", "openai", "deepseek", "kimi", "claude", "ollama",
        "python", "swift", "github", "google", "notability", "goodnotes",
        "html", "json", "http", "https", "markdown", "latex",
        "api", "sdk", "url", "wifi", "nasa", "coreml"
    ]

    // MARK: - 公开入口

    /// 将原始中文/数学/中英混排文本规范化为纯净口语文本（保留拉丁字母与空格分隔，零中文拟音）。
    public static func normalizeForNeuTTS(_ rawText: String) -> String {
        normalizeForLesson(rawText, target: .neuTTSChinese).spokenText
    }

    /// 将原始文本规范化为适合系统 `AVSpeechSynthesizer` 中文语音兜底的文本（拆分连续几何顶点防英文拼读）。
    public static func normalizeForSystemVoice(_ rawText: String) -> String {
        normalizeForLesson(rawText, target: .systemVoice).spokenText
    }

    /// 将原始文本解析为供 `NeuTTSLocalEngine` 同音色中英分段合成的结构化片段序列。
    public static func segmentForNeuTTS(_ rawText: String) -> [NeuTTSSpeechSegment] {
        guard !rawText.isEmpty else { return [] }
        let atoms = parseAtoms(rawText)
        return buildSpeechSegments(from: atoms)
    }

    /// 可逆数学与字母口播规范化（供 `LessonSpeechNormalizer`、`LessonAudioPlaybackEngine` 共用），
    /// 严格维护每一段 `rawUTF16Range ↔ spokenUTF16Range` 映射以保证逐词高亮与 `[#a1]` Sync-Beat 精准对齐。
    public static func normalizeForLesson(
        _ rawText: String,
        target: TargetEngine = .neuTTSChinese
    ) -> NormalizedLessonSpeech {
        guard !rawText.isEmpty else {
            return NormalizedLessonSpeech(rawText: "", spokenText: "", segments: [])
        }
        let atoms = parseAtoms(rawText)
        return buildNormalizedLessonSpeech(rawText: rawText, atoms: atoms, target: target)
    }

    // MARK: - 内部统一词法解析（Atom 流：同时驱动 NormalizedLessonSpeech 与 [NeuTTSSpeechSegment]）

    private enum ParsedAtom {
        case chinese(text: String, rawStartUTF16: Int, rawEndUTF16: Int)
        case letter(upper: Character, display: Character, rawStartUTF16: Int, rawEndUTF16: Int)
        case subscriptDigit(digit: Character, chinese: String, fromUnicodeSubscript: Bool, rawStartUTF16: Int, rawEndUTF16: Int)
        case englishPhrase(word: String, rawStartUTF16: Int, rawEndUTF16: Int)
        case pauseBoundary(ms: Int, rawStartUTF16: Int, rawEndUTF16: Int)
    }

    private static func parseAtoms(_ rawText: String) -> [ParsedAtom] {
        let chars = Array(rawText)
        var rawUTF16Offsets: [Int] = []
        rawUTF16Offsets.reserveCapacity(chars.count + 1)
        var offsetAcc = 0
        for ch in chars {
            rawUTF16Offsets.append(offsetAcc)
            offsetAcc += String(ch).utf16.count
        }
        rawUTF16Offsets.append(offsetAcc)

        var atoms: [ParsedAtom] = []
        atoms.reserveCapacity(chars.count)

        parseRange(
            chars: chars,
            range: 0..<chars.count,
            rawUTF16Offsets: rawUTF16Offsets,
            overrideRawRange: nil,
            into: &atoms
        )
        return atoms
    }

    private static func parseRange(
        chars: [Character],
        range: Range<Int>,
        rawUTF16Offsets: [Int],
        overrideRawRange: (start: Int, end: Int)?,
        into atoms: inout [ParsedAtom]
    ) {
        let startBound = range.lowerBound
        let endBound = range.upperBound

        func resolvedRaw(_ startChar: Int, _ endChar: Int) -> (Int, Int) {
            if let ov = overrideRawRange {
                return (ov.start, ov.end)
            }
            let clampedStart = min(max(0, startChar), chars.count)
            let clampedEnd = min(max(clampedStart, endChar), chars.count)
            return (rawUTF16Offsets[clampedStart], rawUTF16Offsets[clampedEnd])
        }

        func emitChinese(_ piece: String, rawStartChar: Int, rawEndChar: Int) {
            guard !piece.isEmpty else { return }
            let (rStart, rEnd) = resolvedRaw(rawStartChar, rawEndChar)
            atoms.append(.chinese(text: piece, rawStartUTF16: rStart, rawEndUTF16: rEnd))
        }

        func emitLetter(_ ch: Character, rawStartChar: Int, rawEndChar: Int) {
            let upper = Character(String(ch).uppercased())
            let (rStart, rEnd) = resolvedRaw(rawStartChar, rawEndChar)
            atoms.append(.letter(upper: upper, display: ch, rawStartUTF16: rStart, rawEndUTF16: rEnd))
        }

        func emitSubscriptDigit(_ asciiDigit: Character, fromUnicodeSubscript: Bool, rawStartChar: Int, rawEndChar: Int) {
            let chinese = asciiDigitToChinese[asciiDigit] ?? String(asciiDigit)
            let (rStart, rEnd) = resolvedRaw(rawStartChar, rawEndChar)
            atoms.append(
                .subscriptDigit(
                    digit: asciiDigit,
                    chinese: chinese,
                    fromUnicodeSubscript: fromUnicodeSubscript,
                    rawStartUTF16: rStart,
                    rawEndUTF16: rEnd
                )
            )
        }

        func emitPhrase(_ word: String, rawStartChar: Int, rawEndChar: Int) {
            guard !word.isEmpty else { return }
            let (rStart, rEnd) = resolvedRaw(rawStartChar, rawEndChar)
            atoms.append(.englishPhrase(word: word, rawStartUTF16: rStart, rawEndUTF16: rEnd))
        }

        func emitPause(_ ms: Int, rawStartChar: Int, rawEndChar: Int) {
            guard ms > 0 else { return }
            let (rStart, rEnd) = resolvedRaw(rawStartChar, rawEndChar)
            atoms.append(.pauseBoundary(ms: ms, rawStartUTF16: rStart, rawEndUTF16: rEnd))
        }

        func parseBraceGroup(from index: Int) -> (innerRange: Range<Int>, endIndex: Int)? {
            guard index < endBound, chars[index] == "{" else { return nil }
            var depth = 0
            var j = index
            while j < endBound {
                if chars[j] == "{" { depth += 1 }
                else if chars[j] == "}" {
                    depth -= 1
                    if depth == 0 {
                        return ((index + 1)..<j, j + 1)
                    }
                }
                j += 1
            }
            return nil
        }

        func parseParenGroup(from index: Int) -> (innerRange: Range<Int>, endIndex: Int)? {
            guard index < endBound, chars[index] == "(" || chars[index] == "（" else { return nil }
            let openCh = chars[index]
            let closeCh: Character = openCh == "(" ? ")" : "）"
            var depth = 0
            var j = index
            while j < endBound {
                if chars[j] == openCh { depth += 1 }
                else if chars[j] == closeCh {
                    depth -= 1
                    if depth == 0 {
                        return ((index + 1)..<j, j + 1)
                    }
                }
                j += 1
            }
            return nil
        }

        func trimmedSubrange(_ r: Range<Int>) -> Range<Int> {
            var a = r.lowerBound
            var b = r.upperBound
            while a < b && chars[a].isWhitespace { a += 1 }
            while b > a && chars[b - 1].isWhitespace { b -= 1 }
            return a..<b
        }

        func previousNonSpaceChar(before idx: Int) -> Character? {
            var k = idx - 1
            while k >= startBound {
                if !chars[k].isWhitespace { return chars[k] }
                k -= 1
            }
            return nil
        }

        func nextNonSpaceChar(from idx: Int) -> Character? {
            var k = idx
            while k < endBound {
                if !chars[k].isWhitespace { return chars[k] }
                k += 1
            }
            return nil
        }

        func hasMeasurementHint(before idx: Int) -> Bool {
            let windowStart = max(startBound, idx - 6)
            let prefix = String(chars[windowStart..<idx])
            return measurementLeadHints.contains { prefix.hasSuffix($0) || prefix.contains($0) }
        }

        func matchMultiCharUnit(at idx: Int) -> (spoken: String, length: Int)? {
            for entry in multiCharPhysicalUnits {
                let uChars = Array(entry.token)
                let end = idx + uChars.count
                guard end <= endBound else { continue }
                if Array(chars[idx..<end]) == uChars {
                    if end < endBound && chars[end].isASCII && chars[end].isLetter {
                        continue
                    }
                    return (entry.spoken, uChars.count)
                }
            }
            return nil
        }

        func shouldSpellUppercaseRun(_ run: String, followedByLower: Bool) -> Bool {
            if followedByLower { return false }
            if preservedEnglishPhrases.contains(run.lowercased()) { return false }
            if run.count == 1 { return true }
            if run.count <= 6 { return true }
            return false
        }

        /// 解析紧随单字母后的撇号（`'`/`′`）与下标（`₁`/`_1`/`_{n+1}` 以及紧贴的 `1~2` 位 ASCII 数字如 `B2`/`A1`/`x1`/`P2`），
        /// 直接发射对应中文或 `.subscriptDigit` Atom。
        func emitPrimeAndSubscript(from startIdx: Int, allowAttachedASCIIDigits: Bool = true) -> Int {
            var k = startIdx

            // 1) 撇号
            let primeStart = k
            var primeCount = 0
            while k < endBound && (chars[k] == "'" || chars[k] == "′") {
                primeCount += 1
                k += 1
            }
            if primeCount == 1 {
                emitChinese("撇", rawStartChar: primeStart, rawEndChar: k)
            } else if primeCount == 2 {
                emitChinese("两撇", rawStartChar: primeStart, rawEndChar: k)
            } else if primeCount > 2 {
                emitChinese("\(chineseInteger(primeCount))撇", rawStartChar: primeStart, rawEndChar: k)
            }

            // 2) Unicode 下标数字：`₀..₉`（单位数直接走稳态中文数字库，两位数如 `₁₂` 自然读“十二”）
            let subStart = k
            var subASCII: [Character] = []
            while k < endBound, let asciiD = subscriptToASCIIDigit[chars[k]] {
                subASCII.append(asciiD)
                k += 1
            }
            if !subASCII.isEmpty {
                if subASCII.count == 1 {
                    emitSubscriptDigit(subASCII[0], fromUnicodeSubscript: true, rawStartChar: subStart, rawEndChar: k)
                } else if subASCII.count == 2, subASCII[0] != "0", let num = Int(String(subASCII)) {
                    emitPause(60, rawStartChar: subStart, rawEndChar: subStart)
                    emitChinese(chineseInteger(num), rawStartChar: subStart, rawEndChar: k)
                } else {
                    for (offset, asciiD) in subASCII.enumerated() {
                        emitSubscriptDigit(asciiD, fromUnicodeSubscript: true, rawStartChar: subStart + offset, rawEndChar: subStart + offset + 1)
                    }
                }
                return k
            }

            // 3) LaTeX/ASCII 下标：`_1` / `_n` / `_{n+1}`
            if k + 1 < endBound && chars[k] == "_" {
                if let group = parseBraceGroup(from: k + 1) {
                    let inner = trimmedSubrange(group.innerRange)
                    if !inner.isEmpty {
                        let innerStr = String(chars[inner])
                        if innerStr.count == 1, let only = innerStr.first, only.isASCII && only.isNumber {
                            emitSubscriptDigit(only, fromUnicodeSubscript: false, rawStartChar: k, rawEndChar: group.endIndex)
                        } else {
                            emitPause(60, rawStartChar: k, rawEndChar: k + 1)
                            parseRange(
                                chars: chars,
                                range: inner,
                                rawUTF16Offsets: rawUTF16Offsets,
                                overrideRawRange: overrideRawRange,
                                into: &atoms
                            )
                        }
                    }
                    return group.endIndex
                } else {
                    let subCh = chars[k + 1]
                    if subCh.isASCII && subCh.isNumber {
                        var m = k + 1
                        var digits: [Character] = []
                        while m < endBound && chars[m].isASCII && chars[m].isNumber {
                            digits.append(chars[m])
                            m += 1
                        }
                        if digits.count == 1 {
                            emitSubscriptDigit(digits[0], fromUnicodeSubscript: false, rawStartChar: k, rawEndChar: m)
                        } else {
                            emitPause(60, rawStartChar: k, rawEndChar: k + 1)
                            emitChinese(chineseDigitsOrNumber(String(digits)), rawStartChar: k, rawEndChar: m)
                        }
                        return m
                    } else if subCh.isASCII && subCh.isLetter {
                        emitLetter(subCh, rawStartChar: k, rawEndChar: k + 2)
                        return k + 2
                    }
                }
            }

            // 4) 紧随字母后的纯 ASCII 编号/下标数字（如 `B2`/`A1`/`B1`/`C1`/`x1`/`P2`/`B2C2`/`BCC1B1`/`x1y1`）
            if allowAttachedASCIIDigits, k < endBound, chars[k].isASCII && chars[k].isNumber {
                var m = k
                while m < endBound && chars[m].isASCII && chars[m].isNumber {
                    m += 1
                }
                let digitCount = m - k
                // 仅认 1~2 位编号；排除小数版本号（如 `v2.1`）、URL/路径/邮箱信号（`:` `/` `@`）与日期（`-` 后跟数字）
                let followedByVersionDot = (m + 1 < endBound && chars[m] == "." && chars[m + 1].isASCII && chars[m + 1].isNumber)
                let followedByURLMarker = (m < endBound && (chars[m] == ":" || chars[m] == "@"))
                if digitCount >= 1 && digitCount <= 2 && !followedByVersionDot && !followedByURLMarker {
                    if digitCount == 1 {
                        emitSubscriptDigit(chars[k], fromUnicodeSubscript: false, rawStartChar: k, rawEndChar: m)
                    } else if chars[k] == "0" {
                        emitSubscriptDigit(chars[k], fromUnicodeSubscript: false, rawStartChar: k, rawEndChar: k + 1)
                        emitSubscriptDigit(chars[k + 1], fromUnicodeSubscript: false, rawStartChar: k + 1, rawEndChar: m)
                    } else {
                        let digitsStr = String(chars[k..<m])
                        emitPause(60, rawStartChar: k, rawEndChar: k)
                        emitChinese(chineseDigitsOrNumber(digitsStr), rawStartChar: k, rawEndChar: m)
                    }
                    return m
                }
            }

            return k
        }

        /// 将逗号分隔的坐标/多参数括号内容解析为 `x 逗号 y`。
        func emitCommaSeparatedRange(_ inner: Range<Int>, rawStartChar: Int, rawEndChar: Int) -> Bool {
            var splits: [Range<Int>] = []
            var depth = 0
            var curStart = inner.lowerBound
            var k = inner.lowerBound
            while k < inner.upperBound {
                let c = chars[k]
                if c == "(" || c == "（" || c == "{" { depth += 1 }
                else if c == ")" || c == "）" || c == "}" { depth = max(0, depth - 1) }
                else if depth == 0 && (c == "," || c == "，") {
                    splits.append(curStart..<k)
                    curStart = k + 1
                }
                k += 1
            }
            splits.append(curStart..<inner.upperBound)
            guard splits.count == 2 || splits.count == 3 else { return false }

            let wholeRaw = resolvedRaw(rawStartChar, rawEndChar)
            for (idx, part) in splits.enumerated() {
                if idx > 0 {
                    emitChinese("逗号", rawStartChar: part.lowerBound - 1, rawEndChar: part.lowerBound)
                }
                let trimmed = trimmedSubrange(part)
                if !trimmed.isEmpty {
                    let isLast = (idx + 1 == splits.count)
                    let partOverride: (start: Int, end: Int)? = overrideRawRange
                        ?? (isLast ? (rawUTF16Offsets[trimmed.lowerBound], wholeRaw.1) : nil)
                    parseRange(
                        chars: chars,
                        range: trimmed,
                        rawUTF16Offsets: rawUTF16Offsets,
                        overrideRawRange: partOverride,
                        into: &atoms
                    )
                }
            }
            return true
        }

        var i = startBound
        while i < endBound {
            let ch = chars[i]

            // 0. 去除 Markdown 围栏与样式符号
            if ch == "`" {
                if i + 2 < endBound && chars[i + 1] == "`" && chars[i + 2] == "`" {
                    var j = i + 3
                    while j + 2 < endBound {
                        if chars[j] == "`" && chars[j + 1] == "`" && chars[j + 2] == "`" {
                            j += 3
                            break
                        }
                        j += 1
                    }
                    emitChinese(" ", rawStartChar: i, rawEndChar: min(j, endBound))
                    i = min(j, endBound)
                    continue
                }
                i += 1
                continue
            }
            if (ch == "*" && i + 1 < endBound && chars[i + 1] == "*")
                || (ch == "~" && i + 1 < endBound && chars[i + 1] == "~")
                || (ch == "_" && i + 1 < endBound && chars[i + 1] == "_") {
                i += 2
                continue
            }
            if ch == "$" || ch == "{" || ch == "}" {
                i += 1
                continue
            }
            if ch == "#" {
                // 保护十六进制颜色码（如 `#FAF6E9` / `#121619`），绝不拆成几何点字母
                var hexEnd = i + 1
                while hexEnd < endBound, chars[hexEnd].isHexDigit { hexEnd += 1 }
                let hexLen = hexEnd - (i + 1)
                let afterHexIsWord = hexEnd < endBound && chars[hexEnd].isASCII && (chars[hexEnd].isLetter || chars[hexEnd].isNumber)
                if (hexLen == 6 || hexLen == 8) && !afterHexIsWord {
                    emitChinese(String(chars[i..<hexEnd]), rawStartChar: i, rawEndChar: hexEnd)
                    i = hexEnd
                    continue
                }
                if i == startBound || chars[i - 1] == "\n" {
                    var j = i
                    while j < endBound && chars[j] == "#" { j += 1 }
                    if j < endBound && chars[j] == " " {
                        i = j + 1
                        continue
                    }
                }
            }

            // 1. LaTeX 反斜杠命令（\frac{a}{b}、\sqrt{x}、\alpha 等）
            if ch == "\\" {
                let start = i
                if i + 1 < endBound && "()[]".contains(chars[i + 1]) {
                    i += 2
                    continue
                }
                var j = i + 1
                var cmd = ""
                while j < endBound && chars[j].isASCII && chars[j].isLetter {
                    cmd.append(chars[j])
                    j += 1
                }
                if (cmd == "frac" || cmd == "dfrac" || cmd == "tfrac"),
                   let numGroup = parseBraceGroup(from: j),
                   let denGroup = parseBraceGroup(from: numGroup.endIndex) {
                    let spanOverride = resolvedRaw(start, denGroup.endIndex)
                    let denTrim = trimmedSubrange(denGroup.innerRange)
                    let numTrim = trimmedSubrange(numGroup.innerRange)
                    parseRange(chars: chars, range: denTrim, rawUTF16Offsets: rawUTF16Offsets, overrideRawRange: spanOverride, into: &atoms)
                    emitChinese("分之", rawStartChar: start, rawEndChar: denGroup.endIndex)
                    parseRange(chars: chars, range: numTrim, rawUTF16Offsets: rawUTF16Offsets, overrideRawRange: spanOverride, into: &atoms)
                    i = denGroup.endIndex
                    continue
                }
                if cmd == "sqrt", let innerGroup = parseBraceGroup(from: j) {
                    emitChinese("根号", rawStartChar: start, rawEndChar: j)
                    let innerTrim = trimmedSubrange(innerGroup.innerRange)
                    parseRange(chars: chars, range: innerTrim, rawUTF16Offsets: rawUTF16Offsets, overrideRawRange: overrideRawRange, into: &atoms)
                    i = innerGroup.endIndex
                    continue
                }
                if let mapped = latexCommands[cmd] {
                    if !mapped.isEmpty {
                        emitChinese(mapped, rawStartChar: start, rawEndChar: j)
                    }
                    i = j
                    continue
                }
                i = max(i + 1, j)
                continue
            }

            // 2. 多字符关系算符
            if i + 3 < endBound && String(chars[i..<(i + 4)]) == "<==>" {
                emitChinese("等价于", rawStartChar: i, rawEndChar: i + 4)
                i += 4
                continue
            }
            if i + 2 < endBound && String(chars[i..<(i + 3)]) == "<=>" {
                emitChinese("等价于", rawStartChar: i, rawEndChar: i + 3)
                i += 3
                continue
            }
            if i + 1 < endBound {
                let pair = String(chars[i..<(i + 2)])
                if pair == "<=" {
                    emitChinese("小于等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if pair == ">=" {
                    emitChinese("大于等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if pair == "!=" {
                    emitChinese("不等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                }
            }

            // 3. 竖线线段长度 / 绝对值：`|AB|` → `[A, B]` + `的长度`，`|x - 1|` → `[X]` + `减一的绝对值`
            if ch == "|" {
                if let closeIdx = chars[(i + 1)..<endBound].firstIndex(of: "|"), closeIdx - i <= 16 {
                    let innerRange = trimmedSubrange((i + 1)..<closeIdx)
                    let inner = String(chars[innerRange])
                    if !inner.isEmpty && !inner.contains("\n") {
                        let strippedPrimes = inner.filter { $0 != "'" && $0 != "′" && subscriptDigits[$0] == nil }
                        let isTwoUppercaseSegment = strippedPrimes.count == 2
                            && strippedPrimes.allSatisfy { $0.isASCII && $0.isUppercase }
                        let suffix = isTwoUppercaseSegment ? "的长度" : "的绝对值"
                        parseRange(
                            chars: chars,
                            range: innerRange,
                            rawUTF16Offsets: rawUTF16Offsets,
                            overrideRawRange: overrideRawRange,
                            into: &atoms
                        )
                        emitChinese(suffix, rawStartChar: closeIdx, rawEndChar: closeIdx + 1)
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            // 4. `Rt△` / `Rt三角形`
            if ch == "R" && i + 2 < endBound && chars[i + 1] == "t"
                && (chars[i + 2] == "△" || chars[i + 2] == "三") {
                if chars[i + 2] == "△" {
                    emitChinese("直角三角形", rawStartChar: i, rawEndChar: i + 3)
                    i += 3
                } else {
                    emitChinese("直角", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                }
                continue
            }

            // 5. 坐标 `(x, y)` / `(3, 4)` 或紧凑数学圆括号分组（防 `BracketsToComma` 生硬停顿）
            if (ch == "(" || ch == "（"), let group = parseParenGroup(from: i) {
                let innerRange = trimmedSubrange(group.innerRange)
                let innerTrimmed = String(chars[innerRange])
                let looksLikeCoord = innerTrimmed.contains(",") || innerTrimmed.contains("，")
                let hasMathSignal = innerTrimmed.contains(where: {
                    $0.isASCII && ($0.isLetter || $0.isNumber || "+-*/=^".contains($0))
                })
                if !innerTrimmed.isEmpty && innerTrimmed.count <= 24 && (looksLikeCoord || hasMathSignal) {
                    if looksLikeCoord, emitCommaSeparatedRange(innerRange, rawStartChar: i, rawEndChar: group.endIndex) {
                        i = group.endIndex
                        continue
                    } else if !looksLikeCoord {
                        let spanOverride = overrideRawRange ?? (rawUTF16Offsets[i], rawUTF16Offsets[group.endIndex])
                        parseRange(
                            chars: chars,
                            range: innerRange,
                            rawUTF16Offsets: rawUTF16Offsets,
                            overrideRawRange: spanOverride,
                            into: &atoms
                        )
                        i = group.endIndex
                        continue
                    }
                }
            }

            // 6. 幂次上标：`^2`, `^3`, `^{-1}`, `^{n+1}`, `^n`, `²`, `³`, `⁻¹`
            if ch == "^" && i + 1 < endBound {
                let start = i
                if let group = parseBraceGroup(from: i + 1) {
                    let innerTrim = trimmedSubrange(group.innerRange)
                    let exp = String(chars[innerTrim])
                    if exp == "2" {
                        emitChinese("的平方", rawStartChar: start, rawEndChar: group.endIndex)
                    } else if exp == "3" {
                        emitChinese("的立方", rawStartChar: start, rawEndChar: group.endIndex)
                    } else if exp == "-1" {
                        emitChinese("的负一次方", rawStartChar: start, rawEndChar: group.endIndex)
                    } else {
                        emitChinese("的", rawStartChar: start, rawEndChar: start + 1)
                        parseRange(chars: chars, range: innerTrim, rawUTF16Offsets: rawUTF16Offsets, overrideRawRange: overrideRawRange, into: &atoms)
                        emitChinese("次方", rawStartChar: group.endIndex - 1, rawEndChar: group.endIndex)
                    }
                    i = group.endIndex
                    continue
                }
                if chars[i + 1] == "-" && i + 2 < endBound && chars[i + 2] == "1" {
                    emitChinese("的负一次方", rawStartChar: start, rawEndChar: i + 3)
                    i += 3
                    continue
                }
                let next = chars[i + 1]
                if next == "2" {
                    emitChinese("的平方", rawStartChar: start, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if next == "3" {
                    emitChinese("的立方", rawStartChar: start, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if next.isASCII && (next.isLetter || next.isNumber) {
                    var j = i + 1
                    while j < endBound && chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber) { j += 1 }
                    emitChinese("的", rawStartChar: start, rawEndChar: start + 1)
                    parseRange(chars: chars, range: (i + 1)..<j, rawUTF16Offsets: rawUTF16Offsets, overrideRawRange: overrideRawRange, into: &atoms)
                    emitChinese("次方", rawStartChar: j - 1, rawEndChar: j)
                    i = j
                    continue
                }
            }
            if ch == "²" {
                emitChinese("的平方", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "³" {
                emitChinese("的立方", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "⁻" && i + 1 < endBound && chars[i + 1] == "¹" {
                emitChinese("的负一次方", rawStartChar: i, rawEndChar: i + 2)
                i += 2
                continue
            }
            if superscriptDigits[ch] != nil {
                var j = i
                var digits = ""
                while j < endBound, let d = superscriptDigits[chars[j]] {
                    digits += d
                    j += 1
                }
                emitChinese("的\(digits)次方", rawStartChar: i, rawEndChar: j)
                i = j
                continue
            }

            // 7. 数字开头：分数 (`1/2`)、带物理单位 (`5kg`/`10cm`/`30km`)、或数字+数学变量 (`2x`/`3A`/`3F`/`2m`)
            if ch.isASCII && ch.isNumber {
                let numStart = i
                var j = i
                while j < endBound && chars[j].isASCII && chars[j].isNumber { j += 1 }
                let hasDecimal = j + 1 < endBound && chars[j] == "." && chars[j + 1].isASCII && chars[j + 1].isNumber
                if hasDecimal {
                    j += 1
                    while j < endBound && chars[j].isASCII && chars[j].isNumber { j += 1 }
                }
                let numStr = String(chars[numStart..<j])

                // 7a. 纯整数简单分数（`1/2`、`3/4`）
                if !hasDecimal && j < endBound && chars[j] == "/" {
                    let denStart = j + 1
                    var k = denStart
                    while k < endBound && chars[k].isASCII && chars[k].isNumber { k += 1 }
                    let nextIsSlash = k < endBound && chars[k] == "/"
                    if k > denStart && !nextIsSlash && numStr.count <= 3 && (k - denStart) <= 3 {
                        let denStr = String(chars[denStart..<k])
                        let phrase = "\(chineseNumberString(denStr))分之\(chineseNumberString(numStr))"
                        emitChinese(phrase, rawStartChar: numStart, rawEndChar: k)
                        i = k
                        continue
                    }
                }

                // 7b. 多字符物理单位（`5kg`、`10 cm`、`30km/h`、`10 m/s`）
                var unitStart = j
                while unitStart < endBound && chars[unitStart] == " " { unitStart += 1 }
                if unitStart < endBound, let unitMatch = matchMultiCharUnit(at: unitStart) {
                    let spokenNum = chineseNumberString(numStr)
                    emitChinese("\(spokenNum)\(unitMatch.spoken)", rawStartChar: numStart, rawEndChar: unitStart + unitMatch.length)
                    i = unitStart + unitMatch.length
                    continue
                }

                // 7c. 紧跟单个英文字母（无多字母单词延续）：区分真实物理单位 vs 数学变量系数
                if j < endBound && chars[j].isASCII && chars[j].isLetter {
                    let letterCh = chars[j]
                    let nextIsLetter = (j + 1 < endBound && chars[j + 1].isASCII && chars[j + 1].isLetter)
                    if !nextIsLetter {
                        let hasPrimeOrSub = (j + 1 < endBound) && (
                            chars[j + 1] == "'" || chars[j + 1] == "′" || chars[j + 1] == "_" || subscriptDigits[chars[j + 1]] != nil
                        )
                        let nextNonSpace = nextNonSpaceChar(from: j + 1)
                        let hasMathFollower = nextNonSpace.map { "+-=×÷*/^²³()（）<>≤≥≠".contains($0) } ?? false

                        if !hasPrimeOrSub,
                           !hasMathFollower,
                           let physUnit = singleCharPhysicalUnits[letterCh],
                           hasMeasurementHint(before: numStart) {
                            let spokenNum = chineseNumberString(numStr)
                            emitChinese("\(spokenNum)\(physUnit)", rawStartChar: numStart, rawEndChar: j + 1)
                            i = j + 1
                            continue
                        }

                        // 数学项 `2x`→`二倍` + `[X]`、`2m`→`二倍` + `[M]`、`3F`→`三` + `[F]`、`3A`→`三` + `[A]`
                        let spokenNum = chineseNumberString(numStr)
                        if letterCh.isLowercase {
                            emitChinese("\(spokenNum)倍", rawStartChar: numStart, rawEndChar: j)
                        } else {
                            emitChinese(spokenNum, rawStartChar: numStart, rawEndChar: j)
                        }
                        emitLetter(letterCh, rawStartChar: j, rawEndChar: j + 1)
                        i = emitPrimeAndSubscript(from: j + 1)
                        continue
                    }
                }

                // 普通数字原样保留给中文前端处理
                emitChinese(numStr, rawStartChar: numStart, rawEndChar: j)
                i = j
                continue
            }

            // 8. 连字符 / 减号（拦截 `ChineseRanges` 把 `A-B` / `x-y` 变成 `A到B`）
            if ch == "-" {
                let prev = previousNonSpaceChar(before: i)
                let next = nextNonSpaceChar(from: i + 1)
                let prevIsOperand = prev.map {
                    ($0.isASCII && ($0.isLetter || $0.isNumber))
                        || $0 == ")" || $0 == "）" || $0 == "'" || $0 == "′"
                        || $0 == "²" || $0 == "³" || subscriptDigits[$0] != nil
                } ?? false
                let nextIsOperand = next.map {
                    ($0.isASCII && ($0.isLetter || $0.isNumber))
                        || $0 == "(" || $0 == "（" || $0 == "√" || $0 == "\\"
                } ?? false

                if prevIsOperand && nextIsOperand {
                    emitChinese("减", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                }
                if !prevIsOperand && nextIsOperand {
                    emitChinese("负", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                }
                emitChinese(String(ch), rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 9. 等号、加号与不等号
            if ch == "=" {
                emitChinese("等于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "+" {
                emitChinese("加", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "<" {
                emitChinese("小于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == ">" {
                emitChinese("大于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 10. ASCII 字母（URL、固定编码词、函数词、函数调用 `f(x)`/`f'(x)`/`P(x, y)`、几何顶点串 `AB`/`ABC`、独立单字母、英文专词）
            if ch.isASCII && ch.isLetter {
                var wordEnd = i
                while wordEnd < endBound && chars[wordEnd].isASCII && chars[wordEnd].isLetter {
                    wordEnd += 1
                }
                let rawWord = String(chars[i..<wordEnd])
                let lowerWord = rawWord.lowercased()

                // (0a) 完整 URL 保护（`http://...` / `https://...`），避免拆成几何点与编号
                if (lowerWord == "http" || lowerWord == "https"),
                   wordEnd + 2 < endBound,
                   chars[wordEnd] == ":", chars[wordEnd + 1] == "/", chars[wordEnd + 2] == "/" {
                    var urlEnd = wordEnd + 3
                    while urlEnd < endBound {
                        let c = chars[urlEnd]
                        if c.isWhitespace || "，。、；！？（）()《》「」『』".contains(c) { break }
                        urlEnd += 1
                    }
                    emitPhrase(String(chars[i..<urlEnd]), rawStartChar: i, rawEndChar: urlEnd)
                    i = urlEnd
                    continue
                }

                // (0b) 数学函数词白名单优先拦截（防止 `sin2x`/`cos2x`/`sin30°`/`tan45°`/`ln2`/`lg10`/`log2(8)` 被英文专词分支误劫持）
                if let funcSpoken = mathFunctionWords[lowerWord] {
                    // 特例：带数字底数的对数 `log2(8)` / `log₁₀(x)` / `log_2(8)` → “以<底数>为底<真数>的对数”，避免“28”粘连误读
                    if lowerWord == "log" {
                        var baseEnd = wordEnd
                        var baseDigits = ""
                        if baseEnd < endBound && chars[baseEnd] == "_" {
                            var m = baseEnd + 1
                            while m < endBound && chars[m].isASCII && chars[m].isNumber {
                                baseDigits.append(chars[m])
                                m += 1
                            }
                            if !baseDigits.isEmpty { baseEnd = m }
                        } else if baseEnd < endBound, subscriptToASCIIDigit[chars[baseEnd]] != nil {
                            var m = baseEnd
                            while m < endBound, let d = subscriptToASCIIDigit[chars[m]] {
                                baseDigits.append(d)
                                m += 1
                            }
                            baseEnd = m
                        } else if baseEnd < endBound && chars[baseEnd].isASCII && chars[baseEnd].isNumber {
                            var m = baseEnd
                            while m < endBound && chars[m].isASCII && chars[m].isNumber {
                                baseDigits.append(chars[m])
                                m += 1
                            }
                            baseEnd = m
                        }
                        if !baseDigits.isEmpty && baseDigits.count <= 2 && baseEnd < endBound,
                           let argGroup = parseParenGroup(from: baseEnd),
                           (argGroup.innerRange.upperBound - argGroup.innerRange.lowerBound) <= 24 {
                            let innerTrim = trimmedSubrange(argGroup.innerRange)
                            if !innerTrim.isEmpty {
                                let spanOverride = overrideRawRange ?? (rawUTF16Offsets[i], rawUTF16Offsets[argGroup.endIndex])
                                emitChinese("以\(chineseDigitsOrNumber(baseDigits))为底", rawStartChar: i, rawEndChar: baseEnd)
                                parseRange(
                                    chars: chars,
                                    range: innerTrim,
                                    rawUTF16Offsets: rawUTF16Offsets,
                                    overrideRawRange: spanOverride,
                                    into: &atoms
                                )
                                emitChinese("的对数", rawStartChar: argGroup.endIndex - 1, rawEndChar: argGroup.endIndex)
                                i = argGroup.endIndex
                                continue
                            }
                        }
                    }

                    emitChinese(funcSpoken, rawStartChar: i, rawEndChar: wordEnd)
                    let afterFunc = emitPrimeAndSubscript(from: wordEnd, allowAttachedASCIIDigits: false)
                    if afterFunc < endBound,
                       let argGroup = parseParenGroup(from: afterFunc),
                       (argGroup.innerRange.upperBound - argGroup.innerRange.lowerBound) <= 24 {
                        let innerTrim = trimmedSubrange(argGroup.innerRange)
                        if !innerTrim.isEmpty {
                            let argOverride = overrideRawRange ?? (rawUTF16Offsets[afterFunc], rawUTF16Offsets[argGroup.endIndex])
                            parseRange(
                                chars: chars,
                                range: innerTrim,
                                rawUTF16Offsets: rawUTF16Offsets,
                                overrideRawRange: argOverride,
                                into: &atoms
                            )
                        }
                        i = argGroup.endIndex
                        continue
                    }
                    i = afterFunc
                    continue
                }

                // (1) 常见固定字母数字专词/编码（如 `MP3`/`MP4`/`K12`/`H5`/`B2B`/`iPhone15`/`iPad2`/`HTTP2`/`A4纸`/`v2.1`）
                if wordEnd < endBound && chars[wordEnd].isASCII && chars[wordEnd].isNumber {
                    var alphaNumEnd = wordEnd
                    while alphaNumEnd < endBound && chars[alphaNumEnd].isASCII && (chars[alphaNumEnd].isLetter || chars[alphaNumEnd].isNumber) {
                        alphaNumEnd += 1
                    }
                    let token = String(chars[i..<alphaNumEnd])
                    let lowerToken = token.lowercased()
                    let isPreservedAlphaNum = preservedAlphanumericPhrases.contains(lowerToken)
                        || (lowerToken == "a4" && alphaNumEnd < endBound && "纸印".contains(chars[alphaNumEnd]))
                        || (rawWord.count >= 2 && preservedEnglishPhrases.contains(lowerWord))
                        || (rawWord.count >= 2 && !rawWord.allSatisfy { $0.isUppercase })
                    if isPreservedAlphaNum {
                        emitPhrase(token, rawStartChar: i, rawEndChar: alphaNumEnd)
                        i = alphaNumEnd
                        continue
                    }
                    // 版本号 `v2.1` / `V1.3`：保持原样，不拆成数学下标
                    if rawWord.count == 1 && (ch == "v" || ch == "V"),
                       alphaNumEnd + 1 < endBound && chars[alphaNumEnd] == "." && chars[alphaNumEnd + 1].isASCII && chars[alphaNumEnd + 1].isNumber {
                        var verEnd = alphaNumEnd
                        while verEnd < endBound && (chars[verEnd].isASCII && (chars[verEnd].isNumber || chars[verEnd] == ".")) {
                            verEnd += 1
                        }
                        emitPhrase(String(chars[i..<verEnd]), rawStartChar: i, rawEndChar: verEnd)
                        i = verEnd
                        continue
                    }
                }

                // (2) 单字母：函数调用 `f(x)`/`f'(x)`/`P(x, y)`、简单代数分式 `c/a`、带下标/编号/撇号几何点 `A₁`/`B2`/`x1`/`A'`、独立单字母
                if rawWord.count == 1 {
                    let letterIndex = i
                    let afterLetter = wordEnd
                    let hasPrimeOrSub = afterLetter < endBound && (
                        chars[afterLetter] == "'" || chars[afterLetter] == "′"
                            || chars[afterLetter] == "_" || subscriptDigits[chars[afterLetter]] != nil
                    )

                    // (2b) 简单代数单字母分式：`c/a`, `b/a`, `y/x`（避开 `I/O`, `m/s`, `b/s`, `a/b`）
                    if !hasPrimeOrSub && afterLetter + 1 < endBound && chars[afterLetter] == "/" {
                        let denCh = chars[afterLetter + 1]
                        let denFollowedByAtom = afterLetter + 2 < endBound
                            && chars[afterLetter + 2].isASCII
                            && (chars[afterLetter + 2].isLetter || chars[afterLetter + 2].isNumber || chars[afterLetter + 2] == "/")
                        let pairKey = "\(ch)/\(denCh)".lowercased()
                        let protectedPairs: Set<String> = ["i/o", "m/s", "b/s", "a/b"]
                        if denCh.isASCII && denCh.isLetter && !denFollowedByAtom && !protectedPairs.contains(pairKey),
                           "abchkmnpqrtxyz".contains(lowerWord),
                           "abchkmnpqrtxyz".contains(String(denCh).lowercased()) {
                            let fracOverride = overrideRawRange ?? (rawUTF16Offsets[letterIndex], rawUTF16Offsets[afterLetter + 2])
                            let savedStart = fracOverride.0
                            let savedEnd = fracOverride.1
                            atoms.append(.letter(upper: Character(String(denCh).uppercased()), display: denCh, rawStartUTF16: savedStart, rawEndUTF16: savedEnd))
                            atoms.append(.chinese(text: "分之", rawStartUTF16: savedStart, rawEndUTF16: savedEnd))
                            atoms.append(.letter(upper: Character(String(ch).uppercased()), display: ch, rawStartUTF16: savedStart, rawEndUTF16: savedEnd))
                            i = afterLetter + 2
                            continue
                        }
                    }

                    // 发射单字母与其紧随撇号/下标/编号（`B2`, `A1`, `x1`, `P2`, `A₁`）
                    emitLetter(ch, rawStartChar: letterIndex, rawEndChar: afterLetter)
                    let afterDecor = emitPrimeAndSubscript(from: afterLetter, allowAttachedASCIIDigits: true)

                    // (2a) 函数调用括号：`f(x)`、`f'(x)`、`P(x, y)`
                    if afterDecor < endBound,
                       (chars[afterDecor] == "(" || chars[afterDecor] == "（"),
                       let argGroup = parseParenGroup(from: afterDecor) {
                        let innerRange = trimmedSubrange(argGroup.innerRange)
                        let innerTrim = String(chars[innerRange])
                        if !innerTrim.isEmpty && innerTrim.count <= 24 {
                            if innerTrim.contains(",") || innerTrim.contains("，") {
                                // 坐标 `P(x, y)`：点名 P 后稍停 35ms 再读 x 逗号 y
                                emitPause(35, rawStartChar: afterDecor, rawEndChar: afterDecor + 1)
                                if emitCommaSeparatedRange(innerRange, rawStartChar: afterDecor, rawEndChar: argGroup.endIndex) {
                                    i = argGroup.endIndex
                                    continue
                                }
                            } else {
                                // `f(x)` / `f'(x)`：把括号内参数直接接在后面（映射范围涵盖 `(x)` 使 `f x` 可逆落回 `f(x)`）
                                let argOverride = overrideRawRange ?? (rawUTF16Offsets[afterDecor], rawUTF16Offsets[argGroup.endIndex])
                                parseRange(
                                    chars: chars,
                                    range: innerRange,
                                    rawUTF16Offsets: rawUTF16Offsets,
                                    overrideRawRange: argOverride,
                                    into: &atoms
                                )
                                i = argGroup.endIndex
                                continue
                            }
                        }
                    }

                    i = afterDecor
                    continue
                }

                // (3) 全大写连续几何顶点串（`AB`, `ABC`, `AD`, `AM`, `ON`, `CD`, `ABCD`, `BCC1`）：逐字母发射精确单字母 Atom
                let allUppercase = rawWord.allSatisfy { $0.isASCII && $0.isUppercase }
                if allUppercase && shouldSpellUppercaseRun(rawWord, followedByLower: false) {
                    for idx in i..<wordEnd {
                        emitLetter(chars[idx], rawStartChar: idx, rawEndChar: idx + 1)
                    }
                    i = emitPrimeAndSubscript(from: wordEnd, allowAttachedASCIIDigits: true)
                    continue
                }

                // (4) 常见多字母英文专词 / 常规英文单词（如 `iPad`, `Swift`, `Python`, `API`）交由同音色英文伴侣动态合成
                emitPhrase(rawWord, rawStartChar: i, rawEndChar: wordEnd)
                i = wordEnd
                continue
            }

            // 11. 单字符几何/希腊/数学符号
            if let mapped = singleSymbolSpeech[ch] {
                emitChinese(mapped, rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 12. 换行归并为中文逗号停顿
            if ch == "\n" || ch == "\r" {
                var j = i + 1
                while j < endBound && (chars[j] == "\n" || chars[j] == "\r") { j += 1 }
                emitChinese("，", rawStartChar: i, rawEndChar: j)
                i = j
                continue
            }

            // 13. 普通汉字、标点与空白原样保留
            emitChinese(String(ch), rawStartChar: i, rawEndChar: i + 1)
            i += 1
        }
    }

    // MARK: - Atom 流 → NormalizedLessonSpeech（可逆 UTF-16 映射，零中文拟音）

    private static func buildNormalizedLessonSpeech(
        rawText: String,
        atoms: [ParsedAtom],
        target: TargetEngine
    ) -> NormalizedLessonSpeech {
        var spoken = ""
        spoken.reserveCapacity(rawText.count * 2)
        var segments: [LessonTextMappingSegment] = []
        segments.reserveCapacity(atoms.count)
        var spokenUTF16 = 0

        // 系统语音目标下，对连续中文片段做无错字的自然语义展开（如“线长”→“线的长度”），保持可逆映射
        var pendingSystemChinese: [(text: String, rawStart: Int, rawEnd: Int)] = []

        func appendPiece(_ text: String, rawStart: Int, rawEnd: Int) {
            guard !text.isEmpty || rawEnd > rawStart else { return }
            let sStart = spokenUTF16
            spoken.append(text)
            spokenUTF16 += text.utf16.count
            let sEnd = spokenUTF16
            if sEnd > sStart || rawEnd > rawStart {
                segments.append(
                    LessonTextMappingSegment(
                        rawRange: LessonUTF16Range(start: rawStart, end: rawEnd),
                        spokenRange: LessonUTF16Range(start: sStart, end: sEnd)
                    )
                )
            }
        }

        func flushSystemChineseIfNeeded() {
            guard !pendingSystemChinese.isEmpty else { return }
            defer { pendingSystemChinese.removeAll(keepingCapacity: true) }

            // 将累积中文 token 展开为字符级映射，仅对命中的自然语义展开词合并其自身原文区间，
            // 其余全部汉字严格保留逐 token / 单字级 rawUTF16Range 精度，绝不整句塌缩！
            struct CharOrigin {
                let char: Character
                let itemIndex: Int
                let isItemStart: Bool
                let rawStart: Int
                let rawEnd: Int
            }
            var origins: [CharOrigin] = []
            origins.reserveCapacity(pendingSystemChinese.count * 2)
            for (itemIdx, item) in pendingSystemChinese.enumerated() {
                let itemChars = Array(item.text)
                for (offset, ch) in itemChars.enumerated() {
                    origins.append(
                        CharOrigin(
                            char: ch,
                            itemIndex: itemIdx,
                            isItemStart: offset == 0,
                            rawStart: item.rawStart,
                            rawEnd: item.rawEnd
                        )
                    )
                }
            }
            let flatChars = origins.map(\.char)
            var idx = 0
            while idx < origins.count {
                if let match = NeuTTSPolyphoneLexicon.matchSystemSemanticExpansion(in: flatChars, at: idx) {
                    let spanStart = origins[idx].rawStart
                    let spanEnd = origins[idx + match.matchedLength - 1].rawEnd
                    appendPiece(match.replacement, rawStart: spanStart, rawEnd: spanEnd)
                    idx += match.matchedLength
                    continue
                }
                let origin = origins[idx]
                let item = pendingSystemChinese[origin.itemIndex]
                // 若当前位置为原 item 起点且整个 item 内部不会触发任何展开，整块按原 item 映射发射
                if origin.isItemStart {
                    let itemLen = item.text.count
                    var hasInternalMatch = false
                    if itemLen > 1 {
                        for k in 1..<itemLen {
                            if NeuTTSPolyphoneLexicon.matchSystemSemanticExpansion(in: flatChars, at: idx + k) != nil {
                                hasInternalMatch = true
                                break
                            }
                        }
                    }
                    if !hasInternalMatch {
                        appendPiece(item.text, rawStart: item.rawStart, rawEnd: item.rawEnd)
                        idx += itemLen
                        continue
                    }
                }
                appendPiece(String(origin.char), rawStart: origin.rawStart, rawEnd: origin.rawEnd)
                idx += 1
            }
        }

        func lastCharIsASCIIAlphaNum() -> Bool {
            guard let last = spoken.last else { return false }
            return last.isASCII && (last.isLetter || last.isNumber)
        }

        var prevWasSubscriptDigit = false

        for atom in atoms {
            switch atom {
            case let .chinese(text, rStart, rEnd):
                prevWasSubscriptDigit = false
                if text == "，" {
                    let currentTail = pendingSystemChinese.last?.text ?? spoken
                    if currentTail.isEmpty || currentTail.hasSuffix("，") || currentTail.hasSuffix("。") || currentTail.hasSuffix("！") || currentTail.hasSuffix("？") {
                        continue
                    }
                }
                if target == .systemVoice {
                    pendingSystemChinese.append((text, rStart, rEnd))
                } else {
                    appendPiece(text, rawStart: rStart, rawEnd: rEnd)
                }

            case let .letter(_, display, rStart, rEnd):
                flushSystemChineseIfNeeded()
                let needsSpace = lastCharIsASCIIAlphaNum() || prevWasSubscriptDigit
                let piece = needsSpace ? " \(display)" : String(display)
                appendPiece(piece, rawStart: rStart, rawEnd: rEnd)
                prevWasSubscriptDigit = false

            case let .subscriptDigit(_, chinese, fromUnicodeSubscript, rStart, rEnd):
                flushSystemChineseIfNeeded()
                // 系统语音统一插入空格（如 `B 二`、`A 一 B 一`）防止苹果语音快读粘连；
                // NeuTTS 展示/映射稿对 ASCII 编号 `B2`/`x1`/`P2` 插入空格（`B 二`），对 Unicode 下标保留 `A一 B一` 兼容既有契约
                let needsSpace: Bool
                if target == .systemVoice {
                    needsSpace = !spoken.isEmpty && !spoken.hasSuffix(" ")
                } else {
                    needsSpace = !fromUnicodeSubscript && !spoken.isEmpty && !spoken.hasSuffix(" ")
                }
                let piece = needsSpace ? " \(chinese)" : chinese
                appendPiece(piece, rawStart: rStart, rawEnd: rEnd)
                prevWasSubscriptDigit = true

            case let .englishPhrase(word, rStart, rEnd):
                flushSystemChineseIfNeeded()
                let needsSpace = lastCharIsASCIIAlphaNum() || prevWasSubscriptDigit
                let piece = needsSpace ? " \(word)" : word
                appendPiece(piece, rawStart: rStart, rawEnd: rEnd)
                prevWasSubscriptDigit = false

            case .pauseBoundary:
                flushSystemChineseIfNeeded()
                if !spoken.isEmpty && !spoken.hasSuffix(" ") {
                    spoken.append(" ")
                    spokenUTF16 += 1
                }
                prevWasSubscriptDigit = false
            }
        }
        flushSystemChineseIfNeeded()

        return NormalizedLessonSpeech(rawText: rawText, spokenText: spoken, segments: segments)
    }

    // MARK: - Atom 流 → [NeuTTSSpeechSegment]（中英同音色分段路由）

    private static let softPausePuncts: Set<Character> = ["、", "，", ",", "：", ":"]
    private static let strongPausePuncts: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
    /// 字母紧随数字下标/编号之间的清晰自然气口（如 `B` → `2`、`C` → `₁`、`x` → `1`）。
    public static let letterToDigitPauseMs: Int = 56
    /// 复合编号点组之间的清晰节奏停顿（如 `A₁` → `B₁`、`B2` → `C2`、`C₁` → `B₁`）。
    public static let indexedPointGroupPauseMs: Int = 72
    /// 编号数字收尾衔接普通中文正文时的柔和微气口（如 `B2在直线上` 中的 `2` → `在`）。
    public static let digitToChinesePauseMs: Int = 36

    private static func isSpeakableChineseScalar(_ ch: Character) -> Bool {
        if ch.isWhitespace { return false }
        if softPausePuncts.contains(ch) || strongPausePuncts.contains(ch) { return false }
        if "（）()[]{}《》「」『』“”\"'—–-·•…".contains(ch) { return false }
        return true
    }

    private static func pauseDurationMs(forPunctuation ch: Character) -> Int {
        if softPausePuncts.contains(ch) { return 90 }
        if strongPausePuncts.contains(ch) { return 150 }
        return 0
    }

    private static func buildSpeechSegments(from atoms: [ParsedAtom]) -> [NeuTTSSpeechSegment] {
        var result: [NeuTTSSpeechSegment] = []

        var pendingZhText = ""
        var pendingZhRawStart: Int? = nil
        var pendingZhRawEnd: Int = 0
        var pendingZhMappings: [LessonTextMappingSegment] = []
        var pendingZhSpokenUTF16 = 0

        var pendingLetters: [NeuTTSLetterUnit] = []
        var pendingLettersPauseMs: Int = 0

        var pendingDigits: [NeuTTSDigitUnit] = []
        var pendingDigitsLeadPauseMs: Int = 0
        var pendingDigitsTrailPauseMs: Int = 0

        var pendingPhraseWords: [String] = []
        var pendingPhraseRawStart: Int = 0
        var pendingPhraseRawEnd: Int = 0
        var pendingPhrasePauseMs: Int = 0
        var pendingSpaceAfterPhrase = false

        func flushChinese() {
            guard !pendingZhText.isEmpty else {
                pendingZhRawStart = nil
                pendingZhMappings.removeAll(keepingCapacity: true)
                pendingZhSpokenUTF16 = 0
                return
            }
            // 去除首尾空白，同时修正子映射偏移
            let trimmed = pendingZhText.trimmingCharacters(in: .whitespacesAndNewlines)
            defer {
                pendingZhText.removeAll(keepingCapacity: true)
                pendingZhRawStart = nil
                pendingZhRawEnd = 0
                pendingZhMappings.removeAll(keepingCapacity: true)
                pendingZhSpokenUTF16 = 0
            }
            guard !trimmed.isEmpty, trimmed.contains(where: { isSpeakableChineseScalar($0) }) else {
                // 纯标点中文碎片：折算为上一英文/数字段的柔和停顿，绝不送空文本给 NeuTTS
                let punctPause = trimmed.map { pauseDurationMs(forPunctuation: $0) }.max() ?? 0
                if punctPause > 0 {
                    attachPauseToLastSegment(punctPause)
                }
                return
            }

            let leadingTrimUTF16: Int = {
                guard let r = pendingZhText.range(of: trimmed) else { return 0 }
                return pendingZhText.utf16.distance(from: pendingZhText.startIndex, to: r.lowerBound)
            }()
            let trimmedUTF16Len = trimmed.utf16.count
            let adjustedMappings: [LessonTextMappingSegment] = pendingZhMappings.compactMap { seg in
                let s0 = max(0, seg.spokenRange.start - leadingTrimUTF16)
                let s1 = min(trimmedUTF16Len, seg.spokenRange.end - leadingTrimUTF16)
                guard s1 > s0 else { return nil }
                return LessonTextMappingSegment(
                    rawRange: seg.rawRange,
                    spokenRange: LessonUTF16Range(start: s0, end: s1)
                )
            }
            let rStart = pendingZhRawStart ?? (adjustedMappings.first?.rawRange.start ?? 0)
            let rEnd = max(rStart, pendingZhRawEnd)
            result.append(
                .chinese(
                    spoken: trimmed,
                    rawUTF16Range: NSRange(location: rStart, length: rEnd - rStart),
                    mappingSegments: adjustedMappings
                )
            )
        }

        func flushLetters() {
            guard !pendingLetters.isEmpty else { return }
            result.append(.englishLetters(letters: pendingLetters, trailingPauseMs: pendingLettersPauseMs))
            pendingLetters.removeAll(keepingCapacity: true)
            pendingLettersPauseMs = 0
        }

        func flushDigits() {
            guard !pendingDigits.isEmpty else { return }
            result.append(
                .chineseDigits(
                    digits: pendingDigits,
                    leadingPauseMs: pendingDigitsLeadPauseMs,
                    trailingPauseMs: pendingDigitsTrailPauseMs
                )
            )
            pendingDigits.removeAll(keepingCapacity: true)
            pendingDigitsLeadPauseMs = 0
            pendingDigitsTrailPauseMs = 0
        }

        func flushPhrase() {
            guard !pendingPhraseWords.isEmpty else { return }
            let joined = pendingPhraseWords.joined(separator: " ")
            let range = NSRange(location: pendingPhraseRawStart, length: max(0, pendingPhraseRawEnd - pendingPhraseRawStart))
            result.append(.englishPhrase(phrase: joined, rawUTF16Range: range, trailingPauseMs: pendingPhrasePauseMs))
            pendingPhraseWords.removeAll(keepingCapacity: true)
            pendingPhrasePauseMs = 0
            pendingSpaceAfterPhrase = false
        }

        func trailingPauseOfLastFlushedSegment() -> Int {
            guard let last = result.last else { return 0 }
            switch last {
            case let .englishLetters(_, p): return p
            case let .chineseDigits(_, _, p): return p
            case let .englishPhrase(_, _, p): return p
            case .chinese: return 0
            }
        }

        func attachPauseToLastSegment(_ ms: Int) {
            guard ms > 0 else { return }
            if !pendingDigits.isEmpty {
                pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, ms)
                return
            }
            if !pendingLetters.isEmpty {
                pendingLettersPauseMs = max(pendingLettersPauseMs, ms)
                return
            }
            if !pendingPhraseWords.isEmpty {
                pendingPhrasePauseMs = max(pendingPhrasePauseMs, ms)
                return
            }
            guard let last = result.popLast() else { return }
            switch last {
            case let .englishLetters(letters, existing):
                result.append(.englishLetters(letters: letters, trailingPauseMs: max(existing, ms)))
            case let .chineseDigits(digits, lead, existing):
                result.append(.chineseDigits(digits: digits, leadingPauseMs: lead, trailingPauseMs: max(existing, ms)))
            case let .englishPhrase(phrase, range, existing):
                result.append(.englishPhrase(phrase: phrase, rawUTF16Range: range, trailingPauseMs: max(existing, ms)))
            case .chinese:
                result.append(last)
            }
        }

        for atom in atoms {
            switch atom {
            case let .letter(upper, _, rStart, rEnd):
                flushChinese()
                flushPhrase()
                // 若前面刚结束带数字编号的点（如 `A₁` → `B₁`、`B2` → `C2`、`C₁` → `B₁`），注入点组边界气口
                if !pendingDigits.isEmpty {
                    pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, indexedPointGroupPauseMs)
                    flushDigits()
                }
                // 若前一组字母已经挂了停顿（例如 `A, B` 或 `点 F、点 H`），先封段再开新组
                if pendingLettersPauseMs > 0 {
                    flushLetters()
                }
                pendingLetters.append(
                    NeuTTSLetterUnit(
                        uppercaseLetter: upper,
                        rawUTF16Range: NSRange(location: rStart, length: max(0, rEnd - rStart))
                    )
                )

            case let .subscriptDigit(digit, chinese, _, rStart, rEnd):
                flushChinese()
                flushPhrase()
                let cameDirectlyFromLetters = !pendingLetters.isEmpty
                if cameDirectlyFromLetters {
                    let existingTailPause = pendingLettersPauseMs
                    flushLetters()
                    // 若前序字母无更长标点停顿，则赋予 60ms 字母→数字清晰气口（不叠加已有停顿）
                    if existingTailPause < letterToDigitPauseMs {
                        pendingDigitsLeadPauseMs = max(pendingDigitsLeadPauseMs, letterToDigitPauseMs - existingTailPause)
                    }
                } else if pendingDigits.isEmpty, trailingPauseOfLastFlushedSegment() == 0 {
                    if case .englishLetters = result.last {
                        pendingDigitsLeadPauseMs = max(pendingDigitsLeadPauseMs, letterToDigitPauseMs)
                    }
                }
                if pendingDigitsTrailPauseMs > 0 {
                    flushDigits()
                }
                pendingDigits.append(
                    NeuTTSDigitUnit(
                        digit: digit,
                        spokenChinese: chinese,
                        rawUTF16Range: NSRange(location: rStart, length: max(0, rEnd - rStart))
                    )
                )

            case let .englishPhrase(word, rStart, rEnd):
                flushChinese()
                flushLetters()
                if !pendingDigits.isEmpty {
                    pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, digitToChinesePauseMs)
                    flushDigits()
                }
                if pendingPhrasePauseMs > 0 {
                    flushPhrase()
                }
                if pendingPhraseWords.isEmpty {
                    pendingPhraseRawStart = rStart
                    pendingPhraseRawEnd = rEnd
                    pendingPhraseWords.append(word)
                    pendingSpaceAfterPhrase = false
                } else if pendingSpaceAfterPhrase {
                    pendingPhraseRawEnd = max(pendingPhraseRawEnd, rEnd)
                    pendingPhraseWords.append(word)
                    pendingSpaceAfterPhrase = false
                } else {
                    flushPhrase()
                    pendingPhraseRawStart = rStart
                    pendingPhraseRawEnd = rEnd
                    pendingPhraseWords.append(word)
                }

            case let .pauseBoundary(ms, _, _):
                if !pendingDigits.isEmpty {
                    pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, ms)
                    flushDigits()
                } else if !pendingLetters.isEmpty {
                    pendingLettersPauseMs = max(pendingLettersPauseMs, ms)
                    flushLetters()
                } else if !pendingPhraseWords.isEmpty {
                    pendingPhrasePauseMs = max(pendingPhrasePauseMs, ms)
                    flushPhrase()
                }

            case let .chinese(text, rStart, rEnd):
                // 1) 若正在累积英文单字母、下标数字或英文专词，先吸收纯空白或紧随的顿号/逗号/句号停顿
                if !pendingLetters.isEmpty || !pendingDigits.isEmpty || !pendingPhraseWords.isEmpty {
                    let isPureSpaces = text.allSatisfy { $0 == " " || $0 == "\t" }
                    if isPureSpaces {
                        if !pendingPhraseWords.isEmpty {
                            pendingSpaceAfterPhrase = true
                        }
                        continue
                    }
                    // 检查是否以停顿标点开头（如 `点 F、点 H` 中的 `、`、`B2，...` 中的 `，` 或 `加 3F，求点` 中的 `，`）
                    var remaining = text
                    var consumedPause = 0
                    while let first = remaining.first {
                        let p = pauseDurationMs(forPunctuation: first)
                        if p > 0 {
                            consumedPause = max(consumedPause, p)
                            remaining.removeFirst()
                        } else if first.isWhitespace {
                            remaining.removeFirst()
                        } else {
                            break
                        }
                    }
                    if consumedPause > 0 {
                        if !pendingDigits.isEmpty {
                            pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, consumedPause)
                            flushDigits()
                        }
                        if !pendingLetters.isEmpty {
                            pendingLettersPauseMs = max(pendingLettersPauseMs, consumedPause)
                            flushLetters()
                        }
                        if !pendingPhraseWords.isEmpty {
                            pendingPhrasePauseMs = max(pendingPhrasePauseMs, consumedPause)
                            flushPhrase()
                        }
                        if remaining.isEmpty {
                            continue
                        }
                        // 若仍有剩余中文字符，则进入 pendingZhText
                        let sStart = pendingZhSpokenUTF16
                        pendingZhText.append(remaining)
                        pendingZhSpokenUTF16 += remaining.utf16.count
                        if pendingZhRawStart == nil { pendingZhRawStart = rStart }
                        pendingZhRawEnd = max(pendingZhRawEnd, rEnd)
                        pendingZhMappings.append(
                            LessonTextMappingSegment(
                                rawRange: LessonUTF16Range(start: rStart, end: rEnd),
                                spokenRange: LessonUTF16Range(start: sStart, end: pendingZhSpokenUTF16)
                            )
                        )
                        continue
                    }
                    if !pendingDigits.isEmpty {
                        // 下标数字直连中文正文（如 `B2在直线上` / `CC₁等于2`）时给予轻微收口气口防粘连
                        pendingDigitsTrailPauseMs = max(pendingDigitsTrailPauseMs, digitToChinesePauseMs)
                        flushDigits()
                    }
                    flushLetters()
                    flushPhrase()
                }

                // 2) 常规中文累积（跳过开头裸停顿标点，如被上一段英文/数字已吸收后的多余标点）
                if pendingZhText.isEmpty {
                    let trimmedLead = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedLead.isEmpty { continue }
                    if trimmedLead.count == 1, let first = trimmedLead.first, pauseDurationMs(forPunctuation: first) > 0 {
                        attachPauseToLastSegment(pauseDurationMs(forPunctuation: first))
                        continue
                    }
                }
                if text == "，" && (pendingZhText.isEmpty || pendingZhText.hasSuffix("，") || pendingZhText.hasSuffix("。") || pendingZhText.hasSuffix("！") || pendingZhText.hasSuffix("？")) {
                    continue
                }
                let sStart = pendingZhSpokenUTF16
                pendingZhText.append(text)
                pendingZhSpokenUTF16 += text.utf16.count
                if pendingZhRawStart == nil { pendingZhRawStart = rStart }
                pendingZhRawEnd = max(pendingZhRawEnd, rEnd)
                pendingZhMappings.append(
                    LessonTextMappingSegment(
                        rawRange: LessonUTF16Range(start: rStart, end: rEnd),
                        spokenRange: LessonUTF16Range(start: sStart, end: pendingZhSpokenUTF16)
                    )
                )
            }
        }

        flushChinese()
        flushLetters()
        flushDigits()
        flushPhrase()

        return result
    }

    // MARK: - 中文数字转换辅助

    private static func chineseDigitsOrNumber(_ digits: String) -> String {
        if digits.count == 1, let n = Int(digits) {
            return chineseInteger(n)
        }
        if let n = Int(digits), n <= 9999 {
            return chineseInteger(n)
        }
        let table = Array("零一二三四五六七八九")
        return digits.map { ch -> String in
            if let v = ch.wholeNumberValue, v >= 0, v < table.count {
                return String(table[v])
            }
            return String(ch)
        }.joined()
    }

    private static func chineseNumberString(_ raw: String) -> String {
        let parts = raw.split(separator: ".", maxSplits: 1)
        let wholeStr = String(parts[0])
        let wholeSpoken = chineseDigitsOrNumber(wholeStr)
        if parts.count == 2 {
            let fracTable = Array("零一二三四五六七八九")
            let fracSpoken = parts[1].map { ch -> String in
                if let v = ch.wholeNumberValue, v >= 0, v < fracTable.count {
                    return String(fracTable[v])
                }
                return String(ch)
            }.joined()
            return "\(wholeSpoken)点\(fracSpoken)"
        }
        return wholeSpoken
    }

    private static func chineseInteger(_ n: Int) -> String {
        let d = Array("零一二三四五六七八九")
        if n < 0 { return "负" + chineseInteger(-n) }
        if n < 10 { return String(d[n]) }
        if n < 20 { return n == 10 ? "十" : "十\(d[n % 10])" }
        if n < 100 {
            let t = n / 10, o = n % 10
            return o == 0 ? "\(d[t])十" : "\(d[t])十\(d[o])"
        }
        if n < 1000 {
            let h = n / 100, r = n % 100
            if r == 0 { return "\(d[h])百" }
            if r < 10 { return "\(d[h])百零\(d[r])" }
            return "\(d[h])百\(r < 20 ? "一" : "")\(chineseInteger(r))"
        }
        if n < 10000 {
            let th = n / 1000, r = n % 1000
            if r == 0 { return "\(d[th])千" }
            if r < 100 { return "\(d[th])千零\(chineseInteger(r))" }
            return "\(d[th])千\(chineseInteger(r))"
        }
        return String(n)
    }
}
