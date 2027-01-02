import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - 纸张样式、尺寸与中文配色预设（供新建悬浮卡片与新建笔记页共享）

/// 精选 8 种常用中文笔记纸张样式（支持缩略图矢量预览与自定义矢量 PDF 底纸生成）。
enum IBPaperStylePreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case blank
    case standardRuled
    case narrowRuled
    case mathGrid
    case dotted
    case cornell
    case mistakeBook
    case coordinate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: return "纯空白"
        case .standardRuled: return "标准横线"
        case .narrowRuled: return "窄横线"
        case .mathGrid: return "数学方格"
        case .dotted: return "点阵点格"
        case .cornell: return "康奈尔"
        case .mistakeBook: return "错题本"
        case .coordinate: return "坐标纸"
        }
    }

    var subtitle: String {
        switch self {
        case .blank: return "自由草稿与绘图"
        case .standardRuled: return "宽松行距日常记录"
        case .narrowRuled: return "高密度课堂笔记"
        case .mathGrid: return "公式对齐与表格"
        case .dotted: return "手账与思维图示"
        case .cornell: return "线索、正文与总结"
        case .mistakeBook: return "原题、错因与正解"
        case .coordinate: return "直角坐标系与网格"
        }
    }

    var baseTemplate: PaperTemplate {
        switch self {
        case .blank: return .blank
        case .standardRuled: return .standardRuled
        case .narrowRuled: return .narrowRuled
        case .mathGrid: return .grid
        case .dotted: return .dotted
        case .cornell: return .cornell
        case .mistakeBook: return .mistakeLog
        case .coordinate: return .coordinate
        }
    }
}

/// 丰富的纸张物理尺寸规格（涵盖 A4、A3、A5、B5、iPad 屏幕比例与自由无限白板）。
enum IBPaperSizePreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case a4
    case a3
    case a5
    case b5
    case ipadScreen
    case infiniteWhiteboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .a4: return "A4"
        case .a3: return "A3"
        case .a5: return "A5"
        case .b5: return "B5"
        case .ipadScreen: return "iPad 比例"
        case .infiniteWhiteboard: return "无限白板"
        }
    }

    var dimensionHint: String {
        switch self {
        case .a4: return "210 × 297 mm"
        case .a3: return "297 × 420 mm"
        case .a5: return "148 × 210 mm"
        case .b5: return "176 × 250 mm"
        case .ipadScreen: return "贴合屏幕"
        case .infiniteWhiteboard: return "自由延展"
        }
    }

    var isWhiteboard: Bool {
        self == .infiniteWhiteboard
    }

    var fallbackPageSize: PageSize {
        switch self {
        case .a4: return .a4
        case .a3: return .a3
        case .a5: return .a5
        case .b5: return .b5
        case .ipadScreen: return .ipad
        case .infiniteWhiteboard: return .a4
        }
    }

    /// 以 PDF 点（72 DPI）为单位的精确页面尺寸。
    var exactPoints: CGSize {
        fallbackPageSize.points
    }
}

/// 统一的新建笔记规格描述，由「新建悬浮操作卡片」与 `NewNotebookView` 传递给 `LibraryRootView` 创建。
struct IBNotebookCreationSpec: Sendable, Equatable {
    var title: String
    var style: IBPaperStylePreset
    var paperColor: PaperColor
    var sizePreset: IBPaperSizePreset
    var subjectID: UUID?
    var useAsQuickNoteDefault: Bool = false
}

extension PaperColor {
    /// 全中文纸张底色名称。
    var chineseLabel: String {
        switch self {
        case .white: return "纯白"
        case .ivory: return "象牙米"
        case .yellow: return "护眼黄"
        case .kraft: return "牛皮纸"
        case .sage: return "松烟绿"
        case .blush: return "藕荷粉"
        case .gray: return "雾灰"
        case .charcoal: return "墨黑"
        case .chalkboard: return "黑板绿"
        }
    }

    var previewColor: Color {
        Color(uiColor: PageRenderer.paperColor(self))
    }
}

// MARK: - 矢量纸张样式缩略图

/// 用纯矢量 Canvas 绘制各纸张样式的微缩纹理，零位图锯齿、零 Emoji。
struct IBPaperStyleThumbnailView: View {
    let preset: IBPaperStylePreset
    let paperColor: PaperColor
    let isSelected: Bool

