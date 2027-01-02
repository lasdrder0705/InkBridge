import PencilKit
import UIKit

extension ShapeGeometry {
    /// Older courseware strokes may have gone through the handwriting smoother. Only run this
    /// geometric fallback for a direct hold or a small vertex loop after normal selection missed.
    static func editableShape(of stroke: PKStroke) -> SnappedShape? {
        guard stroke.mask == nil else { return nil }
        if let exact = shape(of: stroke) { return exact }
        let points = stroke.path.map { $0.location.applying(stroke.transform) }
        guard let first = points.first, let last = points.last else { return nil }
        let length = ShapeRecognizer.distance(first, last)
        if length >= 20, points.allSatisfy({ ShapeRecognizer.distance($0, toSegment: first, last) <= max(1.5, length * 0.012) }),
           ShapeRecognizer.length(of: points) <= length * 1.08 {
            return .line(first, last)
        }
        let bounds = ShapeRecognizer.bounds(of: points)
        let diagonal = hypot(bounds.width, bounds.height)
        if diagonal >= 36, length > max(16, diagonal * 0.2) {
            switch ShapeRecognizer.recognize(points) {
            case .arrow(let a, let b, let head): return .arrow(a, b, head: head)
            case .polyline(let corners) where corners.count <= 6: return .polyline(corners)
            case .curve(let start, let mid, let end): return .curve(start: start, mid: mid, end: end)
            default: return nil
            }
        }
        guard diagonal > 24, length < max(5, diagonal * 0.12) else { return nil }
        let scale = max(1, 65 / diagonal)
        let scaled = points.map { CGPoint(x: ($0.x - first.x) * scale, y: ($0.y - first.y) * scale) }
        func original(_ p: CGPoint) -> CGPoint { CGPoint(x: first.x + p.x / scale, y: first.y + p.y / scale) }
        switch ShapeRecognizer.recognize(scaled) {
        case .polygon(let corners) where (3...12).contains(corners.count):
            return .polygon(corners.map(original))
        case .ellipse(let center, let radii, let rotation):
            return .ellipse(center: original(center), radii: CGSize(width: radii.width / scale, height: radii.height / scale),
                            rotation: rotation)
        default:
            return nil
        }
    }

    static func hit(at point: CGPoint, in drawing: PKDrawing, tolerance: CGFloat,
                    scrollLayout: CoursewareScrollLayout? = nil) -> (index: Int, shape: SnappedShape)? {
        var best: (index: Int, shape: SnappedShape)?
        var closest = tolerance
        let strokes = drawing.strokes
        for index in strokes.indices.reversed() {
            let stroke = strokes[index]
            if let clip = scrollLayout?.clip(for: stroke), !clip.contains(point) { continue }
            guard stroke.mask == nil, stroke.renderBounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point),
                  let first = stroke.path.first else { continue }
            var previous = first.location.applying(stroke.transform)
            var distance = CGFloat.greatestFiniteMagnitude
            for sample in stroke.path.dropFirst() {
                let next = sample.location.applying(stroke.transform)
                distance = min(distance, ShapeRecognizer.distance(point, toSegment: previous, next))
                previous = next
            }
            let width = ShapeReshaping.width(of: stroke) * hypot(stroke.transform.a, stroke.transform.b)
            let gap = max(0, distance - width * 0.5)
            guard gap < closest, let shape = editableShape(of: stroke) else { continue }
            closest = gap
            best = (index, shape)
            if gap < 0.1 { break }
        }
        return best
    }
}

/// HTML's transparent overlay accepts only touches on a grip. A drag changes a preview until lift.
@MainActor
final class DirectShapeControls: UIView {
    struct Selection {
        var index: Int
        var shape: SnappedShape
        var drawing: PKDrawing
    }

