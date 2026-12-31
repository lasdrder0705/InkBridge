import CoreGraphics
import Foundation
import InkBridgeKit
import UIKit

// MARK: - 激光笔轨迹只读广播总线（零侵入连通纸张端 LaserTrailView 与 HTML 端 NotabilityOverlayView）

/// 轻量只读激光笔事件载荷。
struct LaserTrajectoryPacket {
    weak var sourceView: UIView?
    let points: [CGPoint]
    let viewportBounds: CGRect
    let isEnded: Bool
    let timestamp: CFTimeInterval
}

/// 全局只读激光轨迹总线：任何启用了实时语音看屏的编辑器按需订阅，按 `window` / 视图子树归属精准过滤，
/// 彻底避免多窗口串扰，也无需侵入修改 `PageStack.swift` 或 `HTMLCoursewareWorkspace.swift`。
@MainActor
final class LaserTrajectoryBus {
    static let shared = LaserTrajectoryBus()

    private var subscribers: [UUID: (LaserTrajectoryPacket) -> Void] = [:]

    @discardableResult
    func subscribe(_ handler: @escaping (LaserTrajectoryPacket) -> Void) -> UUID {
        let id = UUID()
        subscribers[id] = handler
        return id
    }

    func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func publish(sourceView: UIView, points: [CGPoint], viewportBounds: CGRect, isEnded: Bool) {
        guard !subscribers.isEmpty, !points.isEmpty else { return }
        let packet = LaserTrajectoryPacket(
            sourceView: sourceView,
            points: points,
            viewportBounds: viewportBounds,
            isEnded: isEnded,
            timestamp: CACurrentMediaTime()
        )
        for handler in Array(subscribers.values) {
            handler(packet)
        }
    }
}

// MARK: - 激光笔圈选 + 画面截屏融合引擎（场景 B 核心视觉定位组件）

/// 将「激光笔实时圈选/点指轨迹」与「当前视口纯画布截屏」及「结构化 DOM/OCR 上下文」融合为紧凑高清 JPEG 关键帧：
/// - 复用 OwlLuna 现成 `LoopRecognizer.outline(_:)` 与 `ShapeRecognizer.bounds(of:)` 区分画圈 / 下划线 / 单点指代；
/// - 自动探测激光圈旁的空白落笔区（优先右侧 → 下方 → 上方 → 左侧），在发给 AI 的离屏副本图上叠绘红框与推荐落笔蓝框；
/// - 绝不在真实屏幕画面留下任何额外 UI 污迹。
@MainActor
final class LaserVisionFusionCoordinator {

    /// 最近一次有效的激光笔圈选快照（保留 12 秒供用户口述「这里写个…」时锚定）。
    struct LaserAnchorSnapshot: Sendable {
        let gestureKind: RealtimeLaserContextMetadata.GestureKind
        let pointsInViewport: [CGPoint]
        let laserBoxInViewport: CGRect
        let suggestedWriteZoneInViewport: CGRect
        let viewportBounds: CGRect
        let capturedAt: Date
        let isBlankTarget: Bool
        let recommendedAnchorMode: RealtimeAnchorMode
        let rectOverlapRatio: CGFloat
        let pixelNonBlankRatio: CGFloat?

        var isFresh: Bool { Date().timeIntervalSince(capturedAt) <= 12.0 }
    }

    /// 供后台线程离屏生成「0..1000 坐标标尺网格图」的线程安全快照输入（主线程 0ms 打包，后台零阻塞编码）。
    struct DirectorGridRenderInput: @unchecked Sendable {
        let baseCGImage: CGImage?
        let fallbackJPEGData: Data?
        let pageLandmarks: [RealtimePageLandmark]
        let activeStickyNotes: [RealtimeActiveStickyNoteSummary]
        let laserBox: RealtimeNormRect?
        let laserPoints: [RealtimeNormPoint]
        let recentAIFigureBox: RealtimeNormRect?
        let committedAIItems: [RealtimeCommittedAIItemPromptSummary]
        let blankSlots: [RealtimeBlankSlot]
    }

    private struct OffscreenFrameArtifacts: @unchecked Sendable {
        let cachedRaw768: CGImage?
        let annotatedJPEG: Data?
        let refreshedAnchor: LaserAnchorSnapshot?
    }

    private(set) var latestLaserAnchor: LaserAnchorSnapshot?
    private var lastFramePushTime: CFTimeInterval = 0
    private var busToken: UUID?
    private var cachedFrame: RealtimeVisualFrame?
    private var cachedRawCGImage: CGImage?
    private var cachedFrameAt: CFTimeInterval = 0
    private var cachedFrameSceneKey: String?
    private var cachedFrameGeometrySignature: String?
    private var cachedCanvasGeometry: String?
    private var cachedStickyNotesSignature: String?
    private var cachedCommittedItemsSignature: String?
    private var cacheVersion = 0
    private var anchorGeometrySignature: String?
    private var isWarmingCache = false
    private var isCapturingFrame = false
    private var pendingLaserCaptureTask: Task<Void, Never>?
    private var pendingLaserRecaptureAfterInFlight = false
    private static let laserEndCaptureDebounceMs: UInt64 = 380

