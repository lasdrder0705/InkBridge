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

/// A screen the iPad is plugged into or sending to. When connected without an active note presenter (e.g. while browsing
/// the Library/Home shelf), OwlLuna keeps the external window active with a restrained InkBridge standby wallpaper so
/// iPadOS never falls back to mirroring private library contents. When a notebook or HTML courseware presents, it
/// seamlessly switches to the pure canvas and laser with no toolbars.
@MainActor
protocol ExternalDisplayOwner: AnyObject {
    func didYieldExternalDisplay()
}

/// 一页在多页连续滚动画布中的外屏渲染瓦片描述（供 `PageStack` 120Hz 实时跟滑同步）。
struct ExternalStackPageTile: Equatable {
    let id: UUID
    /// 页面在文档栈纸张坐标系中的矩形（与 `viewportInStack` 同坐标系）。
    let stackFrame: CGRect
    /// 位图尚未完成光栅化时的底纸兜底色，保证极速甩滑也实时跟手、零白屏断层。
    let backgroundColor: UIColor
    /// 已光栅化的高清页面位图（背景 + 笔迹 + 便签 + 胶带）。
    let image: UIImage?
}

struct HTMLMirrorFrame {
    let image: UIImage
    let pageSize: CGSize
    let viewport: CGRect
    let inkRevision: UInt64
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
    /// True while an active notebook or courseware presentation is on the second screen.
    private(set) var isShowing = false
    /// True while a connected external screen is actively held with the privacy standby wallpaper (Home/Library shelf).
    private(set) var isShowingStandbyWallpaper = false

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

    // 单元测试隔离钩子：允许在无物理外接屏的单元测试环境中模拟真实外屏窗口生命周期与待机壁纸状态机
    @ObservationIgnored private var testExternalDisplayHook: (size: CGSize, scale: CGFloat, makeWindow: @MainActor () -> UIWindow?)?
    private var hasExternalSceneOrTestDisplay: Bool { !scenes.isEmpty || testExternalDisplayHook != nil }

