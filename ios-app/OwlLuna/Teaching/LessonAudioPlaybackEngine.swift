import AVFoundation
import Foundation
import InkBridgeKit
import QuartzCore
import UIKit

// MARK: - 讲题音频词标与片段值类型（与教学状态机解耦）

/// 音频中的单个词/短句时间戳（统一使用未变速的 1.0x 媒体秒）。
public struct LessonAudioWordMark: Codable, Hashable, Sendable {
    public let utf16Start: Int
    public let utf16End: Int
    /// 词首在未变速音频中的时间（秒）。
    public let time: Double
    /// 词末有效发声结束时间（秒），避免把停顿误摊给绘图。
    public let until: Double?

    public init(utf16Start: Int, utf16End: Int, time: Double, until: Double? = nil) {
        self.utf16Start = utf16Start
        self.utf16End = utf16End
        self.time = time
        self.until = until
    }
}

/// 音画同步词标来源与精度标记（严禁将无词标或估算结果冒充同次离线 PCM 词标）。
public enum LessonAudioTimingQuality: String, Codable, Hashable, Sendable {
    /// 来自词级实测回调的精确词标。
    case marked
    /// 按短句/词段边界对齐，并由 `AVSpeechSynthesizerDelegate.willSpeakRangeOfSpeechString` 实时逐词校准。
    case phrase
    /// 基于音频/文本时长估算。
    case estimated
    /// 无声模式（本地教学时钟驱动）。
    case silent
}

/// 本地音频预热缓存键（按朗读稿 + 音色 + 语言 + 倍速 + 会话 + 代次键控）。
public struct LessonAudioCacheKey: Hashable, Sendable {
    public let spokenText: String
    public let voiceIdentifier: String
    public let language: String
    public let playbackRate: Double
    public let sessionID: UUID
    public let epoch: Int

    public init(
        spokenText: String,
        voiceIdentifier: String,
        language: String,
        playbackRate: Double,
        sessionID: UUID,
        epoch: Int
    ) {
        self.spokenText = spokenText
        self.voiceIdentifier = voiceIdentifier
        self.language = language
        self.playbackRate = AITeachingRoleBinding.normalizedSpeechRate(playbackRate)
        self.sessionID = sessionID
        self.epoch = epoch
    }
}

/// 已就绪并可立即播放的讲题单句音频片段。
public struct LessonAudioClip: Sendable {
    public let clipID: UUID
    public let cacheKey: LessonAudioCacheKey
    public let originalText: String
    public let spokenText: String
    /// 云端神经 TTS 合成的 16-bit Little-Endian 单声道 PCM 样本；本机直出朗读或静音片段为空。
    public let pcm16Data: Data
    public let sampleRate: Double
    public let frameCount: Int
    /// 原始缓冲的 `mBytesPerFrame`（仅作诊断与校验记录）。
    public let nativeBytesPerFrame: Int
    /// 未变速的参考媒体时长（秒）。
    public let duration: Double
    public let wordMarks: [LessonAudioWordMark]
    public let timingQuality: LessonAudioTimingQuality
    public let voiceDisplayTitle: String
    public let usedPaidCloudTTS: Bool
    public let usedLocalNeuTTS: Bool
    /// 当为 `true` 时，`wordMarks` 已位于 `originalText`（`step.say`）的 UTF-16 坐标系，调用方无需再经 `norm.mapSpokenMarksToRaw` 二次映射。
    public let wordMarksUseOriginalTextCoordinates: Bool
    /// 若因本地 NeuTTS 未安装且禁止回退系统语音而切为静音，携带清晰中文下载引导。
    public let requiresLocalModelDownloadNotice: String?

    public init(
        clipID: UUID = UUID(),
        cacheKey: LessonAudioCacheKey,
        originalText: String,
        spokenText: String,
        pcm16Data: Data,
        sampleRate: Double,
        frameCount: Int,
        nativeBytesPerFrame: Int,
        duration: Double,
        wordMarks: [LessonAudioWordMark],
        timingQuality: LessonAudioTimingQuality,
        voiceDisplayTitle: String,
        usedPaidCloudTTS: Bool = false,
        usedLocalNeuTTS: Bool = false,
        wordMarksUseOriginalTextCoordinates: Bool = false,
        requiresLocalModelDownloadNotice: String? = nil
    ) {
        self.clipID = clipID
        self.cacheKey = cacheKey
        self.originalText = originalText
        self.spokenText = spokenText
        self.pcm16Data = pcm16Data
        self.sampleRate = sampleRate
        self.frameCount = frameCount
        self.nativeBytesPerFrame = nativeBytesPerFrame
        self.duration = duration
        self.wordMarks = wordMarks
        self.timingQuality = timingQuality
        self.voiceDisplayTitle = voiceDisplayTitle
        self.usedPaidCloudTTS = usedPaidCloudTTS
        self.usedLocalNeuTTS = usedLocalNeuTTS
        self.wordMarksUseOriginalTextCoordinates = wordMarksUseOriginalTextCoordinates
        self.requiresLocalModelDownloadNotice = requiresLocalModelDownloadNotice
    }
}

/// 讲题音频播放器当前状态。
public enum LessonAudioPlaybackState: Equatable, Sendable {
    case idle
    case synthesizing
    case playing(clipID: UUID, mediaTime: Double, duration: Double)
    case paused(clipID: UUID, mediaTime: Double, duration: Double)
    case finished(clipID: UUID, duration: Double)
    case interrupted(reason: String)
}

// MARK: - 讲题专用内置语音播报与同步时钟引擎

/// iPad 原生 AI 讲题单时钟语音播报引擎（直接复用墨页原本内置的语音系统）：
/// - **优先链路 1（已开启 `allowPaidCloudTTS` 且存在可用云端音色/凭据）**：
///   调用墨页内置 `NeuralTTSClient.synthesizeCloudPCMBufferIfAllowed` 合成 PCM16；
///   开麦对话期经共享 `RealtimeAudioEngine.playManagedPCM16` 同通道播音并共享防自听门控，
///   纯听讲期经 `AVAudioPlayer`（原生倍速）播放，均结合 `CADisplayLink` 精确推进并确保播完可靠回调 `onClipCompleted`；
/// - **优先链路 2（默认免费本机人声，或云端不可用自动无缝降级）**：
///   直接调用墨页内置 `AVSpeechSynthesizer.speak(utterance)`（`LocalChineseVoiceSelector` + `LocalSpeechProsody` +
///   `SpokenMathTextNormalizer`，`usesApplicationAudioSession = true`，彻底告别 iPadOS 上 `AVSpeechSynthesizer.write` 静音卡死），
///   同步驱动 `sharedRealtimeEngine.setExternalTTSPlaybackActive` 防自听同时保留语音插话；
///   通过 `didStart`、`willSpeakRangeOfSpeechString`（逐词实时锁步驱动 `LessonTimelineEngine` 边说边画）与
///   `didFinish`（100% 保证播完自动推进下一步）配合 60Hz `CADisplayLink` 词间平滑插值输出连续媒体时间；
/// - **路由切换自动继续**：对 `.categoryChange` / `.override` / `.newDeviceAvailable` / `.oldDeviceUnavailable` 做到无缝自动继续，
///   绝不因音频路由切换中断播报或卡死多步推进；仅真实系统来电中断暂停并在 `.shouldResume` 时自动恢复；
/// - 严格遵守 `allowPaidCloudTTS` 开关：关闭时绝不触发任何付费云 TTS。
@MainActor
final class LessonAudioPlaybackEngine: NSObject, AudioSessionUser {

    enum PlaybackError: Error, LocalizedError, Sendable {
        case emptyText
        case audioSessionBusy
        case synthesisTimedOut
        case audioEngineStartFailed(String)

        var errorDescription: String? {
            switch self {
            case .emptyText:
                return "朗读文本为空。"
            case .audioSessionBusy:
                return "当前有其他窗口正在录音或实时语音占用音频通道，已保持静音等待。"
            case .synthesisTimedOut:
                return "语音合成超时，已切换无声板书时钟。"
            case .audioEngineStartFailed(let detail):
                return "讲题播报启动失败：\(detail)"
            }
        }
    }

    private enum ActiveBackend {
        case none
        case silentClock
        case liveSystemSpeech
        case sharedRealtimePCM
        case standaloneAudioPlayer
    }

    // MARK: 公开状态与回调（100% 向后兼容）

    private(set) var state: LessonAudioPlaybackState = .idle {
        didSet {
            if state != oldValue {
                onStateChanged?(state)
            }
        }
    }

    private(set) var playbackRate: Double = AITeachingRoleBinding.defaultSpeechRate
    private(set) var isSoundEnabled: Bool = true
    private(set) var currentMediaTime: Double = 0
    private(set) var activeClip: LessonAudioClip?

    /// 付费云端 TTS 开关：关闭时绝不触发任何付费云 TTS（含试听、预热与重试）。
    var allowPaidCloudTTS: Bool = false

    /// 当由 `LessonVoiceSessionAdapter` 的 `sharedRealtimeEngine` 持有 `claimLiveVoice` 时设为 `false`；
    /// 纯听讲无收音时保持 `true`，由本引擎自主 `claimPlayback / releasePlayback`。
    var managesAudioSession: Bool = true

    /// 60Hz 显示刷新回调：输出 `(clipID, mediaTimeSeconds, totalDurationSeconds, timingQuality)`。
    var onMediaTimeTick: ((_ clipID: UUID, _ mediaTime: Double, _ duration: Double, _ quality: LessonAudioTimingQuality) -> Void)?
    /// 实时字符级朗读边界回调：由 `AVSpeechSynthesizerDelegate.willSpeakRangeOfSpeechString`（或 PCM/静音词标越界）驱动，
    /// 供 `LessonSessionController` 精确触发 Sync-Beat 内联锚点 `[#a1]`（执行 `t_mark + 150ms` 语音微前导与 Catch-up Clamp）。
    var onSpokenCharacterRange: ((_ clipID: UUID, _ utf16Range: NSRange, _ mediaTime: Double) -> Void)?
    var onStateChanged: ((LessonAudioPlaybackState) -> Void)?
    var onClipCompleted: ((_ clipID: UUID, _ duration: Double) -> Void)?
    /// 通知收音适配器当前扬声器是否正在输出老师语音（用于防自听门控与免按键插话）。
    var onPlaybackActivityChanged: ((_ isAudible: Bool) -> Void)?
    var onInterrupted: ((_ reason: String) -> Void)?
    /// 答疑台可选择在音频不可用时继续板书。未注册的纯声音试听仍向调用方抛错。
    var onSilentBoardFallback: (() -> Void)?

    /// 可选云端凭据提供器（仅在 `allowPaidCloudTTS == true` 时读取；默认只读查询 `UnifiedAIServiceStore.shared`）。
    var cloudTTSCredentialsProvider: (() -> (rawVoiceName: String?, credentials: [NeuralTTSCredential]))?

