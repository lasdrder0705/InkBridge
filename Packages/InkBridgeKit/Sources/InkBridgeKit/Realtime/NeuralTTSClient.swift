import AVFoundation
import Foundation

// MARK: - 实时语音多通道神经 TTS 路由、口语数学清洗与端侧高品音色优选

/// 实时语音合成引擎类型。
public enum NeuralTTSProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// 免费本地端侧 NeuTTS Mini 1 神经语音（零 API 费用、零网络依赖、24kHz 流式 PCM）。
    case neuTTSLocal = "neutts"
    /// 免费本地 Apple 神经 / 优质 / 增强中文语音（零 API 费用、零网络依赖）。
    case systemLocal = "system"
    /// Google Gemini 原生高拟人神经 TTS（`gemini-2.5-flash-preview-tts` / `gemini-3.8-flash-tts`，输出 24kHz PCM16）。
    case gemini = "gemini"
    /// OpenAI 兼容 `/audio/speech` 神经 TTS（`gpt-4o-mini-tts` / `tts-1`，优先 24kHz PCM16 并兼容 MP3/WAV 解码）。
    case openAI = "openai"
    /// DeepSeek 官方 24kHz 流式 TTS（`/v1/tools/tts`）。
    case deepSeek = "deepseek"

    public var isPaidCloudAPI: Bool {
        self != .systemLocal && self != .neuTTSLocal
    }

    public var displayName: String {
        switch self {
        case .neuTTSLocal: return "NeuTTS 本地神经人声"
        case .systemLocal: return "系统增强人声"
        case .gemini: return "Gemini 神经人声"
        case .openAI: return "OpenAI 神经人声"
        case .deepSeek: return "DeepSeek 神经人声"
        }
    }
}

/// 统一 AI 池中自动检测到的只读云端 TTS 凭据（严禁修改用户 Keychain 或默认设置）。
public struct NeuralTTSCredential: Equatable, Hashable, Sendable {
    public var profileID: UUID?
    public var profileName: String
    public var provider: NeuralTTSProviderKind
    public var baseURL: String
    public var apiKey: String
    public var authMode: AIAuthMode
    public var preferredModel: String?

    public init(
        profileID: UUID? = nil,
        profileName: String,
        provider: NeuralTTSProviderKind,
        baseURL: String,
        apiKey: String,
        authMode: AIAuthMode = .auto,
        preferredModel: String? = nil
    ) {
        self.profileID = profileID
        self.profileName = profileName
        self.provider = provider
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authMode = authMode
        let trimmedModel = preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredModel = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
    }

    public var isUsable: Bool {
        guard provider.isPaidCloudAPI, !baseURL.isEmpty else { return false }
        if authMode == .none { return true }
        if !apiKey.isEmpty { return true }
        return UnifiedAIServiceStore.isLoopbackURL(baseURL)
    }

    /// 过滤已知不支持 `/audio/speech` 的纯文本/编程专用 OpenAI 兼容网关（如 Kimi Code / Moonshot / Anthropic）。
    public static func isTTSCapableOpenAIEndpoint(baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? AIProtocolKind.openai.defaultBaseURL : trimmed
        guard let url = URL(string: effective),
              let host = url.host?.lowercased() else { return false }
        let lowerPath = url.path.lowercased()
        if lowerPath.contains("/coding") || host.contains("kimi") || host.contains("moonshot") {
            return false
        }
        let nonTTSHosts = [
            "api.kimi.com",
            "api.kimi.ai",
            "api.moonshot.cn",
            "api.anthropic.com",
            "api.deepseek.com",
            "generativelanguage.googleapis.com"
        ]
        if nonTTSHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            return false
        }
        return true
    }
}

/// 音色预设条目（用于设置页选择器与向后兼容 `AIRealtimeVoiceRoleBinding.voiceName` 持久化）。
public struct NeuralTTSVoicePreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let provider: NeuralTTSProviderKind
    public let remoteVoiceID: String

    public var isPaidCloud: Bool { provider.isPaidCloudAPI }

    public init(
        id: String,
        title: String,
        subtitle: String,
        provider: NeuralTTSProviderKind,
        remoteVoiceID: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.provider = provider
        self.remoteVoiceID = remoteVoiceID
    }

    /// 免费本地预设（默认零 API 费用，优先 NeuTTS 本地神经语音，彻底摒弃压缩 Tingting）。
    public static let freePresets: [NeuralTTSVoicePreset] = [
        .init(
            id: "auto",
            title: "自动优选",
            subtitle: "优先 NeuTTS 本地神经人声（未装自动回退系统人声）",
            provider: .neuTTSLocal,
            remoteVoiceID: "auto"
        ),
        .init(
            id: "neutts:lin",
            title: "NeuTTS · 林清（女声）",
            subtitle: "默认推荐 · 离线降噪清润中文人声",
            provider: .neuTTSLocal,
            remoteVoiceID: "lin"
        ),
        .init(
            id: "neutts:jun",
            title: "NeuTTS · 俊朗（男声）",
            subtitle: "离线降噪沉稳讲解男声",
            provider: .neuTTSLocal,
            remoteVoiceID: "jun"
        ),
        .init(
            id: "neutts:wei",
            title: "NeuTTS · 温和（男声）",
            subtitle: "离线自然温和中文男声",
            provider: .neuTTSLocal,
            remoteVoiceID: "wei"
        ),
        .init(
            id: "system:female",
            title: "系统自然女声",
            subtitle: "优选本地神经 / 优质女声",
            provider: .systemLocal,
            remoteVoiceID: "female"
        ),
        .init(
            id: "system:male",
            title: "系统自然男声",
            subtitle: "优选本地神经 / 优质男声",
            provider: .systemLocal,
            remoteVoiceID: "male"
        )
    ]

    /// 付费 API 神经音色预设（仅在用户主动开启「允许使用付费 API 语音」后可用）。
    public static let paidCloudPresets: [NeuralTTSVoicePreset] = [
        // Google Gemini 原生神经 TTS
        .init(id: "gemini:Aoede", title: "Gemini · Aoede", subtitle: "清润自然女声", provider: .gemini, remoteVoiceID: "Aoede"),
        .init(id: "gemini:Kore", title: "Gemini · Kore", subtitle: "知性沉静女声", provider: .gemini, remoteVoiceID: "Kore"),
        .init(id: "gemini:Leda", title: "Gemini · Leda", subtitle: "温暖亲切女声", provider: .gemini, remoteVoiceID: "Leda"),
        .init(id: "gemini:Zephyr", title: "Gemini · Zephyr", subtitle: "轻快明朗女声", provider: .gemini, remoteVoiceID: "Zephyr"),
        .init(id: "gemini:Puck", title: "Gemini · Puck", subtitle: "自然活力男声", provider: .gemini, remoteVoiceID: "Puck"),
        .init(id: "gemini:Charon", title: "Gemini · Charon", subtitle: "沉稳磁性男声", provider: .gemini, remoteVoiceID: "Charon"),
        // OpenAI 兼容神经 TTS
        .init(id: "openai:coral", title: "OpenAI · Coral", subtitle: "温暖对话女声", provider: .openAI, remoteVoiceID: "coral"),
        .init(id: "openai:nova", title: "OpenAI · Nova", subtitle: "清亮流畅女声", provider: .openAI, remoteVoiceID: "nova"),
        .init(id: "openai:onyx", title: "OpenAI · Onyx", subtitle: "沉稳清晰男声", provider: .openAI, remoteVoiceID: "onyx"),
        // DeepSeek 官方流式 TTS
        .init(id: "deepseek:stella", title: "DeepSeek · Stella", subtitle: "自然女声", provider: .deepSeek, remoteVoiceID: "stella"),
        .init(id: "deepseek:tide", title: "DeepSeek · Tide", subtitle: "沉稳男声", provider: .deepSeek, remoteVoiceID: "tide")
    ]

    public static let allBuiltInPresets: [NeuralTTSVoicePreset] = freePresets + paidCloudPresets

    public static func preset(id: String) -> NeuralTTSVoicePreset? {
        allBuiltInPresets.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }
}

/// 解析持久化 `voiceName` 字符串后的语义目标（完全向下兼容历史裸音色名）。
public enum NeuralTTSVoiceSelection: Equatable, Hashable, Sendable {
    case auto
    case neuTTS(voiceID: String)
    case systemAuto
    case systemFemale
    case systemMale
    case systemVoiceIdentifier(String)
    case gemini(voiceName: String)
    case openAI(voiceName: String)
    case deepSeek(voiceName: String)

    private static let knownNeuTTSVoices: Set<String> = ["lin", "jun", "wei"]

    private static let knownGeminiVoices: [String: String] = [
        "aoede": "Aoede",
        "kore": "Kore",
        "leda": "Leda",
        "zephyr": "Zephyr",
        "puck": "Puck",
        "charon": "Charon",
        "fenrir": "Fenrir",
        "orus": "Orus",
        "sulafat": "Sulafat"
    ]

    private static let knownOpenAIVoices: Set<String> = [
        "alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse"
    ]

    private static let knownDeepSeekVoices: Set<String> = ["stella", "tide"]

    public static func parse(_ rawVoiceName: String?) -> NeuralTTSVoiceSelection {
        let trimmed = rawVoiceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return .auto }
        let lower = trimmed.lowercased()

