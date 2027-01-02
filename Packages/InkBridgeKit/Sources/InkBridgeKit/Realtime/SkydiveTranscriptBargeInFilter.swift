import Foundation

// MARK: - Skydive 延迟打断有效转写过滤器（防走动声、细小噪音与扬声器自听回声误打断）

/// 统一校验语音转文字（STT）结果是否构成可发送且可触发打断的有效人类语音指令：
/// 1. 剥离 SenseVoice 非语音标签（`<|nospeech|>`、`<|BGM|>`、`<|Laughter|>`、`<|Cough|>` 等）、空白与纯标点；
/// 2. 当 Skydive 正处于操作执行或播报在途时，过滤环境噪音幻觉出的孤立单字语气拟声词（`嗯/啊/哦/呃/唔/嘶/哈` 等），
///    同时完整放行真实短指令（`停/停下/换/不对/擦掉/继续/重画` 等）；
/// 3. 在非硬件 VPIO 播音回声窗口内，过滤与当前 AI 播报正文高度重合的扬声器自听回声。
public enum SkydiveTranscriptBargeInFilter: Sendable {
    /// 非语音标签正则（覆盖 SenseVoice / Whisper 常见事件标记）。
    private static let nonSpeechTagRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"<\|[^|>]+\|>"#, options: [.caseInsensitive])
    }()

    /// 在途操作/播音期间容易由走动声、翻页声或细小环境噪音幻觉出的孤立拟声/语气单字。
    /// 严禁收入真实短指令字（如「停」「换」「擦」「写」「画」「对」「好」「行」「不」等）。
    private static let ambientNoiseInterjections: Set<String> = [
        "嗯", "啊", "哦", "呃", "唔", "嘶", "哈", "唉", "诶", "哎", "哼", "咳", "呵", "噢", "额",
        "uh", "um", "ah", "oh", "eh", "mm", "hm", "hmm", "ha"
    ]

    /// 规范化并判定原始 STT 文本是否为可发送/可触发延迟打断的有效语音指令；无效或噪音/回声返回 `nil`。
    public static func normalizedValidUtterance(
        _ rawText: String,
        isOperationOrPlaybackActive: Bool,
        recentAssistantSpokenText: String? = nil,
        isWithinEchoWindow: Bool = false
    ) -> String? {
        let stripped = stripNonSpeechTags(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }

        let core = normalizeComparableCore(stripped)
        guard !core.isEmpty else { return nil }

        if isOperationOrPlaybackActive && isAmbientNoiseInterjection(core) {
            return nil
        }

        if isWithinEchoWindow,
           let spoken = recentAssistantSpokenText,
           !spoken.isEmpty,
           isSpeakerSelfEcho(normalizedCandidateCore: core, assistantSpokenText: spoken) {
            return nil
        }

        return stripped
    }

    /// 判断去标点后的核心文本是否为环境噪音幻觉出的孤立单字语气拟声词。
    public static func isAmbientNoiseInterjection(_ normalizedCore: String) -> Bool {
        let lower = normalizedCore.lowercased()
        guard !lower.isEmpty else { return true }
        if ambientNoiseInterjections.contains(lower) {
            return true
        }
        return false
    }

    /// 判断候选文本是否为播音期间/刚结束窗口内的扬声器自听回声（≥2 有效字符且包含于当前 AI 播报正文）。
    public static func isSpeakerSelfEcho(
        normalizedCandidateCore: String,
        assistantSpokenText: String
    ) -> Bool {
        guard normalizedCandidateCore.count >= 2 else { return false }
        let spokenCore = normalizeComparableCore(stripNonSpeechTags(assistantSpokenText))
        guard !spokenCore.isEmpty else { return false }
        return spokenCore.contains(normalizedCandidateCore)
    }

    private static func stripNonSpeechTags(_ text: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return nonSpeechTagRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
    }

    private static func normalizeComparableCore(_ text: String) -> String {
        let stripSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
            .union(.controlCharacters)
        return text.unicodeScalars
            .filter { !stripSet.contains($0) }
            .map { String($0).lowercased() }
            .joined()
    }
}
