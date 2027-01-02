import AVFoundation
import Foundation
import InkBridgeKit
import Speech
import UIKit

// MARK: - 讲题连续语音配置、状态与提交记录

/// 讲题连续语音会话运行参数（由 `AITeachingRoleBinding` 映射注入）。
public struct LessonVoiceSessionOptions: Equatable, Sendable {
    /// 仅使用端侧离线识别：开启后严格校验 `supportsOnDeviceRecognition`，不可用则报错回退键盘，绝不暗走云端。
    public var onDeviceSpeechRecognitionOnly: Bool
    /// 连续对话静音断句秒数（范围 `0.4...2.5`，默认 `0.8`）。
    public var silenceCommitSeconds: Double
    /// 播音期间免按键语音插话总开关。
    public var handsFreeBargeInEnabled: Bool
    /// 免按键插话灵敏度（范围 `0.1...1.0`，默认 `0.55`）。
    public var bargeInSensitivity: Double
    /// 首选语音识别语言区域（默认 `zh-CN`）。
    public var localeIdentifier: String

    public init(
        onDeviceSpeechRecognitionOnly: Bool = false,
        silenceCommitSeconds: Double = AITeachingRoleBinding.defaultSilenceCommitSeconds,
        handsFreeBargeInEnabled: Bool = true,
        bargeInSensitivity: Double = AITeachingRoleBinding.defaultBargeInSensitivity,
        localeIdentifier: String = "zh-CN"
    ) {
        self.onDeviceSpeechRecognitionOnly = onDeviceSpeechRecognitionOnly
        self.silenceCommitSeconds = AITeachingRoleBinding.clampSilenceCommitSeconds(silenceCommitSeconds)
        self.handsFreeBargeInEnabled = handsFreeBargeInEnabled
        self.bargeInSensitivity = AITeachingRoleBinding.clampBargeInSensitivity(bargeInSensitivity)
        self.localeIdentifier = localeIdentifier
    }

    public init(binding: AITeachingRoleBinding, localeIdentifier: String = "zh-CN") {
        self.init(
            onDeviceSpeechRecognitionOnly: binding.onDeviceSpeechRecognitionOnly,
            silenceCommitSeconds: binding.silenceCommitSeconds,
            handsFreeBargeInEnabled: binding.handsFreeBargeInEnabled,
            bargeInSensitivity: binding.bargeInSensitivity,
            localeIdentifier: localeIdentifier
        )
    }
}

/// 讲题语音通道当前阶段。
public enum LessonVoiceSessionPhase: Equatable, Sendable {
    case idle
    case playbackOnly
    case requestingPermission
    case listening
    case userSpeaking
    case transcribing
    case pausedBySystem(String)
    case error(String)
}

/// 单次已提交的学生语音发言（以唯一 `utteranceID` 去重，绝不按相同文本吞掉学生有意重复的下一轮提问）。
public struct LessonVoiceUtterance: Equatable, Sendable {
    public let utteranceID: UUID
    public let text: String
    public let wasManualCommit: Bool
    public let wasBargeIn: Bool
    public let usedOnDeviceRecognition: Bool

    public init(
        utteranceID: UUID = UUID(),
        text: String,
        wasManualCommit: Bool,
        wasBargeIn: Bool,
        usedOnDeviceRecognition: Bool
    ) {
        self.utteranceID = utteranceID
        self.text = text
        self.wasManualCommit = wasManualCommit
        self.wasBargeIn = wasBargeIn
        self.usedOnDeviceRecognition = usedOnDeviceRecognition
    }
}

// MARK: - 数学/字母感知静音断句策略

