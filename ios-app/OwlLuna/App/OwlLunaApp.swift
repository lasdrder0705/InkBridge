import SwiftUI
import SwiftData
import CoreSpotlight
import QuartzCore
import UIKit.UIGestureRecognizerSubclass
import InkBridgeAuthoring

/// 进程级与图层级 Metal Performance HUD 显式禁用器（100% 公开 Apple API）：
/// 1. 进程启动最早阶段写入 `MTL_HUD_ENABLED=0` / `MTL_HUD_LOG_ENABLED=0` 并清理 `MetalHUDForceEnabled`；
/// 2. 借助 Apple 公开的 `CAMetalLayer.developerHUDProperties = ["mode": "disabled", "logging": "disabled"]`，
///    在窗口激活与首次触笔/触屏时静默关闭窗口内（含 Apple PencilKit `PKCanvasView` 内部）所有 `CAMetalLayer` 的系统性能 HUD，
///    同时不影响普通画笔、缩放、手势或空闲能耗。
private enum MetalPerformanceHUDSuppressor {
    @MainActor private static let disabledHUDProperties: [AnyHashable: Any] = [
        "mode": "disabled",
        "logging": "disabled"
    ]

    nonisolated static func disableProcessFlags() {
        setenv("MTL_HUD_ENABLED", "0", 1)
        setenv("MTL_HUD_LOG_ENABLED", "0", 1)
        UserDefaults.standard.removeObject(forKey: "MetalHUDForceEnabled")
        UserDefaults.standard.set(false, forKey: "MetalHudEnabled")
    }

    @MainActor private static var installed = false
    @MainActor private static var lastSweepAt: CFTimeInterval = 0
    @MainActor private static var followUpWorkItem: DispatchWorkItem?
    @MainActor private static var observers: [NSObjectProtocol] = []

    @MainActor
    static func install() {
        disableProcessFlags()
        guard !installed else {
            sweepAllWindows(force: false)
            return
        }
        installed = true
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.didBecomeActiveNotification,
            UIScene.didActivateNotification,
            UIWindow.didBecomeKeyNotification
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    MetalPerformanceHUDSuppressor.sweepAllWindows(force: true)
                }
            }
        }
        sweepAllWindows(force: true)
    }

    @MainActor
    static func sweepAllWindows(force: Bool) {
        let now = CACurrentMediaTime()
        guard force || (now - lastSweepAt) >= 0.4 else { return }
        lastSweepAt = now
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                attachTouchObserverIfNeeded(to: window)
                suppressMetalLayers(in: window.layer)
            }
        }
    }

    @MainActor
    static func handleWindowTouch(in window: UIWindow?) {
        let now = CACurrentMediaTime()
        guard (now - lastSweepAt) >= 0.4 else { return }
        lastSweepAt = now
        if let window {
            suppressMetalLayers(in: window.layer)
        } else {
            sweepAllWindows(force: true)
        }
        // PencilKit 的内部 CAMetalLayer 可能在首笔 touchesBegan 后的下一帧才挂入 sublayers，补扫一次确保即时生效。
        followUpWorkItem?.cancel()
        let item = DispatchWorkItem { [weak window] in
            Task { @MainActor in
                if let window {
                    MetalPerformanceHUDSuppressor.suppressMetalLayers(in: window.layer)
                } else {
                    MetalPerformanceHUDSuppressor.sweepAllWindows(force: true)
                }
            }
        }
        followUpWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    @MainActor
    private static func attachTouchObserverIfNeeded(to window: UIWindow) {
        if window.gestureRecognizers?.contains(where: { $0 is PassiveMetalHUDTouchObserver }) == true {
            return
        }
        let observer = PassiveMetalHUDTouchObserver()
        window.addGestureRecognizer(observer)
    }

    @MainActor
    private static func suppressMetalLayers(in rootLayer: CALayer) {
        var stack: [CALayer] = [rootLayer]
        while let layer = stack.popLast() {
            if let metalLayer = layer as? CAMetalLayer {
                if (metalLayer.developerHUDProperties?["mode"] as? String) != "disabled" {
                    metalLayer.developerHUDProperties = disabledHUDProperties
                }
            }
            if let sublayers = layer.sublayers, !sublayers.isEmpty {
                stack.append(contentsOf: sublayers)
            }
        }
    }
}

/// 纯旁路触控感知器：在 `touchesBegan` 内立即置为 `.failed`，对 PencilKit、滚动与全部手势零延迟零抢占。
private final class PassiveMetalHUDTouchObserver: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        requiresExclusiveTouchType = false
        allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        MetalPerformanceHUDSuppressor.handleWindowTouch(in: view as? UIWindow ?? view?.window)
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// SwiftUI owns the iPad window lifecycle. External screens use the scene manifest or editor accessory.
final class OwlLunaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MetalPerformanceHUDSuppressor.install()
        AppearanceKeeper.shared.start()
        BenchProbes.start()
        CoursewareStore.shared.purgeAuthoringProjects = { try InkAuthoringViewController.removeProjects(for: $0) }
        UnifiedAIAuthoringBridge.install()
        return true
    }

    // Returning the session's existing SwiftUI delegate on iPad can make it forward to itself on restoration.
    #if targetEnvironment(macCatalyst)
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            return ExternalDisplaySceneDelegate.configuration()
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication { configuration.delegateClass = MacWindowSceneDelegate.self }
        return configuration
    }
    #endif
}

