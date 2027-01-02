import SwiftUI
import CoreText

/// The colours a template draws with on a given paper; grids and dots use the line colour at their own alpha.
struct TemplateInk {
    let line: UIColor
    let accent: UIColor
    let strong: UIColor
    var grid: CGFloat = 0.35
    var dots: CGFloat = 0.9

    /// At `night` light paper is shown dark, and is ruled as Charcoal is.
    static func `for`(_ color: PaperColor, night: Bool = false) -> TemplateInk {
        switch night && !color.isDark ? .charcoal : color {
        case .white, .ivory, .yellow, .gray:
            TemplateInk(line: UIColor(red: 0.55, green: 0.68, blue: 0.84, alpha: 0.55),
                        accent: UIColor(red: 0.9, green: 0.35, blue: 0.35, alpha: 0.45), strong: UIColor(white: 0.35, alpha: 0.7))
        case .charcoal:
            TemplateInk(line: UIColor(white: 1, alpha: 0.16), accent: UIColor(red: 1, green: 0.45, blue: 0.45, alpha: 0.35),
                        strong: UIColor(white: 1, alpha: 0.3), grid: 0.12, dots: 0.35)
        case .kraft:
            TemplateInk(line: UIColor(red: 0.42, green: 0.31, blue: 0.19, alpha: 0.45), accent: UIColor(red: 0.72, green: 0.24, blue: 0.18, alpha: 0.45),
                        strong: UIColor(red: 0.3, green: 0.21, blue: 0.12, alpha: 0.72), grid: 0.3, dots: 0.6)
        case .sage:
            TemplateInk(line: UIColor(red: 0.3, green: 0.45, blue: 0.35, alpha: 0.45), accent: UIColor(red: 0.75, green: 0.3, blue: 0.3, alpha: 0.4),
                        strong: UIColor(red: 0.2, green: 0.3, blue: 0.23, alpha: 0.72), grid: 0.3, dots: 0.7)
        case .blush:
            TemplateInk(line: UIColor(red: 0.7, green: 0.42, blue: 0.44, alpha: 0.4), accent: UIColor(red: 0.78, green: 0.28, blue: 0.3, alpha: 0.45),
                        strong: UIColor(red: 0.42, green: 0.22, blue: 0.24, alpha: 0.72), grid: 0.32, dots: 0.7)
        case .chalkboard:
            TemplateInk(line: UIColor(white: 1, alpha: 0.2), accent: UIColor(red: 0.91, green: 0.69, blue: 0.14, alpha: 0.45),
                        strong: UIColor(white: 1, alpha: 0.5), grid: 0.12, dots: 0.35)
        }
    }
}

private extension UIColor {
    func faded(_ factor: CGFloat) -> UIColor { withAlphaComponent(min(1, cgColor.alpha * factor)) }
}

extension PaperTemplate {
    /// The gap between the lines written on, in units of an 800-wide page; 0 for paper without an even ruling.
    var lineGap: CGFloat {
        switch self {
        case .grid, .dotted, .coordinate: 26
        case .narrowRuled: 28
        case .cornell, .mistakeLog: 30
        case .standardRuled: 33
        case .wideRuled, .checklist: 38
        default: 0
        }
    }

    /// 是否支持方格/点阵/坐标纸柔和网格吸附。
    var supportsGridSnap: Bool {
        self == .grid || self == .dotted || self == .coordinate
    }

