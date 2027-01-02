import Foundation

// MARK: - Google Gemini Multimodal Live WebSocket 传输引擎（BidiGenerateContent）

/// 直连 Google Gemini Multimodal Live API WebSocket，复用 `UnifiedAIServiceStore` 中的 `.google` API Key：
/// - 上行：`16kHz PCM16` 实时音频流 + 按需节流 `JPEG` 画面帧（`realtimeInput.mediaChunks`）+ 激光笔文本上下文；
/// - 下行：`24kHz PCM16` 实时语音流 + 双向实时字幕 + 原生 Function Calling 绘图/课件指令 + 服务端 VAD 打断（`interrupted`）。
public final class GeminiLiveTransport: RealtimeSessionTransport, @unchecked Sendable {
    public let preferredInputSampleRate: Int = 16_000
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
    private var hasReceivedSetupComplete = false
    private var hasSentAudioSinceLastStreamEnd = false
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var pendingVisualFrame: RealtimeVisualFrame?
    private var pendingTextUtterances: [String] = []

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

    public static func buildWebSocketURL(baseURL: String, apiKey: String) throws -> URL {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = trimmedBase.isEmpty ? AIProtocolKind.google.defaultBaseURL : trimmedBase
        guard var components = URLComponents(string: effectiveBase),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw AIVisionClientError.invalidBaseURL(effectiveBase)
        }
        components.scheme = (scheme == "http" || scheme == "ws") ? "ws" : "wss"
        components.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        var queryItems = components.queryItems ?? []
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            queryItems.removeAll { $0.name == "key" }
            queryItems.append(URLQueryItem(name: "key", value: trimmedKey))
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw AIVisionClientError.invalidBaseURL(effectiveBase)
        }
        return url
    }

    public static func buildSetupPayload(config: RealtimeSessionConfig) throws -> String {
        let modelPath = config.model.hasPrefix("models/") ? config.model : "models/\(config.model)"
        var generationConfig: [String: Any] = [
            "responseModalities": config.enableVoicePlayback ? ["AUDIO"] : ["TEXT"]
        ]
        if config.enableVoicePlayback {
            let voiceName = config.voiceName ?? "Kore"
            generationConfig["speechConfig"] = [
                "voiceConfig": [
                    "prebuiltVoiceConfig": [
                        "voiceName": voiceName
                    ]
                ]
            ]
        }

        let declarations = RealtimeToolSchemaRegistry.geminiFunctionDeclarations(
            includeCoursewareTools: config.includeCoursewareTools
        )

        let setup: [String: Any] = [
            "setup": [
                "model": modelPath,
                "generationConfig": generationConfig,
                "systemInstruction": [
                    "parts": [
                        ["text": config.systemInstruction]
                    ]
                ],
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
                "tools": [
                    ["functionDeclarations": declarations]
                ]
            ]
        ]
        return try encodeJSON(setup)
    }

    public static func buildAudioChunkPayload(pcm16Data: Data, sampleRate: Int = 16_000) throws -> String {
        let payload: [String: Any] = [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "audio/pcm;rate=\(sampleRate)",
                        "data": pcm16Data.base64EncodedString()
                    ]
                ]
            ]
        ]
        return try encodeJSON(payload)
    }

    /// 构造 Gemini Live `realtimeInput.audioStreamEnd` 信号：
    /// 当用户说完指令后立即关闭麦克风（未暂停/未结束会话），主动通知服务端本段音频输入已结束，
    /// 避免服务端 VAD 因收不到后续静音帧而长期挂起不触发思考与工具调用。
    public static func buildAudioStreamEndPayload() throws -> String {
        let payload: [String: Any] = [
            "realtimeInput": [
                "audioStreamEnd": true
            ]
        ]
        return try encodeJSON(payload)
    }

    public static func buildVisualFramePayload(frame: RealtimeVisualFrame) throws -> String {
        let payload: [String: Any] = [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "image/jpeg",
                        "data": frame.jpegData.base64EncodedString()
                    ]
                ]
            ]
        ]
        return try encodeJSON(payload)
    }

    public static func buildClientTextPayload(text: String, turnComplete: Bool) throws -> String {
        let payload: [String: Any] = [
            "clientContent": [
                "turns": [
                    [
                        "role": "user",
                        "parts": [
                            ["text": text]
                        ]
                    ]
                ],
                "turnComplete": turnComplete
            ]
        ]
        return try encodeJSON(payload)
    }

    public static func buildToolResponsePayload(callID: String, name: String, outputJSON: String) throws -> String {
        try buildToolResponsesPayload(responses: [(callID: callID, name: name, outputJSON: outputJSON)])
    }

    /// 构造单条或多条聚合的 Gemini Live `toolResponse.functionResponses` 载荷（一次 `toolCall` 返回多个 `functionCalls` 时按原序统一打包回传）。
    public static func buildToolResponsesPayload(
        responses: [(callID: String, name: String, outputJSON: String)]
    ) throws -> String {
        let encodedResponses: [[String: Any]] = responses.map { item in
            let responseObject: Any
            if let data = item.outputJSON.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                responseObject = parsed
            } else {
                responseObject = ["status": "ok", "detail": item.outputJSON]
            }
            return [
                "id": item.callID,
                "name": item.name,
                "response": responseObject
            ]
        }
        let payload: [String: Any] = [
            "toolResponse": [
                "functionResponses": encodedResponses
            ]
        ]
        return try encodeJSON(payload)
    }

    /// 解析单条服务端下行 JSON 消息为 0~N 条统一 `RealtimeEvent`。
    public static func parseServerMessage(_ rawJSON: String) -> [RealtimeEvent] {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var out: [RealtimeEvent] = []

        if root["setupComplete"] != nil {
            out.append(.stateChanged(.listening))
        }

        if let errorObj = root["error"] as? [String: Any] {
            let msg = (errorObj["message"] as? String) ?? "Gemini Live 会话错误"
            out.append(.error(msg, isFatal: true))
            return out
        }

        if let serverContent = root["serverContent"] as? [String: Any] {
            if (serverContent["interrupted"] as? Bool) == true {
                out.append(.interrupted)
            }
            if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
               let rawText = inputTrans["text"] as? String,
               let validText = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                rawText,
                isOperationOrPlaybackActive: false
               ) {
                out.append(.userTranscript(text: validText, isFinal: false))
            }
            if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
               let text = outputTrans["text"] as? String, !text.isEmpty {
                out.append(.assistantTranscript(text: text, isFinal: false))
            }
            if let modelTurn = serverContent["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let inlineData = part["inlineData"] as? [String: Any],
                       let mime = (inlineData["mimeType"] as? String)?.lowercased(),
                       mime.contains("audio/pcm"),
                       let b64 = inlineData["data"] as? String,
                       let pcm = Data(base64Encoded: b64), !pcm.isEmpty {
                        let sampleRate = Self.extractRate(fromMime: mime) ?? 24_000
                        out.append(.audioOutputPCM(pcm, sampleRate: sampleRate))
                    }
                    if let text = part["text"] as? String, !text.isEmpty {
                        out.append(.assistantTranscript(text: text, isFinal: false))
                    }
                }
            }
            if (serverContent["turnComplete"] as? Bool) == true || (serverContent["generationComplete"] as? Bool) == true {
                out.append(.stateChanged(.listening))
            }
        }

        if let toolCall = root["toolCall"] as? [String: Any],
           let functionCalls = toolCall["functionCalls"] as? [[String: Any]] {
            for call in functionCalls {
                let callID = (call["id"] as? String) ?? UUID().uuidString
                guard let name = call["name"] as? String else { continue }
                let args = (call["args"] as? [String: Any]) ?? [:]
                if let action = RealtimeToolSchemaRegistry.parseAction(
                    toolName: name,
                    arguments: args,
                    commandID: callID
                ) {
                    out.append(.actionCommitted(callID: callID, action: action))
                }
            }
        }

        return out
    }

    // MARK: - 连接与收发生命周期（严格等待 setupComplete，握手前严禁发送 realtimeInput）

    public func connect() async throws {
        let url = try Self.buildWebSocketURL(baseURL: config.baseURL, apiKey: config.apiKey)
        var request = URLRequest(url: url)
        request.timeoutInterval = max(10, config.handshakeTimeoutSeconds + 6)
        if !config.apiKey.isEmpty {
            request.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        }

        continuation.yield(.stateChanged(.connecting))
        let client: any RealtimeWebSocketClient = socketFactory?(request)
            ?? URLSessionWebSocketClientAdapter(task: session.webSocketTask(with: request))

        stateLock.withLock {
            self.isDisconnected = false
            self.hasReceivedSetupComplete = false
            self.hasSentAudioSinceLastStreamEnd = false
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            self.pendingToolNames.removeAll()
            self.pendingToolBatches.removeAll()
            self.cancelledToolCallIDs.removeAll()
            self.webSocketClient = client
        }
        client.resume()

        let setupJSON = try Self.buildSetupPayload(config: config)
        do {
            try await client.send(.string(setupJSON))
        } catch {
            await cleanupAfterHandshakeFailure(client: client)
            throw RealtimeTransportHandshakeError.rejected(
                provider: "Gemini Live",
                detail: error.localizedDescription
            )
        }

        // 先启动接收循环，再严格挂起等待 setupComplete（带 handshakeTimeoutSeconds 超时保护）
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
                with: .failure(RealtimeTransportHandshakeError.timeout(provider: "Gemini Live", seconds: timeoutSeconds))
            )
        }

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let alreadyReady = stateLock.withLock { () -> Bool in
                    if self.hasReceivedSetupComplete {
                        return true
                    }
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
        guard !pcm16Data.isEmpty else { return }
        // 严格闸门：在 setupComplete 到达之前绝不发送 realtimeInput 音频流
        guard let client = readySocket() else { return }
        guard let json = try? Self.buildAudioChunkPayload(pcm16Data: pcm16Data, sampleRate: sampleRate) else { return }
        do {
            try await client.send(.string(json))
            stateLock.withLock {
                if !self.isDisconnected, self.webSocketClient === client {
                    self.hasSentAudioSinceLastStreamEnd = true
                }
            }
        } catch {
            return
        }
    }

    public func finishAudioInputTurn() async {
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected,
                  self.hasReceivedSetupComplete,
                  self.hasSentAudioSinceLastStreamEnd else {
                return nil
            }
            self.hasSentAudioSinceLastStreamEnd = false
            return self.webSocketClient
        }
        guard let client,
              let json = try? Self.buildAudioStreamEndPayload() else {
            return
        }
        try? await client.send(.string(json))
        continuation.yield(.stateChanged(.thinking))
    }

    public func sendVisualFrame(_ frame: RealtimeVisualFrame) async {
        guard !frame.jpegData.isEmpty else { return }
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected else { return nil }
            if !self.hasReceivedSetupComplete {
                // 握手未完成前只暂存最新一帧，绝不提前发给 WebSocket
                self.pendingVisualFrame = frame
                return nil
            }
            return self.webSocketClient
        }
        guard let client else { return }
        await sendVisualFrameImmediate(frame, over: client)
    }

    public func sendTextUtterance(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let client: (any RealtimeWebSocketClient)? = stateLock.withLock {
            guard !self.isDisconnected else { return nil }
            if !self.hasReceivedSetupComplete {
                self.pendingTextUtterances.append(trimmed)
                if self.pendingTextUtterances.count > 2 {
                    self.pendingTextUtterances.removeFirst(self.pendingTextUtterances.count - 2)
                }
                return nil
            }
            return self.webSocketClient
        }
        guard let client else { return }
        guard let json = try? Self.buildClientTextPayload(text: trimmed, turnComplete: true) else { return }
        try? await client.send(.string(json))
        continuation.yield(.stateChanged(.thinking))
    }

    public func sendToolResult(callID: String, outputJSON: String) async {
        guard let client = readySocket() else { return }
        let readyResponses: [(callID: String, name: String, outputJSON: String)]? = stateLock.withLock {
            if cancelledToolCallIDs.remove(callID) != nil {
                pendingToolNames.removeValue(forKey: callID)
                return nil
            }
            let name = pendingToolNames.removeValue(forKey: callID) ?? "canvas_action"
            if let batchIdx = pendingToolBatches.firstIndex(where: { $0.orderedIDs.contains(callID) }) {
                pendingToolBatches[batchIdx].collected[callID] = (name: name, outputJSON: outputJSON)
                let batch = pendingToolBatches[batchIdx]
                if batch.orderedIDs.allSatisfy({ batch.collected[$0] != nil }) {
                    pendingToolBatches.remove(at: batchIdx)
                    return batch.orderedIDs.compactMap { id in
                        batch.collected[id].map { (callID: id, name: $0.name, outputJSON: $0.outputJSON) }
                    }
                }
                return nil
            }
            return [(callID: callID, name: name, outputJSON: outputJSON)]
        }
        guard let readyResponses, !readyResponses.isEmpty,
              let json = try? Self.buildToolResponsesPayload(responses: readyResponses) else {
            return
        }
        try? await client.send(.string(json))
    }

    public func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async {
        if let visualFrame {
            await sendVisualFrame(visualFrame)
        }
        await sendTextUtterance(text)
    }

    public func interrupt() async {
        // Gemini Live 会在收到新语音时自动服务端打断；客户端侧同步清空在途工具批次并通知音频播放层立即清缓冲。
        stateLock.withLock {
            self.hasSentAudioSinceLastStreamEnd = false
            self.clearPendingToolStateForInterruptLocked()
        }
        continuation.yield(.interrupted)
    }

    public func disconnect() async {
        let (client, loop, pendingHandshake) = stateLock.withLock {
            () -> ((any RealtimeWebSocketClient)?, Task<Void, Never>?, CheckedContinuation<Void, Error>?) in
            self.isDisconnected = true
            self.hasReceivedSetupComplete = false
            self.hasSentAudioSinceLastStreamEnd = false
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            let c = self.webSocketClient
            let l = self.receiveTask
            let h = self.handshakeContinuation
            self.webSocketClient = nil
            self.receiveTask = nil
            self.handshakeContinuation = nil
            self.pendingToolNames.removeAll()
            self.pendingToolBatches.removeAll()
            self.cancelledToolCallIDs.removeAll()
            return (c, l, h)
        }
        pendingHandshake?.resume(throwing: CancellationError())
        loop?.cancel()
        client?.cancel(with: .normalClosure, reason: nil)
        continuation.yield(.stateChanged(.disconnected))
    }

    // MARK: - 内部接收循环与握手状态机

    private struct PendingToolBatch {
        var orderedIDs: [String]
        var collected: [String: (name: String, outputJSON: String)] = [:]
    }

    private var pendingToolNames: [String: String] = [:]
    private var pendingToolBatches: [PendingToolBatch] = []
    private var cancelledToolCallIDs: Set<String> = []

    private func recordCancelledIDsLocked(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        if cancelledToolCallIDs.count > 128 {
            cancelledToolCallIDs.removeAll(keepingCapacity: true)
        }
        for id in ids {
            cancelledToolCallIDs.insert(id)
        }
    }

    private func clearPendingToolStateForInterruptLocked() {
        var droppedIDs = Array(pendingToolNames.keys)
        for batch in pendingToolBatches {
            for id in batch.orderedIDs where batch.collected[id] == nil {
                droppedIDs.append(id)
            }
        }
        recordCancelledIDsLocked(droppedIDs)
        pendingToolNames.removeAll()
        pendingToolBatches.removeAll()
    }

    private func readySocket() -> (any RealtimeWebSocketClient)? {
        stateLock.withLock { (isDisconnected || !hasReceivedSetupComplete) ? nil : webSocketClient }
    }

    private func finishHandshake(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = stateLock.withLock {
            if case .success = result {
                self.hasReceivedSetupComplete = true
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
            self.hasReceivedSetupComplete = false
            self.hasSentAudioSinceLastStreamEnd = false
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
            guard !self.isDisconnected, self.hasReceivedSetupComplete else { return (nil, nil, []) }
            let f = self.pendingVisualFrame
            let t = self.pendingTextUtterances
            self.pendingVisualFrame = nil
            self.pendingTextUtterances.removeAll()
            return (self.webSocketClient, f, t)
        }
        guard let client else { return }
        if let frame {
            await sendVisualFrameImmediate(frame, over: client)
        }
        for utterance in texts {
            if let json = try? Self.buildClientTextPayload(text: utterance, turnComplete: true) {
                try? await client.send(.string(json))
                continuation.yield(.stateChanged(.thinking))
            }
        }
    }

    private func sendVisualFrameImmediate(_ frame: RealtimeVisualFrame, over client: any RealtimeWebSocketClient) async {
        if let frameJSON = try? Self.buildVisualFramePayload(frame: frame) {
            try? await client.send(.string(frameJSON))
        }
        if let meta = frame.laserMetadata {
            let note = "[屏幕与激光笔定位更新] \(meta.toCompactPromptJSON())"
            if let textJSON = try? Self.buildClientTextPayload(text: note, turnComplete: false) {
                try? await client.send(.string(textJSON))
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

                let isSetupComplete = Self.containsSetupComplete(rawText)
                if isSetupComplete {
                    finishHandshake(with: .success(()))
                }

                let parsed = Self.parseServerMessage(rawText)
                let handshakeCompleted = stateLock.withLock { self.hasReceivedSetupComplete }

                // 处理 Gemini Live 服务端下发的 toolCallCancellation：
                // 裁剪已取消的 callID；若同批次剩余未取消的调用已全部完成，则立即冲刷回传，防止整批永久挂起。
                let cancelledIDs = Self.extractCancelledToolCallIDs(from: rawText)
                if !cancelledIDs.isEmpty {
                    let flushedBatches: [[(callID: String, name: String, outputJSON: String)]] = stateLock.withLock {
                        let cancelSet = Set(cancelledIDs)
                        self.recordCancelledIDsLocked(cancelledIDs)
                        for id in cancelSet {
                            self.pendingToolNames.removeValue(forKey: id)
                        }
                        var readyToFlush: [[(callID: String, name: String, outputJSON: String)]] = []
                        var remainingBatches: [PendingToolBatch] = []
                        for var batch in self.pendingToolBatches {
                            batch.orderedIDs.removeAll { cancelSet.contains($0) }
                            for id in cancelSet {
                                batch.collected.removeValue(forKey: id)
                            }
                            if batch.orderedIDs.isEmpty {
                                continue
                            }
                            if batch.orderedIDs.allSatisfy({ batch.collected[$0] != nil }) {
                                let responses = batch.orderedIDs.compactMap { id in
                                    batch.collected[id].map { (callID: id, name: $0.name, outputJSON: $0.outputJSON) }
                                }
                                if !responses.isEmpty {
                                    readyToFlush.append(responses)
                                }
                            } else {
                                remainingBatches.append(batch)
                            }
                        }
                        self.pendingToolBatches = remainingBatches
                        return readyToFlush
                    }
                    for batch in flushedBatches {
                        if let json = try? Self.buildToolResponsesPayload(responses: batch) {
                            try? await client.send(.string(json))
                        }
                    }
                }

                // 服务端 VAD 触发 barge-in 或已开始产出本轮回复/工具调用：重置待结束音频标记，避免后续静音重复发送 audioStreamEnd
                let serverStartedOrFinishedTurn = parsed.contains { event in
                    switch event {
                    case .interrupted, .audioOutputPCM, .assistantTranscript, .actionCommitted:
                        return true
                    case .stateChanged(.listening):
                        return !isSetupComplete
                    default:
                        return false
                    }
                }
                if serverStartedOrFinishedTurn {
                    stateLock.withLock {
                        self.hasSentAudioSinceLastStreamEnd = false
                    }
                }
                if parsed.contains(where: { if case .interrupted = $0 { return true }; return false }) {
                    stateLock.withLock {
                        self.clearPendingToolStateForInterruptLocked()
                    }
                }

                // 登记同条消息中到达的多条 functionCalls 批次，保证按原序收集完毕后打包为单个 toolResponse 发回 Gemini
                let committedBatch: [(callID: String, toolName: String)] = parsed.compactMap { event in
                    if case .actionCommitted(let callID, let action) = event {
                        return (callID, action.toolName)
                    }
                    return nil
                }
                if !committedBatch.isEmpty {
                    stateLock.withLock {
                        for item in committedBatch {
                            cancelledToolCallIDs.remove(item.callID)
                            pendingToolNames[item.callID] = item.toolName
                        }
                        if committedBatch.count > 1 {
                            pendingToolBatches.append(PendingToolBatch(orderedIDs: committedBatch.map(\.callID)))
                        }
                    }
                }

                for event in parsed {
                    if case .error(let msg, _) = event, !handshakeCompleted {
                        finishHandshake(with: .failure(RealtimeTransportHandshakeError.rejected(
                            provider: "Gemini Live",
                            detail: msg
                        )))
                        return
                    }
                    if !isSetupComplete {
                        continuation.yield(event)
                    } else if case .stateChanged(.listening) = event {
                        // connect() 返回后统一发出 .connected -> .listening，避免重复抖动
                        continue
                    } else {
                        continuation.yield(event)
                    }
                }
            } catch {
                let (intentional, handshakeDone) = stateLock.withLock { (isDisconnected, hasReceivedSetupComplete) }
                let reasonText = client.closeReason.flatMap { String(data: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let closeCodeValue = client.closeCode == .invalid ? nil : client.closeCode.rawValue

                if !handshakeDone {
                    let detail = (reasonText?.isEmpty == false) ? reasonText : error.localizedDescription
                    finishHandshake(with: .failure(RealtimeTransportHandshakeError.closedBeforeReady(
                        provider: "Gemini Live",
                        closeCode: closeCodeValue,
                        reason: detail
                    )))
                } else if !intentional {
                    var msg = "Gemini Live 连接已断开"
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

    public static func extractCancelledToolCallIDs(from rawJSON: String) -> [String] {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cancellation = root["toolCallCancellation"] as? [String: Any],
              let ids = cancellation["ids"] as? [String] else {
            return []
        }
        return ids.filter { !$0.isEmpty }
    }

    private static func containsSetupComplete(_ rawJSON: String) -> Bool {
        guard let data = rawJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return root["setupComplete"] != nil
    }

    private static func extractRate(fromMime mime: String) -> Int? {
        guard let range = mime.range(of: "rate=") else { return nil }
        let suffix = mime[range.upperBound...]
        let digits = suffix.prefix { $0.isNumber }
        return Int(digits)
    }

    private static func encodeJSON(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
