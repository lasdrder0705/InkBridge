import InkBridgeKit
import UIKit

/// 仅绘制正在书写或等待底图接管的笔迹。WebKit 和文档渲染各自更新下方的静态图。
/// 通过离屏增量位图缓存 `pendingBitmap` 与 `activeBuffer`，将连续书写与多笔待交接时的外屏主线程开销
/// 从 $O(K \cdot P + P^2)$ 降至 $O(1)$，彻底杜绝笔迹增多时的书写卡顿与 4K 全量矢量重绘。
@MainActor
final class ProjectedInkView: UIView {
    struct Placement {
        /// iPad 书写点到 HTML 文档或连续纸张坐标系的映射。
        let toContent: CGAffineTransform
        let clip: CGRect
        var covered: [CGPath] = []
        var page: (id: UUID, frame: CGRect)?
        var inkColor: UIColor?
    }

    private struct Pending {
        let revision: UInt64
        let location: Placement
        let ink: StrokePreview
        let dirty: CGRect
    }

    /// 外屏实时笔迹缓存位图的最大逻辑像素边长（限制在 2K 级，兼顾清晰度与 120Hz 零卡顿内存带宽）。
    private static let maxBackingPixelDimension: CGFloat = 2560

    private weak var source: LiveStrokePreviewView?
    private var placement: Placement?
    private var strokeBounds = CGRect.null
    private var pending: [Pending] = []
    private(set) var revision: UInt64 = 0
    private var viewport: CGRect = .zero

    /// 已抬笔等待底图接管的增量位图缓冲：新笔 `commitWriting` 时 $O(1)$ 追加绘制，绝不在 `.moved` 帧重复重绘旧笔。
    private var pendingContext: CGContext?
    private var pendingImage: CGImage?
    private var pendingBufferSize: CGSize = .zero
    private var pendingBufferScale: CGFloat = 1
    private var pendingBufferViewport: CGRect = .zero

    /// 当前正在书写笔迹的 $O(1)$ 增量位图缓冲（仅用于实线非荧光笔；荧光笔单层透明防叠色保留紧致矢量路径）。
    private var activeContext: CGContext?
    private var activeImage: CGImage?
    private var activeBufferSize: CGSize = .zero
    private var activeBufferScale: CGFloat = 1
    private var activeBufferViewport: CGRect = .zero
    private var activeBakedRibbonCount: Int = 0

