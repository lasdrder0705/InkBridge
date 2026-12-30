import Foundation
import XCTest
@testable import InkBridgeKit
#if canImport(NeuTTSRuntime)
import NeuTTSRuntime
#endif

// MARK: - NeuTTS 本地语音合成、数学字母读音规范化、流式切分保护与真实权重端到端测试

final class LocalTTSTests: XCTestCase {

    // MARK: 1. 数学与字母双语分段规范化（零中文拟音 + 同音色英文伴侣路由）

    private static let forbiddenChineseLetterPhonetics: [String] = [
        "艾弗", "艾奇", "艾勒", "艾姆", "艾尔", "艾斯", "达不溜", "艾克斯", "贼"
    ]

    private func assertNoChineseLetterPhonetics(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for bad in Self.forbiddenChineseLetterPhonetics {
            XCTAssertFalse(
                text.contains(bad),
                "严禁出现割裂中文拟音 '\(bad)'，实际：\(text)",
                file: file,
                line: line
            )
        }
    }

    func testAll26LettersUppercaseAndLowercaseRoutedToEnglishLettersWithoutChinesePhonetics() {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

        for upper in alphabet {
            let upperInput = "点\(upper)在直线上"
            let upperOut = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(upperInput)
            assertNoChineseLetterPhonetics(upperOut)
            XCTAssertTrue(upperOut.contains(String(upper)), "大写单字母 \(upper) 应保留拉丁字母：\(upperOut)")

            let upperSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(upperInput)
            let upperLetters = upperSegs.flatMap { seg -> [Character] in
                if case let .englishLetters(units, _) = seg { return units.map(\.uppercaseLetter) }
                return []
            }
            XCTAssertEqual(upperLetters, [upper], "大写单字母 \(upper) 必须路由到 .englishLetters：\(upperSegs)")

            let lower = Character(String(upper).lowercased())
            let lowerInput = "参数\(lower)的值"
            let lowerOut = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(lowerInput)
            assertNoChineseLetterPhonetics(lowerOut)
            XCTAssertTrue(lowerOut.contains(String(lower)), "小写单字母 \(lower) 应保留拉丁字母：\(lowerOut)")

            let lowerSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(lowerInput)
            let lowerLetters = lowerSegs.flatMap { seg -> [Character] in
                if case let .englishLetters(units, _) = seg { return units.map(\.uppercaseLetter) }
                return []
            }
            XCTAssertEqual(lowerLetters, [upper], "小写单字母 \(lower) 必须路由到 .englishLetters([\'\(upper)\'])：\(lowerSegs)")
        }
    }

