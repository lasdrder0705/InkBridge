import CoreGraphics
import InkBridgeKit

/// 原题保留完整几何，入场进度由播放时钟提供。不能沿用备图完成时缓存的终点。
enum LessonVectorBoardGeometry {
    /// 模型与几何索引用 F1、F2 作标识，板图用题干中的数学下标。
    static func vertexTitle(_ name: String) -> String {
        if (2...3).contains(name.count), let initial = name.first, initial.isASCII, initial.isUppercase,
           name.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
            return LessonMathTextFormatter.formatPlainMath("\(initial)_\(name.dropFirst())")
        }
        return LessonMathTextFormatter.formatPlainMath(name)
    }

    static func polylines(for object: LessonObject) -> [[CGPoint]] {
        var stroke = object
        if stroke.kind == .line || stroke.kind == .arrow, stroke.geometry.points.count >= 2 {
            let start = stroke.geometry.points[0], end = stroke.geometry.points[1]
            let t = min(1, max(0, stroke.visibleFraction))
            stroke.geometry.currentEnd = LessonPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
        } else if stroke.kind == .poly {
            stroke.geometry.isClosed = true
        }
        return LessonSavePayloadBuilder.samplePolylines(for: stroke)
    }

    /// 路径与笔头共用一次按弧长截取，拐点密集的角弧或椭圆不会出现笔头跑在笔迹前面。
    static func highlightedPoints(_ points: [LessonPoint], progress: Double) -> [CGPoint] {
        guard progress > 0, points.count >= 2, points.allSatisfy(\.isFinite) else { return [] }
        return LessonSavePayloadBuilder.trimPolyline(
            points.map { CGPoint(x: $0.x, y: $0.y) }, fraction: min(1, progress)
        )
    }
}

/// 按左图实际可见区域摆放短注。只避让图形、点名和已排好的标注，临时光标不会推动文字。
struct LessonVectorBadgePlacement {
    private let bounds: CGRect
    private var occupied: [CGRect] = []
    private var segments: [(CGPoint, CGPoint)] = []

    init(snapshot: LessonPresentationSnapshot, canvasSize: CGSize, scale: CGFloat, origin: CGPoint) {
        let margin = min(8, min(canvasSize.width, canvasSize.height) * 0.05)
        bounds = CGRect(origin: .zero, size: canvasSize).insetBy(dx: margin, dy: margin)
        func mapped(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
        func dot(_ p: LessonPoint) -> CGRect {
            let point = mapped(p.x, p.y)
            return CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
        }
        for label in snapshot.visibleVertexLabels {
            let box = label.box
            occupied.append(CGRect(origin: mapped(box.x, box.y), size: CGSize(
                width: box.width * scale, height: box.height * scale
            )).insetBy(dx: -3, dy: -3))
            occupied.append(dot(label.vertex))
        }
        for var object in snapshot.visibleObjects where object.status != .erased && object.status != .rejected {
            guard let start = object.geometry.points.first else { continue }
            if object.kind == .point {
                occupied.append(dot(start))
            } else if object.kind == .text, let text = object.geometry.text {
                let font = max(12, (object.geometry.fontSize ?? 20) * scale)
                let p = mapped(start.x, start.y)
                occupied.append(CGRect(x: p.x, y: p.y - font * 1.3, width: font * CGFloat(text.count), height: font * 1.3))
            } else {
                object.visibleFraction = 1
                for polyline in LessonVectorBoardGeometry.polylines(for: object) {
                    let line = polyline.map { mapped($0.x, $0.y) }
                    segments.append(contentsOf: zip(line, line.dropFirst()))
                }
            }
        }
        for visual in snapshot.activeSyncVisuals where visual.zone == .zoneVisual &&
            [.drawSegment, .drawAuxLine, .dashedAlign].contains(visual.op) {
            let line = visual.points.map { mapped($0.x, $0.y) }
            segments.append(contentsOf: zip(line, line.dropFirst()))
        }
    }

    mutating func place(size: CGSize, by anchor: CGPoint) -> CGRect {
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let directions: [(CGFloat, CGFloat)] = [
            (0, -1), (0, 1), (1, 0), (-1, 0), (1, -1), (-1, -1), (1, 1), (-1, 1)
        ]
        var best = CGRect.zero
        var bestCost = CGFloat.infinity
        for gap: CGFloat in [8, 22] {
            for (dx, dy) in directions {
                let x = anchor.x + (width / 2 + gap) * dx - width / 2
                let y = anchor.y + (height / 2 + gap) * dy - height / 2
                let box = CGRect(
                    x: min(max(bounds.minX, x), bounds.maxX - width),
                    y: min(max(bounds.minY, y), bounds.maxY - height),
                    width: width, height: height
                )
                let pad = box.insetBy(dx: -3, dy: -3)
                var cost = hypot(box.midX - anchor.x, box.midY - anchor.y)
                if pad.contains(anchor) { cost += 500 }
                for obstacle in occupied where pad.intersects(obstacle) {
                    let overlap = pad.intersection(obstacle)
                    cost += 120 + overlap.width * overlap.height
                }
                if cost >= bestCost { continue }
                if segments.contains(where: { a, b in Self.crosses(a, b, pad) }) { cost += 70 }
                if cost < bestCost {
                    bestCost = cost
                    best = box
                }
            }
        }
        occupied.append(best)
        return best
    }

    private static func crosses(_ a: CGPoint, _ b: CGPoint, _ box: CGRect) -> Bool {
        guard min(a.x, b.x) <= box.maxX, max(a.x, b.x) >= box.minX,
              min(a.y, b.y) <= box.maxY, max(a.y, b.y) >= box.minY else { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        let distance = abs((box.midX - a.x) * dy - (box.midY - a.y) * dx)
        return distance <= (box.width * abs(dy) + box.height * abs(dx)) / 2
    }
}
