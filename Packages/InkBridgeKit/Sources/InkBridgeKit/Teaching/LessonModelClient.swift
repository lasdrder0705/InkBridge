import Foundation

// MARK: - 讲题模型传输错误与事件契约（规范第 06 节）

public enum LessonModelClientError: Error, Equatable, Sendable, LocalizedError {
    case missingAPIKey
    case invalidEndpointURL(String)
    case insecureSchemeRejected(String)
    case crossHostRedirectBlocked(from: String, to: String)
    case emptyModelName
    case unsupportedProtocol(AIProtocolKind)
    case visionRequiredButUnsupported(model: String)
    case originalPhotoUnavailable
    case httpError(statusCode: Int, redactedMessage: String)
    case transportFailure(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "尚未配置该讲题服务的 API Key，请先在 AI 设置中填写。"
        case .invalidEndpointURL(let raw):
            return "讲题接口地址无效：\(raw)"
        case .insecureSchemeRejected(let host):
            return "出于安全限制，非本机地址「\(host)」必须使用 HTTPS/WSS 加密连接。"
        case .crossHostRedirectBlocked(let from, let to):
            return "已拦截跨主机重定向（\(from) → \(to)），防止凭据泄漏。"
        case .emptyModelName:
            return "讲题模型名称不能为空。"
        case .unsupportedProtocol(let kind):
            return "协议「\(kind.displayName)」暂不支持实时讲题流式通道。"
        case .visionRequiredButUnsupported(let model):
            return "当前讲题模型「\(model)」无法接收图片，请在 AI 设置中选择支持识图的讲题模型。"
        case .originalPhotoUnavailable:
            return "当前没有可发送的原题图片，请重新选择照片。"
        case .httpError(let status, let msg):
            return "讲题服务返回错误（HTTP \(status)）：\(msg)"
        case .transportFailure(let msg):
            return "网络通信失败：\(msg)"
        case .cancelled:
            return "本轮讲题请求已取消。"
        }
    }
}

/// 单次 `toolCall` 续流往返记录（用于多轮工具回执循环，解决 `.toolCall` 模式下模型调用首步即停的问题）。
public struct LessonToolCallExchange: Codable, Hashable, Sendable {
    public var callID: String
    public var name: String
    public var argumentsJSON: String
    public var receiptJSON: String

    public init(callID: String, name: String, argumentsJSON: String, receiptJSON: String) {
        self.callID = callID
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.receiptJSON = receiptJSON
    }
}

/// 讲题模型单轮请求载荷（支持双图附件如「手写图 + HTML 截图」或单张合成图）。
public struct LessonModelRequest: Sendable {
    public var identity: LessonSessionIdentity
    public var endpoint: LessonEndpointConfig
    public var apiKey: String
    public var systemPrompt: String
    public var contextPayload: LessonContextPayload
    public var attachments: [LessonImageAttachment]
    public var requiresVision: Bool
    /// 拍题原图是输入的一部分，不能因模型能力、附件上限或纠错改为纯文本。
    public var requiresOriginalPhoto: Bool
    /// 备图响应不参与语音播放，允许只返回图元和题干。
    var isPhotoPreparation = false
    public var conversationHistory: [(role: String, content: String)]
    public var toolCallHistory: [LessonToolCallExchange]
    public var repairMessage: String?
    public var gradeLevel: LessonGradeLevel

    public init(
        identity: LessonSessionIdentity,
        endpoint: LessonEndpointConfig,
        apiKey: String,
        systemPrompt: String? = nil,
        contextPayload: LessonContextPayload,
        attachments: [LessonImageAttachment] = [],
        requiresVision: Bool = false,
        requiresOriginalPhoto: Bool = false,
        conversationHistory: [(role: String, content: String)] = [],
        toolCallHistory: [LessonToolCallExchange] = [],
        repairMessage: String? = nil,
        gradeLevel: LessonGradeLevel = .auto
    ) {
        self.identity = identity
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.gradeLevel = gradeLevel
        self.systemPrompt = systemPrompt ?? LessonPrompts.buildSystemPrompt(
            outputProtocol: endpoint.resolvedOutputProtocol,
            capabilities: endpoint.capabilities,
            teachingStyle: endpoint.teachingStyle,
            includePartialCompletion: !contextPayload.partialInk.isEmpty,
            gradeLevel: gradeLevel,
            problemText: contextPayload.material,
            question: contextPayload.question
        )
        self.contextPayload = contextPayload
        self.attachments = attachments
        self.requiresVision = requiresVision || requiresOriginalPhoto
        self.requiresOriginalPhoto = requiresOriginalPhoto
        self.conversationHistory = conversationHistory
        self.toolCallHistory = toolCallHistory
        self.repairMessage = repairMessage
    }
}

/// 讲题模型传输层统一输出事件（源头绑定 `identity`，不直接修改笔记或状态）。
public enum LessonTransportEvent: Equatable, Sendable {
    case accepted(identity: LessonSessionIdentity, baseRevision: Int)
    /// 实时流式口语文本增量（整行 JSON 尚未闭合时即逐字吐出剥离 `[#a1]` 后的干净口播草稿，把首字等待压到最低）。
    case streamingSpeechDelta(identity: LessonSessionIdentity, index: Int, partialSay: String)
    case speechPreview(identity: LessonSessionIdentity, index: Int, say: String)
    case stepValidated(identity: LessonSessionIdentity, index: Int, step: LessonStep)
    case stepRejected(identity: LessonSessionIdentity, index: Int, rejection: LessonStepRejection)
    case completed(identity: LessonSessionIdentity, totalSteps: Int)
}

/// 可注入的模型传输协议（便于单测重放与未来切换服务商）。
public protocol LessonModelTransport: Sendable {
    func streamTurn(_ request: LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error>
    func cancelTurn(turnID: UUID) async
    func preconnect(endpoint: LessonEndpointConfig) async
}

public extension LessonModelTransport {
    func preconnect(endpoint: LessonEndpointConfig) async {}
}

// MARK: - 网络安全守卫：HTTPS/WSS 强制校验、跨主机重定向拦截、零密钥日志脱敏

public enum LessonURLSecurityGuard {
    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]" {
            return true
        }
        if lower.hasPrefix("127.") && lower.split(separator: ".").count == 4 {
            return true
        }
        return false
    }

    /// 校验目标 URL 必须使用 `https`/`wss`（仅本机回环地址豁免 `http`/`ws`）。
    public static func validateSecureEndpoint(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw LessonModelClientError.invalidEndpointURL(url.absoluteString)
        }
        let isSecure = (scheme == "https" || scheme == "wss")
        let isLocalPlain = (scheme == "http" || scheme == "ws") && isLoopbackHost(host)
        guard isSecure || isLocalPlain else {
            throw LessonModelClientError.insecureSchemeRejected(host)
        }
    }

    /// 判断重定向是否跨主机或降级协议（禁止将认证凭据泄漏到第三方主机）。
    public static func isRedirectAllowed(from original: URL, to destination: URL) -> Bool {
        guard let origHost = original.host?.lowercased(),
              let destHost = destination.host?.lowercased(),
              let origScheme = original.scheme?.lowercased(),
              let destScheme = destination.scheme?.lowercased() else {
            return false
        }
        guard origHost == destHost else { return false }
        guard original.port == destination.port else { return false }
        // 禁止从 https 降级到 http
        if origScheme == "https" && destScheme != "https" { return false }
        return true
    }

    /// 生成零密钥、零提示词、零图像载荷的安全诊断摘要（规范第 6.4 节）。
    public static func redactedSummary(for request: URLRequest, apiKey: String) -> String {
        let host = request.url?.host ?? "unknown-host"
        let path = request.url?.path ?? "/"
        let method = request.httpMethod ?? "POST"
        let bodyBytes = request.httpBody?.count ?? 0
        var summary = "\(method) \(host)\(path) (body=\(bodyBytes)B)"
        if !apiKey.isEmpty {
            summary = summary.replacingOccurrences(of: apiKey, with: "[REDACTED]")
        }
        return summary
    }

    /// 清洗 HTTP 错误文本，确保不回显任何 API Key 或过长原始内容。
    public static func redactErrorSnippet(_ raw: String, apiKey: String) -> String {
        var text = String(raw.prefix(240))
        if !apiKey.isEmpty {
            text = text.replacingOccurrences(of: apiKey, with: "[REDACTED]")
        }
        // 脱敏常见的 Bearer / sk- / AIza 令牌模式
        text = text.replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9._-]+"#, with: "Bearer [REDACTED]", options: .regularExpression)
        text = text.replacingOccurrences(of: #"sk-[A-Za-z0-9_-]{8,}"#, with: "[REDACTED]", options: .regularExpression)
        text = text.replacingOccurrences(of: #"AIza[0-9A-Za-z_-]{12,}"#, with: "[REDACTED]", options: .regularExpression)
        return text
    }
}