@main
struct OwlLunaApp: App {
    @UIApplicationDelegateAdaptor(OwlLunaAppDelegate.self) private var delegate
    #if DEBUG
    @State private var checkingAuthoring = ProcessInfo.processInfo.environment["INKBRIDGE_AUTHORING_LOCAL_CHECK"] == "1"
    #endif

    init() {
        MetalPerformanceHUDSuppressor.disableProcessFlags()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if checkingAuthoring {
                AuthoringProbeView { report in
                    report.writeResult()
                    checkingAuthoring = false
                }
            } else {
                OwlLunaRoot()
            }
            #else
            OwlLunaRoot()
            #endif
        }
    }
}

struct OwlLunaRoot: View {
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage(WindowMemory.openNotebookKey) private var restoredNotebook = ""
    @State private var curtain = LaunchCurtain()
    /// The launch overlay has begun handing over, so the library is there under it.
    @State private var libraryShown = false

    private var libraryOpacity: Double {
        if curtain.isUp { return libraryShown ? 1 : 0 }
        return app.phase == .ready ? 1 : 0
    }

    /// Under the splash the library waits a little large, and settles as the tiles leave it.
    private var libraryScale: CGFloat {
        curtain.isUp && !libraryShown && !reduceMotion ? LaunchOverlay.libraryStart : 1
    }

    /// A launch that is about to show something, a notebook left open or what a shortcut asked for, goes straight to it.
    private var opensSomething: Bool {
        if curtain.isHurried || app.pendingAction != nil { return true }
        let windows = UIApplication.shared.connectedScenes.filter { $0.session.role == .windowApplication }.map(\.session.persistentIdentifier)
        return windows.contains { WindowMemory.reopens(in: $0, fallback: windows.count == 1 ? restoredNotebook : "") }
    }

    var body: some View {
        let _ = BenchProbes.phase("rootBody")
        ZStack {
            LibraryRootView()
                .opacity(libraryOpacity)
                .animation(libraryShown ? LaunchOverlay.settle : nil) { $0.scaleEffect(libraryScale) }
                .accessibilityHidden(curtain.isUp && !libraryShown)
                .allowsHitTesting(!curtain.isUp || libraryShown)
            if curtain.isUp {
                LaunchOverlay(isReady: app.phase == .ready, isHurried: curtain.isHurried || app.pendingAction != nil,
                              onHandOver: { withAnimation(reduceMotion ? .easeOut(duration: LaunchOverlay.stillFade) : nil) { libraryShown = true } },
                              onFinished: { curtain.isUp = false })
                    .ignoresSafeArea()
            }
        }
        .background(IBColor.bgWorkbench.ignoresSafeArea())
        .background(ExternalDisplayStandbyAccessoryAnchor())
        .inkBridgeFullScreen()
        .risesIntoTitlebar()
        .progressViewStyle(.thread)
        .environment(curtain)
        .appModels(app)
        .task {
            BenchProbes.phase("rootTask")
            let enabled = LaunchAnimation.isEnabled
            app.takeControlAction()
            curtain.isUp = enabled && app.phase != .ready && !opensSomething
            #if DEBUG
            if LaunchOptions.arguments.contains("-framePacing") { FramePacingWindow.install() }
            AnimationProbe.install()
            WindowButtons.shared.install()
            #endif
            BenchProbes.phase("startBegins")
            await app.start()
            CoursewareStore.shared.syncSubjectsWithLibrary(app.library)
            BenchProbes.shownSomething()
            app.takeControlAction()
            await WidgetBridge.update(app)
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let action = AppAction(spotlight: activity) { app.pendingAction = action }
        }
        .onReceive(NotificationCenter.default.publisher(for: .owlLunaControlAction).receive(on: DispatchQueue.main)) { _ in app.takeControlAction() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                ExternalDisplay.shared.refreshExternalConnectionState()
                app.sync.schedule(after: .seconds(1))
                app.takeControlAction()
                Task { await app.sync.catchUp(open: .shared) }
            }
            if phase != .active {
                app.flushOpenDocuments()
                app.activity.flush()
                app.sync.schedule(after: .seconds(1))
                Task { await WidgetBridge.update(app) }
            }
        }
    }
}

extension View {
    /// Restores true edge-to-edge full-screen presentation on iPad (hiding status bar and home indicator,
    /// filling top and bottom vertical edges) while injecting real-time `windowChromeMetrics`.
    @MainActor @ViewBuilder
    func inkBridgeFullScreen() -> some View {
        if Device.isPad {
            measureWindowChromeMetrics()
                .ignoresSafeArea(.container, edges: .vertical)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        } else {
            measureWindowChromeMetrics()
        }
    }

    /// The models every window's views read. Each sheet and cover is given them again: on a Mac, SwiftUI lays out
    /// what it presents before the environment it inherits arrives, and a view reading one of these would stop the app.
    @MainActor
    func appModels(_ app: AppModel = .shared) -> some View {
        environment(app).environment(app.library).environment(app.activity).environment(app.flashcards).modelContainer(app.container)
    }
}
