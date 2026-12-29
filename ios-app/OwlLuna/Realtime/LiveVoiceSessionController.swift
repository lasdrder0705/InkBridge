import CoreGraphics
import Foundation
import InkBridgeKit
import Observation
import UIKit

// MARK: - 实时语音看屏协同会话总控（连接音频、激光视觉融合、传输引擎与原生无冲突 PencilKit 提交）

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

    var isWritingInk: Bool { activeActionHint != nil }
    var canRetry: Bool { lastError != nil }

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
    @ObservationIgnored private var subtitleClearTask: Task<Void, Never>?
    @ObservationIgnored private var userTranscriptClearTask: Task<Void, Never>?
    @ObservationIgnored private var actionHintClearTask: Task<Void, Never>?
    @ObservationIgnored private var configCache: RealtimeSessionConfig?
    @ObservationIgnored private var hasFallenBackToStreaming: Bool = false
    @ObservationIgnored private var turnUserUtterance: String = ""
    @ObservationIgnored private var turnAssistantText: String = ""
    @ObservationIgnored private var turnCommittedActionCount: Int = 0
    @ObservationIgnored private var deepSeekCloudASRDisabled: Bool = false
    @ObservationIgnored private var deepSeekASRTask: Task<Void, Never>?
    @ObservationIgnored private var pendingLocalFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var latestLocalSpeechPreview: String = ""
    @ObservationIgnored private var lastDispatchedUtteranceText: String = ""
    @ObservationIgnored private var lastDispatchedUtteranceAt: Date = .distantPast
    /// Barge-In / 手动打断后至收到传输层 `.interrupted`（或开启新一轮）前抑制在途尾随音频块，防止已入流的残余 PCM/TTS 倒灌重新静音麦。
    @ObservationIgnored private var suppressOutputAudioUntilInterrupted: Bool = false
    /// 记录各页面/场景中近期 AI 落笔占据的视口矩形，供后续落笔自动防重叠避让。
    @ObservationIgnored private var recentAIWriteRectsByScene: [String: [CGRect]] = [:]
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

    init() {
        self.showSubtitles = UnifiedAIServiceStore.shared.bindings.realtimeVoice.showSubtitles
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
            let recent = self.recentAIWriteRectsByScene[self.currentSceneKeyForInkHistory()] ?? []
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
            return self.turnLayoutCoordinator.recentAIFigure(for: self.currentSceneKeyForInkHistory())
        }
        fusionCoordinator.activeStickyNotesProvider = { [weak session] in
            guard let session else { return [] }
            return session.visibleStickyNotesInViewport().map(Self.mapStickyNoteSummary)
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

    // MARK: - 会话生命周期控制

    func toggleSession() {
        if isActive || state == .connecting {
            stop()
        } else {
            Task { @MainActor [weak self] in
                await self?.start()
            }
        }
    }

    func start() async {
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

        let effectiveConfig: RealtimeSessionConfig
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
            // 用户选择的常规模型直接 0 延迟走流式极速模式
            let streamingTransport = StreamingVoiceFallbackTransport(config: effectiveConfig)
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
        lastCommittedAIStrokeCountByScene.removeAll()
        turnLayoutCoordinator.resetAll()
        cancelLayoutDirectorAndResetTurn()
        dualAITurnRouter.resetAll()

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
        isTextOnlySession = false
        suppressOutputAudioUntilInterrupted = false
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
        isMuted.toggle()
        audioEngine.setMuted(isMuted)
        if isMuted {
            isSpeechDetected = false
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

    /// 立即打断 AI 当前播报并清空待播音缓冲（同时立即取消在途视觉排版导演任务并递增轮次序号防串轮）。
    func interruptNow() {
        cancelLayoutDirectorAndResetTurn()
        audioEngine.flushPlaybackImmediately()
        if let transport {
            suppressOutputAudioUntilInterrupted = true
            Task { await transport.interrupt() }
        }
        if isActive {
            state = .listening
        }
    }

    func dismissError() {
        lastError = nil
        if !isActive {
            state = .idle
        }
    }

    /// 支持无麦克风环境、权限受限态或安静环境下快捷文本直发（如直测「写个 1+2=3」立即落笔）。
    func sendQuickText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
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

            guard let activeTransport = self.transport else { return }
            self.suppressOutputAudioUntilInterrupted = false
            self.turnUserUtterance = trimmed
            self.turnAssistantText = ""
            self.turnCommittedActionCount = 0
            self.fusionCoordinator.reEvaluateLatestAnchor(withUtterance: trimmed)
            let activeLaserBox = (self.fusionCoordinator.latestLaserAnchor?.isFresh == true)
                ? self.fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
                : nil
            self.turnLayoutCoordinator.beginTurn(
                utterance: trimmed,
                sceneKey: self.currentSceneKeyForInkHistory(),
                activeLaserBox: activeLaserBox
            )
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
            guard let self, let activeTransport, self.isActive else { return }
            self.showTransientActionHint("已锁定激光笔圈选区", duration: 1.6)
            Task {
                await activeTransport.sendVisualFrame(frame)
            }
        }

        let enableDeepSeekWAV = !activeTransport.consumesRawAudioStream
            && config.protocolKind == .deepseek
            && !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !deepSeekCloudASRDisabled
        audioEngine.captureUtteranceWAVForCloudASR = enableDeepSeekWAV

        try await audioEngine.start(
            inputSampleRate: activeTransport.preferredInputSampleRate,
            outputSampleRate: 24_000,
            enableBargeIn: config.enableBargeIn,
            useFallbackSpeechRecognition: !activeTransport.consumesRawAudioStream
        )
        audioEngine.setSpeakerMuted(isSpeakerMuted)
        fusionCoordinator.startObservingLaser()

        isActive = true
        isMuted = false
        isTextOnlySession = false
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
        let fallbackConfig = RealtimeTransportFactory.makeStreamingFallbackConfig(from: primaryConfig)
        configCache = fallbackConfig
        activeTransportLabel = fallbackConfig.transportKind.shortDisplayName
        activeModelName = fallbackConfig.model
        isFallbackStreamingMode = true
        state = .connecting

        audioEngine.stop()
        eventLoopTask?.cancel()
        eventLoopTask = nil

        let streamingTransport = StreamingVoiceFallbackTransport(config: fallbackConfig)
        transport = streamingTransport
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

        let streamingTransport = StreamingVoiceFallbackTransport(config: config)
        transport = streamingTransport
        startEventLoop(for: streamingTransport)
        try await streamingTransport.connect()

        fusionCoordinator.onFusedFrameReady = { [weak self, weak streamingTransport] frame in
            guard let self, let streamingTransport, self.isActive else { return }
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
    }

    // MARK: - 音频回调与事件循环

    private func configureAudioCallbacks(for activeTransport: any RealtimeSessionTransport) {
        audioEngine.onPCMChunk = { [weak activeTransport] pcm16, sampleRate in
            guard let activeTransport, activeTransport.consumesRawAudioStream else { return }
            Task {
                await activeTransport.sendAudioPCM(pcm16, sampleRate: sampleRate)
            }
        }

        audioEngine.onUserSpeechStarted = { [weak self, weak activeTransport] overPlayback in
            guard let self else { return }
            self.isSpeechDetected = true
            self.lastError = nil
            if self.isActive {
                self.state = .listening
            }
            if overPlayback {
                self.showTransientActionHint("已打断播报，继续聆听", duration: 1.4)
            }
            if let activeTransport, activeTransport.consumesRawAudioStream, self.isActive {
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
            self?.cancelLayoutDirectorAndResetTurn()
            if activeTransport != nil {
                self?.suppressOutputAudioUntilInterrupted = true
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
            } else if self.state == .speaking {
                self.state = .listening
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
            self.showUserTranscript(text, autoClearAfter: isFinal ? 3.8 : nil)
            if isFinal {
                self.isSpeechDetected = false
                if self.audioEngine.captureUtteranceWAVForCloudASR && !self.deepSeekCloudASRDisabled {
                    // DeepSeek 双轨识别：稍候云端 WAV 转写结果（900ms 兜底），避免端侧与云端双触发
                    self.pendingLocalFallbackTask?.cancel()
                    self.pendingLocalFallbackTask = Task { @MainActor [weak self, weak activeTransport] in
                        try? await Task.sleep(for: .milliseconds(900))
                        guard !Task.isCancelled, let self, let activeTransport, self.isActive else { return }
                        self.dispatchFinalUtteranceIfUnique(text, to: activeTransport)
                    }
                } else {
                    self.dispatchFinalUtteranceIfUnique(text, to: activeTransport)
                }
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
                    self.showUserTranscript(transcript, autoClearAfter: 3.8)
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
        to activeTransport: any RealtimeSessionTransport
    ) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isActive else { return }
        let now = Date()
        if trimmed == lastDispatchedUtteranceText && now.timeIntervalSince(lastDispatchedUtteranceAt) < 1.5 {
            return
        }
        lastDispatchedUtteranceText = trimmed
        lastDispatchedUtteranceAt = now
        latestLocalSpeechPreview = ""
        suppressOutputAudioUntilInterrupted = false
        turnUserUtterance = trimmed
        turnAssistantText = ""
        turnCommittedActionCount = 0
        fusionCoordinator.reEvaluateLatestAnchor(withUtterance: trimmed)
        let activeLaserBox = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
            ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
            : nil
        turnLayoutCoordinator.beginTurn(
            utterance: trimmed,
            sceneKey: currentSceneKeyForInkHistory(),
            activeLaserBox: activeLaserBox
        )
        beginDualAITurn()
        let expectedSerial = layoutDirectorTurnSerial
        state = .thinking
        Task { @MainActor [weak self, weak activeTransport] in
            guard let self, let activeTransport, self.isActive else { return }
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
                guard let self, !Task.isCancelled else { break }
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
        switch event {
        case .stateChanged(let nextState):
            let previousState = state
            if nextState == .thinking {
                suppressOutputAudioUntilInterrupted = false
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

        case .audioOutputPCM(let pcmData, let sampleRate):
            guard !suppressOutputAudioUntilInterrupted else { return }
            if !isSpeakerMuted && !isTextOnlySession {
                audioEngine.enqueueOutputPCM16(pcmData, sampleRate: sampleRate)
                if state != .speaking {
                    state = .speaking
                }
            }

        case .userTranscript(let text, let isFinal):
            turnUserUtterance = isFinal ? text : (turnUserUtterance.isEmpty ? text : text)
            if isFinal {
                suppressOutputAudioUntilInterrupted = false
                // 仅在原生全双工音频通道（Gemini Live / OpenAI Realtime，未经过 dispatchFinalUtteranceIfUnique）
                // 或尚未为本轮拉起视觉排版导演线程时，启动新一轮并并发拉起线程 2
                if activeTransport.consumesRawAudioStream || (activeLayoutDirectorTask == nil && !hasResolvedTurnLayoutDirective) {
                    fusionCoordinator.reEvaluateLatestAnchor(withUtterance: text)
                    let activeLaserBox = (fusionCoordinator.latestLaserAnchor?.isFresh == true)
                        ? fusionCoordinator.latestLaserAnchor?.laserBoxInViewport
                        : nil
                    turnLayoutCoordinator.beginTurn(
                        utterance: text,
                        sceneKey: currentSceneKeyForInkHistory(),
                        activeLaserBox: activeLaserBox
                    )
                    beginDualAITurn()
                    let expectedSerial = layoutDirectorTurnSerial
                    let frame = await fusionCoordinator.fastVisualFrameForUtterance()
                    guard isActive,
                          transport === activeTransport,
                          layoutDirectorTurnSerial == expectedSerial,
                          !Task.isCancelled else {
                        return
                    }
                    launchLayoutDirectorConcurrently(utterance: text, visualFrame: frame)
                }
            }
            showUserTranscript(text, autoClearAfter: isFinal ? 3.5 : nil)

        case .assistantTranscript(let text, let isFinal):
            if isFinal {
                turnAssistantText = text
            } else {
                turnAssistantText += text
            }
            showAssistantSubtitle(isFinal ? text : turnAssistantText, autoClearAfter: isFinal ? 4.5 : nil)

        case .speakFallbackText(let text):
            guard !suppressOutputAudioUntilInterrupted else { return }
            if !isSpeakerMuted && !isTextOnlySession {
                audioEngine.speakFallback(text)
            }

        case .actionPreview(_, let toolName, _):
            let hint = toolName == "courseware_live_action" ? "正在同步课件工坊…" : "准备落笔…"
            showTransientActionHint(hint, duration: 2.0)

        case .actionCommitted(let callID, let action):
            turnCommittedActionCount += 1
            await executeCommittedAction(callID: callID, action: action, transport: activeTransport)

        case .interrupted:
            cancelLayoutDirectorAndResetTurn()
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
            if isFatal {
                stop(preserveError: true)
                state = .failed
            }
        }
    }

    private func applyTurnEndFallbackIfNeeded(transport activeTransport: any RealtimeSessionTransport) async {
        let expectedSerial = layoutDirectorTurnSerial
        let utterance = turnUserUtterance
        let reply = turnAssistantText
        resetTurnTracking()

        let includeCourseware = shouldIncludeCoursewareTools()
        var harnessBusy = false
        var harnessPage: Int?
        if includeCourseware, let harnessState = await harnessBridge.readState() {
            harnessBusy = harnessState.busy
            harnessPage = harnessState.page > 0 ? harnessState.page : nil
        }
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
        let currentLandmarks = buildSynthesisAnchorContext().pageLandmarks

        let fallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: utterance,
            assistantText: reply,
            includeCoursewareTools: includeCourseware,
            isHarnessBusy: harnessBusy,
            currentPage: harnessPage,
            pageLandmarks: currentLandmarks
        )
        if let action = fallback.action {
            turnCommittedActionCount += 1
            await executeCommittedAction(callID: action.commandID, action: action, transport: activeTransport)
        }
    }

    // MARK: - 执行工具动作（原生 PencilKit 笔迹写入 & Harness 工坊联动）

    private func executeCommittedAction(
        callID: String,
        action: RealtimeCanvasAction,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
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
            showTransientActionHint("已下发：\(opTitle)", duration: 2.4)
            await activeTransport.sendToolResult(callID: callID, outputJSON: resultJSON)
            return
        }

        // 所有画布落笔 / 绘图 / 便签指令：先捕获轮次序号并汇聚等待并发中的「视觉排版导演 AI（线程 2）」决策（3.8s 软超时，超时自动平滑降级）
        let expectedSerial = layoutDirectorTurnSerial
        let turnDirective = await awaitTurnLayoutDirectiveIfNeeded()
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

        let baseContext = buildSynthesisAnchorContext(layoutDirective: turnDirective)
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

        case .passthrough:
            return

        case .drawOnMainCanvas(let canvasAction, let effectiveDirective):
            var context = baseContext
            context.layoutDirective = effectiveDirective
            let sceneKey = currentSceneKeyForInkHistory()
            let (synthesized, writeOutcome) = turnLayoutCoordinator.synthesizeNextWithOutcome(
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
                await activeTransport.sendToolResult(
                    callID: callID,
                    outputJSON: #"{"ok":false,"reason":"empty_strokes"}"#
                )
                return
            }

            // 记录本次 AI 落笔包围盒与笔画数，避免连续多轮叠字并支持「擦掉上一组 / 换一个」整组精准擦除
            lastCommittedAIStrokeCountByScene[sceneKey] = synthesized.count
            let unionRect = synthesized.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !unionRect.isNull && !unionRect.isEmpty {
                var list = recentAIWriteRectsByScene[sceneKey] ?? []
                list.append(unionRect)
                if list.count > 12 {
                    list.removeFirst(list.count - 12)
                }
                recentAIWriteRectsByScene[sceneKey] = list
                fusionCoordinator.invalidateCachedFrame()
            }

            showTransientActionHint("正在\(canvasAction.summary)", duration: 2.2)

            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    committer.stageAndCommitToPaper(
                        synthesized: synthesized,
                        session: session,
                        actionName: "AI 书写"
                    )
                    committedActionCount += 1
                    await activeTransport.sendToolResult(
                        callID: callID,
                        outputJSON: Self.encodeCommitOK(strokes: synthesized.count, summary: canvasAction.summary)
                    )
                } else {
                    await activeTransport.sendToolResult(
                        callID: callID,
                        outputJSON: #"{"ok":false,"reason":"paper_session_unavailable"}"#
                    )
                }

            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    committer.stageAndCommitToHTML(
                        synthesized: synthesized,
                        controller: controller,
                        fallbackSceneKey: controller.currentSceneKey,
                        actionName: "AI 书写"
                    )
                    committedActionCount += 1
                    await activeTransport.sendToolResult(
                        callID: callID,
                        outputJSON: Self.encodeCommitOK(strokes: synthesized.count, summary: canvasAction.summary)
                    )
                } else {
                    await activeTransport.sendToolResult(
                        callID: callID,
                        outputJSON: #"{"ok":false,"reason":"html_controller_unavailable"}"#
                    )
                }

            case .harness, .none:
                await activeTransport.sendToolResult(
                    callID: callID,
                    outputJSON: #"{"ok":false,"reason":"no_ink_canvas_attached"}"#
                )
            }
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

        switch surface {
        case .paper(let sessionBox, _, _, _):
            if let session = sessionBox.value, let pageStack = session.canvas as? PageStackController {
                let res = await pageStack.eraseLiveVoiceInk(command, lastAIStrokeCount: lastBatchCount, session: session)
                ok = res.ok
                detail = res.detail
                erasedCount = res.erasedCount
            } else {
                detail = "纸张画布不可用"
            }

        case .html(let controllerBox):
            if let controller = controllerBox.value,
               let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
                let res = await delegate.eraseHTMLInk(command, lastAIStrokeCount: lastBatchCount)
                ok = res.ok
                detail = res.detail
                erasedCount = res.erasedCount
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
                lastCommittedAIStrokeCountByScene[sceneKey] = 0
                turnLayoutCoordinator.resetAll()
            } else if command.scope == .last {
                if var rects = recentAIWriteRectsByScene[sceneKey], !rects.isEmpty {
                    rects.removeLast()
                    recentAIWriteRectsByScene[sceneKey] = rects
                }
                lastCommittedAIStrokeCountByScene[sceneKey] = 0
                turnLayoutCoordinator.clearRecentFigure(for: sceneKey)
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
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeCommitOK(strokes: erasedCount, summary: detail)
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
        let command = PageLandmarkResolver.resolveToolboxCommand(
            rawCommand,
            utterance: turnUserUtterance,
            landmarks: context.pageLandmarks,
            viewportBounds: viewportBounds
        )

        // 1) 激光笔指向：直接在 120Hz 只读覆盖层播放醒目激光光点/红框
        if command.op == .laserPoint {
            let rect = command.bounds?.toRect(in: viewportBounds)
            let pt = command.point?.toPoint(in: viewportBounds)
                ?? rect.map { CGPoint(x: $0.midX, y: $0.midY) }
                ?? CGPoint(x: viewportBounds.midX, y: viewportBounds.midY)
            if committer.stagingOverlayView.window != nil {
                committer.stagingOverlayView.showLaserFeedback(at: pt, rect: rect)
            }
            committedActionCount += 1
            showTransientActionHint("激光笔已标注位置", duration: 2.0)
            await activeTransport.sendToolResult(
                callID: callID,
                outputJSON: Self.encodeCommitOK(strokes: 0, summary: "激光笔已指向")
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
            lastCommittedAIStrokeCountByScene[sceneKey] = strokes.count
            showTransientActionHint("正在荧光笔高亮…", duration: 1.8)
            switch surface {
            case .paper(let sessionBox, _, _, _):
                if let session = sessionBox.value {
                    committer.stageAndCommitToPaper(synthesized: strokes, session: session, actionName: "AI 荧光标注")
                    committedActionCount += 1
                }
            case .html(let controllerBox):
                if let controller = controllerBox.value {
                    committer.stageAndCommitToHTML(synthesized: strokes, controller: controller, fallbackSceneKey: controller.currentSceneKey, actionName: "AI 荧光标注")
                    committedActionCount += 1
                }
            case .harness, .none:
                break
            }
            await activeTransport.sendToolResult(
                callID: callID,
                outputJSON: Self.encodeCommitOK(strokes: strokes.count, summary: "已荧光笔高亮")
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
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeCommitOK(strokes: 0, summary: detail)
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
                return Self.encodeCommitOK(strokes: strokeCount, summary: detail)
            }
            return str
        }()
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
        let recentFigure = turnLayoutCoordinator.previousTurnFigure(for: currentSceneKeyForInkHistory())
        let summary = SpatialLayoutSceneSummary.from(
            utterance: trimmed,
            surfaceKind: surfaceKind,
            context: context,
            activeStickyNotes: activeNotes,
            laserGesture: freshAnchor?.gestureKind,
            laserIsBlank: freshAnchor?.isBlankTarget,
            recentFigure: recentFigure
        )
        let gridInput = fusionCoordinator.prepareDirectorGridRenderInput(
            pageLandmarks: context.pageLandmarks,
            activeStickyNotes: activeNotes,
            recentAIFigureBox: recentFigure?.normalizedBounds,
            viewportBounds: context.viewportBounds,
            fallbackJPEGData: visualFrame?.jpegData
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
            return Self.encodeCommitOK(strokes: strokes, summary: summary)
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

    private func executeUIInteractionAction(
        callID: String,
        command: UIInteractionCommand,
        transport activeTransport: any RealtimeSessionTransport
    ) async {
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

        var ok = false
        var detail = ""

        switch surface {
        case .paper(let sessionBox, _, let toolSwitch, _):
            if command.op == .switchTool, let toolName = command.tool, let toolSwitch {
                ok = toolSwitch(toolName)
                detail = ok ? "已切换工具" : "未识别的工具"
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
            if let controller = controllerBox.value,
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

        if ok {
            committedActionCount += 1
            showTransientActionHint(detail.isEmpty ? RealtimeCanvasAction.uiAction(command).summary : detail, duration: 1.8)
            // 页面发生点击/滚动/翻页后，延迟 350ms 在后台静默刷新预缓存帧，确保下一句 0ms 看到最新画面
            fusionCoordinator.invalidateCachedFrame()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.isActive else { return }
                self.fusionCoordinator.warmVisualFrameInBackground()
            }
        } else {
            showTransientActionHint(detail, duration: 2.0)
        }
        await activeTransport.sendToolResult(
            callID: callID,
            outputJSON: Self.encodeCommitOK(strokes: 0, summary: detail)
        )
    }

    private func buildSynthesisAnchorContext(
        layoutDirective: SpatialLayoutDirective? = nil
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
            safeBounds = resolveVisiblePaperSafeBounds(for: session, fallbackViewport: viewportBounds)
            canvasClipBounds = resolveVisiblePaperClipBounds(for: session, fallbackViewport: viewportBounds)
            if let session {
                pageLandmarks = resolvePaperPageLandmarks(for: session, viewportBounds: viewportBounds)
                occupiedRects = session.visibleStickyNotesInViewport()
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
        let recentFigure = turnLayoutCoordinator.previousTurnFigure(for: sceneKey)
        let isSupplement = LaserWriteZoneResolver.shouldSupplementRecentFigure(
            utterance: turnUserUtterance,
            recentFigureBounds: recentFigure?.boundsInViewport,
            activeLaserBox: freshAnchor?.laserBoxInViewport
        )
        let isAxesSupplement = isSupplement && LaserWriteZoneResolver.isAxesSupplementVoiceIntent(turnUserUtterance)

        // 若当前轮为对上一 AI 图形的原位补全（如「坐标轴呢」「补上坐标轴」「加渐近线」「标焦点」），
        // 必须将该图形的笔迹从 avoidRects 中豁免，彻底杜绝把坐标轴从双曲线上强行推飞 300px！
        let rawAIRects = recentAIWriteRectsByScene[sceneKey] ?? []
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
            layoutDirective: layoutDirective
        )
    }

    /// 纸张/PDF 场景优先将当前页真实 `pageCanvas` 映射到 `pageStack.view` 并与视口求交后再算安全边距，
    /// 彻底避免横屏居中 A4 纸张下 Skydive 动画在纸外桌面上可见、提交到 `pageCanvas(clipsToBounds=true)` 瞬间被裁消失。
    private func resolveVisiblePaperSafeBounds(for session: EditorSession?, fallbackViewport viewport: CGRect) -> CGRect {
        if let visiblePaper = resolveVisiblePaperClipBounds(for: session, fallbackViewport: viewport) {
            return StrokeSynthesisAnchorContext.defaultSafeBounds(in: visiblePaper)
        }
        return StrokeSynthesisAnchorContext.defaultSafeBounds(in: viewport)
    }

    private func resolveVisiblePaperClipBounds(for session: EditorSession?, fallbackViewport viewport: CGRect) -> CGRect? {
        guard let session,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded,
              let pageCanvas = pageStack.canvas(forPage: session.currentPage) else {
            return nil
        }
        let paperInViewport = pageCanvas.convert(pageCanvas.bounds, to: pageStack.view)
        let visiblePaper = paperInViewport.intersection(viewport)
        guard !visiblePaper.isNull, visiblePaper.width >= 80, visiblePaper.height >= 80 else {
            return nil
        }
        return visiblePaper
    }

    private func resolvePaperGeometrySignature(for session: EditorSession?) -> String? {
        guard let session,
              let pageStack = session.canvas as? PageStackController,
              pageStack.isViewLoaded else {
            return session.map { "page:\($0.currentPage + 1)" }
        }
        let vp = pageStack.view.bounds
        if let pageCanvas = pageStack.canvas(forPage: session.currentPage) {
            let rect = pageCanvas.convert(pageCanvas.bounds, to: pageStack.view)
            let x = Int((rect.minX / 2.0).rounded())
            let y = Int((rect.minY / 2.0).rounded())
            let w = Int((rect.width / 2.0).rounded())
            let h = Int((rect.height / 2.0).rounded())
            return "page:\(session.currentPage + 1)|\(Int(vp.width))x\(Int(vp.height))|\(x),\(y),\(w),\(h)"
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
              pageStack.isViewLoaded,
              session.document.pages.indices.contains(session.currentPage),
              let pageCanvas = pageStack.canvas(forPage: session.currentPage) else {
            return []
        }
        let page = session.document.pages[session.currentPage]
        let sheetSize = page.sheetSize
        guard sheetSize.width > 10, sheetSize.height > 10 else { return [] }
        let sx = pageCanvas.bounds.width / sheetSize.width
        let sy = pageCanvas.bounds.height / sheetSize.height

        var landmarks: [RealtimePageLandmark] = []
        for item in page.items {
            guard landmarks.count < 28 else { break }
            let itemRectInCanvas = CGRect(
                x: (item.center.x - item.size.width * 0.5) * sx,
                y: (item.center.y - item.size.height * 0.5) * sy,
                width: item.size.width * sx,
                height: item.size.height * sy
            )
            let inViewport = pageCanvas.convert(itemRectInCanvas, to: pageStack.view).intersection(viewportBounds)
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

        // 流式模式优先 0ms 命中预缓存轻量帧；激光笔/强制刷新走按需融合抓帧
        let frame: RealtimeVisualFrame?
        if force {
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

    private static func encodeCommitOK(strokes: Int, summary: String) -> String {
        let dict: [String: Any] = [
            "ok": true,
            "strokes": strokes,
            "summary": summary
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return #"{"ok":true}"#
        }
        return json
    }
}
