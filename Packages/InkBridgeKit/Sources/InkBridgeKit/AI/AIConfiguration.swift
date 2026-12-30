import Foundation

// MARK: - AI 协议、触发模式与任务意图档位

/// 支持的三大多模态视觉模型接入协议。
public enum AIProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case openAICompatible
    case geminiNative
    case anthropicCompatible

    public var displayName: String {
        switch self {
        case .openAICompatible:
            return "OpenAI 兼容协议"
        case .geminiNative:
            return "Gemini 原生协议"
        case .anthropicCompatible:
            return "Anthropic 兼容协议"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAICompatible:
            return "https://api.openai.com/v1"
        case .geminiNative:
            return "https://generativelanguage.googleapis.com/v1beta"
        case .anthropicCompatible:
            return "https://api.anthropic.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAICompatible:
            return "gpt-4o"
        case .geminiNative:
            return "gemini-2.5-flash"
        case .anthropicCompatible:
            return "claude-sonnet-4-20250514"
        }
    }
}

/// 统一 AI 服务商池支持的 10 种协议（与 InkBridgeAuthoring 原生端点协议严格对齐）。
public enum AIProtocolKind: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case openai
    case responses
    case anthropic
    case google
    case ollama
    case cohere
    case bedrock
    case deepseek
    case alibaba
    case mistral

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openai: return "OpenAI Chat"
        case .responses: return "OpenAI Responses"
        case .anthropic: return "Anthropic"
        case .google: return "Google Gemini"
        case .ollama: return "Ollama"
        case .cohere: return "Cohere"
        case .bedrock: return "Amazon Bedrock"
        case .deepseek: return "DeepSeek"
        case .alibaba: return "通义千问"
        case .mistral: return "Mistral"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .openai: return "OpenAI"
        case .responses: return "Responses"
        case .anthropic: return "Anthropic"
        case .google: return "Gemini"
        case .ollama: return "Ollama"
        case .cohere: return "Cohere"
        case .bedrock: return "Bedrock"
        case .deepseek: return "DeepSeek"
        case .alibaba: return "通义千问"
        case .mistral: return "Mistral"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openai, .responses:
            return "https://api.openai.com/v1"
        case .anthropic:
            return "https://api.anthropic.com/v1"
        case .google:
            return "https://generativelanguage.googleapis.com/v1beta"
        case .ollama:
            return "http://127.0.0.1:11434/api"
        case .cohere:
            return "https://api.cohere.com/v2"
        case .bedrock:
            return "https://bedrock-runtime.us-east-1.amazonaws.com"
        case .deepseek:
            return "https://api.deepseek.com"
        case .alibaba:
            return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .mistral:
            return "https://api.mistral.ai/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openai:
            return "gpt-4o"
        case .responses:
            return "gpt-5.2"
        case .anthropic:
            return "claude-sonnet-4-20250514"
        case .google:
            return "gemini-2.5-flash"
        case .ollama:
            return "qwen2.5vl"
        case .cohere:
            return "command-a-03-2025"
        case .bedrock:
            return "anthropic.claude-3-5-sonnet-20241022-v2:0"
        case .deepseek:
            return "deepseek-chat"
        case .alibaba:
            return "qwen-vl-max"
        case .mistral:
            return "pixtral-large-latest"
        }
    }

    public var suggestedModels: [String] {
        switch self {
        case .openai:
            return ["gpt-4o", "gpt-4.1", "gpt-5.2", "qwen2.5-vl-72b-instruct", "kimi-k2.5"]
        case .responses:
            return ["gpt-5.2", "gpt-5", "o3", "o4-mini"]
        case .anthropic:
            return ["claude-sonnet-4-20250514", "claude-opus-4-20250514", "claude-3-7-sonnet-20250219"]
        case .google:
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"]
        case .ollama:
            return ["qwen2.5vl", "llama3.2-vision", "gemma3"]
        case .cohere:
            return ["command-a-03-2025", "command-r-plus"]
        case .bedrock:
            return ["anthropic.claude-3-5-sonnet-20241022-v2:0", "us.anthropic.claude-sonnet-4-20250514-v1:0"]
        case .deepseek:
            return ["deepseek-chat", "deepseek-reasoner", "deepseek-vl2"]
        case .alibaba:
            return ["qwen-vl-max", "qwen-vl-plus", "qwen3-coder-plus", "qwen-max"]
        case .mistral:
            return ["pixtral-large-latest", "mistral-large-latest", "codestral-latest"]
        }
    }

    /// 是否支持墨页笔记手写视觉识别与画图通道（其余协议可用于 AI 开发建站，并在识别端清晰提示）。
    public var supportsNoteVision: Bool {
        switch self {
        case .openai, .anthropic, .google, .deepseek, .alibaba, .mistral, .ollama:
            return true
        case .responses, .cohere, .bedrock:
            return false
        }
    }

    /// 是否支持原生全双工实时语音多模态协议（Gemini Live / OpenAI Realtime）。
    public var supportsNativeRealtimeVoice: Bool {
        switch self {
        case .google, .openai, .responses:
            return true
        case .anthropic, .ollama, .cohere, .bedrock, .deepseek, .alibaba, .mistral:
            return false
        }
    }

    /// 各协议对应的默认实时语音多模态模型 ID（非原生实时协议自动回退至通用视觉/对话模型）。
    public var defaultRealtimeVoiceModel: String {
        switch self {
        case .google:
            return "gemini-2.5-flash-native-audio-preview-12-2025"
        case .openai, .responses:
            return "gpt-realtime"
        case .anthropic, .ollama, .cohere, .bedrock, .deepseek, .alibaba, .mistral:
            return defaultModel
        }
    }

    /// 实时语音角色下拉列表推荐模型。
    public var suggestedRealtimeVoiceModels: [String] {
        switch self {
        case .google:
            return [
                "gemini-2.5-flash-native-audio-preview-12-2025",
                "gemini-2.0-flash-live-001",
                "gemini-2.5-flash"
            ]
        case .openai, .responses:
            return [
                "gpt-realtime",
                "gpt-4o-realtime-preview",
                "gpt-4o-mini-realtime-preview",
                "gpt-4o"
            ]
        default:
            return suggestedModels
        }
    }

    /// 映射到旧版 3 协议枚举，确保向下兼容既有调用与响应解析器。
    public var legacyProvider: AIProviderKind {
        switch self {
        case .google:
            return .geminiNative
        case .anthropic:
            return .anthropicCompatible
        case .openai, .responses, .ollama, .cohere, .bedrock, .deepseek, .alibaba, .mistral:
            return .openAICompatible
        }
    }

    public static func from(legacyProvider: AIProviderKind) -> AIProtocolKind {
        switch legacyProvider {
        case .openAICompatible: return .openai
        case .geminiNative: return .google
        case .anthropicCompatible: return .anthropic
        }
    }
}

