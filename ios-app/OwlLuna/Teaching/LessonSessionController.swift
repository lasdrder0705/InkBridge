import Foundation
import InkBridgeKit
import Observation
import PencilKit
import UIKit

// MARK: - 核对条可编辑锚点条目

public struct EditableStagingAnchor: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var sourceUV: CGPoint
    public var confidence: Double
    public var isAlreadyLabeledInPhoto: Bool
    public var needsUserConfirmation: Bool
    public var isConfirmedByUser: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        sourceUV: CGPoint,
        confidence: Double = 1.0,
        isAlreadyLabeledInPhoto: Bool = true,
        needsUserConfirmation: Bool = false,
        isConfirmedByUser: Bool = false
    ) {
        self.id = id
        self.name = name
        self.sourceUV = sourceUV
        self.confidence = confidence
        self.isAlreadyLabeledInPhoto = isAlreadyLabeledInPhoto
        self.needsUserConfirmation = needsUserConfirmation
        self.isConfirmedByUser = isConfirmedByUser
    }
}

/// 讲题控制器面向界面的显式状态语义（规范第 4.2.5 节，绝不靠单布尔 `isLoading` 掩盖状态）。
public enum LessonUIStatusKind: Equatable, Sendable {
    case awaitingMaterial
    case ready
    case awaitingMicrophone
    case listening
    case transcribing
    case viewingProblem
    case waitingForAnswer
    case teachingStep(current: Int, total: Int)
    case paused
    case waitingForStudent
    case needsModelConfiguration
    case anchorConfirmationNeeded
    case savePendingRetry
    case recoverableError
}

// MARK: - App 侧实时 AI 讲题会话总控（规范第 04、05、06、09、11、12、14 节）

/// 每个编辑窗口（或首页独立答疑台）持有独立的 `LessonSessionController`：
/// - 统一调度 `LessonReducer`、`LessonTimelineEngine`、`LessonModelClient`、`LessonAudioPlaybackEngine`、
///   `LessonVoiceSessionAdapter`、`LessonAnchorRecognizer`、`LessonGeometryBridgeCoordinator`、
///   `LessonHistoryStore` 与 `LessonExternalProjectionHub`；
/// - 严守「先本机停声停笔 → 冻结半笔与公开快照 → 异步取消远端生成」打断时序；
/// - 未配置真实 AI 服务时清晰提示去设置，绝不伪造预设回答或悄悄切走其他角色模型；
/// - 绝不直接改写用户原笔记，仅在用户主动点击「保留」时产出 `LessonSavePayload` 交由宿主事务提交。
@MainActor
@Observable
public final class LessonSessionController {

    // MARK: 跨模块契约公开属性（#13）

    public let windowID: String
    public var isPresented: Bool = false
    public var isSessionActive: Bool = false {
        didSet {
            if isSessionActive != oldValue {
                onSessionActiveChanged?(isSessionActive)
            }
        }
    }
    public var state: LessonState
    public var stagingDraft: LessonMaterialDraft?

    public var onCommitSave: ((LessonSavePayload) async -> Result<String, Error>)?
    public var onOpenAISettings: (() -> Void)?
    public var onSessionActiveChanged: ((Bool) -> Void)?

    // MARK: 界面交互与播放状态

    /// 是否正停留在「待发素材核对条」（遵循 `confirmMaterialBeforeSend`）。
    public private(set) var isConfirmingMaterial: Bool = false
    public var stagingAttachMode: LessonMaterialAttachMode = .composite
    public var stagingEditedSummary: String = ""
    public var stagingRotationDegrees: Int = 0
    public var stagingCropNormalized: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    public private(set) var stagingAnchorResult: LessonAnchorRecognitionResult?
    public private(set) var stagingEditableAnchors: [EditableStagingAnchor] = []
    public private(set) var stagingExtraAttachments: [(id: UUID, label: String, data: Data)] = []
    public private(set) var isRecognizingAnchors: Bool = false

