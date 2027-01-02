import CoreGraphics
import Foundation
import InkBridgeKit
import Observation
import PencilKit
import UIKit

// MARK: - 实时语音看屏协同会话总控（连接音频、激光视觉融合、传输引擎与原生无冲突 PencilKit 提交）

/// Skydive 语音输入交互模式：默认微信式「按住说话，松手直接发送」，可随时切换为持续开麦「自由对话」。
enum SkydiveVoiceInputMode: String, Equatable, Sendable {
    /// 按住说话，松手直接发送（未按住时 100% 关闭静音屏蔽环境音）。
    case pushToTalk
    /// 持续开麦自由对话。
    case freeHands
}

/// 墨页实时语音协同（Skydive 风格低延迟交互）总控制器：
/// - 统一编排 `RealtimeAudioEngine`（VPIO 全双工 + Barge-In）、`LaserVisionFusionCoordinator`（激光笔圈选 + 画面融合）、
///   `RealtimeSessionTransport`（Gemini Live / OpenAI Realtime / 通用流式兜底）与 `ConflictFreeInkCommitter`（原生可编辑 `PKStroke` 零冲突写入）；
/// - 零焦点抢占、零打断 Apple Pencil 手写、页面切走自动停机释放音频租约。
@MainActor
@Observable
final class LiveVoiceSessionController {

    // MARK: 公开 UI 观测状态

    private(set) var state: RealtimeConnectionState = .idle
    private(set) var isActive: Bool = false
    private(set) var isMuted: Bool = false
    private(set) var isSpeakerMuted: Bool = false
    private(set) var showSubtitles: Bool = true
    /// 当前语音输入交互模式（默认 `.pushToTalk` 微信式按住说话，可随时切换 `.freeHands` 自由对话）。
    private(set) var voiceInputMode: SkydiveVoiceInputMode = .pushToTalk
    /// 微信式「按住说话」当前是否处于按住收音状态。
    private(set) var isPushToTalkActive: Bool = false
    /// 微信式「按住说话」手指上滑 >= 48pt 进入取消发送状态。
    private(set) var isPushToTalkCancelling: Bool = false
    private(set) var micLevel: Double = 0
    private(set) var isSpeechDetected: Bool = false
    private(set) var userLiveTranscript: String = ""
    private(set) var assistantLiveTranscript: String = ""
    private(set) var liveSubtitle: String = ""
    private(set) var activeActionHint: String?
    private(set) var activeTransportLabel: String = ""
    private(set) var activeModelName: String = ""
    private(set) var isFallbackStreamingMode: Bool = false
    private(set) var isTextOnlySession: Bool = false
    private(set) var lastError: String?
    private(set) var committedActionCount: Int = 0
    /// 多步/循环/自检流水线实时状态（驱动左下胶囊克制单行进度展示）。
    private(set) var pipelineState: SkydivePipelineState = SkydivePipelineState()
    /// 是否正被实时 AI 讲题模式接管（接管期间彻底冻结普通语音助手事件、自动朗读与自动补写并移交音频）。
    private(set) var isSuspendedForTeaching: Bool = false
    private(set) var teachingTakeoverWindowID: String?

    var isWritingInk: Bool { activeActionHint != nil }
    var canRetry: Bool { lastError != nil }
    var pipelineProgressText: String? { pipelineState.progressBadgeText }
    /// 当前是否绑定在 HTML 互动课件画布上。
    var isAttachedToHTMLSurface: Bool {
        if case .html = surface { return true }
        return false
    }

    /// 当普通语音助手收到明确口令“讲这道题”时，先冻结普通助手再通知当前窗口进入讲题模式。
    @ObservationIgnored var onRequestEnterTeachingMode: ((_ utterance: String, _ laserRect: CGRect?) -> Void)?
    /// 供 `teaching_action(op: "stop_lesson")` 结束当前讲题模式。
    @ObservationIgnored var onRequestStopTeachingMode: (@MainActor () -> Void)?
    /// 供 Wave B 宿主（Paper / HTML 编辑器视图）接管自定义外接投屏预演/UI 状态同步。
    @ObservationIgnored var onProjectionAction: (@MainActor (ProjectionActionCommand) async -> (ok: Bool, detail: String, extra: [String: String]))?
    /// 供 Wave B 纸张编辑器接管完整套索选中、转公式、发 AI、连底图讲题。
    @ObservationIgnored var onPaperLassoAction: (@MainActor (LassoActionCommand, CGRect) async -> (ok: Bool, detail: String, extra: [String: String]))?
    /// 供 Wave B HTML 编辑器接管完整套索选中、转公式、发 AI、连底图讲题。
    @ObservationIgnored var onHTMLLassoAction: (@MainActor (LassoActionCommand, CGRect) async -> (ok: Bool, detail: String, extra: [String: String]))?
    /// 供 Wave B `PageStackController` 提供字符级精确 PDF 填空槽（Wave A 自动回退行内等号/下划线提取）。
    @ObservationIgnored var visiblePDFBlankSlotsProvider: (@MainActor () async -> [RealtimeBlankSlot])?
    @ObservationIgnored private var suspendedTeachingSnapshot: (showSubtitles: Bool, isSpeakerMuted: Bool)?

    // MARK: 内部子引擎

    @ObservationIgnored let committer = ConflictFreeInkCommitter()
    @ObservationIgnored let fusionCoordinator = LaserVisionFusionCoordinator()
    @ObservationIgnored let audioEngine = RealtimeAudioEngine()
    @ObservationIgnored var harnessBridge: HarnessLiveVoiceBridge = .shared

    // MARK: 目标画布绑定

    private enum AttachedSurface {
        case none
        case paper(
            session: WeakBox<EditorSession>,
            writingStyle: @MainActor () -> IBWritingStyleState,
            toolSwitch: (@MainActor (String) -> Bool)?,
            brushStyle: (@MainActor (ToolboxActionCommand) -> Bool)?
        )
        case html(
            controller: WeakBox<HTMLCoursewareWorkspaceController>
        )
        case harness
    }

    private final class WeakBox<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    @ObservationIgnored private var surface: AttachedSurface = .none
    @ObservationIgnored private var transport: (any RealtimeSessionTransport)?
    @ObservationIgnored private var eventLoopTask: Task<Void, Never>?
    /// 原生全双工音频上行与静音收口 `finishAudioInputTurn()` 的严格 FIFO 串行链，防止尾包 PCM 与收口帧乱序超车。
    @ObservationIgnored private var rawAudioUploadTailTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleClearTask: Task<Void, Never>?
    @ObservationIgnored private var userTranscriptClearTask: Task<Void, Never>?
    @ObservationIgnored private var actionHintClearTask: Task<Void, Never>?
    @ObservationIgnored private var configCache: RealtimeSessionConfig?
    @ObservationIgnored private var hasFallenBackToStreaming: Bool = false
    @ObservationIgnored private var turnUserUtterance: String = ""
    @ObservationIgnored private var turnAssistantText: String = ""
    @ObservationIgnored private var turnCommittedActionCount: Int = 0
    /// 本轮是否已经执行过页面跳转/新建页导航动作（用于前置导航防漏守护去重）。
    @ObservationIgnored private var turnHasExecutedNavigation: Bool = false
    /// 本轮是否已发生过翻页/滚动/缩放等改变视口的导航（发生后旧页截图、旧导演决策与旧页避让均作废）。
    @ObservationIgnored private var navigatedDuringCurrentTurn: Bool = false
    /// 本轮翻页/新建页后锁定的纸张目标页 ID，防止连续滚动多页同屏时后续画图误落回相邻页。
    @ObservationIgnored private var pinnedTargetPaperPageID: UUID?
    /// 当前是否处于一轮指令执行中（供连续续说口令等待前一轮完成再接续，避免过早取消前置翻页）。
    @ObservationIgnored private var isTurnRequestInFlight: Bool = false
    /// 防止 `connect()` 异步投递的首个握手 `.listening` 被晚消费时误结束刚发起的 `sendQuickText` 轮次。
    @ObservationIgnored private var ignoreInitialConnectListening: Bool = false
    @ObservationIgnored private var pendingContinuationUtterances: [String] = []
    @ObservationIgnored private var turnInFlightSafetyTask: Task<Void, Never>?
    @ObservationIgnored private var deepSeekCloudASRDisabled: Bool = false
    @ObservationIgnored private var deepSeekASRTask: Task<Void, Never>?
    @ObservationIgnored private var pendingLocalFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var latestLocalSpeechPreview: String = ""
    @ObservationIgnored private var lastDispatchedUtteranceText: String = ""
    @ObservationIgnored private var lastDispatchedUtteranceAt: Date = .distantPast
    /// Barge-In / 手动打断后至收到传输层 `.interrupted`（或开启新一轮）前抑制在途尾随音频块，防止已入流的残余 PCM/TTS 倒灌重新静音麦。
    @ObservationIgnored private var suppressOutputAudioUntilInterrupted: Bool = false
    /// 记录最近 AI 播报正文与播音结束时间，供延迟打断过滤器识别非 VPIO 扬声器自听回声。
    @ObservationIgnored private var recentAssistantSpokenText: String = ""
    @ObservationIgnored private var lastAssistantPlaybackEndedAt: CFTimeInterval?
    /// 延迟打断显式调用 `activeTransport.interrupt()` 产生的自发 `.interrupted` 回执计数，避免误杀刚启动的新轮次。
    @ObservationIgnored private var expectedDeferredInterruptEventsToIgnore: Int = 0
    /// 原生全双工通道本轮是否已收到通过有效校验的用户转写文字，防止环境噪音触发的空 `.interrupted` 误中止在途流水线。
    @ObservationIgnored private var hasValidUserTranscriptForActiveNativeTurn: Bool = false
    /// 按住说话期间已产出的局部定稿片段（按住中不提前派发，待松手统一合并发送；上滑取消时全部丢弃）。
    @ObservationIgnored private var pushToTalkAccumulatedFragments: [String] = []
    @ObservationIgnored private var pushToTalkFlushFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPushToTalkStartAfterActivation: Bool = false
    @ObservationIgnored private var suppressNativeTranscriptAfterCancelledPTTUntil: CFTimeInterval = 0
    @ObservationIgnored private static let voiceInputModeStorageKey = "inkbridge.liveVoice.inputMode.v1"

    /// 当前是否有正在执行的操作、思维/工具/落墨/流水线或在途扬声器播报。
    var isOperationCurrentlyExecuting: Bool {
        isTurnRequestInFlight
            || pipelineEngine.state.isRunning
            || state == .thinking
            || state == .speaking
            || isWritingInk
            || audioEngine.isPlayingAnyOutput
    }

    private var isWithinSpeakerEchoWindow: Bool {
        guard !audioEngine.isHardwareVPIOActive else { return false }
        if audioEngine.isPlayingAnyOutput { return true }
        if let endedAt = lastAssistantPlaybackEndedAt {
            return (CACurrentMediaTime() - endedAt) <= 0.45
        }
        return false
    }