/// 拦截跨主机重定向的 `URLSessionTaskDelegate`（防止重定向携带认证头至未知主机）。
public final class LessonRedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url,
              let targetURL = request.url,
              LessonURLSecurityGuard.isRedirectAllowed(from: originalURL, to: targetURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

// MARK: - 多协议 SSE / 整段响应统一解包器

public enum LessonSSEChunkOutput: Equatable, Sendable {
    case textDelta(String)
    case toolCallFragment(callID: String, name: String?, argumentsDelta: String)
    case toolCallCompleted(callID: String, fallbackName: String?)
    case done
}

/// 解析 OpenAI Chat / OpenAI Responses / Gemini / Anthropic 四大协议的 SSE 数据行与非流式整包响应。
public struct LessonSSELineParser: Sendable {
    private let protocolKind: AIProtocolKind
    private var openAIToolCallIDsByIndex: [Int: String] = [:]
    private var openAIToolCallNamesByID: [String: String] = [:]
    private var openAIActiveCallIDs: [String] = []
    private var anthropicBlockCallIDByIndex: [Int: String] = [:]
    private var anthropicBlockNameByIndex: [Int: String] = [:]
    private var responsesItemCallID: [String: String] = [:]
    private var responsesItemName: [String: String] = [:]

    public init(protocolKind: AIProtocolKind) {
        self.protocolKind = protocolKind
    }

    /// 解析单条 SSE `data:` 载荷（已去除 `data:` 前缀）。
    public mutating func parseSSEPayload(_ payload: String) -> [LessonSSEChunkOutput] {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed == "[DONE]" {
            return flushOpenAIToolCalls() + [.done]
        }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        switch protocolKind {
        case .openai, .deepseek, .alibaba, .mistral, .ollama:
            return parseOpenAIChatJSON(json)
        case .responses:
            return parseOpenAIResponsesJSON(json)
        case .google:
            return parseGeminiJSON(json)
        case .anthropic:
            return parseAnthropicJSON(json)
        case .cohere, .bedrock:
            return []
        }
    }

    /// 在流结束（EOF）时冲刷尚未收到 `[DONE]` 或 `finish_reason` 的挂起工具调用。
    public mutating func flushPendingAtEOF() -> [LessonSSEChunkOutput] {
        var out = flushOpenAIToolCalls()
        if !anthropicBlockCallIDByIndex.isEmpty {
            for (idx, callID) in anthropicBlockCallIDByIndex.sorted(by: { $0.key < $1.key }) {
                let name = anthropicBlockNameByIndex.removeValue(forKey: idx)
                out.append(.toolCallCompleted(callID: callID, fallbackName: name))
            }
            anthropicBlockCallIDByIndex.removeAll()
        }
        return out
    }

    /// 解析非流式整包 JSON 回退响应。
    public mutating func parseWholeResponseData(_ data: Data) -> [LessonSSEChunkOutput] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        switch protocolKind {
        case .openai, .deepseek, .alibaba, .mistral, .ollama:
            return parseOpenAIChatWhole(json)
        case .responses:
            return parseOpenAIResponsesWhole(json)
        case .google:
            return parseGeminiJSON(json) + [.done]
        case .anthropic:
            return parseAnthropicWhole(json)
        case .cohere, .bedrock:
            return []
        }
    }

    // MARK: OpenAI Chat Completions

    /// 部分多模态兼容接口以文本块数组返回正式内容。禁止把思考或工具块混入画板协议。
    private static func chatText(_ content: Any?) -> String {
        if let text = content as? String { return text }
        guard let parts = content as? [[String: Any]] else { return "" }
        return parts.compactMap { part -> String? in
            guard let type = part["type"] as? String, type == "text" || type == "output_text" else { return nil }
            return part["text"] as? String
        }.joined()
    }

    private mutating func parseOpenAIChatJSON(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else { return [] }
        var out: [LessonSSEChunkOutput] = []

        if let delta = first["delta"] as? [String: Any] {
            // 显式忽略 reasoning_content / thinking，仅提取正式内容
            let content = Self.chatText(delta["content"])
            if !content.isEmpty {
                out.append(.textDelta(content))
            }
            if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                for tc in toolCalls {
                    let idx = (tc["index"] as? Int) ?? 0
                    let callID: String
                    if let explicitID = tc["id"] as? String, !explicitID.isEmpty {
                        callID = explicitID
                        openAIToolCallIDsByIndex[idx] = explicitID
                    } else if let known = openAIToolCallIDsByIndex[idx] {
                        callID = known
                    } else {
                        callID = "openai_tc_\(idx)"
                        openAIToolCallIDsByIndex[idx] = callID
                    }
                    if !openAIActiveCallIDs.contains(callID) {
                        openAIActiveCallIDs.append(callID)
                    }
                    let fn = tc["function"] as? [String: Any]
                    let name = fn?["name"] as? String
                    if let name, !name.isEmpty {
                        openAIToolCallNamesByID[callID] = name
                    }
                    let argDelta = (fn?["arguments"] as? String) ?? ""
                    out.append(.toolCallFragment(callID: callID, name: name, argumentsDelta: argDelta))
                }
            }
        } else if first["message"] is [String: Any] {
            return parseOpenAIChatWhole(json)
        }

        if let finish = first["finish_reason"] as? String, !finish.isEmpty {
            out.append(contentsOf: flushOpenAIToolCalls())
        }
        return out
    }

    private mutating func parseOpenAIChatWhole(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else { return [] }
        var out: [LessonSSEChunkOutput] = []
        let content = Self.chatText(message["content"])
        if !content.isEmpty {
            out.append(.textDelta(content))
        }
        if let toolCalls = message["tool_calls"] as? [[String: Any]] {
            for (idx, tc) in toolCalls.enumerated() {
                let callID = (tc["id"] as? String) ?? "openai_whole_\(idx)"
                let fn = tc["function"] as? [String: Any]
                let name = fn?["name"] as? String
                let args = (fn?["arguments"] as? String) ?? ""
                out.append(.toolCallFragment(callID: callID, name: name, argumentsDelta: args))
                out.append(.toolCallCompleted(callID: callID, fallbackName: name))
            }
        }
        out.append(.done)
        return out
    }

    private mutating func flushOpenAIToolCalls() -> [LessonSSEChunkOutput] {
        guard !openAIActiveCallIDs.isEmpty else { return [] }
        let ids = openAIActiveCallIDs
        openAIActiveCallIDs.removeAll()
        return ids.map { id in
            .toolCallCompleted(callID: id, fallbackName: openAIToolCallNamesByID[id])
        }
    }

    // MARK: OpenAI Responses API

    private mutating func parseOpenAIResponsesJSON(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        let type = (json["type"] as? String) ?? ""
        switch type {
        case "response.output_text.delta":
            if let delta = json["delta"] as? String, !delta.isEmpty {
                return [.textDelta(delta)]
            }
            return []
        case "response.output_item.added":
            if let item = json["item"] as? [String: Any],
               (item["type"] as? String) == "function_call",
               let itemID = item["id"] as? String {
                let callID = (item["call_id"] as? String) ?? itemID
                let name = item["name"] as? String
                responsesItemCallID[itemID] = callID
                if let name { responsesItemName[callID] = name }
                return [.toolCallFragment(callID: callID, name: name, argumentsDelta: "")]
            }
            return []
        case "response.function_call_arguments.delta":
            let itemID = (json["item_id"] as? String) ?? "resp_fc_0"
            let callID = responsesItemCallID[itemID] ?? (json["call_id"] as? String) ?? itemID
            let delta = (json["delta"] as? String) ?? ""
            return [.toolCallFragment(callID: callID, name: responsesItemName[callID], argumentsDelta: delta)]
        case "response.function_call_arguments.done":
            let itemID = (json["item_id"] as? String) ?? "resp_fc_0"
            let callID = responsesItemCallID[itemID] ?? (json["call_id"] as? String) ?? itemID
            let name = (json["name"] as? String) ?? responsesItemName[callID]
            if let fullArgs = json["arguments"] as? String, !fullArgs.isEmpty, responsesItemCallID[itemID] == nil {
                return [
                    .toolCallFragment(callID: callID, name: name, argumentsDelta: fullArgs),
                    .toolCallCompleted(callID: callID, fallbackName: name)
                ]
            }
            return [.toolCallCompleted(callID: callID, fallbackName: name)]
        case "response.completed":
            return [.done]
        default:
            return []
        }
    }

    private mutating func parseOpenAIResponsesWhole(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        var out: [LessonSSEChunkOutput] = []
        if let outputItems = json["output"] as? [[String: Any]] {
            for (idx, item) in outputItems.enumerated() {
                let t = item["type"] as? String
                if t == "function_call" {
                    let callID = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "resp_\(idx)"
                    let name = item["name"] as? String
                    let args = (item["arguments"] as? String) ?? ""
                    out.append(.toolCallFragment(callID: callID, name: name, argumentsDelta: args))
                    out.append(.toolCallCompleted(callID: callID, fallbackName: name))
                } else if t == "message", let content = item["content"] as? [[String: Any]] {
                    for part in content {
                        if let text = part["text"] as? String, !text.isEmpty {
                            out.append(.textDelta(text))
                        }
                    }
                }
            }
        }
        out.append(.done)
        return out
    }

    // MARK: Google Gemini SSE

    private mutating func parseGeminiJSON(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return [] }
        var out: [LessonSSEChunkOutput] = []
        for (idx, part) in parts.enumerated() {
            // 过滤 Gemini 思考块
            if let isThought = part["thought"] as? Bool, isThought { continue }
            if let text = part["text"] as? String, !text.isEmpty {
                out.append(.textDelta(text))
            }
            if let fnCall = part["functionCall"] as? [String: Any],
               let name = fnCall["name"] as? String {
                let callID = (fnCall["id"] as? String) ?? "gemini_fc_\(UUID().uuidString)_\(idx)"
                let argsObj = fnCall["args"] ?? [:]
                if let argData = try? JSONSerialization.data(withJSONObject: argsObj, options: [.withoutEscapingSlashes]),
                   let argStr = String(data: argData, encoding: .utf8) {
                    out.append(.toolCallFragment(callID: callID, name: name, argumentsDelta: argStr))
                    out.append(.toolCallCompleted(callID: callID, fallbackName: name))
                }
            }
        }
        return out
    }

    // MARK: Anthropic Messages SSE

    private mutating func parseAnthropicJSON(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        let type = (json["type"] as? String) ?? ""
        switch type {
        case "content_block_start":
            let idx = (json["index"] as? Int) ?? 0
            if let block = json["content_block"] as? [String: Any],
               (block["type"] as? String) == "tool_use" {
                let callID = (block["id"] as? String) ?? "anth_tool_\(idx)"
                let name = block["name"] as? String
                anthropicBlockCallIDByIndex[idx] = callID
                if let name { anthropicBlockNameByIndex[idx] = name }
                return [.toolCallFragment(callID: callID, name: name, argumentsDelta: "")]
            }
            return []
        case "content_block_delta":
            let idx = (json["index"] as? Int) ?? 0
            guard let delta = json["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String else { return [] }
            if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                return [.textDelta(text)]
            }
            if deltaType == "input_json_delta",
               let partial = delta["partial_json"] as? String,
               let callID = anthropicBlockCallIDByIndex[idx] {
                return [.toolCallFragment(callID: callID, name: anthropicBlockNameByIndex[idx], argumentsDelta: partial)]
            }
            // 显式忽略 thinking_delta / signature_delta
            return []
        case "content_block_stop":
            let idx = (json["index"] as? Int) ?? 0
            if let callID = anthropicBlockCallIDByIndex.removeValue(forKey: idx) {
                let name = anthropicBlockNameByIndex.removeValue(forKey: idx)
                return [.toolCallCompleted(callID: callID, fallbackName: name)]
            }
            return []
        case "message_stop":
            return [.done]
        default:
            return []
        }
    }

    private mutating func parseAnthropicWhole(_ json: [String: Any]) -> [LessonSSEChunkOutput] {
        guard let content = json["content"] as? [[String: Any]] else { return [.done] }
        var out: [LessonSSEChunkOutput] = []
        for (idx, block) in content.enumerated() {
            let blockType = (block["type"] as? String) ?? ""
            if blockType == "text", let text = block["text"] as? String, !text.isEmpty {
                out.append(.textDelta(text))
            } else if blockType == "tool_use", let name = block["name"] as? String {
                let callID = (block["id"] as? String) ?? "anth_whole_\(idx)"
                let input = block["input"] ?? [:]
                if let data = try? JSONSerialization.data(withJSONObject: input, options: [.withoutEscapingSlashes]),
                   let str = String(data: data, encoding: .utf8) {
                    out.append(.toolCallFragment(callID: callID, name: name, argumentsDelta: str))
                    out.append(.toolCallCompleted(callID: callID, fallbackName: name))
                }
            }
        }
        out.append(.done)
        return out
    }
}

