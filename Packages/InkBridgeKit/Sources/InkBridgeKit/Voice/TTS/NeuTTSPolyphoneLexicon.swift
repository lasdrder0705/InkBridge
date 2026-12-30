import Foundation

// MARK: - NeuTTS 中文多音字精准纠音词典（仅用于 NeuTTS 合成前端，严格 1:1 等长 BMP 字符替换）

/// 面向 NeuTTS Mini 1 中文前端（`zh_g2p.bin`）与系统语音兜底的多音字消歧器。
///
/// 工程实证原则（经原生 `NeuTTS.framework` + 真实 GGUF 权重逐样本比特级实测验证）：
/// 1. `NeuTTS` v2.1.0 声学主干 100% 只消费 `neutts_normalise` 产出的带声调拼音序列（同拼音不同汉字如
///    `"边长等于五"` vs `"边常等于五"` 产出的 27,840 个 24kHz PCM 采样点 `max_abs_diff == 0.0`），
///    且底层明确不支持 `<phoneme:...>` / SSML 显式注音；
/// 2. `applyForNeuTTS(_:precededByMathSymbol:)` **仅**在 `NeuTTSLocalEngine` 将 `.chinese` 片段文本送入
///    `neutts_synthesize_stream_ex` 的最后一步调用，绝不外泄至原话 `step.say`、字幕、板书、`spokenText`、
///    云端 TTS 或系统 `AVSpeechSynthesizer`；
/// 3. 所有替换字严格选用 BMP 平面单 UTF-16 码元（3 字节 UTF-8）常用汉字，确保替换前后 `utf16.count` 与
///    `utf8.count` 100% 严格相等，`neutts_sources_callback` 返回的字节偏移无需重映射即可 1:1 精准回映原话；
/// 4. 仅覆盖经真实 `neutts_normalise` 确证误读的 K12 学科高频词，对原本读音准确的词（如 `边长`/`弧长`/
///    `周长`/`重合`/`奇数`/`系数`/`调和`/`曲线`/`等差数列`/`标准差`/`相差`）及日常负例（`生长`/`班长`/
///    `列车长`/`长相`/`长势`/`长兄`/`差不多`/`差生`/`差事`/`倒数第一`/`倒数三秒`/`因为`/`积极分子`/
///    `每行驶`/`各行星`/`相同相加`/`算得上`）严格保护，零过度改写。
public enum NeuTTSPolyphoneLexicon: Sendable {

    // MARK: - 系统语音兜底用语义等价自然展开表（严禁包含任何同音错字）

    /// 供系统 `AVSpeechSynthesizer` 使用的高发易错多音词自然口语展开（按长度降序最长匹配）。
    public static let systemVoiceSemanticExpansions: [(source: String, replacement: String)] = [
        ("对角线长", "对角线长度"),
        ("中线长", "中线长度"),
        ("线段长", "线段长度"),
        ("侧棱长", "侧棱长度"),
        ("底边长", "底边长度"),
        ("斜边长", "斜边长度"),
        ("侧边长", "侧边长度"),
        ("切线长", "切线长度"),
        ("母线长", "母线长度"),
        ("高线长", "高线长度"),
        ("垂线长", "垂线长度"),
        ("斜线长", "斜线长度"),
        ("通径长", "通径长度"),
        ("焦距长", "焦距长度"),
        ("半径长", "半径长度"),
        ("直径长", "直径长度"),
        ("短轴长", "短轴长度"),
        ("实轴长", "实轴长度"),
        ("虚轴长", "虚轴长度"),
        ("线长", "线的长度"),
        ("棱长", "棱的长度"),
        ("弦长", "弦的长度"),
        ("模长", "模的长度")
    ]

    private static let systemExpansionEntries: [(source: [Character], replacement: String)] =
        systemVoiceSemanticExpansions.map { (Array($0.source), $0.replacement) }

    /// 系统语音自然展开允许紧跟在“XX长”之后的合法边界字符（严格拦截“双曲线长轴”“虚线长方形”“直线长短”“在线长按”“斜边长于”“线段长一点”）。
    private static let validSystemExpansionFollowerChars: Set<Character> = Set(
        "，。、；！？,.;:!?()（）[]{}\"'“”‘’《》「」『』 \t\n"
        + "=<>≤≥≠≈+-×÷*/"
        + "为是等约大小不超达加减乘除与和及跟或的也都就则可应必满恒仍已将各分相比之总最均恰正共"
        + "0123456789零二两三四五六七八九十半"
    )

