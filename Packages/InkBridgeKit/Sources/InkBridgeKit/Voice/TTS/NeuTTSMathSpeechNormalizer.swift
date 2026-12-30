import Foundation

// MARK: - 数学与英文字母中文口播规范化器（根治 NeuTTS Mini 1 念字母不准 & 保持讲题 UTF-16 可逆映射）

/// 面向中文数学教学与中英混排朗读的专用规范化器。
///
/// 针对 NeuTTS Mini 1 中文前端（`ChineseNormaliser` + `ZhFrontend`）实测查明的 5 大根因逐一拦截修复：
/// 1. 单个大写字母（`A`, `B`, `P`）及全部小写字母（`x`, `y`, `f`）在官方前端被跳过、原样混入拼音流导致吞音/误读
///    → 统一展开为清晰中文标准字母读音，并与连续几何顶点（`AB`/`ABC`/`AD`/`AM`/`ON`/`CD`/`A₁B₁C₁`/`A'`）保持一致；
/// 2. `ChineseUnits` 会把数学项 `2A`/`3m`/`5g`/`4V`/`2t`/`3L`/`2W` 误判为安培/米/克/伏/吨/升/瓦
///    → 在数学语境下显式展开为系数+字母读音（`2x`→`二倍艾克斯`、`3A`→`三诶`、`2m`→`二倍艾姆`），同时保留真实物理单位（`5kg`/`10cm`/`30km`）；
/// 3. `BracketsToComma` 会把 `f(x)` 变成 `f, x,` 产生生硬停顿
///    → 直接规范为 `艾弗艾克斯` / `艾弗撇艾克斯`，坐标 `(x, y)` 转为平滑的 `艾克斯逗号歪`；
/// 4. `ChineseRanges` 会把 `A - B` / `x - y` 误判成 `A到B`
///    → 运算语境下的连字符先转为 `减`；
/// 5. `RemoveSymbols` 会静默删除 `∠`/`△`/`⊥`/`∥`/`≤`/`≥`/`≠`/`≈`/`√`/希腊字母
///    → 在进入模型前全部口语化为自然中文。
///
/// 同时提供 `normalizeForLesson(_:)` 输出可逆 `NormalizedLessonSpeech`（维护精确 `raw ↔ spoken` UTF-16 分段映射），
/// 确保 AI 讲题 `[#a1]` Sync-Beat 逐词高亮与边说边画不偏位。
public enum NeuTTSMathSpeechNormalizer: Sendable {

    /// 目标播报引擎类型。
    public enum TargetEngine: String, Sendable {
        /// NeuTTS Mini 1 中文端侧模型（单字母与几何顶点全部转为标准中文拟音，杜绝裸拉丁字符混入拼音流）。
        case neuTTSChinese
        /// 系统 `AVSpeechSynthesizer` 中文语音兜底（将连续大写字母拆为空格分隔防拼读成英文词，保留系统可读拉丁字母）。
        case systemVoice
    }

    /// 26 个英文字母在中文语境下的标准教学读音表（对齐 NeuTTS 中文前端 `LatinLetterNamesTable` 并确保无歧义拼音）。
    public static let chineseLetterPhonetics: [Character: String] = [
        "A": "诶", "B": "比", "C": "西", "D": "迪", "E": "伊",
        "F": "艾弗", "G": "吉", "H": "艾奇", "I": "艾", "J": "杰",
        "K": "凯", "L": "艾勒", "M": "艾姆", "N": "恩", "O": "欧",
        "P": "皮", "Q": "丘", "R": "艾尔", "S": "艾斯", "T": "提",
        "U": "优", "V": "维", "W": "达不溜", "X": "艾克斯", "Y": "歪",
        "Z": "贼"
    ]

    /// 常见数学函数词白名单（严禁逐字母拆读）。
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

    /// 真实多字符物理/信息单位白名单（跟在数字后始终按真实单位朗读，不拆成字母）。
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