    /// 计算点在方格本、点阵本或坐标纸上的柔和吸附格点（与实际绘制间距和原点完全同源；超出柔和半径返回 nil）。
    static func gridSnapPoint(
        near point: CGPoint,
        in pageSize: CGSize,
        template: PaperTemplate,
        radius: CGFloat = 6.0
    ) -> CGPoint? {
        guard pageSize.width > 0, pageSize.height > 0, radius > 0 else { return nil }
        let unit = pageSize.width / 800
        guard unit > 0 else { return nil }

        switch template {
        case .grid, .dotted:
            let spacing = 26 * unit
            guard spacing > 0 else { return nil }
            let col = max(1, Int((point.x / spacing).rounded()))
            let row = max(1, Int((point.y / spacing).rounded()))
            var gx = CGFloat(col) * spacing
            if gx >= pageSize.width { gx = max(spacing, CGFloat(col - 1) * spacing) }
            var gy = CGFloat(row) * spacing
            if gy >= pageSize.height { gy = max(spacing, CGFloat(row - 1) * spacing) }
            guard gx < pageSize.width, gy < pageSize.height else { return nil }
            return hypot(point.x - gx, point.y - gy) <= radius ? CGPoint(x: gx, y: gy) : nil

        case .coordinate:
            let step = 20 * unit
            guard step > 0 else { return nil }
            let originX = (pageSize.width * 0.5 / step).rounded() * step
            let originY = (pageSize.height * 0.5 / step).rounded() * step
            let gx = originX + ((point.x - originX) / step).rounded() * step
            let gy = originY + ((point.y - originY) / step).rounded() * step
            guard gx >= 0, gx <= pageSize.width, gy >= 0, gy <= pageSize.height else { return nil }
            return hypot(point.x - gx, point.y - gy) <= radius ? CGPoint(x: gx, y: gy) : nil

        default:
            return nil
        }
    }

    /// 对方格本、点阵本或坐标纸上的识别图形（直线、矩形/多边形、圆/椭圆、三点曲线）端点与控制点应用柔和格点吸附。
    static func softSnapShape(
        _ shape: SnappedShape,
        in pageSize: CGSize,
        template: PaperTemplate,
        radius: CGFloat = 6.0
    ) -> SnappedShape {
        guard template.supportsGridSnap else { return shape }
        func snap(_ p: CGPoint) -> CGPoint {
            gridSnapPoint(near: p, in: pageSize, template: template, radius: radius) ?? p
        }
        switch shape {
        case .line(let a, let b):
            let sa = snap(a), sb = snap(b)
            guard hypot(sb.x - sa.x, sb.y - sa.y) >= 8 else { return shape }
            return .line(sa, sb)
        case .arrow(let a, let b, let head):
            let sa = snap(a), sb = snap(b)
            guard hypot(sb.x - sa.x, sb.y - sa.y) >= 8 else { return shape }
            return .arrow(sa, sb, head: head)
        case .polygon(let corners):
            let snapped = corners.map(snap)
            return .polygon(snapped)
        case .polyline(let pts):
            return .polyline(pts.map(snap))
        case .ellipse(let center, let radii, let rotation):
            let sc = snap(center)
            return .ellipse(center: sc, radii: radii, rotation: rotation)
        case .curve(let start, let mid, let end):
            let ss = snap(start), sm = snap(mid), se = snap(end)
            guard hypot(se.x - ss.x, se.y - ss.y) >= 8 else { return shape }
            return .curve(start: ss, mid: sm, end: se)
        }
    }
}

private extension PaperTemplate {
    /// The gap a whiteboard rules this paper at; 0 for the papers a board doesn't rule.
    var boardGap: CGFloat {
        switch self {
        case .grid, .dotted, .standardRuled, .narrowRuled, .wideRuled: lineGap
        default: 0
        }
    }
}