    func testGeometricVerticesSubscriptsPrimesAndEnumerationPauses() {
        let s1Raw = "在△ABC中，∠ABC = 90°，连接AD、AM、ON与CD。"
        let s1 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(s1Raw)
        assertNoChineseLetterPhonetics(s1)
        XCTAssertTrue(s1.contains("三角形"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("A B C"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("角"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("A D"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("A M"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("O N"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("C D"), "实测：\(s1)")

        let s1Segs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(s1Raw)
        let s1LetterGroups: [(String, Int)] = s1Segs.compactMap { seg in
            if case let .englishLetters(units, pause) = seg {
                return (String(units.map(\.uppercaseLetter)), pause)
            }
            return nil
        }
        XCTAssertEqual(s1LetterGroups.map(\.0), ["ABC", "ABC", "AD", "AM", "ON", "CD"])
        XCTAssertGreaterThanOrEqual(s1LetterGroups[2].1, 90, "顿号分隔的 AD 后应保留柔和停顿")
        XCTAssertGreaterThanOrEqual(s1LetterGroups[3].1, 90, "顿号分隔的 AM 后应保留柔和停顿")

        let s2Raw = "将A₁B₁C₁沿点A'和P'平移，求|AB|。"
        let s2 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(s2Raw)
        assertNoChineseLetterPhonetics(s2)
        XCTAssertTrue(s2.contains("A一B一C一") || s2.contains("A一 B一 C一"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("A撇"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("P撇"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("A B的长度"), "实测：\(s2)")

        let s2Segs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(s2Raw)
        let s2Letters = s2Segs.flatMap { seg -> [Character] in
            if case let .englishLetters(units, _) = seg { return units.map(\.uppercaseLetter) }
            return []
        }
        XCTAssertEqual(String(s2Letters), "ABCAPAB")

        // 列举型单字母停顿：点 F、点 H、点 L...
        let enumRaw = "请分别看点 F、点 H、点 L、点 M、点 R、点 S、点 X、点 Z 的位置。"
        let enumSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(enumRaw)
        let enumLetterGroups: [(String, Int)] = enumSegs.compactMap { seg in
            if case let .englishLetters(units, pause) = seg {
                return (String(units.map(\.uppercaseLetter)), pause)
            }
            return nil
        }
        XCTAssertEqual(enumLetterGroups.map(\.0), ["F", "H", "L", "M", "R", "S", "X", "Z"])
        for idx in 0..<7 {
            XCTAssertGreaterThanOrEqual(enumLetterGroups[idx].1, 90, "第 \(idx) 个列举字母后应有顿号停顿")
        }
    }

    func testChineseUnitsInterceptionDistinguishesMathFromPhysicalUnits() {
        let mathRaw = "已知f(x) = 2x + 3F + 3A - 2m，且f'(x) = 2。"
        let mathExpr = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(mathRaw)
        assertNoChineseLetterPhonetics(mathExpr)
        XCTAssertTrue(mathExpr.contains("f x"), "f(x) 应平滑拆为 f x：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("二倍x") || mathExpr.contains("二倍 x"), "2x 应读为二倍 + x：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("三F") || mathExpr.contains("三 F"), "3F 应读为三 + F：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("三A") || mathExpr.contains("三 A"), "3A 不得被误读成安培：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("二倍m") || mathExpr.contains("二倍 m"), "2m 在代数式中不得误读成米：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("f撇x") || mathExpr.contains("f撇 x"), "f'(x) 应读为 f + 撇 + x：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("安培"), "数学式不应出现安培：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("米"), "数学式不应出现米：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("到"), "减号不得误判为范围词'到'：\(mathExpr)")

        let mathSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(mathRaw)
        let mathLetters = mathSegs.flatMap { seg -> [Character] in
            if case let .englishLetters(units, _) = seg { return units.map(\.uppercaseLetter) }
            return []
        }
        XCTAssertEqual(String(mathLetters), "FXXFAMFX")

        let physicsRaw = "物体重5kg，线段长10cm，行驶30km，速度10 m/s，身高长5m，电流3A。"
        let physics = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(physicsRaw)
        XCTAssertTrue(physics.contains("五千克"), "5kg 应保留千克：\(physics)")
        XCTAssertTrue(physics.contains("十厘米"), "10cm 应保留厘米：\(physics)")
        XCTAssertTrue(physics.contains("三十千米"), "30km 应保留千米：\(physics)")
        XCTAssertTrue(physics.contains("十米每秒"), "10 m/s 应保留米每秒：\(physics)")
        XCTAssertTrue(physics.contains("五米"), "计量上下文 5m 应读米：\(physics)")
        XCTAssertTrue(physics.contains("三安培"), "电流上下文 3A 应读安培：\(physics)")

        // 纯物理单位句应合并为单一 .chinese 段，零英文切换开销
        let physicsSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(physicsRaw)
        XCTAssertEqual(physicsSegs.count, 1, "纯物理单位句不应切出英文段：\(physicsSegs)")
        if case .chinese = physicsSegs[0] { } else {
            XCTFail("纯物理单位句应为 .chinese 段：\(physicsSegs)")
        }
    }

    func testRangesBracketsFunctionsCoordsAndPreservedEnglishWords() {
        let rangeRaw = "计算 A - B 与 x - y，点P(x, y)满足 sin(x) + cos(x) = tan(x) + log(x) + ln(x)，lim 趋近于 0。"
        let rangeAndCoord = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(rangeRaw)
        assertNoChineseLetterPhonetics(rangeAndCoord)
        XCTAssertTrue(rangeAndCoord.contains("A 减 B") || rangeAndCoord.contains("A减B"), "A - B 应读减：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("x 减 y") || rangeAndCoord.contains("x减y"), "x - y 应读减：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("正弦x") || rangeAndCoord.contains("正弦 x"), "sin(x) 应读正弦：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("余弦x") || rangeAndCoord.contains("余弦 x"), "cos(x) 应读余弦：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("正切x") || rangeAndCoord.contains("正切 x"), "tan(x) 应读正切：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("对数x") || rangeAndCoord.contains("对数 x"), "log(x) 应读对数：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("自然对数x") || rangeAndCoord.contains("自然对数 x"), "ln(x) 应读自然对数：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("极限"), "lim 应读极限：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("x逗号y"), "坐标 (x, y) 应流畅读出：\(rangeAndCoord)")

        let preservedRaw = "在 iPad 上用 Swift 和 Python 调 API 调试几何图形△ABC。"
        let preserved = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(preservedRaw)
        assertNoChineseLetterPhonetics(preserved)
        XCTAssertTrue(preserved.contains("iPad"))
        XCTAssertTrue(preserved.contains("Swift"))
        XCTAssertTrue(preserved.contains("Python"))
        XCTAssertTrue(preserved.contains("API"))
        XCTAssertTrue(preserved.contains("三角形"))

        let preservedSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(preservedRaw)
        let phrases: [String] = preservedSegs.compactMap { seg in
            if case let .englishPhrase(word, _, _) = seg { return word }
            return nil
        }
        XCTAssertEqual(phrases, ["iPad", "Swift", "Python", "API"], "常见英文专词必须路由至 .englishPhrase：\(preservedSegs)")
        let letterGroups: [String] = preservedSegs.compactMap { seg in
            if case let .englishLetters(units, _) = seg { return String(units.map(\.uppercaseLetter)) }
            return nil
        }
        XCTAssertEqual(letterGroups, ["ABC"], "几何顶点必须路由至 .englishLetters：\(preservedSegs)")
    }

    func testLessonSpeechNormalizerUTF16MappingIsReversibleAndBackwardCompatible() {
        let raw = "在△ABC中，已知f(x) = 2x + 3F，求点F到线段AB的距离。"
        let neuNorm = LessonSpeechNormalizer.normalizeForSpeech(raw, target: .neuTTSChinese)

        XCTAssertEqual(neuNorm.rawText, raw)
        assertNoChineseLetterPhonetics(neuNorm.spokenText)
        XCTAssertTrue(neuNorm.spokenText.contains("三角形"))
        XCTAssertTrue(neuNorm.spokenText.contains("A B C"))
        XCTAssertTrue(neuNorm.spokenText.contains("f x"))
        XCTAssertTrue(neuNorm.spokenText.contains("二倍x") || neuNorm.spokenText.contains("二倍 x"))
        XCTAssertTrue(neuNorm.spokenText.contains("三F") || neuNorm.spokenText.contains("三 F"))
        XCTAssertTrue(neuNorm.spokenText.contains("点F") || neuNorm.spokenText.contains("点 F"))
        XCTAssertTrue(neuNorm.spokenText.contains("线段A B") || neuNorm.spokenText.contains("线段 A B"))
        XCTAssertFalse(neuNorm.segments.isEmpty)

        // 验证每一段 UTF-16 坐标严格合法且单调不越界
        let rawUTF16Len = raw.utf16.count
        let spokenUTF16Len = neuNorm.spokenText.utf16.count
        var prevSpokenStart = 0
        for seg in neuNorm.segments {
            XCTAssertGreaterThanOrEqual(seg.rawRange.start, 0)
            XCTAssertLessThanOrEqual(seg.rawRange.end, rawUTF16Len)
            XCTAssertGreaterThanOrEqual(seg.spokenRange.start, prevSpokenStart)
            XCTAssertLessThanOrEqual(seg.spokenRange.end, spokenUTF16Len)
            prevSpokenStart = seg.spokenRange.start
        }

        // 验证反向映射："f x" 应精确映射回原文中的 "f(x)"
        let fxSpokenRange = (neuNorm.spokenText as NSString).range(of: "f x")
        XCTAssertNotEqual(fxSpokenRange.location, NSNotFound)
        let mappedRaw = neuNorm.mapSpokenRangeToRaw(
            LessonUTF16Range(start: fxSpokenRange.location, end: fxSpokenRange.location + fxSpokenRange.length)
        )
        let rawSubstring = (raw as NSString).substring(
            with: NSRange(location: mappedRaw.start, length: max(0, mappedRaw.end - mappedRaw.start))
        )
        XCTAssertEqual(rawSubstring, "f(x)", "spoken→raw 反向映射应精确落回原文 f(x)")

        // 验证默认 .systemCompatible 仍 100% 兼容既有讲题测试契约
        let legacy = LessonSpeechNormalizer.normalizeForSpeech("∠ABC 中 AB = 1/2，x^2 为 -2")
        XCTAssertTrue(legacy.spokenText.contains("角"))
        XCTAssertTrue(legacy.spokenText.contains("A B"))
        XCTAssertTrue(legacy.spokenText.contains("二分之一"))
        XCTAssertTrue(legacy.spokenText.contains("的平方"))
        XCTAssertTrue(legacy.spokenText.contains("负2"))
    }

    func testSpokenMathTextNormalizerFixesGeometricVerticesWithoutBreakingLegacyChord() {
        let geom = SpokenMathTextNormalizer.normalizeForSpeech("已知△ABC中线段ON垂直线段AD。")
        XCTAssertTrue(geom.contains("三角形 A B C"), "实际：\(geom)")
        XCTAssertTrue(geom.contains("线段 O N"), "实际：\(geom)")
        XCTAssertTrue(geom.contains("线段 A D"), "实际：\(geom)")

        let legacyChord = SpokenMathTextNormalizer.normalizeForSpeech("通径长 |AB| = 2b²/a，且 e = c/a >= 1。")
        XCTAssertTrue(legacyChord.contains("AB的长度等于a分之2b的平方"), "不得破坏既有 |AB| 契约：\(legacyChord)")
    }

    // MARK: 1.5 问题 2（字母+数字清晰气口与下标编号）与问题 3（多音字分层纠音）纯逻辑单测

    func testLetterDigitIdentifiersEmitSteadyDigitSegmentsAndClearPausesWithoutFalsePositives() {
        // 1) B2 / A1 / B₁ / x1 / P2：字母与紧随数字间必须挂 60ms 气口，并路由至 .chineseDigits 零延迟稳态库
        for sample in ["如图点B2", "连接A1", "看B₁", "设x1", "动点P2"] {
            let segs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(sample)
            let digitSegs: [(String, Int, Int)] = segs.compactMap { seg in
                if case let .chineseDigits(units, lead, trail) = seg {
                    return (String(units.map(\.digit)), lead, trail)
                }
                return nil
            }
            XCTAssertEqual(digitSegs.count, 1, "样本 '\(sample)' 应路由出 1 个 .chineseDigits 段：\(segs)")
            XCTAssertGreaterThanOrEqual(digitSegs[0].1, 55, "样本 '\(sample)' 字母→数字必须具备清晰气口：\(segs)")
        }

        // 2) 复合带编号几何点：A₁B₁ / B2C2 / BCC₁B₁ / CC₁=2 必须带点组边界停顿且不触发“一倍”系数误读
        let a1b1Segs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS("线段A₁B₁和B2C2")
        let a1b1DigitSegs: [(String, Int, Int)] = a1b1Segs.compactMap { seg in
            if case let .chineseDigits(units, lead, trail) = seg {
                return (String(units.map(\.digit)), lead, trail)
            }
            return nil
        }
        XCTAssertEqual(a1b1DigitSegs.map(\.0), ["1", "1", "2", "2"])
        XCTAssertGreaterThanOrEqual(a1b1DigitSegs[0].2, 70, "A₁ 后紧跟 B₁ 必须挂点组边界停顿")
        XCTAssertGreaterThanOrEqual(a1b1DigitSegs[2].2, 70, "B2 后紧跟 C2 必须挂点组边界停顿")

        let bccSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS("面BCC₁B₁中CC₁=2")
        let bccLetters: [String] = bccSegs.compactMap { seg in
            if case let .englishLetters(units, _) = seg {
                return String(units.map(\.uppercaseLetter))
            }
            return nil
        }
        XCTAssertEqual(bccLetters, ["BCC", "B", "CC"])

        // 3) 回归：x1y1 / a1b2 / B2m 不得误入 7c 系数/单位分支
        let x1y1 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("比较x1y1和a1b2的大小")
        XCTAssertFalse(x1y1.contains("倍"), "x1y1/a1b2 不得被误读成 '一倍 y'：\(x1y1)")
        XCTAssertTrue(x1y1.contains("x 一 y 一"), "实测：\(x1y1)")
        XCTAssertTrue(x1y1.contains("a 一 b 二"), "实测：\(x1y1)")

        let b2m = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("长方形顶点B2m")
        XCTAssertFalse(b2m.contains("米"), "B2m 中的 2m 不得误读成二米：\(b2m)")

        // 4) 系统语音 & LessonSpeechNormalizer(.systemCompatible) 均须拆开 B2 / x1 / P2 / A₁B₁ / BCC₁B₁
        let sysOut = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice("如图，点B2、线段A₁B₁、BCC₁B₁、x1、P2、∠ACB，中线长为5。")
        XCTAssertTrue(sysOut.contains("B 二"), "系统语音应拆开 B2：\(sysOut)")
        XCTAssertTrue(sysOut.contains("A 一 B 一"), "系统语音应拆开 A₁B₁：\(sysOut)")
        XCTAssertTrue(sysOut.contains("B C C 一 B 一"), "系统语音应拆开 BCC₁B₁：\(sysOut)")
        XCTAssertTrue(sysOut.contains("x 一"), "系统语音应拆开 x1：\(sysOut)")
        XCTAssertTrue(sysOut.contains("P 二"), "系统语音应拆开 P2：\(sysOut)")
        XCTAssertTrue(sysOut.contains("角A C B") || sysOut.contains("角 A C B"), "实测：\(sysOut)")
        XCTAssertTrue(sysOut.contains("中线长度"), "系统语音应对中线长做无错字语义展开：\(sysOut)")
        XCTAssertFalse(sysOut.contains("常"), "系统语音严禁泄露 NeuTTS 同音替身字：\(sysOut)")

        let compat = LessonSpeechNormalizer.normalizeForSpeech("如图，点B2与A₁B₁、BCC₁B₁、x1、P2，线长为5。", target: .systemCompatible)
        XCTAssertTrue(compat.spokenText.contains("B 二"), "systemCompatible 应拆开 B2：\(compat.spokenText)")
        XCTAssertTrue(compat.spokenText.contains("A 一 B 一"), "systemCompatible 应拆开 A₁B₁：\(compat.spokenText)")
        XCTAssertTrue(compat.spokenText.contains("B C C 一 B 一"), "systemCompatible 应拆开 BCC₁B₁：\(compat.spokenText)")
        XCTAssertTrue(compat.spokenText.contains("x 一"), "systemCompatible 应拆开 x1：\(compat.spokenText)")
        XCTAssertTrue(compat.spokenText.contains("线的长度"), "systemCompatible 应对线长做自然展开：\(compat.spokenText)")
        XCTAssertFalse(compat.spokenText.contains("常"), "systemCompatible 严禁泄露替身字：\(compat.spokenText)")

        // 5) 防误伤保护：英文专词带数字、URL、版本号、十六进制色值、A4纸、已有逗号停顿不叠加
        let safeInput = "在 iPhone15 和 iPad2 上播放 MP3，访问 https://example.com/v2/api 版本 v2.1.0 颜色 #FAF6E9 用 A4纸 打印，点 B，2 厘米。"
        let safeSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(safeInput)
        let safePhrases: [String] = safeSegs.compactMap { seg in
            if case let .englishPhrase(w, _, _) = seg { return w }
            return nil
        }
        XCTAssertTrue(safePhrases.contains("iPhone15"), "iPhone15 不应被拆成单字母+下标：\(safeSegs)")
        XCTAssertTrue(safePhrases.contains("iPad2"), "iPad2 不应被拆成单字母+下标：\(safeSegs)")
        XCTAssertTrue(safePhrases.contains("MP3"), "MP3 不应被拆成单字母+下标：\(safeSegs)")
        XCTAssertTrue(safePhrases.contains("https://example.com/v2/api"), "URL 不应被拆分：\(safeSegs)")
        XCTAssertTrue(safePhrases.contains("v2.1.0"), "版本号不应被拆成下标：\(safeSegs)")
        XCTAssertTrue(safePhrases.contains("A4"), "A4纸 不应被拆成几何点：\(safeSegs)")
        let hasSpuriousDigitSeg = safeSegs.contains { if case .chineseDigits = $0 { return true }; return false }
        XCTAssertFalse(hasSpuriousDigitSeg, "逗号分隔的 '点 B，2 厘米' 与保护词不应触发 .chineseDigits：\(safeSegs)")

        // .systemCompatible 同样必须完整保护十六进制色值（不拆成 #F A F 六 E 九）
        let hexCompat = LessonSpeechNormalizer.normalizeForSpeech("背景颜色 #FAF6E9 与 #121619", target: .systemCompatible)
        XCTAssertTrue(hexCompat.spokenText.contains("#FAF6E9"), "systemCompatible 应保护 #FAF6E9：\(hexCompat.spokenText)")
        XCTAssertTrue(hexCompat.spokenText.contains("#121619"), "systemCompatible 应保护 #121619：\(hexCompat.spokenText)")

        // 6) 回归：数学函数词紧跟数字不得被英文专词分支劫持（sin2x/cos2x/sin30°/cos60°/tan45°/ln2/lg10/log2(8)）
        let trigRaw = "计算 sin2x + cos2x，以及 sin30°、cos60°、tan45°、ln2、lg10、log2(8)。"
        let trigSpoken = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(trigRaw)
        XCTAssertTrue(trigSpoken.contains("正弦二倍x") || trigSpoken.contains("正弦二倍 x"), "sin2x 应读正弦二倍x：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("余弦二倍x") || trigSpoken.contains("余弦二倍 x"), "cos2x 应读余弦二倍x：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("正弦30度"), "sin30° 应读正弦30度：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("余弦60度"), "cos60° 应读余弦60度：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("正切45度"), "tan45° 应读正切45度：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("自然对数2"), "ln2 应读自然对数2：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("常用对数10"), "lg10 应读常用对数10：\(trigSpoken)")
        XCTAssertTrue(trigSpoken.contains("以二为底8的对数"), "log2(8) 应读以二为底8的对数：\(trigSpoken)")
        let trigSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(trigRaw)
        let trigPhrases: [String] = trigSegs.compactMap { seg in
            if case let .englishPhrase(w, _, _) = seg { return w }
            return nil
        }
        XCTAssertTrue(trigPhrases.isEmpty, "数学函数词+数字绝不得被路由为 .englishPhrase：\(trigPhrases)")

        // 7) 回归：.systemVoice 自然展开不得塌缩 rawUTF16Range，且必须护栏拦截“双曲线长轴/虚线长方形/直线长短/在线长按/斜边长于/线段长一点”
        let sysRaw = "我们先看这段中线长为5，然后继续推导结论。"
        let sysNorm = NeuTTSMathSpeechNormalizer.normalizeForLesson(sysRaw, target: .systemVoice)
        XCTAssertTrue(sysNorm.spokenText.contains("中线长度为5"), "实测：\(sysNorm.spokenText)")
        XCTAssertGreaterThan(sysNorm.segments.count, 10, ".systemVoice 必须保留逐字精细 rawUTF16Range 映射，不得整句塌缩：\(sysNorm.segments)")
        let tailRange = (sysNorm.spokenText as NSString).range(of: "结论")
        XCTAssertNotEqual(tailRange.location, NSNotFound)
        let mappedTail = sysNorm.mapSpokenRangeToRaw(LessonUTF16Range(start: tailRange.location, end: tailRange.location + tailRange.length))
        let rawTail = (sysRaw as NSString).substring(with: NSRange(location: mappedTail.start, length: max(0, mappedTail.end - mappedTail.start)))
        XCTAssertEqual(rawTail, "结论", ".systemVoice 展开后尾字映射必须精准回映 '结论' 而非整句")

        let noExpandSamples = [
            "双曲线长轴很关键", "画一个虚线长方形", "比较直线长短",
            "在屏幕上在线长按即可", "斜边长于直角边", "把这条线段长一点画出来"
        ]
        for sample in noExpandSamples {
            let sysVoiceOut = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(sample)
            let compatOut = LessonSpeechNormalizer.normalizeForSpeech(sample, target: .systemCompatible).spokenText
            XCTAssertFalse(sysVoiceOut.contains("长度"), "不应在 '\(sample)' 中误展开长度：\(sysVoiceOut)")
            XCTAssertFalse(compatOut.contains("长度"), "systemCompatible 不应在 '\(sample)' 中误展开长度：\(compatOut)")
        }

        // 化学式 H2O / CO2：清晰可读且不出现“二倍”
        let chem = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("水是H2O，二氧化碳是CO2。")
        XCTAssertFalse(chem.contains("倍"), "化学式不得出现'倍'：\(chem)")
        XCTAssertTrue(chem.contains("H 二 O"), "H2O 应清晰读作 H 二 O：\(chem)")
        XCTAssertTrue(chem.contains("C O 二"), "CO2 应清晰读作 C O 二：\(chem)")
    }

    func testNeuTTSPolyphoneLexiconByteLengthInvariantPositiveAndNegativeProtection() {
        // 1) 正例：P0 + P1 确证误读词全部精准替换且 100% 保持 UTF-8 字节长与 UTF-16 码元长严格不变
        let positiveCases: [(input: String, expected: String, precededByMath: Bool)] = [
            ("如图中线长为5", "如图中线常维5", false),
            ("线段长为6", "线段常维6", false),
            ("底面边长为2，侧棱长为4", "底面边长维2，测棱常维4", false),
            ("椭圆长轴长为10，长半轴为5", "椭圆常轴常维10，常半轴维5", false),
            ("总长度是20，底边长等于4，斜边长等于5", "总常度是20，底边常等于4，斜边常等于5", false),
            ("求弦长、模长和对角线长", "求弦常、模常和对角线常", false),
            ("这条边最长，有多长，长宽高分别是3、4、5", "这条边最常，有多常，常宽高分别是3、4、5", false),
            ("长为5", "常维5", true),
            ("长5厘米", "常5厘米", true),
            ("的长为5", "的常维5", true),
            ("为5", "维5", true),
            ("公差为2，方差为4，用平方差公式", "公插维2，方插维4，用平方插公式", false),
            ("两数之差与电势差、温差、残差", "两数之插与电势插、温插、残插", false),
            ("两数的差为3，等差中项和作差法", "两数的插维3，等插中项和作插法", false),
            ("互为倒数，求它的倒数", "互为倒树，求它的倒树", false),
            ("分数的分子与分母，水分子热运动", "分数的芬紫与分母，水芬紫热运动", false),
            ("曲率半径和曲面", "区率半径和区面", false),
            ("奇次幂、奇次项与奇数次", "基次幂、基次项与基数次", false),
            ("累加法与累乘法", "磊加法与磊乘法", false),
            ("方程有重解，计算重积分", "方程有崇解，计算崇积分", false),
            ("第一行、行向量和初等行变换", "第一航、航向量和初等航变换", false),
            ("每行的和与两行元素", "每航的和与两航元素", false),
            ("行", "航", true),
            ("两圆相切，函数处处连续", "两圆相苆，函数触处连续", false),
            ("荷质比、初相、倒序相加、数一数、量一下、算得结果", "贺质比、初向、道序相加、暑一暑、良一下、算德结果", false)
        ]

        for item in positiveCases {
            let out = NeuTTSPolyphoneLexicon.applyForNeuTTS(item.input, precededByMathSymbol: item.precededByMath)
            XCTAssertEqual(out, item.expected, "多音字纠音不符合预期，输入：\(item.input)")
            XCTAssertEqual(out.utf8.count, item.input.utf8.count, "必须严格保持 UTF-8 字节等长：\(item.input) -> \(out)")
            XCTAssertEqual(out.utf16.count, item.input.utf16.count, "必须严格保持 UTF-16 码元等长：\(item.input) -> \(out)")
        }

        // 2) 负例保护：原本正确词、日常高频词与跨词边界绝不得被误改
        let protectedCases: [String] = [
            "植物生长、经济增长、孩子成长和长高了",
            "班长、校长、家长、队长、列车长和年长的长辈",
            "班长为同学讲解，家长为孩子辅导，校长为学生讲话",
            "他的长相、植物的长势、你的长兄",
            "他擅长数学，这是他的专长和特长，长期坚持",
            "边长、弧长、周长、全长、延长线、伸长、长方形和长方体",
            "重合、重叠、重复、重根、二重根、二重积分、重心和重力",
            "奇数、奇函数、奇偶性、系数、坐标系、调和、单调递增、曲线",
            "等差数列、标准差、误差、偏差、相差、差不多、很差、出差",
            "班里的差生与他的差事",
            "倒数第一、倒数第二、倒数计时、倒数三秒、倒数几个、倒数前两名",
            "因为、为什么、为了、为何、作为、成为、称为、视为、分为、记为、互为",
            "为方便计算，为证明平行，为学生讲解",
            "积极分子、知识分子、不法分子、分子式、分子量、高分子",
            "平行、并行、运行、进行、可行域、行列式",
            "汽车每行驶100千米，每行走一步，太阳系各行星与两行星引力，第一行程和第三行星",
            "符号相同相加，相同相乘，不同相交，相反相加，相反相成，正反相比，反倒相等",
            "算得上、算得准、算得快、算得出来、算得了"
        ]

        for sample in protectedCases {
            let out = NeuTTSPolyphoneLexicon.applyForNeuTTS(sample, precededByMathSymbol: false)
            XCTAssertEqual(out, sample, "保护词/原本正确词被误改：\(sample) -> \(out)")
        }

        // 跨标点/跨英文专词不泄漏 precededByMathSymbol 验证（逗号/句号后的“为方便/为证明/行”不得误改）
        let punctSegs = NeuTTSMathSpeechNormalizer.segmentForNeuTTS("已知点 A，为方便计算。线段 AB。为证明平行。看点 A。行，我们继续。用 iPad，为学生讲解。")
        for seg in punctSegs {
            if case let .englishLetters(_, pause) = seg {
                XCTAssertGreaterThan(pause, 0, "标点后的字母段必须带有标点停顿，防止向下一中文段泄漏 precededByMathSymbol")
            }
        }
        XCTAssertEqual(NeuTTSPolyphoneLexicon.applyForNeuTTS("为方便计算", precededByMathSymbol: false), "为方便计算")
        XCTAssertEqual(NeuTTSPolyphoneLexicon.applyForNeuTTS("为证明平行", precededByMathSymbol: false), "为证明平行")
        XCTAssertEqual(NeuTTSPolyphoneLexicon.applyForNeuTTS("行，我们继续", precededByMathSymbol: false), "行，我们继续")

        // 3) 零污染守卫：normalizeForNeuTTS 对外 spokenText 绝不出现任何同音替身字
        let spoken = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("如图，中线长为5，公差为2，两圆相切，分子分母互为倒数。")
        XCTAssertTrue(spoken.contains("中线长为5"), "对外 spokenText 必须保持原汉字：\(spoken)")
        XCTAssertTrue(spoken.contains("公差为2"), "对外 spokenText 必须保持原汉字：\(spoken)")
        XCTAssertTrue(spoken.contains("相切"), "对外 spokenText 必须保持原汉字：\(spoken)")
        for leaked in ["常", "插", "倒树", "芬紫", "苆", "维"] {
            XCTAssertFalse(spoken.contains(leaked), "对外 spokenText 严禁泄露替身字 '\(leaked)'：\(spoken)")
        }
    }

    // MARK: 2. StreamingSpeechChunker ASCII / 数学表达式保护

    func testStreamingSpeechChunkerNeverSplitsMathExpressionsOrASCIIWords() {
        let samples: [(input: String, protectedTokens: [String])] = [
            ("我们现在先观察前面这个非常规的三角形ABC以及它的中位线", ["ABC"]),
            ("请帮我把屏幕上这个函数表达式f(x)画在右侧空白处", ["f(x)"]),
            ("首先我们计算三角函数表达式sin(x)在原点处的切线斜率", ["sin(x)"]),
            ("接下来把一次代数多项式2x+3代入原方程消去未知数", ["2x+3"]),
            ("我们在坐标系中找到目标动点P(x, y)并且标注它的垂足", ["P(x, y)"])
        ]

        for sample in samples {
            // 测试整段喂入 + 逐字流式喂入两种场景，均绝不允许从 protectedTokens 中间切断
            for charByChar in [false, true] {
                var chunker = StreamingSpeechChunker(firstMinChars: 8, firstMaxChars: 16, nextMinChars: 10, nextMaxChars: 20)
                var chunks: [String] = []
                if charByChar {
                    for ch in sample.input {
                        chunks.append(contentsOf: chunker.feed(String(ch)))
                    }
                } else {
                    chunks.append(contentsOf: chunker.feed(sample.input))
                }
                if let tail = chunker.flush() {
                    chunks.append(tail)
                }

                XCTAssertFalse(chunks.isEmpty)
                for token in sample.protectedTokens {
                    let intact = chunks.contains { $0.contains(token) }
                    XCTAssertTrue(
                        intact,
                        "切分模式(\(charByChar ? "逐字" : "整段"))绝不能把 '\(token)' 截断！实际分片：\(chunks)"
                    )
                }
            }
        }
    }

    // MARK: 3. NeuralTTSClient 路由优先级与免费预设

    func testNeuralTTSRoutePriorityWithLocalNeuTTSAndCloudCredentials() {
        XCTAssertFalse(NeuralTTSProviderKind.neuTTSLocal.isPaidCloudAPI)
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:lin"))
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:jun"))
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:wei"))
        XCTAssertEqual(NeuralTTSVoiceSelection.parse("neutts:jun"), .neuTTS(voiceID: "jun"))
        XCTAssertTrue(NeuralTTSVoiceSelection.parse("neutts:lin").isExplicitlyLocalNeuTTS)

        let cloudCreds = [
            NeuralTTSCredential(
                profileName: "Gemini",
                provider: .gemini,
                baseURL: AIProtocolKind.google.defaultBaseURL,
                apiKey: "AIza-test"
            )
        ]

        // 1) 本地模型已就绪 + 未开付费云端：NeuTTS 首位 + systemLocal 兜底，零云端
        let localFree = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:lin"
        )
        XCTAssertEqual(localFree.map(\.provider), [.neuTTSLocal, .systemLocal])
        XCTAssertEqual(localFree.first?.voiceID, "neutts:lin")

        // 2) 本地模型已就绪 + 已开付费云端 + auto：默认优先免费离线 NeuTTS，再云端，最后系统兜底
        let autoWithCloud = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:jun"
        )
        XCTAssertEqual(autoWithCloud.map(\.provider), [.neuTTSLocal, .gemini, .systemLocal])
        XCTAssertEqual(autoWithCloud.first?.voiceID, "neutts:jun")

        // 3) 本地模型未就绪 + 已开付费云端：走云端 + 系统兜底
        let cloudWhenMissing = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false
        )
        XCTAssertEqual(cloudWhenMissing.map(\.provider), [.gemini, .systemLocal])

        // 4) 用户显式选 neutts:wei（本地就绪）→ 使用 neutts:wei
        let explicitNeuTTS = NeuralTTSClient.planRoute(
            rawVoiceName: "neutts:wei",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true
        )
        XCTAssertEqual(explicitNeuTTS.map(\.provider), [.neuTTSLocal, .systemLocal])
        XCTAssertEqual(explicitNeuTTS.first?.voiceID, "neutts:wei")

        // 5) 用户显式选 system:female → 强制系统语音
        let explicitSystem = NeuralTTSClient.planRoute(
            rawVoiceName: "system:female",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true
        )
        XCTAssertEqual(explicitSystem.map(\.provider), [.systemLocal])

        // 6) 本地未装 + 启用优先 NeuTTS + 不允许回退系统 + 未开付费 → 空路由（严格离线不静默降级）
        let noFallback = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertTrue(noFallback.isEmpty)

        // 7) 用户显式关闭 preferLocalNeuTTS，即使关闭缺失回退仍应保留 systemLocal，不得误静音
        let disabledLocalPrefer = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: false,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertEqual(disabledLocalPrefer.map(\.provider), [.systemLocal])

        // 8) 用户显式选 system:female，即使关闭缺失回退仍必须直走 systemLocal
        let explicitSystemStrict = NeuralTTSClient.planRoute(
            rawVoiceName: "system:female",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertEqual(explicitSystemStrict.map(\.provider), [.systemLocal])
    }

    // MARK: 4. StreamingVoiceFallbackTransport 优先走本地 NeuTTS 吐 24kHz PCM 与打断取消

    func testStreamingVoiceFallbackTransportUsesLocalNeuTTSEngineWithZeroNetwork() async throws {
        let host = "mock-local-tts-test-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"三角形ABC已经画好了\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let mockEngine = MockLocalNeuTTSEngine(available: true)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:lin"
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: mockEngine
        )
        try await transport.connect()

        let collector = Task<[RealtimeEvent], Never> {
            var collected: [RealtimeEvent] = []
            for await event in transport.events {
                collected.append(event)
                if case .audioOutputPCM = event {
                    break
                }
            }
            return collected
        }

        await transport.sendTextUtterance("画一个三角形")
        let events = await collector.value
        await transport.disconnect()

        let pcmEvents = events.compactMap { ev -> (Data, Int)? in
            if case .audioOutputPCM(let data, let rate) = ev { return (data, rate) }
            return nil
        }
        XCTAssertFalse(pcmEvents.isEmpty, "本地 NeuTTS 就绪时应直接流式产出 24kHz PCM")
        XCTAssertEqual(pcmEvents.first?.1, 24_000)
        XCTAssertFalse(events.contains { if case .speakFallbackText = $0 { return true }; return false })
        XCTAssertEqual(mockEngine.synthesizedVoiceIDs.first, "neutts:lin")
    }

    func testStreamingVoiceFallbackTransportFallsBackToSystemWhenLocalNeuTTSUnavailableOrFails() async throws {
        let host = "mock-local-tts-fb-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"现在为您回退系统人声\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let failingEngine = MockLocalNeuTTSEngine(available: true, shouldFail: true)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenLocalTTSMissing: true
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: failingEngine
        )
        try await transport.connect()

        let collector = Task<[RealtimeEvent], Never> {
            var collected: [RealtimeEvent] = []
            for await event in transport.events {
                collected.append(event)
                if case .speakFallbackText = event { break }
            }
            return collected
        }

        await transport.sendTextUtterance("测试回退")
        let events = await collector.value
        await transport.disconnect()

        XCTAssertTrue(events.contains { if case .speakFallbackText = $0 { return true }; return false })
    }

    func testStreamingVoiceFallbackTransportSpeaksSystemVoiceWhenExplicitSystemOrPreferLocalDisabledEvenWithStrictFallbackOff() async throws {
        // 覆盖 #38 审计缺陷：当 fallbackToSystemVoiceWhenLocalTTSMissing == false 时，
        // 显式选择 system:* 音色或显式关闭 preferLocalNeuTTS 不得被误静音，必须照常产出 .speakFallbackText。
        let cases: [(voiceName: String, preferLocal: Bool)] = [
            ("system:female", true),
            ("auto", false)
        ]

        for item in cases {
            let host = "mock-local-tts-sys-\(UUID().uuidString.lowercased()).example"
            MockLocalTTSHTTPProtocol.registerSSE(
                host: host,
                body: """
                data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"已使用系统人声继续讲解\\"}\\n"}}]}

                data: [DONE]

                """
            )
            defer { MockLocalTTSHTTPProtocol.clear(host: host) }

            let unavailableEngine = MockLocalNeuTTSEngine(available: false)
            let config = RealtimeSessionConfig(
                transportKind: .streamingFallback,
                protocolKind: .openai,
                baseURL: "https://\(host)/v1",
                model: "test-model",
                apiKey: "sk-test",
                voiceName: item.voiceName,
                enableVoicePlayback: true,
                allowPaidCloudTTS: false,
                preferLocalNeuTTS: item.preferLocal,
                fallbackToSystemVoiceWhenLocalTTSMissing: false
            )
            let transport = StreamingVoiceFallbackTransport(
                config: config,
                session: MockLocalTTSHTTPProtocol.makeSession(),
                localTTSEngine: unavailableEngine
            )
            try await transport.connect()

            let collector = Task<[RealtimeEvent], Never> {
                var collected: [RealtimeEvent] = []
                for await event in transport.events {
                    collected.append(event)
                    if case .speakFallbackText = event { break }
                }
                return collected
            }

            await transport.sendTextUtterance("测试显式系统音色")
            let events = await collector.value
            await transport.disconnect()

            XCTAssertTrue(
                events.contains { if case .speakFallbackText = $0 { return true }; return false },
                "voiceName=\(item.voiceName), preferLocal=\(item.preferLocal) 不应被 allowSystemFallback 误静音"
            )
        }
    }

    func testStreamingVoiceFallbackTransportInterruptCancelsActiveLocalSynthesis() async throws {
        let host = "mock-local-tts-int-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"这是一段较长的讲解音频，用于测试用户插话瞬间打断效果。\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let slowEngine = MockLocalNeuTTSEngine(available: true, chunkDelayNanoseconds: 120_000_000, chunkCount: 8)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: slowEngine
        )
        try await transport.connect()

        let firstChunkSeen = XCTestExpectation(description: "收到首块本地 PCM 后立刻插话")
        let collector = Task<Void, Never> {
            for await event in transport.events {
                if case .audioOutputPCM = event {
                    firstChunkSeen.fulfill()
                    break
                }
            }
        }

        await transport.sendTextUtterance("开始长讲解")
        await fulfillment(of: [firstChunkSeen], timeout: 3.0)
        await transport.interrupt()
        collector.cancel()
        await transport.disconnect()

        XCTAssertGreaterThan(slowEngine.cancelCount, 0, "interrupt() 必须立即调用本地引擎 cancelCurrentSynthesis()")
    }

    // MARK: 5. NeuTTSLocalEngine 长文本切批、缺权重报错与内存卸载状态机

    func testLongTextBatchSplittingPreservesUTF16OffsetsAndMathTokens() {
        let unit = "在三角形ABC中，已知f(x) = 2x + 3A，求点P到线段AB的距离。"
        let longText = Array(repeating: unit, count: 18).joined()
        XCTAssertGreaterThan(longText.count, 500)

        let batches = NeuTTSLocalEngine.splitIntoSafeBatches(rawText: longText, maxChars: 180)
        XCTAssertGreaterThanOrEqual(batches.count, 3)

        var reconstructed = ""
        var expectedUTF16 = 0
        for batch in batches {
            XCTAssertLessThanOrEqual(batch.rawSlice.count, 180)
            XCTAssertEqual(batch.rawUTF16Offset, expectedUTF16)
            reconstructed.append(batch.rawSlice)
            expectedUTF16 += batch.rawSlice.utf16.count
        }
        XCTAssertEqual(reconstructed, longText)
    }

    func testNeuTTSLocalEngineMissingModelAndLifecycleSafety() async {
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("neutts-empty-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let engine = NeuTTSLocalEngine(modelDirectoryURL: emptyDir)
        let available = await engine.isAvailable
        XCTAssertFalse(available)

        do {
            try await engine.prepare()
            XCTFail("空目录 prepare() 必须抛出 modelNotInstalled")
        } catch let error as LocalVoiceError {
            XCTAssertEqual(error, .modelNotInstalled(.neuTTSMiniCore))
        } catch {
            XCTFail("非预期错误类型：\(error)")
        }

        // 无模型状态下调用取消、内存警告与卸载不得崩溃
        engine.cancelCurrentSynthesis()
        engine.handleMemoryWarning()
        await engine.unload()
        XCTAssertNil(engine.normaliseForDiagnostics("三角形ABC"))
    }

    // MARK: 6. 真实 78.5MB NeuTTS Mini 1 权重端到端合成、S1/S2 导出与 SenseVoice 闭环验收

    func testRealNeuTTSMini1EndToEndSynthesisAndPinyinVerification() async throws {
        guard LocalVoiceRuntimeSupport.isNeuTTSAvailable else {
            throw XCTSkip("当前平台不支持原生 NeuTTS 运行时")
        }
        let envDir = ProcessInfo.processInfo.environment["NEUTTS_TEST_MODEL_DIR"]
        let candidateDir = URL(fileURLWithPath: envDir ?? "/tmp/neutts-test-models", isDirectory: true)
        let backbone = candidateDir.appendingPathComponent("neutts-backbone-q8_0.gguf").path
        let decoder = candidateDir.appendingPathComponent("neutts-decoder-q8_0.gguf").path
        guard FileManager.default.fileExists(atPath: backbone),
              FileManager.default.fileExists(atPath: decoder) else {
            throw XCTSkip("未发现真实 NeuTTS 测试权重（/tmp/neutts-test-models），CI 环境自动跳过")
        }

        let engine = NeuTTSLocalEngine(
            modelDirectoryURL: candidateDir,
            enableANEAccelerationOverride: false,
            enableMathNormalizationOverride: true,
            defaultVoiceIDOverride: "neutts:lin"
        )
        let isReady = await engine.isAvailable
        XCTAssertTrue(isReady, "存在真实 GGUF 权重时引擎应报告 isAvailable == true")

        try await engine.prepare()

        let sentence1 = "在三角形 ABC 中，已知 f(x) 等于 2x 加 3F，求点 F 到线段 AB 的距离。"
        let sentence2 = "请分别看点 F、点 H、点 L、点 M、点 R、点 S、点 X、点 Z 的位置。"

        let normalized1 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(sentence1)
        assertNoChineseLetterPhonetics(normalized1)
        let enNormProbe = try XCTUnwrap(engine.normaliseForDiagnostics("Start, A, B, C, F, H, L, M, R, S, X, Z, end.", language: "en"))
        XCTAssertTrue(enNormProbe.contains("F,"))

        final class LiveCollector: @unchecked Sendable {
            private let lock = NSLock()
            var pcmData = Data()
            var chunkCount = 0
            var wordMarks: [LocalTTSWordMark] = []
            var sampleRate = 24_000

            func addChunk(_ chunk: LocalTTSAudioChunk) {
                lock.lock()
                pcmData.append(chunk.pcm16Data)
                chunkCount += 1
                sampleRate = chunk.sampleRate
                lock.unlock()
            }

            func addMark(_ mark: LocalTTSWordMark) {
                lock.lock()
                wordMarks.append(mark)
                lock.unlock()
            }

            func snapshot() -> (Data, Int, [LocalTTSWordMark], Int) {
                lock.lock()
                defer { lock.unlock() }
                return (pcmData, chunkCount, wordMarks, sampleRate)
            }
        }

        // 1) 真实流式合成 S1 并写出 /tmp/neutts-final-verify-s1.wav（同步写出 /tmp/neutts-verify-sample.wav）
        let s1Collector = LiveCollector()
        let startWall1 = Date()
        try await engine.synthesizeStream(
            text: sentence1,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0,
            onWordMark: { mark in s1Collector.addMark(mark) },
            onPCM24kChunk: { chunk in s1Collector.addChunk(chunk) }
        )
        let wall1 = Date().timeIntervalSince(startWall1)
        let (pcm1, chunks1, marks1, rate1) = s1Collector.snapshot()

        XCTAssertEqual(rate1, 24_000)
        XCTAssertGreaterThan(chunks1, 0)
        XCTAssertEqual(pcm1.count % 2, 0)

        let totalSamples1 = pcm1.count / MemoryLayout<Int16>.size
        let dur1 = Double(totalSamples1) / Double(rate1)
        XCTAssertGreaterThan(dur1, 2.0, "S1 合成有效时长应大于 2 秒，实际 \(dur1)s")

        var maxAbs: Int32 = 0
        var sumSq: Double = 0
        pcm1.withUnsafeBytes { rawBuf in
            let samples = rawBuf.bindMemory(to: Int16.self)
            for s in samples {
                let v = Int32(Int16(littleEndian: s))
                let a = abs(v)
                if a > maxAbs { maxAbs = a }
                let f = Double(v) / 32768.0
                sumSq += f * f
            }
        }
        let peakAmplitude = Double(maxAbs) / 32768.0
        let rms = sqrt(sumSq / Double(max(1, totalSamples1)))
        XCTAssertGreaterThan(peakAmplitude, 0.05, "合成音频不得接近静音，peak=\(peakAmplitude)")
        XCTAssertLessThanOrEqual(peakAmplitude, 1.0)
        XCTAssertGreaterThan(rms, 0.01, "合成音频 RMS 应处于正常语音能量区间，rms=\(rms)")

        // 验证词级时间戳严格递增且精准覆盖中文与英文字母 UTF-16 坐标
        XCTAssertGreaterThan(marks1.count, 10, "S1 应产出覆盖中文字与英文字母的词标，实际 \(marks1.count)")
        let rawUTF16Len1 = sentence1.utf16.count
        var lastStart = -0.001
        for mark in marks1 {
            XCTAssertGreaterThanOrEqual(mark.startSeconds, lastStart - 0.0001)
            XCTAssertLessThanOrEqual(mark.utf16End, rawUTF16Len1)
            lastStart = mark.startSeconds
        }
        let s1NS = sentence1 as NSString
        let rangeOfFirstF = s1NS.range(of: "3F")
        XCTAssertTrue(
            marks1.contains { $0.utf16Location == rangeOfFirstF.location + 1 && $0.utf16Length == 1 },
            "词标必须精准回映 3F 中字母 F 的原文 UTF-16 坐标"
        )

        let wav1 = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: pcm1, sampleRate: rate1, channels: 1)
        let s1URL = URL(fileURLWithPath: "/tmp/neutts-final-verify-s1.wav")
        let legacyVerifyURL = URL(fileURLWithPath: "/tmp/neutts-verify-sample.wav")
        try wav1.write(to: s1URL, options: .atomic)
        try wav1.write(to: legacyVerifyURL, options: .atomic)
        XCTAssertGreaterThan(wav1.count, 48_044)

        print(String(
            format: "[NeuTTS-Verify-S1] sampleRate=%dHz duration=%.2fs wall=%.2fs rtf=%.2f chunks=%d peak=%.3f rms=%.3f wordMarks=%d wavBytes=%d",
            rate1, dur1, wall1, wall1 / max(0.01, dur1), chunks1, peakAmplitude, rms, marks1.count, wav1.count
        ))

        // 2) 真实合成 S2（8 个高频易割裂字母 F/H/L/M/R/S/X/Z）并写出 /tmp/neutts-final-verify-s2.wav
        let startWall2 = Date()
        let (pcm2, marks2, rate2) = try await engine.synthesizeCompletePCM24k(
            text: sentence2,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0
        )
        let wall2 = Date().timeIntervalSince(startWall2)
        let dur2 = Double(pcm2.count / MemoryLayout<Int16>.size) / Double(rate2)
        XCTAssertEqual(rate2, 24_000)
        XCTAssertGreaterThan(dur2, 2.0)
        XCTAssertGreaterThan(marks2.count, 10)
        var prevS2 = -0.001
        for m in marks2 {
            XCTAssertGreaterThanOrEqual(m.startSeconds, prevS2 - 0.0001)
            XCTAssertLessThanOrEqual(m.utf16End, sentence2.utf16.count)
            prevS2 = m.startSeconds
        }
        let wav2 = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: pcm2, sampleRate: rate2, channels: 1)
        let s2URL = URL(fileURLWithPath: "/tmp/neutts-final-verify-s2.wav")
        try wav2.write(to: s2URL, options: .atomic)
        print(String(
            format: "[NeuTTS-Verify-S2] duration=%.2fs wall=%.2fs rtf=%.2f wordMarks=%d wavBytes=%d",
            dur2, wall2, wall2 / max(0.01, dur2), marks2.count, wav2.count
        ))

        // 3) SenseVoice 真实闭环验证：断言 S1 与 S2 中 A/B/C/F/H/L/M/R/S/X/Z 全部准确识别、零中文拟音
        if LocalVoiceRuntimeSupport.isSherpaOnnxAvailable {
            let svDirCandidates: [URL] = [
                ProcessInfo.processInfo.environment["SENSEVOICE_TEST_MODEL_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) },
                URL(fileURLWithPath: "/tmp/sensevoice-test-models", isDirectory: true)
            ].compactMap { $0 }
            if let svDir = svDirCandidates.first(where: {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("model.int8.onnx").path)
                    && FileManager.default.fileExists(atPath: $0.appendingPathComponent("tokens.txt").path)
            }) {
                let asr = SherpaSenseVoiceEngine(
                    overrideModelDirectory: svDir,
                    overrideVADModelURL: LocalVoiceBundledResources.sileroVADModelURL()
                )
                defer { Task { await asr.unload() } }

                let r1 = try await asr.transcribeAudioFile(at: s1URL, language: .auto, contextHints: [])
                let r2 = try await asr.transcribeAudioFile(at: s2URL, language: .auto, contextHints: [])
                print("[NeuTTS->SenseVoice S1] \(r1.text)")
                print("[NeuTTS->SenseVoice S2] \(r2.text)")

                let u1 = r1.text.uppercased()
                let u2 = r2.text.uppercased()
                for letter in ["A", "B", "C", "F", "X"] {
                    XCTAssertTrue(u1.contains(letter), "S1 闭环 ASR 必须识别出标准字母 \(letter)，实际：\(r1.text)")
                }
                for letter in ["F", "H", "L", "M", "R", "S", "X", "Z"] {
                    XCTAssertTrue(u2.contains(letter), "S2 闭环 ASR 必须识别出标准字母 \(letter)，实际：\(r2.text)")
                }
                assertNoChineseLetterPhonetics(r1.text)
                assertNoChineseLetterPhonetics(r2.text)
            }
        }

        // 4) 校验多句流式的词标单调递增与跨句 UTF-16 覆盖
        let multiSentence = "第一句看三角形ABC。第二句求点P到线段AB的距离。"
        let (_, multiMarks, multiRate) = try await engine.synthesizeCompletePCM24k(
            text: multiSentence,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0
        )
        XCTAssertEqual(multiRate, 24_000)
        XCTAssertGreaterThan(multiMarks.count, 8)
        let secondSentenceUTF16Start = (multiSentence as NSString).range(of: "第二句").location
        XCTAssertNotEqual(secondSentenceUTF16Start, NSNotFound)
        var prevMultiStart = -0.001
        for m in multiMarks {
            XCTAssertGreaterThanOrEqual(m.startSeconds, prevMultiStart - 0.0001, "多句流式词标必须严格单调递增：\(multiMarks)")
            XCTAssertLessThanOrEqual(m.utf16End, multiSentence.utf16.count)
            prevMultiStart = m.startSeconds
        }
        let maxMappedLocation = multiMarks.map(\.utf16Location).max() ?? 0
        XCTAssertGreaterThanOrEqual(
            maxMappedLocation,
            secondSentenceUTF16Start,
            "多句流式词标 UTF-16 坐标必须覆盖到第二句（maxLoc=\(maxMappedLocation), secondStart=\(secondSentenceUTF16Start)）"
        )

        // 5) 验证流式合成中途毫秒级取消（cancelCurrentSynthesis() 令 C 回调返回 0 并终止剩余分段）
        final class CancelProbe: @unchecked Sendable {
            private let lock = NSLock()
            var chunksBeforeCancel = 0
            func bump() -> Int { lock.lock(); defer { lock.unlock() }; chunksBeforeCancel += 1; return chunksBeforeCancel }
        }
        let cancelProbe = CancelProbe()
        do {
            try await engine.synthesizeStream(
                text: "这是一段用来验证实时打断机制的长数学讲解句子，在三角形ABC中我们依次连接中点D和E并证明中位线平行底边。",
                voiceID: "neutts:jun",
                language: "zh",
                speechRate: 1.0,
                onWordMark: nil
            ) { _ in
                if cancelProbe.bump() == 1 {
                    engine.cancelCurrentSynthesis()
                }
            }
            XCTFail("触发 cancelCurrentSynthesis() 后应以 LocalVoiceError.cancelled 中断")
        } catch let err as LocalVoiceError {
            XCTAssertEqual(err, .cancelled)
        }

        // 6) 真实权重验收问题 2（B2/A₁B₁/BCC₁B₁/CC₁=2 清晰气口 + 0~9 稳态数字库）与问题 3（全词表真实拼音断言 + 音频闭环）
        let polyphonePinyinChecks: [(raw: String, precededByMath: Bool, mustContain: [String], mustNotContain: [String])] = [
            ("如图中线长为5", false, ["xian4 chang2 wei2 wu3"], ["zhang3", "wei4"]),
            ("底面边长为2，侧棱长为4", false, ["bian1 chang2 wei2 er4", "ce4 leng2 chang2 wei2 si4"], ["zhai1", "zhang3"]),
            ("线段长为6", false, ["xian4 duan4 chang2 wei2 liu4"], ["zhang3", "wei4"]),
            ("椭圆长轴长为10，长半轴为5", false, ["chang2 zhou2 chang2 wei2 shi2", "chang2 ban4 zhou2 wei2 wu3"], ["zhang3"]),
            ("总长度是20，底边长等于4，斜边长等于5", false, ["zong3 chang2 du4", "di3 bian1 chang2", "xie2 bian1 chang2"], ["zhang3"]),
            ("求弦长、模长和对角线长", false, ["xian2 chang2", "mo2 chang2", "dui4 jiao3 xian4 chang2"], ["zhang3"]),
            ("这条边最长，有多长，长宽高分别是3、4、5", false, ["zui4 chang2", "duo1 chang2", "chang2 kuan1 gao1"], ["zhang3"]),
            ("长为5", true, ["chang2 wei2 wu3"], ["zhang3", "wei4"]),
            ("公差为2，方差为4，平方差公式", false, ["gong1 cha1 wei2 er4", "fang1 cha1 wei2 si4", "ping2 fang1 cha1"], ["chai1", "cha4"]),
            ("互为倒数，求它的倒数", false, ["hu4 wei2 dao4 shu4", "de dao4 shu4"], ["dao4 shu3"]),
            ("倒数第一与倒数第二", false, ["dao4 shu3 di4 yi1", "dao4 shu3 di4 er4"], ["dao4 shu4"]),
            ("分数的分子与分母，水分子热运动", false, ["fen1 zi3", "shui3 fen1 zi3"], ["fen4"]),
            ("曲率半径和曲面", false, ["qu1 lv4", "qu1 mian4"], ["qu3"]),
            ("奇次幂、奇次项与奇数次", false, ["ji1 ci4 mi4", "ji1 ci4 xiang4", "ji1 shu4 ci4"], ["qi2"]),
            ("累加法与累乘法", false, ["lei3 jia1 fa3", "lei3 cheng2 fa3"], ["lei4"]),
            ("方程有重解，计算重积分", false, ["chong2 jie3", "chong2 ji1 fen1"], ["zhong4"]),
            ("第一行、行向量和初等行变换", false, ["di4 yi1 hang2", "hang2 xiang4 liang4", "hang2 bian4 huan4"], ["xing2"]),
            ("两圆相切，函数处处连续", false, ["xiang1 qie1", "chu4 chu4"], ["qie4", "chu3"]),
            ("荷质比、初相、倒序相加、数一数、量一下", false, ["he4 zhi4 bi3", "chu1 xiang4", "dao4 xu4", "shu3 yi1 shu3", "liang2 yi1 xia4"], ["he2", "dao3"]),
            ("植物生长，班长擅长数学，因为差不多", false, ["sheng1 zhang3", "ban1 zhang3", "shan4 chang2", "yin1 wei4", "cha4 bu4 duo1"], []),
            ("班长为同学讲解，汽车每行驶，相同相加，倒数三秒，算得上，相差", false, ["ban1 zhang3 wei4", "mei3 xing2 shi3", "xiang1 tong2 xiang1 jia1", "dao4 shu3 san1 miao3", "suan4 de shang4", "xiang1 cha4"], ["wei2", "hang2", "xiang4", "shu4", "de2"])
        ]

        for check in polyphonePinyinChecks {
            let fed = NeuTTSPolyphoneLexicon.applyForNeuTTS(check.raw, precededByMathSymbol: check.precededByMath)
            let pinyin = try XCTUnwrap(engine.normaliseForDiagnostics(fed, language: "zh"), "neutts_normalise 失败：\(check.raw)")
            for token in check.mustContain {
                XCTAssertTrue(pinyin.contains(token), "纠音后拼音应包含 '\(token)'；原文='\(check.raw)' 喂入='\(fed)' 实测='\(pinyin)'")
            }
            for bad in check.mustNotContain {
                XCTAssertFalse(pinyin.contains(bad), "纠音后拼音不应再包含误读 '\(bad)'；原文='\(check.raw)' 喂入='\(fed)' 实测='\(pinyin)'")
            }
        }

        // 7) 真实合成问题 2 & 3 综合句（三音色 lin/jun/wei 均校验 0~9 数字稳态库，并用 SenseVoice 闭环识别）
        let p23Sentence = "如图，中线长为5，看点B2与线段A₁B₁、BCC₁B₁，且CC₁=2，公差为3，两圆相切。"
        let (pcmP23, marksP23, rateP23) = try await engine.synthesizeCompletePCM24k(
            text: p23Sentence,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0
        )
        let durP23 = Double(pcmP23.count / MemoryLayout<Int16>.size) / Double(rateP23)
        XCTAssertEqual(rateP23, 24_000)
        XCTAssertGreaterThan(durP23, 4.5, "带清晰气口的综合句时长应充裕自然，实测 \(durP23)s")
        XCTAssertGreaterThan(marksP23.count, 15)

        var prevP23 = -0.001
        for m in marksP23 {
            XCTAssertGreaterThanOrEqual(m.startSeconds, prevP23 - 0.0001)
            XCTAssertLessThanOrEqual(m.utf16End, p23Sentence.utf16.count)
            prevP23 = m.startSeconds
        }

        // 验证 B2 的词标精确回映原文且 B 与 2 之间存在 ≥50ms 清晰气口（不再 18ms 叠粘成 388ms 一团）
        let p23NS = p23Sentence as NSString
        let b2Range = p23NS.range(of: "B2")
        XCTAssertNotEqual(b2Range.location, NSNotFound)
        let markB = marksP23.first { $0.utf16Location == b2Range.location && $0.utf16Length == 1 }
        let mark2 = marksP23.first { $0.utf16Location == b2Range.location + 1 && $0.utf16Length == 1 }
        XCTAssertNotNil(markB, "词标应包含 B2 中的字母 B")
        XCTAssertNotNil(mark2, "词标应包含 B2 中的数字 2")
        if let markB, let mark2, let bEnd = markB.endSeconds, let d2End = mark2.endSeconds {
            let gapMs = (mark2.startSeconds - bEnd) * 1000.0
            let b2TotalMs = (d2End - markB.startSeconds) * 1000.0
            print(String(format: "[NeuTTS-Verify-B2] B=(%.3f..%.3f) 2=(%.3f..%.3f) gap=%.0fms total=%.0fms",
                         markB.startSeconds, bEnd, mark2.startSeconds, d2End, gapMs, b2TotalMs))
            XCTAssertGreaterThanOrEqual(gapMs, 45.0, "B 与 2 之间必须有清晰气口（≥45ms），实测 \(gapMs)ms")
            XCTAssertGreaterThanOrEqual(b2TotalMs, 450.0, "B2 整组朗读时长应清晰从容（≥450ms），实测 \(b2TotalMs)ms")
        }

        let wavP23 = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: pcmP23, sampleRate: rateP23, channels: 1)
        let p23URL = URL(fileURLWithPath: "/tmp/neutts-final-verify-p23.wav")
        try wavP23.write(to: p23URL, options: .atomic)
        print(String(format: "[NeuTTS-Verify-P23] duration=%.2fs wordMarks=%d wavBytes=%d", durP23, marksP23.count, wavP23.count))

        // 验证另两个内置音色 jun / wei 均可稳定构建 0~9 中文数字库并合成 B2 与中线长
        for altVoice in ["neutts:jun", "neutts:wei"] {
            let (altPCM, altMarks, altRate) = try await engine.synthesizeCompletePCM24k(
                text: "如图中线长为5，看点B2和A₁B₁。",
                voiceID: altVoice,
                language: "zh",
                speechRate: 1.0
            )
            XCTAssertEqual(altRate, 24_000)
            XCTAssertGreaterThan(altPCM.count, 48_000, "音色 \(altVoice) 合成音频过短")
            XCTAssertGreaterThan(altMarks.count, 5)
        }

        // SenseVoice ASR 闭环验收问题 2 & 3 综合句
        if LocalVoiceRuntimeSupport.isSherpaOnnxAvailable {
            let svDirCandidates: [URL] = [
                ProcessInfo.processInfo.environment["SENSEVOICE_TEST_MODEL_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) },
                URL(fileURLWithPath: "/tmp/sensevoice-test-models", isDirectory: true)
            ].compactMap { $0 }
            if let svDir = svDirCandidates.first(where: {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("model.int8.onnx").path)
                    && FileManager.default.fileExists(atPath: $0.appendingPathComponent("tokens.txt").path)
            }) {
                let asr = SherpaSenseVoiceEngine(
                    overrideModelDirectory: svDir,
                    overrideVADModelURL: LocalVoiceBundledResources.sileroVADModelURL()
                )
                defer { Task { await asr.unload() } }
                let rP23 = try await asr.transcribeAudioFile(at: p23URL, language: .auto, contextHints: [])
                print("[NeuTTS->SenseVoice P23] \(rP23.text)")
                let upperP23 = rP23.text.uppercased()
                XCTAssertTrue(upperP23.contains("B"), "P23 闭环 ASR 应清晰识别字母 B：\(rP23.text)")
                XCTAssertTrue(upperP23.contains("C"), "P23 闭环 ASR 应清晰识别字母 C：\(rP23.text)")
                XCTAssertTrue(rP23.text.contains("长") || rP23.text.contains("常"), "P23 闭环 ASR 应识别出 chang 音节：\(rP23.text)")
                XCTAssertFalse(rP23.text.contains("张") || rP23.text.contains("掌") || rP23.text.contains("涨"), "中线长绝不能被识别为 zhang 音：\(rP23.text)")
            }
        }

        // 8) 卸载与内存警告后干净释放句柄、26 字母库与 0~9 中文数字库
        engine.handleMemoryWarning()
        await engine.unload()
    }
}

// MARK: - 测试辅助 Mock

private final class MockLocalNeuTTSEngine: LocalNeuralTTSEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let availableFlag: Bool
    private let shouldFail: Bool
    private let chunkDelayNanoseconds: UInt64
    private let chunkCount: Int
    private var cancelled = false
    private var _cancelCount = 0
    private var _synthesizedVoiceIDs: [String] = []

    var cancelCount: Int { lock.withLock { _cancelCount } }
    var synthesizedVoiceIDs: [String] { lock.withLock { _synthesizedVoiceIDs } }

    init(
        available: Bool,
        shouldFail: Bool = false,
        chunkDelayNanoseconds: UInt64 = 0,
        chunkCount: Int = 2
    ) {
        self.availableFlag = available
        self.shouldFail = shouldFail
        self.chunkDelayNanoseconds = chunkDelayNanoseconds
        self.chunkCount = max(1, chunkCount)
    }

    var isAvailable: Bool {
        get async { availableFlag }
    }

    func prepare() async throws {}
    func unload() async {}

    func cancelCurrentSynthesis() {
        lock.withLock {
            cancelled = true
            _cancelCount += 1
        }
    }

    func synthesizeStream(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double,
        onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
        onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
    ) async throws {
        lock.withLock {
            cancelled = false
            _synthesizedVoiceIDs.append(voiceID ?? "nil")
        }
        if shouldFail {
            throw LocalVoiceError.synthesisFailed("mock synthesis failure")
        }
        // 生成 2400 帧（100ms @ 24kHz）正弦测试音
        let samples = (0..<2400).map { i in Float(sin(Double(i) * 0.1) * 0.3) }
        for idx in 0..<chunkCount {
            if Task.isCancelled || lock.withLock({ cancelled }) {
                throw LocalVoiceError.cancelled
            }
            let chunk = LocalTTSAudioChunk.fromFloat32(samples, sampleRate: 24_000, chunkIndex: idx)
            onPCM24kChunk(chunk)
            if chunkDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: chunkDelayNanoseconds)
            }
        }
    }

