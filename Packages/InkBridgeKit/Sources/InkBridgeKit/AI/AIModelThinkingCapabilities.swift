import Foundation

// MARK: - 通用思考强度与按模型能力自动识别引擎（覆盖笔记识别、AI 开发与实时语音）

/// 统一思考强度档位（兼容所有主流模型家族，按模型能力动态过滤可选项）。
public enum AIThinkingEffortLevel: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case auto
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .none: return "关闭"
        case .minimal: return "极低"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .xhigh: return "超高"
        case .max: return "最高"
        }
    }

    public var shortDisplayName: String { displayName }

    /// 映射到有序强度刻度，用于在不同模型档位集合间就近夹紧。
    fileprivate var ordinalRank: Int {
        switch self {
        case .auto: return -1
        case .none: return 0
        case .minimal: return 1
        case .low: return 2
        case .medium: return 3
        case .high: return 4
        case .xhigh: return 5
        case .max: return 6
        }
    }
}

/// 单个模型的思考能力画像（由协议、接口地址与模型 ID 自动推断）。
public struct AIModelThinkingProfile: Equatable, Sendable {
    public enum WireStrategy: String, Equatable, Sendable {
        case unsupported
        case geminiThinkingLevel
        case geminiThinkingBudget
        case anthropicThinking
        case kimiCodeReasoningEffort
        case openAIReasoningEffort
        case deepseekThinking
        case alibabaThinking
        case zhipuThinking
        case mistralReasoning
        case ollamaThink
    }

    public let supportsThinkingControl: Bool
    /// 该模型真实支持的具体档位（有序、去重、不含 `.auto`）。
    public let supportedLevels: [AIThinkingEffortLevel]
    public let wireStrategy: WireStrategy
    /// 实时语音场景推荐档位（兼顾低延迟与空间/操控准确率）。
    public let recommendedRealtimeLevel: AIThinkingEffortLevel

    public init(
        supportsThinkingControl: Bool,
        supportedLevels: [AIThinkingEffortLevel],
        wireStrategy: WireStrategy,
        recommendedRealtimeLevel: AIThinkingEffortLevel = .low
    ) {
        self.supportsThinkingControl = supportsThinkingControl && !supportedLevels.isEmpty
        self.supportedLevels = self.supportsThinkingControl ? supportedLevels : []
        self.wireStrategy = self.supportsThinkingControl ? wireStrategy : .unsupported
        self.recommendedRealtimeLevel = self.supportsThinkingControl
            ? Self.clampLevel(recommendedRealtimeLevel, to: self.supportedLevels)
            : .auto
    }

    /// 供「笔记识别」下拉/分段展示的完整选项（前置「自动」由模型默认决定）。
    public var recognitionPickerLevels: [AIThinkingEffortLevel] {
        guard supportsThinkingControl else { return [] }
        return [.auto] + supportedLevels
    }

    /// 供「实时语音」参数展示的具体选项（仅展示该模型实际支持的档位）。
    public var realtimePickerLevels: [AIThinkingEffortLevel] {
        supportedLevels
    }

    /// 将用户已选档位安全夹紧至当前模型真实支持的最近档位，杜绝发送不被服务端接受的非法档位。
    public func clamped(_ requested: AIThinkingEffortLevel) -> AIThinkingEffortLevel {
        guard supportsThinkingControl else { return .auto }
        if requested == .auto { return .auto }
        return Self.clampLevel(requested, to: supportedLevels)
    }

    /// 返回实际应下发给实时语音协议的有效具体档位（绝不返回 `.auto`）。
    public func effectiveRealtimeLevel(for requested: AIThinkingEffortLevel) -> AIThinkingEffortLevel? {
        guard supportsThinkingControl else { return nil }
        if requested == .auto { return recommendedRealtimeLevel }
        return Self.clampLevel(requested, to: supportedLevels)
    }

    /// 返回可读的能力摘要（如 `"极低 / 低 / 中 / 高"`）。
    public var summaryText: String {
        guard supportsThinkingControl else { return "该模型不支持思考调节" }
        return supportedLevels.map(\.shortDisplayName).joined(separator: " / ")
    }