    // 实时纯净镜像帧推送泵（事件驱动 + 按需低频巡检）
    @ObservationIgnored private var mirrorTask: Task<Void, Never>?
    @ObservationIgnored private var mirrorFrameProvider: (@MainActor () async -> HTMLMirrorFrame?)?
    @ObservationIgnored private var mirrorShouldPoll: (@MainActor () -> Bool)?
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
            guard scene.session.role == .windowExternalDisplayNonInteractive else { return nil }
            return scene as? UIWindowScene
        }
        // 不再因瞬时 `.unattached` 踢出刚刚通过 `willConnectTo` 接入的新外屏场景，
        // 同时按活跃优先级选择最前场景，避免多场景交接期间旧后台场景滞留 `scenes.first` 导致新外屏黑屏。
        scenes.removeAll { !connected.contains($0) }
        for scene in connected where !scenes.contains(scene) { scenes.append(scene) }
        prioritizeExternalScenes()
        reconcileDisplays(notify: postNotificationIfChanged)
    }

    private func scenePriority(_ scene: UIWindowScene) -> Int {
        switch scene.activationState {
        case .foregroundActive: return 3
        case .foregroundInactive: return 2
        case .unattached: return 1
        case .background: return 0
        @unknown default: return 0
        }
    }

    private func prioritizeExternalScenes() {
        guard scenes.count > 1 else { return }
        let currentScene = window?.windowScene
        scenes.sort { lhs, rhs in
            let lp = scenePriority(lhs)
            let rp = scenePriority(rhs)
            if lp != rp { return lp > rp }
            if lhs === currentScene { return true }
            if rhs === currentScene { return false }
            return false
        }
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
        prioritizeExternalScenes()
        reconcileDisplays(notify: true, activate: activate)
    }

    func activateConnectedScene(_ scene: UIWindowScene) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        if !scenes.contains(scene) { scenes.append(scene) }
        prioritizeExternalScenes()
        reconcileDisplays(notify: true)
    }

    func disconnect(_ scene: UIScene) {
        guard scenes.contains(where: { $0 === scene }) else { return }
        scenes.removeAll { $0 === scene }
        prioritizeExternalScenes()
        reconcileDisplays(notify: true)
    }

    func displayGeometryChanged(_ scene: UIWindowScene) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        if !scenes.contains(scene) { scenes.append(scene) }
        prioritizeExternalScenes()
        guard scenes.first === scene else { return }
        reconcileDisplays(notify: true)
    }

    /// 供书架/主界面场景在冷启动或回到前台时确保外接屏已被隐私待机壁纸接管，杜绝 iPadOS 镜像主界面或黑屏。
    func ensureStandbyDisplayIfConnected() {
        refreshExternalConnectionState(postNotificationIfChanged: false)
        if hasExternalSceneOrTestDisplay && presenter == nil {
            automaticStartSuspended = false
            enterStandbyWallpaper(notify: true)
        }
    }

    private func reconcileDisplays(notify: Bool, activate: (() -> Void)? = nil) {
        let previousConnected = isConnected
        let previousCaptured = isSystemScreenCaptured
        let previousSize = externalDisplaySize
        let previousPixels = externalDisplayPixelSize
        let previousWindow = window
        let previousStandby = isShowingStandbyWallpaper
        isConnected = hasExternalSceneOrTestDisplay
        isSystemScreenCaptured = Self.detectSystemScreenCaptured()

        // iPadOS 可能在 didDisconnect 之前已把 windowScene 清空。仅保留挂在主场景的调试预览或测试模拟外屏窗口。
        if let window, testExternalDisplayHook == nil,
           scenes.first.map({ $0 !== window.windowScene })
            ?? (window.windowScene?.session.role != .windowApplication) {
            close(notify: false)
        }
        refreshDisplayMetrics()
        // iPadOS 27 的源控制器由系统选定。在 willConnect 内就接管外接窗口，
        // 无需等到 SwiftUI 收到 isConnected 或屏幕采集状态变化。
        activate?()
        if presenter != nil, hasExternalSceneOrTestDisplay {
            open(standby: false, notify: false)
        } else if presenter == nil, hasExternalSceneOrTestDisplay {
            // 外接显示器已连接但尚未打开笔记（处于主页/书架挑笔记态）：
            // 必须立即保持外屏窗口活跃并呈现精美隐私待机壁纸，绝不留空或隐藏窗口触发 iPadOS 镜像书架！
            enterStandbyWallpaper(notify: false)
        } else if !hasExternalSceneOrTestDisplay, window != nil, presenter == nil {
            close(notify: false)
        }
        if notify && (previousConnected != isConnected || previousCaptured != isSystemScreenCaptured
                      || previousSize != externalDisplaySize || previousPixels != externalDisplayPixelSize
                      || previousWindow !== window || previousStandby != isShowingStandbyWallpaper) {
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    /// The pixels the page is rendered for, or nil when there is no second screen to show it on.
    func pixelSize(for presenter: AnyObject) -> CGSize? {
        guard presenter === self.presenter, let stage else { return nil }
        if let scene = window?.windowScene, testExternalDisplayHook == nil {
            let scale = scene.screen.scale
            return CGSize(width: stage.view.bounds.width * scale, height: stage.view.bounds.height * scale)
        }
        if let hook = testExternalDisplayHook {
            let bounds = stage.view.bounds.size
            let size = (bounds.width > 0 && bounds.height > 0) ? bounds : hook.size
            return CGSize(width: size.width * hook.scale, height: size.height * hook.scale)
        }
        return nil
    }

    var canStartAutomatically: Bool { presenter == nil && !automaticStartSuspended }

    func ownsDisplay(_ candidate: AnyObject) -> Bool { presenter === candidate }

    func inkOverlay(for owner: AnyObject) -> ProjectedInkView? {
        guard owner === presenter, isShowing, let stage, !stage.isShowingStandbyWallpaper else { return nil }
        return stage.projectedInk
    }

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
        open(standby: false)
        syncLessonProjectionToStage()
    }

    func end(for presenter: AnyObject, resetAutoStartSuspension: Bool = false) {
        guard presenter === self.presenter else {
            if resetAutoStartSuspension && self.presenter == nil {
                automaticStartSuspended = false
            }
            return
        }
        stopLiveMirror(for: presenter)
        clearLessonProjectionOverlay()
        self.presenter = nil
        if resetAutoStartSuspension {
            automaticStartSuspended = false
        }
        // 关键防泄漏：外接显示器仍连接时，退出笔记回到书架绝不可隐藏/销毁外屏 UIWindow（否则 iPadOS 会立刻回退镜像 iPad 书架）！
        // 原位切换为静谧待机壁纸，保持外屏窗口持续活跃。
        if hasExternalSceneOrTestDisplay {
            enterStandbyWallpaper(notify: true)
        } else {
            close()
        }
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

    /// 多页纸张/PDF 连续滚动画布实时同步：同步展示视口内全部可见页瓦片并 120Hz 紧贴滚动/缩放视口。
    func showStack(
        tiles: [ExternalStackPageTile],
        viewportInStack: CGRect,
        canvasBackground: UIColor,
        by presenter: AnyObject
    ) {
        guard presenter === self.presenter else { return }
        stage?.alignmentMode = alignmentMode
        stage?.showStack(tiles: tiles, viewportInStack: viewportInStack, canvasBackground: canvasBackground)
    }

    /// 零分配极速路径：仅更新多页纸张/PDF 在外屏的当前滚动/缩放视口矩形（`scrollViewDidScroll` / `scrollViewDidZoom` 逐帧同步）。
    func updateStackViewport(_ viewportInStack: CGRect, by presenter: AnyObject) {
        guard presenter === self.presenter else { return }
        stage?.alignmentMode = alignmentMode
        stage?.updateStackViewport(viewportInStack)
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

    /// 启动事件驱动 + 按需低频巡检的纯净 HTML 镜像推送通道（退帧防重入，书写期零打断）。
    func startLiveMirror(
        for presenter: AnyObject,
        interval: TimeInterval = 0.5,
        shouldPoll: (@MainActor () -> Bool)? = nil,
        frameProvider: @escaping @MainActor () async -> HTMLMirrorFrame?
    ) {
        guard presenter === self.presenter else { return }
        stopLiveMirror(for: presenter)
        mirrorFrameProvider = frameProvider
        mirrorShouldPoll = shouldPoll
        let clampedInterval = max(interval, 0.016)

        mirrorTask = Task { [weak self, weak presenter] in
            while !Task.isCancelled {
                guard let self, let presenter, presenter === self.presenter else { break }
                if self.isShowing, (self.mirrorShouldPoll?() ?? true) {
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
        mirrorShouldPoll = nil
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
        inkOverlay(for: presenter)?.didPresent(pageID: nil, through: frame.inkRevision)
    }

    private func refreshDisplayMetrics() {
        if let scene = scenes.first {
            let bounds = Self.displayBounds(of: scene)
            if let window, window.windowScene === scene, window.frame != bounds {
                window.frame = bounds
                window.layoutIfNeeded()
            }
            let scale = scene.screen.scale
            externalDisplaySize = bounds.size
            externalDisplayPixelSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            externalAspectRatio = bounds.height > 0 ? bounds.width / bounds.height : nil
            return
        }
        if let hook = testExternalDisplayHook {
            let bounds = CGRect(origin: .zero, size: hook.size)
            if let window, window.frame != bounds {
                window.frame = bounds
                window.layoutIfNeeded()
            }
            externalDisplaySize = hook.size
            externalDisplayPixelSize = CGSize(width: hook.size.width * hook.scale, height: hook.size.height * hook.scale)
            externalAspectRatio = hook.size.height > 0 ? hook.size.width / hook.size.height : nil
            return
        }
        externalDisplaySize = nil
        externalDisplayPixelSize = nil
        externalAspectRatio = activeProjectorSize.map { $0.width / $0.height }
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

    private func ensureExternalWindow(forStandby standby: Bool) -> Bool {
        if let existingWindow = window, let existingStage = stage {
            existingStage.alignmentMode = alignmentMode
            if existingWindow.isHidden {
                existingWindow.isHidden = false
            }
            existingWindow.layoutIfNeeded()
            return true
        }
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
        } else if let hook = testExternalDisplayHook, let testWindow = hook.makeWindow() {
            window = testWindow
            window.frame = CGRect(origin: .zero, size: hook.size)
        } else {
            guard !standby else { return false }
            #if DEBUG
            guard let inset = SecondScreenInset.window() else { return false }
            window = inset
            #else
            return false
            #endif
        }
        self.window = window
        self.stage = stage
        window.backgroundColor = .black
        window.rootViewController = stage
        // 非交互外屏窗口仅置为可见，绝不调用 makeKeyAndVisible() 抢占 iPad 主交互窗口焦点。
        window.isHidden = false
        window.layoutIfNeeded()
        return true
    }

    private func enterStandbyWallpaper(notify: Bool) {
        guard ensureExternalWindow(forStandby: true) else { return }
        lessonProjectionEpoch &+= 1
        lastProjectedLessonFrame = nil
        stage?.showStandbyWallpaper()
        window?.layoutIfNeeded()
        let changed = isShowing || !isShowingStandbyWallpaper
        isShowing = false
        isShowingStandbyWallpaper = true
        refreshDisplayMetrics()
        if notify && changed {
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    private func open(standby: Bool = false, notify: Bool = true) {
        if standby {
            enterStandbyWallpaper(notify: notify)
            return
        }
        guard ensureExternalWindow(forStandby: false) else { return }
        stage?.beginPresentation()
        let changed = !isShowing || isShowingStandbyWallpaper
        isShowing = true
        isShowingStandbyWallpaper = false
        refreshDisplayMetrics()
        syncLessonProjectionToStage()
        if notify && changed {
            NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
        }
    }

    private func close(notify: Bool = true) {
        lessonProjectionEpoch &+= 1
        lastProjectedLessonFrame = nil
        stage?.clearLessonPresentation(newEpoch: lessonProjectionEpoch)
        stage?.clearPresentation()
        window?.isHidden = true
        if let scene = window?.windowScene, scene.session.role == .windowExternalDisplayNonInteractive {
            (scene.delegate as? ExternalDisplaySceneDelegate)?.window = nil
            if let originalOverscan { scene.screen.overscanCompensation = originalOverscan }
        }
        originalOverscan = nil
        window = nil
        stage = nil
        let changed = isShowing || isShowingStandbyWallpaper
        isShowing = false
        isShowingStandbyWallpaper = false
        guard changed else { return }
        if notify { NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil) }
    }

    // MARK: - 单元测试可观测入口（仅包内 @testable 可见，不影响运行态行为）

    var activeStageForTesting: PresentationStageController? { stage }
    var activeWindowForTesting: UIWindow? { window }

    func installTestExternalDisplay(
        size: CGSize = CGSize(width: 1920, height: 1080),
        scale: CGFloat = 1.0,
        makeWindow: @escaping @MainActor () -> UIWindow?
    ) {
        testExternalDisplayHook = (size: size, scale: scale, makeWindow: makeWindow)
        reconcileDisplays(notify: true)
    }

    func uninstallTestExternalDisplay() {
        if let current = presenter {
            stopLiveMirror(for: current)
        }
        presenter = nil
        automaticStartSuspended = false
        testExternalDisplayHook = nil
        close(notify: false)
        reconcileDisplays(notify: true)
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
        ExternalDisplay.shared.activateConnectedScene(scene)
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

/// What the audience sees: either the serene InkBridge standby wallpaper (when on Home/Library shelf)
/// or the pure page/multi-page stack/HTML courseware, pure public lesson layer, and the laser.
final class PresentationStageController: UIViewController {
    private let pageView = UIImageView()
    let projectedInk = ProjectedInkView(frame: .zero)
    private var stackContainerView: UIView?
    private var stackPageViews: [UUID: UIImageView] = [:]
    private var stackTiles: [ExternalStackPageTile] = []
    private var stackCanvasBackground: UIColor = .white
    private(set) var stackViewport: CGRect = .zero
    private let lessonOverlay = LessonExternalStageOverlayView()
    private let standbyWallpaperView = ExternalDisplayStandbyWallpaperView()
    private let trail = LaserTrailView()
    private let projectedLaser = LaserTrailView()
    private var pageSize = CGSize.zero
    private var isPaper = false
    private var isBatchUpdatingStage = false
    private(set) var isShowingStandbyWallpaper = false
    private var activeLessonEpoch: UInt64 = 0
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    var alignmentMode: ProjectionAlignmentMode = .fitToProjectorAspect {
        didSet { if alignmentMode != oldValue && !isBatchUpdatingStage { place() } }
    }

    var viewport = CGRect(x: 0, y: 0, width: 1, height: 1) {
        didSet { if viewport != oldValue && !isBatchUpdatingStage { place() } }
    }

    /// 供测试验证实时渲染瓦片的当前外屏坐标框。
    var stackTileFramesForTesting: [UUID: CGRect] {
        var result: [UUID: CGRect] = [:]
        guard let container = stackContainerView else { return result }
        for (id, tileView) in stackPageViews {
            result[id] = container.convert(tileView.frame, to: view)
        }
        return result
    }

    /// 供测试验证单页/HTML 投影帧的当前外屏坐标框。
    var pageFrameForTesting: CGRect { pageView.frame }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.accessibilityIdentifier = "presentation.stage"
        pageView.contentMode = .scaleToFill
        pageView.accessibilityIdentifier = "presentation.stage.page"
        view.addSubview(pageView)

        projectedInk.frame = view.bounds
        view.addSubview(projectedInk)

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
        if lessonOverlay.superview != nil {
            lessonOverlay.frame = view.bounds
        }
        if standbyWallpaperView.superview != nil {
            standbyWallpaperView.frame = view.bounds
        }
        place()
    }

    func showStandbyWallpaper() {
        loadViewIfNeeded()
        clearPresentation()
        isShowingStandbyWallpaper = true
        pageView.isHidden = true
        standbyWallpaperView.frame = view.bounds
        standbyWallpaperView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if standbyWallpaperView.superview !== view {
            view.addSubview(standbyWallpaperView)
        } else {
            view.bringSubviewToFront(standbyWallpaperView)
        }
        standbyWallpaperView.isHidden = false
        standbyWallpaperView.setNeedsDisplay()
    }

    func beginPresentation() {
        loadViewIfNeeded()
        guard isShowingStandbyWallpaper || standbyWallpaperView.superview != nil else { return }
        isShowingStandbyWallpaper = false
        standbyWallpaperView.isHidden = true
        standbyWallpaperView.removeFromSuperview()
        pageView.isHidden = (stackContainerView != nil)
        place()
    }

    func clearPresentation() {
        projectedInk.reset()
        pageView.image = nil
        pageSize = .zero
        clearStackTiles()
        clearLessonPresentation(newEpoch: activeLessonEpoch &+ 1)
        trail.clear()
        projectedLaser.clear()
        viewport = CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    private func clearStackTiles() {
        for tileView in stackPageViews.values {
            tileView.removeFromSuperview()
        }
        stackPageViews.removeAll()
        stackTiles.removeAll()
        stackViewport = .zero
        stackContainerView?.removeFromSuperview()
        stackContainerView = nil
        pageView.isHidden = isShowingStandbyWallpaper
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
        beginPresentation()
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
            lessonOverlay.removeFromSuperview()
            return
        }
        lessonOverlay.frame = view.bounds
        lessonOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if lessonOverlay.superview !== view {
            view.insertSubview(lessonOverlay, belowSubview: trail)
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
        lessonOverlay.removeFromSuperview()
    }

    func show(_ image: UIImage, pageSize: CGSize) {
        loadViewIfNeeded()
        beginPresentation()
        clearStackTiles()
        isPaper = true
        self.pageSize = pageSize
        pageView.isHidden = false
        pageView.image = image
        place()
    }

    func showStack(tiles: [ExternalStackPageTile], viewportInStack: CGRect, canvasBackground: UIColor) {
        loadViewIfNeeded()
        beginPresentation()
        isPaper = true
        pageView.image = nil
        pageView.isHidden = true
        stackCanvasBackground = canvasBackground

        let container: UIView
        if let existing = stackContainerView {
            container = existing
        } else {
            let made = UIView(frame: view.bounds)
            made.clipsToBounds = true
            made.accessibilityIdentifier = "presentation.stage.stack"
            view.insertSubview(made, belowSubview: projectedInk)
            stackContainerView = made
            container = made
        }
        container.backgroundColor = canvasBackground

        let keepIDs = Set(tiles.map(\.id))
        for (id, tileView) in stackPageViews where !keepIDs.contains(id) {
            tileView.removeFromSuperview()
            stackPageViews.removeValue(forKey: id)
        }

        for tile in tiles {
            let tileView: UIImageView
            if let existing = stackPageViews[tile.id] {
                tileView = existing
            } else {
                let made = UIImageView()
                made.contentMode = .scaleAspectFit
                made.clipsToBounds = true
                container.addSubview(made)
                stackPageViews[tile.id] = made
                tileView = made
            }
            tileView.backgroundColor = tile.backgroundColor
            if tileView.image !== tile.image {
                tileView.image = tile.image
            }
        }
        stackTiles = tiles
        stackViewport = viewportInStack
        place()
    }

    func updateStackViewport(_ viewportInStack: CGRect) {
        guard stackContainerView != nil else { return }
        stackViewport = viewportInStack
        place()
    }

    func showHTMLSnapshot(
        _ image: UIImage,
        pageSize: CGSize,
        viewport: CGRect,
        alignmentMode: ProjectionAlignmentMode
    ) {
        loadViewIfNeeded()
        beginPresentation()
        clearStackTiles()
        isBatchUpdatingStage = true
        isPaper = false
        self.alignmentMode = alignmentMode
        self.pageSize = pageSize
        self.viewport = viewport
        pageView.isHidden = false
        pageView.image = image
        isBatchUpdatingStage = false
        place()
    }

    private func place() {
        guard isViewLoaded else { return }
        if isShowingStandbyWallpaper {
            CATransaction.withoutActions {
                standbyWallpaperView.frame = view.bounds
            }
            return
        }
        if let container = stackContainerView {
            view.backgroundColor = alignmentMode == .fitToProjectorAspect ? stackCanvasBackground : .black
            guard stackViewport.width > 0, stackViewport.height > 0,
                  view.bounds.width > 0, view.bounds.height > 0 else { return }
            let bounds = view.bounds.size
            let scale = min(bounds.width / stackViewport.width, bounds.height / stackViewport.height)
            let contentSize = CGSize(width: stackViewport.width * scale, height: stackViewport.height * scale)
            let contentOrigin = CGPoint(
                x: (bounds.width - contentSize.width) * 0.5,
                y: (bounds.height - contentSize.height) * 0.5
            )
            CATransaction.withoutActions {
                container.frame = CGRect(origin: contentOrigin, size: contentSize)
                for tile in stackTiles {
                    guard let tileView = stackPageViews[tile.id] else { continue }
                    tileView.frame = CGRect(
                        x: (tile.stackFrame.minX - stackViewport.minX) * scale,
                        y: (tile.stackFrame.minY - stackViewport.minY) * scale,
                        width: tile.stackFrame.width * scale,
                        height: tile.stackFrame.height * scale
                    )
                }
            }
            return
        }
        view.backgroundColor = isPaper && alignmentMode == .fitToProjectorAspect ? .white : .black
        // 已裁好的课件帧按本次布局判断。分辨率切换后不可继续拉伸上一帧。
        let targetFrame: CGRect
        if !isPaper, alignmentMode == .fitToProjectorAspect,
           viewport == CGRect(x: 0, y: 0, width: 1, height: 1), pageSize.height > 0,
           abs(pageSize.width * view.bounds.height / pageSize.height - view.bounds.width) <= 1 {
            targetFrame = view.bounds
        } else {
            targetFrame = PresentationStage.pageFrame(pageSize: pageSize, viewport: viewport, in: view.bounds.size)
        }
        CATransaction.withoutActions {
            pageView.frame = targetFrame
        }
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

// MARK: - 墨页（InkBridge）外接投屏待机隐私壁纸（书斋纸墨几何质感，零 emoji、零无意义 HUD）

/// 当外接显示器已连接且教师位于 iPad 主界面/书架挑选笔记时，全屏接管外接窗口显示的静谧待机壁纸。
/// 采用矢量分辨率无关的 CoreGraphics 程序化绘制：深沉暖墨底色、克制书斋网格与黄金比例尺规弧线、
/// 居中手工定制的「墨页」折页钢笔尖建筑徽标与沉静字标，不消耗动画帧功耗，严防任何书架隐私泄漏。
final class ExternalDisplayStandbyWallpaperView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = UIColor(red: 0.075, green: 0.082, blue: 0.098, alpha: 1.0)
        isUserInteractionEnabled = false
        contentMode = .redraw
        accessibilityIdentifier = "presentation.stage.standbyWallpaper"
        accessibilityLabel = "墨页投屏待机壁纸"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 1, bounds.height > 1 else { return }
        let w = bounds.width
        let h = bounds.height
        let minSide = min(w, h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // 1. 深沉暖墨书斋底色（克制纵向渐变 + 柔和暖宣纸/松烟青双极环境光晕）
        if let bgGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                UIColor(red: 0.082, green: 0.088, blue: 0.104, alpha: 1.0).cgColor,
                UIColor(red: 0.067, green: 0.073, blue: 0.088, alpha: 1.0).cgColor,
                UIColor(red: 0.055, green: 0.060, blue: 0.074, alpha: 1.0).cgColor
            ] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: w * 0.15, y: 0),
                end: CGPoint(x: w * 0.85, y: h),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // 左上偏中柔和暖象牙纸晕
        if let warmGlow = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                UIColor(red: 0.84, green: 0.77, blue: 0.65, alpha: 0.075).cgColor,
                UIColor(red: 0.84, green: 0.77, blue: 0.65, alpha: 0.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            let center = CGPoint(x: w * 0.36, y: h * 0.34)
            ctx.drawRadialGradient(
                warmGlow,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(w, h) * 0.58,
                options: []
            )
        }

        // 右下深邃墨青沉静晕染
        if let inkGlow = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                UIColor(red: 0.34, green: 0.51, blue: 0.76, alpha: 0.06).cgColor,
                UIColor(red: 0.34, green: 0.51, blue: 0.76, alpha: 0.0).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            let center = CGPoint(x: w * 0.76, y: h * 0.74)
            ctx.drawRadialGradient(
                inkGlow,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(w, h) * 0.52,
                options: []
            )
        }

        // 2. 极细制图方格与黄金比例尺规弧线（书斋与数学制图意象，四周渐隐）
        drawDraftingGeometry(in: ctx, width: w, height: h, minSide: minSide)

        // 3. 角落极简书页叠层剪影（克制营造纸墨深度，绝不喧宾夺主）
        drawSubtlePaperSheets(in: ctx, width: w, height: h, minSide: minSide)

        // 4. 居中「墨页 InkBridge」建筑感矢量徽标与沉静字标
        drawCenterBrandMark(in: ctx, width: w, height: h, minSide: minSide)
    }

    private func drawDraftingGeometry(in ctx: CGContext, width w: CGFloat, height h: CGFloat, minSide: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let pitch = max(36, (minSide / 15.0).rounded())
        let cx = w * 0.5
        let cy = h * 0.48
        let maxGridRadius = max(w, h) * 0.46

        // 中心发散渐隐的细密点阵/十字格
        let cols = Int(ceil(w / pitch))
        let rows = Int(ceil(h / pitch))
        let startX = cx - CGFloat(cols / 2) * pitch
        let startY = cy - CGFloat(rows / 2) * pitch
        let dotColor = UIColor(red: 0.91, green: 0.88, blue: 0.82, alpha: 1.0)

        for r in 0...rows {
            let y = startY + CGFloat(r) * pitch
            guard y >= -pitch && y <= h + pitch else { continue }
            for c in 0...cols {
                let x = startX + CGFloat(c) * pitch
                guard x >= -pitch && x <= w + pitch else { continue }
                let dist = hypot(x - cx, y - cy)
                let falloff = max(0, 1.0 - dist / maxGridRadius)
                guard falloff > 0.04 else { continue }
                let alpha = falloff * falloff * 0.14
                ctx.setFillColor(dotColor.withAlphaComponent(alpha).cgColor)
                let dotR: CGFloat = (r % 4 == 0 && c % 4 == 0) ? 1.15 : 0.65
                ctx.fillEllipse(in: CGRect(x: x - dotR, y: y - dotR, width: dotR * 2, height: dotR * 2))
            }
        }

        // 两条大尺度黄金比例圆规构造弧
        let arcStroke = UIColor(red: 0.92, green: 0.88, blue: 0.81, alpha: 0.068).cgColor
        ctx.setStrokeColor(arcStroke)
        ctx.setLineWidth(max(0.75, minSide * 0.0009))

        let r1 = minSide * 0.44
        ctx.beginPath()
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r1, startAngle: -0.62 * .pi, endAngle: 0.18 * .pi, clockwise: false)
        ctx.strokePath()

        let r2 = minSide * 0.62
        ctx.beginPath()
        ctx.addArc(center: CGPoint(x: cx - minSide * 0.12, y: cy + minSide * 0.08), radius: r2, startAngle: 0.58 * .pi, endAngle: 1.24 * .pi, clockwise: false)
        ctx.strokePath()

        // 细微水平与垂直对准基准线（避让中央徽标区）
        ctx.setStrokeColor(UIColor(red: 0.92, green: 0.88, blue: 0.81, alpha: 0.045).cgColor)
        ctx.setLineWidth(0.75)
        let gapH = minSide * 0.24
        ctx.beginPath()
        ctx.move(to: CGPoint(x: w * 0.12, y: cy))
        ctx.addLine(to: CGPoint(x: cx - gapH, y: cy))
        ctx.move(to: CGPoint(x: cx + gapH, y: cy))
        ctx.addLine(to: CGPoint(x: w * 0.88, y: cy))
        ctx.strokePath()

        // 四角克制取景细标（非 HUD，纯版式装帧角线）
        let inset = max(28, minSide * 0.055)
        let arm = max(12, minSide * 0.022)
        ctx.setStrokeColor(UIColor(red: 0.86, green: 0.81, blue: 0.72, alpha: 0.14).cgColor)
        ctx.setLineWidth(1.0)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: inset, y: inset), 1, 1),
            (CGPoint(x: w - inset, y: inset), -1, 1),
            (CGPoint(x: inset, y: h - inset), 1, -1),
            (CGPoint(x: w - inset, y: h - inset), -1, -1)
        ]
        ctx.beginPath()
        for (pt, dx, dy) in corners {
            ctx.move(to: CGPoint(x: pt.x + dx * arm, y: pt.y))
            ctx.addLine(to: pt)
            ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + dy * arm))
        }
        ctx.strokePath()
    }

    private func drawSubtlePaperSheets(in ctx: CGContext, width w: CGFloat, height h: CGFloat, minSide: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let sheetW = minSide * 0.34
        let sheetH = sheetW * 1.32
        let cornerR = max(10, minSide * 0.016)

        // 右下静谧折页叠影
        ctx.saveGState()
        ctx.translateBy(x: w * 0.86, y: h * 0.88)
        ctx.rotate(by: -0.16)
        let backSheet = UIBezierPath(
            roundedRect: CGRect(x: -sheetW * 0.5, y: -sheetH * 0.5, width: sheetW, height: sheetH),
            cornerRadius: cornerR
        )
        UIColor(red: 0.93, green: 0.90, blue: 0.84, alpha: 0.022).setFill()
        backSheet.fill()
        UIColor(red: 0.93, green: 0.90, blue: 0.84, alpha: 0.06).setStroke()
        backSheet.lineWidth = 1.0
        backSheet.stroke()
        ctx.restoreGState()

        // 左下斜置纸张剪影
        ctx.saveGState()
        ctx.translateBy(x: w * 0.13, y: h * 0.90)
        ctx.rotate(by: 0.19)
        let leftSheet = UIBezierPath(
            roundedRect: CGRect(x: -sheetW * 0.45, y: -sheetH * 0.45, width: sheetW * 0.9, height: sheetH * 0.9),
            cornerRadius: cornerR
        )
        UIColor(red: 0.93, green: 0.90, blue: 0.84, alpha: 0.018).setFill()
        leftSheet.fill()
        UIColor(red: 0.93, green: 0.90, blue: 0.84, alpha: 0.05).setStroke()
        leftSheet.lineWidth = 1.0
        leftSheet.stroke()
        ctx.restoreGState()
    }

    private func drawCenterBrandMark(in ctx: CGContext, width w: CGFloat, height h: CGFloat, minSide: CGFloat) {
        let cx = w * 0.5
        let cy = h * 0.48
        let emblemSize = min(max(minSide * 0.115, 52), 116)
        let emblemOrigin = CGPoint(x: cx - emblemSize * 0.5, y: cy - emblemSize * 0.82)

        // 1. 定制几何折页与钢笔尖徽标（24×24 建筑感比例放大，零 emoji）
        ctx.saveGState()
        ctx.translateBy(x: emblemOrigin.x, y: emblemOrigin.y)
        let u = emblemSize / 24.0

        // 外框微润暗玻璃衬底
        let badgeRect = CGRect(x: 0, y: 0, width: emblemSize, height: emblemSize)
        let badgePath = UIBezierPath(roundedRect: badgeRect, cornerRadius: emblemSize * 0.25)
        UIColor(red: 0.13, green: 0.145, blue: 0.175, alpha: 0.72).setFill()
        badgePath.fill()
        UIColor(red: 0.89, green: 0.84, blue: 0.75, alpha: 0.16).setStroke()
        badgePath.lineWidth = max(1.0, u * 0.32)
        badgePath.stroke()

        // 折角书页轮廓（暖宣纸象牙白）
        let pagePath = UIBezierPath()
        pagePath.move(to: CGPoint(x: 6.4 * u, y: 5.0 * u))
        pagePath.addLine(to: CGPoint(x: 13.8 * u, y: 5.0 * u))
        pagePath.addLine(to: CGPoint(x: 17.6 * u, y: 8.8 * u))
        pagePath.addLine(to: CGPoint(x: 17.6 * u, y: 19.0 * u))
        pagePath.addLine(to: CGPoint(x: 6.4 * u, y: 19.0 * u))
        pagePath.close()
        pagePath.lineWidth = max(1.4, u * 0.58)
        pagePath.lineJoinStyle = .round
        pagePath.lineCapStyle = .round
        UIColor(red: 0.94, green: 0.92, blue: 0.88, alpha: 0.90).setStroke()
        pagePath.stroke()

        // 右上折页角线
        let foldPath = UIBezierPath()
        foldPath.move(to: CGPoint(x: 13.8 * u, y: 5.0 * u))
        foldPath.addLine(to: CGPoint(x: 13.8 * u, y: 8.8 * u))
        foldPath.addLine(to: CGPoint(x: 17.6 * u, y: 8.8 * u))
        foldPath.lineWidth = max(1.2, u * 0.48)
        foldPath.lineJoinStyle = .round
        foldPath.lineCapStyle = .round
        UIColor(red: 0.79, green: 0.71, blue: 0.58, alpha: 0.85).setStroke()
        foldPath.stroke()

        // 页内一笔极简墨痕弧线与落墨点（暖香槟金）
        let strokePath = UIBezierPath()
        strokePath.move(to: CGPoint(x: 8.8 * u, y: 14.8 * u))
        strokePath.addCurve(
            to: CGPoint(x: 15.0 * u, y: 12.0 * u),
            controlPoint1: CGPoint(x: 10.6 * u, y: 12.1 * u),
            controlPoint2: CGPoint(x: 12.8 * u, y: 14.9 * u)
        )
        strokePath.lineWidth = max(1.4, u * 0.56)
        strokePath.lineCapStyle = .round
        UIColor(red: 0.80, green: 0.72, blue: 0.58, alpha: 0.95).setStroke()
        strokePath.stroke()

        let dotR = max(1.2, u * 0.58)
        UIColor(red: 0.94, green: 0.92, blue: 0.88, alpha: 0.85).setFill()
        ctx.fillEllipse(in: CGRect(x: 15.0 * u - dotR, y: 12.0 * u - dotR, width: dotR * 2, height: dotR * 2))
        ctx.restoreGState()

        // 2. 沉静主标题「墨 页」
        let titleSize = min(max(minSide * 0.044, 22), 42)
        let titleFont: UIFont = {
            if let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .title1)
                .withDesign(.serif) {
                return UIFont(descriptor: descriptor, size: titleSize)
            }
            return UIFont.systemFont(ofSize: titleSize, weight: .light)
        }()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: UIColor(red: 0.945, green: 0.933, blue: 0.906, alpha: 0.94),
            .kern: titleSize * 0.28
        ]
        let title = "墨页" as NSString
        let titleBounds = title.size(withAttributes: titleAttrs)
        let titleY = emblemOrigin.y + emblemSize + max(18, minSide * 0.026)
        title.draw(
            at: CGPoint(x: cx - titleBounds.width * 0.5 + titleSize * 0.14, y: titleY),
            withAttributes: titleAttrs
        )

        // 3. 极细香槟铜分隔线
        let ruleW = max(28, minSide * 0.046)
        let ruleY = titleY + titleBounds.height + max(12, minSide * 0.016)
        ctx.setStrokeColor(UIColor(red: 0.80, green: 0.72, blue: 0.58, alpha: 0.42).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: cx - ruleW * 0.5, y: ruleY))
        ctx.addLine(to: CGPoint(x: cx + ruleW * 0.5, y: ruleY))
        ctx.strokePath()

        // 4. 克制英文副标 INKBRIDGE（无冗余状态文案、无时钟/分辨率 HUD）
        let subSize = min(max(minSide * 0.016, 11), 16)
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: subSize, weight: .medium),
            .foregroundColor: UIColor(red: 0.65, green: 0.68, blue: 0.74, alpha: 0.68),
            .kern: subSize * 0.36
        ]
        let subtitle = "INKBRIDGE" as NSString
        let subBounds = subtitle.size(withAttributes: subAttrs)
        let subY = ruleY + max(10, minSide * 0.015)
        subtitle.draw(
            at: CGPoint(x: cx - subBounds.width * 0.5 + subSize * 0.18, y: subY),
            withAttributes: subAttrs
        )
    }
}

