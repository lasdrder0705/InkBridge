import Foundation
import Observation

// MARK: - 统一 AI 服务商池与角色绑定模型

/// 模型能力元数据（与 InkBridgeAuthoring 的 `info` 字段对齐）。
public struct AIModelCapabilityInfo: Codable, Hashable, Sendable {
    public var vision: Bool?
    public var context: Int?
    public var reasoning: String?

    public init(vision: Bool? = nil, context: Int? = nil, reasoning: String? = nil) {
        self.vision = vision
        self.context = context
        let trimmed = reasoning?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reasoning = (trimmed == "nested" || trimmed == "effort") ? trimmed : nil
    }

    public init?(dictionary: [String: Any]) {
        let vision = dictionary["vision"] as? Bool
        let rawContext = dictionary["context"] as? Int
        let context = rawContext.flatMap { (1024...16_777_216).contains($0) ? $0 : nil }
        let rawReasoning = (dictionary["reasoning"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoning = (rawReasoning == "nested" || rawReasoning == "effort") ? rawReasoning : nil
        guard vision != nil || context != nil || reasoning != nil else { return nil }
        self.vision = vision
        self.context = context
        self.reasoning = reasoning
    }

    public func toDictionary() -> [String: Any] {
        var result: [String: Any] = [:]
        if let vision { result["vision"] = vision }
        if let context, (1024...16_777_216).contains(context) { result["context"] = context }
        if let reasoning, ["nested", "effort"].contains(reasoning) { result["reasoning"] = reasoning }
        return result
    }
}

/// 单个统一 AI 服务商配置（绝不含明文 API Key；密钥独立存 Keychain `com.inkbridge.ai.unified.v1` / `profile.<uuid>`）。
public struct AIServiceProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var provider: AIProtocolKind
    public var baseURL: String
    public var auth: AIAuthMode
    public var modelsPath: String?
    public var generationPath: String?
    public var root: Bool
    public var defaultModel: String
    public var cachedModels: [String]
    public var isEnabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    /// 统一 Keychain 账号标识（`service = "com.inkbridge.ai.unified.v1"`）。
    public var keychainAccount: String {
        "profile.\(id.uuidString.lowercased())"
    }

    public init(
        id: UUID = UUID(),
        name: String,
        provider: AIProtocolKind = .openai,
        baseURL: String? = nil,
        auth: AIAuthMode = .auto,
        modelsPath: String? = nil,
        generationPath: String? = nil,
        root: Bool = false,
        defaultModel: String? = nil,
        cachedModels: [String] = [],
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmedName.isEmpty ? provider.shortDisplayName : trimmedName
        self.provider = provider
        self.baseURL = (baseURL ?? provider.defaultBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        self.auth = auth
        let trimmedModelsPath = modelsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelsPath = (trimmedModelsPath?.isEmpty == false) ? trimmedModelsPath : nil
        let trimmedGenPath = generationPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.generationPath = (trimmedGenPath?.isEmpty == false) ? trimmedGenPath : nil
        self.root = root
        self.defaultModel = (defaultModel ?? provider.defaultModel).trimmingCharacters(in: .whitespacesAndNewlines)
        self.cachedModels = Self.dedupeModels(cachedModels)
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, provider, baseURL, auth, modelsPath, generationPath
        case root, defaultModel, cachedModels, isEnabled, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedProvider = (try? c.decodeIfPresent(AIProtocolKind.self, forKey: .provider)) ?? .openai
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? decodedProvider.shortDisplayName
        provider = decodedProvider
        baseURL = ((try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? decodedProvider.defaultBaseURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        auth = (try? c.decodeIfPresent(AIAuthMode.self, forKey: .auth)) ?? .auto
        let rawModelsPath = (try? c.decodeIfPresent(String.self, forKey: .modelsPath))?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelsPath = (rawModelsPath?.isEmpty == false) ? rawModelsPath : nil
        let rawGenPath = (try? c.decodeIfPresent(String.self, forKey: .generationPath))?.trimmingCharacters(in: .whitespacesAndNewlines)
        generationPath = (rawGenPath?.isEmpty == false) ? rawGenPath : nil
        root = (try? c.decodeIfPresent(Bool.self, forKey: .root)) ?? false
        defaultModel = ((try? c.decodeIfPresent(String.self, forKey: .defaultModel)) ?? decodedProvider.defaultModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        cachedModels = Self.dedupeModels((try? c.decodeIfPresent([String].self, forKey: .cachedModels)) ?? [])
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? createdAt
    }

    public static func dedupeModels(_ models: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in models {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// 将一个模型 ID 合并到 `cachedModels` 头部并去重（上限 80 条）。
    public mutating func rememberModel(_ modelID: String) {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = cachedModels.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        if list.count > 80 { list = Array(list.prefix(80)) }
        cachedModels = list
    }

    public static func builtInStarterProfiles() -> [AIServiceProfile] {
        [
            AIServiceProfile(
                name: "OpenAI",
                provider: .openai,
                baseURL: AIProtocolKind.openai.defaultBaseURL,
                defaultModel: AIProtocolKind.openai.defaultModel
            ),
            AIServiceProfile(
                name: "Gemini",
                provider: .google,
                baseURL: AIProtocolKind.google.defaultBaseURL,
                defaultModel: AIProtocolKind.google.defaultModel
            ),
            AIServiceProfile(
                name: "Claude",
                provider: .anthropic,
                baseURL: AIProtocolKind.anthropic.defaultBaseURL,
                defaultModel: AIProtocolKind.anthropic.defaultModel
            )
        ]
    }
}

/// 笔记识别与画图角色槽位绑定。
public struct AIRecognitionRoleBinding: Codable, Hashable, Sendable {
    public var profileID: UUID?
    public var modelOverride: String?
    public var triggerMode: AITriggerMode
    public var autoTriggerDelaySeconds: Double
    public var defaultTaskMode: AITaskMode
    public var thinkingEffort: AIThinkingEffortLevel
    public var systemPrompt: String
    public var timeoutSeconds: Double
    public var isEnabled: Bool

    public init(
        profileID: UUID? = nil,
        modelOverride: String? = nil,
        triggerMode: AITriggerMode = .autoAfterPause,
        autoTriggerDelaySeconds: Double = AIConfiguration.defaultAutoTriggerDelaySeconds,
        defaultTaskMode: AITaskMode = .concise,
        thinkingEffort: AIThinkingEffortLevel = .auto,
        systemPrompt: String = AIConfiguration.defaultSystemPrompt,
        timeoutSeconds: Double = AIConfiguration.defaultTimeoutSeconds,
        isEnabled: Bool = true
    ) {
        self.profileID = profileID
        let trimmedOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        self.triggerMode = triggerMode
        self.autoTriggerDelaySeconds = AIConfiguration.clampAutoTriggerDelay(autoTriggerDelaySeconds)
        self.defaultTaskMode = defaultTaskMode
        self.thinkingEffort = thinkingEffort
        self.systemPrompt = AIConfiguration.isLegacyDefaultSystemPrompt(systemPrompt)
            ? AIConfiguration.defaultSystemPrompt
            : systemPrompt
        self.timeoutSeconds = min(max(timeoutSeconds, 5.0), 120.0)
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case profileID, modelOverride, triggerMode, autoTriggerDelaySeconds
        case defaultTaskMode, thinkingEffort, systemPrompt, timeoutSeconds, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try? c.decodeIfPresent(UUID.self, forKey: .profileID)
        let rawOverride = (try? c.decodeIfPresent(String.self, forKey: .modelOverride))?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelOverride = (rawOverride?.isEmpty == false) ? rawOverride : nil
        triggerMode = (try? c.decodeIfPresent(AITriggerMode.self, forKey: .triggerMode)) ?? .autoAfterPause
        let rawDelay = (try? c.decodeIfPresent(Double.self, forKey: .autoTriggerDelaySeconds)) ?? AIConfiguration.defaultAutoTriggerDelaySeconds
        autoTriggerDelaySeconds = AIConfiguration.clampAutoTriggerDelay(rawDelay)
        defaultTaskMode = (try? c.decodeIfPresent(AITaskMode.self, forKey: .defaultTaskMode)) ?? .concise
        thinkingEffort = (try? c.decodeIfPresent(AIThinkingEffortLevel.self, forKey: .thinkingEffort)) ?? .auto
        let rawPrompt = (try? c.decodeIfPresent(String.self, forKey: .systemPrompt)) ?? AIConfiguration.defaultSystemPrompt
        systemPrompt = AIConfiguration.isLegacyDefaultSystemPrompt(rawPrompt) ? AIConfiguration.defaultSystemPrompt : rawPrompt
        let rawTimeout = (try? c.decodeIfPresent(Double.self, forKey: .timeoutSeconds)) ?? AIConfiguration.defaultTimeoutSeconds
        timeoutSeconds = min(max(rawTimeout, 5.0), 120.0)
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
    }
}

/// AI 开发与建站（HTMLAgent / 课件工坊）角色槽位绑定。
public struct AIAuthoringRoleBinding: Codable, Hashable, Sendable {
    public var profileID: UUID?
    public var modelOverride: String?
    public var mode: String?
    public var output: Int?
    public var tokenField: String?
    public var info: AIModelCapabilityInfo?

    public static let validOutputLimits: Set<Int> = [0, 1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072]

    public init(
        profileID: UUID? = nil,
        modelOverride: String? = nil,
        mode: String? = nil,
        output: Int? = nil,
        tokenField: String? = nil,
        info: AIModelCapabilityInfo? = nil
    ) {
        self.profileID = profileID
        let trimmedOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        self.mode = (mode == "text" || mode == "native") ? mode : nil
        self.output = output.flatMap { Self.validOutputLimits.contains($0) ? $0 : nil }
        self.tokenField = (tokenField == "auto" || tokenField == "legacy" || tokenField == "completion") ? tokenField : nil
        self.info = info
    }
}

/// 视觉验收官角色槽位绑定（可选；`profileID == nil` 且 `modelOverride == nil` 时自动跟随开发模型）。
public struct AICriticRoleBinding: Codable, Hashable, Sendable {
    public var profileID: UUID?
    public var modelOverride: String?

    public init(profileID: UUID? = nil, modelOverride: String? = nil) {
        self.profileID = profileID
        let trimmed = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public var isFollowingAuthoring: Bool {
        profileID == nil && modelOverride == nil
    }
}

/// 实时语音协同传输引擎选择。
public enum AIRealtimeVoiceTransportKind: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 自动选择：优先使用原生实时多模态（Gemini Live / OpenAI Realtime），第三方中转与通用协议自动回退流式极速通道。
    case auto
    /// Google Gemini Multimodal Live WebSocket（`BidiGenerateContent`）。
    case geminiLive
    /// OpenAI Realtime API WebSocket（`v1/realtime`）。
    case openAIRealtime
    /// 通用服务商极速流式语音（端侧 VPIO + 流式识别 + SSE NDJSON 绘图指令流）。
    case streamingFallback

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .geminiLive: return "Gemini Live"
        case .openAIRealtime: return "OpenAI Realtime"
        case .streamingFallback: return "标准流式"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自动"
        case .geminiLive: return "Gemini Live"
        case .openAIRealtime: return "OpenAI Realtime"
        case .streamingFallback: return "标准流式"
        }
    }
}

/// 实时语音协同思考强度（支持按模型能力动态裁剪：关闭 / 极低 / 低 / 中 / 高 / 超高 / 最高）。
public enum AIRealtimeThinkingEffort: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 关闭思考（对仅支持最低档的模型如 Gemini 3/4 自动映射为 minimal，Kimi k3.2-flash 自动映射为 low）。
    case off
    /// 极低思考预算（最快响应，仅保留极短规划）。
    case minimal
    /// 低思考强度（兼顾速度与复杂几何/页面操作准确度）。
    case low
    /// 中等思考强度（适合复杂推导与多步编排）。
    case medium
    /// 高思考强度（适合复杂推理与深度审校）。
    case high
    /// 超高思考强度（如 GPT-5.2+ xhigh）。
    case xhigh
    /// 最高思考强度（如 Kimi Code max / Claude 4.6+ max / DeepSeek max）。
    case max

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "关闭"
        case .minimal: return "极低"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .xhigh: return "超高"
        case .max: return "最高"
        }
    }

    public var shortDisplayName: String { displayName }

    public var asThinkingLevel: AIThinkingEffortLevel {
        switch self {
        case .off: return .none
        case .minimal: return .minimal
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        case .xhigh: return .xhigh
        case .max: return .max
        }
    }

    public static func from(_ level: AIThinkingEffortLevel) -> AIRealtimeThinkingEffort {
        switch level {
        case .none: return .off
        case .minimal: return .minimal
        case .auto, .low: return .low
        case .medium: return .medium
        case .high: return .high
        case .xhigh: return .xhigh
        case .max: return .max
        }
    }
}

/// 实时语音看屏协同（Skydive 风格低延迟交互）角色槽位绑定（可选第 4 槽位，完全向下兼容既有 3 槽位快照）。
public struct AIRealtimeVoiceRoleBinding: Codable, Hashable, Sendable {
    public var profileID: UUID?
    public var modelOverride: String?
    public var preferredTransport: AIRealtimeVoiceTransportKind
    public var thinkingEffort: AIRealtimeThinkingEffort
    public var voiceName: String?
    public var enableVoicePlayback: Bool
    /// 是否允许调用付费云端 API 合成语音（Gemini / OpenAI / DeepSeek）。
    /// 默认关闭（`false`），保证默认 100% 免费零 API 费用，仅走升级后的端侧系统神经/增强中文人声。
    public var allowPaidCloudTTS: Bool
    public var enableBargeIn: Bool
    public var showSubtitles: Bool
    /// 内部配置版本：v2 起默认静默直接办事；v3 起默认「低」思考强度（显著提升空间定位与滑块/公式准确率，同时保持秒级响应），保留用户后续手动覆写。
    public var preferenceVersion: Int

    public init(
        profileID: UUID? = nil,
        modelOverride: String? = nil,
        preferredTransport: AIRealtimeVoiceTransportKind = .auto,
        thinkingEffort: AIRealtimeThinkingEffort = .low,
        voiceName: String? = nil,
        enableVoicePlayback: Bool = false,
        allowPaidCloudTTS: Bool = false,
        enableBargeIn: Bool = true,
        showSubtitles: Bool = true,
        preferenceVersion: Int = 3
    ) {
        self.profileID = profileID
        let trimmedModel = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        self.preferredTransport = preferredTransport
        self.thinkingEffort = thinkingEffort
        let trimmedVoice = voiceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.voiceName = (trimmedVoice?.isEmpty == false) ? trimmedVoice : nil
        self.enableVoicePlayback = enableVoicePlayback
        self.allowPaidCloudTTS = allowPaidCloudTTS
        self.enableBargeIn = enableBargeIn
        self.showSubtitles = showSubtitles
        self.preferenceVersion = preferenceVersion
    }

    public var isFollowingAuto: Bool {
        profileID == nil && modelOverride == nil
    }

    private enum CodingKeys: String, CodingKey {
        case profileID, modelOverride, preferredTransport, thinkingEffort, voiceName, enableVoicePlayback, allowPaidCloudTTS, enableBargeIn, showSubtitles, preferenceVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try? c.decodeIfPresent(UUID.self, forKey: .profileID)
        let rawOverride = (try? c.decodeIfPresent(String.self, forKey: .modelOverride))?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelOverride = (rawOverride?.isEmpty == false) ? rawOverride : nil
        preferredTransport = (try? c.decodeIfPresent(AIRealtimeVoiceTransportKind.self, forKey: .preferredTransport)) ?? .auto
        let decodedEffort = try? c.decodeIfPresent(AIRealtimeThinkingEffort.self, forKey: .thinkingEffort)
        let rawVoice = (try? c.decodeIfPresent(String.self, forKey: .voiceName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceName = (rawVoice?.isEmpty == false) ? rawVoice : nil
        let decodedVersion = (try? c.decodeIfPresent(Int.self, forKey: .preferenceVersion)) ?? 1
        preferenceVersion = max(decodedVersion, 3)
        if decodedVersion < 3 {
            // 从旧版 v1/v2 升级时，将默认的「关闭」自动提升为「低」以大幅改善看屏精准度与复杂操控；若用户在 v3 后手动调回「关闭」则原样保留。
            if decodedEffort == nil || decodedEffort == .off {
                thinkingEffort = .low
            } else {
                thinkingEffort = decodedEffort ?? .low
            }
        } else {
            thinkingEffort = decodedEffort ?? .low
        }
        if decodedVersion < 2 {
            // 从旧版 v1 升级时自动切换为默认静默执行（直接办事不念废话），用户后续手动打开语音播报会按 v2+ 持久化。
            enableVoicePlayback = false
        } else {
            enableVoicePlayback = (try? c.decodeIfPresent(Bool.self, forKey: .enableVoicePlayback)) ?? false
        }
        // 旧版快照默认严格关闭付费云端 TTS，绝不偷偷触发扣费
        allowPaidCloudTTS = (try? c.decodeIfPresent(Bool.self, forKey: .allowPaidCloudTTS)) ?? false
        enableBargeIn = (try? c.decodeIfPresent(Bool.self, forKey: .enableBargeIn)) ?? true
        showSubtitles = (try? c.decodeIfPresent(Bool.self, forKey: .showSubtitles)) ?? true
    }
}

/// AI 讲题（一对一白板老师）角色槽位绑定（第 5 槽位，100% 向下兼容旧版 3/4 槽位存档）。
public struct AITeachingRoleBinding: Codable, Hashable, Sendable {
    public static let supportedSpeechRates: [Double] = [0.8, 1.0, 1.25, 1.5]
    public static let defaultSpeechRate: Double = 1.0
    public static let minSilenceCommitSeconds: Double = 0.4
    public static let maxSilenceCommitSeconds: Double = 2.5
    public static let defaultSilenceCommitSeconds: Double = 0.8
    public static let minBargeInSensitivity: Double = 0.1
    public static let maxBargeInSensitivity: Double = 1.0
    public static let defaultBargeInSensitivity: Double = 0.55

    /// 讲题功能总开关（关闭时编辑器完全回到既有普通助手行为）。
    public var isEnabled: Bool
    /// 二期动态二维几何总开关（关闭时自动退回静态图卡）。
    public var isDynamicGeometryEnabled: Bool
    /// 模型跟随策略（跟随识别、跟随实时语音或独立自定义）。
    public var followMode: AITeachingModelFollowMode
    /// 当 `followMode == .custom` 时绑定的服务商 ID。
    public var profileID: UUID?
    /// 可选模型覆写（空字符串自动归一化为 `nil`）。
    public var modelOverride: String?
    /// 输出协议偏好（自动 / 工具调用 / JSONL 流）。
    public var protocolPreference: AITeachingProtocolPreference
    /// 默认讲题风格（精讲 / 仅提示 / 从错步讲）。
    public var defaultStyle: AITeachingDefaultStyle
    /// 播放倍速（仅允许 0.8、1.0、1.25、1.5，默认 1.0）。
    public var speechRate: Double
    /// 首选端侧中文系统音色标识（默认 `nil` 自动优选高品中文人声，绝不写死 macOS Tingting）。
    public var preferredLocalVoiceID: String?
    /// 仅使用本机端侧语音识别（开启后严格检查 `supportsOnDeviceRecognition`，不可用则报错回退键盘，绝不偷走云端）。
    public var onDeviceSpeechRecognitionOnly: Bool
    /// 连续对话静音自动断句秒数（范围 `0.4...2.5`，默认 `0.8`）。
    public var silenceCommitSeconds: Double
    /// 播音期间免按键语音插话打断总开关（默认 `true`）。
    public var handsFreeBargeInEnabled: Bool
    /// 免按键插话灵敏度（范围 `0.1...1.0`，默认 `0.55`）。
    public var bargeInSensitivity: Double
    /// 追问分支结束后是否自动回到主线继续讲解（默认 `false`，交给学生决定）。
    public var autoContinueAfterBranch: Bool
    /// 外接学生屏是否展示已公开字幕（默认 `true`）。
    public var showSubtitlesOnExternalDisplay: Bool
    /// 套索/取材后是否先进入核对条确认再发送给模型（默认 `true`）。
    public var confirmMaterialBeforeSend: Bool
    /// 独立讲题板默认布局（自适应 / 左右并排 / 上下排布）。
    public var defaultBoardLayout: AITeachingBoardLayoutMode
    /// 默认学段（自动 / 小学 / 初中 / 高中，默认 `.auto`）。
    public var defaultGradeLevel: AITeachingGradeLevel
    /// 讲题画布护眼主题（护眼米黄 / 深黑板 / 跟随系统，默认 `.warmIvory`）。
    public var canvasTheme: AITeachingCanvasTheme
    /// 讲题独立思考强度（默认 `.auto`，自动启用低延迟快速思考以缩短首字等待时间）。
    public var thinkingEffort: AIThinkingEffortLevel

    public init(
        isEnabled: Bool = true,
        isDynamicGeometryEnabled: Bool = true,
        followMode: AITeachingModelFollowMode = .followRecognition,
        profileID: UUID? = nil,
        modelOverride: String? = nil,
        protocolPreference: AITeachingProtocolPreference = .auto,
        defaultStyle: AITeachingDefaultStyle = .detailed,
        speechRate: Double = AITeachingRoleBinding.defaultSpeechRate,
        preferredLocalVoiceID: String? = nil,
        onDeviceSpeechRecognitionOnly: Bool = false,
        silenceCommitSeconds: Double = AITeachingRoleBinding.defaultSilenceCommitSeconds,
        handsFreeBargeInEnabled: Bool = true,
        bargeInSensitivity: Double = AITeachingRoleBinding.defaultBargeInSensitivity,
        autoContinueAfterBranch: Bool = false,
        showSubtitlesOnExternalDisplay: Bool = true,
        confirmMaterialBeforeSend: Bool = true,
        defaultBoardLayout: AITeachingBoardLayoutMode = .auto,
        defaultGradeLevel: AITeachingGradeLevel = .auto,
        canvasTheme: AITeachingCanvasTheme = .warmIvory,
        thinkingEffort: AIThinkingEffortLevel = .auto
    ) {
        self.isEnabled = isEnabled
        self.isDynamicGeometryEnabled = isDynamicGeometryEnabled
        self.followMode = followMode
        self.profileID = profileID
        let trimmedModel = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        self.protocolPreference = protocolPreference
        self.defaultStyle = defaultStyle
        self.speechRate = Self.normalizedSpeechRate(speechRate)
        let trimmedVoice = preferredLocalVoiceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredLocalVoiceID = (trimmedVoice?.isEmpty == false) ? trimmedVoice : nil
        self.onDeviceSpeechRecognitionOnly = onDeviceSpeechRecognitionOnly
        self.silenceCommitSeconds = Self.clampSilenceCommitSeconds(silenceCommitSeconds)
        self.handsFreeBargeInEnabled = handsFreeBargeInEnabled
        self.bargeInSensitivity = Self.clampBargeInSensitivity(bargeInSensitivity)
        self.autoContinueAfterBranch = autoContinueAfterBranch
        self.showSubtitlesOnExternalDisplay = showSubtitlesOnExternalDisplay
        self.confirmMaterialBeforeSend = confirmMaterialBeforeSend
        self.defaultBoardLayout = defaultBoardLayout
        self.defaultGradeLevel = defaultGradeLevel
        self.canvasTheme = canvasTheme
        self.thinkingEffort = thinkingEffort
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case isDynamicGeometryEnabled
        case followMode
        case profileID
        case modelOverride
        case protocolPreference
        case defaultStyle
        case speechRate
        case preferredLocalVoiceID
        case onDeviceSpeechRecognitionOnly
        case silenceCommitSeconds
        case handsFreeBargeInEnabled
        case bargeInSensitivity
        case autoContinueAfterBranch
        case showSubtitlesOnExternalDisplay
        case confirmMaterialBeforeSend
        case defaultBoardLayout
        case defaultGradeLevel
        case canvasTheme
        case thinkingEffort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        isDynamicGeometryEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isDynamicGeometryEnabled)) ?? true
        followMode = (try? c.decodeIfPresent(AITeachingModelFollowMode.self, forKey: .followMode)) ?? .followRecognition
        profileID = try? c.decodeIfPresent(UUID.self, forKey: .profileID)
        let rawModel = (try? c.decodeIfPresent(String.self, forKey: .modelOverride))?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelOverride = (rawModel?.isEmpty == false) ? rawModel : nil
        protocolPreference = (try? c.decodeIfPresent(AITeachingProtocolPreference.self, forKey: .protocolPreference)) ?? .auto
        defaultStyle = (try? c.decodeIfPresent(AITeachingDefaultStyle.self, forKey: .defaultStyle)) ?? .detailed
        let rawRate = (try? c.decodeIfPresent(Double.self, forKey: .speechRate)) ?? Self.defaultSpeechRate
        speechRate = Self.normalizedSpeechRate(rawRate)
        let rawVoice = (try? c.decodeIfPresent(String.self, forKey: .preferredLocalVoiceID))?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferredLocalVoiceID = (rawVoice?.isEmpty == false) ? rawVoice : nil
        onDeviceSpeechRecognitionOnly = (try? c.decodeIfPresent(Bool.self, forKey: .onDeviceSpeechRecognitionOnly)) ?? false
        let rawSilence = (try? c.decodeIfPresent(Double.self, forKey: .silenceCommitSeconds)) ?? Self.defaultSilenceCommitSeconds
        silenceCommitSeconds = Self.clampSilenceCommitSeconds(rawSilence)
        handsFreeBargeInEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .handsFreeBargeInEnabled)) ?? true
        let rawSensitivity = (try? c.decodeIfPresent(Double.self, forKey: .bargeInSensitivity)) ?? Self.defaultBargeInSensitivity
        bargeInSensitivity = Self.clampBargeInSensitivity(rawSensitivity)
        autoContinueAfterBranch = (try? c.decodeIfPresent(Bool.self, forKey: .autoContinueAfterBranch)) ?? false
        showSubtitlesOnExternalDisplay = (try? c.decodeIfPresent(Bool.self, forKey: .showSubtitlesOnExternalDisplay)) ?? true
        confirmMaterialBeforeSend = (try? c.decodeIfPresent(Bool.self, forKey: .confirmMaterialBeforeSend)) ?? true
        defaultBoardLayout = (try? c.decodeIfPresent(AITeachingBoardLayoutMode.self, forKey: .defaultBoardLayout)) ?? .auto
        defaultGradeLevel = (try? c.decodeIfPresent(AITeachingGradeLevel.self, forKey: .defaultGradeLevel)) ?? .auto
        canvasTheme = (try? c.decodeIfPresent(AITeachingCanvasTheme.self, forKey: .canvasTheme)) ?? .warmIvory
        thinkingEffort = (try? c.decodeIfPresent(AIThinkingEffortLevel.self, forKey: .thinkingEffort)) ?? .auto
    }