    /// 供宿主注入的纯画布异步截屏闭包（返回视口原始 `UIImage`，严禁在实时语音期间调用 `drawHierarchy` 引发闪屏）。
    var viewportBoundsProvider: (@MainActor () -> CGRect?)?
    var canvasGeometryProvider: (@MainActor (CGRect) -> String?)?
    var captureViewportImage: (@MainActor () async -> UIImage?)?
    /// 供宿主注入的当前页码/章节键（如 `"page:2"` 或 `"slide:3"`）。
    var currentSceneKeyProvider: (@MainActor () -> String?)?
    /// 供宿主注入的 0ms 视口滚动/缩放几何签名（同页滚动或捏合缩放后立即失效旧截图缓存，防止看旧图画偏）。
    var viewportGeometrySignatureProvider: (@MainActor () -> String?)?
    /// 供宿主注入的轻量结构化上下文摘要（零 OCR，毫秒级返回交互控件坐标或页信息）。
    var structuredContextProvider: (@MainActor () async -> String?)?
    /// 供宿主注入的当前页面已占用矩形集合（HTML DOM 正文/配图/滑块 + 近期 AI 笔迹），用于判断激光圈内是否空白。
    var occupiedRectsProvider: (@MainActor () -> [CGRect])?
    /// 供宿主注入的安全可视内容区计算闭包（如 HTML 钳制 `y <= 0.84` 防盖住底部导航按钮）。
    var safeContentBoundsProvider: (@MainActor (CGRect) -> CGRect)?
    /// 供宿主注入的最新口述意图（用于辅助识别「圈里/这里/这块」等圈内书写意图）。
    var latestUtteranceHintProvider: (@MainActor () -> String?)?
    /// 供宿主注入最近一轮 AI 绘制的图形记忆（如 `last_ai_figure_box_1000`），供跨轮补画坐标轴/渐近线/焦点时精准对齐。
    var recentAIFigureContextProvider: (@MainActor () -> RecentAIFigureMemory?)?
    /// 供宿主注入当前页面已有的可揭开便签摘要（`active_sticky_notes`），供模型跨轮续写、揭开或盖回便签。
    var activeStickyNotesProvider: (@MainActor () -> [RealtimeActiveStickyNoteSummary])?
    /// 供宿主注入当前视口可见的已落墨 AI 对象台账摘要（`committed_ai_items`，含短 ID `AI1..AIn` 与实时视口坐标）。
    var committedAIItemsProvider: (@MainActor (CGRect) -> [RealtimeCommittedAIItemPromptSummary])?
    /// 供宿主注入当前视口可见的精确填空槽位（`blank_slots`，含每空独立 `bbox_1000` 与 `baseline_y_1000`）。
    var blankSlotsProvider: (@MainActor (CGRect) -> [RealtimeBlankSlot])?
    /// 过滤激光事件是否属于当前编辑器窗口/视图。
    var ownsLaserSourceView: (@MainActor (UIView) -> Bool)?
    /// 当激光笔触发高优先级视觉帧合成完成后回调。
    var onFusedFrameReady: (@MainActor (RealtimeVisualFrame) -> Void)?

    func startObservingLaser() {
        stopObservingLaser()
        busToken = LaserTrajectoryBus.shared.subscribe { [weak self] packet in
            self?.handleLaserPacket(packet)
        }
    }

    func stopObservingLaser() {
        pendingLaserCaptureTask?.cancel()
        pendingLaserCaptureTask = nil
        pendingLaserRecaptureAfterInFlight = false
        if let token = busToken {
            LaserTrajectoryBus.shared.unsubscribe(token)
            busToken = nil
        }
    }

    func clearAnchor() {
        pendingLaserCaptureTask?.cancel()
        pendingLaserCaptureTask = nil
        pendingLaserRecaptureAfterInFlight = false
        latestLaserAnchor = nil
    }

    /// 当用户用激光笔圈出写偏的旧笔迹并已完成一轮纠偏/挪动后，立即消费并清除旧红圈，防止 12 秒内连续锁死后续轮次。
    func consumeLatestAnchorAfterCorrection() {
        guard latestLaserAnchor != nil else { return }
        clearAnchor()
        invalidateCachedFrame()
    }

    /// 当用户开口说出「写在这里/圈里」等指令时，结合最新口述意图与页面占用区即时重评现有激光圈策略。
    func reEvaluateLatestAnchor(withUtterance utterance: String) {
        if anchorGeometrySignature != viewportGeometrySignatureProvider?() { clearAnchor() }
        guard let current = latestLaserAnchor, current.isFresh else { return }
        let safeBounds = safeContentBoundsProvider?(current.viewportBounds)
        let occupied = occupiedRectsProvider?() ?? []
        let resolved = LaserWriteZoneResolver.resolve(
            gestureKind: current.gestureKind,
            rawLaserBox: current.laserBoxInViewport,
            viewportBounds: current.viewportBounds,
            safeBounds: safeBounds,
            occupiedRects: occupied,
            pixelNonBlankRatio: current.pixelNonBlankRatio,
            utteranceHint: utterance
        )
        latestLaserAnchor = LaserAnchorSnapshot(
            gestureKind: current.gestureKind,
            pointsInViewport: current.pointsInViewport,
            laserBoxInViewport: current.laserBoxInViewport,
            suggestedWriteZoneInViewport: resolved.suggestedWriteZone,
            viewportBounds: current.viewportBounds,
            capturedAt: current.capturedAt,
            isBlankTarget: resolved.isBlankTarget,
            recommendedAnchorMode: resolved.recommendedAnchorMode,
            rectOverlapRatio: resolved.rectOverlapRatio,
            pixelNonBlankRatio: resolved.pixelNonBlankRatio
        )
        if resolved.recommendedAnchorMode != current.recommendedAnchorMode {
            invalidateCachedFrame()
        }
    }

