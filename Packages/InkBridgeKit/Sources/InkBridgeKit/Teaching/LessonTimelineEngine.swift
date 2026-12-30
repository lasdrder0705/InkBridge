import Foundation

// MARK: - 可逆中文与数学口播归一化（规范第 09.1 节）

/// 原话 `say` 与朗读稿 `spokenText` 之间的可逆归一化结果。
public struct NormalizedLessonSpeech: Hashable, Sendable {
    public var rawText: String
    public var spokenText: String
    public var segments: [LessonTextMappingSegment]

    public init(rawText: String, spokenText: String, segments: [LessonTextMappingSegment]) {
        self.rawText = rawText
        self.spokenText = spokenText
        self.segments = segments
    }

    /// 将朗读稿 `spokenText` 中的 UTF-16 范围精确映射回原话 `say` 的 UTF-16 范围。
    public func mapSpokenRangeToRaw(_ spokenRange: LessonUTF16Range) -> LessonUTF16Range {
        guard !segments.isEmpty else {
            let clampedStart = min(rawText.utf16.count, max(0, spokenRange.start))
            let clampedEnd = min(rawText.utf16.count, max(clampedStart, spokenRange.end))
            return LessonUTF16Range(start: clampedStart, end: clampedEnd)
        }
        var rawStart: Int? = nil
        var rawEnd: Int? = nil
        for seg in segments {
            // 只要区间与当前段重叠就纳入映射
            if seg.spokenRange.end > spokenRange.start && seg.spokenRange.start < spokenRange.end {
                if rawStart == nil { rawStart = seg.rawRange.start }
                rawEnd = seg.rawRange.end
            }
        }
        if let s = rawStart, let e = rawEnd, e > s {
            return LessonUTF16Range(start: s, end: e)
        }
        // 若精确命中零长段或边界，取最近的映射段
        if let nearest = segments.first(where: { $0.spokenRange.end >= spokenRange.start }) ?? segments.last {
            return nearest.rawRange
        }
        return LessonUTF16Range(start: 0, end: min(1, rawText.utf16.count))
    }

    /// 将基于朗读稿的词标序列转换回原话 `say` 坐标系下的词标序列。
    public func mapSpokenMarksToRaw(_ marks: [LessonWordMark]) -> [LessonWordMark] {
        marks.map { mark in
            let mapped = mapSpokenRangeToRaw(LessonUTF16Range(start: mark.utf16Start, end: mark.utf16End))
            return LessonWordMark(
                utf16Start: mapped.start,
                utf16End: mapped.end,
                time: mark.time,
                until: mark.until
            )
        }
    }
}

/// 可逆数学口播归一化器：保持几何点名清晰分开读、把数学符号转为自然中文口语，同时严格保留 UTF-16 映射。
public enum LessonSpeechNormalizer {
    /// 口播归一化目标：`.systemCompatible` 保持系统语音/云端兼容读法；`.neuTTSChinese` 接入统一 NeuTTS 数学与字母读音规范化器。
    public enum SpeechTarget: String, Sendable {
        case systemCompatible
        case neuTTSChinese
    }

    private static let singleSymbolSpeech: [Character: String] = [
        "∠": "角", "∡": "角", "△": "三角形", "Δ": "三角形",
        "⊥": "垂直于", "⟂": "垂直于", "∥": "平行于",
        "≌": "全等于", "≅": "全等于", "∽": "相似于",
        "≤": "小于等于", "≥": "大于等于", "≠": "不等于", "≈": "约等于",
        "×": "乘以", "÷": "除以", "±": "正负", "°": "度",
        "⊙": "圆", "²": "的平方", "³": "的立方", "−": "减", "π": "派"
    ]

    public static func normalizeForSpeech(
        _ rawText: String,
        target: SpeechTarget = .systemCompatible
    ) -> NormalizedLessonSpeech {
        switch target {
        case .neuTTSChinese:
            return NeuTTSMathSpeechNormalizer.normalizeForLesson(rawText, target: .neuTTSChinese)
        case .systemCompatible:
            return normalizeForSystemCompatibleSpeech(rawText)
        }
    }

