import CoreGraphics
import Foundation
import InkBridgeKit
import SwiftUI
import UIKit
import WebKit

// MARK: - 弱引用脚本消息转发器（防止 WKUserContentController 循环引用导致内存泄漏）

private final class WeakGeometryScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - 动态二维几何 WebView 桥接、状态仲裁与快照控制器（规范 14.1 / 14.2 / B3）

/// 浮卡、贴页卡、讲题板与外接投屏共用的动态二维几何桥接核心：
/// - 校验入站 `GeometryBridgeMessage`（来源 WebView、`isMainFrame`、`cardID`、`instanceID`、单调 `seq`、有限值与协议版本）；
/// - 统一使用参数化 `WKWebView.callAsyncJavaScript(_:arguments:in:in:)` 下发指令，严禁脚本字符串拼接；
/// - 严控本地离线 `WKNavigationDelegate`，拦截一切外网导航，进程崩溃时自动以最后确认状态重建，缺失资源无缝退至静态图；
/// - 提供同实例同版本 `frameReady` 确认后再截帧的 `captureConfirmedSnapshot(timeout:)`，杜绝贴白图；
/// - 卸载时执行 `freeBoard()` 并从 `WKUserContentController` 解绑 handler。
@MainActor
public final class LessonGeometryBridgeCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {

    // MARK: 供 AIMathResultCardView 与 PinnedAICardOverlayView 复用的静态协议与辅助方法

    /// 浮卡与贴页卡统一的几何桥接 handler 名称。
    public static let sharedMessageHandlerName = "inkBridgeGeometry"

    /// 统一收敛 App Bundle 离线资源路径（相对 `Bundle.main.resourceURL`，无 `vendor/` 前缀）。
    public static func makeBundledAssetPaths() -> AIMathCardAssetPaths {
        AIMathCardAssetPaths.appBundle
    }

    /// 核查 iPad 主包内离线 JSXGraph 1.14.4 资源（`jsxgraph/jsxgraphcore.js` 与 `jsxgraph/jsxgraph.css`）是否存在。
    public static func hasBundledJSXGraphAssets(bundle: Bundle = .main) -> Bool {
        let jsURL = bundle.url(forResource: "jsxgraphcore", withExtension: "js", subdirectory: "jsxgraph")
        let cssURL = bundle.url(forResource: "jsxgraph", withExtension: "css", subdirectory: "jsxgraph")
        return jsURL != nil && cssURL != nil
    }

    /// 共享的入站桥接消息解析与会话归属校验（可供浮卡与贴卡直接调用）。
    public static func parseAndValidateBridgeMessage(
        body: Any,
        expectedCardID: String,
        expectedInstanceID: String,
        expectedSceneID: String,
        currentRevision: Int,
        lastAcceptedSeq: Int
    ) -> GeometryBridgeMessage? {
        let data: Data
        if let rawData = body as? Data {
            data = rawData
        } else if let str = body as? String, let utf8 = str.data(using: .utf8) {
            data = utf8
        } else if JSONSerialization.isValidJSONObject(body),
                  let serialized = try? JSONSerialization.data(withJSONObject: body) {
            data = serialized
        } else {
            return nil
        }

        guard let message = try? JSONDecoder().decode(GeometryBridgeMessage.self, from: data) else {
            return nil
        }
        guard message.isValidForSession(
            expectedCardID: expectedCardID,
            expectedInstanceID: expectedInstanceID,
            expectedSceneID: expectedSceneID,
            currentRevision: currentRevision,
            lastAcceptedSeq: lastAcceptedSeq
        ) else {
            return nil
        }
        return message
    }

    /// 按最新 `layoutChanged` 回报的可拖控制点位置与命中半径，查找手指命中的最近句柄。
    public static func isPointOnDraggableHandle(
        _ point: CGPoint,
        handles: [GeometryDraggableHandle],
        fallbackViewport: GeometryViewport? = nil,
        canvasSize: CGSize = .zero,
        extraSlop: CGFloat = 6.0
    ) -> GeometryDraggableHandle? {
        var best: (handle: GeometryDraggableHandle, distance: CGFloat)?
        for handle in handles {
            let center: CGPoint
            if let vp = handle.viewportXY, vp.isFinite {
                center = CGPoint(x: vp.x, y: vp.y)
            } else if let viewport = fallbackViewport, canvasSize.width > 1, canvasSize.height > 1 {
                center = mathXYToScreenPoint(handle.mathXY, viewport: viewport, canvasSize: canvasSize)
            } else {
                continue
            }
            let radius = max(CGFloat(handle.hitRadius), 18.0) + extraSlop
            let dist = hypot(point.x - center.x, point.y - center.y)
            if dist <= radius {
                if let current = best {
                    if dist < current.distance {
                        best = (handle, dist)
                    }
                } else {
                    best = (handle, dist)
                }
            }
        }
        return best?.handle
    }

    /// 查找轻点位置附近的可检视对象（派生点、角顶点、线段/直线），用于反查与「问这个」。
    public static func inspectableObjectID(
        at point: CGPoint,
        in evaluation: GeometryEvaluationResult,
        canvasSize: CGSize,
        pointHitRadius: CGFloat = 22.0,
        segmentHitRadius: CGFloat = 14.0
    ) -> String? {
        guard canvasSize.width > 1, canvasSize.height > 1 else { return nil }
        let vp = evaluation.viewport

        // 1. 优先命中可见点（派生点、交点、垂足、中点等）
        var nearestPoint: (id: String, dist: CGFloat)?
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .point(let pt, _) = obj.value {
                let scr = mathXYToScreenPoint(pt, viewport: vp, canvasSize: canvasSize)
                let dist = hypot(point.x - scr.x, point.y - scr.y)
                if dist <= pointHitRadius {
                    if nearestPoint == nil || dist < nearestPoint!.dist {
                        nearestPoint = (obj.id, dist)
                    }
                }
            }
        }
        if let hit = nearestPoint {
            return hit.id
        }

