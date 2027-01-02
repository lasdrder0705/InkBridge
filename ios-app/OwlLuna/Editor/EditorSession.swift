import SwiftUI
import PencilKit
import InkBridgeKit

/// 纸张 / PDF / 无限白板画布的交互式放置与遮挡绘制工具态（对齐 HTML 端胶带拖绘与点按放置交互）。
enum PaperInteractiveToolMode: Equatable, Sendable {
    case none
    case tape
    case text
    case stickyNote
}

/// What the chrome needs from the page canvas, whatever its implementation.
@MainActor
protocol EditorCanvasControlling: AnyObject {
    func scrollToPage(_ index: Int, animated: Bool)
    func toolTrayDidChange()
    func setModalShowing(_ showing: Bool)
    /// Takes the keys back when something over a sheet has let them go.
    func reclaimKeys()
    func setDrawingPolicy(_ policy: PKCanvasViewDrawingPolicy)
    func fit(_ fit: PageFit)
    func setPresenting(_ presenting: Bool)
    func present(page index: Int)
    func setPageFlow(_ flow: PageFlow)
    func setLaserColor(_ color: LaserColor)
    func setExternalProjectionActive(_ active: Bool)
    func setLaserModeActive(_ active: Bool)
    func setLaserStyle(_ settings: LaserSettings)
    func setActiveDashStyle(_ style: StrokeDashStyle)
    func setWritingStyle(_ style: IBWritingStyleState)
    func setPaperInteractiveToolMode(_ mode: PaperInteractiveToolMode)
    func setTapeToolConfiguration(style: TapeStyle, bandWidth: CGFloat)
    func setStickyNoteToolStyle(_ style: StickyNotePaperStyle)
    func capturePureCanvasSnapshot(viewportRect: CGRect, highlightPolygon: [CGPoint]?) -> Data?
    var canvasViewportBounds: CGRect { get }
    func visibleCenter(ofPage index: Int) -> CGPoint?
    func visibleRect(ofPage index: Int) -> CGRect?
    func select(_ selection: ItemSelection?)
    func editText()
    func beginCrop()
    func endCrop(keeping: Bool)
    func resetCrop()
    func linksDidChange()
    func showReplay(_ timeline: ReplayTimeline?, at time: TimeInterval)
    func paneBecameActive()
    func setSelectingInk(_ selecting: Bool)
    func catchInk(inside outline: [CGPoint])
    func clearInkSelection()
    func keepHeldLoop()
    func duplicateInkSelection()
    /// Gives the caught ink a colour, as one undo step. Each stroke stays as faint as it was.
    func tintInkSelection(_ tint: UInt32)
    /// Shows the caught ink with its lines changed from how they were when the change began. Nothing is saved until it is settled.
    func tryInkLine(_ line: InkLine)
    /// Puts the line that was tried down as one undo step.
    func settleInkLine()
    /// Shows the caught ink in a colour, each stroke as faint as it was. Nothing is saved until it is settled.
    func tryInkTint(_ tint: UInt32)
    /// Puts the colour that was tried down as one undo step.
    func settleInkTint()
    /// Opens the card on the caught ink, as a tap on it does.
    func showInkMenu()
    func deleteInkSelection()
    func copyInkSelection()
    func cutInkSelection()
    var canPasteInk: Bool { get }
    @discardableResult func pasteInk(at point: CGPoint?) -> Bool
    @discardableResult func pastePicture(at point: CGPoint, placing: PicturePlacing) -> Bool
    func selectedInk() -> [PKDrawing]
    func selectedInkByPage() -> [(pageID: UUID, ink: PKDrawing)]
    func replaceInkSelection(with text: String) -> ItemSelection?
    func tapesDidChange()
    func setFinding(_ finding: Bool)
    func showFind(_ matches: [FindMatch], current: FindMatch?)
    func setZoomWindow(_ open: Bool)
    func setSelectingText(_ selecting: Bool)
    func selectAllText()
    func highlightSelectedText(_ color: HighlightColor)
    /// Where the pages are now, for a tab to come back to. Nil until they are on screen.
    func place() -> EditorPlace?
}

/// Wave A/B 兼容默认扩展：提前开放便签删除/更新、套索扩展、文本框增删改、清空胶带与外屏激光同步契约，
/// 确保未触碰的 `PageStack.swift` 在 Wave A 无缝编译，Wave B 直接覆盖实装。
extension EditorCanvasControlling {
    @discardableResult
    func deleteStickyNote(id stickyNoteID: UUID?) -> UUID? { nil }
    @discardableResult
    func deleteAllStickyNotesOnCurrentPage() -> Int { 0 }
    @discardableResult
    func moveStickyNote(id stickyNoteID: UUID?, toViewportRect viewportRect: CGRect) -> Bool { false }
    @discardableResult
    func updateStickyNoteMetadata(id stickyNoteID: UUID?, title: String?, style: StickyNotePaperStyle?) -> Bool { false }
    @discardableResult
    func selectLassoRegionForLiveVoice(mode: String, viewportRect: CGRect?, viewportPolygon: [CGPoint]) -> (ok: Bool, strokeCount: Int, bounds: CGRect?) {
        (false, 0, nil)
    }
    @discardableResult
    func editTextBoxForLiveVoice(atViewportPoint point: CGPoint?, text: String, colorHex: String?, fontSizePt: Double?) -> Bool { false }
    @discardableResult
    func moveTextBoxForLiveVoice(fromViewportPoint point: CGPoint?, toViewportPoint endPoint: CGPoint) -> Bool { false }
    @discardableResult
    func deleteTextBoxForLiveVoice(atViewportPoint point: CGPoint?) -> Bool { false }
    @discardableResult
    func removeAllTapesOnCurrentPageForLiveVoice() -> Int { 0 }
    func forwardLiveVoiceLaserToExternalDisplay(viewportPoint: CGPoint?) {}
    @discardableResult
    func pasteText(_ text: String, at stackPoint: CGPoint) -> Bool { false }
    @discardableResult
    func fitSelectedImageToPageWithBoundInk() -> Bool { false }
    func setBarrelEraserActive(_ enabled: Bool, haptics: Bool) {}
}

/// 长按纸张 / PDF 空白区弹出的「粘贴」微囊请求。
struct CanvasPasteMenuRequest: Equatable {
    let pointInView: CGPoint
    let stackPoint: CGPoint
    let hasInk: Bool
    let hasImage: Bool
    let hasText: Bool
}

struct ItemSelection: Equatable {
    let pageID: UUID
    let itemID: UUID
}

enum PageFit { case width, page }

/// Focus hides the chrome and leaves the tool tray; presenting hides both and turns the Pencil into a laser pointer;
/// replaying plays a recording while the ink written during it appears as it was written; selecting picks ink out
/// across pages to move, copy or delete; finding looks for words and marks them on the pages; selecting text picks
/// out a PDF page's own words to copy or highlight.
enum EditorMode: Equatable {
    case writing, focus, presenting, replaying, selecting, finding, selectingText

    /// What VoiceOver hears on entering the mode.
    var announcement: String {
        switch self {
        case .writing: String(localized: "Back to writing")
        case .focus: String(localized: "Focus mode. The toolbar is hidden.")
        case .presenting: String(localized: "Presenting. Drag on the page to point.")
        case .replaying: String(localized: "Replaying. Ink appears as it was written; tap ink to jump to that moment.")
        case .selecting: String(localized: "Selecting ink. Draw round ink on any page, then drag it.")
        case .finding: String(localized: "Find in notebook. Type what to look for.")
        case .selectingText: String(localized: "Selecting text. Drag across the words of a PDF page.")
        }
    }
}