    private static func normalizeForSystemCompatibleSpeech(_ rawText: String) -> NormalizedLessonSpeech {
        guard !rawText.isEmpty else {
            return NormalizedLessonSpeech(rawText: "", spokenText: "", segments: [])
        }
        let chars = Array(rawText)
        var rawUTF16Offsets: [Int] = []
        rawUTF16Offsets.reserveCapacity(chars.count + 1)
        var acc = 0
        for ch in chars {
            rawUTF16Offsets.append(acc)
            acc += String(ch).utf16.count
        }
        rawUTF16Offsets.append(acc)

        var spoken = ""
        var segments: [LessonTextMappingSegment] = []
        var spokenUTF16 = 0

        func emit(_ piece: String, rawStartChar: Int, rawEndChar: Int) {
            let rStart = rawUTF16Offsets[rawStartChar]
            let rEnd = rawUTF16Offsets[rawEndChar]
            let sStart = spokenUTF16
            spoken.append(piece)
            spokenUTF16 += piece.utf16.count
            let sEnd = spokenUTF16
            if sEnd > sStart || rEnd > rStart {
                segments.append(LessonTextMappingSegment(
                    rawRange: LessonUTF16Range(start: rStart, end: rEnd),
                    spokenRange: LessonUTF16Range(start: sStart, end: sEnd)
                ))
            }
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]

            // 1. 剥离 LaTeX 定界符与常见控制命令（不念控制符）
            if ch == "$" || ch == "{" || ch == "}" || ch == "`" {
                i += 1
                continue
            }
            if ch == "\\" {
                let start = i
                i += 1
                var cmd = ""
                while i < chars.count && chars[i].isASCII && chars[i].isLetter {
                    cmd.append(chars[i])
                    i += 1
                }
                let mapped: String
                switch cmd {
                case "angle": mapped = "角"
                case "triangle": mapped = "三角形"
                case "perp": mapped = "垂直于"
                case "parallel": mapped = "平行于"
                case "cong": mapped = "全等于"
                case "sim": mapped = "相似于"
                case "leq", "le": mapped = "小于等于"
                case "geq", "ge": mapped = "大于等于"
                case "neq": mapped = "不等于"
                case "times": mapped = "乘以"
                case "div": mapped = "除以"
                case "pi": mapped = "派"
                case "sqrt": mapped = "根号"
                default: mapped = ""
                }
                if !mapped.isEmpty {
                    emit(mapped, rawStartChar: start, rawEndChar: i)
                }
                continue
            }

            // 2. 简单数字分数（例如 1/2 → 2分之1，仅限短纯数字分式且不破坏 URL）
            if ch.isASCII && ch.isNumber {
                let numStart = i
                var j = i
                while j < chars.count && chars[j].isASCII && chars[j].isNumber { j += 1 }
                if j < chars.count && chars[j] == "/" {
                    let denStart = j + 1
                    var k = denStart
                    while k < chars.count && chars[k].isASCII && chars[k].isNumber { k += 1 }
                    let nextIsSlash = k < chars.count && chars[k] == "/"
                    if k > denStart && !nextIsSlash && (j - numStart) <= 3 && (k - denStart) <= 3 {
                        let numerator = String(chars[numStart..<j])
                        let denominator = String(chars[denStart..<k])
                        let phrase = spokenSimpleFraction(numerator: numerator, denominator: denominator)
                        emit(phrase, rawStartChar: numStart, rawEndChar: k)
                        i = k
                        continue
                    }
                }
            }

            // 3. 负号紧接数字（如 -2 → 负2，区分句中减号）
            if ch == "-" && i + 1 < chars.count && chars[i + 1].isASCII && chars[i + 1].isNumber {
                let prevIsOperand = i > 0 && (chars[i - 1].isNumber || chars[i - 1].isLetter || chars[i - 1] == ")")
                if !prevIsOperand {
                    emit("负", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                } else {
                    emit("减", rawStartChar: i, rawEndChar: i + 1)
                    i += 1
                    continue
                }
            }

            // 4. 幂次 `^2` / `^3` / `^n`
            if ch == "^" && i + 1 < chars.count {
                let next = chars[i + 1]
                if next == "2" {
                    emit("的平方", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                } else if next == "3" {
                    emit("的立方", rawStartChar: i, rawEndChar: i + 2)
                    i += 2
                    continue
                }
            }

            // 4.5 保护十六进制颜色码（如 `#FAF6E9` / `#121619`），避免拆成几何点字母与下标数字
            if ch == "#" {
                var hexEnd = i + 1
                while hexEnd < chars.count && chars[hexEnd].isHexDigit { hexEnd += 1 }
                let hexLen = hexEnd - (i + 1)
                let afterHexIsWord = hexEnd < chars.count && chars[hexEnd].isASCII && (chars[hexEnd].isLetter || chars[hexEnd].isNumber)
                if (hexLen == 6 || hexLen == 8) && !afterHexIsWord {
                    emit(String(chars[i..<hexEnd]), rawStartChar: i, rawEndChar: hexEnd)
                    i = hexEnd
                    continue
                }
            }

            // 5. 几何点名与字母+数字编号（如 `AB`/`ABC`/`B2`/`A1`/`x1`/`P2`/`A₁B₁`/`BCC₁B₁`）：
            //    拆为空格分隔防系统语音吞并或快读粘连，同时保护 URL、多字母英文词与固定编码词（如 MP3/iPhone15/v2.1）。
            if ch.isASCII && ch.isLetter {
                let subDigitMap: [Character: String] = [
                    "₀": "零", "₁": "一", "₂": "二", "₃": "三", "₄": "四",
                    "₅": "五", "₆": "六", "₇": "七", "₈": "八", "₉": "九"
                ]
                let asciiDigitMap: [Character: String] = [
                    "0": "零", "1": "一", "2": "二", "3": "三", "4": "四",
                    "5": "五", "6": "六", "7": "七", "8": "八", "9": "九"
                ]
                let protectedAlphaNum: Set<String> = [
                    "mp3", "mp4", "k12", "h5", "ps5", "ps4", "utf8", "h264", "h265",
                    "b2b", "c2c", "o2o", "http2", "http3", "webgl2", "covid19", "gpt4", "gpt5"
                ]

                var wordEnd = i
                while wordEnd < chars.count && chars[wordEnd].isASCII && chars[wordEnd].isLetter {
                    wordEnd += 1
                }
                let word = String(chars[i..<wordEnd])
                let lowerWord = word.lowercased()

                // 跳过完整 URL
                if (lowerWord == "http" || lowerWord == "https"),
                   wordEnd + 2 < chars.count,
                   chars[wordEnd] == ":", chars[wordEnd + 1] == "/", chars[wordEnd + 2] == "/" {
                    var urlEnd = wordEnd + 3
                    while urlEnd < chars.count && !chars[urlEnd].isWhitespace && !"，。、；！？".contains(chars[urlEnd]) {
                        urlEnd += 1
                    }
                    emit(String(chars[i..<urlEnd]), rawStartChar: i, rawEndChar: urlEnd)
                    i = urlEnd
                    continue
                }

                // 检查单字母或全大写几何点名是否紧跟下标或 1~2 位 ASCII 数字编号
                let isSingleLetter = (word.count == 1)
                let isUpperGeoRun = (word.count >= 2 && word.count <= 6 && word.allSatisfy { $0.isUppercase })
                if isSingleLetter || isUpperGeoRun {
                    // 检查固定字母数字专词（如 `MP3`/`K12`/`A4纸`/`v2.1`）
                    if wordEnd < chars.count && chars[wordEnd].isASCII && chars[wordEnd].isNumber {
                        var anEnd = wordEnd
                        while anEnd < chars.count && chars[anEnd].isASCII && (chars[anEnd].isLetter || chars[anEnd].isNumber) {
                            anEnd += 1
                        }
                        let lowerToken = String(chars[i..<anEnd]).lowercased()
                        let isA4Paper = (lowerToken == "a4" && anEnd < chars.count && "纸印".contains(chars[anEnd]))
                        let isVersion = isSingleLetter && (ch == "v" || ch == "V")
                            && anEnd + 1 < chars.count && chars[anEnd] == "." && chars[anEnd + 1].isASCII && chars[anEnd + 1].isNumber
                        if protectedAlphaNum.contains(lowerToken) || isA4Paper || isVersion {
                            emit(String(chars[i..<anEnd]), rawStartChar: i, rawEndChar: anEnd)
                            i = anEnd
                            continue
                        }
                    }

                    // 计算紧跟下标 / ASCII 编号区间
                    var decoEnd = wordEnd
                    var spokenSuffix: String? = nil
                    if decoEnd < chars.count, subDigitMap[chars[decoEnd]] != nil {
                        var subText = ""
                        while decoEnd < chars.count, let mapped = subDigitMap[chars[decoEnd]] {
                            subText += mapped
                            decoEnd += 1
                        }
                        spokenSuffix = subText
                    } else if decoEnd < chars.count && chars[decoEnd].isASCII && chars[decoEnd].isNumber {
                        var numEnd = decoEnd
                        while numEnd < chars.count && chars[numEnd].isASCII && chars[numEnd].isNumber {
                            numEnd += 1
                        }
                        let dLen = numEnd - decoEnd
                        let followedByDotNum = (numEnd + 1 < chars.count && chars[numEnd] == "." && chars[numEnd + 1].isASCII && chars[numEnd + 1].isNumber)
                        let followedByURL = (numEnd < chars.count && (chars[numEnd] == ":" || chars[numEnd] == "@"))
                        if dLen >= 1 && dLen <= 2 && !followedByDotNum && !followedByURL {
                            if dLen == 1 {
                                spokenSuffix = asciiDigitMap[chars[decoEnd]] ?? String(chars[decoEnd])
                            } else {
                                spokenSuffix = String(chars[decoEnd..<numEnd]).map { asciiDigitMap[$0] ?? String($0) }.joined()
                            }
                            decoEnd = numEnd
                        }
                    }

                    if isUpperGeoRun || spokenSuffix != nil {
                        let needsLeadSpace = !spoken.isEmpty && (spoken.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false)
                        for idx in i..<wordEnd {
                            let letter = String(chars[idx])
                            let prefix = (idx == i && needsLeadSpace) ? " " : ""
                            let suffix = (idx + 1 < wordEnd) ? " " : ""
                            emit("\(prefix)\(letter)\(suffix)", rawStartChar: idx, rawEndChar: idx + 1)
                        }
                        if let spokenSuffix {
                            let hasTrailingLetter = decoEnd < chars.count && chars[decoEnd].isASCII && chars[decoEnd].isLetter
                            let tailSpace = hasTrailingLetter ? " " : ""
                            emit(" \(spokenSuffix)\(tailSpace)", rawStartChar: wordEnd, rawEndChar: decoEnd)
                        }
                        i = decoEnd
                        continue
                    }
                }
            }

            // 5.5 系统语音高发多音长度词自然语义展开（复用统一上下文护栏，仅无错字自然展开如“线长”→“线的长度”，保留精确 UTF-16 映射）
            if ch != " ", let exp = NeuTTSPolyphoneLexicon.matchSystemSemanticExpansion(in: chars, at: i) {
                emit(exp.replacement, rawStartChar: i, rawEndChar: i + exp.matchedLength)
                i += exp.matchedLength
                continue
            }

            // 6. 单字符数学与几何符号
            if let mapped = singleSymbolSpeech[ch] {
                emit(mapped, rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }
            if ch == "=" {
                emit("等于", rawStartChar: i, rawEndChar: i + 1)
                i += 1
                continue
            }

            emit(String(ch), rawStartChar: i, rawEndChar: i + 1)
            i += 1
        }

        return NormalizedLessonSpeech(rawText: rawText, spokenText: spoken, segments: segments)
    }

    private static func spokenSimpleFraction(numerator: String, denominator: String) -> String {
        let map: [String: String] = [
            "1": "一", "2": "二", "3": "三", "4": "四", "5": "五",
            "6": "六", "7": "七", "8": "八", "9": "九", "10": "十"
        ]
        let denStr = map[denominator] ?? denominator
        let numStr = map[numerator] ?? numerator
        return "\(denStr)分之\(numStr)"
    }
}

// MARK: - 字节采样偏移转秒与单调性校验（规范第 09.1 节）

/// 原始音频合成回调收集的词标样本。
public struct RawAudioWordMarkSample: Hashable, Sendable {
    public var utf16Start: Int
    public var utf16End: Int
    public var byteSampleOffset: Int
    public var endByteSampleOffset: Int?

    public init(utf16Start: Int, utf16End: Int, byteSampleOffset: Int, endByteSampleOffset: Int? = nil) {
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.byteSampleOffset = byteSampleOffset
        self.endByteSampleOffset = endByteSampleOffset
    }
}

public enum LessonWordMarkConverter {
    /// 将原始未转码音频缓冲中的 `byteSampleOffset` 严格按原始 `bytesPerFrame` 和 `sampleRate` 转为媒体秒数。
    /// 例：`48_000` 字节，每帧 `4` 字节，采样率 `24_000` → 第 `12_000` 帧 = `0.500` 秒。
    public static func seconds(
        fromByteSampleOffset byteOffset: Int,
        bytesPerFrame: Int,
        sampleRate: Int,
        trimmedLeadingFrames: Int = 0
    ) -> Double? {
        guard byteOffset >= 0, bytesPerFrame > 0, sampleRate > 0 else { return nil }
        let sourceFrame = Double(byteOffset) / Double(bytesPerFrame)
        let adjustedFrame = max(0.0, sourceFrame - Double(max(0, trimmedLeadingFrames)))
        let sec = adjustedFrame / Double(sampleRate)
        return sec.isFinite ? sec : nil
    }

    /// 批量转换并校验词标（范围边界、非负有限、严格单调、去重保留首个有效标记）。
    public static func convertAndValidate(
        samples: [RawAudioWordMarkSample],
        textUTF16Length: Int,
        duration: Double,
        bytesPerFrame: Int,
        sampleRate: Int,
        trimmedLeadingFrames: Int = 0
    ) -> [LessonWordMark] {
        guard textUTF16Length > 0, duration.isFinite, duration > 0 else { return [] }
        var validated: [LessonWordMark] = []
        var lastStart = -1
        var lastTime = -1.0

        for sample in samples {
            guard sample.utf16Start >= 0,
                  sample.utf16End > sample.utf16Start,
                  sample.utf16End <= textUTF16Length else { continue }
            guard let t = seconds(
                fromByteSampleOffset: sample.byteSampleOffset,
                bytesPerFrame: bytesPerFrame,
                sampleRate: sampleRate,
                trimmedLeadingFrames: trimmedLeadingFrames
            ), t >= 0, t < duration else { continue }

            // 严格单调与去重：重复起点或倒退时间戳丢弃，保留首个有效标记
            if sample.utf16Start <= lastStart || t < lastTime {
                continue
            }

            var untilSec: Double? = nil
            if let endByte = sample.endByteSampleOffset,
               let u = seconds(
                fromByteSampleOffset: endByte,
                bytesPerFrame: bytesPerFrame,
                sampleRate: sampleRate,
                trimmedLeadingFrames: trimmedLeadingFrames
               ), u > t {
                untilSec = min(duration, u)
            }

            validated.append(LessonWordMark(
                utf16Start: sample.utf16Start,
                utf16End: sample.utf16End,
                time: t,
                until: untilSec
            ))
            lastStart = sample.utf16Start
            lastTime = t
        }
        return validated
    }
}

// MARK: - 语音索引与逐词落笔调度（规范第 09.2 & 09.3 节）

/// 单个规范化发声单元（与 UTF-16 原话区间精确一一对应）。
public struct LessonSpeechUnit: Hashable, Sendable {
    public var utf16Offset: Int
    public var utf16After: Int
    public var clause: Int
    public var time: Double
    public var codeUnit: UInt16
}

/// 单条动作的时间窗口规划。
public struct LessonStrokeSchedule: Hashable, Sendable {
    public var startTime: Double
    public var endTime: Double
    public var labelRevealTime: Double?
    public var isHidden: Bool

    public init(startTime: Double, endTime: Double, labelRevealTime: Double? = nil, isHidden: Bool = false) {
        self.startTime = startTime
        self.endTime = endTime
        self.labelRevealTime = labelRevealTime
        self.isHidden = isHidden
    }

    public func progress(at mediaTime: Double, totalDuration: Double) -> Double {
        if totalDuration > 0 && mediaTime >= totalDuration { return 1.0 }
        if mediaTime >= endTime && mediaTime > startTime { return 1.0 }
        if mediaTime <= startTime { return 0.0 }
        if let labelAt = labelRevealTime {
            if mediaTime <= labelAt {
                return 0.25 * min(1.0, max(0.0, (mediaTime - startTime) / 0.11))
            }
            let span = max(1e-6, endTime - labelAt)
            return min(1.0, 0.25 + 0.75 * (mediaTime - labelAt) / span)
        }
        let span = max(1e-6, endTime - startTime)
        return min(1.0, max(0.0, (mediaTime - startTime) / span))
    }
}

/// 右栏公式/要点分段揭示窗口。
public struct LessonLineSegmentSchedule: Hashable, Sendable {
    public var startTime: Double
    public var endTime: Double
    public var startPosition: Double
    public var endPosition: Double

    public init(startTime: Double, endTime: Double, startPosition: Double, endPosition: Double) {
        self.startTime = startTime
        self.endTime = endTime
        self.startPosition = startPosition
        self.endPosition = endPosition
    }
}

/// 单条 Sync-Beat 同步原语的时间调度（含 Audio-Lead 微前导、Catch-up Clamp 压缩与瞬态淡出窗口）。
public struct LessonSyncActionSchedule: Hashable, Sendable {
    public var action: LessonSyncBeatAction
    public var anchorID: String?
    public var anchorUTF16Offset: Int?
    public var triggerTime: Double
    public var endTime: Double
    public var fadeOutStart: Double?
    public var fadeOutEnd: Double?
    public var isLockedByLiveSpeech: Bool

    public init(
        action: LessonSyncBeatAction,
        anchorID: String? = nil,
        anchorUTF16Offset: Int? = nil,
        triggerTime: Double,
        endTime: Double,
        fadeOutStart: Double? = nil,
        fadeOutEnd: Double? = nil,
        isLockedByLiveSpeech: Bool = false
    ) {
        self.action = action
        self.anchorID = anchorID
        self.anchorUTF16Offset = anchorUTF16Offset
        self.triggerTime = max(0, triggerTime)
        self.endTime = max(self.triggerTime + 0.05, endTime)
        self.fadeOutStart = fadeOutStart
        self.fadeOutEnd = fadeOutEnd
        self.isLockedByLiveSpeech = isLockedByLiveSpeech
    }
}

/// 完整规划好的单步时间轴（所有时间均为未变速音频秒数）。
public struct LessonStepTimelinePlan: Hashable, Sendable {
    public var stepID: String
    public var say: String
    public var line: String
    public var duration: Double
    public var timingQuality: LessonTimingQuality
    public var isAligned: Bool
    public var strokes: [LessonStrokeSchedule]
    public var lineSegments: [LessonLineSegmentSchedule]
    public var references: [LessonReference]
    public var units: [LessonSpeechUnit]
    public var syncActionSchedules: [LessonSyncActionSchedule]

    public init(
        stepID: String,
        say: String,
        line: String,
        duration: Double,
        timingQuality: LessonTimingQuality,
        isAligned: Bool,
        strokes: [LessonStrokeSchedule],
        lineSegments: [LessonLineSegmentSchedule],
        references: [LessonReference],
        units: [LessonSpeechUnit],
        syncActionSchedules: [LessonSyncActionSchedule] = []
    ) {
        self.stepID = stepID
        self.say = say
        self.line = line
        self.duration = duration
        self.timingQuality = timingQuality
        self.isAligned = isAligned
        self.strokes = strokes
        self.lineSegments = lineSegments
        self.references = references
        self.units = units
        self.syncActionSchedules = syncActionSchedules
    }
}

/// 播放就绪门控：有画图动作的步骤必须音画路径全部就绪后才允许开口（规范第 05.3 & 09.3 节）。
public enum LessonPlaybackGate {
    public static func canStartPlayback(
        step: LessonStep?,
        hasAudioClip: Bool,
        hasValidatedGeometry: Bool
    ) -> Bool {
        guard let step else { return false }
        guard hasAudioClip else { return false }
        if step.hasVisibleDrawingAction {
            return hasValidatedGeometry
        }
        return true
    }
}

/// 每个播放片段使用一个时钟。起声前停在起点，只有显示刷新才推进，词回调仅校正目标。
/// 这样冷启动、暂停和主线程堵塞的时长不会在下一帧一次性转换为板书进度。
public struct LessonPlaybackClock: Sendable {
    public enum Source: Sendable {
        case silent
        /// 真实人声已结束，只需平滑收完最后一笔。区别于学生主动静音的整段播放。
        case finishingBoard(startAt: Double)
        case speech
        /// 播放器给出的未变速源时间，尚未渲染时为 nil。
        case rendered(Double?)
    }

    public private(set) var mediaTime: Double
    public var started: Bool { lastTick != nil }
    private var lastTick: Double?
    private var currentWord: (wallTime: Double, start: Double, end: Double)?
    private let duration: Double

    public init(duration: Double, startAt: Double = 0) {
        self.duration = max(0, duration)
        self.mediaTime = min(max(0, startAt), self.duration)
    }

    /// didStart 与首个 willSpeak 可能调换顺序，只接收最早的开始信号。
    public mutating func start(at wallTime: Double) {
        guard lastTick == nil, wallTime.isFinite else { return }
        lastTick = wallTime
    }

    public mutating func noteWord(start: Double, end: Double, at wallTime: Double) {
        guard start.isFinite, end.isFinite, wallTime.isFinite,
              start >= (currentWord?.start ?? 0) else { return }
        self.start(at: wallTime)
        currentWord = (wallTime, start, max(start, end))
    }

    @discardableResult
    public mutating func sample(at wallTime: Double, source: Source, playbackRate: Double) -> Double {
        guard let lastTick, wallTime.isFinite, wallTime > lastTick else { return mediaTime }
        self.lastTick = wallTime
        // 允许正常的 30/60 Hz 刷新及短时掉帧。较长停顿丢弃积压，真实音频最多快 20% 平滑跟进。
        let rate = min(2.5, max(0.5, playbackRate))
        let advance = min(1.0 / 15.0, wallTime - lastTick) * rate
        let target: Double
        switch source {
        case .silent:
            target = mediaTime + advance
        case .finishingBoard(let startAt):
            // 当逐词回调缺失或严重滞后时，不能再用估计的朗读时长让学生静等数秒。
            // 正常尾笔仍按原速走。积压较多时留约半秒连续显示，卡掉一帧也不直接跳到结尾。
            let remaining = max(0, duration - startAt)
            let finishRate = max(rate, remaining / 0.5)
            mediaTime = min(duration, mediaTime + min(1.0 / 15.0, wallTime - lastTick) * finishRate)
            return mediaTime
        case .rendered(let position):
            guard let position, position.isFinite else { return mediaTime }
            target = position
        case .speech:
            if let word = currentWord {
                let projected = word.start + max(0, wallTime - word.wallTime) * rate
                // 在已发声词的范围内插值，不提前揭示下一小句。
                target = min(duration * 0.995, word.end + 0.06, projected)
            } else {
                // 部分音色不提供逐词回调。仅在收到起声信号之后使用本地时间。
                target = min(duration * 0.97, mediaTime + advance)
            }
        }
        mediaTime = min(duration, max(mediaTime, min(target, mediaTime + advance * 1.2)))
        return mediaTime
    }
}

/// 单帧纯函数求值输出（同时驱动左图、笔尖、右栏、高亮、字幕与投屏快照）。
public struct LessonTimelineFrame: Hashable, Sendable {
    public var mediaTime: Double
    public var normalizedProgress: Double
    public var opProgresses: [Double]
    public var penTips: [LessonPenTip]
    public var lineRevealFraction: Double
    public var writtenLineText: String
    public var lineHighlightRanges: [LessonLineHighlightRange]
    public var heardSubtitleText: String
    public var activeHighlights: [LessonActiveHighlight]
    public var vertexColorOverrides: [String: String]
    public var presentationSnapshot: LessonPresentationSnapshot
    public var isComplete: Bool
}

/// 纯函数时间轴引擎（倍速绝不重复换算，统一使用未变速音频秒数 `mediaTime`）。
public enum LessonTimelineEngine {
    public static let cueLeadSeconds = 0.032
    public static let highlightLeadSeconds = 0.045
    public static let maxMissingCueLookbackSeconds = 0.62
    public static let minLineDurationSeconds = 0.36
    public static let maxLineDurationSeconds = 1.52
    public static let defaultLineDurationSeconds = 0.49
    public static let endpointFinishTailSeconds = 0.16
    /// Sync-Beat IR 语音微前导法则：真实字词到达 `t_mark` 后延迟 +150ms 落笔，符合听觉-视觉自然预期。
    public static let audioLeadDelaySeconds = 0.150
    /// 动态速率自适应 Catch-up Clamp：单动作时长不得超过距下个锚点间隔的 85%。
    public static let catchUpClampRatio = 0.85
    /// 瞬态视觉（ephemeral: true）默认停留与淡出时长（约 1.8s 保持 + 0.55s 平滑淡出）。
    public static let ephemeralHoldSeconds = 1.80
    public static let ephemeralFadeSeconds = 0.55

    public static func estimateDuration(for say: String) -> Double {
        clamp(Double(say.count) * 0.215 + 0.35, min: 1.0, max: 60.0)
    }

    public static func glyphWidth(_ ch: Character) -> Double {
        if ch == " " { return 6.4 }
        if ch == "." { return 5.0 }
        if "()²°₁₂".contains(ch) { return 9.0 }
        if "△∠∽≌⊙".contains(ch) { return 19.0 }
        if ch.isASCII {
            if "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz+-=×÷/".contains(ch) {
                return 14.0
            }
            return 14.0
        }
        if "≤≥÷×±≠−∠∥⊥△≌∴π°".contains(ch) { return 19.0 }
        return 21.0
    }

    public static func textGlyphWidth(_ s: String) -> Double {
        s.reduce(0.0) { $0 + glyphWidth($1) }
    }

    /// 按字形宽度精确裁剪右栏书写文本，绝不在停顿时多露出下一段首个字符。
    public static func writtenText(_ content: String, fraction: Double) -> String {
        if fraction >= 1.0 { return content }
        if fraction <= 0.0 { return "" }
        var remaining = textGlyphWidth(content) * fraction
        var result = ""
        for ch in content {
            if remaining < 0.001 { break }
            result.append(ch)
            remaining -= glyphWidth(ch)
        }
        return result
    }

    /// 精确截断当前已听到的原话（绝不提前泄露未播推导）。
    public static func heardText(plan: LessonStepTimelinePlan, mediaTime: Double) -> String {
        if mediaTime >= plan.duration { return plan.say }
        if mediaTime <= 0 { return "" }
        var endUTF16 = 0
        for u in plan.units {
            if u.time > mediaTime + 1e-9 { break }
            endUTF16 = u.utf16After
        }
        let ns = plan.say as NSString
        let safeEnd = min(ns.length, max(0, endUTF16))
        return ns.substring(to: safeEnd)
    }

    /// 将物理播放时钟经过的时长与播放倍速换算为未变速媒体秒数（仅换算一次！）。
    public static func mediaTime(fromWallElapsed wallElapsed: Double, playbackRate: Double, duration: Double) -> Double {
        let rate = clamp(playbackRate, min: 0.5, max: 2.5)
        return clamp(wallElapsed * rate, min: 0.0, max: max(0.0, duration))
    }

    // MARK: - 规划单步时间轴（核心算法对齐 timeline.mjs + 规范第 09.2 节）

    public static func planStep(
        _ step: LessonStep,
        clip: LessonVoiceClip? = nil,
        partialStartFractions: [String: Double] = [:]
    ) -> LessonStepTimelinePlan {
        let duration: Double
        let marks: [LessonWordMark]
        let quality: LessonTimingQuality
        if let clip, clip.duration.isFinite, clip.duration > 0 {
            duration = clip.duration
            marks = clip.wordMarks
            quality = clip.timingQuality
        } else {
            duration = estimateDuration(for: step.say)
            marks = []
            quality = .estimated
        }

        let voice = buildSpeechIndex(say: step.say, duration: duration, marks: marks)
        let ops = step.ops
        let visibleTotal = ops.filter { $0.op.kind != .let }.count
        let stepCueIdx = step.cue.flatMap { voice.find($0, from: 0) } ?? -1
        func startForUnit(_ idx: Int) -> Double {
            max(0.0, voice.time(at: idx) - cueLeadSeconds)
        }
        let groupStart = startForUnit(max(0, stepCueIdx))
        let beat = min(0.16, duration * 0.65 / Double(max(1, visibleTotal)))

        var strokes: [LessonStrokeSchedule] = []
        strokes.reserveCapacity(ops.count)

        var cursor = 0
        var searchCue = 0
        var prior = 0.0
        var previousKind: LessonOpKind? = nil
        var visibleIndex = 0
        var firstInk: Double? = nil

        for opItem in ops {
            let kind = opItem.op.kind
            if kind == .let {
                strokes.append(LessonStrokeSchedule(startTime: 0, endTime: 0, isHidden: true))
                continue
            }

            // 1. 触发词优先级：单笔 cue → 步级 cue（重复动作词按顺序消费！）
            var atWord = -1
            if let localCue = opItem.cue, !localCue.isEmpty {
                atWord = voice.find(localCue, from: searchCue)
                if atWord < 0 { atWord = voice.find(localCue, from: 0) }
                if atWord >= 0 { searchCue = atWord + cleanSpeechToken(localCue).utf16.count }
            }
            if atWord < 0, let stepCue = step.cue, !stepCue.isEmpty, stepCueIdx >= 0 {
                atWord = (visibleIndex == 0) ? stepCueIdx : voice.find(stepCue, from: max(searchCue, cursor))
                if atWord >= 0 { searchCue = atWord + cleanSpeechToken(stepCue).utf16.count }
            }

            var target = findSubject(op: opItem.op, in: voice, from: max(cursor, atWord))

            // 2. 误把终点 B 当作落笔提示时的纠偏：最迟在起点 A 读出时开始移动
            if (kind == .line || kind == .arrow) && atWord > cursor {
                if let earlier = findSubject(op: opItem.op, in: voice, from: cursor),
                   earlier.first < atWord && atWord <= earlier.last {
                    atWord = earlier.first
                    target = earlier
                }
            }

            var startT = atWord >= 0 ? startForUnit(atWord) : max(groupStart, prior + (visibleIndex > 0 ? beat : 0))
            if let target {
                let u = voice.units[target.first]
                if atWord < 0 {
                    // 漏写 cue：在同小句向前预留最多 2 个音节（最多回看 0.62s）
                    let pre = max(u.clause, target.first - 2)
                    startT = max(startForUnit(pre), u.time - maxMissingCueLookbackSeconds)
                }
                cursor = target.last + 1
            } else if atWord >= 0 {
                cursor = atWord + 1
            }

            if previousKind == .erase && visibleIndex > 0 {
                startT = max(startT, prior + 0.14)
            }
            startT = clamp(max(startT, prior), min: 0.0, max: max(0.0, duration - 0.12))

            let opSpan = computeSpan(op: opItem.op, startAt: startT, target: target, voice: voice, partialStartFractions: partialStartFractions)
            var endT = min(duration, startT + opSpan)
            var labelAt: Double? = nil

            if kind == .point, let target, voice.time(at: target.first) - startT > 0.45 {
                let lAt = voice.time(at: target.first) - 0.135
                labelAt = lAt
                endT = min(duration, lAt + 0.245)
            }

            strokes.append(LessonStrokeSchedule(startTime: startT, endTime: endT, labelRevealTime: labelAt, isHidden: false))
            if firstInk == nil { firstInk = startT }
            prior = startT
            previousKind = kind
            visibleIndex += 1
        }

        // 隐形 `let` 构造点在引用它的下一条可见笔开头瞬时提交，不占用朗读时长
        var nextVisibleStart = prior
        for i in stride(from: strokes.count - 1, through: 0, by: -1) {
            if strokes[i].isHidden {
                strokes[i].startTime = nextVisibleStart
                strokes[i].endTime = nextVisibleStart
            } else {
                nextVisibleStart = strokes[i].startTime
            }
        }

        // 3. 合并并定位引用
        var refs = LessonReferenceResolver.mergeReferences(
            step: step,
            findVoiceTime: { query, from in
                let idx = voice.find(query, from: from)
                guard idx >= 0 else { return nil }
                return (voice.time(at: idx), idx + 1)
            },
            voiceTimeForSayOffset: { start, end in
                voice.units.first(where: { $0.utf16Offset >= start && $0.utf16Offset < end })?.time
            }
        )

        // 4. 右栏板书分段揭示
        let lineWordIdx = step.lineCue.flatMap { voice.find($0, from: 0) } ?? -1
        let lineBaseAt = lineWordIdx >= 0 ? startForUnit(lineWordIdx) : (firstInk ?? groupStart)
        let followSpeech = (firstInk == nil && lineWordIdx < 0 && stepCueIdx < 0)
        let lineSegments = planLineLettering(
            content: step.line,
            baseStart: lineBaseAt,
            voice: voice,
            duration: duration,
            followSpeech: followSpeech,
            references: refs
        )

        // 5. 对缺少口播时间的引用按右栏起笔时间补齐并前移 45ms
        let totalLineWidth = max(1.0, textGlyphWidth(step.line))
        let lineNS = step.line as NSString
        func lineInstant(atUTF16 start: Int) -> Double {
            let safeStart = min(lineNS.length, max(0, start))
            let prefix = lineNS.substring(to: safeStart)
            let p = textGlyphWidth(prefix) / totalLineWidth
            let seg = lineSegments.first(where: { $0.startPosition <= p && p < $0.endPosition }) ?? lineSegments.last
                ?? LessonLineSegmentSchedule(startTime: 0, endTime: duration, startPosition: 0, endPosition: 1)
            let frac = clamp((p - seg.startPosition) / max(1e-6, seg.endPosition - seg.startPosition), min: 0, max: 1)
            return seg.startTime + (seg.endTime - seg.startTime) * frac
        }

        for i in refs.indices {
            if refs[i].cueTimes.isEmpty {
                if !refs[i].lineRanges.isEmpty {
                    refs[i].cueTimes = refs[i].lineRanges.map { lineInstant(atUTF16: $0.start) }
                } else {
                    refs[i].cueTimes = [min(0.43 * Double(i), duration * 0.65)]
                }
            }
            refs[i].cueTimes = refs[i].cueTimes.map { t in
                clamp(t - highlightLeadSeconds, min: 0.0, max: max(0.0, duration - 0.09))
            }
        }

        let effectiveQuality: LessonTimingQuality = (quality == .marked && !voice.isAligned) ? .estimated : quality
        let syncSchedules = planSyncActions(
            step: step,
            voice: voice,
            duration: duration,
            lineInstant: lineInstant
        )

        return LessonStepTimelinePlan(
            stepID: step.stepID,
            say: step.say,
            line: step.line,
            duration: duration,
            timingQuality: effectiveQuality,
            isAligned: voice.isAligned,
            strokes: strokes,
            lineSegments: lineSegments,
            references: refs,
            units: voice.units,
            syncActionSchedules: syncSchedules
        )
    }

    /// 实时字符级时间戳校准（由 `AVSpeechSynthesizerDelegate.willSpeakRangeOfSpeechString` 实时驱动）：
    /// 按真实抵达字词 `t_mark` 锁定已触达锚点为 `t_mark + 150ms`，并对后续锚点做 Catch-up Clamp 防笔迹积压。
    @discardableResult
    public static func recalibratePlan(
        _ plan: inout LessonStepTimelinePlan,
        step: LessonStep,
        reachedRawUTF16End: Int,
        actualMediaTime: Double,
        displayedMediaTime: Double? = nil
    ) -> Bool {
        guard !plan.syncActionSchedules.isEmpty, actualMediaTime.isFinite, actualMediaTime >= 0 else { return false }
        let safeEnd = max(0, reachedRawUTF16End)

        // 1. 锁定所有已经说到的内联锚点：`t_trigger = t_mark + 0.150s`
        var didLockAny = false
        for i in plan.syncActionSchedules.indices {
            guard !plan.syncActionSchedules[i].isLockedByLiveSpeech,
                  let anchorOffset = plan.syncActionSchedules[i].anchorUTF16Offset,
                  anchorOffset < safeEnd || (anchorOffset == safeEnd && safeEnd == step.say.utf16.count) else { continue }
            plan.syncActionSchedules[i].isLockedByLiveSpeech = true
            didLockAny = true
            // 回调迟到时不要让已开始的标注消失、重画或倒退。
            if let displayedMediaTime, plan.syncActionSchedules[i].triggerTime <= displayedMediaTime {
                continue
            }
            let rawDur = Double(plan.syncActionSchedules[i].action.durationMs) / 1000.0
            let newTrigger = min(max(0, plan.duration - 0.12), actualMediaTime + audioLeadDelaySeconds)
            plan.syncActionSchedules[i].triggerTime = newTrigger
            plan.syncActionSchedules[i].endTime = newTrigger + max(0.12, rawDur)
        }
        guard didLockAny else { return false }

        // 2. 重新执行 Catch-up Clamp 与瞬态淡出窗口
        applyCatchUpClampAndFade(to: &plan.syncActionSchedules, totalDuration: plan.duration, displayedMediaTime: displayedMediaTime)
        return true
    }

    private static func planSyncActions(
        step: LessonStep,
        voice: SpeechIndex,
        duration: Double,
        lineInstant: (Int) -> Double
    ) -> [LessonSyncActionSchedule] {
        guard !step.syncActions.isEmpty else { return [] }
        let sayUTF16Len = max(1, step.say.utf16.count)
        let anchorOffsetsByID = Dictionary(
            step.speechAnchors.map { ($0.anchorID, $0.utf16Offset) },
            uniquingKeysWith: { first, _ in first }
        )

        func estimatedMarkTime(forUTF16Offset offset: Int) -> Double {
            if let unit = voice.units.first(where: { $0.utf16Offset >= offset }) {
                return unit.time
            }
            if let last = voice.units.last, offset >= last.utf16Offset {
                return min(duration * 0.92, last.time)
            }
            return duration * clamp(Double(offset) / Double(sayUTF16Len), min: 0.0, max: 0.92)
        }

        var schedules: [LessonSyncActionSchedule] = []
        schedules.reserveCapacity(step.syncActions.count)

        for (idx, action) in step.syncActions.enumerated() {
            let offsetOpt = action.anchor.flatMap { anchorOffsetsByID[$0] }
            let tMark: Double
            if let position = action.afterLineUTF16 {
                tMark = lineInstant(position) - audioLeadDelaySeconds
            } else if let offset = offsetOpt {
                tMark = estimatedMarkTime(forUTF16Offset: offset)
            } else {
                // 未显式绑定锚点时按顺序均匀分布在步长前 75%
                let frac = Double(idx) / Double(max(1, step.syncActions.count))
                tMark = duration * 0.72 * frac
            }
            // Audio-Lead Rule: 语音微前导 +150ms
            let trigger = clamp(tMark + audioLeadDelaySeconds, min: 0.0, max: max(0.0, duration - 0.12))
            let rawDur = max(0.12, Double(action.durationMs) / 1000.0)
            schedules.append(LessonSyncActionSchedule(
                action: action,
                anchorID: action.anchor,
                anchorUTF16Offset: offsetOpt,
                triggerTime: trigger,
                endTime: trigger + rawDur,
                isLockedByLiveSpeech: false
            ))
        }

        applyCatchUpClampAndFade(to: &schedules, totalDuration: duration)
        return schedules
    }

    private static func applyCatchUpClampAndFade(
        to schedules: inout [LessonSyncActionSchedule],
        totalDuration: Double,
        displayedMediaTime: Double? = nil
    ) {
        guard !schedules.isEmpty else { return }
        for i in schedules.indices {
            let start = schedules[i].triggerTime
            if let displayedMediaTime, start <= displayedMediaTime { continue }
            var span = max(0.12, Double(schedules[i].action.durationMs) / 1000.0)

            // 查找下一个不同锚点的触发时刻，执行 Catch-up Clamp（<= 0.85 * delta_t）
            // 模型显式动作和按口语补出的指图动作不一定按时刻存放，按最近的实际触发时刻限速。
            let currentID = schedules[i].anchorID
            let next = schedules.lazy.filter {
                $0.triggerTime > start + 0.08 && ($0.anchorID == nil || $0.anchorID != currentID)
            }.map(\.triggerTime).min()
            if let next {
                let deltaT = next - start
                let clampedSpan = max(0.12, deltaT * catchUpClampRatio)
                span = min(span, clampedSpan)
            }

            let end = min(max(totalDuration, start + 0.12), start + span)
            schedules[i].endTime = max(start + 0.08, end)

            if schedules[i].action.ephemeral {
                let isPointer = [.pointerTap, .highlighterStroke, .laserSweep].contains(schedules[i].action.op)
                let holdUntil = schedules[i].endTime + ephemeralHoldSeconds
                let fadeStart = isPointer ? min(holdUntil, next ?? holdUntil) : holdUntil
                schedules[i].fadeOutStart = fadeStart
                schedules[i].fadeOutEnd = fadeStart + (isPointer && next != nil ? 0.30 : ephemeralFadeSeconds)
            } else {
                schedules[i].fadeOutStart = nil
                schedules[i].fadeOutEnd = nil
            }
        }
    }

    // MARK: - 预览与实时播放共用帧求值

    /// 预览、暂停和反查使用副本，当前播放进度保持不变。
    public static func frame(
        at mediaTime: Double,
        plan: LessonStepTimelinePlan,
        step: LessonStep,
        sceneState: LessonState,
        selectedReferenceKey: String? = nil,
        showSubtitles: Bool = true
    ) -> LessonTimelineFrame {
        var preview = sceneState
        return evaluateFrame(
            at: mediaTime, plan: plan, step: step, frameState: &preview,
            selectedReferenceKey: selectedReferenceKey, showSubtitles: showSubtitles
        )
    }

    /// 实时播放直接从推进后的场景生成一份投屏和本机共用的快照。
    /// 变换、套索和清板在同一音频帧内只执行一次。
    public static func advancingFrame(
        at mediaTime: Double,
        plan: LessonStepTimelinePlan,
        playbackToken: UUID,
        sceneState: inout LessonState,
        showSubtitles: Bool = true,
        vertexLayoutCache: LessonVertexLayoutCache? = nil
    ) -> LessonTimelineFrame? {
        guard playbackToken == sceneState.playbackToken, sceneState.phase == .playing,
              let step = sceneState.currentStep, step.stepID == plan.stepID else { return nil }
        let selection = sceneState.selectedReferenceKey
        return evaluateFrame(
            at: mediaTime, plan: plan, step: step, frameState: &sceneState,
            selectedReferenceKey: selection, showSubtitles: showSubtitles, vertexLayoutCache: vertexLayoutCache
        )
    }

    private static func evaluateFrame(
        at mediaTime: Double,
        plan: LessonStepTimelinePlan,
        step: LessonStep,
        frameState: inout LessonState,
        selectedReferenceKey: String?,
        showSubtitles: Bool,
        vertexLayoutCache: LessonVertexLayoutCache? = nil
    ) -> LessonTimelineFrame {
        let clampedTime = clamp(mediaTime, min: 0.0, max: plan.duration)
        let normProgress = plan.duration > 0 ? clamp(clampedTime / plan.duration, min: 0.0, max: 1.0) : 1.0

        // 1. 逐笔进度（单调与续画保护）
        var opProgresses: [Double] = []
        opProgresses.reserveCapacity(plan.strokes.count)
        for (idx, stroke) in plan.strokes.enumerated() {
            var p = stroke.progress(at: clampedTime, totalDuration: plan.duration)
            if idx < frameState.currentOpProgresses.count {
                // 若此前有已冻结的半笔（如 42%），不允许回退到 0
                let existing = frameState.currentOpProgresses[idx]
                if idx < step.ops.count, case .complete(let targetID) = step.ops[idx].op,
                   let partial = frameState.partialInks[targetID] {
                    p = partial.progress + (1.0 - partial.progress) * p
                } else {
                    p = max(existing, p)
                }
            }
            opProgresses.append(clamp(p, min: 0.0, max: 1.0))
        }

        // 2. 右栏板书进度
        let lineFraction: Double
        if normProgress >= 1.0 {
            lineFraction = 1.0
        } else if let seg = plan.lineSegments.first(where: { $0.endTime >= clampedTime }) ?? plan.lineSegments.last {
            let localP: Double
            if clampedTime <= seg.startTime {
                localP = 0.0
            } else if clampedTime >= seg.endTime {
                localP = 1.0
            } else {
                localP = (clampedTime - seg.startTime) / max(1e-6, seg.endTime - seg.startTime)
            }
            lineFraction = clamp(seg.startPosition + localP * (seg.endPosition - seg.startPosition), min: 0.0, max: 1.0)
        } else {
            lineFraction = normProgress
        }
        let written = writtenText(plan.line, fraction: lineFraction)
        let heard = heardText(plan: plan, mediaTime: clampedTime)

        // 3. 仅推进本步，点选旧板书时不把旧行的进度应用到当前动作。
        let displayedStepIndex: Int
        if let current = frameState.currentStep, current.stepID == step.stepID {
            displayedStepIndex = frameState.currentStepIndex
            LessonReducer.applyPlaybackProgress(
                state: &frameState, step: current, stepProgress: normProgress, opProgresses: opProgresses
            )
        } else {
            displayedStepIndex = frameState.plan.steps.firstIndex { $0.stepID == step.stepID }
                ?? frameState.currentStepIndex
        }

        let sceneIndex = LessonReducer.buildSceneIndex(from: frameState, requireConstructedEdges: true)

        // 4. 高亮计算：未画完的边严格裁剪到已画长度，未画完的多边形不提前露出，点选单符号独立聚焦
        var activeRefs: [(ref: LessonReference, resolved: ResolvedReferenceGeometry, time: Double, pulse: Double)] = []
        let candidateRefs: [LessonReference]
        if let selKey = selectedReferenceKey,
           let selected = plan.references.first(where: { $0.key == selKey }) {
            candidateRefs = [selected]
        } else {
            candidateRefs = plan.references
        }

        if clampedTime > 0 || selectedReferenceKey != nil {
            for ref in candidateRefs {
                let triggerTime: Double?
                if selectedReferenceKey != nil {
                    triggerTime = clampedTime
                } else {
                    triggerTime = ref.cueTimes.last(where: { $0 <= clampedTime + 1e-9 })
                }
                guard let tCue = triggerTime else { continue }
                guard let resolved = LessonReferenceResolver.resolve(ref, in: sceneIndex) else { continue }
                // 若该对象进度仍为 0（尚未起笔），禁止亮起
                if resolved.clippedFraction <= 0 { continue }
                // 若正在画同一条边，resolved.points 已被 LessonReferenceResolver.resolve 严格裁剪到 currentEnd！
                let pulse: Double = (selectedReferenceKey != nil)
                    ? 0.55
                    : (pow(clamp(1.0 - (clampedTime - tCue) / 0.42, min: 0, max: 1), 2) * 16.0).rounded() / 16.0
                activeRefs.append((ref, resolved, tCue, pulse))
            }
        }

        activeRefs.sort { $0.time < $1.time }
        let displayedRefs = selectDisplayedHighlights(activeRefs, units: plan.units)

        // 新板图已经有逐词指图时，旧引用层只保留右栏的可点击范围。否则上一段整条边会
        // 和正在讲的小段重叠，还会把尚未提到的端点染色。手动点选仍独立聚焦。
        let speakingOnDiagram = frameState.source.photoLayout == .vectorBoard && selectedReferenceKey == nil &&
            plan.syncActionSchedules.contains {
                $0.action.zone == .zoneVisual &&
                [.pointerTap, .highlighterStroke, .laserSweep].contains($0.action.op) &&
                !$0.action.resolvedPoints.isEmpty
            }
        let boardRefs = speakingOnDiagram ? [] : displayedRefs
        let vertexOverrides = LessonReferenceResolver.vertexColorOverrides(
            for: boardRefs.map { ($0.ref, $0.resolved) }
        )

        let highlights: [LessonActiveHighlight] = boardRefs.map { item in
            LessonActiveHighlight(
                referenceKey: item.ref.key,
                label: item.ref.label,
                kind: item.resolved.kind,
                colorHex: item.ref.colorHex,
                pulse: item.pulse,
                certainty: item.resolved.certainty,
                targetObjectID: item.resolved.targetObjectID,
                points: item.resolved.points,
                radius: item.resolved.radius,
                rx: item.resolved.rx,
                ry: item.resolved.ry,
                width: item.resolved.width,
                height: item.resolved.height,
                startDeg: item.resolved.startDeg,
                endDeg: item.resolved.endDeg,
                clippedFraction: item.resolved.clippedFraction
            )
        }

        let lineRanges: [LessonLineHighlightRange] = displayedRefs.flatMap { item in
            item.ref.lineRanges.map { rng in
                LessonLineHighlightRange(
                    range: rng,
                    colorHex: item.ref.colorHex,
                    referenceKey: item.ref.key,
                    label: item.ref.label,
                    isSelected: item.ref.key == selectedReferenceKey
                )
            }
        }

        var snapshot = LessonReducer.buildPresentationSnapshot(
            from: frameState,
            showSubtitles: showSubtitles,
            currentSubtitle: heard,
            activeHighlights: highlights,
            vertexColorOverrides: vertexOverrides,
            vertexLayoutCache: vertexLayoutCache
        )

        // 将当前步已揭示右栏行同步到投屏快照（绝不包含后续未播步骤或当前行未写完文字）
        let currentLineEntry = LessonRevealedBoardLine(
            stepID: step.stepID,
            stepIndex: displayedStepIndex,
            fullTextLength: plan.line.count,
            visibleText: written,
            revealFraction: lineFraction,
            highlightRanges: lineRanges
        )
        if !written.isEmpty {
            if let existingIdx = snapshot.revealedLines.firstIndex(where: { $0.stepID == step.stepID }) {
                snapshot.revealedLines[existingIdx] = currentLineEntry
            } else {
                snapshot.revealedLines.append(currentLineEntry)
            }
        }

        // 5. 合成 Sync-Beat IR 持久态历史视觉 + 当前拍活跃同步原语（含瞬态 fade_out 与激光笔实时坐标）
        var syncVisuals: [LessonActiveSyncVisual] = frameState.persistentSyncVisuals
        var laserPoint: LessonPoint? = nil
        let beatNum = step.beatID ?? (displayedStepIndex + 1)

        for sched in plan.syncActionSchedules {
            if selectedReferenceKey != nil && sched.action.zone == .zoneVisual && sched.action.ephemeral { continue }
            if sched.action.op.isCanvasManipulationTool { continue }
            if let offset = sched.action.afterLineUTF16, written.utf16.count < offset { continue }
            guard clampedTime >= sched.triggerTime - 1e-6 else { continue }
            let span = max(1e-4, sched.endTime - sched.triggerTime)
            let prog = clamp((clampedTime - sched.triggerTime) / span, min: 0.0, max: 1.0)
            var opacity = 1.0
            if sched.action.ephemeral, let fStart = sched.fadeOutStart, let fEnd = sched.fadeOutEnd {
                if clampedTime >= fEnd {
                    continue
                } else if clampedTime > fStart {
                    opacity = clamp(1.0 - (clampedTime - fStart) / max(1e-4, fEnd - fStart), min: 0.0, max: 1.0)
                }
            }
            guard opacity > 0.01 else { continue }

            // 结合当前已知点再兜底补一次符号坐标，确保引用前步几何点也能精确落位
            var pts = sched.action.resolvedPoints
            var rect = sched.action.resolvedRect
            if pts.isEmpty, let target = sched.action.target {
                let reResolved = LessonSymbolicTargetResolver.resolve(
                    target: target,
                    op: sched.action.op,
                    zone: sched.action.zone,
                    actionIndex: 0,
                    anchors: step.anchors,
                    knownPoints: frameState.visiblePoints,
                    sourceImagePosition: frameState.source.sourceImagePosition
                )
                pts = reResolved.points
                rect = rect ?? reResolved.rect
            }

            let tokens = sched.action.contentTokens
            let revealedCount: Int
            if !tokens.isEmpty {
                revealedCount = min(tokens.count, max(1, Int(ceil(prog * Double(tokens.count)))))
            } else {
                revealedCount = 0
            }

            if sched.action.op == .laserSweep && opacity > 0.05 {
                if pts.count >= 2 {
                    let a = pts[0], b = pts[pts.count - 1]
                    laserPoint = LessonPoint(x: a.x + (b.x - a.x) * prog, y: a.y + (b.y - a.y) * prog)
                } else if let p = pts.first {
                    laserPoint = p
                }
            }

            let visual = LessonActiveSyncVisual(
                id: sched.action.id,
                beatID: beatNum,
                stepIndex: displayedStepIndex,
                op: sched.action.op,
                zone: sched.action.zone,
                colorRole: sched.action.colorRole,
                lineStyle: sched.action.lineStyle,
                ephemeral: sched.action.ephemeral,
                progress: prog,
                opacity: opacity,
                points: pts,
                rect: rect,
                targetText: sched.action.target,
                contentText: sched.action.contentText,
                tokens: tokens,
                revealedTokenCount: revealedCount
            )
            LessonActiveSyncVisual.merge(visual, into: &syncVisuals)
        }

        snapshot.activeSyncVisuals = syncVisuals
        snapshot.currentStage = step.stage
        snapshot.currentSyncMode = step.syncMode
        snapshot.laserCursorPoint = laserPoint
        if !frameState.problemText.isEmpty {
            snapshot.problemText = frameState.problemText
        } else if let p = step.problemText, !p.isEmpty {
            snapshot.problemText = p
        }
        if !frameState.formulaDockItems.isEmpty {
            snapshot.formulaDockItems = frameState.formulaDockItems
        }

        return LessonTimelineFrame(
            mediaTime: clampedTime,
            normalizedProgress: normProgress,
            opProgresses: opProgresses,
            penTips: snapshot.penTips,
            lineRevealFraction: lineFraction,
            writtenLineText: written,
            lineHighlightRanges: lineRanges,
            heardSubtitleText: heard,
            activeHighlights: highlights,
            vertexColorOverrides: vertexOverrides,
            presentationSnapshot: snapshot,
            isComplete: clampedTime >= plan.duration - 1e-6 && opProgresses.allSatisfy { $0 >= 1.0 - 1e-6 }
        )
    }

    // MARK: - 语音索引与内部调度细节

    private struct SpeechIndex {
        var units: [LessonSpeechUnit]
        var normalizedUTF16: [UInt16]
        var isAligned: Bool

        func find(_ query: String, from: Int = 0) -> Int {
            let needle = Array(cleanSpeechToken(query).utf16)
            guard !needle.isEmpty, from >= 0, from <= normalizedUTF16.count - needle.count else { return -1 }
            let limit = normalizedUTF16.count - needle.count
            for i in from...limit {
                var match = true
                for j in 0..<needle.count {
                    if normalizedUTF16[i + j] != needle[j] {
                        match = false
                        break
                    }
                }
                if match { return i }
            }
            return -1
        }

        func time(at index: Int) -> Double {
            guard index >= 0 && index < units.count else { return 0 }
            return units[index].time
        }
    }

    private static func cleanSpeechToken(_ s: String) -> String {
        let nfkc = s.precomposedStringWithCompatibilityMapping.uppercased()
        var out = ""
        out.reserveCapacity(nfkc.count)
        for scalar in nfkc.unicodeScalars {
            if CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar.value == 0x200B {
                continue
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    private static func buildSpeechIndex(say: String, duration: Double, marks: [LessonWordMark]) -> SpeechIndex {
        var units: [LessonSpeechUnit] = []
        var normUTF16: [UInt16] = []
        var offset = 0
        var clause = 0

        for ch in say {
            let chLen = String(ch).utf16.count
            if "。！？，；：!?;,\n".contains(ch) {
                clause = units.count
            }
            let cleaned = cleanSpeechToken(String(ch))
            for cu in cleaned.utf16 {
                units.append(LessonSpeechUnit(
                    utf16Offset: offset,
                    utf16After: offset + chLen,
                    clause: clause,
                    time: 0,
                    codeUnit: cu
                ))
                normUTF16.append(cu)
            }
            offset += chLen
        }

        let sayUTF16Len = say.utf16.count
        struct Stamp {
            var pos: Int
            var time: Double
            var until: Double?
        }

        var stamps: [Stamp] = []
        for m in marks {
            guard m.utf16Start >= 0, m.utf16End > m.utf16Start, m.utf16End <= sayUTF16Len,
                  m.time.isFinite, m.time >= 0, m.time < duration else { continue }
            guard let pos = units.firstIndex(where: { $0.utf16Offset >= m.utf16Start }) else { continue }
            if units[pos].utf16Offset >= m.utf16End { continue }
            if let prev = stamps.last, pos <= prev.pos || m.time < prev.time { continue }
            let validUntil = (m.until != nil && m.until!.isFinite && m.until! > m.time) ? m.until : nil
            stamps.append(Stamp(pos: pos, time: m.time, until: validUntil))
        }

        let aligned = !stamps.isEmpty
        if stamps.isEmpty || stamps[0].pos != 0 {
            stamps.insert(Stamp(pos: 0, time: 0, until: nil), at: 0)
        }
        stamps.append(Stamp(pos: units.count, time: duration, until: nil))

        for j in 1..<stamps.count {
            let a = stamps[j - 1]
            let b = stamps[j]
            let end = min(a.until ?? b.time, b.time)
            let count = max(1, b.pos - a.pos)
            let rawDT = (end - a.time) / Double(count)
            let dt = min((aligned && a.until == nil) ? 0.34 : Double.infinity, rawDT)
            for k in a.pos..<b.pos {
                units[k].time = a.time + Double(k - a.pos) * dt
            }
        }

        return SpeechIndex(units: units, normalizedUTF16: normUTF16, isAligned: aligned)
    }

    private struct SubjectSpan {
        var first: Int
        var last: Int
    }

    private static func findSubject(op: LessonDrawOp, in voice: SpeechIndex, from: Int) -> SubjectSpan? {
        let safeFrom = max(0, from)
        switch op {
        case .line(let aExpr, let bExpr, _, _), .arrow(let aExpr, let bExpr, _, _):
            let nameA: String? = { if case .named(let s) = aExpr { return s }; return nil }()
            let nameB: String? = { if case .named(let s) = bExpr { return s }; return nil }()
            // 仅有坐标时，在同一小句恰好读出两个大写字母则用它们对齐时机（坐标仍严守模型动作）
            if nameA == nil && nameB == nil {
                var letters: [Int] = []
                for j in safeFrom..<voice.units.count {
                    if let firstL = letters.first, voice.units[j].clause != voice.units[firstL].clause { break }
                    let cu = voice.normalizedUTF16[j]
                    if cu >= 65 && cu <= 90 { letters.append(j) }
                }
                return letters.count == 2 ? SubjectSpan(first: letters[0], last: letters[1]) : nil
            }
            guard let a = nameA else { return nil }
            let first = voice.find(a, from: safeFrom)
            guard first >= 0 else { return nil }
            let aLen = cleanSpeechToken(a).utf16.count
            if let b = nameB {
                let bLen = cleanSpeechToken(b).utf16.count
                var at = first
                while at >= 0 {
                    let to = voice.find(b, from: at + aLen)
                    if to < 0 { break }
                    if to - at <= 8 && voice.units[at].clause == voice.units[to].clause {
                        return SubjectSpan(first: at, last: to + max(0, bLen - 1))
                    }
                    at = voice.find(a, from: at + 1)
                }
            }
            return SubjectSpan(first: first, last: first + max(0, aLen - 1))

        case .point(let name, _, _, _, _):
            let first = voice.find(name, from: safeFrom)
            guard first >= 0 else { return nil }
            return SubjectSpan(first: first, last: first + max(0, cleanSpeechToken(name).utf16.count - 1))

        case .text(_, let text, _, _):
            let first = voice.find(text, from: safeFrom)
            guard first >= 0 else { return nil }
            return SubjectSpan(first: first, last: first + max(0, cleanSpeechToken(text).utf16.count - 1))

        case .poly(let exprs, _, _), .chain(let exprs, _, _):
            if let firstExpr = exprs.first, case .named(let name) = firstExpr {
                let first = voice.find(name, from: safeFrom)
                guard first >= 0 else { return nil }
                return SubjectSpan(first: first, last: first + max(0, cleanSpeechToken(name).utf16.count - 1))
            }
            return nil

        case .circle(let center, _, _, _), .ring(let center, _, _, _, _), .arc(let center, _, _, _, _, _):
            if case .named(let name) = center {
                let first = voice.find(name, from: safeFrom)
                guard first >= 0 else { return nil }
                return SubjectSpan(first: first, last: first + max(0, cleanSpeechToken(name).utf16.count - 1))
            }
            return nil

        default:
            return nil
        }
    }

    private static func computeSpan(
        op: LessonDrawOp,
        startAt: Double,
        target: SubjectSpan?,
        voice: SpeechIndex,
        partialStartFractions: [String: Double]
    ) -> Double {
        switch op {
        case .line, .arrow:
            if let target, target.last > target.first {
                let tEnd = voice.time(at: target.last)
                return clamp(tEnd + endpointFinishTailSeconds - startAt, min: minLineDurationSeconds, max: maxLineDurationSeconds)
            }
            return defaultLineDurationSeconds
        case .point, .rightAngle:
            return 0.25
        case .erase, .eraseIDs, .eraseGroup, .eraseRegion:
            return 0.16
        case .clearAI:
            return 0.18
        case .lassoGroup:
            return 0.30
        case .translate:
            return 0.56
        case .rotate:
            return 0.68
        case .scale:
            return 0.60
        case .arc, .ring:
            return 0.44
        case .circle, .rect:
            return 0.60
        case .poly(let pts, _, _), .chain(let pts, _, _):
            return clamp(Double(max(1, pts.count)) * 0.19, min: 0.45, max: 1.35)
        case .path:
            return 0.78
        case .text(_, let s, _, _):
            return clamp(Double(max(1, s.count)) * 0.085, min: 0.22, max: 0.92)
        case .complete(let id):
            let done = partialStartFractions[id] ?? 0.0
            return clamp(0.65 * max(0.25, 1.0 - done), min: 0.28, max: 1.20)
        case .define:
            return 0
        }
    }

    private static func planLineLettering(
        content: String,
        baseStart: Double,
        voice: SpeechIndex,
        duration: Double,
        followSpeech: Bool,
        references: [LessonReference]
    ) -> [LessonLineSegmentSchedule] {
        guard !content.isEmpty else {
            return [LessonLineSegmentSchedule(startTime: baseStart, endTime: duration, startPosition: 0, endPosition: 1)]
        }
        let totalWidth = max(1.0, textGlyphWidth(content))
        let ns = content as NSString
        guard let regex = try? NSRegularExpression(pattern: #"[A-Za-z]+[0-9]*|[0-9]+|[\p{Han}]+"#) else {
            return [LessonLineSegmentSchedule(startTime: baseStart, endTime: duration, startPosition: 0, endPosition: 1)]
        }

        struct TokenMark {
            var position: Double
            var time: Double
        }

        var tokens: [TokenMark] = []
        var from = 0
        let matches = regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let word = ns.substring(with: m.range)
            let loc = m.range.location
            let matchedRef = references.first { ref in
                !ref.cueTimes.isEmpty && ref.lineRanges.contains { $0.contains(loc) }
            }
            let matchedRange = matchedRef?.lineRanges.first { $0.contains(loc) }
            let voiceIdx = voice.find(word, from: from)
            if voiceIdx < 0 && matchedRange == nil { continue }
            let startUTF16 = matchedRange?.start ?? loc
            let pos = textGlyphWidth(ns.substring(to: min(ns.length, startUTF16))) / totalWidth
            let t: Double
            if let ref = matchedRef, let r = matchedRange, let rIdx = ref.lineRanges.firstIndex(of: r) {
                t = rIdx < ref.cueTimes.count ? ref.cueTimes[rIdx] : (ref.cueTimes.first ?? voice.time(at: max(0, voiceIdx)))
            } else {
                t = voice.time(at: voiceIdx)
            }
            if tokens.isEmpty || (pos > tokens.last!.position && t - tokens.last!.time > 0.30) {
                tokens.append(TokenMark(position: pos, time: t))
            }
            if voiceIdx >= 0 {
                from = voiceIdx + cleanSpeechToken(word).utf16.count
            }
        }

        var startAt = baseStart
        if followSpeech, let first = tokens.first, first.position == 0 {
            startAt = max(0.0, first.time - 0.075)
        }

        var parts: [(at: Double, pos: Double)] = [(startAt, 0.0)]
        if tokens.count >= 2 {
            for tok in tokens.dropFirst() {
                let edge = max(startAt, tok.time - 0.05)
                if tok.position > 0 && edge - parts.last!.at > 0.24 && duration - edge > 0.09 {
                    parts.append((edge, tok.position))
                }
            }
        }

        let charCount = Double(content.count)
        return parts.enumerated().map { (i, part) in
            let nextPos = (i + 1 < parts.count) ? parts[i + 1].pos : 1.0
            let nextAt = (i + 1 < parts.count) ? parts[i + 1].at : duration
            let span = clamp(charCount * (nextPos - part.pos) * 0.126, min: 0.34, max: 1.68)
            let until = min(nextAt, part.at + span)
            return LessonLineSegmentSchedule(startTime: part.at, endTime: until, startPosition: part.pos, endPosition: nextPos)
        }
    }

    private static func selectDisplayedHighlights(
        _ visible: [(ref: LessonReference, resolved: ResolvedReferenceGeometry, time: Double, pulse: Double)],
        units: [LessonSpeechUnit]
    ) -> [(ref: LessonReference, resolved: ResolvedReferenceGeometry, time: Double, pulse: Double)] {
        guard !visible.isEmpty else { return [] }
        let isPrimary: (LessonReference) -> Bool = { !$0.lineRanges.isEmpty || $0.isExplicit }
        guard visible.contains(where: { isPrimary($0.ref) }) else {
            return Array(visible.suffix(4))
        }
        let main = Array(visible.filter { isPrimary($0.ref) }.suffix(4))
        guard let latest = visible.last else { return main }
        if isPrimary(latest.ref) { return main }

        func clauseAt(_ t: Double) -> Int? {
            units.last(where: { $0.time <= t + 0.046 })?.clause
        }
        let latestClause = clauseAt(latest.time)
        let extra = visible.filter { !isPrimary($0.ref) && clauseAt($0.time) == latestClause }
        let dropCount = max(0, extra.count + main.count - 4)
        return main + extra.dropFirst(min(extra.count, dropCount))
    }

    private static func clamp(_ v: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(hi, Swift.max(lo, v))
    }
}
