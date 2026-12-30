import InkBridgeKit
import SwiftUI
import QuartzCore
import UIKit

extension Notification.Name {
    static let owlLunaExternalDisplayChanged = Notification.Name("owlLunaExternalDisplayChanged")
}

enum LaserEvent {
    /// Where the laser is on the presented page, as a fraction of its width and height.
    case began(CGPoint), moved(CGPoint)
    case ended, cleared
}

/// Where a page sits on the second screen so that the part showing on the iPad fills it.
enum PresentationStage {
    /// `viewport` is the part of the page to show, as fractions of the page. The result is the whole page's frame.
    static func pageFrame(pageSize: CGSize, viewport: CGRect, in bounds: CGSize) -> CGRect {
        guard pageSize.width > 0, pageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let shown = viewport.isEmpty || !viewport.isFiniteRect ? CGRect(x: 0, y: 0, width: 1, height: 1) : viewport
        let scale = min(bounds.width / (shown.width * pageSize.width), bounds.height / (shown.height * pageSize.height))
        let size = CGSize(width: pageSize.width * scale, height: pageSize.height * scale)
        return CGRect(x: bounds.width / 2 - shown.midX * size.width, y: bounds.height / 2 - shown.midY * size.height, width: size.width, height: size.height)
    }

    /// 取景框可以延伸到纸张外。裁成与纸张相交的部分会改变宽高比，导致黑边和激光偏移。
    static func paperViewport(guide: CGRect, page: CGRect) -> CGRect {
        guard !guide.isEmpty, !page.isEmpty, guide.isFiniteRect, page.isFiniteRect else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(x: (guide.minX - page.minX) / page.width, y: (guide.minY - page.minY) / page.height,
                      width: guide.width / page.width, height: guide.height / page.height)
    }

    /// 将整屏归一化坐标（相对于外接屏 `bounds`）仅换算一次为外接屏点坐标。
    static func screenPoint(forNormalizedProjectorPoint unit: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x: unit.x * bounds.width, y: unit.y * bounds.height)
    }

    /// How wide to render a page for a screen of `pixels`: twice what fits, for zooming in, within a sensible memory budget.
    static func renderWidth(pageSize: CGSize, pixels: CGSize) -> CGFloat {
        guard pageSize.width > 0, pageSize.height > 0 else { return 1 }
        let fit = min(pixels.width / pageSize.width, pixels.height / pageSize.height)
        let budget = (12_000_000 / (pageSize.width * pageSize.height)).squareRoot()
        return (pageSize.width * min(fit * 2, budget)).rounded()
    }
}

private extension CGRect {
    var isFiniteRect: Bool { minX.isFinite && minY.isFinite && width.isFinite && height.isFinite }
}

/// A screen the iPad is plugged into or sending to. OwlLuna only takes it over while a notebook or HTML courseware is
/// being presented: then it shows the pure canvas and the laser, aligned to the projector aspect ratio, with no toolbars.
@MainActor
protocol ExternalDisplayOwner: AnyObject {
    func didYieldExternalDisplay()
}

@MainActor
@Observable
final class ExternalDisplay {
    static let shared = ExternalDisplay()

    private static let alignmentModeKey = "inkbridge.externalDisplay.alignmentMode"

    private(set) var isConnected = false {
        didSet {
            if oldValue != isConnected { automaticStartSuspended = false }
        }
    }
    /// 系统级屏幕镜像 / AirPlay / 录屏采集状态（`UIScreen.isCaptured` 实时监测）。
    private(set) var isSystemScreenCaptured = false
    /// 是否处于任意屏幕共享或外接投屏激活态（外接显示器或系统屏幕镜像任一为 true）。
    var isScreenSharingActive: Bool {
        isConnected || isSystemScreenCaptured
    }
    /// 当前外接投屏/共享状态的可读显示名称（供设置页与工具栏展示）。
    var screenSharingDisplayName: String {
        if isConnected {
            return "外接显示器"
        }
        if isSystemScreenCaptured {
            return "仅系统镜像或录屏"
        }
        return "未连接外接显示器"
    }
    /// True while a presentation is on the second screen.
    private(set) var isShowing = false

    // MARK: Notability 投屏比例对齐可观察状态

    /// 外接投影仪/显示器的逻辑点尺寸（连接外接屏时实时反映物理屏幕尺寸）。
    private(set) var externalDisplaySize: CGSize?
    /// 外接投影仪/显示器的物理像素分辨率。
    private(set) var externalDisplayPixelSize: CGSize?
    /// 外接投影仪/显示器的宽高比（`width / height`）。
    private(set) var externalAspectRatio: CGFloat?