@MainActor
@Observable
final class EditorSession {
    let document: NotebookDocument
    let recorder: NotebookRecorder
    let finder: NotebookFinder
    /// R16：每个纸张/PDF 编辑会话独立持有的 AI 截图与重试协调器，防止多窗口互相覆盖截图闭包与重试载荷。
    let aiCoordinator = AIInkCaptureCoordinator()
    var currentPage: Int
    /// Whether the tools are out. The tray itself also waits on the mode, see `showsToolTray`.
    var showsTools = true
    /// Whether anything can be undone or redone now. Nothing is while presenting or replaying.
    var canUndo = false
    var canRedo = false
    /// While a box is typed in, only a change of its style can be undone or redone from the bar.
    var undoesStyle = false
    var redoesStyle = false
    /// The picture, sticker, text box or link being arranged. The canvas owns it; it's mirrored here for the chrome.
    var selection: ItemSelection?
    /// 选中条目在 `PageStackController.view` 视口中的实时包围盒，用于定位浮动图片操作栏与更多菜单。
    var selectionViewportRect: CGRect?
    /// 长按 PDF/纸张空白区触发的「粘贴」浮层请求。
    var canvasPasteMenu: CanvasPasteMenuRequest?
    /// 页面管理器内剪切/拷贝暂存的页面剪贴板（支持跨页粘贴）。
    @ObservationIgnored var pageClipboard: [CopiedPageSnapshot] = []
    var isEditingText = false
    /// What is kept of the selected picture while it is being cropped. The canvas owns it; it's mirrored here for the chrome.
    var crop: CGRect?
    /// The whiteboard that is open on its own, if one is. The canvas owns it; it's mirrored here for the chrome.
    var openBoard: UUID?
    /// The page being written on is Chalkboard, where ink is light: the tray's pens show it so.
    var inkIsLight = false
    /// The page being written on is light paper shown dark, where ink is light too.
    var paperIsNight = false
    /// How far the zoom window stands above the foot of the editor's safe area, for the tray to stand on it.
    var zoomPanelLift: CGFloat = 0
    /// How much of the editor's foot the type strip covers while a box is typed in, the keyboard under it included, for the canvas to keep the words clear of it.
    var typeStripHeight: CGFloat = 0
    @ObservationIgnored private var sizeSteps: (run: UUID, last: ContinuousClock.Instant)?
    /// Where the ink dish is out, in the page view's points: at the Pencil's tip when it was squeezed. Nil while it is put away.
    var dish: CGPoint?
    /// Only this editor borrows the eraser while the barrel is held. The shared toolbox keeps the selected pen.
    var isBarrelEraserActive = false
    /// The words selected on a PDF page, while its text is being selected. The canvas owns the selection.
    var selectedText: String?
    /// The page a link was followed from, while the page it opened is still showing.
    private(set) var linkReturn: UUID?
    private(set) var mode = EditorMode.writing
    var ownsExternalProjection = false
    /// How many strokes the lasso has caught, with the tray's lasso in hand or while selecting ink.
    var inkSelectionCount = 0
    /// 套索选中笔迹在 `pageStack.view` 视口坐标系中的实时包围盒（拖拽变换中或无选区时为 `nil`，驱动浮动套索操作条跟随选区）。
    var inkSelectionViewportRect: CGRect?
    /// 顶部悬浮工具栏占据高度（供 Skydive 安全书写边界与新建便签避让顶栏）。
    var topFloatingChromeInset: CGFloat = 0
    /// 点按式交互放置（如点按贴便签或创建文本框）完成回调，通知宿主工具栏平滑切回书写笔。
    @ObservationIgnored var onInteractivePlacementCompleted: (() -> Void)?
    /// The colours and line widths of what the lasso has caught. The canvas keeps it; nil with nothing caught.
    var inkLook: InkLook?
    /// The card open on the page for ink, on what is caught or where bare paper was tapped. The canvas opens it.
    var inkMenu: InkMenu?
    /// Whether the round loop that started the selection can still be kept as the circle it reads as.
    var canKeepHeldLoop = false
    /// The study tape that is lifted for now. It isn't saved: every strip is back in place when the notebook is opened again.
    private(set) var liftedTapes: Set<UUID> = []
    /// The recording being replayed with its ink, and what was said in it if it has been transcribed.
    private(set) var replay: ReplayTimeline?
    private(set) var replayLines: [Transcript.Line] = []
    /// Where the position slider is held while it is dragged: the page follows it, not the sound, until it is let go.
    private(set) var scrubbing: TimeInterval?
    /// The zoom window: a magnified strip at the foot of the editor for writing small and neat.
    private(set) var isZoomWindowOpen = false
    /// What an imported PDF lists as its contents, for the pages still in the notebook.
    private(set) var contents: [OutlineEntry] = []
    @ObservationIgnored private var contentsPages: [UUID]?
    @ObservationIgnored private var replayPage: UUID?
    var laserColor = LaserColor.red {
        didSet { canvas?.setLaserColor(laserColor) }
    }
    var drawingInput: DrawingInput {
        didSet {
            UserDefaults.standard.set(drawingInput.rawValue, forKey: SettingsKey.drawingInput)
            canvas?.setDrawingPolicy(drawingInput.policy)
            if drawingInput != .pencilOnly { document.dismissNotices(.onlyPencilDraws) }
            if drawingInput == .pencilOnly { document.dismissNotices(.twoFingersScroll) }
        }
    }
    var pageFlow: PageFlow {
        didSet {
            UserDefaults.standard.set(pageFlow.rawValue, forKey: SettingsKey.pageFlow)
            canvas?.setPageFlow(pageFlow)
        }
    }
    /// Once a Pencil touches an iPhone's pages only the Pencil draws, as on an iPad, unless a choice was made before.
    func pencilSeen() {
        guard Device.isPhone, UserDefaults.standard.string(forKey: SettingsKey.drawingInput) == nil else { return }
        drawingInput = .pencilOnly
    }

    @ObservationIgnored weak var canvas: EditorCanvasControlling?
    /// The titles of the notebooks this one links to. Nil until they've been looked up.
    @ObservationIgnored var notebookTitles: [UUID: String]? {
        didSet { if notebookTitles != oldValue { canvas?.linksDidChange() } }
    }
    /// Called when a touch lands on the pages, so a window showing two notebooks knows which one is being worked on.
    @ObservationIgnored var onTouchDown: (() -> Void)?
    /// Whether this is the pane being worked in: a double-tap of the Pencil reaches both panes of a window.
    @ObservationIgnored var isActivePane: () -> Bool = { true }
    @ObservationIgnored var openURL: (URL) -> Void = { UIApplication.shared.open($0) }
    /// Opens another notebook, at a page if the link names one; the last value is the page the link sits on.
    @ObservationIgnored var openNotebook: ((UUID, UUID?, UUID) -> Void)?
    /// The last page that isn't a whiteboard, for leaving a whiteboard by.
    @ObservationIgnored private var lastPage: UUID?

    /// Where the pages were left when this notebook's tab was last on show. The canvas opens there.
    let initialPlace: EditorPlace?
    /// Where the pages are now, for the tab to come back to.
    var place: EditorPlace? { canvas?.place() }

    init(document: NotebookDocument, initialPageID: UUID? = nil, initialPlace: EditorPlace? = nil) {
        self.document = document
        recorder = NotebookRecorder(document: document)
        finder = NotebookFinder(document: document)
        let saved = document.manifest.library.currentPage
        let placed = initialPageID == nil ? initialPlace.flatMap { document.index(of: $0.pageID) } : nil
        self.initialPlace = placed == nil ? nil : initialPlace
        currentPage = max(0, min(initialPageID.flatMap(document.index(of:)) ?? placed ?? saved, document.pages.count - 1))
        // A Mac shows no Draw With choice, so a pointer always draws there.
        drawingInput = Device.isMac
            ? .anyInput
            : UserDefaults.standard.string(forKey: SettingsKey.drawingInput).flatMap(DrawingInput.init(rawValue:)) ?? .initial
        pageFlow = UserDefaults.standard.pageFlow
        finder.startPage = { [weak self] in self?.currentPage ?? 0 }
        finder.onChange = { [weak self] in
            guard let self else { return }
            self.canvas?.showFind(self.finder.matches, current: self.finder.current)
        }
        notePage(currentPage)
        BenchProbes.phase("sessionMade")
    }

    func pageDidChange(_ index: Int) {
        guard index != currentPage else { return }
        currentPage = index
        linkReturn = nil
        document.noteCurrentPage(index)
        notePage(index)
    }

    private func notePage(_ index: Int) {
        guard document.pages.indices.contains(index), !document.pages[index].isBoard else { return }
        lastPage = document.pages[index].id
    }

    /// The page being written on, nil only while the notebook has none.
    var shownPage: NotebookPage? {
        document.pages.indices.contains(currentPage) ? document.pages[currentPage] : nil
    }

    /// Reads a PDF's contents off the main thread, and again only once the notebook's PDF pages have changed.
    func readContents() async {
        let pages = document.pages
        let pdfPages = pages.filter { if case .pdf = $0.background { true } else { false } }.map(\.id)
        guard pdfPages != contentsPages else { return }
        contentsPages = pdfPages
        let assets = document.package.assetsDirectory
        let entries = pdfPages.isEmpty ? [] : await Task.detached(priority: .userInitiated) { PDFOutlineReader.entries(pages: pages, assets: assets) }.value
        if contentsPages == pdfPages { contents = entries }
    }

