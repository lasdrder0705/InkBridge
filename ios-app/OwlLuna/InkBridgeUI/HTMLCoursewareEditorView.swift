import SwiftUI
import PencilKit
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import WebKit
import InkBridgeKit

/// 书架按课件 ID 区分编辑器。重算全屏封面时沿用同一个工作区、识别器和讲题窗口。
@MainActor
final class HTMLCoursewareEditorOwner: LessonSessionOwner {
    let workspace: HTMLCoursewareWorkspaceController
    let authoring: CourseAuthoringPresenter

    init(
        item: HTMLCoursewareItem, store: CoursewareStore, authoringTasks: CourseAuthoringTasks?,
        aiCoordinator: AIInkCaptureCoordinator?, prefs: InkBridgePreferencesStore
    ) {
        let ai = aiCoordinator ?? AIInkCaptureCoordinator()
        workspace = HTMLCoursewareWorkspaceController(item: item, store: store, aiCoordinator: ai, prefs: prefs)
        authoring = CourseAuthoringPresenter(tasks: authoringTasks)
        super.init(windowID: "html-\(ai.sessionID.uuidString)")
    }
}

// MARK: - HTMLCoursewareEditorView（HTML 互动课件完整经典 Notability 编辑器）

/// 墨页（InkBridge）HTML 互动课件全功能编辑器：
/// - 顶部 52pt 经典固定工具栏（含 AI 助手开关与青蓝流光底边）
/// - 左侧 48pt 悬浮磨砂收藏笔条（最多 12 槽、可上下拖拽与折叠贴边）
/// - 328pt 工具样式弹窗（压感开关 / 8 种 PencilKit 笔刷 / 0.3~36pt / 虚实线 / 16 色盘 + 原生吸管 / 橡皮 / 胶带 / 激光笔）
/// - 210pt Apple Pencil Pro 轻捏环形快捷工具盘（锚定悬停笔尖坐标并自动防裁切）
/// - 360pt 离线 KaTeX + function-plot AI 悬浮结果卡 + 停顿倒计时环胶囊 + 区域识别框
/// - 右侧页面与章节 `sceneKey` 图层管理抽屉（支持全局悬浮黑板层）
/// - Notability 投屏比例对齐视口框与快捷控制气泡
struct HTMLCoursewareEditorView: View {
    @StateObject private var editorOwner: HTMLCoursewareEditorOwner
    var controller: HTMLCoursewareWorkspaceController { editorOwner.workspace }
    @Bindable var coursewareStore: CoursewareStore
    var aiCoordinator: AIInkCaptureCoordinator { controller.aiCoordinator }
    @Bindable var externalDisplay: ExternalDisplay
    @Bindable var prefs: InkBridgePreferencesStore
    var onClose: () -> Void
    var onOpenCourseware: (HTMLCoursewareItem) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibraryStore.self) private var libraryStore

    // 弹窗与抽屉可见态
    @State private var openStylePopoverTool: IBEditorTool?
    @State private var isFullscreen = false
    @State private var showPageDrawer = false
    @State private var showProjectionBubble = false
    @State private var showSettingsSheet = false
    @State private var settingsInitialTab: InkBridgeSettingsModalView.SectionTab = .aiAssistant
    @State private var showLANImportSheet = false
    @State private var pendingLANCourseware: HTMLCoursewareItem?
    private enum EditorDestination {
        case library
        case courseware(HTMLCoursewareItem)
    }
    @State private var unsavedDestination: EditorDestination?
    @State private var showFileImporter = false
    @State private var pdfImport: PDFImportRun?
    @State private var importedPDFMessage: String?
    @State private var showInsertActionMenu = false
    @State private var showingExportSheet = false
    @State private var shareImageItems: [Any]?
    @State private var archiveFeedback: String?
    @State private var archiveFeedbackIsError = false
    @State private var formulaReplacementFailed = false
    @State private var didCopyLassoSnapshot = false
    @State private var lassoFloatingBarWidth: CGFloat = 0
    @State private var rulerAngleDraftText: String = ""
    @State private var rulerAngleInputError: String?
    @FocusState private var isRulerAngleFieldFocused: Bool

    // 录音 / 计时 / 贴图编辑 / 全屏 AI 答疑直跳状态
    @State private var showAudioRecorderPill = false
    @State private var isAudioRecording = false
    @State private var showStudyTimerPill = false
    @State private var isStudyTimerActive = false
    @State private var showImagePhotoPicker = false
    @State private var selectedPhotoPickerItem: PhotosPickerItem?
    @State private var showImageMoreMenu = false
    @State private var showImageFormatSubmenu = false
    @State private var showImageCaptionAlert = false
    @State private var imageCaptionDraft = ""
    private struct FullScreenQALaunch: Identifiable {
        let id = UUID()
        let image: UIImage
    }
    @State private var pendingFullScreenQALaunch: FullScreenQALaunch?
    private var authoring: CourseAuthoringPresenter { editorOwner.authoring }
    @State private var htmlCanvasProvider: HTMLCoursewareCanvasProvider?
    private var liveVoice: LiveVoiceSessionController { editorOwner.liveVoice }
    private var lessonController: LessonSessionController { editorOwner.controller }
    @State private var isLessonBoardExpanded = true
    @State private var lessonPanelOffset: CGSize = .zero
    @GestureState private var lessonPanelLiveDrag: CGSize = .zero
    @State private var lessonSourceRevisionCounter: Int = 1

    // 投屏与系统屏幕镜像自动共享状态
    @State private var previewPreset: IBProjectorAspectPreset = IBProjectorAspectPreset.allPresets[0]
    @State private var isPreviewProjectionOn = false
    @State private var userDismissedScreenSharing = false
    @State private var isLeavingEditor = false

    // 顶栏浮层动态高度（悬浮栏与全屏箱独立追踪，免疫退场过渡 .onDisappear 时序竞争）与舞台尺寸
    @State private var notabilityTopOccupiedHeight: CGFloat = 0
    @State private var fullscreenTopOccupiedHeight: CGFloat = 0
    @State private var stageWidth: CGFloat = 1024
    @State private var stageHeight: CGFloat = 768

    init(
        item: HTMLCoursewareItem,
        coursewareStore: CoursewareStore = .shared,
        authoringTasks: CourseAuthoringTasks? = nil,
        aiCoordinator: AIInkCaptureCoordinator? = nil,
        externalDisplay: ExternalDisplay = .shared,
        prefs: InkBridgePreferencesStore = .shared,
        onClose: @escaping () -> Void,
        onOpenCourseware: @escaping (HTMLCoursewareItem) -> Void = { _ in }
    ) {
        self._editorOwner = StateObject(wrappedValue: HTMLCoursewareEditorOwner(
            item: item, store: coursewareStore, authoringTasks: authoringTasks,
            aiCoordinator: aiCoordinator, prefs: prefs
        ))
        self.coursewareStore = coursewareStore
        self.externalDisplay = externalDisplay
        self.prefs = prefs
        self.onClose = onClose
        self.onOpenCourseware = onOpenCourseware
    }

    // 仅当外屏实际在显示本编辑器时把工具栏移出画布，保留用户平常的工具栏偏好。
    private var projectedCanvasSize: CGSize? {
        guard controller.isPresentingExternal, externalDisplay.isShowing, externalDisplay.alignmentMode == .fitToProjectorAspect else { return nil }
        return externalDisplay.externalDisplaySize
    }

    private var isNotabilityFloating: Bool {
        !isFullscreen && projectedCanvasSize == nil && prefs.editorChromeStyle == .notabilityFloating
    }

    /// HTML 课件无论是否正在外接投屏，均在 iPad 操作端保留 Skydive（实时语音）入口。
    static func shouldShowLiveVoicePill(isProjecting: Bool = false) -> Bool {
        _ = isProjecting
        return true
    }

    private var isAnyProjectionOrSharingActive: Bool {
        controller.isPresentingExternal || isPreviewProjectionOn
    }

    private var shouldShowExternalProjectionButton: Bool {
        externalDisplay.isConnected || externalDisplay.isSystemScreenCaptured || isAnyProjectionOrSharingActive
    }

    private var audioStorageDirectoryURL: URL {
        let dir = coursewareStore.annotationsRootURL
            .appending(path: controller.item.id.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: "recordings", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部 52pt 经典固定工具栏（仅在「经典顶部固定栏」模式下显示；Notability 悬浮风格与全屏模式下彻底隐藏，消除双层顶栏占位）
            if !isFullscreen && !isNotabilityFloating {
                ClassicNotabilityToolbarView(
                    documentTitle: controller.item.title,
                    activeTool: mappedToolbarTool,
                    penColor: prefs.toolbarStyle(.pen, current: controller.writingStyle).color.swiftUIColor,
                    pencilColor: prefs.toolbarStyle(.pencil, current: controller.writingStyle).color.swiftUIColor,
                    highlighterColor: prefs.toolbarStyle(.highlighter, current: controller.writingStyle).color.swiftUIColor,
                    eraserMode: controller.eraserStyle.mode,
                    lassoMode: controller.lassoMode,
                    laserMode: controller.laserSettings.mode,
                    laserColor: controller.laserSettings.color.swiftUIColor,
                    isRulerActive: controller.isRulerVisible,
                    canUndo: controller.canUndo,
                    canRedo: controller.canRedo,
                    isAIEnabled: aiCoordinator.isAIEnabled,
                    isProjecting: isAnyProjectionOrSharingActive,
                    showsExternalProjectionButton: shouldShowExternalProjectionButton,
                    isPageDrawerOpen: showPageDrawer,
                    isAudioRecording: isAudioRecording,
                    isStudyTimerActive: isStudyTimerActive,
                    onBackToLibrary: { requestLeave(.library) },
                    onShare: { openExportSheet() },
                    onUndo: { controller.undo() },
                    onRedo: { controller.redo() },
                    onSelectTool: handleToolbarToolTap,
                    onToggleAI: {
                        aiCoordinator.isAIEnabled.toggle()
                        if !aiCoordinator.isAIEnabled {
                            closeAICard()
                        }
                    },
                    onInsert: {
                        openStylePopoverTool = nil
                        showProjectionBubble = false
                        showInsertActionMenu = true
                    },
                    onAddImage: {
                        openStylePopoverTool = nil
                        showProjectionBubble = false
                        showImagePhotoPicker = true
                    },
                    onToggleAudioRecorder: {
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            showAudioRecorderPill.toggle()
                        }
                    },
                    onToggleStudyTimer: {
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            showStudyTimerPill.toggle()
                        }
                    },
                    onTogglePageManager: {
                        openStylePopoverTool = nil
                        showProjectionBubble = false
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            showPageDrawer.toggle()
                            if showPageDrawer && stageWidth < 740 && currentAICardState != .hidden {
                                closeAICard()
                            }
                        }
                    },
                    onToggleProjection: {
                        openStylePopoverTool = nil
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            showProjectionBubble.toggle()
                        }
                    },
                    onToggleFullscreen: {
                        toggleFullscreenMode()
                    },
                    onOpenSettings: {
                        openStylePopoverTool = nil
                        showProjectionBubble = false
                        showSettingsSheet = true
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }

            // 主舞台（HTML + 笔迹层 + 各类悬浮交互组件）
            ZStack(alignment: .topLeading) {
                HTMLCoursewareWorkspaceView(controller: controller)
                    .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))

                AIStagingStrokeOverlayRepresentable(stagingView: liveVoice.committer.stagingOverlayView)
                    .allowsHitTesting(false)
                    .zIndex(17)

                // 0b. 透明讲题辅助图元、点名与高亮层（绝不阻塞 PencilKit 手写、便签、胶带或套索）
                if lessonController.isSessionActive && shouldShowHTMLCanvasLessonOverlay {
                    LessonCanvasOverlayView(controller: lessonController)
                        .allowsHitTesting(false)
                        .zIndex(17.5)
                }

                // 1. 外屏取景范围或手动预览
                if isAnyProjectionOrSharingActive {
                    ProjectionAspectFrameOverlay(
                        projectorSize: externalDisplay.activeProjectorSize ?? previewPreset.size,
                        mode: externalDisplay.alignmentMode,
                        showGuideFrame: externalDisplay.showAlignmentGuideOnIPad,
                        dimOutside: prefs.dimOutsideProjection,
                        isExternalDisplayConnected: externalDisplay.isConnected,
                        isSystemScreenCaptured: externalDisplay.isSystemScreenCaptured
                    )
                    .zIndex(5)
                }

                // 2. 局域网实时课件与编辑状态提示
                if hasTopStatusBanner {
                    VStack(spacing: 8) {
                        if let saveError = controller.lastSaveErrorNotice {
                            saveErrorNoticePill(saveError)
                        }
                        if controller.hasDamagedLayerNotice {
                            Text("本页批注文件异常，已保留可读内容。保存修改前将备份原文件。")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.warning)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .ibLiquidGlass(in: Capsule())
                        }
                        if let conflictNotice = controller.lastConflictNotice {
                            conflictNoticePill(conflictNotice)
                        }
                        if controller.item.kind == .htmlLiveURL || controller.webErrorMessage != nil || archiveFeedback != nil {
                            liveCoursewareStatusStrip
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(.top, activeTopChromeHeight + 10)
                    .zIndex(12)
                }

                // 3. 左侧 48pt 悬浮收藏笔条：经典固定栏模式常驻；Notability 悬浮模式默认关闭以免遮挡课件目录，仅在用户开启偏好时显示
                if projectedCanvasSize == nil && ((!isFullscreen && !isNotabilityFloating) || (isNotabilityFloating && prefs.showLeftFavoritesBarInHTML)) {
                    FloatingFavoritesBarView(
                        collection: $coursewareStore.favoriteToolBar,
                        isEditingPenActive: mappedToolbarTool.isWritingTool,
                        onSelectSlot: { slot in
                            openStylePopoverTool = nil
                            controller.applyFavoriteSlot(slot)
                        },
                        onAddCurrentTool: addCurrentBrushToFavorites,
                        onEditSlot: { slot in
                            controller.applyFavoriteSlot(slot)
                            openStylePopoverTool = mappedToolbarTool
                        }
                    )
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(15)
                }

                // 3b. Notability 单一可拖液态玻璃悬浮栏（默认风格）或极简全屏唯一液态玻璃悬浮箱
                if isNotabilityFloating {
                    notabilityFloatingChromeLayer
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                        .zIndex(25)
                } else if isFullscreen {
                    fullscreenToolboxLayer
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .zIndex(25)
                }

                // 4. AI 手写区域外框（仅在非套索选中态展示，严禁在自由/方形套索选框内部叠加任何 AI 思考或遮罩）
                if let captureRect = aiCoordinator.pendingCaptureRect,
                   showsAICaptureOverlay,
                   controller.lassoSelection == nil {
                    AIRecognitionCaptureOverlay(rect: captureRect)
                        .zIndex(16)
                }

                // 5. AI 手写停顿倒计时环胶囊
                aiCountdownOverlay
                    .zIndex(18)

                // 6. 套索选中态快捷浮动操作条
                if let lasso = controller.lassoSelection {
                    lassoFloatingBar(lasso)
                        .zIndex(22)
                }

                // 6b. 选中 HTML 贴图的操作栏与 ••• 菜单 / 格式子菜单
                if let selectedImage = controller.selectedImageSelection {
                    selectedImageFloatingBar(selectedImage)
                        .zIndex(23)
                }

                // 6c. 独立悬浮录音与学习计时微囊
                if showAudioRecorderPill {
                    IBAudioRecorderFloatingPill(
                        storageDirectoryURL: audioStorageDirectoryURL,
                        onRecordingStateChanged: { active in
                            isAudioRecording = active
                        },
                        onClose: {
                            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                showAudioRecorderPill = false
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, activeTopChromeHeight + 14)
                    .padding(.trailing, 18)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(34)
                }

                if showStudyTimerPill {
                    IBStudyTimerFloatingPill(
                        onActiveStateChanged: { active in
                            isStudyTimerActive = active
                        },
                        onClose: {
                            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                showStudyTimerPill = false
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, activeTopChromeHeight + 14)
                    .padding(.leading, 64)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .zIndex(34)
                }

                // 7. 空白处笔尖长按 0.6s 快捷上下文气泡
                if let req = controller.contextMenuRequest {
                    blankAreaContextBubble(req)
                        .zIndex(26)
                }

                // 7b. 双击直尺角度徽标弹出的精确角度输入浮层
                if controller.isRulerAngleInputPresented && controller.isRulerVisible {
                    rulerExactAngleInputOverlay
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(36)
                }

                // 8. 离线 KaTeX / function-plot AI 结果悬浮卡与可抽拉「本笔记对话」管理抽屉
                if currentAICardState != .hidden || aiCoordinator.isConversationDrawerOpen {
                    AIMathResultCardView(
                        state: currentAICardState,
                        theme: aiCoordinator.activeCardTheme,
                        canRetry: aiCoordinator.canRetryLastAnalysis,
                        maxWidth: min(IBLayout.aiCardWidth, max(280, stageWidth - 36)),
                        maxWebHeight: min(520, max(220, stageHeight - aiResultCardTopPadding - 104)),
                        stageBounds: CGSize(width: stageWidth, height: stageHeight),
                        conversationCoordinator: aiCoordinator,
                        onPinToCanvas: { analysisResult, html in
                            if let session = aiCoordinator.latestResult {
                                var updatedSession = session
                                updatedSession.renderedPinHTML = html
                                _ = controller.pinAIResultToCanvas(updatedSession)
                            } else {
                                let defaultViewportRect = CGRect(x: 48, y: 120, width: 360, height: 380)
                                let contentRect: CGRect
                                if let converted = aiCoordinator.viewportToContentRectConverter?(defaultViewportRect) {
                                    contentRect = CGRect(x: converted.minX, y: converted.minY, width: 360, height: 380)
                                } else {
                                    contentRect = defaultViewportRect
                                }
                                let resolvedGeoSpec = analysisResult.plotSpec?.geometrySpec
                                let resolvedGeoState = resolvedGeoSpec?.makeInitialState()
                                let resolvedGeoStaticSVG: String? = {
                                    guard let spec = resolvedGeoSpec, let state = resolvedGeoState,
                                          case .success(let eval) = GeometryEvaluator.evaluate(spec: spec, state: state) else {
                                        return analysisResult.plotSpec?.svgMarkup
                                    }
                                    return GeometryStaticSVGRenderer.renderSVG(
                                        evaluation: eval,
                                        width: 360,
                                        height: 300,
                                        theme: aiCoordinator.activeCardTheme
                                    )
                                }()
                                let card = PinnedAICard(
                                    rect: contentRect,
                                    title: analysisResult.plotSpec?.title ?? "AI 数学解析",
                                    recognizedExpressionLatex: analysisResult.recognizedExpression,
                                    finalAnswerLatex: analysisResult.finalAnswerLatex,
                                    renderedHTML: html,
                                    plotSpec: analysisResult.plotSpec,
                                    parameterValues: analysisResult.plotSpec?.defaultParameterValues,
                                    cardTheme: aiCoordinator.activeCardTheme,
                                    geometrySpec: resolvedGeoSpec,
                                    geometryState: resolvedGeoState,
                                    geometryStaticSVG: resolvedGeoStaticSVG
                                )
                                aiCoordinator.onPinCardRequested?(card)
                            }
                            closeAICard()
                        },
                        onPinStandaloneAsset: { analysisResult, asset in
                            pinStandaloneAssetToHTMLCanvas(analysisResult: analysisResult, asset: asset)
                        },
                        onCopyLatex: { _ in },
                        onFollowUp: { question in
                            aiCoordinator.reanalyzeLatest(
                                with: aiCoordinator.selectedTaskMode,
                                customInstruction: question
                            )
                        },
                        onSwitchModeReanalyze: { mode in
                            aiCoordinator.selectedTaskMode = mode
                            aiCoordinator.reanalyzeLatest(with: mode)
                        },
                        onReplaceHandwritingWithFormula: { _, asset in
                            replaceHandwritingWithFormulaInHTML(asset)
                        },
                        onTeachResult: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result in
                            startTeachingFromHTMLAnalysisResult(result, startStepIndex: 0)
                        } : nil,
                        onTeachFromStep: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result, stepIdx in
                            startTeachingFromHTMLAnalysisResult(result, startStepIndex: stepIdx)
                        } : nil,
                        onTeachAsset: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result, asset in
                            startTeachingFromHTMLAsset(result: result, asset: asset)
                        } : nil,
                        onResumeHistoryLesson: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { recordID in
                            closeAICard()
                            isLessonBoardExpanded = true
                            lessonController.restoreFromHistory(recordID: recordID)
                        } : nil,
                        onTeachHistoryThread: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { thread in
                            startTeachingFromHTMLHistoryThread(thread)
                        } : nil,
                        onRetry: {
                            aiCoordinator.retryLastAnalysis()
                        },
                        onClose: closeAICard
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, aiResultCardTopPadding)
                    .padding(.trailing, (showPageDrawer && stageWidth >= 740) ? 320 : 18)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(28)
                }

                // 8b. 可展开/可拖移嵌入式 AI 讲题板（绝不阻塞页面原生手写与套索）
                if lessonController.isPresented {
                    embeddedHTMLLessonBoardLayer
                        .zIndex(27)
                }

                // 8c. 外接投影期间教师端常驻一键暂停与结束控制条（即使工具栏/语音微囊隐藏仍随时可控）
                if projectedCanvasSize != nil && lessonController.isSessionActive {
                    teacherExternalProjectionLessonControls
                        .zIndex(35)
                }

                // 9. 右侧章节图层管理抽屉
                if showPageDrawer {
                    HStack {
                        Spacer()
                        PageManagerDrawerView(
                            mode: .htmlScenes(
                                currentSceneKey: controller.currentSceneKey,
                                currentSceneTitle: controller.currentSceneTitle,
                                scenes: buildHTMLSceneSummaries(),
                                isGlobalBlackboardActive: controller.isGlobalBlackboardActive,
                                isManualLayerLocked: controller.isManualLayerLocked,
                                onSelectScene: { key in
                                    if controller.isGlobalBlackboardActive {
                                        controller.toggleGlobalBlackboard()
                                    }
                                    controller.switchScene(to: key)
                                },
                                onToggleGlobalBlackboard: {
                                    controller.toggleGlobalBlackboard()
                                },
                                onUnlockManualLayer: {
                                    controller.unlockManualLayerAndFollowWebScene()
                                },
                                onAddDraftLayer: {
                                    let nextIndex = controller.knownSceneKeys.filter { $0.hasPrefix("draft:") }.count + 1
                                    if controller.isGlobalBlackboardActive {
                                        controller.toggleGlobalBlackboard()
                                    }
                                    controller.switchScene(to: "draft:草稿页-\(nextIndex)")
                                },
                                onClearCurrentLayer: {
                                    controller.clearCurrentLayer()
                                }
                            ),
                            onRevealAllTapes: { controller.revealAllTapes() },
                            onCoverAllTapes: { controller.coverAllTapes() },
                            onClose: {
                                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                    showPageDrawer = false
                                }
                            }
                        )
                    }
                    .transition(.move(edge: .trailing))
                    .zIndex(29)
                }

                // 10. 投屏快捷控制气泡
                if showProjectionBubble {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { showProjectionBubble = false }
                        .zIndex(30)

                    ProjectionControlBubbleView(
                        isExternalDisplayConnected: externalDisplay.isConnected,
                        isSystemScreenCaptured: externalDisplay.isSystemScreenCaptured,
                        externalDisplayName: externalDisplay.screenSharingDisplayName,
                        activeProjectorSize: externalDisplay.activeProjectorSize ?? previewPreset.size,
                        isProjectionActive: Binding(
                            get: { isAnyProjectionOrSharingActive },
                            set: setHTMLProjectionActive
                        ),
                        mode: $externalDisplay.alignmentMode,
                        showGuideFrame: $externalDisplay.showAlignmentGuideOnIPad,
                        dimOutside: $prefs.dimOutsideProjection,
                        previewPreset: $previewPreset
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, isNotabilityFloating ? 54 : 8)
                    .padding(.trailing, isNotabilityFloating ? 16 : 52)
                    .zIndex(31)
                }

                // 11. Apple Pencil Pro 210pt 轻捏环形快捷工具盘
                if let radialPt = controller.radialPalettePoint {
                    SqueezeRadialPaletteView(
                        anchorPoint: radialPt,
                        currentTool: mappedToolbarTool,
                        eraserMode: controller.eraserStyle.mode,
                        currentColor: controller.brush.color,
                        currentLineWidth: Double(controller.brush.lineWidth),
                        enableHaptics: prefs.pencilPreferences.enableHapticFeedback,
                        onSelectTool: { tool in
                            applyToolbarToolSelection(tool, togglePopoverIfSame: false)
                        },
                        onSelectColor: { color in
                            controller.setBrushColor(color)
                        },
                        onSelectLineWidth: { controller.setBrushWidth(CGFloat($0)) },
                        canUndo: { controller.canUndo },
                        canRedo: { controller.canRedo },
                        onUndo: { controller.undo() },
                        onRedo: { controller.redo() },
                        onDismiss: { controller.dismissRadialPalette() }
                    )
                    .zIndex(40)
                }
            }
            // 窄窗下抽屉或投影菜单可能比画布更宽，不能让它们把网页往左上方挤。
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                if newSize.width > 100 {
                    stageWidth = newSize.width
                    if newSize.width < 740 && showPageDrawer && (currentAICardState != .hidden || aiCoordinator.isConversationDrawerOpen) {
                        showPageDrawer = false
                    }
                }
                if newSize.height > 100 {
                    stageHeight = newSize.height
                }
            }
            .onChange(of: currentAICardState != .hidden || aiCoordinator.isConversationDrawerOpen) { _, isVisible in
                if isVisible && stageWidth < 740 && showPageDrawer {
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showPageDrawer = false
                    }
                }
            }
            .onChange(of: showPageDrawer) { _, isOpen in
                if isOpen && stageWidth < 740 && (currentAICardState != .hidden || aiCoordinator.isConversationDrawerOpen) {
                    closeAICard()
                }
            }
            .onChange(of: controller.selectedImageSelection?.item.id) { _, _ in
                showImageMoreMenu = false
                showImageFormatSubmenu = false
            }
            .onChange(of: controller.isRulerAngleInputPresented) { _, presented in
                if presented {
                    rulerAngleDraftText = InteractiveRulerView.editableAngleString(for: controller.rulerAngleDegrees)
                    rulerAngleInputError = nil
                    DispatchQueue.main.async {
                        isRulerAngleFieldFocused = true
                    }
                } else {
                    isRulerAngleFieldFocused = false
                    rulerAngleInputError = nil
                }
            }
            .projectorViewport(projectedCanvasSize)
        }
        .background(IBColor.bgCanvas.ignoresSafeArea())
        // 实时语音看屏协同微囊（Skydive 入口）：置于 projectorViewport 之外的 iPad 操作端，
        // 支持长按自由拖动换位避免遮挡 HTML 按钮，无论是否外接投屏均稳定可见可用，且绝不泄露到外接观众屏。
        .overlay {
            if Self.shouldShowLiveVoicePill(isProjecting: projectedCanvasSize != nil) {
                DraggableLiveVoicePillOverlay(
                    controller: liveVoice,
                    compact: stageWidth < 540
                )
                .accessibilityIdentifier("editor.liveVoice.pill")
            }
        }
        .statusBarHidden(Device.isPad || isFullscreen)
        .interactiveDismissDisabled(controller.hasUnsavedChanges)
        .alert(
            "仍有批注未保存",
            isPresented: Binding(get: { unsavedDestination != nil }, set: { if !$0 { unsavedDestination = nil } }),
            presenting: unsavedDestination
        ) { destination in
            Button("继续编辑", role: .cancel) {}
            Button("放弃未保存的修改并离开", role: .destructive) { leave(destination) }
        } message: { _ in
            Text(controller.lastSaveErrorNotice ?? "请先结束书写，再重试保存。")
        }
        // 锚定工具样式弹窗（经典固定栏锚定顶栏下方；Notability 悬浮风格与全屏模式围绕悬浮工具箱智能避让弹出）
        .ibToolNameOverlay()
        .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
            GeometryReader { proxy in
                if let popoverTool = openStylePopoverTool, popoverTool.supportsStylePopover {
                    let floatingChromeActive = isFullscreen || isNotabilityFloating
                    let defaultAnchorY: CGFloat = isFullscreen ? proxy.size.height - 64 : (isNotabilityFloating ? 82 : IBLayout.toolbarHeight)
                    let preferredAnchor = floatingChromeActive
                        ? (anchors["style-popover-anchor"] ?? anchors[popoverTool.rawValue])
                        : anchors[popoverTool.rawValue]
                    let anchorRect = preferredAnchor.map { proxy[$0] }
                        ?? CGRect(x: proxy.size.width * 0.5, y: defaultAnchorY, width: 40, height: 36)
                    let estHeight: CGFloat = popoverTool.isWritingTool ? 518 : (popoverTool == .eraser ? 210 : (popoverTool == .lasso ? 244 : 295))
                    let placement = IBSmartPopoverPlacement.calculate(
                        anchorRect: anchorRect,
                        containerSize: proxy.size,
                        popoverSize: CGSize(width: IBLayout.popoverWidth, height: estHeight),
                        isFullscreen: floatingChromeActive,
                        belowAnchorOffset: 0
                    )

                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { openStylePopoverTool = nil }

                        @Bindable var workspace = controller
                        ToolStylePopoverView(
                            activeTool: popoverTool,
                            writingStyle: writingStyleBinding,
                            eraserStyle: $workspace.eraserStyle,
                            lassoMode: $workspace.lassoMode,
                            tapeState: tapeStateBinding,
                            stickyNoteStyle: $workspace.stickyNoteStyle,
                            laserSettings: $workspace.laserSettings,
                            canAddFavorite: !coursewareStore.favoriteToolBar.isFull,
                            caretOffsetX: placement.caretOffsetX,
                            onAddToFavorites: addCurrentBrushToFavorites,
                            onLassoSendToAI: {
                                openStylePopoverTool = nil
                                if !aiCoordinator.isAIEnabled {
                                    aiCoordinator.isAIEnabled = true
                                }
                                controller.sendLassoSelectionToAI()
                            },
                            onClearCurrentLayer: {
                                openStylePopoverTool = nil
                                controller.clearCurrentLayer()
                            },
                            onRevealAllTapes: { controller.revealAllTapes() },
                            onCoverAllTapes: { controller.coverAllTapes() },
                            onAddStickyNote: {
                                openStylePopoverTool = nil
                                _ = controller.addStickyNoteAtViewportCenter()
                            },
                            onPeelAllStickyNotes: { controller.setAllStickyNotesPeeled(true) },
                            onUnpeelAllStickyNotes: { controller.setAllStickyNotesPeeled(false) }
                        )
                        .offset(x: placement.origin.x, y: placement.origin.y)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: placement.transitionAnchor)))
                    }
                }
            }
        }
        .onAppear {
            isLeavingEditor = false
            syncSystemScreenSharingState()
            bindHTMLAIConversationDocument()
            attachLiveVoiceHTMLSurface()
            bindHTMLLessonCallbacks()
            InkBridgeDiagnosticLogger.shared.log(
                .canvas,
                action: "html_editor_open",
                detail: "item=\(controller.item.title) scene=\(controller.currentSceneKey)"
            )
            controller.onWebFullscreenChange = { active in
                setFullscreenState(active, notifyWeb: false)
            }
        }
        .onChange(of: controller.item.id) { _, _ in
            lessonController.endSession()
            liveVoice.stop()
            htmlCanvasProvider = nil
            bindHTMLAIConversationDocument()
            attachLiveVoiceHTMLSurface()
            bindHTMLLessonCallbacks()
        }
        .onChange(of: controller.currentSceneKey) { _, newSceneKey in
            if lessonController.isSessionActive,
               let srcLayer = lessonController.state.source.layerKey,
               !srcLayer.isEmpty,
               srcLayer != newSceneKey {
                lessonController.pause()
                LessonExternalProjectionHub.shared.clear(windowID: lessonController.windowID)
                externalDisplay.clearLessonProjectionOverlay()
            }
        }
        .alert("已保留原笔迹", isPresented: $formulaReplacementFailed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("当前页或选区与识别时不一致，或没有可以替换的手写。请回到原页重新圈选，或直接贴入公式。")
        }
        .onChange(of: externalDisplay.isConnected) { _, _ in
            syncSystemScreenSharingState()
        }
        .onChange(of: externalDisplay.isSystemScreenCaptured) { _, _ in
            syncSystemScreenSharingState()
        }
        .onChange(of: prefs.autoEnterScreenSharingOnMirror) { _, _ in
            syncSystemScreenSharingState()
        }
        .environment(\.noteAIConversationCoordinator, aiCoordinator)
        .environment(\.openCourseAuthoring, CourseAuthoringAction(owner: ObjectIdentifier(controller)) {
            openHTMLCourseAuthoring()
        })
        .courseAuthoring(authoring) { item in requestLeave(.courseware(item)) }
        .onDisappear {
            if authoring.request == nil {
                controller.onWebFullscreenChange = nil
                editorOwner.detachHost()
                aiCoordinator.resetForDocumentSwitch()
            }
        }
        .onChange(of: previewPreset) { _, preset in
            if isPreviewProjectionOn && !externalDisplay.isConnected {
                externalDisplay.simulatedExternalSize = preset.size
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .inkBridgePencilSettingsChanged)) { _ in
            controller.pencilController.preferences = prefs.pencilPreferences
        }
        .onChange(of: prefs.lassoMode) { _, _ in
            controller.hostViewController?.syncToolStateFromController()
        }
        .confirmationDialog("插入与导入", isPresented: $showInsertActionMenu, titleVisibility: .visible) {
            Button("AI 改课件") { openHTMLCourseAuthoring() }
            Button("从「文件」导入 HTML / ZIP / PDF 课件") { showFileImporter = true }
            Button("打开局域网接收与 URL 面板") { showLANImportSheet = true }
            Button("在画布新建文本框") { controller.selectTool(.text) }
            Button("贴一张可揭开便签") { _ = controller.addStickyNoteAtViewportCenter() }
            Button("切换全局悬浮黑板层") { controller.toggleGlobalBlackboard() }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.html, .zip, .pdf],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            if IncomingPDFs.isPDF(url) {
                let run = pdfImport.flatMap { $0.isFinished ? nil : $0 } ?? PDFImportRun()
                pdfImport = run
                run.add([url]) { url, password, progress in
                    let outcome = try await coursewareStore.importLocalFile(
                        at: url, library: libraryStore, password: password, progress: progress
                    )
                    if case .nativePDFNotebook(_, let title) = outcome {
                        importedPDFMessage = "《\(title)》已导入书架。"
                    }
                }
                return
            }
            Task {
                if let outcome = try? await coursewareStore.importLocalFile(at: url, library: libraryStore),
                   case .htmlCourseware(let imported) = outcome {
                    requestLeave(.courseware(imported))
                }
            }
        }
        .overlay(alignment: .top) {
            if let run = pdfImport {
                PDFImportStatus(run: run, edge: .top) {
                    if pdfImport === run { pdfImport = nil }
                }
                .id(ObjectIdentifier(run))
            }
        }
        .notice("PDF 导入完成", message: $importedPDFMessage)
        .sheet(
            isPresented: $showLANImportSheet,
            onDismiss: {
                if let nextItem = pendingLANCourseware {
                    pendingLANCourseware = nil
                    requestLeave(.courseware(nextItem))
                }
            }
        ) {
            LANImportSheetView(
                coursewareStore: coursewareStore,
                prefs: prefs,
                onOpenCourseware: { newItem in pendingLANCourseware = newItem }
            )
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showSettingsSheet) {
            InkBridgeSettingsModalView(initialTab: settingsInitialTab)
                .appModels()
                .presentationSizing(.page)
        }
        .sheet(isPresented: $showingExportSheet) {
            DocumentExportSheet(
                documentTitle: controller.item.title,
                availableFormats: [.pdf, .html, .snapshotPNG],
                performExport: { format, progress in
                    try await performHTMLCoursewareExport(format: format, progress: progress)
                }
            )
            .appModels()
        }
        .sheet(isPresented: Binding(get: { shareImageItems != nil }, set: { if !$0 { shareImageItems = nil } })) {
            if let items = shareImageItems {
                ShareSheet(items: items)
            }
        }
        .photosPicker(isPresented: $showImagePhotoPicker, selection: $selectedPhotoPickerItem, matching: .images)
        .onChange(of: selectedPhotoPickerItem) { _, nextItem in
            guard let nextItem else { return }
            selectedPhotoPickerItem = nil
            Task { @MainActor in
                if let data = try? await nextItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    controller.insertImage(image)
                    InkBridgeDiagnosticLogger.shared.log(.canvas, action: "html_image_import", detail: "bytes=\(data.count)")
                }
            }
        }
        .alert("编辑图片说明文字", isPresented: $showImageCaptionAlert) {
            TextField("输入说明文字", text: $imageCaptionDraft)
            Button("取消", role: .cancel) {}
            Button("确定") {
                controller.updateSelectedImageCaption(imageCaptionDraft.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        .fullScreenCover(item: $pendingFullScreenQALaunch) { launch in
            HomeQADeskView(
                initialAutoSubmitImage: launch.image,
                backButtonTitle: "返回笔记",
                onClose: {
                    pendingFullScreenQALaunch = nil
                }
            )
        }
    }

    // MARK: - 双向状态映射

    private var mappedToolbarTool: IBEditorTool {
        switch controller.activeTool {
        case .text: return .text
        case .pen:
            return controller.brush.brushKind == .pencil ? .pencil : .pen
        case .highlighter: return .highlighter
        case .eraser: return .eraser
        case .lasso: return .lasso
        case .tape: return .tape
        case .stickyNote: return .stickyNote
        case .laser: return .laser
        case .hand: return .pen
        }
    }

    private var writingStyleBinding: Binding<IBWritingStyleState> {
        Binding(get: { controller.writingStyle }, set: { controller.updateWritingStyle($0) })
    }

    private var tapeStateBinding: Binding<IBTapeToolState> {
        Binding(
            get: { IBTapeToolState(style: controller.tapeStyle, bandWidth: Double(controller.tapeWidth)) },
            set: { updated in
                controller.tapeStyle = updated.style
                controller.tapeWidth = CGFloat(updated.bandWidth)
            }
        )
    }

    private var currentAICardState: AIMathCardViewState {
        switch aiCoordinator.state {
        case .capturing:
            return .loading(stageText: "正在合成高清晰度画布截图…")
        case .analyzing:
            return .loading(stageText: "视觉模型正在解析与生成公式图像…")
        case .completed(let sessionResult):
            return .result(sessionResult.analysisResult, elapsedSeconds: sessionResult.elapsedSeconds)
        case .failed(let message):
            return .error(message)
        case .idle, .countingDown, .awaitingManualTrigger:
            return .hidden
        }
    }

    // MARK: - Notability 无顶栏悬浮工具箱子视图

    private var notabilityFloatingChromeLayer: some View {
        NotabilityFloatingChromeView(
            activeTool: mappedToolbarTool,
            penColor: prefs.toolbarStyle(.pen, current: controller.writingStyle).color.swiftUIColor,
            pencilColor: prefs.toolbarStyle(.pencil, current: controller.writingStyle).color.swiftUIColor,
            highlighterColor: prefs.toolbarStyle(.highlighter, current: controller.writingStyle).color.swiftUIColor,
            activeInkColor: controller.brush.color,
            activeLineWidth: Double(controller.brush.lineWidth),
            eraserMode: controller.eraserStyle.mode,
            eraserSize: controller.eraserStyle.size,
            lassoMode: controller.lassoMode,
            tapeStyle: controller.tapeStyle,
            stickyNoteStyle: controller.stickyNoteStyle,
            laserSettings: controller.laserSettings,
            isRulerActive: controller.isRulerVisible,
            canUndo: controller.canUndo,
            canRedo: controller.canRedo,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            showsExternalProjectionButton: shouldShowExternalProjectionButton,
            rendersDetachedTopLeftBackButton: true,
            isPageDrawerOpen: showPageDrawer,
            isStylePopoverOpen: openStylePopoverTool != nil,
            showsLeftFavoritesBar: prefs.showLeftFavoritesBarInHTML,
            isAudioRecording: isAudioRecording,
            isStudyTimerActive: isStudyTimerActive,
            onBackToLibrary: { requestLeave(.library) },
            onUndo: { controller.undo() },
            onRedo: { controller.redo() },
            onSelectTool: handleToolbarToolTap,
            onOpenStylePopover: { tool in
                guard tool.supportsStylePopover else { return }
                showProjectionBubble = false
                withAnimation(IBMotion.easeFast) {
                    openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
                }
            },
            onSelectQuickColor: { color in
                controller.setBrushColor(color)
            },
            onSelectQuickLineWidth: { width in
                controller.setBrushWidth(CGFloat(width))
            },
            onSelectEraserMode: { mode in
                controller.eraserStyle.mode = mode
            },
            onSelectEraserSize: { size in
                controller.eraserStyle.size = size
            },
            onSelectTapeStyle: { style in
                controller.tapeStyle = style
            },
            onRevealAllTapes: { controller.revealAllTapes() },
            onCoverAllTapes: { controller.coverAllTapes() },
            onSelectStickyNoteStyle: { style in
                controller.stickyNoteStyle = style
            },
            onAddStickyNote: {
                _ = controller.addStickyNoteAtViewportCenter()
            },
            onPeelAllStickyNotes: { controller.setAllStickyNotesPeeled(true) },
            onUnpeelAllStickyNotes: { controller.setAllStickyNotesPeeled(false) },
            onSelectLaserColor: { color in
                controller.laserSettings.color = color
            },
            onSelectLaserMode: { mode in
                controller.laserSettings.mode = mode
            },
            onSelectLassoMode: { mode in
                controller.lassoMode = mode
            },
            onLassoSendToAI: {
                if !aiCoordinator.isAIEnabled {
                    aiCoordinator.isAIEnabled = true
                }
                controller.sendLassoSelectionToAI()
            },
            onClearCurrentLayer: {
                controller.clearCurrentLayer()
            },
            onAddTextBox: {
                controller.selectTool(.text)
            },
            onAddImage: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showImagePhotoPicker = true
            },
            onToggleAudioRecorder: {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showAudioRecorderPill.toggle()
                }
            },
            onToggleStudyTimer: {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showStudyTimerPill.toggle()
                }
            },
            onToggleAI: {
                aiCoordinator.isAIEnabled.toggle()
                if !aiCoordinator.isAIEnabled {
                    closeAICard()
                }
            },
            onTogglePageManager: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showPageDrawer.toggle()
                }
            },
            onToggleProjection: {
                openStylePopoverTool = nil
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showProjectionBubble.toggle()
                }
            },
            onShare: { openExportSheet() },
            onInsert: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showInsertActionMenu = true
            },
            onToggleLeftFavoritesBar: {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    prefs.showLeftFavoritesBarInHTML.toggle()
                }
            },
            onEnterMinimalFullscreen: {
                toggleFullscreenMode()
            },
            onSwitchToClassicBar: {
                openStylePopoverTool = nil
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    prefs.editorChromeStyle = .classicFixedBar
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    controller.hostViewController?.refreshProjectionLayout()
                }
            },
            onOpenSettings: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showSettingsSheet = true
            },
            onTopOccupiedHeightChanged: { height in
                notabilityTopOccupiedHeight = height
            }
        )
    }

    private var fullscreenToolboxLayer: some View {
        FloatingFullscreenToolboxView(
            activeTool: mappedToolbarTool,
            penColor: prefs.toolbarStyle(.pen, current: controller.writingStyle).color.swiftUIColor,
            pencilColor: prefs.toolbarStyle(.pencil, current: controller.writingStyle).color.swiftUIColor,
            highlighterColor: prefs.toolbarStyle(.highlighter, current: controller.writingStyle).color.swiftUIColor,
            activeInkColor: controller.brush.color.swiftUIColor,
            activeInkColorModel: controller.brush.color,
            activeLineWidth: Double(controller.brush.lineWidth),
            eraserMode: controller.eraserStyle.mode,
            eraserSize: controller.eraserStyle.size,
            lassoMode: controller.lassoMode,
            tapeStyle: controller.tapeStyle,
            stickyNoteStyle: controller.stickyNoteStyle,
            laserMode: controller.laserSettings.mode,
            laserSettings: controller.laserSettings,
            isRulerActive: controller.isRulerVisible,
            canUndo: controller.canUndo,
            canRedo: controller.canRedo,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            showsExternalProjectionButton: shouldShowExternalProjectionButton,
            isPageDrawerOpen: showPageDrawer,
            isStylePopoverOpen: openStylePopoverTool != nil,
            isAudioRecording: isAudioRecording,
            isStudyTimerActive: isStudyTimerActive,
            favorites: $coursewareStore.favoriteToolBar,
            onUndo: { controller.undo() },
            onRedo: { controller.redo() },
            onSelectTool: handleToolbarToolTap,
            onOpenStylePopover: { tool in
                guard tool.supportsStylePopover else { return }
                showProjectionBubble = false
                withAnimation(IBMotion.easeFast) {
                    openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
                }
            },
            onSelectQuickColor: { color in
                controller.setBrushColor(color)
            },
            onSelectQuickLineWidth: { width in
                controller.setBrushWidth(CGFloat(width))
            },
            onSelectEraserMode: { mode in
                controller.eraserStyle.mode = mode
            },
            onSelectEraserSize: { size in
                controller.eraserStyle.size = size
            },
            onSelectTapeStyle: { style in
                controller.tapeStyle = style
            },
            onRevealAllTapes: { controller.revealAllTapes() },
            onCoverAllTapes: { controller.coverAllTapes() },
            onSelectStickyNoteStyle: { style in
                controller.stickyNoteStyle = style
            },
            onAddStickyNote: {
                _ = controller.addStickyNoteAtViewportCenter()
            },
            onPeelAllStickyNotes: { controller.setAllStickyNotesPeeled(true) },
            onUnpeelAllStickyNotes: { controller.setAllStickyNotesPeeled(false) },
            onSelectLaserColor: { color in
                controller.laserSettings.color = color
            },
            onSelectLaserMode: { mode in
                controller.laserSettings.mode = mode
            },
            onSelectLassoMode: { mode in
                controller.lassoMode = mode
            },
            onLassoSendToAI: {
                if !aiCoordinator.isAIEnabled {
                    aiCoordinator.isAIEnabled = true
                }
                controller.sendLassoSelectionToAI()
            },
            onClearCurrentLayer: {
                controller.clearCurrentLayer()
            },
            onAddTextBox: {
                controller.selectTool(.text)
            },
            onAddImage: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showImagePhotoPicker = true
            },
            onToggleAudioRecorder: {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showAudioRecorderPill.toggle()
                }
            },
            onToggleStudyTimer: {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showStudyTimerPill.toggle()
                }
            },
            onSelectFavoriteSlot: { slot in
                openStylePopoverTool = nil
                controller.applyFavoriteSlot(slot)
            },
            onAddCurrentToolToFavorites: addCurrentBrushToFavorites,
            onEditFavoriteSlot: { slot in
                controller.applyFavoriteSlot(slot)
                openStylePopoverTool = mappedToolbarTool
            },
            onToggleAI: {
                aiCoordinator.isAIEnabled.toggle()
                if !aiCoordinator.isAIEnabled {
                    closeAICard()
                }
            },
            onTogglePageManager: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showPageDrawer.toggle()
                }
            },
            onToggleProjection: {
                openStylePopoverTool = nil
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showProjectionBubble.toggle()
                }
            },
            onExitFullscreen: {
                setFullscreenState(false, notifyWeb: true)
            },
            onTopOccupiedHeightChanged: { height in
                fullscreenTopOccupiedHeight = height
            }
        )
    }

    // MARK: - 局部浮层子视图

    private func setHTMLProjectionActive(_ active: Bool) {
        userDismissedScreenSharing = !active
        isPreviewProjectionOn = active && !externalDisplay.isConnected
        externalDisplay.simulatedExternalSize = isPreviewProjectionOn ? previewPreset.size : nil
        if active && externalDisplay.isConnected {
            controller.startExternalPresentation()
        } else if !active {
            controller.stopExternalPresentation()
        }
    }

    private func syncSystemScreenSharingState() {
        guard !isLeavingEditor else { return }
        guard externalDisplay.isConnected else {
            userDismissedScreenSharing = false
            return
        }
        isPreviewProjectionOn = false
        externalDisplay.simulatedExternalSize = nil
        if prefs.autoEnterScreenSharingOnMirror && !userDismissedScreenSharing
            && !controller.isPresentingExternal && externalDisplay.canStartAutomatically {
            controller.startExternalPresentation()
        }
    }

    private var hasTopStatusBanner: Bool {
        controller.lastSaveErrorNotice != nil
            || controller.lastConflictNotice != nil
            || controller.hasDamagedLayerNotice
            || controller.item.kind == .htmlLiveURL
            || controller.webErrorMessage != nil
            || archiveFeedback != nil
    }

    private var activeTopChromeHeight: CGFloat {
        isFullscreen ? fullscreenTopOccupiedHeight : (isNotabilityFloating ? notabilityTopOccupiedHeight : 0)
    }

    private var showsAICaptureOverlay: Bool {
        switch aiCoordinator.state {
        case .countingDown, .awaitingManualTrigger, .capturing, .analyzing:
            return true
        default:
            return false
        }
    }

    private var isAICountdownOrManualPillVisible: Bool {
        switch aiCoordinator.state {
        case .countingDown, .awaitingManualTrigger:
            return true
        default:
            return false
        }
    }

    private var aiTopOverlayBasePadding: CGFloat {
        let chromeOffset = activeTopChromeHeight + 10
        return chromeOffset + (hasTopStatusBanner ? 38 : 0)
    }

    private var aiResultCardTopPadding: CGFloat {
        var top = aiTopOverlayBasePadding
        if aiCoordinator.isAIEnabled {
            top += 40
        }
        if isAICountdownOrManualPillVisible {
            top += 42
        }
        if !aiCoordinator.isAIEnabled && !isAICountdownOrManualPillVisible {
            return max(top, (isNotabilityFloating ? 56 : 16) + (hasTopStatusBanner ? 38 : 0))
        }
        return top
    }

    @ViewBuilder
    private var aiCountdownOverlay: some View {
        let baseTopPadding = aiTopOverlayBasePadding
        if aiCoordinator.isAIEnabled || isAICountdownOrManualPillVisible {
            VStack(spacing: 6) {
                if aiCoordinator.isAIEnabled {
                    AIIntentControlPill(
                        selectedMode: Binding(
                            get: { aiCoordinator.selectedTaskMode },
                            set: { aiCoordinator.selectedTaskMode = $0 }
                        ),
                        history: aiCoordinator.history,
                        isTeachingActive: lessonController.isSessionActive,
                        onSelectMode: { mode in
                            if case .completed = aiCoordinator.state,
                               aiCoordinator.latestResult?.analysisResult.taskMode != mode {
                                aiCoordinator.reanalyzeLatest(with: mode)
                            }
                        },
                        onRestoreHistory: { item in
                            aiCoordinator.restoreFromHistory(item)
                        },
                        onTeach: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? {
                            startTeachingFromHTMLPill()
                        } : nil
                    )
                }

                switch aiCoordinator.state {
                case .countingDown(let remaining, let total, _, _, let kind):
                    AIHandwritingCountdownPill(
                        remainingSeconds: remaining,
                        totalSeconds: total,
                        actionLabel: "后\(kind.displayLabel)",
                        onSendNow: { aiCoordinator.triggerNow() },
                        onContinueWriting: { aiCoordinator.notifyStrokeBegan() },
                        onCancel: { aiCoordinator.cancelPending() }
                    )

                case .awaitingManualTrigger(_, let kind):
                    AIHandwritingCountdownPill(
                        remainingSeconds: 0,
                        totalSeconds: 1,
                        actionLabel: "已捕捉\(kind.displayLabel)",
                        onSendNow: { aiCoordinator.triggerNow() },
                        onContinueWriting: { aiCoordinator.notifyStrokeBegan() },
                        onCancel: { aiCoordinator.cancelPending() }
                    )

                default:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, baseTopPadding)
        }
    }

    private func requestLeave(_ destination: EditorDestination) {
        guard controller.saveBeforeLeaving() else {
            unsavedDestination = destination
            return
        }
        leave(destination)
    }

    private func leave(_ destination: EditorDestination) {
        isLeavingEditor = true
        lessonController.endSession()
        liveVoice.stop()
        aiCoordinator.resetForDocumentSwitch()
        switch destination {
        case .library: onClose()
        case .courseware(let item): onOpenCourseware(item)
        }
    }

    private func saveErrorNoticePill(_ notice: String) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(IBColor.danger)
                .frame(width: 7, height: 7)

            Text(notice)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .lineLimit(2)

            Button("重试保存") {
                controller.retrySaveActiveLayer()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(IBColor.onAccent)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(IBColor.danger))
            .buttonStyle(.plain)

        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .ibLiquidGlass(in: Capsule())
        .overlay(Capsule().stroke(IBColor.danger.opacity(0.45), lineWidth: 1))
    }

    private func conflictNoticePill(_ notice: SceneLayerConflict) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(IBColor.warning)
                .frame(width: 7, height: 7)

            Text("另一窗口已保存本页，本窗口的修改已另存为冲突备份。")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(2)

            Button("载入最新图层") {
                controller.reloadActiveLayerFromDisk(notice)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(IBColor.onAccent)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(IBColor.accent))
            .buttonStyle(.plain)

            Button("忽略") {
                controller.dismissConflictNotice(notice)
            }
            .font(IBFont.caption)
            .foregroundStyle(IBColor.textSecondary)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .ibLiquidGlass(in: Capsule())
        .overlay(Capsule().stroke(IBColor.warning.opacity(0.45), lineWidth: 1))
    }

    private var liveCoursewareStatusStrip: some View {
        HStack(spacing: 10) {
            if let error = controller.webErrorMessage {
                Text(error)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.danger)
            } else if let archiveFeedback {
                InkBridgeIcon(archiveFeedbackIsError ? .close : .check, size: 14, color: archiveFeedbackIsError ? IBColor.danger : IBColor.success)
                Text(archiveFeedback)
                    .font(IBFont.caption)
                    .foregroundStyle(archiveFeedbackIsError ? IBColor.danger : IBColor.success)
                if archiveFeedbackIsError {
                    Button("关闭") {
                        self.archiveFeedback = nil
                        self.archiveFeedbackIsError = false
                    }
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .buttonStyle(.plain)
                }
            } else if controller.item.kind == .htmlLiveURL {
                Circle().fill(IBColor.success).frame(width: 6, height: 6)
                Text("局域网实时课件")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)

                Button("刷新") { controller.reloadWeb() }
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
                    .buttonStyle(.plain)

                Button {
                    Task {
                        do {
                            _ = try await controller.archiveCurrentLiveCourseware()
                            let missing = controller.lastArchiveMissingSubresources
                            if !missing.isEmpty {
                                let preview = missing.prefix(3).joined(separator: "、")
                                archiveFeedbackIsError = true
                                archiveFeedback = "已部分归档，缺失 \(missing.count) 个外链资源（\(preview)）"
                            } else {
                                archiveFeedbackIsError = false
                                archiveFeedback = "已离线归档至本地，断网也可流畅批注"
                                try? await Task.sleep(for: .seconds(2.5))
                                if !archiveFeedbackIsError {
                                    archiveFeedback = nil
                                }
                            }
                        } catch {
                            archiveFeedbackIsError = true
                            archiveFeedback = "离线归档失败：\(error.localizedDescription)"
                        }
                    }
                } label: {
                    Text(controller.isArchivingOffline ? "归档中…" : "一键离线归档")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.onAccent)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(IBColor.accent))
                }
                .buttonStyle(.plain)
                .disabled(controller.isArchivingOffline)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .ibLiquidGlass(in: Capsule())
    }

    private func copyHTMLLassoSnapshot() {
        Task { @MainActor in
            guard await controller.copyLassoRegionSnapshotToPasteboard() != nil else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            didCopyLassoSnapshot = true
            try? await Task.sleep(for: .milliseconds(1400))
            didCopyLassoSnapshot = false
        }
    }

    private func lassoFloatingBar(_ lasso: CanvasLassoSelectionSnapshot) -> some View {
        GeometryReader { geo in
            let teachingEnabled = UnifiedAIServiceStore.shared.bindings.teaching.isEnabled
            let stageWidth = max(geo.size.width, 360)
            let stageHeight = max(geo.size.height, 320)
            let fallbackHalfWidth: CGFloat = {
                if lasso.isRegionSelection {
                    let base: CGFloat = teachingEnabled ? 176 : 138
                    return lasso.hasSelectedStrokes ? base + 56 : base
                }
                return teachingEnabled ? 278 : 204
            }()
            let measuredHalf = lassoFloatingBarWidth > 40 ? (lassoFloatingBarWidth * 0.5) : fallbackHalfWidth
            let safeHalfWidth = min(measuredHalf, max(80, stageWidth * 0.5 - 12))
            let clampedX = min(
                max(lasso.screenBounds.midX, safeHalfWidth + 12),
                max(safeHalfWidth + 12, stageWidth - safeHalfWidth - 12)
            )
            let topClearance: CGFloat = {
                var clearance = aiTopOverlayBasePadding
                if aiCoordinator.isAIEnabled {
                    clearance += 36
                }
                if isAICountdownOrManualPillVisible {
                    clearance += 42
                }
                return max(clearance, isNotabilityFloating ? 66 : 24)
            }()
            let minSafeCenterY = topClearance + 18
            let targetY: CGFloat = {
                if lasso.isRegionSelection {
                    let aboveSelectionY = lasso.screenBounds.minY - 28
                    if aboveSelectionY >= minSafeCenterY {
                        return aboveSelectionY
                    }
                    let belowSelectionY = lasso.screenBounds.maxY + 28
                    if belowSelectionY <= stageHeight - 28 {
                        return belowSelectionY
                    }
                    return min(stageHeight - 28, max(minSafeCenterY, lasso.screenBounds.maxY - 28))
                }
                switch lasso.rotationHandleSide {
                case .bottom:
                    let aboveSelectionY = lasso.screenBounds.minY - 30
                    if aboveSelectionY >= minSafeCenterY {
                        return aboveSelectionY
                    }
                    let belowHandle = lasso.screenBounds.maxY + 86
                    if belowHandle <= stageHeight - 28 {
                        return belowHandle
                    }
                    return min(stageHeight - 28, max(minSafeCenterY, lasso.screenBounds.minY + 34))
                case .top:
                    let aboveHandleY = lasso.screenBounds.minY - 84
                    if aboveHandleY >= minSafeCenterY {
                        return aboveHandleY
                    }
                    return min(stageHeight - 28, max(minSafeCenterY, lasso.screenBounds.maxY - 28))
                }
            }()

            HStack(spacing: 8) {
                if lasso.isRegionSelection {
                    HStack(spacing: 5) {
                        InkBridgeIcon(.lassoRect, size: 12.5, color: IBColor.accent)
                        Text(rectLassoStatusTitle(lasso))
                            .font(IBFont.caption.monospacedDigit())
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                    }

                    Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                    Button("发给 AI") {
                        if !aiCoordinator.isAIEnabled {
                            aiCoordinator.isAIEnabled = true
                        }
                        controller.sendLassoSelectionToAI()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IBColor.accent)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("html.lasso.rect.sendAI")

                    if teachingEnabled {
                        Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                        Button {
                            startTeachingFromHTMLLasso(lasso, preferredMode: .composite)
                        } label: {
                            HStack(spacing: 3) {
                                InkBridgeIcon(.aiTutor, size: 12, color: IBColor.accent)
                                Text("连底图讲")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(IBColor.accent)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("html.lasso.teachWithBackdrop")
                    }

                    Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                    Button {
                        copyHTMLLassoSnapshot()
                    } label: {
                        HStack(spacing: 3.5) {
                            InkBridgeIcon(didCopyLassoSnapshot ? .check : .copy, size: 12, color: didCopyLassoSnapshot ? IBColor.success : IBColor.textPrimary)
                            Text(didCopyLassoSnapshot ? "已复制" : "截图复制")
                                .font(IBFont.caption)
                                .foregroundStyle(didCopyLassoSnapshot ? IBColor.success : IBColor.textPrimary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("html.lasso.rect.copySnapshot")

                    if lasso.hasSelectedStrokes {
                        Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                        Button("转公式") {
                            if !aiCoordinator.isAIEnabled {
                                aiCoordinator.isAIEnabled = true
                            }
                            controller.sendLassoSelectionToAI(mode: .typeset)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(IBColor.aiCyan)
                        .buttonStyle(.plain)
                    }

                    Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                    Button {
                        controller.deleteLassoSelection()
                    } label: {
                        HStack(spacing: 3.5) {
                            InkBridgeIcon(
                                .trash,
                                size: 12.5,
                                color: lasso.hasDeletableContent ? IBColor.danger : IBColor.textDisabled
                            )
                            Text("删除")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(lasso.hasDeletableContent ? IBColor.danger : IBColor.textDisabled)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!lasso.hasDeletableContent)
                    .help(lasso.hasDeletableContent ? "删除框内选中的手写笔迹与批注" : "框内暂无可删除的手写内容")
                    .accessibilityLabel(lasso.hasDeletableContent ? "删除框内手写内容" : "删除（框内暂无手写内容）")
                    .accessibilityIdentifier("html.lasso.rect.delete")

                    Button {
                        controller.clearLassoSelection()
                    } label: {
                        InkBridgeIcon(.close, size: 13, color: IBColor.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("取消框选")
                    .accessibilityIdentifier("html.lasso.rect.dismiss")
                } else {
                    Text("已选 \(lasso.count) 笔")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textTertiary)

                    ForEach(IBPalette.radialQuickColors.prefix(4)) { swatch in
                        Button {
                            controller.recolorLassoSelection(swatch.inkColor.uiColor)
                        } label: {
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }

                    Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                    Button("复制") { controller.duplicateLassoSelection() }
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .buttonStyle(.plain)

                    Button("转公式") {
                        if !aiCoordinator.isAIEnabled {
                            aiCoordinator.isAIEnabled = true
                        }
                        controller.sendLassoSelectionToAI(mode: .typeset)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IBColor.aiCyan)
                    .buttonStyle(.plain)

                    Button("发给 AI") {
                        if !aiCoordinator.isAIEnabled {
                            aiCoordinator.isAIEnabled = true
                        }
                        controller.sendLassoSelectionToAI()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IBColor.accent)
                    .buttonStyle(.plain)

                    if teachingEnabled {
                        Rectangle().fill(IBColor.line).frame(width: 1, height: 16)

                        Button {
                            startTeachingFromHTMLLasso(lasso, preferredMode: .inkOnly)
                        } label: {
                            Text("讲手写")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("html.lasso.teachInkOnly")

                        Button {
                            startTeachingFromHTMLLasso(lasso, preferredMode: .composite)
                        } label: {
                            HStack(spacing: 3) {
                                InkBridgeIcon(.aiTutor, size: 12, color: IBColor.accent)
                                Text("连底图讲")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(IBColor.accent)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("html.lasso.teachWithBackdrop")
                    }

                    Button("删除") { controller.deleteLassoSelection() }
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                        .buttonStyle(.plain)

                    Button {
                        controller.clearLassoSelection()
                    } label: {
                        InkBridgeIcon(.close, size: 13, color: IBColor.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .ibLiquidGlass(in: Capsule())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 40 { lassoFloatingBarWidth = width }
            }
            .position(x: clampedX, y: targetY)
            .opacity(lasso.screenBounds.intersects(CGRect(origin: .zero, size: geo.size)) ? 1 : 0)
            .allowsHitTesting(lasso.screenBounds.intersects(CGRect(origin: .zero, size: geo.size)))
            .transaction { $0.animation = nil }
        }
    }

    private func blankAreaContextBubble(_ request: CanvasContextMenuRequest) -> some View {
        let canPaste = UIPasteboard.general.hasImages || UIPasteboard.general.hasStrings
        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { controller.dismissContextMenu() }

            HStack(spacing: 4) {
                ForEach(CanvasQuickContextAction.allCases, id: \.self) { action in
                    let isPaste = (action == .paste)
                    Button {
                        if isPaste {
                            InkBridgeDiagnosticLogger.shared.log(.canvas, action: "html_blank_paste")
                        }
                        controller.performQuickContextAction(action)
                    } label: {
                        Text(action.displayName)
                            .font(isPaste ? .system(size: 12.5, weight: .semibold) : IBFont.caption)
                            .foregroundStyle(
                                action == .clearCurrentLayer
                                    ? IBColor.danger
                                    : (isPaste ? (canPaste ? IBColor.accent : IBColor.textDisabled) : IBColor.textPrimary)
                            )
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                    }
                    .buttonStyle(.plain)
                    .disabled(isPaste && !canPaste)
                    .accessibilityIdentifier(isPaste ? "html.blank.context.paste" : "html.blank.context.\(action.rawValue)")
                }
            }
            .padding(.horizontal, 4)
            .ibLiquidGlass(in: Capsule())
            .position(x: min(max(180, request.screenPoint.x), max(180, stageWidth - 180)), y: max(54, request.screenPoint.y - 34))
        }
    }

    @ViewBuilder
    private func selectedImageFloatingBar(_ selection: HTMLCanvasImageSelectionSnapshot) -> some View {
        GeometryReader { geo in
            let item = selection.item
            let w = max(geo.size.width, 360)
            let h = max(geo.size.height, 320)
            let barHalfW: CGFloat = selection.isCropping ? 120 : 186
            let centerX = min(max(selection.screenBounds.midX, barHalfW + 14), max(barHalfW + 14, w - barHalfW - 14))
            let preferredY = selection.screenBounds.minY > activeTopChromeHeight + 62
                ? selection.screenBounds.minY - 28
                : selection.screenBounds.midY
            let clampedY = min(max(preferredY, activeTopChromeHeight + 52), h - 86)

            let menuW: CGFloat = 192
            let menuH: CGFloat = 266
            let menuHalfW = menuW * 0.5
            let menuHalfH = menuH * 0.5
            let menuMinY = activeTopChromeHeight + menuHalfH + 10
            let menuMaxY = max(menuMinY, h - menuHalfH - 12)
            let aboveCandidateY = clampedY - 26 - menuHalfH
            let belowCandidateY = clampedY + 26 + menuHalfH
            let rawMenuY = (aboveCandidateY >= menuMinY) ? aboveCandidateY : min(belowCandidateY, menuMaxY)
            let menuY = min(max(rawMenuY, menuMinY), menuMaxY)
            let menuX = min(max(centerX + 82, menuHalfW + 12), max(menuHalfW + 12, w - menuHalfW - 12))

            let subW: CGFloat = 184
            let subH: CGFloat = 124
            let subHalfW = subW * 0.5
            let subHalfH = subH * 0.5
            let rightSubX = menuX + menuHalfW + subHalfW + 8
            let leftSubX = menuX - menuHalfW - subHalfW - 8
            let subX: CGFloat = {
                if rightSubX + subHalfW <= w - 8 { return rightSubX }
                if leftSubX - subHalfW >= 8 { return leftSubX }
                return min(max(menuX, subHalfW + 8), max(subHalfW + 8, w - subHalfW - 8))
            }()
            let subMinY = activeTopChromeHeight + subHalfH + 10
            let subMaxY = max(subMinY, h - subHalfH - 12)
            // 对齐主菜单底部「格式」行，若水平无法左右并列则紧贴主菜单上方/下方
            let overlapsHorizontally = abs(subX - menuX) < (menuHalfW + subHalfW - 4)
            let rawSubY = overlapsHorizontally
                ? ((menuY + menuHalfH + 8 + subHalfH <= subMaxY) ? (menuY + menuHalfH + 8 + subHalfH) : (menuY - menuHalfH - 8 - subHalfH))
                : (menuY + menuHalfH - subHalfH)
            let subY = min(max(rawSubY, subMinY), subMaxY)

            ZStack(alignment: .topLeading) {
                if showImageMoreMenu {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        .zIndex(0)
                }

                // 主深色磨砂悬浮操作胶囊
                HStack(spacing: 4) {
                    if selection.isCropping {
                        Button {
                            controller.resetSelectedImageCrop()
                        } label: {
                            Text("重置裁剪")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Rectangle().fill(Color.white.opacity(0.22)).frame(width: 1, height: 16)

                        Button {
                            controller.toggleSelectedImageCropping()
                        } label: {
                            Text("完成裁剪")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Capsule().fill(IBColor.accent))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        imageActionVectorButton(kind: .crop, label: "裁剪") {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            controller.toggleSelectedImageCropping()
                        }
                        imageActionVectorButton(kind: .duplicate, label: "复制副本") {
                            controller.duplicateSelectedImage()
                        }
                        imageActionVectorButton(kind: .cut, label: "剪切") {
                            controller.cutSelectedImage()
                        }
                        imageActionVectorButton(kind: .copy, label: "拷贝") {
                            controller.copySelectedImage()
                        }
                        imageActionVectorButton(kind: item.isLocked ? .lockClosed : .lockOpen, label: item.isLocked ? "解锁" : "锁定") {
                            controller.toggleSelectedImageLock()
                        }
                        imageActionVectorButton(kind: .bringForward, label: "上移一层", disabled: !selection.canBringForward) {
                            controller.bringSelectedImageForward()
                        }
                        imageActionVectorButton(kind: .sendBackward, label: "下移一层", disabled: !selection.canSendBackward) {
                            controller.sendSelectedImageBackward()
                        }
                        imageActionVectorButton(kind: .trash, label: "删除", tint: Color(red: 1.0, green: 0.36, blue: 0.36)) {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            controller.deleteSelectedImage()
                        }
                        imageActionVectorButton(kind: .more, label: "更多操作") {
                            withAnimation(IBMotion.easeFast) {
                                showImageMoreMenu.toggle()
                                if !showImageMoreMenu { showImageFormatSubmenu = false }
                            }
                        }
                        .accessibilityIdentifier("html.image.actionBar.more")
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 40)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(white: 0.16, opacity: 0.90))
                        .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.75))
                )
                .shadow(color: Color.black.opacity(0.24), radius: 14, y: 6)
                .position(x: centerX, y: clampedY)
                .zIndex(1)
                .accessibilityIdentifier("html.image.actionBar")

                if showImageMoreMenu && !selection.isCropping {
                    VStack(alignment: .leading, spacing: 2) {
                        imageMoreMenuRow(kind: .inkStamp, title: "转换为墨印") {
                            controller.toggleSelectedImageInkStamp()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        .accessibilityIdentifier("html.image.more.inkStamp")

                        imageMoreMenuRow(kind: .flipHorizontal, title: "水平翻转") {
                            controller.flipSelectedImageHorizontal()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        imageMoreMenuRow(kind: .flipVertical, title: "垂直翻转") {
                            controller.flipSelectedImageVertical()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        imageMoreMenuRow(kind: .fitPage, title: "适合页面") {
                            controller.fitSelectedImageToPage()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        .accessibilityIdentifier("html.image.more.fitPage")

                        imageMoreMenuRow(kind: .sendToBack, title: "置于底层") {
                            controller.sendSelectedImageToBack()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        imageMoreMenuRow(kind: .bringToFront, title: "置于顶层") {
                            controller.bringSelectedImageToFront()
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                        Divider().background(Color.white.opacity(0.18)).padding(.vertical, 2)

                        Button {
                            withAnimation(IBMotion.easeFast) {
                                showImageFormatSubmenu.toggle()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                HTMLImageMenuVectorIcon(kind: .format)
                                    .frame(width: 16, height: 16)
                                    .foregroundStyle(Color.white.opacity(0.88))
                                Text("格式")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Color.white)
                                Spacer(minLength: 8)
                                HTMLImageMenuVectorIcon(kind: .chevronRight)
                                    .frame(width: 10, height: 10)
                                    .foregroundStyle(Color.white.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(showImageFormatSubmenu ? Color.white.opacity(0.16) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("html.image.more.format")
                    }
                    .padding(8)
                    .frame(width: menuW)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(white: 0.22, opacity: 0.94))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.75))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture {}
                    .shadow(color: Color.black.opacity(0.28), radius: 18, y: 8)
                    .position(x: menuX, y: menuY)
                    .zIndex(2)
                    .accessibilityIdentifier("html.image.moreMenu")

                    if showImageFormatSubmenu {
                        VStack(alignment: .leading, spacing: 2) {
                            imageMoreMenuRow(
                                kind: .textWrap,
                                title: item.textWrapEnabled ? "停用文本绕排" : "启用文本绕排",
                                isActive: item.textWrapEnabled
                            ) {
                                controller.toggleSelectedImageTextWrap()
                                showImageMoreMenu = false
                                showImageFormatSubmenu = false
                            }
                            .accessibilityIdentifier("html.image.format.textWrap")

                            imageMoreMenuRow(
                                kind: item.isRoundedCorners ? .squareCorners : .roundedCorners,
                                title: item.isRoundedCorners ? "方角" : "圆角",
                                isActive: item.isRoundedCorners
                            ) {
                                controller.toggleSelectedImageRoundedCorners()
                                showImageMoreMenu = false
                                showImageFormatSubmenu = false
                            }
                            .accessibilityIdentifier("html.image.format.corners")

                            imageMoreMenuRow(
                                kind: .caption,
                                title: item.captionEnabled ? "停用说明文字" : "启用说明文字",
                                isActive: item.captionEnabled
                            ) {
                                if item.captionEnabled {
                                    controller.toggleSelectedImageCaption()
                                } else {
                                    controller.toggleSelectedImageCaption()
                                    imageCaptionDraft = item.captionText
                                    showImageCaptionAlert = true
                                }
                                showImageMoreMenu = false
                                showImageFormatSubmenu = false
                            }
                            .accessibilityIdentifier("html.image.format.caption")
                        }
                        .padding(8)
                        .frame(width: subW)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(white: 0.22, opacity: 0.96))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.75))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onTapGesture {}
                        .shadow(color: Color.black.opacity(0.30), radius: 16, y: 8)
                        .position(x: subX, y: subY)
                        .zIndex(3)
                        .accessibilityIdentifier("html.image.formatSubmenu")
                    }
                }
            }
        }
    }

    private func imageActionVectorButton(
        kind: HTMLImageMenuVectorIcon.Kind,
        label: String,
        tint: Color = .white,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HTMLImageMenuVectorIcon(kind: kind)
                .frame(width: 15, height: 15)
                .foregroundStyle(disabled ? Color.white.opacity(0.32) : tint)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func imageMoreMenuRow(
        kind: HTMLImageMenuVectorIcon.Kind,
        title: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HTMLImageMenuVectorIcon(kind: kind)
                    .frame(width: 16, height: 16)
                    .foregroundStyle(Color.white.opacity(0.88))
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if isActive {
                    HTMLImageMenuVectorIcon(kind: .checkmark)
                        .frame(width: 12, height: 12)
                        .foregroundStyle(IBColor.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rectLassoStatusTitle(_ lasso: CanvasLassoSelectionSnapshot) -> String {
        if lasso.hasSelectedStrokes && lasso.selectedAnnotationCount > 0 {
            return "框选 · \(lasso.count) 笔 · \(lasso.selectedAnnotationCount) 批注"
        }
        if lasso.hasSelectedStrokes {
            return "框选 · \(lasso.count) 笔"
        }
        if lasso.selectedAnnotationCount > 0 {
            return "框选 · \(lasso.selectedAnnotationCount) 批注"
        }
        return "已框选区域"
    }

    private static let rulerAnglePresets: [Double] = [0, 30, 45, 60, 90, 120, 135, 150]

    private var rulerExactAngleInputOverlay: some View {
        ZStack {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    controller.dismissRulerAngleInput()
                }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    InkBridgeIcon(.ruler, size: 15, color: IBColor.accent)
                    Text("设置直尺角度")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(IBColor.textPrimary)
                    Spacer()
                    Button {
                        controller.dismissRulerAngleInput()
                    } label: {
                        InkBridgeIcon(.close, size: 13, color: IBColor.textTertiary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭角度输入")
                }

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        TextField("输入角度（如 22.5）", text: $rulerAngleDraftText)
                            .font(.system(size: 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(IBColor.textPrimary)
                            .keyboardType(.decimalPad)
                            .submitLabel(.done)
                            .focused($isRulerAngleFieldFocused)
                            .onSubmit { commitRulerAngleInput() }
                            .accessibilityIdentifier("html.ruler.angle.input")
                        Text("°")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(IBColor.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IBColor.bgCanvas.opacity(0.85))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(rulerAngleInputError == nil ? IBColor.line : IBColor.danger, lineWidth: 1)
                            )
                    )

                    Button("确定") {
                        commitRulerAngleInput()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.accent))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("html.ruler.angle.confirm")
                }

                if let error = rulerAngleInputError {
                    Text(error)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(Self.rulerAnglePresets, id: \.self) { preset in
                        let isActive = abs(InteractiveRulerView.normalizedDegrees(controller.rulerAngleDegrees) - preset) < 0.15
                        Button {
                            controller.setRulerAngleDegrees(preset)
                            controller.dismissRulerAngleInput()
                        } label: {
                            Text("\(Int(preset))°")
                                .font(.system(size: 12.5, weight: isActive ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(isActive ? Color.white : IBColor.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isActive ? IBColor.accent : IBColor.bgCanvas.opacity(0.7))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(isActive ? IBColor.accent : IBColor.line, lineWidth: 0.75)
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("html.ruler.angle.preset.\(Int(preset))")
                    }
                }
            }
            .padding(14)
            .frame(width: 296)
            .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("html.ruler.angle.popover")
        }
    }

    private func commitRulerAngleInput() {
        let cleaned = rulerAngleDraftText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "°", with: "")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "−", with: "-")
        guard let value = Double(cleaned), value.isFinite else {
            rulerAngleInputError = "请输入有效数字角度（如 30、22.5 或 -45）"
            return
        }
        rulerAngleInputError = nil
        controller.setRulerAngleDegrees(value)
        controller.dismissRulerAngleInput()
    }

    // MARK: - 工具交互与操作逻辑

    private func toggleFullscreenMode() {
        setFullscreenState(!isFullscreen, notifyWeb: true)
    }

    private func setFullscreenState(_ active: Bool, notifyWeb: Bool) {
        openStylePopoverTool = nil
        showProjectionBubble = false
        if isFullscreen != active {
            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                isFullscreen = active
            }
        }
        if notifyWeb {
            controller.syncFullscreenPresentation(active)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            controller.hostViewController?.refreshProjectionLayout()
        }
    }

    private func handleToolbarToolTap(_ tool: IBEditorTool) {
        showProjectionBubble = false
        applyToolbarToolSelection(tool, togglePopoverIfSame: true)
    }

    private func applyToolbarToolSelection(_ tool: IBEditorTool, togglePopoverIfSame: Bool) {
        if tool == .ruler {
            openStylePopoverTool = nil
            controller.toggleRuler()
            return
        }

        let alreadyActive = (mappedToolbarTool == tool)
        if alreadyActive && togglePopoverIfSame && tool.supportsStylePopover {
            withAnimation(IBMotion.easeFast) {
                openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
            }
            return
        }

        openStylePopoverTool = nil
        switch tool {
        case .text:
            controller.selectTool(.text)
        case .pen:
            controller.selectTool(.pen)
        case .pencil:
            controller.setBrushKind(.pencil)
        case .highlighter:
            controller.selectTool(.highlighter)
        case .eraser:
            controller.selectTool(.eraser)
        case .lasso:
            controller.selectTool(.lasso)
        case .tape:
            controller.selectTool(.tape)
        case .stickyNote:
            controller.selectTool(.stickyNote)
        case .laser:
            controller.selectTool(.laser)
        case .ruler:
            controller.toggleRuler()
        }
    }

    private func addCurrentBrushToFavorites() {
        var bar = coursewareStore.favoriteToolBar
        let slot = controller.brush.toFavoriteSlot(label: controller.brush.brushKind.fullChineseTitle)
        if bar.addSlot(slot) {
            coursewareStore.favoriteToolBar = bar
        }
    }

    private func buildHTMLSceneSummaries() -> [IBHTMLSceneSummaryItem] {
        let doc = coursewareStore.loadDocument(for: controller.item.id)
        return doc.layers.values
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { layer in
                IBHTMLSceneSummaryItem(
                    sceneKey: layer.sceneKey,
                    displayTitle: friendlySceneTitle(layer),
                    hasInk: !layer.drawingData.isEmpty,
                    tapeCount: layer.tapes.count,
                    textCount: layer.textBoxes.count,
                    aiCardCount: layer.pinnedAICards.count,
                    updatedAt: layer.updatedAt
                )
            }
    }

    private func friendlySceneTitle(_ layer: HTMLSceneLayerState) -> String {
        let sceneKey = layer.sceneKey
        if sceneKey == HTMLCoursewareDocument.defaultSceneKey { return "主课件页" }
        if sceneKey == controller.currentSceneKey && !controller.currentSceneTitle.isEmpty {
            return controller.currentSceneTitle
        }
        if let title = layer.sceneTitle, !title.isEmpty { return title }
        return sceneKey
            .replacingOccurrences(of: "draft:", with: "")
            .replacingOccurrences(of: "hash:", with: "")
            .replacingOccurrences(of: "nav:", with: "")
    }

    private func openExportSheet() {
        openStylePopoverTool = nil
        showProjectionBubble = false
        showingExportSheet = true
    }

    @MainActor
    private func performHTMLCoursewareExport(
        format: DocumentExportSheet.Format,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> [URL] {
        switch format {
        case .pdf:
            let ctx = controller.captureExportContext()
            let url = try await HTMLCoursewareExporter.exportPDF(
                item: controller.item,
                store: coursewareStore,
                liveWebView: ctx?.webView,
                liveDocument: ctx?.document,
                activeDrawingOverride: ctx?.activeDrawing,
                activeSceneKeyOverride: ctx?.activeSceneKey,
                scrollLayout: ctx?.scrollLayout,
                progress: progress
            )
            return [url]
        case .html:
            let ctx = controller.captureExportContext()
            let url = try await HTMLCoursewareExporter.exportHTML(
                item: controller.item,
                store: coursewareStore,
                liveWebView: ctx?.webView,
                liveDocument: ctx?.document,
                activeDrawingOverride: ctx?.activeDrawing,
                activeSceneKeyOverride: ctx?.activeSceneKey,
                progress: progress
            )
            return [url]
        case .snapshotPNG:
            await progress(0.3)
            guard let host = controller.hostViewController, let view = host.view,
                  let pngData = AIInkCaptureCoordinator.compositeNativeViewSnapshot(
                      sourceView: view,
                      captureViewportRect: view.bounds,
                      scale: 2.0
                  ) else {
                throw HTMLCoursewareExportError.pdfGenerationFailed("未能截取当前画面，请稍后重试。")
            }
            let url = try ExportFolder.make(.export) { directory in
                let file = directory.appending(path: NotebookExporter.fileName(controller.item.title, extension: "png"))
                try pngData.write(to: file, options: .atomic)
                return file
            }
            await progress(1.0)
            return [url]
        }
    }

    private func closeAICard() {
        aiCoordinator.closeConversationDrawer()
        aiCoordinator.clearResult()
    }

    private func attachLiveVoiceHTMLSurface() {
        liveVoice.attachHTML(
            controller: controller,
            structuredContextProvider: { [weak controller] in
                guard let controller,
                      let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
                    return nil
                }
                // 5ms 可见按钮/控件坐标扫描（零 OCR），让 Kimi k3.2-flash / DeepSeek 等非视觉模型也能精准点击与滑动
                return await delegate.captureFastHTMLInteractiveContext()
            }
        )
        liveVoice.onRequestEnterTeachingMode = { utterance, laserRect in
            guard UnifiedAIServiceStore.shared.bindings.teaching.isEnabled else { return }
            startTeachingFromHTMLVoiceHandoff(utterance: utterance, laserRect: laserRect)
        }
        liveVoice.onRequestStopTeachingMode = {
            lessonController.endSession()
            externalDisplay.clearLessonProjectionOverlay()
        }
        liveVoice.onProjectionAction = { command in
            let ext = externalDisplay
            var extra: [String: String] = [:]
            switch command.op {
            case .status:
                let modeStr = (ext.alignmentMode == .fullPage) ? "full_page" : "fit_to_projector_aspect"
                extra["connected"] = ext.isConnected ? "true" : "false"
                extra["showing"] = (controller.isPresentingExternal || isPreviewProjectionOn) ? "true" : "false"
                extra["standby_wallpaper"] = ext.isShowingStandbyWallpaper ? "true" : "false"
                extra["alignment_mode"] = modeStr
                if let badge = ext.externalAspectBadge { extra["aspect"] = badge }
                let detail: String
                if ext.isConnected {
                    detail = controller.isPresentingExternal ? "正在课件外接投屏（\(ext.externalAspectBadge ?? modeStr)）" : "外接屏已连接，当前为隐私待机壁纸"
                } else if isPreviewProjectionOn {
                    detail = "已开启本地投屏参考框预演"
                } else {
                    detail = "未连接外接显示器"
                }
                return (true, detail, extra)
            case .start:
                setHTMLProjectionActive(true)
                return (true, ext.isConnected ? "已开启课件外接投屏" : "未检测到外接屏，已开启 16:9 投屏预演框", extra)
            case .stop, .standbyWallpaper:
                if let host = controller.hostViewController {
                    ext.pauseAutomaticStart(for: host)
                }
                setHTMLProjectionActive(false)
                if ext.isConnected {
                    return (true, "已切换外接屏为隐私待机壁纸", ["standby_wallpaper": "true"])
                }
                return (true, "已关闭课件外接投屏", extra)
            case .setAlignment:
                let mode: ProjectionAlignmentMode = (command.alignmentMode == "full_page") ? .fullPage : .fitToProjectorAspect
                controller.setProjectionAlignmentMode(mode)
                return (true, mode == .fullPage ? "已切换为全页投屏模式" : "已切换为贴合投影仪比例模式", ["alignment_mode": mode == .fullPage ? "full_page" : "fit_to_projector_aspect"])
            case .fitGuide:
                _ = controller.fitToProjectionGuide()
                return (true, "已 1:1 贴合投屏对齐框", extra)
            case .toggleGuideOverlay:
                if let explicit = command.enabled {
                    ext.showAlignmentGuideOnIPad = explicit
                } else {
                    ext.showAlignmentGuideOnIPad.toggle()
                }
                return (true, ext.showAlignmentGuideOnIPad ? "已显示投屏参考框" : "已隐藏投屏参考框", extra)
            case .setPresentationMode:
                let enable = command.enabled ?? true
                setHTMLProjectionActive(enable)
                return (true, enable ? "已开启课件演示投屏" : "已退出演示投屏", extra)
            }
        }
        liveVoice.onHTMLLassoAction = { command, viewportBounds in
            guard let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) else {
                return (false, "HTML 画布代理尚未就绪", [:])
            }
            if command.op == .teach {
                guard UnifiedAIServiceStore.shared.bindings.teaching.isEnabled else {
                    return (false, "尚未启用实时 AI 讲题功能", [:])
                }
                let prep = await delegate.performHTMLLassoAction(command)
                let attachMode: LessonMaterialAttachMode = (command.attachMode == "ink_only") ? .inkOnly : .composite
                liveVoice.suspendForTeachingSession(windowID: lessonController.windowID)
                if let lasso = controller.lassoSelection {
                    startTeachingFromHTMLLasso(lasso, preferredMode: attachMode)
                    return (true, "已携套索选区进入实时 AI 讲题", prep.extra)
                }
                startTeachingFromHTMLVoiceHandoff(utterance: "", laserRect: command.bounds?.toRect(in: viewportBounds))
                return (true, "已进入实时 AI 讲题", prep.extra)
            }
            return await delegate.performHTMLLassoAction(command)
        }
    }

    // MARK: - 实时 AI 讲题集成（套索双图合成取材 + 结果卡直通 + 透明演示层 + 原层精准落盘）

    private var activeHTMLEditingLayerKey: String {
        Self.activeLayerKey(in: controller)
    }

    private static func activeLayerKey(in controller: HTMLCoursewareWorkspaceController) -> String {
        if let delegate = HTMLLiveInkCommitRegistry.shared.delegate(for: controller) {
            return delegate.activeHTMLSceneKey
        }
        return controller.isGlobalBlackboardActive
            ? HTMLCoursewareDocument.globalBlackboardSceneKey
            : controller.currentSceneKey
    }

    private var shouldShowHTMLCanvasLessonOverlay: Bool {
        let src = lessonController.state.source
        if src.kind == .blank { return true }
        guard src.courseID == controller.item.id.uuidString else { return false }
        if let expectedLayer = src.layerKey, !expectedLayer.isEmpty {
            return expectedLayer == activeHTMLEditingLayerKey
        }
        return true
    }

    @ViewBuilder
    private var embeddedHTMLLessonBoardLayer: some View {
        let panelWidth = min(max(stageWidth * 0.64, 340), min(stageWidth - 28, 780))
        let panelHeight = min(max(stageHeight * 0.66, 360), min(stageHeight - activeTopChromeHeight - 36, 620))

        if isLessonBoardExpanded {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Capsule()
                        .fill(IBColor.lineStrong)
                        .frame(width: 34, height: 4)
                    Spacer()
                    Button {
                        withAnimation(IBMotion.springBase) {
                            isLessonBoardExpanded = false
                        }
                    } label: {
                        Text("收起面板")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textSecondary)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Capsule().fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(IBColor.surfaceRaised)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .updating($lessonPanelLiveDrag) { value, state, _ in
                            state = value.translation
                        }
                        .onEnded { value in
                            lessonPanelOffset = CGSize(
                                width: min(max(lessonPanelOffset.width + value.translation.width, -stageWidth * 0.45), stageWidth * 0.45),
                                height: min(max(lessonPanelOffset.height + value.translation.height, -120), stageHeight * 0.45)
                            )
                        }
                )

                LessonBoardView(
                    controller: lessonController,
                    presentationMode: .embeddedPanel,
                    onClose: {
                        aiCoordinator.attachLessonCheckpointToActiveThread(
                            recordID: lessonController.activeRecordID,
                            summary: lessonController.state.source.summary
                        )
                        lessonController.endSession()
                        lessonPanelOffset = .zero
                    }
                )
            }
            .frame(width: panelWidth, height: panelHeight)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
            .ibShadow(.popover)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, (showPageDrawer && stageWidth >= 740) ? 316 : 16)
            .padding(.bottom, 16)
            .offset(
                x: lessonPanelOffset.width + lessonPanelLiveDrag.width,
                y: lessonPanelOffset.height + lessonPanelLiveDrag.height
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            HStack(spacing: 8) {
                InkBridgeIcon(.aiTutor, size: 14, color: IBColor.accent)
                Text(lessonController.statusMessage)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .leading)

                Button {
                    if lessonController.state.phase == .playing {
                        lessonController.pause()
                    } else {
                        lessonController.resume()
                    }
                } label: {
                    Text(lessonController.state.phase == .playing ? "暂停" : "继续")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IBColor.accent)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Capsule().fill(IBColor.accentSoft))
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(IBMotion.springBase) {
                        isLessonBoardExpanded = true
                    }
                } label: {
                    Text("展开讲题板")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IBColor.onAccent)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Capsule().fill(IBColor.accent))
                }
                .buttonStyle(.plain)

                Button {
                    lessonController.endSession()
                } label: {
                    InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .ibLiquidGlass(in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 18)
            .padding(.bottom, 18)
        }
    }

    private var teacherExternalProjectionLessonControls: some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.aiTutor, size: 13.5, color: IBColor.accent)
            Text("学生屏演示中")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textSecondary)

            Button {
                if lessonController.state.phase == .playing {
                    lessonController.pause()
                } else {
                    lessonController.resume()
                }
            } label: {
                Text(lessonController.state.phase == .playing ? "暂停" : "继续")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Capsule().fill(IBColor.accentSoft))
            }
            .buttonStyle(.plain)

            Button {
                lessonController.endSession()
                externalDisplay.clearLessonProjectionOverlay()
            } label: {
                Text("结束讲题")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Capsule().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .ibLiquidGlass(in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 12)
        .padding(.trailing, 14)
    }

    private func bindHTMLLessonCallbacks() {
        lessonController.onOpenAISettings = { [tab = $settingsInitialTab, show = $showSettingsSheet] in
            tab.wrappedValue = .aiTeaching
            show.wrappedValue = true
        }
        let windowID = lessonController.windowID
        lessonController.onSessionActiveChanged = { [weak liveVoice, weak externalDisplay] active in
            if active {
                liveVoice?.suspendForTeachingSession(windowID: windowID)
            } else {
                liveVoice?.resumeAfterTeachingSession(windowID: windowID)
                externalDisplay?.clearLessonProjectionOverlay()
            }
        }
        lessonController.onCommitSave = { [weak controller] payload in
            guard let controller else { return .failure(CancellationError()) }
            return await Self.commitHTMLLessonSave(payload, controller: controller)
        }
    }

    private func startTeachingFromHTMLPill() {
        bindHTMLLessonCallbacks()
        if let lasso = controller.lassoSelection {
            startTeachingFromHTMLLasso(lasso, preferredMode: .composite)
            return
        }
        Task { @MainActor in
            let draft = await captureHTMLViewportTeachingMaterial(preferredMode: .fullViewport, overrideViewportRect: nil, initialQuestion: nil)
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromHTMLLasso(
        _ lasso: CanvasLassoSelectionSnapshot,
        preferredMode: LessonMaterialAttachMode
    ) {
        if preferredMode == .composite {
            InkBridgeDiagnosticLogger.shared.log(
                .canvas,
                action: "html_lasso_teach_fullscreen_qa",
                detail: "mode=\(lasso.mode.rawValue) strokes=\(lasso.count)"
            )
            Task { @MainActor in
                if let composite = await controller.captureLassoCompositeImage() {
                    pendingFullScreenQALaunch = FullScreenQALaunch(image: composite)
                    return
                }
                let draft = await captureHTMLLassoTeachingMaterial(lasso: lasso, preferredMode: .composite)
                if let data = draft.compositeImageData, let img = UIImage(data: data) {
                    pendingFullScreenQALaunch = FullScreenQALaunch(image: img)
                    return
                }
                bindHTMLLessonCallbacks()
                isLessonBoardExpanded = true
                lessonController.prepare(material: draft)
            }
            return
        }
        bindHTMLLessonCallbacks()
        Task { @MainActor in
            let draft = await captureHTMLLassoTeachingMaterial(lasso: lasso, preferredMode: preferredMode)
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromHTMLVoiceHandoff(utterance: String, laserRect: CGRect?) {
        bindHTMLLessonCallbacks()
        if let lasso = controller.lassoSelection {
            Task { @MainActor in
                var draft = await captureHTMLLassoTeachingMaterial(lasso: lasso, preferredMode: .composite)
                draft.initialQuestion = utterance
                isLessonBoardExpanded = true
                lessonController.prepare(material: draft)
            }
            return
        }
        Task { @MainActor in
            let draft = await captureHTMLViewportTeachingMaterial(
                preferredMode: laserRect != nil ? .composite : .fullViewport,
                overrideViewportRect: laserRect,
                initialQuestion: utterance
            )
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromHTMLAnalysisResult(_ result: AIAnalysisResult, startStepIndex: Int) {
        bindHTMLLessonCallbacks()
        let latest = aiCoordinator.latestResult
        let steps = buildReusableTeachingSteps(from: result, startStepIndex: startStepIndex)
        let summary = buildReusableSummary(from: result)
        let source = LessonSource(
            kind: .history,
            courseID: controller.item.id.uuidString,
            sceneKey: controller.lastWebSceneKey,
            layerKey: activeHTMLEditingLayerKey,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500)
        )
        let initialQ: String? = (result.intent == .grade && steps.isEmpty)
            ? "请结合批改反馈讲解这道题的错因与正确做法。"
            : nil
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: latest?.snapshotPNGData,
            preferredMode: .composite,
            existingResultSteps: steps,
            existingSummary: summary,
            initialQuestion: initialQ,
            initialGeometrySpec: result.plotSpec?.geometrySpec
        )
        closeAICard()
        isLessonBoardExpanded = true
        lessonController.prepare(material: draft, skipConfirmation: !steps.isEmpty)
    }

    private func startTeachingFromHTMLAsset(result: AIAnalysisResult, asset: AIStandaloneAsset) {
        bindHTMLLessonCallbacks()
        let latest = aiCoordinator.latestResult
        let summary = asset.title.isEmpty ? buildReusableSummary(from: result) : asset.title
        let source = LessonSource(
            kind: .pinnedCard,
            courseID: controller.item.id.uuidString,
            sceneKey: controller.lastWebSceneKey,
            layerKey: activeHTMLEditingLayerKey,
            cardID: asset.id,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500)
        )
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: latest?.snapshotPNGData,
            preferredMode: .composite,
            existingResultSteps: result.steps,
            existingSummary: summary,
            initialQuestion: "请结合这张图讲解关键结论与推理过程。",
            initialGeometrySpec: asset.geometrySpec ?? result.plotSpec?.geometrySpec
        )
        closeAICard()
        isLessonBoardExpanded = true
        lessonController.prepare(material: draft, skipConfirmation: !result.steps.isEmpty)
    }

    private func startTeachingFromHTMLHistoryThread(_ thread: NoteAIConversationThread) {
        bindHTMLLessonCallbacks()
        guard let turn = thread.turns.last else { return }
        if let recordID = turn.lessonRecordID {
            closeAICard()
            isLessonBoardExpanded = true
            lessonController.restoreFromHistory(recordID: recordID)
            return
        }
        let snapshotData = aiCoordinator.loadPersistedSnapshotData(for: turn)
        let steps = buildReusableTeachingSteps(from: turn.analysisResult, startStepIndex: 0)
        let summary = buildReusableSummary(from: turn.analysisResult)
        let source = LessonSource(
            kind: .history,
            courseID: controller.item.id.uuidString,
            sceneKey: turn.anchor?.sceneKey ?? controller.lastWebSceneKey,
            layerKey: turn.anchor?.layerKey ?? activeHTMLEditingLayerKey,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500)
        )
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: snapshotData,
            preferredMode: .composite,
            existingResultSteps: steps,
            existingSummary: summary,
            initialGeometrySpec: turn.analysisResult.plotSpec?.geometrySpec
        )
        closeAICard()
        isLessonBoardExpanded = true
        lessonController.prepare(material: draft, skipConfirmation: !steps.isEmpty)
    }

    /// 完整复合取材：同时抓取（a）套索手写 `inkOnlyImageData`、（b）外扩干净 HTML 页面区域 `backdropImageData`、（c）精准对齐合成图 `compositeImageData`、（d）完整视口 `fullViewportImageData`。
    private func captureHTMLLassoTeachingMaterial(
        lasso: CanvasLassoSelectionSnapshot,
        preferredMode: LessonMaterialAttachMode
    ) async -> LessonMaterialDraft {
        let host = controller.hostViewController
        let viewportBounds = host?.htmlViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
        let expandedRect: CGRect
        if lasso.isRegionSelection {
            // 方形框选：尊重用户精确框选的题目区域边界，避免外扩误带相邻题干
            expandedRect = lasso.screenBounds.intersection(viewportBounds)
        } else {
            expandedRect = lasso.screenBounds
                .insetBy(dx: -44, dy: -36)
                .intersection(viewportBounds)
        }
        let effectiveCropViewport = (expandedRect.isNull || expandedRect.width < 20 || expandedRect.height < 20)
            ? viewportBounds
            : expandedRect

        // (a) 仅套索选中的手写笔迹图（方形框选 0 笔迹时安全为 nil）
        let inkOnlyData: Data? = {
            guard lasso.hasSelectedStrokes else { return nil }
            let lassoContentRect = aiCoordinator.viewportToContentRectConverter?(lasso.screenBounds.insetBy(dx: -6, dy: -6))
                ?? lasso.screenBounds
            if let src = aiCoordinator.sourceProvider?(lassoContentRect) {
                return AILassoCapture(sources: [src], viewportRect: lasso.screenBounds).imageData()
            }
            return nil
        }()

        // (c) 完整合成图（复用 AIInkCaptureCoordinator.compositeHTMLSnapshot：HTML + 贴卡 + 文本 + 胶带 + 对齐手写笔迹）
        let compositeCaptured = await aiCoordinator.captureMaterialOnly(
            viewportRect: effectiveCropViewport,
            highlightPolygon: nil,
            includeStructuredContext: true
        )

        // (b) 套索外扩区域对应的干净 HTML 课件页面区域截图（不含手写笔迹）
        let cleanBackdropData: Data? = await captureCleanHTMLBackdropSnapshot(
            inViewportRect: effectiveCropViewport,
            hostViewController: host
        ) ?? compositeCaptured.imageData

        // (d) 当前完整视口截图
        let fullViewportCaptured = await aiCoordinator.captureMaterialOnly(
            viewportRect: viewportBounds,
            highlightPolygon: nil,
            includeStructuredContext: false
        )
        let fullViewportData: Data?
        if let raw = fullViewportCaptured.imageData {
            fullViewportData = raw
        } else {
            fullViewportData = await host?.captureHTMLPureViewportImage()?.pngData()
        }

        let contentRect = compositeCaptured.captureRectInContent
        let frozenSource = buildFrozenHTMLSource(
            kind: preferredMode == .inkOnly ? .htmlLassoInkOnly : .htmlLassoWithBackdrop,
            viewportCrop: effectiveCropViewport,
            contentCrop: contentRect,
            imageData: compositeCaptured.imageData ?? cleanBackdropData ?? inkOnlyData,
            ocrText: compositeCaptured.structuredContext
        )

        return LessonMaterialDraft(
            source: frozenSource,
            compositeImageData: compositeCaptured.imageData,
            inkOnlyImageData: inkOnlyData,
            backdropImageData: cleanBackdropData,
            fullViewportImageData: fullViewportData,
            preferredMode: preferredMode,
            existingSummary: frozenSource.summary
        )
    }

    private func captureHTMLViewportTeachingMaterial(
        preferredMode: LessonMaterialAttachMode,
        overrideViewportRect: CGRect?,
        initialQuestion: String?
    ) async -> LessonMaterialDraft {
        let host = controller.hostViewController
        let viewportBounds = host?.htmlViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
        let targetRect: CGRect
        if let overrideViewportRect, !overrideViewportRect.isEmpty {
            let expanded = overrideViewportRect.insetBy(dx: -36, dy: -28).intersection(viewportBounds)
            targetRect = (expanded.isNull || expanded.width < 40 || expanded.height < 40) ? viewportBounds : expanded
        } else {
            targetRect = viewportBounds
        }

        let captured = await aiCoordinator.captureMaterialOnly(
            viewportRect: targetRect,
            highlightPolygon: nil,
            includeStructuredContext: true
        )
        let fullData: Data?
        if targetRect == viewportBounds {
            fullData = captured.imageData
        } else {
            fullData = await aiCoordinator.captureMaterialOnly(
                viewportRect: viewportBounds,
                highlightPolygon: nil,
                includeStructuredContext: false
            ).imageData
        }
        let backdropData = await captureCleanHTMLBackdropSnapshot(inViewportRect: targetRect, hostViewController: host)
            ?? captured.imageData

        let source = buildFrozenHTMLSource(
            kind: .htmlFullViewport,
            viewportCrop: targetRect,
            contentCrop: captured.captureRectInContent,
            imageData: captured.imageData ?? fullData,
            ocrText: captured.structuredContext
        )
        return LessonMaterialDraft(
            source: source,
            compositeImageData: captured.imageData,
            inkOnlyImageData: nil,
            backdropImageData: backdropData,
            fullViewportImageData: fullData ?? captured.imageData,
            preferredMode: preferredMode,
            existingSummary: source.summary,
            initialQuestion: initialQuestion
        )
    }

    private func captureCleanHTMLBackdropSnapshot(
        inViewportRect viewportRect: CGRect,
        hostViewController: HTMLCoursewareViewController?
    ) async -> Data? {
        guard let hostView = hostViewController?.view,
              let courseWebView = Self.findPrimaryCoursewareWebView(in: hostView) else {
            return nil
        }
        let localRect = courseWebView.convert(viewportRect, from: hostView).intersection(courseWebView.bounds)
        guard !localRect.isNull, localRect.width >= 8, localRect.height >= 8 else { return nil }
        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = localRect
        snapConfig.afterScreenUpdates = false
        snapConfig.snapshotWidth = NSNumber(value: Double(min(localRect.width * 2.0, 1800)))
        guard let image = try? await courseWebView.takeSnapshot(configuration: snapConfig) else {
            return nil
        }
        return image.pngData()
    }

    private static func findPrimaryCoursewareWebView(in root: UIView) -> WKWebView? {
        var queue: [UIView] = [root]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if current is PinnedAICardOverlayView || current is PinnedAICardLayerView {
                continue
            }
            if let webView = current as? WKWebView {
                return webView
            }
            queue.append(contentsOf: current.subviews)
        }
        return nil
    }

    private func buildFrozenHTMLSource(
        kind: LessonSourceKind,
        viewportCrop: CGRect,
        contentCrop: CGRect,
        imageData: Data?,
        ocrText: String?
    ) -> LessonSource {
        lessonSourceRevisionCounter += 1
        let rev = lessonSourceRevisionCounter
        let webScene = controller.lastWebSceneKey
        let layerKey = activeHTMLEditingLayerKey
        let containerID = controller.viewportGeometrySignature ?? controller.currentSceneKey
        let safeContentCrop = (contentCrop.width > 4 && contentCrop.height > 4) ? contentCrop : viewportCrop
        let contentLessonRect = LessonRect(
            x: Double(safeContentCrop.minX),
            y: Double(safeContentCrop.minY),
            width: Double(safeContentCrop.width),
            height: Double(safeContentCrop.height)
        )
        let imgSize: LessonSize = {
            if let data = imageData, let img = UIImage(data: data), img.size.width > 1, img.size.height > 1 {
                return LessonSize(width: Double(img.size.width), height: Double(img.size.height))
            }
            return LessonSize(width: max(1, Double(viewportCrop.width)), height: max(1, Double(viewportCrop.height)))
        }()
        let boardContentFrame = LessonRect(x: 24, y: 24, width: 502, height: 500)
        let letterbox = LessonLetterboxMapping(imageSize: imgSize, contentFrame: boardContentFrame)

        let sx = Double(viewportCrop.width) / max(Double(safeContentCrop.width), 1e-6)
        let sy = Double(viewportCrop.height) / max(Double(safeContentCrop.height), 1e-6)
        let tx = Double(viewportCrop.minX) - Double(safeContentCrop.minX) * sx
        let ty = Double(viewportCrop.minY) - Double(safeContentCrop.minY) * sy
        let sourceToVP = LessonAffineTransform2D(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)

        let transform = LessonTransform(
            sourceRevision: rev,
            sourceSpace: .htmlContent,
            sourceCropRect: contentLessonRect,
            sourcePlacementTransform: .identity,
            boardLetterbox: letterbox,
            sourceToViewport: sourceToVP,
            htmlSceneKey: webScene,
            htmlLayerKey: layerKey,
            htmlContainerID: containerID
        )
        let titlePiece = controller.currentSceneTitle.isEmpty ? controller.item.title : "\(controller.item.title) · \(controller.currentSceneTitle)"
        return LessonSource(
            kind: kind,
            courseID: controller.item.id.uuidString,
            sceneKey: webScene,
            layerKey: layerKey,
            containerID: containerID,
            crop: contentLessonRect,
            transform: transform,
            sourceRevision: rev,
            summary: titlePiece,
            ocrText: ocrText,
            sourceImagePosition: letterbox.fittedImageRect
        )
    }

    private func buildReusableTeachingSteps(from result: AIAnalysisResult, startStepIndex: Int) -> [AISolutionStep] {
        if !result.steps.isEmpty {
            let safeStart = max(0, min(startStepIndex, result.steps.count - 1))
            return Array(result.steps[safeStart...])
        }
        if result.intent == .grade, let grading = result.grading, !grading.lineChecks.isEmpty {
            let errorFirst = grading.lineChecks.filter { $0.status != .correct }
            let targetLines = errorFirst.isEmpty ? grading.lineChecks : errorFirst
            return targetLines.prefix(6).map { line in
                let exp = line.diagnosis.isEmpty ? "检查第 \(line.stepIndex) 步推导过程。" : line.diagnosis
                let latex = line.correctionLatex.isEmpty ? line.originalLatex : line.correctionLatex
                return AISolutionStep(title: "第 \(line.stepIndex) 步错因", latex: latex, explanation: exp)
            }
        }
        return []
    }

    private func buildReusableSummary(from result: AIAnalysisResult) -> String {
        let sum = result.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sum.isEmpty { return sum }
        let rec = result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rec.isEmpty { return rec }
        return controller.item.title
    }

    /// 讲题「保留」落盘回调：严格校验原场景与原图层，切层后拒绝旧保存！
    private static func commitHTMLLessonSave(
        _ payload: LessonSavePayload, controller: HTMLCoursewareWorkspaceController
    ) async -> Result<String, Error> {
        let aiCoordinator = controller.aiCoordinator
        guard let host = controller.hostViewController else {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 1, userInfo: [NSLocalizedDescriptionKey: "当前 HTML 课件宿主未就绪，请重试。"]))
        }
        let targetSource = payload.targetSource
        if let expectedCourse = targetSource.courseID, expectedCourse != controller.item.id.uuidString {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 2, userInfo: [NSLocalizedDescriptionKey: "已切换至其他课件，已拒绝写入旧讲题内容。"]))
        }

        let currentLayerKey = activeLayerKey(in: controller)
        if let expectedLayer = targetSource.layerKey, !expectedLayer.isEmpty, expectedLayer != currentLayerKey {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 3, userInfo: [NSLocalizedDescriptionKey: "当前图层已切换，为避免写错章节已拒绝旧保存；请切回原图层后再保留。"]))
        }

        switch payload.mode {
        case .editableInk:
            guard !payload.boardStrokes.isEmpty else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 4, userInfo: [NSLocalizedDescriptionKey: "当前没有可保留的新增讲题笔迹。"]))
            }
            let targetSceneKey = targetSource.layerKey ?? currentLayerKey
            let transform = targetSource.transform
            let fallbackOrigin = host.convertHTMLViewportPointToContent(CGPoint(x: 64, y: 120))
            let pkStrokes = Self.buildPKStrokesFromLessonPayload(
                polylines: payload.boardStrokes,
                colorsHex: payload.strokeColorsHex,
                mapPoint: { boardPt in
                    if let t = transform,
                       let contentPt = t.convert(LessonPoint(x: Double(boardPt.x), y: Double(boardPt.y)), from: .board550, to: .htmlContent) {
                        return CGPoint(x: contentPt.x, y: contentPt.y)
                    }
                    return CGPoint(x: fallbackOrigin.x + boardPt.x * 0.85, y: fallbackOrigin.y + boardPt.y * 0.85)
                }
            )
            guard !pkStrokes.isEmpty else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 5, userInfo: [NSLocalizedDescriptionKey: "笔迹转换结果为空，请重试。"]))
            }
            guard activeLayerKey(in: controller) == targetSceneKey else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 6, userInfo: [NSLocalizedDescriptionKey: "图层在写入前已切换，已安全取消保存。"]))
            }
            let ok = host.commitAIHTMLStrokes(pkStrokes, targetSceneKey: targetSceneKey, actionName: "保留 AI 讲题笔迹")
            return ok
                ? .success("已保留 \(pkStrokes.count) 条可编辑讲题笔迹到当前图层")
                : .failure(NSError(domain: "InkBridge.LessonSave", code: 7, userInfo: [NSLocalizedDescriptionKey: "写入图层笔迹失败，请重试。"]))

        case .pinnedDynamicGeometry:
            guard let spec = payload.geometrySpec else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 8, userInfo: [NSLocalizedDescriptionKey: "当前讲解不含可保留的动态二维几何构造。"]))
            }
            let state = payload.geometryState ?? spec.makeInitialState()
            let evalResult = GeometryEvaluator.evaluate(spec: spec, state: state)
            guard case .success(let evaluation) = evalResult else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 9, userInfo: [NSLocalizedDescriptionKey: "动态几何状态校验未通过，请重试。"]))
            }
            let title = payload.title.isEmpty ? (spec.title ?? "动态几何图") : payload.title
            let staticSVG = GeometryStaticSVGRenderer.renderSVG(evaluation: evaluation, width: 440, height: 320, theme: aiCoordinator.activeCardTheme)
            let cardID = UUID()
            let html = GeometryRuntimeTemplate.renderStandaloneHTML(
                evaluation: evaluation,
                title: title,
                assetPaths: AIMathCardAssetPaths.appBundle,
                theme: aiCoordinator.activeCardTheme,
                cardID: cardID.uuidString
            )
            let targetRect = preferredHTMLCardContentRect(from: targetSource, width: 440, height: 320, host: host)
            let plotSpec = AIPlotSpec(title: title, geometrySpec: spec)
            let card = PinnedAICard(
                id: cardID,
                rect: targetRect,
                title: title,
                recognizedExpressionLatex: payload.summary,
                finalAnswerLatex: "",
                renderedHTML: html,
                isCollapsed: false,
                createdAt: Date(),
                displayMode: .standaloneAsset,
                assetKind: AIStandaloneAssetKind.geometry.rawValue,
                plotSpec: plotSpec,
                cardTheme: aiCoordinator.activeCardTheme,
                geometrySpec: spec,
                geometryState: state,
                geometryStaticSVG: staticSVG
            )
            host.upsertPinnedAICard(card)
            return .success("已将离线动态二维几何图卡贴入当前课件图层")

        case .boardSnapshotImage, .newNotebook:
            guard let pngData = payload.snapshotPNGData, !pngData.isEmpty else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 10, userInfo: [NSLocalizedDescriptionKey: "生成讲题画面快照失败，请重试。"]))
            }
            let targetRect = preferredHTMLCardContentRect(from: targetSource, width: 440, height: 300, host: host)
            let dataURI = "data:image/png;base64,\(pngData.base64EncodedString())"
            let escapedTitle = payload.title
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            let html = """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
            <style>html,body{margin:0;padding:0;width:100%;height:100%;background:#FFFDF8;display:flex;align-items:center;justify-content:center;overflow:hidden;}img{max-width:100%;max-height:100%;object-fit:contain;display:block;}</style>
            </head><body><img src="\(dataURI)" alt="\(escapedTitle)"></body></html>
            """
            let card = PinnedAICard(
                id: UUID(),
                rect: targetRect,
                title: payload.title.isEmpty ? "AI 讲题板书" : payload.title,
                recognizedExpressionLatex: payload.summary,
                finalAnswerLatex: "",
                renderedHTML: html,
                isCollapsed: false,
                createdAt: Date(),
                displayMode: .standaloneAsset,
                assetKind: AIStandaloneAssetKind.svgDiagram.rawValue,
                cardTheme: aiCoordinator.activeCardTheme,
                geometryStaticSVG: payload.staticSVG
            )
            host.upsertPinnedAICard(card)
            return .success("已将当前讲题静态画面贴入课件图层")
        }
    }

    private static func preferredHTMLCardContentRect(
        from source: LessonSource,
        width: CGFloat,
        height: CGFloat,
        host: HTMLCoursewareViewController
    ) -> CGRect {
        if let crop = source.crop, crop.isValidPositive {
            return CGRect(x: max(16, CGFloat(crop.x)), y: max(16, CGFloat(crop.y)), width: width, height: height)
        }
        let origin = host.convertHTMLViewportPointToContent(CGPoint(x: 64, y: 120))
        return CGRect(x: max(16, origin.x), y: max(16, origin.y), width: width, height: height)
    }

    private static func buildPKStrokesFromLessonPayload(
        polylines: [[CGPoint]],
        colorsHex: [String],
        mapPoint: (CGPoint) -> CGPoint
    ) -> [PKStroke] {
        var result: [PKStroke] = []
        let now = Date()
        for (idx, poly) in polylines.enumerated() where poly.count >= 2 {
            let colorHex = colorsHex.indices.contains(idx) ? colorsHex[idx] : "#315FE7"
            let color = LessonSavePayloadBuilder.uiColor(hex: colorHex)
            let ink = PKInk(.pen, color: color)
            var controlPoints: [PKStrokePoint] = []
            for (ptIdx, rawPt) in poly.enumerated() {
                let mapped = mapPoint(rawPt)
                guard mapped.x.isFinite && mapped.y.isFinite else { continue }
                controlPoints.append(PKStrokePoint(
                    location: mapped,
                    timeOffset: TimeInterval(ptIdx) * 0.012,
                    size: CGSize(width: 2.8, height: 2.8),
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0,
                    altitude: .pi / 2
                ))
            }
            guard controlPoints.count >= 2 else { continue }
            let path = PKStrokePath(controlPoints: controlPoints, creationDate: now)
            result.append(PKStroke(ink: ink, path: path))
        }
        return result
    }

    private func bindHTMLAIConversationDocument() {
        let storageDir = coursewareStore.annotationsRootURL
            .appending(path: "ai_conversations", directoryHint: .isDirectory)
            .appending(path: controller.item.id.uuidString.lowercased(), directoryHint: .isDirectory)
        aiCoordinator.bindDocument(
            noteID: controller.item.id,
            kind: .htmlCourseware,
            storageDirectory: storageDir,
            onNavigateToAnchor: { [weak controller] anchor in
                controller?.navigateToSceneAnchor(anchor)
            }
        )
    }

    /// 全屏打开「AI 改课件」前先预缓存当前页合成画面与 DOM/笔迹结构，让开发 AI 直接看到网页上的红圈、箭头与手写修改批注。
    private func openHTMLCourseAuthoring() {
        openStylePopoverTool = nil
        Task { @MainActor in
            let provider = htmlCanvasProvider ?? HTMLCoursewareCanvasProvider(controller: controller)
            htmlCanvasProvider = provider
            await provider.precacheCurrentPage()
            authoring.edit(controller, in: coursewareStore, canvasProvider: provider)
        }
    }

    private func replaceHandwritingWithFormulaInHTML(_ asset: AIStandaloneAsset) {
        guard let latest = aiCoordinator.latestResult,
              controller.replaceLastAICaptureWithFormulaCard(asset, from: latest) != nil else {
            formulaReplacementFailed = true
            return
        }
        closeAICard()
    }

    private func pinStandaloneAssetToHTMLCanvas(analysisResult: AIAnalysisResult, asset: AIStandaloneAsset) {
        if let sessionResult = aiCoordinator.latestResult {
            _ = controller.pinStandaloneAIAsset(asset, from: sessionResult)
        } else {
            let width = max(240, CGFloat(asset.preferredWidth))
            let height = max(160, CGFloat(asset.preferredHeight))
            let defaultViewportRect = CGRect(x: 56, y: 120, width: width, height: height)
            let contentRect: CGRect
            if let converted = aiCoordinator.viewportToContentRectConverter?(defaultViewportRect) {
                contentRect = CGRect(x: converted.minX, y: converted.minY, width: width, height: height)
            } else {
                contentRect = defaultViewportRect
            }
            let resolvedGeoSpec = asset.geometrySpec ?? asset.plotSpec?.geometrySpec ?? analysisResult.plotSpec?.geometrySpec
            let resolvedGeoState = asset.geometryState ?? resolvedGeoSpec?.makeInitialState()
            let card = PinnedAICard(
                rect: contentRect,
                title: asset.title,
                recognizedExpressionLatex: asset.sourceLatex ?? analysisResult.recognizedExpression,
                finalAnswerLatex: analysisResult.finalAnswerLatex,
                renderedHTML: asset.renderedHTML,
                displayMode: .standaloneAsset,
                assetKind: asset.kind.rawValue,
                plotSpec: asset.plotSpec,
                parameterValues: asset.parameterValues ?? asset.plotSpec?.defaultParameterValues,
                cardTheme: aiCoordinator.activeCardTheme,
                geometrySpec: resolvedGeoSpec,
                geometryState: resolvedGeoState,
                geometryStaticSVG: asset.geometryStaticSVG
            )
            aiCoordinator.onPinCardRequested?(card)
        }
        closeAICard()
    }
}

