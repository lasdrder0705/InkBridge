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
    @State private var showPDFMorePopover = false
    @State private var showTemplateSettingsSheet = false
    @State private var showVersionHistorySheet = false
    @State private var showRenameDocumentAlert = false
    @State private var renameDocumentDraft = ""
    @State private var showCaptionEditAlert = false
    @State private var captionEditDraft = ""
    @State private var showImageMoreMenu = false
    @State private var showImageFormatSubmenu = false
    @State private var showPageJumpPopover = false
    @State private var pageJumpInput = ""
    @FocusState private var isPageJumpFieldFocused: Bool
    @State private var showAudioRecorderPill = false
    @State private var isAudioRecordingActive = false
    @State private var showStudyTimerPill = false
    @State private var isStudyTimerRunning = false
    @State private var fullScreenQADeskPayload: PaperFullScreenQADeskPayload?
    @State private var pageClipboardCount = 0
    @AppStorage("inkbridge.pdf.showStatusBar") private var showPDFStatusBar = false
    @State private var showProjectionBubble = false
    @State private var showSettingsSheet = false
    @State private var settingsInitialTab: InkBridgeSettingsModalView.SectionTab = .aiAssistant
    @State private var showInsertDialog = false
    @State private var importingPDF = false
    @State private var pdfImport: PDFImportRun?
    @State private var showingPhotoPicker = false
    @State private var showingSystemCamera = false
    @State private var photoItem: PhotosPickerItem?
    @State private var exportJob: ExportJob?
    @State private var showingFormatExportSheet = false
    @State private var errorMessage: String?

    private struct PaperFullScreenQADeskPayload: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    private var shouldShowExternalProjectionButton: Bool {
        externalDisplay.isConnected || externalDisplay.isSystemScreenCaptured || isAnyProjectionOrSharingActive
    }

    // 投屏与系统屏幕镜像自动共享状态（与激光笔工具解耦：边投屏边书写，切笔不断开外接屏）
    @State private var previewPreset: IBProjectorAspectPreset = IBProjectorAspectPreset.allPresets[0]
    private var isExternalProjectionOn: Bool { session.ownsExternalProjection }
    @State private var userDismissedScreenSharing = false
    @State private var isLeavingEditor = false
    @State private var isPreviewProjectionOn = false

    // AI 光栅化贴入状态、实时语音看屏协同（Skydive）与每窗口独立实时讲题控制器
    @State private var isPinningAICard = false
    @State private var paperAnchoredRectSelection: PaperAnchoredRectSelection?
    private var paperRectSelection: CGRect? { paperAnchoredRectSelection?.viewportRect }
    @State private var didCopyPaperRectSnapshot = false
    @State private var paperLassoBarWidth: CGFloat = 0
    @StateObject private var lessonOwner = LessonSessionOwner(windowID: "paper-\(UUID().uuidString)")
    private var liveVoice: LiveVoiceSessionController { lessonOwner.liveVoice }
    private var lessonController: LessonSessionController { lessonOwner.controller }
    @State private var isLessonBoardExpanded = true
    @State private var lessonPanelOffset: CGSize = .zero
    @GestureState private var lessonPanelLiveDrag: CGSize = .zero
    @State private var lessonSourceRevisionCounter: Int = 1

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
            .sheet(isPresented: $showingFormatExportSheet) {
                DocumentExportSheet(
                    documentTitle: document.title,
                    availableFormats: [.pdf, .html],
                    onOpenAdvancedPDF: {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(220))
                            exportJob = ExportJob(document: document, choosing: true, current: session.currentPage)
                        }
                    },
                    performExport: { format, progress in
                        let input = NotebookExporter.Input(document: document)
                        switch format {
                        case .pdf:
                            var opts = NotebookExporter.Options()
                            opts.evenHighlights = EvenHighlights.isOn
                            let url = try await NotebookExporter.export(input, options: opts, progress: progress)
                            return [url]
                        case .html:
                            let opts = NotebookHTMLExporter.Options(paper: true, evenHighlights: EvenHighlights.isOn)
                            let url = try await NotebookHTMLExporter.export(input, options: opts, progress: progress)
                            return [url]
                        case .snapshotPNG:
                            let urls = try await NotebookExporter.exportImages(input, progress: progress)
                            return urls
                        }
                    }
                )
                .appModels()
            }
            .sheet(item: $exportJob) { job in
                ExportSheet(job: job)
                    .presentationCornerRadius(Radius.sheet)
                    .appModels()
            }
            .sheet(isPresented: $showSettingsSheet) {
                InkBridgeSettingsModalView(initialTab: settingsInitialTab)
                    .appModels()
                    .presentationSizing(.page)
            }
            .sheet(isPresented: $showTemplateSettingsSheet) {
                PDFTemplateSettingsSheetView(
                    document: document,
                    currentPageIndex: session.currentPage,
                    onApply: { template, color, applyAll in
                        guard let page = session.shownPage else { return }
                        document.applyTemplateSettings(
                            template: template,
                            color: color,
                            pageID: page.id,
                            applyToAllTemplatePages: applyAll
                        )
                        InkBridgeDiagnosticLogger.shared.log(
                            .canvas,
                            action: "pdf.template.apply",
                            detail: "template=\(template.rawValue) color=\(color.rawValue) all=\(applyAll)"
                        )
                        showSplitSavedNotice("已应用「\(template.displayName)」模板")
                    }
                )
                .presentationSizing(.page)
            }
            .sheet(isPresented: $showVersionHistorySheet) {
                PDFVersionHistorySheetView(
                    document: document,
                    currentPageThumbnailProvider: {
                        guard let page = session.shownPage else { return nil }
                        return await document.thumbnail(for: page, night: false)
                    },
                    onRestored: {
                        session.refreshUndoState()
                        showSplitSavedNotice("已恢复至选定历史版本")
                    },
                    onClose: {
                        showVersionHistorySheet = false
                    }
                )
                .presentationSizing(.page)
            }
            .fullScreenCover(isPresented: $showingSystemCamera) {
                PhotoCamera(
                    take: { data in
                        document.perform {
                            do {
                                try await session.addPicture(data)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    },
                    done: {
                        showingSystemCamera = false
                    }
                )
            }
            .fullScreenCover(item: $fullScreenQADeskPayload) { payload in
                HomeQADeskView(
                    initialAutoSubmitImage: payload.image,
                    backButtonTitle: "返回笔记",
                    onClose: {
                        fullScreenQADeskPayload = nil
                    }
                )
                .appModels()
            }
            .alert("重命名笔记", isPresented: $showRenameDocumentAlert) {
                TextField("笔记标题", text: $renameDocumentDraft)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    document.rename(renameDocumentDraft)
                }
            }
            .alert("编辑图片说明文字", isPresented: $showCaptionEditAlert) {
                TextField("输入说明文字", text: $captionEditDraft)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    session.setSelectedImageCaption(captionEditDraft)
                }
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
        .overlay(alignment: .bottomLeading) {
            liveVoicePillLayer
        }
        .statusBarHidden((!showPDFStatusBar && Device.isPad) || isFullscreen)
        .ibToolNameOverlay()
        .overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
            stylePopoverOverlay(anchors: anchors)
        }
    }

    private var editorDocumentLifecycle: some View {
        editorCoreLayout
            .onAppear(perform: handleOnAppear)
            .onDisappear {
                session.onInteractivePlacementCompleted = nil
                lessonOwner.detachHost()
                teardownSplitAuthoringForExit()
                aiCoordinator.resetForDocumentSwitch()
                session.recorder.shutdown()
            }
            .onChange(of: isCovered) { _, covered in
                if covered {
                    paperAnchoredRectSelection = nil
                    lessonController.pause()
                    liveVoice.stop()
                    if session.mode == .presenting {
                        session.enter(.writing)
                    }
                    session.canvas?.setExternalProjectionActive(false)
                } else {
                    syncSystemScreenSharingState()
                }
            }
            .onChange(of: document.id) { _, _ in
                paperAnchoredRectSelection = nil
                lessonController.endSession()
                liveVoice.stop()
                bindPaperAIConversationDocument()
                attachLiveVoicePaperSurface()
                bindPaperLessonCallbacks()
            }
            .onChange(of: session.currentPage) { _, _ in
                validateOrClearPaperAnchoredRectSelection()
                aiCoordinator.invalidatePendingViewport()
                enqueueCurrentPageCanvasUpdate()
                if lessonController.isSessionActive,
                   let targetPageID = lessonController.state.source.pageID,
                   targetPageID != session.shownPage?.id {
                    lessonController.pause()
                    LessonExternalProjectionHub.shared.clear(windowID: lessonController.windowID)
                    externalDisplay.clearLessonProjectionOverlay()
                }
            }
            .onChange(of: session.pageFlow) { _, _ in
                validateOrClearPaperAnchoredRectSelection()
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
    }

    private var editorNotificationReceivers: some View {
        editorDocumentLifecycle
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
                if activeTool.isWritingTool {
                    pushWritingStyleToToolbox()
                } else {
                    session.canvas?.setWritingStyle(writingStyle)
                }
            }
    }

    private var editorLifecycleWrapped: some View {
        editorNotificationReceivers
            .onChange(of: toolbox.choice) { _, choice in
                // 双击或轻捏触发的切换也要反映到工具栏，防止界面仍在编辑另一件工具。
                let tool: IBEditorTool = switch choice {
                case .pen: writingStyle.toolbarTool
                case .eraser: .eraser
                case .lasso: .lasso
                }
                guard tool != activeTool else { return }
                openStylePopoverTool = nil
                paperAnchoredRectSelection = nil
                session.canvas?.setLaserModeActive(false)
                session.canvas?.setPaperInteractiveToolMode(.none)
                activeTool = tool
            }
            .onChange(of: prefs.lassoMode) { _, newMode in
                if newMode == .rectangle {
                    session.canvas?.clearInkSelection()
                } else {
                    paperAnchoredRectSelection = nil
                }
            }
            .onChange(of: displayedTool) { _, nextTool in
                if nextTool != .lasso {
                    paperAnchoredRectSelection = nil
                }
            }
            .onChange(of: document.isReadOnly) { _, isReadOnly in
                if isReadOnly {
                    paperAnchoredRectSelection = nil
                }
            }
            .onChange(of: document.pages.map(\.id)) { _, pageIDs in
                if let anchored = paperAnchoredRectSelection, let pageID = anchored.pageID {
                    if let updatedIdx = pageIDs.firstIndex(of: pageID) {
                        if updatedIdx != anchored.pageIndex {
                            paperAnchoredRectSelection?.pageIndex = updatedIdx
                        }
                        validateOrClearPaperAnchoredRectSelection()
                    } else {
                        paperAnchoredRectSelection = nil
                    }
                }
            }
            .onChange(of: session.isEditingText) { _, isEditing in
                if !isEditing && activeTool == .text {
                    pushWritingStyleToToolbox()
                }
            }
            .onChange(of: activeTopChromeHeight) { _, newInset in
                session.topFloatingChromeInset = newInset
            }
            .onChange(of: prefs.stickyNoteStyle) { _, newStyle in
                session.canvas?.setStickyNoteToolStyle(newStyle)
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
            lassoMode: prefs.lassoMode,
            laserMode: prefs.laserSettings.mode,
            laserColor: prefs.laserSettings.color.swiftUIColor,
            isRulerActive: toolbox.isRulerActive,
            canUndo: session.canUndoFromBar,
            canRedo: session.canRedoFromBar,
            isAIEnabled: aiCoordinator.isAIEnabled,
            isProjecting: isAnyProjectionOrSharingActive,
            showsExternalProjectionButton: shouldShowExternalProjectionButton,
            isPageDrawerOpen: showPageDrawer,
            isAudioRecording: isAudioRecordingActive,
            isStudyTimerActive: isStudyTimerRunning || showStudyTimerPill,
            onBackToLibrary: leaveEditor,
            onShare: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showingFormatExportSheet = true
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
            onAddImage: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showingPhotoPicker = true
            },
            onToggleAudioRecorder: {
                openStylePopoverTool = nil
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showAudioRecorderPill.toggle()
                }
            },
            onToggleStudyTimer: {
                openStylePopoverTool = nil
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showStudyTimerPill.toggle()
                }
            },
            onTogglePageManager: {
                openStylePopoverTool = nil
                showProjectionBubble = false
                showPDFMorePopover = false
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
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showPDFMorePopover.toggle()
                }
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
                isCovered: isCovered,
                suppressAutoFirstResponder: splitAuthoringSession != nil,
                onCanvasTouchDown: {
                    splitAuthoringSession?.endEditorEditingIfFocused()
                }
            )
                .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))

            if displayedTool == .lasso && prefs.lassoMode == .rectangle && !isCovered && !document.isReadOnly {
                PaperRectMarqueeOverlayRepresentable(
                    anchoredSelection: $paperAnchoredRectSelection,
                    pageStackProvider: { [weak session] in
                        session?.canvas as? PageStackController
                    },
                    fallbackPageIndex: session.currentPage,
                    pageIDForIndex: { idx in
                        document.pages.indices.contains(idx) ? document.pages[idx].id : nil
                    }
                )
                .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))
                .zIndex(14)
            }

            AIStagingStrokeOverlayRepresentable(stagingView: liveVoice.committer.stagingOverlayView)
                .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))
                .allowsHitTesting(false)
                .zIndex(17)

            if lessonController.isSessionActive && shouldShowPaperCanvasLessonOverlay && !isCovered {
                LessonCanvasOverlayView(controller: lessonController)
                    .ignoresSafeArea(Device.isPad ? .keyboard : .all, edges: projectedCanvasSize != nil ? [] : (isFullscreen ? .all : .bottom))
                    .allowsHitTesting(false)
                    .zIndex(17.5)
            }

            projectionFrameLayer
            favoritesBarLayer
            notabilityFloatingChromeLayer
            fullscreenToolboxLayer
            aiFloatingLayers
            if lessonController.isPresented && !isCovered {
                embeddedPaperLessonBoardLayer
                    .zIndex(27)
            }
            if projectedCanvasSize != nil && lessonController.isSessionActive && !isCovered {
                teacherExternalProjectionLessonControls
                    .zIndex(35)
            }
            paperLassoActionBarLayer
            imageSelectionActionBarLayer
            imageCropBarLayer
            canvasPasteOverlayLayer
            pdfTopRightQuickCapsuleLayer
            pdfMoreMenuOverlayLayer
            floatingUtilityPillsLayer
            pageDrawerLayer
            projectionBubbleLayer
            radialPaletteLayer
            pageIndicatorLayer
            pageJumpOverlayLayer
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
                lassoMode: prefs.lassoMode,
                tapeStyle: tapeState.style,
                stickyNoteStyle: prefs.stickyNoteStyle,
                laserSettings: prefs.laserSettings,
                isRulerActive: toolbox.isRulerActive,
                canUndo: session.canUndoFromBar,
                canRedo: session.canRedoFromBar,
                isAIEnabled: aiCoordinator.isAIEnabled,
                isProjecting: isAnyProjectionOrSharingActive,
                showsExternalProjectionButton: shouldShowExternalProjectionButton,
                rendersDetachedTopLeftBackButton: true,
                isPageDrawerOpen: showPageDrawer,
                isStylePopoverOpen: openStylePopoverTool != nil,
                showsLeftFavoritesBar: showFavoritesInFloatingPaper,
                isAudioRecording: isAudioRecordingActive,
                isStudyTimerActive: isStudyTimerRunning || showStudyTimerPill,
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
                    session.canvas?.setTapeToolConfiguration(style: style, bandWidth: CGFloat(tapeState.bandWidth))
                    session.applyTapeStyle(style, bandWidth: tapeState.bandWidth)
                },
                onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                onCoverAllTapes: { session.coverAllTapes() },
                onSelectStickyNoteStyle: { style in
                    prefs.stickyNoteStyle = style
                    session.canvas?.setStickyNoteToolStyle(style)
                },
                onAddStickyNote: {
                    _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                    if activeTool == .stickyNote {
                        pushWritingStyleToToolbox()
                    }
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
                onSelectLassoMode: { mode in
                    prefs.lassoMode = mode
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
                onAddImage: {
                    openStylePopoverTool = nil
                    showProjectionBubble = false
                    showingPhotoPicker = true
                },
                onToggleAudioRecorder: {
                    openStylePopoverTool = nil
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showAudioRecorderPill.toggle()
                    }
                },
                onToggleStudyTimer: {
                    openStylePopoverTool = nil
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showStudyTimerPill.toggle()
                    }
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
                    openStylePopoverTool = nil
                    showProjectionBubble = false
                    showingFormatExportSheet = true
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
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showPDFMorePopover.toggle()
                    }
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
                lassoMode: prefs.lassoMode,
                tapeStyle: tapeState.style,
                stickyNoteStyle: prefs.stickyNoteStyle,
                laserMode: prefs.laserSettings.mode,
                laserSettings: prefs.laserSettings,
                isRulerActive: toolbox.isRulerActive,
                canUndo: session.canUndoFromBar,
                canRedo: session.canRedoFromBar,
                isAIEnabled: aiCoordinator.isAIEnabled,
                isProjecting: isAnyProjectionOrSharingActive,
                showsExternalProjectionButton: shouldShowExternalProjectionButton,
                isPageDrawerOpen: showPageDrawer,
                isStylePopoverOpen: openStylePopoverTool != nil,
                isAudioRecording: isAudioRecordingActive,
                isStudyTimerActive: isStudyTimerRunning || showStudyTimerPill,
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
                    session.canvas?.setTapeToolConfiguration(style: style, bandWidth: CGFloat(tapeState.bandWidth))
                    session.applyTapeStyle(style, bandWidth: tapeState.bandWidth)
                },
                onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                onCoverAllTapes: { session.coverAllTapes() },
                onSelectStickyNoteStyle: { style in
                    prefs.stickyNoteStyle = style
                    session.canvas?.setStickyNoteToolStyle(style)
                },
                onAddStickyNote: {
                    _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                    if activeTool == .stickyNote {
                        pushWritingStyleToToolbox()
                    }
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
                onSelectLassoMode: { mode in
                    prefs.lassoMode = mode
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
                onAddImage: {
                    openStylePopoverTool = nil
                    showingPhotoPicker = true
                },
                onToggleAudioRecorder: {
                    openStylePopoverTool = nil
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showAudioRecorderPill.toggle()
                    }
                },
                onToggleStudyTimer: {
                    openStylePopoverTool = nil
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showStudyTimerPill.toggle()
                    }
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
        // 严禁在自由套索或方形套索选框内部中央渲染 AI 思考内容/扫描覆盖层
        if displayedTool == .lasso || activeVisiblePaperRectSelection != nil || session.inkSelectionCount > 0 {
            return false
        }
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
                        onQuickAction: quickHandler,
                        onTeach: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? {
                            startTeachingFromPaperPill()
                        } : nil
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
                onTeachResult: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result in
                    startTeachingFromPaperAnalysisResult(result, startStepIndex: 0)
                } : nil,
                onTeachFromStep: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result, stepIdx in
                    startTeachingFromPaperAnalysisResult(result, startStepIndex: stepIdx)
                } : nil,
                onTeachAsset: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { result, asset in
                    startTeachingFromPaperAsset(result: result, asset: asset)
                } : nil,
                onResumeHistoryLesson: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { recordID in
                    closeAICard()
                    isLessonBoardExpanded = true
                    lessonController.restoreFromHistory(recordID: recordID)
                } : nil,
                onTeachHistoryThread: UnifiedAIServiceStore.shared.bindings.teaching.isEnabled ? { thread in
                    startTeachingFromPaperHistoryThread(thread)
                } : nil,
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

    private func copyPaperRectSnapshot(_ rect: CGRect) {
        let canvasBounds = session.canvas?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: stageWidth, height: stageHeight)
        let clipped = rect.intersection(canvasBounds)
        guard !clipped.isNull, clipped.width >= 8, clipped.height >= 8,
              let pngData = session.canvas?.capturePureCanvasSnapshot(viewportRect: clipped, highlightPolygon: nil),
              let image = UIImage(data: pngData, scale: 2.0) else { return }
        UIPasteboard.general.image = image
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        didCopyPaperRectSnapshot = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1400))
            didCopyPaperRectSnapshot = false
        }
    }

    /// 校验纸张/PDF 方形选框是否仍应保留：锚定页必须未被删除，且仍在 `PageStack.liveVoiceVisiblePages` 排布/可见页集合中。
    static func shouldRetainPaperAnchoredRectSelection(
        _ anchored: PaperAnchoredRectSelection?,
        existingPageIDs: [UUID],
        visiblePageIndices: Set<Int>
    ) -> Bool {
        guard let anchored else { return false }
        if let pageID = anchored.pageID, !existingPageIDs.contains(pageID) {
            return false
        }
        return visiblePageIndices.contains(anchored.pageIndex)
    }

    /// 校验纸张/PDF 方形框选是否仍然有效且在当前画布视口内可截（锚定页仍在可见页列表且视口交集 >= 8×8pt）。
    static func resolveActivePaperRectSelection(
        _ anchored: PaperAnchoredRectSelection?,
        visiblePageIndices: Set<Int>,
        canvasBounds: CGRect
    ) -> PaperAnchoredRectSelection? {
        guard let anchored,
              visiblePageIndices.contains(anchored.pageIndex),
              !canvasBounds.isNull, !canvasBounds.isEmpty else {
            return nil
        }
        let clipped = anchored.viewportRect.intersection(canvasBounds)
        guard !clipped.isNull, clipped.width >= 8, clipped.height >= 8 else {
            return nil
        }
        return anchored
    }

    private var activeVisiblePaperRectSelection: PaperAnchoredRectSelection? {
        guard displayedTool == .lasso,
              prefs.lassoMode == .rectangle,
              !isCovered,
              !document.isReadOnly,
              let anchored = paperAnchoredRectSelection,
              let pageStack = session.canvas as? PageStackController else {
            return nil
        }
        let visibleIndices = Set(pageStack.liveVoiceVisiblePages.map(\.index))
        return Self.resolveActivePaperRectSelection(
            anchored,
            visiblePageIndices: visibleIndices,
            canvasBounds: pageStack.canvasViewportBounds
        )
    }

    private func validateOrClearPaperAnchoredRectSelection() {
        guard let anchored = paperAnchoredRectSelection else { return }
        let existingIDs = document.pages.map(\.id)
        if let pageID = anchored.pageID, !existingIDs.contains(pageID) {
            paperAnchoredRectSelection = nil
            return
        }
        guard let pageStack = session.canvas as? PageStackController else { return }
        let visibleIndices = Set(pageStack.liveVoiceVisiblePages.map(\.index))
        if !Self.shouldRetainPaperAnchoredRectSelection(
            anchored,
            existingPageIDs: existingIDs,
            visiblePageIndices: visibleIndices
        ) {
            paperAnchoredRectSelection = nil
        }
    }

    @ViewBuilder
    private var paperLassoActionBarLayer: some View {
        if let anchored = activeVisiblePaperRectSelection {
            let selRect = anchored.viewportRect
            let teachingEnabled = UnifiedAIServiceStore.shared.bindings.teaching.isEnabled
            let safeW = max(stageWidth, 360)
            let safeH = max(stageHeight, 360)
            let isVisibleOnStage = selRect.intersects(CGRect(x: 0, y: 0, width: safeW, height: safeH))
            let minTopY = max(activeTopChromeHeight + 30, 56)
            let preferAboveY = selRect.minY - 28
            let fallbackBelowY = min(safeH - 28, selRect.maxY + 28)
            let barCenterY = (preferAboveY >= minTopY) ? preferAboveY : max(minTopY, fallbackBelowY)
            let fallbackHalf: CGFloat = teachingEnabled ? 176 : 138
            let halfW = min(paperLassoBarWidth > 40 ? paperLassoBarWidth * 0.5 : fallbackHalf, max(80, safeW * 0.5 - 12))
            let barCenterX = min(max(selRect.midX, halfW + 12), max(halfW + 12, safeW - halfW - 12))

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    InkBridgeIcon(.lassoRect, size: 12.5, color: IBColor.accent)
                    Text("已框选区域")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textSecondary)
                        .lineLimit(1)
                }

                Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                Button("发给 AI") {
                    if !aiCoordinator.isAIEnabled {
                        mathRecognitionGuard.noteManualUserToggle()
                        aiCoordinator.isAIEnabled = true
                    }
                    triggerNativeAIAnalysis()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IBColor.accent)
                .buttonStyle(.plain)
                .accessibilityIdentifier("paper.lasso.rect.sendAI")

                if teachingEnabled {
                    Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                    Button {
                        startTeachingFromPaperRect(anchored)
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
                    .accessibilityIdentifier("paper.lasso.teachWithBackdrop")
                }

                Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                Button {
                    copyPaperRectSnapshot(selRect)
                } label: {
                    HStack(spacing: 3.5) {
                        InkBridgeIcon(didCopyPaperRectSnapshot ? .check : .copy, size: 12, color: didCopyPaperRectSnapshot ? IBColor.success : IBColor.textPrimary)
                        Text(didCopyPaperRectSnapshot ? "已复制" : "截图复制")
                            .font(IBFont.caption)
                            .foregroundStyle(didCopyPaperRectSnapshot ? IBColor.success : IBColor.textPrimary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paper.lasso.rect.copySnapshot")

                Button {
                    paperAnchoredRectSelection = nil
                } label: {
                    InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(IBColor.surfaceSunken))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消方形框选")
                .accessibilityIdentifier("paper.lasso.rect.dismiss")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .ibLiquidGlass(in: Capsule())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                if w > 40 { paperLassoBarWidth = w }
            }
            .position(x: barCenterX, y: barCenterY)
            .opacity(isVisibleOnStage ? 1 : 0)
            .allowsHitTesting(isVisibleOnStage)
            .transaction { $0.animation = nil }
            .zIndex(24)
        } else if session.inkSelectionCount > 0,
           !isCovered,
           !document.isReadOnly,
           let selRect = session.inkSelectionViewportRect {
            let quickTints: [UInt32] = [0x1416_1AFF, 0x1E4F_B8FF, 0xD93F_3BFF, 0x248A_4EFF]
            let safeW = max(stageWidth, 360)
            let safeH = max(stageHeight, 360)
            let minTopY = max(activeTopChromeHeight + 30, 56)
            let preferAboveY = selRect.minY - 30
            let fallbackBelowY = min(safeH - 76, selRect.maxY + 32)
            let barCenterY = (preferAboveY >= minTopY) ? preferAboveY : max(minTopY, fallbackBelowY)
            let halfEstimatedW: CGFloat = min(230, safeW * 0.46)
            let barCenterX = min(max(selRect.midX, halfEstimatedW + 14), max(halfEstimatedW + 14, safeW - halfEstimatedW - 14))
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

                if UnifiedAIServiceStore.shared.bindings.teaching.isEnabled {
                    Rectangle().fill(IBColor.line).frame(width: 1, height: 14)

                    Button("讲手写") {
                        startTeachingFromPaperLasso(preferredMode: .inkOnly)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IBColor.textPrimary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("paper.lasso.teachInkOnly")

                    Button {
                        startTeachingFromPaperLasso(preferredMode: .composite)
                    } label: {
                        HStack(spacing: 3) {
                            InkBridgeIcon(.aiTutor, size: 12, color: IBColor.accent)
                            Text("连底图讲")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(IBColor.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("paper.lasso.teachWithBackdrop")
                }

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
            .position(x: barCenterX, y: barCenterY)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
            .zIndex(24)
        }
    }

    @ViewBuilder
    private var pageDrawerLayer: some View {
        if showPageDrawer {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                PDFPagePreviewSidebarView(
                    document: document,
                    currentIndex: session.currentPage,
                    hasClipboardPages: pageClipboardCount > 0 && !session.pageClipboard.isEmpty,
                    onSelectPage: { idx in
                        session.go(to: idx)
                    },
                    onToggleBookmark: { pageID in
                        if let page = document.pages.first(where: { $0.id == pageID }) {
                            document.setBookmark(page.bookmark == nil ? "" : nil, forPage: pageID)
                        }
                    },
                    onAddPageAfter: { idx in
                        session.addPage(after: idx)
                        InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.page.add", detail: "after=\(idx)")
                    },
                    onAddCoverPage: {
                        document.insertCoverPage(before: 0)
                        session.go(to: 0)
                        InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.page.addCover")
                    },
                    onCutPages: { pageIDs in
                        Task { @MainActor in
                            let snaps = await document.snapshotPagesForClipboard(pageIDs)
                            guard !snaps.isEmpty else { return }
                            session.pageClipboard = snaps
                            pageClipboardCount = snaps.count
                            if document.pages.count > pageIDs.count {
                                document.removePages(pageIDs, actionName: "剪切页面")
                            } else {
                                document.removePages(pageIDs, actionName: "剪切页面")
                            }
                            showSplitSavedNotice("已剪切 \(snaps.count) 页")
                        }
                    },
                    onCopyPages: { pageIDs in
                        Task { @MainActor in
                            let snaps = await document.snapshotPagesForClipboard(pageIDs)
                            guard !snaps.isEmpty else { return }
                            session.pageClipboard = snaps
                            pageClipboardCount = snaps.count
                            showSplitSavedNotice("已拷贝 \(snaps.count) 页，可在任意页点「粘贴」")
                        }
                    },
                    onPastePagesAfter: { idx in
                        guard !session.pageClipboard.isEmpty else { return }
                        if let pos = document.pasteCopiedPages(session.pageClipboard, at: idx + 1) {
                            session.go(to: pos)
                            showSplitSavedNotice("已粘贴 \(session.pageClipboard.count) 页")
                        }
                    },
                    onRotatePages: { pageIDs in
                        Task { @MainActor in
                            await document.rotatePagesClockwise(pageIDs)
                            session.refreshUndoState()
                            InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.page.rotate", detail: "count=\(pageIDs.count)")
                        }
                    },
                    onDuplicateBackgrounds: { pageIDs in
                        if let pos = document.duplicatePageBackgrounds(pageIDs) {
                            session.go(to: pos)
                            showSplitSavedNotice("已复制干净背景页")
                        }
                    },
                    onDuplicatePages: { pageIDs in
                        Task { @MainActor in
                            if let pos = await document.duplicatePages(pageIDs) {
                                session.go(to: pos)
                            }
                        }
                    },
                    onCreateTemplateFromPage: { pageID in
                        createReusableTemplate(fromPageID: pageID)
                    },
                    onClearPages: { pageIDs in
                        Task { @MainActor in
                            await document.clearPages(pageIDs)
                            session.refreshUndoState()
                            showSplitSavedNotice("已清除所选页面手写与贴图，保留原底图")
                        }
                    },
                    onDeletePages: { pageIDs in
                        document.removePages(pageIDs, actionName: "删除页面")
                        session.refreshUndoState()
                    },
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
    private var pdfTopRightQuickCapsuleLayer: some View {
        if isNotabilityFloating && !isCovered && !isFullscreen {
            HStack(spacing: 4) {
                Button {
                    openStylePopoverTool = nil
                    showProjectionBubble = false
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showPDFMorePopover.toggle()
                    }
                } label: {
                    InkBridgeIcon(.more, size: 17, color: showPDFMorePopover ? IBColor.accent : IBColor.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("PDF 文档设置与版本历史")
                .accessibilityIdentifier("pdf.topRight.more")

                Button {
                    openStylePopoverTool = nil
                    showProjectionBubble = false
                    showPDFMorePopover = false
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showPageDrawer.toggle()
                    }
                } label: {
                    InkBridgeIcon(.pages, size: 17, color: showPageDrawer ? IBColor.accent : IBColor.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开页面预览栏")
                .accessibilityIdentifier("pdf.topRight.pages")
            }
            .padding(.horizontal, 6)
            .frame(height: 40)
            .ibLiquidGlass(in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 12)
            .padding(.trailing, showPageDrawer ? 248 : 14)
            .zIndex(26)
        }
    }

    @ViewBuilder
    private var pdfMoreMenuOverlayLayer: some View {
        if showPDFMorePopover && !isCovered {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(IBMotion.easeFast) {
                        showPDFMorePopover = false
                    }
                }
                .zIndex(32)

            PDFMoreMenuPopoverCard(
                document: document,
                pageFlow: session.pageFlow,
                showStatusBar: $showPDFStatusBar,
                onQuickExportPDF: {
                    showPDFMorePopover = false
                    exportJob = ExportJob(document: document, choosing: false, current: session.currentPage)
                    InkBridgeDiagnosticLogger.shared.log(.export, action: "pdf.quickExport", detail: "pages=\(document.pages.count)")
                },
                onExportAs: {
                    showPDFMorePopover = false
                    showingFormatExportSheet = true
                },
                onStartStudySession: {
                    showPDFMorePopover = false
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showStudyTimerPill = true
                    }
                },
                onOpenTemplateSettings: {
                    showPDFMorePopover = false
                    showTemplateSettingsSheet = true
                },
                onFitWidth: {
                    showPDFMorePopover = false
                    session.canvas?.fit(.width)
                },
                onSelectPageFlow: { flow in
                    session.pageFlow = flow
                    InkBridgeDiagnosticLogger.shared.log(.settings, action: "pdf.pageFlow", detail: flow.rawValue)
                },
                onRenameDocument: {
                    showPDFMorePopover = false
                    renameDocumentDraft = document.title
                    showRenameDocumentAlert = true
                },
                onOpenVersionHistory: {
                    showPDFMorePopover = false
                    document.loadVersionSnapshots()
                    showVersionHistorySheet = true
                },
                onOpenGeneralSettings: {
                    showPDFMorePopover = false
                    settingsInitialTab = .general
                    showSettingsSheet = true
                },
                onOpenPencilSettings: {
                    showPDFMorePopover = false
                    settingsInitialTab = .applePencil
                    showSettingsSheet = true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, isNotabilityFloating ? 58 : 10)
            .padding(.trailing, showPageDrawer ? 250 : 16)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
            .zIndex(33)
        }
    }

    @ViewBuilder
    private var canvasPasteOverlayLayer: some View {
        if let req = session.canvasPasteMenu, !isCovered, !document.isReadOnly {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { session.canvasPasteMenu = nil }
                .zIndex(31)

            let clampedX = min(max(req.pointInView.x, 60), max(60, stageWidth - 60))
            let clampedY = min(max(req.pointInView.y - 38, max(activeTopChromeHeight + 28, 56)), max(80, stageHeight - 56))

            Button {
                let targetPoint = req.stackPoint
                session.canvasPasteMenu = nil
                session.inkMenu = nil
                if req.hasInk {
                    _ = session.canvas?.pasteInk(at: targetPoint)
                } else if req.hasImage {
                    _ = session.canvas?.pastePicture(at: targetPoint, placing: .here)
                } else if req.hasText, let text = UIPasteboard.general.string {
                    _ = session.canvas?.pasteText(text, at: targetPoint)
                }
                InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.blankLongPress.paste")
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.pasteCanvas, size: 14, color: .white)
                    Text("粘贴")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Capsule().fill(Color(red: 0.14, green: 0.145, blue: 0.17).opacity(0.95)))
                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .position(x: clampedX, y: clampedY)
            .accessibilityIdentifier("pdf.blank.pasteButton")
            .zIndex(32)
        }
    }

    @ViewBuilder
    private var imageCropBarLayer: some View {
        if session.crop != nil, !isCovered {
            HStack(spacing: 10) {
                Text("裁剪图片")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 14)
                Button("重置") {
                    session.canvas?.resetCrop()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)

                Button("取消") {
                    session.canvas?.endCrop(keeping: false)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .buttonStyle(.plain)

                Button("完成") {
                    session.canvas?.endCrop(keeping: true)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(Color(red: 0.22, green: 0.51, blue: 0.98)))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Capsule().fill(Color(red: 0.14, green: 0.145, blue: 0.17).opacity(0.95)))
            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, max(activeTopChromeHeight + 12, 62))
            .zIndex(34)
        }
    }

    @ViewBuilder
    private var imageSelectionActionBarLayer: some View {
        if let item = session.selectedItem,
           item.assetFile != nil,
           session.crop == nil,
           !isCovered,
           !document.isReadOnly,
           let rect = session.selectionViewportRect {
            let safeW = max(stageWidth, 360)
            let safeH = max(stageHeight, 360)
            let barCenterX = min(max(rect.midX, 176), max(176, safeW - 176))
            let barCenterY = min(max(rect.midY, max(activeTopChromeHeight + 48, 86)), max(100, safeH - 84))

            PDFImageSelectionActionBar(
                item: item,
                showMoreMenu: $showImageMoreMenu,
                showFormatSubmenu: $showImageFormatSubmenu,
                onCrop: {
                    showImageMoreMenu = false
                    showImageFormatSubmenu = false
                    session.canvas?.beginCrop()
                },
                onDuplicate: {
                    showImageMoreMenu = false
                    showImageFormatSubmenu = false
                    session.duplicateSelection()
                },
                onCut: {
                    showImageMoreMenu = false
                    showImageFormatSubmenu = false
                    session.cutSelectionToPasteboard()
                },
                onCopy: {
                    showImageMoreMenu = false
                    showImageFormatSubmenu = false
                    session.copySelectionToPasteboard()
                    showSplitSavedNotice("已拷贝图片")
                },
                onToggleLock: {
                    session.toggleSelectionLock()
                },
                onMoveForward: {
                    session.moveSelection(forward: true)
                },
                onMoveBackward: {
                    session.moveSelection(forward: false)
                },
                onDelete: {
                    showImageMoreMenu = false
                    showImageFormatSubmenu = false
                    session.deleteSelection()
                }
            )
            .position(x: barCenterX, y: barCenterY)
            .onChange(of: session.selection) { _, _ in
                showImageMoreMenu = false
                showImageFormatSubmenu = false
            }
            .zIndex(27)

            // 将 ••• 更多菜单与「格式」二级子菜单提升至外层全屏 GeometryReader 覆层，确保 100% 落在可点击命中区内且贴边自动翻转
            if showImageMoreMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                        }
                    }
                    .zIndex(28)

                GeometryReader { proxy in
                    let containerW = max(proxy.size.width, 360)
                    let containerH = max(proxy.size.height, 360)
                    let mainW: CGFloat = 180
                    let subW: CGFloat = 168
                    let gap: CGFloat = 8
                    let totalW: CGFloat = showImageFormatSubmenu ? (mainW + gap + subW) : mainW
                    let menuH: CGFloat = 278
                    let topLimit = max(activeTopChromeHeight + 14, 58)
                    let preferredAboveY = barCenterY - 28 - menuH * 0.5
                    let preferredBelowY = barCenterY + 28 + menuH * 0.5
                    let rawY = (preferredAboveY - menuH * 0.5 >= topLimit) ? preferredAboveY : preferredBelowY
                    let clampedY = min(
                        max(rawY, topLimit + menuH * 0.5),
                        max(topLimit + menuH * 0.5, containerH - 18 - menuH * 0.5)
                    )
                    let submenuOnLeft = (barCenterX + mainW * 0.5 + gap + subW > containerW - 14)
                    let preferredX: CGFloat = {
                        let baseRightX = barCenterX + 120
                        if showImageFormatSubmenu {
                            return submenuOnLeft ? (baseRightX - (subW + gap) * 0.5) : (baseRightX + (subW + gap) * 0.5)
                        }
                        return baseRightX
                    }()
                    let minX = totalW * 0.5 + 12
                    let maxX = max(minX, containerW - totalW * 0.5 - 12)
                    let clampedX = min(max(preferredX, minX), maxX)

                    PDFImageMoreMenuOverlay(
                        item: item,
                        showFormatSubmenu: $showImageFormatSubmenu,
                        submenuOnLeft: submenuOnLeft,
                        onConvertToInkStamp: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.convertSelectedImageToInkStamp()
                            showSplitSavedNotice("已转换为可擦除墨印")
                        },
                        onFlipHorizontal: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.flipSelectedImage(horizontal: true)
                        },
                        onFlipVertical: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.flipSelectedImage(horizontal: false)
                        },
                        onFitPage: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.fitSelectedImageToPage()
                        },
                        onSendToBack: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.moveSelectionToEdge(front: false)
                        },
                        onBringToFront: {
                            showImageMoreMenu = false
                            showImageFormatSubmenu = false
                            session.moveSelectionToEdge(front: true)
                        },
                        onToggleTextWrap: {
                            let next = !item.textWrapEnabled
                            session.toggleSelectedImageTextWrap()
                            showSplitSavedNotice(next ? "已启用文本绕排" : "已停用文本绕排")
                        },
                        onToggleRoundedCorners: {
                            session.toggleSelectedImageRoundedCorners()
                        },
                        onToggleCaption: {
                            let willEnable = !item.showsCaption
                            session.toggleSelectedImageCaption()
                            if willEnable {
                                showImageMoreMenu = false
                                showImageFormatSubmenu = false
                                captionEditDraft = item.captionText.isEmpty ? "" : item.captionText
                                showCaptionEditAlert = true
                            }
                        }
                    )
                    .position(x: clampedX, y: clampedY)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottom)))
                }
                .zIndex(29)
            }
        }
    }

    @ViewBuilder
    private var floatingUtilityPillsLayer: some View {
        if isFullscreen && !isCovered {
            IBStandaloneTopLeftBackButton(title: "返回书架", action: leaveEditor)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.leading, 12)
                .padding(.top, 10)
                .zIndex(26)
        }

        if showAudioRecorderPill && !isCovered {
            IBAudioRecorderFloatingPill(
                storageDirectoryURL: document.package.url.appending(path: "recordings", directoryHint: .isDirectory),
                onRecordingStateChanged: { recording in
                    isAudioRecordingActive = recording
                },
                onRecordingSaved: { url in
                    showSplitSavedNotice("已保存录音：\(url.lastPathComponent)")
                    InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.audio.saved", detail: url.lastPathComponent)
                },
                onClose: {
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showAudioRecorderPill = false
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.leading, 16)
            .padding(.top, max(activeTopChromeHeight + 16, 68))
            .zIndex(28)
        }

        if showStudyTimerPill && !isCovered {
            IBStudyTimerFloatingPill(
                onActiveStateChanged: { active in
                    isStudyTimerRunning = active
                },
                onClose: {
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showStudyTimerPill = false
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, showPageDrawer ? 252 : 18)
            .padding(.top, max(activeTopChromeHeight + 16, 68))
            .zIndex(28)
        }
    }

    private func createReusableTemplate(fromPageID pageID: UUID) {
        guard let idx = document.index(of: pageID), document.pages.indices.contains(idx) else { return }
        let page = document.pages[idx]
        let assets = document.package.assetsDirectory
        let root = document.package.root
        let title = "\(document.title.isEmpty ? "笔记" : document.title) 第\(idx + 1)页模板"
        Task { @MainActor in
            let pngData = await Task.detached(priority: .userInitiated) { () -> Data? in
                let img = PageRenderer.image(
                    of: page,
                    ink: PKDrawing(),
                    assets: assets,
                    width: min(max(page.size.width * 2, 1000), 1800),
                    scale: 1.0,
                    links: LinkTitles(),
                    lifted: [],
                    night: false
                )
                return img.pngData()
            }.value
            guard let pngData else {
                errorMessage = "无法渲染页面模板，请重试。"
                return
            }
            do {
                _ = try PaperShelf.add(image: pngData, name: title, to: root)
                showSplitSavedNotice("已创建可复用模板「\(title)」")
                InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.page.createTemplate", detail: title)
            } catch {
                errorMessage = "创建模板失败：\(error.localizedDescription)"
            }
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
        if !isFullscreen && !isCovered {
            IBFloatingPageQuickPager(
                currentPageIndex: session.currentPage,
                totalPages: document.pages.count,
                onPrevious: {
                    session.step(-1)
                },
                onNext: {
                    session.step(1)
                },
                onTapPageBadge: {
                    pageJumpInput = "\(session.currentPage + 1)"
                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                        showPageJumpPopover = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        isPageJumpFieldFocused = true
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, showPageDrawer ? 248 : 16)
            .padding(.bottom, 18)
            .zIndex(22)
        }
    }

    @ViewBuilder
    private var pageJumpOverlayLayer: some View {
        if showPageJumpPopover && !isCovered {
            let totalPages = max(1, document.pages.count)
            let parsedTarget = Int(pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines))
            let canJump = parsedTarget.map { $0 >= 1 && $0 <= totalPages } ?? false

            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    dismissPageJumpPopover()
                }
                .zIndex(34)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("跳转至页面")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(IBColor.textPrimary)
                    Spacer()
                    Text("共 \(totalPages) 页（1 ~ \(totalPages)）")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                }

                HStack(spacing: 10) {
                    TextField("输入页码", text: $pageJumpInput)
                        .keyboardType(.numberPad)
                        .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .focused($isPageJumpFieldFocused)
                        .onSubmit {
                            commitPageJump()
                        }
                        .onChange(of: pageJumpInput) { _, newValue in
                            let filtered = newValue.filter(\.isNumber)
                            if filtered != newValue {
                                pageJumpInput = filtered
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(IBColor.surface.opacity(0.75))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(IBColor.accent.opacity(0.45), lineWidth: 1.2)
                        )
                        .accessibilityIdentifier("pdf.pageJump.input")

                    Text("/ \(totalPages)")
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                }

                HStack(spacing: 10) {
                    Button {
                        dismissPageJumpPopover()
                    } label: {
                        Text("取消")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(IBColor.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(IBColor.surface.opacity(0.65))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        commitPageJump()
                    } label: {
                        Text("跳转")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(canJump ? IBColor.accent : IBColor.accent.opacity(0.38))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canJump)
                    .accessibilityIdentifier("pdf.pageJump.confirm")
                }
            }
            .padding(18)
            .frame(width: 280)
            .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), style: .regular, interactive: true)
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(.bottom, 64)
            .accessibilityIdentifier("pdf.pageJump.popover")
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
            .zIndex(35)
        }
    }

    private func dismissPageJumpPopover() {
        isPageJumpFieldFocused = false
        withAnimation(IBMotion.easeFast) {
            showPageJumpPopover = false
        }
    }

    private func commitPageJump() {
        let totalPages = max(1, document.pages.count)
        let trimmed = pageJumpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Int(trimmed), raw >= 1 else { return }
        let clamped = min(max(raw, 1), totalPages)
        dismissPageJumpPopover()
        session.go(to: clamped - 1, animated: true)
        InkBridgeDiagnosticLogger.shared.log(
            .canvas,
            action: "pdf.pageJump",
            detail: "to=\(clamped)/\(totalPages)"
        )
    }

    /// 外接投屏期间依然在 iPad 操作端左下角保留 Skydive（实时语音）入口；
    /// 该悬浮微囊只渲染于 iPad 端，绝不进入外接投影屏纯净画面。
    static func shouldShowLiveVoicePill(isCovered: Bool, isReadOnly: Bool, isProjecting: Bool = false) -> Bool {
        _ = isProjecting
        return !isCovered && !isReadOnly
    }

    @ViewBuilder
    private var liveVoicePillLayer: some View {
        if Self.shouldShowLiveVoicePill(
            isCovered: isCovered,
            isReadOnly: document.isReadOnly,
            isProjecting: projectedCanvasSize != nil
        ) {
            LiveVoiceFloatingPill(
                controller: liveVoice,
                compact: stageWidth < 540
            )
            .background(LiveVoiceEntryMountProbe(controller: liveVoice))
            .padding(.leading, 16)
            .padding(.bottom, 16)
            .accessibilityIdentifier("editor.liveVoice.pill")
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
                        lassoMode: $prefs.lassoMode,
                        tapeState: Binding(
                            get: { tapeState },
                            set: { next in
                                tapeState = next
                                session.canvas?.setTapeToolConfiguration(style: next.style, bandWidth: CGFloat(next.bandWidth))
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
                        onLassoSendToAI: {
                            openStylePopoverTool = nil
                            if !aiCoordinator.isAIEnabled {
                                mathRecognitionGuard.noteManualUserToggle()
                                aiCoordinator.isAIEnabled = true
                            }
                            triggerNativeAIAnalysis()
                        },
                        onRevealAllTapes: { revealAllTapesOnCurrentPage() },
                        onCoverAllTapes: { session.coverAllTapes() },
                        onAddStickyNote: {
                            openStylePopoverTool = nil
                            _ = session.addStickyNote(style: prefs.stickyNoteStyle)
                            if activeTool == .stickyNote {
                                pushWritingStyleToToolbox()
                            }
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
        if PhotoCamera.isAvailable {
            Button("拍照插入到当前页") { showingSystemCamera = true }
        }
        Button("在当前页后导入 PDF 页面") { importingPDF = true }
        Button("新建文本框") { session.addText() }
        Button("新建复习胶带") { session.addTape(style: tapeState.style, bandWidth: tapeState.bandWidth) }
        Button("贴一张可揭开便签") { _ = session.addStickyNote(style: prefs.stickyNoteStyle) }
        Button("取消", role: .cancel) {}
    }

    private func handleOnAppear() {
        isLeavingEditor = false
        writingStyle = prefs.initialWritingStyle(favorites: coursewareStore.favoriteToolBar)
        session.topFloatingChromeInset = activeTopChromeHeight
        session.onInteractivePlacementCompleted = {
            pushWritingStyleToToolbox()
        }
        pushWritingStyleToToolbox()
        session.canvas?.setLaserStyle(prefs.laserSettings)
        session.canvas?.setTapeToolConfiguration(style: tapeState.style, bandWidth: CGFloat(tapeState.bandWidth))
        session.canvas?.setStickyNoteToolStyle(prefs.stickyNoteStyle)
        session.canvas?.setActiveDashStyle(writingStyle.dashStyle)
        syncSystemScreenSharingState()
        bindPaperAIConversationDocument()
        attachNativeAISnapshotProvider()
        attachLiveVoicePaperSurface()
        bindPaperLessonCallbacks()
        document.noteCurrentPage(session.currentPage)
        session.refreshUndoState()
        InkBridgeDiagnosticLogger.shared.log(
            .canvas,
            action: "pdf.editor.open",
            detail: "title=\(document.title) pages=\(document.pages.count) flow=\(session.pageFlow.rawValue)"
        )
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
                case "hand", "browse", "scroll":
                    openStylePopoverTool = nil
                    session.canvas?.setLaserModeActive(false)
                    session.canvas?.setPaperInteractiveToolMode(.none)
                    session.canvas?.clearInkSelection()
                    paperAnchoredRectSelection = nil
                    session.drawingInput = .pencilOnly
                    if session.mode == .selecting { session.enter(.writing) }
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
        liveVoice.visiblePDFBlankSlotsProvider = { [weak session] in
            guard let stack = session?.canvas as? PageStackController else { return [] }
            return await stack.visiblePDFFillBlankSlots()
        }
        liveVoice.onRequestEnterTeachingMode = { utterance, laserRect in
            guard UnifiedAIServiceStore.shared.bindings.teaching.isEnabled else { return }
            startTeachingFromPaperVoiceHandoff(utterance: utterance, laserRect: laserRect)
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
                extra["showing"] = (ext.isShowing || isPreviewProjectionOn) ? "true" : "false"
                extra["standby_wallpaper"] = ext.isShowingStandbyWallpaper ? "true" : "false"
                extra["alignment_mode"] = modeStr
                if let badge = ext.externalAspectBadge { extra["aspect"] = badge }
                let detail: String
                if ext.isConnected {
                    detail = ext.isShowing ? "正在外接投屏（\(ext.externalAspectBadge ?? modeStr)）" : "外接屏已连接，当前为隐私待机壁纸"
                } else if isPreviewProjectionOn {
                    detail = "已开启本地投屏参考框预演"
                } else {
                    detail = "未连接外接显示器"
                }
                return (true, detail, extra)
            case .start:
                if !ext.isConnected && command.enabled != true {
                    setPaperProjectionActive(true)
                    return (true, "未检测到外接屏，已开启 16:9 投屏对齐预演框", ["preview": "true"])
                }
                setPaperProjectionActive(true)
                return (true, ext.isConnected ? "已开启外接投屏" : "已开启投屏参考框预演", extra)
            case .stop, .standbyWallpaper:
                // setPaperProjectionActive(false) 内部先 pauseAutomaticStart 再 end(for:)，自动切隐私待机壁纸并保持 automaticStartSuspended == true
                setPaperProjectionActive(false)
                if ext.isConnected {
                    return (true, "已切换外接屏为隐私待机壁纸", ["standby_wallpaper": "true"])
                }
                return (true, "已关闭外接投屏", extra)
            case .setAlignment:
                let mode: ProjectionAlignmentMode = (command.alignmentMode == "full_page") ? .fullPage : .fitToProjectorAspect
                ext.alignmentMode = mode
                return (true, mode == .fullPage ? "已切换为全页投屏模式" : "已切换为贴合投影仪比例模式", ["alignment_mode": mode == .fullPage ? "full_page" : "fit_to_projector_aspect"])
            case .fitGuide:
                ext.alignmentMode = .fitToProjectorAspect
                ext.showAlignmentGuideOnIPad = true
                return (true, "已对齐投影仪比例并显示参考框", extra)
            case .toggleGuideOverlay:
                if let explicit = command.enabled {
                    ext.showAlignmentGuideOnIPad = explicit
                } else {
                    ext.showAlignmentGuideOnIPad.toggle()
                }
                return (true, ext.showAlignmentGuideOnIPad ? "已显示投屏参考框" : "已隐藏投屏参考框", extra)
            case .setPresentationMode:
                let enable = command.enabled ?? true
                session.enter(enable ? .presenting : .writing)
                return (true, enable ? "已进入全屏演示模式" : "已退出全屏演示模式", extra)
            }
        }
        liveVoice.onPaperLassoAction = { command, viewportBounds in
            @MainActor func makeAnchoredRect(from vpRect: CGRect) -> PaperAnchoredRectSelection? {
                guard let stack = session.canvas as? PageStackController,
                      let pageIdx = stack.liveVoiceTargetPageIndex(
                        forViewportPoint: CGPoint(x: vpRect.midX, y: vpRect.midY),
                        fallbackPageIndex: session.currentPage
                      ),
                      document.pages.indices.contains(pageIdx),
                      let pageRect = stack.convertViewportRectToPage(vpRect, pageIndex: pageIdx) else {
                    return nil
                }
                return PaperAnchoredRectSelection(
                    pageIndex: pageIdx,
                    pageID: document.pages[pageIdx].id,
                    pageRect: pageRect,
                    viewportRect: vpRect
                )
            }

            @MainActor func ensurePaperSelection(preferRect: Bool) -> (rectSelection: PaperAnchoredRectSelection?, strokeCount: Int, bounds: CGRect?) {
                if let existingRect = activeVisiblePaperRectSelection, command.bounds == nil && command.points.isEmpty {
                    return (existingRect, session.inkSelectionCount, existingRect.viewportRect)
                }
                if session.inkSelectionCount > 0, command.bounds == nil && command.points.isEmpty {
                    return (nil, session.inkSelectionCount, session.inkSelectionViewportRect)
                }
                let wantRect: Bool = {
                    switch command.mode?.lowercased() {
                    case "rectangle", "rect", "box": return true
                    case "freehand", "freeform", "lasso": return false
                    default: return preferRect
                    }
                }()
                let vpRect: CGRect? = command.bounds?.toRect(in: viewportBounds) ?? {
                    guard command.points.count >= 3 else { return nil }
                    return ShapeRecognizer.bounds(of: command.points.map { $0.toPoint(in: viewportBounds) })
                }()
                if wantRect, let vpRect, let anchored = makeAnchoredRect(from: vpRect) {
                    applyToolSelection(.lasso, togglePopoverIfSame: false)
                    prefs.lassoMode = .rectangle
                    session.canvas?.clearInkSelection()
                    paperAnchoredRectSelection = anchored
                    return (anchored, 0, vpRect)
                }
                if let canvas = session.canvas {
                    applyToolSelection(.lasso, togglePopoverIfSame: false)
                    prefs.lassoMode = .freeform
                    paperAnchoredRectSelection = nil
                    let poly = command.points.map { $0.toPoint(in: viewportBounds) }
                    let res = canvas.selectLassoRegionForLiveVoice(mode: "freehand", viewportRect: vpRect, viewportPolygon: poly)
                    if res.ok {
                        return (nil, res.strokeCount, res.bounds)
                    }
                }
                if let vpRect, let anchored = makeAnchoredRect(from: vpRect) {
                    applyToolSelection(.lasso, togglePopoverIfSame: false)
                    prefs.lassoMode = .rectangle
                    paperAnchoredRectSelection = anchored
                    return (anchored, 0, vpRect)
                }
                return (nil, 0, nil)
            }

            switch command.op {
            case .select:
                let preferRect = (command.targetLandmarkID != nil || command.targetText != nil)
                let sel = ensurePaperSelection(preferRect: preferRect)
                guard sel.rectSelection != nil || sel.strokeCount > 0 else {
                    return (false, "未在指定区域找到可选中的笔迹或底图区域", [:])
                }
                var extra: [String: String] = ["stroke_count": "\(sel.strokeCount)"]
                if let b = sel.bounds {
                    extra["selection_bbox_1000"] = "\(SpatialLayoutSceneSummary.bbox1000(for: b, in: viewportBounds))"
                }
                let detail = sel.rectSelection != nil ? "已方形框选指定区域" : "已套索选中 \(sel.strokeCount) 笔"
                return (true, detail, extra)

            case .clear:
                paperAnchoredRectSelection = nil
                session.canvas?.clearInkSelection()
                return (true, "已取消套索选区", [:])

            case .duplicate:
                guard session.inkSelectionCount > 0 || ensurePaperSelection(preferRect: false).strokeCount > 0 else {
                    return (false, "当前没有可复制的套索笔迹", [:])
                }
                session.canvas?.duplicateInkSelection()
                return (true, "已复制套索选区", [:])

            case .copySnapshot:
                let sel = ensurePaperSelection(preferRect: true)
                guard let rect = sel.bounds, !rect.isNull, !rect.isEmpty else {
                    return (false, "当前无活跃套索选区可截图", [:])
                }
                copyPaperRectSnapshot(rect)
                return (true, "已复制选区截图到剪贴板", [:])

            case .convertMath:
                let sel = ensurePaperSelection(preferRect: false)
                guard sel.rectSelection != nil || sel.strokeCount > 0 else {
                    return (false, "请先套索选中手写公式", [:])
                }
                if !aiCoordinator.isAIEnabled {
                    mathRecognitionGuard.noteManualUserToggle()
                    aiCoordinator.isAIEnabled = true
                }
                triggerNativeAIAnalysis(taskModeOverride: .typeset)
                return (true, "已发送套索选区转标准公式", [:])

            case .askAI:
                let sel = ensurePaperSelection(preferRect: true)
                guard sel.rectSelection != nil || sel.strokeCount > 0 else {
                    return (false, "请先框选要发给 AI 的区域", [:])
                }
                if !aiCoordinator.isAIEnabled {
                    mathRecognitionGuard.noteManualUserToggle()
                    aiCoordinator.isAIEnabled = true
                }
                let mode: AITaskMode? = {
                    switch command.aiMode?.lowercased() {
                    case "typeset": return .typeset
                    case "detailed", "explain", "solve": return .detailed
                    case "grade", "check": return .grade
                    case "practice": return .practice
                    case "plot", "plotonly", "plot_only": return .plotOnly
                    case "concise": return .concise
                    default: return nil
                    }
                }()
                triggerNativeAIAnalysis(taskModeOverride: mode)
                return (true, "已将套索选区发给 AI 分析", [:])

            case .teach:
                guard UnifiedAIServiceStore.shared.bindings.teaching.isEnabled else {
                    return (false, "尚未启用实时 AI 讲题功能", [:])
                }
                let attachMode: LessonMaterialAttachMode = (command.attachMode == "ink_only") ? .inkOnly : .composite
                let sel = ensurePaperSelection(preferRect: attachMode == .composite)
                liveVoice.suspendForTeachingSession(windowID: lessonController.windowID)
                if let rectSel = sel.rectSelection {
                    startTeachingFromPaperRect(rectSel)
                    return (true, "已携框选区域连底图进入讲题", [:])
                } else if sel.strokeCount > 0 {
                    startTeachingFromPaperLasso(preferredMode: attachMode)
                    return (true, "已携套索笔迹进入讲题", [:])
                } else {
                    startTeachingFromPaperVoiceHandoff(utterance: "", laserRect: sel.bounds)
                    return (true, "已进入实时 AI 讲题", [:])
                }

            case .move, .delete, .recolor, .rotate, .scale:
                let effectiveBounds: RealtimeNormRect? = command.bounds
                    ?? session.inkSelectionViewportRect.map { RealtimeNormRect.from(rect: $0, in: viewportBounds) }
                    ?? activeVisiblePaperRectSelection.map { RealtimeNormRect.from(rect: $0.viewportRect, in: viewportBounds) }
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
                    id: command.id,
                    op: mappedOp,
                    bounds: effectiveBounds,
                    point: command.pivot,
                    endPoint: command.endPoint,
                    colorHex: command.colorHex,
                    angleDeg: command.angleDeg,
                    scaleFactor: command.scaleFactor
                )
                guard let stack = session.canvas as? PageStackController else {
                    return (false, "纸张画布不可用", [:])
                }
                let res = await stack.performLiveVoiceToolboxAction(legacy, session: session, brushStyleHandler: nil)
                if res.ok && command.op == .delete {
                    paperAnchoredRectSelection = nil
                    session.canvas?.clearInkSelection()
                }
                return (res.ok, res.detail, [:])
            }
        }
    }

    private func bindPaperAIConversationDocument() {
        let storageDir = document.package.url.appending(path: "ai_conversations", directoryHint: .isDirectory)
        aiCoordinator.bindDocument(
            noteID: document.id,
            kind: .paperNotebook,
            storageDirectory: storageDir,
            onNavigateToAnchor: { [weak session, weak document] anchor in
                guard let session, let document else { return }
                if let pageUUID = anchor.pageUUID, let idx = document.index(of: pageUUID) {
                    session.go(to: idx, animated: true)
                    return
                }
                if let pageIndex = anchor.pageIndex, document.pages.indices.contains(pageIndex) {
                    session.go(to: pageIndex, animated: true)
                }
            }
        )
    }

    // MARK: - 原生纸张 / PDF / 白板实时 AI 讲题集成

    private var shouldShowPaperCanvasLessonOverlay: Bool {
        let src = lessonController.state.source
        if src.kind == .blank { return true }
        guard src.documentID == document.id.uuidString else { return false }
        if let expectedPageID = src.pageID {
            return expectedPageID == session.shownPage?.id
        }
        return true
    }

    @ViewBuilder
    private var embeddedPaperLessonBoardLayer: some View {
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
            .padding(.bottom, 50)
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

    private func bindPaperLessonCallbacks() {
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
        lessonController.onCommitSave = { [weak session] payload in
            guard let session else { return .failure(CancellationError()) }
            return await Self.commitPaperLessonSave(payload, session: session)
        }
    }

    private func startTeachingFromPaperPill() {
        bindPaperLessonCallbacks()
        if let anchored = activeVisiblePaperRectSelection {
            startTeachingFromPaperRect(anchored)
            return
        }
        if session.inkSelectionCount > 0 {
            startTeachingFromPaperLasso(preferredMode: .composite)
            return
        }
        Task { @MainActor in
            let draft = await capturePaperTeachingMaterial(preferredMode: .fullViewport, overrideViewportRect: nil, initialQuestion: nil)
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromPaperRect(_ anchored: PaperAnchoredRectSelection) {
        let activeAnchored = activeVisiblePaperRectSelection ?? anchored
        let pageStack = session.canvas as? PageStackController
        let canvasBounds = pageStack?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
        let clipped = activeAnchored.viewportRect.intersection(canvasBounds)
        let targetRect = (!clipped.isNull && clipped.width >= 12 && clipped.height >= 12) ? clipped : canvasBounds
        if let pngData = pageStack?.capturePureCanvasSnapshot(viewportRect: targetRect, highlightPolygon: nil),
           let image = UIImage(data: pngData) {
            paperAnchoredRectSelection = nil
            InkBridgeDiagnosticLogger.shared.log(.teaching, action: "pdf.lasso.openFullScreenQADesk", detail: "mode=rect")
            fullScreenQADeskPayload = PaperFullScreenQADeskPayload(image: image)
            return
        }
        // 兜底：若截图不可用再回退讲题板
        bindPaperLessonCallbacks()
        Task { @MainActor in
            let draft = await capturePaperTeachingMaterial(
                preferredMode: .composite,
                overrideViewportRect: activeAnchored.viewportRect,
                initialQuestion: nil,
                exactViewportCrop: true,
                explicitPageIndex: activeAnchored.pageIndex
            )
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromPaperLasso(preferredMode: LessonMaterialAttachMode) {
        if preferredMode == .composite {
            let pageStack = session.canvas as? PageStackController
            let canvasBounds = pageStack?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
            let targetRect: CGRect = {
                if let selRect = session.inkSelectionViewportRect, !selRect.isEmpty {
                    let expanded = selRect.insetBy(dx: -36, dy: -28).intersection(canvasBounds)
                    if !expanded.isNull && expanded.width >= 32 && expanded.height >= 32 { return expanded }
                }
                return canvasBounds
            }()
            if let pngData = pageStack?.capturePureCanvasSnapshot(viewportRect: targetRect, highlightPolygon: nil),
               let image = UIImage(data: pngData) {
                session.canvas?.clearInkSelection()
                InkBridgeDiagnosticLogger.shared.log(.teaching, action: "pdf.lasso.openFullScreenQADesk", detail: "mode=freeform")
                fullScreenQADeskPayload = PaperFullScreenQADeskPayload(image: image)
                return
            }
        }
        bindPaperLessonCallbacks()
        Task { @MainActor in
            let draft = await capturePaperTeachingMaterial(preferredMode: preferredMode, overrideViewportRect: nil, initialQuestion: nil)
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromPaperVoiceHandoff(utterance: String, laserRect: CGRect?) {
        bindPaperLessonCallbacks()
        if let anchored = activeVisiblePaperRectSelection {
            Task { @MainActor in
                let draft = await capturePaperTeachingMaterial(
                    preferredMode: .composite,
                    overrideViewportRect: anchored.viewportRect,
                    initialQuestion: utterance,
                    exactViewportCrop: true,
                    explicitPageIndex: anchored.pageIndex
                )
                isLessonBoardExpanded = true
                lessonController.prepare(material: draft)
            }
            return
        }
        Task { @MainActor in
            let mode: LessonMaterialAttachMode = (session.inkSelectionCount > 0 || laserRect != nil) ? .composite : .fullViewport
            let draft = await capturePaperTeachingMaterial(preferredMode: mode, overrideViewportRect: laserRect, initialQuestion: utterance)
            isLessonBoardExpanded = true
            lessonController.prepare(material: draft)
        }
    }

    private func startTeachingFromPaperAnalysisResult(_ result: AIAnalysisResult, startStepIndex: Int) {
        bindPaperLessonCallbacks()
        let latest = aiCoordinator.latestResult
        let steps = buildReusablePaperSteps(from: result, startStepIndex: startStepIndex)
        let summary = buildReusablePaperSummary(from: result)
        let pageID = session.shownPage?.id
        let source = LessonSource(
            kind: .history,
            documentID: document.id.uuidString,
            pageID: pageID,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500),
            isReadOnly: document.isReadOnly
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

    private func startTeachingFromPaperAsset(result: AIAnalysisResult, asset: AIStandaloneAsset) {
        bindPaperLessonCallbacks()
        let latest = aiCoordinator.latestResult
        let summary = asset.title.isEmpty ? buildReusablePaperSummary(from: result) : asset.title
        let source = LessonSource(
            kind: .pinnedCard,
            documentID: document.id.uuidString,
            pageID: session.shownPage?.id,
            cardID: asset.id,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500),
            isReadOnly: document.isReadOnly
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

    private func startTeachingFromPaperHistoryThread(_ thread: NoteAIConversationThread) {
        bindPaperLessonCallbacks()
        guard let turn = thread.turns.last else { return }
        if let recordID = turn.lessonRecordID {
            closeAICard()
            isLessonBoardExpanded = true
            lessonController.restoreFromHistory(recordID: recordID)
            return
        }
        let snapshotData = aiCoordinator.loadPersistedSnapshotData(for: turn)
        let steps = buildReusablePaperSteps(from: turn.analysisResult, startStepIndex: 0)
        let summary = buildReusablePaperSummary(from: turn.analysisResult)
        let source = LessonSource(
            kind: .history,
            documentID: document.id.uuidString,
            pageID: turn.anchor?.pageUUID ?? session.shownPage?.id,
            summary: summary,
            sourceImagePosition: LessonRect(x: 24, y: 24, width: 502, height: 500),
            isReadOnly: document.isReadOnly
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

    /// 多页连续滚动视口下优先按选框/激光中心命中页解析目标页码，避免写死 `session.currentPage` 错页。
    static func resolvePaperTeachingPageIndex(
        targetViewportRect: CGRect?,
        explicitPageIndex: Int?,
        pageCount: Int,
        fallbackPageIndex: Int,
        resolvePageAtPoint: (CGPoint) -> Int?
    ) -> Int {
        guard pageCount > 0 else { return 0 }
        if let explicitPageIndex, (0..<pageCount).contains(explicitPageIndex) {
            return explicitPageIndex
        }
        if let rect = targetViewportRect, !rect.isNull, !rect.isEmpty {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let hit = resolvePageAtPoint(center), (0..<pageCount).contains(hit) {
                return hit
            }
        }
        return min(max(fallbackPageIndex, 0), pageCount - 1)
    }

    /// 纸张 / PDF / 白板多模态取材：同时抓取选中手写 `captureSelectedInkForAI()`、原页纯净区域截图与完整视口图，并冻结可逆 `LessonTransform`。
    private func capturePaperTeachingMaterial(
        preferredMode: LessonMaterialAttachMode,
        overrideViewportRect: CGRect?,
        initialQuestion: String?,
        exactViewportCrop: Bool = false,
        explicitPageIndex: Int? = nil
    ) async -> LessonMaterialDraft {
        let pageStack = session.canvas as? PageStackController
        let canvasBounds = pageStack?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
        let lassoCapture = (!exactViewportCrop && session.inkSelectionCount > 0) ? pageStack?.captureSelectedInkForAI() : nil
        let inkOnlyData = lassoCapture?.imageData()

        let regionViewportRect: CGRect
        if let lassoBox = lassoCapture?.viewportRect, !lassoBox.isEmpty {
            let expanded = lassoBox.insetBy(dx: -36, dy: -28).intersection(canvasBounds)
            regionViewportRect = (expanded.isNull || expanded.width < 40 || expanded.height < 40) ? canvasBounds : expanded
        } else if let overrideViewportRect, !overrideViewportRect.isEmpty {
            let candidate = exactViewportCrop
                ? overrideViewportRect.intersection(canvasBounds)
                : overrideViewportRect.insetBy(dx: -32, dy: -24).intersection(canvasBounds)
            regionViewportRect = (candidate.isNull || candidate.width < 20 || candidate.height < 20) ? canvasBounds : candidate
        } else {
            regionViewportRect = canvasBounds
        }

        let targetHitRect = overrideViewportRect ?? lassoCapture?.viewportRect
        let pageIndex = Self.resolvePaperTeachingPageIndex(
            targetViewportRect: targetHitRect,
            explicitPageIndex: explicitPageIndex,
            pageCount: document.pages.count,
            fallbackPageIndex: session.currentPage,
            resolvePageAtPoint: { pt in
                pageStack?.liveVoiceTargetPageIndex(forViewportPoint: pt, fallbackPageIndex: session.currentPage)
            }
        )
        let page = document.pages.indices.contains(pageIndex) ? document.pages[pageIndex] : nil
        let pageID = page?.id

        // 纯净区域截图（不含工具栏、浮条与选框）
        let compositeData = pageStack?.capturePureCanvasSnapshot(viewportRect: regionViewportRect, highlightPolygon: nil)
        let fullViewportImage = await pageStack?.captureFlashFreeViewportImage(maxLongEdge: 1400)
        let fullViewportData = fullViewportImage?.pngData() ?? pageStack?.capturePureCanvasSnapshot(viewportRect: canvasBounds, highlightPolygon: nil)

        // 构造精确可逆 pagePoint <-> viewportPoint <-> board550 变换（使用 page.size 与 convertViewportRectToPage / convertPageRectToViewport，兼容空白纸、PDF、任意缩放与 40,000×40,000 无限白板）
        let pageRect: CGRect
        let pageToViewport: LessonAffineTransform2D
        if let page,
           let pageStack,
           page.size.width > 1,
           page.size.height > 1,
           let unitMapped = pageStack.convertPageRectToViewport(
               CGRect(x: 0, y: 0, width: 100, height: 100),
               pageIndex: pageIndex
           ),
           unitMapped.width > 0.001,
           unitMapped.height > 0.001 {
            let sx = Double(unitMapped.width / 100.0)
            let sy = Double(unitMapped.height / 100.0)
            let tx = Double(unitMapped.minX)
            let ty = Double(unitMapped.minY)
            pageToViewport = LessonAffineTransform2D(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty)
            let fullPageBounds = CGRect(origin: .zero, size: page.size)
            let rawPageRect = pageStack.convertViewportRectToPage(regionViewportRect, pageIndex: pageIndex)
                ?? pageStack.visibleRect(ofPage: pageIndex)
                ?? fullPageBounds
            let clamped = rawPageRect.intersection(fullPageBounds)
            pageRect = (clamped.isNull || clamped.width < 12 || clamped.height < 12)
                ? (pageStack.visibleRect(ofPage: pageIndex) ?? fullPageBounds)
                : clamped
        } else {
            let fallbackSize = page?.size ?? CGSize(width: 612, height: 792)
            pageRect = CGRect(origin: .zero, size: fallbackSize)
            pageToViewport = LessonAffineTransform2D(
                a: Double(canvasBounds.width / max(fallbackSize.width, 1)),
                b: 0, c: 0,
                d: Double(canvasBounds.height / max(fallbackSize.height, 1)),
                tx: Double(canvasBounds.minX),
                ty: Double(canvasBounds.minY)
            )
        }

        lessonSourceRevisionCounter += 1
        let rev = pageID.map { Self.stableRevisionToken(document.canvasRevision(for: $0), fallback: lessonSourceRevisionCounter) }
            ?? lessonSourceRevisionCounter
        let pageLessonRect = LessonRect(
            x: Double(pageRect.minX),
            y: Double(pageRect.minY),
            width: Double(pageRect.width),
            height: Double(pageRect.height)
        )
        let imgSize: LessonSize = {
            if let data = compositeData ?? fullViewportData, let img = UIImage(data: data), img.size.width > 1, img.size.height > 1 {
                return LessonSize(width: Double(img.size.width), height: Double(img.size.height))
            }
            return LessonSize(width: max(1, Double(regionViewportRect.width)), height: max(1, Double(regionViewportRect.height)))
        }()
        let boardContentFrame = LessonRect(x: 24, y: 24, width: 502, height: 500)
        let letterbox = LessonLetterboxMapping(imageSize: imgSize, contentFrame: boardContentFrame)
        let transform = LessonTransform(
            sourceRevision: rev,
            sourceSpace: .pagePoint,
            sourceCropRect: pageLessonRect,
            sourcePlacementTransform: .identity,
            boardLetterbox: letterbox,
            sourceToViewport: pageToViewport,
            pageID: pageID
        )

        let titleName = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = "\(titleName.isEmpty ? "未命名笔记" : titleName) · 第 \(pageIndex + 1) 页"
        let source = LessonSource(
            kind: lassoCapture != nil ? .paperSelection : .paperRegion,
            documentID: document.id.uuidString,
            pageID: pageID,
            crop: pageLessonRect,
            transform: transform,
            sourceRevision: rev,
            summary: summary,
            sourceImagePosition: letterbox.fittedImageRect,
            isReadOnly: document.isReadOnly
        )

        return LessonMaterialDraft(
            source: source,
            compositeImageData: compositeData,
            inkOnlyImageData: inkOnlyData,
            backdropImageData: compositeData,
            fullViewportImageData: fullViewportData,
            preferredMode: preferredMode,
            existingSummary: summary,
            initialQuestion: initialQuestion
        )
    }

    private func buildReusablePaperSteps(from result: AIAnalysisResult, startStepIndex: Int) -> [AISolutionStep] {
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

    private func buildReusablePaperSummary(from result: AIAnalysisResult) -> String {
        let sum = result.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sum.isEmpty { return sum }
        let rec = result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rec.isEmpty { return rec }
        return document.title.isEmpty ? "未命名笔记" : document.title
    }

    /// 协调等待纸页编辑空闲（不挤掉 `CanvasRest` 已有等待槽，规范第 12.2 节）。
    private static func waitForPaperCanvasAtRest(pageIndex: Int, session: EditorSession) async {
        guard let pageStack = session.canvas as? PageStackController,
              let canvas = pageStack.canvas(forPage: pageIndex) else {
            return
        }
        // 若已有系统抬笔回调在等待槽中，礼让轮询至空闲，绝不覆盖现有回调
        for _ in 0..<40 {
            if !canvas.isInUse && !canvas.canvasRest.isTouched && !canvas.canvasRest.isWaiting {
                break
            }
            if !canvas.canvasRest.isWaiting && (canvas.isInUse || canvas.canvasRest.isTouched) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    canvas.canvasRest.whenAtRest {
                        continuation.resume()
                    }
                }
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 纸页讲题「保留」落盘：可编辑笔迹走 Append-Only 原子单次撤销；画面走 `updateItems(onPage:)` 按预览精确变换不自动偏移。
    private static func commitPaperLessonSave(
        _ payload: LessonSavePayload, session: EditorSession
    ) async -> Result<String, Error> {
        let document = session.document
        let aiCoordinator = session.aiCoordinator
        guard !document.isReadOnly else {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 1, userInfo: [NSLocalizedDescriptionKey: "当前笔记为只读状态，无法写入。"]))
        }
        let targetSource = payload.targetSource
        if let expectedDoc = targetSource.documentID, expectedDoc != document.id.uuidString {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 2, userInfo: [NSLocalizedDescriptionKey: "文档已切换，已拒绝写入旧讲题内容。"]))
        }

        let targetPageID = targetSource.pageID ?? session.shownPage?.id
        guard let targetPageID, let pageIndex = document.index(of: targetPageID) else {
            return .failure(NSError(domain: "InkBridge.LessonSave", code: 3, userInfo: [NSLocalizedDescriptionKey: "原目标页面已不存在，无法写入。"]))
        }

        switch payload.mode {
        case .editableInk:
            guard !payload.boardStrokes.isEmpty else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 4, userInfo: [NSLocalizedDescriptionKey: "当前没有可保留的新增讲题笔迹。"]))
            }
            await waitForPaperCanvasAtRest(pageIndex: pageIndex, session: session)
            // 编辑空闲后再次校验目标页面仍然存在且文档可写
            guard !document.isReadOnly, let recheckedIndex = document.index(of: targetPageID) else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 5, userInfo: [NSLocalizedDescriptionKey: "等待编辑空闲后目标页已变更，已安全取消保存。"]))
            }
            let targetPage = document.pages[recheckedIndex]
            let pageSize = targetPage.size
            let pageStack = session.canvas as? PageStackController
            let visibleBase = pageStack?.visibleRect(ofPage: recheckedIndex) ?? CGRect(origin: .zero, size: pageSize)
            let transform = targetSource.transform
            let fallbackRect = CGRect(
                x: visibleBase.minX + visibleBase.width * 0.08,
                y: visibleBase.minY + visibleBase.height * 0.12,
                width: visibleBase.width * 0.84,
                height: visibleBase.height * 0.72
            )
            let strokePageWidth = max(0.8, min(5.0, 2.4 * (pageStack?.viewportToPagePointScale ?? 0.6)))
            let pageIsDark = targetPage.isDark(night: pageStack?.isNightActive ?? false)
            let forceLightInk = pageIsDark && (targetPage.inkAppearance(night: pageStack?.isNightActive ?? false) == .light)
            let newStrokes = Self.buildPaperPKStrokes(
                polylines: payload.boardStrokes,
                colorsHex: payload.strokeColorsHex,
                strokeWidth: strokePageWidth,
                forceLightInkOnDarkPaper: forceLightInk,
                mapPoint: { boardPt in
                    if let t = transform,
                       let pagePt = t.convert(LessonPoint(x: Double(boardPt.x), y: Double(boardPt.y)), from: .board550, to: .pagePoint) {
                        return CGPoint(x: pagePt.x, y: pagePt.y)
                    }
                    let u = boardPt.x / 550.0
                    let v = boardPt.y / 548.0
                    return CGPoint(x: fallbackRect.minX + u * fallbackRect.width, y: fallbackRect.minY + v * fallbackRect.height)
                }
            )
            guard !newStrokes.isEmpty else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 6, userInfo: [NSLocalizedDescriptionKey: "无法生成有效的页内笔迹。"]))
            }
            // 读取最新笔迹并仅追加本次新增笔迹，单次原子提交（一次撤销绝不动教师原有笔迹）
            let latestDrawing = await document.ink(targetPageID)
            let merged = PKDrawing(strokes: latestDrawing.strokes + newStrokes)
            let committed = document.updateInk([targetPageID: merged], actionName: "保留 AI 讲题笔迹")
            session.refreshUndoState()
            return committed
                ? .success("已保留 \(newStrokes.count) 条可编辑笔迹至第 \(recheckedIndex + 1) 页（一次撤销仅撤本次）")
                : .failure(NSError(domain: "InkBridge.LessonSave", code: 7, userInfo: [NSLocalizedDescriptionKey: "提交笔迹事务失败，请重试。"]))

        case .boardSnapshotImage, .pinnedDynamicGeometry, .newNotebook:
            let snapshotImage: UIImage? = {
                if let data = payload.snapshotPNGData, let img = UIImage(data: data) {
                    return img
                }
                if let spec = payload.geometrySpec,
                   let bridge = LessonGeometryBridgeCoordinator(cardID: payload.saveID.uuidString, spec: spec, initialState: payload.geometryState) {
                    return bridge.renderStaticFallbackImage(size: CGSize(width: 660, height: 480), theme: aiCoordinator.activeCardTheme)
                }
                return nil
            }()
            guard let snapshotImage else {
                return .failure(NSError(domain: "InkBridge.LessonSave", code: 8, userInfo: [NSLocalizedDescriptionKey: "生成讲题静态画面失败，请重试。"]))
            }
            do {
                let picture = try await Task.detached(priority: .userInitiated) { try PhotoImport.picture(snapshotImage) }.value
                let file = try await document.package.writeAsset(picture.data, ext: picture.ext)
                guard !document.isReadOnly, let recheckedIndex = document.index(of: targetPageID) else {
                    return .failure(NSError(domain: "InkBridge.LessonSave", code: 9, userInfo: [NSLocalizedDescriptionKey: "写入前目标页已变更，已取消插入。"]))
                }
                let targetPage = document.pages[recheckedIndex]
                let pageSize = targetPage.size
                let visibleBase = (session.canvas as? PageStackController)?.visibleRect(ofPage: recheckedIndex)
                    ?? CGRect(origin: .zero, size: pageSize)
                // 与原图重合时按预览精确变换直接写入指定 pageID（禁用 session.addItem 的自动避让偏移）
                let targetFrame: CGRect
                if let crop = targetSource.crop, crop.isValidPositive {
                    let cropW = CGFloat(crop.width)
                    let cropH = CGFloat(crop.height)
                    let fit = min(cropW / max(picture.size.width, 1), cropH / max(picture.size.height, 1))
                    let w = min(pageSize.width * 0.92, max(120, picture.size.width * fit))
                    let h = min(pageSize.height * 0.85, max(90, picture.size.height * fit))
                    let cx = min(max(CGFloat(crop.midX), w * 0.5 + 8), max(w * 0.5 + 8, pageSize.width - w * 0.5 - 8))
                    let cy = min(max(CGFloat(crop.midY), h * 0.5 + 8), max(h * 0.5 + 8, pageSize.height - h * 0.5 - 8))
                    targetFrame = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
                } else {
                    let fit = min(visibleBase.width * 0.65 / max(picture.size.width, 1), visibleBase.height * 0.48 / max(picture.size.height, 1))
                    let w = picture.size.width * fit
                    let h = picture.size.height * fit
                    targetFrame = CGRect(x: visibleBase.midX - w * 0.5, y: visibleBase.midY - h * 0.5, width: w, height: h)
                }
                let item = PageItem(
                    content: .image(file: file),
                    center: CGPoint(x: targetFrame.midX, y: targetFrame.midY),
                    size: targetFrame.size
                )
                document.updateItems(onPage: targetPageID, actionName: "保留 AI 讲题画面") { items in
                    items.append(item)
                }
                session.refreshUndoState()
                let hint = payload.geometrySpec != nil
                    ? "已将当前静态图写入第 \(recheckedIndex + 1) 页（纸面为静态图，可从讲解历史重新打开动态图）"
                    : "已将当前讲题静态画面写入第 \(recheckedIndex + 1) 页"
                return .success(hint)
            } catch {
                return .failure(error)
            }
        }
    }

    private static func stableRevisionToken(_ raw: String, fallback: Int) -> Int {
        var h = 5381
        for b in raw.utf8 {
            h = ((h << 5) &+ h) &+ Int(b)
        }
        return h == 0 ? fallback : abs(h)
    }

    private static func buildPaperPKStrokes(
        polylines: [[CGPoint]],
        colorsHex: [String],
        strokeWidth: CGFloat = 2.0,
        forceLightInkOnDarkPaper: Bool = false,
        mapPoint: (CGPoint) -> CGPoint
    ) -> [PKStroke] {
        var result: [PKStroke] = []
        let now = Date()
        for (idx, poly) in polylines.enumerated() where poly.count >= 2 {
            let colorHex = colorsHex.indices.contains(idx) ? colorsHex[idx] : "#315FE7"
            let rawColor = LessonSavePayloadBuilder.uiColor(hex: colorHex)
            let color = forceLightInkOnDarkPaper
                ? AIStagingStrokeOverlayView.adaptInkColorForDarkCanvasIfNeeded(rawColor, isHighlighter: false)
                : rawColor
            let ink = PKInk(.pen, color: color)
            var controlPoints: [PKStrokePoint] = []
            for (ptIdx, rawPt) in poly.enumerated() {
                let mapped = mapPoint(rawPt)
                guard mapped.x.isFinite && mapped.y.isFinite else { continue }
                controlPoints.append(PKStrokePoint(
                    location: mapped,
                    timeOffset: TimeInterval(ptIdx) * 0.012,
                    size: CGSize(width: strokeWidth, height: strokeWidth),
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0,
                    altitude: .pi / 2
                ))
            }
            guard controlPoints.count >= 2 else { continue }
            let path = PKStrokePath(
                controlPoints: controlPoints,
                creationDate: now.addingTimeInterval(Double(idx) * 0.001)
            )
            result.append(PKStroke(ink: ink, path: path))
        }
        return result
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
        guard !isLeavingEditor else { return }
        guard !isCovered else {
            session.canvas?.setExternalProjectionActive(false)
            return
        }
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
            let alreadyText = (activeTool == .text)
            openStylePopoverTool = nil
            session.canvas?.setLaserModeActive(false)
            if alreadyText && togglePopoverIfSame {
                pushWritingStyleToToolbox()
                return
            }
            activeTool = .text
            session.canvas?.setPaperInteractiveToolMode(.text)
            return
        }

        if tool == .tape {
            let alreadyTape = (activeTool == .tape)
            activeTool = .tape
            session.canvas?.setLaserModeActive(false)
            session.canvas?.setTapeToolConfiguration(style: tapeState.style, bandWidth: CGFloat(tapeState.bandWidth))
            session.canvas?.setPaperInteractiveToolMode(.tape)
            if alreadyTape && togglePopoverIfSame {
                openStylePopoverTool = (openStylePopoverTool == .tape) ? nil : .tape
            } else {
                openStylePopoverTool = nil
            }
            return
        }

        if tool == .stickyNote {
            let alreadySticky = (activeTool == .stickyNote)
            activeTool = .stickyNote
            session.canvas?.setLaserModeActive(false)
            session.canvas?.setStickyNoteToolStyle(prefs.stickyNoteStyle)
            session.canvas?.setPaperInteractiveToolMode(.stickyNote)
            if alreadySticky && togglePopoverIfSame {
                openStylePopoverTool = (openStylePopoverTool == .stickyNote) ? nil : .stickyNote
            } else {
                openStylePopoverTool = nil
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
            session.canvas?.setPaperInteractiveToolMode(.none)
            session.canvas?.setLaserStyle(prefs.laserSettings)
            session.canvas?.setLaserModeActive(true)
            return
        }

        // 退出激光笔与交互式点放工具态返回书写/擦除/套索态，但保持外接投屏镜像持续不断开！
        session.canvas?.setLaserModeActive(false)
        session.canvas?.setPaperInteractiveToolMode(.none)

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
            if prefs.lassoMode == .rectangle {
                session.canvas?.clearInkSelection()
            } else {
                paperAnchoredRectSelection = nil
            }
            toolbox.take(.lasso)
        case .text, .tape, .stickyNote, .laser, .ruler:
            break
        }
    }

    private func applyFavoriteSlot(_ slot: FavoriteToolSlot) {
        session.canvas?.setLaserModeActive(false)
        session.canvas?.setPaperInteractiveToolMode(.none)
        writingStyle = IBWritingStyleState(slot: slot)
        pushWritingStyleToToolbox()
    }

    private func pushWritingStyleToToolbox() {
        session.canvas?.setPaperInteractiveToolMode(.none)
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
        // 在更新 toolbox 之后同步完整 IBWritingStyleState（含真实笔刷类型、压感开关、不透明度与虚实线）至纸张/PDF 统一画笔引擎
        session.canvas?.setWritingStyle(writingStyle)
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
        aiCoordinator.viewportToContentRectConverter = { [weak session] viewportRect in
            guard let session,
                  let pageStack = session.canvas as? PageStackController else {
                return viewportRect
            }
            let hitCenter = CGPoint(x: viewportRect.midX, y: viewportRect.midY)
            let targetIdx = pageStack.liveVoiceTargetPageIndex(
                forViewportPoint: hitCenter,
                fallbackPageIndex: session.currentPage
            ) ?? session.currentPage
            return pageStack.convertViewportRectToPage(viewportRect, pageIndex: targetIdx) ?? viewportRect
        }
        aiCoordinator.surroundingContextProvider = { [weak document, weak session] in
            guard let document, let session else { return nil }
            return "纸张/PDF 笔记：《\(document.title)》，第 \(session.currentPage + 1) / \(document.pages.count) 页"
        }
        aiCoordinator.currentAnchorProvider = { [weak session, weak document] in
            let idx = session?.currentPage
            let uuid = idx.flatMap { document?.pages.indices.contains($0) == true ? document?.pages[$0].id : nil }
            return NoteAIConversationAnchor(sceneKey: nil, pageIndex: idx, pageUUID: uuid, layerKey: nil)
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
        if let anchored = activeVisiblePaperRectSelection {
            let canvasBounds = session.canvas?.canvasViewportBounds ?? CGRect(x: 0, y: 0, width: max(stageWidth, 360), height: max(stageHeight, 480))
            aiCoordinator.triggerForRegionSelection(anchored.viewportRect, viewportBounds: canvasBounds, taskModeOverride: taskModeOverride)
            return
        }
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
        putAIImageOnPaper(
            html: asset.renderedHTML,
            width: max(240, CGFloat(asset.preferredWidth)),
            height: max(240, CGFloat(asset.preferredHeight) + 120),
            replacing: false,
            geometrySpec: asset.geometrySpec ?? asset.plotSpec?.geometrySpec,
            geometryState: asset.geometryState
        )
    }

    private func putAIImageOnPaper(
        html: String,
        width: CGFloat,
        height: CGFloat,
        replacing: Bool,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil
    ) {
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
            let resolvedSpec = geometrySpec ?? result.analysisResult.plotSpec?.geometrySpec
            guard let image = await aiCoordinator.renderHTMLToImage(
                html: html,
                targetWidth: width,
                maxHeight: height,
                geometrySpec: resolvedSpec,
                geometryState: geometryState,
                theme: result.cardTheme
            ) else {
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
                    let targetPage = document.pages[session.currentPage]
                    let sheet = targetPage.sheetSize
                    let fit = min(sheet.width * 0.55 / picture.size.width, sheet.height * 0.4 / picture.size.height)
                    let itemSize = CGSize(width: picture.size.width * fit, height: picture.size.height * fit)
                    let anchorPoint: CGPoint? = {
                        if let firstSource = result.inkSources.first,
                           firstSource.layer == targetPage.id.uuidString,
                           !firstSource.bounds.isNull,
                           !firstSource.bounds.isEmpty {
                            let desiredY = min(
                                max(itemSize.height * 0.5 + 16, firstSource.bounds.maxY + itemSize.height * 0.5 + 18),
                                max(itemSize.height * 0.5 + 16, targetPage.size.height - itemSize.height * 0.5 - 16)
                            )
                            let desiredX = min(
                                max(itemSize.width * 0.5 + 16, firstSource.bounds.midX),
                                max(itemSize.width * 0.5 + 16, targetPage.size.width - itemSize.width * 0.5 - 16)
                            )
                            return CGPoint(x: desiredX, y: desiredY)
                        }
                        return canvas.visibleCenter(ofPage: session.currentPage)
                    }()
                    session.addItem(.image(file: file), size: itemSize, at: anchorPoint)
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
        isLeavingEditor = true
        if document.hasEditsSinceOpen && !document.isReadOnly {
            document.recordVersionSnapshot(summary: "退出自动保存", respectCooldown: false)
        }
        InkBridgeDiagnosticLogger.shared.log(.canvas, action: "pdf.editor.close", detail: "pages=\(document.pages.count)")
        paperAnchoredRectSelection = nil
        lessonController.endSession()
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

// MARK: - 经典纸张 / PDF 方形框选覆层（页坐标锚定 + 双指滚缩 100% 透传，不侵入 PageStack）

/// 纸张 / PDF 端锚定于目标页坐标系的方形框选快照（双指滚动、捏合缩放、窗口尺寸变化时自动重投影跟走）。
struct PaperAnchoredRectSelection: Equatable, Sendable {
    var pageIndex: Int
    var pageID: UUID?
    var pageRect: CGRect
    var viewportRect: CGRect
}

private struct PaperRectMarqueeOverlayRepresentable: UIViewRepresentable {
    @Binding var anchoredSelection: PaperAnchoredRectSelection?
    var pageStackProvider: () -> PageStackController?
    var fallbackPageIndex: Int
    var pageIDForIndex: (Int) -> UUID?

    func makeUIView(context: Context) -> PaperRectMarqueeCanvasView {
        let view = PaperRectMarqueeCanvasView()
        view.pageStackProvider = pageStackProvider
        view.fallbackPageIndex = fallbackPageIndex
        view.pageIDForIndex = pageIDForIndex
        view.onAnchoredSelectionChanged = { next in
            if anchoredSelection != next {
                anchoredSelection = next
            }
        }
        view.attachIfNeeded()
        return view
    }

    func updateUIView(_ uiView: PaperRectMarqueeCanvasView, context: Context) {
        uiView.pageStackProvider = pageStackProvider
        uiView.fallbackPageIndex = fallbackPageIndex
        uiView.pageIDForIndex = pageIDForIndex
        uiView.onAnchoredSelectionChanged = { next in
            if anchoredSelection != next {
                anchoredSelection = next
            }
        }
        uiView.attachIfNeeded()
        if !uiView.isInteracting && uiView.anchoredSelection != anchoredSelection {
            uiView.anchoredSelection = anchoredSelection
        }
    }

    static func dismantleUIView(_ uiView: PaperRectMarqueeCanvasView, coordinator: ()) {
        uiView.detachFromHost()
    }
}

/// 纸张 / PDF 端方形框选交互视图：
/// - `hitTest` 严格穿透：仅命中已建立选框本体或四角 44×44pt 句柄时拦截，空白处 100% 返回 `nil` 透传；
/// - 底层 `PencilCaptureGestureRecognizer(allowsFingerInput: true)` 直接挂载在 `PageStackController.view`，
///   实现 Apple Pencil / 单指拖拽拉框 + 同帧/异步双指自动放弃让行 `UIScrollView` 双指滚屏与捏合缩放；
/// - 借助 KVO 监听 `UIScrollView.contentOffset` / `zoomScale` / `bounds`，将选框锚定于目标页坐标实时跟走。
final class PaperRectMarqueeCanvasView: UIView, UIGestureRecognizerDelegate {
    private enum DragMode {
        case none
        case creating(origin: CGPoint)
        case moving(initialRect: CGRect, startPoint: CGPoint)
        case resizing(initialRect: CGRect, cornerIndex: Int)
    }

    var onAnchoredSelectionChanged: ((PaperAnchoredRectSelection?) -> Void)?
    var onSelectionRectChanged: ((CGRect?) -> Void)?
    var pageStackProvider: (() -> PageStackController?)?
    var fallbackPageIndex: Int = 0
    var pageIDForIndex: ((Int) -> UUID?)?

    var anchoredSelection: PaperAnchoredRectSelection? {
        didSet {
            if anchoredSelection != oldValue {
                setNeedsDisplay()
            }
        }
    }

    var selectionRect: CGRect? {
        get { anchoredSelection?.viewportRect }
        set {
            if let rect = newValue {
                commitSelectionRect(rect, notify: false)
            } else {
                anchoredSelection = nil
            }
        }
    }

    private(set) var isInteracting: Bool = false
    private(set) weak var hostPageStack: PageStackController?
    private weak var hostGestureView: UIView?
    private weak var observedScrollView: UIScrollView?
    nonisolated(unsafe) private var scrollObservations: [NSKeyValueObservation] = []

    let rectCaptureRecognizer = PencilCaptureGestureRecognizer()
    private let allowDirectLassoDraw = ProcessInfo.processInfo.arguments.contains("-uiTestingAllowDirectLassoDraw")
    private var activeTouch: UITouch?
    private var dragMode: DragMode = .none
    private var liveCreateRect: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw

        // 画方形套索默认仅响应 Apple Pencil，手指上下滑动顺畅滚屏不误触套索（保留 -uiTestingAllowDirectLassoDraw 测试开关）
        rectCaptureRecognizer.allowsFingerInput = allowDirectLassoDraw
        rectCaptureRecognizer.usesStrictInkForceGating = false
        rectCaptureRecognizer.holdToSnapEnabled = false
        rectCaptureRecognizer.blankLongPressEnabled = false
        rectCaptureRecognizer.delegate = self
        rectCaptureRecognizer.onPencilEvent = { [weak self] event in
            self?.handleCapturedPencilEvent(event)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for obs in scrollObservations { obs.invalidate() }
        scrollObservations.removeAll()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            detachFromHost()
        } else {
            attachIfNeeded()
            if hostPageStack == nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.attachIfNeeded()
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
        reprojectAnchoredSelection()
    }

    func attachIfNeeded() {
        if let provided = pageStackProvider?() {
            attach(to: provided)
        }
    }

    /// 将方形框选单指/Pencil 捕获手势与 KVO 滚缩追踪绑定至 `PageStackController.view`（零侵入 `PageStack.swift`）。
    func attach(to pageStack: PageStackController?) {
        guard let pageStack, pageStack.isViewLoaded else {
            if pageStack == nil {
                detachFromHost()
            }
            return
        }
        let targetView = pageStack.view
        if hostPageStack === pageStack && hostGestureView === targetView && rectCaptureRecognizer.view === targetView {
            return
        }
        detachFromHost()
        hostPageStack = pageStack
        hostGestureView = targetView
        targetView?.addGestureRecognizer(rectCaptureRecognizer)

        if let scroll = targetView?.subviews.first(where: { $0 is UIScrollView }) as? UIScrollView {
            observedScrollView = scroll
            scrollObservations = [
                scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                    Self.dispatchMainSync { self?.reprojectAnchoredSelection() }
                },
                scroll.observe(\.zoomScale, options: [.new]) { [weak self] _, _ in
                    Self.dispatchMainSync { self?.reprojectAnchoredSelection() }
                },
                scroll.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                    Self.dispatchMainSync { self?.reprojectAnchoredSelection() }
                },
                scroll.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                    Self.dispatchMainSync { self?.reprojectAnchoredSelection() }
                }
            ]
        }
        reprojectAnchoredSelection()
    }

    /// 离场/切工具/切回自由套索/进入只读时彻底卸载手势识别器与 KVO 监听，不留任何拦截残留。
    func detachFromHost() {
        rectCaptureRecognizer.cancelForLayerChange()
        rectCaptureRecognizer.view?.removeGestureRecognizer(rectCaptureRecognizer)
        for obs in scrollObservations { obs.invalidate() }
        scrollObservations.removeAll()
        observedScrollView = nil
        hostGestureView = nil
        hostPageStack = nil
        cancelDrag()
    }

    private nonisolated static func dispatchMainSync(_ block: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { block() }
        } else {
            DispatchQueue.main.async { block() }
        }
    }

    // MARK: - 精确穿透 hitTest（仅命中已选框本体或四角 44×44pt 句柄时拦截，空白处 100% 透传）

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard containsInteractiveSelectionPoint(point) else { return nil }
        return self
    }

    func containsInteractiveSelectionPoint(_ point: CGPoint) -> Bool {
        guard let rect = selectionRect else { return false }
        return hitCornerIndex(at: point, for: rect) != nil || rect.contains(point)
    }

    private func hitCornerIndex(at point: CGPoint, for rect: CGRect) -> Int? {
        let corners: [CGPoint] = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ]
        var bestIdx: Int?
        var bestDist: CGFloat = 26.0
        for (idx, corner) in corners.enumerated() {
            let d = hypot(point.x - corner.x, point.y - corner.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    // MARK: - UIGestureRecognizerDelegate（画套索仅响应 Apple Pencil，手指滑屏 100% 放行，已有选框允许手指调整）

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === rectCaptureRecognizer else { return true }
        let allowed = (touch.type == .pencil) || (allowDirectLassoDraw && touch.type == .direct && touch.majorRadius <= 26.0)
        guard allowed else {
            return false
        }
        // 若落点命中已激活选框本体或四角手柄，礼让给本视图直接调整选框
        let ptInSelf = touch.location(in: self)
        if containsInteractiveSelectionPoint(ptInSelf) {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === rectCaptureRecognizer else { return false }
        if otherGestureRecognizer is UIHoverGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer {
            return false
        }
        if let otherView = otherGestureRecognizer.view,
           otherView === self || otherView.isDescendant(of: self) {
            return false
        }
        return true
    }

    // MARK: - 捕获事件与页坐标锚定重投影

    func handleCapturedPencilEvent(_ event: PencilCaptureEvent) {
        let mapPoint: (CGPoint) -> CGPoint = { raw in
            if let sourceView = self.hostGestureView, sourceView !== self {
                return self.convert(raw, from: sourceView)
            }
            return raw
        }
        switch event.phase {
        case .began:
            let start = mapPoint(event.coalescedSamples.first?.location ?? event.primarySample.location)
            beginCreateDrag(at: start)
        case .moved:
            let current = mapPoint(event.coalescedSamples.last?.location ?? event.primarySample.location)
            updateDrag(to: current)
        case .ended:
            let end = mapPoint(event.coalescedSamples.last?.location ?? event.primarySample.location)
            endDrag(at: end)
        case .cancelled:
            cancelDrag()
        }
    }

    private func beginCreateDrag(at point: CGPoint) {
        isInteracting = true
        if anchoredSelection != nil {
            anchoredSelection = nil
            onAnchoredSelectionChanged?(nil)
            onSelectionRectChanged?(nil)
        }
        dragMode = .creating(origin: point)
        liveCreateRect = nil
        setNeedsDisplay()
    }

    private func commitSelectionRect(_ rectInSelf: CGRect, notify: Bool = true) {
        let nextAnchored: PaperAnchoredRectSelection
        if let pageStack = hostPageStack, pageStack.isViewLoaded, let stackView = pageStack.view {
            let rectInStack = (stackView === self) ? rectInSelf : convert(rectInSelf, to: stackView)
            let hitCenter = CGPoint(x: rectInStack.midX, y: rectInStack.midY)
            let targetPageIdx = pageStack.liveVoiceTargetPageIndex(
                forViewportPoint: hitCenter,
                fallbackPageIndex: fallbackPageIndex
            ) ?? fallbackPageIndex
            let pageRect = pageStack.convertViewportRectToPage(rectInStack, pageIndex: targetPageIdx) ?? rectInStack
            nextAnchored = PaperAnchoredRectSelection(
                pageIndex: targetPageIdx,
                pageID: pageIDForIndex?(targetPageIdx),
                pageRect: pageRect,
                viewportRect: rectInSelf
            )
        } else {
            nextAnchored = PaperAnchoredRectSelection(
                pageIndex: fallbackPageIndex,
                pageID: pageIDForIndex?(fallbackPageIndex),
                pageRect: rectInSelf,
                viewportRect: rectInSelf
            )
        }
        anchoredSelection = nextAnchored
        if notify {
            onAnchoredSelectionChanged?(nextAnchored)
            onSelectionRectChanged?(nextAnchored.viewportRect)
        }
    }

    /// 随 `UIScrollView` 滚动、捏合缩放或窗口尺寸变化，按已锚定的页坐标精确重投影选框视口位置。
    /// 若锚定页已不在 `liveVoiceVisiblePages`（如单页流翻页、切入无限白板、页抽屉跳页或连续流完全滚离），立即清理防止鬼影与错页。
    func reprojectAnchoredSelection() {
        guard !isInteracting,
              var current = anchoredSelection,
              let pageStack = hostPageStack,
              pageStack.isViewLoaded,
              let stackView = pageStack.view,
              stackView.bounds.width >= 1,
              stackView.bounds.height >= 1 else { return }

        let visiblePages = pageStack.liveVoiceVisiblePages
        guard visiblePages.contains(where: { $0.index == current.pageIndex }),
              let rectInStack = pageStack.convertPageRectToViewport(current.pageRect, pageIndex: current.pageIndex),
              !rectInStack.isNull, !rectInStack.isEmpty else {
            anchoredSelection = nil
            onAnchoredSelectionChanged?(nil)
            onSelectionRectChanged?(nil)
            return
        }
        let projectedInSelf = (stackView === self) ? rectInStack : convert(rectInStack, from: stackView)
        guard abs(projectedInSelf.minX - current.viewportRect.minX) > 0.25
            || abs(projectedInSelf.minY - current.viewportRect.minY) > 0.25
            || abs(projectedInSelf.width - current.viewportRect.width) > 0.25
            || abs(projectedInSelf.height - current.viewportRect.height) > 0.25 else {
            return
        }
        current.viewportRect = projectedInSelf
        anchoredSelection = current
        onAnchoredSelectionChanged?(current)
        onSelectionRectChanged?(projectedInSelf)
    }

    // MARK: - 选框拖拽创建 / 四角微调 / 内部平移（同时供单测直驱）

    func beginDrag(at point: CGPoint) {
        isInteracting = true
        if let existing = selectionRect {
            if let corner = hitCornerIndex(at: point, for: existing) {
                dragMode = .resizing(initialRect: existing, cornerIndex: corner)
                return
            }
            if existing.contains(point) {
                dragMode = .moving(initialRect: existing, startPoint: point)
                return
            }
            anchoredSelection = nil
            onAnchoredSelectionChanged?(nil)
            onSelectionRectChanged?(nil)
        }
        dragMode = .creating(origin: point)
        liveCreateRect = nil
        setNeedsDisplay()
    }

    func updateDrag(to point: CGPoint) {
        switch dragMode {
        case .none:
            break
        case .creating(let origin):
            let rect = NotabilityOverlayView.normalizedSelectionRect(from: origin, to: point, clampedTo: bounds)
            liveCreateRect = (rect.width >= 3 || rect.height >= 3) ? rect : nil
            setNeedsDisplay()
        case .moving(let initialRect, let startPoint):
            let delta = CGSize(width: point.x - startPoint.x, height: point.y - startPoint.y)
            let moved = NotabilityOverlayView.movedSelectionRect(from: initialRect, by: delta, in: bounds)
            commitSelectionRect(moved)
        case .resizing(let initialRect, let cornerIndex):
            let resized = NotabilityOverlayView.resizedSelectionRect(
                from: initialRect,
                cornerIndex: cornerIndex,
                to: point,
                in: bounds
            )
            commitSelectionRect(resized)
        }
    }

    func endDrag(at point: CGPoint) {
        defer {
            isInteracting = false
            dragMode = .none
            liveCreateRect = nil
            setNeedsDisplay()
        }
        switch dragMode {
        case .none:
            break
        case .creating(let origin):
            let rect = NotabilityOverlayView.normalizedSelectionRect(from: origin, to: point, clampedTo: bounds)
            guard rect.width >= 14 && rect.height >= 14 else {
                anchoredSelection = nil
                onAnchoredSelectionChanged?(nil)
                onSelectionRectChanged?(nil)
                return
            }
            commitSelectionRect(rect)
        case .moving(let initialRect, let startPoint):
            let delta = CGSize(width: point.x - startPoint.x, height: point.y - startPoint.y)
            let moved = NotabilityOverlayView.movedSelectionRect(from: initialRect, by: delta, in: bounds)
            commitSelectionRect(moved)
        case .resizing(let initialRect, let cornerIndex):
            let resized = NotabilityOverlayView.resizedSelectionRect(
                from: initialRect,
                cornerIndex: cornerIndex,
                to: point,
                in: bounds
            )
            commitSelectionRect(resized)
        }
    }

    func cancelDrag() {
        switch dragMode {
        case .moving(let initialRect, _), .resizing(let initialRect, _):
            commitSelectionRect(initialRect)
        case .creating, .none:
            break
        }
        isInteracting = false
        dragMode = .none
        liveCreateRect = nil
        activeTouch = nil
        setNeedsDisplay()
    }

    /// 供已命中选框内部/四角手柄后的直接微调与平移使用；同帧或异步双指落屏均立即放弃，绝不误开框。
    static func shouldRejectMultiTouchDirectInput(
        touchesInEvent: Int,
        activeDirectTouchCount: Int,
        hasActiveTouch: Bool
    ) -> Bool {
        hasActiveTouch || touchesInEvent >= 2 || activeDirectTouchCount >= 2
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let activeDirectCount = (event?.allTouches ?? touches).filter {
            $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled
        }.count
        if Self.shouldRejectMultiTouchDirectInput(
            touchesInEvent: touches.count,
            activeDirectTouchCount: activeDirectCount,
            hasActiveTouch: activeTouch != nil
        ) {
            cancelDrag()
            return
        }
        let candidate = touches.first(where: { $0.type == .pencil })
            ?? touches.first(where: { $0.type == .direct && $0.majorRadius <= 26.0 })
        guard let touch = candidate else { return }
        activeTouch = touch
        beginDrag(at: touch.preciseLocation(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let activeDirectCount = (event?.allTouches ?? touches).filter {
            $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled
        }.count
        if (touch.type == .direct && touch.majorRadius > 26.0) || activeDirectCount >= 2 {
            cancelDrag()
            return
        }
        updateDrag(to: touch.preciseLocation(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        endDrag(at: touch.preciseLocation(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        cancelDrag()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let displayRect = liveCreateRect ?? selectionRect
        guard let box = displayRect, box.width > 1, box.height > 1 else { return }

        ctx.saveGState()
        let cornerRadius: CGFloat = min(6, min(box.width, box.height) * 0.25)
        let path = UIBezierPath(roundedRect: box, cornerRadius: cornerRadius)
        InkColor.notabilityBlue.uiColor.withAlphaComponent(0.08).setFill()
        path.fill()

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        UIColor.white.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 3.2
        path.stroke()

        InkColor.notabilityBlue.uiColor.setStroke()
        path.lineWidth = 1.8
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()

        if liveCreateRect != nil {
            let arm = min(12.0, min(box.width, box.height) * 0.28)
            if arm >= 4 {
                let brackets = UIBezierPath()
                brackets.move(to: CGPoint(x: box.minX, y: box.minY + arm))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.minX + arm, y: box.minY))
                brackets.move(to: CGPoint(x: box.maxX - arm, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.minY))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.minY + arm))
                brackets.move(to: CGPoint(x: box.maxX, y: box.maxY - arm))
                brackets.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.maxX - arm, y: box.maxY))
                brackets.move(to: CGPoint(x: box.minX + arm, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.maxY))
                brackets.addLine(to: CGPoint(x: box.minX, y: box.maxY - arm))
                brackets.lineWidth = 2.4
                brackets.lineCapStyle = .round
                brackets.lineJoinStyle = .round
                InkColor.notabilityBlue.uiColor.setStroke()
                brackets.stroke()
            }
        } else {
            let corners: [CGPoint] = [
                CGPoint(x: box.minX, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY),
                CGPoint(x: box.minX, y: box.maxY)
            ]
            let r: CGFloat = 7.5
            for pt in corners {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.18).cgColor)
                let dotRect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: dotRect).fill()
                ctx.restoreGState()

                let ring = UIBezierPath(ovalIn: dotRect)
                ring.lineWidth = 2.2
                InkColor.notabilityBlue.uiColor.setStroke()
                ring.stroke()
            }
        }
        ctx.restoreGState()
    }
}

