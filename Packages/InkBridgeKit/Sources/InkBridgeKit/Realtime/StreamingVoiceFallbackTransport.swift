import Foundation

// MARK: - 全服务商通用流式极速语音兜底通道（DeepSeek / 通义千问 / Claude / Kimi / 智谱 / Ollama / 任意中转）

/// 面向不支持原生 WebSocket 音频流的通用服务商：
/// - 端侧流式识别出句后，随最新激光笔/屏幕融合 JPEG 关键帧并发发起 SSE 流式请求；
/// - 使用 `RealtimeNDJSONActionParser` 逐 token 解析，每闭合一个 JSON 绘图指令立刻推送给画布落笔（首笔零等待整段回复）；
/// - 支持 Barge-In 立即取消在途请求（`Task.cancel()`），保留最近 6 轮轻量对话记忆。
public final class StreamingVoiceFallbackTransport: RealtimeSessionTransport, @unchecked Sendable {
    public let preferredInputSampleRate: Int = 16_000
    public let consumesRawAudioStream: Bool = false
    public let events: AsyncStream<RealtimeEvent>

    private let config: RealtimeSessionConfig
    private let session: URLSession
    private let ttsClient: NeuralTTSClient
    private let localTTSEngine: any LocalNeuralTTSEngineProtocol
    private let continuation: AsyncStream<RealtimeEvent>.Continuation

    private let stateLock = NSLock()
    private var latestVisualFrame: RealtimeVisualFrame?
    private var activeTask: Task<Void, Never>?
    private var activeTTSCancellers: [@Sendable () -> Void] = []
    private var lastOrderedTTSPlaybackTask: Task<Void, Never>?
    private var ttsGeneration: Int = 0
    private var activeLocalTTSCount: Int = 0
    private var history: [(role: String, text: String)] = []
    private var isConnected = false
    private var isDisconnected = false
    private struct RequestOptions: Sendable {
        var allowImage = true
        var allowThinkingHint = true
        var allowTemperature = true
        var compactContext = false
    }

    /// 只在修正请求确实收到有效输出后沿用，HTTP 400 本身不能证明模型不支持视觉。
    private var sessionOptions = RequestOptions()

    public init(
        config: RealtimeSessionConfig,
        session: URLSession = .shared,
        ttsClient: NeuralTTSClient? = nil,
        localTTSEngine: (any LocalNeuralTTSEngineProtocol)? = nil
    ) {
        self.config = config
        self.session = session
        self.ttsClient = ttsClient ?? NeuralTTSClient(session: session)
        self.localTTSEngine = localTTSEngine ?? NeuTTSLocalEngine.shared
        var captured: AsyncStream<RealtimeEvent>.Continuation!
        self.events = AsyncStream<RealtimeEvent>(bufferingPolicy: .bufferingNewest(256)) { cont in
            captured = cont
        }
        self.continuation = captured
    }

    deinit {
        activeTask?.cancel()
        for cancel in activeTTSCancellers { cancel() }
        if activeLocalTTSCount > 0 {
            localTTSEngine.cancelCurrentSynthesis()
        }
        lastOrderedTTSPlaybackTask?.cancel()
        continuation.finish()
    }

    // MARK: - 纯函数请求构造与 SSE 增量解包（支持单测覆盖）

    public static func buildStreamingRequest(
        config: RealtimeSessionConfig,
        utterance: String,
        visualFrame: RealtimeVisualFrame?,
        history: [(role: String, text: String)],
        allowImage: Bool = true,
        allowThinkingDisable: Bool = true,
        allowTemperature: Bool = true,
        compactContext: Bool = false
    ) throws -> URLRequest {
        let directive = compactContext
            ? """
            仅输出 NDJSON，每行一个动作 JSON，第一行立即执行，禁止代码围栏。多步连续指令（如先翻页/新建页再画图写字）必须按先后顺序逐行输出全部动作。按系统规定选用工具。
            例如 {"tool":"ui_action","op":"turn_page","direction":"next","create_if_needed":true}
            {"tool":"draw_shape","kind":"triangle","points":[{"x":200,"y":200},{"x":200,"y":400},{"x":350,"y":400}]}
            {"tool":"draw_axes_plot","bounds":{"x":250,"y":300,"w":360,"h":260},"x_range":[-5,5],"y_range":[-4,4],"conics":[{"kind":"ellipse","a":3,"b":2}]}
            {"tool":"write_ink","text":"a = 3","anchor":{"x":500,"y":550}}
            \(config.enableVoicePlayback ? "可在末行用 speak 简短确认。" : "静默执行，禁止输出 speak。")
            """
            : RealtimeToolSchemaRegistry.ndjsonFallbackDirective(enableVoicePlayback: config.enableVoicePlayback)
        let systemText = config.systemInstruction + "\n\n" + directive
        let boundedHistory = RealtimePromptContext.history(history, compact: compactContext)
        let messagesToReplay = compactContext ? [] : boundedHistory
        var userText = compactContext ? RealtimePromptContext.quotedHistory(boundedHistory) : ""
        if let meta = visualFrame?.laserMetadata {
            userText += "[画面与锚点] \(meta.toCompactPromptJSON(compact: compactContext))\n"
        }
        userText += userText.isEmpty ? utterance : "指令：\(utterance)"
        let imageBase64 = (allowImage && visualFrame?.jpegData.isEmpty == false)
            ? visualFrame?.jpegData.base64EncodedString()
            : nil
        let effort = config.thinkingEffort

        switch config.protocolKind {
        case .anthropic:
            let endpoint = try resolveEndpoint(
                baseURL: config.baseURL,
                defaultBase: AIProtocolKind.anthropic.defaultBaseURL,
                suffix: "/messages",
                overridePath: config.generationPath
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            applyAuth(config: config, to: &request)

            var messages: [[String: Any]] = messagesToReplay.map { item in
                ["role": item.role, "content": item.text]
            }
            var contentBlocks: [[String: Any]] = []
            if let imageBase64 {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": imageBase64
                    ]
                ])
            }
            contentBlocks.append(["type": "text", "text": userText])
            messages.append(["role": "user", "content": contentBlocks])