extension PageRenderer {
    /// A whiteboard's rules have no margins and never end: the same gaps as a Letter page, drawn only inside the clip.
    /// `origin` is where the piece being drawn sits on its board, so the rules stay under the ink they were under.
    /// Zoomed far out, every second or fourth rule is left out rather than run together.
    static func drawBoardPaper(_ template: PaperTemplate, color: PaperColor, origin: CGPoint, scale: CGFloat, in ctx: CGContext, night: Bool = false) {
        let gap = template.boardGap
        let unit = Whiteboard.unit * scale, clip = ctx.boundingBoxOfClipPath
        guard gap > 0, unit > 0, !clip.isNull, !clip.isInfinite else { return }
        let pixels = abs(ctx.ctm.a) + abs(ctx.ctm.b)
        var step = gap * unit
        while step * pixels < 14 { step *= 2 }
        let visible = clip.insetBy(dx: -2 * unit - 2, dy: -2 * unit - 2)
        func marks(from low: CGFloat, to high: CGFloat, offset: CGFloat) -> [CGFloat] {
            let first = Int(((low + offset) / step).rounded(.down)), last = Int(((high + offset) / step).rounded(.up))
            return last - first > 4000 ? [] : (first...last).map { CGFloat($0) * step - offset }
        }
        let xs = marks(from: visible.minX, to: visible.maxX, offset: origin.x * scale)
        let ys = marks(from: visible.minY, to: visible.maxY, offset: origin.y * scale)
        let ink = TemplateInk.for(color, night: night)
        ctx.saveGState()
        ctx.setLineWidth(max(0.5, unit))
        switch template {
        case .dotted:
            let r = max(0.8, 1.6 * unit)
            ctx.setFillColor(ink.line.withAlphaComponent(ink.dots).cgColor)
            for y in ys { for x in xs { ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) } }
        case .grid:
            for x in xs {
                ctx.move(to: CGPoint(x: x, y: visible.minY))
                ctx.addLine(to: CGPoint(x: x, y: visible.maxY))
            }
            fallthrough
        default:
            for y in ys {
                ctx.move(to: CGPoint(x: visible.minX, y: y))
                ctx.addLine(to: CGPoint(x: visible.maxX, y: y))
            }
            ctx.setStrokeColor((template == .grid ? ink.line.withAlphaComponent(ink.grid) : ink.line).cgColor)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// Rules scale with the page width (v1's 800-unit grid); only rules inside the clip are drawn.
    static func drawTemplate(_ template: PaperTemplate, color: PaperColor, in ctx: CGContext, size: CGSize, night: Bool = false) {
        let unit = size.width / 800
        let ink = TemplateInk.for(color, night: night)
        let rules = TemplateRules(ctx: ctx, size: size)
        let width = size.width, height = size.height
        ctx.saveGState()
        ctx.setLineWidth(max(0.5, unit))

        switch template {
        case .blank:
            break
        case .standardRuled, .narrowRuled, .wideRuled:
            rules.hLines(rules.steps(from: 120 * unit, by: template.lineGap * unit) { $0 < height - 20 * unit }, from: 0, to: width)
            rules.stroke(ink.line)
            rules.vLines([104 * unit], from: 0, to: height)
            rules.stroke(ink.accent)
        case .mistakeLog:
            drawMistakeLog(rules, ink: ink, unit: unit)
        case .coordinate:
            drawCoordinatePaper(rules, ink: ink, unit: unit)
        case .grid:
            let spacing = 26 * unit
            rules.vLines(rules.steps(from: spacing, by: spacing) { $0 < width }, from: 0, to: height)
            rules.hLines(rules.steps(from: spacing, by: spacing) { $0 < height }, from: 0, to: width)
            rules.stroke(ink.line.withAlphaComponent(ink.grid))
        case .dotted:
            let spacing = 26 * unit
            ctx.setFillColor(ink.line.withAlphaComponent(ink.dots).cgColor)
            rules.dotGrid(xs: rules.steps(from: spacing, by: spacing) { $0 < width },
                          ys: rules.steps(from: spacing, by: spacing) { $0 < height }, radius: max(0.8, 1.6 * unit))
        case .cornell:
            let summaryTop = height * 0.8
            let cueRight = 240 * unit
            rules.hLines(rules.steps(from: 120 * unit, by: template.lineGap * unit) { $0 < summaryTop }, from: cueRight, to: width)
            rules.stroke(ink.line)
            ctx.setLineWidth(max(1, 2 * unit))
            rules.hLines([90 * unit], from: 0, to: width)
            rules.vLines([cueRight], from: 90 * unit, to: summaryTop)
            rules.hLines([summaryTop], from: 0, to: width)
            rules.stroke(ink.accent)
        case .music:
            let staffGap = 10 * unit
            let staffHeight = staffGap * 4
            let tops = rules.steps(from: 100 * unit, by: staffHeight + 60 * unit) { $0 + staffHeight < height - 60 * unit }
            rules.hLines(tops.flatMap { top in (0..<5).map { top + CGFloat($0) * staffGap } }, from: 60 * unit, to: width - 60 * unit)
            rules.stroke(ink.strong)
        case .engineering:
            drawEngineering(rules, ink: ink, unit: unit)
        case .isometric:
            let spacing = 24.25 * unit
            rules.vLines(rules.multiples(of: spacing, below: width), from: 0, to: height)
            rules.diagonalFamily(angle: .pi / 6, spacing: spacing)
            rules.diagonalFamily(angle: -.pi / 6, spacing: spacing)
            rules.stroke(ink.line.withAlphaComponent(ink.grid))
        case .checklist:
            let ys = rules.steps(from: 120 * unit, by: template.lineGap * unit) { $0 < height - 20 * unit }
            rules.hLines(ys, from: 0, to: width)
            rules.stroke(ink.line)
            rules.boxes(ys.map { CGRect(x: 36 * unit, y: $0 - 20 * unit, width: 14 * unit, height: 14 * unit) }, corner: 2.5 * unit)
            ctx.setLineWidth(max(0.75, 1.25 * unit))
            rules.stroke(ink.strong)
            ctx.setLineWidth(max(0.5, unit))
            rules.vLines([72 * unit], from: 0, to: height)
            rules.stroke(ink.accent)
        case .penmanship:
            drawPenmanship(rules, ink: ink, unit: unit)
        case .dayPlanner:
            drawDayPlanner(rules, ink: ink, unit: unit)
        case .weekPlanner:
            drawWeekPlanner(rules, ink: ink, unit: unit)
        case .storyboard:
            drawStoryboard(rules, ink: ink, unit: unit)
        }
        ctx.restoreGState()
    }

    private static func drawEngineering(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let step = 18 * unit, left = 40 * unit, top = 80 * unit
        let rows = max(1, Int((rules.size.height - 40 * unit - top) / step))
        let xs = (0...40).map { left + CGFloat($0) * step }, ys = (0...rows).map { top + CGFloat($0) * step }
        let right = xs[xs.count - 1], bottom = ys[ys.count - 1]
        func isMajor(_ index: Int, of count: Int) -> Bool { index % 5 == 0 || index == count - 1 }
        rules.vLines(xs.indices.filter { !isMajor($0, of: xs.count) }.map { xs[$0] }, from: top, to: bottom)
        rules.hLines(ys.indices.filter { !isMajor($0, of: ys.count) }.map { ys[$0] }, from: left, to: right)
        rules.stroke(ink.line.faded(0.5))
        rules.vLines(xs.indices.filter { isMajor($0, of: xs.count) }.map { xs[$0] }, from: top, to: bottom)
        rules.hLines(ys.indices.filter { isMajor($0, of: ys.count) }.map { ys[$0] }, from: left, to: right)
        rules.stroke(ink.line)
        rules.ctx.setLineWidth(max(0.75, 1.5 * unit))
        rules.hLines([60 * unit], from: left, to: right)
        rules.stroke(ink.accent)
    }

    private static func drawPenmanship(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, width = rules.size.width
        let band = 20 * unit
        let groups = rules.steps(from: 110 * unit, by: band * 3 + 24 * unit) { $0 + band * 3 < rules.size.height - 20 * unit }
        rules.hLines(groups, from: 0, to: width)
        rules.stroke(ink.line.faded(0.9))
        rules.hLines(groups.map { $0 + band * 3 }, from: 0, to: width)
        rules.stroke(ink.line.faded(0.64))
        ctx.setLineWidth(max(0.75, 1.5 * unit))
        rules.hLines(groups.map { $0 + band * 2 }, from: 0, to: width)
        rules.stroke(ink.line)
        ctx.saveGState()
        ctx.setLineWidth(max(0.5, unit))
        ctx.setLineDash(phase: 0, lengths: [6 * unit, 4 * unit])
        rules.hLines(groups.map { $0 + band }, from: 0, to: width)
        rules.stroke(ink.line)
        ctx.restoreGState()
        rules.vLines([72 * unit], from: 0, to: rules.size.height)
        rules.stroke(ink.accent)
    }

    private static func drawDayPlanner(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, width = rules.size.width
        let top = 130 * unit, bottom = rules.size.height - 40 * unit
        let hour = (bottom - top) / 15
        let hourRules = (0...15).map { top + CGFloat($0) * hour }
        rules.hLines(hourRules, from: 104 * unit, to: 540 * unit)
        rules.vLines([560 * unit], from: 100 * unit, to: bottom)
        let boxRules = (0..<6).map { 150 * unit + CGFloat($0) * 38 * unit }
        let notesTop = boxRules[boxRules.count - 1] + 68 * unit
        rules.hLines(boxRules + rules.steps(from: notesTop, by: 30 * unit) { $0 <= bottom }, from: 576 * unit, to: 776 * unit)
        rules.stroke(ink.line)

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(max(0.75, 1.25 * unit))
        ctx.setLineDash(phase: 0, lengths: [0, 5 * unit])
        rules.hLines((0..<15).map { top + (CGFloat($0) + 0.5) * hour }, from: 104 * unit, to: 540 * unit)
        rules.stroke(ink.line)
        ctx.restoreGState()

        ctx.setLineWidth(max(0.75, 1.25 * unit))
        rules.boxes(boxRules.map { CGRect(x: 576 * unit, y: $0 - 20 * unit, width: 14 * unit, height: 14 * unit) }, corner: 2.5 * unit)
        rules.stroke(ink.strong)
        ctx.setLineWidth(max(1, 2 * unit))
        rules.hLines([100 * unit], from: 0, to: width)
        rules.stroke(ink.accent)

        let labels = TemplateText.labels()
        for (index, y) in hourRules.dropLast().enumerated() {
            TemplateText.draw(labels.hours[index], size: 13 * unit, color: ink.strong, at: CGPoint(x: 88 * unit, y: y + 14 * unit),
                              alignment: .right, in: rules)
        }
    }

    private static func drawWeekPlanner(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, size = rules.size
        let (columns, rows) = size.height >= size.width ? (2, 4) : (4, 2)
        let margin = 32 * unit, gap = 16 * unit, header = 30 * unit
        let boxWidth = (size.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let boxHeight = (size.height - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        let boxes = (0..<8).map { index in
            CGRect(x: margin + CGFloat(index % columns) * (boxWidth + gap), y: margin + CGFloat(index / columns) * (boxHeight + gap),
                   width: boxWidth, height: boxHeight)
        }
        let visible = boxes.indices.filter { boxes[$0].intersects(rules.visible) }
        ctx.setFillColor(ink.line.faded(0.18).cgColor)
        for index in visible { ctx.fill(CGRect(x: boxes[index].minX, y: boxes[index].minY, width: boxWidth, height: header)) }
        for index in visible {
            let box = boxes[index]
            rules.hLines(rules.steps(from: box.minY + header * 2, by: 30 * unit) { $0 < box.maxY - 8 * unit }, from: box.minX + 8 * unit, to: box.maxX - 8 * unit)
        }
        rules.stroke(ink.line)
        for index in visible {
            rules.boxes([boxes[index]], corner: 0)
            rules.hLines([boxes[index].minY + header], from: boxes[index].minX, to: boxes[index].maxX)
        }
        rules.stroke(ink.line.faded(0.8 / 0.55))
        let labels = TemplateText.labels().days
        for index in visible {
            TemplateText.draw(labels[index], size: 12 * unit, color: ink.strong,
                              at: CGPoint(x: boxes[index].minX + 10 * unit, y: boxes[index].minY + 19.5 * unit), alignment: .left, in: rules)
        }
    }

    private static func drawStoryboard(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, size = rules.size
        let (columns, rows) = size.height >= size.width ? (2, 3) : (3, 2)
        let margin = 40 * unit, gap = 28 * unit, captions = 44 * unit
        var frameWidth = (size.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let tallest = (size.height - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows) - captions
        frameWidth = min(frameWidth, tallest * 16 / 9)
        let frameHeight = frameWidth * 9 / 16
        let gridWidth = frameWidth * CGFloat(columns) + gap * CGFloat(columns - 1)
        let gridHeight = (frameHeight + captions) * CGFloat(rows) + gap * CGFloat(rows - 1)
        let origin = CGPoint(x: (size.width - gridWidth) / 2, y: (size.height - gridHeight) / 2)
        let frames = (0..<(columns * rows)).map { index in
            CGRect(x: origin.x + CGFloat(index % columns) * (frameWidth + gap),
                   y: origin.y + CGFloat(index / columns) * (frameHeight + captions + gap), width: frameWidth, height: frameHeight)
        }
        for frame in frames { rules.hLines([frame.maxY + 22 * unit, frame.maxY + captions], from: frame.minX, to: frame.maxX) }
        rules.stroke(ink.line)
        ctx.setLineWidth(max(0.75, 1.5 * unit))
        rules.boxes(frames, corner: 0)
        rules.stroke(ink.strong)
    }

    /// 错题本模板：顶部元信息栏（日期 / 科目 / 掌握度）+ 左栏「原题与错因」/ 右栏「正解与举一反三」+ 底部「核心方法总结」。
    private static func drawMistakeLog(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, width = rules.size.width, height = rules.size.height
        let margin = 36 * unit
        let headerBottom = 104 * unit
        let splitX = width * 0.44
        let summaryTop = height * 0.80
        let bottom = height - 36 * unit

        // 标题浅底色条
        ctx.setFillColor(ink.line.faded(0.14).cgColor)
        ctx.fill(CGRect(x: margin, y: 40 * unit, width: width - margin * 2, height: headerBottom - 40 * unit))

        // 内部横线
        let leftYs = rules.steps(from: headerBottom + 36 * unit, by: 30 * unit) { $0 < summaryTop - 10 * unit }
        rules.hLines(leftYs, from: margin + 12 * unit, to: splitX - 12 * unit)
        rules.hLines(leftYs, from: splitX + 12 * unit, to: width - margin - 12 * unit)
        let summaryYs = rules.steps(from: summaryTop + 36 * unit, by: 30 * unit) { $0 < bottom - 8 * unit }
        rules.hLines(summaryYs, from: margin + 12 * unit, to: width - margin - 12 * unit)
        rules.stroke(ink.line)

        // 外框与结构分隔线
        ctx.setLineWidth(max(1.0, 1.6 * unit))
        rules.boxes([CGRect(x: margin, y: 40 * unit, width: width - margin * 2, height: bottom - 40 * unit)], corner: 6 * unit)
        rules.hLines([headerBottom, summaryTop], from: margin, to: width - margin)
        rules.vLines([splitX], from: headerBottom, to: summaryTop)
        rules.stroke(ink.accent)

        // 中文栏目标题
        TemplateText.draw("错题记录", size: 15 * unit, color: ink.strong, at: CGPoint(x: margin + 14 * unit, y: 78 * unit), alignment: .left, in: rules)
        TemplateText.draw("日期 / 来源", size: 11.5 * unit, color: ink.strong.faded(0.75), at: CGPoint(x: width - margin - 14 * unit, y: 78 * unit), alignment: .right, in: rules)
        TemplateText.draw("原题与错因分析", size: 11.5 * unit, color: ink.strong, at: CGPoint(x: margin + 12 * unit, y: headerBottom + 22 * unit), alignment: .left, in: rules)
        TemplateText.draw("规范正解与变式", size: 11.5 * unit, color: ink.strong, at: CGPoint(x: splitX + 12 * unit, y: headerBottom + 22 * unit), alignment: .left, in: rules)
        TemplateText.draw("核心方法与避坑总结", size: 11.5 * unit, color: ink.strong, at: CGPoint(x: margin + 12 * unit, y: summaryTop + 22 * unit), alignment: .left, in: rules)
    }

    /// 数学坐标纸模板：主次分明的直角网格 + 居中粗十字坐标轴（含 X/Y 箭头与原点 O）。
    private static func drawCoordinatePaper(_ rules: TemplateRules, ink: TemplateInk, unit: CGFloat) {
        let ctx = rules.ctx, width = rules.size.width, height = rules.size.height
        let step = 20 * unit
        let originX = (width * 0.5 / step).rounded() * step
        let originY = (height * 0.5 / step).rounded() * step

        var minorXs: [CGFloat] = [], majorXs: [CGFloat] = []
        var i = -Int((originX / step).rounded(.up))
        while originX + CGFloat(i) * step <= width {
            let x = originX + CGFloat(i) * step
            if x >= 0 && x <= width {
                if i % 5 == 0 { majorXs.append(x) } else { minorXs.append(x) }
            }
            i += 1
        }
        var minorYs: [CGFloat] = [], majorYs: [CGFloat] = []
        var j = -Int((originY / step).rounded(.up))
        while originY + CGFloat(j) * step <= height {
            let y = originY + CGFloat(j) * step
            if y >= 0 && y <= height {
                if j % 5 == 0 { majorYs.append(y) } else { minorYs.append(y) }
            }
            j += 1
        }

        // 次网格线
        ctx.setLineWidth(max(0.45, 0.7 * unit))
        rules.vLines(minorXs, from: 0, to: height)
        rules.hLines(minorYs, from: 0, to: width)
        rules.stroke(ink.line.withAlphaComponent(ink.grid * 0.65))

        // 主网格线（每 5 格）
        ctx.setLineWidth(max(0.75, 1.15 * unit))
        rules.vLines(majorXs, from: 0, to: height)
        rules.hLines(majorYs, from: 0, to: width)
        rules.stroke(ink.line.withAlphaComponent(min(0.85, ink.grid * 1.45)))

        // 粗十字坐标轴与箭头
        let pad = 28 * unit
        ctx.setLineWidth(max(1.3, 2.0 * unit))
        rules.hLines([originY], from: pad, to: width - pad)
        rules.vLines([originX], from: pad, to: height - pad)
        // X 轴箭头
        let arrow = 8 * unit
        ctx.move(to: CGPoint(x: width - pad - arrow, y: originY - arrow * 0.55))
        ctx.addLine(to: CGPoint(x: width - pad, y: originY))
        ctx.addLine(to: CGPoint(x: width - pad - arrow, y: originY + arrow * 0.55))
        // Y 轴箭头
        ctx.move(to: CGPoint(x: originX - arrow * 0.55, y: pad + arrow))
        ctx.addLine(to: CGPoint(x: originX, y: pad))
        ctx.addLine(to: CGPoint(x: originX + arrow * 0.55, y: pad + arrow))
        rules.stroke(ink.strong)

        TemplateText.draw("O", size: 12 * unit, color: ink.strong, at: CGPoint(x: originX - 14 * unit, y: originY + 15 * unit), alignment: .left, in: rules)
        TemplateText.draw("x", size: 13 * unit, color: ink.strong, at: CGPoint(x: width - pad - 4 * unit, y: originY + 16 * unit), alignment: .right, in: rules)
        TemplateText.draw("y", size: 13 * unit, color: ink.strong, at: CGPoint(x: originX + 10 * unit, y: pad + 12 * unit), alignment: .left, in: rules)
    }
}

/// Adds only the rules that reach the context's clip, padded so antialiased edges and dots still meet at tile seams.
struct TemplateRules {
    let ctx: CGContext
    let size: CGSize
    let visible: CGRect

    init(ctx: CGContext, size: CGSize) {
        self.ctx = ctx
        self.size = size
        let pad = max(2 * size.width / 800, 2)
        visible = ctx.boundingBoxOfClipPath.insetBy(dx: -pad, dy: -pad)
    }

    /// Positions summed step by step, as the original loops did, so existing paper stays pixel-identical.
    func steps(from start: CGFloat, by step: CGFloat, while condition: (CGFloat) -> Bool) -> [CGFloat] {
        var values: [CGFloat] = []
        var value = start
        while condition(value) {
            values.append(value)
            value += step
        }
        return values
    }

    func multiples(of step: CGFloat, below end: CGFloat) -> [CGFloat] {
        (1..<max(1, Int((end / step).rounded(.up)))).map { CGFloat($0) * step }
    }

    func hLines(_ ys: [CGFloat], from x0: CGFloat, to x1: CGFloat) {
        guard x1 >= visible.minX, x0 <= visible.maxX else { return }
        for y in ys where y >= visible.minY && y <= visible.maxY {
            ctx.move(to: CGPoint(x: x0, y: y))
            ctx.addLine(to: CGPoint(x: x1, y: y))
        }
    }

    func vLines(_ xs: [CGFloat], from y0: CGFloat, to y1: CGFloat) {
        guard y1 >= visible.minY, y0 <= visible.maxY else { return }
        for x in xs where x >= visible.minX && x <= visible.maxX {
            ctx.move(to: CGPoint(x: x, y: y0))
            ctx.addLine(to: CGPoint(x: x, y: y1))
        }
    }

    func dotGrid(xs: [CGFloat], ys: [CGFloat], radius r: CGFloat) {
        let columns = xs.filter { $0 + r >= visible.minX && $0 - r <= visible.maxX }
        for y in ys where y + r >= visible.minY && y - r <= visible.maxY {
            for x in columns { ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
        }
    }

    func boxes(_ rects: [CGRect], corner: CGFloat) {
        for rect in rects where rect.intersects(visible) {
            if corner > 0 {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            } else {
                ctx.addRect(rect)
            }
        }
    }

    /// Diagonals laid in short pieces on a fixed grid so they rasterise identically across tile seams.
    func diagonalFamily(angle: CGFloat, spacing: CGFloat) {
        let slope = tan(angle), step = spacing / cos(angle), piece = 32 * size.width / 800
        let area = visible.intersection(CGRect(origin: .zero, size: size))
        guard !area.isNull, step > 0, slope != 0 else { return }
        let low = area.minY - max(area.minX * slope, area.maxX * slope)
        let high = area.maxY - min(area.minX * slope, area.maxX * slope)
        let first = Int((low / step).rounded(.up)), last = Int((high / step).rounded(.down))
        guard first <= last else { return }
        for index in first...last {
            let c = CGFloat(index) * step
            let top = (0 - c) / slope, bottom = (size.height - c) / slope
            let x0 = max(0, min(top, bottom)), x1 = min(size.width, max(top, bottom))
            let enters = (area.minY - c) / slope, leaves = (area.maxY - c) / slope
            let from = max(area.minX, min(enters, leaves)), to = min(x1, area.maxX, max(enters, leaves))
            var cell = Int((from / piece).rounded(.down))
            while CGFloat(cell) * piece < to {
                let start = max(x0, CGFloat(cell) * piece), end = min(x1, CGFloat(cell + 1) * piece)
                if start < end {
                    ctx.move(to: CGPoint(x: start, y: start * slope + c))
                    ctx.addLine(to: CGPoint(x: end, y: end * slope + c))
                }
                cell += 1
            }
        }
    }

    func stroke(_ color: UIColor) {
        ctx.setStrokeColor(color.cgColor)
        ctx.strokePath()
    }
}

/// Planner labels drawn with Core Text into the flipped page context, with cached lines.
enum TemplateText {
    struct SharedLine: @unchecked Sendable { let line: CTLine }

    struct Labels: Sendable {
        let hours: [String]
        let days: [String]
    }

    enum Alignment { case left, right }

    private static let lines = LRUCache<SharedLine>(capacity: 128)
    private static let cachedLabels = LRUCache<Labels>(capacity: 4)

    /// Hours 7 to 21 and the week from the calendar's first weekday, plus Notes, in the current locale.
    static func labels() -> Labels {
        let calendar = Calendar.current, locale = Locale.current
        let key = "\(locale.identifier)|\(locale.hourCycle)|\(calendar.identifier)|\(calendar.firstWeekday)"
        return cachedLabels.value(key) {
            let day = Date(timeIntervalSinceReferenceDate: 0)
            let hours = (7...21).map { hour in
                calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)?
                    .formatted(Date.FormatStyle().hour(.defaultDigits(amPM: .narrow))) ?? "\(hour)"
            }
            let symbols = calendar.shortWeekdaySymbols
            let days = (0..<7).map { symbols[(calendar.firstWeekday - 1 + $0) % symbols.count] } + [String(localized: "Notes")]
            return Labels(hours: hours, days: days)
        } ?? Labels(hours: [], days: [])
    }

    static func draw(_ string: String, size: CGFloat, color: UIColor, at point: CGPoint, alignment: Alignment, in rules: TemplateRules) {
        guard let line = line(string, size: size, color: color)?.line else { return }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = alignment == .right ? point.x - width : point.x
        guard CGRect(x: x, y: point.y - size, width: width, height: size * 1.3).intersects(rules.visible) else { return }
        let ctx = rules.ctx
        ctx.saveGState()
        let matrix = ctx.textMatrix
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: point.y)
        CTLineDraw(line, ctx)
        ctx.textMatrix = matrix
        ctx.restoreGState()
    }

    private static func line(_ string: String, size: CGFloat, color: UIColor) -> SharedLine? {
        let components = color.cgColor.components?.map { String(format: "%.3f", $0) }.joined(separator: ",") ?? ""
        return lines.value("\(string)|\(size)|\(components)") {
            guard let base = CTFontCreateUIFontForLanguage(.system, size, nil) else { return nil }
            let descriptor = CTFontDescriptorCreateCopyWithFeature(CTFontCopyFontDescriptor(base), NSNumber(value: kNumberSpacingType),
                                                                   NSNumber(value: kMonospacedNumbersSelector))
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                             NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor]
            return SharedLine(line: CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes)))
        }
    }
}