        // 2. 其次命中可见角区域
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .angle(let ang) = obj.value {
                let vScr = mathXYToScreenPoint(ang.vertex, viewport: vp, canvasSize: canvasSize)
                let dist = hypot(point.x - vScr.x, point.y - vScr.y)
                if dist <= pointHitRadius * 1.45 {
                    return obj.id
                }
            }
        }

        // 3. 最后命中可见线段/直线/射线
        var nearestLine: (id: String, dist: CGFloat)?
        for obj in evaluation.orderedObjects where obj.isVisible {
            if case .line(let line) = obj.value,
               let s = line.clippedStart,
               let e = line.clippedEnd {
                let p1 = mathXYToScreenPoint(s, viewport: vp, canvasSize: canvasSize)
                let p2 = mathXYToScreenPoint(e, viewport: vp, canvasSize: canvasSize)
                let dist = distanceFromPointToSegment(point, p1, p2)
                if dist <= segmentHitRadius {
                    if nearestLine == nil || dist < nearestLine!.dist {
                        nearestLine = (obj.id, dist)
                    }
                }
            }
        }
        return nearestLine?.id
    }

    /// 等比例数学坐标 `mathXY`（Y 向上）到视图局部坐标（Y 向下）的映射，与 JSXGraph `keepaspectratio: true` 一致。
    public static func mathXYToScreenPoint(
        _ mathPoint: GeometryPoint2D,
        viewport: GeometryViewport,
        canvasSize: CGSize
    ) -> CGPoint {
        let w = max(Double(canvasSize.width), 1.0)
        let h = max(Double(canvasSize.height), 1.0)
        let scale = min(w / max(viewport.width, 1e-6), h / max(viewport.height, 1e-6))
        let offsetX = (w - viewport.width * scale) * 0.5
        let offsetY = (h - viewport.height * scale) * 0.5
        let sx = offsetX + (mathPoint.x - viewport.minX) * scale
        let sy = offsetY + (viewport.maxY - mathPoint.y) * scale
        return CGPoint(x: sx, y: sy)
    }

    /// 视图局部坐标到等比例数学坐标 `mathXY` 的逆变换。
    public static func screenPointToMathXY(
        _ screenPoint: CGPoint,
        viewport: GeometryViewport,
        canvasSize: CGSize
    ) -> GeometryPoint2D {
        let w = max(Double(canvasSize.width), 1.0)
        let h = max(Double(canvasSize.height), 1.0)
        let scale = max(min(w / max(viewport.width, 1e-6), h / max(viewport.height, 1e-6)), 1e-9)
        let offsetX = (w - viewport.width * scale) * 0.5
        let offsetY = (h - viewport.height * scale) * 0.5
        let mx = viewport.minX + (Double(screenPoint.x) - offsetX) / scale
        let my = viewport.maxY - (Double(screenPoint.y) - offsetY) / scale
        return GeometryPoint2D(x: mx, y: my)
    }

    // MARK: 权威状态与回调

    public let cardID: String
    public let spec: GeometrySpec
    public private(set) var instanceID: String
    public private(set) var confirmedState: GeometryState
    public private(set) var currentEvaluation: GeometryEvaluationResult
    public private(set) var previewEvaluation: GeometryEvaluationResult?
    public private(set) var draggableHandles: [GeometryDraggableHandle]
    public private(set) var isReady: Bool = false
    public private(set) var isUsingStaticFallback: Bool = false
    public private(set) var isDragging: Bool = false
    public private(set) var isInteractionUnlocked: Bool = false
    public private(set) var lastFrameReadyRevision: Int = -1
    public private(set) var lastValidSnapshotImage: UIImage?
    public private(set) var theme: AIMathCardTheme = .light

    /// 当前是否偏离原题初始状态或处于探索状态（用于原题/探索双状态展示）。
    public var isExplorationDiverged: Bool {
        let initial = spec.makeInitialState(
            revision: confirmedState.revision,
            revealedStages: confirmedState.revealedStages,
            allowGoalMarkers: confirmedState.allowGoalMarkers
        )
        return confirmedState.isExplorationMode
            || confirmedState.drivers != initial.drivers
            || confirmedState.freePoints != initial.freePoints
            || !activeEvaluation.invalidatedGivenIDs.isEmpty
    }

    /// 拖动期优先返回最新预览求值结果，否则返回最后确认的权威求值结果。
    public var activeEvaluation: GeometryEvaluationResult {
        previewEvaluation ?? currentEvaluation
    }

    /// 宿主回调集合。
    public var onReady: ((GeometryEvaluationResult) -> Void)?
    public var onLayoutChanged: (([GeometryDraggableHandle], GeometryViewport) -> Void)?
    public var onDragBegan: ((_ objectID: String, _ gestureID: String) -> Void)?
    public var onPreviewUpdated: ((GeometryEvaluationResult) -> Void)?
    public var onConfirmedStateChanged: ((GeometryState, GeometryEvaluationResult) -> Void)?
    public var onDragCancelledOrRolledBack: ((GeometryValidationError?) -> Void)?
    public var onObjectInspected: ((String) -> Void)?
    public var onFrameReady: ((_ revision: Int, _ instanceID: String) -> Void)?
    public var onFallbackStateChanged: ((Bool) -> Void)?

    // MARK: 私有运行态

    private weak var webView: WKWebView?
    private var attachedBundle: Bundle = .main
    private var outgoingSeq: Int = 0
    private var lastInboundSeq: Int = 0
    private var activeGestureID: String?
    private var activeDragHandle: GeometryDraggableHandle?
    private var pendingPreviewState: GeometryState?
    private var pendingPreviewChangedKeys: Set<String> = []
    private var lastFrameDispatchTimestamp: CFTimeInterval = 0
    private var focusedObjectIDs: [String] = []
    private var processRecoveryAttempts: Int = 0
    private var maxProcessRecoveryAttempts: Int = 2
    private var pendingFrameWaiters: [(id: UUID, minRevision: Int, instanceID: String, continuation: CheckedContinuation<Bool, Never>)] = []
    /// 供容器与 SwiftUI 视图内部订阅的轻量观察闭包，不与宿主 `onConfirmedStateChanged` / `onFallbackStateChanged` 互相覆盖。
    internal var containerFallbackObserver: ((Bool) -> Void)?
    internal var containerStateObserver: ((Bool) -> Void)?

    // MARK: 初始化

    public init?(
        cardID: String,
        spec: GeometrySpec,
        initialState: GeometryState? = nil
    ) {
        let resolvedState = initialState ?? spec.makeInitialState()
        let eval: GeometryEvaluationResult
        switch GeometryEvaluator.evaluate(spec: spec, state: resolvedState) {
        case .success(let res):
            eval = res
        case .failure:
            switch GeometryEvaluator.evaluateInitial(spec: spec) {
            case .success(let fallbackRes):
                eval = fallbackRes
            case .failure:
                return nil
            }
        }
        self.cardID = cardID
        self.spec = spec
        self.instanceID = UUID().uuidString
        self.confirmedState = eval.state
        self.currentEvaluation = eval
        self.draggableHandles = eval.draggableHandles
        super.init()
    }

    // MARK: WebView 挂载、离线加载与卸载释放

    /// 创建经过离线安全加固与弱引用消息桥配置的 `WKWebView`。
    public func makeConfiguredWebView(frame: CGRect = .zero) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let weakProxy = WeakGeometryScriptMessageHandler(target: self)
        config.userContentController.add(weakProxy, name: Self.sharedMessageHandlerName)

        let wv = WKWebView(frame: frame, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.bounces = false
        wv.scrollView.pinchGestureRecognizer?.isEnabled = false
        // 触摸交由原生透明手势层统一仲裁，彻底杜绝 WKWebView 抢占 Pencil 与双指缩放
        wv.isUserInteractionEnabled = false
        wv.navigationDelegate = self
        return wv
    }

    /// 绑定并加载受控本地几何模板；若离线 JSXGraph 资源缺失，自动进入静态回退模式而不访问 CDN。
    public func attach(
        webView: WKWebView,
        theme: AIMathCardTheme = .light,
        bundle: Bundle = .main
    ) {
        if self.webView !== webView {
            detach()
        }
        self.webView = webView
        self.theme = theme
        self.attachedBundle = bundle
        self.instanceID = UUID().uuidString
        self.lastInboundSeq = 0
        self.isReady = false
        self.lastFrameReadyRevision = -1
        webView.navigationDelegate = self

        let hasOfflineLib = Self.hasBundledJSXGraphAssets(bundle: bundle)
        setStaticFallback(!hasOfflineLib)

        let assetPaths = Self.makeBundledAssetPaths()
        let html = GeometryRuntimeTemplate.renderStandaloneHTML(
            evaluation: currentEvaluation,
            title: spec.title ?? "动态二维几何",
            assetPaths: assetPaths,
            theme: theme,
            cardID: cardID,
            instanceID: instanceID
        )
        webView.loadHTMLString(html, baseURL: bundle.resourceURL)
    }

    /// 卸载几何画板：释放 JSXGraph `freeBoard()`、解绑脚本消息处理器并清理挂起等待。
    public func detach() {
        cancelAllFrameWaiters(succeeded: false)
        activeGestureID = nil
        activeDragHandle = nil
        pendingPreviewState = nil
        isDragging = false

        guard let wv = webView else { return }
        webView = nil
        wv.navigationDelegate = nil

        let cleanupScript = "if (typeof window.__inkBridgeGeometryDestroy === 'function') { window.__inkBridgeGeometryDestroy(); }"
        wv.callAsyncJavaScript(cleanupScript, arguments: [:], in: nil, in: .page) { _ in }
        wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.sharedMessageHandlerName)
    }

    // MARK: 参数化指令下发（mount / restore / focus / reveal / resize / resetToOriginal）

    /// 下发 `mount` 或 `restore` 同步当前权威状态与已求值快照。
    public func mountOrRestore(
        state: GeometryState? = nil,
        isMount: Bool = false
    ) {
        if let state {
            if case .success(let evaluated) = GeometryEvaluator.evaluate(spec: spec, state: state) {
                confirmedState = evaluated.state
                currentEvaluation = evaluated
                draggableHandles = evaluated.draggableHandles
            }
        }
        let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: currentEvaluation)
        let msg = makeOutgoingMessage(
            type: isMount ? .mount : .restore,
            payload: GeometryBridgePayload(
                state: confirmedState,
                viewport: currentEvaluation.viewport,
                revision: confirmedState.revision,
                sourceTag: "nativeRestore"
            )
        )
        sendToWebView(msg, snapshot: snapshot)
    }

    /// 更新高亮焦点对象（不重载整份 HTML）。
    public func setFocus(objectIDs: [String]) {
        focusedObjectIDs = objectIDs
        let msg = makeOutgoingMessage(
            type: .focus,
            payload: GeometryBridgePayload(focusedIDs: objectIDs)
        )
        sendToWebView(msg, snapshot: nil)
    }

    /// 更新讲题阶段揭示状态（拖动本身不会改变已揭示阶段，仅由讲题时间轴显式推进）。
    public func reveal(stages: [String], allowGoalMarkers: Bool? = nil) {
        var nextState = confirmedState
        nextState.revealedStages = stages
        if let allowGoalMarkers {
            nextState.allowGoalMarkers = allowGoalMarkers
        }
        let outcome = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: currentEvaluation,
            proposedState: nextState,
            commitRevision: false
        )
        guard outcome.accepted else { return }
        confirmedState = outcome.committedState
        currentEvaluation = outcome.evaluation
        draggableHandles = outcome.evaluation.draggableHandles

        let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: currentEvaluation)
        let msg = makeOutgoingMessage(
            type: .reveal,
            payload: GeometryBridgePayload(
                state: confirmedState,
                revealedStages: stages,
                revision: confirmedState.revision
            )
        )
        sendToWebView(msg, snapshot: snapshot)
    }

    /// 纯几何容器尺寸变更（独立于函数曲线，触发等比例重排与 `frameReady` 回执）。
    public func commitResize(size: CGSize) {
        guard size.width >= 32, size.height >= 32 else { return }
        let msg = makeOutgoingMessage(
            type: .resize,
            payload: GeometryBridgePayload(
                width: Double(size.width),
                height: Double(size.height),
                revision: confirmedState.revision
            )
        )
        sendToWebView(msg, snapshot: nil)
    }

    /// 切换批注锁定 / 交互解锁状态。
    public func setInteractionUnlocked(_ unlocked: Bool) {
        if !unlocked && isDragging {
            cancelDrag()
        }
        isInteractionUnlocked = unlocked
        let msg = makeOutgoingMessage(
            type: .setLocked,
            payload: GeometryBridgePayload(isLocked: !unlocked)
        )
        sendToWebView(msg, snapshot: nil)
    }

    /// 一键回到原题初始驱动值（零模型请求，仅复位初始状态并递增一次修订号）。
    public func resetToOriginal() {
        if isDragging {
            cancelDrag()
        }
        let resetState = spec.resetState(from: confirmedState)
        let outcome = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: currentEvaluation,
            proposedState: resetState,
            commitRevision: true
        )
        guard outcome.accepted else { return }
        confirmedState = outcome.committedState
        currentEvaluation = outcome.evaluation
        previewEvaluation = nil
        draggableHandles = outcome.evaluation.draggableHandles

        let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: currentEvaluation)
        let msg = makeOutgoingMessage(
            type: .restore,
            payload: GeometryBridgePayload(
                state: confirmedState,
                viewport: currentEvaluation.viewport,
                revision: confirmedState.revision,
                sourceTag: "resetToOriginal"
            )
        )
        sendToWebView(msg, snapshot: snapshot)
        containerStateObserver?(isExplorationDiverged)
        onConfirmedStateChanged?(confirmedState, currentEvaluation)
    }

    // MARK: 原生拖动生命周期（beginDrag -> moveDrag [帧节流零落盘] -> endDrag [单次提交/回滚]）

    /// 开始拖动已命中的可拖控制点；立即通知宿主冻结正在讲的相关语句与自动动作。
    @discardableResult
    public func beginDrag(handle: GeometryDraggableHandle) -> String {
        let gid = UUID().uuidString
        activeGestureID = gid
        activeDragHandle = handle
        isDragging = true
        pendingPreviewState = confirmedState
        pendingPreviewChangedKeys = []
        previewEvaluation = currentEvaluation

        let msg = makeOutgoingMessage(
            type: .beginDrag,
            gestureID: gid,
            payload: GeometryBridgePayload(
                driverName: handle.driver,
                pointID: handle.id,
                xy: handle.mathXY
            )
        )
        sendToWebView(msg, snapshot: nil)
        onDragBegan?(handle.id, gid)
        return gid
    }

    /// 拖动中按显示帧节流更新预览（每帧最多一次、零网络请求、零逐帧落盘）。
    public func moveDrag(toViewportPoint point: CGPoint, in canvasSize: CGSize) {
        guard isDragging,
              let handle = activeDragHandle,
              let gid = activeGestureID,
              canvasSize.width > 1,
              canvasSize.height > 1 else { return }

        let now = CACurrentMediaTime()
        // 节流至最多每 16ms（~60Hz）发送一次 moveDriver，合并中间触摸采样
        if now - lastFrameDispatchTimestamp < 0.015 {
            return
        }
        lastFrameDispatchTimestamp = now

        let targetMathXY = Self.screenPointToMathXY(
            point,
            viewport: currentEvaluation.viewport,
            canvasSize: canvasSize
        )
        guard targetMathXY.isFinite else { return }

        guard let (proposedState, changedKeys, driverVal) = buildProposedDragState(
            handle: handle,
            targetMathXY: targetMathXY,
            baseState: pendingPreviewState ?? confirmedState
        ) else {
            return
        }

        let previewOutcome = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: previewEvaluation ?? currentEvaluation,
            proposedState: proposedState,
            changedKeys: changedKeys,
            commitRevision: false
        )
        guard previewOutcome.accepted else {
            // 预览阶段遇退化/越界时直接保持上一有效预览帧，不发布坏状态
            return
        }

        pendingPreviewState = previewOutcome.committedState
        pendingPreviewChangedKeys.formUnion(changedKeys)
        previewEvaluation = previewOutcome.evaluation
        draggableHandles = previewOutcome.evaluation.draggableHandles

        let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: previewOutcome.evaluation)
        let msg = makeOutgoingMessage(
            type: .moveDriver,
            gestureID: gid,
            payload: GeometryBridgePayload(
                driverName: handle.driver,
                driverValue: driverVal,
                pointID: handle.id,
                xy: previewOutcome.evaluation.point(handle.id) ?? targetMathXY
            )
        )
        sendToWebView(msg, snapshot: snapshot)
        onPreviewUpdated?(previewOutcome.evaluation)
    }

    /// 抬手确认：经 Swift `GeometryEvaluator.applyTransition` 权威复核，通过则 `revision + 1` 提交单次撤销记录，失败回滚最后有效状态。
    public func endDrag() {
        guard isDragging, let handle = activeDragHandle else { return }
        let gid = activeGestureID
        let candidateState = pendingPreviewState ?? confirmedState
        let changedKeys = pendingPreviewChangedKeys.isEmpty ? nil : pendingPreviewChangedKeys

        activeGestureID = nil
        activeDragHandle = nil
        pendingPreviewState = nil
        pendingPreviewChangedKeys = []
        isDragging = false

        let hasActualChange = candidateState.drivers != confirmedState.drivers
            || candidateState.freePoints != confirmedState.freePoints
            || candidateState.branches != confirmedState.branches
        guard hasActualChange else {
            previewEvaluation = nil
            return
        }

        let commitOutcome = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: currentEvaluation,
            proposedState: candidateState,
            changedKeys: changedKeys,
            commitRevision: true
        )

        if commitOutcome.accepted {
            confirmedState = commitOutcome.committedState
            currentEvaluation = commitOutcome.evaluation
            previewEvaluation = nil
            draggableHandles = commitOutcome.evaluation.draggableHandles

            let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: currentEvaluation)
            let acceptMsg = makeOutgoingMessage(
                type: .accept,
                gestureID: gid,
                payload: GeometryBridgePayload(
                    state: confirmedState,
                    pointID: handle.id,
                    viewport: currentEvaluation.viewport,
                    revision: confirmedState.revision,
                    sourceTag: "endDragAccept"
                )
            )
            sendToWebView(acceptMsg, snapshot: snapshot)
            containerStateObserver?(isExplorationDiverged)
            onConfirmedStateChanged?(confirmedState, currentEvaluation)
        } else {
            rollbackToConfirmedState(gestureID: gid, error: commitOutcome.rejectionError)
        }
    }

    /// 手势被第二指打断、系统取消、旋转或切换工具时，立即取消未确认预览并回滚至最后确认状态。
    public func cancelDrag() {
        guard isDragging else { return }
        let gid = activeGestureID
        activeGestureID = nil
        activeDragHandle = nil
        pendingPreviewState = nil
        pendingPreviewChangedKeys = []
        isDragging = false
        rollbackToConfirmedState(gestureID: gid, error: nil)
    }

    /// 轻点对象反查与「问这个」。
    public func inspectObject(at point: CGPoint, in canvasSize: CGSize) {
        if let hitID = Self.inspectableObjectID(at: point, in: activeEvaluation, canvasSize: canvasSize) {
            setFocus(objectIDs: [hitID])
            onObjectInspected?(hitID)
        }
    }

    // MARK: 同版本 frameReady 快照截帧（供贴页与外接投屏，绝不产白图）

    /// 发送带当前修订号的 `requestSnapshot`，等待同 `instanceID` 同 `revision` 的 `frameReady` 后再截图；
    /// 超时或 WebView 不可用时安全回退至最后有效帧或 CoreGraphics 离线静态渲染图，绝不返回空白图。
    public func captureConfirmedSnapshot(
        targetSize: CGSize = CGSize(width: 440, height: 320),
        timeout: TimeInterval = 1.5
    ) async -> UIImage? {
        let clampedSize = CGSize(
            width: max(targetSize.width, 160),
            height: max(targetSize.height, 140)
        )
        guard let wv = webView, !isUsingStaticFallback else {
            return lastValidSnapshotImage ?? renderStaticFallbackImage(size: clampedSize, theme: theme)
        }

        let targetRevision = confirmedState.revision
        let currentInstance = instanceID

        // 先挂接同实例同版本 frameReady 等待器，再异步下发 requestSnapshot，杜绝竞态丢帧
        let readyInTime = await withCheckedContinuation { continuation in
            let waiterID = UUID()
            pendingFrameWaiters.append((waiterID, targetRevision, currentInstance, continuation))
            let reqMsg = makeOutgoingMessage(
                type: .requestSnapshot,
                payload: GeometryBridgePayload(
                    revision: targetRevision,
                    sourceTag: "snapshotRequest"
                )
            )
            sendToWebView(reqMsg, snapshot: nil)

            let ms = max(Int(max(timeout, 0.2) * 1000.0), 100)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(ms))
                self?.expireFrameWaiter(id: waiterID)
            }
        }

        if readyInTime, webView === wv, instanceID == currentInstance, wv.bounds.width >= 32, wv.bounds.height >= 32 {
            let snapConfig = WKSnapshotConfiguration()
            snapConfig.afterScreenUpdates = true
            if let captured = try? await wv.takeSnapshot(configuration: snapConfig),
               captured.size.width > 1,
               captured.size.height > 1 {
                lastValidSnapshotImage = captured
                return captured
            }
        }

        // 超时或截帧失败：优先返回有效旧帧，其次返回纯 CoreGraphics 静态矢量渲染结果
        return lastValidSnapshotImage ?? renderStaticFallbackImage(size: clampedSize, theme: theme)
    }

    /// 纯本地 CoreGraphics 静态几何光栅化兜底（零 WebKit 依赖，保证资源缺失或进程崩溃时永不白图）。
    public func renderStaticFallbackImage(
        size: CGSize = CGSize(width: 440, height: 320),
        theme: AIMathCardTheme? = nil
    ) -> UIImage {
        let effectiveTheme = theme ?? self.theme
        let renderSize = CGSize(width: max(size.width, 160), height: max(size.height, 140))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: renderSize, format: format)

        let eval = activeEvaluation
        let vp = eval.viewport
        let isDark = effectiveTheme == .dark
        let bgColor = isDark
            ? UIColor(red: 0.106, green: 0.118, blue: 0.145, alpha: 1.0)
            : UIColor.white
        let inkColor = isDark
            ? UIColor(red: 0.898, green: 0.906, blue: 0.922, alpha: 1.0)
            : UIColor(red: 0.122, green: 0.161, blue: 0.216, alpha: 1.0)
        let accentColor = isDark
            ? UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0)
            : UIColor(red: 0.118, green: 0.471, blue: 1.0, alpha: 1.0)
        let auxColor = UIColor(red: 0.851, green: 0.467, blue: 0.024, alpha: 1.0)
        let subtleDashColor = isDark ? UIColor.systemGray2 : UIColor.systemGray3

        let pad: CGFloat = 20.0
        let drawSize = CGSize(width: max(renderSize.width - pad * 2, 40), height: max(renderSize.height - pad * 2, 40))
        func mapPt(_ pt: GeometryPoint2D) -> CGPoint {
            let p = Self.mathXYToScreenPoint(pt, viewport: vp, canvasSize: drawSize)
            return CGPoint(x: p.x + pad, y: p.y + pad)
        }
        let scale = CGFloat(min(Double(drawSize.width) / max(vp.width, 1e-6), Double(drawSize.height) / max(vp.height, 1e-6)))

        return renderer.image { ctx in
            let cg = ctx.cgContext
            bgColor.setFill()
            cg.fill(CGRect(origin: .zero, size: renderSize))

            // 1. 多边形
            for obj in eval.orderedObjects where obj.isVisible {
                if case .polygon(let verts) = obj.value, verts.count >= 3 {
                    cg.beginPath()
                    let first = mapPt(verts[0])
                    cg.move(to: first)
                    for v in verts.dropFirst() {
                        cg.addLine(to: mapPt(v))
                    }
                    cg.closePath()
                    accentColor.withAlphaComponent(0.08).setFill()
                    accentColor.setStroke()
                    cg.setLineWidth(1.5)
                    cg.drawPath(using: .fillStroke)
                }
            }

            // 2. 圆与弧
            for obj in eval.orderedObjects where obj.isVisible {
                switch obj.value {
                case .circle(let circ):
                    let c = mapPt(circ.center)
                    let r = CGFloat(circ.radius) * scale
                    inkColor.setStroke()
                    cg.setLineWidth(1.8)
                    cg.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                case .arc(let arc):
                    let c = mapPt(arc.center)
                    let r = CGFloat(arc.radius) * scale
                    accentColor.setStroke()
                    cg.setLineWidth(2.0)
                    cg.beginPath()
                    cg.addArc(
                        center: c,
                        radius: r,
                        startAngle: CGFloat(-arc.startAngle),
                        endAngle: CGFloat(-(arc.startAngle + arc.sweepAngle)),
                        clockwise: arc.isCounterClockwise
                    )
                    cg.strokePath()
                default:
                    break
                }
            }

            // 3. 垂足延长虚线
            for obj in eval.orderedObjects where obj.isVisible {
                if case .point(_, let footInfo) = obj.value,
                   let footInfo, footInfo.isOnExtension, footInfo.showExtensionDashed,
                   let anchor = footInfo.extensionAnchor {
                    cg.saveGState()
                    subtleDashColor.setStroke()
                    cg.setLineWidth(1.5)
                    cg.setLineDash(phase: 0, lengths: [5, 4])
                    cg.move(to: mapPt(anchor))
                    cg.addLine(to: mapPt(footInfo.foot))
                    cg.strokePath()
                    cg.restoreGState()
                }
            }

            // 4. 直线 / 线段 / 射线
            for obj in eval.orderedObjects where obj.isVisible {
                if case .line(let line) = obj.value, let s = line.clippedStart, let e = line.clippedEnd {
                    cg.saveGState()
                    let stroke = (obj.revealAt != nil) ? auxColor : inkColor
                    stroke.setStroke()
                    cg.setLineWidth(CGFloat(obj.style?.strokeWidth ?? 1.9))
                    cg.setLineCap(.round)
                    if obj.style?.dashed ?? (obj.revealAt != nil) {
                        cg.setLineDash(phase: 0, lengths: [6, 4])
                    }
                    cg.move(to: mapPt(s))
                    cg.addLine(to: mapPt(e))
                    cg.strokePath()
                    cg.restoreGState()
                }
            }

            // 5. 角弧与角度值
            let angleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: accentColor
            ]
            for obj in eval.orderedObjects where obj.isVisible {
                if case .angle(let ang) = obj.value {
                    let v = mapPt(ang.vertex)
                    let rPx: CGFloat = 20.0
                    accentColor.setStroke()
                    cg.setLineWidth(1.6)
                    cg.beginPath()
                    cg.addArc(
                        center: v,
                        radius: rPx,
                        startAngle: CGFloat(-ang.startAngle),
                        endAngle: CGFloat(-(ang.startAngle + ang.sweepAngle)),
                        clockwise: ang.sweepAngle >= 0
                    )
                    cg.strokePath()
                    let midA = ang.startAngle + ang.sweepAngle * 0.5
                    let labelStr = abs(ang.degrees - ang.degrees.rounded()) < 0.05
                        ? "\(Int(ang.degrees.rounded()))°"
                        : String(format: "%.1f°", ang.degrees)
                    let textSize = (labelStr as NSString).size(withAttributes: angleAttrs)
                    let tx = v.x + (rPx + 14) * CGFloat(cos(midA)) - textSize.width * 0.5
                    let ty = v.y - (rPx + 14) * CGFloat(sin(midA)) - textSize.height * 0.5
                    (labelStr as NSString).draw(at: CGPoint(x: tx, y: ty), withAttributes: angleAttrs)
                }
            }

            // 6. 点与外移点名标签
            let centerScreen = mapPt(vp.center)
            let pointAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: inkColor
            ]
            let draggableIDs = Set(eval.draggableHandles.map(\.id))
            for obj in eval.orderedObjects where obj.isVisible {
                if case .point(let pt, _) = obj.value {
                    let p = mapPt(pt)
                    let isDrag = draggableIDs.contains(obj.id)
                    let r: CGFloat = isDrag ? 4.5 : 3.4
                    (isDrag ? accentColor : inkColor).setFill()
                    bgColor.setStroke()
                    cg.setLineWidth(1.4)
                    let dotRect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                    cg.fillEllipse(in: dotRect)
                    cg.strokeEllipse(in: dotRect)

                    if obj.style?.showLabel != false && !obj.label.isEmpty {
                        let dx = p.x - centerScreen.x
                        let dy = p.y - centerScreen.y
                        let len = hypot(dx, dy)
                        let ox = len > 1e-3 ? (dx / len) * 14.0 : 10.0
                        let oy = len > 1e-3 ? (dy / len) * 14.0 : -12.0
                        let textSize = (obj.label as NSString).size(withAttributes: pointAttrs)
                        let lx = min(max(p.x + ox - textSize.width * 0.5, 4), renderSize.width - textSize.width - 4)
                        let ly = min(max(p.y + oy - textSize.height * 0.5, 4), renderSize.height - textSize.height - 4)
                        (obj.label as NSString).draw(at: CGPoint(x: lx, y: ly), withAttributes: pointAttrs)
                    }
                }
            }
        }
    }

    // MARK: WKScriptMessageHandler（严格校验来源 WebView、主框架与协议信封）

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.sharedMessageHandlerName else { return }
        guard let activeWebView = webView, message.webView === activeWebView else { return }
        guard message.frameInfo.isMainFrame else { return }

        guard let parsed = Self.parseAndValidateBridgeMessage(
            body: message.body,
            expectedCardID: cardID,
            expectedInstanceID: instanceID,
            expectedSceneID: spec.sceneID,
            currentRevision: confirmedState.revision,
            lastAcceptedSeq: lastInboundSeq
        ) else {
            return
        }
        lastInboundSeq = parsed.seq
        handleValidatedInboundMessage(parsed)
    }

    // MARK: WKNavigationDelegate（严格阻断外网导航 + WebContent 进程崩溃自动恢复）

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard webView === self.webView else {
            decisionHandler(.cancel)
            return
        }
        guard navigationAction.targetFrame?.isMainFrame == true else {
            decisionHandler(.cancel)
            return
        }
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        if url.isFileURL,
           let resourceRoot = attachedBundle.resourceURL?.standardizedFileURL.path {
            let targetPath = url.standardizedFileURL.path
            if targetPath == resourceRoot || targetPath.hasPrefix(resourceRoot + "/") {
                decisionHandler(.allow)
                return
            }
        }
        // 一律拦截任何外部 http/https 或越权文件导航
        decisionHandler(.cancel)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        cancelDrag()
        cancelAllFrameWaiters(succeeded: false)

        processRecoveryAttempts += 1
        if processRecoveryAttempts > maxProcessRecoveryAttempts {
            setStaticFallback(true)
            return
        }

        // 用全新 instanceID 与最后确认的权威 GeometryState 重建画板
        instanceID = UUID().uuidString
        lastInboundSeq = 0
        isReady = false
        lastFrameReadyRevision = -1
        let html = GeometryRuntimeTemplate.renderStandaloneHTML(
            evaluation: currentEvaluation,
            title: spec.title ?? "动态二维几何",
            assetPaths: Self.makeBundledAssetPaths(),
            theme: theme,
            cardID: cardID,
            instanceID: instanceID
        )
        webView.loadHTMLString(html, baseURL: attachedBundle.resourceURL)
    }

    // MARK: 内部处理辅助

    private func handleValidatedInboundMessage(_ msg: GeometryBridgeMessage) {
        switch msg.type {
        case .ready:
            isReady = true
            processRecoveryAttempts = 0
            if msg.payload?.sourceTag == "staticFallback" {
                setStaticFallback(true)
            } else {
                setStaticFallback(false)
            }
            if let handles = msg.payload?.draggableHandles, !handles.isEmpty {
                draggableHandles = handles
            }
            onReady?(currentEvaluation)

        case .layoutChanged:
            if let handles = msg.payload?.draggableHandles {
                draggableHandles = handles
            }
            let vp = msg.payload?.viewport ?? currentEvaluation.viewport
            onLayoutChanged?(draggableHandles, vp)

        case .frameReady:
            let rev = msg.payload?.revision ?? msg.baseRevision
            lastFrameReadyRevision = max(lastFrameReadyRevision, rev)
            resolveFrameWaiters(revision: rev, receivedInstanceID: msg.instanceID)
            onFrameReady?(rev, msg.instanceID)

        case .pointTapped:
            if let pid = msg.payload?.pointID {
                onObjectInspected?(pid)
            }

        case .geometryStateChanged:
            if let proposed = msg.payload?.state {
                let outcome = GeometryEvaluator.applyTransition(
                    spec: spec,
                    lastValidResult: currentEvaluation,
                    proposedState: proposed,
                    commitRevision: true
                )
                if outcome.accepted {
                    confirmedState = outcome.committedState
                    currentEvaluation = outcome.evaluation
                    draggableHandles = outcome.evaluation.draggableHandles
                    onConfirmedStateChanged?(confirmedState, currentEvaluation)
                } else {
                    rollbackToConfirmedState(gestureID: msg.gestureID, error: outcome.rejectionError)
                }
            }

        case .preview, .error:
            break

        default:
            break
        }
    }

    private func rollbackToConfirmedState(gestureID: String?, error: GeometryValidationError?) {
        previewEvaluation = nil
        draggableHandles = currentEvaluation.draggableHandles
        let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: currentEvaluation)
        let rollbackMsg = makeOutgoingMessage(
            type: .rollback,
            gestureID: gestureID,
            payload: GeometryBridgePayload(
                state: confirmedState,
                viewport: currentEvaluation.viewport,
                revision: confirmedState.revision,
                sourceTag: "nativeRollback",
                errorCode: error?.errorCode,
                errorMessage: error?.localizedDescription
            )
        )
        sendToWebView(rollbackMsg, snapshot: snapshot)
        containerStateObserver?(isExplorationDiverged)
        onDragCancelledOrRolledBack?(error)
    }

    private func setStaticFallback(_ enabled: Bool) {
        guard isUsingStaticFallback != enabled else { return }
        isUsingStaticFallback = enabled
        containerFallbackObserver?(enabled)
        onFallbackStateChanged?(enabled)
    }

    private func makeOutgoingMessage(
        type: GeometryBridgeMessageType,
        gestureID: String? = nil,
        payload: GeometryBridgePayload? = nil
    ) -> GeometryBridgeMessage {
        outgoingSeq += 1
        return GeometryBridgeMessage(
            schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
            cardID: cardID,
            instanceID: instanceID,
            sceneID: spec.sceneID,
            baseRevision: confirmedState.revision,
            type: type,
            seq: outgoingSeq,
            gestureID: gestureID,
            payload: payload
        )
    }

    /// 严格通过参数化 `callAsyncJavaScript` 下发结构化消息（零字符串拼接、零代码注入）。
    private func sendToWebView(
        _ message: GeometryBridgeMessage,
        snapshot: GeometryRuntimeTemplate.RenderSnapshot?
    ) {
        guard let wv = webView else { return }
        guard let msgData = try? JSONEncoder().encode(message),
              var msgDict = (try? JSONSerialization.jsonObject(with: msgData)) as? [String: Any] else {
            return
        }
        if let snapshot,
           let snapData = try? JSONEncoder().encode(snapshot),
           let snapObj = try? JSONSerialization.jsonObject(with: snapData) {
            var payloadDict = (msgDict["payload"] as? [String: Any]) ?? [:]
            payloadDict["snapshot"] = snapObj
            msgDict["payload"] = payloadDict
        }

        let jsBody = "return (typeof window.__inkBridgeGeometryReceive === 'function') ? window.__inkBridgeGeometryReceive(message) : false;"
        wv.callAsyncJavaScript(jsBody, arguments: ["message": msgDict], in: nil, in: .page) { _ in }
    }

    private func resolveFrameWaiters(revision: Int, receivedInstanceID: String) {
        var remaining: [(id: UUID, minRevision: Int, instanceID: String, continuation: CheckedContinuation<Bool, Never>)] = []
        for waiter in pendingFrameWaiters {
            if waiter.instanceID == receivedInstanceID && revision >= waiter.minRevision {
                waiter.continuation.resume(returning: true)
            } else {
                remaining.append(waiter)
            }
        }
        pendingFrameWaiters = remaining
    }

    private func expireFrameWaiter(id: UUID) {
        guard let idx = pendingFrameWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = pendingFrameWaiters.remove(at: idx)
        waiter.continuation.resume(returning: false)
    }

    private func cancelAllFrameWaiters(succeeded: Bool) {
        let current = pendingFrameWaiters
        pendingFrameWaiters = []
        for waiter in current {
            waiter.continuation.resume(returning: succeeded)
        }
    }

    /// 将手指拖动的目标数学坐标映射为对应对象的权威驱动值或自由点候选状态。
    private func buildProposedDragState(
        handle: GeometryDraggableHandle,
        targetMathXY: GeometryPoint2D,
        baseState: GeometryState
    ) -> (GeometryState, Set<String>, Double?)? {
        guard let objSpec = spec.objects.first(where: { $0.id == handle.id }) else {
            return nil
        }
        var next = baseState
        let eval = previewEvaluation ?? currentEvaluation

        switch objSpec.kind {
        case .freePoint:
            var pt = targetMathXY
            if let limX = spec.limits["\(objSpec.id).x"] { pt.x = limX.clamp(pt.x) }
            if let limY = spec.limits["\(objSpec.id).y"] { pt.y = limY.clamp(pt.y) }
            next.freePoints[objSpec.id] = pt
            return (next, [objSpec.id], nil)

        case .equidistantPoint:
            if next.isExplorationMode {
                next.freePoints[objSpec.id] = targetMathXY
                return (next, [objSpec.id], nil)
            }
            guard objSpec.parents.count == 2,
                  let pB = eval.point(objSpec.parents[0]),
                  let pC = eval.point(objSpec.parents[1]),
                  let driver = objSpec.driver else { return nil }
            let baseVec = pC - pB
            let baseLen = baseVec.length
            guard baseLen > 1e-6 else { return nil }
            let mid = GeometryPoint2D(x: (pB.x + pC.x) * 0.5, y: (pB.y + pC.y) * 0.5)
            let branchName = next.branches[objSpec.id] ?? objSpec.branch ?? next.branches["default"] ?? "aboveBC"
            let sign: Double = (branchName.lowercased().contains("below") || branchName.lowercased() == "negative") ? -1.0 : 1.0
            let normal = GeometryPoint2D(x: (-baseVec.y / baseLen) * sign, y: (baseVec.x / baseLen) * sign)
            var h = (targetMathXY - mid).dot(normal)
            if let limit = spec.limits[driver] {
                h = limit.clamp(h)
            }
            next.drivers[driver] = h
            return (next, [driver, objSpec.id], h)

        case .pointOnLine, .pointOnSegment:
            guard let (p1, p2) = endpointsForLineParent(objSpec.parents, in: eval) else { return nil }
            let v = p2 - p1
            let denom = v.lengthSquared
            guard denom > 1e-9 else { return nil }
            var t = (targetMathXY - p1).dot(v) / denom
            if objSpec.kind == .pointOnSegment {
                t = min(max(t, 0.0), 1.0)
            }
            if let driver = objSpec.driver {
                if let limit = spec.limits[driver] { t = limit.clamp(t) }
                next.drivers[driver] = t
                return (next, [driver, objSpec.id], t)
            } else {
                next.freePoints[objSpec.id] = p1 + v * t
                return (next, [objSpec.id], nil)
            }

        case .pointOnCircle:
            guard let firstParent = objSpec.parents.first else { return nil }
            let center: GeometryPoint2D
            if case .circle(let circ) = eval.objects[firstParent]?.value {
                center = circ.center
            } else if case .arc(let arc) = eval.objects[firstParent]?.value {
                center = arc.center
            } else if let cPt = eval.point(firstParent) {
                center = cPt
            } else {
                return nil
            }
            let diff = targetMathXY - center
            guard diff.length > 1e-6 else { return nil }
            let rad = atan2(diff.y, diff.x)
            if let driver = objSpec.driver {
                let isDeg = (spec.limits[driver]?.unit?.lowercased() == "deg")
                    || (spec.limits[driver]?.unit == "°")
                    || driver.lowercased().contains("deg")
                    || driver.lowercased().contains("angle")
                var val = isDeg ? (rad * 180.0 / Double.pi) : rad
                if isDeg && val < 0 { val += 360.0 }
                if let limit = spec.limits[driver] { val = limit.clamp(val) }
                next.drivers[driver] = val
                return (next, [driver, objSpec.id], val)
            } else {
                next.freePoints[objSpec.id] = targetMathXY
                return (next, [objSpec.id], nil)
            }

        default:
            return nil
        }
    }

    private func endpointsForLineParent(
        _ parents: [String],
        in eval: GeometryEvaluationResult
    ) -> (GeometryPoint2D, GeometryPoint2D)? {
        if parents.count == 2, let p1 = eval.point(parents[0]), let p2 = eval.point(parents[1]) {
            return (p1, p2)
        }
        if parents.count == 1, case .line(let l) = eval.objects[parents[0]]?.value {
            return (l.startPoint, l.endPoint)
        }
        return nil
    }

    private static func distanceFromPointToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }
}