            var body: [String: Any] = [
                "model": config.model,
                "max_tokens": 4096,
                "stream": true,
                "system": systemText,
                "messages": messages
            ]
            if allowTemperature {
                body["temperature"] = 0.2
            }
            if allowThinkingDisable && effort != .off {
                let budget = AIModelThinkingCapabilities.anthropicThinkingBudget(for: effort.asThinkingLevel, realtimeMode: true)
                if budget > 0 {
                    body["thinking"] = ["type": "enabled", "budget_tokens": budget]
                    body["max_tokens"] = max(4096, budget + 2048)
                    body.removeValue(forKey: "temperature")
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return request

        case .google:
            let endpoint = try resolveGoogleStreamEndpoint(baseURL: config.baseURL, model: config.model)
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuth(config: config, to: &request)

            var parts: [[String: Any]] = [["text": userText]]
            if let imageBase64 {
                parts.append([
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": imageBase64
                    ]
                ])
            }
            var contents: [[String: Any]] = messagesToReplay.map { item in
                [
                    "role": item.role == "assistant" ? "model" : "user",
                    "parts": [["text": item.text]]
                ]
            }
            contents.append(["role": "user", "parts": parts])

            var genConfig: [String: Any] = allowTemperature ? ["temperature": 0.2] : [:]
            // 全面覆盖 Gemini 3/4（如 gemini-4-helium → thinkingLevel）与 Gemini 2.5（thinkingBudget），遇 400 自动剥离重试
            if allowThinkingDisable {
                if Self.isGemini3OrNewer(config.model) {
                    let level = AIModelThinkingCapabilities.geminiThinkingLevelWireValue(for: effort.asThinkingLevel)
                    genConfig["thinkingConfig"] = ["thinkingLevel": level]
                } else if config.model.lowercased().contains("2.5") {
                    let budget = AIModelThinkingCapabilities.geminiThinkingBudget(for: effort.asThinkingLevel, realtimeMode: true)
                    genConfig["thinkingConfig"] = ["thinkingBudget": budget]
                }
            }

            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": systemText]]],
                "contents": contents,
                "generationConfig": genConfig
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return request

        default:
            // OpenAI 兼容全家族：OpenAI / DeepSeek / 通义千问 / Kimi（含 k3.2-flash） / 智谱 / Mistral / Ollama
            let suffix = config.protocolKind == .ollama ? "/v1/chat/completions" : "/chat/completions"
            let endpoint = try resolveEndpoint(
                baseURL: config.baseURL,
                defaultBase: config.protocolKind.defaultBaseURL,
                suffix: suffix,
                overridePath: config.generationPath
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 45
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuth(config: config, to: &request)

            var messages: [[String: Any]] = [
                ["role": "system", "content": systemText]
            ]
            for item in messagesToReplay {
                messages.append(["role": item.role, "content": item.text])
            }
            if let imageBase64, config.protocolKind != .deepseek {
                messages.append([
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userText],
                        [
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(imageBase64)"]
                        ]
                    ]
                ])
            } else {
                messages.append(["role": "user", "content": userText])
            }

            var body: [String: Any] = [
                "model": config.model,
                "stream": true,
                "messages": messages
            ]
            // Kimi（k3.2-flash / kimi-k2.5 / kimi-for-coding）与 OpenAI 推理系列（o1/o3/o4/gpt-5）仅允许默认 temperature=1，禁止下发 0.2
            if allowTemperature && !Self.requiresOmittedTemperature(baseURL: config.baseURL, model: config.model) {
                body["temperature"] = 0.2
            }
            // 按协议与网关精准下发思考强度（遇 400 自动剥离重试，绝不阻塞可用性）
            if allowThinkingDisable {
                if config.protocolKind == .deepseek {
                    let isReasoner = config.model.lowercased().contains("reasoner") || config.model.lowercased().contains("-r")
                    if effort == .medium || effort == .high || effort == .xhigh || effort == .max || (isReasoner && effort != .off) {
                        body["thinking"] = ["type": "enabled"]
                        body["reasoning_effort"] = (effort == .high || effort == .xhigh || effort == .max) ? "high" : (effort == .medium ? "medium" : "low")
                    } else {
                        body["thinking"] = ["type": "disabled"]
                    }
                } else if config.protocolKind == .alibaba {
                    if effort == .off {
                        body["enable_thinking"] = false
                    } else {
                        body["enable_thinking"] = true
                        body["thinking_budget"] = AIModelThinkingCapabilities.geminiThinkingBudget(for: effort.asThinkingLevel, realtimeMode: true)
                    }
                } else if Self.isKimiCodeFlash(baseURL: config.baseURL, model: config.model) {
                    // Kimi Code k3.2-flash 官方支持 low / high / max（不接受 none/minimal），自动就近映射零 400 往返
                    body["reasoning_effort"] = AIModelThinkingCapabilities.kimiCodeReasoningWireValue(for: effort.asThinkingLevel)
                } else if Self.isOpenAIReasoningModel(config.model) {
                    body["reasoning_effort"] = AIModelThinkingCapabilities.openAIReasoningWireValue(for: effort.asThinkingLevel)
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return request
        }
    }

