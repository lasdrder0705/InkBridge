import SwiftUI
import Combine
import PhotosUI
import PencilKit
import UniformTypeIdentifiers
import UIKit
import InkBridgeKit
import InkBridgeAuthoring

// MARK: - ClassicPaperEditorView（原生纸张 / PDF 笔记的经典 Notability 布局编辑器）

/// 将 OwlLuna 原生 `PageStack` 多页纸张 / PDF 引擎升级为 1:1 经典 Notability 布局：
/// - 顶部 52pt 经典固定工具栏（返回书架 / 导出 / 撤销重做 | 文本 / 钢笔 / 铅笔 / 荧光笔 / 橡皮 / 套索 / 胶带 / 激光笔 / 标尺 / AI 开关 | 插入 / 页面抽屉 / 投屏 / 设置）
/// - 左侧 48pt 悬浮收藏笔条（与 `CoursewareStore.shared.favoriteToolBar` 共享 12 槽预设并实时驱动 `Toolbox.shared`）
/// - 328pt 工具样式弹窗（全部 8 种 PencilKit 笔刷、压感开关、0.3~36pt、16 色盘 + 原生吸管、橡皮、胶带、激光笔）
/// - 210pt Apple Pencil Pro 轻捏环形快捷工具盘（接管 `session.dish` 坐标）
/// - 360pt 离线 KaTeX / function-plot AI 悬浮结果卡（调用每编辑会话独立的 `session.aiCoordinator`，支持一键光栅化贴回当前纸张/PDF 页）
/// - 右侧多页缩略图抽屉 & Notability 投屏比例对齐视口框
struct ClassicPaperEditorView: View {
    @Bindable var session: EditorSession
    var isCovered: Bool = false
    let close: () -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(EditorWindow.self) private var window: EditorWindow?
    @Environment(CourseAuthoringTasks.self) private var authoringTasks: CourseAuthoringTasks?
    @Environment(\.editorPane) private var pane
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var coursewareStore = CoursewareStore.shared
    private var aiCoordinator: AIInkCaptureCoordinator { session.aiCoordinator }
    @State private var externalDisplay = ExternalDisplay.shared
    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var toolbox = Toolbox.shared

    // 活跃工具与样式状态（与 Toolbox.shared 实时同步）
    @State private var activeTool: IBEditorTool = .pen
    private var displayedTool: IBEditorTool { session.isBarrelEraserActive ? .eraser : activeTool }
    @State private var writingStyle = IBWritingStyleState()
    private var eraserStyle: IBEraserStyleState {
        get { IBEraserStyleState(toolbox.eraser) }
        nonmutating set { toolbox.setEraser(newValue.eraser) }
    }
    private var tapeState: IBTapeToolState {
        get { IBTapeToolState(style: prefs.tapeStyle, bandWidth: prefs.tapeWidth) }
        nonmutating set {
            prefs.tapeStyle = newValue.style
            prefs.tapeWidth = newValue.bandWidth
        }
    }

    // 弹窗 / 抽屉 / 导入 / 导出
    @State private var openStylePopoverTool: IBEditorTool?
    @State private var isFullscreen = false
    @State private var showFavoritesInFloatingPaper = false
    @State private var showPageDrawer = false
    @State private var showProjectionBubble = false
    @State private var showSettingsSheet = false
    @State private var showInsertDialog = false
    @State private var importingPDF = false
    @State private var pdfImport: PDFImportRun?
    @State private var showingPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var exportJob: ExportJob?
    @State private var errorMessage: String?

    // 投屏与系统屏幕镜像自动共享状态（与激光笔工具解耦：边投屏边书写，切笔不断开外接屏）
    @State private var previewPreset: IBProjectorAspectPreset = IBProjectorAspectPreset.allPresets[0]
    private var isExternalProjectionOn: Bool { session.ownsExternalProjection }
    @State private var userDismissedScreenSharing = false
    @State private var isPreviewProjectionOn = false

    // AI 光栅化贴入状态与实时语音看屏协同（Skydive）
    @State private var isPinningAICard = false
    @State private var liveVoice = LiveVoiceSessionController()

    // 右侧嵌入式分屏 AI 开发工坊状态（宽度 420–620pt，默认 460pt，支持一键全屏展开零重建 WKWebView）
    private struct CanvasSplitMutationPayload: Sendable {
        let revision: String
        let pageIndex: Int
        let isBoard: Bool
        let strokeCount: Int
    }
    @State private var splitAuthoringPresenter: CourseAuthoringPresenter?
    @State private var splitAuthoringSession: CourseEditingSession?
    @State private var isSplitAuthoringExpanded = false
    @State private var splitPreferredWidth: CGFloat = SplitCanvasLayoutMath.loadPreferredWidth()
    @State private var splitDividerDragStartWidth: CGFloat?
    @State private var mathRecognitionGuard = SplitMathRecognitionGuard()
    @State private var canvasMutationObserverToken: UUID?
    @State private var canvasChangeThrottler: CanvasChangeThrottler<CanvasSplitMutationPayload>?
    @State private var splitSavedNotice: String?

    // 顶栏浮层动态高度（悬浮栏与全屏箱独立追踪，免疫退场过渡 .onDisappear 时序竞争）与舞台尺寸
    @State private var notabilityTopOccupiedHeight: CGFloat = 0
    @State private var fullscreenTopOccupiedHeight: CGFloat = 0
    @State private var stageWidth: CGFloat = 1024
    @State private var stageHeight: CGFloat = 768

    private var document: NotebookDocument { session.document }

    // 仅当外屏实际在显示本编辑器时把工具栏移出画布，保留用户平常的工具栏偏好。
    private var projectedCanvasSize: CGSize? {
        guard isExternalProjectionOn, externalDisplay.isShowing, externalDisplay.alignmentMode == .fitToProjectorAspect else { return nil }
        return externalDisplay.externalDisplaySize
    }

    private var isNotabilityFloating: Bool {
        !isFullscreen && projectedCanvasSize == nil && prefs.editorChromeStyle == .notabilityFloating
    }

    private var isAnyProjectionOrSharingActive: Bool {
        isExternalProjectionOn || isPreviewProjectionOn
    }