    /// 投屏对齐模式：默认 `.fitToProjectorAspect`（Notability 贴合投影仪比例，零黑边、零裁切）。
    var alignmentMode: ProjectionAlignmentMode {
        didSet {
            guard alignmentMode != oldValue else { return }
            UserDefaults.standard.set(alignmentMode.rawValue, forKey: Self.alignmentModeKey)
            stage?.alignmentMode = alignmentMode
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    /// 是否在 iPad 端画布上叠加显示等比投屏参考框。
    var showAlignmentGuideOnIPad: Bool = true

    /// 可选模拟外接屏尺寸（未插线时用于教室预演 16:9 / 16:10 / 4:3 对齐框；真实插线时自动优先使用真实外接屏尺寸）。
    var simulatedExternalSize: CGSize? {
        didSet {
            guard simulatedExternalSize != oldValue else { return }
            refreshDisplayMetrics()
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    /// 当前外接屏（或模拟屏）简洁比例徽标（如 `"16:9"` / `"16:10"` / `"4:3"`）。
    var externalAspectBadge: String? {
        guard let size = activeProjectorSize else { return nil }
        return AspectAlignedProjectionMath.formatAspectRatioBadge(width: size.width, height: size.height)
    }

    /// 单纯录屏没有可供应用绘制的目标尺寸，不能据此推断连接了 16:9 显示器。
    var activeProjectorSize: CGSize? {
        if let real = externalDisplaySize, real.width > 0, real.height > 0 {
            return real
        }
        if let sim = simulatedExternalSize, sim.width > 0, sim.height > 0 {
            return sim
        }
        return nil
    }

    @ObservationIgnored private var scenes: [UIWindowScene] = []
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var originalOverscan: UIScreen.OverscanCompensation?
    @ObservationIgnored private var stage: PresentationStageController?
    @ObservationIgnored private weak var presenter: AnyObject?
    @ObservationIgnored private var automaticStartSuspended = false
    @ObservationIgnored private var mirrorGeneration: UInt64 = 0
    @ObservationIgnored nonisolated(unsafe) private var screenObservers: [NSObjectProtocol] = []

    // 实时纯净镜像帧推送泵（事件驱动 + 节流定时刷新）
    @ObservationIgnored private var mirrorTask: Task<Void, Never>?
    @ObservationIgnored private var mirrorFrameProvider: (@MainActor () async -> (image: UIImage, pageSize: CGSize, viewport: CGRect)?)?
    @ObservationIgnored private var isMirrorFrameInFlight = false
    @ObservationIgnored private var mirrorFramePending = false

    // 纯净外屏讲题快照观测与防迟到帧代次控制
    @ObservationIgnored private var isObservingLessonHub = false
    @ObservationIgnored private var lessonProjectionEpoch: UInt64 = 0
    @ObservationIgnored private var lastProjectedLessonFrame: (lessonID: UUID, revision: Int, updatedAt: Date)?

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.alignmentModeKey)
            .flatMap(ProjectionAlignmentMode.init(rawValue:))
        self.alignmentMode = saved ?? .fitToProjectorAspect
        installScreenObservers()
        refreshExternalConnectionState(postNotificationIfChanged: false)
        startObservingLessonProjectionHub()
    }

    deinit {
        for token in screenObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// 主动扫描当前已连接的外接显示场景与系统屏幕镜像/采集状态（支持冷启动与前后台切换实时同步）。
    func refreshExternalConnectionState(postNotificationIfChanged: Bool = true) {
        let connected = UIApplication.shared.connectedScenes.compactMap { scene -> UIWindowScene? in
            guard scene.session.role == .windowExternalDisplayNonInteractive,
                  scene.activationState != .unattached else { return nil }
            return scene as? UIWindowScene
        }
        // 保持正在投屏的场景顺序，避免多显示器或重连时切到另一个交互窗口。
        scenes.removeAll { !connected.contains($0) }
        for scene in connected where !scenes.contains(scene) { scenes.append(scene) }
        reconcileDisplays(notify: postNotificationIfChanged)
    }

    private func installScreenObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIScene.willConnectNotification, UIScene.didDisconnectNotification,
            UIScene.didActivateNotification, UIApplication.didBecomeActiveNotification,
            UIScreen.capturedDidChangeNotification
        ]
        screenObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willConnect 与 didDisconnect 回调期间，connectedScenes 仍可能是旧集合。
                Task { @MainActor [weak self] in self?.refreshExternalConnectionState() }
            }
        }
    }

    private static func detectSystemScreenCaptured() -> Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            guard let scene = scene as? UIWindowScene, scene.session.role == .windowApplication else { return false }
            return scene.traitCollection.sceneCaptureState == .active || scene.screen.isCaptured
        }
    }

    func connect(_ scene: UIWindowScene, activate: (() -> Void)? = nil) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        if !scenes.contains(scene) { scenes.append(scene) }
        reconcileDisplays(notify: true, activate: activate)
    }

    func disconnect(_ scene: UIScene) {
        guard scenes.contains(where: { $0 === scene }) else { return }
        scenes.removeAll { $0 === scene }
        reconcileDisplays(notify: true)
    }

    func displayGeometryChanged(_ scene: UIWindowScene) {
        guard scenes.first === scene else { return }
        reconcileDisplays(notify: true)
    }

    private func reconcileDisplays(notify: Bool, activate: (() -> Void)? = nil) {
        let previousConnected = isConnected
        let previousCaptured = isSystemScreenCaptured
        let previousSize = externalDisplaySize
        let previousPixels = externalDisplayPixelSize
        let previousWindow = window
        isConnected = !scenes.isEmpty
        isSystemScreenCaptured = Self.detectSystemScreenCaptured()

        // iPadOS 可能在 didDisconnect 之前已把 windowScene 清空。仅保留挂在主场景的调试预览。
        if let window, scenes.first.map({ $0 !== window.windowScene })
            ?? (window.windowScene?.session.role != .windowApplication) {
            close(notify: false)
        }
        refreshDisplayMetrics()
        // iPadOS 27 的源控制器由系统选定。在 willConnect 内就接管外接窗口，
        // 无需等到 SwiftUI 收到 isConnected 或屏幕采集状态变化。
        activate?()
        if presenter != nil, window == nil, !scenes.isEmpty { open(notify: false) }
        if notify && (previousConnected != isConnected || previousCaptured != isSystemScreenCaptured
                      || previousSize != externalDisplaySize || previousPixels != externalDisplayPixelSize
                      || previousWindow !== window) {
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    /// The pixels the page is rendered for, or nil when there is no second screen to show it on.
    func pixelSize(for presenter: AnyObject) -> CGSize? {
        guard presenter === self.presenter, let stage, let scene = window?.windowScene else { return nil }
        let scale = scene.screen.scale
        return CGSize(width: stage.view.bounds.width * scale, height: stage.view.bounds.height * scale)
    }

    var canStartAutomatically: Bool { presenter == nil && !automaticStartSuspended }

    func ownsDisplay(_ candidate: AnyObject) -> Bool { presenter === candidate }

    func pauseAutomaticStart(for owner: AnyObject) {
        if presenter === owner { automaticStartSuspended = true }
    }

    func begin(for presenter: AnyObject) {
        automaticStartSuspended = false
        if self.presenter !== presenter {
            let previous = self.presenter
            stopLiveMirror(for: previous ?? presenter)
            self.presenter = presenter
            clearLessonProjectionOverlay()
            stage?.clearPresentation()
            (previous as? ExternalDisplayOwner)?.didYieldExternalDisplay()
        }
        open()
        syncLessonProjectionToStage()
    }

    func end(for presenter: AnyObject) {
        guard presenter === self.presenter else { return }
        stopLiveMirror(for: presenter)
        clearLessonProjectionOverlay()
        self.presenter = nil
        close()
    }

    // MARK: - 实时 AI 讲题纯净外屏投影（严格隔离教师输入框、聊天记录、私密取材预览与未揭晓答案）

    /// 换页、切场景、断开外屏或结束讲题时立即清空旧讲题层并递增代次丢弃一切迟到帧。
    func clearLessonProjectionOverlay() {
        lessonProjectionEpoch &+= 1
        lastProjectedLessonFrame = nil
        stage?.clearLessonPresentation(newEpoch: lessonProjectionEpoch)
    }

    private func startObservingLessonProjectionHub() {
        guard !isObservingLessonHub else { return }
        isObservingLessonHub = true
        observeNextLessonProjectionChange()
    }

    private func observeNextLessonProjectionChange() {
        withObservationTracking {
            let hub = LessonExternalProjectionHub.shared
            _ = hub.activeSnapshot
            _ = hub.activeWindowID
            _ = hub.showSubtitles
            _ = hub.authorizedBackdropPNGData
            _ = hub.authorizedBackdropRect
            _ = hub.questionTextImage
            _ = hub.updatedAt
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncLessonProjectionToStage()
                self.observeNextLessonProjectionChange()
            }
        }
    }

    func syncLessonProjectionToStage() {
        let hub = LessonExternalProjectionHub.shared
        guard isShowing, let stage else {
            lastProjectedLessonFrame = nil
            return
        }
        guard let snapshot = hub.activeSnapshot else {
            clearLessonProjectionOverlay()
            return
        }
        let updatedAt = hub.updatedAt
        if let last = lastProjectedLessonFrame,
           last.lessonID == snapshot.lessonID,
           updatedAt < last.updatedAt {
            // 丢弃迟到帧
            return
        }
        lastProjectedLessonFrame = (snapshot.lessonID, snapshot.sceneRevision, updatedAt)
        stage.showLessonPresentation(
            snapshot,
            showSubtitles: hub.showSubtitles,
            backdropPNGData: hub.authorizedBackdropPNGData,
            backdropRect: hub.authorizedBackdropRect,
            questionTextImage: hub.questionTextImage,
            epoch: lessonProjectionEpoch
        )
    }

    func show(_ image: UIImage, pageSize: CGSize, by presenter: AnyObject) {
        guard presenter === self.presenter else { return }
        stage?.alignmentMode = alignmentMode
        stage?.show(image, pageSize: pageSize)
    }

    func setViewport(_ viewport: CGRect, by presenter: AnyObject) {
        guard presenter === self.presenter else { return }
        stage?.viewport = viewport
    }

    func laser(_ event: LaserEvent, color: UIColor, by presenter: AnyObject) {
        guard presenter === self.presenter else { return }
        stage?.laser(event, color: color)
    }

    // MARK: - Notability 投屏比例对齐与纯净 HTML 画布推送通道

    /// 封装 `InkBridgeKit.AspectAlignedProjectionMath`，为 iPad 视口计算等比对齐框、双向映射矩阵与归一化视口。
    func projectionLayout(
        forIPadViewport ipadViewport: CGSize,
        contentSize: CGSize = .zero,
        zoomScale: CGFloat = 1.0,
        contentOffset: CGPoint = .zero
    ) -> ProjectionLayoutResult {
        let targetProjectorSize = activeProjectorSize ?? CGSize(width: 1920, height: 1080)
        return AspectAlignedProjectionMath.calculateLayout(
            projectorSize: targetProjectorSize,
            ipadViewportSize: ipadViewport,
            mode: alignmentMode,
            documentSize: contentSize,
            userZoomScale: zoomScale,
            userContentOffset: contentOffset
        )
    }

    /// 将纯净（无工具栏）的 HTML 课件 + 手写笔迹 + 胶带 + 固定 AI 卡片合成画面，按指定视口与当前比例对齐模式输出到外接屏。
    func presentHTMLSnapshot(
        _ image: UIImage,
        pageSize: CGSize,
        viewport: CGRect,
        by presenter: AnyObject
    ) {
        guard presenter === self.presenter else { return }
        stage?.showHTMLSnapshot(image, pageSize: pageSize, viewport: viewport, alignmentMode: alignmentMode)
    }

    /// 直接配合 `ProjectionLayoutResult` 输出按投影仪比例对齐的 HTML 课件合成帧。
    func presentHTMLFrame(
        _ image: UIImage,
        layout: ProjectionLayoutResult,
        by presenter: AnyObject
    ) {
        guard presenter === self.presenter else { return }
        // HTML 合成帧已在 iPad 端按实际投屏可视区（贴合对齐框或全页当前可视视口）精确裁切，
        // 直接以完整单位视口展示即可与激光笔单次整屏换算保持 1:1 严格重合。
        let frameViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        stage?.showHTMLSnapshot(
            image,
            pageSize: image.size,
            viewport: frameViewport,
            alignmentMode: layout.mode
        )
    }

    /// 通过 `AspectAlignedProjectionMath.mapLaserPointToProjector` 将 iPad 激光笔精确同步至外接投影屏（支持光点与拖尾双模式）。
    func laserFromIPad(
        _ event: LaserEvent,
        ipadPoint: CGPoint?,
        layout: ProjectionLayoutResult,
        settings: LaserSettings,
        by presenter: AnyObject
    ) {
        guard presenter === self.presenter else { return }
        if let ipadPoint {
            let projected = AspectAlignedProjectionMath.mapLaserPointToProjector(ipadPoint: ipadPoint, layout: layout)
            guard projected.isVisibleOnProjector else {
                stage?.laserProjected(.ended, normalizedProjectorPoint: nil, settings: settings)
                return
            }
            stage?.laserProjected(event, normalizedProjectorPoint: projected.normalizedPoint, settings: settings)
        } else {
            stage?.laserProjected(event, normalizedProjectorPoint: nil, settings: settings)
        }
    }

    /// 启动事件 + 定时驱动的纯净 HTML 镜像推送通道（退帧防重入，确保丝滑且不阻塞主线程）。
    func startLiveMirror(
        for presenter: AnyObject,
        interval: TimeInterval = 0.2,
        frameProvider: @escaping @MainActor () async -> (image: UIImage, pageSize: CGSize, viewport: CGRect)?
    ) {
        guard presenter === self.presenter else { return }
        stopLiveMirror(for: presenter)
        mirrorFrameProvider = frameProvider
        let clampedInterval = max(interval, 0.08)

        mirrorTask = Task { [weak self, weak presenter] in
            while !Task.isCancelled {
                guard let self, let presenter, presenter === self.presenter else { break }
                if self.isShowing {
                    await self.pumpSingleMirrorFrame(for: presenter)
                }
                try? await Task.sleep(for: .milliseconds(Int(clampedInterval * 1000)))
            }
        }
    }

    /// 当用户抬笔、翻页、滚动结束或揭开胶带时主动触发一次即时外接屏同步。
    func triggerMirrorFrameNow(for presenter: AnyObject) {
        guard presenter === self.presenter, isShowing else { return }
        Task { [weak self, weak presenter] in
            guard let self, let presenter else { return }
            await self.pumpSingleMirrorFrame(for: presenter)
        }
    }

    /// 停止实时纯净镜像推送通道。
    func stopLiveMirror(for presenter: AnyObject) {
        guard presenter === self.presenter || self.presenter == nil else { return }
        mirrorGeneration &+= 1
        mirrorTask?.cancel()
        mirrorTask = nil
        mirrorFrameProvider = nil
        isMirrorFrameInFlight = false
        mirrorFramePending = false
    }

    private func pumpSingleMirrorFrame(for presenter: AnyObject) async {
        guard presenter === self.presenter, isShowing, let provider = mirrorFrameProvider else { return }
        if isMirrorFrameInFlight {
            mirrorFramePending = true
            return
        }
        let generation = mirrorGeneration
        isMirrorFrameInFlight = true
        defer {
            if generation == mirrorGeneration {
                isMirrorFrameInFlight = false
                if mirrorFramePending {
                    mirrorFramePending = false
                    triggerMirrorFrameNow(for: presenter)
                }
            }
        }
        guard let frame = await provider(), generation == mirrorGeneration else { return }
        presentHTMLSnapshot(frame.image, pageSize: frame.pageSize, viewport: frame.viewport, by: presenter)
    }

    private func refreshDisplayMetrics() {
        guard let scene = scenes.first else {
            externalDisplaySize = nil
            externalDisplayPixelSize = nil
            externalAspectRatio = activeProjectorSize.map { $0.width / $0.height }
            return
        }
        let bounds = Self.displayBounds(of: scene)
        if let window, window.windowScene === scene, window.frame != bounds {
            window.frame = bounds
            window.layoutIfNeeded()
        }
        let scale = scene.screen.scale
        externalDisplaySize = bounds.size
        externalDisplayPixelSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        externalAspectRatio = bounds.height > 0 ? bounds.width / bounds.height : nil
    }

    private static func displayBounds(of scene: UIWindowScene) -> CGRect {
        let bounds: CGRect
        if #available(iOS 26.0, *) {
            bounds = scene.effectiveGeometry.coordinateSpace.bounds
        } else {
            bounds = scene.coordinateSpace.bounds
        }
        return bounds.isEmpty ? scene.screen.bounds : bounds
    }

    private func open(notify: Bool = true) {
        guard window == nil else { return }
        let stage = PresentationStageController()
        stage.alignmentMode = alignmentMode
        let window: UIWindow
        if let scene = scenes.first {
            // 只影响非交互外屏，不更改 iPad、台前调度窗口或调试预览的显示模式。
            originalOverscan = scene.screen.overscanCompensation
            scene.screen.overscanCompensation = .none
            window = UIWindow(windowScene: scene)
            window.frame = Self.displayBounds(of: scene)
            (scene.delegate as? ExternalDisplaySceneDelegate)?.window = window
        } else {
            #if DEBUG
            guard let inset = SecondScreenInset.window() else { return }
            window = inset
            #else
            return
            #endif
        }
        self.window = window
        self.stage = stage
        window.rootViewController = stage
        if scenes.first != nil {
            window.makeKeyAndVisible()
        } else {
            window.isHidden = false
        }
        window.layoutIfNeeded()
        isShowing = true
        refreshDisplayMetrics()
        syncLessonProjectionToStage()
        if notify { NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil) }
    }

    private func close(notify: Bool = true) {
        lessonProjectionEpoch &+= 1
        lastProjectedLessonFrame = nil
        stage?.clearLessonPresentation(newEpoch: lessonProjectionEpoch)
        window?.isHidden = true
        if let scene = window?.windowScene, scene.session.role == .windowExternalDisplayNonInteractive {
            (scene.delegate as? ExternalDisplaySceneDelegate)?.window = nil
            if let originalOverscan { scene.screen.overscanCompensation = originalOverscan }
        }
        originalOverscan = nil
        window = nil
        stage = nil
        guard isShowing else { return }
        isShowing = false
        if notify { NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil) }
    }
}