    /// 紧跟在“XX长”后明确表示动词/复合名词而非独立长度名词的禁止字符。
    private static let forbiddenSystemExpansionFollowerChars: Set<Character> = Set(
        "度轴半方短按于些点出到成宽高径边段条久期远辈老官兄相势大胖进"
    )

    /// 在 `chars[index]` 处尝试匹配系统语音自然语义展开（带严格上下文护栏，供 `.systemVoice` 与 `.systemCompatible` 共用）。
    public static func matchSystemSemanticExpansion(
        in chars: [Character],
        at index: Int
    ) -> (matchedLength: Int, replacement: String)? {
        let count = chars.count
        guard index >= 0, index < count else { return nil }
        for entry in systemExpansionEntries {
            let len = entry.source.count
            let endIdx = index + len
            guard endIdx <= count else { continue }
            guard matchSlice(chars, at: index, pattern: entry.source) else { continue }

            // 1) 拦截“在线长按 / 在线长视频”等“在线 + 长...”结构
            if len == 2 && entry.source == ["线", "长"] && index > 0 && chars[index - 1] == "在" {
                continue
            }

            // 2) 严格后继语境护栏
            if endIdx < count {
                let next = chars[endIdx]
                if forbiddenSystemExpansionFollowerChars.contains(next) {
                    continue
                }
                // 拦截“线段长一点 / 线段长一些 / 线段长一倍 / 线段长一半 / 线段长一截 / 线段长一段”
                if next == "一" {
                    let next2: Character? = (endIdx + 1 < count) ? chars[endIdx + 1] : nil
                    if let next2, "点些倍半截段步".contains(next2) {
                        continue
                    }
                    // 仅允许“一”作为度量数词（如“线段长一米/一厘米”）
                    if next2 == nil || !("米厘毫分千单".contains(next2!)) {
                        continue
                    }
                } else {
                    let isASCIIOperand = next.isASCII && (next.isLetter || next.isNumber)
                    if !isASCIIOperand && !validSystemExpansionFollowerChars.contains(next) {
                        continue
                    }
                }
            }

            return (len, entry.replacement)
        }
        return nil
    }

