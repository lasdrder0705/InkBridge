import Foundation

// MARK: - OpenAI Realtime API WebSocket 传输引擎（v1/realtime）

/// 直连 OpenAI Realtime API WebSocket，复用 `UnifiedAIServiceStore` 中的 `.openai` / `.responses` API Key：
/// - 上行：`24kHz PCM16` 实时音频流（`input_audio_buffer.append`）+ 屏幕/激光笔图像帧（`conversation.item.create` `input_image`）；
/// - 下行：`24kHz PCM16` 实时语音流（`response.audio.delta`）+ 工具参数增量流预览（`response.function_call_arguments.delta`）+ 完整工具提交 + 服务端 VAD 打断（`input_audio_buffer.speech_started`）。
public final class OpenAIRealtimeTransport: RealtimeSessionTransport, @unchecked Sendable {
    /// OpenAI Realtime `input_audio_buffer.commit` 要求的最小缓冲时长（100ms @ 24kHz PCM16 = 4800 字节）。
    public static let minimumCommitAudioBytes: Int = 24_000 * 2 / 10

    public let preferredInputSampleRate: Int = 24_000
    public let consumesRawAudioStream: Bool = true
    public let events: AsyncStream<RealtimeEvent>

    private let config: RealtimeSessionConfig
    private let session: URLSession
    private let socketFactory: RealtimeWebSocketClientFactory?
    private let continuation: AsyncStream<RealtimeEvent>.Continuation

    private let stateLock = NSLock()
    private var webSocketClient: (any RealtimeWebSocketClient)?
    private var receiveTask: Task<Void, Never>?
    private var isDisconnected = false
    private var hasReceivedSessionReady = false
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var pendingVisualFrame: RealtimeVisualFrame?
    private var pendingTextUtterances: [String] = []
    private var partialCallNames: [String: String] = [:]
    private var partialCallBuffers: [String: String] = [:]
    private var inFlightOutputToolCallIDs: Set<String> = []
    private var pendingToolResultCallIDs: Set<String> = []
    private var responseInProgress: Bool = false
    private var needsResponseCreateAfterTools: Bool = false
    private var uncommittedAudioBytes: Int = 0

    public init(
        config: RealtimeSessionConfig,
        session: URLSession = .shared,
        socketFactory: RealtimeWebSocketClientFactory? = nil
    ) {
        self.config = config
        self.session = session
        self.socketFactory = socketFactory
        var captured: AsyncStream<RealtimeEvent>.Continuation!
        self.events = AsyncStream<RealtimeEvent>(bufferingPolicy: .bufferingNewest(256)) { cont in
            captured = cont
        }
        self.continuation = captured
    }

    deinit {
        receiveTask?.cancel()
        webSocketClient?.cancel(with: .normalClosure, reason: nil)
        continuation.finish()
    }

    // MARK: - 纯函数协议构造与解析（便于直接单元测试）