    private static func isGemini3OrNewer(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "models/", with: "")
        guard lower.hasPrefix("gemini-") else { return false }
        let suffix = lower.dropFirst("gemini-".count)
        guard let firstChar = suffix.first, firstChar.isNumber else { return false }
        if firstChar >= "3" && firstChar <= "9" { return true }
        // 兼容 gemini-10+ 等两位数大版本
        if firstChar == "1", let second = suffix.dropFirst().first, second.isNumber { return true }
        return false
    }

    private static func isKimiCodeFlash(baseURL: String, model: String) -> Bool {
        let lowerModel = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowerModel.contains("k3.2") || lowerModel.contains("kimi")
            || lowerBase.contains("api.kimi.com/coding")
            || lowerBase.contains("api.kimi.ai/coding")
    }

    private static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            || lower.contains("gpt-5")
            || lower.contains("deepseek-r")
            || lower.contains("qwq")
    }

    /// 判断模型是否要求省略自定义 temperature（如 Kimi k3.2-flash / kimi-k2.5 仅接受 temperature=1，OpenAI o1/o3/o4/gpt-5 禁止自定义温度）。
    public static func requiresOmittedTemperature(baseURL: String, model: String) -> Bool {
        if isKimiCodeFlash(baseURL: baseURL, model: model) { return true }
        let lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            || lower.contains("gpt-5")
            || lower.contains("moonshot-v1-thinking")
    }

    private enum InputIssue: String {
        case length = "输入长度超出模型限制"
        case history = "模型拒绝历史消息格式"
        case temperature = "模型不接受温度参数"
        case thinking = "模型不接受思考参数"
        case unsupportedVision = "模型不支持图片输入"
        case image = "当前画面未通过图片校验"
        case unspecified = "服务端未说明原因"
        case other = "服务端拒绝了请求参数"

        static func classify(status: Int, body: String) -> Self {
            // 不匹配服务端可能回显的原始请求，避免把正文里的 image、temperature 当成报错原因。
            let detail = StreamingVoiceFallbackTransport.extractErrorDetail(from: body).lowercased()
            var lower = detail
            if let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] {
                let fields = root["error"] as? [String: Any] ?? root
                for field in ["code", "type", "param", "status"] {
                    if let value = fields[field] as? String { lower += " " + value.lowercased() }
                }
            }
            func has(_ phrases: [String]) -> Bool { phrases.contains { lower.contains($0) } }
            if status == 413 || has([
                "context_length_exceeded", "context length", "context window", "context limit", "max_context",
                "too many tokens", "token limit", "input token count", "prompt is too long", "prompt too long",
                "input too long", "input is too long", "request too large", "payload too large", "messages too long",
                "上下文过长", "超过上下文", "输入过长", "上下文长度"
            ]) { return .length }
            if has(["reasoning_content", "assistant message", "assistant role", "roles must alternate",
                    "conversation history", "消息历史", "历史消息"]) { return .history }
            if has(["temperature"]) { return .temperature }
            if has(["reasoning_effort", "thinkingconfig", "thinking_config", "thinking_budget",
                    "enable_thinking", "thinking.type", "unsupported thinking", "unknown field: thinking"]) { return .thinking }
            if has(["image", "vision", "multimodal", "图片", "图像"]) {
                return has(["not support", "not supported", "unsupported", "doesn't support", "text-only",
                            "text only", "not allowed", "不支持"]) && !has(["mime", "format", "encoding", "size"])
                    ? .unsupportedVision : .image
            }
            return ["", "400", "bad request", "400 bad request", "http 400", "invalid request",
                    "invalid_request_error", "{}", "null"].contains(detail) ? .unspecified : .other
        }
    }

    /// 部分服务将原始 messages、截图或认证参数回显在错误体里。参数类错误仅显示本地分类。
    public static func formatHTTPError(statusCode: Int, model: String, rawBody: String) -> String {
        let detail = extractErrorDetail(from: rawBody)
        let prefix: String
        switch statusCode {
        case 400, 413, 415, 422:
            let reason = InputIssue.classify(status: statusCode, body: rawBody)
            return "模型服务返回 HTTP \(statusCode)（\(reason.rawValue)）"
        case 401, 403:
            prefix = "API 鉴权失败（HTTP \(statusCode)）"
        case 404:
            prefix = "模型「\(model)」不存在或接口路径错误（HTTP 404）"
        case 429:
            prefix = "请求过于频繁或额度不足（HTTP 429）"
        default:
            prefix = "模型服务返回 HTTP \(statusCode)"
        }
        return detail.isEmpty ? prefix : "\(prefix)：\(detail)"
    }

    /// 兼容某些第三方中转无视 `stream: true` 直接回整包 JSON 响应的文本抽取。
    public static func extractNonStreamingText(from rawBody: String, protocolKind: AIProtocolKind) -> String? {
        guard let data = rawBody.data(using: .utf8) else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return extractTextFromSingleJSONObject(json, protocolKind: protocolKind)
        }
        if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let pieces = arr.compactMap { extractTextFromSingleJSONObject($0, protocolKind: protocolKind) }
            let joined = pieces.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// 从任意协议的单条 SSE `data: ...` 行提取增量文本片段。
    public static func extractTextDelta(fromSSEData payload: String, protocolKind: AIProtocolKind) -> String? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "[DONE]",
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        switch protocolKind {
        case .anthropic:
            if (json["type"] as? String) == "content_block_delta",
               let delta = json["delta"] as? [String: Any],
               let text = delta["text"] as? String {
                return text
            }
            return nil

        case .google:
            if let candidates = json["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                // 严格过滤 Gemini 思考块（part["thought"] == true），防止内部思考文本污染 NDJSON 解析或字幕
                let joined = parts.compactMap { part -> String? in
                    if (part["thought"] as? Bool) == true { return nil }
                    return part["text"] as? String
                }.joined()
                return joined.isEmpty ? nil : joined
            }
            return nil

        default:
            if let choices = json["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any],
               let content = delta["content"] as? String {
                return content
            }
            return nil
        }
    }

    // MARK: - 生命周期方法

    public func connect() async throws {
        stateLock.withLock {
            isConnected = true
            isDisconnected = false
        }
        continuation.yield(.stateChanged(.listening))
    }

    public func sendAudioPCM(_ pcm16Data: Data, sampleRate: Int) async {
        // 兜底通道由端侧语音识别产出文本后走 `sendTextUtterance`。
    }

    public func sendVisualFrame(_ frame: RealtimeVisualFrame) async {
        stateLock.withLock {
            self.latestVisualFrame = frame
        }
    }

    public func sendTextUtterance(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let (allowed, frame, currentHistory) = stateLock.withLock { () -> (Bool, RealtimeVisualFrame?, [(String, String)]) in
            guard !self.isDisconnected else { return (false, nil, []) }
            self.activeTask?.cancel()
            self.cancelAllTTSTasksLocked()
            // 每次发话前宿主均发送本轮画面，失效或抓帧失败时不可沿用其他页面。
            defer { self.latestVisualFrame = nil }
            return (true, self.latestVisualFrame, self.history)
        }
        guard allowed else { return }
        continuation.yield(.userTranscript(text: trimmed, isFinal: true))
        continuation.yield(.stateChanged(.thinking))

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runStreamingTurn(utterance: trimmed, frame: frame, history: currentHistory)
        }
        stateLock.withLock {
            if !self.isDisconnected {
                self.activeTask = task
            } else {
                task.cancel()
                self.activeTask = nil
            }
        }
    }

    public func sendToolResult(callID: String, outputJSON: String) async {
        // 工具回执由流水线在整批落盘后通过 `sendObservationTurn(text:visualFrame:)` 统一附带最新画面回传模型。
    }

    /// 多轮流水线 Observe-Act-Verify 续跑入口：不发出重复用户字幕，携带最新落盘画面帧与工具回执立刻发起下一轮 SSE 请求。
    public func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let (allowed, frame, currentHistory) = stateLock.withLock { () -> (Bool, RealtimeVisualFrame?, [(String, String)]) in
            guard !self.isDisconnected else { return (false, nil, []) }
            self.activeTask?.cancel()
            let resolvedFrame = visualFrame ?? self.latestVisualFrame
            self.latestVisualFrame = nil
            return (true, resolvedFrame, self.history)
        }
        guard allowed else { return }
        continuation.yield(.stateChanged(.thinking))

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runStreamingTurn(utterance: trimmed, frame: frame, history: currentHistory)
        }
        stateLock.withLock {
            if !self.isDisconnected {
                self.activeTask = task
            } else {
                task.cancel()
                self.activeTask = nil
            }
        }
    }

    public func interrupt() async {
        stateLock.withLock {
            self.activeTask?.cancel()
            self.activeTask = nil
            self.cancelAllTTSTasksLocked()
        }
        continuation.yield(.interrupted)
        continuation.yield(.stateChanged(.listening))
    }

    public func disconnect() async {
        stateLock.withLock {
            self.isConnected = false
            self.isDisconnected = true
            self.activeTask?.cancel()
            self.activeTask = nil
            self.cancelAllTTSTasksLocked()
        }
        continuation.yield(.stateChanged(.disconnected))
    }

    // MARK: - 内部流式执行（首字提速 + HTTP 错误透出 + 400 兼容自动重试 + 8 字首片抢跑 + DeepSeek 流式 TTS）

    private func runStreamingTurn(
        utterance: String,
        frame: RealtimeVisualFrame?,
        history: [(role: String, text: String)]
    ) async {
        var options = stateLock.withLock { sessionOptions }
        // 最多一次定向恢复。失败不再串联剥离图片、思考、温度，也不把失败请求写入历史。
        for attempt in 0...1 {
            guard !Task.isCancelled else { return }
            guard let retry = await executeSingleStreamingAttempt(
                utterance: utterance, frame: frame, history: history, options: options, mayRetry: attempt == 0
            ) else { return }
            options = retry
        }
    }

    private func executeSingleStreamingAttempt(
        utterance: String,
        frame: RealtimeVisualFrame?,
        history: [(role: String, text: String)],
        options: RequestOptions,
        mayRetry: Bool
    ) async -> RequestOptions? {
        do {
            let request = try Self.buildStreamingRequest(
                config: config,
                utterance: utterance,
                visualFrame: frame,
                history: history,
                allowImage: options.allowImage,
                allowThinkingDisable: options.allowThinkingHint,
                allowTemperature: options.allowTemperature,
                compactContext: options.compactContext
            )

            func reject(status: Int, body: String, beganOutput: Bool = false) -> RequestOptions? {
                guard !Task.isCancelled else { return nil }
                if mayRetry, !beganOutput, [0, 400, 413, 415, 422].contains(status) {
                    let issue = InputIssue.classify(status: status, body: body)
                    var retry = options
                    switch issue {
                    case .length, .history, .unspecified:
                        // Kimi 多轮若只有 400 状态而无详情，仅在确有历史时尝试新会话的消息结构。
                        let bareKimi400 = issue == .unspecified && status == 400 &&
                            Self.isKimiCodeFlash(baseURL: config.baseURL, model: config.model)
                        if !options.compactContext && (issue == .length || (!history.isEmpty && (issue == .history || bareKimi400))) {
                            retry.compactContext = true
                            return retry
                        }
                    case .temperature, .thinking:
                        // 只有请求里确实存在被拒参数，重试才会改变请求。
                        let root = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                        let params = root?["generationConfig"] as? [String: Any] ?? root ?? [:]
                        if issue == .temperature, params["temperature"] != nil {
                            retry.allowTemperature = false
                            return retry
                        }
                        if issue == .thinking, ["thinking", "thinkingConfig", "reasoning_effort", "enable_thinking"]
                            .contains(where: { params[$0] != nil }) {
                            retry.allowThinkingHint = false
                            return retry
                        }
                    case .unsupportedVision:
                        if options.allowImage, frame?.jpegData.isEmpty == false, config.protocolKind != .deepseek {
                            retry.allowImage = false
                            return retry
                        }
                    case .image, .other:
                        break
                    }
                }
                let formatted = status == 0
                    ? "模型流返回错误（\(InputIssue.classify(status: status, body: body).rawValue)）"
                    : Self.formatHTTPError(statusCode: status, model: config.model, rawBody: body)
                continuation.yield(.error(formatted, isFatal: false))
                continuation.yield(.stateChanged(.listening))
                return nil
            }

            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let body = await readBoundedBodyText(from: bytes, maxBytes: 4096)
                return reject(status: http.statusCode, body: body)
            }

            var parser = RealtimeNDJSONActionParser()
            var speechChunker = StreamingSpeechChunker(firstMinChars: 8, firstMaxChars: 18)
            var fullAssistantRaw = ""
            var nonSSELines: [String] = []
            var sawSSEDataLine = false
            var emittedSpoken = false
            var emittedActionCount = 0
            var sawBraceInStream = false
            var sawFenceInStream = false
            var collectedSpokenPieces: [String] = []

            func enqueueSpeechPiece(_ piece: String, isFinalTranscript: Bool) {
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                emittedSpoken = true
                continuation.yield(.assistantTranscript(text: trimmed, isFinal: isFinalTranscript))
                if config.enableVoicePlayback {
                    dispatchVoicePlayback(trimmed)
                }
            }

            func emitParsedItems(_ items: [RealtimeParsedStreamItem]) {
                for item in items {
                    if let action = item.action {
                        emittedActionCount += 1
                        continuation.yield(.actionCommitted(callID: action.commandID, action: action))
                    }
                    if let speak = item.spokenText, !speak.isEmpty {
                        collectedSpokenPieces.append(speak)
                        // 对长播报句也做 8 字首片抢跑切分，首片即刻出声
                        var localChunker = StreamingSpeechChunker(firstMinChars: 8, firstMaxChars: 18)
                        let pieces = localChunker.feed(speak)
                        for p in pieces {
                            enqueueSpeechPiece(p, isFinalTranscript: false)
                        }
                        if let tail = localChunker.flush() {
                            enqueueSpeechPiece(tail, isFinalTranscript: true)
                        }
                    }
                }
            }

            for try await rawLine in bytes.lines {
                if Task.isCancelled { return nil }
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                if line.hasPrefix("data:") {
                    sawSSEDataLine = true
                    let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if let status = Self.embeddedErrorStatus(in: payload) {
                        return reject(status: status, body: payload, beganOutput: !fullAssistantRaw.isEmpty)
                    }
                    guard let delta = Self.extractTextDelta(fromSSEData: payload, protocolKind: config.protocolKind) else {
                        continue
                    }
                    fullAssistantRaw.append(delta)
                    if delta.contains("{") { sawBraceInStream = true }
                    if delta.contains("```") { sawFenceInStream = true }
                    emitParsedItems(parser.feed(delta))

                    // 若模型直接输出纯口语且尚未出现 JSON 对象或代码围栏，按 8 字首片抢跑实时送播！
                    if !sawBraceInStream && !sawFenceInStream {
                        let readyPieces = speechChunker.feed(delta)
                        for piece in readyPieces {
                            enqueueSpeechPiece(piece, isFinalTranscript: false)
                        }
                    }
                } else {
                    nonSSELines.append(line)
                }
            }

            if Task.isCancelled { return nil }

            // 兼容某些中转忽略 stream:true 直接返回单包 JSON（无 data: 前缀）
            if !sawSSEDataLine && !nonSSELines.isEmpty {
                let rawBody = nonSSELines.joined(separator: "\n")
                if let status = Self.embeddedErrorStatus(in: rawBody) {
                    return reject(status: status, body: rawBody)
                }
                if let extracted = Self.extractNonStreamingText(from: rawBody, protocolKind: config.protocolKind) {
                    fullAssistantRaw = extracted
                    emitParsedItems(parser.feed(extracted))
                } else if !Self.isProviderEnvelope(rawBody) {
                    fullAssistantRaw = rawBody
                    emitParsedItems(parser.feed(rawBody))
                }
            }

            // 流结束时尽力冲刷尾部截断 JSON 与剩余口语尾巴
            emitParsedItems(parser.finish())
            if !sawBraceInStream && !sawFenceInStream, let tail = speechChunker.flush() {
                enqueueSpeechPiece(tail, isFinalTranscript: true)
            }

            let cleaned = fullAssistantRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                continuation.yield(.error("模型未返回有效内容，请重试。", isFatal: false))
                continuation.yield(.stateChanged(.listening))
                return nil
            }
            let humanReplyText: String = {
                if !collectedSpokenPieces.isEmpty {
                    return collectedSpokenPieces.joined(separator: " ")
                }
                return RealtimeFallbackActionSynthesizer.extractHumanText(from: cleaned)
            }()

            // 场景 A / 场景 B 零死角智能兜底：若模型忘了包 JSON 工具，绝不让用户“说了没反应”，支持多步复合动作按序发射且绝不把原始 JSON 写上画布
            if emittedActionCount == 0 {
                let fallback = RealtimeFallbackActionSynthesizer.synthesize(
                    utterance: utterance,
                    assistantText: humanReplyText,
                    includeCoursewareTools: config.includeCoursewareTools,
                    alreadySpoken: emittedSpoken
                )
                for fallbackAction in fallback.actions {
                    emittedActionCount += 1
                    continuation.yield(.actionCommitted(callID: fallbackAction.commandID, action: fallbackAction))
                }
                if config.enableVoicePlayback, !emittedSpoken, let speak = fallback.spokenText, !speak.isEmpty {
                    enqueueSpeechPiece(speak, isFinalTranscript: true)
                } else if !emittedSpoken, let speak = fallback.spokenText, !speak.isEmpty {
                    emittedSpoken = true
                    continuation.yield(.assistantTranscript(text: speak, isFinal: true))
                }
            }

            if emittedActionCount == 0 && !emittedSpoken {
                if !humanReplyText.isEmpty {
                    if config.enableVoicePlayback {
                        enqueueSpeechPiece(String(humanReplyText.prefix(120)), isFinalTranscript: true)
                    } else {
                        continuation.yield(.assistantTranscript(text: String(humanReplyText.prefix(120)), isFinal: true))
                    }
                } else {
                    continuation.yield(.assistantTranscript(text: "模型未返回可执行动作，请再试一次。", isFinal: true))
                }
            }

            let nextHistory = RealtimePromptContext.history(history + [("user", utterance), ("assistant", cleaned)])
            stateLock.withLock {
                guard !Task.isCancelled else { return }
                self.history = nextHistory
                self.sessionOptions = options
            }
            guard !Task.isCancelled else { return nil }
            continuation.yield(.stateChanged(.listening))
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            if !Task.isCancelled {
                continuation.yield(.error("流式协同请求失败：\(error.localizedDescription)", isFatal: false))
                continuation.yield(.stateChanged(.listening))
            }
            return nil
        }
    }

    /// 取消全部在途语音合成与排播任务，保证 Barge-In 毫秒级打断且无过期音频泄漏。
    private func cancelAllTTSTasksLocked() {
        ttsGeneration += 1
        let shouldCancelLocal = activeLocalTTSCount > 0
        for cancel in activeTTSCancellers {
            cancel()
        }
        activeTTSCancellers.removeAll(keepingCapacity: false)
        lastOrderedTTSPlaybackTask?.cancel()
        lastOrderedTTSPlaybackTask = nil
        if shouldCancelLocal {
            localTTSEngine.cancelCurrentSynthesis()
        }
    }

    /// 构造本次会话可用于云端神经 TTS 的凭据列表（严格在 `config.allowPaidCloudTTS == true` 时生效）。
    private func effectiveCloudTTSCredentials() -> [NeuralTTSCredential] {
        guard config.allowPaidCloudTTS else { return [] }
        var creds = config.cloudTTSCredentials
        let activeProvider: NeuralTTSProviderKind?
        switch config.protocolKind {
        case .google:
            activeProvider = .gemini
        case .openai, .responses:
            activeProvider = NeuralTTSCredential.isTTSCapableOpenAIEndpoint(baseURL: config.baseURL) ? .openAI : nil
        case .deepseek:
            activeProvider = .deepSeek
        default:
            activeProvider = nil
        }
        if let activeProvider {
            let alreadyPresent = creds.contains {
                $0.provider == activeProvider
                    && UnifiedAIServiceStore.canonicalBaseURL($0.baseURL, provider: config.protocolKind)
                    == UnifiedAIServiceStore.canonicalBaseURL(config.baseURL, provider: config.protocolKind)
            }
            if !alreadyPresent {
                let candidate = NeuralTTSCredential(
                    profileID: config.profileID,
                    profileName: activeProvider.displayName,
                    provider: activeProvider,
                    baseURL: config.baseURL.isEmpty ? config.protocolKind.defaultBaseURL : config.baseURL,
                    apiKey: config.apiKey,
                    authMode: config.authMode
                )
                if candidate.isUsable {
                    creds.insert(candidate, at: 0)
                }
            }
        }
        return creds
    }

    /// 分层语音播报调度：
    /// - 优先检查本地 NeuTTS Mini 1（当用户启用且模型已就绪时），直接以 24kHz `.audioOutputPCM` 流式吐音，零网络零扣费；
    /// - 本地未就绪或用户显式指定云端且开启 `allowPaidCloudTTS == true` 时，走云端神经 TTS（并发预合成 + FIFO 顺序吐出）；
    /// - 兜底自动无缝回退端侧系统增强人声（`.speakFallbackText`），绝不静音卡死。
    private func dispatchVoicePlayback(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let voiceSelection = config.ttsVoiceSelection ?? config.voiceName
        let parsedSelection = NeuralTTSVoiceSelection.parse(voiceSelection)
        let credentials = effectiveCloudTTSCredentials()
        let allowPaid = config.allowPaidCloudTTS
        let preferLocalNeuTTS = config.preferLocalNeuTTS
        let preferredNeuTTSVoiceID = config.preferredNeuTTSVoiceID ?? LocalTTSVoicePreset.defaultVoiceID
        let allowSystemFallback = config.fallbackToSystemVoiceWhenLocalTTSMissing
        let mayUseLocalNeuTTS = !parsedSelection.isExplicitlyLocalSystem
            && (parsedSelection.isExplicitlyLocalNeuTTS || preferLocalNeuTTS)

        // 若明确不用本地 NeuTTS（显式选 system:* 或关闭 preferLocalNeuTTS）且未开启付费云端，走零等待系统语音快速路径；
        // 注意：allowSystemFallback 仅控制 NeuTTS 缺失时的临时回退，不得拦截用户主动选用系统人声。
        if !mayUseLocalNeuTTS && !allowPaid {
            let (previousPlayback, generation) = stateLock.withLock { (self.lastOrderedTTSPlaybackTask, self.ttsGeneration) }
            if previousPlayback == nil {
                continuation.yield(.speakFallbackText(trimmed))
                return
            }
            let localOrderTask = Task { [weak self] in
                if let previousPlayback {
                    _ = await previousPlayback.value
                }
                guard !Task.isCancelled, let self else { return }
                let stillCurrent = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
                guard stillCurrent else { return }
                self.continuation.yield(.speakFallbackText(trimmed))
            }
            stateLock.withLock {
                self.lastOrderedTTSPlaybackTask = localOrderTask
                self.activeTTSCancellers.append { localOrderTask.cancel() }
            }
            return
        }

        // 本地 NeuTTS 优先 / 云端协同流式排播管线（保持严格 FIFO 顺序与 Barge-In 瞬时取消）
        let (previousPlayback, generation) = stateLock.withLock { (self.lastOrderedTTSPlaybackTask, self.ttsGeneration) }
        let capturedClient = ttsClient
        let capturedLocalEngine = localTTSEngine

        let orderedTask = Task { [weak self] in
            if let previousPlayback {
                _ = await previousPlayback.value
            }
            guard !Task.isCancelled, let self else { return }
            let stillCurrent = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
            guard stillCurrent else { return }

            let isLocalNeuTTSReady: Bool = mayUseLocalNeuTTS ? await capturedLocalEngine.isAvailable : false
            guard !Task.isCancelled else { return }

            let planned = NeuralTTSClient.planRoute(
                rawVoiceName: voiceSelection,
                allowPaidCloudTTS: allowPaid,
                credentials: credentials,
                healthTracker: capturedClient.healthTracker,
                isLocalNeuTTSReady: isLocalNeuTTSReady,
                preferLocalNeuTTS: preferLocalNeuTTS,
                preferredNeuTTSVoiceID: preferredNeuTTSVoiceID,
                fallbackToSystemVoiceWhenModelMissing: allowSystemFallback
            )

            for candidate in planned {
                guard !Task.isCancelled else { return }
                let stillValid = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
                guard stillValid else { return }

                switch candidate.provider {
                case .neuTTSLocal:
                    final class EmittedCounter: @unchecked Sendable {
                        private let lock = NSLock()
                        var bytes = 0
                        func add(_ n: Int) { lock.lock(); bytes += n; lock.unlock() }
                        var total: Int { lock.lock(); defer { lock.unlock() }; return bytes }
                    }
                    let emitted = EmittedCounter()
                    self.stateLock.withLock { self.activeLocalTTSCount += 1 }
                    defer {
                        self.stateLock.withLock {
                            self.activeLocalTTSCount = max(0, self.activeLocalTTSCount - 1)
                        }
                    }
                    do {
                        try await capturedLocalEngine.synthesizeStream(
                            text: trimmed,
                            voiceID: candidate.voiceID,
                            language: "zh",
                            speechRate: 1.0,
                            onWordMark: nil
                        ) { [weak self] chunk in
                            guard !Task.isCancelled, let self else { return }
                            let valid = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
                            guard valid, !chunk.pcm16Data.isEmpty else { return }
                            emitted.add(chunk.pcm16Data.count)
                            self.continuation.yield(.audioOutputPCM(chunk.pcm16Data, sampleRate: chunk.sampleRate))
                        }
                        if emitted.total > 0 {
                            return
                        }
                    } catch is CancellationError {
                        return
                    } catch let voiceError as LocalVoiceError where voiceError == .cancelled {
                        return
                    } catch {
                        // 本地引擎单次合成异常：若本句尚未出声，则顺延尝试下一个路由候选（云端或系统兜底）
                        if emitted.total > 0 {
                            return
                        }
                    }

                case .gemini, .openAI, .deepSeek:
                    guard allowPaid else { continue }
                    let result = await capturedClient.synthesizeCloudPCMIfAllowed(
                        text: trimmed,
                        rawVoiceName: voiceSelection,
                        allowPaidCloudTTS: allowPaid,
                        credentials: credentials
                    ) { [weak self] chunk, sampleRate in
                        guard !Task.isCancelled, let self else { return }
                        let valid = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
                        guard valid else { return }
                        self.continuation.yield(.audioOutputPCM(chunk, sampleRate: sampleRate))
                    }
                    if result != nil {
                        return
                    }

                case .systemLocal:
                    let valid = self.stateLock.withLock { self.ttsGeneration == generation && self.isConnected }
                    guard valid else { return }
                    self.continuation.yield(.speakFallbackText(trimmed))
                    return
                }
            }
        }

        stateLock.withLock {
            self.lastOrderedTTSPlaybackTask = orderedTask
            self.activeTTSCancellers.append { orderedTask.cancel() }
            if self.activeTTSCancellers.count > 48 {
                self.activeTTSCancellers.removeFirst(self.activeTTSCancellers.count - 48)
            }
        }
    }

    private func readBoundedBodyText(from bytes: URLSession.AsyncBytes, maxBytes: Int) async -> String {
        var collected = Data()
        collected.reserveCapacity(min(maxBytes, 1024))
        do {
            for try await byte in bytes {
                collected.append(byte)
                if collected.count >= maxBytes { break }
            }
        } catch {
            // 读取错误体失败时返回已收集到的片段即可
        }
        return String(decoding: collected, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 若只有思考块或空的 choices，不要将整个服务端响应注入下轮历史。
    private static func isProviderEnvelope(_ body: String) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return false }
        return root["choices"] != nil || root["candidates"] != nil || root["type"] as? String == "message"
    }

    /// 中转可能先返回 200，再用 SSE 或普通 JSON 报错。不可把错误体当作模型回复触发本地工具。
    private static func embeddedErrorStatus(in payload: String) -> Int? {
        guard payload.contains(#""error""#),
              let root = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let error = root["error"], !(error is NSNull) else { return nil }
        let fields = error as? [String: Any]
        for value in [fields?["status"], fields?["code"], root["status"], root["code"]] {
            if let number = value as? Int ?? (value as? String).flatMap(Int.init),
               (400...599).contains(number) { return number }
        }
        return 0
    }

    private static func extractErrorDetail(from rawBody: String) -> String {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let data = trimmed.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = root["error"] as? [String: Any] {
                if let msg = err["message"] as? String, !msg.isEmpty {
                    return String(msg.prefix(160))
                }
                if let status = err["status"] as? String, !status.isEmpty {
                    return String(status.prefix(120))
                }
            }
            if let errStr = root["error"] as? String, !errStr.isEmpty {
                return String(errStr.prefix(160))
            }
            if let msg = root["message"] as? String, !msg.isEmpty {
                return String(msg.prefix(160))
            }
            if let detail = root["detail"] as? String, !detail.isEmpty {
                return String(detail.prefix(160))
            }
        }
        return String(trimmed.prefix(140))
    }

    private static func extractTextFromSingleJSONObject(_ json: [String: Any], protocolKind: AIProtocolKind) -> String? {
        switch protocolKind {
        case .google:
            if let candidates = json["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                let text = parts.compactMap { part -> String? in
                    if (part["thought"] as? Bool) == true { return nil }
                    return part["text"] as? String
                }.joined()
                return text.isEmpty ? nil : text
            }
            return nil
        case .anthropic:
            if let content = json["content"] as? [[String: Any]] {
                let text = content.compactMap { $0["text"] as? String }.joined()
                return text.isEmpty ? nil : text
            }
            return nil
        default:
            if let choices = json["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let content = message["content"] as? String,
               !content.isEmpty {
                return content
            }
            return nil
        }
    }

    private static func resolveGoogleStreamEndpoint(baseURL: String, model: String) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = base.isEmpty ? AIProtocolKind.google.defaultBaseURL : base
        var trimmed = resolvedBase
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if let comps = URLComponents(string: trimmed), comps.path.isEmpty || comps.path == "/" {
            trimmed += "/v1beta"
        }
        let modelSegment = model.hasPrefix("models/") ? model : "models/\(model)"
        guard let endpoint = URL(string: "\(trimmed)/\(modelSegment):streamGenerateContent?alt=sse") else {
            throw AIVisionClientError.invalidBaseURL(resolvedBase)
        }
        return endpoint
    }

    private static func resolveEndpoint(
        baseURL: String,
        defaultBase: String,
        suffix: String,
        overridePath: String?
    ) throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = defaultBase }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if let override = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            let normalized = override.hasPrefix("/") ? override : "/\(override)"
            guard let url = URL(string: trimmed + normalized) else {
                throw AIVisionClientError.invalidBaseURL(trimmed)
            }
            return url
        }
        if trimmed.lowercased().hasSuffix(suffix.lowercased()) {
            guard let url = URL(string: trimmed) else {
                throw AIVisionClientError.invalidBaseURL(trimmed)
            }
            return url
        }
        guard let url = URL(string: trimmed + suffix) else {
            throw AIVisionClientError.invalidBaseURL(trimmed)
        }
        return url
    }

    private static func applyAuth(config: RealtimeSessionConfig, to request: inout URLRequest) {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        switch config.authMode {
        case .none:
            break
        case .azure:
            request.setValue(key, forHTTPHeaderField: "api-key")
        case .raw:
            request.setValue(key, forHTTPHeaderField: "Authorization")
        case .bearer:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .auto:
            switch config.protocolKind {
            case .anthropic:
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .google:
                request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            default:
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
    }
}

// MARK: - DeepSeek 官方语音工具客户端（ASR 16kHz WAV + 流式 24kHz PCM16 TTS，失败自动回退端侧引擎）

public enum DeepSeekSpeechClient {
    public enum SpeechError: Error, LocalizedError, Sendable {
        case invalidEndpoint(String)
        case httpStatus(Int)
        case emptyTranscript

        public var errorDescription: String? {
            switch self {
            case .invalidEndpoint(let url): return "无效的语音服务地址：\(url)"
            case .httpStatus(let code): return "语音接口返回 HTTP \(code)"
            case .emptyTranscript: return "未识别到有效语音内容"
            }
        }
    }

    /// 规范化 DeepSeek 语音工具端点（例如 `https://api.deepseek.com` → `https://api.deepseek.com/v1/tools/asr`）。
    public static func resolveToolsEndpoint(baseURL: String, toolPath: String) throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = AIProtocolKind.deepseek.defaultBaseURL }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.lowercased().hasSuffix("/v1") {
            trimmed = String(trimmed.dropLast(3))
        }
        let normalizedPath = toolPath.hasPrefix("/") ? toolPath : "/\(toolPath)"
        guard let url = URL(string: trimmed + normalizedPath) else {
            throw SpeechError.invalidEndpoint(trimmed + normalizedPath)
        }
        return url
    }

    /// 构造 DeepSeek 官方 16kHz mono WAV 语音转写请求（`POST /v1/tools/asr`）。
    public static func buildASRRequest(
        baseURL: String,
        apiKey: String,
        authMode: AIAuthMode = .auto,
        wavData: Data
    ) throws -> URLRequest {
        let url = try resolveToolsEndpoint(baseURL: baseURL, toolPath: "/v1/tools/asr")
        let boundary = "InkBridgeBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        applyAuthHeader(apiKey: apiKey, authMode: authMode, to: &request)

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"utterance.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    /// 构造 DeepSeek 官方 24kHz PCM16 流式 TTS 请求（`POST /v1/tools/tts`）。
    public static func buildTTSRequest(
        baseURL: String,
        apiKey: String,
        authMode: AIAuthMode = .auto,
        text: String,
        voiceID: String = "stella"
    ) throws -> URLRequest {
        let url = try resolveToolsEndpoint(baseURL: baseURL, toolPath: "/v1/tools/tts")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuthHeader(apiKey: apiKey, authMode: authMode, to: &request)

        let effectiveVoice = (voiceID == "tide" || voiceID == "stella") ? voiceID : "stella"
        let payload: [String: Any] = [
            "text": text,
            "voice_id": effectiveVoice,
            "format": "pcm",
            "filter_markdown": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return request
    }

    /// 上传 16kHz mono WAV 句段至 DeepSeek ASR 并返回转写文本。
    public static func transcribeWAV(
        baseURL: String,
        apiKey: String,
        authMode: AIAuthMode = .auto,
        wavData: Data,
        session: URLSession = .shared
    ) async throws -> String {
        let request = try buildASRRequest(baseURL: baseURL, apiKey: apiKey, authMode: authMode, wavData: wavData)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SpeechError.httpStatus(http.statusCode)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw SpeechError.emptyTranscript
        }
        return text
    }

    /// 流式拉取 DeepSeek 24kHz PCM16 语音，自动保证 2 字节偶对齐并分块回调直灌播放器。
    public static func streamTTSPCM24k(
        baseURL: String,
        apiKey: String,
        authMode: AIAuthMode = .auto,
        text: String,
        voiceID: String = "stella",
        session: URLSession = .shared,
        onPCMChunk: @Sendable (Data) -> Void
    ) async throws {
        let request = try buildTTSRequest(
            baseURL: baseURL,
            apiKey: apiKey,
            authMode: authMode,
            text: text,
            voiceID: voiceID
        )
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SpeechError.httpStatus(http.statusCode)
        }

        var aligner = PCM16EvenByteAligner()
        var pending = Data()
        pending.reserveCapacity(4096)
        // 每块 ~2400 字节（50ms @ 24kHz mono Int16）立刻调度，兼顾首音极快与零卡顿
        let emitThreshold = 2400

        for try await byte in bytes {
            if Task.isCancelled { return }
            pending.append(byte)
            if pending.count >= emitThreshold {
                let aligned = aligner.append(pending)
                pending.removeAll(keepingCapacity: true)
                if !aligned.isEmpty {
                    onPCMChunk(aligned)
                }
            }
        }
        if !Task.isCancelled && !pending.isEmpty {
            let aligned = aligner.append(pending)
            if !aligned.isEmpty {
                onPCMChunk(aligned)
            }
        }
    }

    private static func applyAuthHeader(apiKey: String, authMode: AIAuthMode, to request: inout URLRequest) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        switch authMode {
        case .none: break
        case .azure: request.setValue(key, forHTTPHeaderField: "api-key")
        case .raw: request.setValue(key, forHTTPHeaderField: "Authorization")
        case .auto, .bearer: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }
}