    /// 将任意输入语速钳位并吸附到受支持的 4 档倍速（`0.8, 1.0, 1.25, 1.5`）。
    public static func normalizedSpeechRate(_ value: Double) -> Double {
        if value.isNaN { return defaultSpeechRate }
        if value == .infinity { return supportedSpeechRates.last ?? defaultSpeechRate }
        if value == -.infinity { return supportedSpeechRates.first ?? defaultSpeechRate }
        let clamped = min(max(value, supportedSpeechRates.first ?? 0.8), supportedSpeechRates.last ?? 1.5)
        return supportedSpeechRates.min { abs($0 - clamped) < abs($1 - clamped) } ?? defaultSpeechRate
    }

    /// 将静音自动断句秒数严格钳位在 `0.4...2.5` 范围内。
    public static func clampSilenceCommitSeconds(_ value: Double) -> Double {
        if value.isNaN { return defaultSilenceCommitSeconds }
        if value == .infinity { return maxSilenceCommitSeconds }
        if value == -.infinity { return minSilenceCommitSeconds }
        return min(max(value, minSilenceCommitSeconds), maxSilenceCommitSeconds)
    }

    /// 将免按键插话灵敏度严格钳位在 `0.1...1.0` 范围内。
    public static func clampBargeInSensitivity(_ value: Double) -> Double {
        if value.isNaN { return defaultBargeInSensitivity }
        if value == .infinity { return maxBargeInSensitivity }
        if value == -.infinity { return minBargeInSensitivity }
        return min(max(value, minBargeInSensitivity), maxBargeInSensitivity)
    }
}