    func invalidateCachedFrame() {
        cacheVersion &+= 1
        pendingLaserCaptureTask?.cancel()
        pendingLaserCaptureTask = nil
        pendingLaserRecaptureAfterInFlight = false
        cachedFrame = nil
        cachedRawCGImage = nil
        cachedFrameAt = 0
        cachedFrameSceneKey = nil
        cachedFrameGeometrySignature = nil
        cachedCanvasGeometry = nil
        cachedStickyNotesSignature = nil
        cachedCommittedItemsSignature = nil
    }

    /// 0ms 主线程打包导演网格图输入快照，实际 CoreGraphics 标尺叠加与 JPEG 编码在后台线程执行，零阻塞主线程。
    func prepareDirectorGridRenderInput(
        pageLandmarks: [RealtimePageLandmark],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary],
        recentAIFigureBox: RealtimeNormRect?,
        viewportBounds: CGRect,
        fallbackJPEGData: Data? = nil,
        committedAIItems: [RealtimeCommittedAIItemPromptSummary] = [],
        blankSlots: [RealtimeBlankSlot] = []
    ) -> DirectorGridRenderInput {
        let activeAnchor = (latestLaserAnchor?.isFresh == true) ? latestLaserAnchor : nil
        let effectiveVP = activeAnchor?.viewportBounds ?? viewportBounds
        let vpW = max(effectiveVP.width, 1)
        let vpH = max(effectiveVP.height, 1)
        let laserBoxNorm: RealtimeNormRect? = activeAnchor.map {
            RealtimeNormRect.from(rect: $0.laserBoxInViewport, in: effectiveVP)
        }
        let laserPointsNorm: [RealtimeNormPoint] = activeAnchor?.pointsInViewport.map { pt in
            RealtimeNormPoint(
                x: Double((pt.x - effectiveVP.minX) / vpW),
                y: Double((pt.y - effectiveVP.minY) / vpH)
            )
        } ?? []
        return DirectorGridRenderInput(
            baseCGImage: cachedRawCGImage,
            fallbackJPEGData: fallbackJPEGData ?? cachedFrame?.jpegData,
            pageLandmarks: pageLandmarks,
            activeStickyNotes: activeStickyNotes,
            laserBox: laserBoxNorm,
            laserPoints: laserPointsNorm,
            recentAIFigureBox: recentAIFigureBox,
            committedAIItems: committedAIItems,
            blankSlots: blankSlots
        )
    }

    /// 纯线程安全离屏渲染 `0..1000` 标尺网格图（含 `AI1..AIn` 青色已落墨框与 `B1..Bn` 空格框，可在任意后台线程执行）。
    nonisolated static func renderDirectorGridJPEG(from input: DirectorGridRenderInput) -> Data? {
        if let rawCG = input.baseCGImage,
           let overlaid = SpatialLayoutGridOverlayRenderer.renderGridOverlay(
               baseImage: rawCG,
               pageLandmarks: input.pageLandmarks,
               activeStickyNotes: input.activeStickyNotes,
               laserBox: input.laserBox,
               laserPoints: input.laserPoints,
               recentAIFigureBox: input.recentAIFigureBox,
               committedAIItems: input.committedAIItems,
               blankSlots: input.blankSlots
           ) {
            return SpatialLayoutGridOverlayRenderer.encodeJPEG(overlaid, quality: 0.68)
        }
        if let fallback = input.fallbackJPEGData {
            return SpatialLayoutGridOverlayRenderer.renderGridOverlayJPEG(
                fromJPEGData: fallback,
                pageLandmarks: input.pageLandmarks,
                activeStickyNotes: input.activeStickyNotes,
                laserBox: input.laserBox,
                laserPoints: input.laserPoints,
                recentAIFigureBox: input.recentAIFigureBox,
                committedAIItems: input.committedAIItems,
                blankSlots: input.blankSlots,
                compressionQuality: 0.68
            )
        }
        return nil
    }

    /// 供流水线 `inspect_canvas` 与落墨后视觉复核使用：现场抓最新真实帧，按需局部裁切放大（最高 1024px）并叠绘 `0..1000` 标尺与 `AI1..AIn` 青框！
    func captureVerificationFrame(
        region1000: [Int]? = nil,
        pageLandmarks: [RealtimePageLandmark] = [],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary] = []
    ) async -> RealtimeVisualFrame? {
        invalidateCachedFrame()
        guard let baseFrame = await captureAndFuseFrame(force: true) else { return nil }
        let vp = CGRect(origin: .zero, size: baseFrame.viewportSize)
        let aiItems = committedAIItemsProvider?(vp) ?? []
        let slots = blankSlotsProvider?(vp) ?? []
        let gridInput = prepareDirectorGridRenderInput(
            pageLandmarks: pageLandmarks,
            activeStickyNotes: activeStickyNotes,
            recentAIFigureBox: recentAIFigureContextProvider?()?.normalizedBounds,
            viewportBounds: vp,
            fallbackJPEGData: baseFrame.jpegData,
            committedAIItems: aiItems,
            blankSlots: slots
        )
        let renderedJPEG: Data? = await Task.detached(priority: .userInitiated) {
            guard let fullGridJPEG = Self.renderDirectorGridJPEG(from: gridInput) else {
                return baseFrame.jpegData
            }
            guard let region = region1000, region.count == 4,
                  let fullCG = SpatialLayoutGridOverlayRenderer.decodeImage(from: fullGridJPEG) else {
                return fullGridJPEG
            }
            let w = CGFloat(fullCG.width)
            let h = CGFloat(fullCG.height)
            let x0 = max(0, min(1000, region[0]))
            let y0 = max(0, min(1000, region[1]))
            let x1 = max(0, min(1000, region[2]))
            let y1 = max(0, min(1000, region[3]))
            guard x1 - x0 >= 80, y1 - y0 >= 60 else { return fullGridJPEG }
            let cropRect = CGRect(
                x: CGFloat(x0) / 1000.0 * w,
                y: CGFloat(y0) / 1000.0 * h,
                width: CGFloat(x1 - x0) / 1000.0 * w,
                height: CGFloat(y1 - y0) / 1000.0 * h
            ).integral
            guard let cropped = fullCG.cropping(to: cropRect) else { return fullGridJPEG }
            return SpatialLayoutGridOverlayRenderer.encodeJPEG(cropped, quality: 0.78) ?? fullGridJPEG
        }.value
        var outFrame = baseFrame
        if let renderedJPEG {
            outFrame.jpegData = renderedJPEG
        }
        return outFrame
    }

    /// 为伴生「视觉排版导演 AI」生成叠加了 `0..1000` 10×10 标尺网格、页面元素标号 `L1/L2`、
    /// 已有便签虚线框 `S1/S2` 与活跃红激光圈的私有副本 JPEG（绝不触碰用户屏幕画面）。
    func buildDirectorGridJPEG(
        pageLandmarks: [RealtimePageLandmark],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary],
        recentAIFigureBox: RealtimeNormRect?,
        viewportBounds: CGRect,
        fallbackJPEGData: Data? = nil
    ) -> Data? {
        let input = prepareDirectorGridRenderInput(
            pageLandmarks: pageLandmarks,
            activeStickyNotes: activeStickyNotes,
            recentAIFigureBox: recentAIFigureBox,
            viewportBounds: viewportBounds,
            fallbackJPEGData: fallbackJPEGData
        )
        return Self.renderDirectorGridJPEG(from: input)
    }

    /// 后台静默预缓存一帧 640px 轻量画面 + 交互控件摘要，让用户说完话后 0ms 直接复用发请求，不再阻塞等待截屏。
    func warmVisualFrameInBackground() {
        guard !isWarmingCache else { return }
        isWarmingCache = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isWarmingCache = false }
            if let fresh = await self.captureAndFuseFrame(force: true) {
                self.cachedFrame = fresh
                self.cachedFrameAt = CACurrentMediaTime()
                self.cachedFrameSceneKey = fresh.pageOrSceneKey
            }
        }
    }

    /// 供用户说完话瞬间调用的 0ms 极速取帧接口：
    /// - 若 6 秒内已有同页且同滚动/缩放几何态的预缓存帧，且无新的激光笔圈选或新 AI 图形，0ms 立刻返回缓存帧并在后台静默刷新下一帧；
    /// - 若用户刚滚动或双指缩放了页面（`cachedFrameGeometrySignature != currentGeometrySig`），立即现场抓最新画面与最新 DOM `page_landmarks`！
    func fastVisualFrameForUtterance() async -> RealtimeVisualFrame? {
        let now = CACurrentMediaTime()
        let currentKey = currentSceneKeyProvider?()
        let currentGeometrySig = viewportGeometrySignatureProvider?()
        let currentStickySig = Self.stickyNotesSignature(activeStickyNotesProvider?() ?? [])
        let currentVP = viewportBoundsProvider?() ?? cachedFrame.map { CGRect(origin: .zero, size: $0.viewportSize) } ?? .zero
        let currentItemsSig = Self.committedItemsSignature(committedAIItemsProvider?(currentVP) ?? [])
        let cachedTimestamp = cachedFrame?.capturedAt.timeIntervalSince1970 ?? 0
        let hasNewLaser = latestLaserAnchor.map { $0.isFresh && $0.capturedAt.timeIntervalSince1970 > cachedTimestamp } ?? false
        let hasNewFigure = recentAIFigureContextProvider?().map { $0.updatedAt.timeIntervalSince1970 > cachedTimestamp } ?? false

        if !hasNewLaser,
           !hasNewFigure,
           let cached = cachedFrame,
           cachedFrameSceneKey == currentKey,
           cachedFrameGeometrySignature == currentGeometrySig,
           cachedStickyNotesSignature == currentStickySig,
           cachedCommittedItemsSignature == currentItemsSig,
           now - cachedFrameAt <= 6.0,
           canvasGeometryMatches(cached) {
            // 0ms 立即返回缓存帧，后台异步刷新以备下一句使用
            warmVisualFrameInBackground()
            return cached
        }

        if let fresh = await captureAndFuseFrame(force: true) {
            cachedFrame = fresh
            cachedFrameAt = CACurrentMediaTime()
            cachedFrameSceneKey = fresh.pageOrSceneKey
            return fresh
        }
        // 抓帧期间滚动或落墨会使该帧作废，重抓一次。不能拿上一个页面的坐标凑数。
        return await captureAndFuseFrame(force: true)
    }

    /// 用户可在不改变页码或缩放的情况下移动、撤销、删除图形，或滚动便签正文。
    private func canvasGeometryMatches(_ frame: RealtimeVisualFrame) -> Bool {
        let viewport = viewportBoundsProvider?() ?? CGRect(origin: .zero, size: frame.viewportSize)
        return cachedCanvasGeometry == canvasGeometryProvider?(viewport)
    }

    /// 捕获并合成一帧发给实时多模态模型的画面关键帧（640px + 0.55 JPEG 压缩，大幅降低视觉 Token 与上传耗时）。
    /// 所有像素非空白扫描、图像缩放、离屏标注绘制与 JPEG 编码均在后台线程（纯 CoreGraphics/ImageIO）完成，绝不阻塞主线程！
    func captureAndFuseFrame(force: Bool = false) async -> RealtimeVisualFrame? {
        let now = CACurrentMediaTime()
        if !force && now - lastFramePushTime < 0.9 {
            return nil
        }
        if isCapturingFrame {
            guard force else { return nil }
            for _ in 0..<30 where isCapturingFrame && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            if let cachedFrame, cachedFrameAt >= now, cachedFrameSceneKey == currentSceneKeyProvider?(),
               cachedFrameGeometrySignature == viewportGeometrySignatureProvider?(),
               canvasGeometryMatches(cachedFrame) { return cachedFrame }
            guard !isCapturingFrame, !Task.isCancelled else { return nil }
        }
        let version = cacheVersion
        let signature = viewportGeometrySignatureProvider?()
        let sceneKey = currentSceneKeyProvider?()
        if anchorGeometrySignature != signature { clearAnchor() }
        isCapturingFrame = true
        defer { isCapturingFrame = false }

        guard let rawImage = await captureViewportImage?(),
              let rawCGImage = rawImage.cgImage else {
            return nil
        }
        lastFramePushTime = CACurrentMediaTime()

        let initialAnchor = (latestLaserAnchor?.isFresh == true) ? latestLaserAnchor : nil
        // 压缩后的 640px 图片尺寸不是 UIKit 视口尺寸。
        let viewportRect = viewportBoundsProvider?() ?? initialAnchor?.viewportBounds ?? CGRect(origin: .zero, size: rawImage.size)
        let viewportSize = viewportRect.size
        let structuredSnippet = await structuredContextProvider?()
        let safeBounds = initialAnchor != nil ? safeContentBoundsProvider?(viewportRect) : nil
        let occupied = initialAnchor != nil ? (occupiedRectsProvider?() ?? []) : []
        let utteranceHint = initialAnchor != nil ? latestUtteranceHintProvider?() : nil

        // 将全部重像素计算（768px 缩放、像素非空白率扫描、640px 标注叠绘、JPEG 编码）移出 @MainActor 主线程
        let artifacts: OffscreenFrameArtifacts = await Task.detached(priority: .userInitiated) {
            let cachedRaw768 = Self.downscaleCGImageOffscreen(rawCGImage, maxLongEdge: 768)

            var effectiveAnchor = initialAnchor
            if let anchor = initialAnchor {
                let pixelRatio = LaserWriteZoneResolver.estimatePixelNonBlankRatio(
                    in: anchor.laserBoxInViewport,
                    viewportBounds: viewportRect,
                    cgImage: rawCGImage
                )
                let resolved = LaserWriteZoneResolver.resolve(
                    gestureKind: anchor.gestureKind,
                    rawLaserBox: anchor.laserBoxInViewport,
                    viewportBounds: viewportRect,
                    safeBounds: safeBounds,
                    occupiedRects: occupied,
                    pixelNonBlankRatio: pixelRatio,
                    utteranceHint: utteranceHint
                )
                effectiveAnchor = LaserAnchorSnapshot(
                    gestureKind: anchor.gestureKind,
                    pointsInViewport: anchor.pointsInViewport,
                    laserBoxInViewport: anchor.laserBoxInViewport,
                    suggestedWriteZoneInViewport: resolved.suggestedWriteZone,
                    viewportBounds: viewportRect,
                    capturedAt: anchor.capturedAt,
                    isBlankTarget: resolved.isBlankTarget,
                    recommendedAnchorMode: resolved.recommendedAnchorMode,
                    rectOverlapRatio: resolved.rectOverlapRatio,
                    pixelNonBlankRatio: resolved.pixelNonBlankRatio
                )
            }

            let outCG: CGImage?
            if let effectiveAnchor {
                outCG = Self.renderAIAnnotatedCGImageOffscreen(baseImage: rawCGImage, anchor: effectiveAnchor)
            } else {
                outCG = Self.downscaleCGImageOffscreen(rawCGImage, maxLongEdge: 640)
            }
            let jpeg = outCG.flatMap { SpatialLayoutGridOverlayRenderer.encodeJPEG($0, quality: 0.55) }
            return OffscreenFrameArtifacts(
                cachedRaw768: cachedRaw768,
                annotatedJPEG: jpeg,
                refreshedAnchor: effectiveAnchor
            )
        }.value

        guard version == cacheVersion, sceneKey == currentSceneKeyProvider?(),
              signature == viewportGeometrySignatureProvider?(), !Task.isCancelled else { return nil }
        cachedRawCGImage = artifacts.cachedRaw768
        let geometry = canvasGeometryProvider?(viewportRect)
        let activeAnchor = artifacts.refreshedAnchor
        // 仅当期间没有被更新的激光笔轨迹覆盖时，才回写像素精修后的锚点
        if let refreshed = activeAnchor,
           let initial = initialAnchor,
           latestLaserAnchor?.capturedAt == initial.capturedAt {
            latestLaserAnchor = refreshed
        }

        guard let jpegData = artifacts.annotatedJPEG else { return nil }

        let recentFigure = recentAIFigureContextProvider?()
        let activeStickyNotes = activeStickyNotesProvider?() ?? []
        let committedAIItems = committedAIItemsProvider?(viewportRect) ?? []
        let blankSlots = blankSlotsProvider?(viewportRect) ?? []
        let committedItemsSnippet: String? = {
            guard !committedAIItems.isEmpty,
                  let data = try? JSONSerialization.data(
                      withJSONObject: ["committed_ai_items": committedAIItems.map(\.promptJSONObject)],
                      options: [.sortedKeys]
                  ),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            return "[committed_ai_items_rule: 以下是你已落盘的 AI 对象台账（AI1/AI2...）与实时视口 bbox_1000。纠偏/移动/修改/删除时必须直接调用 ai_item_action(op=\"move\"/\"replace\"/\"delete\", item_id=\"AI...\")，零残笔绝不盲猜矩形擦除！]\n\(json)"
        }()
        let blankSlotsSnippet: String? = {
            guard !blankSlots.isEmpty,
                  let data = try? JSONSerialization.data(
                      withJSONObject: ["blank_slots": blankSlots.map(\.promptJSONObject)],
                      options: [.sortedKeys]
                  ),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            return "[blank_slots_rule: 以下为当前页提取出的独立填空槽（B1/B2...）精确坐标与横线 baseline_y_1000，填空请直接传 target_blank_id=\"B...\" 与 vertical_align=\"above_line\"，严禁压住等号「=」！]\n\(json)"
        }()
        let stickyNotesSnippet: String? = {
            guard !activeStickyNotes.isEmpty,
                  let data = try? JSONSerialization.data(
                      withJSONObject: ["active_sticky_notes": activeStickyNotes.map(\.promptJSONObject)],
                      options: [.sortedKeys]
                  ),
                  let json = String(data: data, encoding: .utf8) else {
                return nil
            }
            return "[active_sticky_notes_rule: 当前页面已有可揭开便签，支持 append/peel/unpeel/delete/delete_all/move/resize/update_title/restyle，删除请调 sticky_note(action=\"delete\")]\n\(json)"
        }()
        let hasPageLandmarks = structuredSnippet?.contains("\"page_landmarks\"") == true
        let landmarkDirective = hasPageLandmarks
            ? "[page_landmarks_rule: 下方 JSON 中的 page_landmarks 给出了当前画面可见公式/标题/提示框/配图的精确 DOM 视口外框 bbox_1000:[x0,y0,x1,y1] 与 id(L1..Ln)。① 圈出/框出/划出/下划线/高亮/指向页面已有公式或文字，传 target_landmark_id=\"L...\" 与 annotate_existing=true；② 新建图像/推导/便签若与某算式相关，请传 near_landmark_id=\"L...\" 让它自动落在紧邻该算式的干净空白处！]"
            : nil
        let laserMeta: RealtimeLaserContextMetadata?
        if let activeAnchor {
            let anchorHint: String
            if activeAnchor.recommendedAnchorMode == .laserInside {
                anchorHint = "[laser_anchor_hint: recommended_anchor_mode=laser_inside, 激光红圈内部为空白区域，新内容优先放在圈内。若用户圈出的是写偏的旧笔迹要求移走，则只以此圈锁定待修正项并移至新目标空位。]"
            } else {
                anchorHint = "[laser_anchor_hint: recommended_anchor_mode=\(activeAnchor.recommendedAnchorMode.rawValue), 激光红圈内包含已有内容，若用户在圈选待修正的旧 AI 笔迹，请结合 committed_ai_items 调用 ai_item_action 移至目标空位。]"
            }
            var snippetParts = [anchorHint]
            if let geometry { snippetParts.append(geometry) }
            if let committedItemsSnippet { snippetParts.append(committedItemsSnippet) }
            if let blankSlotsSnippet { snippetParts.append(blankSlotsSnippet) }
            if let landmarkDirective {
                snippetParts.append(landmarkDirective)
            }
            if let stickyNotesSnippet {
                snippetParts.append(stickyNotesSnippet)
            }
            if let figHint = recentFigure?.promptContextSnippet {
                snippetParts.append(figHint)
            }
            if let snippet = structuredSnippet, !snippet.isEmpty {
                snippetParts.append(snippet)
            }
            laserMeta = RealtimeLaserContextMetadata(
                gestureKind: activeAnchor.gestureKind,
                laserBox: RealtimeNormRect.from(rect: activeAnchor.laserBoxInViewport, in: viewportRect),
                suggestedWriteZone: RealtimeNormRect.from(rect: activeAnchor.suggestedWriteZoneInViewport, in: viewportRect),
                pageOrSceneKey: sceneKey,
                structuredSnippet: snippetParts.joined(separator: "\n")
            )
        } else if geometry != nil || recentFigure != nil || !activeStickyNotes.isEmpty || !committedAIItems.isEmpty || !blankSlots.isEmpty || (structuredSnippet?.isEmpty == false) {
            // 无活跃激光圈时严禁伪造屏幕正中 (450,450,100,100) 假红框误导模型；置零 laserBox 并显式提供 AI 对象台账、填空槽、便签清单与页面锚点指引
            var snippetParts = ["[no_active_laser: 当前无用户激光圈，请自主选位]"]
            if let geometry { snippetParts.append(geometry) }
            if let committedItemsSnippet { snippetParts.append(committedItemsSnippet) }
            if let blankSlotsSnippet { snippetParts.append(blankSlotsSnippet) }
            if let landmarkDirective {
                snippetParts.append(landmarkDirective)
            }
            if let stickyNotesSnippet {
                snippetParts.append(stickyNotesSnippet)
            }
            if let figHint = recentFigure?.promptContextSnippet {
                snippetParts.append(figHint)
            }
            if let snippet = structuredSnippet, !snippet.isEmpty {
                snippetParts.append(snippet)
            }
            laserMeta = RealtimeLaserContextMetadata(
                gestureKind: .point,
                laserBox: RealtimeNormRect(x: 0, y: 0, width: 0, height: 0),
                suggestedWriteZone: RealtimeNormRect(x: 0, y: 0, width: 0, height: 0),
                pageOrSceneKey: sceneKey,
                structuredSnippet: snippetParts.joined(separator: "\n")
            )
        } else {
            laserMeta = nil
        }

        let frame = RealtimeVisualFrame(
            jpegData: jpegData,
            viewportSize: viewportSize,
            capturedAt: Date(),
            laserMetadata: laserMeta,
            pageOrSceneKey: sceneKey
        )
        cachedFrame = frame
        cachedFrameAt = CACurrentMediaTime()
        cachedFrameSceneKey = sceneKey
        cachedFrameGeometrySignature = viewportGeometrySignatureProvider?()
        cachedCanvasGeometry = geometry
        cachedStickyNotesSignature = Self.stickyNotesSignature(activeStickyNotes)
        cachedCommittedItemsSignature = Self.committedItemsSignature(committedAIItems)
        return frame
    }

    private static func stickyNotesSignature(_ notes: [RealtimeActiveStickyNoteSummary]) -> String {
        guard !notes.isEmpty else { return "" }
        return notes.map { "\($0.id)|\($0.title)|\($0.isPeeled)|\($0.bbox1000)" }.joined(separator: ";")
    }

    private static func committedItemsSignature(_ items: [RealtimeCommittedAIItemPromptSummary]) -> String {
        guard !items.isEmpty else { return "" }
        return items.map { "\($0.id)|\($0.bbox1000)|\($0.strokeCount)" }.joined(separator: ";")
    }

    // MARK: - 激光笔轨迹解析与智能空白落笔区探测

    private func handleLaserPacket(_ packet: LaserTrajectoryPacket) {
        if let source = packet.sourceView, let filter = ownsLaserSourceView, !filter(source) {
            return
        }
        guard packet.viewportBounds.width > 40, packet.viewportBounds.height > 40 else { return }

        // 划动中（!isEnded）严禁抓帧，也不在 120Hz touchesMoved 中反复跑重计算；
        // 同时立刻取消前序挂起的抬笔防抖任务，确保连续多笔画激光手写全程 120Hz 顺滑零掉帧！
        guard packet.isEnded else {
            if pendingLaserCaptureTask != nil {
                pendingLaserCaptureTask?.cancel()
                pendingLaserCaptureTask = nil
            }
            return
        }

        let anchor = Self.classifyLaserAnchor(
            points: packet.points,
            viewportBounds: packet.viewportBounds,
            safeBounds: safeContentBoundsProvider?(packet.viewportBounds),
            occupiedRects: occupiedRectsProvider?() ?? [],
            pixelNonBlankRatio: nil,
            utteranceHint: latestUtteranceHintProvider?()
        )
        latestLaserAnchor = anchor
        anchorGeometrySignature = viewportGeometrySignatureProvider?()

        // 抬笔后施加 380ms 防抖（若用户马上继续画下一笔会自动取消）+ 单飞合并防重入
        pendingLaserCaptureTask?.cancel()
        pendingLaserCaptureTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.laserEndCaptureDebounceMs * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            self.pendingLaserCaptureTask = nil
            await self.triggerSingleFlightLaserCapture()
        }
    }

    private func triggerSingleFlightLaserCapture() async {
        if isCapturingFrame {
            pendingLaserRecaptureAfterInFlight = true
            return
        }
        repeat {
            pendingLaserRecaptureAfterInFlight = false
            if let frame = await captureAndFuseFrame(force: true) {
                onFusedFrameReady?(frame)
            }
            // 若抓帧期间用户已经开始了新的激光划动并重新安排防抖任务，则直接让防抖任务接管
            if pendingLaserCaptureTask != nil {
                pendingLaserRecaptureAfterInFlight = false
                break
            }
        } while pendingLaserRecaptureAfterInFlight && !Task.isCancelled
    }

    static func classifyLaserAnchor(
        points: [CGPoint],
        viewportBounds: CGRect,
        safeBounds: CGRect? = nil,
        occupiedRects: [CGRect] = [],
        pixelNonBlankRatio: CGFloat? = nil,
        utteranceHint: String? = nil
    ) -> LaserAnchorSnapshot {
        let rawBox = ShapeRecognizer.bounds(of: points)
        let diag = hypot(rawBox.width, rawBox.height)

        let kind: RealtimeLaserContextMetadata.GestureKind
        if points.count >= 6, diag >= 34, LoopRecognizer.outline(points) != nil {
            kind = .circle
        } else if diag < 22 {
            kind = .point
        } else if rawBox.width > max(rawBox.height * 2.6, 48) {
            kind = .underline
        } else {
            kind = .freehand
        }

        let effectiveBox: CGRect
        if kind == .circle || (kind == .freehand && rawBox.width >= 80 && rawBox.height >= 42) {
            // 圈选大片空白区时保留真实圈内边界（不向外过度膨胀，避免误吞圈外正文）
            effectiveBox = rawBox.intersection(viewportBounds)
        } else {
            let paddedBox = rawBox
                .insetBy(dx: -max(14, rawBox.width < 32 ? 24 : 14), dy: -max(14, rawBox.height < 32 ? 24 : 14))
                .intersection(viewportBounds)
            effectiveBox = paddedBox.isEmpty ? rawBox : paddedBox
        }

        let resolved = LaserWriteZoneResolver.resolve(
            gestureKind: kind,
            rawLaserBox: effectiveBox.isEmpty ? rawBox : effectiveBox,
            viewportBounds: viewportBounds,
            safeBounds: safeBounds,
            occupiedRects: occupiedRects,
            pixelNonBlankRatio: pixelNonBlankRatio,
            utteranceHint: utteranceHint
        )
        return LaserAnchorSnapshot(
            gestureKind: kind,
            pointsInViewport: points,
            laserBoxInViewport: effectiveBox.isEmpty ? rawBox : effectiveBox,
            suggestedWriteZoneInViewport: resolved.suggestedWriteZone,
            viewportBounds: viewportBounds,
            capturedAt: Date(),
            isBlankTarget: resolved.isBlankTarget,
            recommendedAnchorMode: resolved.recommendedAnchorMode,
            rectOverlapRatio: resolved.rectOverlapRatio,
            pixelNonBlankRatio: resolved.pixelNonBlankRatio
        )
    }

    /// 兼容旧接口：在激光圈周围或内部挑选最舒适的板书空白区。
    static func computeSuggestedWriteZone(
        around laserBox: CGRect,
        in viewport: CGRect,
        occupiedRects: [CGRect] = [],
        safeBounds: CGRect? = nil
    ) -> CGRect {
        LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: laserBox,
            viewportBounds: viewport,
            safeBounds: safeBounds,
            occupiedRects: occupiedRects
        ).suggestedWriteZone
    }

    /// 纯 CoreGraphics 后台线程安全的等比缩放（绝不触碰 UIKit，避免后台线程 UI 渲染竞争）。
    nonisolated private static func downscaleCGImageOffscreen(_ image: CGImage, maxLongEdge: CGFloat) -> CGImage? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let longEdge = max(w, h)
        guard longEdge > 0 else { return nil }
        if longEdge <= maxLongEdge {
            return image
        }
        let ratio = maxLongEdge / longEdge
        let outW = max(1, Int((w * ratio).rounded()))
        let outH = max(1, Int((h * ratio).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        cg.interpolationQuality = .high
        cg.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH)))
        return cg.makeImage()
    }

    /// 纯 CoreGraphics 后台离屏生成仅供 AI 视觉模型阅读的激光标注副本（原画面绝不被污染，零 UIKit 主线程阻塞）。
    nonisolated private static func renderAIAnnotatedCGImageOffscreen(
        baseImage: CGImage,
        anchor: LaserAnchorSnapshot
    ) -> CGImage? {
        guard let scaled = downscaleCGImageOffscreen(baseImage, maxLongEdge: 640) else { return nil }
        let outW = scaled.width
        let outH = scaled.height
        guard outW > 10, outH > 10 else { return scaled }

        let cw = CGFloat(outW)
        let ch = CGFloat(outH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return scaled
        }
        cg.interpolationQuality = .high
        cg.draw(scaled, in: CGRect(x: 0, y: 0, width: cw, height: ch))

        // 视口左上原点坐标 → CoreGraphics 左下原点坐标
        let sx = cw / max(anchor.viewportBounds.width, 1)
        let sy = ch / max(anchor.viewportBounds.height, 1)
        func toCG(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: pt.x * sx, y: ch - pt.y * sy)
        }
        func toCGRect(_ rect: CGRect) -> CGRect {
            let x = rect.minX * sx
            let yTop = rect.minY * sy
            let rw = rect.width * sx
            let rh = rect.height * sy
            return CGRect(x: x, y: ch - (yTop + rh), width: rw, height: rh)
        }

        // 1. 叠绘激光笔实际轨迹（高辨识红光）
        if anchor.pointsInViewport.count >= 2 {
            cg.saveGState()
            cg.setStrokeColor(red: 0.95, green: 0.22, blue: 0.18, alpha: 0.85)
            cg.setLineWidth(3.5)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.move(to: toCG(anchor.pointsInViewport[0]))
            for pt in anchor.pointsInViewport.dropFirst() {
                cg.addLine(to: toCG(pt))
            }
            cg.strokePath()
            cg.restoreGState()
        } else if let pt = anchor.pointsInViewport.first {
            let p = toCG(pt)
            cg.setFillColor(red: 0.95, green: 0.22, blue: 0.18, alpha: 0.9)
            cg.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        }

        // 2. 激光圈定外框（红虚线）
        let box = toCGRect(anchor.laserBoxInViewport)
        cg.saveGState()
        cg.setStrokeColor(red: 0.92, green: 0.20, blue: 0.16, alpha: 0.82)
        cg.setLineWidth(2.0)
        cg.setLineDash(phase: 0, lengths: [6, 4])
        cg.stroke(box)
        cg.restoreGState()

        // 3. 推荐落笔空白区（青蓝虚线）
        let zone = toCGRect(anchor.suggestedWriteZoneInViewport)
        cg.saveGState()
        cg.setStrokeColor(red: 0.08, green: 0.56, blue: 0.95, alpha: 0.72)
        cg.setLineWidth(1.8)
        cg.setLineDash(phase: 0, lengths: [5, 4])
        cg.stroke(zone)
        cg.restoreGState()

        return cg.makeImage()
    }
}