// MARK: - 原生透明手势与 Apple Pencil 仲裁覆盖层

/// 仅接管单指（`.direct`）命中已登记控制点或检视对象的手势层：
/// - 默认批注锁定态全透传；
/// - 解锁后 **Apple Pencil (`.pencil`) 永远透传给墨页手写**；
/// - 第二指介入、取消或旋转时立即撤销未确认预览并交还双指缩放/宿主手势。
@MainActor
public final class LessonGeometryTouchOverlayView: UIView {
    public weak var coordinator: LessonGeometryBridgeCoordinator?
    public var isInteractionUnlocked: Bool = false

    private var trackedTouch: UITouch?
    private var activeHandle: GeometryDraggableHandle?
    private var touchDownPoint: CGPoint = .zero
    private var didMoveBeyondTapSlop: Bool = false

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 精确路由触摸归属：锁定态、Apple Pencil、多指缩放及图外空白区域均直接返回 `nil` 透传给宿主。
    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isInteractionUnlocked,
              let coordinator,
              bounds.contains(point) else {
            return nil
        }

        if let touches = event?.allTouches {
            // Apple Pencil 永远优先放行给墨页 PencilKit 手写
            if touches.contains(where: { $0.type == .pencil }) {
                return nil
            }
            // 多指进入时绝不拦截，交还宿主处理双指缩放/平移
            if touches.count > 1 {
                if coordinator.isDragging {
                    coordinator.cancelDrag()
                }
                return nil
            }
        }