    /// Where leaving the open whiteboard goes: the page it was opened from, or the nearest page before or after it.
    var pageBehindBoard: Int? {
        guard let board = openBoard.flatMap(document.index(of:)) else { return nil }
        let pages = document.pages
        if let index = lastPage.flatMap(document.index(of:)), !pages[index].isBoard { return index }
        return pages[..<board].lastIndex { !$0.isBoard } ?? pages[board...].firstIndex { !$0.isBoard }
    }

    func leaveBoard() {
        guard let index = pageBehindBoard else { return }
        go(to: index)
    }

    func go(to index: Int, animated: Bool = true) {
        guard document.pages.indices.contains(index) else { return }
        canvas?.scrollToPage(index, animated: animated)
        pageDidChange(index)
    }

    func enter(_ newMode: EditorMode) {
        guard newMode != mode, newMode != .replaying || replay != nil else { return }
        guard newMode != .selecting || !document.isReadOnly else { return }
        guard newMode != .selectingText || document.hasPDFPages else { return }
        if mode == .replaying { stopReplay() }
        if mode == .selecting { canvas?.setSelectingInk(false) }
        if mode == .selectingText { canvas?.setSelectingText(false) }
        if mode == .finding {
            finder.clear()
            canvas?.setFinding(false)
        }
        if newMode != .writing, newMode != .focus { setZoomWindow(false) }
        mode = newMode
        canvas?.setPresenting(newMode == .presenting)
        if newMode == .selecting { canvas?.setSelectingInk(true) }
        if newMode == .finding { canvas?.setFinding(true) }
        if newMode == .selectingText { canvas?.setSelectingText(true) }
        refreshUndoState()
    }

    /// Circle and hold: starts selecting with the ink inside `outline`, given in the page stack's points, already caught.
    func selectInk(inside outline: [CGPoint]) {
        guard mode == .writing || mode == .focus else { return }
        enter(.selecting)
        if mode == .selecting { canvas?.catchInk(inside: outline) }
    }

    // MARK: Zoom window

    func setZoomWindow(_ open: Bool) {
        guard open != isZoomWindowOpen, !open || (!document.isReadOnly && (mode == .writing || mode == .focus)) else { return }
        isZoomWindowOpen = open
        canvas?.setZoomWindow(open)
        AccessibilityNotification.Announcement(open ? String(localized: "Zoom window open. Write in the strip at the bottom.")
                                                    : String(localized: "Zoom window closed")).post()
    }

    /// The canvas closed it itself: its page was deleted, or its close button was pressed.
    func zoomWindowDidClose() {
        guard isZoomWindowOpen else { return }
        isZoomWindowOpen = false
        AccessibilityNotification.Announcement(String(localized: "Zoom window closed")).post()
    }

    // MARK: Replaying a recording

    /// Plays a recording from its start with the page as it was: ink written later in the recording is faint until
    /// the sound reaches it. Reads the pages written on during the recording, or every page for an older recording.
    func beginReplay(_ recording: RecordingEntry, at time: TimeInterval = 0) async -> Bool {
        guard mode != .presenting, mode != .replaying, !recorder.isRecording else { return false }
        let ids = recording.inkedPages?.filter { document.index(of: $0) != nil } ?? document.pages.map(\.id)
        var drawings: [UUID: PKDrawing] = [:]
        for id in ids { drawings[id] = await document.ink(id) }
        guard mode != .presenting, mode != .replaying, await recorder.beginReplay(recording) else { return false }
        guard mode != .presenting, mode != .replaying else {
            recorder.stopPlayback()
            return false
        }
        replay = ReplayTimeline(recording: recording, drawings: drawings)
        replayLines = recorder.transcript(for: recording)?.lines ?? []
        replayPage = nil
        recorder.onPlaybackTime = { [weak self] time in
            guard let self, self.scrubbing == nil else { return }
            self.showReplay(at: time)
        }
        enter(.replaying)
        showReplay(at: 0)
        if time > 0 { recorder.seek(to: time) }
        return true
    }

    /// Shows the ink as it was at `time`, and turns to the page being written on when that changes.
    func showReplay(at time: TimeInterval) {
        guard let replay else { return }
        canvas?.showReplay(replay, at: time)
        guard let page = replay.page(at: time), page != replayPage, let index = document.index(of: page) else { return }
        replayPage = page
        if index != currentPage { go(to: index) }
    }

    /// The position slider moved under a finger. The sound plays on; `seekReplay` takes it there once the slider is let go.
    func scrubReplay(to time: TimeInterval) {
        guard replay != nil else { return }
        scrubbing = time
        showReplay(at: time)
    }

    func seekReplay(to time: TimeInterval) {
        guard replay != nil else { return }
        scrubbing = nil
        recorder.seek(to: time)
    }

    private func stopReplay() {
        recorder.onPlaybackTime = nil
        recorder.stopPlayback()
        scrubbing = nil
        replay = nil
        replayLines = []
        canvas?.showReplay(nil, at: 0)
    }

    /// A page forward or back. While presenting, each page is shown whole.
    func step(_ delta: Int) {
        let index = min(max(currentPage + delta, 0), document.pages.count - 1)
        guard index != currentPage else { return }
        show(index)
    }

    // MARK: Links

    func addLink(to target: UUID) { addLink(PageLink(target: target)) }

    func addLink(_ link: PageLink) {
        let title = LinkTitles(pages: document.pages, notebooks: notebookTitles).title(for: link)
        addItem(.link(link), size: PageLinkArt.size(for: title), actionName: String(localized: "Add Link"))
    }

    /// Opens what a link points at. For a page of this notebook it remembers where it was followed from.
    func follow(_ link: PageLink, from origin: UUID) {
        switch link.destination {
        case .page(let target):
            guard let index = document.index(of: target) else {
                AccessibilityNotification.Announcement(String(localized: "The page this link opened was deleted")).post()
                return
            }
            canvas?.select(nil)
            show(index)
            linkReturn = document.index(of: origin) == index ? nil : origin
        case .web(let url):
            canvas?.select(nil)
            openURL(url)
        case .notebook(let notebook, let page, _):
            canvas?.select(nil)
            openNotebook?(notebook, page, origin)
        }
    }

    func goBack() {
        guard let index = linkReturn.flatMap(document.index(of:)) else { return dismissLinkReturn() }
        show(index)
    }

    func dismissLinkReturn() { linkReturn = nil }

    private func show(_ index: Int) {
        if mode == .presenting {
            canvas?.present(page: index)
        } else {
            go(to: index)
        }
    }

    func setLinkLabel(_ label: String) {
        updateSelectedItem(actionName: String(localized: "Rename Link")) { item in
            guard var link = item.link else { return }
            link.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
            item.content = .link(link)
        }
    }

    /// One undo step for a change to the selected item, or for a whole `run` of them.
    private func updateSelectedItem(actionName: String, run: UUID? = nil, _ change: (inout PageItem) -> Void) {
        guard let selection else { return }
        document.updateItems(onPage: selection.pageID, actionName: actionName, run: run) { items in
            guard let index = items.firstIndex(where: { $0.id == selection.itemID }) else { return }
            change(&items[index])
        }
    }

    // MARK: Study tape

    func addTape(style: TapeStyle? = nil, bandWidth: Double? = nil) {
        let color: TapeColor
        if let style {
            color = TapeColor.from(style: style)
            UserDefaults.standard.set(color.rawValue, forKey: SettingsKey.tapeColor)
        } else {
            color = UserDefaults.standard.string(forKey: SettingsKey.tapeColor).flatMap(TapeColor.init(rawValue:)) ?? .mustard
        }
        let height = CGFloat(min(max(bandWidth ?? InkBridgePreferencesStore.shared.tapeWidth, 18.0), 72.0))
        addItem(.tape(color), size: CGSize(width: TapeArt.defaultSize.width, height: height), actionName: String(localized: "Add Study Tape"))
    }

    func applyTapeStyle(_ style: TapeStyle, bandWidth: Double) {
        let color = TapeColor.from(style: style)
        UserDefaults.standard.set(color.rawValue, forKey: SettingsKey.tapeColor)
        let height = CGFloat(min(max(bandWidth, 18.0), 72.0))
        guard selection != nil else { return }
        updateSelectedItem(actionName: "胶带样式") { item in
            if item.tape != nil {
                item.content = .tape(color)
                item.size.height = height
            }
        }
    }