    private func recordAssistantSpokenText(_ text: String, reset: Bool = false) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if reset || recentAssistantSpokenText.isEmpty {
            recentAssistantSpokenText = String(cleaned.suffix(360))
        } else {
            recentAssistantSpokenText = String((recentAssistantSpokenText + " " + cleaned).suffix(360))
        }
    }
    private struct PaperAIFigurePageMemory {
        var pageID: UUID
        var pageBounds: CGRect
        var constituentPageRects: [CGRect]
        var figureKind: String
        var updatedAt: Date
    }

    /// 记录各页面/场景中近期 AI 落笔占据的视口矩形，供后续落笔自动防重叠避让（HTML/通用场景使用）。
    @ObservationIgnored private var recentAIWriteRectsByScene: [String: [CGRect]] = [:]
    /// 纸张 / PDF / 40,000×40,000 无限白板专用：以页内点坐标记录近期 AI 落笔包围盒，在平移/缩放后实时反投影回当前视口，彻底根治缩放或滚屏后陈旧视口占用框把后续板书不断挤向右下角的问题。
    @ObservationIgnored private var recentPaperAIWritePageRects: [UUID: [CGRect]] = [:]
    /// 纸张 / PDF / 无限白板专用：以页内点坐标记录最近一轮 AI 绘制图形，使缩放后追问「补上坐标轴」仍能精准对齐原图。
    @ObservationIgnored private var recentPaperAIFigureByPage: [UUID: PaperAIFigurePageMemory] = [:]
    @ObservationIgnored private var lastPaperTurnGeometrySignature: String?
    @ObservationIgnored private var pdfLandmarks: (signature: String, lines: [(String, CGRect)])?
    @ObservationIgnored private var constructedThisTurn: Set<String> = []
    @ObservationIgnored private var captionedThisTurn: Set<String> = []
    @ObservationIgnored private var frozenPreviousPaperFigureForTurn: RecentAIFigureMemory?
    /// 记录各页面/场景中最近一次 AI 落笔包含的笔画数，供 `erase_ink(scope="last")` 整组擦除（如「换一个函数图」）。
    @ObservationIgnored private var lastCommittedAIStrokeCountByScene: [String: Int] = [:]
    /// 轮次级成组几何避让与连续书写流式游标协调器（防叠画原图、保持同组几何相对位置、连续换行不盖底部导航按钮）。
    @ObservationIgnored private var turnLayoutCoordinator = RealtimeTurnLayoutCoordinator()
    /// 伴生并发线程 2：「视觉排版导演 AI」客户端、在途任务、本轮决策与单轮统一便签路由器。
    @ObservationIgnored private let layoutDirectorClient = SpatialLayoutDirectorClient()
    @ObservationIgnored private var activeLayoutDirectorTask: Task<SpatialLayoutDirective?, Never>?
    @ObservationIgnored private var activeTurnLayoutDirective: SpatialLayoutDirective?
    @ObservationIgnored private var hasResolvedTurnLayoutDirective: Bool = false
    @ObservationIgnored private var layoutDirectorTurnSerial: Int = 0
    @ObservationIgnored private var dualAITurnRouter = RealtimeDualAITurnRouter()
    /// Agentic 多步/循环/自检流水线状态机与缓存填空槽。
    @ObservationIgnored private var pipelineEngine = SkydivePipelineEngine()
    @ObservationIgnored private var isExecutingPipelineContinuationTurn: Bool = false
    @ObservationIgnored private var cachedBlankSlots: (signature: String, slots: [RealtimeBlankSlot])?

    init() {
        self.showSubtitles = UnifiedAIServiceStore.shared.bindings.realtimeVoice.showSubtitles
        if let rawMode = UserDefaults.standard.string(forKey: Self.voiceInputModeStorageKey),
           let savedMode = SkydiveVoiceInputMode(rawValue: rawMode) {
            self.voiceInputMode = savedMode
        } else {
            self.voiceInputMode = .pushToTalk
        }
        committer.onCrossPageCommitNotice = { [weak self] message in
            self?.showTransientActionHint(message, duration: 2.8)
        }
        committer.onStrokesCommitted = { [weak self] strokeCount, _ in
            guard let self else { return }
            self.showTransientActionHint("已落笔（\(strokeCount) 笔）", duration: 2.2)
            // AI 落笔提交后立即失效旧画面缓存并在 350ms 后静默重抓一帧，确保下一句对话立刻看清刚写好的笔迹
            self.fusionCoordinator.invalidateCachedFrame()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        }
    }

    // MARK: - 绑定目标编辑场景

    /// 绑定纸张 / PDF / 无限白板编辑器（场景 B）。
    func attachPaper(
        session: EditorSession,
        writingStyleProvider: @escaping @MainActor () -> IBWritingStyleState,
        structuredContextProvider: @escaping @MainActor () async -> String?,
        toolSwitchHandler: (@MainActor (String) -> Bool)? = nil,
        brushStyleHandler: (@MainActor (ToolboxActionCommand) -> Bool)? = nil
    ) {
        surface = .paper(
            session: WeakBox(session),
            writingStyle: writingStyleProvider,
            toolSwitch: toolSwitchHandler,
            brushStyle: brushStyleHandler
        )

        committer.stagingOverlayView.viewportSource = (session.canvas as? PageStackController)?.viewIfLoaded
        fusionCoordinator.viewportBoundsProvider = { [weak session] in session?.canvas?.canvasViewportBounds }
        fusionCoordinator.canvasGeometryProvider = { [weak self] in self?.canvasGeometryJSON(in: $0) }
        fusionCoordinator.captureViewportImage = { [weak session] in
            await (session?.canvas as? PageStackController)?.captureFlashFreeViewportImage(maxLongEdge: 640)
        }
        fusionCoordinator.currentSceneKeyProvider = { [weak session] in
            guard let session else { return nil }
            return "page:\(session.currentPage + 1)"
        }
        fusionCoordinator.viewportGeometrySignatureProvider = { [weak self, weak session] in
            self?.resolvePaperGeometrySignature(for: session)
        }
        fusionCoordinator.structuredContextProvider = { [weak self, weak session] in
            let base = await structuredContextProvider()
            guard let self, let session else { return base }
            let vp = session.canvas?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
            if let stack = session.canvas as? PageStackController,
               let sig = self.resolvePaperGeometrySignature(for: session), sig != self.pdfLandmarks?.signature {
                let lines = await stack.visiblePDFTextLines()
                if sig == self.resolvePaperGeometrySignature(for: session) { self.pdfLandmarks = (sig, lines) }
            }
            await self.refreshPaperBlanksIfNeeded(session)
            let landmarks = self.resolvePaperPageLandmarks(for: session, viewportBounds: vp)
            guard !landmarks.isEmpty,
                  let data = try? JSONSerialization.data(
                      withJSONObject: ["page_landmarks": landmarks.map(\.promptJSONObject)],
                      options: [.sortedKeys]
                  ),
                  let lmJSON = String(data: data, encoding: .utf8) else {
                return base
            }
            if let base, !base.isEmpty {
                return "\(base)\n\(lmJSON)"
            }
            return lmJSON
        }
        fusionCoordinator.occupiedRectsProvider = { [weak self, weak session] in
            guard let self else { return [] }
            let vp = session?.canvas?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
            let recent = self.currentRecentAIRectsInViewport(
                for: self.currentSceneKeyForInkHistory(),
                viewportBounds: vp
            )
            let stickyRects = session?.visibleStickyNotesInViewport()
                .filter { !$0.isPeeled }
                .map(\.viewportRect) ?? []
            return recent + stickyRects
        }
        fusionCoordinator.safeContentBoundsProvider = { [weak self, weak session] viewport in
            self?.resolveVisiblePaperSafeBounds(for: session, fallbackViewport: viewport)
                ?? StrokeSynthesisAnchorContext.defaultSafeBounds(in: viewport)
        }
        fusionCoordinator.latestUtteranceHintProvider = { [weak self] in
            self?.turnUserUtterance
        }
        fusionCoordinator.recentAIFigureContextProvider = { [weak self] in
            guard let self else { return nil }
            return self.resolvedCurrentRecentFigure(for: self.currentSceneKeyForInkHistory())
        }
        fusionCoordinator.activeStickyNotesProvider = { [weak session] in
            guard let session else { return [] }
            return session.visibleStickyNotesInViewport().map(Self.mapStickyNoteSummary)
        }
        fusionCoordinator.committedAIItemsProvider = { [weak self] viewport in
            guard let self else { return [] }
            return self.currentVisibleCommittedAIItems(in: viewport)
        }
        fusionCoordinator.blankSlotsProvider = { [weak self] viewport in
            guard let self else { return [] }
            return self.currentVisibleBlankSlots(in: viewport)
        }
        fusionCoordinator.ownsLaserSourceView = { [weak session] sourceView in
            guard let stackView = (session?.canvas as? PageStackController)?.view else { return false }
            return sourceView.isDescendant(of: stackView)
        }
    }

    /// 绑定 HTML 互动课件编辑器（场景 B）。
    func attachHTML(
        controller: HTMLCoursewareWorkspaceController,
        structuredContextProvider: @escaping @MainActor () async -> String?
    ) {
        surface = .html(controller: WeakBox(controller))

        committer.stagingOverlayView.viewportSource = controller.hostViewController?.htmlInkViewportView
        fusionCoordinator.viewportBoundsProvider = { [weak controller] in
            guard let controller else { return nil }
            return HTMLLiveInkCommitRegistry.shared.delegate(for: controller)?.htmlViewportBounds
        }
        fusionCoordinator.canvasGeometryProvider = { [weak self] in self?.canvasGeometryJSON(in: $0) }
        fusionCoordinator.captureViewportImage = { [weak controller] in
            guard let controller,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
                return nil
            }
            return await delegate.captureHTMLPureViewportImage()
        }
        fusionCoordinator.currentSceneKeyProvider = { [weak controller] in
            controller?.currentSceneKey
        }
        fusionCoordinator.viewportGeometrySignatureProvider = { [weak controller] in
            controller?.viewportGeometrySignature
        }
        fusionCoordinator.structuredContextProvider = structuredContextProvider
        fusionCoordinator.occupiedRectsProvider = { [weak self, weak controller] in
            guard let self else { return [] }
            let recent = self.recentAIWriteRectsByScene[self.currentSceneKeyForInkHistory()] ?? []
            guard let controller,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
                return recent
            }
            return recent + delegate.occupiedHTMLViewportRects
        }
        fusionCoordinator.safeContentBoundsProvider = { viewport in
            StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)
        }
        fusionCoordinator.latestUtteranceHintProvider = { [weak self] in
            self?.turnUserUtterance
        }
        fusionCoordinator.recentAIFigureContextProvider = { [weak self] in
            guard let self else { return nil }
            return self.turnLayoutCoordinator.recentAIFigure(for: self.currentSceneKeyForInkHistory())
        }
        fusionCoordinator.activeStickyNotesProvider = { [weak controller] in
            guard let controller else { return [] }
            return controller.visibleStickyNotesInViewport().map(Self.mapStickyNoteSummary)
        }
        fusionCoordinator.committedAIItemsProvider = { [weak self] viewport in
            guard let self else { return [] }
            return self.currentVisibleCommittedAIItems(in: viewport)
        }
        fusionCoordinator.blankSlotsProvider = { [weak self] viewport in
            guard let self else { return [] }
            return self.currentVisibleBlankSlots(in: viewport)
        }
        fusionCoordinator.ownsLaserSourceView = { [weak controller] sourceView in
            guard let hostView = controller?.hostViewController?.view else { return false }
            return sourceView.isDescendant(of: hostView)
        }
    }

    /// 绑定 Harness 课件工坊实时联动模式（场景 A）。
    func attachHarness(bridge: HarnessLiveVoiceBridge = .shared) {
        harnessBridge = bridge
        surface = .harness

        fusionCoordinator.captureViewportImage = { nil }
        fusionCoordinator.currentSceneKeyProvider = { nil }
        fusionCoordinator.viewportGeometrySignatureProvider = { nil }
        fusionCoordinator.structuredContextProvider = { [weak bridge] in
            await bridge?.currentSlideSummary()
        }
        fusionCoordinator.activeStickyNotesProvider = { [] }
        fusionCoordinator.ownsLaserSourceView = { _ in false }
    }

    // MARK: - 讲题模式显式隔离开关（规范第 04.1 & 06.3 节）

    /// 讲题模式启动时调用：立即冻结普通语音助手的全部事件循环、自动朗读、自动补写、激光视觉回调并彻底释放/移交音频设备。
    func suspendForTeachingSession(windowID: String) {
        if !isSuspendedForTeaching {
            suspendedTeachingSnapshot = (showSubtitles: showSubtitles, isSpeakerMuted: isSpeakerMuted)
        }
        isSuspendedForTeaching = true
        teachingTakeoverWindowID = windowID
        suppressOutputAudioUntilInterrupted = true
        stop(preserveError: false)
    }

    /// 讲题模式结束时调用：恢复普通语音助手原显示配置，**绝不自动开麦或自动重连**。
    func resumeAfterTeachingSession(windowID: String) {
        guard isSuspendedForTeaching else { return }
        if let owner = teachingTakeoverWindowID, owner != windowID, owner != "live-voice-handoff" {
            return
        }
        isSuspendedForTeaching = false
        teachingTakeoverWindowID = nil
        if let snapshot = suspendedTeachingSnapshot {
            showSubtitles = snapshot.showSubtitles
            isSpeakerMuted = snapshot.isSpeakerMuted
            suspendedTeachingSnapshot = nil
        }
        // 严格保持未开麦空闲态
        isActive = false
        state = .idle
    }

    /// 仅识别明确的「讲这道题 / 讲题模式」切换口令（绝不做题目内容匹配）。
    static func isExplicitTeachProblemCommand(_ rawText: String) -> Bool {
        let normalized = rawText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "。", with: "")
            .replacingOccurrences(of: "？", with: "")
            .replacingOccurrences(of: "！", with: "")
        guard !normalized.isEmpty, normalized.count <= 24 else { return false }
        let triggers = [
            "讲这道题",
            "讲一下这道题",
            "帮我讲这道题",
            "给我讲这道题",
            "老师讲这道题",
            "讲这题",
            "进入讲题",
            "开始讲题",
            "打开讲题"
        ]
        return triggers.contains { normalized.contains($0) }
    }

    @discardableResult
    private func handoffToTeachingModeIfRequested(_ utterance: String) -> Bool {
        guard !isSuspendedForTeaching,
              let handoff = onRequestEnterTeachingMode,
              Self.isExplicitTeachProblemCommand(utterance) else {
            return false
        }
        let laserRect = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
            ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
            : nil
        // 先彻底冻结普通助手并移交音频，再切入讲题模式，杜绝双助手同时答同一句话
        suspendForTeachingSession(windowID: teachingTakeoverWindowID ?? "live-voice-handoff")
        handoff(utterance, laserRect)
        return true
    }

    // MARK: - 会话生命周期控制

    func toggleSession() {
        guard !isSuspendedForTeaching else { return }
        if isActive || state == .connecting {
            stop()
        } else {
            Task { @MainActor [weak self] in
                await self?.start()
            }
        }
    }

    func start() async {
        guard !isSuspendedForTeaching else { return }
        guard !isActive, state != .connecting else { return }
        lastError = nil
        liveSubtitle = ""
        userLiveTranscript = ""
        assistantLiveTranscript = ""
        activeActionHint = nil
        isSpeechDetected = false
        isTextOnlySession = false
        hasFallenBackToStreaming = false
        deepSeekCloudASRDisabled = false
        latestLocalSpeechPreview = ""
        suppressOutputAudioUntilInterrupted = false
        recentAssistantSpokenText = ""
        lastAssistantPlaybackEndedAt = nil
        expectedDeferredInterruptEventsToIgnore = 0
        hasValidUserTranscriptForActiveNativeTurn = false
        resetTurnTracking()

        let store = UnifiedAIServiceStore.shared
        showSubtitles = store.bindings.realtimeVoice.showSubtitles

        let includeCoursewareTools = shouldIncludeCoursewareTools()
        let config: RealtimeSessionConfig
        do {
            config = try RealtimeTransportFactory.resolveConfig(
                from: store,
                includeCoursewareTools: includeCoursewareTools
            )
        } catch {
            lastError = error.localizedDescription
            state = .failed
            return
        }

        // 先检查麦克风权限，无权限立即清晰提示（无需白等网络握手）
        let micGranted = await RealtimeAudioEngine.requestMicrophonePermission()
        guard micGranted else {
            lastError = RealtimeAudioEngine.AudioEngineError.microphoneDenied.localizedDescription
            state = .failed
            return
        }

        var effectiveConfig: RealtimeSessionConfig
        let modelSupportsNativeRealtime = UnifiedAIServiceStore.isNativeRealtimeModel(
            config.model,
            provider: config.protocolKind
        )
        if config.transportKind != .streamingFallback,
           config.transportKind != .auto,
           !modelSupportsNativeRealtime {
            // 用户所选为常规模型（如 gemini-4-helium / gemini-2.5-flash / k3.2-flash / deepseek-chat）：
            // 直接 0 延迟走流式极速模式，不再白等必败的原生 WebSocket 握手。
            effectiveConfig = RealtimeTransportFactory.makeStreamingFallbackConfig(from: config)
        } else {
            effectiveConfig = config
        }
        let localVoicePrefs = store.bindings.localVoice
        effectiveConfig.preferLocalNeuTTS = localVoicePrefs.preferLocalNeuTTS
        effectiveConfig.preferredNeuTTSVoiceID = localVoicePrefs.preferredNeuTTSVoiceID
        effectiveConfig.fallbackToSystemVoiceWhenLocalTTSMissing = localVoicePrefs.fallbackToSystemVoiceWhenModelMissing

        configCache = effectiveConfig
        activeTransportLabel = effectiveConfig.transportKind.shortDisplayName
        activeModelName = effectiveConfig.model
        isFallbackStreamingMode = (effectiveConfig.transportKind == .streamingFallback || effectiveConfig.transportKind == .auto)
        isSpeakerMuted = !effectiveConfig.enableVoicePlayback
        state = .connecting

        if !isFallbackStreamingMode {
            // 原生实时通道（Gemini Live / OpenAI Realtime）：先完成 setupComplete 握手（默认 4s 超时），再开启音频流，失败则自动无感降级
            let nativeTransport = RealtimeTransportFactory.makeTransport(config: effectiveConfig)
            transport = nativeTransport
            startEventLoop(for: nativeTransport)
            do {
                try await nativeTransport.connect()
                try await finishActivatingSession(with: nativeTransport, config: effectiveConfig)
            } catch {
                await nativeTransport.disconnect()
                // 原生实时握手超时或服务端拒绝（1007/1008/403/404）：自动无感降级到流式极速模式
                do {
                    try await activateStreamingFallbackSession(
                        from: effectiveConfig,
                        notice: "已自动切至流式极速模式"
                    )
                } catch {
                    stop(preserveError: true)
                    lastError = error.localizedDescription
                    state = .failed
                }
            }
        } else {
            // 用户选择的常规模型直接 0 延迟走流式极速模式（注入本地 NeuTTS Mini 1 引擎）
            let streamingTransport = StreamingVoiceFallbackTransport(
                config: effectiveConfig,
                localTTSEngine: NeuTTSLocalEngine.shared
            )
            transport = streamingTransport
            startEventLoop(for: streamingTransport)
            do {
                try await streamingTransport.connect()
                try await finishActivatingSession(with: streamingTransport, config: effectiveConfig)
            } catch {
                stop(preserveError: true)
                lastError = error.localizedDescription
                state = .failed
            }
        }
    }

    func retrySession() {
        lastError = nil
        if isActive || state == .connecting {
            stop()
        }
        Task { @MainActor [weak self] in
            await self?.start()
        }
    }

    func toggleSubtitles() {
        let next = !showSubtitles
        showSubtitles = next
        UnifiedAIServiceStore.shared.updateRealtimeVoiceBinding { binding in
            binding.showSubtitles = next
        }
        if !next {
            liveSubtitle = ""
            userLiveTranscript = ""
            assistantLiveTranscript = ""
        }
    }

    func syncSubtitlePreferenceFromStore() {
        showSubtitles = UnifiedAIServiceStore.shared.bindings.realtimeVoice.showSubtitles
    }

    func stop(preserveError: Bool = false) {
        isActive = false
        eventLoopTask?.cancel()
        eventLoopTask = nil
        rawAudioUploadTailTask?.cancel()
        rawAudioUploadTailTask = nil
        subtitleClearTask?.cancel()
        subtitleClearTask = nil
        userTranscriptClearTask?.cancel()
        userTranscriptClearTask = nil
        actionHintClearTask?.cancel()
        actionHintClearTask = nil
        deepSeekASRTask?.cancel()
        deepSeekASRTask = nil
        pendingLocalFallbackTask?.cancel()
        pendingLocalFallbackTask = nil
        turnInFlightSafetyTask?.cancel()
        turnInFlightSafetyTask = nil
        isTurnRequestInFlight = false
        ignoreInitialConnectListening = false
        pendingContinuationUtterances.removeAll()
        latestLocalSpeechPreview = ""

        fusionCoordinator.stopObservingLaser()
        fusionCoordinator.onFusedFrameReady = nil
        fusionCoordinator.invalidateCachedFrame()
        audioEngine.captureUtteranceWAVForCloudASR = false
        audioEngine.onUtteranceWAVCaptured = nil
        audioEngine.onPlaybackStateChanged = nil
        audioEngine.stop()
        committer.stagingOverlayView.clearAll()
        recentAIWriteRectsByScene.removeAll()
        recentPaperAIWritePageRects.removeAll()
        recentPaperAIFigureByPage.removeAll()
        lastPaperTurnGeometrySignature = nil
        frozenPreviousPaperFigureForTurn = nil
        lastCommittedAIStrokeCountByScene.removeAll()
        turnLayoutCoordinator.resetAll()
        cancelLayoutDirectorAndResetTurn()
        dualAITurnRouter.resetAll()
        pipelineEngine.reset()
        pipelineState = pipelineEngine.state
        isExecutingPipelineContinuationTurn = false
        cachedBlankSlots = nil

        let oldTransport = transport
        transport = nil
        if let oldTransport {
            Task {
                await oldTransport.disconnect()
            }
        }

        micLevel = 0
        isSpeechDetected = false
        isMuted = false
        isPushToTalkActive = false
        isPushToTalkCancelling = false
        pendingPushToTalkStartAfterActivation = false
        pushToTalkAccumulatedFragments.removeAll()
        pushToTalkFlushFallbackTask?.cancel()
        pushToTalkFlushFallbackTask = nil
        suppressNativeTranscriptAfterCancelledPTTUntil = 0
        isTextOnlySession = false
        suppressOutputAudioUntilInterrupted = false
        recentAssistantSpokenText = ""
        lastAssistantPlaybackEndedAt = nil
        expectedDeferredInterruptEventsToIgnore = 0
        hasValidUserTranscriptForActiveNativeTurn = false
        activeActionHint = nil
        liveSubtitle = ""
        userLiveTranscript = ""
        assistantLiveTranscript = ""
        resetTurnTracking()
        if !preserveError {
            lastError = nil
            state = .idle
        }
    }

    func toggleMute() {
        guard isActive else { return }
        if isTextOnlySession {
            // 文字快捷口令模式下点开麦克风按钮，直接尝试平滑升格为全语音模式
            stop()
            Task { @MainActor [weak self] in
                await self?.start()
            }
            return
        }
        setMuted(!isMuted)
    }

    /// 切换 Skydive 语音输入交互模式（微信式「按住说话」 vs 持续开麦「自由对话」）。
    func setVoiceInputMode(_ mode: SkydiveVoiceInputMode) {
        guard voiceInputMode != mode else { return }
        voiceInputMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.voiceInputModeStorageKey)
        guard isActive, !isTextOnlySession else { return }
        switch mode {
        case .pushToTalk:
            if isPushToTalkActive {
                endPushToTalk(cancelled: true)
            } else {
                isSpeechDetected = false
                isMuted = true
                audioEngine.setMuted(true, flushPendingSpeech: false)
            }
            showTransientActionHint("已切至按住说话模式", duration: 1.6)
        case .freeHands:
            isPushToTalkActive = false
            isPushToTalkCancelling = false
            pendingPushToTalkStartAfterActivation = false
            pushToTalkAccumulatedFragments.removeAll()
            pushToTalkFlushFallbackTask?.cancel()
            pushToTalkFlushFallbackTask = nil
            setMuted(false)
            showTransientActionHint("已切至自由对话模式", duration: 1.6)
        }
    }

    func toggleVoiceInputMode() {
        setVoiceInputMode(voiceInputMode == .pushToTalk ? .freeHands : .pushToTalk)
    }

    /// 微信式「按住说话」按下：立即开启麦克风收音（若尚未启动会话则自动建连并开启），绝不提前打断在途操作或播报。
    func beginPushToTalk() {
        guard !isSuspendedForTeaching else { return }
        if voiceInputMode != .pushToTalk {
            voiceInputMode = .pushToTalk
            UserDefaults.standard.set(SkydiveVoiceInputMode.pushToTalk.rawValue, forKey: Self.voiceInputModeStorageKey)
        }
        lastError = nil
        pushToTalkFlushFallbackTask?.cancel()
        pushToTalkFlushFallbackTask = nil
        pendingLocalFallbackTask?.cancel()
        pendingLocalFallbackTask = nil
        pushToTalkAccumulatedFragments.removeAll()
        latestLocalSpeechPreview = ""
        isPushToTalkActive = true
        isPushToTalkCancelling = false

        if !isActive || isTextOnlySession {
            pendingPushToTalkStartAfterActivation = true
            if isTextOnlySession {
                stop()
                isPushToTalkActive = true
                isPushToTalkCancelling = false
                pendingPushToTalkStartAfterActivation = true
            }
            if state != .connecting {
                Task { @MainActor [weak self] in
                    await self?.start()
                }
            }
            return
        }

        isMuted = false
        audioEngine.beginPushToTalkCapture()
    }

    /// 更新微信式「按住说话」手指上滑取消态（上滑距离 >= 48pt 为 `true`）。
    func updatePushToTalkCancelling(_ cancelling: Bool) {
        guard isPushToTalkActive, isPushToTalkCancelling != cancelling else { return }
        isPushToTalkCancelling = cancelling
    }

    /// 微信式「按住说话」松手：
    /// - `cancelled == true`（上滑取消）：立即关闭麦克风并丢弃本次音频缓冲，不发送、不打断当前任务；
    /// - `cancelled == false`（松开发送）：立即关闭麦克风并冲刷完整按住音频转写后直接发送。
    func endPushToTalk(cancelled: Bool) {
        guard isPushToTalkActive || pendingPushToTalkStartAfterActivation else { return }
        let shouldCancel = cancelled || isPushToTalkCancelling
        isPushToTalkActive = false
        isPushToTalkCancelling = false
        pendingPushToTalkStartAfterActivation = false
        pushToTalkFlushFallbackTask?.cancel()
        pushToTalkFlushFallbackTask = nil

        if shouldCancel {
            pushToTalkAccumulatedFragments.removeAll()
            pendingLocalFallbackTask?.cancel()
            pendingLocalFallbackTask = nil
            deepSeekASRTask?.cancel()
            deepSeekASRTask = nil
            latestLocalSpeechPreview = ""
            userLiveTranscript = ""
            isSpeechDetected = false
            isMuted = true
            suppressNativeTranscriptAfterCancelledPTTUntil = CACurrentMediaTime() + 1.2
            audioEngine.endPushToTalkCapture(discard: true)
            if activeActionHint == nil {
                showTransientActionHint("已取消发送", duration: 1.2)
            }
            return
        }

        isSpeechDetected = false
        isMuted = true
        guard isActive, !isTextOnlySession else {
            pushToTalkAccumulatedFragments.removeAll()
            return
        }

        audioEngine.endPushToTalkCapture(discard: false)
        if let activeTransport = transport, activeTransport.consumesRawAudioStream {
            enqueueRawAudioTransportOp {
                await activeTransport.finishAudioInputTurn()
            }
        }

        // 若按住期间已有局部定稿片段累积，而松手瞬间已无剩余尾音可冲刷，则在短暂等待后自动合并发送，防丢句
        if !pushToTalkAccumulatedFragments.isEmpty, let activeTransport = transport, !activeTransport.consumesRawAudioStream {
            pushToTalkFlushFallbackTask = Task { @MainActor [weak self, weak activeTransport] in
                try? await Task.sleep(for: .milliseconds(720))
                guard !Task.isCancelled, let self, let activeTransport, self.isActive else { return }
                let combined = self.consumePushToTalkCombinedText(appending: nil)
                guard !combined.isEmpty else { return }
                self.dispatchFinalUtteranceIfUnique(combined, to: activeTransport)
            }
        }
    }

    private func consumePushToTalkCombinedText(appending tail: String?) -> String {
        var parts = pushToTalkAccumulatedFragments
        pushToTalkAccumulatedFragments.removeAll()
        if let tail {
            let trimmedTail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTail.isEmpty, parts.last != trimmedTail {
                parts.append(trimmedTail)
            }
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 切换麦克风静音状态（未暂停/未结束会话）：
    /// - 关闭麦克风瞬间立刻结算尚未提交的末段语音（端侧 SenseVoice / SFSpeech / 云端 WAV 冲刷；
    ///   原生全双工通道按协议发送 `audioStreamEnd` / `input_audio_buffer.commit` 提示服务端开始思考）；
    /// - 绝不中断、取消或阻滞在途思考、工具执行、落墨提交、语音播报、快捷文本输入与 `SkydivePipelineEngine` 多步流水线；
    /// - 仅屏蔽静音后的后续新麦克风输入，取消静音后无缝恢复收音。
    func setMuted(_ muted: Bool) {
        guard isActive, !isTextOnlySession else { return }
        guard isMuted != muted else { return }
        isMuted = muted
        if muted {
            isSpeechDetected = false
            audioEngine.setMuted(true, flushPendingSpeech: true)
            if let activeTransport = transport, activeTransport.consumesRawAudioStream {
                enqueueRawAudioTransportOp {
                    await activeTransport.finishAudioInputTurn()
                }
            }
        } else {
            audioEngine.setMuted(false)
        }
    }

    func toggleSpeaker() {
        isSpeakerMuted.toggle()
        audioEngine.setSpeakerMuted(isSpeakerMuted)
        let enableVoice = !isSpeakerMuted
        UnifiedAIServiceStore.shared.updateRealtimeVoiceBinding { binding in
            binding.enableVoicePlayback = enableVoice
        }
    }

    /// 立即打断 AI 当前播报并清空待播音缓冲（同时立即取消在途视觉排版导演任务、中止流水线并递增轮次序号防串轮）。
    func interruptNow() {
        expectedDeferredInterruptEventsToIgnore = 0
        hasValidUserTranscriptForActiveNativeTurn = false
        cancelLayoutDirectorAndResetTurn()
        pipelineEngine.abortExternally(reason: "已打断当前任务")
        pipelineState = pipelineEngine.state
        isExecutingPipelineContinuationTurn = false
        pendingContinuationUtterances.removeAll()
        isTurnRequestInFlight = false
        turnInFlightSafetyTask?.cancel()
        turnInFlightSafetyTask = nil
        rawAudioUploadTailTask?.cancel()
        rawAudioUploadTailTask = nil
        audioEngine.flushPlaybackImmediately()
        if let transport {
            suppressOutputAudioUntilInterrupted = true
            Task { await transport.interrupt() }
        }
        if isActive {
            state = .listening
        }
    }

    /// 供悬浮胶囊进度条一键中止当前多步/循环/自检指令流水线。
    func abortActivePipeline() {
        interruptNow()
        showTransientActionHint("已中止指令流水线", duration: 1.8)
    }

    func dismissError() {
        lastError = nil
        if !isActive {
            state = .idle
        }
    }

    /// 支持无麦克风环境、权限受限态或安静环境下快捷文本直发（如直测「写个 1+2=3」立即落笔）。
    func sendQuickText(_ text: String) {
        guard !isSuspendedForTeaching else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if handoffToTeachingModeIfRequested(trimmed) { return }

        Task { @MainActor [weak self] in
            guard let self, !self.isSuspendedForTeaching else { return }
            self.lastError = nil
            self.showSubtitles = UnifiedAIServiceStore.shared.bindings.realtimeVoice.showSubtitles

            // 若尚未开启会话，自动建立轻量纯文本流式通道（无需申请麦克风/语音识别权限）
            if !self.isActive || self.transport == nil {
                do {
                    try await self.startTextOnlyStreamingSession()
                } catch {
                    self.lastError = error.localizedDescription
                    self.state = .failed
                    return
                }
            }

            guard !self.isSuspendedForTeaching, let activeTransport = self.transport else { return }
            if self.isTurnRequestInFlight && RealtimeSpeechEndpointPolicy.isContinuationUtterance(trimmed) {
                self.enqueueContinuationUtterance(trimmed)
                return
            }
            self.pendingContinuationUtterances.removeAll()
            self.pipelineEngine.beginRun(utterance: trimmed)
            self.pipelineState = self.pipelineEngine.state
            self.isExecutingPipelineContinuationTurn = false
            self.beginInFlightTurnTracking()
            self.suppressOutputAudioUntilInterrupted = false
            self.turnUserUtterance = trimmed
            self.turnAssistantText = ""
            self.turnCommittedActionCount = 0
            self.turnHasExecutedNavigation = false
            self.navigatedDuringCurrentTurn = false
            self.pinnedTargetPaperPageID = nil
            self.fusionCoordinator.reEvaluateLatestAnchor(withUtterance: trimmed)
            let activeLaserBox = (self.fusionCoordinator.latestLaserAnchor?.isFresh == true)
                ? self.fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
                : nil
            self.beginTurnLayoutTracking(utterance: trimmed, activeLaserBox: activeLaserBox)
            self.beginDualAITurn()
            let expectedSerial = self.layoutDirectorTurnSerial
            self.showUserTranscript(trimmed, autoClearAfter: 4.0)
            self.state = .thinking
            if case .html(let controllerBox) = self.surface,
               let controller = controllerBox.value,
               controller.arePageLandmarksStale {
                await controller.refreshInteractiveContextForLiveVoice()
                guard self.isActive,
                      self.transport === activeTransport,
                      self.layoutDirectorTurnSerial == expectedSerial,
                      !Task.isCancelled else {
                    return
                }
            }
            let frame = await self.pushVisualFrame(to: activeTransport, force: false)
            guard self.isActive,
                  self.transport === activeTransport,
                  self.layoutDirectorTurnSerial == expectedSerial,
                  !Task.isCancelled else {
                return
            }
            // t = 0 瞬间与线程 1（内容 AI）并发拉起线程 2（视觉排版导演 AI）
            self.launchLayoutDirectorConcurrently(utterance: trimmed, visualFrame: frame)
            await activeTransport.sendTextUtterance(trimmed)
        }
    }

    // MARK: - 内部会话激活与自动降级编排

    private func shouldIncludeCoursewareTools() -> Bool {
        switch surface {
        case .harness:
            return true
        case .paper, .html, .none:
            return harnessBridge.isHarnessConnected
        }
    }

    private func finishActivatingSession(
        with activeTransport: any RealtimeSessionTransport,
        config: RealtimeSessionConfig
    ) async throws {
        configureAudioCallbacks(for: activeTransport)
        fusionCoordinator.onFusedFrameReady = { [weak self, weak activeTransport] frame in
            guard let self, let activeTransport, self.isActive, !self.isSuspendedForTeaching else { return }
            self.showTransientActionHint("已锁定激光笔圈选区", duration: 1.6)
            Task {
                await activeTransport.sendVisualFrame(frame)
            }
        }

        let localVoice = UnifiedAIServiceStore.shared.bindings.localVoice
        let localSenseVoiceReady = localVoice.preferLocalSenseVoiceASR
            ? await SherpaSenseVoiceEngine.shared.isAvailable
            : false
        let enableDeepSeekWAV = !activeTransport.consumesRawAudioStream
            && !localSenseVoiceReady
            && config.protocolKind == .deepseek
            && !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !deepSeekCloudASRDisabled
        audioEngine.captureUtteranceWAVForCloudASR = enableDeepSeekWAV

        let startInPushToTalkStandby = (voiceInputMode == .pushToTalk && !isPushToTalkActive)
        try await audioEngine.start(
            inputSampleRate: activeTransport.preferredInputSampleRate,
            outputSampleRate: 24_000,
            enableBargeIn: config.enableBargeIn,
            useFallbackSpeechRecognition: !activeTransport.consumesRawAudioStream,
            startMuted: startInPushToTalkStandby
        )
        audioEngine.setSpeakerMuted(isSpeakerMuted)
        if config.enableVoicePlayback && !isSpeakerMuted {
            audioEngine.prewarmLocalTTSEngineIfReady(force: true)
        }
        fusionCoordinator.startObservingLaser()

        isActive = true
        isTextOnlySession = false
        if voiceInputMode == .pushToTalk {
            if pendingPushToTalkStartAfterActivation && isPushToTalkActive {
                pendingPushToTalkStartAfterActivation = false
                isMuted = false
                audioEngine.beginPushToTalkCapture()
            } else {
                pendingPushToTalkStartAfterActivation = false
                isMuted = true
            }
        } else {
            isMuted = false
        }
        state = .listening

        // 原生实时 WebSocket 模式立刻推首帧；流式极速模式延迟 200ms 在后台静默预缓存一帧 640px 轻量画面，
        // 做到启动 0 闪屏 + 用户开口说完 0ms 复用缓存帧秒发请求。
        if activeTransport.consumesRawAudioStream {
            Task { @MainActor [weak self, weak activeTransport] in
                guard let self, let activeTransport, self.isActive else { return }
                await self.pushVisualFrame(to: activeTransport, force: true)
            }
        } else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        }
    }

    private func activateStreamingFallbackSession(
        from primaryConfig: RealtimeSessionConfig,
        notice: String
    ) async throws {
        hasFallenBackToStreaming = true
        var fallbackConfig = RealtimeTransportFactory.makeStreamingFallbackConfig(from: primaryConfig)
        let localVoicePrefs = UnifiedAIServiceStore.shared.bindings.localVoice
        fallbackConfig.preferLocalNeuTTS = localVoicePrefs.preferLocalNeuTTS
        fallbackConfig.preferredNeuTTSVoiceID = localVoicePrefs.preferredNeuTTSVoiceID
        fallbackConfig.fallbackToSystemVoiceWhenLocalTTSMissing = localVoicePrefs.fallbackToSystemVoiceWhenModelMissing
        configCache = fallbackConfig
        activeTransportLabel = fallbackConfig.transportKind.shortDisplayName
        activeModelName = fallbackConfig.model
        isFallbackStreamingMode = true
        state = .connecting

        audioEngine.stop()
        eventLoopTask?.cancel()
        eventLoopTask = nil
        rawAudioUploadTailTask?.cancel()
        rawAudioUploadTailTask = nil

        let streamingTransport = StreamingVoiceFallbackTransport(
            config: fallbackConfig,
            localTTSEngine: NeuTTSLocalEngine.shared
        )
        transport = streamingTransport
        ignoreInitialConnectListening = true
        startEventLoop(for: streamingTransport)
        try await streamingTransport.connect()
        try await finishActivatingSession(with: streamingTransport, config: fallbackConfig)
        showTransientActionHint("\(notice)（\(fallbackConfig.model)）", duration: 3.0)
    }

    private func recoverByFallingBackToStreaming(from primaryConfig: RealtimeSessionConfig) async {
        let pendingUtterance = turnUserUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldTransport = transport
        transport = nil
        if let oldTransport {
            await oldTransport.disconnect()
        }
        do {
            try await activateStreamingFallbackSession(
                from: primaryConfig,
                notice: "已自动切至流式极速模式"
            )
            lastError = nil
            if !pendingUtterance.isEmpty, turnCommittedActionCount == 0, let active = transport {
                beginDualAITurn()
                let expectedSerial = layoutDirectorTurnSerial
                let frame = await pushVisualFrame(to: active, force: true)
                guard isActive,
                      transport === active,
                      layoutDirectorTurnSerial == expectedSerial,
                      !Task.isCancelled else {
                    return
                }
                launchLayoutDirectorConcurrently(utterance: pendingUtterance, visualFrame: frame)
                await active.sendTextUtterance(pendingUtterance)
            }
        } catch {
            stop(preserveError: true)
            lastError = error.localizedDescription
            state = .failed
        }
    }

    private func startTextOnlyStreamingSession() async throws {
        var config = try RealtimeTransportFactory.resolveStreamingFallbackConfig(
            from: UnifiedAIServiceStore.shared,
            includeCoursewareTools: shouldIncludeCoursewareTools()
        )
        // 纯文本快捷会话未启动 audioEngine，强制静默且禁用付费云端 TTS，杜绝误扣费或卡死 `.speaking`
        config.enableVoicePlayback = false
        config.allowPaidCloudTTS = false
        config.cloudTTSCredentials = []
        config.systemInstruction = RealtimeToolSchemaRegistry.systemInstruction(
            includeCoursewareTools: config.includeCoursewareTools,
            enableVoicePlayback: false
        )
        configCache = config
        activeTransportLabel = config.transportKind.shortDisplayName
        activeModelName = config.model
        isFallbackStreamingMode = true
        isTextOnlySession = true
        isSpeakerMuted = true
        suppressOutputAudioUntilInterrupted = false
        state = .connecting

        let streamingTransport = StreamingVoiceFallbackTransport(
            config: config,
            localTTSEngine: NeuTTSLocalEngine.shared
        )
        transport = streamingTransport
        ignoreInitialConnectListening = true
        startEventLoop(for: streamingTransport)
        try await streamingTransport.connect()

        fusionCoordinator.onFusedFrameReady = { [weak self, weak streamingTransport] frame in
            guard let self, let streamingTransport, self.isActive, !self.isSuspendedForTeaching else { return }
            self.showTransientActionHint("已锁定激光笔圈选区", duration: 1.6)
            Task {
                await streamingTransport.sendVisualFrame(frame)
            }
        }
        fusionCoordinator.startObservingLaser()

        isActive = true
        isMuted = true
        state = .listening
    }

    private func resetTurnTracking() {
        turnUserUtterance = ""
        turnAssistantText = ""
        turnCommittedActionCount = 0
        turnHasExecutedNavigation = false
        navigatedDuringCurrentTurn = false
        pinnedTargetPaperPageID = nil
    }

    private func beginInFlightTurnTracking() {
        isTurnRequestInFlight = true
        refreshPipelineIdleWatchdog()
    }

    /// 动态单步空闲看门狗（取代原 8 秒硬截断，确保长指令/多步/循环流水线每有进展即自动续期）。
    private func refreshPipelineIdleWatchdog() {
        let idleSeconds = pipelineEngine.policy.stepIdleTimeoutSeconds
        turnInFlightSafetyTask?.cancel()
        turnInFlightSafetyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(idleSeconds))
            guard let self, !Task.isCancelled else { return }
            if self.pipelineEngine.state.isRunning {
                self.pipelineEngine.abortExternally(reason: "步骤等待超时，已保留当前进度")
                self.pipelineState = self.pipelineEngine.state
                self.isExecutingPipelineContinuationTurn = false
            }
            self.finishInFlightTurnAndDrainContinuations()
        }
    }

    private func enqueueContinuationUtterance(_ text: String) {
        if pendingContinuationUtterances.count < 4 {
            pendingContinuationUtterances.append(text)
        }
        showUserTranscript(text, autoClearAfter: 4.0)
        showTransientActionHint("待当前步骤完成后继续执行…", duration: 1.8)
    }

    private func finishInFlightTurnAndDrainContinuations() {
        turnInFlightSafetyTask?.cancel()
        turnInFlightSafetyTask = nil
        isTurnRequestInFlight = false
        guard isActive, !isSuspendedForTeaching, let activeTransport = transport,
              !pendingContinuationUtterances.isEmpty else {
            return
        }
        let nextText = pendingContinuationUtterances.removeFirst()
        dispatchFinalUtteranceIfUnique(
            nextText,
            to: activeTransport,
            bypassDuplicateWindow: true,
            preserveQueuedContinuations: true
        )
    }

    private func enqueueRawAudioTransportOp(_ operation: @escaping @Sendable () async -> Void) {
        let previous = rawAudioUploadTailTask
        rawAudioUploadTailTask = Task {
            _ = await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    // MARK: - 音频回调与事件循环

    private func configureAudioCallbacks(for activeTransport: any RealtimeSessionTransport) {
        audioEngine.onPCMChunk = { [weak self, weak activeTransport] pcm16, sampleRate in
            guard let self, let activeTransport, activeTransport.consumesRawAudioStream else { return }
            self.enqueueRawAudioTransportOp {
                await activeTransport.sendAudioPCM(pcm16, sampleRate: sampleRate)
            }
        }

        audioEngine.onUserSpeechStarted = { [weak self, weak activeTransport] overPlayback in
            guard let self else { return }
            self.isSpeechDetected = true
            self.lastError = nil
            if !self.isSpeakerMuted && !self.isTextOnlySession {
                self.audioEngine.prewarmLocalTTSEngineIfReady(force: false)
            }
            // 延迟打断护盾：只要当前存在在途操作/思考/落墨/流水线或播报，绝不因声学起音切回 .listening、
            // 绝不弹“已打断播报”，也绝不清空本轮追踪状态，静待 STT 识别出有效文字并准备发送时再打断！
            let operationActive = self.isOperationCurrentlyExecuting
            if self.audioEngine.deferBargeInUntilTranscriptDispatched && operationActive {
                return
            }
            if self.isActive {
                self.state = .listening
            }
            if overPlayback && !self.audioEngine.deferBargeInUntilTranscriptDispatched {
                self.showTransientActionHint("已打断播报，继续聆听", duration: 1.4)
            }
            if let activeTransport, activeTransport.consumesRawAudioStream, self.isActive {
                self.resetTurnTracking()
                self.constructedThisTurn.removeAll()
                self.captionedThisTurn.removeAll()
                Task { @MainActor [weak self, weak activeTransport] in
                    guard let self, let activeTransport else { return }
                    await self.pushVisualFrame(to: activeTransport, force: false)
                }
            }
        }

        audioEngine.onUserSpeechEnded = { [weak self] in
            self?.isSpeechDetected = false
        }

        audioEngine.onBargeInDetected = { [weak self, weak activeTransport] in
            guard let self else { return }
            // 延迟打断开启时，声学起音绝不中止在途操作或发送 transport.interrupt()；
            // 手动点击的 interruptNow() 走独立入口仍保持即时打断。
            guard !self.audioEngine.deferBargeInUntilTranscriptDispatched else { return }
            self.cancelLayoutDirectorAndResetTurn()
            self.pendingContinuationUtterances.removeAll()
            self.isTurnRequestInFlight = false
            self.turnInFlightSafetyTask?.cancel()
            self.turnInFlightSafetyTask = nil
            if activeTransport != nil {
                self.suppressOutputAudioUntilInterrupted = true
            }
            guard let activeTransport else { return }
            Task {
                await activeTransport.interrupt()
            }
        }

        audioEngine.onPlaybackStateChanged = { [weak self] isPlaying in
            guard let self, self.isActive else { return }
            if isPlaying {
                self.state = .speaking
            } else {
                self.lastAssistantPlaybackEndedAt = CACurrentMediaTime()
                if self.state == .speaking {
                    self.state = .listening
                }
            }
        }

        audioEngine.onMicLevelChanged = { [weak self] level in
            guard let self else { return }
            self.micLevel = self.micLevel * 0.45 + level * 0.55
        }

        audioEngine.onFallbackTranscript = { [weak self, weak activeTransport] text, isFinal in
            guard let self, let activeTransport, !activeTransport.consumesRawAudioStream else { return }
            self.lastError = nil
            self.latestLocalSpeechPreview = text
            let operationActive = self.isOperationCurrentlyExecuting
            if !isFinal {
                // 增量 partial 阶段严禁触发任何打断；在途操作期间仅展示通过过滤的有效预览
                if let validPreview = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                    text,
                    isOperationOrPlaybackActive: operationActive,
                    recentAssistantSpokenText: self.recentAssistantSpokenText,
                    isWithinEchoWindow: self.isWithinSpeakerEchoWindow
                ) {
                    let previewText = self.pushToTalkAccumulatedFragments.isEmpty
                        ? validPreview
                        : (self.pushToTalkAccumulatedFragments + [validPreview]).joined(separator: " ")
                    self.showUserTranscript(previewText, autoClearAfter: nil)
                }
                return
            }
            // 按住说话期间若因句中短停顿提前产出 final，暂存入按住缓冲，等待松手时统一发送（上滑取消则整段丢弃）
            if self.isPushToTalkActive {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty, self.pushToTalkAccumulatedFragments.last != cleaned {
                    self.pushToTalkAccumulatedFragments.append(cleaned)
                }
                let preview = self.pushToTalkAccumulatedFragments.joined(separator: " ")
                if !preview.isEmpty {
                    self.showUserTranscript(preview, autoClearAfter: nil)
                }
                return
            }
            self.isSpeechDetected = false
            self.pushToTalkFlushFallbackTask?.cancel()
            self.pushToTalkFlushFallbackTask = nil
            let mergedText = self.pushToTalkAccumulatedFragments.isEmpty
                ? text
                : self.consumePushToTalkCombinedText(appending: text)
            if self.audioEngine.captureUtteranceWAVForCloudASR && !self.deepSeekCloudASRDisabled {
                // DeepSeek 双轨识别：稍候云端 WAV 转写结果（900ms 兜底），避免端侧与云端双触发
                self.pendingLocalFallbackTask?.cancel()
                self.pendingLocalFallbackTask = Task { @MainActor [weak self, weak activeTransport] in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled, let self, let activeTransport, self.isActive else { return }
                    self.dispatchFinalUtteranceIfUnique(mergedText, to: activeTransport)
                }
            } else {
                self.dispatchFinalUtteranceIfUnique(mergedText, to: activeTransport)
            }
        }

        audioEngine.onUtteranceWAVCaptured = { [weak self, weak activeTransport] wavData in
            guard let self, let activeTransport,
                  let cfg = self.configCache,
                  cfg.protocolKind == .deepseek,
                  !self.deepSeekCloudASRDisabled else { return }
            let previewFallback = self.latestLocalSpeechPreview
            self.deepSeekASRTask?.cancel()
            self.deepSeekASRTask = Task { @MainActor [weak self, weak activeTransport] in
                guard let self, let activeTransport else { return }
                do {
                    let transcript = try await DeepSeekSpeechClient.transcribeWAV(
                        baseURL: cfg.baseURL,
                        apiKey: cfg.apiKey,
                        authMode: cfg.authMode,
                        wavData: wavData
                    )
                    guard !Task.isCancelled, self.isActive else { return }
                    self.pendingLocalFallbackTask?.cancel()
                    self.pendingLocalFallbackTask = nil
                    self.latestLocalSpeechPreview = ""
                    self.dispatchFinalUtteranceIfUnique(transcript, to: activeTransport)
                } catch is CancellationError {
                    return
                } catch {
                    // DeepSeek 中转不支持 /v1/tools/asr 或接口暂不可用：立即无缝回退端侧 SFSpeechRecognizer
                    if case DeepSeekSpeechClient.SpeechError.httpStatus(let code) = error,
                       [401, 403, 404, 405, 501].contains(code) {
                        self.deepSeekCloudASRDisabled = true
                        self.audioEngine.captureUtteranceWAVForCloudASR = false
                    }
                    if !previewFallback.isEmpty, self.isActive {
                        self.pendingLocalFallbackTask?.cancel()
                        self.pendingLocalFallbackTask = nil
                        self.latestLocalSpeechPreview = ""
                        self.dispatchFinalUtteranceIfUnique(previewFallback, to: activeTransport)
                    }
                }
            }
        }

        audioEngine.onRecognitionError = { [weak self] message in
            guard let self else { return }
            self.lastError = message
            self.isSpeechDetected = false
        }

        audioEngine.onAudioInterrupted = { [weak self] notice in
            guard let self else { return }
            self.stop(preserveError: true)
            self.lastError = notice
            self.state = .disconnected
        }
    }

    private func dispatchFinalUtteranceIfUnique(
        _ rawText: String,
        to activeTransport: any RealtimeSessionTransport,
        bypassDuplicateWindow: Bool = false,
        preserveQueuedContinuations: Bool = false
    ) {
        guard !isSuspendedForTeaching, isActive else { return }
        let operationActive = isOperationCurrentlyExecuting
        // 严格门控：走动声、空串、纯标点、在途单字拟声词与扬声器自听回声一律返回 nil，0 打断！
        guard let trimmed = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            rawText,
            isOperationOrPlaybackActive: operationActive,
            recentAssistantSpokenText: recentAssistantSpokenText,
            isWithinEchoWindow: isWithinSpeakerEchoWindow
        ) else {
            return
        }
        if handoffToTeachingModeIfRequested(trimmed) { return }
        let now = Date()
        if !bypassDuplicateWindow && trimmed == lastDispatchedUtteranceText && now.timeIntervalSince(lastDispatchedUtteranceAt) < 1.5 {
            return
        }
        if isTurnRequestInFlight && RealtimeSpeechEndpointPolicy.isContinuationUtterance(trimmed) {
            if pendingContinuationUtterances.last != trimmed {
                enqueueContinuationUtterance(trimmed)
            }
            return
        }
        lastDispatchedUtteranceText = trimmed
        lastDispatchedUtteranceAt = now
        latestLocalSpeechPreview = ""
        showUserTranscript(trimmed, autoClearAfter: 3.8)
        if !preserveQueuedContinuations {
            pendingContinuationUtterances.removeAll()
        }

        // 仅在有效文字确认并即将发送的这一刻，才干净打断旧轮次播报与在途操作！
        let shouldInterruptActive = operationActive
        if shouldInterruptActive {
            audioEngine.flushPlaybackImmediately()
            cancelLayoutDirectorAndResetTurn()
            if pipelineEngine.state.isRunning {
                pipelineEngine.abortExternally(reason: "新语音指令接管")
                pipelineState = pipelineEngine.state
            }
            isExecutingPipelineContinuationTurn = false
            constructedThisTurn.removeAll()
            captionedThisTurn.removeAll()
            expectedDeferredInterruptEventsToIgnore += 1
        }

        pipelineEngine.beginRun(utterance: trimmed)
        pipelineState = pipelineEngine.state
        isExecutingPipelineContinuationTurn = false
        beginInFlightTurnTracking()
        suppressOutputAudioUntilInterrupted = false
        turnUserUtterance = trimmed
        turnAssistantText = ""
        turnCommittedActionCount = 0
        turnHasExecutedNavigation = false
        navigatedDuringCurrentTurn = false
        pinnedTargetPaperPageID = nil
        fusionCoordinator.reEvaluateLatestAnchor(withUtterance: trimmed)
        let activeLaserBox = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
            ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
            : nil
        beginTurnLayoutTracking(utterance: trimmed, activeLaserBox: activeLaserBox)
        beginDualAITurn()
        let expectedSerial = layoutDirectorTurnSerial
        state = .thinking
        Task { @MainActor [weak self, weak activeTransport] in
            guard let self, let activeTransport, self.isActive else { return }
            if shouldInterruptActive {
                await activeTransport.interrupt()
                guard self.isActive,
                      self.transport === activeTransport,
                      self.layoutDirectorTurnSerial == expectedSerial,
                      !Task.isCancelled else {
                    return
                }
            }
            if case .html(let controllerBox) = self.surface,
               let controller = controllerBox.value,
               controller.arePageLandmarksStale {
                await controller.refreshInteractiveContextForLiveVoice()
                guard self.isActive,
                      self.transport === activeTransport,
                      self.layoutDirectorTurnSerial == expectedSerial,
                      !Task.isCancelled else {
                    return
                }
            }
            let frame = await self.pushVisualFrame(to: activeTransport, force: false)
            guard self.isActive,
                  self.transport === activeTransport,
                  self.layoutDirectorTurnSerial == expectedSerial,
                  !Task.isCancelled else {
                return
            }
            // t = 0 瞬间与线程 1 并发拉起线程 2（视觉排版导演 AI）
            self.launchLayoutDirectorConcurrently(utterance: trimmed, visualFrame: frame)
            await activeTransport.sendTextUtterance(trimmed)
        }
    }

    private func startEventLoop(for activeTransport: any RealtimeSessionTransport) {
        eventLoopTask?.cancel()
        eventLoopTask = Task { @MainActor [weak self] in
            for await event in activeTransport.events {
                guard let self, !Task.isCancelled, !self.isSuspendedForTeaching else { break }
                // 忽略已经切换走的旧通道尾随事件
                guard self.transport === activeTransport else { break }
                await self.handleTransportEvent(event, transport: activeTransport)
            }
        }
    }

    private func handleTransportEvent(
        _ event: RealtimeEvent,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        guard !isSuspendedForTeaching else { return }
        switch event {
        case .stateChanged(let nextState):
            let previousState = state
            if nextState == .thinking {
                ignoreInitialConnectListening = false
                suppressOutputAudioUntilInterrupted = false
            } else if (nextState == .connecting || nextState == .connected),
                      ignoreInitialConnectListening,
                      isTurnRequestInFlight {
                // 启动握手事件晚于 `sendQuickText` 消费：不覆盖进行中的 `.thinking`
                return
            } else if nextState == .listening && ignoreInitialConnectListening {
                ignoreInitialConnectListening = false
                if isTurnRequestInFlight {
                    // 消费 `connect()` 投递的首个握手 `.listening`，严禁误结束刚刚发起的 `sendQuickText` 轮次
                    return
                }
            }
            if isActive || nextState == .connecting || nextState == .failed {
                state = nextState
            }
            // 原生实时通道（Gemini Live / OpenAI Realtime）一轮回复结束时若未调用任何工具，触发智能兜底
            if !isFallbackStreamingMode,
               nextState == .listening,
               (previousState == .thinking || previousState == .speaking),
               turnCommittedActionCount == 0,
               (!turnAssistantText.isEmpty || !turnUserUtterance.isEmpty) {
                await applyTurnEndFallbackIfNeeded(transport: activeTransport)
            }
            let turnCompleted = nextState == .listening
                && (previousState == .thinking || previousState == .speaking || isTurnRequestInFlight
                    || turnCommittedActionCount > 0 || turnHasExecutedNavigation || pinnedTargetPaperPageID != nil)
            if turnCompleted {
                // 等待在途落墨动画全部提交进真实图层，并执行台账存活对账与 Agentic 流水线边界裁决（先快照 runID 防挂起期间被打断或新轮串台）
                let expectedRunID = pipelineEngine.state.runID
                await flushPendingInkCommitsBeforeBarrier()
                guard isActive, transport === activeTransport, !isSuspendedForTeaching, !Task.isCancelled else {
                    return
                }
                reconcileCommittedAIItemsWithLiveCanvas()
                if pipelineEngine.state.isRunning,
                   pipelineEngine.state.runID == expectedRunID {
                    let decision = pipelineEngine.evaluateIterationBoundary()
                    pipelineState = pipelineEngine.state
                    switch decision {
                    case .continueWithObservation(_, let regionBBox1000, let directivePrompt):
                        await continuePipelineWithObservation(
                            expectedRunID: expectedRunID,
                            regionBBox1000: regionBBox1000,
                            directivePrompt: directivePrompt,
                            transport: activeTransport
                        )
                        return
                    case .abort(let reason):
                        showTransientActionHint(reason, duration: 2.6)
                    case .finish:
                        break
                    }
                }
                if pipelineEngine.state.runID == expectedRunID {
                    isExecutingPipelineContinuationTurn = false
                    expectedDeferredInterruptEventsToIgnore = 0
                    hasValidUserTranscriptForActiveNativeTurn = false
                    // 本轮结束后立即清除旧页锁定与导航标记，防止跨轮残留导致新轮次强行画回旧页
                    resetTurnTracking()
                    finishInFlightTurnAndDrainContinuations()
                }
            } else if nextState == .failed || nextState == .disconnected {
                ignoreInitialConnectListening = false
                pipelineEngine.abortExternally(reason: "连接已中断")
                pipelineState = pipelineEngine.state
                isExecutingPipelineContinuationTurn = false
                resetTurnTracking()
                isTurnRequestInFlight = false
                pendingContinuationUtterances.removeAll()
                turnInFlightSafetyTask?.cancel()
                turnInFlightSafetyTask = nil
            }

        case .audioOutputPCM(let pcmData, let sampleRate):
            ignoreInitialConnectListening = false
            guard !suppressOutputAudioUntilInterrupted else { return }
            if !isSpeakerMuted && !isTextOnlySession {
                audioEngine.enqueueOutputPCM16(pcmData, sampleRate: sampleRate)
                if state != .speaking {
                    state = .speaking
                }
            }

        case .userTranscript(let text, let isFinal):
            if CACurrentMediaTime() < suppressNativeTranscriptAfterCancelledPTTUntil {
                return
            }
            let operationActive = isOperationCurrentlyExecuting
            guard let validText = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                text,
                isOperationOrPlaybackActive: operationActive,
                recentAssistantSpokenText: recentAssistantSpokenText,
                isWithinEchoWindow: isWithinSpeakerEchoWindow
            ) else {
                return
            }
            if activeTransport.consumesRawAudioStream {
                hasValidUserTranscriptForActiveNativeTurn = true
            }
            if isFinal && activeTransport.consumesRawAudioStream {
                if operationActive && pipelineEngine.state.utterance != validText {
                    audioEngine.flushPlaybackImmediately()
                    cancelLayoutDirectorAndResetTurn()
                    if pipelineEngine.state.isRunning {
                        pipelineEngine.abortExternally(reason: "新语音指令接管")
                        pipelineState = pipelineEngine.state
                    }
                    isExecutingPipelineContinuationTurn = false
                    constructedThisTurn.removeAll()
                    captionedThisTurn.removeAll()
                }
                if state == .listening || turnCommittedActionCount == 0 {
                    resetTurnTracking()
                }
            }
            turnUserUtterance = validText
            if isFinal {
                if handoffToTeachingModeIfRequested(validText) {
                    return
                }
                suppressOutputAudioUntilInterrupted = false
                // 原生全双工音频通道（Gemini Live / OpenAI Realtime）不经过 dispatchFinalUtteranceIfUnique，
                // 必须在此正式启动 Agentic 流水线并同步看门狗，避免原生通道上多步计划/inspect_canvas/落墨自检全部失效。
                if activeTransport.consumesRawAudioStream,
                   (!pipelineEngine.state.isRunning || pipelineEngine.state.utterance != validText) {
                    pipelineEngine.beginRun(utterance: validText)
                    pipelineState = pipelineEngine.state
                    isExecutingPipelineContinuationTurn = false
                    beginInFlightTurnTracking()
                }
                // 仅在原生全双工音频通道（Gemini Live / OpenAI Realtime，未经过 dispatchFinalUtteranceIfUnique）
                // 或尚未为本轮拉起视觉排版导演线程时，启动新一轮并并发拉起线程 2
                if activeTransport.consumesRawAudioStream || (activeLayoutDirectorTask == nil && !hasResolvedTurnLayoutDirective) {
                    fusionCoordinator.reEvaluateLatestAnchor(withUtterance: validText)
                    let activeLaserBox = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
                        ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
                        : nil
                    beginTurnLayoutTracking(utterance: validText, activeLaserBox: activeLaserBox)
                    beginDualAITurn()
                    let expectedSerial = layoutDirectorTurnSerial
                    let frame = await fusionCoordinator.fastVisualFrameForUtterance()
                    guard isActive,
                          transport === activeTransport,
                          layoutDirectorTurnSerial == expectedSerial,
                          !Task.isCancelled else {
                        return
                    }
                    launchLayoutDirectorConcurrently(utterance: validText, visualFrame: frame)
                }
            }
            showUserTranscript(validText, autoClearAfter: isFinal ? 3.5 : nil)

        case .assistantTranscript(let text, let isFinal):
            if isFinal {
                turnAssistantText = text
                recordAssistantSpokenText(text, reset: true)
            } else {
                turnAssistantText += text
                recordAssistantSpokenText(text, reset: false)
            }
            showAssistantSubtitle(isFinal ? text : turnAssistantText, autoClearAfter: isFinal ? 4.5 : nil)

        case .speakFallbackText(let text):
            guard !suppressOutputAudioUntilInterrupted else { return }
            recordAssistantSpokenText(text, reset: false)
            if !isSpeakerMuted && !isTextOnlySession {
                audioEngine.speakFallback(text)
            }

        case .actionPreview(_, let toolName, _):
            let hint = toolName == "courseware_live_action" ? "正在同步课件工坊…" : "准备落笔…"
            showTransientActionHint(hint, duration: 2.0)

        case .actionCommitted(let callID, let action):
            ignoreInitialConnectListening = false
            turnCommittedActionCount += 1
            if isTurnRequestInFlight || pipelineEngine.state.isRunning {
                refreshPipelineIdleWatchdog()
            }
            await executeCommittedAction(callID: callID, action: action, transport: activeTransport)

        case .interrupted:
            if expectedDeferredInterruptEventsToIgnore > 0 {
                expectedDeferredInterruptEventsToIgnore -= 1
                return
            }
            // 原生全双工通道保护：本轮尚未收到有效用户转写文字却收到环境噪音触发的空 .interrupted 时，
            // 绝不误中止正在运行的流水线或当前操作！
            if audioEngine.deferBargeInUntilTranscriptDispatched,
               activeTransport.consumesRawAudioStream,
               !suppressOutputAudioUntilInterrupted,
               !hasValidUserTranscriptForActiveNativeTurn,
               isOperationCurrentlyExecuting {
                return
            }
            hasValidUserTranscriptForActiveNativeTurn = false
            cancelLayoutDirectorAndResetTurn()
            pipelineEngine.abortExternally(reason: "已打断")
            pipelineState = pipelineEngine.state
            isExecutingPipelineContinuationTurn = false
            pendingContinuationUtterances.removeAll()
            isTurnRequestInFlight = false
            turnInFlightSafetyTask?.cancel()
            turnInFlightSafetyTask = nil
            suppressOutputAudioUntilInterrupted = false
            audioEngine.flushPlaybackImmediately()
            if isActive {
                state = .listening
            }

        case .error(let message, let isFatal):
            if isFatal, !isFallbackStreamingMode, !hasFallenBackToStreaming, let baseConfig = configCache {
                // 运行期原生通道突然掉线或被 1007/1008 拒绝：无感自动切回流式极速模式
                await recoverByFallingBackToStreaming(from: baseConfig)
                return
            }
            lastError = message
            if pipelineEngine.state.isRunning {
                pipelineEngine.abortExternally(reason: message)
                pipelineState = pipelineEngine.state
                isExecutingPipelineContinuationTurn = false
                isTurnRequestInFlight = false
                turnInFlightSafetyTask?.cancel()
                turnInFlightSafetyTask = nil
            }
            if isFatal {
                stop(preserveError: true)
                state = .failed
            }
        }
    }

    private func applyTurnEndFallbackIfNeeded(transport activeTransport: any RealtimeSessionTransport) async {
        guard !isSuspendedForTeaching else { return }
        let expectedSerial = layoutDirectorTurnSerial
        let utterance = turnUserUtterance
        let reply = turnAssistantText
        // 补发工具也需要本轮原话，例如“同时补上内切圆和外接圆”。
        defer {
            if layoutDirectorTurnSerial == expectedSerial && turnUserUtterance == utterance {
                resetTurnTracking()
            }
        }

        let includeCourseware = shouldIncludeCoursewareTools()
        var harnessBusy = false
        var harnessPage: Int?
        if includeCourseware, let harnessState = await harnessBridge.readState() {
            harnessBusy = harnessState.busy
            harnessPage = harnessState.page > 0 ? harnessState.page : nil
        }
        guard isActive,
              !isSuspendedForTeaching,
              transport === activeTransport,
              layoutDirectorTurnSerial == expectedSerial,
              !Task.isCancelled else {
            return
        }

        if case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           controller.arePageLandmarksStale {
            await controller.refreshInteractiveContextForLiveVoice()
            guard isActive,
                  transport === activeTransport,
                  layoutDirectorTurnSerial == expectedSerial,
                  !Task.isCancelled else {
                return
            }
        }
        let currentLandmarks = buildSynthesisAnchorContext().pageLandmarks

        let fallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: utterance,
            assistantText: reply,
            includeCoursewareTools: includeCourseware,
            isHarnessBusy: harnessBusy,
            currentPage: harnessPage,
            pageLandmarks: currentLandmarks
        )
        for action in fallback.actions {
            guard isActive, !isSuspendedForTeaching, transport === activeTransport, !Task.isCancelled else { break }
            turnCommittedActionCount += 1
            await executeCommittedAction(callID: action.commandID, action: action, transport: activeTransport)
        }
    }

    // MARK: - 测试注入与多步动作队列入口（供自动化回归验证完整事件循环与导航屏障）

    /// 绑定受控测试传输层并启动真实串行事件循环（不依赖麦克风或真实网络），供单元测试验证多步连续指令与静音不中断全链路。
    func attachTransportForTesting(
        _ testTransport: any RealtimeSessionTransport,
        utterance: String = "",
        isFallbackStreaming: Bool = true,
        isTextOnlySession: Bool = true,
        wireAudioCallbacks: Bool = false
    ) {
        isActive = true
        self.isTextOnlySession = isTextOnlySession
        self.voiceInputMode = .freeHands
        self.isPushToTalkActive = false
        self.isPushToTalkCancelling = false
        self.pendingPushToTalkStartAfterActivation = false
        self.pushToTalkAccumulatedFragments.removeAll()
        self.pushToTalkFlushFallbackTask?.cancel()
        self.pushToTalkFlushFallbackTask = nil
        isMuted = isTextOnlySession
        isFallbackStreamingMode = isFallbackStreaming
        state = utterance.isEmpty ? .listening : .thinking
        suppressOutputAudioUntilInterrupted = true
        resetTurnTracking()
        if !utterance.isEmpty {
            pipelineEngine.beginRun(utterance: utterance)
            pipelineState = pipelineEngine.state
            isExecutingPipelineContinuationTurn = false
        }
        turnUserUtterance = utterance
        beginTurnLayoutTracking(utterance: utterance, activeLaserBox: nil)
        beginDualAITurn()
        // 测试传输层不发起真实外部视觉导演 HTTP 请求
        activeTurnLayoutDirective = nil
        hasResolvedTurnLayoutDirective = true
        transport = testTransport
        if wireAudioCallbacks {
            configureAudioCallbacks(for: testTransport)
        }
        startEventLoop(for: testTransport)
    }

    /// 按严格串行顺序直接执行一组动作并等待全部屏障完成（含前置导航稳定与新页上下文刷新）。
    func executeActionSequenceForTesting(
        _ actions: [(callID: String, action: RealtimeCanvasAction)],
        utterance: String,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        isActive = true
        isTextOnlySession = true
        transport = activeTransport
        resetTurnTracking()
        if !utterance.isEmpty {
            pipelineEngine.beginRun(utterance: utterance)
            pipelineState = pipelineEngine.state
            isExecutingPipelineContinuationTurn = false
        }
        turnUserUtterance = utterance
        beginTurnLayoutTracking(utterance: utterance, activeLaserBox: nil)
        beginDualAITurn()
        activeTurnLayoutDirective = nil
        hasResolvedTurnLayoutDirective = true
        for item in actions {
            turnCommittedActionCount += 1
            await executeCommittedAction(callID: item.callID, action: item.action, transport: activeTransport)
        }
    }

    // MARK: - 执行工具动作（原生 PencilKit 笔迹写入 & Harness 工坊联动）

    private func executeCommittedAction(
        callID: String,
        action: RealtimeCanvasAction,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        // 1) 前置导航防漏守护：若用户明确说「先翻到下一页/第 N 页/新建一页，再画图/写字」，
        //    但模型跳过翻页直接发了画布动作，先自动执行前置导航并等待新页稳定，绝不画回旧页！
        if !turnHasExecutedNavigation,
           action.isCanvasInkMutation,
           let leadingNav = RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: turnUserUtterance) {
            await flushPendingInkCommitsBeforeBarrier()
            _ = await performUIInteractionWithSettlement(leadingNav, transport: nil)
        }

        // 2) 多步顺序屏障：翻页/视口变换、擦除、套索或撤销前，先将前序在途落墨批次彻底落盘并清动画
        if action.isPageOrViewportNavigation || requiresCommittedInkBarrier(before: action) {
            await flushPendingInkCommitsBeforeBarrier()
        }

        if let result = placePlotCaptions(for: action, utterance: turnUserUtterance) {
            showTransientActionHint(result.detail, duration: result.ok ? 2.0 : 3.8)
            if result.count > 0 { committedActionCount += 1 }
            await activeTransport.sendToolResult(
                callID: callID, outputJSON: Self.encodeCommitResult(strokes: result.count, summary: result.detail, ok: result.ok)
            )
            return
        }
        if case .eraseInk(let command) = action {
            await executeEraseInkAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .toolboxAction(let command) = action {
            await executeToolboxAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .uiAction(let command) = action {
            await executeUIInteractionAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .aiItemAction(let command) = action {
            if command.targetBlankID != nil, command.op == .move || command.op == .replace {
                let serial = layoutDirectorTurnSerial
                var refreshed = true
                switch surface {
                case .paper(let box, _, _, _):
                    if let session = box.value { await refreshPaperBlanksIfNeeded(session) }
                case .html(let box):
                    // 揭晓答案、换行不一定触发原生滚动或缩放，纠正前重新量横线。
                    refreshed = await box.value?.refreshInteractiveContextForLiveVoice() != nil
                default: break
                }
                guard isActive, transport === activeTransport, layoutDirectorTurnSerial == serial, !Task.isCancelled else { return }
                guard refreshed else {
                    await reportBlankCorrectionFailure("页面正在变化，请重新检查当前横线后再纠正",
                                                       callID: callID, transport: activeTransport)
                    return
                }
            }
            await executeAIItemAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .lassoAction(let command) = action {
            await executeLassoAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .projectionAction(let command) = action {
            await executeProjectionAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .entityAction(let command) = action {
            await executeCanvasEntityAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .pipelineControl(let command) = action {
            await executePipelineControlAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .teachingAction(let command) = action {
            await executeTeachingAction(callID: callID, command: command, transport: activeTransport)
            return
        }

        if case .coursewareLiveAction(let command) = action {
            var resolvedCommand = command
            if resolvedCommand.op == .editCurrentSlide,
               let harnessState = await harnessBridge.readState() {
                if harnessState.busy {
                    resolvedCommand.op = .steerRunning
                }
                if resolvedCommand.page == nil, harnessState.page > 0 {
                    resolvedCommand.page = harnessState.page
                }
            }
            let opTitle = Self.localizedCoursewareOpTitle(resolvedCommand.op)
            showTransientActionHint("正在\(opTitle)…", duration: 2.2)
            let resultJSON = await harnessBridge.dispatch(resolvedCommand)
            committedActionCount += 1
            if [.nextSlide, .prevSlide, .createSlide].contains(resolvedCommand.op) {
                turnHasExecutedNavigation = true
                navigatedDuringCurrentTurn = true
                fusionCoordinator.invalidateCachedFrame()
            }
            showTransientActionHint("已下发：\(opTitle)", duration: 2.4)
            await activeTransport.sendToolResult(callID: callID, outputJSON: resultJSON)
            return
        }

        // 关系作图在原图所在的图层、坐标系执行，不经过新图的选区与便签续写。
        if let result = constructPolygonCircle(for: action, utterance: turnUserUtterance) {
            showTransientActionHint(result.detail, duration: result.ok ? 2.0 : 3.8)
            if result.ok { committedActionCount += 1 }
            await activeTransport.sendToolResult(
                callID: callID, outputJSON: Self.encodeCommitResult(strokes: result.count, summary: result.detail, ok: result.ok)
            )
            return
        }

        // 所有画布落笔 / 绘图 / 便签指令：先捕获轮次序号并汇聚等待并发中的「视觉排版导演 AI（线程 2）」决策（3.8s 软超时，超时自动平滑降级）
        let expectedSerial = layoutDirectorTurnSerial
        if case .writeInk(let command) = action, case .paper(let box, _, _, _) = surface,
           let session = box.value, command.targetBlankID != nil || SkydivePipelineIntentClassifier.isFillBlankIntent(turnUserUtterance) {
            await refreshPaperBlanksIfNeeded(session)
        }
        let turnDirective = action.requestsExactPlacement ? nil : await awaitTurnLayoutDirectiveIfNeeded()
        guard isActive,
              transport === activeTransport,
              layoutDirectorTurnSerial == expectedSerial,
              !Task.isCancelled else {
            return
        }

        if case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           controller.arePageLandmarksStale {
            await controller.refreshInteractiveContextForLiveVoice()
            guard isActive,
                  transport === activeTransport,
                  layoutDirectorTurnSerial == expectedSerial,
                  !Task.isCancelled else {
                return
            }
        }

        var action = action
        if case .writeInk(var write) = action, write.targetBlankID == nil,
           SkydivePipelineIntentClassifier.isFillBlankIntent(turnUserUtterance) {
            let vp = fusionCoordinator.viewportBoundsProvider?() ?? .zero
            if let slot = RealtimeBlankSlot.nearby(for: write, utterance: turnUserUtterance, in: vp,
                                                   slots: currentVisibleBlankSlots(in: vp)) {
                write.targetBlankID = slot.id
                write.verticalAlign = .aboveLine
                action = .writeInk(write)
            }
        }
        let baseContext = buildSynthesisAnchorContext(layoutDirective: turnDirective, action: action)
        let liveStickySummaries = currentVisibleStickyNotes()
        let activeStickyPromptSummaries = liveStickySummaries.map(Self.mapStickyNoteSummary)
        let route = dualAITurnRouter.routeAction(
            action,
            existingNotes: activeStickyPromptSummaries,
            viewportBounds: baseContext.viewportBounds,
            defaultColorHex: baseContext.defaultColorHex
        )

        switch route {
        case .createStickyNote(let spec):
            await executeDualAICreateStickyNote(
                callID: callID,
                spec: spec,
                context: baseContext,
                autoFallbackReason: false,
                transport: activeTransport
            )
            return

        case .createStickyNoteWithDiagram(let spec, let diagramAction, let typography):
            await executeDualAICreateStickyNoteWithDiagram(
                callID: callID,
                spec: spec,
                diagramAction: diagramAction,
                typography: typography,
                context: baseContext,
                transport: activeTransport
            )
            return

        case .appendTextToStickyNote(let targetID, let text, let colorHex, let fontSizePt, let lineWidth, let penTool):
            await executeDualAIAppendTextToStickyNote(
                callID: callID,
                targetID: targetID,
                text: text,
                colorHex: colorHex,
                fontSizePt: fontSizePt,
                lineWidth: lineWidth,
                penTool: penTool,
                liveNotes: liveStickySummaries,
                context: baseContext,
                transport: activeTransport
            )
            return

        case .appendDiagramToStickyNote(let targetID, let diagramAction, let typography):
            await executeDualAIAppendDiagramToStickyNote(
                callID: callID,
                targetID: targetID,
                diagramAction: diagramAction,
                typography: typography,
                liveNotes: liveStickySummaries,
                context: baseContext,
                transport: activeTransport
            )
            return

        case .stickyNoteControl(let op, let targetID):
            let controlCmd = StickyNoteActionCommand(op: op, stickyNoteID: targetID)
            await executeStickyNoteAction(
                callID: callID,
                command: controlCmd,
                preferredViewportRect: nil,
                autoFallbackReason: false,
                transport: activeTransport
            )
            return

        case .reuseBoundStickyNoteNoOp(let targetID):
            let payload = Self.encodeStickyNoteResult(ok: true, strokes: 0, summary: "已复用本轮便签", noteID: targetID, autoFallback: false)
            await activeTransport.sendToolResult(callID: callID, outputJSON: payload)
            return

        case .passthrough(let passthroughAction):
            if case .stickyNote(let noteCmd) = passthroughAction {
                await executeStickyNoteAction(
                    callID: callID,
                    command: noteCmd,
                    preferredViewportRect: nil,
                    autoFallbackReason: false,
                    transport: activeTransport
                )
            }
            return

        case .drawOnMainCanvas(let canvasAction, let effectiveDirective):
            var context = baseContext
            context.layoutDirective = effectiveDirective
            // 没有排版指令且本轮未跨页导航时尊重内容模型给的纸面坐标；若刚跨页导航到模型尚未见过的新页，则保留避让防压字
            if case .paper = surface, effectiveDirective?.hasActivePlacement != true,
               !navigatedDuringCurrentTurn,
               context.laserBoxInViewport == nil, !context.isSupplementingRecentFigure {
                switch canvasAction {
                case .drawShape(let c) where c.nearLandmarkID == nil && (c.center != nil || !c.points.isEmpty):
                    context.allowOverlayOnExistingContent = true
                case .drawPolyline(let c) where c.nearLandmarkID == nil:
                    context.allowOverlayOnExistingContent = true
                case .drawAxesPlot(let c) where c.hasExplicitBounds && c.nearLandmarkID == nil:
                    context.allowOverlayOnExistingContent = true
                default: break
                }
            }
            let sceneKey = currentSceneKeyForInkHistory()
            // 先在副本上排版，只有实际进入提交队列的笔迹才能成为下一轮的定位依据。
            var proposedLayout = turnLayoutCoordinator
            let (synthesized, writeOutcome) = proposedLayout.synthesizeNextWithOutcome(
                action: canvasAction,
                baseContext: context,
                sceneKey: sceneKey
            )

            // 仅在无导演 AI 明确主画布落位指令时（超时/离线兜底），才启用原有拥挤页自动贴便签兜底，并绑定本轮唯一便签！
            let hasDirectorMainCanvasPlan = (effectiveDirective?.hasActivePlacement == true)
            if !hasDirectorMainCanvasPlan,
               case .writeInk(let writeCmd) = canvasAction,
               let outcome = writeOutcome,
               outcome.crowdedNeedsStickyNote,
               !context.allowOverlayOnExistingContent,
               writeCmd.anchorMode != .laserCenter,
               writeCmd.anchorMode != .laserInside {
                let autoTitle = Self.inferAutoStickyNoteTitle(from: writeCmd.text, utterance: turnUserUtterance)
                let fallbackSpec = StickyNoteTurnCreationSpec(
                    preferredViewportRect: outcome.recommendedStickyNoteRect,
                    title: autoTitle,
                    style: .warmButter,
                    text: writeCmd.text,
                    colorHex: writeCmd.colorHex ?? context.defaultColorHex,
                    fontSizePt: CGFloat(min(writeCmd.fontSizePt, 22)),
                    lineWidth: writeCmd.lineWidth,
                    penTool: writeCmd.tool,
                    nearLandmarkID: writeCmd.nearLandmarkID
                )
                await executeDualAICreateStickyNote(
                    callID: callID,
                    spec: fallbackSpec,
                    context: context,
                    autoFallbackReason: true,
                    transport: activeTransport
                )
                return
            }

            guard !synthesized.isEmpty else {
                if case .writeInk(let cmd) = canvasAction, let blank = cmd.targetBlankID {
                    let detail = "当前视口无法写入空格 \(blank)，请刷新后按可见 blank_slots 重新定位。"
                    pipelineEngine.recordStepResult(.init(callID: callID, toolName: canvasAction.toolName, ok: false, summary: detail))
                    await activeTransport.sendToolResult(callID: callID, outputJSON: Self.encodeCommitResult(strokes: 0, summary: detail, ok: false))
                    return
                }
                await activeTransport.sendToolResult(
                    callID: callID,
                    outputJSON: #"{"ok":false,"reason":"empty_strokes"}"#
                )
                return
            }

            let plot: DrawAxesPlotCommand? = if case .drawAxesPlot(let cmd) = canvasAction { cmd } else { nil }
            let regSpec: ConflictFreeInkCommitter.CommittedItemRegistrationSpec? = {
                switch canvasAction {
                case .writeInk(let cmd):
                    return .init(
                        kind: .writeInk,
                        text: cmd.text,
                        colorHex: cmd.colorHex ?? context.defaultColorHex,
                        fontSizePt: cmd.fontSizePt,
                        tool: cmd.tool,
                        verticalAlign: cmd.verticalAlign ?? (cmd.targetBlankID == nil ? nil : .aboveLine),
                        turnID: layoutDirectorTurnSerial
                    )
                case .drawShape(let cmd):
                    return .init(
                        kind: .shape,
                        text: cmd.label ?? cmd.kind.rawValue,
                        colorHex: cmd.colorHex ?? context.defaultColorHex,
                        fontSizePt: nil,
                        tool: nil,
                        verticalAlign: nil,
                        turnID: layoutDirectorTurnSerial
                    )
                case .drawPolyline(let cmd):
                    return .init(
                        kind: .polyline,
                        text: cmd.targetText ?? "自由路径",
                        colorHex: cmd.colorHex ?? context.defaultColorHex,
                        fontSizePt: nil,
                        tool: cmd.tool,
                        verticalAlign: nil,
                        turnID: layoutDirectorTurnSerial
                    )
                case .drawAxesPlot(let cmd):
                    let label = cmd.curves.first?.label ?? cmd.curves.first?.expr ?? cmd.conics.first?.kind.rawValue ?? "坐标系"
                    return .init(
                        kind: .plot,
                        text: label,
                        colorHex: cmd.axisColorHex ?? context.defaultColorHex,
                        fontSizePt: nil,
                        tool: nil,
                        verticalAlign: nil,
                        turnID: layoutDirectorTurnSerial
                    )
                default:
                    return nil
                }
            }()
            var registeredItem: CommittedAIItem?

            switch surface {
            case .paper(let sessionBox, _, _, _):
                guard let session = sessionBox.value else {
                    await activeTransport.sendToolResult(callID: callID, outputJSON: #"{"ok":false,"reason":"paper_session_unavailable"}"#)
                    return
                }
                let explicitTargetPageIndex: Int?
                if case .writeInk(let cmd) = canvasAction, cmd.targetBlankID != nil {
                    // 由本次填空的实际落笔中心确定所属页，避免被上次翻页的目标页截走。
                    explicitTargetPageIndex = nil
                } else if let pinnedID = pinnedTargetPaperPageID,
                   let pinnedIndex = session.document.index(of: pinnedID),
                   let pageStack = session.canvas as? PageStackController,
                   pageStack.liveVoiceVisiblePages.contains(where: { $0.index == pinnedIndex }) {
                    explicitTargetPageIndex = pinnedIndex
                } else {
                    if pinnedTargetPaperPageID != nil {
                        pinnedTargetPaperPageID = nil
                    }
                    explicitTargetPageIndex = nil
                }
                guard committer.stageAndCommitToPaper(
                    synthesized: synthesized,
                    session: session,
                    targetPageIndex: explicitTargetPageIndex,
                    plot: plot,
                    registration: regSpec,
                    registeredItemOut: { registeredItem = $0 }
                ) else {
                    let detail = "落点超出当前纸面或页面不可写，请在可见纸面内重新选位"
                    showTransientActionHint(detail, duration: 2.8)
                    pipelineEngine.recordStepResult(
                        SkydivePipelineStepResult(callID: callID, toolName: canvasAction.toolName, ok: false, summary: detail)
                    )
                    await activeTransport.sendToolResult(callID: callID,
                        outputJSON: Self.encodeCommitResult(strokes: 0, summary: detail, ok: false))
                    return
                }
            case .html(let controllerBox):
                guard let controller = controllerBox.value else {
                    await activeTransport.sendToolResult(callID: callID, outputJSON: #"{"ok":false,"reason":"html_controller_unavailable"}"#)
                    return
                }
                committer.stageAndCommitToHTML(
                    synthesized: synthesized,
                    controller: controller,
                    fallbackSceneKey: controller.currentSceneKey,
                    actionName: "AI 书写",
                    plot: plot,
                    registration: regSpec,
                    registeredItemOut: { registeredItem = $0 }
                )
            case .harness, .none:
                await activeTransport.sendToolResult(callID: callID, outputJSON: #"{"ok":false,"reason":"no_ink_canvas_attached"}"#)
                return
            }
            turnLayoutCoordinator = proposedLayout
            let figure: RecentAIFigureMemory?
            switch canvasAction {
            case .drawShape, .drawAxesPlot, .drawPolyline: figure = proposedLayout.recentAIFigure(for: sceneKey)
            default: figure = nil
            }
            // 记录本次 AI 落笔包围盒与笔画数，避免连续多轮叠字并支持「擦掉上一组 / 换一个」整组精准擦除
            lastCommittedAIStrokeCountByScene[sceneKey] = synthesized.count
            let rawUnionRect = synthesized.reduce(CGRect.null) { $0.union($1.boundingRect) }
            var placedBBox1000: [Int]?
            if !rawUnionRect.isNull {
                let unionRect = CGRect(
                    x: rawUnionRect.minX,
                    y: rawUnionRect.minY,
                    width: max(rawUnionRect.width, 2.0),
                    height: max(rawUnionRect.height, 2.0)
                )
                placedBBox1000 = SpatialLayoutSceneSummary.bbox1000(for: unionRect, in: context.viewportBounds)
                var list = recentAIWriteRectsByScene[sceneKey] ?? []
                list.append(unionRect)
                if list.count > 12 {
                    list.removeFirst(list.count - 12)
                }
                recentAIWriteRectsByScene[sceneKey] = list
                recordPaperAIWriteGeometryIfNeeded(
                    viewportUnionRect: unionRect,
                    recentFigure: figure
                )
                fusionCoordinator.invalidateCachedFrame()
            }
            if context.isCorrectionOrMoveTurn {
                fusionCoordinator.consumeLatestAnchorAfterCorrection()
            }

            let isWriteAction: Bool = {
                if case .writeInk = canvasAction { return true }
                return false
            }()
            let stepResult = SkydivePipelineStepResult(
                callID: callID,
                toolName: canvasAction.toolName,
                ok: true,
                summary: canvasAction.summary,
                itemID: registeredItem?.id,
                placedBBox1000: placedBBox1000
            )
            pipelineEngine.recordStepResult(
                stepResult,
                isWriteMutation: isWriteAction,
                isNavigation: false,
                isCanvasMutation: true
            )
            showTransientActionHint("正在\(canvasAction.summary)", duration: 2.2)
            committedActionCount += 1
            await activeTransport.sendToolResult(callID: callID, outputJSON: stepResult.toJSONString())
        }
    }

    private func executeEraseInkAction(
        callID: String,
        command: EraseInkCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        let context = buildSynthesisAnchorContext()
        let viewportBounds = context.viewportBounds
        let sceneKey = currentSceneKeyForInkHistory()
        let lastBatchCount = lastCommittedAIStrokeCountByScene[sceneKey] ?? 0

        if committer.stagingOverlayView.window != nil {
            if let rect = command.bounds?.toRect(in: viewportBounds) {
                committer.stagingOverlayView.showEraseFeedback(in: rect)
            } else if !command.points.isEmpty {
                let pts = command.points.map { $0.toPoint(in: viewportBounds) }
                let xs = pts.map(\.x), ys = pts.map(\.y)
                if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                    committer.stagingOverlayView.showEraseFeedback(
                        in: CGRect(x: minX - 24, y: minY - 24, width: max(48, maxX - minX + 48), height: max(48, maxY - minY + 48))
                    )
                }
            }
        }

        var ok = false
        var detail = ""
        var erasedCount = 0

        var targetPaperPageID: UUID?
        var targetPaperPageIndex: Int?
        var targetPaperEraseRect: CGRect?

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value, let pageStack = session.canvas as? PageStackController {
                let eraseViewportRect: CGRect? = {
                    if let rect = command.bounds?.toRect(in: viewportBounds) {
                        return rect
                    }
                    if !command.points.isEmpty {
                        let pts = command.points.map { $0.toPoint(in: viewportBounds) }
                        let xs = pts.map(\.x), ys = pts.map(\.y)
                        if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                            return CGRect(x: minX - 18, y: minY - 18, width: max(36, maxX - minX + 36), height: max(36, maxY - minY + 36))
                        }
                    }
                    return nil
                }()
                let hitCenter = eraseViewportRect.map { CGPoint(x: $0.midX, y: $0.midY) }
                let resolvedPageIndex = pageStack.liveVoiceTargetPageIndex(
                    forViewportPoint: hitCenter,
                    fallbackPageIndex: session.currentPage
                ) ?? session.currentPage
                let pageID: UUID? = session.document.pages.indices.contains(resolvedPageIndex)
                    ? session.document.pages[resolvedPageIndex].id
                    : nil
                targetPaperPageID = pageID
                targetPaperPageIndex = resolvedPageIndex
                if let eraseViewportRect, session.document.pages.indices.contains(resolvedPageIndex) {
                    targetPaperEraseRect = pageStack.convertViewportRectToPage(
                        eraseViewportRect,
                        pageIndex: resolvedPageIndex
                    )
                }
                if let pageID, command.scope == .aiAll || command.scope == .all {
                    committer.cancelPendingPaperAIStrokes(forPageID: pageID)
                }
                let aiDates = pageID.map { committer.aiStrokeCreationDates(forPageID: $0) } ?? []
                let res = await pageStack.eraseLiveVoiceInk(
                    command,
                    lastAIStrokeCount: lastBatchCount,
                    aiStrokeCreationDates: aiDates,
                    session: session
                )
                ok = res.ok
                detail = res.detail
                erasedCount = res.erasedCount
                if ok, let pageID, command.scope == .aiAll || command.scope == .all {
                    committer.clearTrackedAIStrokes(forPageID: pageID)
                }
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value,
               let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                let htmlSceneKey = delegate.activeHTMLSceneKey
                if command.scope == .aiAll || command.scope == .all {
                    committer.cancelPendingHTMLAIStrokes(forHTMLScene: htmlSceneKey)
                }
                let aiDates = committer.aiStrokeCreationDates(forHTMLScene: htmlSceneKey)
                let res = await delegate.eraseHTMLInk(
                    command,
                    lastAIStrokeCount: lastBatchCount,
                    aiStrokeCreationDates: aiDates
                )
                ok = res.ok
                detail = res.detail
                erasedCount = res.erasedCount
                if ok, command.scope == .aiAll || command.scope == .all {
                    committer.clearTrackedAIStrokes(forHTMLScene: htmlSceneKey)
                }
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前页面无手写笔迹图层"
        }

        if ok {
            committedActionCount += 1
            if command.scope == .all {
                recentAIWriteRectsByScene[sceneKey] = []
                if let targetPaperPageID {
                    recentPaperAIWritePageRects[targetPaperPageID] = []
                    recentPaperAIFigureByPage.removeValue(forKey: targetPaperPageID)
                }
                frozenPreviousPaperFigureForTurn = nil
                lastCommittedAIStrokeCountByScene[sceneKey] = 0
                turnLayoutCoordinator.resetAll()
            } else if command.scope == .aiAll {
                recentAIWriteRectsByScene[sceneKey] = []
                if let targetPaperPageID {
                    recentPaperAIWritePageRects[targetPaperPageID] = []
                    recentPaperAIFigureByPage.removeValue(forKey: targetPaperPageID)
                }
                frozenPreviousPaperFigureForTurn = nil
                lastCommittedAIStrokeCountByScene[sceneKey] = 0
                turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
            } else if command.scope == .last {
                if var rects = recentAIWriteRectsByScene[sceneKey], !rects.isEmpty {
                    rects.removeLast()
                    recentAIWriteRectsByScene[sceneKey] = rects
                }
                if let targetPaperPageID {
                    if var pageRects = recentPaperAIWritePageRects[targetPaperPageID], !pageRects.isEmpty {
                        pageRects.removeLast()
                        recentPaperAIWritePageRects[targetPaperPageID] = pageRects
                    }
                    recentPaperAIFigureByPage.removeValue(forKey: targetPaperPageID)
                }
                frozenPreviousPaperFigureForTurn = nil
                lastCommittedAIStrokeCountByScene[sceneKey] = 0
                turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
            } else if command.scope == .region,
                      let targetPaperPageID,
                      let targetPaperEraseRect,
                      targetPaperPageIndex != nil {
                if var pageRects = recentPaperAIWritePageRects[targetPaperPageID] {
                    pageRects.removeAll { $0.intersects(targetPaperEraseRect) }
                    recentPaperAIWritePageRects[targetPaperPageID] = pageRects
                }
                if let fig = recentPaperAIFigureByPage[targetPaperPageID],
                   fig.pageBounds.intersects(targetPaperEraseRect) {
                    recentPaperAIFigureByPage.removeValue(forKey: targetPaperPageID)
                    frozenPreviousPaperFigureForTurn = nil
                }
            }
            showTransientActionHint(detail, duration: 2.0)
            fusionCoordinator.invalidateCachedFrame()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        pipelineEngine.recordStepResult(
            SkydivePipelineStepResult(
                callID: callID,
                toolName: "erase_ink",
                ok: ok,
                summary: detail,
                erasedCount: erasedCount
            ),
            isCanvasMutation: ok
        )
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeCommitResult(strokes: erasedCount, summary: detail, ok: ok)
        )
    }

    private func executeToolboxAction(
        callID: String,
        command rawCommand: ToolboxActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        if case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           controller.arePageLandmarksStale {
            await controller.refreshInteractiveContextForLiveVoice()
        }
        let context = buildSynthesisAnchorContext()
        let viewportBounds = context.viewportBounds
        let sceneKey = currentSceneKeyForInkHistory()
        var command = PageLandmarkResolver.resolveToolboxCommand(
            rawCommand,
            utterance: turnUserUtterance,
            landmarks: context.pageLandmarks,
            viewportBounds: viewportBounds
        )
        // 套索操作若模型未显式给 bounds，自动回退最近一轮 AI 绘制的图形区域，让“把刚画的缩小/旋转/挪开”直接可用
        if command.bounds == nil,
           [.lassoDelete, .lassoRecolor, .lassoMove, .lassoRotate, .lassoScale].contains(command.op),
           viewportBounds.width > 1,
           viewportBounds.height > 1 {
            let fallbackRect = resolvedCurrentRecentFigure(for: sceneKey)?.boundsInViewport
                ?? currentRecentAIRectsInViewport(for: sceneKey, viewportBounds: viewportBounds).last
            if let rect = fallbackRect, !rect.isNull, !rect.isEmpty {
                command.bounds = RealtimeNormRect(
                    x: max(0, min(1, Double((rect.minX - viewportBounds.minX) / viewportBounds.width))),
                    y: max(0, min(1, Double((rect.minY - viewportBounds.minY) / viewportBounds.height))),
                    width: max(0.02, min(1, Double(rect.width / viewportBounds.width))),
                    height: max(0.02, min(1, Double(rect.height / viewportBounds.height)))
                )
            }
        }

        // 1) 激光笔指向：在 120Hz 只读覆盖层播放醒目激光光点/红框，并同步转发至外接投影大屏！
        if command.op == .laserPoint {
            let rect = command.bounds?.toRect(in: viewportBounds)
            let pt = command.point?.toPoint(in: viewportBounds)
                ?? rect.map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: viewportBounds.midX, y: viewportBounds.midY)
            if committer.stagingOverlayView.window != nil {
                committer.stagingOverlayView.showLaserFeedback(at: pt, rect: rect)
            }
            switch surface {
            case .paper(let sessionBox, _, _, _):
                sessionBox.value?.canvas?.forwardLiveVoiceLaserToExternalDisplay(viewportPoint: pt)
            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                    delegate.forwardHTMLLaserToExternalDisplay(viewportPoint: pt)
                }
            default:
                break
            }
            committedActionCount += 1
            showTransientActionHint("激光笔已标注位置", duration: 2.0)
            await activeTransport.sendToolResult(
                callID: callID,
                outputJSON: Self.encodeCommitResult(strokes: 0, summary: "激光笔已指向")
            )
            return
        }

        // 2) 荧光笔高亮：合成为真实半透明原生可编辑 PKStroke 写入画布
        if command.op == .highlight {
            let strokes = StrokeSynthesizer.synthesizeHighlight(
                bounds: command.bounds,
                points: command.points,
                colorHex: command.colorHex,
                lineWidth: command.lineWidth,
                context: context
            )
            guard !strokes.isEmpty else {
                await activeTransport.sendToolResult(callID: callID, outputJSON: #"{"ok":false,"reason":"empty_highlight"}"#)
                return
            }
            let sceneKey = currentSceneKeyForInkHistory()
            let accepted: Bool
            switch surface {
            case .paper(let sessionBox, _, _, _):
                accepted = sessionBox.value.map {
                    committer.stageAndCommitToPaper(synthesized: strokes, session: $0, actionName: "AI 荧光标注")
                } ?? false
            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    committer.stageAndCommitToHTML(synthesized: strokes, controller: controller, fallbackSceneKey: controller.currentSceneKey, actionName: "AI 荧光标注")
                    accepted = true
                } else { accepted = false }
            case .harness, .none: accepted = false
            }
            if accepted {
                lastCommittedAIStrokeCountByScene[sceneKey] = strokes.count
                showTransientActionHint("正在荧光笔高亮…", duration: 1.8)
                committedActionCount += 1
            }
            await activeTransport.sendToolResult(
                callID: callID,
                outputJSON: Self.encodeCommitResult(strokes: accepted ? strokes.count : 0,
                    summary: accepted ? "已荧光笔高亮" : "高亮位置超出当前纸面或页面不可写", ok: accepted)
            )
            return
        }

        // 3) 其余原生工具箱实体操作（复习胶带、文本框、套索删改移、直尺、改画笔样式）
        var ok = false
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, let brushStyle):
            if let session = sessionBox.value, let pageStack = session.canvas as? PageStackController {
                let res = await pageStack.performLiveVoiceToolboxAction(command, session: session, brushStyleHandler: brushStyle)
                ok = res.ok
                detail = res.detail
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value,
               let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                let res = await delegate.performHTMLToolboxAction(command)
                ok = res.ok
                detail = res.detail
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面无工具箱画布"
        }

        if ok {
            committedActionCount += 1
            // 套索删除/移动/旋转/缩放成功后同步更新本场景 AI 占用记录，释放旧位置空间并记录新位置防后续重叠
            if let normRect = command.bounds,
               [.lassoDelete, .lassoMove, .lassoRotate, .lassoScale].contains(command.op) {
                let selectionRect = normRect.toRect(in: viewportBounds).insetBy(dx: -12, dy: -12)
                var rects = recentAIWriteRectsByScene[sceneKey] ?? []
                switch command.op {
                case .lassoDelete:
                    rects.removeAll { $0.intersects(selectionRect) }
                    turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
                case .lassoMove:
                    if let endPt = command.endPoint {
                        let dest = endPt.toPoint(in: viewportBounds)
                        let dx = dest.x - selectionRect.midX
                        let dy = dest.y - selectionRect.midY
                        rects = rects.map { r in
                            r.intersects(selectionRect) ? r.offsetBy(dx: dx, dy: dy) : r
                        }
                    } else {
                        rects.removeAll { $0.intersects(selectionRect) }
                    }
                    turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
                case .lassoRotate:
                    if let deg = command.angleDeg {
                        let pivot = command.point?.toPoint(in: viewportBounds)
                            ?? CGPoint(x: selectionRect.midX, y: selectionRect.midY)
                        let rot = RealtimeLassoTransformMath.rotationTransform(angleDeg: deg, around: pivot)
                        rects = rects.map { r in
                            r.intersects(selectionRect) ? r.applying(rot) : r
                        }
                    }
                    turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
                case .lassoScale:
                    if let factor = command.scaleFactor {
                        let pivot = command.point?.toPoint(in: viewportBounds)
                            ?? CGPoint(x: selectionRect.midX, y: selectionRect.midY)
                        let sc = RealtimeLassoTransformMath.scaleTransform(factor: factor, around: pivot)
                        rects = rects.map { r in
                            r.intersects(selectionRect) ? r.applying(sc) : r
                        }
                    }
                    turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
                default:
                    break
                }
                recentAIWriteRectsByScene[sceneKey] = rects
                updatePaperAIWriteRectsAfterLassoIfNeeded(
                    op: command.op,
                    selectionViewportRect: selectionRect,
                    command: command,
                    viewportBounds: viewportBounds
                )
            }
            showTransientActionHint(detail, duration: 2.0)
            fusionCoordinator.invalidateCachedFrame()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        pipelineEngine.recordStepResult(
            SkydivePipelineStepResult(callID: callID, toolName: "toolbox_action", ok: ok, summary: detail),
            isCanvasMutation: ok
        )
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeCommitResult(strokes: 0, summary: detail, ok: ok)
        )
    }

    // MARK: - 可揭开便签（Sticky Note）执行闭环（新建手写 / 续写 / 揭开 / 盖回 & 密集页面自动兜底）

    private func executeStickyNoteAction(
        callID: String,
        command: StickyNoteActionCommand,
        preferredViewportRect: CGRect?,
        autoFallbackReason: Bool,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        if case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           controller.arePageLandmarksStale {
            await controller.refreshInteractiveContextForLiveVoice()
        }

        let context = buildSynthesisAnchorContext()
        let safeBounds = context.effectiveSafeBounds
        let viewportBounds = context.viewportBounds
        let paperStyle = StickyNotePaperStyle.parse(command.style.rawValue)
        let fontSize = CGFloat(command.fontSizePt ?? 21.0)
        let colorHex = command.colorHex ?? context.defaultColorHex

        let visibleNotes: [StickyNoteViewportSummary] = {
            switch surface {
            case .paper(let sessionBox, _, _, _):
                return sessionBox.value?.visibleStickyNotesInViewport() ?? []
            case .html(let controllerBox):
                return controllerBox.value?.visibleStickyNotesInViewport() ?? []
            case .harness, .none:
                return []
            }
        }()

        func resolveTargetSummary(requestedID: String?) -> StickyNoteViewportSummary? {
            guard !visibleNotes.isEmpty else { return nil }
            if let raw = requestedID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                if let uuid = UUID(uuidString: raw),
                   let exact = visibleNotes.first(where: { $0.id == uuid }) {
                    return exact
                }
                let lower = raw.lowercased()
                if let prefixHit = visibleNotes.first(where: { $0.id.uuidString.lowercased().hasPrefix(lower) }) {
                    return prefixHit
                }
                if let titleHit = visibleNotes.first(where: { $0.title.lowercased().contains(lower) }) {
                    return titleHit
                }
            }
            return visibleNotes.last
        }

        func resolveCreateViewportRect() -> CGRect {
            if let preset = preferredViewportRect, !preset.isNull, preset.width >= 160, preset.height >= 120 {
                return preset
            }
            let proximityRect = PageLandmarkResolver.resolveSubjectProximityRect(
                nearLandmarkID: command.nearLandmarkID,
                utterance: turnUserUtterance,
                action: .stickyNote(command),
                context: context
            )
            let explicitSize: CGSize? = {
                guard command.width != nil || command.height != nil else { return nil }
                let w = command.width.map { CGFloat($0) * viewportBounds.width } ?? StickyNoteAnnotation.defaultSize.width
                let h = command.height.map { CGFloat($0) * viewportBounds.height } ?? StickyNoteAnnotation.defaultSize.height
                return CGSize(width: w, height: h)
            }()
            return StrokeSynthesizer.computeRecommendedStickyNoteRect(
                forText: command.text ?? command.title ?? "",
                preferredAnchor: command.anchor,
                preferredSize: explicitSize,
                in: safeBounds,
                viewportBounds: viewportBounds,
                avoiding: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                subjectProximityRect: proximityRect,
                fontSizePt: fontSize,
                headerHeight: StickyNoteAnnotation.headerHeight
            )
        }

        // 若模型调用 append 时当前页还没有便签，自动平滑降级为 create，确保步骤绝不丢失
        let effectiveOp: StickyNoteActionCommand.Operation = (command.op == .append && visibleNotes.isEmpty)
            ? .create
            : command.op

        var ok = false
        var strokeCount = 0
        var targetNoteID: UUID?
        var detail = ""

        switch effectiveOp {
        case .create:
            let noteRect = resolveCreateViewportRect()
            let title = command.title ?? Self.inferAutoStickyNoteTitle(from: command.text ?? "", utterance: turnUserUtterance)
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    let res = committer.createStickyNoteOnPaper(
                        inViewportRect: noteRect,
                        title: title,
                        style: paperStyle,
                        text: command.text,
                        colorHex: colorHex,
                        fontSizePt: fontSize,
                        session: session
                    )
                    targetNoteID = res.noteID
                    strokeCount = res.strokeCount
                    ok = (res.noteID != nil)
                    detail = ok ? (autoFallbackReason ? "页面较满，已自动贴便签书写" : "已贴上便签「\(title)」") : "纸张画布只读或不可用"
                } else {
                    detail = "纸张画布不可用"
                }

            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    let res = committer.createStickyNoteOnHTML(
                        inViewportRect: noteRect,
                        title: title,
                        style: paperStyle,
                        text: command.text,
                        colorHex: colorHex,
                        fontSizePt: fontSize,
                        controller: controller
                    )
                    targetNoteID = res.noteID
                    strokeCount = res.strokeCount
                    ok = (res.noteID != nil)
                    detail = ok ? (autoFallbackReason ? "页面较满，已自动贴便签书写" : "已贴上便签「\(title)」") : "HTML 便签层暂不可用"
                } else {
                    detail = "HTML 画布不可用"
                }

            case .harness, .none:
                detail = "当前界面不支持贴便签"
            }

        case .append:
            guard let target = resolveTargetSummary(requestedID: command.stickyNoteID) else {
                detail = "当前页没有可续写的便签"
                break
            }
            guard let body = command.text, !body.isEmpty else {
                detail = "缺少要续写的内容"
                break
            }
            targetNoteID = target.id
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    let res = committer.appendToStickyNoteOnPaper(
                        target: target,
                        text: body,
                        colorHex: colorHex,
                        fontSizePt: fontSize,
                        session: session
                    )
                    ok = res.ok
                    strokeCount = res.strokeCount
                    detail = ok ? "已在便签「\(target.title)」续写" : "便签续写失败"
                } else {
                    detail = "纸张画布不可用"
                }

            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    let res = committer.appendToStickyNoteOnHTML(
                        target: target,
                        text: body,
                        colorHex: colorHex,
                        fontSizePt: fontSize,
                        controller: controller
                    )
                    ok = res.ok
                    strokeCount = res.strokeCount
                    detail = ok ? "已在便签「\(target.title)」续写" : "便签续写失败"
                } else {
                    detail = "HTML 画布不可用"
                }

            case .harness, .none:
                detail = "当前界面不支持便签续写"
            }

        case .peel, .unpeel:
            let shouldPeel = (effectiveOp == .peel)
            let resolvedTarget = resolveTargetSummary(requestedID: command.stickyNoteID)
            let explicitUUID = resolvedTarget?.id ?? command.stickyNoteID.flatMap(UUID.init(uuidString:))
            targetNoteID = explicitUUID

            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value,
                   session.setStickyNotePeeled(shouldPeel, id: explicitUUID) != nil {
                    ok = true
                    detail = shouldPeel ? "已揭开便签露出底下书页" : "已盖回便签"
                } else {
                    detail = "当前页没有可操作的便签"
                }

            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   controller.setStickyNotePeeled(shouldPeel, id: explicitUUID) != nil {
                    ok = true
                    detail = shouldPeel ? "已揭开便签露出底下书页" : "已盖回便签"
                } else {
                    detail = "当前页没有可操作的便签"
                }

            case .harness, .none:
                detail = "当前界面无便签"
            }

        case .delete:
            let resolvedTarget = resolveTargetSummary(requestedID: command.stickyNoteID)
            let explicitUUID = resolvedTarget?.id ?? command.stickyNoteID.flatMap(UUID.init(uuidString:))
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value,
                   let deletedID = session.deleteStickyNote(id: explicitUUID) {
                    ok = true
                    targetNoteID = deletedID
                    committer.itemRegistry.removeByEntityID(deletedID)
                    detail = resolvedTarget.map { "已删除便签「\($0.title)」" } ?? "已删除便签"
                } else {
                    detail = "当前页没有可删除的便签"
                }
            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
                   let deletedID = delegate.deleteHTMLStickyNote(id: explicitUUID) {
                    ok = true
                    targetNoteID = deletedID
                    committer.itemRegistry.removeByEntityID(deletedID)
                    detail = resolvedTarget.map { "已删除便签「\($0.title)」" } ?? "已删除便签"
                } else {
                    detail = visibleNotes.isEmpty ? "当前页没有可删除的便签" : "HTML 删除便签通道尚未连接"
                }
            case .harness, .none:
                detail = "当前界面无便签"
            }

        case .deleteAll:
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    let pageID = session.shownPage?.id
                    let count = session.deleteAllStickyNotes()
                    ok = count > 0
                    if ok, let pageID {
                        for item in committer.itemRegistry.items(onPaperPageID: pageID) where item.kind == .stickyNote {
                            committer.itemRegistry.remove(id: item.id)
                        }
                    }
                    detail = count > 0 ? "已清空本页 \(count) 张便签" : "当前页没有便签"
                } else {
                    detail = "纸张画布不可用"
                }
            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                    let sceneKey = delegate.activeHTMLSceneKey
                    let count = delegate.deleteAllHTMLStickyNotes()
                    ok = count > 0
                    if ok {
                        for item in committer.itemRegistry.items(onHTMLSceneKey: sceneKey) where item.kind == .stickyNote {
                            committer.itemRegistry.remove(id: item.id)
                        }
                    }
                    detail = count > 0 ? "已清空本页 \(count) 张便签" : "当前页没有便签"
                } else {
                    detail = "HTML 画布不可用"
                }
            case .harness, .none:
                detail = "当前界面无便签"
            }

        case .move, .resize:
            guard let target = resolveTargetSummary(requestedID: command.stickyNoteID) else {
                detail = "当前页没有可移动或调整的便签"
                break
            }
            targetNoteID = target.id
            var nextRect = target.viewportRect
            if let anchor = command.anchor {
                let pt = anchor.toPoint(in: viewportBounds)
                nextRect.origin = pt
            }
            if let w = command.width {
                nextRect.size.width = max(160, CGFloat(w) * viewportBounds.width)
            }
            if let h = command.height {
                nextRect.size.height = max(120, CGFloat(h) * viewportBounds.height)
            }
            switch surface {
            case .paper(let sessionBox, _, _, _):
                ok = sessionBox.value?.moveStickyNote(id: target.id, toViewportRect: nextRect) ?? false
                detail = ok ? (effectiveOp == .resize ? "已调整便签尺寸" : "已移动便签「\(target.title)」") : "便签位置更新失败"
            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                    ok = delegate.moveHTMLStickyNote(id: target.id, toViewportRect: nextRect)
                    detail = ok ? (effectiveOp == .resize ? "已调整便签尺寸" : "已移动便签「\(target.title)」") : "HTML 便签位置更新失败"
                } else {
                    detail = "HTML 画布不可用"
                }
            case .harness, .none:
                detail = "当前界面不支持操作便签"
            }

        case .updateTitle, .restyle:
            guard let target = resolveTargetSummary(requestedID: command.stickyNoteID) else {
                detail = "当前页没有可修改的便签"
                break
            }
            targetNoteID = target.id
            let newTitle = effectiveOp == .updateTitle ? command.title : nil
            let newStyle: StickyNotePaperStyle? = (effectiveOp == .restyle) ? paperStyle : nil
            switch surface {
            case .paper(let sessionBox, _, _, _):
                ok = sessionBox.value?.updateStickyNoteMetadata(id: target.id, title: newTitle, style: newStyle) ?? false
                detail = ok ? "已更新便签属性" : "便签更新失败"
            case .html(let controllerBox):
                if let controller = controllerBox.value,
                   let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                    ok = delegate.updateHTMLStickyNoteMetadata(id: target.id, title: newTitle, style: newStyle)
                    detail = ok ? "已更新便签属性" : "HTML 便签更新失败"
                } else {
                    detail = "HTML 画布不可用"
                }
            case .harness, .none:
                detail = "当前界面不支持操作便签"
            }

        case .list:
            ok = true
            let names = visibleNotes.enumerated().map { "S\($0.offset + 1):\($0.element.title)" }.joined(separator: "、")
            detail = visibleNotes.isEmpty ? "当前页暂无便签" : "当前页共有 \(visibleNotes.count) 张便签（\(names)）"
        }

        if ok {
            committedActionCount += 1
            showTransientActionHint(detail, duration: 2.4)
            fusionCoordinator.invalidateCachedFrame()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }

        var payload: [String: Any] = [
            "ok": ok,
            "strokes": strokeCount,
            "summary": detail
        ]
        if let targetNoteID {
            payload["sticky_note_id"] = targetNoteID.uuidString
        }
        if autoFallbackReason {
            payload["auto_sticky_note_fallback"] = true
        }
        let outputJSON: String = {
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else {
                return Self.encodeCommitResult(strokes: strokeCount, summary: detail)
            }
            return str
        }()
        pipelineEngine.recordStepResult(
            SkydivePipelineStepResult(
                callID: callID,
                toolName: "sticky_note",
                ok: ok,
                summary: detail,
                extra: targetNoteID.map { ["sticky_note_id": $0.uuidString] } ?? [:]
            ),
            isWriteMutation: false,
            isNavigation: false,
            isCanvasMutation: ok && effectiveOp != .list
        )
        await activeTransport.sendToolResult(callID: callID, outputJSON: outputJSON)
    }

    private static func mapStickyNoteSummary(_ summary: StickyNoteViewportSummary) -> RealtimeActiveStickyNoteSummary {
        let remainingH = max(0.0, Double(summary.writableSize.height - summary.contentInkMaxY))
        return RealtimeActiveStickyNoteSummary(
            id: summary.id.uuidString,
            title: summary.title,
            bounds: RealtimeNormRect(
                x: Double(summary.normalizedRect.minX),
                y: Double(summary.normalizedRect.minY),
                width: Double(summary.normalizedRect.width),
                height: Double(summary.normalizedRect.height)
            ),
            isPeeled: summary.isPeeled,
            style: summary.style.rawValue,
            remainingWriteHeightPt: remainingH,
            hasInk: summary.hasInk
        )
    }

    // MARK: - 双 AI 并行线程 2（视觉排版导演 AI）调度与单轮便签统一执行器

    private func beginDualAITurn() {
        constructedThisTurn.removeAll()
        captionedThisTurn.removeAll()
        cancelActiveLayoutDirectorTask()
        layoutDirectorTurnSerial += 1
        activeTurnLayoutDirective = nil
        hasResolvedTurnLayoutDirective = false
        dualAITurnRouter.beginTurn()
    }

    private func cancelActiveLayoutDirectorTask() {
        activeLayoutDirectorTask?.cancel()
        activeLayoutDirectorTask = nil
    }

    private func cancelLayoutDirectorAndResetTurn() {
        cancelActiveLayoutDirectorTask()
        layoutDirectorTurnSerial += 1
        activeTurnLayoutDirective = nil
        hasResolvedTurnLayoutDirective = false
        dualAITurnRouter.beginTurn()
        resetTurnTracking()
    }

    private func currentVisibleStickyNotes() -> [StickyNoteViewportSummary] {
        switch surface {
        case .paper(let sessionBox, _, _, _):
            return sessionBox.value?.visibleStickyNotesInViewport() ?? []
        case .html(let controllerBox):
            return controllerBox.value?.visibleStickyNotesInViewport() ?? []
        case .harness, .none:
            return []
        }
    }

    private func launchLayoutDirectorConcurrently(
        utterance: String,
        visualFrame: RealtimeVisualFrame?
    ) {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let config = configCache else {
            hasResolvedTurnLayoutDirective = true
            return
        }
        // 跨页复合指令、批量填空、位置纠偏或流水线续跑轮次：跳过旧帧单区导演请求，防止把多空填空或挪移目标锁死进单个 write_region / 红激光框！
        if isExecutingPipelineContinuationTurn
            || RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: trimmed) != nil
            || SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(trimmed)
            || SkydivePipelineIntentClassifier.isFillBlankIntent(trimmed) {
            activeTurnLayoutDirective = nil
            hasResolvedTurnLayoutDirective = true
            return
        }
        let surfaceKind: String
        switch surface {
        case .html: surfaceKind = "html"
        case .paper: surfaceKind = "paper"
        case .harness, .none:
            hasResolvedTurnLayoutDirective = true
            return
        }

        cancelActiveLayoutDirectorTask()
        let serial = layoutDirectorTurnSerial
        let context = buildSynthesisAnchorContext(layoutDirective: nil)
        let activeNotes = currentVisibleStickyNotes().map(Self.mapStickyNoteSummary)
        let freshAnchor = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
            ? fusionCoordinator.latestLaserAnchor
            : nil
        let recentFigure = resolvedPreviousTurnFigure(
            for: currentSceneKeyForInkHistory(),
            viewportBounds: context.viewportBounds
        )
        let activeAIItems = currentVisibleCommittedAIItems(in: context.viewportBounds)
        let activeBlankSlots = currentVisibleBlankSlots(in: context.viewportBounds)
        var summary = SpatialLayoutSceneSummary.from(
            utterance: trimmed,
            surfaceKind: surfaceKind,
            context: context,
            activeStickyNotes: activeNotes,
            laserGesture: freshAnchor?.gestureKind,
            laserIsBlank: freshAnchor?.isBlankTarget,
            recentFigure: recentFigure,
            committedAIItems: activeAIItems,
            blankSlots: activeBlankSlots
        )
        summary.canvasGeometryJSON = canvasGeometryJSON(in: context.viewportBounds)
        let gridInput = fusionCoordinator.prepareDirectorGridRenderInput(
            pageLandmarks: context.pageLandmarks,
            activeStickyNotes: activeNotes,
            recentAIFigureBox: recentFigure?.normalizedBounds,
            viewportBounds: context.viewportBounds,
            fallbackJPEGData: visualFrame?.jpegData,
            committedAIItems: activeAIItems,
            blankSlots: activeBlankSlots
        )
        let client = layoutDirectorClient

        activeLayoutDirectorTask = Task { [weak self] in
            // 0..1000 标尺网格叠加与 JPEG 编码全部在后台线程执行，零阻塞主线程
            let gridJPEG: Data? = await Task.detached(priority: .userInitiated) {
                LaserVisionFusionCoordinator.renderDirectorGridJPEG(from: gridInput)
            }.value
            if Task.isCancelled { return nil }
            let directive = await client.requestDirective(
                config: config,
                summary: summary,
                gridAnnotatedJPEGData: gridJPEG,
                timeoutSeconds: 3.8
            )
            await MainActor.run { [weak self] in
                guard let self, self.layoutDirectorTurnSerial == serial, !Task.isCancelled else { return }
                self.activeTurnLayoutDirective = directive
                self.hasResolvedTurnLayoutDirective = true
                self.activeLayoutDirectorTask = nil
                self.dualAITurnRouter.applyLayoutDirective(directive)
            }
            return directive
        }
    }

    private func awaitTurnLayoutDirectiveIfNeeded() async -> SpatialLayoutDirective? {
        if hasResolvedTurnLayoutDirective {
            return activeTurnLayoutDirective
        }
        guard let task = activeLayoutDirectorTask else {
            hasResolvedTurnLayoutDirective = true
            return activeTurnLayoutDirective
        }
        let expectedSerial = layoutDirectorTurnSerial
        let directive = await task.value
        guard layoutDirectorTurnSerial == expectedSerial, !Task.isCancelled else {
            return nil
        }
        activeTurnLayoutDirective = directive
        hasResolvedTurnLayoutDirective = true
        activeLayoutDirectorTask = nil
        dualAITurnRouter.applyLayoutDirective(directive)
        return directive
    }

    private static func clampDirectorStickyNoteRect(_ preset: CGRect, in viewportBounds: CGRect) -> CGRect {
        let vpInset = viewportBounds.insetBy(dx: 8, dy: 8)
        let w = min(max(preset.width, 160), vpInset.width)
        let h = min(max(preset.height, 120), vpInset.height)
        let x = min(max(preset.minX, vpInset.minX), max(vpInset.minX, vpInset.maxX - w))
        let y = min(max(preset.minY, vpInset.minY), max(vpInset.minY, vpInset.maxY - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func executeDualAICreateStickyNote(
        callID: String,
        spec: StickyNoteTurnCreationSpec,
        context: StrokeSynthesisAnchorContext,
        autoFallbackReason: Bool,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        let safeBounds = context.effectiveSafeBounds
        let viewportBounds = context.viewportBounds
        let paperStyle = StickyNotePaperStyle.parse(spec.style.rawValue)
        let title = spec.title ?? Self.inferAutoStickyNoteTitle(from: spec.text ?? "", utterance: turnUserUtterance)
        let noteRect: CGRect = {
            if let preset = spec.preferredViewportRect, !preset.isNull, preset.width >= 150, preset.height >= 110 {
                // 导演 AI 指定的便签矩形仅做视口防出屏与最小尺寸保底
                return Self.clampDirectorStickyNoteRect(preset, in: viewportBounds)
            }
            let proximityRect = PageLandmarkResolver.resolveSubjectProximityRect(
                nearLandmarkID: spec.nearLandmarkID,
                utterance: turnUserUtterance,
                action: .stickyNote(StickyNoteActionCommand(op: .create, title: title, style: spec.style, text: spec.text, nearLandmarkID: spec.nearLandmarkID)),
                context: context
            )
            return StrokeSynthesizer.computeRecommendedStickyNoteRect(
                forText: spec.text ?? title,
                preferredAnchor: spec.anchor,
                preferredSize: spec.explicitSize,
                in: safeBounds,
                viewportBounds: viewportBounds,
                avoiding: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                subjectProximityRect: proximityRect,
                fontSizePt: spec.fontSizePt,
                headerHeight: StickyNoteAnnotation.headerHeight
            )
        }()

        var createdID: UUID?
        var strokeCount = 0
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value {
                let res = committer.createStickyNoteOnPaper(
                    inViewportRect: noteRect,
                    title: title,
                    style: paperStyle,
                    text: spec.text,
                    colorHex: spec.colorHex,
                    fontSizePt: spec.fontSizePt,
                    tool: spec.penTool,
                    lineWidth: spec.lineWidth,
                    session: session
                )
                createdID = res.noteID
                strokeCount = res.strokeCount
                detail = (createdID != nil)
                    ? (autoFallbackReason ? "页面较满，已自动贴便签书写" : "已贴上便签「\(title)」")
                    : "纸张画布只读或不可用"
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value {
                let res = committer.createStickyNoteOnHTML(
                    inViewportRect: noteRect,
                    title: title,
                    style: paperStyle,
                    text: spec.text,
                    colorHex: spec.colorHex,
                    fontSizePt: spec.fontSizePt,
                    tool: spec.penTool,
                    lineWidth: spec.lineWidth,
                    controller: controller
                )
                createdID = res.noteID
                strokeCount = res.strokeCount
                detail = (createdID != nil)
                    ? (autoFallbackReason ? "页面较满，已自动贴便签书写" : "已贴上便签「\(title)」")
                    : "HTML 便签层暂不可用"
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面不支持贴便签"
        }

        let ok = (createdID != nil)
        if let createdID {
            dualAITurnRouter.bindActiveTurnStickyNote(id: createdID.uuidString)
            committedActionCount += 1
            showTransientActionHint(detail, duration: 2.4)
            schedulePostStickyNoteFrameRefresh()
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        let payload = Self.encodeStickyNoteResult(
            ok: ok,
            strokes: strokeCount,
            summary: detail,
            noteID: createdID?.uuidString,
            autoFallback: autoFallbackReason
        )
        await activeTransport.sendToolResult(callID: callID, outputJSON: payload)
    }

    private func executeDualAICreateStickyNoteWithDiagram(
        callID: String,
        spec: StickyNoteTurnCreationSpec,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        context: StrokeSynthesisAnchorContext,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        let safeBounds = context.effectiveSafeBounds
        let viewportBounds = context.viewportBounds
        let paperStyle = StickyNotePaperStyle.parse(spec.style.rawValue)
        let title = spec.title ?? "示意图便签"
        let noteRect: CGRect = {
            if let preset = spec.preferredViewportRect, !preset.isNull, preset.width >= 150, preset.height >= 110 {
                return Self.clampDirectorStickyNoteRect(preset, in: viewportBounds)
            }
            return StrokeSynthesizer.computeRecommendedStickyNoteRect(
                forText: title,
                preferredAnchor: spec.anchor,
                preferredSize: CGSize(width: 300, height: 260),
                in: safeBounds,
                viewportBounds: viewportBounds,
                avoiding: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                fontSizePt: spec.fontSizePt,
                headerHeight: StickyNoteAnnotation.headerHeight
            )
        }()

        var createdID: UUID?
        var strokeCount = 0
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value {
                let res = committer.createStickyNoteWithDiagramOnPaper(
                    inViewportRect: noteRect,
                    title: title,
                    style: paperStyle,
                    diagramAction: diagramAction,
                    typography: typography,
                    session: session
                )
                createdID = res.noteID
                strokeCount = res.strokeCount
                detail = createdID != nil ? "已在便签「\(title)」内绘图" : "纸张画布不可用"
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value {
                let res = committer.createStickyNoteWithDiagramOnHTML(
                    inViewportRect: noteRect,
                    title: title,
                    style: paperStyle,
                    diagramAction: diagramAction,
                    typography: typography,
                    controller: controller
                )
                createdID = res.noteID
                strokeCount = res.strokeCount
                detail = createdID != nil ? "已在便签「\(title)」内绘图" : "HTML 便签层暂不可用"
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面不支持贴便签"
        }

        let ok = (createdID != nil)
        if let createdID {
            dualAITurnRouter.bindActiveTurnStickyNote(id: createdID.uuidString)
            committedActionCount += 1
            showTransientActionHint(detail, duration: 2.4)
            schedulePostStickyNoteFrameRefresh()
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        let payload = Self.encodeStickyNoteResult(ok: ok, strokes: strokeCount, summary: detail, noteID: createdID?.uuidString, autoFallback: false)
        await activeTransport.sendToolResult(callID: callID, outputJSON: payload)
    }

    private func executeDualAIAppendTextToStickyNote(
        callID: String,
        targetID: String,
        text: String,
        colorHex: String?,
        fontSizePt: CGFloat,
        lineWidth: Double?,
        penTool: RealtimeInkTool,
        liveNotes: [StickyNoteViewportSummary],
        context: StrokeSynthesisAnchorContext,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        guard let target = resolveLiveStickyNote(targetID: targetID, in: liveNotes) else {
            // 若目标便签已不存在，平滑自动新建并绑定本轮唯一便签
            let fallbackSpec = StickyNoteTurnCreationSpec(
                preferredViewportRect: context.layoutDirective?.stickyNoteRect(in: context.viewportBounds),
                title: context.layoutDirective?.stickyNotePlan?.title,
                style: context.layoutDirective?.stickyNotePlan?.style ?? .warmButter,
                text: text,
                colorHex: colorHex,
                fontSizePt: fontSizePt,
                lineWidth: lineWidth,
                penTool: penTool
            )
            await executeDualAICreateStickyNote(
                callID: callID,
                spec: fallbackSpec,
                context: context,
                autoFallbackReason: false,
                transport: activeTransport
            )
            return
        }

        var ok = false
        var strokeCount = 0
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value {
                if target.isPeeled {
                    _ = session.setStickyNotePeeled(false, id: target.id)
                }
                let res = committer.appendToStickyNoteOnPaper(
                    target: target,
                    text: text,
                    colorHex: colorHex,
                    fontSizePt: fontSizePt,
                    tool: penTool,
                    lineWidth: lineWidth,
                    session: session
                )
                ok = res.ok
                strokeCount = res.strokeCount
                detail = ok ? "已在便签「\(target.title)」写入" : "便签写入失败"
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value {
                if target.isPeeled {
                    _ = controller.setStickyNotePeeled(false, id: target.id)
                }
                let res = committer.appendToStickyNoteOnHTML(
                    target: target,
                    text: text,
                    colorHex: colorHex,
                    fontSizePt: fontSizePt,
                    tool: penTool,
                    lineWidth: lineWidth,
                    controller: controller
                )
                ok = res.ok
                strokeCount = res.strokeCount
                detail = ok ? "已在便签「\(target.title)」写入" : "便签写入失败"
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面不支持便签续写"
        }

        if ok {
            dualAITurnRouter.bindActiveTurnStickyNote(id: target.id.uuidString)
            committedActionCount += 1
            showTransientActionHint(detail, duration: 2.2)
            schedulePostStickyNoteFrameRefresh()
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        let payload = Self.encodeStickyNoteResult(ok: ok, strokes: strokeCount, summary: detail, noteID: target.id.uuidString, autoFallback: false)
        await activeTransport.sendToolResult(callID: callID, outputJSON: payload)
    }

    private func executeDualAIAppendDiagramToStickyNote(
        callID: String,
        targetID: String,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?,
        liveNotes: [StickyNoteViewportSummary],
        context: StrokeSynthesisAnchorContext,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        guard let target = resolveLiveStickyNote(targetID: targetID, in: liveNotes) else {
            let fallbackSpec = StickyNoteTurnCreationSpec(
                preferredViewportRect: context.layoutDirective?.stickyNoteRect(in: context.viewportBounds),
                title: context.layoutDirective?.stickyNotePlan?.title,
                style: context.layoutDirective?.stickyNotePlan?.style ?? .warmButter,
                colorHex: typography?.colorHex ?? context.defaultColorHex,
                fontSizePt: typography?.clampedFontSize ?? 21.0,
                lineWidth: typography?.clampedLineWidth.map(Double.init),
                penTool: typography?.penTool ?? .pen
            )
            await executeDualAICreateStickyNoteWithDiagram(
                callID: callID,
                spec: fallbackSpec,
                diagramAction: diagramAction,
                typography: typography,
                context: context,
                transport: activeTransport
            )
            return
        }

        var ok = false
        var strokeCount = 0
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value {
                if target.isPeeled {
                    _ = session.setStickyNotePeeled(false, id: target.id)
                }
                let res = committer.appendDiagramToStickyNoteOnPaper(
                    target: target,
                    diagramAction: diagramAction,
                    typography: typography,
                    session: session
                )
                ok = res.ok
                strokeCount = res.strokeCount
                detail = ok ? "已在便签「\(target.title)」内绘图" : "便签绘图失败"
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value {
                if target.isPeeled {
                    _ = controller.setStickyNotePeeled(false, id: target.id)
                }
                let res = committer.appendDiagramToStickyNoteOnHTML(
                    target: target,
                    diagramAction: diagramAction,
                    typography: typography,
                    controller: controller
                )
                ok = res.ok
                strokeCount = res.strokeCount
                detail = ok ? "已在便签「\(target.title)」内绘图" : "便签绘图失败"
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面不支持便签绘图"
        }

        if ok {
            dualAITurnRouter.bindActiveTurnStickyNote(id: target.id.uuidString)
            committedActionCount += 1
            showTransientActionHint(detail, duration: 2.2)
            schedulePostStickyNoteFrameRefresh()
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        let payload = Self.encodeStickyNoteResult(ok: ok, strokes: strokeCount, summary: detail, noteID: target.id.uuidString, autoFallback: false)
        await activeTransport.sendToolResult(callID: callID, outputJSON: payload)
    }

    private func resolveLiveStickyNote(targetID: String, in notes: [StickyNoteViewportSummary]) -> StickyNoteViewportSummary? {
        guard !notes.isEmpty else { return nil }
        let trimmed = targetID.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed),
           let exact = notes.first(where: { $0.id == uuid }) {
            return exact
        }
        let lower = trimmed.lowercased()
        if lower == "latest" || lower == "last" {
            return notes.last
        }
        if lower.hasPrefix("s"), let idx = Int(lower.dropFirst()), idx >= 1, idx <= notes.count {
            return notes[idx - 1]
        }
        if let prefix = notes.first(where: { $0.id.uuidString.lowercased().hasPrefix(lower) }) {
            return prefix
        }
        return notes.last
    }

    private func schedulePostStickyNoteFrameRefresh() {
        fusionCoordinator.invalidateCachedFrame()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard let self, self.isActive else { return }
            self.fusionCoordinator.warmVisualFrameInBackground()
        }
    }

    private static func encodeStickyNoteResult(
        ok: Bool,
        strokes: Int,
        summary: String,
        noteID: String?,
        autoFallback: Bool
    ) -> String {
        var payload: [String: Any] = [
            "ok": ok,
            "strokes": strokes,
            "summary": summary
        ]
        if let noteID, !noteID.isEmpty {
            payload["sticky_note_id"] = noteID
        }
        if autoFallback {
            payload["auto_sticky_note_fallback"] = true
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return Self.encodeCommitResult(strokes: strokes, summary: summary)
        }
        return str
    }

    private static func inferAutoStickyNoteTitle(from text: String, utterance: String) -> String {
        let lower = (utterance + " " + text).lowercased()
        if lower.contains("椭圆") { return "椭圆推导" }
        if lower.contains("双曲线") { return "双曲线推导" }
        if lower.contains("抛物线") { return "抛物线推导" }
        if lower.contains("证明") { return "证明过程" }
        if lower.contains("推导") { return "推导过程" }
        if lower.contains("总结") || lower.contains("笔记") { return "要点笔记" }
        return "解题过程"
    }

    private func requiresCommittedInkBarrier(before action: RealtimeCanvasAction) -> Bool {
        switch action {
        case .eraseInk:
            return true
        case .toolboxAction(let cmd):
            return [.lassoDelete, .lassoRecolor, .lassoMove, .lassoRotate, .lassoScale].contains(cmd.op)
        case .uiAction(let cmd):
            return [.undo, .redo, .clearAnnotations].contains(cmd.op)
        default:
            return false
        }
    }

    private func flushPendingInkCommitsBeforeBarrier() async {
        guard committer.hasPendingCommits else { return }
        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value {
                await committer.flushPendingPaperCommits(for: session)
            }
        case .html(let controllerBox):
            if let controller = controllerBox.value {
                await committer.flushPendingHTMLCommits(for: controller)
            }
        case .harness, .none:
            break
        }
    }

    private func executeUIInteractionAction(
        callID: String,
        command: UIInteractionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        let outcome = await performUIInteractionWithSettlement(command, transport: activeTransport)
        let isNav = [.turnPage, .scroll, .swipe, .zoom].contains(command.op)
        pipelineEngine.recordStepResult(
            SkydivePipelineStepResult(
                callID: callID,
                toolName: "ui_action",
                ok: outcome.ok,
                summary: outcome.detail
            ),
            isWriteMutation: false,
            isNavigation: isNav,
            isCanvasMutation: [.undo, .redo, .clearAnnotations].contains(command.op)
        )
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeUIActionResult(
                ok: outcome.ok,
                summary: outcome.detail,
                extra: outcome.meta
            )
        )
    }

    // MARK: - 完整工具箱扩展与 Agentic 流水线处理器（AI 对象修正 / 完整套索 / 投屏控制 / 页面与实体 / 流水线控制 / 讲题）

    private func continuePipelineWithObservation(
        expectedRunID: UUID,
        regionBBox1000: [Int]?,
        directivePrompt: String,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        guard pipelineEngine.state.isRunning,
              pipelineEngine.state.runID == expectedRunID,
              isActive,
              transport === activeTransport,
              !isSuspendedForTeaching,
              !Task.isCancelled else {
            return
        }
        isExecutingPipelineContinuationTurn = true
        state = .thinking
        turnCommittedActionCount = 0
        turnAssistantText = ""
        refreshPipelineIdleWatchdog()

        let context = buildSynthesisAnchorContext()
        let activeNotes = currentVisibleStickyNotes().map(Self.mapStickyNoteSummary)
        let freshFrame = await fusionCoordinator.captureVerificationFrame(
            region1000: regionBBox1000,
            pageLandmarks: context.pageLandmarks,
            activeStickyNotes: activeNotes
        )
        // 抓帧挂起期间若用户点击「中止」、语音 Barge-In、断线或切入讲题，立刻终止严禁僵尸续跑！
        guard pipelineEngine.state.isRunning,
              pipelineEngine.state.runID == expectedRunID,
              isActive,
              transport === activeTransport,
              !isSuspendedForTeaching,
              !Task.isCancelled else {
            if pipelineEngine.state.runID == expectedRunID {
                isExecutingPipelineContinuationTurn = false
            }
            return
        }
        let vp = freshFrame.map { CGRect(origin: .zero, size: $0.viewportSize) } ?? context.viewportBounds
        let items = currentVisibleCommittedAIItems(in: vp)
        let slots = currentVisibleBlankSlots(in: vp)
        let recentResults = Array(pipelineEngine.stepHistory.suffix(8))
        let obsText = SkydivePipelineEngine.buildObservationPrompt(
            stepIndex: pipelineEngine.state.totalIterations,
            originalUtterance: pipelineEngine.state.utterance,
            results: recentResults,
            committedItems: items,
            blankSlots: slots,
            directivePrompt: directivePrompt
        )
        await activeTransport.sendObservationTurn(text: obsText, visualFrame: freshFrame)
    }

    private func reconcileCommittedAIItemsWithLiveCanvas() {
        switch surface {
        case .paper(let sessionBox, _, _, _):
            guard let session = sessionBox.value,
                  let stack = session.canvas as? PageStackController else { return }
            for (index, _) in stack.liveVoiceVisiblePages where session.document.pages.indices.contains(index) {
                let page = session.document.pages[index]
                let ink = stack.canvas(forPage: index)?.ink ?? session.document.loadedInk(page.id)
                let pending = committer.stagedStrokes(page: page.id)
                let dates = Set(((ink?.strokes ?? []) + pending).map(\.path.creationDate))
                let entityIDs = Set(page.stickyNotes.map(\.id) + page.items.map(\.id))
                committer.itemRegistry.reconcile(
                    survivingStrokeDates: dates,
                    survivingEntityIDs: entityIDs,
                    onPaperPageID: page.id
                )
            }
        case .html(let controllerBox):
            guard let controller = controllerBox.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else { return }
            if let surviving = delegate.survivingHTMLStrokeDates() {
                let pending = committer.stagedStrokes(scene: delegate.activeHTMLSceneKey).map(\.path.creationDate)
                let dates = surviving.union(pending)
                // HTML 长网页滚动后部分便签会滑出视口，绝不可用仅含当前可见便签的集合裁剪台账；
                // 仅对完整图层笔迹集合对账，便签删除/清空由 delete/deleteAll 显式同步移除。
                committer.itemRegistry.reconcile(
                    survivingStrokeDates: dates,
                    survivingEntityIDs: nil,
                    onHTMLSceneKey: delegate.activeHTMLSceneKey
                )
            }
        case .harness, .none:
            break
        }
    }

    private func projectCommittedAIItemToViewport(_ item: CommittedAIItem) -> CGRect? {
        switch (item.surface, surface) {
        case (.paper(let pageID, let storedIdx), .paper(let sessionBox, _, _, _)):
            guard let session = sessionBox.value,
                  let stack = session.canvas as? PageStackController, stack.isViewLoaded else { return nil }
            let idx = session.document.index(of: pageID) ?? storedIdx
            guard session.document.pages.indices.contains(idx) else { return nil }
            return stack.convertPageRectToViewport(item.contentBounds, pageIndex: idx)
        case (.html(let sceneKey), .html(let controllerBox)):
            guard let controller = controllerBox.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
                  delegate.activeHTMLSceneKey == sceneKey else { return nil }
            // 通过两点反推内容系到视口系仿射比例
            let c0 = delegate.convertHTMLViewportPointToContent(.zero)
            let c1 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 100, y: 0))
            let c2 = delegate.convertHTMLViewportPointToContent(CGPoint(x: 0, y: 100))
            let sx = max(0.01, (c1.x - c0.x) / 100.0)
            let sy = max(0.01, (c2.y - c0.y) / 100.0)
            return CGRect(
                x: (item.contentBounds.minX - c0.x) / sx,
                y: (item.contentBounds.minY - c0.y) / sy,
                width: item.contentBounds.width / sx,
                height: item.contentBounds.height / sy
            )
        default:
            return nil
        }
    }

    private func currentVisibleCommittedAIItems(in viewportBounds: CGRect) -> [RealtimeCommittedAIItemPromptSummary] {
        reconcileCommittedAIItemsWithLiveCanvas()
        let candidates: [CommittedAIItem]
        switch surface {
        case .paper(let sessionBox, _, _, _):
            guard let session = sessionBox.value,
                  let stack = session.canvas as? PageStackController else { return [] }
            let visibleIDs = Set(stack.liveVoiceVisiblePages.compactMap {
                session.document.pages.indices.contains($0.index) ? session.document.pages[$0.index].id : nil
            })
            candidates = committer.itemRegistry.items(onPaperPageIDs: visibleIDs)
        case .html(let controllerBox):
            guard let controller = controllerBox.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else { return [] }
            candidates = committer.itemRegistry.items(onHTMLSceneKey: delegate.activeHTMLSceneKey)
        case .harness, .none:
            return []
        }
        return committer.itemRegistry.promptSummaries(
            for: candidates,
            projectBounds: { [weak self] item in self?.projectCommittedAIItemToViewport(item) },
            viewportBounds: viewportBounds
        )
    }

    private func refreshPaperBlanksIfNeeded(_ session: EditorSession) async {
        guard let sig = resolvePaperGeometrySignature(for: session), sig != cachedBlankSlots?.signature else { return }
        let slots: [RealtimeBlankSlot]
        if let provider = visiblePDFBlankSlotsProvider {
            slots = await provider()
        } else if let stack = session.canvas as? PageStackController {
            slots = await stack.visiblePDFFillBlankSlots()
        } else { return }
        if sig == resolvePaperGeometrySignature(for: session) { cachedBlankSlots = (sig, slots) }
    }

    private func currentVisibleBlankSlots(in viewportBounds: CGRect) -> [RealtimeBlankSlot] {
        guard viewportBounds.width > 10, viewportBounds.height > 10 else { return [] }
        if case .html(let box) = surface { return box.value?.hostViewController?.htmlBlankSlots ?? [] }
        if case .paper(let sessionBox, _, _, _) = surface, let session = sessionBox.value {
            let sig = resolvePaperGeometrySignature(for: session) ?? ""
            if let cached = cachedBlankSlots, cached.signature == sig {
                return cached.slots
            }
            // 从当前 PDF 文本行回退提取行内填空槽（Wave B 接入字符级 visiblePDFBlankSlotsProvider 后自动优先）
            if let pdf = pdfLandmarks, pdf.signature == sig {
                var slots: [RealtimeBlankSlot] = []
                for (text, lineRect) in pdf.lines {
                    let extracted = PDFTextReader.extractBlankSlotsFromLine(
                        lineText: text,
                        lineRect: lineRect,
                        charEntries: [],
                        pageSize: viewportBounds.size
                    )
                    for item in extracted {
                        let normRect = RealtimeNormRect.from(rect: item.rect, in: viewportBounds)
                        let baseY = Double((item.baselineY - viewportBounds.minY) / max(viewportBounds.height, 1))
                        slots.append(RealtimeBlankSlot(
                            id: "B\(slots.count + 1)",
                            lineText: item.lineText,
                            slotIndexInLine: item.slotIndexInLine,
                            bounds: normRect,
                            baselineY: baseY
                        ))
                    }
                }
                return slots
            }
        }
        return []
    }

    private func resolveTargetAIItem(requestedID: String?, viewportBounds: CGRect) -> CommittedAIItem? {
        reconcileCommittedAIItemsWithLiveCanvas()
        let pool: [CommittedAIItem]
        switch surface {
        case .paper(let sessionBox, _, _, _):
            guard let session = sessionBox.value,
                  let stack = session.canvas as? PageStackController else { return nil }
            let visibleIDs = Set(stack.liveVoiceVisiblePages.compactMap {
                session.document.pages.indices.contains($0.index) ? session.document.pages[$0.index].id : nil
            })
            pool = committer.itemRegistry.items(onPaperPageIDs: visibleIDs)
        case .html(let controllerBox):
            guard let controller = controllerBox.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else { return nil }
            pool = committer.itemRegistry.items(onHTMLSceneKey: delegate.activeHTMLSceneKey)
        case .harness, .none:
            return nil
        }
        if let requestedID, !requestedID.isEmpty,
           let direct = committer.itemRegistry.resolve(idOrQuery: requestedID) {
            return direct
        }
        // 若用户刚用激光笔圈出了写偏的 AI 项，自动优先命中红圈覆盖的 AI 项！
        if let laser = fusionCoordinator.latestLaserAnchor, laser.isFresh,
           let hit = committer.itemRegistry.resolveIntersecting(
               viewportRect: laser.laserBoxInViewport,
               in: pool,
               projectBounds: { [weak self] in self?.projectCommittedAIItemToViewport($0) }
           ) {
            return hit
        }
        return pool.last
    }

    private func reportBlankCorrectionFailure(_ detail: String, callID: String, transport: any RealtimeSessionTransport) async {
        let step = SkydivePipelineStepResult(callID: callID, toolName: "ai_item_action", ok: false, summary: detail)
        pipelineEngine.recordStepResult(step)
        showTransientActionHint(detail, duration: 2.2)
        await transport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executeAIItemAction(
        callID: String,
        command: AIItemActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        await flushPendingInkCommitsBeforeBarrier()
        let context = buildSynthesisAnchorContext()
        let viewportBounds = context.viewportBounds
        var ok = false
        var detail = ""
        var affectedItemID: String?
        var placedBBox1000: [Int]?
        var erasedCount: Int?

        var operation = command.op
        if let blankID = command.targetBlankID, operation == .move || operation == .replace {
            guard let slot = context.blankSlots.first(where: { $0.id.caseInsensitiveCompare(blankID) == .orderedSame }) else {
                await reportBlankCorrectionFailure("当前无可填写的 \(blankID)，请检查最新 blank_slots",
                                                   callID: callID, transport: activeTransport)
                return
            }
            // 旧版可能已把文字写得比横线还宽。仅平移会盖住相邻印刷文字，按原内容重新适配。
            if operation == .move, case .html = surface,
               let item = resolveTargetAIItem(requestedID: command.itemID, viewportBounds: viewportBounds),
               item.kind == .writeInk, let ink = projectCommittedAIItemToViewport(item) {
                let area = slot.writingRect(in: viewportBounds)
                if ink.width > area.width + 0.5 || ink.height > area.height + 0.5 { operation = .replace }
            }
        }
        switch operation {
        case .list:
            let visible = currentVisibleCommittedAIItems(in: viewportBounds)
            ok = true
            if visible.isEmpty {
                detail = "当前画面暂无由 Skydive 落盘的 AI 对象"
            } else {
                let brief = visible.map { "\($0.id): \($0.text) @ \($0.bbox1000)" }.joined(separator: "；")
                detail = "当前共有 \(visible.count) 项 AI 落墨：\(brief)"
            }
            let payloadObj: [String: Any] = [
                "ok": true,
                "summary": detail,
                "committed_ai_items": visible.map(\.promptJSONObject)
            ]
            let json = (try? JSONSerialization.data(withJSONObject: payloadObj, options: [.sortedKeys, .withoutEscapingSlashes]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? Self.encodeCommitResult(strokes: 0, summary: detail)
            pipelineEngine.recordStepResult(SkydivePipelineStepResult(callID: callID, toolName: "ai_item_action", ok: true, summary: detail))
            await activeTransport.sendToolResult(callID: callID, outputJSON: json)
            return

        case .delete:
            let targetIDs: [String] = {
                if !command.itemIDs.isEmpty { return command.itemIDs }
                if let resolved = resolveTargetAIItem(requestedID: command.itemID, viewportBounds: viewportBounds) {
                    return [resolved.id]
                }
                return []
            }()
            guard !targetIDs.isEmpty else {
                detail = "未找到可删除的 AI 落墨项"
                break
            }
            var totalRemoved = 0
            for tid in targetIDs {
                switch surface {
                case .paper(let sessionBox, _, _, _):
                    if let session = sessionBox.value {
                        let res = await committer.deleteAIItemOnPaper(itemID: tid, session: session)
                        if res.ok { totalRemoved += res.removedCount }
                    }
                case .html(let controllerBox):
                    if let controller = controllerBox.value {
                        let res = await committer.deleteAIItemOnHTML(itemID: tid, controller: controller)
                        if res.ok { totalRemoved += res.removedCount }
                    }
                default: break
                }
            }
            ok = totalRemoved > 0
            erasedCount = totalRemoved
            affectedItemID = targetIDs.first
            detail = ok ? "已精准删除 \(targetIDs.joined(separator: ", "))（共 \(totalRemoved) 笔）" : "未找到对应 AI 笔迹"

        case .move:
            guard let item = resolveTargetAIItem(requestedID: command.itemID, viewportBounds: viewportBounds),
                  let currentVPRect = projectCommittedAIItemToViewport(item) else {
                detail = "未找到要移动的 AI 落墨项"
                break
            }
            affectedItemID = item.id
            let deltaVP: CGPoint
            if let blankID = command.targetBlankID,
               let slot = context.blankSlots.first(where: { $0.id.caseInsensitiveCompare(blankID) == .orderedSame }) {
                let area = slot.writingRect(in: viewportBounds)
                deltaVP = CGPoint(x: area.midX - currentVPRect.midX, y: area.maxY - currentVPRect.maxY)
            } else if let tb = command.targetBounds {
                let dst = tb.toRect(in: viewportBounds)
                let align = command.verticalAlign ?? item.verticalAlign ?? .aboveLine
                let dy: CGFloat = (align == .aboveLine) ? ((dst.maxY - 3.0) - currentVPRect.maxY) : (dst.midY - currentVPRect.midY)
                deltaVP = CGPoint(x: dst.minX + 6.0 - currentVPRect.minX, y: dy)
            } else if let anchor = command.targetAnchor {
                let dst = anchor.toPoint(in: viewportBounds)
                let align = command.verticalAlign ?? item.verticalAlign
                let dy: CGFloat = (align == .aboveLine) ? ((dst.y - 3.0) - currentVPRect.maxY) : (dst.y - currentVPRect.minY)
                deltaVP = CGPoint(x: dst.x - currentVPRect.minX, y: dy)
            } else if command.dx != nil || command.dy != nil {
                deltaVP = CGPoint(
                    x: CGFloat(command.dx ?? 0) * viewportBounds.width,
                    y: CGFloat(command.dy ?? 0) * viewportBounds.height
                )
            } else {
                detail = "缺少移动目标位置（target_blank_id / target_anchor / dx / dy）"
                break
            }
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    let res = await committer.moveAIItemOnPaper(itemID: item.id, deltaInViewport: deltaVP, session: session)
                    ok = res.ok
                    detail = res.detail
                    if let u = res.updatedItem, let rect = projectCommittedAIItemToViewport(u) {
                        placedBBox1000 = SpatialLayoutSceneSummary.bbox1000(for: rect, in: viewportBounds)
                    }
                }
            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    let res = await committer.moveAIItemOnHTML(itemID: item.id, deltaInViewport: deltaVP, controller: controller)
                    ok = res.ok
                    detail = res.detail
                    if let u = res.updatedItem, let rect = projectCommittedAIItemToViewport(u) {
                        placedBBox1000 = SpatialLayoutSceneSummary.bbox1000(for: rect, in: viewportBounds)
                    }
                }
            default:
                detail = "当前画布不支持移动 AI 项"
            }

        case .replace:
            guard let item = resolveTargetAIItem(requestedID: command.itemID, viewportBounds: viewportBounds) else {
                detail = "未找到要修正的 AI 落墨项"
                break
            }
            affectedItemID = item.id
            let textToWrite = command.newText ?? item.text
            let currentVPRect = projectCommittedAIItemToViewport(item)
            let resolvedAnchor: RealtimeNormPoint? = {
                if let a = command.targetAnchor { return a }
                if let b = command.targetBounds { return RealtimeNormPoint(x: b.x, y: b.y + b.height) }
                if let r = currentVPRect, viewportBounds.width > 1, viewportBounds.height > 1 {
                    let alignment = command.verticalAlign ?? item.verticalAlign
                    let yVal = alignment == .aboveLine ? r.maxY + 3 : (alignment == .baseline ? r.maxY : r.minY)
                    return RealtimeNormPoint(
                        x: Double((r.minX - viewportBounds.minX) / viewportBounds.width),
                        y: Double((yVal - viewportBounds.minY) / viewportBounds.height)
                    )
                }
                return nil
            }()
            var writeCmd = WriteInkCommand(
                text: textToWrite,
                anchor: resolvedAnchor,
                anchorMode: .viewport,
                colorHex: command.colorHex ?? item.colorHex ?? context.defaultColorHex,
                fontSizePt: command.fontSizePt ?? item.fontSizePt ?? 24,
                tool: item.tool ?? .pen,
                verticalAlign: command.verticalAlign ?? item.verticalAlign ?? (command.targetBlankID != nil ? .aboveLine : nil),
                targetBlankID: command.targetBlankID
            )
            writeCmd.exactPlacement = true
            var replaceCtx = context
            replaceCtx.layoutDirective = nil
            replaceCtx.allowOverlayOnExistingContent = true
            replaceCtx.isCorrectionOrMoveTurn = true
            let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(writeCmd, context: replaceCtx)
            guard !outcome.strokes.isEmpty else {
                detail = "未能合成修正笔迹"
                break
            }
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    let res = await committer.replaceAIItemOnPaper(
                        itemID: item.id,
                        synthesized: outcome.strokes,
                        newText: textToWrite,
                        newColorHex: writeCmd.colorHex,
                        newFontSizePt: Double(outcome.effectiveFontSize),
                        newVerticalAlign: writeCmd.verticalAlign,
                        session: session
                    )
                    ok = res.ok
                    detail = res.detail
                    if let u = res.updatedItem, let rect = projectCommittedAIItemToViewport(u) {
                        placedBBox1000 = SpatialLayoutSceneSummary.bbox1000(for: rect, in: viewportBounds)
                    }
                }
            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    let res = await committer.replaceAIItemOnHTML(
                        itemID: item.id,
                        synthesized: outcome.strokes,
                        newText: textToWrite,
                        newColorHex: writeCmd.colorHex,
                        newFontSizePt: Double(outcome.effectiveFontSize),
                        newVerticalAlign: writeCmd.verticalAlign,
                        controller: controller
                    )
                    ok = res.ok
                    detail = res.detail
                    if let u = res.updatedItem, let rect = projectCommittedAIItemToViewport(u) {
                        placedBBox1000 = SpatialLayoutSceneSummary.bbox1000(for: rect, in: viewportBounds)
                    }
                }
            default:
                detail = "当前画布不支持替换 AI 项"
            }
        }

        if ok {
            committedActionCount += 1
            fusionCoordinator.consumeLatestAnchorAfterCorrection()
            fusionCoordinator.invalidateCachedFrame()
            showTransientActionHint(detail, duration: 2.2)
        } else {
            showTransientActionHint(detail, duration: 2.2)
        }
        let step = SkydivePipelineStepResult(
            callID: callID,
            toolName: "ai_item_action",
            ok: ok,
            summary: detail,
            itemID: affectedItemID,
            placedBBox1000: placedBBox1000,
            erasedCount: erasedCount
        )
        pipelineEngine.recordStepResult(
            step,
            isWriteMutation: (command.op == .move || command.op == .replace),
            isNavigation: false,
            isCanvasMutation: ok
        )
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executeLassoAction(
        callID: String,
        command rawCommand: LassoActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        await flushPendingInkCommitsBeforeBarrier()
        let context = buildSynthesisAnchorContext()
        let viewportBounds = context.viewportBounds
        var command = rawCommand

        // 1) 若指定了 item_ids，直接聚合对应 AI 项的实时视口包围盒作为套索选区
        if command.bounds == nil, !command.itemIDs.isEmpty {
            var unionVP = CGRect.null
            for iid in command.itemIDs {
                if let item = committer.itemRegistry.resolve(idOrQuery: iid),
                   let rect = projectCommittedAIItemToViewport(item) {
                    unionVP = unionVP.union(rect)
                }
            }
            if !unionVP.isNull && !unionVP.isEmpty {
                command.bounds = RealtimeNormRect.from(rect: unionVP.insetBy(dx: -8, dy: -8), in: viewportBounds)
            }
        }
        // 2) 若指定了 targetLandmarkID / targetText，匹配页面真实元素外框作为套索选区
        if command.bounds == nil,
           (command.targetLandmarkID != nil || command.targetText != nil),
           let matched = PageLandmarkResolver.matchTargetLandmark(
               targetLandmarkID: command.targetLandmarkID,
               targetText: command.targetText,
               utterance: turnUserUtterance,
               proposedRectInViewport: nil,
               viewportBounds: viewportBounds,
               landmarks: context.pageLandmarks
           ) {
            command.bounds = matched.landmark.bounds
        }

        var ok = false
        var detail = ""
        var extra: [String: String] = [:]

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let hook = onPaperLassoAction {
                let res = await hook(command, viewportBounds)
                ok = res.ok; detail = res.detail; extra = res.extra
            } else if let session = sessionBox.value, let canvas = session.canvas {
                switch command.op {
                case .select:
                    let vpRect = command.bounds?.toRect(in: viewportBounds)
                    let vpPoly = command.points.map { $0.toPoint(in: viewportBounds) }
                    let res = canvas.selectLassoRegionForLiveVoice(mode: command.mode ?? "freehand", viewportRect: vpRect, viewportPolygon: vpPoly)
                    ok = res.ok
                    detail = ok ? "已套索选中 \(res.strokeCount) 笔" : "套索选区桥接需完成宿主接线"
                    if let r = res.bounds {
                        extra["selection_bbox_1000"] = "\(SpatialLayoutSceneSummary.bbox1000(for: r, in: viewportBounds))"
                    }
                case .duplicate:
                    canvas.duplicateInkSelection()
                    ok = true; detail = "已复制套索选区"
                case .clear:
                    canvas.clearInkSelection()
                    ok = true; detail = "已取消套索选区"
                case .teach:
                    let rect = command.bounds?.toRect(in: viewportBounds)
                    if let handoff = onRequestEnterTeachingMode {
                        suspendForTeachingSession(windowID: teachingTakeoverWindowID ?? "live-voice-handoff")
                        handoff(turnUserUtterance, rect)
                        ok = true; detail = "已携套索选区进入 AI 讲题"
                    } else {
                        detail = "当前界面未启用讲题回调"
                    }
                case .move, .delete, .recolor, .rotate, .scale:
                    let mappedOp: ToolboxActionCommand.Operation = {
                        switch command.op {
                        case .move: return .lassoMove
                        case .delete: return .lassoDelete
                        case .recolor: return .lassoRecolor
                        case .rotate: return .lassoRotate
                        default: return .lassoScale
                        }
                    }()
                    let legacy = ToolboxActionCommand(
                        id: command.id, op: mappedOp, bounds: command.bounds,
                        point: command.pivot, endPoint: command.endPoint,
                        colorHex: command.colorHex, angleDeg: command.angleDeg, scaleFactor: command.scaleFactor
                    )
                    if let stack = canvas as? PageStackController {
                        let res = await stack.performLiveVoiceToolboxAction(legacy, session: session, brushStyleHandler: nil)
                        ok = res.ok; detail = res.detail
                    } else {
                        detail = "纸张画布不可用"
                    }
                case .copySnapshot, .convertMath, .askAI:
                    detail = "该套索动作需在 Wave B 宿主接线后生效"
                }
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let hook = onHTMLLassoAction {
                let res = await hook(command, viewportBounds)
                ok = res.ok; detail = res.detail; extra = res.extra
            } else if let controller = controllerBox.value,
                      let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                switch command.op {
                case .duplicate:
                    controller.duplicateLassoSelection()
                    ok = true; detail = "已复制套索选区"
                case .clear:
                    controller.clearLassoSelection()
                    ok = true; detail = "已取消套索选区"
                case .copySnapshot:
                    let img = await controller.copyLassoRegionSnapshotToPasteboard()
                    ok = img != nil
                    detail = ok ? "已复制选区截图到剪贴板" : "当前无活跃套索选区可截图"
                case .askAI:
                    let mode: AITaskMode = {
                        switch command.aiMode?.lowercased() {
                        case "typeset": return .typeset
                        case "detailed", "explain", "solve": return .detailed
                        case "grade", "check": return .grade
                        case "practice": return .practice
                        case "plot", "plotonly", "plot_only": return .plotOnly
                        default: return .concise
                        }
                    }()
                    controller.sendLassoSelectionToAI(mode: mode)
                    ok = true; detail = "已将套索选区发给 AI"
                case .convertMath:
                    controller.sendLassoSelectionToAI(mode: .typeset)
                    ok = true; detail = "已发送套索选区转标准公式"
                case .move, .delete, .recolor, .rotate, .scale:
                    let mappedOp: ToolboxActionCommand.Operation = {
                        switch command.op {
                        case .move: return .lassoMove
                        case .delete: return .lassoDelete
                        case .recolor: return .lassoRecolor
                        case .rotate: return .lassoRotate
                        default: return .lassoScale
                        }
                    }()
                    let legacy = ToolboxActionCommand(
                        id: command.id, op: mappedOp, bounds: command.bounds,
                        point: command.pivot, endPoint: command.endPoint,
                        colorHex: command.colorHex, angleDeg: command.angleDeg, scaleFactor: command.scaleFactor
                    )
                    let res = await delegate.performHTMLToolboxAction(legacy)
                    ok = res.ok; detail = res.detail
                case .select, .teach:
                    let res = await delegate.performHTMLLassoAction(command)
                    ok = res.ok; detail = res.detail; extra = res.extra
                }
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness, .none:
            detail = "当前界面不支持套索"
        }

        if ok {
            committedActionCount += 1
            fusionCoordinator.invalidateCachedFrame()
        }
        showTransientActionHint(detail, duration: 2.0)
        let step = SkydivePipelineStepResult(callID: callID, toolName: "lasso_action", ok: ok, summary: detail, extra: extra)
        pipelineEngine.recordStepResult(step, isCanvasMutation: ok && command.op != .select && command.op != .clear)
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executeProjectionAction(
        callID: String,
        command: ProjectionActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        var ok = false
        var detail = ""
        var extra: [String: String] = [:]
        let ext = ExternalDisplay.shared

        if let hook = onProjectionAction {
            let res = await hook(command)
            ok = res.ok; detail = res.detail; extra = res.extra
        } else {
            switch command.op {
            case .status:
                ok = true
                let modeLabel = (ext.alignmentMode == .fullPage) ? "full_page" : "fit_to_projector_aspect"
                extra["connected"] = ext.isConnected ? "true" : "false"
                extra["showing"] = ext.isShowing ? "true" : "false"
                extra["standby_wallpaper"] = ext.isShowingStandbyWallpaper ? "true" : "false"
                extra["alignment_mode"] = modeLabel
                if let badge = ext.externalAspectBadge { extra["aspect"] = badge }
                detail = ext.isConnected
                    ? (ext.isShowing ? "正在外接投屏（\(ext.externalAspectBadge ?? modeLabel)）" : "外接显示器已连接，当前为隐私待机壁纸")
                    : "未连接外接显示器"

            case .start:
                switch surface {
                case .paper(let sessionBox, _, _, _):
                    if let canvas = sessionBox.value?.canvas {
                        if !ext.isConnected && command.enabled == true {
                            ext.simulatedExternalSize = CGSize(width: 1920, height: 1080)
                            ok = true; detail = "未接外接屏，已开启 16:9 投屏预演框"
                        } else if ext.isConnected {
                            canvas.setExternalProjectionActive(true)
                            ok = true; detail = "已开启外接投屏"
                        } else {
                            detail = "未检测到外接显示器，请连接 HDMI / AirPlay 后重试"
                        }
                    } else { detail = "纸张画布不可用" }
                case .html(let controllerBox):
                    if let controller = controllerBox.value {
                        if !ext.isConnected && command.enabled == true {
                            ext.simulatedExternalSize = CGSize(width: 1920, height: 1080)
                            ok = true; detail = "未接外接屏，已开启 16:9 投屏预演框"
                        } else if ext.isConnected {
                            controller.startExternalPresentation()
                            ok = true; detail = "已开启课件外接投屏"
                        } else {
                            detail = "未检测到外接显示器，请连接 HDMI / AirPlay 后重试"
                        }
                    } else { detail = "HTML 画布不可用" }
                case .harness, .none:
                    detail = "当前界面不支持外接投屏"
                }

            case .stop, .standbyWallpaper:
                ext.simulatedExternalSize = nil
                switch surface {
                case .paper(let sessionBox, _, _, _):
                    if let canvas = sessionBox.value?.canvas {
                        // 先 pauseAutomaticStart 再 end(for:)，切入待机壁纸的同时保持 automaticStartSuspended == true 防止分栏/通知反抢
                        ext.pauseAutomaticStart(for: canvas)
                        canvas.setExternalProjectionActive(false)
                        ok = true
                        detail = (command.op == .standbyWallpaper || ext.isConnected)
                            ? "已切换为外接屏隐私待机壁纸"
                            : "已关闭外接投屏"
                    } else { detail = "纸张画布不可用" }
                case .html(let controllerBox):
                    if let controller = controllerBox.value {
                        if let host = controller.hostViewController {
                            ext.pauseAutomaticStart(for: host)
                        }
                        controller.stopExternalPresentation()
                        ok = true
                        detail = (command.op == .standbyWallpaper || ext.isConnected)
                            ? "已切换为外接屏隐私待机壁纸"
                            : "已关闭课件外接投屏"
                    } else { detail = "HTML 画布不可用" }
                case .harness, .none:
                    if ext.isConnected {
                        ext.ensureStandbyDisplayIfConnected()
                        ok = true; detail = "已切至隐私待机壁纸"
                    } else { detail = "当前未处于投屏状态" }
                }

            case .setAlignment:
                let mode: ProjectionAlignmentMode = (command.alignmentMode == "full_page") ? .fullPage : .fitToProjectorAspect
                switch surface {
                case .html(let controllerBox):
                    controllerBox.value?.setProjectionAlignmentMode(mode)
                default:
                    ext.alignmentMode = mode
                }
                ok = true
                detail = (mode == .fullPage) ? "已切换为全页投屏模式" : "已切换为贴合投影仪比例模式"

            case .fitGuide:
                if case .html(let controllerBox) = surface, let controller = controllerBox.value {
                    _ = controller.fitToProjectionGuide()
                    ok = true; detail = "已 1:1 贴合投屏对齐框"
                } else {
                    ext.alignmentMode = .fitToProjectorAspect
                    ext.showAlignmentGuideOnIPad = true
                    ok = true; detail = "已对齐投影仪比例"
                }

            case .toggleGuideOverlay:
                if let explicit = command.enabled {
                    ext.showAlignmentGuideOnIPad = explicit
                } else {
                    ext.showAlignmentGuideOnIPad.toggle()
                }
                ok = true
                detail = ext.showAlignmentGuideOnIPad ? "已显示投屏参考框" : "已隐藏投屏参考框"

            case .setPresentationMode:
                let enable = command.enabled ?? true
                switch surface {
                case .paper(let sessionBox, _, _, _):
                    if let session = sessionBox.value {
                        session.canvas?.setPresenting(enable)
                        ok = true
                        detail = enable ? "已进入全屏演示模式" : "已退出全屏演示模式"
                    } else { detail = "纸张画布不可用" }
                case .html(let controllerBox):
                    if let controller = controllerBox.value {
                        if enable { controller.startExternalPresentation() } else { controller.stopExternalPresentation() }
                        ok = true
                        detail = enable ? "已开启课件演示投屏" : "已退出课件演示投屏"
                    } else { detail = "HTML 画布不可用" }
                case .harness, .none:
                    detail = "当前界面不支持演示模式"
                }
            }
        }

        if ok { committedActionCount += 1 }
        showTransientActionHint(detail, duration: 2.0)
        let step = SkydivePipelineStepResult(callID: callID, toolName: "projection_action", ok: ok, summary: detail, extra: extra)
        pipelineEngine.recordStepResult(step)
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executeCanvasEntityAction(
        callID: String,
        command: CanvasEntityActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        await flushPendingInkCommitsBeforeBarrier()
        let viewportBounds = buildSynthesisAnchorContext().viewportBounds
        var ok = false
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, _, _):
            guard let session = sessionBox.value else {
                detail = "纸张画布不可用"
                break
            }
            switch command.op {
            case .deletePage:
                let res = session.deletePageForLiveVoice(pageNumber: command.page)
                ok = res.ok; detail = res.detail
                if ok {
                    turnHasExecutedNavigation = true
                    navigatedDuringCurrentTurn = true
                    fusionCoordinator.invalidateCachedFrame()
                }
            case .switchLayer:
                detail = "纸张笔记无需切换 HTML 黑板层"
            case .editTextBox:
                let pt = command.point?.toPoint(in: viewportBounds)
                ok = session.canvas?.editTextBoxForLiveVoice(
                    atViewportPoint: pt,
                    text: command.text ?? "",
                    colorHex: command.colorHex,
                    fontSizePt: command.fontSizePt
                ) ?? false
                detail = ok ? "已更新文本框内容" : "未找到目标文本框"
            case .moveTextBox:
                guard let endPt = command.endPoint?.toPoint(in: viewportBounds) else {
                    detail = "缺少文本框移动终点"
                    break
                }
                let pt = command.point?.toPoint(in: viewportBounds)
                ok = session.canvas?.moveTextBoxForLiveVoice(fromViewportPoint: pt, toViewportPoint: endPt) ?? false
                detail = ok ? "已移动文本框" : "未找到目标文本框"
            case .deleteTextBox:
                let pt = command.point?.toPoint(in: viewportBounds)
                ok = session.canvas?.deleteTextBoxForLiveVoice(atViewportPoint: pt) ?? false
                detail = ok ? "已删除文本框" : "未找到目标文本框"
            case .removeAllTapes:
                let count = session.canvas?.removeAllTapesOnCurrentPageForLiveVoice() ?? 0
                ok = count > 0
                detail = count > 0 ? "已移除本页全部 \(count) 条胶带" : "当前页没有复习胶带"
            }

        case .html(let controllerBox):
            guard let controller = controllerBox.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
                detail = "HTML 画布不可用"
                break
            }
            if command.op == .deletePage {
                detail = "HTML 互动课件不支持删除静态页面"
            } else {
                let res = await delegate.performHTMLEntityAction(command)
                ok = res.ok; detail = res.detail
                if ok && command.op == .switchLayer {
                    turnHasExecutedNavigation = true
                    navigatedDuringCurrentTurn = true
                    fusionCoordinator.invalidateCachedFrame()
                }
            }

        case .harness, .none:
            detail = "当前界面不支持该实体操作"
        }

        if ok {
            committedActionCount += 1
            fusionCoordinator.invalidateCachedFrame()
        }
        showTransientActionHint(detail, duration: 2.0)
        let step = SkydivePipelineStepResult(callID: callID, toolName: "entity_action", ok: ok, summary: detail)
        pipelineEngine.recordStepResult(
            step,
            isNavigation: ok && (command.op == .deletePage || command.op == .switchLayer),
            isCanvasMutation: ok
        )
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executePipelineControlAction(
        callID: String,
        command: PipelineControlCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        var detail = ""
        switch command.op {
        case .setPlan:
            pipelineEngine.setPlan(command.steps)
            pipelineState = pipelineEngine.state
            detail = "已规划 \(command.steps.count) 步流水线"
        case .inspectCanvas:
            let region1000: [Int]? = command.region.map { r in
                [
                    Int((r.x * 1000).rounded()),
                    Int((r.y * 1000).rounded()),
                    Int(((r.x + r.width) * 1000).rounded()),
                    Int(((r.y + r.height) * 1000).rounded())
                ]
            }
            pipelineEngine.recordInspectRequest(regionBBox1000: region1000)
            pipelineState = pipelineEngine.state
            detail = "已安排核验最新画布画面"
        case .complete:
            pipelineEngine.recordExplicitComplete(summary: command.summary)
            pipelineState = pipelineEngine.state
            detail = command.summary ?? "全部步骤已完成"
            showTransientActionHint(detail, duration: 2.2)
        case .abort:
            pipelineEngine.recordExplicitAbort(reason: command.summary)
            pipelineState = pipelineEngine.state
            detail = command.summary ?? "已中止流水线"
            showTransientActionHint(detail, duration: 2.2)
        }
        let step = SkydivePipelineStepResult(callID: callID, toolName: "pipeline_control", ok: true, summary: detail)
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    private func executeTeachingAction(
        callID: String,
        command: TeachingActionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
        let viewportBounds = buildSynthesisAnchorContext().viewportBounds
        var ok = false
        var detail = ""
        switch command.op {
        case .startLesson:
            let rect = command.region?.toRect(in: viewportBounds)
                ?? ((fusionCoordinator.latestLaserAnchor?.isFresh == true) ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport : nil)
            let prompt = command.prompt ?? turnUserUtterance
            if let handoff = onRequestEnterTeachingMode {
                suspendForTeachingSession(windowID: teachingTakeoverWindowID ?? "live-voice-handoff")
                handoff(prompt, rect)
                ok = true; detail = "已切入实时 AI 讲题模式"
            } else {
                detail = "当前界面未开启 AI 讲题入口"
            }
        case .stopLesson:
            if let stopFn = onRequestStopTeachingMode {
                stopFn()
                ok = true; detail = "已退出 AI 讲题模式"
            } else {
                detail = "当前未处于 AI 讲题模式"
            }
        }
        let step = SkydivePipelineStepResult(callID: callID, toolName: "teaching_action", ok: ok, summary: detail)
        pipelineEngine.recordStepResult(step)
        await activeTransport.sendToolResult(callID: callID, outputJSON: step.toJSONString())
    }

    @discardableResult
    private func performUIInteractionWithSettlement(
        _ command: UIInteractionCommand,
        transport activeTransport: (any RealtimeSessionTransport)?
    ) async -> (ok: Bool, detail: String, meta: [String: Any]) {
        let viewportBounds = buildSynthesisAnchorContext().viewportBounds

        // 统一在只读 120Hz 动画层上给出克制的 Skydive 指针点击波纹或滑动光轨反馈
        if committer.stagingOverlayView.window != nil {
            switch command.op {
            case .tap, .doubleTap:
                if let pt = command.point?.toPoint(in: viewportBounds) {
                    committer.stagingOverlayView.showTapFeedback(at: pt, doubleTap: command.op == .doubleTap)
                }
            case .scroll, .swipe, .drag:
                let center = CGPoint(x: viewportBounds.midX, y: viewportBounds.midY)
                let startPt: CGPoint
                let endPt: CGPoint
                if let s = command.point?.toPoint(in: viewportBounds),
                   let e = command.endPoint?.toPoint(in: viewportBounds) {
                    startPt = s
                    endPt = e
                } else {
                    switch command.direction {
                    case "up":
                        startPt = CGPoint(x: center.x, y: viewportBounds.height * 0.34)
                        endPt = CGPoint(x: center.x, y: viewportBounds.height * 0.66)
                    case "left":
                        startPt = CGPoint(x: viewportBounds.width * 0.34, y: center.y)
                        endPt = CGPoint(x: viewportBounds.width * 0.66, y: center.y)
                    case "right":
                        startPt = CGPoint(x: viewportBounds.width * 0.66, y: center.y)
                        endPt = CGPoint(x: viewportBounds.width * 0.34, y: center.y)
                    default:
                        startPt = CGPoint(x: center.x, y: viewportBounds.height * 0.66)
                        endPt = CGPoint(x: center.x, y: viewportBounds.height * 0.34)
                    }
                }
                committer.stagingOverlayView.showSwipeFeedback(from: startPt, to: endPt)
            default:
                break
            }
        }

        // 记录导航前的页面/视口快照，供 HTML 异步切页与滚动稳定检测对照
        var htmlBeforeSceneKey: String?
        var htmlBeforeGeoSig: String?
        if case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
            htmlBeforeSceneKey = delegate.activeHTMLSceneKey
            htmlBeforeGeoSig = controller.viewportGeometrySignature
        }

        var ok = false
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, let toolSwitch, _):
            if command.op == .switchTool, let toolName = command.tool, let toolSwitch {
                ok = toolSwitch(toolName)
                detail = ok ? "已切换工具" : "未识别的工具"
            } else if command.op == .clearAnnotations,
                      let session = sessionBox.value,
                      let pageStack = session.canvas as? PageStackController {
                let res = await pageStack.eraseLiveVoiceInk(EraseInkCommand(scope: .all), lastAIStrokeCount: 0, session: session)
                ok = res.ok
                detail = res.detail
            } else if let session = sessionBox.value, let pageStack = session.canvas as? PageStackController {
                let res = pageStack.performLiveVoiceUIAction(command, session: session)
                ok = res.ok
                detail = res.detail
                if committer.stagingOverlayView.window != nil {
                    if let s = res.feedbackStart, let e = res.feedbackEnd {
                        committer.stagingOverlayView.showSwipeFeedback(from: s, to: e)
                    } else if let pt = res.feedbackStart, command.point == nil {
                        committer.stagingOverlayView.showTapFeedback(at: pt, doubleTap: command.op == .doubleTap)
                    }
                }
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if command.op == .turnPage && command.createNewPage {
                ok = false
                detail = "HTML 互动课件暂不支持新建空白纸页"
            } else if let controller = controllerBox.value,
                      let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                let res = await delegate.performHTMLUIAction(command)
                ok = res.ok
                detail = res.detail
            } else {
                detail = "HTML 画布不可用"
            }

        case .harness:
            let jsonResult = await harnessBridge.performUIAction(command)
            ok = !jsonResult.contains(#""ok":false"#)
            detail = RealtimeCanvasAction.uiAction(command).summary

        case .none:
            detail = "未绑定任何可操作视图"
        }

        var htmlSceneChangedByTap = false
        if ok,
           [.tap, .doubleTap].contains(command.op),
           case .html(let controllerBox) = surface,
           let controller = controllerBox.value,
           let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
            if delegate.activeHTMLSceneKey != htmlBeforeSceneKey
                || Self.isHTMLPageTurnTap(target: command.target, detail: detail) {
                htmlSceneChangedByTap = true
            }
        }
        let isPageTurnOperation = (command.op == .turnPage) || htmlSceneChangedByTap
        if isPageTurnOperation {
            turnHasExecutedNavigation = true
        }
        var meta: [String: Any] = [:]
        if ok {
            committedActionCount += 1
            showTransientActionHint(detail.isEmpty ? RealtimeCanvasAction.uiAction(command).summary : detail, duration: 1.8)

            let isViewportOrPageChange = [.turnPage, .scroll, .swipe, .zoom].contains(command.op) || htmlSceneChangedByTap
            if isViewportOrPageChange {
                meta = await settleAfterNavigationAction(
                    command: command,
                    isPageSwitchOverride: isPageTurnOperation,
                    htmlBeforeSceneKey: htmlBeforeSceneKey,
                    htmlBeforeGeoSig: htmlBeforeGeoSig,
                    transport: activeTransport
                )
            } else {
                // 非导航点击/调滑块后，失效旧截图缓存并异步预热下一帧
                fusionCoordinator.invalidateCachedFrame()
                if case .html(let controllerBox) = surface,
                   let controller = controllerBox.value {
                    await controller.refreshInteractiveContextForLiveVoice()
                    // 若坐标点击在刷新后实际触发了 HTML 切页，同步补齐导航标记与新页布局重置，避免后续重复翻页
                    if let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller),
                       let beforeScene = htmlBeforeSceneKey,
                       delegate.activeHTMLSceneKey != beforeScene {
                        turnHasExecutedNavigation = true
                        navigatedDuringCurrentTurn = true
                        beginTurnLayoutTracking(utterance: turnUserUtterance, activeLaserBox: nil)
                        meta["scene"] = delegate.activeHTMLSceneKey
                    }
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard let self, self.isActive else { return }
                    self.fusionCoordinator.warmVisualFrameInBackground()
                }
            }
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        return (ok, detail, meta)
    }

    private static func isHTMLPageTurnTap(target: String?, detail: String) -> Bool {
        let lowerTarget = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let markers = [
            "下一页", "下页", "下一张", "上一页", "上页", "上一张", "前一页", "翻页",
            "next", "prev", "previous", "next page", "prev page", "next slide", "prev slide"
        ]
        if !lowerTarget.isEmpty && markers.contains(where: { lowerTarget.contains($0) }) {
            return true
        }
        let detailMarkers = ["已翻", "已切至", "已跳转至", "下一页", "上一页", "第 "]
        return !lowerDetail.isEmpty && detailMarkers.contains(where: { lowerDetail.contains($0) })
    }

    /// 导航/翻页/新建页/滚动/缩放后的页面稳定与新页上下文刷新屏障：
    /// 1. 等待纸张/HTML 视口与目标页布局稳定、预加载新页 ink 与 DOM/PDF 语义锚点；
    /// 2. 彻底作废基于旧页面算出的视觉排版导演决策、旧页激光红圈、旧页图形记忆与旧页便签绑定；
    /// 3. 以新页面 `sceneKey` 重置 `turnLayoutCoordinator` 并锁定新页目标，确保紧随其后的绘图/书写 100% 落在新页干净区域。
    private func settleAfterNavigationAction(
        command: UIInteractionCommand,
        isPageSwitchOverride: Bool = false,
        htmlBeforeSceneKey: String?,
        htmlBeforeGeoSig: String?,
        transport activeTransport: (any RealtimeSessionTransport)?
    ) async -> [String: Any] {
        var meta: [String: Any] = [:]
        let isPageSwitch = isPageSwitchOverride || (command.op == .turnPage)
        if isPageSwitch {
            turnHasExecutedNavigation = true
        }
        navigatedDuringCurrentTurn = true

        // 1) 作废旧页面视觉排版导演任务与旧页便签/激光/图形状态
        cancelActiveLayoutDirectorTask()
        activeTurnLayoutDirective = nil
        hasResolvedTurnLayoutDirective = true
        dualAITurnRouter.beginTurn()
        constructedThisTurn.removeAll()
        captionedThisTurn.removeAll()
        fusionCoordinator.clearAnchor()
        fusionCoordinator.invalidateCachedFrame()

        // 2) 按画布类型完成物理翻页/渲染稳定与新页上下文同步
        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value,
               let pageStack = session.canvas as? PageStackController {
                pageStack.view.layoutIfNeeded()
                let currentIdx = session.currentPage
                if session.document.pages.indices.contains(currentIdx) {
                    let page = session.document.pages[currentIdx]
                    pinnedTargetPaperPageID = isPageSwitch ? page.id : nil
                    if session.document.loadedInk(page.id) == nil {
                        _ = await session.document.ink(page.id)
                    }
                    if case .pdf = page.background,
                       let sig = resolvePaperGeometrySignature(for: session),
                       sig != pdfLandmarks?.signature {
                        let lines = await pageStack.visiblePDFTextLines()
                        if sig == resolvePaperGeometrySignature(for: session) {
                            pdfLandmarks = (sig, lines)
                        }
                    }
                    await refreshPaperBlanksIfNeeded(session)
                    meta["page"] = currentIdx + 1
                    meta["total_pages"] = session.document.pages.count
                    meta["page_id"] = page.id.uuidString
                    meta["scene"] = "page:\(currentIdx + 1)"
                }
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value,
               let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                // 等待 WebView 切页/平滑滚动完成并让 `activeHTMLSceneKey` 与 `viewportGeometrySignature` 落停
                var sawChange = false
                var stableSamples = 0
                var lastScene = delegate.activeHTMLSceneKey
                var lastSig = controller.viewportGeometrySignature
                var didProbeRefresh = false

                for step in 0..<18 {
                    if Task.isCancelled { break }
                    let curScene = delegate.activeHTMLSceneKey
                    let curSig = controller.viewportGeometrySignature
                    if curScene != htmlBeforeSceneKey || curSig != htmlBeforeGeoSig {
                        sawChange = true
                    }
                    if sawChange {
                        if curScene == lastScene && curSig == lastSig {
                            stableSamples += 1
                            if stableSamples >= 2 { break }
                        } else {
                            stableSamples = 0
                        }
                    } else if step == 4 && !didProbeRefresh {
                        didProbeRefresh = true
                        _ = await controller.refreshInteractiveContextForLiveVoice()
                        let probedScene = delegate.activeHTMLSceneKey
                        let probedSig = controller.viewportGeometrySignature
                        if probedScene != htmlBeforeSceneKey || probedSig != htmlBeforeGeoSig {
                            sawChange = true
                            lastScene = probedScene
                            lastSig = probedSig
                            stableSamples = 1
                            continue
                        }
                    } else if step >= 8 {
                        // 某些纯 DOM 单页或测试桩在同步返回时即已完成切页，避免无谓拖延
                        break
                    }
                    lastScene = curScene
                    lastSig = curSig
                    try? await Task.sleep(for: .milliseconds(35))
                }
                // 稳定后强制刷新新页面的 DOM 锚点、正文占用框与空白区候选
                _ = await controller.refreshInteractiveContextForLiveVoice()
                meta["scene"] = delegate.activeHTMLSceneKey
            }

        case .harness, .none:
            break
        }

        // 3) 以新页面 `sceneKey` 重置本轮布局追踪器与纸面几何签名，确保紧随其后的连续绘图/书写基于新页有序防重叠
        beginTurnLayoutTracking(utterance: turnUserUtterance, activeLaserBox: nil)

        // 4) 原生全双工通道（Gemini Live / OpenAI Realtime）翻页稳定后立刻推送新页画面帧，便于模型多轮工具衔接
        if let activeTransport, activeTransport.consumesRawAudioStream, isActive {
            _ = await pushVisualFrame(to: activeTransport, force: true)
        } else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        }
        return meta
    }

    private static func encodeUIActionResult(ok: Bool, summary: String, extra: [String: Any]) -> String {
        var dict: [String: Any] = [
            "ok": ok,
            "strokes": 0,
            "summary": summary
        ]
        for (k, v) in extra {
            dict[k] = v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return encodeCommitResult(strokes: 0, summary: summary, ok: ok)
        }
        return json
    }

    private func visiblePolygons() -> [LiveVoicePolygon] {
        let polygons: [LiveVoicePolygon]
        switch surface {
        case .paper(let box, _, _, _):
            guard let stack = box.value?.canvas as? PageStackController else { return [] }
            polygons = stack.visibleLivePolygons { committer.stagedStrokes(page: $0) }
        case .html(let box):
            guard let controller = box.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else { return [] }
            polygons = delegate.visibleLivePolygons(staged: committer.stagedStrokes(scene: delegate.activeHTMLSceneKey))
        case .none, .harness: return []
        }
        return Array(polygons.sorted { $0.date > $1.date }.prefix(6))
    }

    func visiblePlots() -> [LiveVoicePlot] {
        var plots: [LiveVoicePlot]
        switch surface {
        case .paper(let box, _, _, _):
            guard let stack = box.value?.canvas as? PageStackController else { return [] }
            plots = stack.visibleLivePlots { committer.stagedStrokes(page: $0) }
        case .html(let box):
            guard let controller = box.value,
                  let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else { return [] }
            plots = delegate.visibleLivePlots(staged: committer.stagedStrokes(scene: delegate.activeHTMLSceneKey))
        case .none, .harness: return []
        }
        for i in plots.indices { plots[i].info = committer.plotInk.description(for: plots[i].id) }
        return Array(LiveVoicePlot.readingOrder(plots).prefix(12))
    }

    func canvasGeometryJSON(in viewport: CGRect) -> String? {
        guard viewport.width > 1, viewport.height > 1 else { return nil }
        var info: [String: Any] = ["viewport_size": [Int(viewport.width.rounded()), Int(viewport.height.rounded())]]
        if case .paper(let box, _, _, _) = surface, let stack = box.value?.canvas as? PageStackController {
            info["visible_pages"] = stack.liveVoiceVisiblePages.map { item -> [String: Any] in
                ["page": item.index + 1, "bbox_1000": SpatialLayoutSceneSummary.bbox1000(for: item.frame, in: viewport)]
            }
        }
        let plots = visiblePlots()
        if !plots.isEmpty { info["visible_plots"] = plots.map { $0.promptEntry(in: viewport) } }
        let figures = visiblePolygons()
        if !figures.isEmpty { info["visible_polygons"] = figures.map { $0.promptEntry(in: viewport) } }
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: .sortedKeys) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func placePlotCaptions(
        for action: RealtimeCanvasAction, utterance: String
    ) -> (ok: Bool, count: Int, detail: String)? {
        let intent = PlotCaptionIntent(utterance)
        let command: WriteInkCommand
        switch action {
        case .writeInk(let write):
            guard write.targetPlotID != nil || (intent.isCaption && !write.exactPlacement) else { return nil }
            command = write
        case .toolboxAction(let box) where box.op == .addTextBox:
            guard intent.isCaption, !intent.explicitTextBox, let text = box.text else { return nil }
            command = WriteInkCommand(text: text, anchor: box.bounds?.center ?? box.point,
                                      colorHex: box.colorHex, fontSizePt: max(24, box.fontSizePt ?? 26))
        case .eraseInk, .toolboxAction, .uiAction:
            guard intent.protectDrawing else { return nil }
            if case .toolboxAction(let tool) = action, tool.op != .lassoDelete { return nil }
            if case .uiAction(let ui) = action, ui.op != .undo { return nil }
            guard !visiblePlots().isEmpty else { return nil }
            return (false, 0, "已保留原图和坐标轴。请按图像 ID 直接改写图注，无需擦除")
        default: return nil
        }
        let plots = visiblePlots()
        guard !plots.isEmpty else {
            return command.targetPlotID == nil ? nil : (false, 0, "当前画面找不到目标坐标系，请刷新图像位置")
        }
        let context = buildSynthesisAnchorContext()
        guard let captions = LiveVoicePlot.captions(for: command, utterance: utterance, intent: intent,
                plots: plots, viewport: context.viewportBounds, placed: captionedThisTurn) else {
            return (false, 0, "图像或解析式无法一一对应，请按 visible_plots 的实际 ID 分别标注")
        }
        guard !captions.isEmpty else { return (true, 0, "本轮已写好对应图注") }

        // 每页一次合并，避免一份公式横跨两页，也便于整组撤销。
        var batches: [Int: (ink: [SynthesizedStroke], ranges: [String: Range<Int>])] = [:]
        for caption in captions {
            var write = command
            write.text = caption.text
            let target = caption.plot
            var clip = target.clip
            for other in plots where other.id != target.id && other.pageIndex == target.pageIndex
                && other.bounds.minX < target.bounds.maxX && other.bounds.maxX > target.bounds.minX {
                if caption.above && other.bounds.maxY <= target.bounds.minY {
                    clip = clip.intersection(CGRect(x: clip.minX, y: other.bounds.maxY, width: clip.width,
                                                    height: clip.maxY - other.bounds.maxY))
                } else if !caption.above && other.bounds.minY >= target.bounds.maxY {
                    clip.size.height = min(clip.height, other.bounds.minY - clip.minY)
                }
            }
            let strokes = StrokeSynthesizer.synthesizePlotCaption(write, plot: target.bounds, clip: clip,
                above: caption.above, defaultColor: context.defaultColorHex)
            guard !strokes.isEmpty else {
                return (false, 0, "图注位置空间不足，请缩小画面或留出空白，原图已保留")
            }
            let page = target.pageIndex ?? -1
            let start = batches[page]?.ink.count ?? 0
            batches[page, default: ([], [:])].ink.append(contentsOf: strokes)
            batches[page]?.ranges[caption.key] = start..<(start + strokes.count)
        }
        var count = 0
        for (page, batch) in batches {
            switch surface {
            case .paper(let box, _, _, _):
                guard let session = box.value, page >= 0,
                      committer.stageAndCommitToPaper(synthesized: batch.ink, session: session,
                            actionName: "AI 图注", targetPageIndex: page, captions: batch.ranges)
                else { return (false, count, "图注超出当前纸面或页面不可写") }
            case .html(let box):
                guard let controller = box.value else { return (false, count, "课件已关闭") }
                committer.stageAndCommitToHTML(synthesized: batch.ink, controller: controller,
                    fallbackSceneKey: controller.currentSceneKey, actionName: "AI 图注", captions: batch.ranges)
            case .none, .harness: return (false, count, "当前没有可写画布")
            }
            count += batch.ink.count
            captionedThisTurn.formUnion(batch.ranges.keys)
            fusionCoordinator.invalidateCachedFrame()
        }
        lastCommittedAIStrokeCountByScene[currentSceneKeyForInkHistory()] = count
        return (true, count, "已对齐 \(captions.count) 个图注")
    }

    /// 返回 nil 代表普通绘图。明确要求作圆而目标不存在时返回失败，不在空白处生成无关的圆。
    func constructPolygonCircle(
        for action: RealtimeCanvasAction, utterance: String
    ) -> (ok: Bool, count: Int, detail: String)? {
        let requested = PolygonCircleConstruction.requested(in: utterance)
        let command: DrawShapeCommand
        switch action {
        case .drawShape(let shape) where shape.kind == .circle || shape.kind == .ellipse:
            command = shape
        case .drawAxesPlot(let plot) where !requested.isEmpty && plot.conics.contains(where: { $0.kind == .circle }):
            command = DrawShapeCommand(kind: .circle, colorHex: plot.conics.first?.colorHex, lineWidth: plot.lineWidth)
        case .drawPolyline(let line) where !requested.isEmpty && line.points.count >= 8:
            command = DrawShapeCommand(kind: .circle, colorHex: line.colorHex, lineWidth: line.lineWidth)
        default: return nil
        }
        guard command.construction != nil || !requested.isEmpty else { return nil }
        let figures = visiblePolygons()
        let target: LiveVoicePolygon?
        if let id = command.targetFigureID, !id.isEmpty, id != "latest" {
            target = figures.first { $0.id == id }
        } else if let laser = fusionCoordinator.latestLaserAnchor, laser.isFresh {
            let box = laser.laserBoxInViewport.insetBy(dx: -12, dy: -12)
            // 激光笔用来指明目标。若之后才画出新图，先前用于选空白区的旧指针不能遮蔽新图。
            target = figures.first { $0.date > laser.capturedAt || $0.bounds.intersects(box) }
        } else {
            target = figures.first
        }
        guard let target else { return (false, 0, "当前区域未找到原多边形，请把原图移入视野或用激光笔指向它") }
        let kinds = requested.isEmpty ? command.construction.map { [$0] } ?? [] : requested
        let scale = max(0.001, hypot(target.toViewport.a, target.toViewport.b))
        var strokes: [SynthesizedStroke] = []
        var completed: [String] = []
        var issues: [String] = []
        for kind in kinds {
            let key = target.id + "-" + kind.rawValue
            if constructedThisTurn.contains(key) { continue }
            // 在便签内部用正文局部点直接叠加；主画布沿用已投影的 UIKit 点。
            let local = target.isOnNote
            guard let circle = kind.resolve(vertices: local ? target.vertices : target.screenVertices) else {
                issues.append("这个多边形没有满足全部条件的\(kind.title)")
                continue
            }
            if case .note(_, let width) = target.surface,
               circle.bounds.minX < 0 || circle.bounds.minY < 0 || circle.bounds.maxX > width {
                issues.append("原图靠近便签边缘，\(kind.title)超出便签，请先缩小原图")
                continue
            }
            strokes += StrokeSynthesizer.synthesizeConstructionCircle(
                circle, colorHex: command.colorHex ?? "#1E4FB8",
                lineWidth: CGFloat(command.lineWidth) / (local ? scale : 1), dashed: command.dashed
            )
            completed.append(key)
        }
        guard !strokes.isEmpty else {
            return issues.isEmpty ? (true, 0, "本轮已经在原图上作圆") : (false, 0, issues.joined(separator: "，"))
        }
        let success: Bool
        switch (target.surface, surface) {
        case (.paper(let index), .paper(let box, _, _, _)):
            guard let session = box.value else { return (false, 0, "纸面已关闭") }
            success = committer.stageAndCommitToPaper(synthesized: strokes, session: session,
                                                       actionName: "AI 原图作圆", targetPageIndex: index)
        case (.html, .html(let box)):
            guard let controller = box.value else { return (false, 0, "课件已关闭") }
            committer.stageAndCommitToHTML(synthesized: strokes, controller: controller,
                                           fallbackSceneKey: controller.currentSceneKey, actionName: "AI 原图作圆")
            success = true
        case (.note(let id, _), _):
            let ink = ConflictFreeInkCommitter.convertToPKStrokes(strokes, pointTransform: { $0 }, widthScale: 1)
            switch surface {
            case .paper(let box, _, _, _):
                success = box.value?.appendStrokesToStickyNote(ink, stickyNoteID: id, coordinateSpace: .localBody,
                                                              autoExpandHeight: true, actionName: "AI 便签原图作圆") == true
            case .html(let box):
                success = box.value?.appendStrokesToStickyNote(ink, stickyNoteID: id, coordinateSpace: .localBody,
                                                              autoExpandHeight: true, actionName: "AI 便签原图作圆") == true
            default: success = false
            }
            if success {
                dualAITurnRouter.bindActiveTurnStickyNote(id: id.uuidString)
                schedulePostStickyNoteFrameRefresh()
            }
        default: success = false
        }
        guard success else { return (false, 0, "圆超出原纸面或图层不可写，未移动原图") }
        constructedThisTurn.formUnion(completed)
        fusionCoordinator.invalidateCachedFrame()
        if !target.isOnNote {
            lastCommittedAIStrokeCountByScene[currentSceneKeyForInkHistory()] = strokes.count
        }
        let detail = issues.isEmpty ? "已在原图上作圆" : "已画出可作的圆，" + issues.joined(separator: "，")
        return (issues.isEmpty, strokes.count, detail)
    }

    /// 一屏两页时，先按当前工具的真实目标选纸，再计算该页的软边距和物理裁切边。
    private func paperPlacementTarget(
        action: RealtimeCanvasAction?, directive: SpatialLayoutDirective?, landmarks: [RealtimePageLandmark], viewport: CGRect
    ) -> CGPoint? {
        func center(_ rect: CGRect?) -> CGPoint? { rect.map { CGPoint(x: $0.midX, y: $0.midY) } }
        var raw: CGPoint?
        var targetID: String?
        var targetText: String?
        var preferText = false
        switch action {
        case .drawShape(let c):
            targetID = c.targetLandmarkID
            targetText = c.targetText
            raw = c.center?.toPoint(in: viewport) ?? center(PageLandmarkResolver.estimateRawShapeRect(c, in: viewport))
        case .drawPolyline(let c):
            targetID = c.targetLandmarkID
            targetText = c.targetText
            raw = center(PageLandmarkResolver.estimateRawPolylineRect(c, in: viewport))
        case .drawAxesPlot(let c):
            if c.hasExplicitBounds { raw = c.bounds.center.toPoint(in: viewport) }
        case .writeInk(let c):
            if let id = c.targetBlankID,
               let slot = currentVisibleBlankSlots(in: viewport).first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
                return center(slot.rect(in: viewport))
            }
            preferText = true
            targetID = c.targetLandmarkID
            targetText = c.targetText
            raw = c.anchor?.toPoint(in: viewport)
        case .stickyNote(let c): raw = c.anchor?.toPoint(in: viewport)
        default: break
        }
        let id = targetID ?? directive?.overlayTargetLandmarkID
        if id != nil || targetText != nil,
           let match = PageLandmarkResolver.matchTargetLandmark(
            targetLandmarkID: id, targetText: targetText, utterance: turnUserUtterance,
            proposedRectInViewport: raw.map { CGRect(origin: $0, size: .zero) },
            viewportBounds: viewport, landmarks: landmarks
           ) {
            return center(match.landmark.rect(in: viewport))
        }
        if action?.requestsExactPlacement == true { return raw }
        if let overlay = directive?.overlayRect(in: viewport) { return center(overlay) }
        if let laser = fusionCoordinator.latestLaserAnchor, laser.isFresh { return center(laser.laserBoxInViewport) }
        if LaserWriteZoneResolver.hasFigureSupplementVoiceIntent(turnUserUtterance),
           let figure = frozenPreviousPaperFigureForTurn { return center(figure.boundsInViewport) }
        let zone = preferText ? directive?.writeRegion(in: viewport) : directive?.plotRegion(in: viewport)
        return center(zone ?? directive?.stickyNoteRect(in: viewport) ?? directive?.writeRegion(in: viewport)) ?? raw
    }

    func buildSynthesisAnchorContext(
        layoutDirective: SpatialLayoutDirective? = nil, action: RealtimeCanvasAction? = nil
    ) -> StrokeSynthesisAnchorContext {
        let viewportBounds: CGRect
        let colorHex: String
        let lineWidth: CGFloat

        var occupiedRects: [CGRect] = []
        var preferredBlanks: [CGRect] = []
        var pageLandmarks: [RealtimePageLandmark] = []
        var safeBounds: CGRect?
        var canvasClipBounds: CGRect?

        switch surface {
        case .paper(let sessionBox, let styleProvider, _, _):
            let session = sessionBox.value
            viewportBounds = session?.canvas?.canvasViewportBounds
                ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
            let style = styleProvider()
            colorHex = style.color.hexString
            lineWidth = max(1.8, min(6.0, CGFloat(style.lineWidth)))
            if let session {
                committer.stagingOverlayView.viewportSource = (session.canvas as? PageStackController)?.viewIfLoaded
                pageLandmarks = resolvePaperPageLandmarks(for: session, viewportBounds: viewportBounds)
                let target = paperPlacementTarget(action: action, directive: layoutDirective, landmarks: pageLandmarks, viewport: viewportBounds)
                canvasClipBounds = resolveVisiblePaperClipBounds(for: session, fallbackViewport: viewportBounds, target: target)
                safeBounds = resolveVisiblePaperSafeBounds(for: session, fallbackViewport: viewportBounds, clip: canvasClipBounds)
                occupiedRects = pageLandmarks.map { $0.rect(in: viewportBounds) } + session.visibleStickyNotesInViewport()
                    .filter { !$0.isPeeled }
                    .map(\.viewportRect)
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value {
                if let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                    viewportBounds = delegate.htmlViewportBounds
                    occupiedRects = delegate.occupiedHTMLViewportRects
                    preferredBlanks = delegate.preferredHTMLBlankViewportZones
                } else {
                    viewportBounds = controller.hostViewController?.view.bounds
                        ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
                }
                pageLandmarks = controller.currentPageLandmarks
                let style = controller.writingStyle
                colorHex = style.color.hexString
                lineWidth = max(1.8, min(6.0, CGFloat(style.lineWidth)))
            } else {
                viewportBounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
                colorHex = "#1E4FB8"
                lineWidth = 2.4
            }
            // HTML 课件的新建板书/坐标系软边界钳制在安全可视区（避开顶部工具栏与底部 y > 0.84 导航按钮带）；
            // 而 canvasClipBounds 保持 nil（使用全视口内缩 10pt），确保圈出屏幕下部已有公式时绝不会被 y <= 0.84 软边界顶偏！
            safeBounds = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewportBounds)

        case .harness, .none:
            viewportBounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
            colorHex = "#1E4FB8"
            lineWidth = 2.4
        }

        let freshAnchor = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
            ? fusionCoordinator.latestLaserAnchor
            : nil
        let sceneKey = currentSceneKeyForInkHistory()
        let recentFigure = resolvedPreviousTurnFigure(for: sceneKey, viewportBounds: viewportBounds)
        let isSupplement = LaserWriteZoneResolver.shouldSupplementRecentFigure(
            utterance: turnUserUtterance,
            recentFigureBounds: recentFigure?.boundsInViewport,
            activeLaserBox: freshAnchor?.laserBoxInViewport
        )
        let isAxesSupplement = isSupplement && LaserWriteZoneResolver.isAxesSupplementVoiceIntent(turnUserUtterance)

        // 若当前轮为对上一 AI 图形的原位补全（如「坐标轴呢」「补上坐标轴」「加渐近线」「标焦点」），
        // 必须将该图形的笔迹从 avoidRects 中豁免，彻底杜绝把坐标轴从双曲线上强行推飞 300px！
        let rawAIRects = currentRecentAIRectsInViewport(for: sceneKey, viewportBounds: viewportBounds)
        let filteredAIRects: [CGRect]
        if isSupplement, let fig = recentFigure {
            let exemptZone = fig.boundsInViewport.insetBy(dx: -24, dy: -24)
            filteredAIRects = rawAIRects.filter { rect in
                !exemptZone.intersects(rect) && !fig.constituentRects.contains(rect)
            }
        } else {
            filteredAIRects = rawAIRects
        }
        let combinedAvoidRects = filteredAIRects + occupiedRects
        let allowOverlay = LaserWriteZoneResolver.hasExplicitOverlayVoiceIntent(turnUserUtterance)

        let activeBlankSlots = currentVisibleBlankSlots(in: viewportBounds)
        let isCorrectionTurn = SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(turnUserUtterance)

        return StrokeSynthesisAnchorContext(
            viewportBounds: viewportBounds,
            laserBoxInViewport: freshAnchor?.laserBoxInViewport,
            suggestedWriteZoneInViewport: freshAnchor?.suggestedWriteZoneInViewport,
            defaultColorHex: colorHex,
            defaultLineWidth: lineWidth,
            avoidRects: combinedAvoidRects,
            preferredBlankZones: preferredBlanks,
            laserPreferredAnchorMode: freshAnchor?.recommendedAnchorMode,
            safeContentBounds: safeBounds,
            allowOverlayOnExistingContent: allowOverlay,
            recentAIFigureBounds: recentFigure?.boundsInViewport,
            recentAIFigureConstituentRects: recentFigure?.constituentRects ?? [],
            isSupplementingRecentFigure: isSupplement,
            isAxesSupplementIntent: isAxesSupplement,
            pageLandmarks: pageLandmarks,
            canvasClipBounds: canvasClipBounds,
            layoutDirective: layoutDirective,
            blankSlots: activeBlankSlots,
            isCorrectionOrMoveTurn: isCorrectionTurn
        )
    }

    /// 纸张/PDF 场景优先将当前页真实 `pageCanvas` 映射到 `pageStack.view` 并与视口求交后再算安全边距，
    /// 彻底避免横屏居中 A4 纸张下 Skydive 动画在纸外桌面上可见、提交到 `pageCanvas(clipsToBounds=true)` 瞬间被裁消失。
    private func resolveVisiblePaperSafeBounds(for session: EditorSession?, fallbackViewport viewport: CGRect, clip: CGRect? = nil) -> CGRect {
        let baseRect = clip ?? resolveVisiblePaperClipBounds(for: session, fallbackViewport: viewport) ?? viewport
        var safe = StrokeSynthesisAnchorContext.defaultSafeBounds(in: baseRect)
        let chromeTop = max(0, session?.topFloatingChromeInset ?? 0)
        if chromeTop > 0 {
            let minSafeY = max(safe.minY, chromeTop + 16)
            if minSafeY < safe.maxY - 60 {
                safe = CGRect(
                    x: safe.minX,
                    y: minSafeY,
                    width: safe.width,
                    height: safe.maxY - minSafeY
                )
            }
        }
        return safe
    }

    private func beginTurnLayoutTracking(utterance: String, activeLaserBox: CGRect?) {
        let sceneKey = currentSceneKeyForInkHistory()
        if case .paper(let sessionBox, _, _, _) = surface,
           let session = sessionBox.value {
            frozenPreviousPaperFigureForTurn = projectedPaperFigureInViewport(
                for: session,
                sceneKey: sceneKey
            )
            let sig = resolvePaperGeometrySignature(for: session)
            if let prevSig = lastPaperTurnGeometrySignature, prevSig != sig {
                // 用户在两轮之间滚动或缩放了纸张/白板：清空旧视口系游标与图形缓存，改用页内坐标实时反投影
                turnLayoutCoordinator.resetAll()
            }
            lastPaperTurnGeometrySignature = sig
        } else {
            frozenPreviousPaperFigureForTurn = nil
        }
        turnLayoutCoordinator.beginTurn(
            utterance: utterance,
            sceneKey: sceneKey,
            activeLaserBox: activeLaserBox
        )
    }

    private func currentRecentAIRectsInViewport(for sceneKey: String, viewportBounds: CGRect) -> [CGRect] {
        guard case .paper(let sessionBox, _, _, _) = surface,
              let session = sessionBox.value,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return recentAIWriteRectsByScene[sceneKey] ?? []
        }
        return pageStack.liveVoiceVisiblePages.flatMap { item -> [CGRect] in
            guard session.document.pages.indices.contains(item.index) else { return [] }
            let id = session.document.pages[item.index].id
            return (recentPaperAIWritePageRects[id] ?? []).compactMap { pageRect in
                guard let rect = pageStack.convertPageRectToViewport(pageRect, pageIndex: item.index),
                      rect.intersects(viewportBounds) else { return nil }
                return rect
            }
        }
    }

    private func projectedPaperFigureInViewport(
        for session: EditorSession,
        sceneKey: String,
        viewportOverride: CGRect? = nil
    ) -> RecentAIFigureMemory? {
        guard let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return nil
        }
        let vp = viewportOverride ?? pageStack.canvasViewportBounds
        let visible = pageStack.liveVoiceVisiblePages.compactMap { item -> (Int, PaperAIFigurePageMemory, CGRect)? in
            guard session.document.pages.indices.contains(item.index),
                  let stored = recentPaperAIFigureByPage[session.document.pages[item.index].id],
                  let bounds = pageStack.convertPageRectToViewport(stored.pageBounds, pageIndex: item.index),
                  bounds.intersects(vp) else { return nil }
            return (item.index, stored, bounds)
        }
        guard let (pageIndex, stored, vpBounds) = visible.max(by: { $0.1.updatedAt < $1.1.updatedAt }) else { return nil }
        let projectedParts = stored.constituentPageRects.compactMap {
            pageStack.convertPageRectToViewport($0, pageIndex: pageIndex)
        }
        return RecentAIFigureMemory(
            sceneKey: sceneKey,
            boundsInViewport: vpBounds,
            viewportBounds: vp,
            figureKind: stored.figureKind,
            constituentRects: projectedParts.isEmpty ? [vpBounds] : projectedParts,
            updatedAt: stored.updatedAt
        )
    }

    private func resolvedCurrentRecentFigure(for sceneKey: String) -> RecentAIFigureMemory? {
        if case .paper(let sessionBox, _, _, _) = surface,
           let session = sessionBox.value {
            return projectedPaperFigureInViewport(for: session, sceneKey: sceneKey)
        }
        return turnLayoutCoordinator.recentAIFigure(for: sceneKey)
    }

    private func resolvedPreviousTurnFigure(for sceneKey: String, viewportBounds: CGRect) -> RecentAIFigureMemory? {
        if case .paper(let sessionBox, _, _, _) = surface,
           let session = sessionBox.value {
            guard let frozen = frozenPreviousPaperFigureForTurn else { return nil }
            // 若本轮内视口未再变化则直接用本轮起始冻结快照；若刚刚发生了缩放/滚动则按最新视口重投影同一图形
            if let live = projectedPaperFigureInViewport(
                for: session,
                sceneKey: sceneKey,
                viewportOverride: viewportBounds
            ),
               abs(live.updatedAt.timeIntervalSince(frozen.updatedAt)) < 0.001 {
                return live
            }
            return frozen.boundsInViewport.intersects(viewportBounds) ? frozen : nil
        }
        return turnLayoutCoordinator.previousTurnFigure(for: sceneKey)
    }

    private func recordPaperAIWriteGeometryIfNeeded(
        viewportUnionRect: CGRect,
        recentFigure: RecentAIFigureMemory?
    ) {
        guard case .paper(let sessionBox, _, _, _) = surface,
              let session = sessionBox.value,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return
        }
        let hitCenter = CGPoint(x: viewportUnionRect.midX, y: viewportUnionRect.midY)
        guard let pageIndex = pageStack.liveVoiceTargetPageIndex(
            forViewportPoint: hitCenter,
            fallbackPageIndex: session.currentPage
        ),
              session.document.pages.indices.contains(pageIndex),
              let pageRect = pageStack.convertViewportRectToPage(viewportUnionRect, pageIndex: pageIndex) else {
            return
        }
        let pageID = session.document.pages[pageIndex].id
        var list = recentPaperAIWritePageRects[pageID] ?? []
        list.append(pageRect)
        if list.count > 12 {
            list.removeFirst(list.count - 12)
        }
        recentPaperAIWritePageRects[pageID] = list

        if let recentFigure,
           let figPageBounds = pageStack.convertViewportRectToPage(recentFigure.boundsInViewport, pageIndex: pageIndex) {
            let partPageRects = recentFigure.constituentRects.compactMap {
                pageStack.convertViewportRectToPage($0, pageIndex: pageIndex)
            }
            recentPaperAIFigureByPage[pageID] = PaperAIFigurePageMemory(
                pageID: pageID,
                pageBounds: figPageBounds,
                constituentPageRects: partPageRects.isEmpty ? [figPageBounds] : partPageRects,
                figureKind: recentFigure.figureKind,
                updatedAt: recentFigure.updatedAt
            )
        }
        lastPaperTurnGeometrySignature = resolvePaperGeometrySignature(for: session)
    }

    private func updatePaperAIWriteRectsAfterLassoIfNeeded(
        op: ToolboxActionCommand.Operation,
        selectionViewportRect: CGRect,
        command: ToolboxActionCommand,
        viewportBounds: CGRect
    ) {
        guard case .paper(let sessionBox, _, _, _) = surface,
              let session = sessionBox.value,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return
        }
        let mid = CGPoint(x: selectionViewportRect.midX, y: selectionViewportRect.midY)
        guard let pageIndex = pageStack.liveVoiceTargetPageIndex(
            forViewportPoint: mid,
            fallbackPageIndex: session.currentPage
        ),
              session.document.pages.indices.contains(pageIndex),
              let selPageRect = pageStack.convertViewportRectToPage(selectionViewportRect, pageIndex: pageIndex) else {
            return
        }
        let pageID = session.document.pages[pageIndex].id
        var rects = recentPaperAIWritePageRects[pageID] ?? []
        switch op {
        case .lassoDelete:
            rects.removeAll { $0.intersects(selPageRect) }
        case .lassoMove:
            if let endPt = command.endPoint,
               let destPagePt = pageStack.convertViewportPointToPage(endPt.toPoint(in: viewportBounds), pageIndex: pageIndex) {
                let dx = destPagePt.x - selPageRect.midX
                let dy = destPagePt.y - selPageRect.midY
                rects = rects.map { $0.intersects(selPageRect) ? $0.offsetBy(dx: dx, dy: dy) : $0 }
            } else {
                rects.removeAll { $0.intersects(selPageRect) }
            }
        case .lassoRotate:
            if let deg = command.angleDeg {
                let pivotVp = command.point?.toPoint(in: viewportBounds)
                    ?? CGPoint(x: selectionViewportRect.midX, y: selectionViewportRect.midY)
                let pivotPage = pageStack.convertViewportPointToPage(pivotVp, pageIndex: pageIndex)
                    ?? CGPoint(x: selPageRect.midX, y: selPageRect.midY)
                let rot = RealtimeLassoTransformMath.rotationTransform(angleDeg: deg, around: pivotPage)
                rects = rects.map { $0.intersects(selPageRect) ? $0.applying(rot) : $0 }
            }
        case .lassoScale:
            if let factor = command.scaleFactor {
                let pivotVp = command.point?.toPoint(in: viewportBounds)
                    ?? CGPoint(x: selectionViewportRect.midX, y: selectionViewportRect.midY)
                let pivotPage = pageStack.convertViewportPointToPage(pivotVp, pageIndex: pageIndex)
                    ?? CGPoint(x: selPageRect.midX, y: selPageRect.midY)
                let sc = RealtimeLassoTransformMath.scaleTransform(factor: factor, around: pivotPage)
                rects = rects.map { $0.intersects(selPageRect) ? $0.applying(sc) : $0 }
            }
        default:
            break
        }
        recentPaperAIWritePageRects[pageID] = rects
        recentPaperAIFigureByPage.removeValue(forKey: pageID)
        frozenPreviousPaperFigureForTurn = nil
    }

    private func resolveVisiblePaperClipBounds(for session: EditorSession?, fallbackViewport viewport: CGRect, target: CGPoint? = nil) -> CGRect? {
        guard let session, let stack = session.canvas as? PageStackController else { return nil }
        // 若本轮刚刚翻页/新建页并锁定目标页，在连续滚动多页同屏时优先锁定该新页的可见纸面，严禁误落相邻页！
        if let pinnedID = pinnedTargetPaperPageID,
           let pinnedIndex = session.document.index(of: pinnedID),
           let pinnedVisible = stack.liveVoiceVisiblePages.first(where: { $0.index == pinnedIndex }) {
            let clipped = pinnedVisible.frame.intersection(viewport)
            if clipped.width >= 40 && clipped.height >= 40 {
                return clipped
            }
        }
        let point = target ?? CGPoint(x: viewport.midX, y: viewport.midY)
        let candidates = stack.liveVoiceVisiblePages.map { $0.frame.intersection(viewport) }
            .filter { $0.width >= 40 && $0.height >= 40 }
        if let hit = candidates.first(where: { $0.contains(point) }) { return hit }
        if target != nil {
            func distance(_ rect: CGRect) -> CGFloat {
                hypot(max(0, rect.minX - point.x, point.x - rect.maxX), max(0, rect.minY - point.y, point.y - rect.maxY))
            }
            return candidates.min { distance($0) < distance($1) }
        }
        return candidates.max { $0.width * $0.height < $1.width * $1.height }
    }

    private func resolvePaperGeometrySignature(for session: EditorSession?) -> String? {
        guard let session,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return session.map { "page:\($0.currentPage + 1)" }
        }
        let vp = pageStack.view.bounds
        if let pageIndex = pageStack.liveVoiceTargetPageIndex(
            forViewportPoint: CGPoint(x: vp.midX, y: vp.midY),
            fallbackPageIndex: session.currentPage
        ),
           session.document.pages.indices.contains(pageIndex),
           let rect = pageStack.convertPageRectToViewport(
            CGRect(origin: .zero, size: session.document.pages[pageIndex].size),
            pageIndex: pageIndex
           ) {
            let x = Int((rect.minX / 2.0).rounded())
            let y = Int((rect.minY / 2.0).rounded())
            let w = Int((rect.width / 2.0).rounded())
            let h = Int((rect.height / 2.0).rounded())
            return "page:\(pageIndex + 1):\(session.document.pages[pageIndex].id)|\(Int(vp.width))x\(Int(vp.height))|\(x),\(y),\(w),\(h)"
        }
        return "page:\(session.currentPage + 1)|\(Int(vp.width))x\(Int(vp.height))"
    }

    /// 兼容纸张/PDF 页面上的已有文本框与图片块，统一复用 `RealtimePageLandmark` 锚点抽象。
    private func resolvePaperPageLandmarks(
        for session: EditorSession,
        viewportBounds: CGRect
    ) -> [RealtimePageLandmark] {
        guard viewportBounds.width > 10, viewportBounds.height > 10,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else { return [] }
        var landmarks: [RealtimePageLandmark] = []
        for (pageIndex, _) in pageStack.liveVoiceVisiblePages where session.document.pages.indices.contains(pageIndex) {
            let page = session.document.pages[pageIndex]
            for item in page.items {
                guard landmarks.count < 28 else { break }
                let itemRectInPage = CGRect(
                    x: item.center.x - item.size.width * 0.5,
                    y: item.center.y - item.size.height * 0.5,
                    width: item.size.width,
                    height: item.size.height
                )
                guard let mapped = pageStack.convertPageRectToViewport(itemRectInPage, pageIndex: pageIndex) else {
                    continue
                }
                let inViewport = mapped.intersection(viewportBounds)
                guard !inViewport.isNull, inViewport.width >= 8, inViewport.height >= 8 else { continue }
                let norm = RealtimeNormRect.from(rect: inViewport, in: viewportBounds)
                switch item.content {
                case .text(let box):
                    let txt = box.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !txt.isEmpty else { continue }
                    let isMath = ["=", "^", "²", "/", "√", "\\frac"].contains { txt.contains($0) }
                    landmarks.append(RealtimePageLandmark(
                        id: "L\(landmarks.count + 1)",
                        kind: isMath ? .formula : .text,
                        label: String(txt.prefix(80)),
                        bounds: norm
                    ))
                case .image:
                    landmarks.append(RealtimePageLandmark(
                        id: "L\(landmarks.count + 1)",
                        kind: .diagram,
                        label: "页面配图",
                        bounds: norm
                    ))
                default:
                    break
                }
            }
        }
        if let pdfLandmarks, pdfLandmarks.signature == resolvePaperGeometrySignature(for: session) {
            for (text, rect) in pdfLandmarks.lines.prefix(max(0, 28 - landmarks.count)) {
                let kind: RealtimePageLandmark.Kind = text.contains(where: "=√±∠²³".contains) ? .formula : .text
                landmarks.append(RealtimePageLandmark(id: "L\(landmarks.count + 1)", kind: kind, label: text,
                                                     bounds: .from(rect: rect, in: viewportBounds)))
            }
        }
        return landmarks
    }

    private func currentSceneKeyForInkHistory() -> String {
        if let key = fusionCoordinator.currentSceneKeyProvider?(), !key.isEmpty {
            return key
        }
        return "default"
    }

    @discardableResult
    private func pushVisualFrame(to activeTransport: any RealtimeSessionTransport, force: Bool) async -> RealtimeVisualFrame? {
        guard !isSuspendedForTeaching else { return nil }
        if case .harness = surface {
            if let img = await harnessBridge.capturePreviewSnapshot(),
               let jpeg = img.jpegData(compressionQuality: 0.55) {
                let summary = await harnessBridge.currentSlideSummary()
                let meta = summary.map {
                    RealtimeLaserContextMetadata(
                        gestureKind: .point,
                        laserBox: RealtimeNormRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1),
                        suggestedWriteZone: RealtimeNormRect(x: 0.5, y: 0.2, width: 0.45, height: 0.5),
                        pageOrSceneKey: "harness",
                        structuredSnippet: $0
                    )
                }
                let frame = RealtimeVisualFrame(
                    jpegData: jpeg,
                    viewportSize: img.size,
                    laserMetadata: meta,
                    pageOrSceneKey: "harness"
                )
                await activeTransport.sendVisualFrame(frame)
                return frame
            }
            return nil
        }

        // 课件可以原地揭晓答案或重新排版，填空和纠正时让截图与空格清单来自本轮同一次采集。
        let refreshHTMLSlots: Bool
        if case .html = surface {
            refreshHTMLSlots = SkydivePipelineIntentClassifier.isFillBlankIntent(turnUserUtterance)
                || SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(turnUserUtterance)
        } else {
            refreshHTMLSlots = false
        }
        let frame: RealtimeVisualFrame?
        if force || refreshHTMLSlots {
            frame = await fusionCoordinator.captureAndFuseFrame(force: true)
        } else {
            frame = await fusionCoordinator.fastVisualFrameForUtterance()
        }
        if let frame {
            await activeTransport.sendVisualFrame(frame)
        }
        return frame
    }

    // MARK: - 字幕与状态提示节流

    private func showUserTranscript(_ text: String, autoClearAfter seconds: Double?) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard showSubtitles else { return }
        userLiveTranscript = cleaned
        liveSubtitle = cleaned
        userTranscriptClearTask?.cancel()
        guard let seconds else { return }
        userTranscriptClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            if self.userLiveTranscript == cleaned {
                self.userLiveTranscript = ""
            }
        }
    }

    private func showAssistantSubtitle(_ text: String, autoClearAfter seconds: Double?) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard showSubtitles else { return }
        assistantLiveTranscript = cleaned
        liveSubtitle = cleaned
        subtitleClearTask?.cancel()
        guard let seconds else { return }
        subtitleClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            if self.assistantLiveTranscript == cleaned {
                self.assistantLiveTranscript = ""
            }
            if self.liveSubtitle == cleaned {
                self.liveSubtitle = ""
            }
        }
    }

    private static func localizedCoursewareOpTitle(_ op: CoursewareLiveActionCommand.Operation) -> String {
        switch op {
        case .createSlide: return "新建课件页"
        case .editCurrentSlide: return "修改当前页"
        case .steerRunning: return "实时纠偏生成"
        case .nextSlide: return "翻至下一页"
        case .prevSlide: return "翻至上一页"
        case .previewCheck: return "视觉预览验收"
        }
    }

    private func showTransientActionHint(_ text: String, duration: Double) {
        activeActionHint = text
        actionHintClearTask?.cancel()
        actionHintClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            if self.activeActionHint == text {
                self.activeActionHint = nil
            }
        }
    }

    private static func encodeCommitResult(strokes: Int, summary: String, ok: Bool = true) -> String {
        let dict: [String: Any] = [
            "ok": ok,
            "strokes": strokes,
            "summary": summary
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return #"{"ok":false}"#
        }
        return json
    }
}