    var body: some View {
        let isDark = paperColor.isDark
        let lineStroke = isDark ? Color.white.opacity(0.24) : Color(red: 0.56, green: 0.62, blue: 0.72).opacity(0.50)
        let accentStroke = isDark ? Color(red: 0.94, green: 0.52, blue: 0.48).opacity(0.58) : Color(red: 0.86, green: 0.42, blue: 0.38).opacity(0.55)
        let axisStroke = isDark ? Color.white.opacity(0.62) : Color(red: 0.24, green: 0.32, blue: 0.46).opacity(0.75)

        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            ctx.fill(Path(rect), with: .color(paperColor.previewColor))

            switch preset {
            case .blank:
                break

            case .standardRuled:
                var path = Path()
                for y in stride(from: size.height * 0.22, to: size.height * 0.92, by: size.height * 0.13) {
                    path.move(to: CGPoint(x: size.width * 0.10, y: y))
                    path.addLine(to: CGPoint(x: size.width * 0.90, y: y))
                }
                ctx.stroke(path, with: .color(lineStroke), lineWidth: 0.9)

            case .narrowRuled:
                var path = Path()
                for y in stride(from: size.height * 0.16, to: size.height * 0.93, by: size.height * 0.085) {
                    path.move(to: CGPoint(x: size.width * 0.10, y: y))
                    path.addLine(to: CGPoint(x: size.width * 0.90, y: y))
                }
                ctx.stroke(path, with: .color(lineStroke), lineWidth: 0.75)

            case .mathGrid:
                var path = Path()
                let step = max(7, size.width / 7.5)
                for x in stride(from: step, to: size.width - 2, by: step) {
                    path.move(to: CGPoint(x: x, y: 4))
                    path.addLine(to: CGPoint(x: x, y: size.height - 4))
                }
                for y in stride(from: step, to: size.height - 2, by: step) {
                    path.move(to: CGPoint(x: 4, y: y))
                    path.addLine(to: CGPoint(x: size.width - 4, y: y))
                }
                ctx.stroke(path, with: .color(lineStroke), lineWidth: 0.7)

            case .dotted:
                let step = max(8, size.width / 6.5)
                for x in stride(from: step * 0.8, to: size.width - 3, by: step) {
                    for y in stride(from: step * 0.8, to: size.height - 3, by: step) {
                        let dot = CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)
                        ctx.fill(Path(ellipseIn: dot), with: .color(lineStroke.opacity(1.3)))
                    }
                }

            case .cornell:
                var rules = Path()
                for y in stride(from: size.height * 0.24, to: size.height * 0.78, by: size.height * 0.11) {
                    rules.move(to: CGPoint(x: size.width * 0.30, y: y))
                    rules.addLine(to: CGPoint(x: size.width * 0.92, y: y))
                }
                ctx.stroke(rules, with: .color(lineStroke), lineWidth: 0.75)

                var frame = Path()
                // 顶栏横线
                frame.move(to: CGPoint(x: 4, y: size.height * 0.16))
                frame.addLine(to: CGPoint(x: size.width - 4, y: size.height * 0.16))
                // 左侧线索竖线
                frame.move(to: CGPoint(x: size.width * 0.28, y: size.height * 0.16))
                frame.addLine(to: CGPoint(x: size.width * 0.28, y: size.height * 0.80))
                // 底部总结横线
                frame.move(to: CGPoint(x: 4, y: size.height * 0.80))
                frame.addLine(to: CGPoint(x: size.width - 4, y: size.height * 0.80))
                ctx.stroke(frame, with: .color(accentStroke), lineWidth: 1.05)

            case .mistakeBook:
                // 顶部信息栏
                let topBar = CGRect(x: 5, y: 6, width: size.width - 10, height: size.height * 0.12)
                ctx.fill(Path(roundedRect: topBar, cornerRadius: 2), with: .color(accentStroke.opacity(0.24)))
                // 左右题干与正解双栏
                let splitX = size.width * 0.50
                let midTop = size.height * 0.22
                let midBottom = size.height * 0.74
                var dividers = Path()
                dividers.move(to: CGPoint(x: splitX, y: midTop))
                dividers.addLine(to: CGPoint(x: splitX, y: midBottom))
                dividers.move(to: CGPoint(x: 5, y: midBottom + 3))
                dividers.addLine(to: CGPoint(x: size.width - 5, y: midBottom + 3))
                ctx.stroke(dividers, with: .color(accentStroke), lineWidth: 1.0)
                // 左右轻量行线与底部反思区
                var lines = Path()
                for y in stride(from: midTop + 7, to: midBottom - 2, by: size.height * 0.11) {
                    lines.move(to: CGPoint(x: 6, y: y))
                    lines.addLine(to: CGPoint(x: splitX - 4, y: y))
                    lines.move(to: CGPoint(x: splitX + 4, y: y))
                    lines.addLine(to: CGPoint(x: size.width - 6, y: y))
                }
                for y in stride(from: midBottom + 10, to: size.height - 5, by: size.height * 0.10) {
                    lines.move(to: CGPoint(x: 6, y: y))
                    lines.addLine(to: CGPoint(x: size.width - 6, y: y))
                }
                ctx.stroke(lines, with: .color(lineStroke), lineWidth: 0.7)

            case .coordinate:
                // 细网格
                let step = max(6, size.width / 8.0)
                var grid = Path()
                for x in stride(from: step, to: size.width - 2, by: step) {
                    grid.move(to: CGPoint(x: x, y: 4))
                    grid.addLine(to: CGPoint(x: x, y: size.height - 4))
                }
                for y in stride(from: step, to: size.height - 2, by: step) {
                    grid.move(to: CGPoint(x: 4, y: y))
                    grid.addLine(to: CGPoint(x: size.width - 4, y: y))
                }
                ctx.stroke(grid, with: .color(lineStroke.opacity(0.65)), lineWidth: 0.55)

                // 中央 XY 直角坐标轴与箭头
                let cx = size.width * 0.5
                let cy = size.height * 0.52
                var axes = Path()
                axes.move(to: CGPoint(x: 6, y: cy))
                axes.addLine(to: CGPoint(x: size.width - 6, y: cy))
                axes.move(to: CGPoint(x: size.width - 9, y: cy - 2.5))
                axes.addLine(to: CGPoint(x: size.width - 6, y: cy))
                axes.addLine(to: CGPoint(x: size.width - 9, y: cy + 2.5))

                axes.move(to: CGPoint(x: cx, y: size.height - 6))
                axes.addLine(to: CGPoint(x: cx, y: 6))
                axes.move(to: CGPoint(x: cx - 2.5, y: 9))
                axes.addLine(to: CGPoint(x: cx, y: 6))
                axes.addLine(to: CGPoint(x: cx + 2.5, y: 9))
                ctx.stroke(axes, with: .color(axisStroke), lineWidth: 1.1)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isSelected ? IBColor.accent : IBColor.line, lineWidth: isSelected ? 2 : 1)
        )
    }
}