    /// 可注入的本地神经 TTS 引擎与偏好提供器（默认指向 `NeuTTSLocalEngine.shared` 与 `UnifiedAIServiceStore.shared`）。
    var localTTSEngine: any LocalNeuralTTSEngineProtocol = NeuTTSLocalEngine.shared
    var localVoiceSettingsProvider: @MainActor () -> LocalVoiceSettingsBinding = {
        UnifiedAIServiceStore.shared.bindings.localVoice
    }
    var isLocalNeuTTSModelInstalledProvider: @MainActor () -> Bool = {
        LocalVoiceModelStore.shared.isInstalled(.neuTTSMiniCore)
    }

    /// 当前是否处于真实出声播放状态（不含静音模式与暂停态）。
    var isAudiblyPlaying: Bool {
        guard case .playing = state, let clip = activeClip else { return false }
        return isSoundEnabled && clip.timingQuality != .silent && activeBackend != .silentClock && activeBackend != .none
    }

    // MARK: 共享语音引擎与底层播放器

    private weak var sharedRealtimeEngine: RealtimeAudioEngine?
    private let neuralTTSClient = NeuralTTSClient()
    private let audioSessionOwner: AudioSessionOwner

    private var activeBackend: ActiveBackend = .none
    private var activeLocalTTSSynthesisCount: Int = 0
    private var playbackToken: UInt64 = 0
    private var scheduledStartMediaTime: Double = 0
    private var pausedMediaTime: Double = 0
    private var didClaimPlaybackSession = false
    private var pendingClaimToken: UInt64?
    private var lastReportedAudible = false
    private var wasPausedBySystemInterruption = false

    // 链路 1（纯听讲模式云端 PCM16 播放）：AVAudioPlayer
    private var audioPlayer: AVAudioPlayer?
    private var audioPlayerDelegateProxy: AudioPlayerDelegateProxy?
    private var clock = LessonPlaybackClock(duration: 0)
    private var finishingBoard: (clipID: UUID, startAt: Double)?

    // 链路 2（默认免费本机朗读）：AVSpeechSynthesizer.speak + willSpeakRange 逐词锁步
    private var synthesizer: AVSpeechSynthesizer?
    private var synthesizerDelegateProxy: SpeechDelegateProxy?
    private var liveSpeechOffsets: [ObjectIdentifier: Int] = [:]
    private var liveSpeechStartWatchdogTask: Task<Void, Never>?
    private var liveSpeechFinishWatchdogTask: Task<Void, Never>?

    /// 非 `AVSpeechSynthesizer` 后端（云端 PCM / 静音时钟）已触发过的最大 `wordMarks` 索引，避免重复发射同词回调。
    private var lastEmittedWordMarkIndex: Int = -1

    // 路由自动续播防抖任务
    private var routeAutoResumeTask: Task<Void, Never>?

    // 60Hz / ProMotion 节流 CADisplayLink
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?

    // 本地预热缓存（LRU，上限 12 条 / 16 MB PCM）
    private var clipCache: [LessonAudioCacheKey: LessonAudioClip] = [:]
    private var cacheOrder: [LessonAudioCacheKey] = []
    private var inflightPrefetches: [LessonAudioCacheKey: Task<LessonAudioClip?, Never>] = [:]
    private var localVoiceSelection: (key: String, task: Task<LocalSpeechVoiceDescriptor?, Never>)?
    private let maxCachedClips = 12
    private let maxCachedPCMBytes = 16 * 1024 * 1024

    // 系统观察者
    private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
    private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    private nonisolated(unsafe) var routeChangeObserver: NSObjectProtocol?

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: LessonAudioPlaybackEngine?
        init(owner: LessonAudioPlaybackEngine) { self.owner = owner }