        if coordinator.isDragging {
            return self
        }

        // 仅当命中可拖句柄或可检视几何对象（点/角/边）时才捕获单指
        if LessonGeometryBridgeCoordinator.isPointOnDraggableHandle(
            point,
            handles: coordinator.draggableHandles,
            fallbackViewport: coordinator.activeEvaluation.viewport,
            canvasSize: bounds.size
        ) != nil {
            return self
        }

        if LessonGeometryBridgeCoordinator.inspectableObjectID(
            at: point,
            in: coordinator.activeEvaluation,
            canvasSize: bounds.size
        ) != nil {
            return self
        }

        return nil
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isInteractionUnlocked, let coordinator else { return }

        // 二次保险：发现 Pencil 或多指立刻取消未确认预览并放弃跟踪
        let allTouches = event?.allTouches ?? touches
        if allTouches.contains(where: { $0.type == .pencil }) || allTouches.count > 1 || trackedTouch != nil {
            abortActiveGesture()
            return
        }

        guard let touch = touches.first, touch.type == .direct else { return }
        let pt = touch.location(in: self)
        trackedTouch = touch
        touchDownPoint = pt
        didMoveBeyondTapSlop = false

        if let handle = LessonGeometryBridgeCoordinator.isPointOnDraggableHandle(
            pt,
            handles: coordinator.draggableHandles,
            fallbackViewport: coordinator.activeEvaluation.viewport,
            canvasSize: bounds.size
        ) {
            activeHandle = handle
            coordinator.beginDrag(handle: handle)
        } else {
            activeHandle = nil
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let coordinator, let tracked = trackedTouch else { return }
        if let all = event?.allTouches, all.count > 1 || all.contains(where: { $0.type == .pencil }) {
            abortActiveGesture()
            return
        }
        guard touches.contains(tracked) else { return }

        let pt = tracked.location(in: self)
        if hypot(pt.x - touchDownPoint.x, pt.y - touchDownPoint.y) > 6.0 {
            didMoveBeyondTapSlop = true
        }
        if activeHandle != nil {
            // 拖出画板过大边界时安全取消，防止误操作
            if !bounds.insetBy(dx: -36, dy: -36).contains(pt) {
                abortActiveGesture()
                return
            }
            coordinator.moveDrag(toViewportPoint: pt, in: bounds.size)
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let coordinator, let tracked = trackedTouch, touches.contains(tracked) else { return }
        let endPt = tracked.location(in: self)
        let hadHandle = activeHandle != nil
        let wasTap = !didMoveBeyondTapSlop
        trackedTouch = nil
        activeHandle = nil

        if hadHandle {
            if wasTap, let tappedID = LessonGeometryBridgeCoordinator.inspectableObjectID(
                at: endPt,
                in: coordinator.activeEvaluation,
                canvasSize: bounds.size
            ) {
                coordinator.cancelDrag()
                coordinator.onObjectInspected?(tappedID)
            } else {
                coordinator.endDrag()
            }
        } else if wasTap {
            coordinator.inspectObject(at: endPt, in: bounds.size)
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        abortActiveGesture()
    }

    private func abortActiveGesture() {
        trackedTouch = nil
        activeHandle = nil
        didMoveBeyondTapSlop = false
        coordinator?.cancelDrag()
    }
}

// MARK: - 容器视图（WebView + 静态离线兜底 + 透明原生手势仲裁层）

@MainActor
public final class LessonGeometryContainerView: UIView {
    public let coordinator: LessonGeometryBridgeCoordinator
    public let webView: WKWebView
    public let staticFallbackImageView: UIImageView
    public let touchOverlayView: LessonGeometryTouchOverlayView
    private var lastReportedSize: CGSize = .zero

    public init(
        coordinator: LessonGeometryBridgeCoordinator,
        theme: AIMathCardTheme = .light,
        bundle: Bundle = .main
    ) {
        self.coordinator = coordinator
        self.webView = coordinator.makeConfiguredWebView(frame: .zero)
        self.staticFallbackImageView = UIImageView()
        self.touchOverlayView = LessonGeometryTouchOverlayView()
        super.init(frame: .zero)

        backgroundColor = .clear
        clipsToBounds = true

        staticFallbackImageView.contentMode = .scaleAspectFit
        staticFallbackImageView.isUserInteractionEnabled = false
        staticFallbackImageView.isHidden = true

        touchOverlayView.coordinator = coordinator

        addSubview(staticFallbackImageView)
        addSubview(webView)
        addSubview(touchOverlayView)

        coordinator.containerFallbackObserver = { [weak self] isFallback in
            self?.refreshFallbackVisibility(isFallback: isFallback)
        }

        coordinator.attach(webView: webView, theme: theme, bundle: bundle)
        refreshFallbackVisibility(isFallback: coordinator.isUsingStaticFallback)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        staticFallbackImageView.frame = bounds
        webView.frame = bounds
        touchOverlayView.frame = bounds

        if bounds.width >= 32,
           bounds.height >= 32,
           abs(bounds.width - lastReportedSize.width) >= 1.5 || abs(bounds.height - lastReportedSize.height) >= 1.5 {
            lastReportedSize = bounds.size
            coordinator.commitResize(size: bounds.size)
            if coordinator.isUsingStaticFallback {
                staticFallbackImageView.image = coordinator.renderStaticFallbackImage(size: bounds.size)
            }
        }
    }

    public func refreshFallbackVisibility(isFallback: Bool) {
        staticFallbackImageView.isHidden = !isFallback
        webView.isHidden = isFallback
        if isFallback {
            let sz = bounds.width >= 32 && bounds.height >= 32 ? bounds.size : CGSize(width: 420, height: 300)
            staticFallbackImageView.image = coordinator.renderStaticFallbackImage(size: sz)
        }
    }
}

// MARK: - SwiftUI 交互几何视图封装（含原题 / 探索双状态与一键复位）

/// 供浮卡、贴页卡、讲题板与外接演示统一嵌入的动态二维几何视图。
public struct LessonGeometryInteractiveView: View {
    public let coordinator: LessonGeometryBridgeCoordinator
    public var theme: AIMathCardTheme
    public var isInteractionUnlocked: Bool
    public var showExplorationBar: Bool

    @State private var isDiverged: Bool = false

    public init(
        coordinator: LessonGeometryBridgeCoordinator,
        theme: AIMathCardTheme = .light,
        isInteractionUnlocked: Bool = false,
        showExplorationBar: Bool = true
    ) {
        self.coordinator = coordinator
        self.theme = theme
        self.isInteractionUnlocked = isInteractionUnlocked
        self.showExplorationBar = showExplorationBar
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            LessonGeometryContainerRepresentable(
                coordinator: coordinator,
                theme: theme,
                isInteractionUnlocked: isInteractionUnlocked,
                onStateIndicatorRefresh: { diverged in
                    isDiverged = diverged
                }
            )

            if showExplorationBar && isDiverged {
                HStack(spacing: 6) {
                    Text(coordinator.activeEvaluation.invalidatedGivenIDs.isEmpty ? "探索态" : "探索观察值")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Button("回到原题") {
                        coordinator.resetToOriginal()
                        isDiverged = coordinator.isExplorationDiverged
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(8)
            }
        }
        .onAppear {
            isDiverged = coordinator.isExplorationDiverged
        }
    }
}

private struct LessonGeometryContainerRepresentable: UIViewRepresentable {
    let coordinator: LessonGeometryBridgeCoordinator
    let theme: AIMathCardTheme
    let isInteractionUnlocked: Bool
    let onStateIndicatorRefresh: (Bool) -> Void

    func makeUIView(context: Context) -> LessonGeometryContainerView {
        let view = LessonGeometryContainerView(coordinator: coordinator, theme: theme)
        view.touchOverlayView.isInteractionUnlocked = isInteractionUnlocked
        coordinator.setInteractionUnlocked(isInteractionUnlocked)
        coordinator.containerStateObserver = { diverged in
            onStateIndicatorRefresh(diverged)
        }
        return view
    }

    func updateUIView(_ uiView: LessonGeometryContainerView, context: Context) {
        uiView.touchOverlayView.isInteractionUnlocked = isInteractionUnlocked
        if coordinator.isInteractionUnlocked != isInteractionUnlocked {
            coordinator.setInteractionUnlocked(isInteractionUnlocked)
        }
        uiView.refreshFallbackVisibility(isFallback: coordinator.isUsingStaticFallback)
    }

    static func dismantleUIView(_ uiView: LessonGeometryContainerView, coordinator: ()) {
        uiView.coordinator.detach()
    }
}