/// 根据当前讲题实时转写片段决定实际静音断句时长：
/// - 念单个字母（如「A」「角 A」「线段 A B」）或未闭合公式/连词时适度延长，防止把「A…B」拆成两轮。
enum LessonVoiceEndpointPolicy {
    static let teachingContextualStrings: [String] = {
        let geometryTerms = [
            "连接", "连线", "辅助线", "中点", "垂足", "垂线", "平行线", "交点", "角平分线",
            "等腰三角形", "直角三角形", "全等", "相似", "三角形", "四边形", "圆心", "半径", "直径", "圆周角",
            "邻补角", "对顶角", "同位角", "内错角", "同旁内角", "九十度", "公共边", "对应边", "对应角",
            "为什么", "继续原题", "上一板", "重讲这一步", "换一种证明", "只给提示",
            "A", "B", "C", "D", "E", "F", "G", "H", "I", "O", "P", "Q", "R", "S", "M", "N"
        ]
        return Array(Set(geometryTerms + RealtimeSpeechEndpointPolicy.classroomContextualStrings))
    }()

    private static let trailingMathConnectors: [String] = [
        "角", "线段", "直线", "射线", "三角形", "四边形", "圆", "弧",
        "连接", "连", "从", "到", "和", "与", "跟", "比",
        "等于", "加", "减", "乘", "除以", "分之", "的平方", "的立方", "次方",
        "因为", "所以", "如果", "那么", "为什么", "怎么"
    ]

    /// 计算最终静音等待秒数（在基础 `silenceCommitSeconds` 之上，对单字母/公式片段适度延长）。
    static func effectiveSilenceSeconds(
        baseSeconds: Double,
        partialText: String,
        afterVADEnd: Bool
    ) -> Double {
        let clampedBase = AITeachingRoleBinding.clampSilenceCommitSeconds(baseSeconds)
        let trimmed = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return clampedBase }

        let core = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: "，,、；;：:… 。！？!?"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let needsMathExtension = isLikelyMidLetterOrFormula(core)
            || RealtimeSpeechEndpointPolicy.isLikelyIncompletePrefix(core)

        if needsMathExtension {
            // 念单个字母或公式时适度延长（默认 0.8s → 约 1.35s），防止「连接 A…B」误切
            let extended = min(2.8, clampedBase + 0.55)
            return afterVADEnd ? max(0.75, extended * 0.80) : extended
        }

        // 若声学 VAD 已确认过句末静音，缩短剩余等待以提升跟手度
        if afterVADEnd {
            return max(0.30, clampedBase * 0.45)
        }
        return clampedBase
    }

    /// 判断转写是否停在单个几何字母、短字母串或未闭合数学表达式上。
    static func isLikelyMidLetterOrFormula(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }

        // 1. 单个或两个孤立字母（如 "A"、"AB"、"A B"、"∠A"）
        let compact = text.replacingOccurrences(of: " ", with: "")
        if compact.count <= 2 && compact.allSatisfy({ $0.isASCII && $0.isLetter }) {
            return true
        }
        // 2. 末尾紧跟单个大写字母（如 "连接 A"、"角 A B"、"点 P"）
        if let last = compact.last, last.isASCII && last.isUppercase {
            let hasCompleteQuestion = compact.contains("吗") || compact.contains("呢") || compact.contains("多少") || compact.contains("相等")
            if !hasCompleteQuestion && compact.count <= 8 {
                return true
            }
        }
        // 3. 末尾停在数学连接词或几何前缀
        if trailingMathConnectors.contains(where: { compact.hasSuffix($0) }) {
            return true
        }
        // 4. 末尾停在运算符
        if let last = compact.last, "=+-×÷*/^<>≤≥∠△".contains(last) {
            return true
        }
        return false
    }
}

// MARK: - iPad 原生讲题语音会话适配器（直接复用墨页内置 RealtimeAudioEngine）