    func toggleTape(_ id: UUID) {
        if liftedTapes.remove(id) == nil { liftedTapes.insert(id) }
        canvas?.tapesDidChange()
        AccessibilityNotification.Announcement(liftedTapes.contains(id) ? String(localized: "Tape lifted") : String(localized: "Tape put back")).post()
    }

    func coverAllTapes() {
        guard !liftedTapes.isEmpty else { return }
        liftedTapes = []
        canvas?.tapesDidChange()
    }

    func setTapeColor(_ color: TapeColor) {
        guard selection != nil else { return }
        UserDefaults.standard.set(color.rawValue, forKey: SettingsKey.tapeColor)
        updateSelectedItem(actionName: String(localized: "Tape Colour")) { item in
            if item.tape != nil { item.content = .tape(color) }
        }
    }

    // MARK: 可揭开纸质便签（Sticky Note，供纸张/PDF 工具栏与 Skydive 协同调用）

    /// 在当前纸张/PDF 页面视口居中位置贴出一张可揭开便签并返回其 `UUID`。
    @discardableResult
    func addStickyNote(style: StickyNotePaperStyle? = nil, title: String? = nil) -> UUID? {
        guard !document.isReadOnly, let page = shownPage else { return nil }
        let resolvedStyle = style ?? InkBridgePreferencesStore.shared.stickyNoteStyle
        let sz = StickyNoteAnnotation.defaultSize
        let width = min(sz.width, max(StickyNoteAnnotation.minSize.width, page.sheetSize.width * 0.65))
        let height = min(sz.height, max(StickyNoteAnnotation.minSize.height, page.sheetSize.height * 0.45))
        var centre = canvas?.visibleCenter(ofPage: currentPage) ?? CGPoint(x: page.size.width * 0.5, y: page.size.height * 0.5)
        let taken = page.stickyNotes.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
        while taken.contains(where: { abs($0.x - centre.x) < 16 && abs($0.y - centre.y) < 16 }),
              centre.y + height * 0.5 + 24 < page.size.height {
            centre = CGPoint(x: min(centre.x + 22, page.size.width - width * 0.5 - 12), y: centre.y + 22)
        }
        let x = min(max(12, centre.x - width * 0.5), max(12, page.size.width - width - 12))
        let y = min(max(12, centre.y - height * 0.5), max(12, page.size.height - height - 12))
        let note = StickyNoteAnnotation(
            rect: CGRect(x: x, y: y, width: width, height: height),
            style: resolvedStyle,
            title: title,
            author: .user
        )
        document.updateStickyNotes(onPage: page.id, actionName: "贴上便签") { notes in
            notes.append(note)
        }
        return note.id
    }