@MainActor
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    static func configuration() -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "External Display", sessionRole: .windowExternalDisplayNonInteractive)
        configuration.sceneClass = UIWindowScene.self
        configuration.delegateClass = ExternalDisplaySceneDelegate.self
        return configuration
    }

    private final class Source {
        let activate: @MainActor () -> Void
        init(activate: @escaping @MainActor () -> Void) { self.activate = activate }
    }

    // iOS 27 仅为已注册的控制器分发外屏。即便尚未连接也必须注册，让系统负责热插拔和界面切换。
    // 令牌随控制器保留。iOS 18–26 与 Catalyst 继续使用场景清单，兼容旧 SDK 构建。
    static func register(on controller: UIViewController, activate: @escaping @MainActor () -> Void) -> AnyObject? {
        #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.0, *) {
            let accessory = UISceneAccessory.externalNonInteractive(
                sceneConfiguration: configuration(), userInfo: Source(activate: activate)
            )
            let registration = controller.registerSceneAccessory(accessory)
            registration.isEnabled = true
            return registration
        }
        #endif
        return nil
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        var source: Source?
        #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.0, *) { source = connectionOptions.sceneAccessoryUserInfo as? Source }
        #endif
        ExternalDisplay.shared.connect(scene, activate: source?.activate)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let scene = scene as? UIWindowScene else { return }
        ExternalDisplay.shared.displayGeometryChanged(scene)
    }

    @available(iOS 26.0, *)
    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        ExternalDisplay.shared.displayGeometryChanged(windowScene)
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace,
                     interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation, traitCollection previousTraitCollection: UITraitCollection) {
        ExternalDisplay.shared.displayGeometryChanged(windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        ExternalDisplay.shared.disconnect(scene)
        window = nil
    }
}

