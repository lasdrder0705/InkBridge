import SwiftUI
import UniformTypeIdentifiers
import UIKit
import InkBridgeKit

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
    @State var controller: HTMLCoursewareWorkspaceController
    @Bindable var coursewareStore: CoursewareStore
    @State var aiCoordinator: AIInkCaptureCoordinator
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
    @State private var shareImageItems: [Any]?
    @State private var archiveFeedback: String?
    @State private var archiveFeedbackIsError = false
    @State private var formulaReplacementFailed = false
    @State private var authoring: CourseAuthoringPresenter
    @State private var htmlCanvasProvider: HTMLCoursewareCanvasProvider?
    @State private var liveVoice = LiveVoiceSessionController()

    // 投屏与系统屏幕镜像自动共享状态
    @State private var previewPreset: IBProjectorAspectPreset = IBProjectorAspectPreset.allPresets[0]
    @State private var isPreviewProjectionOn = false
    @State private var userDismissedScreenSharing = false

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
        let isolatedAI = aiCoordinator ?? AIInkCaptureCoordinator()
        self._authoring = State(initialValue: CourseAuthoringPresenter(tasks: authoringTasks))
        self._controller = State(initialValue: HTMLCoursewareWorkspaceController(
            item: item,
            store: coursewareStore,
            aiCoordinator: isolatedAI,
            prefs: prefs
        ))
        self.coursewareStore = coursewareStore
        self._aiCoordinator = State(initialValue: isolatedAI)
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

    private var isAnyProjectionOrSharingActive: Bool {
        controller.isPresentingExternal || isPreviewProjectionOn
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
                    laserMode: controller.laserSettings.mode,
                    laserColor: controller.laserSettings.color.swiftUIColor,
                    isRulerActive: controller.isRulerVisible,
                    canUndo: controller.canUndo,
                    canRedo: controller.canRedo,
                    isAIEnabled: aiCoordinator.isAIEnabled,
                    isProjecting: isAnyProjectionOrSharingActive,
                    isPageDrawerOpen: showPageDrawer,
                    onBackToLibrary: { requestLeave(.library) },
                    onShare: exportCompositeSnapshot,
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

                // 4. AI 手写区域青蓝扫描识别框（覆盖停顿倒计时、手动确认与分析中）
                if let captureRect = aiCoordinator.pendingCaptureRect, showsAICaptureOverlay {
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

                // 7. 空白处笔尖长按 0.6s 快捷上下文气泡
                if let req = controller.contextMenuRequest {
                    blankAreaContextBubble(req)
                        .zIndex(26)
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
                                let card = PinnedAICard(
                                    rect: contentRect,
                                    title: analysisResult.plotSpec?.title ?? "AI 数学解析",
                                    recognizedExpressionLatex: analysisResult.recognizedExpression,
                                    finalAnswerLatex: analysisResult.finalAnswerLatex,
                                    renderedHTML: html,
                                    cardTheme: aiCoordinator.activeCardTheme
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

                // 12. 实时语音看屏协同微囊（Skydive 风格，左下角零焦点抢占）
                if projectedCanvasSize == nil {
                    LiveVoiceFloatingPill(
                        controller: liveVoice,
                        compact: stageWidth < 540
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 16)
                    .padding(.bottom, 16)
                    .zIndex(21)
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
            .projectorViewport(projectedCanvasSize)
        }
        .background(IBColor.bgCanvas.ignoresSafeArea())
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
                    let estHeight: CGFloat = popoverTool.isWritingTool ? 518 : (popoverTool == .eraser ? 210 : 295)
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

                        ToolStylePopoverView(
                            activeTool: popoverTool,
                            writingStyle: writingStyleBinding,
                            eraserStyle: $controller.eraserStyle,
                            tapeState: tapeStateBinding,
                            stickyNoteStyle: $controller.stickyNoteStyle,
                            laserSettings: $controller.laserSettings,
                            canAddFavorite: !coursewareStore.favoriteToolBar.isFull,
                            caretOffsetX: placement.caretOffsetX,
                            onAddToFavorites: addCurrentBrushToFavorites,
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
            syncSystemScreenSharingState()
            bindHTMLAIConversationDocument()
            attachLiveVoiceHTMLSurface()
            controller.onWebFullscreenChange = { active in
                setFullscreenState(active, notifyWeb: false)
            }
        }
        .onChange(of: controller.item.id) { _, _ in
            liveVoice.stop()
            htmlCanvasProvider = nil
            bindHTMLAIConversationDocument()
            attachLiveVoiceHTMLSurface()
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
                liveVoice.stop()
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
            InkBridgeSettingsModalView()
                .presentationSizing(.page)
        }
        .sheet(isPresented: Binding(get: { shareImageItems != nil }, set: { if !$0 { shareImageItems = nil } })) {
            if let items = shareImageItems {
                ShareSheet(items: items)
            }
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
            tapeStyle: controller.tapeStyle,
            stickyNoteStyle: controller.stickyNoteStyle,
            laserSettings: controller.laserSettings,
            isRulerActive: controller.isRulerVisible,
            canUndo: controller.canUndo,
            canRedo: controller.canRedo,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            isPageDrawerOpen: showPageDrawer,
            isStylePopoverOpen: openStylePopoverTool != nil,
            showsLeftFavoritesBar: prefs.showLeftFavoritesBarInHTML,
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
            onShare: exportCompositeSnapshot,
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
            tapeStyle: controller.tapeStyle,
            stickyNoteStyle: controller.stickyNoteStyle,
            laserMode: controller.laserSettings.mode,
            laserSettings: controller.laserSettings,
            isRulerActive: controller.isRulerVisible,
            canUndo: controller.canUndo,
            canRedo: controller.canRedo,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            isPageDrawerOpen: showPageDrawer,
            isStylePopoverOpen: openStylePopoverTool != nil,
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
                        onSelectMode: { mode in
                            if case .completed = aiCoordinator.state,
                               aiCoordinator.latestResult?.analysisResult.taskMode != mode {
                                aiCoordinator.reanalyzeLatest(with: mode)
                            }
                        },
                        onRestoreHistory: { item in
                            aiCoordinator.restoreFromHistory(item)
                        }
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

    private func lassoFloatingBar(_ lasso: CanvasLassoSelectionSnapshot) -> some View {
        GeometryReader { geo in
            let stageWidth = max(geo.size.width, 360)
            let stageHeight = max(geo.size.height, 320)
            let safeHalfWidth = min(204, stageWidth * 0.45)
            let clampedX = min(
                max(lasso.screenBounds.midX, safeHalfWidth + 12),
                stageWidth - safeHalfWidth - 12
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
            .padding(.horizontal, 12)
            .frame(height: 36)
            .ibLiquidGlass(in: Capsule())
            .position(x: clampedX, y: targetY)
            .opacity(lasso.screenBounds.intersects(CGRect(origin: .zero, size: geo.size)) ? 1 : 0)
            .allowsHitTesting(lasso.screenBounds.intersects(CGRect(origin: .zero, size: geo.size)))
            .transaction { $0.animation = nil }
        }
    }

    private func blankAreaContextBubble(_ request: CanvasContextMenuRequest) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { controller.dismissContextMenu() }

            HStack(spacing: 4) {
                ForEach(CanvasQuickContextAction.allCases, id: \.self) { action in
                    Button {
                        controller.performQuickContextAction(action)
                    } label: {
                        Text(action.displayName)
                            .font(IBFont.caption)
                            .foregroundStyle(action == .clearCurrentLayer ? IBColor.danger : IBColor.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .ibLiquidGlass(in: Capsule())
            .position(x: max(160, request.screenPoint.x), y: max(48, request.screenPoint.y - 34))
        }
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

    private func exportCompositeSnapshot() {
        guard let host = controller.hostViewController, let view = host.view else { return }
        if let pngData = AIInkCaptureCoordinator.compositeNativeViewSnapshot(
            sourceView: view,
            captureViewportRect: view.bounds,
            scale: 2.0
        ), let image = UIImage(data: pngData) {
            shareImageItems = [image]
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
            let card = PinnedAICard(
                rect: contentRect,
                title: asset.title,
                recognizedExpressionLatex: analysisResult.recognizedExpression,
                finalAnswerLatex: analysisResult.finalAnswerLatex,
                renderedHTML: asset.renderedHTML,
                displayMode: .standaloneAsset,
                assetKind: asset.kind.rawValue,
                cardTheme: aiCoordinator.activeCardTheme
            )
            aiCoordinator.onPinCardRequested?(card)
        }
        closeAICard()
    }
}