/// 统一 AI 服务商鉴权请求头方式。
public enum AIAuthMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case auto
    case bearer
    case raw
    case azure
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .bearer: return "Bearer Token"
        case .raw: return "Authorization"
        case .azure: return "Azure api-key"
        case .none: return "无需鉴权"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自动"
        case .bearer: return "Bearer"
        case .raw: return "Raw"
        case .azure: return "Azure"
        case .none: return "无鉴权"
        }
    }

    /// 兼容解析来自 HTMLAgent Keychain 的 `auth` / `resolvedAuth` 字符串。
    public static func fromAuthoringAuth(_ raw: String?, provider: AIProtocolKind) -> AIAuthMode {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {
            return .auto
        }
        if let direct = AIAuthMode(rawValue: trimmed) {
            return direct
        }
        switch trimmed {
        case "anthropic":
            return provider == .anthropic ? .auto : .auto
        case "google":
            return provider == .google ? .auto : .auto
        default:
            return .auto
        }
    }
}

/// AI 视觉解题助手触发策略。
public enum AITriggerMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// 停笔静置指定秒数后自动触发识别。
    case autoAfterPause
    /// 仅由用户手动点击「AI 识别」按钮触发。
    case manualOnly
}

/// AI 课堂任务意图档位（默认 `.concise` 极简直出）。
public enum AITaskMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// 智能极简直出：纯函数只画图+1行特征，纯计算只出结果，显式要求过程才分步。
    case concise
    /// 仅输出函数图像/几何 SVG 与可选 1 行特征摘要。
    case plotOnly
    /// 完整分步推导（2~5 步关键转折）+ 最终答案 + 必要图/表。
    case detailed
    /// 逐行批改手写解答，聚焦首个错步与订正公式。
    case grade
    /// 基于原题知识点生成 1~2 道同型变式练习（默认折叠答案）。
    case practice
    /// 极速纯公式排版：仅输出规范 LaTeX 原式。
    case typeset

    /// 浮于工具栏下方的 5 档简洁胶囊集合。
    public static let capsuleModes: [AITaskMode] = [.concise, .plotOnly, .detailed, .grade, .practice]

    /// 严格 2 字中文胶囊标签。
    public var capsuleLabel: String {
        switch self {
        case .concise: return "极简"
        case .plotOnly: return "画图"
        case .detailed: return "详解"
        case .grade: return "批改"
        case .practice: return "变式"
        case .typeset: return "排版"
        }
    }

    /// 完整中文名称（用于设置页与菜单）。
    public var displayName: String {
        switch self {
        case .concise: return "极简直出"
        case .plotOnly: return "仅画图"
        case .detailed: return "分步详解"
        case .grade: return "批改纠错"
        case .practice: return "同型变式"
        case .typeset: return "印刷公式"
        }
    }

    /// 按模式推荐的采样温度。
    public var recommendedTemperature: Double {
        switch self {
        case .concise: return 0.2
        case .plotOnly: return 0.15
        case .detailed: return 0.2
        case .grade: return 0.1
        case .practice: return 0.4
        case .typeset: return 0.05
        }
    }

    /// 拼接到请求用户消息中的模式指令（精准约束输出长度与字段）。
    public var userDirective: String {
        switch self {
        case .concise:
            return "按默认极简直出原则处理：若仅为函数式或几何对象，仅输出 plotSpec 与不超过 24 字的 1 行 summary，steps 必须为空数组 []，finalAnswerLatex 置空；若仅为计算、化简、解方程或求导积分且未要求写过程，仅输出 recognizedExpression 与 finalAnswerLatex，steps 必须为空数组 []；仅当图中明确写了过程、证明或详解时，才给 2~4 步精炼 steps。"
        case .plotOnly:
            return "仅画图模式：intent 设为 \"plot\"，仅输出完整 plotSpec（含 curves、可选 parameters、keyPoints、asymptotes 或纯矢量 svgMarkup）与可选 1 行不超过 24 字 summary；强制 steps 为 []，finalAnswerLatex 为空字符串。"
        case .detailed:
            return "分步详解模式：输出紧凑 2~5 步关键推导 steps（每步 explanation 不超过 24 字）、最终答案 finalAnswerLatex，以及必要的 plotSpec 或 tables。"
        case .grade:
            return "作业批改模式：逐行核查图中手写解答，intent 设为 \"grade\"，输出 grading（verdict、不超过 24 字总评 summary、首个错步序号 firstErrorStepIndex、逐行 lineChecks 与错步订正公式），禁止复述正确步骤废话，steps 必须为空数组 []。"
        case .practice:
            return "同型变式模式：基于图中题目核心知识点生成 1~2 道同型变式题填入 practiceItems（含 difficulty、stem、1 句 hint、answerLatex 与 2~3 行 briefSolution），intent 设为 \"practice\"，steps 必须为空数组 []。"
        case .typeset:
            return "手写公式转印刷体模式：仅将手写数学式准确排版为标准 LaTeX 填入 recognizedExpression（支持多行 aligned、方程组与矩阵），intent 设为 \"typeset\"，强制 steps 为 []、finalAnswerLatex 为空字符串、plotSpec 为 null。"
        }
    }
}