/// iPad 原生 AI 讲题连续收音、打断与音频会话适配器：
/// - **完全复用墨页内置 `RealtimeAudioEngine`**（`useFallbackSpeechRecognition: true` 走全带宽 `.playAndRecord + .default`
///   多声道自适应下混与端侧/混合 `SFSpeechRecognizer`，绝不另起第二个竞争 `AVAudioEngine`、绝不对 iPad Pro M4 强开 VPIO）；
/// - 暴露 `sharedRealtimeEngine` 供 `LessonAudioPlaybackEngine` 共享同一条 `AVAudioSession`、PCM16 播音通路与播音防自听门控；
/// - 音频路由切换（`.categoryChange` / `.override` / `.newDeviceAvailable` / `.oldDeviceUnavailable`）全部由内置引擎平滑自动继续，
///   绝不再弹出「音频路由已切换…请手动继续」红条或杀停对话；
/// - 仅在真实系统来电中断（`.began`）或进入后台时暂停，来电结束且系统允许 `.shouldResume` 时自动恢复继续，回到前台不擅自重开麦。
@MainActor
final class LessonVoiceSessionAdapter: NSObject, AudioSessionUser {

    enum VoiceAdapterError: Error, LocalizedError, Sendable {
        case microphonePermissionDenied
        case speechPermissionDenied
        case speechRecognizerUnavailable
        case onDeviceRecognitionUnavailable
        case localASRModelNotInstalled
        case audioSessionBusy
        case hardwareFormatUnavailable
        case engineStartFailed(String)

