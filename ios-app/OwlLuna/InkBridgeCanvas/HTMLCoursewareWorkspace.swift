import InkBridgeAuthoring
import InkBridgeKit
import Observation
import PencilKit
import SwiftUI
import UIKit
import WebKit

// MARK: - 弱引用 WKScriptMessageHandler 代理（彻底避免 WKUserContentController 循环引用）

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - HTMLCoursewareWorkspaceController（供 ios-ui 绑定的核心状态与控制句柄）

/// 按钮绑定提示产生时的图层和本地修改代次。
struct SceneLayerConflict: Equatable {
    let sceneKey: String
    let mutation: Int
}

/// 交互式 HTML 课件工作台控制器，供 `ios-ui` 直接通过 `@Observable` 绑定工具栏、收藏笔条、轻捏环形盘、AI 胶囊与投屏状态。
@MainActor
@Observable
final class HTMLCoursewareWorkspaceController {

    // MARK: 课件与场景状态

    private(set) var item: HTMLCoursewareItem
    private(set) var currentSceneKey: String = HTMLCoursewareDocument.defaultSceneKey
    private(set) var currentSceneTitle: String = "默认页"
    /// 网页实际所在章节键（与用户手动选中的草稿层独立维护）。
    private(set) var lastWebSceneKey: String = HTMLCoursewareDocument.defaultSceneKey
    /// 当前是否处于用户手动选中的草稿/自定义书写层锁定状态（同章滚动不切回正文）。
    private(set) var isManualLayerLocked: Bool = false
    private(set) var knownSceneKeys: [String] = []
    private(set) var isGlobalBlackboardActive: Bool = false

    // MARK: 工具与样式状态

    // 捏住笔杆只临时覆盖当前工具。显式选笔立即结束临时状态，松手不会覆盖新选择。
    private(set) var isTemporaryEraserActive = false
    var activeTool: CanvasToolKind {
        get { isTemporaryEraserActive ? .eraser : selectedTool }
        set {
            endTemporaryEraser()
            selectedTool = newValue
        }
    }

    private var selectedTool: CanvasToolKind = .pen {
        didSet {
            guard selectedTool != oldValue else { return }
            if oldValue != .eraser {
                previousNonEraserTool = oldValue
            }
            if (oldValue == .pen || oldValue == .highlighter) && selectedTool != .pen && selectedTool != .highlighter {
                previousBrushKind = writingStyle.brushKind
            }
            previousTool = oldValue
            hostViewController?.syncToolStateFromController()
        }
    }

    private(set) var writingStyle: IBWritingStyleState {
        didSet {
            guard oldValue != writingStyle else { return }
            prefs.rememberWritingStyle(writingStyle)
            hostViewController?.syncToolStateFromController()
        }
    }

    var brush: CanvasBrushConfiguration {
        CanvasBrushConfiguration(brushKind: writingStyle.brushKind, color: writingStyle.color,
                                 lineWidth: CGFloat(writingStyle.lineWidth),
                                 isPressureSensitive: writingStyle.isPressureSensitive,
                                 dashStyle: writingStyle.dashStyle)
    }

    // 与纸张/PDF 使用同一份橡皮设置。切换工具不会改动模式、尺寸或过滤选项。
    var eraserStyle: IBEraserStyleState {
        get { IBEraserStyleState(toolbox.eraser) }
        set {
            toolbox.setEraser(newValue.eraser)
            hostViewController?.syncToolStateFromController()
        }
    }

    var tapeStyle: TapeStyle {
        get { prefs.tapeStyle }
        set {
            prefs.tapeStyle = newValue
            hostViewController?.syncToolStateFromController()
        }
    }

    var tapeWidth: CGFloat {
        get { CGFloat(prefs.tapeWidth) }
        set {
            prefs.tapeWidth = min(max(Double(newValue), 18), 72)
            hostViewController?.syncToolStateFromController()
        }
    }

    var stickyNoteStyle: StickyNotePaperStyle {
        get { prefs.stickyNoteStyle }
        set {
            prefs.stickyNoteStyle = newValue
            hostViewController?.syncToolStateFromController()
        }
    }

    /// 套索选择属性模式（自由套索选笔迹 / 方形框选含底图与笔迹，与 `InkBridgePreferencesStore` 持久化同步）。
    var lassoMode: IBLassoSelectionMode {
        get { prefs.lassoMode }
        set {
            guard prefs.lassoMode != newValue else { return }
            prefs.lassoMode = newValue
            hostViewController?.syncToolStateFromController()
        }
    }

    var laserSettings: LaserSettings {
        get { prefs.laserSettings }
        set {
            prefs.laserSettings = newValue
            hostViewController?.syncToolStateFromController()
        }
    }

    var isRulerVisible: Bool = false {
        didSet {
            if !isRulerVisible {
                isRulerAngleInputPresented = false
            }
            hostViewController?.syncRulerVisibilityFromController()
        }
    }
    private(set) var rulerAngleDegrees: Double = 0
    /// 双击直尺角度徽标时展示精确角度输入浮层。
    var isRulerAngleInputPresented: Bool = false

    // MARK: 撤销 / 网页 / 套索 / 弹窗 / 投屏状态

    private(set) var canUndo: Bool = false
    private(set) var canRedo: Bool = false
    /// 当前编辑会话是否存在尚未安全落盘的本地笔迹/批注改动（多窗口未编辑退出时保持 `false` 跳过磁盘回写）。
    private(set) var hasUnsavedChanges: Bool = false
    private var conflicts: [String: SceneLayerConflict] = [:]
    private var saveErrors: [String: String] = [:]
    private var damagedLayers: Set<String> = []
    private var editingKey: String {
        isGlobalBlackboardActive ? HTMLCoursewareDocument.globalBlackboardSceneKey : currentSceneKey
    }
    var lastConflictNotice: SceneLayerConflict? { conflicts[editingKey] }
    var lastSaveErrorNotice: String? {
        guard let message = saveErrors[editingKey] ?? saveErrors.values.first else { return nil }
        if saveErrors.count > 1 { return "有 \(saveErrors.count) 个图层未保存。\(message)" }
        return saveErrors[editingKey] == nil ? "其他图层尚未保存。\(message)" : message
    }
    var hasDamagedLayerNotice: Bool { damagedLayers.contains(editingKey) }
    /// 最近一次离线归档成功但存在缺失子资源时的资源列表（空数组表示 100% 完整归档）。
    private(set) var lastArchiveMissingSubresources: [String] = []
    private(set) var isWebLoading: Bool = false
    private(set) var canWebGoBack: Bool = false
    private(set) var canWebGoForward: Bool = false
    private(set) var webErrorMessage: String?
    private(set) var isArchivingOffline: Bool = false

    private(set) var lassoSelection: CanvasLassoSelectionSnapshot?
    /// 当前选中 HTML 贴图快照（供 `HTMLCoursewareEditorView` 展示操作栏与 `•••` 更多菜单）。
    private(set) var selectedImageSelection: HTMLCanvasImageSelectionSnapshot?
    /// 长按/轻捏临时橡皮期间若在笔尖仍着屏擦除中途松手，挂起退出标志直到抬笔才切回原工具。
    private(set) var hasPendingTemporaryEraserExit: Bool = false
    /// Apple Pencil Pro 轻捏触发的 Notability 环形快捷工具盘坐标（非 nil 时由 `ios-ui` 在该坐标居中弹出环形盘）。
    var radialPalettePoint: CGPoint?
    /// 空白处笔尖长按 0.6s 触发的上下文快捷菜单请求。
    var contextMenuRequest: CanvasContextMenuRequest?

    private(set) var projectionLayout: ProjectionLayoutResult?
    private(set) var isPresentingExternal: Bool = false

    /// 是否由底层 UIKit `NotabilityOverlayView` 绘制投屏参考框与 AI 捕获框；
    /// 默认 `false`（当由 SwiftUI `HTMLCoursewareEditorView` 承载时由单一 SwiftUI 层统一绘制，杜绝双绘重叠）。
    var rendersNativeGuideOverlays: Bool = false {
        didSet {
            hostViewController?.refreshProjectionLayout()
            hostViewController?.updateAIStateObserverLifecycle()
        }
    }

    // MARK: 共享硬件与 AI 协调器

    let store: CoursewareStore
    fileprivate let prefs: InkBridgePreferencesStore
    private let toolbox: Toolbox
    let pencilController: PencilProHardwareController
    let aiCoordinator: AIInkCaptureCoordinator

    @ObservationIgnored weak var hostViewController: HTMLCoursewareViewController?
    /// 与 CoursewareStore 注册的实际编辑器同寿命。旧工坊不能代表重新打开的工作台写回。
    @ObservationIgnored fileprivate(set) var authoringSessionID = UUID()
    @ObservationIgnored private var sourceEditorSessionID: UUID?
    var isEditingCoursewareSource: Bool {
        get { hostViewController != nil && sourceEditorSessionID == authoringSessionID }
        set { sourceEditorSessionID = newValue && hostViewController != nil ? authoringSessionID : nil }
    }
    /// 全局黑板不绑定网页章节。只把有内容的具体图层键交给工坊检查。
    var authoringMarkedSceneKeys: [String] { hostViewController?.authoringMarkedSceneKeys ?? [] }
    var authoringHasInk: Bool { hostViewController?.documentHasAnyAnnotations() ?? false }
    /// 当 HTML 课件内部触发 `requestFullscreen()` / `exitFullscreen()` 时回调通知外层 SwiftUI 编辑器切换原生全屏状态。
    @ObservationIgnored var onWebFullscreenChange: ((Bool) -> Void)?
    @ObservationIgnored private var previousTool: CanvasToolKind = .pen
    @ObservationIgnored private var previousNonEraserTool: CanvasToolKind = .pen

    init(
        item: HTMLCoursewareItem,
        store: CoursewareStore = .shared,
        pencilController: PencilProHardwareController = PencilProHardwareController(),
        aiCoordinator: AIInkCaptureCoordinator = AIInkCaptureCoordinator(),
        prefs: InkBridgePreferencesStore = .shared,
        toolbox: Toolbox = .shared
    ) {
        self.item = item
        self.store = store
        self.pencilController = pencilController
        self.aiCoordinator = aiCoordinator
        self.currentSceneKey = item.activeSceneKey
        self.isGlobalBlackboardActive = item.isGlobalBlackboardActive

        self.prefs = prefs
        self.toolbox = toolbox
        let initial = prefs.initialWritingStyle(favorites: store.favoriteToolBar)
        self.writingStyle = initial
        self.selectedTool = initial.brushKind == .highlighter ? .highlighter : .pen
    }

    // MARK: - 工具与笔刷切换 API

    func selectTool(_ tool: CanvasToolKind) {
        switch tool {
        case .pen: setBrushKind(prefs.toolbarStyle(.pen, current: writingStyle).brushKind)
        case .highlighter: setBrushKind(.highlighter)
        default: activeTool = tool
        }
    }

    func applyFavoriteSlot(_ slot: FavoriteToolSlot) {
        var bar = store.favoriteToolBar
        bar.activeSlotID = slot.id
        store.favoriteToolBar = bar
        applyWritingStyle(IBWritingStyleState(slot: slot))
    }

    func setBrushKind(_ kind: ToolBrushKind) {
        applyWritingStyle(prefs.styleWhenSwitching(from: writingStyle, to: kind))
    }

    func updateWritingStyle(_ updated: IBWritingStyleState) {
        // 笔尖网格只修改 kind，其余字段仍属于上一个笔尖，不可用它们覆盖目标笔。
        if updated.brushKind != writingStyle.brushKind {
            setBrushKind(updated.brushKind)
        } else {
            applyWritingStyle(updated)
        }
    }

    @ObservationIgnored private var previousBrushKind: ToolBrushKind?

    private func applyWritingStyle(_ style: IBWritingStyleState) {
        endTemporaryEraser()
        let oldKind = writingStyle.brushKind
        let wasWriting = activeTool == .pen || activeTool == .highlighter
        let nextTool: CanvasToolKind = style.brushKind == .highlighter ? .highlighter : .pen
        if wasWriting && oldKind != style.brushKind {
            previousBrushKind = oldKind
            previousTool = activeTool
        }
        if style == writingStyle { prefs.rememberWritingStyle(style) }
        writingStyle = style
        activeTool = nextTool
    }

    func setBrushColor(_ color: InkColor) {
        writingStyle.color = color
    }

    func setBrushColor(uiColor: UIColor) {
        writingStyle.color = InkColor(uiColor: uiColor)
    }

    func setBrushWidth(_ width: CGFloat) {
        writingStyle.lineWidth = Double(PencilStrokeWidthMetrics.clamped(width))
    }

    func setPressureSensitive(_ enabled: Bool) {
        writingStyle.isPressureSensitive = enabled
    }

    func setDashStyle(_ style: StrokeDashStyle) {
        writingStyle.dashStyle = style
    }

    func toggleEraser() {
        if isTemporaryEraserActive {
            endTemporaryEraser()
            return
        }
        if activeTool == .eraser {
            activeTool = previousNonEraserTool
        } else {
            previousNonEraserTool = activeTool
            activeTool = .eraser
        }
    }

    func switchToPreviousTool() {
        if (previousTool == .pen || previousTool == .highlighter), let kind = previousBrushKind {
            setBrushKind(kind)
        } else {
            activeTool = previousTool
        }
    }

    func beginTemporaryEraser() {
        hasPendingTemporaryEraserExit = false
        guard activeTool != .eraser else { return }
        hostViewController?.prepareForTemporaryEraser()
        isTemporaryEraserActive = true
        hostViewController?.syncToolStateFromController()
    }

    func endTemporaryEraser() {
        guard isTemporaryEraserActive else { return }
        // 若笔尖仍在屏上擦除，中途松开长按/轻捏不得断笔，保持橡皮属性直至抬笔后再切回原工具。
        if hostViewController?.isPencilActivelyTouching == true {
            hasPendingTemporaryEraserExit = true
            return
        }
        hasPendingTemporaryEraserExit = false
        hostViewController?.finishTemporaryEraserContact()
        isTemporaryEraserActive = false
        hostViewController?.syncToolStateFromController()
    }

    func completePendingTemporaryEraserExitIfNeeded() {
        guard hasPendingTemporaryEraserExit else { return }
        hasPendingTemporaryEraserExit = false
        guard isTemporaryEraserActive else { return }
        isTemporaryEraserActive = false
        hostViewController?.syncToolStateFromController()
    }

    func toggleLaserPointer() {
        if activeTool == .laser {
            activeTool = previousNonEraserTool
        } else {
            activeTool = .laser
        }
    }

    func setLaserMode(_ mode: LaserPointerMode) {
        laserSettings.mode = mode
    }

    func setLaserColor(_ preset: LaserPresetColor) {
        laserSettings.color = preset.inkColor
    }

    func setLaserColor(_ color: InkColor) {
        laserSettings.color = color
    }

    func toggleRuler() {
        isRulerVisible.toggle()
    }

    func presentSystemColorPicker(sourceRect: CGRect? = nil) {
        guard let host = hostViewController else { return }
        pencilController.presentColorPicker(
            from: host,
            sourceView: host.view,
            sourceRect: sourceRect,
            initialColor: brush.color.uiColor,
            supportsAlpha: true
        ) { [weak self] selected in
            self?.setBrushColor(uiColor: selected)
        }
    }

    // MARK: - 撤销 / 重做 / 胶带 / 套索 / 清空

    func undo() { hostViewController?.performUndo() }
    func redo() { hostViewController?.performRedo() }
    func clearCurrentLayer() { hostViewController?.clearCurrentLayer() }

    func revealAllTapes() { hostViewController?.setAllTapesRevealed(true) }
    func coverAllTapes() { hostViewController?.setAllTapesRevealed(false) }

    // MARK: - 可揭开纸质便签公共接口（供工具栏与 Skydive 协同调用）

    /// 在当前场景视口位置创建一张可揭开纸质便签并返回其 `UUID`（支持自带局部坐标手写笔迹与自动增高）。
    @discardableResult
    func createStickyNote(
        inViewportRect viewportRect: CGRect,
        title: String? = nil,
        style: StickyNotePaperStyle? = nil,
        typedText: String = "",
        author: StickyNoteAuthor = .skydive,
        initialLocalStrokes: [PKStroke] = [],
        autoExpandHeight: Bool = true
    ) -> UUID? {
        hostViewController?.createStickyNote(
            inViewportRect: viewportRect,
            title: title,
            style: style ?? stickyNoteStyle,
            typedText: typedText,
            author: author,
            initialLocalStrokes: initialLocalStrokes,
            autoExpandHeight: autoExpandHeight
        )
    }

    /// 在当前视口中心快捷贴出一张空白用户便签。
    @discardableResult
    func addStickyNoteAtViewportCenter(style: StickyNotePaperStyle? = nil, title: String? = nil) -> UUID? {
        let bounds = hostViewController?.htmlViewportBounds ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
        let sz = StickyNoteAnnotation.defaultSize
        let countOffset = CGFloat((hostViewController?.visibleStickyNotesInViewport().count ?? 0) % 5) * 22
        let rect = CGRect(
            x: max(16, min(bounds.midX - sz.width * 0.5 + countOffset, bounds.width - sz.width - 16)),
            y: max(64, min(bounds.midY - sz.height * 0.5 + countOffset, bounds.height - sz.height - 24)),
            width: sz.width,
            height: sz.height
        )
        return createStickyNote(
            inViewportRect: rect,
            title: title,
            style: style ?? stickyNoteStyle,
            typedText: "",
            author: .user,
            initialLocalStrokes: [],
            autoExpandHeight: false
        )
    }

    /// 向指定便签追加原生 `[PKStroke]`（支持 `.localBody` 或 `.viewport` 坐标自动转换，过长时自动增高便签并一步可撤销）。
    @discardableResult
    func appendStrokesToStickyNote(
        _ strokes: [PKStroke],
        stickyNoteID: UUID? = nil,
        coordinateSpace: StickyNoteStrokeCoordinateSpace = .localBody,
        autoExpandHeight: Bool = true,
        actionName: String = "AI 便签书写"
    ) -> Bool {
        hostViewController?.appendStrokesToStickyNote(
            strokes,
            stickyNoteID: stickyNoteID,
            coordinateSpace: coordinateSpace,
            autoExpandHeight: autoExpandHeight,
            actionName: actionName
        ) ?? false
    }

    /// 显式揭开（`true`）或盖回（`false`）指定便签（`id == nil` 时操作当前场景最新一张便签），返回操作后的 `isPeeled`。
    @discardableResult
    func setStickyNotePeeled(_ peeled: Bool, id stickyNoteID: UUID? = nil) -> Bool? {
        hostViewController?.setStickyNotePeeled(peeled, id: stickyNoteID)
    }

    /// 切换指定便签的揭开/盖回状态（`id == nil` 时操作最新便签），返回切换后的 `isPeeled`。
    @discardableResult
    func toggleStickyNotePeeled(id stickyNoteID: UUID? = nil) -> Bool? {
        hostViewController?.toggleStickyNotePeeled(id: stickyNoteID)
    }

    /// 批量揭开或盖回当前场景的全部便签。
    func setAllStickyNotesPeeled(_ peeled: Bool) {
        hostViewController?.setAllStickyNotesPeeled(peeled)
    }

    /// 读取当前视口内可见的便签摘要列表（供 Skydive 上下文注入与跨轮续写/揭开）。
    func visibleStickyNotesInViewport() -> [StickyNoteViewportSummary] {
        hostViewController?.visibleStickyNotesInViewport() ?? []
    }

    /// 读取指定便签快照（`id == nil` 时返回当前图层最新便签）。
    func stickyNote(id stickyNoteID: UUID? = nil) -> StickyNoteAnnotation? {
        hostViewController?.stickyNote(id: stickyNoteID)
    }

    func recolorLassoSelection(_ color: UIColor) { hostViewController?.recolorLassoSelection(color) }
    func duplicateLassoSelection() { hostViewController?.duplicateLassoSelection() }
    func deleteLassoSelection() { hostViewController?.deleteLassoSelection() }
    func clearLassoSelection() { hostViewController?.clearLassoSelection() }
    func setRulerAngleDegrees(_ degrees: Double) {
        let normalized = InteractiveRulerView.normalizedDegrees(degrees)
        if let host = hostViewController {
            host.setRulerAngleDegrees(normalized)
        } else if abs(self.rulerAngleDegrees - normalized) > 1e-6 {
            self.rulerAngleDegrees = normalized
        }
    }
    func requestRulerExactAngleInput() {
        guard isRulerVisible else { return }
        isRulerAngleInputPresented = true
    }
    func dismissRulerAngleInput() {
        isRulerAngleInputPresented = false
    }
    func sendLassoSelectionToAI() { sendLassoSelectionToAI(mode: aiCoordinator.selectedTaskMode) }
    func sendLassoSelectionToAI(mode: AITaskMode) { hostViewController?.sendLassoSelectionToAI(mode: mode) }
    @discardableResult
    func copyLassoRegionSnapshotToPasteboard() async -> UIImage? {
        await hostViewController?.copyLassoRegionSnapshotToPasteboard()
    }

    /// 截取当前套索区域的 2× 高清底图+贴图+笔迹合成图（供「连底图讲」直跳全屏 AI 答疑使用，不污染剪贴板）。
    func captureLassoCompositeImage() async -> UIImage? {
        await hostViewController?.captureLassoCompositeImage()
    }

    // MARK: - HTML 贴图编辑、剪贴板粘贴与跨滚动窗口归属接口

    @discardableResult
    func pasteFromClipboard(atContentPoint point: CGPoint? = nil) -> Bool {
        hostViewController?.pasteFromClipboard(atContentPoint: point) ?? false
    }

    func insertImage(_ image: UIImage, atContentPoint point: CGPoint? = nil) {
        hostViewController?.insertImage(image, atContentPoint: point)
    }

    func deselectImage() { hostViewController?.deselectImage() }
    func toggleSelectedImageCropping() { hostViewController?.toggleSelectedImageCropping() }
    func resetSelectedImageCrop() { hostViewController?.resetSelectedImageCrop() }
    func duplicateSelectedImage() { hostViewController?.duplicateSelectedImage() }
    func cutSelectedImage() { hostViewController?.cutSelectedImage() }
    func copySelectedImage() { hostViewController?.copySelectedImage() }
    func toggleSelectedImageLock() { hostViewController?.toggleSelectedImageLock() }
    func bringSelectedImageForward() { hostViewController?.bringSelectedImageForward() }
    func sendSelectedImageBackward() { hostViewController?.sendSelectedImageBackward() }
    func bringSelectedImageToFront() { hostViewController?.bringSelectedImageToFront() }
    func sendSelectedImageToBack() { hostViewController?.sendSelectedImageToBack() }
    func deleteSelectedImage() { hostViewController?.deleteSelectedImage() }
    func toggleSelectedImageInkStamp() { hostViewController?.toggleSelectedImageInkStamp() }
    func flipSelectedImageHorizontal() { hostViewController?.flipSelectedImageHorizontal() }
    func flipSelectedImageVertical() { hostViewController?.flipSelectedImageVertical() }
    func fitSelectedImageToPage() { hostViewController?.fitSelectedImageToPage() }
    func toggleSelectedImageTextWrap() { hostViewController?.toggleSelectedImageTextWrap() }
    func toggleSelectedImageRoundedCorners() { hostViewController?.toggleSelectedImageRoundedCorners() }
    func toggleSelectedImageCaption() { hostViewController?.toggleSelectedImageCaption() }
    func updateSelectedImageCaption(_ text: String) { hostViewController?.updateSelectedImageCaption(text) }

    /// 将当前套索选中的手写公式原子替换为透明融合的印刷公式卡片（一步撤销可恢复全部原手写笔迹）。
    @discardableResult
    func replaceLassoSelectionWithFormulaCard(_ asset: AIStandaloneAsset) -> PinnedAICard? {
        hostViewController?.replaceLassoSelectionWithFormulaCard(asset)
    }

    /// 将最近一次 AI 识别框选区域内的手写笔迹原子替换为透明融合的印刷公式卡片（一步撤销可恢复原手写笔迹）。
    @discardableResult
    func replaceLastAICaptureWithFormulaCard(
        _ asset: AIStandaloneAsset,
        from sessionResult: AIInkSessionResult
    ) -> PinnedAICard? {
        hostViewController?.replaceLastAICaptureWithFormulaCard(asset, from: sessionResult)
    }

    // MARK: - 章节切换、全局悬浮黑板与网页控制

    func toggleGlobalBlackboard() {
        hostViewController?.toggleGlobalBlackboard()
    }

    func switchScene(to sceneKey: String) {
        hostViewController?.switchScene(to: sceneKey)
    }

    /// 供单笔记多历史对话点击轮次锚点后自动切回当时提问的章节或全局黑板层。
    func navigateToSceneAnchor(_ anchor: NoteAIConversationAnchor) {
        guard let rawKey = anchor.sceneKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawKey.isEmpty else { return }
        if rawKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            if !isGlobalBlackboardActive {
                toggleGlobalBlackboard()
            }
            return
        }
        if isGlobalBlackboardActive {
            toggleGlobalBlackboard()
        }
        hostViewController?.navigateToSceneAnchor(sceneKey: rawKey)
    }

    /// 显式解除手动草稿层锁定并切回网页当前所在章节。
    func unlockManualLayerAndFollowWebScene() {
        hostViewController?.unlockManualLayerAndFollowWebScene()
    }

    func forceSyncWebBridge() {
        hostViewController?.forceSyncWebBridge()
    }

    func reloadWeb() { hostViewController?.reloadWeb() }
    func webGoBack() { hostViewController?.webGoBack() }
    func webGoForward() { hostViewController?.webGoForward() }

    /// 工坊覆盖在原工作台上。这里只读网页位置，不切换图层、不重载网页。
    func prepareForAuthoring() async throws -> Int? {
        func failure(_ message: String) -> NSError {
            NSError(domain: "InkBridge.Authoring", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard item.kind == .htmlBundle, !isArchivingOffline, !store.isCatalogSaveSuspended,
              store.item(id: item.id) != nil else {
            throw failure("请先将课件完整保存到本地，再打开工坊。")
        }
        guard let host = hostViewController, host.isViewLoaded, !isWebLoading else {
            throw failure("课件尚未加载完成，请稍后再试。")
        }
        let entryNotice = "工坊目前只能编辑课件的入口文件。请先返回课件首页，再打开工坊。"
        guard host.showingLocalEntry else { throw failure(entryNotice) }
        host.view.endEditing(true)
        guard host.flushEdits(), conflicts.isEmpty else {
            throw failure(lastSaveErrorNotice ?? "请先完成书写并处理笔记保存冲突，再打开工坊。")
        }
        let page = await host.captureAuthoringPosition()
        try Task.checkCancellation()
        guard host.showingLocalEntry else { throw failure(entryNotice) }
        guard host === hostViewController, !isWebLoading, host.flushEdits(), conflicts.isEmpty else {
            throw failure(lastSaveErrorNotice ?? "课件或笔记已变动，请稍后重新打开工坊。")
        }
        return page
    }

    /// 仅在同一条目的新版 HTML 已安全落盘后调用。保留当前编辑器、图层及撤销栈。
    func reloadAuthoredCourse(_ item: HTMLCoursewareItem, page: Int?) {
        guard item.id == self.item.id, item.kind == .htmlBundle else { return }
        self.item = item
        hostViewController?.reloadAuthoredCourse(page: page)
    }

    /// 当外层墨页编辑器切换全屏态时，同步更新原生系统手势边缘保护、Home 条自动隐藏与 HTML 网页内部全屏按钮状态。
    func syncFullscreenPresentation(_ isFullscreen: Bool) {
        hostViewController?.setNativeFullscreenState(isFullscreen)
    }

    /// 一键将当前局域网实时课件离线归档至本地沙盒（保留全部批注），并无缝切到本地文件加载。
    /// 若存在缺失子资源，同步写入 `lastArchiveMissingSubresources` 供界面展示部分成功提示。
    @discardableResult
    func archiveCurrentLiveCourseware() async throws -> HTMLCoursewareItem {
        isArchivingOffline = true
        defer { isArchivingOffline = false }
        let archived = try await store.archiveLiveCourseware(id: item.id)
        item = archived
        lastArchiveMissingSubresources = store.lastArchiveMissingSubresources
        hostViewController?.reloadAfterOfflineArchive(archived)
        return archived
    }

    // MARK: - 轻捏环形盘与空白处长按菜单动作

    func dismissRadialPalette() {
        radialPalettePoint = nil
    }

    func dismissContextMenu() {
        contextMenuRequest = nil
    }

    func performQuickContextAction(_ action: CanvasQuickContextAction) {
        let req = contextMenuRequest
        contextMenuRequest = nil
        switch action {
        case .paste:
            _ = hostViewController?.pasteFromClipboard(atContentPoint: req?.contentPoint)
        case .pickColor:
            let rect = req.map { CGRect(x: $0.screenPoint.x - 1, y: $0.screenPoint.y - 1, width: 2, height: 2) }
            presentSystemColorPicker(sourceRect: rect)
        case .newTextBox:
            if let req {
                hostViewController?.createTextBox(atContentPoint: req.contentPoint)
            }
        case .newTape:
            if let req {
                hostViewController?.createDefaultTape(atContentPoint: req.contentPoint)
            }
        case .newStickyNote:
            if let req {
                hostViewController?.createDefaultStickyNote(atContentPoint: req.contentPoint)
            }
        case .clearCurrentLayer:
            clearCurrentLayer()
        }
    }

    // MARK: - 固定 AI 卡片与外接投屏

    @discardableResult
    func pinAIResultToCanvas(_ sessionResult: AIInkSessionResult) -> PinnedAICard {
        let card = aiCoordinator.pinToCanvas(sessionResult)
        return card
    }

    /// 将 AI 独立生成的函数图像 / SVG 图示 / 表格以轻量纯净浮层单独放置到当前课件页面。
    @discardableResult
    func pinStandaloneAIAsset(
        _ asset: AIStandaloneAsset,
        from sessionResult: AIInkSessionResult
    ) -> PinnedAICard {
        aiCoordinator.pinStandaloneAssetToCanvas(asset, from: sessionResult)
    }

    func removePinnedAICard(id: UUID) {
        hostViewController?.removePinnedAICard(id: id)
    }

    func bringPinnedAICardToFront(id: UUID) {
        hostViewController?.bringPinnedAICardToFront(id: id)
    }

    func startExternalPresentation() {
        hostViewController?.startExternalPresentation()
    }

    func stopExternalPresentation() {
        if let hostViewController { ExternalDisplay.shared.pauseAutomaticStart(for: hostViewController) }
        hostViewController?.stopExternalPresentation()
    }

    func setProjectionAlignmentMode(_ mode: ProjectionAlignmentMode) {
        ExternalDisplay.shared.alignmentMode = mode
        hostViewController?.refreshProjectionLayout()
    }

    /// 将当前画布与投屏等比对齐框 1:1 贴合并返回最新布局结果。
    @discardableResult
    func fitToProjectionGuide() -> ProjectionLayoutResult? {
        hostViewController?.fitToProjectionGuide()
    }

    func dismissConflictNotice(_ notice: SceneLayerConflict) {
        if conflicts[notice.sceneKey] == notice { conflicts[notice.sceneKey] = nil }
    }

    /// 写入失败后主动重试持久化当前（及其他尚未落盘的）脏图层。
    func retrySaveActiveLayer() {
        hostViewController?.retrySaveActiveLayer()
    }

    func saveBeforeLeaving() -> Bool {
        hostViewController?.flushEdits() ?? !hasUnsavedChanges
    }

    /// 供导出器原子读取最新落盘后的 WebView、完整多章节文档与当前活动画布笔迹（不丢未防抖的新落墨）。
    func captureExportContext() -> (
        webView: WKWebView?,
        document: HTMLCoursewareDocument,
        activeDrawing: PKDrawing,
        activeSceneKey: String,
        scrollLayout: CoursewareScrollLayout
    )? {
        hostViewController?.captureExportContext()
    }

    func reloadActiveLayerFromDisk(_ notice: SceneLayerConflict) {
        guard notice == lastConflictNotice else { return }
        hostViewController?.reloadActiveLayerFromDisk(notice)
    }

    fileprivate func conflict(for sceneKey: String) -> SceneLayerConflict? { conflicts[sceneKey] }
    fileprivate func setConflictNotice(_ notice: SceneLayerConflict) {
        conflicts[notice.sceneKey] = notice
    }
    fileprivate func setSaveErrorNotice(_ message: String?, for sceneKey: String) {
        if message != saveErrors[sceneKey] { saveErrors[sceneKey] = message }
    }
    fileprivate func setDamageNotice(_ damaged: Bool, for sceneKey: String) {
        if damaged { damagedLayers.insert(sceneKey) } else { damagedLayers.remove(sceneKey) }
    }

    /// 供宿主 ViewController 回写内部状态（全部字段严格值去重，避免书写单笔触发整棵 SwiftUI 视图树重算）。
    fileprivate func syncObservedState(
        sceneKey: String,
        sceneTitle: String,
        lastWebSceneKey: String,
        isManualLayerLocked: Bool,
        knownScenes: [String],
        isGlobalBlackboard: Bool,
        canUndo: Bool,
        canRedo: Bool,
        hasUnsavedChanges: Bool,
        isWebLoading: Bool,
        canGoBack: Bool,
        canGoForward: Bool,
        webError: String?,
        lasso: CanvasLassoSelectionSnapshot?,
        selectedImage: HTMLCanvasImageSelectionSnapshot?,
        projection: ProjectionLayoutResult?,
        isPresenting: Bool,
        rulerAngle: Double
    ) {
        if self.currentSceneKey != sceneKey { self.currentSceneKey = sceneKey }
        if self.currentSceneTitle != sceneTitle { self.currentSceneTitle = sceneTitle }
        if self.lastWebSceneKey != lastWebSceneKey { self.lastWebSceneKey = lastWebSceneKey }
        if self.isManualLayerLocked != isManualLayerLocked { self.isManualLayerLocked = isManualLayerLocked }
        if self.knownSceneKeys != knownScenes { self.knownSceneKeys = knownScenes }
        if self.isGlobalBlackboardActive != isGlobalBlackboard { self.isGlobalBlackboardActive = isGlobalBlackboard }
        if self.canUndo != canUndo { self.canUndo = canUndo }
        if self.canRedo != canRedo { self.canRedo = canRedo }
        if self.hasUnsavedChanges != hasUnsavedChanges { self.hasUnsavedChanges = hasUnsavedChanges }
        if self.isWebLoading != isWebLoading { self.isWebLoading = isWebLoading }
        if self.canWebGoBack != canGoBack { self.canWebGoBack = canGoBack }
        if self.canWebGoForward != canGoForward { self.canWebGoForward = canGoForward }
        if self.webErrorMessage != webError { self.webErrorMessage = webError }
        if self.lassoSelection != lasso { self.lassoSelection = lasso }
        if self.selectedImageSelection != selectedImage { self.selectedImageSelection = selectedImage }
        if self.projectionLayout != projection { self.projectionLayout = projection }
        if self.isPresentingExternal != isPresenting { self.isPresentingExternal = isPresenting }
        if abs(self.rulerAngleDegrees - rulerAngle) > 1e-6 { self.rulerAngleDegrees = rulerAngle }
    }

    // MARK: - Skydive 页面可见 DOM 语义锚点与视口几何签名只读访问

    /// 最近一次扫描缓存的当前视口可见 HTML 语义锚点清单（`L1..L32`，精确对齐当前缩放/滚动后的视口坐标）。
    var currentPageLandmarks: [RealtimePageLandmark] {
        hostViewController?.htmlPageLandmarks ?? []
    }

    /// 当前缓存的 DOM 语义锚点是否为空或已因切页/滚动/多栏分栏滚动/双指缩放而陈旧。
    var arePageLandmarksStale: Bool {
        hostViewController?.areHTMLPageLandmarksStale ?? true
    }

    /// 0ms 同步读取当前视口滚动与缩放几何签名（用于检测同章节内用户滚动/多栏滚动/双指缩放并即时失效 6s 旧截图缓存）。
    var viewportGeometrySignature: String? {
        hostViewController?.htmlViewportGeometrySignature
    }

    /// 按需刷新当前 HTML 可见交互控件、占用框与语义锚点缓存。
    @discardableResult
    func refreshInteractiveContextForLiveVoice() async -> String? {
        await hostViewController?.captureFastHTMLInteractiveContext()
    }
}

/// 课件的页标识不一定是连续数字。例如第 10 页可能没有编号 10。
/// 与 InkHTMLBridge 的活动页规则一致，传给工坊的是从 1 开始的显示序号。
private enum WorkshopPageScript {
    static let deck = #"""
    const idOf = s => (s.dataset.slideIndex || s.dataset.slide || '').trim();
    const active = [...document.querySelectorAll('.slide.is-active, .slide.active')].find(s =>
        idOf(s) && s.parentElement?.matches('main,[role="main"],.deck,.deck-viewport,.slides,.slides-container') &&
        !s.closest('nav,aside,[role="navigation"],.sidebar,.toc,.menu') &&
        s.getClientRects().length && getComputedStyle(s).visibility !== 'hidden');
    const slides = active ? [...active.parentElement.querySelectorAll(':scope > .slide')] : [];
    """#

    // 在独立内容世界只读 DOM，避免执行课件自定义函数。没有明确分页时不猜页码。
    static let capture = deck + #"""
    const position = { x: window.scrollX, y: window.scrollY };
    if (active && idOf(active).length <= 1024) {
        position.page = slides.indexOf(active) + 1;
        position.id = idOf(active);
        position.step = Math.max(0, Math.min(128, parseInt(active.dataset.currentStep) || 0));
        position.blanks = [...active.querySelectorAll('.kp-blank')].slice(0, 128)
            .flatMap((b,i) => b.dataset.manualRevealed === '1' ? [i] : []);
        const scale = Number(document.documentElement.style.getPropertyValue('--font-scale'));
        if (scale >= 0.5 && scale <= 2) position.scale = scale;
    }
    return position;
    """#

    // 仅调用课件自身提供的翻页、逐步显示接口，让内部页码、目录和下一页操作同步。
    static let restore = deck + #"""
    let restored = true;
    if (position.page) {
        const matches = position.id ? slides.filter(s => idOf(s) === position.id) : [];
        const target = position.id ? (matches.length === 1 ? matches[0] : null) : slides[position.page - 1];
        const api = window.DeckAPI || window.__DECK__;
        const go = api?.goTo || api?.go;
        const advance = api?.nextStep || api?.step;
        if (target && api && typeof go === 'function') {
            if (position.scale && typeof api.setFontScale === 'function') api.setFontScale(position.scale);
            const blanks = target.querySelectorAll('.kp-blank');
            for (const i of position.blanks || []) if (blanks[i]) blanks[i].dataset.manualRevealed = '1';
            go.call(api, slides.indexOf(target));
            const count = Number(target.dataset.steps || target.dataset.totalSteps || 0);
            if (typeof advance === 'function' && Number.isInteger(count)) {
                for (let i = Number(target.dataset.currentStep || 0); i < Math.min(count, position.step, 128); i++) {
                    if (i < 0 || !target.matches('.is-active,.active')) break;
                    advance.call(api);
                }
            }
        }
        restored = !!target?.matches('.is-active,.active');
    }
    if (restored) {
        if (Number.isFinite(position.y)) window.scrollTo({left: position.x, top: position.y, behavior: 'instant'});
        for (const r of position.regions || []) {
            const pane = window.__inkBridgeResolveScrollRegion?.(r.id) ||
                (r.id.startsWith('id:') ? document.getElementById(r.id.slice(3)) : null);
            pane?.scrollTo({left: r.x, top: r.y, behavior: 'instant'});
        }
    }
    return { restored, state: { ...window.__inkBridgeGetState(), type: 'ready', timestampMs: Date.now() } };
    """#
}

/// 纯函数几何快照：捕获 `WKWebView.scrollView` 与 `viewForZooming`（`WKContentView`）的实时模型/呈现层几何，
/// 统一求解双指缩小（`< 1x`）、居中偏移、弹性回弹（`isZoomBouncing`）与动画缩放/滚动下的精确坐标变换。
struct NativeWebLayerSnapshot: Equatable {
    var modelZoomScale: CGFloat
    var modelContentOffset: CGPoint
    var scrollBoundsOrigin: CGPoint
    var scrollFrameOrigin: CGPoint
    var webFrameOrigin: CGPoint
    var webFitTransform: CGAffineTransform
    var hasZoomView: Bool
    var modelZoomLayerScale: CGFloat
    var activeZoomLayerScale: CGFloat
    var activeZoomLayerPosition: CGPoint
    var activeZoomLayerAnchorPoint: CGPoint
    var activeZoomLayerBounds: CGRect
    var activeZoomLayerTransform: CGAffineTransform
    var isUsingPresentationLayer: Bool
}

enum HTMLCoursewareNativeZoomResolver {
    private static let geometryAnimationKeyPathPrefixes = ["bounds", "position", "transform", "anchorPoint"]
    private static let nonGeometryAnimationKeyPrefixes = [
        "backgroundColor", "opacity", "border", "shadow", "cornerRadius", "contents", "filters"
    ]

    /// 判断 CoreAnimation 动画是否作用于几何属性（`bounds` / `position` / `transform` / `anchorPoint`），
    /// 过滤 `backgroundColor`、`opacity` 等非几何动画，防止非几何动画误触发 presentation 层滞后或空转刷新链。
    static func isGeometryAnimation(_ animation: CAAnimation?, key: String) -> Bool {
        if let group = animation as? CAAnimationGroup {
            guard let children = group.animations, !children.isEmpty else { return true }
            return children.contains { isGeometryAnimation($0, key: key) }
        }
        if let prop = animation as? CAPropertyAnimation, let path = prop.keyPath, !path.isEmpty {
            return geometryAnimationKeyPathPrefixes.contains { path.hasPrefix($0) }
        }
        if geometryAnimationKeyPathPrefixes.contains(where: { key.hasPrefix($0) }) {
            return true
        }
        if nonGeometryAnimationKeyPrefixes.contains(where: { key.hasPrefix($0) }) {
            return false
        }
        return true
    }

    @MainActor
    static func hasGeometryAnimation(on layer: CALayer) -> Bool {
        guard let keys = layer.animationKeys(), !keys.isEmpty else { return false }
        return keys.contains { key in
            isGeometryAnimation(layer.animation(forKey: key), key: key)
        }
    }

    /// 零私有 API 解析 `WKWebView.scrollView` 实际被缩放的内容子视图（`WKContentView`）。
    ///
    /// 注意：WebKit 的 `WKScrollView` 重写了 `-delegate` 返回 `_externalDelegate`（默认 `nil`），
    /// 而把内部代理 `WKWebView` 存在 `_internalDelegate`，因此直接读 `scrollView.delegate?.viewForZooming?(in:)`
    /// 在真机上恒为 `nil`！本方法按：外部代理 -> `WKWebView` 自身遵守的 `UIScrollViewDelegate` -> 弱引用缓存
    /// -> 公开子视图结构兜底（排除滚动条与无缩放浮层）依次解析，确保真机与测试 100% 命中真实缩放目标视图。
    @MainActor
    static func resolveZoomView(
        in scrollView: UIScrollView,
        webView: WKWebView?,
        cachedZoomView: UIView? = nil
    ) -> UIView? {
        if let delegateZoom = scrollView.delegate?.viewForZooming?(in: scrollView),
           delegateZoom.superview === scrollView {
            return delegateZoom
        }
        if let webDelegate = webView as? UIScrollViewDelegate,
           let webZoom = webDelegate.viewForZooming?(in: scrollView),
           webZoom.superview === scrollView {
            return webZoom
        }
        if let cachedZoomView, cachedZoomView.superview === scrollView {
            return cachedZoomView
        }

        let candidates = scrollView.subviews.filter { view in
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view is UIImageView { return false }
            let size = view.bounds.size
            return size.width > 24 && size.height > 24
        }
        guard !candidates.isEmpty else { return nil }

        if let animating = candidates.first(where: { hasGeometryAnimation(on: $0.layer) }) {
            return animating
        }
        let zoomScale = scrollView.zoomScale
        if abs(zoomScale - 1.0) > 0.001,
           let scaled = candidates.first(where: {
               let t = $0.layer.affineTransform()
               return abs(hypot(t.a, t.b) - zoomScale) < 0.02
           }) {
            return scaled
        }
        if let anchoredContent = candidates.first(where: {
            $0.layer.anchorPoint == .zero && $0.isUserInteractionEnabled
        }) {
            return anchoredContent
        }
        if let interactive = candidates.first(where: { $0.isUserInteractionEnabled }) {
            return interactive
        }
        return candidates.max {
            ($0.bounds.width * $0.bounds.height) < ($1.bounds.width * $1.bounds.height)
        }
    }

    /// 原子捕获 `scrollView` 与 `zoomView` 的一致几何快照：
    /// - 手指实时捏合（含 `< 1x` 橡皮筋过程、无几何 CoreAnimation）期间直接读取模型层，避免 1 帧 presentation 滞后；
    /// - 弹性回弹（松手 `CASpringAnimation`）与动画缩放/滚动期间，原子同步读取 `scrollView.layer.presentation()` 与
    ///   `zoomView.layer.presentation()`，严禁混用呈现层偏移与模型层缩放倍率。
    @MainActor
    static func captureSnapshot(
        scrollView: UIScrollView,
        webView: WKWebView?,
        cachedZoomView: UIView? = nil
    ) -> (snapshot: NativeWebLayerSnapshot, resolvedZoomView: UIView?) {
        let directZoomView = resolveZoomView(
            in: scrollView,
            webView: webView,
            cachedZoomView: cachedZoomView
        )
        let scrollHasGeometryAnim = hasGeometryAnimation(on: scrollView.layer)
        let zoomHasGeometryAnim = directZoomView.map { hasGeometryAnimation(on: $0.layer) } ?? false
        let wantsPresentation = scrollHasGeometryAnim || zoomHasGeometryAnim

        let modelZoomLayer = directZoomView?.layer
        let scrollPresentation = wantsPresentation ? scrollView.layer.presentation() : nil
        let zoomPresentation = wantsPresentation ? modelZoomLayer?.presentation() : nil
        let usePresentation = wantsPresentation
            && scrollPresentation != nil
            && (modelZoomLayer == nil || zoomPresentation != nil)

        let activeScrollLayer = usePresentation ? scrollPresentation! : scrollView.layer
        let activeZoomLayer = usePresentation ? zoomPresentation : modelZoomLayer

        let modelZoomAffine = modelZoomLayer?.affineTransform() ?? .identity
        let activeZoomAffine = activeZoomLayer?.affineTransform() ?? .identity
        let snapshot = NativeWebLayerSnapshot(
            modelZoomScale: scrollView.zoomScale,
            modelContentOffset: scrollView.contentOffset,
            scrollBoundsOrigin: activeScrollLayer.bounds.origin,
            scrollFrameOrigin: scrollView.frame.origin,
            webFrameOrigin: webView?.frame.origin ?? .zero,
            webFitTransform: webView?.transform ?? .identity,
            hasZoomView: activeZoomLayer != nil,
            modelZoomLayerScale: hypot(modelZoomAffine.a, modelZoomAffine.b),
            activeZoomLayerScale: hypot(activeZoomAffine.a, activeZoomAffine.b),
            activeZoomLayerPosition: activeZoomLayer?.position ?? .zero,
            activeZoomLayerAnchorPoint: activeZoomLayer?.anchorPoint ?? .zero,
            activeZoomLayerBounds: activeZoomLayer?.bounds ?? .zero,
            activeZoomLayerTransform: activeZoomAffine,
            isUsingPresentationLayer: usePresentation
        )
        return (snapshot, directZoomView)
    }

    static func resolve(snapshot: NativeWebLayerSnapshot) -> (nativeZoomScale: CGFloat, nativeContentOffset: CGPoint) {
        let fitScaleX = max(abs(snapshot.webFitTransform.a), 1e-4)
        let fitScaleY = max(abs(snapshot.webFitTransform.d), 1e-4)

        let visualZoom: CGFloat
        let zoomOriginInScroll: CGPoint
        if snapshot.hasZoomView
            && snapshot.activeZoomLayerBounds.width > 0
            && snapshot.activeZoomLayerBounds.height > 0 {
            if snapshot.isUsingPresentationLayer
                && snapshot.modelZoomLayerScale > 1e-4
                && snapshot.activeZoomLayerScale > 1e-4 {
                visualZoom = max(
                    snapshot.modelZoomScale * (snapshot.activeZoomLayerScale / snapshot.modelZoomLayerScale),
                    0.05
                )
            } else {
                visualZoom = max(snapshot.modelZoomScale, 0.05)
            }
            let localOrigin = CGPoint(
                x: -snapshot.activeZoomLayerBounds.minX - snapshot.activeZoomLayerAnchorPoint.x * snapshot.activeZoomLayerBounds.width,
                y: -snapshot.activeZoomLayerBounds.minY - snapshot.activeZoomLayerAnchorPoint.y * snapshot.activeZoomLayerBounds.height
            )
            let transformedOrigin = localOrigin.applying(snapshot.activeZoomLayerTransform)
            zoomOriginInScroll = CGPoint(
                x: snapshot.activeZoomLayerPosition.x + transformedOrigin.x,
                y: snapshot.activeZoomLayerPosition.y + transformedOrigin.y
            )
        } else {
            visualZoom = max(snapshot.modelZoomScale, 0.05)
            zoomOriginInScroll = .zero
        }

        let scrollOrigin = snapshot.isUsingPresentationLayer
            ? snapshot.scrollBoundsOrigin
            : snapshot.modelContentOffset
        let effectiveOffsetInWeb = CGPoint(
            x: scrollOrigin.x - zoomOriginInScroll.x - snapshot.scrollFrameOrigin.x,
            y: scrollOrigin.y - zoomOriginInScroll.y - snapshot.scrollFrameOrigin.y
        )
        let nativeContentOffset = CGPoint(
            x: effectiveOffsetInWeb.x * fitScaleX - snapshot.webFrameOrigin.x,
            y: effectiveOffsetInWeb.y * fitScaleY - snapshot.webFrameOrigin.y
        )
        return (visualZoom * fitScaleX, nativeContentOffset)
    }
}

// MARK: - HTMLCoursewareViewController（三层 UIKit 原生宿主）

/// 墨页（InkBridge）交互式 HTML 课件 3 层原生 UIKit 宿主：
/// - Layer 0：`WKWebView`（自动注入 `InkHTMLBridgeScript.source`、注册 `inkBridge` 通道、本地授权目录读取）
/// - Layer 0.5：`PinnedAICardLayerView`（固定 AI 公式/函数图卡片层，位于笔迹层之下以支持在卡片上方用 Apple Pencil 圈画批注）
/// - Layer 1：`UnifiedInkCanvasView`（单引擎同源 Retina 离屏矢量渲染层，保留 100% `PKDrawing` 数据格式兼容，`isUserInteractionEnabled = false`）
/// - Layer 2：`NotabilityOverlayView`（精准穿透 `hitTest`，120Hz 预测预览、吸附、擦除、套索、胶带、激光、直尺、悬停）
/// - 容器手势：`PencilCaptureGestureRecognizer` + `SmartPalmRejectionRecognizer` + `PencilProHardwareController`
/// 透明空白区 100% 穿透给底层 `WKWebView` 的笔迹下方复合容器，仅在命中明确需要交互的子视图（如固定 AI 卡片）时拦截。
private final class PassthroughOverlayContainerView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for subview in subviews.reversed() where !subview.isHidden && subview.isUserInteractionEnabled && subview.alpha > 0.01 {
            let local = convert(point, to: subview)
            if let hit = subview.hitTest(local, with: event) {
                return hit
            }
        }
        return nil
    }
}

final class HTMLCoursewareViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate, ExternalDisplayOwner {

    let controller: HTMLCoursewareWorkspaceController

    // MARK: 视图层级

    private let workspaceContainerView = UIView()
    private var webView: WKWebView!
    private var pencilFrames: [String: WKFrameInfo] = [:]
    private var allowsWebPencil = false

    /// 网页可在 pointerdown 里立即拖动图形，等 UIKit 取消触摸已经晚了。
    /// 在课件的脚本执行前分流笔尖。只判断本次变化的触点，不吞掉另一只手的手势。
    static let pencilRoutingScript = """
    (() => {
        window.__inkAllowWebPencil = false;
        function route(e) {
            if (window.__inkAllowWebPencil) return;
            const changed = e.changedTouches;
            const stylus = changed && changed.length > 0 &&
                Array.from(changed).every(t => t.touchType === 'stylus');
            if (e.pointerType !== 'pen' && !stylus) return;
            if (e.cancelable) e.preventDefault();
            e.stopImmediatePropagation();
        }
        for (const type of ['pointerdown', 'pointermove', 'pointerrawupdate', 'pointerup', 'pointercancel',
                            'pointerenter', 'pointerleave', 'pointerover', 'pointerout', 'click', 'contextmenu',
                            'touchstart', 'touchmove', 'touchend', 'touchcancel']) {
            window.addEventListener(type, route, {capture: true, passive: false});
        }
        const bridge = window.webkit?.messageHandlers?.inkPencilFrame;
        if (!bridge) return;
        const id = Math.random().toString(36).slice(2);
        const register = () => bridge.postMessage({id, active: true});
        register();
        window.addEventListener('pagehide', () => bridge.postMessage({id, active: false}));
        window.addEventListener('pageshow', e => { if (e.persisted) register(); });
    })();
    """
    private let underInkOverlayContainerView = PassthroughOverlayContainerView()
    private let pinnedCardLayerView = PinnedAICardLayerView()
    private let imageLayerView = HTMLCanvasImageLayerView()
    private let canvasClipContainerView = UIView()
    private let inkCanvasView = UnifiedInkCanvasView()
    private let overlayView = NotabilityOverlayView()

    // MARK: 手势与硬件识别器

    private let pencilCaptureRecognizer = PencilCaptureGestureRecognizer()
    private lazy var shapeHold = UILongPressGestureRecognizer(target: self, action: #selector(heldExistingShape))
    private let palmRejectionRecognizer = SmartPalmRejectionRecognizer()
    private lazy var blankAreaFingerLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleBlankAreaFingerLongPress(_:)))
    private lazy var imageSelectTapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleCanvasImageTap(_:)))

    private struct ActiveImageTransformSession {
        let imageID: UUID
        let initialItem: HTMLCanvasImageItem
        let initialDisplayedRect: CGRect
        let initialItemAnchor: HTMLScrollAnchor?
        let initialDrawing: PKDrawing
        let initialStrokeAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot
        let boundStrokeIndices: [Int]
    }

    private var currentCanvasImages: [HTMLCanvasImageItem] = []
    private var canvasImageCache: [String: UIImage] = [:]
    private var selectedImageID: UUID?
    private var isCroppingSelectedImage: Bool = false
    private var activeImageTransform: ActiveImageTransformSession?
    private var pendingRegionsDuringPencilContact: [HTMLBridgeScrollRegion]?
    fileprivate var isPencilActivelyTouching: Bool {
        pencilCaptureRecognizer.isPencilTouching || overlayView.isPencilTouchingScreen
    }

    // MARK: 核心引擎、多窗口脏状态与撤销栈

    private let editorSessionID = UUID()
    private var anchorEngine: InkAnchorEngine
    private var currentSceneTitle: String = "默认页"
    private var currentContentDrawing: PKDrawing = PKDrawing()
    private var scrollLayout = CoursewareScrollLayout()
    private var projectedDrawing: PKDrawing { scrollLayout.projected(currentContentDrawing) }
    /// 视口重绘和外屏合成沿用当前交互预览，保存与撤销只使用已提交的笔迹。
    private var displayedDrawing: PKDrawing {
        displayedDrawing(in: scrollLayout)
    }

    private func displayedDrawing(in layout: CoursewareScrollLayout) -> PKDrawing {
        overlayView.shapeControls.preview ?? overlayView.eraserPreview ?? overlayView.lassoPreview
            ?? layout.projected(currentContentDrawing)
    }

    private var activeRegions: [HTMLBridgeScrollRegion] {
        guard !anchorEngine.document.isGlobalBlackboardActive else { return [] }
        if anchorEngine.isManualLayerLocked && anchorEngine.document.activeSceneKey != anchorEngine.lastWebSceneKey { return [] }
        return anchorEngine.viewportState.scrollRegions
    }

    private func syncScrollLayout() {
        overlayView.scrollLayout = scrollLayout
        inkCanvasView.scrollLayout = scrollLayout
        pinnedCardLayerView.scrollLayout = scrollLayout
    }

    private func persistScrollAnchors() {
        guard scrollLayout.hasAnchors || !anchorEngine.currentEditingLayer.scrollAnchors.isEmpty else { return }
        anchorEngine.updateScrollAnchors(
            scrollLayout.saved(
                drawing: currentContentDrawing,
                layer: anchorEngine.currentEditingLayer,
                extraItemIDs: currentCanvasImages.map(\.id)
            )
        )
    }
    private let canvasUndoManager = UndoManager()
    private var dirtySceneKeys: Set<String> = []
    /// 标记 `currentContentDrawing` 尚未序列化回 `anchorEngine`（350ms 防抖合批，消除连续写字时的同步序列化卡顿）。
    private var isDrawingDataDirty: Bool = false
    private var loadedSceneRevisions: [String: Int] = [:]
    private var localMutationCounters: [String: Int] = [:]
    private var lastWebError: String?
    private var authoringPosition: [String: Any] = [:]
    private var authoringFragment: String?
    private var authoringNavigation: WKNavigation?
    private var authoringCover: UIView?
    private var authoringTimeout: Task<Void, Never>?
    private var isPresentingExternal = false
    private var isLeavingWorkspace = false
    private var userStoppedExternalPresentation = false
    private var isNativeFullscreenActive = false
    private var isViewCurrentlyVisible = false
    private var backgroundDrawingPersistTask: Task<Void, Never>?

    /// HTML 投屏分层增量缓存：分离「干净底页（WebView + 固定 AI 卡）」与「透明矢量笔迹层」，
    /// 彻底避免每 120ms 主线程全量重绘 $N$ 条笔迹与书写期反复 `WKWebView.takeSnapshot`。
    private struct CachedExternalWebBackdrop {
        let key: String
        let image: UIImage
        let transform: CGAffineTransform
        let regions: [HTMLBridgeScrollRegion]
        let cropRect: CGRect
        let scale: CGFloat
        let capturedAt: CFTimeInterval
    }

    private struct CachedExternalInkLayer {
        let key: String
        let image: UIImage
        let strokeCount: Int
        let prefixFingerprint: UInt64
        let lastStrokeStamp: Date?
    }

    private var cachedExternalWebBackdrop: CachedExternalWebBackdrop?
    private var cachedExternalInkLayer: CachedExternalInkLayer?
    private var externalMirrorNeedsWebCapture = true
    private var externalMirrorNeedsComposite = true
    private var externalMirrorInkNeedsFullRedraw = true
    private var externalMirrorLastCompositeAt: CFTimeInterval = 0
    private var externalMirrorLastWebCaptureAt: CFTimeInterval = 0
    private var externalMirrorLastWritingActivityAt: CFTimeInterval = 0

    // 测试与性能压测只读观测指标
    private(set) var externalWebSnapshotCountForTesting: Int = 0
    private(set) var externalIncrementalInkCompositeCountForTesting: Int = 0
    private(set) var externalFullInkCompositeCountForTesting: Int = 0
    private var hasPlacedRulerOnce = false
    private var latestOccupiedHTMLViewportRects: [CGRect] = []
    private var latestPreferredHTMLBlankViewportZones: [CGRect] = []
    private var latestHTMLPageLandmarks: [RealtimePageLandmark] = []
    private var latestHTMLBlankSlots: [RealtimeBlankSlot] = []
    private var latestLandmarksGeometrySignature: String?
    private var currentProjectionLayout: ProjectionLayoutResult?
    /// 最近一帧已推送至外屏的 HTML 合成帧锚点，供滚动/捏合期间 0ms 实时偏移外屏视口（不等异步截图完成或手指抬起）。
    private struct PresentedHTMLSnapshotAnchor {
        let cropRect: CGRect
        let contentToScreen: CGAffineTransform
        let sceneKey: String
        let layerKey: String
    }
    private var lastPresentedHTMLSnapshot: PresentedHTMLSnapshotAnchor?
    private var lastInnerScrollEventAt: CFTimeInterval = 0
    nonisolated(unsafe) private var innerScrollSettleWorkItem: DispatchWorkItem?
    /// 上一次以高清矢量写入 `inkCanvasView` 时使用的 `contentToScreen` 变换矩阵（驱动 120Hz GPU 增量同步）。
    private var lastRenderedTransform: CGAffineTransform = .identity
    private var lastLayoutBoundsSize: CGSize = .zero
    /// WebKit 的布局宽与实际窗口宽分离。落笔后沿用记下的布局宽，避免窄窗触发响应式重排。
    private var referenceViewportWidth: Double?
    private var isReferenceViewportWidthLocked = false
    private var resizeAnchor: (scene: String, zoom: CGFloat, offset: CGPoint)?
    private weak var cachedWebZoomView: UIView?
    private var scrollViewObservations: [NSKeyValueObservation] = []
    #if !targetEnvironment(macCatalyst)
    private var inkUpdateLink: UIUpdateLink?
    #endif
    nonisolated(unsafe) private var vectorSettleWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var windowResizeCalibrateWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var drawingDataFlushWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var externalDisplayObserver: NSObjectProtocol?
    nonisolated(unsafe) private var sceneLayerSavedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var coursewareHTMLUpdatedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var lassoModeChangedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var backgroundObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var aiStateObserverTask: Task<Void, Never>?

    init(controller: HTMLCoursewareWorkspaceController) {
        self.controller = controller
        let loadedDoc = controller.store.loadDocument(for: controller.item.id)
        self.anchorEngine = InkAnchorEngine(document: loadedDoc)
        let persistedRefWidth = (loadedDoc.referenceViewportWidth ?? controller.item.referenceViewportWidth)
            .flatMap { (120...8192).contains($0) ? $0 : nil }
        self.referenceViewportWidth = persistedRefWidth
        self.isReferenceViewportWidthLocked = (persistedRefWidth != nil)

        let itemID = controller.item.id
        var initialRevisions: [String: Int] = [:]
        for key in loadedDoc.layers.keys {
            initialRevisions[key] = controller.store.sceneLayerRevision(itemID: itemID, sceneKey: key)
        }
        initialRevisions[loadedDoc.activeSceneKey] = controller.store.sceneLayerRevision(
            itemID: itemID,
            sceneKey: loadedDoc.activeSceneKey
        )
        initialRevisions[HTMLCoursewareDocument.globalBlackboardSceneKey] = controller.store.sceneLayerRevision(
            itemID: itemID,
            sceneKey: HTMLCoursewareDocument.globalBlackboardSceneKey
        )
        self.loadedSceneRevisions = initialRevisions

        super.init(nibName: nil, bundle: nil)
        controller.hostViewController = self
        controller.authoringSessionID = editorSessionID
        controller.store.registerEditor(self, itemID: itemID, sessionID: editorSessionID) { [weak self] in
            self?.flushEdits() ?? true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        vectorSettleWorkItem?.cancel()
        windowResizeCalibrateWorkItem?.cancel()
        drawingDataFlushWorkItem?.cancel()
        backgroundDrawingPersistTask?.cancel()
        aiStateObserverTask?.cancel()
        if let token = externalDisplayObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = sceneLayerSavedObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = coursewareHTMLUpdatedObserver {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = lassoModeChangedObserver {
            NotificationCenter.default.removeObserver(token)
        }
        for token in backgroundObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        // 笔记画布全四边优先延迟系统边缘手势（二滑仍可呼出控制中心/Home 条），避免左右边缘手写被系统截断或提前取消。
        .all
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        Device.isPad || isNativeFullscreenActive
    }

    /// 同步原生全屏状态：配置边缘手势延迟与 Home 指示条自动隐藏，并无回环同步 HTML 网页内部 `document.fullscreenElement`。
    func setNativeFullscreenState(_ active: Bool) {
        isNativeFullscreenActive = active
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        webView?.evaluateJavaScript(
            "window.__inkBridgeSetFullscreen && window.__inkBridgeSetFullscreen(\(active ? "true" : "false"));",
            completionHandler: nil
        )
    }

    // MARK: - 生命周期与层级搭建

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.953, green: 0.949, blue: 0.933, alpha: 1.0)
        canvasUndoManager.levelsOfUndo = 80

        setupWorkspaceHierarchy()
        setupGesturePipeline()
        setupPencilProHardware()
        setupAICoordinatorBindings()
        setupExternalDisplayObservers()
        setupCrossWindowSyncObserver()
        setupBackgroundFlushObservers()

        syncToolStateFromController()
        loadActiveLayerIntoCanvas()
        loadCoursewareIntoWebView()
        HTMLLiveInkCommitRegistry.shared.register(self, for: controller)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        workspaceContainerView.frame = view.bounds
        underInkOverlayContainerView.frame = workspaceContainerView.bounds
        pinnedCardLayerView.frame = underInkOverlayContainerView.bounds
        imageLayerView.frame = underInkOverlayContainerView.bounds
        canvasClipContainerView.frame = workspaceContainerView.bounds
        overlayView.frame = workspaceContainerView.bounds

        // 只响应真实尺寸变化，避免弹出工具时打断捏合、滚动和选区拖动。
        let size = workspaceContainerView.bounds.size
        if size != lastLayoutBoundsSize, size.width > 10, size.height > 10 {
            let scroll = webView.scrollView
            if resizeAnchor == nil, lastLayoutBoundsSize != .zero, !webView.isLoading,
               scroll.zoomScale > scroll.minimumZoomScale + 0.01, !scroll.isZooming, !scroll.isTracking,
               !scroll.isDecelerating {
                resizeAnchor = (anchorEngine.lastWebSceneKey, scroll.zoomScale, scroll.contentOffset)
            }
            lastLayoutBoundsSize = size
            layoutCoursewarePage(in: size)
            applyCurrentTransformToAllLayers(viewportOnly: true)
            forceSyncWebBridge()
            scheduleWindowResizeCalibration()
        }
        refreshProjectionLayout()
    }

    fileprivate var authoringMarkedSceneKeys: [String] {
        anchorEngine.document.layers.values.filter { layer in
            // 当前页在防抖写入前以画布为准。撤销最后一笔后空 PKDrawing 也可能有序列化字节。
            guard layer.sceneKey == anchorEngine.activeEditingLayerKey else { return !layer.isEmpty }
            return !currentContentDrawing.strokes.isEmpty || !layer.tapes.isEmpty
                || !layer.textBoxes.isEmpty || !layer.pinnedAICards.isEmpty || !layer.stickyNotes.isEmpty
        }.map(\.sceneKey).sorted()
    }

    fileprivate func documentHasAnyAnnotations() -> Bool {
        if !currentContentDrawing.strokes.isEmpty {
            return true
        }
        if !anchorEngine.document.globalBlackboardLayer.isEmpty {
            return true
        }
        return anchorEngine.document.layers.values.contains { !$0.isEmpty }
    }

    /// 移动窗口时只改变网页在画布上的显示比例。不要既改 WKWebView.frame 又改 pageZoom，
    /// 否则 WebKit 会在两次异步重排之间沿用旧的原生缩放与滚动偏移。
    private func layoutCoursewarePage(in size: CGSize) {
        if !isReferenceViewportWidthLocked, documentHasAnyAnnotations() {
            let width = referenceViewportWidth ?? max(size.width, 1024)
            referenceViewportWidth = width
            isReferenceViewportWidthLocked = true
            controller.store.setReferenceViewportWidth(width, for: controller.item.id)
        }
        if referenceViewportWidth == nil, size.width >= 120 { referenceViewportWidth = size.width }
        let width = referenceViewportWidth ?? size.width
        let scale = size.width / width
        let logicalSize = CGSize(width: width, height: size.height / scale)
        // 同一投影比例下逻辑宽高保持不变，原生捏合倍率和可见区域也保持不变。
        webView.center = CGPoint(x: size.width / 2, y: size.height / 2)
        webView.transform = CGAffineTransform(scaleX: scale, y: scale)
        if webView.bounds.size != logicalSize {
            webView.bounds.size = logicalSize
        }
    }

    private func lockReferenceViewportWidthOnAnnotationIfNeeded() {
        guard !isReferenceViewportWidthLocked else { return }
        let width = referenceViewportWidth ?? max(webView.bounds.width, 120)
        referenceViewportWidth = width
        isReferenceViewportWidthLocked = true
        controller.store.setReferenceViewportWidth(width, for: controller.item.id)
    }

    /// WebKit 在 bounds 高度变化后可能异步重置捏合倍率。连续拖窗时只保留起始位置。
    /// 用户已开始新的手势或翻页时，由当前交互决定位置。
    private func restorePinchAfterResize() {
        defer { resizeAnchor = nil }
        let scroll = webView.scrollView
        guard let anchor = resizeAnchor, anchor.scene == anchorEngine.lastWebSceneKey, !webView.isLoading,
              !scroll.isZooming, !scroll.isTracking, !scroll.isDecelerating,
              anchor.zoom >= scroll.minimumZoomScale, anchor.zoom <= scroll.maximumZoomScale else { return }
        if abs(scroll.zoomScale - anchor.zoom) > 0.001 {
            scroll.setZoomScale(anchor.zoom, animated: false)
        }
        if scroll.contentOffset != anchor.offset {
            scroll.setContentOffset(anchor.offset, animated: false)
        }
    }

    @objc private func cancelResizeAnchor(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began { resizeAnchor = nil }
        if gesture is UIPinchGestureRecognizer {
            syncInkUpdateLinkMode()
            handleNativeScrollViewGeometryDidChange()
        }
    }

    /// 变更宽高比后内容可能短于此前的视口。只纠正越界偏移，保留长文档的阅读位置。
    private func clampWebOffsetAfterResize() {
        let scroll = webView.scrollView
        guard !scroll.isZooming, !scroll.isTracking, !scroll.isDecelerating,
              scroll.contentSize.width > 0, scroll.contentSize.height > 0 else { return }
        let inset = scroll.adjustedContentInset
        let offset = scroll.contentOffset
        let bounded = CGPoint(
            x: max(-inset.left, min(offset.x, scroll.contentSize.width - scroll.bounds.width + inset.right)),
            y: max(-inset.top, min(offset.y, scroll.contentSize.height - scroll.bounds.height + inset.bottom))
        )
        if bounded != offset { scroll.setContentOffset(bounded, animated: false) }
    }

    private func scheduleWindowResizeCalibration() {
        windowResizeCalibrateWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isViewLoaded, self.webView != nil else { return }
            self.windowResizeCalibrateWorkItem = nil
            self.restorePinchAfterResize()
            self.clampWebOffsetAfterResize()
            self.forceSyncWebBridge()
            self.handleNativeScrollViewGeometryDidChange()
            self.refreshProjectionLayout()
            self.triggerExternalMirrorRefresh()
        }
        windowResizeCalibrateWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isLeavingWorkspace = false
        isViewCurrentlyVisible = true
        #if !targetEnvironment(macCatalyst)
        inkUpdateLink?.isEnabled = true
        #endif
        updateAIStateObserverLifecycle()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isLeavingWorkspace = false
        isViewCurrentlyVisible = true
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        ExternalDisplay.shared.refreshExternalConnectionState(postNotificationIfChanged: false)
        startProjectionIfRequested()
        triggerExternalMirrorRefresh(needsWebCapture: true)
    }

    private var presentingSourceEditor: Bool {
        controller.hostViewController === self && controller.authoringSessionID == editorSessionID
            && controller.isEditingCoursewareSource
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isLeavingWorkspace = true
        isViewCurrentlyVisible = false
        #if !targetEnvironment(macCatalyst)
        inkUpdateLink?.requiresContinuousUpdates = false
        inkUpdateLink?.isEnabled = false
        #endif
        vectorSettleWorkItem?.cancel()
        vectorSettleWorkItem = nil
        innerScrollSettleWorkItem?.cancel()
        innerScrollSettleWorkItem = nil
        windowResizeCalibrateWorkItem?.cancel()
        windowResizeCalibrateWorkItem = nil
        backgroundDrawingPersistTask?.cancel()
        backgroundDrawingPersistTask = nil
        lastPresentedHTMLSnapshot = nil
        cachedExternalWebBackdrop = nil
        cachedExternalInkLayer = nil
        resizeAnchor = nil
        if controller.hostViewController === self {
            pencilCaptureRecognizer.cancelForLayerChange()
            controller.pencilController.handleBarrelPhase(.cancelled, location: nil)
            controller.pencilController.clearHoverState()
        }
        stopAIStateObserver()
        // 仅当本窗口真正修改过当前图层时才写回磁盘，防止多窗口未编辑退出覆盖另一窗口已保存笔迹
        persistActiveLayerIfDirty(immediately: true)
        if !dirtySceneKeys.isEmpty {
            persistAllOtherDirtyLayersImmediately()
        }
        captureCoursewareThumbnail()
        if !presentingSourceEditor {
            if isPresentingExternal {
                stopExternalPresentation(manually: false, resetAutoStartSuspension: true)
            } else {
                ExternalDisplay.shared.end(for: self, resetAutoStartSuspension: true)
            }
        }
    }

    /// 当 SwiftUI 视图销毁/切换文档时调用，确保脏数据落盘并清理属于本会话的旧 AI 重试输入。
    func handleDocumentClosed() {
        isLeavingWorkspace = true
        isWebSnapshotInFlight = false
        let pendingSnapshotWaiters = webSnapshotWaiters
        webSnapshotWaiters.removeAll()
        for waiter in pendingSnapshotWaiters {
            waiter.resume()
        }
        backgroundDrawingPersistTask?.cancel()
        backgroundDrawingPersistTask = nil
        if controller.hostViewController === self { controller.pencilController.detach() }
        finishAuthoringNavigation()
        if isPresentingExternal {
            stopExternalPresentation(manually: false, resetAutoStartSuspension: true)
        } else {
            ExternalDisplay.shared.end(for: self, resetAutoStartSuspension: true)
        }
        _ = flushEdits()
        controller.store.unregisterEditor(sessionID: editorSessionID)
        if controller.hostViewController === self {
            controller.isEditingCoursewareSource = false
            controller.hostViewController = nil
            HTMLLiveInkCommitRegistry.shared.unregister(for: controller)
        }
        controller.aiCoordinator.resetForDocumentSwitch(ifSessionMatches: editorSessionID)
    }

    private func setupWorkspaceHierarchy() {
        workspaceContainerView.frame = view.bounds
        workspaceContainerView.backgroundColor = .clear
        view.addSubview(workspaceContainerView)

        // Layer 0: WKWebView + 早期全屏接管垫片（.atDocumentStart）+ InkHTMLBridgeScript.source（.atDocumentEnd）
        let userContentController = WKUserContentController()
        userContentController.add(WeakScriptMessageProxy(target: self), contentWorld: .defaultClient, name: "inkPencilFrame")
        userContentController.addUserScript(WKUserScript(source: Self.pencilRoutingScript, injectionTime: .atDocumentStart,
                                                        forMainFrameOnly: false, in: .defaultClient))
        // 让 WebKit 直接派发每次点击，缩放只用双指捏合。滚动容器会重新计算 touch-action，
        // 因此也给动态子元素提供低优先级默认值，保留画板等组件自己声明的拖动行为。
        // 样式随文档重建，不写回课件，也不依赖 WebKit 会重建的内部手势识别器。
        userContentController.addUserScript(WKUserScript(
            source: """
            (() => {
                const sheet = new CSSStyleSheet();
                sheet.replaceSync(':root, body { touch-action: manipulation !important } :where(*) { touch-action: manipulation }');
                document.adoptedStyleSheets.push(sheet);
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        let earlyFullscreenShim = WKUserScript(
            source: InkHTMLBridgeScript.earlyFullscreenShimSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(earlyFullscreenShim)
        if controller.item.kind == .htmlBundle, let source = InkAuthoringViewController.localCourseMathScript {
            userContentController.addUserScript(WKUserScript(
                source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page
            ))
        }
        let bridgeScript = WKUserScript(
            source: InkHTMLBridgeScript.source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(bridgeScript)
        userContentController.add(WeakScriptMessageProxy(target: self), name: InkHTMLBridgeScript.messageHandlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = userContentController
        config.allowsInlineMediaPlayback = true
        // 即使课件声明 user-scalable=no，也允许手指捏合。
        config.ignoresViewportScaleLimits = true
        // 禁用 WebKit 原生模态全屏弹窗，将所有 HTML 课件全屏请求 100% 路由至墨页原生全屏（支持书写且上下滑不退出）
        config.preferences.isElementFullscreenEnabled = false

        webView = WKWebView(frame: workspaceContainerView.bounds, configuration: config)
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        workspaceContainerView.addSubview(webView)

        // 严禁覆写 webView.scrollView.delegate（WKWebView 内部依赖自身 delegate 实现原生捏合缩放），
        // 改用 KVO 零侵入 120Hz 监听 contentOffset / zoomScale / contentSize 实时驱动笔迹同步。
        scrollViewObservations = [
            webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                Self.dispatchMainSync { self?.handleNativeScrollViewGeometryDidChange() }
            },
            webView.scrollView.observe(\.zoomScale, options: [.new]) { [weak self] _, _ in
                Self.dispatchMainSync { self?.handleNativeScrollViewGeometryDidChange() }
            },
            webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                Self.dispatchMainSync { self?.handleNativeScrollViewGeometryDidChange() }
            }
        ]

        // Layer 0.5: 笔迹下方复合容器（承载固定 AI 卡片与 HTML 贴图，确保用户在贴图上方手写批注始终可见且被快照合成完整收录）
        underInkOverlayContainerView.frame = workspaceContainerView.bounds
        underInkOverlayContainerView.backgroundColor = .clear
        underInkOverlayContainerView.isOpaque = false
        underInkOverlayContainerView.clipsToBounds = true
        workspaceContainerView.addSubview(underInkOverlayContainerView)

        imageLayerView.frame = underInkOverlayContainerView.bounds
        imageLayerView.isUserInteractionEnabled = false
        underInkOverlayContainerView.addSubview(imageLayerView)

        pinnedCardLayerView.frame = underInkOverlayContainerView.bounds
        pinnedCardLayerView.onCardFrameChanged = { [weak self] id, screenRect in
            self?.updatePinnedCardFrame(id: id, screenRect: screenRect)
        }
        pinnedCardLayerView.onCardToggleCollapse = { [weak self] id in
            self?.togglePinnedCardCollapse(id: id)
        }
        pinnedCardLayerView.onCardBringToFront = { [weak self] id in
            self?.bringPinnedAICardToFront(id: id)
        }
        pinnedCardLayerView.onCardDelete = { [weak self] id in
            self?.removePinnedAICard(id: id)
        }
        pinnedCardLayerView.onCardParamValuesChanged = { [weak self] id, values in
            self?.updatePinnedCardParameterValues(id: id, values: values)
        }
        underInkOverlayContainerView.addSubview(pinnedCardLayerView)

        // Layer 1: 屏幕裁剪容器 + 单引擎同源 Retina 离屏矢量渲染层（永不抢占手指触控，保留 100% PKDrawing 持久化）
        canvasClipContainerView.frame = workspaceContainerView.bounds
        canvasClipContainerView.backgroundColor = .clear
        canvasClipContainerView.isOpaque = false
        canvasClipContainerView.isUserInteractionEnabled = false
        canvasClipContainerView.clipsToBounds = true
        workspaceContainerView.addSubview(canvasClipContainerView)

        inkCanvasView.layer.anchorPoint = .zero
        inkCanvasView.layer.position = .zero
        inkCanvasView.bounds = canvasClipContainerView.bounds
        canvasClipContainerView.addSubview(inkCanvasView)

        // Layer 2: Notability 交互覆层（精准 hitTest 穿透）
        overlayView.frame = workspaceContainerView.bounds
        overlayView.onDrawingCommitted = { [weak self] newDrawing, actionName in
            self?.commitDrawingChange(newDrawing, actionName: actionName)
        }
        overlayView.onDrawingCommittedWithReanchor = { [weak self] newDrawing, actionName, reanchorIndices in
            self?.commitDrawingChange(newDrawing, actionName: actionName, reanchorIndices: reanchorIndices)
        }
        overlayView.onTransformPreviewStrokesChanged = { [weak self] previewStrokes in
            guard let self else { return }
            if previewStrokes.isEmpty {
                self.scrollLayout.clearPreviewUnclipped()
            } else {
                self.scrollLayout.setPreviewUnclipped(previewStrokes)
            }
            self.syncScrollLayout()
        }
        overlayView.onIncrementalStrokesCommitted = { [weak self] newStrokes, fullDrawing, actionName in
            self?.commitIncrementalStrokes(newStrokes, fullDrawing: fullDrawing, actionName: actionName)
        }
        overlayView.onWritingBeganForProjection = { [weak self] preview in
            self?.beginProjectedWriting(preview)
        }
        overlayView.onLiveDrawingPreviewUpdated = { [weak self] previewDrawing in
            guard let self else { return }
            self.renderContentDrawingToPKCanvas(previewDrawing)
            if self.isPresentingExternal,
               (self.overlayView.lassoPreview != nil || self.overlayView.eraserPreview != nil || self.overlayView.shapeControls.preview != nil),
               CACurrentMediaTime() - self.externalMirrorLastCompositeAt >= 0.05 {
                self.triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: true)
            }
        }
        overlayView.onDirtyDrawingPreviewUpdated = { [weak self] previewDrawing, dirtyScreenRect in
            guard let self else { return }
            self.renderDirtyDrawingPreview(previewDrawing, dirtyScreenRect: dirtyScreenRect)
            if self.isPresentingExternal,
               (self.overlayView.lassoPreview != nil || self.overlayView.eraserPreview != nil || self.overlayView.shapeControls.preview != nil),
               CACurrentMediaTime() - self.externalMirrorLastCompositeAt >= 0.05 {
                self.triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: true)
            }
        }
        overlayView.onStrokeBeganForAI = { [weak self] in
            self?.controller.aiCoordinator.notifyStrokeBegan()
        }
        overlayView.onStrokeCompletedForAI = { [weak self] screenPoints, viewportBounds, inkColor in
            self?.controller.aiCoordinator.handleCompletedStroke(
                screenPoints: screenPoints,
                viewportBounds: viewportBounds,
                inkColor: inkColor
            )
            self?.syncAICaptureOverlay()
        }
        overlayView.onShapeSnappedHaptic = { [weak self] location in
            self?.controller.pencilController.notifyPathCompleted(at: location)
        }
        overlayView.onAngleAlignedHaptic = { [weak self] location in
            self?.controller.pencilController.notifyAlignmentOccurred(at: location)
        }
        overlayView.onTapeCreated = { [weak self] tape in
            self?.addTape(tape)
        }
        overlayView.onTapeToggled = { [weak self] id in
            self?.toggleTape(id: id)
        }
        overlayView.onTapeDeleted = { [weak self] id in
            self?.deleteTape(id: id)
        }
        overlayView.onTextBoxCreated = { [weak self] textBox in
            self?.addTextBox(textBox, focusImmediately: true)
        }
        overlayView.onTextBoxChanged = { [weak self] updated in
            self?.updateTextBox(updated)
        }
        overlayView.onTextBoxDeleted = { [weak self] id in
            self?.deleteTextBox(id: id)
        }
        overlayView.onStickyNoteCreated = { [weak self] note in
            self?.addStickyNote(note)
        }
        overlayView.onStickyNoteChanged = { [weak self] updated, actionName in
            self?.updateStickyNote(updated, actionName: actionName)
        }
        overlayView.onStickyNotePeeledToggled = { [weak self] id in
            _ = self?.toggleStickyNotePeeled(id: id)
        }
        overlayView.onStickyNoteDeleted = { [weak self] id in
            self?.deleteStickyNote(id: id)
        }
        overlayView.onStickyNoteBroughtToFront = { [weak self] id in
            self?.bringStickyNoteToFront(id: id)
        }
        overlayView.onLassoSelectionChanged = { [weak self] _ in
            self?.pushObservedStateToController()
        }
        overlayView.onLaserEvent = { [weak self] event, screenPoint, settings in
            self?.forwardLaserToExternalDisplay(event: event, ipadPoint: screenPoint, settings: settings)
        }
        overlayView.onRulerAngleChanged = { [weak self] _ in
            self?.pushObservedStateToController()
        }
        overlayView.onRulerExactAngleInputRequested = { [weak self] _ in
            guard let self else { return }
            self.pushObservedStateToController()
            self.controller.requestRulerExactAngleInput()
        }
        overlayView.onImageMoveDelta = { [weak self] id, delta, phase in
            self?.handleSelectedImageMove(id: id, screenDelta: delta, phase: phase)
        }
        overlayView.onImageResizeRect = { [weak self] id, screenRect, phase in
            self?.handleSelectedImageResize(id: id, screenRect: screenRect, phase: phase)
        }
        overlayView.onImageRotateAngle = { [weak self] id, angle, phase in
            self?.handleSelectedImageRotate(id: id, rotation: angle, phase: phase)
        }
        overlayView.onImageCropRectChanged = { [weak self] id, cropRect in
            self?.commitSelectedImageCrop(id: id, cropRect: cropRect)
        }
        workspaceContainerView.addSubview(overlayView)
    }

    private func setupGesturePipeline() {
        webView.scrollView.pinchGestureRecognizer?.addTarget(self, action: #selector(cancelResizeAnchor(_:)))
        webView.scrollView.panGestureRecognizer.addTarget(self, action: #selector(cancelResizeAnchor(_:)))
        #if !targetEnvironment(macCatalyst)
        // WebKit 的倍率、偏移 KVO 可能分批到达，且弹性回弹（isZoomBouncing）与动画缩放由 CoreAnimation 呈现层驱动。
        // 在捏合与回弹动画期间开启连续帧同步以 120Hz 严丝合缝贴合呈现层，静止后自动关闭零功耗。
        let link = UIUpdateLink(view: webView)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.addAction(to: .beforeCATransactionCommit) { [weak self] _, _ in
            guard let self else { return }
            self.syncInkUpdateLinkMode()
            guard self.isPinchingWebPage
                || self.hasActiveWebScrollLayerAnimation
                || self.vectorSettleWorkItem != nil else { return }
            self.handleNativeScrollViewGeometryDidChange()
        }
        inkUpdateLink = link
        #endif
        // 1. 硬件级 Apple Pencil 240Hz 独占捕获识别器
        pencilCaptureRecognizer.delegate = self
        pencilCaptureRecognizer.onPencilEvent = { [weak self] event in
            guard let self else { return }
            switch event.phase {
            case .began:
                self.controller.pencilController.noteBarrelContact()
                self.controller.pencilController.clearHoverState()
                if self.controller.activeTool != .laser {
                    let transform = self.effectiveAnchorTransform()
                    if self.inkCanvasView.layer.affineTransform() != .identity
                        || self.lastRenderedTransform != transform.contentToScreen {
                        self.commitCrispVectorCanvas(drawing: self.displayedDrawing, transform: transform)
                    }
                    self.overlayView.updateAnchorTransform(transform)
                }
            case .ended:
                self.controller.pencilController.clearHoverState()
                if self.controller.activeTool != .laser {
                    // 抬笔提交前无条件对齐最新锚定变换矩阵与 Layer 1 离屏缓冲，确保 O(1) 同帧原子落笔零偏移
                    let transform = self.effectiveAnchorTransform()
                    if self.inkCanvasView.layer.affineTransform() != .identity
                        || self.lastRenderedTransform != transform.contentToScreen {
                        self.commitCrispVectorCanvas(drawing: self.displayedDrawing, transform: transform)
                    }
                    self.overlayView.updateAnchorTransform(transform)
                }
            case .cancelled:
                self.controller.pencilController.clearHoverState()
            case .moved:
                break
            }
            self.overlayView.handlePencilEvent(event)
            if event.phase == .ended || event.phase == .cancelled {
                self.controller.completePendingTemporaryEraserExitIfNeeded()
                if let deferred = self.pendingRegionsDuringPencilContact {
                    self.pendingRegionsDuringPencilContact = nil
                    if self.scrollLayout.update(regions: deferred) {
                        self.syncScrollLayout()
                        self.applyCurrentTransformToAllLayers()
                    }
                }
            }
        }
        pencilCaptureRecognizer.onDrawAndHold = { [weak self] sample, samples in
            guard let self else { return }
            self.overlayView.handleDrawAndHold(
                at: sample,
                accumulatedSamples: samples,
                holdSnapMode: self.controller.pencilController.preferences.holdToSnapMode
            )
        }
        pencilCaptureRecognizer.shouldAllowBlankLongPress = { [weak self] point in
            guard let self, !self.controller.isTemporaryEraserActive else { return false }
            guard !self.overlayView.isPointOnInteractiveAnnotation(point) else { return false }
            return self.controller.pencilController.preferences.effectiveLongPressAction != .disabled
                || self.overlayView.shapeAt(point) != nil
        }
        pencilCaptureRecognizer.onBlankAreaLongPress = { [weak self] screenPoint in
            guard let self else { return }
            if self.overlayView.selectShapeForEditing(at: screenPoint) { return }
            let action = self.controller.pencilController.resolveBlankLongPressAction(at: screenPoint)
            guard action != .none else { return }
            self.controller.pencilController.notifyToolSwitchFeedback(at: screenPoint)
            self.handlePencilProHardwareAction(action)
        }
        workspaceContainerView.addGestureRecognizer(pencilCaptureRecognizer)
        shapeHold.minimumPressDuration = 0.45
        shapeHold.allowableMovement = 8
        shapeHold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        shapeHold.cancelsTouchesInView = false
        shapeHold.delegate = self
        workspaceContainerView.addGestureRecognizer(shapeHold)

        blankAreaFingerLongPress.minimumPressDuration = 0.55
        blankAreaFingerLongPress.allowableMovement = 10
        blankAreaFingerLongPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        blankAreaFingerLongPress.cancelsTouchesInView = false
        blankAreaFingerLongPress.delegate = self
        workspaceContainerView.addGestureRecognizer(blankAreaFingerLongPress)

        imageSelectTapRecognizer.numberOfTapsRequired = 1
        imageSelectTapRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        imageSelectTapRecognizer.cancelsTouchesInView = false
        imageSelectTapRecognizer.delegate = self
        workspaceContainerView.addGestureRecognizer(imageSelectTapRecognizer)

        // 2. 智能掌压防误触（仅在悬停或抬笔后 350ms 窗口期内拦截 majorRadius > 26 的掌压）
        palmRejectionRecognizer.delegate = self
        palmRejectionRecognizer.palmRadiusThreshold = 26.0
        palmRejectionRecognizer.postPencilWindowSeconds = 0.35
        palmRejectionRecognizer.isPencilActiveOrHovering = { [weak self] in
            guard let self else { return false }
            return self.pencilCaptureRecognizer.isPencilTouching || self.controller.pencilController.hoverState.isHovering
        }
        palmRejectionRecognizer.lastPencilActivityTimestamp = { [weak self] in
            guard let self else { return 0 }
            return max(
                self.pencilCaptureRecognizer.lastPencilActivityTimestamp,
                self.controller.pencilController.hoverState.timestamp
            )
        }
        workspaceContainerView.addGestureRecognizer(palmRejectionRecognizer)
    }

    private func setupPencilProHardware() {
        let hw = controller.pencilController
        hw.attach(to: workspaceContainerView)

        hw.onHoverChanged = { [weak self] hover in
            guard let self else { return }
            self.overlayView.updateHoverState(hover, enabled: self.controller.pencilController.preferences.enableHoverPreview)
        }

        hw.onPreferencesChanged = { [weak self] _, _ in
            self?.syncPencilPreferencesToCanvas()
        }

        hw.onAction = { [weak self] action in
            self?.handlePencilProHardwareAction(action)
        }

        syncPencilPreferencesToCanvas()
    }

    private func syncPencilPreferencesToCanvas() {
        let hw = controller.pencilController
        let prefs = hw.preferences
        let isRectLasso = (controller.activeTool == .lasso && controller.lassoMode == .rectangle)
        pencilCaptureRecognizer.holdToSnapEnabled = (prefs.holdToSnapMode != .off) && !isRectLasso
        pencilCaptureRecognizer.holdToSnapDuration = min(max(prefs.holdToSnapDelaySeconds, 0.25), ShapeSnap.holdDuration)
        pencilCaptureRecognizer.blankLongPressEnabled = !controller.isTemporaryEraserActive && !isRectLasso
        overlayView.pressureCurve = hw.pressureCurveMode
        overlayView.inkStabilization = CGFloat(hw.inkStabilization)
        overlayView.updateHoverState(hw.hoverState, enabled: prefs.enableHoverPreview)
    }

    private var isWebSnapshotInFlight = false
    private var webSnapshotWaiters: [CheckedContinuation<Void, Never>] = []

    /// 串行化同一 `WKWebView` 上的 `takeSnapshot` 合成请求，防止并发快照触发 WebKit GPUProcess 冲突或挂起。
    private func withSerializedWebSnapshot<T>(_ operation: () async -> T?) async -> T? {
        guard !isLeavingWorkspace else { return nil }
        if isWebSnapshotInFlight {
            await withCheckedContinuation { continuation in
                webSnapshotWaiters.append(continuation)
            }
        }
        guard !isLeavingWorkspace else { return nil }
        isWebSnapshotInFlight = true
        defer {
            isWebSnapshotInFlight = false
            if !webSnapshotWaiters.isEmpty {
                let next = webSnapshotWaiters.removeFirst()
                next.resume()
            }
        }
        return await operation()
    }

    private func setupAICoordinatorBindings() {
        let ai = controller.aiCoordinator
        if ai.activeSessionToken != editorSessionID {
            ai.resetForDocumentSwitch()
            ai.activeSessionToken = editorSessionID
        }
        ai.snapshotProvider = { [weak self] viewportRect, highlightPolygon in
            guard let self else { return nil }
            return await self.withSerializedWebSnapshot {
                let layer = self.anchorEngine.currentEditingLayer
                return await AIInkCaptureCoordinator.compositeHTMLSnapshot(
                    webView: self.webView,
                    drawing: self.projectedDrawing,
                    scrollLayout: self.scrollLayout,
                    anchorTransform: self.effectiveAnchorTransform(),
                    captureViewportRect: viewportRect,
                    highlightPolygon: highlightPolygon,
                    tapes: layer.tapes,
                    textBoxes: layer.textBoxes,
                    pinnedCardLayerView: self.underInkOverlayContainerView,
                    scale: 2.0
                )
            }
        }
        ai.sourceProvider = { [weak self] contentRect in
            guard let self else { return nil }
            let displayed = self.projectedDrawing
            let visible = AIInkSource.capture(in: contentRect, documentID: self.controller.item.id,
                                              layer: self.anchorEngine.currentEditingLayer.sceneKey, drawing: displayed)
            guard let visible else { return nil }
            let strokes = displayed.strokes
            let indices = visible.indices.filter { i in
                guard let clip = self.scrollLayout.clip(for: strokes[i]) else { return true }
                return clip.contains(strokes[i].renderBounds)
            }
            return AIInkSource(documentID: visible.documentID, layer: visible.layer,
                               drawing: self.currentContentDrawing, indices: indices)
        }
        ai.surroundingContextProvider = { [weak self] in
            guard let self else { return nil }
            return "课件：《\(self.controller.item.title)》；当前章节：\(self.currentSceneTitle)（\(self.anchorEngine.document.activeSceneKey)）"
        }
        ai.currentAnchorProvider = { [weak self] in
            guard let self else { return nil }
            return NoteAIConversationAnchor(
                sceneKey: self.anchorEngine.currentEditingLayer.sceneKey,
                pageIndex: nil
            )
        }
        ai.structuredContextProvider = { [weak self] captureViewportRect in
            guard let self else { return nil }
            return await self.extractUnifiedStructuredContext(
                captureViewportRect: captureViewportRect,
                includeOCR: true,
                includeShapes: true
            )
        }
        ai.viewportToContentRectConverter = { [weak self] viewportRect in
            guard let self else { return viewportRect }
            return viewportRect.applying(self.effectiveAnchorTransform().screenToContent)
        }
        ai.inkColorProvider = { [weak self] viewportRect in
            self?.dominantInkColor(inViewportRect: viewportRect)
        }
        ai.fallbackInkColorProvider = { [weak self] in
            self?.controller.brush.color.uiColor
        }
        ai.onPinCardRequested = { [weak self] card in
            self?.upsertPinnedAICard(card)
        }
        ai.onAnalysisCompleted = { [weak self] _ in
            self?.syncAICaptureOverlay()
        }
        updateAIStateObserverLifecycle()
    }

    /// 统计给定屏幕选区（优先当前套索选中笔迹，其次选区内相交笔迹，画圈时优先统计圈内被圈笔迹）的代表墨水颜色。
    private func dominantInkColor(inViewportRect viewportRect: CGRect) -> UIColor? {
        let strokes = projectedDrawing.strokes
        guard !strokes.isEmpty else { return nil }
        let transform = effectiveAnchorTransform()

        // 1. 若当前有套索选中且与捕捉区相交，优先统计套索选中笔迹均值色
        let selected = overlayView.selectedStrokeIndices
        if !selected.isEmpty {
            var weighted: [(UIColor, Double)] = []
            for idx in selected where strokes.indices.contains(idx) {
                let s = strokes[idx]
                let sb = s.renderBounds.applying(transform.contentToScreen)
                if sb.intersects(viewportRect.insetBy(dx: -16, dy: -16)) {
                    weighted.append((s.ink.color, Double(max(s.path.count, 1))))
                }
            }
            if let avg = AIInkCaptureCoordinator.averageInkColor(from: weighted) {
                return avg
            }
        }

        // 2. 扫描与选区相交的所有笔迹（圈选态下若有被圈笔迹，优先排除刚画下的最后一笔圈选外环）
        let isCircleCapture = (controller.aiCoordinator.pendingCaptureKind == .circleToSolve)
        let lastIndex = strokes.count - 1
        var innerWeighted: [(UIColor, Double)] = []
        var allWeighted: [(UIColor, Double)] = []
        for (idx, stroke) in strokes.enumerated() {
            let screenBox = stroke.renderBounds.applying(transform.contentToScreen)
            guard !screenBox.isNull, !screenBox.isEmpty, screenBox.intersects(viewportRect) else { continue }
            let item = (stroke.ink.color, Double(max(stroke.path.count, 1)))
            allWeighted.append(item)
            if !isCircleCapture || idx != lastIndex {
                innerWeighted.append(item)
            }
        }
        if !innerWeighted.isEmpty,
           let avg = AIInkCaptureCoordinator.averageInkColor(from: innerWeighted) {
            return avg
        }
        return AIInkCaptureCoordinator.averageInkColor(from: allWeighted)
    }

    /// 按需启停原生 AI 框状态观察任务：仅在页面可见且启用原生 UIKit 覆层绘制时运行，页面退出或交由 SwiftUI 单一渲染时零后台空转。
    func updateAIStateObserverLifecycle() {
        guard controller.rendersNativeGuideOverlays, isViewCurrentlyVisible else {
            stopAIStateObserver()
            syncAICaptureOverlay()
            return
        }
        guard aiStateObserverTask == nil else { return }
        aiStateObserverTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, let self else { break }
                self.syncAICaptureOverlay()
            }
        }
    }

    private func stopAIStateObserver() {
        aiStateObserverTask?.cancel()
        aiStateObserverTask = nil
    }

    private func startProjectionIfRequested() {
        guard isViewCurrentlyVisible, !isLeavingWorkspace, !isBeingDismissed,
              let window = viewIfLoaded?.window, !window.isHidden else { return }
        let ext = ExternalDisplay.shared
        guard ext.isConnected, ext.canStartAutomatically, InkBridgePreferencesStore.shared.autoEnterScreenSharingOnMirror,
              !isPresentingExternal, !userStoppedExternalPresentation else { return }
        startExternalPresentation()
    }

    private func setupExternalDisplayObservers() {
        externalDisplayObserver = NotificationCenter.default.addObserver(
            forName: .owlLunaExternalDisplayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ext = ExternalDisplay.shared
                if !ext.isConnected {
                    if self.isPresentingExternal {
                        self.isPresentingExternal = false
                        ext.stopLiveMirror(for: self)
                        ext.end(for: self)
                    }
                    self.userStoppedExternalPresentation = false
                }
                self.refreshProjectionLayout()
                if self.isViewCurrentlyVisible && !self.isLeavingWorkspace && !self.isBeingDismissed {
                    self.startProjectionIfRequested()
                    self.triggerExternalMirrorRefresh(needsWebCapture: true)
                }
            }
        }
    }

    private func setupCrossWindowSyncObserver() {
        sceneLayerSavedObserver = NotificationCenter.default.addObserver(
            forName: .inkBridgeSceneLayerDidSave,
            object: controller.store,
            queue: .main
        ) { [weak self] notification in
            let savedItemID = notification.userInfo?["itemID"] as? UUID
            let savedSceneKey = notification.userInfo?["sceneKey"] as? String
            let savedRevision = notification.userInfo?["revision"] as? Int
            let senderSessionID = notification.userInfo?["editorSessionID"] as? UUID
            Task { @MainActor [weak self] in
                guard let self,
                      let savedItemID,
                      let savedSceneKey,
                      let savedRevision else { return }
                self.handleExternalSceneLayerDidSave(
                    itemID: savedItemID,
                    sceneKey: savedSceneKey,
                    revision: savedRevision,
                    senderSessionID: senderSessionID
                )
            }
        }

        coursewareHTMLUpdatedObserver = NotificationCenter.default.addObserver(
            forName: .inkBridgeCoursewareHTMLDidUpdate,
            object: controller.store,
            queue: .main
        ) { [weak self] notification in
            let updatedID = notification.userInfo?["itemID"] as? UUID
            let updatedItem = notification.userInfo?["item"] as? HTMLCoursewareItem
            let handledBySessionID = notification.userInfo?["handledBySessionID"] as? UUID
            Task { @MainActor [weak self] in
                guard let self,
                      let updatedID,
                      updatedID == self.controller.item.id else { return }
                // 若当前窗口自身刚通过 CourseEditingSession 直接完成重载，跳过二次重载；
                // 书架入口、跨项目切换或其他分屏窗口的原位覆写则在此实时热刷新。
                if let handledBySessionID, handledBySessionID == self.editorSessionID {
                    return
                }
                let latestItem = updatedItem ?? self.controller.store.item(id: updatedID) ?? self.controller.item
                self.controller.reloadAuthoredCourse(latestItem, page: nil)
            }
        }

        lassoModeChangedObserver = NotificationCenter.default.addObserver(
            forName: .inkBridgeLassoModeChanged,
            object: controller.prefs,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncToolStateFromController()
            }
        }
    }

    private func handleExternalSceneLayerDidSave(
        itemID: UUID,
        sceneKey: String,
        revision: Int,
        senderSessionID: UUID?
    ) {
        guard itemID == controller.item.id else { return }
        guard senderSessionID != editorSessionID else { return }
        // 若本窗口对该场景有未保存本地改动，保留本窗口基准版本号以触发冲突备份，绝不静默丢弃本窗口笔迹
        guard !dirtySceneKeys.contains(sceneKey),
              controller.conflict(for: sceneKey) == nil,
              revision > (loadedSceneRevisions[sceneKey] ?? 0) else { return }
        if sceneKey == anchorEngine.currentEditingLayer.sceneKey,
           isDrawingDataDirty || pencilCaptureRecognizer.isPencilTouching { return }
        guard let freshLayer = verifiedDiskLayer(sceneKey: sceneKey) else { return }
        replaceLayerInAnchorEngine(freshLayer)
        if anchorEngine.currentEditingLayer.sceneKey == sceneKey {
            canvasUndoManager.removeAllActions()
            loadActiveLayerIntoCanvas()
            triggerExternalMirrorRefresh(needsWebCapture: true, needsFullInkRedraw: true)
        } else {
            pushObservedStateToController()
        }
    }

    private func replaceLayerInAnchorEngine(_ freshLayer: HTMLSceneLayerState) {
        // 同步时保留图层身份、滚动锚点与原始时间戳，也保留本窗口的视口和手动锁页状态。
        var doc = anchorEngine.document
        if freshLayer.sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            doc.globalBlackboardLayer = freshLayer
        } else {
            doc.layers[freshLayer.sceneKey] = freshLayer
        }
        anchorEngine = InkAnchorEngine(
            document: doc,
            viewportState: anchorEngine.viewportState,
            lastWebSceneKey: anchorEngine.lastWebSceneKey,
            isManualLayerLocked: anchorEngine.isManualLayerLocked,
            manualLayerPolicy: anchorEngine.manualLayerPolicy
        )
    }

    private func verifiedDiskLayer(sceneKey: String) -> HTMLSceneLayerState? {
        let store = controller.store
        let itemID = controller.item.id
        let layer = store.loadSceneLayer(itemID: itemID, sceneKey: sceneKey)
        if !layer.drawingData.isEmpty, (try? PKDrawing(data: layer.drawingData)) == nil {
            store.noteUnreadableDrawing(itemID: itemID, sceneKey: sceneKey)
        }
        let disk = store.inspectSceneFiles(itemID: itemID, sceneKey: sceneKey)
        guard disk.revision > 0, !disk.needsBackup else {
            controller.setDamageNotice(true, for: sceneKey)
            return nil
        }
        loadedSceneRevisions[sceneKey] = disk.revision
        return layer
    }

    func reloadActiveLayerFromDisk(_ notice: SceneLayerConflict) {
        let key = notice.sceneKey
        guard key == anchorEngine.currentEditingLayer.sceneKey,
              controller.conflict(for: key) == notice,
              !pencilCaptureRecognizer.isPencilTouching else { return }
        // 提示出现后又动笔时，先把新稿安全写入冲突备份。过期按钮不能覆盖新稿。
        guard localMutationCounters[key, default: 0] == notice.mutation,
              !dirtySceneKeys.contains(key), !isDrawingDataDirty else {
            persistActiveLayerIfDirty(immediately: true)
            return
        }
        guard let freshLayer = verifiedDiskLayer(sceneKey: key) else { return }
        controller.dismissConflictNotice(notice)
        replaceLayerInAnchorEngine(freshLayer)
        canvasUndoManager.removeAllActions()
        loadActiveLayerIntoCanvas()
        triggerExternalMirrorRefresh(needsWebCapture: true, needsFullInkRedraw: true)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Apple Pencil 独占手势与掌压拦截手势绝不与 WKWebView 的滚动/点击手势同时触发
        if gestureRecognizer === pencilCaptureRecognizer || otherGestureRecognizer === pencilCaptureRecognizer {
            return false
        }
        if gestureRecognizer === palmRejectionRecognizer || otherGestureRecognizer === palmRejectionRecognizer {
            return false
        }
        // 辅助手指手势（长按空白粘贴、单击选中贴图、长按图形编辑）必须与 WKWebView / UIScrollView 原生滚动/缩放/点击同时放行，绝不阻塞页面手指交互
        let aux: [UIGestureRecognizer] = [blankAreaFingerLongPress, imageSelectTapRecognizer, shapeHold]
        let isAuxFirst = aux.contains { $0 === gestureRecognizer }
        let isAuxSecond = aux.contains { $0 === otherGestureRecognizer }
        if isAuxFirst || isAuxSecond {
            let other = isAuxFirst ? otherGestureRecognizer : gestureRecognizer
            if let otherView = other.view,
               otherView === webView || otherView.isDescendant(of: webView) || otherView is UIScrollView {
                return true
            }
            if isAuxFirst && isAuxSecond {
                return true
            }
        }
        return false
    }

    @objc private func heldExistingShape(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        overlayView.selectShapeForEditing(at: gesture.location(in: overlayView))
    }

    @objc private func handleBlankAreaFingerLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let screenPoint = gesture.location(in: overlayView)
        guard !overlayView.isPointOnInteractiveAnnotation(screenPoint),
              overlayView.shapeAt(screenPoint) == nil,
              hitTestCanvasImage(atScreenPoint: screenPoint) == nil else { return }
        let contentPoint = screenPoint.applying(effectiveAnchorTransform().screenToContent)
        controller.contextMenuRequest = CanvasContextMenuRequest(
            screenPoint: screenPoint,
            contentPoint: contentPoint
        )
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @objc private func handleCanvasImageTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let screenPoint = gesture.location(in: overlayView)
        if overlayView.isPointOnInteractiveAnnotation(screenPoint) { return }
        if let hitID = hitTestCanvasImage(atScreenPoint: screenPoint) {
            selectCanvasImage(id: hitID)
        } else if selectedImageID != nil {
            deselectImage()
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === shapeHold {
            return !pencilCaptureRecognizer.isPencilTouching && overlayView.shapeAt(shapeHold.location(in: overlayView)) != nil
        }
        if gestureRecognizer === blankAreaFingerLongPress {
            let pt = blankAreaFingerLongPress.location(in: overlayView)
            return !pencilCaptureRecognizer.isPencilTouching
                && !overlayView.isPointOnInteractiveAnnotation(pt)
                && overlayView.shapeAt(pt) == nil
                && hitTestCanvasImage(atScreenPoint: pt) == nil
                && !pinnedCardLayerView.isPointOnCardInteractiveChrome(blankAreaFingerLongPress.location(in: pinnedCardLayerView))
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === blankAreaFingerLongPress {
            guard touch.type == .direct, !pencilCaptureRecognizer.isPencilTouching else { return false }
            let pt = touch.location(in: overlayView)
            return !overlayView.isPointOnInteractiveAnnotation(pt)
                && hitTestCanvasImage(atScreenPoint: pt) == nil
                && !pinnedCardLayerView.isPointOnCardInteractiveChrome(touch.location(in: pinnedCardLayerView))
        }
        if gestureRecognizer === imageSelectTapRecognizer {
            guard touch.type == .direct, !pencilCaptureRecognizer.isPencilTouching else { return false }
            let pt = touch.location(in: overlayView)
            if overlayView.isPointOnInteractiveAnnotation(pt) { return false }
            return selectedImageID != nil || hitTestCanvasImage(atScreenPoint: pt) != nil
        }
        if gestureRecognizer === shapeHold {
            if controller.activeTool == .lasso && controller.lassoMode == .rectangle {
                return false
            }
            let point = touch.location(in: overlayView)
            guard !pencilCaptureRecognizer.isPencilTouching,
                  overlayView.shapeControls.handle(at: point) == nil,
                  !pinnedCardLayerView.isPointOnCardInteractiveChrome(touch.location(in: pinnedCardLayerView)) else { return false }
            overlayView.shapeControls.dismiss()
            return !overlayView.isPointOnInteractiveAnnotation(point) && controller.activeTool != .hand
        }
        if gestureRecognizer === pencilCaptureRecognizer {
            // 若在浏览模式（.hand），放行 Apple Pencil 给 HTML；否则默认笔手分流捕获
            if controller.activeTool == .hand {
                return false
            }
            let acceptsFinger = pencilCaptureRecognizer.allowsFingerInput
            guard touch.type == .pencil || (acceptsFinger && touch.type == .direct) else { return false }

            // 激光笔模式下 Apple Pencil 100% 直达激光画布，不被便签、文本框或固定 AI 卡片截留
            if controller.activeTool == .laser {
                return true
            }
            // 命中放行：当 Apple Pencil（或方形框选下的手指）落在激活中的套索控制框/手柄、已有文本框（支持 UITextView 随手写 Scribble）
            // 或固定 AI 卡片的顶部交互栏/缩放柄上时，交还给子视图原生手势处理；手指落在可见直尺扩展热区时一律交还给直尺（不拦截 Apple Pencil 沿尺画线）。
            let ptInOverlay = touch.location(in: overlayView)
            if touch.type == .direct, !overlayView.rulerView.isHidden {
                let ptInRuler = overlayView.convert(ptInOverlay, to: overlayView.rulerView)
                if overlayView.rulerView.point(inside: ptInRuler, with: nil) {
                    return false
                }
            }
            if overlayView.shouldYieldPencilTouchToInteractiveSubview(at: ptInOverlay) {
                return false
            }
            let ptInCardLayer = touch.location(in: pinnedCardLayerView)
            if pinnedCardLayerView.isPointOnCardInteractiveChrome(ptInCardLayer) {
                return false
            }
            return true
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Apple Pencil 触点到达时，强制 WKWebView 滚动/点击/拖拽等全部底层手势等待 Pencil 捕获识别器；
        // 手指触点因 allowedTouchTypes = [.pencil] 不被捕获识别器接收，完全零延迟直透 WKWebView。
        if gestureRecognizer === pencilCaptureRecognizer {
            if otherGestureRecognizer === palmRejectionRecognizer
                || otherGestureRecognizer is UIHoverGestureRecognizer
                || (otherGestureRecognizer.view?.isDescendant(of: overlayView) == true) {
                return false
            }
            return true
        }
        return false
    }

    // MARK: - 加载 HTML 课件（本地单文件/目录 或 局域网实时 URL）

    fileprivate var showingLocalEntry: Bool {
        guard let url = webView.url, url.isFileURL,
              let entry = controller.item.resolvedEntryFileURL(packagesRoot: controller.store.packagesRootURL)
        else { return false }
        return url.resolvingSymlinksInPath().path == entry.resolvingSymlinksInPath().path
    }

    fileprivate func captureAuthoringPosition() async -> Int? {
        authoringPosition = [:]
        authoringFragment = nil
        guard showingLocalEntry, let url = webView.url else { return nil }
        // 部分课件通过 #章节 导航。只保留入口文件自身的片段，绝不恢复外部地址。
        authoringFragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
        guard var position = try? await webView.callAsyncJavaScript(
            WorkshopPageScript.capture, contentWorld: .defaultClient
        ) as? [String: Any], url == webView.url else { return nil }
        let viewport = anchorEngine.viewportState
        var regions = viewport.scrollRegions.prefix(32).map {
            ["id": $0.containerId, "x": $0.scrollX, "y": $0.scrollY] as [String: Any]
        }
        if !viewport.isDocumentScroll && !viewport.containerId.isEmpty {
            regions.append(["id": viewport.containerId, "x": viewport.scrollX, "y": viewport.scrollY])
        }
        position["regions"] = regions
        authoringPosition = position
        return position["page"] as? Int
    }

    fileprivate func reloadAuthoredCourse(page: Int?) {
        guard isViewLoaded else { return }
        guard flushEdits() else {
            lastWebError = "课件已更新。请保存当前笔记后再刷新。"
            pushObservedStateToController()
            return
        }
        if let page, page > 0, page != authoringPosition["page"] as? Int {
            // 用户明确跳到另一页时，不把旧页的步骤、滚动位置套到新页。
            authoringPosition = ["page": page]
            authoringFragment = nil
        }
        controller.aiCoordinator.invalidatePendingViewport()
        overlayView.clearLassoSelection()
        loadCoursewareIntoWebView(restoringPosition: true)
    }

    private func loadCoursewareIntoWebView(restoringPosition: Bool = false) {
        lastWebError = nil
        let item = controller.item
        // 防御性校验：禁止在 HTML 互动课件编辑器中加载 PDF 条目
        if item.kind == .pdf
            || item.entryFileURL?.pathExtension.lowercased() == "pdf"
            || item.entryRelativePath?.lowercased().hasSuffix(".pdf") == true {
            lastWebError = "该条目为 PDF 讲义，不能作为 HTML 互动课件打开，请在书架以原生 PDF 笔记方式打开或重新导入有效 PDF。"
            pushObservedStateToController()
            return
        }
        if item.kind == .htmlBundle,
           let entryURL = item.resolvedEntryFileURL(packagesRoot: controller.store.packagesRootURL) {
            let readAccessDir = item.resolvedBundleDirectoryURL(packagesRoot: controller.store.packagesRootURL)
                ?? entryURL.deletingLastPathComponent()
            var destination = entryURL
            if restoringPosition, let authoringFragment,
               var components = URLComponents(url: entryURL, resolvingAgainstBaseURL: false) {
                components.percentEncodedFragment = authoringFragment
                destination = components.url ?? entryURL
            }
            let navigation = webView.loadFileURL(destination, allowingReadAccessTo: readAccessDir)
            if restoringPosition {
                if let navigation { beginAuthoringNavigation(navigation) }
                else { lastWebError = "课件已更新，暂时无法重新打开本地文件。" }
            }
        } else if !restoringPosition, let liveURL = item.liveURL {
            webView.load(URLRequest(url: liveURL))
        } else {
            lastWebError = "未找到可加载的 HTML 课件入口文件或局域网 URL。"
        }
        pushObservedStateToController()
    }

    func reloadAfterOfflineArchive(_ archivedItem: HTMLCoursewareItem) {
        loadCoursewareIntoWebView()
    }

    /// WKWebView 在 didFinish 之前就会报告首页。恢复完成前隔离这些临时消息和落笔事件，
    /// 避免它们清空原图层撤销栈、解除草稿锁定，或触发首页的旧键迁移。
    private func beginAuthoringNavigation(_ navigation: WKNavigation) {
        authoringTimeout?.cancel()
        authoringCover?.removeFromSuperview()
        authoringNavigation = navigation
        workspaceContainerView.isUserInteractionEnabled = false
        let cover = UIActivityIndicatorView(style: .medium)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isUserInteractionEnabled = true
        cover.startAnimating()
        view.addSubview(cover)
        authoringCover = cover
        authoringTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.authoringNavigation === navigation else { return }
            self.webView.stopLoading()
            self.finishAuthoringNavigation()
            self.lastWebError = "课件已更新，恢复网页位置超时，请刷新课件。"
            self.forceSyncWebBridge()
            self.pushObservedStateToController()
        }
    }

    private func finishAuthoringNavigation() {
        authoringTimeout?.cancel()
        authoringTimeout = nil
        authoringCover?.removeFromSuperview()
        authoringCover = nil
        if authoringNavigation != nil { workspaceContainerView.isUserInteractionEnabled = true }
        authoringNavigation = nil
        authoringPosition = [:]
        authoringFragment = nil
    }

    private func restoreAuthoringPosition(_ navigation: WKNavigation) {
        webView.callAsyncJavaScript(
            WorkshopPageScript.restore, arguments: ["position": authoringPosition], in: nil, in: .page
        ) { [weak self] result in
            guard let self, self.authoringNavigation === navigation else { return }
            let payload = (try? result.get()) as? [String: Any]
            if let state = payload?["state"], let message = self.decodeBridgeMessage(from: state) {
                // 修改标题可能改变网页的标题锚点，但不应解除已手动选中的草稿层。
                let policy = self.anchorEngine.manualLayerPolicy
                self.anchorEngine.manualLayerPolicy = .keepManualUntilExplicitUnlock
                self.applyBridgeMessage(message)
                self.anchorEngine.manualLayerPolicy = policy
            }
            self.finishAuthoringNavigation()
            if payload?["restored"] as? Bool != true {
                self.lastWebError = "新版课件无法定位原页，原有笔记仍保留在对应图层。"
            }
            self.syncAfterNavigation()
        }
    }

    func reloadWeb() {
        lastWebError = nil
        invalidateCachedLiveVoiceDOMContext()
        webView.reload()
        pushObservedStateToController()
    }

    func webGoBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func webGoForward() {
        if webView.canGoForward { webView.goForward() }
    }

    func forceSyncWebBridge() {
        webView.evaluateJavaScript("window.__inkBridgeForceSync && window.__inkBridgeForceSync('ready');", completionHandler: nil)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        resizeAnchor = nil
        invalidateCachedLiveVoiceDOMContext()
        if let pending = authoringNavigation, pending !== navigation { finishAuthoringNavigation() }
        // 多页 HTML <a> 跳转或导航刷新前强制冲刷防抖中的笔迹，确保零丢失
        persistActiveLayerIfDirty(immediately: true)
        lastWebError = nil
        pushObservedStateToController()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let pending = authoringNavigation, pending !== navigation { return }
        lastWebError = nil
        if isNativeFullscreenActive {
            webView.evaluateJavaScript(
                "window.__inkBridgeSetFullscreen && window.__inkBridgeSetFullscreen(true);",
                completionHandler: nil
            )
        }
        if let pending = authoringNavigation {
            if showingLocalEntry {
                restoreAuthoringPosition(pending)
                return
            }
            finishAuthoringNavigation()
        }
        syncAfterNavigation()
    }

    private func syncAfterNavigation() {
        forceSyncWebBridge()
        pushObservedStateToController()

        // 延迟 450ms 生成首屏缩略图，仅在尚未缓存底页且非书写态时才补采一次外屏底页
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self else { return }
            self.captureCoursewareThumbnail()
            if self.isPresentingExternal,
               !self.isActivelyWritingForExternalMirror,
               self.cachedExternalWebBackdrop == nil {
                self.triggerExternalMirrorRefresh(needsWebCapture: true)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let pending = authoringNavigation {
            guard pending === navigation else { return }
            finishAuthoringNavigation()
        }
        if (error as NSError).code != NSURLErrorCancelled { lastWebError = error.localizedDescription }
        pushObservedStateToController()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    // MARK: - WKScriptMessageHandler（接收 InkHTMLBridge.js 滚动 / 章节切换消息）

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "inkPencilFrame", message.webView === webView,
           let data = message.body as? [String: Any], let id = data["id"] as? String, let active = data["active"] as? Bool {
            pencilFrames[id] = active ? message.frameInfo : nil
            if active { syncWebPencil(in: message.frameInfo, id: id) }
            return
        }
        guard authoringNavigation == nil, message.webView === webView, message.frameInfo.isMainFrame,
              message.name == InkHTMLBridgeScript.messageHandlerName else { return }
        guard let bridgeMessage = decodeBridgeMessage(from: message.body) else { return }
        applyBridgeMessage(bridgeMessage)
    }

    private func applyBridgeMessage(_ bridgeMessage: HTMLBridgeMessage) {
        if bridgeMessage.type == .fullscreenChange {
            let active = bridgeMessage.isFullscreen ?? false
            isNativeFullscreenActive = active
            setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            controller.onWebFullscreenChange?(active)
            return
        }

        let previousSceneKey = anchorEngine.document.activeSceneKey
        let incomingSceneKey = bridgeMessage.sceneKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingLegacyKey = bridgeMessage.legacySceneKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLegacyCandidate = (incomingLegacyKey?.isEmpty == false)

        // 若即将发生章节/网页弹窗切换，或携带 legacySceneKey 可能触发旧图层迁移，先同步冲刷未序列化笔迹进内存图层，避免返回旧页或迁移时丢笔迹
        if isDrawingDataDirty && ((!incomingSceneKey.isEmpty && incomingSceneKey != previousSceneKey) || hasLegacyCandidate) {
            flushPendingDrawingDataIntoEngineIfNeeded()
        }

        let incomingWasEmptyBeforeApply = incomingSceneKey.isEmpty
            ? true
            : (anchorEngine.layer(for: incomingSceneKey)?.isEmpty ?? true)

        let effect = anchorEngine.apply(bridgeMessage: bridgeMessage)

        let activeSceneKey = anchorEngine.document.activeSceneKey
        if effect.didChangeScene && !anchorEngine.document.isGlobalBlackboardActive {
            let activeNonEmptyAfterApply = !(anchorEngine.layer(for: activeSceneKey)?.isEmpty ?? true)
            let didMigrateLegacyIntoActiveKey = (effect.currentSceneKey == previousSceneKey)
                || (incomingWasEmptyBeforeApply && activeNonEmptyAfterApply)

            if !bridgeMessage.sceneTitle.isEmpty {
                currentSceneTitle = bridgeMessage.sceneTitle
            }
            // 章节自动切换：仅当旧章节确有本地改动且与当前章节不同键时才写回磁盘，再无缝加载新章节图层
            if previousSceneKey != activeSceneKey, let prevLayer = anchorEngine.layer(for: previousSceneKey) {
                persistLayerIfDirty(prevLayer, immediately: true)
            }
            canvasUndoManager.removeAllActions()
            loadActiveLayerIntoCanvas()

            // 若由 reconcileLegacySceneLayer 将历史旧键笔迹迁入新 activeKey，标记脏并异步落盘避免下次启动重复迁移
            if didMigrateLegacyIntoActiveKey {
                markActiveLayerDirty()
                persistActiveLayerIfDirty(immediately: false)
            }
        } else {
            if !bridgeMessage.sceneTitle.isEmpty,
               !anchorEngine.isManualLayerLocked,
               !anchorEngine.document.activeSceneKey.hasPrefix("draft:") {
                currentSceneTitle = bridgeMessage.sceneTitle
            }
            let incomingRegions = activeRegions
            if isPencilActivelyTouching && !scrollLayout.hasRealScrollDelta(comparedTo: incomingRegions) {
                // 笔尖着屏书写期间冻结非滚动几何微抖动，抬笔后统一对齐，彻底消除双滚动卡片书写上下抖动
                pendingRegionsDuringPencilContact = incomingRegions
            } else if scrollLayout.update(regions: incomingRegions) {
                controller.aiCoordinator.invalidatePendingViewport()
                lastInnerScrollEventAt = CACurrentMediaTime()
                if scrollLayout.hasAnchors {
                    pencilCaptureRecognizer.cancelForLayerChange()
                    overlayView.cancelEraserPreview()
                    // 静止选区跟随分栏投影。操作手柄中的临时变换不能跨分栏滚动提交。
                    if overlayView.isTransformingLasso { overlayView.clearLassoSelection() }
                }
                syncScrollLayout()
                if scrollLayout.hasAnchors {
                    applyCurrentTransformToAllLayers()
                } else {
                    handleNativeScrollViewGeometryDidChange()
                }
                scheduleInnerScrollExternalSettle()
            } else {
                // 同页的 resize / ready 也可能来自捏合。不要重画整页，更不能重置选区。
                handleNativeScrollViewGeometryDidChange()
            }
        }

        refreshProjectionLayout()
        if isPresentingExternal {
            triggerExternalMirrorRefresh(needsWebCapture: true, needsFullInkRedraw: true)
        }
        pushObservedStateToController()
    }

    private func decodeBridgeMessage(from body: Any) -> HTMLBridgeMessage? {
        if let jsonString = body as? String {
            return try? HTMLBridgeMessage.decode(fromJSONString: jsonString)
        }
        guard JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }
        return try? HTMLBridgeMessage.decode(from: data)
    }

    // MARK: - 图层加载、坐标矩阵同步与持久化

    private func loadActiveLayerIntoCanvas() {
        if isPresentingExternal { ExternalDisplay.shared.inkOverlay(for: self)?.reset() }
        invalidateCachedLiveVoiceDOMContext()
        controller.dismissRadialPalette()
        if !controller.aiCoordinator.isNavigatingToAnchor {
            controller.aiCoordinator.clearResult()
        }
        // 切换章节或切入/退出网页悬浮卡片（modal:...）图层时立即清理残留套索框与未提交预览
        pencilCaptureRecognizer.cancelForLayerChange()
        overlayView.cancelEraserPreview()
        overlayView.clearLassoSelection()
        var layer = anchorEngine.currentEditingLayer
        let key = layer.sceneKey
        let itemID = controller.item.id
        let disk = controller.store.inspectSceneFiles(itemID: itemID, sceneKey: key)
        if loadedSceneRevisions[key] == nil {
            loadedSceneRevisions[key] = disk.revision
            if disk.revision > 0, layer.isEmpty, !dirtySceneKeys.contains(key) {
                layer = controller.store.loadSceneLayer(itemID: itemID, sceneKey: key)
                replaceLayerInAnchorEngine(layer)
            }
        }
        var damaged = disk.needsBackup
        if !layer.drawingData.isEmpty, let decoded = try? PKDrawing(data: layer.drawingData) {
            currentContentDrawing = decoded
        } else {
            if !layer.drawingData.isEmpty {
                damaged = true
                controller.store.noteUnreadableDrawing(itemID: itemID, sceneKey: key)
                // 仅修复内存中的不可读字段。用户实际编辑后，原字节先备份再提交。
                layer.drawingData = Data()
                replaceLayerInAnchorEngine(layer)
            }
            currentContentDrawing = PKDrawing()
        }
        controller.setDamageNotice(damaged, for: key)
        selectedImageID = nil
        isCroppingSelectedImage = false
        activeImageTransform = nil
        currentCanvasImages = loadCanvasImagesFromDisk(sceneKey: key)
        scrollLayout = CoursewareScrollLayout(regions: activeRegions, drawing: currentContentDrawing, stored: layer.scrollAnchors)
        lastPresentedHTMLSnapshot = nil
        cachedExternalWebBackdrop = nil
        cachedExternalInkLayer = nil
        externalMirrorNeedsWebCapture = true
        externalMirrorNeedsComposite = true
        externalMirrorInkNeedsFullRedraw = true
        syncScrollLayout()
        applyCurrentTransformToAllLayers()
        pushObservedStateToController()
    }

    private nonisolated static func dispatchMainSync(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                body()
            }
        } else {
            Task { @MainActor in
                body()
            }
        }
    }

    /// 缩放和偏移都从 WKWebView 局部坐标换到写作画布。桥接的容器框已经是文档 CSS 坐标，
    /// 高度或方向变化后即使仍在捏合倍率下，也要使用当前布局的框；在弹性回弹或动画缩放期间读取呈现层，杜绝整页笔迹瞬移脱锚。
    private func effectiveAnchorTransform() -> InkAnchorTransform {
        let viewportBounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        guard let webView else {
            return InkAnchorEngine.computeNativeWebViewTransform(
                viewport: anchorEngine.viewportState,
                isGlobalBlackboard: anchorEngine.document.isGlobalBlackboardActive,
                nativeZoomScale: 1,
                nativeContentOffset: .zero,
                cachedBaseContainerRect: nil,
                viewportBounds: viewportBounds
            )
        }
        let scroll = webView.scrollView
        let captured = HTMLCoursewareNativeZoomResolver.captureSnapshot(
            scrollView: scroll,
            webView: webView,
            cachedZoomView: cachedWebZoomView
        )
        if let zoomView = captured.resolvedZoomView, zoomView !== cachedWebZoomView {
            cachedWebZoomView = zoomView
        }
        let resolved = HTMLCoursewareNativeZoomResolver.resolve(snapshot: captured.snapshot)
        return InkAnchorEngine.computeNativeWebViewTransform(
            viewport: anchorEngine.viewportState,
            isGlobalBlackboard: anchorEngine.document.isGlobalBlackboardActive,
            nativeZoomScale: resolved.nativeZoomScale,
            nativeContentOffset: resolved.nativeContentOffset,
            cachedBaseContainerRect: nil,
            viewportBounds: viewportBounds
        )
    }

    private var hasActiveWebScrollLayerAnimation: Bool {
        guard let webView else { return false }
        let scroll = webView.scrollView
        if scroll.isZoomBouncing { return true }
        if HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: scroll.layer) { return true }
        if let zoomView = HTMLCoursewareNativeZoomResolver.resolveZoomView(
            in: scroll,
            webView: webView,
            cachedZoomView: cachedWebZoomView
        ) {
            if zoomView !== cachedWebZoomView { cachedWebZoomView = zoomView }
            if HTMLCoursewareNativeZoomResolver.hasGeometryAnimation(on: zoomView.layer) {
                return true
            }
        }
        return false
    }

    private func syncInkUpdateLinkMode() {
        #if !targetEnvironment(macCatalyst)
        guard isViewLoaded, webView != nil else { return }
        let needsContinuous = isViewCurrentlyVisible && (isPinchingWebPage || hasActiveWebScrollLayerAnimation)
        if inkUpdateLink?.requiresContinuousUpdates != needsContinuous {
            inkUpdateLink?.requiresContinuousUpdates = needsContinuous
        }
        #endif
    }

    private var isPinchingWebPage: Bool {
        let scroll = webView.scrollView
        let state = scroll.pinchGestureRecognizer?.state
        return scroll.isZooming || scroll.isZoomBouncing || state == .began || state == .changed
    }

    /// 交互时将现有墨迹映射到网页当前视口，手势结束后再按最终倍率重绘。
    private func handleNativeScrollViewGeometryDidChange() {
        guard isViewLoaded, webView != nil else { return }
        syncInkUpdateLinkMode()
        let transform = effectiveAnchorTransform()
        // 同一帧可能同时收到手势、KVO、JS 和 UIUpdateLink 通知。比较原始值，
        // 避免图层内部转换的舍入误差导致反复推迟高清重绘。
        guard overlayView.anchorTransform != transform else { return }
        let target = transform.contentToScreen

        let det = lastRenderedTransform.a * lastRenderedTransform.d - lastRenderedTransform.b * lastRenderedTransform.c
        let delta: CGAffineTransform = target != lastRenderedTransform && abs(det) > 1e-6
            ? lastRenderedTransform.inverted().concatenating(target)
            : .identity
        if target != lastRenderedTransform { controller.aiCoordinator.invalidatePendingViewport() }
        let animating = isPinchingWebPage || hasActiveWebScrollLayerAnimation
        let scaling = animating || abs(delta.a - 1) > 0.0001

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inkCanvasView.layer.setAffineTransform(delta)
        if scaling {
            inkCanvasView.revealInkDuringZoom(
                displayedDrawing, transform: lastRenderedTransform, delta: delta,
                minimumScale: webView.scrollView.minimumZoomScale * webView.transform.a
            )
        }
        applyCanvasClipMask(transform)
        CATransaction.commit()

        overlayView.updateAnchorTransform(transform)
        let layer = anchorEngine.currentEditingLayer
        if !layer.pinnedAICards.isEmpty {
            pinnedCardLayerView.syncCards(layer.pinnedAICards, transform: transform)
        }
        pinnedCardLayerView.applyClipMask(transform.visibleContainerClipRect, isGlobalBlackboard: transform.isGlobalBlackboard)
        imageLayerView.updateTransform(transform, scrollLayout: scrollLayout)
        syncSelectedImageOverlayAndController()

        if target != lastRenderedTransform || inkCanvasView.layer.affineTransform() != .identity {
            let exposedTileThreshold: CGFloat = 240.0
            let exceededExposedThreshold = abs(delta.tx) > exposedTileThreshold || abs(delta.ty) > exposedTileThreshold

            // 围绕手指放大或弹性回弹动画期间保持 GPU 变换跟踪。只有纯平移才按距离触发同步重绘。
            if !scaling && exceededExposedThreshold {
                commitCrispVectorCanvas(drawing: displayedDrawing, transform: transform)
            } else {
                scheduleVectorCanvasSettle()
            }
        }

        if isPresentingExternal {
            // 120Hz 零延迟实时同步外屏视口（手指拖动、惯性滑行与捏合缩放期间均立即跟滑，不等手停），并并发刷新高清网页像素帧。
            syncLiveExternalViewportIfPresenting(transform: transform)
            refreshProjectionLayout()
            triggerExternalMirrorRefresh()
        }
    }

    private func scheduleInnerScrollExternalSettle() {
        innerScrollSettleWorkItem?.cancel()
        guard isPresentingExternal else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isPresentingExternal else { return }
            self.innerScrollSettleWorkItem = nil
            self.triggerExternalMirrorRefresh()
        }
        innerScrollSettleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func scheduleVectorCanvasSettle() {
        vectorSettleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isViewLoaded, self.webView != nil else { return }
            self.syncInkUpdateLinkMode()
            if self.isPinchingWebPage
                || self.hasActiveWebScrollLayerAnimation
                || self.webView.scrollView.isDragging
                || self.webView.scrollView.isDecelerating {
                self.scheduleVectorCanvasSettle()
                return
            }
            let transform = self.effectiveAnchorTransform()
            self.commitCrispVectorCanvas(drawing: self.displayedDrawing, transform: transform)
            self.overlayView.updateAnchorTransform(transform)
            let layer = self.anchorEngine.currentEditingLayer
            if !layer.pinnedAICards.isEmpty {
                self.pinnedCardLayerView.syncCards(layer.pinnedAICards, transform: transform)
            }
            self.pinnedCardLayerView.applyClipMask(transform.visibleContainerClipRect, isGlobalBlackboard: transform.isGlobalBlackboard)
            self.syncInkUpdateLinkMode()
            if self.isPresentingExternal {
                self.refreshProjectionLayout()
                self.triggerExternalMirrorRefresh()
            }
        }
        vectorSettleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(60), execute: item)
    }

    /// 静止/落笔前高清矢量重绘：归零 GPU 增量矩阵，按最新 `contentToScreen` 使用单引擎 `UnifiedInkCanvasView` 视口裁剪高清重绘。
    private func commitCrispVectorCanvas(
        drawing contentDrawing: PKDrawing,
        transform: InkAnchorTransform
    ) {
        vectorSettleWorkItem?.cancel()
        vectorSettleWorkItem = nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        inkCanvasView.layer.setAffineTransform(.identity)
        inkCanvasView.layer.position = .zero
        inkCanvasView.bounds = canvasClipContainerView.bounds
        inkCanvasView.renderFullDrawing(contentDrawing, transform: transform.contentToScreen)
        lastRenderedTransform = transform.contentToScreen
        applyCanvasClipMask(transform)
        CATransaction.commit()
    }

    private func applyCanvasClipMask(_ transform: InkAnchorTransform) {
        if transform.isGlobalBlackboard || transform.visibleContainerClipRect.isEmpty {
            canvasClipContainerView.layer.mask = nil
            return
        }
        let maskLayer = (canvasClipContainerView.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        maskLayer.path = UIBezierPath(rect: transform.visibleContainerClipRect).cgPath
        if canvasClipContainerView.layer.mask !== maskLayer {
            canvasClipContainerView.layer.mask = maskLayer
        }
    }

    private func applyCurrentTransformToAllLayers(viewportOnly: Bool = false) {
        let transform = effectiveAnchorTransform()
        if transform.contentToScreen != lastRenderedTransform { controller.aiCoordinator.invalidatePendingViewport() }
        let layer = anchorEngine.currentEditingLayer

        if viewportOnly {
            overlayView.updateAnchorTransform(transform)
        } else {
            // Clear old editing previews before rendering the next layer.
            overlayView.syncLayerState(
                drawing: projectedDrawing,
                tapes: layer.tapes,
                textBoxes: layer.textBoxes,
                stickyNotes: layer.stickyNotes,
                transform: transform
            )
        }
        commitCrispVectorCanvas(drawing: displayedDrawing, transform: transform)
        pinnedCardLayerView.syncCards(layer.pinnedAICards, transform: transform)
        pinnedCardLayerView.applyClipMask(transform.visibleContainerClipRect, isGlobalBlackboard: transform.isGlobalBlackboard)
        syncCanvasImageLayer(transform: transform)
        syncSelectedImageOverlayAndController()
    }

    private func renderContentDrawingToPKCanvas(
        _ contentDrawing: PKDrawing,
        transform: InkAnchorTransform? = nil
    ) {
        let activeTransform = transform ?? effectiveAnchorTransform()
        commitCrispVectorCanvas(drawing: contentDrawing, transform: activeTransform)
    }

    /// 局部脏矩形实时瓦片重绘（部分擦除与套索实时拖动/缩放 <0.5ms）。
    private func renderDirtyDrawingPreview(_ previewDrawing: PKDrawing, dirtyScreenRect: CGRect) {
        let transform = effectiveAnchorTransform()
        if inkCanvasView.layer.affineTransform() == .identity
            && lastRenderedTransform == transform.contentToScreen
            && inkCanvasView.matchesCurrentBounds
            && !dirtyScreenRect.isNull
            && !dirtyScreenRect.isEmpty {
            inkCanvasView.renderDirtyRect(dirtyScreenRect, drawing: previewDrawing, transform: transform.contentToScreen)
        } else {
            commitCrispVectorCanvas(drawing: previewDrawing, transform: transform)
        }
    }

    private func setupBackgroundFlushObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        backgroundObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.pencilCaptureRecognizer.cancelForLayerChange()
                    self.persistActiveLayerIfDirty(immediately: true)
                    if !self.dirtySceneKeys.isEmpty {
                        self.persistAllOtherDirtyLayersImmediately()
                    }
                }
            }
        }
    }

    /// 将尚未序列化的 `currentContentDrawing` 同步冲刷进 `anchorEngine`（所有持久化边界前必调，确保零笔迹丢失）。
    private func flushPendingDrawingDataIntoEngineIfNeeded() {
        drawingDataFlushWorkItem?.cancel()
        drawingDataFlushWorkItem = nil
        backgroundDrawingPersistTask?.cancel()
        backgroundDrawingPersistTask = nil
        guard isDrawingDataDirty else { return }
        isDrawingDataDirty = false
        anchorEngine.updateDrawingData(currentContentDrawing.dataRepresentation())
        persistScrollAnchors()
    }

    /// 350ms 防抖后台序列化与落盘调度：将 `PKDrawing.dataRepresentation()` 卸载至 `.utility` 后台线程，
    /// 彻底消除笔迹增多后停笔 350ms 瞬间的 10–40ms 主线程序列化卡顿，同时以 `localMutationCounters` 防过期覆写。
    private func scheduleDebouncedDrawingPersist() {
        drawingDataFlushWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.drawingDataFlushWorkItem = nil
            self.persistActiveLayerDrawingInBackgroundIfDirty()
        }
        drawingDataFlushWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350), execute: work)
    }

    private func persistActiveLayerDrawingInBackgroundIfDirty() {
        let activeKey = anchorEngine.currentEditingLayer.sceneKey
        guard dirtySceneKeys.contains(activeKey) else { return }
        guard isDrawingDataDirty else {
            persistActiveLayerIfDirty(immediately: false)
            return
        }
        let drawingSnapshot = currentContentDrawing
        let mutationToken = localMutationCounters[activeKey, default: 0]
        backgroundDrawingPersistTask?.cancel()
        backgroundDrawingPersistTask = Task { [weak self] in
            let encoded = await Task.detached(priority: .utility) {
                drawingSnapshot.dataRepresentation()
            }.value
            guard !Task.isCancelled, let self else { return }
            guard self.anchorEngine.currentEditingLayer.sceneKey == activeKey,
                  self.localMutationCounters[activeKey, default: 0] == mutationToken else { return }
            self.isDrawingDataDirty = false
            self.anchorEngine.updateDrawingData(encoded)
            self.persistScrollAnchors()
            let activeLayer = self.anchorEngine.currentEditingLayer
            self.persistLayerIfDirty(activeLayer, immediately: false)
        }
    }

    private func markActiveLayerDirty() {
        lockReferenceViewportWidthOnAnnotationIfNeeded()
        let key = anchorEngine.currentEditingLayer.sceneKey
        dirtySceneKeys.insert(key)
        localMutationCounters[key, default: 0] += 1
    }

    private func persistActiveLayerIfDirty(immediately: Bool = false) {
        let activeKey = anchorEngine.currentEditingLayer.sceneKey
        guard dirtySceneKeys.contains(activeKey) else { return }
        flushPendingDrawingDataIntoEngineIfNeeded()
        let activeLayer = anchorEngine.currentEditingLayer
        persistLayerIfDirty(activeLayer, immediately: immediately)
    }

    private func persistAllOtherDirtyLayersImmediately() {
        let keys = Array(dirtySceneKeys)
        for key in keys where key != anchorEngine.currentEditingLayer.sceneKey {
            if key == HTMLCoursewareDocument.globalBlackboardSceneKey {
                persistLayerIfDirty(anchorEngine.document.globalBlackboardLayer, immediately: true)
            } else if let layer = anchorEngine.layer(for: key) {
                persistLayerIfDirty(layer, immediately: true)
            }
        }
    }

    private func persistLayerIfDirty(_ layer: HTMLSceneLayerState, immediately: Bool) {
        let key = layer.sceneKey
        guard dirtySceneKeys.contains(key) else { return }
        let mutationToken = localMutationCounters[key, default: 0]
        let baseRevision = loadedSceneRevisions[key]
            ?? controller.store.sceneLayerRevision(itemID: controller.item.id, sceneKey: key)

        _ = controller.store.saveSceneLayer(
            layer,
            for: controller.item.id,
            expectedBaseRevision: baseRevision,
            editorSessionID: editorSessionID,
            immediately: immediately
        ) { [weak self] result in
            guard let self else { return }
            switch result.status {
            case .saved:
                self.loadedSceneRevisions[key] = result.savedRevision
                self.controller.setDamageNotice(false, for: key)
                if self.localMutationCounters[key, default: 0] == mutationToken {
                    self.controller.setSaveErrorNotice(nil, for: key)
                    self.dirtySceneKeys.remove(key)
                }
            case .conflict:
                // 冲突发生时不推进本窗口基准版本，确保后续编辑仍写冲突备份而不会静默覆盖另一窗口的新稿
                if self.localMutationCounters[key, default: 0] == mutationToken {
                    self.controller.setSaveErrorNotice(nil, for: key)
                    self.dirtySceneKeys.remove(key)
                    self.controller.setConflictNotice(SceneLayerConflict(sceneKey: key, mutation: mutationToken))
                }
            case .failed:
                // 写入失败严禁清除脏标记，也不推进版本号，通知 UI 提示用户重试保存
                self.controller.setSaveErrorNotice(result.errorMessage ?? "保存笔迹失败，请检查存储空间后重试。", for: key)
            }
            self.pushObservedStateToController()
        }
    }

    func retrySaveActiveLayer() {
        _ = flushEdits()
    }

    fileprivate func flushEdits() -> Bool {
        persistActiveLayerIfDirty(immediately: true)
        if !dirtySceneKeys.isEmpty {
            persistAllOtherDirtyLayersImmediately()
        }
        pushObservedStateToController()
        return dirtySceneKeys.isEmpty && !isDrawingDataDirty && !pencilCaptureRecognizer.isPencilTouching
    }

    /// 供导出器读取已同步的活页 WebView、多章节文档与当前活动画布笔迹，确保未防抖落墨不丢失。
    func captureExportContext() -> (
        webView: WKWebView?,
        document: HTMLCoursewareDocument,
        activeDrawing: PKDrawing,
        activeSceneKey: String,
        scrollLayout: CoursewareScrollLayout
    ) {
        _ = flushEdits()
        let activeKey = anchorEngine.activeEditingLayerKey
        let displayed = displayedDrawing(in: scrollLayout)
        return (
            webView: webView,
            document: anchorEngine.document,
            activeDrawing: displayed,
            activeSceneKey: activeKey,
            scrollLayout: scrollLayout
        )
    }

    // MARK: - 撤销 / 重做与笔迹提交

    private func commitDrawingChange(
        _ newDrawing: PKDrawing,
        actionName: String,
        reanchorIndices: Set<Int> = []
    ) {
        let previousDrawing = currentContentDrawing
        let previousAnchors = scrollLayout.strokeAnchorSnapshot
        scrollLayout.clearPreviewUnclipped()
        if !reanchorIndices.isEmpty {
            let allStrokes = newDrawing.strokes
            let movedStrokes = reanchorIndices.sorted().compactMap { allStrokes.indices.contains($0) ? allStrokes[$0] : nil }
            scrollLayout.reanchor(movedStrokes)
        }
        let nextAnchors = scrollLayout.strokeAnchorSnapshot
        let storedDrawing = scrollLayout.stored(newDrawing)
        syncScrollLayout()
        canvasUndoManager.withInkUndoStep {
            applyDrawingMutation(
                storedDrawing,
                targetAnchors: nextAnchors,
                undoTo: previousDrawing,
                undoAnchors: previousAnchors,
                actionName: actionName
            )
        }
    }

    /// 抬笔瞬间 O(1) 同帧增量提交：仅更新命中的 1~2 块 256×256pt 瓦片，零同步序列化卡顿（350ms 防抖合批落盘）。
    private func commitIncrementalStrokes(
        _ newStrokes: [PKStroke],
        fullDrawing: PKDrawing,
        actionName: String,
        cohesiveGroup: Bool = false
    ) {
        let previousDrawing = currentContentDrawing
        let previousAnchors = scrollLayout.strokeAnchorSnapshot
        if !scrollLayout.regions.isEmpty {
            scrollLayout.registerNew(newStrokes, cohesiveGroup: cohesiveGroup)
            syncScrollLayout()
        }
        let nextAnchors = scrollLayout.strokeAnchorSnapshot
        let storedDrawing = scrollLayout.hasInkAnchors ? PKDrawing(strokes: previousDrawing.strokes + newStrokes) : fullDrawing
        currentContentDrawing = storedDrawing
        isDrawingDataDirty = true

        let transform = effectiveAnchorTransform()
        let canAppend = inkCanvasView.layer.affineTransform() == .identity
            && lastRenderedTransform == transform.contentToScreen
            && (previousDrawing.strokes.isEmpty || inkCanvasView.matchesCurrentBounds)

        if canAppend {
            inkCanvasView.layer.position = .zero
            inkCanvasView.bounds = canvasClipContainerView.bounds
            inkCanvasView.appendStrokes(newStrokes, transform: transform.contentToScreen)
            lastRenderedTransform = transform.contentToScreen
            applyCanvasClipMask(transform)
        } else {
            commitCrispVectorCanvas(drawing: fullDrawing, transform: transform)
        }

        canvasUndoManager.withInkUndoStep {
            canvasUndoManager.registerUndo(withTarget: self) { target in
                target.applyDrawingMutation(
                    previousDrawing,
                    targetAnchors: previousAnchors,
                    undoTo: storedDrawing,
                    undoAnchors: nextAnchors,
                    actionName: actionName
                )
            }
            canvasUndoManager.setActionName(actionName)
        }

        markActiveLayerDirty()
        scheduleDebouncedDrawingPersist()
        externalMirrorLastWritingActivityAt = CACurrentMediaTime()
        // 纯增量笔迹提交：底页 HTML 未变化，严禁触发 WKWebView.takeSnapshot，仅走 $O(1)$ 笔迹增量合成！
        triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: false)
        pushObservedStateToController()
    }

    private func applyDrawingMutation(
        _ targetDrawing: PKDrawing,
        targetAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot,
        undoTo previousDrawing: PKDrawing,
        undoAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot,
        actionName: String
    ) {
        currentContentDrawing = targetDrawing
        scrollLayout.restoreStrokeAnchors(targetAnchors)
        syncScrollLayout()
        persistScrollAnchors()
        isDrawingDataDirty = true
        let transform = effectiveAnchorTransform()
        let visible = projectedDrawing
        renderContentDrawingToPKCanvas(visible, transform: transform)
        overlayView.syncLayerState(
            drawing: visible,
            tapes: anchorEngine.currentEditingLayer.tapes,
            textBoxes: anchorEngine.currentEditingLayer.textBoxes,
            stickyNotes: anchorEngine.currentEditingLayer.stickyNotes,
            transform: transform
        )

        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.applyDrawingMutation(
                previousDrawing,
                targetAnchors: undoAnchors,
                undoTo: targetDrawing,
                undoAnchors: targetAnchors,
                actionName: actionName
            )
        }
        canvasUndoManager.setActionName(actionName)

        markActiveLayerDirty()
        scheduleDebouncedDrawingPersist()
        triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: true)
        pushObservedStateToController()
    }

    func performUndo() {
        guard canvasUndoManager.canUndo else { return }
        canvasUndoManager.undo()
        pushObservedStateToController()
    }

    func performRedo() {
        guard canvasUndoManager.canRedo else { return }
        canvasUndoManager.redo()
        pushObservedStateToController()
    }

    func clearCurrentLayer() {
        flushPendingDrawingDataIntoEngineIfNeeded()
        let oldLayer = anchorEngine.currentEditingLayer
        let oldDrawing = currentContentDrawing
        let oldAnchors = scrollLayout.strokeAnchorSnapshot
        let emptyLayer = HTMLSceneLayerState(sceneKey: oldLayer.sceneKey)
        scrollLayout.clearPreviewUnclipped()
        let emptyAnchors = CoursewareScrollLayout(regions: activeRegions).strokeAnchorSnapshot
        applyFullLayerState(
            emptyLayer,
            drawing: PKDrawing(),
            anchors: emptyAnchors,
            undoLayer: oldLayer,
            undoDrawing: oldDrawing,
            undoAnchors: oldAnchors,
            actionName: "清空当前层"
        )
    }

    private func applyFullLayerState(
        _ nextLayer: HTMLSceneLayerState,
        drawing nextDrawing: PKDrawing,
        anchors nextAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot,
        undoLayer: HTMLSceneLayerState,
        undoDrawing: PKDrawing,
        undoAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot,
        actionName: String
    ) {
        drawingDataFlushWorkItem?.cancel()
        drawingDataFlushWorkItem = nil
        isDrawingDataDirty = false
        currentContentDrawing = nextDrawing
        scrollLayout.restoreStrokeAnchors(nextAnchors)
        syncScrollLayout()
        anchorEngine.clearCurrentLayer()
        anchorEngine.updateDrawingData(nextDrawing.dataRepresentation())
        for tape in nextLayer.tapes { anchorEngine.upsertTape(tape) }
        for box in nextLayer.textBoxes { anchorEngine.upsertTextBox(box) }
        for card in nextLayer.pinnedAICards { anchorEngine.upsertPinnedAICard(card) }
        for note in nextLayer.stickyNotes { anchorEngine.upsertStickyNote(note) }
        persistScrollAnchors()

        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.applyFullLayerState(
                undoLayer,
                drawing: undoDrawing,
                anchors: undoAnchors,
                undoLayer: nextLayer,
                undoDrawing: nextDrawing,
                undoAnchors: nextAnchors,
                actionName: actionName
            )
        }
        canvasUndoManager.setActionName(actionName)

        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty(immediately: true)
        triggerExternalMirrorRefresh(needsWebCapture: true, needsFullInkRedraw: true)
        pushObservedStateToController()
    }

    // MARK: - 胶带 / 文本框 / 固定 AI 卡片变更

    private func addTape(_ tape: TapeAnnotation) {
        scrollLayout.registerItem(tape.id, rect: tape.rect)
        syncScrollLayout()
        anchorEngine.upsertTape(tape)
        persistScrollAnchors()
        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.deleteTape(id: tape.id)
        }
        canvasUndoManager.setActionName("添加记忆胶带")
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    func createDefaultTape(atContentPoint point: CGPoint) {
        let rect = CGRect(x: point.x - 95, y: point.y - controller.tapeWidth * 0.5, width: 190, height: controller.tapeWidth)
        let tape = TapeAnnotation(rect: rect, style: controller.tapeStyle, isRevealed: false)
        addTape(tape)
    }

    private func toggleTape(id: UUID) {
        _ = anchorEngine.toggleTape(id: id)
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
    }

    private func deleteTape(id: UUID) {
        let removed = anchorEngine.currentEditingLayer.tapes.first(where: { $0.id == id })
        anchorEngine.removeTape(id: id)
        if let removed {
            canvasUndoManager.registerUndo(withTarget: self) { target in
                target.addTape(removed)
            }
            canvasUndoManager.setActionName("删除记忆胶带")
        }
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    func setAllTapesRevealed(_ revealed: Bool) {
        let tapes = anchorEngine.currentEditingLayer.tapes
        guard !tapes.isEmpty else { return }
        var didModify = false
        for var tape in tapes where tape.isRevealed != revealed {
            tape.isRevealed = revealed
            anchorEngine.upsertTape(tape)
            didModify = true
        }
        guard didModify else { return }
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
    }

    func createTextBox(atContentPoint point: CGPoint) {
        let rect = CGRect(x: max(12, point.x - 110), y: max(12, point.y - 42), width: 220, height: 86)
        let textBox = TextAnnotation(rect: rect, text: "", fontSize: 16, textColor: controller.brush.color)
        addTextBox(textBox, focusImmediately: true)
    }

    private func addTextBox(_ textBox: TextAnnotation, focusImmediately: Bool) {
        scrollLayout.registerItem(textBox.id, rect: textBox.rect)
        syncScrollLayout()
        anchorEngine.upsertTextBox(textBox)
        persistScrollAnchors()
        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.deleteTextBox(id: textBox.id)
        }
        canvasUndoManager.setActionName("新建文本框")
        applyCurrentTransformToAllLayers()
        if focusImmediately {
            overlayView.focusTextBox(id: textBox.id)
        }
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    private func updateTextBox(_ updated: TextAnnotation) {
        guard let previous = anchorEngine.currentEditingLayer.textBoxes.first(where: { $0.id == updated.id }),
              previous != updated else { return }
        // 撤销或重做时先结束输入，避免正在编辑的 UITextView 保留旧文本。
        if canvasUndoManager.isUndoing || canvasUndoManager.isRedoing {
            overlayView.endEditing(true)
        }
        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.updateTextBox(previous)
        }
        canvasUndoManager.setActionName(previous.text == updated.text ? "调整文本框" : "编辑文本")
        anchorEngine.upsertTextBox(updated)
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    private func deleteTextBox(id: UUID) {
        let removed = anchorEngine.currentEditingLayer.textBoxes.first(where: { $0.id == id })
        anchorEngine.removeTextBox(id: id)
        if let removed {
            canvasUndoManager.registerUndo(withTarget: self) { target in
                target.addTextBox(removed, focusImmediately: false)
            }
            canvasUndoManager.setActionName("删除文本框")
        }
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    // MARK: - 可揭开纸质便签生命周期、手写笔迹追加与 Skydive 接口实现

    func createDefaultStickyNote(atContentPoint point: CGPoint) {
        let sz = StickyNoteAnnotation.defaultSize
        let rect = CGRect(x: max(12, point.x - sz.width * 0.5), y: max(12, point.y - sz.height * 0.35), width: sz.width, height: sz.height)
        let note = StickyNoteAnnotation(rect: rect, style: controller.stickyNoteStyle, author: .user)
        addStickyNote(note)
    }

    private func addStickyNote(_ note: StickyNoteAnnotation, actionName: String = "贴上便签") {
        scrollLayout.registerItem(note.id, rect: note.rect)
        syncScrollLayout()
        anchorEngine.upsertStickyNote(note)
        persistScrollAnchors()
        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.deleteStickyNote(id: note.id)
        }
        canvasUndoManager.setActionName(actionName)
        applyCurrentTransformToAllLayers()
        overlayView.bringStickyNoteToFront(id: note.id)
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    private func updateStickyNote(_ updated: StickyNoteAnnotation, actionName: String) {
        guard let previous = anchorEngine.currentEditingLayer.stickyNotes.first(where: { $0.id == updated.id }),
              previous != updated else { return }
        if canvasUndoManager.isUndoing || canvasUndoManager.isRedoing {
            overlayView.endEditing(true)
        }
        canvasUndoManager.registerUndo(withTarget: self) { target in
            target.updateStickyNote(previous, actionName: actionName)
        }
        canvasUndoManager.setActionName(actionName)
        if previous.rect != updated.rect {
            scrollLayout.reanchorItem(updated.id, rect: updated.rect)
            syncScrollLayout()
            persistScrollAnchors()
        }
        anchorEngine.upsertStickyNote(updated)
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    private func deleteStickyNote(id: UUID) {
        let removed = anchorEngine.currentEditingLayer.stickyNotes.first(where: { $0.id == id })
        scrollLayout.unregisterItem(id)
        syncScrollLayout()
        anchorEngine.removeStickyNote(id: id)
        persistScrollAnchors()
        if let removed {
            canvasUndoManager.registerUndo(withTarget: self) { target in
                target.addStickyNote(removed, actionName: "删除便签")
            }
            canvasUndoManager.setActionName("删除便签")
        }
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    private func bringStickyNoteToFront(id: UUID) {
        overlayView.bringStickyNoteToFront(id: id)
    }

    @discardableResult
    func createStickyNote(
        inViewportRect viewportRect: CGRect,
        title: String? = nil,
        style: StickyNotePaperStyle = .warmButter,
        typedText: String = "",
        author: StickyNoteAuthor = .skydive,
        initialLocalStrokes: [PKStroke] = [],
        autoExpandHeight: Bool = true
    ) -> UUID? {
        guard isViewLoaded else { return nil }
        let transform = effectiveAnchorTransform()
        let scale = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        let viewportH = max(workspaceContainerView.bounds.height, 360.0)
        let maxVisibleScreenH = min(
            viewportH * StickyNoteCardView.maxAutoExpandedViewportRatio,
            StickyNoteCardView.maxAutoExpandedVisibleHeight
        )
        let maxAutoContentH = min(
            StickyNoteAnnotation.maxHeight,
            max(StickyNoteAnnotation.minSize.height, maxVisibleScreenH / scale)
        )
        let contentRectRaw = viewportRect.applying(transform.screenToContent)
        var targetWidth = min(max(contentRectRaw.width, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth)
        var targetHeight = min(max(contentRectRaw.height, StickyNoteAnnotation.minSize.height), maxAutoContentH)

        var drawingData = Data()
        let effectiveHeaderH = max(StickyNoteAnnotation.headerHeight, StickyNoteCardView.visualHeaderHeightBase)
        if !initialLocalStrokes.isEmpty {
            let drawing = PKDrawing(strokes: initialLocalStrokes)
            drawingData = drawing.dataRepresentation()
            if autoExpandHeight {
                let bounds = drawing.bounds
                if !bounds.isNull && !bounds.isEmpty {
                    let requiredH = bounds.maxY + effectiveHeaderH + 24.0
                    targetHeight = min(max(targetHeight, requiredH), maxAutoContentH)
                    let requiredW = bounds.maxX + 20.0
                    targetWidth = min(max(targetWidth, requiredW), StickyNoteAnnotation.maxWidth)
                }
            }
        }

        var contentRect = CGRect(
            x: contentRectRaw.origin.x,
            y: contentRectRaw.origin.y,
            width: targetWidth,
            height: targetHeight
        )
        // 检查当前可视区水平与垂直安全边界（含活跃滚动容器裁切框），杜绝便签左边沿被视口或容器遮罩切掉首列文字，也防右下角折角出屏
        let viewportW = max(workspaceContainerView.bounds.width, 320.0)
        let activeClip = (!transform.isGlobalBlackboard && !transform.visibleContainerClipRect.isEmpty)
            ? transform.visibleContainerClipRect
            : CGRect(x: 0, y: 0, width: viewportW, height: viewportH)
        let safeLeftX = max(12.0, activeClip.minX + 8.0)
        let safeRightX = min(viewportW - 12.0, activeClip.maxX - 8.0)
        let safeBottomY = min(viewportH - 18.0, activeClip.maxY - 12.0)
        let safeTopY = max(12.0, activeClip.minY + 8.0)
        var projectedScreen = contentRect.applying(transform.contentToScreen)
        if projectedScreen.maxX > safeRightX {
            let shiftLeft = min(projectedScreen.maxX - safeRightX, max(0, projectedScreen.minX - safeLeftX))
            if shiftLeft > 0.5 {
                contentRect.origin.x -= shiftLeft / scale
                projectedScreen = contentRect.applying(transform.contentToScreen)
            }
        }
        if projectedScreen.minX < safeLeftX {
            let shiftRight = safeLeftX - projectedScreen.minX
            if shiftRight > 0.5 {
                contentRect.origin.x += shiftRight / scale
                projectedScreen = contentRect.applying(transform.contentToScreen)
            }
        }
        if projectedScreen.maxY > safeBottomY {
            let shiftUp = min(projectedScreen.maxY - safeBottomY, max(0, projectedScreen.minY - safeTopY))
            if shiftUp > 0.5 {
                contentRect.origin.y -= shiftUp / scale
            }
        }
        let note = StickyNoteAnnotation(
            rect: contentRect,
            style: style,
            title: title,
            typedText: typedText,
            drawingData: drawingData,
            isPeeled: false,
            author: author
        )
        // 多个工具调用可能在同一轮主线程事件里完成，每次创建与补图仍是独立的撤销步骤。
        canvasUndoManager.withInkUndoStep {
            addStickyNote(note, actionName: author == .skydive ? "AI 贴便签" : "贴上便签")
        }
        return note.id
    }

    @discardableResult
    func appendStrokesToStickyNote(
        _ strokes: [PKStroke],
        stickyNoteID: UUID? = nil,
        coordinateSpace: StickyNoteStrokeCoordinateSpace = .localBody,
        autoExpandHeight: Bool = true,
        actionName: String = "AI 便签书写"
    ) -> Bool {
        guard !strokes.isEmpty else { return false }
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        let targetNote: StickyNoteAnnotation?
        if let id = stickyNoteID {
            targetNote = notes.first(where: { $0.id == id })
        } else {
            targetNote = notes.last
        }
        guard var note = targetNote else { return false }

        let transform = effectiveAnchorTransform()
        let localStrokes: [PKStroke]
        switch coordinateSpace {
        case .localBody:
            localStrokes = strokes
        case .viewport:
            let noteScreenRect = scrollLayout.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
            let scale = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
            let headerScreenH = StickyNoteCardView.resolvedHeaderHeight(forCardHeight: noteScreenRect.height, scale: scale)
            let bodyScreenOrigin = CGPoint(x: noteScreenRect.minX, y: noteScreenRect.minY + headerScreenH)
            let invScale = 1.0 / scale
            let toLocal = CGAffineTransform(translationX: -bodyScreenOrigin.x, y: -bodyScreenOrigin.y)
                .concatenating(CGAffineTransform(scaleX: invScale, y: invScale))
            localStrokes = strokes.map { stroke in
                var copy = stroke
                copy.transform = stroke.transform.concatenating(toLocal)
                return copy
            }
        }

        let existing = (try? PKDrawing(data: note.drawingData)) ?? PKDrawing()
        let merged = PKDrawing(strokes: existing.strokes + localStrokes)
        note.drawingData = merged.dataRepresentation()
        if note.isPeeled {
            // 追加书写时自动展开便签让用户看到实时推导过程
            note.isPeeled = false
        }
        if autoExpandHeight {
            let bounds = merged.bounds
            if !bounds.isNull && !bounds.isEmpty {
                let effectiveHeaderH = max(StickyNoteAnnotation.headerHeight, StickyNoteCardView.visualHeaderHeightBase)
                let scale = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
                let viewportH = max(workspaceContainerView.bounds.height, 360.0)
                let maxVisibleScreenH = min(
                    viewportH * StickyNoteCardView.maxAutoExpandedViewportRatio,
                    StickyNoteCardView.maxAutoExpandedVisibleHeight
                )
                let maxAutoContentH = min(
                    StickyNoteAnnotation.maxHeight,
                    max(StickyNoteAnnotation.minSize.height, maxVisibleScreenH / scale)
                )
                let neededH = bounds.maxY + effectiveHeaderH + 24.0
                if neededH > note.rect.height {
                    note.rect.size.height = min(neededH, max(note.rect.height, maxAutoContentH))
                }
                let neededW = bounds.maxX + 20.0
                if neededW > note.rect.width {
                    note.rect.size.width = min(neededW, StickyNoteAnnotation.maxWidth)
                }
                // 防止自动撑高/展宽后便签左/右/底边越出当前可视区或容器裁切框；超出可视高度的内容交由便签内部纵向滚动浏览
                let viewportW = max(workspaceContainerView.bounds.width, 320.0)
                let activeClip = (!transform.isGlobalBlackboard && !transform.visibleContainerClipRect.isEmpty)
                    ? transform.visibleContainerClipRect
                    : CGRect(x: 0, y: 0, width: viewportW, height: viewportH)
                let safeLeftX = max(12.0, activeClip.minX + 8.0)
                let safeRightX = min(viewportW - 12.0, activeClip.maxX - 8.0)
                let safeBottomY = min(viewportH - 18.0, activeClip.maxY - 12.0)
                let safeTopY = max(12.0, activeClip.minY + 8.0)
                var projectedScreen = scrollLayout.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
                if projectedScreen.maxX > safeRightX {
                    let shiftLeft = min(projectedScreen.maxX - safeRightX, max(0, projectedScreen.minX - safeLeftX))
                    if shiftLeft > 0.5 {
                        note.rect.origin.x -= shiftLeft / scale
                        projectedScreen = scrollLayout.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
                    }
                }
                if projectedScreen.minX < safeLeftX {
                    let shiftRight = safeLeftX - projectedScreen.minX
                    if shiftRight > 0.5 {
                        note.rect.origin.x += shiftRight / scale
                        projectedScreen = scrollLayout.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
                    }
                }
                if projectedScreen.maxY > safeBottomY {
                    let shiftUp = min(projectedScreen.maxY - safeBottomY, max(0, projectedScreen.minY - safeTopY))
                    if shiftUp > 0.5 {
                        note.rect.origin.y -= shiftUp / scale
                    }
                }
            }
        }
        note.updatedAt = Date()
        canvasUndoManager.withInkUndoStep {
            updateStickyNote(note, actionName: actionName)
        }
        overlayView.bringStickyNoteToFront(id: note.id)
        return true
    }

    @discardableResult
    func setStickyNotePeeled(_ peeled: Bool, id stickyNoteID: UUID? = nil) -> Bool? {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        let target = stickyNoteID.flatMap { id in notes.first(where: { $0.id == id }) } ?? notes.last
        guard var note = target else { return nil }
        if note.isPeeled == peeled {
            return peeled
        }
        note.isPeeled = peeled
        note.updatedAt = Date()
        updateStickyNote(note, actionName: peeled ? "揭开便签" : "盖回便签")
        return peeled
    }

    @discardableResult
    func toggleStickyNotePeeled(id stickyNoteID: UUID? = nil) -> Bool? {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        let target = stickyNoteID.flatMap { id in notes.first(where: { $0.id == id }) } ?? notes.last
        guard let note = target else { return nil }
        return setStickyNotePeeled(!note.isPeeled, id: note.id)
    }

    func setAllStickyNotesPeeled(_ peeled: Bool) {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        guard !notes.isEmpty else { return }
        var didModify = false
        for var note in notes where note.isPeeled != peeled {
            note.isPeeled = peeled
            note.updatedAt = Date()
            anchorEngine.upsertStickyNote(note)
            didModify = true
        }
        guard didModify else { return }
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
        pushObservedStateToController()
    }

    func stickyNote(id stickyNoteID: UUID? = nil) -> StickyNoteAnnotation? {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        if let id = stickyNoteID {
            return notes.first(where: { $0.id == id })
        }
        return notes.last
    }

    func visibleStickyNotesInViewport() -> [StickyNoteViewportSummary] {
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else { return [] }
        let transform = effectiveAnchorTransform()
        let scale = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        return notes.compactMap { note in
            let fullScreen = scrollLayout.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
            let visibleRect: CGRect
            if note.isPeeled {
                let stripH = StickyNoteCardView.resolvedPeeledStripHeight(scale: scale)
                visibleRect = CGRect(x: fullScreen.minX, y: fullScreen.minY, width: fullScreen.width, height: stripH)
            } else {
                visibleRect = fullScreen
            }
            guard visibleRect.intersects(bounds) else { return nil }
            let drawing = (try? PKDrawing(data: note.drawingData)) ?? PKDrawing()
            let inkMaxY: CGFloat = (!drawing.bounds.isNull && !drawing.bounds.isEmpty) ? drawing.bounds.maxY : 0
            let norm = CGRect(
                x: min(max(visibleRect.minX / bounds.width, 0), 1),
                y: min(max(visibleRect.minY / bounds.height, 0), 1),
                width: min(max(visibleRect.width / bounds.width, 0), 1),
                height: min(max(visibleRect.height / bounds.height, 0), 1)
            )
            return StickyNoteViewportSummary(
                id: note.id,
                title: note.displayTitle,
                style: note.style,
                isPeeled: note.isPeeled,
                author: note.author,
                normalizedRect: norm,
                viewportRect: visibleRect,
                writableSize: note.writableSize,
                contentInkMaxY: inkMaxY,
                hasInk: !drawing.strokes.isEmpty,
                typedTextPreview: String(note.typedText.prefix(64))
            )
        }
    }

    func upsertPinnedAICard(_ card: PinnedAICard) {
        scrollLayout.registerItem(card.id, rect: card.rect)
        syncScrollLayout()
        anchorEngine.upsertPinnedAICard(card)
        persistScrollAnchors()
        applyCurrentTransformToAllLayers()
        pinnedCardLayerView.bringCardToFront(id: card.id)
        markActiveLayerDirty()
        persistActiveLayerIfDirty(immediately: true)
        triggerExternalMirrorRefresh()
    }

    func removePinnedAICard(id: UUID) {
        anchorEngine.removePinnedAICard(id: id)
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty(immediately: true)
        triggerExternalMirrorRefresh()
    }

    func bringPinnedAICardToFront(id: UUID) {
        pinnedCardLayerView.bringCardToFront(id: id)
    }

    private func updatePinnedCardFrame(id: UUID, screenRect: CGRect) {
        guard var card = anchorEngine.currentEditingLayer.pinnedAICards.first(where: { $0.id == id }) else { return }
        card.rect = scrollLayout.stored(screenRect.applying(effectiveAnchorTransform().screenToContent), id: id)
        anchorEngine.upsertPinnedAICard(card)
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
    }

    private func togglePinnedCardCollapse(id: UUID) {
        guard var card = anchorEngine.currentEditingLayer.pinnedAICards.first(where: { $0.id == id }) else { return }
        card.isCollapsed.toggle()
        anchorEngine.upsertPinnedAICard(card)
        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh()
    }

    /// 持久化独立交互式函数图/SVG 卡片的实时参数滑块状态（走 350ms 防抖磁盘写入，滑动零卡顿）。
    private func updatePinnedCardParameterValues(id: UUID, values: [String: Double]) {
        guard var card = anchorEngine.currentEditingLayer.pinnedAICards.first(where: { $0.id == id }) else { return }
        guard card.parameterValues != values else { return }
        card.parameterValues = values
        anchorEngine.upsertPinnedAICard(card)
        markActiveLayerDirty()
        persistActiveLayerIfDirty(immediately: false)
        triggerExternalMirrorRefresh()
    }

    // MARK: - 章节切换与全局悬浮黑板

    func toggleGlobalBlackboard() {
        persistActiveLayerIfDirty(immediately: true)
        _ = anchorEngine.toggleGlobalBlackboard()
        canvasUndoManager.removeAllActions()
        loadActiveLayerIntoCanvas()
        triggerExternalMirrorRefresh()
    }

    func switchScene(to sceneKey: String) {
        let trimmed = sceneKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetKey = trimmed.isEmpty ? HTMLCoursewareDocument.defaultSceneKey : trimmed
        if targetKey == anchorEngine.document.activeSceneKey && !anchorEngine.document.isGlobalBlackboardActive {
            return
        }
        persistActiveLayerIfDirty(immediately: true)
        let selectedLayer = anchorEngine.switchScene(to: targetKey)
        if targetKey.hasPrefix("draft:") {
            currentSceneTitle = targetKey.replacingOccurrences(of: "draft:", with: "")
        } else {
            currentSceneTitle = selectedLayer.sceneTitle ?? targetKey
        }
        canvasUndoManager.removeAllActions()
        loadActiveLayerIntoCanvas()
        triggerExternalMirrorRefresh()
    }

    /// 历史对话轮次点击锚点回跳：同时切换批注图层并尽力驱动网页回到对应幻灯片或 `#hash` 锚点。
    func navigateToSceneAnchor(sceneKey: String) {
        switchScene(to: sceneKey)
        guard webView != nil else { return }
        if sceneKey.hasPrefix("slide:") {
            let encodedID = String(sceneKey.dropFirst("slide:".count))
            let rawID = encodedID.removingPercentEncoding ?? encodedID
            let js = """
            (() => {
              const targetId = targetSlideId;
              const slides = [...document.querySelectorAll('.slide')];
              const idx = slides.findIndex(s => (s.dataset.slideIndex || s.dataset.slide || '').trim() === targetId);
              if (idx < 0) return false;
              const api = window.DeckAPI || window.__DECK__;
              const go = api?.goTo || api?.go;
              if (api && typeof go === 'function') {
                go.call(api, idx);
                return true;
              }
              return false;
            })();
            """
            webView.callAsyncJavaScript(js, arguments: ["targetSlideId": rawID], in: nil, in: .page) { _ in }
        } else if sceneKey.hasPrefix("hash:") {
            let base = String(sceneKey.dropFirst("hash:".count))
            let hashToken = base.components(separatedBy: "__").first ?? base
            let decodedHash = hashToken.removingPercentEncoding ?? hashToken
            let js = """
            (() => {
              if (hashValue) {
                window.location.hash = '#' + hashValue;
                const el = document.getElementById(hashValue);
                if (el && typeof el.scrollIntoView === 'function') {
                  el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                }
              }
            })();
            """
            webView.callAsyncJavaScript(js, arguments: ["hashValue": decodedHash], in: nil, in: .page) { _ in }
        }
    }

    // MARK: - 双向统一上下文抽取（同时供给页内识别 AI 与 HTML 开发工坊 AI）

    /// 抽取当前 HTML 课件视口的统一结构化上下文（HTML DOM + 无损 LaTeX + 交互态 + 纯笔迹 OCR + 圈画/箭头几何 + 空间对齐 `inkDomMatches`）。
    func extractUnifiedStructuredContext(
        captureViewportRect: CGRect?,
        includeOCR: Bool,
        includeShapes: Bool
    ) async -> String? {
        guard isViewLoaded, webView != nil else { return nil }
        let context = await buildUnifiedContext(
            captureViewportRect: captureViewportRect,
            includeOCR: includeOCR,
            includeShapes: includeShapes
        )
        return context.toCompactJSONString(maxChars: 6800)
    }

    /// 供 `HTMLCoursewareCanvasProvider` 实时读取或全屏打开工坊前预缓存：合成图（HTML + 卡片 + 投影笔迹 + 胶带 + 文本框）+ 统一结构化批注上下文。
    func captureAuthoringCanvasSnapshot(
        scope: String,
        includeImage: Bool,
        includeOCR: Bool,
        includeShapes: Bool
    ) async -> HTMLCoursewareCachedCanvasSnapshot? {
        guard isViewLoaded, webView != nil else { return nil }
        let bounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else { return nil }

        let targetRect: CGRect
        if scope.lowercased() == "selection", let lasso = controller.lassoSelection, !lasso.screenBounds.isEmpty {
            let raw = lasso.isRegionSelection ? lasso.screenBounds : lasso.screenBounds.insetBy(dx: -24, dy: -24)
            targetRect = raw.intersection(bounds)
        } else {
            targetRect = bounds
        }
        let effectiveRect = (!targetRect.isNull && !targetRect.isEmpty) ? targetRect : bounds

        let layer = anchorEngine.currentEditingLayer
        let drawing = projectedDrawing
        let transform = effectiveAnchorTransform()

        var imageDataURL: String?
        if includeImage,
           let rawPNG = await withSerializedWebSnapshot({
               await AIInkCaptureCoordinator.compositeHTMLSnapshot(
                   webView: self.webView,
                   drawing: drawing,
                   scrollLayout: self.scrollLayout,
                   anchorTransform: transform,
                   captureViewportRect: effectiveRect,
                   highlightPolygon: nil,
                   tapes: layer.tapes,
                   textBoxes: layer.textBoxes,
                   pinnedCardLayerView: self.underInkOverlayContainerView,
                   scale: 2.0
               )
           }) {
            let jpeg = NoteAIConversationStore.compressSnapshotJPEG(
                from: rawPNG,
                maxDimension: NoteAIConversationStore.defaultMaxImageDimension,
                maxBytes: NoteAIConversationStore.defaultTargetJPEGBytes
            )
            imageDataURL = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
        }

        let context = await buildUnifiedContext(
            captureViewportRect: scope.lowercased() == "selection" ? effectiveRect : nil,
            includeOCR: includeOCR,
            includeShapes: includeShapes
        )
        let revision = "\(layer.sceneKey)-\(localMutationCounters[layer.sceneKey, default: 0])-\(drawing.strokes.count)"
        return HTMLCoursewareCachedCanvasSnapshot(
            revision: revision,
            sceneKey: layer.sceneKey,
            sceneTitle: currentSceneTitle,
            pageIndex: 0,
            imageDataURL: imageDataURL,
            structuredJSON: context.toCompactJSONString(maxChars: 8500)
        )
    }

    private func buildUnifiedContext(
        captureViewportRect: CGRect?,
        includeOCR: Bool,
        includeShapes: Bool
    ) async -> UnifiedNoteContext {
        let viewportBounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let transform = effectiveAnchorTransform()
        let visibleContentRect = viewportBounds.applying(transform.screenToContent)
        let safeContentRect = (visibleContentRect.width > 4 && visibleContentRect.height > 4)
            ? visibleContentRect
            : CGRect(x: 0, y: 0, width: max(viewportBounds.width, 1024), height: max(viewportBounds.height, 768))

        let layer = anchorEngine.currentEditingLayer
        let drawing = projectedDrawing

        // 1. 提取当前页可见文本框（使用滚动投影后的真实位置）
        var textBlocks: [UnifiedOCRTextBlock] = []
        for box in layer.textBoxes {
            let clean = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let displayedRect = scrollLayout.displayed(box.rect, id: box.id)
            guard displayedRect.intersects(safeContentRect) else { continue }
            textBlocks.append(UnifiedOCRTextBlock(
                id: "tb\(textBlocks.count)",
                text: String(clean.prefix(240)),
                bounds: UnifiedNormRect(rect: displayedRect, in: safeContentRect),
                source: "textBox"
            ))
        }

        // 2. 纯笔迹层 Vision OCR（按 NotebookFind.fingerprint 缓存）
        if includeOCR && !drawing.strokes.isEmpty {
            let cacheKey = "html-live-\(controller.item.id.uuidString)-\(layer.sceneKey)-\(NotebookFind.fingerprint(drawing))-\(Int(safeContentRect.minX))x\(Int(safeContentRect.minY))x\(Int(safeContentRect.width))"
            let hwBlocks: [UnifiedOCRTextBlock]
            if let hit = await UnifiedNoteOCRCache.shared.cached(forKey: cacheKey) {
                hwBlocks = hit
            } else if let pureInkImage = UnifiedNoteContextExtractor.renderPureInkImage(drawing: drawing, in: safeContentRect) {
                hwBlocks = await UnifiedNoteOCRCache.shared.recognizeAndCache(image: pureInkImage, forKey: cacheKey)
            } else {
                hwBlocks = []
            }
            textBlocks.append(contentsOf: hwBlocks)
        }

        let orderedTexts = NotebookFind.inReadingOrder(textBlocks, by: { $0.bounds.cgRect })

        // 3. 几何标记提取（圈选/框选/箭头/直线/高亮）+ 框内文字归属 + 框间箭头连线
        let extracted: UnifiedShapeExtractionResult = includeShapes
            ? UnifiedNoteContextExtractor.extractShapesAndLinks(from: drawing, in: safeContentRect, textBlocks: orderedTexts)
            : .empty
        let shapes = extracted.shapes
        let arrowLinks = extracted.arrowLinks
        let rawMarks = extracted.rawMarks

        // 4. 将笔迹几何标记与手写批注映射到 WebView CSS 视口坐标，回传 __inkBridgeExtractContext 做 DOM 空间语义对齐
        let textByID = Dictionary(uniqueKeysWithValues: orderedTexts.map { ($0.id, $0) })
        var containedTextIDSet = Set<String>()
        var bridgeInkMarks: [[String: Any]] = []

        for (idx, raw) in rawMarks.enumerated() {
            let screenRect = raw.contentRect.applying(transform.contentToScreen)
            let webRect = webView.convert(screenRect, from: workspaceContainerView)
            var markDict: [String: Any] = [
                "markIndex": raw.markIndex,
                "kind": raw.kind,
                "color": raw.color,
                "normalized": false,
                "rect": [
                    "x": Double(webRect.minX),
                    "y": Double(webRect.minY),
                    "width": Double(webRect.width),
                    "height": Double(webRect.height)
                ]
            ]
            if let tip = raw.contentTip {
                let webTip = webView.convert(tip.applying(transform.contentToScreen), from: workspaceContainerView)
                markDict["tip"] = ["x": Double(webTip.x), "y": Double(webTip.y)]
            }
            if let tail = raw.contentTail {
                let webTail = webView.convert(tail.applying(transform.contentToScreen), from: workspaceContainerView)
                markDict["tail"] = ["x": Double(webTail.x), "y": Double(webTail.y)]
            }
            if shapes.indices.contains(idx), !shapes[idx].containedTextIds.isEmpty {
                let texts = shapes[idx].containedTextIds.compactMap { textByID[$0]?.text }
                if !texts.isEmpty {
                    markDict["nearbyHandwriting"] = texts.joined(separator: " ")
                    containedTextIDSet.formUnion(shapes[idx].containedTextIds)
                }
            }
            bridgeInkMarks.append(markDict)
        }

        for block in orderedTexts where !containedTextIDSet.contains(block.id) && bridgeInkMarks.count < 24 {
            let contentRect = CGRect(
                x: safeContentRect.minX + CGFloat(block.bounds.x) * safeContentRect.width,
                y: safeContentRect.minY + CGFloat(block.bounds.y) * safeContentRect.height,
                width: CGFloat(block.bounds.width) * safeContentRect.width,
                height: CGFloat(block.bounds.height) * safeContentRect.height
            )
            let webRect = webView.convert(contentRect.applying(transform.contentToScreen), from: workspaceContainerView)
            bridgeInkMarks.append([
                "markIndex": bridgeInkMarks.count,
                "kind": block.source == "textBox" ? "text" : "handwriting",
                "normalized": false,
                "rect": [
                    "x": Double(webRect.minX),
                    "y": Double(webRect.minY),
                    "width": Double(webRect.width),
                    "height": Double(webRect.height)
                ],
                "text": block.text
            ])
        }

        let htmlContextJSON = await UnifiedNoteContextExtractor.evaluateHTMLBridgeContextJSON(
            webView: webView,
            captureViewportRect: captureViewportRect,
            inkMarks: bridgeInkMarks
        )

        return UnifiedNoteContext(
            kind: "htmlCourseware",
            noteTitle: controller.item.title,
            pageIndex: 0,
            pageCount: max(1, anchorEngine.nonEmptySceneKeys.count),
            sceneKey: layer.sceneKey,
            sceneTitle: currentSceneTitle,
            isBoard: false,
            strokeCount: drawing.strokes.count,
            ocrTexts: orderedTexts,
            shapes: shapes,
            arrowLinks: arrowLinks,
            images: [],
            tapesCount: layer.tapes.count,
            pinnedCards: layer.pinnedAICards.map(\.title),
            htmlContextJSON: htmlContextJSON
        )
    }

    func unlockManualLayerAndFollowWebScene() {
        guard anchorEngine.isManualLayerLocked else { return }
        persistActiveLayerIfDirty(immediately: true)
        let webLayer = anchorEngine.unlockManualLayerAndFollowWebScene()
        currentSceneTitle = webLayer.sceneTitle ?? webLayer.sceneKey
        canvasUndoManager.removeAllActions()
        loadActiveLayerIntoCanvas()
        triggerExternalMirrorRefresh()
    }

    // MARK: - 套索转发

    func recolorLassoSelection(_ color: UIColor) { overlayView.recolorLassoSelection(to: color) }
    func duplicateLassoSelection() { overlayView.duplicateLassoSelection() }
    func deleteLassoSelection() {
        if overlayView.lassoMode == .rectangle, let regionRect = overlayView.selectedRegionContentRect {
            let strokeIndices = overlayView.selectedStrokeIndices
            let ann = overlayView.selectedAnnotationIDs(inContentRect: regionRect)
            let hasStrokes = !strokeIndices.isEmpty
            let hasAnnotations = !ann.tapes.isEmpty || !ann.textBoxes.isEmpty || !ann.stickyNotes.isEmpty
            guard hasStrokes || hasAnnotations else { return }

            if !hasAnnotations {
                let updatedProjected = overlayView.contentDrawing.removingStrokes(at: Set(strokeIndices))
                commitDrawingChange(updatedProjected, actionName: "删除框内笔迹")
                overlayView.clearLassoSelection()
                pushObservedStateToController()
                return
            }

            flushPendingDrawingDataIntoEngineIfNeeded()
            let oldLayer = anchorEngine.currentEditingLayer
            let oldDrawing = currentContentDrawing
            let oldAnchors = scrollLayout.strokeAnchorSnapshot
            let nextDrawing = hasStrokes
                ? oldDrawing.removingStrokes(at: Set(strokeIndices))
                : oldDrawing

            let removedTapeSet = Set(ann.tapes)
            let removedTextSet = Set(ann.textBoxes)
            let removedStickySet = Set(ann.stickyNotes)

            var nextLayer = oldLayer
            nextLayer.tapes.removeAll { removedTapeSet.contains($0.id) }
            nextLayer.textBoxes.removeAll { removedTextSet.contains($0.id) }
            nextLayer.stickyNotes.removeAll { removedStickySet.contains($0.id) }

            for id in removedTapeSet { scrollLayout.unregisterItem(id) }
            for id in removedTextSet { scrollLayout.unregisterItem(id) }
            for id in removedStickySet { scrollLayout.unregisterItem(id) }
            let nextAnchors = scrollLayout.strokeAnchorSnapshot

            overlayView.clearLassoSelection()
            performAtomicHTMLUndoStep {
                applyFullLayerState(
                    nextLayer,
                    drawing: nextDrawing,
                    anchors: nextAnchors,
                    undoLayer: oldLayer,
                    undoDrawing: oldDrawing,
                    undoAnchors: oldAnchors,
                    actionName: "删除框选内容"
                )
            }
            return
        }
        overlayView.deleteLassoSelection()
    }
    func clearLassoSelection() { overlayView.clearLassoSelection() }
    func setRulerAngleDegrees(_ degrees: Double) {
        overlayView.setRulerAngleDegrees(degrees)
        pushObservedStateToController()
    }

    func sendLassoSelectionToAI(mode: AITaskMode? = nil) {
        guard let selection = controller.lassoSelection else { return }
        let targetMode = mode ?? controller.aiCoordinator.selectedTaskMode
        controller.aiCoordinator.selectedTaskMode = targetMode

        // 方形框选模式下点击「转公式」且框内包含笔迹：
        // 直接按 overlayView.selectedStrokeIndices 构造纯笔迹 AIInkSource（与自由套索完全一致），
        // 避免混入周围 HTML 印刷题干并消除 60% 选笔阈值与 90% AIInkSource.capture 面积阈值失配导致的替换失败。
        if selection.isRegionSelection && targetMode == .typeset && selection.hasSelectedStrokes {
            if let source = AIInkSource(
                documentID: controller.item.id,
                layer: anchorEngine.currentEditingLayer.sceneKey,
                drawing: currentContentDrawing,
                indices: overlayView.selectedStrokeIndices,
                scrollLayout: scrollLayout
            ) {
                controller.aiCoordinator.triggerForLasso(
                    AILassoCapture(sources: [source], viewportRect: selection.screenBounds),
                    mode: .typeset
                )
                return
            }
        }

        // 方形框选模式：直接截取「底层 HTML + 框内笔迹」合成图与 HTML DOM 上下文发给 AI（0 笔迹同样生效）
        if selection.isRegionSelection {
            let bounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
            controller.aiCoordinator.triggerForRegionSelection(
                selection.screenBounds,
                viewportBounds: bounds,
                taskModeOverride: targetMode
            )
            return
        }

        // 自由套索模式：100% 保留原有纯笔迹取材与替换印刷公式契约
        let box = selection.screenBounds
        guard let source = AIInkSource(documentID: controller.item.id, layer: anchorEngine.currentEditingLayer.sceneKey,
                                       drawing: currentContentDrawing, indices: overlayView.selectedStrokeIndices,
                                       scrollLayout: scrollLayout) else {
            controller.aiCoordinator.reportIncompleteLasso()
            return
        }
        controller.aiCoordinator.triggerForLasso(
            AILassoCapture(sources: [source], viewportRect: box), mode: targetMode
        )
    }

    /// 将当前套索/方形框选区域的「背景 HTML + 框内笔迹」合成为 2× 高清图并写入系统剪贴板。
    @discardableResult
    func copyLassoRegionSnapshotToPasteboard() async -> UIImage? {
        guard let selection = controller.lassoSelection else { return nil }
        let bounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let cropRect = selection.screenBounds.intersection(bounds)
        guard !cropRect.isNull, cropRect.width >= 8, cropRect.height >= 8 else { return nil }
        let layer = anchorEngine.currentEditingLayer
        guard let pngData = await withSerializedWebSnapshot({
            await AIInkCaptureCoordinator.compositeHTMLSnapshot(
                webView: self.webView,
                drawing: self.projectedDrawing,
                scrollLayout: self.scrollLayout,
                anchorTransform: self.effectiveAnchorTransform(),
                captureViewportRect: cropRect,
                highlightPolygon: nil,
                tapes: layer.tapes,
                textBoxes: layer.textBoxes,
                pinnedCardLayerView: self.underInkOverlayContainerView,
                scale: 2.0
            )
        }), let image = UIImage(data: pngData, scale: 2.0) else {
            return nil
        }
        UIPasteboard.general.image = image
        return image
    }

    func captureLassoCompositeImage() async -> UIImage? {
        guard let selection = controller.lassoSelection else { return nil }
        let bounds = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let cropRect = selection.screenBounds.intersection(bounds)
        guard !cropRect.isNull, cropRect.width >= 8, cropRect.height >= 8 else { return nil }
        let layer = anchorEngine.currentEditingLayer
        guard let pngData = await withSerializedWebSnapshot({
            await AIInkCaptureCoordinator.compositeHTMLSnapshot(
                webView: self.webView,
                drawing: self.projectedDrawing,
                scrollLayout: self.scrollLayout,
                anchorTransform: self.effectiveAnchorTransform(),
                captureViewportRect: cropRect,
                highlightPolygon: nil,
                tapes: layer.tapes,
                textBoxes: layer.textBoxes,
                pinnedCardLayerView: self.underInkOverlayContainerView,
                scale: 2.0
            )
        }) else {
            return nil
        }
        return UIImage(data: pngData, scale: 2.0)
    }

    @discardableResult
    func replaceLassoSelectionWithFormulaCard(_ asset: AIStandaloneAsset) -> PinnedAICard? {
        guard let latest = controller.aiCoordinator.latestResult else { return nil }
        return replaceLastAICaptureWithFormulaCard(asset, from: latest)
    }

    /// 原子替换最近一次 AI 捕获框内的手写笔迹为透明印刷公式卡片（单步撤销完整回退）。
    @discardableResult
    func replaceLastAICaptureWithFormulaCard(
        _ asset: AIStandaloneAsset,
        from sessionResult: AIInkSessionResult
    ) -> PinnedAICard? {
        guard sessionResult.ownerSessionID == controller.aiCoordinator.sessionID,
              controller.aiCoordinator.latestResult?.id == sessionResult.id,
              sessionResult.inkSources.count == 1, let source = sessionResult.inkSources.first else { return nil }

        flushPendingDrawingDataIntoEngineIfNeeded()
        let oldLayer = anchorEngine.currentEditingLayer
        let oldDrawing = currentContentDrawing
        guard source.matches(documentID: controller.item.id, layer: oldLayer.sceneKey,
                             drawing: oldDrawing, selection: overlayView.selectedStrokeIndices) else { return nil }
        let matchedIndices = source.indices
        let anchorBox = projectedDrawing.keepingStrokes(at: Set(source.indices)).bounds

        let targetW = min(max(max(anchorBox.width + 20, CGFloat(asset.preferredWidth)), 140), 680)
        let targetH = min(max(max(anchorBox.height + 16, CGFloat(asset.preferredHeight)), 56), 360)
        let targetRect = CGRect(
            x: max(12, anchorBox.midX - targetW * 0.5),
            y: max(12, anchorBox.midY - targetH * 0.5),
            width: targetW,
            height: targetH
        )

        let card = controller.aiCoordinator.makeStandalonePinnedAICard(
            from: sessionResult,
            asset: asset,
            preferredContentRect: targetRect
        )

        let oldAnchors = scrollLayout.strokeAnchorSnapshot
        let nextDrawing = matchedIndices.isEmpty
            ? oldDrawing
            : oldDrawing.removingStrokes(at: Set(matchedIndices))
        var nextLayer = oldLayer
        nextLayer.pinnedAICards.append(card)
        scrollLayout.registerItem(card.id, rect: card.rect)
        syncScrollLayout()

        overlayView.clearLassoSelection()
        applyFullLayerState(
            nextLayer,
            drawing: nextDrawing,
            anchors: oldAnchors,
            undoLayer: oldLayer,
            undoDrawing: oldDrawing,
            undoAnchors: oldAnchors,
            actionName: "替换为印刷公式"
        )
        pinnedCardLayerView.bringCardToFront(id: card.id)
        return card
    }

    // MARK: - 工具与 Apple Pencil Pro 硬件动作同步

    private func syncWebPencil(in frame: WKFrameInfo, id: String) {
        webView.evaluateJavaScript("window.__inkAllowWebPencil = \(allowsWebPencil)", in: frame, in: .defaultClient) { [weak self] result in
            if case .failure = result, self?.pencilFrames[id] === frame { self?.pencilFrames[id] = nil }
        }
    }

    fileprivate func prepareForTemporaryEraser() {
        if !overlayView.transitionInkContactToEraser() {
            pencilCaptureRecognizer.cancelForLayerChange()
        }
    }

    fileprivate func finishTemporaryEraserContact() {
        // 先提交松手前已经擦掉的部分，再终止尚未抬起的笔尖，防止余下采样写回原笔。
        overlayView.finishTemporaryEraserContact()
        pencilCaptureRecognizer.cancelForLayerChange()
    }

    func syncToolStateFromController() {
        if allowsWebPencil != (controller.activeTool == .hand) {
            allowsWebPencil = controller.activeTool == .hand
            for (id, frame) in pencilFrames { syncWebPencil(in: frame, id: id) }
        }
        overlayView.activeTool = controller.activeTool
        overlayView.lassoMode = controller.lassoMode
        overlayView.brush = controller.brush
        let eraser = controller.eraserStyle
        overlayView.eraserMode = eraser.mode == .partial ? .partial : .wholeStroke
        overlayView.eraserWidth = CGFloat(eraser.size)
        overlayView.eraserHighlighterOnly = eraser.highlighterOnly
        overlayView.tapeStyle = controller.tapeStyle
        overlayView.tapeWidth = controller.tapeWidth
        overlayView.stickyNoteStyle = controller.stickyNoteStyle
        overlayView.laserSettings = controller.laserSettings

        let prefs = controller.pencilController.preferences
        let isInkTool = (controller.activeTool == .pen || controller.activeTool == .highlighter)
        let isRectLasso = (controller.activeTool == .lasso && controller.lassoMode == .rectangle)
        // 手指上下滑屏浏览页面时绝不误触画套索；仅 Apple Pencil（或 UI 测试开关）允许起画套索，选中后由 LassoSelectionBoxView 原生支持手指拖拽调大小/移动/旋转
        let allowDirectLassoForTesting = ProcessInfo.processInfo.arguments.contains("-uiTestingAllowDirectLassoDraw")
        pencilCaptureRecognizer.allowsFingerInput = isRectLasso && allowDirectLassoForTesting
        pencilCaptureRecognizer.usesStrictInkForceGating = isInkTool
        pencilCaptureRecognizer.holdToSnapEnabled = (prefs.holdToSnapMode != .off) && !isRectLasso
        pencilCaptureRecognizer.holdToSnapDuration = min(max(prefs.holdToSnapDelaySeconds, 0.25), ShapeSnap.holdDuration)
        pencilCaptureRecognizer.blankLongPressEnabled = !controller.isTemporaryEraserActive && !isRectLasso
        overlayView.pressureCurve = controller.pencilController.pressureCurveMode
        overlayView.inkStabilization = CGFloat(controller.pencilController.inkStabilization)
    }

    func syncRulerVisibilityFromController() {
        let wasVisible = overlayView.isRulerVisible
        let shouldBeVisible = controller.isRulerVisible
        guard wasVisible != shouldBeVisible else { return }
        overlayView.isRulerVisible = shouldBeVisible
        if shouldBeVisible && !hasPlacedRulerOnce {
            hasPlacedRulerOnce = true
            overlayView.resetRulerPosition()
        }
    }

    private func handlePencilProHardwareAction(_ action: PencilProResolvedAction) {
        switch action {
        case .showRadialPalette(let location):
            let anchor = location ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            if controller.radialPalettePoint != nil {
                controller.radialPalettePoint = nil
            } else {
                controller.radialPalettePoint = anchor
            }
        case .showBlankContextMenu(let screenPoint):
            let contentPoint = screenPoint.applying(effectiveAnchorTransform().screenToContent)
            controller.contextMenuRequest = CanvasContextMenuRequest(
                screenPoint: screenPoint,
                contentPoint: contentPoint
            )
        case .toggleEraser:
            controller.toggleEraser()
        case .beginTemporaryEraser:
            if pencilCaptureRecognizer.isPencilTouching {
                controller.pencilController.noteBarrelContact()
            }
            controller.beginTemporaryEraser()
        case .endTemporaryEraser:
            controller.endTemporaryEraser()
        case .switchToPreviousTool:
            controller.switchToPreviousTool()
        case .toggleLaserPointer:
            controller.toggleLaserPointer()
        case .toggleTape:
            controller.selectTool(controller.activeTool == .tape ? .pen : .tape)
        case .toggleAIAssistant:
            controller.aiCoordinator.isAIEnabled.toggle()
        case .triggerAINow:
            if controller.aiCoordinator.pendingCaptureRect != nil || controller.aiCoordinator.canRetryLastAnalysis {
                controller.aiCoordinator.triggerNow()
            } else {
                // 若当前无待发送框，自动以整屏核心区作为快捷识别区域触发
                let centerBox = view.bounds.insetBy(dx: view.bounds.width * 0.12, dy: view.bounds.height * 0.12)
                controller.aiCoordinator.triggerForManualRect(centerBox, viewportBounds: view.bounds)
            }
        case .showColorPalette(let location):
            let rect = location.map { CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2) }
            controller.presentSystemColorPicker(sourceRect: rect)
        case .showInkAttributes(let location):
            let anchor = location ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            controller.radialPalettePoint = anchor
        case .undo:
            performUndo()
        case .redo:
            performRedo()
        case .none:
            break
        }
    }

    private func syncAICaptureOverlay() {
        guard controller.rendersNativeGuideOverlays else {
            overlayView.updateAICaptureHighlight(rect: nil, polygon: nil)
            return
        }
        let ai = controller.aiCoordinator
        overlayView.updateAICaptureHighlight(
            rect: ai.pendingCaptureRect,
            polygon: ai.pendingHighlightPolygon
        )
    }

    // MARK: - 外接投屏（Notability 等比对齐 + 纯净无工具栏镜像 + 激光同步）

    func didYieldExternalDisplay() {
        userStoppedExternalPresentation = true
        isPresentingExternal = false
        lastPresentedHTMLSnapshot = nil
        innerScrollSettleWorkItem?.cancel()
        innerScrollSettleWorkItem = nil
        refreshProjectionLayout()
        pushObservedStateToController()
    }

    func startExternalPresentation() {
        guard !isLeavingWorkspace, !isBeingDismissed,
              let window = viewIfLoaded?.window, !window.isHidden else { return }
        userStoppedExternalPresentation = false
        guard !isPresentingExternal else { return }
        isPresentingExternal = true
        lastPresentedHTMLSnapshot = nil
        cachedExternalWebBackdrop = nil
        cachedExternalInkLayer = nil
        externalMirrorNeedsWebCapture = true
        externalMirrorNeedsComposite = true
        externalMirrorInkNeedsFullRedraw = true
        externalMirrorLastWebCaptureAt = 0
        externalMirrorLastWritingActivityAt = 0
        ExternalDisplay.shared.begin(for: self)
        refreshProjectionLayout()
        // 事件驱动 + 低频静止巡检（书写及提笔间隙零打断，巡检也 100% 复用已缓存笔迹层，零 $O(N)$ 主线程重绘）。
        ExternalDisplay.shared.startLiveMirror(
            for: self,
            interval: 0.6,
            shouldPoll: { [weak self] in
                guard let self else { return false }
                return self.shouldPollExternalMirrorFrame()
            },
            frameProvider: { [weak self] in
                await self?.renderCleanExternalFrame()
            }
        )
        pushObservedStateToController()
    }

    func stopExternalPresentation(manually: Bool = true, resetAutoStartSuspension: Bool = false) {
        userStoppedExternalPresentation = manually
        guard isPresentingExternal else {
            if resetAutoStartSuspension {
                ExternalDisplay.shared.end(for: self, resetAutoStartSuspension: true)
            }
            return
        }
        isPresentingExternal = false
        lastPresentedHTMLSnapshot = nil
        cachedExternalWebBackdrop = nil
        cachedExternalInkLayer = nil
        innerScrollSettleWorkItem?.cancel()
        innerScrollSettleWorkItem = nil
        ExternalDisplay.shared.stopLiveMirror(for: self)
        ExternalDisplay.shared.end(for: self, resetAutoStartSuspension: resetAutoStartSuspension)
        refreshProjectionLayout()
        pushObservedStateToController()
    }

    private var isActivelyWritingForExternalMirror: Bool {
        pencilCaptureRecognizer.isPencilTouching || overlayView.isUserActivelyWriting
    }

    private func shouldPollExternalMirrorFrame() -> Bool {
        guard isPresentingExternal, !isLeavingWorkspace, !presentingSourceEditor, authoringNavigation == nil else {
            return false
        }
        // 落笔书写中由 ProjectedInkView 120Hz 实时接管外屏显示，禁止后台轮询抢占主线程与 WebKit；
        // 套索拖拽/图形吸附/部分橡皮预览期间不受此拦截，保证外屏实时跟随预览变化。
        let hasInteractivePreview = overlayView.shapeControls.preview != nil
            || overlayView.eraserPreview != nil
            || overlayView.lassoPreview != nil
        if isActivelyWritingForExternalMirror && !hasInteractivePreview && lastPresentedHTMLSnapshot != nil {
            return false
        }
        if externalMirrorNeedsWebCapture || externalMirrorNeedsComposite {
            return true
        }
        // 静止态低频（>= 1.2s 无书写且距上次底页截帧 >= 1.2s）按需巡检网页内被动 CSS/JS 交互，连续书写及提笔间隙零打断。
        let now = CACurrentMediaTime()
        if now - externalMirrorLastWritingActivityAt >= 1.2,
           now - externalMirrorLastWebCaptureAt >= 1.2 {
            externalMirrorNeedsWebCapture = true
            externalMirrorNeedsComposite = true
            return true
        }
        return false
    }

    /// 纯函数计算：根据最近一次已推送 HTML 合成帧的 `contentToScreen` 与当前实时 `contentToScreen`，
    /// 求出外接屏应立即呈现的归一化视口（0ms 跟手平移/缩放，不等异步 `WKWebView.takeSnapshot` 回调）。
    static func liveHTMLViewport(
        fromSnapshotTransform snapshotTransform: CGAffineTransform,
        snapshotCropRect: CGRect,
        toCurrentTransform currentTransform: CGAffineTransform,
        currentCropRect: CGRect
    ) -> CGRect {
        guard snapshotCropRect.width > 1, snapshotCropRect.height > 1,
              currentCropRect.width > 1, currentCropRect.height > 1 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let det = currentTransform.a * currentTransform.d - currentTransform.b * currentTransform.c
        guard abs(det) > 1e-6 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let currentToSnapshot = currentTransform.inverted().concatenating(snapshotTransform)
        let mappedRect = currentCropRect.applying(currentToSnapshot)
        let viewport = PresentationStage.paperViewport(guide: mappedRect, page: snapshotCropRect)
        if abs(viewport.minX) < 1e-4 && abs(viewport.minY) < 1e-4
            && abs(viewport.width - 1) < 1e-4 && abs(viewport.height - 1) < 1e-4 {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return viewport
    }

    /// 静止高清截图期间（`afterScreenUpdates == true`）若用户突然起滑/捏合/滚动内部分栏，
    /// WebKit 返回的像素对应新位置而前置捕获的笔迹变换对应旧位置，需丢弃该过期静止帧以防笔迹错位与双倍过冲。
    /// 活跃滚动帧（`afterScreenUpdates == false`）则直接读取当前合成器缓冲，绝不因滑动而丢帧。
    static func shouldDiscardStaticHTMLSnapshot(
        afterScreenUpdates: Bool,
        capturedTransform: CGAffineTransform,
        currentTransform: CGAffineTransform,
        capturedRegions: [HTMLBridgeScrollRegion],
        currentRegions: [HTMLBridgeScrollRegion]
    ) -> Bool {
        guard afterScreenUpdates else { return false }
        return currentTransform != capturedTransform || currentRegions != capturedRegions
    }

    private func projectionCropRect(for layout: ProjectionLayoutResult, in bounds: CGRect) -> CGRect {
        switch layout.mode {
        case .fitToProjectorAspect:
            let intersected = layout.projectionGuideRect.intersection(bounds)
            return (intersected.isNull || intersected.isEmpty) ? bounds : intersected
        case .fullPage:
            return bounds
        }
    }

    private func beginProjectedWriting(_ preview: LiveStrokePreviewView) {
        externalMirrorLastWritingActivityAt = CACurrentMediaTime()
        guard isPresentingExternal, isViewCurrentlyVisible, !presentingSourceEditor, authoringNavigation == nil,
              let ink = ExternalDisplay.shared.inkOverlay(for: self) else { return }
        let bounds = workspaceContainerView.bounds
        let crop = projectionCropRect(for: effectiveProjectionLayout(for: bounds), in: bounds)
        let transform = effectiveAnchorTransform()
        let clip = transform.isGlobalBlackboard || transform.visibleContainerClipRect.isEmpty
            ? bounds : transform.visibleContainerClipRect.intersection(bounds)
        // 只传递可公开的笔迹。已遮盖的区域仍由底图中的胶带、便签和文本框占据。
        var covered: [CGPath] = []
        func cover(_ rect: CGRect, id: UUID) {
            var area = scrollLayout.displayed(rect, id: id)
            if let region = scrollLayout.clip(for: id) { area = area.intersection(region) }
            guard !area.isEmpty else { return }
            let mask = area.applying(transform.contentToScreen).intersection(clip)
            if !mask.isEmpty { covered.append(CGPath(rect: mask, transform: nil)) }
        }
        let layer = anchorEngine.currentEditingLayer
        for tape in layer.tapes where !tape.isRevealed { cover(tape.rect, id: tape.id) }
        for note in layer.stickyNotes where !note.isPeeled { cover(note.rect, id: note.id) }
        for box in layer.textBoxes where box.backgroundColor != nil { cover(box.rect, id: box.id) }
        ink.setViewport(crop.applying(transform.screenToContent))
        ink.begin(preview, placement: .init(toContent: transform.screenToContent, clip: clip, covered: covered))
    }

    private func syncLiveExternalViewportIfPresenting(transform: InkAnchorTransform) {
        guard isPresentingExternal,
              let anchor = lastPresentedHTMLSnapshot,
              anchor.sceneKey == anchorEngine.lastWebSceneKey,
              anchor.layerKey == anchorEngine.activeEditingLayerKey else { return }
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else { return }
        let layout = effectiveProjectionLayout(for: bounds)
        let cropRect = projectionCropRect(for: layout, in: bounds)
        let liveViewport = Self.liveHTMLViewport(
            fromSnapshotTransform: anchor.contentToScreen,
            snapshotCropRect: anchor.cropRect,
            toCurrentTransform: transform.contentToScreen,
            currentCropRect: cropRect
        )
        ExternalDisplay.shared.setViewport(liveViewport, by: self)
        ExternalDisplay.shared.inkOverlay(for: self)?.setViewport(cropRect.applying(transform.screenToContent))
    }

    /// 统一计算外接投屏布局：确保激光笔坐标换算与 `renderCleanExternalFrame()` 截取的实际画面区域严格共享同一份尺寸与变换。
    /// 在 `.fullPage` 模式下，HTML 投屏截取的是 iPad 当前可视区（`bounds.size`），绝不使用长网页全文滚动高度挤压激光可见矩形。
    private func effectiveProjectionLayout(for bounds: CGRect) -> ProjectionLayoutResult {
        let ext = ExternalDisplay.shared
        let vp = anchorEngine.viewportState
        let scroll = webView.scrollView
        let nativeZoom = max(scroll.zoomScale, 0.05)
        let displayZoom = nativeZoom * webView.transform.a
        let effectiveContentSize = CGSize(
            width: max(vp.contentWidth, bounds.width / displayZoom),
            height: max(vp.contentHeight, bounds.height / displayZoom)
        )
        // projectionLayout 需要文档坐标的偏移，不能传入捏合后的原生点数。
        let documentOffset = CGPoint(x: scroll.contentOffset.x / nativeZoom, y: scroll.contentOffset.y / nativeZoom)
        return ext.projectionLayout(
            forIPadViewport: bounds.size,
            contentSize: ext.alignmentMode == .fullPage ? bounds.size : effectiveContentSize,
            zoomScale: ext.alignmentMode == .fullPage ? 1 : displayZoom,
            contentOffset: ext.alignmentMode == .fullPage ? .zero : documentOffset
        )
    }

    func refreshProjectionLayout() {
        guard workspaceContainerView.bounds.width > 10, workspaceContainerView.bounds.height > 10 else { return }
        let ext = ExternalDisplay.shared
        let shouldCompute = ext.simulatedExternalSize != nil || isPresentingExternal
        guard shouldCompute else {
            currentProjectionLayout = nil
            overlayView.updateProjectionGuide(layout: nil, visible: false)
            pushObservedStateToController()
            return
        }

        let layout = effectiveProjectionLayout(for: workspaceContainerView.bounds)
        currentProjectionLayout = layout
        overlayView.updateProjectionGuide(
            layout: layout,
            visible: controller.rendersNativeGuideOverlays && ext.showAlignmentGuideOnIPad && ext.alignmentMode == .fitToProjectorAspect
        )
        pushObservedStateToController()
    }

    @discardableResult
    func fitToProjectionGuide() -> ProjectionLayoutResult? {
        guard workspaceContainerView.bounds.width > 10, workspaceContainerView.bounds.height > 10 else { return nil }
        resizeAnchor = nil
        ExternalDisplay.shared.alignmentMode = .fitToProjectorAspect
        let scroll = webView.scrollView
        scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        clampWebOffsetAfterResize()
        refreshProjectionLayout()
        triggerExternalMirrorRefresh()
        return currentProjectionLayout
    }

    private func triggerExternalMirrorRefresh(
        needsWebCapture: Bool = true,
        needsFullInkRedraw: Bool = false
    ) {
        if needsWebCapture { externalMirrorNeedsWebCapture = true }
        if needsFullInkRedraw { externalMirrorInkNeedsFullRedraw = true }
        externalMirrorNeedsComposite = true
        guard isPresentingExternal else { return }
        ExternalDisplay.shared.triggerMirrorFrameNow(for: self)
    }

    private func forwardLaserToExternalDisplay(
        event: LaserEvent,
        ipadPoint: CGPoint?,
        settings: LaserSettings
    ) {
        guard isPresentingExternal else { return }
        let layout = effectiveProjectionLayout(for: workspaceContainerView.bounds)
        currentProjectionLayout = layout
        ExternalDisplay.shared.laserFromIPad(
            event,
            ipadPoint: ipadPoint,
            layout: layout,
            settings: settings,
            by: self
        )
    }

    #if DEBUG
    var probeInkTransform: CGAffineTransform {
        lastRenderedTransform.concatenating(inkCanvasView.layer.affineTransform())
    }

    func projectionProbeImage() async -> UIImage? {
        await renderCleanExternalFrame(includeActiveWriting: true)?.image
    }
    #endif

    private struct ExternalHTMLCompositeJob: @unchecked Sendable {
        let cropRect: CGRect
        let scale: CGFloat
        let webBackdrop: UIImage
        let drawing: PKDrawing
        let shiftedTransform: CGAffineTransform
        let scrollLayout: CoursewareScrollLayout
        let previousInkLayer: UIImage?
        let appendedStrokes: [PKStroke]?
        let tapes: [TapeAnnotation]
        let stickyNotes: [StickyNoteAnnotation]
        let textBoxes: [TextAnnotation]
        let contentToScreen: CGAffineTransform
        let canvasZoom: CGFloat
    }

    private func externalBackdropCacheKey(
        cropRect: CGRect,
        scale: CGFloat,
        transform: CGAffineTransform,
        webScene: String,
        editingLayer: String,
        regions: [HTMLBridgeScrollRegion]
    ) -> String {
        let cardsCount = pinnedCardLayerView.subviews.count
        let regHash = regions.map { "\($0.containerId):\(Int($0.scrollX)):\(Int($0.scrollY))" }.joined(separator: "|")
        return "\(webScene)|\(editingLayer)|\(Int(cropRect.minX))x\(Int(cropRect.minY))x\(Int(cropRect.width))x\(Int(cropRect.height))|s\(Int((scale * 100).rounded()))|t\(Int((transform.a * 1000).rounded())):\(Int(transform.tx.rounded())):\(Int(transform.ty.rounded()))|c\(cardsCount)|r\(regHash)"
    }

    /// 合成纯净无工具栏、严丝合缝贴合投影仪比例的外接屏帧（HTML + 固定 AI 卡 + 笔迹 + 记忆胶带 + 便签 + 文本框）。
    /// 采用「底页快照缓存 + 透明笔迹层 $O(1)$ 增量烘焙 + `.utility` 离主线程合成」，书写期间 0 次阻塞主线程。
    private func renderCleanExternalFrame(includeActiveWriting: Bool = false) async -> HTMLMirrorFrame? {
        // 全屏工坊、退场过渡和原页重载时保留外接屏最后一帧，不采集遮挡画布的窗口或尚未定位的首页。
        guard !isLeavingWorkspace, !isBeingDismissed, !presentingSourceEditor, authoringNavigation == nil else { return nil }
        guard includeActiveWriting || isViewCurrentlyVisible || viewIfLoaded?.window != nil else { return nil }
        // 已有首帧且用户正在落笔书写时，交给 ProjectedInkView 实时显示，严禁在书写中途抢占主线程或 WebKit；
        // 套索拖拽/图形吸附/部分橡皮预览期间放行实时外屏合成，避免拖笔冻结。
        let hasInteractivePreview = overlayView.shapeControls.preview != nil
            || overlayView.eraserPreview != nil
            || overlayView.lassoPreview != nil
        if !includeActiveWriting, !hasInteractivePreview, lastPresentedHTMLSnapshot != nil, isActivelyWritingForExternalMirror, !externalMirrorNeedsWebCapture {
            return nil
        }

        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else { return nil }
        let layout = effectiveProjectionLayout(for: bounds)
        currentProjectionLayout = layout

        let cropRect = projectionCropRect(for: layout, in: bounds)

        // WKSnapshot 的宽度以点为单位，WebKit 会再乘设备 scale。按目标屏幕像素取样，
        // 防止 2x iPad 先生成三倍超大帧再缩至投影分辨率。
        let targetPixels = ExternalDisplay.shared.externalDisplayPixelSize ?? layout.projectorSize
        let scale = min(3, max(1, min(targetPixels.width / cropRect.width, targetPixels.height / cropRect.height)))
        let scroll = webView.scrollView
        let isInnerScrolling = (CACurrentMediaTime() - lastInnerScrollEventAt) < 0.18
        let isActivelyMoving = scroll.isDragging || scroll.isDecelerating || scroll.isTracking
            || isPinchingWebPage || hasActiveWebScrollLayerAnimation || vectorSettleWorkItem != nil || isInnerScrolling

        let webScene = anchorEngine.lastWebSceneKey
        let editingLayer = anchorEngine.activeEditingLayerKey
        let capturedRegions = scrollLayout.regions
        let capturedTransform = effectiveAnchorTransform()
        let backdropKey = externalBackdropCacheKey(
            cropRect: cropRect,
            scale: scale,
            transform: capturedTransform.contentToScreen,
            webScene: webScene,
            editingLayer: editingLayer,
            regions: capturedRegions
        )

        let webBackdropImage: UIImage
        let transform: InkAnchorTransform
        var frameScrollLayout = scrollLayout
        let canReuseCachedWebBackdrop = !externalMirrorNeedsWebCapture
            && !isActivelyMoving
            && pinnedCardLayerView.subviews.isEmpty
            && cachedExternalWebBackdrop?.key == backdropKey

        if canReuseCachedWebBackdrop, let cached = cachedExternalWebBackdrop {
            webBackdropImage = cached.image
            transform = capturedTransform
            frameScrollLayout.regions = cached.regions
        } else {
            let snapConfig = WKSnapshotConfiguration()
            snapConfig.rect = webView.convert(cropRect, from: workspaceContainerView).intersection(webView.bounds)
            snapConfig.snapshotWidth = NSNumber(value: Double(cropRect.width * scale / max(1, webView.traitCollection.displayScale)))
            // 滚动/捏合/分栏滑动进行中直接读取当前合成器缓冲（afterScreenUpdates = false），严禁等待重排阻塞导致滑动停滞；
            // 静止回落帧保留 afterScreenUpdates = true 确保最终定格清晰锐利。
            snapConfig.afterScreenUpdates = !isActivelyMoving

            externalWebSnapshotCountForTesting += 1
            guard let rawWebImage = try? await webView.takeSnapshot(configuration: snapConfig),
                  !isLeavingWorkspace, !isBeingDismissed, !presentingSourceEditor, authoringNavigation == nil,
                  workspaceContainerView.bounds == bounds,
                  ExternalDisplay.shared.alignmentMode == layout.mode,
                  webScene == anchorEngine.lastWebSceneKey,
                  editingLayer == anchorEngine.activeEditingLayerKey else { return nil }
            let postTransform = effectiveAnchorTransform()
            if Self.shouldDiscardStaticHTMLSnapshot(
                afterScreenUpdates: snapConfig.afterScreenUpdates,
                capturedTransform: capturedTransform.contentToScreen,
                currentTransform: postTransform.contentToScreen,
                capturedRegions: capturedRegions,
                currentRegions: scrollLayout.regions
            ) {
                return nil
            }
            transform = capturedTransform
            frameScrollLayout.regions = capturedRegions

            // 若存在固定 AI 卡片，在主线程将其合入干净底页位图，其余全部笔迹与注释留给后台线程 $O(1)$ 合成
            if !pinnedCardLayerView.subviews.isEmpty {
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                webBackdropImage = UIGraphicsImageRenderer(size: cropRect.size, format: format).image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(CGRect(origin: .zero, size: cropRect.size))
                    rawWebImage.draw(in: CGRect(origin: .zero, size: cropRect.size))
                    ctx.cgContext.saveGState()
                    ctx.cgContext.translateBy(x: -cropRect.minX, y: -cropRect.minY)
                    pinnedCardLayerView.drawHierarchy(in: pinnedCardLayerView.bounds, afterScreenUpdates: false)
                    ctx.cgContext.restoreGState()
                }
            } else {
                webBackdropImage = rawWebImage
            }

            let capturedNow = CACurrentMediaTime()
            cachedExternalWebBackdrop = CachedExternalWebBackdrop(
                key: backdropKey,
                image: webBackdropImage,
                transform: transform.contentToScreen,
                regions: capturedRegions,
                cropRect: cropRect,
                scale: scale,
                capturedAt: capturedNow
            )
            externalMirrorLastWebCaptureAt = capturedNow
            externalMirrorNeedsWebCapture = false
        }

        // WebKit 等待期间可能已提交下一笔。在读取实际绘制数据的同一主线程轮次记录交接位置。
        let projectedInk = ExternalDisplay.shared.inkOverlay(for: self)
        let inkRevision = projectedInk?.revision ?? 0
        let postTransform = effectiveAnchorTransform()
        let drawing = displayedDrawing(in: frameScrollLayout)
        let shiftedTransform = transform.contentToScreen.concatenating(
            CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY)
        )
        let inkLayerKey = backdropKey
        // 套索拖拽/旋转/缩放、图形吸附或部分橡皮预览期间必须实时全量重绘当前预览态，禁止命中或覆写持久笔迹缓存以防外屏冻结。
        let existingInkCache = (!hasInteractivePreview
                                && cachedExternalInkLayer?.key == inkLayerKey
                                && !externalMirrorInkNeedsFullRedraw)
            ? cachedExternalInkLayer
            : nil

        // 判断能否对透明笔迹层走 $O(1)$ 增量追加（或 0 重绘直接复用！），并以全前缀指纹严防原地改色/移位/橡皮拆笔脏图
        let reuseWholeInkLayer: Bool
        let appendedStrokes: [PKStroke]?
        if let existing = existingInkCache {
            let count = drawing.strokes.count
            let prevCount = existing.strokeCount
            let prefixUnchanged = prevCount == 0
                || (count >= prevCount
                    && drawing.strokes[prevCount - 1].path.creationDate == existing.lastStrokeStamp
                    && PageRenderer.strokePrefixFingerprint(of: drawing.strokes, count: prevCount) == existing.prefixFingerprint)
            if count == prevCount && prefixUnchanged {
                reuseWholeInkLayer = true
                appendedStrokes = []
            } else if count > prevCount && prefixUnchanged {
                let tail = Array(drawing.strokes[prevCount..<count])
                if let expectedStamp = existing.lastStrokeStamp,
                   tail.contains(where: { $0.path.creationDate == expectedStamp }) {
                    reuseWholeInkLayer = false
                    appendedStrokes = nil
                } else {
                    reuseWholeInkLayer = false
                    appendedStrokes = tail
                }
            } else {
                reuseWholeInkLayer = false
                appendedStrokes = nil
            }
        } else {
            reuseWholeInkLayer = false
            appendedStrokes = nil
        }

        let currentLayer = anchorEngine.currentEditingLayer
        let canvasZoom = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        let job = ExternalHTMLCompositeJob(
            cropRect: cropRect,
            scale: scale,
            webBackdrop: webBackdropImage,
            drawing: drawing,
            shiftedTransform: shiftedTransform,
            scrollLayout: frameScrollLayout,
            previousInkLayer: (reuseWholeInkLayer || appendedStrokes != nil) ? existingInkCache?.image : nil,
            appendedStrokes: appendedStrokes,
            tapes: currentLayer.tapes,
            stickyNotes: currentLayer.stickyNotes,
            textBoxes: currentLayer.textBoxes,
            contentToScreen: transform.contentToScreen,
            canvasZoom: canvasZoom
        )

        // 卸载全部 $O(1)$ / 全量笔迹光栅化与注释合成至 `.utility` 后台线程，释放主线程 120Hz 手写输入！
        let (nextInkImage, compositeImage, didIncrementalOrReuse, nextInkFingerprint) = await Task.detached(priority: .utility) { () -> (UIImage?, UIImage, Bool, UInt64) in
            let inkFormat = UIGraphicsImageRendererFormat()
            inkFormat.scale = job.scale
            inkFormat.opaque = false

            let resolvedInkImage: UIImage?
            let incrementalUsed: Bool
            if job.drawing.strokes.isEmpty {
                resolvedInkImage = nil
                incrementalUsed = !hasInteractivePreview
            } else if let prevInk = job.previousInkLayer, let delta = job.appendedStrokes {
                incrementalUsed = true
                if delta.isEmpty {
                    resolvedInkImage = prevInk
                } else {
                    resolvedInkImage = UIGraphicsImageRenderer(size: job.cropRect.size, format: inkFormat).image { ctx in
                        prevInk.draw(in: CGRect(origin: .zero, size: job.cropRect.size))
                        for stroke in delta {
                            UnifiedInkRenderer.drawStroke(
                                stroke,
                                transform: job.shiftedTransform,
                                in: ctx.cgContext,
                                scrollLayout: job.scrollLayout
                            )
                        }
                    }
                }
            } else {
                incrementalUsed = false
                resolvedInkImage = UIGraphicsImageRenderer(size: job.cropRect.size, format: inkFormat).image { ctx in
                    UnifiedInkRenderer.draw(
                        drawing: job.drawing,
                        transform: job.shiftedTransform,
                        visibleRect: CGRect(origin: .zero, size: job.cropRect.size),
                        in: ctx.cgContext,
                        scrollLayout: job.scrollLayout
                    )
                }
            }

            let outFormat = UIGraphicsImageRendererFormat()
            outFormat.scale = job.scale
            outFormat.opaque = true
            let finalImage = UIGraphicsImageRenderer(size: job.cropRect.size, format: outFormat).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: job.cropRect.size))

                // 1. 底层 HTML 课件（+ 固定 AI 卡片）
                job.webBackdrop.draw(in: CGRect(origin: .zero, size: job.cropRect.size))

                // 2. 缓存/增量透明矢量笔迹层
                resolvedInkImage?.draw(in: CGRect(origin: .zero, size: job.cropRect.size))

                // 3. 记忆胶带遮盖条（忠实反映遮盖/揭晓态）
                for tape in job.tapes {
                    let screenRect = job.scrollLayout.displayed(tape.rect, id: tape.id).applying(job.contentToScreen)
                    let shifted = screenRect.offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY)
                    if shifted.intersects(CGRect(origin: .zero, size: job.cropRect.size)) {
                        ctx.cgContext.saveGState()
                        defer { ctx.cgContext.restoreGState() }
                        if let clip = job.scrollLayout.clip(for: tape.id) {
                            guard !clip.isEmpty else { continue }
                            ctx.cgContext.clip(to: clip.applying(job.contentToScreen).offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY))
                        }
                        TapeStyleRenderer.draw(style: tape.style, isRevealed: tape.isRevealed, in: ctx.cgContext, rect: shifted)
                    }
                }

                // 4. 可揭开纸质便签（含手写笔迹与揭开/盖回态）
                for note in job.stickyNotes {
                    let screenRect = job.scrollLayout.displayed(note.rect, id: note.id).applying(job.contentToScreen)
                    let shifted = screenRect.offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY)
                    guard shifted.intersects(CGRect(origin: .zero, size: job.cropRect.size)) else { continue }
                    ctx.cgContext.saveGState()
                    defer { ctx.cgContext.restoreGState() }
                    if let clip = job.scrollLayout.clip(for: note.id) {
                        guard !clip.isEmpty else { continue }
                        ctx.cgContext.clip(to: clip.applying(job.contentToScreen).offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY))
                    }
                    StickyNoteRenderer.draw(note: note, in: ctx.cgContext, rect: shifted)
                }

                // 5. 锚定文本框注释（无编辑边框干扰，纯净呈现文字与底色）
                for box in job.textBoxes {
                    let screenRect = job.scrollLayout.displayed(box.rect, id: box.id).applying(job.contentToScreen)
                    let shifted = screenRect.offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY)
                    guard shifted.intersects(CGRect(origin: .zero, size: job.cropRect.size)) else { continue }

                    ctx.cgContext.saveGState()
                    if let clip = job.scrollLayout.clip(for: box.id) {
                        guard !clip.isEmpty else { ctx.cgContext.restoreGState(); continue }
                        ctx.cgContext.clip(to: clip.applying(job.contentToScreen).offsetBy(dx: -job.cropRect.minX, dy: -job.cropRect.minY))
                    }
                    let cardPath = UIBezierPath(roundedRect: shifted, cornerRadius: 8)
                    if let bg = box.backgroundColor {
                        bg.uiColor.setFill()
                        cardPath.fill()
                    }
                    let scaledFontSize = max(8, CGFloat(box.fontSize) * job.canvasZoom)
                    let font: UIFont = box.isBold
                        ? .boldSystemFont(ofSize: scaledFontSize)
                        : .systemFont(ofSize: scaledFontSize)
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineBreakMode = .byWordWrapping
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: box.textColor.uiColor,
                        .paragraphStyle: paragraph
                    ]
                    let textInset = shifted.insetBy(dx: 8, dy: 6)
                    (box.text as NSString).draw(in: textInset, withAttributes: attrs)
                    ctx.cgContext.restoreGState()
                }
            }
            let fp = hasInteractivePreview
                ? 0
                : PageRenderer.strokePrefixFingerprint(of: job.drawing.strokes, count: job.drawing.strokes.count)
            return (resolvedInkImage, finalImage, incrementalUsed, fp)
        }.value

        guard !isLeavingWorkspace, !isBeingDismissed, !presentingSourceEditor, authoringNavigation == nil,
              workspaceContainerView.bounds == bounds,
              webScene == anchorEngine.lastWebSceneKey,
              editingLayer == anchorEngine.activeEditingLayerKey else { return nil }

        if didIncrementalOrReuse {
            externalIncrementalInkCompositeCountForTesting += 1
        } else {
            externalFullInkCompositeCountForTesting += 1
        }

        if !hasInteractivePreview {
            if let nextInkImage {
                cachedExternalInkLayer = CachedExternalInkLayer(
                    key: inkLayerKey,
                    image: nextInkImage,
                    strokeCount: drawing.strokes.count,
                    prefixFingerprint: nextInkFingerprint,
                    lastStrokeStamp: drawing.strokes.last?.path.creationDate
                )
            } else {
                cachedExternalInkLayer = nil
            }
            externalMirrorInkNeedsFullRedraw = false
        }
        externalMirrorNeedsComposite = false
        externalMirrorLastCompositeAt = CACurrentMediaTime()

        // 独立探针取图才在主线程叠画当前活动笔迹，实际投屏由 ProjectedInkView 逐帧透明叠画避免荧光笔叠色。
        let image: UIImage
        if includeActiveWriting {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            image = UIGraphicsImageRenderer(size: cropRect.size, format: format).image { ctx in
                compositeImage.draw(in: CGRect(origin: .zero, size: cropRect.size))
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: -cropRect.minX, y: -cropRect.minY)
                overlayView.drawActiveWritingForPresentation(in: ctx.cgContext)
                ctx.cgContext.restoreGState()
            }
        } else {
            image = compositeImage
        }

        if isPresentingExternal && !includeActiveWriting {
            projectedInk?.setViewport(cropRect.applying(postTransform.screenToContent))
            lastPresentedHTMLSnapshot = PresentedHTMLSnapshotAnchor(
                cropRect: cropRect,
                contentToScreen: transform.contentToScreen,
                sceneKey: webScene,
                layerKey: editingLayer
            )
        }
        let currentTransform = effectiveAnchorTransform().contentToScreen
        let liveViewport = Self.liveHTMLViewport(
            fromSnapshotTransform: transform.contentToScreen,
            snapshotCropRect: cropRect,
            toCurrentTransform: currentTransform,
            currentCropRect: cropRect
        )
        return HTMLMirrorFrame(image: image, pageSize: cropRect.size, viewport: liveViewport, inkRevision: inkRevision)
    }

    // MARK: - 书架缩略图更新与状态回传

    private func captureCoursewareThumbnail() {
        guard authoringNavigation == nil, !isWebSnapshotInFlight else { return }
        let bounds = webView.bounds
        guard bounds.width > 40, bounds.height > 40 else { return }
        let config = WKSnapshotConfiguration()
        config.rect = bounds
        config.snapshotWidth = 420
        isWebSnapshotInFlight = true
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWebSnapshotInFlight = false
                if !self.webSnapshotWaiters.isEmpty {
                    let next = self.webSnapshotWaiters.removeFirst()
                    next.resume()
                }
                guard let image else { return }
                self.controller.store.updateThumbnail(image, for: self.controller.item.id)
            }
        }
    }

    private func pushObservedStateToController() {
        let lassoSnapshot: CanvasLassoSelectionSnapshot? = overlayView.currentLassoSelectionSnapshot ?? {
            let indices = overlayView.selectedStrokeIndices
            guard !indices.isEmpty else { return nil }
            let visibleStrokes = projectedDrawing.strokes
            var unionBox: CGRect?
            for idx in indices where visibleStrokes.indices.contains(idx) {
                let b = visibleStrokes[idx].renderBounds
                unionBox = unionBox?.union(b) ?? b
            }
            guard let contentBox = unionBox else { return nil }
            let screenBox = contentBox.applying(effectiveAnchorTransform().contentToScreen)
            let handleSide: LassoRotationHandleSide = (overlayView.bounds.height > 10 && screenBox.maxY + 76.0 > overlayView.bounds.height)
                ? .top
                : .bottom
            return CanvasLassoSelectionSnapshot(
                selectedIndices: indices,
                contentBounds: contentBox,
                screenBounds: screenBox,
                rotationHandleSide: handleSide
            )
        }()

        let normalizedDeg = overlayView.rulerView.angleDegrees

        controller.syncObservedState(
            sceneKey: anchorEngine.document.activeSceneKey,
            sceneTitle: currentSceneTitle,
            lastWebSceneKey: anchorEngine.lastWebSceneKey,
            isManualLayerLocked: anchorEngine.isManualLayerLocked,
            knownScenes: anchorEngine.nonEmptySceneKeys,
            isGlobalBlackboard: anchorEngine.document.isGlobalBlackboardActive,
            canUndo: canvasUndoManager.canUndo,
            canRedo: canvasUndoManager.canRedo,
            hasUnsavedChanges: !dirtySceneKeys.isEmpty,
            isWebLoading: authoringNavigation != nil || webView?.isLoading == true,
            canGoBack: webView?.canGoBack ?? false,
            canGoForward: webView?.canGoForward ?? false,
            webError: lastWebError,
            lasso: lassoSnapshot,
            selectedImage: buildSelectedImageSnapshot(),
            projection: currentProjectionLayout,
            isPresenting: isPresentingExternal,
            rulerAngle: normalizedDeg
        )
    }

    // MARK: - HTML 贴图持久化、编辑操作、笔迹绑定联动与跨滚动窗口重归属

    private func canvasImagesDirectoryURL() -> URL {
        let dir = controller.store.annotationsRootURL
            .appending(path: controller.item.id.uuidString.lowercased(), directoryHint: .isDirectory)
            .appending(path: "html_images", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func canvasImagesManifestURL(sceneKey: String) -> URL {
        let safe = sceneKey.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let prefix = safe.isEmpty ? "default" : String(safe.prefix(64))
        return canvasImagesDirectoryURL().appending(path: "manifest_\(prefix).json")
    }

    private func loadCanvasImagesFromDisk(sceneKey: String) -> [HTMLCanvasImageItem] {
        let url = canvasImagesManifestURL(sceneKey: sceneKey)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([HTMLCanvasImageItem].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistCanvasImagesToDisk() {
        let key = anchorEngine.activeEditingLayerKey
        let url = canvasImagesManifestURL(sceneKey: key)
        if currentCanvasImages.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let data = try? JSONEncoder().encode(currentCanvasImages) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func resolveUIImage(for item: HTMLCanvasImageItem) -> UIImage? {
        if let cached = canvasImageCache[item.imageFileName] {
            return cached
        }
        let fileURL = canvasImagesDirectoryURL().appending(path: item.imageFileName)
        guard let data = try? Data(contentsOf: fileURL), let image = UIImage(data: data) else {
            return nil
        }
        canvasImageCache[item.imageFileName] = image
        return image
    }

    private func saveImageFile(_ image: UIImage) -> String? {
        let fileName = "\(UUID().uuidString.lowercased()).png"
        let fileURL = canvasImagesDirectoryURL().appending(path: fileName)
        guard let data = image.pngData() ?? image.jpegData(compressionQuality: 0.92) else { return nil }
        do {
            try data.write(to: fileURL, options: .atomic)
            canvasImageCache[fileName] = image
            return fileName
        } catch {
            return nil
        }
    }

    private func syncCanvasImageLayer(transform: InkAnchorTransform) {
        imageLayerView.sync(
            items: currentCanvasImages,
            scrollLayout: scrollLayout,
            transform: transform,
            imageProvider: { [weak self] item in self?.resolveUIImage(for: item) }
        )
    }

    private func buildSelectedImageSnapshot() -> HTMLCanvasImageSelectionSnapshot? {
        guard let id = selectedImageID,
              let item = currentCanvasImages.first(where: { $0.id == id }) else { return nil }
        let transform = effectiveAnchorTransform()
        let screenRect = scrollLayout.displayed(item.rect, id: item.id).applying(transform.contentToScreen)
        let sorted = currentCanvasImages.sorted {
            if $0.zIndex != $1.zIndex { return $0.zIndex < $1.zIndex }
            return $0.updatedAt < $1.updatedAt
        }
        let pos = sorted.firstIndex(where: { $0.id == id }) ?? 0
        return HTMLCanvasImageSelectionSnapshot(
            item: item,
            screenBounds: screenRect,
            isCropping: isCroppingSelectedImage,
            canBringForward: pos + 1 < sorted.count,
            canSendBackward: pos > 0
        )
    }

    private func syncSelectedImageOverlayAndController() {
        if let id = selectedImageID,
           let item = currentCanvasImages.first(where: { $0.id == id }) {
            let transform = effectiveAnchorTransform()
            let screenRect = scrollLayout.displayed(item.rect, id: item.id).applying(transform.contentToScreen)
            overlayView.syncSelectedImageOverlay(
                id: id,
                screenRect: screenRect,
                rotation: item.rotation,
                isLocked: item.isLocked,
                isCropping: isCroppingSelectedImage,
                cropRect: item.cropRect
            )
        } else {
            overlayView.syncSelectedImageOverlay(id: nil, screenRect: nil)
        }
    }

    private func hitTestCanvasImage(atScreenPoint screenPoint: CGPoint) -> UUID? {
        guard !currentCanvasImages.isEmpty else { return nil }
        let transform = effectiveAnchorTransform()
        let sorted = currentCanvasImages.sorted {
            if $0.zIndex != $1.zIndex { return $0.zIndex > $1.zIndex }
            return $0.updatedAt > $1.updatedAt
        }
        for item in sorted {
            let displayed = scrollLayout.displayed(item.rect, id: item.id)
            if let clip = scrollLayout.clip(for: item.id),
               !clip.applying(transform.contentToScreen).contains(screenPoint) {
                continue
            }
            let screenRect = displayed.applying(transform.contentToScreen)
            let center = CGPoint(x: screenRect.midX, y: screenRect.midY)
            let dx = screenPoint.x - center.x
            let dy = screenPoint.y - center.y
            let cosA = cos(-item.rotation), sinA = sin(-item.rotation)
            let localX = dx * cosA - dy * sinA
            let localY = dx * sinA + dy * cosA
            if abs(localX) <= screenRect.width * 0.5 + 4 && abs(localY) <= screenRect.height * 0.5 + 4 {
                return item.id
            }
        }
        return nil
    }

    private func selectCanvasImage(id: UUID) {
        overlayView.clearLassoSelection()
        overlayView.shapeControls.dismiss()
        selectedImageID = id
        isCroppingSelectedImage = false
        syncSelectedImageOverlayAndController()
        pushObservedStateToController()
    }

    func deselectImage() {
        guard selectedImageID != nil || isCroppingSelectedImage else { return }
        if isCroppingSelectedImage, let id = selectedImageID {
            let pending = overlayView.pendingImageCropRect
            isCroppingSelectedImage = false
            let isModified = abs(pending.minX) > 0.002 || abs(pending.minY) > 0.002
                || abs(pending.width - 1) > 0.002 || abs(pending.height - 1) > 0.002
            if isModified {
                commitSelectedImageCrop(id: id, cropRect: pending)
            }
        }
        selectedImageID = nil
        isCroppingSelectedImage = false
        syncSelectedImageOverlayAndController()
        pushObservedStateToController()
    }

    @discardableResult
    func pasteFromClipboard(atContentPoint point: CGPoint? = nil) -> Bool {
        let pb = UIPasteboard.general
        if let image = pb.image {
            insertImage(image, atContentPoint: point)
            return true
        }
        if let text = pb.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let target = point ?? CGPoint(
                x: workspaceContainerView.bounds.midX,
                y: workspaceContainerView.bounds.midY
            ).applying(effectiveAnchorTransform().screenToContent)
            let rect = CGRect(x: max(12, target.x - 120), y: max(12, target.y - 44), width: 240, height: 92)
            let box = TextAnnotation(rect: rect, text: text, fontSize: 16, textColor: controller.brush.color)
            addTextBox(box, focusImmediately: false)
            return true
        }
        return false
    }

    func insertImage(_ image: UIImage, atContentPoint point: CGPoint? = nil) {
        guard let fileName = saveImageFile(image) else { return }
        let transform = effectiveAnchorTransform()
        let viewport = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let anchorContentPoint = point ?? CGPoint(x: viewport.midX, y: viewport.midY).applying(transform.screenToContent)

        let aspect = max(0.2, min(5.0, image.size.width / max(image.size.height, 1)))
        let maxW: CGFloat
        if let pane = scrollLayout.region(at: anchorContentPoint, tolerance: 6) {
            maxW = min(320, max(140, pane.containerRect.width * 0.82))
        } else {
            maxW = min(360, max(180, viewport.width * 0.42 / max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)))
        }
        var targetW = maxW
        var targetH = targetW / aspect
        if targetH > 420 {
            targetH = 420
            targetW = targetH * aspect
        }
        let displayedRect = CGRect(
            x: anchorContentPoint.x - targetW * 0.5,
            y: anchorContentPoint.y - targetH * 0.5,
            width: targetW,
            height: targetH
        )
        let nextZ = (currentCanvasImages.map(\.zIndex).max() ?? 0) + 1
        let itemID = UUID()
        let anchor = scrollLayout.registerItem(itemID, atAnchorPoint: anchorContentPoint)
        let storedRect = scrollLayout.stored(displayedRect, id: itemID)
        let item = HTMLCanvasImageItem(id: itemID, imageFileName: fileName, rect: storedRect, zIndex: nextZ)

        applyCanvasImageMutation(
            nextImages: currentCanvasImages + [item],
            anchorOverrides: [itemID: anchor],
            actionName: "粘贴图片",
            selectAfter: itemID
        )
        InkBridgeDiagnosticLogger.shared.log(
            .canvas,
            action: "html_image_insert",
            detail: "container=\(anchor?.containerId ?? "root") size=\(Int(targetW))x\(Int(targetH))"
        )
    }

    private func applyCanvasImageMutation(
        nextImages: [HTMLCanvasImageItem],
        anchorOverrides: [UUID: HTMLScrollAnchor?] = [:],
        nextDrawing: PKDrawing? = nil,
        nextStrokeAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot? = nil,
        actionName: String,
        selectAfter: UUID? = nil
    ) {
        let prevImages = currentCanvasImages
        var prevAnchorOverrides: [UUID: HTMLScrollAnchor?] = [:]
        for key in anchorOverrides.keys {
            prevAnchorOverrides[key] = scrollLayout.itemAnchor(for: key)
        }
        let prevDrawing = currentContentDrawing
        let prevStrokeAnchors = scrollLayout.strokeAnchorSnapshot

        performAtomicHTMLUndoStep {
            currentCanvasImages = nextImages
            for (id, anchor) in anchorOverrides {
                scrollLayout.setItemAnchor(anchor, for: id)
            }
            if let nextStrokeAnchors {
                scrollLayout.restoreStrokeAnchors(nextStrokeAnchors)
            }
            if let nextDrawing {
                currentContentDrawing = nextDrawing
                isDrawingDataDirty = true
            }
            syncScrollLayout()
            persistScrollAnchors()
            persistCanvasImagesToDisk()

            if let selectAfter, currentCanvasImages.contains(where: { $0.id == selectAfter }) {
                selectedImageID = selectAfter
            } else if let cur = selectedImageID, !currentCanvasImages.contains(where: { $0.id == cur }) {
                selectedImageID = nil
                isCroppingSelectedImage = false
            }

            canvasUndoManager.registerUndo(withTarget: self) { target in
                target.applyCanvasImageMutation(
                    nextImages: prevImages,
                    anchorOverrides: prevAnchorOverrides,
                    nextDrawing: nextDrawing == nil ? nil : prevDrawing,
                    nextStrokeAnchors: nextStrokeAnchors == nil ? nil : prevStrokeAnchors,
                    actionName: actionName,
                    selectAfter: prevImages.contains(where: { $0.id == target.selectedImageID }) ? target.selectedImageID : nil
                )
            }
            canvasUndoManager.setActionName(actionName)
        }

        applyCurrentTransformToAllLayers()
        markActiveLayerDirty()
        persistActiveLayerIfDirty()
        triggerExternalMirrorRefresh(needsWebCapture: true, needsFullInkRedraw: true)
        pushObservedStateToController()
    }

    private func mutateSelectedImage(actionName: String, _ transform: (inout HTMLCanvasImageItem) -> Void) {
        guard let id = selectedImageID,
              let idx = currentCanvasImages.firstIndex(where: { $0.id == id }) else { return }
        var updated = currentCanvasImages
        transform(&updated[idx])
        updated[idx].updatedAt = Date()
        applyCanvasImageMutation(nextImages: updated, actionName: actionName, selectAfter: id)
    }

    func toggleSelectedImageCropping() {
        guard let id = selectedImageID else { return }
        if isCroppingSelectedImage {
            let pending = overlayView.pendingImageCropRect
            isCroppingSelectedImage = false
            let isModified = abs(pending.minX) > 0.002 || abs(pending.minY) > 0.002
                || abs(pending.width - 1) > 0.002 || abs(pending.height - 1) > 0.002
            if isModified {
                commitSelectedImageCrop(id: id, cropRect: pending)
                return
            }
        } else {
            isCroppingSelectedImage = true
            overlayView.resetPendingImageCropRect()
        }
        syncSelectedImageOverlayAndController()
        pushObservedStateToController()
    }

    func resetSelectedImageCrop() {
        guard let id = selectedImageID,
              let item = currentCanvasImages.first(where: { $0.id == id }) else { return }
        overlayView.resetPendingImageCropRect()
        let fullCrop = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard item.cropRect != fullCrop else {
            syncSelectedImageOverlayAndController()
            return
        }
        let oldDisplayed = scrollLayout.displayed(item.rect, id: id)
        let restoredAspect: CGFloat = {
            if let raw = resolveUIImage(for: item) {
                return max(0.05, raw.size.width / max(raw.size.height, 1))
            }
            let safeW = oldDisplayed.width / max(item.cropRect.width, 0.05)
            let safeH = oldDisplayed.height / max(item.cropRect.height, 0.05)
            return max(0.05, safeW / max(safeH, 1))
        }()
        let restoredW = max(oldDisplayed.width, oldDisplayed.width / max(item.cropRect.width, 0.12))
        let transform = effectiveAnchorTransform()
        let viewport = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let maxArea = scrollLayout.region(at: CGPoint(x: oldDisplayed.midX, y: oldDisplayed.midY), tolerance: 6)?.containerRect
            ?? viewport.applying(transform.screenToContent)
        var nextW = min(restoredW, max(120, maxArea.width))
        var nextH = nextW / restoredAspect
        if nextH > max(120, maxArea.height) {
            nextH = max(120, maxArea.height)
            nextW = nextH * restoredAspect
        }
        let restoredDisplayed = CGRect(
            x: oldDisplayed.midX - nextW * 0.5,
            y: oldDisplayed.midY - nextH * 0.5,
            width: nextW,
            height: nextH
        )
        let restoredStored = scrollLayout.stored(restoredDisplayed, id: id)
        mutateSelectedImage(actionName: "重置图片裁剪") { target in
            target.cropRect = fullCrop
            target.rect = restoredStored
        }
    }

    private func commitSelectedImageCrop(id: UUID, cropRect subCrop: CGRect) {
        guard let idx = currentCanvasImages.firstIndex(where: { $0.id == id }) else { return }
        let clampedX = min(max(subCrop.minX, 0), 0.92)
        let clampedY = min(max(subCrop.minY, 0), 0.92)
        let clampedSub = CGRect(
            x: clampedX,
            y: clampedY,
            width: max(0.08, min(1 - clampedX, subCrop.width)),
            height: max(0.08, min(1 - clampedY, subCrop.height))
        )
        var updated = currentCanvasImages
        let item = updated[idx]
        let oldCrop = item.cropRect

        // 将用户当前视觉子选区按水平/垂直翻转状态映射回原图归一化坐标，并与已有 cropRect 组合
        let ux0 = item.flipHorizontal ? (1 - clampedSub.maxX) : clampedSub.minX
        let ux1 = item.flipHorizontal ? (1 - clampedSub.minX) : clampedSub.maxX
        let uy0 = item.flipVertical ? (1 - clampedSub.maxY) : clampedSub.minY
        let uy1 = item.flipVertical ? (1 - clampedSub.minY) : clampedSub.maxY
        let nextCrop = CGRect(
            x: min(max(oldCrop.minX + ux0 * oldCrop.width, 0), 0.95),
            y: min(max(oldCrop.minY + uy0 * oldCrop.height, 0), 0.95),
            width: max(0.04, min(1, (ux1 - ux0) * oldCrop.width)),
            height: max(0.04, min(1, (uy1 - uy0) * oldCrop.height))
        )

        // 按裁剪子区 1:1 等比缩小并原地重定位 rect，彻底消除裁剪后的比例拉伸变形
        let oldDisplayed = scrollLayout.displayed(item.rect, id: id)
        let localDx = (clampedSub.midX - 0.5) * oldDisplayed.width
        let localDy = (clampedSub.midY - 0.5) * oldDisplayed.height
        let cosA = cos(item.rotation)
        let sinA = sin(item.rotation)
        let worldDx = localDx * cosA - localDy * sinA
        let worldDy = localDx * sinA + localDy * cosA
        let newW = max(24, oldDisplayed.width * clampedSub.width)
        let newH = max(24, oldDisplayed.height * clampedSub.height)
        let newDisplayed = CGRect(
            x: oldDisplayed.midX + worldDx - newW * 0.5,
            y: oldDisplayed.midY + worldDy - newH * 0.5,
            width: newW,
            height: newH
        )

        updated[idx].cropRect = nextCrop
        updated[idx].rect = scrollLayout.stored(newDisplayed, id: id)
        updated[idx].updatedAt = Date()
        applyCanvasImageMutation(nextImages: updated, actionName: "裁剪图片", selectAfter: id)
    }

    func duplicateSelectedImage() {
        guard let id = selectedImageID,
              let source = currentCanvasImages.first(where: { $0.id == id }) else { return }
        var copy = source
        copy.id = UUID()
        copy.rect = source.rect.offsetBy(dx: 24, dy: 24)
        copy.zIndex = (currentCanvasImages.map(\.zIndex).max() ?? 0) + 1
        copy.isLocked = false
        copy.updatedAt = Date()
        let inheritedAnchor = scrollLayout.itemAnchor(for: source.id)
        applyCanvasImageMutation(
            nextImages: currentCanvasImages + [copy],
            anchorOverrides: [copy.id: inheritedAnchor],
            actionName: "复制图片副本",
            selectAfter: copy.id
        )
    }

    func copySelectedImage() {
        guard let id = selectedImageID,
              let item = currentCanvasImages.first(where: { $0.id == id }),
              let raw = resolveUIImage(for: item) else { return }
        UIPasteboard.general.image = raw
    }

    func cutSelectedImage() {
        copySelectedImage()
        deleteSelectedImage()
    }

    func toggleSelectedImageLock() {
        isCroppingSelectedImage = false
        mutateSelectedImage(actionName: "锁定或解锁图片") { item in
            item.isLocked.toggle()
        }
    }

    func bringSelectedImageForward() {
        reorderSelectedImage(step: 1, actionName: "图片上移一层")
    }

    func sendSelectedImageBackward() {
        reorderSelectedImage(step: -1, actionName: "图片下移一层")
    }

    func bringSelectedImageToFront() {
        guard let id = selectedImageID else { return }
        let maxZ = currentCanvasImages.map(\.zIndex).max() ?? 0
        mutateSelectedImage(actionName: "图片置于顶层") { item in
            if item.id == id { item.zIndex = maxZ + 1 }
        }
    }

    func sendSelectedImageToBack() {
        guard let id = selectedImageID else { return }
        let minZ = currentCanvasImages.map(\.zIndex).min() ?? 0
        mutateSelectedImage(actionName: "图片置于底层") { item in
            if item.id == id { item.zIndex = minZ - 1 }
        }
    }

    private func reorderSelectedImage(step: Int, actionName: String) {
        guard let id = selectedImageID else { return }
        var sorted = currentCanvasImages.sorted {
            if $0.zIndex != $1.zIndex { return $0.zIndex < $1.zIndex }
            return $0.updatedAt < $1.updatedAt
        }
        guard let idx = sorted.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = min(max(idx + step, 0), sorted.count - 1)
        guard targetIdx != idx else { return }
        sorted.swapAt(idx, targetIdx)
        for i in sorted.indices { sorted[i].zIndex = i + 1 }
        applyCanvasImageMutation(nextImages: sorted, actionName: actionName, selectAfter: id)
    }

    func deleteSelectedImage() {
        guard let id = selectedImageID else { return }
        let nextImages = currentCanvasImages.filter { $0.id != id }
        isCroppingSelectedImage = false
        selectedImageID = nil
        applyCanvasImageMutation(
            nextImages: nextImages,
            anchorOverrides: [id: nil],
            actionName: "删除图片",
            selectAfter: nil
        )
    }

    func toggleSelectedImageInkStamp() {
        guard let id = selectedImageID,
              let item = currentCanvasImages.first(where: { $0.id == id }),
              let rawImage = resolveUIImage(for: item) else { return }
        let displayed = scrollLayout.displayed(item.rect, id: id)
        let generatedStrokes = HTMLCanvasImageLayerView.vectorizeImageToPKStrokes(
            source: rawImage,
            item: item,
            displayedRect: displayed
        )
        guard !generatedStrokes.isEmpty else {
            // 极端纯白空图时保留原位图并切换标记，不静默清空用户素材
            mutateSelectedImage(actionName: "转换图片墨印") { $0.isInkStamp.toggle() }
            return
        }

        let prevStrokeAnchors = scrollLayout.strokeAnchorSnapshot
        let itemAnchor = scrollLayout.itemAnchor(for: id)
        scrollLayout.assignStrokes(generatedStrokes, to: itemAnchor)
        let nextProjected = PKDrawing(strokes: projectedDrawing.strokes + generatedStrokes)
        let nextStoredDrawing = scrollLayout.stored(nextProjected)
        let nextStrokeAnchors = scrollLayout.strokeAnchorSnapshot
        scrollLayout.restoreStrokeAnchors(prevStrokeAnchors)

        let nextImages = currentCanvasImages.filter { $0.id != id }
        isCroppingSelectedImage = false
        selectedImageID = nil

        applyCanvasImageMutation(
            nextImages: nextImages,
            anchorOverrides: [id: nil],
            nextDrawing: nextStoredDrawing,
            nextStrokeAnchors: nextStrokeAnchors,
            actionName: "转换为墨印",
            selectAfter: nil
        )
        InkBridgeDiagnosticLogger.shared.log(
            .canvas,
            action: "html_image_vectorize_ink_stamp",
            detail: "strokes=\(generatedStrokes.count) container=\(itemAnchor?.containerId ?? "root")"
        )
    }

    func flipSelectedImageHorizontal() {
        mutateSelectedImage(actionName: "水平翻转图片") { $0.flipHorizontal.toggle() }
    }

    func flipSelectedImageVertical() {
        mutateSelectedImage(actionName: "垂直翻转图片") { $0.flipVertical.toggle() }
    }

    func fitSelectedImageToPage() {
        guard let id = selectedImageID,
              let item = currentCanvasImages.first(where: { $0.id == id }) else { return }
        let transform = effectiveAnchorTransform()
        let viewport = workspaceContainerView.bounds.isEmpty ? view.bounds : workspaceContainerView.bounds
        let displayed = scrollLayout.displayed(item.rect, id: id)
        let center = CGPoint(x: displayed.midX, y: displayed.midY)
        // 0 边距填满当前所属滚动容器或整页可视区，确保至少一对对边 100% 贴边零留白
        let targetArea: CGRect
        if let pane = scrollLayout.region(at: center, tolerance: 6),
           pane.containerRect.width > 1, pane.containerRect.height > 1 {
            targetArea = pane.containerRect
        } else {
            targetArea = viewport.applying(transform.screenToContent)
        }
        let trueAspect: CGFloat = {
            if let raw = resolveUIImage(for: item) {
                let pixelW = max(1, raw.size.width * max(item.cropRect.width, 0.01))
                let pixelH = max(1, raw.size.height * max(item.cropRect.height, 0.01))
                return max(0.05, pixelW / pixelH)
            }
            return max(0.05, displayed.width / max(displayed.height, 1))
        }()
        var nextW = targetArea.width
        var nextH = nextW / trueAspect
        if nextH > targetArea.height && targetArea.height > 1 {
            nextH = targetArea.height
            nextW = nextH * trueAspect
        }
        let fittedDisplayed = CGRect(
            x: targetArea.midX - nextW * 0.5,
            y: targetArea.midY - nextH * 0.5,
            width: nextW,
            height: nextH
        )
        let fittedStored = scrollLayout.stored(fittedDisplayed, id: id)
        mutateSelectedImage(actionName: "图片适合页面") { target in
            target.rect = fittedStored
            target.rotation = 0
        }
    }

    func toggleSelectedImageTextWrap() {
        mutateSelectedImage(actionName: "切换文本绕排") { $0.textWrapEnabled.toggle() }
    }

    func toggleSelectedImageRoundedCorners() {
        mutateSelectedImage(actionName: "切换图片圆角") { $0.isRoundedCorners.toggle() }
    }

    func toggleSelectedImageCaption() {
        mutateSelectedImage(actionName: "切换说明文字") { $0.captionEnabled.toggle() }
    }

    func updateSelectedImageCaption(_ text: String) {
        mutateSelectedImage(actionName: "编辑图片说明") { item in
            item.captionEnabled = true
            item.captionText = text
        }
    }

    /// 查找附着在图片区域上方（≥60% 采样点落入图片旋转包围盒内）的手写笔迹索引，用于拖动/缩放/旋转联动与跨滚动窗口同步迁移。
    private func boundStrokeIndices(for item: HTMLCanvasImageItem, displayedRect: CGRect, in drawing: PKDrawing) -> [Int] {
        let center = CGPoint(x: displayedRect.midX, y: displayedRect.midY)
        let halfW = displayedRect.width * 0.5 + 4
        let halfH = displayedRect.height * 0.5 + 4
        let cosA = cos(-item.rotation), sinA = sin(-item.rotation)
        let itemAnchorId = scrollLayout.itemAnchor(for: item.id)?.containerId

        var matched: [Int] = []
        for (idx, stroke) in drawing.strokes.enumerated() {
            if let strokeAnchorId = scrollLayout.scrollAnchor(for: stroke)?.containerId,
               let itemAnchorId, strokeAnchorId != itemAnchorId {
                continue
            }
            var total = 0
            var inside = 0
            for sample in stroke.path.interpolatedPoints(by: .distance(8)) {
                total += 1
                let pt = sample.location.applying(stroke.transform)
                let dx = pt.x - center.x
                let dy = pt.y - center.y
                let lx = dx * cosA - dy * sinA
                let ly = dx * sinA + dy * cosA
                if abs(lx) <= halfW && abs(ly) <= halfH {
                    inside += 1
                }
            }
            if total > 0 && Double(inside) >= 0.6 * Double(total) {
                matched.append(idx)
            }
        }
        return matched
    }

    private func beginImageTransformSessionIfNeeded(id: UUID) -> ActiveImageTransformSession? {
        if let existing = activeImageTransform, existing.imageID == id {
            return existing
        }
        guard let item = currentCanvasImages.first(where: { $0.id == id }) else { return nil }
        let displayedRect = scrollLayout.displayed(item.rect, id: id)
        let visible = projectedDrawing
        let boundIndices = boundStrokeIndices(for: item, displayedRect: displayedRect, in: visible)
        let session = ActiveImageTransformSession(
            imageID: id,
            initialItem: item,
            initialDisplayedRect: displayedRect,
            initialItemAnchor: scrollLayout.itemAnchor(for: id),
            initialDrawing: currentContentDrawing,
            initialStrokeAnchors: scrollLayout.strokeAnchorSnapshot,
            boundStrokeIndices: boundIndices
        )
        activeImageTransform = session
        scrollLayout.setPreviewUnclippedItem(id)
        let boundStrokes = boundIndices.compactMap { visible.strokes.indices.contains($0) ? visible.strokes[$0] : nil }
        if !boundStrokes.isEmpty {
            scrollLayout.setPreviewUnclipped(boundStrokes)
        }
        return session
    }

    private func imageAffineDelta(
        from initialRect: CGRect,
        initialRotation: CGFloat,
        to nextRect: CGRect,
        nextRotation: CGFloat
    ) -> CGAffineTransform {
        let sx = nextRect.width / max(initialRect.width, 1)
        let sy = nextRect.height / max(initialRect.height, 1)
        let scale = (sx + sy) * 0.5
        let dRot = nextRotation - initialRotation
        return CGAffineTransform(translationX: -initialRect.midX, y: -initialRect.midY)
            .concatenating(CGAffineTransform(rotationAngle: -initialRotation))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: initialRotation + dRot))
            .concatenating(CGAffineTransform(translationX: nextRect.midX, y: nextRect.midY))
    }

    private func applyImageTransformFrame(
        session: ActiveImageTransformSession,
        nextDisplayedRect: CGRect,
        nextRotation: CGFloat,
        phase: HTMLCanvasImageTransformPhase,
        actionName: String
    ) {
        let id = session.imageID
        let transform = effectiveAnchorTransform()
        let delta = imageAffineDelta(
            from: session.initialDisplayedRect,
            initialRotation: session.initialItem.rotation,
            to: nextDisplayedRect,
            nextRotation: nextRotation
        )

        switch phase {
        case .began:
            break
        case .changed:
            var previewItem = session.initialItem
            previewItem.rect = scrollLayout.stored(nextDisplayedRect, id: id)
            previewItem.rotation = nextRotation
            imageLayerView.previewItem(previewItem, scrollLayout: scrollLayout)

            if !session.boundStrokeIndices.isEmpty {
                var strokes = scrollLayout.projected(session.initialDrawing).strokes
                for idx in session.boundStrokeIndices where strokes.indices.contains(idx) {
                    strokes[idx] = InkLasso.changed(strokes[idx], by: delta)
                }
                renderContentDrawingToPKCanvas(PKDrawing(strokes: strokes), transform: transform)
            }

        case .cancelled:
            activeImageTransform = nil
            scrollLayout.setPreviewUnclippedItem(nil)
            scrollLayout.clearPreviewUnclipped()
            applyCurrentTransformToAllLayers()

        case .ended:
            activeImageTransform = nil
            scrollLayout.setPreviewUnclippedItem(nil)
            scrollLayout.clearPreviewUnclipped()

            let dropCenter = CGPoint(x: nextDisplayedRect.midX, y: nextDisplayedRect.midY)
            let prevVisibleStrokes = scrollLayout.projected(session.initialDrawing).strokes
            var nextProjectedStrokes = prevVisibleStrokes
            var movedStrokes: [PKStroke] = []
            for idx in session.boundStrokeIndices where nextProjectedStrokes.indices.contains(idx) {
                let moved = InkLasso.changed(nextProjectedStrokes[idx], by: delta)
                nextProjectedStrokes[idx] = moved
                movedStrokes.append(moved)
            }

            // 跨滚动窗口拖拽自动切换图片与附着笔迹的归属窗口锚点
            let newAnchor = scrollLayout.reanchorItem(id, toDropPoint: dropCenter)
            if !movedStrokes.isEmpty {
                scrollLayout.assignStrokes(movedStrokes, to: newAnchor)
            }
            if session.initialItemAnchor?.containerId != newAnchor?.containerId {
                InkBridgeDiagnosticLogger.shared.log(
                    .canvas,
                    action: "html_image_reanchor",
                    detail: "from=\(session.initialItemAnchor?.containerId ?? "root") to=\(newAnchor?.containerId ?? "root") boundStrokes=\(movedStrokes.count)"
                )
            }
            let storedRect = scrollLayout.stored(nextDisplayedRect, id: id)
            let storedDrawing: PKDrawing? = movedStrokes.isEmpty
                ? nil
                : scrollLayout.stored(PKDrawing(strokes: nextProjectedStrokes))
            let nextStrokeAnchors: CoursewareScrollLayout.StrokeAnchorSnapshot? = movedStrokes.isEmpty
                ? nil
                : scrollLayout.strokeAnchorSnapshot

            var nextImages = currentCanvasImages
            if let idx = nextImages.firstIndex(where: { $0.id == id }) {
                nextImages[idx].rect = storedRect
                nextImages[idx].rotation = nextRotation
                nextImages[idx].updatedAt = Date()
            }

            scrollLayout.setItemAnchor(session.initialItemAnchor, for: id)
            scrollLayout.restoreStrokeAnchors(session.initialStrokeAnchors)

            applyCanvasImageMutation(
                nextImages: nextImages,
                anchorOverrides: [id: newAnchor],
                nextDrawing: storedDrawing,
                nextStrokeAnchors: nextStrokeAnchors,
                actionName: actionName,
                selectAfter: id
            )
        }
    }

    private func handleSelectedImageMove(id: UUID, screenDelta: CGSize, phase: HTMLCanvasImageTransformPhase) {
        guard let session = beginImageTransformSessionIfNeeded(id: id) else { return }
        let zoom = max(hypot(effectiveAnchorTransform().contentToScreen.a, effectiveAnchorTransform().contentToScreen.b), 0.1)
        let nextDisplayed = session.initialDisplayedRect.offsetBy(dx: screenDelta.width / zoom, dy: screenDelta.height / zoom)
        applyImageTransformFrame(
            session: session,
            nextDisplayedRect: nextDisplayed,
            nextRotation: session.initialItem.rotation,
            phase: phase,
            actionName: "移动图片"
        )
    }

    private func handleSelectedImageResize(id: UUID, screenRect: CGRect, phase: HTMLCanvasImageTransformPhase) {
        guard let session = beginImageTransformSessionIfNeeded(id: id) else { return }
        let nextDisplayed = screenRect.applying(effectiveAnchorTransform().screenToContent)
        applyImageTransformFrame(
            session: session,
            nextDisplayedRect: nextDisplayed,
            nextRotation: session.initialItem.rotation,
            phase: phase,
            actionName: "缩放图片"
        )
    }

    private func handleSelectedImageRotate(id: UUID, rotation: CGFloat, phase: HTMLCanvasImageTransformPhase) {
        guard let session = beginImageTransformSessionIfNeeded(id: id) else { return }
        applyImageTransformFrame(
            session: session,
            nextDisplayedRect: session.initialDisplayedRect,
            nextRotation: rotation,
            phase: phase,
            actionName: "旋转图片"
        )
    }
}

// MARK: - Skydive 实时语音无冲突原生 PencilKit 笔迹提交桥接

extension HTMLCoursewareViewController: HTMLLiveInkCommitDelegate {
    var isUserActivelyWritingOnHTML: Bool {
        pencilCaptureRecognizer.isPencilTouching || overlayView.isUserActivelyWriting
    }

    var activeHTMLSceneKey: String {
        anchorEngine.activeEditingLayerKey
    }

    var htmlViewportBounds: CGRect {
        workspaceContainerView.bounds
    }

    var htmlInkViewportView: UIView { workspaceContainerView }

    var htmlBlankSlots: [RealtimeBlankSlot] {
        latestLandmarksGeometrySignature == htmlViewportGeometrySignature ? latestHTMLBlankSlots : []
    }

    var occupiedHTMLViewportRects: [CGRect] {
        let activeStickyRects = visibleStickyNotesInViewport()
            .filter { !$0.isPeeled }
            .map(\.viewportRect)
        return latestOccupiedHTMLViewportRects + activeStickyRects
    }

    var preferredHTMLBlankViewportZones: [CGRect] {
        latestPreferredHTMLBlankViewportZones
    }

    var htmlPageLandmarks: [RealtimePageLandmark] {
        latestHTMLPageLandmarks
    }

    var areHTMLPageLandmarksStale: Bool {
        (latestHTMLPageLandmarks.isEmpty && latestHTMLBlankSlots.isEmpty) || latestLandmarksGeometrySignature != htmlViewportGeometrySignature
    }

    fileprivate func invalidateCachedLiveVoiceDOMContext() {
        latestHTMLPageLandmarks.removeAll()
        latestHTMLBlankSlots.removeAll()
        latestOccupiedHTMLViewportRects.removeAll()
        latestPreferredHTMLBlankViewportZones.removeAll()
        latestLandmarksGeometrySignature = nil
    }

    /// 0ms 轻量视口几何签名：同章节内用户发生任何网页滚动（`scrollView.contentOffset` / 内部容器 `scrollX/Y` / `#124` 多栏 `scrollLayout.regions`）
    /// 或双指缩放（`zoomScale`）时立即变化，彻底杜绝滚动后误复用旧截图与旧 DOM 锚点坐标。
    var htmlViewportGeometrySignature: String {
        let bounds = workspaceContainerView.bounds
        let scroll = webView?.scrollView
        let ox = Int(((scroll?.contentOffset.x ?? 0) / 2.0).rounded())
        let oy = Int(((scroll?.contentOffset.y ?? 0) / 2.0).rounded())
        let zs = Int(((scroll?.zoomScale ?? 1.0) * 100.0).rounded())
        let vp = anchorEngine.viewportState
        let bx = Int((vp.scrollX / 2.0).rounded())
        let by = Int((vp.scrollY / 2.0).rounded())
        let w = Int(bounds.width.rounded())
        let h = Int(bounds.height.rounded())
        let regions = scrollLayout.regions
        if regions.isEmpty {
            return "\(anchorEngine.activeEditingLayerKey)|\(w)x\(h)|z:\(zs)|o:\(ox),\(oy)|b:\(bx),\(by)"
        }
        let regSig = regions.map { reg in
            "\(reg.containerId):\(Int((reg.scrollX / 2.0).rounded())),\(Int((reg.scrollY / 2.0).rounded()))"
        }.joined(separator: ";")
        return "\(anchorEngine.activeEditingLayerKey)|\(w)x\(h)|z:\(zs)|o:\(ox),\(oy)|b:\(bx),\(by)|r:\(regSig)"
    }

    func visibleLivePlots(staged: [PKStroke]) -> [LiveVoicePlot] {
        LiveVoicePlot.read(projectedDrawing.strokes + staged,
                           toViewport: effectiveAnchorTransform().contentToScreen, clip: workspaceContainerView.bounds)
    }

    func visibleLivePolygons(staged: [PKStroke]) -> [LiveVoicePolygon] {
        let transform = effectiveAnchorTransform().contentToScreen
        let viewport = workspaceContainerView
        var polygons = LiveVoicePolygon.read(projectedDrawing.strokes + staged, on: .html,
                                               toViewport: transform, visible: viewport.bounds)
        for note in anchorEngine.currentEditingLayer.stickyNotes {
            let frame = scrollLayout.displayed(note.rect, id: note.id).applying(transform)
            polygons += LiveVoicePolygon.read(note: note, card: overlayView.stickyNoteCard(for: note.id),
                                               viewport: viewport, frame: frame)
        }
        return polygons
    }

    func convertHTMLViewportPointToContent(_ point: CGPoint) -> CGPoint {
        point.applying(effectiveAnchorTransform().screenToContent)
    }

    /// 零闪屏异步合成当前 HTML 视口（`WKWebView.takeSnapshot(afterScreenUpdates: false)` + 单引擎矢量笔迹 + 记忆胶带），
    /// 彻底规避对 live `WKWebView` / Metal 笔迹层调用 `drawHierarchy` 导致 iPad Pro M4 全屏闪白/GPU 抖动。
    func captureHTMLPureViewportImage() async -> UIImage? {
        let bounds = workspaceContainerView.bounds
        guard isViewCurrentlyVisible, bounds.width > 10, bounds.height > 10 else { return nil }
        let webRect = webView.convert(bounds, from: workspaceContainerView).intersection(webView.bounds)
        guard !webRect.isNull, !webRect.isEmpty else { return nil }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = webRect
        snapConfig.afterScreenUpdates = false
        let targetLongEdge: CGFloat = 640.0
        let scaleDown = min(1.0, targetLongEdge / max(bounds.width, bounds.height))
        snapConfig.snapshotWidth = NSNumber(value: max(320.0, Double((bounds.width * scaleDown).rounded())))

        let transform = effectiveAnchorTransform()
        let drawing = displayedDrawing
        let tapes = anchorEngine.currentEditingLayer.tapes
        let layoutSnapshot = scrollLayout

        guard let webImage = try? await webView.takeSnapshot(configuration: snapConfig) else {
            return nil
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let outSize = CGSize(
            width: max(320, (bounds.width * scaleDown).rounded()),
            height: max(200, (bounds.height * scaleDown).rounded())
        )
        let sx = outSize.width / max(bounds.width, 1)
        let sy = outSize.height / max(bounds.height, 1)

        return UIGraphicsImageRenderer(size: outSize, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: outSize))
            ctx.cgContext.saveGState()
            ctx.cgContext.scaleBy(x: sx, y: sy)
            webImage.draw(in: workspaceContainerView.convert(webRect, from: webView))
            if !drawing.strokes.isEmpty {
                UnifiedInkRenderer.draw(
                    drawing: drawing,
                    transform: transform.contentToScreen,
                    visibleRect: bounds,
                    in: ctx.cgContext,
                    scrollLayout: layoutSnapshot
                )
            }
            for tape in tapes {
                let screenRect = layoutSnapshot.displayed(tape.rect, id: tape.id).applying(transform.contentToScreen)
                if screenRect.intersects(bounds) {
                    ctx.cgContext.saveGState()
                    if let clip = layoutSnapshot.clip(for: tape.id), !clip.isEmpty {
                        ctx.cgContext.clip(to: clip.applying(transform.contentToScreen))
                    }
                    TapeStyleRenderer.draw(style: tape.style, isRevealed: tape.isRevealed, in: ctx.cgContext, rect: screenRect)
                    ctx.cgContext.restoreGState()
                }
            }
            for note in anchorEngine.currentEditingLayer.stickyNotes {
                let screenRect = layoutSnapshot.displayed(note.rect, id: note.id).applying(transform.contentToScreen)
                if screenRect.intersects(bounds) {
                    ctx.cgContext.saveGState()
                    if let clip = layoutSnapshot.clip(for: note.id), !clip.isEmpty {
                        ctx.cgContext.clip(to: clip.applying(transform.contentToScreen))
                    }
                    StickyNoteRenderer.draw(note: note, in: ctx.cgContext, rect: screenRect)
                    ctx.cgContext.restoreGState()
                }
            }
            ctx.cgContext.restoreGState()
        }
    }

    /// 毫秒级扫描 HTML 可见按钮、选项卡、滑块（含语义标签/当前值/min/max/step）、真实无字空白区（`blank_zones`）与**可见语义标注锚点（`page_landmarks`）**：
    /// - 自动还原 KaTeX `<annotation encoding="application/x-tex">`、MathJax、`[data-latex]` 与墨页标准 `.m-frac`/`.m-sup`/`.m-sub` 公式文本；
    /// - 通过 `Range.selectNodeContents` / `.katex-html` 提取紧致公式墨迹外框（消除居中块级公式左右空白边距导致的圈选过大）；
    /// - 在 Swift 侧统一经 `HTMLCoursewareNativeZoomResolver` + `HTMLViewportDOMCoordinateMapper` 映射至真实 `workspaceContainerView.bounds` 视口坐标，
    ///   确保 1x、内部滚动容器、Stage Manager 缩放及双指捏合缩放下与 `captureHTMLPureViewportImage()` 像素级 0 偏移重合！
    func captureFastHTMLInteractiveContext() async -> String? {
        guard isViewLoaded, webView != nil else { return nil }
        let signature = htmlViewportGeometrySignature
        let script = """
        (function() {
          const nowMs = () => (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
          const t0 = nowMs();
          const BUDGET_MS = 15;
          const vw = Math.max(window.innerWidth || 1, 1);
          const vh = Math.max(window.innerHeight || 1, 1);
          const winSX = Number(window.scrollX || window.pageXOffset || 0);
          const winSY = Number(window.scrollY || window.pageYOffset || 0);
          const vv = window.visualViewport;
          const minVisX = (vv ? Math.min(0, vv.offsetLeft) : 0) - 48;
          const minVisY = (vv ? Math.min(0, vv.offsetTop) : 0) - 48;
          const maxVisX = (vv ? Math.max(vw, vv.offsetLeft + vv.width) : vw) + 48;
          const maxVisY = (vv ? Math.max(vh, vv.offsetTop + vv.height) : vh) + 48;

          const sel = 'button, a, [role="button"], [role="tab"], [role="slider"], input, select, summary, [onclick], [data-action], [data-nav], [data-slide]';
          function cleanText(s) {
            return String(s || '').replace(/[\\u200b-\\u200d\\ufeff]/g, '').replace(/\\s+/g, ' ').trim();
          }
          const slotSelector = '[data-blank],[data-blank-id],.blank,.blank-slot,.answer-line,.fill-blank';
          function blankIsOpen(el) {
            // 课件把待揭晓的答案放在横线内部，textContent 会读到 display:none 的答案。
            if (el.matches('.is-revealed,[data-revealed="true"]') || el.value) return false;
            return !cleanText(el.innerText).replace(/[_＿ ]/g, '');
          }
          function normalizeTeXReadable(tex) {
            let s = cleanText(tex);
            if (!s) return '';
            for (let i = 0; i < 4; i++) {
              const next = s.replace(/\\\\(?:d|t)?frac\\s*\\{([^{}]+)\\}\\s*\\{([^{}]+)\\}/g, (_, a, b) => {
                const na = cleanText(a), nb = cleanText(b);
                const pa = /[+\\-\\s]/.test(na) ? '(' + na + ')' : na;
                const pb = /[+\\-\\s]/.test(nb) ? '(' + nb + ')' : nb;
                return pa + '/' + pb;
              });
              if (next === s) break;
              s = next;
            }
            return s
              .replace(/\\\\left\\s*([()\\[\\]|.])/g, '$1')
              .replace(/\\\\right\\s*([()\\[\\]|.])/g, '$1')
              .replace(/\\\\sqrt\\s*\\{([^{}]+)\\}/g, '√($1)')
              .replace(/\\\\cdot/g, '·')
              .replace(/\\\\times/g, '×')
              .replace(/\\\\leq?|\\\\le\\b/g, '≤')
              .replace(/\\\\geq?|\\\\ge\\b/g, '≥')
              .replace(/\\\\neq?|\\\\ne\\b/g, '≠')
              .replace(/\\{\\s*([^{}]{1,8})\\s*\\}/g, '$1')
              .replace(/\\s+/g, ' ')
              .trim();
          }
          function extractReadableMathOrText(node, depth, budget) {
            if (!node || depth > 22 || budget.left <= 0) return '';
            budget.left--;
            if (node.nodeType === 3) return node.nodeValue || '';
            if (node.nodeType !== 1) return '';
            const tag = (node.tagName || '').toLowerCase();
            if (tag === 'script' || tag === 'style' || tag === 'noscript' || tag === 'svg' || tag === 'canvas' || tag === 'mjx-assistive-mml') return '';
            if (node.hidden) return '';
            const inlineSt = node.style;
            if (inlineSt && (inlineSt.display === 'none' || inlineSt.visibility === 'hidden')) return '';
            const cls = node.classList;
            if (node.matches(slotSelector) && blankIsOpen(node)) return ' ___ ';
            if (cls.contains('blank-answer') && !node.getClientRects().length) return '';
            if (cls && (cls.contains('katex-mathml') || cls.contains('sr-only') || cls.contains('vlist-s'))) return '';
            const directTex = node.getAttribute && (node.getAttribute('data-latex') || node.getAttribute('data-tex'));
            if (directTex) return ' ' + normalizeTeXReadable(directTex) + ' ';
            if ((cls && (cls.contains('katex') || cls.contains('MathJax'))) || tag === 'mjx-container' || tag === 'math') {
              const ann = node.querySelector && node.querySelector('annotation[encoding="application/x-tex"]');
              if (ann && ann.textContent) return ' ' + normalizeTeXReadable(ann.textContent) + ' ';
            }
            if (cls && cls.contains('m-frac')) {
              const children = node.children || [];
              const numNode = (node.querySelector && node.querySelector('.m-num')) || children[0];
              const denNode = (node.querySelector && node.querySelector('.m-den')) || children[1];
              if (numNode && denNode) {
                const nt = cleanText(extractReadableMathOrText(numNode, depth + 1, budget));
                const dt = cleanText(extractReadableMathOrText(denNode, depth + 1, budget));
                const pa = /[+\\-\\s]/.test(nt) ? '(' + nt + ')' : nt;
                const pb = /[+\\-\\s]/.test(dt) ? '(' + dt + ')' : dt;
                return ' ' + pa + '/' + pb + ' ';
              }
            }
            let inner = '';
            const childNodes = node.childNodes;
            if (childNodes) {
              for (let i = 0; i < childNodes.length && budget.left > 0; i++) {
                inner += extractReadableMathOrText(childNodes[i], depth + 1, budget);
              }
            }
            const trimmedInner = cleanText(inner);
            if (!trimmedInner) return '';
            if (tag === 'sup' || (cls && cls.contains('m-sup'))) {
              return '^' + (trimmedInner.length > 2 ? '(' + trimmedInner + ')' : trimmedInner);
            }
            if (tag === 'sub' || (cls && cls.contains('m-sub'))) {
              return '_' + (trimmedInner.length > 2 ? '(' + trimmedInner + ')' : trimmedInner);
            }
            return inner;
          }
          function tightVisualRect(el, boxRect, kind, cjkCount) {
            // 提示框（callout）与图形框（diagram）具有完整边框/底色语义，绝不向内缩到行内局部 .katex！
            if (kind === 'callout' || kind === 'diagram') return boxRect;
            if (kind === 'formula' && cjkCount <= 2 && el.querySelectorAll) {
              if (el.matches && el.matches('.katex-display, mjx-container[display="true"]')) {
                const innerMath = el.querySelector('.katex-html, .katex, mjx-math');
                if (innerMath) {
                  const kr = innerMath.getBoundingClientRect();
                  if (kr.width >= 10 && kr.height >= 8 && kr.width <= boxRect.width + 4) return kr;
                }
              }
              const katexAll = el.querySelectorAll('.katex-html, mjx-math');
              if (katexAll.length === 1) {
                let mathmlLen = 0;
                for (const mml of el.querySelectorAll('.katex-mathml, mjx-assistive-mml')) {
                  mathmlLen += cleanText(mml.textContent || '').length;
                }
                const visibleFullLen = Math.max(1, cleanText(el.textContent || '').length - mathmlLen);
                const subLen = cleanText(katexAll[0].textContent || '').length;
                if (visibleFullLen <= 72 && subLen >= visibleFullLen * 0.72) {
                  const kr = katexAll[0].getBoundingClientRect();
                  if (kr.width >= 10 && kr.height >= 8 && kr.width <= boxRect.width + 4) {
                    return kr;
                  }
                }
              }
            }
            if (typeof document.createRange === 'function') {
              try {
                const range = document.createRange();
                range.selectNodeContents(el);
                const rr = range.getBoundingClientRect();
                if (rr.width >= 12 && rr.height >= 8 &&
                    rr.width <= boxRect.width + 4 && rr.height <= boxRect.height + 4 &&
                    rr.left >= boxRect.left - 4 && rr.top >= boxRect.top - 4) {
                  return rr;
                }
              } catch (_) {}
            }
            return boxRect;
          }
          function resolveControlLabel(el) {
            const direct = cleanText(el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('placeholder'));
            if (direct) return direct;
            if (el.id && typeof CSS !== 'undefined' && CSS.escape) {
              const forLbl = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
              if (forLbl) {
                const t = cleanText(forLbl.textContent);
                if (t) return t;
              }
            }
            const tag = el.tagName.toLowerCase();
            if (tag !== 'input' && tag !== 'select') {
              const inner = cleanText(el.innerText ?? el.textContent ?? el.value);
              if (inner) return inner;
            }
            const wrapLabel = el.closest && el.closest('label');
            if (wrapLabel) {
              const t = cleanText(wrapLabel.textContent);
              if (t) return t;
            }
            let node = el;
            for (let depth = 0; depth < 2 && node; depth++) {
              let prev = node.previousElementSibling;
              while (prev) {
                const t = cleanText(prev.textContent);
                if (t && t.length <= 42 && !/^[+-]?\\d+(?:\\.\\d+)?\\s*(?:°|%|px|rad)?$/.test(t)) {
                  return t;
                }
                prev = prev.previousElementSibling;
              }
              const parent = node.parentElement;
              if (parent && parent.querySelector) {
                const labelNode = parent.querySelector('label, .label, .slider-label, .control-label, .title, span, p');
                if (labelNode && labelNode !== el) {
                  const t = cleanText(labelNode.textContent);
                  if (t && t.length <= 42 && !/^[+-]?\\d+(?:\\.\\d+)?\\s*(?:°|%|px|rad)?$/.test(t)) {
                    return t;
                  }
                }
              }
              node = parent;
            }
            return cleanText(el.name || el.id || el.value);
          }

          // 若课件为多页 .slide 结构且当前有激活可见幻灯片，优先收敛在激活幻灯片与全局顶/底栏，避免遍历上千个隐藏 slide 节点
          const activeSlide = Array.from(document.querySelectorAll('.slide.is-active, .slide.active')).find(s => {
            const sr = s.getBoundingClientRect();
            return sr.width > 20 && sr.height > 20;
          });
          const queryRoot = activeSlide || document;

          const out = [];
          const seen = new Set();
          let ctrlIter = 0;
          for (const el of document.querySelectorAll(sel)) {
            if (out.length >= 36 || ++ctrlIter > 260) break;
            if ((ctrlIter & 15) === 0 && (nowMs() - t0) > 8) break;
            const r = el.getBoundingClientRect();
            if (r.width < 10 || r.height < 10 || r.bottom < minVisY || r.top > maxVisY || r.right < minVisX || r.left > maxVisX) continue;
            const st = getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.05) continue;
            const rawLabel = resolveControlLabel(el);
            if (!rawLabel) continue;
            const label = rawLabel.slice(0, 32);
            const tag = el.tagName.toLowerCase();
            const key = tag + ':' + label + '@' + Math.round(r.left / 16) + ',' + Math.round(r.top / 16);
            if (seen.has(key)) continue;
            seen.add(key);
            const item = {
              label, tag,
              rx: r.left, ry: r.top, rw: r.width, rh: r.height
            };
            if (tag === 'input' || tag === 'select' || el.getAttribute('role') === 'slider') {
              const type = (el.getAttribute('type') || (el.getAttribute('role') === 'slider' ? 'range' : tag)).toLowerCase();
              item.type = type;
              if (el.id) item.id = el.id;
              if (el.value !== undefined && el.value !== '') item.value = String(el.value);
              else if (el.getAttribute('aria-valuenow')) item.value = el.getAttribute('aria-valuenow');
              if (el.min !== undefined && el.min !== '') item.min = String(el.min);
              else if (el.getAttribute('aria-valuemin')) item.min = el.getAttribute('aria-valuemin');
              if (el.max !== undefined && el.max !== '') item.max = String(el.max);
              else if (el.getAttribute('aria-valuemax')) item.max = el.getAttribute('aria-valuemax');
              if (el.step !== undefined && el.step !== '') item.step = String(el.step);
            }
            out.push(item);
          }
          const headingNode = queryRoot.querySelector('h1, h2, .title') || document.querySelector('h1, h2, .title');
          const heading = cleanText(headingNode?.textContent || document.title || '').slice(0, 48);

          // 28x20 细粒度占用网格 + 全量可见文本/段落/表格/公式/卡片防漏扫 + 叶级语义锚点采集
          const cols = 28, rows = 20;
          const grid = Array.from({ length: rows }, () => new Uint8Array(cols));
          const occupied = [];
          const MAX_OCCUPIED = 110;
          function markRect(left, top, right, bottom) {
            const c0 = Math.max(0, Math.floor((left / vw) * cols));
            const c1 = Math.min(cols - 1, Math.floor((right / vw) * cols));
            const r0 = Math.max(0, Math.floor((top / vh) * rows));
            const r1 = Math.min(rows - 1, Math.floor((bottom / vh) * rows));
            for (let r = r0; r <= r1; r++) {
              for (let c = c0; c <= c1; c++) grid[r][c] = 1;
            }
          }
          function recordOccupied(rect, padPx) {
            if (rect.width < 6 || rect.height < 6) return;
            if (rect.bottom < 0 || rect.top > vh || rect.right < 0 || rect.left > vw) return;
            const pad = padPx || 6;
            markRect(rect.left - pad, rect.top - pad, rect.right + pad, rect.bottom + pad);
            if (occupied.length >= MAX_OCCUPIED) return;
            // 同行紧邻小碎片合并，避免浪费容量同时不漏正文
            const last = occupied.length > 0 ? occupied[occupied.length - 1] : null;
            if (last && Math.abs(last.ry - rect.top) <= 6 && Math.abs(last.rh - rect.height) <= 8 &&
                rect.left >= last.rx - 4 && rect.left <= (last.rx + last.rw + 18) &&
                (rect.right - last.rx) <= vw * 0.85) {
              const newRight = Math.max(last.rx + last.rw, rect.right);
              const newBottom = Math.max(last.ry + last.rh, rect.bottom);
              last.rx = Math.min(last.rx, rect.left);
              last.ry = Math.min(last.ry, rect.top);
              last.rw = newRight - last.rx;
              last.rh = newBottom - last.ry;
              return;
            }
            occupied.push({ rx: rect.left, ry: rect.top, rw: rect.width, rh: rect.height });
          }
          markRect(0, 0, vw, vh * 0.075);
          markRect(0, vh * 0.91, vw, vh);
          markRect(0, vh * 0.82, vw * 0.30, vh);

          const contentSel = 'h1, h2, h3, h4, p, li, dt, dd, label, td, th, caption, figcaption, blockquote, pre, code, a, svg, canvas, img, input, select, button, [role="button"], [role="tab"], .katex-display, .katex, mjx-container, [data-latex], [data-tex], .formula, .formula-box, .formula-card, .math, .math-block, .equation, .eq-box, .callout, .warning, .tip, .note, .alert, .card, .panel, .step, .badge, .chip, .tag, [class*="formula"], [class*="eq"], [class*="callout"], [class*="warn"], [class*="tip"], [class*="redline"], [class*="notice"]';
          const subBlockCheckSel = 'h1, h2, h3, h4, p, li, ul, ol, dt, dd, table, blockquote, pre, svg, canvas, .katex-display, mjx-container[display="true"], .callout, .warning, .tip, .note, .alert, .formula, .formula-box, .equation, .eq-box';
          const landmarkCandidates = [];
          const capturedFormulaContainers = new Set();

          function isInsideCapturedFormula(el) {
            let p = el.parentElement;
            while (p && p !== document.body) {
              if (capturedFormulaContainers.has(p)) return true;
              p = p.parentElement;
            }
            return false;
          }

          function tightTextBoxForOccupied(el, fallbackRect) {
            if (typeof document.createRange === 'function') {
              try {
                const range = document.createRange();
                range.selectNodeContents(el);
                const rr = range.getBoundingClientRect();
                if (rr.width >= 8 && rr.height >= 8 &&
                    rr.width <= fallbackRect.width + 6 && rr.height <= fallbackRect.height + 6 &&
                    rr.left >= fallbackRect.left - 6 && rr.top >= fallbackRect.top - 6) {
                  return rr;
                }
              } catch (_) {}
            }
            return fallbackRect;
          }

          // 取真正的作答横线和连续下划线，普通无字背景仍只用于自由排版。
          const answerLines = [];
          const answerRows = new Map();
          function answerLine(el, r, baseline, isSlot = false, filled = false) {
            if (answerLines.length >= 64 || r.width < 18 || r.right <= minVisX || r.left >= maxVisX ||
                baseline < minVisY || baseline > maxVisY) return;
            const st = getComputedStyle(el);
            if (st.visibility === 'hidden' || Number(st.opacity) === 0) return;
            const height = Math.max(22, (parseFloat(st.fontSize) || 16) * 1.85);
            let left = r.left, right = r.right, top = baseline - height;
            if (isSlot && baseline - r.top >= 14) top = Math.max(top, r.top);
            for (let p = el.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
              const style = getComputedStyle(p);
              if (style.overflowX === 'visible' && style.overflowY === 'visible') continue;
              const clip = p.getBoundingClientRect();
              if (baseline > clip.bottom || baseline < clip.top) return;
              left = Math.max(clip.left, left); right = Math.min(clip.right, right); top = Math.max(clip.top, top);
            }
            if (right - left < 18 || baseline - top < 8) return;
            const row = el.closest('p,li,tr,div,section') || el.parentElement || el;
            if (!answerRows.has(row)) {
              const line = cleanText(extractReadableMathOrText(row, 0, {left:240})).slice(0,80);
              answerRows.set(row, {line, count:0});
            }
            const info = answerRows.get(row);
            // 同一段内自动换行的第三空仍是第三空。已揭晓的横线仅保留序号，防止纠正时错写到下一空。
            const slot = el.matches('.blank-slot,[data-blank-id]') ? ++info.count : null;
            answerLines.push({rx:left, ry:top, rw:right-left, rh:baseline-top, line:info.line, slot, filled});
          }
          const blanks = queryRoot.querySelectorAll(slotSelector + ',input:not([type]),input[type="text"],input[type="number"],span:empty,i:empty,u:empty');
          for (let i = 0; i < Math.min(500, blanks.length); i++) {
            const el = blanks[i], r = el.getBoundingClientRect();
            if (r.width < 18 || el.parentElement?.closest(slotSelector)) continue;
            const isSlot = el.matches(slotSelector);
            const filled = !blankIsOpen(el);
            if (filled && !isSlot) continue;
            const style = getComputedStyle(el);
            const border = parseFloat(style.borderBottomWidth) || 0;
            if (border > 0 || isSlot || el.matches('input')) {
              const thickness = border * (el.offsetHeight ? r.height / el.offsetHeight : 1);
              answerLine(el, r, r.bottom - thickness, isSlot, filled);
            }
          }
          const candidatesList = queryRoot.querySelectorAll(contentSel);
          const tLoop = nowMs();
          let nodeIter = 0;
          let visibleCount = 0;
          for (const el of candidatesList) {
            if (++nodeIter > 5500 || visibleCount > 480) break;
            if (occupied.length >= MAX_OCCUPIED && landmarkCandidates.length >= 64) break;
            if ((nodeIter & 31) === 0 && (nowMs() - tLoop) > (BUDGET_MS - 3)) break;

            const tag = el.tagName.toLowerCase();
            // 零 DOMRect 分配极速跳过隐藏 HTML 块（WebKit 下 display:none 元素 offsetWidth/Height 均为 0）
            if (tag !== 'svg' && el.offsetWidth === 0 && el.offsetHeight === 0) continue;

            // 先用零样式重算的 getBoundingClientRect 快速过滤全部隐藏节点（r.width===0）与视口外节点
            const r = el.getBoundingClientRect();
            if (r.width < 6 || r.height < 6 || r.bottom < minVisY || r.top > maxVisY || r.right < minVisX || r.left > maxVisX) continue;
            if (r.width > vw * 0.94 && r.height > vh * 0.78) continue;

            const st = getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.05) continue;
            visibleCount++;

            const isMedia = tag === 'svg' || tag === 'canvas' || tag === 'img';
            const isFormCtrl = tag === 'input' || tag === 'select' || tag === 'button' || el.getAttribute('role') === 'button' || el.getAttribute('role') === 'tab';
            const isAtomicDisplayMath = el.matches('.katex-display, mjx-container[display="true"]');

            // 严格跳过包含子段落、子独立公式或子提示框的外层包装容器，但保留其直属裸文本节点的紧致外框防漏扫！
            const hasSubBlocks = !isMedia && !isFormCtrl && !isAtomicDisplayMath && !!(el.querySelector && el.querySelector(subBlockCheckSel));
            if (hasSubBlocks) {
              if (occupied.length < MAX_OCCUPIED && typeof document.createRange === 'function') {
                for (let ci = 0; ci < el.childNodes.length && occupied.length < MAX_OCCUPIED; ci++) {
                  const child = el.childNodes[ci];
                  if (child.nodeType === 3 && cleanText(child.nodeValue || '').length > 0) {
                    try {
                      const tr = document.createRange();
                      tr.selectNodeContents(child);
                      const cr = tr.getBoundingClientRect();
                      recordOccupied(cr, 5);
                    } catch (_) {}
                  }
                }
              }
              continue;
            }

            if (isMedia || isFormCtrl || cleanText(el.textContent || '').length > 0) {
              const occRect = (isMedia || isFormCtrl || tag === 'td' || tag === 'th') ? r : tightTextBoxForOccupied(el, r);
              recordOccupied(occRect, 7);
            }

            if (isFormCtrl || landmarkCandidates.length >= 64) continue;
            if (isInsideCapturedFormula(el)) continue;

            if (isMedia) {
              if (r.width < 48 || r.height < 36 || (el.closest && el.closest('button, a, [role="button"]'))) continue;
              const fig = el.closest && el.closest('figure');
              const cap = cleanText(
                el.getAttribute('aria-label') || el.getAttribute('alt') ||
                (fig && fig.querySelector('figcaption')?.textContent) ||
                el.parentElement?.querySelector('.fig-title, .caption, figcaption')?.textContent ||
                '课件图形'
              ).slice(0, 56);
              landmarkCandidates.push({ kind: 'diagram', text: cap, rx: r.left, ry: r.top, rw: r.width, rh: r.height, pri: 72 });
              continue;
            }

            const clsName = typeof el.className === 'string' ? el.className : '';
            const isInlineMath = !isAtomicDisplayMath && el.matches('.katex, mjx-container');
            const isHeading = tag === 'h1' || tag === 'h2' || tag === 'h3' || tag === 'h4';
            const isCalloutBox = el.matches('.callout, .warning, .tip, .note, .alert, blockquote') || /(?:callout|warn|tip|alert|redline|notice)/i.test(clsName);
            const isExplicitLeafFormula = !isCalloutBox && (isAtomicDisplayMath || el.matches('.formula, .formula-box, .math-block, .equation, .eq-box, [data-latex], [data-tex]'));

            const readable = cleanText(extractReadableMathOrText(el, 0, { left: 180 }));
            if (!readable || readable.length < 2) continue;
            if (readable.length > 150 && !isExplicitLeafFormula && !isCalloutBox) continue;

            const cjkMatches = readable.match(/[\\u4e00-\\u9fff]/g);
            const cjkCount = cjkMatches ? cjkMatches.length : 0;
            const hasMathTokens = /[=+^√/]|\\b(?:sin|cos|tan|log|ln)\\b|pf_?1|f_?1/i.test(readable) || !!(el.querySelector && el.querySelector('.katex, .m-frac, mjx-container, sup'));

            if (isInlineMath) {
              // 行内公式：仅当其所在父块包含较长中文叙述（如提示框/题干）且自身足够醒目时才单独注册为行内公式锚点
              const parentBlock = el.closest && el.closest('p, li, td, blockquote, .callout, .warning, .tip, .note, .alert, div');
              const parentTextLen = parentBlock ? cleanText(parentBlock.textContent || '').length : 0;
              if (parentTextLen <= readable.length + 8 || readable.length < 4 || r.width < 24) continue;
              landmarkCandidates.push({ kind: 'formula', text: readable.slice(0, 72), rx: r.left, ry: r.top, rw: r.width, rh: r.height, pri: 88 });
              continue;
            }

            let kind = 'text';
            let pri = 50;
            if (isHeading) {
              kind = 'heading';
              pri = 76;
            } else if (isCalloutBox || /^(?:容易|易错|注意|重点|提示|红线|警告|结论|定义|定理|第一步|第二步|第三步)/.test(readable)) {
              kind = 'callout';
              pri = 84;
            } else if (isExplicitLeafFormula || (hasMathTokens && cjkCount <= 6 && readable.length <= 84)) {
              kind = 'formula';
              pri = (readable.includes('=') && cjkCount <= 4) ? 120 : 102;
              capturedFormulaContainers.add(el);
            } else {
              if (tag === 'div' || tag === 'label' || tag === 'a' || r.height > vh * 0.28 || readable.length > 96) continue;
              kind = hasMathTokens ? 'formula' : 'text';
              pri = hasMathTokens ? 86 : 52;
            }

            const tight = tightVisualRect(el, r, kind, cjkCount);
            landmarkCandidates.push({
              kind,
              text: readable.slice(0, 84),
              rx: tight.left,
              ry: tight.top,
              rw: tight.width,
              rh: tight.height,
              pri
            });
          }

          // 第二遍兜底极速文本行扫描：捕获任意位于 <div>/<span>/自定义卡片内的漏网可见文字，严守 15ms 预算
          if (occupied.length < MAX_OCCUPIED && (nowMs() - tLoop) < (BUDGET_MS - 2) && typeof document.createTreeWalker === 'function' && typeof document.createRange === 'function') {
            const walkerRoot = (queryRoot === document) ? (document.body || document) : queryRoot;
            const walker = document.createTreeWalker(walkerRoot, NodeFilter.SHOW_TEXT);
            let txtIter = 0;
            let textNode = walker.nextNode();
            while (textNode && occupied.length < MAX_OCCUPIED && ++txtIter <= 900) {
              if ((txtIter & 31) === 0 && (nowMs() - tLoop) > BUDGET_MS) break;
              const val = textNode.nodeValue;
              if (val && val.trim().length > 0) {
                const pe = textNode.parentElement;
                if (pe && pe.offsetWidth > 0 && pe.offsetHeight > 0) {
                  const pTag = pe.tagName.toLowerCase();
                  if (pTag !== 'script' && pTag !== 'style' && pTag !== 'noscript' && pTag !== 'svg' &&
                      !(pe.closest && pe.closest('.katex-mathml, mjx-assistive-mml, .sr-only'))) {
                    try {
                      const tr = document.createRange();
                      for (const match of pe.closest(slotSelector) ? [] : val.matchAll(/[_＿]{2,}/g)) {
                        tr.setStart(textNode, match.index);
                        tr.setEnd(textNode, match.index + match[0].length);
                        for (const line of tr.getClientRects()) answerLine(pe, line, line.bottom - line.height * 0.10);
                      }
                      tr.selectNodeContents(textNode);
                      const trRect = tr.getBoundingClientRect();
                      if (trRect.width >= 6 && trRect.height >= 6 &&
                          trRect.bottom >= 0 && trRect.top <= vh && trRect.right >= 0 && trRect.left <= vw) {
                        // 快速检查是否已被现有 occupied 框覆盖
                        let covered = false;
                        const tArea = trRect.width * trRect.height;
                        for (let oi = 0; oi < occupied.length; oi++) {
                          const o = occupied[oi];
                          const ix = Math.max(0, Math.min(o.rx + o.rw, trRect.right) - Math.max(o.rx, trRect.left));
                          if (ix <= 0) continue;
                          const iy = Math.max(0, Math.min(o.ry + o.rh, trRect.bottom) - Math.max(o.ry, trRect.top));
                          if (iy > 0 && (ix * iy) >= tArea * 0.70) {
                            covered = true;
                            break;
                          }
                        }
                        if (!covered) {
                          recordOccupied(trRect, 6);
                        }
                      }
                    } catch (_) {}
                  }
                }
              }
              textNode = walker.nextNode();
            }
          }

          // 在 28x20 网格上提取最多 5 个互不重叠的高质量 2D 真实无字空白矩形（覆盖右侧留白、底栏上方空隙、卡片间缝隙）
          const blankZones = [];
          const used = Array.from({ length: rows }, (_, r) => Uint8Array.from(grid[r]));
          const minBlankWCells = Math.max(2, Math.ceil((110 / vw) * cols));
          const minBlankHCells = Math.max(2, Math.ceil((52 / vh) * rows));
          for (let k = 0; k < 5; k++) {
            let bestArea = 0, bestBox = null;
            const heights = new Int32Array(cols);
            for (let r = 0; r < rows; r++) {
              for (let c = 0; c < cols; c++) heights[c] = used[r][c] === 0 ? heights[c] + 1 : 0;
              for (let c = 0; c < cols; c++) {
                let minH = heights[c];
                if (minH < minBlankHCells) continue;
                for (let c2 = c; c2 < cols && heights[c2] >= minBlankHCells; c2++) {
                  minH = Math.min(minH, heights[c2]);
                  const wCells = c2 - c + 1;
                  if (wCells < minBlankWCells) continue;
                  const area = wCells * minH;
                  if (area > bestArea) {
                    bestArea = area;
                    bestBox = { c0: c, c1: c2, r0: r - minH + 1, r1: r };
                  }
                }
              }
            }
            if (!bestBox || bestArea < minBlankWCells * minBlankHCells) break;
            for (let r = bestBox.r0; r <= bestBox.r1; r++) {
              for (let c = bestBox.c0; c <= bestBox.c1; c++) used[r][c] = 1;
            }
            blankZones.push({
              rx: (bestBox.c0 / cols) * vw,
              ry: (bestBox.r0 / rows) * vh,
              rw: ((bestBox.c1 - bestBox.c0 + 1) / cols) * vw,
              rh: ((bestBox.r1 - bestBox.r0 + 1) / rows) * vh
            });
          }
          return JSON.stringify({
            title: heading,
            vw, vh, winSX, winSY,
            scrollY: Math.round(winSY),
            maxScrollY: Math.max(0, Math.round((document.documentElement.scrollHeight || 0) - vh)),
            controls: out,
            blank_zones: blankZones,
            answer_lines: answerLines,
            occupied_boxes: occupied,
            landmark_candidates: landmarkCandidates
          });
        })();
        """
        guard let raw = try? await webView.evaluateJavaScript(script) as? String, !raw.isEmpty,
              signature == htmlViewportGeometrySignature else {
            return nil
        }

        if let data = raw.data(using: .utf8),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let bounds = workspaceContainerView.bounds
            let vw = CGFloat((obj.removeValue(forKey: "vw") as? NSNumber)?.doubleValue ?? Double(max(webView.bounds.width, 1)))
            let vh = CGFloat((obj.removeValue(forKey: "vh") as? NSNumber)?.doubleValue ?? Double(max(webView.bounds.height, 1)))
            let winSX = CGFloat((obj.removeValue(forKey: "winSX") as? NSNumber)?.doubleValue ?? 0)
            let winSY = CGFloat((obj.removeValue(forKey: "winSY") as? NSNumber)?.doubleValue ?? 0)
            let layoutVP = CGSize(width: max(vw, 1), height: max(vh, 1))
            let winScroll = CGPoint(x: winSX, y: winSY)
            let webBoundsSize = webView.bounds.size

            let captured = HTMLCoursewareNativeZoomResolver.captureSnapshot(
                scrollView: webView.scrollView,
                webView: webView,
                cachedZoomView: cachedWebZoomView
            )
            if let zoomView = captured.resolvedZoomView, zoomView !== cachedWebZoomView {
                cachedWebZoomView = zoomView
            }
            let resolvedZoom = HTMLCoursewareNativeZoomResolver.resolve(snapshot: captured.snapshot)

            func mapCSSDictToVisibleViewport(_ dict: [String: Any], minDim: CGFloat = 6.0) -> CGRect? {
                if let rx = (dict["rx"] as? NSNumber)?.doubleValue,
                   let ry = (dict["ry"] as? NSNumber)?.doubleValue,
                   let rw = (dict["rw"] as? NSNumber)?.doubleValue,
                   let rh = (dict["rh"] as? NSNumber)?.doubleValue {
                    return HTMLViewportDOMCoordinateMapper.mapDOMRectToVisibleViewport(
                        domRectInLayoutViewport: CGRect(x: rx, y: ry, width: rw, height: rh),
                        layoutViewportSize: layoutVP,
                        windowScrollOffset: winScroll,
                        webViewBoundsSize: webBoundsSize,
                        workspaceViewportBounds: bounds,
                        nativeZoomScale: resolvedZoom.nativeZoomScale,
                        nativeContentOffset: resolvedZoom.nativeContentOffset,
                        minVisibleDimension: minDim
                    )
                }
                return RealtimeNormRect.parse(dict)?.toRect(in: bounds)
            }

            if let occList = obj.removeValue(forKey: "occupied_boxes") as? [[String: Any]],
               bounds.width > 10, bounds.height > 10 {
                latestOccupiedHTMLViewportRects = occList.compactMap { mapCSSDictToVisibleViewport($0, minDim: 6.0) }
            }

            let lines = (obj.removeValue(forKey: "answer_lines") as? [[String: Any]] ?? []).compactMap { item -> (CGRect, String, Int?, Bool)? in
                guard let rect = mapCSSDictToVisibleViewport(item, minDim: 8), rect.width >= 18 else { return nil }
                return (rect, item["line"] as? String ?? "", item["slot"] as? Int, item["filled"] as? Bool ?? false)
            }.sorted { $0.0.maxY < $1.0.maxY }
            latestHTMLBlankSlots.removeAll(keepingCapacity: true)
            var slotNumber = 0
            var remaining = lines[...]
            while let first = remaining.first, latestHTMLBlankSlots.count < 32 {
                let row = remaining.prefix { $0.0.maxY - first.0.maxY <= 3 }
                for (index, entry) in row.sorted(by: { $0.0.minX < $1.0.minX }).enumerated() {
                    slotNumber += 1
                    guard !entry.3, latestHTMLBlankSlots.count < 32 else { continue }
                    latestHTMLBlankSlots.append(RealtimeBlankSlot(
                        id: "B\(slotNumber)", lineText: entry.1, slotIndexInLine: entry.2 ?? (index + 1),
                        bounds: RealtimeNormRect.from(rect: entry.0, in: bounds)
                    ))
                }
                remaining = remaining.dropFirst(row.count)
            }
            if let blankList = obj["blank_zones"] as? [[String: Any]],
               bounds.width > 10, bounds.height > 10 {
                var mappedBlanks: [CGRect] = []
                var promptBlanks: [[String: Int]] = []
                for item in blankList {
                    if let rect = mapCSSDictToVisibleViewport(item, minDim: 24.0) {
                        mappedBlanks.append(rect)
                        let norm = RealtimeNormRect.from(rect: rect, in: bounds)
                        promptBlanks.append([
                            "x": Int((norm.x * 1000).rounded()),
                            "y": Int((norm.y * 1000).rounded()),
                            "w": Int((norm.width * 1000).rounded()),
                            "h": Int((norm.height * 1000).rounded())
                        ])
                    }
                }
                latestPreferredHTMLBlankViewportZones = mappedBlanks
                obj["blank_zones"] = promptBlanks
            }

            if let ctrlList = obj["controls"] as? [[String: Any]],
               bounds.width > 10, bounds.height > 10 {
                var promptControls: [[String: Any]] = []
                for var ctrl in ctrlList {
                    guard let rect = mapCSSDictToVisibleViewport(ctrl, minDim: 8.0) else { continue }
                    ctrl.removeValue(forKey: "rx")
                    ctrl.removeValue(forKey: "ry")
                    ctrl.removeValue(forKey: "rw")
                    ctrl.removeValue(forKey: "rh")
                    let norm = RealtimeNormRect.from(rect: rect, in: bounds)
                    ctrl["x"] = Int(((norm.x + norm.width * 0.5) * 1000).rounded())
                    ctrl["y"] = Int(((norm.y + norm.height * 0.5) * 1000).rounded())
                    promptControls.append(ctrl)
                }
                obj["controls"] = promptControls
            }

            if let rawCandidates = obj.removeValue(forKey: "landmark_candidates") as? [[String: Any]],
               bounds.width > 10, bounds.height > 10 {
                struct MappedCandidate {
                    let kind: RealtimePageLandmark.Kind
                    let text: String
                    let rect: CGRect
                    let priority: Int
                }
                var visible: [MappedCandidate] = []
                for item in rawCandidates {
                    guard let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty,
                          let rect = mapCSSDictToVisibleViewport(item, minDim: 8.0) else {
                        continue
                    }
                    let kind = RealtimePageLandmark.Kind.parse(item["kind"] as? String)
                    var pri = (item["pri"] as? NSNumber)?.intValue ?? 50
                    if rect.minY >= bounds.minY + 18 && rect.maxY <= bounds.maxY - 18 {
                        pri += 16
                    }
                    // 去重几乎完全重合的父子框（保留优先级更高或文本更精炼的锚点）
                    if let dupIdx = visible.firstIndex(where: { existing in
                        abs(existing.rect.minX - rect.minX) < 10
                            && abs(existing.rect.minY - rect.minY) < 10
                            && abs(existing.rect.width - rect.width) < 16
                            && abs(existing.rect.height - rect.height) < 14
                    }) {
                        if pri > visible[dupIdx].priority {
                            visible[dupIdx] = MappedCandidate(kind: kind, text: text, rect: rect, priority: pri)
                        }
                        continue
                    }
                    visible.append(MappedCandidate(kind: kind, text: text, rect: rect, priority: pri))
                }

                // 精选 Top 32 高价值可见锚点，再按屏幕从上到下、从左到右赋短 ID L1..L32
                let topSelected = Array(
                    visible.sorted {
                        if $0.priority != $1.priority { return $0.priority > $1.priority }
                        return $0.rect.minY < $1.rect.minY
                    }.prefix(32)
                ).sorted {
                    if abs($0.rect.minY - $1.rect.minY) > 14 {
                        return $0.rect.minY < $1.rect.minY
                    }
                    return $0.rect.minX < $1.rect.minX
                }

                var builtLandmarks: [RealtimePageLandmark] = []
                builtLandmarks.reserveCapacity(topSelected.count)
                for (index, item) in topSelected.enumerated() {
                    let norm = RealtimeNormRect.from(rect: item.rect, in: bounds)
                    builtLandmarks.append(RealtimePageLandmark(
                        id: "L\(index + 1)",
                        kind: item.kind,
                        label: item.text,
                        bounds: norm
                    ))
                }
                latestHTMLPageLandmarks = builtLandmarks
                latestLandmarksGeometrySignature = htmlViewportGeometrySignature
                if !builtLandmarks.isEmpty {
                    obj["page_landmarks"] = builtLandmarks.map(\.promptJSONObject)
                }
            }

            if let compactData = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
               let compactStr = String(data: compactData, encoding: .utf8) {
                return compactStr
            }
        }
        return raw
    }

    /// 在 HTML 互动课件上直接执行点击、双击、多滚动窗格滑动、翻页、缩放、切换工具、撤销/重做与清批注。
    func performHTMLUIAction(_ command: UIInteractionCommand) async -> (ok: Bool, detail: String) {
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            return (false, "课件视图尚未就绪")
        }

        switch command.op {
        case .undo:
            controller.undo()
            return (true, "已撤销")
        case .redo:
            controller.redo()
            return (true, "已重做")
        case .clearAnnotations:
            controller.clearCurrentLayer()
            return (true, "已清空本页批注")
        case .switchTool:
            if command.tool == "ruler" {
                controller.toggleRuler()
                return (true, controller.isRulerVisible ? "已打开直尺" : "已收起直尺")
            }
            if command.tool == "pencil" {
                var style = controller.writingStyle
                style.brushKind = .pencil
                controller.updateWritingStyle(style)
                controller.selectTool(.pen)
                return (true, "已切换为铅笔")
            }
            let tool: CanvasToolKind = switch command.tool {
            case "eraser": .eraser
            case "highlighter": .highlighter
            case "lasso": .lasso
            case "laser": .laser
            case "tape": .tape
            case "sticky_note", "stickyNote", "sticky": .stickyNote
            case "text": .text
            case "hand", "browse", "scroll": .hand
            default: .pen
            }
            controller.selectTool(tool)
            return (true, "已切换为\(tool.displayName)")

        case .zoom:
            let sv = webView.scrollView
            let minZ = max(0.5, sv.minimumZoomScale)
            let maxZ = max(minZ, min(4.0, sv.maximumZoomScale))
            let currentZ = sv.zoomScale
            let targetZ: CGFloat
            if let explicit = command.scale {
                targetZ = CGFloat(explicit)
            } else if command.direction == "reset" {
                targetZ = 1.0
            } else if command.direction == "out" {
                targetZ = currentZ / 1.3
            } else {
                targetZ = currentZ * 1.3
            }
            sv.setZoomScale(min(max(targetZ, minZ), maxZ), animated: false)
            syncInkUpdateLinkMode()
            handleNativeScrollViewGeometryDidChange()
            return (true, "已调整缩放")

        case .tap, .doubleTap:
            let ptInWorkspace = command.point?.toPoint(in: bounds) ?? CGPoint(x: bounds.midX, y: bounds.midY)
            // 先检查是否命中上层记忆胶带（无文字目标时优先揭晓/遮盖胶带）
            if command.target == nil {
                let transform = effectiveAnchorTransform()
                let tapes = anchorEngine.currentEditingLayer.tapes
                for tape in tapes.reversed() {
                    let screenRect = scrollLayout.displayed(tape.rect, id: tape.id).applying(transform.contentToScreen)
                    if screenRect.contains(ptInWorkspace) {
                        var updated = tape
                        updated.isRevealed.toggle()
                        anchorEngine.upsertTape(updated)
                        applyCurrentTransformToAllLayers()
                        markActiveLayerDirty()
                        persistActiveLayerIfDirty()
                        return (true, updated.isRevealed ? "已揭晓胶带" : "已盖上胶带")
                    }
                }
            }

            let ptInWeb = webView.convert(ptInWorkspace, from: workspaceContainerView)
            let normX = Double(ptInWeb.x / max(webView.bounds.width, 1))
            let normY = Double(ptInWeb.y / max(webView.bounds.height, 1))
            let js = """
            const vw = Math.max(window.innerWidth || 1, 1);
            const vh = Math.max(window.innerHeight || 1, 1);
            let vx = Math.max(1, Math.min(vw - 2, nx * vw));
            let vy = Math.max(1, Math.min(vh - 2, ny * vh));
            let el = null;
            if (targetLabel && targetLabel.length > 0) {
              const needle = targetLabel.toLowerCase();
              const candidates = Array.from(document.querySelectorAll('button, a, [role="button"], [role="tab"], input, label, summary, [onclick], [data-action], [data-nav], [data-slide]'));
              let best = null;
              let bestScore = -1;
              for (const node of candidates) {
                const st = getComputedStyle(node);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.05) continue;
                const r = node.getBoundingClientRect();
                if (r.width < 8 || r.height < 8 || r.bottom < 0 || r.top > vh || r.right < 0 || r.left > vw) continue;
                const txt = ((node.getAttribute('aria-label') || '') + ' ' + (node.innerText || '') + ' ' + (node.value || '') + ' ' + (node.getAttribute('title') || '')).replace(/\\s+/g, ' ').trim().toLowerCase();
                if (!txt) continue;
                let score = -1;
                if (txt === needle) score = 100;
                else if (txt.includes(needle)) score = 70 - Math.min(40, txt.length - needle.length);
                else if (needle.includes(txt) && txt.length >= 2) score = 45;
                if (score > bestScore) { bestScore = score; best = node; }
              }
              if (best) {
                el = best;
                const r = best.getBoundingClientRect();
                vx = r.left + r.width / 2;
                vy = r.top + r.height / 2;
              }
            }
            if (!el) {
              el = document.elementFromPoint(vx, vy);
            }
            if (!el) return { ok: false, detail: '未找到可点击元素' };
            const clickable = el.closest('button, a, [role="button"], [role="tab"], input, select, summary, label, [onclick]') || el;
            const opts = { bubbles: true, cancelable: true, view: window, clientX: vx, clientY: vy };
            clickable.dispatchEvent(new PointerEvent('pointerdown', opts));
            clickable.dispatchEvent(new MouseEvent('mousedown', opts));
            clickable.dispatchEvent(new PointerEvent('pointerup', opts));
            clickable.dispatchEvent(new MouseEvent('mouseup', opts));
            if (typeof clickable.click === 'function') clickable.click();
            if (isDouble) {
              clickable.dispatchEvent(new MouseEvent('dblclick', opts));
            }
            if (typeof clickable.focus === 'function') clickable.focus({ preventScroll: true });
            const label = ((clickable.getAttribute('aria-label') || clickable.innerText || clickable.tagName) + '').replace(/\\s+/g, ' ').trim().slice(0, 20);
            return { ok: true, detail: '已点击「' + (label || '元素') + '」' };
            """
            let args: [String: Any] = [
                "nx": normX,
                "ny": normY,
                "targetLabel": command.target ?? "",
                "isDouble": command.op == .doubleTap
            ]
            if let res = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any] {
                return ((res["ok"] as? Bool) ?? true, (res["detail"] as? String) ?? "已点击")
            }
            return (true, "已点击")

        case .setValue:
            let ptInWorkspace = command.point?.toPoint(in: bounds)
            let ptInWeb = ptInWorkspace.map { webView.convert($0, from: workspaceContainerView) }
            let normX = ptInWeb.map { Double($0.x / max(webView.bounds.width, 1)) } ?? -1.0
            let normY = ptInWeb.map { Double($0.y / max(webView.bounds.height, 1)) } ?? -1.0
            let js = """
            const vw = Math.max(window.innerWidth || 1, 1);
            const vh = Math.max(window.innerHeight || 1, 1);
            function cleanText(s) { return String(s || '').replace(/\\s+/g, ' ').trim(); }
            function normalizeKey(s) {
              return cleanText(s).toLowerCase()
                .replace(/倾斜角/g, '倾角')
                .replace(/偏转角/g, '偏转')
                .replace(/α|阿尔法|alpha/g, 'α')
                .replace(/β|贝塔|beta/g, 'β')
                .replace(/δ|德尔塔|delta/g, 'δ')
                .replace(/θ|西塔|theta/g, 'θ')
                .replace(/\\s+/g, '');
            }
            function labelFor(el) {
              const direct = cleanText(el.getAttribute('aria-label') || el.getAttribute('title') || el.getAttribute('placeholder'));
              if (direct) return direct;
              if (el.id) {
                const forLbl = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                if (forLbl && cleanText(forLbl.innerText)) return cleanText(forLbl.innerText);
              }
              const wrap = el.closest('label');
              if (wrap && cleanText(wrap.innerText)) return cleanText(wrap.innerText);
              let node = el;
              for (let depth = 0; depth < 2 && node; depth++) {
                let prev = node.previousElementSibling;
                while (prev) {
                  const t = cleanText(prev.innerText);
                  if (t && t.length <= 42 && !/^[+-]?\\d+(?:\\.\\d+)?\\s*(?:°|%|px|rad)?$/.test(t)) return t;
                  prev = prev.previousElementSibling;
                }
                const parent = node.parentElement;
                if (parent) {
                  const lbl = parent.querySelector('label, .label, .slider-label, .control-label, .title, span, p');
                  if (lbl && lbl !== el) {
                    const t = cleanText(lbl.innerText);
                    if (t && t.length <= 42 && !/^[+-]?\\d+(?:\\.\\d+)?\\s*(?:°|%|px|rad)?$/.test(t)) return t;
                  }
                }
                node = parent;
              }
              return cleanText(el.name || el.id || '滑块');
            }
            const controls = Array.from(document.querySelectorAll('input[type="range"], input[type="number"], input[type="text"], input:not([type]), select, [role="slider"]'))
              .filter(el => {
                if (el.disabled) return false;
                const st = getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.05) return false;
                const r = el.getBoundingClientRect();
                return r.width >= 10 && r.height >= 10 && r.bottom >= 0 && r.top <= vh && r.right >= 0 && r.left <= vw;
              });
            if (controls.length === 0) return { ok: false, detail: '当前页面没有可调节的滑块或数值控件' };
            const needle = normalizeKey(targetLabel);
            let best = null;
            let bestScore = -1e9;
            for (const el of controls) {
              const r = el.getBoundingClientRect();
              const isRange = (el.tagName.toLowerCase() === 'input' && (el.type || '').toLowerCase() === 'range') || el.getAttribute('role') === 'slider';
              const rawLbl = labelFor(el);
              const hay = normalizeKey(rawLbl + ' ' + (el.id || '') + ' ' + (el.name || ''));
              let score = isRange ? 20 : 0;
              if (needle) {
                if (hay === needle) score += 200;
                else if (hay.includes(needle)) score += 140;
                else if (needle.includes(hay) && hay.length >= 2) score += 90;
                else {
                  // 兼容「倾斜角A」语音误听为拉丁字母 a 与 α 匹配
                  const altNeedle = needle.replace(/a/g, 'α').replace(/b/g, 'β').replace(/d/g, 'δ');
                  if (altNeedle !== needle && hay.includes(altNeedle)) score += 130;
                  else {
                    let overlap = 0;
                    for (const ch of needle) { if (ch.length && hay.includes(ch)) overlap++; }
                    score += overlap * 18;
                  }
                }
              }
              if (nx >= 0 && ny >= 0) {
                const cx = (r.left + r.width / 2) / vw;
                const cy = (r.top + r.height / 2) / vh;
                const dist = Math.hypot(cx - nx, cy - ny);
                score += Math.max(0, 60 - dist * 160);
              }
              if (score > bestScore) { bestScore = score; best = { el, label: rawLbl }; }
            }
            if (!best) return { ok: false, detail: '未找到目标滑块' };
            const el = best.el;
            const tag = el.tagName.toLowerCase();
            if (tag === 'select') {
              const want = cleanText(rawValue).toLowerCase();
              let matchedOpt = Array.from(el.options).find(o => o.value.toLowerCase() === want || cleanText(o.text).toLowerCase().includes(want));
              if (!matchedOpt) return { ok: false, detail: '未找到匹配的下拉选项' };
              el.value = matchedOpt.value;
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
              return { ok: true, detail: '已切换「' + best.label.slice(0, 14) + '」为 ' + cleanText(matchedOpt.text) };
            }
            const minVal = (el.min !== '' && !Number.isNaN(Number(el.min))) ? Number(el.min) : -1e9;
            const maxVal = (el.max !== '' && !Number.isNaN(Number(el.max))) ? Number(el.max) : 1e9;
            const stepVal = (el.step && el.step !== 'any' && !Number.isNaN(Number(el.step)) && Number(el.step) > 0) ? Number(el.step) : 1;
            const curVal = !Number.isNaN(Number(el.value)) ? Number(el.value) : (Number.isFinite(minVal) ? minVal : 0);
            let nextVal = curVal;
            const cleanedNum = cleanText(rawValue).replace(/[°度%]/g, '');
            if (cleanedNum !== '' && !Number.isNaN(Number(cleanedNum))) {
              nextVal = Number(cleanedNum);
            } else if (hasDelta) {
              nextVal = curVal + deltaVal;
            } else {
              const span = (Number.isFinite(minVal) && Number.isFinite(maxVal) && maxVal > minVal) ? (maxVal - minVal) : 100;
              const autoStep = Math.max(stepVal, Math.round((span * 0.08) / stepVal) * stepVal || stepVal);
              if (dir === 'left' || dir === 'down' || dir === 'minus' || dir === 'decrease') nextVal = curVal - autoStep;
              else nextVal = curVal + autoStep;
            }
            if (Number.isFinite(minVal)) nextVal = Math.max(minVal, nextVal);
            if (Number.isFinite(maxVal)) nextVal = Math.min(maxVal, nextVal);
            if (stepVal > 0 && Number.isFinite(minVal)) {
              const snapped = minVal + Math.round((nextVal - minVal) / stepVal) * stepVal;
              if (Math.abs(snapped - nextVal) <= stepVal * 0.51) nextVal = Number(snapped.toFixed(4));
            }
            const nextStr = String(nextVal);
            const proto = tag === 'input' ? window.HTMLInputElement.prototype : Object.getPrototypeOf(el);
            const desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && typeof desc.set === 'function') desc.set.call(el, nextStr);
            else el.value = nextStr;
            el.setAttribute('value', nextStr);
            el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
            return { ok: true, detail: '已将「' + best.label.slice(0, 14) + '」调至 ' + nextStr };
            """
            let args: [String: Any] = [
                "nx": normX,
                "ny": normY,
                "targetLabel": command.target ?? "",
                "rawValue": command.value ?? "",
                "hasDelta": command.delta != nil,
                "deltaVal": command.delta ?? 0.0,
                "dir": command.direction ?? ""
            ]
            if let res = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any] {
                return ((res["ok"] as? Bool) ?? true, (res["detail"] as? String) ?? "已调节数值")
            }
            return (true, "已调节数值")

        case .drag:
            let startInWS = command.point?.toPoint(in: bounds) ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let endInWS: CGPoint = command.endPoint?.toPoint(in: bounds) ?? {
                let frac = CGFloat(command.amount ?? 0.2)
                switch command.direction {
                case "left": return CGPoint(x: startInWS.x - bounds.width * frac, y: startInWS.y)
                case "right": return CGPoint(x: startInWS.x + bounds.width * frac, y: startInWS.y)
                case "up": return CGPoint(x: startInWS.x, y: startInWS.y - bounds.height * frac)
                default: return CGPoint(x: startInWS.x, y: startInWS.y + bounds.height * frac)
                }
            }()
            let startWeb = webView.convert(startInWS, from: workspaceContainerView)
            let endWeb = webView.convert(endInWS, from: workspaceContainerView)
            let sx = Double(startWeb.x / max(webView.bounds.width, 1))
            let sy = Double(startWeb.y / max(webView.bounds.height, 1))
            let ex = Double(endWeb.x / max(webView.bounds.width, 1))
            let ey = Double(endWeb.y / max(webView.bounds.height, 1))
            let js = """
            const vw = Math.max(window.innerWidth || 1, 1);
            const vh = Math.max(window.innerHeight || 1, 1);
            const x0 = Math.max(1, Math.min(vw - 2, sx * vw));
            const y0 = Math.max(1, Math.min(vh - 2, sy * vh));
            const x1 = Math.max(1, Math.min(vw - 2, ex * vw));
            const y1 = Math.max(1, Math.min(vh - 2, ey * vh));
            const target = document.elementFromPoint(x0, y0) || document.body;
            if (!target) return { ok: false, detail: '未找到可拖拽目标' };
            const base = { bubbles: true, cancelable: true, view: window, buttons: 1, pointerId: 1, pointerType: 'touch', isPrimary: true };
            target.dispatchEvent(new PointerEvent('pointerdown', Object.assign({}, base, { clientX: x0, clientY: y0 })));
            target.dispatchEvent(new MouseEvent('mousedown', Object.assign({}, base, { clientX: x0, clientY: y0 })));
            const steps = 8;
            for (let i = 1; i <= steps; i++) {
              const cx = x0 + (x1 - x0) * (i / steps);
              const cy = y0 + (y1 - y0) * (i / steps);
              const moveTarget = document.elementFromPoint(cx, cy) || target;
              moveTarget.dispatchEvent(new PointerEvent('pointermove', Object.assign({}, base, { clientX: cx, clientY: cy })));
              window.dispatchEvent(new MouseEvent('mousemove', Object.assign({}, base, { clientX: cx, clientY: cy })));
            }
            const upOpts = { bubbles: true, cancelable: true, view: window, buttons: 0, pointerId: 1, pointerType: 'touch', isPrimary: true, clientX: x1, clientY: y1 };
            window.dispatchEvent(new PointerEvent('pointerup', upOpts));
            window.dispatchEvent(new MouseEvent('mouseup', upOpts));
            return { ok: true, detail: '已完成拖拽' };
            """
            let args: [String: Any] = ["sx": sx, "sy": sy, "ex": ex, "ey": ey]
            if let res = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any] {
                return ((res["ok"] as? Bool) ?? true, (res["detail"] as? String) ?? "已完成拖拽")
            }
            return (true, "已完成拖拽")

        case .scroll, .swipe:
            let ptInWorkspace = command.point?.toPoint(in: bounds) ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let ptInWeb = webView.convert(ptInWorkspace, from: workspaceContainerView)
            let normX = Double(ptInWeb.x / max(webView.bounds.width, 1))
            let normY = Double(ptInWeb.y / max(webView.bounds.height, 1))
            let dir = command.direction ?? {
                if let s = command.point, let e = command.endPoint {
                    let dx = e.x - s.x, dy = e.y - s.y
                    if abs(dy) >= abs(dx) { return dy < 0 ? "down" : "up" }
                    return dx < 0 ? "right" : "left"
                }
                return "down"
            }()
            let amount = command.amount ?? 0.55
            let js = """
            const vw = Math.max(window.innerWidth || 1, 1);
            const vh = Math.max(window.innerHeight || 1, 1);
            const vx = Math.max(1, Math.min(vw - 2, nx * vw));
            const vy = Math.max(1, Math.min(vh - 2, ny * vh));
            const dy = dir === 'down' ? Math.round(vh * amount) : (dir === 'up' ? -Math.round(vh * amount) : 0);
            const dx = dir === 'right' ? Math.round(vw * amount) : (dir === 'left' ? -Math.round(vw * amount) : 0);
            let node = document.elementFromPoint(vx, vy);
            let scrolled = false;
            while (node && node !== document.body && node !== document.documentElement) {
              const st = getComputedStyle(node);
              const canY = dy !== 0 && (st.overflowY === 'auto' || st.overflowY === 'scroll') && node.scrollHeight > node.clientHeight + 4;
              const canX = dx !== 0 && (st.overflowX === 'auto' || st.overflowX === 'scroll') && node.scrollWidth > node.clientWidth + 4;
              if (canY || canX) {
                const beforeTop = node.scrollTop, beforeLeft = node.scrollLeft;
                node.scrollBy({ top: canY ? dy : 0, left: canX ? dx : 0, behavior: 'smooth' });
                if (canY ? (dy > 0 ? beforeTop < node.scrollHeight - node.clientHeight - 2 : beforeTop > 2) : (dx > 0 ? beforeLeft < node.scrollWidth - node.clientWidth - 2 : beforeLeft > 2)) {
                  scrolled = true;
                  break;
                }
              }
              node = node.parentElement;
            }
            if (!scrolled) {
              window.scrollBy({ top: dy, left: dx, behavior: 'smooth' });
            }
            return { ok: true, detail: '已滑动页面' };
            """
            let args: [String: Any] = ["nx": normX, "ny": normY, "dir": dir, "amount": amount]
            _ = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page)
            return (true, "已滑动页面")

        case .turnPage:
            let isNext = (command.direction != "prev")
            let js = """
            if (targetPage && targetPage > 0) {
              if (window.Reveal && typeof window.Reveal.slide === 'function') {
                window.Reveal.slide(targetPage - 1);
                return { ok: true, detail: '已跳至第 ' + targetPage + ' 页' };
              }
              const slides = document.querySelectorAll('.slide, section[data-slide], .page');
              if (slides.length >= targetPage) {
                slides[targetPage - 1].scrollIntoView({ behavior: 'smooth', block: 'start' });
                return { ok: true, detail: '已跳至第 ' + targetPage + ' 页' };
              }
            }
            if (window.Reveal && typeof (isNext ? window.Reveal.next : window.Reveal.prev) === 'function') {
              isNext ? window.Reveal.next() : window.Reveal.prev();
              return { ok: true, detail: isNext ? '已翻到下一页' : '已翻到上一页' };
            }
            const directFn = isNext
              ? (window.nextSlide || window.inkBridgeNextSlide || window.goNextSlide)
              : (window.prevSlide || window.inkBridgePrevSlide || window.goPrevSlide);
            if (typeof directFn === 'function') {
              directFn();
              return { ok: true, detail: isNext ? '已翻到下一页' : '已翻到上一页' };
            }
            const key = isNext ? 'ArrowRight' : 'ArrowLeft';
            const code = isNext ? 39 : 37;
            (document.body || document).dispatchEvent(new KeyboardEvent('keydown', { key, code: key, keyCode: code, which: code, bubbles: true, cancelable: true }));
            const sel = isNext
              ? ['[data-nav="next"]', '[data-action="next"]', '.next-slide', '.slide-next', '#next-btn', '#btn-next', 'button.next', '[aria-label*="下一页"]', '[aria-label*="下一张"]']
              : ['[data-nav="prev"]', '[data-action="prev"]', '.prev-slide', '.slide-prev', '#prev-btn', '#btn-prev', 'button.prev', '[aria-label*="上一页"]', '[aria-label*="上一张"]'];
            for (const s of sel) {
              const btn = document.querySelector(s);
              if (btn && !btn.disabled) {
                const r = btn.getBoundingClientRect();
                if (r.width > 0 && r.height > 0) {
                  btn.click();
                  return { ok: true, detail: isNext ? '已翻到下一页' : '已翻到上一页' };
                }
              }
            }
            const labelNeedles = isNext ? ['下一页', '下一张', '下页', '下一节', 'next'] : ['上一页', '上一张', '上页', '上一节', 'prev', 'previous'];
            for (const btn of Array.from(document.querySelectorAll('button, a, [role="button"]'))) {
              if (btn.disabled) continue;
              const r = btn.getBoundingClientRect();
              if (r.width < 12 || r.height < 12) continue;
              const t = ((btn.innerText || '') + ' ' + (btn.getAttribute('aria-label') || '') + ' ' + (btn.getAttribute('title') || '')).trim().toLowerCase();
              if (t && labelNeedles.some(n => t === n || t.includes(n))) {
                btn.click();
                return { ok: true, detail: isNext ? '已翻到下一页' : '已翻到上一页' };
              }
            }
            window.scrollBy({ top: (isNext ? 1 : -1) * Math.round((window.innerHeight || 720) * 0.85), behavior: 'smooth' });
            return { ok: true, detail: isNext ? '已翻到下一页' : '已翻到上一页' };
            """
            let args: [String: Any] = ["isNext": isNext, "targetPage": command.page ?? 0]
            if let res = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any] {
                return ((res["ok"] as? Bool) ?? true, (res["detail"] as? String) ?? "已翻页")
            }
            return (true, isNext ? "已翻到下一页" : "已翻到上一页")
        }
    }

    /// 使用原生橡皮擦真实擦除 HTML 画布上的笔迹（区域/路径/上一组/仅清空 AI 临时笔迹/全部，单步可撤销），彻底杜绝用白笔涂抹假擦除。
    func eraseHTMLInk(
        _ command: EraseInkCommand,
        lastAIStrokeCount: Int,
        aiStrokeCreationDates: Set<Date> = []
    ) async -> (ok: Bool, detail: String, erasedCount: Int) {
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            return (false, "课件视图尚未就绪", 0)
        }
        let transform = effectiveAnchorTransform()
        let visible = projectedDrawing
        let strokes = visible.strokes

        switch command.scope {
        case .all:
            let count = strokes.count
            if count > 0 {
                commitDrawingChange(PKDrawing(), actionName: "AI 清空笔迹")
            }
            if command.includeItems {
                let tapes = anchorEngine.currentEditingLayer.tapes
                for t in tapes { deleteTape(id: t.id) }
                let boxes = anchorEngine.currentEditingLayer.textBoxes
                for b in boxes { deleteTextBox(id: b.id) }
            }
            return (true, count > 0 ? "已清空本页 \(count) 笔" : "本页暂无笔迹", count)

        case .aiAll:
            guard !strokes.isEmpty else {
                return (true, "本页暂无 AI 笔迹", 0)
            }
            guard !aiStrokeCreationDates.isEmpty else {
                return (true, "本页暂无可清空的 AI 笔迹（已保留全部用户手写）", 0)
            }
            let filtered = RealtimeLassoTransformMath.filterRemovingAIStrokes(
                strokes,
                aiTokens: aiStrokeCreationDates,
                tokenOf: { $0.path.creationDate }
            )
            if filtered.removedCount > 0 {
                commitDrawingChange(PKDrawing(strokes: filtered.kept), actionName: "AI 清空 AI 笔迹")
                return (true, "已清空 \(filtered.removedCount) 笔 AI 笔迹（已保留用户手写）", filtered.removedCount)
            }
            return (true, "本页暂无可清空的 AI 笔迹（已保留用户手写）", 0)

        case .last:
            guard !strokes.isEmpty else {
                return (false, "当前页面没有可擦除的笔迹", 0)
            }
            let dropIndices: Set<Int>
            if lastAIStrokeCount > 0 && !aiStrokeCreationDates.isEmpty {
                dropIndices = Set(
                    strokes.indices.lazy
                        .filter { aiStrokeCreationDates.contains(strokes[$0].path.creationDate) }
                        .suffix(lastAIStrokeCount)
                )
            } else {
                let dropCount = (lastAIStrokeCount > 0 && lastAIStrokeCount <= strokes.count) ? lastAIStrokeCount : 1
                dropIndices = Set((strokes.count - dropCount)..<strokes.count)
            }
            guard !dropIndices.isEmpty else {
                return (false, "未找到上一组可擦除的 AI 笔迹", 0)
            }
            let kept = strokes.enumerated().compactMap { dropIndices.contains($0.offset) ? nil : $0.element }
            commitDrawingChange(PKDrawing(strokes: kept), actionName: "AI 擦除笔迹")
            return (true, "已擦除 \(dropIndices.count) 笔", dropIndices.count)

        case .region:
            let hitContentRect: CGRect? = command.bounds.map { $0.toRect(in: bounds).applying(transform.screenToContent) }
            let pathContentPts: [CGPoint] = command.points.map { $0.toPoint(in: bounds).applying(transform.screenToContent) }
            let scaleRatio = max(0.3, hypot(transform.screenToContent.a, transform.screenToContent.b))
            let radiusInContent = CGFloat(command.radius) * scaleRatio
            let pad: CGFloat = max(18, radiusInContent)

            func strokeMatches(_ stroke: PKStroke, extraPad: CGFloat) -> Bool {
                let sRect = stroke.renderBounds
                if let hitRect = hitContentRect {
                    if sRect.intersects(hitRect.insetBy(dx: -extraPad, dy: -extraPad)) {
                        return true
                    }
                }
                if !pathContentPts.isEmpty {
                    let threshold = max(radiusInContent, extraPad)
                    for p in pathContentPts {
                        if sRect.insetBy(dx: -threshold, dy: -threshold).contains(p) {
                            // 精检轨迹采样点距离，避免大包围盒误删
                            let step = max(1, stroke.path.count / 24)
                            var idx = 0
                            while idx < stroke.path.count {
                                let sp = stroke.path[idx].location
                                if hypot(sp.x - p.x, sp.y - p.y) <= threshold * 1.4 {
                                    return true
                                }
                                idx += step
                            }
                        }
                    }
                }
                return false
            }

            var remaining = strokes.filter { !strokeMatches($0, extraPad: pad) }
            // 若模型坐标偏差几十像素导致零命中，适度放宽容差再匹配一次
            if remaining.count == strokes.count && !strokes.isEmpty {
                remaining = strokes.filter { !strokeMatches($0, extraPad: pad * 2.4) }
            }
            let removedStrokes = strokes.count - remaining.count
            if removedStrokes > 0 {
                commitDrawingChange(PKDrawing(strokes: remaining), actionName: "AI 擦除笔迹")
            }

            var removedItems = 0
            if command.includeItems, let hitRect = hitContentRect {
                let expanded = hitRect.insetBy(dx: -16, dy: -16)
                for tape in anchorEngine.currentEditingLayer.tapes where scrollLayout.displayed(tape.rect, id: tape.id).intersects(expanded) {
                    deleteTape(id: tape.id)
                    removedItems += 1
                }
                for box in anchorEngine.currentEditingLayer.textBoxes where scrollLayout.displayed(box.rect, id: box.id).intersects(expanded) {
                    deleteTextBox(id: box.id)
                    removedItems += 1
                }
            }

            if removedStrokes == 0 && removedItems == 0 {
                return (false, "该区域未找到可擦除的笔迹", 0)
            }
            return (true, "已擦除 \(removedStrokes + removedItems) 项", removedStrokes + removedItems)
        }
    }

    /// 调用墨页 HTML 工具箱全部原生实体能力（复习胶带、可编辑文本框、套索删改移、直尺、调整画笔样式）。
    func performHTMLToolboxAction(_ command: ToolboxActionCommand) async -> (ok: Bool, detail: String) {
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            return (false, "课件视图尚未就绪")
        }
        let transform = effectiveAnchorTransform()

        switch command.op {
        case .addTape:
            let contentRect: CGRect
            if let normRect = command.bounds {
                let vr = normRect.toRect(in: bounds)
                let cr = vr.applying(transform.screenToContent)
                contentRect = CGRect(
                    x: cr.minX,
                    y: cr.minY,
                    width: max(64, cr.width),
                    height: max(20, min(88, cr.height))
                )
            } else {
                let vp = command.point?.toPoint(in: bounds) ?? CGPoint(x: bounds.midX, y: bounds.midY)
                let cp = vp.applying(transform.screenToContent)
                contentRect = CGRect(x: cp.x - 95, y: cp.y - controller.tapeWidth * 0.5, width: 190, height: controller.tapeWidth)
            }
            let style: TapeStyle = command.tapeStyle.flatMap(TapeStyle.init(rawValue:)) ?? controller.tapeStyle
            let tape = TapeAnnotation(rect: contentRect, style: style, isRevealed: false)
            addTape(tape)
            return (true, "已贴上复习胶带")

        case .toggleTape:
            let tapes = anchorEngine.currentEditingLayer.tapes
            guard !tapes.isEmpty else { return (false, "当前页面没有复习胶带") }
            let target: TapeAnnotation
            if let normPt = command.point {
                let cp = normPt.toPoint(in: bounds).applying(transform.screenToContent)
                target = tapes.min(by: {
                    let r1 = scrollLayout.displayed($0.rect, id: $0.id)
                    let r2 = scrollLayout.displayed($1.rect, id: $1.id)
                    return hypot(r1.midX - cp.x, r1.midY - cp.y) < hypot(r2.midX - cp.x, r2.midY - cp.y)
                }) ?? tapes.last!
            } else {
                target = tapes.last!
            }
            toggleTape(id: target.id)
            return (true, target.isRevealed ? "已盖上胶带" : "已揭开胶带")

        case .revealAllTapes:
            setAllTapesRevealed(true)
            return (true, "已揭开全部复习胶带")

        case .coverAllTapes:
            setAllTapesRevealed(false)
            return (true, "已盖上全部复习胶带")

        case .removeTape:
            let tapes = anchorEngine.currentEditingLayer.tapes
            guard !tapes.isEmpty else { return (false, "当前页面没有可移除的胶带") }
            let target: TapeAnnotation
            if let normRect = command.bounds {
                let cr = normRect.toRect(in: bounds).applying(transform.screenToContent)
                target = tapes.first(where: { scrollLayout.displayed($0.rect, id: $0.id).intersects(cr) }) ?? tapes.last!
            } else if let normPt = command.point {
                let cp = normPt.toPoint(in: bounds).applying(transform.screenToContent)
                target = tapes.min(by: {
                    let r1 = scrollLayout.displayed($0.rect, id: $0.id)
                    let r2 = scrollLayout.displayed($1.rect, id: $1.id)
                    return hypot(r1.midX - cp.x, r1.midY - cp.y) < hypot(r2.midX - cp.x, r2.midY - cp.y)
                }) ?? tapes.last!
            } else {
                target = tapes.last!
            }
            deleteTape(id: target.id)
            return (true, "已移除复习胶带")

        case .addTextBox:
            let text = command.text ?? "笔记备注"
            let contentRect: CGRect
            if let normRect = command.bounds {
                let cr = normRect.toRect(in: bounds).applying(transform.screenToContent)
                contentRect = CGRect(x: cr.minX, y: cr.minY, width: max(140, cr.width), height: max(48, cr.height))
            } else {
                let vp: CGPoint
                if let pt = command.point {
                    vp = pt.toPoint(in: bounds)
                } else if let blank = latestPreferredHTMLBlankViewportZones.first {
                    vp = CGPoint(x: blank.minX + 120, y: blank.minY + 46)
                } else {
                    vp = CGPoint(x: bounds.midX, y: bounds.midY)
                }
                let cp = vp.applying(transform.screenToContent)
                let estW = min(320, max(160, CGFloat(text.count) * 18 + 36))
                contentRect = CGRect(x: max(12, cp.x - estW * 0.5), y: max(12, cp.y - 36), width: estW, height: 76)
            }
            let color = command.colorHex.flatMap(InkColor.init(hex:)) ?? controller.brush.color
            let box = TextAnnotation(
                rect: contentRect,
                text: text,
                fontSize: command.fontSizePt ?? 17.0,
                textColor: color
            )
            addTextBox(box, focusImmediately: false)
            return (true, "已插入可编辑文本框")

        case .lassoDelete:
            guard let normRect = command.bounds else {
                return (false, "请指明套索选区位置")
            }
            let cr = normRect.toRect(in: bounds).applying(transform.screenToContent).insetBy(dx: -4, dy: -4)
            let strokes = projectedDrawing.strokes
            let matched = htmlLassoStrokeIndices(inContentRect: cr)
            guard !matched.isEmpty else { return (false, "选区内未找到可删除笔迹") }
            let kept = strokes.enumerated().compactMap { matched.contains($0.offset) ? nil : $0.element }
            commitDrawingChange(PKDrawing(strokes: kept), actionName: "AI 套索删除")
            return (true, "已套索删除 \(matched.count) 笔")

        case .lassoRecolor:
            guard let normRect = command.bounds,
                  let newColor = command.colorHex.flatMap(InkColor.init(hex:))?.uiColor else {
                return (false, "缺少套索选区或目标颜色")
            }
            let cr = normRect.toRect(in: bounds).applying(transform.screenToContent).insetBy(dx: -4, dy: -4)
            let matched = htmlLassoStrokeIndices(inContentRect: cr)
            guard !matched.isEmpty else { return (false, "选区内未找到笔迹") }
            let updated = projectedDrawing.strokes.enumerated().map { idx, stroke -> PKStroke in
                guard matched.contains(idx) else { return stroke }
                var copy = stroke
                copy.ink = PKInk(stroke.ink.inkType, color: newColor.withAlphaComponent(1.0))
                return copy
            }
            commitDrawingChange(PKDrawing(strokes: updated), actionName: "AI 套索改色")
            return (true, "已为 \(matched.count) 笔更换颜色")

        case .lassoMove:
            guard let normRect = command.bounds, let targetEnd = command.endPoint else {
                return (false, "缺少套索选区或移动终点")
            }
            let cr = normRect.toRect(in: bounds).applying(transform.screenToContent).insetBy(dx: -4, dy: -4)
            let strokes = projectedDrawing.strokes
            let movedIndices = htmlLassoStrokeIndices(inContentRect: cr)
            guard !movedIndices.isEmpty else { return (false, "选区内未找到笔迹") }
            let matchedUnion = movedIndices.reduce(CGRect.null) { $0.union(strokes[$1].renderBounds) }
            let originCenter = RealtimeLassoTransformMath.resolvePivot(
                explicitPoint: nil,
                selectionUnionRect: matchedUnion,
                fallbackRect: cr
            )
            let destCenter = targetEnd.toPoint(in: bounds).applying(transform.screenToContent)
            let shift = CGAffineTransform(translationX: destCenter.x - originCenter.x, y: destCenter.y - originCenter.y)
            let updated = strokes.enumerated().map { idx, stroke -> PKStroke in
                guard movedIndices.contains(idx) else { return stroke }
                return InkLasso.changed(stroke, by: shift)
            }
            commitDrawingChange(PKDrawing(strokes: updated), actionName: "AI 套索移动", reanchorIndices: movedIndices)
            return (true, "已移动 \(movedIndices.count) 笔")

        case .lassoRotate:
            guard let normRect = command.bounds else {
                return (false, "请指明套索旋转选区")
            }
            guard let angleDeg = command.angleDeg, angleDeg.isFinite else {
                return (false, "缺少旋转角度 angle_deg")
            }
            let cr = normRect.toRect(in: bounds).applying(transform.screenToContent).insetBy(dx: -4, dy: -4)
            let strokes = projectedDrawing.strokes
            let rotatedIndices = htmlLassoStrokeIndices(inContentRect: cr)
            guard !rotatedIndices.isEmpty else { return (false, "选区内未找到可旋转笔迹") }
            let matchedUnion = rotatedIndices.reduce(CGRect.null) { $0.union(strokes[$1].renderBounds) }
            let explicitPivot = command.point?.toPoint(in: bounds).applying(transform.screenToContent)
            let pivot = RealtimeLassoTransformMath.resolvePivot(
                explicitPoint: explicitPivot,
                selectionUnionRect: matchedUnion,
                fallbackRect: cr
            )
            let rotation = RealtimeLassoTransformMath.rotationTransform(angleDeg: angleDeg, around: pivot)
            let updated = strokes.enumerated().map { idx, stroke -> PKStroke in
                guard rotatedIndices.contains(idx) else { return stroke }
                return InkLasso.changed(stroke, by: rotation)
            }
            commitDrawingChange(PKDrawing(strokes: updated), actionName: "AI 套索旋转", reanchorIndices: rotatedIndices)
            return (true, "已将 \(rotatedIndices.count) 笔旋转 \(Int(angleDeg.rounded()))°")

        case .lassoScale:
            guard let normRect = command.bounds else {
                return (false, "请指明套索缩放选区")
            }
            guard let rawScale = command.scaleFactor, rawScale.isFinite, rawScale > 0 else {
                return (false, "缺少缩放倍率 scale_factor")
            }
            let cr = normRect.toRect(in: bounds).applying(transform.screenToContent).insetBy(dx: -4, dy: -4)
            let strokes = projectedDrawing.strokes
            let scaledIndices = htmlLassoStrokeIndices(inContentRect: cr)
            guard !scaledIndices.isEmpty else { return (false, "选区内未找到可缩放笔迹") }
            let matchedUnion = scaledIndices.reduce(CGRect.null) { $0.union(strokes[$1].renderBounds) }
            let explicitPivot = command.point?.toPoint(in: bounds).applying(transform.screenToContent)
            let pivot = RealtimeLassoTransformMath.resolvePivot(
                explicitPoint: explicitPivot,
                selectionUnionRect: matchedUnion,
                fallbackRect: cr
            )
            let scaleTransform = RealtimeLassoTransformMath.scaleTransform(factor: rawScale, around: pivot)
            let updated = strokes.enumerated().map { idx, stroke -> PKStroke in
                guard scaledIndices.contains(idx) else { return stroke }
                return InkLasso.changed(stroke, by: scaleTransform)
            }
            commitDrawingChange(PKDrawing(strokes: updated), actionName: "AI 套索缩放", reanchorIndices: scaledIndices)
            let clamped = RealtimeLassoTransformMath.clampedScaleFactor(rawScale)
            return (true, String(format: "已将 %d 笔缩放为 %.2f 倍", scaledIndices.count, Double(clamped)))

        case .toggleRuler:
            if let explicit = command.visible {
                controller.isRulerVisible = explicit
            } else {
                controller.toggleRuler()
            }
            return (true, controller.isRulerVisible ? "已打开直尺" : "已收起直尺")

        case .setBrush:
            var style = controller.writingStyle
            if let toolName = command.tool {
                switch toolName {
                case "highlighter", "marker": style.brushKind = .highlighter
                case "pencil": style.brushKind = .pencil
                case "fountain_pen", "fountain": style.brushKind = .fountainPen
                case "monoline": style.brushKind = .monoline
                case "watercolor": style.brushKind = .watercolor
                case "crayon": style.brushKind = .crayon
                case "dashed", "dash": style.dashStyle = .dashed
                default: style.brushKind = .ballpoint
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
            controller.updateWritingStyle(style)
            return (true, "已更新工具箱笔刷样式")

        case .highlight, .laserPoint:
            return (true, "已由主控执行")
        }
    }

    @discardableResult
    func commitAIHTMLStrokes(_ strokes: [PKStroke], targetSceneKey: String, actionName: String,
                             replacing: Set<Date> = []) -> Bool {
        guard !strokes.isEmpty else { return false }

        if targetSceneKey == anchorEngine.activeEditingLayerKey {
            let previous = projectedDrawing.strokes
            if replacing.isEmpty {
                commitIncrementalStrokes(strokes, fullDrawing: PKDrawing(strokes: previous + strokes),
                                         actionName: actionName, cohesiveGroup: true)
            } else {
                let kept = previous.filter { !replacing.contains($0.path.creationDate) }
                let next = PKDrawing(strokes: kept + strokes)
                commitDrawingChange(next, actionName: actionName, reanchorIndices: Set(kept.count..<next.strokes.count))
            }
            let transform = effectiveAnchorTransform()
            overlayView.syncLayerState(
                drawing: projectedDrawing,
                tapes: anchorEngine.currentEditingLayer.tapes,
                textBoxes: anchorEngine.currentEditingLayer.textBoxes,
                stickyNotes: anchorEngine.currentEditingLayer.stickyNotes,
                transform: transform
            )
            triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: !replacing.isEmpty)
            return true
        }

        // 用户已切至其他章节/幻灯片时，安全追加合并到目标章节图层并落盘，不污染当前视野。
        let currentTargetLayer: HTMLSceneLayerState
        if targetSceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            currentTargetLayer = anchorEngine.document.globalBlackboardLayer
        } else {
            currentTargetLayer = anchorEngine.layer(for: targetSceneKey) ?? HTMLSceneLayerState(sceneKey: targetSceneKey)
        }
        let existing = (try? PKDrawing(data: currentTargetLayer.drawingData)) ?? PKDrawing()
        let kept = replacing.isEmpty ? existing.strokes : existing.strokes.filter { !replacing.contains($0.path.creationDate) }
        let merged = PKDrawing(strokes: kept + strokes)
        let updatedLayer = anchorEngine.updateLayerDrawingData(merged.dataRepresentation(), forSceneKey: targetSceneKey)
        dirtySceneKeys.insert(targetSceneKey)
        localMutationCounters[targetSceneKey, default: 0] += 1
        persistLayerIfDirty(updatedLayer, immediately: true)
        pushObservedStateToController()
        return true
    }

    // MARK: Wave B HTMLLiveInkCommitDelegate 完整工具箱与 AI 对象修正桥接

    private func htmlLassoStrokeIndices(inContentRect contentRect: CGRect) -> Set<Int> {
        let drawing = projectedDrawing
        guard !drawing.strokes.isEmpty, !contentRect.isNull, !contentRect.isEmpty else { return [] }
        func match(_ rect: CGRect) -> Set<Int> {
            let outline = [
                CGPoint(x: rect.minX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY)
            ]
            return Set(InkLasso.strokes(
                in: drawing,
                inside: outline,
                includingShapeCorners: false,
                cornerClip: { [scrollLayout] in scrollLayout.clip(for: $0) }
            ))
        }
        let exact = match(contentRect)
        if !exact.isEmpty { return exact }
        return match(contentRect.insetBy(dx: -10, dy: -10))
    }

    private func performAtomicHTMLUndoStep<T>(_ body: () -> T) -> T {
        guard !canvasUndoManager.isUndoing, !canvasUndoManager.isRedoing else {
            return body()
        }
        let wasGroupingByEvent = canvasUndoManager.groupsByEvent
        if wasGroupingByEvent && canvasUndoManager.groupingLevel > 0 {
            canvasUndoManager.endUndoGrouping()
        }
        canvasUndoManager.groupsByEvent = false
        canvasUndoManager.beginUndoGrouping()
        defer {
            canvasUndoManager.endUndoGrouping()
            canvasUndoManager.groupsByEvent = wasGroupingByEvent
        }
        return body()
    }

    @discardableResult
    func deleteHTMLStickyNote(id stickyNoteID: UUID?) -> UUID? {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        guard !notes.isEmpty else { return nil }
        let target: StickyNoteAnnotation? = stickyNoteID.flatMap { id in notes.first(where: { $0.id == id }) } ?? notes.last
        guard let target else { return nil }
        return performAtomicHTMLUndoStep {
            deleteStickyNote(id: target.id)
            return target.id
        }
    }

    @discardableResult
    func deleteAllHTMLStickyNotes() -> Int {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        guard !notes.isEmpty else { return 0 }
        let removed = notes
        return performAtomicHTMLUndoStep {
            for note in removed {
                deleteStickyNote(id: note.id)
            }
            canvasUndoManager.setActionName("清空便签")
            return removed.count
        }
    }

    @discardableResult
    func moveHTMLStickyNote(id stickyNoteID: UUID?, toViewportRect viewportRect: CGRect) -> Bool {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        guard let target = stickyNoteID.flatMap({ id in notes.first(where: { $0.id == id }) }) ?? notes.last else {
            return false
        }
        let transform = effectiveAnchorTransform()
        let contentRect = viewportRect.applying(transform.screenToContent)
        let clampedW = min(max(contentRect.width, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth)
        let clampedH = min(max(contentRect.height, StickyNoteAnnotation.minSize.height), StickyNoteAnnotation.maxHeight)
        var updated = target
        updated.rect = CGRect(x: max(8, contentRect.minX), y: max(8, contentRect.minY), width: clampedW, height: clampedH)
        updated.updatedAt = Date()
        return performAtomicHTMLUndoStep {
            updateStickyNote(updated, actionName: "移动便签")
            return true
        }
    }

    @discardableResult
    func updateHTMLStickyNoteMetadata(id stickyNoteID: UUID?, title: String?, style: StickyNotePaperStyle?) -> Bool {
        let notes = anchorEngine.currentEditingLayer.stickyNotes
        guard let target = stickyNoteID.flatMap({ id in notes.first(where: { $0.id == id }) }) ?? notes.last else {
            return false
        }
        var updated = target
        if let title, !title.isEmpty { updated.title = title }
        if let style { updated.style = style }
        updated.updatedAt = Date()
        return performAtomicHTMLUndoStep {
            updateStickyNote(updated, actionName: "更新便签")
            return true
        }
    }

    func performHTMLLassoAction(_ command: LassoActionCommand) async -> (ok: Bool, detail: String, extra: [String: String]) {
        let bounds = workspaceContainerView.bounds
        guard bounds.width > 10, bounds.height > 10 else {
            return (false, "课件视图尚未就绪", [:])
        }
        let transform = effectiveAnchorTransform()

        func selectFromCommandIfNeeded(preferRectangle: Bool) -> CanvasLassoSelectionSnapshot? {
            if let existing = controller.lassoSelection, command.bounds == nil && command.points.isEmpty {
                return existing
            }
            let desiredMode: IBLassoSelectionMode = {
                switch command.mode?.lowercased() {
                case "rectangle", "rect", "box": return .rectangle
                case "freehand", "freeform", "lasso": return .freeform
                default: return preferRectangle ? .rectangle : .freeform
                }
            }()
            let contentRect = command.bounds.map { $0.toRect(in: bounds).applying(transform.screenToContent) }
            let contentPoly = command.points.map { $0.toPoint(in: bounds).applying(transform.screenToContent) }
            guard contentRect != nil || contentPoly.count >= 3 else { return controller.lassoSelection }
            controller.selectTool(.lasso)
            controller.lassoMode = desiredMode
            return overlayView.selectLassoProgrammatically(
                mode: desiredMode,
                contentRect: contentRect,
                contentPolygon: contentPoly
            )
        }

        switch command.op {
        case .select:
            let preferRect = (command.targetLandmarkID != nil || command.targetText != nil)
            guard let snap = selectFromCommandIfNeeded(preferRectangle: preferRect) else {
                return (false, "选区内未找到可选中笔迹或区域", [:])
            }
            var extra: [String: String] = [
                "mode": snap.mode == .rectangle ? "rectangle" : "freehand",
                "stroke_count": "\(snap.selectedIndices.count)"
            ]
            if !snap.screenBounds.isNull, !snap.screenBounds.isEmpty {
                extra["selection_bbox_1000"] = "\(SpatialLayoutSceneSummary.bbox1000(for: snap.screenBounds, in: bounds))"
            }
            let detail = snap.mode == .rectangle
                ? "已方形框选指定区域（含 \(snap.selectedIndices.count) 笔）"
                : "已自由套索选中 \(snap.selectedIndices.count) 笔"
            return (true, detail, extra)

        case .clear:
            clearLassoSelection()
            return (true, "已取消套索选区", [:])

        case .duplicate:
            guard selectFromCommandIfNeeded(preferRectangle: false) != nil else {
                return (false, "当前无活跃套索选区可复制", [:])
            }
            duplicateLassoSelection()
            return (true, "已复制套索选区", [:])

        case .copySnapshot:
            guard selectFromCommandIfNeeded(preferRectangle: true) != nil else {
                return (false, "当前无活跃套索选区可截图", [:])
            }
            let img = await copyLassoRegionSnapshotToPasteboard()
            return (img != nil, img != nil ? "已复制选区截图到剪贴板" : "选区截图失败", [:])

        case .convertMath:
            guard selectFromCommandIfNeeded(preferRectangle: false) != nil else {
                return (false, "请先套索选中要转换的公式", [:])
            }
            sendLassoSelectionToAI(mode: .typeset)
            return (true, "已将套索选区发送转标准公式", [:])

        case .askAI:
            guard selectFromCommandIfNeeded(preferRectangle: true) != nil else {
                return (false, "请先框选要发给 AI 的区域", [:])
            }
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
            sendLassoSelectionToAI(mode: mode)
            return (true, "已将套索选区发给 AI", [:])

        case .teach:
            guard let snap = selectFromCommandIfNeeded(preferRectangle: true) else {
                return (false, "请先框选要讲解的区域", [:])
            }
            let bbox = SpatialLayoutSceneSummary.bbox1000(for: snap.screenBounds, in: bounds)
            return (true, "已选中区域准备进入讲题", ["selection_bbox_1000": "\(bbox)"])

        case .move, .delete, .recolor, .rotate, .scale:
            let effectiveBounds: RealtimeNormRect? = command.bounds ?? controller.lassoSelection.map {
                RealtimeNormRect.from(rect: $0.screenBounds, in: bounds)
            }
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
            let res = await performHTMLToolboxAction(legacy)
            if res.ok && command.op == .delete {
                clearLassoSelection()
            }
            return (res.ok, res.detail, [:])
        }
    }

    func performHTMLEntityAction(_ command: CanvasEntityActionCommand) async -> (ok: Bool, detail: String) {
        let bounds = workspaceContainerView.bounds
        let transform = effectiveAnchorTransform()

        switch command.op {
        case .deletePage:
            return (false, "HTML 互动课件不支持删除静态页面")

        case .switchLayer:
            let wantBlackboard: Bool? = {
                switch command.layer?.lowercased() {
                case "blackboard", "board", "global": return true
                case "page", "scene", "slide", "courseware": return false
                default: return nil
                }
            }()
            if let want = wantBlackboard {
                if anchorEngine.document.isGlobalBlackboardActive != want {
                    toggleGlobalBlackboard()
                }
            } else {
                toggleGlobalBlackboard()
            }
            return (true, anchorEngine.document.isGlobalBlackboardActive ? "已切换至全局黑板层" : "已切回当前课件批注层")

        case .editTextBox:
            let boxes = anchorEngine.currentEditingLayer.textBoxes
            guard !boxes.isEmpty else { return (false, "当前页没有可编辑的文本框") }
            let target: TextAnnotation = {
                if let pt = command.point?.toPoint(in: bounds).applying(transform.screenToContent) {
                    return boxes.min(by: {
                        let r1 = scrollLayout.displayed($0.rect, id: $0.id)
                        let r2 = scrollLayout.displayed($1.rect, id: $1.id)
                        return hypot(r1.midX - pt.x, r1.midY - pt.y) < hypot(r2.midX - pt.x, r2.midY - pt.y)
                    }) ?? boxes.last!
                }
                return boxes.last!
            }()
            var updated = target
            if let text = command.text { updated.text = text }
            if let fontSize = command.fontSizePt { updated.fontSize = fontSize }
            if let hex = command.colorHex, let c = InkColor(hex: hex) { updated.textColor = c }
            updateTextBox(updated)
            return (true, "已更新文本框内容")

        case .moveTextBox:
            guard let endPt = command.endPoint?.toPoint(in: bounds).applying(transform.screenToContent) else {
                return (false, "缺少文本框移动终点")
            }
            let boxes = anchorEngine.currentEditingLayer.textBoxes
            guard !boxes.isEmpty else { return (false, "当前页没有可移动的文本框") }
            let target: TextAnnotation = {
                if let pt = command.point?.toPoint(in: bounds).applying(transform.screenToContent) {
                    return boxes.min(by: {
                        let r1 = scrollLayout.displayed($0.rect, id: $0.id)
                        let r2 = scrollLayout.displayed($1.rect, id: $1.id)
                        return hypot(r1.midX - pt.x, r1.midY - pt.y) < hypot(r2.midX - pt.x, r2.midY - pt.y)
                    }) ?? boxes.last!
                }
                return boxes.last!
            }()
            var updated = target
            updated.rect = CGRect(
                x: max(8, endPt.x - updated.rect.width * 0.5),
                y: max(8, endPt.y - updated.rect.height * 0.5),
                width: updated.rect.width,
                height: updated.rect.height
            )
            scrollLayout.reanchorItem(updated.id, rect: updated.rect)
            syncScrollLayout()
            persistScrollAnchors()
            updateTextBox(updated)
            return (true, "已移动文本框")

        case .deleteTextBox:
            let boxes = anchorEngine.currentEditingLayer.textBoxes
            guard !boxes.isEmpty else { return (false, "当前页没有可删除的文本框") }
            let target: TextAnnotation = {
                if let pt = command.point?.toPoint(in: bounds).applying(transform.screenToContent) {
                    return boxes.min(by: {
                        let r1 = scrollLayout.displayed($0.rect, id: $0.id)
                        let r2 = scrollLayout.displayed($1.rect, id: $1.id)
                        return hypot(r1.midX - pt.x, r1.midY - pt.y) < hypot(r2.midX - pt.x, r2.midY - pt.y)
                    }) ?? boxes.last!
                }
                return boxes.last!
            }()
            deleteTextBox(id: target.id)
            return (true, "已删除文本框")

        case .removeAllTapes:
            let tapes = anchorEngine.currentEditingLayer.tapes
            guard !tapes.isEmpty else { return (false, "当前页没有复习胶带") }
            canvasUndoManager.beginUndoGrouping()
            for t in tapes { deleteTape(id: t.id) }
            canvasUndoManager.endUndoGrouping()
            canvasUndoManager.setActionName("清空复习胶带")
            return (true, "已移除本页全部 \(tapes.count) 条胶带")
        }
    }

    func moveHTMLAIStrokes(creationDates: Set<Date>, deltaInContent: CGPoint, actionName: String) -> Bool {
        let strokes = projectedDrawing.strokes
        guard !strokes.isEmpty, !creationDates.isEmpty else { return false }
        var movedIndices = Set<Int>()
        let shift = CGAffineTransform(translationX: deltaInContent.x, y: deltaInContent.y)
        let updated = strokes.enumerated().map { idx, stroke -> PKStroke in
            guard creationDates.contains(stroke.path.creationDate) else { return stroke }
            movedIndices.insert(idx)
            return InkLasso.changed(stroke, by: shift)
        }
        guard !movedIndices.isEmpty else { return false }
        commitDrawingChange(PKDrawing(strokes: updated), actionName: actionName, reanchorIndices: movedIndices)
        triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: true)
        return true
    }

    func deleteHTMLAIStrokes(creationDates: Set<Date>, actionName: String) -> Int {
        let strokes = projectedDrawing.strokes
        guard !strokes.isEmpty, !creationDates.isEmpty else { return 0 }
        let kept = strokes.filter { !creationDates.contains($0.path.creationDate) }
        let removed = strokes.count - kept.count
        guard removed > 0 else { return 0 }
        commitDrawingChange(PKDrawing(strokes: kept), actionName: actionName)
        triggerExternalMirrorRefresh(needsWebCapture: false, needsFullInkRedraw: true)
        return removed
    }

    func survivingHTMLStrokeDates() -> Set<Date>? {
        Set(projectedDrawing.strokes.map(\.path.creationDate))
    }

    func forwardHTMLLaserToExternalDisplay(viewportPoint: CGPoint?) {
        guard isPresentingExternal else { return }
        let settings = InkBridgePreferencesStore.shared.laserSettings
        guard let pt = viewportPoint, workspaceContainerView.bounds.width > 10, workspaceContainerView.bounds.height > 10 else {
            forwardLaserToExternalDisplay(event: .cleared, ipadPoint: nil, settings: settings)
            return
        }
        let b = workspaceContainerView.bounds
        let norm = CGPoint(
            x: min(max((pt.x - b.minX) / b.width, 0), 1),
            y: min(max((pt.y - b.minY) / b.height, 0), 1)
        )
        forwardLaserToExternalDisplay(event: .began(norm), ipadPoint: pt, settings: settings)
        forwardLaserToExternalDisplay(event: .moved(norm), ipadPoint: pt, settings: settings)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, self.isPresentingExternal else { return }
            self.forwardLaserToExternalDisplay(event: .ended, ipadPoint: nil, settings: settings)
            self.forwardLaserToExternalDisplay(event: .cleared, ipadPoint: nil, settings: settings)
        }
    }
}

// MARK: - SwiftUI 桥接视图（供 ios-ui 直接嵌入）

/// `HTMLCoursewareViewController` 的 SwiftUI 桥接组件。
struct HTMLCoursewareWorkspaceView: UIViewControllerRepresentable {
    let controller: HTMLCoursewareWorkspaceController

    func makeUIViewController(context: Context) -> HTMLCoursewareViewController {
        HTMLCoursewareViewController(controller: controller)
    }

    func updateUIViewController(_ uiViewController: HTMLCoursewareViewController, context: Context) {
        uiViewController.syncToolStateFromController()
        uiViewController.syncRulerVisibilityFromController()
    }

    static func dismantleUIViewController(_ uiViewController: HTMLCoursewareViewController, coordinator: ()) {
        uiViewController.handleDocumentClosed()
    }
}