// MARK: - AI 配置方案

/// 单个 AI 模型接入预设（绝不包含明文 API Key；密钥由 `AIKeychainStore` 凭 `keychainAccount` 安全托管）。
public struct AIConfiguration: Codable, Hashable, Sendable, Identifiable {
    public static let defaultAutoTriggerDelaySeconds: Double = 1.2
    public static let minAutoTriggerDelaySeconds: Double = 0.6
    public static let maxAutoTriggerDelaySeconds: Double = 4.0
    public static let defaultTimeoutSeconds: Double = 30.0

    /// v4 极简直出优先系统提示词（支持极简直出、含参交互绘图、参数化 SVG、逐行批改、同型变式与纯公式排版）。
    public static let defaultSystemPrompt: String = """
    你是墨页（InkBridge）数学与理工课堂视觉助手。识别图像中的手写笔迹或圈选题干，严格仅输出一个合法 JSON 对象，严禁寒暄、客套或解释性废话。

    默认输出原则（极简直出优先）：
    1. 若输入仅为函数式或几何对象（如 y=x^2、f(x)=sin 2x、y=ax^2+c、三角形条件）：intent 设为 "plot"，steps 必须为空数组 []，finalAnswerLatex 置空 ""，仅返回完整 plotSpec 与 1 句不超过 24 字的核心特征 summary。
    2. 若输入仅为计算、化简、解方程、求导/积分或选填题且未要求写过程：intent 设为 "solve"，steps 必须为空数组 []，仅返回规范 recognizedExpression 与 finalAnswerLatex（必要时加不超过 18 字 summary）。
    3. 仅当用户指令要求「详解」，或图中明确写了「过程/证明/求证/详解」时，才输出紧凑 2~5 步 steps（每步 explanation 不超过 24 字）。
    4. 若函数含待定参数（如 a、b、k、omega、phi），在 plotSpec.curves[].fn 中使用纯 ASCII 标识符（如 omega、phi、theta）并在 plotSpec.parameters 提供滑块区间（最多 4 个参数，label 使用标准 LaTeX）；纯矢量几何图可在 plotSpec.svgMarkup 中使用带 id 的元素并配合 plotSpec.svgParamBindings 声明参数联动。
    5. 多曲线对比图（如同时绘制 $\\ln x$、$e^x$、$x^2$、$\\frac{1}{x}$）必须使用均衡可读的教学视域（如 xDomain: [-6, 6], yDomain: [-6, 6]），严禁因指数增长或奇点放大 yDomain 把其他曲线压扁，且每条曲线必须填写规范 LaTeX 格式的 label（如 "y = \\\\ln x"、"y = e^x"、"y = x^2"、"y = \\\\frac{1}{x}"）。
    6. 所有公式字段使用标准 LaTeX；中文文本（summary/explanation/tables/diagnosis/stem/hint/briefSolution）中所有数学量、幂次、下标、分数与不等号必须用 $...$ 包裹，严禁裸露原始 ASCII 数学写法（如 x^2、1/2、<=、>=、!=）。

    JSON Schema（按当前任务模式仅填写必要字段，空数组可省略或为 []）：
    {
      "intent": "solve" | "plot" | "both" | "typeset" | "grade" | "practice",
      "recognizedExpression": "标准 LaTeX 原式或精炼题干",
      "summary": "可选，不超过 24 字单行核心特征/结论摘要",
      "steps": [{ "title": "简短标题", "latex": "标准 LaTeX", "explanation": "不超过 24 字说明" }],
      "finalAnswerLatex": "最终结果标准 LaTeX",
      "tables": [{ "title": "表名", "headers": ["列1"], "rows": [["值1"]] }],
      "plotSpec": {
        "title": "图像标题",
        "curves": [{ "fn": "显式表达式如 a*x^2 - 2*x + c", "label": "曲线标签", "color": "#1E78FF", "dashed": false }],
        "parameters": [{ "name": "a", "label": "a", "min": -4, "max": 4, "step": 0.5, "value": 1, "unit": null }],
        "xDomain": [-6, 6],
        "yDomain": [-6, 6],
        "keyPoints": [{ "x": 0, "y": 0, "label": "顶点 $(0,0)$", "kind": "extremum", "xExpr": null, "yExpr": null }],
        "asymptotes": [{ "axis": "x", "value": 0, "valueExpr": null, "label": "x = 0" }],
        "svgMarkup": null,
        "svgParamBindings": [{ "targetId": "angle-arc", "attribute": "d", "expr": "..." }]
      },
      "grading": {
        "verdict": "correct" | "partial" | "incorrect",
        "summary": "不超过 24 字批改总评",
        "firstErrorStepIndex": 2,
        "lineChecks": [{ "stepIndex": 1, "status": "correct" | "error" | "warning", "originalLatex": "学生原式", "diagnosis": "不超过 22 字错因（正确可留空）", "correctionLatex": "订正后 LaTeX（正确可留空）" }]
      },
      "practiceItems": [{
        "id": "p1",
        "difficulty": "basic" | "intermediate" | "challenge",
        "stem": "题干（公式用 $...$）",
        "hint": "1 句解题切入提示",
        "answerLatex": "最终答案 LaTeX",
        "briefSolution": "2~3 行精简解析"
      }]
    }
    """