        var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return "未开启麦克风权限，请在「系统设置 → 墨页」允许访问麦克风，或改用文字提问。"
            case .speechPermissionDenied:
                return "未开启语音识别权限，请在「系统设置 → 墨页」允许语音识别，或改用文字提问。"
            case .speechRecognizerUnavailable:
                return "当前系统语音识别暂不可用，请检查听写设置，或直接使用文字提问。"
            case .onDeviceRecognitionUnavailable:
                return "当前设备不支持或尚未下载本机中文离线语音识别模型（已开启「仅端侧语音识别」），请前往「设置 → 离线语音」下载 SenseVoice-Small 模型，或使用键盘输入。"
            case .localASRModelNotInstalled:
                return "尚未下载本地抗口音语音识别模型（SenseVoice-Small，约 228 MB），请前往「设置 → 离线语音」下载，或开启缺失自动回退开关 / 改用文字提问。"
            case .audioSessionBusy:
                return "当前有其他笔记正在录音，请先停止录音再开启讲题语音。"
            case .hardwareFormatUnavailable:
                return "麦克风硬件音频格式不可用，请检查外接音频设备。"
            case .engineStartFailed(let detail):
                return "讲题语音引擎启动失败：\(detail)"
            }
        }
    }

    // MARK: 共享内置音频引擎

    /// 供 `LessonAudioPlaybackEngine` 共享同一条 `AVAudioSession`、PCM16 播放通道与防自听门控的唯一内置语音引擎。
    let sharedRealtimeEngine: RealtimeAudioEngine

    // MARK: 公开只读状态

    private(set) var phase: LessonVoiceSessionPhase = .idle {
        didSet {
            if phase != oldValue {
                onPhaseChanged?(phase)
            }
        }
    }
    private(set) var options = LessonVoiceSessionOptions()
    private(set) var isListeningActive = false
    private(set) var isMuted = false
    private(set) var micLevel: Double = 0
    /// 内置非 VPIO 模式下恒为 `false`（声学 VAD 护盾仍支持免按键插话）。
    private(set) var isHardwareEchoCancellationActive = false
    /// 当用户关闭免按键插话时置 `true`，提示 UI 显示「点按追问」。
    private(set) var requiresTapToInterrupt = false
    /// 当前识别任务是否运行于本机端侧离线模式（含 SenseVoice-Small 与 Apple 端侧听写）。
    private(set) var isUsingOnDeviceRecognition = false
    /// 当前识别任务是否正运行于本地 SenseVoice-Small + Silero VAD 抗口音引擎。
    var isUsingLocalSenseVoiceASR: Bool { sharedRealtimeEngine.isUsingLocalSenseVoiceASR }

    /// 实时更新当前题目/画布的几何点名与数学术语提示词，供 SenseVoice 数学后处理器动态纠偏。
    func updateContextHints(_ hints: [String]) {
        sharedRealtimeEngine.localASRContextHints = hints
    }

    // MARK: 公开回调（100% 向后兼容既有调用方）

    var onPhaseChanged: ((LessonVoiceSessionPhase) -> Void)?
    var onMicLevelChanged: ((Double) -> Void)?
    var onCapabilitiesChanged: ((_ hasHardwareAEC: Bool, _ requiresTapToInterrupt: Bool) -> Void)?
    var onPartialTranscript: ((String) -> Void)?
    var onFinalUtterance: ((LessonVoiceUtterance) -> Void)?
    /// 播音期检测到免按键插话（或调用 `tapToInterruptAndListen`），携带已捕获的预卷文本（可能为 `nil`）。
    var onBargeInDetected: ((_ preRollText: String?) -> Void)?
    /// 真实系统来电中断或应用退至后台时暂停通知；路由切换自动继续绝不触发此回调。
    var onSessionPausedBySystem: ((_ reason: String) -> Void)?
    /// 另一窗口开始录音触发 `giveWayToRecording`，必须同时冻结播音与收音，保留文字操作。
    var onGiveWayToRecording: ((_ reason: String) -> Void)?
    /// 路由切换或系统中断后已无感自动继续的轻量提示回调（可选，不影响会话运行）。
    var onRouteAutoRecovered: ((_ notice: String) -> Void)?
    var onError: ((String) -> Void)?

    // MARK: 内部状态

    private var latestPartialText: String = ""
    private var pendingUtteranceWasBargeIn = false
    private var isManualCommitInProgress = false
    private var committedUtteranceIDs: Set<UUID> = []

    // 老师播音状态同步（供防自听门控与残余回声轻量过滤）
    private var isTeacherSpeaking = false
    private var teacherPlaybackEndedAt: CFTimeInterval?
    private var currentTeacherSpokenText: String = ""
    private var hadConfirmedNearFieldSpeechSincePlayback = false

    // 纯听讲模式所有权标记（仅在未开麦时使用）
    private var holdsPlaybackClaim = false

    private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?

    init(realtimeEngine: RealtimeAudioEngine = RealtimeAudioEngine()) {
        self.sharedRealtimeEngine = realtimeEngine
        super.init()
        self.sharedRealtimeEngine.deferBargeInUntilTranscriptDispatched = true
        wireSharedRealtimeEngineCallbacks()
        installBackgroundObserver()
    }

    deinit {
        if let token = backgroundObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - 权限检查（严格 nonisolated，绝不触发 Swift 6 后台队列 MainActor 断言）

    nonisolated static func requestMicrophonePermission() async -> Bool {
        await RealtimeAudioEngine.requestMicrophonePermission()
    }

    nonisolated static func requestSpeechRecognitionPermission() async -> Bool {
        await RealtimeAudioEngine.requestSpeechRecognitionPermission()
    }

    // MARK: - 纯听讲模式（绝不请求麦克风授权）

    /// 纯听讲场景经由 `AudioSessionOwner.shared` 申请播放所有权（不打开麦克风）。
    func beginPlaybackOnlySession() async throws -> Bool {
        if sharedRealtimeEngine.isRunning || isListeningActive {
            return true
        }
        let claimed = try await AudioSessionOwner.shared.claimPlayback(for: self)
        if claimed {
            holdsPlaybackClaim = true
            phase = .playbackOnly
        }
        return claimed
    }

    func endPlaybackOnlySession() {
        if holdsPlaybackClaim {
            holdsPlaybackClaim = false
            AudioSessionOwner.shared.releasePlayback(by: self)
        }
        if !isListeningActive {
            phase = .idle
        }
    }

    // MARK: - 连续语音收音启动 / 停止 / 实时配置更新

    func updateOptions(_ newOptions: LessonVoiceSessionOptions) {
        let onDeviceChanged = newOptions.onDeviceSpeechRecognitionOnly != options.onDeviceSpeechRecognitionOnly
        let localeChanged = newOptions.localeIdentifier != options.localeIdentifier
        options = newOptions

        sharedRealtimeEngine.updateBargeInEnabled(newOptions.handsFreeBargeInEnabled)
        sharedRealtimeEngine.updateVADSensitivity(
            newOptions.bargeInSensitivity,
            silenceCommitSeconds: newOptions.silenceCommitSeconds
        )
        sharedRealtimeEngine.strictOnDeviceRecognitionOnly = newOptions.onDeviceSpeechRecognitionOnly
        sharedRealtimeEngine.preferredSpeechLocale = newOptions.localeIdentifier
        recomputeCapabilities()

        if isListeningActive && (onDeviceChanged || localeChanged) {
            do {
                try sharedRealtimeEngine.reconfigureFallbackRecognitionMode(
                    strictOnDeviceOnly: newOptions.onDeviceSpeechRecognitionOnly,
                    localeIdentifier: newOptions.localeIdentifier
                )
                isUsingOnDeviceRecognition = sharedRealtimeEngine.isUsingOnDeviceSpeechRecognition
            } catch {
                let mapped = Self.mapEngineError(error)
                stopContinuousVoice()
                phase = .error(mapped.localizedDescription)
                onError?(mapped.localizedDescription)
            }
        }
    }

    /// 同步老师当前播音状态与朗读稿，共享内置引擎的防自听门控与 VAD 打断护盾。
    func setTeacherPlaybackState(isSpeaking: Bool, spokenText: String? = nil) {
        let wasSpeaking = isTeacherSpeaking
        isTeacherSpeaking = isSpeaking
        if let spokenText {
            currentTeacherSpokenText = spokenText
        }

        if isSpeaking && !wasSpeaking {
            hadConfirmedNearFieldSpeechSincePlayback = false
            sharedRealtimeEngine.setExternalTTSPlaybackActive(true)
        } else if !isSpeaking && wasSpeaking {
            teacherPlaybackEndedAt = CACurrentMediaTime()
            sharedRealtimeEngine.setExternalTTSPlaybackActive(false)
        }
    }

    /// 开启连续对话收音（直接启动墨页内置 `RealtimeAudioEngine`，零 VPIO 阵列故障、路由切换无感自动继续）。
    func startContinuousVoice(options newOptions: LessonVoiceSessionOptions) async throws {
        stopContinuousVoice()

        self.options = newOptions
        self.phase = .requestingPermission

        // 若此前仅持有纯听讲所有权，先释放再由 sharedRealtimeEngine 接管 .liveVoiceSpeech
        if holdsPlaybackClaim {
            holdsPlaybackClaim = false
            AudioSessionOwner.shared.releasePlayback(by: self)
        }

        sharedRealtimeEngine.captureUtteranceWAVForCloudASR = false
        sharedRealtimeEngine.deferBargeInUntilTranscriptDispatched = true
        sharedRealtimeEngine.strictOnDeviceRecognitionOnly = newOptions.onDeviceSpeechRecognitionOnly
        sharedRealtimeEngine.preferredSpeechLocale = newOptions.localeIdentifier
        sharedRealtimeEngine.extraContextualStrings = LessonVoiceEndpointPolicy.teachingContextualStrings
        sharedRealtimeEngine.autoResumeAfterSystemInterruption = true
        sharedRealtimeEngine.updateVADSensitivity(
            newOptions.bargeInSensitivity,
            silenceCommitSeconds: newOptions.silenceCommitSeconds
        )
        sharedRealtimeEngine.customEndpointDelayMsProvider = { [weak self] partialText, afterVADEnd in
            let base = self?.options.silenceCommitSeconds ?? AITeachingRoleBinding.defaultSilenceCommitSeconds
            let seconds = LessonVoiceEndpointPolicy.effectiveSilenceSeconds(
                baseSeconds: base,
                partialText: partialText,
                afterVADEnd: afterVADEnd
            )
            return max(250, Int((seconds * 1_000.0).rounded()))
        }

        do {
            try await sharedRealtimeEngine.start(
                inputSampleRate: 16_000,
                outputSampleRate: 24_000,
                enableBargeIn: newOptions.handsFreeBargeInEnabled,
                useFallbackSpeechRecognition: true
            )
            try Task.checkCancellation()
            if isTeacherSpeaking {
                sharedRealtimeEngine.setExternalTTSPlaybackActive(true)
            }
            if isMuted {
                sharedRealtimeEngine.setMuted(true)
            }
            isListeningActive = true
            isUsingOnDeviceRecognition = sharedRealtimeEngine.isUsingOnDeviceSpeechRecognition
            phase = .listening
            recomputeCapabilities()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let mapped = Self.mapEngineError(error)
            stopContinuousVoice()
            phase = .error(mapped.localizedDescription)
            throw mapped
        }
    }

    /// 彻底停止连续语音、释放内置引擎与麦克风，绝不留后台采集。
    func stopContinuousVoice() {
        isListeningActive = false
        sharedRealtimeEngine.setExternalTTSPlaybackActive(false)
        if sharedRealtimeEngine.isRunning {
            sharedRealtimeEngine.stop()
        }
        latestPartialText = ""
        pendingUtteranceWasBargeIn = false
        isManualCommitInProgress = false
        isHardwareEchoCancellationActive = false
        isUsingOnDeviceRecognition = false
        micLevel = 0
        onMicLevelChanged?(0)
        recomputeCapabilities()

        if !holdsPlaybackClaim {
            phase = .idle
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        sharedRealtimeEngine.setMuted(muted)
        if muted {
            micLevel = 0
            onMicLevelChanged?(0)
        }
    }

    /// 手动「点按追问」入口：立即停播并解除防自听门控，拼入 300ms 预卷首音节。
    func tapToInterruptAndListen() {
        guard isListeningActive else { return }
        pendingUtteranceWasBargeIn = true
        hadConfirmedNearFieldSpeechSincePlayback = true
        let preRollText = latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        isTeacherSpeaking = false
        sharedRealtimeEngine.flushPlaybackImmediately(drainPreRollForBargeIn: true)
        phase = .listening
        onBargeInDetected?(preRollText.isEmpty ? nil : preRollText)
    }

    /// 手动「说完了」按钮：立即提交当前已识别文本并保持连续聆听下一句。
    @discardableResult
    func commitCurrentUtteranceNow() -> Bool {
        guard isListeningActive else { return false }
        isManualCommitInProgress = true
        defer { isManualCommitInProgress = false }
        if sharedRealtimeEngine.commitFallbackTranscriptNow() {
            return true
        }
        let fallback = latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallback.isEmpty else { return false }
        emitFinalUtterance(fallback, wasManual: true)
        return true
    }

    // MARK: - AudioSessionUser

    func giveWayToRecording() {
        let reason = "另一窗口开始课堂录音，已暂停讲题语音与播音，您仍可使用文字继续提问。"
        stopContinuousVoice()
        endPlaybackOnlySession()
        phase = .pausedBySystem(reason)
        onGiveWayToRecording?(reason)
    }

    // MARK: - 内置 RealtimeAudioEngine 回调桥接

    private func wireSharedRealtimeEngineCallbacks() {
        sharedRealtimeEngine.onMicLevelChanged = { [weak self] level in
            guard let self else { return }
            self.micLevel = level
            self.onMicLevelChanged?(level)
        }

        sharedRealtimeEngine.onUserSpeechStarted = { [weak self] overPlayback in
            guard let self, self.isListeningActive else { return }
            self.hadConfirmedNearFieldSpeechSincePlayback = true
            if !overPlayback {
                self.phase = .userSpeaking
            }
        }

        sharedRealtimeEngine.onUserSpeechEnded = { [weak self] in
            guard let self, self.isListeningActive else { return }
            if !self.latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.phase = .transcribing
            } else {
                self.phase = .listening
            }
        }

        sharedRealtimeEngine.onBargeInDetected = { [weak self] in
            guard let self, self.isListeningActive else { return }
            self.pendingUtteranceWasBargeIn = true
            self.hadConfirmedNearFieldSpeechSincePlayback = true
            self.isTeacherSpeaking = false
            let preRoll = self.latestPartialText.trimmingCharacters(in: .whitespacesAndNewlines)
            self.phase = .userSpeaking
            self.onBargeInDetected?(preRoll.isEmpty ? nil : preRoll)
        }

        sharedRealtimeEngine.onFallbackTranscript = { [weak self] text, isFinal in
            guard let self, self.isListeningActive else { return }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.isUsingOnDeviceRecognition = self.sharedRealtimeEngine.isUsingOnDeviceSpeechRecognition
            if isFinal {
                self.emitFinalUtterance(cleaned, wasManual: self.isManualCommitInProgress)
            } else if !cleaned.isEmpty {
                self.latestPartialText = cleaned
                if self.phase != .userSpeaking {
                    self.phase = .transcribing
                }
                self.onPartialTranscript?(cleaned)
            }
        }

        sharedRealtimeEngine.onRecognitionError = { [weak self] message in
            guard let self, self.isListeningActive else { return }
            if self.options.onDeviceSpeechRecognitionOnly {
                self.stopContinuousVoice()
                self.phase = .error(message)
            }
            self.onError?(message)
        }

        sharedRealtimeEngine.onGiveWayToRecording = { [weak self] _ in
            guard let self else { return }
            let reason = "另一窗口开始课堂录音，已暂停讲题语音与播音，您仍可使用文字继续提问。"
            self.isListeningActive = false
            self.latestPartialText = ""
            self.micLevel = 0
            self.onMicLevelChanged?(0)
            self.phase = .pausedBySystem(reason)
            self.onGiveWayToRecording?(reason)
        }

        // 路由切换由内置 RealtimeAudioEngine 无感平滑自动恢复：绝不停止监听、绝不弹红条暂停！
        sharedRealtimeEngine.onRouteChangedAndRecovered = { [weak self] _ in
            guard let self, self.isListeningActive else { return }
            self.recomputeCapabilities()
            self.onRouteAutoRecovered?("音频设备已切换，已自动继续语音对话。")
        }

        // 真实系统来电中断（.began）暂停；结束且系统允许（.shouldResume）时自动恢复继续！
        sharedRealtimeEngine.onSystemInterruptionChanged = { [weak self] began, didAutoResume, reason in
            guard let self else { return }
            if began {
                self.isListeningActive = false
                self.micLevel = 0
                self.onMicLevelChanged?(0)
                self.phase = .pausedBySystem(reason)
                self.onSessionPausedBySystem?(reason)
            } else if didAutoResume {
                self.isListeningActive = true
                self.isUsingOnDeviceRecognition = self.sharedRealtimeEngine.isUsingOnDeviceSpeechRecognition
                self.phase = .listening
                self.recomputeCapabilities()
                self.onRouteAutoRecovered?(reason)
            } else {
                self.isListeningActive = false
                self.phase = .pausedBySystem(reason)
            }
        }
    }

    private func emitFinalUtterance(_ text: String, wasManual: Bool) {
        latestPartialText = ""
        var wasBargeIn = pendingUtteranceWasBargeIn
        pendingUtteranceWasBargeIn = false

        let withinEchoWindow: Bool = {
            if isTeacherSpeaking { return true }
            if let endedAt = teacherPlaybackEndedAt {
                return (CACurrentMediaTime() - endedAt) <= 0.45
            }
            return false
        }()

        let validText: String
        if wasManual {
            validText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !validText.isEmpty else {
                if isListeningActive { phase = .listening }
                return
            }
        } else {
            guard let filtered = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                text,
                isOperationOrPlaybackActive: isTeacherSpeaking,
                recentAssistantSpokenText: currentTeacherSpokenText,
                isWithinEchoWindow: withinEchoWindow
            ) else {
                if isListeningActive { phase = .listening }
                return
            }
            validText = filtered
        }

        // 延迟打断：仅在识别出有效提问文本准备发送那一刻才打断老师当前播报，走动声/小噪音 0 打断
        if isTeacherSpeaking && (wasManual || options.handsFreeBargeInEnabled) {
            wasBargeIn = true
            isTeacherSpeaking = false
            sharedRealtimeEngine.flushPlaybackImmediately()
            onBargeInDetected?(validText)
        }

        let utteranceID = UUID()
        guard committedUtteranceIDs.insert(utteranceID).inserted else { return }
        if committedUtteranceIDs.count > 256 {
            committedUtteranceIDs.removeAll(keepingCapacity: true)
            committedUtteranceIDs.insert(utteranceID)
        }

        let utterance = LessonVoiceUtterance(
            utteranceID: utteranceID,
            text: validText,
            wasManualCommit: wasManual,
            wasBargeIn: wasBargeIn,
            usedOnDeviceRecognition: sharedRealtimeEngine.isUsingOnDeviceSpeechRecognition
        )
        phase = .listening
        onFinalUtterance?(utterance)
    }

    private func recomputeCapabilities() {
        let hasVPIO = sharedRealtimeEngine.isHardwareVPIOActive
        isHardwareEchoCancellationActive = hasVPIO
        // 内置 RealtimeAudioEngine 采用声学 VAD + 播音防自听门控，开启 handsFreeBargeInEnabled 即支持开口打断
        let needsTap = !options.handsFreeBargeInEnabled
        requiresTapToInterrupt = needsTap
        onCapabilitiesChanged?(hasVPIO, needsTap)
    }

    private func isLikelyTeacherResidualEcho(_ candidate: String) -> Bool {
        guard !currentTeacherSpokenText.isEmpty else { return false }
        let withinEchoWindow: Bool
        if isTeacherSpeaking {
            withinEchoWindow = true
        } else if let endedAt = teacherPlaybackEndedAt {
            withinEchoWindow = (CACurrentMediaTime() - endedAt) < 0.35
        } else {
            withinEchoWindow = false
        }
        guard withinEchoWindow else { return false }

        let normCandidate = Self.normalizeForEchoCheck(candidate)
        let normTeacher = Self.normalizeForEchoCheck(currentTeacherSpokenText)
        guard normCandidate.count >= 2, !normTeacher.isEmpty else { return false }
        return normTeacher.contains(normCandidate)
    }

    private static func normalizeForEchoCheck(_ raw: String) -> String {
        let strip = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return raw.unicodeScalars
            .filter { !strip.contains($0) }
            .map { String($0).lowercased() }
            .joined()
    }

    // MARK: - 仅在真正切入后台时释放麦克风（忽略权限弹窗 / 控制中心 / 路由变化）

    private func installBackgroundObserver() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasActive = self.isListeningActive || self.sharedRealtimeEngine.isRunning || self.holdsPlaybackClaim
                guard wasActive else { return }
                let reason = "应用已进入后台，已关闭麦克风。回到前台后请手动开启对话。"
                self.stopContinuousVoice()
                self.endPlaybackOnlySession()
                self.phase = .pausedBySystem(reason)
                self.onSessionPausedBySystem?(reason)
            }
        }
    }

    private static func mapEngineError(_ error: Error) -> VoiceAdapterError {
        if let adapterError = error as? VoiceAdapterError {
            return adapterError
        }
        if let rtError = error as? RealtimeAudioEngine.AudioEngineError {
            switch rtError {
            case .microphoneDenied:
                return .microphonePermissionDenied
            case .speechRecognitionDenied:
                return .speechPermissionDenied
            case .speechRecognizerUnavailable:
                return .speechRecognizerUnavailable
            case .onDeviceRecognitionUnavailable:
                return .onDeviceRecognitionUnavailable
            case .localASRModelNotInstalled:
                return .localASRModelNotInstalled
            case .audioSessionBusy:
                return .audioSessionBusy
            case .formatUnavailable:
                return .hardwareFormatUnavailable
            case .noAudioInputDetected:
                return .engineStartFailed(rtError.localizedDescription)
            case .engineStartFailed(let detail):
                return .engineStartFailed(detail)
            }
        }
        return .engineStartFailed(error.localizedDescription)
    }
}