        @objc func handleTick(_ link: CADisplayLink) {
            owner?.handleDisplayLinkTick()
        }
    }

    private final class AudioPlayerDelegateProxy: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
        let onFinish: @Sendable (_ successfully: Bool) -> Void
        init(onFinish: @escaping @Sendable (_ successfully: Bool) -> Void) {
            self.onFinish = onFinish
        }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            onFinish(flag)
        }
        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
            onFinish(false)
        }
    }

    private final class SpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        let onStart: @Sendable (_ utteranceID: ObjectIdentifier) -> Void
        let onWillSpeak: @Sendable (_ utteranceID: ObjectIdentifier, _ location: Int, _ length: Int) -> Void
        let onFinish: @Sendable (_ utteranceID: ObjectIdentifier) -> Void
        let onCancel: @Sendable (_ utteranceID: ObjectIdentifier) -> Void

        init(
            onStart: @escaping @Sendable (_ utteranceID: ObjectIdentifier) -> Void,
            onWillSpeak: @escaping @Sendable (_ utteranceID: ObjectIdentifier, _ location: Int, _ length: Int) -> Void,
            onFinish: @escaping @Sendable (_ utteranceID: ObjectIdentifier) -> Void,
            onCancel: @escaping @Sendable (_ utteranceID: ObjectIdentifier) -> Void
        ) {
            self.onStart = onStart
            self.onWillSpeak = onWillSpeak
            self.onFinish = onFinish
            self.onCancel = onCancel
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
            onStart(ObjectIdentifier(utterance))
        }

        func speechSynthesizer(
            _ synthesizer: AVSpeechSynthesizer,
            willSpeakRangeOfSpeechString characterRange: NSRange,
            utterance: AVSpeechUtterance
        ) {
            onWillSpeak(ObjectIdentifier(utterance), characterRange.location, characterRange.length)
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            onFinish(ObjectIdentifier(utterance))
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            onCancel(ObjectIdentifier(utterance))
        }
    }

    init(audioSessionOwner: AudioSessionOwner = .shared) {
        self.audioSessionOwner = audioSessionOwner
        super.init()
        LocalVoiceMemoryWarningRelay.installIfNeeded()
        RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
        installSystemObservers()
    }

    deinit {
        if let token = memoryWarningObserver { NotificationCenter.default.removeObserver(token) }
        if let token = interruptionObserver { NotificationCenter.default.removeObserver(token) }
        if let token = routeChangeObserver { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - 共享内置 RealtimeAudioEngine 绑定

    /// 绑定来自 `LessonVoiceSessionAdapter` 的共享 `RealtimeAudioEngine`，
    /// 使讲题语音输出与连续语音收音共享同一条 `AVAudioSession`、PCM16 播音通路与防自听门控。
    func attachSharedRealtimeEngine(_ engine: RealtimeAudioEngine?) {
        sharedRealtimeEngine = engine
    }

    // MARK: - 参数控制

    func setSoundEnabled(_ enabled: Bool) {
        guard isSoundEnabled != enabled else { return }
        isSoundEnabled = enabled

        guard case .playing = state, let clip = activeClip else { return }
        let currentPos = sampleCurrentMediaTime()
        if !enabled {
            // 播报中途切静音：平滑切到无声板书时钟继续推进，绝不卡死当前步骤
            stopCurrentBackendOnly()
            startSilentClock(clip: clip, startAt: currentPos)
        } else if activeBackend == .silentClock {
            // 静音中途恢复声音：从当前进度无感起播真实人声
            let expectedToken = playbackToken
            Task { @MainActor [weak self] in
                guard let self, self.playbackToken == expectedToken else { return }
                try? await self.play(clip: clip, startAt: currentPos)
            }
        }
    }

    /// 切换播放倍速（仅支持 `0.8, 1.0, 1.25, 1.5`），倍速只换算一次不重复相乘。
    func setPlaybackRate(_ rate: Double) {
        let normalized = AITeachingRoleBinding.normalizedSpeechRate(rate)
        guard abs(normalized - playbackRate) > 1e-6 else { return }

        if case .playing = state {
            currentMediaTime = sampleCurrentMediaTime()
        }
        playbackRate = normalized

        switch activeBackend {
        case .standaloneAudioPlayer:
            let needsTimeStretch = !Self.shouldBypassTimePitch(for: normalized)
            if let player = audioPlayer, player.enableRate == needsTimeStretch {
                if needsTimeStretch {
                    player.rate = Float(normalized)
                }
            } else if case .playing = state, let clip = activeClip {
                // 在 0.97...1.03 直通绕过与变速声码器之间切换时，从当前进度平滑重启避免电音残留
                let resumeAt = currentMediaTime
                let expectedToken = playbackToken
                Task { @MainActor [weak self] in
                    guard let self, self.playbackToken == expectedToken else { return }
                    try? await self.play(clip: clip, startAt: resumeAt)
                }
            }
        case .sharedRealtimePCM:
            sharedRealtimeEngine?.setManagedPlaybackRate(normalized)
        case .liveSystemSpeech:
            // 系统 AVSpeechUtterance 无法中途改速，若正在播放则从当前媒体位置平滑以新倍速续读
            if case .playing = state, let clip = activeClip {
                let resumeAt = currentMediaTime
                let expectedToken = playbackToken
                Task { @MainActor [weak self] in
                    guard let self, self.playbackToken == expectedToken else { return }
                    try? await self.play(clip: clip, startAt: resumeAt)
                }
            }
        case .silentClock, .none:
            break
        }
    }

    // MARK: - 预热缓存与内存回收

    /// 预准备并缓存目标语句（云端关闭时零网络请求、瞬时就绪；开启 `allowPaidCloudTTS` 时后台预合成云端 PCM16）。
    @discardableResult
    func prefetch(
        originalText: String,
        spokenText: String? = nil,
        preferredVoiceID: String? = nil,
        language: String = "zh-CN",
        playbackRate: Double? = nil,
        sessionID: UUID,
        epoch: Int
    ) -> Task<LessonAudioClip?, Never> {
        let targetRate = AITeachingRoleBinding.normalizedSpeechRate(playbackRate ?? self.playbackRate)
        let normalizedSpoken = Self.prepareSpokenText(originalText: originalText, explicitSpokenText: spokenText)
        let localVoice = localVoiceSettingsProvider()
        let voiceKey = Self.resolveCacheVoiceIdentifier(
            preferredVoiceID: preferredVoiceID,
            allowPaidCloudTTS: allowPaidCloudTTS,
            localVoice: localVoice,
            isNeuTTSInstalled: isLocalNeuTTSModelInstalledProvider()
        )
        let cacheKey = LessonAudioCacheKey(
            spokenText: normalizedSpoken,
            voiceIdentifier: voiceKey,
            language: language,
            playbackRate: targetRate,
            sessionID: sessionID,
            epoch: epoch
        )

        if let cached = cachedClip(for: cacheKey) {
            return Task { cached }
        }
        if let existingTask = inflightPrefetches[cacheKey] {
            return existingTask
        }

        let task = Task<LessonAudioClip?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer { self.inflightPrefetches.removeValue(forKey: cacheKey) }
            let clip = await self.buildClipInternal(
                originalText: originalText,
                spokenText: normalizedSpoken,
                cacheKey: cacheKey,
                preferredVoiceID: preferredVoiceID
            )
            if !Task.isCancelled, let clip {
                self.storeClipInCache(clip)
            }
            return clip
        }
        inflightPrefetches[cacheKey] = task
        return task
    }

    /// 释放指定会话或已过期代次的缓存片段。
    func invalidateCache(sessionID: UUID, keepEpoch: Int? = nil) {
        let keysToDrop = clipCache.keys.filter { key in
            guard key.sessionID == sessionID else { return false }
            if let keepEpoch { return key.epoch != keepEpoch }
            return true
        }
        for key in keysToDrop {
            if activeClip?.cacheKey == key { continue }
            clipCache.removeValue(forKey: key)
            cacheOrder.removeAll { $0 == key }
            inflightPrefetches[key]?.cancel()
            inflightPrefetches.removeValue(forKey: key)
        }
    }

    /// 内存警告时主动释放全部非当前活跃片段的缓存音频。
    func purgeInactiveCachedClips() {
        let activeKey = activeClip?.cacheKey
        for key in Array(clipCache.keys) where key != activeKey {
            clipCache.removeValue(forKey: key)
        }
        cacheOrder.removeAll { $0 != activeKey }
        for (key, task) in inflightPrefetches where key != activeKey {
            task.cancel()
            inflightPrefetches.removeValue(forKey: key)
        }
    }

    // MARK: - 准备播放片段（优先云端神经人声（仅已授权）→ 零卡顿默认本机语音）

    /// 准备（或命中预热缓存）指定讲稿的音频与词标；无声模式下返回 `.silent` 片段。
    func prepareClip(
        originalText: String,
        spokenText: String? = nil,
        preferredVoiceID: String? = nil,
        language: String = "zh-CN",
        sessionID: UUID,
        epoch: Int
    ) async -> LessonAudioClip {
        let normalizedSpoken = Self.prepareSpokenText(originalText: originalText, explicitSpokenText: spokenText)
        let localVoice = localVoiceSettingsProvider()
        let voiceKey = Self.resolveCacheVoiceIdentifier(
            preferredVoiceID: preferredVoiceID,
            allowPaidCloudTTS: allowPaidCloudTTS,
            localVoice: localVoice,
            isNeuTTSInstalled: isLocalNeuTTSModelInstalledProvider()
        )
        let cacheKey = LessonAudioCacheKey(
            spokenText: normalizedSpoken,
            voiceIdentifier: voiceKey,
            language: language,
            playbackRate: playbackRate,
            sessionID: sessionID,
            epoch: epoch
        )

        if !isSoundEnabled {
            return Self.makeSilentClip(
                originalText: originalText,
                spokenText: normalizedSpoken,
                cacheKey: cacheKey
            )
        }

        if let cached = cachedClip(for: cacheKey) {
            return cached
        }
        if let inflight = inflightPrefetches[cacheKey], let result = await inflight.value {
            return result
        }

        if let clip = await buildClipInternal(
            originalText: originalText,
            spokenText: normalizedSpoken,
            cacheKey: cacheKey,
            preferredVoiceID: preferredVoiceID
        ) {
            storeClipInCache(clip)
            return clip
        }

        return Self.makeSilentClip(
            originalText: originalText,
            spokenText: normalizedSpoken,
            cacheKey: cacheKey
        )
    }

    // MARK: - 播放、暂停、继续、跳转与瞬时打断

    /// 播放已就绪的 `LessonAudioClip`（可指定起始未变速媒体时间 `startAt`）。
    func play(clip: LessonAudioClip, startAt: Double = 0) async throws {
        guard !Task.isCancelled else { return }
        stopInternal(resetClip: false, releaseSession: false)
        wasPausedBySystemInterruption = false

        let clampedStart = min(max(0, startAt), max(0, clip.duration))
        activeClip = clip
        scheduledStartMediaTime = clampedStart
        pausedMediaTime = clampedStart
        currentMediaTime = clampedStart
        clock = LessonPlaybackClock(duration: clip.duration, startAt: clampedStart)
        lastEmittedWordMarkIndex = Self.wordMarkIndexBefore(mediaTime: clampedStart, in: clip.wordMarks)

        // 声音已经播完且板书尚未写完时，暂停再继续不能把最后一句重读一次。
        if let finishingBoard, finishingBoard.clipID == clip.clipID, clampedStart > 0,
           clampedStart >= finishingBoard.startAt {
            startSilentClock(clip: clip, startAt: clampedStart)
            return
        }
        finishingBoard = nil
        let trimmedSpoken = clip.spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isSoundEnabled || clip.timingQuality == .silent || trimmedSpoken.isEmpty {
            startSilentClock(clip: clip, startAt: clampedStart)
            return
        }

        // 若已经近乎结尾，直接自然完成并推进下一步
        if clampedStart >= clip.duration - 0.04 {
            finishPlaybackNaturally(clip: clip)
            return
        }

        // 当共享 RealtimeAudioEngine 正在运行时直接共用其 .playAndRecord 会话，绝不抢占 claimPlayback
        let usingSharedVoiceSession = (sharedRealtimeEngine?.isRunning == true)
        if !usingSharedVoiceSession && managesAudioSession && !didClaimPlaybackSession {
            let expectedToken = playbackToken
            pendingClaimToken = expectedToken
            defer {
                if pendingClaimToken == expectedToken { pendingClaimToken = nil }
            }
            do {
                guard try await audioSessionOwner.claimPlayback(for: self) else {
                    throw PlaybackError.audioSessionBusy
                }
            } catch {
                guard playbackToken == expectedToken, !Task.isCancelled else { return }
                guard let onSilentBoardFallback else {
                    state = .interrupted(reason: error.localizedDescription)
                    throw error
                }
                // 没有媒体时钟，动画会永久停在第一帧。只让本步静音，下一步仍可重新申请声音。
                startSilentClock(clip: clip, startAt: clampedStart)
                onSilentBoardFallback()
                return
            }
            guard playbackToken == expectedToken, !Task.isCancelled else {
                // 等待硬件激活时可能已经切步、暂停或换题。
                if pendingClaimToken == expectedToken, !didClaimPlaybackSession {
                    audioSessionOwner.releasePlayback(by: self)
                }
                return
            }
            didClaimPlaybackSession = true
        }

        // 优先链路 1：已合成 PCM16（云端神经 TTS）→ 共享 RealtimeAudioEngine（开麦时）或 AVAudioPlayer（纯听讲时）
        if !clip.pcm16Data.isEmpty && clip.frameCount > 0 {
            if usingSharedVoiceSession, let shared = sharedRealtimeEngine {
                if startSharedRealtimePCMPlayback(clip: clip, startAt: clampedStart, sharedEngine: shared) {
                    return
                }
            }
            if startStandaloneAudioPlayerPlayback(clip: clip, startAt: clampedStart) {
                return
            }
        }

        // 优先链路 2：默认免费本机人声（墨页内置 AVSpeechSynthesizer.speak + willSpeakRange 实时逐词同步）
        let expectedToken = playbackToken
        let voice = await localVoiceDescriptor(for: clip.cacheKey.voiceIdentifier)
        guard playbackToken == expectedToken, !Task.isCancelled else { return }
        startLiveSystemSpeechPlayback(clip: clip, startAt: clampedStart, descriptor: voice)
    }

    /// 暂停播放并立即冻结媒体时间与显示刷新（不触发自然播完）。
    func pause() {
        guard case .playing(let clipID, _, let duration) = state else { return }
        let frozenTime = sampleCurrentMediaTime()
        playbackToken &+= 1
        routeAutoResumeTask?.cancel()
        routeAutoResumeTask = nil
        stopDisplayLink()
        stopCurrentBackendOnly()

        pausedMediaTime = frozenTime
        scheduledStartMediaTime = frozenTime
        currentMediaTime = frozenTime
        notifyAudibleChangedIfNeeded(false)
        state = .paused(clipID: clipID, mediaTime: frozenTime, duration: duration)
        onMediaTimeTick?(clipID, frozenTime, duration, activeClip?.timingQuality ?? .phrase)
    }

    /// 从暂停时的冻结位置继续播放。
    func resume() async throws {
        guard case .paused = state, let clip = activeClip else { return }
        try await play(clip: clip, startAt: pausedMediaTime)
    }

    /// 跳转到指定未变速媒体时间（秒）；若正在播放则无缝从新位置继续，若已暂停则保持冻结并更新画面。
    func seek(to mediaTime: Double) async throws {
        guard let clip = activeClip else { return }
        let clamped = min(max(0, mediaTime), max(0, clip.duration))
        let wasPlaying: Bool
        if case .playing = state { wasPlaying = true } else { wasPlaying = false }

        if wasPlaying {
            try await play(clip: clip, startAt: clamped)
        } else {
            playbackToken &+= 1
            pausedMediaTime = clamped
            scheduledStartMediaTime = clamped
            currentMediaTime = clamped
            state = .paused(clipID: clip.clipID, mediaTime: clamped, duration: clip.duration)
            onMediaTimeTick?(clip.clipID, clamped, clip.duration, clip.timingQuality)
        }
    }

    /// 立即停止并冻结播放（用于打断、切步、换题或结束会话），释放音频队列。
    func stop(releaseSession: Bool = true) {
        wasPausedBySystemInterruption = false
        stopInternal(resetClip: true, releaseSession: releaseSession)
        state = .idle
    }

    /// 瞬时打断停声，保留最后冻结的 `currentMediaTime` 供检查点记录。
    @discardableResult
    func interruptImmediately(reason: String = "用户打断") -> Double {
        let frozenTime = sampleCurrentMediaTime()
        wasPausedBySystemInterruption = false
        stopInternal(resetClip: false, releaseSession: false)
        pausedMediaTime = frozenTime
        currentMediaTime = frozenTime
        state = .interrupted(reason: reason)
        return frozenTime
    }

    // MARK: - AudioSessionUser

    func giveWayToRecording() {
        // 若抢占会话的是本讲题会话自己的 sharedRealtimeEngine（例如边播边点「开始对话」），
        // 无感把播放会话所有权移交给 sharedRealtimeEngine，绝不误报「另一窗口开始录音」或打断讲题！
        if let shared = sharedRealtimeEngine, audioSessionOwner.isLiveVoice(shared) {
            if didClaimPlaybackSession {
                didClaimPlaybackSession = false
                audioSessionOwner.releasePlayback(by: self)
            }
            shared.setExternalTTSPlaybackActive(isAudiblyPlaying)
            return
        }

        let reason = "另一窗口开始录音，已自动暂停讲题播音。"
        _ = interruptImmediately(reason: reason)
        if didClaimPlaybackSession {
            didClaimPlaybackSession = false
            audioSessionOwner.releasePlayback(by: self)
        }
        onInterrupted?(reason)
    }

    // MARK: - 链路 1A：经共享 RealtimeAudioEngine 播放云端 PCM16

    private func startSharedRealtimePCMPlayback(
        clip: LessonAudioClip,
        startAt: Double,
        sharedEngine: RealtimeAudioEngine
    ) -> Bool {
        let startFrame = min(clip.frameCount, max(0, Int((startAt * clip.sampleRate).rounded())))
        let remainingFrames = clip.frameCount - startFrame
        guard remainingFrames > 0 else {
            finishPlaybackNaturally(clip: clip)
            return true
        }

        let byteStart = startFrame * MemoryLayout<Int16>.size
        let byteEnd = min(clip.pcm16Data.count, byteStart + remainingFrames * MemoryLayout<Int16>.size)
        guard byteEnd > byteStart else { return false }
        let slice = Data(clip.pcm16Data[byteStart..<byteEnd])

        playbackToken &+= 1
        let expectedToken = playbackToken
        let clipID = clip.clipID
        let duration = clip.duration

        let accepted = sharedEngine.playManagedPCM16(
            slice,
            sampleRate: Int(clip.sampleRate.rounded()),
            playbackRate: playbackRate
        ) { [weak self] in
            guard let self, self.playbackToken == expectedToken else { return }
            guard let active = self.activeClip, active.clipID == clipID else { return }
            self.finishAudiblePlayback(clip: active)
        }
        guard accepted else { return false }

        activeBackend = .sharedRealtimePCM
        scheduledStartMediaTime = Double(startFrame) / clip.sampleRate
        currentMediaTime = scheduledStartMediaTime
        clock.start(at: CACurrentMediaTime())
        state = .playing(clipID: clipID, mediaTime: currentMediaTime, duration: duration)
        notifyAudibleChangedIfNeeded(true)
        startDisplayLink()
        onMediaTimeTick?(clipID, currentMediaTime, duration, clip.timingQuality)
        return true
    }

    // MARK: - 链路 1B：纯听讲期经 AVAudioPlayer 播放云端 PCM16（原生倍速）

    private func startStandaloneAudioPlayerPlayback(clip: LessonAudioClip, startAt: Double) -> Bool {
        let wav = RealtimeWAVEncoder.encodePCM16ToWAV(
            pcm16Data: clip.pcm16Data,
            sampleRate: Int(clip.sampleRate.rounded()),
            channels: 1
        )
        guard let player = try? AVAudioPlayer(data: wav) else { return false }

        playbackToken &+= 1
        let expectedToken = playbackToken
        let clipID = clip.clipID
        let duration = clip.duration

        let proxy = AudioPlayerDelegateProxy { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackToken == expectedToken else { return }
                guard let active = self.activeClip, active.clipID == clipID else { return }
                self.finishAudiblePlayback(clip: active)
            }
        }
        player.delegate = proxy
        // 0.97...1.03 区间彻底绕过 AVAudioPlayer 时间拉伸声码器，消除 1.0x 原速金属电音
        let bypassTimePitch = Self.shouldBypassTimePitch(for: playbackRate)
        player.enableRate = !bypassTimePitch
        if !bypassTimePitch {
            player.rate = Float(playbackRate)
        }
        player.volume = isSoundEnabled ? 1.0 : 0.0
        player.currentTime = min(max(0, startAt), max(0, player.duration - 0.02))
        player.prepareToPlay()
        guard player.play() else { return false }

        self.audioPlayer = player
        self.audioPlayerDelegateProxy = proxy
        self.activeBackend = .standaloneAudioPlayer
        self.scheduledStartMediaTime = startAt
        self.currentMediaTime = startAt
        clock.start(at: CACurrentMediaTime())
        self.state = .playing(clipID: clipID, mediaTime: currentMediaTime, duration: duration)
        notifyAudibleChangedIfNeeded(true)
        startDisplayLink()
        onMediaTimeTick?(clipID, currentMediaTime, duration, clip.timingQuality)
        return true
    }

    // MARK: - 链路 2：墨页内置 AVSpeechSynthesizer.speak（实时逐词回调 + didFinish 100% 自动推进）

    struct LiveSystemSpeechItem {
        let utterance: AVSpeechUtterance
        let run: LessonSystemSpeechRun
        let globalUTF16Offset: Int
    }

    /// 倍速在 `0.97...1.03` 区间内直接绕过时间拉伸声码器（`AVAudioUnitTimePitch` / `AVAudioPlayer.enableRate`），彻底消除电音。
    nonisolated static func shouldBypassTimePitch(for playbackRate: Double) -> Bool {
        abs(playbackRate - 1.0) <= 0.03
    }

    /// 优选支持中英自然混读的 `zh-CN` 系统声线（严格按 `premium > enhanced > default` 排序，排除机械 Eloquence 声线）。
    static func preferredBilingualChineseVoice(
        explicitVoice: AVSpeechSynthesisVoice?,
        descriptor: LocalSpeechVoiceDescriptor?
    ) -> AVSpeechSynthesisVoice? {
        if let explicitVoice { return explicitVoice }
        if let descriptor, let resolved = AVSpeechSynthesisVoice(identifier: descriptor.identifier) {
            return resolved
        }
        let zhVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                let lang = voice.language.lowercased()
                let id = voice.identifier.lowercased()
                return (lang == "zh-cn" || lang.hasPrefix("zh-hans")) && !id.contains("eloquence")
            }
        let ranked = zhVoices.sorted { lhs, rhs in
            let lScore = voiceQualityRank(lhs)
            let rScore = voiceQualityRank(rhs)
            if lScore != rScore { return lScore > rScore }
            return lhs.identifier < rhs.identifier
        }
        return ranked.first ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    private static func preferredNaturalEnglishVoice() -> AVSpeechSynthesisVoice? {
        let enVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                let lang = voice.language.lowercased()
                let id = voice.identifier.lowercased()
                return lang == "en-us" && !id.contains("eloquence")
            }
        let ranked = enVoices.sorted { lhs, rhs in
            let lScore = voiceQualityRank(lhs)
            let rScore = voiceQualityRank(rhs)
            if lScore != rScore { return lScore > rScore }
            return lhs.identifier < rhs.identifier
        }
        return ranked.first ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private static func voiceQualityRank(_ voice: AVSpeechSynthesisVoice) -> Int {
        let lowerID = voice.identifier.lowercased()
        var score: Int
        switch voice.quality {
        case .premium: score = 3_000
        case .enhanced: score = 2_000
        default: score = 1_000
        }
        if lowerID.contains("gryphon") || lowerID.contains("siri") {
            score += 500
        }
        if lowerID.contains("super-compact") {
            score -= 200
        } else if lowerID.contains("compact") {
            score -= 100
        }
        return score
    }

    static func buildLiveSystemSpeechItems(
        remainingText: String,
        startOffset: Int,
        primaryVoice: AVSpeechSynthesisVoice?,
        spellingVoice: AVSpeechSynthesisVoice?,
        prosody: LocalSpeechProsody,
        playbackRate: Double,
        isSoundEnabled: Bool
    ) -> [LiveSystemSpeechItem] {
        let runs = LessonSystemSpeechRun.split(remainingText)
        let resolvedPrimaryVoice = preferredBilingualChineseVoice(explicitVoice: primaryVoice, descriptor: nil)
        // 当主中文声线已达增强/优质/神经档位时，直接由同一 `zh-CN` 声线自然中英混读，避免硬切两套不同音色造成突兀跳跃；
        // 仅当主声线缺失或为低质量默认档位且调用方未指定时，才回退优选高质量 `en-US` 声线拼读。
        let primarySupportsNaturalBilingual: Bool = {
            guard let voice = resolvedPrimaryVoice else { return false }
            let lang = voice.language.lowercased()
            let id = voice.identifier.lowercased()
            let isZhCN = (lang == "zh-cn" || lang.hasPrefix("zh-hans"))
            let isHighTier = voice.quality == .premium
                || voice.quality == .enhanced
                || id.contains("gryphon")
                || id.contains("siri")
            return isZhCN && isHighTier
        }()
        let resolvedSpellingVoice: AVSpeechSynthesisVoice? = {
            guard runs.contains(where: \.isSpelling) else { return nil }
            if let spellingVoice { return spellingVoice }
            if primarySupportsNaturalBilingual { return nil }
            return preferredNaturalEnglishVoice()
        }()
        return runs.enumerated().map { index, run in
            let utterance = run.makeUtterance(primaryVoice: resolvedPrimaryVoice, spellingVoice: resolvedSpellingVoice)
            let baseRate = run.isSpelling ? min(prosody.rate, LessonSystemSpeechRun.spellingBaseRate) : prosody.rate
            utterance.rate = utteranceRate(baseProsodyRate: baseRate, playbackRate: playbackRate)
            // 系统朗读强制原音高 1.0，杜绝人工变调引入的机械电音
            utterance.pitchMultiplier = 1.0
            let delays = LessonSystemSpeechRun.utteranceDelays(at: index, in: runs)
            utterance.preUtteranceDelay = delays.pre
            utterance.postUtteranceDelay = delays.post
            utterance.volume = isSoundEnabled ? prosody.volume : 0.0
            return LiveSystemSpeechItem(
                utterance: utterance,
                run: run,
                globalUTF16Offset: startOffset + run.utf16Offset
            )
        }
    }

    private func startLiveSystemSpeechPlayback(
        clip: LessonAudioClip, startAt: Double, descriptor: LocalSpeechVoiceDescriptor?
    ) {
        let nsFull = clip.spokenText as NSString
        var startOffset = Self.utf16Offset(forMediaTime: startAt, in: clip)
        // 跳过起始空白后再截取子串，保证 willSpeakRangeOfSpeechString 的 location + startOffset 精确对齐原朗读稿 UTF-16 坐标
        while startOffset < nsFull.length {
            let unit = nsFull.character(at: startOffset)
            if let scalar = UnicodeScalar(unit), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                startOffset += 1
            } else {
                break
            }
        }
        guard startOffset < nsFull.length else {
            finishPlaybackNaturally(clip: clip)
            return
        }
        let remainingRaw = nsFull.substring(from: startOffset)
        let remainingText = remainingRaw.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        guard !remainingText.isEmpty else {
            finishPlaybackNaturally(clip: clip)
            return
        }

        // 若旧 synthesizer 仍在说话，先停旧实例再换干净新实例，彻底规避 iPadOS stopSpeaking 后紧接 speak 被误取消的已知坑
        if let existing = synthesizer, existing.isSpeaking || existing.isPaused {
            existing.delegate = nil
            existing.stopSpeaking(at: .immediate)
            synthesizer = nil
            synthesizerDelegateProxy = nil
        }

        playbackToken &+= 1
        let expectedToken = playbackToken
        let clipID = clip.clipID
        let duration = clip.duration

        let synth = synthesizer ?? {
            let s = AVSpeechSynthesizer()
            s.usesApplicationAudioSession = true
            self.synthesizer = s
            return s
        }()
        synth.usesApplicationAudioSession = true

        let tier = descriptor?.qualityTier ?? .standard
        let prosody = LocalSpeechProsody.recommended(for: tier)

        let primaryVoice = Self.preferredBilingualChineseVoice(
            explicitVoice: descriptor.flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) },
            descriptor: descriptor
        )
        let items = Self.buildLiveSystemSpeechItems(
            remainingText: remainingText,
            startOffset: startOffset,
            primaryVoice: primaryVoice,
            spellingVoice: nil,
            prosody: prosody,
            playbackRate: playbackRate,
            isSoundEnabled: isSoundEnabled
        )
        liveSpeechOffsets.removeAll(keepingCapacity: true)
        let utterances = items.map { item -> AVSpeechUtterance in
            liveSpeechOffsets[ObjectIdentifier(item.utterance)] = item.globalUTF16Offset
            return item.utterance
        }
        guard let last = utterances.last else {
            finishPlaybackNaturally(clip: clip)
            return
        }
        let lastID = ObjectIdentifier(last)

        let proxy = SpeechDelegateProxy(
            onStart: { [weak self] startedID in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.playbackToken == expectedToken,
                          self.liveSpeechOffsets[startedID] != nil else { return }
                    self.clock.start(at: CACurrentMediaTime())
                    self.liveSpeechStartWatchdogTask?.cancel()
                    self.liveSpeechStartWatchdogTask = nil
                    self.armLiveSpeechFinishWatchdog(expectedToken: expectedToken, clipID: clipID)
                }
            },
            onWillSpeak: { [weak self] spokenID, location, length in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.playbackToken == expectedToken,
                          let offset = self.liveSpeechOffsets[spokenID],
                          let active = self.activeClip,
                          active.clipID == clipID else { return }
                    self.handleLiveSpeechWordCallback(
                        clip: active,
                        globalStart: offset + max(0, location),
                        length: length,
                        expectedToken: expectedToken
                    )
                }
            },
            onFinish: { [weak self] finishedID in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.playbackToken == expectedToken,
                          self.liveSpeechOffsets.removeValue(forKey: finishedID) != nil,
                          finishedID == lastID,
                          let active = self.activeClip,
                          active.clipID == clipID else { return }
                    self.finishAudiblePlayback(clip: active)
                }
            },
            onCancel: { [weak self] cancelledID in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.playbackToken == expectedToken,
                          self.liveSpeechOffsets[cancelledID] != nil,
                          case .playing = self.state,
                          !self.wasPausedBySystemInterruption else { return }
                    // 仅当并非由我方 pause/stop/interrupt 触发的意外系统取消（如路由突变）时，从当前位置自动继续！
                    self.scheduleAutoContinueAfterRouteChange()
                }
            }
        )
        synth.delegate = proxy
        self.synthesizerDelegateProxy = proxy

        activeBackend = .liveSystemSpeech
        scheduledStartMediaTime = startAt
        currentMediaTime = startAt
        state = .playing(clipID: clipID, mediaTime: startAt, duration: duration)
        notifyAudibleChangedIfNeeded(true)
        startDisplayLink()
        onMediaTimeTick?(clipID, startAt, duration, clip.timingQuality)

        // 起播护盾：极少数系统语音守护进程无响应时，2.5 秒自动无缝切入静音时钟，绝不卡死步骤 1
        armLiveSpeechStartWatchdog(expectedToken: expectedToken, clipID: clipID)
        // 让系统排队衔接中英文，只在最后一段播完后推进教学步骤。
        for utterance in utterances { synth.speak(utterance) }
    }

    /// 收到 `willSpeakRangeOfSpeechString` 实时逐词回调：把计划时间轴锁步到真实正在念出的词，驱动画笔与板书严丝合缝。
    private func handleLiveSpeechWordCallback(
        clip: LessonAudioClip,
        globalStart: Int,
        length: Int,
        expectedToken: UInt64
    ) {
        liveSpeechStartWatchdogTask?.cancel()
        liveSpeechStartWatchdogTask = nil

        let now = CACurrentMediaTime()
        let globalEnd = globalStart + max(1, length)
        let mapped = Self.plannedMediaTimeRange(
            utf16Start: globalStart,
            utf16End: globalEnd,
            in: clip
        )

        // 回调可能在主线程解堵后密集到达。逐个保留锚点，实际画面只在显示帧刷新一次。
        clock.noteWord(start: mapped.start, end: mapped.end, at: now)
        onSpokenCharacterRange?(clip.clipID, NSRange(location: globalStart, length: max(1, length)), mapped.start)

        // 每次推进词标重置超时看门狗，长句绝不误超时
        armLiveSpeechFinishWatchdog(expectedToken: expectedToken, clipID: clip.clipID)
    }

    private func armLiveSpeechStartWatchdog(expectedToken: UInt64, clipID: UUID) {
        liveSpeechStartWatchdogTask?.cancel()
        liveSpeechStartWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2_500))
            guard !Task.isCancelled,
                  let self,
                  self.playbackToken == expectedToken,
                  self.activeBackend == .liveSystemSpeech,
                  !self.clock.started,
                  let clip = self.activeClip,
                  clip.clipID == clipID else { return }
            // 若系统朗读引擎 2.5s 仍未起声，自动平滑切到无声时钟继续画完并推进下一步，绝不卡死
            let resumeAt = self.currentMediaTime
            self.stopCurrentBackendOnly()
            self.startSilentClock(clip: clip, startAt: resumeAt)
        }
    }

    private func armLiveSpeechFinishWatchdog(expectedToken: UInt64, clipID: UUID) {
        liveSpeechFinishWatchdogTask?.cancel()
        let remainingPlanned = max(0.8, (activeClip?.duration ?? 2.0) - currentMediaTime)
        let maxSilenceWait = min(14.0, max(5.5, (remainingPlanned / max(playbackRate, 0.5)) * 1.9 + 3.5))
        liveSpeechFinishWatchdogTask = Task { @MainActor [weak self] in
            let ns = UInt64(maxSilenceWait * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled,
                  let self,
                  self.playbackToken == expectedToken,
                  self.activeBackend == .liveSystemSpeech,
                  case .playing = self.state,
                  let clip = self.activeClip,
                  clip.clipID == clipID else { return }
            self.finishAudiblePlayback(clip: clip)
        }
    }

    // MARK: - 无声板书时钟

    private func startSilentClock(clip: LessonAudioClip, startAt: Double) {
        playbackToken &+= 1
        activeBackend = .silentClock
        clock = LessonPlaybackClock(duration: clip.duration, startAt: startAt)
        clock.start(at: CACurrentMediaTime())
        scheduledStartMediaTime = startAt
        currentMediaTime = startAt
        state = .playing(clipID: clip.clipID, mediaTime: startAt, duration: clip.duration)
        notifyAudibleChangedIfNeeded(false)
        startDisplayLink()
        onMediaTimeTick?(clip.clipID, startAt, clip.duration, .silent)
    }

    // MARK: - 单时钟采样与 60Hz 刷新

    private func sampleCurrentMediaTime() -> Double {
        guard case .playing = state else { return currentMediaTime }
        let source: LessonPlaybackClock.Source
        switch activeBackend {
        case .none: return currentMediaTime
        case .silentClock:
            if let tail = finishingBoard, tail.clipID == activeClip?.clipID {
                source = .finishingBoard(startAt: tail.startAt)
            } else {
                source = .silent
            }
        case .liveSystemSpeech: source = .speech
        case .standaloneAudioPlayer: source = .rendered(audioPlayer?.currentTime)
        case .sharedRealtimePCM:
            let elapsed = sharedRealtimeEngine?.currentManagedPCM16ElapsedSourceSeconds()
            source = .rendered(elapsed.map { scheduledStartMediaTime + $0 })
        }
        return clock.sample(at: CACurrentMediaTime(), source: source, playbackRate: playbackRate)
    }

    private func handleDisplayLinkTick() {
        guard case .playing(let clipID, _, let duration) = state,
              let clip = activeClip,
              clip.clipID == clipID else {
            stopDisplayLink()
            return
        }

        let mediaTime = sampleCurrentMediaTime()
        // 本机朗读会在等待下一个词标时短暂停在同一位置，无需反复排版相同的一帧。
        guard mediaTime != currentMediaTime || mediaTime >= duration else { return }
        currentMediaTime = mediaTime
        state = .playing(clipID: clipID, mediaTime: mediaTime, duration: duration)
        if activeBackend != .liveSystemSpeech && finishingBoard == nil {
            emitCrossedWordMarksIfNeeded(for: clip, at: mediaTime)
        }
        if activeBackend == .silentClock && mediaTime >= duration {
            finishPlaybackNaturally(clip: clip)
            return
        }
        let quality: LessonAudioTimingQuality = (activeBackend == .silentClock) ? .silent : clip.timingQuality
        onMediaTimeTick?(clipID, mediaTime, duration, quality)
    }

    private func emitCrossedWordMarksIfNeeded(for clip: LessonAudioClip, at mediaTime: Double) {
        guard let callback = onSpokenCharacterRange, !clip.wordMarks.isEmpty else { return }
        var nextIdx = lastEmittedWordMarkIndex + 1
        while nextIdx < clip.wordMarks.count && clip.wordMarks[nextIdx].time <= mediaTime + 1e-4 {
            let mark = clip.wordMarks[nextIdx]
            let range = NSRange(location: mark.utf16Start, length: max(1, mark.utf16End - mark.utf16Start))
            lastEmittedWordMarkIndex = nextIdx
            callback(clip.clipID, range, mark.time)
            nextIdx += 1
        }
    }

    private nonisolated static func wordMarkIndexBefore(mediaTime: Double, in marks: [LessonAudioWordMark]) -> Int {
        guard mediaTime > 0.02, !marks.isEmpty else { return -1 }
        var last = -1
        for (idx, m) in marks.enumerated() {
            if m.time < mediaTime - 0.02 {
                last = idx
            } else {
                break
            }
        }
        return last
    }

    /// 音频结束后仅做有界收笔。与普通静音播放、讲解者设置的思考停顿独立。
    private func finishAudiblePlayback(clip: LessonAudioClip) {
        guard onMediaTimeTick != nil, clip.duration - currentMediaTime > 0.12 else {
            finishPlaybackNaturally(clip: clip)
            return
        }
        finishingBoard = (clip.clipID, currentMediaTime)
        clearLiveSpeechWatchdogs()
        liveSpeechOffsets.removeAll()
        audioPlayer?.delegate = nil
        audioPlayer = nil
        audioPlayerDelegateProxy = nil
        startSilentClock(clip: clip, startAt: currentMediaTime)
    }

    private func finishPlaybackNaturally(clip: LessonAudioClip) {
        finishingBoard = nil
        let quality: LessonAudioTimingQuality = activeBackend == .silentClock ? .silent : clip.timingQuality
        playbackToken &+= 1
        routeAutoResumeTask?.cancel()
        routeAutoResumeTask = nil
        stopDisplayLink()
        clearLiveSpeechWatchdogs()
        liveSpeechOffsets.removeAll()
        audioPlayer?.delegate = nil
        audioPlayer = nil
        audioPlayerDelegateProxy = nil
        activeBackend = .none

        currentMediaTime = clip.duration
        pausedMediaTime = clip.duration
        notifyAudibleChangedIfNeeded(false)
        state = .finished(clipID: clip.clipID, duration: clip.duration)
        onMediaTimeTick?(clip.clipID, clip.duration, clip.duration, quality)
        if managesAudioSession && didClaimPlaybackSession && sharedRealtimeEngine?.isRunning != true {
            didClaimPlaybackSession = false
            audioSessionOwner.releasePlayback(by: self)
        }
        onClipCompleted?(clip.clipID, clip.duration)
    }

    private func stopInternal(resetClip: Bool, releaseSession: Bool) {
        playbackToken &+= 1
        routeAutoResumeTask?.cancel()
        routeAutoResumeTask = nil
        stopDisplayLink()
        stopCurrentBackendOnly()
        notifyAudibleChangedIfNeeded(false)
        if resetClip {
            activeClip = nil
            finishingBoard = nil
            currentMediaTime = 0
            pausedMediaTime = 0
            scheduledStartMediaTime = 0
            lastEmittedWordMarkIndex = -1
        }
        if releaseSession && managesAudioSession && didClaimPlaybackSession {
            didClaimPlaybackSession = false
            audioSessionOwner.releasePlayback(by: self)
        }
    }

    private func stopCurrentBackendOnly() {
        clearLiveSpeechWatchdogs()
        liveSpeechOffsets.removeAll()

        if let player = audioPlayer {
            player.delegate = nil
            player.stop()
            audioPlayer = nil
            audioPlayerDelegateProxy = nil
        }

        if activeBackend == .sharedRealtimePCM {
            sharedRealtimeEngine?.flushPlaybackImmediately()
        }

        if let synth = synthesizer, synth.isSpeaking || synth.isPaused {
            synth.delegate = nil
            synth.stopSpeaking(at: .immediate)
            synthesizer = nil
            synthesizerDelegateProxy = nil
        }

        if activeLocalTTSSynthesisCount > 0 {
            localTTSEngine.cancelCurrentSynthesis()
        }

        activeBackend = .none
    }

    private func clearLiveSpeechWatchdogs() {
        liveSpeechStartWatchdogTask?.cancel()
        liveSpeechStartWatchdogTask = nil
        liveSpeechFinishWatchdogTask?.cancel()
        liveSpeechFinishWatchdogTask = nil
    }

    private func startDisplayLink() {
        stopDisplayLink()
        let proxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.displayLinkProxy = proxy
        self.displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
    }

    private func notifyAudibleChangedIfNeeded(_ audible: Bool) {
        if audible {
            if activeBackend != .sharedRealtimePCM {
                sharedRealtimeEngine?.setExternalTTSPlaybackActive(true)
            }
        } else {
            sharedRealtimeEngine?.setExternalTTSPlaybackActive(false)
        }
        guard audible != lastReportedAudible else { return }
        lastReportedAudible = audible
        onPlaybackActivityChanged?(audible)
    }

    // MARK: - 系统事件监听（路由切换自动继续，仅真实来电中断暂停并在允许时恢复）

    private func installSystemObservers() {
        let center = NotificationCenter.default
        memoryWarningObserver = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.purgeInactiveCachedClips()
            }
        }

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return }
                switch type {
                case .began:
                    if case .playing = self.state {
                        self.wasPausedBySystemInterruption = true
                        self.pause()
                        self.onInterrupted?("系统音频中断，讲题播音已暂停。")
                    }
                case .ended:
                    guard self.wasPausedBySystemInterruption else { return }
                    self.wasPausedBySystemInterruption = false
                    let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                    if options.contains(.shouldResume), case .paused = self.state {
                        try? await self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        // 路由变更（蓝牙/耳机/外放/分类切换）：绝不暂停或报错，平滑自动继续当前步播报！
        routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, case .playing = self.state, !self.wasPausedBySystemInterruption else { return }
                let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) ?? .unknown
                switch reason {
                case .oldDeviceUnavailable, .newDeviceAvailable, .override, .categoryChange:
                    self.scheduleAutoContinueAfterRouteChange()
                default:
                    break
                }
            }
        }
    }

    private func scheduleAutoContinueAfterRouteChange() {
        routeAutoResumeTask?.cancel()
        routeAutoResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled,
                  let self,
                  case .playing = self.state,
                  !self.wasPausedBySystemInterruption,
                  let clip = self.activeClip else { return }

            switch self.activeBackend {
            case .standaloneAudioPlayer:
                if let player = self.audioPlayer, !player.isPlaying {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    if !player.play() {
                        try? await self.play(clip: clip, startAt: self.currentMediaTime)
                    }
                }
            case .liveSystemSpeech:
                // AVSpeechSynthesizer 通常在路由变化后自动继续发声；仅当被系统静默中止时从当前位置无缝续读
                if self.clock.started, let synth = self.synthesizer, !synth.isSpeaking && !synth.isPaused {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    try? await self.play(clip: clip, startAt: self.currentMediaTime)
                }
            case .sharedRealtimePCM:
                // 若共享引擎因路由重建清空了待播缓冲，从当前媒体位置无缝续播剩余 PCM16
                if self.sharedRealtimeEngine?.isPlayingRemoteAudio == false {
                    try? await self.play(clip: clip, startAt: self.currentMediaTime)
                }
            case .silentClock, .none:
                break
            }
        }
    }

    // MARK: - 本地预热缓存 LRU 维护

    private func cachedClip(for key: LessonAudioCacheKey) -> LessonAudioClip? {
        guard let clip = clipCache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return clip
    }

    private func storeClipInCache(_ clip: LessonAudioClip) {
        let key = clip.cacheKey
        clipCache[key] = clip
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        trimCacheIfNeeded()
    }

    private func trimCacheIfNeeded() {
        let activeKey = activeClip?.cacheKey
        while clipCache.count > maxCachedClips || totalCachedPCMBytes() > maxCachedPCMBytes {
            guard let victim = cacheOrder.first(where: { $0 != activeKey }) else { break }
            cacheOrder.removeAll { $0 == victim }
            clipCache.removeValue(forKey: victim)
        }
    }

    private func totalCachedPCMBytes() -> Int {
        clipCache.values.reduce(0) { $0 + $1.pcm16Data.count }
    }

    // MARK: - 片段构建（链路 1 云端神经 TTS（仅显式授权）→ 链路 2 默认免费离线 NeuTTS Mini 1 → 链路 3 系统语音回退）

    private func buildClipInternal(
        originalText: String,
        spokenText: String,
        cacheKey: LessonAudioCacheKey,
        preferredVoiceID: String?
    ) async -> LessonAudioClip? {
        guard !spokenText.isEmpty else { return nil }

        let localVoice = localVoiceSettingsProvider()
        let parsedPreferred = NeuralTTSVoiceSelection.parse(preferredVoiceID)

        // 优先链路 1：仅当用户明确开启 allowPaidCloudTTS、未显式锁死本地音色且存在可用云端凭据时调用云端 NeuralTTSClient
        if allowPaidCloudTTS && !parsedPreferred.isExplicitlyLocalNeuTTS && !parsedPreferred.isExplicitlyLocalSystem {
            let (rawCloudVoice, credentials) = await resolveCloudTTSInputs(preferredVoiceID: preferredVoiceID)
            guard !Task.isCancelled else { return nil }
            let planned = NeuralTTSClient.planRoute(
                rawVoiceName: rawCloudVoice,
                allowPaidCloudTTS: true,
                credentials: credentials,
                healthTracker: neuralTTSClient.healthTracker
            )
            if allowPaidCloudTTS && !credentials.isEmpty && planned.contains(where: { $0.provider.isPaidCloudAPI }) {
                if let (pcm16, result) = await neuralTTSClient.synthesizeCloudPCMBufferIfAllowed(
                    text: spokenText,
                    rawVoiceName: rawCloudVoice,
                    allowPaidCloudTTS: true,
                    credentials: credentials
                ), !pcm16.isEmpty {
                    let rate = Double(max(result.sampleRate, 8_000))
                    let frameCount = pcm16.count / MemoryLayout<Int16>.size
                    let duration = max(0.25, Double(frameCount) / rate)
                    let marks = Self.buildEstimatedWordMarks(for: spokenText, targetDuration: duration)
                    return LessonAudioClip(
                        cacheKey: cacheKey,
                        originalText: originalText,
                        spokenText: spokenText,
                        pcm16Data: pcm16,
                        sampleRate: rate,
                        frameCount: frameCount,
                        nativeBytesPerFrame: MemoryLayout<Int16>.size,
                        duration: duration,
                        wordMarks: marks,
                        timingQuality: .phrase,
                        voiceDisplayTitle: result.voiceLabel,
                        usedPaidCloudTTS: true
                    )
                }
            }
        }

        // 优先链路 2（默认免费主链路）：本地离线 NeuTTS Mini 1（24kHz PCM16 + 真实词标精确回映原文 UTF-16 坐标）
        let wantsLocalNeuTTS = !parsedPreferred.isExplicitlyLocalSystem
            && (parsedPreferred.isExplicitlyLocalNeuTTS || localVoice.preferLocalNeuTTS)
        if wantsLocalNeuTTS {
            let neuVoiceID = parsedPreferred.resolvedNeuTTSVoiceID ?? localVoice.preferredNeuTTSVoiceID
            let neuAvailable = await localTTSEngine.isAvailable
            guard !Task.isCancelled else { return nil }

            if neuAvailable {
                let neuNorm = LessonSpeechNormalizer.normalizeForSpeech(originalText, target: .neuTTSChinese)
                let neuSpoken = neuNorm.spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveSpoken = neuSpoken.isEmpty ? spokenText : neuSpoken
                activeLocalTTSSynthesisCount += 1
                defer { activeLocalTTSSynthesisCount = max(0, activeLocalTTSSynthesisCount - 1) }

                do {
                    let synthesized = try await localTTSEngine.synthesizeCompletePCM24k(
                        text: originalText,
                        voiceID: neuVoiceID,
                        language: "zh",
                        speechRate: 1.0
                    )
                    guard !Task.isCancelled else { return nil }
                    if !synthesized.pcm16.isEmpty {
                        let rate = Double(max(synthesized.sampleRate, 8_000))
                        let frameCount = synthesized.pcm16.count / MemoryLayout<Int16>.size
                        let duration = max(0.25, Double(frameCount) / rate)
                        let mappedMarks = Self.mapLocalTTSWordMarks(
                            synthesized.wordMarks,
                            originalText: originalText,
                            duration: duration
                        )
                        let hasTrueMarks = !mappedMarks.isEmpty
                        let finalMarks = hasTrueMarks
                            ? mappedMarks
                            : Self.buildEstimatedWordMarks(for: originalText, targetDuration: duration)
                        let presetTitle = LocalTTSVoicePreset.preset(id: neuVoiceID)?.title ?? "NeuTTS Mini 1 中文人声"
                        return LessonAudioClip(
                            cacheKey: cacheKey,
                            originalText: originalText,
                            spokenText: effectiveSpoken,
                            pcm16Data: synthesized.pcm16,
                            sampleRate: rate,
                            frameCount: frameCount,
                            nativeBytesPerFrame: MemoryLayout<Int16>.size,
                            duration: duration,
                            wordMarks: finalMarks,
                            timingQuality: hasTrueMarks ? .marked : .phrase,
                            voiceDisplayTitle: presetTitle,
                            usedPaidCloudTTS: false,
                            usedLocalNeuTTS: true,
                            wordMarksUseOriginalTextCoordinates: true
                        )
                    }
                } catch is CancellationError {
                    return nil
                } catch let voiceError as LocalVoiceError where voiceError == .cancelled {
                    return nil
                } catch {
                    if !localVoice.fallbackToSystemVoiceWhenModelMissing {
                        return Self.makeSilentClip(
                            originalText: originalText,
                            spokenText: effectiveSpoken,
                            cacheKey: cacheKey,
                            downloadNotice: "NeuTTS 本地合成失败：\(error.localizedDescription)"
                        )
                    }
                }
            } else if parsedPreferred.isExplicitlyLocalNeuTTS || !localVoice.fallbackToSystemVoiceWhenModelMissing {
                return Self.makeSilentClip(
                    originalText: originalText,
                    spokenText: spokenText,
                    cacheKey: cacheKey,
                    downloadNotice: "尚未下载 NeuTTS Mini 1 核心语音包（78.5 MB），请前往「设置 → 离线语音」下载。"
                )
            }
        }

        // 优先链路 3：系统人声回退（仅当 NeuTTS 未安装且开启缺失自动回退，或用户显式指定系统音色时触发）
        let resolvedVoice = await localVoiceDescriptor(for: cacheKey.voiceIdentifier)
        let estimatedDuration = Self.estimateSpeechDuration(spokenText)
        let marks = Self.buildEstimatedWordMarks(for: spokenText, targetDuration: estimatedDuration)
        return LessonAudioClip(
            cacheKey: cacheKey,
            originalText: originalText,
            spokenText: spokenText,
            pcm16Data: Data(),
            sampleRate: 24_000,
            frameCount: 0,
            nativeBytesPerFrame: MemoryLayout<Int16>.size,
            duration: estimatedDuration,
            wordMarks: marks,
            timingQuality: .phrase,
            voiceDisplayTitle: resolvedVoice?.displayTitle ?? "系统中文人声",
            usedPaidCloudTTS: false,
            usedLocalNeuTTS: false,
            wordMarksUseOriginalTextCoordinates: false
        )
    }

    /// 将本地 NeuTTS Mini 1 输出的 `LocalTTSWordMark` 校验、钳位并转为单调递增的 `LessonAudioWordMark`（位于 `originalText` UTF-16 坐标）。
    nonisolated static func mapLocalTTSWordMarks(
        _ marks: [LocalTTSWordMark],
        originalText: String,
        duration: Double
    ) -> [LessonAudioWordMark] {
        let totalUTF16 = (originalText as NSString).length
        guard !marks.isEmpty, totalUTF16 > 0, duration.isFinite, duration > 0 else {
            return []
        }

        let sorted = marks.sorted { lhs, rhs in
            if lhs.utf16Location != rhs.utf16Location {
                return lhs.utf16Location < rhs.utf16Location
            }
            return lhs.startSeconds < rhs.startSeconds
        }

        var result: [LessonAudioWordMark] = []
        result.reserveCapacity(sorted.count)
        var lastTime = -1.0
        var lastStartOffset = -1

        for mark in sorted {
            let startOffset = min(max(0, mark.utf16Location), totalUTF16)
            let rawEnd = min(max(startOffset, mark.utf16End), totalUTF16)
            let endOffset = rawEnd > startOffset ? rawEnd : min(totalUTF16, startOffset + 1)
            guard endOffset > startOffset, startOffset >= lastStartOffset else { continue }

            let startSec = min(max(0, mark.startSeconds), duration)
            guard startSec >= lastTime else { continue }
            let untilSec = mark.endSeconds.map { min(duration, max(startSec, $0)) }

            if let prev = result.last, prev.utf16Start == startOffset, abs(prev.time - startSec) < 0.005 {
                let mergedEnd = max(prev.utf16End, endOffset)
                let mergedUntil = max(prev.until ?? prev.time, untilSec ?? startSec)
                result[result.count - 1] = LessonAudioWordMark(
                    utf16Start: prev.utf16Start,
                    utf16End: mergedEnd,
                    time: prev.time,
                    until: mergedUntil
                )
            } else {
                result.append(
                    LessonAudioWordMark(
                        utf16Start: startOffset,
                        utf16End: endOffset,
                        time: startSec,
                        until: untilSec
                    )
                )
                lastTime = startSec
                lastStartOffset = startOffset
            }
        }
        return result
    }

    private func resolveCloudTTSInputs(preferredVoiceID: String?) async -> (rawVoiceName: String?, credentials: [NeuralTTSCredential]) {
        if let custom = cloudTTSCredentialsProvider {
            return custom()
        }
        let store = UnifiedAIServiceStore.shared
        let rawVoice: String?
        if let pref = preferredVoiceID?.trimmingCharacters(in: .whitespacesAndNewlines), !pref.isEmpty {
            rawVoice = pref
        } else {
            rawVoice = store.bindings.realtimeVoice.voiceName
        }
        let credentials = await RealtimeTransportFactory.resolveLessonCloudTTSCredentials(from: store)
        return (rawVoice, credentials)
    }

    // MARK: - 实时逐词映射、词标转换与纯函数工具（100% 保留 extractWordMarks 单测接口）

    struct RawWordMarker: Sendable {
        let utf16Start: Int
        let utf16End: Int
        let byteSampleOffset: Int
    }

    /// 将离线 PCM 原始 `.word` 词标换算为单调递增、去重、带有效发声终点的 `LessonAudioWordMark`。
    /// 严格按 `nativeBytesPerFrame`（原始回调缓冲 `mBytesPerFrame`）除以偏移得帧号，绝不用 Int16 的 2 字节宽度反推。
    nonisolated static func extractWordMarks(
        for spokenText: String,
        rawMarkers: [RawWordMarker],
        nativeBytesPerFrame: Int,
        sampleRate: Double,
        pcm16Data: Data
    ) -> [LessonAudioWordMark] {
        guard !rawMarkers.isEmpty,
              nativeBytesPerFrame > 0,
              sampleRate >= 8_000,
              pcm16Data.count >= 2 else {
            return []
        }

        let totalFrames = pcm16Data.count / MemoryLayout<Int16>.size
        guard totalFrames > 0 else { return [] }

        let nsText = spokenText as NSString
        let utf16Length = nsText.length
        guard utf16Length > 0 else { return [] }

        let edgeTrimChars = CharacterSet(charactersIn: " \t\r\n\u{3000}，。、；：！？,.!?;:…“”‘’「」『』﹐")

        let sorted = rawMarkers.sorted { lhs, rhs in
            if lhs.byteSampleOffset != rhs.byteSampleOffset {
                return lhs.byteSampleOffset < rhs.byteSampleOffset
            }
            return lhs.utf16Start < rhs.utf16Start
        }

        var spans: [(start: Int, end: Int, frame: Int)] = []
        spans.reserveCapacity(sorted.count)

        for marker in sorted {
            guard marker.byteSampleOffset >= 0,
                  marker.byteSampleOffset % nativeBytesPerFrame == 0 else {
                continue
            }
            let frame = marker.byteSampleOffset / nativeBytesPerFrame
            guard frame >= 0 && frame < totalFrames else { continue }
            guard marker.utf16Start >= 0,
                  marker.utf16Start < marker.utf16End,
                  marker.utf16End <= utf16Length else {
                continue
            }

            var start = marker.utf16Start
            var end = marker.utf16End
            while start < end {
                let unit = nsText.character(at: start)
                if let scalar = UnicodeScalar(unit), edgeTrimChars.contains(scalar) {
                    start += 1
                } else {
                    break
                }
            }
            while end > start {
                let unit = nsText.character(at: end - 1)
                if let scalar = UnicodeScalar(unit), edgeTrimChars.contains(scalar) {
                    end -= 1
                } else {
                    break
                }
            }
            guard start < end else { continue }

            if let last = spans.last {
                if start < last.end {
                    continue
                }
                if frame < last.frame {
                    continue
                }
                if frame == last.frame {
                    spans[spans.count - 1] = (last.start, end, last.frame)
                    continue
                }
            }
            spans.append((start, end, frame))
        }

        guard !spans.isEmpty else { return [] }

        return pcm16Data.withUnsafeBytes { rawBuffer -> [LessonAudioWordMark] in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            var result: [LessonAudioWordMark] = []
            result.reserveCapacity(spans.count)

            for idx in spans.indices {
                let span = spans[idx]
                let limitFrame = (idx + 1 < spans.count) ? spans[idx + 1].frame : totalFrames
                let audibleEndFrame = findAudibleWordEndFrame(
                    samples: samples,
                    startFrame: span.frame,
                    limitFrame: limitFrame,
                    sampleRate: sampleRate
                )
                let startSec = Double(span.frame) / sampleRate
                let untilSec = max(startSec, Double(audibleEndFrame) / sampleRate)
                result.append(LessonAudioWordMark(
                    utf16Start: span.start,
                    utf16End: span.end,
                    time: startSec,
                    until: untilSec
                ))
            }
            return result
        }
    }

    private nonisolated static func findAudibleWordEndFrame(
        samples: UnsafeBufferPointer<Int16>,
        startFrame: Int,
        limitFrame: Int,
        sampleRate: Double
    ) -> Int {
        let clampedLimit = min(samples.count, limitFrame)
        guard clampedLimit > startFrame else { return startFrame }
        let hop = max(1, Int((sampleRate * 0.005).rounded()))
        let minQuietFrames = Int((sampleRate * 0.065).rounded())
        let boundaryProbeFrames = Int((sampleRate * 0.045).rounded())
        let quietAmplitudeThreshold: Int16 = 72

        var quietFrames = 0
        var cursor = clampedLimit
        while cursor > startFrame {
            let blockStart = max(startFrame, cursor - hop)
            var maxAbs: Int32 = 0
            for i in blockStart..<cursor {
                let v = abs(Int32(samples[i]))
                if v > maxAbs { maxAbs = v }
            }
            if maxAbs <= Int32(quietAmplitudeThreshold) {
                quietFrames += (cursor - blockStart)
            } else {
                if quietFrames >= minQuietFrames {
                    return min(clampedLimit, cursor + hop)
                }
                if clampedLimit - cursor > boundaryProbeFrames {
                    break
                }
                quietFrames = 0
            }
            cursor = blockStart
        }
        return clampedLimit
    }

    /// 为本机直出朗读或云端整段 PCM 构建按音节/标点停顿加权的参考词标，
    /// 播放时由 `AVSpeechSynthesizerDelegate.willSpeakRangeOfSpeechString` 实时逐词锁步校准。
    nonisolated static func buildEstimatedWordMarks(
        for spokenText: String,
        targetDuration: Double
    ) -> [LessonAudioWordMark] {
        guard !spokenText.isEmpty, targetDuration > 0 else { return [] }

        struct TokenSpan {
            let start: Int
            let end: Int
            let weight: Double
            let trailingPauseWeight: Double
        }

        var tokens: [TokenSpan] = []
        var utf16Cursor = 0
        let chars = Array(spokenText)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            let chLen = String(ch).utf16.count
            if ch.isWhitespace {
                utf16Cursor += chLen
                i += 1
                continue
            }
            if isPausePunctuation(ch) {
                if let lastIdx = tokens.indices.last {
                    let extra = isSentenceEndPunctuation(ch) ? 1.35 : 0.75
                    let prev = tokens[lastIdx]
                    tokens[lastIdx] = TokenSpan(
                        start: prev.start,
                        end: prev.end,
                        weight: prev.weight,
                        trailingPauseWeight: prev.trailingPauseWeight + extra
                    )
                }
                utf16Cursor += chLen
                i += 1
                continue
            }

            // 连续 ASCII 字母/数字归为一个发声单元（如 "90" / "AB"），中文按单字建精确索引以利逐字锁步
            let startOffset = utf16Cursor
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                var endOffset = utf16Cursor + chLen
                var j = i + 1
                while j < chars.count && chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber) {
                    endOffset += String(chars[j]).utf16.count
                    j += 1
                }
                let runCount = j - i
                tokens.append(TokenSpan(
                    start: startOffset,
                    end: endOffset,
                    weight: Double(runCount) * 0.85,
                    trailingPauseWeight: 0
                ))
                utf16Cursor = endOffset
                i = j
            } else {
                let endOffset = utf16Cursor + chLen
                tokens.append(TokenSpan(
                    start: startOffset,
                    end: endOffset,
                    weight: 1.0,
                    trailingPauseWeight: 0
                ))
                utf16Cursor = endOffset
                i += 1
            }
        }

        let totalWeight = tokens.reduce(0.0) { $0 + $1.weight + $1.trailingPauseWeight }
        guard totalWeight > 0 else { return [] }

        var acc = 0.0
        var marks: [LessonAudioWordMark] = []
        marks.reserveCapacity(tokens.count)
        for token in tokens {
            let tStart = (acc / totalWeight) * targetDuration
            let tAudibleEnd = ((acc + token.weight) / totalWeight) * targetDuration
            marks.append(LessonAudioWordMark(
                utf16Start: token.start,
                utf16End: token.end,
                time: tStart,
                until: max(tStart, min(targetDuration, tAudibleEnd))
            ))
            acc += token.weight + token.trailingPauseWeight
        }
        return marks
    }

    private nonisolated static func plannedMediaTimeRange(
        utf16Start: Int,
        utf16End: Int,
        in clip: LessonAudioClip
    ) -> (start: Double, end: Double) {
        let totalUTF16 = max(1, (clip.spokenText as NSString).length)
        if !clip.wordMarks.isEmpty {
            let first = clip.wordMarks.first(where: { $0.utf16End > utf16Start }) ?? clip.wordMarks.last!
            let last = clip.wordMarks.last(where: { $0.utf16Start < utf16End }) ?? first
            let startSec = first.time
            let endSec = last.until ?? (last.time + 0.16)
            return (startSec, max(startSec + 0.06, min(clip.duration, endSec)))
        }
        let s = (Double(min(totalUTF16, max(0, utf16Start))) / Double(totalUTF16)) * clip.duration
        let e = (Double(min(totalUTF16, max(utf16Start + 1, utf16End))) / Double(totalUTF16)) * clip.duration
        return (s, max(s + 0.06, min(clip.duration, e)))
    }

    private nonisolated static func utf16Offset(forMediaTime mediaTime: Double, in clip: LessonAudioClip) -> Int {
        guard mediaTime > 0.02, clip.duration > 0 else { return 0 }
        let ns = clip.spokenText as NSString
        let total = ns.length
        guard total > 0 else { return 0 }

        var rawOffset: Int
        if let mark = clip.wordMarks.first(where: { $0.time >= mediaTime - 0.02 }) {
            rawOffset = mark.utf16Start
        } else {
            let ratio = min(1.0, max(0.0, mediaTime / clip.duration))
            rawOffset = Int((ratio * Double(total)).rounded(.down))
        }
        rawOffset = min(total, max(0, rawOffset))
        guard rawOffset < total else { return total }
        // 对齐到完整字符边界，绝不切开 UTF-16 代理对
        let composed = ns.rangeOfComposedCharacterSequence(at: rawOffset)
        return composed.location
    }

    private nonisolated static func utteranceRate(baseProsodyRate: Float, playbackRate: Double) -> Float {
        let norm = AITeachingRoleBinding.normalizedSpeechRate(playbackRate)
        let delta: Float
        if norm <= 0.85 {
            delta = -0.065
        } else if norm >= 1.45 {
            delta = 0.105
        } else if norm >= 1.20 {
            delta = 0.055
        } else {
            delta = 0.0
        }
        return min(
            AVSpeechUtteranceMaximumSpeechRate,
            max(AVSpeechUtteranceMinimumSpeechRate, baseProsodyRate + delta)
        )
    }

    private nonisolated static func isSentenceEndPunctuation(_ ch: Character) -> Bool {
        "。！？!?;；\n".contains(ch)
    }

    private nonisolated static func isPausePunctuation(_ ch: Character) -> Bool {
        "，。、；：！？,.!?;:…\n".contains(ch)
    }

    private nonisolated static func prepareSpokenText(originalText: String, explicitSpokenText: String?) -> String {
        let raw: String
        if let explicitSpokenText {
            raw = explicitSpokenText
        } else {
            let improved = NeuTTSMathSpeechNormalizer.normalizeForSystemVoice(originalText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            raw = improved.isEmpty ? SpokenMathTextNormalizer.normalizeForSpeech(originalText) : improved
        }
        let scalars = raw.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return " "
            }
            return Character(scalar)
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? originalText.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    private static func resolveCacheVoiceIdentifier(
        preferredVoiceID: String?,
        allowPaidCloudTTS: Bool,
        localVoice: LocalVoiceSettingsBinding,
        isNeuTTSInstalled: Bool
    ) -> String {
        let trimmed = preferredVoiceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsed = NeuralTTSVoiceSelection.parse(trimmed)
        if allowPaidCloudTTS && !parsed.isExplicitlyLocalNeuTTS && !parsed.isExplicitlyLocalSystem {
            let fallbackVoice = UnifiedAIServiceStore.shared.bindings.realtimeVoice.voiceName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let voice = trimmed.isEmpty
                ? ((fallbackVoice?.isEmpty == false ? fallbackVoice! : "auto"))
                : trimmed
            return "cloud-or-local:\(voice)"
        }
        if !parsed.isExplicitlyLocalSystem && (parsed.isExplicitlyLocalNeuTTS || localVoice.preferLocalNeuTTS) {
            let neuID = parsed.resolvedNeuTTSVoiceID ?? localVoice.preferredNeuTTSVoiceID
            if isNeuTTSInstalled {
                return neuID
            }
            return localVoice.fallbackToSystemVoiceWhenModelMissing
                ? (trimmed.isEmpty ? "system:auto" : "missing-neutts-fallback:\(trimmed)")
                : "missing-neutts-strict:\(neuID)"
        }
        return trimmed.isEmpty ? "system:auto" : trimmed
    }

    /// 枚举和排序系统音色在冷启动时较慢。预热、准备、起播共享一次后台查询，静音片段跳过查询。
    private func localVoiceDescriptor(for key: String) async -> LocalSpeechVoiceDescriptor? {
        if let cached = localVoiceSelection, cached.key == key { return await cached.task.value }
        var trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["cloud-or-local:", "missing-neutts-fallback:", "missing-neutts-strict:"] {
            if trimmed.hasPrefix(prefix) {
                trimmed = String(trimmed.dropFirst(prefix.count))
                break
            }
        }
        let query: String?
        if !trimmed.isEmpty {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("system") || lower.hasPrefix("com.apple.") {
                query = trimmed
            } else if lower.hasPrefix("neutts:") || lower.hasPrefix("gemini:") || lower.hasPrefix("openai:") || lower.hasPrefix("deepseek:") || lower == "auto" {
                query = nil
            } else {
                query = "system-id:\(trimmed)"
            }
        } else {
            query = nil
        }
        let task = Task.detached(priority: .userInitiated) {
            LocalChineseVoiceSelector.resolveSystemVoice(for: query).descriptor
        }
        localVoiceSelection = (key, task)
        return await task.value
    }

    private nonisolated static func estimateSpeechDuration(_ text: String) -> Double {
        var weight = 0.0
        for ch in text {
            if ch.isWhitespace { continue }
            if isSentenceEndPunctuation(ch) {
                weight += 1.35
            } else if isPausePunctuation(ch) {
                weight += 0.75
            } else if ch.isASCII {
                weight += 0.72
            } else {
                weight += 1.0
            }
        }
        return max(0.85, weight * 0.21 + 0.25)
    }

    private nonisolated static func makeSilentClip(
        originalText: String,
        spokenText: String,
        cacheKey: LessonAudioCacheKey,
        downloadNotice: String? = nil
    ) -> LessonAudioClip {
        LessonAudioClip(
            cacheKey: cacheKey,
            originalText: originalText,
            spokenText: spokenText,
            pcm16Data: Data(),
            sampleRate: 24_000,
            frameCount: 0,
            nativeBytesPerFrame: 2,
            duration: estimateSpeechDuration(spokenText),
            wordMarks: [],
            timingQuality: .silent,
            voiceDisplayTitle: downloadNotice == nil ? "无声板书时钟" : "未下载 NeuTTS（静音时钟）",
            usedPaidCloudTTS: false,
            usedLocalNeuTTS: false,
            wordMarksUseOriginalTextCoordinates: false,
            requiresLocalModelDownloadNotice: downloadNotice
        )
    }
}