    public var id: UUID
    public var presetName: String
    public var provider: AIProviderKind
    public var baseURL: String
    public var model: String
    public var triggerMode: AITriggerMode
    public var autoTriggerDelaySeconds: Double
    public var systemPrompt: String
    public var timeoutSeconds: Double
    public var isEnabled: Bool
    public var defaultTaskMode: AITaskMode
    public var authMode: AIAuthMode
    public var protocolKind: AIProtocolKind?
    public var generationPath: String?
    public var modelsPath: String?
    public var useRootPath: Bool
    public var unifiedProfileID: UUID?
    /// 笔记识别视觉请求的思考强度（默认 `.auto`；按所选模型能力自动映射或跳过）。
    public var thinkingEffort: AIThinkingEffortLevel

    public var effectiveProtocolKind: AIProtocolKind {
        protocolKind ?? AIProtocolKind.from(legacyProvider: provider)
    }

    public init(
        id: UUID = UUID(),
        presetName: String = "默认视觉模型",
        provider: AIProviderKind = .openAICompatible,
        baseURL: String? = nil,
        model: String? = nil,
        triggerMode: AITriggerMode = .autoAfterPause,
        autoTriggerDelaySeconds: Double = AIConfiguration.defaultAutoTriggerDelaySeconds,
        systemPrompt: String = AIConfiguration.defaultSystemPrompt,
        timeoutSeconds: Double = AIConfiguration.defaultTimeoutSeconds,
        isEnabled: Bool = true,
        defaultTaskMode: AITaskMode = .concise,
        authMode: AIAuthMode = .auto,
        protocolKind: AIProtocolKind? = nil,
        generationPath: String? = nil,
        modelsPath: String? = nil,
        useRootPath: Bool = false,
        unifiedProfileID: UUID? = nil,
        thinkingEffort: AIThinkingEffortLevel = .auto
    ) {
        self.id = id
        self.presetName = presetName
        self.provider = provider
        self.baseURL = (baseURL ?? protocolKind?.defaultBaseURL ?? provider.defaultBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = (model ?? protocolKind?.defaultModel ?? provider.defaultModel).trimmingCharacters(in: .whitespacesAndNewlines)
        self.triggerMode = triggerMode
        self.autoTriggerDelaySeconds = Self.clampAutoTriggerDelay(autoTriggerDelaySeconds)
        self.systemPrompt = systemPrompt
        self.timeoutSeconds = min(max(timeoutSeconds, 5.0), 120.0)
        self.isEnabled = isEnabled
        self.defaultTaskMode = defaultTaskMode
        self.authMode = authMode
        self.protocolKind = protocolKind
        let trimmedGen = generationPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.generationPath = (trimmedGen?.isEmpty == false) ? trimmedGen : nil
        let trimmedModels = modelsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelsPath = (trimmedModels?.isEmpty == false) ? trimmedModels : nil
        self.useRootPath = useRootPath
        self.unifiedProfileID = unifiedProfileID
        self.thinkingEffort = thinkingEffort
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case presetName
        case provider
        case baseURL
        case model
        case triggerMode
        case autoTriggerDelaySeconds
        case systemPrompt
        case timeoutSeconds
        case isEnabled
        case defaultTaskMode
        case authMode
        case protocolKind
        case generationPath
        case modelsPath
        case useRootPath
        case unifiedProfileID
        case thinkingEffort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedProvider = (try? c.decodeIfPresent(AIProviderKind.self, forKey: .provider)) ?? .openAICompatible
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        presetName = (try? c.decodeIfPresent(String.self, forKey: .presetName)) ?? "默认视觉模型"
        provider = decodedProvider
        let rawBaseURL = (try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? decodedProvider.defaultBaseURL
        baseURL = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawModel = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? decodedProvider.defaultModel
        model = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        triggerMode = (try? c.decodeIfPresent(AITriggerMode.self, forKey: .triggerMode)) ?? .autoAfterPause
        let rawDelay = (try? c.decodeIfPresent(Double.self, forKey: .autoTriggerDelaySeconds)) ?? Self.defaultAutoTriggerDelaySeconds
        autoTriggerDelaySeconds = Self.clampAutoTriggerDelay(rawDelay)
        let rawPrompt = (try? c.decodeIfPresent(String.self, forKey: .systemPrompt)) ?? Self.defaultSystemPrompt
        systemPrompt = Self.isLegacyDefaultSystemPrompt(rawPrompt) ? Self.defaultSystemPrompt : rawPrompt
        let rawTimeout = (try? c.decodeIfPresent(Double.self, forKey: .timeoutSeconds)) ?? Self.defaultTimeoutSeconds
        timeoutSeconds = min(max(rawTimeout, 5.0), 120.0)
        isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        defaultTaskMode = (try? c.decodeIfPresent(AITaskMode.self, forKey: .defaultTaskMode)) ?? .concise
        authMode = (try? c.decodeIfPresent(AIAuthMode.self, forKey: .authMode)) ?? .auto
        protocolKind = try? c.decodeIfPresent(AIProtocolKind.self, forKey: .protocolKind)
        let rawGen = (try? c.decodeIfPresent(String.self, forKey: .generationPath))?.trimmingCharacters(in: .whitespacesAndNewlines)
        generationPath = (rawGen?.isEmpty == false) ? rawGen : nil
        let rawModels = (try? c.decodeIfPresent(String.self, forKey: .modelsPath))?.trimmingCharacters(in: .whitespacesAndNewlines)
        modelsPath = (rawModels?.isEmpty == false) ? rawModels : nil
        useRootPath = (try? c.decodeIfPresent(Bool.self, forKey: .useRootPath)) ?? false
        unifiedProfileID = try? c.decodeIfPresent(UUID.self, forKey: .unifiedProfileID)
        thinkingEffort = (try? c.decodeIfPresent(AIThinkingEffortLevel.self, forKey: .thinkingEffort)) ?? .auto
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(presetName, forKey: .presetName)
        try c.encode(provider, forKey: .provider)
        try c.encode(baseURL, forKey: .baseURL)
        try c.encode(model, forKey: .model)
        try c.encode(triggerMode, forKey: .triggerMode)
        try c.encode(autoTriggerDelaySeconds, forKey: .autoTriggerDelaySeconds)
        try c.encode(systemPrompt, forKey: .systemPrompt)
        try c.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(defaultTaskMode, forKey: .defaultTaskMode)
        if authMode != .auto { try c.encode(authMode, forKey: .authMode) }
        try c.encodeIfPresent(protocolKind, forKey: .protocolKind)
        try c.encodeIfPresent(generationPath, forKey: .generationPath)
        try c.encodeIfPresent(modelsPath, forKey: .modelsPath)
        if useRootPath { try c.encode(useRootPath, forKey: .useRootPath) }
        try c.encodeIfPresent(unifiedProfileID, forKey: .unifiedProfileID)
        if thinkingEffort != .auto { try c.encode(thinkingEffort, forKey: .thinkingEffort) }
    }

    /// 识别未手动改写过的历史内置默认提示词（v1~v3），解码老配置时自动无感升级至 v4 极简规则；用户自定义提示词 100% 保留。
    public static func isLegacyDefaultSystemPrompt(_ prompt: String) -> Bool {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return true
        }
        // 已是 v4 或更新版本
        if trimmed == defaultSystemPrompt {
            return false
        }
        let hasLegacyHeader =
            trimmed.hasPrefix("你是面向数学与理工课堂的专业视觉解题与函数绘图助手") ||
            trimmed.hasPrefix("你是面向数学课堂的视觉解题与函数绘图助手")
        let lacksV4Schema = !trimmed.contains("\"grading\"") && !trimmed.contains("\"practiceItems\"")
        let hasLegacyBodyFingerprint =
            trimmed.contains("\"recognizedExpression\"") &&
            trimmed.contains("\"finalAnswerLatex\"") &&
            trimmed.contains("\"plotSpec\"")
        return hasLegacyHeader && lacksV4Schema && hasLegacyBodyFingerprint
    }

    /// 对应的 Keychain 账号标识（不存储真实密钥）。
    public var keychainAccount: String {
        "inkbridge.ai.preset.\(id.uuidString.lowercased())"
    }

    /// 仅当启用且处于自动触发模式时返回停笔等待秒数；纯手动模式或停用时返回 nil。
    public var effectiveAutoTriggerDelay: Double? {
        guard isEnabled, triggerMode == .autoAfterPause else { return nil }
        return Self.clampAutoTriggerDelay(autoTriggerDelaySeconds)
    }

    public static func clampAutoTriggerDelay(_ seconds: Double) -> Double {
        min(max(seconds, minAutoTriggerDelaySeconds), maxAutoTriggerDelaySeconds)
    }

    /// 开箱内置三大协议预设模板。
    public static func builtInPresets() -> [AIConfiguration] {
        [
            AIConfiguration(
                presetName: "OpenAI 兼容（GPT-4o / 中转）",
                provider: .openAICompatible,
                baseURL: AIProviderKind.openAICompatible.defaultBaseURL,
                model: AIProviderKind.openAICompatible.defaultModel
            ),
            AIConfiguration(
                presetName: "Google Gemini 原生",
                provider: .geminiNative,
                baseURL: AIProviderKind.geminiNative.defaultBaseURL,
                model: AIProviderKind.geminiNative.defaultModel
            ),
            AIConfiguration(
                presetName: "Anthropic Claude 兼容",
                provider: .anthropicCompatible,
                baseURL: AIProviderKind.anthropicCompatible.defaultBaseURL,
                model: AIProviderKind.anthropicCompatible.defaultModel
            )
        ]
    }
}

/// 多 AI 预设方案管理器（可持久化至 UserDefaults 或 JSON 文件，完全不含密钥）。
public struct AIConfigurationCatalog: Codable, Hashable, Sendable {
    public private(set) var presets: [AIConfiguration]
    public var activePresetID: UUID?