    public static func buildWebSocketURL(baseURL: String, model: String) throws -> URL {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = trimmedBase.isEmpty ? AIProtocolKind.openai.defaultBaseURL : trimmedBase
        guard var components = URLComponents(string: effectiveBase),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw AIVisionClientError.invalidBaseURL(effectiveBase)
        }
        components.scheme = (scheme == "http" || scheme == "ws") ? "ws" : "wss"
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.lowercased().hasSuffix("/realtime") {
            if path.isEmpty {
                path = "/v1/realtime"
            } else {
                path += "/realtime"
            }
        }
        components.path = path
        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "model" }
        queryItems.append(URLQueryItem(name: "model", value: model))
        components.queryItems = queryItems
        guard let url = components.url else {
            throw AIVisionClientError.invalidBaseURL(effectiveBase)
        }
        return url
    }

    public static func buildSessionUpdatePayload(config: RealtimeSessionConfig) throws -> String {
        let tools = RealtimeToolSchemaRegistry.openAIToolDeclarations(
            includeCoursewareTools: config.includeCoursewareTools
        )
        let sessionObj: [String: Any] = [
            "modalities": config.enableVoicePlayback ? ["audio", "text"] : ["text"],
            "instructions": config.systemInstruction,
            "voice": config.voiceName ?? "alloy",
            "input_audio_format": "pcm16",
            "output_audio_format": "pcm16",
            "input_audio_transcription": [
                "model": "gpt-4o-mini-transcribe"
            ],
            "turn_detection": [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": 280,
                "silence_duration_ms": 480,
                "create_response": true,
                "interrupt_response": config.enableBargeIn
            ],
            "tools": tools,
            "tool_choice": "auto"
        ]
        return try encodeJSON([
            "type": "session.update",
            "session": sessionObj
        ])
    }

    public static func buildAudioAppendPayload(pcm16Data: Data) throws -> String {
        try encodeJSON([
            "type": "input_audio_buffer.append",
            "audio": pcm16Data.base64EncodedString()
        ])
    }

    /// 构造 OpenAI Realtime `input_audio_buffer.commit` 载荷：
    /// 用户说完指令后立即关闭麦克风时主动结算音频缓冲，配合 `response.create` 立即进入思考而不必苦等静音 VAD。
    public static func buildAudioCommitPayload() throws -> String {
        try encodeJSON(["type": "input_audio_buffer.commit"])
    }

    public static func buildVisualFrameItemPayload(frame: RealtimeVisualFrame) throws -> String {
        var content: [[String: Any]] = [
            [
                "type": "input_image",
                "image_url": "data:image/jpeg;base64,\(frame.jpegData.base64EncodedString())"
            ]
        ]
        if let meta = frame.laserMetadata {
            content.append([
                "type": "input_text",
                "text": "[屏幕与激光笔定位更新] \(meta.toCompactPromptJSON())"
            ])
        }
        return try encodeJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": content
            ]
        ])
    }

    public static func buildTextUtterancePayloads(text: String) throws -> [String] {
        let item = try encodeJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [
                    ["type": "input_text", "text": text]
                ]
            ]
        ])
        let create = try encodeJSON(["type": "response.create"])
        return [item, create]
    }

    public static func buildToolOutputItemPayload(callID: String, outputJSON: String) throws -> String {
        try encodeJSON([
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": outputJSON
            ]
        ])
    }

    public static func buildResponseCreatePayload() throws -> String {
        try encodeJSON(["type": "response.create"])
    }

    public static func buildToolResultPayloads(callID: String, outputJSON: String) throws -> [String] {
        let output = try buildToolOutputItemPayload(callID: callID, outputJSON: outputJSON)
        let create = try buildResponseCreatePayload()
        return [output, create]
    }

    /// 无状态解析单条 OpenAI Realtime 事件（用于测试及主循环）。
    public static func parseServerEvent(
        _ rawJSON: String,
        partialNames: inout [String: String],
        partialBuffers: inout [String: String]
    ) -> [RealtimeEvent] {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String else {
            return []
        }

        switch type {
        case "session.created", "session.updated":
            return [.stateChanged(.listening)]

        case "input_audio_buffer.speech_started":
            partialNames.removeAll()
            partialBuffers.removeAll()
            return [.interrupted, .stateChanged(.listening)]

        case "input_audio_buffer.speech_stopped":
            return [.stateChanged(.thinking)]

        case "conversation.item.input_audio_transcription.completed":
            if let text = (root["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return [.userTranscript(text: text, isFinal: true)]
            }
            return []

        case "response.audio.delta", "response.output_audio.delta":
            if let b64 = root["delta"] as? String,
               let pcm = Data(base64Encoded: b64), !pcm.isEmpty {
                return [.audioOutputPCM(pcm, sampleRate: 24_000)]
            }
            return []

        case "response.audio_transcript.delta", "response.output_audio_transcript.delta", "response.text.delta":
            if let delta = root["delta"] as? String, !delta.isEmpty {
                return [.assistantTranscript(text: delta, isFinal: false)]
            }
            return []

        case "response.audio_transcript.done", "response.output_audio_transcript.done":
            if let transcript = root["transcript"] as? String, !transcript.isEmpty {
                return [.assistantTranscript(text: transcript, isFinal: true)]
            }
            return []

        case "response.output_item.added":
            if let item = root["item"] as? [String: Any],
               (item["type"] as? String) == "function_call",
               let callID = item["call_id"] as? String,
               let name = item["name"] as? String {
                partialNames[callID] = name
                partialBuffers[callID] = ""
            }
            return []

        case "response.function_call_arguments.delta":
            if let callID = root["call_id"] as? String,
               let delta = root["delta"] as? String {
                let next = (partialBuffers[callID] ?? "") + delta
                partialBuffers[callID] = next
                let name = (root["name"] as? String) ?? partialNames[callID] ?? "canvas_action"
                return [.actionPreview(commandID: callID, toolName: name, partialArguments: next)]
            }
            return []

        case "response.function_call_arguments.done":
            let callID = (root["call_id"] as? String) ?? UUID().uuidString
            let name = (root["name"] as? String) ?? partialNames.removeValue(forKey: callID) ?? ""
            let rawArgs = (root["arguments"] as? String) ?? partialBuffers.removeValue(forKey: callID) ?? "{}"
            partialBuffers.removeValue(forKey: callID)
            guard !name.isEmpty,
                  let argData = rawArgs.data(using: .utf8),
                  let args = RealtimeNDJSONActionParser.parseJSONObjectLeniently(argData),
                  let action = RealtimeToolSchemaRegistry.parseAction(
                    toolName: name,
                    arguments: args,
                    commandID: callID
                  ) else {
                return []
            }
            return [.actionCommitted(callID: callID, action: action)]

        case "response.done":
            partialNames.removeAll()
            partialBuffers.removeAll()
            return [.stateChanged(.listening)]

        case "response.cancelled":
            partialNames.removeAll()
            partialBuffers.removeAll()
            return [.interrupted, .stateChanged(.listening)]

        case "response.failed":
            partialNames.removeAll()
            partialBuffers.removeAll()
            if let resp = root["response"] as? [String: Any],
               let details = resp["status_details"] as? [String: Any],
               let err = details["error"] as? [String: Any],
               let msg = err["message"] as? String, !msg.isEmpty {
                return [.error(msg, isFatal: false), .stateChanged(.listening)]
            }
            return [.stateChanged(.listening)]

        case "error":
            let errObj = root["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "OpenAI Realtime 错误"
            let code = (errObj?["code"] as? String) ?? ""
            // 客户端静音瞬间手动 commit+create 与服务端 VAD 自动提交毫秒级竞态碰撞时静默吸收，绝不污染 UI 或打断流水线
            if code == "input_audio_buffer_commit_empty" || code == "conversation_already_has_active_response" {
                return []
            }
            let isFatal = code == "invalid_api_key" || code == "session_expired" || code == "authentication_error"
            return [.error(msg, isFatal: isFatal)]

        default:
            return []
        }
    }

    // MARK: - 连接与收发生命周期（严格等待 session.created / session.updated + 握手超时保护）

    public func connect() async throws {
        let url = try Self.buildWebSocketURL(baseURL: config.baseURL, model: config.model)
        var request = URLRequest(url: url)
        request.timeoutInterval = max(10, config.handshakeTimeoutSeconds + 6)
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            switch config.authMode {
            case .azure:
                request.setValue(key, forHTTPHeaderField: "api-key")
            case .raw:
                request.setValue(key, forHTTPHeaderField: "Authorization")
            case .auto, .bearer:
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            case .none:
                break
            }
        }

        continuation.yield(.stateChanged(.connecting))
        let client: any RealtimeWebSocketClient = socketFactory?(request)
            ?? URLSessionWebSocketClientAdapter(task: session.webSocketTask(with: request))
        stateLock.withLock {
            self.isDisconnected = false
            self.hasReceivedSessionReady = false
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            self.resetResponseAndToolTrackingLocked()
            self.webSocketClient = client
        }
        client.resume()

        let setupJSON = try Self.buildSessionUpdatePayload(config: config)
        do {
            try await client.send(.string(setupJSON))
        } catch {
            await cleanupAfterHandshakeFailure(client: client)
            throw RealtimeTransportHandshakeError.rejected(
                provider: "OpenAI Realtime",
                detail: error.localizedDescription
            )
        }

        let loop = Task<Void, Never> { [weak self] in
            await self?.runReceiveLoop(client: client)
        }
        stateLock.withLock {
            self.receiveTask?.cancel()
            self.receiveTask = loop
        }

        let timeoutSeconds = config.handshakeTimeoutSeconds
        let timeoutTask = Task<Void, Never> { [weak self] in
            let ns = UInt64(max(0.05, timeoutSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self else { return }
            self.finishHandshake(
                with: .failure(RealtimeTransportHandshakeError.timeout(provider: "OpenAI Realtime", seconds: timeoutSeconds))
            )
        }

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let alreadyReady = stateLock.withLock { () -> Bool in
                    if self.hasReceivedSessionReady { return true }
                    self.handshakeContinuation = cont
                    return false
                }
                if alreadyReady {
                    cont.resume(returning: ())
                }
            }
            timeoutTask.cancel()
        } catch {
            timeoutTask.cancel()
            await cleanupAfterHandshakeFailure(client: client)
            throw error
        }

        continuation.yield(.stateChanged(.connected))
        continuation.yield(.stateChanged(.listening))
        await flushPendingPayloadsAfterHandshake()
    }

    public func sendAudioPCM(_ pcm16Data: Data, sampleRate: Int) async {
        guard !pcm16Data.isEmpty, let client = readySocket() else { return }
        guard let json = try? Self.buildAudioAppendPayload(pcm16Data: pcm16Data) else { return }
        do {
            try await client.send(.string(json))
            stateLock.withLock {
                if !self.isDisconnected, self.webSocketClient === client {
                    self.uncommittedAudioBytes += pcm16Data.count
                }
            }
        } catch {
            return
        }
    }

    public func finishAudioInputTurn() async {
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected,
                  self.hasReceivedSessionReady,
                  !self.responseInProgress,
                  self.uncommittedAudioBytes >= Self.minimumCommitAudioBytes else {
                return nil
            }
            self.uncommittedAudioBytes = 0
            return self.webSocketClient
        }
        guard let client,
              let commitPayload = try? Self.buildAudioCommitPayload(),
              let createPayload = try? Self.buildResponseCreatePayload() else {
            return
        }
        try? await client.send(.string(commitPayload))
        try? await client.send(.string(createPayload))
        continuation.yield(.stateChanged(.thinking))
    }

    public func sendVisualFrame(_ frame: RealtimeVisualFrame) async {
        guard !frame.jpegData.isEmpty else { return }
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected else { return nil }
            if !self.hasReceivedSessionReady {
                self.pendingVisualFrame = frame
                return nil
            }
            return self.webSocketClient
        }
        guard let client, let json = try? Self.buildVisualFrameItemPayload(frame: frame) else { return }
        try? await client.send(.string(json))
    }

    public func sendTextUtterance(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected else { return nil }
            if !self.hasReceivedSessionReady {
                self.pendingTextUtterances.append(trimmed)
                if self.pendingTextUtterances.count > 2 {
                    self.pendingTextUtterances.removeFirst(self.pendingTextUtterances.count - 2)
                }
                return nil
            }
            return self.webSocketClient
        }
        guard let client, let payloads = try? Self.buildTextUtterancePayloads(text: trimmed) else { return }
        for item in payloads {
            try? await client.send(.string(item))
        }
        continuation.yield(.stateChanged(.thinking))
    }

    public func sendToolResult(callID: String, outputJSON: String) async {
        guard let client = readySocket(),
              let outputPayload = try? Self.buildToolOutputItemPayload(callID: callID, outputJSON: outputJSON) else {
            return
        }
        try? await client.send(.string(outputPayload))
        let shouldTriggerResponseCreate: Bool = stateLock.withLock {
            inFlightOutputToolCallIDs.remove(callID)
            pendingToolResultCallIDs.remove(callID)
            if pendingToolResultCallIDs.isEmpty && inFlightOutputToolCallIDs.isEmpty && !responseInProgress {
                needsResponseCreateAfterTools = false
                return true
            }
            needsResponseCreateAfterTools = true
            return false
        }
        if shouldTriggerResponseCreate,
           let createPayload = try? Self.buildResponseCreatePayload() {
            try? await client.send(.string(createPayload))
        }
    }

    public func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async {
        if let visualFrame {
            await sendVisualFrame(visualFrame)
        }
        await sendTextUtterance(text)
    }

    public func interrupt() async {
        stateLock.withLock {
            self.resetResponseAndToolTrackingLocked()
        }
        continuation.yield(.interrupted)
        guard let client = readySocket(),
              let json = try? Self.encodeJSON(["type": "response.cancel"]) else { return }
        try? await client.send(.string(json))
    }

    public func disconnect() async {
        let (client, loop, pendingHandshake) = stateLock.withLock {
            () -> ((any RealtimeWebSocketClient)?, Task<Void, Never>?, CheckedContinuation<Void, Error>?) in
            self.isDisconnected = true
            self.hasReceivedSessionReady = false
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            let c = self.webSocketClient
            let l = self.receiveTask
            let h = self.handshakeContinuation
            self.webSocketClient = nil
            self.receiveTask = nil
            self.handshakeContinuation = nil
            self.resetResponseAndToolTrackingLocked()
            return (c, l, h)
        }
        pendingHandshake?.resume(throwing: CancellationError())
        loop?.cancel()
        client?.cancel(with: .normalClosure, reason: nil)
        continuation.yield(.stateChanged(.disconnected))
    }

    private func resetResponseAndToolTrackingLocked() {
        self.partialCallNames.removeAll()
        self.partialCallBuffers.removeAll()
        self.inFlightOutputToolCallIDs.removeAll()
        self.pendingToolResultCallIDs.removeAll()
        self.responseInProgress = false
        self.needsResponseCreateAfterTools = false
        self.uncommittedAudioBytes = 0
    }

    private func readySocket() -> (any RealtimeWebSocketClient)? {
        stateLock.withLock { (isDisconnected || !hasReceivedSessionReady) ? nil : webSocketClient }
    }

    private func finishHandshake(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = stateLock.withLock {
            if case .success = result {
                self.hasReceivedSessionReady = true
            }
            let c = self.handshakeContinuation
            self.handshakeContinuation = nil
            return c
        }
        guard let cont else { return }
        switch result {
        case .success:
            cont.resume(returning: ())
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }

    private func cleanupAfterHandshakeFailure(client: any RealtimeWebSocketClient) async {
        let loop: Task<Void, Never>? = stateLock.withLock {
            self.isDisconnected = true
            self.hasReceivedSessionReady = false
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            self.handshakeContinuation = nil
            if self.webSocketClient === client {
                self.webSocketClient = nil
            }
            let l = self.receiveTask
            self.receiveTask = nil
            return l
        }
        loop?.cancel()
        client.cancel(with: .normalClosure, reason: nil)
    }

    private func flushPendingPayloadsAfterHandshake() async {
        let (client, frame, texts) = stateLock.withLock {
            () -> ((any RealtimeWebSocketClient)?, RealtimeVisualFrame?, [String]) in
            guard !self.isDisconnected, self.hasReceivedSessionReady else { return (nil, nil, []) }
            let f = self.pendingVisualFrame
            let t = self.pendingTextUtterances
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            return (self.webSocketClient, f, t)
        }
        guard let client else { return }
        if let frame, let json = try? Self.buildVisualFrameItemPayload(frame: frame) {
            try? await client.send(.string(json))
        }
        for text in texts {
            if let payloads = try? Self.buildTextUtterancePayloads(text: text) {
                for item in payloads {
                    try? await client.send(.string(item))
                }
                continuation.yield(.stateChanged(.thinking))
            }
        }
    }

    private func runReceiveLoop(client: any RealtimeWebSocketClient) async {
        while !Task.isCancelled {
            do {
                let message = try await client.receive()
                let rawText: String?
                switch message {
                case .string(let s): rawText = s
                case .data(let d): rawText = String(data: d, encoding: .utf8)
                @unknown default: rawText = nil
                }
                guard let rawText else { continue }
                let (parsed, shouldSendDeferredResponseCreate) = stateLock.withLock { () -> ([RealtimeEvent], Bool) in
                    let type = Self.extractEventType(from: rawText)
                    switch type {
                    case "input_audio_buffer.speech_stopped", "input_audio_buffer.committed", "input_audio_buffer.cleared":
                        self.uncommittedAudioBytes = 0
                    case "response.created":
                        self.responseInProgress = true
                        self.uncommittedAudioBytes = 0
                        self.inFlightOutputToolCallIDs.removeAll()
                        self.pendingToolResultCallIDs.removeAll()
                        self.needsResponseCreateAfterTools = false
                    case "response.output_item.added":
                        if let callID = Self.extractAddedFunctionCallID(from: rawText) {
                            self.inFlightOutputToolCallIDs.insert(callID)
                        }
                    case "input_audio_buffer.speech_started", "response.cancelled", "response.failed":
                        self.resetResponseAndToolTrackingLocked()
                    default:
                        break
                    }
                    let events = Self.parseServerEvent(
                        rawText,
                        partialNames: &self.partialCallNames,
                        partialBuffers: &self.partialCallBuffers
                    )
                    if type == "response.function_call_arguments.done" {
                        if let doneID = Self.extractDoneFunctionCallID(from: rawText) {
                            self.inFlightOutputToolCallIDs.remove(doneID)
                        }
                        for e in events {
                            if case .actionCommitted(let cid, _) = e {
                                self.inFlightOutputToolCallIDs.remove(cid)
                                self.pendingToolResultCallIDs.insert(cid)
                            }
                        }
                    }
                    var triggerCreate = false
                    if type == "response.done" {
                        let status = Self.extractResponseStatus(from: rawText)
                        if let status, status != "completed" {
                            // 取消、失败或残缺响应：彻底清空挂起工具状态，避免永久阻塞后续轮次 response.create
                            self.resetResponseAndToolTrackingLocked()
                        } else {
                            self.responseInProgress = false
                            // 未闭合到 function_call_arguments.done 的输出项随 response.done 释放，防止死锁
                            self.inFlightOutputToolCallIDs.removeAll()
                            self.partialCallNames.removeAll()
                            self.partialCallBuffers.removeAll()
                            if self.needsResponseCreateAfterTools && self.pendingToolResultCallIDs.isEmpty {
                                self.needsResponseCreateAfterTools = false
                                triggerCreate = true
                            }
                        }
                    }
                    return (events, triggerCreate)
                }
                if shouldSendDeferredResponseCreate,
                   let createPayload = try? Self.buildResponseCreatePayload() {
                    try? await client.send(.string(createPayload))
                }
                for event in parsed {
                    let wasReady = stateLock.withLock { self.hasReceivedSessionReady }
                    if !wasReady {
                        if case .stateChanged(.listening) = event {
                            finishHandshake(with: .success(()))
                            continue
                        }
                        if case .error(let msg, _) = event {
                            finishHandshake(with: .failure(RealtimeTransportHandshakeError.rejected(
                                provider: "OpenAI Realtime",
                                detail: msg
                            )))
                            return
                        }
                    }
                    continuation.yield(event)
                }
            } catch {
                let (intentional, handshakeDone) = stateLock.withLock { (isDisconnected, hasReceivedSessionReady) }
                let reasonText = client.closeReason.flatMap { String(data: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let closeCodeValue = client.closeCode == .invalid ? nil : client.closeCode.rawValue

                if !handshakeDone {
                    let detail = (reasonText?.isEmpty == false) ? reasonText : error.localizedDescription
                    finishHandshake(with: .failure(RealtimeTransportHandshakeError.closedBeforeReady(
                        provider: "OpenAI Realtime",
                        closeCode: closeCodeValue,
                        reason: detail
                    )))
                } else if !intentional {
                    var msg = "OpenAI Realtime 连接断开"
                    if let closeCodeValue { msg += "（关闭码 \(closeCodeValue)）" }
                    if let reasonText, !reasonText.isEmpty {
                        msg += "：\(reasonText)"
                    } else {
                        msg += "：\(error.localizedDescription)"
                    }
                    continuation.yield(.error(msg, isFatal: true))
                    continuation.yield(.stateChanged(.failed))
                }
                break
            }
        }
    }

    private static func extractEventType(from rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return root["type"] as? String
    }

    private static func extractAddedFunctionCallID(from rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = root["item"] as? [String: Any],
              (item["type"] as? String) == "function_call" else {
            return nil
        }
        return item["call_id"] as? String
    }

    private static func extractDoneFunctionCallID(from rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return root["call_id"] as? String
    }

    private static func extractResponseStatus(from rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let status = response["status"] as? String else {
            return nil
        }
        return status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func encodeJSON(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