    /// 左图已冻结底图与位置（用于渲染与导出，仅本课只读引用）。
    public private(set) var originalQuestionImage: UIImage?
    public private(set) var questionTextImage: UIImage?
    public private(set) var activeBackdropImage: UIImage? {
        didSet {
            if activeBackdropImage !== oldValue {
                cachedBackdropJPEG = nil
                cachedBackdropURI = nil
            }
        }
    }
    public private(set) var activeBackdropBoardRect: LessonRect?
    public var showingOriginalSourceOnly: Bool = false {
        didSet {
            if showingOriginalSourceOnly != oldValue {
                if !showingOriginalSourceOnly {
                    originalQuestionNormalizedViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
                }
                syncOriginalSourceProjectionIfActive()
            }
        }
    }
    /// 原题查看模式下的双指缩放/平移归一化视口（用于同步外接投影大屏）。
    public var originalQuestionNormalizedViewport: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1) {
        didSet {
            if originalQuestionNormalizedViewport != oldValue {
                syncOriginalSourceProjectionIfActive()
            }
        }
    }

    /// 教师在讲题白板上的临时手写批注（不影响原笔记，保留时可选并入；投屏时实时同步至外接屏）。
    public var teacherAnnotationDrawing: PKDrawing = PKDrawing() {
        didSet {
            syncTeacherAnnotationProjectionIfActive()
        }
    }
    public var isTeacherAnnotationEnabled: Bool = false

    /// 外接大屏纯净投屏开关状态（遵循 `ExternalDisplay` 自动投屏偏好，亦支持在讲题顶栏手动开关）。
    public private(set) var isExternalProjectionEnabled: Bool = false
    @ObservationIgnored private var userManuallyDisabledExternalProjection: Bool = false

    /// 当前时间轴帧与纯净公开投屏快照。
    public private(set) var currentTimelinePlan: LessonStepTimelinePlan?
    public private(set) var currentFrame: LessonTimelineFrame?
    public private(set) var currentSnapshot: LessonPresentationSnapshot

    /// 播放与教学偏好（初始化自 `UnifiedAIServiceStore.shared.bindings.teaching`）。
    public var teachingStyle: LessonTeachingStyle
    public var speechRate: Double {
        didSet {
            let norm = AITeachingRoleBinding.normalizedSpeechRate(speechRate)
            if abs(norm - speechRate) > 1e-6 { speechRate = norm; return }
            audioEngine.setPlaybackRate(norm)
        }
    }
    public var isSoundMuted: Bool = false {
        didSet {
            audioEngine.setSoundEnabled(!isSoundMuted)
        }
    }
    public var isMicMuted: Bool = false {
        didSet {
            voiceAdapter.setMuted(isMicMuted)
        }
    }
    public var showSubtitles: Bool = true {
        didSet {
            if oldValue != showSubtitles && isSessionActive { publishExternalSnapshot() }
        }
    }
    public var boardLayoutMode: AITeachingBoardLayoutMode = .auto {
        didSet {
            if boardLayoutMode != oldValue {
                syncDisplayStyleProjectionIfActive()
            }
        }
    }
    /// 三学段自适应偏好（自动 / 小学 / 初中 / 高中）。
    public var gradeLevel: LessonGradeLevel = .auto
    /// 护眼画布主题（默认护眼米黄 `#FAF6E9`，可选深黑板 `#121619`）。
    public var canvasTheme: LessonCanvasTheme = .warmIvory {
        didSet {
            if canvasTheme != oldValue {
                syncDisplayStyleProjectionIfActive()
            }
        }
    }

    /// 连续语音状态与草稿保护（收到有效受理前绝不丢弃草稿）。
    public var draftQuestionText: String = ""
    public private(set) var currentQuestionText: String = ""
    public private(set) var lastSubmittedQuestionText: String = ""
    public private(set) var livePartialTranscript: String = ""
    /// 流式首拍实时字符级草稿（未等整行 JSON 闭合即逐字流出，正式拍起播后清空，消除等待盲区）。
    public private(set) var liveStreamingDraftText: String = ""
    /// 模型是否正处于流式输出下一拍文本/动作中。
    public private(set) var isStreamingNextBeat: Bool = false
    public private(set) var isListening: Bool = false
    public private(set) var micLevel: Double = 0
    public private(set) var requiresTapToInterrupt: Bool = true
    public private(set) var hasHardwareAEC: Bool = false
    public private(set) var pointingAtTargets: [String] = []

    /// 错误、服务状态、保存状态与多板历史。
    public private(set) var uiStatus: LessonUIStatusKind = .awaitingMaterial
    public private(set) var statusMessage: String = "请选题或直接提问"
    public private(set) var bannerErrorMessage: String?
    /// 轻量悬浮提示（自动 3.5 秒淡出，替代全宽红条，不挤压双栏白板）。
    public var toastMessage: String?
    public var toastActionTitle: String?
    public var onToastAction: (() -> Void)?
    public private(set) var needsModelSetup: Bool = false
    public private(set) var isSaving: Bool = false
    public var saveFeedbackMessage: String?
    public private(set) var pendingRetrySaveMode: LessonSaveTargetMode?
    public private(set) var activeRecordID: UUID
    public private(set) var previousBoardStates: [LessonCheckpoint] = []

    /// 供四区画布只读消费的派生状态（零多余存储，与时间轴帧同步）。
    public var problemZoneText: String {
        if !currentSnapshot.problemText.isEmpty { return currentSnapshot.problemText }
        if !state.problemText.isEmpty { return state.problemText }
        if !state.source.summary.isEmpty { return state.source.summary }
        return state.source.ocrText ?? ""
    }

    public var formulaDockItems: [String] {
        currentSnapshot.formulaDockItems.isEmpty ? state.formulaDockItems : currentSnapshot.formulaDockItems
    }

    public var canPauseOrResume: Bool {
        !state.plan.steps.isEmpty && (
            state.phase == .playing
            || state.phase == .paused
            || state.phase == .interrupted
            || state.phase == .listening
            || state.phase == .transcribing
            || state.phase == .waiting
        )
    }

    public var isAutoAdvancing: Bool {
        state.phase == .playing || isWaitingBetweenBeats || isRemoteTurnStreaming
    }

    /// 二期动态二维几何桥接控制器（开启 `isDynamicGeometryEnabled` 且存在 `GeometrySpec` 时激活）。
    public private(set) var geometryCoordinator: LessonGeometryBridgeCoordinator?
    public var isGeometryInteractionUnlocked: Bool = false
    public private(set) var geometryExplorationNote: String?

    // MARK: 底层引擎与内部隔离状态

    private let serviceStore: UnifiedAIServiceStore
    private let historyStore: LessonHistoryStore
    private let audioEngine = LessonAudioPlaybackEngine()
    private let voiceAdapter = LessonVoiceSessionAdapter()
    private let modelClient: LessonModelClient
    private let vertexLayoutCache = LessonVertexLayoutCache()

    private var activeStreamTask: Task<Void, Never>?
    private var activePrepareTask: Task<Void, Never>?
    @ObservationIgnored private var voiceStartTask: Task<Void, Never>?
    private var anchorTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSubmission: Task<Void, Never>?
    @ObservationIgnored private var pendingSubmissionID: UUID?
    private var originalPhotoData: Data?
    private var preparedPhotoSourceID: String?
    private var cachedBackdropJPEG: Data?
    private var cachedBackdropURI: String?
    private var toastDismissTask: Task<Void, Never>?
    private var interBeatPauseTask: Task<Void, Never>?
    private var isRemoteTurnStreaming: Bool = false
    private var isWaitingBetweenBeats: Bool = false
    private var preparedClipsByStepID: [String: LessonAudioClip] = [:]
    private var preparedPlansByStepID: [String: LessonStepTimelinePlan] = [:]
    private var stepTextNormalizationsByStepID: [String: NormalizedLessonSpeech] = [:]
    private var turnHistory: [LessonPreviousTurnSummary] = []
    private var questionHistory: [String] = []
    private var activeStepMediaTime: Double = 0
    private var lastRenderedPlaybackToken: UUID?
    private var lastSubmittedSaveID: UUID?
    private var lastShownLocalVoiceDownloadNotice: String?
    private var pendingAttachmentsForActiveTurn: [LessonImageAttachment] = []
    private var activeTurnRequiresVision: Bool = false
    private var committedSubmissionToken: UUID?

    private struct AttachmentCacheKey: Equatable, Sendable {
        var sourceID: String
        var mode: LessonMaterialAttachMode
        var rotationDegrees: Int
        var extraIDs: [UUID]
    }
    private var cachedAttachmentKey: AttachmentCacheKey?
    private var cachedAttachments: [LessonImageAttachment] = []
    private var attachmentPreEncodeTask: Task<Void, Never>?

    // MARK: 初始化

    public init(
        windowID: String,
        initialStyle: LessonTeachingStyle? = nil,
        transport: (any LessonModelTransport)? = nil,
        serviceStore: UnifiedAIServiceStore = .shared,
        historyStore: LessonHistoryStore = .shared
    ) {
        self.windowID = windowID
        self.serviceStore = serviceStore
        self.historyStore = historyStore
        let binding = serviceStore.bindings.teaching
        let resolvedStyle = initialStyle ?? Self.mapStyle(binding.defaultStyle)
        self.teachingStyle = resolvedStyle
        self.speechRate = binding.speechRate
        self.showSubtitles = binding.showSubtitlesOnExternalDisplay
        self.boardLayoutMode = binding.defaultBoardLayout
        self.gradeLevel = Self.mapGradeLevel(binding.defaultGradeLevel)
        self.canvasTheme = Self.mapCanvasTheme(binding.canvasTheme)

        let windowUUID = UUID(uuidString: windowID) ?? UUID()
        let lessonID = UUID()
        let identity = LessonSessionIdentity(windowID: windowUUID, lessonID: lessonID)
        let initialState = LessonState(identity: identity, source: .blank(), teachingStyle: resolvedStyle)
        self.state = initialState
        self.currentSnapshot = LessonReducer.buildPresentationSnapshot(from: initialState, showSubtitles: false)
        self.activeRecordID = lessonID
        self.modelClient = LessonModelClient(transport: transport ?? HTTPLessonModelTransport())

        configureAudioAndVoiceCallbacks()
        // SwiftUI 重建编辑器时也可能调用初始化器。这里不访问凭据、不预连、不发布外屏快照。
        audioEngine.allowPaidCloudTTS = serviceStore.bindings.realtimeVoice.allowPaidCloudTTS
        audioEngine.setPlaybackRate(speechRate)
        voiceAdapter.updateOptions(LessonVoiceSessionOptions(binding: binding))
        syncVoiceContextHints()
    }

    /// 将当前讲题板的几何点名、题干与当前步焦点同步至端侧语音识别上下文热词表。
    private func syncVoiceContextHints() {
        var hints: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            hints.append(trimmed)
        }
        for name in state.visiblePoints.keys.sorted() {
            add(name)
        }
        for anchor in state.source.anchors {
            add(anchor.name)
        }
        if let focus = state.currentStep?.focus {
            for item in focus {
                if let target = item.target { add(target) }
                if let cue = item.cue { add(cue) }
            }
        }
        let problem = currentSnapshot.problemText.isEmpty ? state.problemText : currentSnapshot.problemText
        if !problem.isEmpty {
            add(String(problem.prefix(160)))
        }
        voiceAdapter.updateContextHints(hints)
    }

    // MARK: - 1. 素材准备、核对条与空白会话

    /// 接收来自纸页、HTML 课件、结果卡或首页上传的素材。
    /// 若携带已验证的 `existingResultSteps`（从详解/批改卡进入），直接本地拆步播放，绝不二次上传！
    public func prepare(material: LessonMaterialDraft, skipConfirmation: Bool = false) {
        stopActivePlaybackAndStreaming(keepVoiceListening: false)
        syncSettingsFromStore()

        var material = material
        if material.source.kind == .photoAttachment {
            if state.source.sourceID != material.source.sourceID { beginNewPhotoProblem() }
            // 照片不复用旧识别文字、识别锚点或文件名。只保留教师明确提供的说明和位置。
            let previousOCR = material.source.ocrText
            if material.source.summary == previousOCR || ["相册题图", "拍照题图", "拖入题图", "剪贴板题图", "手写草稿"].contains(material.source.summary) {
                material.source.summary = ""
            }
            if material.existingSummary == previousOCR { material.existingSummary = "" }
            material.source.ocrText = nil
            material.source.anchors.removeAll { $0.origin != .userConfirmed && $0.origin != .problem }
        }
        originalQuestionImage = nil
        originalPhotoData = nil
        questionTextImage = nil
        stagingDraft = material
        stagingAttachMode = material.preferredMode
        stagingEditedSummary = material.existingSummary.isEmpty ? material.source.summary : material.existingSummary
        stagingRotationDegrees = 0
        stagingCropNormalized = CGRect(x: 0, y: 0, width: 1, height: 1)
        stagingAnchorResult = nil
        stagingEditableAnchors = []
        stagingExtraAttachments = []
        bannerErrorMessage = nil
        needsModelSetup = false
        saveFeedbackMessage = nil
        pendingRetrySaveMode = nil
        showingOriginalSourceOnly = false
        teacherAnnotationDrawing = PKDrawing()
        pointingAtTargets = []

        if let initialQ = material.initialQuestion, !initialQ.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draftQuestionText = initialQ
        }

        // 若包含动态二维几何构造且二期开关开启，挂载离线 JSXGraph 桥接器
        configureGeometryBridge(spec: material.initialGeometrySpec, state: nil)

        // 更新预览底图
        if let previewData = material.primaryPreviewData(for: material.preferredMode),
           let image = UIImage(data: previewData) {
            setSourcePreview(image, data: previewData, source: material.source)
        } else {
            activeBackdropImage = nil
            activeBackdropBoardRect = nil
        }

        // 若从已有详解/批改卡进入且步骤充分，直接形成可播步骤，不重复联网推理！
        if !material.existingResultSteps.isEmpty {
            isPresented = true
            isConfirmingMaterial = false
            isSessionActive = true
            freezeMaterialIntoState(material, extraSummary: stagingEditedSummary)
            syncExternalProjectionPreference()
            launchFromExistingSolutionSteps(material.existingResultSteps, title: material.source.summary)
            return
        }

        let binding = serviceStore.bindings.teaching
        let hasVisualPayload = material.primaryPreviewData(for: material.preferredMode) != nil
        isPresented = true
        isSessionActive = true

        if !skipConfirmation && binding.confirmMaterialBeforeSend && hasVisualPayload {
            isConfirmingMaterial = true
            uiStatus = .awaitingMaterial
            statusMessage = material.source.kind == .photoAttachment ? "请核对要发给 AI 的原图" : "请核对即将发送的题图与锚点"
            if material.source.kind != .photoAttachment { runStagingAnchorRecognition() }
        } else {
            isConfirmingMaterial = false
            freezeMaterialIntoState(material, extraSummary: stagingEditedSummary)
            uiStatus = .ready
            statusMessage = "题目已就绪，点击开始对话或直接提问"
            syncExternalProjectionPreference()
        }
        preEncodeAttachmentsInBackground()
    }

    /// 无图空白讲题/自由对话入口。
    public func startBlankSession() {
        stopActivePlaybackAndStreaming(keepVoiceListening: false)
        syncSettingsFromStore()

        stagingDraft = nil
        originalQuestionImage = nil
        originalPhotoData = nil
        questionTextImage = nil
        stagingEditableAnchors = []
        stagingAnchorResult = nil
        stagingExtraAttachments = []
        isConfirmingMaterial = false
        showingOriginalSourceOnly = false
        activeBackdropImage = nil
        activeBackdropBoardRect = nil
        teacherAnnotationDrawing = PKDrawing()
        geometryCoordinator?.detach()
        geometryCoordinator = nil
        bannerErrorMessage = nil
        needsModelSetup = false
        pointingAtTargets = []

        let blankSource = LessonSource.blank(summary: "")
        let effects = LessonReducer.reduce(state: &state, event: .freezeSource(blankSource, initialObjects: []))
        applyReducerEffects(effects)
        publishQuestionImages()

        isPresented = true
        isSessionActive = true
        uiStatus = .ready
        statusMessage = "可直接说话或输入问题"
        syncExternalProjectionPreference()
        attachmentPreEncodeTask?.cancel()
        attachmentPreEncodeTask = nil
        cachedAttachmentKey = nil
        cachedAttachments = []
    }

    /// 临时追加/替换题图（非破坏预览，绝不自动写入原笔记）。
    public func attachTemporaryImage(_ data: Data, label: String, mode: LessonMaterialAttachMode = .composite) {
        guard !data.isEmpty else { return }
        cancelPendingSubmission()
        if var existing = stagingDraft {
            if mode == .composite {
                // 上传新照片就是换题，旧笔记的附件、题干和定位坐标都不能带入本轮。
                stopActivePlaybackAndStreaming(keepVoiceListening: isListening)
                beginNewPhotoProblem()
                existing = LessonMaterialDraft(source: LessonSource(kind: .photoAttachment, isReadOnly: true))
                stagingExtraAttachments = []
                stagingCropNormalized = CGRect(x: 0, y: 0, width: 1, height: 1)
                originalQuestionImage = nil
                originalPhotoData = nil
                questionTextImage = nil
                activeBackdropImage = nil
                activeBackdropBoardRect = nil
                bannerErrorMessage = nil
                configureGeometryBridge(spec: nil, state: nil)
                pointingAtTargets = []
                showingOriginalSourceOnly = false
                teacherAnnotationDrawing = PKDrawing()
            }
            switch mode {
            case .inkOnly:
                existing.inkOnlyImageData = data
            case .fullViewport:
                existing.fullViewportImageData = data
            case .composite:
                existing.compositeImageData = data
            case .dualAttachments:
                if existing.inkOnlyImageData == nil {
                    existing.inkOnlyImageData = data
                } else {
                    existing.backdropImageData = data
                }
            }
            existing.preferredMode = mode
            stagingRotationDegrees = 0
            stagingAnchorResult = nil
            stagingEditableAnchors = []
            if existing.source.kind == .photoAttachment {
                existing.source.anchors = []
                existing.source.hasExistingPhotoLabels = false
                existing.source.ocrText = nil
                existing.source.summary = ""
                existing.source.sourceImagePosition = nil
                stagingEditedSummary = ""
            }
            if existing.source.kind != .photoAttachment || mode != .composite {
                stagingExtraAttachments.append((id: UUID(), label: label, data: data))
            }
            stagingDraft = existing
            stagingAttachMode = mode
            if let img = UIImage(data: data) {
                setSourcePreview(img, data: data, source: existing.source)
            }
            isConfirmingMaterial = serviceStore.bindings.teaching.confirmMaterialBeforeSend
            if isConfirmingMaterial {
                uiStatus = .awaitingMaterial
                statusMessage = existing.source.kind == .photoAttachment ? "请核对要发给 AI 的原图" : "请核对即将发送的题图与锚点"
                if existing.source.kind != .photoAttachment { runStagingAnchorRecognition() }
            } else {
                freezeMaterialIntoState(existing, extraSummary: stagingEditedSummary)
                uiStatus = .ready
                statusMessage = "题目已就绪，点击开始对话或直接提问"
                syncExternalProjectionPreference()
            }
            preEncodeAttachmentsInBackground()
        } else {
            let source = LessonSource(kind: .photoAttachment, isReadOnly: true)
            let draft = LessonMaterialDraft(
                source: source,
                compositeImageData: mode == .composite ? data : nil,
                inkOnlyImageData: mode == .inkOnly ? data : nil,
                backdropImageData: mode == .dualAttachments ? data : nil,
                fullViewportImageData: mode == .fullViewport ? data : nil,
                preferredMode: mode
            )
            prepare(material: draft, skipConfirmation: false)
        }
    }

    /// 核对条：非破坏 90° 顺时针旋转题图预览。
    public func rotateStagingImage() {
        stagingRotationDegrees = (stagingRotationDegrees + 90) % 360
        refreshStagingPreviewImage()
        runStagingAnchorRecognition()
        preEncodeAttachmentsInBackground()
    }

    /// 核对条：切换取材发送形态（合成 / 仅手写 / 整页 / 分离双图）。
    public func selectStagingAttachMode(_ mode: LessonMaterialAttachMode) {
        stagingAttachMode = mode
        refreshStagingPreviewImage()
        runStagingAnchorRecognition()
        preEncodeAttachmentsInBackground()
    }

    /// 核对条：拖动校正低置信锚点（自动调用 `LessonAnchorRecognizer.snap` 磁吸到真实线端/交点）。
    public func updateStagingAnchor(id: String, normalizedUV: CGPoint) {
        guard let idx = stagingEditableAnchors.firstIndex(where: { $0.id == id }) else { return }
        let clamped = CGPoint(x: min(max(normalizedUV.x, 0), 1), y: min(max(normalizedUV.y, 0), 1))
        let snapped: CGPoint
        if let geom = stagingAnchorResult?.geometry,
           let hit = LessonAnchorRecognizer.snap(pointUV: clamped, in: geom) {
            snapped = hit
        } else {
            snapped = clamped
        }
        stagingEditableAnchors[idx].sourceUV = snapped
        stagingEditableAnchors[idx].needsUserConfirmation = false
        stagingEditableAnchors[idx].isConfirmedByUser = true
    }

    /// 核对条：人工确认单个低置信锚点。
    public func confirmStagingAnchor(id: String) {
        guard let idx = stagingEditableAnchors.firstIndex(where: { $0.id == id }) else { return }
        stagingEditableAnchors[idx].needsUserConfirmation = false
        stagingEditableAnchors[idx].isConfirmedByUser = true
    }

    /// 核对条：移除临时附件并回到空白态。
    public func discardStagingAttachment() {
        cancelPhotoAnalysis()
        stagingDraft = nil
        originalQuestionImage = nil
        originalPhotoData = nil
        questionTextImage = nil
        isConfirmingMaterial = false
        activeBackdropImage = nil
        activeBackdropBoardRect = nil
        stagingAnchorResult = nil
        stagingEditableAnchors = []
        stagingExtraAttachments = []
        attachmentPreEncodeTask?.cancel()
        attachmentPreEncodeTask = nil
        cachedAttachmentKey = nil
        cachedAttachments = []
        if state.source.kind == .photoAttachment {
            let effects = LessonReducer.reduce(state: &state, event: .freezeSource(.blank(), initialObjects: []))
            applyReducerEffects(effects)
        }
        publishQuestionImages()
        uiStatus = .ready
        statusMessage = "已取消本次图片附件，可直接提问"
    }

    /// 核对条点击「开始对话」或「开始讲解」：锁定题目并立刻启动对应流程。
    public func confirmMaterialAndProceed(startVoice: Bool) {
        if let draft = stagingDraft {
            freezeMaterialIntoState(draft, extraSummary: stagingEditedSummary)
        }
        isConfirmingMaterial = false
        syncExternalProjectionPreference()
        if startVoice {
            startLiveConversation()
        } else {
            startTeaching()
        }
    }

    // MARK: - 2. 开始对话、开始讲解与可靠文字提交

    /// 开启连续语音对话（等待学生开口、停顿自动提交、播音期免按键插话）。
    public func startLiveConversation() {
        guard !isListening, voiceStartTask == nil else { return }
        if isConfirmingMaterial, let draft = stagingDraft {
            freezeMaterialIntoState(draft, extraSummary: stagingEditedSummary)
            isConfirmingMaterial = false
        }
        isPresented = true
        isSessionActive = true
        bannerErrorMessage = nil
        syncSettingsFromStore()

        let voiceOptions = LessonVoiceSessionOptions(binding: serviceStore.bindings.teaching)
        uiStatus = .awaitingMicrophone
        statusMessage = "正在开启连续语音…"

        // 连续语音模式下音频所有权统一交由 LessonVoiceSessionAdapter 持有，防止与播音互相抢占
        audioEngine.managesAudioSession = false
        syncVoiceContextHints()

        voiceStartTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.voiceStartTask = nil } }
            do {
                try await self.voiceAdapter.startContinuousVoice(options: voiceOptions)
                guard !Task.isCancelled, self.isSessionActive else { return }
                self.isListening = true
                self.uiStatus = .listening
                self.statusMessage = "正在听，说完自然停顿即可提交"
                let effects = LessonReducer.reduce(state: &self.state, event: .beginListening)
                self.applyReducerEffects(effects)
            } catch {
                guard !Task.isCancelled, self.isSessionActive else { return }
                self.audioEngine.managesAudioSession = true
                self.isListening = false
                self.uiStatus = .recoverableError
                self.bannerErrorMessage = error.localizedDescription
                self.statusMessage = "语音暂不可用，可改用键盘直接提问"
            }
        }
    }

    /// 点击「开始讲解」：若草稿有文字问题或已有题图，立刻向真实模型发起首轮精讲。
    public func startTeaching() {
        if isConfirmingMaterial, let draft = stagingDraft {
            freezeMaterialIntoState(draft, extraSummary: stagingEditedSummary)
            isConfirmingMaterial = false
        }
        isPresented = true
        isSessionActive = true
        let q = draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            submitTextQuestion(q)
            return
        }
        let defaultPrompt: String
        switch teachingStyle {
        case .detailed:
            defaultPrompt = originalQuestionImage != nil || activeBackdropImage != nil
                ? "请一步步讲解这道题，边讲边在图上指给我看，必要时画辅助线。" : "请开始讲解当前题目。"
        case .hintsOnly:
            defaultPrompt = "请只给我第一步关键提示，然后停下来等我思考。"
        case .errorFocused:
            defaultPrompt = "请帮我检查当前解题思路中的错因，先指出哪一步出了问题。"
        }
        submitTextQuestion(defaultPrompt)
    }

    /// 唯一可靠的提问提交入口（按钮点击、确认态回车、自动断句与「说完了」均汇聚此处，防止同一发言重复提交）。
    public func submitTextQuestion(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cancelPendingSubmission()

        if isConfirmingMaterial, let draft = stagingDraft {
            freezeMaterialIntoState(draft, extraSummary: stagingEditedSummary)
            isConfirmingMaterial = false
        }

        // 明确本地控制口令路由（绝不用于匹配数学题！）
        if handleExplicitLocalControlCommand(trimmed) {
            draftQuestionText = ""
            return
        }
        showingOriginalSourceOnly = false

        // 用户插话时先停声、停笔。即使钥匙串响应缓慢也不能继续播放旧步骤。
        if state.phase == .playing || state.phase == .requesting || state.phase == .buffering {
            freezeCurrentFrameLocally(reason: .startTyping)
        }
        let id = UUID()
        let key = currentAttachmentCacheKey()
        let identity = state.identity
        let sourceID = state.source.sourceID
        let draftAtSend = draftQuestionText
        let store = serviceStore
        let profiles = store.profiles
        let bindings = store.bindings
        let waitForPhoto = state.source.kind == .photoAttachment &&
            cachedAttachmentKey != key && attachmentPreEncodeTask != nil
        let encoding = attachmentPreEncodeTask
        pendingSubmissionID = id
        if waitForPhoto {
            uiStatus = .viewingProblem
            statusMessage = "正在准备题图…"
        }
        pendingSubmission = Task { @MainActor [weak self] in
            defer {
                if self?.pendingSubmissionID == id {
                    self?.pendingSubmissionID = nil
                    self?.pendingSubmission = nil
                }
            }
            guard !Task.isCancelled else { return }
            if waitForPhoto {
                await encoding?.value
                guard !Task.isCancelled, self?.pendingSubmissionID == id else { return }
            }
            // 单次提问只取一次凭据，拍题的两个独立请求共用结果。读取期间不能阻塞界面或持有已关闭的窗口。
            guard self?.pendingSubmissionID == id else { return }
            self?.uiStatus = .waitingForAnswer
            self?.statusMessage = "正在准备讲题服务…"
            let access = await store.resolveTeachingAccess()
            guard !Task.isCancelled, let self, self.pendingSubmissionID == id,
                  self.state.identity.matchesTurn(identity), self.state.source.sourceID == sourceID,
                  self.currentAttachmentCacheKey() == key else { return }
            guard profiles == store.profiles, bindings == store.bindings else {
                if self.draftQuestionText.isEmpty { self.draftQuestionText = trimmed }
                self.uiStatus = .ready
                self.statusMessage = "讲题配置已更改，请重新发送问题"
                self.showToast(self.statusMessage)
                return
            }
            self.submitReadyQuestion(trimmed, draftAtSend: draftAtSend, access: access)
        }
    }

    private func cancelPendingSubmission() {
        pendingSubmissionID = nil
        pendingSubmission?.cancel()
        pendingSubmission = nil
    }

    private func submitReadyQuestion(_ trimmed: String, draftAtSend: String, access: (profile: AIServiceProfile, apiKey: String)?) {
        // 检查用户是否已配置真实讲题服务（未配置则保留草稿并引导去 AI 设置，绝不伪造答案）
        guard let access else {
            if draftQuestionText.isEmpty { draftQuestionText = trimmed }
            needsModelSetup = true
            bannerErrorMessage = "尚未配置可用的 AI 讲题服务或 API Key，请前往 AI 设置完成配置，本轮问题已保留。"
            showToast(
                "尚未配置可用的 AI 讲题服务，请先完成配置",
                actionTitle: "去设置",
                action: { [weak self] in self?.onOpenAISettings?() },
                autoHideAfter: 6.0
            )
            uiStatus = .needsModelConfiguration
            statusMessage = "需先配置 AI 服务"
            return
        }

        needsModelSetup = false
        bannerErrorMessage = nil

        // 讲完后麦克风可能已回到 listening，历史重开则是 paused。两者都应开启独立新轮。
        let isAtCompletedEndOfTurn = state.branchStack.isEmpty
            && state.currentStep?.waitForStudent != true
            && !state.plan.steps.isEmpty
            && state.currentStepIndex >= state.plan.steps.count - 1
            && state.currentStepProgress >= 1.0 - 1e-6
            && state.shownHistory.contains { $0.stepID == state.currentStep?.stepID && $0.percent == 100 }

        // 判断是首次/新轮还是在播放、暂停、插话收音或未播完等待中途发起原图追问分支
        let isBranch = !state.plan.steps.isEmpty && !isAtCompletedEndOfTurn && (
            state.phase == .playing
            || state.phase == .paused
            || state.phase == .interrupted
            || state.phase == .waiting
            || state.phase == .answeringBranch
            || state.phase == .listening
            || state.phase == .transcribing
            || state.phase == .buffering
        )

        let submissionID = UUID()
        committedSubmissionToken = submissionID
        let newTurnID = UUID()
        lastSubmittedQuestionText = trimmed
        currentQuestionText = trimmed
        questionHistory.append(trimmed)

        let submitEffects = LessonReducer.reduce(
            state: &state,
            event: .submitQuestion(question: trimmed, newTurnID: newTurnID, isBranch: isBranch)
        )
        applyReducerEffects(submitEffects)

        // 仅在提交被受理后清空草稿框；若网络失败可一键重试或还原草稿
        if draftQuestionText == draftAtSend { draftQuestionText = "" }
        livePartialTranscript = ""
        preparedClipsByStepID.removeAll()
        preparedPlansByStepID.removeAll()
        stepTextNormalizationsByStepID.removeAll()
        currentTimelinePlan = nil
        currentFrame = nil
        activeStepMediaTime = 0

        var attachments = buildCurrentAttachments()
        if state.source.photoLayout != nil, !attachments.isEmpty {
            attachments[0].boardPosition = activeBackdropBoardRect
        }
        let requiresVision = state.source.directPhoto == true ||
            (!attachments.isEmpty && (activeBackdropImage != nil || originalQuestionImage != nil) && !state.source.kind.isBlank)
        pendingAttachmentsForActiveTurn = attachments
        activeTurnRequiresVision = requiresVision

        uiStatus = requiresVision ? .viewingProblem : .waitingForAnswer
        statusMessage = requiresVision ? "正在看题并构思讲解…" : "正在思考回答…"

        launchModelTurnStream(
            question: trimmed,
            endpoint: teachingEndpoint(for: access.profile),
            apiKey: access.apiKey,
            attachments: attachments,
            requiresVision: requiresVision,
            submissionToken: submissionID
        )
    }

    /// 失败后保留问题重试。
    public func retryLastQuestion() {
        guard !lastSubmittedQuestionText.isEmpty else { return }
        submitTextQuestion(lastSubmittedQuestionText)
    }

    /// 「修改上个问题」：把上一提问放回草稿框。
    public func editLastQuestion() {
        guard !lastSubmittedQuestionText.isEmpty else { return }
        draftQuestionText = lastSubmittedQuestionText
    }

    /// 手动点击「说完了」立刻提交当前转写。
    public func commitSpokenUtteranceNow() {
        if !voiceAdapter.commitCurrentUtteranceNow() {
            let text = livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                submitTextQuestion(text)
            }
        }
    }

    /// 当当前路由无法开启硬件 AEC 或教师主动点按时，立即本地停声停笔并切入收音。
    public func tapToInterruptAndAsk() {
        interrupt(reason: "教师点按追问")
        if isListening {
            voiceAdapter.tapToInterruptAndListen()
        } else {
            startLiveConversation()
        }
    }

    // MARK: - 3. 统一本地优先打断、暂停、继续、分支与步骤控制

    /// 统一打断入口（规范第 11.2 节：先在本机同步停声停笔并冻结检查点，再异步取消远端流）。
    public func interrupt(reason: String) {
        let mappedReason: LessonInterruptReason = reason.contains("语音") || reason.contains("插话")
            ? .voiceBargeIn
            : (reason.contains("拖") ? .startDragging : .tapPause)
        freezeCurrentFrameLocally(reason: mappedReason)
        if mappedReason == .voiceBargeIn {
            uiStatus = .listening
            statusMessage = "已打断，请继续提问"
        } else {
            uiStatus = .paused
            statusMessage = "已暂停（\(reason)）"
        }
    }

    /// 纯暂停：冻结当前媒体时间与笔尖，保留合法音频缓存，继续时从原位置接播。
    public func pause() {
        cancelPendingSubmission()
        audioEngine.pause()
        let frozenTime = audioEngine.currentMediaTime
        activeStepMediaTime = frozenTime
        let frame = currentFrame
        let effects = LessonReducer.reduce(
            state: &state,
            event: .interrupt(
                reason: .tapPause,
                sourceTurnID: state.identity.turnID,
                mediaTime: frozenTime,
                stepProgress: frame?.normalizedProgress ?? state.currentStepProgress,
                opProgresses: frame?.opProgresses ?? state.currentOpProgresses,
                heardText: frame?.heardSubtitleText ?? "",
                writtenText: frame?.writtenLineText ?? ""
            )
        )
        applyReducerEffects(effects)
        uiStatus = .paused
        statusMessage = "已暂停"
    }

    /// 从暂停或插话监听位置继续播放当前步（或若已播完则推进下一步）。
    public func resume() {
        guard state.phase == .paused
                || state.phase == .interrupted
                || state.phase == .waiting
                || state.phase == .listening
                || state.phase == .transcribing else { return }
        bannerErrorMessage = nil

        if let step = state.currentStep,
           let clip = preparedClipsByStepID[step.stepID],
           let plan = preparedPlansByStepID[step.stepID],
           activeStepMediaTime < clip.duration - 0.05 {
            state.phase = .playing
            let startAt = activeStepMediaTime
            let resumeToken = state.playbackToken
            currentTimelinePlan = plan
            Task { @MainActor [weak self] in
                guard let self, self.state.playbackToken == resumeToken, self.state.phase == .playing else { return }
                do {
                    try await self.audioEngine.play(clip: clip, startAt: startAt)
                    guard self.state.playbackToken == resumeToken, self.state.phase == .playing else { return }
                    self.updateTeachingStepStatus()
                } catch {
                    self.bannerErrorMessage = error.localizedDescription
                }
            }
            return
        }

        if state.phase == .listening || state.phase == .transcribing {
            state.phase = .paused
        }
        let effects = LessonReducer.reduce(state: &state, event: .resumeFromPause)
        applyReducerEffects(effects)
    }

    /// 弹出轻量悬浮提示，默认 3.5 秒后自动淡出（可选附带内联轻按钮如「重试 / 去设置」）。
    public func showToast(
        _ message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        autoHideAfter seconds: TimeInterval = 3.5
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        toastDismissTask?.cancel()
        toastMessage = trimmed
        toastActionTitle = actionTitle
        onToastAction = action
        let delayMs = max(500, Int(seconds * 1000))
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            if self?.toastMessage == trimmed {
                self?.toastMessage = nil
                self?.toastActionTitle = nil
                self?.onToastAction = nil
            }
        }
    }

    /// 手动关闭当前轻量悬浮提示。
    public func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
        toastActionTitle = nil
        onToastAction = nil
    }

    /// 结束本次讲题并释放全部音频、麦克风、网络与外屏资源（默认绝不自动修改原笔记）。
    public func endSession() {
        cancelPendingSubmission()
        guard isSessionActive || isPresented || (state.phase != .ended && state.phase != .idle) else { return }
        voiceStartTask?.cancel()
        voiceStartTask = nil
        attachmentPreEncodeTask?.cancel()
        attachmentPreEncodeTask = nil
        persistCurrentHistoryRecord()
        stopActivePlaybackAndStreaming(keepVoiceListening: false)
        voiceAdapter.stopContinuousVoice()
        voiceAdapter.endPlaybackOnlySession()
        audioEngine.stop(releaseSession: true)
        audioEngine.managesAudioSession = true
        geometryCoordinator?.detach()

        let effects = LessonReducer.reduce(state: &state, event: .endLesson)
        applyReducerEffects(effects)
        setExternalProjectionEnabled(false, userInitiated: false)
        userManuallyDisabledExternalProjection = false
        LessonExternalProjectionHub.shared.clear(windowID: windowID)

        isListening = false
        isConfirmingMaterial = false
        isPresented = false
        isSessionActive = false
        uiStatus = .awaitingMaterial
        statusMessage = "已结束本次讲题"
    }

    // MARK: - AI 讲题外接大屏纯净投屏控制

    /// 手动切换当前 AI 讲题会话是否投屏到外接大屏。
    public func toggleExternalProjection() {
        setExternalProjectionEnabled(!isExternalProjectionEnabled, userInitiated: true)
    }

    /// 显式开启或关闭当前 AI 讲题会话的外接投屏（遵循防泄漏与无缝恢复原则）。
    public func setExternalProjectionEnabled(_ enabled: Bool, userInitiated: Bool = false) {
        if userInitiated {
            userManuallyDisabledExternalProjection = !enabled
        }
        let external = ExternalDisplay.shared
        if enabled {
            guard external.isConnected else {
                isExternalProjectionEnabled = false
                return
            }
            isExternalProjectionEnabled = true
            pushFullPublicStateToProjectionHub()
            external.beginStandaloneLessonProjection(for: self)
        } else {
            let wasProjecting = isExternalProjectionEnabled || external.ownsStandaloneLessonProjection(self)
            isExternalProjectionEnabled = false
            LessonExternalProjectionHub.shared.clear(windowID: windowID)
            if wasProjecting {
                external.endStandaloneLessonProjection(for: self, resetAutoStartSuspension: !userInitiated)
            } else {
                external.clearLessonProjectionOverlay()
            }
        }
    }

    /// 根据外接显示器连接状态与用户「自动投屏」偏好同步 AI 讲题投屏状态（支持热插拔与会话启动自动接管）。
    public func syncExternalProjectionPreference(
        autoStart: Bool = InkBridgePreferencesStore.shared.autoEnterScreenSharingOnMirror
    ) {
        let external = ExternalDisplay.shared
        guard external.isConnected else {
            if isExternalProjectionEnabled {
                isExternalProjectionEnabled = false
                LessonExternalProjectionHub.shared.clear(windowID: windowID)
            }
            return
        }
        guard isSessionActive, !isConfirmingMaterial else { return }
        // 若用户刚在笔记中手动暂停投屏（automaticStartSuspended == true 且当前未在投屏），
        // 自动投屏应尊重用户意愿不反抢外接屏；用户主动点「投屏」（userInitiated: true）仍可随时开启。
        let canAutoProject = external.isShowing || external.canStartAutomatically
        if autoStart && canAutoProject && !userManuallyDisabledExternalProjection && !isExternalProjectionEnabled {
            setExternalProjectionEnabled(true, userInitiated: false)
        } else if isExternalProjectionEnabled {
            pushFullPublicStateToProjectionHub()
            external.beginStandaloneLessonProjection(for: self)
        }
    }

    public func toggleMicrophone() {
        if isListening {
            isMicMuted.toggle()
            statusMessage = isMicMuted ? "已关麦（仍可文字提问与听讲）" : "麦克风已恢复"
        } else {
            startLiveConversation()
        }
    }

    public func toggleMuteOutput() {
        isSoundMuted.toggle()
    }

    public func stepPrevious() {
        guard !state.plan.steps.isEmpty else { return }
        let target = max(0, state.currentStepIndex - 1)
        jumpToStep(index: target)
    }

    public func stepNext() {
        guard !state.plan.steps.isEmpty else { return }
        let target = min(state.plan.steps.count - 1, state.currentStepIndex + 1)
        jumpToStep(index: target)
    }

    public func replayCurrentStep() {
        guard !state.plan.steps.isEmpty else { return }
        jumpToStep(index: state.currentStepIndex)
    }

    public func replayFullTurn() {
        guard !state.plan.steps.isEmpty else { return }
        jumpToStep(index: 0)
    }

    public func returnToParentBranch() {
        stopActivePlaybackAndStreaming(keepVoiceListening: isListening)
        let effects = LessonReducer.reduce(state: &state, event: .returnToParentBranch)
        applyReducerEffects(effects)
        refreshFrozenFrameFromState()
        uiStatus = .paused
        statusMessage = "已返回上一层问题，点继续即可接讲"
    }

    public func returnToMainline() {
        stopActivePlaybackAndStreaming(keepVoiceListening: isListening)
        let effects = LessonReducer.reduce(state: &state, event: .returnToMainline)
        applyReducerEffects(effects)
        refreshFrozenFrameFromState()
        uiStatus = .paused
        statusMessage = "已回到主线原题，点继续即可从原进度接讲"
    }

    /// 回到上一板（仅恢复本课临时状态，绝不触动用户原笔记）。
    public func goToPreviousBoard() {
        guard let prev = previousBoardStates.popLast() else { return }
        stopActivePlaybackAndStreaming(keepVoiceListening: isListening)
        restoreFromCheckpoint(prev, plan: state.plan)
        uiStatus = .paused
        statusMessage = "已回到上一板"
    }

    /// 清空本次演示层临时对象与临时批注（保留原题与用户手写）。
    public func clearCurrentDemo() {
        if let cp = state.lastCheckpoint {
            previousBoardStates.append(cp)
        }
        stopActivePlaybackAndStreaming(keepVoiceListening: isListening)
        let removableIDs = state.objects.values.filter { $0.origin == .aiTemporary }.map(\.objectID)
        for id in removableIDs {
            state.objects.removeValue(forKey: id)
            state.partialInks.removeValue(forKey: id)
        }
        state.objectOrder.removeAll { removableIDs.contains($0) }
        state.visiblePoints = state.originalPoints
        state.shownHistory.removeAll()
        state.plan.steps.removeAll()
        state.currentStepIndex = 0
        state.currentStepProgress = 0
        state.currentOpProgresses = []
        state.persistentSyncVisuals.removeAll()
        state.formulaDockItems.removeAll()
        state.objectGroups.removeAll()
        state.activeLassoOverlay = nil
        state.stepBaseObjects = nil
        state.stepBaseVisiblePoints = nil
        state.stepBaseSyncVisuals = nil
        state.sceneRevision += 1
        liveStreamingDraftText = ""
        isStreamingNextBeat = false
        teacherAnnotationDrawing = PKDrawing()
        currentFrame = nil
        currentTimelinePlan = nil
        currentSnapshot = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: showSubtitles)
        publishExternalSnapshot()
        uiStatus = .ready
        statusMessage = "已清空本次演示"
    }

    // MARK: - 4. 图文双向点选反查

    /// 点击右栏公式/符号：暂停播放并只突出左图对应对象；再次点击同一符号恢复对比。
    public func selectLineReference(at utf16Offset: Int, stepIndex: Int) {
        guard stepIndex >= 0 && stepIndex < state.plan.steps.count else { return }
        let step = state.plan.steps[stepIndex]
        let plan = preparedPlansByStepID[step.stepID] ?? LessonTimelineEngine.planStep(step, clip: nil)
        guard let hit = LessonReferenceResolver.referenceAtLineOffset(utf16Offset: utf16Offset, in: plan.references) else {
            return
        }
        if state.phase == .playing {
            audioEngine.pause()
        }
        let effects = LessonReducer.reduce(state: &state, event: .selectReference(key: hit.key))
        applyReducerEffects(effects)

        // 若绑定了动态二维几何，联动高亮其对象
        if let geom = geometryCoordinator {
            if state.selectedReferenceKey != nil {
                geom.setFocus(objectIDs: hit.targetID.map { [$0] } ?? hit.pointNames)
            } else {
                geom.setFocus(objectIDs: [])
            }
        }

        let evalTime = (stepIndex == state.currentStepIndex) ? activeStepMediaTime : plan.duration
        let frame = LessonTimelineEngine.frame(
            at: max(evalTime, 0.01),
            plan: plan,
            step: step,
            sceneState: state,
            selectedReferenceKey: state.selectedReferenceKey,
            showSubtitles: showSubtitles
        )
        currentFrame = frame
        currentSnapshot = frame.presentationSnapshot
        publishExternalSnapshot()
        pointingAtTargets = state.selectedReferenceKey != nil ? [hit.targetID.map { "#\($0)" } ?? hit.label] : []
    }

    /// 题图与独立示意图分区后，点击题图只指向原题，避免选到演示板上恰好同位置的对象。
    func tapSourceImage(at uv: LessonPoint) {
        guard let frame = activeBackdropBoardRect, uv.isFinite,
              (0...1).contains(uv.x), (0...1).contains(uv.y) else { return }
        let p = LessonPoint(x: frame.x + uv.x * frame.width, y: frame.y + uv.y * frame.height)
        if let anchor = state.source.anchors.filter({ !$0.needsUserConfirmation })
            .min(by: { $0.boardPoint.distance(to: p) < $1.boardPoint.distance(to: p) }),
           anchor.boardPoint.distance(to: p) <= 12 {
            pointingAtTargets = [anchor.name]
        } else {
            pointingAtTargets = ["sourceUV:[\((uv.x * 10000).rounded() / 10000),\((uv.y * 10000).rounded() / 10000)]"]
        }
        statusMessage = "已指向原题位置，可直接追问"
    }

    /// 点击左图坐标：反查右栏对应引用并设为下一轮追问的 `pointingAt` 目标。
    public func tapBoardPoint(_ boardPoint: LessonPoint, sourceUV: LessonPoint? = nil) {
        let index = LessonReducer.buildSceneIndex(from: state)
        let activeRefs = currentTimelinePlan?.references ?? []
        let pick = LessonReferenceResolver.pickAtBoardPoint(boardPoint, in: index, references: activeRefs)

        if let firstRef = pick.matchedReferences.first {
            if state.phase == .playing { audioEngine.pause() }
            let effects = LessonReducer.reduce(state: &state, event: .selectReference(key: firstRef.key))
            applyReducerEffects(effects)
            if let plan = currentTimelinePlan, let step = state.currentStep {
                let frame = LessonTimelineEngine.frame(
                    at: max(activeStepMediaTime, 0.01),
                    plan: plan,
                    step: step,
                    sceneState: state,
                    selectedReferenceKey: state.selectedReferenceKey,
                    showSubtitles: showSubtitles
                )
                currentFrame = frame
                currentSnapshot = frame.presentationSnapshot
                publishExternalSnapshot()
            }
            pointingAtTargets = [firstRef.targetID.map { "#\($0)" } ?? firstRef.label]
            statusMessage = "已选中 \(firstRef.label)，可直接追问"
        } else if let firstObj = pick.objectIDs.first {
            pointingAtTargets = ["#\(firstObj)"]
            statusMessage = "已指向 #\(firstObj)，可直接追问"
        } else if let firstPt = pick.matchedPointNames.first {
            pointingAtTargets = [firstPt]
            statusMessage = "已指向点 \(firstPt)"
        } else if state.source.photoLayout != nil, let sourceUV {
            // 同一位置优先选择已画对象和引用。空白处仅在实际命中题图时按图片坐标追问。
            tapSourceImage(at: sourceUV)
        }
    }

    /// 复位动态二维几何到原题初始值（零网络请求）。
    public func resetGeometryToOriginal() {
        geometryCoordinator?.resetToOriginal()
        geometryExplorationNote = nil
        statusMessage = "已回到原题图形"
    }

    // MARK: - 5. 历史恢复、静态 SVG 导出与保留落盘

    /// 从持久化历史检查点恢复（默认暂停，绝不自动联网或自动开麦）。
    public func restoreFromHistory(recordID: UUID) {
        guard let record = historyStore.loadRecord(id: recordID) else {
            bannerErrorMessage = "未找到对应的讲题历史记录。"
            return
        }
        stopActivePlaybackAndStreaming(keepVoiceListening: false)
        activeRecordID = record.id
        showingOriginalSourceOnly = false
        teachingStyle = record.teachingStyle
        questionHistory = record.questionHistory
        previousBoardStates.removeAll()
        preparedClipsByStepID.removeAll()
        preparedPlansByStepID.removeAll()
        stepTextNormalizationsByStepID.removeAll()

        attachmentPreEncodeTask?.cancel()
        attachmentPreEncodeTask = nil
        cachedAttachmentKey = nil
        cachedAttachments = []
        pendingAttachmentsForActiveTurn = []
        stagingDraft = nil
        stagingExtraAttachments = []
        stagingEditableAnchors = []
        stagingAnchorResult = nil
        stagingRotationDegrees = 0
        stagingAttachMode = .composite
        turnHistory.removeAll()
        pointingAtTargets = []
        originalQuestionImage = nil
        originalPhotoData = nil
        questionTextImage = nil
        let source = record.checkpoint.source
        preparedPhotoSourceID = source.kind == .photoAttachment ? source.sourceID : nil
        let identity = LessonSessionIdentity(windowID: state.identity.windowID, lessonID: record.checkpoint.lessonID)
        state = LessonState(identity: identity, source: source, teachingStyle: teachingStyle)
        if let imgData = record.backdropJPEGData, let img = UIImage(data: imgData) {
            if source.kind == .photoAttachment {
                originalQuestionImage = img
                originalPhotoData = imgData
                if source.photoLayout == .vectorBoard {
                    activeBackdropImage = nil
                } else {
                    // 旧记录的图元依赖原照坐标，回看时保留旧布局。
                    let photo = LessonPhotoPresentation(original: img, source: source)
                    questionTextImage = photo.statement
                    activeBackdropImage = photo.figure
                }
            } else {
                activeBackdropImage = img
            }
            activeBackdropBoardRect = activeBackdropImage.map {
                Self.fittedBackdropRect(image: $0, in: record.backdropBoardRect ?? source.sourceImagePosition)
            }
            stagingDraft = LessonMaterialDraft(source: source, compositeImageData: imgData)
            stagingEditedSummary = source.summary
            preEncodeAttachmentsInBackground()
        } else {
            activeBackdropImage = nil
            activeBackdropBoardRect = nil
        }

        configureGeometryBridge(spec: record.geometrySpec, state: record.geometryState)
        restoreFromCheckpoint(record.checkpoint, plan: record.plan)
        if let question = questionHistory.last {
            currentQuestionText = question
            lastSubmittedQuestionText = question
            turnHistory = [LessonPreviousTurnSummary(
                question: question, heardSummary: state.shownHistory.suffix(6).map(\.say).joined(separator: " "))]
        }
        publishQuestionImages()

        isPresented = true
        isSessionActive = true
        isConfirmingMaterial = false
        uiStatus = .paused
        statusMessage = "已恢复上次讲解进度（默认暂停，点击继续或重播）"
    }

    /// 导出当前公开画面的静态离线 SVG（零脚本、零外链、零未公开步骤）。
    public func exportCurrentStaticSVG() -> String {
        if cachedBackdropURI == nil, let jpeg = backdropJPEG() {
            cachedBackdropURI = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
        }
        let backdropURI = cachedBackdropURI
        let cleanSnap = LessonPresentationSnapshot(
            lessonID: currentSnapshot.lessonID,
            sceneRevision: currentSnapshot.sceneRevision,
            title: currentSnapshot.title,
            boardSize: currentSnapshot.boardSize,
            visibleObjects: currentSnapshot.visibleObjects,
            visibleVertexLabels: currentSnapshot.visibleVertexLabels,
            penTips: [],
            activeHighlights: currentSnapshot.activeHighlights,
            revealedLines: currentSnapshot.revealedLines,
            publicSubtitle: nil
        )
        return LessonSVGExporter.exportStaticSVG(
            from: cleanSnap,
            options: LessonSVGExporter.ExportOptions(
                includeBoardLines: !cleanSnap.revealedLines.isEmpty,
                includeHighlights: true,
                authorizedCroppedBackdropDataURI: backdropURI,
                backdropRect: activeBackdropBoardRect
            )
        )
    }

    /// 请求「保留」确认：生成幂等 `saveID` 的 `LessonSavePayload` 并交给宿主原子写回原页/原层或新建笔记。
    public func requestSave(mode: LessonSaveTargetMode) {
        guard !isSaving else { return }
        guard let commitHandler = onCommitSave else {
            saveFeedbackMessage = "当前视图未挂接保存通道，可使用导出 SVG。"
            return
        }

        isSaving = true
        saveFeedbackMessage = nil
        pendingRetrySaveMode = nil

        let saveID = lastSubmittedSaveID ?? UUID()
        lastSubmittedSaveID = saveID
        let payload = LessonSavePayloadBuilder.buildPayload(
            saveID: saveID,
            mode: mode,
            snapshot: currentSnapshot,
            source: state.source,
            backdropImage: activeBackdropImage,
            backdropBoardRect: activeBackdropBoardRect,
            teacherAnnotationDrawing: teacherAnnotationDrawing,
            geometrySpec: geometryCoordinator?.spec,
            geometryState: geometryCoordinator?.confirmedState,
            includeHighlightsInSnapshot: false,
            title: state.plan.steps.first?.title ?? (stagingEditedSummary.isEmpty ? "AI 讲题" : String(stagingEditedSummary.prefix(24))),
            summary: state.source.summary.isEmpty ? stagingEditedSummary : state.source.summary
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await commitHandler(payload)
            self.isSaving = false
            switch result {
            case .success(let message):
                self.lastSubmittedSaveID = nil
                self.pendingRetrySaveMode = nil
                self.saveFeedbackMessage = message
                // 写回成功的临时对象升级为已保留只读对象，AI 后续不得自动删除
                let retainedIDs = self.currentSnapshot.visibleObjects
                    .filter { $0.origin == .aiTemporary }
                    .map(\.objectID)
                let effects = LessonReducer.reduce(state: &self.state, event: .retainTemporaryObjects(objectIDs: retainedIDs))
                self.applyReducerEffects(effects)
                self.persistCurrentHistoryRecord()
            case .failure(let error):
                // 失败保留 saveID 供幂等重试，不做无关清理
                self.pendingRetrySaveMode = mode
                self.uiStatus = .savePendingRetry
                self.saveFeedbackMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 内部管线：锚点识别、模型流式驱动、音频回调与历史保存

    private func configureAudioAndVoiceCallbacks() {
        // 单引擎单会话：将墨页内置 RealtimeAudioEngine 共享给讲题语音播放引擎，彻底杜绝双引擎冲突与路由杀停
        audioEngine.attachSharedRealtimeEngine(voiceAdapter.sharedRealtimeEngine)

        audioEngine.onMediaTimeTick = { [weak self] clipID, mediaTime, duration, _ in
            guard let self else { return }
            self.handleAudioMediaTick(clipID: clipID, mediaTime: mediaTime, duration: duration)
        }
        audioEngine.onSpokenCharacterRange = { [weak self] clipID, utf16Range, mediaTime in
            guard let self else { return }
            self.handleLiveSpokenCharacterRange(clipID: clipID, spokenUTF16Range: utf16Range, mediaTime: mediaTime)
        }
        audioEngine.onClipCompleted = { [weak self] clipID, _ in
            guard let self else { return }
            self.handleAudioClipCompleted(clipID: clipID, honorPauseAfterMs: true)
        }
        audioEngine.onPlaybackActivityChanged = { [weak self] isAudible in
            guard let self else { return }
            self.voiceAdapter.setTeacherPlaybackState(
                isSpeaking: isAudible,
                spokenText: isAudible ? self.state.currentStep?.say : nil
            )
        }
        audioEngine.onSilentBoardFallback = { [weak self] in
            self?.showToast("暂时无法播放声音，本步将静音继续板书")
        }
        audioEngine.onInterrupted = { [weak self] reason in
            guard let self else { return }
            if reason.contains("路由") || reason.contains("设备") {
                self.showToast("音频设备已切换，讲题自动继续")
                return
            }
            self.interrupt(reason: reason)
        }

        voiceAdapter.onRouteAutoRecovered = { [weak self] notice in
            guard let self else { return }
            self.showToast(notice, autoHideAfter: 2.5)
        }

        voiceAdapter.onMicLevelChanged = { [weak self] level in
            self?.micLevel = level
        }
        voiceAdapter.onCapabilitiesChanged = { [weak self] hasAEC, needsTap in
            self?.hasHardwareAEC = hasAEC
            self?.requiresTapToInterrupt = needsTap
        }
        voiceAdapter.onPartialTranscript = { [weak self] partial in
            guard let self else { return }
            self.livePartialTranscript = partial
            if !partial.isEmpty && self.state.phase == .listening {
                self.uiStatus = .transcribing
                self.statusMessage = "正在识别：\(String(partial.prefix(18)))"
            }
        }
        voiceAdapter.onBargeInDetected = { [weak self] preRollText in
            guard let self else { return }
            self.interrupt(reason: "学生语音插话")
            if let preRollText, !preRollText.isEmpty {
                self.livePartialTranscript = preRollText
            }
        }
        voiceAdapter.onFinalUtterance = { [weak self] utterance in
            guard let self else { return }
            self.livePartialTranscript = ""
            let clean = utterance.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                self.uiStatus = .paused
                self.statusMessage = "未听清提问，点继续或再说一次"
                return
            }
            self.submitTextQuestion(clean)
        }
        voiceAdapter.onSessionPausedBySystem = { [weak self] reason in
            guard let self else { return }
            if reason.contains("路由") || reason.contains("设备") {
                self.showToast("音频路由已切换，已自动继续")
                return
            }
            self.isListening = false
            self.audioEngine.managesAudioSession = true
            self.interrupt(reason: reason)
            self.showToast(reason)
            self.persistCurrentHistoryRecord()
        }
        voiceAdapter.onGiveWayToRecording = { [weak self] reason in
            guard let self else { return }
            self.isListening = false
            self.audioEngine.managesAudioSession = true
            self.interrupt(reason: reason)
            self.showToast(reason)
            self.persistCurrentHistoryRecord()
        }
        voiceAdapter.onError = { [weak self] msg in
            guard let self else { return }
            self.showToast(msg)
            self.statusMessage = "语音识别异常，可使用键盘提问"
        }
    }

    private func syncSettingsFromStore() {
        let store = serviceStore
        let binding = store.bindings.teaching
        audioEngine.allowPaidCloudTTS = store.bindings.realtimeVoice.allowPaidCloudTTS
        speechRate = binding.speechRate
        showSubtitles = binding.showSubtitlesOnExternalDisplay
        boardLayoutMode = binding.defaultBoardLayout
        gradeLevel = Self.mapGradeLevel(binding.defaultGradeLevel)
        canvasTheme = Self.mapCanvasTheme(binding.canvasTheme)
        voiceAdapter.updateOptions(LessonVoiceSessionOptions(binding: binding))
        syncVoiceContextHints()
    }

    private func syncArchivedBoardCheckpoints() {
        guard !state.archivedBoardCheckpoints.isEmpty else { return }
        let existingRevisions = Set(previousBoardStates.map(\.sceneRevision))
        for cp in state.archivedBoardCheckpoints where !existingRevisions.contains(cp.sceneRevision) {
            previousBoardStates.append(cp)
        }
        if previousBoardStates.count > 12 {
            previousBoardStates = Array(previousBoardStates.suffix(12))
        }
    }

    private func beginNewPhotoProblem() {
        if !state.shownHistory.isEmpty { persistCurrentHistoryRecord() }
        let identity = LessonSessionIdentity(windowID: state.identity.windowID, lessonID: UUID())
        activeRecordID = identity.lessonID
        preparedPhotoSourceID = nil
        state = LessonState(identity: identity, source: .blank(), teachingStyle: teachingStyle)
        currentSnapshot = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false)
        turnHistory.removeAll()
        questionHistory.removeAll()
        previousBoardStates.removeAll()
        lastSubmittedQuestionText = ""
        currentQuestionText = ""
        pendingAttachmentsForActiveTurn = []
        committedSubmissionToken = nil
        preparedClipsByStepID.removeAll()
        preparedPlansByStepID.removeAll()
        stepTextNormalizationsByStepID.removeAll()
    }

    private func cancelPhotoAnalysis() {
        anchorTask?.cancel()
        anchorTask = nil
        isRecognizingAnchors = false
        cancelPendingSubmission()
    }

    private func setSourcePreview(_ image: UIImage, data: Data?, source: LessonSource) {
        let upright = Self.rotatedImage(image, degrees: 0)
        let isPhoto = source.kind == .photoAttachment
        originalQuestionImage = isPhoto ? upright : nil
        originalPhotoData = isPhoto && image.imageOrientation == .up ? data : nil
        questionTextImage = nil
        activeBackdropImage = upright
        activeBackdropBoardRect = Self.fittedBackdropRect(image: upright, in: source.sourceImagePosition)
    }

    private var shouldPublishToExternalHub: Bool {
        if userManuallyDisabledExternalProjection { return false }
        return isExternalProjectionEnabled || !ExternalDisplay.shared.isConnected || ExternalDisplay.shared.isShowing
    }

    private func publishQuestionImages() {
        guard shouldPublishToExternalHub else { return }
        // 对已归正的相册/相机题图直接复用已有图像数据。分离后的插图只在换图时编码一次。
        let imageData: Data?
        if let image = activeBackdropImage, image === originalQuestionImage, let originalPhotoData {
            imageData = originalPhotoData
        } else {
            imageData = activeBackdropImage?.pngData()
        }
        LessonExternalProjectionHub.shared.updateBackdrop(
            windowID: windowID, pngData: imageData, boardRect: activeBackdropBoardRect
        )
        LessonExternalProjectionHub.shared.updateQuestionTextImage(windowID: windowID, image: questionTextImage)
    }

    private func pushFullPublicStateToProjectionHub() {
        let hub = LessonExternalProjectionHub.shared
        hub.update(
            windowID: windowID,
            snapshot: currentSnapshot,
            showSubtitles: showSubtitles && serviceStore.bindings.teaching.showSubtitlesOnExternalDisplay
        )
        publishQuestionImages()
        hub.updateDisplayStyle(windowID: windowID, canvasTheme: canvasTheme, boardLayoutMode: boardLayoutMode)
        hub.updateTeacherAnnotation(windowID: windowID, drawing: teacherAnnotationDrawing)
        hub.updateOriginalSourceMode(
            windowID: windowID,
            showingOriginalOnly: showingOriginalSourceOnly,
            originalImage: showingOriginalSourceOnly ? (originalQuestionImage ?? activeBackdropImage) : nil,
            normalizedViewport: originalQuestionNormalizedViewport
        )
        syncGeometrySnapshotProjectionIfActive()
    }

    private func syncTeacherAnnotationProjectionIfActive() {
        guard isSessionActive, !isConfirmingMaterial, shouldPublishToExternalHub else { return }
        let hub = LessonExternalProjectionHub.shared
        if hub.activeWindowID != windowID {
            publishExternalSnapshot()
        }
        hub.updateTeacherAnnotation(windowID: windowID, drawing: teacherAnnotationDrawing)
    }

    private func syncOriginalSourceProjectionIfActive() {
        guard isSessionActive, !isConfirmingMaterial, shouldPublishToExternalHub else { return }
        let hub = LessonExternalProjectionHub.shared
        if hub.activeWindowID != windowID {
            publishExternalSnapshot()
        }
        hub.updateOriginalSourceMode(
            windowID: windowID,
            showingOriginalOnly: showingOriginalSourceOnly,
            originalImage: showingOriginalSourceOnly ? (originalQuestionImage ?? activeBackdropImage) : nil,
            normalizedViewport: originalQuestionNormalizedViewport
        )
    }

    private func syncDisplayStyleProjectionIfActive() {
        guard isSessionActive, !isConfirmingMaterial, shouldPublishToExternalHub else { return }
        LessonExternalProjectionHub.shared.updateDisplayStyle(
            windowID: windowID,
            canvasTheme: canvasTheme,
            boardLayoutMode: boardLayoutMode
        )
    }

    private func syncGeometrySnapshotProjectionIfActive() {
        guard isSessionActive, !isConfirmingMaterial, shouldPublishToExternalHub else { return }
        guard let coord = geometryCoordinator else {
            LessonExternalProjectionHub.shared.updateGeometrySnapshot(windowID: windowID, image: nil)
            return
        }
        let targetWindowID = windowID
        Task { @MainActor [weak self, weak coord] in
            guard let self, let coord, self.geometryCoordinator === coord, self.shouldPublishToExternalHub else { return }
            let image = await coord.captureConfirmedSnapshot(timeout: 0.6)
            guard self.geometryCoordinator === coord, self.isSessionActive, self.shouldPublishToExternalHub else { return }
            LessonExternalProjectionHub.shared.updateGeometrySnapshot(windowID: targetWindowID, image: image)
        }
    }

    private func backdropJPEG() -> Data? {
        if cachedBackdropJPEG == nil {
            cachedBackdropJPEG = activeBackdropImage?.jpegData(compressionQuality: 0.85)
        }
        return cachedBackdropJPEG
    }

    private func historyPhotoData() -> Data? {
        guard let originalQuestionImage else { return backdropJPEG() }
        if originalPhotoData == nil { originalPhotoData = originalQuestionImage.jpegData(compressionQuality: 0.88) }
        return originalPhotoData
    }

    /// 使用真正呈现像素的区域作为模型、识别锚点、投屏和历史回放共同的图像坐标。
    private static func fittedBackdropRect(image: UIImage, in frame: LessonRect?) -> LessonRect {
        LessonLetterboxMapping(
            imageSize: LessonSize(width: image.size.width, height: image.size.height),
            contentFrame: frame ?? LessonRect(x: 24, y: 24, width: 502, height: 500)
        ).fittedImageRect
    }

    private func refreshStagingPreviewImage() {
        guard let draft = stagingDraft,
              let data = draft.primaryPreviewData(for: stagingAttachMode),
              let rawImg = UIImage(data: data) else {
            return
        }
        let rotated = Self.rotatedImage(rawImg, degrees: stagingRotationDegrees)
        setSourcePreview(rotated, data: stagingRotationDegrees == 0 ? data : nil, source: draft.source)
        stagingAnchorResult = nil
        stagingEditableAnchors = []
    }

    private func runStagingAnchorRecognition() {
        cancelPhotoAnalysis()
        guard let draft = stagingDraft, draft.source.kind != .photoAttachment, let img = activeBackdropImage else {
            stagingAnchorResult = nil
            stagingEditableAnchors = []
            return
        }
        isRecognizingAnchors = true
        anchorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.isRecognizingAnchors = false } }
            do {
                let result = try await LessonAnchorRecognizer.recognize(image: img)
                guard !Task.isCancelled, self.stagingDraft?.source.sourceID == draft.source.sourceID,
                      self.stagingDraft?.source.kind != .photoAttachment else { return }
                self.stagingAnchorResult = result
                if self.stagingEditedSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !result.fullText.isEmpty {
                    self.stagingEditedSummary = String(result.fullText.prefix(240))
                }
                self.stagingEditableAnchors = result.candidates.map { cand in
                    EditableStagingAnchor(
                        id: cand.id,
                        name: cand.name,
                        sourceUV: cand.sourceUV,
                        confidence: cand.confidence,
                        isAlreadyLabeledInPhoto: cand.isAlreadyLabeledInPhoto,
                        needsUserConfirmation: cand.needsUserConfirmation,
                        isConfirmedByUser: !cand.needsUserConfirmation
                    )
                }
                if self.isConfirmingMaterial && self.stagingEditableAnchors.contains(where: \.needsUserConfirmation) {
                    self.uiStatus = .anchorConfirmationNeeded
                    self.statusMessage = "检测到待确认字母锚点，可拖动微调或直接开始"
                }
            } catch {
                // Vision 识别失败不阻塞讲题，保留图片与用户手填题面
            }
        }
    }

    private func freezeMaterialIntoState(_ draft: LessonMaterialDraft, extraSummary: String) {
        var source = draft.source
        if source.kind == .photoAttachment {
            // 视觉模型直接读取整张题图，手填补充条件单独保留。底图只显示模型提供的矢量对象。
            source.summary = extraSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            source.ocrText = nil
            source.directPhoto = true
            source.photoLayout = .vectorBoard
            source.photoFigureUV = nil
            source.photoProblemUV = nil
            activeBackdropImage = nil
            activeBackdropBoardRect = nil
            questionTextImage = nil
            source.hasExistingPhotoLabels = false
            source.transform = nil
            let mapping = originalQuestionImage.map { image in
                LessonLetterboxMapping(
                    imageSize: LessonSize(width: image.size.width, height: image.size.height),
                    contentFrame: Self.fittedBackdropRect(image: image, in: nil)
                )
            }
            source.anchors = source.anchors.compactMap { candidate in
                guard candidate.origin == .userConfirmed || candidate.origin == .problem else { return nil }
                var anchor = candidate
                if let uv = candidate.sourceUV, let p = mapping?.boardPoint(fromSourceUV: uv) { anchor.boardPoint = p }
                anchor.isAlreadyLabeledInPhoto = false
                return anchor
            }
        } else {
            if !extraSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                source.summary = extraSummary
            }
            if let ocr = stagingAnchorResult?.fullText, !ocr.isEmpty { source.ocrText = ocr }
        }
        source.sourceImagePosition = activeBackdropBoardRect

        // 将经核对的 OwlLuna.EditableStagingAnchor 映射到 InkBridgeKit.LessonAnchorCandidate（等比 letterbox）
        if let img = activeBackdropImage, let boardRect = activeBackdropBoardRect {
            let letterbox = LessonLetterboxMapping(
                imageSize: LessonSize(width: Double(max(1, img.size.width)), height: Double(max(1, img.size.height))),
                contentFrame: boardRect
            )
            source.transform?.boardLetterbox = letterbox
            var kitAnchors: [InkBridgeKit.LessonAnchorCandidate] = []
            for a in stagingEditableAnchors {
                let originalUV = LessonPoint(x: Double(a.sourceUV.x), y: Double(a.sourceUV.y))
                let uv = originalUV
                if let boardPt = letterbox.boardPoint(fromSourceUV: uv) {
                    kitAnchors.append(InkBridgeKit.LessonAnchorCandidate(
                        name: a.name,
                        boardPoint: boardPt,
                        sourceUV: uv,
                        origin: a.isConfirmedByUser ? .userConfirmed : .ocr,
                        confidence: a.confidence,
                        isAlreadyLabeledInPhoto: a.isAlreadyLabeledInPhoto,
                        needsUserConfirmation: a.needsUserConfirmation
                    ))
                }
            }
            if !kitAnchors.isEmpty {
                source.anchors = kitAnchors
                source.hasExistingPhotoLabels = kitAnchors.contains(where: \.isAlreadyLabeledInPhoto)
            } else {
                source.anchors = source.anchors.compactMap { candidate in
                    var anchor = candidate
                    guard let original = anchor.sourceUV else { return anchor }
                    guard let point = letterbox.boardPoint(fromSourceUV: original) else { return nil }
                    anchor.boardPoint = point
                    return anchor
                }
            }
        }

        let effects = LessonReducer.reduce(state: &state, event: .freezeSource(source, initialObjects: []))
        applyReducerEffects(effects)

        publishQuestionImages()
    }

    private func currentAttachmentCacheKey() -> AttachmentCacheKey? {
        guard let draft = stagingDraft else { return nil }
        return AttachmentCacheKey(
            sourceID: draft.source.sourceID,
            mode: stagingAttachMode,
            rotationDegrees: stagingRotationDegrees,
            extraIDs: stagingExtraAttachments.map(\.id)
        )
    }

    /// 选题/旋转/切模式后立即在后台线程预缩放并预编码 JPEG 附件，避免提交首轮或追问时阻塞主线程。
    private func preEncodeAttachmentsInBackground() {
        attachmentPreEncodeTask?.cancel()
        guard let draft = stagingDraft, let key = currentAttachmentCacheKey() else {
            cachedAttachmentKey = nil
            cachedAttachments = []
            return
        }
        if cachedAttachmentKey == key && !cachedAttachments.isEmpty { return }
        let mode = stagingAttachMode
        let isPhoto = draft.source.kind == .photoAttachment
        let rotation = stagingRotationDegrees
        let boardRect = activeBackdropBoardRect
        let extras = stagingExtraAttachments.map { ($0.label, $0.data) }
        let compositeData = draft.compositeImageData ?? draft.primaryPreviewData(for: .composite)
        let inkData = draft.inkOnlyImageData ?? draft.primaryPreviewData(for: .inkOnly)
        let fullViewportData = draft.fullViewportImageData ?? draft.primaryPreviewData(for: .fullViewport)
        let dualInkData = draft.inkOnlyImageData
        let dualBackdropData = draft.backdropImageData ?? draft.fullViewportImageData
        let dualFallbackData = draft.compositeImageData

        attachmentPreEncodeTask = Task { @MainActor [weak self] in
            let encoded = await Task.detached(priority: .userInitiated) {
                Self.encodeAttachmentSet(
                    isPhoto: isPhoto,
                    mode: mode,
                    rotationDegrees: rotation,
                    boardRect: boardRect,
                    compositeData: compositeData,
                    inkData: inkData,
                    fullViewportData: fullViewportData,
                    dualInkData: dualInkData,
                    dualBackdropData: dualBackdropData,
                    dualFallbackData: dualFallbackData,
                    extras: extras
                )
            }.value
            guard let self, !Task.isCancelled, self.currentAttachmentCacheKey() == key else { return }
            self.cachedAttachmentKey = key
            self.cachedAttachments = encoded
        }
    }

    private func buildCurrentAttachments() -> [LessonImageAttachment] {
        guard let draft = stagingDraft else { return [] }
        if let key = currentAttachmentCacheKey(),
           cachedAttachmentKey == key,
           !cachedAttachments.isEmpty {
            return cachedAttachments
        }
        let encoded = Self.encodeAttachmentSet(
            isPhoto: draft.source.kind == .photoAttachment,
            mode: stagingAttachMode,
            rotationDegrees: stagingRotationDegrees,
            boardRect: activeBackdropBoardRect,
            compositeData: draft.compositeImageData ?? draft.primaryPreviewData(for: .composite),
            inkData: draft.inkOnlyImageData ?? draft.primaryPreviewData(for: .inkOnly),
            fullViewportData: draft.fullViewportImageData ?? draft.primaryPreviewData(for: .fullViewport),
            dualInkData: draft.inkOnlyImageData,
            dualBackdropData: draft.backdropImageData ?? draft.fullViewportImageData,
            dualFallbackData: draft.compositeImageData,
            extras: stagingExtraAttachments.map { ($0.label, $0.data) }
        )
        cachedAttachmentKey = currentAttachmentCacheKey()
        cachedAttachments = encoded
        return encoded
    }

    private nonisolated static func encodeAttachmentSet(
        isPhoto: Bool,
        mode: LessonMaterialAttachMode,
        rotationDegrees: Int,
        boardRect: LessonRect?,
        compositeData: Data?,
        inkData: Data?,
        fullViewportData: Data?,
        dualInkData: Data?,
        dualBackdropData: Data?,
        dualFallbackData: Data?,
        extras: [(label: String, data: Data)]
    ) -> [LessonImageAttachment] {
        var list: [LessonImageAttachment] = []

        func encodeImageData(_ raw: Data?, role: String) -> LessonImageAttachment? {
            guard let raw, !raw.isEmpty else { return nil }
            if isPhoto {
                guard let image = UIImage(data: raw) else { return nil }
                // 首页已经对相机 / 相册做过一次整图归正，原样复用，避免细小角标在二次压缩时丢失。
                if rotationDegrees == 0, image.imageOrientation == .up,
                   let cg = image.cgImage, raw.starts(with: [0xff, 0xd8]) || raw.starts(with: [0x89, 0x50, 0x4e, 0x47]) {
                    return LessonImageAttachment(
                        role: role, mimeType: raw.first == 0x89 ? "image/png" : "image/jpeg",
                        data: raw, pixelWidth: cg.width, pixelHeight: cg.height, boardPosition: nil
                    )
                }
                let rotated = Self.rotatedImage(image, degrees: rotationDegrees)
                guard let jpeg = rotated.jpegData(compressionQuality: 0.91) else { return nil }
                return LessonImageAttachment(
                    role: role, mimeType: "image/jpeg", data: jpeg,
                    pixelWidth: Int(rotated.size.width * rotated.scale),
                    pixelHeight: Int(rotated.size.height * rotated.scale), boardPosition: nil
                )
            }
            if let img = UIImage(data: raw) {
                let rotated = Self.rotatedImage(img, degrees: rotationDegrees)
                let resized = Self.downscaledImage(rotated, maxDimension: 1400)
                if let jpeg = resized.jpegData(compressionQuality: 0.82) {
                    return LessonImageAttachment(
                        role: role,
                        mimeType: "image/jpeg",
                        data: jpeg,
                        pixelWidth: Int(resized.size.width),
                        pixelHeight: Int(resized.size.height),
                        boardPosition: boardRect
                    )
                }
            }
            return LessonImageAttachment(role: role, mimeType: "image/jpeg", data: raw, boardPosition: boardRect)
        }

        switch mode {
        case .composite:
            if let a = encodeImageData(compositeData, role: "composite") {
                list.append(a)
            }
        case .inkOnly:
            if let a = encodeImageData(inkData, role: "inkOnly") {
                list.append(a)
            }
        case .fullViewport:
            if let a = encodeImageData(fullViewportData, role: "fullViewport") {
                list.append(a)
            }
        case .dualAttachments:
            // 同时上传「手写笔迹图 + HTML/页面底图」双图对照
            if let ink = encodeImageData(dualInkData, role: "inkOnly") {
                list.append(ink)
            }
            if let bg = encodeImageData(dualBackdropData, role: "htmlBackdrop") {
                list.append(bg)
            }
            if list.isEmpty, let fallback = encodeImageData(dualFallbackData, role: "composite") {
                list.append(fallback)
            }
        }

        // 附加额外临时图片（上限 2 张以控制端点载荷）
        for extra in extras where list.count < 2 {
            if let att = encodeImageData(extra.data, role: extra.label),
               !list.contains(where: { $0.data == att.data }) {
                list.append(att)
            }
        }
        return list
    }

    private func teachingEndpoint(for profile: AIServiceProfile) -> LessonEndpointConfig {
        let store = serviceStore
        let model = store.resolvedTeachingModel(for: profile)

        let binding = store.bindings.teaching
        let outProtocol: LessonOutputProtocol
        switch binding.protocolPreference {
        case .auto: outProtocol = .auto
        case .toolCall: outProtocol = .toolCall
        case .jsonlStream: outProtocol = .jsonlStream
        }

        return LessonEndpointConfig.from(
            profile: profile,
            modelOverride: model,
            outputProtocol: outProtocol,
            teachingStyle: teachingStyle,
            boardLayoutPreference: Self.mapLayout(binding.defaultBoardLayout),
            allowPaidCloudTTS: store.bindings.realtimeVoice.allowPaidCloudTTS,
            thinkingEffort: binding.thinkingEffort
        )
    }

    private func launchModelTurnStream(
        question: String,
        endpoint: LessonEndpointConfig,
        apiKey: String,
        attachments: [LessonImageAttachment],
        requiresVision: Bool,
        submissionToken: UUID
    ) {
        activeStreamTask?.cancel()

        // 整理当前确认的动态二维几何观察值（原题条件 vs 探索值分离）
        var geomSummary: [String: String]? = nil
        if let geom = geometryCoordinator {
            var dict: [String: String] = [
                "sceneID": geom.spec.sceneID,
                "revision": "\(geom.confirmedState.revision)",
                "mode": geom.isExplorationDiverged ? "exploration" : "original"
            ]
            for (k, v) in geom.confirmedState.drivers.sorted(by: { $0.key < $1.key }) {
                dict["driver.\(k)"] = String(format: "%.3f", v)
            }
            if !geom.activeEvaluation.invalidatedGivenIDs.isEmpty {
                dict["invalidatedGivens"] = geom.activeEvaluation.invalidatedGivenIDs.sorted().joined(separator: ",")
            }
            geomSummary = dict
        }

        let boardNotes = teacherAnnotationDrawing.strokes.isEmpty
            ? (geometryExplorationNote ?? "")
            : "教师刚在左图手写添加了 \(teacherAnnotationDrawing.strokes.count) 笔批注。\(geometryExplorationNote ?? "")"

        let context = LessonPromptBuilder.buildContext(
            source: state.source,
            teachingStyle: teachingStyle,
            sceneRevision: state.sceneRevision,
            originalPoints: state.originalPoints,
            visiblePoints: state.visiblePoints,
            pointingAt: pointingAtTargets,
            visibleObjects: Array(state.objects.values),
            shownHistory: state.activeTurnIsBranch && state.shownHistory.isEmpty
                ? (state.branchStack.last?.shownHistory ?? []) : state.shownHistory,
            lastOpDescriptions: [],
            partialInks: Array(state.partialInks.values),
            boardNotes: boardNotes,
            geometrySummary: geomSummary,
            renderingErrors: state.renderingErrors,
            previousTurns: turnHistory,
            question: question
        )

        var request = LessonModelRequest(
            identity: state.identity,
            endpoint: endpoint,
            apiKey: apiKey,
            contextPayload: context,
            attachments: attachments,
            requiresVision: requiresVision,
            requiresOriginalPhoto: state.source.directPhoto == true,
            gradeLevel: gradeLevel
        )

        let client = modelClient
        let preparePhoto = state.source.photoLayout != nil && preparedPhotoSourceID != state.source.sourceID
            && !attachments.isEmpty && endpoint.capabilities.supportsVision && endpoint.capabilities.maxImageAttachments > 0
            && !state.activeTurnIsBranch
        if state.source.photoLayout == .vectorBoard && !preparePhoto {
            request.systemPrompt += """

            这是学生的新问题。先判断问题指向原题还是另一个概念，以本次问题为准，不要继续抄原题步骤。
            originalPoints 和 visiblePoints 是当前板图的精确坐标。照片仅供核对题意。指图可用 focus，作图用 anchors 和 ops，新增辅助线用虚线。
            lastOps 里的图形参数和点坐标共用同一个画板。ring 的 rx、ry 分别为水平、竖直半径。在椭圆上新选示意点时，自选合适角度，用中心和半径计算坐标，并沿用已经标明的点。图上的画板距离不代表题目的数值单位。
            若有关联，复用已画出的几何对象和真实坐标，自行选择新点与辅助图位置。若是独立问题，可自由新建图形，不受原题已有点名限制，避免同名冲突。
            讲新公式时把涉及的对象画出来，不可只写公式。比如讲焦点三角形，应给出椭圆上的示意点、两个焦点和连线，指出角的顶点和弧，再把符号写在对应边、角旁。若只是求椭圆本身面积，应指出两条半轴。不要重复画已有的同一轮廓。
            """
        }
        isRemoteTurnStreaming = true
        isStreamingNextBeat = true
        liveStreamingDraftText = ""
        activeStreamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.committedSubmissionToken == submissionToken {
                    self.isRemoteTurnStreaming = false
                    self.isStreamingNextBeat = false
                }
            }
            do {
                if preparePhoto {
                    self.statusMessage = "正在读题和准备板图…"
                    var checkFirstStatement = false
                    for try await event in client.runPhotoTurn(request, source: self.state.source) {
                        guard !Task.isCancelled, self.committedSubmissionToken == submissionToken,
                              request.identity.matchesTurn(self.state.identity) else { return }
                        switch event {
                        case .prepared(let problem):
                            try await self.presentPreparedDiagram(problem ?? LessonStep(say: ""), token: submissionToken)
                            guard !Task.isCancelled, self.committedSubmissionToken == submissionToken,
                                  request.identity.matchesTurn(self.state.identity) else { return }
                            checkFirstStatement = self.state.source.photoLayout != .vectorBoard
                                && !self.state.objects.values.contains { $0.origin == .problem }
                            self.preparedPhotoSourceID = self.state.source.sourceID
                            self.statusMessage = "正在准备讲解…"
                        case .lesson(let item):
                            if checkFirstStatement, case .stepValidated(_, _, let first) = item {
                                checkFirstStatement = false
                                // 备图请求超时或只抄出文字时，用解题流核对出的完整题干补建已知几何。
                                // 解题动作仍由播放时钟驱动，不能把后面的辅助线提前画出来。
                                if let text = first.problemText, !text.isEmpty {
                                    let given = first.anchors.filter { text.contains($0.name) }
                                    try await self.presentPreparedDiagram(
                                        LessonStep(say: "", anchors: given, problemText: text), token: submissionToken
                                    )
                                }
                            }
                            guard !Task.isCancelled, self.committedSubmissionToken == submissionToken,
                                  request.identity.matchesTurn(self.state.identity) else { return }
                            self.receiveLessonEvent(item)
                        }
                    }
                } else {
                    for try await event in client.runTurn(request, enableSingleRepair: true) {
                        guard !Task.isCancelled, self.committedSubmissionToken == submissionToken else { return }
                        self.receiveLessonEvent(event)
                    }
                }
            } catch is CancellationError {
                return
            } catch LessonModelClientError.cancelled {
                return
            } catch {
                guard self.committedSubmissionToken == submissionToken else { return }
                self.isRemoteTurnStreaming = false
                self.isStreamingNextBeat = false
                self.liveStreamingDraftText = ""
                let eff = LessonReducer.reduce(state: &self.state, event: .failRecoverable(identity: request.identity, message: error.localizedDescription))
                self.applyReducerEffects(eff)
                self.bannerErrorMessage = error.localizedDescription
                self.showToast(
                    error.localizedDescription,
                    actionTitle: "重试",
                    action: { [weak self] in self?.retryLastQuestion() },
                    autoHideAfter: 6.0
                )
                self.uiStatus = .recoverableError
                self.statusMessage = "请求失败，问题已保留可重试"
            }
        }
    }

    private func presentPreparedDiagram(_ board: LessonStep, token: UUID) async throws {
        let original = state
        let revision = original.sceneRevision
        let prepared = await Task.detached(priority: .userInitiated) {
            var diagram = original
            guard LessonPhotoBoard.install(board, in: &diagram) else { return nil as LessonState? }
            return diagram
        }.value
        try Task.checkCancellation()
        guard committedSubmissionToken == token, original.identity.matchesTurn(state.identity),
              original.source.sourceID == state.source.sourceID, let prepared else { return }
        // 合入本题新增的只读几何。用户在备图期间写的笔迹、麦克风状态和打断操作始终优先。
        state.source = prepared.source
        state.problemText = prepared.problemText
        state.originalPoints = prepared.originalPoints
        state.readOnlyPointNames = prepared.readOnlyPointNames
        state.persistentSyncVisuals = prepared.persistentSyncVisuals
        state.visiblePoints.merge(prepared.originalPoints) { _, point in point }
        for id in prepared.objectOrder where state.objects[id] == nil && prepared.objects[id]?.origin == .problem {
            state.objects[id] = prepared.objects[id]
            state.objectOrder.append(id)
        }
        state.sceneRevision += max(0, prepared.sceneRevision - revision)
        let full = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false, vertexLayoutCache: vertexLayoutCache)
        let entrance = LessonDiagramEntrance(full)
        let installedRevision = state.sceneRevision
        if state.source.photoLayout == .vectorBoard, entrance.duration > 0, !UIAccessibility.isReduceMotionEnabled {
            statusMessage = "正在画题图…"
            let start = ProcessInfo.processInfo.systemUptime
            while true {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                guard elapsed < entrance.duration, state.sceneRevision == installedRevision else { break }
                try Task.checkCancellation()
                guard committedSubmissionToken == token, original.identity.matchesTurn(state.identity) else { return }
                currentSnapshot = entrance.frame(at: elapsed)
                publishExternalSnapshot()
                try await Task.sleep(for: .milliseconds(33))
            }
        }
        guard committedSubmissionToken == token, original.identity.matchesTurn(state.identity) else { return }
        currentSnapshot = state.sceneRevision == installedRevision ? full :
            LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false, vertexLayoutCache: vertexLayoutCache)
        publishExternalSnapshot()
    }

    private func receiveLessonEvent(_ event: LessonTransportEvent) {
        switch event {
        case .accepted(let id, let baseRev):
            let eff = LessonReducer.reduce(state: &self.state, event: .remoteAccepted(identity: id, baseRevision: baseRev))
            self.applyReducerEffects(eff)
            self.uiStatus = .waitingForAnswer
            self.statusMessage = "老师正在准备讲解…"
        case .streamingSpeechDelta(let id, let index, let partialSay):
            guard id.matchesTurn(self.state.identity) else { return }
            // 暂存的新拍台词并非当前字幕。禁止把未来的结论刷到右栏，避免边讲边跨步闪烁。
            guard state.source.photoLayout != .vectorBoard, index <= state.currentStepIndex else { return }
            self.isStreamingNextBeat = true
            self.liveStreamingDraftText = partialSay
            if self.state.phase == .requesting || self.state.phase == .buffering || self.state.phase == .waiting {
                self.statusMessage = "老师正在边写边讲…"
            }
        case .speechPreview(let id, let idx, let say):
            let eff = LessonReducer.reduce(state: &self.state, event: .speechPreviewReceived(identity: id, stepIndex: idx, say: say))
            self.applyReducerEffects(eff)
        case .stepValidated(let id, let idx, let received):
            let step = LessonPhotoBoard.align(received, to: state)
            if self.gradeLevel == .auto, let inferred = step.gradeLevel, inferred != .auto {
                self.gradeLevel = inferred
            }
            self.liveStreamingDraftText = ""
            let eff = LessonReducer.reduce(state: &self.state, event: .stepReceived(identity: id, stepIndex: idx, step: step, baseRevision: self.state.activeTurnExpectedBaseRevision))
            self.applyReducerEffects(eff)
        case .stepRejected(let id, _, let rej):
            let eff = LessonReducer.reduce(state: &self.state, event: .stepRejected(identity: id, rejection: rej))
            self.applyReducerEffects(eff)
        case .completed(let id, let total):
            self.isRemoteTurnStreaming = false
            self.isStreamingNextBeat = false
            self.liveStreamingDraftText = ""
            let eff = LessonReducer.reduce(state: &self.state, event: .remoteTurnCompleted(identity: id))
            self.applyReducerEffects(eff)
            if total == 0 && self.state.plan.steps.isEmpty {
                self.bannerErrorMessage = "模型未返回有效讲解步骤，请重试或换一种问法。"
                self.uiStatus = .recoverableError
                self.statusMessage = "未收到有效讲稿"
            } else if self.state.phase == .waiting && self.state.currentStepProgress >= 1.0 - 1e-6 {
                self.finalizeCompletedTurnIfWaiting(lastStep: self.state.currentStep)
            }
        }
    }

    /// 从已有详解或批改卡直接生成可播步骤，不再上传或推理。
    private func launchFromExistingSolutionSteps(_ solutionSteps: [AISolutionStep], title: String) {
        let converted: [LessonStep] = solutionSteps.prefix(LessonProtocolLimits.maxStepsPerTurn).enumerated().map { (idx, s) in
            let saySource = s.explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(s.title)。\(s.latex)"
                : s.explanation
            let lineSource = s.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? s.title : s.latex
            return LessonStep(
                parentSolutionStepID: s.id.uuidString,
                say: LessonSafetyValidator.cleanedText(saySource, limit: LessonProtocolLimits.maxSayLength),
                line: LessonSafetyValidator.cleanedText(lineSource, limit: LessonProtocolLimits.maxLineLength),
                title: idx == 0 ? LessonSafetyValidator.cleanedText(title.isEmpty ? "详解讲解" : title, limit: LessonProtocolLimits.maxTitleLength) : nil
            )
        }
        guard !converted.isEmpty else { return }

        preparedClipsByStepID.removeAll()
        preparedPlansByStepID.removeAll()
        stepTextNormalizationsByStepID.removeAll()
        currentTimelinePlan = nil
        currentFrame = nil
        activeStepMediaTime = 0

        let turnID = UUID()
        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(question: "讲解已有解答步骤", newTurnID: turnID, isBranch: false))
        for (i, step) in converted.enumerated() {
            let eff = LessonReducer.reduce(state: &state, event: .stepReceived(identity: state.identity, stepIndex: i, step: step, baseRevision: state.activeTurnExpectedBaseRevision))
            applyReducerEffects(eff)
        }
        _ = LessonReducer.reduce(state: &state, event: .remoteTurnCompleted(identity: state.identity))
    }

    private func applyReducerEffects(_ effects: [LessonEffect]) {
        syncArchivedBoardCheckpoints()
        for effect in effects {
            switch effect {
            case .stopAudioAndFreezePen:
                _ = audioEngine.interruptImmediately(reason: "状态切换冻结")

            case .cancelRemoteTurn(let oldIdentity):
                activeStreamTask?.cancel()
                activeStreamTask = nil
                activePrepareTask?.cancel()
                activePrepareTask = nil
                audioEngine.invalidateCache(sessionID: oldIdentity.lessonID, keepEpoch: state.identity.epoch)
                let client = modelClient
                Task { await client.cancel(turnID: oldIdentity.turnID) }

            case .preheatSpeech(let identity, _, let say):
                guard !isSoundMuted else { continue }
                // 仅本机预合成已完整稳定的 say，不播音不改图
                let norm = NeuTTSMathSpeechNormalizer.normalizeForLesson(say, target: lessonSpeechTarget)
                let preferredVoice = serviceStore.bindings.teaching.preferredLocalVoiceID
                _ = audioEngine.prefetch(
                    originalText: say,
                    spokenText: norm.spokenText,
                    preferredVoiceID: preferredVoice,
                    playbackRate: speechRate,
                    sessionID: identity.lessonID,
                    epoch: identity.epoch
                )

            case .prepareStepPlayback(let identity, let stepIndex, let step):
                prepareAndPlayStep(identity: identity, stepIndex: stepIndex, step: step)

            case .saveCheckpoint:
                persistCurrentHistoryRecord()

            case .emitPresentationSnapshot(let snap):
                currentSnapshot = snap
                publishExternalSnapshot()

            case .requestSingleRepair(_, let rej):
                bannerErrorMessage = "第 \(state.currentStepIndex + 1) 步画板校验提示：\(rej.detail)"

            case .discardStaleEvent:
                break
            }
        }
    }

    /// 系统语音也用同一个数学解析器，让五倍 x、角 D B N、点 F 一的读法与指图位置一致。
    private var lessonSpeechTarget: NeuTTSMathSpeechNormalizer.TargetEngine {
        let bindings = serviceStore.bindings
        let voice = NeuralTTSVoiceSelection.parse(bindings.teaching.preferredLocalVoiceID)
        return !voice.isExplicitlyLocalSystem
            && (voice.isExplicitlyLocalNeuTTS || bindings.localVoice.preferLocalNeuTTS)
            && LocalVoiceModelStore.shared.isInstalled(.neuTTSMiniCore) ? .neuTTSChinese : .systemVoice
    }

    private func prepareAndPlayStep(identity: LessonSessionIdentity, stepIndex: Int, step: LessonStep) {
        activePrepareTask?.cancel()
        let preparationToken = state.playbackToken
        uiStatus = .waitingForAnswer
        statusMessage = "准备第 \(stepIndex + 1) 步语音与板书…"

        let preferredVoice = serviceStore.bindings.teaching.preferredLocalVoiceID
        let normTarget = lessonSpeechTarget
        let norm = NeuTTSMathSpeechNormalizer.normalizeForLesson(step.say, target: normTarget)
        stepTextNormalizationsByStepID[step.stepID] = norm
        syncVoiceContextHints()

        activePrepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let audioClip = await self.audioEngine.prepareClip(
                originalText: step.say,
                spokenText: norm.spokenText,
                preferredVoiceID: preferredVoice,
                sessionID: identity.lessonID,
                epoch: identity.epoch
            )
            guard !Task.isCancelled, identity.matchesTurn(self.state.identity),
                  self.state.playbackToken == preparationToken, stepIndex == self.state.currentStepIndex else {
                return
            }

            self.applyLocalVoiceDownloadNoticeIfNeeded(audioClip.requiresLocalModelDownloadNotice)

            // 将词标精准对齐到原话 `say` 的 UTF-16 区间：
            // NeuTTS Mini 1 返回的词标已位于原话坐标系，避免重复经过 `norm.mapSpokenMarksToRaw` 偏移。
            let rawMarks = audioClip.wordMarks.map {
                LessonWordMark(utf16Start: $0.utf16Start, utf16End: $0.utf16End, time: $0.time, until: $0.until)
            }
            let kitWordMarks: [LessonWordMark] = audioClip.wordMarksUseOriginalTextCoordinates
                ? rawMarks
                : norm.mapSpokenMarksToRaw(rawMarks)
            let quality: LessonTimingQuality
            switch audioClip.timingQuality {
            case .marked: quality = .marked
            case .phrase: quality = .phrase
            case .estimated: quality = .estimated
            case .silent: quality = .silent
            }

            let voiceClip = LessonVoiceClip(
                cueID: step.stepID,
                clipID: audioClip.clipID.uuidString,
                sayText: step.say,
                spokenText: audioClip.spokenText,
                sampleRate: Int(audioClip.sampleRate),
                bytesPerFrame: audioClip.nativeBytesPerFrame,
                channelCount: 1,
                duration: audioClip.duration,
                wordMarks: kitWordMarks,
                textMapping: norm.segments,
                timingQuality: quality,
                voiceIdentifier: audioClip.cacheKey.voiceIdentifier,
                speechRate: self.speechRate
            )

            // 音画就绪门控（规范 05.3 & 09.3）：音频与绘图路径齐备后再开口
            guard LessonPlaybackGate.canStartPlayback(step: step, hasAudioClip: true, hasValidatedGeometry: true) else {
                return
            }

            let partialMap = Dictionary(uniqueKeysWithValues: self.state.partialInks.map { ($0.key, $0.value.progress) })
            let plan = LessonTimelineEngine.planStep(step, clip: voiceClip, partialStartFractions: partialMap)
            self.preparedClipsByStepID[step.stepID] = audioClip
            self.preparedPlansByStepID[step.stepID] = plan
            self.currentTimelinePlan = plan

            let prepEffects = LessonReducer.reduce(state: &self.state, event: .stepMediaPrepared(identity: identity, stepIndex: stepIndex, clip: voiceClip))
            self.applyReducerEffects(prepEffects)

            // 同步首帧（t = startAt），然后启动真实音频时钟
            let startAt = self.state.currentStepProgress > 0 && self.state.currentStepProgress < 0.99
                ? self.state.currentStepProgress * plan.duration
                : 0.0
            self.activeStepMediaTime = startAt
            self.handleAudioMediaTick(clipID: audioClip.clipID, mediaTime: startAt, duration: audioClip.duration)
            self.updateTeachingStepStatus()

            do {
                try await self.audioEngine.play(clip: audioClip, startAt: startAt)
            } catch {
                self.bannerErrorMessage = error.localizedDescription
            }

            // 预热下一步本机音频（仅提前 1 句，静音时跳过以免无谓合成）
            guard !Task.isCancelled, identity.matchesTurn(self.state.identity),
                  self.state.currentStepIndex == stepIndex else { return }
            let nextIdx = stepIndex + 1
            if !self.isSoundMuted, nextIdx < self.state.plan.steps.count {
                let nextStep = self.state.plan.steps[nextIdx]
                let nextNorm = NeuTTSMathSpeechNormalizer.normalizeForLesson(nextStep.say, target: normTarget)
                _ = self.audioEngine.prefetch(
                    originalText: nextStep.say,
                    spokenText: nextNorm.spokenText,
                    preferredVoiceID: preferredVoice,
                    playbackRate: self.speechRate,
                    sessionID: identity.lessonID,
                    epoch: identity.epoch
                )
            }
        }
    }

    /// 缺失本地 NeuTTS 模型且不允许静默回退时，向用户展示一次下载引导（按文案去重，避免逐步重复弹窗）。
    func applyLocalVoiceDownloadNoticeIfNeeded(_ notice: String?) {
        let trimmed = notice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            guard lastShownLocalVoiceDownloadNotice != trimmed else { return }
            lastShownLocalVoiceDownloadNotice = trimmed
            bannerErrorMessage = trimmed
            showToast(trimmed, autoHideAfter: 4.5)
        } else if let prev = lastShownLocalVoiceDownloadNotice {
            if bannerErrorMessage == prev {
                bannerErrorMessage = nil
            }
            lastShownLocalVoiceDownloadNotice = nil
        }
    }

    private func handleAudioMediaTick(clipID: UUID, mediaTime: Double, duration: Double) {
        guard let step = state.currentStep,
              let expectedClip = preparedClipsByStepID[step.stepID],
              expectedClip.clipID == clipID,
              let plan = preparedPlansByStepID[step.stepID] else { return }

        let mappedTime: Double
        if duration > 1e-4 && plan.duration > 1e-4 && abs(duration - plan.duration) > 0.05 {
            mappedTime = min(plan.duration, max(0, (mediaTime / duration) * plan.duration))
        } else {
            mappedTime = min(plan.duration, max(0, mediaTime))
        }
        let token = state.playbackToken
        // 准备音画时已呈现起点。播放器确认起播、补尾、暂停时同一帧无需重复排版及投屏。
        if token == lastRenderedPlaybackToken, currentFrame?.mediaTime == mappedTime { return }
        guard let frame = LessonTimelineEngine.advancingFrame(
            at: mappedTime,
            plan: plan,
            playbackToken: token,
            sceneState: &state,
            showSubtitles: showSubtitles,
            vertexLayoutCache: vertexLayoutCache
        ) else { return }
        lastRenderedPlaybackToken = token
        activeStepMediaTime = mappedTime
        currentFrame = frame
        currentSnapshot = frame.presentationSnapshot
        publishExternalSnapshot()
        syncArchivedBoardCheckpoints()
    }

    /// 实时接收 `AVSpeechSynthesizerDelegate.willSpeakRangeOfSpeechString` 字词边界，
    /// 将朗读稿 UTF-16 范围映射回原话 `say`，按 `t_mark + 150ms` 语音微前导与 Catch-up Clamp 实时校准内联锚点。
    private func handleLiveSpokenCharacterRange(clipID: UUID, spokenUTF16Range: NSRange, mediaTime: Double) {
        guard let step = state.currentStep,
              let expectedClip = preparedClipsByStepID[step.stepID],
              expectedClip.clipID == clipID,
              var plan = preparedPlansByStepID[step.stepID],
              plan.syncActionSchedules.contains(where: { !$0.isLockedByLiveSpeech && $0.anchorUTF16Offset != nil })
        else { return }

        let rawEnd: Int
        if expectedClip.wordMarksUseOriginalTextCoordinates {
            rawEnd = spokenUTF16Range.location + spokenUTF16Range.length
        } else if let norm = stepTextNormalizationsByStepID[step.stepID] {
            let mapped = norm.mapSpokenRangeToRaw(
                LessonUTF16Range(start: spokenUTF16Range.location, end: spokenUTF16Range.location + spokenUTF16Range.length)
            )
            rawEnd = mapped.end
        } else {
            rawEnd = spokenUTF16Range.location + spokenUTF16Range.length
        }

        guard LessonTimelineEngine.recalibratePlan(
            &plan, step: step, reachedRawUTF16End: rawEnd,
            actualMediaTime: mediaTime, displayedMediaTime: activeStepMediaTime
        ) else { return }
        preparedPlansByStepID[step.stepID] = plan
        currentTimelinePlan = plan
    }

    private func handleAudioClipCompleted(clipID: UUID, honorPauseAfterMs: Bool = true) {
        guard let step = state.currentStep,
              let expectedClip = preparedClipsByStepID[step.stepID],
              expectedClip.clipID == clipID,
              let plan = preparedPlansByStepID[step.stepID] else { return }

        // 正常播完时音频引擎已派发终帧。仅在直接跳至结尾时补齐该帧。
        if state.currentStepProgress < 1 || currentFrame?.isComplete != true {
            handleAudioMediaTick(clipID: clipID, mediaTime: plan.duration, duration: plan.duration)
        }

        let completedStepIdx = state.currentStepIndex
        let expectedToken = state.playbackToken
        let expectedTurnID = state.identity.turnID
        let hasUpcomingStep = (completedStepIdx + 1 < state.plan.steps.count) || isRemoteTurnStreaming

        if honorPauseAfterMs && step.pauseAfterMs > 0 && !step.waitForStudent && hasUpcomingStep {
            interBeatPauseTask?.cancel()
            isWaitingBetweenBeats = true
            let pauseMs = min(max(step.pauseAfterMs, 50), 2000)
            interBeatPauseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(pauseMs))
                guard let self, !Task.isCancelled else { return }
                self.isWaitingBetweenBeats = false
                guard self.state.playbackToken == expectedToken,
                      self.state.identity.turnID == expectedTurnID,
                      self.state.currentStepIndex == completedStepIdx else { return }
                self.commitStepCompletionAndAdvance(step: step, completedStepIdx: completedStepIdx)
            }
            return
        }

        commitStepCompletionAndAdvance(step: step, completedStepIdx: completedStepIdx)
    }

    private func commitStepCompletionAndAdvance(step: LessonStep, completedStepIdx: Int) {
        isWaitingBetweenBeats = false
        let effects = LessonReducer.reduce(
            state: &state,
            event: .stepPlaybackCompleted(playbackToken: state.playbackToken, stepIndex: completedStepIdx)
        )
        applyReducerEffects(effects)

        // 本轮所有已到达步骤播完：若远端仍在流式生成后续步，显示「正在生成下一步…」等待到达瞬间自动续播
        if state.phase == .waiting {
            if isRemoteTurnStreaming && !step.waitForStudent {
                uiStatus = .waitingForAnswer
                statusMessage = "正在生成下一步…"
            } else {
                finalizeCompletedTurnIfWaiting(lastStep: step)
            }
        }
    }

    private func finalizeCompletedTurnIfWaiting(lastStep: LessonStep?) {
        if !currentQuestionText.isEmpty {
            let heardSummary = state.shownHistory.suffix(6).map(\.say).joined(separator: " ")
            turnHistory.append(LessonPreviousTurnSummary(question: currentQuestionText, heardSummary: heardSummary))
            if turnHistory.count > 8 { turnHistory = Array(turnHistory.suffix(8)) }
        }
        if !state.branchStack.isEmpty {
            if serviceStore.bindings.teaching.autoContinueAfterBranch && lastStep?.waitForStudent != true {
                returnToMainline()
                resume()
                return
            }
            uiStatus = .waitingForStudent
            statusMessage = "追问讲解完毕，可「继续原题」或继续提问"
        } else {
            uiStatus = .waitingForStudent
            statusMessage = lastStep?.waitForStudent == true ? "老师正在等你回答" : "本轮讲解完成，可随时追问"
        }
    }

    private func freezeCurrentFrameLocally(reason: LessonInterruptReason) {
        cancelPendingSubmission()
        let interruptedTime = audioEngine.interruptImmediately(reason: reason.rawValue)
        let frozenTime = max(activeStepMediaTime, interruptedTime)
        activeStepMediaTime = frozenTime
        isRemoteTurnStreaming = false
        isStreamingNextBeat = false
        liveStreamingDraftText = ""
        isWaitingBetweenBeats = false
        interBeatPauseTask?.cancel()
        interBeatPauseTask = nil
        activeStreamTask?.cancel()
        activeStreamTask = nil
        activePrepareTask?.cancel()
        activePrepareTask = nil

        let frame = currentFrame
        let effects = LessonReducer.reduce(
            state: &state,
            event: .interrupt(
                reason: reason,
                sourceTurnID: state.identity.turnID,
                mediaTime: frozenTime,
                stepProgress: frame?.normalizedProgress ?? state.currentStepProgress,
                opProgresses: frame?.opProgresses ?? state.currentOpProgresses,
                heardText: frame?.heardSubtitleText ?? "",
                writtenText: frame?.writtenLineText ?? ""
            )
        )
        applyReducerEffects(effects)
        refreshFrozenFrameFromState()
    }

    private func refreshFrozenFrameFromState() {
        if let step = state.currentStep,
           state.currentStepProgress > 0,
           let plan = preparedPlansByStepID[step.stepID] {
            let t = state.currentStepProgress * plan.duration
            let frame = LessonTimelineEngine.frame(
                at: t,
                plan: plan,
                step: step,
                sceneState: state,
                selectedReferenceKey: state.selectedReferenceKey,
                showSubtitles: showSubtitles
            )
            // 冻结帧严格移除瞬时笔尖
            var frozenSnap = frame.presentationSnapshot
            frozenSnap.penTips = []
            currentSnapshot = frozenSnap
        } else {
            currentFrame = nil
            currentTimelinePlan = state.currentStep.flatMap { preparedPlansByStepID[$0.stepID] }
            currentSnapshot = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: showSubtitles)
        }
        publishExternalSnapshot()
    }

    // MARK: 内部确定性测试辅助（仅供 @testable import OwlLuna 使用，不影响生产接口）

    internal var audioEngineForTesting: LessonAudioPlaybackEngine { audioEngine }

    @discardableResult
    internal func advanceActiveStepMediaTimeForTesting(_ mediaTime: Double) -> LessonTimelineFrame? {
        guard let step = state.currentStep,
              let clip = preparedClipsByStepID[step.stepID] else { return nil }
        let clamped = min(max(0, mediaTime), clip.duration)
        handleAudioMediaTick(clipID: clip.clipID, mediaTime: clamped, duration: clip.duration)
        return currentFrame
    }

    internal func finishActiveStepPlaybackForTesting() {
        guard let step = state.currentStep,
              let clip = preparedClipsByStepID[step.stepID] else { return }
        handleAudioClipCompleted(clipID: clip.clipID, honorPauseAfterMs: false)
    }

    internal func deliverSpokenCharacterRangeForTesting(utf16Location: Int, length: Int, mediaTime: Double) {
        guard let step = state.currentStep,
              let clip = preparedClipsByStepID[step.stepID] else { return }
        handleLiveSpokenCharacterRange(
            clipID: clip.clipID,
            spokenUTF16Range: NSRange(location: utf16Location, length: length),
            mediaTime: mediaTime
        )
    }

    private func stopActivePlaybackAndStreaming(keepVoiceListening: Bool) {
        isRemoteTurnStreaming = false
        isStreamingNextBeat = false
        liveStreamingDraftText = ""
        isWaitingBetweenBeats = false
        interBeatPauseTask?.cancel()
        interBeatPauseTask = nil
        activeStreamTask?.cancel()
        activeStreamTask = nil
        activePrepareTask?.cancel()
        activePrepareTask = nil
        cancelPhotoAnalysis()
        currentTimelinePlan = nil
        currentFrame = nil
        audioEngine.stop(releaseSession: !keepVoiceListening)
    }

    private func jumpToStep(index: Int) {
        guard index >= 0 && index < state.plan.steps.count else { return }
        interBeatPauseTask?.cancel()
        interBeatPauseTask = nil
        isWaitingBetweenBeats = false
        audioEngine.stop(releaseSession: !isListening)
        let base = state.persistentSyncVisuals.filter { $0.zone == .zoneVisual && $0.stepIndex < 0 }
        LessonReducer.rewindVectorBoard(in: &state, to: index)
        state.currentStepIndex = index
        state.currentStepProgress = 0
        state.currentOpProgresses = Array(repeating: 0, count: state.plan.steps[index].ops.count)
        state.stepBaseObjects = nil
        state.stepBaseVisiblePoints = nil
        state.stepBaseSyncVisuals = nil
        state.activeLassoOverlay = nil
        LessonReducer.restoreVectorBoard(in: &state, before: index, migrateLegacy: false, baseVisuals: base)
        state.selectedReferenceKey = nil
        currentTimelinePlan = nil
        currentFrame = nil
        activeStepMediaTime = 0
        prepareAndPlayStep(identity: state.identity, stepIndex: index, step: state.plan.steps[index])
    }

    private func restoreFromCheckpoint(_ cp: LessonCheckpoint, plan: LessonPlan) {
        state.source = cp.source
        state.source.sourceImagePosition = activeBackdropBoardRect
        state.originalPoints = Dictionary(cp.source.anchors.map { ($0.name, $0.boardPoint) }, uniquingKeysWith: { _, new in new })
        state.readOnlyPointNames = Set(cp.source.anchors.filter { $0.origin == .problem || $0.origin == .userConfirmed }
            .map { LessonSafetyValidator.canonicalPointName($0.name) })
        state.plan = plan
        state.activeQuestion = questionHistory.last
        state.lastCheckpoint = nil
        state.sceneRevision = cp.sceneRevision
        state.currentStepIndex = min(cp.mainCursor, max(0, plan.steps.count - 1))
        state.branchStack = cp.branchStack
        state.currentOpProgresses = cp.opProgresses
        state.objects = Dictionary(uniqueKeysWithValues: cp.objects.map { ($0.objectID, $0) })
        state.objectOrder = cp.objects.map(\.objectID)
        state.visiblePoints = cp.visiblePoints
        let currentIDs = Set(plan.steps.map(\.stepID))
        state.shownHistory = currentIDs.isEmpty ? cp.shownHistory : cp.shownHistory.filter { currentIDs.contains($0.stepID) }
        state.partialInks = Dictionary(uniqueKeysWithValues: cp.partialInks.map { ($0.objectID, $0) })
        state.receipts = cp.receipts
        // 完成时的检查点仍指向刚播完的步骤。只回放已经公开的整步，暂停在半步时不能提前露出后文。
        let currentWasCompleted = state.currentStep.map { step in
            cp.shownHistory.contains { $0.stepID == step.stepID && $0.percent == 100 }
        } ?? false
        state.currentStepProgress = Double(cp.shownHistory.last(where: {
            $0.stepID == state.currentStep?.stepID
        })?.percent ?? 0) / 100
        if let firstProblem = plan.steps.first?.problemText, !firstProblem.isEmpty {
            state.problemText = firstProblem
        } else if !cp.source.summary.isEmpty {
            state.problemText = cp.source.summary
        }
        LessonReducer.restoreVectorBoard(in: &state,
            before: state.currentStepIndex + (currentWasCompleted ? 1 : 0),
            migrateLegacy: cp.diagramBaseVisuals == nil, baseVisuals: cp.diagramBaseVisuals ?? [])
        state.phase = .paused
        currentSnapshot = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: showSubtitles)
        publishExternalSnapshot()
    }

    private func persistCurrentHistoryRecord() {
        guard !state.shownHistory.isEmpty || !state.objects.isEmpty || geometryCoordinator != nil else { return }
        let saved = state.lastCheckpoint.flatMap {
            $0.planRevision == state.plan.planRevision && $0.mainCursor == state.currentStepIndex &&
                $0.sceneRevision == state.sceneRevision ? $0 : nil
        }
        let cp = saved ?? LessonCheckpoint(
            lessonID: state.identity.lessonID,
            source: state.source,
            planRevision: state.plan.planRevision,
            sceneRevision: state.sceneRevision,
            mainCursor: state.currentStepIndex,
            branchStack: state.branchStack,
            opProgresses: state.currentOpProgresses,
            objects: state.objectOrder.compactMap { state.objects[$0] },
            visiblePoints: state.visiblePoints,
            shownHistory: state.shownHistory,
            partialInks: Array(state.partialInks.values),
            receipts: state.receipts,
            diagramBaseVisuals: state.persistentSyncVisuals.filter { $0.zone == .zoneVisual && $0.stepIndex < 0 }
        )
        let title = state.plan.steps.first?.title
            ?? (state.source.summary.isEmpty ? "AI 讲题" : String(state.source.summary.prefix(24)))
        let record = LessonHistoryRecord(
            id: activeRecordID,
            updatedAt: Date(),
            title: title,
            summary: state.source.summary,
            checkpoint: cp,
            plan: state.plan,
            teachingStyle: teachingStyle,
            geometrySpec: geometryCoordinator?.spec,
            geometryState: geometryCoordinator?.confirmedState,
            staticSVGBackup: exportCurrentStaticSVG(),
            backdropJPEGData: historyPhotoData(),
            backdropBoardRect: activeBackdropBoardRect,
            questionHistory: questionHistory
        )
        historyStore.saveRecord(record)
    }

    private func configureGeometryBridge(spec: GeometrySpec?, state initialGeomState: GeometryState?) {
        geometryCoordinator?.detach()
        geometryCoordinator = nil
        geometryExplorationNote = nil
        guard serviceStore.bindings.teaching.isDynamicGeometryEnabled,
              let spec,
              let coord = LessonGeometryBridgeCoordinator(cardID: activeRecordID.uuidString, spec: spec, initialState: initialGeomState) else {
            return
        }
        coord.onDragBegan = { [weak self] objID, _ in
            guard let self else { return }
            if self.state.phase == .playing {
                self.interrupt(reason: "拖动几何控制点 \(objID)")
            }
        }
        coord.onConfirmedStateChanged = { [weak self] newState, eval in
            guard let self else { return }
            self.state.sceneRevision += 1
            if eval.invalidatedGivenIDs.isEmpty {
                self.geometryExplorationNote = "已更新动态图参数（修订 v\(newState.revision)）。"
            } else {
                self.geometryExplorationNote = "当前处于探索态，原题条件 \(eval.invalidatedGivenIDs.joined(separator: "、")) 已改变。"
            }
            self.persistCurrentHistoryRecord()
            self.syncGeometrySnapshotProjectionIfActive()
        }
        coord.onObjectInspected = { [weak self] objID in
            guard let self else { return }
            self.pointingAtTargets = ["#\(objID)"]
            self.statusMessage = "已选中动态几何对象 \(objID)，可直接提问"
        }
        geometryCoordinator = coord
    }

    private func handleExplicitLocalControlCommand(_ text: String) -> Bool {
        let compact = text
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?,，"))
        switch compact {
        case "等一下", "先停一下", "暂停", "停一下":
            pause()
            return true
        case "继续原题", "回到原题", "回主线":
            if !state.branchStack.isEmpty {
                returnToMainline()
                resume()
                return true
            }
            if state.phase == .paused {
                resume()
                return true
            }
            return false
        case "上一板", "回到上一板":
            if !previousBoardStates.isEmpty {
                goToPreviousBoard()
                return true
            }
            return false
        case "重讲这一步", "再讲一遍这一步":
            if !state.plan.steps.isEmpty {
                replayCurrentStep()
                return true
            }
            return false
        default:
            return false
        }
    }

    private func updateTeachingStepStatus() {
        let total = max(1, state.plan.steps.count)
        let current = min(total, state.currentStepIndex + 1)
        uiStatus = .teachingStep(current: current, total: total)
        statusMessage = "正在讲第 \(current)/\(total) 步"
    }

    private func publishExternalSnapshot() {
        guard shouldPublishToExternalHub else { return }
        let hub = LessonExternalProjectionHub.shared
        hub.update(
            windowID: windowID,
            snapshot: currentSnapshot,
            showSubtitles: showSubtitles && serviceStore.bindings.teaching.showSubtitlesOnExternalDisplay
        )
        hub.updateDisplayStyle(windowID: windowID, canvasTheme: canvasTheme, boardLayoutMode: boardLayoutMode)
        if !teacherAnnotationDrawing.strokes.isEmpty {
            hub.updateTeacherAnnotation(windowID: windowID, drawing: teacherAnnotationDrawing)
        }
        if showingOriginalSourceOnly {
            hub.updateOriginalSourceMode(
                windowID: windowID,
                showingOriginalOnly: true,
                originalImage: originalQuestionImage ?? activeBackdropImage,
                normalizedViewport: originalQuestionNormalizedViewport
            )
        }
    }

    // MARK: - 静态工具方法

    private static func mapStyle(_ style: AITeachingDefaultStyle) -> LessonTeachingStyle {
        switch style {
        case .detailed: return .detailed
        case .hintsOnly: return .hintsOnly
        case .errorFocused: return .errorFocused
        }
    }

    private static func mapLayout(_ mode: AITeachingBoardLayoutMode) -> LessonBoardLayoutPreference {
        switch mode {
        case .auto: return .autoSplit
        case .sideBySide: return .sideBySide
        case .stacked: return .stacked
        }
    }

    private static func mapGradeLevel(_ level: AITeachingGradeLevel) -> LessonGradeLevel {
        switch level {
        case .auto: return .auto
        case .elementary: return .elementary
        case .middle: return .middle
        case .high: return .high
        }
    }

    private static func mapCanvasTheme(_ theme: AITeachingCanvasTheme) -> LessonCanvasTheme {
        switch theme {
        case .warmIvory: return .warmIvory
        case .blackboardDark: return .blackboardDark
        case .followSystem:
            return UITraitCollection.current.userInterfaceStyle == .dark ? .blackboardDark : .warmIvory
        }
    }

    private nonisolated static func rotatedImage(_ image: UIImage, degrees: Int) -> UIImage {
        let norm = ((degrees % 360) + 360) % 360
        guard norm != 0 || image.imageOrientation != .up else { return image }
        let radians = CGFloat(norm) * .pi / 180.0
        let newSize = (norm == 90 || norm == 270)
            ? CGSize(width: image.size.height, height: image.size.width)
            : image.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { ctx in
            ctx.cgContext.translateBy(x: newSize.width * 0.5, y: newSize.height * 0.5)
            ctx.cgContext.rotate(by: radians)
            image.draw(in: CGRect(x: -image.size.width * 0.5, y: -image.size.height * 0.5, width: image.size.width, height: image.size.height))
        }
    }

    private nonisolated static func downscaledImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > maxDimension else { return image }
        let ratio = maxDimension / maxSide
        let target = CGSize(width: (image.size.width * ratio).rounded(), height: (image.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

private extension LessonSourceKind {
    var isBlank: Bool { self == .blank }
}