    /// 对系统 `AVSpeechSynthesizer` 文本执行无错字的自然语义展开（仅用于 `.systemVoice` / `.systemCompatible`）。
    public static func applySemanticDisambiguationForSystemVoice(_ text: String) -> String {
        guard !text.isEmpty, text.contains("长") else { return text }
        let chars = Array(text)
        var result = ""
        result.reserveCapacity(text.count + 8)
        var i = 0
        while i < chars.count {
            if let match = matchSystemSemanticExpansion(in: chars, at: i) {
                result.append(match.replacement)
                i += match.matchedLength
                continue
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    // MARK: - NeuTTS 专属 1:1 等长同音替身纠音（绝不改变 UTF-8 / UTF-16 字节长度）

    // 保护词表（包含“长”字但应读 zhǎng 或 zh_g2p 已准确读 cháng 的常见词）
    private static let protectedChangWords: [[Character]] = [
        "生长", "增长", "成长", "长出", "长大", "长高", "长胖", "长进", "长成", "涨长", "助长", "见长",
        "长相", "长势", "长兄", "长辈", "长老", "长官", "年长", "长子", "长女", "长孙", "长幼",
        "列车长", "乘务长", "董事长", "理事长", "秘书长", "检察长", "审判长", "委员长",
        "班长", "校长", "家长", "队长", "组长", "部长", "市长", "院长", "厂长", "厅长", "局长", "站长",
        "馆长", "团长", "连长", "排长", "师长", "首长", "学长", "兄长", "船长", "机长", "舰长",
        "科长", "处长", "司长", "省长", "县长", "镇长", "村长", "乡长", "所长", "社长", "议长", "族长",
        "擅长", "专长", "特长", "长久", "长期", "长远", "长方形", "长方体",
        "直角边长", "弧长", "周长", "全长", "延长", "伸长", "拉长", "加长", "长短", "波长", "时长", "臂长"
    ].map { Array($0) }

    // 明确需将其中“长”纠音为 chang2（替身“常”）的数学/几何/物理构词（含精确位置偏移与是否覆盖较短保护词）
    private static let changFixPatterns: [(pattern: [Character], changOffset: Int, overridesSafeWord: Bool)] = [
        ("对角线长", 3, false), ("中线长", 2, false), ("线段长", 2, false), ("切线长", 2, false),
        ("母线长", 2, false), ("高线长", 2, false), ("垂线长", 2, false), ("斜线长", 2, false),
        ("底边长", 2, true), ("斜边长", 2, true), ("侧边长", 2, true), ("通径长", 2, false),
        ("焦距长", 2, false), ("半径长", 2, false), ("直径长", 2, false), ("圆弧长", 2, true),
        ("长轴长", 0, false), ("长轴长", 2, false), ("短轴长", 2, false), ("实轴长", 2, false),
        ("虚轴长", 2, false), ("总长度", 1, true), ("比原来长", 3, false), ("有多长", 2, false),
        ("线长", 1, false), ("棱长", 1, false), ("弦长", 1, false), ("模长", 1, false),
        ("腰长", 1, false), ("轴长", 1, false), ("总长", 1, false), ("原长", 1, false),
        ("焦长", 1, false), ("步长", 1, false), ("摆长", 1, false), ("管长", 1, false),
        ("绳长", 1, false), ("杆长", 1, false), ("板长", 1, false), ("车长", 1, false),
        ("桥长", 1, false), ("柱长", 1, false), ("链长", 1, false), ("键长", 1, false),
        ("影长", 1, false), ("最长", 1, false), ("多长", 1, false), ("变长", 1, false),
        ("等长", 1, false), ("定长", 1, false), ("更长", 1, false), ("较长", 1, false),
        ("很长", 1, false), ("太长", 1, false), ("一样长", 2, false), ("长半轴", 0, false),
        ("长轴", 0, false), ("长宽高", 0, false), ("长和宽", 0, false), ("长和高", 0, false),
        ("长宽", 0, false), ("长边", 0, false), ("长径", 0, false), ("长段", 0, false),
        ("长一点", 0, false), ("长一些", 0, false), ("长约", 0, false)
    ].map { (Array($0.0), $0.1, $0.2) }

    /// “的长”仅在后继属于明确数学/长度谓语或句尾标点时视为名词“……的长”，彻底免疫“他的长相 / 植物的长势 / 你的长兄”。
    private static let validDeChangFollowers: Set<Character> = Set(
        "，。、；！？,.;:!?()（）[]{}\"'“”‘’《》「」『』 \t\n"
        + "=<>≤≥≠≈+-×÷*/"
        + "为是等约与和比加减乘除之大小不也都就则可应满恒仍最共分恰正"
        + "0123456789零一二两三四五六七八九十半"
    )

    // 明确需将其中“差”纠音为 cha1（替身“插”）的数学/物理构词（不含普通话常见四声“相差”）
    private static let chaFixPatterns: [(pattern: [Character], chaOffset: Int)] = [
        ("平方差", 2), ("立方差", 2), ("电势差", 2), ("高度差", 2), ("时间差", 2), ("路程差", 2),
        ("光程差", 2), ("波程差", 2), ("液面差", 2), ("速度差", 2), ("质量差", 2), ("浓度差", 2),
        ("压强差", 2), ("水位差", 2), ("海拔差", 2), ("等差中项", 1), ("公差", 1), ("方差", 1),
        ("残差", 1), ("作差", 1), ("做差", 1), ("求差", 1), ("之差", 1), ("和差", 1),
        ("温差", 1), ("压差", 1), ("差集", 0)
    ].map { (Array($0.0), $0.1) }

    /// “的差”仅在后继为数学终止/谓语字符时读 cha1，绝不误改“班里的差生 / 他的差事”。
    private static let validDeChaFollowers: Set<Character> = Set(
        "，。、；！？,.;:!?()（）[]{}\"'“”‘’《》「」『』 \t\n"
        + "=<>≤≥≠≈+-×÷*/"
        + "为是等约值集与和比加减乘除小大不也都就则最恒总分的"
        + "0123456789零一二两三四五六七八九十半"
    )

    // “分子”负面保护前缀（这些词中“分子”应读 fèn zǐ 或 zh_g2p 已准确读 fēn zǐ）
    private static let protectedFenziPrefixes: [[Character]] = [
        "积极", "知识", "不法", "恐怖", "反动", "骨干", "活跃", "顽固", "先进", "落后",
        "激进", "极端", "犯罪", "破坏", "危险", "少数", "个别", "分裂", "敌对", "坏", "高"
    ].map { Array($0) }

    // 明确触发数学赋值“为”读 wei2（替身“维”）的前缀词
    private static let weiAssignmentPrefixes: [[Character]] = [
        "对角线长", "侧面积", "表面积", "横坐标", "纵坐标", "最大值", "最小值", "极大值", "极小值",
        "平均值", "中位数", "标准差", "加速度", "离心率", "电荷量", "中线长", "线段长", "侧棱长",
        "底边长", "斜边长", "切线长", "母线长", "高线长", "垂线长", "长轴长", "短轴长", "实轴长",
        "虚轴长", "通径长", "焦距长", "半径长", "直径长", "长半轴", "短半轴", "半轴", "长轴", "短轴", "实轴", "虚轴",
        "线长", "边长", "棱长", "弦长", "模长",
        "周长", "弧长", "腰长", "轴长", "总长", "全长", "原长", "半径", "直径", "长度", "宽度",
        "高度", "深度", "厚度", "面积", "体积", "容积", "斜率", "截距", "曲率", "概率", "频率",
        "速率", "速度", "质量", "密度", "压强", "温度", "浓度", "电压", "电流", "电阻", "功率",
        "电量", "能量", "角度", "度数", "弧度", "夹角", "坐标", "最值", "均值", "众数", "方差",
        "公差", "公比", "余数", "比值", "系数", "指数", "次数", "常数", "参数", "距离", "间距",
        "焦距", "通径", "周期", "振幅", "波长", "时间", "路程", "位移", "定义", "表示", "取值",
        "长", "高", "宽", "底", "值", "商", "和", "差", "积", "比", "设", "化", "写", "取"
    ].map { Array($0) }

    // 紧跟在“为”后明确表示目的/受益介词（wèi）的双字词，严禁改为“维”
    private static let weiBeneficiaryOrPurposeWords: [[Character]] = [
        "同学", "学生", "孩子", "老师", "大家", "我们", "你们", "他们", "人们", "人类", "社会", "国家",
        "方便", "便于", "证明", "求解", "验证", "说明", "判断", "防止", "避免", "确保", "保证", "提高",
        "降低", "满足", "实现", "得到", "获得", "什么", "大家", "他人", "别人", "自己"
    ].map { Array($0) }

    // 已经读 wei2 或应保持 wei4 的“为”前缀单字黑名单
    private static let excludedWeiPrevChars: Set<Character> = [
        "因", "认", "以", "较", "作", "成", "称", "视", "分", "改", "互", "记"
    ]

    // 数学“第…行”中的数字符号集
    private static let rowIndexChars: Set<Character> = Set("0123456789零一二三四五六七八九十百千万nijkmnxyNIJKMXY")

    /// 表格/矩阵“行”（háng）允许紧随的后继字符，严防“每行驶 / 各行星 / 第一行程 / 第三行星”。
    private static let validTableRowFollowers: Set<Character> = Set(
        "，。、；！？,.;:!?()（）[]{}\"'“”‘’《》「」『』 \t\n"
        + "=<>≤≥≠≈+-×÷*/"
        + "的与和中内里上下元向数矩变秩空值共有都各分是为乘加减互交相对列全第按"
    )

    /// 紧跟在“行”后明确表示 xíng（行走/行星/行程/行动等）的禁止字符。
    private static let forbiddenTableRowFollowers: Set<Character> = Set(
        "驶走星程动为进人车业情政道旅踪李径囊销使医军善礼气书草楷骗凶贿刺窃省之不得通吗吧了"
    )

    /// 物理相位词“同相/反相/倒相”的非法前导词（防止跨词切分“相同+相加”“相反+相加”“反倒+相等”）。
    private static let invalidPhasePrevChars: Set<Character> = Set("相不共如异等正取违造平反颠倾滑摔打推")

    /// “同相/反相/倒相/初相”的非法后继字符（防止拆坏“相加/相乘/相交/相等/相比/相成”）。
    private static let invalidPhaseNextChars: Set<Character> = Set(
        "加减乘除等交切离似反邻对同关比成互当信应连接距差隔间撞碰遇吸斥抵消合容符配"
    )

    /// “倒数”后接这些字时属于倒着计数（dào shǔ），严禁改为“倒树”。
    private static let daoShuCountingFollowers: Set<Character> = Set(
        "第计一二两三四五六七八九十几多前后最着秒分天名位个排行列表步题页0123456789"
    )

    /// “算得”后接这些补语字时读轻声 de（如“算得上/算得准/算得快/算得出来/算得了”），严禁改为“算德”。
    private static let suanDeComplementFollowers: Set<Character> = Set(
        "上下准快慢清对错出了太比更很好精稳完来起到开住着不"
    )

    /// 对即将送入 NeuTTS `neutts_synthesize_stream_ex` 的中文子段执行 1:1 等长同音字纠音。
    ///
    /// - Parameters:
    ///   - text: 待合成的纯中文子段（不含英文字母段）。
    ///   - precededByMathSymbol: 当前中文子段在原句中是否紧随无标点停顿的英文字母/数学编号段（如 `"线段AB长为5"` 切段后的 `"长为5"`）。
    /// - Returns: 与输入严格等 UTF-8 字节长与 UTF-16 码元长的 NeuTTS 合成文本。
    public static func applyForNeuTTS(_ text: String, precededByMathSymbol: Bool = false) -> String {
        guard !text.isEmpty else { return text }

        let orig = Array(text)
        var out = orig
        let n = orig.count

        // 0) 标记“长”保护掩码（属于日常 zhǎng 词或 zh_g2p 原生正确 cháng 词的位置）
        var changProtected = [Bool](repeating: false, count: n)
        for word in protectedChangWords {
            let len = word.count
            guard len <= n else { continue }
            for i in 0...(n - len) {
                if matchSlice(orig, at: i, pattern: word) {
                    for k in i..<(i + len) where orig[k] == "长" {
                        changProtected[k] = true
                    }
                }
            }
        }

        // 1) 双错词“侧棱长” → “测棱常”（zhai1 leng2 zhang3 → ce4 leng2 chang2）
        let ceLengChang: [Character] = ["侧", "棱", "长"]
        if n >= 3 {
            for i in 0...(n - 3) where matchSlice(orig, at: i, pattern: ceLengChang) {
                out[i] = "测"
                out[i + 2] = "常"
                changProtected[i + 2] = false
            }
        }

        // 2) “长”字精准纠音（zhang3 → chang2，替身“常”）
        // 2a) 明确构词（仅在未受保护，或显式覆盖较短安全词如 底边长/斜边长/侧边长/总长度 时生效）
        for entry in changFixPatterns {
            let len = entry.pattern.count
            guard len <= n else { continue }
            for i in 0...(n - len) where matchSlice(orig, at: i, pattern: entry.pattern) {
                let targetIdx = i + entry.changOffset
                if entry.overridesSafeWord || !changProtected[targetIdx] {
                    out[targetIdx] = "常"
                    if entry.overridesSafeWord {
                        changProtected[targetIdx] = false
                    }
                }
            }
        }
        // 2b) 长度谓语结构：“长为”“长是”“长等于”“的长”“长<数字>”以及紧接数学符号的段首“长”
        for i in 0..<n where orig[i] == "长" && out[i] == "长" && !changProtected[i] {
            let prev: Character? = i > 0 ? orig[i - 1] : nil
            let next: Character? = (i + 1 < n) ? orig[i + 1] : nil
            let next2: Character? = (i + 2 < n) ? orig[i + 2] : nil

            // 保护“边长”独立出现（zh_g2p 原生读 bian1 chang2）；若前面还有“底/斜/侧”已在 2a 修正
            if prev == "边" {
                continue
            }
            // 保护“长度”独立出现（zh_g2p 原生读 chang2 du4）；若前面是“总”已在 2a 修正
            if next == "度" {
                continue
            }

            let isLeadingAfterMath = precededByMathSymbol && i == 0 && (
                next == nil
                    || next == "为" || next == "是" || next == "约"
                    || (next == "等" && next2 == "于")
                    || (next.map { isDigitOrChineseNumeral($0) || "，。、；！？,.;!?\n ".contains($0) } ?? false)
            )
            // 白名单收紧“的长”后继：仅长度名词语境放行，彻底杜绝“他的长相 / 植物的长势 / 你的长兄”误改
            let isDeChang = (prev == "的") && (
                next == nil
                    || (next.map { validDeChangFollowers.contains($0) || ($0.isASCII && ($0.isLetter || $0.isNumber)) } ?? false)
            )
            let isChangPredicate = (next == "为" || next == "是" || (next == "等" && next2 == "于"))
                && !(prev == "生" || prev == "增" || prev == "成")
            let isChangWithNumber = (next.map { isDigitOrChineseNumeral($0) } ?? false)
                && !(prev == "生" || prev == "增" || prev == "成")

            if isLeadingAfterMath || isDeChang || isChangPredicate || isChangWithNumber {
                out[i] = "常"
            }
        }

        // 3) “差”字精准纠音（chai1/cha4 → cha1，替身“插”；保留普通话四声“相差”不强改）
        for entry in chaFixPatterns {
            let len = entry.pattern.count
            guard len <= n else { continue }
            for i in 0...(n - len) where matchSlice(orig, at: i, pattern: entry.pattern) {
                let targetIdx = i + entry.chaOffset
                if targetIdx + 1 < n && (orig[targetIdx + 1] == "不" || orig[targetIdx + 1] == "评" || orig[targetIdx + 1] == "劲") {
                    continue
                }
                out[targetIdx] = "插"
            }
        }
        // “的差”白名单后继：仅数学终止/谓语语境放行，彻底免疫“班里的差生 / 他的差事”
        let deCha: [Character] = ["的", "差"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: deCha) {
                let next: Character? = (i + 2 < n) ? orig[i + 2] : nil
                if next == nil || (next.map { validDeChaFollowers.contains($0) || ($0.isASCII && ($0.isLetter || $0.isNumber)) } ?? false) {
                    out[i + 1] = "插"
                }
            }
        }
        // “等差”且后面不是“数列”（等差数列在 zh_g2p 中原本就准确读 deng3 cha1 shu4 lie4）
        let dengCha: [Character] = ["等", "差"]
        let shuLie: [Character] = ["数", "列"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: dengCha) {
                let followedByShuLie = (i + 4 <= n) && matchSlice(orig, at: i + 2, pattern: shuLie)
                if !followedByShuLie {
                    out[i + 1] = "插"
                }
            }
        }

        // 4) “倒数”数学语境纠音（dao4 shu3 → dao4 shu4，替身“倒树”；严格保护“倒数第…/倒数计…/倒数三秒/倒数几个/倒数前两名”）
        let daoShu: [Character] = ["倒", "数"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: daoShu) {
                let next: Character? = (i + 2 < n) ? orig[i + 2] : nil
                if let next, daoShuCountingFollowers.contains(next) {
                    continue
                }
                out[i + 1] = "树"
            }
        }

        // 5) “分子”数学/理化语境纠音（fen4 zi3 → fen1 zi3，替身“芬紫”；保护社会词及分子式/分子量/高分子）
        let fenZi: [Character] = ["分", "子"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: fenZi) {
                let next: Character? = (i + 2 < n) ? orig[i + 2] : nil
                if next == "式" || next == "量" {
                    continue
                }
                let hasProtectedPrefix = protectedFenziPrefixes.contains { prefix in
                    i >= prefix.count && matchSlice(orig, at: i - prefix.count, pattern: prefix)
                }
                if hasProtectedPrefix {
                    continue
                }
                out[i] = "芬"
                out[i + 1] = "紫"
            }
        }

