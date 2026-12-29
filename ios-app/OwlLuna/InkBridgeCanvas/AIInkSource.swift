import InkBridgeKit
import PencilKit
import UIKit

/// A result is tied to a specific layer and the exact ink it saw, including transforms and masks.
struct AIInkSource: Hashable, Sendable {
    let documentID: UUID
    let layer: String
    let indices: [Int]
    let selectedData: Data
    let bounds: CGRect
    private let strokeSignatures: [Int]

    init?(documentID: UUID, layer: String, drawing: PKDrawing, indices: [Int],
          scrollLayout: CoursewareScrollLayout? = nil) {
        let unique = Set(indices)
        guard !unique.isEmpty, unique.allSatisfy(drawing.strokes.indices.contains) else { return nil }
        // Sign the unmodified strokes for replacement. Render them in their on-screen
        // arrangement even when the marks were written at different scroll positions.
        let selected = drawing.keepingStrokes(at: unique)
        let ink = scrollLayout?.projected(selected) ?? selected
        if let scrollLayout {
            for stroke in ink.strokes {
                if let clip = scrollLayout.clip(for: stroke), !clip.contains(stroke.renderBounds) { return nil }
            }
        }
        guard !ink.bounds.isEmpty, !ink.bounds.isInfinite else { return nil }
        self.documentID = documentID
        self.layer = layer
        self.indices = unique.sorted()
        selectedData = ink.dataRepresentation()
        strokeSignatures = self.indices.map { Self.signature(drawing.strokes[$0]) }
        bounds = ink.bounds
    }

    /// PencilKit serializes a fresh drawing identifier even for the same strokes. Compare the actual ink instead.
    private static func signature(_ stroke: PKStroke) -> Int {
        var hash = Hasher()
        hash.combine(stroke.ink.inkType.rawValue)
        hash.combine(stroke.ink.color)
        hash.combine(stroke.randomSeed)
        hash.combine(stroke.path.creationDate)
        let t = stroke.transform
        for value in [t.a, t.b, t.c, t.d, t.tx, t.ty] { hash.combine(value) }
        if let mask = stroke.mask {
            mask.cgPath.applyWithBlock { ptr in
                let segment = ptr.pointee
                hash.combine(segment.type.rawValue)
                let count: Int = switch segment.type {
                case .closeSubpath: 0
                case .addCurveToPoint: 3
                case .addQuadCurveToPoint: 2
                default: 1
                }
                for index in 0..<count { hash.combine(segment.points[index]) }
            }
        }
        for sample in stroke.path {
            hash.combine(sample.location)
            hash.combine(sample.size)
            hash.combine(sample.opacity)
            hash.combine(sample.force)
            hash.combine(sample.azimuth)
            hash.combine(sample.altitude)
        }
        return hash.finalize()
    }

    /// Newly added strokes may stay. Never infer a replacement from the current selection or from a rectangle again.
    func matches(documentID: UUID, layer: String, drawing: PKDrawing, selection: [Int]) -> Bool {
        guard self.documentID == documentID, self.layer == layer,
              selection.isEmpty || indices == selection.sorted(),
              indices.allSatisfy(drawing.strokes.indices.contains) else { return false }
        let strokes = drawing.strokes
        return indices.map { Self.signature(strokes[$0]) } == strokeSignatures
    }

    static func capture(in rect: CGRect, documentID: UUID, layer: String, drawing: PKDrawing) -> AIInkSource? {
        let indices = drawing.strokes.indices.filter { index in
            let bounds = drawing.strokes[index].renderBounds
            guard !bounds.isEmpty else { return false }
            let intersection = bounds.intersection(rect)
            return !intersection.isEmpty && intersection.width * intersection.height >= 0.9 * bounds.width * bounds.height
        }
        return AIInkSource(documentID: documentID, layer: layer, drawing: drawing, indices: indices)
    }
}

struct AILassoCapture {
    let sources: [AIInkSource]
    let viewportRect: CGRect

    /// Render only the selected ink. A rectangular screenshot would also send neighbouring notes or the underlying PDF.
    @MainActor
    func imageData() -> Data? {
        guard !sources.isEmpty else { return nil }
        let drawings = sources.compactMap { try? PKDrawing(data: $0.selectedData) }
        guard drawings.count == sources.count else { return nil }
        let margin: CGFloat = 12
        let width = (sources.map(\.bounds.width).max() ?? 0) + 2 * margin
        let height = sources.reduce(margin) { $0 + $1.bounds.height + margin }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(3, 2400 / max(width, height))
        format.opaque = true
        let color = AIInkCaptureCoordinator.averageInkColor(from: drawings.flatMap {
            $0.strokes.map { ($0.ink.color, 1.0) }
        }) ?? .black
        let needsDark = AIInkCaptureCoordinator.theme(forInkColor: color) == .dark
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            (needsDark ? UIColor.black : UIColor.white).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            var top = margin
            for drawing in drawings {
                let bounds = drawing.bounds
                let transform = CGAffineTransform(translationX: margin - bounds.minX, y: top - bounds.minY)
                UnifiedInkRenderer.draw(drawing: drawing, transform: transform,
                                        visibleRect: CGRect(origin: .zero, size: size), in: ctx.cgContext)
                top += bounds.height + margin
            }
        }
    }
}