    var onPreview: ((PKDrawing, CGRect) -> Void)?
    var onCommit: ((PKDrawing) -> Void)?
    var onSnap: ((CGPoint) -> Void)?
    private(set) var selection: Selection?
    private(set) var preview: PKDrawing?
    private var drag: (handle: ShapeHandle, from: CGPoint)?
    private var grips: [ShapeGrip] = []
    private var snapped = false
    private var toView = CGAffineTransform.identity
    private let readout = MeasureTag()
    private var clip: CGRect = .null

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = .clear
        isOpaque = false
        let pan = GripPan(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addSubview(readout)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(index: Int, shape: SnappedShape, drawing: PKDrawing, toView transform: CGAffineTransform, clip: CGRect) {
        cancel()
        self.clip = clip
        self.toView = transform
        selection = Selection(index: index, shape: shape, drawing: drawing)
        isHidden = false
        refresh(shape)
    }

    func update(toView transform: CGAffineTransform, clip: CGRect) {
        guard let selected = selection, transform != toView || clip != self.clip else { return }
        cancel()
        self.clip = clip
        self.toView = transform
        refresh(selected.shape)
    }

    func dismiss(restoring: Bool = true) {
        if restoring { cancel() }
        preview = nil
        drag = nil
        isHidden = true
        selection = nil
    }

    func handle(at point: CGPoint) -> ShapeHandle? {
        guard let selection, !isHidden else { return nil }
        let handles = ShapeGeometry.handles(of: selection.shape)
        var nearest: ShapeHandle?
        var best: CGFloat = 23
        for (i, handle) in handles.enumerated() where i < grips.count && !grips[i].isHidden {
            let distance = ShapeRecognizer.distance(grips[i].center, point)
            if distance < best {
                best = distance
                nearest = handle
            }
        }
        return nearest
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { handle(at: point) != nil }

    @objc private func panned(_ gesture: GripPan) {
        switch gesture.state {
        case .began:
            begin(at: gesture.start(in: self))
            move(to: gesture.location(in: self))
        case .changed: move(to: gesture.location(in: self))
        case .ended: move(to: gesture.location(in: self), finishing: true)
        case .failed, .cancelled: cancel()
        default: break
        }
    }

    func begin(at point: CGPoint) {
        guard let handle = handle(at: point) else { return }
        snapped = false
        drag = (handle, point.applying(toView.inverted()))
    }

    func move(to point: CGPoint, finishing: Bool = false) {
        guard let drag, let selected = selection else { return }
        let current = point.applying(toView.inverted())
        let target = CGPoint(x: drag.handle.point.x + current.x - drag.from.x, y: drag.handle.point.y + current.y - drag.from.y)
        let shape = ShapeGeometry.moving(drag.handle, of: selected.shape, to: target, snapsAngle: true)
        let aligned = ShapeGeometry.snaps(drag.handle, of: selected.shape, to: target)
        if aligned && !snapped { onSnap?(point) }
        snapped = aligned
        replace(with: shape, finishing: finishing, near: point)
    }

    private func replace(with shape: SnappedShape, finishing: Bool, near point: CGPoint) {
        guard let selected = selection else { return }
        var strokes = selected.drawing.strokes
        guard strokes.indices.contains(selected.index),
              let changed = ShapeGeometry.reshaped(strokes[selected.index], as: shape) else { return cancel() }
        if shape == selected.shape && finishing { return cancel() }
        let old = (preview ?? selected.drawing).strokes[selected.index].renderBounds
        strokes[selected.index] = changed
        let drawing = PKDrawing(strokes: strokes)
        if finishing {
            drag = nil
            preview = nil
            onCommit?(drawing)
            show(index: selected.index, shape: shape, drawing: drawing, toView: toView, clip: clip)
        } else {
            preview = drawing
            onPreview?(drawing, old.union(changed.renderBounds))
            refresh(shape, near: point)
        }
    }

    func cancel() {
        drag = nil
        guard let selected = selection else { return }
        if let preview {
            self.preview = nil
            let dirty = preview.strokes[selected.index].renderBounds.union(selected.drawing.strokes[selected.index].renderBounds)
            onPreview?(selected.drawing, dirty)
        }
        refresh(selected.shape)
    }

    private func refresh(_ shape: SnappedShape, near point: CGPoint? = nil) {
        let tabs = ShapeTab.tabs(of: shape, origin: .zero)
        while grips.count < tabs.count {
            let grip = ShapeGrip()
            addSubview(grip)
            grips.append(grip)
        }
        for (i, grip) in grips.enumerated() {
            guard tabs.indices.contains(i) else { grip.isHidden = true; continue }
            let tab = tabs[i]
            grip.center = tab.at.applying(toView)
            grip.isHidden = !clip.isEmpty && !clip.insetBy(dx: -1, dy: -1).contains(grip.center)
            grip.colour(traitCollection)
            grip.show(tab)
            grip.onStep = { [weak self] up in
                guard let self, let selected = self.selection,
                      let new = ShapeGeometry.stepped(tab.handle, of: selected.shape, up: up) else { return }
                self.replace(with: new, finishing: true, near: tab.at.applying(self.toView))
            }
        }
        readout.show(point == nil ? nil : ShapeReadout.tag(shape), near: point ?? .zero, in: bounds)
    }
}