/// What the audience sees: the pure page/HTML courseware on black, aspect-aligned, pure public lesson layer, and the laser.
final class PresentationStageController: UIViewController {
    private let pageView = UIImageView()
    private let lessonOverlay = LessonExternalStageOverlayView()
    private let trail = LaserTrailView()
    private let projectedLaser = LaserTrailView()
    private var pageSize = CGSize.zero
    private var isPaper = false
    private var activeLessonEpoch: UInt64 = 0
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    var alignmentMode: ProjectionAlignmentMode = .fitToProjectorAspect {
        didSet { if alignmentMode != oldValue { place() } }
    }

    var viewport = CGRect(x: 0, y: 0, width: 1, height: 1) {
        didSet { if viewport != oldValue { place() } }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.accessibilityIdentifier = "presentation.stage"
        pageView.contentMode = .scaleToFill
        pageView.accessibilityIdentifier = "presentation.stage.page"
        view.addSubview(pageView)

        lessonOverlay.frame = view.bounds
        lessonOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        lessonOverlay.isHidden = true
        view.addSubview(lessonOverlay)

        trail.frame = view.bounds
        trail.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(trail)

        projectedLaser.frame = view.bounds
        projectedLaser.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(projectedLaser)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A dot sized for a tablet at arm's length is lost on a projector.
        let scaleWeight = max(1, min(view.bounds.width, view.bounds.height) / 480)
        trail.weight = scaleWeight
        projectedLaser.weight = scaleWeight
        lessonOverlay.frame = view.bounds
        place()
    }

