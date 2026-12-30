import CoreGraphics
import Foundation

/// 在等距的纸面或便签局部坐标中求圆。视口的 x、y 千分尺比例不同，不能直接用于欧氏距离。
public enum PolygonCircleConstruction: String, Codable, Sendable {
    case incircle, circumcircle

    public var title: String { self == .incircle ? "内切圆" : "外接圆" }

    public static func parse(_ text: String?) -> Self? {
        switch text?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "incircle", "inscribed_circle", "内切圆", "内接圆": return .incircle
        case "circumcircle", "circumscribed_circle", "外接圆": return .circumcircle
        default: return nil
        }
    }

    /// 兼容没有传 construction 的旧模型。只有明确的补图意图才会触发自动构造。
    public static func requested(in text: String) -> [Self] {
        let s = text.lowercased().filter { !$0.isWhitespace }
        guard !["不要画", "别画", "不用画", "只讲", "另画", "另外画", "换一个", "旁边画"].contains(where: s.contains) else { return [] }
        let outer = s.contains("外接圆") || s.contains("circumcircle")
        let inner = s.contains("内切圆") || s.contains("内接圆") || s.contains("incircle")
        let both = s.contains("内外接圆") || s.contains("内切圆和外接圆") || s.contains("外接圆和内切圆")
        if both || (outer && inner) { return [.circumcircle, .incircle] }
        if outer { return [.circumcircle] }
        if inner { return [.incircle] }
        return []
    }

    public struct Circle: Equatable, Sendable {
        public let center: CGPoint
        public let radius: CGFloat

        public var bounds: CGRect {
            CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }

    /// 外接圆解垂直平分线，内切圆解向内的等距直线。验证全部边和顶点，拒绝近似拟合。
    public func resolve(vertices: [CGPoint]) -> Circle? {
        guard (3...64).contains(vertices.count), let origin = vertices.first,
              vertices.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let points = vertices.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
        let extent = points.reduce(CGFloat.zero) { max($0, hypot($1.x, $1.y)) }
        guard extent.isFinite, extent > 0.001 else { return nil }
        // PencilKit 持久化使用浮点数，经过缩放、旋转、序列化后允许亚像素误差。
        let tolerance = max(0.005, extent * 0.00005)
        func dot(_ p: CGPoint, _ q: CGPoint) -> CGFloat { p.x * q.x + p.y * q.y }
        func difference(_ p: CGPoint, _ q: CGPoint) -> CGPoint { CGPoint(x: p.x - q.x, y: p.y - q.y) }
        let edges = points.indices.map { difference(points[($0 + 1) % points.count], points[$0]) }
        guard edges.allSatisfy({ hypot($0.x, $0.y) > tolerance }) else { return nil }
        let area2 = points.indices.reduce(CGFloat.zero) { $0 + points[$1].x * edges[$1].y - points[$1].y * edges[$1].x }
        guard abs(area2) > extent * tolerance else { return nil }
        let sign: CGFloat = area2 > 0 ? 1 : -1
        let normals = edges.map { edge in
            let factor = sign / hypot(edge.x, edge.y)
            return CGPoint(x: -edge.y * factor, y: edge.x * factor)
        }
        var equations: [(normal: CGPoint, offset: CGFloat)] = []
        for i in 1..<points.count {
            switch self {
            case .circumcircle:
                equations.append((points[i], dot(points[i], points[i]) / 2))
            case .incircle:
                equations.append((difference(normals[i], normals[0]), dot(normals[i], points[i])))
            }
        }
        // 使用夹角较大的两条约束，避免前三点近乎共线时损失精度。
        var best: CGFloat = 0
        var center = CGPoint.zero
        for i in equations.indices {
            let a = equations[i]
            for b in equations.dropFirst(i + 1) {
                let det = a.normal.x * b.normal.y - b.normal.x * a.normal.y
                guard abs(det) > best else { continue }
                best = abs(det)
                center = CGPoint(x: (a.offset * b.normal.y - b.offset * a.normal.y) / det,
                                 y: (a.normal.x * b.offset - b.normal.x * a.offset) / det)
            }
        }
        guard best > 1e-9, center.x.isFinite, center.y.isFinite else { return nil }
        let radius = self == .circumcircle ? hypot(center.x, center.y) : dot(normals[0], center)
        guard radius.isFinite, radius > tolerance else { return nil }
        for i in points.indices {
            let delta = difference(center, points[i])
            switch self {
            case .circumcircle:
                guard abs(hypot(delta.x, delta.y) - radius) <= tolerance else { return nil }
            case .incircle:
                let along = dot(delta, edges[i]) / dot(edges[i], edges[i])
                guard abs(dot(normals[i], delta) - radius) <= tolerance,
                      along >= -1e-6, along <= 1.000001,
                      points.allSatisfy({ dot(normals[i], difference($0, points[i])) >= -tolerance }) else { return nil }
            }
        }
        return Circle(center: CGPoint(x: center.x + origin.x, y: center.y + origin.y), radius: radius)
    }
}

extension StrokeSynthesizer {
    /// 关联图形的圆使用实际落墨坐标，不参与新图的居中、避让、缩放或换行。
    public static func synthesizeConstructionCircle(
        _ circle: PolygonCircleConstruction.Circle,
        colorHex: String,
        lineWidth: CGFloat,
        dashed: Bool = false
    ) -> [SynthesizedStroke] {
        let points = snappedEllipsePoints(center: circle.center, rx: circle.radius, ry: circle.radius, rotationRad: 0, steps: 96)
        return emitShapeStrokes(points, colorHex: colorHex, lineWidth: lineWidth, dashed: dashed, snapped: !dashed)
    }
}