    // 测试可观测只读指标
    var pendingCountForTesting: Int { pending.count }
    var hasPendingBitmapCacheForTesting: Bool { pendingImage != nil }
    var hasPendingBitmapContextForTesting: Bool { pendingContext != nil }
    var hasActiveBitmapContextForTesting: Bool { activeContext != nil }
    var activeBakedRibbonCountForTesting: Int { activeBakedRibbonCount }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isHidden = true
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        contentMode = .redraw
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != pendingBufferSize {
            if pending.isEmpty {
                clearPendingBuffer()
            } else {
                rebuildPendingBuffer()
                setNeedsDisplay()
            }
        }
        if bounds.size != activeBufferSize {
            resetActiveBuffer()
            if placement != nil { setNeedsDisplay() }
        }
    }

    func setViewport(_ rect: CGRect) {
        guard !rect.isEmpty, rect != viewport else { return }
        viewport = rect
        if !pending.isEmpty {
            rebuildPendingBuffer()
        } else {
            clearPendingBuffer()
        }
        resetActiveBuffer()
        if placement != nil || !pending.isEmpty { setNeedsDisplay() }
    }

    /// 和底图使用同一等比变换，保留全页模式下的留边。
    private var toStage: CGAffineTransform {
        AspectAlignedProjectionMath.aspectFitTransform(from: viewport, to: bounds)
    }

    func begin(_ preview: LiveStrokePreviewView, placement: Placement) {
        cancelWriting()
        isHidden = false
        self.placement = placement
        source = preview
        preview.projection = self
        resetActiveBuffer()
    }

    /// 单页翻页、删页或重排后，同一位置可能已由另一页占用。
    func keepPages(_ visible: (UUID, CGRect) -> Bool) {
        if let page = placement?.page, !visible(page.id, page.frame) { cancelWriting() }
        discard { stroke in
            guard let page = stroke.location.page else { return false }
            return !visible(page.id, page.frame)
        }
    }

    /// 只标记笔尖附近的脏区，让 UIKit 合并同一帧收到的多次采样。
    func invalidateWriting(in rect: CGRect) {
        guard let placement else { return }
        let clipped = rect.intersection(placement.clip)
        guard !clipped.isEmpty else { return }
        let dirty = clipped.applying(placement.toContent)
        strokeBounds = strokeBounds.union(dirty)
        invalidateContent(dirty)
    }

    private func invalidateContent(_ rect: CGRect) {
        guard !viewport.isEmpty, !rect.isEmpty else { return }
        let target = rect.applying(toStage).insetBy(dx: -2, dy: -2).intersection(bounds)
        if !target.isEmpty { setNeedsDisplay(target) }
    }

    func cancelWriting() {
        source?.projection = nil
        source = nil
        placement = nil
        resetActiveBuffer()
        invalidateContent(strokeBounds)
        strokeBounds = .null
    }

    /// 本机预览会在下一笔开始时复用，此处只保留当前笔已确认的绘制数据并 $O(1)$ 增量烘焙至 `pendingBitmap`。
    func commitWriting(_ completed: UnifiedInkStrokeSession.CompletedStroke) {
        guard let source, let placement else { return }
        revision &+= 1
        let ink = source.writing(completed: completed)
        let pad = max(24, ink.activeBrush.lineWidth * 3)
        if let tip = completed.ribbonPoints.last?.location {
            invalidateWriting(in: CGRect(origin: tip, size: .zero).insetBy(dx: -pad, dy: -pad))
        }
        if !strokeBounds.isEmpty {
            let entry = Pending(revision: revision, location: placement, ink: ink, dirty: strokeBounds)
            pending.append(entry)
            appendPendingToBuffer(entry)
        }
        cancelWriting()
    }

    /// 只移除已上屏的这张底图实际包含的笔迹，保留晚于它的连写。
    func didPresent(pageID: UUID?, through revision: UInt64) {
        discard { $0.location.page?.id == pageID && $0.revision <= revision }
    }

    func rejectLastCommit() {
        discard { $0.revision == revision }
    }

    private func discard(_ shouldDiscard: (Pending) -> Bool) {
        guard !pending.isEmpty else { return }
        var dirty = CGRect.null
        pending.removeAll {
            guard shouldDiscard($0) else { return false }
            dirty = dirty.union($0.dirty)
            return true
        }
        guard !dirty.isNull else { return }
        if pending.isEmpty {
            clearPendingBuffer()
        } else {
            rebuildPendingBuffer()
        }
        invalidateContent(dirty)
    }

    func reset() {
        cancelWriting()
        releaseActiveBuffer()
        pending.removeAll()
        clearPendingBuffer()
        viewport = .zero
        isHidden = true
        layer.contents = nil
        setNeedsDisplay()
    }

    // MARK: - 增量位图缓冲辅助

    private func resolvedBufferScale(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let maxSide = max(size.width, size.height)
        let native = max(1, min(contentScaleFactor > 0 ? contentScaleFactor : (window?.screen.scale ?? 1), 2))
        let capped = Self.maxBackingPixelDimension / maxSide
        return max(0.5, min(native, capped))
    }

    private func makeBitmapContext(for size: CGSize, scale: CGFloat) -> CGContext? {
        let pixelW = max(1, Int((size.width * scale).rounded(.up)))
        let pixelH = max(1, Int((size.height * scale).rounded(.up)))
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        // 使用与 UIKit 相同的左上角原点坐标系
        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: scale, y: -scale)
        return ctx
    }

    private func paintStroke(_ ink: StrokePreview, at placement: Placement, into ctx: CGContext) {
        let transform = toStage
        ctx.saveGState()
        ctx.clip(to: viewport.applying(transform))
        ctx.concatenate(transform)
        ctx.concatenate(placement.toContent)
        ctx.clip(to: placement.clip)
        for mask in placement.covered {
            ctx.addRect(placement.clip)
            ctx.addPath(mask)
            ctx.clip(using: .evenOdd)
        }
        var projected = ink
        projected.displayColorOverride = placement.inkColor
        projected.draw(in: ctx)
        ctx.restoreGState()
    }

    private func ensurePendingContext() -> (context: CGContext, recreated: Bool)? {
        guard !viewport.isEmpty, bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = resolvedBufferScale(for: bounds.size)
        if let ctx = pendingContext,
           pendingBufferSize == bounds.size,
           abs(pendingBufferScale - scale) < 0.01,
           pendingBufferViewport == viewport {
            return (ctx, false)
        }
        guard let ctx = makeBitmapContext(for: bounds.size, scale: scale) else { return nil }
        pendingContext = ctx
        pendingBufferSize = bounds.size
        pendingBufferScale = scale
        pendingBufferViewport = viewport
        pendingImage = nil
        return (ctx, true)
    }

    private func appendPendingToBuffer(_ entry: Pending) {
        guard let ensured = ensurePendingContext() else { return }
        if ensured.recreated && pending.count > 1 {
            // 新建空白缓冲时若已有早先待交接笔迹，必须完整重绘全部 pending，防止遗漏前序笔迹
            for stroke in pending {
                paintStroke(stroke.ink, at: stroke.location, into: ensured.context)
            }
        } else {
            paintStroke(entry.ink, at: entry.location, into: ensured.context)
        }
        pendingImage = ensured.context.makeImage()
    }

    private func rebuildPendingBuffer() {
        guard !pending.isEmpty, !viewport.isEmpty, bounds.width > 1, bounds.height > 1 else {
            clearPendingBuffer()
            return
        }
        let scale = resolvedBufferScale(for: bounds.size)
        let ctx: CGContext
        if let existing = pendingContext,
           pendingBufferSize == bounds.size,
           abs(pendingBufferScale - scale) < 0.01 {
            existing.clear(CGRect(origin: .zero, size: bounds.size))
            pendingBufferViewport = viewport
            ctx = existing
        } else if let created = makeBitmapContext(for: bounds.size, scale: scale) {
            pendingContext = created
            pendingBufferSize = bounds.size
            pendingBufferScale = scale
            pendingBufferViewport = viewport
            ctx = created
        } else {
            clearPendingBuffer()
            return
        }
        for stroke in pending {
            paintStroke(stroke.ink, at: stroke.location, into: ctx)
        }
        pendingImage = ctx.makeImage()
    }

    private func clearPendingBuffer() {
        pendingContext = nil
        pendingImage = nil
        pendingBufferSize = .zero
        pendingBufferViewport = .zero
    }

    private func resetActiveBuffer() {
        activeBakedRibbonCount = 0
        activeImage = nil
        if let ctx = activeContext, activeBufferSize == bounds.size {
            ctx.clear(CGRect(origin: .zero, size: bounds.size))
        } else {
            releaseActiveBuffer()
        }
    }

    /// 退出投屏切待机壁纸或切换文档时彻底释放约 15MB 离屏位图内存，避免待机态常驻泄漏。
    private func releaseActiveBuffer() {
        activeBakedRibbonCount = 0
        activeContext = nil
        activeImage = nil
        activeBufferSize = .zero
        activeBufferViewport = .zero
    }

    /// 实线非荧光笔、非吸附、不透明圆头笔支持 $O(1)$ 末段增量烘焙，消除长笔逐帧重绘全部控制点。
    private func canIncrementallyBakeActive(_ ink: StrokePreview) -> Bool {
        guard ink.snappedShapePreview == nil,
              ink.activeBrush.dashStyle == .solid,
              ink.activeBrush.brushKind != .highlighter,
              !ink.activeBrush.usesFlatCalligraphyNib else { return false }
        let alpha = ink.allRibbon.first?.opacity ?? CGFloat(ink.activeBrush.color.alpha)
        return alpha >= 0.98
    }

    private func ensureActiveContext() -> CGContext? {
        guard !viewport.isEmpty, bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = resolvedBufferScale(for: bounds.size)
        if let ctx = activeContext,
           activeBufferSize == bounds.size,
           abs(activeBufferScale - scale) < 0.01,
           activeBufferViewport == viewport {
            return ctx
        }
        guard let ctx = makeBitmapContext(for: bounds.size, scale: scale) else { return nil }
        activeContext = ctx
        activeBufferSize = bounds.size
        activeBufferScale = scale
        activeBufferViewport = viewport
        activeBakedRibbonCount = 0
        activeImage = nil
        return ctx
    }

    /// 将当前笔自上次烘焙以来新增的控制点（含前 3 点 B-Spline 衔接重叠域）以 $O(1)$ 增量烘焙到 `activeContext`。
    private func updateIncrementalActiveBitmap(for ink: StrokePreview, at placement: Placement) -> CGImage? {
        let total = ink.allRibbon.count
        guard total > 0 else { return nil }
        guard let ctx = ensureActiveContext() else { return nil }

        // 若采样数组发生缩短/重置，清空并重绘一次
        if total < activeBakedRibbonCount {
            ctx.clear(CGRect(origin: .zero, size: bounds.size))
            activeBakedRibbonCount = 0
        }
        if total > activeBakedRibbonCount {
            let startIdx = activeBakedRibbonCount == 0 ? 0 : max(0, activeBakedRibbonCount - 3)
            let slice = Array(ink.allRibbon[startIdx..<total])
            let partial = StrokePreview(
                activeBrush: ink.activeBrush,
                displayColorOverride: placement.inkColor ?? ink.displayColorOverride,
                pressureCurve: ink.pressureCurve,
                coalescedSamples: [],
                snappedShapePreview: nil,
                snappedStartPoint: ink.snappedStartPoint,
                allRibbon: slice
            )
            paintStroke(partial, at: placement, into: ctx)
            activeBakedRibbonCount = total
            activeImage = ctx.makeImage()
        }
        return activeImage
    }

    private func drawFlippedImage(_ image: CGImage, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }

    override func draw(_ rect: CGRect) {
        guard !viewport.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }

        // 1. 已抬笔待交接笔迹：优先 $O(1)$ 直接贴缓存位图，彻底消灭每帧遍历 pending 全量重绘。
        if !pending.isEmpty {
            if pendingImage == nil {
                rebuildPendingBuffer()
            }
            if let image = pendingImage {
                drawFlippedImage(image, in: ctx)
            } else {
                let transform = toStage
                ctx.saveGState()
                ctx.clip(to: viewport.applying(transform))
                ctx.concatenate(transform)
                let visible = ctx.boundingBoxOfClipPath
                ctx.restoreGState()
                for stroke in pending where visible.intersects(stroke.dirty) {
                    paintStroke(stroke.ink, at: stroke.location, into: ctx)
                }
            }
        }

        // 2. 当前正在书写的单笔：不透明实线圆头笔走 $O(1)$ 增量位图，荧光笔/虚线/图形吸附走精准单笔矢量。
        guard let source, let placement else { return }
        let transform = toStage
        let stageClip = viewport.applying(transform)
        guard rect.intersects(stageClip) else { return }
        let writing = source.writing()
        guard !writing.allRibbon.isEmpty || writing.snappedShapePreview != nil else { return }

        if canIncrementallyBakeActive(writing),
           let image = updateIncrementalActiveBitmap(for: writing, at: placement) {
            drawFlippedImage(image, in: ctx)
        } else {
            let visible = rect.applying(transform.inverted())
            guard visible.intersects(strokeBounds) || writing.snappedShapePreview != nil else { return }
            paintStroke(writing, at: placement, into: ctx)
        }
    }
}
