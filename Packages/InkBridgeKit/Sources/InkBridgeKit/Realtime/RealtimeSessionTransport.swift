import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation

// MARK: - 实时多模态语音会话核心协议与事件定义

/// 实时语音通道连接状态。
public enum RealtimeConnectionState: String, Equatable, Sendable {
    case idle
    case connecting
    case connected
    case listening
    case thinking
    case speaking
    case reconnecting
    case disconnected
    case failed
}

/// 激光笔上下文元数据（随视觉关键帧一起下发，告知模型圈选/指向区域与推荐落笔空白区）。
public struct RealtimeLaserContextMetadata: Codable, Hashable, Sendable {
    public enum GestureKind: String, Codable, Hashable, Sendable {
        case circle
        case underline
        case point
        case freehand
    }

    public var gestureKind: GestureKind
    public var laserBox: RealtimeNormRect
    public var suggestedWriteZone: RealtimeNormRect
    public var pageOrSceneKey: String?
    public var structuredSnippet: String?

    public init(
        gestureKind: GestureKind,
        laserBox: RealtimeNormRect,
        suggestedWriteZone: RealtimeNormRect,
        pageOrSceneKey: String? = nil,
        structuredSnippet: String? = nil
    ) {
        self.gestureKind = gestureKind
        self.laserBox = laserBox
        self.suggestedWriteZone = suggestedWriteZone
        self.pageOrSceneKey = pageOrSceneKey
        self.structuredSnippet = structuredSnippet
    }

