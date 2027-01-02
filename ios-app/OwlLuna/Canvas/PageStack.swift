import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PencilKit
import InkBridgeKit
import os

struct PageStack: UIViewControllerRepresentable {
    let session: EditorSession
    var softHighlights = false
    var reservesBottomToolTray = true
    var isCovered = false
    var suppressAutoFirstResponder = false
    var onCanvasTouchDown: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> PageStackController {
        let controller = PageStackController(session: session, softHighlights: softHighlights,
                                             reservesBottomToolTray: reservesBottomToolTray)
        controller.setCovered(isCovered)
        controller.suppressAutoFirstResponder = suppressAutoFirstResponder
        controller.onCanvasTouchDown = onCanvasTouchDown
        session.canvas = controller
        return controller
    }

    func updateUIViewController(_ controller: PageStackController, context: Context) {
        controller.setCovered(isCovered)
        controller.suppressAutoFirstResponder = suppressAutoFirstResponder
        controller.onCanvasTouchDown = onCanvasTouchDown
    }
}

private extension UIView {
    var firstResponderInside: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.firstResponderInside { return found }
        }
        return nil
    }
}

@MainActor
final class PageStackController: UIViewController, UIScrollViewDelegate, PKCanvasViewDelegate,
                                 InkObserver, EditorCanvasControlling, UIGestureRecognizerDelegate, UIDropInteractionDelegate, UITextViewDelegate,
                                 UIPencilInteractionDelegate, ExternalDisplayOwner {
    private let session: EditorSession
    private var document: NotebookDocument { session.document }
    private let scrollView = PageScrollView()
    private let contentView = UIView()
    /// Made the first time it shows, which is only ever on an iPhone: setting up its title's font is slow the first time.
    private var addPageCard: AddPageCard?
    /// The room under the last page the card takes, with the gap above the tools; kept while a pinch is under way.
    private var addPageRoom: CGFloat = 0
    /// A drag past the last page and what it shows, which follows the pages while it falls back once let go.
    private var endPull = PageEndPullGesture(reach: PageEndPull.reach)
    private let endPullView = PageEndPull()
    private var endPullFalls = false
    /// How fast the finger was moving along the pull as it lifted, in points a second.
    private var endPullLift: CGFloat = 0
    private let anchor = ResponderAnchor()
    private let toolbox: Toolbox
    private let undoProxy: CanvasUndoProxy
    private let signposter = OSSignposter(category: "editor")

    private var layout = PageStackLayout()
    private var pages: [NotebookPage] = []
    private var fitScale: CGFloat = 1
    private var bakedScale: CGFloat = 1
    private(set) var zoom: CGFloat = 1
    private(set) var minimumZoom: CGFloat = 1
    let maximumZoom: CGFloat = 5

    private var slots: [UUID: PageSlotView] = [:]
    private var canvases: [UUID: PageCanvasView] = [:]
    /// Between the start and end of a pinch, while canvases cover only their ink.
    private var isPinching = false
    private var pool: [PageCanvasView] = []
    private var evensShown = EvenHighlights.isOn
    private var canvasWindow: ClosedRange<Int>?
    /// Whether light paper is being shown dark.
    private var night = false
    var isNightActive: Bool { night }
    private var isApplyingDrawing = false
    private var isBaking = false
    private var paperLevel = 0
    private var lastBounds: CGRect = .zero
    private var isModalShowing = false
    private(set) var isCovered = false
    private var keepsAnchor = false
    /// 当右侧嵌入式 AI 开发工坊正处于打开/编辑/弹层态时，抑制 `ResponderAnchor` 抢占键盘焦点。
    var suppressAutoFirstResponder: Bool = false {
        didSet {
            guard oldValue != suppressAutoFirstResponder else { return }
            if !suppressAutoFirstResponder {
                reclaimAnchor()
            }
        }
    }
    /// 左侧画布真正落笔/触碰时的回调，用于温柔结束右侧分屏 WebKit 的键盘编辑态。
    var onCanvasTouchDown: (() -> Void)?
    /// Handwriting to Text: the strokes written since the pen last rested, by page, each known by when it was begun.
    private var unreadWriting: [UUID: Set<Date>] = [:]
    /// The wait for the pen to rest and the reading after it. Writing that goes on cancels it.
    private var typingTimer: Task<Void, Never>?
    private var lastTyped: InkTyping.Last?
    private let laser = LaserTrailView()
    private lazy var laserGesture = UILongPressGestureRecognizer(target: self, action: #selector(pointLaser))
    private(set) var isPresenting = false
    /// 外接投屏持续镜像态（与激光笔模式解耦，开启后可在正常书写、套索、胶带与 AI 识别过程中持续纯净投屏）。
    private var isExternalMirroring = false
    private var isLeavingStack = false
    /// 记录用户是否手动关闭了纸张/PDF 外接投屏（插线重连时重置）。
    private var userManuallyStoppedExternalMirroring = false
    /// 激光笔工具激活态（仅锁定当前页手写，切换回书写工具时不断开外接投屏）。
    private var isLaserToolActive = false
    private var currentLaserSettings: LaserSettings = InkBridgePreferencesStore.shared.laserSettings
    private var activeDashStyle: StrokeDashStyle = .solid
    // MARK: 与 HTML 课件编辑器同源的统一手写笔引擎状态（One-Euro 曲率自适应稳笔 + Notability 压感物理 + 120Hz 预览）
    private struct UnifiedStrokeSnapshot {
        var brush: CanvasBrushConfiguration
        var pressureCurve: CanvasPressureCurve
        var stabilization: CGFloat
    }
    private var activeWritingStyle: IBWritingStyleState = InkBridgePreferencesStore.shared.toolbarStyle(
        .pen,
        current: IBWritingStyleState()
    )
    private var unifiedStrokeSession = UnifiedInkStrokeSession()
    private let unifiedPencilCapture = PencilCaptureGestureRecognizer()
    private let unifiedNativeDrawingGuard = UnifiedPenNativeGuardRecognizer()
    private let unifiedPreviewClipView = UIView()
    private let unifiedPreviewView = LiveStrokePreviewView()
    private var unifiedActiveTarget: (pageID: UUID, pageIndex: Int)?
    private var activeUnifiedStrokeSnapshot: UnifiedStrokeSnapshot?
    private var pendingUnifiedCircleSelect: (pageID: UUID, outline: [CGPoint], circle: PKStroke?, shapeName: String)?
    private var pendingUnifiedHandoffPageID: UUID?
    private var pendingUnifiedHandoffClear: DispatchWorkItem?
    private var unifiedInkStabilization: CGFloat = CGFloat(InkBridgePreferencesStore.shared.inkStabilization)
    private var unifiedPressureCurve: CanvasPressureCurve = CanvasPressureCurve(ibCurve: InkBridgePreferencesStore.shared.pressureCurve)
    private var lastSyncedToolboxPenSignature: (ink: String, color: UInt32, width: Double)?
    private var isUnifiedTouchDown = false
    /// 精准厘米直尺（自动识别 A4/A3 随缩放同步，支持切换按平板物理长度固定）。
    private var usesPrecisionRuler: Bool { softHighlights }
    private var precisionRulerView: PaperPrecisionRulerView?
    private var rulerEdgeLock: (edgeSign: CGFloat, startAlongPt: CGFloat)?
    /// 长按/轻捏进入临时橡皮擦后，若当前一笔尚未抬笔时松开长按，挂起切回原工具直至本笔抬笔结束。
    private var pendingEndBarrelEraserAfterStroke = false
    /// 图片与上方手写笔迹联动变换会话（拖动/缩放/旋转期间实时预览并在松手时纳入同一步 Undo）。
    private var boundImageInkSession: (pageID: UUID, startItem: PageItem, originalDrawing: PKDrawing, boundIndices: Set<Int>)?
    private let allowDirectLassoDrawForTesting = ProcessInfo.processInfo.arguments.contains("-uiTestingAllowDirectLassoDraw")
    private var paperInteractiveToolMode: PaperInteractiveToolMode = .none
    private var activeTapeColor: TapeColor = .mustard
    private var activeTapeBandWidth: CGFloat = TapeArt.defaultSize.height
    private var activeStickyNoteToolStyle: StickyNotePaperStyle = .warmButter
    private var interactiveToolOverlay: PaperInteractiveToolOverlay?
    private var tapeDragState: (pageID: UUID, pageIndex: Int, startOnPage: CGPoint)?
    private lazy var interactiveTapePan = GripPan(target: self, action: #selector(handleInteractiveTapePan(_:)))
    private lazy var interactivePlacementTap = UITapGestureRecognizer(target: self, action: #selector(handleInteractivePlacementTap(_:)))
    private let pencilBarrel = PencilBarrelGesture()
    private var feedbackOnBarrelContact = false
    private lazy var pencilHoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
    private let hoverOverlayView = PagePencilHoverOverlayView()
    /// The recording being replayed with its ink, and how far it has got.
    private var replay: (timeline: ReplayTimeline, time: TimeInterval)?
    /// The ink each live canvas shows for the replay.
    private var replayPages: [UUID: ReplayInk.Page] = [:]
    /// The overlay for selecting ink across pages, while that is on, and what has been caught.
    private var inkLasso: InkLassoOverlay?
    private var inkSelection: InkSelection = [:]
    /// The caught ink's pages as the document held them when the ink was caught or last changed from here.
    private var caughtPages: [UUID: PKDrawing] = [:]
    /// A line or a colour being tried on what is caught. The pages show it, and nothing is saved until it is settled.
    private var inkTrial: InkTrial?
    private var inkTrialCount = 0
    /// A catch of more strokes than this has what is tried on it worked out off the main thread.
    var inkTrialAtOnce = 32
    /// Selecting ink as a mode of its own locks the pages. The tray's lasso lays the same overlay and locks nothing.
    private var isSelectingInk = false
    private var directlyEditingShape = false
    private var lassoMoveOrigin: CGPoint?
    private var isMovingInk = false
    private lazy var lassoPan = GripPan(target: self, action: #selector(lassoPanned))
    /// Where a finger scrolls, one that lands on what the lasso caught drags it.
    private lazy var lassoDrag = GripPan(target: self, action: #selector(lassoPanned))
    /// Whichever of the two is holding caught ink.
    private weak var lassoHolder: UIPanGestureRecognizer?
    /// Scrolls the pages under ink a finger holds. The scroll view's own drag is spent on that finger.
    private lazy var heldScroll = UIPanGestureRecognizer(target: self, action: #selector(scrolledUnderHeldInk))
    private lazy var lassoTap = UITapGestureRecognizer(target: self, action: #selector(lassoTapped))
    /// Whether the touch now tapping is one that lassos: the Pencil, or a finger where fingers draw.
    private var lassoTapDraws = false
    /// Scrolls the pages while ink is held near the top or the foot of them.
    private var lassoScroll: CADisplayLink?
    /// How far the box round caught ink stands turned, for as long as the same ink stays caught.
    private var inkTurn: CGFloat = 0
    /// Takes hold of a handle on the box round caught ink, with the Pencil or a finger.
    private lazy var inkGrip = GripPan(target: self, action: #selector(inkGripped))
    /// The handle a drag has hold of, the box as it stood when it was taken, where in the stack the touch came down,
    /// and the longest the drag may make a side.
    private var inkShaping: (handle: InkHandle, box: InkBox, start: CGPoint, most: CGFloat)?
    /// The shape the lasso holds alone, if it holds one: its page, its place in the page's drawing, and what it is.
    private var heldShape: (page: UUID, index: Int, shape: SnappedShape)?
    /// A tab on a held shape's point being dragged.
    private var reshaping: ShapeReshaping?
    /// Clicks as a dragged line's end settles level, upright or on a diagonal.
    private let snapFeedback = UISelectionFeedbackGenerator()
    /// Whether the touch now on a handle is a finger, which could be a resting hand.
    private var inkGripIsFinger = false
    /// The held loop that started the selection, while Keep Circle can still put it back as the circle it reads as.
    private var heldLoop: (pageID: UUID, stamp: Date, circle: PKStroke, name: String)? {
        didSet { if session.canKeepHeldLoop != (heldLoop != nil) { session.canKeepHeldLoop = heldLoop != nil } }
    }
    /// Find in the notebook: the marks on each page, and the match being shown.
    private var isFinding = false
    private var findRects: [UUID: [CGRect]] = [:]
    private var findCurrent: FindMatch?
    /// Selecting a PDF page's own text: the overlay that takes the drag, where the drag began and what is selected.
    private var textOverlay: TextSelectOverlay?
    private var textAnchor: (index: Int, point: CGPoint)?
    private var textSelection: (pageID: UUID, selection: TextSelection)?
    private var textRequest = 0
    private let pdfText = PDFTextReader()
    private lazy var textPan = UIPanGestureRecognizer(target: self, action: #selector(textPanned))
    private lazy var textTap = UITapGestureRecognizer(target: self, action: #selector(textTapped))
    /// While a shape is picked from the strip over the tray: the overlay that takes the drags, and where on which page one began.
    private var shapeOverlay: ShapeOverlay?
    private var shapeDrag: (pageID: UUID, start: CGPoint)?
    private lazy var shapePan = GripPan(target: self, action: #selector(shapePanned))
    /// Nothing on the page can be changed by hand while it is presented, in laser tool mode, replayed, selecting ink/text, or searching.
    /// 注意：`isExternalMirroring` 不会锁定书写，确保纸张/PDF 支持 Notability 风格边投屏边书写。
    private var isLocked: Bool { isPresenting || isLaserToolActive || replay != nil || isSelectingInk || isFinding || textOverlay != nil }
    /// The zoom window: what it covers, the strip it is written in, and the outline on the page of what it shows.
    private var zoomWindow: ZoomWindow?
    private var zoomPanel: ZoomWindowPanel?
    private var zoomCanvas: PageCanvasView?
    private weak var zoomStrokeHold: StrokeHoldRecognizer?
    private var zoomPaper: PagePaperView?
    private var zoomTarget: ZoomTargetView?
    private var zoomLevel = 1
    private var zoomDragOrigin: CGPoint?
    private var zoomAdvance: DispatchWorkItem?
    private var zoomReachedBand = false
    private var selectionView: ItemSelectionView?
    /// The selected item's view, while it offers VoiceOver the selection's actions.
    private weak var arrangedItemView: PageItemView?
    private var cropView: ItemCropView?
    private var linkTitles = LinkTitles()
    private var textView: UITextView?
    private var typing: ItemSelection?
    /// What has been typed and the ticks that followed its lines; the box's style is read from the page.
    private var typed: TextBox?
    /// The edit the text view asked to make: where, what goes in, and the text it should leave.
    private var pendingEdit: (range: NSRange, text: String, result: String)?
    /// The ticks of the last 200 texts typed, newest last, for when the text view's own undo brings one back.
    private var typedTicks: [(text: String, ticks: Set<Int>)] = []
    private lazy var checkTap = UITapGestureRecognizer(target: self, action: #selector(tappedTypedCheckbox))
    private var typingMarkers: TextMarkersView?
    private var keyboardOverlap: CGFloat = 0
    private var mirrored: String?
    private var projectionRender: Task<Void, Never>?
    private var projectionDebounceTask: Task<Void, Never>?
    private var projectionSingleNeedsRerender = false
    /// 多页连续滚动外屏缓存（按页 UUID 缓存高清位图 + 静态底页 + 增量笔迹画布，彻底消除跨页断层与连写 12MP 并发风暴）。
    private struct ProjectedPageLayerCache {
        var backgroundKey: String
        var backgroundImage: UIImage
        var bakedKey: String
        var bakedCanvas: UIImage?
        var strokeCount: Int
        var prefixFingerprint: UInt64
        var lastStrokeStamp: Date?
    }
    private var projectedPageCache: [UUID: (key: String, image: UIImage)] = [:]
    private var projectedPageLayerCaches: [UUID: ProjectedPageLayerCache] = [:]
    private var projectedBakedInkRevision: [UUID: UInt64] = [:]
    private var pendingPureAppendPageID: UUID?
    private var projectedPageTasks: [UUID: (key: String, task: Task<Void, Never>)] = [:]
    private var projectedPageDebounceTasks: [UUID: Task<Void, Never>] = [:]
    private var projectedPageNeedsRerender: Set<UUID> = []
    private var lastProjectedStackSignature: [(id: UUID, key: String?, frame: CGRect)] = []
    private var activeProjectedRenderCount = 0
    /// 仅供单元测试验证真实滚动同步行为、外屏缓存回收状态与并发/增量渲染压测指标。
    var pageScrollViewForTesting: UIScrollView { scrollView }
    var projectedPageCacheCountForTesting: Int { projectedPageCache.count }
    var projectedPageCachedIDsForTesting: Set<UUID> { Set(projectedPageCache.keys) }
    private(set) var projectedPageMaxConcurrentRendersForTesting: Int = 0
    private(set) var projectedPageIncrementalRenderCountForTesting: Int = 0
    private(set) var projectedPageFullRenderCountForTesting: Int = 0
    private var fingersDraw = false
    let strokeHold = StrokeHoldRecognizer()
    private lazy var itemTap = UITapGestureRecognizer(target: self, action: #selector(tappedPage))
    private lazy var itemHold = UILongPressGestureRecognizer(target: self, action: #selector(heldPage))
    private var itemHoldIsFinger = false
    private lazy var tapeTap = UITapGestureRecognizer(target: self, action: #selector(tappedTape))
    private lazy var fingerTaps: [(tap: FingerTap, recognizer: UITapGestureRecognizer)] = FingerTap.allCases.map { tap in
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(fingersTapped))
        recognizer.numberOfTapsRequired = tap.taps
        recognizer.numberOfTouchesRequired = tap.touches
        return (tap, recognizer)
    }
    /// The whiteboard that is open on its own, the zoom the stack of pages was left at, and where each board was left.
    private var soloID: UUID? {
        didSet { if session.openBoard != soloID { session.openBoard = soloID } }
    }
    private var stackZoom: CGFloat = 1
    private var boardViews: [UUID: (center: CGPoint, zoom: CGFloat)] = [:]
    private var isSolo: Bool { layout.solo != nil }
    /// How the pages flow while writing, and the page shown on its own in single flow. The stack comes back
    /// while ink is selected across pages, which needs them all laid out.
    private var pageFlow = PageFlow.continuous
    private var singleID: UUID?
    private var isSingle: Bool { pageFlow == .single && !isSelectingInk }
    private var lastSafeTop: CGFloat = 0
    /// The view's top in its window at the last change of size, to tell a bar going above the pages from one below.
    private var lastTop: CGFloat?
    private var hasAppeared = false
    /// While the width keeps changing, as when a divider is dragged, the pages are magnified as they are and laid out
    /// at the new width once it rests.
    private var resizeSettle: DispatchWorkItem?
    private var lastWidthChange: CFTimeInterval = 0
    /// The place a drag of the width keeps from its first step, and where that left the scroll, so the steps don't drift.
    private var heldPlace: (place: ReadersPlace, offset: CGPoint)?
    /// 无限白板拖拽分屏分隔条时锁定的视野中心与滚动偏移，避免逐步漂移。
    private var heldBoardMiddle: (middle: CGPoint, offset: CGPoint)?
    private var firstInkPage: UUID?
    /// The place the tab was left at, kept until the pages appear so a change of size before then goes back to it.
    private var opening: EditorPlace?
    private var firstInkReported = false
    private let openedAt = CACurrentMediaTime()
    private var openInterval: OSSignpostIntervalState?

    /// Called once when the first visible page has its ink on screen (for tests and the open signpost).
    var onFirstInk: ((TimeInterval) -> Void)?

    private let softHighlights: Bool
    private let reservesBottomToolTray: Bool

    init(session: EditorSession, toolbox: Toolbox = .shared, softHighlights: Bool = false,
         reservesBottomToolTray: Bool = true) {
        self.softHighlights = softHighlights
        self.reservesBottomToolTray = reservesBottomToolTray
        self.session = session
        self.toolbox = toolbox
        undoProxy = CanvasUndoProxy(document: session.document.undoManager)
        super.init(nibName: nil, bundle: nil)
        openInterval = signposter.beginInterval("Open to first ink")
        document.inkObserver = self
        document.onStructureChange = { [weak self] in self?.pagesDidChange() }
        pages = document.pages
        linkTitles = LinkTitles(pages: pages, notebooks: session.notebookTitles)
        pageFlow = session.pageFlow
        if let place = session.initialPlace {
            stackZoom = place.stackZoom
            boardViews = place.boards.mapValues { ($0.middle, $0.zoom) }
        }
        rebuildLayout()
    }

    required init?(coder: NSCoder) { fatalError() }

    var liveCanvasCount: Int { canvases.count }
    /// The whiteboard that is open on its own, if one is.
    var openBoardID: UUID? { soloID }
    var paperPixelCount: Int { slots.values.reduce(0) { $0 + ($1.paper?.pixelCount ?? 0) } }
    var zoomWindowRect: CGRect? { zoomWindow?.rect }
    var isPaperDrawn: Bool { slots.values.allSatisfy { $0.paper?.isDrawn ?? false } }
    /// How many times the pages have been laid out at a new scale (for tests).
    private(set) var bakeCount = 0

    func canvas(forPage index: Int) -> PageCanvasView? {
        pages.indices.contains(index) ? canvases[pages[index].id] : nil
    }

    // MARK: View

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .desk
        night = PaperNight.isOn(traitCollection)
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.bouncesZoom = true
        scrollView.panGestureRecognizer.allowedTouchTypes = Self.scrollTouchTypes
        scrollView.scrollsToTop = false
        view.addSubview(scrollView)
        scrollView.addSubview(contentView)
        endPullView.isHidden = true
        scrollView.addSubview(endPullView)
        anchor.undoProxy = undoProxy
        anchor.onResign = { [weak self] in DispatchQueue.main.async { self?.reclaimAnchor() } }
        anchor.frame = .zero
        view.addSubview(anchor)
        unifiedPreviewClipView.frame = view.bounds
        unifiedPreviewClipView.isUserInteractionEnabled = false
        unifiedPreviewClipView.clipsToBounds = true
        unifiedPreviewClipView.backgroundColor = .clear
        unifiedPreviewClipView.isOpaque = false
        view.addSubview(unifiedPreviewClipView)
        unifiedPreviewView.frame = view.bounds
        unifiedPreviewClipView.addSubview(unifiedPreviewView)
        laser.frame = view.bounds
        laser.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        laser.apply(settings: currentLaserSettings)
        view.addSubview(laser)
        hoverOverlayView.bounds = CGRect(x: 0, y: 0, width: PagePencilHoverOverlayView.canvasSize, height: PagePencilHoverOverlayView.canvasSize)
        view.addSubview(hoverOverlayView)
        unifiedPencilCapture.delegate = self
        unifiedPencilCapture.blankLongPressEnabled = false
        unifiedPencilCapture.usesStrictInkForceGating = true
        unifiedPencilCapture.onPencilEvent = { [weak self] event in
            self?.handleUnifiedPencilEvent(event)
        }
        unifiedPencilCapture.onDrawAndHold = { [weak self] sample, accumulated in
            self?.handleUnifiedDrawAndHold(at: sample, accumulatedSamples: accumulated)
        }
        unifiedPencilCapture.onPencilDown = { [weak self] in
            self?.noteBarrelPencilContact()
            FingerDrawHint.pencilTouched()
            self?.session.pencilSeen()
        }
        view.addGestureRecognizer(unifiedPencilCapture)
        unifiedNativeDrawingGuard.delegate = self
        unifiedNativeDrawingGuard.shouldBlockNativeDrawing = { [weak self] in
            self?.shouldUseUnifiedPenEngine == true
        }
        unifiedNativeDrawingGuard.shouldPreventRecognizer = { [weak self] other in
            self?.isPageCanvasDrawingRecognizer(other) == true
        }
        view.addGestureRecognizer(unifiedNativeDrawingGuard)
        // iPadOS 上 UIHoverGestureRecognizer 不可设 allowedTouchTypes = [.pencil]，否则悬停事件可能无法触发
        pencilHoverRecognizer.delegate = self
        view.addGestureRecognizer(pencilHoverRecognizer)
        laserGesture.minimumPressDuration = 0
        laserGesture.allowableMovement = .greatestFiniteMagnitude
        laserGesture.cancelsTouchesInView = false
        laserGesture.delegate = self
        laserGesture.isEnabled = false
        view.addGestureRecognizer(laserGesture)
        view.addInteraction(UIDropInteraction(delegate: self))
        view.addInteraction(UIPencilInteraction(delegate: self))
        if PencilGestures.squeezeIsScripted {
            let squeeze = UITapGestureRecognizer(target: self, action: #selector(scriptedSqueeze))
            squeeze.numberOfTouchesRequired = 2
            view.addGestureRecognizer(squeeze)
        }
        // 已关闭双指撤销与三指重做手势，避免双指捏合缩放时误撤销笔迹；仅保留单指双击配置通道。
        for (tap, recognizer) in fingerTaps where tap == .doubleTap {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
        itemTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        itemHold.minimumPressDuration = 0.45
        for recognizer in [itemTap, itemHold, strokeHold, tapeTap] {
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            scrollView.addGestureRecognizer(recognizer)
        }
        strokeHold.onTouchDown = { [weak self] in
            self?.hoverOverlayView.hideForTouchDown()
            if self?.session.canvasPasteMenu != nil { self?.session.canvasPasteMenu = nil }
            self?.session.onTouchDown?()
            self?.onCanvasTouchDown?()
            if let ai = self?.session.aiCoordinator, ai.isAIEnabled {
                ai.notifyStrokeBegan()
            }
        }
        strokeHold.fingersDraw = { [weak self] in self?.effectivePolicy == .anyInput }
        strokeHold.onPencilDown = { [weak self] in
            self?.noteBarrelPencilContact()
            FingerDrawHint.pencilTouched()
        }
        strokeHold.onFingerDrag = { [weak self] in self?.fingerDragged() }
        for pan in [lassoPan, textPan, inkGrip] {
            pan.maximumNumberOfTouches = 1
            pan.allowedTouchTypes = Self.scrollTouchTypes + [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        }
        lassoDrag.maximumNumberOfTouches = 1
        for pan in [lassoDrag, heldScroll] { pan.allowedTouchTypes = Self.scrollTouchTypes }
        for recognizer in [lassoPan, lassoDrag, heldScroll, lassoTap, inkGrip] { recognizer.delegate = self }
        scrollView.addGestureRecognizer(heldScroll)
        lassoTap.allowedTouchTypes = lassoPan.allowedTouchTypes
        scrollView.yieldsDrag = { [weak self] pan in
            guard let self else { return false }
            return self.fingerMovesInk(pan) || self.fingerDragsStickyNote(pan)
        }
        scrollView.holdsZoom = { [weak self] in self?.inkShaping != nil || self?.reshaping != nil }
        shapePan.maximumNumberOfTouches = 1
        shapePan.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(toolChanged), name: Toolbox.didChange, object: toolbox)
        setDrawingPolicy(session.drawingInput.policy)
        syncWritingStyleFromToolboxIfDiverged()
        syncUnifiedPreferencesFromStore()
        syncUnifiedPencilCaptureState()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (self: Self, _) in
            self.updatePageEdges()
            self.updateNight()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
            self.layoutZoomPanel()
            self.updateInsets()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(sceneDidActivate), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        watchTypeStrip()
        NotificationCenter.default.addObserver(self, selector: #selector(secondScreenChanged), name: .owlLunaExternalDisplayChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(inkBridgePencilSettingsChanged), name: .inkBridgePencilSettingsChanged, object: nil)
        for name in [UIScene.willDeactivateNotification, Notification.Name.owlLunaCloseEditor] {
            NotificationCenter.default.addObserver(self, selector: #selector(finishTyping), name: name, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(settleTriedInk), name: name, object: nil)
        }
    }

    /// Fingers and the trackpad scroll and zoom; the Pencil never does.
    private static let scrollTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                           NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

    /// The system's Only Draw with Apple Pencil switch may have been changed while the app was away.
    @objc private func sceneDidActivate() { setDrawingPolicy(drawingPolicy) }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        guard let scene = notification.object as? UIScene, scene === viewIfLoaded?.window?.windowScene else { return }
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        finishEndingBarrelEraserIfNeeded(force: true)
        pencilBarrel.cancel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isLeavingStack = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isLeavingStack = false
        hasAppeared = true
        BenchProbes.shownSomething()
        opening = nil
        keepsAnchor = true
        toolTrayDidChange()
        ExternalDisplay.shared.refreshExternalConnectionState(postNotificationIfChanged: false)
        startProjectionIfRequested()
    }

    /// 锁屏隐私遮罩状态同步：锁屏笔记未解锁前严禁抢占外屏，已在投屏/演示态下触发锁屏时立刻退出并切回隐私待机壁纸。
    func setCovered(_ covered: Bool) {
        guard covered != isCovered else { return }
        isCovered = covered
        if covered {
            cancelUnifiedStroke()
            clearPendingUnifiedHandoffPreview()
            finishEndingBarrelEraserIfNeeded(force: true)
            laser.clear()
            if isPresenting {
                setPresenting(false)
            }
            if isExternalMirroring {
                isExternalMirroring = false
                session.ownsExternalProjection = false
            }
            invalidateExternalProjectionCache()
            IdleTimer.shared.hold(false, by: self)
            ExternalDisplay.shared.end(for: self)
        } else if hasAppeared {
            startProjectionIfRequested()
        }
    }

    private func startProjectionIfRequested() {
        guard !isCovered, !isLeavingStack, !isBeingDismissed, let window = viewIfLoaded?.window, !window.isHidden else { return }
        let ext = ExternalDisplay.shared
        if ext.isConnected && ext.canStartAutomatically && InkBridgePreferencesStore.shared.autoEnterScreenSharingOnMirror
            && !isExternalMirroring && !isPresenting && !userManuallyStoppedExternalMirroring {
            setExternalProjectionActive(true)
        }
    }

    /// With a keyboard attached, a menu closing or Tab moves keyboard focus and the system has the anchor resign
    /// with nothing taking its place: the page keys and ⌘Z would go with it.
    private func reclaimAnchor() {
        guard keepsAnchor, !suppressAutoFirstResponder, textView == nil, !isModalShowing, !anchor.isFirstResponder, let window = view.window else { return }
        var presenter = window.rootViewController
        while let presented = presenter?.presentedViewController {
            if presented.isFirstResponder { return }
            presenter = presented
        }
        if window.firstResponderInside != nil { return }
        anchor.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isLeavingStack = true
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        finishEndingBarrelEraserIfNeeded(force: true)
        pencilBarrel.cancel()
        keepsAnchor = false
        endTextEditing()
        dropInkTrial()
        typingTimer?.cancel()
        session.dish = nil
        isExternalMirroring = false
        session.ownsExternalProjection = false
        invalidateExternalProjectionCache()
        ExternalDisplay.shared.end(for: self, resetAutoStartSuspension: true)
        anchor.resignFirstResponder()
        IdleTimer.shared.hold(false, by: self)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let top = view.safeAreaInsets.top
        guard lastBounds != .zero, top != lastSafeTop else { return }
        lastSafeTop = top
        if isPresenting {
            present(page: pendingPage ?? currentPage)
        } else {
            updateInsets()
            scrollView.contentOffset = clamped(scrollView.contentOffset)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, bounds.size != lastBounds.size else { return }
        let isFirst = lastBounds == .zero
        if !isFirst {
            cancelUnifiedStroke()
            clearPendingUnifiedHandoffPreview()
        }
        unifiedPreviewClipView.frame = bounds
        unifiedPreviewView.frame = bounds
        let top = windowTop
        defer { lastTop = top }
        // The pages keep the reader's place once they are on screen. Presenting, a replay, an open whiteboard and a
        // page shown on its own keep their own.
        if !isFirst, hasAppeared, layout.alone == nil, !isPresenting, replay == nil {
            let old = lastBounds.size
            lastBounds = bounds
            return old.width == bounds.width ? keepPlace(fromHeight: old.height, top: top) : keepPlace(from: old)
        }
        if !isFirst, hasAppeared, isSolo, !isPresenting, replay == nil {
            let old = lastBounds.size
            lastBounds = bounds
            return old.width == bounds.width ? keepBoardPlace(fromHeight: old.height) : keepBoardPlace(from: old)
        }
        // While presenting or replaying, the page being shown is the session's: a panel comes in beside the pages,
        // and the scroll position is mid-change when the view resizes.
        let page = isFirst ? session.currentPage : isPresenting || replay != nil ? pendingPage ?? session.currentPage : currentPage
        let middle = isFirst || !isSolo ? nil : boardMiddle(of: lastBounds.size)
        if isFirst { opening = openingPlace(at: page) }
        let opening = hasAppeared ? nil : opening.flatMap { place in index(of: place.pageID).map { (place, $0) } }
        lastBounds = bounds
        if isFirst {
            firstInkPage = pages.indices.contains(page) ? pages[page].id : nil
            lastSafeTop = view.safeAreaInsets.top
            if pages.indices.contains(page) {
                if pages[page].isBoard, opening?.0.isBoardOpen ?? true { soloID = pages[page].id }
                singleID = pages[page].id
            }
            rebuildLayout()
        }
        measure()
        layoutZoomPanel()
        if let (place, index) = opening, !isSolo {
            // A place left at Fit Page can be below the smallest zoom; the page's own Fit Page zoom is as far as it goes.
            minimumZoom = min(minimumZoom, max(place.zoom, fitZoom(.page, page: index)))
        }
        bake(zoom: isSolo ? zoom : opening?.0.zoom ?? zoom)
        if let middle {
            center(on: middle)
        } else if isSolo {
            placeBoard()
        } else if case let (place, index)? = opening {
            let frame = layout.frames[index]
            restore(ReadersPlace(point: CGPoint(x: frame.minX + place.point.x, y: frame.minY + place.point.y),
                                 share: place.share, pageTop: place.isAtPageTop ? index : nil))
            if isFirst { firstInkPage = pages[currentPage].id }
        } else {
            scrollToPage(page, animated: false)
        }
        updateWindow(force: true)
        if isPresenting { present(page: page) }
        resizeZoomWindow()
    }

    private var windowTop: CGFloat? { view.window.map { view.convert(CGPoint.zero, to: $0).y } }

    /// The place the tab was left at, if it is on the page the editor opens at.
    private func openingPlace(at page: Int) -> EditorPlace? {
        guard let place = session.initialPlace, !isPresenting, pages.indices.contains(page), pages[page].id == place.pageID else { return nil }
        return place
    }

    /// Only the height changed, as when the tabs, a bar or a keyboard come or go: nothing moves and nothing is laid out again.
    private func keepPlace(fromHeight old: CGFloat, top: CGFloat?) {
        var offset = scrollView.contentOffset
        // When it was the top edge that moved, the pages stay where they were on the screen.
        if let top, let lastTop, abs(top - lastTop) <= abs(view.bounds.height - old) + 0.5 { offset.y += top - lastTop }
        if resizeSettle == nil {
            minimumZoom = min(smallestZoom, zoom)
            scrollView.minimumZoomScale = minimumZoom / zoom
        }
        layoutZoomPanel()
        updateInsets()
        scrollView.contentOffset = clamped(offset)
        updateWindow()
        resizeZoomWindow()
    }

    /// The width changed, as when the iPad turns or a divider is dragged: the same point of the page stays at the same
    /// spot of the view, at the same zoom. While the width keeps changing the pages are magnified as they are, and laid
    /// out again once it rests or they have grown or shrunk too far.
    private func keepPlace(from old: CGSize) {
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let now = CACurrentMediaTime(), ratio = fitScale(forWidth: view.bounds.width) / fitScale
        let dragging = now - lastWidthChange < 0.3, magnifies = dragging && abs(log2(ratio)) < 0.5
        let place = dragging ? held ?? readersPlace(in: old) : readersPlace(in: old)
        lastWidthChange = now
        layoutZoomPanel()
        if magnifies {
            isBaking = true
            scrollView.minimumZoomScale = min(scrollView.minimumZoomScale, ratio)
            scrollView.maximumZoomScale = max(scrollView.maximumZoomScale, ratio)
            scrollView.zoomScale = ratio
            isBaking = false
            updateInsets()
            resizeSettle?.cancel()
            let settle = DispatchWorkItem { [weak self] in self?.settleResize() }
            resizeSettle = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: settle)
        } else {
            measure()
            bake(zoom: zoom)
        }
        restore(place)
        heldPlace = (place, scrollView.contentOffset)
        updateWindow(force: !magnifies)
        resizeZoomWindow()
    }

    /// The width has rested: the pages are laid out at the scale they are already shown at.
    private func settleResize() {
        guard resizeSettle != nil, !scrollView.isZooming else { return }
        if isSolo {
            let middle = heldBoard ?? boardMiddle()
            bake(zoom: zoom)
            center(on: middle)
            heldBoardMiddle = nil
            updateWindow(force: true)
            resizeZoomWindow()
            return
        }
        let place = held ?? readersPlace(in: view.bounds.size)
        bake(zoom: zoom)
        restore(place)
        heldPlace = nil
        updateWindow(force: true)
    }

    /// 无限白板仅高度变化时保持视野中心，不重排白板。
    private func keepBoardPlace(fromHeight old: CGFloat) {
        let middle = boardMiddle(of: CGSize(width: view.bounds.width, height: old))
        layoutZoomPanel()
        updateInsets()
        center(on: middle)
        updateWindow()
        resizeZoomWindow()
    }

    /// 无限白板宽度变化（如拖拽分屏分隔条）时复用 0.3s `resizeSettle` 防抖，避免逐帧重绘 40,000×40,000 白板。
    private func keepBoardPlace(from old: CGSize) {
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let now = CACurrentMediaTime(), ratio = fitScale(forWidth: view.bounds.width) / fitScale
        let dragging = now - lastWidthChange < 0.3, magnifies = dragging && abs(log2(ratio)) < 0.5
        let middle = dragging ? heldBoard ?? boardMiddle(of: old) : boardMiddle(of: old)
        lastWidthChange = now
        layoutZoomPanel()
        if magnifies {
            isBaking = true
            scrollView.minimumZoomScale = min(scrollView.minimumZoomScale, ratio)
            scrollView.maximumZoomScale = max(scrollView.maximumZoomScale, ratio)
            scrollView.zoomScale = ratio
            isBaking = false
            updateInsets()
            resizeSettle?.cancel()
            let settle = DispatchWorkItem { [weak self] in self?.settleResize() }
            resizeSettle = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: settle)
        } else {
            measure()
            bake(zoom: zoom)
        }
        center(on: middle)
        heldBoardMiddle = (middle, scrollView.contentOffset)
        updateWindow(force: !magnifies)
        resizeZoomWindow()
    }

    private var heldBoard: CGPoint? {
        heldBoardMiddle.flatMap { $0.offset == scrollView.contentOffset ? $0.middle : nil }
    }

    /// The held place, unless something has scrolled since.
    private var held: ReadersPlace? {
        heldPlace.flatMap { $0.offset == scrollView.contentOffset ? $0.place : nil }
    }

    /// Measures the view again if the pages are still magnified from a change of width.
    private func catchUpWithWidth() {
        guard let settle = resizeSettle else { return }
        settle.cancel()
        resizeSettle = nil
        measure()
    }

    /// A point of the stack and where it was in the view, as a share of the view's size; or the top of a page, when
    /// that is where the reader went.
    private struct ReadersPlace {
        let point: CGPoint
        let share: CGPoint
        let pageTop: Int?
    }

    /// What is being worked on, if it shows, else the page being gone to, else the middle of the view.
    private func readersPlace(in size: CGSize) -> ReadersPlace {
        let scale = max(effectiveScale, 0.001), offset = scrollView.contentOffset
        var spot = CGPoint(x: size.width / 2, y: size.height / 2)
        var pageTop: Int?
        if let focus = focusRect.map({ CGPoint(x: $0.midX, y: $0.midY) }), CGRect(origin: .zero, size: size).contains(focus) {
            spot = focus
        } else if let pendingPage, layout.frames.indices.contains(pendingPage) {
            pageTop = pendingPage
        } else if !pages.isEmpty {
            let index = layout.pageIndex(atY: (offset.y + scrollView.contentInset.top) / scale + PageStackLayout.margin / 2)
            if abs(offset.y - pageTopOffset(index)) < 1 { pageTop = index }
        }
        return ReadersPlace(point: CGPoint(x: (offset.x + spot.x) / scale, y: (offset.y + spot.y) / scale),
                            share: CGPoint(x: spot.x / size.width, y: spot.y / size.height), pageTop: pageTop)
    }

    private func restore(_ place: ReadersPlace) {
        let scale = effectiveScale, size = view.bounds.size
        var offset = CGPoint(x: place.point.x * scale - place.share.x * size.width, y: place.point.y * scale - place.share.y * size.height)
        if let page = place.pageTop, layout.frames.indices.contains(page) { offset.y = pageTopOffset(page) }
        scrollView.contentOffset = clamped(offset)
    }

    /// A text box being typed in, a selection, Find's match or the zoom window's outline, in the view's points.
    private var focusRect: CGRect? {
        let item: UIView? = textView ?? cropView ?? selectionView
        if let item, let slot = item.superview { return view.convert(item.frame, from: slot) }
        if let match = findCurrent, let index = index(of: match.pageID), layout.isLaidOut(index, in: pages) {
            let frame = layout.frames[index]
            return view.convert(match.rect.offsetBy(dx: frame.minX, dy: frame.minY).scaled(by: bakedScale), from: contentView)
        }
        if let zoomTarget, !zoomTarget.isHidden { return view.convert(zoomTarget.frame, from: contentView) }
        if let bounds = inkLasso?.selectionBounds { return view.convert(bounds.scaled(by: bakedScale), from: contentView) }
        return nil
    }

    override var keyCommands: [UIKeyCommand]? {
        guard !isModalShowing else { return [] }
        // While typing, every key belongs to the text box.
        guard textView == nil else { return [UIKeyCommand(title: String(localized: "Done"), action: #selector(finishTyping), input: UIKeyCommand.inputEscape)] }
        var commands = [
            UIKeyCommand(title: String(localized: "Next Page"), action: #selector(nextPage), input: UIKeyCommand.inputPageDown),
            UIKeyCommand(title: String(localized: "Previous Page"), action: #selector(previousPage), input: UIKeyCommand.inputPageUp),
            UIKeyCommand(title: String(localized: "Scroll Down"), action: #selector(lineDown), input: UIKeyCommand.inputDownArrow),
            UIKeyCommand(title: String(localized: "Scroll Up"), action: #selector(lineUp), input: UIKeyCommand.inputUpArrow),
            UIKeyCommand(title: String(localized: "Scroll Down a Screen"), action: #selector(screenDown), input: " "),
            UIKeyCommand(title: String(localized: "Scroll Up a Screen"), action: #selector(screenUp), input: " ", modifierFlags: .shift),
            UIKeyCommand(title: String(localized: "First Page"), action: #selector(firstPage), input: UIKeyCommand.inputUpArrow, modifierFlags: .command),
            UIKeyCommand(title: String(localized: "Last Page"), action: #selector(lastPage), input: UIKeyCommand.inputDownArrow, modifierFlags: .command),
            UIKeyCommand(title: String(localized: "First Page"), action: #selector(firstPage), input: UIKeyCommand.inputHome),
            UIKeyCommand(title: String(localized: "Last Page"), action: #selector(lastPage), input: UIKeyCommand.inputEnd),
            UIKeyCommand(title: isSolo ? String(localized: "Actual Size") : String(localized: "Fit Width"), action: #selector(fitWidth), input: "0", modifierFlags: .command),
            UIKeyCommand(title: isSolo ? String(localized: "Show Everything") : String(localized: "Fit Page"), action: #selector(fitWholePage), input: "9", modifierFlags: .command),
        ]
        // While something is selected the arrows move it, a point or ten with Shift, instead of the page.
        let arrows = [(UIKeyCommand.inputUpArrow, String(localized: "Move Up")), (UIKeyCommand.inputDownArrow, String(localized: "Move Down")),
                      (UIKeyCommand.inputLeftArrow, String(localized: "Move Left")), (UIKeyCommand.inputRightArrow, String(localized: "Move Right"))]
        let nudges = !canNudge ? [] : arrows.flatMap { input, title in
            [UIKeyCommand(title: title, action: #selector(nudge), input: input),
             UIKeyCommand(title: title, action: #selector(nudge), input: input, modifierFlags: .shift)]
        }
        if canNudge { commands.removeAll { $0.action == #selector(lineDown) || $0.action == #selector(lineUp) } }
        // Presenting, and in single flow, the side arrows turn the page too.
        let presenting = !(isPresenting || layout.single != nil) || canNudge ? [] : [
            UIKeyCommand(title: String(localized: "Next Page"), action: #selector(nextPage), input: UIKeyCommand.inputRightArrow),
            UIKeyCommand(title: String(localized: "Previous Page"), action: #selector(previousPage), input: UIKeyCommand.inputLeftArrow),
        ]
        // Ink the lasso caught is deleted and let go the same way. In Select Ink, Escape is the bar's Done.
        let hasInk = session.selection == nil && canNudge
        let selected = session.selection == nil && !hasInk ? [] : cropView != nil ? [
            UIKeyCommand(title: String(localized: "Cancel"), action: #selector(cancelCrop), input: UIKeyCommand.inputEscape),
            UIKeyCommand(title: String(localized: "Done"), action: #selector(keepCrop), input: "\r"),
        ] : [
            UIKeyCommand(title: String(localized: "Delete"), action: #selector(deleteSelectedItem), input: UIKeyCommand.inputDelete),
            UIKeyCommand(action: #selector(deleteSelectedItem), input: "\u{8}"),
        ] + (hasInk && isSelectingInk ? [] : [UIKeyCommand(title: String(localized: "Done"), action: #selector(clearSelection), input: UIKeyCommand.inputEscape)])
        for command in commands + nudges + presenting + selected { command.wantsPriorityOverSystemBehavior = true }
        return commands + nudges + presenting + selected
    }

    /// Something the arrows can move: a selected item that isn't being cropped, or ink the lasso caught.
    private var canNudge: Bool {
        !isPresenting && !document.isReadOnly && (session.selection != nil && cropView == nil || inkLasso != nil && !inkSelection.isEmpty)
    }

    /// One undo step per press.
    @objc private func nudge(_ command: UIKeyCommand) {
        guard let input = command.input, let offset = ItemStep.nudge(input, shift: command.modifierFlags.contains(.shift)) else { return }
        if session.selection != nil {
            selectionView?.apply(.move(offset))
        } else {
            moveInkSelection(by: offset, copying: false)
        }
    }

    @objc private func nextPage() { session.step(1) }
    @objc private func previousPage() { session.step(-1) }
    @objc private func lineDown() { scrollBy(viewportFraction: 0.12, animated: true) }
    @objc private func lineUp() { scrollBy(viewportFraction: -0.12, animated: true) }
    @objc private func screenDown() { scrollBy(viewportFraction: 0.9, animated: true) }
    @objc private func screenUp() { scrollBy(viewportFraction: -0.9, animated: true) }
    @objc private func firstPage() { session.go(to: 0) }
    @objc private func lastPage() { session.go(to: pages.count - 1) }
    @objc private func fitWidth() { fit(.width) }
    @objc private func fitWholePage() { fit(.page) }

    // MARK: Layout and zoom

    private var effectiveScale: CGFloat { bakedScale * scrollView.zoomScale }

    /// What a slot is drawn from. Ink hashes change on every save and never need a slot rebuilt.
    private struct SlotKey: Equatable {
        let id: UUID
        let background: PageBackground
        let paperColorRaw: String
        let size: CGSize
        let day: String?

        init(_ page: NotebookPage) {
            id = page.id
            background = page.background
            paperColorRaw = page.paperColorRaw
            size = page.size
            day = page.day
        }
    }

    private func bake(zoom newZoom: CGFloat) {
        catchUpWithWidth()
        bakeCount += 1
        zoom = min(max(newZoom, minimumZoom), maximumZoom)
        bakedScale = zoom * fitScale
        paperLevel = 0
        isBaking = true
        scrollView.minimumZoomScale = min(scrollView.minimumZoomScale, 1)
        scrollView.maximumZoomScale = max(scrollView.maximumZoomScale, 1)
        scrollView.zoomScale = 1
        contentView.transform = .identity
        contentView.frame = CGRect(x: 0, y: 0, width: layout.size.width * bakedScale, height: layout.size.height * bakedScale)
        scrollView.contentSize = contentView.frame.size
        scrollView.minimumZoomScale = minimumZoom / zoom
        scrollView.maximumZoomScale = maximumZoom / zoom
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = Self.scrollTouchTypes
        for (id, slot) in slots {
            guard let index = index(of: id) else { continue }
            position(slot, at: index)
            slot.paper?.fit(unit: fitScale, zoom: zoom)
            if let canvas = slot.canvas { place(canvas, in: slot) }
            slot.layoutItems(scale: bakedScale)
            slot.layoutStickyNotes(scale: bakedScale)
            showFind(in: slot)
        }
        showSelection()
        inkLasso?.scale = bakedScale
        interactiveToolOverlay?.scale = bakedScale
        textOverlay?.scale = bakedScale
        layoutZoomTarget()
        updateInsets()
        isBaking = false
        syncInkSelectionViewportRect()
        syncSelectionViewportRect()
        syncPrecisionRulerCalibration()
    }

    private func position(_ slot: PageSlotView, at index: Int) {
        slot.frame = layout.frames[index].scaled(by: bakedScale)
    }

    private func updateInsets() {
        let horizontal = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        // On an iPhone a page shorter than the screen sits under the bar rather than in the middle of it.
        let vertical = Device.isPhone && !isPresenting ? 0 : max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        // Room to centre the first and last page while presenting.
        let slack = isPresenting ? scrollView.bounds.height / 2 : 0
        let panel = zoomPanel.map { view.bounds.maxY - $0.frame.minY } ?? 0
        if !scrollView.isZooming && !scrollView.isZoomBouncing {
            let free = scrollView.bounds.height - view.safeAreaInsets.top - scrollView.contentSize.height - toolsObscured
            addPageRoom = showsAddPage ? max(free, Self.addPageHeight + Space.x3) : 0
        }
        scrollView.contentInset = UIEdgeInsets(top: max(vertical + view.safeAreaInsets.top, slack), left: horizontal,
                                               bottom: max(vertical, toolsObscured + addPageRoom, slack, panel,
                                                           textView != nil ? typingObscured : isFinding ? keyboardOverlap : 0),
                                               right: horizontal)
        layoutAddPage()
    }

    private static let addPageHeight: CGFloat = 72

    /// Under the last page, which in single flow is there only while it is the page shown.
    private var showsAddPage: Bool {
        Device.isPhone && !isSolo && !isPresenting && !document.isReadOnly && !pages.isEmpty && (layout.single.map { $0 == pages.count - 1 } ?? true)
    }

    /// The card fills the room under the last page down to the tools; it sits out a pinch, which doesn't scale it.
    private func layoutAddPage() {
        guard showsAddPage, addPageRoom > 0, !scrollView.isZooming, let last = layout.frames.last else {
            addPageCard?.isHidden = true
            return
        }
        let card = addPageCard ?? {
            let card = AddPageCard { [weak self] in self?.addPageAtEnd() }
            scrollView.insertSubview(card, belowSubview: endPullView)
            addPageCard = card
            return card
        }()
        card.isHidden = false
        card.frame = CGRect(x: last.minX * bakedScale, y: scrollView.contentSize.height,
                            width: last.width * bakedScale, height: addPageRoom - Space.x3)
    }

    private func clamped(_ offset: CGPoint) -> CGPoint {
        let inset = scrollView.contentInset
        let minX = -inset.left, minY = -inset.top
        let maxX = max(minX, scrollView.contentSize.width + inset.right - scrollView.bounds.width)
        let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        return CGPoint(x: min(max(offset.x, minX), maxX), y: min(max(offset.y, minY), maxY))
    }

    private func index(of id: UUID) -> Int? { pages.firstIndex { $0.id == id } }

    /// The page under a line 30% down the viewport, or the last page once the scroll can't go further,
    /// so a short last page can still become current.
    var currentPage: Int {
        if let alone = layout.alone { return alone }
        guard effectiveScale > 0, !pages.isEmpty else { return 0 }
        let inset = scrollView.adjustedContentInset
        let maxY = scrollView.contentSize.height + inset.bottom - scrollView.bounds.height
        if maxY > -inset.top + 1, scrollView.contentOffset.y >= maxY - 1 { return pages.count - 1 }
        return layout.pageIndex(atY: (scrollView.contentOffset.y + scrollView.adjustedContentInset.top + scrollView.bounds.height * 0.3) / effectiveScale)
    }

    func setZoom(_ newZoom: CGFloat) {
        guard !pages.isEmpty else { return }
        let page = currentPage
        if isSolo {
            let middle = boardMiddle()
            bake(zoom: newZoom)
            center(on: middle)
            return updateWindow(force: true)
        }
        bake(zoom: newZoom)
        let frame = layout.frames[page]
        scrollView.contentOffset = clamped(CGPoint(x: (frame.minX + 40) * bakedScale - scrollView.contentInset.left,
                                                   y: (frame.minY + 40) * bakedScale - scrollView.contentInset.top))
        updateWindow(force: true)
    }

    /// 保持当前视口视觉中心不变地调整缩放（供 Skydive 语音缩放与程序化缩放使用，严防普通纸张/PDF 一放大就跳回左上角把已有笔迹挤向右下角）。
    func zoomPreservingViewportCenter(_ newZoom: CGFloat) {
        guard !pages.isEmpty else { return }
        if isSolo {
            setZoom(newZoom)
            return
        }
        catchUpWithWidth()
        let rawPlace = readersPlace(in: view.bounds.size)
        let centeredPlace = ReadersPlace(point: rawPlace.point, share: rawPlace.share, pageTop: nil)
        bake(zoom: newZoom)
        restore(centeredPlace)
        updateWindow(force: true)
    }

    /// The part of the view the pages show in: below the bar, above the zoom window. A whiteboard is kept by the
    /// middle of this, so it stays where it is when the tool tray comes and goes.
    private var pageArea: CGRect {
        var area = view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top, left: 0, bottom: 0, right: 0))
        if let zoomPanel { area.size.height = max(min(area.height, zoomPanel.frame.minY - area.minY), 80) }
        return area
    }

    /// The part of it pages can be read in: clear of the tool tray as well. A page is fitted into this.
    private var readableArea: CGRect {
        var area = pageArea
        area.size.height = max(min(area.height, view.bounds.maxY - toolsObscured - area.minY), 80)
        return area
    }

    /// How far below the app's bar the bar for a selected item and the page ribbons reach over the pages.
    private static let barsDepth: CGFloat = 62

    /// What the tool tray takes of the foot of the view while it shows: itself, the gap under it and what it stands on,
    /// the home indicator's margin or the zoom window.
    private var toolsObscured: CGFloat {
        guard reservesBottomToolTray, session.showsToolTray, !session.toolsInRail else { return 0 }
        return ToolTray.height + ToolTray.gap + max(view.safeAreaInsets.bottom, zoomPanel.map { view.bounds.maxY - $0.frame.minY } ?? 0)
    }

    /// The zoom that fits the current page, not the widest one, so a small page can fill the screen.
    func fitZoom(_ fit: PageFit, page index: Int) -> CGFloat {
        guard layout.frames.indices.contains(index), fitScale > 0 else { return 1 }
        if layout.solo == index {
            guard fit == .page else { return 1 }
            let frame = boardFrame(index), area = readableArea
            return max(min(area.width / (frame.width * fitScale), area.height / (frame.height * fitScale)), minimumZoom)
        }
        let frame = layout.frames[index], area = readableArea, margin = PageStackLayout.margin
        let width = area.width / ((frame.width + margin * 2) * fitScale)
        return fit == .width ? width : min(width, area.height / ((frame.height + margin * 2) * fitScale))
    }

    func fit(_ fit: PageFit) {
        catchUpWithWidth()
        guard !pages.isEmpty, fitScale > 0 else { return }
        let index = pendingPage.flatMap { layout.frames.indices.contains($0) ? $0 : nil } ?? currentPage, frame = layout.frames[index], area = readableArea
        if layout.solo == index {
            // A whiteboard has no width to fit: it goes to its actual size about the same middle, or shows all that is on it.
            let shown = boardFrame(index), middle = fit == .page ? CGPoint(x: shown.midX, y: shown.midY) : boardMiddle()
            pendingPage = nil
            bake(zoom: min(fitZoom(fit, page: index), maximumZoom))
            center(on: middle, in: fit == .page ? area : nil)
            updateWindow(force: true)
            return session.pageDidChange(index)
        }
        let line = scrollView.bounds.height * 0.3
        let anchor = (scrollView.contentOffset.y + scrollView.adjustedContentInset.top + line) / effectiveScale
        let target = min(fitZoom(fit, page: index), maximumZoom)
        minimumZoom = min(minimumZoom, target)
        pendingPage = nil
        bake(zoom: target)
        let y: CGFloat = if fit == .page {
            frame.midY * bakedScale - area.midY
        } else if (frame.minY...frame.maxY).contains(anchor) {
            anchor * bakedScale - scrollView.adjustedContentInset.top - line
        } else {
            (frame.minY - PageStackLayout.margin / 2) * bakedScale - area.minY
        }
        scrollView.contentOffset = clamped(CGPoint(x: frame.midX * bakedScale - area.midX, y: y))
        // A short page centred by Fit Page can sit below the line that picks the current page; it stays current until the next scroll.
        if currentPage != index { pendingPage = index }
        updateWindow(force: true)
        session.pageDidChange(index)
    }

    /// The page an animated scroll is heading for. While it's set, the pages passed on the way don't become current.
    private var pendingPage: Int?

    func scrollToPage(_ index: Int, animated: Bool = false) {
        guard layout.frames.indices.contains(index), pages.indices.contains(index) else { return }
        opening = nil
        if pages[index].isBoard { return openBoard(index) }
        let animated = animated && !isSolo
        closeBoard()
        if layout.single != nil { return turn(to: index, animated: animated) }
        let target = clamped(CGPoint(x: scrollView.contentOffset.x, y: pageTopOffset(index)))
        let moves = Motion.slides(animated && abs(target.y - scrollView.contentOffset.y) > 0.5, fading: scrollView.layer)
        pendingPage = moves ? index : nil
        scrollView.setContentOffset(target, animated: moves)
        if !moves { updateWindow() }
    }

    /// Where the scroll puts a page's top just under the bar.
    private func pageTopOffset(_ index: Int) -> CGFloat {
        (layout.frames[index].minY - PageStackLayout.margin / 2) * effectiveScale - scrollView.contentInset.top
    }

    func scrollBy(viewportFraction: CGFloat, animated: Bool = false) {
        let offset = scrollView.contentOffset
        let visible = scrollView.bounds.inset(by: scrollView.adjustedContentInset).height
        let target = clamped(CGPoint(x: offset.x, y: offset.y + viewportFraction * visible))
        let animated = Motion.slides(animated && target != offset, fading: scrollView.layer)
        scrollView.setContentOffset(target, animated: animated)
        if !animated { updateWindow() }
    }

    // MARK: Window of live pages

    private func visibleRange() -> ClosedRange<Int>? {
        guard effectiveScale > 0 else { return nil }
        return layout.range(from: scrollView.bounds.minY / effectiveScale, to: scrollView.bounds.maxY / effectiveScale)
    }

    /// Nothing is built before the first layout, which goes to the page the editor opens at and lays a board out alone.
    private func updateWindow(force: Bool = false) {
        guard isViewLoaded, lastBounds != .zero, !isBaking, let visible = visibleRange() else { return }
        let count = pages.count
        let window = layout.alone.map { $0...$0 } ?? max(0, visible.lowerBound - 1)...min(count - 1, visible.upperBound + 1)
        if force || window != canvasWindow {
            canvasWindow = window
            let keep = Set(pages[window].map(\.id))
            for id in Array(slots.keys) where !keep.contains(id) { removeSlot(id) }
            for index in window {
                let page = pages[index]
                let slot = slots[page.id] ?? makeSlot(page, at: index)
                if slot.canvas == nil, slot.card == nil { attachCanvas(page, to: slot) }
            }
            offerPageActions()
            pinInk()
            let prefetch = isSolo ? window : max(0, visible.lowerBound - 3)...min(count - 1, visible.upperBound + 3)
            document.prefetchInk(pages[prefetch].map(\.id))
        }
        let density = paperDensity()
        for index in canvasWindow ?? window {
            guard let slot = slots[pages[index].id] else { continue }
            if let canvas = slot.canvas { place(canvas, in: slot) }
            if slot.card == nil { updatePaper(in: slot, density: density) }
        }
        let page = currentPage
        if pendingPage == nil, page != session.currentPage { session.pageDidChange(page) }
        updateInkAppearance()
        dimOtherPages()
        syncPrecisionRulerCalibration()
        mirrorPresentation()
    }

    /// While presenting, the pages either side of the one being shown step back.
    private func dimOtherPages() {
        let shown = pendingPage ?? session.currentPage
        let shownID = isPresenting && pages.indices.contains(shown) ? pages[shown].id : nil
        for (id, slot) in slots {
            let alpha: CGFloat = shownID == nil || id == shownID ? 1 : 0.25
            if slot.alpha != alpha { slot.alpha = alpha }
        }
    }

    /// The tray's pens show ink as the current page will: light on Chalkboard, and on paper that is shown dark.
    private func updateInkAppearance() {
        let index = pendingPage ?? session.currentPage
        guard pages.indices.contains(index) else { return }
        let dark = pages[index].effectivePaperColor.inkAppearance == .dark, turned = pages[index].turnsDark(night)
        if session.inkIsLight != dark { session.inkIsLight = dark }
        if session.paperIsNight != turned { session.paperIsNight = turned }
    }

    @objc private nonisolated func settingsChanged() {
        Task { @MainActor [weak self] in
            self?.updateNight()
            self?.zoomPanel?.isLeftHanded = UserDefaults.standard.bool(forKey: SettingsKey.leftHanded)
            self?.updateTopTap()
            self?.updateEvenHighlights()
        }
    }

    /// Even Colour was switched: every canvas changes over at once, and no page counts as written on. The pictures of
    /// whiteboards on their cards and of the page on a second screen are drawn again.
    private func updateEvenHighlights() {
        let evens = EvenHighlights.isOn
        guard evens != evensShown else { return }
        evensShown = evens
        for canvas in allCanvases + pool where canvas.evens != evens { applyingDrawing { canvas.evens = evens } }
        for slot in slots.values where slot.card != nil { drawCard(in: slot) }
        mirrorPresentation()
    }

    /// A tap aimed at the bar often lands on the status bar, so that tap scrolls to the first page only where Settings asks.
    private func updateTopTap() {
        scrollView.scrollsToTop = !isSolo && UserDefaults.standard.bool(forKey: SettingsKey.topTapScrolls)
    }

    /// Light paper goes dark with the app, and comes back with it: its pages are made again.
    private func updateNight() {
        let now = PaperNight.isOn(traitCollection)
        guard now != night else { return }
        night = now
        guard isViewLoaded else { return }
        if session.isEditingText { finishTyping() }
        clearInkSelection()
        for (id, slot) in slots where slot.page.turnsDark(true) { removeSlot(id) }
        updateWindow(force: true)
        refreshZoomWindow()
        updateInkAppearance()
    }

    private func makeSlot(_ page: NotebookPage, at index: Int) -> PageSlotView {
        let slot = PageSlotView(page: page, night: night)
        slot.layer.borderWidth = isSolo ? 0 : 1 / max(traitCollection.displayScale, 1)
        slot.layer.borderColor = UIColor.hairline.resolvedColor(with: traitCollection).cgColor
        position(slot, at: index)
        contentView.addSubview(slot)
        if let inkLasso { contentView.bringSubviewToFront(inkLasso) }
        if let textOverlay { contentView.bringSubviewToFront(textOverlay) }
        if let shapeOverlay { contentView.bringSubviewToFront(shapeOverlay) }
        if let zoomTarget { contentView.bringSubviewToFront(zoomTarget) }
        slots[page.id] = slot
        if page.isBoard, !isSolo {
            let card = BoardCardView(frame: slot.bounds)
            card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            card.onOpen = { [weak self] in
                guard let self, let index = self.index(of: page.id) else { return }
                self.session.go(to: index)
            }
            slot.addSubview(card)
            slot.card = card
            nameCard(in: slot, at: index)
            drawCard(in: slot)
        } else if page.hasItems || page.hasStickyNotes {
            syncItems(in: slot)
        }
        showFind(in: slot)
        return slot
    }

    private func removeSlot(_ id: UUID) {
        if session.selection?.pageID == id { select(nil) }
        recycleCanvas(id)
        guard let slot = slots.removeValue(forKey: id) else { return }
        slot.paper?.clear()
        slot.removeFromSuperview()
    }

    private func updatePageEdges() {
        for slot in slots.values { slot.layer.borderColor = UIColor.hairline.resolvedColor(with: traitCollection).cgColor }
    }

    /// Pixels per point of paper: exact for the zoom at rest, a power of two off it once a pinch has gone far enough.
    private func paperDensity() -> CGFloat {
        let pinch = log2(max(scrollView.zoomScale, 0.01))
        if abs(pinch - CGFloat(paperLevel)) > 0.6 { paperLevel = Int(pinch.rounded()) }
        return zoom * max(traitCollection.displayScale, 1) * pow(2, CGFloat(paperLevel))
    }

    /// Paper is kept a quarter of the viewport beyond what shows, so a 5× page costs no more than a 1× one.
    private func updatePaper(in slot: PageSlotView, density: CGFloat) {
        let paper = slot.paper ?? PagePaperView(page: slot.page, assets: document.package.assetsDirectory, night: night)
        if slot.paper == nil {
            slot.insertSubview(paper, at: 0)
            slot.paper = paper
        }
        paper.fit(unit: fitScale, zoom: zoom)
        let viewport = slot.convert(scrollView.bounds, from: scrollView)
        let keep = viewport.insetBy(dx: -viewport.width / 4, dy: -viewport.height / 4).intersection(slot.bounds)
        paper.show(near: keep.isNull ? .null : paper.convert(keep, from: slot), density: density)
    }

    // MARK: Canvases

    private func makeCanvas(requireUnifiedFail: Bool = true) -> PageCanvasView {
        let canvas = PageCanvasView()
        canvas.layGround()
        for canvas in canvas.both {
            canvas.undoProxy = undoProxy
            canvas.delegate = self
            canvas.isScrollEnabled = false
            canvas.bounces = false
            canvas.bouncesZoom = false
            canvas.showsVerticalScrollIndicator = false
            canvas.showsHorizontalScrollIndicator = false
            canvas.contentInsetAdjustmentBehavior = .never
            canvas.backgroundColor = .clear
            canvas.isOpaque = false
            canvas.clipsToBounds = true
            canvas.scrollsToTop = false
            canvas.maximumSupportedContentVersion = .latest
            if requireUnifiedFail {
                canvas.drawingGestureRecognizer.require(toFail: unifiedPencilCapture)
                canvas.drawingGestureRecognizer.require(toFail: unifiedNativeDrawingGuard)
            }
        }
        canvas.overrideUserInterfaceStyle = .light
        canvas.softHighlights = softHighlights
        canvas.evens = EvenHighlights.isOn
        canvas.drawingPolicy = effectivePolicy
        canvas.isAccessibilityElement = true
        canvas.accessibilityTraits = .allowsDirectInteraction
        canvas.pasteAction = { [weak self, weak canvas] in self?.pasteAction(on: canvas) }
        return canvas
    }

    private var paperTool: PKTool {
        session.isBarrelEraserActive ? toolbox.eraser.tool : toolbox.tool
    }

    /// A new or reused canvas takes the tool in hand.
    private func syncTool(_ canvas: PageCanvasView) {
        canvas.take(paperTool, ruler: usesPrecisionRuler ? false : toolbox.isRulerActive, highlighterOnly: toolbox.eraser.highlighterOnly)
    }

    private func attachCanvas(_ page: NotebookPage, to slot: PageSlotView) {
        let canvas = pool.popLast() ?? makeCanvas()
        canvas.evens = EvenHighlights.isOn
        syncTool(canvas)
        canvas.pageID = page.id
        canvas.paperIsDark = page.isDark(night: night)
        canvas.overrideUserInterfaceStyle = page.inkAppearance(night: night)
        nameCanvas(canvas, for: page, at: index(of: page.id) ?? 0)
        place(canvas, in: slot)
        slot.addSubview(canvas)
        slot.canvas = canvas
        canvases[page.id] = canvas
        slot.raiseTape()
        if let selectionView, selectionView.superview === slot { slot.bringSubviewToFront(selectionView) }
        if let cropView, cropView.superview === slot { slot.bringSubviewToFront(cropView) }
        if let textView, textView.superview === slot { slot.bringSubviewToFront(textView) }
        if let findView = slot.findView { slot.bringSubviewToFront(findView) }
        if let ink = document.loadedInk(page.id) {
            show(ink, in: canvas)
        } else {
            setDrawingEnabled(false, canvas)
            let id = page.id
            Task { [weak self] in
                guard let self else { return }
                let ink = await document.ink(id)
                // Ink put on the page since it loaded is on the canvas already.
                if canvas.pageID == id, !canvas.isLoaded { show(document.loadedInk(id) ?? ink, in: canvas) }
            }
        }
        applyingDrawing { for canvas in canvas.both { canvas.wipeOldInk() } }
    }

    private func show(_ ink: PKDrawing, in canvas: PageCanvasView) {
        applyingDrawing {
            canvas.ink = replayed(asTried(withoutHeldInk(ink, on: canvas.pageID), on: canvas.pageID), on: canvas.pageID)
            canvas.strokeCount = nil
        }
        canvas.isLoaded = true
        for canvas in canvas.both { canvas.tileChecks = 2 }
        setDrawingEnabled(canHandwriteOnCanvas, canvas)
        if !firstInkReported, canvas.pageID == firstInkPage, ink.strokes.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.reportFirstInk() }
        }
    }

    private func setDrawingEnabled(_ enabled: Bool, _ canvas: PageCanvasView) {
        for canvas in canvas.both { canvas.drawingGestureRecognizer.isEnabled = enabled }
    }

    /// Puts ink on a canvas without it being taken for writing.
    private func applyingDrawing(_ body: () -> Void) {
        isApplyingDrawing = true
        defer { isApplyingDrawing = false }
        body()
    }

    private func recycleCanvas(_ id: UUID) {
        if unifiedActiveTarget?.pageID == id {
            cancelUnifiedStroke()
        }
        if pendingUnifiedHandoffPageID == id {
            clearPendingUnifiedHandoffPreview()
        }
        guard let canvas = canvases.removeValue(forKey: id) else { return }
        if canvas.both.contains(where: \.isFirstResponder), !suppressAutoFirstResponder { anchor.becomeFirstResponder() }
        canvas.removeFromSuperview()
        canvas.pageID = nil
        replayPages[id] = nil
        canvas.isLoaded = false
        canvas.overrideUserInterfaceStyle = .light
        slots[id]?.canvas = nil
        canvas.pageActions = nil
        for canvas in canvas.both where !canvas.drawing.strokes.isEmpty { canvas.mayShowOldInk = true }
        applyingDrawing { canvas.ink = PKDrawing() }
        canvas.paperIsDark = false
        if pool.count < 3 { pool.append(canvas) }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        pool.removeAll()
        document.releaseCleanInk()
        // 收到内存警告时立即释放全部外接屏离屏缓存位图与预渲染任务，防止 4K 下多页 12MP 位图堆积导致 OOM
        projectionRender?.cancel()
        projectionRender = nil
        projectionDebounceTask?.cancel()
        projectionDebounceTask = nil
        projectionSingleNeedsRerender = false
        for entry in projectedPageTasks.values { entry.task.cancel() }
        projectedPageTasks.removeAll()
        for task in projectedPageDebounceTasks.values { task.cancel() }
        projectedPageDebounceTasks.removeAll()
        projectedPageNeedsRerender.removeAll()
        projectedPageCache.removeAll()
        projectedPageLayerCaches.removeAll()
        lastProjectedStackSignature.removeAll()
    }

    /// Canvases are a viewport-sized window onto their page: PencilKit only backs what can be seen, even at 5×.
    private func place(_ canvas: PageCanvasView, in slot: PageSlotView) {
        let s = bakedScale
        let full = slot.bounds
        let pixel = 1 / max(traitCollection.displayScale, 1)
        let viewport = slot.convert(scrollView.bounds, from: scrollView)
        let width = min(full.width, (viewport.width / pixel).rounded(.up) * pixel)
        let height = min(full.height, (viewport.height / pixel).rounded(.up) * pixel)
        let x = min(max((viewport.minX / pixel).rounded(.down) * pixel, 0), full.width - width)
        let y = min(max((viewport.minY / pixel).rounded(.down) * pixel, 0), full.height - height)
        let target = CGRect(x: x, y: y, width: width, height: height)
        let size = CGSize(width: slot.page.size.width * s, height: slot.page.size.height * s)
        canvas.place(frame: target, content: size, offset: target.origin, scale: s, pinch: isPinching ? scrollView.zoomScale : nil)
    }

    // MARK: PKCanvasViewDelegate

    /// The stroke-end path. Ink past the page edge is kept but never shown: the slot clips it, and every
    /// renderer draws only the page rectangle.
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let canvas = (canvasView as? PageCanvasView)?.owner, canvas.inkDidChange(), !isApplyingDrawing, canvas.isLoaded,
              let id = canvas.pageID else { return }
        // PencilKit draws the tiles again for ink it changes itself.
        (canvasView as? PageCanvasView)?.mayShowGoneInk = false
        canvas.strokeCount = nil
        // Ink written in the zoom window renumbers the strokes the lasso holds on that page.
        if inkSelection[id] != nil { setInkSelection([:]) }
        let before = document.loadedInk(id)
        let rest = canvas === zoomCanvas ? nil : strokeHold.takeHold(for: canvasView.drawing.strokes.last)
        let drawn = addedStroke(on: canvas, since: before)
        if pencilGesture(on: canvas, pageID: id, before: before, rest: rest) {
            // What a scribble left of handwriting that was waiting to be read still is.
            if !unreadWriting.isEmpty { readWritingAfterARest() }
            return
        }
        // Writing that is to become type isn't straightened into shapes on the way, and is read as it was written.
        let typing = noteWriting(on: canvas, pageID: id, before: before)
        let snapped = typing || canvas === zoomCanvas ? nil : shape(of: drawn, on: canvas, rest: rest)
        if !typing, snapped == nil { smooth(drawn, on: canvas) }
        if drawn != nil, canvas.tool is PKInkingTool {
            document.undoManager.withInkUndoStep { document.canvasDidChangeInk(id, to: canvas.ink) }
        } else {
            // PencilKit may emit several callbacks within one eraser gesture.
            document.canvasDidChangeInk(id, to: canvas.ink)
        }
        BenchProbes.strokeEnded(document.loadedInk(id)?.strokes.last, file: document.package.inkURL(id))
        mirrorInk(from: canvas, pageID: id)
        if isExternalMirroring || isPresenting {
            let isPureInkAppend = (drawn != nil && canvas.tool is PKInkingTool)
            invalidateExternalProjectionCache(
                for: id,
                keepImageUntilRerendered: true,
                keepLayerCache: true,
                preserveBakedInk: isPureInkAppend
            )
            mirrorPresentation(debouncedForWriting: isPureInkAppend)
        }
        // AI 助手开关：每笔落笔后接入本编辑会话独立的 AIInkCaptureCoordinator（R16 多窗口隔离）并透传墨水颜色决定 AI 卡片主题
        if session.aiCoordinator.isAIEnabled,
           let drawn,
           canvas.tool is PKInkingTool {
            let pageIdx = index(of: id)
            let screenPoints: [CGPoint] = PencilGestures.points(of: drawn).map { pt in
                if let pageIdx, let vp = self.convertPagePointToViewport(pt, pageIndex: pageIdx) {
                    return vp
                }
                let scaled = CGPoint(x: pt.x * canvasView.zoomScale, y: pt.y * canvasView.zoomScale)
                return self.view.convert(scaled, from: canvasView)
            }
            session.aiCoordinator.handleCompletedStroke(
                screenPoints: screenPoints,
                viewportBounds: view.bounds,
                inkColor: drawn.ink.color
            )
        }
        tidyAtRest(canvas)
        let dashStyle = activeDashStyle
        let pressureCurve = InkBridgePreferencesStore.shared.pressureCurve
        let postProcessStroke = { [weak self, weak canvas] in
            guard let self, let canvas, let drawn, canvas.tool is PKInkingTool else { return }
            let processed = self.applyInkBridgeStrokePostProcessing(drawn, dashStyle: dashStyle, pressureCurve: pressureCurve)
            guard let processed else { return }
            self.replaceLastStroke(drawn, withMultiple: processed, on: canvas, pageID: id, actionName: dashStyle == .solid ? "压感曲线调整" : "虚线笔迹")
        }
        let straighten = { [weak self, weak canvas] in
            guard let self, let canvas, let drawn else { return }
            if let snapped {
                let finalStrokes = self.applyInkBridgeStrokePostProcessing(snapped.stroke, dashStyle: dashStyle, pressureCurve: .standard) ?? [snapped.stroke]
                self.replaceLastStroke(drawn, withMultiple: finalStrokes, on: canvas, pageID: id, actionName: String(localized: "Straighten Shape"),
                                       announcement: String(localized: "Straightened: \(snapped.shape.displayName)"))
            } else {
                postProcessStroke()
            }
        }
        let readingText = snapHighlighter(on: canvas, pageID: id, before: before, otherwise: straighten)
        if canvas === zoomCanvas { return zoomStrokeEnded(canvas, before: before) }
        if !readingText { straighten() }
    }

    // MARK: Line smoothness

    /// 实线书写通过 `canvas.hold(...)` 在笔迹落定静止后无闪烁平滑重塑（保持单步撤销与 iOS 27 `stroke.id` 一致），并同步支持柔和/灵敏压感曲线。
    private func smooth(_ drawn: PKStroke?, on canvas: PageCanvasView) {
        guard let drawn, canvas.tool is PKInkingTool, !canvas.rulerIsOut, !document.isReadOnly else { return }
        let level = LineSmoothness.current
        var candidate: PKStroke? = (level != .standard)
            ? LineSmoothing.reshaped(drawn, level, zoom: canvas.zoomScale)
            : nil
        if activeDashStyle == .solid {
            let pressureCurve = InkBridgePreferencesStore.shared.pressureCurve
            if let pressureAdjusted = Self.reshapedForSolidPressureCurve(
                candidate ?? drawn,
                pressureCurve: pressureCurve
            ) {
                candidate = pressureAdjusted
            }
        }
        guard let reshaped = candidate else { return }
        canvas.hold(reshaped, for: drawn)
    }

    private static func reshapedForSolidPressureCurve(
        _ stroke: PKStroke,
        pressureCurve: IBPressureCurve
    ) -> PKStroke? {
        guard pressureCurve == .gentle || pressureCurve == .sensitive else { return nil }
        let inkType = stroke.ink.inkType
        guard inkType != .monoline, inkType != .marker, stroke.mask == nil else { return nil }
        let points = Array(stroke.path)
        guard points.count >= 2, points.contains(where: { $0.force > 0.01 }) else { return nil }
        let updatedPoints: [PKStrokePoint] = points.map { pt in
            let rawForce = min(max(pt.force, 0.08), 1.0)
            let factor: CGFloat = (pressureCurve == .gentle)
                ? (0.80 + 0.34 * pow(rawForce, 0.58))
                : (0.42 + 1.18 * pow(rawForce, 1.48))
            let nextSize = CGSize(
                width: max(0.3, min(36.0, pt.size.width * factor)),
                height: max(0.3, min(36.0, pt.size.height * factor))
            )
            return PKStrokePoint(
                location: pt.location,
                timeOffset: pt.timeOffset,
                size: nextSize,
                opacity: pt.opacity,
                force: pt.force,
                azimuth: pt.azimuth,
                altitude: pt.altitude
            )
        }
        var copy = stroke
        copy.path = PKStrokePath(controlPoints: updatedPoints, creationDate: stroke.path.creationDate)
        return copy
    }

    /// Once the page's canvases can be given a drawing, a moment after a landing or when the touches on them have lifted, they are given the strokes held reshaped, and one that lost a tile is drawn again.
    private func tidyAtRest(_ canvas: PageCanvasView) {
        guard canvas.isHolding || canvas.both.contains(where: \.awaitsRedraw) else { return }
        canvas.canvasRest.whenAtRest { [weak self, weak canvas] in
            guard let self, let canvas else { return }
            guard !canvas.isInUse else { return tidyAtRest(canvas) }
            if canvas.isHolding {
                // Not before PencilKit has drawn the stroke as it landed; then each canvas given a drawing has its next render looked over for a lost tile.
                guard canvas.isReadyToShowHeld() else { return tidyAtRest(canvas) }
                applyingDrawing { for shown in canvas.showHeld() { shown.tileChecks = max(shown.tileChecks, 1) } }
            }
            for layer in canvas.both where layer.awaitsRedraw {
                layer.awaitsRedraw = false
                if layer.mayShowGoneInk || layer.hasBlankInkTile { applyingDrawing { layer.redrawTiles() } }
                layer.mayShowGoneInk = false
            }
        }
    }

    // MARK: Handwriting to Text

    /// With Handwriting to Text on, a stroke of a pen waits to be read once the pen has rested. Returns whether it does.
    private func noteWriting(on canvas: PageCanvasView, pageID: UUID, before: PKDrawing?) -> Bool {
        guard toolbox.typesHandwriting, PencilGestures.writes(canvas.tool), !canvas.rulerIsOut, !document.isReadOnly,
              let drawn = addedStroke(on: canvas, since: before) else { return false }
        unreadWriting[pageID, default: []].insert(drawn.path.creationDate)
        readWritingAfterARest()
        return true
    }

    private func readWritingAfterARest() {
        typingTimer?.cancel()
        typingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(InkTyping.lookAhead))
            guard !Task.isCancelled else { return }
            self?.typeUnreadWriting(after: InkTyping.pause - InkTyping.lookAhead)
        }
    }

    /// Reads the handwriting written since the pen last rested, and sets it as type `rest` seconds on. If writing
    /// goes on meanwhile, the reading is dropped and what was written waits for the next rest.
    private func typeUnreadWriting(after rest: TimeInterval = 0) {
        typingTimer?.cancel()
        typingTimer = nil
        var pieces: [(pageID: UUID, stamps: Set<Date>, ink: PKDrawing)] = []
        for (pageID, stamps) in unreadWriting {
            let written = document.loadedInk(pageID)?.strokes.filter { stamps.contains($0.path.creationDate) } ?? []
            if written.isEmpty { unreadWriting[pageID] = nil } else { pieces.append((pageID, stamps, PKDrawing(strokes: written))) }
        }
        guard !pieces.isEmpty else { return }
        typingTimer = Task { [weak self] in
            let texts = await InkTyping.read(pieces.map(\.ink), handingBackAfter: rest) { InkText.recognize([$0]) }
            guard !Task.isCancelled, let self else { return }
            for (piece, text) in zip(pieces, texts) { setType(text, inPlaceOf: piece.stamps, onPage: piece.pageID) }
        }
    }

    /// Takes the handwriting off the page and types what it read as where it stood, as one undo step: Undo gives the
    /// handwriting back, and it then stays ink. Writing that carries on the text made just before is added to that.
    /// Ink that reads as nothing is left as it is.
    private func setType(_ text: String?, inPlaceOf stamps: Set<Date>, onPage pageID: UUID) {
        unreadWriting[pageID]?.subtract(stamps)
        if unreadWriting[pageID]?.isEmpty == true { unreadWriting[pageID] = nil }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !document.isReadOnly, let ink = document.loadedInk(pageID), let page = pages.first(where: { $0.id == pageID }) else { return }
        let written = ink.strokes.filter { stamps.contains($0.path.creationDate) }
        guard !written.isEmpty else { return }
        let bounds = PKDrawing(strokes: written).bounds, action = String(localized: "Handwriting to Text")
        guard document.updateInk([pageID: PKDrawing(strokes: ink.strokes.filter { !stamps.contains($0.path.creationDate) })], actionName: action) else { return }
        let lineHeight = bounds.height / CGFloat(max(trimmed.split(separator: "\n").count, 1))
        var typed = InkTyping.Last(pageID: pageID, itemID: UUID(), written: bounds, lineHeight: lineHeight)
        document.updateItems(onPage: pageID, actionName: action) { items in
            if let last = lastTyped, last.pageID == pageID, let index = items.firstIndex(where: { $0.id == last.itemID }),
               let join = InkTyping.join(bounds, after: last.written, lineHeight: last.lineHeight),
               let grown = InkTyping.extended(items[index], with: trimmed, join, pageSize: page.size) {
                items[index] = grown
                typed = InkTyping.Last(pageID: pageID, itemID: grown.id, written: last.written.union(bounds), lineHeight: last.lineHeight)
            } else {
                var item = InkText.box(for: trimmed, replacing: bounds, pageSize: page.size)
                if case .text(var box) = item.content, let colour = written.first?.ink.color {
                    box.tint = InkTyping.tint(for: colour)
                    item.content = .text(box)
                }
                items.append(item)
                typed.itemID = item.id
            }
        }
        lastTyped = typed
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(String(localized: "Set as text: \(trimmed)")).post()
    }

    /// Circle and hold to select, and scribble to erase. The loop is ink and then a step that takes it off as the
    /// selection starts, so Undo gives it back; a box or triangle round ink is left to Draw and Hold. The scribble
    /// never reaches the document: the erasing is one undo step that brings the ink back without it.
    private func pencilGesture(on canvas: PageCanvasView, pageID: UUID, before: PKDrawing?, rest: TimeInterval?) -> Bool {
        guard let before, !before.strokes.isEmpty, let drawn = addedStroke(on: canvas, since: before),
              PencilGestures.writes(canvas.tool), !canvas.rulerIsOut, !document.isReadOnly else { return false }
        let minHoldDelay = min(max(InkBridgePreferencesStore.shared.pencilPreferences.holdToSnapDelaySeconds, 0.25), ShapeSnap.holdDuration)
        if let rest, rest >= minHoldDelay, PencilGestures.circleSelects, let frame = stackFrames[pageID],
           let outline = PencilGestures.outline(of: drawn, roundInkIn: before) {
            let snapped = ShapeSnap.isEnabled ? ShapeSnap.snapped(drawn) : nil
            // Writing that is to become type isn't straightened, so then a box selects too.
            if !toolbox.typesHandwriting, PencilGestures.keepsFigure(snapped?.shape) { return false }
            document.undoManager.withInkUndoStep { document.canvasDidChangeInk(pageID, to: canvas.ink) }
            mirrorInk(from: canvas, pageID: pageID)
            let stack = outline.map { CGPoint(x: $0.x + frame.minX, y: $0.y + frame.minY) }
            replaceLastStroke(drawn, with: nil, on: canvas, pageID: pageID, actionName: String(localized: "Circle to Select")) { [weak self] in
                guard let self else { return }
                let mode = session.mode
                session.selectInk(inside: stack)
                guard session.mode == .selecting else { return }
                registerSelection(inside: stack, from: mode)
                if let snapped, case .ellipse = snapped.shape {
                    heldLoop = (pageID, drawn.path.creationDate, snapped.stroke, snapped.shape.displayName)
                }
            }
            return true
        }
        guard PencilGestures.scribbleErases, let erased = PencilGestures.erasing(drawn, from: before, ScribbleSensitivity.current.thresholds) else { return false }
        document.canvasDidChangeInk(pageID, to: erased.drawing)
        document.undoManager.setActionName(String(localized: "Scribble Erase"))
        applyingDrawing { canvas.ink = erased.drawing }
        mirrorInk(from: canvas, pageID: pageID)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(String(localized: "\(erased.count) strokes erased")).post()
        return true
    }

    /// A page being written in the zoom window has two canvases: whichever was written in, the other shows the same ink.
    private func mirrorInk(from canvas: PageCanvasView, pageID: UUID) {
        let other = canvas === zoomCanvas ? canvases[pageID] : zoomWindow?.pageID == pageID ? zoomCanvas : nil
        guard let other, other.isLoaded else { return }
        applyingDrawing {
            other.ink = canvas.ink
            other.strokeCount = nil
        }
    }

    /// The stroke just drawn, when the canvas holds exactly one more than `before`.
    private func addedStroke(on canvas: PageCanvasView, since before: PKDrawing?) -> PKStroke? {
        let strokes = canvas.ink.strokes
        guard let before, strokes.count == before.strokes.count + 1 else { return nil }
        return strokes.last
    }

    /// Draw and hold: honors InkBridge PencilSettings holdToSnapMode & holdToSnapDelaySeconds (与 ShapeSnap.holdDuration 0.35s 对齐).
    private func shape(of drawn: PKStroke?, on canvas: PageCanvasView, rest: TimeInterval?) -> (stroke: PKStroke, shape: SnappedShape)? {
        let pencilPrefs = InkBridgePreferencesStore.shared.pencilPreferences
        let minHoldDelay = min(max(pencilPrefs.holdToSnapDelaySeconds, 0.25), ShapeSnap.holdDuration)
        guard pencilPrefs.holdToSnapMode != .off,
              let rest,
              rest >= minHoldDelay,
              ShapeSnap.isEnabled,
              canvas.tool is PKInkingTool,
              !canvas.rulerIsOut,
              let drawn else { return nil }
        guard let snapped = ShapeSnap.snapped(drawn) else { return nil }
        if case .polyline = snapped.shape { return nil }
        if pencilPrefs.holdToSnapMode == .straightLinesOnly {
            guard case .line = snapped.shape else { return nil }
        }
        if let pageID = canvas.pageID, let grid = gridSnapTemplate(for: pageID) {
            let softSnapped = PaperTemplate.softSnapShape(snapped.shape, in: grid.size, template: grid.template, radius: 6.0)
            if softSnapped != snapped.shape, let rebuilt = ShapeGeometry.reshaped(snapped.stroke, as: softSnapped) {
                return (rebuilt, softSnapped)
            }
        }
        return snapped
    }

    /// 返回支持柔和网格吸附的纸张模板与页面尺寸（方格本、点阵本、坐标纸）。
    private func gridSnapTemplate(for pageID: UUID) -> (template: PaperTemplate, size: CGSize)? {
        guard let page = pages.first(where: { $0.id == pageID }),
              let template = page.background.template,
              template.supportsGridSnap else { return nil }
        return (template, page.size)
    }

    /// 将屏幕坐标系下的 `SnappedShape` 转换到指定页面坐标系应用柔和格点吸附后再转回屏幕坐标系。
    private func softGridSnapViewportShape(_ shape: SnappedShape, pageID: UUID, transform: InkAnchorTransform) -> SnappedShape {
        guard let grid = gridSnapTemplate(for: pageID) else { return shape }
        let pageShape = Self.transformSnappedShape(shape, using: transform.screenToContent)
        let snappedPageShape = PaperTemplate.softSnapShape(pageShape, in: grid.size, template: grid.template, radius: 6.0)
        guard snappedPageShape != pageShape else { return shape }
        return Self.transformSnappedShape(snappedPageShape, using: transform.contentToScreen)
    }

    private static func transformSnappedShape(_ shape: SnappedShape, using t: CGAffineTransform) -> SnappedShape {
        let s = max(hypot(t.a, t.b), 0.0001)
        switch shape {
        case .line(let a, let b):
            return .line(a.applying(t), b.applying(t))
        case .arrow(let a, let b, let head):
            return .arrow(a.applying(t), b.applying(t), head: head * s)
        case .polygon(let pts):
            return .polygon(pts.map { $0.applying(t) })
        case .polyline(let pts):
            return .polyline(pts.map { $0.applying(t) })
        case .ellipse(let center, let radii, let rotation):
            return .ellipse(
                center: center.applying(t),
                radii: CGSize(width: radii.width * s, height: radii.height * s),
                rotation: rotation
            )
        case .curve(let start, let mid, let end):
            return .curve(start: start.applying(t), mid: mid.applying(t), end: end.applying(t))
        }
    }

    /// A highlighter stroke drawn along a line of a PDF page's own text is laid over that line: straight, and as tall
    /// as the line. The text is read off the main thread. Returns whether it is being read; `otherwise` runs if there
    /// turns out to be no text under the stroke.
    private func snapHighlighter(on canvas: PageCanvasView, pageID: UUID, before: PKDrawing?, otherwise: @escaping () -> Void) -> Bool {
        guard PDFText.snapsHighlighter, (canvas.tool as? PKInkingTool)?.inkType == .marker, !canvas.rulerIsOut,
              let index = index(of: pageID), case .pdf(let file, let pdfIndex) = pages[index].background,
              let drawn = addedStroke(on: canvas, since: before) else { return false }
        let points = PencilGestures.points(of: drawn)
        guard PDFText.runsAlongALine(points) else { return false }
        let url = document.package.assetURL(file), size = pages[index].size
        Task { [weak self, weak canvas] in
            guard let self else { return }
            let line = await pdfText.line(under: points, file: url, index: pdfIndex, pageSize: size)
            guard let canvas, let line else { return otherwise() }
            replaceLastStroke(drawn, with: TextHighlight.stroke(over: line, ink: drawn.ink, replacing: drawn), on: canvas, pageID: pageID,
                              actionName: String(localized: "Snap Highlighter"), announcement: String(localized: "Highlight laid over the text"))
        }
        return true
    }

    /// Puts a tidied stroke in place of the one just drawn, or takes it off, as an undo step of its own, so Undo gives
    /// the hand-drawn one back. For that it has to wait until the stroke's own undo group has closed, which happens at
    /// the end of this pass of the run loop. Nothing is done if the page has been written on since. `then` runs inside
    /// the step.
    private func replaceLastStroke(_ drawn: PKStroke, with tidied: PKStroke?, on canvas: PageCanvasView, pageID: UUID, actionName: String,
                                   announcement: String? = nil, then: (() -> Void)? = nil) {
        replaceLastStroke(drawn, withMultiple: tidied.map { [$0] } ?? [], on: canvas, pageID: pageID,
                          actionName: actionName, announcement: announcement, feedback: true, then: then)
    }

    /// 将最新落笔替换为一段或多段笔迹（用于虚线/点线切分及压感曲线重塑，合并为单次撤销步骤）。
    private func replaceLastStroke(_ drawn: PKStroke, withMultiple replacements: [PKStroke], on canvas: PageCanvasView, pageID: UUID, actionName: String,
                                   announcement: String? = nil, feedback: Bool = false, then: (() -> Void)? = nil) {
        let count = canvas.ink.strokes.count, stamp = drawn.path.creationDate
        func apply(tries: Int) {
            var strokes = canvas.ink.strokes
            guard canvas.pageID == pageID, strokes.count == count, strokes.last?.path.creationDate == stamp else { return }
            guard document.undoManager.groupingLevel == 0 || tries == 0 else {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { apply(tries: tries - 1) }
            }
            strokes.removeLast()
            strokes.append(contentsOf: replacements)
            let drawing = PKDrawing(strokes: strokes)
            applyingDrawing { canvas.ink = drawing }
            document.undoManager.withInkUndoStep {
                document.canvasDidChangeInk(pageID, to: drawing)
                mirrorInk(from: canvas, pageID: pageID)
                if isExternalMirroring || isPresenting {
                    invalidateExternalProjectionCache(
                        for: pageID,
                        keepImageUntilRerendered: true,
                        keepLayerCache: true,
                        preserveBakedInk: false
                    )
                    mirrorPresentation(debouncedForWriting: false)
                }
                document.undoManager.setActionName(actionName)
                then?()
            }
            if feedback || announcement != nil, InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { apply(tries: 5) }
    }

    /// 纸张/PDF 模式笔迹后处理：仅针对虚线/点线执行切分，常规实线保持 PencilKit 原生落笔零跳动。
    private func applyInkBridgeStrokePostProcessing(
        _ stroke: PKStroke,
        dashStyle: StrokeDashStyle,
        pressureCurve: IBPressureCurve
    ) -> [PKStroke]? {
        guard dashStyle != .solid else { return nil }
        let needsPressureReshape = (pressureCurve == .gentle || pressureCurve == .sensitive)

        let basePoints = Array(stroke.path.interpolatedPoints(by: .distance(2.2)))
        guard basePoints.count >= 2 else { return nil }

        let reshapedPoints: [PKStrokePoint] = basePoints.map { pt in
            guard needsPressureReshape else { return pt }
            let rawForce = min(max(pt.force, 0.08), 1.0)
            let factor: CGFloat
            switch pressureCurve {
            case .gentle:
                factor = 0.80 + 0.34 * pow(rawForce, 0.58)
            case .sensitive:
                factor = 0.42 + 1.18 * pow(rawForce, 1.48)
            case .standard, .off:
                factor = 1.0
            }
            let nextSize = CGSize(
                width: max(0.3, min(36.0, pt.size.width * factor)),
                height: max(0.3, min(36.0, pt.size.height * factor))
            )
            return PKStrokePoint(
                location: pt.location,
                timeOffset: pt.timeOffset,
                size: nextSize,
                opacity: pt.opacity,
                force: pt.force,
                azimuth: pt.azimuth,
                altitude: pt.altitude
            )
        }

        let avgW = max(reshapedPoints.first?.size.width ?? 2.4, 1.2)
        let dashLength: CGFloat = (dashStyle == .dashed) ? max(avgW * 3.4, 8.0) : max(avgW * 0.75, 1.8)
        let gapLength: CGFloat = (dashStyle == .dashed) ? max(avgW * 2.2, 5.5) : max(avgW * 2.2, 5.2)
        let cycle = dashLength + gapLength

        var segments: [[PKStrokePoint]] = []
        var current: [PKStrokePoint] = []
        var accumulated: CGFloat = 0

        for idx in reshapedPoints.indices {
            let pt = reshapedPoints[idx]
            if idx > 0 {
                let prev = reshapedPoints[idx - 1]
                accumulated += hypot(pt.location.x - prev.location.x, pt.location.y - prev.location.y)
            }
            let phase = accumulated.truncatingRemainder(dividingBy: cycle)
            if phase <= dashLength {
                current.append(pt)
            } else if !current.isEmpty {
                if current.count == 1, let single = current.first {
                    let nudge = PKStrokePoint(
                        location: CGPoint(x: single.location.x + 0.35, y: single.location.y + 0.35),
                        timeOffset: single.timeOffset + 0.001,
                        size: single.size,
                        opacity: single.opacity,
                        force: single.force,
                        azimuth: single.azimuth,
                        altitude: single.altitude
                    )
                    current.append(nudge)
                }
                segments.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            if current.count == 1, let single = current.first {
                let nudge = PKStrokePoint(
                    location: CGPoint(x: single.location.x + 0.35, y: single.location.y + 0.35),
                    timeOffset: single.timeOffset + 0.001,
                    size: single.size,
                    opacity: single.opacity,
                    force: single.force,
                    azimuth: single.azimuth,
                    altitude: single.altitude
                )
                current.append(nudge)
            }
            segments.append(current)
        }

        guard !segments.isEmpty else { return nil }
        return segments.enumerated().map { idx, pts in
            let path = PKStrokePath(
                controlPoints: pts,
                creationDate: stroke.path.creationDate.addingTimeInterval(Double(idx) * 0.0001)
            )
            return PKStroke(ink: stroke.ink, path: path, transform: stroke.transform, mask: stroke.mask)
        }
    }

    /// Undoing the selection a held loop started goes back to writing, and redoing it selects again.
    private func registerSelection(inside outline: [CGPoint], from mode: EditorMode) {
        document.undoManager.registerUndo(withTarget: document) { [weak self] document in
            guard let self else { return }
            if session.mode == .selecting { session.enter(mode) }
            document.undoManager.registerUndo(withTarget: document) { [weak self] _ in
                guard let self else { return }
                session.selectInk(inside: outline)
                if session.mode == .selecting { registerSelection(inside: outline, from: mode) }
            }
        }
    }

    /// Keep Circle: the selection is let go and the loop that started it is straightened, as Draw and Hold would have
    /// done. Undo then gives the loop back as it was drawn.
    func keepHeldLoop() {
        guard let held = heldLoop else { return }
        heldLoop = nil
        guard document.undoManager.undoActionName == String(localized: "Circle to Select") else { return }
        document.undoManager.undo()
        guard let canvas = canvases[held.pageID], canvas.isLoaded, let loop = canvas.ink.strokes.last, loop.path.creationDate == held.stamp else { return }
        replaceLastStroke(loop, with: held.circle, on: canvas, pageID: held.pageID, actionName: String(localized: "Straighten Shape"),
                          announcement: String(localized: "Straightened: \(held.name)"))
    }

    /// Writing anywhere puts a selected picture down.
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        BenchProbes.touchDown()
        let canvas = (canvasView as? PageCanvasView)?.owner
        for canvas in canvas?.both ?? [] { canvas.tileChecks = 0 }
        if session.selection != nil { select(nil) }
        if !unreadWriting.isEmpty { typingTimer?.cancel() }
        guard let canvas, canvas === zoomCanvas else { return }
        zoomAdvance?.cancel()
        session.onTouchDown?()
    }

    // Switching between ink and eraser re-lays the page's two PencilKit canvases. If the barrel
    // changes state mid-stroke, finish that contact with its original tool before switching.
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        if pendingEndBarrelEraserAfterStroke {
            DispatchQueue.main.async { [weak self] in
                self?.finishEndingBarrelEraserIfNeeded(force: false)
            }
            return
        }
        guard let canvas = (canvasView as? PageCanvasView)?.owner,
              (canvas.tool is PKEraserTool) != (session.isBarrelEraserActive || toolbox.choice == .eraser) else { return }
        DispatchQueue.main.async { [weak self, weak canvas] in
            guard let self, let canvas, !canvas.isInUse else { return }
            self.syncTool(canvas)
        }
    }

    func canvasViewDidFinishRendering(_ canvasView: PKCanvasView) {
        guard let drawn = canvasView as? PageCanvasView else { return }
        let canvas = drawn.owner
        canvas.didFinishRendering(drawn)
        if let pendingID = pendingUnifiedHandoffPageID, canvas.pageID == pendingID {
            clearPendingUnifiedHandoffPreview()
        }
        // The next try is put on once PencilKit is done with this callback: one put on from inside it is never reported drawn.
        if inkTrial?.rendering.remove(ObjectIdentifier(drawn)) != nil { DispatchQueue.main.async { [weak self] in self?.showTriedInk() } }
        // The first render after a drawing came while a landed stroke was drawn live can picture the strokes from before.
        if drawn.mayShowGoneInk, !drawn.awaitsRedraw { redrawTilesAtRest(of: drawn) }
        if drawn.tileChecks > 0 {
            drawn.tileChecks -= 1
            if drawn.hasBlankInkTile { redrawTilesAtRest(of: drawn) } else { drawn.tileChecks = 0 }
        }
        guard !firstInkReported, canvas.pageID == firstInkPage, canvas.isLoaded, !drawn.drawing.strokes.isEmpty else { return }
        reportFirstInk()
    }

    /// A lost tile is drawn again once the page is at rest: that gives the canvas two drawings, and with a touch down the first would cost the stroke being drawn.
    private func redrawTilesAtRest(of drawn: PageCanvasView) {
        drawn.awaitsRedraw = true
        tidyAtRest(drawn.owner)
    }

    private func reportFirstInk() {
        guard !firstInkReported else { return }
        firstInkReported = true
        if let openInterval { signposter.endInterval("Open to first ink", openInterval) }
        BenchProbes.readyForInk()
        #if DEBUG
        SaveInterruption.firstInkShown()
        #endif
        onFirstInk?(CACurrentMediaTime() - openedAt)
    }

    // MARK: InkObserver

    func document(_ document: NotebookDocument, didReplaceInkOf pageID: UUID) {
        if !isMovingInk, !inkSelection.isEmpty { inkWasReplaced(onPage: pageID) }
        if isExternalMirroring || isPresenting {
            let isPureAppend: Bool
            if pendingPureAppendPageID == pageID {
                isPureAppend = true
            } else if let ink = document.loadedInk(pageID),
                      let prev = projectedPageLayerCaches[pageID],
                      prev.bakedCanvas != nil,
                      ink.strokes.count > prev.strokeCount,
                      PageRenderer.strokePrefixFingerprint(of: ink.strokes, count: prev.strokeCount) == prev.prefixFingerprint,
                      !(prev.strokeCount > 0 && prev.lastStrokeStamp != nil
                        && ink.strokes[prev.strokeCount...].contains(where: { $0.path.creationDate == prev.lastStrokeStamp })) {
                isPureAppend = true
            } else {
                isPureAppend = false
            }
            invalidateExternalProjectionCache(
                for: pageID,
                keepImageUntilRerendered: true,
                keepLayerCache: true,
                preserveBakedInk: isPureAppend
            )
            mirrorPresentation(debouncedForWriting: isPureAppend)
        }
        guard let ink = document.loadedInk(pageID) else { return }
        replayPages[pageID] = nil
        if zoomWindow?.pageID == pageID, let zoomCanvas { showZoomInk(ink, in: zoomCanvas) }
        if let slot = slots[pageID], slot.card != nil { drawCard(in: slot) }
        guard let canvas = canvases[pageID] else { return }
        show(ink, in: canvas)
    }

    // MARK: Structure

    private func pagesDidChange() {
        let updated = document.pages
        let validPageIDs = Set(updated.map(\.id))
        for id in Array(projectedPageCache.keys) where !validPageIDs.contains(id) {
            projectedPageCache.removeValue(forKey: id)
        }
        for id in Array(projectedPageLayerCaches.keys) where !validPageIDs.contains(id) {
            projectedPageLayerCaches.removeValue(forKey: id)
        }
        for (id, entry) in projectedPageTasks where !validPageIDs.contains(id) {
            entry.task.cancel()
            projectedPageTasks.removeValue(forKey: id)
        }
        for (id, task) in projectedPageDebounceTasks where !validPageIDs.contains(id) {
            task.cancel()
            projectedPageDebounceTasks.removeValue(forKey: id)
            projectedPageNeedsRerender.remove(id)
        }
        let updatedKeys = updated.map(SlotKey.init), currentKeys = pages.map(SlotKey.init)
        let titles = LinkTitles(pages: updated, notebooks: session.notebookTitles)
        let renamed = titles != linkTitles
        linkTitles = titles
        guard updatedKeys == currentKeys else {
            if textSelection != nil { setTextSelection(nil) }
            relayout(updated, changed: Self.changedIDs(updatedKeys, currentKeys))
            refreshItems(all: renamed)
            refreshZoomWindow()
            if isExternalMirroring || isPresenting {
                invalidateExternalProjectionCache(keepImageUntilRerendered: true)
                mirrorPresentation()
            }
            return
        }
        let oldByID = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
        let changedAppearanceIDs = updated.compactMap { page -> UUID? in
            guard let old = oldByID[page.id] else { return page.id }
            return (renamed || old.appearanceKey != page.appearanceKey || old.inkRect != page.inkRect) ? page.id : nil
        }
        pages = updated
        refreshItems(all: renamed)
        refreshZoomWindow()
        if (isExternalMirroring || isPresenting), !changedAppearanceIDs.isEmpty {
            for id in changedAppearanceIDs {
                invalidateExternalProjectionCache(for: id, keepImageUntilRerendered: true)
            }
            mirrorPresentation()
        }
    }

    // MARK: Pictures, stickers, text and links

    /// A linked notebook was renamed, deleted or brought back.
    func linksDidChange() {
        let titles = LinkTitles(pages: pages, notebooks: session.notebookTitles)
        guard titles != linkTitles else { return }
        linkTitles = titles
        invalidateExternalProjectionCache(keepImageUntilRerendered: true)
        refreshItems(all: true)
        mirrorPresentation()
    }

    private func syncItems(in slot: PageSlotView) {
        slot.syncItems(assets: document.package.assetsDirectory, scale: bakedScale, links: linkTitles, lifted: session.liftedTapes) { [weak self, weak slot] itemID in
            guard let self, let slot else { return }
            self.activate(ItemSelection(pageID: slot.page.id, itemID: itemID))
        }
        for view in slot.itemViews.values where view.item.text?.list == .check {
            view.onTick = { [weak self, weak slot] itemID, line in
                guard let self, let slot else { return false }
                return self.toggleCheck(ItemSelection(pageID: slot.page.id, itemID: itemID), line: line)
            }
        }
        if let typing, typing.pageID == slot.page.id { slot.itemViews[typing.itemID]?.isHidden = true }
        syncStickyNotes(in: slot)
    }

    private func syncStickyNotes(in slot: PageSlotView) {
        let pageID = slot.page.id
        let allowInk = canHandwriteOnCanvas
        slot.syncStickyNotes(
            scale: bakedScale,
            tool: paperTool,
            drawingPolicy: effectivePolicy,
            allowInkInput: allowInk,
            onChanged: { [weak self] updated, actionName in
                self?.commitStickyNoteUpdate(updated, onPage: pageID, actionName: actionName)
            },
            onTogglePeel: { [weak self] id in
                _ = self?.toggleStickyNotePeeled(id: id)
            },
            onDelete: { [weak self] id in
                self?.deleteStickyNote(id: id, onPage: pageID)
            },
            onCommittedFrame: { [weak self, weak slot] id, movedFrame, actionName in
                guard let self, let slot, self.bakedScale > 0 else { return }
                let clampedW = min(max(movedFrame.width / self.bakedScale, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth)
                let clampedH = min(max(movedFrame.height / self.bakedScale, StickyNoteAnnotation.minSize.height), StickyNoteAnnotation.maxHeight)
                let rawX = movedFrame.origin.x / self.bakedScale
                let rawY = movedFrame.origin.y / self.bakedScale
                let minVisibleHeaderW = min(48.0, clampedW * 0.5)
                let clampedX = min(max(rawX, -clampedW + minVisibleHeaderW), max(0, slot.page.size.width - minVisibleHeaderW))
                let clampedY = min(max(rawY, 0), max(0, slot.page.size.height - StickyNoteCardView.visualHeaderHeightBase))
                let pageRect = CGRect(
                    x: clampedX,
                    y: clampedY,
                    width: clampedW,
                    height: clampedH
                )
                guard var target = slot.page.stickyNotes.first(where: { $0.id == id }) else { return }
                target.rect = pageRect
                target.updatedAt = Date()
                self.commitStickyNoteUpdate(target, onPage: pageID, actionName: actionName)
            }
        )
    }

    private func syncAllStickyNoteTools() {
        let allowInk = canHandwriteOnCanvas
        for slot in slots.values {
            slot.syncStickyNoteTools(tool: paperTool, drawingPolicy: effectivePolicy, allowInkInput: allowInk)
        }
    }

    private func isTouchInsideStickyNote(_ touch: UITouch) -> Bool {
        var cursor = touch.view
        while let v = cursor {
            if v is StickyNoteCardView { return true }
            cursor = v.superview
        }
        return false
    }

    /// 单指落在任意便签的顶栏、揭开折叠胶条、左下角缩放柄、右下角卷边或已启用内滚的长便签正文时，让外层 PageScrollView 立刻礼让滚动手势，确保拖移与内滚丝滑零打架。
    private func fingerDragsStickyNote(_ pan: UIPanGestureRecognizer) -> Bool {
        guard pan.numberOfTouches == 1 else { return false }
        for slot in slots.values {
            for noteView in slot.stickyNoteViews.values where !noteView.isHidden && noteView.alpha > 0.01 {
                if noteView.isTrackingDragInteraction {
                    return true
                }
                let local = pan.location(in: noteView)
                if noteView.isPointInDraggableChrome(local) || noteView.isPointInScrollableBody(local) {
                    return true
                }
            }
        }
        return false
    }

    private func commitStickyNoteUpdate(_ updated: StickyNoteAnnotation, onPage pageID: UUID, actionName: String) {
        guard !document.isReadOnly else { return }
        document.updateStickyNotes(onPage: pageID, actionName: actionName) { notes in
            if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
                notes[idx] = updated
            } else {
                notes.append(updated)
            }
        }
    }

    private func deleteStickyNote(id: UUID, onPage pageID: UUID) {
        guard !document.isReadOnly else { return }
        document.updateStickyNotes(onPage: pageID, actionName: "删除便签") { notes in
            notes.removeAll { $0.id == id }
        }
    }

    // MARK: 可揭开纸质便签公共接口（与 HTMLCoursewareWorkspace 对称，供工具栏与 Skydive 协同调用）

    /// 在当前或指定视口位置贴出新便签并返回其 `UUID`（支持自带写作区局部坐标笔迹并自动增高）。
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
        guard !document.isReadOnly, bakedScale > 0, !pages.isEmpty else { return nil }
        let inContent = contentView.convert(viewportRect, from: view)
        let centerInContent = CGPoint(x: inContent.midX, y: inContent.midY)
        let matchedIndex = pages.indices.first { idx in
            layout.isLaidOut(idx, in: pages)
                && layout.frames.indices.contains(idx)
                && layout.frames[idx].scaled(by: bakedScale).contains(centerInContent)
        } ?? (layout.solo ?? min(max(currentPage, 0), pages.count - 1))

        guard pages.indices.contains(matchedIndex), layout.frames.indices.contains(matchedIndex) else { return nil }
        let page = pages[matchedIndex]
        let pageFrameInContent = layout.frames[matchedIndex].scaled(by: bakedScale)
        let viewportSafeH = max(view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom, 360.0)
        let maxVisibleScreenH = min(
            viewportSafeH * StickyNoteCardView.maxAutoExpandedViewportRatio,
            StickyNoteCardView.maxAutoExpandedVisibleHeight
        )
        let maxByViewport = max(StickyNoteAnnotation.minSize.height, maxVisibleScreenH / max(effectiveScale, 0.1))
        let maxByPage = max(StickyNoteAnnotation.minSize.height, page.size.height - 24.0)
        let maxAutoPageH = min(StickyNoteAnnotation.maxHeight, min(maxByViewport, maxByPage))
        var width = min(max(inContent.width / bakedScale, StickyNoteAnnotation.minSize.width), min(StickyNoteAnnotation.maxWidth, max(StickyNoteAnnotation.minSize.width, page.size.width - 24)))
        var height = min(max(inContent.height / bakedScale, StickyNoteAnnotation.minSize.height), maxAutoPageH)

        var drawingData = Data()
        let effectiveHeaderH = max(StickyNoteAnnotation.headerHeight, StickyNoteCardView.visualHeaderHeightBase)
        if !initialLocalStrokes.isEmpty {
            let drawing = PKDrawing(strokes: initialLocalStrokes)
            drawingData = drawing.dataRepresentation()
            if autoExpandHeight {
                let b = drawing.bounds
                if !b.isNull && !b.isEmpty {
                    let pageMaxW = min(StickyNoteAnnotation.maxWidth, max(StickyNoteAnnotation.minSize.width, page.size.width - 24))
                    height = min(max(height, b.maxY + effectiveHeaderH + 24.0), maxAutoPageH)
                    width = min(max(width, b.maxX + 20.0), pageMaxW)
                }
            }
        }

        let rawX = (inContent.minX - pageFrameInContent.minX) / bakedScale
        var rawY = (inContent.minY - pageFrameInContent.minY) / bakedScale
        var clampedX = min(max(12, rawX), max(12, page.size.width - width - 12))
        var clampedY = min(max(12, rawY), max(12, page.size.height - height - 12))
        // 检查当前视口水平与垂直安全线，避免新建便签左侧被屏外裁切首列文字，也防右下角卷边折角掉出屏外
        func projectedInView(x: CGFloat, y: CGFloat) -> CGRect {
            let inC = CGRect(
                x: pageFrameInContent.minX + x * bakedScale,
                y: pageFrameInContent.minY + y * bakedScale,
                width: width * bakedScale,
                height: height * bakedScale
            )
            return view.convert(inC, from: contentView)
        }
        let safeLeftX = view.safeAreaInsets.left + 12.0
        let safeRightX = view.bounds.width - view.safeAreaInsets.right - 12.0
        let safeBottomY = view.bounds.height - view.safeAreaInsets.bottom - 18.0
        let safeTopY = max(view.safeAreaInsets.top, session.topFloatingChromeInset) + 12.0
        var tentativeInView = projectedInView(x: clampedX, y: clampedY)
        if tentativeInView.maxX > safeRightX {
            let shiftLeft = min(tentativeInView.maxX - safeRightX, max(0, tentativeInView.minX - safeLeftX))
            if shiftLeft > 0.5 {
                clampedX = max(12, clampedX - shiftLeft / max(effectiveScale, 0.1))
                tentativeInView = projectedInView(x: clampedX, y: clampedY)
            }
        }
        if tentativeInView.minX < safeLeftX {
            let shiftRight = safeLeftX - tentativeInView.minX
            if shiftRight > 0.5 {
                clampedX = min(max(12, page.size.width - width - 12), clampedX + shiftRight / max(effectiveScale, 0.1))
                tentativeInView = projectedInView(x: clampedX, y: clampedY)
            }
        }
        if tentativeInView.maxY > safeBottomY {
            let shiftUp = min(tentativeInView.maxY - safeBottomY, max(0, tentativeInView.minY - safeTopY))
            if shiftUp > 0.5 {
                rawY = clampedY - shiftUp / max(effectiveScale, 0.1)
                clampedY = max(12, rawY)
            }
        }
        let note = StickyNoteAnnotation(
            rect: CGRect(x: clampedX, y: clampedY, width: width, height: height),
            style: style,
            title: title,
            typedText: typedText,
            drawingData: drawingData,
            isPeeled: false,
            author: author
        )
        document.undoManager.withInkUndoStep {
            document.updateStickyNotes(onPage: page.id, actionName: author == .skydive ? "AI 贴便签" : "贴上便签") { notes in
                notes.append(note)
            }
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return note.id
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
        guard !document.isReadOnly, !strokes.isEmpty else { return false }
        guard let found = locateStickyNote(id: stickyNoteID) else { return false }
        var note = found.note
        let pageID = found.pageID
        let pageIndex = found.pageIndex

        let localStrokes: [PKStroke]
        switch coordinateSpace {
        case .localBody:
            localStrokes = strokes
        case .viewport:
            guard bakedScale > 0, layout.frames.indices.contains(pageIndex) else { return false }
            let pageFrame = layout.frames[pageIndex].scaled(by: bakedScale)
            let noteInContent = CGRect(
                x: pageFrame.minX + note.rect.minX * bakedScale,
                y: pageFrame.minY + note.rect.minY * bakedScale,
                width: note.rect.width * bakedScale,
                height: note.rect.height * bakedScale
            )
            let noteInView = view.convert(noteInContent, from: contentView)
            let scale = max(noteInView.width / max(note.rect.width, 1), 0.1)
            let headerScreenH = StickyNoteCardView.resolvedHeaderHeight(forCardHeight: noteInView.height, scale: scale)
            let bodyOriginInView = CGPoint(x: noteInView.minX, y: noteInView.minY + headerScreenH)
            let invScale = 1.0 / scale
            let toLocal = CGAffineTransform(translationX: -bodyOriginInView.x, y: -bodyOriginInView.y)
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
            note.isPeeled = false
        }
        if autoExpandHeight {
            let b = merged.bounds
            if !b.isNull && !b.isEmpty {
                let effectiveHeaderH = max(StickyNoteAnnotation.headerHeight, StickyNoteCardView.visualHeaderHeightBase)
                let pageSize = pages.indices.contains(pageIndex) ? pages[pageIndex].size : nil
                let viewportSafeH = max(view.bounds.height - view.safeAreaInsets.top - view.safeAreaInsets.bottom, 360.0)
                let maxVisibleScreenH = min(
                    viewportSafeH * StickyNoteCardView.maxAutoExpandedViewportRatio,
                    StickyNoteCardView.maxAutoExpandedVisibleHeight
                )
                let maxByViewport = max(StickyNoteAnnotation.minSize.height, maxVisibleScreenH / max(effectiveScale, 0.1))
                let maxByPage = pageSize.map { min(StickyNoteAnnotation.maxHeight, max(StickyNoteAnnotation.minSize.height, $0.height - 24.0)) } ?? StickyNoteAnnotation.maxHeight
                let maxAllowedH = min(StickyNoteAnnotation.maxHeight, min(maxByViewport, maxByPage))
                let maxAllowedW = pageSize.map { min(StickyNoteAnnotation.maxWidth, max(StickyNoteAnnotation.minSize.width, $0.width - 24.0)) } ?? StickyNoteAnnotation.maxWidth
                let neededH = b.maxY + effectiveHeaderH + 24.0
                if neededH > note.rect.height {
                    note.rect.size.height = min(neededH, max(note.rect.height, maxAllowedH))
                }
                let neededW = b.maxX + 20.0
                if neededW > note.rect.width {
                    note.rect.size.width = min(neededW, maxAllowedW)
                }
                if let pageSize {
                    if note.rect.maxY > pageSize.height - 12 {
                        note.rect.origin.y = max(12, pageSize.height - note.rect.height - 12)
                    }
                    if note.rect.maxX > pageSize.width - 12 {
                        note.rect.origin.x = max(12, pageSize.width - note.rect.width - 12)
                    }
                }
                // 防止撑高/展宽后便签左侧被屏外裁切或底边右下角卷边折角掉出可视视口；超出可视高度的内容交由便签内纵向滚动查看
                if bakedScale > 0, layout.frames.indices.contains(pageIndex) {
                    let pageFrame = layout.frames[pageIndex].scaled(by: bakedScale)
                    func currentInView() -> CGRect {
                        let noteInContent = CGRect(
                            x: pageFrame.minX + note.rect.minX * bakedScale,
                            y: pageFrame.minY + note.rect.minY * bakedScale,
                            width: note.rect.width * bakedScale,
                            height: note.rect.height * bakedScale
                        )
                        return view.convert(noteInContent, from: contentView)
                    }
                    let safeLeftX = view.safeAreaInsets.left + 12.0
                    let safeRightX = view.bounds.width - view.safeAreaInsets.right - 12.0
                    let safeBottomY = view.bounds.height - view.safeAreaInsets.bottom - 18.0
                    let safeTopY = max(view.safeAreaInsets.top, session.topFloatingChromeInset) + 12.0
                    var noteInView = currentInView()
                    if noteInView.maxX > safeRightX {
                        let shiftLeft = min(noteInView.maxX - safeRightX, max(0, noteInView.minX - safeLeftX))
                        if shiftLeft > 0.5 {
                            note.rect.origin.x = max(12, note.rect.origin.x - shiftLeft / max(effectiveScale, 0.1))
                            noteInView = currentInView()
                        }
                    }
                    if noteInView.minX < safeLeftX {
                        let shiftRight = safeLeftX - noteInView.minX
                        if shiftRight > 0.5 {
                            let maxOriginX = pageSize.map { max(12, $0.width - note.rect.width - 12) } ?? (note.rect.origin.x + shiftRight / max(effectiveScale, 0.1))
                            note.rect.origin.x = min(maxOriginX, note.rect.origin.x + shiftRight / max(effectiveScale, 0.1))
                            noteInView = currentInView()
                        }
                    }
                    if noteInView.maxY > safeBottomY {
                        let shiftUp = min(noteInView.maxY - safeBottomY, max(0, noteInView.minY - safeTopY))
                        if shiftUp > 0.5 {
                            note.rect.origin.y = max(12, note.rect.origin.y - shiftUp / max(effectiveScale, 0.1))
                        }
                    }
                }
            }
        }
        note.updatedAt = Date()
        document.undoManager.withInkUndoStep {
            commitStickyNoteUpdate(note, onPage: pageID, actionName: actionName)
        }
        invalidateExternalProjectionCache(for: pageID, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func setStickyNotePeeled(_ peeled: Bool, id stickyNoteID: UUID? = nil) -> Bool? {
        guard !document.isReadOnly, let found = locateStickyNote(id: stickyNoteID) else { return nil }
        var note = found.note
        if note.isPeeled == peeled { return peeled }
        note.isPeeled = peeled
        note.updatedAt = Date()
        commitStickyNoteUpdate(note, onPage: found.pageID, actionName: peeled ? "揭开便签" : "盖回便签")
        return peeled
    }

    @discardableResult
    func toggleStickyNotePeeled(id stickyNoteID: UUID? = nil) -> Bool? {
        guard let found = locateStickyNote(id: stickyNoteID) else { return nil }
        return setStickyNotePeeled(!found.note.isPeeled, id: found.note.id)
    }

    func setAllStickyNotesPeeled(_ peeled: Bool) {
        guard !document.isReadOnly, pages.indices.contains(currentPage) else { return }
        let page = pages[currentPage]
        guard page.stickyNotes.contains(where: { $0.isPeeled != peeled }) else { return }
        document.updateStickyNotes(onPage: page.id, actionName: peeled ? "全部揭开便签" : "全部盖回便签") { notes in
            for i in notes.indices where notes[i].isPeeled != peeled {
                notes[i].isPeeled = peeled
                notes[i].updatedAt = Date()
            }
        }
    }

    func stickyNote(id stickyNoteID: UUID? = nil) -> StickyNoteAnnotation? {
        locateStickyNote(id: stickyNoteID)?.note
    }

    func visibleStickyNotesInViewport() -> [StickyNoteViewportSummary] {
        guard isViewLoaded, bakedScale > 0, view.bounds.width > 10, view.bounds.height > 10 else { return [] }
        let viewport = view.bounds
        var summaries: [StickyNoteViewportSummary] = []
        for index in pages.indices {
            guard layout.frames.indices.contains(index) else { continue }
            let page = pages[index]
            guard page.hasStickyNotes else { continue }
            let pageFrame = layout.frames[index].scaled(by: bakedScale)
            for note in page.stickyNotes {
                let inContent = CGRect(
                    x: pageFrame.minX + note.rect.minX * bakedScale,
                    y: pageFrame.minY + note.rect.minY * bakedScale,
                    width: note.rect.width * bakedScale,
                    height: note.rect.height * bakedScale
                )
                let fullInView = view.convert(inContent, from: contentView)
                let scale = max(fullInView.width / max(note.rect.width, 1), 0.1)
                let visibleRect: CGRect
                if note.isPeeled {
                    let stripH = StickyNoteCardView.resolvedPeeledStripHeight(scale: scale)
                    visibleRect = CGRect(x: fullInView.minX, y: fullInView.minY, width: fullInView.width, height: stripH)
                } else {
                    visibleRect = fullInView
                }
                guard visibleRect.intersects(viewport) else { continue }
                let drawing = (try? PKDrawing(data: note.drawingData)) ?? PKDrawing()
                let inkMaxY: CGFloat = (!drawing.bounds.isNull && !drawing.bounds.isEmpty) ? drawing.bounds.maxY : 0
                let norm = CGRect(
                    x: min(max(visibleRect.minX / viewport.width, 0), 1),
                    y: min(max(visibleRect.minY / viewport.height, 0), 1),
                    width: min(max(visibleRect.width / viewport.width, 0), 1),
                    height: min(max(visibleRect.height / viewport.height, 0), 1)
                )
                summaries.append(StickyNoteViewportSummary(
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
                ))
            }
        }
        return summaries
    }

    private func locateStickyNote(id stickyNoteID: UUID?) -> (pageID: UUID, pageIndex: Int, note: StickyNoteAnnotation)? {
        if let id = stickyNoteID {
            for (idx, page) in pages.enumerated() where page.hasStickyNotes {
                if let match = page.stickyNotes.first(where: { $0.id == id }) {
                    return (page.id, idx, match)
                }
            }
            return nil
        }
        if pages.indices.contains(currentPage), let last = pages[currentPage].stickyNotes.last {
            return (pages[currentPage].id, currentPage, last)
        }
        for (idx, page) in pages.enumerated().reversed() where page.hasStickyNotes {
            if let last = page.stickyNotes.last {
                return (page.id, idx, last)
            }
        }
        return nil
    }

    /// After any change to the pages: slots pick up their page's current items, and the selection follows its item.
    /// A page that moved or was renamed changes what the links to it say, so then every slot is gone over.
    private func refreshItems(all: Bool = false) {
        for (id, slot) in slots {
            guard let index = index(of: id) else { continue }
            let page = pages[index]
            let itemsChanged = slot.page.extra["items"] != page.extra["items"]
            let stickyChanged = slot.page.extra["stickyNotes"] != page.extra["stickyNotes"]
            slot.page = page
            if let card = slot.card {
                if all { card.shownKey = nil }
                drawCard(in: slot)
            } else if itemsChanged || stickyChanged || (all && (page.hasItems || page.hasStickyNotes)) {
                syncItems(in: slot)
            }
        }
        showSelection()
    }

    private func item(_ selection: ItemSelection) -> PageItem? {
        slots[selection.pageID]?.page.items.first { $0.id == selection.itemID }
    }

    /// What VoiceOver's double tap does: a link opens its page, tape lifts, anything else is picked up.
    private func activate(_ selection: ItemSelection) {
        if let link = item(selection)?.link {
            session.follow(link, from: selection.pageID)
        } else if item(selection)?.tape != nil {
            if replay == nil, !isSelectingInk { session.toggleTape(selection.itemID) }
        } else if !isLocked, !document.isReadOnly {
            select(selection)
        }
    }

    private func selectedItem() -> (slot: PageSlotView, item: PageItem)? {
        guard let selection = session.selection, let slot = slots[selection.pageID],
              let item = slot.page.items.first(where: { $0.id == selection.itemID }) else { return nil }
        return (slot, item)
    }

    func select(_ selection: ItemSelection?) {
        if selection != nil, !inkSelection.isEmpty {
            settleInkTrial()
            setInkSelection([:])
        }
        if textView != nil, selection != typing { endTextEditing() }
        if cropView != nil, selection != session.selection { endCrop(keeping: true) }
        if session.selection != selection { session.selection = selection }
        showSelection()
    }

    /// Puts the stitched outline round the selected item, or takes it away when the item or its page is gone.
    private func showSelection() {
        guard !isLocked, !document.isReadOnly, let (slot, item) = selectedItem() else {
            discardTextEditor()
            endCrop(keeping: true)
            offerArrangeActions(on: nil)
            selectionView?.removeFromSuperview()
            selectionView = nil
            if session.selection != nil { session.selection = nil }
            if session.selectionViewportRect != nil { session.selectionViewportRect = nil }
            boundImageInkSession = nil
            return
        }
        let view = selectionView ?? ItemSelectionView(item: item, pageSize: slot.page.size)
        if view.superview !== slot {
            view.removeFromSuperview()
            slot.addSubview(view)
        }
        slot.bringSubviewToFront(view)
        view.pageSize = slot.page.size
        view.scale = bakedScale
        view.covered = max(0, self.view.safeAreaInsets.top + Self.barsDepth - scrollView.contentInset.top - slot.frame.minY)
        view.naturalAspect = { [weak slot, id = item.id] in slot?.itemViews[id]?.naturalAspect }
        if !view.isChanging { view.show(item) }
        view.onChange = { [weak self] item, final in self?.selectedItemChanged(item, final: final) }
        view.onTransformSession = { [weak self] startItem, currentItem, phase in
            self?.handleItemTransformSession(startItem: startItem, currentItem: currentItem, phase: phase)
        }
        view.onTap = { [weak self] point in self?.tappedSelection(at: point) }
        view.onLayer = { [weak self] forward in self?.layer(forward: forward) ?? false }
        selectionView = view
        offerArrangeActions(on: slot.itemViews[item.id])
        if let cropView, cropView.item != item || cropView.superview !== slot { endCrop(keeping: false) }
        view.isHidden = cropView != nil
        if let cropView {
            cropView.scale = bakedScale
            slot.bringSubviewToFront(cropView)
        }
        layoutTextEditor()
        syncSelectionViewportRect()
    }

    private func syncSelectionViewportRect() {
        guard isViewLoaded,
              cropView == nil,
              textView == nil,
              let view = selectionView,
              let slot = view.superview,
              !view.isHidden else {
            if session.selectionViewportRect != nil { session.selectionViewportRect = nil }
            return
        }
        let converted = self.view.convert(view.frame, from: slot)
        let next: CGRect? = (converted.isNull || converted.isEmpty) ? nil : converted
        if session.selectionViewportRect != next {
            session.selectionViewportRect = next
        }
    }

    /// 识别落在指定图片区域上方的手写笔迹索引（≥65% 采样点落在图片框内即绑定联动）。
    static func boundStrokeIndices(in drawing: PKDrawing, over item: PageItem, threshold: Double = 0.65) -> Set<Int> {
        var result = Set<Int>()
        for (idx, stroke) in drawing.strokes.enumerated() {
            let pts = Array(stroke.path.interpolatedPoints(by: .distance(4.0)))
            let sampleLocations: [CGPoint]
            if pts.isEmpty {
                sampleLocations = Array(stroke.path).map { $0.location.applying(stroke.transform) }
            } else {
                sampleLocations = pts.map { $0.location.applying(stroke.transform) }
            }
            guard !sampleLocations.isEmpty else { continue }
            var inside = 0
            for pt in sampleLocations where item.contains(pt, slop: 2.0) {
                inside += 1
            }
            if Double(inside) / Double(sampleLocations.count) >= threshold {
                result.insert(idx)
            }
        }
        return result
    }

    static func drawingTransformingBoundStrokes(
        in original: PKDrawing,
        indices: Set<Int>,
        from startItem: PageItem,
        to endItem: PageItem
    ) -> PKDrawing {
        guard !indices.isEmpty else { return original }
        let affine = PageItem.affineTransform(from: startItem, to: endItem)
        var strokes = original.strokes
        for idx in indices where strokes.indices.contains(idx) {
            strokes[idx] = InkLasso.changed(strokes[idx], by: affine)
        }
        return PKDrawing(strokes: strokes)
    }

    private func handleItemTransformSession(startItem: PageItem, currentItem: PageItem, phase: ItemSelectionView.TransformPhase) {
        guard let selection = session.selection, startItem.assetFile != nil else { return }
        let pageID = selection.pageID
        switch phase {
        case .began:
            if let drawing = document.loadedInk(pageID), !drawing.strokes.isEmpty {
                let bound = Self.boundStrokeIndices(in: drawing, over: startItem)
                boundImageInkSession = bound.isEmpty ? nil : (pageID, startItem, drawing, bound)
            } else {
                boundImageInkSession = nil
            }
        case .changed:
            guard let bound = boundImageInkSession, bound.pageID == pageID, let canvas = canvases[pageID] else { return }
            let preview = Self.drawingTransformingBoundStrokes(
                in: bound.originalDrawing,
                indices: bound.boundIndices,
                from: bound.startItem,
                to: currentItem
            )
            applyingDrawing { canvas.ink = preview }
        case .ended:
            break
        case .cancelled:
            if let bound = boundImageInkSession, bound.pageID == pageID, let canvas = canvases[pageID] {
                applyingDrawing { canvas.ink = bound.originalDrawing }
            }
            boundImageInkSession = nil
        }
    }

    @discardableResult
    func fitSelectedImageToPageWithBoundInk() -> Bool {
        guard !document.isReadOnly,
              let selection = session.selection,
              let slot = slots[selection.pageID],
              let startItem = slot.page.items.first(where: { $0.id == selection.itemID }),
              startItem.assetFile != nil,
              !startItem.isLocked else { return false }
        let pageSize = slot.page.size
        let maxW = max(60, pageSize.width)
        let maxH = max(60, pageSize.height)
        let naturalAspect: CGFloat? = slot.itemViews[startItem.id]?.naturalAspect ?? {
            guard let file = startItem.assetFile,
                  let src = PageItemRenderer.image(file, assets: document.package.assetsDirectory, crop: startItem.crop, cached: true),
                  src.height > 0 else { return nil }
            return CGFloat(src.width) / CGFloat(src.height)
        }()
        let aspect = max(naturalAspect ?? (startItem.size.width / max(startItem.size.height, 1)), 0.01)
        var fitted = startItem
        if maxW / maxH > aspect {
            fitted.size = CGSize(width: maxH * aspect, height: maxH)
        } else {
            fitted.size = CGSize(width: maxW, height: maxW / aspect)
        }
        fitted.center = CGPoint(x: pageSize.width * 0.5, y: pageSize.height * 0.5)
        fitted.rotation = 0

        let originalInk = document.loadedInk(selection.pageID)
        let boundIndices = originalInk.map { Self.boundStrokeIndices(in: $0, over: startItem) } ?? []

        document.undoManager.beginUndoGrouping()
        document.updateItems(onPage: selection.pageID, actionName: "适合页面") { items in
            if let idx = items.firstIndex(where: { $0.id == startItem.id }) {
                items[idx] = fitted
            }
        }
        if let originalInk, !boundIndices.isEmpty {
            let transformed = Self.drawingTransformingBoundStrokes(
                in: originalInk,
                indices: boundIndices,
                from: startItem,
                to: fitted
            )
            _ = document.updateInk([selection.pageID: transformed], actionName: "适合页面")
        }
        document.undoManager.endUndoGrouping()
        syncSelectionViewportRect()
        return true
    }

    /// The selected item offers VoiceOver the selection's actions, and the one selected before gives them up.
    private func offerArrangeActions(on itemView: PageItemView?) {
        guard itemView !== arrangedItemView else { return }
        arrangedItemView?.arrangeActions = []
        itemView?.arrangeActions = selectionView?.arrangeActions ?? []
        arrangedItemView = itemView
    }

    /// Bring Forward or Send Backward from VoiceOver; false when the item is already in front or at the back.
    private func layer(forward: Bool) -> Bool {
        guard let (slot, item) = selectedItem(), let index = slot.page.items.firstIndex(where: { $0.id == item.id }),
              slot.page.items.indices.contains(index + (forward ? 1 : -1)) else { return false }
        session.moveSelection(forward: forward)
        return true
    }

    // MARK: Cropping a picture

    func beginCrop() {
        guard cropView == nil, textView == nil, !isLocked, !document.isReadOnly, let (slot, item) = selectedItem(), item.assetFile != nil else { return }
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        let view = ItemCropView(item: item, picture: slot.itemViews[item.id]?.shownPicture, assets: document.package.assetsDirectory, scale: bakedScale)
        view.onChange = { [weak self] crop in self?.session.crop = crop }
        slot.addSubview(view)
        slot.itemViews[item.id]?.isHidden = true
        selectionView?.isHidden = true
        cropView = view
        syncUnifiedPencilCaptureState()
        session.crop = view.crop
        UIAccessibility.post(notification: .layoutChanged, argument: view.accessibilityElements?.first)
    }

    /// Keeping the crop is one undo step, and is only made while the picture is as it was when cropping began.
    func endCrop(keeping: Bool) {
        guard let cropView else { return }
        let slot = cropView.superview as? PageSlotView, item = cropView.item, crop = cropView.crop
        self.cropView = nil
        syncUnifiedPencilCaptureState()
        cropView.removeFromSuperview()
        if session.crop != nil { session.crop = nil }
        slot?.itemViews[item.id]?.isHidden = false
        selectionView?.isHidden = false
        guard keeping, !document.isReadOnly, let slot, slot.page.items.contains(item), crop != (item.crop ?? PageItem.wholePicture) else { return }
        let pixelSize: CGSize? = {
            if let raw = slot.itemViews[item.id]?.shownPicture, CFGetTypeID(raw as CFTypeRef) == CGImage.typeID {
                let cg = raw as! CGImage
                return CGSize(width: cg.width, height: cg.height)
            }
            if let file = item.assetFile,
               let cg = PageItemRenderer.image(file, assets: document.package.assetsDirectory, crop: nil, cached: true) {
                return CGSize(width: cg.width, height: cg.height)
            }
            return nil
        }()
        document.updateItems(onPage: slot.page.id, actionName: String(localized: "Crop")) { items in
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            var updated = items[index].cropped(to: crop)
            // 严格校验裁剪后像素真实宽高比，杜绝裁剪前后出现拉伸变形
            if let px = pixelSize, px.width > 0, px.height > 0, crop.width > 0, crop.height > 0 {
                let trueAspect = (px.width * crop.width) / (px.height * crop.height)
                let currentAspect = updated.size.width / max(updated.size.height, 1)
                if trueAspect > 0.01, abs(currentAspect - trueAspect) / trueAspect > 0.015 {
                    let area = max(updated.size.width * updated.size.height, PageItem.minimumSide * PageItem.minimumSide)
                    let newW = max(PageItem.minimumSide, (area * trueAspect).squareRoot())
                    let newH = max(PageItem.minimumSide, newW / trueAspect)
                    updated.size = CGSize(width: newW, height: newH)
                }
            }
            items[index] = updated
        }
        syncSelectionViewportRect()
    }

    func resetCrop() { cropView?.reset() }

    @objc private func cancelCrop() { endCrop(keeping: false) }
    @objc private func keepCrop() { endCrop(keeping: true) }

    private func selectedItemChanged(_ item: PageItem, final: Bool) {
        guard let selection = session.selection, let slot = slots[selection.pageID] else { return }
        slot.itemViews[item.id]?.update(item, onDark: slot.page.isDark(night: night), links: linkTitles, lifted: session.liftedTapes.contains(item.id))
        slot.itemViews[item.id]?.layout(scale: bakedScale)
        selectionView?.show(item)
        syncSelectionViewportRect()
        guard final else { return }
        let bound = boundImageInkSession
        boundImageInkSession = nil
        if let bound, bound.pageID == selection.pageID, !bound.boundIndices.isEmpty {
            let transformedDrawing = Self.drawingTransformingBoundStrokes(
                in: bound.originalDrawing,
                indices: bound.boundIndices,
                from: bound.startItem,
                to: item
            )
            document.undoManager.beginUndoGrouping()
            document.updateItems(onPage: selection.pageID, actionName: "调整图片与笔迹") { items in
                if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
            }
            _ = document.updateInk([selection.pageID: transformedDrawing], actionName: "调整图片与笔迹")
            document.undoManager.endUndoGrouping()
        } else {
            document.updateItems(onPage: selection.pageID, actionName: String(localized: "Arrange")) { items in
                if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
            }
        }
    }

    /// The topmost thing under a point in the scroll view: tape first, since it lies over the rest.
    private func item(at point: CGPoint, tapeOnly: Bool = false) -> ItemSelection? {
        guard bakedScale > 0 else { return nil }
        for slot in slots.values where slot.page.hasItems && slot.card == nil {
            let local = contentView.convert(point, from: scrollView)
            guard slot.frame.contains(local) else { continue }
            let onPage = CGPoint(x: (local.x - slot.frame.minX) / bakedScale, y: (local.y - slot.frame.minY) / bakedScale)
            let items = slot.page.items
            let hit = items.last { $0.isOverInk && $0.contains(onPage, slop: tapeOnly ? 0 : 6) }
                ?? (tapeOnly ? nil : items.last { $0.content != .unknown && $0.contains(onPage, slop: 6) })
            if let hit { return ItemSelection(pageID: slot.page.id, itemID: hit.id) }
        }
        return nil
    }

    // MARK: Study tape

    /// A tap on tape, with a finger or the Pencil, lifts it or puts it back. Nothing is saved: lifting is for looking.
    @objc private func tappedTape(_ gesture: UITapGestureRecognizer) {
        guard let hit = item(at: gesture.location(in: scrollView), tapeOnly: true) else { return }
        session.toggleTape(hit.itemID)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === unifiedPencilCapture {
            return shouldUseUnifiedPenEngine && !scrollView.isZooming && !scrollView.isDragging
        }
        if gestureRecognizer === laserGesture { return !scrollView.isZooming && !scrollView.isDragging }
        if gestureRecognizer === interactiveTapePan {
            return paperInteractiveToolMode == .tape && !isLocked && !document.isReadOnly && !scrollView.isZooming
        }
        if gestureRecognizer === interactivePlacementTap {
            return (paperInteractiveToolMode == .text || paperInteractiveToolMode == .stickyNote)
                && !isLocked && !document.isReadOnly && !scrollView.isZooming
        }
        if gestureRecognizer === itemTap && (paperInteractiveToolMode == .text || paperInteractiveToolMode == .stickyNote) {
            return false
        }
        if gestureRecognizer === shapePan { return !isLocked && !document.isReadOnly && toolbox.pen != nil }
        if gestureRecognizer === lassoPan { return !holdsInk }
        if gestureRecognizer === heldScroll { return lassoMoveOrigin != nil }
        // A hand that rests on the caught ink while the Pencil works is not a finger come to move it, or to shape it.
        if gestureRecognizer === lassoDrag { return !holdsInk && !strokeHold.pencilIsNear() }
        if gestureRecognizer === inkGrip { return !holdsInk && !scrollView.isZooming && !(inkGripIsFinger && !fingersDraw && strokeHold.pencilIsNear()) }
        if gestureRecognizer === checkTap { return typedCheckbox(at: gestureRecognizer.location(in: textView)) != nil }
        if let tap = fingerTaps.first(where: { $0.recognizer === gestureRecognizer })?.tap { return allowsFingerTap(tap, gestureRecognizer) }
        guard gestureRecognizer === tapeTap else { return true }
        return replay == nil && !isSelectingInk && textOverlay == nil && !isOnSelection(gestureRecognizer) && !isOnCaughtInk(gestureRecognizer)
            && item(at: gestureRecognizer.location(in: scrollView), tapeOnly: true) != nil
    }

    func tapesDidChange() {
        for slot in slots.values where slot.page.hasItems { slot.showLifted(session.liftedTapes, links: linkTitles) }
        invalidateExternalProjectionCache(keepImageUntilRerendered: true)
        mirrorPresentation()
    }

    private func isOnSelection(_ gesture: UIGestureRecognizer) -> Bool {
        guard let selectionView else { return false }
        return selectionView.point(inside: gesture.location(in: selectionView), with: nil)
    }

    /// A finger tap opens a link or picks up a picture when fingers don't draw; any tap elsewhere puts the selected one down.
    /// While presenting nothing is drawn, so a tap on a link always opens it.
    @objc private func tappedPage(_ gesture: UITapGestureRecognizer) {
        guard !isOnSelection(gesture), !isFinding, cropView == nil else { return }
        if replay != nil { return seekReplay(to: gesture.location(in: scrollView)) }
        if isSelectingInk || textOverlay != nil || isOnCaughtInk(gesture) { return }
        let hit = isPresenting || !fingersDraw ? item(at: gesture.location(in: scrollView)) : nil
        if let hit, item(hit)?.tape != nil { return }
        if let hit, let link = item(hit)?.link { return session.follow(link, from: hit.pageID) }
        if let hit, let line = checklistLine(hit, at: gesture.location(in: scrollView)) { toggleCheck(hit, line: line); return }
        guard !isPresenting, !document.isReadOnly else { return }
        if hit != nil || session.selection != nil { select(hit) }
    }

    /// The line of a checklist whose box is under a point in the scroll view.
    private func checklistLine(_ selection: ItemSelection, at point: CGPoint) -> Int? {
        guard !isLocked, !document.isReadOnly, bakedScale > 0, let slot = slots[selection.pageID], let item = item(selection),
              let box = item.text, box.list == .check else { return nil }
        let local = contentView.convert(point, from: scrollView)
        let dx = (local.x - slot.frame.minX) / bakedScale - item.center.x, dy = (local.y - slot.frame.minY) / bakedScale - item.center.y
        let x = dx * cos(-item.rotation) - dy * sin(-item.rotation), y = dx * sin(-item.rotation) + dy * cos(-item.rotation)
        return box.checkbox(at: CGPoint(x: x + item.size.width / 2, y: y + item.size.height / 2), width: item.size.width)
    }

    /// Ticks a line of a checklist, or takes its tick off, as one undo step. A box ticked by hand is no longer a printed agenda.
    @discardableResult
    private func toggleCheck(_ selection: ItemSelection, line: Int) -> Bool {
        guard !isLocked, !document.isReadOnly, let box = item(selection)?.text else { return false }
        let ticking = !box.checked.contains(line)
        document.updateItems(onPage: selection.pageID, actionName: ticking ? String(localized: "Tick") : String(localized: "Untick")) { items in
            guard let index = items.firstIndex(where: { $0.id == selection.itemID }), var box = items[index].text else { return }
            box.toggleCheck(line: line)
            items[index].content = .text(box)
            items[index].raw["agenda"] = nil
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }

    /// A tap on the box that is picked up ticks a line of its checklist, or starts typing in it.
    private func tappedSelection(at point: CGPoint) {
        if let selection = session.selection, let item = item(selection), item.text?.list == .check,
           let line = item.text?.checkbox(at: point, width: item.size.width) {
            toggleCheck(selection, line: line)
            return
        }
        editText()
    }

    /// Touch and hold picks one up with a finger or the Pencil, and drops the dot the hold would have drawn.
    /// On bare paper with Apple Pencil, executes the user's configured `PencilGesturePreferences.longPressAction`.
    @objc private func heldPage(_ gesture: UILongPressGestureRecognizer) {
        guard !session.isBarrelEraserActive || itemHoldIsFinger else { return }
        guard gesture.state == .began, !isLocked, !document.isReadOnly, !isOnSelection(gesture), !isOnCaughtInk(gesture), cropView == nil else { return }
        let stack = stackPoint(gesture)
        if let (id, frame) = stackFrames.first(where: { $0.value.contains(stack) }),
           selectShapeForEditing(on: id, at: CGPoint(x: stack.x - frame.minX, y: stack.y - frame.minY)) {
            if InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            return
        }
        guard let hit = item(at: gesture.location(in: scrollView)) else {
            if itemHoldIsFinger {
                return offerPaste(gesture)
            }
            let pencilPrefs = InkBridgePreferencesStore.shared.pencilPreferences
            guard pencilPrefs.longPressAction != .disabled else { return }
            let pointInView = gesture.location(in: view)
            let stackPt = stackPoint(gesture)
            if let id = stackFrames.first(where: { $0.value.contains(stackPt) })?.key {
                dropDot(onPage: id)
            }
            performInkBridgePencilAction(pencilPrefs.longPressAction, preferred: .ignore, at: pointInView)
            return
        }
        dropDot(onPage: hit.pageID)
        select(hit)
        if InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    /// Temporarily expose the shape grips without changing the pen in hand or creating a lasso stroke.
    @discardableResult
    func selectShapeForEditing(on id: UUID, at point: CGPoint) -> Bool {
        guard !isLocked, !document.isReadOnly, !holdsInk, textView == nil, !isModalShowing,
              toolbox.choice != .eraser, shapeOverlay == nil, effectiveScale > 0,
              let drawing = document.loadedInk(id),
              let hit = ShapeGeometry.hit(at: point, in: drawing, tolerance: 13 / effectiveScale) else { return false }
        dropDot(onPage: id)
        if session.selection != nil { select(nil) }
        directlyEditingShape = true
        updateInkLasso()
        setInkSelection([id: [hit.index]])
        return true
    }

    private func dropDot(onPage id: UUID) {
        cancelUnifiedStroke()
        for canvas in canvases[id]?.both ?? [] where canvas.drawingGestureRecognizer.isEnabled {
            canvas.drawingGestureRecognizer.isEnabled = false
            canvas.drawingGestureRecognizer.isEnabled = true
        }
    }

    /// 长按 PDF / 纸张空白处弹出「粘贴」微囊（支持剪贴板图片、手写墨迹与文本）。
    private func offerPaste(_ gesture: UILongPressGestureRecognizer) {
        guard itemHoldIsFinger, textView == nil, bakedScale > 0 else { return }
        let point = stackPoint(gesture)
        guard let id = stackFrames.first(where: { $0.value.contains(point) })?.key else { return }
        let hasInk = InkClipboard.hasInk && pasteTarget(at: point)?.pageID == id
        let hasImage = UIPasteboard.general.hasImages
        let hasText = (UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        guard hasInk || hasImage || hasText else { return }
        dropDot(onPage: id)
        for canvas in canvases[id]?.both ?? [] { LoneFingerHoldGuard.cancelHolds(in: canvas) }
        if lassoTap.isEnabled {
            lassoTap.isEnabled = false
            lassoTap.isEnabled = true
        }
        let ptInView = gesture.location(in: view)
        session.canvasPasteMenu = CanvasPasteMenuRequest(
            pointInView: ptInView,
            stackPoint: point,
            hasInk: hasInk,
            hasImage: hasImage,
            hasText: hasText
        )
        session.inkMenu = InkMenu(rect: CGRect(origin: ptInView, size: .zero), pastePoint: point, picture: !hasInk && hasImage)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @discardableResult
    func pasteText(_ text: String, at stackPoint: CGPoint) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canDraw, !trimmed.isEmpty,
              let pageID = InkLasso.page(at: stackPoint, frames: stackFrames),
              let pageIdx = index(of: pageID),
              layout.frames.indices.contains(pageIdx) else { return false }
        let frame = layout.frames[pageIdx]
        let onPage = CGPoint(
            x: min(max(stackPoint.x - frame.minX, 24), max(24, frame.width - 24)),
            y: min(max(stackPoint.y - frame.minY, 20), max(20, frame.height - 20))
        )
        let box = TextBox(string: trimmed)
        let width = min(max(box.naturalWidth(limit: frame.width * 0.65), 140), frame.width * 0.72)
        let height = box.height(width: width)
        session.addItem(
            .text(box),
            size: CGSize(width: width, height: height),
            onPage: pageIdx,
            at: onPage,
            actionName: "粘贴文本"
        )
        return true
    }

    // MARK: Typing in a text box

    /// Puts a text view over the selected text box. The page keeps the old text until typing ends.
    func editText() {
        guard textView == nil, !isLocked, !document.isReadOnly, let selection = session.selection,
              let (slot, item) = selectedItem(), let box = item.text else { return }
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        let view = UITextView()
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.text = box.string
        view.delegate = self
        view.accessibilityIdentifier = "page.text.editor"
        view.accessibilityLabel = String(localized: "Text box")
        checkTap.delegate = self
        checkTap.cancelsTouchesInView = false
        checkTap.delaysTouchesEnded = false
        view.addGestureRecognizer(checkTap)
        slot.addSubview(view)
        textView = view
        syncUnifiedPencilCaptureState()
        typing = selection
        typed = box
        typedTicks = [(box.string, box.checked)]
        let markers = TextMarkersView()
        slot.insertSubview(markers, belowSubview: view)
        typingMarkers = markers
        slot.itemViews[item.id]?.isHidden = true
        selectionView?.isEditing = true
        session.isEditingText = true
        layoutTextEditor()
        view.becomeFirstResponder()
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
    }

    /// The box as it would be saved now: what has been typed, as tall as that needs.
    private func liveTextItem() -> (slot: PageSlotView, item: PageItem)? {
        guard let textView, let (slot, item) = selectedItem(), var box = item.text else { return nil }
        box.string = textView.text
        box.checked = typed?.checked ?? box.checked
        var live = item
        live.content = .text(box)
        return (slot, live.fittedToText(typed: true))
    }

    private func layoutTextEditor() {
        guard let textView, let (slot, item) = liveTextItem(), let box = item.text else { return }
        let onDark = slot.page.isDark(night: night)
        styleTextEditor(textView, box: box, onDark: onDark)
        textView.placeTurned(bounds: CGRect(x: 0, y: 0, width: item.size.width * bakedScale, height: item.size.height * bakedScale),
                             center: CGPoint(x: item.center.x * bakedScale, y: item.center.y * bakedScale),
                             transform: CGAffineTransform(rotationAngle: item.rotation))
        selectionView?.show(item)
        slot.bringSubviewToFront(textView)
        textView.accessibilityCustomActions = box.list == .check ? typedTickActions(box) : nil
        if let typingMarkers {
            typingMarkers.placeTurned(bounds: textView.bounds, center: textView.center, transform: textView.transform)
            typingMarkers.show(box.list == nil ? nil : box, onDark: onDark, scale: bakedScale)
            slot.insertSubview(typingMarkers, belowSubview: textView)
        }
    }

    /// Sets the words being typed as they are drawn on the page. Not while a word is still being composed, which a
    /// change of style would end.
    private func styleTextEditor(_ textView: UITextView, box: TextBox, onDark: Bool) {
        guard textView.markedTextRange == nil else { return }
        let styled = box.editingText(scale: bakedScale, onDark: onDark), storage = textView.textStorage
        guard storage.string == styled.string, !storage.isEqual(to: styled) || storage.length == 0 else { return }
        storage.beginEditing()
        styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
            storage.setAttributes(attributes, range: range)
        }
        storage.endEditing()
        let caret = textView.selectedRange.location, text = storage.string as NSString
        textView.typingAttributes = caret > 0 && caret <= text.length && text.character(at: caret - 1) != 10
            ? storage.attributes(at: caret - 1, effectiveRange: nil) : box.typingAttributes(scale: bakedScale, onDark: onDark)
    }

    /// An edit across several ranges is left to the text view; its ticks are worked out from before and after.
    func textView(_ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText text: String) -> Bool {
        guard ranges.count == 1, let range = ranges.first?.rangeValue else {
            pendingEdit = nil
            return true
        }
        return self.textView(textView, shouldChangeTextIn: range, replacementText: text)
    }

    /// Notes each edit so ticks follow their lines exactly. Pasted line breaks of any kind come in as returns.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = (textView.text ?? "") as NSString
        let undoing = textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true
        let breaks = !undoing && textView.markedTextRange == nil && text.unicodeScalars.contains { $0 == "\r" || $0 == "\u{2029}" }
        let clean = breaks ? text.replacingOccurrences(of: "\\r\\n?|\\u2029", with: "\n", options: .regularExpression) : text
        let known = NSMaxRange(range) <= current.length && typed.map { current.isEqual(to: $0.string) } == true
        pendingEdit = known ? (range: range, text: clean, result: current.replacingCharacters(in: range, with: clean)) : nil
        guard breaks, let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length), let span = textView.textRange(from: start, to: end) else { return true }
        textView.replace(span, withText: clean)
        if let typed, !((textView.text ?? "") as NSString).isEqual(to: typed.string) { textViewDidChange(textView) }
        pendingEdit = nil
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        let text = textView.text ?? ""
        let undoing = textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true
        if undoing, let ticks = typedTicks.last(where: { $0.text == text })?.ticks {
            typed?.string = text
            typed?.checked = ticks
        } else if let edit = pendingEdit, (text as NSString).isEqual(to: edit.result) {
            typed?.replaceCharacters(in: edit.range, with: edit.text)
        } else {
            typed?.carryChecks(to: text)
        }
        pendingEdit = nil
        if let typed {
            typedTicks.append((typed.string, typed.checked))
            if typedTicks.count > 200 { typedTicks.removeFirst() }
        }
        layoutTextEditor()
        revealTextEditor()
    }

    /// The line of the checklist being typed in whose box is at a point in its text view. Its words start where the box's
    /// room ends, so a tap on them only places the caret.
    private func typedCheckbox(at point: CGPoint) -> Int? {
        guard bakedScale > 0, let (_, item) = liveTextItem(), let box = item.text, box.list == .check else { return nil }
        return box.checkbox(at: CGPoint(x: point.x / bakedScale, y: point.y / bakedScale), width: item.size.width, reach: 0, typed: true)
    }

    /// Only a touch on a box of the checklist being typed in is a tick; every other touch is the text view's.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 便签内部触控与手写（含拖移顶栏、卷边揭开、缩放手柄与内置 PKCanvasView）全部交由便签本身处理，底页手势一律让行！
        if isTouchInsideStickyNote(touch) && gestureRecognizer !== pencilHoverRecognizer && gestureRecognizer !== laserGesture {
            return false
        }
        if gestureRecognizer === unifiedNativeDrawingGuard {
            guard shouldUseUnifiedPenEngine else { return false }
            if let zoomPanel, zoomPanel.point(inside: touch.location(in: zoomPanel), with: nil) { return false }
            return true
        }
        if gestureRecognizer === unifiedPencilCapture {
            guard shouldUseUnifiedPenEngine else { return false }
            if let zoomPanel, zoomPanel.point(inside: touch.location(in: zoomPanel), with: nil) { return false }
            if let zoomTarget, !zoomTarget.isHidden, zoomTarget.point(inside: touch.location(in: zoomTarget), with: nil) { return false }
            if let selectionView, selectionView.point(inside: touch.location(in: selectionView), with: nil) { return false }
            if let cropView, cropView.point(inside: touch.location(in: cropView), with: nil) { return false }
            if textView != nil { return false }
            let ptInScroll = touch.location(in: scrollView)
            // 记忆胶带轻点切换掀开/盖回：绝不落墨点
            if item(at: ptInScroll, tapeOnly: true) != nil { return false }
            // .anyInput 模式下手指落在链接或待办复选框上时让行给点击交互
            if touch.type == .direct, let hit = item(at: ptInScroll) {
                if item(hit)?.link != nil || checklistLine(hit, at: ptInScroll) != nil {
                    return false
                }
            }
            if directlyEditingShape, !holdsInk, let overlay = inkLasso, bakedScale > 0 {
                let ptInOverlay = touch.location(in: overlay)
                let local = CGPoint(x: ptInOverlay.x / bakedScale, y: ptInOverlay.y / bakedScale)
                if isOnInkSelection(local) || overlay.shapeTab(at: local) != nil || overlay.handle(at: local) != nil {
                    return false
                }
            }
            let ptInView = touch.location(in: view)
            return unifiedTargetPage(forViewportPoint: ptInView) != nil
        }
        if gestureRecognizer === lassoPan || gestureRecognizer === lassoDrag { return lassoTakes(touch, for: gestureRecognizer) }
        if gestureRecognizer === inkGrip || gestureRecognizer === lassoTap {
            // A touch on a handle is the handle's alone, and a tap there does nothing.
            let onHandle = !holdsInk && !scrollView.isZooming && isOnInkHandle(touch)
            if gestureRecognizer === inkGrip { inkGripIsFinger = touch.type != .pencil }
            if onHandle != (gestureRecognizer === inkGrip) { return false }
        }
        if gestureRecognizer === lassoTap { lassoTapDraws = touch.type == .pencil || fingersDraw }
        if gestureRecognizer === itemHold {
            itemHoldIsFinger = touch.type == .direct
            if directlyEditingShape, !holdsInk, let overlay = inkLasso, let touched = touch.view,
               !touched.isDescendant(of: overlay), touched !== overlay {
                clearInkSelection()
            }
        }
        // Only fingers that land while ink is held, and only once the scroll view can no longer scroll for them.
        if gestureRecognizer === heldScroll { return lassoMoveOrigin != nil && scrollView.panGestureRecognizer.state == .failed }
        return gestureRecognizer !== checkTap || typedCheckbox(at: touch.location(in: textView)) != nil
    }

    @objc private func tappedTypedCheckbox(_ gesture: UITapGestureRecognizer) {
        guard let line = typedCheckbox(at: gesture.location(in: textView)) else { return }
        tickTyped(line: line)
    }

    /// Ticks a line of the checklist being typed in, or takes its tick off. It is saved with what was typed.
    @discardableResult
    private func tickTyped(line: Int) -> Bool {
        guard textView != nil, !isLocked, !document.isReadOnly, liveTextItem()?.item.text?.list == .check, var box = typed else { return false }
        box.toggleCheck(line: line)
        typed = box
        typedTicks = [(box.string, box.checked)]
        layoutTextEditor()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }

    /// VoiceOver's Tick and Untick for each item of the checklist being typed in, as the box offers them on the page.
    private func typedTickActions(_ box: TextBox) -> [UIAccessibilityCustomAction] {
        box.lines.enumerated().filter { TextBox.isItem($0.element) }.map { line, text in
            let name = box.checked.contains(line) ? String(localized: "Untick \(text)") : String(localized: "Tick \(text)")
            return UIAccessibilityCustomAction(name: name) { [weak self] _ in self?.tickTyped(line: line) ?? false }
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        endTextEditing()
    }

    @objc private func finishTyping() { endTextEditing() }

    /// Saves what was typed as one undo step, a new box's Add included. A box left empty is taken off the page.
    private func endTextEditing() {
        guard let textView, let typing else { return }
        let string = textView.text ?? "", checked = typed?.checked, kept = session.selection
        discardTextEditor()
        if !isModalShowing, !suppressAutoFirstResponder { anchor.becomeFirstResponder() }
        let isNew = document.undoManager.canUndo && document.undoManager.undoActionName == EditorSession.addTextAction && item(typing)?.text?.string.isEmpty == true
        let added = isNew ? document.pages.first(where: { $0.id == typing.pageID })?.items : nil
        if isNew { document.undoManager.undo() }
        if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !isNew {
                document.updateItems(onPage: typing.pageID, actionName: String(localized: "Delete")) { $0.removeAll { $0.id == typing.itemID } }
            }
        } else {
            document.updateItems(onPage: typing.pageID, actionName: isNew ? EditorSession.addTextAction : String(localized: "Edit Text")) { items in
                if let added { items = added }
                guard let index = items.firstIndex(where: { $0.id == typing.itemID }), var box = items[index].text else { return }
                let before = box
                box.string = string
                box.checked = checked ?? box.checked
                items[index].content = .text(box)
                if box != before { items[index].raw["agenda"] = nil }
                items[index] = items[index].fittedToText()
            }
            if isNew, kept == typing, session.selection != kept { select(kept) }
        }
    }

    private func discardTextEditor() {
        guard let textView else { return }
        self.textView = nil
        textView.delegate = nil
        textView.removeGestureRecognizer(checkTap)
        textView.removeFromSuperview()
        typingMarkers?.removeFromSuperview()
        typingMarkers = nil
        if let typing { slots[typing.pageID]?.itemViews[typing.itemID]?.isHidden = false }
        typing = nil
        typed = nil
        pendingEdit = nil
        typedTicks = []
        selectionView?.isEditing = false
        // The outline was round the box as the editor held it, and a formula is typed taller or shorter than it is set.
        if let item = selectedItem()?.item { selectionView?.show(item) }
        if session.isEditingText { session.isEditingText = false }
        syncUnifiedPencilCaptureState()
        updateInsets()
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue, let window = view.window else { return }
        let covered = view.convert(frame, from: window.screen.coordinateSpace).intersection(view.bounds)
        keyboardOverlap = covered.isNull ? 0 : max(0, view.bounds.maxY - covered.minY)
        if isFinding { updateInsets() }
        guard textView != nil else { return }
        updateInsets()
        revealTextEditor()
    }

    /// What the keyboard and the type strip on it take of the view's foot while a box is typed in.
    private var typingObscured: CGFloat {
        let strip = session.typeStripHeight
        return strip > 0 ? max(strip, keyboardOverlap + TypeStrip.height) : keyboardOverlap
    }

    /// The type strip came, went or moved: the words being typed keep clear of it.
    private func watchTypeStrip() {
        withObservationTracking { _ = session.typeStripHeight } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchTypeStrip()
                guard self.textView != nil else { return }
                self.updateInsets()
                self.revealTextEditor()
            }
        }
    }

    /// Shows the box being typed in, or the line the caret is on where the box is too tall to show whole.
    private func revealTextEditor() {
        guard let textView, let slot = textView.superview else { return }
        var rect = scrollView.convert(textView.frame, from: slot)
        let inset = scrollView.contentInset, margin: CGFloat = 24
        if rect.height + margin * 2 > scrollView.bounds.height - inset.top - inset.bottom, let caret = textView.selectedTextRange?.end {
            rect = scrollView.convert(textView.caretRect(for: caret), from: textView)
        }
        scrollView.scrollRectToVisible(rect.insetBy(dx: 0, dy: -margin), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: Dropping and pasting pictures

    /// Whether the pages take ink and pictures now: not while the notebook is read-only or the pages are locked.
    private var canDraw: Bool { !document.isReadOnly && !isLocked }
    private var canHandwriteOnCanvas: Bool { canDraw && paperInteractiveToolMode == .none }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        canDraw && session.canLoadObjects(ofClass: UIImage.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: canDraw ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let local = contentView.convert(session.location(in: view), from: view)
        guard effectiveScale > 0, let index = layout.frames.indices.first(where: {
            !layout.frames[$0].isEmpty && layout.frames[$0].insetBy(dx: -PageStackLayout.margin, dy: -PageStackLayout.margin / 2).contains(CGPoint(x: local.x / bakedScale, y: local.y / bakedScale))
        }) else { return }
        let frame = layout.frames[index]
        // Dropped on a whiteboard's card, a picture goes to the middle of what the board shows once it opens.
        let point = layout.isLaidOut(index, in: pages)
            ? CGPoint(x: min(max(local.x / bakedScale - frame.minX, 0), frame.width), y: min(max(local.y / bakedScale - frame.minY, 0), frame.height)) : nil
        session.loadObjects(ofClass: UIImage.self) { [weak self] objects in
            self?.place(objects.compactMap { $0 as? UIImage }, onPage: index, at: point)
        }
    }

    private func place(_ images: [UIImage], onPage index: Int?, at point: CGPoint?) {
        let editor = session
        document.perform {
            for image in images { try? await editor.addPicture(image, onPage: index, at: point) }
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return !isModalShowing && (canPasteInk || canDraw && UIPasteboard.general.hasImages) }
        if action == #selector(copy(_:)) { return (textSelection != nil || !inkSelection.isEmpty) && !isModalShowing }
        if action == #selector(cut(_:)) { return !inkSelection.isEmpty && !document.isReadOnly && !isModalShowing }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        if !inkSelection.isEmpty { return copyInkSelection() }
        guard let text = textSelection?.selection.text else { return }
        UIPasteboard.general.string = text
        AccessibilityNotification.Announcement(String(localized: "Copied")).post()
    }

    override func cut(_ sender: Any?) { cutInkSelection() }

    /// Copied ink comes with a picture of itself for other apps; here it is pasted as ink.
    override func paste(_ sender: Any?) {
        if pasteInk() { return }
        guard canDraw, let images = UIPasteboard.general.images, !images.isEmpty else { return }
        place(images, onPage: nil, at: nil)
    }

    @objc private func deleteSelectedItem() {
        if session.selection != nil { session.deleteSelection() } else { deleteInkSelection() }
    }

    @objc private func clearSelection() {
        if session.selection != nil { select(nil) } else { clearInkSelection() }
    }

    /// What's showing of a page, in page points; the whole page when none of it is.
    func visibleRect(ofPage index: Int) -> CGRect? {
        guard layout.isLaidOut(index, in: pages), effectiveScale > 0 else { return nil }
        let frame = layout.frames[index]
        let area = readableArea
        let visible = CGRect(x: (scrollView.contentOffset.x + area.minX) / effectiveScale, y: (scrollView.contentOffset.y + area.minY) / effectiveScale,
                             width: area.width / effectiveScale, height: area.height / effectiveScale).intersection(frame)
        guard !visible.isNull, !visible.isEmpty else { return CGRect(origin: .zero, size: frame.size) }
        return visible.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// The middle of what's showing of a page, in page points: where a new picture or sticker lands.
    func visibleCenter(ofPage index: Int) -> CGPoint? {
        visibleRect(ofPage: index).map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    private static func changedIDs(_ updated: [SlotKey], _ current: [SlotKey]) -> Set<UUID> {
        let before = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = Set(current.map(\.id)).subtracting(updated.map(\.id))
        for key in updated where before[key.id] != key { changed.insert(key.id) }
        return changed
    }

    /// What takes a deleted page's place: the nearest page after it that stays, else the nearest before it.
    private func survivor(replacing id: UUID, in updated: [NotebookPage]) -> UUID? {
        let kept = Set(updated.map(\.id))
        guard !kept.contains(id), let old = index(of: id) else { return nil }
        return pages[(old + 1)...].first { kept.contains($0.id) }?.id ?? pages[..<old].last { kept.contains($0.id) }?.id ?? updated.first?.id
    }

    private func relayout(_ updated: [NotebookPage], changed: Set<UUID>) {
        cancelEndPull()
        let anchorID = pages.indices.contains(currentPage) ? pages[currentPage].id : nil
        let successorID = anchorID.flatMap { survivor(replacing: $0, in: updated) }
        let anchorOffset = anchorID.flatMap { id in index(of: id).map { scrollView.contentOffset.y - layout.frames[$0].minY * effectiveScale } }
        let pendingID = pendingPage.flatMap { pages.indices.contains($0) ? pages[$0].id : nil }
        let wasSolo = layout.solo
        pages = updated
        // A page held current follows itself to its new place, and is let go if it was deleted.
        pendingPage = pendingID.flatMap(index(of:))
        if let wasSolo, soloID.flatMap(index(of:)) == nil {
            // The open whiteboard was deleted: the page that took its place is shown.
            arrange(solo: nil)
            bake(zoom: stackZoom)
            if pages.isEmpty { return updateWindow(force: true) }
            return session.go(to: successorID.flatMap(index(of:)) ?? min(wasSolo, pages.count - 1), animated: false)
        }
        // The page shown on its own that was deleted gives way to the one that takes its place.
        if let wasSingle = layout.single, singleID.flatMap(index(of:)) == nil, !pages.isEmpty { singleID = successorID ?? pages[min(wasSingle, pages.count - 1)].id }
        rebuildLayout()
        for id in changed where slots[id] != nil { removeSlot(id) }
        for (id, slot) in slots {
            guard let index = index(of: id) else { removeSlot(id); continue }
            position(slot, at: index)
            nameCanvas(slot.canvas, for: pages[index], at: index)
            nameCard(in: slot, at: index)
        }
        if layout.single != nil {
            // The page shown alone sets the width it is fitted to.
            measure()
            bake(zoom: zoom)
        } else {
            contentView.frame = CGRect(x: 0, y: 0, width: layout.size.width * effectiveScale, height: layout.size.height * effectiveScale)
            scrollView.contentSize = contentView.frame.size
        }
        if let anchorID, let index = index(of: anchorID), let anchorOffset {
            scrollView.contentOffset = clamped(CGPoint(x: scrollView.contentOffset.x, y: layout.frames[index].minY * effectiveScale + anchorOffset))
        } else {
            scrollView.contentOffset = clamped(scrollView.contentOffset)
        }
        updateInsets()
        updateWindow(force: true)
        if !inkSelection.isEmpty { setInkSelection(inkSelection.filter { index(of: $0.key) != nil }, turn: inkTurn) }
        if layout.single == nil, let target = successorID.flatMap(index(of:)) {
            // Not scrollToPage, which opens a whiteboard: one that takes a deleted page's place stays a card.
            pendingPage = nil
            scrollView.setContentOffset(clamped(CGPoint(x: scrollView.contentOffset.x, y: pageTopOffset(target))), animated: false)
            updateWindow()
            session.pageDidChange(target)
        }
        if let pendingPage { session.pageDidChange(pendingPage) }
    }

    // MARK: Whiteboards

    private func measure() {
        let bounds = view.bounds
        // A tap on the status bar would send a board to its far corner, and its scroll bars would say nothing.
        updateTopTap()
        scrollView.showsVerticalScrollIndicator = !isSolo
        scrollView.showsHorizontalScrollIndicator = !isSolo
        // A page on its own gives sideways, so a swipe past its edge can turn it. The stack gives at its foot, so a
        // pull past the last page can add one even when every page fits.
        scrollView.alwaysBounceHorizontal = layout.single != nil
        scrollView.alwaysBounceVertical = layout.alone == nil && !Device.isMac
        fitScale = fitScale(forWidth: bounds.width)
        minimumZoom = isSolo ? Whiteboard.minimumZoom : smallestZoom
    }

    private func fitScale(forWidth width: CGFloat) -> CGFloat {
        width / (isSolo ? PageStackLayout.sheetWidth(pages) + PageStackLayout.margin * 2 : layout.size.width)
    }

    /// The zoom the tallest page fits the view's height at, if that is below 1.
    private var smallestZoom: CGFloat {
        let tallest = layout.frames.map(\.height).max() ?? 1
        return min(1, view.bounds.height / (tallest + PageStackLayout.margin * 2) / fitScale)
    }

    /// The point of the open whiteboard in the middle of what can be read.
    private func boardMiddle(of size: CGSize? = nil) -> CGPoint {
        var area = pageArea
        if let size {
            area.size.width += size.width - view.bounds.width
            area.size.height += size.height - view.bounds.height
        }
        guard effectiveScale > 0 else { return Whiteboard.center }
        return CGPoint(x: (scrollView.contentOffset.x + area.midX) / effectiveScale, y: (scrollView.contentOffset.y + area.midY) / effectiveScale)
    }

    private func center(on point: CGPoint, in area: CGRect? = nil) {
        let area = area ?? pageArea
        scrollView.contentOffset = clamped(CGPoint(x: point.x * effectiveScale - area.midX, y: point.y * effectiveScale - area.midY))
    }

    /// What stands in for the whole of a whiteboard: its ink and what is placed on it, with room round them.
    private func boardFrame(_ index: Int) -> CGRect {
        Whiteboard.frame(of: pages[index], ink: document.loadedInk(pages[index].id) ?? PKDrawing())
    }

    /// The part of the stack a presented page takes up.
    private func presentedFrame(_ index: Int) -> CGRect {
        layout.solo == index ? boardFrame(index) : layout.frames[index]
    }

    /// Keeps where the open whiteboard was left, or the zoom the pages were at, for coming back to.
    private func rememberView(evenPresenting: Bool = false) {
        guard lastBounds != .zero, effectiveScale > 0, evenPresenting || !isPresenting else { return }
        if let soloID { boardViews[soloID] = (boardMiddle(), zoom) } else { stackZoom = zoom }
    }

    /// Lays out one whiteboard alone, or the stack of pages again. Whatever was on show is built afresh.
    private func arrange(solo id: UUID?) {
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        resizeSettle?.cancel()
        resizeSettle = nil
        heldPlace = nil
        heldBoardMiddle = nil
        cancelEndPull()
        rememberView()
        if zoomPanel != nil {
            closeZoomWindow()
            session.zoomWindowDidClose()
        }
        select(nil)
        clearInkSelection()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        if lastBounds != .zero, view.window != nil {
            Motion.crossFade(scrollView.layer)
        }
        for slot in Array(slots.keys) { removeSlot(slot) }
        soloID = id
        rebuildLayout()
        canvasWindow = nil
        pendingPage = nil
        if lastBounds != .zero { measure() }
    }

    private func openBoard(_ index: Int) {
        pendingPage = nil
        guard soloID != pages[index].id else { return }
        arrange(solo: pages[index].id)
        guard lastBounds != .zero else { return }
        placeBoard()
        updateWindow(force: true)
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func closeBoard() {
        guard soloID != nil else { return }
        arrange(solo: nil)
        if lastBounds != .zero { bake(zoom: stackZoom) }
    }

    /// Shows a page among the others, or on its own if it is a whiteboard or the flow is single, without choosing where in it to look.
    private func bring(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        if pages[index].isBoard {
            openBoard(index)
        } else if isSolo || layout.single.map({ $0 != index }) ?? false {
            scrollToPage(index, animated: false)
        }
    }

    /// Where an opened whiteboard starts: where it was left, or on everything that is on it, or its middle while it is empty.
    private func placeBoard() {
        guard let id = soloID, let index = layout.solo else { return }
        if let left = boardViews[id] {
            bake(zoom: left.zoom)
            return center(on: left.center)
        }
        bake(zoom: 1)
        if let ink = document.loadedInk(id) { return showContent(of: index, ink: ink) }
        // A board opened for the first time shows what is on it, or its middle, clear of the tool tray.
        center(on: Whiteboard.contentBounds(of: pages[index], ink: PKDrawing()).map { CGPoint(x: $0.midX, y: $0.midY) } ?? Whiteboard.center, in: readableArea)
        let placed = scrollView.contentOffset
        Task { [weak self] in
            guard let self else { return }
            let ink = await document.ink(id)
            guard soloID == id, zoom == 1, scrollView.contentOffset == placed, !isPresenting, let index = self.index(of: id) else { return }
            showContent(of: index, ink: ink)
            updateWindow(force: true)
        }
    }

    private func showContent(of index: Int, ink: PKDrawing) {
        let area = readableArea
        guard Whiteboard.contentBounds(of: pages[index], ink: ink) != nil else { return center(on: Whiteboard.center, in: area) }
        let frame = Whiteboard.frame(of: pages[index], ink: ink)
        let fits = min(area.width / (frame.width * fitScale), area.height / (frame.height * fitScale))
        bake(zoom: min(max(fits, minimumZoom), 1))
        center(on: CGPoint(x: frame.midX, y: frame.midY), in: area)
    }

    private func canvasLabel(_ page: NotebookPage, number: Int) -> String {
        page.isBoard ? String(localized: "Whiteboard, page \(number), handwriting") : DailyJournal.canvasLabel(page: number, day: page.day)
    }

    private func nameCanvas(_ canvas: PageCanvasView?, for page: NotebookPage, at index: Int) {
        canvas?.accessibilityLabel = canvasLabel(page, number: index + 1)
        canvas?.accessibilityIdentifier = "page.canvas.\(index + 1)"
    }

    private func nameCard(in slot: PageSlotView, at index: Int) {
        slot.card?.accessibilityLabel = String(localized: "Whiteboard, page \(index + 1)")
        slot.card?.accessibilityIdentifier = "page.board.\(index + 1)"
    }

    /// Draws what is on a whiteboard onto its card, off the main thread, when it has changed.
    private func drawCard(in slot: PageSlotView) {
        guard let card = slot.card else { return }
        let page = slot.page, id = page.id, assets = document.package.assetsDirectory, titles = linkTitles
        let width = min(max(slot.bounds.width, 320), 1100), scale = max(traitCollection.displayScale, 1), night = slot.night
        Task { [weak self, weak card] in
            guard let self else { return }
            let ink = await document.ink(id), even = EvenHighlights.isOn
            let key = "\(page.appearanceKey)-\(NotebookFind.fingerprint(ink))-\(even)"
            guard let card, card.shownKey != key else { return }
            card.shownKey = key
            let image = await Task.detached(priority: .userInitiated) {
                PageRenderer.image(of: page, ink: ink, assets: assets, width: width, scale: scale, links: titles, night: night, evenHighlights: even)
            }.value
            if card.shownKey == key { card.image = image }
        }
    }

    // MARK: EditorCanvasControlling

    func place() -> EditorPlace? {
        guard isViewLoaded, lastBounds != .zero, !isPresenting, effectiveScale > 0, !pages.isEmpty else { return nil }
        let size = view.bounds.size, zoom = effectiveScale / fitScale(forWidth: size.width)
        var boards = boardViews.mapValues { EditorPlace.Board(middle: $0.center, zoom: $0.zoom) }
        if let soloID, isSolo {
            let middle = boardMiddle(), area = pageArea
            boards[soloID] = EditorPlace.Board(middle: middle, zoom: zoom)
            return EditorPlace(pageID: soloID, point: middle, share: CGPoint(x: area.midX / size.width, y: area.midY / size.height),
                               zoom: zoom, isBoardOpen: true, stackZoom: stackZoom, boards: boards)
        }
        let reader = readersPlace(in: size), index = reader.pageTop ?? layout.pageIndex(atY: reader.point.y)
        guard layout.frames.indices.contains(index), pages.indices.contains(index) else { return nil }
        let frame = layout.frames[index]
        return EditorPlace(pageID: pages[index].id, point: CGPoint(x: reader.point.x - frame.minX, y: reader.point.y - frame.minY),
                           share: reader.share, zoom: zoom, isAtPageTop: reader.pageTop != nil, stackZoom: zoom, boards: boards)
    }

    /// The tool tray came or went: the pages make room for it, and "System Setting" is read again.
    func toolTrayDidChange() {
        setDrawingPolicy(drawingPolicy)
        updateShapeOverlay()
        updateInteractiveToolOverlay()
        updateInkLasso()
        layoutZoomPanel()
        updateInsets()
        if !isModalShowing, !suppressAutoFirstResponder, textView == nil { anchor.becomeFirstResponder() }
    }

    func setModalShowing(_ showing: Bool) {
        guard showing != isModalShowing else { return }
        isModalShowing = showing
        if showing {
            cancelUnifiedStroke()
            finishEndingBarrelEraserIfNeeded(force: true)
            pencilBarrel.cancel()
            session.dish = nil
        }
        syncUnifiedPencilCaptureState()
        if !showing, !suppressAutoFirstResponder, textView == nil { anchor.becomeFirstResponder() }
    }

    func reclaimKeys() {
        guard !suppressAutoFirstResponder, textView == nil, view.window?.firstResponderInside == nil else { return }
        anchor.becomeFirstResponder()
    }

    func setDrawingPolicy(_ policy: PKCanvasViewDrawingPolicy) {
        drawingPolicy = policy
        let effective = effectivePolicy
        for canvas in allCanvases + pool where canvas.drawingPolicy != effective { canvas.drawingPolicy = effective }
        syncAllStickyNoteTools()
        updateScrollTouches()
        syncUnifiedPencilCaptureState()
    }

    private var drawingPolicy: PKCanvasViewDrawingPolicy = .default

    /// "System Setting" follows the system's Only Draw with Apple Pencil switch while the tools are out, and leaves
    /// drawing to the Pencil while they are put away. PencilKit only does this for its own tool picker.
    private var effectivePolicy: PKCanvasViewDrawingPolicy {
        switch drawingPolicy {
        case .anyInput, .pencilOnly: drawingPolicy
        default: session.showsToolTray && !UIPencilInteraction.prefersPencilOnlyDrawing ? .anyInput : .pencilOnly
        }
    }

    /// When a finger can draw, scrolling takes two.
    /// 套索工具下画套索仅响应 Apple Pencil（除非启用 `-uiTestingAllowDirectLassoDraw`），单指滑动始终顺畅滚屏不误触套索。
    private func updateScrollTouches() {
        let isLassoActive = isSelectingInk || toolbox.choice == .lasso
        let fingersDraw = switch effectivePolicy {
        case _ where isPresenting || isLaserToolActive: fingersPoint
        case _ where isLassoActive: allowDirectLassoDrawForTesting
        case _ where textOverlay != nil: true
        case _ where document.isReadOnly || replay != nil || isFinding: false
        case .anyInput: true
        default: false
        }
        self.fingersDraw = fingersDraw
        scrollView.panGestureRecognizer.minimumNumberOfTouches = fingersDraw ? 2 : 1
        heldScroll.minimumNumberOfTouches = fingersDraw ? 2 : 1
        // A shape is drawn by whatever draws.
        let activeDrawTouches = [NSNumber(value: UITouch.TouchType.pencil.rawValue)] + (effectivePolicy == .anyInput ? Self.scrollTouchTypes : [])
        shapePan.allowedTouchTypes = activeDrawTouches
        interactiveTapePan.allowedTouchTypes = activeDrawTouches
        let pencil = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        laserGesture.allowedTouchTypes = fingersPoint ? Self.scrollTouchTypes + [pencil] : [pencil]
        unifiedPencilCapture.allowsFingerInput = (effectivePolicy == .anyInput)
    }

    /// A finger dragged with a pen in hand: the first time, the editor says why nothing was drawn where only the Pencil
    /// draws, or on an iPhone, where it drew, how to scroll.
    private func fingerDragged() {
        guard session.mode == .writing || session.mode == .focus, !isLocked, !document.isReadOnly, session.selection == nil, cropView == nil,
              textView == nil, zoomTarget == nil, !toolbox.isRulerActive, FingerDrawHint.isAllowed else { return }
        if FingerDrawHint.take(input: session.drawingInput, penInHand: toolbox.pen != nil) {
            document.noteOnlyPencilDraws()
        } else if FingerDrawHint.takeScroll(fingersDraw: fingersDraw, isPhone: Device.isPhone, penInHand: toolbox.pen != nil) {
            document.noteTwoFingersScroll()
        }
    }

    /// This editor's pane was touched while another had the keyboard: key commands and undo come here now.
    func paneBecameActive() {
        if !suppressAutoFirstResponder, textView == nil, !isModalShowing { anchor.becomeFirstResponder() }
    }

    // MARK: Drawing shapes

    /// The overlay lies over the pages while a shape is picked and the tray is out; the canvases under it see no drags.
    private func updateShapeOverlay() {
        let wanted = toolbox.shape != nil && session.showsToolTray && !document.isReadOnly
        guard isViewLoaded, wanted != (shapeOverlay != nil) else { return }
        shapeDrag = nil
        guard wanted else {
            shapeOverlay?.removeFromSuperview()
            shapeOverlay = nil
            return
        }
        select(nil)
        let overlay = ShapeOverlay(frame: contentView.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.passesThrough = { [weak self, weak overlay] point in
            guard let self, let overlay else { return false }
            return ([selectionView, cropView] as [UIView?]).contains { view in view.map { $0.point(inside: overlay.convert(point, to: $0), with: nil) } ?? false }
        }
        overlay.addGestureRecognizer(shapePan)
        contentView.addSubview(overlay)
        for above in [inkLasso, interactiveToolOverlay, textOverlay, zoomTarget] as [UIView?] { if let above { contentView.bringSubviewToFront(above) } }
        shapeOverlay = overlay
    }

    // MARK: Interactive Study Tape / TextBox / StickyNote placement overlay (1:1 parity with HTML workspace)

    private func updateInteractiveToolOverlay() {
        let wanted = paperInteractiveToolMode != .none && !isLocked && !document.isReadOnly
        guard isViewLoaded else { return }
        if !wanted {
            tapeDragState = nil
            interactiveToolOverlay?.clearPreview()
            interactiveToolOverlay?.removeFromSuperview()
            interactiveToolOverlay = nil
            return
        }
        let overlay: PaperInteractiveToolOverlay
        if let existing = interactiveToolOverlay {
            overlay = existing
            overlay.frame = contentView.bounds
        } else {
            let created = PaperInteractiveToolOverlay(frame: contentView.bounds)
            created.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            created.passesThrough = { [weak self, weak created] point in
                guard let self, let created else { return false }
                let stickyNotes = self.slots.values.flatMap { $0.stickyNoteViews.values }.filter { !$0.isHidden && $0.alpha > 0.01 }
                let cards = self.slots.values.map { $0.card as UIView? }
                let above: [UIView?] = [self.selectionView, self.cropView, self.textView] + cards + stickyNotes
                if above.contains(where: { view in view.map { $0.point(inside: created.convert(point, to: $0), with: nil) } ?? false }) {
                    return true
                }
                return false
            }
            interactiveTapePan.delegate = self
            interactivePlacementTap.delegate = self
            created.addGestureRecognizer(interactiveTapePan)
            created.addGestureRecognizer(interactivePlacementTap)
            contentView.addSubview(created)
            interactiveToolOverlay = created
            overlay = created
        }
        overlay.scale = bakedScale
        interactiveTapePan.isEnabled = (paperInteractiveToolMode == .tape)
        interactivePlacementTap.isEnabled = (paperInteractiveToolMode == .text || paperInteractiveToolMode == .stickyNote)
        updateScrollTouches()
        for above in [inkLasso, textOverlay, zoomTarget] as [UIView?] {
            if let above { contentView.bringSubviewToFront(above) }
        }
    }

    private func resolvedTapeSegment(
        startOnPage: CGPoint,
        currentStackPoint: CGPoint,
        pageSize: CGSize
    ) -> (center: CGPoint, length: CGFloat, rotation: CGFloat) {
        let clampedEnd = CGPoint(
            x: min(max(currentStackPoint.x, 0), pageSize.width),
            y: min(max(currentStackPoint.y, 0), pageSize.height)
        )
        let dx = clampedEnd.x - startOnPage.x
        let dy = clampedEnd.y - startOnPage.y
        let rawLen = hypot(dx, dy)
        let rawAngle = atan2(dy, dx)
        let snapThreshold: CGFloat = .pi * 7.0 / 180.0
        let snappedAngle: CGFloat
        if abs(rawAngle) <= snapThreshold || abs(abs(rawAngle) - .pi) <= snapThreshold {
            snappedAngle = 0
        } else {
            snappedAngle = rawAngle
        }
        let mid = CGPoint(
            x: (startOnPage.x + clampedEnd.x) * 0.5,
            y: (startOnPage.y + clampedEnd.y) * 0.5
        )
        return (mid, rawLen, snappedAngle)
    }

    @objc private func handleInteractiveTapePan(_ gesture: GripPan) {
        guard paperInteractiveToolMode == .tape,
              let overlay = interactiveToolOverlay,
              bakedScale > 0,
              !document.isReadOnly else { return }
        let currentStack = stackPoint(gesture)
        switch gesture.state {
        case .began:
            let downInContent = gesture.start(in: contentView)
            let startStack = CGPoint(x: downInContent.x / bakedScale, y: downInContent.y / bakedScale)
            guard let pageIndex = pages.indices.first(where: { idx in
                layout.isLaidOut(idx, in: pages) && layout.frames.indices.contains(idx) && layout.frames[idx].contains(startStack)
            }) else {
                tapeDragState = nil
                return
            }
            let frame = layout.frames[pageIndex]
            let startOnPage = CGPoint(x: startStack.x - frame.minX, y: startStack.y - frame.minY)
            tapeDragState = (pages[pageIndex].id, pageIndex, startOnPage)
            if session.selection != nil { select(nil) }
            fallthrough

        case .changed:
            guard let drag = tapeDragState,
                  pages.indices.contains(drag.pageIndex),
                  layout.frames.indices.contains(drag.pageIndex) else { return }
            let frame = layout.frames[drag.pageIndex]
            let localCurrent = CGPoint(x: currentStack.x - frame.minX, y: currentStack.y - frame.minY)
            let seg = resolvedTapeSegment(startOnPage: drag.startOnPage, currentStackPoint: localCurrent, pageSize: pages[drag.pageIndex].size)
            guard seg.length >= 6 else {
                overlay.clearPreview()
                return
            }
            let bandH = max(16, min(72, activeTapeBandWidth))
            overlay.showTapePreview(
                color: activeTapeColor,
                centerInStack: CGPoint(x: frame.minX + seg.center.x, y: frame.minY + seg.center.y),
                sizeInPagePoints: CGSize(width: max(24, seg.length), height: bandH),
                rotation: seg.rotation
            )

        case .ended:
            overlay.clearPreview()
            defer { tapeDragState = nil }
            guard let drag = tapeDragState,
                  pages.indices.contains(drag.pageIndex),
                  layout.frames.indices.contains(drag.pageIndex) else { return }
            let frame = layout.frames[drag.pageIndex]
            let page = pages[drag.pageIndex]
            let localCurrent = CGPoint(x: currentStack.x - frame.minX, y: currentStack.y - frame.minY)
            let seg = resolvedTapeSegment(startOnPage: drag.startOnPage, currentStackPoint: localCurrent, pageSize: page.size)
            guard seg.length >= 12 else { return }
            let bandH = max(16, min(72, activeTapeBandWidth))
            let tapeItem = PageItem(
                content: .tape(activeTapeColor),
                center: seg.center,
                size: CGSize(width: max(28, seg.length), height: bandH),
                rotation: seg.rotation
            )
            document.updateItems(onPage: drag.pageID, actionName: "添加复习胶带") { items in
                items.append(tapeItem)
            }
            session.refreshUndoState()
            if InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }

        default:
            overlay.clearPreview()
            tapeDragState = nil
        }
    }

    @objc private func handleInteractivePlacementTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended,
              bakedScale > 0,
              !isLocked,
              !document.isReadOnly else { return }
        let mode = paperInteractiveToolMode
        guard mode == .text || mode == .stickyNote else { return }

        let tapInView = gesture.location(in: view)
        let tapInStack = stackPoint(gesture)
        guard let pageIndex = liveVoiceTargetPageIndex(
            forViewportPoint: tapInView,
            fallbackPageIndex: session.currentPage
        ),
              pages.indices.contains(pageIndex),
              layout.frames.indices.contains(pageIndex) else { return }
        let frame = layout.frames[pageIndex]
        let page = pages[pageIndex]
        let onPage = CGPoint(
            x: min(max(tapInStack.x - frame.minX, 24), max(24, page.size.width - 24)),
            y: min(max(tapInStack.y - frame.minY, 20), max(20, page.size.height - 20))
        )

        switch mode {
        case .text:
            // 若点击处已有文本框则直接进入该文本框编辑，否则在点击位置精准新建文本框并聚焦输入
            if let existingText = page.items.reversed().first(where: { $0.text != nil && $0.contains(onPage, slop: 8) }) {
                setPaperInteractiveToolMode(.none)
                select(ItemSelection(pageID: page.id, itemID: existingText.id))
                editText()
                return
            }
            let box = TextBox(string: "")
            let width = min(280, (page.sheetSize.width * 0.6).rounded())
            let height = box.height(width: width)
            let clampedCenter = CGPoint(
                x: min(max(onPage.x, width * 0.5 + 12), max(width * 0.5 + 12, page.size.width - width * 0.5 - 12)),
                y: min(max(onPage.y, height * 0.5 + 12), max(height * 0.5 + 12, page.size.height - height * 0.5 - 12))
            )
            setPaperInteractiveToolMode(.none)
            session.addItem(
                .text(box),
                size: CGSize(width: width, height: height),
                onPage: pageIndex,
                at: clampedCenter,
                actionName: EditorSession.addTextAction
            )
            editText()

        case .stickyNote:
            let defaultW = StickyNoteAnnotation.defaultSize.width * max(effectiveScale, 0.5)
            let defaultH = StickyNoteAnnotation.defaultSize.height * max(effectiveScale, 0.5)
            let targetViewportRect = CGRect(
                x: tapInView.x - min(defaultW * 0.35, 96),
                y: tapInView.y - 18,
                width: defaultW,
                height: defaultH
            )
            _ = createStickyNote(
                inViewportRect: targetViewportRect,
                style: activeStickyNoteToolStyle,
                author: .user
            )
            session.refreshUndoState()
            setPaperInteractiveToolMode(.none)
            session.onInteractivePlacementCompleted?()

        case .none, .tape:
            break
        }
    }

    /// A drag on a page draws the picked shape there in the pen's ink, from where the pen came down to where it is,
    /// kept to the page. Letting go puts it on the page as one undo step.
    @objc private func shapePanned(_ gesture: GripPan) {
        guard let overlay = shapeOverlay, let kind = toolbox.shape, let tool = toolbox.pen?.tool, bakedScale > 0 else { return }
        let point = stackPoint(gesture)
        switch gesture.state {
        case .began:
            let down = gesture.start(in: contentView), start = CGPoint(x: down.x / bakedScale, y: down.y / bakedScale)
            guard let (id, frame) = stackFrames.first(where: { $0.value.contains(start) }), document.loadedInk(id) != nil else {
                shapeDrag = nil
                return
            }
            shapeDrag = (id, CGPoint(x: start.x - frame.minX, y: start.y - frame.minY))
            // As writing does, drawing puts a selected picture down.
            if session.selection != nil { select(nil) }
            fallthrough
        case .changed:
            guard let (shape, frame, _) = draggedShape(kind, to: point, width: tool.width) else { return }
            let points = shape.controlPoints(startingNear: .zero).map { CGPoint(x: ($0.x + frame.minX) * bakedScale, y: ($0.y + frame.minY) * bakedScale) }
            overlay.show(points, color: shapeColor(tool), width: ShapeSnap.drawnWidth(for: tool) * bakedScale)
        case .ended:
            overlay.clear()
            defer { shapeDrag = nil }
            guard let (shape, _, id) = draggedShape(kind, to: point, width: tool.width), let start = shapeDrag?.start, let ink = document.loadedInk(id) else { return }
            let stroke = ShapeSnap.stroke(shape, tool: tool, startingNear: start)
            guard document.updateInk([id: PKDrawing(strokes: ink.strokes + [stroke])], actionName: String(localized: "Draw Shape")) else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            AccessibilityNotification.Announcement(String(localized: "\(kind.title) drawn")).post()
        default:
            overlay.clear()
            shapeDrag = nil
        }
    }

    /// The shape from where the drag began to `point`, in its page's points, with the page's frame in the stack.
    /// Nothing smaller than a tap.
    private func draggedShape(_ kind: ShapeKind, to point: CGPoint, width: CGFloat) -> (SnappedShape, CGRect, UUID)? {
        guard let drag = shapeDrag, let frame = stackFrames[drag.pageID] else { return nil }
        let end = CGPoint(x: min(max(point.x - frame.minX, 0), frame.width), y: min(max(point.y - frame.minY, 0), frame.height))
        guard hypot(end.x - drag.start.x, end.y - drag.start.y) >= 4 else { return nil }
        return (kind.shape(from: drag.start, to: end, width: width), frame, drag.pageID)
    }

    /// The pen's ink as the page shows it: lighter where the page is dark.
    private func shapeColor(_ tool: PKInkingTool) -> UIColor {
        guard let id = shapeDrag?.pageID, let page = pages.first(where: { $0.id == id }), page.inkAppearance(night: night) == .dark else { return tool.color }
        return PKInkingTool.convertColor(tool.color, from: .light, to: .dark)
    }

    // MARK: Selecting ink across pages

    private var stackFrames: [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        for (index, page) in pages.enumerated() where layout.isLaidOut(index, in: pages) { frames[page.id] = layout.frames[index] }
        return frames
    }

    /// The ink a lasso can reach and a drag can land on: the pages that have a canvas, and those holding what is caught.
    private var liveInk: [UUID: PKDrawing] {
        var result: [UUID: PKDrawing] = [:]
        for id in Set(canvases.keys).union(inkSelection.keys) { result[id] = document.loadedInk(id) }
        return result
    }

    /// The ink kept in memory: the pages on show, the zoom window's, and those holding what is caught, however far they scroll.
    private func pinInk() {
        document.pinInk(Set(slots.keys).union(zoomWindow.map { [$0.pageID] } ?? []).union(inkSelection.keys))
    }

    func setSelectingInk(_ selecting: Bool) {
        guard selecting != isSelectingInk, isViewLoaded else { return }
        isSelectingInk = selecting
        if selecting { select(nil) } else { clearInkSelection() }
        if pageFlow == .single { reflow() }
        lockDidChange()
    }

    /// The overlay lies over the pages while ink is selected as a mode, or while the tray's lasso is in hand and the
    /// pages can be changed. It takes the touches itself: a canvas underneath would hold a drag back for half a second.
    private func updateInkLasso() {
        let wanted = isSelectingInk || (directlyEditingShape || toolbox.choice == .lasso) && !isLocked && !document.isReadOnly
        guard isViewLoaded, wanted != (inkLasso != nil) else { return }
        guard wanted else {
            clearInkSelection()
            inkLasso?.removeFromSuperview()
            inkLasso = nil
            return
        }
        let overlay = InkLassoOverlay(frame: contentView.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.scale = bakedScale
        overlay.passesThrough = { [weak self, weak overlay] point in
            guard let self, let overlay else { return false }
            if self.directlyEditingShape, self.toolbox.choice != .lasso, !self.holdsInk, self.bakedScale > 0 {
                let local = CGPoint(x: point.x / self.bakedScale, y: point.y / self.bakedScale)
                if !self.isOnInkSelection(local), overlay.shapeTab(at: local) == nil, overlay.handle(at: local) == nil {
                    return true
                }
            }
            let stickyNotes = slots.values.flatMap { $0.stickyNoteViews.values }.filter { !$0.isHidden && $0.alpha > 0.01 }
            let above: [UIView?] = [selectionView, cropView, textView] + slots.values.map { $0.card as UIView? } + stickyNotes
            return above.contains { view in view.map { $0.point(inside: overlay.convert(point, to: $0), with: nil) } ?? false }
        }
        overlay.hasHandles = !document.isReadOnly
        overlay.onStep = { [weak self] handle, up in self?.stepInk(handle, up: up) }
        overlay.onShapeStep = { [weak self] handle, up in self?.stepShape(handle, up: up) }
        for recognizer in [lassoPan, lassoDrag, lassoTap, inkGrip] { overlay.addGestureRecognizer(recognizer) }
        contentView.addSubview(overlay)
        for above in [textOverlay, zoomTarget] as [UIView?] { if let above { contentView.bringSubviewToFront(above) } }
        inkLasso = overlay
    }

    /// The pages were locked or let go: each canvas takes writing again or stops, and the tray and touches follow.
    private func lockDidChange() {
        if !canDraw {
            cancelUnifiedStroke()
            pencilBarrel.cancel()
        }
        for canvas in canvases.values where canvas.isLoaded { setDrawingEnabled(canHandwriteOnCanvas, canvas) }
        updateInteractiveToolOverlay()
        syncAllStickyNoteTools()
        toolTrayDidChange()
        syncUnifiedPencilCaptureState()
        cancelEndPull()
        offerPageActions()
    }

    /// The box round newly caught ink stands upright; ink still caught keeps its box at that `turn`. A trial is
    /// let go. `sameLook` spares working the look out again for ink whose lines and colours are as they were.
    private func setInkSelection(_ selection: InkSelection, turn: CGFloat = 0, sameLook: Bool = false) {
        dropInkTrial()
        heldLoop = nil
        inkSelection = selection.filter { !$0.value.isEmpty }
        inkTurn = inkSelection.isEmpty || abs(turn) < 1e-6 ? 0 : turn
        inkLasso?.showSelection(InkLasso.box(of: inkSelection, turn: inkTurn, drawings: liveInk, frames: stackFrames))
        showHeldShape()
        let count = inkSelection.values.reduce(0) { $0 + $1.count }
        if session.inkSelectionCount != count { session.inkSelectionCount = count }
        noteCaughtInk(sameLook: sameLook && session.inkLook != nil && !inkSelection.isEmpty)
        pinInk()
        if directlyEditingShape && inkSelection.isEmpty {
            directlyEditingShape = false
            if !isSelectingInk && toolbox.choice != .lasso {
                inkLasso?.removeFromSuperview()
                inkLasso = nil
            }
        }
        syncInkSelectionViewportRect()
    }

    private func syncInkSelectionViewportRect() {
        let nextRect: CGRect?
        if isViewLoaded,
           !inkSelection.isEmpty,
           !holdsInk,
           bakedScale > 0,
           let bounds = inkLasso?.selectionBounds,
           !bounds.isNull,
           !bounds.isEmpty {
            let converted = view.convert(bounds.scaled(by: bakedScale), from: contentView)
            nextRect = (converted.isNull || converted.isEmpty) ? nil : converted
        } else {
            nextRect = nil
        }
        if session.inkSelectionViewportRect != nextRect {
            session.inkSelectionViewportRect = nextRect
        }
    }

    /// Ink was replaced under what is caught, by an undo or a redo. One that only gave it another colour or line
    /// leaves it caught, its box drawn round it again; one that moved strokes about lets it go.
    private func inkWasReplaced(onPage pageID: UUID) {
        dropInkTrial()
        guard let before = caughtPages[pageID] else { return }
        guard !holdsInk, let ink = document.loadedInk(pageID), InkLasso.sameStrokes(before, ink) else { return clearInkSelection() }
        setInkSelection(inkSelection, turn: inkTurn)
    }

    /// Lets go of what the lasso caught, putting back any of it that was being held. What was being tried on it is settled.
    func clearInkSelection() {
        settleInkTrial()
        if lassoMoveOrigin != nil {
            let holder = lassoHolder
            endInkDrag()
            restoreLiftedInk()
            holder?.isEnabled = false
            holder?.isEnabled = true
        }
        if inkShaping != nil || reshaping != nil {
            inkShaping = nil
            reshaping = nil
            restoreLiftedInk()
            inkGrip.isEnabled = false
            inkGrip.isEnabled = true
        }
        setInkSelection([:])
    }

    /// Whether caught ink is off its pages just now: a drag is carrying it, or a handle is shaping it.
    private var holdsInk: Bool { lassoMoveOrigin != nil || inkShaping != nil || reshaping != nil }

    private func stackPoint(_ gesture: UIGestureRecognizer) -> CGPoint {
        let point = gesture.location(in: contentView)
        return CGPoint(x: point.x / bakedScale, y: point.y / bakedScale)
    }

    /// Whether a point of the stack is on what the lasso caught, with a fingertip's margin on the screen, and not
    /// on one of the box's handles.
    private func isOnInkSelection(_ point: CGPoint) -> Bool {
        guard let overlay = inkLasso, let box = overlay.selectionBox, overlay.handle(at: point) == nil, overlay.shapeTab(at: point) == nil else { return false }
        let scale = max(effectiveScale, 0.01)
        return box.grown(toAtLeast: InkBoxLayout.leastSide / scale).contains(point, margin: 14 / scale)
    }

    /// Whether a touch is on what the lasso caught or on a handle of its box, and so the lasso's and not the page's.
    private func isOnCaughtInk(_ gesture: UIGestureRecognizer) -> Bool {
        guard let overlay = inkLasso, bakedScale > 0 else { return false }
        let point = stackPoint(gesture)
        return isOnInkSelection(point) || overlay.handle(at: point) != nil || overlay.shapeTab(at: point) != nil
    }

    /// Whether a touch lands on a handle of the box round caught ink, or on a tab of a shape held alone.
    private func isOnInkHandle(_ touch: UITouch) -> Bool {
        guard bakedScale > 0, let overlay = inkLasso else { return false }
        let location = touch.location(in: contentView), point = CGPoint(x: location.x / bakedScale, y: location.y / bakedScale)
        return overlay.handle(at: point) != nil || overlay.shapeTab(at: point) != nil
    }

    /// 画新套索仅响应 Apple Pencil（或 UI 测试开关 `-uiTestingAllowDirectLassoDraw`）；
    /// 套索已选中后允许手指拖拽调节选区大小、移动与旋转，单指滑屏不误触画套索。
    private func lassoTakes(_ touch: UITouch, for recognizer: UIGestureRecognizer) -> Bool {
        if recognizer.state == .began || recognizer.state == .changed { return false }
        if !holdsInk, isOnInkHandle(touch) { return false }
        if recognizer === lassoPan {
            return touch.type == .pencil || allowDirectLassoDrawForTesting
        }
        let point = touch.location(in: contentView)
        return bakedScale > 0 && isOnInkSelection(CGPoint(x: point.x / bakedScale, y: point.y / bakedScale))
    }

    /// Where a finger scrolls, one that came down alone on what is caught or on a handle of its box moves or shapes
    /// it, and the pages stay put, as they do while a handle is held. Those drags only take a touch that landed there.
    private func fingerMovesInk(_ pan: UIPanGestureRecognizer) -> Bool {
        if inkShaping != nil || reshaping != nil { return true }
        guard inkLasso != nil, lassoMoveOrigin == nil, !strokeHold.pencilIsNear(), pan.numberOfTouches == 1 else { return false }
        return lassoDrag.numberOfTouches == 1 || inkGrip.numberOfTouches == 1
    }

    /// A drag that starts on what is selected moves it; one that starts anywhere else draws a new lasso.
    @objc private func lassoPanned(_ gesture: GripPan) {
        guard let overlay = inkLasso, bakedScale > 0 else { return }
        let point = stackPoint(gesture), holds = lassoMoveOrigin != nil && gesture === lassoHolder
        // Only the lasso's own drag draws a lasso, and not while ink is held.
        let draws = lassoMoveOrigin == nil && gesture === lassoPan
        switch gesture.state {
        case .began:
            settleInkTrial()
            // Where the touch came down decides what it does, not where it had got to when the drag was recognised.
            let down = gesture.start(in: contentView), start = CGPoint(x: down.x / bakedScale, y: down.y / bakedScale)
            // As writing does, the lasso puts a selected picture down.
            if session.selection != nil { select(nil) }
            if lassoMoveOrigin == nil, isOnInkSelection(start) {
                lassoMoveOrigin = start
                lassoHolder = gesture
                liftInk()
                beginInkDrag()
                trackInkDrag()
            } else if draws {
                setInkSelection([:])
                overlay.begin(at: start)
                overlay.add(point)
            }
        case .changed:
            if holds { trackInkDrag() } else if draws { overlay.add(point) }
        case .ended:
            if holds, let origin = lassoMoveOrigin {
                endInkDrag()
                moveInkSelection(by: CGSize(width: point.x - origin.x, height: point.y - origin.y), copying: false)
            } else if draws {
                catchInk(inside: InkLasso.outline(from: overlay.end()), includingShapeCorners: true)
            }
        default:
            if holds {
                endInkDrag()
                restoreLiftedInk()
            } else if draws {
                _ = overlay.end()
            }
        }
    }

    /// A tap on what is caught opens its card, and a tap away from it lets it go. With nothing caught, a tap of
    /// whatever lassos offers to paste the clipboard's ink there.
    @objc private func lassoTapped(_ gesture: UITapGestureRecognizer) {
        guard bakedScale > 0 else { return }
        let point = stackPoint(gesture), spot = CGRect(origin: gesture.location(in: view), size: .zero)
        if inkSelection.isEmpty {
            guard lassoTapDraws, pasteTarget(at: point) != nil, InkClipboard.hasInk else { return }
            session.inkMenu = InkMenu(rect: spot, pastePoint: point)
        } else if isOnInkSelection(point), let box = inkMenuRect() {
            session.inkMenu = InkMenu(rect: box.isNull ? spot : box)
        } else {
            clearInkSelection()
        }
    }

    /// Where the card on caught ink opens: round as much of the ink's box as shows, in the view's points. Null when none does.
    private func inkMenuRect() -> CGRect? {
        guard bakedScale > 0, let bounds = inkLasso?.selectionBounds else { return nil }
        return view.convert(bounds.scaled(by: bakedScale), from: contentView).insetBy(dx: -8, dy: -8).intersection(view.bounds)
    }

    /// Opens the card on what is caught as a tap on it does, for whoever can't tap the ink itself. With the ink
    /// scrolled out of sight, the card opens in the middle of the pages.
    func showInkMenu() {
        guard !inkSelection.isEmpty, !holdsInk, let box = inkMenuRect() else { return }
        let area = readableArea
        session.inkMenu = InkMenu(rect: box.isNull ? CGRect(x: area.midX, y: area.midY, width: 0, height: 0) : box)
    }

    /// Held near the top or the foot of the pages, ink scrolls them.
    private func beginInkDrag() {
        let link = CADisplayLink(target: self, selector: #selector(scrollHeldInk))
        link.add(to: .main, forMode: .common)
        lassoScroll = link
        syncInkSelectionViewportRect()
    }

    private func endInkDrag() {
        lassoMoveOrigin = nil
        lassoHolder = nil
        lassoScroll?.invalidate()
        lassoScroll = nil
        syncInkSelectionViewportRect()
    }

    /// Keeps the held ink under the touch that holds it, or as a handle has shaped it, also while the pages scroll or
    /// zoom under it.
    private func trackInkDrag() {
        guard let origin = lassoMoveOrigin, let holder = lassoHolder, let overlay = inkLasso, bakedScale > 0 else { return trackInkShape() }
        let point = stackPoint(holder)
        overlay.follow(CGAffineTransform(translationX: point.x - origin.x, y: point.y - origin.y))
    }

    // MARK: Shaping caught ink by its handles

    /// A handle of the box is dragged: the ink is lifted, follows the drag, and is put down changed as one undo step.
    @objc private func inkGripped(_ gesture: GripPan) {
        guard let overlay = inkLasso, bakedScale > 0 else { return }
        switch gesture.state {
        case .began:
            settleInkTrial()
            let down = gesture.start(in: contentView), start = CGPoint(x: down.x / bakedScale, y: down.y / bakedScale)
            if !holdsInk, let handle = overlay.shapeTab(at: start) { return beginReshape(handle, from: start) }
            guard !holdsInk, let handle = overlay.handle(at: start), let box = overlay.selectionBox else { return }
            // As writing does, shaping ink puts a selected picture down.
            if session.selection != nil { select(nil) }
            inkShaping = (handle, box, start, longestInkSide(for: box))
            liftInk()
            syncInkSelectionViewportRect()
            trackInkShape()
        case .changed:
            trackInkShape()
        case .ended:
            if reshaping != nil { return endReshape(at: stackPoint(gesture)) }
            guard let shaping = inkShaping else { return }
            let change = shaping.box.change(dragging: shaping.handle, from: shaping.start, to: stackPoint(gesture), most: shaping.most)
            inkShaping = nil
            guard !shaping.box.isLeftAlone(by: change) else { return restoreLiftedInk() }
            changeInkSelection(by: change, actionName: Self.actionName(for: shaping.handle))
        default:
            if reshaping != nil { return cancelReshape() }
            guard inkShaping != nil else { return }
            inkShaping = nil
            restoreLiftedInk()
            syncInkSelectionViewportRect()
        }
    }

    /// Keeps the lifted ink as the handle's drag has shaped it so far, also while the pages move under it.
    private func trackInkShape() {
        if reshaping != nil { return trackReshape(to: stackPoint(inkGrip)) }
        guard let shaping = inkShaping, let overlay = inkLasso, bakedScale > 0 else { return }
        overlay.follow(shaping.box.change(dragging: shaping.handle, from: shaping.start, to: stackPoint(inkGrip), most: shaping.most))
    }

    /// A handle makes ink no longer than half as long again as the longer side of the page its middle is on.
    private func longestInkSide(for box: InkBox) -> CGFloat {
        let size = InkLasso.page(at: box.center, frames: stackFrames).flatMap(index(of:)).map { pages[$0].size } ?? .zero
        return max(size.width, size.height, 1) * 1.5
    }

    private static func actionName(for handle: InkHandle) -> String {
        handle == .knob ? String(localized: "Rotate Ink") : String(localized: "Resize Ink")
    }

    /// A step on one of the box's handles from an assistive technology, as one undo step.
    private func stepInk(_ handle: InkHandle, up: Bool) {
        settleInkTrial()
        guard !holdsInk, !document.isReadOnly, let box = inkLasso?.selectionBox else { return }
        let change = box.change(stepping: handle, up: up, most: longestInkSide(for: box))
        guard !box.isLeftAlone(by: change) else { return }
        changeInkSelection(by: change, actionName: Self.actionName(for: handle))
    }

    // MARK: Reshaping a shape held alone

    /// Tabs on the points of a shape the lasso holds alone, in place of the box's handles; none for anything else.
    private func showHeldShape() {
        heldShape = document.isReadOnly ? nil : ShapeGeometry.heldShape(inkSelection, drawings: liveInk)
        if directlyEditingShape, heldShape == nil, !document.isReadOnly, inkSelection.count == 1,
           let (id, indices) = inkSelection.first, indices.count == 1, let index = indices.first,
           let strokes = document.loadedInk(id)?.strokes, strokes.indices.contains(index),
           let shape = ShapeGeometry.editableShape(of: strokes[index]) {
            heldShape = (id, index, shape)
        }
        guard let overlay = inkLasso else { return }
        guard let held = heldShape, let frame = stackFrames[held.page] else { return overlay.showShapeTabs([]) }
        // A line, an arrow or a circle is turned by its points, or turning means nothing; the rest keep the box's knob.
        let turns = ![.line, .arrow, .circle].contains(ShapeGeometry.kind(of: held.shape))
        overlay.showShapeTabs(ShapeTab.tabs(of: held.shape, origin: frame.origin), turns: turns)
    }

    /// The page a held shape lies on, in its own points: whiteboards too, at their own size.
    private func pageBounds(_ id: UUID) -> CGRect? {
        pages.first { $0.id == id }.map { CGRect(origin: .zero, size: $0.size) }
    }

    /// Takes hold of a held shape's tab where a touch came down, in stack points.
    func beginReshape(_ handle: ShapeHandle, from start: CGPoint) {
        guard !holdsInk, let held = heldShape, let strokes = document.loadedInk(held.page)?.strokes, strokes.indices.contains(held.index),
              let page = pages.first(where: { $0.id == held.page }) else { return }
        if session.selection != nil { select(nil) }
        let stroke = strokes[held.index]
        reshaping = ShapeReshaping(handle: handle, shape: held.shape, page: held.page, index: held.index, stroke: stroke, start: start,
                                   color: ShapeReshaping.color(of: stroke, dark: page.inkAppearance(night: night) == .dark),
                                   bounds: CGRect(origin: .zero, size: page.size))
        snapFeedback.prepare()
        liftInk(pictured: false)
        trackReshape(to: start)
    }

    /// Draws the shape as the tab's drag has changed it so far, with the box, the tabs and the tag following it.
    func trackReshape(to point: CGPoint) {
        guard var shaping = reshaping, let overlay = inkLasso, let frame = stackFrames[shaping.page], bakedScale > 0 else { return }
        var effectivePoint = point
        var gridSnapped = false
        if let grid = gridSnapTemplate(for: shaping.page) {
            let pagePt = CGPoint(x: point.x - frame.origin.x, y: point.y - frame.origin.y)
            if let snappedPagePt = PaperTemplate.gridSnapPoint(near: pagePt, in: grid.size, template: grid.template, radius: 6.0) {
                effectivePoint = CGPoint(x: snappedPagePt.x + frame.origin.x, y: snappedPagePt.y + frame.origin.y)
                gridSnapped = true
            }
        }
        let snapped = shaping.follow(effectivePoint)
        if snapped || gridSnapped { snapFeedback.selectionChanged() }
        reshaping = shaping
        let shape = shaping.latest, origin = frame.origin
        let outline = shape.controlPoints(startingNear: .zero).map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
        let tabs = ShapeTab.tabs(of: shape, origin: origin)
        let dragged = tabs.first { $0.handle.kind == shaping.handle.kind && $0.handle.index == shaping.handle.index }?.at ?? shaping.start
        if let stroke = ShapeGeometry.reshaped(shaping.stroke, as: shape) {
            overlay.showSelection(InkLasso.box(of: [shaping.page: [0]], turn: inkTurn, drawings: [shaping.page: PKDrawing(strokes: [stroke])], frames: stackFrames))
        }
        overlay.showReshape(outline, color: shaping.color, width: ShapeReshaping.width(of: shaping.stroke), tabs: tabs, tag: ShapeReadout.tag(shape), near: dragged)
    }

    /// Puts the shape down where the touch lifted, in stack points, as one undo step.
    func endReshape(at point: CGPoint) {
        trackReshape(to: point)
        guard let shaping = reshaping else { return }
        reshaping = nil
        guard shaping.latest != shaping.shape else {
            restoreLiftedInk()
            return setInkSelection(inkSelection, turn: inkTurn, sameLook: true)
        }
        commitShape(shaping.latest, page: shaping.page, index: shaping.index)
    }

    /// Lets go of a tab's drag, the shape and its box as they were.
    func cancelReshape() {
        guard reshaping != nil else { return }
        reshaping = nil
        restoreLiftedInk()
        setInkSelection(inkSelection, turn: inkTurn, sameLook: true)
    }

    /// A step on a shape's tab from an assistive technology, as one undo step. None that would take the point off its page.
    private func stepShape(_ handle: ShapeHandle, up: Bool) {
        settleInkTrial()
        guard !holdsInk, !document.isReadOnly, let held = heldShape, let shape = ShapeGeometry.stepped(handle, of: held.shape, up: up), shape != held.shape,
              let bounds = pageBounds(held.page), ShapeReshaping.keeps(handle, of: shape, on: bounds) else { return }
        commitShape(shape, page: held.page, index: held.index)
    }

    /// Redraws the held stroke as `shape`, as one undo step, and keeps it caught.
    private func commitShape(_ shape: SnappedShape, page: UUID, index: Int) {
        guard let ink = document.loadedInk(page), ink.strokes.indices.contains(index), let stroke = ShapeGeometry.reshaped(ink.strokes[index], as: shape) else {
            restoreLiftedInk()
            return setInkSelection(inkSelection, turn: inkTurn, sameLook: true)
        }
        var strokes = ink.strokes
        strokes[index] = stroke
        isMovingInk = true
        let done = document.undoManager.withInkUndoStep {
            document.updateInk([page: PKDrawing(strokes: strokes)], actionName: String(localized: "Change Shape"))
        }
        isMovingInk = false
        inkLasso?.drop()
        if !done { restoreLiftedInk() }
        setInkSelection(inkSelection, turn: inkTurn, sameLook: true)
    }

    /// The pages follow the fingers. A pinch moves them itself.
    @objc private func scrolledUnderHeldInk(_ gesture: UIPanGestureRecognizer) {
        let moved = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        guard gesture.state == .changed, lassoMoveOrigin != nil, !scrollView.isZooming, !isBaking else { return }
        let target = clamped(CGPoint(x: scrollView.contentOffset.x - moved.x, y: scrollView.contentOffset.y - moved.y))
        if target != scrollView.contentOffset { scrollView.contentOffset = target }
    }

    /// How near the top or the foot of the pages held ink starts to scroll them, and how fast at the very edge, in points a second.
    private static let heldInkReach: CGFloat = 56
    private static let heldInkSpeed: CGFloat = 900

    /// Not until the ink has been carried some way, so that picking it up beside an edge scrolls nothing.
    @objc private func scrollHeldInk(_ link: CADisplayLink) {
        guard lassoMoveOrigin != nil, let holder = lassoHolder, !scrollView.isDragging, !scrollView.isZooming, !isBaking else { return }
        let travel = holder.translation(in: view), touch = holder.location(in: view), area = readableArea, reach = Self.heldInkReach
        guard hypot(travel.x, travel.y) >= 24 else { return }
        let depth = touch.y < area.minY + reach ? touch.y - area.minY - reach : touch.y > area.maxY - reach ? touch.y - area.maxY + reach : 0
        guard depth != 0 else { return }
        let step = max(-1, min(1, depth / reach)) * Self.heldInkSpeed * CGFloat(link.targetTimestamp - link.timestamp)
        let target = clamped(CGPoint(x: scrollView.contentOffset.x, y: scrollView.contentOffset.y + step))
        if target != scrollView.contentOffset { scrollView.contentOffset = target }
    }

    /// Selects the ink inside an outline given in the page stack's points, as if a lasso had been drawn there.
    func catchInk(inside outline: [CGPoint]) {
        catchInk(inside: outline, includingShapeCorners: false)
    }

    private func catchInk(inside outline: [CGPoint], includingShapeCorners: Bool) {
        guard inkLasso != nil, outline.count >= 3 else { return }
        settleInkTrial()
        var caught: InkSelection = [:]
        let box = ShapeRecognizer.bounds(of: outline)
        for (id, frame) in stackFrames where frame.intersects(box) {
            guard let ink = document.loadedInk(id), !ink.strokes.isEmpty else { continue }
            let local = outline.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) }
            caught[id] = InkLasso.strokes(in: ink, inside: local, includingShapeCorners: includingShapeCorners)
        }
        setInkSelection(caught)
        let count = session.inkSelectionCount
        AccessibilityNotification.Announcement(count == 0 ? String(localized: "No ink selected") : String(localized: "\(count) strokes selected")).post()
    }

    /// While it is dragged the selected ink is drawn by the overlay, and the canvases draw their pages without it.
    /// A shape being reshaped is drawn as an outline instead of a picture.
    private func liftInk(pictured: Bool = true) {
        guard let overlay = inkLasso else { return }
        var images: [(image: UIImage, rect: CGRect)] = []
        let frames = stackFrames, screen = traitCollection.displayScale
        for (id, indices) in inkSelection {
            guard let ink = document.loadedInk(id), let frame = frames[id], let page = pages.first(where: { $0.id == id }) else { continue }
            let picked = ink.keepingStrokes(at: Set(indices))
            let bounds = picked.bounds.insetBy(dx: -2, dy: -2)
            guard pictured, !bounds.isNull, !bounds.isEmpty else {
                if !pictured, let canvas = canvases[id] { applyingDrawing { canvas.ink = ink.removingStrokes(at: Set(indices)) } }
                continue
            }
            var image: UIImage?
            let appearance = page.inkAppearance(night: night)
            UITraitCollection(userInterfaceStyle: appearance).performAsCurrent {
                image = Self.picture(of: picked, in: bounds, scale: min(screen * bakedScale, 6), appearance: appearance)
            }
            if let image { images.append((image, bounds.offsetBy(dx: frame.minX, dy: frame.minY))) }
            if let canvas = canvases[id] {
                applyingDrawing { canvas.ink = ink.removingStrokes(at: Set(indices)) }
            }
        }
        overlay.lift(images)
    }

    /// The picture of ink the lasso has lifted. Highlights kept even are laid as they are on the page, each over the
    /// ones before it and all at their strength, with the rest of the ink over them.
    static func picture(of ink: PKDrawing, in bounds: CGRect, scale: CGFloat, appearance: UIUserInterfaceStyle) -> UIImage {
        let strokes = ink.strokes
        guard EvenHighlights.isOn, strokes.contains(where: { $0.ink.inkType == .marker }) else { return ink.image(from: bounds, scale: scale) }
        let marks = EvenHighlights.marks(of: strokes, onDark: true, appearance: appearance)
        let rest = PKDrawing(strokes: strokes.filter { $0.ink.inkType != .marker })
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            EvenHighlights.draw(marks, in: context.cgContext, onDark: true)
            if !rest.strokes.isEmpty { rest.image(from: bounds, scale: scale).draw(in: bounds) }
        }
    }

    private func restoreLiftedInk() {
        inkLasso?.drop()
        for id in inkSelection.keys {
            if let canvas = canvases[id], let ink = document.loadedInk(id) { show(ink, in: canvas) }
        }
    }

    /// While caught ink is held the overlay draws it, so a canvas made meanwhile shows its page without it.
    private func withoutHeldInk(_ ink: PKDrawing, on pageID: UUID?) -> PKDrawing {
        guard holdsInk, let pageID, let indices = inkSelection[pageID] else { return ink }
        return ink.removingStrokes(at: Set(indices))
    }

    /// Commits a drag, or a copy, as one undo step across every page it touched.
    private func moveInkSelection(by delta: CGSize, copying: Bool) {
        guard copying || abs(delta.width) + abs(delta.height) >= 1 else { return restoreLiftedInk() }
        changeInkSelection(by: CGAffineTransform(translationX: delta.width, y: delta.height), copying: copying,
                           actionName: copying ? String(localized: "Duplicate Ink") : String(localized: "Move Ink"))
    }

    /// Puts caught ink down changed, or a copy of it, as one undo step across every page it touched. Its box keeps
    /// whatever turn the ink has been given.
    private func changeInkSelection(by change: CGAffineTransform, copying: Bool = false, actionName: String) {
        guard !inkSelection.isEmpty else { return restoreLiftedInk() }
        let changed = InkLasso.changed(inkSelection, by: change, copying: copying, drawings: liveInk, frames: stackFrames)
        let turn = InkBox(center: .zero, size: CGSize(width: 1, height: 1), turn: inkTurn).applying(change).turn
        isMovingInk = true
        let done = document.updateInk(changed.drawings, actionName: actionName)
        isMovingInk = false
        inkLasso?.drop()
        // Ink that was only moved, or copied as it is, looks as it did.
        let moved = change.a == 1 && change.b == 0 && change.c == 0 && change.d == 1
        if done { setInkSelection(changed.selection, turn: turn, sameLook: moved) } else { restoreLiftedInk() }
    }

    func duplicateInkSelection() {
        settleInkTrial()
        moveInkSelection(by: CGSize(width: 18, height: 18), copying: true)
    }

    func deleteInkSelection() {
        settleInkTrial()
        removeInkSelection(actionName: String(localized: "Delete Ink"))
    }

    // MARK: The look of caught ink

    /// What is shown on caught ink without being saved: a line, or a colour.
    private enum InkTry: Equatable {
        case line(InkLine)
        case tint(UInt32)

        var isLine: Bool {
            if case .line = self { true } else { false }
        }
    }

    /// A trial: the newest line or colour asked for, the one the pages show with their ink as it then is, and what
    /// is still being worked out or drawn.
    private struct InkTrial {
        let id: Int
        var tried: InkTry
        var shown: InkTry?
        var pages: [UUID: PKDrawing] = [:]
        var isWorking = false
        /// The canvases still drawing what they were last given. The next try waits for them.
        var rendering: Set<ObjectIdentifier> = []
        /// Whether highlighter, and whether other ink, is caught on each page: which of its two canvases will draw.
        var marks: [UUID: Set<Bool>] = [:]
    }

    /// How long a canvas is waited for before the next try is put on it regardless, in seconds.
    private static let inkTrialPatience = 0.25

    /// Whether what is caught can be given another colour or line just now.
    private var canRestyleInk: Bool { !document.isReadOnly && !inkSelection.isEmpty && !holdsInk }

    /// The pages holding what is caught, as the document has them.
    private func inkUnderSelection() -> [UUID: PKDrawing] {
        var result: [UUID: PKDrawing] = [:]
        for id in inkSelection.keys { result[id] = document.loadedInk(id) }
        return result
    }

    /// Keeps the caught pages as the document now has them, and tells the editor how what is caught looks.
    private func noteCaughtInk(sameLook: Bool = false) {
        caughtPages = inkUnderSelection()
        guard !sameLook else { return }
        let strokes = pages.flatMap { page -> [PKStroke] in
            guard let indices = inkSelection[page.id], let all = caughtPages[page.id]?.strokes else { return [] }
            return indices.compactMap { all.indices.contains($0) ? all[$0] : nil }
        }
        let look = InkRestyle.look(of: strokes)
        if session.inkLook != look { session.inkLook = look }
    }

    /// All of what is caught has one colour now; its lines are as they were.
    private func noteTint(_ tint: UInt32) {
        guard var look = session.inkLook, look.tints != [tint] else { return }
        look.tints = [tint]
        session.inkLook = look
    }

    /// Puts caught ink down looking different, as one undo step. No stroke changes its place.
    private func restyleInk(_ restyled: [UUID: PKDrawing], actionName: String) -> Bool {
        guard !restyled.isEmpty else { return false }
        isMovingInk = true
        let done = document.updateInk(restyled, actionName: actionName)
        isMovingInk = false
        return done
    }

    /// The pages on which a colour changes a caught stroke.
    private nonisolated static func tinted(_ selection: InkSelection, _ tint: UInt32, in ink: [UUID: PKDrawing]) -> [UUID: PKDrawing] {
        InkRestyle.tinted(selection, tint, in: ink).filter { page, _ in
            guard let was = ink[page]?.strokes else { return false }
            return (selection[page] ?? []).contains { was.indices.contains($0) && ToolPreset.bytes(of: was[$0].ink.color) | 0xFF != tint }
        }
    }

    /// The caught ink's pages as a trial shows them, every one of them, reckoned from the ink as the document has it.
    private nonisolated static func pages(trying tried: InkTry, on selection: InkSelection, in ink: [UUID: PKDrawing]) -> [UUID: PKDrawing] {
        switch tried {
        case .line(let line): InkRestyle.lined(selection, line, in: ink)
        case .tint(let tint): ink.merging(tinted(selection, tint, in: ink)) { $1 }
        }
    }

    /// A colour being tried is settled first; a line being tried goes on over the new colour.
    func tintInkSelection(_ tint: UInt32) {
        guard canRestyleInk else { return }
        settleInkTint()
        let tint = tint | 0xFF
        guard restyleInk(Self.tinted(inkSelection, tint, in: inkUnderSelection()), actionName: String(localized: "Change Ink Colour")) else { return }
        heldLoop = nil
        noteCaughtInk(sameLook: true)
        noteTint(tint)
        if let tried = inkTrial?.tried {
            inkTrial = nil
            tryInk(tried)
        }
        AccessibilityNotification.Announcement(String(localized: "Ink colour changed")).post()
    }

    func tryInkLine(_ line: InkLine) { tryInk(.line(line)) }

    func tryInkTint(_ tint: UInt32) { tryInk(.tint(tint | 0xFF)) }

    func settleInkLine() {
        if inkTrial?.tried.isLine == true { settleInkTrial() }
    }

    func settleInkTint() {
        if inkTrial?.tried.isLine == false { settleInkTrial() }
    }

    /// A line and a colour are not tried together: the one that was showing is settled before the other is tried.
    private func tryInk(_ tried: InkTry) {
        guard canRestyleInk else { return }
        if let trial = inkTrial, trial.tried.isLine != tried.isLine { settleInkTrial() }
        if inkTrial == nil {
            inkTrialCount += 1
            inkTrial = InkTrial(id: inkTrialCount, tried: tried)
        }
        inkTrial?.tried = tried
        showTriedInk()
    }

    /// Puts the newest try on the pages once they have drawn the last: PencilKit draws every drawing it is given,
    /// one after another. A large catch is worked out off the main thread, so what slides stays smooth.
    private func showTriedInk() {
        guard let trial = inkTrial, !trial.isWorking, trial.rendering.isEmpty, trial.shown != trial.tried else { return }
        let tried = trial.tried, id = trial.id, selection = inkSelection, ink = inkUnderSelection(), turn = inkTurn, frames = stackFrames
        guard session.inkSelectionCount > inkTrialAtOnce else {
            let pages = Self.pages(trying: tried, on: selection, in: ink)
            return show(pages, in: InkLasso.box(of: selection, turn: turn, drawings: pages, frames: frames), trying: tried, for: id)
        }
        inkTrial?.isWorking = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let pages = PageStackController.pages(trying: tried, on: selection, in: ink)
            let box = InkLasso.box(of: selection, turn: turn, drawings: pages, frames: frames)
            await self?.show(pages, in: box, trying: tried, for: id)
        }
    }

    /// Shows the caught ink as worked out for a trial, in the box that goes round it, unless that trial is over.
    private func show(_ pages: [UUID: PKDrawing], in box: InkBox?, trying tried: InkTry, for id: Int) {
        guard var trial = inkTrial, trial.id == id else { return }
        trial.isWorking = false
        trial.shown = tried
        trial.pages = pages
        for (page, ink) in pages {
            // A canvas that shows this already is given nothing to draw, so there is nothing of its to wait for.
            guard let canvas = canvases[page], canvas.isLoaded, let indices = inkSelection[page], Self.inkDiffers(canvas.ink, ink, at: indices) else { continue }
            applyingDrawing {
                canvas.ink = ink
                canvas.strokeCount = nil
            }
            // The highlighter's canvas draws only if highlighter was caught, and the page's own only if other ink was.
            let strokes = ink.strokes
            let marks = trial.marks[page] ?? Set(indices.compactMap { strokes.indices.contains($0) ? strokes[$0].ink.inkType == .marker : nil })
            trial.marks[page] = marks
            for layer in canvas.both where layer.window != nil && layer.drawing.strokes.contains(where: { marks.contains($0.ink.inkType == .marker) }) {
                trial.rendering.insert(ObjectIdentifier(layer))
            }
        }
        inkTrial = trial
        inkLasso?.showSelection(box)
        guard !trial.rendering.isEmpty else { return showTriedInk() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inkTrialPatience) { [weak self] in
            guard let self, inkTrial?.id == id, inkTrial?.shown == tried, inkTrial?.rendering.isEmpty == false else { return }
            inkTrial?.rendering = []
            showTriedInk()
        }
    }

    /// A page's ink as a trial shows it, for a canvas made or shown again meanwhile. The zoom window shows what is saved.
    private func asTried(_ ink: PKDrawing, on pageID: UUID?) -> PKDrawing {
        guard let trial = inkTrial, trial.shown != nil, let pageID else { return ink }
        return trial.pages[pageID] ?? ink
    }

    /// Puts what is being tried down as one undo step, if it changes anything. No step is taken on while an undo
    /// is being carried out: the trial is let go instead.
    private func settleInkTrial() {
        guard let trial = inkTrial else { return }
        guard canRestyleInk, !document.undoManager.isUndoing, !document.undoManager.isRedoing else { return dropInkTrial() }
        let ink = inkUnderSelection(), tried = trial.tried
        let pages = (trial.shown == tried ? trial.pages : Self.pages(trying: tried, on: inkSelection, in: ink)).filter { page, shown in
            ink[page].map { Self.inkDiffers($0, shown, at: inkSelection[page] ?? []) } ?? false
        }
        guard !pages.isEmpty else { return dropInkTrial() }
        inkTrial = nil
        let done = restyleInk(pages, actionName: tried.isLine ? String(localized: "Change Ink Width") : String(localized: "Change Ink Colour"))
        // A page the try left as it was may still show an earlier one.
        showSavedInk(onPages: inkSelection.keys.filter { !done || pages[$0] == nil })
        setInkSelection(inkSelection, turn: inkTurn, sameLook: done && !tried.isLine)
        guard done else { return }
        if case .tint(let tint) = tried { noteTint(tint) }
        AccessibilityNotification.Announcement(tried.isLine ? String(localized: "Ink width changed") : String(localized: "Ink colour changed")).post()
    }

    @objc private func settleTriedInk() { settleInkTrial() }

    /// Ends a trial with nothing saved: the pages show their ink as the document holds it.
    private func dropInkTrial() {
        guard inkTrial != nil else { return }
        inkTrial = nil
        showSavedInk(onPages: Array(inkSelection.keys))
        inkLasso?.showSelection(InkLasso.box(of: inkSelection, turn: inkTurn, drawings: inkUnderSelection(), frames: stackFrames))
    }

    private func showSavedInk(onPages ids: [UUID]) {
        for id in ids {
            if let canvas = canvases[id], canvas.isLoaded, let ink = document.loadedInk(id) { show(ink, in: canvas) }
        }
    }

    /// Whether any of the strokes at `indices` looks different in the two drawings: a restyle changes a stroke's
    /// colour or the sizes of its points, and nothing else of it.
    private static func inkDiffers(_ one: PKDrawing, _ other: PKDrawing, at indices: [Int]) -> Bool {
        let was = one.strokes, now = other.strokes
        guard was.count == now.count else { return true }
        return indices.contains { index in
            guard was.indices.contains(index) else { return false }
            let before = was[index].path, after = now[index].path
            return was[index].ink.color != now[index].ink.color || before.count != after.count || zip(before, after).contains { $0.size != $1.size }
        }
    }

    private func removeInkSelection(actionName: String) {
        guard !inkSelection.isEmpty else { return }
        let removed = InkLasso.removing(inkSelection, from: liveInk)
        isMovingInk = true
        document.updateInk(removed, actionName: actionName)
        isMovingInk = false
        setInkSelection([:])
    }

    // MARK: Ink on the clipboard

    /// What the lasso caught as one drawing, in the stack's points, so ink from two pages keeps its distance.
    private func caughtInk() -> PKDrawing? {
        let frames = stackFrames
        let strokes = selectedInkByPage().flatMap { piece in
            let origin = frames[piece.pageID]?.origin ?? .zero
            return piece.ink.strokes.map { stroke in
                var moved = stroke
                moved.transform = stroke.transform.concatenating(CGAffineTransform(translationX: origin.x, y: origin.y))
                return moved
            }
        }
        return strokes.isEmpty ? nil : PKDrawing(strokes: strokes)
    }

    func copyInkSelection() {
        settleInkTrial()
        guard let ink = caughtInk() else { return }
        InkClipboard.copy(ink)
        AccessibilityNotification.Announcement(String(localized: "Copied")).post()
    }

    func cutInkSelection() {
        settleInkTrial()
        guard !document.isReadOnly, let ink = caughtInk() else { return }
        InkClipboard.copy(ink)
        removeInkSelection(actionName: String(localized: "Cut Ink"))
        AccessibilityNotification.Announcement(String(localized: "Cut")).post()
    }

    /// The page the clipboard's ink would go on: the one under `point` in the stack, or the one being written on.
    private func pasteTarget(at point: CGPoint?) -> (pageID: UUID, index: Int)? {
        guard !document.isReadOnly, inkLasso != nil || !isLocked else { return nil }
        let index = point.flatMap { InkLasso.page(at: $0, frames: stackFrames) }.flatMap(index(of:)) ?? pendingPage ?? currentPage
        guard layout.isLaidOut(index, in: pages), document.loadedInk(pages[index].id) != nil else { return nil }
        return (pages[index].id, index)
    }

    var canPasteInk: Bool { pasteTarget(at: nil) != nil && InkClipboard.hasInk }

    /// VoiceOver's Paste on a page, in place of a touch on its bare paper: the ink or the picture goes in the middle of what shows of it.
    private func pasteAction(on canvas: PageCanvasView?) -> UIAccessibilityCustomAction? {
        guard let id = canvas?.pageID, canvas !== zoomCanvas, let index = index(of: id), let middle = visibleCenter(ofPage: index) else { return nil }
        let frame = layout.frames[index], point = CGPoint(x: frame.minX + middle.x, y: frame.minY + middle.y)
        if InkClipboard.hasInk {
            guard pasteTarget(at: point)?.pageID == id else { return nil }
            return UIAccessibilityCustomAction(name: String(localized: "Paste")) { [weak self] _ in self?.pasteInk(at: point) ?? false }
        }
        guard canDraw, InkClipboard.pasteboard.hasImages else { return nil }
        return UIAccessibilityCustomAction(name: String(localized: "Paste Picture")) { [weak self] _ in self?.pastePicture(at: point) ?? false }
    }

    /// Puts the clipboard's pictures on the page under `point` in the stack, about that point, or makes each a page
    /// of its own before or after that one.
    @discardableResult
    func pastePicture(at point: CGPoint, placing: PicturePlacing = .here) -> Bool {
        guard canDraw, let index = InkLasso.page(at: point, frames: stackFrames).flatMap(index(of:)),
              let images = InkClipboard.pasteboard.images, !images.isEmpty else { return false }
        switch placing {
        case .here:
            let frame = layout.frames[index]
            place(images, onPage: index, at: CGPoint(x: min(max(point.x - frame.minX, 0), frame.width), y: min(max(point.y - frame.minY, 0), frame.height)))
        case .pageBefore, .pageAfter:
            let editor = session, position = placing == .pageBefore ? index : index + 1
            document.perform { try? await editor.addPicturePages(images, at: position) }
        }
        return true
    }

    /// Puts the clipboard's ink on the page, about `point` in the stack or the middle of what shows, as one undo
    /// step. It is caught at once, with the lasso taken up if it wasn't in hand, so it can be moved to its place.
    @discardableResult
    func pasteInk(at point: CGPoint? = nil) -> Bool {
        guard let target = pasteTarget(at: point), let pasted = InkClipboard.ink() else { return false }
        settleInkTrial()
        guard let ink = document.loadedInk(target.pageID) else { return false }
        let frame = layout.frames[target.index]
        let center = point.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) } ?? visibleCenter(ofPage: target.index) ?? CGPoint(x: frame.width / 2, y: frame.height / 2)
        let strokes = ink.strokes + InkClipboard.placed(pasted, at: center, onPageOf: frame.size)
        isMovingInk = true
        let done = document.updateInk([target.pageID: PKDrawing(strokes: strokes)], actionName: String(localized: "Paste Ink"))
        isMovingInk = false
        guard done else { return false }
        if inkLasso == nil { toolbox.take(.lasso) }
        setInkSelection([target.pageID: Array(ink.strokes.count..<strokes.count)])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(String(localized: "\(session.inkSelectionCount) strokes selected")).post()
        return true
    }

    /// The ink that is selected, page by page from the top, for reading as text.
    func selectedInk() -> [PKDrawing] {
        selectedInkByPage().map(\.ink)
    }

    /// The same ink with the page each piece is on, for cutting a clipping out of the page.
    func selectedInkByPage() -> [(pageID: UUID, ink: PKDrawing)] {
        pages.compactMap { page in
            guard let indices = inkSelection[page.id], let ink = document.loadedInk(page.id) else { return nil }
            let picked = ink.keepingStrokes(at: Set(indices))
            return picked.strokes.isEmpty ? nil : (page.id, picked)
        }
    }

    /// 统计纸张/PDF 视口矩形内主导手写笔迹的 sRGB 均值颜色（优先当前套索选中笔迹，其次视口选区内相交笔迹），供 AI 界面按手写字体颜色决策明暗主题。
    func dominantInkColor(inViewportRect viewportRect: CGRect) -> UIColor? {
        resolveDominantInkColor(inViewportRect: viewportRect)
    }

    fileprivate func resolveDominantInkColor(inViewportRect viewportRect: CGRect) -> UIColor? {
        // 1. 优先统计当前套索选中笔迹
        let selected = selectedInkByPage()
        if !selected.isEmpty {
            var weighted: [(UIColor, Double)] = []
            for entry in selected {
                for stroke in entry.ink.strokes {
                    weighted.append((stroke.ink.color, Double(max(stroke.path.count, 1))))
                }
            }
            if let avg = AIInkCaptureCoordinator.averageInkColor(from: weighted) {
                return avg
            }
        }

        // 2. 扫描当前已挂载的可见页画布中与 viewportRect 相交的笔迹
        let isCircleCapture = (session.aiCoordinator.pendingCaptureKind == .circleToSolve)
        var innerWeighted: [(UIColor, Double)] = []
        var allWeighted: [(UIColor, Double)] = []

        for (pageID, canvas) in canvases where canvas.isLoaded {
            let rectInCanvas = canvas.convert(viewportRect, from: view)
            let z = max(canvas.zoomScale, 0.01)
            let pageRect = CGRect(
                x: rectInCanvas.minX / z,
                y: rectInCanvas.minY / z,
                width: rectInCanvas.width / z,
                height: rectInCanvas.height / z
            )
            guard !pageRect.isNull, !pageRect.isEmpty else { continue }
            let strokes = (document.loadedInk(pageID) ?? canvas.ink).strokes
            let lastIdx = strokes.count - 1
            for (idx, stroke) in strokes.enumerated() {
                let bounds = stroke.renderBounds
                guard !bounds.isNull, !bounds.isEmpty, bounds.intersects(pageRect) else { continue }
                let item = (stroke.ink.color, Double(max(stroke.path.count, 1)))
                allWeighted.append(item)
                if !isCircleCapture || idx != lastIdx {
                    innerWeighted.append(item)
                }
            }
        }
        if !innerWeighted.isEmpty,
           let avg = AIInkCaptureCoordinator.averageInkColor(from: innerWeighted) {
            return avg
        }
        return AIInkCaptureCoordinator.averageInkColor(from: allWeighted)
    }

    /// Takes the selected ink off its pages and types `text` where the first of it was, as one undo step.
    func replaceInkSelection(with text: String) -> ItemSelection? {
        settleInkTrial()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let page = pages.first(where: { inkSelection[$0.id]?.isEmpty == false }),
              let bounds = selectedInk().first?.bounds, !bounds.isNull else { return nil }
        let item = InkText.box(for: trimmed, replacing: bounds, pageSize: page.size)
        let action = String(localized: "Turn Ink into Text")
        isMovingInk = true
        let done = document.updateInk(InkLasso.removing(inkSelection, from: liveInk), actionName: action)
        isMovingInk = false
        guard done else { return nil }
        document.updateItems(onPage: page.id, actionName: action) { $0.append(item) }
        setInkSelection([:])
        return ItemSelection(pageID: page.id, itemID: item.id)
    }

    // MARK: PDF text

    /// Puts an overlay over the pages that takes the touches: one finger or the Pencil selects, two fingers still scroll.
    func setSelectingText(_ selecting: Bool) {
        guard selecting != (textOverlay != nil), isViewLoaded else { return }
        if selecting {
            select(nil)
            let overlay = TextSelectOverlay(frame: contentView.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.scale = bakedScale
            overlay.addGestureRecognizer(textPan)
            overlay.addGestureRecognizer(textTap)
            contentView.addSubview(overlay)
            if let zoomTarget { contentView.bringSubviewToFront(zoomTarget) }
            textOverlay = overlay
            let index = pendingPage ?? currentPage
            if pages.indices.contains(index), case .pdf(let file, let pdfIndex) = pages[index].background {
                let url = document.package.assetURL(file)
                Task { [pdfText] in await pdfText.prepare(file: url, index: pdfIndex) }
            }
        } else {
            textOverlay?.removeFromSuperview()
            textOverlay = nil
            textAnchor = nil
            textRequest += 1
            setTextSelection(nil)
        }
        lockDidChange()
    }

    /// The PDF page under a point of the stack, and the point on that page.
    private func pdfPage(at point: CGPoint) -> (index: Int, point: CGPoint)? {
        let index = layout.pageIndex(atY: point.y)
        guard layout.isLaidOut(index, in: pages), layout.frames[index].contains(point), case .pdf = pages[index].background else { return nil }
        return (index, CGPoint(x: point.x - layout.frames[index].minX, y: point.y - layout.frames[index].minY))
    }

    /// A drag selects from the letter it began on to the letter it has reached, the way text is selected anywhere.
    @objc private func textPanned(_ gesture: UIPanGestureRecognizer) {
        guard textOverlay != nil, bakedScale > 0 else { return }
        let point = stackPoint(gesture)
        switch gesture.state {
        case .began:
            let down = textOverlay?.touchDown.map { CGPoint(x: $0.x / bakedScale, y: $0.y / bakedScale) }
            setTextSelection(nil)
            textAnchor = pdfPage(at: down ?? point)
            fallthrough
        case .changed, .ended:
            guard let anchor = textAnchor, layout.isLaidOut(anchor.index, in: pages) else { return }
            let frame = layout.frames[anchor.index]
            let reached = CGPoint(x: min(max(point.x - frame.minX, 0), frame.width), y: min(max(point.y - frame.minY, 0), frame.height))
            requestText(.range(from: anchor.point, to: reached), onPage: anchor.index, announces: gesture.state == .ended)
            if gesture.state == .ended { textAnchor = nil }
        default:
            textAnchor = nil
        }
    }

    /// A tap selects the word under it; a tap anywhere else lets the selection go.
    @objc private func textTapped(_ gesture: UITapGestureRecognizer) {
        guard textOverlay != nil, bakedScale > 0 else { return }
        guard let hit = pdfPage(at: stackPoint(gesture)) else { return setTextSelection(nil) }
        requestText(.word(at: hit.point), onPage: hit.index, announces: true)
    }

    /// Every word on the page being read.
    func selectAllText() {
        let index = pendingPage ?? currentPage
        guard textOverlay != nil, pages.indices.contains(index) else { return }
        requestText(.everything, onPage: index, announces: true)
    }

    /// Reads the text off the main thread. Only the latest answer is shown, so a drag never waits on an earlier one.
    private func requestText(_ request: PDFTextReader.Request, onPage index: Int, announces: Bool) {
        textRequest += 1
        guard pages.indices.contains(index), case .pdf(let file, let pdfIndex) = pages[index].background else {
            setTextSelection(nil)
            if announces { AccessibilityNotification.Announcement(String(localized: "This page has no text to select")).post() }
            return
        }
        let token = textRequest, page = pages[index], url = document.package.assetURL(file)
        Task { [weak self] in
            guard let self else { return }
            let found = await pdfText.select(request, file: url, index: pdfIndex, pageSize: page.size)
            guard token == textRequest, textOverlay != nil else { return }
            setTextSelection(found.map { (page.id, $0) })
            guard announces else { return }
            let words = found?.text.split(whereSeparator: \.isWhitespace).count ?? 0
            AccessibilityNotification.Announcement(words == 0 ? String(localized: "This page has no text to select") : String(localized: "\(words) words selected")).post()
        }
    }

    private func setTextSelection(_ selection: (pageID: UUID, selection: TextSelection)?) {
        textSelection = selection
        var rects: [CGRect] = []
        if let selection, let index = index(of: selection.pageID), layout.isLaidOut(index, in: pages) {
            let frame = layout.frames[index]
            rects = selection.selection.lines.map { $0.offsetBy(dx: frame.minX, dy: frame.minY) }
        }
        textOverlay?.show(rects)
        let text = selection?.selection.text
        if session.selectedText != text { session.selectedText = text }
    }

    /// Lays a highlighter stroke over each line of the selected text, as one undo step. They are ink like any other:
    /// the eraser takes them off.
    func highlightSelectedText(_ color: HighlightColor) {
        guard let selected = textSelection, !document.isReadOnly else { return }
        setTextSelection(nil)
        let ink = PKInk(.marker, color: color.uiColor), document = document
        let strokes = selected.selection.lines.map { TextHighlight.stroke(over: $0, ink: ink) }
        document.perform {
            let drawing = await document.ink(selected.pageID)
            document.updateInk([selected.pageID: PKDrawing(strokes: drawing.strokes + strokes)], actionName: String(localized: "Highlight Text"))
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        AccessibilityNotification.Announcement(String(localized: "Text highlighted")).post()
    }

    // MARK: Find in the notebook

    func setFinding(_ finding: Bool) {
        guard finding != isFinding, isViewLoaded else { return }
        isFinding = finding
        if finding {
            select(nil)
        } else {
            findRects = [:]
            findCurrent = nil
            for slot in slots.values { showFind(in: slot) }
        }
        lockDidChange()
    }

    /// Marks every match on the pages that are showing, and brings the one being shown into view when it changes.
    func showFind(_ matches: [FindMatch], current: FindMatch?) {
        guard isFinding else { return }
        findRects = Dictionary(grouping: matches, by: \.pageID).mapValues { $0.map(\.rect) }
        let moved = current != findCurrent
        findCurrent = current
        for slot in slots.values { showFind(in: slot) }
        if moved, let current { reveal(current) }
    }

    private func showFind(in slot: PageSlotView) {
        let rects = slot.card == nil ? findRects[slot.page.id] ?? [] : []
        guard isFinding, !rects.isEmpty else {
            slot.findView?.removeFromSuperview()
            slot.findView = nil
            return
        }
        let view = slot.findView ?? FindHighlightView()
        if view.superview !== slot { slot.addSubview(view) }
        slot.bringSubviewToFront(view)
        view.frame = slot.bounds
        view.show(rects, current: findCurrent?.pageID == slot.page.id ? findCurrent?.rect : nil, scale: bakedScale,
                  onDark: slot.page.isDark(night: night))
        slot.findView = view
    }

    private func reveal(_ match: FindMatch) {
        guard let index = index(of: match.pageID) else { return }
        bring(index)
        session.pageDidChange(index)
        reveal(match.rect, onPage: index, margin: 56)
    }

    /// Scrolls just far enough to bring part of a page into what can be seen, clear of the keyboard and the zoom window.
    private func reveal(_ rect: CGRect, onPage index: Int, margin: CGFloat) {
        guard layout.isLaidOut(index, in: pages), effectiveScale > 0 else { return }
        let frame = layout.frames[index], scale = effectiveScale
        let target = CGRect(x: (frame.minX + rect.minX) * scale, y: (frame.minY + rect.minY) * scale, width: rect.width * scale, height: rect.height * scale)
        var area = readableArea
        area.size.height = max(min(area.height, view.bounds.maxY - keyboardOverlap - area.minY), 80)
        let visible = area.offsetBy(dx: scrollView.contentOffset.x, dy: scrollView.contentOffset.y)
        guard !visible.insetBy(dx: 8, dy: min(margin, max((visible.height - target.height) / 2, 0))).contains(target) else { return }
        let x = visible.minX <= target.minX && target.maxX <= visible.maxX ? scrollView.contentOffset.x : target.midX - area.midX
        let offset = clamped(CGPoint(x: x, y: target.midY - area.midY))
        let moves = Motion.slides(abs(offset.y - scrollView.contentOffset.y) + abs(offset.x - scrollView.contentOffset.x) > 0.5, fading: scrollView.layer)
        pendingPage = moves ? index : nil
        scrollView.setContentOffset(offset, animated: moves)
    }

    // MARK: Zoom window

    private var allCanvases: [PageCanvasView] { Array(canvases.values) + (zoomCanvas.map { [$0] } ?? []) }

    func setZoomWindow(_ open: Bool) {
        guard open != (zoomPanel != nil), isViewLoaded else { return }
        if open { openZoomWindow() } else { closeZoomWindow() }
    }

    private func openZoomWindow() {
        guard !isLocked, !document.isReadOnly, !pages.isEmpty else { return session.zoomWindowDidClose() }
        select(nil)
        let index = pendingPage ?? currentPage
        if !layout.isLaidOut(index, in: pages) { bring(index) }
        let panel = ZoomWindowPanel()
        panel.isLeftHanded = UserDefaults.standard.bool(forKey: SettingsKey.leftHanded)
        panel.onAction = { [weak self] in self?.zoomAction($0) }
        view.insertSubview(panel, belowSubview: laser)
        zoomPanel = panel
        let canvas = makeCanvas(requireUnifiedFail: false)
        canvas.lassoesItself = true
        syncTool(canvas)
        canvas.accessibilityIdentifier = "zoom.canvas"
        panel.host(canvas)
        zoomCanvas = canvas
        // The magnified strip sits outside the scroll view watched by strokeHold.
        let contact = StrokeHoldRecognizer()
        contact.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        contact.cancelsTouchesInView = false
        contact.delaysTouchesEnded = false
        contact.onPencilDown = { [weak self] in self?.noteBarrelPencilContact() }
        // Ink and highlighter/eraser are sibling PencilKit views under the same host.
        canvas.superview?.addGestureRecognizer(contact)
        zoomStrokeHold = contact
        let target = ZoomTargetView()
        target.pan.addTarget(self, action: #selector(zoomTargetPanned))
        target.onStep = { [weak self] in self?.zoomAction($0 > 0 ? .forward : .back) }
        scrollView.panGestureRecognizer.require(toFail: target.pan)
        contentView.addSubview(target)
        zoomTarget = target
        layoutZoomPanel()
        placeZoomWindow(onPage: index, center: visibleCenter(ofPage: index))
        updateInsets()
        revealZoomTarget()
        UIAccessibility.post(notification: .layoutChanged, argument: canvas)
    }

    private func closeZoomWindow() {
        guard zoomPanel != nil else { return }
        zoomAdvance?.cancel()
        if let canvas = zoomCanvas {
            if canvas.both.contains(where: \.isFirstResponder), !suppressAutoFirstResponder { anchor.becomeFirstResponder() }
            for canvas in canvas.both { canvas.delegate = nil }
        }
        zoomPanel?.removeFromSuperview()
        zoomTarget?.removeFromSuperview()
        zoomPanel = nil
        zoomCanvas = nil
        zoomPaper = nil
        zoomTarget = nil
        zoomWindow = nil
        session.zoomPanelLift = 0
        updateInsets()
        scrollView.contentOffset = clamped(scrollView.contentOffset)
        updateWindow(force: true)
    }

    /// At the foot of the view; the tool tray stands on it. The strip of paper keeps its height; the row of buttons
    /// over it grows with the text size.
    private func layoutZoomPanel() {
        guard let panel = zoomPanel else { return }
        let paper = min(max(view.bounds.height * 0.26, 170), 280) - ZoomWindowPanel.minimumBarHeight
        let height = paper + panel.barHeight(forWidth: view.bounds.width)
        let frame = CGRect(x: 0, y: view.bounds.maxY - height, width: view.bounds.width, height: height)
        let lift = max(height - view.safeAreaInsets.bottom, 0)
        if session.zoomPanelLift != lift { session.zoomPanelLift = lift }
        guard panel.frame != frame else { return }
        let resized = panel.frame.size != frame.size
        panel.frame = frame
        panel.layoutIfNeeded()
        if resized { resizeZoomWindow() }
    }

    /// What the window covers at the current zoom level: the shape of the strip, as wide as that level's share of the page.
    private func zoomSize(onPage index: Int) -> CGSize? {
        guard let area = zoomPanel?.canvasArea.bounds.size, area.width > 0, area.height > 0, pages.indices.contains(index) else { return nil }
        let width = pages[index].sheetSize.width * ZoomWindow.widths[zoomLevel]
        return CGSize(width: width, height: area.height * width / area.width)
    }

    private func placeZoomWindow(onPage index: Int, center: CGPoint?) {
        guard let size = zoomSize(onPage: index) else { return }
        let page = pages[index]
        zoomWindow = ZoomWindow(pageID: page.id, pageSize: page.size, center: center ?? CGPoint(x: page.size.width / 2, y: page.size.height / 2),
                                size: size, lineHeight: ZoomWindow.lineHeight(for: page, windowHeight: size.height))
        zoomReachedBand = false
        pinInk()
        showZoomWindow()
    }

    /// The strip changed shape, or the zoom level changed: the window keeps its corner and takes the new size.
    private func resizeZoomWindow() {
        guard var window = zoomWindow, let index = index(of: window.pageID), let size = zoomSize(onPage: index) else { return }
        window.resize(to: size)
        zoomWindow = window
        showZoomWindow()
    }

    /// The pages changed under the window: it closes if its page is gone, and otherwise shows the page as it now is.
    private func refreshZoomWindow() {
        guard var window = zoomWindow else { return }
        guard let index = index(of: window.pageID) else {
            closeZoomWindow()
            return session.zoomWindowDidClose()
        }
        window.fit(pageSize: pages[index].size)
        zoomWindow = window
        showZoomWindow()
    }

    /// Puts the strip's canvas, the paper behind it and the outline on the page where the window now is.
    private func showZoomWindow() {
        guard let window = zoomWindow, let panel = zoomPanel, let canvas = zoomCanvas, let index = index(of: window.pageID) else { return }
        let page = pages[index], area = panel.canvasArea.bounds
        guard area.width > 0, window.rect.width > 0 else { return }
        let scale = area.width / window.rect.width
        let size = CGSize(width: page.size.width * scale, height: page.size.height * scale)
        canvas.place(frame: area, content: size, offset: CGPoint(x: window.rect.minX * scale, y: window.rect.minY * scale), scale: scale)
        canvas.paperIsDark = page.isDark(night: night)
        canvas.overrideUserInterfaceStyle = page.inkAppearance(night: night)
        canvas.accessibilityLabel = String(localized: "Zoom window, page \(index + 1)")
        if canvas.pageID != page.id { loadZoomInk(page.id, into: canvas) }
        panel.setTitle(String(localized: "Zoom Window · Page \(index + 1)"))
        panel.setEnabled(zoomLevel > 0, for: .closer)
        panel.setEnabled(zoomLevel < ZoomWindow.widths.count - 1, for: .further)

        showZoomPaper(page, rect: window.rect, scale: scale, in: panel)
        layoutZoomTarget()
    }

    /// The strip's paper is drawn in pieces off the main thread, like the page's, and the pieces are kept as the window moves.
    private func showZoomPaper(_ page: NotebookPage, rect: CGRect, scale: CGFloat, in panel: ZoomWindowPanel) {
        var look = page
        look.inkHash = nil
        if zoomPaper?.page != look || zoomPaper?.night != night || zoomPaper?.links != linkTitles || zoomPaper?.unit != scale {
            // The paper shown before stays under the new until that is drawn, unless it is another page's.
            if zoomPaper?.page.id != page.id { panel.paper.subviews.forEach { $0.removeFromSuperview() } }
            let paper = PagePaperView(page: look, assets: document.package.assetsDirectory, night: night, items: true, links: linkTitles)
            paper.fit(unit: scale, zoom: 1)
            let previous = panel.paper.subviews
            paper.onDrawn = { [weak paper] in
                previous.forEach { $0.removeFromSuperview() }
                paper?.onDrawn = nil
            }
            panel.paper.addSubview(paper)
            panel.paper.backgroundColor = PageRenderer.paperColor(look.effectivePaperColor, night: look.turnsDark(night))
            zoomPaper = paper
        }
        // On whole pixels, so the pieces are shown as drawn.
        let pixel = max(traitCollection.displayScale, 1)
        for case let paper as PagePaperView in panel.paper.subviews where paper.unit > 0 {
            paper.fit(unit: paper.unit, zoom: scale / paper.unit)
            paper.center = CGPoint(x: (-rect.minX * scale * pixel).rounded() / pixel, y: (-rect.minY * scale * pixel).rounded() / pixel)
        }
        let shown = rect.scaled(by: scale)
        zoomPaper?.show(near: shown.insetBy(dx: -shown.width / 4, dy: 0), density: pixel)
    }

    private func loadZoomInk(_ pageID: UUID, into canvas: PageCanvasView) {
        canvas.pageID = pageID
        if let ink = document.loadedInk(pageID) { return showZoomInk(ink, in: canvas) }
        canvas.isLoaded = false
        setDrawingEnabled(false, canvas)
        Task { [weak self] in
            guard let self else { return }
            let ink = await document.ink(pageID)
            if zoomCanvas === canvas, canvas.pageID == pageID, !canvas.isLoaded { showZoomInk(document.loadedInk(pageID) ?? ink, in: canvas) }
        }
    }

    private func showZoomInk(_ ink: PKDrawing, in canvas: PageCanvasView) {
        applyingDrawing {
            canvas.ink = ink
            canvas.strokeCount = nil
        }
        canvas.isLoaded = true
        for canvas in canvas.both { canvas.tileChecks = 2 }
        setDrawingEnabled(canHandwriteOnCanvas, canvas)
    }

    private func layoutZoomTarget() {
        guard let target = zoomTarget else { return }
        guard let window = zoomWindow, let index = index(of: window.pageID), layout.isLaidOut(index, in: pages) else { return target.isHidden = true }
        let frame = layout.frames[index], scale = bakedScale
        target.isHidden = false
        target.frame = CGRect(x: (frame.minX + window.rect.minX) * scale, y: (frame.minY + window.rect.minY) * scale,
                              width: window.rect.width * scale, height: window.rect.height * scale)
        target.setNeedsLayout()
        target.accessibilityPlace = String(localized: "Page \(index + 1)")
        contentView.bringSubviewToFront(target)
    }

    private func revealZoomTarget() {
        guard let window = zoomWindow, let index = index(of: window.pageID) else { return }
        reveal(window.rect.insetBy(dx: 0, dy: -ZoomTargetView.tabSize.height / max(bakedScale, 0.1)), onPage: index, margin: 12)
    }

    private func zoomAction(_ action: ZoomWindowPanel.Action) {
        zoomAdvance?.cancel()
        switch action {
        case .back: moveZoomWindow { $0.back() }
        case .forward: moveZoomWindow(orTurnPage: true) { $0.advance() }
        case .newLine: moveZoomWindow(orTurnPage: true) { $0.newLine() }
        case .here:
            let index = pendingPage ?? currentPage
            if layout.isLaidOut(index, in: pages) { placeZoomWindow(onPage: index, center: visibleCenter(ofPage: index)) }
        case .closer, .further:
            zoomLevel = min(max(zoomLevel + (action == .closer ? -1 : 1), 0), ZoomWindow.widths.count - 1)
            resizeZoomWindow()
            revealZoomTarget()
        case .close:
            closeZoomWindow()
            session.zoomWindowDidClose()
        }
    }

    /// Moves the window. One that can go no further down its page starts at the top of the next, if it is asked to.
    private func moveZoomWindow(orTurnPage: Bool = false, _ change: (inout ZoomWindow) -> Bool) {
        guard var window = zoomWindow else { return }
        zoomReachedBand = false
        if change(&window) {
            zoomWindow = window
            showZoomWindow()
        } else if orTurnPage, window.isAtPageEnd, let index = index(of: window.pageID), !isSolo, pages.indices.contains(index + 1), !pages[index + 1].isBoard {
            let size = window.rect.size
            bring(index + 1)
            placeZoomWindow(onPage: index + 1, center: CGPoint(x: window.lineStart + size.width / 2, y: size.height / 2 + window.lineHeight))
        } else {
            return
        }
        revealZoomTarget()
    }

    /// Ink that reaches the band on the right moves the window on, once the pen has rested.
    private func zoomStrokeEnded(_ canvas: PageCanvasView, before: PKDrawing?) {
        guard let window = zoomWindow, canvas.tool is PKInkingTool, let stroke = addedStroke(on: canvas, since: before) else { return }
        if window.reachesAdvanceBand(stroke.renderBounds) { zoomReachedBand = true }
        guard zoomReachedBand else { return }
        zoomAdvance?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.moveZoomWindow(orTurnPage: true) { $0.advance() } }
        zoomAdvance = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ZoomWindow.rest, execute: work)
    }

    @objc private func zoomTargetPanned(_ gesture: UIPanGestureRecognizer) {
        guard var window = zoomWindow, bakedScale > 0 else { return }
        switch gesture.state {
        case .began:
            zoomAdvance?.cancel()
            zoomDragOrigin = window.rect.origin
        case .changed, .ended:
            guard let origin = zoomDragOrigin else { return }
            let moved = gesture.translation(in: contentView)
            window.move(to: CGPoint(x: origin.x + moved.x / bakedScale, y: origin.y + moved.y / bakedScale))
            zoomWindow = window
            zoomReachedBand = false
            showZoomWindow()
            if gesture.state == .ended { zoomDragOrigin = nil }
        default:
            zoomDragOrigin = nil
        }
    }

    // MARK: Replaying a recording

    /// Shows the page as it was at `time` into the recording: ink written later is faint. Nil ends the replay.
    func showReplay(_ timeline: ReplayTimeline?, at time: TimeInterval) {
        let changed = (replay == nil) != (timeline == nil)
        replay = timeline.map { ($0, time) }
        if changed {
            undoProxy.isSuspended = replay != nil || isPresenting
            if replay != nil { select(nil) }
            lockDidChange()
        }
        for (id, canvas) in canvases where canvas.isLoaded {
            let written = replay.flatMap { $0.timeline.hasInk(onPage: id) ? $0.timeline.written(onPage: id, by: time) : nil }
            guard written != replayPages[id]?.written, let ink = document.loadedInk(id) else { continue }
            applyingDrawing { canvas.ink = replayed(ink, on: id) }
        }
        if replay == nil { replayPages = [:] }
    }

    private func replayed(_ ink: PKDrawing, on pageID: UUID?) -> PKDrawing {
        guard let pageID else { return ink }
        guard let replay, replay.timeline.hasInk(onPage: pageID) else {
            replayPages[pageID] = nil
            return ink
        }
        return replayPages[pageID, default: ReplayInk.Page(ink, order: replay.timeline.strokes(onPage: pageID))]
            .drawing(written: replay.timeline.written(onPage: pageID, by: replay.time))
    }

    /// A tap on ink written during the recording jumps the sound to when it was written.
    private func seekReplay(to point: CGPoint) {
        guard let replay, bakedScale > 0 else { return }
        let local = contentView.convert(point, from: scrollView)
        for slot in slots.values where slot.frame.contains(local) && slot.card == nil {
            let onPage = CGPoint(x: (local.x - slot.frame.minX) / bakedScale, y: (local.y - slot.frame.minY) / bakedScale)
            guard let ink = document.loadedInk(slot.page.id), let stroke = ReplayInk.stroke(at: onPage, in: ink),
                  let time = replay.timeline.time(ofStroke: stroke, onPage: slot.page.id) else { return }
            session.seekReplay(to: time)
        }
    }

    // MARK: Single flow

    func setPageFlow(_ flow: PageFlow) {
        guard flow != pageFlow else { return }
        pageFlow = flow
        reflow()
    }

    /// The layout as things stand: the open whiteboard alone, the shown page alone in single flow, or the stack.
    private func rebuildLayout() {
        if isSingle, singleID.flatMap(index(of:)) == nil, !pages.isEmpty { singleID = pages[min(max(session.currentPage, 0), pages.count - 1)].id }
        layout = PageStackLayout(pages: pages, solo: soloID.flatMap(index(of:)), single: isSingle ? singleID.flatMap(index(of:)) : nil)
    }

    /// Lays the pages out in the flow that holds now, at the page that is shown. An open whiteboard stays as it is;
    /// the stack behind it follows the flow once it closes.
    private func reflow() {
        guard lastBounds != .zero else { return rebuildLayout() }
        if isSolo { return }
        cancelEndPull()
        let page = pendingPage ?? currentPage
        if let window = zoomWindow, index(of: window.pageID) != page {
            closeZoomWindow()
            session.zoomWindowDidClose()
        }
        select(nil)
        clearInkSelection()
        rememberView()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        if view.window != nil { Motion.crossFade(scrollView.layer) }
        for slot in Array(slots.keys) { removeSlot(slot) }
        singleID = pages.indices.contains(page) ? pages[page].id : nil
        rebuildLayout()
        canvasWindow = nil
        pendingPage = nil
        measure()
        bake(zoom: zoom)
        scrollToPage(page, animated: false)
        updateWindow(force: true)
        revealZoomTarget()
    }

    /// Single flow: shows a page on its own, sliding it in from the side it lies on. The page already shown goes
    /// back to its top, as a page in the stack does.
    private func turn(to index: Int, animated: Bool) {
        guard pages.indices.contains(index), let from = layout.single else { return }
        // Before the first layout the page is only noted; that layout goes to it.
        guard lastBounds != .zero else {
            singleID = pages[index].id
            return rebuildLayout()
        }
        if from == index {
            let target = clamped(CGPoint(x: scrollView.contentOffset.x, y: pageTopOffset(index)))
            let moves = Motion.slides(animated && abs(target.y - scrollView.contentOffset.y) > 0.5, fading: scrollView.layer)
            pendingPage = moves ? index : nil
            scrollView.setContentOffset(target, animated: moves)
            if !moves { updateWindow() }
            return
        }
        let slides = animated && view.window != nil
        let leaving = slides && !UIAccessibility.isReduceMotionEnabled ? scrollView.snapshotView(afterScreenUpdates: false) : nil
        if slides, leaving == nil { Motion.crossFade(scrollView.layer) }
        select(nil)
        clearInkSelection()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        for id in Array(slots.keys) where id != pages[index].id { removeSlot(id) }
        singleID = pages[index].id
        rebuildLayout()
        canvasWindow = nil
        pendingPage = nil
        measure()
        bake(zoom: zoom)
        scrollView.contentOffset = clamped(CGPoint(x: -scrollView.contentInset.left, y: pageTopOffset(index)))
        updateWindow(force: true)
        session.pageDidChange(index)
        if let leaving { slide(leaving, forward: index > from) }
    }

    /// The old page's picture slides off while the new page comes in behind it from the other side.
    private func slide(_ leaving: UIView, forward: Bool) {
        let width = view.bounds.width
        leaving.frame = scrollView.frame
        view.insertSubview(leaving, aboveSubview: scrollView)
        scrollView.transform = CGAffineTransform(translationX: forward ? width : -width, y: 0)
        UIView.animate(withDuration: Motion.standardDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            leaving.transform = CGAffineTransform(translationX: forward ? -width : width, y: 0)
            self.scrollView.transform = .identity
        } completion: { _ in
            leaving.removeFromSuperview()
        }
    }

    /// Turns to the page before or after the one shown. False at the first and last page, which only bounce.
    @discardableResult
    private func turnPage(by delta: Int) -> Bool {
        guard let shown = layout.single, pages.indices.contains(shown + delta) else { return false }
        if isPresenting {
            present(page: shown + delta)
        } else {
            turn(to: shown + delta, animated: true)
        }
        AccessibilityNotification.Announcement(String(localized: "Page \(shown + delta + 1) of \(pages.count)")).post()
        return true
    }

    /// The sides of the page the view was at when the last drag began. Within a page wider than the view a drag
    /// pans to a side first; only the next swipe, begun at that side, turns.
    private var edgesAtDragStart: (left: Bool, right: Bool) = (false, false)

    private var sideOffsets: (minX: CGFloat, maxX: CGFloat) {
        let inset = scrollView.contentInset
        let minX = -inset.left
        return (minX, max(minX, scrollView.contentSize.width + inset.right - scrollView.bounds.width))
    }

    private func noteEdges() {
        let (minX, maxX) = sideOffsets, x = scrollView.contentOffset.x
        edgesAtDragStart = (x <= minX + 1, x >= maxX - 1)
    }

    /// A swipe that ended past a side of the page the view was already at turns it: a good way past, or a flick.
    private func swipedTurn() -> Int? {
        guard layout.single != nil, !scrollView.isZooming else { return nil }
        let (minX, maxX) = sideOffsets, x = scrollView.contentOffset.x
        let over = x > maxX && edgesAtDragStart.right ? x - maxX : x < minX && edgesAtDragStart.left ? x - minX : 0
        guard over != 0 else { return nil }
        let speed = scrollView.panGestureRecognizer.velocity(in: scrollView).x
        let flick = over > 0 ? speed < -Self.turnFlick : speed > Self.turnFlick
        guard abs(over) >= Self.turnDistance || (abs(over) >= Self.turnNudge && flick) else { return nil }
        return over > 0 ? 1 : -1
    }

    private static let turnDistance: CGFloat = 60
    private static let turnNudge: CGFloat = 16
    private static let turnFlick: CGFloat = 300

    /// VoiceOver turns the page from the page itself in single flow, and adds a page from the last one.
    private func offerPageActions() {
        let turns: [UIAccessibilityCustomAction] = layout.single == nil ? [] : [
            UIAccessibilityCustomAction(name: String(localized: "Next Page")) { [weak self] _ in self?.turnPage(by: 1) ?? false },
            UIAccessibilityCustomAction(name: String(localized: "Previous Page")) { [weak self] _ in self?.turnPage(by: -1) ?? false },
        ]
        let add = UIAccessibilityCustomAction(name: String(localized: "Add Page")) { [weak self] _ in
            guard let self, canAddAtEnd else { return false }
            addPageAtEnd()
            return true
        }
        let lastID = canAddAtEnd ? pages.last?.id : nil
        for (id, slot) in slots {
            let actions = turns + (id == lastID ? [add] : [])
            let wanted = actions.isEmpty ? nil : actions, names = wanted?.map(\.name)
            if let canvas = slot.canvas, canvas.pageActions?.map(\.name) != names { canvas.pageActions = wanted }
            if let card = slot.card, card.accessibilityCustomActions?.map(\.name) != names { card.accessibilityCustomActions = wanted }
        }
    }

    // MARK: Adding a page at the end

    /// Pages can be added from the pages themselves: not while they are locked or read only, or a whiteboard is open.
    private var canAddAtEnd: Bool { !isLocked && !document.isReadOnly && !isSolo && !pages.isEmpty }

    /// The pull also sits out a zoom, typing, ink being held or shaped, and every page but the last in single flow.
    /// It is off on the Mac, where a trackpad's scroll and its momentum haven't been tried with it.
    private var canPullToAdd: Bool {
        !Device.isMac && canAddAtEnd && !scrollView.isZooming && !scrollView.isZoomBouncing && textView == nil
            && lassoMoveOrigin == nil && inkShaping == nil && reshaping == nil && (layout.single.map { $0 == pages.count - 1 } ?? true)
    }

    /// Adds a page like the last one at the end and shows it, saying which page it is.
    private func addPageAtEnd() {
        session.addPageAtEnd()
        AccessibilityNotification.Announcement(String(localized: "Page \(document.pages.count) of \(document.pages.count)")).post()
    }

    /// The scroll along the way the pull goes: down the stack, or sideways past a page on its own.
    private var pullOffset: CGFloat { layout.single == nil ? scrollView.contentOffset.y : scrollView.contentOffset.x }

    /// Where that scroll is at the end of the last page.
    private var pullEnd: CGFloat {
        layout.single == nil ? max(-scrollView.contentInset.top, scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height)
            : sideOffsets.maxX
    }

    /// The view is given the paper and scale as the drag begins, so its paper is drawn before it shows. In single
    /// flow the next page comes in from the right in every language, and so does its sheet.
    private func beginEndPull() {
        endPullLift = 0
        endPull.begin(at: pullOffset, end: pullEnd, allowed: canPullToAdd)
        guard endPull.isPulling else { return }
        endPullFalls = false
        endPullView.side = layout.single == nil ? .below : .trailing
        let direction: UISemanticContentAttribute = layout.single == nil ? .unspecified : .forceLeftToRight
        if endPullView.semanticContentAttribute != direction { endPullView.semanticContentAttribute = direction }
        endPullView.page = document.newPageAtEnd()
        endPullView.scale = effectiveScale
    }

    /// Moves and fills the view as the drag goes; nothing else is laid out.
    private func trackEndPull() {
        if endPullFalls { endPullView.frame = endPullFrame(room: pullOffset - pullEnd) }
        guard endPull.isPulling else { return }
        let offset = pullOffset, room = offset - pullEnd
        if endPull.move(to: offset) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        guard room > 0 || !endPullView.isHidden else { return }
        endPullView.frame = endPullFrame(room: room)
        endPullView.progress = endPull.progress
        endPullView.isHidden = false
    }

    /// Under the last page and the iPhone's card, or beside the page on its own.
    private func endPullFrame(room: CGFloat) -> CGRect {
        let scale = effectiveScale
        if let single = layout.single {
            return PageEndPullGesture.frame(.trailing, page: layout.frames[single].scaled(by: scale), edge: scrollView.contentSize.width, room: room)
        }
        let card = addPageCard?.isHidden == false ? addPageRoom : 0
        return PageEndPullGesture.frame(.below, page: (layout.frames.last ?? .zero).scaled(by: scale), edge: scrollView.contentSize.height + card, room: room)
    }

    /// The finger lifted: armed and let go rather than flung, the page is added once the scroll has let go; otherwise
    /// the view falls back with the pages. Says whether a page is being added.
    private func finishEndPull() -> Bool {
        let pulled = endPull.isPulling
        let adds = endPull.end(velocity: endPullLift) && scrollView.panGestureRecognizer.state != .cancelled && canPullToAdd
        if pulled { settleEndPull(added: adds) }
        guard adds else { return false }
        let count = pages.count
        DispatchQueue.main.async { [weak self] in
            guard let self, pages.count == count, canAddAtEnd else { return }
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            addPageAtEnd()
        }
        return true
    }

    private func cancelEndPull() {
        let pulled = endPull.isPulling
        endPull.cancel()
        if pulled { settleEndPull(added: false) }
        endPullFalls = false
    }

    private func settleEndPull(added: Bool) {
        guard !endPullView.isHidden else { return }
        endPullFalls = !added
        endPullView.settle(added: added) { [weak self] in
            guard let self, !endPull.isPulling else { return }
            endPullFalls = false
            endPullView.isHidden = true
        }
    }

    // MARK: Presenting

    /// While presenting, whatever writes in the editor points instead: the Pencil always, a finger when fingers draw.
    private var fingersPoint: Bool {
        switch drawingPolicy {
        case .anyInput: true
        case .pencilOnly: false
        default: !UIPencilInteraction.prefersPencilOnlyDrawing
        }
    }

    func setPresenting(_ presenting: Bool) {
        guard presenting != isPresenting else { return }
        isPresenting = presenting
        IdleTimer.shared.hold(presenting || isExternalMirroring, by: self)
        laserGesture.isEnabled = presenting || isLaserToolActive
        laser.clear()
        invalidateExternalProjectionCache()
        if presenting {
            if !isCovered {
                ExternalDisplay.shared.begin(for: self)
            }
        } else if !isExternalMirroring {
            ExternalDisplay.shared.end(for: self)
        }
        if presenting { select(nil) }
        undoProxy.isSuspended = presenting || replay != nil
        lockDidChange()
        guard isViewLoaded, lastBounds != .zero else { return }
        if presenting {
            rememberView(evenPresenting: true)
            updateInsets()
            present(page: currentPage)
        } else {
            let page = currentPage
            updateInsets()
            if isSolo {
                placeBoard()
            } else {
                bake(zoom: stackZoom)
                scrollToPage(page, animated: false)
            }
            updateWindow(force: true)
        }
    }

    func didYieldExternalDisplay() {
        userManuallyStoppedExternalMirroring = true
        isExternalMirroring = false
        session.ownsExternalProjection = false
        invalidateExternalProjectionCache()
        IdleTimer.shared.hold(isPresenting, by: self)
    }

    /// 独立开关纸张/PDF 外接屏纯净镜像（边投屏边书写，切笔不断开投影）。
    func setExternalProjectionActive(_ active: Bool) {
        if active && (isCovered || isLeavingStack || isBeingDismissed) { return }
        if !active {
            userManuallyStoppedExternalMirroring = true
        } else {
            userManuallyStoppedExternalMirroring = false
        }
        guard active != isExternalMirroring else { return }
        isExternalMirroring = active
        session.ownsExternalProjection = active
        IdleTimer.shared.hold(isPresenting || isExternalMirroring, by: self)
        invalidateExternalProjectionCache()
        if active {
            ExternalDisplay.shared.begin(for: self)
            mirrorPresentation()
        } else if !isPresenting {
            ExternalDisplay.shared.end(for: self)
        }
    }

    /// 独立切换纸张/PDF 激光笔工具（仅锁定当前页书写，切回钢笔不断开外接投屏）。
    func setLaserModeActive(_ active: Bool) {
        guard active != isLaserToolActive else { return }
        isLaserToolActive = active
        laserGesture.isEnabled = isPresenting || isLaserToolActive
        if !active {
            laser.clear()
            if isExternalMirroring || isPresenting {
                mirrorLaser(.cleared, ipadPoint: nil)
            }
        }
        lockDidChange()
        updateScrollTouches()
    }

    func setLaserStyle(_ settings: LaserSettings) {
        currentLaserSettings = settings
        laser.apply(settings: settings)
    }

    func setActiveDashStyle(_ style: StrokeDashStyle) {
        activeDashStyle = style
        activeWritingStyle.dashStyle = style
        if !isUnifiedTouchDown {
            unifiedPreviewView.activeBrush = activeUnifiedBrushConfiguration
        }
    }

    func setWritingStyle(_ style: IBWritingStyleState) {
        activeWritingStyle = style
        activeDashStyle = style.dashStyle
        if case .pen = toolbox.choice, let pen = toolbox.pen {
            lastSyncedToolboxPenSignature = (pen.ink, pen.color, pen.width)
        }
        if !isUnifiedTouchDown {
            unifiedPreviewView.activeBrush = activeUnifiedBrushConfiguration
        }
        syncUnifiedPencilCaptureState()
    }

    func setPaperInteractiveToolMode(_ mode: PaperInteractiveToolMode) {
        guard mode != paperInteractiveToolMode else {
            updateInteractiveToolOverlay()
            return
        }
        paperInteractiveToolMode = mode
        if mode != .none {
            cancelUnifiedStroke()
            clearInkSelection()
            if session.selection != nil { select(nil) }
        }
        for canvas in canvases.values where canvas.isLoaded {
            setDrawingEnabled(canHandwriteOnCanvas, canvas)
        }
        if let zoomCanvas, zoomCanvas.isLoaded {
            setDrawingEnabled(canHandwriteOnCanvas, zoomCanvas)
        }
        syncAllStickyNoteTools()
        updateInteractiveToolOverlay()
        syncUnifiedPencilCaptureState()
    }

    func setTapeToolConfiguration(style: TapeStyle, bandWidth: CGFloat) {
        activeTapeColor = TapeColor.from(style: style)
        activeTapeBandWidth = max(16, min(72, bandWidth))
    }

    func setStickyNoteToolStyle(_ style: StickyNotePaperStyle) {
        activeStickyNoteToolStyle = style
    }

    var canvasViewportBounds: CGRect {
        view.bounds
    }

    /// 与离屏截图、工具命中和 PencilKit 提交共享同一视口。连续模式下可同时有多张纸。
    var liveVoiceVisiblePages: [(index: Int, frame: CGRect)] {
        guard isViewLoaded, bakedScale > 0 else { return [] }
        return pages.indices.compactMap { i in
            guard layout.isLaidOut(i, in: pages), layout.frames.indices.contains(i) else { return nil }
            let frame = view.convert(layout.frames[i].scaled(by: bakedScale), from: contentView)
            let visible = frame.intersection(view.bounds)
            guard visible.width >= 4, visible.height >= 4 else { return nil }
            return (i, frame)
        }
    }

    func visibleLivePlots(staged: (UUID) -> [PKStroke]) -> [LiveVoicePlot] {
        liveVoiceVisiblePages.flatMap { index, frame in
            let page = pages[index]
            let scale = frame.width / max(1, page.size.width)
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: frame.minX, ty: frame.minY)
            let strokes = (canvas(forPage: index)?.ink ?? document.loadedInk(page.id))?.strokes ?? []
            let pending = staged(page.id)
            return LiveVoicePlot.read(pending.isEmpty ? strokes : strokes + pending, toViewport: transform,
                                      clip: frame.intersection(view.bounds), pageIndex: index)
        }
    }

    func visibleLivePolygons(staged: (UUID) -> [PKStroke]) -> [LiveVoicePolygon] {
        var polygons: [LiveVoicePolygon] = []
        for (index, frame) in liveVoiceVisiblePages {
            let page = pages[index]
            let scale = frame.width / max(1, page.size.width)
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: frame.minX, ty: frame.minY)
            let ink = canvas(forPage: index)?.ink ?? document.loadedInk(page.id)
            let pending = staged(page.id)
            let strokes = ink?.strokes ?? []
            polygons += LiveVoicePolygon.read(pending.isEmpty ? strokes : strokes + pending,
                on: .paper(index: index), toViewport: transform, visible: frame.intersection(view.bounds))
            for note in page.stickyNotes {
                polygons += LiveVoicePolygon.read(note: note, card: slots[page.id]?.stickyNoteViews[note.id],
                                                   viewport: view, frame: note.rect.applying(transform))
            }
        }
        return polygons
    }

    func visiblePDFTextLines() async -> [(String, CGRect)] {
        var lines: [(String, CGRect)] = []
        for (index, _) in liveVoiceVisiblePages {
            let page = pages[index]
            guard case .pdf(let file, let pdfIndex) = page.background else { continue }
            let items = await pdfText.textLandmarks(file: document.package.assetURL(file), index: pdfIndex, pageSize: page.size)
            guard pages.indices.contains(index), pages[index].id == page.id else { continue }
            for (text, rect) in items {
                guard let projected = convertPageRectToViewport(rect, pageIndex: index) else { continue }
                let visible = projected.intersection(view.bounds)
                guard visible.width >= 8, visible.height >= 5 else { continue }
                lines.append((text, visible))
                if lines.count == 28 { return lines }
            }
        }
        return lines
    }

    /// 提取当前可见 PDF 页面中的精确独立填空槽（`B1..Bn`，归一化至当前视口坐标系，供 Skydive 精准填空零偏位）。
    func visiblePDFFillBlankSlots() async -> [RealtimeBlankSlot] {
        guard isViewLoaded, view.bounds.width > 10, view.bounds.height > 10 else { return [] }
        let vp = view.bounds
        var results: [RealtimeBlankSlot] = []
        for (index, _) in liveVoiceVisiblePages {
            let page = pages[index]
            guard case .pdf(let file, let pdfIndex) = page.background else { continue }
            let pageSlots = await pdfText.fillBlankLandmarks(
                file: document.package.assetURL(file),
                index: pdfIndex,
                pageSize: page.size
            )
            guard pages.indices.contains(index), pages[index].id == page.id else { continue }
            for slot in pageSlots {
                guard let projected = convertPageRectToViewport(slot.rect, pageIndex: index) else { continue }
                let visible = projected.intersection(vp)
                guard visible.width >= 18, visible.height >= 8 else { continue }
                guard let base = convertPagePointToViewport(CGPoint(x: slot.rect.midX, y: slot.baselineY), pageIndex: index),
                      base.y >= vp.minY, base.y <= vp.maxY else { continue }
                let baseY = Double((base.y - vp.minY) / vp.height)
                results.append(RealtimeBlankSlot(
                    id: "B\(results.count + 1)",
                    lineText: slot.lineText,
                    slotIndexInLine: slot.slotIndexInLine,
                    bounds: RealtimeNormRect.from(rect: visible, in: vp),
                    baselineY: min(max(baseY, 0), 1)
                ))
                if results.count >= 32 { return results }
            }
        }
        return results
    }

    // MARK: Wave B EditorCanvasControlling 扩展覆写（便签删移改、真套索选区、文本框改移删、清胶带、外屏激光同步）

    @discardableResult
    func deleteStickyNote(id stickyNoteID: UUID?) -> UUID? {
        guard !document.isReadOnly, let found = locateStickyNote(id: stickyNoteID) else { return nil }
        deleteStickyNote(id: found.note.id, onPage: found.pageID)
        invalidateExternalProjectionCache(for: found.pageID, keepImageUntilRerendered: true)
        mirrorPresentation()
        return found.note.id
    }

    @discardableResult
    func deleteAllStickyNotesOnCurrentPage() -> Int {
        guard !document.isReadOnly, pages.indices.contains(currentPage) else { return 0 }
        let page = pages[currentPage]
        let count = page.stickyNotes.count
        guard count > 0 else { return 0 }
        document.updateStickyNotes(onPage: page.id, actionName: "清空便签") { notes in
            notes.removeAll()
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return count
    }

    @discardableResult
    func moveStickyNote(id stickyNoteID: UUID?, toViewportRect viewportRect: CGRect) -> Bool {
        guard !document.isReadOnly,
              let found = locateStickyNote(id: stickyNoteID),
              pages.indices.contains(found.pageIndex),
              let pageRect = convertViewportRectToPage(viewportRect, pageIndex: found.pageIndex) else {
            return false
        }
        let page = pages[found.pageIndex]
        let clampedW = min(max(pageRect.width, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth)
        let clampedH = min(max(pageRect.height, StickyNoteAnnotation.minSize.height), StickyNoteAnnotation.maxHeight)
        let x = min(max(8, pageRect.minX), max(8, page.size.width - clampedW - 8))
        let y = min(max(8, pageRect.minY), max(8, page.size.height - clampedH - 8))
        var updated = found.note
        updated.rect = CGRect(x: x, y: y, width: clampedW, height: clampedH)
        updated.updatedAt = Date()
        commitStickyNoteUpdate(updated, onPage: found.pageID, actionName: "移动便签")
        invalidateExternalProjectionCache(for: found.pageID, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func updateStickyNoteMetadata(id stickyNoteID: UUID?, title: String?, style: StickyNotePaperStyle?) -> Bool {
        guard !document.isReadOnly, let found = locateStickyNote(id: stickyNoteID) else { return false }
        var updated = found.note
        if let title, !title.isEmpty { updated.title = title }
        if let style { updated.style = style }
        updated.updatedAt = Date()
        commitStickyNoteUpdate(updated, onPage: found.pageID, actionName: "更新便签")
        invalidateExternalProjectionCache(for: found.pageID, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func selectLassoRegionForLiveVoice(
        mode: String,
        viewportRect: CGRect?,
        viewportPolygon: [CGPoint]
    ) -> (ok: Bool, strokeCount: Int, bounds: CGRect?) {
        guard isViewLoaded, bakedScale > 0, !document.isReadOnly else {
            return (false, 0, nil)
        }
        let vpOutline: [CGPoint]
        if viewportPolygon.count >= 3 {
            vpOutline = viewportPolygon
        } else if let r = viewportRect, !r.isNull, !r.isEmpty {
            vpOutline = [
                CGPoint(x: r.minX, y: r.minY),
                CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY),
                CGPoint(x: r.minX, y: r.maxY)
            ]
        } else {
            return (false, 0, nil)
        }
        session.enter(.selecting)
        let stackOutline = vpOutline.map { pt -> CGPoint in
            let inContent = contentView.convert(pt, from: view)
            return CGPoint(x: inContent.x / bakedScale, y: inContent.y / bakedScale)
        }
        catchInk(inside: stackOutline)
        let count = session.inkSelectionCount
        return (count > 0, count, session.inkSelectionViewportRect ?? viewportRect)
    }

    @discardableResult
    func editTextBoxForLiveVoice(
        atViewportPoint point: CGPoint?,
        text: String,
        colorHex: String?,
        fontSizePt: Double?
    ) -> Bool {
        guard !document.isReadOnly,
              let target = liveVoicePaperTarget(at: point, fallbackPageIndex: session.currentPage) else {
            return false
        }
        let page = target.page
        let candidates = page.items.filter { $0.text != nil }
        guard !candidates.isEmpty else { return false }
        let hit: PageItem? = {
            if let local = target.point {
                return candidates.reversed().first { $0.contains(local, slop: 16 * viewportToPagePointScale) }
                    ?? candidates.min(by: { hypot($0.center.x - local.x, $0.center.y - local.y) < hypot($1.center.x - local.x, $1.center.y - local.y) })
            }
            return candidates.last
        }()
        guard let item = hit, var box = item.text else { return false }
        let scale = max(effectiveScale, 0.1)
        box.string = text
        if let fontSizePt {
            box.fontSize = min(max(CGFloat(fontSizePt) / scale, TextBox.fontSizes.lowerBound), TextBox.fontSizes.upperBound)
        }
        var updated = item
        updated.content = .text(box)
        updated = updated.fittedToText()
        document.updateItems(onPage: page.id, actionName: "AI 修改文本框") { items in
            if let idx = items.firstIndex(where: { $0.id == updated.id }) {
                items[idx] = updated
            }
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func moveTextBoxForLiveVoice(fromViewportPoint point: CGPoint?, toViewportPoint endPoint: CGPoint) -> Bool {
        guard !document.isReadOnly,
              let target = liveVoicePaperTarget(at: point ?? endPoint, fallbackPageIndex: session.currentPage),
              let destLocal = convertViewportPointToPage(endPoint, pageIndex: target.index) else {
            return false
        }
        let page = target.page
        let candidates = page.items.filter { $0.text != nil }
        guard !candidates.isEmpty else { return false }
        let hit: PageItem? = {
            if let srcPt = point, let srcLocal = convertViewportPointToPage(srcPt, pageIndex: target.index) {
                return candidates.reversed().first { $0.contains(srcLocal, slop: 16 * viewportToPagePointScale) }
                    ?? candidates.min(by: { hypot($0.center.x - srcLocal.x, $0.center.y - srcLocal.y) < hypot($1.center.x - srcLocal.x, $1.center.y - srcLocal.y) })
            }
            return candidates.last
        }()
        guard var updated = hit else { return false }
        let halfW = updated.size.width * 0.5
        let halfH = updated.size.height * 0.5
        updated.center = CGPoint(
            x: min(max(halfW + 8, destLocal.x), max(halfW + 8, page.size.width - halfW - 8)),
            y: min(max(halfH + 8, destLocal.y), max(halfH + 8, page.size.height - halfH - 8))
        )
        document.updateItems(onPage: page.id, actionName: "AI 移动文本框") { items in
            if let idx = items.firstIndex(where: { $0.id == updated.id }) {
                items[idx] = updated
            }
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func deleteTextBoxForLiveVoice(atViewportPoint point: CGPoint?) -> Bool {
        guard !document.isReadOnly,
              let target = liveVoicePaperTarget(at: point, fallbackPageIndex: session.currentPage) else {
            return false
        }
        let page = target.page
        let candidates = page.items.filter { $0.text != nil }
        guard !candidates.isEmpty else { return false }
        let hit: PageItem? = {
            if let local = target.point {
                return candidates.reversed().first { $0.contains(local, slop: 16 * viewportToPagePointScale) }
                    ?? candidates.min(by: { hypot($0.center.x - local.x, $0.center.y - local.y) < hypot($1.center.x - local.x, $1.center.y - local.y) })
            }
            return candidates.last
        }()
        guard let targetID = hit?.id else { return false }
        document.updateItems(onPage: page.id, actionName: "AI 删除文本框") { items in
            items.removeAll { $0.id == targetID }
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return true
    }

    @discardableResult
    func removeAllTapesOnCurrentPageForLiveVoice() -> Int {
        guard !document.isReadOnly, pages.indices.contains(currentPage) else { return 0 }
        let page = pages[currentPage]
        let count = page.items.filter { $0.tape != nil }.count
        guard count > 0 else { return 0 }
        document.updateItems(onPage: page.id, actionName: "AI 清空胶带") { items in
            items.removeAll { $0.tape != nil }
        }
        invalidateExternalProjectionCache(for: page.id, keepImageUntilRerendered: true)
        mirrorPresentation()
        return count
    }

    func forwardLiveVoiceLaserToExternalDisplay(viewportPoint: CGPoint?) {
        guard isExternalMirroring || isPresenting else { return }
        guard let pt = viewportPoint, isViewLoaded, view.bounds.width > 10, view.bounds.height > 10 else {
            mirrorLaser(.cleared, ipadPoint: nil)
            return
        }
        let norm = CGPoint(
            x: min(max((pt.x - view.bounds.minX) / view.bounds.width, 0), 1),
            y: min(max((pt.y - view.bounds.minY) / view.bounds.height, 0), 1)
        )
        mirrorLaser(.began(norm), ipadPoint: pt)
        mirrorLaser(.moved(norm), ipadPoint: pt)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, self.isExternalMirroring || self.isPresenting else { return }
            self.mirrorLaser(.ended, ipadPoint: nil)
            self.mirrorLaser(.cleared, ipadPoint: nil)
        }
    }

    /// 当前视口 1pt 对应的目标页 `PKDrawing` 页内点数（= `1 / effectiveScale`），供 Skydive 笔宽/擦除半径换算。
    var viewportToPagePointScale: CGFloat {
        PaperViewportCoordinateMapper.strokeWidthScale(
            bakedScale: bakedScale,
            livePinchZoomScale: scrollView.zoomScale
        )
    }

    /// 解析 Skydive 实时落笔/擦除/标注在视口坐标下命中的目标页索引：
    /// - 无限白板独显态（`layout.solo != nil`）直接锁定该白板页；
    /// - 普通多页纸张 / PDF 优先命中包含视口参考点（如笔迹中心）的真实页面，兜底回退 `fallbackPageIndex`。
    func liveVoiceTargetPageIndex(
        forViewportPoint viewportPoint: CGPoint?,
        fallbackPageIndex: Int,
        from sourceView: UIView? = nil
    ) -> Int? {
        guard !pages.isEmpty else { return nil }
        if let solo = layout.solo, pages.indices.contains(solo) {
            return solo
        }
        if isViewLoaded, bakedScale > 0, let vp = viewportPoint {
            let originView = (sourceView?.window != nil && sourceView?.window === view.window) ? sourceView! : view!
            let inContent = contentView.convert(vp, from: originView)
            if let hit = pages.indices.first(where: { idx in
                layout.isLaidOut(idx, in: pages)
                    && layout.frames.indices.contains(idx)
                    && layout.frames[idx].scaled(by: bakedScale).contains(inContent)
            }) {
                return hit
            }
        }
        if pages.indices.contains(fallbackPageIndex) {
            return fallbackPageIndex
        }
        return min(max(currentPage, 0), pages.count - 1)
    }

    /// 将视口坐标点（支持 `pageStack.view` 或同窗 `AIStagingStrokeOverlayView`）精确转换为目标页 `PKDrawing` 页内点坐标（已除 `bakedScale`）。
    func convertViewportPointToPage(
        _ point: CGPoint,
        pageIndex: Int,
        from sourceView: UIView? = nil
    ) -> CGPoint? {
        guard isViewLoaded, bakedScale > 0, layout.frames.indices.contains(pageIndex) else { return nil }
        let originView = (sourceView?.window != nil && sourceView?.window === view.window) ? sourceView! : view!
        let inContent = contentView.convert(point, from: originView)
        return PaperViewportCoordinateMapper.contentPointToPagePoint(
            inContent,
            pageFrameInPagePoints: layout.frames[pageIndex],
            bakedScale: bakedScale
        )
    }

    /// 将视口矩形精确转换为目标页 `PKDrawing` 页内矩形（已除 `bakedScale`）。
    func convertViewportRectToPage(
        _ rect: CGRect,
        pageIndex: Int,
        from sourceView: UIView? = nil
    ) -> CGRect? {
        guard let tl = convertViewportPointToPage(rect.origin, pageIndex: pageIndex, from: sourceView),
              let br = convertViewportPointToPage(CGPoint(x: rect.maxX, y: rect.maxY), pageIndex: pageIndex, from: sourceView) else {
            return nil
        }
        return CGRect(
            x: min(tl.x, br.x),
            y: min(tl.y, br.y),
            width: abs(br.x - tl.x),
            height: abs(br.y - tl.y)
        )
    }

    /// 将目标页页内点精确映射回 `pageStack.view` 视口坐标系。
    func convertPagePointToViewport(_ pagePoint: CGPoint, pageIndex: Int) -> CGPoint? {
        guard isViewLoaded, bakedScale > 0, layout.frames.indices.contains(pageIndex) else { return nil }
        let inContent = PaperViewportCoordinateMapper.pagePointToContentPoint(
            pagePoint,
            pageFrameInPagePoints: layout.frames[pageIndex],
            bakedScale: bakedScale
        )
        return view.convert(inContent, from: contentView)
    }

    /// 将目标页页内矩形精确映射回 `pageStack.view` 视口坐标系。
    func convertPageRectToViewport(_ pageRect: CGRect, pageIndex: Int) -> CGRect? {
        guard isViewLoaded, bakedScale > 0, layout.frames.indices.contains(pageIndex) else { return nil }
        let inContent = PaperViewportCoordinateMapper.pageRectToContentRect(
            pageRect,
            pageFrameInPagePoints: layout.frames[pageIndex],
            bakedScale: bakedScale
        )
        return view.convert(inContent, from: contentView)
    }

    /// 纯净纸张/PDF 画布截图（仅截 `PageStackController.view`，绝不包含顶部工具栏、左侧收藏条或悬浮气泡）。
    func capturePureCanvasSnapshot(viewportRect: CGRect, highlightPolygon: [CGPoint]?) -> Data? {
        guard isViewLoaded, view.bounds.width > 10, view.bounds.height > 10 else { return nil }
        let targetRect = viewportRect.isEmpty ? view.bounds : viewportRect.intersection(view.bounds)
        guard !targetRect.isNull, !targetRect.isEmpty else { return nil }
        return AIInkCaptureCoordinator.compositeNativeViewSnapshot(
            sourceView: view,
            captureViewportRect: targetRect,
            highlightPolygon: highlightPolygon,
            scale: 2.0
        )
    }

    /// 纯净视口图像（不含顶部工具栏、左侧收藏条、笔尖悬停光标与激光尾迹），供 `PaperCanvasAuthoringProvider` 读取实时草图。
    func capturePureViewportImage(scale: CGFloat = 2.0) -> UIImage? {
        guard isViewLoaded, view.bounds.width >= 10, view.bounds.height >= 10 else { return nil }
        return renderPureCanvasImage(in: view.bounds, scale: scale)
    }

    /// 零闪屏离屏视口合成（纯 CoreGraphics `PageRenderer.image`，绝不调用 `view.drawHierarchy` 或切换子视图显隐），
    /// 专供 Skydive 实时语音看屏使用，彻底杜绝 iPad Pro M4 上 PencilKit Metal 层刷新导致的闪屏。
    func captureFlashFreeViewportImage(maxLongEdge: CGFloat = 960) async -> UIImage? {
        guard isViewLoaded, view.bounds.width >= 10, view.bounds.height >= 10 else { return nil }
        let viewportBounds = view.bounds
        let longEdge = max(viewportBounds.width, viewportBounds.height)
        let outScale = min(1.0, maxLongEdge / max(longEdge, 1))
        let outSize = CGSize(
            width: max(64, (viewportBounds.width * outScale).rounded()),
            height: max(64, (viewportBounds.height * outScale).rounded())
        )
        let bgColor = view.backgroundColor ?? UIColor.systemBackground
        let assets = document.package.assetsDirectory
        let titles = linkTitles
        let lifted = session.liftedTapes
        let night = self.night
        let even = EvenHighlights.isOn
        let soft = softHighlights

        var visibleSlices: [(page: NotebookPage, ink: PKDrawing, frameInView: CGRect)] = []
        for (index, frameInView) in liveVoiceVisiblePages {
            let page: NotebookPage
            let targetFrameInView: CGRect
            if layout.solo == index {
                // 无限白板 40_000×40_000 仅截取当前可视视口对应页内切片，避免整板光栅化 OOM 或空图
                let visibleInView = frameInView.intersection(viewportBounds)
                guard !visibleInView.isNull, visibleInView.width >= 4, visibleInView.height >= 4,
                      let visiblePageRect = convertViewportRectToPage(visibleInView, pageIndex: index) else {
                    continue
                }
                let boardBounds = CGRect(origin: .zero, size: pages[index].size)
                let clampedPageRect = visiblePageRect.intersection(boardBounds)
                guard !clampedPageRect.isNull, clampedPageRect.width >= 4, clampedPageRect.height >= 4 else {
                    continue
                }
                page = Whiteboard.piece(of: pages[index], in: clampedPageRect)
                targetFrameInView = visibleInView
            } else {
                page = pages[index]
                targetFrameInView = frameInView
            }
            let ink: PKDrawing
            if let liveCanvas = canvas(forPage: index) {
                ink = liveCanvas.ink
            } else if let loaded = document.loadedInk(page.id) {
                ink = loaded
            } else {
                ink = await document.ink(page.id)
            }
            visibleSlices.append((page: page, ink: ink, frameInView: targetFrameInView))
        }

        guard !visibleSlices.isEmpty else { return nil }

        return await Task.detached(priority: .userInitiated) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            return UIGraphicsImageRenderer(size: outSize, format: format).image { ctx in
                bgColor.setFill()
                ctx.fill(CGRect(origin: .zero, size: outSize))
                for slice in visibleSlices {
                    let targetRect = CGRect(
                        x: slice.frameInView.minX * outScale,
                        y: slice.frameInView.minY * outScale,
                        width: max(8, slice.frameInView.width * outScale),
                        height: max(8, slice.frameInView.height * outScale)
                    )
                    let pageImg = PageRenderer.image(
                        of: slice.page,
                        ink: slice.ink,
                        assets: assets,
                        width: targetRect.width,
                        scale: 1.0,
                        links: titles,
                        lifted: lifted,
                        night: night,
                        evenHighlights: even,
                        softHighlights: soft
                    )
                    pageImg.draw(in: targetRect)
                }
            }
        }.value
    }

    /// 工具给出坐标时必须命中真实纸面。页间隙和纸外桌面不能回退到当前页并误操作其他内容。
    private func liveVoicePaperTarget(at point: CGPoint?, fallbackPageIndex: Int) -> (index: Int, page: NotebookPage, point: CGPoint?)? {
        guard let index = liveVoiceTargetPageIndex(forViewportPoint: point, fallbackPageIndex: fallbackPageIndex),
              layout.isLaidOut(index, in: pages), document.pages.indices.contains(index) else { return nil }
        let page = document.pages[index]
        guard let point else { return (index, page, nil) }
        guard let local = convertViewportPointToPage(point, pageIndex: index),
              CGRect(origin: .zero, size: page.size).contains(local) else { return nil }
        return (index, page, local)
    }

    /// 屏幕上直接命中的项目优先于附近项目，缩放时仍保持相同的屏幕容差。
    private func liveVoiceItem(on page: NotebookPage, at point: CGPoint, includeLinks: Bool = false) -> PageItem? {
        let items = page.items.reversed().filter { $0.tape != nil || (includeLinks && $0.link != nil) }
        return items.first { $0.contains(point) }
            ?? items.first { $0.contains(point, slop: 8 * viewportToPagePointScale) }
    }

    /// 供 Skydive 实时语音操控纸张/PDF/白板画布（滑动、翻页、缩放、点击胶带、撤销/重做）。
    func performLiveVoiceUIAction(
        _ command: UIInteractionCommand,
        session: EditorSession
    ) -> (ok: Bool, detail: String, feedbackStart: CGPoint?, feedbackEnd: CGPoint?) {
        guard isViewLoaded else { return (false, "画布尚未就绪", nil, nil) }
        let bounds = view.bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        switch command.op {
        case .scroll, .swipe, .drag:
            let dir = command.direction ?? "down"
            let amount = CGFloat(command.amount ?? 0.5)
            let offset = scrollView.contentOffset
            var target = offset
            var fbStart = command.point?.toPoint(in: bounds) ?? center
            var fbEnd = fbStart
            if command.point != nil, let end = command.endPoint?.toPoint(in: bounds) {
                fbEnd = end
                target.x += fbStart.x - end.x
                target.y += fbStart.y - end.y
            } else {
                let direction: CGPoint = switch dir {
                case "up": CGPoint(x: 0, y: -1)
                case "left": CGPoint(x: -1, y: 0)
                case "right": CGPoint(x: 1, y: 0)
                default: CGPoint(x: 0, y: 1)
                }
                let dx = direction.x * bounds.width, dy = direction.y * bounds.height
                target.x += dx * amount
                target.y += dy * amount
                fbStart = CGPoint(x: center.x + dx * 0.18, y: center.y + dy * 0.18)
                fbEnd = CGPoint(x: center.x - dx * 0.18, y: center.y - dy * 0.18)
            }
            // 同轮下一条工具调用可能紧随其后，返回前必须使新视口坐标生效。
            scrollView.setContentOffset(clamped(target), animated: false)
            updateWindow()
            return (true, "已滑动页面", fbStart, fbEnd)

        case .turnPage:
            guard !isCovered else {
                return (false, "笔记已锁定，请先解锁后再翻页或新建页面", nil, nil)
            }
            guard replay == nil else {
                return (false, "回放模式下无法翻页或新建页面", nil, nil)
            }
            let total = pages.count
            guard total > 0 else { return (false, "当前笔记无页面", nil, nil) }
            if command.createNewPage {
                guard !isSolo else {
                    return (false, "当前处于无限白板模式，无需新建普通页面", nil, nil)
                }
                guard !isPresenting else {
                    return (false, "演示模式下无法新建页面", nil, nil)
                }
                guard !session.document.isReadOnly else {
                    return (false, "当前文档为只读，无法新建页面", nil, nil)
                }
                let targetIndex = min(max(session.currentPage + 1, 0), total)
                // 直接无动画插页并同步切至目标页，彻底规避单页模式下 `addPage` 触发 0.3s `turn(animated:true)` 滑屏形变竞态
                let newPage = session.document.newPage(after: session.currentPage)
                session.document.insertPages([newPage], at: targetIndex)
                session.go(to: targetIndex, animated: false)
                session.refreshUndoState()
                view.layoutIfNeeded()
                return (true, "已新建并跳至第 \(session.currentPage + 1) 页", nil, nil)
            }
            let targetIndex: Int
            if let explicitPage = command.page {
                targetIndex = min(max(explicitPage - 1, 0), total - 1)
            } else if command.direction == "prev" {
                guard session.currentPage > 0 else {
                    return (false, "已是第 1 页", nil, nil)
                }
                targetIndex = session.currentPage - 1
            } else {
                if session.currentPage + 1 < total {
                    targetIndex = session.currentPage + 1
                } else if command.createIfAtEnd {
                    guard !isSolo else {
                        return (false, "当前处于无限白板模式，无需新建普通页面", nil, nil)
                    }
                    guard !isPresenting else {
                        return (false, "演示模式下无法新建页面", nil, nil)
                    }
                    guard !session.document.isReadOnly else {
                        return (false, "当前文档为只读，无法新建页面", nil, nil)
                    }
                    let newIndex = session.document.pages.count
                    let newPage = session.document.newPageAtEnd()
                    session.document.insertPages([newPage], at: newIndex)
                    session.go(to: newIndex, animated: false)
                    session.refreshUndoState()
                    view.layoutIfNeeded()
                    return (true, "已新建并翻至第 \(session.currentPage + 1) 页", nil, nil)
                } else {
                    return (false, "已是最后一页（共 \(total) 页）", nil, nil)
                }
            }
            if isPresenting {
                present(page: targetIndex)
                session.pageDidChange(targetIndex)
                view.layoutIfNeeded()
            } else {
                session.go(to: targetIndex, animated: false)
                view.layoutIfNeeded()
            }
            return (true, "已翻至第 \(targetIndex + 1) 页", nil, nil)

        case .zoom:
            let nextZoom: CGFloat
            if let explicitScale = command.scale {
                nextZoom = CGFloat(explicitScale)
            } else if command.direction == "reset" {
                nextZoom = minimumZoom
            } else if command.direction == "out" {
                nextZoom = max(minimumZoom, zoom / 1.35)
            } else {
                nextZoom = min(maximumZoom, zoom * 1.35)
            }
            zoomPreservingViewportCenter(min(max(nextZoom, minimumZoom), maximumZoom))
            return (true, "已调整缩放", center, nil)

        case .tap, .doubleTap:
            let tapPoint = command.point?.toPoint(in: bounds) ?? center
            guard let target = liveVoicePaperTarget(at: tapPoint, fallbackPageIndex: session.currentPage),
                  let local = target.point else { return (false, "点击位置在纸面外", nil, nil) }
            if let hit = liveVoiceItem(on: target.page, at: local, includeLinks: true) {
                if let link = hit.link {
                    session.follow(link, from: target.page.id)
                    return (true, "已打开链接", tapPoint, nil)
                }
                session.toggleTape(hit.id)
                return (true, "已切换胶带状态", tapPoint, nil)
            }
            return (true, "已点击定位", tapPoint, nil)

        case .undo:
            if session.document.undoManager.canUndo {
                session.document.undoManager.undo()
                session.refreshUndoState()
                return (true, "已撤销上一步", nil, nil)
            }
            return (false, "没有可撤销的操作", nil, nil)

        case .redo:
            if session.document.undoManager.canRedo {
                session.document.undoManager.redo()
                session.refreshUndoState()
                return (true, "已重做", nil, nil)
            }
            return (false, "没有可重做的操作", nil, nil)

        case .setValue:
            return (false, "当前纸张画布没有可调节数值控件", nil, nil)

        case .switchTool, .clearAnnotations:
            return (true, "已交由宿主处理", nil, nil)
        }
    }

    /// 以落笔后的文档为准。新翻到的画布可能仍在加载，套索拖动中画布也可能暂时隐藏选中的笔迹。
    private func liveVoiceEditableInk(on pageID: UUID) async -> PKDrawing? {
        if document.loadedInk(pageID) == nil { _ = await document.ink(pageID) }
        guard !Task.isCancelled, !document.isReadOnly, !holdsInk,
              let index = document.index(of: pageID), canvas(forPage: index)?.isInUse != true else { return nil }
        return document.loadedInk(pageID)
    }

    /// 供 Skydive 原生橡皮擦真实擦除纸张/PDF/白板笔迹（单步可撤销，支持 `ai_all` 精准清空 AI 临时笔迹并 100% 保留用户手写）。
    func eraseLiveVoiceInk(
        _ command: EraseInkCommand,
        lastAIStrokeCount: Int,
        aiStrokeCreationDates: Set<Date> = [],
        session: EditorSession
    ) async -> (ok: Bool, detail: String, erasedCount: Int) {
        guard isViewLoaded, !document.pages.isEmpty else {
            return (false, "纸张画布尚未就绪", 0)
        }
        let bounds = view.bounds
        let points = command.points.map { $0.toPoint(in: bounds) }
        let hitRect = command.bounds?.toRect(in: bounds) ?? (points.isEmpty ? nil : ShapeRecognizer.bounds(of: points))
        let hitPoint = hitRect.map { CGPoint(x: $0.midX, y: $0.midY) }
        guard let target = liveVoicePaperTarget(at: hitPoint, fallbackPageIndex: session.currentPage) else {
            return (false, "擦除位置在纸面外", 0)
        }
        let page = target.page
        let pageID = page.id
        // 在异步加载笔迹前固定本次命中的页内坐标，避免随后滚动或缩放改变擦除位置。
        let region = CGMutablePath()
        let unit = viewportToPagePointScale
        if command.scope == .region {
            if let rect = command.bounds?.toRect(in: bounds),
               let local = convertViewportRectToPage(rect, pageIndex: target.index), !local.isEmpty {
                region.addRect(local)
            }
            let localPoints = points.compactMap { convertViewportPointToPage($0, pageIndex: target.index) }
            let radius = CGFloat(command.radius) * unit
            if localPoints.count > 1 {
                let path = CGMutablePath()
                path.addLines(between: localPoints)
                region.addPath(path.copy(strokingWithWidth: 2 * radius, lineCap: .round, lineJoin: .round, miterLimit: 1))
            } else if let point = localPoints.first {
                region.addEllipse(in: CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius))
            }
            guard !region.isEmpty else { return (false, "请指明擦除区域或路径", 0) }
        }
        guard let currentDrawing = await liveVoiceEditableInk(on: pageID) else {
            return (false, "当前页暂时无法修改笔迹", 0)
        }
        let strokes = currentDrawing.strokes

        switch command.scope {
        case .all:
            let count = strokes.count
            if count > 0 {
                guard document.updateInk([pageID: PKDrawing()], actionName: "AI 清空笔迹") else {
                    return (false, "当前页无法清空笔迹", 0)
                }
                session.refreshUndoState()
            }
            if command.includeItems && !page.items.isEmpty {
                document.updateItems(onPage: pageID, actionName: "AI 清空批注项") { items in
                    items.removeAll { $0.tape != nil || $0.text != nil }
                }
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
                guard document.updateInk([pageID: PKDrawing(strokes: filtered.kept)], actionName: "AI 清空 AI 笔迹") else {
                    return (false, "当前页无法清空 AI 笔迹", 0)
                }
                session.refreshUndoState()
                return (true, "已清空 \(filtered.removedCount) 笔 AI 笔迹（已保留用户手写）", filtered.removedCount)
            }
            return (true, "本页暂无可清空的 AI 笔迹（已保留用户手写）", 0)

        case .last:
            guard !strokes.isEmpty else {
                return (false, "当前页面没有可擦除的笔迹", 0)
            }
            // 用户可能在 AI 之后继续手写，按 AI 笔迹标记取上一组，不能直接删除末尾 N 笔。
            let indices: Set<Int>
            if lastAIStrokeCount > 0 {
                indices = Set(strokes.indices.lazy.filter { aiStrokeCreationDates.contains(strokes[$0].path.creationDate) }
                    .suffix(lastAIStrokeCount))
            } else {
                indices = [strokes.count - 1]
            }
            guard !indices.isEmpty, document.updateInk([pageID: currentDrawing.removingStrokes(at: indices)], actionName: "AI 擦除笔迹") else {
                return (false, "未找到上一组可擦除的笔迹", 0)
            }
            session.refreshUndoState()
            return (true, "已擦除 \(indices.count) 笔", indices.count)

        case .region:
            // 先按外框粗筛，再核对变换后的真实轨迹。擦到圆内空白时必须保留圆和其他笔迹。
            let box = region.boundingBoxOfPath
            let remaining = strokes.filter { stroke in
                guard stroke.renderBounds.intersects(box) else { return true }
                let t = stroke.transform
                let step = max(0.25, 2 * unit / max(hypot(t.a, t.b), hypot(t.c, t.d), 0.01))
                return !stroke.path.interpolatedPoints(by: .distance(step)).contains {
                    region.contains($0.location.applying(t))
                }
            }
            let removed = strokes.count - remaining.count
            guard removed > 0 else { return (false, "该区域未找到可擦除的笔迹", 0) }
            guard document.updateInk([pageID: PKDrawing(strokes: remaining)], actionName: "AI 擦除笔迹") else {
                return (false, "当前页无法擦除笔迹", 0)
            }
            session.refreshUndoState()
            return (true, "已擦除 \(removed) 笔", removed)
        }
    }

    /// 供 Skydive 在纸张/PDF/白板上调用全部原生工具箱实体能力（胶带、文本框、套索删改移、直尺、切换画笔）。
    func performLiveVoiceToolboxAction(
        _ command: ToolboxActionCommand,
        session: EditorSession,
        brushStyleHandler: ((ToolboxActionCommand) -> Bool)?
    ) async -> (ok: Bool, detail: String) {
        guard isViewLoaded, !document.pages.isEmpty else {
            return (false, "纸张画布尚未就绪")
        }
        let bounds = view.bounds
        let viewportRect = command.bounds?.toRect(in: bounds)
        let hitPoint = viewportRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? command.point?.toPoint(in: bounds)
        guard let target = liveVoicePaperTarget(at: hitPoint, fallbackPageIndex: session.currentPage) else {
            return (false, "工具位置在纸面外")
        }
        let pageIndex = target.index
        let page = target.page
        let pageID = page.id
        let pageRect = viewportRect.flatMap { convertViewportRectToPage($0, pageIndex: pageIndex) }

        func addItem(_ content: PageItem.Content, size: CGSize, actionName: String) {
            guard let point = target.point else {
                session.addItem(content, size: size, onPage: pageIndex, actionName: actionName)
                return
            }
            // 明确指定的位置可能恰好覆盖已有文本框，比如在答案上贴胶带。保留原位置。
            let item = PageItem(content: content, center: point, size: size)
            document.updateItems(onPage: pageID, actionName: actionName) { $0.append(item) }
            select(ItemSelection(pageID: pageID, itemID: item.id))
        }

        func tapeAtTarget() -> PageItem? {
            if let point = target.point { return liveVoiceItem(on: page, at: point) }
            return page.items.last { $0.tape != nil }
        }

        switch command.op {
        case .addTape:
            guard !document.isReadOnly else { return (false, "只读笔记无法添加胶带") }
            let color: TapeColor = {
                switch command.tapeStyle {
                case "blueprintgrid", "sky": return .sky
                case "sagedot", "sage", "mint": return .sage
                case "stripedamber", "rose", "coral": return .rose
                default: return .mustard
                }
            }()
            let size: CGSize
            if let pageRect {
                size = CGSize(width: max(64, pageRect.width), height: max(20, min(72, pageRect.height)))
            } else {
                size = CGSize(width: TapeArt.defaultSize.width, height: CGFloat(InkBridgePreferencesStore.shared.tapeWidth))
            }
            addItem(.tape(color), size: size, actionName: "AI 添加胶带")
            return (true, "已贴上复习胶带")

        case .toggleTape:
            guard let tape = tapeAtTarget() else { return (false, "该位置没有复习胶带") }
            session.toggleTape(tape.id)
            return (true, "已切换复习胶带")

        case .revealAllTapes:
            let tapeIDs = page.items.filter { $0.tape != nil }.map(\.id)
            guard !tapeIDs.isEmpty else { return (false, "当前页没有复习胶带") }
            for id in tapeIDs {
                if !session.liftedTapes.contains(id) {
                    session.toggleTape(id)
                }
            }
            return (true, "已揭开全部复习胶带")

        case .coverAllTapes:
            session.coverAllTapes()
            return (true, "已盖上全部复习胶带")

        case .removeTape:
            guard !document.isReadOnly else { return (false, "只读笔记无法移除胶带") }
            guard let tape = tapeAtTarget() else { return (false, "该位置没有复习胶带") }
            document.updateItems(onPage: pageID, actionName: "AI 删除胶带") { items in
                items.removeAll { $0.id == tape.id }
            }
            return (true, "已移除复习胶带")

        case .addTextBox:
            guard !document.isReadOnly else { return (false, "只读笔记无法添加文本框") }
            let scale = effectiveScale
            guard scale.isFinite, scale > 0 else { return (false, "画布缩放尚未就绪") }
            var box = TextBox(string: command.text ?? "笔记备注", automaticMath: true)
            let math = box.hasFormulas
            box.automaticMath = math
            // 工具字号用屏幕点，文档存页内点。笔刷的粗细限幅不适用于缩小后的白板文字。
            let screenSize = CGFloat(command.fontSizePt ?? (math ? 24 : 17))
            box.fontSize = min(max(screenSize / scale, TextBox.fontSizes.lowerBound), TextBox.fontSizes.upperBound)
            let limit = min(page.size.width, bounds.width / scale)
            let natural = box.naturalWidth(limit: limit)
            // 单个点指向实际文字的中心。公式至少留出完整分式的自然宽度，以免被窄框二次缩小。
            let width = max(PageItem.minimumWidth, pageRect?.width ?? natural, math ? natural : 0)
            if math || pageRect == nil { box.alignment = .center }
            addItem(.text(box), size: CGSize(width: width, height: box.height(width: width)), actionName: "AI 添加文本框")
            return (true, "已插入可编辑文本框")

        case .lassoDelete, .lassoRecolor, .lassoMove, .lassoRotate, .lassoScale:
            guard let pageRect, !pageRect.isEmpty else {
                return (false, "请指明套索选区")
            }
            let destination = command.endPoint.flatMap { convertViewportPointToPage($0.toPoint(in: bounds), pageIndex: pageIndex) }
            let explicitPivot = command.point.flatMap { convertViewportPointToPage($0.toPoint(in: bounds), pageIndex: pageIndex) }
            let tolerance = 2 * viewportToPagePointScale
            let cr = pageRect.insetBy(dx: -tolerance, dy: -tolerance)
            guard let drawing = await liveVoiceEditableInk(on: pageID) else {
                return (false, "当前页暂时无法修改笔迹")
            }
            // 与手动套索共用真实轨迹命中规则，不能因两个外框相交而误选整张图。
            let outline = [cr.origin, CGPoint(x: cr.maxX, y: cr.minY),
                           CGPoint(x: cr.maxX, y: cr.maxY), CGPoint(x: cr.minX, y: cr.maxY)]
            let matchedIndices = Set(InkLasso.strokes(in: drawing, inside: outline))
            guard !matchedIndices.isEmpty else {
                return (false, "选区内未找到笔迹")
            }
            let strokes = drawing.strokes
            let matchedUnion = matchedIndices.reduce(CGRect.null) { acc, idx in
                acc.union(strokes[idx].renderBounds)
            }
            func applyTransform(_ transform: CGAffineTransform, actionName: String, detail: String) -> (ok: Bool, detail: String) {
                var updated = strokes
                let paper = CGRect(origin: .zero, size: page.size)
                for idx in matchedIndices {
                    let moved = InkLasso.changed(strokes[idx], by: transform)
                    guard paper.contains(moved.renderBounds) else {
                        return (false, "变换会使笔迹超出当前纸页，已保留原位置")
                    }
                    updated[idx] = moved
                }
                guard document.updateInk([pageID: PKDrawing(strokes: updated)], actionName: actionName) else {
                    return (false, "当前页无法修改笔迹")
                }
                session.refreshUndoState()
                return (true, detail)
            }

            switch command.op {
            case .lassoDelete:
                guard document.updateInk([pageID: drawing.removingStrokes(at: matchedIndices)], actionName: "AI 套索删除") else {
                    return (false, "当前页无法删除笔迹")
                }
                session.refreshUndoState()
                return (true, "已套索删除 \(matchedIndices.count) 笔")

            case .lassoRecolor:
                guard let uiColor = command.colorHex.flatMap(InkColor.init(hex:))?.uiColor else {
                    return (false, "缺少目标颜色")
                }
                let updated = strokes.enumerated().map { idx, s -> PKStroke in
                    guard matchedIndices.contains(idx) else { return s }
                    var c = s
                    c.ink = PKInk(s.ink.inkType, color: uiColor)
                    return c
                }
                guard document.updateInk([pageID: PKDrawing(strokes: updated)], actionName: "AI 套索改色") else {
                    return (false, "当前页无法修改笔迹")
                }
                session.refreshUndoState()
                return (true, "已为 \(matchedIndices.count) 笔更换颜色")

            case .lassoMove:
                guard let dest = destination else {
                    return (false, "缺少移动终点")
                }
                let originCenter = RealtimeLassoTransformMath.resolvePivot(
                    explicitPoint: nil,
                    selectionUnionRect: matchedUnion,
                    fallbackRect: cr
                )
                let shift = CGAffineTransform(translationX: dest.x - originCenter.x, y: dest.y - originCenter.y)
                return applyTransform(shift, actionName: "AI 套索移动", detail: "已移动 \(matchedIndices.count) 笔")

            case .lassoRotate:
                guard let angleDeg = command.angleDeg, angleDeg.isFinite else {
                    return (false, "缺少旋转角度 angle_deg")
                }
                let pivot = RealtimeLassoTransformMath.resolvePivot(
                    explicitPoint: explicitPivot,
                    selectionUnionRect: matchedUnion,
                    fallbackRect: cr
                )
                let rotation = RealtimeLassoTransformMath.rotationTransform(angleDeg: angleDeg.truncatingRemainder(dividingBy: 360), around: pivot)
                return applyTransform(rotation, actionName: "AI 套索旋转", detail: "已将 \(matchedIndices.count) 笔旋转 \(angleDeg)°")

            case .lassoScale:
                guard let rawScale = command.scaleFactor, rawScale.isFinite, rawScale > 0 else {
                    return (false, "缺少缩放倍率 scale_factor")
                }
                let pivot = RealtimeLassoTransformMath.resolvePivot(
                    explicitPoint: explicitPivot,
                    selectionUnionRect: matchedUnion,
                    fallbackRect: cr
                )
                let scaleTransform = RealtimeLassoTransformMath.scaleTransform(factor: rawScale, around: pivot)
                let clamped = RealtimeLassoTransformMath.clampedScaleFactor(rawScale)
                return applyTransform(scaleTransform, actionName: "AI 套索缩放",
                                      detail: String(format: "已将 %d 笔缩放为 %.2f 倍", matchedIndices.count, Double(clamped)))

            default:
                return (false, "不支持的套索操作")
            }

        case .toggleRuler:
            if let explicit = command.visible {
                Toolbox.shared.isRulerActive = explicit
            } else {
                Toolbox.shared.isRulerActive.toggle()
            }
            return (true, Toolbox.shared.isRulerActive ? "已打开直尺" : "已收起直尺")

        case .setBrush:
            if let handler = brushStyleHandler, handler(command) {
                return (true, "已更新工具箱笔刷样式")
            }
            return (false, "当前画布不支持修改笔刷")

        case .highlight, .laserPoint:
            return (true, "已由主控执行")
        }
    }

    /// 当前套索笔迹或选中项的纯净选区图像；无活跃选区时返回 `nil`。
    func capturePureSelectionImage(scale: CGFloat = 2.0) -> UIImage? {
        guard isViewLoaded, view.bounds.width >= 10, view.bounds.height >= 10 else { return nil }
        settleInkTrial()
        let selectionRectInView: CGRect?
        if !inkSelection.isEmpty, let box = inkLasso?.selectionBounds {
            selectionRectInView = view.convert(box.scaled(by: bakedScale), from: contentView).insetBy(dx: -16, dy: -16)
        } else if let selectionView, let slot = selectionView.superview {
            selectionRectInView = view.convert(selectionView.frame, from: slot).insetBy(dx: -12, dy: -12)
        } else {
            selectionRectInView = nil
        }
        guard let rawRect = selectionRectInView else { return nil }
        let targetRect = rawRect.intersection(view.bounds)
        guard !targetRect.isNull, targetRect.width >= 4, targetRect.height >= 4 else { return nil }
        return renderPureCanvasImage(in: targetRect, scale: scale, hideSelectionChrome: true)
    }

    private func renderPureCanvasImage(in rect: CGRect, scale: CGFloat, hideSelectionChrome: Bool = false) -> UIImage? {
        let validRect = rect.intersection(view.bounds)
        guard !validRect.isNull, validRect.width >= 4, validRect.height >= 4 else { return nil }
        let hoverWasHidden = hoverOverlayView.isHidden
        let laserWasHidden = laser.isHidden
        let lassoWasHidden = inkLasso?.isHidden ?? true
        let itemSelectionWasHidden = selectionView?.isHidden ?? true
        hoverOverlayView.isHidden = true
        laser.isHidden = true
        if hideSelectionChrome {
            inkLasso?.isHidden = true
            selectionView?.isHidden = true
        }
        defer {
            hoverOverlayView.isHidden = hoverWasHidden
            laser.isHidden = laserWasHidden
            if hideSelectionChrome {
                inkLasso?.isHidden = lassoWasHidden
                selectionView?.isHidden = itemSelectionWasHidden
            }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1.0, scale)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: validRect.size, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: validRect.size))
            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: -validRect.minX, y: -validRect.minY)
            if view.window != nil {
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
            } else {
                view.layer.render(in: ctx.cgContext)
            }
            ctx.cgContext.restoreGState()
        }
    }

    /// Shows one whole page, the way a slide is shown.
    func present(page index: Int) {
        guard pages.indices.contains(index) else { return }
        bring(index)
        pendingPage = index
        fit(.page)
    }

    func setLaserColor(_ color: LaserColor) {
        laser.color = color.uiColor
    }

    @objc private func pointLaser(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: laser)
        switch gesture.state {
        case .began:
            laser.begin(at: point)
            mirrorLaser(.began(onPresentedPage(point)), ipadPoint: point)
        case .changed:
            laser.move(to: point)
            mirrorLaser(.moved(onPresentedPage(point)), ipadPoint: point)
        default:
            laser.end()
            mirrorLaser(.ended, ipadPoint: nil)
        }
    }

    // MARK: The second screen

    private var presentedPage: Int? {
        let index = pendingPage ?? session.currentPage
        return (isPresenting || isExternalMirroring) && pages.indices.contains(index) ? index : nil
    }

    /// A point in the laser's view as a fraction of the presented page.
    private func onPresentedPage(_ point: CGPoint) -> CGPoint {
        guard let index = presentedPage, effectiveScale > 0 else { return .zero }
        let frame = presentedFrame(index), local = contentView.convert(point, from: laser)
        return CGPoint(x: (local.x / bakedScale - frame.minX) / frame.width, y: (local.y / bakedScale - frame.minY) / frame.height)
    }

    private func invalidateExternalProjectionCache(
        for pageID: UUID? = nil,
        keepImageUntilRerendered: Bool = false,
        keepLayerCache: Bool = false,
        preserveBakedInk: Bool = false
    ) {
        mirrored = nil
        lastProjectedStackSignature.removeAll()
        if let pageID {
            if keepImageUntilRerendered, let existing = projectedPageCache[pageID] {
                // 保留旧帧直至新笔迹位图渲染完成再原子替换，确保落笔零白闪
                projectedPageCache[pageID] = (key: "", image: existing.image)
            } else {
                projectedPageCache.removeValue(forKey: pageID)
            }
            if !keepLayerCache {
                projectedBakedInkRevision[pageID, default: 0] &+= 1
                projectedPageLayerCaches.removeValue(forKey: pageID)
                projectedPageTasks.removeValue(forKey: pageID)?.task.cancel()
                projectedPageDebounceTasks.removeValue(forKey: pageID)?.cancel()
                projectedPageNeedsRerender.remove(pageID)
            } else if !preserveBakedInk {
                // 非追加变更（擦除/撤销/重做/套索改色移位/AI 移删笔迹/replaceLastStroke）：
                // 保留静态底页缓存免重绘 PDF，但立即作废 bakedCanvas 并递增代次、取消书写防抖，杜绝任何脏图叠画。
                projectedBakedInkRevision[pageID, default: 0] &+= 1
                if var layer = projectedPageLayerCaches[pageID] {
                    layer.bakedCanvas = nil
                    layer.strokeCount = 0
                    layer.prefixFingerprint = 0
                    layer.lastStrokeStamp = nil
                    projectedPageLayerCaches[pageID] = layer
                }
                projectedPageDebounceTasks.removeValue(forKey: pageID)?.cancel()
                projectionDebounceTask?.cancel()
                projectionDebounceTask = nil
                if projectedPageTasks[pageID] != nil {
                    projectedPageNeedsRerender.insert(pageID)
                }
                if projectionRender != nil {
                    projectionSingleNeedsRerender = true
                }
            } else {
                // keepLayerCache && preserveBakedInk（确认纯末尾追加路径）：不强行 cancel 在飞任务以免并发堆积多个 12MP 渲染，
                // 若该页已有任务在飞则置位 needsRerender，待当前任务完成后单飞串行补渲一次最新状态。
                if projectedPageTasks[pageID] != nil {
                    projectedPageNeedsRerender.insert(pageID)
                }
                if projectionRender != nil {
                    projectionSingleNeedsRerender = true
                }
            }
        } else {
            projectionRender?.cancel()
            projectionRender = nil
            projectionDebounceTask?.cancel()
            projectionDebounceTask = nil
            projectionSingleNeedsRerender = false
            for entry in projectedPageTasks.values { entry.task.cancel() }
            projectedPageTasks.removeAll()
            for task in projectedPageDebounceTasks.values { task.cancel() }
            projectedPageDebounceTasks.removeAll()
            projectedPageNeedsRerender.removeAll()
            if !keepLayerCache {
                projectedPageLayerCaches.removeAll()
                projectedBakedInkRevision.removeAll()
            } else if !preserveBakedInk {
                for id in Array(projectedPageLayerCaches.keys) {
                    projectedBakedInkRevision[id, default: 0] &+= 1
                    projectedPageLayerCaches[id]?.bakedCanvas = nil
                    projectedPageLayerCaches[id]?.strokeCount = 0
                    projectedPageLayerCaches[id]?.prefixFingerprint = 0
                    projectedPageLayerCaches[id]?.lastStrokeStamp = nil
                }
            }
            if keepImageUntilRerendered {
                for (id, entry) in projectedPageCache {
                    projectedPageCache[id] = (key: "", image: entry.image)
                }
            } else {
                projectedPageCache.removeAll()
            }
        }
    }

    private func externalPageBackgroundKey(for page: NotebookPage, pixels: CGSize) -> String {
        let width = Int(PresentationStage.renderWidth(pageSize: page.size, pixels: pixels))
        return "\(page.id)-\(page.appearanceKey)-\(Int(page.size.width.rounded()))x\(Int(page.size.height.rounded()))-w\(width)"
    }

    /// 以内存 `canvasRevision` 与 `appearanceKey` 构建外屏渲染键，彻底脱钩延迟落盘更新的 `thumbnailKey / inkHash`，
    /// 避免每次自动保存完成再多余触发一次全页 12MP 重绘。
    private func externalPageRenderKey(for page: NotebookPage, pixels: CGSize) -> String {
        let lifted = session.liftedTapes
        let liftedKey = page.hasItems ? page.items.filter { lifted.contains($0.id) }.map(\.id.uuidString).joined() : ""
        let even = EvenHighlights.isOn
        let canvasRev = document.canvasRevision(for: page.id)
        return "\(page.id)-\(page.appearanceKey)-r\(canvasRev)-\(Int(page.size.width.rounded()))x\(Int(page.size.height.rounded()))-\(Int(pixels.width))x\(Int(pixels.height))-\(liftedKey)-\(page.inkRect)-\(even)"
    }

    private func mirrorLaser(_ event: LaserEvent, ipadPoint: CGPoint? = nil) {
        let ext = ExternalDisplay.shared
        guard view.bounds.width > 10, view.bounds.height > 10 else {
            ext.laser(event, color: laser.color, by: self)
            return
        }
        let layout = ext.projectionLayout(forIPadViewport: view.bounds.size)
        ext.laserFromIPad(
            event,
            ipadPoint: ipadPoint,
            layout: layout,
            settings: currentLaserSettings,
            by: self
        )
    }

    @objc private func secondScreenChanged() {
        let ext = ExternalDisplay.shared
        if !ext.isConnected {
            userManuallyStoppedExternalMirroring = false
            if isExternalMirroring {
                isExternalMirroring = false
                session.ownsExternalProjection = false
                IdleTimer.shared.hold(isPresenting, by: self)
                if !isPresenting {
                    ext.end(for: self)
                }
            }
        } else if !isCovered, !isLeavingStack, !isBeingDismissed, keepsAnchor, let window = view.window, !window.isHidden, !isExternalMirroring, !isPresenting {
            startProjectionIfRequested()
            if isExternalMirroring { return }
        }
        invalidateExternalProjectionCache(keepImageUntilRerendered: ext.isConnected)
        mirrorPresentation()
    }

    /// 纸张/PDF/白板外接投屏实时跟滑同步（`scrollViewDidScroll` / `scrollViewDidZoom` 逐帧同步）：
    /// - 连续多页滚动模式：把视口内所有可见页与相邻预渲染页同步到外屏多页栈容器，手指滑动与惯性滑行全程 120Hz 丝滑跟滑，无跨页跳变或等待手停；
    /// - 单页 / 无限白板 / 锁定演示模式：直接按实时视口矩形驱动单页定位，无论 `.fitToProjectorAspect` 还是 `.fullPage` 均实时跟随滚动与缩放；
    /// - `debouncedForWriting == true` 时：连写期间防抖 180ms 合批 + 单飞串行 `.utility` 增量合成，期间由 `ProjectedInkView` 瞬时呈现，杜绝 12MP 并发风暴拖卡手写。
    private func mirrorPresentation(debouncedForWriting: Bool = false) {
        guard let index = presentedPage, effectiveScale > 0, lastBounds != .zero, layout.frames.indices.contains(index),
              let pixels = ExternalDisplay.shared.pixelSize(for: self), pixels.width > 0, pixels.height > 0 else { return }
        let ext = ExternalDisplay.shared
        let guide: CGRect
        switch ext.alignmentMode {
        case .fullPage:
            guide = view.bounds
        case .fitToProjectorAspect:
            guide = ext.projectionLayout(forIPadViewport: view.bounds.size).projectionGuideRect
        }
        // 直接换算到 contentView，包含滚动、缩放、居中边距与弹性回弹。
        let guideInStack = contentView.convert(guide, from: view)
            .applying(CGAffineTransform(scaleX: 1 / bakedScale, y: 1 / bakedScale))
        let projectedInk = ext.inkOverlay(for: self)
        projectedInk?.setViewport(guideInStack)

        // 1. 连续多页滚动：实时同步所有可见页的精确位置 + 预渲染邻页缓存（永不因翻过页边取消重绘或闪烁跳页）
        if layout.alone == nil && !isPresenting {
            let visible = layout.range(from: guideInStack.minY, to: guideInStack.maxY) ?? (index...index)
            projectedInk?.keepPages { id, frame in
                visible.contains { pages[$0].id == id && layout.frames[$0] == frame }
            }
            var tiles: [ExternalStackPageTile] = []
            var signature: [(id: UUID, key: String?, frame: CGRect)] = []
            tiles.reserveCapacity(visible.count)
            signature.reserveCapacity(visible.count)
            for pageIndex in visible {
                let page = pages[pageIndex]
                let pageFrame = layout.frames[pageIndex]
                let cached = projectedPageCache[page.id]
                let fallbackColor = PageRenderer.paperColor(page.effectivePaperColor, night: false)
                tiles.append(ExternalStackPageTile(
                    id: page.id,
                    stackFrame: pageFrame,
                    backgroundColor: fallbackColor,
                    image: cached?.image
                ))
                signature.append((page.id, cached?.key, pageFrame))
            }

            let signatureMatches = signature.count == lastProjectedStackSignature.count
                && zip(signature, lastProjectedStackSignature).allSatisfy { lhs, rhs in
                    lhs.id == rhs.id && lhs.key == rhs.key && lhs.frame == rhs.frame
                }
            if signatureMatches && !tiles.isEmpty {
                ext.updateStackViewport(guideInStack, by: self)
            } else {
                lastProjectedStackSignature = signature
                let backdrop = pages[index].isDark(night: false)
                    ? PageRenderer.paperColor(pages[index].effectivePaperColor, night: false)
                    : .white
                ext.showStack(
                    tiles: tiles,
                    viewportInStack: guideInStack,
                    canvasBackground: backdrop,
                    by: self
                )
            }

            // 预渲染视口内及上下各 1 页，仅取消远离视口 2 页之外的过期任务
            let prefetch = max(0, visible.lowerBound - 1)...min(pages.count - 1, visible.upperBound + 1)
            let keepTaskRange = max(0, visible.lowerBound - 2)...min(pages.count - 1, visible.upperBound + 2)
            let keepTaskIDs = Set(pages[keepTaskRange].map(\.id))
            for (pageID, entry) in projectedPageTasks where !keepTaskIDs.contains(pageID) {
                entry.task.cancel()
                projectedPageTasks.removeValue(forKey: pageID)
            }
            for (pageID, task) in projectedPageDebounceTasks where !keepTaskIDs.contains(pageID) {
                task.cancel()
                projectedPageDebounceTasks.removeValue(forKey: pageID)
                projectedPageNeedsRerender.remove(pageID)
            }
            for pageIndex in prefetch {
                scheduleProjectedPageRender(at: pageIndex, pixels: pixels, debounced: debouncedForWriting)
            }
            return
        }

        // 2. 单页流 / 无限白板 / 锁定演示模式：同步实时更新视口并按需单飞增量光栅化当前页
        lastProjectedStackSignature.removeAll()
        projectedInk?.keepPages { id, frame in
            pages[index].id == id && layout.frames[index] == frame
        }
        let frame = presentedFrame(index)
        let page = layout.solo == index ? Whiteboard.piece(of: pages[index], in: frame) : pages[index]
        let normalizedViewport = PresentationStage.paperViewport(guide: guideInStack, page: frame)

        // 视口随手势实时变化。翻页或内容变更时才重新栅格化，异步回调不回写旧的缩放位置。
        ext.setViewport(normalizedViewport, by: self)
        let key = externalPageRenderKey(for: page, pixels: pixels)
        guard key != mirrored else { return }
        scheduleSinglePageProjectedRender(page: page, key: key, pixels: pixels, debounced: debouncedForWriting)
    }

    private func scheduleSinglePageProjectedRender(page: NotebookPage, key: String, pixels: CGSize, debounced: Bool) {
        let shouldDebounce = debounced && projectedPageLayerCaches[page.id] != nil
        if projectionRender != nil {
            projectionSingleNeedsRerender = true
            return
        }
        if shouldDebounce {
            projectionDebounceTask?.cancel()
            projectionDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                self.projectionDebounceTask = nil
                self.mirrorPresentation(debouncedForWriting: false)
            }
            return
        }
        projectionDebounceTask?.cancel()
        projectionDebounceTask = nil
        mirrored = key
        let assets = document.package.assetsDirectory, titles = linkTitles
        let lifted = session.liftedTapes
        let width = PresentationStage.renderWidth(pageSize: page.size, pixels: pixels)
        let even = EvenHighlights.isOn
        let softHighlights = self.softHighlights
        let isDynamicWholeBoard = page.isBoard && page.cut == nil
        let bgKey = externalPageBackgroundKey(for: page, pixels: pixels)
        let bakedKey = "\(bgKey)-\(even)-\(softHighlights)-\(page.inkRect)"
        let existingLayer = isDynamicWholeBoard ? nil : projectedPageLayerCaches[page.id]
        let cachedBg = existingLayer?.backgroundKey == bgKey ? existingLayer?.backgroundImage : nil
        let prevBaked = (existingLayer?.bakedKey == bakedKey && existingLayer?.bakedCanvas != nil) ? existingLayer : nil
        let startBakedRev = projectedBakedInkRevision[page.id, default: 0]
        let inkRevision = ExternalDisplay.shared.inkOverlay(for: self)?.revision ?? 0
        projectionSingleNeedsRerender = false
        activeProjectedRenderCount += 1
        projectedPageMaxConcurrentRendersForTesting = max(projectedPageMaxConcurrentRendersForTesting, activeProjectedRenderCount)

        projectionRender = Task { [weak self] in
            var countedActive = true
            defer {
                if countedActive, let self {
                    self.activeProjectedRenderCount = max(0, self.activeProjectedRenderCount - 1)
                }
            }
            guard let ink = await self?.document.ink(page.id), !Task.isCancelled else {
                self?.projectionRender = nil
                return
            }
            let (result, nextFingerprint) = await Task.detached(priority: .utility) { () -> ((background: UIImage, bakedCanvas: UIImage, composite: UIImage, usedIncrementalInk: Bool), UInt64) in
                let appended: [PKStroke]? = {
                    guard !isDynamicWholeBoard,
                          let prevBaked,
                          prevBaked.bakedCanvas != nil,
                          ink.strokes.count > prevBaked.strokeCount else { return nil }
                    if prevBaked.strokeCount > 0 {
                        if let expectedStamp = prevBaked.lastStrokeStamp,
                           ink.strokes[prevBaked.strokeCount - 1].path.creationDate != expectedStamp {
                            return nil
                        }
                        if PageRenderer.strokePrefixFingerprint(of: ink.strokes, count: prevBaked.strokeCount) != prevBaked.prefixFingerprint {
                            return nil
                        }
                    }
                    let tail = Array(ink.strokes[prevBaked.strokeCount...])
                    if let expectedStamp = prevBaked.lastStrokeStamp,
                       tail.contains(where: { $0.path.creationDate == expectedStamp }) {
                        return nil
                    }
                    return tail.contains(where: { $0.ink.inkType == .marker }) ? nil : tail
                }()
                let rendered = PageRenderer.compositeProjectedPage(
                    page: page,
                    ink: ink,
                    cachedBackground: cachedBg,
                    previousBakedCanvas: appended != nil ? prevBaked?.bakedCanvas : nil,
                    appendedNonMarkerStrokes: appended,
                    assets: assets,
                    width: width,
                    links: titles,
                    lifted: lifted,
                    evenHighlights: even,
                    softHighlights: softHighlights
                )
                let fp = isDynamicWholeBoard ? 0 : PageRenderer.strokePrefixFingerprint(of: ink.strokes, count: ink.strokes.count)
                return (rendered, fp)
            }.value
            guard let self else { return }
            countedActive = false
            self.activeProjectedRenderCount = max(0, self.activeProjectedRenderCount - 1)
            self.projectionRender = nil
            guard !Task.isCancelled else { return }
            if result.usedIncrementalInk {
                self.projectedPageIncrementalRenderCountForTesting += 1
            } else {
                self.projectedPageFullRenderCountForTesting += 1
            }
            if !isDynamicWholeBoard {
                let bakedStillValid = (self.projectedBakedInkRevision[page.id, default: 0] == startBakedRev)
                self.projectedPageLayerCaches[page.id] = ProjectedPageLayerCache(
                    backgroundKey: bgKey,
                    backgroundImage: result.background,
                    bakedKey: bakedKey,
                    bakedCanvas: bakedStillValid ? result.bakedCanvas : nil,
                    strokeCount: bakedStillValid ? ink.strokes.count : 0,
                    prefixFingerprint: bakedStillValid ? nextFingerprint : 0,
                    lastStrokeStamp: bakedStillValid ? ink.strokes.last?.path.creationDate : nil
                )
            }
            self.pruneProjectedPageCache(around: self.currentPage)
            if self.mirrored == key {
                ExternalDisplay.shared.show(result.composite, pageSize: page.size, by: self)
                ExternalDisplay.shared.inkOverlay(for: self)?.didPresent(pageID: page.id, through: inkRevision)
            }
            if self.projectionSingleNeedsRerender {
                self.projectionSingleNeedsRerender = false
                self.mirrored = nil
                self.mirrorPresentation(debouncedForWriting: false)
            }
        }
    }

    private func scheduleProjectedPageRender(at pageIndex: Int, pixels: CGSize, debounced: Bool = false) {
        guard pages.indices.contains(pageIndex) else { return }
        let page = pages[pageIndex]
        let pageID = page.id
        let key = externalPageRenderKey(for: page, pixels: pixels)
        if projectedPageCache[pageID]?.key == key { return }
        if projectedPageTasks[pageID]?.key == key { return }

        // 单飞串行：若该页已有渲染任务在飞，严禁取消后立即并发起新任务堆积 CPU/Metal，仅记录待补渲标记。
        if projectedPageTasks[pageID] != nil {
            projectedPageNeedsRerender.insert(pageID)
            return
        }

        // 已有旧帧的连续书写路径：180ms 防抖合批（期间 ProjectedInkView 实时展示刚落下的笔迹，观众零感知延迟）。
        if debounced && projectedPageCache[pageID] != nil {
            projectedPageDebounceTasks[pageID]?.cancel()
            projectedPageDebounceTasks[pageID] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                self.projectedPageDebounceTasks.removeValue(forKey: pageID)
                if let latestIdx = self.index(of: pageID),
                   let latestPixels = ExternalDisplay.shared.pixelSize(for: self),
                   latestPixels.width > 0, latestPixels.height > 0 {
                    self.scheduleProjectedPageRender(at: latestIdx, pixels: latestPixels, debounced: false)
                }
            }
            return
        }

        projectedPageDebounceTasks.removeValue(forKey: pageID)?.cancel()
        projectedPageNeedsRerender.remove(pageID)

        let assets = document.package.assetsDirectory
        let titles = linkTitles
        let lifted = session.liftedTapes
        let even = EvenHighlights.isOn
        let softHighlights = self.softHighlights
        let width = PresentationStage.renderWidth(pageSize: page.size, pixels: pixels)
        let isDynamicWholeBoard = page.isBoard && page.cut == nil
        let bgKey = externalPageBackgroundKey(for: page, pixels: pixels)
        let bakedKey = "\(bgKey)-\(even)-\(softHighlights)-\(page.inkRect)"
        let existingLayer = isDynamicWholeBoard ? nil : projectedPageLayerCaches[pageID]
        let cachedBg = existingLayer?.backgroundKey == bgKey ? existingLayer?.backgroundImage : nil
        let prevBaked = (existingLayer?.bakedKey == bakedKey && existingLayer?.bakedCanvas != nil) ? existingLayer : nil
        let startBakedRev = projectedBakedInkRevision[pageID, default: 0]
        let inkRevision = ExternalDisplay.shared.inkOverlay(for: self)?.revision ?? 0

        activeProjectedRenderCount += 1
        projectedPageMaxConcurrentRendersForTesting = max(projectedPageMaxConcurrentRendersForTesting, activeProjectedRenderCount)

        let task = Task { [weak self] in
            var countedActive = true
            defer {
                if countedActive, let self {
                    self.activeProjectedRenderCount = max(0, self.activeProjectedRenderCount - 1)
                }
            }
            guard let ink = await self?.document.ink(pageID), !Task.isCancelled else {
                self?.projectedPageTasks.removeValue(forKey: pageID)
                return
            }
            let (result, nextFingerprint) = await Task.detached(priority: .utility) { () -> ((background: UIImage, bakedCanvas: UIImage, composite: UIImage, usedIncrementalInk: Bool), UInt64) in
                let appended: [PKStroke]? = {
                    guard !isDynamicWholeBoard,
                          let prevBaked,
                          prevBaked.bakedCanvas != nil,
                          ink.strokes.count > prevBaked.strokeCount else { return nil }
                    if prevBaked.strokeCount > 0 {
                        if let expectedStamp = prevBaked.lastStrokeStamp,
                           ink.strokes[prevBaked.strokeCount - 1].path.creationDate != expectedStamp {
                            return nil
                        }
                        if PageRenderer.strokePrefixFingerprint(of: ink.strokes, count: prevBaked.strokeCount) != prevBaked.prefixFingerprint {
                            return nil
                        }
                    }
                    let tail = Array(ink.strokes[prevBaked.strokeCount...])
                    if let expectedStamp = prevBaked.lastStrokeStamp,
                       tail.contains(where: { $0.path.creationDate == expectedStamp }) {
                        return nil
                    }
                    return tail.contains(where: { $0.ink.inkType == .marker }) ? nil : tail
                }()
                let rendered = PageRenderer.compositeProjectedPage(
                    page: page,
                    ink: ink,
                    cachedBackground: cachedBg,
                    previousBakedCanvas: appended != nil ? prevBaked?.bakedCanvas : nil,
                    appendedNonMarkerStrokes: appended,
                    assets: assets,
                    width: width,
                    links: titles,
                    lifted: lifted,
                    evenHighlights: even,
                    softHighlights: softHighlights
                )
                let fp = isDynamicWholeBoard ? 0 : PageRenderer.strokePrefixFingerprint(of: ink.strokes, count: ink.strokes.count)
                return (rendered, fp)
            }.value
            guard let self else { return }
            countedActive = false
            self.activeProjectedRenderCount = max(0, self.activeProjectedRenderCount - 1)
            self.projectedPageTasks.removeValue(forKey: pageID)
            guard !Task.isCancelled else { return }
            if result.usedIncrementalInk {
                self.projectedPageIncrementalRenderCountForTesting += 1
            } else {
                self.projectedPageFullRenderCountForTesting += 1
            }
            if !isDynamicWholeBoard {
                let bakedStillValid = (self.projectedBakedInkRevision[pageID, default: 0] == startBakedRev)
                self.projectedPageLayerCaches[pageID] = ProjectedPageLayerCache(
                    backgroundKey: bgKey,
                    backgroundImage: result.background,
                    bakedKey: bakedKey,
                    bakedCanvas: bakedStillValid ? result.bakedCanvas : nil,
                    strokeCount: bakedStillValid ? ink.strokes.count : 0,
                    prefixFingerprint: bakedStillValid ? nextFingerprint : 0,
                    lastStrokeStamp: bakedStillValid ? ink.strokes.last?.path.creationDate : nil
                )
            }
            self.projectedPageCache[pageID] = (key, result.composite)
            self.pruneProjectedPageCache(around: self.currentPage)
            self.lastProjectedStackSignature.removeAll()
            self.mirrorPresentation(debouncedForWriting: false)
            ExternalDisplay.shared.inkOverlay(for: self)?.didPresent(pageID: pageID, through: inkRevision)

            if self.projectedPageNeedsRerender.remove(pageID) != nil,
               let latestIdx = self.index(of: pageID),
               let latestPixels = ExternalDisplay.shared.pixelSize(for: self),
               latestPixels.width > 0, latestPixels.height > 0 {
                self.scheduleProjectedPageRender(at: latestIdx, pixels: latestPixels, debounced: false)
            }
        }
        projectedPageTasks[pageID] = (key, task)
    }

    private func pruneProjectedPageCache(around centerIndex: Int) {
        let maxCachedPages = 8
        let total = max(projectedPageCache.count, projectedPageLayerCaches.count)
        guard total > maxCachedPages else { return }
        let keepIndices = Set(
            pages.indices.sorted { abs($0 - centerIndex) < abs($1 - centerIndex) }.prefix(maxCachedPages)
        )
        let keepIDs = Set(keepIndices.map { pages[$0].id })
        for id in Array(projectedPageCache.keys) where !keepIDs.contains(id) {
            projectedPageCache.removeValue(forKey: id)
        }
        for id in Array(projectedPageLayerCaches.keys) where !keepIDs.contains(id) {
            projectedPageLayerCaches.removeValue(forKey: id)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // More fingers scroll and zoom the pages under ink that is held.
        let pair = [gestureRecognizer, other]
        if lassoMoveOrigin != nil, pair.contains(where: { $0 === lassoHolder || $0 === heldScroll }),
           pair.contains(where: { $0 === scrollView.panGestureRecognizer || $0 === scrollView.pinchGestureRecognizer || $0 === heldScroll }) { return true }
        if pair.contains(where: { $0 === unifiedNativeDrawingGuard }) {
            let otherGR = (gestureRecognizer === unifiedNativeDrawingGuard) ? other : gestureRecognizer
            return !isPageCanvasDrawingRecognizer(otherGR)
        }
        if pair.contains(where: { $0 === unifiedPencilCapture }) {
            // 严禁与底页 PKCanvasView 书写手势并行（避免双笔重影）；允许与长按/悬停/双指滚动捏合协作（滚动捏合启动时立即取消单指笔画）
            let otherGR = (gestureRecognizer === unifiedPencilCapture) ? other : gestureRecognizer
            let doubleTap = fingerTaps.first { $0.tap == .doubleTap }?.recognizer
            if otherGR === pencilHoverRecognizer || otherGR === itemHold || otherGR === itemTap || otherGR === doubleTap
                || otherGR === scrollView.panGestureRecognizer || otherGR === scrollView.pinchGestureRecognizer {
                return true
            }
            return false
        }
        let doubleTap = fingerTaps.first { $0.tap == .doubleTap }?.recognizer
        return [pencilHoverRecognizer, laserGesture, itemTap, itemHold, strokeHold, tapeTap, checkTap, doubleTap].contains { $0 === gestureRecognizer || $0 === other }
    }

    /// Two fingers are scrolling or zooming, not pointing.
    private func dropLaser() {
        guard (isPresenting || isLaserToolActive), laser.isTracking else { return }
        laser.clear()
        mirrorLaser(.cleared)
        laserGesture.isEnabled = false
        laserGesture.isEnabled = true
    }

    // MARK: Tools

    /// Every canvas takes the tool in hand, the ones waiting to be reused as well.
    @objc private func toolChanged() {
        syncWritingStyleFromToolboxIfDiverged()
        if directlyEditingShape { clearInkSelection() }
        for canvas in allCanvases + pool { syncTool(canvas) }
        syncAllStickyNoteTools()
        updateShapeOverlay()
        updateInkLasso()
        syncPrecisionRulerVisibility()
        updateScrollTouches()
        syncUnifiedPencilCaptureState()
        if !shouldUseUnifiedPenEngine {
            cancelUnifiedStroke()
        }
        if session.canvasPasteMenu != nil { session.canvasPasteMenu = nil }
        if toolbox.typesHandwriting { InkText.warmUp() }
        // Handwriting still waiting when the pen is put down, or the helper turned off, is read there and then.
        if !unreadWriting.isEmpty, !(toolbox.typesHandwriting && PencilGestures.writes(toolbox.tool)) { typeUnreadWriting() }
    }

    // MARK: 纸张 / PDF 精准厘米直尺管理

    private func syncPrecisionRulerVisibility() {
        guard usesPrecisionRuler, isViewLoaded else {
            precisionRulerView?.removeFromSuperview()
            precisionRulerView = nil
            return
        }
        let wanted = toolbox.isRulerActive && !isLocked && !document.isReadOnly
        if wanted {
            let ruler: PaperPrecisionRulerView
            if let existing = precisionRulerView {
                ruler = existing
            } else {
                let created = PaperPrecisionRulerView()
                created.onRequestExactAngleInput = { [weak self] currentDeg in
                    self?.presentRulerAnglePrompt(currentDegrees: currentDeg)
                }
                view.insertSubview(created, belowSubview: laser)
                created.placeCentered(in: view.bounds)
                precisionRulerView = created
                ruler = created
            }
            ruler.isHidden = false
            syncPrecisionRulerCalibration()
        } else {
            rulerEdgeLock = nil
            precisionRulerView?.setLiveDrawnLengthCM(nil)
            precisionRulerView?.isHidden = true
        }
    }

    private func syncPrecisionRulerCalibration() {
        guard usesPrecisionRuler, let ruler = precisionRulerView, !ruler.isHidden, effectiveScale > 0 else { return }
        let mode = InkBridgePreferencesStore.shared.rulerScaleMode
        switch mode {
        case .fixedDeviceLength:
            let ptsPerCM = PaperPrecisionRulerView.devicePhysicalPointsPerCM(screenScale: traitCollection.displayScale)
            ruler.updateCalibration(pointsPerCM: ptsPerCM, badgeText: "平板实长 · cm")
        case .followPageScale:
            let idx = min(max(currentPage, 0), max(pages.count - 1, 0))
            let pageSize = pages.indices.contains(idx) ? pages[idx].size : PageSize.a4.points
            let detected = PageSize.detectStandardPaper(for: pageSize)
            let renderedWidthPt = pageSize.width * effectiveScale
            let ptsPerCM = renderedWidthPt / max(detected.widthCM, 1.0)
            ruler.updateCalibration(pointsPerCM: ptsPerCM, badgeText: "\(detected.label) · cm")
        }
    }

    private func presentRulerAnglePrompt(currentDegrees: Double) {
        let alert = UIAlertController(title: "设置直尺角度", message: "请输入 0° ~ 180° 之间的角度值", preferredStyle: .alert)
        alert.addTextField { field in
            field.keyboardType = .decimalPad
            field.text = String(format: "%.1f", currentDegrees)
            field.placeholder = "例如 30 或 45"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "应用", style: .default) { [weak self] _ in
            guard let text = alert.textFields?.first?.text, let val = Double(text) else { return }
            self?.precisionRulerView?.setAngleDegrees(val)
        })
        present(alert, animated: true)
    }

    // MARK: UIPencilInteractionDelegate & 悬停预览（直连 InkBridgePreferencesStore.shared）

    @objc private func inkBridgePencilSettingsChanged() {
        syncUnifiedPreferencesFromStore()
        syncPrecisionRulerCalibration()
        if !InkBridgePreferencesStore.shared.pencilPreferences.enableHoverPreview {
            hoverOverlayView.clearHover()
        }
    }

    @objc private func handlePencilHover(_ recognizer: UIHoverGestureRecognizer) {
        let prefs = InkBridgePreferencesStore.shared.pencilPreferences
        guard prefs.enableHoverPreview, !isModalShowing, !isUnifiedTouchDown, !canvases.values.contains(where: \.isInUse) else {
            hoverOverlayView.clearHover()
            return
        }
        switch recognizer.state {
        case .began, .changed:
            let loc = recognizer.location(in: view)
            let zOffset = recognizer.zOffset
            let altitude = recognizer.altitudeAngle
            let azimuth = recognizer.azimuthAngle(in: view)
            let roll: CGFloat
            if #available(iOS 17.5, *) {
                roll = recognizer.rollAngle
            } else {
                roll = 0
            }
            let tool = paperTool
            let isEraser = tool is PKEraserTool
            let useUnified = shouldUseUnifiedPenEngine && !isEraser
            let isFlatNib: Bool
            let width: CGFloat
            var color: UIColor
            if useUnified {
                let brush = activeUnifiedBrushConfiguration
                isFlatNib = brush.usesFlatCalligraphyNib
                width = max(brush.lineWidth, 3.6)
                color = brush.color.uiColor.withAlphaComponent(1.0)
                if let target = unifiedTargetPage(forViewportPoint: loc),
                   pages[target.pageIndex].inkAppearance(night: night) == .dark {
                    color = PKInkingTool.convertColor(color, from: .light, to: .dark)
                }
            } else {
                isFlatNib = {
                    guard let inkType = (tool as? PKInkingTool)?.inkType else { return false }
                    if inkType == .marker { return true }
                    if #available(iOS 26.0, *), inkType == .reed { return true }
                    return false
                }()
                width = max(CGFloat(toolbox.pen?.width ?? 3.0) * max(effectiveScale, 0.75), 3.6)
                color = toolbox.pen?.uiColor ?? UIColor.systemBlue
            }
            hoverOverlayView.update(
                location: loc,
                zOffset: zOffset,
                altitude: altitude,
                azimuth: azimuth,
                roll: roll,
                nibWidth: min(max(width, 3.6), 44.0),
                isFlatNib: isFlatNib,
                isEraser: isEraser,
                eraserRadius: isEraser ? 13.0 : 0,
                color: color
            )
        default:
            hoverOverlayView.clearHover()
        }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        let prefs = InkBridgePreferencesStore.shared.pencilPreferences
        let action: PencilGestureAction = prefs.followSystemSettings ? .followSystem : prefs.doubleTapAction
        performInkBridgePencilAction(action, preferred: UIPencilInteraction.preferredTapAction, at: tap.hoverPose?.location)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        handlePencilSqueeze(squeeze.phase, preferences: InkBridgePreferencesStore.shared.pencilPreferences,
                            at: squeeze.hoverPose?.location)
    }

    func handlePencilSqueeze(_ phase: UIPencilInteraction.Phase, preferences: PencilGesturePreferences, at point: CGPoint?) {
        pencilBarrel.handle(phase, preferences: preferences, location: point) { [weak self] event, location in
            guard let self else { return }
            switch event {
            case .shortSqueeze:
                self.performInkBridgePencilAction(preferences.effectiveSqueezeAction,
                                                  preferred: UIPencilInteraction.preferredSqueezeAction, at: location)
            case .beginErasing:
                guard self.canPerformPencilAction, self.canDraw, !self.holdsInk else { return }
                self.setBarrelEraser(true, haptics: preferences.enableHapticFeedback)
                // A zero window excludes recently lifted tips. A new squeeze after writing is a fresh gesture.
                if self.strokeHold.pencilIsNear(within: 0) || self.zoomStrokeHold?.pencilIsNear(within: 0) == true {
                    self.noteBarrelPencilContact()
                }
            case .endErasing:
                self.setBarrelEraser(false, haptics: preferences.enableHapticFeedback)
            }
        }
    }

    func noteBarrelPencilContact() {
        guard session.isBarrelEraserActive else { return }
        pencilBarrel.noteContact()
        session.dish = nil
        if feedbackOnBarrelContact {
            feedbackOnBarrelContact = false
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    func setBarrelEraserActive(_ enabled: Bool, haptics: Bool = false) {
        setBarrelEraser(enabled, haptics: haptics)
    }

    private func setBarrelEraser(_ enabled: Bool, haptics: Bool) {
        if enabled {
            pendingEndBarrelEraserAfterStroke = false
            guard !session.isBarrelEraserActive else { return }
            session.isBarrelEraserActive = true
            cancelUnifiedStroke()
            feedbackOnBarrelContact = haptics
            hoverOverlayView.clearHover()
            inkLasso?.isUserInteractionEnabled = false
            shapeOverlay?.isUserInteractionEnabled = false
            for canvas in allCanvases where !canvas.isInUse { syncTool(canvas) }
            syncAllStickyNoteTools()
            syncUnifiedPencilCaptureState()
            return
        }
        guard session.isBarrelEraserActive else {
            pendingEndBarrelEraserAfterStroke = false
            return
        }
        // 若当前这一笔正在擦除且尚未抬笔，挂起切换，保持橡皮擦属性直至这一笔抬笔结束后再自动切回原工具！
        if allCanvases.contains(where: \.isInUse) {
            pendingEndBarrelEraserAfterStroke = true
            return
        }
        finishEndingBarrelEraserIfNeeded(force: true)
    }

    private func finishEndingBarrelEraserIfNeeded(force: Bool) {
        guard force || (pendingEndBarrelEraserAfterStroke && !allCanvases.contains(where: \.isInUse)) else { return }
        pendingEndBarrelEraserAfterStroke = false
        guard session.isBarrelEraserActive else { return }
        session.isBarrelEraserActive = false
        feedbackOnBarrelContact = false
        hoverOverlayView.clearHover()
        inkLasso?.isUserInteractionEnabled = true
        shapeOverlay?.isUserInteractionEnabled = true
        for canvas in allCanvases where !canvas.isInUse { syncTool(canvas) }
        syncAllStickyNoteTools()
        syncUnifiedPencilCaptureState()
    }

    private var canPerformPencilAction: Bool {
        viewIfLoaded?.window != nil && session.isActivePane() && !isModalShowing && textView == nil && !document.isReadOnly
    }

    /// 在纸张/PDF 模式下完整分发 `InkBridgeKit.PencilGestureAction`（涵盖全部 10 项手势动作与触觉开关）。
    private func performInkBridgePencilAction(_ action: PencilGestureAction, preferred: UIPencilPreferredAction, at point: CGPoint?) {
        guard canPerformPencilAction else { return }
        let enableHaptics = InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback
        let notifyHaptic = {
            if enableHaptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
        switch action {
        case .disabled:
            break
        case .followSystem:
            switch preferred {
            case .switchEraser:
                toolbox.switchEraser()
                notifyHaptic()
            case .switchPrevious:
                toolbox.switchPrevious()
                notifyHaptic()
            case .showColorPalette, .showInkAttributes, .showContextualPalette:
                toggleDish(at: point)
            default:
                break
            }
        case .showRadialPalette:
            toggleDish(at: point)
        case .switchToEraser:
            toolbox.switchEraser()
            notifyHaptic()
        case .switchToPreviousTool:
            toolbox.switchPrevious()
            notifyHaptic()
        case .undo:
            undoProxy.undo()
            notifyHaptic()
        case .redo:
            undoProxy.redo()
            notifyHaptic()
        case .toggleLaserPointer, .toggleTape, .toggleAIAssistant:
            notifyHaptic()
            NotificationCenter.default.post(
                name: .inkBridgePaperQuickActionRequested,
                object: document.id,
                userInfo: ["action": action.rawValue]
            )
        }
    }

    @objc private func scriptedSqueeze(_ gesture: UITapGestureRecognizer) {
        perform(.palette, preferred: .ignore, at: gesture.location(in: view))
    }

    // MARK: Finger taps

    /// Two and three fingers tap anywhere, but not while the Pencil writes. One finger's double-tap is only on bare
    /// paper, and only where fingers don't draw, since there it would draw two dots first.
    private func allowsFingerTap(_ tap: FingerTap, _ gesture: UIGestureRecognizer) -> Bool {
        guard tap == .doubleTap, tap.action() != .off, !strokeHold.pencilIsNear() else { return false }
        return !fingersDraw && !isLocked && cropView == nil && !isOnSelection(gesture) && item(at: gesture.location(in: scrollView)) == nil
    }

    @objc private func fingersTapped(_ gesture: UITapGestureRecognizer) {
        guard let tap = fingerTaps.first(where: { $0.recognizer === gesture })?.tap else { return }
        perform(tap.action(), preferred: .ignore, at: gesture.location(in: view))
    }

    /// A double-tap or a squeeze of the Pencil, or a tap of fingers: the action chosen in Settings, or what the
    /// system's own setting asks for. `point` is where the Pencil's tip or the fingers were over the pages, if known.
    private func perform(_ action: GestureAction, preferred: UIPencilPreferredAction, at point: CGPoint?) {
        guard view.window != nil, session.isActivePane(), !isModalShowing, textView == nil, !document.isReadOnly else { return }
        let mode = session.mode, writing = mode == .writing || mode == .focus
        switch action {
        case .off:
            break
        case .system:
            guard writing else { return }
            switch preferred {
            case .switchEraser: toolbox.switchEraser()
            case .switchPrevious: toolbox.switchPrevious()
            // The system's palettes were the tool picker's; the ink dish stands in for them.
            case .showColorPalette, .showInkAttributes, .showContextualPalette: toggleDish(at: point)
            default: break
            }
        case .eraser:
            if writing { toolbox.switchEraser() }
        case .undo:
            if writing || mode == .selecting { undoProxy.undo() }
        case .redo:
            if writing || mode == .selecting { undoProxy.redo() }
        case .selectInk:
            guard writing || mode == .selecting else { return }
            session.enter(writing ? .selecting : .writing)
            AccessibilityNotification.Announcement(writing ? String(localized: "Selecting ink. Draw round ink on any page, then drag it.")
                                                           : String(localized: "Back to writing")).post()
        case .toggleTools:
            if writing { session.toggleTools() }
        case .palette:
            if writing { toggleDish(at: point) }
        case .zoomWindow:
            if writing { session.setZoomWindow(!session.isZoomWindowOpen) }
        }
    }

    /// Brings the ink dish out at the Pencil's tip, or in the middle of the pages when the tip was too far off to
    /// place; with the dish out already, puts it away.
    private func toggleDish(at point: CGPoint?) {
        if session.dish != nil { return session.dish = nil }
        session.dish = point ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isBaking else { return }
        if session.canvasPasteMenu != nil { session.canvasPasteMenu = nil }
        updateWindow()
        trackInkDrag()
        trackEndPull()
        syncInkSelectionViewportRect()
        syncSelectionViewportRect()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        pendingPage = nil
        updateWindow()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        pendingPage = nil
        noteEdges()
        beginEndPull()
        dropLaser()
        if fingersDraw { document.dismissNotices(.twoFingersScroll) }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        endPullLift = (layout.single == nil ? velocity.y : velocity.x) * 1000
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if finishEndPull() { return }
        if let delta = swipedTurn() { turnPage(by: delta) }
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        cancelUnifiedStroke()
        clearPendingUnifiedHandoffPreview()
        isPinching = true
        pendingPage = nil
        cancelEndPull()
        dropLaser()
        addPageCard?.isHidden = true
        if fingersDraw { document.dismissNotices(.twoFingersScroll) }
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isBaking else { return }
        if session.canvasPasteMenu != nil { session.canvasPasteMenu = nil }
        updateInsets()
        updateWindow()
        trackInkDrag()
        syncInkSelectionViewportRect()
        syncSelectionViewportRect()
        syncPrecisionRulerCalibration()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isPinching = false
        let before = effectiveScale
        let offset = scrollView.contentOffset
        let mid = CGPoint(x: scrollView.bounds.width * 0.5, y: scrollView.bounds.height * 0.5)
        catchUpWithWidth()
        bake(zoom: before / fitScale)
        let ratio = before > 0 ? (bakedScale / before) : 1
        scrollView.contentOffset = clamped(CGPoint(
            x: (offset.x + mid.x) * ratio - mid.x,
            y: (offset.y + mid.y) * ratio - mid.y
        ))
        updateWindow(force: true)
        trackInkDrag()
        syncInkSelectionViewportRect()
        syncSelectionViewportRect()
        syncPrecisionRulerCalibration()
    }
}

// MARK: - 纸张/PDF 模式 Apple Pencil Pro 220×220pt 轻量 GPU 跟随悬停阴影视图（0 CPU 高斯模糊、0 全屏分配）

private final class PagePencilHoverOverlayView: UIView {
    static let canvasSize: CGFloat = 220

    private var isActive = false
    private var zOffset: CGFloat = 0
    private var altitude: CGFloat = .pi * 0.5
    private var azimuth: CGFloat = 0
    private var roll: CGFloat = 0
    private var nibWidth: CGFloat = 4
    private var isFlatNib = false
    private var isEraser = false
    private var eraserRadius: CGFloat = 13
    private var color: UIColor = .systemBlue

    private var lastRenderedZ: CGFloat = -1
    private var lastRenderedAlt: CGFloat = -1
    private var lastRenderedAz: CGFloat = -99
    private var lastRenderedRoll: CGFloat = -99
    private var lastRenderedNibW: CGFloat = -1
    private var lastRenderedFlat = false
    private var lastRenderedEraser = false
    private var lastRenderedEraserR: CGFloat = -1
    private var lastRenderedColor: UIColor?

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.canvasSize, height: Self.canvasSize))
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(
        location: CGPoint,
        zOffset: CGFloat,
        altitude: CGFloat,
        azimuth: CGFloat,
        roll: CGFloat,
        nibWidth: CGFloat,
        isFlatNib: Bool,
        isEraser: Bool,
        eraserRadius: CGFloat,
        color: UIColor
    ) {
        let clampedZ = min(max(zOffset, 0), 1)
        let clampedAlt = min(max(altitude, 0.14), .pi * 0.5)
        let wasHidden = isHidden || !isActive

        self.isActive = true
        self.zOffset = clampedZ
        self.altitude = clampedAlt
        self.azimuth = azimuth
        self.roll = roll
        self.nibWidth = nibWidth
        self.isFlatNib = isFlatNib
        self.isEraser = isEraser
        self.eraserRadius = eraserRadius
        self.color = color

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = false
        center = location
        CATransaction.commit()

        let postureChanged = wasHidden
            || abs(clampedZ - lastRenderedZ) > 0.03
            || abs(clampedAlt - lastRenderedAlt) > 0.04
            || abs(azimuth - lastRenderedAz) > 0.04
            || abs(roll - lastRenderedRoll) > 0.04
            || abs(nibWidth - lastRenderedNibW) > 0.25
            || isFlatNib != lastRenderedFlat
            || isEraser != lastRenderedEraser
            || abs(eraserRadius - lastRenderedEraserR) > 0.25
            || lastRenderedColor != color

        if postureChanged {
            lastRenderedZ = clampedZ
            lastRenderedAlt = clampedAlt
            lastRenderedAz = azimuth
            lastRenderedRoll = roll
            lastRenderedNibW = nibWidth
            lastRenderedFlat = isFlatNib
            lastRenderedEraser = isEraser
            lastRenderedEraserR = eraserRadius
            lastRenderedColor = color
            setNeedsDisplay()
        }
    }

    func hideForTouchDown() {
        clearHover()
    }

    func clearHover() {
        guard isActive || !isHidden else { return }
        isActive = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        CATransaction.commit()
    }

    override func draw(_ rect: CGRect) {
        guard isActive, let ctx = UIGraphicsGetCurrentContext() else { return }
        let pt = CGPoint(x: bounds.midX, y: bounds.midY)
        let z = zOffset
        let zScale = 1.0 + z * 0.14

        // 1. 双层柔和渐变 3D 锥形笔杆投影（0 CPU 高斯模糊、0 离屏透明层）
        drawConicalStylusShadow(at: pt, z: z, altitude: altitude, azimuth: azimuth, in: ctx)

        // 2. 笔尖 / 扁平滚转切角 / 橡皮虚线圈实时预览
        ctx.saveGState()
        if isEraser {
            let r = max(4.0, eraserRadius * zScale)
            let ring = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(UIColor.systemBackground.withAlphaComponent(0.24).cgColor)
            ctx.fillEllipse(in: ring)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.68).cgColor)
            ctx.setLineWidth(2.4)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokeEllipse(in: ring)
            ctx.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokeEllipse(in: ring)
        } else {
            let w = max(3.6, nibWidth * zScale)
            let h = isFlatNib ? max(2.4, w * 0.36) : w
            ctx.translateBy(x: pt.x, y: pt.y)
            ctx.rotate(by: azimuth + roll)

            let nibRect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            ctx.setFillColor(color.withAlphaComponent(isFlatNib ? 0.36 : 0.26).cgColor)
            ctx.fillEllipse(in: nibRect)

            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.72).cgColor)
            ctx.setLineWidth(2.1)
            ctx.strokeEllipse(in: nibRect.insetBy(dx: -0.45, dy: -0.45))

            ctx.setStrokeColor(color.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: nibRect)

            if isFlatNib && w >= 5 {
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
                ctx.setLineWidth(1.1)
                ctx.move(to: CGPoint(x: -w * 0.38, y: 0))
                ctx.addLine(to: CGPoint(x: w * 0.38, y: 0))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    private func drawConicalStylusShadow(
        at point: CGPoint,
        z: CGFloat,
        altitude: CGFloat,
        azimuth: CGFloat,
        in ctx: CGContext
    ) {
        let tiltProjection = cos(altitude)
        let coneLength = min(18.0 + tiltProjection * 50.0 + z * 24.0, 86.0)
        let tipRadius = 2.0 + z * 4.8
        let tailRadius = 6.2 + tiltProjection * 8.0 + z * 8.5
        let penumbraPad = 2.5 + z * 6.5
        let tipOffsetX = cos(azimuth) * (1.2 + z * 4.2) + (1.0 + z * 2.8)
        let tipOffsetY = sin(azimuth) * (1.2 + z * 4.2) + (1.6 + z * 3.8)
        let baseOpacity = max(0.045, 0.22 - z * 0.135)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.translateBy(x: point.x + tipOffsetX, y: point.y + tipOffsetY)
        ctx.rotate(by: azimuth)

        // 外层柔和半影锥
        let outerPath = CGMutablePath()
        let outerTipR = tipRadius + penumbraPad
        let outerTailR = tailRadius + penumbraPad * 1.35
        let outerLen = coneLength + penumbraPad
        outerPath.addArc(center: .zero, radius: outerTipR, startAngle: .pi * 0.5, endAngle: -.pi * 0.5, clockwise: false)
        outerPath.addLine(to: CGPoint(x: outerLen, y: -outerTailR))
        outerPath.addArc(center: CGPoint(x: outerLen, y: 0), radius: outerTailR, startAngle: -.pi * 0.5, endAngle: .pi * 0.5, clockwise: false)
        outerPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        let outerColors: [CGColor] = [
            UIColor.black.withAlphaComponent(baseOpacity * 0.36).cgColor,
            UIColor.black.withAlphaComponent(baseOpacity * 0.16).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        if let outerGrad = CGGradient(colorsSpace: colorSpace, colors: outerColors as CFArray, locations: [0.0, 0.45, 1.0]) {
            ctx.drawLinearGradient(
                outerGrad,
                start: CGPoint(x: -outerTipR, y: 0),
                end: CGPoint(x: outerLen + outerTailR, y: 0),
                options: []
            )
        }
        ctx.restoreGState()

        // 内层梯度主锥
        let innerPath = CGMutablePath()
        innerPath.addArc(center: .zero, radius: tipRadius, startAngle: .pi * 0.5, endAngle: -.pi * 0.5, clockwise: false)
        innerPath.addLine(to: CGPoint(x: coneLength, y: -tailRadius))
        innerPath.addArc(center: CGPoint(x: coneLength, y: 0), radius: tailRadius, startAngle: -.pi * 0.5, endAngle: .pi * 0.5, clockwise: false)
        innerPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.clip()
        let innerColors: [CGColor] = [
            UIColor.black.withAlphaComponent(baseOpacity * 0.78).cgColor,
            UIColor.black.withAlphaComponent(baseOpacity * 0.34).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        if let innerGrad = CGGradient(colorsSpace: colorSpace, colors: innerColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(
                innerGrad,
                start: CGPoint(x: -tipRadius, y: 0),
                end: CGPoint(x: coneLength + tailRadius, y: 0),
                options: []
            )
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }
}

private final class PaperInteractiveToolOverlay: UIView {
    var passesThrough: ((CGPoint) -> Bool)?
    var scale: CGFloat = 1 {
        didSet {
            if oldValue != scale, previewTape != nil {
                setNeedsDisplay()
            }
        }
    }

    private struct PreviewTape {
        var color: TapeColor
        var centerInStack: CGPoint
        var sizeInPagePoints: CGSize
        var rotation: CGFloat
    }

    private var previewTape: PreviewTape?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isAccessibilityElement = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) && passesThrough?(point) != true
    }

    func showTapePreview(
        color: TapeColor,
        centerInStack: CGPoint,
        sizeInPagePoints: CGSize,
        rotation: CGFloat
    ) {
        previewTape = PreviewTape(
            color: color,
            centerInStack: centerInStack,
            sizeInPagePoints: sizeInPagePoints,
            rotation: rotation
        )
        setNeedsDisplay()
    }

    func clearPreview() {
        guard previewTape != nil else { return }
        previewTape = nil
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let preview = previewTape, scale > 0, let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = preview.sizeInPagePoints.width * scale
        let h = preview.sizeInPagePoints.height * scale
        let cx = preview.centerInStack.x * scale
        let cy = preview.centerInStack.y * scale
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: preview.rotation)
        ctx.setAlpha(0.88)
        TapeArt.draw(
            preview.color,
            lifted: false,
            in: ctx,
            rect: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
        )
        ctx.restoreGState()
    }
}

extension EditorCanvasControlling {
    /// 按视口矩形提取纸张/PDF 主导手写笔迹的 sRGB 均值颜色，供 AI 界面按墨色自动切换明暗主题。
    func dominantInkColor(inViewportRect viewportRect: CGRect) -> UIColor? {
        (self as? PageStackController)?.resolveDominantInkColor(inViewportRect: viewportRect)
    }

    func setPaperInteractiveToolMode(_ mode: PaperInteractiveToolMode) {}
    func setTapeToolConfiguration(style: TapeStyle, bandWidth: CGFloat) {}
    func setStickyNoteToolStyle(_ style: StickyNotePaperStyle) {}
    func setWritingStyle(_ style: IBWritingStyleState) {}
}

// MARK: - 纸张 / PDF / 无限白板 统一 HTML 画笔引擎（与 NotabilityOverlayView 100% 同源物理 + PencilKit 零隐形落盘）

extension PageStackController {

    /// 供 Skydive 防冲突静止栅栏与自动化测试查询用户是否正在通过统一画笔引擎书写。
    var isUserActivelyWritingWithUnifiedPen: Bool {
        isUnifiedTouchDown || unifiedStrokeSession.isActive
    }

    /// 当前统一画笔引擎生效的完整笔刷配置（与 HTML 课件编辑器完全一致）。
    var activeUnifiedBrushConfiguration: CanvasBrushConfiguration {
        CanvasBrushConfiguration(writingStyle: activeWritingStyle)
    }

    /// 当前纸张/PDF/白板是否处于由统一 HTML 画笔引擎接管的正常书写态。
    var isUnifiedPenEngineEnabled: Bool {
        shouldUseUnifiedPenEngine
    }

    private var shouldUseUnifiedPenEngine: Bool {
        guard canHandwriteOnCanvas,
              !isModalShowing,
              !session.isBarrelEraserActive,
              (!toolbox.isRulerActive || usesPrecisionRuler),
              toolbox.shape == nil,
              textView == nil,
              cropView == nil else {
            return false
        }
        if case .pen = toolbox.choice {
            return true
        }
        return false
    }

    private func syncUnifiedPreferencesFromStore() {
        let store = InkBridgePreferencesStore.shared
        unifiedInkStabilization = CGFloat(store.inkStabilization)
        unifiedPressureCurve = CanvasPressureCurve(ibCurve: store.pressureCurve)
        unifiedPreviewView.pressureCurve = unifiedPressureCurve
        let pencilPrefs = store.pencilPreferences
        unifiedPencilCapture.holdToSnapEnabled = (pencilPrefs.holdToSnapMode != .off)
        unifiedPencilCapture.holdToSnapDuration = min(max(pencilPrefs.holdToSnapDelaySeconds, 0.25), ShapeSnap.holdDuration)
    }

    /// 暴露内部识别器给单元测试验证守卫与让行契约。
    var unifiedPencilCaptureRecognizer: PencilCaptureGestureRecognizer { unifiedPencilCapture }
    var unifiedNativeDrawingGuardRecognizer: UIGestureRecognizer { unifiedNativeDrawingGuard }

    private func isPageCanvasDrawingRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
        canvases.values.contains { pageCanvas in
            pageCanvas.both.contains { $0.drawingGestureRecognizer === recognizer }
        }
    }

    private func syncUnifiedPencilCaptureState() {
        let enabled = shouldUseUnifiedPenEngine
        unifiedPencilCapture.isCaptureEnabled = enabled
        unifiedPencilCapture.isEnabled = enabled
        unifiedPencilCapture.allowsFingerInput = (effectivePolicy == .anyInput)
        unifiedNativeDrawingGuard.isEnabled = enabled
    }

    /// 当用户通过纸张端 InkDish / ToolTray / 轻捏切换等路径直接改写 `Toolbox.shared` 笔刷属性时，同步刷新 `activeWritingStyle`。
    private func syncWritingStyleFromToolboxIfDiverged() {
        guard case .pen = toolbox.choice, let pen = toolbox.pen else { return }
        let sig = (ink: pen.ink, color: pen.color, width: pen.width)
        if let last = lastSyncedToolboxPenSignature,
           last.ink == sig.ink && last.color == sig.color && abs(last.width - sig.width) < 0.001 {
            return
        }
        lastSyncedToolboxPenSignature = sig
        activeWritingStyle.color = Self.inkColor(from: pen.uiColor)
        activeWritingStyle.lineWidth = min(max(pen.width, 0.3), 36.0)
        if let mappedKind = Self.brushKind(forToolboxInk: pen.ink, current: activeWritingStyle.brushKind) {
            activeWritingStyle.brushKind = mappedKind
        }
        if !isUnifiedTouchDown {
            unifiedPreviewView.activeBrush = activeUnifiedBrushConfiguration
        }
    }

    private static func inkColor(from uiColor: UIColor) -> InkColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return InkColor(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
        }
        return .graphite
    }

    private static func brushKind(forToolboxInk rawInk: String, current: ToolBrushKind) -> ToolBrushKind? {
        let pkType = PKInkingTool.InkType(rawValue: rawInk) ?? .pen
        switch pkType {
        case .pen:
            return current == .ballpoint ? .ballpoint : .ballpoint
        case .monoline:
            // 当压感关闭时 ClassicPaperEditorView 会把 ballpoint/fountainPen/reed 映射到 .monoline，保留原笔刷语义
            if current == .ballpoint || current == .fountainPen || current == .monoline || current == .reed {
                return current
            }
            return .monoline
        case .fountainPen:
            return .fountainPen
        case .pencil:
            return .pencil
        case .marker:
            return .highlighter
        case .watercolor:
            return .watercolor
        case .crayon:
            return .crayon
        default:
            if #available(iOS 26.0, *), pkType == .reed {
                return .reed
            }
            return nil
        }
    }

    private func unifiedTargetPage(forViewportPoint point: CGPoint) -> (pageID: UUID, pageIndex: Int)? {
        guard isViewLoaded, bakedScale > 0, !pages.isEmpty else { return nil }
        let inContent = contentView.convert(point, from: view)
        if let solo = layout.solo, pages.indices.contains(solo), layout.frames.indices.contains(solo) {
            let page = pages[solo]
            if layout.frames[solo].scaled(by: bakedScale).contains(inContent),
               canvases[page.id]?.isLoaded == true {
                return (page.id, solo)
            }
            return nil
        }
        for idx in pages.indices where layout.isLaidOut(idx, in: pages) && layout.frames.indices.contains(idx) {
            let page = pages[idx]
            if layout.frames[idx].scaled(by: bakedScale).contains(inContent),
               canvases[page.id]?.isLoaded == true {
                return (page.id, idx)
            }
        }
        return nil
    }

    private func makeUnifiedAnchorTransform(forPageIndex pageIndex: Int) -> InkAnchorTransform? {
        guard isViewLoaded, bakedScale > 0, pages.indices.contains(pageIndex),
              layout.frames.indices.contains(pageIndex),
              let origin = convertPagePointToViewport(.zero, pageIndex: pageIndex),
              let axis = convertPagePointToViewport(CGPoint(x: 100, y: 0), pageIndex: pageIndex) else {
            return nil
        }
        let scale = (axis.x - origin.x) / 100.0
        guard scale.isFinite, scale > 0.01 else { return nil }
        let contentToScreen = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y)
        let pageRectInViewport = convertPageRectToViewport(
            CGRect(origin: .zero, size: pages[pageIndex].size),
            pageIndex: pageIndex
        ) ?? view.bounds
        return InkAnchorTransform(
            contentToScreen: contentToScreen,
            screenToContent: contentToScreen.inverted(),
            visibleContainerClipRect: pageRectInViewport,
            isGlobalBlackboard: pages[pageIndex].isBoard
        )
    }

    private func updateUnifiedPreviewClip(forPageIndex pageIndex: Int) {
        guard isViewLoaded, pages.indices.contains(pageIndex),
              let pageViewport = convertPageRectToViewport(CGRect(origin: .zero, size: pages[pageIndex].size), pageIndex: pageIndex) else {
            unifiedPreviewClipView.frame = view.bounds
            unifiedPreviewView.frame = view.bounds
            return
        }
        let clip = pageViewport.intersection(view.bounds)
        let resolvedClip = (clip.isNull || clip.isEmpty) ? view.bounds : clip
        unifiedPreviewClipView.frame = resolvedClip
        unifiedPreviewView.frame = CGRect(
            x: -resolvedClip.minX,
            y: -resolvedClip.minY,
            width: view.bounds.width,
            height: view.bounds.height
        )
    }

    private func clearPendingUnifiedHandoffPreview() {
        pendingUnifiedHandoffClear?.cancel()
        pendingUnifiedHandoffClear = nil
        pendingUnifiedHandoffPageID = nil
        guard !isUnifiedTouchDown else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        unifiedPreviewView.clearAll()
        CATransaction.commit()
    }

    private func cancelUnifiedStroke() {
        unifiedPencilCapture.cancelForLayerChange()
        isUnifiedTouchDown = false
        unifiedActiveTarget = nil
        activeUnifiedStrokeSnapshot = nil
        pendingUnifiedCircleSelect = nil
        rulerEdgeLock = nil
        precisionRulerView?.setLiveDrawnLengthCM(nil)
        unifiedStrokeSession.reset()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        unifiedPreviewView.clearAll()
        CATransaction.commit()
    }

    private func projectSamplesForPrecisionRuler(_ samples: [PencilSamplePoint], lock: (edgeSign: CGFloat, startAlongPt: CGFloat)) -> [PencilSamplePoint] {
        guard let ruler = precisionRulerView, !ruler.isHidden else { return samples }
        var latestAlong = lock.startAlongPt
        let projected = samples.map { sample -> PencilSamplePoint in
            var copy = sample
            if let hit = ruler.projectPointToRulerEdge(sample.location, forcedEdgeSign: lock.edgeSign) {
                copy.location = hit.projected
                latestAlong = hit.alongPt
            }
            return copy
        }
        ruler.setLiveDrawnLengthCM(abs(latestAlong - lock.startAlongPt) / max(ruler.pointsPerCM, 1.0))
        return projected
    }

    /// 统一画笔事件入口（由 `unifiedPencilCapture` 驱动，同时暴露给自动化测试以便与 `NotabilityOverlayView` 做同源样本比对）。
    func handleUnifiedPencilEvent(_ event: PencilCaptureEvent) {
        guard event.phase == .began || isUnifiedTouchDown else { return }

        switch event.phase {
        case .began:
            let probePoint = event.coalescedSamples.first?.location ?? event.primarySample.location
            guard shouldUseUnifiedPenEngine,
                  let target = unifiedTargetPage(forViewportPoint: probePoint) else {
                return
            }

            // 清除上一笔可能仍在等待 Metal 交接的预览层，进入新的一笔
            pendingUnifiedHandoffClear?.cancel()
            pendingUnifiedHandoffClear = nil
            pendingUnifiedHandoffPageID = nil
            unifiedPreviewView.clearAll()

            // 在落笔瞬间冻结当笔参数快照，确保同一笔从落笔到抬笔/吸附全程参数一致
            let snapshot = UnifiedStrokeSnapshot(
                brush: activeUnifiedBrushConfiguration,
                pressureCurve: unifiedPressureCurve,
                stabilization: unifiedInkStabilization
            )
            let brush = snapshot.brush
            let curve = snapshot.pressureCurve
            let stabilization = snapshot.stabilization

            isUnifiedTouchDown = true
            unifiedActiveTarget = target
            activeUnifiedStrokeSnapshot = snapshot
            pendingUnifiedCircleSelect = nil

            hoverOverlayView.hideForTouchDown()
            BenchProbes.touchDown()
            if directlyEditingShape { clearInkSelection() }
            if session.selection != nil { select(nil) }
            if inkSelection[target.pageID] != nil { setInkSelection([:]) }
            if !unreadWriting.isEmpty { typingTimer?.cancel() }
            session.onTouchDown?()
            onCanvasTouchDown?()
            if session.aiCoordinator.isAIEnabled {
                session.aiCoordinator.notifyStrokeBegan()
            }

            updateUnifiedPreviewClip(forPageIndex: target.pageIndex)
            let page = pages[target.pageIndex]
            func previewColor(night: Bool) -> UIColor? {
                guard page.inkAppearance(night: night) == .dark else { return nil }
                return PKInkingTool.convertColor(
                    brush.color.uiColor.withAlphaComponent(1.0), from: .light, to: .dark
                ).withAlphaComponent(1.0)
            }
            if (isExternalMirroring || isPresenting), !isCovered,
               let ink = ExternalDisplay.shared.inkOverlay(for: self),
               let transform = makeUnifiedAnchorTransform(forPageIndex: target.pageIndex) {
                let frame = layout.frames[target.pageIndex]
                let toStack = transform.screenToContent.concatenating(
                    CGAffineTransform(translationX: frame.minX, y: frame.minY)
                )
                var covered: [CGPath] = []
                for item in page.items where item.isOverInk && !session.liftedTapes.contains(item.id) {
                    var mapping = item.placement.concatenating(transform.contentToScreen)
                    covered.append(CGPath(rect: CGRect(origin: .zero, size: item.size), transform: &mapping))
                }
                for note in page.stickyNotes where !note.isPeeled {
                    covered.append(CGPath(rect: note.rect.applying(transform.contentToScreen), transform: nil))
                }
                // 外屏 PageRenderer 始终按原纸色渲染，独立于教师端夜间模式。
                ink.begin(unifiedPreviewView, placement: .init(
                    toContent: toStack, clip: transform.visibleContainerClipRect.intersection(view.bounds),
                    covered: covered, page: (page.id, frame), inkColor: previewColor(night: false)
                ))
            }
            unifiedPreviewView.activeBrush = brush
            unifiedPreviewView.pressureCurve = curve
            unifiedPreviewView.displayColorOverride = previewColor(night: night)

            var initialSamples = event.coalescedSamples
            if usesPrecisionRuler, let ruler = precisionRulerView, !ruler.isHidden,
               let hit = ruler.projectPointToRulerEdge(probePoint) {
                let lock = (edgeSign: hit.edgeSign, startAlongPt: hit.alongPt)
                rulerEdgeLock = lock
                initialSamples = projectSamplesForPrecisionRuler(initialSamples, lock: lock)
            } else {
                rulerEdgeLock = nil
            }

            let started = unifiedStrokeSession.begin(
                samples: initialSamples,
                brush: brush,
                pressureCurve: curve,
                stabilization: stabilization,
                bypassPositionFilter: rulerEdgeLock != nil
            )
            unifiedPreviewView.updateActiveRibbon(
                coalesced: started.ribbonPoints,
                predicted: [],
                samples: started.samples,
                newCoalescedStartIndex: 0
            )

        case .moved:
            guard isUnifiedTouchDown, let snapshot = activeUnifiedStrokeSnapshot else { return }
            let movedCoalesced: [PencilSamplePoint]
            let movedPredicted: [PencilSamplePoint]
            var movedPrimary = event.primarySample
            if let lock = rulerEdgeLock {
                movedCoalesced = projectSamplesForPrecisionRuler(event.coalescedSamples, lock: lock)
                movedPredicted = []
                if let ruler = precisionRulerView, let hit = ruler.projectPointToRulerEdge(movedPrimary.location, forcedEdgeSign: lock.edgeSign) {
                    movedPrimary.location = hit.projected
                }
            } else {
                movedCoalesced = event.coalescedSamples
                movedPredicted = event.predictedSamples
            }
            let outcome = unifiedStrokeSession.move(
                coalesced: movedCoalesced,
                predicted: movedPredicted,
                primary: movedPrimary,
                brush: snapshot.brush,
                pressureCurve: snapshot.pressureCurve,
                stabilization: snapshot.stabilization,
                bypassPositionFilter: rulerEdgeLock != nil,
                viewportBounds: view.bounds
            )
            if let alignedPoint = outcome.alignedAnglePoint,
               InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
                if #available(iOS 17.5, *) {
                    UICanvasFeedbackGenerator(view: view).alignmentOccurred(at: alignedPoint)
                } else {
                    snapFeedback.selectionChanged()
                }
            }
            if let snapped = outcome.snappedShape {
                unifiedPreviewView.snappedShapePreview = snapped
                unifiedPreviewView.setNeedsDisplay()
                return
            }
            unifiedPreviewView.updateActiveRibbon(
                coalesced: outcome.coalescedRibbonPoints,
                predicted: outcome.predictedRibbonPoints,
                samples: outcome.coalescedSamples,
                newCoalescedStartIndex: outcome.previousRibbonCount
            )

        case .ended:
            isUnifiedTouchDown = false
            let snapshot = activeUnifiedStrokeSnapshot ?? UnifiedStrokeSnapshot(
                brush: activeUnifiedBrushConfiguration,
                pressureCurve: unifiedPressureCurve,
                stabilization: unifiedInkStabilization
            )
            activeUnifiedStrokeSnapshot = nil
            let brush = snapshot.brush
            let curve = snapshot.pressureCurve
            let stabilization = snapshot.stabilization
            guard let target = unifiedActiveTarget,
                  let transform = makeUnifiedAnchorTransform(forPageIndex: target.pageIndex),
                  let canvas = canvases[target.pageID], canvas.isLoaded else {
                unifiedActiveTarget = nil
                pendingUnifiedCircleSelect = nil
                unifiedStrokeSession.reset()
                unifiedPreviewView.clearAll()
                return
            }
            let pendingCircle = pendingUnifiedCircleSelect
            let activeRulerLock = rulerEdgeLock
            rulerEdgeLock = nil
            precisionRulerView?.setLiveDrawnLengthCM(nil)
            unifiedActiveTarget = nil
            pendingUnifiedCircleSelect = nil

            let endedCoalesced: [PencilSamplePoint]
            var endedPrimary = event.primarySample
            if let activeRulerLock {
                endedCoalesced = projectSamplesForPrecisionRuler(event.coalescedSamples, lock: activeRulerLock)
                if let ruler = precisionRulerView, let hit = ruler.projectPointToRulerEdge(endedPrimary.location, forcedEdgeSign: activeRulerLock.edgeSign) {
                    endedPrimary.location = hit.projected
                }
                precisionRulerView?.setLiveDrawnLengthCM(nil)
            } else {
                endedCoalesced = event.coalescedSamples
            }

            let completed = unifiedStrokeSession.end(
                coalesced: endedCoalesced,
                primary: endedPrimary,
                brush: brush,
                pressureCurve: curve,
                stabilization: stabilization,
                bypassPositionFilter: activeRulerLock != nil,
                isRuler: activeRulerLock != nil
            )

            // 清除预测尾段，准备无闪烁零跳变交接给原生 PKCanvasView
            let resolvedSnappedShape: SnappedShape? = completed.snappedShape.map {
                softGridSnapViewportShape($0, pageID: target.pageID, transform: transform)
            }
            if let snapped = resolvedSnappedShape {
                unifiedPreviewView.snappedShapePreview = snapped
                unifiedPreviewView.snappedStartPoint = completed.snappedStart
                unifiedPreviewView.setNeedsDisplay()
            } else {
                unifiedPreviewView.updateActiveRibbon(
                    coalesced: completed.ribbonPoints,
                    predicted: [],
                    samples: completed.samples,
                    newCoalescedStartIndex: max(0, completed.ribbonPoints.count - 1)
                )
            }

            let newStrokes: [PKStroke]
            if let snapped = resolvedSnappedShape {
                newStrokes = CanvasStrokeEngine.makeSnappedPKStrokes(
                    shape: snapped,
                    startingNear: completed.snappedStart,
                    brush: brush,
                    referenceSamples: completed.samples,
                    transform: transform,
                    pressureCurve: curve,
                    encoding: .nativePencilKit
                )
            } else {
                newStrokes = CanvasStrokeEngine.makePKStrokes(
                    fromRibbonPoints: completed.ribbonPoints,
                    samples: completed.samples,
                    brush: brush,
                    transform: transform,
                    encoding: .nativePencilKit
                )
            }

            guard !newStrokes.isEmpty else {
                unifiedPreviewView.clearAll()
                return
            }

            let before = document.loadedInk(target.pageID) ?? PKDrawing()

            // 1. 圈选停顿（Circle to Select）
            if let circle = pendingCircle,
               circle.pageID == target.pageID,
               let drawn = newStrokes.first,
               let frame = stackFrames[target.pageID] {
                let withLoop = PKDrawing(strokes: before.strokes + [drawn])
                document.undoManager.withInkUndoStep {
                    _ = document.updateInk([target.pageID: withLoop], actionName: String(localized: "Handwriting"))
                }
                let stack = circle.outline.map { CGPoint(x: $0.x + frame.minX, y: $0.y + frame.minY) }
                unifiedPreviewView.clearAll()
                replaceLastStroke(drawn, with: nil, on: canvas, pageID: target.pageID, actionName: String(localized: "Circle to Select")) { [weak self] in
                    guard let self else { return }
                    let mode = self.session.mode
                    self.session.selectInk(inside: stack)
                    guard self.session.mode == .selecting else { return }
                    self.registerSelection(inside: stack, from: mode)
                    if let snappedCircle = circle.circle {
                        self.heldLoop = (target.pageID, drawn.path.creationDate, snappedCircle, circle.shapeName)
                    }
                }
                return
            }

            // 2. 涂抹擦除（Scribble to Erase）
            if completed.snappedShape == nil,
               newStrokes.count == 1,
               brush.dashStyle == .solid,
               !before.strokes.isEmpty,
               PencilGestures.writes(paperTool),
               PencilGestures.scribbleErases,
               let drawn = newStrokes.first,
               let erased = PencilGestures.erasing(drawn, from: before, ScribbleSensitivity.current.thresholds) {
                unifiedPreviewView.clearAll()
                document.undoManager.withInkUndoStep {
                    _ = document.updateInk([target.pageID: erased.drawing], actionName: String(localized: "Scribble Erase"))
                }
                if InkBridgePreferencesStore.shared.pencilPreferences.enableHapticFeedback {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                AccessibilityNotification.Announcement(String(localized: "\(erased.count) strokes erased")).post()
                if !unreadWriting.isEmpty { readWritingAfterARest() }
                return
            }

            // 3. 原子提交至 NotebookDocument（单步撤销 + 同步 PageCanvasView / ZoomCanvas / 外接镜像 / 持久化）
            let actionName: String
            if completed.snappedShape != nil {
                actionName = String(localized: "Straighten Shape")
            } else if brush.brushKind == .highlighter {
                actionName = "荧光标注"
            } else {
                actionName = "手写笔迹"
            }

            // 零闪烁交接栅栏：保留实时预览直到目标页 PKCanvasView 完成 Metal 渲染（或 120ms 兜底清理）
            pendingUnifiedHandoffPageID = target.pageID
            let fallbackClear = DispatchWorkItem { [weak self] in
                self?.clearPendingUnifiedHandoffPreview()
            }
            pendingUnifiedHandoffClear = fallbackClear
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: fallbackClear)

            let updatedDrawing = PKDrawing(strokes: before.strokes + newStrokes)
            // updateInk 同步通知 didReplaceInkOf 安排底图。先保留本笔，再由该页的新位图接管。
            let projection = unifiedPreviewView.projection
            projection?.commitWriting(completed)
            pendingPureAppendPageID = target.pageID
            let committed = document.undoManager.withInkUndoStep {
                document.updateInk([target.pageID: updatedDrawing], actionName: actionName)
            }
            pendingPureAppendPageID = nil
            guard committed else {
                projection?.rejectLastCommit()
                clearPendingUnifiedHandoffPreview()
                return
            }
            BenchProbes.strokeEnded(document.loadedInk(target.pageID)?.strokes.last, file: document.package.inkURL(target.pageID))
            if (isExternalMirroring || isPresenting), document.inkObserver !== self {
                invalidateExternalProjectionCache(
                    for: target.pageID,
                    keepImageUntilRerendered: true,
                    keepLayerCache: true,
                    preserveBakedInk: true
                )
                mirrorPresentation(debouncedForWriting: true)
            }

            // 4. 手写转文字（Handwriting to Text）
            if toolbox.typesHandwriting, PencilGestures.writes(paperTool), completed.snappedShape == nil {
                for s in newStrokes {
                    unreadWriting[target.pageID, default: []].insert(s.path.creationDate)
                }
                readWritingAfterARest()
            }

            // 5. PDF 荧光笔文字行吸附（保持原生 PDF 文字行高亮体验）
            if PDFText.snapsHighlighter,
               brush.brushKind == .highlighter,
               brush.dashStyle == .solid,
               completed.snappedShape == nil,
               newStrokes.count == 1,
               let drawn = newStrokes.first,
               pages.indices.contains(target.pageIndex),
               case .pdf(let file, let pdfIndex) = pages[target.pageIndex].background {
                let points = PencilGestures.points(of: drawn)
                if PDFText.runsAlongALine(points) {
                    let url = document.package.assetURL(file)
                    let size = pages[target.pageIndex].size
                    Task { [weak self, weak canvas] in
                        guard let self else { return }
                        let line = await self.pdfText.line(under: points, file: url, index: pdfIndex, pageSize: size)
                        guard let canvas, let line else { return }
                        self.replaceLastStroke(
                            drawn,
                            with: TextHighlight.stroke(over: line, ink: drawn.ink, replacing: drawn),
                            on: canvas,
                            pageID: target.pageID,
                            actionName: String(localized: "Snap Highlighter"),
                            announcement: String(localized: "Highlight laid over the text")
                        )
                    }
                }
            }

            // 6. AI 助手逐笔接入
            if session.aiCoordinator.isAIEnabled {
                let screenPointsForAI = completed.ribbonPoints.map(\.location)
                let committedColor = newStrokes.first?.ink.color ?? brush.color.uiColor
                session.aiCoordinator.handleCompletedStroke(
                    screenPoints: screenPointsForAI,
                    viewportBounds: view.bounds,
                    inkColor: committedColor
                )
            }

        case .cancelled:
            isUnifiedTouchDown = false
            unifiedActiveTarget = nil
            activeUnifiedStrokeSnapshot = nil
            pendingUnifiedCircleSelect = nil
            rulerEdgeLock = nil
            precisionRulerView?.setLiveDrawnLengthCM(nil)
            unifiedStrokeSession.reset()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            unifiedPreviewView.clearAll()
            CATransaction.commit()
        }
    }

    /// 处理纸张/PDF 统一画笔的「画完停顿自动吸附（Draw & Hold）」与「圈选停顿（Circle to Select）」。
    func handleUnifiedDrawAndHold(at sample: PencilSamplePoint, accumulatedSamples: [PencilSamplePoint]) {
        guard isUnifiedTouchDown,
              let target = unifiedActiveTarget,
              let snapshot = activeUnifiedStrokeSnapshot,
              let transform = makeUnifiedAnchorTransform(forPageIndex: target.pageIndex) else {
            return
        }
        let pencilPrefs = InkBridgePreferencesStore.shared.pencilPreferences
        let brush = snapshot.brush

        // 若启用了圈选停顿（Circle to Select）且闭环套住了页面已有笔迹，则优先生效圈选而非压扁为椭圆
        if PencilGestures.circleSelects,
           PencilGestures.writes(paperTool),
           brush.dashStyle == .solid,
           let before = document.loadedInk(target.pageID), !before.strokes.isEmpty {
            let candidateStrokes = CanvasStrokeEngine.makePKStrokes(
                fromRibbonPoints: unifiedStrokeSession.activeRibbonPoints,
                samples: unifiedStrokeSession.activeStrokeSamples,
                brush: brush,
                transform: transform,
                encoding: .nativePencilKit
            )
            if let candidate = candidateStrokes.first,
               let outline = PencilGestures.outline(of: candidate, roundInkIn: before) {
                let snapped = ShapeSnap.isEnabled ? ShapeSnap.snapped(candidate) : nil
                if toolbox.typesHandwriting || !PencilGestures.keepsFigure(snapped?.shape) {
                    let ellipseCircle: PKStroke? = {
                        if let snapped, case .ellipse = snapped.shape { return snapped.stroke }
                        return nil
                    }()
                    pendingUnifiedCircleSelect = (
                        pageID: target.pageID,
                        outline: outline,
                        circle: ellipseCircle,
                        shapeName: snapped?.shape.displayName ?? String(localized: "Circle")
                    )
                    if pencilPrefs.enableHapticFeedback {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    return
                }
            }
        }

        // 手写转文字模式下不把笔迹吸附为图形
        guard !toolbox.typesHandwriting else { return }

        guard let outcome = unifiedStrokeSession.applyDrawAndHold(
            at: sample,
            fallbackSamples: accumulatedSamples,
            holdSnapMode: pencilPrefs.holdToSnapMode
        ) else {
            return
        }
        if pencilPrefs.enableHapticFeedback {
            if let aligned = outcome.alignedAnglePoint {
                if #available(iOS 17.5, *) {
                    UICanvasFeedbackGenerator(view: view).alignmentOccurred(at: aligned)
                } else {
                    snapFeedback.selectionChanged()
                }
            }
            if #available(iOS 17.5, *) {
                UICanvasFeedbackGenerator(view: view).pathCompleted(at: sample.location)
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        let previewShape = softGridSnapViewportShape(outcome.shape, pageID: target.pageID, transform: transform)
        unifiedPreviewView.snappedShapePreview = previewShape
        unifiedPreviewView.snappedStartPoint = outcome.startPoint
        unifiedPreviewView.setNeedsDisplay()
    }
}

/// 纸张/PDF 统一画笔模式下的底页原生 `PKCanvasView` 防泄漏守卫识别器：
/// - 保持底页 `PKCanvasView.drawingGestureRecognizer.isEnabled == canHandwriteOnCanvas` 与 `hitTest` 契约完全不变；
/// - 当统一画笔引擎激活时，对任意触控（含掌压、异步双指滚屏/捏合、滚动中误触、胶带/链接点按）进入 `.began`，
///   配合 `canvas.drawingGestureRecognizer.require(toFail: unifiedNativeDrawingGuard)` 100% 阻断底页原生 PencilKit 误落墨，
///   同时对 `scrollView`、胶带、条目、工具手势与 `unifiedPencilCapture` 保持零拦截并行。
private final class UnifiedPenNativeGuardRecognizer: UIGestureRecognizer {
    var shouldBlockNativeDrawing: () -> Bool = { false }
    var shouldPreventRecognizer: (UIGestureRecognizer) -> Bool = { _ in false }
    private var activeTouches: Set<UITouch> = []

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.pencil.rawValue),
            NSNumber(value: UITouch.TouchType.direct.rawValue)
        ]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        shouldPreventRecognizer(preventedGestureRecognizer)
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard shouldBlockNativeDrawing() else {
            if activeTouches.isEmpty { state = .failed }
            return
        }
        activeTouches.formUnion(touches)
        state = (state == .possible) ? .began : .changed
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !activeTouches.isEmpty else { return }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            state = (state == .began || state == .changed) ? .ended : .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            state = (state == .began || state == .changed) ? .cancelled : .failed
        }
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
    }
}

extension PageStackController {
    func captureSelectedInkForAI() -> AILassoCapture? {
        settleInkTrial()
        guard !holdsInk, !inkSelection.isEmpty, let box = inkLasso?.selectionBounds else { return nil }
        let sources = pages.compactMap { page -> AIInkSource? in
            guard let indices = inkSelection[page.id], let drawing = document.loadedInk(page.id) else { return nil }
            return AIInkSource(documentID: document.id, layer: page.id.uuidString, drawing: drawing, indices: indices)
        }
        guard sources.count == inkSelection.count else { return nil }
        return AILassoCapture(sources: sources, viewportRect: view.convert(box.scaled(by: bakedScale), from: contentView))
    }

    func canReplaceAIInk(_ sources: [AIInkSource]) -> Bool {
        guard !holdsInk, !document.isReadOnly, !sources.isEmpty, !isPresenting, replay == nil,
              pages.indices.contains(session.currentPage),
              sources.contains(where: { $0.layer == pages[session.currentPage].id.uuidString }),
              inkSelection.isEmpty || inkSelection.count == sources.count else { return false }
        return sources.allSatisfy { source in
            guard let pageID = UUID(uuidString: source.layer), index(of: pageID) != nil,
                  let drawing = document.loadedInk(pageID),
                  inkSelection.isEmpty || inkSelection[pageID] != nil else { return false }
            return source.matches(documentID: document.id, layer: pageID.uuidString,
                                  drawing: drawing, selection: inkSelection[pageID] ?? [])
        }
    }

    /// The PNG must be on disk before the first edit. Validate after the last suspension and group both writes.
    func replaceAIInk(_ sources: [AIInkSource], withFile file: String, imageSize: CGSize) -> Bool {
        settleInkTrial()
        guard canReplaceAIInk(sources), let first = sources.first, let id = UUID(uuidString: first.layer),
              let index = index(of: id), imageSize.width > 0, imageSize.height > 0,
              FileManager.default.fileExists(atPath: document.package.assetURL(file).path(percentEncoded: false)) else { return false }
        var changes: [UUID: PKDrawing] = [:]
        for source in sources {
            guard let pageID = UUID(uuidString: source.layer), let drawing = document.loadedInk(pageID) else { return false }
            changes[pageID] = drawing.removingStrokes(at: Set(source.indices))
        }
        let pageSize = pages[index].size
        let scale = min(max(first.bounds.width, 80) / imageSize.width,
                        pageSize.width / imageSize.width, pageSize.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let center = CGPoint(x: min(pageSize.width - size.width / 2, max(size.width / 2, first.bounds.midX)),
                             y: min(pageSize.height - size.height / 2, max(size.height / 2, first.bounds.midY)))
        let item = PageItem(content: .image(file: file), center: center, size: size)
        let action = "替换为印刷公式"
        document.undoManager.beginUndoGrouping()
        defer { document.undoManager.endUndoGrouping() }
        isMovingInk = true
        defer { isMovingInk = false }
        guard document.updateInk(changes, actionName: action) else { return false }
        document.updateItems(onPage: id, actionName: action) { $0.append(item) }
        setInkSelection([:])
        return true
    }
}