// MARK: - 高清矢量自定义底纸 PDF 生成器（支持错题本、坐标纸及 A3/B5/iPad 精确尺寸）

enum IBCustomPaperPDFGenerator {
    /// 生成指定尺寸、底色与纸张样式的纯矢量 PDF 数据，可写入笔记本 `NotebookPaper` 供所有页面复用。
    static func makePDFData(style: IBPaperStylePreset, color: PaperColor, size: CGSize) -> Data {
        let bounds = CGRect(origin: .zero, size: size)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let bgColor = PageRenderer.paperColor(color)
        let isDark = color.isDark
        let minorLineColor = isDark
            ? UIColor.white.withAlphaComponent(0.14)
            : UIColor(red: 0.56, green: 0.62, blue: 0.72, alpha: 0.34)
        let majorLineColor = isDark
            ? UIColor.white.withAlphaComponent(0.28)
            : UIColor(red: 0.45, green: 0.53, blue: 0.66, alpha: 0.52)
        let accentRuleColor = isDark
            ? UIColor(red: 0.92, green: 0.52, blue: 0.48, alpha: 0.48)
            : UIColor(red: 0.84, green: 0.38, blue: 0.35, alpha: 0.44)
        let labelTextColor = isDark
            ? UIColor.white.withAlphaComponent(0.62)
            : UIColor(red: 0.34, green: 0.39, blue: 0.47, alpha: 0.78)

        return renderer.pdfData { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            bgColor.setFill()
            cg.fill(bounds)

            let marginX: CGFloat = max(28, size.width * 0.055)
            let marginY: CGFloat = max(32, size.height * 0.045)

            switch style {
            case .blank:
                break

            case .standardRuled, .narrowRuled:
                let step: CGFloat = (style == .narrowRuled) ? 20 : 28
                cg.setStrokeColor(minorLineColor.cgColor)
                cg.setLineWidth(0.6)
                var y = marginY + step
                while y < size.height - marginY {
                    cg.move(to: CGPoint(x: marginX, y: y))
                    cg.addLine(to: CGPoint(x: size.width - marginX, y: y))
                    y += step
                }
                cg.strokePath()

            case .mathGrid:
                let step: CGFloat = 20
                cg.setStrokeColor(minorLineColor.cgColor)
                cg.setLineWidth(0.55)
                var x = marginX
                while x <= size.width - marginX {
                    cg.move(to: CGPoint(x: x, y: marginY))
                    cg.addLine(to: CGPoint(x: x, y: size.height - marginY))
                    x += step
                }
                var y = marginY
                while y <= size.height - marginY {
                    cg.move(to: CGPoint(x: marginX, y: y))
                    cg.addLine(to: CGPoint(x: size.width - marginX, y: y))
                    y += step
                }
                cg.strokePath()

            case .dotted:
                let step: CGFloat = 20
                cg.setFillColor(majorLineColor.cgColor)
                var y = marginY
                while y <= size.height - marginY {
                    var x = marginX
                    while x <= size.width - marginX {
                        cg.fillEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                        x += step
                    }
                    y += step
                }

            case .cornell:
                let topY = marginY + 46
                let bottomY = size.height - marginY - 108
                let cueX = marginX + (size.width - marginX * 2) * 0.28
                cg.setStrokeColor(minorLineColor.cgColor)
                cg.setLineWidth(0.6)
                var y = topY + 24
                while y < bottomY {
                    cg.move(to: CGPoint(x: cueX + 8, y: y))
                    cg.addLine(to: CGPoint(x: size.width - marginX, y: y))
                    y += 24
                }
                var sumY = bottomY + 24
                while sumY < size.height - marginY {
                    cg.move(to: CGPoint(x: marginX, y: sumY))
                    cg.addLine(to: CGPoint(x: size.width - marginX, y: sumY))
                    sumY += 24
                }
                cg.strokePath()

                cg.setStrokeColor(accentRuleColor.cgColor)
                cg.setLineWidth(1.1)
                cg.move(to: CGPoint(x: marginX, y: topY))
                cg.addLine(to: CGPoint(x: size.width - marginX, y: topY))
                cg.move(to: CGPoint(x: cueX, y: topY))
                cg.addLine(to: CGPoint(x: cueX, y: bottomY))
                cg.move(to: CGPoint(x: marginX, y: bottomY))
                cg.addLine(to: CGPoint(x: size.width - marginX, y: bottomY))
                cg.strokePath()

                let labelAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
                    .foregroundColor: labelTextColor
                ]
                ("主题与日期" as NSString).draw(at: CGPoint(x: marginX, y: marginY + 14), withAttributes: labelAttrs)
                ("关键词 / 疑问" as NSString).draw(at: CGPoint(x: marginX, y: topY + 8), withAttributes: labelAttrs)
                ("课堂笔记" as NSString).draw(at: CGPoint(x: cueX + 12, y: topY + 8), withAttributes: labelAttrs)
                ("课后总结" as NSString).draw(at: CGPoint(x: marginX, y: bottomY + 8), withAttributes: labelAttrs)

            case .mistakeBook:
                let headerHeight: CGFloat = 44
                let headerRect = CGRect(x: marginX, y: marginY, width: size.width - marginX * 2, height: headerHeight)
                let contentTop = headerRect.maxY + 14
                let summaryHeight: CGFloat = max(118, size.height * 0.16)
                let contentBottom = size.height - marginY - summaryHeight - 12
                let midX = size.width * 0.50

                // 顶部错题信息栏
                let headerPath = UIBezierPath(roundedRect: headerRect, cornerRadius: 8)
                accentRuleColor.withAlphaComponent(isDark ? 0.18 : 0.10).setFill()
                headerPath.fill()
                accentRuleColor.setStroke()
                headerPath.lineWidth = 0.9
                headerPath.stroke()

                // 主体左右分栏与底部复盘框
                let leftCol = CGRect(x: marginX, y: contentTop, width: midX - marginX - 6, height: contentBottom - contentTop)
                let rightCol = CGRect(x: midX + 6, y: contentTop, width: size.width - marginX - (midX + 6), height: contentBottom - contentTop)
                let summaryBox = CGRect(x: marginX, y: contentBottom + 12, width: size.width - marginX * 2, height: summaryHeight)

                for box in [leftCol, rightCol, summaryBox] {
                    let path = UIBezierPath(roundedRect: box, cornerRadius: 8)
                    majorLineColor.setStroke()
                    path.lineWidth = 0.85
                    path.stroke()
                }

                // 框内淡淡的点格辅助书写
                cg.setFillColor(minorLineColor.cgColor)
                let dotStep: CGFloat = 20
                for box in [leftCol, rightCol, summaryBox] {
                    var y = box.minY + 36
                    while y < box.maxY - 8 {
                        var x = box.minX + 14
                        while x < box.maxX - 10 {
                            cg.fillEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                            x += dotStep
                        }
                        y += dotStep
                    }
                }

                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: labelTextColor
                ]
                ("学科 / 来源：                              日期：                  掌握程度：  未掌握   待巩固   已掌握" as NSString)
                    .draw(at: CGPoint(x: headerRect.minX + 14, y: headerRect.minY + 14), withAttributes: titleAttrs)
                ("原题与错解记录" as NSString).draw(at: CGPoint(x: leftCol.minX + 12, y: leftCol.minY + 10), withAttributes: titleAttrs)
                ("规范正解与思路" as NSString).draw(at: CGPoint(x: rightCol.minX + 12, y: rightCol.minY + 10), withAttributes: titleAttrs)
                ("错因归纳与同类题反思" as NSString).draw(at: CGPoint(x: summaryBox.minX + 12, y: summaryBox.minY + 10), withAttributes: titleAttrs)

            case .coordinate:
                let minorStep: CGFloat = 14
                let majorEvery = 5
                let plotRect = CGRect(
                    x: marginX,
                    y: marginY,
                    width: size.width - marginX * 2,
                    height: size.height - marginY * 2
                )
                let originX = (plotRect.midX / minorStep).rounded() * minorStep
                let originY = (plotRect.midY / minorStep).rounded() * minorStep

                // 副网格
                cg.setStrokeColor(minorLineColor.cgColor)
                cg.setLineWidth(0.45)
                var x = originX
                while x <= plotRect.maxX {
                    cg.move(to: CGPoint(x: x, y: plotRect.minY))
                    cg.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                    x += minorStep
                }
                x = originX - minorStep
                while x >= plotRect.minX {
                    cg.move(to: CGPoint(x: x, y: plotRect.minY))
                    cg.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                    x -= minorStep
                }
                var y = originY
                while y <= plotRect.maxY {
                    cg.move(to: CGPoint(x: plotRect.minX, y: y))
                    cg.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    y += minorStep
                }
                y = originY - minorStep
                while y >= plotRect.minY {
                    cg.move(to: CGPoint(x: plotRect.minX, y: y))
                    cg.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    y -= minorStep
                }
                cg.strokePath()

                // 主网格（每 5 格）
                let majorStep = minorStep * CGFloat(majorEvery)
                cg.setStrokeColor(majorLineColor.cgColor)
                cg.setLineWidth(0.8)
                x = originX
                while x <= plotRect.maxX {
                    cg.move(to: CGPoint(x: x, y: plotRect.minY))
                    cg.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                    x += majorStep
                }
                x = originX - majorStep
                while x >= plotRect.minX {
                    cg.move(to: CGPoint(x: x, y: plotRect.minY))
                    cg.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                    x -= majorStep
                }
                y = originY
                while y <= plotRect.maxY {
                    cg.move(to: CGPoint(x: plotRect.minX, y: y))
                    cg.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    y += majorStep
                }
                y = originY - majorStep
                while y >= plotRect.minY {
                    cg.move(to: CGPoint(x: plotRect.minX, y: y))
                    cg.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    y -= majorStep
                }
                cg.strokePath()

                // 中心 XY 坐标轴与箭头
                let axisColor = isDark
                    ? UIColor.white.withAlphaComponent(0.70)
                    : UIColor(red: 0.20, green: 0.26, blue: 0.36, alpha: 0.82)
                cg.setStrokeColor(axisColor.cgColor)
                cg.setLineWidth(1.35)
                cg.move(to: CGPoint(x: plotRect.minX, y: originY))
                cg.addLine(to: CGPoint(x: plotRect.maxX, y: originY))
                cg.move(to: CGPoint(x: plotRect.maxX - 7, y: originY - 4))
                cg.addLine(to: CGPoint(x: plotRect.maxX, y: originY))
                cg.addLine(to: CGPoint(x: plotRect.maxX - 7, y: originY + 4))

                cg.move(to: CGPoint(x: originX, y: plotRect.maxY))
                cg.addLine(to: CGPoint(x: originX, y: plotRect.minY))
                cg.move(to: CGPoint(x: originX - 4, y: plotRect.minY + 7))
                cg.addLine(to: CGPoint(x: originX, y: plotRect.minY))
                cg.addLine(to: CGPoint(x: originX + 4, y: plotRect.minY + 7))
                cg.strokePath()

                let axisAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.italicSystemFont(ofSize: 12),
                    .foregroundColor: axisColor
                ]
                ("x" as NSString).draw(at: CGPoint(x: plotRect.maxX - 10, y: originY + 6), withAttributes: axisAttrs)
                ("y" as NSString).draw(at: CGPoint(x: originX + 7, y: plotRect.minY + 2), withAttributes: axisAttrs)
                ("O" as NSString).draw(at: CGPoint(x: originX - 13, y: originY + 4), withAttributes: axisAttrs)
            }
        }
    }

    /// 按统一规格创建新笔记本（直接使用原生 `PaperTemplate` 与 `PageSize`，完整支持 A4/A3/A5/B5/iPad 屏幕比例/无限白板与错题本/坐标纸）。
    @MainActor
    static func createNotebook(
        spec: IBNotebookCreationSpec,
        store: LibraryStore,
        folder: FolderRecord?,
        cover: CoverSpec? = nil
    ) async throws -> UUID {
        let id = UUID()
        let trimmed = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty
            ? "\(spec.sizePreset.isWhiteboard ? "无限白板" : spec.style.title) \(Date.now.formatted(date: .numeric, time: .shortened))"
            : trimmed
        let resolvedCover = cover ?? .defaultCloth(for: id)

        let defaults = PageDefaults(
            template: spec.style.baseTemplate,
            paperColor: spec.paperColor,
            pageSize: spec.sizePreset.fallbackPageSize
        )
        let createdID = try await store.createNotebook(
            id: id,
            title: resolvedTitle,
            cover: resolvedCover,
            defaults: defaults,
            folder: folder,
            startsWithBoard: spec.sizePreset.isWhiteboard
        )
        if spec.useAsQuickNoteDefault {
            saveQuickNoteDefaults(spec)
        }
        InkBridgeDiagnosticLogger.shared.log(
            .shelf,
            action: "notebook.create",
            detail: "style=\(spec.style.rawValue) size=\(spec.sizePreset.rawValue) whiteboard=\(spec.sizePreset.isWhiteboard)"
        )
        return createdID
    }

    private static func saveQuickNoteDefaults(_ spec: IBNotebookCreationSpec) {
        let defaults = UserDefaults.standard
        defaults.set(spec.style.baseTemplate.rawValue, forKey: SettingsKey.defaultTemplate)
        defaults.set(spec.paperColor.rawValue, forKey: SettingsKey.defaultPaperColor)
        defaults.set(spec.sizePreset.fallbackPageSize.rawValue, forKey: SettingsKey.defaultPageSize)
        defaults.removeObject(forKey: SettingsKey.defaultPaper)
    }
}