    /// 在当前视口坐标矩形创建便签并返回其 `UUID`（与 HTML 端 `HTMLCoursewareWorkspaceController.createStickyNote` 对称）。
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
        (canvas as? PageStackController)?.createStickyNote(
            inViewportRect: viewportRect,
            title: title,
            style: style,
            typedText: typedText,
            author: author,
            initialLocalStrokes: initialLocalStrokes,
            autoExpandHeight: autoExpandHeight
        )
    }

    /// 向指定便签追加原生 `[PKStroke]`（支持 `.localBody` 或 `.viewport` 坐标自动转换及自动增高）。
    @discardableResult
    func appendStrokesToStickyNote(
        _ strokes: [PKStroke],
        stickyNoteID: UUID? = nil,
        coordinateSpace: StickyNoteStrokeCoordinateSpace = .localBody,
        autoExpandHeight: Bool = true,
        actionName: String = "AI 便签书写"
    ) -> Bool {
        (canvas as? PageStackController)?.appendStrokesToStickyNote(
            strokes,
            stickyNoteID: stickyNoteID,
            coordinateSpace: coordinateSpace,
            autoExpandHeight: autoExpandHeight,
            actionName: actionName
        ) ?? false
    }

    @discardableResult
    func setStickyNotePeeled(_ peeled: Bool, id stickyNoteID: UUID? = nil) -> Bool? {
        (canvas as? PageStackController)?.setStickyNotePeeled(peeled, id: stickyNoteID)
    }

    @discardableResult
    func toggleStickyNotePeeled(id stickyNoteID: UUID? = nil) -> Bool? {
        (canvas as? PageStackController)?.toggleStickyNotePeeled(id: stickyNoteID)
    }

    func setAllStickyNotesPeeled(_ peeled: Bool) {
        (canvas as? PageStackController)?.setAllStickyNotesPeeled(peeled)
    }

    func visibleStickyNotesInViewport() -> [StickyNoteViewportSummary] {
        (canvas as? PageStackController)?.visibleStickyNotesInViewport() ?? []
    }

    func stickyNote(id stickyNoteID: UUID? = nil) -> StickyNoteAnnotation? {
        (canvas as? PageStackController)?.stickyNote(id: stickyNoteID)
    }

    /// 删除当前页指定（或最新）可揭开便签并返回被删便签 `UUID`（支持单步撤销；在 Wave A 即直接经 `document.updateStickyNotes` 生效！）。
    @discardableResult
    func deleteStickyNote(id stickyNoteID: UUID? = nil) -> UUID? {
        guard !document.isReadOnly else { return nil }
        if let delegated = canvas?.deleteStickyNote(id: stickyNoteID) {
            refreshUndoState()
            return delegated
        }
        // 直接文档级安全删除（即使 PageStack 尚未在 Wave B 覆写也可 100% 生效并自动同步 UI 与撤销栈！）
        if let targetID = stickyNoteID {
            for page in document.pages where page.stickyNotes.contains(where: { $0.id == targetID }) {
                document.updateStickyNotes(onPage: page.id, actionName: "删除便签") { notes in
                    notes.removeAll { $0.id == targetID }
                }
                refreshUndoState()
                return targetID
            }
            return nil
        }
        guard let page = shownPage, let last = page.stickyNotes.last else { return nil }
        document.updateStickyNotes(onPage: page.id, actionName: "删除便签") { notes in
            notes.removeAll { $0.id == last.id }
        }
        refreshUndoState()
        return last.id
    }

    /// 清空当前页全部可揭开便签并返回删除数量（一步可撤销）。
    @discardableResult
    func deleteAllStickyNotes() -> Int {
        guard !document.isReadOnly, let page = shownPage else { return 0 }
        let count = page.stickyNotes.count
        guard count > 0 else { return 0 }
        document.updateStickyNotes(onPage: page.id, actionName: "清空便签") { notes in
            notes.removeAll()
        }
        refreshUndoState()
        return count
    }

    /// 移动或调整便签在视口中的位置/尺寸（支持单步撤销）。
    @discardableResult
    func moveStickyNote(id stickyNoteID: UUID? = nil, toViewportRect viewportRect: CGRect) -> Bool {
        guard !document.isReadOnly else { return false }
        if canvas?.moveStickyNote(id: stickyNoteID, toViewportRect: viewportRect) == true {
            refreshUndoState()
            return true
        }
        guard let page = shownPage,
              let target = stickyNoteID.flatMap({ id in page.stickyNotes.first(where: { $0.id == id }) }) ?? page.stickyNotes.last,
              let stack = canvas as? PageStackController,
              let pageIndex = document.index(of: page.id),
              let pageRect = stack.convertViewportRectToPage(viewportRect, pageIndex: pageIndex) else {
            return false
        }
        let clampedW = min(max(pageRect.width, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth)
        let clampedH = min(max(pageRect.height, StickyNoteAnnotation.minSize.height), StickyNoteAnnotation.maxHeight)
        let x = min(max(8, pageRect.minX), max(8, page.size.width - clampedW - 8))
        let y = min(max(8, pageRect.minY), max(8, page.size.height - clampedH - 8))
        var updated = target
        updated.rect = CGRect(x: x, y: y, width: clampedW, height: clampedH)
        document.updateStickyNotes(onPage: page.id, actionName: "移动便签") { notes in
            if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
                notes[idx] = updated
            }
        }
        refreshUndoState()
        return true
    }

    /// 修改便签标题或纸面样式（支持单步撤销）。
    @discardableResult
    func updateStickyNoteMetadata(id stickyNoteID: UUID? = nil, title: String?, style: StickyNotePaperStyle?) -> Bool {
        guard !document.isReadOnly else { return false }
        if canvas?.updateStickyNoteMetadata(id: stickyNoteID, title: title, style: style) == true {
            refreshUndoState()
            return true
        }
        guard let page = shownPage,
              let target = stickyNoteID.flatMap({ id in page.stickyNotes.first(where: { $0.id == id }) }) ?? page.stickyNotes.last else {
            return false
        }
        var updated = target
        if let title, !title.isEmpty { updated.title = title }
        if let style { updated.style = style }
        document.updateStickyNotes(onPage: page.id, actionName: "更新便签") { notes in
            if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
                notes[idx] = updated
            }
        }
        refreshUndoState()
        return true
    }

    /// 安全删除指定页（默认当前页，严防删空最后一页，支持一步撤销）。
    @discardableResult
    func deletePageForLiveVoice(pageNumber: Int? = nil) -> (ok: Bool, detail: String) {
        guard !document.isReadOnly else { return (false, "当前文档为只读，无法删除页面") }
        guard document.pages.count > 1 else { return (false, "仅剩 1 页，无法删除最后一页") }
        let idx: Int
        if let pageNumber {
            guard pageNumber >= 1 && pageNumber <= document.pages.count else {
                return (false, "页码第 \(pageNumber) 页超出范围（共 \(document.pages.count) 页）")
            }
            idx = pageNumber - 1
        } else {
            idx = min(max(currentPage, 0), document.pages.count - 1)
        }
        let pageID = document.pages[idx].id
        document.removePages([pageID], actionName: "AI 删除页面")
        let nextIdx = min(idx, max(0, document.pages.count - 1))
        go(to: nextIdx, animated: false)
        refreshUndoState()
        return (true, "已删除第 \(idx + 1) 页（剩余 \(document.pages.count) 页）")
    }

    // MARK: Today's events

    /// Prints the day's events on the current page as a text box, which can then be moved, restyled or deleted.
    func addAgenda(_ events: [AgendaEvent], on day: Date = .now) {
        guard !document.isReadOnly, let page = shownPage else { return }
        var box = TextBox(string: Agenda.text(for: events, heading: page.day == nil ? day.formatted(.dayName) : nil))
        box.fontSize = 13
        let width = min(max(box.naturalWidth(limit: page.sheetSize.width * 0.6), 150), page.sheetSize.width * 0.6)
        addItem(.text(box), size: CGSize(width: width, height: box.height(width: width)), actionName: String(localized: "Add Today's Events"))
    }

    // MARK: Text boxes

    static let addTextAction = String(localized: "Add Text Box")

    /// Places an empty text box and starts typing in it.
    func addText() {
        guard !document.isReadOnly, let page = shownPage else { return }
        let box = TextBox(string: "")
        let width = min(280, (page.sheetSize.width * 0.6).rounded())
        addItem(.text(box), size: CGSize(width: width, height: box.height(width: width)), actionName: Self.addTextAction)
        canvas?.editText()
    }

    /// With a `run`, every change made under it is one undo step: a new `UUID` for each slide of a knob.
    func updateText(run: UUID? = nil, _ change: (inout TextBox) -> Void) {
        updateSelectedItem(actionName: String(localized: "Text Style"), run: run) { item in
            guard var box = item.text else { return }
            let before = box
            change(&box)
            guard box != before else { return }
            item.content = .text(box)
            item = item.fittedToText()
            item.raw["agenda"] = nil
        }
    }

    /// The type a whole point or more larger or smaller. Steps within a second of one another are one undo step.
    func stepTextSize(by points: Int) {
        let now = ContinuousClock.now
        if sizeSteps.map({ now - $0.last > .seconds(1) }) ?? true { sizeSteps = (UUID(), now) }
        sizeSteps?.last = now
        updateText(run: sizeSteps?.run) { $0.fontSize = TextBox.size($0.fontSize, steppedBy: points) }
    }

    var selectedItem: PageItem? {
        guard let selection, let page = document.pages.first(where: { $0.id == selection.pageID }) else { return nil }
        return page.items.first { $0.id == selection.itemID }
    }

    // MARK: Pictures and stickers

    /// Places a new item and selects it: where it was dropped, or in the middle of what's showing of the current page.
    func addItem(_ content: PageItem.Content, size: CGSize, onPage index: Int? = nil, at point: CGPoint? = nil,
                 actionName: String = String(localized: "Add to Page"), source: String? = nil) {
        let index = index ?? currentPage
        guard !document.isReadOnly, document.pages.indices.contains(index) else { return }
        let page = document.pages[index]
        // A whiteboard is opened first, so the new thing lands in the part of it that is looked at.
        if page.isBoard { go(to: index, animated: false) }
        var centre = point ?? canvas?.visibleCenter(ofPage: index) ?? CGPoint(x: page.size.width / 2, y: page.size.height / 2)
        // Never exactly on top of the last one placed.
        let taken = page.items.map(\.center)
        while taken.contains(where: { abs($0.x - centre.x) < 6 && abs($0.y - centre.y) < 6 }), centre.y + 28 < page.size.height {
            centre = CGPoint(x: min(centre.x + 28, page.size.width), y: centre.y + 28)
        }
        var item = PageItem(content: content, center: centre, size: size)
        item.source = source
        document.updateItems(onPage: page.id, actionName: actionName) { $0.append(item) }
        canvas?.select(ItemSelection(pageID: page.id, itemID: item.id))
    }

    /// Stores a picture in the notebook and places it on a page, sized to sit comfortably on it.
    func addPicture(_ data: Data) async throws {
        guard let image = UIImage(data: data) else { throw ImportError.unreadable }
        try await addPicture(image)
    }

    func addPicture(_ image: UIImage, onPage index: Int? = nil, at point: CGPoint? = nil) async throws {
        let picture = try await Task.detached(priority: .userInitiated) { try PhotoImport.picture(image) }.value
        let file = try await document.package.writeAsset(picture.data, ext: picture.ext)
        let index = index ?? currentPage
        guard document.pages.indices.contains(index) else { return }
        let page = document.pages[index].sheetSize
        let fit = min(page.width * 0.55 / picture.size.width, page.height * 0.4 / picture.size.height)
        addItem(.image(file: file), size: CGSize(width: (picture.size.width * fit).rounded(), height: (picture.size.height * fit).rounded()),
                onPage: index, at: point)
    }

    /// Stores each picture in the notebook and makes it a page of its own at `position`, as one undo step.
    func addPicturePages(_ images: [UIImage], at position: Int) async throws {
        var pages: [NotebookPage] = []
        for image in images {
            let picture = try await Task.detached(priority: .userInitiated) { try PhotoImport.picture(image, longSide: 2400) }.value
            let file = try await document.package.writeAsset(picture.data, ext: picture.ext)
            pages.append(DocumentScan.page(file: file, pictureSize: picture.size))
        }
        guard !pages.isEmpty, !document.isReadOnly else { return }
        insert(pages, at: position, actionName: String(localized: "Paste Picture"))
    }

    /// Places one of the user's own stickers. The notebook keeps its own copy, and one copy serves every placement.
    func addSticker(_ sticker: CustomSticker) async throws {
        guard document.pages.indices.contains(currentPage) else { return }
        let placed = document.pages.lazy.filter(\.hasItems).flatMap(\.items).first { $0.source == sticker.id && $0.assetFile != nil }
        var file = placed?.assetFile, shape = placed?.cropped(to: nil).size
        if let name = file, !FileManager.default.fileExists(atPath: document.package.assetURL(name).path(percentEncoded: false)) { file = nil }
        if file == nil {
            let url = sticker.url
            let picture = try await Task.detached(priority: .userInitiated) {
                guard let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) else { throw ImportError.unreadable }
                return try PhotoImport.picture(image)
            }.value
            file = try await document.package.writeAsset(picture.data, ext: picture.ext)
            shape = picture.size
        }
        guard let file, let shape, let page = shownPage?.sheetSize else { return }
        let fit = min(150, page.width * 0.4) / max(shape.width, shape.height, 1)
        addItem(.image(file: file), size: CGSize(width: (shape.width * fit).rounded(), height: (shape.height * fit).rounded()), source: sticker.id)
    }

    // MARK: Photos from the camera

    @ObservationIgnored private var photoRun: (id: UUID, pageID: UUID, run: PhotoRun)?
    @ObservationIgnored private var photoQueue: Task<Void, Never>?

    /// Lays out what the camera takes from here on, sized to what is showing of the current page.
    func beginPhotos() {
        guard !document.isReadOnly, document.pages.indices.contains(currentPage) else { return }
        let page = document.pages[currentPage]
        let visible = canvas?.visibleRect(ofPage: currentPage) ?? CGRect(origin: .zero, size: page.sheetSize)
        let bounds = page.isBoard
            ? CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: page.size.height - visible.minY)
            : CGRect(origin: .zero, size: page.size)
        photoRun = (UUID(), page.id, PhotoRun(visible: visible, bounds: bounds.insetBy(dx: PhotoRun.margin, dy: PhotoRun.margin)))
    }

    /// Stores a photo and places it after the one before, in the order they were taken.
    func addPhoto(_ data: Data) async throws {
        let previous = photoQueue
        let placing = Task { @MainActor in
            await previous?.value
            try await placePhoto(data)
        }
        photoQueue = Task { _ = try? await placing.value }
        try await placing.value
    }

    /// Once the last photo is placed, shows the page it went on.
    func endPhotos() {
        guard let id = photoRun?.id else { return }
        let queue = photoQueue
        Task { @MainActor in
            await queue?.value
            guard let run = photoRun, run.id == id else { return }
            photoRun = nil
            if let index = document.pages.firstIndex(where: { $0.id == run.pageID }), index != currentPage { go(to: index) }
        }
    }

    private func placePhoto(_ data: Data) async throws {
        guard photoRun != nil else { return }
        let picture = try await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { throw ImportError.unreadable }
            return try PhotoImport.picture(image, longSide: 2400)
        }.value
        let file = try await document.package.writeAsset(picture.data, ext: picture.ext)
        guard var current = photoRun, var index = document.pages.firstIndex(where: { $0.id == current.pageID }) else { return }
        let size = current.run.size(for: picture.size)
        var frame = current.run.place(size)
        if frame == nil {
            document.insertPages([document.newPage(after: index)], at: index + 1)
            index += 1
            current.run.turnPage(to: CGRect(origin: .zero, size: document.pages[index].size).insetBy(dx: PhotoRun.margin, dy: PhotoRun.margin))
            frame = current.run.place(size)
        }
        current.pageID = document.pages[index].id
        photoRun = current
        guard let frame else { return }
        addItem(.image(file: file), size: size, onPage: index, at: CGPoint(x: frame.midX, y: frame.midY), actionName: String(localized: "Take Photo"))
    }

    func deleteSelection() {
        guard let selection else { return }
        canvas?.select(nil)
        document.updateItems(onPage: selection.pageID, actionName: String(localized: "Delete")) { $0.removeAll { $0.id == selection.itemID } }
    }

    func duplicateSelection() {
        guard let selection, let page = document.pages.first(where: { $0.id == selection.pageID }),
              var copy = page.items.first(where: { $0.id == selection.itemID }) else { return }
        copy.id = UUID()
        copy.raw["agenda"] = nil
        copy.center = CGPoint(x: min(copy.center.x + 24, page.size.width), y: min(copy.center.y + 24, page.size.height))
        document.updateItems(onPage: selection.pageID, actionName: String(localized: "Duplicate")) { $0.append(copy) }
        canvas?.select(ItemSelection(pageID: selection.pageID, itemID: copy.id))
    }

    /// One step forward or back in the page's stack of pictures and stickers.
    func moveSelection(forward: Bool) {
        guard let selection else { return }
        document.updateItems(onPage: selection.pageID, actionName: forward ? "上移一层" : "下移一层") { items in
            guard let index = items.firstIndex(where: { $0.id == selection.itemID }) else { return }
            let target = index + (forward ? 1 : -1)
            if items.indices.contains(target) { items.swapAt(index, target) }
        }
    }

    /// 置于底层 / 置于顶层（在非覆盖墨迹的贴图/图片层中一步到位）。
    func moveSelectionToEdge(front: Bool) {
        guard let selection else { return }
        document.updateItems(onPage: selection.pageID, actionName: front ? "置于顶层" : "置于底层") { items in
            guard let index = items.firstIndex(where: { $0.id == selection.itemID }) else { return }
            let item = items.remove(at: index)
            if front {
                if let firstOverInk = items.firstIndex(where: \.isOverInk), !item.isOverInk {
                    items.insert(item, at: firstOverInk)
                } else {
                    items.append(item)
                }
            } else {
                items.insert(item, at: 0)
            }
        }
    }

    /// 切换选中图片/条目的锁定状态（锁定后禁止拖动、缩放和旋转）。
    func toggleSelectionLock() {
        guard let current = selectedItem else { return }
        let nextLocked = !current.isLocked
        updateSelectedItem(actionName: nextLocked ? "锁定图片" : "解锁图片") { item in
            item.isLocked = nextLocked
        }
    }

    /// 拷贝选中图片（含裁剪与翻转结果）或文本到系统剪贴板。
    func copySelectionToPasteboard() {
        guard let item = selectedItem else { return }
        if let file = item.assetFile {
            let assets = document.package.assetsDirectory
            if let cg = PageItemRenderer.image(file, assets: assets, crop: item.crop, cached: false) {
                UIPasteboard.general.image = UIImage(cgImage: cg)
            }
        } else if let box = item.text {
            UIPasteboard.general.string = box.string
        }
    }

    /// 剪切选中条目（拷贝到系统剪贴板并从页面移除，一步可撤销）。
    func cutSelectionToPasteboard() {
        guard selectedItem != nil else { return }
        copySelectionToPasteboard()
        deleteSelection()
    }

    /// 适合页面：0 边距按真实（含裁剪后）宽高比等比放大居中填满整页宽或高，同时联动变换图片上方手写笔迹（同一 Undo 步骤）。
    func fitSelectedImageToPage() {
        guard selectedItem?.assetFile != nil, selectedItem?.isLocked != true else { return }
        if canvas?.fitSelectedImageToPageWithBoundInk() == true {
            refreshUndoState()
            return
        }
        guard let selection, let page = document.pages.first(where: { $0.id == selection.pageID }),
              let item = page.items.first(where: { $0.id == selection.itemID }) else { return }
        let aspect: CGFloat = {
            if let file = item.assetFile,
               let src = PageItemRenderer.image(file, assets: document.package.assetsDirectory, crop: item.crop, cached: true),
               src.height > 0 {
                return CGFloat(src.width) / CGFloat(src.height)
            }
            return item.size.width / max(item.size.height, 1)
        }()
        let maxW = max(60, page.size.width)
        let maxH = max(60, page.size.height)
        let newSize: CGSize
        if maxW / maxH > aspect {
            newSize = CGSize(width: maxH * aspect, height: maxH)
        } else {
            newSize = CGSize(width: maxW, height: maxW / max(aspect, 0.01))
        }
        updateSelectedItem(actionName: "适合页面") { target in
            target.size = newSize
            target.center = CGPoint(x: page.size.width * 0.5, y: page.size.height * 0.5)
            target.rotation = 0
        }
    }

    /// 水平翻转 / 垂直翻转选中图片（真实生成翻转后位图资产，确保实时视图与 PDF 导出完全一致）。
    func flipSelectedImage(horizontal: Bool) {
        guard let selection, let item = selectedItem, let file = item.assetFile, !item.isLocked else { return }
        let assets = document.package.assetsDirectory
        document.perform { [self] in
            let flipped = await Task.detached(priority: .userInitiated) { () -> (data: Data, ext: String)? in
                guard let src = PageItemRenderer.image(file, assets: assets, crop: nil, cached: false) else { return nil }
                let size = CGSize(width: src.width, height: src.height)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1.0
                format.opaque = false
                let rendered = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                    let cg = ctx.cgContext
                    cg.translateBy(x: horizontal ? size.width : 0, y: horizontal ? 0 : size.height)
                    cg.scaleBy(x: horizontal ? -1 : 1, y: horizontal ? 1 : -1)
                    UIImage(cgImage: src).draw(in: CGRect(origin: .zero, size: size))
                }
                guard let pic = try? PhotoImport.picture(rendered, longSide: 2400) else { return nil }
                return (pic.data, pic.ext)
            }.value
            guard let flipped else { return }
            guard let newFile = try? await document.package.writeAsset(flipped.data, ext: flipped.ext) else { return }
            document.updateItems(onPage: selection.pageID, actionName: horizontal ? "水平翻转" : "垂直翻转") { items in
                guard let idx = items.firstIndex(where: { $0.id == selection.itemID }) else { return }
                items[idx].content = .image(file: newFile)
                if horizontal {
                    items[idx].isFlippedHorizontally.toggle()
                    if let c = items[idx].crop {
                        items[idx].crop = CGRect(x: max(0, 1 - c.maxX), y: c.minY, width: c.width, height: c.height)
                    }
                } else {
                    items[idx].isFlippedVertically.toggle()
                    if let c = items[idx].crop {
                        items[idx].crop = CGRect(x: c.minX, y: max(0, 1 - c.maxY), width: c.width, height: c.height)
                    }
                }
            }
            refreshUndoState()
        }
    }

    /// 转换为墨印（图片转可擦除矢量笔迹）：将深色文字/线稿像素矢量化为该页坐标空间下的真实 `[PKStroke]`，
    /// 写入目标页 `PKDrawing` 并移除原位图条目，整体纳入单次 Undo，支持局部橡皮擦与整笔橡皮擦完整擦除。
    func convertSelectedImageToInkStamp() {
        guard let selection, let item = selectedItem, let file = item.assetFile, !item.isLocked else { return }
        let assets = document.package.assetsDirectory
        let capturedItem = item
        document.perform { [self] in
            let vectorStrokes = await Task.detached(priority: .userInitiated) { () -> [PKStroke] in
                guard let src = PageItemRenderer.image(file, assets: assets, crop: capturedItem.crop, cached: false) else {
                    return []
                }
                return Self.vectorizeImageToPKStrokes(cgImage: src, in: capturedItem)
            }.value
            guard !vectorStrokes.isEmpty else { return }

            let currentInk = await document.ink(selection.pageID)
            guard document.pages.first(where: { $0.id == selection.pageID })?.items.contains(where: { $0.id == selection.itemID }) == true else {
                return
            }
            let mergedDrawing = PKDrawing(strokes: currentInk.strokes + vectorStrokes)

            document.undoManager.beginUndoGrouping()
            guard document.updateInk([selection.pageID: mergedDrawing], actionName: "转换为墨印") else {
                document.undoManager.endUndoGrouping()
                return
            }
            document.updateItems(onPage: selection.pageID, actionName: "转换为墨印") { items in
                items.removeAll { $0.id == selection.itemID }
            }
            document.undoManager.endUndoGrouping()

            self.selection = nil
            self.selectionViewportRect = nil
            refreshUndoState()
        }
    }

    /// 将位图中的深色文字/线稿矢量化为页面坐标系下的真实 `PKStroke` 数组，保证橡皮擦可逐段/逐笔擦除。
    nonisolated static func vectorizeImageToPKStrokes(cgImage src: CGImage, in item: PageItem) -> [PKStroke] {
        let itemW = max(item.size.width, 1)
        let itemH = max(item.size.height, 1)
        let longItemSide = max(itemW, itemH)
        let targetLongGrid = min(max(Int((longItemSide * 1.35).rounded()), 96), 340)
        let aspect = itemW / itemH
        let gridW: Int
        let gridH: Int
        if aspect >= 1 {
            gridW = targetLongGrid
            gridH = max(24, Int((CGFloat(targetLongGrid) / aspect).rounded()))
        } else {
            gridH = targetLongGrid
            gridW = max(24, Int((CGFloat(targetLongGrid) * aspect).rounded()))
        }

        let bytesPerRow = gridW * 4
        var pixels = [UInt8](repeating: 0, count: gridH * bytesPerRow)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &pixels,
                width: gridW,
                height: gridH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return [] }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))

        // 自适应估计背景亮度（85 分位），兼容纯白底、米黄底与轻微偏灰拍照底图
        var lumaHist = [Int](repeating: 0, count: 256)
        var opaqueCount = 0
        for off in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[off + 3]
            guard a > 24 else { continue }
            let invA = 255.0 / Float(a)
            let r = min(255.0, Float(pixels[off]) * invA)
            let g = min(255.0, Float(pixels[off + 1]) * invA)
            let b = min(255.0, Float(pixels[off + 2]) * invA)
            let l = Int(min(255, max(0, (0.299 * r + 0.587 * g + 0.114 * b).rounded())))
            lumaHist[l] += 1
            opaqueCount += 1
        }
        guard opaqueCount > 0 else { return [] }
        let target85 = Int(Float(opaqueCount) * 0.85)
        var acc = 0
        var bgLuma: Float = 245
        for bin in 0..<256 {
            acc += lumaHist[bin]
            if acc >= target85 {
                bgLuma = Float(bin)
                break
            }
        }
        let darkThreshold = min(215.0, max(90.0, bgLuma - 34.0))

        let cellW = itemW / CGFloat(gridW)
        let cellH = itemH / CGFloat(gridH)
        let cosR = cos(item.rotation)
        let sinR = sin(item.rotation)

        func pagePoint(gx: CGFloat, gy: CGFloat) -> CGPoint {
            let lx = (gx / CGFloat(gridW) - 0.5) * itemW
            let ly = (gy / CGFloat(gridH) - 0.5) * itemH
            return CGPoint(
                x: item.center.x + lx * cosR - ly * sinR,
                y: item.center.y + lx * sinR + ly * cosR
            )
        }

        // 构建每行深色像素掩码与均值颜色
        var mask = [Bool](repeating: false, count: gridW * gridH)
        for y in 0..<gridH {
            let rowOff = y * bytesPerRow
            for x in 0..<gridW {
                let off = rowOff + x * 4
                let a = pixels[off + 3]
                guard a > 28 else { continue }
                let invA = 255.0 / Float(a)
                let r = min(255.0, Float(pixels[off]) * invA)
                let g = min(255.0, Float(pixels[off + 1]) * invA)
                let b = min(255.0, Float(pixels[off + 2]) * invA)
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                if luma < darkThreshold {
                    mask[y * gridW + x] = true
                }
            }
        }

        func sampleColor(x0: Int, x1: Int, y: Int) -> UIColor {
            var sr: CGFloat = 0, sg: CGFloat = 0, sb: CGFloat = 0, n: CGFloat = 0
            let rowOff = y * bytesPerRow
            for x in x0...x1 {
                let off = rowOff + x * 4
                let a = CGFloat(pixels[off + 3])
                guard a > 28 else { continue }
                let invA = 1.0 / a
                sr += min(1, CGFloat(pixels[off]) * invA)
                sg += min(1, CGFloat(pixels[off + 1]) * invA)
                sb += min(1, CGFloat(pixels[off + 2]) * invA)
                n += 1
            }
            guard n > 0 else { return UIColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1) }
            // 适度加深以获得清晰墨印观感
            return UIColor(red: sr / n * 0.85, green: sg / n * 0.85, blue: sb / n * 0.85, alpha: 1)
        }

        // 将连续细竖/斜笔段优先串连成竖向折线，宽横笔段输出为光滑横向笔段，兼顾高还原度与橡皮擦手感
        struct ActiveChain {
            var points: [(gx: CGFloat, gy: CGFloat)]
            var lastX: CGFloat
            var lastY: Int
            var widthCells: CGFloat
            var color: UIColor
        }

        var activeChains: [ActiveChain] = []
        var finishedChains: [ActiveChain] = []
        var horizontalRuns: [(y: Int, x0: Int, x1: Int, color: UIColor)] = []

        for y in 0..<gridH {
            var x = 0
            var rowThinRuns: [(midX: CGFloat, width: CGFloat, color: UIColor)] = []
            while x < gridW {
                if !mask[y * gridW + x] {
                    x += 1
                    continue
                }
                let startX = x
                while x + 1 < gridW && mask[y * gridW + x + 1] { x += 1 }
                let endX = x
                let runLen = endX - startX + 1
                let col = sampleColor(x0: startX, x1: endX, y: y)
                if runLen <= 4 {
                    rowThinRuns.append((CGFloat(startX + endX) * 0.5 + 0.5, CGFloat(runLen), col))
                } else {
                    horizontalRuns.append((y, startX, endX, col))
                }
                x += 1
            }

            var usedChain = Set<Int>()
            for run in rowThinRuns {
                var bestIdx: Int?
                var bestDist: CGFloat = 2.6
                for idx in activeChains.indices where !usedChain.contains(idx) {
                    if activeChains[idx].lastY == y - 1 {
                        let dx = abs(activeChains[idx].lastX - run.midX)
                        if dx <= bestDist {
                            bestDist = dx
                            bestIdx = idx
                        }
                    }
                }
                if let idx = bestIdx {
                    usedChain.insert(idx)
                    activeChains[idx].points.append((run.midX, CGFloat(y) + 0.5))
                    activeChains[idx].lastX = run.midX
                    activeChains[idx].lastY = y
                    activeChains[idx].widthCells = (activeChains[idx].widthCells + run.width) * 0.5
                } else {
                    activeChains.append(
                        ActiveChain(
                            points: [(run.midX, CGFloat(y) + 0.5)],
                            lastX: run.midX,
                            lastY: y,
                            widthCells: run.width,
                            color: run.color
                        )
                    )
                }
            }

            var stillActive: [ActiveChain] = []
            for chain in activeChains {
                if chain.lastY == y {
                    stillActive.append(chain)
                } else {
                    finishedChains.append(chain)
                }
            }
            activeChains = stillActive
        }
        finishedChains.append(contentsOf: activeChains)

        // 若笔段极多（如满幅深色照片），自动隔行采样以保证 PencilKit 渲染与保存流畅
        let maxStrokeBudget = 2800
        let totalCandidates = finishedChains.count + horizontalRuns.count
        let runStride = totalCandidates > maxStrokeBudget ? max(2, Int(ceil(Double(horizontalRuns.count) / Double(max(600, maxStrokeBudget - min(finishedChains.count, 1600)))))) : 1

        let creationDate = Date()
        var strokes: [PKStroke] = []
        strokes.reserveCapacity(min(totalCandidates, maxStrokeBudget))

        func makeStroke(pts: [CGPoint], width: CGFloat, color: UIColor) -> PKStroke? {
            guard !pts.isEmpty else { return nil }
            let w = min(max(width, 1.15), 14.0)
            let size = CGSize(width: w, height: w)
            var strokePts: [PKStrokePoint] = []
            if pts.count == 1 {
                let p = pts[0]
                strokePts = [
                    PKStrokePoint(location: p, timeOffset: 0, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
                    PKStrokePoint(location: CGPoint(x: p.x + 0.35, y: p.y + 0.35), timeOffset: 0.01, size: size, opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                ]
            } else {
                strokePts.reserveCapacity(pts.count)
                for (i, p) in pts.enumerated() {
                    strokePts.append(
                        PKStrokePoint(
                            location: p,
                            timeOffset: TimeInterval(i) * 0.004,
                            size: size,
                            opacity: 1,
                            force: 1,
                            azimuth: 0,
                            altitude: .pi / 2
                        )
                    )
                }
            }
            return PKStroke(
                ink: PKInk(.monoline, color: color),
                path: PKStrokePath(controlPoints: strokePts, creationDate: creationDate)
            )
        }

        for chain in finishedChains {
            if strokes.count >= maxStrokeBudget { break }
            let pts = chain.points.map { pagePoint(gx: $0.gx, gy: $0.gy) }
            let strokeWidth = max(cellW * chain.widthCells * 1.12, cellH * 1.12)
            if let s = makeStroke(pts: pts, width: strokeWidth, color: chain.color) {
                strokes.append(s)
            }
        }

        for (idx, run) in horizontalRuns.enumerated() {
            if idx % runStride != 0 { continue }
            if strokes.count >= maxStrokeBudget { break }
            let yCoord = CGFloat(run.y) + 0.5
            let startPt = pagePoint(gx: CGFloat(run.x0) + 0.5, gy: yCoord)
            let endPt = pagePoint(gx: CGFloat(run.x1) + 0.5, gy: yCoord)
            let dist = hypot(endPt.x - startPt.x, endPt.y - startPt.y)
            let segCount = max(1, Int((dist / 5.0).rounded(.up)))
            var pts: [CGPoint] = []
            pts.reserveCapacity(segCount + 1)
            for k in 0...segCount {
                let t = CGFloat(k) / CGFloat(segCount)
                pts.append(CGPoint(x: startPt.x + (endPt.x - startPt.x) * t, y: startPt.y + (endPt.y - startPt.y) * t))
            }
            let strokeWidth = cellH * CGFloat(runStride) * 1.24
            if let s = makeStroke(pts: pts, width: strokeWidth, color: run.color) {
                strokes.append(s)
            }
        }

        return strokes
    }

    /// 切换方角 / 圆角。
    func toggleSelectedImageRoundedCorners() {
        guard let current = selectedItem, current.assetFile != nil else { return }
        let next = !current.isRoundedCorners
        updateSelectedItem(actionName: next ? "设为圆角" : "设为方角") { item in
            item.isRoundedCorners = next
        }
    }

    /// 切换停用 / 启用文本绕排。
    func toggleSelectedImageTextWrap() {
        guard let current = selectedItem, current.assetFile != nil else { return }
        let next = !current.textWrapEnabled
        updateSelectedItem(actionName: next ? "启用文本绕排" : "停用文本绕排") { item in
            item.textWrapEnabled = next
        }
    }

    /// 切换启用 / 停用图片说明文字。
    func toggleSelectedImageCaption() {
        guard let current = selectedItem, current.assetFile != nil else { return }
        let next = !current.showsCaption
        updateSelectedItem(actionName: next ? "启用说明文字" : "停用说明文字") { item in
            item.showsCaption = next
            if next && item.captionText.isEmpty {
                item.captionText = "图片说明"
            }
        }
    }

    /// 更新图片说明文字内容。
    func setSelectedImageCaption(_ text: String) {
        guard selectedItem?.assetFile != nil else { return }
        updateSelectedItem(actionName: "编辑说明文字") { item in
            item.showsCaption = true
            item.captionText = text
        }
    }

    /// On a folded iPhone Duo the tools stand in the vertical bar, so the foot of the editor stays clear for the pages.
    var toolsInRail = false

    /// The tool tray is at the foot of the editor while the page can be written on and nothing is being typed.
    var showsToolTray: Bool {
        showsTools && (mode == .writing || mode == .focus) && !document.isReadOnly && !isEditingText
    }

    /// The bar's Undo and Redo. While a box is typed in, its words are the text view's to undo.
    var canUndoFromBar: Bool { canUndo && (!isEditingText || undoesStyle) }
    var canRedoFromBar: Bool { canRedo && (!isEditingText || redoesStyle) }

    func toggleTools() {
        showsTools.toggle()
        canvas?.toolTrayDidChange()
    }

    func refreshUndoState() {
        let held = mode == .presenting || mode == .replaying
        canUndo = !held && document.undoManager.canUndo
        canRedo = !held && document.undoManager.canRedo
        undoesStyle = canUndo && document.undoManager.undoActionName == String(localized: "Text Style")
        redoesStyle = canRedo && document.undoManager.redoActionName == String(localized: "Text Style")
    }

    /// Inserts after `index` (or at the end) and makes the new page current.
    func addPage(after index: Int? = nil) {
        guard !document.isReadOnly else { return }
        let position = (index ?? document.pages.count - 1) + 1
        document.insertPages([document.newPage(after: index)], at: position)
        go(to: position)
    }

    /// Inserts a page like the one at `index` in front of it and makes the new page current.
    func addPage(before index: Int) {
        guard !document.isReadOnly else { return }
        let position = min(max(index, 0), document.pages.count)
        document.insertPages([document.newPage(after: index)], at: position)
        go(to: position)
    }

    /// Adds a page like the last one at the end and makes it current: a pull past the last page, the card under it
    /// and Page at End all add this way.
    func addPageAtEnd() {
        guard !document.isReadOnly else { return }
        let position = document.pages.count
        document.insertPages([document.newPageAtEnd()], at: position)
        go(to: position)
    }

    /// Inserts at `position`, kept within the notebook, and makes the first new page current.
    func insert(_ pages: [NotebookPage], at position: Int, actionName: String = String(localized: "Add Page")) {
        let position = min(max(position, 0), document.pages.count)
        document.insertPages(pages, at: position, actionName: actionName)
        go(to: position)
    }

    func duplicatePage(at index: Int) async {
        if let position = await document.duplicatePage(at: index) { go(to: position) }
    }

    /// Inserts a whiteboard after `index` (or at the end) and opens it. It takes the colour of the page before it.
    func addBoard(after index: Int? = nil) {
        guard !document.isReadOnly else { return }
        let position = (index ?? document.pages.count - 1) + 1
        let paper = document.newPage(after: index)
        document.insertPages([.board(template: .dotted, color: paper.paperColor)], at: position, actionName: String(localized: "Add Whiteboard"))
        go(to: position)
    }
}
