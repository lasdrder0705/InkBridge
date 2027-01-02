import AVFoundation
import Foundation
import InkBridgeKit
import Speech
import UIKit

// MARK: - 实时全双工 / 流式语音音频引擎（Swift 6 严格并发安全 + 多声道自适应 + 端侧 SenseVoice/NeuTTS 离线优先）

/// 进程级内存警告中继：iOS 收到低内存警告时自动通知 NeuTTS Mini 1 与 SenseVoice-Small 释放原生推理句柄。
@MainActor
enum LocalVoiceMemoryWarningRelay {
    private static var observer: NSObjectProtocol?

    static func installIfNeeded() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            NeuTTSLocalEngine.shared.handleMemoryWarning()
            Task {
                await SherpaSenseVoiceEngine.shared.handleMemoryWarning()
            }
        }
    }
}

/// 洁净室原生 Swift 实时语音音频引擎：
/// - 所有 Objective-C / CoreAudio / Speech / TCC 非 `@Sendable` 回调均通过 `nonisolated static` 隔离封装，
///   彻底杜绝 Swift 6 `@MainActor` 隐式注入 `_swift_task_checkIsolatedSwift` 引发后台线程 `SIGTRAP` 闪退；
/// - 端侧语音识别优先走本地 `SherpaSenseVoiceEngine` + `LocalStreamingASRSession`（内置 `silero_vad.int8.onnx`），
///   无需申请 Apple `SFSpeechRecognizer` 权限即可纯离线抗口音识别；未下载模型时按设置优雅回退系统听写；
/// - 端侧短句播报优先走本地 `NeuTTSLocalEngine` 24kHz 流式 PCM 直灌现有播放管线，Barge-In 毫秒级打断；
/// - 非原生音频流模式（Gemini 常规模型 / DeepSeek / Kimi / Claude 等）走高灵敏度全带宽 `.playAndRecord + .default` 录音通路，
///   不强开 VPIO 硬件语音处理，避免 iPad Pro M4 阵列降增益或无回调，且在端侧播报期间自动静默喂入防自听回环；
/// - 原生实时音频通道（Gemini Live / OpenAI Realtime）走 `.voiceChat` + VPIO 硬件回声消除全双工通路，
///   严格在 `engine.start()` 前完成全图挂接，杜绝 `_player_did_not_see_an_IO_cycle`；
/// - `installTap` 传 `format: nil` 并通过 `RealtimeAudioFormatConverter` 自动完成 1/2/4/9 声道 Discrete 下混与 16kHz 重采样，绝不输出全零静音。
@MainActor
final class RealtimeAudioEngine: NSObject, AudioSessionUser {

    enum AudioEngineError: Error, LocalizedError, Equatable {
        case microphoneDenied
        case speechRecognitionDenied
        case speechRecognizerUnavailable
        case onDeviceRecognitionUnavailable
        case localASRModelNotInstalled
        case audioSessionBusy
        case formatUnavailable
        case noAudioInputDetected
        case engineStartFailed(String)