/// 本地端侧语音引擎配置（第 6 槽位，100% 向下兼容旧版 3/4/5 槽位快照；绝不含明文 Token）。
public struct LocalVoiceSettingsBinding: Codable, Hashable, Sendable {
    /// 默认启用本地 NeuTTS Mini 1 作为首选免费语音合成引擎。
    public var preferLocalNeuTTS: Bool
    /// 首选 NeuTTS 中文预置音色 ID（默认 `neutts:lin`）。
    public var preferredNeuTTSVoiceID: String
    /// 若已下载可选 Apple Neural Engine CoreML 加速包则自动启用（模拟器构建会自动强制关闭）。
    public var enableNeuTTSANEAcceleration: Bool
    /// 开启数学/单字母/几何点名口播规范化，解决机械念字母不准问题。
    public var enableMathLetterSpeechNormalization: Bool
    /// 默认启用本地 SenseVoice-Small 抗口音语音识别引擎。
    public var preferLocalSenseVoiceASR: Bool
    /// 本地语音识别默认语言模式（默认 `.auto` 自动中英粤混说）。
    public var asrLanguageMode: LocalASRLanguageMode
    /// 开启数学/字母语音识别后处理与同音词纠错。
    public var enableASRMathPostProcessing: Bool
    /// 当本地语音模型尚未下载时是否临时回退系统语音引擎（默认开启，确保未下载模型时仍可用）。
    public var fallbackToSystemVoiceWhenModelMissing: Bool
    /// 本地模型首选下载源策略（默认免登录 SHA-256 强校验镜像）。
    public var preferredDownloadSource: LocalVoiceDownloadSource
    /// 可选自定义模型镜像根地址（留空自动归一化为 `nil`）。
    public var customModelMirrorBaseURL: String?

    public init(
        preferLocalNeuTTS: Bool = true,
        preferredNeuTTSVoiceID: String = LocalTTSVoicePreset.defaultVoiceID,
        enableNeuTTSANEAcceleration: Bool = true,
        enableMathLetterSpeechNormalization: Bool = true,
        preferLocalSenseVoiceASR: Bool = true,
        asrLanguageMode: LocalASRLanguageMode = .auto,
        enableASRMathPostProcessing: Bool = true,
        fallbackToSystemVoiceWhenModelMissing: Bool = true,
        preferredDownloadSource: LocalVoiceDownloadSource = .verifiedMirror,
        customModelMirrorBaseURL: String? = nil
    ) {
        self.preferLocalNeuTTS = preferLocalNeuTTS
        let trimmedVoice = preferredNeuTTSVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredNeuTTSVoiceID = trimmedVoice.isEmpty ? LocalTTSVoicePreset.defaultVoiceID : trimmedVoice
        self.enableNeuTTSANEAcceleration = enableNeuTTSANEAcceleration
        self.enableMathLetterSpeechNormalization = enableMathLetterSpeechNormalization
        self.preferLocalSenseVoiceASR = preferLocalSenseVoiceASR
        self.asrLanguageMode = asrLanguageMode
        self.enableASRMathPostProcessing = enableASRMathPostProcessing
        self.fallbackToSystemVoiceWhenModelMissing = fallbackToSystemVoiceWhenModelMissing
        self.preferredDownloadSource = preferredDownloadSource
        let trimmedMirror = customModelMirrorBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customModelMirrorBaseURL = (trimmedMirror?.isEmpty == false) ? trimmedMirror : nil
    }

    private enum CodingKeys: String, CodingKey {
        case preferLocalNeuTTS
        case preferredNeuTTSVoiceID
        case enableNeuTTSANEAcceleration
        case enableMathLetterSpeechNormalization
        case preferLocalSenseVoiceASR
        case asrLanguageMode
        case enableASRMathPostProcessing
        case fallbackToSystemVoiceWhenModelMissing
        case preferredDownloadSource
        case customModelMirrorBaseURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preferLocalNeuTTS = (try? c.decodeIfPresent(Bool.self, forKey: .preferLocalNeuTTS)) ?? true
        let rawVoice = (try? c.decodeIfPresent(String.self, forKey: .preferredNeuTTSVoiceID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        preferredNeuTTSVoiceID = (rawVoice?.isEmpty == false) ? rawVoice! : LocalTTSVoicePreset.defaultVoiceID
        enableNeuTTSANEAcceleration = (try? c.decodeIfPresent(Bool.self, forKey: .enableNeuTTSANEAcceleration)) ?? true
        enableMathLetterSpeechNormalization = (try? c.decodeIfPresent(Bool.self, forKey: .enableMathLetterSpeechNormalization)) ?? true
        preferLocalSenseVoiceASR = (try? c.decodeIfPresent(Bool.self, forKey: .preferLocalSenseVoiceASR)) ?? true
        asrLanguageMode = (try? c.decodeIfPresent(LocalASRLanguageMode.self, forKey: .asrLanguageMode)) ?? .auto
        enableASRMathPostProcessing = (try? c.decodeIfPresent(Bool.self, forKey: .enableASRMathPostProcessing)) ?? true
        fallbackToSystemVoiceWhenModelMissing = (try? c.decodeIfPresent(Bool.self, forKey: .fallbackToSystemVoiceWhenModelMissing)) ?? true
        preferredDownloadSource = (try? c.decodeIfPresent(LocalVoiceDownloadSource.self, forKey: .preferredDownloadSource)) ?? .verifiedMirror
        let rawMirror = (try? c.decodeIfPresent(String.self, forKey: .customModelMirrorBaseURL))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        customModelMirrorBaseURL = (rawMirror?.isEmpty == false) ? rawMirror : nil
    }

    /// 解析实际用于下载器的源配置（若用户设置了自定义镜像且选中自定义源则注入该 URL）。
    public var effectiveDownloadSource: LocalVoiceDownloadSource {
        switch preferredDownloadSource {
        case .customBaseURL(let embedded):
            let trimmed = embedded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return .customBaseURL(trimmed) }
            if let fallback = customModelMirrorBaseURL, !fallback.isEmpty {
                return .customBaseURL(fallback)
            }
            return .verifiedMirror
        default:
            return preferredDownloadSource
        }
    }
}

/// 统一 AI 角色绑定结构（保留既有 5 槽位并无破坏性扩展第 6 槽位 `localVoice`）。
public struct AIRoleBindings: Codable, Hashable, Sendable {
    public var recognition: AIRecognitionRoleBinding
    public var authoring: AIAuthoringRoleBinding
    public var critic: AICriticRoleBinding
    public var realtimeVoice: AIRealtimeVoiceRoleBinding
    public var teaching: AITeachingRoleBinding
    public var localVoice: LocalVoiceSettingsBinding

    public init(
        recognition: AIRecognitionRoleBinding = AIRecognitionRoleBinding(),
        authoring: AIAuthoringRoleBinding = AIAuthoringRoleBinding(),
        critic: AICriticRoleBinding = AICriticRoleBinding(),
        realtimeVoice: AIRealtimeVoiceRoleBinding = AIRealtimeVoiceRoleBinding(),
        teaching: AITeachingRoleBinding = AITeachingRoleBinding(),
        localVoice: LocalVoiceSettingsBinding = LocalVoiceSettingsBinding()
    ) {
        self.recognition = recognition
        self.authoring = authoring
        self.critic = critic
        self.realtimeVoice = realtimeVoice
        self.teaching = teaching
        self.localVoice = localVoice
    }

    private enum CodingKeys: String, CodingKey {
        case recognition, authoring, critic, realtimeVoice, teaching, localVoice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recognition = (try? c.decodeIfPresent(AIRecognitionRoleBinding.self, forKey: .recognition)) ?? AIRecognitionRoleBinding()
        authoring = (try? c.decodeIfPresent(AIAuthoringRoleBinding.self, forKey: .authoring)) ?? AIAuthoringRoleBinding()
        critic = (try? c.decodeIfPresent(AICriticRoleBinding.self, forKey: .critic)) ?? AICriticRoleBinding()
        realtimeVoice = (try? c.decodeIfPresent(AIRealtimeVoiceRoleBinding.self, forKey: .realtimeVoice)) ?? AIRealtimeVoiceRoleBinding()
        teaching = (try? c.decodeIfPresent(AITeachingRoleBinding.self, forKey: .teaching)) ?? AITeachingRoleBinding()
        localVoice = (try? c.decodeIfPresent(LocalVoiceSettingsBinding.self, forKey: .localVoice)) ?? LocalVoiceSettingsBinding()
    }
}

/// 统一 AI 角色绑定别名（便于讲题与外部模块按统一语义引用）。
public typealias UnifiedAIRoleBindings = AIRoleBindings

/// 幂等无损迁移标记（按桶独立记录，绝不因锁屏误标完成）。
public struct AIMigrationState: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var bucketAMigrated: Bool
    public var bucketBMigrated: Bool
    public var migratedLegacyRecognitionIDs: [UUID]

    public init(
        schemaVersion: Int = 1,
        bucketAMigrated: Bool = false,
        bucketBMigrated: Bool = false,
        migratedLegacyRecognitionIDs: [UUID] = []
    ) {
        self.schemaVersion = schemaVersion
        self.bucketAMigrated = bucketAMigrated
        self.bucketBMigrated = bucketBMigrated
        self.migratedLegacyRecognitionIDs = migratedLegacyRecognitionIDs
    }
}

/// 落盘至 `Application Support/InkBridgeSettings/UnifiedAIProfiles.v1.json` 的快照（不含任何明文密钥）。
public struct UnifiedAIServiceSnapshot: Codable, Hashable, Sendable {
    public var schemaVersion: Int
    public var profiles: [AIServiceProfile]
    public var bindings: AIRoleBindings
    public var migration: AIMigrationState

    public init(
        schemaVersion: Int = 1,
        profiles: [AIServiceProfile] = [],
        bindings: AIRoleBindings = AIRoleBindings(),
        migration: AIMigrationState = AIMigrationState()
    ) {
        self.schemaVersion = schemaVersion
        self.profiles = profiles
        self.bindings = bindings
        self.migration = migration
    }
}

/// 双桶无损迁移执行结果摘要。
public struct AIMigrationOutcome: Equatable, Sendable {
    public var bucketAImportedCount: Int = 0
    public var bucketARecoveredIDs: Set<UUID> = []
    public var bucketAReadFailed: Bool = false
    public var bucketBImportedNew: Bool = false
    public var bucketBReusedProfileID: UUID? = nil
    public var bucketBReadFailed: Bool = false
    public var didMutateStore: Bool = false

    public init(
        bucketAImportedCount: Int = 0,
        bucketARecoveredIDs: Set<UUID> = [],
        bucketAReadFailed: Bool = false,
        bucketBImportedNew: Bool = false,
        bucketBReusedProfileID: UUID? = nil,
        bucketBReadFailed: Bool = false,
        didMutateStore: Bool = false
    ) {
        self.bucketAImportedCount = bucketAImportedCount
        self.bucketARecoveredIDs = bucketARecoveredIDs
        self.bucketAReadFailed = bucketAReadFailed
        self.bucketBImportedNew = bucketBImportedNew
        self.bucketBReusedProfileID = bucketBReusedProfileID
        self.bucketBReadFailed = bucketBReadFailed
        self.didMutateStore = didMutateStore
    }
}

/// 统一 AI 服务商池错误类型。
public enum UnifiedAIServiceError: Error, Equatable, Sendable, LocalizedError {
    case invalidProfileID(String)
    case profileNotFound(UUID)
    case invalidBaseURL(String)
    case invalidModel(String)
    case missingAPIKey(String)
    case unsupportedRole(String)
    case keychainUnavailable(String)
    case cannotDeleteLastProfile

    public var errorDescription: String? {
        switch self {
        case .invalidProfileID(let raw):
            return "无效的服务商方案标识：\(raw)"
        case .profileNotFound:
            return "未找到指定的 AI 服务商方案。"
        case .invalidBaseURL(let url):
            return "无效的服务地址（Base URL）：\(url)"
        case .invalidModel(let model):
            return "模型名称无效或不能为空：\(model)"
        case .missingAPIKey(let name):
            return "服务商「\(name)」尚未保存 API Key，请先填写密钥。"
        case .unsupportedRole(let role):
            return "不支持的 AI 角色槽位：\(role)"
        case .keychainUnavailable(let detail):
            return "无法访问系统钥匙串，请解锁设备后重试（\(detail)）。"
        case .cannotDeleteLastProfile:
            return "至少保留一个 AI 服务商方案。"
        }
    }
}