// MARK: - 新建笔记独立表单视图（兼容 ⌘N 快捷键，全中文、支持 A3/A4/A5/B5/iPad/无限白板与错题本/坐标纸）

struct NewNotebookView: View {
    let folder: FolderRecord?
    let onCreated: (UUID) -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("newNotebookCoverStyle") private var style: CoverStyle = .cloth
    @State private var paperStyle: IBPaperStylePreset = .narrowRuled
    @State private var paperColor: PaperColor
    @State private var sizePreset: IBPaperSizePreset = .a4
    @State private var useForQuickNote = false
    @State private var id = UUID()
    @State private var title = ""
    @State private var cloth: ClothColor
    @State private var inkPair = 0
    @State private var seed: UInt32
    @State private var creating = false
    @State private var errorMessage: String?
    @FocusState private var titleFocused: Bool

    init(folder: FolderRecord?, onCreated: @escaping (UUID) -> Void) {
        self.folder = folder
        self.onCreated = onCreated
        let id = UUID()
        let defaults = UserDefaults.standard
        _id = State(initialValue: id)
        _cloth = State(initialValue: .seeded(by: id))
        _seed = State(initialValue: CoverSpec.seed(from: id))
        _inkPair = State(initialValue: Int(id.uuid.3) % RisoInk.pairs.count)
        _paperColor = State(initialValue: defaults.defaultPaperColor)
        switch defaults.defaultPageSize {
        case .a4: _sizePreset = State(initialValue: .a4)
        case .a3: _sizePreset = State(initialValue: .a3)
        case .a5: _sizePreset = State(initialValue: .a5)
        case .b5: _sizePreset = State(initialValue: .b5)
        case .ipad: _sizePreset = State(initialValue: .ipadScreen)
        default: _sizePreset = State(initialValue: .a4)
        }
    }