    var body: some View {
        splitWorkspaceContainer
            .confirmationDialog("插入内容", isPresented: $showInsertDialog, titleVisibility: .visible) {
                insertDialogButtons
            }
            .photosPicker(isPresented: $showingPhotoPicker, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) { _, item in
                handlePhotoSelection(item)
            }
            .fileImporter(isPresented: $importingPDF, allowedContentTypes: [.pdf]) { result in
                handlePDFImport(result)
            }
            .overlay(alignment: .top) {
                if let run = pdfImport {
                    PDFImportStatus(run: run, edge: .top) {
                        if pdfImport === run { pdfImport = nil }
                    }
                    .id(ObjectIdentifier(run))
                }
            }
            .overlay(alignment: .top) {
                if let notice = splitSavedNotice {
                    Text(notice)
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
                        .padding(.top, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .sheet(item: $exportJob) { job in
                ExportSheet(job: job)
                    .presentationCornerRadius(Radius.sheet)
                    .appModels()
            }
            .sheet(isPresented: $showSettingsSheet) {
                InkBridgeSettingsModalView()
                    .presentationSizing(.page)
            }
            .alert("操作提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private var splitWorkspaceContainer: some View {
        GeometryReader { proxy in
            let totalSize = proxy.size
            let layout = SplitCanvasLayoutMath.resolve(
                totalWidth: totalSize.width,
                preferredRightWidth: splitPreferredWidth,
                isSplitOpen: splitAuthoringSession != nil,
                isExpanded: isSplitAuthoringExpanded
            )
            ZStack(alignment: .topLeading) {
                editorLifecycleWrapped
                    .frame(width: layout.leftWidth, height: totalSize.height)
                    .allowsHitTesting(!layout.coversLeft)
                    .accessibilityHidden(layout.coversLeft)

                if let activeSplit = splitAuthoringSession, let presenter = splitAuthoringPresenter {
                    if layout.showsDivider {
                        splitDividerView(totalWidth: totalSize.width, currentRightWidth: layout.rightWidth)
                            .frame(width: SplitCanvasLayoutMath.dividerWidth, height: totalSize.height)
                            .offset(x: layout.leftWidth)
                            .zIndex(50)
                    }

                    CourseSplitEditorHost(
                        session: activeSplit,
                        presenter: presenter,
                        isExpanded: layout.isEffectivelyExpanded,
                        onRequestExpand: { expanded in
                            if !expanded && totalSize.width < SplitCanvasLayoutMath.minSideBySideTotalWidth {
                                closeSplitAuthoring()
                            } else {
                                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                    isSplitAuthoringExpanded = expanded
                                }
                            }
                        },
                        onCloseSplit: {
                            closeSplitAuthoring()
                        },
                        onFinish: {
                            closeSplitAuthoring()
                        }
                    )
                    .id(activeSplit.id)
                    .frame(width: layout.rightWidth, height: totalSize.height)
                    .offset(x: layout.rightOriginX)
                    .zIndex(60)
                }
            }
            .frame(width: totalSize.width, height: totalSize.height, alignment: .topLeading)
        }
        .ignoresSafeArea(splitAuthoringSession != nil ? .keyboard : [])
        .environment(\.noteAIConversationCoordinator, aiCoordinator)
        .environment(\.openCourseAuthoring, CourseAuthoringAction(
            owner: ObjectIdentifier(session),
            title: splitAuthoringSession == nil ? "AI 开发工坊" : "收起 AI 工坊",
            isActive: splitAuthoringSession != nil
        ) {
            toggleSplitAuthoring()
        })
    }

    private func splitDividerView(totalWidth: CGFloat, currentRightWidth: CGFloat) -> some View {
        let isDragging = splitDividerDragStartWidth != nil
        return ZStack {
            IBColor.bgCanvas
            HStack(spacing: 0) {
                Rectangle().fill(IBColor.line).frame(width: IBLayout.hairline)
                Spacer(minLength: 0)
                Rectangle().fill(IBColor.line).frame(width: IBLayout.hairline)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(isDragging ? IBColor.accent : IBColor.lineStrong)
                .frame(width: 4, height: 38)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let origin = splitDividerDragStartWidth ?? currentRightWidth
                    splitDividerDragStartWidth = origin
                    let proposed = origin - value.translation.width
                    splitPreferredWidth = SplitCanvasLayoutMath.clampRightWidth(proposed, totalWidth: totalWidth)
                }
                .onEnded { _ in
                    splitDividerDragStartWidth = nil
                    SplitCanvasLayoutMath.savePreferredWidth(splitPreferredWidth)
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                splitPreferredWidth = SplitCanvasLayoutMath.clampRightWidth(
                    SplitCanvasLayoutMath.defaultRightWidth,
                    totalWidth: totalWidth
                )
            }
            SplitCanvasLayoutMath.savePreferredWidth(splitPreferredWidth)
        }
        .accessibilityElement()
        .accessibilityLabel("AI 开发工坊分屏分隔条")
        .accessibilityValue("\(Int(currentRightWidth.rounded())) 点")
        .accessibilityAdjustableAction { direction in
            let delta: CGFloat = direction == .increment ? 24 : -24
            splitPreferredWidth = SplitCanvasLayoutMath.clampRightWidth(currentRightWidth + delta, totalWidth: totalWidth)
            SplitCanvasLayoutMath.savePreferredWidth(splitPreferredWidth)
        }
        .accessibilityIdentifier("paper.split.authoring.divider")
    }

    private var editorCoreLayout: some View {
        VStack(spacing: 0) {
            if !isFullscreen && !isNotabilityFloating {
                topToolbar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            canvasStage.projectorViewport(projectedCanvasSize)
        }
        .background(IBColor.bgCanvas.ignoresSafeArea())
        .statusBarHidden(Device.isPad || isFullscreen)
        .ibToolNameOverlay()
        .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
            stylePopoverOverlay(anchors: anchors)
        }
    }

    private var editorLifecycleWrapped: some View {
        editorCoreLayout
            .onAppear(perform: handleOnAppear)
            .onDisappear {
                liveVoice.stop()
                teardownSplitAuthoringForExit()
                aiCoordinator.resetForDocumentSwitch()
                session.recorder.shutdown()
            }
            .onChange(of: isCovered) { _, covered in
                if covered { liveVoice.stop() }
            }
            .onChange(of: document.id) { _, _ in
                liveVoice.stop()
                bindPaperAIConversationDocument()
                attachLiveVoicePaperSurface()
            }
            .onChange(of: session.currentPage) { _, _ in
                aiCoordinator.invalidatePendingViewport()
                enqueueCurrentPageCanvasUpdate()
            }
            .onChange(of: window?.beside?.id) { _, newBesideID in
                if let newBesideID, newBesideID != document.id, splitAuthoringSession != nil {
                    closeSplitAuthoring()
                }
            }
            .onChange(of: writingStyle.color) { _, nextColor in
                let fallback = nextColor.uiColor
                aiCoordinator.fallbackInkColorProvider = { fallback }
            }
            .onChange(of: previewPreset) { _, preset in
                if isPreviewProjectionOn && !externalDisplay.isConnected {
                    externalDisplay.simulatedExternalSize = preset.size
                }
            }
            .onReceive(Publishers.Merge3(
                NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup),
                NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange),
                NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)
            )) { _ in
                session.refreshUndoState()
            }
            .onReceive(NotificationCenter.default.publisher(for: .owlLunaShowPage)) { note in
                handleShowPageNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .owlLunaCloseEditor)) { note in
                if note.object == nil || (note.object as? UUID) == document.id {
                    leaveEditor()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .inkBridgePaperQuickActionRequested)) { note in
                handlePaperQuickActionNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .inkBridgePencilSettingsChanged)) { _ in
                if activeTool.isWritingTool { pushWritingStyleToToolbox() }
            }
            .onChange(of: toolbox.choice) { _, choice in
                // 双击或轻捏触发的切换也要反映到工具栏，防止界面仍在编辑另一件工具。
                let tool: IBEditorTool = switch choice {
                case .pen: writingStyle.toolbarTool
                case .eraser: .eraser
                case .lasso: .lasso
                }
                guard tool != activeTool else { return }
                openStylePopoverTool = nil
                session.canvas?.setLaserModeActive(false)
                activeTool = tool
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
    }

    // MARK: - 拆分后的子视图（确保 SwiftUI 类型检查极速通过）

    private var topToolbar: some View {
        ClassicNotabilityToolbarView(
            documentTitle: document.title.isEmpty ? "未命名笔记" : document.title,
            activeTool: displayedTool,
            penColor: prefs.toolbarStyle(.pen, current: writingStyle).color.swiftUIColor,
            pencilColor: prefs.toolbarStyle(.pencil, current: writingStyle).color.swiftUIColor,
            highlighterColor: prefs.toolbarStyle(.highlighter, current: writingStyle).color.swiftUIColor,
            eraserMode: eraserStyle.mode,
            laserMode: prefs.laserSettings.mode,
            laserColor: prefs.laserSettings.color.swiftUIColor,
            isRulerActive: toolbox.isRulerActive,
            canUndo: session.canUndoFromBar,
            canRedo: session.canRedoFromBar,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            isPageDrawerOpen: showPageDrawer,
            onBackToLibrary: leaveEditor,
            onShare: {
                exportJob = ExportJob(document: document, choosing: true, current: session.currentPage)
            },
            onUndo: { document.undoManager.undo() },
            onRedo: { document.undoManager.redo() },
            onSelectTool: handleToolbarToolTap,
            onToggleAI: {
                mathRecognitionGuard.noteManualUserToggle()
                aiCoordinator.isAIEnabled.toggle()
                if aiCoordinator.isAIEnabled {
                    attachNativeAISnapshotProvider()
                } else {
                    closeAICard()
                }
            },
            onInsert: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showInsertDialog = true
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
        .zIndex(20)
    }

    private var canvasStage: some View {
        ZStack(alignment: .topLeading) {
            PageStack(
                session: session,
                softHighlights: true,
                reservesBottomToolTray: !Device.isPad,
                suppressAutoFirstResponder: splitAuthoringSession != nil,
                onCanvasTouchDown: {
                    splitAuthoringSession?.endEditorEditingIfFocused()
                }
            )
                .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))

            AIStagingStrokeOverlayRepresentable(stagingView: liveVoice.committer.stagingOverlayView)
                .allowsHitTesting(false)
                .zIndex(17)

            projectionFrameLayer
            favoritesBarLayer
            notabilityFloatingChromeLayer
            fullscreenToolboxLayer
            aiFloatingLayers
            paperLassoActionBarLayer
            pageDrawerLayer
            projectionBubbleLayer
            radialPaletteLayer
            pageIndicatorLayer
            liveVoicePillLayer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if newSize.width > 100 {
                stageWidth = newSize.width
                if newSize.width < 740 && showPageDrawer && currentAICardState != .hidden {
                    showPageDrawer = false
                }
            }
            if newSize.height > 100 {
                stageHeight = newSize.height
            }
        }
        .onChange(of: currentAICardState != .hidden) { _, isVisible in
            if isVisible && stageWidth < 740 && showPageDrawer {
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showPageDrawer = false
                }
            }
        }
        .onChange(of: showPageDrawer) { _, isOpen in
            if isOpen && stageWidth < 740 && currentAICardState != .hidden {
                closeAICard()
            }
        }
    }

    @ViewBuilder
    private var projectionFrameLayer: some View {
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
    }

    @ViewBuilder
    private var favoritesBarLayer: some View {
        if projectedCanvasSize == nil && !isFullscreen && !isCovered && !document.isReadOnly && (!isNotabilityFloating || showFavoritesInFloatingPaper) {
            FloatingFavoritesBarView(
                collection: $coursewareStore.favoriteToolBar,
                isEditingPenActive: activeTool.isWritingTool,
                onSelectSlot: { slot in
                    openStylePopoverTool = nil
                    applyFavoriteSlot(slot)
                },
                onAddCurrentTool: addCurrentBrushToFavorites,
                onEditSlot: { slot in
                    applyFavoriteSlot(slot)
                    openStylePopoverTool = activeTool
                }
            )
            .transition(.move(edge: .leading).combined(with: .opacity))
            .zIndex(15)
        }
    }

    @ViewBuilder
    private var notabilityFloatingChromeLayer: some View {
        if isNotabilityFloating && !isCovered {
            NotabilityFloatingChromeView(
                activeTool: displayedTool,
                penColor: prefs.toolbarStyle(.pen, current: writingStyle).color.swiftUIColor,
                pencilColor: prefs.toolbarStyle(.pencil, current: writingStyle).color.swiftUIColor,
                highlighterColor: prefs.toolbarStyle(.highlighter, current: writingStyle).color.swiftUIColor,
                activeInkColor: writingStyle.color,
                activeLineWidth: writingStyle.lineWidth,
                eraserMode: eraserStyle.mode,
                eraserSize: eraserStyle.size,
                tapeStyle: tapeState.style,
                stickyNoteStyle: prefs.stickyNoteStyle,
                laserSettings: prefs.laserSettings,
                isRulerActive: toolbox.isRulerActive,
                canUndo: session.canUndoFromBar,
                canRedo: session.canRedoFromBar,
                isAIEnabled: aiCoordinator.isAIEnabled,
                isProjecting: isAnyProjectionOrSharingActive,
                isPageDrawerOpen: showPageDrawer,
                isStylePopoverOpen: openStylePopoverTool != nil,
                showsLeftFavoritesBar: showFavoritesInFloatingPaper,
                onBackToLibrary: leaveEditor,
                onUndo: { document.undoManager.undo() },
                onRedo: { document.undoManager.redo() },
                onSelectTool: handleToolbarToolTap,
                onOpenStylePopover: { tool in
                    guard tool.supportsStylePopover else { return }
                    showProjectionBubble = false
                    withAnimation(IBMotion.easeFast) {
                        openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
                    }
                },
                onSelectQuickColor: { color in
                    writingStyle.color = color
                    pushWritingStyleToToolbox()
                },
                onSelectQuickLineWidth: { width in
                    writingStyle.lineWidth = width
                    pushWritingStyleToToolbox()
                },
                onSelectEraserMode: { mode in
                    eraserStyle.mode = mode
                },
                onSelectEraserSize: { size in
                    eraserStyle.size = size
                },
                onSelectTapeStyle: { style in
                    prefs.tapeStyle = style
                    session.applyTapeStyle(style, bandWidth: tapeState.bandWidth)
                },
                onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                onCoverAllTapes: { session.coverAllTapes() },
                onSelectStickyNoteStyle: { style in
                    prefs.stickyNoteStyle = style
                },
                onAddStickyNote: {
                    _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                },
                onPeelAllStickyNotes: { session.setAllStickyNotesPeeled(true) },
                onUnpeelAllStickyNotes: { session.setAllStickyNotesPeeled(false) },
                onSelectLaserColor: { color in
                    prefs.laserSettings.color = color
                    session.canvas?.setLaserStyle(prefs.laserSettings)
                },
                onSelectLaserMode: { mode in
                    prefs.laserSettings.mode = mode
                    session.canvas?.setLaserStyle(prefs.laserSettings)
                },
                onLassoSendToAI: {
                    if !aiCoordinator.isAIEnabled {
                        mathRecognitionGuard.noteManualUserToggle()
                        aiCoordinator.isAIEnabled = true
                    }
                    triggerNativeAIAnalysis()
                },
                onClearCurrentLayer: nil,
                onAddTextBox: {
                    session.addText()
                },
                onToggleAI: {
                    mathRecognitionGuard.noteManualUserToggle()
                    aiCoordinator.isAIEnabled.toggle()
                    if aiCoordinator.isAIEnabled {
                        attachNativeAISnapshotProvider()
                    } else {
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
                onShare: {
                    exportJob = ExportJob(document: document, choosing: true, current: session.currentPage)
                },
                onInsert: {
                    openStylePopoverTool = nil
                    showProjectionBubble = false
                    showInsertDialog = true
                },
                onToggleLeftFavoritesBar: {
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showFavoritesInFloatingPaper.toggle()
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
                    NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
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
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            .zIndex(25)
        }
    }

    @ViewBuilder
    private var fullscreenToolboxLayer: some View {
        if isFullscreen && !isCovered {
            FloatingFullscreenToolboxView(
                activeTool: displayedTool,
                penColor: prefs.toolbarStyle(.pen, current: writingStyle).color.swiftUIColor,
                pencilColor: prefs.toolbarStyle(.pencil, current: writingStyle).color.swiftUIColor,
                highlighterColor: prefs.toolbarStyle(.highlighter, current: writingStyle).color.swiftUIColor,
                activeInkColor: writingStyle.color.swiftUIColor,
                activeInkColorModel: writingStyle.color,
                activeLineWidth: writingStyle.lineWidth,
                eraserMode: eraserStyle.mode,
                eraserSize: eraserStyle.size,
                tapeStyle: tapeState.style,
                stickyNoteStyle: prefs.stickyNoteStyle,
                laserMode: prefs.laserSettings.mode,
                laserSettings: prefs.laserSettings,
                isRulerActive: toolbox.isRulerActive,
                canUndo: session.canUndoFromBar,
                canRedo: session.canRedoFromBar,
                isAIEnabled: aiCoordinator.isAIEnabled,
                isProjecting: isAnyProjectionOrSharingActive,
                isPageDrawerOpen: showPageDrawer,
                isStylePopoverOpen: openStylePopoverTool != nil,
                favorites: $coursewareStore.favoriteToolBar,
                onUndo: { document.undoManager.undo() },
                onRedo: { document.undoManager.redo() },
                onSelectTool: handleToolbarToolTap,
                onOpenStylePopover: { tool in
                    guard tool.supportsStylePopover else { return }
                    showProjectionBubble = false
                    withAnimation(IBMotion.easeFast) {
                        openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
                    }
                },
                onSelectQuickColor: { color in
                    writingStyle.color = color
                    pushWritingStyleToToolbox()
                },
                onSelectQuickLineWidth: { width in
                    writingStyle.lineWidth = width
                    pushWritingStyleToToolbox()
                },
                onSelectEraserMode: { mode in
                    eraserStyle.mode = mode
                },
                onSelectEraserSize: { size in
                    eraserStyle.size = size
                },
                onSelectTapeStyle: { style in
                    prefs.tapeStyle = style
                    session.applyTapeStyle(style, bandWidth: tapeState.bandWidth)
                },
                onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                onCoverAllTapes: { session.coverAllTapes() },
                onSelectStickyNoteStyle: { style in
                    prefs.stickyNoteStyle = style
                },
                onAddStickyNote: {
                    _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                },
                onPeelAllStickyNotes: { session.setAllStickyNotesPeeled(true) },
                onUnpeelAllStickyNotes: { session.setAllStickyNotesPeeled(false) },
                onSelectLaserColor: { color in
                    prefs.laserSettings.color = color
                    session.canvas?.setLaserStyle(prefs.laserSettings)
                },
                onSelectLaserMode: { mode in
                    prefs.laserSettings.mode = mode
                    session.canvas?.setLaserStyle(prefs.laserSettings)
                },
                onLassoSendToAI: {
                    if !aiCoordinator.isAIEnabled {
                        aiCoordinator.isAIEnabled = true
                    }
                    triggerNativeAIAnalysis()
                },
                onClearCurrentLayer: nil,
                onAddTextBox: {
                    session.addText()
                },
                onSelectFavoriteSlot: { slot in
                    openStylePopoverTool = nil
                    applyFavoriteSlot(slot)
                },
                onAddCurrentToolToFavorites: addCurrentBrushToFavorites,
                onEditFavoriteSlot: { slot in
                    applyFavoriteSlot(slot)
                    openStylePopoverTool = activeTool
                },
                onToggleAI: {
                    mathRecognitionGuard.noteManualUserToggle()
                    aiCoordinator.isAIEnabled.toggle()
                    if aiCoordinator.isAIEnabled {
                        attachNativeAISnapshotProvider()
                    } else {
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
                    toggleFullscreenMode()
                },
                onTopOccupiedHeightChanged: { height in
                    fullscreenTopOccupiedHeight = height
                }
            )
            .transition(.scale(scale: 0.92).combined(with: .opacity))
            .zIndex(25)
        }
    }

    @ViewBuilder
    private var aiFloatingLayers: some View {
        // AI 手写/圈选区域青蓝扫描识别框（覆盖停顿倒计时、手动确认与分析中）
        if let captureRect = aiCoordinator.pendingCaptureRect, showsAICaptureOverlay {
            AIRecognitionCaptureOverlay(rect: captureRect)
                .zIndex(16)
        }

        aiTopControlCluster
            .zIndex(18)

        aiResultCardLayer
            .zIndex(28)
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

    private var aiTopOverlayPadding: CGFloat {
        activeTopChromeHeight + 10
    }

    private var aiResultCardTopPadding: CGFloat {
        var top = aiTopOverlayPadding
        if aiCoordinator.isAIEnabled {
            top += 40
        }
        if isAICountdownOrManualPillVisible {
            top += 42
        }
        if !aiCoordinator.isAIEnabled && !isAICountdownOrManualPillVisible {
            return max(top, isNotabilityFloating ? 56 : 16)
        }
        return top
    }

    @ViewBuilder
    private var aiTopControlCluster: some View {
        if !isCovered && (aiCoordinator.isAIEnabled || isAICountdownOrManualPillVisible) {
            let showQuickAnalyze = currentAICardState == .hidden && !isAICountdownOrManualPillVisible
            let quickTitle: String? = showQuickAnalyze
                ? (session.inkSelectionCount > 0 ? "解析圈选" : "立即解析")
                : nil
            let quickHandler: (() -> Void)? = showQuickAnalyze ? { triggerNativeAIAnalysis() } : nil

            VStack(spacing: 6) {
                if aiCoordinator.isAIEnabled {
                    AIIntentControlPill(
                        selectedMode: Binding(
                            get: { aiCoordinator.selectedTaskMode },
                            set: { aiCoordinator.selectedTaskMode = $0 }
                        ),
                        history: aiCoordinator.history,
                        quickActionTitle: quickTitle,
                        onSelectMode: { mode in
                            if case .completed = aiCoordinator.state,
                               aiCoordinator.latestResult?.analysisResult.taskMode != mode {
                                aiCoordinator.reanalyzeLatest(with: mode)
                            }
                        },
                        onRestoreHistory: { item in
                            aiCoordinator.restoreFromHistory(item)
                        },
                        onQuickAction: quickHandler
                    )
                }

                switch aiCoordinator.state {
                case .countingDown(let remaining, let total, _, _, let kind):
                    AIHandwritingCountdownPill(
                        remainingSeconds: remaining,
                        totalSeconds: total,
                        actionLabel: kind == .circleToSolve ? "后圈选解析" : "后识别计算",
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
            .padding(.top, aiTopOverlayPadding)
        }
    }

    @ViewBuilder
    private var aiResultCardLayer: some View {
        if currentAICardState != .hidden || aiCoordinator.isConversationDrawerOpen {
            AIMathResultCardView(
                state: currentAICardState,
                theme: aiCoordinator.activeCardTheme,
                canRetry: aiCoordinator.canRetryLastAnalysis,
                maxWidth: min(IBLayout.aiCardWidth, max(280, stageWidth - 36)),
                maxWebHeight: min(520, max(220, stageHeight - aiResultCardTopPadding - 104)),
                stageBounds: CGSize(width: stageWidth, height: stageHeight),
                onPinToCanvas: { _, html in
                    pinNativeAICardToPage(html: html)
                },
                onPinStandaloneAsset: { _, asset in
                    pinStandaloneAIAssetToPaperPage(asset)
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
                    replaceHandwritingWithFormulaInPaper(asset)
                },
                onRetry: {
                    if aiCoordinator.canRetryLastAnalysis {
                        aiCoordinator.retryLastAnalysis()
                    } else {
                        triggerNativeAIAnalysis()
                    }
                },
                onClose: closeAICard
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, aiResultCardTopPadding)
            .padding(.trailing, (showPageDrawer && stageWidth >= 740) ? 320 : 18)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var paperLassoActionBarLayer: some View {
        if session.inkSelectionCount > 0 && !isCovered {
            let quickTints: [UInt32] = [0x1416_1AFF, 0x1E4F_B8FF, 0xD93F_3BFF, 0x248A_4EFF]
            HStack(spacing: 6) {
                Text("已选中 \(session.inkSelectionCount) 笔")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .padding(.leading, 4)

                Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                HStack(spacing: 5) {
                    ForEach(quickTints, id: \.self) { tint in
                        Button {
                            session.canvas?.tintInkSelection(tint)
                        } label: {
                            Circle()
                                .fill(Color(uiColor: ToolPreset.uiColor(tint)))
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.5))
                                .overlay(Circle().stroke(IBColor.line, lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("更改选中笔迹颜色")
                    }
                }

                Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                Button("复制") {
                    session.canvas?.copyInkSelection()
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .buttonStyle(.plain)

                Button("副本") {
                    session.canvas?.duplicateInkSelection()
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .buttonStyle(.plain)

                Button("转公式") {
                    if !aiCoordinator.isAIEnabled {
                        mathRecognitionGuard.noteManualUserToggle()
                        aiCoordinator.isAIEnabled = true
                    }
                    triggerNativeAIAnalysis(taskModeOverride: .typeset)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(IBColor.aiCyan)
                .buttonStyle(.plain)

                Button("发送 AI") {
                    if !aiCoordinator.isAIEnabled {
                        mathRecognitionGuard.noteManualUserToggle()
                        aiCoordinator.isAIEnabled = true
                    }
                    triggerNativeAIAnalysis()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IBColor.accent)
                .buttonStyle(.plain)

                Button("删除") {
                    session.canvas?.deleteInkSelection()
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .buttonStyle(.plain)

                Button {
                    session.canvas?.clearInkSelection()
                } label: {
                    InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(IBColor.surfaceSunken))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消套索选择")
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .ibLiquidGlass(in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 22)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(24)
        }
    }

    @ViewBuilder
    private var pageDrawerLayer: some View {
        if showPageDrawer {
            HStack {
                Spacer()
                PageManagerDrawerView(
                    mode: .paperPages(
                        pages: buildPageSummaries(),
                        currentIndex: session.currentPage,
                        onSelectPage: { idx in
                            session.go(to: idx)
                        },
                        onAddBlankPage: {
                            session.addPage(after: session.currentPage)
                        },
                        onAddWhiteboard: {
                            session.addBoard(after: session.currentPage)
                        },
                        onDuplicatePage: { idx in
                            Task { await session.duplicatePage(at: idx) }
                        },
                        onDeletePage: { idx in
                            if document.pages.indices.contains(idx), document.pages.count > 1 {
                                document.removePages([document.pages[idx].id])
                            }
                        }
                    ),
                    onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                    onCoverAllTapes: { session.coverAllTapes() },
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
    }

    @ViewBuilder
    private var projectionBubbleLayer: some View {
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
                    set: setPaperProjectionActive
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
    }

    @ViewBuilder
    private var radialPaletteLayer: some View {
        if let dishPoint = session.dish, !isCovered {
            SqueezeRadialPaletteView(
                anchorPoint: dishPoint,
                currentTool: displayedTool,
                eraserMode: eraserStyle.mode,
                currentColor: writingStyle.color,
                currentLineWidth: writingStyle.lineWidth,
                enableHaptics: prefs.pencilPreferences.enableHapticFeedback,
                onSelectTool: { tool in
                    applyToolSelection(tool, togglePopoverIfSame: false)
                },
                onSelectColor: { color in
                    writingStyle.color = color
                    pushWritingStyleToToolbox()
                },
                onSelectLineWidth: { width in
                    writingStyle.lineWidth = width
                    prefs.rememberWritingStyle(writingStyle)
                    toolbox.setWritingWidth(width)
                },
                canUndo: { session.canUndoFromBar && document.undoManager.canUndo },
                canRedo: { session.canRedoFromBar && document.undoManager.canRedo },
                onUndo: { document.undoManager.undo(); session.refreshUndoState() },
                onRedo: { document.undoManager.redo(); session.refreshUndoState() },
                onDismiss: { session.dish = nil }
            )
            .zIndex(40)
        }
    }

    @ViewBuilder
    private var pageIndicatorLayer: some View {
        if !showPageDrawer && !isFullscreen {
            Text("\(min(session.currentPage + 1, max(document.pages.count, 1))) / \(max(document.pages.count, 1))")
                .font(IBFont.caption.monospacedDigit())
                .foregroundStyle(IBColor.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .ibLiquidGlass(in: Capsule(), interactive: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 18)
                .padding(.bottom, 16)
                .allowsHitTesting(false)
                .zIndex(10)
        }
    }

    @ViewBuilder
    private var liveVoicePillLayer: some View {
        if !isCovered && projectedCanvasSize == nil && !document.isReadOnly {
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

    private func stylePopoverOverlay(anchors: [String: Anchor<CGRect>]) -> some View {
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
                        writingStyle: Binding(
                            get: { writingStyle },
                            set: { next in
                                writingStyle = next.brushKind == writingStyle.brushKind
                                    ? next : prefs.styleWhenSwitching(from: writingStyle, to: next.brushKind)
                                pushWritingStyleToToolbox()
                            }
                        ),
                        eraserStyle: Binding(
                            get: { eraserStyle },
                            set: { eraserStyle = $0 }
                        ),
                        tapeState: Binding(
                            get: { tapeState },
                            set: { next in
                                tapeState = next
                                session.applyTapeStyle(next.style, bandWidth: next.bandWidth)
                            }
                        ),
                        stickyNoteStyle: $prefs.stickyNoteStyle,
                        laserSettings: Binding(
                            get: { prefs.laserSettings },
                            set: { next in
                                prefs.laserSettings = next
                                session.canvas?.setLaserStyle(next)
                            }
                        ),
                        canAddFavorite: !coursewareStore.favoriteToolBar.isFull,
                        caretOffsetX: placement.caretOffsetX,
                        onAddToFavorites: addCurrentBrushToFavorites,
                        onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                        onCoverAllTapes: { session.coverAllTapes() },
                        onAddStickyNote: {
                            openStylePopoverTool = nil
                            _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                        },
                        onPeelAllStickyNotes: { session.setAllStickyNotesPeeled(true) },
                        onUnpeelAllStickyNotes: { session.setAllStickyNotesPeeled(false) }
                    )
                    .offset(x: placement.origin.x, y: placement.origin.y)
                }
            }
        }
    }

    private func toggleFullscreenMode() {
        openStylePopoverTool = nil
        showProjectionBubble = false
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            isFullscreen.toggle()
        }
        // 触发外接投屏重新按全屏新视口尺寸计算对齐框
        NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
    }

    @ViewBuilder
    private var insertDialogButtons: some View {
        Button("新增空白草稿页") { session.addPage(after: session.currentPage) }
        Button("新增自由无限白板") { session.addBoard(after: session.currentPage) }
        Button("插入图片到当前页") { showingPhotoPicker = true }
        Button("在当前页后导入 PDF 页面") { importingPDF = true }
        Button("新建文本框") { session.addText() }
        Button("新建复习胶带") { session.addTape(style: tapeState.style, bandWidth: tapeState.bandWidth) }
        Button("贴一张可揭开便签") { _ = session.addStickyNote(style: prefs.stickyNoteStyle) }
        Button("取消", role: .cancel) {}
    }

    private func handleOnAppear() {
        writingStyle = prefs.initialWritingStyle(favorites: coursewareStore.favoriteToolBar)
        pushWritingStyleToToolbox()
        session.canvas?.setLaserStyle(prefs.laserSettings)
        session.canvas?.setActiveDashStyle(writingStyle.dashStyle)
        syncSystemScreenSharingState()
        bindPaperAIConversationDocument()
        attachNativeAISnapshotProvider()
        attachLiveVoicePaperSurface()
        document.noteCurrentPage(session.currentPage)
        session.refreshUndoState()
    }

    private func attachLiveVoicePaperSurface() {
        liveVoice.attachPaper(
            session: session,
            writingStyleProvider: { writingStyle },
            structuredContextProvider: { [weak document, weak session] in
                // 0ms 轻量元数据摘要（严禁在实时语音轮现场跑 Vision OCR 拖慢首笔延迟）
                guard let document, let session else { return nil }
                let total = max(1, document.pages.count)
                let pageNum = min(session.currentPage + 1, total)
                let title = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = title.isEmpty ? "未命名笔记" : title
                return "纸张笔记《\(name)》，当前第 \(pageNum)/\(total) 页"
            },
            toolSwitchHandler: { rawTool in
                switch rawTool {
                case "eraser":
                    applyToolSelection(.eraser, togglePopoverIfSame: false)
                    return true
                case "highlighter":
                    applyToolSelection(.highlighter, togglePopoverIfSame: false)
                    return true
                case "pencil":
                    applyToolSelection(.pencil, togglePopoverIfSame: false)
                    return true
                case "lasso":
                    applyToolSelection(.lasso, togglePopoverIfSame: false)
                    return true
                case "laser":
                    applyToolSelection(.laser, togglePopoverIfSame: false)
                    return true
                case "tape":
                    applyToolSelection(.tape, togglePopoverIfSame: false)
                    return true
                case "sticky_note", "stickyNote", "sticky":
                    applyToolSelection(.stickyNote, togglePopoverIfSame: false)
                    return true
                case "text":
                    applyToolSelection(.text, togglePopoverIfSame: false)
                    return true
                case "pen", "fountain_pen", "monoline":
                    applyToolSelection(.pen, togglePopoverIfSame: false)
                    return true
                case "ruler":
                    applyToolSelection(.ruler, togglePopoverIfSame: false)
                    return true
                default:
                    return false
                }
            },
            brushStyleHandler: { command in
                var style = writingStyle
                if let toolName = command.tool {
                    switch toolName {
                    case "highlighter", "marker":
                        style.brushKind = .highlighter
                        activeTool = .highlighter
                    case "pencil":
                        style.brushKind = .pencil
                        activeTool = .pencil
                    case "fountain_pen", "fountain":
                        style.brushKind = .fountainPen
                        activeTool = .pen
                    case "monoline":
                        style.brushKind = .monoline
                        activeTool = .pen
                    case "watercolor":
                        style.brushKind = .watercolor
                        activeTool = .pen
                    case "crayon":
                        style.brushKind = .crayon
                        activeTool = .pen
                    case "dashed", "dash":
                        style.dashStyle = .dashed
                    default:
                        style.brushKind = .ballpoint
                        activeTool = .pen
                    }
                }
                if let hex = command.colorHex, let c = InkColor(hex: hex) {
                    style.color = c
                }
                if let w = command.lineWidth {
                    style.lineWidth = min(max(w, 1.0), 28.0)
                }
                if let dashed = command.dashed {
                    style.dashStyle = dashed ? .dashed : .solid
                }
                writingStyle = style
                pushWritingStyleToToolbox()
                return true
            }
        )
    }

    private func bindPaperAIConversationDocument() {
        let storageDir = document.package.url.appending(path: "ai_conversations", directoryHint: .isDirectory)
        aiCoordinator.bindDocument(
            noteID: document.id,
            kind: .paperNotebook,
            storageDirectory: storageDir,
            onNavigateToAnchor: { [weak session, weak document] anchor in
                guard let session, let document,
                      let pageIndex = anchor.pageIndex,
                      document.pages.indices.contains(pageIndex) else { return }
                session.go(to: pageIndex, animated: true)
            }
        )
    }

    // MARK: - 右侧分屏 AI 开发工坊（空白纸张 / 无限白板画线框建站）

    private func toggleSplitAuthoring() {
        if splitAuthoringSession != nil {
            closeSplitAuthoring()
        } else {
            openSplitAuthoring()
        }
    }

    private func openSplitAuthoring() {
        openStylePopoverTool = nil
        showProjectionBubble = false
        // 开启 AI 开发分屏时，若双笔记分屏打开则互斥收起另一侧笔记（安全落盘保存后关闭）。
        if let beside = window?.beside, beside.id != document.id {
            NotificationCenter.default.post(name: .owlLunaCloseEditor, object: beside.id)
        }
        // 防线框图误触发左侧数学识别：自动暂停左侧捕捉开关并在关闭分屏后自动恢复。
        if let pausedState = mathRecognitionGuard.beginSplit(currentAIEnabled: aiCoordinator.isAIEnabled) {
            aiCoordinator.isAIEnabled = pausedState
            closeAICard()
        }
        let presenter = splitAuthoringPresenter ?? CourseAuthoringPresenter(tasks: authoringTasks)
        splitAuthoringPresenter = presenter
        let provider = makePaperCanvasAuthoringProvider()
        let editing = presenter.openOrResumeSplit(
            in: coursewareStore,
            subject: nil,
            canvasProvider: provider
        )
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            splitAuthoringSession = editing
            isSplitAuthoringExpanded = false
        }
        startCanvasMutationSync(for: editing)
        if let initialPayload = makeCanvasMutationPayload(for: session.shownPage?.id) {
            editing.notifyCanvasChanged(
                revision: initialPayload.revision,
                pageIndex: initialPayload.pageIndex,
                isBoard: initialPayload.isBoard,
                strokeCount: initialPayload.strokeCount
            )
        }
    }

    private func closeSplitAuthoring() {
        stopCanvasMutationSync()
        let savedItem = splitAuthoringSession?.savedItem
        if let active = splitAuthoringSession {
            splitAuthoringPresenter?.closeSplitSession(active)
        }
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            splitAuthoringSession = nil
            isSplitAuthoringExpanded = false
        }
        restoreMathRecognitionIfAutoPaused()
        if let savedItem {
            showSplitSavedNotice("已将「\(savedItem.title)」保存到书架")
        }
    }

    private func teardownSplitAuthoringForExit() {
        stopCanvasMutationSync()
        if let active = splitAuthoringSession {
            splitAuthoringPresenter?.closeSplitSession(active)
            splitAuthoringSession = nil
            isSplitAuthoringExpanded = false
        }
        restoreMathRecognitionIfAutoPaused()
    }

    private func restoreMathRecognitionIfAutoPaused() {
        if let restored = mathRecognitionGuard.endSplit(currentAIEnabled: aiCoordinator.isAIEnabled) {
            aiCoordinator.isAIEnabled = restored
            if restored {
                attachNativeAISnapshotProvider()
            }
        }
    }

    private func showSplitSavedNotice(_ message: String) {
        withAnimation(IBMotion.adaptive(IBMotion.easeBase, reduceMotion: reduceMotion)) {
            splitSavedNotice = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            guard splitSavedNotice == message else { return }
            withAnimation(IBMotion.adaptive(IBMotion.easeBase, reduceMotion: reduceMotion)) {
                splitSavedNotice = nil
            }
        }
    }

    private func makePaperCanvasAuthoringProvider() -> PaperCanvasAuthoringProvider {
        PaperCanvasAuthoringProvider(
            noteID: document.id,
            noteTitle: { [weak document] in
                let raw = document?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return raw.isEmpty ? "未命名笔记" : raw
            },
            currentPageIndex: { [weak session] in
                session?.currentPage ?? 0
            },
            pageCount: { [weak document] in
                document?.pages.count ?? 0
            },
            pageProvider: { [weak document] index in
                guard let document, document.pages.indices.contains(index) else { return nil }
                return document.pages[index]
            },
            inkProvider: { [weak document] pageID in
                guard let document else { return PKDrawing() }
                if let loaded = document.loadedInk(pageID) { return loaded }
                if let data = try? Data(contentsOf: document.package.inkURL(pageID)),
                   let decoded = try? NotebookPackage.decodeInk(data) {
                    return decoded
                }
                return PKDrawing()
            },
            assetsRootURL: { [weak document] in
                document?.package.assetsDirectory
            },
            viewportSnapshot: { [weak session] in
                (session?.canvas as? PageStackController)?.capturePureViewportImage()
            },
            selectionSnapshot: { [weak session] in
                (session?.canvas as? PageStackController)?.capturePureSelectionImage()
            },
            revisionProvider: { [weak document] pageID in
                document?.canvasRevision(for: pageID) ?? "0-0"
            }
        )
    }

    private func startCanvasMutationSync(for splitSession: CourseEditingSession) {
        stopCanvasMutationSync()
        let throttler = CanvasChangeThrottler<CanvasSplitMutationPayload>(interval: .milliseconds(350)) { [weak splitSession] payload in
            splitSession?.notifyCanvasChanged(
                revision: payload.revision,
                pageIndex: payload.pageIndex,
                isBoard: payload.isBoard,
                strokeCount: payload.strokeCount
            )
        }
        canvasChangeThrottler = throttler
        canvasMutationObserverToken = document.addCanvasMutationObserver { [weak document, weak session, weak throttler] pageID, _ in
            guard let document, let session, let throttler else { return }
            let targetPageID = document.index(of: pageID) != nil ? pageID : (session.shownPage?.id ?? pageID)
            let pageIndex = document.index(of: targetPageID) ?? session.currentPage
            let isBoard = document.pages.indices.contains(pageIndex) ? document.pages[pageIndex].isBoard : false
            let strokeCount = document.loadedInk(targetPageID)?.strokes.count ?? 0
            let revision = document.canvasRevision(for: targetPageID)
            throttler.enqueue(CanvasSplitMutationPayload(
                revision: revision,
                pageIndex: pageIndex,
                isBoard: isBoard,
                strokeCount: strokeCount
            ))
        }
    }

    private func enqueueCurrentPageCanvasUpdate() {
        guard splitAuthoringSession != nil,
              let payload = makeCanvasMutationPayload(for: session.shownPage?.id) else { return }
        canvasChangeThrottler?.enqueue(payload)
    }

    private func makeCanvasMutationPayload(for pageID: UUID?) -> CanvasSplitMutationPayload? {
        let resolvedID = pageID ?? session.shownPage?.id ?? document.pages.first?.id
        guard let resolvedID else { return nil }
        let pageIndex = document.index(of: resolvedID) ?? session.currentPage
        let isBoard = document.pages.indices.contains(pageIndex) ? document.pages[pageIndex].isBoard : false
        let strokeCount = document.loadedInk(resolvedID)?.strokes.count ?? 0
        return CanvasSplitMutationPayload(
            revision: document.canvasRevision(for: resolvedID),
            pageIndex: pageIndex,
            isBoard: isBoard,
            strokeCount: strokeCount
        )
    }

    private func stopCanvasMutationSync() {
        if let token = canvasMutationObserverToken {
            document.removeCanvasMutationObserver(token)
            canvasMutationObserverToken = nil
        }
        canvasChangeThrottler?.cancel()
        canvasChangeThrottler = nil
    }

    private func syncSystemScreenSharingState() {
        guard externalDisplay.isConnected else {
            userDismissedScreenSharing = false
            return
        }
        isPreviewProjectionOn = false
        externalDisplay.simulatedExternalSize = nil
        if prefs.autoEnterScreenSharingOnMirror && !userDismissedScreenSharing && externalDisplay.canStartAutomatically {
            session.canvas?.setExternalProjectionActive(true)
        }
    }

    private func setPaperProjectionActive(_ active: Bool) {
        userDismissedScreenSharing = !active
        isPreviewProjectionOn = active && !externalDisplay.isConnected
        externalDisplay.simulatedExternalSize = isPreviewProjectionOn ? previewPreset.size : nil
        guard externalDisplay.isConnected, let canvas = session.canvas else { return }
        if !active { externalDisplay.pauseAutomaticStart(for: canvas) }
        canvas.setExternalProjectionActive(active)
    }

    private func handlePaperQuickActionNotification(_ note: Notification) {
        guard (note.object as? UUID) == document.id,
              let raw = note.userInfo?["action"] as? String,
              let action = PencilGestureAction(rawValue: raw) else { return }
        switch action {
        case .toggleLaserPointer:
            applyToolSelection(activeTool == .laser ? .pen : .laser, togglePopoverIfSame: false)
        case .toggleTape:
            applyToolSelection(activeTool == .tape ? .pen : .tape, togglePopoverIfSame: false)
        case .toggleAIAssistant:
            if aiCoordinator.pendingCaptureRect != nil {
                aiCoordinator.triggerNow()
            } else {
                mathRecognitionGuard.noteManualUserToggle()
                aiCoordinator.isAIEnabled.toggle()
                if aiCoordinator.isAIEnabled {
                    attachNativeAISnapshotProvider()
                } else {
                    closeAICard()
                }
            }
        default:
            break
        }
    }

    private func handleShowPageNotification(_ note: Notification) {
        guard (note.object as? UUID) == document.id,
              let page = note.userInfo?["page"] as? UUID,
              let idx = document.index(of: page) else { return }
        session.go(to: idx)
    }

    private func handlePhotoSelection(_ item: PhotosPickerItem?) {
        guard let item else { return }
        document.perform {
            defer { photoItem = nil }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { return }
                try await session.addPicture(data)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func handlePDFImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let run = pdfImport.flatMap { $0.isFinished ? nil : $0 } ?? PDFImportRun()
        pdfImport = run
        run.insert(url, into: session)
    }

    // MARK: - AI 结果卡状态映射

    private var currentAICardState: AIMathCardViewState {
        if isPinningAICard {
            return .loading(stageText: "正在高清渲染卡片并贴入纸张…")
        }
        switch aiCoordinator.state {
        case .capturing: return .loading(stageText: "正在截取当前页面高清晰度图像…")
        case .analyzing: return .loading(stageText: "视觉模型正在解析与生成公式图像…")
        case .completed(let res): return .result(res.analysisResult, elapsedSeconds: res.elapsedSeconds)
        case .failed(let msg): return .error(msg)
        default: return .hidden
        }
    }

    // MARK: - 工具映射与 Toolbox.shared 同步

    private func handleToolbarToolTap(_ tool: IBEditorTool) {
        showProjectionBubble = false
        applyToolSelection(tool, togglePopoverIfSame: true)
    }

    private func applyToolSelection(_ tool: IBEditorTool, togglePopoverIfSame: Bool) {
        if tool == .ruler {
            openStylePopoverTool = nil
            toolbox.isRulerActive.toggle()
            return
        }

        if tool == .text {
            openStylePopoverTool = nil
            activeTool = .text
            session.canvas?.setLaserModeActive(false)
            session.addText()
            return
        }

        if tool == .tape {
            let alreadyTape = (activeTool == .tape)
            activeTool = .tape
            session.canvas?.setLaserModeActive(false)
            if alreadyTape && togglePopoverIfSame {
                openStylePopoverTool = (openStylePopoverTool == .tape) ? nil : .tape
            } else {
                openStylePopoverTool = nil
                session.addTape(style: tapeState.style, bandWidth: tapeState.bandWidth)
            }
            return
        }

        if tool == .stickyNote {
            let alreadySticky = (activeTool == .stickyNote)
            activeTool = .stickyNote
            session.canvas?.setLaserModeActive(false)
            if alreadySticky && togglePopoverIfSame {
                openStylePopoverTool = (openStylePopoverTool == .stickyNote) ? nil : .stickyNote
            } else {
                openStylePopoverTool = nil
                _ = session.addStickyNote(style: prefs.stickyNoteStyle)
            }
            return
        }

        if tool == .laser {
            let alreadyLaser = (activeTool == .laser)
            if alreadyLaser && togglePopoverIfSame {
                openStylePopoverTool = (openStylePopoverTool == .laser) ? nil : .laser
                return
            }
            openStylePopoverTool = nil
            activeTool = .laser
            session.canvas?.setLaserStyle(prefs.laserSettings)
            session.canvas?.setLaserModeActive(true)
            return
        }

        // 退出激光笔工具态返回书写态，但保持外接投屏镜像持续不断开！
        session.canvas?.setLaserModeActive(false)

        let alreadyActive = (activeTool == tool)
        if alreadyActive && togglePopoverIfSame && tool.supportsStylePopover {
            withAnimation(IBMotion.easeFast) {
                openStylePopoverTool = (openStylePopoverTool == tool) ? nil : tool
            }
            return
        }

        openStylePopoverTool = nil
        activeTool = tool
        switch tool {
        case .pen, .pencil, .highlighter:
            writingStyle = prefs.toolbarStyle(tool, current: writingStyle)
            pushWritingStyleToToolbox()
        case .eraser:
            toolbox.take(.eraser)
        case .lasso:
            toolbox.take(.lasso)
        case .text, .tape, .stickyNote, .laser, .ruler:
            break
        }
    }

    private func applyFavoriteSlot(_ slot: FavoriteToolSlot) {
        session.canvas?.setLaserModeActive(false)
        writingStyle = IBWritingStyleState(slot: slot)
        pushWritingStyleToToolbox()
    }

    private func pushWritingStyleToToolbox() {
        activeTool = writingStyle.toolbarTool
        prefs.rememberWritingStyle(writingStyle)
        let pressureOff = !writingStyle.isPressureSensitive || prefs.pressureCurve == .off
        let pkInkType: PKInkingTool.InkType = {
            if pressureOff && (writingStyle.brushKind == .fountainPen || writingStyle.brushKind == .ballpoint || writingStyle.brushKind == .reed) {
                return .monoline
            }
            switch writingStyle.brushKind {
            case .fountainPen: return .fountainPen
            case .ballpoint: return .pen
            case .monoline: return .monoline
            case .pencil: return .pencil
            case .highlighter: return .marker
            case .watercolor: return .watercolor
            case .crayon: return .crayon
            case .reed:
                if #available(iOS 26, *) { return .reed }
                return .fountainPen
            }
        }()

        session.canvas?.setActiveDashStyle(writingStyle.dashStyle)

        let targetColorBytes = ToolPreset.bytes(of: writingStyle.color.uiColor)
        let targetWidth = writingStyle.lineWidth

        toolbox.takePen()
        if case .pen(let id) = toolbox.choice {
            toolbox.changePen(id) { preset in
                preset.ink = pkInkType.rawValue
                preset.color = targetColorBytes
                preset.width = targetWidth
            }
        }
    }

    private func addCurrentBrushToFavorites() {
        var bar = coursewareStore.favoriteToolBar
        if bar.addSlot(writingStyle.toFavoriteSlot()) {
            coursewareStore.favoriteToolBar = bar
        }
    }

    // MARK: - 原生纸张/PDF AI 截图、追问与贴回页面

    private func attachNativeAISnapshotProvider() {
        let contextProvider = makePaperCanvasAuthoringProvider()
        aiCoordinator.snapshotProvider = { [weak session] viewportRect, highlightPolygon in
            // 纯净截取 PageStackController.view，绝不包含顶部工具栏、左侧收藏条与悬浮胶囊
            session?.canvas?.capturePureCanvasSnapshot(
                viewportRect: viewportRect,
                highlightPolygon: highlightPolygon
            )
        }
        aiCoordinator.viewportToContentRectConverter = { viewportRect in
            viewportRect
        }
        aiCoordinator.surroundingContextProvider = { [weak document, weak session] in
            guard let document, let session else { return nil }
            return "纸张/PDF 笔记：《\(document.title)》，第 \(session.currentPage + 1) / \(document.pages.count) 页"
        }
        aiCoordinator.currentAnchorProvider = { [weak session] in
            NoteAIConversationAnchor(sceneKey: nil, pageIndex: session?.currentPage)
        }
        aiCoordinator.structuredContextProvider = { _ in
            await contextProvider.extractStructuredContextForVisionAI()
        }
        aiCoordinator.inkColorProvider = { [weak session] viewportRect in
            session?.canvas?.dominantInkColor(inViewportRect: viewportRect)
        }
        let fallbackInkColor = writingStyle.color.uiColor
        aiCoordinator.fallbackInkColorProvider = { fallbackInkColor }
    }

    private func triggerNativeAIAnalysis(taskModeOverride: AITaskMode? = nil) {
        attachNativeAISnapshotProvider()
        if session.inkSelectionCount > 0 {
            guard let capture = (session.canvas as? PageStackController)?.captureSelectedInkForAI() else {
                errorMessage = "无法读取当前选区，请重新圈选。"
                return
            }
            aiCoordinator.triggerForLasso(capture, mode: taskModeOverride ?? aiCoordinator.selectedTaskMode)
            return
        }
        if aiCoordinator.pendingCaptureRect != nil {
            aiCoordinator.triggerNow(taskModeOverride: taskModeOverride)
            return
        }
        let canvasBounds = session.canvas?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
        let insetX = min(56, canvasBounds.width * 0.08)
        let insetY = min(40, canvasBounds.height * 0.08)
        let captureRect = canvasBounds.insetBy(dx: insetX, dy: insetY)
        aiCoordinator.triggerForManualRect(captureRect, viewportBounds: canvasBounds, taskModeOverride: taskModeOverride)
    }

    private func pinNativeAICardToPage(html: String) {
        putAIImageOnPaper(html: html, width: 360, height: 2000, replacing: false)
    }

    private func replaceHandwritingWithFormulaInPaper(_ asset: AIStandaloneAsset) {
        putAIImageOnPaper(html: asset.renderedHTML, width: max(240, CGFloat(asset.preferredWidth)),
                          height: max(240, CGFloat(asset.preferredHeight) + 120), replacing: true)
    }

    private func pinStandaloneAIAssetToPaperPage(_ asset: AIStandaloneAsset) {
        putAIImageOnPaper(html: asset.renderedHTML, width: max(240, CGFloat(asset.preferredWidth)),
                          height: max(240, CGFloat(asset.preferredHeight) + 120), replacing: false)
    }

    private func putAIImageOnPaper(html: String, width: CGFloat, height: CGFloat, replacing: Bool) {
        guard !isPinningAICard, let canvas = session.canvas as? PageStackController,
              document.pages.indices.contains(session.currentPage),
              let result = aiCoordinator.latestResult, result.ownerSessionID == aiCoordinator.sessionID else { return }
        let pageID = document.pages[session.currentPage].id
        let changed = "当前页或选区与识别时不一致。已保留原笔迹，请回到原页重新圈选，或直接贴入公式。"
        if replacing && !canvas.canReplaceAIInk(result.inkSources) {
            errorMessage = changed
            return
        }
        isPinningAICard = true
        Task { @MainActor in
            defer { isPinningAICard = false }
            guard let image = await aiCoordinator.renderHTMLToImage(html: html, targetWidth: width, maxHeight: height) else {
                errorMessage = "生成公式图片失败。已保留卡片和笔迹，请重试。"
                return
            }
            do {
                let picture = try await Task.detached(priority: .userInitiated) { try PhotoImport.picture(image) }.value
                let file = try await document.package.writeAsset(picture.data, ext: picture.ext)
                guard !document.isReadOnly, session.canvas === canvas, result.id == aiCoordinator.latestResult?.id,
                      document.pages.indices.contains(session.currentPage), document.pages[session.currentPage].id == pageID else {
                    errorMessage = changed
                    return
                }
                if replacing {
                    guard canvas.replaceAIInk(result.inkSources, withFile: file, imageSize: picture.size) else {
                        errorMessage = changed
                        return
                    }
                } else {
                    let page = document.pages[session.currentPage].sheetSize
                    let fit = min(page.width * 0.55 / picture.size.width, page.height * 0.4 / picture.size.height)
                    session.addItem(.image(file: file), size: CGSize(width: picture.size.width * fit, height: picture.size.height * fit))
                }
                closeAICard()
            } catch {
                errorMessage = "无法插入图片，已保留卡片和笔迹。\(error.localizedDescription)"
            }
        }
    }

    private func closeAICard() {
        aiCoordinator.clearResult()
    }

    // MARK: - 页面管理与胶带辅助

    private func buildPageSummaries() -> [IBPageSummaryItem] {
        document.pages.enumerated().map { idx, page in
            let isPDF: Bool
            if case .pdf = page.background { isPDF = true } else { isPDF = false }
            return IBPageSummaryItem(
                id: page.id,
                pageIndex: idx,
                title: "第 \(idx + 1) 页",
                isPDF: isPDF,
                isBoard: page.isBoard,
                hasInk: page.inkHash != nil
            )
        }
    }

    private func revealAllTapesOnCurrentPage() {
        guard let page = session.shownPage else { return }
        for item in page.items where item.tape != nil {
            if !session.liftedTapes.contains(item.id) {
                session.toggleTape(item.id)
            }
        }
    }

    private func leaveEditor() {
        liveVoice.stop()
        teardownSplitAuthoringForExit()
        aiCoordinator.resetForDocumentSwitch()
        session.canvas?.select(nil)
        session.canvas?.setExternalProjectionActive(false)
        session.canvas?.setLaserModeActive(false)
        session.recorder.shutdown()
        if window?.linkReturn?.destination == document.id { window?.linkReturn = nil }
        if pane != .secondary { window?.closing = .library }
        close()
    }
}