// MARK: - 真实网络传输实现（OpenAI Chat/Responses、Gemini、Anthropic 与兼容网关）

public final class HTTPLessonModelTransport: LessonModelTransport, @unchecked Sendable {
    /// 进程内共享的 HTTP/2 Keep-Alive 长连接会话（零磁盘缓存、禁止跨主机重定向、避免每轮重复 TLS 握手）。
    private static let sharedRedirectDelegate = LessonRedirectBlockingDelegate()
    private static let sharedKeepAliveSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 0)
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.httpShouldUsePipelining = true
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg, delegate: sharedRedirectDelegate, delegateQueue: nil)
    }()

    private let session: URLSession
    private let redirectDelegate: LessonRedirectBlockingDelegate
    private let taskLock = NSLock()
    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    public init(session: URLSession? = nil) {
        if let session {
            self.redirectDelegate = LessonRedirectBlockingDelegate()
            self.session = session
        } else {
            self.redirectDelegate = Self.sharedRedirectDelegate
            self.session = Self.sharedKeepAliveSession
        }
    }

    /// 预热到目标端点的 TLS / HTTP/2 长连接（仅发送极轻量 HEAD 请求，不带任何密钥、题目或图像，失败静默忽略）。
    public func preconnect(endpoint: LessonEndpointConfig) async {
        guard let base = try? Self.normalizedBaseURL(endpoint.baseURL),
              let url = URL(string: base),
              (try? LessonURLSecurityGuard.validateSecureEndpoint(url)) != nil else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 4.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        _ = try? await session.data(for: req)
    }

    /// 纯函数构造多协议 HTTP/SSE `URLRequest`（支持单测完整核验 URL、请求头、多图与工具定义）。
    public static func buildURLRequest(for request: LessonModelRequest) throws -> URLRequest {
        let endpoint = request.endpoint
        let model = endpoint.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw LessonModelClientError.emptyModelName }

        var effectiveContext = request.contextPayload
        var allowedAttachments = Array(request.attachments.prefix(max(0, endpoint.capabilities.maxImageAttachments)))

        if request.requiresOriginalPhoto {
            guard endpoint.capabilities.supportsVision, endpoint.capabilities.maxImageAttachments > 0 else {
                throw LessonModelClientError.visionRequiredButUnsupported(model: model)
            }
            // 拍题约定第一张为所选原图。不得用第二张批注或补充图替代缺失的原图。
            guard let original = allowedAttachments.first, !original.data.isEmpty else {
                throw LessonModelClientError.originalPhotoUnavailable
            }
        } else if (request.requiresVision || !request.attachments.isEmpty) && !endpoint.capabilities.supportsVision {
            // 保留旧笔记已有文字材料时的纯文本兼容模式。
            let hasTextMaterial = !request.contextPayload.material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(request.contextPayload.sourceImage?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasTextMaterial {
                allowedAttachments = []
                let textOnlyNote = "当前为纯文本模型，基于本机 OCR 题面讲解（未上传原图）。"
                if !effectiveContext.boardNotes.contains(textOnlyNote) {
                    effectiveContext.boardNotes = effectiveContext.boardNotes.isEmpty
                        ? textOnlyNote
                        : "\(effectiveContext.boardNotes)\n\(textOnlyNote)"
                }
            } else {
                throw LessonModelClientError.visionRequiredButUnsupported(model: model)
            }
        }

        let userText: String
        if let repair = request.repairMessage, !repair.isEmpty {
            userText = repair
        } else {
            userText = LessonPromptBuilder.renderUserMessage(for: effectiveContext)
        }

        let useTools = endpoint.resolvedOutputProtocol == .toolCall
        let apiKey = request.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let protocolKind = endpoint.protocolKind
        let thinkingProfile = AIModelThinkingCapabilities.resolve(
            provider: protocolKind,
            baseURL: endpoint.baseURL,
            model: model
        )
        let effectiveThinkingLevel = thinkingProfile.effectiveRealtimeLevel(for: endpoint.thinkingEffort)

        switch protocolKind {
        case .openai, .deepseek, .alibaba, .mistral, .ollama:
            let url = try resolveOpenAIChatURL(baseURL: endpoint.baseURL, protocolKind: protocolKind, generationPath: endpoint.generationPath)
            try LessonURLSecurityGuard.validateSecureEndpoint(url)
            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = endpoint.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            try applyAuth(mode: endpoint.authMode, protocolKind: protocolKind, url: url, apiKey: apiKey, to: &urlReq)

            var messages: [[String: Any]] = [["role": "system", "content": request.systemPrompt]]
            for item in request.conversationHistory.suffix(8) {
                messages.append(["role": item.role, "content": item.content])
            }
            if !allowedAttachments.isEmpty {
                var contentBlocks: [[String: Any]] = [["type": "text", "text": userText]]
                for att in allowedAttachments where !att.data.isEmpty {
                    let b64 = att.data.base64EncodedString()
                    contentBlocks.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(att.mimeType);base64,\(b64)"]
                    ])
                }
                messages.append(["role": "user", "content": contentBlocks])
            } else {
                messages.append(["role": "user", "content": userText])
            }

            // 若处于 .toolCall 多轮续流循环，追加 assistant.tool_calls 与对应 role="tool" 回执
            if !request.toolCallHistory.isEmpty {
                for ex in request.toolCallHistory {
                    messages.append([
                        "role": "assistant",
                        "content": NSNull(),
                        "tool_calls": [[
                            "id": ex.callID,
                            "type": "function",
                            "function": [
                                "name": ex.name,
                                "arguments": ex.argumentsJSON
                            ]
                        ]]
                    ])
                    messages.append([
                        "role": "tool",
                        "tool_call_id": ex.callID,
                        "content": ex.receiptJSON
                    ])
                }
            }

            var body: [String: Any] = [
                "model": model,
                "stream": endpoint.capabilities.supportsStreaming,
                "messages": messages
            ]
            if !StreamingVoiceFallbackTransport.requiresOmittedTemperature(baseURL: endpoint.baseURL, model: model) {
                body["temperature"] = 0.25
            }
            if let level = effectiveThinkingLevel {
                switch thinkingProfile.wireStrategy {
                case .kimiCodeReasoningEffort:
                    body["reasoning_effort"] = AIModelThinkingCapabilities.kimiCodeReasoningWireValue(for: level)
                case .openAIReasoningEffort:
                    body["reasoning_effort"] = AIModelThinkingCapabilities.openAIReasoningWireValue(for: level)
                case .deepseekThinking:
                    if level == .none {
                        body["thinking"] = ["type": "disabled"]
                    } else {
                        body["thinking"] = ["type": "enabled"]
                        body["reasoning_effort"] = (level == .max ? "high" : level.rawValue)
                    }
                case .alibabaThinking:
                    if level == .none {
                        body["enable_thinking"] = false
                    } else {
                        body["enable_thinking"] = true
                        body["thinking_budget"] = AIModelThinkingCapabilities.geminiThinkingBudget(for: level, realtimeMode: true)
                    }
                case .zhipuThinking:
                    body["thinking"] = ["type": level == .none ? "disabled" : "enabled"]
                case .ollamaThink:
                    body["think"] = (level != .none)
                case .mistralReasoning:
                    body["prompt_mode"] = (level == .none ? "default" : "reasoning")
                default:
                    break
                }
            }
            if useTools {
                body["tools"] = [LessonPrompts.openAIChatTool(capabilities: endpoint.capabilities)]
                body["tool_choice"] = "auto"
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return urlReq

        case .responses:
            let url = try resolveResponsesURL(baseURL: endpoint.baseURL, generationPath: endpoint.generationPath)
            try LessonURLSecurityGuard.validateSecureEndpoint(url)
            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = endpoint.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            try applyAuth(mode: endpoint.authMode, protocolKind: .responses, url: url, apiKey: apiKey, to: &urlReq)

            var userContent: [[String: Any]] = [["type": "input_text", "text": userText]]
            for att in allowedAttachments where !att.data.isEmpty {
                let b64 = att.data.base64EncodedString()
                userContent.append([
                    "type": "input_image",
                    "image_url": "data:\(att.mimeType);base64,\(b64)"
                ])
            }
            var inputItems: [[String: Any]] = request.conversationHistory.suffix(8).map {
                ["role": $0.role, "content": $0.content]
            }
            inputItems.append(["role": "user", "content": userContent])
            for ex in request.toolCallHistory {
                inputItems.append([
                    "type": "function_call",
                    "call_id": ex.callID,
                    "name": ex.name,
                    "arguments": ex.argumentsJSON
                ])
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": ex.callID,
                    "output": ex.receiptJSON
                ])
            }

            var body: [String: Any] = [
                "model": model,
                "instructions": request.systemPrompt,
                "input": inputItems,
                "stream": endpoint.capabilities.supportsStreaming
            ]
            if let level = effectiveThinkingLevel {
                let effortVal = (thinkingProfile.wireStrategy == .kimiCodeReasoningEffort)
                    ? AIModelThinkingCapabilities.kimiCodeReasoningWireValue(for: level)
                    : AIModelThinkingCapabilities.openAIReasoningWireValue(for: level)
                body["reasoning"] = ["effort": effortVal]
            }
            if useTools {
                body["tools"] = [LessonPrompts.openAIResponsesTool(capabilities: endpoint.capabilities)]
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return urlReq

        case .google:
            let url = try resolveGeminiStreamURL(
                baseURL: endpoint.baseURL,
                model: model,
                generationPath: endpoint.generationPath,
                streaming: endpoint.capabilities.supportsStreaming
            )
            try LessonURLSecurityGuard.validateSecureEndpoint(url)
            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = endpoint.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            try applyAuth(mode: endpoint.authMode, protocolKind: .google, url: url, apiKey: apiKey, to: &urlReq)

            var parts: [[String: Any]] = [["text": userText]]
            for att in allowedAttachments where !att.data.isEmpty {
                parts.append([
                    "inlineData": [
                        "mimeType": att.mimeType,
                        "data": att.data.base64EncodedString()
                    ]
                ])
            }
            var contents: [[String: Any]] = request.conversationHistory.suffix(8).map {
                [
                    "role": $0.role == "assistant" ? "model" : "user",
                    "parts": [["text": $0.content]]
                ]
            }
            contents.append(["role": "user", "parts": parts])
            for ex in request.toolCallHistory {
                let argsObj = (try? JSONSerialization.jsonObject(with: Data(ex.argumentsJSON.utf8))) ?? [String: Any]()
                let receiptObj = (try? JSONSerialization.jsonObject(with: Data(ex.receiptJSON.utf8))) ?? ["status": "queued"]
                contents.append([
                    "role": "model",
                    "parts": [["functionCall": ["name": ex.name, "args": argsObj]]]
                ])
                contents.append([
                    "role": "user",
                    "parts": [["functionResponse": ["name": ex.name, "response": receiptObj]]]
                ])
            }

            var genConfig: [String: Any] = ["temperature": 0.25]
            if let level = effectiveThinkingLevel {
                switch thinkingProfile.wireStrategy {
                case .geminiThinkingLevel:
                    genConfig["thinkingConfig"] = [
                        "thinkingLevel": AIModelThinkingCapabilities.geminiThinkingLevelWireValue(for: level)
                    ]
                case .geminiThinkingBudget:
                    genConfig["thinkingConfig"] = [
                        "thinkingBudget": AIModelThinkingCapabilities.geminiThinkingBudget(for: level, realtimeMode: true)
                    ]
                default:
                    break
                }
            }

            var body: [String: Any] = [
                "systemInstruction": ["parts": [["text": request.systemPrompt]]],
                "contents": contents,
                "generationConfig": genConfig
            ]
            if useTools {
                body["tools"] = [LessonPrompts.geminiTool(capabilities: endpoint.capabilities)]
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return urlReq

        case .anthropic:
            let url = try resolveAnthropicURL(baseURL: endpoint.baseURL, generationPath: endpoint.generationPath)
            try LessonURLSecurityGuard.validateSecureEndpoint(url)
            var urlReq = URLRequest(url: url)
            urlReq.httpMethod = "POST"
            urlReq.timeoutInterval = endpoint.timeoutSeconds
            urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            try applyAuth(mode: endpoint.authMode, protocolKind: .anthropic, url: url, apiKey: apiKey, to: &urlReq)

            var contentBlocks: [[String: Any]] = []
            for att in allowedAttachments where !att.data.isEmpty {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": att.mimeType,
                        "data": att.data.base64EncodedString()
                    ]
                ])
            }
            contentBlocks.append(["type": "text", "text": userText])

            var messages: [[String: Any]] = request.conversationHistory.suffix(8).map {
                ["role": $0.role, "content": $0.content]
            }
            messages.append(["role": "user", "content": contentBlocks])
            for ex in request.toolCallHistory {
                let inputObj = (try? JSONSerialization.jsonObject(with: Data(ex.argumentsJSON.utf8))) ?? [String: Any]()
                messages.append([
                    "role": "assistant",
                    "content": [[
                        "type": "tool_use",
                        "id": ex.callID,
                        "name": ex.name,
                        "input": inputObj
                    ]]
                ])
                messages.append([
                    "role": "user",
                    "content": [[
                        "type": "tool_result",
                        "tool_use_id": ex.callID,
                        "content": ex.receiptJSON
                    ]]
                ])
            }

            var body: [String: Any] = [
                "model": model,
                "max_tokens": 2048,
                "temperature": 0.25,
                "stream": endpoint.capabilities.supportsStreaming,
                "system": request.systemPrompt,
                "messages": messages
            ]
            if let level = effectiveThinkingLevel, level != .none {
                let budget = AIModelThinkingCapabilities.anthropicThinkingBudget(for: level, realtimeMode: true)
                if budget > 0 {
                    body["thinking"] = ["type": "enabled", "budget_tokens": budget]
                    body["max_tokens"] = max(4096, budget + 2048)
                    body.removeValue(forKey: "temperature")
                }
            }
            if useTools {
                body["tools"] = [LessonPrompts.anthropicTool(capabilities: endpoint.capabilities)]
            }
            urlReq.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return urlReq

        case .cohere, .bedrock:
            throw LessonModelClientError.unsupportedProtocol(protocolKind)
        }
    }

    public func streamTurn(_ request: LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error> {
        let turnID = request.identity.turnID
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                defer { self?.clearTask(for: turnID) }
                do {
                    let useTools = request.endpoint.resolvedOutputProtocol == .toolCall
                    let maxRounds = useTools && request.repairMessage == nil ? LessonProtocolLimits.maxStepsPerTurn : 1
                    var currentRequest = request
                    var stepDecoder = LessonStreamDecoder(capabilities: request.endpoint.capabilities,
                                                          isPhotoPreparation: request.isPhotoPreparation)
                    var acceptedSent = false
                    var lastStepWaitsForStudent = false

                    for roundIndex in 0..<maxRounds {
                        if Task.isCancelled { throw LessonModelClientError.cancelled }
                        let urlRequest = try Self.buildURLRequest(for: currentRequest)
                        let (bytes, response) = try await session.bytes(for: urlRequest)
                        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                            var errData = Data()
                            for try await b in bytes {
                                errData.append(b)
                                if errData.count >= 512 { break }
                            }
                            let rawMsg = String(data: errData, encoding: .utf8) ?? ""
                            let safeMsg = LessonURLSecurityGuard.redactErrorSnippet(rawMsg, apiKey: request.apiKey)
                            throw LessonModelClientError.httpError(statusCode: http.statusCode, redactedMessage: safeMsg)
                        }

                        if !acceptedSent {
                            acceptedSent = true
                            continuation.yield(.accepted(identity: request.identity, baseRevision: request.contextPayload.baseRevision))
                        }

                        var sseParser = LessonSSELineParser(protocolKind: request.endpoint.protocolKind)
                        var sawSSE = false
                        var nonSSEBuffer = Data()
                        var rawToolNamesByCallID: [String: String] = [:]
                        var rawToolArgsByCallID: [String: String] = [:]
                        var roundToolExchanges: [LessonToolCallExchange] = []

                        func dispatchDecoded(_ events: [LessonDecodeEvent], sourceCallID: String? = nil) {
                            for ev in events {
                                switch ev {
                                case .streamingSpeechDelta(let idx, let partialSay):
                                    continuation.yield(.streamingSpeechDelta(identity: request.identity, index: idx, partialSay: partialSay))
                                case .speechPreview(let idx, let say):
                                    continuation.yield(.speechPreview(identity: request.identity, index: idx, say: say))
                                case .stepValidated(let idx, let step):
                                    if step.waitForStudent {
                                        lastStepWaitsForStudent = true
                                    }
                                    continuation.yield(.stepValidated(identity: request.identity, index: idx, step: step))
                                    if let callID = sourceCallID {
                                        let name = rawToolNamesByCallID[callID] ?? LessonPrompts.boardStepToolName
                                        let args = rawToolArgsByCallID[callID] ?? "{}"
                                        let receipt = #"{"status":"queued","stepIndex":\#(idx),"remainingSlots":\#(max(0, LessonProtocolLimits.maxStepsPerTurn - stepDecoder.completedStepCount))}"#
                                        roundToolExchanges.append(LessonToolCallExchange(
                                            callID: callID,
                                            name: name,
                                            argumentsJSON: args,
                                            receiptJSON: receipt
                                        ))
                                    }
                                case .stepRejected(let idx, let rej):
                                    continuation.yield(.stepRejected(identity: request.identity, index: idx, rejection: rej))
                                    if let callID = sourceCallID {
                                        let name = rawToolNamesByCallID[callID] ?? LessonPrompts.boardStepToolName
                                        let args = rawToolArgsByCallID[callID] ?? "{}"
                                        let safeDetail = rej.detail.replacingOccurrences(of: "\"", with: "'")
                                        let receipt = #"{"status":"rejected","errorCode":"\#(rej.errorCode.rawValue)","detail":"\#(safeDetail)"}"#
                                        roundToolExchanges.append(LessonToolCallExchange(
                                            callID: callID,
                                            name: name,
                                            argumentsJSON: args,
                                            receiptJSON: receipt
                                        ))
                                    }
                                }
                            }
                        }

                        func handleChunks(_ chunks: [LessonSSEChunkOutput], finalFlush: Bool = false) {
                            for chunk in chunks {
                                switch chunk {
                                case .textDelta(let delta):
                                    dispatchDecoded(stepDecoder.append(text: delta, final: false))
                                case .toolCallFragment(let callID, let name, let argDelta):
                                    if let name, !name.isEmpty { rawToolNamesByCallID[callID] = name }
                                    rawToolArgsByCallID[callID, default: ""].append(argDelta)
                                    dispatchDecoded(stepDecoder.appendToolCallFragment(callID: callID, name: name, argumentsDelta: argDelta))
                                case .toolCallCompleted(let callID, let fallback):
                                    if rawToolNamesByCallID[callID] == nil, let fallback, !fallback.isEmpty {
                                        rawToolNamesByCallID[callID] = fallback
                                    }
                                    dispatchDecoded(
                                        stepDecoder.completeToolCall(callID: callID, fallbackName: fallback),
                                        sourceCallID: callID
                                    )
                                case .done:
                                    if finalFlush {
                                        dispatchDecoded(stepDecoder.append(text: "", final: true))
                                    }
                                }
                            }
                        }

                        for try await rawLine in bytes.lines {
                            if Task.isCancelled { throw LessonModelClientError.cancelled }
                            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                            if line.isEmpty { continue }
                            if line.hasPrefix("data:") {
                                sawSSE = true
                                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                                handleChunks(sseParser.parseSSEPayload(payload), finalFlush: !useTools)
                            } else if line.hasPrefix("event:") || line.hasPrefix("id:") || line.hasPrefix("retry:") || line.hasPrefix(":") {
                                sawSSE = true
                                continue
                            } else if !sawSSE {
                                if let lineData = (rawLine + "\n").data(using: .utf8) {
                                    nonSSEBuffer.append(lineData)
                                }
                            }
                        }

                        if !sawSSE && !nonSSEBuffer.isEmpty {
                            let wholeChunks = sseParser.parseWholeResponseData(nonSSEBuffer)
                            if !wholeChunks.isEmpty {
                                handleChunks(wholeChunks, finalFlush: !useTools)
                            } else if let rawText = String(data: nonSSEBuffer, encoding: .utf8), !rawText.isEmpty {
                                // 兼容部分中转站直接返回纯文本 / 裸 JSONL 整包响应
                                dispatchDecoded(stepDecoder.append(text: rawText, final: !useTools))
                            }
                        } else {
                            let eofPending = sseParser.flushPendingAtEOF()
                            if !eofPending.isEmpty {
                                handleChunks(eofPending, finalFlush: false)
                            }
                        }

                        // 若为显式 .toolCall 模式、本轮产出了工具调用且未达上限/未要求等待学生，则回传工具回执续流下一轮
                        let shouldContinueToolLoop = useTools
                            && !roundToolExchanges.isEmpty
                            && stepDecoder.completedStepCount < LessonProtocolLimits.maxStepsPerTurn
                            && !lastStepWaitsForStudent
                            && (roundIndex + 1) < maxRounds

                        if shouldContinueToolLoop {
                            currentRequest.toolCallHistory.append(contentsOf: roundToolExchanges)
                            continue
                        }

                        // 最终一轮收尾冲刷文本流缓冲（含纯文本分步降级）
                        dispatchDecoded(stepDecoder.append(text: "", final: true))
                        break
                    }

                    continuation.yield(.completed(identity: request.identity, totalSteps: stepDecoder.completedStepCount))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: LessonModelClientError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            self.registerTask(task, for: turnID)
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    public func cancelTurn(turnID: UUID) async {
        let task = taskLock.withLock { activeTasks.removeValue(forKey: turnID) }
        task?.cancel()
    }

    private func registerTask(_ task: Task<Void, Never>, for turnID: UUID) {
        let previous = taskLock.withLock { () -> Task<Void, Never>? in
            let prev = activeTasks[turnID]
            activeTasks[turnID] = task
            return prev
        }
        previous?.cancel()
    }

    private func clearTask(for turnID: UUID) {
        _ = taskLock.withLock { activeTasks.removeValue(forKey: turnID) }
    }

    // MARK: URL 解析与认证头

    private static func normalizedBaseURL(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw LessonModelClientError.invalidEndpointURL(raw)
        }
        return trimmed
    }

    private static func resolveCustomPath(baseURL: String, path: String) throws -> URL {
        guard let base = URL(string: baseURL), let scheme = base.scheme, let host = base.host else {
            throw LessonModelClientError.invalidEndpointURL(baseURL)
        }
        let port = base.port.map { ":\($0)" } ?? ""
        let normPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "\(scheme)://\(host)\(port)\(normPath)") else {
            throw LessonModelClientError.invalidEndpointURL("\(baseURL)\(normPath)")
        }
        return url
    }

    private static func resolveOpenAIChatURL(baseURL: String, protocolKind: AIProtocolKind, generationPath: String?) throws -> URL {
        let base = try normalizedBaseURL(baseURL)
        if let custom = generationPath, !custom.isEmpty {
            return try resolveCustomPath(baseURL: base, path: custom)
        }
        if base.lowercased().hasSuffix("/chat/completions") {
            guard let url = URL(string: base) else { throw LessonModelClientError.invalidEndpointURL(base) }
            return url
        }
        if protocolKind == .ollama {
            if base.lowercased().hasSuffix("/api") {
                let root = String(base.dropLast(4))
                guard let url = URL(string: "\(root)/v1/chat/completions") else { throw LessonModelClientError.invalidEndpointURL(base) }
                return url
            }
            if base.lowercased().hasSuffix("/api/chat") {
                let root = String(base.dropLast(9))
                guard let url = URL(string: "\(root)/v1/chat/completions") else { throw LessonModelClientError.invalidEndpointURL(base) }
                return url
            }
        }
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw LessonModelClientError.invalidEndpointURL(base)
        }
        return url
    }

    private static func resolveResponsesURL(baseURL: String, generationPath: String?) throws -> URL {
        let base = try normalizedBaseURL(baseURL)
        if let custom = generationPath, !custom.isEmpty {
            return try resolveCustomPath(baseURL: base, path: custom)
        }
        let str = base.lowercased().hasSuffix("/responses") ? base : "\(base)/responses"
        guard let url = URL(string: str) else { throw LessonModelClientError.invalidEndpointURL(str) }
        return url
    }

    private static func resolveGeminiStreamURL(baseURL: String, model: String, generationPath: String?, streaming: Bool) throws -> URL {
        let base = try normalizedBaseURL(baseURL)
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        let encoded = cleanModel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanModel
        if let custom = generationPath, !custom.isEmpty {
            return try resolveCustomPath(baseURL: base, path: custom.replacingOccurrences(of: "{model}", with: encoded))
        }
        if base.contains(":streamGenerateContent") || base.contains(":generateContent") {
            guard let url = URL(string: base) else { throw LessonModelClientError.invalidEndpointURL(base) }
            return url
        }
        let action = streaming ? ":streamGenerateContent?alt=sse" : ":generateContent"
        let full = "\(base)/models/\(encoded)\(action)"
        guard let url = URL(string: full) else { throw LessonModelClientError.invalidEndpointURL(full) }
        return url
    }

    private static func resolveAnthropicURL(baseURL: String, generationPath: String?) throws -> URL {
        let base = try normalizedBaseURL(baseURL)
        if let custom = generationPath, !custom.isEmpty {
            return try resolveCustomPath(baseURL: base, path: custom)
        }
        let str = base.lowercased().hasSuffix("/messages") ? base : "\(base)/messages"
        guard let url = URL(string: str) else { throw LessonModelClientError.invalidEndpointURL(str) }
        return url
    }

    private static func applyAuth(
        mode: AIAuthMode,
        protocolKind: AIProtocolKind,
        url: URL,
        apiKey: String,
        to request: inout URLRequest
    ) throws {
        let host = url.host?.lowercased() ?? ""
        let isLoopback = LessonURLSecurityGuard.isLoopbackHost(host)
        let isAzure = host.hasSuffix(".openai.azure.com") || host.hasSuffix(".services.ai.azure.com")

        switch mode {
        case .none:
            return
        case .bearer:
            if apiKey.isEmpty {
                if isLoopback { return }
                throw LessonModelClientError.missingAPIKey
            }
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .raw:
            guard !apiKey.isEmpty else { throw LessonModelClientError.missingAPIKey }
            request.setValue(apiKey, forHTTPHeaderField: "Authorization")
        case .azure:
            guard !apiKey.isEmpty else { throw LessonModelClientError.missingAPIKey }
            request.setValue(apiKey, forHTTPHeaderField: "api-key")
        case .auto:
            if apiKey.isEmpty {
                if isLoopback { return }
                throw LessonModelClientError.missingAPIKey
            }
            if isAzure {
                request.setValue(apiKey, forHTTPHeaderField: "api-key")
            } else if protocolKind == .anthropic {
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            } else if protocolKind == .google {
                request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            } else {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        }
    }
}