    func synthesizeCompletePCM24k(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double
    ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int) {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var data = Data()
            func append(_ d: Data) { lock.withLock { data.append(d) } }
            func value() -> Data { lock.withLock { data } }
        }
        let box = Box()
        try await synthesizeStream(
            text: text,
            voiceID: voiceID,
            language: language,
            speechRate: speechRate,
            onWordMark: nil
        ) { chunk in
            box.append(chunk.pcm16Data)
        }
        return (box.value(), [], 24_000)
    }
}

private final class MockLocalTTSHTTPProtocol: URLProtocol, @unchecked Sendable {
    private final class ResponseStore: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [String: String] = [:]

        func set(_ body: String, for host: String) {
            lock.withLock { responses[host.lowercased()] = body }
        }

        func remove(for host: String) {
            lock.withLock { _ = responses.removeValue(forKey: host.lowercased()) }
        }

        func body(for host: String) -> String {
            lock.withLock { responses[host.lowercased()] } ?? ""
        }
    }

    private static let store = ResponseStore()

    static func registerSSE(host: String, body: String) {
        store.set(body, for: host)
    }

    static func clear(host: String) {
        store.remove(for: host)
    }

    static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockLocalTTSHTTPProtocol.self]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host?.lowercased() ?? ""
        let body = Self.store.body(for: host)
        let url = request.url ?? URL(string: "https://example.invalid")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty {
            client?.urlProtocol(self, didLoad: Data(body.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