/// 快速新建服务商时的内置模板（仅预填公开地址与默认协议，不含密钥）。
public struct AIServicePresetTemplate: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: String
    public let name: String
    public let provider: AIProtocolKind
    public let baseURL: String
    public let auth: AIAuthMode
    public let modelsPath: String?
    public let defaultModel: String

    public init(
        id: String,
        category: String,
        name: String,
        provider: AIProtocolKind,
        baseURL: String,
        auth: AIAuthMode = .auto,
        modelsPath: String? = nil,
        defaultModel: String? = nil
    ) {
        self.id = id
        self.category = category
        self.name = name
        self.provider = provider
        self.baseURL = baseURL
        self.auth = auth
        self.modelsPath = modelsPath
        self.defaultModel = defaultModel ?? provider.defaultModel
    }

    public static let catalog: [AIServicePresetTemplate] = [
        .init(id: "openai", category: "常用服务", name: "OpenAI", provider: .openai, baseURL: "https://api.openai.com/v1"),
        .init(id: "openai-responses", category: "常用服务", name: "OpenAI Responses", provider: .responses, baseURL: "https://api.openai.com/v1"),
        .init(id: "anthropic", category: "常用服务", name: "Claude", provider: .anthropic, baseURL: "https://api.anthropic.com/v1"),
        .init(id: "google", category: "常用服务", name: "Gemini", provider: .google, baseURL: "https://generativelanguage.googleapis.com/v1beta"),
        .init(id: "openrouter", category: "常用服务", name: "OpenRouter", provider: .openai, baseURL: "https://openrouter.ai/api/v1", modelsPath: "/api/v1/models/user", defaultModel: "openai/gpt-4o"),
        .init(id: "azure-openai", category: "常用服务", name: "Azure OpenAI", provider: .openai, baseURL: "https://your-resource.openai.azure.com/openai/v1", auth: .azure),
        .init(id: "deepseek", category: "国内服务", name: "DeepSeek", provider: .deepseek, baseURL: "https://api.deepseek.com", defaultModel: "deepseek-chat"),
        .init(id: "alibaba", category: "国内服务", name: "通义千问", provider: .alibaba, baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-vl-max"),
        .init(id: "kimi-code", category: "国内服务", name: "Kimi Code", provider: .openai, baseURL: "https://api.kimi.com/coding/v1", defaultModel: "kimi-for-coding"),
        .init(id: "kimi-moonshot", category: "国内服务", name: "Kimi", provider: .openai, baseURL: "https://api.moonshot.cn/v1", defaultModel: "kimi-k2.5"),
        .init(id: "zhipu", category: "国内服务", name: "智谱 GLM", provider: .openai, baseURL: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "glm-4.5v"),
        .init(id: "volces", category: "国内服务", name: "豆包", provider: .openai, baseURL: "https://ark.cn-beijing.volces.com/api/v3", defaultModel: "doubao-1-5-vision-pro-32k"),
        .init(id: "siliconflow", category: "国内服务", name: "硅基流动", provider: .openai, baseURL: "https://api.siliconflow.cn/v1", defaultModel: "Qwen/Qwen2.5-VL-72B-Instruct"),
        .init(id: "mistral", category: "更多服务", name: "Mistral", provider: .mistral, baseURL: "https://api.mistral.ai/v1"),
        .init(id: "cohere", category: "更多服务", name: "Cohere", provider: .cohere, baseURL: "https://api.cohere.com/v2"),
        .init(id: "bedrock", category: "更多服务", name: "Bedrock", provider: .bedrock, baseURL: "https://bedrock-runtime.us-east-1.amazonaws.com"),
        .init(id: "ollama-local", category: "本地服务", name: "Ollama", provider: .ollama, baseURL: "http://127.0.0.1:11434/api", auth: .none),
        .init(id: "lmstudio-local", category: "本地服务", name: "LM Studio", provider: .openai, baseURL: "http://127.0.0.1:1234/v1", auth: .none)
    ]
}

// MARK: - UnifiedAIServiceStore

/// 墨页统一 AI 服务商池与角色绑定仓库：
/// - 统一管理全部 AI 服务商元数据与独立加密 Keychain 密钥（`com.inkbridge.ai.unified.v1` / `profile.<uuid>`）。
/// - 100% 无损幂等迁移原有桶 A（笔记识别 `com.inkbridge.ai.credentials`）与桶 B（HTMLAgent `com.inkbridge.authoring.model / connection.v1`），绝不删除或覆盖任何旧桶数据。
/// - 支持三角色槽位绑定：`recognition`（笔记识别与画图）、`authoring`（AI 开发与建站）、`critic`（视觉验收官，可选，留空自动跟随 `authoring`）。
@MainActor
@Observable
public final class UnifiedAIServiceStore {
    public static let unifiedKeychainService = "com.inkbridge.ai.unified.v1"
    public static let legacyRecognitionKeychainService = "com.inkbridge.ai.credentials"
    public nonisolated static let huggingFaceTokenKeychainAccount = "localvoice.huggingface.token"
    public static let defaultStorageRelativePath = "InkBridgeSettings/UnifiedAIProfiles.v1.json"