// MARK: - 高层讲题客户端（支持取消与至多一次 LessonRepair 自动纠错）

public final class LessonModelClient: Sendable {
    private let transport: any LessonModelTransport
    private let photoTurns = LessonPhotoTurnCoordinator()

    public init(transport: any LessonModelTransport = HTTPLessonModelTransport()) {
        self.transport = transport
    }

    /// 首轮无底图时才检查是否缺少必要配图。普通计算、仅提示、追问已有图形均不追加请求。
    private static func needsInitialDiagram(_ request: LessonModelRequest) -> Bool {
        let context = request.contextPayload
        guard request.repairMessage == nil, request.endpoint.teachingStyle == .detailed,
              request.attachments.isEmpty, context.sourceImage == nil, context.geometry == nil,
              context.objectIds.isEmpty, context.visiblePoints.isEmpty, context.originalPoints.isEmpty,
              context.previous.isEmpty, context.shown.isEmpty,
              request.endpoint.capabilities.allowedOps.contains(where: { [.poly, .line, .circle].contains($0) })
        else { return false }
        let q = context.question
        if q.range(of: #"(?:不要|不用|无需|不需要|不必|别|禁止|不想).{0,5}(?:画|图|绘制)|纯文字|只(?:用|要|需|看|讲)(?:文字|口述|答案|结果|定义|公式)"#, options: .regularExpression) != nil {
            return false
        }
        return q.range(of: #"画(?:一?[个张幅条下]|图|出|圆|线段|辅助线|三角形|函数|坐标)|绘制|配图|作图|图解|示意图|线段图|手拉手(?:模型|相似)|(?:讲|演示|解释|证明|理解).{0,12}(?:相似三角形|三角形相似|全等三角形|三角形全等)"#, options: .regularExpression) != nil
    }

    /// 用与实际播放相同的场景校验检查首张图。清板、孤立锚点、激光笔或未定义点不算出图。
    private static func hasPlayableDiagram(_ steps: [LessonStep]) -> Bool {
        var scene = LessonState()
        for step in steps where !step.ops.isEmpty || !step.syncActions.isEmpty || !step.anchors.isEmpty {
            let count = scene.plan.steps.count
            _ = LessonReducer.reduce(state: &scene, event: .stepReceived(
                identity: scene.identity, stepIndex: count, step: step, baseRevision: scene.activeTurnExpectedBaseRevision
            ))
            guard scene.plan.steps.count > count else { continue }
            if step.ops.contains(where: { [.line, .arrow, .poly, .chain, .circle, .arc, .ring, .rect, .path].contains($0.op.kind) })
                || scene.plan.steps[count].syncActions.contains(where: {
                    $0.zone == .zoneVisual && !$0.ephemeral && [.drawSegment, .drawAuxLine].contains($0.op) && $0.resolvedPoints.count >= 2
                }) {
                return true
            }
        }
        return false
    }

    private static func supplementDiagram(
        for request: LessonModelRequest,
        steps: [LessonStep],
        transport: any LessonModelTransport
    ) async throws -> LessonStep? {
        var context = request.contextPayload
        context.boardNotes = String(steps.map { $0.line.isEmpty ? $0.say : $0.line }.joined(separator: "\n").prefix(600))
        var repair = request
        repair.attachments = []
        repair.requiresVision = false
        repair.systemPrompt += "\n本次只补一幅图，用一个步骤提交完整有效的 anchors 和绘图动作，忽略常规讲解步数要求。按原问题和已讲内容自行确定点位，沿用原来的点名，勿重复讲解或清板。"
        repair.repairMessage = "白板仍无图，请补画所讲图形。boardNotes 是已讲内容，仅供配图参考。\n" + LessonPromptBuilder.renderUserMessage(for: context)
        do {
            for try await event in transport.streamTurn(repair) {
                try Task.checkCancellation()
                if case .stepValidated(_, _, let step) = event, hasPlayableDiagram([step]) {
                    return step
                }
            }
        } catch {
            if Task.isCancelled || error is CancellationError || error as? LessonModelClientError == .cancelled {
                throw CancellationError()
            }
            // 补图是一次可选纠错，网络失败不打断已经排队的讲解。
        }
        return nil
    }

    /// 发起一轮流式讲题请求；遇到步骤校验失败时最多自动执行一次 `LessonRepair` 纠错（规范第 7.4 节）。
    public func runTurn(
        _ request: LessonModelRequest,
        enableSingleRepair: Bool = true
    ) -> AsyncThrowingStream<LessonTransportEvent, Error> {
        let transport = self.transport
        return AsyncThrowingStream { continuation in
            let task = Task {
                var pendingRepairRejection: LessonStepRejection? = nil
                let checkDiagram = enableSingleRepair && Self.needsInitialDiagram(request)
                var initialSteps: [LessonStep] = []
                var totalValidated = 0

                do {
                    for try await event in transport.streamTurn(request) {
                        if Task.isCancelled { throw LessonModelClientError.cancelled }
                        switch event {
                        case .stepValidated(_, _, let step):
                            totalValidated += 1
                            if checkDiagram { initialSteps.append(step) }
                            continuation.yield(event)
                        case .stepRejected(_, _, let rej):
                            if enableSingleRepair && pendingRepairRejection == nil {
                                pendingRepairRejection = rej
                            } else {
                                continuation.yield(event)
                            }
                        case .completed:
                            break
                        default:
                            continuation.yield(event)
                        }
                    }

                    // 缺图与协议错误共用既有的一次纠错额度，不重复整轮讲稿。
                    try Task.checkCancellation()
                    let missingDiagram = checkDiagram && (!initialSteps.isEmpty || pendingRepairRejection != nil)
                        && totalValidated < LessonProtocolLimits.maxStepsPerTurn
                        && !initialSteps.contains(where: \.waitForStudent) && !Self.hasPlayableDiagram(initialSteps)
                    if missingDiagram {
                        if let diagram = try await Self.supplementDiagram(for: request, steps: initialSteps, transport: transport) {
                            continuation.yield(.stepValidated(identity: request.identity, index: totalValidated, step: diagram))
                            totalValidated += 1
                        } else {
                            continuation.yield(.stepRejected(identity: request.identity, index: totalValidated, rejection: LessonStepRejection(
                                errorCode: .invalidGeometry, detail: "未收到可绘制的图形，请补充作图条件后重试。", failedField: "ops"
                            )))
                        }
                    } else if let rej = pendingRepairRejection {
                        var repairReq = request
                        repairReq.repairMessage = LessonPrompts.buildRepairMessage(
                            errorCode: rej.errorCode,
                            failedField: rej.failedField,
                            availablePoints: Array(request.contextPayload.visiblePoints.keys).sorted(),
                            availableObjectIDs: request.contextPayload.objectIds,
                            allowedOps: request.endpoint.capabilities.allowedOps,
                            failedStepExcerpt: rej.excerpt,
                            outputProtocol: request.endpoint.resolvedOutputProtocol
                        )
                        if request.requiresOriginalPhoto {
                            // 纠错是独立请求，模型仍然需要看到题图和学生指定的题号。
                            repairReq.repairMessage = (repairReq.repairMessage ?? "") + "\n"
                                + LessonPromptBuilder.renderUserMessage(for: request.contextPayload)
                        } else {
                            repairReq.attachments = []
                            repairReq.requiresVision = false
                        }
                        for try await repairEvent in transport.streamTurn(repairReq) {
                            if Task.isCancelled { throw LessonModelClientError.cancelled }
                            switch repairEvent {
                            case .stepValidated(_, _, let step):
                                let nextIdx = totalValidated
                                totalValidated += 1
                                continuation.yield(.stepValidated(identity: request.identity, index: nextIdx, step: step))
                            case .stepRejected(_, let idx, let secondRej):
                                continuation.yield(.stepRejected(identity: request.identity, index: idx, rejection: secondRej))
                            case .speechPreview(_, _, let say):
                                continuation.yield(.speechPreview(identity: request.identity, index: totalValidated, say: say))
                            case .streamingSpeechDelta(_, _, let partial):
                                continuation.yield(.streamingSpeechDelta(identity: request.identity, index: totalValidated, partialSay: partial))
                            case .accepted, .completed:
                                break
                            }
                        }
                    }

                    continuation.yield(.completed(identity: request.identity, totalSteps: totalValidated))
                    continuation.finish()
                } catch is CancellationError {
                    await transport.cancelTurn(turnID: request.identity.turnID)
                    continuation.finish(throwing: LessonModelClientError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    /// 只用于首次拍题。题面准备和解题同时开始，对外先交付题面，再按原顺序交付讲解。
    public func runPhotoTurn(
        _ request: LessonModelRequest, source: LessonSource? = nil
    ) -> AsyncThrowingStream<LessonPhotoTurnEvent, Error> {
        // 视觉模型可能在输出完整图元前仍在思考。与讲题请求共用服务超时，避免提前掐断正常回包。
        let seconds = source?.photoLayout == .vectorBoard ? request.endpoint.timeoutSeconds : 12
        return runPhotoTurn(request, source: source, preparationTimeout: .seconds(seconds))
    }

    func runPhotoTurn(
        _ request: LessonModelRequest, source: LessonSource? = nil, preparationTimeout: Duration
    ) -> AsyncThrowingStream<LessonPhotoTurnEvent, Error> {
        var photo = request
        if let source, source.kind == .photoAttachment, source.photoLayout == .vectorBoard {
            photo.requiresVision = true
            photo.requiresOriginalPhoto = true
            photo.contextPayload = LessonPromptBuilder.originalPhotoContext(photo.contextPayload, source: source)
        }
        return photoTurns.stream(photo, source: source, transport: transport, timeout: preparationTimeout) { [self] in
            runTurn($0)
        }
    }

    public func cancel(turnID: UUID) async {
        if await photoTurns.cancel(turnID: turnID) { return }
        await transport.cancelTurn(turnID: turnID)
    }

    public func preconnect(endpoint: LessonEndpointConfig) async {
        await transport.preconnect(endpoint: endpoint)
    }
}