    private static func clampLevel(_ target: AIThinkingEffortLevel, to supported: [AIThinkingEffortLevel]) -> AIThinkingEffortLevel {
        guard !supported.isEmpty else { return .auto }
        if supported.contains(target) { return target }
        let targetRank = target.ordinalRank
        return supported.min { lhs, rhs in
            let d1 = abs(lhs.ordinalRank - targetRank)
            let d2 = abs(rhs.ordinalRank - targetRank)
            if d1 != d2 { return d1 < d2 }
            return lhs.ordinalRank < rhs.ordinalRank
        } ?? supported[0]
    }
}

/// 跨协议、跨模型家族的思考能力自动识别器（与 InkBridgeAuthoring `runtime.js` 能力表同源对齐）。
public enum AIModelThinkingCapabilities {

    public static func resolve(
        provider: AIProtocolKind,
        baseURL: String,
        model: String
    ) -> AIModelThinkingProfile {
        let rawModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let id = stripVendorPrefix(rawModel)
        let lowerBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        guard !id.isEmpty else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }

        // 1. Kimi Code（api.kimi.com/coding 或 api.kimi.ai/coding，含 k3.2-flash / kimi-for-coding）
        if isKimiCodeGateway(baseURL: lowerBase, modelID: id) {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .high, .max],
                wireStrategy: .kimiCodeReasoningEffort,
                recommendedRealtimeLevel: .low
            )
        }

        // 2. Google Gemini 家族（支持原生协议或通过 OpenAI 兼容中转调用 Gemini 模型）
        if provider == .google || id.hasPrefix("gemini-") {
            return resolveGemini(modelID: id, isNativeGoogle: provider == .google)
        }

        // 3. Anthropic Claude 家族（支持原生协议或中转）
        if provider == .anthropic || id.contains("claude-") {
            return resolveAnthropic(modelID: id, isNativeAnthropic: provider == .anthropic)
        }

        // 4. DeepSeek 家族
        if provider == .deepseek || id.contains("deepseek") {
            return resolveDeepSeek(modelID: id)
        }

        // 5. 阿里云通义千问（Qwen3 / QwQ / QVQ / Qwen-Max / Qwen-Plus）
        if provider == .alibaba || id.hasPrefix("qwen") || id.hasPrefix("qwq") || id.hasPrefix("qvq") {
            return resolveAlibaba(modelID: id)
        }

        // 6. Kimi / Moonshot 开放平台（kimi-k2.5 / kimi-k2-thinking / moonshot-v1-thinking）
        if id.contains("kimi-k2.5") || id.contains("kimi-k2-thinking") || id.contains("moonshot") && id.contains("thinking") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.none, .low, .medium, .high],
                wireStrategy: .openAIReasoningEffort,
                recommendedRealtimeLevel: .low
            )
        }

        // 7. 智谱 GLM-4.5+ / GLM-5 / GLM-Z1
        if id.hasPrefix("glm-5") || id.hasPrefix("glm-4.5") || id.hasPrefix("glm-4.6") || id.hasPrefix("glm-4.7") || id.hasPrefix("glm-z1") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.none, .low, .medium, .high],
                wireStrategy: .zhipuThinking,
                recommendedRealtimeLevel: .low
            )
        }

        // 8. Mistral 思考模型
        if provider == .mistral || id.hasPrefix("mistral-") || id.hasPrefix("magistral") {
            if id.contains("mistral-small-2603") || id.contains("mistral-medium-3-5") || id.hasPrefix("magistral") {
                return AIModelThinkingProfile(
                    supportsThinkingControl: true,
                    supportedLevels: [.none, .high],
                    wireStrategy: .mistralReasoning,
                    recommendedRealtimeLevel: .none
                )
            }
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }

        // 9. Ollama 本地模型（仅对已知支持 think 参数的家族开放）
        if provider == .ollama {
            let supportsThink = id.contains("qwen3") || id.contains("deepseek-r") || id.contains("qwq")
                || id.contains("gpt-oss") || id.contains("gemma4") || id.contains("gemma-4")
                || id.contains("thinking") || id.contains("reasoner")
            if supportsThink {
                return AIModelThinkingProfile(
                    supportsThinkingControl: true,
                    supportedLevels: [.none, .low, .medium, .high],
                    wireStrategy: .ollamaThink,
                    recommendedRealtimeLevel: .low
                )
            }
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }

        // 10. OpenAI 推理家族（GPT-5 系列 / o1 / o3 / o4 / gpt-oss）
        if id.hasPrefix("gpt-5") {
            let isFivePointTwoPlus = id.hasPrefix("gpt-5.2") || id.hasPrefix("gpt-5.3") || id.hasPrefix("gpt-5.4") || id.hasPrefix("gpt-5-pro")
            let levels: [AIThinkingEffortLevel] = isFivePointTwoPlus
                ? [.none, .minimal, .low, .medium, .high, .xhigh]
                : [.minimal, .low, .medium, .high]
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: levels,
                wireStrategy: .openAIReasoningEffort,
                recommendedRealtimeLevel: .low
            )
        }
        if id.hasPrefix("o1") || id.hasPrefix("o3") || id.hasPrefix("o4") || id.contains("gpt-oss") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .medium, .high],
                wireStrategy: .openAIReasoningEffort,
                recommendedRealtimeLevel: .low
            )
        }

        // 其余常规非思考模型（如 gpt-4o / gpt-4.1 / llama / pixtral）：明确标记不支持，界面不展示无意义的档位按钮
        return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
    }

    // MARK: - 家族解析细节

    private static func isKimiCodeGateway(baseURL: String, modelID: String) -> Bool {
        if modelID.contains("k3.2") || modelID.contains("kimi-for-coding") {
            return true
        }
        return baseURL.contains("api.kimi.com/coding") || baseURL.contains("api.kimi.ai/coding")
    }

    private static func resolveGemini(modelID: String, isNativeGoogle: Bool) -> AIModelThinkingProfile {
        let strategy: AIModelThinkingProfile.WireStrategy = isNativeGoogle
            ? (isGemini3OrNewer(modelID) ? .geminiThinkingLevel : .geminiThinkingBudget)
            : .openAIReasoningEffort

        if isGemini3OrNewer(modelID) {
            if modelID.hasPrefix("gemini-3-pro") {
                return AIModelThinkingProfile(
                    supportsThinkingControl: true,
                    supportedLevels: [.low, .high],
                    wireStrategy: strategy,
                    recommendedRealtimeLevel: .low
                )
            }
            // Gemini 3 Flash / Gemini 4（Helium / Neon / Carbon / Hydrogen / Pro / Flash）
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.minimal, .low, .medium, .high],
                wireStrategy: strategy,
                recommendedRealtimeLevel: .low
            )
        }
        if modelID.contains("2.5-pro") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .medium, .high],
                wireStrategy: strategy,
                recommendedRealtimeLevel: .low
            )
        }
        if modelID.contains("2.5") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.none, .low, .medium, .high],
                wireStrategy: strategy,
                recommendedRealtimeLevel: .low
            )
        }
        if modelID.contains("thinking") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .medium, .high],
                wireStrategy: strategy,
                recommendedRealtimeLevel: .low
            )
        }
        return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
    }

    private static func resolveAnthropic(modelID: String, isNativeAnthropic: Bool) -> AIModelThinkingProfile {
        let isAdaptive = modelID.contains("4-6") || modelID.contains("4.6")
            || modelID.contains("4-7") || modelID.contains("4.7")
            || modelID.contains("claude-5") || modelID.contains("-5-")
        let isThinkingSupported = isAdaptive
            || modelID.contains("3-7") || modelID.contains("3.7")
            || modelID.contains("sonnet-4") || modelID.contains("opus-4") || modelID.contains("haiku-4")
            || modelID.contains("4-sonnet") || modelID.contains("4-opus")
        guard isThinkingSupported else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        let levels: [AIThinkingEffortLevel] = isAdaptive
            ? [.none, .low, .medium, .high, .max]
            : [.none, .low, .medium, .high]
        return AIModelThinkingProfile(
            supportsThinkingControl: true,
            supportedLevels: levels,
            wireStrategy: isNativeAnthropic ? .anthropicThinking : .openAIReasoningEffort,
            recommendedRealtimeLevel: .low
        )
    }

    private static func resolveDeepSeek(modelID: String) -> AIModelThinkingProfile {
        if modelID.contains("vl") {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        if modelID.contains("reasoner") || modelID.contains("-r1") || modelID.hasSuffix("-r") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .medium, .high],
                wireStrategy: .deepseekThinking,
                recommendedRealtimeLevel: .low
            )
        }
        return AIModelThinkingProfile(
            supportsThinkingControl: true,
            supportedLevels: [.none, .low, .high, .max],
            wireStrategy: .deepseekThinking,
            recommendedRealtimeLevel: .none
        )
    }

    private static func resolveAlibaba(modelID: String) -> AIModelThinkingProfile {
        if modelID.hasPrefix("qwq") || modelID.hasPrefix("qvq") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.low, .medium, .high],
                wireStrategy: .alibabaThinking,
                recommendedRealtimeLevel: .low
            )
        }
        if modelID.hasPrefix("qwen3") || modelID.hasPrefix("qwen-3")
            || modelID.contains("qwen-plus") || modelID.contains("qwen-max")
            || modelID.contains("qwen-flash") || modelID.contains("thinking") {
            return AIModelThinkingProfile(
                supportsThinkingControl: true,
                supportedLevels: [.none, .low, .medium, .high],
                wireStrategy: .alibabaThinking,
                recommendedRealtimeLevel: .low
            )
        }
        return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
    }

    public static func isGemini3OrNewer(_ model: String) -> Bool {
        let lower = stripVendorPrefix(model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        guard lower.hasPrefix("gemini-") else { return false }
        let suffix = lower.dropFirst("gemini-".count)
        guard let firstChar = suffix.first, firstChar.isNumber else { return false }
        if firstChar >= "3" && firstChar <= "9" { return true }
        if firstChar == "1", let second = suffix.dropFirst().first, second.isNumber { return true }
        return false
    }

    private static func stripVendorPrefix(_ lowerModel: String) -> String {
        for prefix in ["models/", "openai/", "google/", "anthropic/", "deepseek/", "moonshot/", "alibaba/", "qwen/"] {
            if lowerModel.hasPrefix(prefix) {
                return String(lowerModel.dropFirst(prefix.count))
            }
        }
        return lowerModel
    }

    // MARK: - 协议线级参数注入助手（统一供笔记视觉识别与实时流式通道复用）

    public static func geminiThinkingLevelWireValue(for level: AIThinkingEffortLevel) -> String {
        switch level {
        case .none, .minimal: return "minimal"
        case .auto, .low: return "low"
        case .medium: return "medium"
        case .high, .xhigh, .max: return "high"
        }
    }

    public static func geminiThinkingBudget(for level: AIThinkingEffortLevel, realtimeMode: Bool) -> Int {
        switch level {
        case .none: return 0
        case .minimal: return 256
        case .auto, .low: return realtimeMode ? 1024 : 2048
        case .medium: return realtimeMode ? 2048 : 8192
        case .high: return realtimeMode ? 4096 : 16384
        case .xhigh, .max: return realtimeMode ? 6144 : 24576
        }
    }

    public static func anthropicThinkingBudget(for level: AIThinkingEffortLevel, realtimeMode: Bool) -> Int {
        switch level {
        case .none, .auto: return 0
        case .minimal: return 1024
        case .low: return realtimeMode ? 1024 : 2048
        case .medium: return realtimeMode ? 2048 : 6144
        case .high: return realtimeMode ? 4096 : 12288
        case .xhigh, .max: return realtimeMode ? 6144 : 20480
        }
    }

    public static func kimiCodeReasoningWireValue(for level: AIThinkingEffortLevel) -> String {
        switch level {
        case .auto, .none, .minimal, .low: return "low"
        case .medium, .high: return "high"
        case .xhigh, .max: return "max"
        }
    }

    public static func openAIReasoningWireValue(for level: AIThinkingEffortLevel) -> String {
        switch level {
        case .none: return "none"
        case .minimal: return "minimal"
        case .auto, .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .xhigh, .max: return "xhigh"
        }
    }
}