    public init(
        presets: [AIConfiguration] = AIConfiguration.builtInPresets(),
        activePresetID: UUID? = nil
    ) {
        self.presets = presets
        self.activePresetID = activePresetID ?? presets.first?.id
    }

    public var activeConfiguration: AIConfiguration? {
        if let id = activePresetID, let matched = presets.first(where: { $0.id == id }) {
            return matched
        }
        return presets.first
    }

    public mutating func upsert(_ configuration: AIConfiguration, select: Bool = false) {
        if let index = presets.firstIndex(where: { $0.id == configuration.id }) {
            presets[index] = configuration
        } else {
            presets.append(configuration)
        }
        if select || activePresetID == nil {
            activePresetID = configuration.id
        }
    }

    public mutating func remove(id: UUID) {
        presets.removeAll { $0.id == id }
        if activePresetID == id {
            activePresetID = presets.first?.id
        }
    }

    public mutating func select(id: UUID) {
        guard presets.contains(where: { $0.id == id }) else { return }
        activePresetID = id
    }
}

// MARK: - AI 讲题（一对一白板老师）配置枚举

/// AI 讲题角色使用的模型跟随策略。
public enum AITeachingModelFollowMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 跟随「笔记识别与画图」角色当前配置。
    case followRecognition
    /// 跟随「实时语音协同」角色当前配置。
    case followRealtimeVoice
    /// 独立指定讲题专用服务商与模型。
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followRecognition: return "跟随笔记识别模型"
        case .followRealtimeVoice: return "跟随实时语音模型"
        case .custom: return "独立指定模型"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .followRecognition: return "随识别"
        case .followRealtimeVoice: return "随语音"
        case .custom: return "自定义"
        }
    }
}