// MARK: - PDF 右上角 ••• 深色磨砂设置弹窗（1:1 对标 ebb8ada3.png & 3aec5054.png）

private struct PDFMoreMenuPopoverCard: View {
    let document: NotebookDocument
    let pageFlow: PageFlow
    @Binding var showStatusBar: Bool
    var onQuickExportPDF: () -> Void
    var onExportAs: () -> Void
    var onStartStudySession: () -> Void
    var onOpenTemplateSettings: () -> Void
    var onFitWidth: () -> Void
    var onSelectPageFlow: (PageFlow) -> Void
    var onRenameDocument: () -> Void
    var onOpenVersionHistory: () -> Void
    var onOpenGeneralSettings: () -> Void
    var onOpenPencilSettings: () -> Void

    @State private var isViewSettingsExpanded = false
    @AppStorage(SettingsKey.darkPaper) private var matchContentTheme = true

    private static let createdFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 · HH:mm"
        return df
    }()

    var body: some View {
        VStack(spacing: 8) {
            // 第一组：快速导出 + 导出为……
            groupedCard {
                menuRow(
                    title: "快速导出",
                    subtitle: "PDF，所有页面",
                    action: onQuickExportPDF
                ) {
                    InkBridgeIcon(.share, size: 17, color: .white.opacity(0.86))
                }
                cardDivider
                menuRow(title: "导出为……", action: onExportAs) {
                    exportSquareVectorIcon
                }
            }

            // 第二组：开启学习时段
            groupedCard {
                menuRow(title: "开启学习时段", action: onStartStudySession) {
                    InkBridgeIcon(.clock, size: 17, color: .white.opacity(0.86))
                }
            }

            // 第三组：模板设置 + 可内联展开的查看设置（1:1 对标 3aec5054.png）
            groupedCard {
                menuRow(title: "模板设置", action: onOpenTemplateSettings) {
                    InkBridgeIcon(.gridView, size: 16.5, color: .white.opacity(0.86))
                }
                cardDivider
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        isViewSettingsExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Text("查看设置")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(.white)
                        Spacer()
                        InkBridgeIcon(
                            isViewSettingsExpanded ? .chevronDown : .chevronRight,
                            size: 13,
                            color: .white.opacity(0.75)
                        )
                        .rotationEffect(isViewSettingsExpanded ? .degrees(180) : .zero)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pdf.more.viewSettings")

                if isViewSettingsExpanded {
                    viewSettingsExpandedCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            // 第四组：文档标题与创建时间
            groupedCard {
                menuRow(
                    title: document.title.isEmpty ? "未命名笔记" : document.title,
                    subtitle: "创建于：\(Self.createdFormatter.string(from: document.manifest.createdAt))",
                    action: onRenameDocument
                ) {
                    InkBridgeIcon(.chevronRight, size: 13, color: .white.opacity(0.65))
                }
            }

            // 第五组：版本历史
            groupedCard {
                menuRow(title: "版本历史", action: onOpenVersionHistory) {
                    versionHistoryVectorIcon
                }
            }

            // 第六组：底部设置 & 手写偏好双格按钮
            HStack(spacing: 0) {
                Button(action: onOpenGeneralSettings) {
                    InkBridgeIcon(.settings, size: 18, color: .white.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全局设置")

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1, height: 22)

                Button(action: onOpenPencilSettings) {
                    InkBridgeIcon(.pen, size: 17.5, color: .white.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("手写偏好设置")
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 0.8))
        }
        .padding(12)
        .frame(width: 278)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.24, green: 0.25, blue: 0.27).opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
    }

    private var viewSettingsExpandedCard: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.8)

            Button(action: onFitWidth) {
                HStack(spacing: 10) {
                    fitWidthVectorIcon
                    Text("适合宽度")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.8).padding(.leading, 14)

            Button {
                onSelectPageFlow(.continuous)
            } label: {
                HStack(spacing: 10) {
                    seamlessScrollVectorIcon
                    Text("无缝")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    if pageFlow == .continuous {
                        InkBridgeIcon(.check, size: 14, color: .white)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pdf.viewSettings.seamless")

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.8).padding(.leading, 14)

            Button {
                onSelectPageFlow(.single)
            } label: {
                HStack(spacing: 10) {
                    singlePageVectorIcon
                    Text("单页")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    if pageFlow == .single {
                        InkBridgeIcon(.check, size: 14, color: .white)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pdf.viewSettings.singlePage")

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.8).padding(.leading, 14)

            HStack(spacing: 10) {
                moonThemeVectorIcon
                Text("内容匹配主题")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Toggle("", isOn: $matchContentTheme)
                    .labelsHidden()
                    .tint(Color(red: 0.24, green: 0.54, blue: 0.99))
                    .scaleEffect(0.84)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.8).padding(.leading, 14)

            HStack(spacing: 10) {
                statusBarVectorIcon
                Text("状态栏")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Toggle("", isOn: $showStatusBar)
                    .labelsHidden()
                    .tint(Color(red: 0.24, green: 0.54, blue: 0.99))
                    .scaleEffect(0.84)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .background(Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.95))
    }

    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var cardDivider: some View {
        Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.8).padding(.horizontal, 12)
    }

    private func menuRow<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, subtitle == nil ? 0 : 8)
            .frame(minHeight: subtitle == nil ? 44 : 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var exportSquareVectorIcon: some View {
        Canvas { ctx, sz in
            let box = Path(roundedRect: CGRect(x: 2.5, y: 4.5, width: 11, height: 11), cornerRadius: 2.2)
            ctx.stroke(box, with: .color(.white.opacity(0.86)), style: StrokeStyle(lineWidth: 1.4, dash: [2.5, 2]))
            var arr = Path()
            arr.move(to: CGPoint(x: 9, y: 9))
            arr.addLine(to: CGPoint(x: 15.5, y: 2.5))
            arr.move(to: CGPoint(x: 11.5, y: 2.5))
            arr.addLine(to: CGPoint(x: 15.5, y: 2.5))
            arr.addLine(to: CGPoint(x: 15.5, y: 6.5))
            ctx.stroke(arr, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var versionHistoryVectorIcon: some View {
        Canvas { ctx, sz in
            let c = CGPoint(x: 9, y: 9)
            var arc = Path()
            arc.addArc(center: c, radius: 6.5, startAngle: .degrees(-140), endAngle: .degrees(165), clockwise: false)
            ctx.stroke(arc, with: .color(.white.opacity(0.88)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            var hands = Path()
            hands.move(to: CGPoint(x: 9, y: 5.5))
            hands.addLine(to: c)
            hands.addLine(to: CGPoint(x: 11.8, y: 10.6))
            ctx.stroke(hands, with: .color(.white.opacity(0.88)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var fitWidthVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 3, y: 9))
            p.addLine(to: CGPoint(x: 15, y: 9))
            p.move(to: CGPoint(x: 6, y: 6))
            p.addLine(to: CGPoint(x: 3, y: 9))
            p.addLine(to: CGPoint(x: 6, y: 12))
            p.move(to: CGPoint(x: 12, y: 6))
            p.addLine(to: CGPoint(x: 15, y: 9))
            p.addLine(to: CGPoint(x: 12, y: 12))
            ctx.stroke(p, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var seamlessScrollVectorIcon: some View {
        Canvas { ctx, _ in
            let rect = Path(roundedRect: CGRect(x: 3.5, y: 2.5, width: 11, height: 13), cornerRadius: 2)
            ctx.stroke(rect, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.35))
            var dash = Path()
            dash.move(to: CGPoint(x: 3.5, y: 9))
            dash.addLine(to: CGPoint(x: 14.5, y: 9))
            ctx.stroke(dash, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
        }
        .frame(width: 18, height: 18)
    }

    private var singlePageVectorIcon: some View {
        Canvas { ctx, _ in
            let rect = Path(roundedRect: CGRect(x: 2.5, y: 3.5, width: 13, height: 11), cornerRadius: 2)
            ctx.stroke(rect, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.35))
            var sep = Path()
            sep.move(to: CGPoint(x: 9, y: 3.5))
            sep.addLine(to: CGPoint(x: 9, y: 14.5))
            ctx.stroke(sep, with: .color(.white.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2))
        }
        .frame(width: 18, height: 18)
    }

    private var moonThemeVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.addArc(center: CGPoint(x: 9, y: 9), radius: 5.8, startAngle: .degrees(35), endAngle: .degrees(290), clockwise: false)
            p.addArc(center: CGPoint(x: 11.4, y: 7.4), radius: 4.5, startAngle: .degrees(260), endAngle: .degrees(65), clockwise: true)
            ctx.stroke(p, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var statusBarVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.addArc(center: CGPoint(x: 9, y: 13), radius: 6.5, startAngle: .degrees(-140), endAngle: .degrees(-40), clockwise: false)
            p.addArc(center: CGPoint(x: 9, y: 13), radius: 3.6, startAngle: .degrees(-140), endAngle: .degrees(-40), clockwise: false)
            ctx.stroke(p, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            ctx.fill(Path(ellipseIn: CGRect(x: 7.8, y: 12.2, width: 2.4, height: 2.4)), with: .color(.white.opacity(0.9)))
        }
        .frame(width: 18, height: 18)
    }
}

// MARK: - 模板设置弹窗（支持空白 PDF / 已设模板页随时再次更换模板与纸色）

private struct PDFTemplateSettingsSheetView: View {
    let document: NotebookDocument
    let currentPageIndex: Int
    var onApply: (PaperTemplate, PaperColor, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTemplate: PaperTemplate
    @State private var selectedColor: PaperColor
    @State private var applyToAllTemplatePages = false

    private static let featuredTemplates: [PaperTemplate] = [
        .blank, .standardRuled, .narrowRuled, .wideRuled,
        .grid, .dotted, .coordinate, .cornell,
        .mistakeLog, .engineering, .checklist, .dayPlanner
    ]

    init(document: NotebookDocument, currentPageIndex: Int, onApply: @escaping (PaperTemplate, PaperColor, Bool) -> Void) {
        self.document = document
        self.currentPageIndex = currentPageIndex
        self.onApply = onApply
        let page = document.pages.indices.contains(currentPageIndex) ? document.pages[currentPageIndex] : nil
        _selectedTemplate = State(initialValue: page?.template ?? .blank)
        _selectedColor = State(initialValue: page?.paperColor ?? .white)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("模板设置")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("取消") { dismiss() }
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.7))
                    .buttonStyle(.plain)
                    .padding(.trailing, 12)
                Button("应用") {
                    onApply(selectedTemplate, selectedColor, applyToAllTemplatePages)
                    dismiss()
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(Capsule().fill(Color(red: 0.22, green: 0.51, blue: 0.98)))
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .frame(height: 58)

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 纸张底色
                    VStack(alignment: .leading, spacing: 10) {
                        Text("纸张底色")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(PaperColor.allCases) { color in
                                    let rgb = color.rgb
                                    let isSelected = selectedColor == color
                                    Button {
                                        selectedColor = color
                                    } label: {
                                        VStack(spacing: 6) {
                                            Circle()
                                                .fill(Color(red: rgb.0, green: rgb.1, blue: rgb.2))
                                                .frame(width: 34, height: 34)
                                                .overlay(
                                                    Circle().stroke(
                                                        isSelected ? Color(red: 0.26, green: 0.56, blue: 1.0) : Color.white.opacity(0.25),
                                                        lineWidth: isSelected ? 2.6 : 1
                                                    )
                                                )
                                            Text(color.displayName)
                                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    // 纸张样式
                    VStack(alignment: .leading, spacing: 10) {
                        Text("纸张样式")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))

                        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(Self.featuredTemplates) { template in
                                let isSelected = selectedTemplate == template
                                Button {
                                    selectedTemplate = template
                                } label: {
                                    VStack(spacing: 7) {
                                        TemplateMiniPreview(template: template, color: selectedColor)
                                            .aspectRatio(595.0 / 842.0, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(
                                                        isSelected ? Color(red: 0.26, green: 0.56, blue: 1.0) : Color.white.opacity(0.18),
                                                        lineWidth: isSelected ? 2.5 : 1
                                                    )
                                            )
                                        Text(template.displayName)
                                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? Color(red: 0.45, green: 0.72, blue: 1.0) : .white.opacity(0.78))
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Toggle(isOn: $applyToAllTemplatePages) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("同步应用到全部空白与模板页")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.white)
                            Text("保留已导入的 PDF 内容页，仅统一更新当前页及所有空白/模板页样式")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(Color(red: 0.24, green: 0.54, blue: 0.99))
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
                }
                .padding(20)
            }
        }
        .background(Color(red: 0.10, green: 0.105, blue: 0.12))
        .preferredColorScheme(.dark)
    }
}

private struct TemplateMiniPreview: View {
    let template: PaperTemplate
    let color: PaperColor
    @State private var rendered: UIImage?

    var body: some View {
        Group {
            if let rendered {
                Image(uiImage: rendered)
                    .resizable()
                    .scaledToFill()
            } else {
                let rgb = color.rgb
                Rectangle().fill(Color(red: rgb.0, green: rgb.1, blue: rgb.2))
            }
        }
        .task(id: "\(template.rawValue)-\(color.rawValue)") {
            let t = template
            let c = color
            rendered = await Task.detached(priority: .userInitiated) {
                let size = CGSize(width: 140, height: 198)
                let fmt = UIGraphicsImageRendererFormat()
                fmt.scale = 2.0
                fmt.opaque = true
                return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                    PageRenderer.paperColor(c, night: false).setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                    PageRenderer.drawTemplate(t, color: c, in: ctx.cgContext, size: size, night: false)
                }
            }.value
        }
    }
}

// MARK: - 图片选中浮动操作栏 + 独立外层 ••• 更多菜单（1:1 对标 2e379463.jpg & fa352d8b.jpg，零 Emoji 全矢量图标）

private struct PDFImageSelectionActionBar: View {
    let item: PageItem
    @Binding var showMoreMenu: Bool
    @Binding var showFormatSubmenu: Bool
    var onCrop: () -> Void
    var onDuplicate: () -> Void
    var onCut: () -> Void
    var onCopy: () -> Void
    var onToggleLock: () -> Void
    var onMoveForward: () -> Void
    var onMoveBackward: () -> Void
    var onDelete: () -> Void

    var body: some View {
        // 主操作条（1:1 匹配 2e379463.jpg 9 枚矢量按钮）
        HStack(spacing: 4) {
            actionIconButton(label: "裁剪", disabled: item.isLocked, action: onCrop) {
                cropVectorIcon
            }
            actionIconButton(label: "复制副本", action: onDuplicate) {
                duplicatePlusVectorIcon
            }
            actionIconButton(label: "剪切", disabled: item.isLocked, action: onCut) {
                scissorsVectorIcon
            }
            actionIconButton(label: "拷贝", action: onCopy) {
                InkBridgeIcon(.copy, size: 15.5, color: .white)
            }
            actionIconButton(label: item.isLocked ? "解锁" : "锁定", highlighted: item.isLocked, action: onToggleLock) {
                lockVectorIcon(locked: item.isLocked)
            }
            actionIconButton(label: "上移一层", action: onMoveForward) {
                layerVectorIcon(up: true)
            }
            actionIconButton(label: "下移一层", action: onMoveBackward) {
                layerVectorIcon(up: false)
            }
            actionIconButton(label: "删除", tint: Color(red: 0.96, green: 0.36, blue: 0.36), disabled: item.isLocked, action: onDelete) {
                InkBridgeIcon(.trash, size: 15.5, color: Color(red: 0.96, green: 0.36, blue: 0.36))
            }
            actionIconButton(label: "更多", highlighted: showMoreMenu, action: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showMoreMenu.toggle()
                    if !showMoreMenu { showFormatSubmenu = false }
                }
            }) {
                moreCircleOutlineVectorIcon
            }
            .accessibilityIdentifier("pdf.image.moreButton")
        }
        .padding(.horizontal, 8)
        .frame(height: 42)
        .background(Capsule().fill(Color(red: 0.14, green: 0.145, blue: 0.165).opacity(0.92)))
        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 5)
    }

    private func actionIconButton<Icon: View>(
        label: String,
        tint: Color = .white,
        highlighted: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 32, height: 32)
                .background(Circle().fill(highlighted ? Color(red: 0.24, green: 0.54, blue: 0.99).opacity(0.35) : Color.clear))
                .opacity(disabled ? 0.38 : 1.0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    // 定制矢量图标（零 Emoji）
    private var cropVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 5, y: 2.5))
            p.addLine(to: CGPoint(x: 5, y: 12.5))
            p.addLine(to: CGPoint(x: 15, y: 12.5))
            p.move(to: CGPoint(x: 2.5, y: 5))
            p.addLine(to: CGPoint(x: 12.5, y: 5))
            p.addLine(to: CGPoint(x: 12.5, y: 15))
            ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 17, height: 17)
    }

    private var duplicatePlusVectorIcon: some View {
        Canvas { ctx, _ in
            let back = Path(roundedRect: CGRect(x: 2.5, y: 2.5, width: 9, height: 9), cornerRadius: 2)
            let front = Path(roundedRect: CGRect(x: 6, y: 6, width: 9, height: 9), cornerRadius: 2)
            ctx.stroke(back, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1.3))
            ctx.stroke(front, with: .color(.white), style: StrokeStyle(lineWidth: 1.4))
            var plus = Path()
            plus.move(to: CGPoint(x: 10.5, y: 8.5)); plus.addLine(to: CGPoint(x: 10.5, y: 12.5))
            plus.move(to: CGPoint(x: 8.5, y: 10.5)); plus.addLine(to: CGPoint(x: 12.5, y: 10.5))
            ctx.stroke(plus, with: .color(.white), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
        }
        .frame(width: 17, height: 17)
    }

    private var scissorsVectorIcon: some View {
        Canvas { ctx, _ in
            ctx.stroke(Path(ellipseIn: CGRect(x: 2.5, y: 3, width: 4.5, height: 4.5)), with: .color(.white), style: StrokeStyle(lineWidth: 1.35))
            ctx.stroke(Path(ellipseIn: CGRect(x: 2.5, y: 10, width: 4.5, height: 4.5)), with: .color(.white), style: StrokeStyle(lineWidth: 1.35))
            var blades = Path()
            blades.move(to: CGPoint(x: 6.5, y: 6.5)); blades.addLine(to: CGPoint(x: 14.5, y: 13))
            blades.move(to: CGPoint(x: 6.5, y: 11)); blades.addLine(to: CGPoint(x: 14.5, y: 4.5))
            ctx.stroke(blades, with: .color(.white), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        .frame(width: 17, height: 17)
    }

    private func lockVectorIcon(locked: Bool) -> some View {
        Canvas { ctx, _ in
            let body = Path(roundedRect: CGRect(x: 4, y: 8, width: 9, height: 7), cornerRadius: 2)
            ctx.stroke(body, with: .color(.white), style: StrokeStyle(lineWidth: 1.4))
            var shackle = Path()
            if locked {
                shackle.addArc(center: CGPoint(x: 8.5, y: 6.5), radius: 2.8, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                shackle.addLine(to: CGPoint(x: 11.3, y: 8))
            } else {
                shackle.addArc(center: CGPoint(x: 8.5, y: 5.8), radius: 2.8, startAngle: .degrees(180), endAngle: .degrees(-25), clockwise: false)
            }
            ctx.stroke(shackle, with: .color(.white), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        .frame(width: 17, height: 17)
    }

    private func layerVectorIcon(up: Bool) -> some View {
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 8.5, y: 3.5))
            p.addLine(to: CGPoint(x: 14.5, y: 7))
            p.addLine(to: CGPoint(x: 8.5, y: 10.5))
            p.addLine(to: CGPoint(x: 2.5, y: 7))
            p.closeSubpath()
            p.move(to: CGPoint(x: 3.5, y: 10.5))
            p.addLine(to: CGPoint(x: 8.5, y: 13.5))
            p.addLine(to: CGPoint(x: 13.5, y: 10.5))
            ctx.stroke(p, with: .color(.white.opacity(up ? 1.0 : 0.72)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 17, height: 17)
    }

    private var moreCircleOutlineVectorIcon: some View {
        Canvas { ctx, _ in
            ctx.stroke(Path(ellipseIn: CGRect(x: 2, y: 2, width: 13, height: 13)), with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.35))
            for dx in [-3.2, 0.0, 3.2] {
                ctx.fill(Path(ellipseIn: CGRect(x: 8.5 + dx - 0.9, y: 7.6, width: 1.8, height: 1.8)), with: .color(.white))
            }
        }
        .frame(width: 17, height: 17)
    }
}

/// 独立外层覆层的图片 `•••` 更多菜单与「格式」二级子菜单，彻底避免在 42pt 胶囊条内 `.offset` 越界失焦。
private struct PDFImageMoreMenuOverlay: View {
    let item: PageItem
    @Binding var showFormatSubmenu: Bool
    let submenuOnLeft: Bool
    var onConvertToInkStamp: () -> Void
    var onFlipHorizontal: () -> Void
    var onFlipVertical: () -> Void
    var onFitPage: () -> Void
    var onSendToBack: () -> Void
    var onBringToFront: () -> Void
    var onToggleTextWrap: () -> Void
    var onToggleRoundedCorners: () -> Void
    var onToggleCaption: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if showFormatSubmenu && submenuOnLeft {
                formatSubmenuCard
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))
            }
            mainMoreMenuCard
            if showFormatSubmenu && !submenuOnLeft {
                formatSubmenuCard
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .leading)))
            }
        }
    }

    private var mainMoreMenuCard: some View {
        VStack(spacing: 0) {
            moreMenuRow(title: "转换为墨印", disabled: item.isLocked, action: onConvertToInkStamp) {
                stampVectorIcon
            }
            moreMenuRow(title: "水平翻转", disabled: item.isLocked, action: onFlipHorizontal) {
                flipVectorIcon(horizontal: true)
            }
            moreMenuRow(title: "垂直翻转", disabled: item.isLocked, action: onFlipVertical) {
                flipVectorIcon(horizontal: false)
            }
            moreMenuRow(title: "适合页面", disabled: item.isLocked, action: onFitPage) {
                fitPageVectorIcon
            }
            moreMenuRow(title: "置于底层", action: onSendToBack) {
                edgeLayerVectorIcon(front: false)
            }
            moreMenuRow(title: "置于顶层", action: onBringToFront) {
                edgeLayerVectorIcon(front: true)
            }
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 0.8).padding(.horizontal, 10)
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showFormatSubmenu.toggle()
                }
            } label: {
                HStack {
                    Text("格式")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                    Spacer()
                    InkBridgeIcon(submenuOnLeft ? .chevronLeft : .chevronRight, size: 12, color: .white.opacity(0.78))
                }
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(showFormatSubmenu ? Color.white.opacity(0.15) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pdf.image.formatButton")
        }
        .frame(width: 180)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.22, green: 0.23, blue: 0.26).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
    }

    private var formatSubmenuCard: some View {
        VStack(spacing: 0) {
            moreMenuRow(
                title: item.textWrapEnabled ? "停用文本绕排" : "启用文本绕排",
                checked: item.textWrapEnabled,
                action: onToggleTextWrap
            ) {
                textWrapVectorIcon
            }
            .accessibilityIdentifier("pdf.image.format.textWrap")

            moreMenuRow(
                title: item.isRoundedCorners ? "方角" : "圆角",
                checked: item.isRoundedCorners,
                action: onToggleRoundedCorners
            ) {
                cornerStyleVectorIcon(rounded: !item.isRoundedCorners)
            }
            .accessibilityIdentifier("pdf.image.format.corners")

            moreMenuRow(
                title: item.showsCaption ? "停用说明文字" : "启用说明文字",
                checked: item.showsCaption,
                action: onToggleCaption
            ) {
                captionVectorIcon
            }
            .accessibilityIdentifier("pdf.image.format.caption")
        }
        .frame(width: 168)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.22, green: 0.23, blue: 0.26).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
    }

    private func moreMenuRow<Icon: View>(
        title: String,
        disabled: Bool = false,
        checked: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon().frame(width: 18, height: 18)
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if checked {
                    InkBridgeIcon(.check, size: 12, color: Color(red: 0.35, green: 0.65, blue: 1.0))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .opacity(disabled ? 0.38 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var stampVectorIcon: some View {
        Canvas { ctx, _ in
            let rect = Path(roundedRect: CGRect(x: 2.5, y: 2.5, width: 13, height: 13), cornerRadius: 3)
            ctx.stroke(rect, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.35))
            var wave = Path()
            wave.move(to: CGPoint(x: 5, y: 11.5))
            wave.addCurve(to: CGPoint(x: 13, y: 6.5), control1: CGPoint(x: 7, y: 5), control2: CGPoint(x: 11, y: 13))
            ctx.stroke(wave, with: .color(.white), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        .frame(width: 18, height: 18)
    }

    private func flipVectorIcon(horizontal: Bool) -> some View {
        Canvas { ctx, _ in
            var p = Path()
            if horizontal {
                p.move(to: CGPoint(x: 9, y: 2.5)); p.addLine(to: CGPoint(x: 9, y: 15.5))
                p.move(to: CGPoint(x: 7, y: 5)); p.addLine(to: CGPoint(x: 3, y: 13)); p.addLine(to: CGPoint(x: 7, y: 13)); p.closeSubpath()
                p.move(to: CGPoint(x: 11, y: 5)); p.addLine(to: CGPoint(x: 15, y: 13)); p.addLine(to: CGPoint(x: 11, y: 13)); p.closeSubpath()
            } else {
                p.move(to: CGPoint(x: 2.5, y: 9)); p.addLine(to: CGPoint(x: 15.5, y: 9))
                p.move(to: CGPoint(x: 5, y: 7)); p.addLine(to: CGPoint(x: 13, y: 3)); p.addLine(to: CGPoint(x: 13, y: 7)); p.closeSubpath()
                p.move(to: CGPoint(x: 5, y: 11)); p.addLine(to: CGPoint(x: 13, y: 15)); p.addLine(to: CGPoint(x: 13, y: 11)); p.closeSubpath()
            }
            ctx.stroke(p, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var fitPageVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            p.move(to: CGPoint(x: 3, y: 6.5)); p.addLine(to: CGPoint(x: 3, y: 3)); p.addLine(to: CGPoint(x: 6.5, y: 3))
            p.move(to: CGPoint(x: 11.5, y: 3)); p.addLine(to: CGPoint(x: 15, y: 3)); p.addLine(to: CGPoint(x: 15, y: 6.5))
            p.move(to: CGPoint(x: 15, y: 11.5)); p.addLine(to: CGPoint(x: 15, y: 15)); p.addLine(to: CGPoint(x: 11.5, y: 15))
            p.move(to: CGPoint(x: 6.5, y: 15)); p.addLine(to: CGPoint(x: 3, y: 15)); p.addLine(to: CGPoint(x: 3, y: 11.5))
            ctx.stroke(p, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
    }

    private func edgeLayerVectorIcon(front: Bool) -> some View {
        Canvas { ctx, _ in
            let r1 = Path(roundedRect: CGRect(x: 2.5, y: 2.5, width: 8.5, height: 8.5), cornerRadius: 1.8)
            let r2 = Path(roundedRect: CGRect(x: 7, y: 7, width: 8.5, height: 8.5), cornerRadius: 1.8)
            ctx.stroke(r1, with: .color(.white.opacity(front ? 0.5 : 0.95)), style: StrokeStyle(lineWidth: 1.35))
            ctx.stroke(r2, with: .color(.white.opacity(front ? 0.95 : 0.5)), style: StrokeStyle(lineWidth: 1.35))
        }
        .frame(width: 18, height: 18)
    }

    private var textWrapVectorIcon: some View {
        Canvas { ctx, _ in
            var p = Path()
            for y in [4.0, 7.5, 11.0, 14.5] {
                p.move(to: CGPoint(x: 2.5, y: y))
                p.addLine(to: CGPoint(x: y > 5 && y < 13 ? 10.5 : 15.5, y: y))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
        }
        .frame(width: 18, height: 18)
    }

    private func cornerStyleVectorIcon(rounded: Bool) -> some View {
        Canvas { ctx, _ in
            let rect = Path(roundedRect: CGRect(x: 3, y: 3, width: 12, height: 12), cornerRadius: rounded ? 4.5 : 1.0)
            ctx.stroke(rect, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.4))
        }
        .frame(width: 18, height: 18)
    }

    private var captionVectorIcon: some View {
        Canvas { ctx, _ in
            let box = Path(roundedRect: CGRect(x: 2.5, y: 3.5, width: 13, height: 11), cornerRadius: 2.2)
            ctx.stroke(box, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 1.35))
            var lines = Path()
            lines.move(to: CGPoint(x: 5, y: 10.5)); lines.addLine(to: CGPoint(x: 13, y: 10.5))
            lines.move(to: CGPoint(x: 5, y: 7.5)); lines.addLine(to: CGPoint(x: 10, y: 7.5))
            ctx.stroke(lines, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
        }
        .frame(width: 18, height: 18)
    }
}
