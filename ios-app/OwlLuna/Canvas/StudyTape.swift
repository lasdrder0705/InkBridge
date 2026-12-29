import UIKit
import InkBridgeKit

extension TapeColor {
    static func from(style: TapeStyle) -> TapeColor {
        switch style {
        case .classicCream: return .mustard
        case .blueprintGrid: return .sky
        case .stripedAmber: return .rose
        case .slateMinimal, .sageDot: return .sage
        }
    }

    var displayName: String {
        switch self {
        case .mustard: return "奶油斜纹"
        case .sky: return "蓝图方格"
        case .rose: return "琥珀条纹"
        case .sage: return "青灰极简"
        }
    }

    var fill: UIColor {
        switch self {
        case .mustard: UIColor(hex: 0xF5E6B8)
        case .sky: UIColor(hex: 0xD6E7FA)
        case .rose: UIColor(hex: 0xF7D488)
        case .sage: UIColor(hex: 0xDCE3EC)
        }
    }

    var edge: UIColor {
        switch self {
        case .mustard: UIColor(hex: 0xB89242)
        case .sky: UIColor(hex: 0x4D80C4)
        case .rose: UIColor(hex: 0xC67E26)
        case .sage: UIColor(hex: 0x6B798E)
        }
    }
}

/// Study tape: a strip of washi tape with pinked ends that hides what is under it. Lifted, only its outline is left,
/// so what it covered can be read and the tape can be found again. Thread-safe.
enum TapeArt {
    static let defaultSize = CGSize(width: 200, height: 30)

    static func outline(in rect: CGRect) -> CGPath {
        let teeth = max(3, Int((rect.height / 6).rounded())), step = rect.height / CGFloat(teeth)
        let depth = min(step * 0.6, rect.width / 8)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        for tooth in 0..<teeth {
            path.addLine(to: CGPoint(x: rect.maxX - depth, y: rect.minY + (CGFloat(tooth) + 0.5) * step))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + CGFloat(tooth + 1) * step))
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        for tooth in 0..<teeth {
            path.addLine(to: CGPoint(x: rect.minX + depth, y: rect.maxY - (CGFloat(tooth) + 0.5) * step))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - CGFloat(tooth + 1) * step))
        }
        path.closeSubpath()
        return path
    }

    /// Draws in a y-down context.
    static func draw(_ color: TapeColor, lifted: Bool = false, in ctx: CGContext, rect: CGRect) {
        let unit = max(rect.height / defaultSize.height, 0.2)
        let shape = outline(in: rect)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if lifted {
            ctx.addPath(shape)
            ctx.setFillColor(color.fill.withAlphaComponent(0.14).cgColor)
            ctx.fillPath()
            ctx.addPath(shape)
            ctx.setStrokeColor(color.edge.cgColor)
            ctx.setLineWidth(1.5 * unit)
            ctx.setLineJoin(.round)
            ctx.setLineDash(phase: 0, lengths: [5 * unit, 4 * unit])
            ctx.strokePath()
            return
        }
        ctx.addPath(shape)
        ctx.clip()
        ctx.setFillColor(color.fill.cgColor)
        ctx.fill(rect)
        // 四种胶带纹理 1:1 对齐 ToolStylePopoverView：奶油斜纹 / 蓝图方格 / 琥珀条纹 / 青灰极简
        switch color {
        case .mustard:
            // 奶油斜纹
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(3.2 * unit)
            let lean = rect.height * 0.8, gap = 13 * unit
            var x = rect.minX - lean
            while x < rect.maxX {
                ctx.move(to: CGPoint(x: x, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: x + lean, y: rect.minY))
                x += gap
            }
            ctx.strokePath()
        case .sky:
            // 蓝图方格
            ctx.setStrokeColor(color.edge.withAlphaComponent(0.24).cgColor)
            ctx.setLineWidth(0.95 * unit)
            let cell = max(8 * unit, 5)
            var x = rect.minX + cell
            while x < rect.maxX {
                ctx.move(to: CGPoint(x: x, y: rect.minY))
                ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += cell
            }
            var y = rect.minY + cell
            while y < rect.maxY {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += cell
            }
            ctx.strokePath()
        case .rose:
            // 琥珀宽斜纹
            ctx.setStrokeColor(color.edge.withAlphaComponent(0.26).cgColor)
            ctx.setLineWidth(4.5 * unit)
            let lean = rect.height * 0.85, gap = 12 * unit
            var x = rect.minX - lean
            while x < rect.maxX {
                ctx.move(to: CGPoint(x: x, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: x + lean, y: rect.minY))
                x += gap
            }
            ctx.strokePath()
        case .sage:
            // 青灰极简横线
            ctx.setStrokeColor(color.edge.withAlphaComponent(0.20).cgColor)
            ctx.setLineWidth(1.0 * unit)
            let rowGap = max(7.0 * unit, 4)
            var y = rect.minY + rowGap
            while y < rect.maxY - 2 * unit {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += rowGap
            }
            ctx.strokePath()
        }
        ctx.setFillColor(color.edge.withAlphaComponent(0.22).cgColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 2 * unit, width: rect.width, height: 2 * unit))
    }
}