/// HTML 贴图浮动栏、••• 菜单与格式子菜单专用纯自定义矢量路径图标（零 emoji，清晰对齐）。
private struct HTMLImageMenuVectorIcon: View {
    enum Kind {
        case crop, duplicate, cut, copy, lockClosed, lockOpen, bringForward, sendBackward, trash, more
        case inkStamp, flipHorizontal, flipVertical, fitPage, sendToBack, bringToFront
        case format, chevronRight, textWrap, roundedCorners, squareCorners, caption, checkmark
    }

    let kind: Kind

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let strokeStyle = StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)

            func stroke(_ path: Path, width: CGFloat = 1.45, opacity: Double = 1.0) {
                var ctx = context
                ctx.opacity = opacity
                ctx.stroke(
                    path,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
                )
            }
            func fill(_ path: Path, opacity: Double = 1.0) {
                var ctx = context
                ctx.opacity = opacity
                ctx.fill(path, with: .foreground)
            }

            switch kind {
            case .crop:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.28, y: h * 0.10))
                p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.72))
                p.addLine(to: CGPoint(x: w * 0.90, y: h * 0.72))
                p.move(to: CGPoint(x: w * 0.10, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.90))
                stroke(p)

            case .duplicate:
                stroke(Path(roundedRect: CGRect(x: w * 0.12, y: h * 0.12, width: w * 0.54, height: h * 0.54), cornerRadius: 2.2), opacity: 0.65)
                stroke(Path(roundedRect: CGRect(x: w * 0.34, y: h * 0.34, width: w * 0.54, height: h * 0.54), cornerRadius: 2.2))
                var plus = Path()
                plus.move(to: CGPoint(x: w * 0.61, y: h * 0.48))
                plus.addLine(to: CGPoint(x: w * 0.61, y: h * 0.74))
                plus.move(to: CGPoint(x: w * 0.48, y: h * 0.61))
                plus.addLine(to: CGPoint(x: w * 0.74, y: h * 0.61))
                stroke(plus, width: 1.3)

            case .cut:
                stroke(Path(ellipseIn: CGRect(x: w * 0.12, y: h * 0.16, width: w * 0.26, height: h * 0.26)))
                stroke(Path(ellipseIn: CGRect(x: w * 0.12, y: h * 0.58, width: w * 0.26, height: h * 0.26)))
                var blades = Path()
                blades.move(to: CGPoint(x: w * 0.35, y: h * 0.35))
                blades.addLine(to: CGPoint(x: w * 0.88, y: h * 0.76))
                blades.move(to: CGPoint(x: w * 0.35, y: h * 0.65))
                blades.addLine(to: CGPoint(x: w * 0.88, y: h * 0.24))
                stroke(blades)

            case .copy:
                stroke(Path(roundedRect: CGRect(x: w * 0.14, y: h * 0.26, width: w * 0.52, height: h * 0.62), cornerRadius: 2.0), opacity: 0.65)
                stroke(Path(roundedRect: CGRect(x: w * 0.34, y: h * 0.12, width: w * 0.52, height: h * 0.62), cornerRadius: 2.0))

            case .lockClosed:
                stroke(Path(roundedRect: CGRect(x: w * 0.20, y: h * 0.46, width: w * 0.60, height: h * 0.42), cornerRadius: 2.4))
                var shackle = Path()
                shackle.addArc(center: CGPoint(x: w * 0.50, y: h * 0.36), radius: w * 0.18, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                shackle.move(to: CGPoint(x: w * 0.32, y: h * 0.36))
                shackle.addLine(to: CGPoint(x: w * 0.32, y: h * 0.46))
                shackle.move(to: CGPoint(x: w * 0.68, y: h * 0.36))
                shackle.addLine(to: CGPoint(x: w * 0.68, y: h * 0.46))
                stroke(shackle)

            case .lockOpen:
                stroke(Path(roundedRect: CGRect(x: w * 0.20, y: h * 0.46, width: w * 0.60, height: h * 0.42), cornerRadius: 2.4))
                var shackle = Path()
                shackle.addArc(center: CGPoint(x: w * 0.52, y: h * 0.32), radius: w * 0.18, startAngle: .degrees(180), endAngle: .degrees(-20), clockwise: false)
                shackle.move(to: CGPoint(x: w * 0.34, y: h * 0.32))
                shackle.addLine(to: CGPoint(x: w * 0.34, y: h * 0.46))
                stroke(shackle)

            case .bringForward, .bringToFront:
                var top = Path()
                top.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                top.addLine(to: CGPoint(x: w * 0.88, y: h * 0.36))
                top.addLine(to: CGPoint(x: w * 0.50, y: h * 0.58))
                top.addLine(to: CGPoint(x: w * 0.12, y: h * 0.36))
                top.closeSubpath()
                fill(top, opacity: kind == .bringToFront ? 0.95 : 0.72)
                var bot = Path()
                bot.move(to: CGPoint(x: w * 0.16, y: h * 0.62))
                bot.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                bot.addLine(to: CGPoint(x: w * 0.84, y: h * 0.62))
                stroke(bot, opacity: 0.75)

            case .sendBackward, .sendToBack:
                var top = Path()
                top.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                top.addLine(to: CGPoint(x: w * 0.86, y: h * 0.35))
                top.addLine(to: CGPoint(x: w * 0.50, y: h * 0.56))
                top.addLine(to: CGPoint(x: w * 0.14, y: h * 0.35))
                top.closeSubpath()
                stroke(top, opacity: 0.7)
                var bot = Path()
                bot.move(to: CGPoint(x: w * 0.16, y: h * 0.60))
                bot.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                bot.addLine(to: CGPoint(x: w * 0.84, y: h * 0.60))
                stroke(bot, width: kind == .sendToBack ? 1.85 : 1.55)

            case .trash:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.16, y: h * 0.26))
                p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.26))
                p.move(to: CGPoint(x: w * 0.38, y: h * 0.26))
                p.addLine(to: CGPoint(x: w * 0.40, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.60, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.26))
                p.move(to: CGPoint(x: w * 0.26, y: h * 0.26))
                p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.70, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.26))
                stroke(p)

            case .more:
                let r = w * 0.085
                for cx in [w * 0.22, w * 0.50, w * 0.78] {
                    fill(Path(ellipseIn: CGRect(x: cx - r, y: h * 0.50 - r, width: r * 2, height: r * 2)))
                }

            case .inkStamp:
                var nib = Path()
                nib.move(to: CGPoint(x: w * 0.76, y: h * 0.14))
                nib.addLine(to: CGPoint(x: w * 0.86, y: h * 0.24))
                nib.addLine(to: CGPoint(x: w * 0.38, y: h * 0.72))
                nib.addLine(to: CGPoint(x: w * 0.18, y: h * 0.82))
                nib.addLine(to: CGPoint(x: w * 0.28, y: h * 0.62))
                nib.closeSubpath()
                stroke(nib)
                var wave = Path()
                wave.move(to: CGPoint(x: w * 0.16, y: h * 0.88))
                wave.addQuadCurve(to: CGPoint(x: w * 0.84, y: h * 0.86), control: CGPoint(x: w * 0.50, y: h * 0.78))
                stroke(wave, width: 1.35)

            case .flipHorizontal:
                var axis = Path()
                axis.move(to: CGPoint(x: w * 0.50, y: h * 0.12))
                axis.addLine(to: CGPoint(x: w * 0.50, y: h * 0.88))
                stroke(axis, width: 1.2, opacity: 0.6)
                var leftTri = Path()
                leftTri.move(to: CGPoint(x: w * 0.40, y: h * 0.22))
                leftTri.addLine(to: CGPoint(x: w * 0.12, y: h * 0.76))
                leftTri.addLine(to: CGPoint(x: w * 0.40, y: h * 0.76))
                leftTri.closeSubpath()
                fill(leftTri, opacity: 0.88)
                var rightTri = Path()
                rightTri.move(to: CGPoint(x: w * 0.60, y: h * 0.22))
                rightTri.addLine(to: CGPoint(x: w * 0.88, y: h * 0.76))
                rightTri.addLine(to: CGPoint(x: w * 0.60, y: h * 0.76))
                rightTri.closeSubpath()
                stroke(rightTri)

            case .flipVertical:
                var axis = Path()
                axis.move(to: CGPoint(x: w * 0.12, y: h * 0.50))
                axis.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
                stroke(axis, width: 1.2, opacity: 0.6)
                var topTri = Path()
                topTri.move(to: CGPoint(x: w * 0.22, y: h * 0.40))
                topTri.addLine(to: CGPoint(x: w * 0.76, y: h * 0.12))
                topTri.addLine(to: CGPoint(x: w * 0.76, y: h * 0.40))
                topTri.closeSubpath()
                fill(topTri, opacity: 0.88)
                var botTri = Path()
                botTri.move(to: CGPoint(x: w * 0.22, y: h * 0.60))
                botTri.addLine(to: CGPoint(x: w * 0.76, y: h * 0.88))
                botTri.addLine(to: CGPoint(x: w * 0.76, y: h * 0.60))
                botTri.closeSubpath()
                stroke(botTri)

            case .fitPage:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.40))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.40, y: h * 0.14))
                p.move(to: CGPoint(x: w * 0.60, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.40))
                p.move(to: CGPoint(x: w * 0.86, y: h * 0.60))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.60, y: h * 0.86))
                p.move(to: CGPoint(x: w * 0.40, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.86))
                p.addLine(to: CGPoint(x: w * 0.14, y: h * 0.60))
                stroke(p)

            case .format:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.28))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.28))
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.52))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.52))
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.76))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.76))
                stroke(p, opacity: 0.75)
                fill(Path(ellipseIn: CGRect(x: w * 0.26, y: h * 0.20, width: w * 0.16, height: h * 0.16)))
                fill(Path(ellipseIn: CGRect(x: w * 0.60, y: h * 0.44, width: w * 0.16, height: h * 0.16)))
                fill(Path(ellipseIn: CGRect(x: w * 0.34, y: h * 0.68, width: w * 0.16, height: h * 0.16)))

            case .chevronRight:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.32, y: h * 0.14))
                p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.32, y: h * 0.86))
                context.stroke(p, with: .foreground, style: strokeStyle)

            case .textWrap:
                stroke(Path(roundedRect: CGRect(x: w * 0.14, y: h * 0.34, width: w * 0.34, height: h * 0.32), cornerRadius: 1.5))
                var lines = Path()
                lines.move(to: CGPoint(x: w * 0.14, y: h * 0.18))
                lines.addLine(to: CGPoint(x: w * 0.86, y: h * 0.18))
                lines.move(to: CGPoint(x: w * 0.58, y: h * 0.40))
                lines.addLine(to: CGPoint(x: w * 0.86, y: h * 0.40))
                lines.move(to: CGPoint(x: w * 0.58, y: h * 0.60))
                lines.addLine(to: CGPoint(x: w * 0.86, y: h * 0.60))
                lines.move(to: CGPoint(x: w * 0.14, y: h * 0.82))
                lines.addLine(to: CGPoint(x: w * 0.86, y: h * 0.82))
                stroke(lines)

            case .roundedCorners:
                stroke(Path(roundedRect: CGRect(x: w * 0.16, y: h * 0.16, width: w * 0.68, height: h * 0.68), cornerRadius: w * 0.22))

            case .squareCorners:
                stroke(Path(CGRect(x: w * 0.16, y: h * 0.16, width: w * 0.68, height: h * 0.68)))

            case .caption:
                stroke(Path(roundedRect: CGRect(x: w * 0.14, y: h * 0.18, width: w * 0.72, height: h * 0.44), cornerRadius: 2.0))
                var cap = Path()
                cap.move(to: CGPoint(x: w * 0.22, y: h * 0.78))
                cap.addLine(to: CGPoint(x: w * 0.78, y: h * 0.78))
                stroke(cap, width: 1.65)

            case .checkmark:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.16, y: h * 0.54))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.80))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.24))
                stroke(p, width: 1.8)
            }
        }
    }
}
