import InkBridgeKit
import UIKit

/// 仅绘制正在书写或等待底图接管的笔迹。WebKit 和文档渲染各自更新下方的静态图。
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

    private weak var source: LiveStrokePreviewView?
    private var placement: Placement?
    private var strokeBounds = CGRect.null
    private var pending: [Pending] = []
    private(set) var revision: UInt64 = 0
    private var viewport: CGRect = .zero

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

    func setViewport(_ rect: CGRect) {
        guard !rect.isEmpty, rect != viewport else { return }
        viewport = rect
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
        let target = rect.applying(toStage).insetBy(dx: -1, dy: -1).intersection(bounds)
        if !target.isEmpty { setNeedsDisplay(target) }
    }

    func cancelWriting() {
        source?.projection = nil
        source = nil
        placement = nil
        invalidateContent(strokeBounds)
        strokeBounds = .null
    }

    /// 本机预览会在下一笔开始时复用，此处只保留当前笔已确认的绘制数据。
    func commitWriting(_ completed: UnifiedInkStrokeSession.CompletedStroke) {
        guard let source, let placement else { return }
        revision &+= 1
        let ink = source.writing(completed: completed)
        let pad = max(24, ink.activeBrush.lineWidth * 3)
        if let tip = completed.ribbonPoints.last?.location {
            invalidateWriting(in: CGRect(origin: tip, size: .zero).insetBy(dx: -pad, dy: -pad))
        }
        if !strokeBounds.isEmpty {
            pending.append(Pending(revision: revision, location: placement, ink: ink, dirty: strokeBounds))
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
        invalidateContent(dirty)
    }

    func reset() {
        cancelWriting()
        pending.removeAll()
        viewport = .zero
        isHidden = true
        layer.contents = nil
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard !viewport.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let transform = toStage
        ctx.clip(to: viewport.applying(transform))
        ctx.concatenate(transform)
        let visible = ctx.boundingBoxOfClipPath
        func paint(_ ink: StrokePreview, at placement: Placement) {
            ctx.saveGState()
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
        for stroke in pending where visible.intersects(stroke.dirty) {
            paint(stroke.ink, at: stroke.location)
        }
        if let source, let placement, visible.intersects(strokeBounds) {
            paint(source.writing(), at: placement)
        }
    }
}