        if lower == "auto" { return .auto }
        if lower == "neutts" || lower == "neutts:auto" { return .neuTTS(voiceID: "lin") }
        if lower.hasPrefix("neutts:") {
            let v = String(trimmed.dropFirst("neutts:".count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .neuTTS(voiceID: knownNeuTTSVoices.contains(v) ? v : "lin")
        }
        if lower == "system" || lower == "system:auto" { return .systemAuto }
        if lower == "system:female" { return .systemFemale }
        if lower == "system:male" { return .systemMale }

        if lower.hasPrefix("system-id:") {
            let rawID = String(trimmed.dropFirst("system-id:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return rawID.isEmpty ? .systemAuto : .systemVoiceIdentifier(rawID)
        }
        if lower.hasPrefix("gemini:") {
            let v = String(trimmed.dropFirst("gemini:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .gemini(voiceName: normalizedGeminiVoice(v))
        }
        if lower.hasPrefix("openai:") {
            let v = String(trimmed.dropFirst("openai:".count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .openAI(voiceName: knownOpenAIVoices.contains(v) ? v : "coral")
        }
        if lower.hasPrefix("deepseek:") {
            let v = String(trimmed.dropFirst("deepseek:".count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return .deepSeek(voiceName: knownDeepSeekVoices.contains(v) ? v : "stella")
        }

        // 向下兼容历史裸音色名（如 "Kore" / "Aoede" / "alloy" / "stella" / Apple 完整 identifier）
        if let gem = knownGeminiVoices[lower] {
            return .gemini(voiceName: gem)
        }
        if knownOpenAIVoices.contains(lower) {
            return .openAI(voiceName: lower)
        }
        if knownDeepSeekVoices.contains(lower) {
            return .deepSeek(voiceName: lower)
        }
        if lower.hasPrefix("com.apple.") {
            return .systemVoiceIdentifier(trimmed)
        }
        return .auto
    }

    public var isExplicitlyLocalNeuTTS: Bool {
        if case .neuTTS = self { return true }
        return false
    }

    public var resolvedNeuTTSVoiceID: String? {
        if case .neuTTS(let voiceID) = self {
            return "neutts:\(voiceID)"
        }
        return nil
    }

    public var isExplicitlyLocalSystem: Bool {
        switch self {
        case .systemAuto, .systemFemale, .systemMale, .systemVoiceIdentifier:
            return true
        default:
            return false
        }
    }

    public var isExplicitlyPaidCloud: Bool {
        switch self {
        case .gemini, .openAI, .deepSeek:
            return true
        default:
            return false
        }
    }

    public var preferredCloudProvider: NeuralTTSProviderKind? {
        switch self {
        case .gemini: return .gemini
        case .openAI: return .openAI
        case .deepSeek: return .deepSeek
        default: return nil
        }
    }

    /// 为原生 `GeminiLiveTransport` 清洗合法的预置音色名（避免把 `system:auto` / `gemini:Aoede` 透传给服务端导致报错）。
    public static func sanitizedGeminiLiveVoice(from rawVoiceName: String?) -> String {
        switch parse(rawVoiceName) {
        case .gemini(let voiceName):
            return normalizedGeminiVoice(voiceName)
        default:
            return "Kore"
        }
    }

    /// 为原生 `OpenAIRealtimeTransport` 清洗合法的预置音色名。
    public static func sanitizedOpenAIRealtimeVoice(from rawVoiceName: String?) -> String {
        switch parse(rawVoiceName) {
        case .openAI(let voiceName):
            return knownOpenAIVoices.contains(voiceName.lowercased()) ? voiceName.lowercased() : "alloy"
        default:
            return "alloy"
        }
    }

    /// 用于设置页展示当前已选音色标题。
    public static func displayTitle(
        for rawVoiceName: String?,
        allowPaidCloudTTS: Bool,
        installedVoices: [LocalSpeechVoiceDescriptor] = []
    ) -> String {
        let parsed = parse(rawVoiceName)
        if !allowPaidCloudTTS && parsed.isExplicitlyPaidCloud {
            return "自动优选（仅免费）"
        }
        switch parsed {
        case .auto:
            return allowPaidCloudTTS ? "自动优选（云端/本地）" : "自动优选（免费人声）"
        case .neuTTS(let voiceID):
            return NeuralTTSVoicePreset.preset(id: "neutts:\(voiceID)")?.title
                ?? LocalTTSVoicePreset.preset(id: "neutts:\(voiceID)")?.title
                ?? "NeuTTS · \(voiceID)"
        case .systemAuto:
            return "系统自动优选"
        case .systemFemale:
            return "系统自然女声"
        case .systemMale:
            return "系统自然男声"
        case .systemVoiceIdentifier(let id):
            if let matched = installedVoices.first(where: { $0.identifier == id }) {
                return matched.displayTitle
            }
            return "系统指定人声"
        case .gemini(let voice):
            return NeuralTTSVoicePreset.preset(id: "gemini:\(voice)")?.title ?? "Gemini · \(voice)"
        case .openAI(let voice):
            return NeuralTTSVoicePreset.preset(id: "openai:\(voice)")?.title ?? "OpenAI · \(voice.capitalized)"
        case .deepSeek(let voice):
            return NeuralTTSVoicePreset.preset(id: "deepseek:\(voice)")?.title ?? "DeepSeek · \(voice.capitalized)"
        }
    }

    private static func normalizedGeminiVoice(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = knownGeminiVoices[trimmed.lowercased()] {
            return known
        }
        return trimmed.isEmpty ? "Aoede" : trimmed
    }
}

// MARK: - 端侧免费中文语音描述符与品质优选器（彻底淘汰盲选默认压缩 Tingting）

/// 端侧系统语音的纯值描述符（方便单测无硬件依赖验证排序策略）。
public struct LocalSpeechVoiceDescriptor: Identifiable, Equatable, Hashable, Sendable {
    public enum QualityTier: Int, Comparable, Sendable {
        case standard = 1
        case enhanced = 2
        case premium = 3
        case neural = 4

        public static func < (lhs: QualityTier, rhs: QualityTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var badgeText: String {
            switch self {
            case .neural: return "神经"
            case .premium: return "优质"
            case .enhanced: return "增强"
            case .standard: return "基础"
            }
        }
    }

    public enum GenderHint: Equatable, Hashable, Sendable {
        case unspecified
        case female
        case male
    }

    public var id: String { identifier }
    public let identifier: String
    public let name: String
    public let language: String
    public let qualityRawValue: Int
    public let gender: GenderHint

    public init(
        identifier: String,
        name: String,
        language: String,
        qualityRawValue: Int,
        gender: GenderHint = .unspecified
    ) {
        self.identifier = identifier
        self.name = name
        self.language = language
        self.qualityRawValue = qualityRawValue
        self.gender = gender
    }

    public init(voice: AVSpeechSynthesisVoice) {
        self.identifier = voice.identifier
        self.name = voice.name
        self.language = voice.language
        self.qualityRawValue = voice.quality.rawValue
        switch voice.gender {
        case .female:
            self.gender = .female
        case .male:
            self.gender = .male
        default:
            self.gender = Self.inferGenderHint(identifier: voice.identifier, name: voice.name)
        }
    }

    public var isEloquenceRobotic: Bool {
        identifier.lowercased().contains("eloquence")
    }

    public var isSiriOrGryphonNeural: Bool {
        let lower = identifier.lowercased()
        return lower.contains("gryphon-neural")
            || lower.contains("neural")
            || lower.contains("siri")
    }

    public var isCompact: Bool {
        let lower = identifier.lowercased()
        return lower.contains("compact") && !isSiriOrGryphonNeural
    }

    public var qualityTier: QualityTier {
        if isEloquenceRobotic { return .standard }
        if isSiriOrGryphonNeural { return .neural }
        if qualityRawValue >= AVSpeechSynthesisVoiceQuality.premium.rawValue { return .premium }
        if qualityRawValue >= AVSpeechSynthesisVoiceQuality.enhanced.rawValue { return .enhanced }
        let lower = identifier.lowercased()
        if lower.contains("premium") { return .premium }
        if lower.contains("enhanced") { return .enhanced }
        return .standard
    }

    public var isHighQuality: Bool {
        qualityTier >= .enhanced
    }

    public var displayTitle: String {
        let region: String
        let lowerLang = language.lowercased()
        if lowerLang.hasPrefix("zh-tw") {
            region = "台湾"
        } else if lowerLang.hasPrefix("zh-hk") {
            region = "粤语"
        } else {
            region = ""
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if region.isEmpty {
            return "\(cleanName) · \(qualityTier.badgeText)"
        }
        return "\(cleanName)（\(region)）· \(qualityTier.badgeText)"
    }

    public static func inferGenderHint(identifier: String, name: String) -> GenderHint {
        let probe = "\(identifier) \(name)".lowercased()
        let maleTokens = ["male", "li-mu", "limu", "yu-shu", "yushu", "yun", "kangkang", "yunjian", "yunxi", "eddy", "reed", "rocko", "grandpa", "声音1", "声音4"]
        let femaleTokens = ["female", "tingting", "ting-ting", "yue", "zoe", "lili", "linfei", "kexin", "shanshan", "meijia", "sinji", "flo", "sandy", "shelley", "grandma", "声音2", "声音3"]
        if maleTokens.contains(where: { probe.contains($0) }) && !probe.contains("female") {
            return .male
        }
        if femaleTokens.contains(where: { probe.contains($0) }) {
            return .female
        }
        return .unspecified
    }
}

/// 端侧自然韵律参数（按音色品质分层校准，避免加速压缩声发尖发飘）。
public struct LocalSpeechProsody: Equatable, Sendable {
    public let rate: Float
    public let pitchMultiplier: Float
    public let preUtteranceDelay: TimeInterval
    public let postUtteranceDelay: TimeInterval
    public let volume: Float

    public init(
        rate: Float,
        pitchMultiplier: Float,
        preUtteranceDelay: TimeInterval,
        postUtteranceDelay: TimeInterval,
        volume: Float = 1.0
    ) {
        self.rate = rate
        self.pitchMultiplier = pitchMultiplier
        self.preUtteranceDelay = preUtteranceDelay
        self.postUtteranceDelay = postUtteranceDelay
        self.volume = volume
    }

    public static func recommended(for tier: LocalSpeechVoiceDescriptor.QualityTier) -> LocalSpeechProsody {
        let base = AVSpeechUtteranceDefaultSpeechRate
        switch tier {
        case .neural, .premium:
            return LocalSpeechProsody(
                rate: base * 1.01,
                pitchMultiplier: 1.0,
                preUtteranceDelay: 0.015,
                postUtteranceDelay: 0.07
            )
        case .enhanced:
            return LocalSpeechProsody(
                rate: base * 1.00,
                pitchMultiplier: 1.01,
                preUtteranceDelay: 0.02,
                postUtteranceDelay: 0.08
            )
        case .standard:
            return LocalSpeechProsody(
                rate: base * 0.97,
                pitchMultiplier: 1.02,
                preUtteranceDelay: 0.025,
                postUtteranceDelay: 0.09
            )
        }
    }
}

/// 端侧中文语音智能排序与选择器：优先 Apple 神经 / 优质 / 增强普通话，严格回避 Eloquence 机械合成声。
public enum LocalChineseVoiceSelector {
    /// 获取当前设备全部可用中文语音（已过滤极机械的 Eloquence 引擎，按音质降序排列）。
    public static func installedChineseVoices() -> [LocalSpeechVoiceDescriptor] {
        let all = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .map(LocalSpeechVoiceDescriptor.init(voice:))
        return rankChineseVoices(all, preferredGender: nil)
    }

    /// 检查当前设备是否至少安装了一个增强/优质/神经中文语音。
    public static func hasHighQualityChineseVoice(in voices: [LocalSpeechVoiceDescriptor]? = nil) -> Bool {
        let pool = voices ?? installedChineseVoices()
        return pool.contains(where: \.isHighQuality)
    }

    /// 纯函数音质排序（单测可直接注入任意模拟列表验证排序）。
    public static func rankChineseVoices(
        _ voices: [LocalSpeechVoiceDescriptor],
        preferredGender: LocalSpeechVoiceDescriptor.GenderHint? = nil
    ) -> [LocalSpeechVoiceDescriptor] {
        let chinese = voices.filter { $0.language.lowercased().hasPrefix("zh") }
        let nonRobotic = chinese.filter { !$0.isEloquenceRobotic }
        let pool = nonRobotic.isEmpty ? chinese : nonRobotic
        return pool.sorted { lhs, rhs in
            let sL = score(lhs, preferredGender: preferredGender)
            let sR = score(rhs, preferredGender: preferredGender)
            if sL != sR { return sL > sR }
            return lhs.identifier < rhs.identifier
        }
    }

    /// 纯函数选择最优端侧语音描述符。
    public static func selectBestDescriptor(
        for selection: NeuralTTSVoiceSelection,
        from voices: [LocalSpeechVoiceDescriptor]
    ) -> LocalSpeechVoiceDescriptor? {
        if case .systemVoiceIdentifier(let targetID) = selection,
           let exact = voices.first(where: { $0.identifier == targetID }) {
            return exact
        }
        let preferredGender: LocalSpeechVoiceDescriptor.GenderHint?
        switch selection {
        case .systemFemale:
            preferredGender = .female
        case .systemMale:
            preferredGender = .male
        default:
            preferredGender = nil
        }
        return rankChineseVoices(voices, preferredGender: preferredGender).first
    }

    /// 返回可直接交给 `AVSpeechUtterance` 的实机语音实例及其描述符。
    public static func resolveSystemVoice(
        for rawVoiceName: String?
    ) -> (voice: AVSpeechSynthesisVoice?, descriptor: LocalSpeechVoiceDescriptor?) {
        let selection = NeuralTTSVoiceSelection.parse(rawVoiceName)
        let systemVoices = AVSpeechSynthesisVoice.speechVoices()
        let descriptors = systemVoices
            .filter { $0.language.lowercased().hasPrefix("zh") }
            .map(LocalSpeechVoiceDescriptor.init(voice:))

        if let picked = selectBestDescriptor(for: selection, from: descriptors),
           let liveVoice = systemVoices.first(where: { $0.identifier == picked.identifier })
               ?? AVSpeechSynthesisVoice(identifier: picked.identifier) {
            return (liveVoice, picked)
        }
        let fallback = AVSpeechSynthesisVoice(language: "zh-CN")
        return (fallback, fallback.map(LocalSpeechVoiceDescriptor.init(voice:)))
    }

    private static func score(
        _ voice: LocalSpeechVoiceDescriptor,
        preferredGender: LocalSpeechVoiceDescriptor.GenderHint?
    ) -> Int {
        var total = 0
        let lowerLang = voice.language.lowercased()
        let lowerID = voice.identifier.lowercased()

        // 1. 严惩 Eloquence 电子合成声
        if voice.isEloquenceRobotic {
            total -= 10_000
        }

        // 2. 语音品质核心权重：神经(Gryphon/Siri) > Premium 优质 > Enhanced 增强 > Standard 标准
        switch voice.qualityTier {
        case .neural:
            total += 4_200
            if lowerID.contains("premium") { total += 300 }
            else if lowerID.contains("enhanced") { total += 150 }
        case .premium:
            total += 3_600
        case .enhanced:
            total += 2_600
        case .standard:
            total += 600
        }

        // 3. 普通话地区权重（zh-CN / zh-Hans 优先于 zh-TW，明显优先于粤语 zh-HK）
        if lowerLang == "zh-cn" || lowerLang.hasPrefix("zh-hans") {
            total += 1_000
        } else if lowerLang.hasPrefix("zh-tw") {
            total += 450
        } else if lowerLang.hasPrefix("zh-hk") {
            total += 100
        }

        // 4. 同品质档位内偏好更自然的高清中文发音人（回避 super-compact / compact Tingting 盲选）
        if lowerID.contains("super-compact") {
            total -= 180
        } else if lowerID.contains("compact") && !voice.isSiriOrGryphonNeural {
            total -= 120
        }

        let preferredNames = ["linfei", "kexin", "yue", "zoe", "lili", "li-mu", "limu", "yu-shu", "yushu", "shanshan", "meijia"]
        if preferredNames.contains(where: { lowerID.contains($0) || voice.name.lowercased().contains($0) }) {
            total += 160
        }

        // 5. 用户显式指定男/女声偏好（在保证彻底排除 Eloquence 的前提下，优先满足用户指定的性别）
        if let preferredGender, preferredGender != .unspecified {
            let inferred = voice.gender != .unspecified
                ? voice.gender
                : LocalSpeechVoiceDescriptor.inferGenderHint(identifier: voice.identifier, name: voice.name)
            if inferred == preferredGender {
                total += 3_000
            } else if inferred != .unspecified {
                total -= 1_000
            }
        }

        return total
    }
}

// MARK: - 口语化数学朗读清洗器 & 安全 XML/SSML 转义

/// 将 Markdown、LaTeX 与数学符号清洗为自然中文口语表达，彻底避免机械逐字念标点或符号错读。
public enum SpokenMathTextNormalizer {
    /// 面向 NeuTTS Mini 1 本地中文引擎的专用规范化（根治独立字母与几何点名吞音/单位误读）。
    public static func normalizeForNeuTTS(_ rawText: String) -> String {
        NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(rawText)
    }

    /// 面向端侧系统语音兜底的规范化（拆分连续几何顶点防英文拼读，处理常见数学算符与坐标）。
    public static func normalizeForSystemVoiceFallback(_ rawText: String) -> String {
        NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(rawText)
    }

    /// XML / SSML 文本安全转义。
    public static func escapeXML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 16)
        for ch in text {
            switch ch {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&apos;")
            default: out.append(ch)
            }
        }
        return out
    }

    /// 将 AI 输出文本清洗为自然、流畅、可直接送入神经或系统 TTS 朗读的中文口语。
    public static func normalizeForSpeech(_ rawText: String) -> String {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 1. 去除 Markdown 代码围栏与行内样式标记
        text = replaceRegex(text, pattern: #"```[\s\S]*?```"#, template: " ")
        text = replaceRegex(text, pattern: #"\[([^\]]+)\]\([^\)]+\)"#, template: "$1")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "~~", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = replaceRegex(text, pattern: #"(?m)^\s{0,3}#{1,6}\s+"#, template: "")
        text = replaceRegex(text, pattern: #"(?m)^\s*[-*•]\s+"#, template: "")

        // 2. 剥离 LaTeX 环境、排版控制命令与公式定界符（严格防贪婪误吞正文与前缀误切箭头）
        text = MathInkParser.repairControlEscapedLatex(text)
        // 2.1 若 cases/aligned/gather/split 等环境内无 `\\`，仅含 JSON 单反斜杠退化来的 `\ `，先在环境内部补逗号停顿防止相邻数字粘连
        if let envBlockRx = try? NSRegularExpression(
            pattern: #"\\begin\{(cases|dcases|rcases|aligned|align\*?|gather\*?|split|array)\}([\s\S]*?)(?:\\end\{\1\}|$)"#
        ) {
            let ns = text as NSString
            let matches = envBlockRx.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let bodyRange = m.range(at: 2)
                let body = ns.substring(with: bodyRange)
                if !body.contains("\\\\"), body.contains("\\ "), let swiftRange = Range(bodyRange, in: text) {
                    let fixed = replaceRegex(body, pattern: #"\\[ \t]+"#, template: "，")
                    text.replaceSubrange(swiftRange, with: fixed)
                }
            }
        }
        // 2.2 仅对 array/tabular/alignat 消费列格式 `{...}`，绝不误吞 `\begin{cases}{x+1}=0` 中的正文花括号
        text = replaceRegex(text, pattern: #"\\begin\{(?:array|tabular|alignat\*?|alignedat\*?)\}(?:\[[tbc]\])?\{[^{}]*\}"#, template: " ")
        text = replaceRegex(text, pattern: #"\\begin\{[^{}]*\}(?:\[[tbc]\])?"#, template: " ")
        text = replaceRegex(text, pattern: #"\\end\{[^{}]*\}"#, template: " ")
        // 2.3 `\\` 行间距 `[...]` 仅消费合法 TeX 长度，绝不误吞后续区间 `[a, b]`
        text = replaceRegex(
            text,
            pattern: #"\\\\(?:\*)?(?:\[\s*[-+]?(?:\d+(?:\.\d*)?|\.\d+)\s*(?:pt|em|ex|mm|cm|in|px|pc|bp|dd|cc|sp|mu)?\s*\])?"#,
            template: "，"
        )
        // 2.4 展开文本/字体/方框/修饰命令（支持多层嵌套）
        for _ in 0..<3 {
            let next = replaceRegex(
                text,
                pattern: #"\\(?:text|textrm|textbf|textit|textsf|texttt|mathrm|mathbf|mathit|mathbb|mathcal|mathfrak|mathscr|boldsymbol|bm|operatorname\*?|boxed|fbox|overline|underline|vec|overrightarrow|overleftarrow|overleftrightarrow|hat|widehat|tilde|widetilde|bar)\{([^{}]*)\}"#,
                template: "$1"
            )
            if next == text { break }
            text = next
        }
        text = replaceRegex(text, pattern: #"\\(?:color|label|cline)\{[^{}]*\}"#, template: "")
        text = text.replacingOccurrences(of: "&", with: " ")
        // 2.5 仅剥离数学公式定界符（保护转义 `\$` 与单美元货币，且在 `\\` 之后剥离 `\[`/`\]`/`\(`/`\)`）
        text = text.replacingOccurrences(of: "$$", with: "")
        text = text.replacingOccurrences(of: "\\(", with: "")
        text = text.replacingOccurrences(of: "\\)", with: "")
        text = text.replacingOccurrences(of: "\\[", with: "")
        text = text.replacingOccurrences(of: "\\]", with: "")
        text = replaceRegex(text, pattern: #"(?<!\\)\$((?:\\\$|[^$\n])+?)(?<!\s)\$(?![0-9])"#, template: "$1")
        text = text.replacingOccurrences(of: "\\$", with: "$")
        text = replaceRegex(text, pattern: #"\^\{\\circ\}|\^\\circ"#, template: "度")
        text = replaceRegex(text, pattern: #"\\not\s*="#, template: "不等于")
        text = replaceRegex(text, pattern: #"\\not\s*\\in(?![A-Za-z])"#, template: "不属于")

        // 3. LaTeX 分式与根式（\frac{a}{b} → b分之a，\sqrt[n]{x} → n次根号x，\sqrt{x} → 根号x）
        for _ in 0..<3 {
            let next = replaceRegex(text, pattern: #"\\(?:d|t|c)?frac\{([^{}]+)\}\{([^{}]+)\}"#, template: "$2分之$1")
            if next == text { break }
            text = next
        }
        text = replaceRegex(text, pattern: #"\\sqrt\[([^\[\]]+)\]\{([^{}]+)\}"#, template: "$1次根号$2")
        text = replaceRegex(text, pattern: #"\\sqrt\{([^{}]+)\}"#, template: "根号$1")
        text = replaceRegex(text, pattern: #"√\(([^()]+)\)"#, template: "根号$1")
        text = text.replacingOccurrences(of: "√", with: "根号")

        // 4. 线段长度与绝对值：|AB| → AB的长度，|x| → x的绝对值
        text = replaceRegex(text, pattern: #"\|([A-Z]{2})\|"#, template: "$1的长度")
        text = replaceRegex(text, pattern: #"\|([^|\n]{1,12})\|"#, template: "$1的绝对值")

        // 5. 整词匹配替换全部 LaTeX 命令（杜绝 \left/\right 误切 \rightarrow/\leftarrow/\leftrightarrow），再映射 Unicode 数学符号
        let latexSpokenMap: [String: String] = [
            "alpha": "阿尔法", "beta": "贝塔", "gamma": "伽马",
            "delta": "德尔塔", "Delta": "德尔塔", "epsilon": "伊普西龙", "varepsilon": "伊普西龙",
            "theta": "西塔", "vartheta": "西塔", "kappa": "卡帕", "lambda": "兰姆达",
            "mu": "缪", "nu": "纽", "omega": "欧米伽", "Omega": "欧米伽",
            "pi": "派", "rho": "柔", "sigma": "西格玛", "tau": "陶", "phi": "斐", "varphi": "斐",
            "infty": "无穷大",
            "leq": "小于等于", "le": "小于等于", "leqslant": "小于等于",
            "geq": "大于等于", "ge": "大于等于", "geqslant": "大于等于",
            "neq": "不等于", "ne": "不等于", "approx": "约等于", "equiv": "恒等于",
            "sim": "相似于", "simeq": "相似于", "cong": "全等于", "propto": "正比于",
            "times": "乘以", "cdot": "乘", "div": "除以", "pm": "正负", "mp": "负正",
            "Rightarrow": "推出", "implies": "推出", "Leftarrow": "由", "impliedby": "由",
            "Leftrightarrow": "等价于", "iff": "等价于",
            "rightarrow": "到", "longrightarrow": "到", "to": "趋近于",
            "leftarrow": "来自", "longleftarrow": "来自", "leftrightarrow": "等价于", "mapsto": "映射到",
            "therefore": "所以", "because": "因为",
            "in": "属于", "notin": "不属于",
            "subset": "包含于", "subseteq": "包含于", "supset": "包含", "supseteq": "包含",
            "cup": "并", "cap": "交", "emptyset": "空集", "varnothing": "空集",
            "forall": "对任意", "exists": "存在", "nexists": "不存在",
            "land": "且", "wedge": "且", "lor": "或", "vee": "或", "lnot": "非", "neg": "非",
            "angle": "角", "measuredangle": "角", "triangle": "三角形",
            "perp": "垂直于", "parallel": "平行于", "circ": "度", "degree": "度",
            "sum": "求和", "int": "积分", "prod": "连乘", "partial": "偏",
            "cdots": "等等", "ldots": "等等", "dots": "等等",
            "quad": " ", "qquad": " ", "enspace": " ",
            "displaystyle": "", "textstyle": "", "scriptstyle": "", "limits": "", "nolimits": "",
            "hline": "", "nonumber": "", "notag": ""
        ]
        let sizingSpokenDrop: Set<String> = [
            "left", "right", "middle", "big", "Big", "bigg", "Bigg",
            "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr"
        ]
        if let cmdRx = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)"#) {
            let ns = text as NSString
            let matches = cmdRx.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = ""
                rebuilt.reserveCapacity(text.count)
                var cursor = 0
                for m in matches {
                    let full = m.range(at: 0)
                    let name = ns.substring(with: m.range(at: 1))
                    if full.location > cursor {
                        rebuilt.append(ns.substring(with: NSRange(location: cursor, length: full.location - cursor)))
                    }
                    var nextCursor = full.location + full.length
                    if sizingSpokenDrop.contains(name) {
                        // 消费 \left. / \right. 后的不可见占位点
                        if nextCursor < ns.length, ns.substring(with: NSRange(location: nextCursor, length: 1)) == "." {
                            nextCursor += 1
                        }
                    } else if let spoken = latexSpokenMap[name] {
                        rebuilt.append(spoken)
                    } else if ["sin", "cos", "tan", "cot", "log", "ln", "lg", "lim", "max", "min", "exp", "det", "gcd", "mod"].contains(name) {
                        rebuilt.append(name)
                    }
                    cursor = nextCursor
                }
                if cursor < ns.length {
                    rebuilt.append(ns.substring(from: cursor))
                }
                text = rebuilt
            }
        }
        text = text
            .replacingOccurrences(of: "\\|", with: "平行于")
            .replacingOccurrences(of: "\\,", with: " ")
            .replacingOccurrences(of: "\\;", with: " ")
            .replacingOccurrences(of: "\\:", with: " ")
            .replacingOccurrences(of: "\\!", with: "")

        let symbolReplacements: [(String, String)] = [
            ("<==>", "等价于"), ("<=>", "等价于"), ("⇔", "等价于"),
            ("==>", "推出"), ("=>", "推出"), ("⇒", "推出"),
            ("<=", "小于等于"), (">=", "大于等于"), ("!=", "不等于"),
            ("≤", "小于等于"), ("≥", "大于等于"), ("≠", "不等于"), ("≈", "约等于"),
            ("±", "正负"), ("×", "乘以"), ("÷", "除以"), ("∞", "无穷大"),
            ("→", "到"), ("⊥", "垂直于"), ("∥", "平行于"), ("∠", "角"), ("△", "三角形"),
            ("∴", "所以"), ("∵", "因为"),
            ("α", "阿尔法"), ("β", "贝塔"), ("γ", "伽马"), ("Δ", "德尔塔"),
            ("δ", "德尔塔"), ("θ", "西塔"), ("λ", "兰姆达"), ("π", "派"), ("ω", "欧米伽"),
            ("°", "度")
        ]
        for (src, dst) in symbolReplacements {
            text = text.replacingOccurrences(of: src, with: dst)
        }

        // 6. 行内斜杠数学分式（如 2b²/a、3/4、1/2 → a分之2b²、四分之三，避开 URL 与单位/缩写）
        text = replaceMathFractions(text)

        // 7. 幂次与上标（x² / x^2 → x的平方，x³ / x^3 → x的立方，x^n / x^{n+1} → x的n次方）
        text = replaceRegex(text, pattern: #"\^\{-1\}|\^-1|⁻¹"#, template: "的负一次方")
        text = replaceRegex(text, pattern: #"\^\{2\}|\^2|²"#, template: "的平方")
        text = replaceRegex(text, pattern: #"\^\{3\}|\^3|³"#, template: "的立方")
        text = replaceRegex(text, pattern: #"\^\{([^{}]+)\}"#, template: "的$1次方")
        text = replaceRegex(text, pattern: #"\^([A-Za-z0-9]+)"#, template: "的$1次方")

        // 7.5 清理已消费完毕的纯分组花括号（如 {x+1}=0 -> x+1=0），便于后续等号/加号口语化准确生效
        text = text.replacingOccurrences(of: "{", with: "")
        text = text.replacingOccurrences(of: "}", with: "")

        // 8. 数学等号、加号口语化（仅在数学表达式上下文中，不误伤普通中英文）
        text = replaceRegex(text, pattern: #"([A-Za-z0-9一-龥\)])\s*=\s*([A-Za-z0-9一-龥根负正\(])"#, template: "$1等于$2")
        text = replaceRegex(text, pattern: #"([A-Za-z0-9方])\s*\+\s*([A-Za-z0-9根])"#, template: "$1加$2")

        // 8.5 几何语境连续大写点名拆空格（如 `三角形ABC`/`角ABC`/`线段AD`/`线段ON` → `三角形 A B C`），
        // 避免系统中文语音把 `AM`/`AD`/`ON`/`CD` 错拼为英文单词，同时保留 `|AB|` → `AB的长度` 向后兼容。
        text = separateGeometricVertexRuns(text)

        // 9. 清理残余反斜杠与多余空白
        text = text.replacingOccurrences(of: "\\", with: "")
        text = replaceRegex(text, pattern: #"\s*\n+\s*"#, template: "，")
        text = replaceRegex(text, pattern: #"[ \t]+，"#, template: "，")
        text = replaceRegex(text, pattern: #"，[ \t]+"#, template: "，")
        text = replaceRegex(text, pattern: #"[ \t]{2,}"#, template: " ")
        text = replaceRegex(text, pattern: #"，{2,}"#, template: "，")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceMathFractions(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![A-Za-z0-9:/])([0-9]*[A-Za-z]?[²³]?(?:\^[0-9]+)?|[0-9]+)\s*/\s*([0-9]+|[A-Za-z])(?![A-Za-z0-9/])"#
        ) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let protectedPairs: Set<String> = ["i/o", "m/s", "km/h", "b/s", "kb/s", "mb/s", "gb/s", "a/b"]
        var result = input
        for match in matches.reversed() {
            guard match.numberOfRanges == 3 else { continue }
            let whole = ns.substring(with: match.range)
            if protectedPairs.contains(whole.lowercased().replacingOccurrences(of: " ", with: "")) {
                continue
            }
            let num = ns.substring(with: match.range(at: 1))
            let den = ns.substring(with: match.range(at: 2))
            guard !num.isEmpty, !den.isEmpty else { continue }
            // 仅当分子含数字或上标、或为典型单字母代数分式（如 b/a, c/a, y/x）时转换
            let hasDigitOrSup = num.rangeOfCharacter(from: .decimalDigits) != nil
                || num.contains("²") || num.contains("³") || num.contains("^")
                || den.rangeOfCharacter(from: .decimalDigits) != nil
            let isMathVarFrac = num.count == 1 && den.count == 1
                && ["a", "b", "c", "h", "k", "m", "n", "p", "q", "r", "t", "x", "y", "z"].contains(num.lowercased())
                && ["a", "b", "c", "h", "k", "m", "n", "p", "q", "r", "t", "x", "y", "z"].contains(den.lowercased())
            guard hasDigitOrSup || isMathVarFrac else { continue }
            guard let swiftRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(swiftRange, with: "\(den)分之\(num)")
        }
        return result
    }

    private static func separateGeometricVertexRuns(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(三角形|直角三角形|角|线段|直线|射线|边|顶点|四边形|平行四边形|菱形|矩形|正方形|梯形|圆|点)\s*([A-Z]{2,5})(?![A-Za-z])"#
        ) else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        for match in matches.reversed() {
            guard match.numberOfRanges == 3,
                  let swiftRange = Range(match.range, in: result) else { continue }
            let cue = ns.substring(with: match.range(at: 1))
            let letters = ns.substring(with: match.range(at: 2))
            let spaced = letters.map(String.init).joined(separator: " ")
            result.replaceSubrange(swiftRange, with: "\(cue) \(spaced)")
        }
        return result
    }

    private static func replaceRegex(_ input: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }
}

// MARK: - 通用音频解码器（MP3 / AAC / WAV → 标准 24kHz 单声道 Int16 PCM）

public enum NeuralTTSAudioDecoder {
    public enum DecodeError: Error, LocalizedError, Sendable {
        case emptyInput
        case unsupportedFormat
        case conversionFailed

        public var errorDescription: String? {
            switch self {
            case .emptyInput: return "语音音频数据为空"
            case .unsupportedFormat: return "不支持的语音音频格式"
            case .conversionFailed: return "语音音频解码转换失败"
            }
        }
    }

    /// 识别字节流是否带有 WAV / MP3 / M4A / AAC 封装头（否则按裸 24kHz PCM16 处理）。
    public static func detectEncodedFileExtension(data: Data, contentType: String?) -> String? {
        let lowerCT = contentType?.lowercased() ?? ""
        if data.count >= 4 {
            let b0 = data[0], b1 = data[1], b2 = data[2], b3 = data[3]
            // RIFF....WAVE
            if b0 == 0x52, b1 == 0x49, b2 == 0x46, b3 == 0x46 {
                return "wav"
            }
            // ID3 tag or MPEG ADTS/MP3 sync word
            if (b0 == 0x49 && b1 == 0x44 && b2 == 0x33)
                || (b0 == 0xFF && (b1 & 0xE0) == 0xE0) {
                return lowerCT.contains("aac") ? "aac" : "mp3"
            }
            // ISO BMFF (M4A/MP4 ftyp at offset 4)
            if data.count >= 8,
               data[4] == 0x66, data[5] == 0x74, data[6] == 0x79, data[7] == 0x70 {
                return "m4a"
            }
        }
        if lowerCT.contains("mpeg") || lowerCT.contains("mp3") { return "mp3" }
        if lowerCT.contains("wav") || lowerCT.contains("wave") { return "wav" }
        if lowerCT.contains("aac") { return "aac" }
        if lowerCT.contains("mp4") || lowerCT.contains("m4a") { return "m4a" }
        return nil
    }

    /// 从 `audio/L16;codec=pcm;rate=24000` 等 MIME 中提取采样率。
    public static func extractSampleRate(fromMimeType mimeType: String?) -> Int {
        guard let mime = mimeType?.lowercased(),
              let range = mime.range(of: "rate=") else {
            return 24_000
        }
        let digits = mime[range.upperBound...].prefix { $0.isNumber }
        if let parsed = Int(digits), (8_000...96_000).contains(parsed) {
            return parsed
        }
        return 24_000
    }

    /// 解码封装音频（WAV / MP3 / AAC / M4A）为标准单声道 16-bit Little-Endian PCM。
    public static func decodeEncodedAudioToPCM16(
        data: Data,
        fileExtension: String,
        targetSampleRate: Int = 24_000
    ) throws -> (pcm16: Data, sampleRate: Int) {
        guard !data.isEmpty else { throw DecodeError.emptyInput }

        // 快速路径：标准 16-bit mono PCM WAV 可零拷贝直接剥离 RIFF 头
        if fileExtension.lowercased() == "wav",
           let fastWAV = tryExtractUncompressedPCM16FromWAV(data) {
            return fastWAV
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-tts-\(UUID().uuidString).\(fileExtension)")
        try data.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let audioFile = try AVAudioFile(forReading: tempURL)
        let processingFormat = audioFile.processingFormat
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(targetSampleRate),
            channels: 1,
            interleaved: true
        ),
        let converter = AVAudioConverter(from: processingFormat, to: targetFormat) else {
            throw DecodeError.unsupportedFormat
        }

        let totalFrames = AVAudioFrameCount(max(0, audioFile.length))
        guard totalFrames > 0 else { throw DecodeError.emptyInput }

        var outputData = Data()
        let readChunk: AVAudioFrameCount = 8192
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: readChunk) else {
            throw DecodeError.conversionFailed
        }
        let ratio = targetFormat.sampleRate / max(processingFormat.sampleRate, 1)
        let outCapacity = AVAudioFrameCount(max(256, ceil(Double(readChunk) * ratio) + 128))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            throw DecodeError.conversionFailed
        }

        while audioFile.framePosition < audioFile.length {
            inputBuffer.frameLength = 0
            try audioFile.read(into: inputBuffer, frameCount: readChunk)
            if inputBuffer.frameLength == 0 { break }

            outputBuffer.frameLength = 0
            final class Box: @unchecked Sendable {
                var consumed = false
                let buf: AVAudioPCMBuffer
                init(_ buf: AVAudioPCMBuffer) { self.buf = buf }
            }
            let box = Box(inputBuffer)
            var convError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convError) { _, outStatus in
                if box.consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                box.consumed = true
                outStatus.pointee = .haveData
                return box.buf
            }
            if status == .error || convError != nil {
                throw DecodeError.conversionFailed
            }
            if outputBuffer.frameLength > 0, let ptr = outputBuffer.int16ChannelData?[0] {
                outputData.append(
                    UnsafeBufferPointer(start: ptr, count: Int(outputBuffer.frameLength))
                )
            }
        }
        guard !outputData.isEmpty else { throw DecodeError.emptyInput }
        return (outputData, targetSampleRate)
    }

    private static func tryExtractUncompressedPCM16FromWAV(_ data: Data) -> (pcm16: Data, sampleRate: Int)? {
        guard data.count >= 44,
              data[0] == 0x52, data[1] == 0x49, data[2] == 0x46, data[3] == 0x46, // RIFF
              data[8] == 0x57, data[9] == 0x41, data[10] == 0x56, data[11] == 0x45 else { // WAVE
            return nil
        }
        var offset = 12
        var audioFormat: UInt16 = 0
        var channels: UInt16 = 0
        var sampleRate: UInt32 = 0
        var bitsPerSample: UInt16 = 0
        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let bodyStart = offset + 8
            guard bodyStart <= data.count else { break }
            let bodyEnd = min(data.count, bodyStart + chunkSize)
            if chunkID == "fmt ", bodyEnd - bodyStart >= 16 {
                audioFormat = readUInt16LE(data, at: bodyStart)
                channels = readUInt16LE(data, at: bodyStart + 2)
                sampleRate = readUInt32LE(data, at: bodyStart + 4)
                bitsPerSample = readUInt16LE(data, at: bodyStart + 14)
            } else if chunkID == "data" {
                guard audioFormat == 1, channels == 1, bitsPerSample == 16, sampleRate >= 8_000 else {
                    return nil
                }
                let raw = Data(data[bodyStart..<bodyEnd])
                let evenCount = raw.count - (raw.count % 2)
                guard evenCount > 0 else { return nil }
                return (Data(raw.prefix(evenCount)), Int(sampleRate))
            }
            offset = bodyStart + chunkSize + (chunkSize % 2)
        }
        return nil
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

// MARK: - 云端神经 TTS 健康熔断器与自动降级路由

/// 单通道健康状态跟踪：连续失败或永久错误自动冷却熔断，防止阻塞对话或重复超时。
public final class NeuralTTSHealthTracker: @unchecked Sendable {
    private struct ProviderState {
        var consecutiveFailures: Int = 0
        var blockedUntil: Date = .distantPast
    }

    private let lock = NSLock()
    private var states: [NeuralTTSProviderKind: ProviderState] = [:]
    private var resolvedGeminiTTSModel: String?

    public init() {}

    public func isHealthy(_ provider: NeuralTTSProviderKind, now: Date = Date()) -> Bool {
        guard provider.isPaidCloudAPI else { return true }
        return lock.withLock {
            guard let state = states[provider] else { return true }
            return now >= state.blockedUntil
        }
    }

    public func recordSuccess(_ provider: NeuralTTSProviderKind) {
        guard provider.isPaidCloudAPI else { return }
        lock.withLock {
            states[provider] = ProviderState(consecutiveFailures: 0, blockedUntil: .distantPast)
        }
    }

    public func recordFailure(
        _ provider: NeuralTTSProviderKind,
        isPermanent: Bool,
        now: Date = Date()
    ) {
        guard provider.isPaidCloudAPI else { return }
        lock.withLock {
            var state = states[provider] ?? ProviderState()
            state.consecutiveFailures += 1
            if isPermanent {
                state.blockedUntil = now.addingTimeInterval(300)
            } else if state.consecutiveFailures >= 2 {
                state.blockedUntil = now.addingTimeInterval(45)
            }
            states[provider] = state
        }
    }

    public func preferredGeminiModel() -> String? {
        lock.withLock { resolvedGeminiTTSModel }
    }

    public func rememberGeminiModel(_ model: String) {
        lock.withLock { resolvedGeminiTTSModel = model }
    }

    public func reset() {
        lock.withLock {
            states.removeAll()
            resolvedGeminiTTSModel = nil
        }
    }
}

/// 一次神经语音合成路由步骤。
public struct NeuralTTSRouteCandidate: Equatable, Sendable {
    public let provider: NeuralTTSProviderKind
    public let voiceID: String
    public let credential: NeuralTTSCredential?

    public init(provider: NeuralTTSProviderKind, voiceID: String, credential: NeuralTTSCredential?) {
        self.provider = provider
        self.voiceID = voiceID
        self.credential = credential
    }
}

/// 合成命中结果摘要（供设置页试听反馈及遥测单测断言）。
public struct NeuralTTSSynthesisResult: Equatable, Sendable {
    public let provider: NeuralTTSProviderKind
    public let voiceLabel: String
    public let sampleRate: Int
    public let pcmBytesEmitted: Int
    public let latencyMs: Int

    public init(
        provider: NeuralTTSProviderKind,
        voiceLabel: String,
        sampleRate: Int,
        pcmBytesEmitted: Int,
        latencyMs: Int
    ) {
        self.provider = provider
        self.voiceLabel = voiceLabel
        self.sampleRate = sampleRate
        self.pcmBytesEmitted = pcmBytesEmitted
        self.latencyMs = latencyMs
    }
}

// MARK: - 分层神经 TTS 客户端（默认 100% 免费零 API 费用 + 显式开启云端神经自动优选与健康降级）

public final class NeuralTTSClient: @unchecked Sendable {
    public enum ClientError: Error, LocalizedError, Sendable {
        case emptyText
        case paidCloudTTSDisabled
        case invalidEndpoint(String)
        case httpStatus(Int, String)
        case emptyAudioPayload
        case timeout(TimeInterval)

        public var errorDescription: String? {
            switch self {
            case .emptyText: return "待合成语音文本为空"
            case .paidCloudTTSDisabled: return "未开启付费 API 语音合成"
            case .invalidEndpoint(let url): return "无效的语音合成接口地址：\(url)"
            case .httpStatus(let code, let detail):
                return detail.isEmpty ? "云端语音接口返回 HTTP \(code)" : "云端语音接口返回 HTTP \(code)：\(detail)"
            case .emptyAudioPayload: return "云端语音接口未返回有效音频数据"
            case .timeout(let seconds): return "云端语音合成超时（\(String(format: "%.1f", seconds)) 秒）"
            }
        }

        public var isPermanentHTTPFailure: Bool {
            if case .httpStatus(let code, _) = self {
                return [401, 403, 404, 405, 501].contains(code)
            }
            return false
        }
    }

    public static let geminiTTSModelCandidates: [String] = [
        "gemini-2.5-flash-preview-tts",
        "gemini-3.8-flash-tts"
    ]

    public let session: URLSession
    public let healthTracker: NeuralTTSHealthTracker
    public let requestTimeoutSeconds: TimeInterval

    public init(
        session: URLSession = .shared,
        healthTracker: NeuralTTSHealthTracker = NeuralTTSHealthTracker(),
        requestTimeoutSeconds: TimeInterval = 3.2
    ) {
        self.session = session
        self.healthTracker = healthTracker
        self.requestTimeoutSeconds = max(0.3, requestTimeoutSeconds)
    }

    // MARK: - 纯函数多级路由规划（严格执行零扣费门控）

    /// 计算本次合成的有序候选通道列表：
    /// - 当本地 NeuTTS 已就绪且启用时，默认优先 `.neuTTSLocal`（免费离线 24kHz 神经人声）；
    /// - 当 `allowPaidCloudTTS == false` 时，**绝对不**返回任何付费云端通道，未装本地模型时回退 `.systemLocal`；
    /// - 当 `allowPaidCloudTTS == true` 时，按用户显式选择或本地优先策略串联可用云端与 `.systemLocal` 兜底。
    public static func planRoute(
        rawVoiceName: String?,
        allowPaidCloudTTS: Bool,
        credentials: [NeuralTTSCredential],
        healthTracker: NeuralTTSHealthTracker? = nil,
        now: Date = Date(),
        isLocalNeuTTSReady: Bool = false,
        preferLocalNeuTTS: Bool = true,
        preferredNeuTTSVoiceID: String = LocalTTSVoicePreset.defaultVoiceID,
        fallbackToSystemVoiceWhenModelMissing: Bool = true
    ) -> [NeuralTTSRouteCandidate] {
        let selection = NeuralTTSVoiceSelection.parse(rawVoiceName)
        let resolvedNeuTTSVoiceID: String = {
            if let explicit = selection.resolvedNeuTTSVoiceID {
                return explicit
            }
            let trimmed = preferredNeuTTSVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return LocalTTSVoicePreset.defaultVoiceID }
            if trimmed.lowercased().hasPrefix("neutts:") { return trimmed.lowercased() }
            return "neutts:\(trimmed.lowercased())"
        }()
        let neuTTSCandidate = NeuralTTSRouteCandidate(
            provider: .neuTTSLocal,
            voiceID: resolvedNeuTTSVoiceID,
            credential: nil
        )
        let localFallback = NeuralTTSRouteCandidate(
            provider: .systemLocal,
            voiceID: rawVoiceName ?? "auto",
            credential: nil
        )

        // 用户显式选择了免费系统音色，直接走系统人声
        if selection.isExplicitlyLocalSystem {
            return [localFallback]
        }

        // 构造可用的付费云端候选列表（仅当 allowPaidCloudTTS == true 时非空）
        func buildCloudCandidates() -> [NeuralTTSRouteCandidate] {
            guard allowPaidCloudTTS else { return [] }
            let usableCredentials = credentials.filter { cred in
                cred.isUsable && (healthTracker?.isHealthy(cred.provider, now: now) ?? true)
            }
            guard !usableCredentials.isEmpty else { return [] }

            func firstCredential(for provider: NeuralTTSProviderKind) -> NeuralTTSCredential? {
                usableCredentials.first { $0.provider == provider }
            }

            var orderedProviders: [NeuralTTSProviderKind] = []
            if let explicit = selection.preferredCloudProvider {
                orderedProviders.append(explicit)
            }
            for defaultOrder in [NeuralTTSProviderKind.gemini, .openAI, .deepSeek] where !orderedProviders.contains(defaultOrder) {
                orderedProviders.append(defaultOrder)
            }

            var out: [NeuralTTSRouteCandidate] = []
            for provider in orderedProviders {
                guard let cred = firstCredential(for: provider) else { continue }
                let voiceID: String
                switch (provider, selection) {
                case (.gemini, .gemini(let v)):
                    voiceID = v
                case (.gemini, _):
                    voiceID = "Aoede"
                case (.openAI, .openAI(let v)):
                    voiceID = v
                case (.openAI, _):
                    voiceID = "coral"
                case (.deepSeek, .deepSeek(let v)):
                    voiceID = v
                case (.deepSeek, _):
                    voiceID = "stella"
                case (.systemLocal, _), (.neuTTSLocal, _):
                    continue
                }
                out.append(NeuralTTSRouteCandidate(provider: provider, voiceID: voiceID, credential: cred))
            }
            return out
        }

        // 用户显式选择了 NeuTTS 本地音色（neutts:lin / neutts:jun / neutts:wei）
        if selection.isExplicitlyLocalNeuTTS {
            var candidates: [NeuralTTSRouteCandidate] = []
            if isLocalNeuTTSReady {
                candidates.append(neuTTSCandidate)
            } else {
                candidates.append(contentsOf: buildCloudCandidates())
            }
            if fallbackToSystemVoiceWhenModelMissing {
                candidates.append(localFallback)
            }
            return candidates
        }

        // 硬性零扣费门控：未开启付费 API 语音时，严格仅允许免费本地人声（NeuTTS 优先，未装按配置回退或用户关闭 NeuTTS 时直走系统人声）！
        guard allowPaidCloudTTS else {
            var candidates: [NeuralTTSRouteCandidate] = []
            if isLocalNeuTTSReady && preferLocalNeuTTS {
                candidates.append(neuTTSCandidate)
            }
            if !preferLocalNeuTTS || fallbackToSystemVoiceWhenModelMissing {
                candidates.append(localFallback)
            }
            return candidates
        }

        let cloudCandidates = buildCloudCandidates()
        var candidates: [NeuralTTSRouteCandidate] = []

        if selection.isExplicitlyPaidCloud {
            // 用户显式指定了某个云端付费音色：云端优先，本地 NeuTTS 作为高质量免费降级层，最后系统兜底
            candidates.append(contentsOf: cloudCandidates)
            if isLocalNeuTTSReady && preferLocalNeuTTS {
                candidates.append(neuTTSCandidate)
            }
        } else {
            // 自动优选模式：默认优先免费离线 NeuTTS，未装模型时按配置走云端神经或系统人声
            if isLocalNeuTTSReady && preferLocalNeuTTS {
                candidates.append(neuTTSCandidate)
            }
            candidates.append(contentsOf: cloudCandidates)
        }

        if !preferLocalNeuTTS || fallbackToSystemVoiceWhenModelMissing {
            candidates.append(localFallback)
        }
        return candidates
    }

    // MARK: - 云端请求构造（纯函数，支持单测 100% 校验）

    public static func buildGeminiTTSRequest(
        credential: NeuralTTSCredential,
        text: String,
        voiceName: String,
        model: String = "gemini-2.5-flash-preview-tts",
        streamingSSE: Bool = true,
        timeoutSeconds: TimeInterval = 3.2
    ) throws -> URLRequest {
        let base = credential.baseURL.isEmpty ? AIProtocolKind.google.defaultBaseURL : credential.baseURL
        var trimmed = base
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if let comps = URLComponents(string: trimmed), comps.path.isEmpty || comps.path == "/" {
            trimmed += "/v1beta"
        }
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        let action = streamingSSE ? ":streamGenerateContent?alt=sse" : ":generateContent"
        guard let url = URL(string: "\(trimmed)/\(modelPath)\(action)") else {
            throw ClientError.invalidEndpoint(trimmed)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1.0, timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(credential: credential, protocolKind: .google, to: &request)

        let spokenPrompt = "请用自然亲切的中文普通话直接朗读以下内容，不要添加额外解释：\n\(text)"
        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": spokenPrompt]
                    ]
                ]
            ],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": [
                            "voiceName": voiceName
                        ]
                    ]
                ]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return request
    }

    public static func buildOpenAITTSRequest(
        credential: NeuralTTSCredential,
        text: String,
        voice: String,
        model: String = "gpt-4o-mini-tts",
        includeInstructions: Bool = true,
        timeoutSeconds: TimeInterval = 3.2
    ) throws -> URLRequest {
        var trimmed = credential.baseURL.isEmpty ? AIProtocolKind.openai.defaultBaseURL : credential.baseURL
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let endpointString: String
        if trimmed.lowercased().hasSuffix("/audio/speech") {
            endpointString = trimmed
        } else {
            endpointString = trimmed + "/audio/speech"
        }
        guard let url = URL(string: endpointString) else {
            throw ClientError.invalidEndpoint(endpointString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1.0, timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(credential: credential, protocolKind: .openai, to: &request)

        let effectiveVoice: String
        if model == "tts-1" || model == "tts-1-hd" {
            let legacyVoices: Set<String> = ["alloy", "echo", "fable", "onyx", "nova", "shimmer"]
            effectiveVoice = legacyVoices.contains(voice.lowercased()) ? voice.lowercased() : "nova"
        } else {
            effectiveVoice = voice.lowercased()
        }

        var payload: [String: Any] = [
            "model": model,
            "input": text,
            "voice": effectiveVoice,
            "response_format": "pcm"
        ]
        if includeInstructions && model.contains("gpt-4o-mini-tts") {
            payload["instructions"] = "请用自然温和、清晰亲切的中文普通话朗读。"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return request
    }

    /// 从单条 Gemini `generateContent` / SSE JSON 提取 PCM 音频数据及采样率。
    public static func extractGeminiAudioPayload(from rawJSON: String) -> [(pcm: Data, sampleRate: Int, mimeType: String?)] {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[DONE]",
              let data = trimmed.data(using: .utf8) else {
            return []
        }
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return extractGeminiAudioFromObject(dict)
        }
        if let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return array.flatMap { extractGeminiAudioFromObject($0) }
        }
        return []
    }

    // MARK: - 执行云端神经合成（流式 24kHz PCM 回调 + 自动健康降级）

    /// 尝试使用已授权的云端神经通道合成语音并实时回调 24kHz PCM16 块；
    /// 若 `allowPaidCloudTTS == false` 或所有云端通道不可用/超时/熔断，返回 `nil` 由调用方无缝走端侧增强人声。
    public func synthesizeCloudPCMIfAllowed(
        text: String,
        rawVoiceName: String?,
        allowPaidCloudTTS: Bool,
        credentials: [NeuralTTSCredential],
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async -> NeuralTTSSynthesisResult? {
        guard allowPaidCloudTTS else { return nil }
        let normalized = SpokenMathTextNormalizer.normalizeForSpeech(text)
        guard !normalized.isEmpty else { return nil }

        let route = Self.planRoute(
            rawVoiceName: rawVoiceName,
            allowPaidCloudTTS: allowPaidCloudTTS,
            credentials: credentials,
            healthTracker: healthTracker
        )

        for candidate in route {
            if Task.isCancelled { return nil }
            guard candidate.provider.isPaidCloudAPI, let cred = candidate.credential else {
                // 到达 .systemLocal，结束云端尝试并交由调用方无缝回退端侧人声
                return nil
            }
            let startedAt = Date()
            do {
                let emitted = try await runWithTimeout(seconds: requestTimeoutSeconds) { [self] in
                    try await self.executeCloudCandidate(
                        candidate: candidate,
                        credential: cred,
                        text: normalized,
                        onPCMChunk: onPCMChunk
                    )
                }
                if emitted.bytes > 0 {
                    healthTracker.recordSuccess(candidate.provider)
                    let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
                    return NeuralTTSSynthesisResult(
                        provider: candidate.provider,
                        voiceLabel: "\(candidate.provider.displayName) · \(candidate.voiceID)",
                        sampleRate: emitted.sampleRate,
                        pcmBytesEmitted: emitted.bytes,
                        latencyMs: latencyMs
                    )
                }
                healthTracker.recordFailure(candidate.provider, isPermanent: false)
            } catch is CancellationError {
                return nil
            } catch let clientError as ClientError {
                healthTracker.recordFailure(candidate.provider, isPermanent: clientError.isPermanentHTTPFailure)
            } catch {
                healthTracker.recordFailure(candidate.provider, isPermanent: false)
            }
        }
        return nil
    }

    /// 一次性合成完整云端 PCM16（供设置页「试听」快速获取完整音段播放）。
    public func synthesizeCloudPCMBufferIfAllowed(
        text: String,
        rawVoiceName: String?,
        allowPaidCloudTTS: Bool,
        credentials: [NeuralTTSCredential]
    ) async -> (pcm16: Data, result: NeuralTTSSynthesisResult)? {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var data = Data()
            var sampleRate = 24_000
            func append(_ chunk: Data, rate: Int) {
                lock.lock()
                data.append(chunk)
                sampleRate = rate
                lock.unlock()
            }
            func snapshot() -> (Data, Int) {
                lock.lock()
                defer { lock.unlock() }
                return (data, sampleRate)
            }
        }
        let collector = Collector()
        guard let res = await synthesizeCloudPCMIfAllowed(
            text: text,
            rawVoiceName: rawVoiceName,
            allowPaidCloudTTS: allowPaidCloudTTS,
            credentials: credentials,
            onPCMChunk: { chunk, rate in
                collector.append(chunk, rate: rate)
            }
        ) else {
            return nil
        }
        let (buf, _) = collector.snapshot()
        guard !buf.isEmpty else { return nil }
        return (buf, res)
    }

    // MARK: - 各云端通道具体实现

    private func executeCloudCandidate(
        candidate: NeuralTTSRouteCandidate,
        credential: NeuralTTSCredential,
        text: String,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async throws -> (bytes: Int, sampleRate: Int) {
        switch candidate.provider {
        case .gemini:
            return try await synthesizeGemini(
                credential: credential,
                text: text,
                voiceName: candidate.voiceID,
                onPCMChunk: onPCMChunk
            )
        case .openAI:
            return try await synthesizeOpenAI(
                credential: credential,
                text: text,
                voice: candidate.voiceID,
                onPCMChunk: onPCMChunk
            )
        case .deepSeek:
            return try await synthesizeDeepSeek(
                credential: credential,
                text: text,
                voiceID: candidate.voiceID,
                onPCMChunk: onPCMChunk
            )
        case .systemLocal, .neuTTSLocal:
            return (0, 24_000)
        }
    }

    private func synthesizeGemini(
        credential: NeuralTTSCredential,
        text: String,
        voiceName: String,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async throws -> (bytes: Int, sampleRate: Int) {
        var modelsToTry: [String] = []
        if let explicit = credential.preferredModel, !explicit.isEmpty {
            modelsToTry.append(explicit)
        }
        if let cached = healthTracker.preferredGeminiModel(), !modelsToTry.contains(cached) {
            modelsToTry.append(cached)
        }
        for m in Self.geminiTTSModelCandidates where !modelsToTry.contains(m) {
            modelsToTry.append(m)
        }

        var lastError: Error = ClientError.emptyAudioPayload
        for model in modelsToTry {
            if Task.isCancelled { throw CancellationError() }
            do {
                let result = try await runGeminiSingleModel(
                    credential: credential,
                    model: model,
                    text: text,
                    voiceName: voiceName,
                    onPCMChunk: onPCMChunk
                )
                if result.bytes > 0 {
                    healthTracker.rememberGeminiModel(model)
                    return result
                }
            } catch let err as ClientError {
                lastError = err
                if case .httpStatus(404, _) = err {
                    continue
                }
                throw err
            } catch {
                throw error
            }
        }
        throw lastError
    }

    private func runGeminiSingleModel(
        credential: NeuralTTSCredential,
        model: String,
        text: String,
        voiceName: String,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async throws -> (bytes: Int, sampleRate: Int) {
        let request = try Self.buildGeminiTTSRequest(
            credential: credential,
            text: text,
            voiceName: voiceName,
            model: model,
            streamingSSE: true,
            timeoutSeconds: requestTimeoutSeconds
        )
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = await readErrorPreview(from: bytes)
            throw ClientError.httpStatus(http.statusCode, body)
        }

        var aligner = PCM16EvenByteAligner()
        var totalBytes = 0
        var lastRate = 24_000
        var sawSSE = false
        var nonSSELines: [String] = []

        func emitExtracted(_ items: [(pcm: Data, sampleRate: Int, mimeType: String?)]) throws {
            for item in items {
                if Task.isCancelled { throw CancellationError() }
                if let ext = NeuralTTSAudioDecoder.detectEncodedFileExtension(data: item.pcm, contentType: item.mimeType) {
                    let decoded = try NeuralTTSAudioDecoder.decodeEncodedAudioToPCM16(
                        data: item.pcm,
                        fileExtension: ext,
                        targetSampleRate: 24_000
                    )
                    if !decoded.pcm16.isEmpty {
                        lastRate = decoded.sampleRate
                        totalBytes += decoded.pcm16.count
                        emitInChunks(decoded.pcm16, sampleRate: decoded.sampleRate, onPCMChunk: onPCMChunk)
                    }
                } else {
                    let aligned = aligner.append(item.pcm)
                    if !aligned.isEmpty {
                        lastRate = item.sampleRate
                        totalBytes += aligned.count
                        emitInChunks(aligned, sampleRate: item.sampleRate, onPCMChunk: onPCMChunk)
                    }
                }
            }
        }

        for try await rawLine in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("data:") {
                sawSSE = true
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                try emitExtracted(Self.extractGeminiAudioPayload(from: payload))
            } else {
                nonSSELines.append(line)
            }
        }

        if !sawSSE && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            try emitExtracted(Self.extractGeminiAudioPayload(from: joined))
        }

        guard totalBytes > 0 else { throw ClientError.emptyAudioPayload }
        return (totalBytes, lastRate)
    }

    private func synthesizeOpenAI(
        credential: NeuralTTSCredential,
        text: String,
        voice: String,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async throws -> (bytes: Int, sampleRate: Int) {
        let attempts: [(model: String, includeInstructions: Bool)] = {
            if let explicit = credential.preferredModel, !explicit.isEmpty {
                return [(explicit, explicit.contains("gpt-4o-mini-tts")), ("tts-1", false)]
            }
            return [("gpt-4o-mini-tts", true), ("tts-1", false)]
        }()

        var lastError: Error = ClientError.emptyAudioPayload
        for attempt in attempts {
            if Task.isCancelled { throw CancellationError() }
            let request = try Self.buildOpenAITTSRequest(
                credential: credential,
                text: text,
                voice: voice,
                model: attempt.model,
                includeInstructions: attempt.includeInstructions,
                timeoutSeconds: requestTimeoutSeconds
            )
            let (bytes, response) = try await session.bytes(for: request)
            let http = response as? HTTPURLResponse
            if let status = http?.statusCode, !(200...299).contains(status) {
                let body = await readErrorPreview(from: bytes)
                let err = ClientError.httpStatus(status, body)
                lastError = err
                if [400, 404, 422].contains(status) {
                    continue
                }
                throw err
            }

            let contentType = http?.value(forHTTPHeaderField: "Content-Type")
            var sniffBuffer = Data()
            sniffBuffer.reserveCapacity(4096)
            var decidedEncodedExt: String?
            var decidedRawPCM = false
            var encodedCollector = Data()
            var aligner = PCM16EvenByteAligner()
            var totalBytes = 0

            for try await byte in bytes {
                if Task.isCancelled { throw CancellationError() }
                if !decidedRawPCM && decidedEncodedExt == nil {
                    sniffBuffer.append(byte)
                    if sniffBuffer.count >= 16 {
                        if let ext = NeuralTTSAudioDecoder.detectEncodedFileExtension(
                            data: sniffBuffer,
                            contentType: contentType
                        ) {
                            decidedEncodedExt = ext
                            encodedCollector.append(sniffBuffer)
                        } else {
                            decidedRawPCM = true
                            let aligned = aligner.append(sniffBuffer)
                            if !aligned.isEmpty {
                                totalBytes += aligned.count
                                onPCMChunk(aligned, 24_000)
                            }
                        }
                        sniffBuffer.removeAll(keepingCapacity: true)
                    }
                    continue
                }

                if decidedEncodedExt != nil {
                    encodedCollector.append(byte)
                } else {
                    sniffBuffer.append(byte)
                    if sniffBuffer.count >= 2400 {
                        let aligned = aligner.append(sniffBuffer)
                        sniffBuffer.removeAll(keepingCapacity: true)
                        if !aligned.isEmpty {
                            totalBytes += aligned.count
                            onPCMChunk(aligned, 24_000)
                        }
                    }
                }
            }

            if Task.isCancelled { throw CancellationError() }

            if let ext = decidedEncodedExt {
                let decoded = try NeuralTTSAudioDecoder.decodeEncodedAudioToPCM16(
                    data: encodedCollector,
                    fileExtension: ext,
                    targetSampleRate: 24_000
                )
                guard !decoded.pcm16.isEmpty else { throw ClientError.emptyAudioPayload }
                emitInChunks(decoded.pcm16, sampleRate: decoded.sampleRate, onPCMChunk: onPCMChunk)
                return (decoded.pcm16.count, decoded.sampleRate)
            }

            if !sniffBuffer.isEmpty {
                if let ext = NeuralTTSAudioDecoder.detectEncodedFileExtension(data: sniffBuffer, contentType: contentType) {
                    let decoded = try NeuralTTSAudioDecoder.decodeEncodedAudioToPCM16(
                        data: sniffBuffer,
                        fileExtension: ext,
                        targetSampleRate: 24_000
                    )
                    emitInChunks(decoded.pcm16, sampleRate: decoded.sampleRate, onPCMChunk: onPCMChunk)
                    return (decoded.pcm16.count, decoded.sampleRate)
                }
                let aligned = aligner.append(sniffBuffer)
                if !aligned.isEmpty {
                    totalBytes += aligned.count
                    onPCMChunk(aligned, 24_000)
                }
            }
            guard totalBytes > 0 else { throw ClientError.emptyAudioPayload }
            return (totalBytes, 24_000)
        }
        throw lastError
    }

    private func synthesizeDeepSeek(
        credential: NeuralTTSCredential,
        text: String,
        voiceID: String,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) async throws -> (bytes: Int, sampleRate: Int) {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var bytes = 0
            func add(_ n: Int) { lock.lock(); bytes += n; lock.unlock() }
            func value() -> Int { lock.lock(); defer { lock.unlock() }; return bytes }
        }
        let counter = Counter()
        do {
            try await DeepSeekSpeechClient.streamTTSPCM24k(
                baseURL: credential.baseURL,
                apiKey: credential.apiKey,
                authMode: credential.authMode,
                text: text,
                voiceID: voiceID,
                session: session
            ) { chunk in
                counter.add(chunk.count)
                onPCMChunk(chunk, 24_000)
            }
        } catch let err as DeepSeekSpeechClient.SpeechError {
            if case .httpStatus(let code) = err {
                throw ClientError.httpStatus(code, "")
            }
            throw err
        }
        let total = counter.value()
        guard total > 0 else { throw ClientError.emptyAudioPayload }
        return (total, 24_000)
    }

    // MARK: - 内部工具方法

    private func emitInChunks(
        _ pcmData: Data,
        sampleRate: Int,
        chunkSize: Int = 4800,
        onPCMChunk: @escaping @Sendable (Data, Int) -> Void
    ) {
        let evenChunkSize = max(2, chunkSize - (chunkSize % 2))
        var offset = 0
        while offset < pcmData.count {
            if Task.isCancelled { return }
            let end = min(pcmData.count, offset + evenChunkSize)
            var slice = Data(pcmData[offset..<end])
            if slice.count % 2 == 1 {
                slice.removeLast()
            }
            if !slice.isEmpty {
                onPCMChunk(slice, sampleRate)
            }
            offset = end
        }
    }

    private func readErrorPreview(from bytes: URLSession.AsyncBytes, maxBytes: Int = 512) async -> String {
        var data = Data()
        do {
            for try await b in bytes {
                data.append(b)
                if data.count >= maxBytes { break }
            }
        } catch {
            // ignore
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func runWithTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                let ns = UInt64(max(0.2, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: ns)
                throw ClientError.timeout(seconds)
            }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return first
        }
    }

    private static func extractGeminiAudioFromObject(_ root: [String: Any]) -> [(pcm: Data, sampleRate: Int, mimeType: String?)] {
        guard let candidates = root["candidates"] as? [[String: Any]] else { return [] }
        var out: [(Data, Int, String?)] = []
        for candidate in candidates {
            guard let content = candidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { continue }
            for part in parts {
                let inline = (part["inlineData"] as? [String: Any]) ?? (part["inline_data"] as? [String: Any])
                guard let inline,
                      let b64 = inline["data"] as? String,
                      let raw = Data(base64Encoded: b64), !raw.isEmpty else { continue }
                let mime = (inline["mimeType"] as? String) ?? (inline["mime_type"] as? String)
                let rate = NeuralTTSAudioDecoder.extractSampleRate(fromMimeType: mime)
                out.append((raw, rate, mime))
            }
        }
        return out
    }

    private static func applyAuth(
        credential: NeuralTTSCredential,
        protocolKind: AIProtocolKind,
        to request: inout URLRequest
    ) {
        let key = credential.apiKey
        guard !key.isEmpty else { return }
        switch credential.authMode {
        case .none:
            break
        case .azure:
            request.setValue(key, forHTTPHeaderField: "api-key")
        case .raw:
            request.setValue(key, forHTTPHeaderField: "Authorization")
        case .bearer:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .auto:
            if protocolKind == .google {
                request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            } else {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
    }
}