    /// 需要整体保留（不按字母拆散）的常见混合大小写/小写英文专词。
    private static let preservedCommonWords: Set<String> = [
        "ipad", "iphone", "ipados", "macos", "ios", "apple", "pencil",
        "inkbridge", "owlluna", "neutts", "sensevoice", "sherpa",
        "gemini", "openai", "deepseek", "kimi", "claude", "ollama",
        "python", "swift", "github", "google", "notability", "goodnotes",
        "html", "json", "http", "https", "markdown", "latex"
    ]

    // MARK: - 公开入口

    /// 将原始中文/数学/中英混排文本规范化为适合 NeuTTS Mini 1（`language = "zh"`）朗读的纯净口语文本。
    public static func normalizeForNeuTTS(_ rawText: String) -> String {
        normalizeForLesson(rawText, target: .neuTTSChinese).spokenText
    }

    /// 将原始文本规范化为适合系统 `AVSpeechSynthesizer` 中文语音兜底的文本（拆分连续大写点名防英文拼读）。
    public static func normalizeForSystemVoice(_ rawText: String) -> String {
        normalizeForLesson(rawText, target: .systemVoice).spokenText
    }

    /// 可逆数学与字母口播规范化（供 `LessonSpeechNormalizer` 与 `NeuTTSLocalEngine` 共用），
    /// 严格维护每一段 `rawUTF16Range ↔ spokenUTF16Range` 映射以保证逐词高亮与 `[#a1]` Sync-Beat 精准对齐。
    public static func normalizeForLesson(
        _ rawText: String,
        target: TargetEngine = .neuTTSChinese
    ) -> NormalizedLessonSpeech {
        guard !rawText.isEmpty else {
            return NormalizedLessonSpeech(rawText: "", spokenText: "", segments: [])
        }

        let chars = Array(rawText)
        var rawUTF16Offsets: [Int] = []
        rawUTF16Offsets.reserveCapacity(chars.count + 1)
        var offsetAcc = 0
        for ch in chars {
            rawUTF16Offsets.append(offsetAcc)
            offsetAcc += String(ch).utf16.count
        }
        rawUTF16Offsets.append(offsetAcc)

        var spoken = ""
        spoken.reserveCapacity(rawText.count * 2)
        var segments: [LessonTextMappingSegment] = []
        segments.reserveCapacity(chars.count)
        var spokenUTF16 = 0

        func emit(_ piece: String, rawStartChar: Int, rawEndChar: Int) {
            let clampedStart = min(max(0, rawStartChar), chars.count)
            let clampedEnd = min(max(clampedStart, rawEndChar), chars.count)
            let rStart = rawUTF16Offsets[clampedStart]
            let rEnd = rawUTF16Offsets[clampedEnd]
            let sStart = spokenUTF16
            spoken.append(piece)
            spokenUTF16 += piece.utf16.count
            let sEnd = spokenUTF16
            if sEnd > sStart || rEnd > rStart {
                segments.append(
                    LessonTextMappingSegment(
                        rawRange: LessonUTF16Range(start: rStart, end: rEnd),
                        spokenRange: LessonUTF16Range(start: sStart, end: sEnd)
                    )
                )
            }
        }

        func letterSpoken(_ c: Character) -> String {
            switch target {
            case .neuTTSChinese:
                let upper = Character(String(c).uppercased())
                return chineseLetterPhonetics[upper] ?? String(c)
            case .systemVoice:
                return String(c)
            }
        }

        func parseBraceGroup(from index: Int) -> (content: String, endIndex: Int)? {
            guard index < chars.count, chars[index] == "{" else { return nil }
            var depth = 0
            var j = index
            while j < chars.count {
                if chars[j] == "{" { depth += 1 }
                else if chars[j] == "}" {
                    depth -= 1
                    if depth == 0 {
                        let inner = String(chars[(index + 1)..<j])
                        return (inner, j + 1)
                    }
                }
                j += 1
            }
            return nil
        }

        func parseParenGroup(from index: Int) -> (content: String, endIndex: Int)? {
            guard index < chars.count, chars[index] == "(" || chars[index] == "（" else { return nil }
            let openCh = chars[index]
            let closeCh: Character = openCh == "(" ? ")" : "）"
            var depth = 0
            var j = index
            while j < chars.count {
                if chars[j] == openCh { depth += 1 }
                else if chars[j] == closeCh {
                    depth -= 1
                    if depth == 0 {
                        let inner = String(chars[(index + 1)..<j])
                        return (inner, j + 1)
                    }
                }
                j += 1
            }
            return nil
        }

        func previousNonSpaceChar(before idx: Int) -> Character? {
            var k = idx - 1
            while k >= 0 {
                if !chars[k].isWhitespace { return chars[k] }
                k -= 1
            }
            return nil
        }

        func nextNonSpaceChar(from idx: Int) -> Character? {
            var k = idx
            while k < chars.count {
                if !chars[k].isWhitespace { return chars[k] }
                k += 1
            }
            return nil
        }

        func hasMeasurementHint(before idx: Int) -> Bool {
            let windowStart = max(0, idx - 6)
            let prefix = String(chars[windowStart..<idx])
            return measurementLeadHints.contains { prefix.hasSuffix($0) || prefix.contains($0) }
        }

        func matchMultiCharUnit(at idx: Int) -> (spoken: String, length: Int)? {
            for entry in multiCharPhysicalUnits {
                let uChars = Array(entry.token)
                let end = idx + uChars.count
                guard end <= chars.count else { continue }
                if Array(chars[idx..<end]) == uChars {
                    // 边界检查：后面不得紧跟另一个英文字母（避免把 `2cmA` 错切）
                    if end < chars.count && chars[end].isASCII && chars[end].isLetter {
                        continue
                    }
                    return (entry.spoken, uChars.count)
                }
            }
            return nil
        }

        /// 判断一段纯 ASCII 字母串是否应按数学几何点名/字母序列逐字展开。
        func shouldSpellUppercaseRun(_ run: String, followedByLower: Bool) -> Bool {
            if followedByLower { return false }
            if run.count == 1 { return true }
            if run.count <= 6 { return true }
            return false
        }

        /// 在单字母后解析紧随的撇号（`'` / `′`）与下标（`₁` / `_1` / `_{n+1}`）。
        func consumePrimeAndSubscript(from startIdx: Int) -> (suffixSpoken: String, nextIndex: Int) {
            var k = startIdx
            var suffix = ""

            // 1) 撇号：`'` / `′`（连续两个念“两撇”）
            var primeCount = 0
            while k < chars.count && (chars[k] == "'" || chars[k] == "′") {
                primeCount += 1
                k += 1
            }
            if primeCount == 1 {
                suffix += "撇"
            } else if primeCount == 2 {
                suffix += "两撇"
            } else if primeCount > 2 {
                suffix += "\(Self.chineseInteger(primeCount))撇"
            }

            // 2) Unicode 下标数字：`₀..₉`
            var subDigits = ""
            while k < chars.count, let d = subscriptDigits[chars[k]] {
                subDigits += d
                k += 1
            }
            if !subDigits.isEmpty {
                suffix += subDigits
            } else if k + 1 < chars.count && chars[k] == "_" {
                if let group = parseBraceGroup(from: k + 1) {
                    let innerSpoken = normalizeForLesson(group.content, target: target).spokenText
                    if !innerSpoken.isEmpty {
                        suffix += innerSpoken
                        k = group.endIndex
                    }
                } else {
                    let subCh = chars[k + 1]
                    if subCh.isASCII && subCh.isNumber {
                        var m = k + 1
                        var digits = ""
                        while m < chars.count && chars[m].isASCII && chars[m].isNumber {
                            digits.append(chars[m])
                            m += 1
                        }
                        suffix += Self.chineseDigitsOrNumber(digits)
                        k = m
                    } else if subCh.isASCII && subCh.isLetter {
                        suffix += letterSpoken(subCh)
                        k += 2
                    }
                }
            }
            return (suffix, k)
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]

            // 0. 去除 Markdown 围栏与样式符号
            if ch == "`" {
                if i + 2 < chars.count && chars[i + 1] == "`" && chars[i + 2] == "`" {
                    var j = i + 3
                    while j + 2 < chars.count {
                        if chars[j] == "`" && chars[j + 1] == "`" && chars[j + 2] == "`" {
                            j += 3
                            break
                        }
                        j += 1
                    }
                    emit(" ", rawStartChar: i, rawEndChar: min(j, chars.count))
                    i = min(j, chars.count)
                    continue
                }
                i += 1
                continue
            }
            if (ch == "*" && i + 1 < chars.count && chars[i + 1] == "*")
                || (ch == "~" && i + 1 < chars.count && chars[i + 1] == "~")
                || (ch == "_" && i + 1 < chars.count && chars[i + 1] == "_") {
                i += 2
                continue
            }
            if ch == "$" || ch == "{" || ch == "}" {
                i += 1
                continue
            }
            // Markdown 列表/标题前缀
            if (i == 0 || chars[i - 1] == "\n") && ch == "#" {
                var j = i
                while j < chars.count && chars[j] == "#" { j += 1 }
                if j < chars.count && chars[j] == " " {
                    i = j + 1
                    continue
                }
            }

            // 1. LaTeX 反斜杠命令（\frac{a}{b}、\sqrt{x}、\alpha 等）
            if ch == "\\" {
                let start = i
                if i + 1 < chars.count && "()[]".contains(chars[i + 1]) {
                    i += 2
                    continue
                }
                var j = i + 1
                var cmd = ""
                while j < chars.count && chars[j].isASCII && chars[j].isLetter {
                    cmd.append(chars[j])
                    j += 1
                }
                if (cmd == "frac" || cmd == "dfrac" || cmd == "tfrac"),
                   let numGroup = parseBraceGroup(from: j),
                   let denGroup = parseBraceGroup(from: numGroup.endIndex) {
                    let numSpoken = normalizeForLesson(numGroup.content, target: target).spokenText
                    let denSpoken = normalizeForLesson(denGroup.content, target: target).spokenText
                    emit("\(denSpoken)分之\(numSpoken)", rawStartChar: start, rawEndChar: denGroup.endIndex)
                    i = denGroup.endIndex
                    continue
                }
                if cmd == "sqrt", let innerGroup = parseBraceGroup(from: j) {
                    let innerSpoken = normalizeForLesson(innerGroup.content, target: target).spokenText
                    emit("根号\(innerSpoken)", rawStartChar: start, rawEndChar: innerGroup.endIndex)
                    i = innerGroup.endIndex
                    continue
                }
                if let mapped = latexCommands[cmd] {
                    if !mapped.isEmpty {
                        emit(mapped, rawStartChar: start, rawEndChar: j)
                    }
                    i = j
                    continue
                }
                i = max(i + 1, j)
                continue
            }

            // 2. 多字符关系算符（<==>, <=>, <=, >=, !=）
            if i + 3 < chars.count && String(chars[i..<(i + 4)]) == "<==>" {
                emit("等价于", rawStartChar: i, rawEndChar: i + 4)
                i += 4
                continue
            }
            if i + 2 < chars.count && String(chars[i..<(i + 3)]) == "<=>" {
                emit("等价于", rawStartChar: i, rawEndChar: i + 3)
                i += 3
                continue
            }
            if i + 1 < chars.count {
                let pair = String(chars[i..<(i + 2)])
                if pair == "<=" {
                    emit("小于等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if pair == ">=" {
                    emit("大于等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if pair == "!=" {
                    emit("不等于", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                }
            }

            // 3. 竖线线段长度 / 绝对值：`|AB|` → `诶比的长度`，`|x - 1|` → `艾克斯减一的绝对值`
            if ch == "|" {
                if let closeIdx = chars[(i + 1)...].firstIndex(of: "|"), closeIdx - i <= 16 {
                    let inner = String(chars[(i + 1)..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !inner.isEmpty && !inner.contains("\n") {
                        let innerSpoken = normalizeForLesson(inner, target: target).spokenText
                        let strippedPrimes = inner.filter { $0 != "'" && $0 != "′" && subscriptDigits[$0] == nil }
                        let isTwoUppercaseSegment = strippedPrimes.count == 2
                            && strippedPrimes.allSatisfy { $0.isASCII && $0.isUppercase }
                        let suffix = isTwoUppercaseSegment ? "的长度" : "的绝对值"
                        emit("\(innerSpoken)\(suffix)", rawStartChar: i, rawEndChar: closeIdx + 1)
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            // 4. `Rt△` / `Rt三角形`（中学几何直角三角形常见写法）
            if ch == "R" && i + 2 < chars.count && chars[i + 1] == "t"
                && (chars[i + 2] == "△" || chars[i + 2] == "三") {
                if chars[i + 2] == "△" {
                    emit("直角三角形", rawStartChar: i, rawEndChar: i + 3)
                    i += 3
                } else {
                    emit("直角", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                }
                continue
            }

            // 5. 坐标 `(x, y)` / `(3, 4)` / `(-2, 5)` 或纯圆括号数学分组（防 `BracketsToComma` 生硬停顿）
            if (ch == "(" || ch == "（"), let group = parseParenGroup(from: i) {
                let innerTrimmed = group.content.trimmingCharacters(in: .whitespaces)
                // 仅拦截紧凑坐标或数学表达式括号（长度 ≤ 24），保留正常中文注释括号
                let looksLikeCoord = innerTrimmed.contains(",") || innerTrimmed.contains("，")
                let hasMathSignal = innerTrimmed.contains(where: {
                    $0.isASCII && ($0.isLetter || $0.isNumber || "+-*/=^".contains($0))
                })
                if !innerTrimmed.isEmpty && innerTrimmed.count <= 24 && (looksLikeCoord || hasMathSignal) {
                    if looksLikeCoord {
                        let parts = innerTrimmed
                            .split(whereSeparator: { $0 == "," || $0 == "，" })
                            .map { normalizeForLesson(String($0).trimmingCharacters(in: .whitespaces), target: target).spokenText }
                        if parts.count == 2 || parts.count == 3 {
                            emit(parts.joined(separator: "逗号"), rawStartChar: i, rawEndChar: group.endIndex)
                            i = group.endIndex
                            continue
                        }
                    } else if target == .neuTTSChinese {
                        let innerSpoken = normalizeForLesson(innerTrimmed, target: target).spokenText
                        emit(innerSpoken, rawStartChar: i, rawEndChar: group.endIndex)
                        i = group.endIndex
                        continue
                    }
                }
            }

            // 6. 幂次上标：`^2`, `^3`, `^{-1}`, `^{n+1}`, `^n`, `²`, `³`, `⁻¹`
            if ch == "^" && i + 1 < chars.count {
                let start = i
                if let group = parseBraceGroup(from: i + 1) {
                    let exp = group.content.trimmingCharacters(in: .whitespaces)
                    let phrase: String
                    if exp == "2" { phrase = "的平方" }
                    else if exp == "3" { phrase = "的立方" }
                    else if exp == "-1" { phrase = "的负一次方" }
                    else { phrase = "的\(normalizeForLesson(exp, target: target).spokenText)次方" }
                    emit(phrase, rawStartChar: start, rawEndChar: group.endIndex)
                    i = group.endIndex
                    continue
                }
                if chars[i + 1] == "-" && i + 2 < chars.count && chars[i + 2] == "1" {
                    emit("的负一次方", rawStartChar: start, rawEndChar: i + 3)
                    i += 3
                    continue
                }
                let next = chars[i + 1]
                if next == "2" {
                    emit("的平方", rawStartChar: start, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if next == "3" {
                    emit("的立方", rawStartChar: start, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if next.isASCII && (next.isLetter || next.isNumber) {
                    var j = i + 1
                    while j < chars.count && chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber) { j += 1 }
                    let expRaw = String(chars[(i + 1)..<j])
                    let expSpoken = normalizeForLesson(expRaw, target: target).spokenText
                    emit("的\(expSpoken)次方", rawStartChar: start, rawEndChar: j)
                    i = j
                    continue
                }
            }
            if ch == "²" {
                emit("的平方", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "³" {
                emit("的立方", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "⁻" && i + 1 < chars.count && chars[i + 1] == "¹" {
                emit("的负一次方", rawStartChar: i, rawEndChar: i + 2)
                i += 2
                continue
            }
            if superscriptDigits[ch] != nil {
                var j = i
                var digits = ""
                while j < chars.count, let d = superscriptDigits[chars[j]] {
                    digits += d
                    j += 1
                }
                emit("的\(digits)次方", rawStartChar: i, rawEndChar: j)
                i = j
                continue
            }

            // 7. 数字开头：分数 (`1/2`)、带物理单位 (`5kg`/`10cm`/`30km`)、或数字+数学变量 (`2x`/`3A`/`2m`)
            if ch.isASCII && ch.isNumber {
                let numStart = i
                var j = i
                while j < chars.count && chars[j].isASCII && chars[j].isNumber { j += 1 }
                let hasDecimal = j + 1 < chars.count && chars[j] == "." && chars[j + 1].isASCII && chars[j + 1].isNumber
                if hasDecimal {
                    j += 1
                    while j < chars.count && chars[j].isASCII && chars[j].isNumber { j += 1 }
                }
                let numStr = String(chars[numStart..<j])

                // 7a. 纯整数简单分数（例如 `1/2`、`3/4`）
                if !hasDecimal && j < chars.count && chars[j] == "/" {
                    let denStart = j + 1
                    var k = denStart
                    while k < chars.count && chars[k].isASCII && chars[k].isNumber { k += 1 }
                    let nextIsSlash = k < chars.count && chars[k] == "/"
                    if k > denStart && !nextIsSlash && numStr.count <= 3 && (k - denStart) <= 3 {
                        let denStr = String(chars[denStart..<k])
                        let phrase = "\(Self.chineseNumberString(denStr))分之\(Self.chineseNumberString(numStr))"
                        emit(phrase, rawStartChar: numStart, rawEndChar: k)
                        i = k
                        continue
                    }
                }

                // 7b. 检查紧随数字后的空格+多字符物理单位（`5kg`、`10 cm`、`30km/h`、`10 m/s`）
                var unitStart = j
                while unitStart < chars.count && chars[unitStart] == " " { unitStart += 1 }
                if unitStart < chars.count, let unitMatch = matchMultiCharUnit(at: unitStart) {
                    let spokenNum = Self.chineseNumberString(numStr)
                    emit("\(spokenNum)\(unitMatch.spoken)", rawStartChar: numStart, rawEndChar: unitStart + unitMatch.length)
                    i = unitStart + unitMatch.length
                    continue
                }

                // 7c. 紧跟单个英文字母（无多字母单词延续）：拦截 `ChineseUnits` 误读（`2x`/`3A`/`2m`/`4V`/`5g`）
                if j < chars.count && chars[j].isASCII && chars[j].isLetter {
                    let letterCh = chars[j]
                    let nextIsLetter = (j + 1 < chars.count && chars[j + 1].isASCII && chars[j + 1].isLetter)
                    if !nextIsLetter {
                        let (primeSub, afterLetter) = consumePrimeAndSubscript(from: j + 1)
                        let nextNonSpace = nextNonSpaceChar(from: afterLetter)
                        let hasMathFollower = nextNonSpace.map { "+-=×÷*/^²³()（）<>≤≥≠".contains($0) } ?? false

                        // 仅在明确有测量前导词且无数学运算后缀时按单字母物理单位读（例如 “长5m”“电流3A”）
                        if primeSub.isEmpty,
                           !hasMathFollower,
                           let physUnit = singleCharPhysicalUnits[letterCh],
                           hasMeasurementHint(before: numStart) {
                            let spokenNum = Self.chineseNumberString(numStr)
                            emit("\(spokenNum)\(physUnit)", rawStartChar: numStart, rawEndChar: afterLetter)
                            i = afterLetter
                            continue
                        }

                        // 数学语境下的 `数字 + 变量`：
                        // - 小写代数变量（如 `2x`、`3m`、`2t`）：`二倍艾克斯` / `三倍艾姆`（若 `numStr` 为小数如 `1.5x` 则 `一点五倍艾克斯`）
                        // - 大写点/系数/项（如 `3A`、`2B`）：`三诶` / `二比`（避免 `3A` 被 `ChineseUnits` 读成“三安培”！）
                        if target == .neuTTSChinese {
                            let spokenNum = Self.chineseNumberString(numStr)
                            let spokenVar = letterSpoken(letterCh) + primeSub
                            let piece: String
                            if letterCh.isLowercase {
                                piece = "\(spokenNum)倍\(spokenVar)"
                            } else {
                                piece = "\(spokenNum)\(spokenVar)"
                            }
                            emit(piece, rawStartChar: numStart, rawEndChar: afterLetter)
                            i = afterLetter
                            continue
                        }
                    }
                }

                // 普通数字原样或直接输出（NeuTTS 前端会准确处理纯数字与小数）
                emit(numStr, rawStartChar: numStart, rawEndChar: j)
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
                    emit("减", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                }
                if !prevIsOperand && nextIsOperand {
                    emit("负", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                }
                emit(String(ch), rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 9. 等号与加号（在数学上下文中转为口语，避免被删或生硬停顿）
            if ch == "=" {
                emit("等于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "+" {
                emit("加", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "<" {
                emit("小于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == ">" {
                emit("大于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 10. ASCII 字母（函数词、函数调用 `f(x)`/`f'(x)`、几何顶点串 `AB`/`ABC`/`A₁B₁C₁`/`A'B'`、独立单字母）
            if ch.isASCII && ch.isLetter {
                // 10a. 先检查多字母 ASCII 词（不含数字）
                var wordEnd = i
                while wordEnd < chars.count && chars[wordEnd].isASCII && chars[wordEnd].isLetter {
                    wordEnd += 1
                }
                let rawWord = String(chars[i..<wordEnd])
                let lowerWord = rawWord.lowercased()

                // (1) 数学函数词白名单（sin/cos/tan/log/ln/lim 等）
                if let funcSpoken = mathFunctionWords[lowerWord] {
                    // `sec` 仅在非数字后方且紧跟括号/变量时按“正割”读
                    let (primeSub, afterFunc) = consumePrimeAndSubscript(from: wordEnd)
                    if afterFunc < chars.count, let argGroup = parseParenGroup(from: afterFunc), argGroup.content.count <= 24 {
                        let argSpoken = normalizeForLesson(argGroup.content, target: target).spokenText
                        emit("\(funcSpoken)\(primeSub)\(argSpoken)", rawStartChar: i, rawEndChar: argGroup.endIndex)
                        i = argGroup.endIndex
                        continue
                    }
                    emit("\(funcSpoken)\(primeSub)", rawStartChar: i, rawEndChar: afterFunc)
                    i = afterFunc
                    continue
                }

                // (2) 函数调用单字母：`f(x)`、`f'(x)`、`g(x)`、`P(x, y)`
                if rawWord.count == 1 {
                    let (primeSub, afterLetter) = consumePrimeAndSubscript(from: wordEnd)
                    if afterLetter < chars.count,
                       chars[afterLetter] == "(" || chars[afterLetter] == "（",
                       let argGroup = parseParenGroup(from: afterLetter),
                       !argGroup.content.trimmingCharacters(in: .whitespaces).isEmpty,
                       argGroup.content.count <= 24 {
                        let innerTrim = argGroup.content.trimmingCharacters(in: .whitespaces)
                        let argSpoken: String
                        if innerTrim.contains(",") || innerTrim.contains("，") {
                            let parts = innerTrim
                                .split(whereSeparator: { $0 == "," || $0 == "，" })
                                .map { normalizeForLesson(String($0).trimmingCharacters(in: .whitespaces), target: target).spokenText }
                            argSpoken = parts.joined(separator: "逗号")
                        } else {
                            argSpoken = normalizeForLesson(innerTrim, target: target).spokenText
                        }
                        let head = letterSpoken(ch) + primeSub
                        let glue = (target == .systemVoice) ? " " : ""
                        emit("\(head)\(glue)\(argSpoken)", rawStartChar: i, rawEndChar: argGroup.endIndex)
                        i = argGroup.endIndex
                        continue
                    }

                    // (2b) 简单代数单字母分式：`c/a`, `b/a`, `y/x`（避开 `I/O`, `m/s`）
                    if primeSub.isEmpty && afterLetter + 1 < chars.count && chars[afterLetter] == "/" {
                        let denCh = chars[afterLetter + 1]
                        let denFollowedByLetter = afterLetter + 2 < chars.count
                            && chars[afterLetter + 2].isASCII && (chars[afterLetter + 2].isLetter || chars[afterLetter + 2].isNumber || chars[afterLetter + 2] == "/")
                        let pairKey = "\(ch)/\(denCh)".lowercased()
                        let protectedPairs: Set<String> = ["i/o", "m/s", "b/s", "a/b"]
                        if denCh.isASCII && denCh.isLetter && !denFollowedByLetter && !protectedPairs.contains(pairKey),
                           "abchkmnpqrtxyz".contains(lowerWord),
                           "abchkmnpqrtxyz".contains(String(denCh).lowercased()) {
                            let denSpoken = letterSpoken(denCh)
                            let numSpoken = letterSpoken(ch)
                            emit("\(denSpoken)分之\(numSpoken)", rawStartChar: i, rawEndChar: afterLetter + 2)
                            i = afterLetter + 2
                            continue
                        }
                    }

                    // (2c) 连续带下标/撇号几何点名（如 `A₁B₁C₁`、`A'B'C'`、`A₁B₁`）：逐点精确映射
                    let head = letterSpoken(ch) + primeSub
                    emit(head, rawStartChar: i, rawEndChar: afterLetter)
                    i = afterLetter
                    continue
                }

                // (3) 全大写连续几何顶点 / 缩写（`AB`, `ABC`, `AD`, `AM`, `ON`, `CD`, `ABCD`）
                let allUppercase = rawWord.allSatisfy { $0.isASCII && $0.isUppercase }
                if allUppercase && shouldSpellUppercaseRun(rawWord, followedByLower: false) {
                    for idx in i..<wordEnd {
                        let isLast = (idx + 1 == wordEnd)
                        if isLast {
                            let (primeSub, afterLast) = consumePrimeAndSubscript(from: wordEnd)
                            let piece = letterSpoken(chars[idx]) + primeSub
                            emit(piece, rawStartChar: idx, rawEndChar: afterLast)
                            i = afterLast
                        } else {
                            let piece = (target == .systemVoice) ? "\(letterSpoken(chars[idx])) " : letterSpoken(chars[idx])
                            emit(piece, rawStartChar: idx, rawEndChar: idx + 1)
                        }
                    }
                    continue
                }

                // (4) 常见多字母英文专词 / 常规英文单词（如 `iPad`, `Apple`, `Swift`）直接保留不被拆散
                if preservedCommonWords.contains(lowerWord) || rawWord.count >= 2 {
                    emit(rawWord, rawStartChar: i, rawEndChar: wordEnd)
                    i = wordEnd
                    continue
                }
            }

            // 11. 单字符几何/希腊/数学符号
            if let mapped = singleSymbolSpeech[ch] {
                emit(mapped, rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            // 12. 换行归并为中文逗号停顿，连续空格去重
            if ch == "\n" || ch == "\r" {
                var j = i + 1
                while j < chars.count && (chars[j] == "\n" || chars[j] == "\r") { j += 1 }
                if !spoken.isEmpty && !spoken.hasSuffix("，") && !spoken.hasSuffix("。") && !spoken.hasSuffix("！") && !spoken.hasSuffix("？") {
                    emit("，", rawStartChar: i, rawEndChar: j)
                }
                i = j
                continue
            }

            // 13. 其余普通汉字与标点原样保留
            emit(String(ch), rawStartChar: i, rawEndChar: i + 1)
            i += 1
        }

        return NormalizedLessonSpeech(rawText: rawText, spokenText: spoken, segments: segments)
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