/// AI 讲题输出协议偏好（工具调用或逐行 JSONL 流）。
public enum AITeachingProtocolPreference: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 按端点实际能力自动选择（优先工具调用，不支持时自动切换流式 JSONL）。
    case auto
    /// 优先使用 `board_step` 工具调用。
    case toolCall
    /// 优先使用逐行 JSONL 文本流。
    case jsonlStream

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动适配"
        case .toolCall: return "工具调用（board_step）"
        case .jsonlStream: return "流式文本（JSONL）"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自动"
        case .toolCall: return "工具"
        case .jsonlStream: return "JSONL"
        }
    }
}

/// AI 讲题默认授课风格。
public enum AITeachingDefaultStyle: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 正常精讲：完整思路、按步推导与边讲边画。
    case detailed
    /// 仅提示：讲到关键转折即停，等待学生思考作答。
    case hintsOnly
    /// 从错步讲：聚焦学生当前错因与关键订正。
    case errorFocused

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .detailed: return "正常精讲"
        case .hintsOnly: return "仅提示引导"
        case .errorFocused: return "从错步讲"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .detailed: return "精讲"
        case .hintsOnly: return "提示"
        case .errorFocused: return "纠错"
        }
    }
}

/// AI 独立讲题板默认版面排布模式。
public enum AITeachingBoardLayoutMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 按窗口宽高自适应（横屏左右并排，竖屏或窄分屏上下排布）。
    case auto
    /// 固定左右并排（左图右推导）。
    case sideBySide
    /// 固定上下排布（上图下推导）。
    case stacked

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自适应排布"
        case .sideBySide: return "左图右推导"
        case .stacked: return "上图下推导"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自适应"
        case .sideBySide: return "左右"
        case .stacked: return "上下"
        }
    }
}

/// AI 讲题默认学段（驱动三学段自适应教学法、口语节奏与板书风格）。
public enum AITeachingGradeLevel: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 根据题干内容自动判断学段。
    case auto
    /// 小学：具象线段图、生活化短句、慢节奏停顿。
    case elementary
    /// 初中：几何直观与逻辑推导并重、规范辅助线与因果链。
    case middle
    /// 高中：直击转化策略、高信息密度公式与常驻二级结论停靠区。
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动识别"
        case .elementary: return "小学"
        case .middle: return "初中"
        case .high: return "高中"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自动"
        case .elementary: return "小学"
        case .middle: return "初中"
        case .high: return "高中"
        }
    }
}

/// AI 讲题画布护眼主题。
public enum AITeachingCanvasTheme: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 护眼米黄纸感画布（`#FAF6E9`）。
    case warmIvory
    /// 深色护眼黑板（`#121619`）。
    case blackboardDark
    /// 跟随系统浅色/深色外观。
    case followSystem

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .warmIvory: return "护眼米黄"
        case .blackboardDark: return "深黑板"
        case .followSystem: return "跟随系统"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .warmIvory: return "米黄"
        case .blackboardDark: return "黑板"
        case .followSystem: return "跟随"
        }
    }
}