/// 主窗口根视图唯一常驻外屏配件锚点：
/// 在 iPadOS 27+ 上将 `UISceneAccessory.externalNonInteractive` 唯一注册到主窗口常驻根 `UIViewController`，
/// 绝不挂在随 `.fullScreenCover` / `.editorCover` 反复创建销毁的编辑页上；
/// 从而确保「主页待机壁纸 ↔ HTML 课件 ↔ 纸张/PDF 笔记」切换全程复用同一外屏 `UIWindowScene` 与 `UIWindow`，
/// 彻底消除返回主页后系统 20ms 断开配件导致待机壁纸闪黑的问题。
struct ExternalDisplayStandbyAccessoryAnchor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> AnchorViewController {
        AnchorViewController()
    }

    func updateUIViewController(_ uiViewController: AnchorViewController, context: Context) {
        uiViewController.ensureWindowRootRegistration()
    }

    static func dismantleUIViewController(_ uiViewController: AnchorViewController, coordinator: ()) {
        uiViewController.unregisterCurrentIfNeeded()
    }

    final class AnchorViewController: UIViewController {
        private var registration: AnyObject?
        private weak var registeredController: UIViewController?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            ensureWindowRootRegistration()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ensureWindowRootRegistration()
        }

        func ensureWindowRootRegistration() {
            guard let target = viewIfLoaded?.window?.rootViewController ?? parent else { return }
            if registeredController === target, registration != nil { return }
            unregisterCurrentIfNeeded()
            registeredController = target
            registration = ExternalDisplaySceneDelegate.register(on: target) {
                ExternalDisplay.shared.ensureStandbyDisplayIfConnected()
                NotificationCenter.default.post(name: .owlLunaExternalDisplayChanged, object: nil)
            }
        }

        func unregisterCurrentIfNeeded() {
            #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
            if #available(iOS 27.0, *),
               let controller = registeredController,
               let reg = registration as? UISceneAccessoryRegistration {
                controller.unregisterSceneAccessory(reg)
            }
            #endif
            registration = nil
            registeredController = nil
        }
    }
}

/// 零视觉、零触控开销的 Skydive（实时语音）入口挂载锚点：
/// 用于自动化测试核验投屏态下 iPad 操作端确实渲染了 `LiveVoiceFloatingPill` 且具真实可视尺寸与控制器绑定，
/// 同时核验外接观众屏绝对不含该入口视图。
final class LiveVoiceEntryProbeView: UIView {
    weak var controller: LiveVoiceSessionController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityIdentifier = "editor.liveVoice.pill.probe"
    }

    required init?(coder: NSCoder) { fatalError() }
}

struct LiveVoiceEntryMountProbe: UIViewRepresentable {
    let controller: LiveVoiceSessionController

    func makeUIView(context: Context) -> LiveVoiceEntryProbeView {
        let view = LiveVoiceEntryProbeView()
        view.controller = controller
        return view
    }

    func updateUIView(_ uiView: LiveVoiceEntryProbeView, context: Context) {
        uiView.controller = controller
    }
}
