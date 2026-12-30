import Foundation
import CoreGraphics

/// 一张坐标图所表达的数学对象。不从像素反推参数，多个函数共用一张图时由内容模型选取。
public struct RealtimePlotDescription: Equatable, Sendable {
    public let name: String
    public let equation: String?

    public init(command: DrawAxesPlotCommand) {
        guard command.conics.count + command.curves.count == 1 else {
            name = "坐标系"
            equation = nil
            return
        }
        guard let c = command.conics.first else {
            let expression = command.curves[0].expr.trimmingCharacters(in: .whitespacesAndNewlines)
            name = "函数"
            equation = expression.count > 180 || expression.isEmpty ? nil :
                (expression.contains("=") ? expression : "y=" + expression)
            return
        }

        func number(_ value: Double) -> String {
            String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        func delta(_ axis: String, _ offset: Double) -> String {
            guard offset != 0 else { return axis }
            return "(" + axis + (offset < 0 ? "+" : "-") + number(abs(offset)) + ")"
        }
        let x = delta("x", c.cx), y = delta("y", c.cy)
        func squaredTerm(_ term: String, _ scale: Double) -> String {
            "\\frac{" + term + "^2}{" + number(scale * scale) + "}"
        }
        switch c.kind {
        case .ellipse:
            name = "椭圆"
            equation = squaredTerm(x, c.a) + "+" + squaredTerm(y, c.b) + "=1"
        case .hyperbola:
            name = "双曲线"
            equation = squaredTerm(x, c.a) + "-" + squaredTerm(y, c.b) + "=1"
        case .hyperbolaVertical:
            name = "双曲线"
            equation = squaredTerm(y, c.a) + "-" + squaredTerm(x, c.b) + "=1"
        case .circle:
            name = "圆"
            equation = x + "^2+" + y + "^2=" + number(c.a * c.a)
        case .parabola:
            name = "抛物线"
            let orientation = c.orientation ?? "up"
            let horizontal = ["left", "right", "horizontal"].contains(orientation)
            let sign = ["left", "down"].contains(orientation) ? "-" : ""
            let factor = max(0.4, 2 * abs(c.p ?? c.a))
            let prefix = sign + (factor == 1 ? "" : number(factor))
            equation = (horizontal ? y : x) + "^2=" + prefix + (horizontal ? x : y)
        }
    }
}

extension StrokeSynthesizer {
    /// 先按完整公式测量，再以坐标图的真实中心对齐。横向和纵向使用相同的点单位。
    /// 文字不参与段落接续和空白区搜索，空间不足则反馈，避免移到邻图或压住坐标轴。
    public static func synthesizePlotCaption(
        _ command: WriteInkCommand, plot: CGRect, clip: CGRect, above: Bool = false,
        defaultColor: String = "#1E4FB8"
    ) -> [SynthesizedStroke] {
        guard !plot.isEmpty, !clip.isEmpty, plot.intersects(clip) else { return [] }
        let center = plot.midX
        let width = min(plot.width, (center - clip.minX) * 2, (clip.maxX - center) * 2) - 8
        let size = min(48, max(16, CGFloat(command.fontSizePt)))
        let margin = max(10, size * 0.50)
        let height = (above ? plot.minY - clip.minY : clip.maxY - plot.maxY) - margin - 3
        guard width > 20, height > 10 else { return [] }

        var measured = command
        measured.targetPlotID = nil
        measured.exactPlacement = true
        measured.fontSizePt = Double(size)
        measured.anchor = RealtimeNormPoint(x: 0, y: 0)
        measured.targetLandmarkID = nil
        measured.targetText = nil
        let area = CGRect(x: 0, y: 0, width: max(4096, width), height: 1024)
        let outcome = synthesizeWriteInkWithOutcome(measured, context: StrokeSynthesisAnchorContext(
            viewportBounds: area, defaultColorHex: defaultColor, canvasClipBounds: area))
        let ink = outcome.placedBounds
        guard !ink.isNull, !outcome.strokes.isEmpty else { return [] }
        let scale = min(1, width / max(1, ink.width), height / max(1, ink.height))
        guard size * scale >= 13 else { return [] }
        let y = above ? plot.minY - margin - ink.height * scale : plot.maxY + margin
        return transformStrokesPublic(outcome.strokes, scale: scale, pivot: CGPoint(x: ink.midX, y: ink.minY),
                                       dx: center - ink.midX, dy: y - ink.minY)
    }
}

/// 只在用户指向图注或纠正分式时使用原图定位，普通板书仍走原排版流程。
public struct PlotCaptionIntent: Sendable {
    public let wantsEach: Bool
    public let wantsEquation: Bool
    public let wantsTitle: Bool
    public let above: Bool
    public let below: Bool
    public let correctingFraction: Bool
    public let explicitTextBox: Bool
    public let isCaption: Bool
    public let canFillFromPlots: Bool
    public let protectDrawing: Bool

    public init(_ text: String) {
        func mentions(_ terms: [String]) -> Bool { terms.contains(where: text.contains) }
        wantsEach = mentions(["每个", "每一个", "每幅", "每一幅", "每张", "每一张", "各自", "分别", "逐个", "各个", "每一条", "各图", "每条", "所有图"])
        wantsEquation = mentions(["解析式", "表达式", "方程", "函数式", "公式", "分式", "分数", "关系式"])
        wantsTitle = mentions(["图名", "名称", "名字", "标题", "叫什么"])
        above = mentions(["上方", "上面", "上边", "顶部", "正上"])
        below = mentions(["下方", "下面", "下边", "底下", "底部", "正下"])
        correctingFraction = mentions(["上下表示", "上下显示", "上下结构", "上下排", "上下分", "分子分母", "分数线", "竖式", "竖着写"])
            || (mentions(["上下", "左右显示", "斜杠"]) && mentions(["分子", "分母", "分数", "分式", "解析式", "左右表示"]))
        explicitTextBox = mentions(["用文本框", "用文字框", "可编辑文本框", "插入文本框", "添加文本框"])
            && !mentions(["不用文本框", "别用文本框", "不要用文本框"])
        let referencesPlot = mentions(["图像", "图象", "图形", "曲线", "椭圆", "抛物线", "坐标系", "各图", "图下", "图上", "图的", "这张图"])
        isCaption = correctingFraction || ((wantsEquation || wantsTitle) && (referencesPlot || above || below || wantsEach))
            || (referencesPlot && (above || below))
        let deleting = mentions(["清空", "全部擦", "全擦掉", "删除图", "擦掉图", "擦除图", "删掉图", "擦掉坐标", "删除坐标", "删除纵轴", "擦掉纵轴", "撤销"])
        protectDrawing = isCaption && !deleting
        canFillFromPlots = !explicitTextBox && protectDrawing && wantsEach && wantsEquation
            && (referencesPlot || below || above)
            && mentions(["写", "补", "填", "标", "加上", "放", "列出"])
            && !mentions(["不写", "不要写", "不用写", "不要标", "只说", "口头", "不要加", "=", "＝"])
            && !["别写", "别标", "别加"].contains(where: text.replacingOccurrences(of: "分别", with: "逐个").contains)
    }
}