    public func toCompactPromptJSON(compact: Bool = false) -> String {
        var dict: [String: Any] = [
            "laser_kind": gestureKind.rawValue,
            "laser_box_1000": [
                "x": Int((laserBox.x * 1000).rounded()),
                "y": Int((laserBox.y * 1000).rounded()),
                "w": Int((laserBox.width * 1000).rounded()),
                "h": Int((laserBox.height * 1000).rounded())
            ],
            "suggested_write_zone_1000": [
                "x": Int((suggestedWriteZone.x * 1000).rounded()),
                "y": Int((suggestedWriteZone.y * 1000).rounded()),
                "w": Int((suggestedWriteZone.width * 1000).rounded()),
                "h": Int((suggestedWriteZone.height * 1000).rounded())
            ]
        ]
        if let key = pageOrSceneKey, !key.isEmpty { dict["scene"] = key }
        if let snippet = structuredSnippet, !snippet.isEmpty {
            dict["context"] = RealtimePromptContext.snippet(snippet, compact: compact)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

/// 上行给实时多模态模型的画面关键帧载荷（JPEG + 视口尺寸 + 可选激光笔定位元数据）。
public struct RealtimeVisualFrame: Equatable, Sendable {
    public var jpegData: Data
    public var viewportSize: CGSize
    public var capturedAt: Date
    public var laserMetadata: RealtimeLaserContextMetadata?
    public var pageOrSceneKey: String?

    public init(
        jpegData: Data,
        viewportSize: CGSize,
        capturedAt: Date = Date(),
        laserMetadata: RealtimeLaserContextMetadata? = nil,
        pageOrSceneKey: String? = nil
    ) {
        self.jpegData = jpegData
        self.viewportSize = viewportSize
        self.capturedAt = capturedAt
        self.laserMetadata = laserMetadata
        self.pageOrSceneKey = pageOrSceneKey
    }
}

/// 实时语音会话连接配置（由 `UnifiedAIServiceStore` 解析注入，严禁打印密钥）。
public struct RealtimeSessionConfig: Equatable, Sendable {
    public var profileID: UUID?
    public var transportKind: AIRealtimeVoiceTransportKind
    public var protocolKind: AIProtocolKind
    public var baseURL: String
    public var authMode: AIAuthMode
    public var generationPath: String?
    public var model: String
    public var fallbackModel: String?
    public var apiKey: String
    public var thinkingEffort: AIRealtimeThinkingEffort
    public var voiceName: String?
    /// 保留用户在设置页选择的原始音色标识（用于流式神经 TTS 与端侧系统音色精准路由）。
    public var ttsVoiceSelection: String?
    public var enableVoicePlayback: Bool
    /// 显式控制是否允许调用付费云端神经 TTS（Gemini / OpenAI / DeepSeek）；默认 `false` 保证零 API 扣费。
    public var allowPaidCloudTTS: Bool
    /// 从统一 AI 服务商池中只读发现的可用云端 TTS 备选凭据（仅在 `allowPaidCloudTTS == true` 时启用）。
    public var cloudTTSCredentials: [NeuralTTSCredential]
    /// 是否默认优先使用免费离线本地 NeuTTS Mini 1 神经人声（模型就绪时零网络零扣费直出 24kHz PCM）。
    public var preferLocalNeuTTS: Bool
    /// 首选本地 NeuTTS 音色 ID（例如 `"neutts:lin"` / `"neutts:jun"` / `"neutts:wei"`）。
    public var preferredNeuTTSVoiceID: String?
    /// 当本地语音模型尚未下载或合成失败时，是否优雅回退至系统语音。
    public var fallbackToSystemVoiceWhenLocalTTSMissing: Bool
    public var enableBargeIn: Bool
    public var showSubtitles: Bool
    public var includeCoursewareTools: Bool
    public var handshakeTimeoutSeconds: TimeInterval
    public var systemInstruction: String

    public init(
        profileID: UUID? = nil,
        transportKind: AIRealtimeVoiceTransportKind,
        protocolKind: AIProtocolKind,
        baseURL: String,
        authMode: AIAuthMode = .auto,
        generationPath: String? = nil,
        model: String,
        fallbackModel: String? = nil,
        apiKey: String,
        thinkingEffort: AIRealtimeThinkingEffort = .off,
        voiceName: String? = nil,
        ttsVoiceSelection: String? = nil,
        enableVoicePlayback: Bool = false,
        allowPaidCloudTTS: Bool = false,
        cloudTTSCredentials: [NeuralTTSCredential] = [],
        preferLocalNeuTTS: Bool = true,
        preferredNeuTTSVoiceID: String? = nil,
        fallbackToSystemVoiceWhenLocalTTSMissing: Bool = true,
        enableBargeIn: Bool = true,
        showSubtitles: Bool = true,
        includeCoursewareTools: Bool = false,
        handshakeTimeoutSeconds: TimeInterval = 4.0,
        systemInstruction: String? = nil
    ) {
        self.profileID = profileID
        self.transportKind = transportKind
        self.protocolKind = protocolKind
        self.baseURL = baseURL
        self.authMode = authMode
        self.generationPath = generationPath
        self.model = model
        self.fallbackModel = fallbackModel
        self.apiKey = apiKey
        self.thinkingEffort = thinkingEffort
        self.voiceName = voiceName
        self.ttsVoiceSelection = ttsVoiceSelection ?? voiceName
        self.enableVoicePlayback = enableVoicePlayback
        self.allowPaidCloudTTS = allowPaidCloudTTS
        self.cloudTTSCredentials = cloudTTSCredentials
        self.preferLocalNeuTTS = preferLocalNeuTTS
        self.preferredNeuTTSVoiceID = preferredNeuTTSVoiceID
        self.fallbackToSystemVoiceWhenLocalTTSMissing = fallbackToSystemVoiceWhenLocalTTSMissing
        self.enableBargeIn = enableBargeIn
        self.showSubtitles = showSubtitles
        self.includeCoursewareTools = includeCoursewareTools
        self.handshakeTimeoutSeconds = max(0.05, handshakeTimeoutSeconds)
        self.systemInstruction = systemInstruction
            ?? RealtimeToolSchemaRegistry.systemInstruction(
                includeCoursewareTools: includeCoursewareTools,
                enableVoicePlayback: enableVoicePlayback
            )
    }
}

/// 原生实时 WebSocket 握手错误（触发客户端自动无感降级到 `StreamingVoiceFallbackTransport`）。
public enum RealtimeTransportHandshakeError: Error, Equatable, Sendable, LocalizedError {
    case timeout(provider: String, seconds: TimeInterval)
    case rejected(provider: String, detail: String)
    case closedBeforeReady(provider: String, closeCode: Int?, reason: String?)

    public var errorDescription: String? {
        switch self {
        case .timeout(let provider, let seconds):
            return "\(provider) 实时通道握手超时（\(String(format: "%.1f", seconds)) 秒未收到就绪确认）"
        case .rejected(let provider, let detail):
            return "\(provider) 实时通道拒绝握手：\(detail)"
        case .closedBeforeReady(let provider, let code, let reason):
            var parts = ["\(provider) 实时通道在握手完成前断开"]
            if let code, code > 0 { parts.append("关闭码 \(code)") }
            if let reason, !reason.isEmpty { parts.append(reason) }
            return parts.joined(separator: "：")
        }
    }
}

/// 可注入的 WebSocket 客户端抽象（生产环境直连 `URLSessionWebSocketTask`，单元测试可注入模拟端验证握手闸门与超时降级）。
public protocol RealtimeWebSocketClient: AnyObject, Sendable {
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    var closeReason: Data? { get }
    func resume()
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

/// 包装原生 `URLSessionWebSocketTask` 的默认客户端实现。
public final class URLSessionWebSocketClientAdapter: RealtimeWebSocketClient, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    public var closeCode: URLSessionWebSocketTask.CloseCode { task.closeCode }
    public var closeReason: Data? { task.closeReason }

    public func resume() { task.resume() }

    public func send(_ message: URLSessionWebSocketTask.Message) async throws {
        try await task.send(message)
    }

    public func receive() async throws -> URLSessionWebSocketTask.Message {
        try await task.receive()
    }

    public func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        task.cancel(with: closeCode, reason: reason)
    }
}

public typealias RealtimeWebSocketClientFactory = @Sendable (URLRequest) -> any RealtimeWebSocketClient

/// 实时多模态传输层下行事件流。
public enum RealtimeEvent: Equatable, Sendable {
    case stateChanged(RealtimeConnectionState)
    /// 下行原始 16-bit Little-Endian 单声道 PCM 音频块（Gemini Live / OpenAI Realtime 均为 24kHz）。
    case audioOutputPCM(Data, sampleRate: Int)
    /// 用户口述实时/最终转写字幕。
    case userTranscript(text: String, isFinal: Bool)
    /// AI 语音/文字回复实时字幕。
    case assistantTranscript(text: String, isFinal: Bool)
    /// 通用流式兜底模式产出的短语音播报文本（由端侧 `AVSpeechSynthesizer` 朗读）。
    case speakFallbackText(String)
    /// 工具参数尚未闭合前的增量预览事件（驱动 Staging 动画层提前起笔）。
    case actionPreview(commandID: String, toolName: String, partialArguments: String)
    /// 已完整闭合的可执行工具指令（立即合成原生 `PKStroke` 或驱动课件工坊）。
    case actionCommitted(callID: String, action: RealtimeCanvasAction)
    /// 服务端检测到用户插话（Barge-In），客户端必须立即清空播音缓冲。
    case interrupted
    /// 非致命警告或致命错误。
    case error(String, isFatal: Bool)
}

/// 全双工实时语音多模态传输层统一协议（Gemini Live / OpenAI Realtime / 通用流式兜底三引擎共用）。
public protocol RealtimeSessionTransport: AnyObject, Sendable {
    /// 上行 PCM 采样率（Gemini Live: 16000Hz，OpenAI Realtime: 24000Hz，兜底通道: 16000Hz）。
    var preferredInputSampleRate: Int { get }
    /// 是否需要原生 PCM 音频流直传（`false` 时表示由端侧流式语音识别喂入 `sendTextUtterance`）。
    var consumesRawAudioStream: Bool { get }
    /// 统一事件流。
    var events: AsyncStream<RealtimeEvent> { get }

    func connect() async throws
    func sendAudioPCM(_ pcm16Data: Data, sampleRate: Int) async
    func sendVisualFrame(_ frame: RealtimeVisualFrame) async
    func sendTextUtterance(_ text: String) async
    func sendToolResult(callID: String, outputJSON: String) async
    /// 向模型回传流水线执行回执与最新视觉观察帧，驱动多轮 Observe-Act-Verify 循环。
    func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async
    /// 通知传输层用户已主动静音麦克风（会话未暂停/未结束）：
    /// 原生全双工通道按协议告知服务端结束本轮语音输入并触发思考（如 Gemini `audioStreamEnd` / OpenAI `input_audio_buffer.commit`），
    /// 严禁取消或中断已在途的思考、工具调用与多步流水线。
    func finishAudioInputTurn() async
    func interrupt() async
    func disconnect() async
}

public extension RealtimeSessionTransport {
    func sendObservationTurn(text: String, visualFrame: RealtimeVisualFrame?) async {
        if let visualFrame {
            await sendVisualFrame(visualFrame)
        }
        await sendTextUtterance(text)
    }

    func finishAudioInputTurn() async {}
}

/// 实时传输层工厂：根据 `UnifiedAIServiceStore` 自动组装最优传输引擎。
public enum RealtimeTransportFactory {
    @MainActor
    public static func resolveConfig(
        from store: UnifiedAIServiceStore,
        includeCoursewareTools: Bool = false
    ) throws -> RealtimeSessionConfig {
        guard let profile = store.resolvedRealtimeVoiceProfile() else {
            throw UnifiedAIServiceError.missingAPIKey("实时语音模型")
        }
        let apiKey: String
        if profile.auth == .none {
            apiKey = ""
        } else {
            let loaded = (try? store.loadAPIKey(for: profile.id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let allowLoopbackNoKey = UnifiedAIServiceStore.isLoopbackURL(profile.baseURL)
                && (profile.provider == .openai || profile.provider == .ollama || profile.provider == .responses)
            if loaded.isEmpty && !allowLoopbackNoKey {
                throw UnifiedAIServiceError.missingAPIKey(profile.name)
            }
            apiKey = loaded
        }
        let model = store.resolvedRealtimeVoiceModel(for: profile)
        let transportKind = store.resolvedRealtimeVoiceTransport(for: profile, model: model)
        let fallbackModel = store.resolvedStreamingFallbackModel(for: profile)
        let binding = store.bindings.realtimeVoice
        let localVoice = store.bindings.localVoice
        // 原生全双工通道严格传入该协议合法的预置音色名，避免把 `system:auto` 或跨服务商前缀透传给 WebSocket 握手
        let wireVoiceName: String?
        switch transportKind {
        case .geminiLive:
            wireVoiceName = NeuralTTSVoiceSelection.sanitizedGeminiLiveVoice(from: binding.voiceName)
        case .openAIRealtime:
            wireVoiceName = NeuralTTSVoiceSelection.sanitizedOpenAIRealtimeVoice(from: binding.voiceName)
        case .streamingFallback, .auto:
            wireVoiceName = binding.voiceName
        }
        // 严格零扣费保护：仅当用户主动开启 allowPaidCloudTTS 时才从统一 AI 池只读收集云端 TTS 凭据
        let cloudTTSCredentials = binding.allowPaidCloudTTS
            ? resolveCloudTTSCredentials(from: store, preferredProfileID: profile.id)
            : []
        return RealtimeSessionConfig(
            profileID: profile.id,
            transportKind: transportKind,
            protocolKind: profile.provider,
            baseURL: profile.baseURL,
            authMode: profile.auth,
            generationPath: profile.generationPath,
            model: model,
            fallbackModel: fallbackModel,
            apiKey: apiKey,
            thinkingEffort: binding.thinkingEffort,
            voiceName: wireVoiceName,
            ttsVoiceSelection: binding.voiceName,
            enableVoicePlayback: binding.enableVoicePlayback,
            allowPaidCloudTTS: binding.allowPaidCloudTTS,
            cloudTTSCredentials: cloudTTSCredentials,
            preferLocalNeuTTS: localVoice.preferLocalNeuTTS,
            preferredNeuTTSVoiceID: localVoice.preferredNeuTTSVoiceID,
            fallbackToSystemVoiceWhenLocalTTSMissing: localVoice.fallbackToSystemVoiceWhenModelMissing,
            enableBargeIn: binding.enableBargeIn,
            showSubtitles: binding.showSubtitles,
            includeCoursewareTools: includeCoursewareTools
        )
    }

    /// 只读扫描统一 AI 服务商池中已就绪的云端神经 TTS 备选凭据（严格不修改任何 Keychain 与配置）。
    /// 即使当前 Skydive 推理模型选用 Kimi（如 `k3.2-flash`），在用户开启付费 API 语音后也能自动复用池中已配好的 Gemini / OpenAI / DeepSeek 密钥。
    @MainActor
    public static func resolveCloudTTSCredentials(
        from store: UnifiedAIServiceStore,
        preferredProfileID: UUID? = nil
    ) -> [NeuralTTSCredential] {
        collectCloudTTSCredentials(profiles: store.profiles, preferredProfileID: preferredProfileID) {
            try? store.loadAPIKey(for: $0.id)
        }
    }

    /// 讲题预合成须先确认付费授权。实时语音未显式绑定时，方案就绪检查也在后台完成。
    @MainActor
    public static func resolveLessonCloudTTSCredentials(
        from store: UnifiedAIServiceStore
    ) async -> [NeuralTTSCredential] {
        guard store.bindings.realtimeVoice.allowPaidCloudTTS, !Task.isCancelled else { return [] }
        let profiles = store.profiles
        let selection = store.realtimeVoiceSelection()
        return await store.withLessonKeychain { keychain in
            // 只保存本次首选方案的读取结果。其余检查过的账户都没有密钥，无需在遍历时重读。
            var checked = Set<UUID>()
            var preferredKey: String?
            let preferred = selection.candidates.first { profile in
                guard !Task.isCancelled else { return false }
                if profile.auth == .none { return true }
                checked.insert(profile.id)
                guard let key = try? keychain.loadAPIKey(for: profile.keychainAccount),
                      !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                preferredKey = key
                return true
            } ?? selection.fallback
            guard !Task.isCancelled else { return nil }
            return collectCloudTTSCredentials(profiles: profiles, preferredProfileID: preferred?.id) { profile in
                guard !Task.isCancelled else { return nil }
                if checked.contains(profile.id) { return profile.id == preferred?.id ? preferredKey : nil }
                return try? keychain.loadAPIKey(for: profile.keychainAccount)
            }
        } ?? []
    }

    private static func collectCloudTTSCredentials(
        profiles: [AIServiceProfile],
        preferredProfileID: UUID?,
        loadKey: (AIServiceProfile) -> String?
    ) -> [NeuralTTSCredential] {
        let enabled = profiles.filter(\.isEnabled)
        let pool = enabled.isEmpty ? profiles : enabled
        var out: [NeuralTTSCredential] = []
        var seenKeys = Set<String>()

        // 优先检查当前绑定服务商，再依次扫描全池，按 Gemini > OpenAI > DeepSeek 排序
        let orderedProfiles: [AIServiceProfile] = {
            guard let preferredProfileID,
                  let preferred = pool.first(where: { $0.id == preferredProfileID }) else {
                return pool
            }
            return [preferred] + pool.filter { $0.id != preferredProfileID }
        }()

        for item in orderedProfiles {
            let mappedProvider: NeuralTTSProviderKind?
            switch item.provider {
            case .google:
                mappedProvider = .gemini
            case .openai, .responses:
                mappedProvider = NeuralTTSCredential.isTTSCapableOpenAIEndpoint(baseURL: item.baseURL) ? .openAI : nil
            case .deepseek:
                mappedProvider = .deepSeek
            default:
                mappedProvider = nil
            }
            guard let ttsProvider = mappedProvider else { continue }

            let key: String
            if item.auth == .none {
                key = ""
            } else {
                let loaded = loadKey(item)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let allowLoopback = UnifiedAIServiceStore.isLoopbackURL(item.baseURL)
                guard !loaded.isEmpty || allowLoopback else { continue }
                key = loaded
            }

            let canonical = UnifiedAIServiceStore.canonicalBaseURL(item.baseURL, provider: item.provider)
            let dedupeKey = "\(ttsProvider.rawValue)|\(canonical)"
            guard seenKeys.insert(dedupeKey).inserted else { continue }

            let credential = NeuralTTSCredential(
                profileID: item.id,
                profileName: item.name,
                provider: ttsProvider,
                baseURL: item.baseURL.isEmpty ? item.provider.defaultBaseURL : item.baseURL,
                apiKey: key,
                authMode: item.auth
            )
            if credential.isUsable {
                out.append(credential)
            }
        }

        let priority: [NeuralTTSProviderKind: Int] = [.gemini: 0, .openAI: 1, .deepSeek: 2]
        return out.sorted { lhs, rhs in
            (priority[lhs.provider] ?? 9) < (priority[rhs.provider] ?? 9)
        }
    }

    /// 构造基于当前主配置的通用流式极速兜底配置（原生实时通道握手超时/失败时 0 摩擦切换）。
    public static func makeStreamingFallbackConfig(
        from primary: RealtimeSessionConfig
    ) -> RealtimeSessionConfig {
        let candidate = primary.fallbackModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenModel: String
        if let candidate, !candidate.isEmpty,
           !UnifiedAIServiceStore.isNativeRealtimeModel(candidate, provider: primary.protocolKind) {
            chosenModel = candidate
        } else if !UnifiedAIServiceStore.isNativeRealtimeModel(primary.model, provider: primary.protocolKind) {
            chosenModel = primary.model
        } else {
            chosenModel = primary.protocolKind.defaultModel
        }
        return RealtimeSessionConfig(
            profileID: primary.profileID,
            transportKind: .streamingFallback,
            protocolKind: primary.protocolKind,
            baseURL: primary.baseURL,
            authMode: primary.authMode,
            generationPath: primary.generationPath,
            model: chosenModel,
            fallbackModel: chosenModel,
            apiKey: primary.apiKey,
            thinkingEffort: primary.thinkingEffort,
            voiceName: primary.ttsVoiceSelection ?? primary.voiceName,
            ttsVoiceSelection: primary.ttsVoiceSelection ?? primary.voiceName,
            enableVoicePlayback: primary.enableVoicePlayback,
            allowPaidCloudTTS: primary.allowPaidCloudTTS,
            cloudTTSCredentials: primary.cloudTTSCredentials,
            preferLocalNeuTTS: primary.preferLocalNeuTTS,
            preferredNeuTTSVoiceID: primary.preferredNeuTTSVoiceID,
            fallbackToSystemVoiceWhenLocalTTSMissing: primary.fallbackToSystemVoiceWhenLocalTTSMissing,
            enableBargeIn: primary.enableBargeIn,
            showSubtitles: primary.showSubtitles,
            includeCoursewareTools: primary.includeCoursewareTools,
            handshakeTimeoutSeconds: primary.handshakeTimeoutSeconds,
            systemInstruction: primary.systemInstruction
        )
    }

    /// 直接解析用于「快捷文本口令直发」或「强制流式极速模式」的流式配置。
    @MainActor
    public static func resolveStreamingFallbackConfig(
        from store: UnifiedAIServiceStore,
        includeCoursewareTools: Bool = false
    ) throws -> RealtimeSessionConfig {
        let primary = try resolveConfig(from: store, includeCoursewareTools: includeCoursewareTools)
        return makeStreamingFallbackConfig(from: primary)
    }

    public static func makeTransport(
        config: RealtimeSessionConfig,
        session: URLSession = .shared
    ) -> any RealtimeSessionTransport {
        switch config.transportKind {
        case .geminiLive:
            return GeminiLiveTransport(config: config, session: session)
        case .openAIRealtime:
            return OpenAIRealtimeTransport(config: config, session: session)
        case .streamingFallback, .auto:
            return StreamingVoiceFallbackTransport(config: config, session: session)
        }
    }
}

// MARK: - 共享音频格式标准化转换器（VPIO 硬件格式 → 标准 16kHz 单声道 Float32 / 目标 Int16）

/// 将任意硬件录音格式（例如 iPadOS VPIO / 4 麦阵列的多声道 Discrete 布局、交错格式或 48kHz 采样率）安全转换为：
/// - 端侧 `SFSpeechAudioBufferRecognitionRequest` 稳定接受的标准 **16kHz 单声道 Float32 non-interleaved PCM**；
/// - 原生实时音频通道使用的目标采样率单声道 **Int16 interleaved PCM**。
///
/// 关键修复：Apple `AVAudioConverter` 对 `DiscreteInOrder` 多声道布局直接转 Mono 会静默输出全零（`rms == 0`），
/// 因此本转换器先在浮点域将任意多声道/交错/Int16 缓冲提取为标准 1 声道 Float32，再做高质量重采样，且支持运行期采样率热切换。
public final class RealtimeAudioFormatConverter: @unchecked Sendable {
    public let speechFloat32Format: AVAudioFormat
    public let pcm16Format: AVAudioFormat

    private let lock = NSLock()
    private var _sourceFormat: AVAudioFormat
    private var monoSourceFormat: AVAudioFormat
    private var speechConverter: AVAudioConverter
    private var pcm16Converter: AVAudioConverter

    public var sourceFormat: AVAudioFormat {
        lock.withLock { _sourceFormat }
    }

    public init?(sourceFormat: AVAudioFormat, pcm16SampleRate: Int = 16_000) {
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else { return nil }
        guard let monoSrc = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceFormat.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let floatFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ),
        let int16Format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(max(pcm16SampleRate, 8_000)),
            channels: 1,
            interleaved: true
        ),
        let speechConv = AVAudioConverter(from: monoSrc, to: floatFormat),
        let int16Conv = AVAudioConverter(from: monoSrc, to: int16Format) else {
            return nil
        }
        self._sourceFormat = sourceFormat
        self.monoSourceFormat = monoSrc
        self.speechFloat32Format = floatFormat
        self.pcm16Format = int16Format
        self.speechConverter = speechConv
        self.pcm16Converter = int16Conv
    }

    /// 转为标准 16kHz 单声道 Float32 PCM 缓冲，专供 `SFSpeechAudioBufferRecognitionRequest.append(_:)`。
    public func convertToSpeechFloat32(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard input.frameLength > 0 else { return nil }
        return lock.withLock {
            guard ensureConvertersMatch(inputFormat: input.format),
                  let mono = Self.extractMonoFloat32(from: input, targetMonoFormat: monoSourceFormat) else {
                return nil
            }
            if abs(mono.format.sampleRate - 16_000) < 0.5 {
                return mono
            }
            return Self.runConversion(input: mono, converter: speechConverter, targetFormat: speechFloat32Format)
        }
    }

    /// 转为目标采样率单声道 Int16 PCM 原始字节流。
    public func convertToPCM16Data(_ input: AVAudioPCMBuffer) -> Data? {
        guard input.frameLength > 0 else { return nil }
        return lock.withLock {
            guard ensureConvertersMatch(inputFormat: input.format),
                  let mono = Self.extractMonoFloat32(from: input, targetMonoFormat: monoSourceFormat),
                  let converted = Self.runConversion(input: mono, converter: pcm16Converter, targetFormat: pcm16Format),
                  converted.frameLength > 0,
                  let samples = converted.int16ChannelData?[0] else {
                return nil
            }
            return Data(bytes: samples, count: Int(converted.frameLength) * MemoryLayout<Int16>.size)
        }
    }

    /// 计算输入缓冲跨全声道最大线性 RMS（0...1），避免多麦阵列 ch0 静音而 ch1 有声时电平误判为 0。
    public static func computeMaxChannelLinearRMS(_ buffer: AVAudioPCMBuffer) -> Double {
        let frames = Int(buffer.frameLength)
        let channels = max(1, Int(buffer.format.channelCount))
        guard frames > 0 else { return 0 }

        var maxRMS: Double = 0
        if !buffer.format.isInterleaved {
            if let floatData = buffer.floatChannelData {
                for ch in 0..<channels {
                    let ptr = floatData[ch]
                    var sumSq: Double = 0
                    for i in 0..<frames {
                        let s = Double(ptr[i])
                        sumSq += s * s
                    }
                    maxRMS = max(maxRMS, sqrt(sumSq / Double(frames)))
                }
            } else if let int16Data = buffer.int16ChannelData {
                let norm = 1.0 / 32768.0
                for ch in 0..<channels {
                    let ptr = int16Data[ch]
                    var sumSq: Double = 0
                    for i in 0..<frames {
                        let s = Double(ptr[i]) * norm
                        sumSq += s * s
                    }
                    maxRMS = max(maxRMS, sqrt(sumSq / Double(frames)))
                }
            } else if let int32Data = buffer.int32ChannelData {
                let norm = 1.0 / 2_147_483_648.0
                for ch in 0..<channels {
                    let ptr = int32Data[ch]
                    var sumSq: Double = 0
                    for i in 0..<frames {
                        let s = Double(ptr[i]) * norm
                        sumSq += s * s
                    }
                    maxRMS = max(maxRMS, sqrt(sumSq / Double(frames)))
                }
            }
        } else {
            let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            guard let rawPtr = abl.first?.mData else { return 0 }
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                let ptr = rawPtr.assumingMemoryBound(to: Float.self)
                for ch in 0..<channels {
                    var sumSq: Double = 0
                    for i in 0..<frames {
                        let s = Double(ptr[i * channels + ch])
                        sumSq += s * s
                    }
                    maxRMS = max(maxRMS, sqrt(sumSq / Double(frames)))
                }
            case .pcmFormatInt16:
                let ptr = rawPtr.assumingMemoryBound(to: Int16.self)
                let norm = 1.0 / 32768.0
                for ch in 0..<channels {
                    var sumSq: Double = 0
                    for i in 0..<frames {
                        let s = Double(ptr[i * channels + ch]) * norm
                        sumSq += s * s
                    }
                    maxRMS = max(maxRMS, sqrt(sumSq / Double(frames)))
                }
            default:
                break
            }
        }
        return min(max(maxRMS, 0), 1)
    }

    private func ensureConvertersMatch(inputFormat: AVAudioFormat) -> Bool {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { return false }
        if abs(inputFormat.sampleRate - monoSourceFormat.sampleRate) < 0.5 {
            _sourceFormat = inputFormat
            return true
        }
        guard let newMono = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let newSpeechConv = AVAudioConverter(from: newMono, to: speechFloat32Format),
        let newPCM16Conv = AVAudioConverter(from: newMono, to: pcm16Format) else {
            return false
        }
        _sourceFormat = inputFormat
        monoSourceFormat = newMono
        speechConverter = newSpeechConv
        pcm16Converter = newPCM16Conv
        return true
    }

    /// 将任意声道数（含 Discrete 2/4/9 声道）、交错或 Int16/Int32 缓冲无损提取为 1 声道 Float32 non-interleaved 缓冲，
    /// 彻底规避 `AVAudioConverter` 对 Discrete 布局下混输出全零的 CoreAudio 陷阱。
    private static func extractMonoFloat32(
        from input: AVAudioPCMBuffer,
        targetMonoFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frames = Int(input.frameLength)
        let channels = max(1, Int(input.format.channelCount))
        guard frames > 0,
              let out = AVAudioPCMBuffer(pcmFormat: targetMonoFormat, frameCapacity: input.frameLength),
              let dst = out.floatChannelData?[0] else {
            return nil
        }
        out.frameLength = input.frameLength

        if !input.format.isInterleaved {
            if let floatChannels = input.floatChannelData {
                if channels == 1 {
                    dst.update(from: floatChannels[0], count: frames)
                    return out
                }
                // 扫描每声道峰值：仅合并有真实信号的活跃声道，防止 4/9 麦阵列中空声道把声音稀释成静音
                var peaks = [Float](repeating: 0, count: channels)
                var maxPeak: Float = 0
                for ch in 0..<channels {
                    let ptr = floatChannels[ch]
                    var p: Float = 0
                    for i in 0..<frames {
                        let v = abs(ptr[i])
                        if v > p { p = v }
                    }
                    peaks[ch] = p
                    if p > maxPeak { maxPeak = p }
                }
                if maxPeak <= 1e-7 {
                    dst.initialize(repeating: 0, count: frames)
                    return out
                }
                let threshold = maxPeak * 0.05
                let active = (0..<channels).filter { peaks[$0] >= threshold }
                let scale = 1.0 / Float(max(1, active.count))
                for i in 0..<frames {
                    var sum: Float = 0
                    for ch in active {
                        sum += floatChannels[ch][i]
                    }
                    dst[i] = max(-1.0, min(1.0, sum * scale))
                }
                return out
            } else if let int16Channels = input.int16ChannelData {
                let norm: Float = 1.0 / 32768.0
                if channels == 1 {
                    let src = int16Channels[0]
                    for i in 0..<frames { dst[i] = Float(src[i]) * norm }
                    return out
                }
                let scale = norm / Float(channels)
                for i in 0..<frames {
                    var sum: Float = 0
                    for ch in 0..<channels { sum += Float(int16Channels[ch][i]) }
                    dst[i] = max(-1.0, min(1.0, sum * scale))
                }
                return out
            } else if let int32Channels = input.int32ChannelData {
                let norm: Float = 1.0 / 2_147_483_648.0
                let scale = norm / Float(channels)
                for i in 0..<frames {
                    var sum: Float = 0
                    for ch in 0..<channels { sum += Float(int32Channels[ch][i]) }
                    dst[i] = max(-1.0, min(1.0, sum * scale))
                }
                return out
            }
            return nil
        }

        // Interleaved 缓冲解交错
        let abl = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        guard let rawPtr = abl.first?.mData else { return nil }
        switch input.format.commonFormat {
        case .pcmFormatFloat32:
            let ptr = rawPtr.assumingMemoryBound(to: Float.self)
            let scale = 1.0 / Float(channels)
            for i in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels { sum += ptr[i * channels + ch] }
                dst[i] = max(-1.0, min(1.0, sum * scale))
            }
            return out
        case .pcmFormatInt16:
            let ptr = rawPtr.assumingMemoryBound(to: Int16.self)
            let scale: Float = (1.0 / 32768.0) / Float(channels)
            for i in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels { sum += Float(ptr[i * channels + ch]) }
                dst[i] = max(-1.0, min(1.0, sum * scale))
            }
            return out
        default:
            return nil
        }
    }

    private static func runConversion(
        input: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = targetFormat.sampleRate / max(input.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(max(64, ceil(Double(input.frameLength) * ratio) + 64))
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }
        final class InputBox: @unchecked Sendable {
            var consumed = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let box = InputBox(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if box.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.consumed = true
            outStatus.pointee = .haveData
            return box.buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else {
            return nil
        }
        return output
    }
}

// MARK: - 端侧流式语音识别防重复提交与退避熔断状态机

/// 管理端侧 `SFSpeechRecognizer` 代际令牌、单次最终提交去重及错误指数退避熔断，
/// 彻底根治 `isFinal` 重复触发两次提交与离线包缺失无限重启死循环。
public struct FallbackSpeechRecognitionCoordinator: Sendable {
    public enum UpdateDecision: Equatable, Sendable {
        case ignore
        case emitPartial(String)
        case commitFinal(String, restartTask: Bool)
    }

    public enum ErrorDecision: Equatable, Sendable {
        case ignore
        case retry(afterSeconds: TimeInterval, flushPendingFinal: String?)
        case tripCircuitBreaker(reason: String, flushPendingFinal: String?)
    }

    public private(set) var currentGeneration: Int = 0
    public private(set) var latestPartial: String = ""
    public private(set) var consecutiveHardFailures: Int = 0
    public private(set) var lastCommittedText: String?
    public private(set) var lastCommittedAt: Date?

    public let maxConsecutiveHardFailures: Int
    public let duplicateSuppressWindow: TimeInterval

    public init(
        maxConsecutiveHardFailures: Int = 4,
        duplicateSuppressWindow: TimeInterval = 1.5
    ) {
        self.maxConsecutiveHardFailures = max(1, maxConsecutiveHardFailures)
        self.duplicateSuppressWindow = max(0, duplicateSuppressWindow)
    }

    /// 开启新一轮识别任务，返回该任务专属代际号；旧任务残余回调会被自动忽略。
    @discardableResult
    public mutating func beginNextGeneration() -> Int {
        currentGeneration += 1
        latestPartial = ""
        return currentGeneration
    }

    /// 彻底复位会话状态（`stop()` 时调用）。
    public mutating func reset() {
        currentGeneration += 1
        latestPartial = ""
        consecutiveHardFailures = 0
        lastCommittedText = nil
        lastCommittedAt = nil
    }

    /// 处理识别回调结果：保证 `isFinal == true` 时最多提交一次，不会与停顿计时器重复触发。
    public mutating func handleResult(
        generation: Int,
        text: String?,
        isFinal: Bool,
        now: Date = Date()
    ) -> UpdateDecision {
        guard generation == currentGeneration else { return .ignore }
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleaned.isEmpty {
            consecutiveHardFailures = 0
        }

        if isFinal {
            let finalText = cleaned.isEmpty ? latestPartial.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
            latestPartial = ""
            // 推进代际，彻底屏蔽紧接着的停顿计时器、VAD 静音回调和 task.cancel() 尾随错误
            currentGeneration += 1
            guard !finalText.isEmpty else { return .ignore }
            if isDuplicateWithinWindow(finalText, now: now) {
                return .ignore
            }
            lastCommittedText = finalText
            lastCommittedAt = now
            return .commitFinal(finalText, restartTask: true)
        }

        guard !cleaned.isEmpty else { return .ignore }
        latestPartial = cleaned
        return .emitPartial(cleaned)
    }

    /// 处理静音停顿到期（Endpoint Timer 或 VAD 静音）：若本代际已被 `isFinal` 消费则静默忽略。
    public mutating func commitPendingOnSilence(
        generation: Int? = nil,
        now: Date = Date()
    ) -> UpdateDecision {
        if let generation, generation != currentGeneration {
            return .ignore
        }
        let pending = latestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty else { return .ignore }
        latestPartial = ""
        currentGeneration += 1
        if isDuplicateWithinWindow(pending, now: now) {
            return .ignore
        }
        lastCommittedText = pending
        lastCommittedAt = now
        return .commitFinal(pending, restartTask: true)
    }

    /// 处理识别任务报错：旧代际取消错误直接忽略；静音结束码温和延迟重启；硬错误指数退避并限次熔断。
    public mutating func handleError(
        generation: Int,
        domain: String,
        code: Int,
        localizedDescription: String,
        now: Date = Date()
    ) -> ErrorDecision {
        guard generation == currentGeneration else { return .ignore }

        // 先抢救尚未提交的缓冲文本
        var flushed: String?
        let pending = latestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty, !isDuplicateWithinWindow(pending, now: now) {
            flushed = pending
            lastCommittedText = pending
            lastCommittedAt = now
        }
        latestPartial = ""
        currentGeneration += 1

        // 仅无语音/取消码视为良性轮换（kAFAssistantErrorDomain: 1110 No speech detected, 216/301 Cancelled）；
        // 严禁把 #203（服务端不可达/听写被阻断）当作良性静音无限吞错，让引擎有机会自动切换离线/云端模式或及时提示用户！
        let isBenignSilenceOrCancel = (code == 1110 || code == 216 || code == 301)
            || localizedDescription.lowercased().contains("no speech detected")
        if isBenignSilenceOrCancel {
            return .retry(afterSeconds: 0.35, flushPendingFinal: flushed)
        }

        consecutiveHardFailures += 1
        if consecutiveHardFailures >= maxConsecutiveHardFailures {
            let reason = "端侧语音识别连续失败（\(domain) #\(code)：\(localizedDescription)），请检查系统听写/网络设置，或点击键盘图标直接输入口令。"
            return .tripCircuitBreaker(reason: reason, flushPendingFinal: flushed)
        }

        // 指数退避延迟（0.6s → 1.4s → 2.8s），彻底杜绝紧循环死锁
        let delays: [TimeInterval] = [0.6, 1.4, 2.8, 4.0]
        let idx = min(consecutiveHardFailures - 1, delays.count - 1)
        return .retry(afterSeconds: delays[idx], flushPendingFinal: flushed)
    }

    private func isDuplicateWithinWindow(_ text: String, now: Date) -> Bool {
        guard let prev = lastCommittedText,
              let prevTime = lastCommittedAt,
              prev == text,
              now.timeIntervalSince(prevTime) <= duplicateSuppressWindow else {
            return false
        }
        return true
    }
}

// MARK: - 16kHz PCM16 → 标准 WAV 编码器与 2 字节偶对齐流式拼接器

/// 将 16-bit Little-Endian PCM 裸字节封装为标准 44 字节 RIFF/WAVE 数据（供 DeepSeek / OpenAI 云端 ASR 直传）。
public enum RealtimeWAVEncoder {
    public static func encodePCM16ToWAV(
        pcm16Data: Data,
        sampleRate: Int = 16_000,
        channels: Int = 1
    ) -> Data {
        let clampedRate = UInt32(max(sampleRate, 8_000))
        let clampedChannels = UInt16(max(channels, 1))
        let bitsPerSample: UInt16 = 16
        let blockAlign: UInt16 = clampedChannels * (bitsPerSample / 8)
        let byteRate: UInt32 = clampedRate * UInt32(blockAlign)
        // 确保数据区偶数字节对齐
        let evenCount = pcm16Data.count - (pcm16Data.count % 2)
        let dataSize = UInt32(evenCount)
        let chunkSize = UInt32(36) &+ dataSize

        var out = Data(capacity: 44 + evenCount)
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        out.appendLittleEndian(chunkSize)
        out.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        out.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        out.appendLittleEndian(UInt32(16))               // PCM subchunk size
        out.appendLittleEndian(UInt16(1))                // AudioFormat = PCM
        out.appendLittleEndian(clampedChannels)
        out.appendLittleEndian(clampedRate)
        out.appendLittleEndian(byteRate)
        out.appendLittleEndian(blockAlign)
        out.appendLittleEndian(bitsPerSample)
        out.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        out.appendLittleEndian(dataSize)
        if evenCount > 0 {
            out.append(pcm16Data.prefix(evenCount))
        }
        return out
    }
}

private extension Data {
    mutating func appendLittleEndian(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLittleEndian(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

/// 保证流式网络下行 PCM16 字节块始终按 2 字节偶对齐，防止奇数分包导致 Int16 错位爆音。
public struct PCM16EvenByteAligner: Sendable {
    private var trailingByte: UInt8?

    public init() {}

    public mutating func reset() {
        trailingByte = nil
    }

    public mutating func append(_ chunk: Data) -> Data {
        guard !chunk.isEmpty else { return Data() }
        var combined = Data()
        if let carry = trailingByte {
            combined.reserveCapacity(chunk.count + 1)
            combined.append(carry)
            trailingByte = nil
        }
        combined.append(chunk)
        if combined.count % 2 == 1 {
            trailingByte = combined.removeLast()
        }
        return combined
    }
}

// MARK: - dBFS 对数声学 VAD（自适应底噪冻结 + 播音初段 350ms AEC 护盾 + 连续帧防爆音）

/// 基于 dBFS 对数能量、自适应环境底噪与播音初段 350ms AEC 收敛护盾的轻量声学语音活动检测器。
public struct AcousticVoiceActivityDetector: Sendable {
    public enum Event: Equatable, Sendable {
        case none
        case speechStarted(overPlayback: Bool)
        case speechEnded
    }

    public struct StepOutput: Equatable, Sendable {
        public var event: Event
        public var isSpeaking: Bool
        public var dBFS: Double
        public var meterLevel: Double
    }

    public private(set) var isSpeaking: Bool = false
    public private(set) var noiseFloorDBFS: Double = -54.0

    private var activeVoiceMs: Int = 0
    private var trailingSilenceMs: Int = 0

    /// 播音起播初段 AEC 收敛护盾时长（毫秒），避免扬声器刚出声瞬间误触发打断。
    public let playbackGuardMs: Int
    /// 正常说话起判连续时长（毫秒），过滤单帧敲击或瞬态爆音。
    public let normalStartHoldMs: Int
    /// 播音期真实插话（Barge-In）起判连续时长（毫秒）。
    public let bargeInStartHoldMs: Int
    /// 句末停顿切句时长（毫秒）。
    public let endSilenceMs: Int

    public init(
        playbackGuardMs: Int = 350,
        normalStartHoldMs: Int = 90,
        bargeInStartHoldMs: Int = 200,
        endSilenceMs: Int = 760
    ) {
        self.playbackGuardMs = max(0, playbackGuardMs)
        self.normalStartHoldMs = max(20, normalStartHoldMs)
        self.bargeInStartHoldMs = max(40, bargeInStartHoldMs)
        self.endSilenceMs = max(160, endSilenceMs)
    }

    public mutating func reset() {
        isSpeaking = false
        noiseFloorDBFS = -54.0
        activeVoiceMs = 0
        trailingSilenceMs = 0
    }

    /// 喂入单帧线性 RMS（0...1）与帧时长，输出 dBFS 电平、视觉声纹值及 VAD 边沿事件。
    public mutating func process(
        linearRMS: Double,
        frameMs: Int,
        isPlayingAudio: Bool,
        playbackElapsedMs: Int
    ) -> StepOutput {
        let dt = max(10, frameMs)
        let clampedRMS = max(linearRMS, 1e-6)
        let dBFS = max(-100.0, min(0.0, 20.0 * log10(clampedRMS)))
        // 将 [-62, -14] dBFS 平滑映射为 0...1 视觉声纹高度（适配桌面书写距离下 iPad 麦克风实际电平）
        let meter = min(max((dBFS + 62.0) / 48.0, 0.0), 1.0)

        // 仅在非播音且未说话时缓慢跟踪底噪；播音期严格冻结底噪
        if !isPlayingAudio && !isSpeaking {
            let candidate = min(max(dBFS, -68.0), -36.0)
            let alpha = candidate < noiseFloorDBFS ? 0.08 : 0.015
            noiseFloorDBFS = noiseFloorDBFS * (1.0 - alpha) + candidate * alpha
        }

        // 播音初段 350ms AEC 收敛护盾：拦截扬声器刚起声时的回声尖峰
        if isPlayingAudio && !isSpeaking && playbackElapsedMs < playbackGuardMs {
            activeVoiceMs = 0
            return StepOutput(event: .none, isSpeaking: false, dBFS: dBFS, meterLevel: meter)
        }

        let startThreshold = isPlayingAudio
            ? max(noiseFloorDBFS + 20.0, -24.0)
            : max(noiseFloorDBFS + 9.0, -48.0)
        let keepThreshold = startThreshold - 4.0
        let requiredHold = isPlayingAudio ? bargeInStartHoldMs : normalStartHoldMs

        var event: Event = .none

        if !isSpeaking {
            if dBFS >= startThreshold {
                activeVoiceMs += dt
                if activeVoiceMs >= requiredHold {
                    isSpeaking = true
                    trailingSilenceMs = 0
                    event = .speechStarted(overPlayback: isPlayingAudio)
                }
            } else {
                activeVoiceMs = max(0, activeVoiceMs - dt)
            }
        } else {
            if dBFS >= keepThreshold {
                trailingSilenceMs = 0
            } else {
                trailingSilenceMs += dt
                if trailingSilenceMs >= endSilenceMs {
                    isSpeaking = false
                    activeVoiceMs = 0
                    trailingSilenceMs = 0
                    event = .speechEnded
                }
            }
        }

        return StepOutput(event: event, isSpeaking: isSpeaking, dBFS: dBFS, meterLevel: meter)
    }
}

// MARK: - 8 字首片抢跑流式语音分句器

/// 流式语音播报分句器：首片满 8 字遇自然标点（或满 18 字）即刻切出送播，实现首字极低延迟起播。
public struct StreamingSpeechChunker: Sendable {
    private var buffer = ""
    private var hasEmittedFirstChunk = false

    public let firstMinChars: Int
    public let firstMaxChars: Int
    public let nextMinChars: Int
    public let nextMaxChars: Int

    private static let strongBreaks = Set("。！？!?；;\n")
    private static let softBreaks = Set("，,、：:")

    public init(
        firstMinChars: Int = 8,
        firstMaxChars: Int = 18,
        nextMinChars: Int = 14,
        nextMaxChars: Int = 38
    ) {
        self.firstMinChars = max(4, firstMinChars)
        self.firstMaxChars = max(self.firstMinChars + 4, firstMaxChars)
        self.nextMinChars = max(6, nextMinChars)
        self.nextMaxChars = max(self.nextMinChars + 8, nextMaxChars)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        hasEmittedFirstChunk = false
    }

    /// 喂入新文本片段，立即可播的短句会立刻返回。
    /// 严防在硬切分或括号内逗号处把连续 ASCII 字母或数学表达式（如 `ABC`、`f(x)`、`sin(x)`、`2x+3`、`(x, y)`）截断。
    public mutating func feed(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        buffer.append(text)
        var out: [String] = []

        while true {
            let minLen = hasEmittedFirstChunk ? nextMinChars : firstMinChars
            let maxLen = hasEmittedFirstChunk ? nextMaxChars : firstMaxChars
            let chars = Array(buffer)
            guard chars.count >= minLen else { break }

            // 1. 优先在 [minLen - 1, min(chars.count, maxLen)) 寻找自然断句标点（括号内部逗号不切分，防止截断 `(x, y)` / `f(a, b)`）
            var cutIndex: Int?
            var parenDepth = 0
            let scanUpper = min(chars.count, maxLen)
            for idx in 0..<scanUpper {
                let ch = chars[idx]
                if ch == "(" || ch == "（" {
                    parenDepth += 1
                    continue
                }
                if ch == ")" || ch == "）" {
                    parenDepth = max(0, parenDepth - 1)
                    continue
                }
                guard idx >= minLen - 1 else { continue }
                if Self.strongBreaks.contains(ch) || (parenDepth == 0 && Self.softBreaks.contains(ch)) {
                    cutIndex = idx + 1
                    break
                }
            }

            // 2. 达到 maxLen 无标点时执行保护性硬切：绝不从连续 ASCII 字母、数学函数调用或算式中间截断
            if cutIndex == nil && chars.count >= maxLen {
                if let safeCut = Self.findSafeHardCutIndex(
                    in: chars,
                    minLen: minLen,
                    maxLen: maxLen
                ) {
                    cutIndex = safeCut
                } else {
                    // 当前尾部正处于未闭合数学表达式或连续 ASCII 词中且仍在安全延伸额度内，等待后续字符到来再切
                    break
                }
            }

            guard let cut = cutIndex, cut > 0 else { break }

            let piece = String(chars[0..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = String(chars[cut...]).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty {
                hasEmittedFirstChunk = true
                out.append(piece)
            }
        }
        return out
    }

    private static let mathProtectedExtraBudget = 16

    private static func isMathAtomChar(_ ch: Character) -> Bool {
        if ch.isASCII && (ch.isLetter || ch.isNumber) { return true }
        return "'′._^+-*/=²³₀₁₂₃₄₅₆₇₈₉|".contains(ch)
    }

    /// 计算不截断任何连续 ASCII 字母/数学表达式的安全硬切位置；返回 `nil` 表示应暂缓切分等待表达式闭合。
    private static func findSafeHardCutIndex(
        in chars: [Character],
        minLen: Int,
        maxLen: Int
    ) -> Int? {
        guard chars.count >= maxLen else { return nil }

        // 先构造与 maxLen 相交的不可分割保护区间 [spanStart, spanEnd)
        let spans = protectedMathSpans(in: chars)

        if let hit = spans.first(where: { $0.start < maxLen && maxLen < $0.end }) {
            // 优先在表达式前切分，让整段表达式完整落入下一片
            if hit.start >= max(4, minLen / 2) {
                return hit.start
            }
            // 表达式起始很靠前：若已闭合且总长度在允许延伸范围内，完整包含整个表达式
            if !hit.isUnclosed && hit.end <= maxLen + mathProtectedExtraBudget {
                if hit.end < chars.count {
                    return hit.end
                }
                // 恰好抵达缓冲末尾：若紧随其后可能还有同词延续（如流式只喂到 "AB"，下一帧才是 "C"），在预算内稍候
                if chars.count < maxLen + mathProtectedExtraBudget && Self.isMathAtomChar(chars[chars.count - 1]) {
                    return nil
                }
                return hit.end
            }
            // 表达式尚未闭合且仍在延伸预算内，等待闭合字符
            if hit.isUnclosed && chars.count < maxLen + mathProtectedExtraBudget {
                return nil
            }
            return hit.start > 0 ? hit.start : min(chars.count, maxLen)
        }

        // maxLen 恰好落在某个保护区间末尾且该区间贴着 buffer 末尾（可能流式还在继续吐出该词，如 "AB" + "C"）
        if let tailHit = spans.first(where: { $0.end == maxLen && maxLen == chars.count }) {
            if tailHit.start >= max(4, minLen / 2) {
                return tailHit.start
            }
            if chars.count < maxLen + mathProtectedExtraBudget {
                return nil
            }
        }

        return maxLen
    }

    private struct ProtectedSpan {
        let start: Int
        let end: Int
        let isUnclosed: Bool
    }

    /// 识别连续 ASCII 字母、数字、带括号函数调用（`f(x)`/`f'(x)`/`sin(x)`/`(x, y)`）、绝对值（`|AB|`）与紧凑算式（`2x+3`）。
    private static func protectedMathSpans(in chars: [Character]) -> [ProtectedSpan] {
        var spans: [ProtectedSpan] = []
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let startsAtom = isMathAtomChar(ch) || ch == "(" || ch == "（"
            guard startsAtom else {
                i += 1
                continue
            }

            let start = i
            var parenDepth = 0
            var pipeOpen = false
            var unclosed = false

            while i < chars.count {
                let c = chars[i]
                if c == "(" || c == "（" {
                    parenDepth += 1
                    i += 1
                    continue
                }
                if c == ")" || c == "）" {
                    if parenDepth > 0 {
                        parenDepth -= 1
                        i += 1
                        // 若括号刚闭合，后面若紧跟 `^2` / `'` / `+3` 等继续吸收
                        continue
                    } else {
                        break
                    }
                }
                if c == "|" {
                    pipeOpen.toggle()
                    i += 1
                    continue
                }
                if parenDepth > 0 {
                    // 括号内部允许逗号和空格（保护 `(x, y)` / `f(x, y)`），但不跨过强句末标点或超长中文句子
                    if strongBreaks.contains(c) || (i - start) > 28 {
                        break
                    }
                    i += 1
                    continue
                }
                if isMathAtomChar(c) {
                    i += 1
                    continue
                }
                // 允许算符两侧单空格紧凑连接（如 `2x + 3` / `A - B` / `f(x) = 2x`）
                if c == " ", i + 1 < chars.count,
                   "+-=*/".contains(chars[i + 1])
                    || (i > start && "+-=*/".contains(chars[i - 1]) && (isMathAtomChar(chars[i + 1]) || chars[i + 1] == "(")) {
                    i += 1
                    continue
                }
                break
            }

            if parenDepth > 0 || pipeOpen {
                unclosed = true
            }
            if i > start {
                spans.append(ProtectedSpan(start: start, end: i, isUnclosed: unclosed))
            } else {
                i += 1
            }
        }
        return spans
    }

    /// 流结束时吐出最后剩余片段。
    public mutating func flush() -> String? {
        let tail = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer.removeAll(keepingCapacity: true)
        guard !tail.isEmpty else { return nil }
        hasEmittedFirstChunk = true
        return tail
    }
}

// MARK: - 语义感知句末停顿切分策略与课堂/操控热词表（防半句截断与专词误听）

/// 根据当前端侧实时转写内容判断用户是否仍在句中停顿思考，避免「在空白的地方」「帮我」「倾斜角」等未说完前缀被过早截断发出。
public enum RealtimeSpeechEndpointPolicy {
    /// 课堂数学、几何、互动课件控件常用词表，喂给 `SFSpeechAudioBufferRecognitionRequest.contextualStrings` 显著提升中文识别准确率。
    public static let classroomContextualStrings: [String] = [
        "曲率", "曲率公式", "曲率半径", "抛物线", "双曲线", "椭圆", "三次函数", "二次函数", "一次函数",
        "正弦函数", "余弦函数", "导数", "积分", "偏导", "极限", "向量", "矩阵",
        "倾斜角", "倾角", "偏转", "偏转角", "同位角", "内错角", "同旁内角", "对顶角", "补角", "余角",
        "截线", "平行线", "垂线", "垂直", "平行", "切线", "法线", "辅助线", "坐标系", "原点",
        "滑块", "进度条", "调成", "调到", "调至", "调大", "调小", "往左调", "往右调",
        "撤销", "重做", "下一页", "上一页", "放大", "缩小", "还原缩放", "激光笔", "橡皮", "荧光笔", "套索",
        "α", "β", "γ", "δ", "θ", "κ", "λ", "π", "σ", "ω", "Δ"
    ]

    private static let standaloneCompleteCommands: Set<String> = [
        "撤销", "撤回", "重做", "上一步", "下一步",
        "下一页", "上一页", "下页", "上页",
        "放大", "缩小", "还原", "重置", "复位",
        "下滑", "上滑", "左滑", "右滑",
        "暂停", "继续", "开始", "停止", "清空", "擦掉",
        "橡皮", "激光笔", "钢笔", "套索", "荧光笔",
        "确定", "取消", "是的", "好的", "可以了", "不用了", "对", "不对",
        "undo", "redo", "next", "prev", "stop"
    ]

    private static let incompleteWholeFragments: Set<String> = [
        "帮我", "请你", "麻烦", "麻烦你", "给我", "你帮我", "能不能", "可以帮我",
        "我想", "我要", "我想让你", "我要让你", "让你",
        "这里", "那里", "这边", "那边", "这个", "那个", "这块", "那块",
        "在空白的地方", "空白的地方", "空白处", "空白区域", "在旁边", "旁边",
        "在上面", "上面", "在下面", "下面", "在左边", "左边", "在右边", "右边",
        "把", "将", "让", "往", "向", "给", "在", "从", "对", "关于",
        "然后", "而且", "但是", "就是", "我说", "你看", "那个啥", "嗯", "呃", "哎", "啊"
    ]

    private static let incompleteTrailingPrefixes: [String] = [
        "帮我", "请你", "给我", "我想", "我要", "把", "将", "往", "向", "在", "从",
        "调成", "调到", "调至", "改成", "改为", "设为", "设置为", "拉到", "拖到",
        "画一个", "画个", "画", "写一个", "写个", "写上", "写出", "写下",
        "点击", "点一下", "按一下", "打开", "切换到", "切到", "翻到", "滑到",
        "跳到", "跳转到", "新建", "加一页", "新增一页",
        "然后再", "然后", "接着", "并且", "之后", "以后", "再去", "并在", "再到",
        "在新页面", "在新页", "去画", "去写",
        "空白的地方", "空白处", "的地方", "的"
    ]

    private static let continuationLeadingPrefixes: [String] = [
        "然后再", "然后", "接着", "紧接着", "之后", "以后", "并且", "顺便",
        "再去", "再在", "再到", "再把", "再画", "再写", "再标", "再加", "再清", "再擦",
        "并在", "并去", "并画", "并写",
        "在新页面", "在新页", "到新页面", "到新页", "在那一页", "在那页", "在下一页", "在上面"
    ]

    /// 判断本句是否为紧接上一条口令的顺序续说（如「然后在新页面画一个抛物线」「接着标出顶点」），
    /// 若前一条指令仍在执行（如翻页中），应等待前一条完成并刷新新画面后再续发，而非取消前一条。
    public static func isContinuationUtterance(_ rawText: String) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,、；;")))
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if continuationLeadingPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        return lower.hasPrefix("and then ") || lower.hasPrefix("then ")
    }

    private static let bareParameterNouns: [String] = [
        "倾斜角", "倾角", "偏转角", "偏转", "截线", "平行线", "角度", "滑块", "数值", "参数", "半径", "斜率", "曲率"
    ]

    private static let actionVerbs = Set("调改设变转拉拖点按画写算求标加减删清翻滑放缩开关闭停复撤")

    /// 判断当前半句是否明显未说完（如「帮我」「在空白的地方」「倾斜角 A」「画一个」）。
    public static func isLikelyIncompletePrefix(_ rawText: String) -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // 剥离尾部软停顿标点，保留句号/问号/叹号作为明确结束信号
        let hasHardSentenceEnd = trimmed.last.map { "。！？!?".contains($0) } ?? false
        let core = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "，,、；;：:… 。！？!?"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return true }
        let lower = core.lowercased()

        if standaloneCompleteCommands.contains(lower) {
            return false
        }
        if incompleteWholeFragments.contains(lower) {
            return true
        }
        if incompleteTrailingPrefixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }

        let hasDigit = core.rangeOfCharacter(from: .decimalDigits) != nil
        let hasVerb = core.contains(where: { actionVerbs.contains($0) })

        // 裸参数/对象名且既无动词又无数值（如「倾斜角 A」「倾斜角 α」「截线 c」），大概率后半句还在组织数值
        if !hasDigit && !hasVerb && core.count <= 10 && bareParameterNouns.contains(where: { core.contains($0) }) {
            return true
        }

        if hasHardSentenceEnd && core.count >= 4 {
            return false
        }

        // 极短碎片（<= 2 字符且不在独立短指令白名单中）视为未说完，多留思考缓冲
        if core.count <= 2 && !hasDigit {
            return true
        }
        return false
    }

    /// 返回推荐的句末静音等待时长（毫秒）：完整口令快速响应，半句/停顿前缀给予宽裕续说窗口。
    public static func silenceDelayMilliseconds(for partialText: String, afterVADEnd: Bool = false) -> Int {
        if isLikelyIncompletePrefix(partialText) {
            return afterVADEnd ? 820 : 1450
        }
        return afterVADEnd ? 320 : 860
    }
}