    func clearPresentation() {
        pageView.image = nil
        pageSize = .zero
        clearLessonPresentation(newEpoch: activeLessonEpoch &+ 1)
        trail.clear()
        projectedLaser.clear()
        viewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func showLessonPresentation(
        _ snapshot: LessonPresentationSnapshot,
        showSubtitles: Bool,
        backdropPNGData: Data?,
        backdropRect: LessonRect?,
        questionTextImage: UIImage? = nil,
        epoch: UInt64
    ) {
        guard epoch >= activeLessonEpoch else { return }
        loadViewIfNeeded()
        activeLessonEpoch = epoch
        let hasPublicContent = !snapshot.visibleObjects.isEmpty
            || questionTextImage != nil || (snapshot.photoLayout != nil && !snapshot.problemText.isEmpty)
            || snapshot.activeSyncVisuals.contains { $0.zone == .zoneVisual && $0.opacity > 0.01 }
            || !snapshot.activeHighlights.isEmpty
            || !snapshot.visibleVertexLabels.isEmpty
            || !snapshot.revealedLines.isEmpty
            || (showSubtitles && !(snapshot.publicSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
            || backdropPNGData != nil
        guard hasPublicContent else {
            lessonOverlay.clear()
            return
        }
        lessonOverlay.update(
            snapshot: snapshot,
            showSubtitles: showSubtitles,
            backdropPNGData: backdropPNGData,
            backdropRect: backdropRect,
            questionTextImage: questionTextImage
        )
    }

    func clearLessonPresentation(newEpoch: UInt64) {
        activeLessonEpoch = max(activeLessonEpoch, newEpoch)
        lessonOverlay.clear()
    }

    func show(_ image: UIImage, pageSize: CGSize) {
        loadViewIfNeeded()
        isPaper = true
        self.pageSize = pageSize
        pageView.image = image
        place()
    }

    func showHTMLSnapshot(
        _ image: UIImage,
        pageSize: CGSize,
        viewport: CGRect,
        alignmentMode: ProjectionAlignmentMode
    ) {
        loadViewIfNeeded()
        isPaper = false
        self.alignmentMode = alignmentMode
        self.pageSize = pageSize
        self.viewport = viewport
        pageView.image = image
        place()
    }

    private func place() {
        guard isViewLoaded else { return }
        view.backgroundColor = isPaper && alignmentMode == .fitToProjectorAspect ? .white : .black
        // 已裁好的课件帧按本次布局判断。分辨率切换后不可继续拉伸上一帧。
        if !isPaper, alignmentMode == .fitToProjectorAspect,
           viewport == CGRect(x: 0, y: 0, width: 1, height: 1), pageSize.height > 0,
           abs(pageSize.width * view.bounds.height / pageSize.height - view.bounds.width) <= 1 {
            pageView.frame = view.bounds
            return
        }
        pageView.frame = PresentationStage.pageFrame(pageSize: pageSize, viewport: viewport, in: view.bounds.size)
    }

    func laser(_ event: LaserEvent, color: UIColor) {
        loadViewIfNeeded()
        projectedLaser.clear()
        trail.color = color
        let frame = pageView.frame
        func point(_ unit: CGPoint) -> CGPoint {
            CGPoint(x: frame.minX + unit.x * frame.width, y: frame.minY + unit.y * frame.height)
        }
        switch event {
        case .began(let unit): trail.begin(at: point(unit))
        case .moved(let unit): trail.move(to: point(unit))
        case .ended: trail.end()
        case .cleared: trail.clear()
        }
    }

    func laserProjected(
        _ event: LaserEvent,
        normalizedProjectorPoint: CGPoint?,
        settings: LaserSettings
    ) {
        loadViewIfNeeded()
        trail.clear()
        projectedLaser.apply(settings: settings)

        // `normalizedProjectorPoint` 始终以整个外接屏 `view.bounds` 为参照（无论是 `.fitToProjectorAspect` 还是 `.fullPage`），
        // 因此此处仅做一次整屏归一化映射，绝不再套入 `pageView.frame` 二次缩放偏移！
        let stageBounds = view.bounds
        func resolveScreenPoint(_ unit: CGPoint) -> CGPoint {
            PresentationStage.screenPoint(forNormalizedProjectorPoint: unit, in: stageBounds.size)
        }

        switch event {
        case .began:
            guard let unit = normalizedProjectorPoint else {
                projectedLaser.end()
                return
            }
            projectedLaser.begin(at: resolveScreenPoint(unit))
        case .moved:
            guard let unit = normalizedProjectorPoint else {
                projectedLaser.end()
                return
            }
            projectedLaser.move(to: resolveScreenPoint(unit))
        case .ended:
            projectedLaser.end()
        case .cleared:
            projectedLaser.clear()
        }
    }
}

// MARK: - 纯净学生屏讲题快照渲染层（严禁显示教师输入框、聊天记录、私密预览与未揭晓步骤）

private final class LessonExternalStageOverlayView: UIView {
    private var snapshot: LessonPresentationSnapshot?
    private var showSubtitles: Bool = true
    private var backdropImage: UIImage?
    private var backdropDataHash: Int = 0
    private var diagram: (UIView & UIContentView)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        accessibilityIdentifier = "presentation.stage.lessonOverlay"
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(
        snapshot: LessonPresentationSnapshot,
        showSubtitles: Bool,
        backdropPNGData: Data?,
        backdropRect: LessonRect?,
        questionTextImage: UIImage?
    ) {
        self.snapshot = snapshot
        self.showSubtitles = showSubtitles
        if let data = backdropPNGData {
            let h = data.hashValue
            if h != backdropDataHash {
                backdropDataHash = h
                backdropImage = UIImage(data: data)
            }
        } else {
            backdropDataHash = 0
            backdropImage = nil
        }
        // 复用答疑台的等比取景与图层，避免外屏只显示底图、漏掉同步圈点和辅助线。
        let config = UIHostingConfiguration {
            if snapshot.photoLayout != nil {
                LessonProjectedPhotoBoard(
                    snapshot: snapshot, backdrop: backdropImage, imageRect: backdropRect,
                    questionTextImage: questionTextImage
                )
            } else {
                LessonProjectedDiagram(snapshot: snapshot, backdrop: backdropImage, imageRect: backdropRect)
            }
        }.margins(.all, 0)
        if let diagram {
            diagram.configuration = config
        } else {
            let hosted = config.makeContentView()
            hosted.isUserInteractionEnabled = false
            hosted.backgroundColor = .clear
            addSubview(hosted)
            diagram = hosted
        }
        isHidden = false
        setNeedsLayout()
        setNeedsDisplay()
    }

    func clear() {
        snapshot = nil
        backdropImage = nil
        backdropDataHash = 0
        diagram?.removeFromSuperview()
        diagram = nil
        isHidden = true
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let snapshot { diagram?.frame = regions(for: snapshot).left }
    }

    private func regions(for snapshot: LessonPresentationSnapshot) -> (stage: CGRect, left: CGRect, right: CGRect?) {
        // 拍题时由共用的 SwiftUI 双栏同时展示原题、图示和板书。
        let hasLines = snapshot.photoLayout == nil && !snapshot.revealedLines.isEmpty
        let stagePad: CGFloat = min(bounds.width, bounds.height) * 0.03
        let stageRect = bounds.insetBy(dx: stagePad, dy: stagePad)

        let subtitleReserve: CGFloat = (showSubtitles && !(snapshot.publicSubtitle?.isEmpty ?? true)) ? 68 : 16
        let contentArea = CGRect(
            x: stageRect.minX + 24,
            y: stageRect.minY + 20,
            width: max(80, stageRect.width - 48),
            height: max(80, stageRect.height - 20 - subtitleReserve)
        )

        let leftArea: CGRect
        let rightArea: CGRect?
        if hasLines && contentArea.width >= 640 {
            let leftW = contentArea.width * 0.52
            leftArea = CGRect(x: contentArea.minX, y: contentArea.minY, width: leftW - 14, height: contentArea.height)
            rightArea = CGRect(x: contentArea.minX + leftW + 14, y: contentArea.minY, width: contentArea.width - leftW - 14, height: contentArea.height)
        } else if hasLines {
            let topH = contentArea.height * 0.56
            leftArea = CGRect(x: contentArea.minX, y: contentArea.minY, width: contentArea.width, height: topH - 10)
            rightArea = CGRect(x: contentArea.minX, y: contentArea.minY + topH + 10, width: contentArea.width, height: contentArea.height - topH - 10)
        } else {
            leftArea = contentArea
            rightArea = nil
        }

        return (stageRect, leftArea, rightArea)
    }

    override func draw(_ rect: CGRect) {
        guard let snapshot, let cg = UIGraphicsGetCurrentContext(), bounds.width > 40, bounds.height > 40 else {
            return
        }
        let (stageRect, leftArea, rightArea) = regions(for: snapshot)
        // 若有板书或独立底图，铺设半透明纯净白板底纸确保对比度清晰（不带任何教师工具或聊天记录）
        let cardPath = UIBezierPath(roundedRect: stageRect, cornerRadius: 18)
        UIColor(red: 0.996, green: 0.992, blue: 0.980, alpha: 0.96).setFill()
        cardPath.fill()

        // 6. 右栏已公开揭示板书行（仅显示 visibleText，绝不泄漏未来步骤）
        if let rightArea {
            cg.setStrokeColor(UIColor(red: 0.85, green: 0.88, blue: 0.93, alpha: 1.0).cgColor)
            cg.setLineWidth(1.2)
            if rightArea.minX > leftArea.maxX {
                cg.beginPath()
                cg.move(to: CGPoint(x: rightArea.minX - 14, y: rightArea.minY + 8))
                cg.addLine(to: CGPoint(x: rightArea.minX - 14, y: rightArea.maxY - 8))
                cg.strokePath()
            }

            var cursorY = rightArea.minY + 6
            if let title = snapshot.title, !title.isEmpty {
                let titleFont = UIFont.systemFont(ofSize: min(28, max(18, rightArea.width * 0.055)), weight: .semibold)
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: titleFont,
                    .foregroundColor: UIColor(red: 0.11, green: 0.16, blue: 0.25, alpha: 1.0)
                ]
                (title as NSString).draw(
                    in: CGRect(x: rightArea.minX, y: cursorY, width: rightArea.width, height: titleFont.lineHeight + 8),
                    withAttributes: titleAttrs
                )
                cursorY += titleFont.lineHeight + 18
            }

            let lineFont = UIFont.systemFont(ofSize: min(24, max(16, rightArea.width * 0.048)), weight: .medium)
            let lineStep = max(lineFont.lineHeight + 24, min(68, (rightArea.maxY - cursorY) / 6.0))
            for (idx, line) in snapshot.revealedLines.prefix(6).enumerated() where !line.visibleText.isEmpty {
                let badgeRect = CGRect(x: rightArea.minX, y: cursorY + 3, width: 24, height: 24)
                cg.setFillColor(UIColor(red: 0.91, green: 0.94, blue: 0.99, alpha: 1.0).cgColor)
                cg.fillEllipse(in: badgeRect)
                let numAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor(red: 0.19, green: 0.37, blue: 0.91, alpha: 1.0)
                ]
                let num = "\(idx + 1)" as NSString
                let numSz = num.size(withAttributes: numAttrs)
                num.draw(at: CGPoint(x: badgeRect.midX - numSz.width * 0.5, y: badgeRect.midY - numSz.height * 0.5), withAttributes: numAttrs)

                let attributed = NSMutableAttributedString(
                    string: line.visibleText,
                    attributes: [
                        .font: lineFont,
                        .foregroundColor: UIColor(red: 0.11, green: 0.16, blue: 0.25, alpha: 1.0)
                    ]
                )
                let visibleUTF16Len = (line.visibleText as NSString).length
                for range in line.highlightRanges {
                    let start = max(0, min(range.range.start, visibleUTF16Len))
                    let end = max(start, min(range.range.end, visibleUTF16Len))
                    if end > start {
                        let col = LessonSavePayloadBuilder.uiColor(hex: range.colorHex)
                        attributed.addAttributes([
                            .foregroundColor: col,
                            .backgroundColor: col.withAlphaComponent(0.14)
                        ], range: NSRange(location: start, length: end - start))
                    }
                }
                attributed.draw(in: CGRect(x: rightArea.minX + 34, y: cursorY, width: max(60, rightArea.width - 34), height: lineStep - 6))
                cursorY += lineStep
            }
        }

        // 7. 公开字幕（受 showSubtitles 严格控制）
        if showSubtitles, let subtitle = snapshot.publicSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
            let subFont = UIFont.systemFont(ofSize: min(22, max(15, stageRect.width * 0.022)), weight: .medium)
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: subFont,
                .foregroundColor: UIColor.white
            ]
            let maxSubW = stageRect.width * 0.78
            let textBounds = (subtitle as NSString).boundingRect(
                with: CGSize(width: maxSubW - 32, height: 52),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: subAttrs,
                context: nil
            )
            let pillW = min(maxSubW, ceil(textBounds.width) + 34)
            let pillH = min(54, ceil(textBounds.height) + 18)
            let pillRect = CGRect(
                x: stageRect.midX - pillW * 0.5,
                y: stageRect.maxY - pillH - 12,
                width: pillW,
                height: pillH
            )
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5)
            UIColor(white: 0.08, alpha: 0.84).setFill()
            pillPath.fill()
            (subtitle as NSString).draw(
                in: pillRect.insetBy(dx: 17, dy: 9),
                withAttributes: subAttrs
            )
        }
    }
}
