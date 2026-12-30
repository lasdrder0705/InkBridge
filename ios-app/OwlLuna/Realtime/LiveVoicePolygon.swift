import Foundation
import InkBridgeKit
import PencilKit
import UIKit

/// 从当前图层的矢量笔迹读回顶点。套索变换、滚动、缩放、删除和撤销之后以现存图形为准。
struct LiveVoicePolygon {
    enum Surface {
        case paper(index: Int)
        case html
        case note(UUID, width: CGFloat)
    }

    let surface: Surface
    let date: Date
    let vertices: [CGPoint]
    let toViewport: CGAffineTransform
    var isOnNote: Bool {
        if case .note = surface { return true }
        return false
    }
    var screenVertices: [CGPoint] { vertices.map { $0.applying(toViewport) } }
    var bounds: CGRect { ShapeRecognizer.bounds(of: screenVertices) }
    var id: String { "P\(Int64((date.timeIntervalSinceReferenceDate * 1_000_000).rounded()))" }

    func promptEntry(in viewport: CGRect) -> [String: Any] {
        var entry: [String: Any] = [
            "id": id,
            "bbox_1000": SpatialLayoutSceneSummary.bbox1000(for: bounds, in: viewport),
            "vertices_1000": screenVertices.map {
                [Int((($0.x - viewport.minX) * 1000 / viewport.width).rounded()),
                 Int((($0.y - viewport.minY) * 1000 / viewport.height).rounded())]
            }
        ]
        switch surface {
        case .paper(let index): entry["page"] = index + 1
        case .note(let id, _): entry["sticky_note_id"] = id.uuidString
        case .html: break
        }
        return entry
    }

    /// 只检查与当前视口相交、具备吸附多边形的三重角点的笔画，跳过普通手写笔迹。
    static func read(
        _ strokes: [PKStroke], on surface: Surface, toViewport: CGAffineTransform, visible: CGRect
    ) -> [Self] {
        guard !visible.isEmpty else { return [] }
        var figures: [Self] = []
        for stroke in strokes.reversed() {
            let path = stroke.path
            guard path.count >= 12, path.count <= 4096, stroke.mask == nil,
                  path[0].location == path[1].location, path[1].location == path[2].location,
                  stroke.renderBounds.applying(toViewport).intersects(visible),
                  case .polygon(let corners) = ShapeGeometry.shape(of: stroke), corners.count <= 64 else { continue }
            figures.append(Self(surface: surface, date: path.creationDate, vertices: corners, toViewport: toViewport))
            if figures.count == 4 { break }
        }
        return figures
    }

    @MainActor static func read(
        note: StickyNoteAnnotation, card: StickyNoteCardView?, viewport: UIView, frame: CGRect
    ) -> [Self] {
        guard !note.isPeeled, frame.intersects(viewport.bounds),
              !note.drawingData.isEmpty, let ink = try? PKDrawing(data: note.drawingData) else { return [] }
        let scale = frame.width / max(note.rect.width, 1)
        let header = StickyNoteCardView.resolvedHeaderHeight(forCardHeight: frame.height, scale: scale)
        let body = CGRect(x: frame.minX, y: frame.minY + header, width: frame.width, height: max(0, frame.height - header))
        let origin = card?.inkOrigin(in: viewport) ?? body.origin
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y)
        return read(ink.strokes, on: .note(note.id, width: note.writableSize.width), toViewport: transform,
                    visible: body.intersection(viewport.bounds))
    }
}