    private var spec: CoverSpec {
        CoverSpec(style: style, cloth: cloth, inks: RisoInk.pairs[inkPair], seed: seed)
    }

    private var placeholder: String {
        sizePreset.isWhiteboard ? "未命名无限白板" : "未命名\(paperStyle.title)笔记"
    }

    private var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? placeholder : trimmed
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                let sideBySide = sizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
                let layout = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
                                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
                layout {
                    VStack(alignment: .leading, spacing: 16) {
                        previewPanel
                        sizeSelectorSection
                        Toggle(isOn: $useForQuickNote) {
                            Text("设为快速笔记默认样式")
                                .font(IBFont.footnote)
                                .foregroundStyle(IBColor.textPrimary)
                        }
                        .tint(IBColor.accent)
                    }
                    .frame(width: sideBySide ? 260 : nil)
                    .frame(maxWidth: sideBySide ? nil : .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("笔记名称")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            TextField(placeholder, text: $title)
                                .font(IBFont.title3)
                                .foregroundStyle(IBColor.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(IBColor.surfaceSunken)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(titleFocused ? IBColor.accent : IBColor.line, lineWidth: 1)
                                )
                                .focused($titleFocused)
                                .submitLabel(.done)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("纸张样式")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 78, maximum: 96), spacing: 10)], spacing: 12) {
                                ForEach(IBPaperStylePreset.allCases) { preset in
                                    Button {
                                        withAnimation(IBMotion.easeFast) { paperStyle = preset }
                                    } label: {
                                        VStack(spacing: 6) {
                                            IBPaperStyleThumbnailView(
                                                preset: preset,
                                                paperColor: paperColor,
                                                isSelected: paperStyle == preset
                                            )
                                            .frame(height: 82)
                                            Text(preset.title)
                                                .font(.system(size: 12, weight: paperStyle == preset ? .semibold : .regular))
                                                .foregroundStyle(paperStyle == preset ? IBColor.accent : IBColor.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("纸张底色")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            FlowLayout(spacing: 8) {
                                ForEach(PaperColor.allCases) { option in
                                    let isSelected = paperColor == option
                                    Button { paperColor = option } label: {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(option.previewColor)
                                                .frame(width: 16, height: 16)
                                                .overlay(Circle().stroke(IBColor.lineStrong, lineWidth: 0.8))
                                            Text(option.chineseLabel)
                                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(height: 32)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                                        )
                                        .overlay(
                                            Capsule(style: .continuous)
                                                .stroke(isSelected ? IBColor.accent : IBColor.line, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("封面风格")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            CoverStyleOptions(style: $style, cloth: $cloth, inkPair: $inkPair)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(24)
            }
            .background(IBColor.surface)
            .navigationTitle("新建笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(IBColor.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") { Task { await create() } }
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.accent)
                        .disabled(creating)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .notice("无法创建笔记", message: $errorMessage)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                titleFocused = true
            }
        }
    }

    private var previewPanel: some View {
        VStack(spacing: 12) {
            IBPaperStyleThumbnailView(preset: paperStyle, paperColor: paperColor, isSelected: false)
                .frame(width: 132, height: 176)
                .ibShadow(.md)
            VStack(spacing: 2) {
                Text(displayTitle)
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Text("\(paperStyle.title) · \(sizePreset.title)（\(sizePreset.dimensionHint)）")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            ShuffleButton(style: style, action: shuffle)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .fill(IBColor.surfaceSunken)
        )
    }

    private var sizeSelectorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("纸张尺寸")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(IBPaperSizePreset.allCases) { option in
                    let isSelected = sizePreset == option
                    Button {
                        withAnimation(IBMotion.easeFast) { sizePreset = option }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                            Text(option.dimensionHint)
                                .font(IBFont.caption2.monospacedDigit())
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(isSelected ? IBColor.accent : IBColor.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func shuffle() {
        var generator = SystemRandomNumberGenerator()
        let next = CoverShuffle.next(spec, using: &generator)
        cloth = next.cloth
        seed = next.seed
        inkPair = RisoInk.pairIndex(of: next.inks) ?? inkPair
    }

    private func create() async {
        guard !creating else { return }
        creating = true
        defer { creating = false }
        do {
            let creationSpec = IBNotebookCreationSpec(
                title: displayTitle,
                style: paperStyle,
                paperColor: paperColor,
                sizePreset: sizePreset,
                subjectID: nil,
                useAsQuickNoteDefault: useForQuickNote
            )
            let created = try await IBCustomPaperPDFGenerator.createNotebook(
                spec: creationSpec,
                store: store,
                folder: folder,
                cover: spec
            )
            dismiss()
            onCreated(created)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 供 CoverEditorView 等复用的封面控件

/// 随机换一组布纹或油墨配色。
struct ShuffleButton: View {
    let style: CoverStyle
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var count = 0

    var body: some View {
        Button {
            count += 1
            action()
        } label: {
            Text("随机封面配色")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    Capsule(style: .continuous)
                        .fill(IBColor.surface)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityHint(style == .print ? Text("随机更换一组印刷油墨配色") : Text("随机更换一种封面布纹颜色"))
    }
}

/// 封面样式选择器（布纹 / 印刷 / 首页缩略图），供 `NewNotebookView` 与 `CoverEditorView` 复用。
struct CoverStyleOptions: View {
    @Binding var style: CoverStyle
    @Binding var cloth: ClothColor
    @Binding var inkPair: Int

    var body: some View {
        OwlLunaSegmentedPicker("封面样式", selection: $style, options: CoverStyle.allCases) { Text($0.displayName) }
        switch style {
        case .cloth, .firstPage:
            header(style == .cloth ? "布纹色" : "书脊色")
            SwatchRow(items: ClothColor.allCases, selection: $cloth, label: \.displayName) { Circle().fill($0.color) }
        case .print:
            header("双色油墨")
            SwatchRow(items: Array(RisoInk.pairs.indices), selection: $inkPair, label: { RisoInk.name(of: RisoInk.pairs[$0]) }) { index in
                Circle().fill(LinearGradient(stops: [.init(color: Color(hex: RisoInk.pairs[index].0.hex), location: 0.5),
                                                    .init(color: Color(hex: RisoInk.pairs[index].1.hex), location: 0.5)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
    }

    private func header(_ text: LocalizedStringKey) -> some View {
        Text(text).metaStyle(.footnote).accessibilityAddTraits(.isHeader)
    }
}

struct SwatchRow<Item: Hashable, Swatch: View>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    var size: CGFloat = 30
    @ViewBuilder let swatch: (Item) -> Swatch

    var body: some View {
        let target = max(size + 6, 44)
        FlowLayout(spacing: Space.x2) {
            ForEach(items, id: \.self) { item in
                Button { selection = item } label: {
                    swatch(item)
                        .frame(width: size, height: size)
                        .padding(3)
                        .overlay { if item == selection { Circle().strokeBorder(Color.accentColor, lineWidth: 2.5) } }
                        .frame(width: target, height: target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-(target - size - 6) / 2)
                .accessibilityLabel(label(item))
                .accessibilityAddTraits(item == selection ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}