    public static let shared: UnifiedAIServiceStore = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let storageURL = appSupport?.appendingPathComponent(defaultStorageRelativePath)
        let legacyBackupURL = appSupport?.appendingPathComponent("InkBridgeSettings/RecognitionProfiles.json")
        return UnifiedAIServiceStore(
            storageURL: storageURL,
            unifiedKeychain: AIKeychainStore(service: unifiedKeychainService),
            legacyRecognitionKeychain: AIKeychainStore(service: legacyRecognitionKeychainService),
            legacyRecognitionDefaults: .standard,
            legacyRecognitionBackupURL: legacyBackupURL
        )
    }()

    // MARK: 可观察公开状态

    // 读取密钥期间即使切换方案后又切回，也不能提交旧请求。
    @ObservationIgnored private var teachingAccessRevision: UInt64 = 0
    public private(set) var profiles: [AIServiceProfile] = [] {
        didSet { teachingAccessRevision &+= 1 }
    }
    public private(set) var bindings: AIRoleBindings = AIRoleBindings() {
        didSet { teachingAccessRevision &+= 1 }
    }
    public private(set) var migrationState: AIMigrationState = AIMigrationState()
    public private(set) var lastMigrationWarning: String?
    public private(set) var recoveredLegacyRecognitionIDs: Set<UUID> = []
    /// 文件在磁盘上存在但损坏无法解码时置 true，绝不用空白模板覆盖用户原文件。
    public private(set) var hasCorruptDiskSnapshot: Bool = false

    // MARK: 变更同步回调（供桥接层实时通知识别端与开发工坊）

    @ObservationIgnored public var onRecognitionBindingChanged: (@MainActor (AIConfigurationCatalog) -> Void)?
    @ObservationIgnored public var onAuthoringOrCriticBindingChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var onRealtimeVoiceBindingChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var onTeachingBindingChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var onLocalVoiceBindingChanged: (@MainActor () -> Void)?

    // MARK: 内部依赖

    @ObservationIgnored public let storageURL: URL?
    @ObservationIgnored public let unifiedKeychain: any AIKeychainStoring
    @ObservationIgnored private let legacyRecognitionKeychain: (any AIKeychainStoring)?
    @ObservationIgnored private let legacyRecognitionDefaults: UserDefaults?
    @ObservationIgnored private let legacyRecognitionBackupURL: URL?
    @ObservationIgnored private let legacyURLCache: URLCache
    @ObservationIgnored private let legacySavedProfilesProvider: (() throws -> [UUID: Date])?
    @ObservationIgnored private var apiKeyPresenceCache: [UUID: Bool] = [:]

    public init(
        storageURL: URL?,
        unifiedKeychain: any AIKeychainStoring = InMemoryAIKeychainStore(),
        legacyRecognitionKeychain: (any AIKeychainStoring)? = nil,
        legacyRecognitionDefaults: UserDefaults? = nil,
        legacyRecognitionBackupURL: URL? = nil,
        legacyURLCache: URLCache = .shared,
        legacySavedProfilesProvider: (() throws -> [UUID: Date])? = nil
    ) {
        self.storageURL = storageURL
        self.unifiedKeychain = unifiedKeychain
        self.legacyRecognitionKeychain = legacyRecognitionKeychain
        self.legacyRecognitionDefaults = legacyRecognitionDefaults
        self.legacyRecognitionBackupURL = legacyRecognitionBackupURL
        self.legacyURLCache = legacyURLCache
        self.legacySavedProfilesProvider = legacySavedProfilesProvider
        loadFromDisk()
    }

    // MARK: - 100% 无损幂等双桶迁移

    /// 便捷重载：通过闭包读取桶 B（若闭包抛出锁屏/钥匙串不可访问错误，自动延后补迁而不标为已迁移）。
    @discardableResult
    public func migrateLegacyIfNeeded(
        readLegacyAuthoring: () throws -> [String: Any]?
    ) -> AIMigrationOutcome {
        do {
            let fields = try readLegacyAuthoring()
            return migrateLegacyIfNeeded(legacyAuthoringFields: fields, legacyAuthoringReadFailed: false)
        } catch {
            return migrateLegacyIfNeeded(legacyAuthoringFields: nil, legacyAuthoringReadFailed: true)
        }
    }

    /// 100% 无损、幂等迁移原有桶 A（笔记识别）与桶 B（HTMLAgent 开发模型）：
    /// - 严格只读旧桶，绝不删除、清空或覆盖旧 Keychain / UserDefaults / RecognitionProfiles.json。
    /// - 桶 A 按原 UUID 导入，保留原活跃方案与所有触发/提示词配置。
    /// - 桶 B 若与桶 A 某项 `(provider, canonicalBaseURL, key)` 相同则复用该 `profileID` 并把编程模型写入 `authoring.modelOverride`；否则新建「原开发模型 · host」。
    /// - 锁屏兜底：任一桶读取 Keychain 失败时绝不标为已迁移，待前台解锁或进入设置页时自动补迁。
    @discardableResult
    public func migrateLegacyIfNeeded(
        legacyAuthoringFields: [String: Any]?,
        legacyAuthoringReadFailed: Bool = false
    ) -> AIMigrationOutcome {
        guard !hasCorruptDiskSnapshot else {
            return AIMigrationOutcome()
        }

        var outcome = AIMigrationOutcome()
        var changed = false
        var warnings: [String] = []

        // 1) 桶 A：只读导入笔记识别方案 + com.inkbridge.ai.credentials
        if !migrationState.bucketAMigrated {
            let bucketA = migrateBucketAReadOnly()
            outcome.bucketAImportedCount = bucketA.importedCount
            outcome.bucketARecoveredIDs = bucketA.recoveredIDs
            outcome.bucketAReadFailed = bucketA.readFailed
            if !bucketA.recoveredIDs.isEmpty {
                recoveredLegacyRecognitionIDs.formUnion(bucketA.recoveredIDs)
            }
            if bucketA.changed { changed = true }
            if bucketA.readFailed {
                warnings.append("部分原识别模型密钥因设备锁定暂未读取，解锁后将自动补迁。")
            } else {
                migrationState.bucketAMigrated = true
                changed = true
            }
        }

        // 2) 桶 B：只读导入原 HTMLAgent 开发连接（com.inkbridge.authoring.model / connection.v1）
        if !migrationState.bucketBMigrated {
            if legacyAuthoringReadFailed {
                outcome.bucketBReadFailed = true
                warnings.append("原开发模型密钥因设备锁定暂不可读，解锁后进入前台或打开设置将自动无损补迁。")
            } else if let fields = legacyAuthoringFields, !fields.isEmpty {
                let bucketB = migrateBucketBReadOnly(fields: fields)
                outcome.bucketBImportedNew = bucketB.importedNew
                outcome.bucketBReusedProfileID = bucketB.reusedProfileID
                outcome.bucketBReadFailed = bucketB.writeFailed
                if bucketB.changed { changed = true }
                if bucketB.writeFailed {
                    warnings.append("写入统一钥匙串时设备受保护，解锁后将自动重试迁移原开发模型。")
                } else {
                    migrationState.bucketBMigrated = true
                    changed = true
                }
            } else {
                // 旧桶 B 确实不存在记录，标记已完成并让 authoring 跟随当前识别方案（若有）
                migrationState.bucketBMigrated = true
                if bindings.authoring.profileID == nil {
                    bindings.authoring.profileID = bindings.recognition.profileID ?? profiles.first?.id
                }
                changed = true
            }
        }

        // 3) 若两桶均无历史配置（全新安装），预置开箱服务商模板，确保界面可用
        if profiles.isEmpty && migrationState.bucketAMigrated && migrationState.bucketBMigrated {
            profiles = AIServiceProfile.builtInStarterProfiles()
            let firstID = profiles.first?.id
            if bindings.recognition.profileID == nil { bindings.recognition.profileID = firstID }
            if bindings.authoring.profileID == nil { bindings.authoring.profileID = firstID }
            changed = true
        } else {
            // 确保已有绑定指向合法 profile
            if let firstID = profiles.first?.id {
                if bindings.recognition.profileID == nil || profile(id: bindings.recognition.profileID) == nil {
                    bindings.recognition.profileID = firstID
                    changed = true
                }
                if bindings.authoring.profileID == nil || profile(id: bindings.authoring.profileID) == nil {
                    bindings.authoring.profileID = bindings.recognition.profileID ?? firstID
                    changed = true
                }
            }
        }

        lastMigrationWarning = warnings.isEmpty ? nil : warnings.joined(separator: " ")

        if changed {
            outcome.didMutateStore = true
            persistToDisk()
            notifyRecognitionChanged()
            notifyAuthoringOrCriticChanged()
        }
        return outcome
    }

    private func migrateBucketAReadOnly() -> (importedCount: Int, recoveredIDs: Set<UUID>, readFailed: Bool, changed: Bool) {
        guard let legacyDefaults = legacyRecognitionDefaults else {
            return (0, [], false, false)
        }

        let (rawCatalog, hadPersistedData) = AIRecognitionProfiles.readLegacyCatalogReadOnly(
            defaults: legacyDefaults,
            backupURL: legacyRecognitionBackupURL
        )

        // 先触发只读孤立 UUID 恢复（绝不写旧桶）
        var recoveredIDs: Set<UUID> = []
        var effectiveCatalog = rawCatalog
        if let legacyKeychain = legacyRecognitionKeychain {
            let candidatesResult: Result<[UUID: Date], Error>
            if let provider = legacySavedProfilesProvider {
                candidatesResult = Result { try provider() }
            } else if let realStore = legacyKeychain as? AIKeychainStore {
                candidatesResult = Result { try realStore.savedProfiles() }
            } else {
                candidatesResult = .success([:])
            }

            switch candidatesResult {
            case .success(let candidates) where !candidates.isEmpty:
                let recovered = AIRecognitionProfiles.recoverKnownProfilesReadOnly(
                    baseCatalog: rawCatalog,
                    hadPersistedData: hadPersistedData,
                    candidates: candidates,
                    keychain: legacyKeychain,
                    cache: legacyURLCache
                )
                if !recovered.restoredIDs.isEmpty {
                    effectiveCatalog = recovered.catalog
                    recoveredIDs = recovered.restoredIDs
                }
            case .failure:
                // Keychain 锁定时不标记桶 A 完成，等待解锁重试
                return (0, [], true, false)
            default:
                break
            }
        }

        guard let catalog = effectiveCatalog, !catalog.presets.isEmpty else {
            return (0, recoveredIDs, false, false)
        }

        var importedCount = 0
        var readFailed = false
        var changed = false
        var migratedIDSet = Set(migrationState.migratedLegacyRecognitionIDs)

        for legacyConfig in catalog.presets {
            // 读取旧桶 A 密钥（严格只读）
            var legacyKey: String?
            if let legacyKeychain = legacyRecognitionKeychain {
                do {
                    legacyKey = try legacyKeychain.loadAPIKey(for: legacyConfig.keychainAccount)
                } catch {
                    readFailed = true
                    continue
                }
            }

            if let existingIndex = profiles.firstIndex(where: { $0.id == legacyConfig.id }) {
                // 幂等：已导入过则不覆盖用户在统一池的修改，仅在统一钥匙串尚无密钥且旧桶有密钥时补迁密钥
                if let key = legacyKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                    let existingUnifiedKey = try? unifiedKeychain.loadAPIKey(for: profiles[existingIndex].keychainAccount)
                    if existingUnifiedKey == nil || existingUnifiedKey?.isEmpty == true {
                        do {
                            try unifiedKeychain.saveAPIKey(key, for: profiles[existingIndex].keychainAccount)
                            apiKeyPresenceCache[profiles[existingIndex].id] = true
                            changed = true
                        } catch {
                            readFailed = true
                        }
                    }
                }
                if migratedIDSet.insert(legacyConfig.id).inserted {
                    migrationState.migratedLegacyRecognitionIDs.append(legacyConfig.id)
                    changed = true
                }
                continue
            }

            let protocolKind = legacyConfig.effectiveProtocolKind
            let newProfile = AIServiceProfile(
                id: legacyConfig.id,
                name: legacyConfig.presetName,
                provider: protocolKind,
                baseURL: legacyConfig.baseURL,
                auth: legacyConfig.authMode,
                modelsPath: legacyConfig.modelsPath,
                generationPath: legacyConfig.generationPath,
                root: legacyConfig.useRootPath,
                defaultModel: legacyConfig.model,
                cachedModels: legacyConfig.model.isEmpty ? [] : [legacyConfig.model],
                isEnabled: legacyConfig.isEnabled
            )

            if let key = legacyKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                do {
                    try unifiedKeychain.saveAPIKey(key, for: newProfile.keychainAccount)
                    apiKeyPresenceCache[newProfile.id] = true
                } catch {
                    readFailed = true
                    continue
                }
            }

            profiles.append(newProfile)
            if migratedIDSet.insert(legacyConfig.id).inserted {
                migrationState.migratedLegacyRecognitionIDs.append(legacyConfig.id)
            }
            importedCount += 1
            changed = true
        }

        if let active = catalog.activeConfiguration, profile(id: active.id) != nil {
            if bindings.recognition.profileID == nil {
                bindings.recognition = AIRecognitionRoleBinding(
                    profileID: active.id,
                    modelOverride: nil,
                    triggerMode: active.triggerMode,
                    autoTriggerDelaySeconds: active.autoTriggerDelaySeconds,
                    defaultTaskMode: active.defaultTaskMode,
                    systemPrompt: active.systemPrompt,
                    timeoutSeconds: active.timeoutSeconds,
                    isEnabled: active.isEnabled
                )
                changed = true
            }
        }

        return (importedCount, recoveredIDs, readFailed, changed)
    }

    private func migrateBucketBReadOnly(fields: [String: Any]) -> (importedNew: Bool, reusedProfileID: UUID?, writeFailed: Bool, changed: Bool) {
        let rawProvider = (fields["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "openai"
        let protocolKind = AIProtocolKind(rawValue: rawProvider) ?? .openai

        let rawBaseURL = (fields["baseURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedBaseURL = rawBaseURL.isEmpty ? protocolKind.defaultBaseURL : rawBaseURL
        let rawKey = (fields["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawModel = (fields["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawAuth = (fields["auth"] as? String) ?? (fields["resolvedAuth"] as? String)
        let authMode = AIAuthMode.fromAuthoringAuth(rawAuth, provider: protocolKind)
        let modelsPath = (fields["modelsPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let generationPath = (fields["generationPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = (fields["root"] as? Bool) ?? false

        let mode = fields["mode"] as? String
        let output = fields["output"] as? Int
        let tokenField = fields["tokenField"] as? String
        let info = (fields["info"] as? [String: Any]).flatMap(AIModelCapabilityInfo.init(dictionary:))

        let canonicalTargetURL = Self.canonicalBaseURL(resolvedBaseURL, provider: protocolKind)

        // 去重判定：若 (provider, canonicalBaseURL, key) 与桶 A 或已有方案完全一致，复用 profileID 并把原编程模型写入 authoring.modelOverride
        if let matchedIndex = findMatchingProfileIndex(
            provider: protocolKind,
            canonicalBaseURL: canonicalTargetURL,
            apiKey: rawKey,
            auth: authMode,
            modelsPath: modelsPath,
            generationPath: generationPath,
            root: root
        ) {
            let reusedID = profiles[matchedIndex].id
            if !rawModel.isEmpty {
                profiles[matchedIndex].rememberModel(rawModel)
            }
            bindings.authoring = AIAuthoringRoleBinding(
                profileID: reusedID,
                modelOverride: rawModel.isEmpty ? nil : rawModel,
                mode: mode,
                output: output,
                tokenField: tokenField,
                info: info
            )
            return (false, reusedID, false, true)
        }

        // URL / 协议 / Key 不同：新增独立方案「原开发模型 · <host>」并绑定至 authoring
        let host = URL(string: resolvedBaseURL)?.host ?? protocolKind.shortDisplayName
        let newProfile = AIServiceProfile(
            name: "原开发模型 · \(host)",
            provider: protocolKind,
            baseURL: resolvedBaseURL,
            auth: authMode,
            modelsPath: modelsPath,
            generationPath: generationPath,
            root: root,
            defaultModel: rawModel.isEmpty ? protocolKind.defaultModel : rawModel,
            cachedModels: rawModel.isEmpty ? [] : [rawModel]
        )

        if !rawKey.isEmpty && authMode != .none {
            do {
                try unifiedKeychain.saveAPIKey(rawKey, for: newProfile.keychainAccount)
                apiKeyPresenceCache[newProfile.id] = true
            } catch {
                return (false, nil, true, false)
            }
        }

        profiles.append(newProfile)
        bindings.authoring = AIAuthoringRoleBinding(
            profileID: newProfile.id,
            modelOverride: rawModel.isEmpty ? nil : rawModel,
            mode: mode,
            output: output,
            tokenField: tokenField,
            info: info
        )
        return (true, nil, false, true)
    }

    private func findMatchingProfileIndex(
        provider: AIProtocolKind,
        canonicalBaseURL: String,
        apiKey: String,
        auth: AIAuthMode,
        modelsPath: String?,
        generationPath: String?,
        root: Bool
    ) -> Int? {
        let normalizedModelsPath = (modelsPath?.isEmpty == false) ? modelsPath : nil
        let normalizedGenPath = (generationPath?.isEmpty == false) ? generationPath : nil

        for idx in profiles.indices {
            let candidate = profiles[idx]
            guard candidate.provider == provider else { continue }
            guard Self.canonicalBaseURL(candidate.baseURL, provider: candidate.provider) == canonicalBaseURL else { continue }
            guard candidate.root == root else { continue }
            if let normalizedModelsPath, candidate.modelsPath != nil, candidate.modelsPath != normalizedModelsPath {
                continue
            }
            if let normalizedGenPath, candidate.generationPath != nil, candidate.generationPath != normalizedGenPath {
                continue
            }
            let authCompatible = (candidate.auth == auth) || (candidate.auth == .auto && auth == .bearer && (provider != .anthropic && provider != .google))
                || (auth == .auto && candidate.auth == .bearer && (provider != .anthropic && provider != .google))
            guard authCompatible else { continue }

            let storedKey = ((try? unifiedKeychain.loadAPIKey(for: candidate.keychainAccount)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if storedKey == apiKey {
                return idx
            }
        }
        return nil
    }

    // MARK: - 服务商池 CRUD 与密钥管理（严禁触碰旧桶）

    public func profile(id: UUID?) -> AIServiceProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    public func loadAPIKey(for profileID: UUID) throws -> String? {
        guard let target = profile(id: profileID) else { return nil }
        return try unifiedKeychain.loadAPIKey(for: target.keychainAccount)
    }

    public func hasAPIKey(for profileID: UUID) -> Bool {
        if let cached = apiKeyPresenceCache[profileID] {
            return cached
        }
        do {
            guard let key = try loadAPIKey(for: profileID) else {
                if profile(id: profileID) != nil {
                    apiKeyPresenceCache[profileID] = false
                }
                return false
            }
            let present = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            apiKeyPresenceCache[profileID] = present
            return present
        } catch {
            // 锁屏/钥匙串暂不可访问时不写死 false，解锁后自动重查
            return false
        }
    }

    public func invalidateAPIKeyPresenceCache(for profileID: UUID? = nil) {
        if let profileID {
            apiKeyPresenceCache.removeValue(forKey: profileID)
        } else {
            apiKeyPresenceCache.removeAll()
        }
    }

    public func saveAPIKey(_ apiKey: String, for profileID: UUID) throws {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw UnifiedAIServiceError.profileNotFound(profileID)
        }
        let account = profiles[index].keychainAccount
        do {
            try unifiedKeychain.saveAPIKey(apiKey, for: account)
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
        apiKeyPresenceCache[profileID] = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        profiles[index].updatedAt = Date()
        persistToDisk()
        notifyRelevantRoles(forProfileID: profileID)
    }

    public func deleteAPIKey(for profileID: UUID) throws {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw UnifiedAIServiceError.profileNotFound(profileID)
        }
        let account = profiles[index].keychainAccount
        do {
            try unifiedKeychain.deleteAPIKey(for: account)
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
        apiKeyPresenceCache[profileID] = false
        profiles[index].updatedAt = Date()
        persistToDisk()
        notifyRelevantRoles(forProfileID: profileID)
    }

    public func upsertProfile(
        _ incoming: AIServiceProfile,
        apiKey: String? = nil,
        removeKeyIfEmpty: Bool = false
    ) throws {
        var normalized = incoming
        normalized.baseURL = normalized.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidBaseURL(normalized.baseURL) else {
            throw UnifiedAIServiceError.invalidBaseURL(normalized.baseURL)
        }
        normalized.defaultModel = normalized.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.defaultModel.isEmpty {
            normalized.rememberModel(normalized.defaultModel)
        }
        normalized.updatedAt = Date()

        if let rawKey = apiKey {
            let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                if !trimmedKey.isEmpty && normalized.auth != .none {
                    try unifiedKeychain.saveAPIKey(trimmedKey, for: normalized.keychainAccount)
                    apiKeyPresenceCache[normalized.id] = true
                } else if removeKeyIfEmpty || normalized.auth == .none {
                    try unifiedKeychain.deleteAPIKey(for: normalized.keychainAccount)
                    apiKeyPresenceCache[normalized.id] = false
                }
            } catch {
                throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
            }
        } else if normalized.auth == .none {
            try? unifiedKeychain.deleteAPIKey(for: normalized.keychainAccount)
            apiKeyPresenceCache[normalized.id] = false
        }

        if let index = profiles.firstIndex(where: { $0.id == normalized.id }) {
            normalized.createdAt = profiles[index].createdAt
            profiles[index] = normalized
        } else {
            profiles.append(normalized)
        }

        if bindings.recognition.profileID == nil {
            bindings.recognition.profileID = normalized.id
        }
        if bindings.authoring.profileID == nil {
            bindings.authoring.profileID = normalized.id
        }

        persistToDisk()
        notifyRelevantRoles(forProfileID: normalized.id)
    }

    public func deleteProfile(id: UUID) throws {
        guard profiles.count > 1 else {
            throw UnifiedAIServiceError.cannotDeleteLastProfile
        }
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw UnifiedAIServiceError.profileNotFound(id)
        }
        let account = profiles[index].keychainAccount
        // 仅清理统一 Keychain 桶中的条目，严禁删除旧双桶！
        do {
            try unifiedKeychain.deleteAPIKey(for: account)
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
        apiKeyPresenceCache.removeValue(forKey: id)

        let affectedRecognition = bindings.recognition.profileID == id
        let affectedAuthoring = bindings.authoring.profileID == id
        let affectedCritic = bindings.critic.profileID == id
        let affectedRealtimeVoice = bindings.realtimeVoice.profileID == id
        let affectedTeachingDirect = bindings.teaching.profileID == id
        let affectedTeaching = affectedTeachingDirect
            || (bindings.teaching.followMode == .followRecognition && affectedRecognition)
            || (bindings.teaching.followMode == .followRealtimeVoice && affectedRealtimeVoice)

        profiles.remove(at: index)
        let fallbackID = profiles.first?.id
        if affectedRecognition {
            bindings.recognition.profileID = fallbackID
            bindings.recognition.modelOverride = nil
        }
        if affectedAuthoring {
            bindings.authoring.profileID = fallbackID
            bindings.authoring.modelOverride = nil
        }
        if affectedCritic {
            bindings.critic = AICriticRoleBinding(profileID: nil, modelOverride: nil)
        }
        if affectedRealtimeVoice {
            bindings.realtimeVoice.profileID = nil
            bindings.realtimeVoice.modelOverride = nil
        }
        if affectedTeachingDirect {
            bindings.teaching.profileID = nil
            bindings.teaching.modelOverride = nil
            if bindings.teaching.followMode == .custom {
                bindings.teaching.followMode = .followRecognition
            }
        }

        persistToDisk()
        if affectedRecognition { notifyRecognitionChanged() }
        if affectedAuthoring || affectedCritic { notifyAuthoringOrCriticChanged() }
        if affectedRealtimeVoice { notifyRealtimeVoiceChanged() }
        if affectedTeaching { notifyTeachingChanged() }
    }

    public func updateCachedModels(_ models: [String], for profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var merged = models
        if !profiles[index].defaultModel.isEmpty {
            merged.append(profiles[index].defaultModel)
        }
        let deduped = AIServiceProfile.dedupeModels(merged)
        guard deduped != profiles[index].cachedModels else { return }
        profiles[index].cachedModels = Array(deduped.prefix(80))
        profiles[index].updatedAt = Date()
        persistToDisk()
        notifyAuthoringOrCriticChanged()
    }

    /// 供孤立密钥恢复或外部旧入口安全导入单个识别方案到统一池（保留原 UUID 与钥匙串密钥）。
    public func importExternalRecognitionCatalog(_ catalog: AIConfigurationCatalog) {
        guard let active = catalog.activeConfiguration else { return }
        var changed = false
        for cfg in catalog.presets {
            if !profiles.contains(where: { $0.id == cfg.id }) {
                let imported = AIServiceProfile(
                    id: cfg.id,
                    name: cfg.presetName,
                    provider: cfg.effectiveProtocolKind,
                    baseURL: cfg.baseURL,
                    auth: cfg.authMode,
                    modelsPath: cfg.modelsPath,
                    generationPath: cfg.generationPath,
                    root: cfg.useRootPath,
                    defaultModel: cfg.model,
                    cachedModels: cfg.model.isEmpty ? [] : [cfg.model],
                    isEnabled: cfg.isEnabled
                )
                if let legacyKey = try? legacyRecognitionKeychain?.loadAPIKey(for: cfg.keychainAccount),
                   !legacyKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if (try? unifiedKeychain.saveAPIKey(legacyKey, for: imported.keychainAccount)) != nil {
                        apiKeyPresenceCache[imported.id] = true
                    }
                }
                profiles.append(imported)
                changed = true
            }
        }
        if profile(id: active.id) != nil {
            bindings.recognition.profileID = active.id
            bindings.recognition.modelOverride = active.model.isEmpty ? nil : active.model
            bindings.recognition.triggerMode = active.triggerMode
            bindings.recognition.autoTriggerDelaySeconds = active.autoTriggerDelaySeconds
            bindings.recognition.defaultTaskMode = active.defaultTaskMode
            bindings.recognition.systemPrompt = active.systemPrompt
            bindings.recognition.timeoutSeconds = active.timeoutSeconds
            bindings.recognition.isEnabled = active.isEnabled
            changed = true
        }
        if changed {
            persistToDisk()
            notifyRecognitionChanged()
        }
    }

    // MARK: - 角色绑定读写与一键共用

    public func updateRecognitionBinding(_ mutate: (inout AIRecognitionRoleBinding) -> Void) {
        var next = bindings.recognition
        mutate(&next)
        next.autoTriggerDelaySeconds = AIConfiguration.clampAutoTriggerDelay(next.autoTriggerDelaySeconds)
        next.timeoutSeconds = min(max(next.timeoutSeconds, 5.0), 120.0)
        if let raw = next.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.modelOverride = raw.isEmpty ? nil : raw
        }
        guard next != bindings.recognition else { return }
        bindings.recognition = next
        if let id = next.profileID, let override = next.modelOverride,
           let idx = profiles.firstIndex(where: { $0.id == id }) {
            profiles[idx].rememberModel(override)
        }
        persistToDisk()
        notifyRecognitionChanged()
        if bindings.teaching.followMode == .followRecognition {
            notifyTeachingChanged()
        }
    }

    public func updateAuthoringBinding(_ mutate: (inout AIAuthoringRoleBinding) -> Void) {
        var next = bindings.authoring
        mutate(&next)
        if let raw = next.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.modelOverride = raw.isEmpty ? nil : raw
        }
        guard next != bindings.authoring else { return }
        bindings.authoring = next
        if let id = next.profileID, let override = next.modelOverride,
           let idx = profiles.firstIndex(where: { $0.id == id }) {
            profiles[idx].rememberModel(override)
        }
        persistToDisk()
        notifyAuthoringOrCriticChanged()
    }

    public func updateCriticBinding(_ mutate: (inout AICriticRoleBinding) -> Void) {
        var next = bindings.critic
        mutate(&next)
        if let raw = next.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.modelOverride = raw.isEmpty ? nil : raw
        }
        guard next != bindings.critic else { return }
        bindings.critic = next
        if let id = next.profileID ?? bindings.authoring.profileID,
           let override = next.modelOverride,
           let idx = profiles.firstIndex(where: { $0.id == id }) {
            profiles[idx].rememberModel(override)
        }
        persistToDisk()
        notifyAuthoringOrCriticChanged()
    }

    public func updateRealtimeVoiceBinding(_ mutate: (inout AIRealtimeVoiceRoleBinding) -> Void) {
        var next = bindings.realtimeVoice
        mutate(&next)
        if let raw = next.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.modelOverride = raw.isEmpty ? nil : raw
        }
        if let rawVoice = next.voiceName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.voiceName = rawVoice.isEmpty ? nil : rawVoice
        }
        guard next != bindings.realtimeVoice else { return }
        bindings.realtimeVoice = next
        if let override = next.modelOverride,
           let id = next.profileID ?? resolvedRealtimeVoiceProfile()?.id,
           let idx = profiles.firstIndex(where: { $0.id == id }) {
            profiles[idx].rememberModel(override)
        }
        persistToDisk()
        notifyRealtimeVoiceChanged()
        if bindings.teaching.followMode == .followRealtimeVoice {
            notifyTeachingChanged()
        }
    }

    public func updateTeachingBinding(_ mutate: (inout AITeachingRoleBinding) -> Void) {
        var next = bindings.teaching
        mutate(&next)
        next.speechRate = AITeachingRoleBinding.normalizedSpeechRate(next.speechRate)
        next.silenceCommitSeconds = AITeachingRoleBinding.clampSilenceCommitSeconds(next.silenceCommitSeconds)
        next.bargeInSensitivity = AITeachingRoleBinding.clampBargeInSensitivity(next.bargeInSensitivity)
        if let rawModel = next.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.modelOverride = rawModel.isEmpty ? nil : rawModel
        }
        if let rawVoice = next.preferredLocalVoiceID?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.preferredLocalVoiceID = rawVoice.isEmpty ? nil : rawVoice
        }
        guard next != bindings.teaching else { return }
        bindings.teaching = next
        if let override = next.modelOverride,
           let id = next.profileID ?? resolvedTeachingProfile()?.id,
           let idx = profiles.firstIndex(where: { $0.id == id }) {
            profiles[idx].rememberModel(override)
        }
        persistToDisk()
        notifyTeachingChanged()
    }

    public func updateLocalVoiceBinding(_ mutate: (inout LocalVoiceSettingsBinding) -> Void) {
        var next = bindings.localVoice
        mutate(&next)
        let trimmedVoice = next.preferredNeuTTSVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        next.preferredNeuTTSVoiceID = trimmedVoice.isEmpty ? LocalTTSVoicePreset.defaultVoiceID : trimmedVoice
        if let rawMirror = next.customModelMirrorBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines) {
            next.customModelMirrorBaseURL = rawMirror.isEmpty ? nil : rawMirror
        }
        guard next != bindings.localVoice else { return }
        bindings.localVoice = next
        persistToDisk()
        notifyLocalVoiceChanged()
    }

    // MARK: - 可选 Hugging Face 访问令牌安全存取（仅本地 Keychain，绝不写盘、绝不硬编码）

    public func saveHuggingFaceToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try unifiedKeychain.deleteAPIKey(for: Self.huggingFaceTokenKeychainAccount)
            } else {
                try unifiedKeychain.saveAPIKey(trimmed, for: Self.huggingFaceTokenKeychainAccount)
            }
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
        notifyLocalVoiceChanged()
    }

    public func loadHuggingFaceToken() throws -> String? {
        do {
            let value = try unifiedKeychain.loadAPIKey(for: Self.huggingFaceTokenKeychainAccount)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (value?.isEmpty == false) ? value : nil
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
    }

    public func hasHuggingFaceToken() -> Bool {
        (try? loadHuggingFaceToken()) != nil
    }

    public func deleteHuggingFaceToken() throws {
        do {
            try unifiedKeychain.deleteAPIKey(for: Self.huggingFaceTokenKeychainAccount)
        } catch {
            throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
        }
        notifyLocalVoiceChanged()
    }

    public var isRecognitionSharingAuthoringProfile: Bool {
        guard let recID = bindings.recognition.profileID,
              let authID = bindings.authoring.profileID else {
            return false
        }
        return recID == authID
    }

    /// 一键「识别与开发共用同一服务商」：
    /// - 优先选用当前已保存密钥的那个服务商作为共同主服务商（若两者都有密钥，默认以识别服务商或开发服务商中非空者为准）。
    public func shareRecognitionAndAuthoringService(preferAuthoring: Bool = false) {
        let recProfile = resolvedRecognitionProfile()
        let authProfile = resolvedAuthoringProfile()
        let chosen: AIServiceProfile?
        if preferAuthoring {
            chosen = authProfile ?? recProfile ?? profiles.first
        } else {
            let recHasKey = recProfile.map { hasAPIKey(for: $0.id) || $0.auth == .none } ?? false
            let authHasKey = authProfile.map { hasAPIKey(for: $0.id) || $0.auth == .none } ?? false
            if recHasKey {
                chosen = recProfile
            } else if authHasKey {
                chosen = authProfile
            } else {
                chosen = recProfile ?? authProfile ?? profiles.first
            }
        }
        guard let target = chosen else { return }
        let recChanged = bindings.recognition.profileID != target.id
        let authChanged = bindings.authoring.profileID != target.id
        bindings.recognition.profileID = target.id
        if recChanged {
            bindings.recognition.modelOverride = nil
        }
        bindings.authoring.profileID = target.id
        if authChanged {
            bindings.authoring.modelOverride = nil
        }
        persistToDisk()
        if recChanged { notifyRecognitionChanged() }
        if authChanged { notifyAuthoringOrCriticChanged() }
    }

    // MARK: - 角色解析与向下兼容投影

    public func resolvedRecognitionProfile() -> AIServiceProfile? {
        profile(id: bindings.recognition.profileID) ?? profiles.first
    }

    public func resolvedRecognitionModel() -> String {
        if let override = bindings.recognition.modelOverride, !override.isEmpty {
            return override
        }
        return resolvedRecognitionProfile()?.defaultModel ?? AIProviderKind.openAICompatible.defaultModel
    }

    public func resolvedAuthoringProfile() -> AIServiceProfile? {
        profile(id: bindings.authoring.profileID) ?? resolvedRecognitionProfile() ?? profiles.first
    }

    public func resolvedAuthoringModel() -> String {
        if let override = bindings.authoring.modelOverride, !override.isEmpty {
            return override
        }
        return resolvedAuthoringProfile()?.defaultModel ?? AIProtocolKind.openai.defaultModel
    }

    public func resolvedCriticProfile() -> AIServiceProfile? {
        if let explicitID = bindings.critic.profileID {
            return profile(id: explicitID)
        }
        if bindings.critic.modelOverride != nil {
            return resolvedAuthoringProfile()
        }
        return nil
    }

    public func effectiveCriticProfile() -> AIServiceProfile? {
        resolvedCriticProfile() ?? resolvedAuthoringProfile()
    }

    public func resolvedCriticModel() -> String? {
        if bindings.critic.isFollowingAuthoring {
            return nil
        }
        if let override = bindings.critic.modelOverride, !override.isEmpty {
            return override
        }
        return resolvedCriticProfile()?.defaultModel
    }

    /// 判断模型 ID 是否为原生双向实时音频模型（仅此类模型支持直连 Gemini Live / OpenAI Realtime WebSocket）。
    public nonisolated static func isNativeRealtimeModel(_ modelID: String, provider: AIProtocolKind) -> Bool {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        switch provider {
        case .google:
            return lower.contains("native-audio")
                || lower.contains("-live")
                || lower.contains("_live")
                || lower.contains("live-")
                || lower.contains("/live")
                || lower == "live"
        case .openai, .responses:
            return lower.contains("realtime")
        default:
            return false
        }
    }

    /// 解析当前「实时语音协同（Skydive）」生效的服务商：
    /// 1. 显式绑定优先；
    /// 2. 未显式指定时，优先选用池中已就绪且默认模型本身即为原生实时模型的服务商；
    /// 3. 否则优先复用当前已就绪的识别方案 / 开发方案，再回退池中首个已就绪服务商（完全尊重用户配置，不强迫切去未配置模型）。
    public func resolvedRealtimeVoiceProfile() -> AIServiceProfile? {
        resolvedProfile(for: realtimeVoiceSelection())
    }

    /// 仅根据配置排列候选方案。同步设置页和异步讲题请求使用同一优先级，密钥留给调用方检查。
    typealias ProfileSelection = (candidates: [AIServiceProfile], fallback: AIServiceProfile?)

    private func resolvedProfile(for selection: ProfileSelection) -> AIServiceProfile? {
        selection.candidates.first { $0.auth == .none || hasAPIKey(for: $0.id) } ?? selection.fallback
    }

    func realtimeVoiceSelection() -> ProfileSelection {
        if let explicitID = bindings.realtimeVoice.profileID, let matched = profile(id: explicitID) {
            return ([], matched)
        }
        let enabledProfiles = profiles.filter(\.isEnabled)
        let pool = enabledProfiles.isEmpty ? profiles : enabledProfiles
        let native = pool.filter { item in
            Self.supportsAutoNativeRealtime(profile: item)
                && Self.isNativeRealtimeModel(item.defaultModel, provider: item.provider)
        }
        let recognition = resolvedRecognitionProfile()
        let preferred = [recognition, resolvedAuthoringProfile()].compactMap { $0 }.filter(\.isEnabled)
        var seen = Set<UUID>()
        let candidates = (native + preferred + pool).filter { seen.insert($0.id).inserted }
        return (candidates, recognition ?? profiles.first)
    }

    /// 判定某服务商的主机是否支持原生 WebSocket 实时音频通道（屏蔽第三方中转误连原生 WS）。
    public nonisolated static func supportsAutoNativeRealtime(profile: AIServiceProfile) -> Bool {
        let base = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = base.isEmpty ? profile.provider.defaultBaseURL : base
        guard let host = URL(string: effectiveBase)?.host?.lowercased() else { return false }
        switch profile.provider {
        case .google:
            let hasCustomGenPath = profile.generationPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            return !hasCustomGenPath
                && (host == "generativelanguage.googleapis.com" || host.hasSuffix(".googleapis.com"))
        case .openai, .responses:
            return host == "api.openai.com" || host.hasSuffix(".openai.azure.com")
        default:
            return false
        }
    }

    /// 解析当前生效的实时语音传输引擎类型（绝不返回 `.auto`）：
    /// - 严格依据用户实际选定的模型决定路由，绝不把常规模型（如 `gemini-4-helium` / `gemini-2.5-flash` / `k3.2-flash`）强塞进原生音频 WebSocket；
    /// - `.auto` 模式下仅当所选模型本身属于原生实时模型且主机支持原生 WebSocket 时走原生通道，否则 0 延迟直走 `StreamingVoiceFallbackTransport`。
    public func resolvedRealtimeVoiceTransport(
        for targetProfile: AIServiceProfile? = nil,
        model: String? = nil
    ) -> AIRealtimeVoiceTransportKind {
        let resolved = targetProfile ?? resolvedRealtimeVoiceProfile()
        let preferred = bindings.realtimeVoice.preferredTransport
        switch preferred {
        case .geminiLive:
            return resolved?.provider == .google ? .geminiLive : .streamingFallback
        case .openAIRealtime:
            guard let resolved, resolved.provider == .openai || resolved.provider == .responses else {
                return .streamingFallback
            }
            return .openAIRealtime
        case .streamingFallback:
            return .streamingFallback
        case .auto:
            guard let resolved else { return .streamingFallback }
            let selectedModel = model ?? resolvedRealtimeVoiceModel(for: resolved)
            guard Self.supportsAutoNativeRealtime(profile: resolved),
                  Self.isNativeRealtimeModel(selectedModel, provider: resolved.provider) else {
                return .streamingFallback
            }
            return resolved.provider == .google ? .geminiLive : .openAIRealtime
        }
    }

    /// 解析当前「实时语音协同」生效模型 ID：
    /// 始终严格尊重用户自选模型（`modelOverride ?? profile.defaultModel`），禁止硬编码强制覆盖为特定预览模型。
    public func resolvedRealtimeVoiceModel(for targetProfile: AIServiceProfile? = nil) -> String {
        if let override = bindings.realtimeVoice.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        guard let resolved = targetProfile ?? resolvedRealtimeVoiceProfile() else {
            return AIProtocolKind.google.defaultModel
        }
        let userDefault = resolved.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userDefault.isEmpty {
            return userDefault
        }
        if let firstCached = resolved.cachedModels.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return firstCached
        }
        return resolved.provider.defaultModel
    }

    /// 解析当原生实时 WebSocket 握手超时/失败并自动降级到 `StreamingVoiceFallbackTransport` 时应使用的常规流式模型：
    /// 若当前模型本身不是原生音频专属模型则直接沿用；否则优先降级回该服务商的常规 `defaultModel` / 缓存常规模型。
    public func resolvedStreamingFallbackModel(for targetProfile: AIServiceProfile? = nil) -> String {
        guard let resolved = targetProfile ?? resolvedRealtimeVoiceProfile() else {
            return AIProtocolKind.google.defaultModel
        }
        let selected = resolvedRealtimeVoiceModel(for: resolved)
        if !Self.isNativeRealtimeModel(selected, provider: resolved.provider) {
            return selected
        }
        let profileDefault = resolved.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !profileDefault.isEmpty && !Self.isNativeRealtimeModel(profileDefault, provider: resolved.provider) {
            return profileDefault
        }
        if let cachedRegular = resolved.cachedModels.first(where: {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !Self.isNativeRealtimeModel(trimmed, provider: resolved.provider)
        }) {
            return cachedRegular
        }
        return resolved.provider.defaultModel
    }

    /// 将指定服务商构造为 `AIConfiguration`，供 `AIVisionClient` 直接调用（测试连接 / 拉取模型 / 笔记视觉识别）。
    public func visionConfiguration(
        for profile: AIServiceProfile,
        modelOverride: String? = nil,
        recognitionBinding: AIRecognitionRoleBinding? = nil
    ) -> AIConfiguration {
        let binding = recognitionBinding ?? bindings.recognition
        let resolvedModel: String
        if let override = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            resolvedModel = override
        } else {
            resolvedModel = profile.defaultModel
        }
        return AIConfiguration(
            id: profile.id,
            presetName: profile.name,
            provider: profile.provider.legacyProvider,
            baseURL: profile.baseURL,
            model: resolvedModel,
            triggerMode: binding.triggerMode,
            autoTriggerDelaySeconds: binding.autoTriggerDelaySeconds,
            systemPrompt: binding.systemPrompt,
            timeoutSeconds: binding.timeoutSeconds,
            isEnabled: binding.isEnabled && profile.isEnabled,
            defaultTaskMode: binding.defaultTaskMode,
            authMode: profile.auth,
            protocolKind: profile.provider,
            generationPath: profile.generationPath,
            modelsPath: profile.modelsPath,
            useRootPath: profile.root,
            unifiedProfileID: profile.id,
            thinkingEffort: binding.thinkingEffort
        )
    }

    /// 返回当前生效的「笔记识别」模型所支持的思考能力画像。
    public func resolvedRecognitionThinkingProfile() -> AIModelThinkingProfile {
        guard let profile = resolvedRecognitionProfile() else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        let model = resolvedRecognitionModel()
        return AIModelThinkingCapabilities.resolve(
            provider: profile.provider,
            baseURL: profile.baseURL,
            model: model
        )
    }

    /// 返回当前生效的「实时语音」模型所支持的思考能力画像。
    public func resolvedRealtimeVoiceThinkingProfile() -> AIModelThinkingProfile {
        guard let profile = resolvedRealtimeVoiceProfile() else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        let model = resolvedRealtimeVoiceModel(for: profile)
        return AIModelThinkingCapabilities.resolve(
            provider: profile.provider,
            baseURL: profile.baseURL,
            model: model
        )
    }

    /// 返回当前生效的「笔记识别与画图」`AIConfiguration`。
    public func effectiveRecognitionConfiguration() -> AIConfiguration? {
        guard let target = resolvedRecognitionProfile() else { return nil }
        return visionConfiguration(
            for: target,
            modelOverride: bindings.recognition.modelOverride,
            recognitionBinding: bindings.recognition
        )
    }

    /// 解析当前「AI 讲题」角色生效的服务商方案：
    /// - `.followRecognition`：跟随笔记识别模型；
    /// - `.followRealtimeVoice`：跟随实时语音模型；
    /// - `.custom`：优先使用显式绑定的 `bindings.teaching.profileID`，缺失时安全回退至识别方案或池中首个方案（绝不悄悄串用开发/验收模型）。
    public func resolvedTeachingProfile() -> AIServiceProfile? {
        resolvedProfile(for: teachingSelection())
    }

    private func teachingSelection() -> ProfileSelection {
        switch bindings.teaching.followMode {
        case .followRecognition:
            return ([], resolvedRecognitionProfile())
        case .followRealtimeVoice:
            return realtimeVoiceSelection()
        case .custom:
            return ([], profile(id: bindings.teaching.profileID) ?? resolvedRecognitionProfile() ?? profiles.first)
        }
    }

    /// 只在提交讲题请求时调用。后台读取注入的钥匙串，不把密钥保存在服务池中。
    public func resolveTeachingAccess() async -> (profile: AIServiceProfile, apiKey: String)? {
        let selection = teachingSelection()
        guard let fallback = selection.fallback else { return nil }
        return await withLessonKeychain { unifiedKeychain in
            // 自动模式中 fallback 已在候选池内时，不能在回退时再次读它的密钥。
            var candidates = selection.candidates
            if !candidates.contains(where: { $0.id == fallback.id }) { candidates.append(fallback) }
            for profile in candidates where profile.isEnabled {
                guard !Task.isCancelled else { return nil }
                if profile.auth == .none { return (profile, "") }
                let key = (try? unifiedKeychain.loadAPIKey(for: profile.keychainAccount)) ?? ""
                if !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (profile, key)
                }
            }
            // 本地服务允许不填密钥，但空密钥不能改变自动选择的优先级。
            guard fallback.isEnabled, Self.isLoopbackURL(fallback.baseURL) else { return nil }
            return (fallback, "")
        }
    }

    /// 讲题与朗读共用同一套取消和配置版本校验，避免把旧密钥传给新端点。
    func withLessonKeychain<Value: Sendable>(
        _ read: @escaping @Sendable (any AIKeychainStoring) -> Value?
    ) async -> Value? {
        guard !Task.isCancelled, bindings.teaching.isEnabled else { return nil }
        let revision = teachingAccessRevision
        let lookup = Task.detached(priority: .userInitiated) { [unifiedKeychain] () -> Value? in
            guard !Task.isCancelled else { return nil }
            return read(unifiedKeychain)
        }
        let access = await withTaskCancellationHandler {
            await lookup.value
        } onCancel: {
            lookup.cancel()
        }
        guard !Task.isCancelled, revision == teachingAccessRevision else { return nil }
        return access
    }

    /// 解析当前「AI 讲题」生效模型 ID。
    public func resolvedTeachingModel(for targetProfile: AIServiceProfile? = nil) -> String {
        if let override = bindings.teaching.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        if let explicit = targetProfile {
            let trimmedDefault = explicit.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDefault.isEmpty {
                return trimmedDefault
            }
            if let firstCached = explicit.cachedModels.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return firstCached
            }
            return explicit.provider.defaultModel
        }
        switch bindings.teaching.followMode {
        case .followRecognition:
            return resolvedRecognitionModel()
        case .followRealtimeVoice:
            return resolvedRealtimeVoiceModel()
        case .custom:
            guard let resolved = resolvedTeachingProfile() else {
                return resolvedRecognitionModel()
            }
            let trimmedDefault = resolved.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDefault.isEmpty {
                return trimmedDefault
            }
            if let firstCached = resolved.cachedModels.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return firstCached
            }
            return resolved.provider.defaultModel
        }
    }

    /// 返回当前生效的「AI 讲题」模型所支持的思考能力画像。
    public func resolvedTeachingThinkingProfile() -> AIModelThinkingProfile {
        guard let profile = resolvedTeachingProfile() else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        let model = resolvedTeachingModel()
        return AIModelThinkingCapabilities.resolve(
            provider: profile.provider,
            baseURL: profile.baseURL,
            model: model
        )
    }

    /// 返回当前生效的「AI 讲题」`AIConfiguration`（包含讲题开关、协议、端点、认证、独立思考强度与解析后模型）。
    public func effectiveTeachingConfiguration() -> AIConfiguration? {
        guard let target = resolvedTeachingProfile() else { return nil }
        let model = resolvedTeachingModel()
        return AIConfiguration(
            id: target.id,
            presetName: target.name,
            provider: target.provider.legacyProvider,
            baseURL: target.baseURL,
            model: model,
            triggerMode: .manualOnly,
            autoTriggerDelaySeconds: bindings.recognition.autoTriggerDelaySeconds,
            systemPrompt: AIConfiguration.defaultSystemPrompt,
            timeoutSeconds: bindings.recognition.timeoutSeconds,
            isEnabled: bindings.teaching.isEnabled && target.isEnabled,
            defaultTaskMode: .detailed,
            authMode: target.auth,
            protocolKind: target.provider,
            generationPath: target.generationPath,
            modelsPath: target.modelsPath,
            useRootPath: target.root,
            unifiedProfileID: target.id,
            thinkingEffort: bindings.teaching.thinkingEffort
        )
    }

    /// 投影为向下兼容的 `AIConfigurationCatalog`，供 `AIInkCaptureCoordinator` 实时同步生效。
    public func projectedRecognitionCatalog() -> AIConfigurationCatalog {
        let activeID = resolvedRecognitionProfile()?.id
        let presets = profiles.map { item -> AIConfiguration in
            let override = (item.id == activeID) ? bindings.recognition.modelOverride : nil
            return visionConfiguration(for: item, modelOverride: override, recognitionBinding: bindings.recognition)
        }
        return AIConfigurationCatalog(presets: presets, activePresetID: activeID)
    }

    // MARK: - InkBridgeAuthoring 协议字典互转（无损桥接）

    /// 生成供 `InkAuthoringModelProvider.loadAuthoringConnectionFields()` 返回的连接字典。
    public func loadAuthoringConnectionFields() -> [String: Any]? {
        guard let target = resolvedAuthoringProfile() else { return nil }
        let model = resolvedAuthoringModel()
        return buildAuthoringConnectionFields(
            profile: target,
            model: model,
            options: bindings.authoring
        )
    }

    /// 生成供 `InkAuthoringModelProvider.loadCriticConnectionFields()` 返回的连接字典；未单独配置时返回 `nil`（自动跟随开发模型）。
    public func loadCriticConnectionFields() -> [String: Any]? {
        guard !bindings.critic.isFollowingAuthoring else { return nil }
        guard let target = resolvedCriticProfile() else { return nil }
        let model = resolvedCriticModel() ?? target.defaultModel
        return buildAuthoringConnectionFields(
            profile: target,
            model: model,
            options: nil
        )
    }

    private func buildAuthoringConnectionFields(
        profile: AIServiceProfile,
        model: String,
        options: AIAuthoringRoleBinding?
    ) -> [String: Any]? {
        let trimmedBaseURL = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = trimmedBaseURL.isEmpty ? profile.provider.defaultBaseURL : trimmedBaseURL
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty, Self.isValidBaseURL(resolvedBase) else { return nil }

        let key: String
        if profile.auth == .none {
            key = ""
        } else {
            key = ((try? unifiedKeychain.loadAPIKey(for: profile.keychainAccount)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let loopbackNoKeyAllowed = Self.isLoopbackURL(resolvedBase)
                && (profile.provider == .openai || profile.provider == .ollama || profile.provider == .responses)
            if key.isEmpty && !loopbackNoKeyAllowed {
                return nil
            }
        }

        var fields: [String: Any] = [
            "provider": profile.provider.rawValue,
            "baseURL": resolvedBase,
            "model": trimmedModel,
            "key": key,
            "hasKey": !key.isEmpty,
            "remember": true,
            "profileID": profile.id.uuidString,
            "profileName": profile.name
        ]
        if profile.auth != .auto {
            fields["auth"] = profile.auth.rawValue
        }
        if let modelsPath = profile.modelsPath, !modelsPath.isEmpty {
            fields["modelsPath"] = modelsPath
        }
        if let generationPath = profile.generationPath, !generationPath.isEmpty {
            fields["generationPath"] = generationPath
        }
        if profile.root {
            fields["root"] = true
        }
        if let options {
            if let mode = options.mode { fields["mode"] = mode }
            if let output = options.output { fields["output"] = output }
            if let tokenField = options.tokenField { fields["tokenField"] = tokenField }
            if let infoDict = options.info?.toDictionary(), !infoDict.isEmpty {
                fields["info"] = infoDict
            }
        }
        return fields
    }

    /// 供工坊快速按角色切换统一服务商方案并立即返回更新后的连接字典。
    public func selectUnifiedProfile(
        role: String,
        profileID: String,
        model: String?
    ) throws -> [String: Any] {
        let normalizedRole = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedID = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedModel = (trimmedModel?.isEmpty == false) ? trimmedModel : nil

        if (normalizedRole == "critic" || normalizedRole == "visual-critic" || normalizedRole == "visualcritic"),
           (trimmedID.isEmpty || trimmedID.lowercased() == "follow" || trimmedID.lowercased() == "authoring") {
            bindings.critic = AICriticRoleBinding(profileID: nil, modelOverride: nil)
            persistToDisk()
            notifyAuthoringOrCriticChanged()
            return [:]
        }

        if (normalizedRole == "teaching" || normalizedRole == "tutor" || normalizedRole == "lesson") {
            let lowerID = trimmedID.lowercased()
            if lowerID.isEmpty || lowerID == "follow" || lowerID == "follow-recognition" || lowerID == "recognition" {
                bindings.teaching.followMode = .followRecognition
                bindings.teaching.profileID = nil
                bindings.teaching.modelOverride = normalizedModel
                persistToDisk()
                notifyTeachingChanged()
                return [:]
            }
            if lowerID == "follow-realtime" || lowerID == "realtime" {
                bindings.teaching.followMode = .followRealtimeVoice
                bindings.teaching.profileID = nil
                bindings.teaching.modelOverride = normalizedModel
                persistToDisk()
                notifyTeachingChanged()
                return [:]
            }
        }

        guard let uuid = UUID(uuidString: trimmedID) else {
            throw UnifiedAIServiceError.invalidProfileID(profileID)
        }
        guard let idx = profiles.firstIndex(where: { $0.id == uuid }) else {
            throw UnifiedAIServiceError.profileNotFound(uuid)
        }
        if let normalizedModel {
            profiles[idx].rememberModel(normalizedModel)
        }
        let target = profiles[idx]

        switch normalizedRole {
        case "authoring", "builder", "coding", "dev":
            bindings.authoring.profileID = target.id
            bindings.authoring.modelOverride = (normalizedModel == target.defaultModel) ? nil : normalizedModel
            persistToDisk()
            notifyAuthoringOrCriticChanged()
            guard let fields = loadAuthoringConnectionFields() else {
                throw UnifiedAIServiceError.missingAPIKey(target.name)
            }
            return fields

        case "critic", "visual-critic", "visualcritic":
            bindings.critic = AICriticRoleBinding(
                profileID: target.id,
                modelOverride: (normalizedModel == target.defaultModel) ? nil : normalizedModel
            )
            persistToDisk()
            notifyAuthoringOrCriticChanged()
            guard let fields = loadCriticConnectionFields() else {
                throw UnifiedAIServiceError.missingAPIKey(target.name)
            }
            return fields

        case "recognition", "vision":
            bindings.recognition.profileID = target.id
            bindings.recognition.modelOverride = (normalizedModel == target.defaultModel) ? nil : normalizedModel
            persistToDisk()
            notifyRecognitionChanged()
            if bindings.teaching.followMode == .followRecognition {
                notifyTeachingChanged()
            }
            return [
                "profileID": target.id.uuidString,
                "provider": target.provider.rawValue,
                "baseURL": target.baseURL,
                "model": resolvedRecognitionModel(),
                "hasKey": hasAPIKey(for: target.id)
            ]

        case "realtime", "realtime-voice", "voice", "skydive":
            bindings.realtimeVoice.profileID = target.id
            bindings.realtimeVoice.modelOverride = normalizedModel
            persistToDisk()
            notifyRealtimeVoiceChanged()
            if bindings.teaching.followMode == .followRealtimeVoice {
                notifyTeachingChanged()
            }
            return [
                "profileID": target.id.uuidString,
                "provider": target.provider.rawValue,
                "baseURL": target.baseURL,
                "model": resolvedRealtimeVoiceModel(for: target),
                "transport": resolvedRealtimeVoiceTransport(for: target).rawValue,
                "hasKey": hasAPIKey(for: target.id)
            ]

        case "teaching", "tutor", "lesson":
            bindings.teaching.followMode = .custom
            bindings.teaching.profileID = target.id
            bindings.teaching.modelOverride = (normalizedModel == target.defaultModel) ? nil : normalizedModel
            persistToDisk()
            notifyTeachingChanged()
            return [
                "profileID": target.id.uuidString,
                "provider": target.provider.rawValue,
                "baseURL": target.baseURL,
                "model": resolvedTeachingModel(for: target),
                "followMode": bindings.teaching.followMode.rawValue,
                "hasKey": hasAPIKey(for: target.id)
            ]

        default:
            throw UnifiedAIServiceError.unsupportedRole(role)
        }
    }

    /// 工坊内修改模型连接时反向写回统一服务商池（不覆盖不相关方案，同址同 Key 自动复用）。
    public func saveAuthoringConnectionFields(_ fields: [String: Any]) throws {
        let rawProvider = (fields["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "openai"
        let protocolKind = AIProtocolKind(rawValue: rawProvider) ?? .openai
        let rawBaseURL = (fields["baseURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedBase = rawBaseURL.isEmpty ? protocolKind.defaultBaseURL : rawBaseURL
        guard Self.isValidBaseURL(resolvedBase) else {
            throw UnifiedAIServiceError.invalidBaseURL(resolvedBase)
        }

        let rawModel = (fields["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawModel.isEmpty else {
            throw UnifiedAIServiceError.invalidModel(rawModel)
        }

        let rawAuth = (fields["auth"] as? String) ?? (fields["resolvedAuth"] as? String)
        let authMode = AIAuthMode.fromAuthoringAuth(rawAuth, provider: protocolKind)
        let modelsPath = (fields["modelsPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let generationPath = (fields["generationPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = (fields["root"] as? Bool) ?? false
        let providedKey = (fields["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalURL = Self.canonicalBaseURL(resolvedBase, provider: protocolKind)

        let mode = fields["mode"] as? String
        let output = fields["output"] as? Int
        let tokenField = fields["tokenField"] as? String
        let info = (fields["info"] as? [String: Any]).flatMap(AIModelCapabilityInfo.init(dictionary:))

        // 决定更新既有方案还是新建方案
        let explicitProfileID = (fields["profileID"] as? String).flatMap(UUID.init(uuidString:))
        var targetIndex: Int?

        if let explicitID = explicitProfileID,
           let idx = profiles.firstIndex(where: { $0.id == explicitID }),
           profiles[idx].provider == protocolKind,
           Self.canonicalBaseURL(profiles[idx].baseURL, provider: profiles[idx].provider) == canonicalURL {
            targetIndex = idx
        } else if let currentAuthID = bindings.authoring.profileID,
                  let idx = profiles.firstIndex(where: { $0.id == currentAuthID }),
                  profiles[idx].provider == protocolKind,
                  Self.canonicalBaseURL(profiles[idx].baseURL, provider: profiles[idx].provider) == canonicalURL {
            // 若未提供新 Key 或新 Key 与当前一致，沿用原方案
            let existingKey = ((try? unifiedKeychain.loadAPIKey(for: profiles[idx].keychainAccount)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if providedKey == nil || providedKey?.isEmpty == true || providedKey == existingKey {
                targetIndex = idx
            }
        }

        if targetIndex == nil {
            let lookupKey = providedKey ?? ""
            if !lookupKey.isEmpty || authMode == .none {
                targetIndex = findMatchingProfileIndex(
                    provider: protocolKind,
                    canonicalBaseURL: canonicalURL,
                    apiKey: lookupKey,
                    auth: authMode,
                    modelsPath: modelsPath,
                    generationPath: generationPath,
                    root: root
                )
            }
        }

        let targetID: UUID
        if let idx = targetIndex {
            var updated = profiles[idx]
            updated.baseURL = resolvedBase
            updated.auth = authMode
            if let modelsPath, !modelsPath.isEmpty { updated.modelsPath = modelsPath }
            if let generationPath, !generationPath.isEmpty { updated.generationPath = generationPath }
            updated.root = root
            updated.rememberModel(rawModel)
            updated.updatedAt = Date()

            // 如果该方案未绑定给识别角色，可以同步更新 defaultModel；若被识别角色共用，保留识别的 defaultModel 并用 modelOverride
            let sharedWithRecognition = (bindings.recognition.profileID == updated.id)
            if !sharedWithRecognition {
                updated.defaultModel = rawModel
            }

            if let providedKey {
                if authMode == .none {
                    try? unifiedKeychain.deleteAPIKey(for: updated.keychainAccount)
                    apiKeyPresenceCache[updated.id] = false
                } else if !providedKey.isEmpty {
                    do {
                        try unifiedKeychain.saveAPIKey(providedKey, for: updated.keychainAccount)
                        apiKeyPresenceCache[updated.id] = true
                    } catch {
                        throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
                    }
                }
            }

            profiles[idx] = updated
            targetID = updated.id
        } else {
            let host = URL(string: resolvedBase)?.host ?? protocolKind.shortDisplayName
            let customName = (fields["profileName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (customName?.isEmpty == false) ? customName! : "\(protocolKind.shortDisplayName) · \(host)"
            let created = AIServiceProfile(
                name: name,
                provider: protocolKind,
                baseURL: resolvedBase,
                auth: authMode,
                modelsPath: modelsPath,
                generationPath: generationPath,
                root: root,
                defaultModel: rawModel,
                cachedModels: [rawModel]
            )
            if let providedKey, !providedKey.isEmpty, authMode != .none {
                do {
                    try unifiedKeychain.saveAPIKey(providedKey, for: created.keychainAccount)
                    apiKeyPresenceCache[created.id] = true
                } catch {
                    throw UnifiedAIServiceError.keychainUnavailable(error.localizedDescription)
                }
            }
            profiles.append(created)
            targetID = created.id
        }

        let targetDefaultModel = profile(id: targetID)?.defaultModel
        bindings.authoring = AIAuthoringRoleBinding(
            profileID: targetID,
            modelOverride: (rawModel == targetDefaultModel) ? nil : rawModel,
            mode: mode ?? bindings.authoring.mode,
            output: output ?? bindings.authoring.output,
            tokenField: tokenField ?? bindings.authoring.tokenField,
            info: info ?? bindings.authoring.info
        )

        persistToDisk()
        notifyRelevantRoles(forProfileID: targetID)
    }

    // MARK: - URL 规范化与校验辅助

    public nonisolated static func isValidBaseURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    public nonisolated static func isLoopbackURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "localhost" || host == "[::1]" || host == "::1" || host == "127.0.0.1" {
            return true
        }
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts[0] == "127"
    }

    /// 规范化 Base URL（统一大小写 host/scheme、去默认端口、去末尾斜杠及常见端点尾缀），用于双桶同址精确去重。
    public nonisolated static func canonicalBaseURL(_ raw: String, provider: AIProtocolKind) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = provider.defaultBaseURL
        }
        guard var components = URLComponents(string: trimmed) else {
            while trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed.lowercased()
        }
        let scheme = (components.scheme ?? "https").lowercased()
        components.scheme = scheme
        components.host = components.host?.lowercased()
        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }

        let removableSuffixes: [String]
        switch provider {
        case .google:
            if let range = path.range(of: "/models/", options: [.caseInsensitive, .backwards]),
               path.lowercased().hasSuffix(":generatecontent") {
                path = String(path[..<range.lowerBound])
            }
            removableSuffixes = ["/models"]
        case .anthropic:
            removableSuffixes = ["/messages", "/models"]
        case .ollama:
            removableSuffixes = ["/chat", "/tags"]
        case .cohere:
            removableSuffixes = ["/chat"]
        case .bedrock:
            if let range = path.range(of: "/model/", options: [.caseInsensitive, .backwards]),
               path.lowercased().hasSuffix("/converse") {
                path = String(path[..<range.lowerBound])
            }
            removableSuffixes = ["/foundation-models"]
        default:
            removableSuffixes = ["/chat/completions", "/completions", "/responses", "/models"]
        }

        var stripped = true
        while stripped {
            stripped = false
            let lower = path.lowercased()
            for suffix in removableSuffixes where lower.hasSuffix(suffix) {
                path = String(path.dropLast(suffix.count))
                while path.hasSuffix("/") { path.removeLast() }
                stripped = true
                break
            }
        }

        components.path = path
        components.fragment = nil
        var result = components.string ?? trimmed
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    // MARK: - 持久化与通知

    private func loadFromDisk() {
        guard let url = storageURL, FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(UnifiedAIServiceSnapshot.self, from: data)
            self.profiles = snapshot.profiles
            self.bindings = snapshot.bindings
            self.migrationState = snapshot.migration
            self.hasCorruptDiskSnapshot = false
        } catch {
            // 不以空白模板覆盖损坏的磁盘快照
            self.hasCorruptDiskSnapshot = true
            self.lastMigrationWarning = "统一 AI 配置文件读取失败，已保留原磁盘文件以避免覆盖。"
        }
    }

    private func persistToDisk() {
        guard !hasCorruptDiskSnapshot, let url = storageURL else { return }
        let snapshot = UnifiedAIServiceSnapshot(
            schemaVersion: 1,
            profiles: profiles,
            bindings: bindings,
            migration: migrationState
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // 磁盘暂不可写时保留内存状态，不中断运行
        }
    }

    private func notifyRelevantRoles(forProfileID profileID: UUID) {
        if bindings.recognition.profileID == profileID {
            notifyRecognitionChanged()
        }
        if bindings.authoring.profileID == profileID || bindings.critic.profileID == profileID {
            notifyAuthoringOrCriticChanged()
        }
        if bindings.realtimeVoice.profileID == profileID || bindings.realtimeVoice.profileID == nil {
            notifyRealtimeVoiceChanged()
        }
        // 自动跟随时，候选方案的可用性可能已改变。通知刷新无需在主线程判定哪把密钥可用。
        let selection = teachingSelection()
        if bindings.teaching.profileID == profileID
            || selection.fallback?.id == profileID
            || selection.candidates.contains(where: { $0.id == profileID }) {
            notifyTeachingChanged()
        }
    }

    private func notifyRecognitionChanged() {
        onRecognitionBindingChanged?(projectedRecognitionCatalog())
    }

    private func notifyAuthoringOrCriticChanged() {
        onAuthoringOrCriticBindingChanged?()
    }

    private func notifyRealtimeVoiceChanged() {
        onRealtimeVoiceBindingChanged?()
    }

    private func notifyTeachingChanged() {
        onTeachingBindingChanged?()
    }

    private func notifyLocalVoiceChanged() {
        onLocalVoiceBindingChanged?()
    }
}