        var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "未开启麦克风权限，请在「系统设置 → 墨页」允许访问麦克风，或点键盘图标输入口令。"
            case .speechRecognitionDenied:
                return "未开启语音识别权限，请在「系统设置 → 墨页」允许语音识别，或点键盘图标直接输入口令。"
            case .speechRecognizerUnavailable:
                return "当前系统语音识别暂不可用（请检查网络或系统听写设置），也可点键盘图标直接输入口令。"
            case .onDeviceRecognitionUnavailable:
                return "当前设备不支持或尚未下载本机中文离线语音识别模型（已开启「仅端侧语音识别」），请前往「设置 → 离线语音」下载 SenseVoice-Small 模型，或改用键盘输入。"
            case .localASRModelNotInstalled:
                return "尚未下载本地抗口音语音识别模型（SenseVoice-Small），请前往「设置 → 离线语音」下载（约 228 MB），或开启缺失自动回退开关 / 改用键盘输入。"
            case .audioSessionBusy:
                return "当前有其他笔记正在录音，请先停止录音再开启实时语音协同。"
            case .formatUnavailable:
                return "音频硬件格式初始化失败，请检查耳机或麦克风连接。"
            case .noAudioInputDetected:
                return "麦克风未收到音频输入，请检查系统麦克风占用或重新开启语音，也可点键盘图标输入口令。"
            case .engineStartFailed(let detail):
                return "音频引擎启动失败：\(detail)"
            }
        }
    }

    /// 端侧流式语音识别路由判定结果（纯值类型，便于单元测试全覆盖验证）。
    enum SpeechRecognitionBackendRoute: Equatable, Sendable {
        case localSenseVoice
        case systemSpeechRecognizer(strictOnDevice: Bool)
        case unavailable(AudioEngineError)
    }

    /// 端侧短句兜底 TTS 路由判定结果（纯值类型，便于单元测试全覆盖验证）。
    enum FallbackTTSBackendRoute: Equatable, Sendable {
        case localNeuTTS(voiceID: String)
        case systemSpeech
        case unavailable
    }

    nonisolated static func resolveSpeechRecognitionRoute(
        preferLocalSenseVoice: Bool,
        isLocalSenseVoiceAvailable: Bool,
        fallbackToSystemWhenMissing: Bool,
        strictOnDeviceOnly: Bool,
        hasCloudASRFallback: Bool
    ) -> SpeechRecognitionBackendRoute {
        if preferLocalSenseVoice {
            if isLocalSenseVoiceAvailable {
                return .localSenseVoice
            }
            if !fallbackToSystemWhenMissing && !hasCloudASRFallback {
                return .unavailable(.localASRModelNotInstalled)
            }
        }
        return .systemSpeechRecognizer(strictOnDevice: strictOnDeviceOnly)
    }

    nonisolated static func resolveFallbackTTSRoute(
        rawVoiceSelection: String?,
        localVoice: LocalVoiceSettingsBinding,
        isLocalNeuTTSAvailable: Bool
    ) -> FallbackTTSBackendRoute {
        let selection = NeuralTTSVoiceSelection.parse(rawVoiceSelection)
        if selection.isExplicitlyLocalSystem {
            return .systemSpeech
        }
        let wantsLocalNeuTTS = selection.isExplicitlyLocalNeuTTS || localVoice.preferLocalNeuTTS
        if wantsLocalNeuTTS {
            if isLocalNeuTTSAvailable {
                let voiceID = selection.resolvedNeuTTSVoiceID ?? localVoice.preferredNeuTTSVoiceID
                return .localNeuTTS(voiceID: voiceID)
            }
            return localVoice.fallbackToSystemVoiceWhenModelMissing ? .systemSpeech : .unavailable
        }
        return .systemSpeech
    }

    // MARK: 公开回调与电平状态

    var onPCMChunk: ((_ pcm16: Data, _ sampleRate: Int) -> Void)?
    var onUserSpeechStarted: ((_ overPlayback: Bool) -> Void)?
    var onUserSpeechEnded: (() -> Void)?
    var onBargeInDetected: (() -> Void)?
    var onMicLevelChanged: ((Double) -> Void)?
    var onFallbackTranscript: ((_ text: String, _ isFinal: Bool) -> Void)?
    var onUtteranceWAVCaptured: ((_ wavData: Data) -> Void)?
    var onRecognitionError: ((String) -> Void)?
    var onAudioInterrupted: ((String) -> Void)?
    var onPlaybackStateChanged: ((_ isPlaying: Bool) -> Void)?
    /// 另一窗口启动课堂录音要求让出音频会话时的独立回调（未设置时沿用 `onAudioInterrupted`，零影响既有调用方）。
    var onGiveWayToRecording: ((String) -> Void)?
    /// 音频路由切换并自动平滑恢复完成通知（不暂停会话、不弹窗报错）。
    var onRouteChangedAndRecovered: ((_ reason: AVAudioSession.RouteChangeReason) -> Void)?
    /// 开启 `autoResumeAfterSystemInterruption` 时，用于通知来电等真实系统中断的开始与结束恢复状态。
    var onSystemInterruptionChanged: ((_ began: Bool, _ didAutoResume: Bool, _ reason: String) -> Void)?

    /// 开启后在端侧同步维护 300ms Pre-Roll + 整句 16kHz mono PCM16 句段，句末输出 WAV 供 DeepSeek 云端 ASR 快轨使用。
    var captureUtteranceWAVForCloudASR: Bool = false
    /// 严格仅使用设备端离线语音识别（开启后绝不暗中回退云端；默认 `false` 保持既有智能混合策略）。
    var strictOnDeviceRecognitionOnly: Bool = false
    /// 首选语音识别语言区域（默认 `zh-CN`）。
    var preferredSpeechLocale: String = "zh-CN"
    /// 额外领域词表（与课堂默认词表合并喂给端侧识别器与数学后处理器）。
    var extraContextualStrings: [String] = []
    /// 当前画布/题目提取的上下文符号提示（喂给 SenseVoice `MathASRPhrasePostProcessor` 纠偏字母与术语）。
    var localASRContextHints: [String] = []
    /// 可选自定义静音断句时长计算器（毫秒）；为 `nil` 时沿用 `RealtimeSpeechEndpointPolicy`。
    var customEndpointDelayMsProvider: ((_ partialText: String, _ afterVADEnd: Bool) -> Int)?
    /// 系统来电等真实音频中断结束且系统提示 `.shouldResume` 时是否自动恢复采集（默认 `false` 保持既有助手行为）。
    var autoResumeAfterSystemInterruption: Bool = false
    /// 延迟打断开关（默认 `true`）：声学 VAD 检测到起音（如走动声、细小噪音）时绝不立即停播或触发 `onBargeInDetected`，
    /// 必须等 STT 识别出有效文字并准备发送时才由上层显式打断，彻底根治环境噪音误打断在途操作。
    var deferBargeInUntilTranscriptDispatched: Bool = true

    /// 可注入的本地端侧语音引擎（默认指向全局共享单例，便于单测注入 Mock）。
    var localTTSEngine: any LocalNeuralTTSEngineProtocol = NeuTTSLocalEngine.shared
    var localASREngine: any LocalASREngineProtocol = SherpaSenseVoiceEngine.shared
    var localVoiceSettingsProvider: @MainActor () -> LocalVoiceSettingsBinding = {
        UnifiedAIServiceStore.shared.bindings.localVoice
    }
    var realtimeVoiceSelectionProvider: @MainActor () -> String? = {
        UnifiedAIServiceStore.shared.bindings.realtimeVoice.voiceName
    }

    private(set) var isRunning = false
    private(set) var isMuted = false
    private(set) var isSpeakerMuted = false
    private(set) var isPlayingRemoteAudio = false
    private(set) var isExternalTTSPlaybackActive = false
    private(set) var isUsingOnDeviceSpeechRecognition = false
    private(set) var isUsingLocalSenseVoiceASR = false
    /// 是否正处于微信式「按住说话（PTT）」按住收音阶段。
    private(set) var isPushToTalkCaptureActive = false
    private(set) var micLevel: Double = 0
    /// 当前是否存在任意正在播放的扬声器输出（原生远端 PCM、本地 NeuTTS、系统回退人声或外部讲题播报）。
    var isPlayingAnyOutput: Bool {
        isPlayingRemoteAudio
            || isFallbackSynthesizerSpeaking
            || isLocalNeuTTSSpeaking
            || isExternalTTSPlaybackActive
    }
    var isHardwareVPIOActive: Bool { usesHardwareVPIO }
    var latestFallbackPartialTranscript: String { speechCoordinator.latestPartial }

    // MARK: 内部图与状态

    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var timePitchNode: AVAudioUnitTimePitch?
    private var playbackFormat: AVAudioFormat?
    private var inputSampleRate: Int = 16_000
    private var outputSampleRate: Int = 24_000
    private var startedInputSampleRate: Double = 0
    private var startedInputChannels: AVAudioChannelCount = 0
    private var startedAtWallTime: CFTimeInterval = 0
    private var managedPlaybackRate: Double = 1.0
    private var enableBargeIn = true
    private var usesFallbackSpeechRecognition = false
    private var canUseLocalSpeechRecognition = false
    private var usesHardwareVPIO = false
    private var isPausedBySystemInterruption = false
    private var isCandidateBargeInWindow = false
    private var candidateBargeInSuspendTask: Task<Void, Never>?
    private var routeRecoveryTask: Task<Void, Never>?

    // dBFS 对数声学 VAD（自适应底噪 + 播音初段 350ms AEC 防误打断护盾 + 760ms 自然句末停顿，杜绝句中思考被半截切走）
    private var vad = AcousticVoiceActivityDetector(
        playbackGuardMs: 350,
        normalStartHoldMs: 90,
        bargeInStartHoldMs: 200,
        endSilenceMs: 760
    )
    private var pendingPlaybackBuffers = 0
    private var playbackGeneration = 0
    private var playbackStartedAt: CFTimeInterval?
    private var playbackPCMAligner = PCM16EvenByteAligner()
    private var receivedTapBuffersCount = 0
    private var audioFlowWatchdogTask: Task<Void, Never>?
    private var lastReportedPlaybackActive = false

    // 16kHz PCM16 Pre-Roll (300ms) + 整句录音缓冲（上限 12 秒，专供云端 ASR 快轨）
    private var preRollPCM = Data()
    private var utterancePCM = Data()
    private let maxPreRollBytes = 16_000 * 2 * 300 / 1_000   // 9600 bytes ≈ 300ms @ 16kHz Int16
    private let maxUtteranceBytes = 16_000 * 2 * 12          // 384KB ≈ 12s 上限
    private let minUtteranceBytes = 16_000 * 2 * 240 / 1_000 // 7680 bytes ≈ 240ms 最短有效句

    // 端侧流式识别（优先本地 SenseVoice-Small + Silero VAD，未下载按配置降级系统 SFSpeechRecognizer）
    private enum LocalASRFeedItem: Sendable {
        case pcm([Float])
        case flushCurrentUtterance
        case resetUtterance
    }

    private var localASRSession: LocalStreamingASRSession?
    private var localASRFeedTask: Task<Void, Never>?
    private var localASRStreamContinuation: AsyncStream<LocalASRFeedItem>.Continuation?
    private var localASRManualCommitTask: Task<Void, Never>?
    private var localASREndpointSilenceMs: Int = 650

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechCoordinator = FallbackSpeechRecognitionCoordinator()
    private var endpointTimer: Task<Void, Never>?
    private var recognitionRetryTask: Task<Void, Never>?
    private var muteFlushFallbackTask: Task<Void, Never>?
    private var isSystemRecognitionDrainingForMute = false
    private var isSimulatedSystemRecognitionActiveForTesting = false
    private(set) var simulatedSystemRecognitionRestartCountForTesting = 0
    /// 智能高精度识别策略：默认优先采用完整云端/混合中文听写（大幅提升「调成/倾斜角/曲率/α」识别率），断网或 #203 报错时自动翻转一次到端侧离线引擎。
    private var preferOnDeviceRecognition = false
    private var didFlipOnDeviceMode = false
    private let tapGate = AudioTapRuntimeGate()

    // 短句兜底播报（优先本地 NeuTTS Mini 1 流式 24kHz PCM，未下载按配置回退 AVSpeechSynthesizer）
    private var fallbackLocalTTSPlaybackTask: Task<Void, Never>?
    private var fallbackLocalTTSGeneration: UInt64 = 0
    private var isLocalNeuTTSSpeaking = false
    private var lastPrewarmedLocalTTSAt: CFTimeInterval = 0

    private var fallbackSynthesizer: AVSpeechSynthesizer?
    private var synthesizerDelegateProxy: SpeechSynthesizerDelegateProxy?
    private var isFallbackSynthesizerSpeaking = false
    private var pendingFallbackUtteranceIDs: Set<ObjectIdentifier> = []
    private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    private nonisolated(unsafe) var routeObserver: NSObjectProtocol?

    /// 跨并发域线程安全音频门控与缓冲转发盒（由实时音频线程与主线程共享，零 MainActor 依赖）。
    private final class AudioTapRuntimeGate: @unchecked Sendable {
        private struct SequencedSpeechChunk {
            let seq: UInt64
            let buffer: AVAudioPCMBuffer
            let frameCount: Int
        }

        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var localASRContinuation: AsyncStream<LocalASRFeedItem>.Continuation?
        private var converter: RealtimeAudioFormatConverter?
        private var targetPCM16SampleRate: Int = 16_000
        private var sendToSpeechRecognizer: Bool = false
        private var suspendSpeechFeedForTTS: Bool = false
        private var muted: Bool = false

        // 播音防自听期间维护约 300ms @ 16kHz 预卷环，仅在真插话解除门控时一次性无重复拼入首音节
        private let maxSpeechPreRollFrames = 4_800
        private var speechPreRollRing: [SequencedSpeechChunk] = []
        private var speechPreRollFrames = 0
        private var nextSpeechChunkSeq: UInt64 = 1
        private var lastFedSpeechSeq: UInt64 = 0

        func configure(
            targetPCM16SampleRate: Int,
            sendToSpeechRecognizer: Bool,
            initialFormat: AVAudioFormat?,
            preserveSuspendState: Bool = false
        ) {
            lock.lock()
            self.targetPCM16SampleRate = targetPCM16SampleRate
            self.sendToSpeechRecognizer = sendToSpeechRecognizer
            if !preserveSuspendState {
                self.suspendSpeechFeedForTTS = false
                self.muted = false
            }
            self.speechPreRollRing.removeAll(keepingCapacity: true)
            self.speechPreRollFrames = 0
            if let initialFormat {
                self.converter = RealtimeAudioFormatConverter(
                    sourceFormat: initialFormat,
                    pcm16SampleRate: targetPCM16SampleRate
                )
            } else {
                self.converter = nil
            }
            lock.unlock()
        }

        func setRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
            lock.lock()
            self.request = request
            lock.unlock()
        }

        var hasActiveRecognitionRequest: Bool {
            lock.withLock { self.request != nil }
        }

        func setLocalASRContinuation(_ continuation: AsyncStream<LocalASRFeedItem>.Continuation?) {
            lock.lock()
            self.localASRContinuation = continuation
            lock.unlock()
        }

        func setMuted(_ muted: Bool, flushLocalASR: Bool = false, resetLocalASR: Bool = false) {
            var target: AsyncStream<LocalASRFeedItem>.Continuation?
            lock.lock()
            self.muted = muted
            if flushLocalASR || resetLocalASR {
                target = self.localASRContinuation
            }
            lock.unlock()
            if let target {
                if resetLocalASR {
                    target.yield(.resetUtterance)
                } else if flushLocalASR {
                    target.yield(.flushCurrentUtterance)
                }
            }
        }

        func yieldLocalASRReset() {
            let target = lock.withLock { self.localASRContinuation }
            target?.yield(.resetUtterance)
        }

        /// 供测试路径按与真实音频线程完全一致的静音门控规则向本地 ASR 投递帧。
        func yieldLocalASRSamplesIfUnmuted(_ samples: [Float]) -> Bool {
            guard !samples.isEmpty else { return false }
            let target: AsyncStream<LocalASRFeedItem>.Continuation? = lock.withLock {
                guard !self.muted, !self.suspendSpeechFeedForTTS else { return nil }
                return self.localASRContinuation
            }
            guard let target else { return false }
            target.yield(.pcm(samples))
            return true
        }

        func setSuspendSpeechFeedForTTS(_ suspended: Bool, drainPreRoll: Bool = false) {
            var targetRequest: SFSpeechAudioBufferRecognitionRequest?
            var targetLocalContinuation: AsyncStream<LocalASRFeedItem>.Continuation?
            var chunksToDrain: [AVAudioPCMBuffer] = []
            lock.lock()
            self.suspendSpeechFeedForTTS = suspended
            if !suspended {
                if drainPreRoll, !self.muted {
                    if let req = self.request {
                        targetRequest = req
                    } else if let localCont = self.localASRContinuation {
                        targetLocalContinuation = localCont
                    }
                    if targetRequest != nil || targetLocalContinuation != nil {
                        for item in speechPreRollRing where item.seq > lastFedSpeechSeq {
                            chunksToDrain.append(item.buffer)
                            lastFedSpeechSeq = item.seq
                        }
                    }
                }
                speechPreRollRing.removeAll(keepingCapacity: true)
                speechPreRollFrames = 0
            }
            lock.unlock()

            if let req = targetRequest {
                for buf in chunksToDrain {
                    req.append(buf)
                }
            } else if let localCont = targetLocalContinuation {
                for buf in chunksToDrain {
                    if let samples = Self.extractFloat32Samples(from: buf) {
                        localCont.yield(.pcm(samples))
                    }
                }
            }
        }

        func reset() {
            lock.lock()
            self.request = nil
            self.localASRContinuation = nil
            self.converter = nil
            self.sendToSpeechRecognizer = false
            self.suspendSpeechFeedForTTS = false
            self.muted = false
            self.speechPreRollRing.removeAll(keepingCapacity: false)
            self.speechPreRollFrames = 0
            self.nextSpeechChunkSeq = 1
            self.lastFedSpeechSeq = 0
            lock.unlock()
        }

        /// 在实时音频线程安全执行：自适应创建/更新转换器，下混多声道，喂给本地 SenseVoice 或系统 `SFSpeechRecognizer`，并返回 PCM16 + 最大声道 RMS。
        func processTapBuffer(_ buffer: AVAudioPCMBuffer) -> (pcm16: Data?, linearRMS: Double, sampleRate: Int) {
            let linearRMS = RealtimeAudioFormatConverter.computeMaxChannelLinearRMS(buffer)
            lock.lock()
            let isMuted = self.muted
            let wantsSpeech = self.sendToSpeechRecognizer && !isMuted
            let isSuspendedForTTS = self.suspendSpeechFeedForTTS
            let activeRequest = (wantsSpeech && !isSuspendedForTTS) ? self.request : nil
            let activeLocalASR = (wantsSpeech && !isSuspendedForTTS) ? self.localASRContinuation : nil
            let rate = self.targetPCM16SampleRate
            var activeConverter = self.converter
            if activeConverter == nil, buffer.format.sampleRate > 0, buffer.format.channelCount > 0 {
                activeConverter = RealtimeAudioFormatConverter(
                    sourceFormat: buffer.format,
                    pcm16SampleRate: rate
                )
                self.converter = activeConverter
            }
            lock.unlock()

            guard !isMuted else {
                return (nil, 0, rate)
            }

            if wantsSpeech {
                if let speechBuffer = activeConverter?.convertToSpeechFloat32(buffer) {
                    if let activeRequest {
                        activeRequest.append(speechBuffer)
                    } else if let activeLocalASR {
                        if let samples = Self.extractFloat32Samples(from: speechBuffer) {
                            activeLocalASR.yield(.pcm(samples))
                        }
                    } else if isSuspendedForTTS, let copied = Self.copyFloat32Buffer(speechBuffer) {
                        lock.lock()
                        let seq = nextSpeechChunkSeq
                        nextSpeechChunkSeq &+= 1
                        let frames = Int(copied.frameLength)
                        speechPreRollRing.append(SequencedSpeechChunk(seq: seq, buffer: copied, frameCount: frames))
                        speechPreRollFrames += frames
                        while speechPreRollFrames > maxSpeechPreRollFrames && speechPreRollRing.count > 1 {
                            let removed = speechPreRollRing.removeFirst()
                            speechPreRollFrames -= removed.frameCount
                        }
                        lock.unlock()
                    }
                } else if let activeRequest {
                    // 极端兜底：仅当转换器不可用时才直传原始缓冲
                    activeRequest.append(buffer)
                }
            }
            let pcmData = activeConverter?.convertToPCM16Data(buffer)
            return (pcmData, linearRMS, rate)
        }

        private static func extractFloat32Samples(from buffer: AVAudioPCMBuffer) -> [Float]? {
            let count = Int(buffer.frameLength)
            guard count > 0, let ptr = buffer.floatChannelData?[0] else { return nil }
            return Array(UnsafeBufferPointer(start: ptr, count: count))
        }

        private static func copyFloat32Buffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            guard source.frameLength > 0,
                  let dst = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength),
                  let srcPtr = source.floatChannelData?[0],
                  let dstPtr = dst.floatChannelData?[0] else {
                return nil
            }
            dst.frameLength = source.frameLength
            dstPtr.update(from: srcPtr, count: Int(source.frameLength))
            return dst
        }
    }

    private final class SpeechSynthesizerDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        let onUtteranceEvent: @Sendable (_ utteranceID: ObjectIdentifier, _ isFinished: Bool) -> Void

        init(onUtteranceEvent: @escaping @Sendable (_ utteranceID: ObjectIdentifier, _ isFinished: Bool) -> Void) {
            self.onUtteranceEvent = onUtteranceEvent
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
            onUtteranceEvent(ObjectIdentifier(utterance), false)
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            onUtteranceEvent(ObjectIdentifier(utterance), true)
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            onUtteranceEvent(ObjectIdentifier(utterance), true)
        }
    }

    override init() {
        super.init()
        LocalVoiceMemoryWarningRelay.installIfNeeded()
        RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
    }

    deinit {
        if let token = interruptionObserver { NotificationCenter.default.removeObserver(token) }
        if let token = routeObserver { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - 权限申请（严格 nonisolated，防止 Swift 6 在 TCC 后台队列触发 MainActor 断言闪退）

    nonisolated static func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    nonisolated static func requestSpeechRecognitionPermission() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    // MARK: - 启动 / 停止

    func start(
        inputSampleRate: Int = 16_000,
        outputSampleRate: Int = 24_000,
        enableBargeIn: Bool = true,
        useFallbackSpeechRecognition: Bool = false,
        startMuted: Bool = false
    ) async throws {
        try Task.checkCancellation()
        stop()

        let micGranted = await Self.requestMicrophonePermission()
        try Task.checkCancellation()
        guard micGranted else { throw AudioEngineError.microphoneDenied }

        // 端侧流式识别模式下：优先检测本地 SenseVoice-Small + Silero VAD，仅需麦克风权限即可纯离线识别；
        // 仅当未下载模型且允许回退（或用户主动关闭本地识别）时才请求 Apple SFSpeechRecognizer 权限与可用性。
        var canUseLocalSpeech = false
        var willUseLocalSenseVoice = false
        if useFallbackSpeechRecognition {
            let localVoice = localVoiceSettingsProvider()
            let localASRReady: Bool = localVoice.preferLocalSenseVoiceASR
                ? await localASREngine.isAvailable
                : false
            try Task.checkCancellation()

            let route = Self.resolveSpeechRecognitionRoute(
                preferLocalSenseVoice: localVoice.preferLocalSenseVoiceASR,
                isLocalSenseVoiceAvailable: localASRReady,
                fallbackToSystemWhenMissing: localVoice.fallbackToSystemVoiceWhenModelMissing,
                strictOnDeviceOnly: strictOnDeviceRecognitionOnly,
                hasCloudASRFallback: captureUtteranceWAVForCloudASR
            )

            switch route {
            case .localSenseVoice:
                willUseLocalSenseVoice = true
                canUseLocalSpeech = true
            case .unavailable(let err):
                throw err
            case .systemSpeechRecognizer(let strictOnDevice):
                let speechOK = await Self.requestSpeechRecognitionPermission()
                try Task.checkCancellation()
                if !speechOK {
                    if !captureUtteranceWAVForCloudASR {
                        throw AudioEngineError.speechRecognitionDenied
                    }
                } else if let recognizer = Self.resolveAvailableSpeechRecognizer(preferredLocale: preferredSpeechLocale) {
                    if strictOnDevice && !recognizer.supportsOnDeviceRecognition {
                        throw AudioEngineError.onDeviceRecognitionUnavailable
                    }
                    canUseLocalSpeech = true
                } else if !captureUtteranceWAVForCloudASR {
                    throw AudioEngineError.speechRecognizerUnavailable
                }
            }
        }

        // 仅原生实时全双工（Gemini Live / OpenAI Realtime）启用 .voiceChat + VPIO；
        // 端侧识别 + 流式模型走全带宽 .default 录音，彻底消除 iPad Pro M4 上 VPIO 压低人声与无回调故障。
        let useDuplexVPIO = !useFallbackSpeechRecognition
        let claimed = try await AudioSessionOwner.shared.claimLiveVoice(for: self, duplex: useDuplexVPIO)
        guard claimed else { throw AudioEngineError.audioSessionBusy }
        if Task.isCancelled {
            if !isRunning { AudioSessionOwner.shared.releaseLiveVoice(by: self) }
            throw CancellationError()
        }

        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = outputSampleRate
        self.enableBargeIn = enableBargeIn
        self.usesFallbackSpeechRecognition = useFallbackSpeechRecognition
        self.canUseLocalSpeechRecognition = canUseLocalSpeech
        self.isUsingLocalSenseVoiceASR = willUseLocalSenseVoice
        self.usesHardwareVPIO = useDuplexVPIO
        self.isMuted = startMuted
        self.isPushToTalkCaptureActive = false
        self.isFallbackSynthesizerSpeaking = false
        self.isLocalNeuTTSSpeaking = false
        self.isExternalTTSPlaybackActive = false
        self.isPausedBySystemInterruption = false
        self.isUsingOnDeviceSpeechRecognition = willUseLocalSenseVoice || strictOnDeviceRecognitionOnly
        self.pendingFallbackUtteranceIDs.removeAll(keepingCapacity: true)
        self.lastReportedPlaybackActive = false
        self.preferOnDeviceRecognition = strictOnDeviceRecognitionOnly
        self.didFlipOnDeviceMode = false
        self.receivedTapBuffersCount = 0
        self.vad.reset()
        self.preRollPCM.removeAll(keepingCapacity: true)
        self.utterancePCM.removeAll(keepingCapacity: true)
        self.playbackPCMAligner.reset()
        self.playbackStartedAt = nil
        self.pendingPlaybackBuffers = 0
        self.playbackGeneration += 1
        self.speechCoordinator.reset()
        self.startedAtWallTime = CACurrentMediaTime()

        do {
            // 始终挂载 PCM 播音节点，确保本地 NeuTTS Mini 1 及云端神经 TTS 在非 VPIO 流式模式下同样可零卡顿直出 24kHz PCM
            try buildAndStartGraph(
                inputSampleRate: inputSampleRate,
                outputSampleRate: outputSampleRate,
                enableVPIO: useDuplexVPIO,
                attachPlaybackPlayer: true
            )
            installSessionObservers()
            isRunning = true

            if startMuted {
                // 按住说话待命模式：先原子锁死麦克风闸门，确保环境音 0 帧泄入 ASR / 远端通道
                tapGate.setMuted(true, flushLocalASR: false)
            }

            if useFallbackSpeechRecognition && willUseLocalSenseVoice {
                startLocalSenseVoiceSession()
            } else if useFallbackSpeechRecognition && canUseLocalSpeech && !startMuted {
                try startFallbackRecognitionTask()
            }
            armAudioFlowWatchdog()
            prewarmLocalTTSEngineIfReady(force: true)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        isRunning = false
        isPausedBySystemInterruption = false
        isPushToTalkCaptureActive = false
        playbackGeneration += 1
        routeRecoveryTask?.cancel()
        routeRecoveryTask = nil
        candidateBargeInSuspendTask?.cancel()
        candidateBargeInSuspendTask = nil
        isCandidateBargeInWindow = false
        audioFlowWatchdogTask?.cancel()
        audioFlowWatchdogTask = nil
        endpointTimer?.cancel()
        endpointTimer = nil
        recognitionRetryTask?.cancel()
        recognitionRetryTask = nil
        muteFlushFallbackTask?.cancel()
        muteFlushFallbackTask = nil
        isSystemRecognitionDrainingForMute = false
        isSimulatedSystemRecognitionActiveForTesting = false
        speechCoordinator.reset()
        stopLocalSenseVoiceSession()
        stopFallbackRecognitionTask()
        cancelLocalFallbackTTSSynthesis()
        tapGate.reset()
        pendingFallbackUtteranceIDs.removeAll(keepingCapacity: false)
        fallbackSynthesizer?.stopSpeaking(at: .immediate)
        fallbackSynthesizer?.delegate = nil
        fallbackSynthesizer = nil
        synthesizerDelegateProxy = nil
        isFallbackSynthesizerSpeaking = false
        isLocalNeuTTSSpeaking = false
        isExternalTTSPlaybackActive = false
        isUsingOnDeviceSpeechRecognition = false
        isUsingLocalSenseVoiceASR = false

        if let token = interruptionObserver {
            NotificationCenter.default.removeObserver(token)
            interruptionObserver = nil
        }
        if let token = routeObserver {
            NotificationCenter.default.removeObserver(token)
            routeObserver = nil
        }

        if let playerNode {
            playerNode.stop()
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        playerNode = nil
        timePitchNode = nil
        engine = nil
        playbackFormat = nil
        usesHardwareVPIO = false
        canUseLocalSpeechRecognition = false
        startedInputSampleRate = 0
        startedInputChannels = 0
        isPlayingRemoteAudio = false
        playbackStartedAt = nil
        playbackPCMAligner.reset()
        pendingPlaybackBuffers = 0
        receivedTapBuffersCount = 0
        micLevel = 0
        vad.reset()
        preRollPCM.removeAll(keepingCapacity: false)
        utterancePCM.removeAll(keepingCapacity: false)
        if lastReportedPlaybackActive {
            lastReportedPlaybackActive = false
            onPlaybackStateChanged?(false)
        }
        AudioSessionOwner.shared.releaseLiveVoice(by: self)
    }

    /// 切换麦克风静音状态：
    /// - 当 `muted == true` 且 `flushPendingSpeech == true` 时，先原子阻断所有后续新麦克风帧，
    ///   同时立即结算/冲刷静音前尚未提交的语音（本地 SenseVoice 尾音队列 flush、系统 SFSpeech `endAudio()` + 短兜底提交、
    ///   DeepSeek 云端 WAV 缓冲结算），绝不取消在途思考、语音播报与音频引擎本身；
    /// - 当 `muted == false` 时无缝恢复麦克风采集与端侧识别。
    func setMuted(_ muted: Bool, flushPendingSpeech: Bool = false) {
        if muted {
            let wasSpeaking = vad.isSpeaking
            let hadPendingPartial = !speechCoordinator.latestPartial
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hadPendingCloudWAV = captureUtteranceWAVForCloudASR && utterancePCM.count >= minUtteranceBytes
            let pendingCloudPCM = hadPendingCloudWAV ? utterancePCM : Data()

            isMuted = true
            endpointTimer?.cancel()
            endpointTimer = nil
            recognitionRetryTask?.cancel()
            recognitionRetryTask = nil
            muteFlushFallbackTask?.cancel()
            muteFlushFallbackTask = nil
            // 立刻复位声学 VAD，彻底杜绝静音后 vad.isSpeaking 永久卡 true 导致断句计时器空转或失灵
            vad.reset()
            micLevel = 0
            onMicLevelChanged?(0)
            utterancePCM.removeAll(keepingCapacity: true)
            preRollPCM.removeAll(keepingCapacity: true)

            let shouldFlushLocalSenseVoice = flushPendingSpeech
                && isRunning
                && usesFallbackSpeechRecognition
                && isUsingLocalSenseVoiceASR
            tapGate.setMuted(true, flushLocalASR: shouldFlushLocalSenseVoice)

            guard flushPendingSpeech, isRunning else {
                if isRunning && usesFallbackSpeechRecognition && !isUsingLocalSenseVoiceASR {
                    stopFallbackRecognitionTask()
                }
                return
            }

            if hadPendingCloudWAV, !pendingCloudPCM.isEmpty {
                let wav = RealtimeWAVEncoder.encodePCM16ToWAV(
                    pcm16Data: pendingCloudPCM,
                    sampleRate: 16_000,
                    channels: 1
                )
                onUtteranceWAVCaptured?(wav)
            }

            if usesFallbackSpeechRecognition {
                if isUsingLocalSenseVoiceASR {
                    // 正常情况下由 tapGate 原子入队的 `.flushCurrentUtterance` 按 FIFO 严格排在尾音后触发；
                    // 若流通道尚未建立但已有未提交 partial，则立即兜底结算。
                    if localASRStreamContinuation == nil && hadPendingPartial {
                        let decision = speechCoordinator.commitPendingOnSilence(generation: nil)
                        if case .commitFinal(let committed, _) = decision {
                            onFallbackTranscript?(committed, true)
                            speechCoordinator.beginNextGeneration()
                        }
                    }
                } else {
                    flushSystemSpeechRecognizerOnMute(
                        wasSpeaking: wasSpeaking,
                        hadPendingPartial: hadPendingPartial
                    )
                }
            }
            return
        }

        // 取消静音：无缝恢复收音与端侧语音识别
        muteFlushFallbackTask?.cancel()
        muteFlushFallbackTask = nil
        let wasDrainingSystemRecognition = isSystemRecognitionDrainingForMute
        isSystemRecognitionDrainingForMute = false
        isMuted = false
        vad.reset()
        tapGate.setMuted(false)
        if isRunning && usesFallbackSpeechRecognition && canUseLocalSpeechRecognition && !isUsingLocalSenseVoiceASR {
            if wasDrainingSystemRecognition {
                // 450ms 静音收口窗口内用户快速取消静音：先兜底结算尚未吐出的 pending partial（绝不丢失），
                // 再强制重启全新识别请求重新绑定 tapGate，杜绝 tapGate.request 残留为 nil 导致取消静音后收音失明。
                let decision = speechCoordinator.commitPendingOnSilence(generation: nil)
                if case .commitFinal(let committed, _) = decision {
                    onFallbackTranscript?(committed, true)
                }
                if isSimulatedSystemRecognitionActiveForTesting {
                    simulatedSystemRecognitionRestartCountForTesting += 1
                    speechCoordinator.beginNextGeneration()
                    tapGate.setRecognitionRequest(SFSpeechAudioBufferRecognitionRequest())
                } else {
                    restartFallbackTaskSafely()
                }
            } else if recognitionTask == nil {
                if isSimulatedSystemRecognitionActiveForTesting {
                    if !tapGate.hasActiveRecognitionRequest {
                        simulatedSystemRecognitionRestartCountForTesting += 1
                        speechCoordinator.beginNextGeneration()
                        tapGate.setRecognitionRequest(SFSpeechAudioBufferRecognitionRequest())
                    }
                } else {
                    restartFallbackTaskSafely()
                }
            }
        }
    }

    private func flushSystemSpeechRecognizerOnMute(wasSpeaking: Bool, hadPendingPartial: Bool) {
        guard hadPendingPartial || wasSpeaking else {
            if isSimulatedSystemRecognitionActiveForTesting {
                isSystemRecognitionDrainingForMute = false
                tapGate.setRecognitionRequest(nil)
            } else {
                stopFallbackRecognitionTask()
            }
            return
        }
        if (recognitionRequest != nil && recognitionTask != nil) || isSimulatedSystemRecognitionActiveForTesting {
            let activeGeneration = speechCoordinator.currentGeneration
            // 先断开音频喂入并标记 draining 态，再仅调用 endAudio()（不 cancel），让系统识别器加速吐出最终尾字 `isFinal = true`
            isSystemRecognitionDrainingForMute = true
            tapGate.setRecognitionRequest(nil)
            recognitionRequest?.endAudio()
            muteFlushFallbackTask?.cancel()
            muteFlushFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self, self.isRunning, self.isMuted else { return }
                self.muteFlushFallbackTask = nil
                self.isSystemRecognitionDrainingForMute = false
                self.commitFallbackTranscriptIfReady(generation: activeGeneration)
                if self.isMuted {
                    if self.isSimulatedSystemRecognitionActiveForTesting {
                        self.tapGate.setRecognitionRequest(nil)
                    } else {
                        self.stopFallbackRecognitionTask()
                    }
                }
            }
            return
        }
        if hadPendingPartial {
            commitFallbackTranscriptIfReady(generation: nil)
        }
    }

    func setSpeakerMuted(_ muted: Bool) {
        isSpeakerMuted = muted
        playerNode?.volume = muted ? 0.0 : 1.0
        if muted {
            stopOutputPlayback(drainPreRollForBargeIn: false)
        }
    }

    /// 异步预热本地 NeuTTS Mini 1 引擎（唤醒模型/ANE，压低首音延迟）。
    func prewarmLocalTTSEngineIfReady(force: Bool = false) {
        let now = CACurrentMediaTime()
        if !force && (now - lastPrewarmedLocalTTSAt) < 20.0 {
            return
        }
        let localVoice = localVoiceSettingsProvider()
        guard localVoice.preferLocalNeuTTS else { return }
        lastPrewarmedLocalTTSAt = now
        let engine = localTTSEngine
        Task.detached(priority: .utility) {
            guard await engine.isAvailable else { return }
            try? await engine.prepare()
        }
    }

    /// 供同进程共享语音输出（如讲题 `AVSpeechSynthesizer`）同步播音状态，共享同一套防自听门控与 VAD 打断护盾。
    func setExternalTTSPlaybackActive(_ active: Bool, drainPreRollOnUnsuspend: Bool = false) {
        let changed = (isExternalTTSPlaybackActive != active)
        isExternalTTSPlaybackActive = active
        if active && !isPlayingRemoteAudio && !isFallbackSynthesizerSpeaking && playbackStartedAt == nil {
            playbackStartedAt = CACurrentMediaTime()
        }
        if changed || drainPreRollOnUnsuspend {
            syncPlaybackActivityAndNotify(drainPreRollOnUnsuspend: drainPreRollOnUnsuspend)
        }
    }

    /// 动态调整播音期免按键插话总开关。
    func updateBargeInEnabled(_ enabled: Bool) {
        enableBargeIn = enabled
    }

    /// 动态调整声学 VAD 的插话灵敏度与句末静音阈值（不中断当前录音会话）。
    func updateVADSensitivity(_ sensitivity: Double, silenceCommitSeconds: Double? = nil) {
        let clamped = min(1.0, max(0.1, sensitivity))
        let bargeInHoldMs = Int((275.0 - clamped * 145.0).rounded()) // 约 130ms..260ms
        let endSilenceMs = silenceCommitSeconds.map { max(380, Int(($0 * 1000.0).rounded())) } ?? vad.endSilenceMs
        if let silenceCommitSeconds {
            localASREndpointSilenceMs = max(350, Int((silenceCommitSeconds * 1000.0).rounded()))
        }
        vad = AcousticVoiceActivityDetector(
            playbackGuardMs: 320,
            normalStartHoldMs: 90,
            bargeInStartHoldMs: bargeInHoldMs,
            endSilenceMs: endSilenceMs
        )
    }

    /// 立即提交当前已识别的端侧转写文本（对应「说完了」按钮）。
    @discardableResult
    func commitFallbackTranscriptNow() -> Bool {
        guard isRunning, usesFallbackSpeechRecognition else { return false }
        endpointTimer?.cancel()
        endpointTimer = nil

        if isUsingLocalSenseVoiceASR, let session = localASRSession {
            let language = localVoiceSettingsProvider().asrLanguageMode
            let hints = mergedLocalASRContextHints()
            localASRManualCommitTask?.cancel()
            localASRManualCommitTask = Task { @MainActor [weak self] in
                let event = await session.finishCurrentUtterance(language: language, contextHints: hints)
                guard !Task.isCancelled, let self, self.isRunning, self.isUsingLocalSenseVoiceASR else { return }
                if case .final(let result) = event {
                    self.handleLocalStreamingASREvent(.final(result))
                    return
                }
                let decision = self.speechCoordinator.commitPendingOnSilence(generation: nil)
                if case .commitFinal(let committed, _) = decision {
                    self.onFallbackTranscript?(committed, true)
                    self.speechCoordinator.beginNextGeneration()
                }
            }
            return true
        }

        let decision = speechCoordinator.commitPendingOnSilence(generation: nil)
        if case .commitFinal(let committed, let restartTask) = decision {
            onFallbackTranscript?(committed, true)
            if restartTask, isRunning, usesFallbackSpeechRecognition, canUseLocalSpeechRecognition {
                restartFallbackTaskSafely()
            }
            return true
        }
        return false
    }

    /// 当设置页动态切换「仅本机端侧识别」时，在不拆音频图的前提下立即生效。
    func reconfigureFallbackRecognitionMode(strictOnDeviceOnly: Bool, localeIdentifier: String? = nil) throws {
        self.strictOnDeviceRecognitionOnly = strictOnDeviceOnly
        if let localeIdentifier, !localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.preferredSpeechLocale = localeIdentifier
        }
        self.preferOnDeviceRecognition = strictOnDeviceOnly
        self.didFlipOnDeviceMode = false
        guard isRunning, usesFallbackSpeechRecognition, canUseLocalSpeechRecognition else { return }
        if isUsingLocalSenseVoiceASR {
            // 本地 SenseVoice-Small 本身即为 100% 离线端侧多语种识别，无需重建 SFSpeechRecognizer
            isUsingOnDeviceSpeechRecognition = true
            return
        }
        try startFallbackRecognitionTask()
    }

    /// 统一同步非 VPIO 麦门控与播音活跃态回调，确保 UI 胶囊状态与语音播报真实起止严丝合缝。
    private func syncPlaybackActivityAndNotify(drainPreRollOnUnsuspend: Bool = false) {
        let active = isRunning && !isSpeakerMuted && isPlayingAnyOutput
        let becameActive = active && !lastReportedPlaybackActive
        if !active {
            isCandidateBargeInWindow = false
            candidateBargeInSuspendTask?.cancel()
            candidateBargeInSuspendTask = nil
        }
        if !usesHardwareVPIO {
            // 延迟打断候选识别窗口或按住说话收音期间暂不关死识别闸门，保证播音中用户真开口仍可转写为文字
            let shouldSuspend = active && !isCandidateBargeInWindow && !isPushToTalkCaptureActive
            tapGate.setSuspendSpeechFeedForTTS(shouldSuspend, drainPreRoll: !shouldSuspend && drainPreRollOnUnsuspend)
        }
        if becameActive, isUsingLocalSenseVoiceASR, let session = localASRSession {
            Task { await session.reset() }
        }
        if !active {
            playbackStartedAt = nil
        }
        if active != lastReportedPlaybackActive {
            lastReportedPlaybackActive = active
            onPlaybackStateChanged?(active)
        }
    }

    // MARK: - 下行 PCM 流式播放与瞬时打断清空（含 2 字节偶对齐护盾）

    func enqueueOutputPCM16(_ pcmData: Data, sampleRate: Int) {
        guard isRunning, !isSpeakerMuted, !pcmData.isEmpty, let player = playerNode else { return }
        guard let targetFormat = playbackFormat else { return }

        let alignedPCM = playbackPCMAligner.append(pcmData)
        guard !alignedPCM.isEmpty else { return }

        let sourceSampleRate = Double(max(sampleRate, 8_000))
        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sourceSampleRate,
            channels: 1,
            interleaved: true
        ) else { return }

        let frameCount = AVAudioFrameCount(alignedPCM.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let srcBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount),
              let dstInt16 = srcBuffer.int16ChannelData?[0] else { return }
        srcBuffer.frameLength = frameCount
        alignedPCM.copyBytes(to: UnsafeMutableRawBufferPointer(start: dstInt16, count: Int(frameCount) * 2))

        // 转换至 playerNode 预设的 Float32 格式进行零卡顿调度
        guard let bufferToSchedule = Self.convertToFloatPlaybackBuffer(
            source: srcBuffer,
            targetFormat: targetFormat
        ) else { return }

        let scheduledGeneration = playbackGeneration
        player.volume = isSpeakerMuted ? 0.0 : 1.0
        if !isPlayingRemoteAudio && !isFallbackSynthesizerSpeaking {
            playbackStartedAt = CACurrentMediaTime()
        }
        pendingPlaybackBuffers += 1
        isPlayingRemoteAudio = true
        syncPlaybackActivityAndNotify()
        if !player.isPlaying, engine?.isRunning == true {
            player.play()
        }
        Self.schedulePlaybackBufferOffMainActor(player: player, buffer: bufferToSchedule) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == scheduledGeneration else { return }
                self.pendingPlaybackBuffers = max(0, self.pendingPlaybackBuffers - 1)
                if self.pendingPlaybackBuffers == 0 {
                    self.isPlayingRemoteAudio = false
                    self.syncPlaybackActivityAndNotify()
                }
            }
        }
    }

    /// 通用流式兜底模式短句朗读：
    /// - 优先走本地离线 `NeuTTSLocalEngine`（24kHz 流式 PCM 直接推送至 `enqueueOutputPCM16` 播放管线，支持 Barge-In 毫秒打断）；
    /// - 仅当本地 NeuTTS 模型未下载且允许回退（或用户显式指定系统人声）时，降级至系统 `AVSpeechSynthesizer`
    ///   （回退前采用 `NeuTTSMathSpeechNormalizer.normalizeForSystemVoice` 改善字母与几何点名读音）；
    /// - 非 VPIO 模式下朗读期间自动暂停给识别器喂麦防自听回环（同时保持声学 VAD 插话打断生效）。
    func speakFallback(_ text: String) {
        guard isRunning, !isSpeakerMuted else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let previousTask = fallbackLocalTTSPlaybackTask
        let expectedGeneration = fallbackLocalTTSGeneration
        let capturedEngine = localTTSEngine
        let localVoice = localVoiceSettingsProvider()
        let rawVoiceSelection = realtimeVoiceSelectionProvider()

        let orderedTask = Task { @MainActor [weak self] in
            if let previousTask {
                _ = await previousTask.value
            }
            guard !Task.isCancelled,
                  let self,
                  self.isRunning,
                  !self.isSpeakerMuted,
                  self.fallbackLocalTTSGeneration == expectedGeneration else { return }

            let neuReady: Bool
            let parsed = NeuralTTSVoiceSelection.parse(rawVoiceSelection)
            if !parsed.isExplicitlyLocalSystem && (parsed.isExplicitlyLocalNeuTTS || localVoice.preferLocalNeuTTS) {
                neuReady = await capturedEngine.isAvailable
            } else {
                neuReady = false
            }

            guard !Task.isCancelled,
                  self.isRunning,
                  !self.isSpeakerMuted,
                  self.fallbackLocalTTSGeneration == expectedGeneration else { return }

            let route = Self.resolveFallbackTTSRoute(
                rawVoiceSelection: rawVoiceSelection,
                localVoice: localVoice,
                isLocalNeuTTSAvailable: neuReady
            )

            switch route {
            case .localNeuTTS(let voiceID):
                final class ByteCounter: @unchecked Sendable {
                    private let lock = NSLock()
                    var bytes = 0
                    func add(_ n: Int) { lock.lock(); bytes += n; lock.unlock() }
                    var total: Int { lock.lock(); defer { lock.unlock() }; return bytes }
                }
                let counter = ByteCounter()
                if !self.isPlayingRemoteAudio && !self.isFallbackSynthesizerSpeaking && !self.isLocalNeuTTSSpeaking {
                    self.playbackStartedAt = CACurrentMediaTime()
                }
                self.isLocalNeuTTSSpeaking = true
                self.syncPlaybackActivityAndNotify()

                defer {
                    if self.fallbackLocalTTSGeneration == expectedGeneration {
                        self.isLocalNeuTTSSpeaking = false
                        self.syncPlaybackActivityAndNotify()
                    }
                }

                do {
                    try await capturedEngine.synthesizeStream(
                        text: trimmed,
                        voiceID: voiceID,
                        language: "zh",
                        speechRate: 1.0,
                        onWordMark: nil
                    ) { [weak self] chunk in
                        guard !chunk.pcm16Data.isEmpty else { return }
                        counter.add(chunk.pcm16Data.count)
                        let data = chunk.pcm16Data
                        let rate = chunk.sampleRate
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.isRunning,
                                  !self.isSpeakerMuted,
                                  self.fallbackLocalTTSGeneration == expectedGeneration else { return }
                            self.enqueueOutputPCM16(data, sampleRate: rate)
                        }
                    }
                    if counter.total > 0 {
                        return
                    }
                } catch is CancellationError {
                    return
                } catch let voiceError as LocalVoiceError where voiceError == .cancelled {
                    return
                } catch {
                    if counter.total > 0 {
                        return
                    }
                }

                guard self.isRunning,
                      !self.isSpeakerMuted,
                      self.fallbackLocalTTSGeneration == expectedGeneration,
                      localVoice.fallbackToSystemVoiceWhenModelMissing else { return }
                self.speakWithSystemSynthesizer(trimmed, rawVoiceSelection: rawVoiceSelection)

            case .systemSpeech:
                self.speakWithSystemSynthesizer(trimmed, rawVoiceSelection: rawVoiceSelection)

            case .unavailable:
                return
            }
        }
        fallbackLocalTTSPlaybackTask = orderedTask
    }

    /// 微信式「按住说话」按下入口：清空旧残余缓冲并瞬时打开麦克风收音（绝不提前打断在途播报）。
    func beginPushToTalkCapture() {
        guard isRunning, !isPausedBySystemInterruption else { return }
        isPushToTalkCaptureActive = true
        endpointTimer?.cancel()
        endpointTimer = nil
        muteFlushFallbackTask?.cancel()
        muteFlushFallbackTask = nil
        candidateBargeInSuspendTask?.cancel()
        candidateBargeInSuspendTask = nil
        vad.reset()
        utterancePCM.removeAll(keepingCapacity: true)
        preRollPCM.removeAll(keepingCapacity: true)
        speechCoordinator.beginNextGeneration()
        if isUsingLocalSenseVoiceASR {
            tapGate.yieldLocalASRReset()
        }
        if !usesHardwareVPIO {
            isCandidateBargeInWindow = true
            tapGate.setSuspendSpeechFeedForTTS(false, drainPreRoll: false)
        }
        setMuted(false)
    }

    /// 微信式「按住说话」松手入口：
    /// - `discard == true`（上滑取消）：立即静音、丢弃本次全部音频缓冲与未提交识别，不触发转写、不打断在途播报；
    /// - `discard == false`（松开发送）：立即静音并原子冲刷按住期间的完整音频缓冲给 ASR / 实时通道转写发送。
    func endPushToTalkCapture(discard: Bool) {
        isPushToTalkCaptureActive = false
        isCandidateBargeInWindow = false
        candidateBargeInSuspendTask?.cancel()
        candidateBargeInSuspendTask = nil
        guard isRunning else {
            isMuted = true
            micLevel = 0
            return
        }
        if discard {
            isSystemRecognitionDrainingForMute = false
            endpointTimer?.cancel()
            endpointTimer = nil
            muteFlushFallbackTask?.cancel()
            muteFlushFallbackTask = nil
            recognitionRetryTask?.cancel()
            recognitionRetryTask = nil
            isMuted = true
            vad.reset()
            micLevel = 0
            onMicLevelChanged?(0)
            utterancePCM.removeAll(keepingCapacity: true)
            preRollPCM.removeAll(keepingCapacity: true)
            speechCoordinator.reset()
            tapGate.setMuted(true, flushLocalASR: false, resetLocalASR: isUsingLocalSenseVoiceASR)
            if usesFallbackSpeechRecognition && !isUsingLocalSenseVoiceASR {
                stopFallbackRecognitionTask()
            }
            if !usesHardwareVPIO && !isSpeakerMuted && isPlayingAnyOutput {
                tapGate.setSuspendSpeechFeedForTTS(true)
            }
        } else {
            setMuted(true, flushPendingSpeech: true)
            if !usesHardwareVPIO && !isSpeakerMuted && isPlayingAnyOutput {
                tapGate.setSuspendSpeechFeedForTTS(true)
            }
        }
    }

    /// 倍速位于 `0.97...1.03` 时直接绕过 `AVAudioUnitTimePitch`，彻底消除时间拉伸声码器电音。
    nonisolated static func shouldBypassTimePitch(for rate: Double) -> Bool {
        abs(rate - 1.0) <= 0.03
    }

    private func speakWithSystemSynthesizer(_ text: String, rawVoiceSelection: String?) {
        guard isRunning, !isSpeakerMuted else { return }
        let improved = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = improved.isEmpty ? SpokenMathTextNormalizer.normalizeForSpeech(text) : improved
        guard !normalized.isEmpty else { return }
        let synth = fallbackSynthesizer ?? {
            let s = AVSpeechSynthesizer()
            s.usesApplicationAudioSession = true
            let proxy = SpeechSynthesizerDelegateProxy { [weak self] utteranceID, isFinished in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if isFinished {
                        self.pendingFallbackUtteranceIDs.remove(utteranceID)
                        if self.pendingFallbackUtteranceIDs.isEmpty {
                            self.isFallbackSynthesizerSpeaking = false
                            self.syncPlaybackActivityAndNotify()
                        }
                    } else {
                        guard self.pendingFallbackUtteranceIDs.contains(utteranceID) else { return }
                        self.isFallbackSynthesizerSpeaking = true
                        self.syncPlaybackActivityAndNotify()
                    }
                }
            }
            s.delegate = proxy
            self.synthesizerDelegateProxy = proxy
            self.fallbackSynthesizer = s
            return s
        }()

        let resolved = LocalChineseVoiceSelector.resolveSystemVoice(for: rawVoiceSelection)
        let prosody = LocalSpeechProsody.recommended(for: resolved.descriptor?.qualityTier ?? .standard)
        let utterance = AVSpeechUtterance(string: normalized)
        utterance.voice = resolved.voice
        utterance.rate = prosody.rate
        utterance.pitchMultiplier = 1.0
        utterance.preUtteranceDelay = prosody.preUtteranceDelay
        utterance.postUtteranceDelay = prosody.postUtteranceDelay
        utterance.volume = prosody.volume

        let utteranceID = ObjectIdentifier(utterance)
        pendingFallbackUtteranceIDs.insert(utteranceID)
        if !isFallbackSynthesizerSpeaking && !isPlayingRemoteAudio && !isLocalNeuTTSSpeaking {
            playbackStartedAt = CACurrentMediaTime()
        }
        isFallbackSynthesizerSpeaking = true
        syncPlaybackActivityAndNotify()
        synth.speak(utterance)
    }

    private func cancelLocalFallbackTTSSynthesis() {
        fallbackLocalTTSGeneration &+= 1
        let hadActive = isLocalNeuTTSSpeaking || fallbackLocalTTSPlaybackTask != nil
        fallbackLocalTTSPlaybackTask?.cancel()
        fallbackLocalTTSPlaybackTask = nil
        isLocalNeuTTSSpeaking = false
        if hadActive {
            localTTSEngine.cancelCurrentSynthesis()
        }
    }

    /// 在共享 `RealtimeAudioEngine` 播放通道中播完一整段 PCM16（云端神经 TTS 等），
    /// 与麦克风采集共享同一条 `AVAudioSession` 与防自听门控，并在自然播完（`.dataPlayedBack`）时可靠回调 `onCompleted`；
    /// 被 `flushPlaybackImmediately()` / `stop()` / `setSpeakerMuted(true)` 打断时绝不误触发 `onCompleted`。
    @discardableResult
    func playManagedPCM16(
        _ pcmData: Data,
        sampleRate: Int,
        playbackRate: Double = 1.0,
        onCompleted: @escaping @MainActor () -> Void
    ) -> Bool {
        guard isRunning, !isPausedBySystemInterruption, !isSpeakerMuted, !pcmData.isEmpty,
              let player = playerNode, let targetFormat = playbackFormat else {
            return false
        }

        let evenLength = pcmData.count - (pcmData.count % MemoryLayout<Int16>.size)
        guard evenLength >= MemoryLayout<Int16>.size else { return false }
        let frameCount = AVAudioFrameCount(evenLength / MemoryLayout<Int16>.size)
        let sourceRate = Double(max(sampleRate, 8_000))

        guard let bufferToSchedule = Self.makeFloatPlaybackBuffer(
            fromPCM16: pcmData,
            frameCount: Int(frameCount),
            sourceSampleRate: sourceRate,
            targetFormat: targetFormat
        ) else {
            return false
        }

        // 先清空旧的托管播放缓冲并递增代际，确保旧回调不会串扰
        playbackGeneration += 1
        let scheduledGeneration = playbackGeneration
        playbackPCMAligner.reset()
        pendingPlaybackBuffers = 0
        player.stop()
        timePitchNode?.reset()

        let clampedRate = min(2.0, max(0.5, playbackRate))
        managedPlaybackRate = clampedRate
        if let pitch = timePitchNode {
            let bypass = Self.shouldBypassTimePitch(for: clampedRate)
            pitch.rate = bypass ? 1.0 : Float(clampedRate)
            pitch.pitch = 0.0
            pitch.bypass = bypass
        }
        player.volume = isSpeakerMuted ? 0.0 : 1.0

        if engine?.isRunning == false {
            try? engine?.start()
        }
        guard engine?.isRunning == true else { return false }

        if !isPlayingRemoteAudio && !isFallbackSynthesizerSpeaking && !isExternalTTSPlaybackActive {
            playbackStartedAt = CACurrentMediaTime()
        }
        pendingPlaybackBuffers = 1
        isPlayingRemoteAudio = true
        syncPlaybackActivityAndNotify()

        Self.schedulePlaybackBufferPlayedBackOffMainActor(player: player, buffer: bufferToSchedule) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == scheduledGeneration else { return }
                self.pendingPlaybackBuffers = max(0, self.pendingPlaybackBuffers - 1)
                if self.pendingPlaybackBuffers == 0 {
                    self.isPlayingRemoteAudio = false
                    self.syncPlaybackActivityAndNotify()
                }
                onCompleted()
            }
        }
        player.play()
        return true
    }

    /// 实时更新托管 PCM16 播放倍速（仅对非 VPIO 共享通道的 `timePitchNode` 生效）。
    func setManagedPlaybackRate(_ rate: Double) {
        let clamped = min(2.0, max(0.5, rate))
        managedPlaybackRate = clamped
        if let pitch = timePitchNode {
            let bypass = Self.shouldBypassTimePitch(for: clamped)
            pitch.rate = bypass ? 1.0 : Float(clamped)
            pitch.pitch = 0.0
            pitch.bypass = bypass
        }
    }

    /// 读取当前正在通过 `playManagedPCM16` 播放的未变速源媒体已播秒数（已扣除输出延迟，绝不二次乘以倍速）。
    func currentManagedPCM16ElapsedSourceSeconds() -> Double? {
        guard isRunning, isPlayingRemoteAudio,
              let player = playerNode,
              let engine,
              engine.isRunning,
              let nodeTime = player.lastRenderTime,
              nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else {
            return nil
        }
        let renderedSourceSeconds = Double(playerTime.sampleTime) / playerTime.sampleRate
        let sessionLatency = AVAudioSession.sharedInstance().outputLatency
        let outputNodeLatency = engine.outputNode.presentationLatency
        let rawLatency = max(0, sessionLatency > 0 ? sessionLatency : outputNodeLatency)
        let clampedLatencyWall = min(rawLatency, 0.35)
        return max(0, renderedSourceSeconds - clampedLatencyWall * managedPlaybackRate)
    }

    /// Barge-In 或主动停播时瞬时清空全部待播音队列并取消在途 NeuTTS 合成，不停止麦克风采集。
    func stopOutputPlayback(drainPreRollForBargeIn: Bool = false) {
        playbackGeneration += 1
        candidateBargeInSuspendTask?.cancel()
        candidateBargeInSuspendTask = nil
        isCandidateBargeInWindow = false
        cancelLocalFallbackTTSSynthesis()
        pendingFallbackUtteranceIDs.removeAll(keepingCapacity: true)
        fallbackSynthesizer?.stopSpeaking(at: .immediate)
        isFallbackSynthesizerSpeaking = false
        isExternalTTSPlaybackActive = false
        playbackPCMAligner.reset()
        pendingPlaybackBuffers = 0
        isPlayingRemoteAudio = false
        playbackStartedAt = nil
        syncPlaybackActivityAndNotify(drainPreRollOnUnsuspend: drainPreRollForBargeIn)
        guard let player = playerNode else { return }
        player.stop()
        timePitchNode?.reset()
        if isRunning, engine?.isRunning == true {
            player.play()
        }
    }

    /// Barge-In 瞬时清空全部待播音队列，不停止麦克风采集。
    func flushPlaybackImmediately(drainPreRollForBargeIn: Bool = false) {
        stopOutputPlayback(drainPreRollForBargeIn: drainPreRollForBargeIn)
    }

    // MARK: - AudioSessionUser

    func giveWayToRecording() {
        let notice = "另一窗口开始录音，已自动结束实时语音协同。"
        stop()
        if let onGiveWayToRecording {
            onGiveWayToRecording(notice)
        } else {
            onAudioInterrupted?(notice)
        }
    }

    // MARK: - 音频图搭建（全双工 VPIO 与纯净端侧听写分离 + format: nil 自适应 + nonisolated 零断言回调）

    private func buildAndStartGraph(
        inputSampleRate: Int,
        outputSampleRate: Int,
        enableVPIO: Bool,
        attachPlaybackPlayer: Bool,
        preserveTapGateState: Bool = false
    ) throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        var attachedPlayer: AVAudioPlayerNode?
        var attachedPitch: AVAudioUnitTimePitch?
        var resolvedPlayFormat: AVAudioFormat?

        // 1. 若需要原生 PCM 播音，先挂载并连通 playerNode -> (可选 timePitchNode) -> mainMixerNode，让 AVAudioEngine 先稳定 IO 图拓扑
        if attachPlaybackPlayer {
            guard let playFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Double(outputSampleRate),
                channels: 1,
                interleaved: false
            ) else {
                throw AudioEngineError.formatUnavailable
            }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            if !enableVPIO {
                let pitch = AVAudioUnitTimePitch()
                let bypass = Self.shouldBypassTimePitch(for: managedPlaybackRate)
                pitch.rate = bypass ? 1.0 : Float(managedPlaybackRate)
                pitch.pitch = 0.0
                pitch.bypass = bypass
                engine.attach(pitch)
                engine.connect(player, to: pitch, format: playFormat)
                engine.connect(pitch, to: engine.mainMixerNode, format: playFormat)
                attachedPitch = pitch
            } else {
                engine.connect(player, to: engine.mainMixerNode, format: playFormat)
            }
            attachedPlayer = player
            resolvedPlayFormat = playFormat
        }

        // 2. 仅原生全双工模式开启 VPIO 硬件回声消除（端侧 SFSpeechRecognizer 模式严禁强开 VPIO 防止增益被压死）
        if enableVPIO {
            try? inputNode.setVoiceProcessingEnabled(true)
        }

        // 3. 在图拓扑稳定后读取初始硬件格式，并给 installTap 传 format: nil 让 CoreAudio 永远使用真实运行态格式
        let initialHWFormat = inputNode.outputFormat(forBus: 0)
        guard initialHWFormat.sampleRate > 0, initialHWFormat.channelCount > 0 else {
            throw AudioEngineError.formatUnavailable
        }

        tapGate.configure(
            targetPCM16SampleRate: inputSampleRate,
            sendToSpeechRecognizer: usesFallbackSpeechRecognition,
            initialFormat: initialHWFormat,
            preserveSuspendState: preserveTapGateState
        )

        let gate = tapGate
        Self.installTapOffMainActor(on: inputNode, bufferSize: 2048) { [weak self] buffer in
            let processed = gate.processTapBuffer(buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isPausedBySystemInterruption else { return }
                self.receivedTapBuffersCount += 1
                self.handleCapturedAudio(
                    pcmData: processed.pcm16,
                    linearRMS: processed.linearRMS,
                    sampleRate: processed.sampleRate
                )
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw AudioEngineError.engineStartFailed(error.localizedDescription)
        }
        attachedPlayer?.volume = isSpeakerMuted ? 0.0 : 1.0
        attachedPlayer?.play()

        self.engine = engine
        self.playerNode = attachedPlayer
        self.timePitchNode = attachedPitch
        self.playbackFormat = resolvedPlayFormat
        self.startedInputSampleRate = initialHWFormat.sampleRate
        self.startedInputChannels = initialHWFormat.channelCount
    }

    private func armAudioFlowWatchdog() {
        audioFlowWatchdogTask?.cancel()
        audioFlowWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, let self, self.isRunning, !self.isPausedBySystemInterruption else { return }
            if self.receivedTapBuffersCount == 0 {
                self.onRecognitionError?(AudioEngineError.noAudioInputDetected.localizedDescription)
            }
        }
    }

    private func handleCapturedAudio(pcmData: Data?, linearRMS: Double, sampleRate: Int) {
        guard !isMuted else { return }

        let speakingPlayback = isPlayingRemoteAudio
            || isFallbackSynthesizerSpeaking
            || isLocalNeuTTSSpeaking
            || isExternalTTSPlaybackActive
        let playbackElapsedMs: Int
        if speakingPlayback, let startedAt = playbackStartedAt {
            playbackElapsedMs = max(0, Int((CACurrentMediaTime() - startedAt) * 1_000))
        } else {
            playbackElapsedMs = 0
            if !speakingPlayback { playbackStartedAt = nil }
        }
        let chunkMs = max(16, (pcmData?.count ?? 0) * 1_000 / max(sampleRate * 2, 1))

        let vadOut = vad.process(
            linearRMS: linearRMS,
            frameMs: chunkMs,
            isPlayingAudio: speakingPlayback,
            playbackElapsedMs: playbackElapsedMs
        )
        micLevel = vadOut.meterLevel
        onMicLevelChanged?(vadOut.meterLevel)

        // 维护 300ms Pre-Roll 与整句 16kHz PCM16 句段（供 DeepSeek 官方云端 ASR 快轨直传）
        if captureUtteranceWAVForCloudASR, sampleRate == 16_000, let pcmData, !pcmData.isEmpty {
            if isPushToTalkCaptureActive {
                if utterancePCM.count < maxUtteranceBytes {
                    utterancePCM.append(pcmData)
                }
            } else if vadOut.isSpeaking {
                if case .speechStarted = vadOut.event {
                    utterancePCM = preRollPCM
                    preRollPCM.removeAll(keepingCapacity: true)
                }
                if utterancePCM.count < maxUtteranceBytes {
                    utterancePCM.append(pcmData)
                }
            } else {
                preRollPCM.append(pcmData)
                if preRollPCM.count > maxPreRollBytes {
                    preRollPCM.removeFirst(preRollPCM.count - maxPreRollBytes)
                }
            }
        }

        switch vadOut.event {
        case .none:
            break
        case .speechStarted(let overPlayback):
            // 用户短暂思考后继续开口说话：立即取消尚未到期的句末计时器，防止把后半句强行切分
            endpointTimer?.cancel()
            endpointTimer = nil
            candidateBargeInSuspendTask?.cancel()
            candidateBargeInSuspendTask = nil
            prewarmLocalTTSEngineIfReady(force: false)
            onUserSpeechStarted?(overPlayback)
            if overPlayback && enableBargeIn {
                if deferBargeInUntilTranscriptDispatched {
                    // 延迟打断：声学起音严禁停止播报或触发 onBargeInDetected；
                    // 非 VPIO 模式下仅临时放开识别喂入闸门（携带 Pre-Roll），待 STT 确认有效文字并发送后再由上层执行打断。
                    if !usesHardwareVPIO {
                        isCandidateBargeInWindow = true
                        tapGate.setSuspendSpeechFeedForTTS(false, drainPreRoll: true)
                    }
                } else {
                    flushPlaybackImmediately(drainPreRollForBargeIn: true)
                    onBargeInDetected?()
                }
            }
        case .speechEnded:
            onUserSpeechEnded?()
            // 按住说话期间绝不在句中短停顿时提前提交 WAV 或启动自动断句计时器，严格等待松手统一冲刷
            if isPushToTalkCaptureActive {
                break
            }
            if captureUtteranceWAVForCloudASR, utterancePCM.count >= minUtteranceBytes {
                let wav = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: utterancePCM, sampleRate: 16_000, channels: 1)
                utterancePCM.removeAll(keepingCapacity: true)
                onUtteranceWAVCaptured?(wav)
            } else {
                utterancePCM.removeAll(keepingCapacity: true)
            }
            if usesFallbackSpeechRecognition, !isUsingLocalSenseVoiceASR, !speechCoordinator.latestPartial.isEmpty {
                // 不再在 VAD 刚静音瞬间硬切半句：给尾音识别留 320ms 缓冲，若为未说完前缀（如「帮我」「在空白的地方」）自动留足 820ms 续说窗口
                armFallbackEndpointTimer(for: speechCoordinator.currentGeneration, afterVADEnd: true)
            }
            if isCandidateBargeInWindow && !usesHardwareVPIO {
                // 若播音仍在进行且未触发有效文字打断，待短片识别冲刷后恢复防自听门控
                candidateBargeInSuspendTask?.cancel()
                candidateBargeInSuspendTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(650))
                    guard !Task.isCancelled, let self else { return }
                    self.isCandidateBargeInWindow = false
                    if self.isRunning && !self.isSpeakerMuted && self.isPlayingAnyOutput && !self.usesHardwareVPIO {
                        self.tapGate.setSuspendSpeechFeedForTTS(true)
                    }
                }
            }
        }

        if let pcmData, !pcmData.isEmpty {
            onPCMChunk?(pcmData, sampleRate)
        }
    }

    // MARK: - 端侧 SenseVoice-Small + Silero VAD 伪流式识别管线

    private func mergedLocalASRContextHints() -> [String] {
        var combined: [String] = []
        var seen = Set<String>()
        for item in localASRContextHints + extraContextualStrings {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            combined.append(trimmed)
        }
        return combined
    }

    private func startLocalSenseVoiceSession() {
        stopLocalSenseVoiceSession()
        speechCoordinator.beginNextGeneration()

        let session = LocalStreamingASRSession(
            engine: localASREngine,
            preRollMilliseconds: 300,
            partialIntervalMilliseconds: 550,
            endpointSilenceMilliseconds: localASREndpointSilenceMs,
            maxUtteranceSeconds: 15.0
        )
        self.localASRSession = session

        var capturedContinuation: AsyncStream<LocalASRFeedItem>.Continuation!
        let stream = AsyncStream<LocalASRFeedItem>(bufferingPolicy: .bufferingNewest(64)) { continuation in
            capturedContinuation = continuation
        }
        self.localASRStreamContinuation = capturedContinuation
        self.tapGate.setRecognitionRequest(nil)
        self.tapGate.setLocalASRContinuation(capturedContinuation)

        let engineToPrepare = localASREngine
        Task.detached(priority: .userInitiated) {
            try? await engineToPrepare.prepare()
        }

        localASRFeedTask = Task { @MainActor [weak self] in
            for await item in stream {
                guard !Task.isCancelled,
                      let self,
                      self.isRunning,
                      !self.isPausedBySystemInterruption,
                      self.isUsingLocalSenseVoiceASR else {
                    break
                }
                let language = self.localVoiceSettingsProvider().asrLanguageMode
                let hints = self.mergedLocalASRContextHints()
                switch item {
                case .pcm(let samples):
                    let events = await session.appendPCM16k(
                        samples,
                        language: language,
                        contextHints: hints
                    )
                    guard !Task.isCancelled,
                          self.isRunning,
                          !self.isPausedBySystemInterruption,
                          self.isUsingLocalSenseVoiceASR else {
                        break
                    }
                    for event in events {
                        self.handleLocalStreamingASREvent(event)
                    }

                case .flushCurrentUtterance:
                    let finalEvent = await session.finishCurrentUtterance(
                        language: language,
                        contextHints: hints
                    )
                    guard !Task.isCancelled,
                          self.isRunning,
                          !self.isPausedBySystemInterruption,
                          self.isUsingLocalSenseVoiceASR else {
                        break
                    }
                    if case .final(let result) = finalEvent {
                        self.handleLocalStreamingASREvent(.final(result))
                    } else {
                        let decision = self.speechCoordinator.commitPendingOnSilence(generation: nil)
                        if case .commitFinal(let committed, _) = decision {
                            self.onFallbackTranscript?(committed, true)
                            self.speechCoordinator.beginNextGeneration()
                        }
                    }

                case .resetUtterance:
                    await session.reset()
                }
            }
        }
    }

    private func handleLocalStreamingASREvent(_ event: LocalStreamingASREvent) {
        switch event {
        case .speechStarted:
            endpointTimer?.cancel()
            endpointTimer = nil
        case .partial(let text):
            let gen = speechCoordinator.currentGeneration
            let decision = speechCoordinator.handleResult(
                generation: gen,
                text: text,
                isFinal: false
            )
            if case .emitPartial(let partial) = decision {
                onFallbackTranscript?(partial, false)
            }
        case .final(let result):
            endpointTimer?.cancel()
            endpointTimer = nil
            let gen = speechCoordinator.currentGeneration
            let decision = speechCoordinator.handleResult(
                generation: gen,
                text: result.text,
                isFinal: true
            )
            if case .commitFinal(let finalText, _) = decision {
                onFallbackTranscript?(finalText, true)
                speechCoordinator.beginNextGeneration()
            }
        case .speechEndedEmpty:
            endpointTimer?.cancel()
            endpointTimer = nil
        }
    }

    private func stopLocalSenseVoiceSession() {
        localASRManualCommitTask?.cancel()
        localASRManualCommitTask = nil
        tapGate.setLocalASRContinuation(nil)
        localASRStreamContinuation?.finish()
        localASRStreamContinuation = nil
        localASRFeedTask?.cancel()
        localASRFeedTask = nil
        if let session = localASRSession {
            localASRSession = nil
            Task { await session.reset() }
        }
    }

    // MARK: - 端侧流式语音识别兜底（智能离线优先 + 云端自动切换 + nonisolated 零断言回调 + 退避熔断）

    private static func resolveAvailableSpeechRecognizer(preferredLocale: String = "zh-CN") -> SFSpeechRecognizer? {
        var identifiers: [String] = [preferredLocale, "zh-CN"]
        identifiers.append(contentsOf: Locale.preferredLanguages)
        identifiers.append(Locale.current.identifier)
        identifiers.append("en-US")

        var seen = Set<String>()
        for id in identifiers {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: trimmed)), recognizer.isAvailable {
                return recognizer
            }
        }
        if let fallback = SFSpeechRecognizer(), fallback.isAvailable {
            return fallback
        }
        return nil
    }

    private func startFallbackRecognitionTask() throws {
        recognitionRetryTask?.cancel()
        recognitionRetryTask = nil
        endpointTimer?.cancel()
        endpointTimer = nil
        stopFallbackRecognitionTask()

        guard let recognizer = Self.resolveAvailableSpeechRecognizer(preferredLocale: preferredSpeechLocale) else {
            throw AudioEngineError.speechRecognizerUnavailable
        }

        let useOnDevice: Bool
        if strictOnDeviceRecognitionOnly {
            guard recognizer.supportsOnDeviceRecognition else {
                throw AudioEngineError.onDeviceRecognitionUnavailable
            }
            useOnDevice = true
        } else {
            // 默认优先高精度完整中文听写；若当前无网或触发 #203 报错则自动翻转一次使用设备端离线识别
            useOnDevice = preferOnDeviceRecognition && recognizer.supportsOnDeviceRecognition
        }

        let generation = speechCoordinator.beginNextGeneration()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if extraContextualStrings.isEmpty {
            request.contextualStrings = RealtimeSpeechEndpointPolicy.classroomContextualStrings
        } else {
            request.contextualStrings = Array(Set(RealtimeSpeechEndpointPolicy.classroomContextualStrings + extraContextualStrings))
        }
        request.requiresOnDeviceRecognition = useOnDevice
        request.taskHint = .dictation
        self.speechRecognizer = recognizer
        self.recognitionRequest = request
        self.isUsingOnDeviceSpeechRecognition = useOnDevice
        self.tapGate.setRecognitionRequest(request)

        self.recognitionTask = Self.startRecognitionTaskOffMainActor(
            recognizer: recognizer,
            request: request
        ) { [weak self] transcriptText, isFinal, errDomain, errCode, errDesc, hasResult, hasError in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isPausedBySystemInterruption, self.usesFallbackSpeechRecognition else { return }

                if hasResult {
                    let decision = self.speechCoordinator.handleResult(
                        generation: generation,
                        text: transcriptText,
                        isFinal: isFinal
                    )
                    switch decision {
                    case .ignore:
                        break
                    case .emitPartial(let partial):
                        self.onFallbackTranscript?(partial, false)
                        self.armFallbackEndpointTimer(for: generation)
                    case .commitFinal(let finalText, let restartTask):
                        self.endpointTimer?.cancel()
                        self.endpointTimer = nil
                        self.muteFlushFallbackTask?.cancel()
                        self.muteFlushFallbackTask = nil
                        self.isSystemRecognitionDrainingForMute = false
                        self.onFallbackTranscript?(finalText, true)
                        if self.isMuted {
                            self.stopFallbackRecognitionTask()
                        } else if restartTask, self.isRunning, self.usesFallbackSpeechRecognition {
                            self.restartFallbackTaskSafely()
                        }
                        return
                    }
                }

                if hasError {
                    if self.isMuted {
                        self.endpointTimer?.cancel()
                        self.endpointTimer = nil
                        self.muteFlushFallbackTask?.cancel()
                        self.muteFlushFallbackTask = nil
                        self.isSystemRecognitionDrainingForMute = false
                        let flushed = self.speechCoordinator.commitPendingOnSilence(generation: generation)
                        if case .commitFinal(let text, _) = flushed, !text.isEmpty {
                            self.onFallbackTranscript?(text, true)
                        }
                        self.stopFallbackRecognitionTask()
                        return
                    }
                    let isBenignSilence = (errCode == 1110 || errCode == 216 || errCode == 301)
                        || errDesc.lowercased().contains("no speech detected")
                    if self.strictOnDeviceRecognitionOnly && !isBenignSilence {
                        self.endpointTimer?.cancel()
                        self.endpointTimer = nil
                        let flushed = self.speechCoordinator.commitPendingOnSilence(generation: generation)
                        if case .commitFinal(let text, _) = flushed, !text.isEmpty {
                            self.onFallbackTranscript?(text, true)
                        }
                        self.stopFallbackRecognitionTask()
                        self.onRecognitionError?("端侧离线语音识别出错（\(errDomain) #\(errCode)：\(errDesc)）。因已开启「仅端侧语音识别」，未切换云端，请改用键盘输入。")
                        return
                    }

                    let decision = self.speechCoordinator.handleError(
                        generation: generation,
                        domain: errDomain,
                        code: errCode,
                        localizedDescription: errDesc
                    )
                    switch decision {
                    case .ignore:
                        break
                    case .retry(let delay, let flushed):
                        self.endpointTimer?.cancel()
                        self.endpointTimer = nil
                        if let flushed, !flushed.isEmpty {
                            self.onFallbackTranscript?(flushed, true)
                        }
                        // 非良性静音错误（如 #203 云端不可达或 #1101 离线包异常）首次发生时自动在离线/云端之间翻转一次（严格端侧模式下禁止翻转）
                        if !self.strictOnDeviceRecognitionOnly && !isBenignSilence && !self.didFlipOnDeviceMode {
                            self.didFlipOnDeviceMode = true
                            self.preferOnDeviceRecognition.toggle()
                        }
                        self.scheduleFallbackRestart(after: delay)
                    case .tripCircuitBreaker(let reason, let flushed):
                        self.endpointTimer?.cancel()
                        self.endpointTimer = nil
                        self.stopFallbackRecognitionTask()
                        if let flushed, !flushed.isEmpty {
                            self.onFallbackTranscript?(flushed, true)
                        }
                        self.onRecognitionError?(reason)
                    }
                }
            }
        }
    }

    private func armFallbackEndpointTimer(for generation: Int, afterVADEnd: Bool = false, extensionsUsed: Int = 0) {
        endpointTimer?.cancel()
        let delayMs: Int
        if let provider = customEndpointDelayMsProvider {
            delayMs = max(250, provider(speechCoordinator.latestPartial, afterVADEnd))
        } else {
            delayMs = RealtimeSpeechEndpointPolicy.silenceDelayMilliseconds(
                for: speechCoordinator.latestPartial,
                afterVADEnd: afterVADEnd
            )
        }
        endpointTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            // 若用户仍在持续发声且延期次数未达上限，延后 450ms 再检，绝不半途截断
            if self.vad.isSpeaking && extensionsUsed < 6 {
                self.armFallbackEndpointTimer(for: generation, afterVADEnd: false, extensionsUsed: extensionsUsed + 1)
                return
            }
            self.commitFallbackTranscriptIfReady(generation: generation)
        }
    }

    private func commitFallbackTranscriptIfReady(generation: Int?) {
        endpointTimer?.cancel()
        endpointTimer = nil
        muteFlushFallbackTask?.cancel()
        muteFlushFallbackTask = nil
        let decision = speechCoordinator.commitPendingOnSilence(generation: generation)
        if case .commitFinal(let committed, let restartTask) = decision {
            onFallbackTranscript?(committed, true)
            if isMuted {
                stopFallbackRecognitionTask()
            } else if restartTask, isRunning, usesFallbackSpeechRecognition {
                restartFallbackTaskSafely()
            }
        }
    }

    // MARK: - 自动化测试无硬件模拟入口（复用真实 tapGate / VAD / ASR 协调器与静音结算链路）

    var hasActiveRecognitionRequestForTesting: Bool {
        tapGate.hasActiveRecognitionRequest
    }

    var isSystemRecognitionDrainingForMuteForTesting: Bool {
        isSystemRecognitionDrainingForMute
    }

    func startSimulatedSessionForTesting(
        useFallbackSpeechRecognition: Bool,
        useLocalSenseVoice: Bool,
        inputSampleRate: Int = 16_000,
        simulateActiveSystemRecognitionTask: Bool = false
    ) {
        stop()
        self.inputSampleRate = inputSampleRate
        self.outputSampleRate = 24_000
        self.usesFallbackSpeechRecognition = useFallbackSpeechRecognition
        self.canUseLocalSpeechRecognition = useFallbackSpeechRecognition
        self.isUsingLocalSenseVoiceASR = useFallbackSpeechRecognition && useLocalSenseVoice
        self.usesHardwareVPIO = !useFallbackSpeechRecognition
        self.isMuted = false
        self.isPausedBySystemInterruption = false
        self.isSystemRecognitionDrainingForMute = false
        self.isSimulatedSystemRecognitionActiveForTesting = useFallbackSpeechRecognition && !useLocalSenseVoice && simulateActiveSystemRecognitionTask
        self.simulatedSystemRecognitionRestartCountForTesting = 0
        self.vad.reset()
        self.speechCoordinator.reset()
        self.tapGate.configure(
            targetPCM16SampleRate: inputSampleRate,
            sendToSpeechRecognizer: useFallbackSpeechRecognition,
            initialFormat: nil,
            preserveSuspendState: false
        )
        self.isRunning = true
        if self.isUsingLocalSenseVoiceASR {
            startLocalSenseVoiceSession()
        } else if useFallbackSpeechRecognition {
            self.speechCoordinator.beginNextGeneration()
            if self.isSimulatedSystemRecognitionActiveForTesting {
                self.tapGate.setRecognitionRequest(SFSpeechAudioBufferRecognitionRequest())
            }
        }
    }

    @discardableResult
    func feedSimulatedLocalASRSamplesForTesting(_ samples: [Float]) -> Bool {
        guard isRunning, isUsingLocalSenseVoiceASR else { return false }
        return tapGate.yieldLocalASRSamplesIfUnmuted(samples)
    }

    func simulateCapturedAudioForTesting(pcmData: Data, linearRMS: Double, sampleRate: Int = 16_000) {
        guard isRunning, !isPausedBySystemInterruption else { return }
        handleCapturedAudio(pcmData: pcmData, linearRMS: linearRMS, sampleRate: sampleRate)
    }

    func simulateFallbackPartialForTesting(_ text: String) {
        guard isRunning, usesFallbackSpeechRecognition, !isMuted else { return }
        let gen = speechCoordinator.currentGeneration
        let decision = speechCoordinator.handleResult(generation: gen, text: text, isFinal: false)
        if case .emitPartial(let partial) = decision {
            onFallbackTranscript?(partial, false)
        }
    }

    private func restartFallbackTaskSafely() {
        do {
            try startFallbackRecognitionTask()
        } catch {
            onRecognitionError?(error.localizedDescription)
        }
    }

    private func scheduleFallbackRestart(after delay: TimeInterval) {
        recognitionRetryTask?.cancel()
        stopFallbackRecognitionTask()
        recognitionRetryTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(0.15, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self, self.isRunning, self.usesFallbackSpeechRecognition else { return }
            self.restartFallbackTaskSafely()
        }
    }

    private func stopFallbackRecognitionTask() {
        isSystemRecognitionDrainingForMute = false
        tapGate.setRecognitionRequest(nil)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
    }

    // MARK: - 会话中断与路由平滑自动继续监听

    private func installSessionObservers() {
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                guard let type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return }
                switch type {
                case .began:
                    if self.autoResumeAfterSystemInterruption {
                        self.pauseForSystemInterruption()
                    } else {
                        self.stop()
                        self.onAudioInterrupted?("系统音频中断，已暂停实时语音协同。")
                    }
                case .ended:
                    guard self.autoResumeAfterSystemInterruption, self.isPausedBySystemInterruption else { return }
                    let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                    if options.contains(.shouldResume) {
                        self.resumeAfterSystemInterruption()
                    } else {
                        self.isPausedBySystemInterruption = false
                        self.stop()
                        self.onSystemInterruptionChanged?(false, false, "系统音频中断已结束，可手动点击继续对话。")
                    }
                @unknown default:
                    break
                }
            }
        }
        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isPausedBySystemInterruption else { return }
                let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) ?? .unknown
                switch reason {
                case .categoryChange, .override, .newDeviceAvailable, .oldDeviceUnavailable:
                    // 启动瞬间由自身 claimLiveVoice 触发的 categoryChange / override 若引擎健康运行则无感放行，绝不杀停会话
                    if (reason == .categoryChange || reason == .override),
                       CACurrentMediaTime() - self.startedAtWallTime < 0.5,
                       self.engine?.isRunning == true {
                        return
                    }
                    self.scheduleSmoothRouteRecovery(reason: reason)
                default:
                    break
                }
            }
        }
    }

    private func pauseForSystemInterruption() {
        isPausedBySystemInterruption = true
        routeRecoveryTask?.cancel()
        routeRecoveryTask = nil
        endpointTimer?.cancel()
        endpointTimer = nil
        recognitionRetryTask?.cancel()
        recognitionRetryTask = nil
        if isUsingLocalSenseVoiceASR {
            stopLocalSenseVoiceSession()
        } else {
            stopFallbackRecognitionTask()
        }
        cancelLocalFallbackTTSSynthesis()
        playbackGeneration += 1
        pendingPlaybackBuffers = 0
        isPlayingRemoteAudio = false
        fallbackSynthesizer?.stopSpeaking(at: .immediate)
        isFallbackSynthesizerSpeaking = false
        isLocalNeuTTSSpeaking = false
        isExternalTTSPlaybackActive = false
        playerNode?.stop()
        engine?.pause()
        syncPlaybackActivityAndNotify()
        onSystemInterruptionChanged?(true, false, "系统来电或音频中断，已暂停讲题语音。")
    }

    private func resumeAfterSystemInterruption() {
        guard isRunning, isPausedBySystemInterruption else { return }
        isPausedBySystemInterruption = false
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try rebuildGraphPreservingSession()
            onSystemInterruptionChanged?(false, true, "系统音频中断已结束，已自动恢复讲题语音。")
        } catch {
            stop()
            onSystemInterruptionChanged?(false, false, "系统中断结束后音频恢复失败，请手动点击继续对话。")
        }
    }

    private func scheduleSmoothRouteRecovery(reason: AVAudioSession.RouteChangeReason) {
        routeRecoveryTask?.cancel()
        routeRecoveryTask = Task { @MainActor [weak self] in
            // 合并同一物理插拔引发的连续 routeChange 通知，平滑恢复绝不闪断或停止会话
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, self.isRunning, !self.isPausedBySystemInterruption else { return }
            self.performSmoothRouteRecovery(reason: reason)
        }
    }

    private func performSmoothRouteRecovery(reason: AVAudioSession.RouteChangeReason) {
        guard isRunning, !isPausedBySystemInterruption else { return }

        let currentHWFormat = engine?.inputNode.outputFormat(forBus: 0)
        let formatChanged: Bool = {
            guard let fmt = currentHWFormat else { return true }
            return abs(fmt.sampleRate - startedInputSampleRate) > 1.0
                || fmt.channelCount != startedInputChannels
                || fmt.sampleRate <= 0
                || fmt.channelCount == 0
        }()

        // 路由变化未改硬件格式且引擎仍在跑：轻触播放节点并通知自动继续，零中断
        if !formatChanged, engine?.isRunning == true {
            if let playerNode, !playerNode.isPlaying {
                playerNode.play()
            }
            onRouteChangedAndRecovered?(reason)
            return
        }

        // 先尝试轻量重启当前引擎
        if !formatChanged, let engine, !engine.isRunning {
            do {
                try AVAudioSession.sharedInstance().setActive(true)
                try engine.start()
                playerNode?.play()
                onRouteChangedAndRecovered?(reason)
                return
            } catch {
                // 轻量重启失败，继续走平滑重建音频图
            }
        }

        // 硬件采样率/声道数变化或引擎被系统停掉：平滑重建采集与播放图，保留当前语音会话与识别继续工作
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try rebuildGraphPreservingSession()
            onRouteChangedAndRecovered?(reason)
        } catch {
            // 偶发蓝牙切换中硬件尚未稳定，延迟 350ms 再自愈一次，仍不粗暴杀停会话
            routeRecoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, self.isRunning, !self.isPausedBySystemInterruption else { return }
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    try self.rebuildGraphPreservingSession()
                    self.onRouteChangedAndRecovered?(reason)
                } catch {
                    self.onRecognitionError?("音频路由切换后自动恢复失败，可点键盘输入或重试开启对话。")
                }
            }
        }
    }

    private func rebuildGraphPreservingSession() throws {
        playbackGeneration += 1
        pendingPlaybackBuffers = 0
        isPlayingRemoteAudio = false
        playbackPCMAligner.reset()

        if let oldPlayer = playerNode {
            oldPlayer.stop()
        }
        if let oldEngine = engine {
            oldEngine.inputNode.removeTap(onBus: 0)
            oldEngine.stop()
        }
        playerNode = nil
        timePitchNode = nil
        engine = nil
        playbackFormat = nil

        try buildAndStartGraph(
            inputSampleRate: inputSampleRate,
            outputSampleRate: outputSampleRate,
            enableVPIO: usesHardwareVPIO,
            attachPlaybackPlayer: true,
            preserveTapGateState: true
        )
        tapGate.setMuted(isMuted)
        if usesFallbackSpeechRecognition && canUseLocalSpeechRecognition {
            if isUsingLocalSenseVoiceASR {
                if let cont = localASRStreamContinuation {
                    tapGate.setLocalASRContinuation(cont)
                } else {
                    startLocalSenseVoiceSession()
                }
            } else if let existingRequest = recognitionRequest, recognitionTask != nil {
                tapGate.setRecognitionRequest(existingRequest)
            } else {
                try? startFallbackRecognitionTask()
            }
        }
        syncPlaybackActivityAndNotify()
    }

    // MARK: - 严格 nonisolated 回调安装器（彻底隔离 Swift 6 @MainActor 隐式队列断言）

    private nonisolated static func installTapOffMainActor(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { buffer, _ in
            handler(buffer)
        }
    }

    private nonisolated static func startRecognitionTaskOffMainActor(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (
            _ transcriptText: String?,
            _ isFinal: Bool,
            _ errDomain: String,
            _ errCode: Int,
            _ errDesc: String,
            _ hasResult: Bool,
            _ hasError: Bool
        ) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let transcriptText = result?.bestTranscription.formattedString
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let isFinal = result?.isFinal ?? false
            let nsError = error as NSError?
            handler(
                transcriptText,
                isFinal,
                nsError?.domain ?? "",
                nsError?.code ?? 0,
                nsError?.localizedDescription ?? "",
                result != nil,
                nsError != nil
            )
        }
    }

    private nonisolated static func schedulePlaybackBufferOffMainActor(
        player: AVAudioPlayerNode,
        buffer: AVAudioPCMBuffer,
        onComplete: @escaping @Sendable () -> Void
    ) {
        player.scheduleBuffer(buffer) {
            onComplete()
        }
    }

    private nonisolated static func schedulePlaybackBufferPlayedBackOffMainActor(
        player: AVAudioPlayerNode,
        buffer: AVAudioPCMBuffer,
        onPlayedBack: @escaping @Sendable () -> Void
    ) {
        player.scheduleBuffer(
            buffer,
            at: nil,
            options: [],
            completionCallbackType: .dataPlayedBack
        ) { _ in
            onPlayedBack()
        }
    }

    // MARK: - 纯音频缓冲变换（nonisolated，可在任意线程安全执行）

    private nonisolated static func makeFloatPlaybackBuffer(
        fromPCM16 pcm16Data: Data,
        frameCount: Int,
        sourceSampleRate: Double,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard frameCount > 0 else { return nil }
        // 若源采样率与目标采样率一致（如 24kHz），直接无损转 Float32，彻底避免重采样器延迟或截断
        if abs(sourceSampleRate - targetFormat.sampleRate) < 0.5 && targetFormat.channelCount == 1 {
            guard let out = AVAudioPCMBuffer(
                pcmFormat: targetFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
            ), let dst = out.floatChannelData?[0] else {
                return nil
            }
            pcm16Data.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: Int16.self)
                let count = min(frameCount, src.count)
                let scale: Float = 1.0 / 32768.0
                for i in 0..<count {
                    dst[i] = Float(src[i]) * scale
                }
                out.frameLength = AVAudioFrameCount(count)
            }
            return out.frameLength > 0 ? out : nil
        }

        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sourceSampleRate,
            channels: 1,
            interleaved: true
        ),
        let srcBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frameCount)),
        let dstInt16 = srcBuffer.int16ChannelData?[0] else {
            return nil
        }
        srcBuffer.frameLength = AVAudioFrameCount(frameCount)
        pcm16Data.copyBytes(to: UnsafeMutableRawBufferPointer(start: dstInt16, count: frameCount * MemoryLayout<Int16>.size))
        return convertToFloatPlaybackBuffer(source: srcBuffer, targetFormat: targetFormat)
    }

    private nonisolated static func convertToFloatPlaybackBuffer(
        source: AVAudioPCMBuffer,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: source.format, to: targetFormat) else { return nil }
        let ratio = targetFormat.sampleRate / max(source.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(max(64, ceil(Double(source.frameLength) * ratio) + 64))
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        final class Box: @unchecked Sendable {
            var used = false
            let buf: AVAudioPCMBuffer
            init(_ buf: AVAudioPCMBuffer) { self.buf = buf }
        }
        let box = Box(source)
        var error: NSError?
        converter.convert(to: out, error: &error) { _, outStatus in
            if box.used {
                outStatus.pointee = .endOfStream
                return nil
            }
            box.used = true
            outStatus.pointee = .haveData
            return box.buf
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}

// MARK: - 设置页「音色试听」独立播放器（统一接入 AudioSessionOwner，支持本地 NeuTTS Mini 1、免费系统高品人声与已授权云端神经人声）

@MainActor
final class RealtimeVoiceAuditionPlayer: NSObject, AudioSessionUser {
    struct AuditionStatus: Equatable, Sendable {
        let engineLabel: String
        let detail: String
        let isError: Bool
    }

    static let sampleText = "你好，在三角形 ABC 中，已知 f(x) 等于 2x 加 3F，求点 F 到线段 AB 的距离。"

    /// 供「设置 → 离线语音」页共享的 NeuTTS 试听播放器单例。
    static let localSettingsShared = RealtimeVoiceAuditionPlayer()

    private static var installedDefaultSettingsHandlers = false

    /// 注册 `LocalVoiceSettingsView` 全局默认 NeuTTS 试听与停止回调（幂等，零重复注册）。
    static func installDefaultLocalVoiceAuditionHandlers() {
        LocalVoiceMemoryWarningRelay.installIfNeeded()
        guard !installedDefaultSettingsHandlers else { return }
        installedDefaultSettingsHandlers = true
        LocalVoiceSettingsView.defaultAuditionHandler = { voiceID, sampleText in
            try await RealtimeVoiceAuditionPlayer.localSettingsShared.auditionLocalNeuTTSVoice(
                voiceID: voiceID,
                sampleText: sampleText
            )
        }
        LocalVoiceSettingsView.defaultStopAuditionHandler = {
            RealtimeVoiceAuditionPlayer.localSettingsShared.stop(notify: false)
        }
    }

    var onStateChanged: ((_ isLoading: Bool, _ isPlaying: Bool, _ status: AuditionStatus?) -> Void)?
    var localTTSEngine: any LocalNeuralTTSEngineProtocol = NeuTTSLocalEngine.shared

    private let ttsClient = NeuralTTSClient()
    private var activeTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?
    private var audioPlayerDelegateProxy: AudioPlayerDelegateProxy?
    private var synthesizer: AVSpeechSynthesizer?
    private var synthesizerDelegateProxy: AuditionSpeechDelegateProxy?
    private var hasClaimedSession = false
    private var isSynthesizingLocalNeuTTS = false
    private var playbackCompletionContinuation: CheckedContinuation<Void, Never>?

    private final class AudioPlayerDelegateProxy: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
        let onFinish: @Sendable () -> Void
        init(onFinish: @escaping @Sendable () -> Void) { self.onFinish = onFinish }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            onFinish()
        }
        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
            onFinish()
        }
    }

    private final class AuditionSpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        let onFinish: @Sendable () -> Void
        init(onFinish: @escaping @Sendable () -> Void) { self.onFinish = onFinish }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            onFinish()
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            onFinish()
        }
    }

    /// 供「设置 → 离线语音」页调用的异步挂起式 NeuTTS 音色试听：合成 24kHz PCM 并等待播放完成。
    func auditionLocalNeuTTSVoice(
        voiceID: String,
        sampleText: String = RealtimeVoiceAuditionPlayer.sampleText
    ) async throws -> String? {
        stop(notify: false)

        let preset = LocalTTSVoicePreset.preset(id: voiceID) ?? LocalTTSVoicePreset.builtInPresets[0]
        guard await localTTSEngine.isAvailable else {
            throw LocalVoiceError.modelNotInstalled(.neuTTSMiniCore)
        }

        let claimed = try await AudioSessionOwner.shared.claimPlayback(for: self)
        guard claimed else {
            throw NSError(
                domain: "RealtimeVoiceAuditionPlayer",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "当前正在录音或实时语音通话中，请先结束后再试听。"]
            )
        }
        hasClaimedSession = true

        defer {
            stop(notify: false)
        }

        let startedAt = Date()
        isSynthesizingLocalNeuTTS = true
        let synthesized: (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int)
        do {
            synthesized = try await localTTSEngine.synthesizeCompletePCM24k(
                text: sampleText,
                voiceID: preset.id,
                language: "zh",
                speechRate: 1.0
            )
            isSynthesizingLocalNeuTTS = false
        } catch {
            isSynthesizingLocalNeuTTS = false
            throw error
        }

        try Task.checkCancellation()
        guard !synthesized.pcm16.isEmpty else {
            throw LocalVoiceError.synthesisFailed("NeuTTS 未生成有效音频数据。")
        }

        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
        let wav = RealtimeWAVEncoder.encodePCM16ToWAV(
            pcm16Data: synthesized.pcm16,
            sampleRate: synthesized.sampleRate,
            channels: 1
        )
        let player = try AVAudioPlayer(data: wav)
        player.prepareToPlay()
        self.audioPlayer = player

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.playbackCompletionContinuation = continuation
                let proxy = AudioPlayerDelegateProxy { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.resumePlaybackCompletionIfNeeded()
                    }
                }
                player.delegate = proxy
                self.audioPlayerDelegateProxy = proxy
                if !player.play() {
                    self.resumePlaybackCompletionIfNeeded()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stop(notify: false)
            }
        }
        try Task.checkCancellation()

        return "\(preset.title) · 本地离线 24kHz · 合成 \(latencyMs) ms"
    }

    func preview(
        rawVoiceName: String?,
        allowPaidCloudTTS: Bool,
        store: UnifiedAIServiceStore,
        sampleText: String = RealtimeVoiceAuditionPlayer.sampleText
    ) {
        stop(notify: false)

        let localVoice = store.bindings.localVoice
        let selection = NeuralTTSVoiceSelection.parse(rawVoiceName)
        let credentials = allowPaidCloudTTS
            ? RealtimeTransportFactory.resolveCloudTTSCredentials(
                from: store,
                preferredProfileID: store.resolvedRealtimeVoiceProfile()?.id
            )
            : []
        let wantsLocalNeuTTS = !selection.isExplicitlyLocalSystem
            && !selection.isExplicitlyPaidCloud
            && (selection.isExplicitlyLocalNeuTTS || localVoice.preferLocalNeuTTS)

        onStateChanged?(true, false, AuditionStatus(
            engineLabel: wantsLocalNeuTTS ? "正在准备 NeuTTS Mini 1 本地人声…" : "准备试听人声…",
            detail: "",
            isError: false
        ))

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let isLocalNeuTTSReady = wantsLocalNeuTTS ? await self.localTTSEngine.isAvailable : false
            guard !Task.isCancelled else { return }

            // 若用户显式点选了 NeuTTS 音色但尚未下载权重，直接给出清晰中文引导
            if selection.isExplicitlyLocalNeuTTS && !isLocalNeuTTSReady {
                self.onStateChanged?(false, false, AuditionStatus(
                    engineLabel: "尚未下载 NeuTTS Mini 1 核心语音包",
                    detail: "请前往「设置 → 离线语音」下载核心语音包（78.5 MB）后再试听此音色。",
                    isError: true
                ))
                return
            }

            let planned = NeuralTTSClient.planRoute(
                rawVoiceName: rawVoiceName,
                allowPaidCloudTTS: allowPaidCloudTTS,
                credentials: credentials,
                healthTracker: self.ttsClient.healthTracker,
                isLocalNeuTTSReady: isLocalNeuTTSReady,
                preferLocalNeuTTS: localVoice.preferLocalNeuTTS,
                preferredNeuTTSVoiceID: localVoice.preferredNeuTTSVoiceID,
                fallbackToSystemVoiceWhenModelMissing: localVoice.fallbackToSystemVoiceWhenModelMissing
            )

            if planned.isEmpty {
                self.onStateChanged?(false, false, AuditionStatus(
                    engineLabel: "尚未下载 NeuTTS Mini 1 核心语音包",
                    detail: "请前往「设置 → 离线语音」下载核心语音包（78.5 MB），或开启缺失回退系统语音开关。",
                    isError: true
                ))
                return
            }

            do {
                let claimed = try await AudioSessionOwner.shared.claimPlayback(for: self)
                guard !Task.isCancelled else {
                    if claimed { AudioSessionOwner.shared.releasePlayback(by: self) }
                    return
                }
                guard claimed else {
                    self.onStateChanged?(false, false, AuditionStatus(
                        engineLabel: "无法试听",
                        detail: "当前正在录音或实时语音通话中，请先结束后试听。",
                        isError: true
                    ))
                    return
                }
                self.hasClaimedSession = true
            } catch {
                self.onStateChanged?(false, false, AuditionStatus(
                    engineLabel: "音频会话不可用",
                    detail: error.localizedDescription,
                    isError: true
                ))
                return
            }

            let willTryNeuTTSFirst = planned.first?.provider == .neuTTSLocal
            let willTryCloud = allowPaidCloudTTS && planned.contains(where: { $0.provider.isPaidCloudAPI })

            if willTryNeuTTSFirst, let neuCandidate = planned.first(where: { $0.provider == .neuTTSLocal }) {
                let preset = LocalTTSVoicePreset.preset(id: neuCandidate.voiceID) ?? LocalTTSVoicePreset.builtInPresets[0]
                self.onStateChanged?(true, false, AuditionStatus(
                    engineLabel: "正在本地合成 \(preset.title)…",
                    detail: "NeuTTS Mini 1 离线 24kHz",
                    isError: false
                ))
                let startedAt = Date()
                self.isSynthesizingLocalNeuTTS = true
                do {
                    let synthesized = try await self.localTTSEngine.synthesizeCompletePCM24k(
                        text: sampleText,
                        voiceID: preset.id,
                        language: "zh",
                        speechRate: 1.0
                    )
                    self.isSynthesizingLocalNeuTTS = false
                    guard !Task.isCancelled else { return }
                    if !synthesized.pcm16.isEmpty {
                        let latencyMs = max(1, Int(Date().timeIntervalSince(startedAt) * 1000))
                        let wav = RealtimeWAVEncoder.encodePCM16ToWAV(
                            pcm16Data: synthesized.pcm16,
                            sampleRate: synthesized.sampleRate,
                            channels: 1
                        )
                        try self.playWAVData(
                            wav,
                            status: AuditionStatus(
                                engineLabel: "NeuTTS Mini 1 · \(preset.title)",
                                detail: "本地离线神经人声 · \(latencyMs) ms",
                                isError: false
                            )
                        )
                        return
                    }
                } catch is CancellationError {
                    self.isSynthesizingLocalNeuTTS = false
                    return
                } catch let voiceError as LocalVoiceError where voiceError == .cancelled {
                    self.isSynthesizingLocalNeuTTS = false
                    return
                } catch {
                    self.isSynthesizingLocalNeuTTS = false
                    if !localVoice.fallbackToSystemVoiceWhenModelMissing && !willTryCloud {
                        self.finishPlaybackCleanup(finalStatus: AuditionStatus(
                            engineLabel: "NeuTTS 试听失败",
                            detail: error.localizedDescription,
                            isError: true
                        ))
                        return
                    }
                }
            }

            if willTryCloud {
                self.onStateChanged?(true, false, AuditionStatus(
                    engineLabel: "正在合成云端神经人声…",
                    detail: "",
                    isError: false
                ))
                let client = self.ttsClient
                let synthesized = await client.synthesizeCloudPCMBufferIfAllowed(
                    text: sampleText,
                    rawVoiceName: rawVoiceName,
                    allowPaidCloudTTS: allowPaidCloudTTS,
                    credentials: credentials
                )
                guard !Task.isCancelled else { return }
                if let (pcm, result) = synthesized, !pcm.isEmpty {
                    let wav = RealtimeWAVEncoder.encodePCM16ToWAV(
                        pcm16Data: pcm,
                        sampleRate: result.sampleRate,
                        channels: 1
                    )
                    do {
                        try self.playWAVData(
                            wav,
                            status: AuditionStatus(
                                engineLabel: result.voiceLabel,
                                detail: "云端神经直出 · \(result.latencyMs) ms",
                                isError: false
                            )
                        )
                        return
                    } catch {
                        // 解码失败继续无缝回退到升级后的端侧人声
                    }
                }
                if localVoice.fallbackToSystemVoiceWhenModelMissing {
                    self.speakLocalSystemVoice(
                        text: sampleText,
                        rawVoiceName: rawVoiceName,
                        fallbackNote: "云端暂不可用，已自动切换免费系统人声"
                    )
                } else {
                    self.finishPlaybackCleanup(finalStatus: AuditionStatus(
                        engineLabel: "云端试听暂不可用",
                        detail: "请前往「设置 → 离线语音」下载 NeuTTS Mini 1 核心语音包（78.5 MB）。",
                        isError: true
                    ))
                }
                return
            }

            let missingNeuNote: String? = (wantsLocalNeuTTS && !isLocalNeuTTSReady)
                ? "尚未下载 NeuTTS（设置 → 离线语音，78.5 MB），当前临时回退系统人声"
                : nil
            self.speakLocalSystemVoice(text: sampleText, rawVoiceName: rawVoiceName, fallbackNote: missingNeuNote)
        }
    }

    func stop(notify: Bool = true) {
        activeTask?.cancel()
        activeTask = nil
        if isSynthesizingLocalNeuTTS {
            isSynthesizingLocalNeuTTS = false
            localTTSEngine.cancelCurrentSynthesis()
        }
        audioPlayer?.stop()
        audioPlayer?.delegate = nil
        audioPlayer = nil
        audioPlayerDelegateProxy = nil
        resumePlaybackCompletionIfNeeded()
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer?.delegate = nil
        synthesizer = nil
        synthesizerDelegateProxy = nil
        if hasClaimedSession {
            hasClaimedSession = false
            AudioSessionOwner.shared.releasePlayback(by: self)
        }
        if notify {
            onStateChanged?(false, false, nil)
        }
    }

    private func resumePlaybackCompletionIfNeeded() {
        guard let cont = playbackCompletionContinuation else { return }
        playbackCompletionContinuation = nil
        cont.resume()
    }

    func giveWayToRecording() {
        stop(notify: true)
    }

    private func playWAVData(_ wavData: Data, status: AuditionStatus) throws {
        let player = try AVAudioPlayer(data: wavData)
        let proxy = AudioPlayerDelegateProxy { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.finishPlaybackCleanup(finalStatus: status)
            }
        }
        player.delegate = proxy
        player.prepareToPlay()
        self.audioPlayer = player
        self.audioPlayerDelegateProxy = proxy
        onStateChanged?(false, true, status)
        if !player.play() {
            throw NSError(domain: "RealtimeVoiceAuditionPlayer", code: -1, userInfo: [NSLocalizedDescriptionKey: "播放器启动失败"])
        }
    }

    private func speakLocalSystemVoice(text: String, rawVoiceName: String?, fallbackNote: String?) {
        let improved = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = improved.isEmpty ? SpokenMathTextNormalizer.normalizeForSpeech(text) : improved
        let resolved = LocalChineseVoiceSelector.resolveSystemVoice(for: rawVoiceName)
        let tier = resolved.descriptor?.qualityTier ?? .standard
        let prosody = LocalSpeechProsody.recommended(for: tier)

        let voiceName = resolved.descriptor?.displayTitle ?? "系统中文人声"
        let tierPrefix: String
        switch tier {
        case .neural: tierPrefix = "系统神经人声"
        case .premium: tierPrefix = "系统优质人声"
        case .enhanced: tierPrefix = "系统增强人声"
        case .standard: tierPrefix = "系统基础人声"
        }
        let status = AuditionStatus(
            engineLabel: "\(tierPrefix) · \(voiceName)",
            detail: fallbackNote ?? "本地免费零 API 费用",
            isError: false
        )

        let synth = AVSpeechSynthesizer()
        synth.usesApplicationAudioSession = true
        let proxy = AuditionSpeechDelegateProxy { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.finishPlaybackCleanup(finalStatus: status)
            }
        }
        synth.delegate = proxy
        self.synthesizer = synth
        self.synthesizerDelegateProxy = proxy

        let utterance = AVSpeechUtterance(string: normalized)
        utterance.voice = resolved.voice
        utterance.rate = prosody.rate
        utterance.pitchMultiplier = 1.0
        utterance.preUtteranceDelay = prosody.preUtteranceDelay
        utterance.postUtteranceDelay = prosody.postUtteranceDelay
        utterance.volume = prosody.volume

        onStateChanged?(false, true, status)
        synth.speak(utterance)
    }

    private func finishPlaybackCleanup(finalStatus: AuditionStatus) {
        audioPlayer?.delegate = nil
        audioPlayer = nil
        audioPlayerDelegateProxy = nil
        synthesizer?.delegate = nil
        synthesizer = nil
        synthesizerDelegateProxy = nil
        if hasClaimedSession {
            hasClaimedSession = false
            AudioSessionOwner.shared.releasePlayback(by: self)
        }
        onStateChanged?(false, false, finalStatus)
    }
}