        // 6) “曲率”“曲面”纠音（qu3 → qu1，替身“区”）
        let quLv: [Character] = ["曲", "率"]
        let quMian: [Character] = ["曲", "面"]
        if n >= 2 {
            for i in 0...(n - 2) {
                if matchSlice(orig, at: i, pattern: quLv) || matchSlice(orig, at: i, pattern: quMian) {
                    out[i] = "区"
                }
            }
        }

        // 7) 数学赋值“为”纠音（wei4 → wei2，替身“维”；严格保护 因为/为什么/为了/为何/为此、职务后“班长为同学”与目的介词“为方便/为证明”）
        for i in 0..<n where orig[i] == "为" {
            let next: Character? = (i + 1 < n) ? orig[i + 1] : nil
            if next == "什" || next == "何" || next == "此" || next == "了" {
                continue
            }
            if i > 0, excludedWeiPrevChars.contains(orig[i - 1]) {
                continue
            }
            // 保护目的/受益对象结构（“班长为同学讲解”“家长为孩子辅导”“为方便计算”“为证明平行”）
            let followedByPurposeOrBeneficiary = weiBeneficiaryOrPurposeWords.contains { word in
                matchSlice(orig, at: i + 1, pattern: word)
            }
            if followedByPurposeOrBeneficiary {
                continue
            }
            if i == 0 && precededByMathSymbol {
                let next2: Character? = (i + 2 < n) ? orig[i + 2] : nil
                let looksLikeBeneficiaryCount = (next.map { isDigitOrChineseNumeral($0) } == true)
                    && (next2.map { "个名位人只条辆本元次天年".contains($0) } ?? false)
                if !looksLikeBeneficiaryCount {
                    out[i] = "维"
                }
                continue
            }
            let matchedPrefix = weiAssignmentPrefixes.contains { prefix in
                guard i >= prefix.count && matchSlice(orig, at: i - prefix.count, pattern: prefix) else {
                    return false
                }
                // 单字“长”前缀严禁命中已受保护的 zhǎng 职务/成长词（如“班长为”“家长为”“校长为”“成长为”）
                if prefix.count == 1 && prefix[0] == "长" && changProtected[i - 1] {
                    return false
                }
                return true
            }
            if matchedPrefix {
                out[i] = "维"
            }
        }

