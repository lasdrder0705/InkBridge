import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

/// 在规范化朗读稿上切换系统音色。每段都保留在整句中的位置，便于暂停续播和逐词指图。
public struct LessonSystemSpeechRun: Sendable, Equatable {
    public let text: String
    public let utf16Offset: Int
    public let isSpelling: Bool

    /// 单字母拼读基础语速上限：兼顾美式字母发音清晰度与讲题节奏。
    public static let spellingBaseRate: Float = 0.46

    public init(text: String, utf16Offset: Int, isSpelling: Bool) {
        self.text = text
        self.utf16Offset = utf16Offset
        self.isSpelling = isSpelling
    }

    /// 拼读段对应的大写英文字母（每条拼读段仅含一个英文字母，避免多字母连读吞音）。
    public var spellingLetter: Character? {
        guard isSpelling else { return nil }
        for scalar in text.uppercased().unicodeScalars where scalar.value >= 65 && scalar.value <= 90 {
            return Character(scalar)
        }
        return nil
    }

    /// 该拼读段末尾是否携带中英文停顿标点（如 `"x，"`、`"y。"`）。
    public var hasTrailingPunctuation: Bool {
        isSpelling && text.utf16.count > 1
    }

    // 归一化器已将几何点名拆成 A B C、将 x1 拆成 x 一。只匹配独立字母，
    // 跳过网址、保留的专词及编码；每个几何字母独立成段，防止相邻字母连读吞音。
    private static let spelling = try! NSRegularExpression(
        pattern: #"https?://[^\s，。；、！？]+|(?<![A-Za-z0-9_#])([A-Za-z](?:[ \t]+[A-Za-z])*)(?![A-Za-z0-9_])[，、。；：！？,.!?:;]*"#,
        options: [.caseInsensitive]
    )

    public static func split(_ spokenText: String) -> [Self] {
        let ns = spokenText as NSString
        var runs: [Self] = []
        var cursor = 0
        func appendNonSpelling(until end: Int) {
            guard end > cursor else { return }
            let text = ns.substring(with: NSRange(location: cursor, length: end - cursor))
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runs.append(Self(text: text, utf16Offset: cursor, isSpelling: false))
            }
            cursor = end
        }
        let fullRange = NSRange(location: 0, length: ns.length)
        for match in spelling.matches(in: spokenText, range: fullRange) where match.range(at: 1).location != NSNotFound {
            appendNonSpelling(until: match.range.location)
            let lettersRange = match.range(at: 1)
            let matchEnd = NSMaxRange(match.range)
            var letterPositions: [Int] = []
            for idx in lettersRange.location..<NSMaxRange(lettersRange) {
                let unit = ns.character(at: idx)
                if (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) {
                    letterPositions.append(idx)
                }
            }
            for (i, pos) in letterPositions.enumerated() {
                let endPos = (i + 1 == letterPositions.count) ? matchEnd : (pos + 1)
                let piece = ns.substring(with: NSRange(location: pos, length: endPos - pos))
                runs.append(Self(text: piece, utf16Offset: pos, isSpelling: true))
            }
            cursor = matchEnd
        }
        appendNonSpelling(until: ns.length)
        return runs
    }

    /// 计算相邻朗读段的前后停顿：
    /// - 相邻不同字母（如 M N、D B N）：单字母 utterance 已自带 ~220ms 尾静音，不额外叠加停顿以保持紧凑清晰；
    /// - 相邻重复字母（如 C C）：追加 40ms 柔和气口防止叠粘；
    /// - 中英切换或标点边界：保留轻量气口保护起音与清擦音尾音。
    public static func utteranceDelays(at index: Int, in runs: [Self]) -> (pre: TimeInterval, post: TimeInterval) {
        guard index >= 0, index < runs.count else { return (0.01, 0.03) }
        let run = runs[index]
        let prev = index > 0 ? runs[index - 1] : nil
        let next = index + 1 < runs.count ? runs[index + 1] : nil

        let contiguousAfterSpelling = run.isSpelling
            && (prev?.isSpelling == true)
            && !(prev?.hasTrailingPunctuation ?? false)
        let contiguousBeforeSpelling = run.isSpelling
            && (next?.isSpelling == true)
            && !run.hasTrailingPunctuation

        let pre: TimeInterval = contiguousAfterSpelling ? 0.0 : 0.01
        let post: TimeInterval
        if contiguousBeforeSpelling {
            post = (run.spellingLetter == next?.spellingLetter) ? 0.04 : 0.0
        } else if run.hasTrailingPunctuation {
            post = 0.04
        } else {
            post = 0.03
        }
        return (pre, post)
    }

    /// 美式英语字母读名（不使用 `ː` 长音符，避免 Apple 语音合成器把 /i/ 拉成双音节）。
    public static let letterIPA: [Character: String] = [
        "A": "eɪ", "B": "bi", "C": "si", "D": "di", "E": "i", "F": "ɛf",
        "G": "dʒi", "H": "eɪtʃ", "I": "aɪ", "J": "dʒeɪ", "K": "keɪ", "L": "ɛl",
        "M": "ɛm", "N": "ɛn", "O": "oʊ", "P": "pi", "Q": "kju", "R": "ɑɹ",
        "S": "ɛs", "T": "ti", "U": "ju", "V": "vi", "W": "ˈdʌbəlju",
        "X": "ɛks", "Y": "waɪ", "Z": "zi"
    ]

    #if canImport(AVFoundation)
    /// 保持字符串的 UTF-16 长度不变。音标是语音属性，不会替换字幕，也不影响回调位置。
    public func makeUtterance(primaryVoice: AVSpeechSynthesisVoice?, spellingVoice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        guard isSpelling, let spellingVoice else {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = primaryVoice
            return utterance
        }
        let spelled = text.uppercased()
        let attributed = NSMutableAttributedString(string: spelled)
        let ipaKey = NSAttributedString.Key(rawValue: AVSpeechSynthesisIPANotationAttribute)
        let nsSpelled = spelled as NSString
        for i in 0..<nsSpelled.length {
            guard let scalar = UnicodeScalar(nsSpelled.character(at: i)) else { continue }
            let ch = Character(scalar)
            guard let ipa = Self.letterIPA[ch] else { continue }
            attributed.addAttribute(ipaKey, value: ipa, range: NSRange(location: i, length: 1))
        }
        let utterance = AVSpeechUtterance(attributedString: attributed)
        utterance.voice = spellingVoice
        return utterance
    }
    #endif
}
