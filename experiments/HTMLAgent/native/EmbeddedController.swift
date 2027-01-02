#if os(iOS)
import UIKit
import WebKit

/// Each scene hosts its own editor. NotebookLink reserves individual draft IDs.
@MainActor
public final class InkAuthoringViewController: UIViewController {
    public static weak var sharedModelProvider: (any InkAuthoringModelProvider)?
    public static weak var sharedVoiceInputProvider: (any InkAuthoringVoiceInputProvider)?
    public static weak var sharedMediaDecoderProvider: (any InkAuthoringMediaDecoderProvider)?

    /// 用于没有打包离线排版引擎的本地旧课件。新课件自带运行时，脚本会直接退出。
    public static let localCourseMathScript: String? = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "reader-math", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    public static func readLegacyKeychainConnection() -> [String: Any]? {
        WorkshopConnection.readLegacyKeychainConnection()
    }

    public static func notifyUnifiedModelConfigChanged() {
        connection.reloadFromUnifiedProvider()
        NotificationCenter.default.post(name: AuthoringBridgeHub.unifiedModelConfigDidChange, object: nil)
    }

    private static let connection = WorkshopConnection()
    private static let projects = LabLibrary(root:
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InkBridgeAuthoring/Projects", isDirectory: true))

    public static func removeProjects(for notebook: UUID) throws {
        try projects.removeProjects(for: notebook)
    }
    public static func recentConversations(storage: URL? = nil) async throws -> [InkRecentConversation] {
        let library=storage.map { LabLibrary(root: $0) } ?? projects
        return try await library.recentConversations()
    }

    public static func stagedCoursewares(storage: URL? = nil) async throws -> [InkStagedCourseware] {
        let library = storage.map { LabLibrary(root: $0) } ?? projects
        return try await library.stagedCoursewares()
    }

    public static func extractStagedHTML(id: String, storage: URL? = nil) async throws -> (title: String, html: String) {
        let library = storage.map { LabLibrary(root: $0) } ?? projects
        return try await library.extractStagedHTML(id: id)
    }

    public static func markStagedAsLinked(id: String, notebookID: UUID, html: String, storage: URL? = nil) async throws {
        let library = storage.map { LabLibrary(root: $0) } ?? projects
        try await library.markStagedAsLinked(id: id, notebookID: notebookID, html: html)
    }

    public static func deleteStagedCourseware(id: String, storage: URL? = nil) async throws {
        let library = storage.map { LabLibrary(root: $0) } ?? projects
        try await library.deleteStagedCourseware(id: id)
    }

    public func showConversation(_ item: InkRecentConversation) {
        guard !isViewLoaded else {return}
        link.restoreOnStart=item
    }

    public func showProject(id: String, chatID: String? = nil) {
        guard !isViewLoaded else { return }
        link.restoreProjectOnStart = (id: id.lowercased(), chatID: chatID)
    }

    public func setTaskCallbacks(minimize: @escaping @MainActor (InkAuthoringActivity) throws -> Void,
                                 activity: @escaping @MainActor (InkAuthoringActivity) -> Void) {
        link.onMinimize=minimize
        link.onActivity=activity
    }

    public func resumeEditor() {
        guard !invalidated,let host,!link.finished else {return}
        link.resume()
        host.shell.evaluateJavaScript("void window.labResume?.()",completionHandler:nil)
    }
    private let link: NotebookLink
    private let fillsVerticalEdges: Bool
    private let presentationMode: InkAuthoringPresentationMode
    private var host: LabHost?
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let overlay = UIView()
    private var timeout: Task<Void, Never>?
    private var invalidated = false
    private var pendingCanvasEvent: (revision: String, pageIndex: Int, isBoard: Bool, strokeCount: Int)?
    private var pendingSplitExpanded: Bool?
    private var externalChromeInsets: (top: CGFloat, leading: CGFloat) = (0, 0)
    private var lastSentChromeInsets: (top: CGFloat, leading: CGFloat)?

    private static func session(for storage: URL?) -> WorkshopConnection {
        #if DEBUG && SWIFT_PACKAGE
        if let storage, let fixture = OfflineChatProbe.connection(for: storage) { return fixture }
        #endif
        return storage == nil ? connection : WorkshopConnection()
    }

    public init(source: InkAuthoringDocument?, start: InkAuthoringStart, storage: URL? = nil,
                fillsVerticalEdges: Bool = false,
                presentationMode: InkAuthoringPresentationMode = .fullScreen,
                canvasProvider: (any InkAuthoringCanvasProvider)? = nil,
                libraryProvider: (any InkAuthoringLibraryProvider)? = nil,
                onRequestExpand: (@MainActor (Bool) -> Void)? = nil,
                onCloseSplit: (@MainActor () -> Void)? = nil,
                submit: @escaping @MainActor (InkAuthoringOutput) async throws -> UUID,
                previous: @escaping @MainActor () async throws -> String?,
                finish: @escaping @MainActor () -> Void) {
        self.fillsVerticalEdges = fillsVerticalEdges
        self.presentationMode = presentationMode
        let library = storage.map { LabLibrary(root: $0) } ?? Self.projects
        link = NotebookLink(library: library, source: source, start: start,
                            presentationMode: presentationMode,
                            canvasProvider: canvasProvider,
                            libraryProvider: libraryProvider,
                            onRequestExpand: onRequestExpand,
                            onCloseSplit: onCloseSplit,
                            connection: Self.session(for: storage),
                            submit: submit, previous: previous, finish: finish)
        super.init(nibName: nil, bundle: nil)
        if presentationMode == .fullScreen {
            modalPresentationStyle = .fullScreen
            isModalInPresentation = true
        }
    }

    /// 供宿主 SwiftUI 容器透传窗口安全区与左上角红黄绿灯前导避让宽，动态同步为 WebView CSS 变量 `--ink-safe-top` / `--ink-traffic-leading`。
    public func updateWindowChromeInsets(top: CGFloat, leading: CGFloat) {
        guard !invalidated else { return }
        let cleanTop = max(0, top)
        let cleanLeading = max(0, leading)
        guard abs(externalChromeInsets.top - cleanTop) > 0.25 || abs(externalChromeInsets.leading - cleanLeading) > 0.25 else {
            return
        }
        externalChromeInsets = (cleanTop, cleanLeading)
        syncChromeInsetsToHost()
    }

    public func notifyCanvasChanged(revision: String, pageIndex: Int, isBoard: Bool, strokeCount: Int) {
        guard !invalidated else { return }
        pendingCanvasEvent = (revision, pageIndex, isBoard, strokeCount)
        host?.notifyCanvasChanged(revision: revision, pageIndex: pageIndex, isBoard: isBoard, strokeCount: strokeCount)
    }

    public func setSplitExpanded(_ expanded: Bool) {
        guard !invalidated else { return }
        pendingSplitExpanded = expanded
        host?.setSplitExpanded(expanded)
    }

    /// 供 Skydive 场景 A 实时语音协同读取当前课件工坊状态。
    public func readVoiceState() async -> [String: Any]? {
        guard !invalidated, let host else { return nil }
        return await host.readVoiceState()
    }

    /// 供 Skydive 场景 A 实时语音协同直连驱动 `window.labVoiceDispatch(...)`。
    public func dispatchVoiceCommand(op: String, page: Int?, instruction: String) async throws -> String {
        guard !invalidated, let host else {
            return #"{"ok":false,"error":"editor_invalidated"}"#
        }
        return try await host.dispatchVoiceCommand(op: op, page: page, instruction: instruction)
    }

    /// 供 Skydive 场景 A 实时语音多模态截取当前课件预览画面。
    public func capturePreviewSnapshotImage() async -> UIImage? {
        guard !invalidated, let host else { return nil }
        return await host.capturePreviewSnapshotImage()
    }

    /// 供 Skydive 实时语音在课件预览/工坊画面上执行点击、调节滑块、拖拽、滑动、翻页操控。
    public func performPreviewUIAction(
        op: String,
        nx: Double?,
        ny: Double?,
        endX: Double? = nil,
        endY: Double? = nil,
        direction: String?,
        amount: Double?,
        targetLabel: String?,
        page: Int?,
        value: String? = nil,
        delta: Double? = nil
    ) async -> String {
        guard !invalidated, let host else {
            return #"{"ok":false,"error":"editor_invalidated"}"#
        }
        return await host.performPreviewUIAction(
            op: op,
            nx: nx,
            ny: ny,
            endX: endX,
            endY: endY,
            direction: direction,
            amount: amount,
            targetLabel: targetLabel,
            page: page,
            value: value,
            delta: delta
        )
    }

    /// 供 Skydive 场景 A 实时语音协同获取当前页与工坊状态摘要。
    public func readCurrentSlideSummary() async -> String? {
        guard !invalidated, let host else { return nil }
        return await host.readCurrentSlideSummary()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override var prefersStatusBarHidden: Bool { presentationMode == .fullScreen && fillsVerticalEdges }
    public override var prefersHomeIndicatorAutoHidden: Bool { presentationMode == .fullScreen && fillsVerticalEdges }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        overlay.backgroundColor = .systemBackground
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        let back = UIButton(type: .system)
        back.setTitle(link.source == nil ? "返回书架" : "返回笔记", for: .normal)
        back.addTarget(self, action: #selector(exitLoading), for: .touchUpInside)
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .body)
        status.textAlignment = .center
        status.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [spinner, status, back])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, constant: -60),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            back.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        link.onReady = { [weak self] in
            self?.timeout?.cancel()
            self?.spinner.stopAnimating()
            self?.overlay.isHidden = true
        }
        link.onFailure = { [weak self] message in self?.failed(message) }
        link.onReload = { [weak self] in
            self?.link.interrupted()
            self?.loading("正在恢复最近保存的课件草稿…")
        }
        loading("正在打开课件编辑器…")
        let editor = LabHost(frame: view.bounds, library: link.library, notebook: link)
        host = editor
        editor.presenter = self
        if let expanded = pendingSplitExpanded { editor.setSplitExpanded(expanded) }
        if let event = pendingCanvasEvent {
            editor.notifyCanvasChanged(revision: event.revision, pageIndex: event.pageIndex,
                                       isBoard: event.isBoard, strokeCount: event.strokeCount)
        }
        editor.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(editor, belowSubview: overlay)
        let safe = view.safeAreaLayoutGuide
        let fullVertical = presentationMode == .fullScreen && fillsVerticalEdges
        // A dismissed keyboard must report zero overlap, even above the home indicator.
        editor.keyboardLayoutGuide.usesBottomSafeArea = !fullVertical
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            editor.topAnchor.constraint(equalTo: fullVertical ? view.topAnchor : safe.topAnchor),
            editor.bottomAnchor.constraint(equalTo: fullVertical ? view.bottomAnchor : safe.bottomAnchor)
        ])
        syncChromeInsetsToHost()
        NotificationCenter.default.addObserver(self, selector: #selector(saveInBackground),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(unifiedModelChanged),
                                               name: AuthoringBridgeHub.unifiedModelConfigDidChange, object: nil)
    }

    public override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncChromeInsetsToHost()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncChromeInsetsToHost()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        syncChromeInsetsToHost()
    }

    private func syncChromeInsetsToHost() {
        guard !invalidated, isViewLoaded, let host else { return }
        let fullVertical = presentationMode == .fullScreen && fillsVerticalEdges
        // iPadOS 26/27 窗口化左上角红黄绿灯宽度约 68–84pt；物理圆角单独返回 <= 24pt，严禁误判。
        let trafficLightsThreshold: CGFloat = 36

        var detectedSystemLeading: CGFloat = 0
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let baseLeading = view.directionalEdgeInsets(for: .safeArea()).leading
            let horizLeading = view.directionalEdgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).leading
            let deltaLeading = max(0, horizLeading - baseLeading)
            if deltaLeading >= trafficLightsThreshold {
                detectedSystemLeading = ceil(deltaLeading)
            }
        }
        #endif

        let candidateLeading = max(externalChromeInsets.leading, detectedSystemLeading)
        let hasWindowedTrafficLights = candidateLeading >= trafficLightsThreshold
        let originInWindow = view.window != nil ? view.convert(host.frame.origin, to: nil) : host.frame.origin
        let nearTopEdge = originInWindow.y < 44
        let effectiveLeading = (nearTopEdge && hasWindowedTrafficLights)
            ? max(0, candidateLeading - max(0, originInWindow.x))
            : 0

        let effectiveTop: CGFloat
        if fullVertical {
            // 全屏隐藏状态栏态严格不给 WebView 额外堆顶部留白；仅当窗口化态存在红黄绿灯时传入水平前导避让宽。
            effectiveTop = 0
        } else {
            effectiveTop = hasWindowedTrafficLights ? max(0, externalChromeInsets.top - view.safeAreaInsets.top) : 0
        }

        if let last = lastSentChromeInsets,
           abs(last.top - effectiveTop) <= 0.25,
           abs(last.leading - effectiveLeading) <= 0.25 {
            return
        }
        lastSentChromeInsets = (effectiveTop, effectiveLeading)
        host.updateSafeAreaChrome(top: effectiveTop, leading: effectiveLeading)
    }

    @objc private func unifiedModelChanged() {
        guard !invalidated, !link.finished else { return }
        host?.notifyUnifiedModelConfigChanged()
    }

    private func loading(_ message: String) {
        overlay.isHidden = false
        status.text = message
        spinner.startAnimating()
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            self?.failed("加载时间较长，可以先返回，稍后再试。")
        }
    }

    private func failed(_ message: String) {
        timeout?.cancel()
        overlay.isHidden = false
        status.text = message
        spinner.stopAnimating()
    }

    @objc private func exitLoading() {
        do { try link.leave() } catch { status.text = error.localizedDescription }
    }

    @objc private func saveInBackground() {
        guard let host, !link.finished, overlay.isHidden else { return }
        Task { try? await host.flushBeforeLeaving(stop: false) }
    }

    public func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        timeout?.cancel()
        NotificationCenter.default.removeObserver(self)
        host?.shutDown()
        link.invalidate()
        host = nil
        lastSentChromeInsets = nil
    }
}
#endif