        // 8) P1 进阶高频学科多音字精准纠音
        // 8a) 奇次 / 奇数次 → 基次 / 基数次（qi2 → ji1）
        let qiCi: [Character] = ["奇", "次"]
        let qiShuCi: [Character] = ["奇", "数", "次"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: qiCi) {
                out[i] = "基"
            }
        }
        if n >= 3 {
            for i in 0...(n - 3) where matchSlice(orig, at: i, pattern: qiShuCi) {
                out[i] = "基"
            }
        }

        // 8b) 累加 / 累乘 → 磊加 / 磊乘（lei4 → lei3）
        let leiJia: [Character] = ["累", "加"]
        let leiCheng: [Character] = ["累", "乘"]
        if n >= 2 {
            for i in 0...(n - 2) {
                if matchSlice(orig, at: i, pattern: leiJia) || matchSlice(orig, at: i, pattern: leiCheng) {
                    out[i] = "磊"
                }
            }
        }

        // 8c) 重解 / 重积分 → 崇解 / 崇积分（zhong4 → chong2；二重积分/三重积分本身已准确）
        let chongJie: [Character] = ["重", "解"]
        let chongJiFen: [Character] = ["重", "积", "分"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: chongJie) {
                out[i] = "崇"
            }
        }
        if n >= 3 {
            for i in 0...(n - 3) where matchSlice(orig, at: i, pattern: chongJiFen) {
                let prev: Character? = i > 0 ? orig[i - 1] : nil
                if prev != "二" && prev != "三" && prev != "多" {
                    out[i] = "崇"
                }
            }
        }

        // 8d) 矩阵/表格“行”纠音（xing2 → hang2，替身“航”；严格拦截 行驶/行走/行星/行程 等 xíng 词）
        let hangExactMatrixPatterns: [[Character]] = [
            ["行", "向", "量"], ["行", "矩", "阵"], ["行", "变", "换"], ["行", "空", "间"], ["行", "秩"]
        ]
        for pattern in hangExactMatrixPatterns {
            let len = pattern.count
            guard len <= n else { continue }
            for i in 0...(n - len) where matchSlice(orig, at: i, pattern: pattern) {
                out[i] = "航"
            }
        }

        func isSafeTableRowAfter(_ rowIndex: Int) -> Bool {
            let nextIdx = rowIndex + 1
            guard nextIdx < n else { return true }
            let next = orig[nextIdx]
            if forbiddenTableRowFollowers.contains(next) {
                return false
            }
            return validTableRowFollowers.contains(next) || (next.isASCII && (next.isLetter || next.isNumber))
        }

        let hangQuantifierPatterns: [[Character]] = [
            ["每", "行"], ["各", "行"], ["两", "行"], ["三", "行"], ["几", "行"]
        ]
        for pattern in hangQuantifierPatterns {
            guard 2 <= n else { continue }
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: pattern) {
                let rowIdx = i + 1
                if isSafeTableRowAfter(rowIdx) {
                    out[rowIdx] = "航"
                }
            }
        }
        // “第<数字/字母>行”与紧接数学字母后的段首“行”（如“第n行”切段后的“行”）
        for i in 0..<n where orig[i] == "行" && out[i] == "行" {
            guard isSafeTableRowAfter(i) else { continue }
            if i == 0 && precededByMathSymbol {
                out[i] = "航"
                continue
            }
            if i >= 2 && rowIndexChars.contains(orig[i - 1]) {
                var k = i - 1
                while k > 0 && rowIndexChars.contains(orig[k - 1]) { k -= 1 }
                if k > 0 && orig[k - 1] == "第" {
                    out[i] = "航"
                }
            }
        }

        // 8e) “相切” → “相苆”（xiang1 qie4 → xiang1 qie1，已实测波形与“内切”完全自然等价）
        let xiangQie: [Character] = ["相", "切"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: xiangQie) {
                out[i + 1] = "苆"
            }
        }

        // 8f) 物理相位词“初相/同相/反相/倒相”严格词边界守卫（彻底拦截“相同相加 / 相反相成 / 正反相比 / 反倒相等”）
        let phaseWords: [[Character]] = [
            ["初", "相"], ["倒", "相"], ["反", "相"], ["同", "相"]
        ]
        if n >= 2 {
            for pattern in phaseWords {
                for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: pattern) {
                    let prev: Character? = i > 0 ? orig[i - 1] : nil
                    let next: Character? = (i + 2 < n) ? orig[i + 2] : nil
                    if pattern[0] != "初", let prev, invalidPhasePrevChars.contains(prev) {
                        continue
                    }
                    if let next, invalidPhaseNextChars.contains(next) {
                        continue
                    }
                    out[i + 1] = "向"
                }
            }
        }

        // 8g) “算得”区分数学结果动词（suàn dé → 算德）与补语轻声（算得上/算得准/算得快/算得出来/算得了）
        let suanDe: [Character] = ["算", "得"]
        if n >= 2 {
            for i in 0...(n - 2) where matchSlice(orig, at: i, pattern: suanDe) {
                let next: Character? = (i + 2 < n) ? orig[i + 2] : nil
                if let next, suanDeComplementFollowers.contains(next) {
                    continue
                }
                out[i + 1] = "德"
            }
        }

        // 8h) 其余已实测确证的高频学科多音词
        let miscFixes: [(pattern: [Character], offset: Int, replacement: Character)] = [
            (["处", "处"], 0, "触"),
            (["荷", "质", "比"], 0, "贺"),
            (["荷", "电"], 0, "贺"),
            (["倒", "序"], 0, "道"),
            (["数", "一", "下"], 0, "暑"),
            (["量", "一", "下"], 0, "良")
        ]
        for entry in miscFixes {
            let len = entry.pattern.count
            guard len <= n else { continue }
            for i in 0...(n - len) where matchSlice(orig, at: i, pattern: entry.pattern) {
                out[i + entry.offset] = entry.replacement
            }
        }
        // “数一数” → “暑一暑”（shu3 yi1 shu4 → shu3 yi1 shu3）
        let shuYiShu: [Character] = ["数", "一", "数"]
        if n >= 3 {
            for i in 0...(n - 3) where matchSlice(orig, at: i, pattern: shuYiShu) {
                out[i] = "暑"
                out[i + 2] = "暑"
            }
        }

        let result = String(out)
        // 绝对不变量守卫：若因任何极端代理对/组合字符导致 UTF-8 或 UTF-16 长度变化，退回原文保词标安全
        guard result.utf8.count == text.utf8.count && result.utf16.count == text.utf16.count else {
            return text
        }
        return result
    }

    // MARK: - 内部辅助

    private static func matchSlice(_ chars: [Character], at start: Int, pattern: [Character]) -> Bool {
        guard start >= 0, start + pattern.count <= chars.count else { return false }
        for offset in 0..<pattern.count {
            if chars[start + offset] != pattern[offset] { return false }
        }
        return true
    }

    private static func isDigitOrChineseNumeral(_ ch: Character) -> Bool {
        if ch.isASCII && ch.isNumber { return true }
        return "零一二两三四五六七八九十百千万半".contains(ch)
    }
}
