import CoreGraphics
import Foundation

// MARK: - 归一化坐标与绘图指令模型（Skydive 风格低延迟实时画布协同协议）

/// 归一化点坐标：兼容 `[0, 1]` 浮点与 `[0, 1000]` 整数网格，统一归一化到 `[0, 1]` 视口比例。
public struct RealtimeNormPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        // 同一坐标对共用单位。千分尺上的 (1, 500) 应落在左边缘，而非最右端。
        let scale = max(abs(x), abs(y)) > 1.0001 ? 1000.0 : 1.0
        self.x = x.isFinite ? min(max(x / scale, 0), 1) : 0
        self.y = y.isFinite ? min(max(y / scale, 0), 1) : 0
    }

    public static func normalize(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let unit = abs(value) > 1.0001 ? value / 1000.0 : value
        return min(max(unit, 0.0), 1.0)
    }

    public func toPoint(in viewport: CGRect) -> CGPoint {
        CGPoint(
            x: viewport.minX + CGFloat(x) * viewport.width,
            y: viewport.minY + CGFloat(y) * viewport.height
        )
    }

    public static func parse(_ raw: Any?) -> RealtimeNormPoint? {
        if let arr = raw as? [Any], arr.count >= 2,
           let x = asDouble(arr[0]), let y = asDouble(arr[1]) {
            return RealtimeNormPoint(x: x, y: y)
        }
        if let dict = raw as? [String: Any],
           let x = asDouble(dict["x"]), let y = asDouble(dict["y"]) {
            return RealtimeNormPoint(x: x, y: y)
        }
        return nil
    }
}

/// 归一化视口矩形（同样兼容 `[0, 1]` 与 `[0, 1000]` 坐标系）。
public struct RealtimeNormRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        let usesThousandGrid = max(abs(x), abs(y), abs(width), abs(height)) > 1.0001
        let scale = usesThousandGrid ? 1000.0 : 1.0
        self.x = min(max(x / scale, 0.0), 1.0)
        self.y = min(max(y / scale, 0.0), 1.0)
        self.width = min(max(width / scale, 0.0), 1.0 - self.x)
        self.height = min(max(height / scale, 0.0), 1.0 - self.y)
    }

    public var center: RealtimeNormPoint {
        RealtimeNormPoint(x: x + width * 0.5, y: y + height * 0.5)
    }

    public func toRect(in viewport: CGRect) -> CGRect {
        CGRect(
            x: viewport.minX + CGFloat(x) * viewport.width,
            y: viewport.minY + CGFloat(y) * viewport.height,
            width: CGFloat(width) * viewport.width,
            height: CGFloat(height) * viewport.height
        )
    }

    public static func from(rect: CGRect, in viewport: CGRect) -> RealtimeNormRect {
        // 投影出的原图可能比整个视口更宽，先裁可见区域，避免把 1.5 倍宽度误判为千分尺。
        let rect = rect.intersection(viewport)
        guard !rect.isNull else { return RealtimeNormRect(x: 0, y: 0, width: 0, height: 0) }
        let w = max(viewport.width, 1)
        let h = max(viewport.height, 1)
        return RealtimeNormRect(
            x: Double((rect.minX - viewport.minX) / w),
            y: Double((rect.minY - viewport.minY) / h),
            width: Double(rect.width / w),
            height: Double(rect.height / h)
        )
    }

    public static func parse(_ raw: Any?) -> RealtimeNormRect? {
        if let arr = raw as? [Any], arr.count >= 4,
           let x = asDouble(arr[0]), let y = asDouble(arr[1]),
           let w = asDouble(arr[2]), let h = asDouble(arr[3]) {
            return RealtimeNormRect(x: x, y: y, width: w, height: h)
        }
        if let dict = raw as? [String: Any],
           let x = asDouble(dict["x"]), let y = asDouble(dict["y"]),
           let w = asDouble(dict["width"] ?? dict["w"]),
           let h = asDouble(dict["height"] ?? dict["h"]) {
            return RealtimeNormRect(x: x, y: y, width: w, height: h)
        }
        return nil
    }
}

/// 页面可见语义标注锚点（HTML 真实 DOM `getBoundingClientRect()` 或纸张/PDF 文本块，统一归一化至视口坐标系）。
/// 供 AI 模型与原生 `StrokeSynthesizer` 在圈出/框出/下划线/高亮页面已有公式、标题、提示框或图形时实现 0 像素误差对齐。
public struct RealtimePageLandmark: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case formula
        case heading
        case diagram
        case callout
        case text
        case control

        public static func parse(_ raw: String?) -> Kind {
            guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return .text
            }
            switch key {
            case "formula", "math", "equation", "eq", "katex": return .formula
            case "heading", "title", "header", "h1", "h2", "h3", "h4": return .heading
            case "diagram", "figure", "svg", "canvas", "image", "chart", "plot": return .diagram
            case "callout", "warning", "tip", "note", "alert", "box": return .callout
            case "control", "button", "slider", "input": return .control
            default: return .text
            }
        }
    }

    /// 短锚点标识（如 `"L1"`、`"L2"`）。
    public var id: String
    public var kind: Kind
    /// 精简可读文本或标准数学摘要（如 `"x^2/25.00 + y^2/16.00 = 1"`）。
    public var label: String
    /// 视口归一化精确外框（`0~1`）。
    public var bounds: RealtimeNormRect

    public init(id: String, kind: Kind, label: String, bounds: RealtimeNormRect) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bounds = bounds
    }

    /// 以 `[x0, y0, x1, y1]`（`0~1000` 整数网格）导出精确包围盒，方便多模态模型直接读取左上与右下边界。
    public var bbox1000: [Int] {
        let x0 = Int((bounds.x * 1000.0).rounded())
        let y0 = Int((bounds.y * 1000.0).rounded())
        let x1 = Int(((bounds.x + bounds.width) * 1000.0).rounded())
        let y1 = Int(((bounds.y + bounds.height) * 1000.0).rounded())
        return [
            min(max(x0, 0), 1000),
            min(max(y0, 0), 1000),
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000)
        ]
    }

    public func rect(in viewport: CGRect) -> CGRect {
        bounds.toRect(in: viewport)
    }

    public static func fromBBox1000(
        id: String,
        kind: Kind,
        label: String,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double
    ) -> RealtimePageLandmark {
        let left = min(max(min(x0, x1), 0), 1000)
        let top = min(max(min(y0, y1), 0), 1000)
        let right = min(max(max(x0, x1), left), 1000)
        let bottom = min(max(max(y0, y1), top), 1000)
        return RealtimePageLandmark(
            id: id,
            kind: kind,
            label: label,
            bounds: RealtimeNormRect(
                x: left / 1000.0,
                y: top / 1000.0,
                width: max(0.002, (right - left) / 1000.0),
                height: max(0.002, (bottom - top) / 1000.0)
            )
        )
    }

    public static func parse(_ raw: Any?) -> RealtimePageLandmark? {
        guard let dict = raw as? [String: Any] else { return nil }
        let id = (dict["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (dict["text"] as? String ?? dict["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !label.isEmpty else { return nil }
        let kind = Kind.parse(dict["kind"] as? String ?? dict["type"] as? String)
        if let bbox = (dict["bbox_1000"] as? [Any]) ?? (dict["bbox"] as? [Any]),
           bbox.count >= 4,
           let x0 = asDouble(bbox[0]), let y0 = asDouble(bbox[1]),
           let x1 = asDouble(bbox[2]), let y1 = asDouble(bbox[3]) {
            return fromBBox1000(id: id, kind: kind, label: label, x0: x0, y0: y0, x1: x1, y1: y1)
        }
        if let rect = RealtimeNormRect.parse(dict["bounds"] ?? dict["rect"]) {
            return RealtimePageLandmark(id: id, kind: kind, label: label, bounds: rect)
        }
        return nil
    }

    public var promptJSONObject: [String: Any] {
        [
            "id": id,
            "kind": kind.rawValue,
            "text": label,
            "bbox_1000": bbox1000
        ]
    }
}

/// HTML `WKWebView` 布局视口 DOM `getBoundingClientRect()` ↔ 原生 `workspaceContainerView` 视口截图与笔迹层同源坐标映射器：
/// 同时精确覆盖 1x 文档滚动、`100dvh` 内部容器滚动、Stage Manager 窗口等比 `fitScale`、双指放大平移（`> 1x`）与 `< 1x` 居中橡皮筋缩放，
/// 确保给 AI 看的截图 `0..1000`、`page_landmarks` `bbox_1000` 与 `StrokeSynthesizer` / `convertHTMLViewportPointToContent` 100% 像素级零偏移重合。
public enum HTMLViewportDOMCoordinateMapper {
    public static func mapDOMRectToViewport(
        domRectInLayoutViewport: CGRect,
        layoutViewportSize: CGSize,
        windowScrollOffset: CGPoint,
        webViewBoundsSize: CGSize,
        workspaceViewportBounds: CGRect,
        nativeZoomScale: CGFloat,
        nativeContentOffset: CGPoint
    ) -> CGRect {
        // iOS WKWebView 中 WKContentView 本身即为 1:1 CSS 像素，nativeZoomScale（visualZoom * fitScale）
        // 已完整包含 CSS -> webView -> workspace 各向同性缩放（与 InkAnchorEngine.computeNativeWebViewTransform 严格同构互逆），
        // 严禁再乘 webViewBoundsSize / layoutViewportSize，避免非 device-width 视口（如 width=1280, webW=1024, zoom=0.8）发生双重缩放。
        _ = layoutViewportSize
        _ = webViewBoundsSize
        let scale = max(nativeZoomScale, 0.05)
        let docCSSX = domRectInLayoutViewport.minX + windowScrollOffset.x
        let docCSSY = domRectInLayoutViewport.minY + windowScrollOffset.y

        let screenX = workspaceViewportBounds.minX + docCSSX * scale - nativeContentOffset.x
        let screenY = workspaceViewportBounds.minY + docCSSY * scale - nativeContentOffset.y
        return CGRect(
            x: screenX,
            y: screenY,
            width: max(0, domRectInLayoutViewport.width * scale),
            height: max(0, domRectInLayoutViewport.height * scale)
        )
    }

    public static func mapDOMRectToVisibleViewport(
        domRectInLayoutViewport: CGRect,
        layoutViewportSize: CGSize,
        windowScrollOffset: CGPoint,
        webViewBoundsSize: CGSize,
        workspaceViewportBounds: CGRect,
        nativeZoomScale: CGFloat,
        nativeContentOffset: CGPoint,
        minVisibleDimension: CGFloat = 6.0
    ) -> CGRect? {
        guard workspaceViewportBounds.width > 10, workspaceViewportBounds.height > 10 else {
            return nil
        }
        let mapped = mapDOMRectToViewport(
            domRectInLayoutViewport: domRectInLayoutViewport,
            layoutViewportSize: layoutViewportSize,
            windowScrollOffset: windowScrollOffset,
            webViewBoundsSize: webViewBoundsSize,
            workspaceViewportBounds: workspaceViewportBounds,
            nativeZoomScale: nativeZoomScale,
            nativeContentOffset: nativeContentOffset
        )
        let clipped = mapped.intersection(workspaceViewportBounds)
        guard !clipped.isNull,
              clipped.width >= minVisibleDimension,
              clipped.height >= minVisibleDimension else {
            return nil
        }
        return clipped
    }

    public static func mapDOMRectToVisibleNormRect(
        domRectInLayoutViewport: CGRect,
        layoutViewportSize: CGSize,
        windowScrollOffset: CGPoint,
        webViewBoundsSize: CGSize,
        workspaceViewportBounds: CGRect,
        nativeZoomScale: CGFloat,
        nativeContentOffset: CGPoint,
        minVisibleDimension: CGFloat = 6.0
    ) -> RealtimeNormRect? {
        guard let visible = mapDOMRectToVisibleViewport(
            domRectInLayoutViewport: domRectInLayoutViewport,
            layoutViewportSize: layoutViewportSize,
            windowScrollOffset: windowScrollOffset,
            webViewBoundsSize: webViewBoundsSize,
            workspaceViewportBounds: workspaceViewportBounds,
            nativeZoomScale: nativeZoomScale,
            nativeContentOffset: nativeContentOffset,
            minVisibleDimension: minVisibleDimension
        ) else {
            return nil
        }
        return RealtimeNormRect.from(rect: visible, in: workspaceViewportBounds)
    }
}

/// 纸张 / PDF / 无限白板（`PageStackController`）视口坐标 ↔ 页内 `PKDrawing` 点坐标同源映射器：
/// `PageStack` 将每页 slot 缩放到 `layout.frames[pageIndex].scaled(by: bakedScale)`，且 `PageCanvasView` (`PKCanvasView`)
/// 自身作为 `UIScrollView` 持有 `zoomScale = bakedScale` 与 `contentOffset = target.origin`（均处于 `bakedScale` 放大后的坐标系），
/// 而 `PKDrawing` 内的 `PKStrokePoint.location` 严格存储在未缩放的页内点坐标系（`0...page.size`）。
/// 若直接调用 `pageCanvas.convert(pt, from: pageStack.view)` 而未除以 `bakedScale`，会导致：
/// - 无限白板（中心 `20_000, 20_000`，`bakedScale ≈ 2.2`）笔迹落到 `~44_000` 彻底飞出 `40_000×40_000` 白板视野；
/// - 普通空白页与 PDF 页笔迹被放大 `bakedScale` 倍并附加未除缩放的滚动偏移，落到页外被 `slot` 裁切完全消失。
public enum PaperViewportCoordinateMapper {
    /// 将 `contentView` 坐标系中的点（经 `contentView.convert(viewportPoint, from: sourceView)` 得到）
    /// 精确换算为目标页 `PKDrawing` 页内点坐标（`0...page.size`）。
    public static func contentPointToPagePoint(
        _ pointInContent: CGPoint,
        pageFrameInPagePoints: CGRect,
        bakedScale: CGFloat
    ) -> CGPoint {
        let scale = max(bakedScale, 0.001)
        let frameInContentX = pageFrameInPagePoints.minX * scale
        let frameInContentY = pageFrameInPagePoints.minY * scale
        return CGPoint(
            x: (pointInContent.x - frameInContentX) / scale,
            y: (pointInContent.y - frameInContentY) / scale
        )
    }

    /// 精确逆变换：将目标页 `PKDrawing` 页内点坐标换算回 `contentView` 坐标系。
    public static func pagePointToContentPoint(
        _ pagePoint: CGPoint,
        pageFrameInPagePoints: CGRect,
        bakedScale: CGFloat
    ) -> CGPoint {
        let scale = max(bakedScale, 0.001)
        return CGPoint(
            x: (pageFrameInPagePoints.minX + pagePoint.x) * scale,
            y: (pageFrameInPagePoints.minY + pagePoint.y) * scale
        )
    }

    /// 将页内矩形精确换算到 `contentView` 坐标系。
    public static func pageRectToContentRect(
        _ pageRect: CGRect,
        pageFrameInPagePoints: CGRect,
        bakedScale: CGFloat
    ) -> CGRect {
        let scale = max(bakedScale, 0.001)
        return CGRect(
            x: (pageFrameInPagePoints.minX + pageRect.minX) * scale,
            y: (pageFrameInPagePoints.minY + pageRect.minY) * scale,
            width: pageRect.width * scale,
            height: pageRect.height * scale
        )
    }

    /// 视口 1pt 对应的目标页 `PKDrawing` 页内点数（用于将视口笔宽/擦除半径无损换算到 `PKStrokePoint.size`）。
    public static func strokeWidthScale(
        bakedScale: CGFloat,
        livePinchZoomScale: CGFloat = 1.0
    ) -> CGFloat {
        let effective = max(bakedScale * max(livePinchZoomScale, 0.05), 0.05)
        return max(0.15, min(4.0, 1.0 / effective))
    }
}

/// 激光笔或视口定位锚点模式。
public enum RealtimeAnchorMode: String, Codable, Hashable, Sendable {
    /// 直接按 `anchor` 给定的视口归一化坐标落笔。
    case viewport
    /// 当用户用激光笔圈住一片空白区时，在激光圈内部左上留边距起笔并按圈宽自动换行约束在圈内。
    case laserInside = "laser_inside"
    /// 落在当前激光笔圈选/指向中心。
    case laserCenter = "laser_center"
    /// 自动落在激光笔圈选区右侧空白处（当激光圈内为密集文字/公式/图形时默认避让位）。
    case laserRight = "laser_right"
    /// 自动落在激光笔圈选区下方空白处。
    case laserBelow = "laser_below"
    /// 自动落在激光笔圈选区上方空白处。
    case laserAbove = "laser_above"
}

/// AI 书写/绘图选用的笔触工具（与 InkBridge 原生 PencilKit 笔刷一一对应）。
public enum RealtimeInkTool: String, Codable, Hashable, Sendable {
    case pen
    case fountainPen = "fountain_pen"
    case monoline
    case pencil
    case marker
    case highlighter
    case dashed

    public static func parse(_ raw: String?) -> RealtimeInkTool {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .pen
        }
        switch key {
        case "fountain_pen", "fountain", "fountainpen": return .fountainPen
        case "monoline", "ballpoint": return .monoline
        case "pencil": return .pencil
        case "marker", "felt", "felt_tip": return .marker
        case "highlighter", "highlight": return .highlighter
        case "dashed", "dash": return .dashed
        default: return .pen
        }
    }
}

/// AI 几何图形类别。
public enum RealtimeShapeKind: String, Codable, Hashable, Sendable {
    case line
    case arrow
    case rect
    case circle
    case ellipse
    case polygon
    case arc
    case angle

    public static func parse(_ raw: String?) -> RealtimeShapeKind? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
            .lowercased(),
              !key.isEmpty else { return nil }
        switch key {
        case "line", "segment", "直线", "线段": return .line
        case "arrow", "vector", "箭头", "向量": return .arrow
        case "rect", "rectangle", "box", "矩形", "长方形": return .rect
        case "circle", "圆", "圆形": return .circle
        case "ellipse", "oval", "椭圆": return .ellipse
        case "polygon", "regular_polygon", "regularpolygon", "ngon", "n_gon",
             "triangle", "equilateral_triangle", "right_triangle", "isosceles_triangle",
             "quad", "quadrilateral", "square", "diamond", "rhombus", "parallelogram", "trapezoid",
             "pentagon", "hexagon", "heptagon", "octagon", "nonagon", "decagon", "dodecagon",
             "多边形", "正多边形", "三角形", "等边三角形", "正三角形", "直角三角形", "等腰三角形",
             "正方形", "四边形", "菱形", "平行四边形", "梯形",
             "五边形", "正五边形", "六边形", "正六边形", "七边形", "正七边形",
             "八边形", "正八边形", "九边形", "十边形", "十二边形":
            return .polygon
        case "arc", "圆弧", "弧": return .arc
        case "angle", "角", "直角": return .angle
        default: return nil
        }
    }

    /// 从常见具名多边形字符串推导默认边数与菱形旋转标记（供缺省 `points` 时精准生成正多边形）。
    public static func inferredPolygonSpec(from raw: String?) -> (sides: Int?, isDiamond: Bool) {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
            .lowercased(),
              !key.isEmpty else {
            return (nil, false)
        }
        switch key {
        case "triangle", "equilateral_triangle", "right_triangle", "isosceles_triangle",
             "三角形", "等边三角形", "正三角形", "直角三角形", "等腰三角形":
            return (3, false)
        case "square", "正方形":
            return (4, false)
        case "diamond", "rhombus", "菱形":
            return (4, true)
        case "quad", "quadrilateral", "四边形":
            return (4, false)
        case "pentagon", "五边形", "正五边形":
            return (5, false)
        case "hexagon", "六边形", "正六边形":
            return (6, false)
        case "heptagon", "七边形", "正七边形":
            return (7, false)
        case "octagon", "八边形", "正八边形":
            return (8, false)
        case "nonagon", "九边形":
            return (9, false)
        case "decagon", "十边形":
            return (10, false)
        case "dodecagon", "十二边形":
            return (12, false)
        default:
            return (nil, false)
        }
    }
}

/// `write_ink` 相对落点的竖直对齐模式（填空题推荐使用 `aboveLine` 使上下分式整体落在横线上方，严防分母穿线）。
public enum WriteInkVerticalAlign: String, Codable, Hashable, Sendable {
    case top = "top"
    case baseline = "baseline"
    case aboveLine = "above_line"

    public static func parse(_ raw: String?) -> WriteInkVerticalAlign? {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "_")
            .lowercased(),
              !key.isEmpty else { return nil }
        switch key {
        case "top": return .top
        case "baseline", "base": return .baseline
        case "above_line", "aboveline", "bottom", "on_line", "underline": return .aboveLine
        default: return nil
        }
    }
}

/// 在屏幕上直接以原生 PencilKit 笔迹写出文字、算式或数学公式。
public struct WriteInkCommand: Codable, Hashable, Sendable {
    public var id: String
    public var text: String
    public var anchor: RealtimeNormPoint?
    /// 明确的视口左上角坐标。独立标注不应接在上一个段落末尾。
    public var exactPlacement = false
    /// visible_plots 中的坐标系 ID，位置相对该图实际边界确定。
    public var targetPlotID: String?
    /// 竖直对齐方式（填空题/分式传 `.aboveLine` 时自动把笔迹底边贴合在横线上方 3pt，不再穿线）。
    public var verticalAlign: WriteInkVerticalAlign?
    /// 可选：目标填空槽 ID（来自 `blank_slots` 如 `"B1"` / `"B5"`），命中后精准居中写入该空格横线上方且不被避让踢飞。
    public var targetBlankID: String?
    public var anchorMode: RealtimeAnchorMode
    public var colorHex: String?
    public var fontSizePt: Double
    public var tool: RealtimeInkTool
    public var lineWidth: Double?
    public var targetLandmarkID: String?
    public var targetText: String?
    public var annotateExisting: Bool
    /// 可选：关联页面主体锚点 ID（如 `"L3"`），用于让新建批注/推导优先落在关联算式/题目紧邻的干净空白处（绝不压盖该算式）。
    public var nearLandmarkID: String?

    public init(
        id: String = UUID().uuidString,
        text: String,
        anchor: RealtimeNormPoint? = nil,
        anchorMode: RealtimeAnchorMode = .viewport,
        colorHex: String? = nil,
        fontSizePt: Double = 26,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        targetLandmarkID: String? = nil,
        targetText: String? = nil,
        annotateExisting: Bool = false,
        nearLandmarkID: String? = nil,
        verticalAlign: WriteInkVerticalAlign? = nil,
        targetBlankID: String? = nil
    ) {
        self.id = id
        self.text = text
        self.anchor = anchor
        self.anchorMode = anchorMode
        self.colorHex = colorHex
        self.fontSizePt = min(max(fontSizePt, 12), 96)
        self.tool = tool
        self.lineWidth = lineWidth
        let trimmedID = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetLandmarkID = (trimmedID?.isEmpty == false) ? trimmedID : nil
        let trimmedTarget = targetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetText = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
        self.annotateExisting = annotateExisting
        let trimmedNear = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nearLandmarkID = (trimmedNear?.isEmpty == false) ? trimmedNear : nil
        self.verticalAlign = verticalAlign
        let trimmedBlank = targetBlankID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetBlankID = (trimmedBlank?.isEmpty == false) ? trimmedBlank : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, anchor, anchorMode, colorHex, fontSizePt, tool, lineWidth, exactPlacement, targetPlotID
        case targetLandmarkID, targetText, annotateExisting, nearLandmarkID, verticalAlign, targetBlankID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            text: try c.decode(String.self, forKey: .text),
            anchor: try c.decodeIfPresent(RealtimeNormPoint.self, forKey: .anchor),
            anchorMode: try c.decodeIfPresent(RealtimeAnchorMode.self, forKey: .anchorMode) ?? .viewport,
            colorHex: try c.decodeIfPresent(String.self, forKey: .colorHex),
            fontSizePt: try c.decodeIfPresent(Double.self, forKey: .fontSizePt) ?? 26,
            tool: try c.decodeIfPresent(RealtimeInkTool.self, forKey: .tool) ?? .pen,
            lineWidth: try c.decodeIfPresent(Double.self, forKey: .lineWidth),
            targetLandmarkID: try c.decodeIfPresent(String.self, forKey: .targetLandmarkID),
            targetText: try c.decodeIfPresent(String.self, forKey: .targetText),
            annotateExisting: try c.decodeIfPresent(Bool.self, forKey: .annotateExisting) ?? false,
            nearLandmarkID: try c.decodeIfPresent(String.self, forKey: .nearLandmarkID),
            verticalAlign: try c.decodeIfPresent(WriteInkVerticalAlign.self, forKey: .verticalAlign),
            targetBlankID: try c.decodeIfPresent(String.self, forKey: .targetBlankID)
        )
        exactPlacement = try c.decodeIfPresent(Bool.self, forKey: .exactPlacement) ?? false
        targetPlotID = try c.decodeIfPresent(String.self, forKey: .targetPlotID)
    }
}

/// 在屏幕上以原生可编辑 `PKStroke` 绘制几何图形（严格对齐 `SnappedShape` 控制点规范）。
public struct DrawShapeCommand: Codable, Hashable, Sendable {
    public var id: String
    /// 由模型明确指定全视口位置，不再另做排版、吸附或改投便签。
    public var exactPlacement = false
    public var kind: RealtimeShapeKind
    public var construction: PolygonCircleConstruction?
    public var targetFigureID: String?
    public var points: [RealtimeNormPoint]
    public var center: RealtimeNormPoint?
    public var radius: Double?
    public var rx: Double?
    public var ry: Double?
    /// 可选：正多边形边数（如 3=三角形、4=正方形、5=五边形、6=六边形、8=八边形）；当 `points` 省略或仅给边界时按圆心与半径精确生成等边多边形。
    public var sides: Int?
    public var rotationDeg: Double
    public var startDeg: Double?
    public var endDeg: Double?
    public var colorHex: String?
    public var lineWidth: Double
    public var dashed: Bool
    public var label: String?
    public var targetLandmarkID: String?
    public var targetText: String?
    public var annotateExisting: Bool
    /// 可选：关联页面主体锚点 ID（如 `"L3"`），新建几何图形优先落在关联算式/题目紧邻空白处且零重叠。
    public var nearLandmarkID: String?

    public init(
        id: String = UUID().uuidString,
        kind: RealtimeShapeKind,
        points: [RealtimeNormPoint] = [],
        center: RealtimeNormPoint? = nil,
        radius: Double? = nil,
        rx: Double? = nil,
        ry: Double? = nil,
        sides: Int? = nil,
        rotationDeg: Double = 0,
        startDeg: Double? = nil,
        endDeg: Double? = nil,
        colorHex: String? = nil,
        lineWidth: Double = 2.6,
        dashed: Bool = false,
        label: String? = nil,
        targetLandmarkID: String? = nil,
        targetText: String? = nil,
        annotateExisting: Bool = false,
        nearLandmarkID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.points = points
        self.center = center
        self.radius = radius.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
        self.rx = rx.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
        self.ry = ry.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
        self.sides = sides.map { min(max($0, 3), 24) }
        self.rotationDeg = rotationDeg
        self.startDeg = startDeg
        self.endDeg = endDeg
        self.colorHex = colorHex
        self.lineWidth = min(max(lineWidth, 0.8), 24)
        self.dashed = dashed
        self.label = label
        let trimmedID = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetLandmarkID = (trimmedID?.isEmpty == false) ? trimmedID : nil
        let trimmedTarget = targetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetText = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
        self.annotateExisting = annotateExisting || self.targetLandmarkID != nil || self.targetText != nil
        let trimmedNear = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nearLandmarkID = (trimmedNear?.isEmpty == false) ? trimmedNear : nil
    }

    private enum CodingKeys: String, CodingKey {
        case exactPlacement, construction, targetFigureID
        case id, kind, points, center, radius, rx, ry, sides, rotationDeg, startDeg, endDeg
        case colorHex, lineWidth, dashed, label
        case targetLandmarkID, targetText, annotateExisting, nearLandmarkID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            kind: try c.decode(RealtimeShapeKind.self, forKey: .kind),
            points: try c.decodeIfPresent([RealtimeNormPoint].self, forKey: .points) ?? [],
            center: try c.decodeIfPresent(RealtimeNormPoint.self, forKey: .center),
            radius: try c.decodeIfPresent(Double.self, forKey: .radius),
            rx: try c.decodeIfPresent(Double.self, forKey: .rx),
            ry: try c.decodeIfPresent(Double.self, forKey: .ry),
            sides: try c.decodeIfPresent(Int.self, forKey: .sides),
            rotationDeg: try c.decodeIfPresent(Double.self, forKey: .rotationDeg) ?? 0,
            startDeg: try c.decodeIfPresent(Double.self, forKey: .startDeg),
            endDeg: try c.decodeIfPresent(Double.self, forKey: .endDeg),
            colorHex: try c.decodeIfPresent(String.self, forKey: .colorHex),
            lineWidth: try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 2.6,
            dashed: try c.decodeIfPresent(Bool.self, forKey: .dashed) ?? false,
            label: try c.decodeIfPresent(String.self, forKey: .label),
            targetLandmarkID: try c.decodeIfPresent(String.self, forKey: .targetLandmarkID),
            targetText: try c.decodeIfPresent(String.self, forKey: .targetText),
            annotateExisting: try c.decodeIfPresent(Bool.self, forKey: .annotateExisting) ?? false,
            nearLandmarkID: try c.decodeIfPresent(String.self, forKey: .nearLandmarkID)
        )
        construction = try c.decodeIfPresent(PolygonCircleConstruction.self, forKey: .construction)
        targetFigureID = try c.decodeIfPresent(String.self, forKey: .targetFigureID)
        exactPlacement = try c.decodeIfPresent(Bool.self, forKey: .exactPlacement) ?? false
    }
}

/// 在屏幕上绘制自由手绘折线、荧光标注或箭头轨迹。
public struct DrawPolylineCommand: Codable, Hashable, Sendable {
    public var id: String
    /// 由模型明确指定全视口位置，不再另做排版、吸附或改投便签。
    public var exactPlacement = false
    public var points: [RealtimeNormPoint]
    public var tool: RealtimeInkTool
    public var colorHex: String?
    public var lineWidth: Double
    public var arrowEnd: Bool
    public var targetLandmarkID: String?
    public var targetText: String?
    public var annotateExisting: Bool
    /// 可选：关联页面主体锚点 ID（如 `"L3"`），新建自由路径优先落在关联主体紧邻空白处。
    public var nearLandmarkID: String?

    public init(
        id: String = UUID().uuidString,
        points: [RealtimeNormPoint],
        tool: RealtimeInkTool = .pen,
        colorHex: String? = nil,
        lineWidth: Double = 2.6,
        arrowEnd: Bool = false,
        targetLandmarkID: String? = nil,
        targetText: String? = nil,
        annotateExisting: Bool = false,
        nearLandmarkID: String? = nil
    ) {
        self.id = id
        self.points = points
        self.tool = tool
        self.colorHex = colorHex
        self.lineWidth = min(max(lineWidth, 0.8), 32)
        self.arrowEnd = arrowEnd
        let trimmedID = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetLandmarkID = (trimmedID?.isEmpty == false) ? trimmedID : nil
        let trimmedTarget = targetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetText = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
        self.annotateExisting = annotateExisting || self.targetLandmarkID != nil || self.targetText != nil
        let trimmedNear = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nearLandmarkID = (trimmedNear?.isEmpty == false) ? trimmedNear : nil
    }

    private enum CodingKeys: String, CodingKey {
        case exactPlacement
        case id, points, tool, colorHex, lineWidth, arrowEnd
        case targetLandmarkID, targetText, annotateExisting, nearLandmarkID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            points: try c.decode([RealtimeNormPoint].self, forKey: .points),
            tool: try c.decodeIfPresent(RealtimeInkTool.self, forKey: .tool) ?? .pen,
            colorHex: try c.decodeIfPresent(String.self, forKey: .colorHex),
            lineWidth: try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 2.6,
            arrowEnd: try c.decodeIfPresent(Bool.self, forKey: .arrowEnd) ?? false,
            targetLandmarkID: try c.decodeIfPresent(String.self, forKey: .targetLandmarkID),
            targetText: try c.decodeIfPresent(String.self, forKey: .targetText),
            annotateExisting: try c.decodeIfPresent(Bool.self, forKey: .annotateExisting) ?? false,
            nearLandmarkID: try c.decodeIfPresent(String.self, forKey: .nearLandmarkID)
        )
        exactPlacement = try c.decodeIfPresent(Bool.self, forKey: .exactPlacement) ?? false
    }
}

/// 函数曲线条目（用于 `DrawAxesPlotCommand`）。
public struct PlotCurveSpec: Codable, Hashable, Sendable {
    public var expr: String
    public var colorHex: String?
    public var dashed: Bool
    public var label: String?

    public init(expr: String, colorHex: String? = nil, dashed: Bool = false, label: String? = nil) {
        self.expr = expr
        self.colorHex = colorHex
        self.dashed = dashed
        self.label = label
    }
}

/// 坐标轴关键点标注。
public struct PlotKeyPointSpec: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var label: String?

    public init(x: Double, y: Double, label: String? = nil) {
        self.x = x
        self.y = y
        self.label = label
    }
}

/// 圆锥曲线规格（用于 `DrawAxesPlotCommand`，原生一步画出双曲线/椭圆/抛物线/圆 + 完整坐标系与渐近线/焦点）。
public struct PlotConicSpec: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case hyperbola = "hyperbola"
        case hyperbolaVertical = "hyperbola_vertical"
        case ellipse = "ellipse"
        case circle = "circle"
        case parabola = "parabola"

        public static func parse(_ raw: String?) -> Kind? {
            guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
            switch key {
            case "hyperbola", "hyperbola_x", "hyperbola_horizontal", "双曲线":
                return .hyperbola
            case "hyperbola_vertical", "hyperbola_y", "vertical_hyperbola", "上下双曲线":
                return .hyperbolaVertical
            case "ellipse", "oval", "椭圆":
                return .ellipse
            case "circle", "圆":
                return .circle
            case "parabola", "parabola_x", "parabola_y", "抛物线":
                return .parabola
            default:
                return nil
            }
        }
    }

    public var kind: Kind
    /// 中心/顶点横坐标（坐标系数值），默认 0。
    public var cx: Double
    /// 中心/顶点纵坐标（坐标系数值），默认 0。
    public var cy: Double
    /// 半实轴 / 半长轴 / 圆半径 / 抛物线焦参数（正数），默认 2.0。
    public var a: Double
    /// 半虚轴 / 半短轴（正数，圆与抛物线可省略），默认 1.5。
    public var b: Double
    /// 抛物线开口或双曲线朝向：`horizontal` / `vertical` / `right` / `left` / `up` / `down`。
    public var orientation: String?
    /// 抛物线标准方程 `y² = 2px` / `x² = 2py` 中的参数 `p`（可选，未传时由 `a` 推导）。
    public var p: Double?
    /// 双曲线是否绘制虚线渐近线（`hyperbola` / `hyperbola_vertical` 默认 true）。
    public var showAsymptotes: Bool
    /// 是否标注焦点 `F₁` / `F₂`（或 `F`）。
    public var showFoci: Bool
    public var colorHex: String?
    public var dashed: Bool
    public var label: String?

    public init(
        kind: Kind,
        cx: Double = 0,
        cy: Double = 0,
        a: Double = 2.0,
        b: Double = 1.5,
        orientation: String? = nil,
        p: Double? = nil,
        showAsymptotes: Bool? = nil,
        showFoci: Bool = false,
        colorHex: String? = nil,
        dashed: Bool = false,
        label: String? = nil
    ) {
        self.kind = kind
        self.cx = cx.isFinite ? cx : 0
        self.cy = cy.isFinite ? cy : 0
        self.a = (a.isFinite && a > 0.05) ? a : 2.0
        self.b = (b.isFinite && b > 0.05) ? b : (kind == .circle ? self.a : 1.5)
        self.orientation = orientation?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.p = p.flatMap { ($0.isFinite && abs($0) > 0.05) ? $0 : nil }
        self.showAsymptotes = showAsymptotes ?? (kind == .hyperbola || kind == .hyperbolaVertical)
        self.showFoci = showFoci
        self.colorHex = colorHex
        self.dashed = dashed
        self.label = label?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 在屏幕上直接以原生 PencilKit 笔迹绘制平面直角坐标系、刻度箭头、函数曲线与标准圆锥曲线。
public struct DrawAxesPlotCommand: Codable, Hashable, Sendable {
    public var id: String
    /// 由模型明确指定全视口位置，不再另做排版、吸附或改投便签。
    public var exactPlacement = false
    public var bounds: RealtimeNormRect
    public var xMin: Double
    public var xMax: Double
    public var yMin: Double
    public var yMax: Double
    public var curves: [PlotCurveSpec]
    public var conics: [PlotConicSpec]
    public var keyPoints: [PlotKeyPointSpec]
    public var axisColorHex: String?
    public var lineWidth: Double
    /// 可选锚点模式（例如红圈空白区内绘图传 `.laserInside`，程序自动居中适配红圈安全内框）。
    public var anchorMode: RealtimeAnchorMode?
    /// 模型是否显式传入了 `bounds`/`rect`；未传时程序可自动适配红圈或上一图形位置。
    public var hasExplicitBounds: Bool
    /// 可选：关联页面主体锚点 ID（如 `"L3"` 椭圆解析式），使坐标系图像优先画在关联解析式紧邻的干净空白处。
    public var nearLandmarkID: String?

    public init(
        id: String = UUID().uuidString,
        bounds: RealtimeNormRect,
        xMin: Double = -5,
        xMax: Double = 5,
        yMin: Double = -5,
        yMax: Double = 5,
        curves: [PlotCurveSpec] = [],
        conics: [PlotConicSpec] = [],
        keyPoints: [PlotKeyPointSpec] = [],
        axisColorHex: String? = nil,
        lineWidth: Double = 2.2,
        anchorMode: RealtimeAnchorMode? = nil,
        hasExplicitBounds: Bool = true,
        nearLandmarkID: String? = nil
    ) {
        self.id = id
        self.bounds = bounds
        self.xMin = xMin
        self.xMax = xMax > xMin ? xMax : xMin + 10
        self.yMin = yMin
        self.yMax = yMax > yMin ? yMax : yMin + 10
        self.curves = curves
        self.conics = conics
        self.keyPoints = keyPoints
        self.axisColorHex = axisColorHex
        self.lineWidth = min(max(lineWidth, 1.0), 10.0)
        self.anchorMode = anchorMode
        self.hasExplicitBounds = hasExplicitBounds
        let trimmedNear = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nearLandmarkID = (trimmedNear?.isEmpty == false) ? trimmedNear : nil
    }

    private enum CodingKeys: String, CodingKey {
        case exactPlacement
        case id, bounds, xMin, xMax, yMin, yMax, curves, conics, keyPoints, axisColorHex, lineWidth, anchorMode, hasExplicitBounds, nearLandmarkID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        let bounds = try c.decode(RealtimeNormRect.self, forKey: .bounds)
        let xMin = try c.decodeIfPresent(Double.self, forKey: .xMin) ?? -5
        let xMax = try c.decodeIfPresent(Double.self, forKey: .xMax) ?? 5
        let yMin = try c.decodeIfPresent(Double.self, forKey: .yMin) ?? -5
        let yMax = try c.decodeIfPresent(Double.self, forKey: .yMax) ?? 5
        let curves = try c.decodeIfPresent([PlotCurveSpec].self, forKey: .curves) ?? []
        let conics = try c.decodeIfPresent([PlotConicSpec].self, forKey: .conics) ?? []
        let keyPoints = try c.decodeIfPresent([PlotKeyPointSpec].self, forKey: .keyPoints) ?? []
        let axisColorHex = try c.decodeIfPresent(String.self, forKey: .axisColorHex)
        let lineWidth = try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 2.2
        let anchorMode = try c.decodeIfPresent(RealtimeAnchorMode.self, forKey: .anchorMode)
        let hasExplicitBounds = try c.decodeIfPresent(Bool.self, forKey: .hasExplicitBounds) ?? true
        let nearLandmarkID = try c.decodeIfPresent(String.self, forKey: .nearLandmarkID)
        self.init(
            id: id,
            bounds: bounds,
            xMin: xMin,
            xMax: xMax,
            yMin: yMin,
            yMax: yMax,
            curves: curves,
            conics: conics,
            keyPoints: keyPoints,
            axisColorHex: axisColorHex,
            lineWidth: lineWidth,
            anchorMode: anchorMode,
            hasExplicitBounds: hasExplicitBounds,
            nearLandmarkID: nearLandmarkID
        )
        exactPlacement = try c.decodeIfPresent(Bool.self, forKey: .exactPlacement) ?? false
    }
}

/// 场景 A（Harness 课件工坊）实时语音联动指令。
public struct CoursewareLiveActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case createSlide = "create_slide"
        case editCurrentSlide = "edit_current_slide"
        case steerRunning = "steer_running"
        case nextSlide = "next_slide"
        case prevSlide = "prev_slide"
        case previewCheck = "preview_check"
    }

    public var id: String
    public var op: Operation
    public var page: Int?
    public var instruction: String

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        page: Int? = nil,
        instruction: String = ""
    ) {
        self.id = id
        self.op = op
        self.page = page
        self.instruction = instruction
    }
}

/// 屏幕/画布交互操控动作（点击、双击、调节滑块/输入值、拖拽、滚动、滑动、翻页/新建页、缩放、切换工具、撤销/重做、清除本页批注）。
public struct UIInteractionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case tap = "tap"
        case doubleTap = "double_tap"
        case setValue = "set_value"
        case drag = "drag"
        case scroll = "scroll"
        case swipe = "swipe"
        case turnPage = "turn_page"
        case zoom = "zoom"
        case switchTool = "switch_tool"
        case undo = "undo"
        case redo = "redo"
        case clearAnnotations = "clear_annotations"
    }

    public var id: String
    public var op: Operation
    /// 归一化视口坐标起点（0~1000 自动归一为 0~1）。
    public var point: RealtimeNormPoint?
    /// 滑动/拖拽终点坐标（可选，未传时按 `direction` + `amount` 计算）。
    public var endPoint: RealtimeNormPoint?
    /// 方向：`up` / `down` / `left` / `right` / `next` / `prev` / `new` / `in` / `out` / `reset`。
    public var direction: String?
    /// 滚动/滑动幅度（占视口比例，默认 0.45，范围 0.08~1.5）。
    public var amount: Double?
    /// 目标按钮、滑块、标签或控件文字（供 HTML 课件 / 工坊精准匹配点击或设值，纯文本模型如 Kimi/DeepSeek 也可精准操控）。
    public var target: String?
    /// 翻页目标页码（从 1 开始）。
    public var page: Int?
    /// 目标缩放倍率（如 1.5、2.0、1.0）。
    public var scale: Double?
    /// 工具名称（`pen` / `pencil` / `highlighter` / `eraser` / `lasso` / `laser` / `hand`）。
    public var tool: String?
    /// 滑块或输入框的绝对目标值（如 `"70"`、`"120"`、`"0.5"`）。
    public var value: String?
    /// 滑块或数值控件的相对增减量（如 `-10`、`+15`）。
    public var delta: Double?
    /// 是否显式新建一页空白页并跳转过去（兼容 `add_page` / `new_page` / `direction:"new"`）。
    public var createNewPage: Bool
    /// 当向后翻页且当前已在最后一页时，是否自动新建空白页并跳转（用于「翻到下一页再画图」等连续复合指令）。
    public var createIfAtEnd: Bool

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        point: RealtimeNormPoint? = nil,
        endPoint: RealtimeNormPoint? = nil,
        direction: String? = nil,
        amount: Double? = nil,
        target: String? = nil,
        page: Int? = nil,
        scale: Double? = nil,
        tool: String? = nil,
        value: String? = nil,
        delta: Double? = nil,
        createNewPage: Bool = false,
        createIfAtEnd: Bool = false
    ) {
        self.id = id
        self.op = op
        self.point = point
        self.endPoint = endPoint
        let rawDir = direction?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedDir: String? = rawDir.flatMap { d in
            switch d {
            case "": return nil
            case "previous", "backward", "back": return "prev"
            case "forward": return "next"
            case "add", "create", "blank", "new_page", "add_page": return "new"
            default: return d
            }
        }
        self.direction = normalizedDir
        self.amount = amount.map { min(max($0, 0.08), 1.5) }
        let trimmedTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.target = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
        self.page = page
        self.scale = scale.map { min(max($0, 0.4), 5.0) }
        let trimmedTool = tool?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.tool = (trimmedTool?.isEmpty == false) ? trimmedTool : nil
        let trimmedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.value = (trimmedValue?.isEmpty == false) ? trimmedValue : nil
        self.delta = delta
        self.createNewPage = createNewPage || (op == .turnPage && normalizedDir == "new")
        self.createIfAtEnd = createIfAtEnd
    }

    private enum CodingKeys: String, CodingKey {
        case id, op, point, endPoint, direction, amount, target, page, scale, tool, value, delta, createNewPage, createIfAtEnd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            op: try c.decode(Operation.self, forKey: .op),
            point: try c.decodeIfPresent(RealtimeNormPoint.self, forKey: .point),
            endPoint: try c.decodeIfPresent(RealtimeNormPoint.self, forKey: .endPoint),
            direction: try c.decodeIfPresent(String.self, forKey: .direction),
            amount: try c.decodeIfPresent(Double.self, forKey: .amount),
            target: try c.decodeIfPresent(String.self, forKey: .target),
            page: try c.decodeIfPresent(Int.self, forKey: .page),
            scale: try c.decodeIfPresent(Double.self, forKey: .scale),
            tool: try c.decodeIfPresent(String.self, forKey: .tool),
            value: try c.decodeIfPresent(String.self, forKey: .value),
            delta: try c.decodeIfPresent(Double.self, forKey: .delta),
            createNewPage: try c.decodeIfPresent(Bool.self, forKey: .createNewPage) ?? false,
            createIfAtEnd: try c.decodeIfPresent(Bool.self, forKey: .createIfAtEnd) ?? false
        )
    }
}

/// 套索仿射变换与 AI 专属笔迹筛选的纯几何数学辅助（跨纸张/PDF/白板与 HTML 双端共享，可直接单元测试）。
public enum RealtimeLassoTransformMath: Sendable {
    public static let minScaleFactor: CGFloat = 0.2
    public static let maxScaleFactor: CGFloat = 4.0

    public static func clampedScaleFactor(_ raw: Double) -> CGFloat {
        guard raw.isFinite, raw > 0 else { return 1.0 }
        return CGFloat(min(max(raw, Double(minScaleFactor)), Double(maxScaleFactor)))
    }

    /// 绕给定中心点顺时针旋转 `angleDeg` 度（iOS / CoreGraphics Y 轴向下坐标系）。
    public static func rotationTransform(angleDeg: Double, around pivot: CGPoint) -> CGAffineTransform {
        guard angleDeg.isFinite else { return .identity }
        let radians = CGFloat(angleDeg * .pi / 180.0)
        return CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
    }

    /// 绕给定中心点等比缩放 `factor` 倍（自动安全钳制至 `0.2...4.0`）。
    public static func scaleTransform(factor: Double, around pivot: CGPoint) -> CGAffineTransform {
        let s = clampedScaleFactor(factor)
        return CGAffineTransform(translationX: -pivot.x, y: -pivot.y)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
    }

    /// 计算套索变换锚点：优先显式 `point`，其次命中笔迹联合外框中心，最后退回选区中心。
    public static func resolvePivot(
        explicitPoint: CGPoint?,
        selectionUnionRect: CGRect,
        fallbackRect: CGRect
    ) -> CGPoint {
        if let explicitPoint {
            return explicitPoint
        }
        if !selectionUnionRect.isNull, !selectionUnionRect.isEmpty {
            return CGPoint(x: selectionUnionRect.midX, y: selectionUnionRect.midY)
        }
        return CGPoint(x: fallbackRect.midX, y: fallbackRect.midY)
    }

    /// 精准剔除命中 `aiTokens`（AI 写入笔迹创建时间指纹集合）的条目，100% 保留其余用户手写笔迹。
    public static func filterRemovingAIStrokes<T>(
        _ items: [T],
        aiTokens: Set<Date>,
        tokenOf: (T) -> Date
    ) -> (kept: [T], removedCount: Int) {
        guard !aiTokens.isEmpty else { return (items, 0) }
        var kept: [T] = []
        kept.reserveCapacity(items.count)
        var removed = 0
        for item in items {
            if aiTokens.contains(tokenOf(item)) {
                removed += 1
            } else {
                kept.append(item)
            }
        }
        return (kept, removed)
    }
}

/// 原生橡皮擦真实擦除笔迹（区域擦除 / 路径擦除 / 擦除最近一批 / 仅清空本会话 AI 笔迹 / 清空本页），严禁用白色画笔遮盖冒充擦除。
public struct EraseInkCommand: Codable, Hashable, Sendable {
    public enum Scope: String, Codable, Hashable, Sendable {
        case region
        case last
        case aiAll = "ai_all"
        case all
    }

    public var id: String
    public var scope: Scope
    /// 可选擦除目标标识（如 `"ai_all"` 表示仅清空本会话 AI 临时笔迹、100% 保留用户手写）。
    public var target: String?
    public var bounds: RealtimeNormRect?
    public var points: [RealtimeNormPoint]
    /// 路径擦除半径（视口像素，默认 26pt）。
    public var radius: Double
    /// 是否同时清理命中区域内的胶带/文本框（`ai_all` 默认 false，其它默认 true）。
    public var includeItems: Bool

    public init(
        id: String = UUID().uuidString,
        scope: Scope = .region,
        target: String? = nil,
        bounds: RealtimeNormRect? = nil,
        points: [RealtimeNormPoint] = [],
        radius: Double = 26,
        includeItems: Bool = true
    ) {
        self.id = id
        let trimmedTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedTarget = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
        if normalizedTarget == "ai_all" || scope == .aiAll {
            self.scope = .aiAll
            self.target = normalizedTarget ?? "ai_all"
        } else {
            self.scope = scope
            self.target = normalizedTarget
        }
        self.bounds = bounds
        self.points = points
        self.radius = min(max(radius, 8), 120)
        self.includeItems = includeItems
    }
}

/// 墨页工具箱原生实体操控指令（复习胶带、可编辑文本框、荧光笔、套索删除/变色/移动/旋转/缩放、直尺、激光笔指示、切换画笔样式）。
public struct ToolboxActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case addTape = "add_tape"
        case toggleTape = "toggle_tape"
        case revealAllTapes = "reveal_all_tapes"
        case coverAllTapes = "cover_all_tapes"
        case removeTape = "remove_tape"
        case addTextBox = "add_text_box"
        case highlight = "highlight"
        case lassoDelete = "lasso_delete"
        case lassoRecolor = "lasso_recolor"
        case lassoMove = "lasso_move"
        case lassoRotate = "lasso_rotate"
        case lassoScale = "lasso_scale"
        case toggleRuler = "toggle_ruler"
        case laserPoint = "laser_point"
        case setBrush = "set_brush"
    }

    public var id: String
    public var op: Operation
    public var bounds: RealtimeNormRect?
    public var point: RealtimeNormPoint?
    public var endPoint: RealtimeNormPoint?
    public var points: [RealtimeNormPoint]
    public var text: String?
    public var colorHex: String?
    public var fontSizePt: Double?
    public var lineWidth: Double?
    public var tool: String?
    public var dashed: Bool?
    public var visible: Bool?
    public var angleDeg: Double?
    /// 套索缩放倍率（0.2 ~ 4.0，用于 `lasso_scale`）。
    public var scaleFactor: Double?
    public var tapeStyle: String?
    public var targetLandmarkID: String?
    public var targetText: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        bounds: RealtimeNormRect? = nil,
        point: RealtimeNormPoint? = nil,
        endPoint: RealtimeNormPoint? = nil,
        points: [RealtimeNormPoint] = [],
        text: String? = nil,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        lineWidth: Double? = nil,
        tool: String? = nil,
        dashed: Bool? = nil,
        visible: Bool? = nil,
        angleDeg: Double? = nil,
        scaleFactor: Double? = nil,
        tapeStyle: String? = nil,
        targetLandmarkID: String? = nil,
        targetText: String? = nil
    ) {
        self.id = id
        self.op = op
        self.bounds = bounds
        self.point = point
        self.endPoint = endPoint
        self.points = points
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = (trimmedText?.isEmpty == false) ? trimmedText : nil
        let trimmedColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = (trimmedColor?.isEmpty == false) ? trimmedColor : nil
        self.fontSizePt = fontSizePt.map { min(max($0, 10), 72) }
        self.lineWidth = lineWidth.map { min(max($0, 0.8), 36) }
        let trimmedTool = tool?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.tool = (trimmedTool?.isEmpty == false) ? trimmedTool : nil
        self.dashed = dashed
        self.visible = visible
        self.angleDeg = angleDeg.flatMap { $0.isFinite ? $0 : nil }
        self.scaleFactor = scaleFactor.flatMap { ($0.isFinite && $0 > 0) ? Double(RealtimeLassoTransformMath.clampedScaleFactor($0)) : nil }
        let trimmedTape = tapeStyle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.tapeStyle = (trimmedTape?.isEmpty == false) ? trimmedTape : nil
        let trimmedID = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetLandmarkID = (trimmedID?.isEmpty == false) ? trimmedID : nil
        let trimmedTarget = targetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetText = (trimmedTarget?.isEmpty == false) ? trimmedTarget : nil
    }
}

/// 可揭开便签纸面质感样式（与画布侧 `StickyNoteStyle` 一一对应）。
public enum RealtimeStickyNoteStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case warmButter
    case sageMint
    case skyMist
    case blushPeach
    case ivoryGrid

    public static func parse(_ raw: String?) -> RealtimeStickyNoteStyle {
        guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased(),
              !key.isEmpty else {
            return .warmButter
        }
        switch key {
        case "warmbutter", "butter", "yellow", "amber", "cream", "暖黄", "黄":
            return .warmButter
        case "sagemint", "mint", "sage", "green", "豆绿", "薄荷绿", "绿":
            return .sageMint
        case "skymist", "sky", "blue", "mist", "雾蓝", "浅蓝", "蓝":
            return .skyMist
        case "blushpeach", "peach", "blush", "pink", "coral", "柔粉", "粉":
            return .blushPeach
        case "ivorygrid", "grid", "ivory", "paper", "方格", "米白方格", "网格":
            return .ivoryGrid
        default:
            return .warmButter
        }
    }
}

/// 可揭开便签（Sticky Note）实时协同指令：支持新建便签手写推导、续写、揭开、盖回、删除、移动、缩放、改标题、换纸色与列出清单。
public struct StickyNoteActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case create
        case append
        case peel
        case unpeel
        case delete
        case deleteAll = "delete_all"
        case move
        case resize
        case updateTitle = "update_title"
        case restyle
        case list
    }

    public var id: String
    public var op: Operation
    /// 目标便签 ID（省略时由画布自动选择最新/当前活跃便签）。
    public var stickyNoteID: String?
    /// 短标题（如「解题过程」「椭圆推导」）。
    public var title: String?
    /// 可选归一化位置（`0~1` 或 `0~1000` 自动归一；未传时程序自动挑靠近关联主体且最少遮挡的位置）。
    public var anchor: RealtimeNormPoint?
    /// 可选归一化宽度（`0~1` 或 `0~1000` 自动归一；省略时按文字自适应）。
    public var width: Double?
    /// 可选归一化高度（`0~1` 或 `0~1000` 自动归一；省略时按行数自适应并在需要时自动撑高）。
    public var height: Double?
    /// 便签纸面质感样式（`warmButter` / `sageMint` / `skyMist` / `blushPeach` / `ivoryGrid`）。
    public var style: RealtimeStickyNoteStyle
    /// 要以高清原生手写笔迹写在便签内的多行文字与数学公式过程。
    public var text: String?
    /// 便签内手写笔迹颜色（可选，默认墨蓝/深墨色）。
    public var colorHex: String?
    /// 便签内手写字号（可选，默认约 21pt）。
    public var fontSizePt: Double?
    /// 可选：关联页面主体锚点 ID（如 `"L3"`），便于便签紧贴该算式正下方或侧边，保持原算式可见。
    public var nearLandmarkID: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        stickyNoteID: String? = nil,
        title: String? = nil,
        anchor: RealtimeNormPoint? = nil,
        width: Double? = nil,
        height: Double? = nil,
        style: RealtimeStickyNoteStyle = .warmButter,
        text: String? = nil,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        nearLandmarkID: String? = nil
    ) {
        self.id = id
        self.op = op
        let trimmedNoteID = stickyNoteID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.stickyNoteID = (trimmedNoteID?.isEmpty == false) ? trimmedNoteID : nil
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.anchor = anchor
        self.width = width.flatMap { raw -> Double? in
            guard raw.isFinite, raw > 0 else { return nil }
            let norm = abs(raw) > 1.0001 ? raw / 1000.0 : raw
            return min(max(norm, 0.14), 0.88)
        }
        self.height = height.flatMap { raw -> Double? in
            guard raw.isFinite, raw > 0 else { return nil }
            let norm = abs(raw) > 1.0001 ? raw / 1000.0 : raw
            return min(max(norm, 0.12), 0.88)
        }
        self.style = style
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = (trimmedText?.isEmpty == false) ? trimmedText : nil
        let trimmedColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = (trimmedColor?.isEmpty == false) ? trimmedColor : nil
        self.fontSizePt = fontSizePt.map { min(max($0, 14), 40) }
        let trimmedNear = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.nearLandmarkID = (trimmedNear?.isEmpty == false) ? trimmedNear : nil
    }
}

/// 当前页面已有便签的轻量只读摘要（注入给实时 AI 上下文 `active_sticky_notes`，支持跨轮续写、揭开与盖回）。
public struct RealtimeActiveStickyNoteSummary: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var bounds: RealtimeNormRect
    public var isPeeled: Bool
    public var style: String
    /// 便签写作纸面剩余可用高度（内容坐标系 pt，供视觉排版导演 AI 判断是否适合继续续写）。
    public var remainingWriteHeightPt: Double?
    /// 便签内是否已有手写笔迹。
    public var hasInk: Bool?

    public init(
        id: String,
        title: String,
        bounds: RealtimeNormRect,
        isPeeled: Bool,
        style: String = RealtimeStickyNoteStyle.warmButter.rawValue,
        remainingWriteHeightPt: Double? = nil,
        hasInk: Bool? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bounds = bounds
        self.isPeeled = isPeeled
        self.style = style
        self.remainingWriteHeightPt = remainingWriteHeightPt.flatMap { $0.isFinite ? max(0, $0) : nil }
        self.hasInk = hasInk
    }

    public var bbox1000: [Int] {
        let x0 = Int((bounds.x * 1000.0).rounded())
        let y0 = Int((bounds.y * 1000.0).rounded())
        let x1 = Int(((bounds.x + bounds.width) * 1000.0).rounded())
        let y1 = Int(((bounds.y + bounds.height) * 1000.0).rounded())
        return [
            min(max(x0, 0), 1000),
            min(max(y0, 0), 1000),
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000)
        ]
    }

    public var promptJSONObject: [String: Any] {
        var dict: [String: Any] = [
            "id": id,
            "title": title,
            "bbox_1000": bbox1000,
            "is_peeled": isPeeled,
            "style": style
        ]
        if let remainingWriteHeightPt {
            dict["remaining_write_height_pt"] = Int(remainingWriteHeightPt.rounded())
        }
        if let hasInk {
            dict["has_ink"] = hasInk
        }
        return dict
    }
}

/// 已落墨 AI 对象自我识别与精确修正指令（`list` / `move` / `replace` / `delete`），按 `CommittedAIItemRegistry` 中的短 ID（如 `AI1`）与笔画指纹零残笔执行。
public struct AIItemActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case list
        case move
        case replace
        case delete
    }

    public var id: String
    public var op: Operation
    /// 目标 AI 对象 ID（如 `"AI5"` / `"latest"`）或内容摘要匹配。
    public var itemID: String?
    /// 批量删除时可传多个 ID（如 `["AI3", "AI5"]`）。
    public var itemIDs: [String]
    /// `move` / `replace` 的目标视口落点（0~1000 自动归一为 0~1）。
    public var targetAnchor: RealtimeNormPoint?
    /// `move` / `replace` 的目标区域包围盒（优先对齐其中心或左下基线）。
    public var targetBounds: RealtimeNormRect?
    /// `move` 相对偏移（0~1000 千分比增量，自动转为 0~1，正右/正下）。
    public var dx: Double?
    public var dy: Double?
    /// `replace` 可选新文本/公式（省略则保留原文本，仅改位置/样式）。
    public var newText: String?
    public var colorHex: String?
    public var fontSizePt: Double?
    public var verticalAlign: WriteInkVerticalAlign?
    /// `move` / `replace` 可直接指定目标填空槽 ID（如 `"B6"`）。
    public var targetBlankID: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        itemID: String? = nil,
        itemIDs: [String] = [],
        targetAnchor: RealtimeNormPoint? = nil,
        targetBounds: RealtimeNormRect? = nil,
        dx: Double? = nil,
        dy: Double? = nil,
        newText: String? = nil,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        verticalAlign: WriteInkVerticalAlign? = nil,
        targetBlankID: String? = nil
    ) {
        self.id = id
        self.op = op
        let trimmedItem = itemID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.itemID = (trimmedItem?.isEmpty == false) ? trimmedItem : nil
        self.itemIDs = itemIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.targetAnchor = targetAnchor
        self.targetBounds = targetBounds
        self.dx = dx.flatMap { v -> Double? in
            guard v.isFinite else { return nil }
            let norm = abs(v) > 1.0001 ? v / 1000.0 : v
            return min(max(norm, -1.0), 1.0)
        }
        self.dy = dy.flatMap { v -> Double? in
            guard v.isFinite else { return nil }
            let norm = abs(v) > 1.0001 ? v / 1000.0 : v
            return min(max(norm, -1.0), 1.0)
        }
        let trimmedText = newText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.newText = (trimmedText?.isEmpty == false) ? trimmedText : nil
        let trimmedColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = (trimmedColor?.isEmpty == false) ? trimmedColor : nil
        self.fontSizePt = fontSizePt.map { min(max($0, 12), 96) }
        self.verticalAlign = verticalAlign
        let trimmedBlank = targetBlankID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetBlankID = (trimmedBlank?.isEmpty == false) ? trimmedBlank : nil
    }
}

/// 完整原生套索工具箱指令（支持真实可视化自由套索/矩形框选底图、移动、删改、复制、截图、转公式、发 AI、连底图讲题与取消选区）。
public struct LassoActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case select
        case move
        case delete
        case recolor
        case rotate
        case scale
        case duplicate
        case copySnapshot = "copy_snapshot"
        case convertMath = "convert_math"
        case askAI = "ask_ai"
        case teach
        case clear
    }

    public var id: String
    public var op: Operation
    /// `"freehand"`（自由套索选笔迹）或 `"rectangle"`（矩形框选底图+笔迹）。
    public var mode: String?
    public var bounds: RealtimeNormRect?
    public var points: [RealtimeNormPoint]
    public var endPoint: RealtimeNormPoint?
    public var pivot: RealtimeNormPoint?
    public var colorHex: String?
    public var angleDeg: Double?
    public var scaleFactor: Double?
    public var targetLandmarkID: String?
    public var targetText: String?
    public var itemIDs: [String]
    /// `ask_ai` 模式：`"solve"` / `"explain"` / `"typeset"`。
    public var aiMode: String?
    /// `teach` 取材模式：`"composite"`（连底图讲） / `"ink_only"`（仅笔迹）。
    public var attachMode: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        mode: String? = nil,
        bounds: RealtimeNormRect? = nil,
        points: [RealtimeNormPoint] = [],
        endPoint: RealtimeNormPoint? = nil,
        pivot: RealtimeNormPoint? = nil,
        colorHex: String? = nil,
        angleDeg: Double? = nil,
        scaleFactor: Double? = nil,
        targetLandmarkID: String? = nil,
        targetText: String? = nil,
        itemIDs: [String] = [],
        aiMode: String? = nil,
        attachMode: String? = nil
    ) {
        self.id = id
        self.op = op
        let m = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.mode = (m?.isEmpty == false) ? m : nil
        self.bounds = bounds
        self.points = points
        self.endPoint = endPoint
        self.pivot = pivot
        let c = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = (c?.isEmpty == false) ? c : nil
        self.angleDeg = angleDeg.flatMap { $0.isFinite ? $0 : nil }
        self.scaleFactor = scaleFactor.flatMap { ($0.isFinite && $0 > 0) ? Double(RealtimeLassoTransformMath.clampedScaleFactor($0)) : nil }
        let lid = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetLandmarkID = (lid?.isEmpty == false) ? lid : nil
        let tt = targetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetText = (tt?.isEmpty == false) ? tt : nil
        self.itemIDs = itemIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let am = aiMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.aiMode = (am?.isEmpty == false) ? am : nil
        let att = attachMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.attachMode = (att?.isEmpty == false) ? att : nil
    }
}

/// 外接投屏与课堂演示模式完整控制指令（开启/关闭投屏、隐私待机壁纸、比例模式、对齐参考框、演示模式、状态查询）。
public struct ProjectionActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case start
        case stop
        case standbyWallpaper = "standby_wallpaper"
        case setAlignment = "set_alignment"
        case fitGuide = "fit_guide"
        case toggleGuideOverlay = "toggle_guide_overlay"
        case setPresentationMode = "set_presentation_mode"
        case status
    }

    public var id: String
    public var op: Operation
    /// `"fit_to_projector_aspect"`（贴合投影仪比例）或 `"full_page"`（全页适配）。
    public var alignmentMode: String?
    /// 开关参考框、演示模式或无外接屏预演开关。
    public var enabled: Bool?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        alignmentMode: String? = nil,
        enabled: Bool? = nil
    ) {
        self.id = id
        self.op = op
        let rawAlign = alignmentMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.alignmentMode = (rawAlign?.isEmpty == false) ? rawAlign : nil
        self.enabled = enabled
    }
}

/// 画布实体与页面管理补充指令（删除页面、切换黑板/页面层、编辑/移动/删除文本框、移除全部胶带）。
public struct CanvasEntityActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case deletePage = "delete_page"
        case switchLayer = "switch_layer"
        case editTextBox = "edit_text_box"
        case moveTextBox = "move_text_box"
        case deleteTextBox = "delete_text_box"
        case removeAllTapes = "remove_all_tapes"
    }

    public var id: String
    public var op: Operation
    public var page: Int?
    public var layer: String?
    public var itemID: String?
    public var point: RealtimeNormPoint?
    public var endPoint: RealtimeNormPoint?
    public var bounds: RealtimeNormRect?
    public var text: String?
    public var colorHex: String?
    public var fontSizePt: Double?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        page: Int? = nil,
        layer: String? = nil,
        itemID: String? = nil,
        point: RealtimeNormPoint? = nil,
        endPoint: RealtimeNormPoint? = nil,
        bounds: RealtimeNormRect? = nil,
        text: String? = nil,
        colorHex: String? = nil,
        fontSizePt: Double? = nil
    ) {
        self.id = id
        self.op = op
        self.page = page
        let l = layer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.layer = (l?.isEmpty == false) ? l : nil
        let iid = itemID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.itemID = (iid?.isEmpty == false) ? iid : nil
        self.point = point
        self.endPoint = endPoint
        self.bounds = bounds
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = (t?.isEmpty == false) ? t : nil
        let c = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.colorHex = (c?.isEmpty == false) ? c : nil
        self.fontSizePt = fontSizePt.map { min(max($0, 10), 72) }
    }
}

/// Skydive Agentic 指令流水线控制原语（声明多步计划、主动抓最新画面/局部放大核验、显式结束或中止）。
public struct PipelineControlCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case setPlan = "set_plan"
        case inspectCanvas = "inspect_canvas"
        case complete
        case abort
    }

    public var id: String
    public var op: Operation
    public var steps: [String]
    public var region: RealtimeNormRect?
    public var summary: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        steps: [String] = [],
        region: RealtimeNormRect? = nil,
        summary: String? = nil
    ) {
        self.id = id
        self.op = op
        self.steps = steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.region = region
        let s = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = (s?.isEmpty == false) ? s : nil
    }
}

/// 实时 AI 讲题正式工具（可作为多步复合流水线中的一步被编排调用）。
public struct TeachingActionCommand: Codable, Hashable, Sendable {
    public enum Operation: String, Codable, Hashable, Sendable {
        case startLesson = "start_lesson"
        case stopLesson = "stop_lesson"
    }

    public var id: String
    public var op: Operation
    public var prompt: String?
    public var region: RealtimeNormRect?
    public var attachMode: String?

    public init(
        id: String = UUID().uuidString,
        op: Operation,
        prompt: String? = nil,
        region: RealtimeNormRect? = nil,
        attachMode: String? = nil
    ) {
        self.id = id
        self.op = op
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prompt = (p?.isEmpty == false) ? p : nil
        self.region = region
        let a = attachMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.attachMode = (a?.isEmpty == false) ? a : nil
    }
}

/// 统一的实时画布 / 工坊动作指令枚举。
public enum RealtimeCanvasAction: Codable, Hashable, Sendable {
    case writeInk(WriteInkCommand)
    case drawShape(DrawShapeCommand)
    case drawPolyline(DrawPolylineCommand)
    case drawAxesPlot(DrawAxesPlotCommand)
    case eraseInk(EraseInkCommand)
    case toolboxAction(ToolboxActionCommand)
    case stickyNote(StickyNoteActionCommand)
    case uiAction(UIInteractionCommand)
    case coursewareLiveAction(CoursewareLiveActionCommand)
    case aiItemAction(AIItemActionCommand)
    case lassoAction(LassoActionCommand)
    case projectionAction(ProjectionActionCommand)
    case entityAction(CanvasEntityActionCommand)
    case pipelineControl(PipelineControlCommand)
    case teachingAction(TeachingActionCommand)

    public var requestsExactPlacement: Bool {
        switch self {
        case .writeInk(let c): (c.exactPlacement && c.anchor != nil) || c.targetPlotID != nil || c.targetBlankID != nil
        case .drawShape(let c): c.exactPlacement && (c.center != nil || !c.points.isEmpty)
        case .drawPolyline(let c): c.exactPlacement
        case .drawAxesPlot(let c): c.exactPlacement && c.hasExplicitBounds
        default: false
        }
    }

    public var commandID: String {
        switch self {
        case .writeInk(let cmd): return cmd.id
        case .drawShape(let cmd): return cmd.id
        case .drawPolyline(let cmd): return cmd.id
        case .drawAxesPlot(let cmd): return cmd.id
        case .eraseInk(let cmd): return cmd.id
        case .toolboxAction(let cmd): return cmd.id
        case .stickyNote(let cmd): return cmd.id
        case .uiAction(let cmd): return cmd.id
        case .coursewareLiveAction(let cmd): return cmd.id
        case .aiItemAction(let cmd): return cmd.id
        case .lassoAction(let cmd): return cmd.id
        case .projectionAction(let cmd): return cmd.id
        case .entityAction(let cmd): return cmd.id
        case .pipelineControl(let cmd): return cmd.id
        case .teachingAction(let cmd): return cmd.id
        }
    }

    public var toolName: String {
        switch self {
        case .writeInk: return "write_ink"
        case .drawShape: return "draw_shape"
        case .drawPolyline: return "draw_polyline"
        case .drawAxesPlot: return "draw_axes_plot"
        case .eraseInk: return "erase_ink"
        case .toolboxAction: return "toolbox_action"
        case .stickyNote: return "sticky_note"
        case .uiAction: return "ui_action"
        case .coursewareLiveAction: return "courseware_live_action"
        case .aiItemAction: return "ai_item_action"
        case .lassoAction: return "lasso_action"
        case .projectionAction: return "projection_action"
        case .entityAction: return "entity_action"
        case .pipelineControl: return "pipeline_control"
        case .teachingAction: return "teaching_action"
        }
    }

    /// 供日志与字幕使用的简短可读摘要。
    public var summary: String {
        switch self {
        case .writeInk(let cmd):
            return "书写：\(cmd.text.prefix(24))"
        case .drawShape(let cmd):
            return "绘制\(cmd.kind.rawValue)"
        case .drawPolyline(let cmd):
            return "绘制路径（\(cmd.points.count) 点）"
        case .drawAxesPlot(let cmd):
            if let firstConic = cmd.conics.first {
                switch firstConic.kind {
                case .hyperbola, .hyperbolaVertical: return "绘制双曲线与坐标系"
                case .ellipse: return "绘制椭圆与坐标系"
                case .circle: return "绘制圆与坐标系"
                case .parabola: return "绘制抛物线与坐标系"
                }
            }
            if cmd.curves.isEmpty {
                return "绘制直角坐标轴"
            }
            return "绘制函数坐标系（\(cmd.curves.count) 条曲线）"
        case .eraseInk(let cmd):
            switch cmd.scope {
            case .all: return "清空本页笔迹"
            case .aiAll: return "清空 AI 临时笔迹"
            case .last: return "擦除上一组笔迹"
            case .region: return "橡皮擦除选定区域"
            }
        case .toolboxAction(let cmd):
            switch cmd.op {
            case .addTape: return "贴上复习胶带"
            case .toggleTape: return "切换胶带揭开/遮盖"
            case .revealAllTapes: return "揭开全部胶带"
            case .coverAllTapes: return "盖上全部胶带"
            case .removeTape: return "移除胶带"
            case .addTextBox: return "插入可编辑文本框"
            case .highlight: return "荧光笔高亮标出"
            case .lassoDelete: return "套索删除选区笔迹"
            case .lassoRecolor: return "套索改色"
            case .lassoMove: return "套索移动选区笔迹"
            case .lassoRotate:
                if let deg = cmd.angleDeg {
                    return "套索旋转 \(Int(deg.rounded()))°"
                }
                return "套索旋转选区笔迹"
            case .lassoScale:
                if let scale = cmd.scaleFactor {
                    return String(format: "套索缩放 %.2f×", scale)
                }
                return "套索缩放选区笔迹"
            case .toggleRuler: return (cmd.visible == false) ? "收起直尺" : "切换直尺"
            case .laserPoint: return "激光笔指向标注"
            case .setBrush: return "调整工具箱笔刷样式"
            }
        case .stickyNote(let cmd):
            switch cmd.op {
            case .create:
                return cmd.title.map { "贴上便签「\($0)」" } ?? "贴上可揭开便签"
            case .append:
                return "在便签续写推导过程"
            case .peel:
                return "揭开便签查看原文"
            case .unpeel:
                return "盖回便签"
            case .delete:
                return "删除便签"
            case .deleteAll:
                return "清空本页便签"
            case .move:
                return "移动便签"
            case .resize:
                return "调整便签尺寸"
            case .updateTitle:
                return "修改便签标题"
            case .restyle:
                return "更换便签样式"
            case .list:
                return "查询当前便签"
            }
        case .uiAction(let cmd):
            switch cmd.op {
            case .tap:
                return cmd.target.map { "点击「\($0)」" } ?? "点击屏幕"
            case .doubleTap:
                return cmd.target.map { "双击「\($0)」" } ?? "双击屏幕"
            case .setValue:
                if let target = cmd.target, let value = cmd.value {
                    return "将「\(target)」调至 \(value)"
                }
                if let value = cmd.value {
                    return "调至 \(value)"
                }
                if let target = cmd.target {
                    return "调整「\(target)」"
                }
                return "调节数值"
            case .drag:
                return "拖拽操作"
            case .scroll, .swipe:
                let dirLabel: String = switch cmd.direction {
                case "up": "向上"
                case "down": "向下"
                case "left": "向左"
                case "right": "向右"
                default: ""
                }
                return "\(dirLabel)滑动页面"
            case .turnPage:
                if cmd.createNewPage { return "新建空白页" }
                if let p = cmd.page { return "翻到第 \(p) 页" }
                return cmd.direction == "prev" ? "上一页" : "下一页"
            case .zoom:
                if cmd.direction == "reset" { return "重置缩放" }
                return cmd.direction == "out" ? "缩小视图" : "放大视图"
            case .switchTool:
                return "切换工具"
            case .undo:
                return "撤销"
            case .redo:
                return "重做"
            case .clearAnnotations:
                return "清空批注"
            }
        case .coursewareLiveAction(let cmd):
            return "课件联动：\(cmd.op.rawValue)"
        case .aiItemAction(let cmd):
            switch cmd.op {
            case .list: return "查询已落墨 AI 对象"
            case .move: return "精准移动 \(cmd.itemID ?? "AI 笔迹")"
            case .replace: return "精准修正 \(cmd.itemID ?? "AI 笔迹")"
            case .delete: return "精准删除 \(cmd.itemID ?? "AI 笔迹")"
            }
        case .lassoAction(let cmd):
            switch cmd.op {
            case .select: return cmd.mode == "rectangle" ? "矩形框选区域" : "套索选中目标"
            case .move: return "套索移动选区"
            case .delete: return "套索删除选区"
            case .recolor: return "套索改色"
            case .rotate: return "套索旋转选区"
            case .scale: return "套索缩放选区"
            case .duplicate: return "套索复制选区"
            case .copySnapshot: return "套索截图复制"
            case .convertMath: return "套索转标准公式"
            case .askAI: return "套索发给 AI 解析"
            case .teach: return "套索发起 AI 讲题"
            case .clear: return "取消套索选区"
            }
        case .projectionAction(let cmd):
            switch cmd.op {
            case .start: return "开启外接投屏"
            case .stop: return "关闭外接投屏"
            case .standbyWallpaper: return "切换隐私待机壁纸"
            case .setAlignment: return cmd.alignmentMode == "full_page" ? "切至全页投屏" : "切至投影比例贴合"
            case .fitGuide: return "贴合投屏参考框"
            case .toggleGuideOverlay: return "切换投屏参考框"
            case .setPresentationMode: return (cmd.enabled == false) ? "退出全屏演示" : "进入全屏演示"
            case .status: return "查询投屏状态"
            }
        case .entityAction(let cmd):
            switch cmd.op {
            case .deletePage: return "删除页面"
            case .switchLayer: return cmd.layer == "blackboard" ? "切至全局黑板" : "切回本页批注层"
            case .editTextBox: return "修改文本框内容"
            case .moveTextBox: return "移动文本框"
            case .deleteTextBox: return "删除文本框"
            case .removeAllTapes: return "清空本页胶带"
            }
        case .pipelineControl(let cmd):
            switch cmd.op {
            case .setPlan: return "规划 \(cmd.steps.count) 步流水线"
            case .inspectCanvas: return "查看画布核验结果"
            case .complete: return cmd.summary ?? "流水线执行完成"
            case .abort: return cmd.summary ?? "中止流水线"
            }
        case .teachingAction(let cmd):
            return cmd.op == .startLesson ? "进入实时 AI 讲题" : "结束 AI 讲题"
        }
    }

    /// 是否属于改变当前页面或视口几何位置的导航类动作（后续落笔动作必须等待其稳定并刷新新页上下文）。
    public var isPageOrViewportNavigation: Bool {
        switch self {
        case .uiAction(let cmd):
            return [.turnPage, .scroll, .swipe, .zoom].contains(cmd.op)
        case .coursewareLiveAction(let cmd):
            return [.nextSlide, .prevSlide, .createSlide].contains(cmd.op)
        case .entityAction(let cmd):
            return cmd.op == .deletePage || cmd.op == .switchLayer
        default:
            return false
        }
    }

    /// 是否属于切页 / 新建页动作（需要触发页面级切换稳定屏障并锁定新页目标）。
    public var isPageSwitchNavigation: Bool {
        switch self {
        case .uiAction(let cmd):
            return cmd.op == .turnPage
        case .coursewareLiveAction(let cmd):
            return [.nextSlide, .prevSlide, .createSlide].contains(cmd.op)
        case .entityAction(let cmd):
            return cmd.op == .deletePage || cmd.op == .switchLayer
        default:
            return false
        }
    }

    /// 是否属于画布/便签绘图、书写或笔迹编辑动作。
    public var isCanvasInkMutation: Bool {
        switch self {
        case .writeInk, .drawShape, .drawPolyline, .drawAxesPlot, .stickyNote, .eraseInk, .toolboxAction, .aiItemAction, .lassoAction, .entityAction:
            return true
        case .uiAction, .coursewareLiveAction, .projectionAction, .pipelineControl, .teachingAction:
            return false
        }
    }
}

// MARK: - 工具声明与宽松 JSON 解析器（兼容 Gemini / OpenAI / 通用 NDJSON）

public enum RealtimeToolSchemaRegistry {
    /// 面向笔记/课件实时语音看屏协同的系统指令（超低延迟、动作优先、支持书写绘图与点击/滑动/翻页/缩放）。
    public static func systemInstruction(
        includeCoursewareTools: Bool,
        enableVoicePlayback: Bool = false
    ) -> String {
        var lines = [
            "你是墨页（InkBridge）超低延迟实时教学与执行助手（Skydive 双 AI 协同模式 · 内容与教学线程）。",
            "客户端已为你并发启动伴生「视觉排版导演 AI」协同负责屏幕精准落位、字号笔粗、笔刷风格与是否贴便签决策，你只需专注做好教学内容、数学公式推导、图形表达与准确工具调用！同时你依然拥有完整的屏幕上下文（page_landmarks 含 id 如 L1/L2 与精确 bbox_1000、controls、blank_zones、active_sticky_notes、laser_box、last_ai_figure_box_1000）与全部原生工具接口。",
            "画布坐标按整个可视窗口左上 (0,0) 到右下 (1000,1000)，半径按窗口短边的千分比。visible_pages 中每个 bbox_1000 是一张纸的可见范围。请根据用户指向和画面自主选择位置，优先为新图预留作辅助线和外接圆的空间。选好精确的主画布坐标可传 placement=viewport，程序保留原坐标。需要便签时不要传此字段。",
            "补画几何内切圆（内接圆）或外接圆时，用 draw_shape(kind=circle, construction=incircle 或 circumcircle, target_figure_id=visible_polygons 中的 id)。在原图上作图，不新建便签，不擦除原图，不加坐标轴。vertices_1000 是已落墨的真实顶点，不能把外框中心当圆心。",
            "图像下的解析式用 write_ink(text=公式, target_plot_id=visible_plots 里的 id)，每图单独一次，按该图的 equation 写上下分式。各图名称或公式分开写，不将多幅图的标签堆成一列。没有图 ID 可用 placement=viewport 和 anchor 指定每条文字的左上角。修改公式不能擦图或坐标轴，只有用户明确要求文本框才用 add_text_box。",
            "核心执行原则：",
            enableVoicePlayback
                ? "1. 动作绝对优先且完整支持多步连续操作：第一行立刻调用工具执行，最后再附一句不超过 12 字的简短口语确认。"
                : "1. 静默直办且完整支持多步连续操作：禁止输出任何寒暄、解释或 speak 语音字段，直接按先后顺序输出全部所需动作指令立即执行。",
            "2. 多步复合连续指令必须按时间先后顺序发出全部动作（多条 function call 或多行 NDJSON，严禁只发最后一步而跳过前置翻页/新建页/清屏！）：例如「翻到下一页/第 N 页再画抛物线」必须先发 ui_action(op=\"turn_page\", direction=\"next\", create_if_needed=true) 或 page=N，紧接着再发 draw_axes_plot / draw_shape / write_ink；「新建一页再画图再写公式」必须先发 ui_action(op=\"turn_page\", direction=\"new\")，再发 draw_axes_plot，再发 write_ink；「先清空再画新图再写结论」按顺序连发 erase_ink → draw_axes_plot → write_ink。客户端内置严格的顺序执行与翻页稳定屏障：会先完成翻页/新建页、等待新页布局就绪并刷新新页坐标系，再在新页上顺序落笔，绝不会画回旧页。",
            "3. 严格区分「圈出/标注页面已有内容」与「新建示意图/函数图」：① 圈出、框出、划出、下划线、波浪线、高亮、箭头指出页面已有公式或文字时，从 page_landmarks 选出目标并传 target_landmark_id=\"L...\" 与 annotate_existing=true（红圈用 kind=\"ellipse\"、红框用 kind=\"rect\"、下划线用 kind=\"line\"、箭头用 kind=\"arrow\"，color=\"#E0453A\"）；② 绘制全新函数图像或解析几何曲线（双曲线/椭圆/抛物线/圆方程）时，不得传 annotate_existing=true，必须用 draw_axes_plot 连同完整直角坐标系一次画出（圆锥曲线用 conics 数组，函数用 curves 数组），并可附 near_landmark_id=\"L...\" 表明关联算式；追问补画坐标轴/渐近线/焦点时对齐 last_ai_figure_box_1000 原位补全；要求「换一个」时先调 erase_ink(scope=\"last\") 再画新图。",
            "4. 写字、填空精准落位与可揭开便签（sticky_note）：① 数学公式请始终使用标准 LaTeX；填空题优先参考上下文 blank_slots 中的独立空格 id（B1/B2...）与 baseline_y_1000，调用 write_ink 传 target_blank_id=\"B...\" 与 vertical_align=\"above_line\"（或 placement=\"viewport\" + 精确 anchor + vertical_align=\"above_line\"），严禁压住印刷等号「=」或让分母穿破下划线；② 你写下的每一项都会登记在 committed_ai_items 台账（含短 ID 如 AI1/AI2...、文本与实时 bbox_1000）。当用户要求修正、挪动、改写或删除你刚填的内容时，严禁盲猜矩形擦除重画，必须直接调用 ai_item_action（move / replace / delete / list）指定 item_id 精准修改，零残笔零误伤！③ 可揭开便签 sticky_note 完整支持 create / append / peel / unpeel / delete / delete_all / move / resize / update_title / restyle / list，用户说「删除便签」时必须立即调用 sticky_note(action=\"delete\")！",
            "5. 擦除笔迹必须调用 erase_ink（scope=\"region\"/\"last\"/\"ai_all\"/\"all\"；连续追问换画新图时优先调用 erase_ink(scope=\"ai_all\", target=\"ai_all\") 仅清空本会话 AI 临时笔迹并 100% 保留用户自己的手写内容），严禁用画白线冒充擦除。",
            "6. 完整工具箱全能力自由调用：① 套索统一支持 lasso_action（select 真正拉起自由套索或矩形框选底图、move/delete/recolor/rotate/scale/duplicate/copy_snapshot/convert_math/ask_ai/teach/clear；同时兼容 toolbox_action 的 lasso_move/lasso_rotate/lasso_scale/lasso_recolor/lasso_delete）——用户说「用套索选中题目/笔迹」时必须调用 lasso_action(op=\"select\")，严禁用 draw_shape(ellipse) 画圈冒充套索！② 投屏控制调用 projection_action（start/stop/standby_wallpaper/set_alignment/fit_guide/toggle_guide_overlay/set_presentation_mode/status）；③ 胶带/文本框/荧光笔/直尺/激光笔/笔刷调用 toolbox_action 与 entity_action（delete_page/switch_layer/edit_text_box/move_text_box/delete_text_box/remove_all_tapes）；④ 讲题联动调用 teaching_action(op=\"start_lesson\")。",
            "7. Agentic 指令流水线（支持长指令、多步指令、逐页/逐题循环指令与视觉自检纠偏）：复杂多步或循环任务可先调用 pipeline_control(op=\"set_plan\", steps=[...])，按步执行；每步落盘后你可调用 pipeline_control(op=\"inspect_canvas\", region=...) 获取最新真实画面与 committed_ai_items 核验结果，发现偏移立即用 ai_item_action(op=\"move\"/\"replace\") 自我修正，全部无误后调用 pipeline_control(op=\"complete\") 结束。",
            "8. 操控 HTML 课件与界面控件统一调用 ui_action（点击 tap、调节滑块/数值必须用 set_value 传 target 与 value/delta、拖拽 drag、滚动 scroll、翻页/新建空白页 turn_page 支持 direction=\"next\"/\"prev\"/\"new\" 与 page 与 create_if_needed=true、缩放 zoom、切工具 switch_tool、撤销/重做 undo/redo）。",
            "9. 诚实底线：用户输入明显未说完的碎片时严禁擅自乱写无关内容；凡用户要求操作画布、便签、套索、投屏、滑块、工具箱、翻页或纠偏，必须真正发出对应工具指令，绝不口头假装已完成或漏掉前置步骤。"
        ]
        if includeCoursewareTools {
            lines.append("10. 在 Harness 课件工坊中新增/修改/纠偏课件页时，立刻调用 courseware_live_action（运行中用 steer_running，单页改用 edit_current_slide，新建用 create_slide）。")
        }
        return lines.joined(separator: "\n")
    }

    /// 供流式极速模式（Gemini / Kimi k3.2-flash / DeepSeek / 千问 / Claude / Ollama）使用的 NDJSON 协议提示词后缀。
    public static func ndjsonFallbackDirective(enableVoicePlayback: Bool) -> String {
        var text = """
        严格按 NDJSON 输出（每行一个独立 JSON 对象，不要输出 Markdown 围栏或多余文字，第一行必须是执行动作，每闭合一行客户端立刻执行）：
        - 写字/公式/精准填空（有空白区或 blank_slots 时优先传 target_blank_id="B..." 与 vertical_align="above_line"，或 placement="viewport" + anchor + vertical_align="above_line"，分式自动贴合横线上方不压等号）：{"tool":"write_ink","text":"1-2\\\\sin^{2}\\\\alpha","target_blank_id":"B6","vertical_align":"above_line","color":"#1E4FB8","font_size":24}
        - AI 已落墨对象自我识别与精准修正（根据上下文 committed_ai_items 中的 AI1/AI2... 直接移动/替换/删除，零残笔）：
          {"tool":"ai_item_action","op":"move","item_id":"AI5","target_blank_id":"B6"} 或 {"tool":"ai_item_action","op":"move","item_id":"AI5","dx":120,"dy":0}
          {"tool":"ai_item_action","op":"replace","item_id":"AI3","text":"\\\\frac{\\\\tan\\\\alpha+\\\\tan\\\\beta}{1-\\\\tan\\\\alpha\\\\tan\\\\beta}","vertical_align":"above_line"}
          {"tool":"ai_item_action","op":"delete","item_id":"AI5"} 或 {"tool":"ai_item_action","op":"list"}
        - 可揭开便签（完整支持 create / append / peel / unpeel / delete / delete_all / move / resize / update_title / restyle / list）：
          贴新便签并手写推导：{"tool":"sticky_note","action":"create","title":"椭圆推导","text":"解：由 a = 5, b = 4\\n得 c = \\\\sqrt{a^2 - b^2} = 3","style":"warmButter","near_landmark_id":"L3"}
          续写/揭开/盖回/删除/移动便签：{"tool":"sticky_note","action":"append","text":"焦距 2c = 6"} / {"tool":"sticky_note","action":"peel"} / {"tool":"sticky_note","action":"unpeel"} / {"tool":"sticky_note","action":"delete"} / {"tool":"sticky_note","action":"delete_all"} / {"tool":"sticky_note","action":"move","anchor":{"x":520,"y":240}}
        - 完整套索（真实选中题目/笔迹必须用 lasso_action，严禁用 draw_shape 画圈冒充套索！mode 支持 freehand/rectangle）：
          选中题目或笔迹：{"tool":"lasso_action","op":"select","mode":"rectangle","target_landmark_id":"L2"} 或 {"tool":"lasso_action","op":"select","mode":"freehand","bounds":{"x":200,"y":200,"w":400,"h":160}}
          对选区执行操作：{"tool":"lasso_action","op":"move","end_point":{"x":600,"y":400}} / {"tool":"lasso_action","op":"delete"} / {"tool":"lasso_action","op":"recolor","color":"#E0453A"} / {"tool":"lasso_action","op":"duplicate"} / {"tool":"lasso_action","op":"convert_math"} / {"tool":"lasso_action","op":"ask_ai","ai_mode":"explain"} / {"tool":"lasso_action","op":"teach","attach_mode":"composite"} / {"tool":"lasso_action","op":"clear"}
        - 外接投屏控制（projection_action）：
          {"tool":"projection_action","op":"start"} / {"tool":"projection_action","op":"stop"} / {"tool":"projection_action","op":"standby_wallpaper"} / {"tool":"projection_action","op":"set_alignment","alignment_mode":"full_page"} / {"tool":"projection_action","op":"set_alignment","alignment_mode":"fit_to_projector_aspect"} / {"tool":"projection_action","op":"fit_guide"} / {"tool":"projection_action","op":"set_presentation_mode","enabled":true} / {"tool":"projection_action","op":"status"}
        - 页面/图层/文本框/胶带扩展（entity_action）与 AI 讲题（teaching_action）：
          {"tool":"entity_action","op":"delete_page"} / {"tool":"entity_action","op":"switch_layer","layer":"blackboard"} / {"tool":"entity_action","op":"edit_text_box","text":"新内容"} / {"tool":"entity_action","op":"delete_text_box"} / {"tool":"entity_action","op":"remove_all_tapes"} / {"tool":"teaching_action","op":"start_lesson","attach_mode":"composite"}
        - 指令流水线控制（pipeline_control，用于多步规划、主动看图核验与显式结束）：
          {"tool":"pipeline_control","op":"set_plan","steps":["逐题填入6空","复核位置并纠偏"]} / {"tool":"pipeline_control","op":"inspect_canvas","region":{"x":120,"y":580,"w":760,"h":120}} / {"tool":"pipeline_control","op":"complete","summary":"已完成"}
        - 圈出/框出/下划线/指向页面已有公式或文字（优先从上下文 page_landmarks 取对应 id 填入 target_landmark_id 并设 annotate_existing:true，客户端自动按真实 DOM 像素外框零误差套住）：
          红圈套住公式：{"tool":"draw_shape","kind":"ellipse","target_landmark_id":"L2","target_text":"x^2/25.00 + y^2/16.00 = 1","annotate_existing":true,"color":"#E0453A","width":2.8}
          红框/下划线/箭头指向已有元素：{"tool":"draw_shape","kind":"rect","target_landmark_id":"L4","annotate_existing":true,"color":"#E0453A"} 或 {"tool":"draw_shape","kind":"line","target_landmark_id":"L2","annotate_existing":true,"color":"#E0453A"}
        - 直接在纸页或主画布选定精确位置时，draw_shape、draw_polyline、draw_axes_plot 可传 "placement":"viewport"，全部点均为全视口千分坐标，画在 visible_pages 给出的同一纸面内。要画入便签时省略 placement。
        - 每个图下面分别标注用多次 {"tool":"write_ink","target_plot_id":"从 visible_plots 复制具体 id","text":"对应图的解析式"}。没有 id 时给各条独立的 "placement":"viewport" 和 "anchor"。仅写公式切勿擦除或重画坐标系。
        - 在已有多边形上作圆：{"tool":"draw_shape","kind":"circle","construction":"circumcircle","target_figure_id":"从 visible_polygons 复制原图 id"}。内切圆改用 incircle。省略 id 指最近一幅图，省略圆心与半径。
        - 画全新几何图与多边形（三角形/正方形/矩形/五边形/六边形/八边形等一切多边形必须单次调用 draw_shape，严格只画 N 条干净直线边，严禁用 draw_polyline 描多边形或拆成多条重复线段叠加！新建示意图不得设 annotate_existing:true，若与某算式相关请传 near_landmark_id="L..." 就近画在空白区）：
          三角形（传 3 个精确顶点，勿重复起点）：{"tool":"draw_shape","kind":"triangle","points":[{"x":350,"y":280},{"x":260,"y":460},{"x":440,"y":460}],"color":"#1E4FB8","width":2.6}
          正多边形（如正方形/正五/六/八边形，优先传 center + radius + sides，客户端自动按真实屏幕纵横比精确生成等边多边形）：{"tool":"draw_shape","kind":"octagon","center":{"x":520,"y":420},"radius":140,"sides":8,"color":"#1E4FB8","width":2.6}
          直线/箭头/矩形：{"tool":"draw_shape","kind":"arrow","points":[{"x":300,"y":400},{"x":500,"y":320}],"near_landmark_id":"L3","color":"#E0453A","width":2.6,"dashed":false}
        - 画自由手绘路径（仅用于波浪下划线、自由曲线或勾画批注，画多边形请用 draw_shape）：{"tool":"draw_polyline","points":[{"x":200,"y":200},{"x":260,"y":240}],"tool_kind":"pen","color":"#1C1E22","width":2.4}
        - 画坐标系与函数/圆锥曲线（画双曲线/椭圆/抛物线/圆方程/函数图必须一步带完整坐标轴，严禁只用 draw_polyline 漏画坐标轴；若与屏幕某解析式相关务必传 near_landmark_id="L..." 就近落位；空白红圈内加 anchor_mode="laser_inside"；补画坐标轴时 bounds 对齐 last_ai_figure_box_1000 且 curves 可为空）：
          函数示例：{"tool":"draw_axes_plot","bounds":{"x":580,"y":360,"w":340,"h":210},"anchor_mode":"laser_inside","near_landmark_id":"L3","x_range":[-4,4],"y_range":[-4,6],"curves":[{"expr":"x^2","color":"#1E78FF","label":"y = x^2"}]}
          双曲线/圆锥曲线示例：{"tool":"draw_axes_plot","bounds":{"x":580,"y":360,"w":340,"h":210},"anchor_mode":"laser_inside","x_range":[-5,5],"y_range":[-4,4],"conics":[{"kind":"hyperbola","a":1.6,"b":1.2,"show_asymptotes":true,"color":"#1E78FF"}]}
          支持 conic kind：hyperbola（左右支双曲线）、hyperbola_vertical（上下支双曲线）、ellipse（椭圆）、parabola（抛物线，可设 orientation="right"/"left"/"up"/"down" 与 p）、circle（圆）。
        - 橡皮擦除笔迹（严禁用画白线代替擦除；连续画新图前如需清场且保留用户手写，用 target="ai_all"）：
          {"tool":"erase_ink","scope":"region","bounds":{"x":650,"y":720,"w":260,"h":150}} 或 {"tool":"erase_ink","scope":"last"} 或 {"tool":"erase_ink","scope":"ai_all","target":"ai_all"}（仅清空本会话 AI 临时笔迹，100% 保留用户手写） 或 {"tool":"erase_ink","scope":"all"}
        - 工具箱原生操作（胶带/文本框/荧光笔/套索删改移旋缩/直尺/激光笔/改笔刷；连续多轮画图空间不足时，先用 lasso_move/lasso_scale/lasso_rotate 腾挪/缩小/旋转旧图，或用 erase_ink(target="ai_all") 清理旧 AI 笔迹，严禁新图叠画在旧图上）：
          {"tool":"toolbox_action","op":"add_tape","bounds":{"x":600,"y":520,"w":180,"h":36},"tape_style":"classicCream"}
          {"tool":"toolbox_action","op":"reveal_all_tapes"} / {"tool":"toolbox_action","op":"cover_all_tapes"} / {"tool":"toolbox_action","op":"remove_tape","point":{"x":680,"y":540}}
          {"tool":"toolbox_action","op":"add_text_box","text":"重点：同位角相等","point":{"x":640,"y":760},"font_size":18,"color":"#1C1E22"}
          {"tool":"toolbox_action","op":"highlight","bounds":{"x":600,"y":500,"w":240,"h":26},"color":"#F2C230"}
          {"tool":"toolbox_action","op":"lasso_recolor","bounds":{"x":600,"y":700,"w":260,"h":160},"color":"#E0453A"} / {"tool":"toolbox_action","op":"lasso_move","bounds":{"x":600,"y":700,"w":260,"h":160},"end_point":{"x":220,"y":760}} / {"tool":"toolbox_action","op":"lasso_rotate","bounds":{"x":600,"y":700,"w":260,"h":160},"angle_deg":90} / {"tool":"toolbox_action","op":"lasso_scale","bounds":{"x":600,"y":700,"w":260,"h":160},"scale_factor":0.75} / {"tool":"toolbox_action","op":"lasso_delete","bounds":{"x":600,"y":700,"w":260,"h":160}}
          {"tool":"toolbox_action","op":"toggle_ruler","visible":true} / {"tool":"toolbox_action","op":"laser_point","point":{"x":350,"y":420}} / {"tool":"toolbox_action","op":"set_brush","tool_kind":"highlighter","color":"#F2C230","width":18}
        - 点击/调滑块/拖拽/滑动/翻页/缩放/切工具/撤销：
          {"tool":"ui_action","op":"tap","target":"开始演示","point":{"x":500,"y":620}}
          {"tool":"ui_action","op":"set_value","target":"截线 c 倾角 α","value":"70"} 或 {"tool":"ui_action","op":"set_value","target":"倾角 α","direction":"left","delta":-10}
          {"tool":"ui_action","op":"drag","point":{"x":420,"y":500},"end_point":{"x":620,"y":500}}
          {"tool":"ui_action","op":"scroll","direction":"down","amount":0.5,"point":{"x":500,"y":500}}
          {"tool":"ui_action","op":"turn_page","direction":"next","create_if_needed":true} 或 {"tool":"ui_action","op":"turn_page","page":3} 或 新建空白页 {"tool":"ui_action","op":"turn_page","direction":"new"}
          {"tool":"ui_action","op":"zoom","direction":"in"} / {"tool":"ui_action","op":"switch_tool","tool_kind":"eraser"} / {"tool":"ui_action","op":"undo"}
        - 多步连续复合指令（必须按先后顺序逐行输出全部动作，客户端严格串行执行并在翻页/新建页后自动等待页面稳定、刷新新页坐标再执行后续绘图/书写，绝不漏掉翻页或画回旧页）：
          例「跳转到下一页然后在新页面画抛物线再写顶点坐标」：
          {"tool":"ui_action","op":"turn_page","direction":"next","create_if_needed":true}
          {"tool":"draw_axes_plot","bounds":{"x":220,"y":200,"w":540,"h":380},"x_range":[-4,4],"y_range":[-2,8],"curves":[{"expr":"x^2","color":"#1E78FF","label":"y = x^2"}]}
          {"tool":"write_ink","text":"顶点 (0, 0)","anchor":{"x":580,"y":610}}
          例「新建空白页画一个圆并标出半径 r」：先输出 {"tool":"ui_action","op":"turn_page","direction":"new"}，再输出 {"tool":"draw_shape",...}，再输出 {"tool":"write_ink",...}
        - 课件工坊改稿：{"tool":"courseware_live_action","op":"edit_current_slide","page":1,"instruction":"..."}
        """
        if enableVoicePlayback {
            text += "\n- 简短口语确认（必须放最后一行，≤12字）：{\"speak\":\"写好了。\"}"
        } else {
            text += "\n- 静默执行：不要输出 speak 字段，直接输出上述动作 JSON 即可。"
        }
        return text
    }

    /// 兼容无参读取（默认静默模式）。
    public static let ndjsonFallbackDirective: String = ndjsonFallbackDirective(enableVoicePlayback: false)

    /// OpenAI Realtime API `tools` JSON 声明。
    public static func openAIToolDeclarations(includeCoursewareTools: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            openAITool(
                name: "write_ink",
                description: "在屏幕上用原生手写笔迹写出数字、算式、公式（自动渲染上下分式/上下标/根号）或中文短批注。",
                properties: [
                    "text": ["type": "string", "description": "要书写的算式或文字，支持 \\frac{a}{b}、x^2、\\sqrt{x}、\\begin{cases} a \\\\ b \\end{cases}、汉字等"],
                    "anchor": pointSchema("落笔起点（0~1000 归一化视口坐标）"),
                    "placement": ["type": "string", "enum": ["viewport", "auto"], "description": "viewport 保留独立 anchor，不接续上一段"],
                    "target_blank_id": ["type": "string", "description": "可选：上下文 blank_slots 中的填空槽 ID（如 B1/B6），自动居中落在对应横线上方且不被避让踢飞"],
                    "vertical_align": ["type": "string", "enum": ["top", "baseline", "above_line"], "description": "竖直对齐：填空与分式建议传 above_line 使笔迹底边紧贴横线上方，严防穿线"],
                    "target_plot_id": ["type": "string", "description": "对应图像下的解析式或图名，传 visible_plots 中的 id，每图单独调用"],
                    "anchor_mode": ["type": "string", "enum": ["viewport", "laser_inside", "laser_center", "laser_right", "laser_below", "laser_above"]],
                    "color": ["type": "string", "description": "十六进制颜色如 #1E4FB8、#E0453A、#1C1E22"],
                    "font_size": ["type": "number", "description": "字号（14~64pt，默认 28）"],
                    "tool": ["type": "string", "enum": ["pen", "fountain_pen", "monoline", "pencil", "marker", "highlighter"]],
                    "target_landmark_id": ["type": "string", "description": "可选：关联 page_landmarks 中的元素 ID（如 L2），在该公式/文字旁精准批注"],
                    "target_text": ["type": "string", "description": "可选：目标页面元素文本摘要"],
                    "annotate_existing": ["type": "boolean", "description": "是否为对页面已有内容的原位标记（默认 false）"],
                    "near_landmark_id": ["type": "string", "description": "可选：关联主体 page_landmarks ID（如 L3），优先落在紧邻该算式/题目的干净空白处且零重叠"]
                ],
                required: ["text"]
            ),
            openAITool(
                name: "sticky_note",
                description: "完整操控可揭开便签（Sticky Note）：新建并手写推导（create）、续写（append）、揭开（peel）、盖回（unpeel）、删除单个或全部便签（delete / delete_all）、移动（move）、缩放（resize）、改标题（update_title）、换纸色（restyle）与查询清单（list）。",
                properties: [
                    "action": ["type": "string", "enum": ["create", "append", "peel", "unpeel", "delete", "delete_all", "move", "resize", "update_title", "restyle", "list"], "description": "便签操作类型；删除便签必须传 delete 或 delete_all"],
                    "title": ["type": "string", "description": "便签短标题，如「解题过程」「椭圆推导」（create / update_title 时使用）"],
                    "text": ["type": "string", "description": "要工整手写在便签内的多行文字与数学公式过程（支持 \\frac{a}{b}、x^2、\\sqrt{x}、\\begin{cases} a \\\\ b \\end{cases} 等）"],
                    "lines": ["type": "array", "items": ["type": "string"], "description": "可选：按行拆分的推导步骤数组（与 text 二选一）"],
                    "anchor": pointSchema("可选：便签左上角归一化位置（0~1000）；create / move 时使用"),
                    "width": ["type": "number", "description": "可选：便签宽度（0~1000 视口比例，create / resize 时使用）"],
                    "height": ["type": "number", "description": "可选：便签高度（0~1000 视口比例，create / resize 时使用）"],
                    "style": ["type": "string", "enum": ["warmButter", "sageMint", "skyMist", "blushPeach", "ivoryGrid"], "description": "便签纸面风格，默认 warmButter"],
                    "sticky_note_id": ["type": "string", "description": "可选：目标便签 ID（来自 active_sticky_notes，省略时默认操作最新便签）"],
                    "color": ["type": "string", "description": "可选：便签内手写笔迹十六进制颜色"],
                    "font_size": ["type": "number", "description": "可选：便签内手写字号（14~40pt，默认 21）"],
                    "near_landmark_id": ["type": "string", "description": "可选：关联算式/题目的 page_landmarks ID（如 L3）"]
                ],
                required: ["action"]
            ),
            openAITool(
                name: "ai_item_action",
                description: "识别并精确修正 Skydive 已写下的 AI 落墨对象（按上下文 committed_ai_items 中的短 ID 如 AI1/AI5 操作，零残笔、不误伤用户手写）。当用户说填偏了、往右挪、改一下刚才的答案或删掉某个 AI 填写项时必须优先调用此工具！",
                properties: [
                    "op": ["type": "string", "enum": ["list", "move", "replace", "delete"], "description": "list 查询全部已落墨 AI 项；move 精确平移；replace 原位替换文本/位置/样式；delete 精确删除"],
                    "item_id": ["type": "string", "description": "目标 AI 项 ID（如 AI1、AI5 或 latest）"],
                    "item_ids": ["type": "array", "items": ["type": "string"], "description": "批量删除时传多个 AI 项 ID"],
                    "target_anchor": pointSchema("move / replace 的目标视口落点（0~1000）"),
                    "target_bounds": rectSchema("move / replace 的目标区域（0~1000）"),
                    "dx": ["type": "number", "description": "move 水平位移（0~1000 视口千分比，正向右、负向左）"],
                    "dy": ["type": "number", "description": "move 竖直位移（0~1000 视口千分比，正向下、负向上）"],
                    "text": ["type": "string", "description": "replace 时的最新公式或文字（省略则保留原文字仅改位置/样式）"],
                    "color": ["type": "string", "description": "可选新颜色十六进制"],
                    "font_size": ["type": "number", "description": "可选新字号"],
                    "vertical_align": ["type": "string", "enum": ["top", "baseline", "above_line"]],
                    "target_blank_id": ["type": "string", "description": "可选：直接对齐到 blank_slots 中的空格 ID（如 B6）"]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "lasso_action",
                description: "完整原生套索工具：真正拉起可视化自由套索选笔迹或矩形框选底图题目（select），以及对选中区域执行移动、删除、改色、旋转、缩放、复制、截图、转标准公式、发 AI 解析、连底图 AI 讲题或取消选区。用户要求「用套索选中…」时必须调用本工具，严禁用 draw_shape 画圈冒充套索！",
                properties: [
                    "op": ["type": "string", "enum": ["select", "move", "delete", "recolor", "rotate", "scale", "duplicate", "copy_snapshot", "convert_math", "ask_ai", "teach", "clear"]],
                    "mode": ["type": "string", "enum": ["freehand", "rectangle"], "description": "选笔迹用 freehand，框选题目/底图用 rectangle"],
                    "bounds": rectSchema("框选矩形（0~1000）"),
                    "points": ["type": "array", "items": pointSchema("自由套索轮廓点（0~1000）")],
                    "end_point": pointSchema("move 移动终点中心（0~1000）"),
                    "point": pointSchema("rotate / scale 中心点（0~1000）"),
                    "color": ["type": "string"],
                    "angle_deg": ["type": "number"],
                    "scale_factor": ["type": "number"],
                    "target_landmark_id": ["type": "string", "description": "按 page_landmarks ID（如 L2）精准框选对应题目/公式"],
                    "target_text": ["type": "string", "description": "按题目或公式文字定位选区"],
                    "item_ids": ["type": "array", "items": ["type": "string"], "description": "按 committed_ai_items ID 直接选中指定 AI 项"],
                    "ai_mode": ["type": "string", "enum": ["solve", "explain", "typeset"]],
                    "attach_mode": ["type": "string", "enum": ["composite", "ink_only"]]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "projection_action",
                description: "完整控制外接显示器投屏与课堂演示：开启/关闭投屏、一键切隐私待机壁纸、切换比例对齐（贴合投影仪比例 vs 全页模式）、贴合参考框、开关 iPad 对齐参考框、进退全屏演示模式与查询投屏状态。",
                properties: [
                    "op": ["type": "string", "enum": ["start", "stop", "standby_wallpaper", "set_alignment", "fit_guide", "toggle_guide_overlay", "set_presentation_mode", "status"]],
                    "alignment_mode": ["type": "string", "enum": ["fit_to_projector_aspect", "full_page"]],
                    "enabled": ["type": "boolean", "description": "toggle_guide_overlay / set_presentation_mode / start(preview) 开关"]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "entity_action",
                description: "页面与画布实体补充管理：删除页面（delete_page）、切换 HTML 本页层/全局黑板（switch_layer）、编辑/移动/删除文本框（edit_text_box/move_text_box/delete_text_box）、清空本页全部胶带（remove_all_tapes）。",
                properties: [
                    "op": ["type": "string", "enum": ["delete_page", "switch_layer", "edit_text_box", "move_text_box", "delete_text_box", "remove_all_tapes"]],
                    "page": ["type": "integer", "description": "delete_page 目标页码（从 1 开始，省略为当前页）"],
                    "layer": ["type": "string", "enum": ["page", "blackboard"], "description": "switch_layer 目标层"],
                    "item_id": ["type": "string", "description": "可选文本框/实体 AI 项 ID"],
                    "point": pointSchema("目标文本框坐标（0~1000）"),
                    "end_point": pointSchema("move_text_box 终点（0~1000）"),
                    "bounds": rectSchema("目标区域（0~1000）"),
                    "text": ["type": "string", "description": "edit_text_box 新文本"],
                    "color": ["type": "string"],
                    "font_size": ["type": "number"]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "pipeline_control",
                description: "Skydive 多步/循环/复杂指令流水线控制：set_plan 声明执行步骤、inspect_canvas 主动抓取落盘后最新画面（支持局部放大）进行视觉复核、complete 显式完成任务、abort 中止任务。",
                properties: [
                    "op": ["type": "string", "enum": ["set_plan", "inspect_canvas", "complete", "abort"]],
                    "steps": ["type": "array", "items": ["type": "string"], "description": "set_plan 步骤标题列表"],
                    "region": rectSchema("inspect_canvas 可选局部放大区域（0~1000）"),
                    "summary": ["type": "string", "description": "完成或中止摘要"]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "teaching_action",
                description: "在复合流水线或单步口令中启动/停止实时 AI 讲题模式。",
                properties: [
                    "op": ["type": "string", "enum": ["start_lesson", "stop_lesson"]],
                    "prompt": ["type": "string", "description": "讲题需求说明"],
                    "region": rectSchema("可选题目框选区（0~1000）"),
                    "attach_mode": ["type": "string", "enum": ["composite", "ink_only"]]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "draw_shape",
                description: "在屏幕上用原生可编辑几何笔迹绘制直线、箭头、矩形、三角形、正方形、正多边形（五/六/八边形等）、圆、椭圆、圆弧或角度标记；画多边形必须单次调用此工具（传精确顶点 points，或传 center+radius+sides），严禁拆成多条重复线段叠加或用 draw_polyline 近似。圈出/框出/下划线/指向页面已有公式或文字时请传入 target_landmark_id 与 annotate_existing=true。",
                properties: [
                    "placement": ["type": "string", "enum": ["viewport", "auto"], "description": "viewport 采用你指定的全视口精确位置，auto 由排版 AI 选区"],
                    "construction": ["type": "string", "enum": ["incircle", "circumcircle"], "description": "按原多边形的每条边作内切圆或按全部顶点作外接圆，无需估算圆心半径"],
                    "target_figure_id": ["type": "string", "description": "visible_polygons 的原图 id，包括便签内图形"],
                    "kind": ["type": "string", "enum": ["line", "arrow", "rect", "circle", "ellipse", "polygon", "triangle", "square", "pentagon", "hexagon", "octagon", "arc", "angle"]],
                    "points": ["type": "array", "items": pointSchema("顶点 0~1000 坐标（三角形传 3 点、任意多边形传 N 个不重复顶点，自动闭合为 N 条直线边）")],
                    "center": pointSchema("圆心/椭圆心/正多边形中心/弧心 0~1000 坐标"),
                    "radius": ["type": "number", "description": "半径（0~500 归一化值，支持圆与正多边形）"],
                    "sides": ["type": "integer", "description": "正多边形边数（3=三角形、4=正方形、5=五边形、6=六边形、8=八边形等，配合 center+radius 使用）"],
                    "rx": ["type": "number"],
                    "ry": ["type": "number"],
                    "rotation_deg": ["type": "number"],
                    "start_deg": ["type": "number"],
                    "end_deg": ["type": "number"],
                    "color": ["type": "string"],
                    "width": ["type": "number"],
                    "dashed": ["type": "boolean"],
                    "label": ["type": "string", "description": "可选几何标签如 90° 或 h"],
                    "target_landmark_id": ["type": "string", "description": "当圈出/框出/下划线/箭头指向页面已有元素时，填入上下文 page_landmarks 中的 id（如 L2），客户端按真实 DOM 像素外框 0 误差贴合"],
                    "target_text": ["type": "string", "description": "可选：待标注的页面已有公式或文字摘要（如 x^2/25.00 + y^2/16.00 = 1）"],
                    "annotate_existing": ["type": "boolean", "description": "是否在页面已有公式/文字/原图上直接圈画标注（标注已有内容时设为 true，画全新示意图时设为 false）"],
                    "near_landmark_id": ["type": "string", "description": "可选：画全新示意图时传入关联算式/题目的 page_landmarks ID（如 L3），优先画在紧邻该算式的空白区"]
                ],
                required: ["kind"]
            ),
            openAITool(
                name: "draw_polyline",
                description: "用钢笔/荧光笔/虚线笔绘制自由曲线、波浪下划线或勾画批注。",
                properties: [
                    "placement": ["type": "string", "enum": ["viewport", "auto"], "description": "viewport 采用你指定的全视口精确位置，auto 由排版 AI 选区"],
                    "points": ["type": "array", "items": pointSchema("路径点 0~1000 坐标")],
                    "tool": ["type": "string", "enum": ["pen", "fountain_pen", "monoline", "pencil", "marker", "highlighter", "dashed"]],
                    "color": ["type": "string"],
                    "width": ["type": "number"],
                    "arrow_end": ["type": "boolean"],
                    "target_landmark_id": ["type": "string", "description": "可选：绑定 page_landmarks 中的目标元素 ID（如 L2）"],
                    "target_text": ["type": "string", "description": "可选：待勾画/下划线/高亮的页面已有公式或文字摘要"],
                    "annotate_existing": ["type": "boolean", "description": "是否为对页面已有内容的勾画/下划线批注"],
                    "near_landmark_id": ["type": "string", "description": "可选：关联主体 page_landmarks ID（新建线条时就近落位）"]
                ],
                required: ["points"]
            ),
            openAITool(
                name: "draw_axes_plot",
                description: "直接在画布上用原生笔迹一次性画出完整平面直角坐标系（x/y 轴箭头、刻度与原点 O）与函数曲线或标准圆锥曲线（双曲线、椭圆、抛物线、圆）。画双曲线/椭圆/抛物线/函数图像时必须优先调用此工具；仅补画坐标轴时 curves 与 conics 可为空。",
                properties: [
                    "placement": ["type": "string", "enum": ["viewport", "auto"], "description": "viewport 采用你指定的全视口精确位置，auto 由排版 AI 选区"],
                    "bounds": rectSchema("坐标系占据的归一化区域（0~1000）；空白红圈内对齐 suggested_write_zone，补画坐标轴时居中对齐 last_ai_figure_box_1000"),
                    "anchor_mode": ["type": "string", "enum": ["viewport", "laser_inside"]],
                    "near_landmark_id": ["type": "string", "description": "可选：关联解析式/题目的 page_landmarks ID（如 L3 椭圆解析式），图像将优先画在紧邻该算式的干净空白处"],
                    "x_range": ["type": "array", "items": ["type": "number"]],
                    "y_range": ["type": "array", "items": ["type": "number"]],
                    "curves": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "expr": ["type": "string", "description": "函数或隐式圆锥曲线方程，如 x^2 - 2*x + 1、sin(x)、x^2/4 - y^2/4 = 1、y^2 = 4*x"],
                                "color": ["type": "string"],
                                "dashed": ["type": "boolean"],
                                "label": ["type": "string"]
                            ],
                            "required": ["expr"]
                        ]
                    ],
                    "conics": [
                        "type": "array",
                        "description": "标准圆锥曲线列表（双曲线左右/上下支、椭圆、抛物线、圆）",
                        "items": [
                            "type": "object",
                            "properties": [
                                "kind": ["type": "string", "enum": ["hyperbola", "hyperbola_vertical", "ellipse", "parabola", "circle"]],
                                "cx": ["type": "number", "description": "中心/顶点 x，默认 0"],
                                "cy": ["type": "number", "description": "中心/顶点 y，默认 0"],
                                "a": ["type": "number", "description": "半实轴/半长轴/圆半径，默认 2"],
                                "b": ["type": "number", "description": "半虚轴/半短轴，默认 1.5"],
                                "p": ["type": "number", "description": "抛物线 y^2=2px 参数 p（可选）"],
                                "orientation": ["type": "string", "enum": ["horizontal", "vertical", "right", "left", "up", "down"]],
                                "show_asymptotes": ["type": "boolean", "description": "双曲线是否画虚线渐近线（默认 true）"],
                                "show_foci": ["type": "boolean", "description": "是否标注焦点 F1/F2"],
                                "color": ["type": "string"],
                                "dashed": ["type": "boolean"],
                                "label": ["type": "string"]
                            ],
                            "required": ["kind"]
                        ]
                    ],
                    "key_points": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "x": ["type": "number"],
                                "y": ["type": "number"],
                                "label": ["type": "string"]
                            ],
                            "required": ["x", "y"]
                        ]
                    ],
                    "axis_color": ["type": "string"]
                ],
                required: ["bounds"]
            ),
            openAITool(
                name: "erase_ink",
                description: "使用原生橡皮擦真实擦除指定区域、路径经过的笔迹，或擦除上一组笔迹、仅清空本会话 AI 临时笔迹（target=ai_all，100% 保留用户手写）或清空本页（绝不要画白色线条假装擦除）。连续多轮画新图若版面不够，优先用 target=ai_all 清掉旧 AI 临时笔迹防重叠。",
                properties: [
                    "scope": ["type": "string", "enum": ["region", "last", "ai_all", "all"], "description": "region 擦除指定矩形或路径处笔迹；last 擦除最近一组笔迹；ai_all 仅清空本会话 AI 写入的临时笔迹并保留用户手写；all 清空本页"],
                    "target": ["type": "string", "enum": ["ai_all", "last", "region", "all"], "description": "设为 ai_all 时精准只删除本会话 AI 临时笔迹，100% 保留用户自己手写的内容"],
                    "bounds": rectSchema("待擦除区域（0~1000 归一化坐标，scope=region 时使用）"),
                    "points": ["type": "array", "items": pointSchema("橡皮划过轨迹（0~1000 坐标，可选）")],
                    "radius": ["type": "number", "description": "橡皮半径（pt，默认 26）"],
                    "include_items": ["type": "boolean", "description": "是否同时移除命中区域的胶带或文本框（ai_all 默认 false，其它默认 true）"]
                ],
                required: ["scope"]
            ),
            openAITool(
                name: "toolbox_action",
                description: "直接调用墨页工具箱原生工具：添加/切换/揭开/盖上/删除复习胶带、插入可编辑文本框、荧光笔高亮、套索删除/改色/移动/旋转/缩放（lasso_delete/lasso_recolor/lasso_move/lasso_rotate/lasso_scale）、开关直尺、激光笔指向、调整画笔颜色粗细。连续画新图空间不足时，优先用 lasso_move/lasso_scale/lasso_rotate 腾挪或缩小旧图避免画面重叠。",
                properties: [
                    "op": ["type": "string", "enum": ["add_tape", "toggle_tape", "reveal_all_tapes", "cover_all_tapes", "remove_tape", "add_text_box", "highlight", "lasso_delete", "lasso_recolor", "lasso_move", "lasso_rotate", "lasso_scale", "toggle_ruler", "laser_point", "set_brush"]],
                    "bounds": rectSchema("目标区域（0~1000 归一化坐标，用于胶带/文本框/高亮/套索；套索操作省略时自动回退最近 AI 图形区域）"),
                    "point": pointSchema("目标点或旋转/缩放中心 pivot（0~1000 坐标，用于文本框/胶带/激光笔/lasso_rotate/lasso_scale；旋转缩放省略时默认取选中笔迹中心）"),
                    "end_point": pointSchema("套索移动终点中心（0~1000 坐标，用于 lasso_move）"),
                    "angle_deg": ["type": "number", "description": "套索顺时针旋转角度（度，如 90、-45、180，用于 lasso_rotate）"],
                    "scale_factor": ["type": "number", "description": "套索等比缩放倍率（0.2~4.0，如 0.7 缩小腾空间、1.5 放大细节，用于 lasso_scale）"],
                    "points": ["type": "array", "items": pointSchema("荧光笔自由轨迹点（可选）")],
                    "text": ["type": "string", "description": "文本框内容（add_text_box）"],
                    "color": ["type": "string", "description": "十六进制颜色（如 #F2C230、#E0453A、#1E4FB8）"],
                    "font_size": ["type": "number", "description": "文本框字号（12~48）"],
                    "width": ["type": "number", "description": "笔宽或荧光笔宽度"],
                    "tool_kind": ["type": "string", "enum": ["pen", "fountain_pen", "monoline", "pencil", "highlighter", "dashed"]],
                    "dashed": ["type": "boolean"],
                    "visible": ["type": "boolean", "description": "直尺显隐状态（toggle_ruler）"],
                    "tape_style": ["type": "string", "enum": ["classicCream", "blueprintGrid", "stripedAmber", "slateMinimal", "sageDot"]],
                    "target_landmark_id": ["type": "string", "description": "可选：关联 page_landmarks 中的元素 ID（用于 highlight / add_tape / laser_point 零误差对齐目标公式或文字）"],
                    "target_text": ["type": "string", "description": "可选：目标页面公式或文字摘要"]
                ],
                required: ["op"]
            ),
            openAITool(
                name: "ui_action",
                description: "在笔记或互动 HTML 课件上直接执行点击、双击、调节滑块/输入框数值（set_value）、拖拽（drag）、滚动、滑动、翻页或新建空白页（turn_page，direction=next/prev/new 或指定 page）、缩放、切换笔刷工具、撤销/重做或清空批注。完全支持在同一轮复合指令中按先后顺序先调用 ui_action(turn_page) 再连续调用 draw_axes_plot / draw_shape / write_ink，客户端会在翻页完成后自动刷新新页坐标再执行后续落笔。",
                properties: [
                    "op": ["type": "string", "enum": ["tap", "double_tap", "set_value", "drag", "scroll", "swipe", "turn_page", "zoom", "switch_tool", "undo", "redo", "clear_annotations"]],
                    "point": pointSchema("操作起点或点击位置（0~1000 归一化视口坐标）"),
                    "end_point": pointSchema("滑动或拖拽终点（0~1000 归一化视口坐标，可选）"),
                    "direction": ["type": "string", "enum": ["up", "down", "left", "right", "next", "prev", "new", "in", "out", "reset"], "description": "翻页时支持 next（下一页）、prev（上一页）、new（新建一页空白页并跳转）"],
                    "amount": ["type": "number", "description": "滚动或滑动占视口比例（默认 0.45）"],
                    "target": ["type": "string", "description": "要点击或调值的按钮/滑块/标签文字（可选）"],
                    "value": ["type": "string", "description": "set_value 的绝对目标数值或选项值（如 70、120）"],
                    "delta": ["type": "number", "description": "set_value 的相对增减量（如 -10、+15）"],
                    "page": ["type": "integer", "description": "翻页目标页码（从 1 开始）"],
                    "create_if_needed": ["type": "boolean", "description": "当 direction=next 且当前已在最后一页时，是否自动新建空白页并跳转（如「翻到下一页在新页面画图」建议传 true）"],
                    "scale": ["type": "number", "description": "目标缩放倍率（可选）"],
                    "tool_kind": ["type": "string", "enum": ["pen", "pencil", "highlighter", "eraser", "lasso", "laser", "hand"]]
                ],
                required: ["op"]
            )
        ]

        if includeCoursewareTools {
            tools.append(
                openAITool(
                    name: "courseware_live_action",
                    description: "在 Harness 课件工坊中实时创建、单页修改或运行中纠偏交互 HTML 课件 / PPT。",
                    properties: [
                        "op": ["type": "string", "enum": ["create_slide", "edit_current_slide", "steer_running", "next_slide", "prev_slide", "preview_check"]],
                        "page": ["type": "integer", "description": "目标页码（从 1 开始）"],
                        "instruction": ["type": "string", "description": "给课件开发引擎的具体编写或修改需求"]
                    ],
                    required: ["op"]
                )
            )
        }
        return tools
    }

    /// Google Gemini Live API `functionDeclarations` JSON 声明。
    public static func geminiFunctionDeclarations(includeCoursewareTools: Bool) -> [[String: Any]] {
        openAIToolDeclarations(includeCoursewareTools: includeCoursewareTools).compactMap { entry in
            guard let name = entry["name"] as? String,
                  let description = entry["description"] as? String,
                  let params = entry["parameters"] as? [String: Any] else { return nil }
            return [
                "name": name,
                "description": description,
                "parameters": uppercaseGeminiSchemaTypes(params)
            ]
        }
    }

    private static func openAITool(
        name: String,
        description: String,
        properties: [String: Any],
        required: [String]
    ) -> [String: Any] {
        [
            "type": "function",
            "name": name,
            "description": description,
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }

    private static func pointSchema(_ desc: String) -> [String: Any] {
        [
            "type": "object",
            "description": desc,
            "properties": [
                "x": ["type": "number"],
                "y": ["type": "number"]
            ],
            "required": ["x", "y"]
        ]
    }

    private static func rectSchema(_ desc: String) -> [String: Any] {
        [
            "type": "object",
            "description": desc,
            "properties": [
                "x": ["type": "number"],
                "y": ["type": "number"],
                "w": ["type": "number"],
                "h": ["type": "number"]
            ],
            "required": ["x", "y", "w", "h"]
        ]
    }

    private static func uppercaseGeminiSchemaTypes(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                if k == "type", let str = v as? String {
                    out[k] = str.uppercased()
                } else {
                    out[k] = uppercaseGeminiSchemaTypes(v)
                }
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map(uppercaseGeminiSchemaTypes)
        }
        return value
    }

    /// 将工具名 + 参数字典解析为强类型 `RealtimeCanvasAction`。
    public static func parseAction(
        toolName: String,
        arguments: [String: Any],
        commandID: String = UUID().uuidString
    ) -> RealtimeCanvasAction? {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "write_ink", "write", "write_text", "write_math":
            let rawTextRaw = (
                arguments["text"] as? String
                ?? arguments["latex"] as? String
                ?? arguments["content"] as? String
                ?? arguments["formula"] as? String
                ?? arguments["expression"] as? String
                ?? ""
            )
            let rawText = MathInkParser.repairControlEscapedLatex(rawTextRaw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let text = RealtimeFallbackActionSynthesizer.sanitizeCanvasInkText(rawText)
            guard !text.isEmpty else { return nil }
            let anchor = RealtimeNormPoint.parse(arguments["anchor"] ?? arguments["at"] ?? arguments["origin"])
                ?? pointFromXY(arguments["x"], arguments["y"])
            let rawMode = (arguments["anchor_mode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let parsedMode: RealtimeAnchorMode? = rawMode.flatMap { key in
                if let exact = RealtimeAnchorMode(rawValue: key) { return exact }
                switch key {
                case "inside", "in_laser", "laser_in": return .laserInside
                default: return nil
                }
            }
            let mode = parsedMode ?? (anchor == nil ? .laserRight : .viewport)
            let fontSize = asDouble(arguments["font_size"] ?? arguments["fontSize"] ?? arguments["size"]) ?? 28.0
            let tool = RealtimeInkTool.parse(arguments["tool"] as? String ?? arguments["tool_kind"] as? String)
            let landmarkID = parseLandmarkID(from: arguments)
            let targetText = parseOverlayTargetText(from: arguments)
            let annotateExisting = parseAnnotateExistingFlag(from: arguments)
            let nearLandmarkID = parseNearLandmarkID(from: arguments)
            let verticalAlign = WriteInkVerticalAlign.parse(
                arguments["vertical_align"] as? String
                ?? arguments["verticalAlign"] as? String
                ?? arguments["align"] as? String
            )
            let targetBlankID = (
                arguments["target_blank_id"] as? String
                ?? arguments["targetBlankID"] as? String
                ?? arguments["blank_id"] as? String
                ?? arguments["blankId"] as? String
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
            var cmd = WriteInkCommand(
                id: commandID,
                text: text,
                anchor: anchor,
                anchorMode: mode,
                colorHex: arguments["color"] as? String,
                fontSizePt: fontSize,
                tool: tool,
                lineWidth: asDouble(arguments["width"] ?? arguments["line_width"]),
                targetLandmarkID: landmarkID,
                targetText: targetText,
                annotateExisting: annotateExisting,
                nearLandmarkID: nearLandmarkID,
                verticalAlign: verticalAlign,
                targetBlankID: targetBlankID
            )
            cmd.exactPlacement = (arguments["placement"] as? String) == "viewport" || (cmd.targetBlankID != nil)
            if let plotID = (arguments["target_plot_id"] as? String ?? arguments["plot_id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !plotID.isEmpty {
                cmd.targetPlotID = plotID
            }
            return .writeInk(cmd)

        case "sticky_note", "stickynote", "sticky", "add_sticky_note", "create_sticky_note", "append_sticky_note", "peel_sticky_note", "unpeel_sticky_note", "delete_sticky_note", "remove_sticky_note", "delete_all_sticky_notes", "clear_sticky_notes", "move_sticky_note", "resize_sticky_note", "list_sticky_notes", "note_pad", "post_it":
            return parseStickyNoteAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "ai_item_action", "ai_item", "list_ai_items", "move_ai_item", "replace_ai_item", "delete_ai_item", "update_ai_item", "fix_ai_item":
            return parseAIItemAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "lasso_action", "lasso", "lasso_select", "select_lasso", "lasso_duplicate", "lasso_copy", "lasso_copy_snapshot", "lasso_convert_math", "lasso_to_math", "lasso_ask_ai", "lasso_teach", "lasso_clear":
            return parseLassoAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "projection_action", "projection", "external_display", "start_projection", "stop_projection", "toggle_projection", "standby_wallpaper", "privacy_wallpaper", "presentation_mode":
            return parseProjectionAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "entity_action", "delete_page", "remove_page", "switch_layer", "edit_text_box", "move_text_box", "delete_text_box", "remove_all_tapes":
            return parseCanvasEntityAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "pipeline_control", "pipeline", "set_plan", "inspect_canvas", "pipeline_complete", "pipeline_abort":
            return parsePipelineControlAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "teaching_action", "start_lesson", "stop_lesson", "teach_problem":
            return parseTeachingAction(normalizedToolName: normalized, arguments: arguments, commandID: commandID)

        case "draw_shape", "shape":
            let rawKindStr = arguments["kind"] as? String ?? arguments["shape"] as? String
            // 若模型对双曲线/抛物线误调 draw_shape(kind="hyperbola"/"parabola")，自动升级为完整带坐标轴的 draw_axes_plot
            if let conicKind = PlotConicSpec.Kind.parse(rawKindStr),
               (conicKind == .hyperbola || conicKind == .hyperbolaVertical || conicKind == .parabola) {
                let explicitBounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"])
                let derivedBounds: RealtimeNormRect = {
                    if let explicitBounds { return explicitBounds }
                    if let center = RealtimeNormPoint.parse(arguments["center"] ?? arguments["at"]) {
                        let rw = (asDouble(arguments["rx"]) ?? asDouble(arguments["radius"])).map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 } ?? 0.16
                        let rh = (asDouble(arguments["ry"]) ?? asDouble(arguments["radius"])).map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 } ?? 0.13
                        return RealtimeNormRect(
                            x: max(0.04, center.x - rw),
                            y: max(0.06, center.y - rh),
                            width: min(0.90, rw * 2),
                            height: min(0.76, rh * 2)
                        )
                    }
                    return RealtimeNormRect(x: 0.48, y: 0.24, width: 0.42, height: 0.36)
                }()
                let conic = PlotConicSpec(
                    kind: conicKind,
                    cx: 0,
                    cy: 0,
                    a: asDouble(arguments["a"]) ?? 1.6,
                    b: asDouble(arguments["b"]) ?? 1.2,
                    orientation: arguments["orientation"] as? String,
                    p: asDouble(arguments["p"]),
                    showAsymptotes: (arguments["show_asymptotes"] as? Bool) ?? (conicKind == .hyperbola || conicKind == .hyperbolaVertical),
                    showFoci: (arguments["show_foci"] as? Bool) ?? false,
                    colorHex: arguments["color"] as? String,
                    dashed: (arguments["dashed"] as? Bool) ?? false,
                    label: arguments["label"] as? String
                )
                return .drawAxesPlot(DrawAxesPlotCommand(
                    id: commandID,
                    bounds: derivedBounds,
                    xMin: -5,
                    xMax: 5,
                    yMin: -4,
                    yMax: 4,
                    curves: [],
                    conics: [conic],
                    keyPoints: [],
                    axisColorHex: arguments["axis_color"] as? String,
                    lineWidth: asDouble(arguments["width"] ?? arguments["line_width"]) ?? 2.2,
                    anchorMode: (arguments["anchor_mode"] as? String).flatMap(parseAnchorMode),
                    hasExplicitBounds: explicitBounds != nil,
                    nearLandmarkID: parseNearLandmarkID(from: arguments)
                ))
            }
            let construction = PolygonCircleConstruction.parse(arguments["construction"] as? String)
                ?? PolygonCircleConstruction.parse(rawKindStr)
            guard let kind = construction == nil ? RealtimeShapeKind.parse(rawKindStr) : .circle else {
                return nil
            }
            let rawPoints = (
                arguments["points"] as? [Any]
                ?? arguments["vertices"] as? [Any]
                ?? arguments["corners"] as? [Any]
                ?? []
            ).compactMap(RealtimeNormPoint.parse)
            var pts = rawPoints
            if pts.isEmpty,
               let from = RealtimeNormPoint.parse(arguments["from"]),
               let to = RealtimeNormPoint.parse(arguments["to"]) {
                pts = [from, to]
            }
            let parsedRect = RealtimeNormRect.parse(arguments["rect"] ?? arguments["bounds"])
            if pts.isEmpty, let rect = parsedRect {
                pts = [
                    RealtimeNormPoint(x: rect.x, y: rect.y),
                    RealtimeNormPoint(x: rect.x + rect.width, y: rect.y + rect.height)
                ]
            }
            let inferredPoly = RealtimeShapeKind.inferredPolygonSpec(from: rawKindStr)
            let explicitSides = asDouble(
                arguments["sides"]
                ?? arguments["num_sides"]
                ?? arguments["n"]
                ?? arguments["vertex_count"]
                ?? arguments["edges"]
            ).map { Int($0.rounded()) }
            let sides = explicitSides ?? inferredPoly.sides
            var center = RealtimeNormPoint.parse(arguments["center"] ?? arguments["at"])
            let rawRadius = asDouble(arguments["radius"] ?? arguments["r"])
            var radius = rawRadius.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
            let rawRx = asDouble(arguments["rx"])
            let rawRy = asDouble(arguments["ry"])
            var rx = rawRx.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
            var ry = rawRy.map { abs($0) > 1.0001 ? $0 / 1000.0 : $0 }
            if rx == nil, let w = asDouble(arguments["box_width"] ?? arguments["w"] ?? arguments["size"]) {
                let normW = abs(w) > 1.0001 ? w / 1000.0 : w
                rx = normW * 0.5
            }
            if ry == nil, let h = asDouble(arguments["box_height"] ?? arguments["h"] ?? arguments["size"]) {
                let normH = abs(h) > 1.0001 ? h / 1000.0 : h
                ry = normH * 0.5
            }
            if center == nil, let rect = parsedRect {
                center = rect.center
                if radius == nil && rx == nil && ry == nil {
                    radius = min(rect.width, rect.height) * 0.5
                }
            }
            var rotationDeg = asDouble(arguments["rotation_deg"] ?? arguments["rotation"]) ?? 0
            if inferredPoly.isDiamond && abs(rotationDeg) < 1e-3 {
                rotationDeg = 45
            }
            let landmarkID = parseLandmarkID(from: arguments)
            let targetText = parseOverlayTargetText(from: arguments)
            let annotateExisting = parseAnnotateExistingFlag(from: arguments) || landmarkID != nil || targetText != nil
            let nearLandmarkID = parseNearLandmarkID(from: arguments)
            var cmd = DrawShapeCommand(
                id: commandID,
                kind: kind,
                points: pts,
                center: center,
                radius: radius,
                rx: rx,
                ry: ry,
                sides: sides,
                rotationDeg: rotationDeg,
                startDeg: asDouble(arguments["start_deg"] ?? arguments["start_degrees"]),
                endDeg: asDouble(arguments["end_deg"] ?? arguments["end_degrees"]),
                colorHex: arguments["color"] as? String,
                lineWidth: asDouble(arguments["width"] ?? arguments["line_width"]) ?? 2.6,
                dashed: (arguments["dashed"] as? Bool) ?? false,
                label: (arguments["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                targetLandmarkID: landmarkID,
                targetText: targetText,
                annotateExisting: annotateExisting,
                nearLandmarkID: nearLandmarkID
            )
            cmd.exactPlacement = (arguments["placement"] as? String) == "viewport"
            cmd.construction = construction
            cmd.targetFigureID = arguments["target_figure_id"] as? String
            return .drawShape(cmd)

        case "draw_polyline", "polyline", "draw_ink":
            let landmarkID = parseLandmarkID(from: arguments)
            let targetText = parseOverlayTargetText(from: arguments)
            var pts = (arguments["points"] as? [Any] ?? []).compactMap(RealtimeNormPoint.parse)
            if pts.count < 2, (landmarkID != nil || targetText != nil) {
                // 模型传了 target_landmark_id 而省略 points 时给出占位线段，后续由 PageLandmarkResolver 按真实 DOM 外框替换为精确轨迹
                pts = [RealtimeNormPoint(x: 0.45, y: 0.50), RealtimeNormPoint(x: 0.55, y: 0.50)]
            }
            guard pts.count >= 2 else { return nil }
            let rawTool = (arguments["tool_kind"] as? String ?? arguments["tool"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // 若模型误把橡皮当成 draw_polyline 的笔刷发送，自动转成真实 erase_ink 擦除，彻底杜绝“画白线冒充擦除”
            if rawTool == "eraser" || rawTool == "erase" {
                return .eraseInk(EraseInkCommand(
                    id: commandID,
                    scope: .region,
                    bounds: RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"]),
                    points: pts,
                    radius: asDouble(arguments["radius"] ?? arguments["width"]) ?? 28
                ))
            }
            let tool = RealtimeInkTool.parse(rawTool)
            let annotateExisting = parseAnnotateExistingFlag(from: arguments) || landmarkID != nil || targetText != nil
            var cmd = DrawPolylineCommand(
                id: commandID,
                points: pts,
                tool: tool,
                colorHex: arguments["color"] as? String,
                lineWidth: asDouble(arguments["width"] ?? arguments["line_width"]) ?? 2.6,
                arrowEnd: (arguments["arrow_end"] as? Bool) ?? false,
                targetLandmarkID: landmarkID,
                targetText: targetText,
                annotateExisting: annotateExisting,
                nearLandmarkID: parseNearLandmarkID(from: arguments)
            )
            cmd.exactPlacement = (arguments["placement"] as? String) == "viewport"
            return .drawPolyline(cmd)

        case "erase_ink", "erase", "eraser", "clear_ai_ink", "erase_ai_ink", "clear_layer", "clear_canvas", "clear_page":
            let rawScope = (arguments["scope"] as? String ?? arguments["mode"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawTarget = (arguments["target"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let bounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"] ?? arguments["area"])
            let pts = (arguments["points"] as? [Any] ?? []).compactMap(RealtimeNormPoint.parse)
            let aiAllAliases: Set<String> = ["ai_all", "ai", "ai_only", "ai_ink", "ai_strokes", "clear_ai", "clear_ai_ink", "erase_ai_ink"]
            let scope: EraseInkCommand.Scope
            let resolvedTarget: String?
            if normalized == "clear_ai_ink" || normalized == "erase_ai_ink" || aiAllAliases.contains(rawTarget) || aiAllAliases.contains(rawScope) {
                scope = .aiAll
                resolvedTarget = "ai_all"
            } else if normalized == "clear_layer" || normalized == "clear_canvas" || normalized == "clear_page" {
                scope = .all
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            } else if let explicit = EraseInkCommand.Scope(rawValue: rawScope) {
                scope = explicit
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            } else if let explicitTarget = EraseInkCommand.Scope(rawValue: rawTarget) {
                scope = explicitTarget
                resolvedTarget = rawTarget
            } else if rawScope == "clear" || rawScope == "clear_all" {
                scope = .all
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            } else if rawScope == "recent" || rawScope == "previous" || rawScope == "undo" {
                scope = .last
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            } else if bounds != nil || !pts.isEmpty {
                scope = .region
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            } else {
                scope = .last
                resolvedTarget = rawTarget.isEmpty ? nil : rawTarget
            }
            return .eraseInk(EraseInkCommand(
                id: commandID,
                scope: scope,
                target: resolvedTarget,
                bounds: bounds,
                points: pts,
                radius: asDouble(arguments["radius"] ?? arguments["width"]) ?? 26,
                includeItems: (arguments["include_items"] as? Bool) ?? (scope != .aiAll)
            ))

        case "toolbox_action", "toolbox", "add_tape", "toggle_tape", "reveal_all_tapes", "cover_all_tapes", "remove_tape", "add_text_box", "highlight", "lasso_delete", "lasso_recolor", "lasso_move", "lasso_rotate", "lasso_scale", "rotate_ink", "scale_ink", "toggle_ruler", "laser_point", "set_brush":
            let explicitOp = (
                arguments["op"] as? String
                ?? arguments["operation"] as? String
                ?? (normalized == "toolbox_action" || normalized == "toolbox" ? (arguments["action"] as? String) : normalized)
                ?? ""
            ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // 兼容模型经由 toolbox_action 发起便签 / 扩展套索 / 文本框管理指令
            if ["sticky_note", "add_sticky_note", "create_sticky_note", "append_sticky_note", "peel_sticky_note", "unpeel_sticky_note", "delete_sticky_note", "remove_sticky_note", "delete_all_sticky_notes", "move_sticky_note", "resize_sticky_note", "sticky"].contains(explicitOp) {
                return parseStickyNoteAction(normalizedToolName: explicitOp, arguments: arguments, commandID: commandID)
            }
            if ["lasso_select", "select_lasso", "lasso_duplicate", "lasso_copy", "lasso_copy_snapshot", "lasso_convert_math", "lasso_to_math", "lasso_ask_ai", "lasso_teach", "lasso_clear"].contains(explicitOp) {
                return parseLassoAction(normalizedToolName: explicitOp, arguments: arguments, commandID: commandID)
            }
            if ["edit_text_box", "move_text_box", "delete_text_box", "remove_all_tapes", "delete_page", "switch_layer"].contains(explicitOp) {
                return parseCanvasEntityAction(normalizedToolName: explicitOp, arguments: arguments, commandID: commandID)
            }
            let op: ToolboxActionCommand.Operation? = ToolboxActionCommand.Operation(rawValue: explicitOp) ?? {
                switch explicitOp {
                case "tape", "place_tape", "create_tape": return .addTape
                case "reveal_tapes", "show_tapes": return .revealAllTapes
                case "cover_tapes", "hide_tapes": return .coverAllTapes
                case "delete_tape": return .removeTape
                case "text_box", "textbox", "insert_text", "add_text": return .addTextBox
                case "highlighter", "mark", "highlight_region": return .highlight
                case "delete_region", "lasso_erase": return .lassoDelete
                case "recolor", "change_color": return .lassoRecolor
                case "move", "move_ink": return .lassoMove
                case "rotate", "rotate_ink", "lasso_turn", "turn_ink": return .lassoRotate
                case "scale", "resize", "scale_ink", "resize_ink", "lasso_resize": return .lassoScale
                case "ruler", "show_ruler", "hide_ruler": return .toggleRuler
                case "laser", "point", "laser_circle": return .laserPoint
                case "brush", "style", "pen_style": return .setBrush
                default: return nil
                }
            }()
            guard let op else { return nil }
            let bounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"])
            let point = RealtimeNormPoint.parse(arguments["point"] ?? arguments["pivot"] ?? arguments["center"] ?? arguments["at"] ?? arguments["origin"])
                ?? pointFromXY(arguments["x"], arguments["y"])
            let endPoint = RealtimeNormPoint.parse(arguments["end_point"] ?? arguments["endPoint"] ?? arguments["to"])
                ?? pointFromXY(arguments["end_x"] ?? arguments["to_x"], arguments["end_y"] ?? arguments["to_y"])
            let pts = (arguments["points"] as? [Any] ?? []).compactMap(RealtimeNormPoint.parse)
            var visible = arguments["visible"] as? Bool
            if visible == nil {
                if explicitOp == "show_ruler" { visible = true }
                else if explicitOp == "hide_ruler" { visible = false }
            }
            let text = arguments["text"] as? String ?? arguments["content"] as? String ?? arguments["label"] as? String
            let tool = (arguments["tool_kind"] as? String) ?? (arguments["brush"] as? String) ?? ((arguments["tool"] as? String).flatMap { ($0 == "toolbox_action" || $0 == "toolbox") ? nil : $0 })
            let landmarkID = parseLandmarkID(from: arguments)
            let targetText = parseOverlayTargetText(from: arguments)
            return .toolboxAction(ToolboxActionCommand(
                id: commandID,
                op: op,
                bounds: bounds,
                point: point,
                endPoint: endPoint,
                points: pts,
                text: text,
                colorHex: arguments["color"] as? String,
                fontSizePt: asDouble(arguments["font_size"] ?? arguments["fontSize"]),
                lineWidth: asDouble(arguments["width"] ?? arguments["line_width"]),
                tool: tool,
                dashed: arguments["dashed"] as? Bool,
                visible: visible,
                angleDeg: asDouble(arguments["angle_deg"] ?? arguments["angleDeg"] ?? arguments["angle"] ?? arguments["degrees"] ?? arguments["rotation_deg"] ?? arguments["rotation"]),
                scaleFactor: asDouble(arguments["scale_factor"] ?? arguments["scaleFactor"] ?? arguments["scale"] ?? arguments["factor"] ?? arguments["ratio"]),
                tapeStyle: arguments["tape_style"] as? String ?? arguments["style"] as? String,
                targetLandmarkID: landmarkID,
                targetText: targetText
            ))

        case "draw_axes_plot", "draw_plot", "plot", "draw_axes":
            let explicitBounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"])
            let bounds = explicitBounds
                ?? RealtimeNormRect(x: 0.48, y: 0.22, width: 0.44, height: 0.44)
            let xRange = (arguments["x_range"] as? [Any])?.compactMap(asDouble)
            let yRange = (arguments["y_range"] as? [Any])?.compactMap(asDouble)
            let xMin = xRange?.first ?? -5
            let xMax = (xRange?.count ?? 0) >= 2 ? xRange![1] : 5
            let yMin = yRange?.first ?? -5
            let yMax = (yRange?.count ?? 0) >= 2 ? yRange![1] : 5
            let curves: [PlotCurveSpec] = (arguments["curves"] as? [[String: Any]] ?? []).compactMap { item in
                guard let expr = (item["expr"] as? String ?? item["fn"] as? String ?? item["equation"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !expr.isEmpty else { return nil }
                return PlotCurveSpec(
                    expr: expr,
                    colorHex: item["color"] as? String,
                    dashed: (item["dashed"] as? Bool) ?? false,
                    label: item["label"] as? String
                )
            }
            var rawConicItems: [[String: Any]] = (arguments["conics"] as? [[String: Any]]) ?? []
            if let singleConic = arguments["conic"] as? [String: Any] {
                rawConicItems.append(singleConic)
            }
            let conics: [PlotConicSpec] = rawConicItems.compactMap { item in
                guard let kind = PlotConicSpec.Kind.parse(item["kind"] as? String ?? item["type"] as? String) else {
                    return nil
                }
                let rawOrientation = (item["orientation"] as? String ?? item["axis"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let resolvedKind: PlotConicSpec.Kind = (kind == .hyperbola && (rawOrientation == "vertical" || rawOrientation == "y"))
                    ? .hyperbolaVertical
                    : kind
                let radius = asDouble(item["r"] ?? item["radius"])
                let a = asDouble(item["a"]) ?? radius ?? 1.8
                let b = asDouble(item["b"]) ?? radius ?? (resolvedKind == .circle ? a : 1.3)
                return PlotConicSpec(
                    kind: resolvedKind,
                    cx: asDouble(item["cx"] ?? item["h"]) ?? 0,
                    cy: asDouble(item["cy"] ?? item["k"]) ?? 0,
                    a: a,
                    b: b,
                    orientation: rawOrientation,
                    p: asDouble(item["p"]),
                    showAsymptotes: item["show_asymptotes"] as? Bool ?? item["asymptotes"] as? Bool,
                    showFoci: (item["show_foci"] as? Bool ?? item["foci"] as? Bool) ?? false,
                    colorHex: item["color"] as? String,
                    dashed: (item["dashed"] as? Bool) ?? false,
                    label: item["label"] as? String
                )
            }
            let keyPoints: [PlotKeyPointSpec] = (arguments["key_points"] as? [[String: Any]] ?? []).compactMap { item in
                guard let x = asDouble(item["x"]), let y = asDouble(item["y"]) else { return nil }
                return PlotKeyPointSpec(x: x, y: y, label: item["label"] as? String)
            }
            let anchorMode = (arguments["anchor_mode"] as? String).flatMap(parseAnchorMode)
            var cmd = DrawAxesPlotCommand(
                id: commandID,
                bounds: bounds,
                xMin: xMin,
                xMax: xMax,
                yMin: yMin,
                yMax: yMax,
                curves: curves,
                conics: conics,
                keyPoints: keyPoints,
                axisColorHex: arguments["axis_color"] as? String,
                lineWidth: asDouble(arguments["width"]) ?? 2.2,
                anchorMode: anchorMode,
                hasExplicitBounds: explicitBounds != nil,
                nearLandmarkID: parseNearLandmarkID(from: arguments)
            )
            cmd.exactPlacement = (arguments["placement"] as? String) == "viewport"
            return .drawAxesPlot(cmd)

        case "courseware_live_action", "courseware_action", "harness_action":
            let rawOp = (
                arguments["op"] as? String
                ?? arguments["operation"] as? String
                ?? arguments["action"] as? String
                ?? ""
            ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let op: CoursewareLiveActionCommand.Operation? = CoursewareLiveActionCommand.Operation(rawValue: rawOp) ?? {
                switch rawOp {
                case "create", "new_slide", "add_slide": return .createSlide
                case "edit", "modify", "update_slide": return .editCurrentSlide
                case "steer", "redirect", "guide": return .steerRunning
                case "next": return .nextSlide
                case "prev", "previous": return .prevSlide
                case "preview", "check", "verify": return .previewCheck
                default: return nil
                }
            }()
            guard let op else { return nil }
            let page = asDouble(arguments["page"]).map { Int($0.rounded()) }
            let instruction = (
                arguments["instruction"] as? String
                ?? arguments["prompt"] as? String
                ?? arguments["text"] as? String
                ?? arguments["detail"] as? String
                ?? ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            return .coursewareLiveAction(CoursewareLiveActionCommand(
                id: commandID,
                op: op,
                page: page,
                instruction: instruction
            ))

        case "ui_action", "ui", "tap", "click", "double_tap", "set_value", "set_slider", "slider", "adjust", "scroll", "swipe", "drag", "turn_page", "navigate_page", "navigate", "goto_page", "go_to_page", "jump_page", "jump_to_page", "switch_page", "change_page", "turn_to_page", "next_page", "prev_page", "previous_page", "add_page", "new_page", "create_page", "insert_page", "add_blank_page", "next_slide", "prev_slide", "previous_slide", "switch_slide", "goto_slide", "go_to_slide", "zoom", "switch_tool", "undo", "redo", "clear_annotations":
            let explicitOp = (
                arguments["op"] as? String
                ?? arguments["operation"] as? String
                ?? (normalized == "ui_action" || normalized == "ui" ? (arguments["action"] as? String) : normalized)
                ?? ""
            ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let op: UIInteractionCommand.Operation? = UIInteractionCommand.Operation(rawValue: explicitOp) ?? {
                switch explicitOp {
                case "click", "press", "click_element": return .tap
                case "dblclick", "double_click": return .doubleTap
                case "set_slider", "slider", "adjust", "set", "change_value", "set_range": return .setValue
                case "pan", "fling": return .swipe
                case "page", "navigate_page", "navigate", "goto_page", "go_to_page", "jump_page", "jump_to_page", "switch_page", "change_page", "turn_to_page", "next_page", "prev_page", "previous_page", "add_page", "new_page", "create_page", "insert_page", "add_blank_page", "next_slide", "prev_slide", "previous_slide", "switch_slide", "goto_slide", "go_to_slide":
                    return .turnPage
                case "zoom_in", "zoom_out", "zoom_reset": return .zoom
                case "tool", "select_tool": return .switchTool
                case "clear", "clear_ink": return .clearAnnotations
                default: return nil
                }
            }()
            guard let op else { return nil }
            let point = RealtimeNormPoint.parse(arguments["point"] ?? arguments["at"] ?? arguments["start"] ?? arguments["from"])
                ?? pointFromXY(arguments["x"], arguments["y"])
            let endPoint = RealtimeNormPoint.parse(arguments["end_point"] ?? arguments["endPoint"] ?? arguments["to"] ?? arguments["end"])
                ?? pointFromXY(arguments["end_x"] ?? arguments["to_x"], arguments["end_y"] ?? arguments["to_y"])
            var direction = (
                arguments["direction"] as? String
                ?? arguments["dir"] as? String
                ?? (op == .turnPage ? (arguments["action"] as? String ?? arguments["mode"] as? String) : nil)
            )?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isExplicitAddPageOp = ["add_page", "new_page", "create_page", "insert_page", "add_blank_page"].contains(explicitOp)
                || ["add_page", "new_page", "create_page", "insert_page", "add_blank_page"].contains(normalized)
            if direction == nil || direction?.isEmpty == true {
                switch explicitOp {
                case "next_page", "next_slide": direction = "next"
                case "prev_page", "previous_page", "prev_slide", "previous_slide": direction = "prev"
                case "add_page", "new_page", "create_page", "insert_page", "add_blank_page": direction = "new"
                case "zoom_in": direction = "in"
                case "zoom_out": direction = "out"
                case "zoom_reset": direction = "reset"
                default: break
                }
            }
            // 兼容模型用 target="next"/"prev"/"new" 或 target="第3页" 传翻页目标
            let rawTargetStr = (arguments["target"] as? String ?? arguments["label"] as? String ?? arguments["selector"] as? String)
            if op == .turnPage, (direction == nil || direction?.isEmpty == true), let t = rawTargetStr?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if ["next", "next_page", "next_slide", "下一页", "下页"].contains(t) {
                    direction = "next"
                } else if ["prev", "previous", "prev_page", "previous_page", "prev_slide", "上一页", "上页"].contains(t) {
                    direction = "prev"
                } else if ["new", "new_page", "add_page", "blank", "新页面", "空白页", "新建页"].contains(t) {
                    direction = "new"
                }
            }
            let rawValue: String? = {
                if let str = arguments["value"] as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                if let num = asDouble(arguments["value"]) {
                    if abs(num.rounded() - num) < 1e-6 {
                        return String(Int(num.rounded()))
                    }
                    return String(num)
                }
                return nil
            }()
            let delta = asDouble(arguments["delta"] ?? arguments["step_delta"] ?? arguments["offset"])
            let amount = asDouble(arguments["amount"] ?? arguments["distance"] ?? (op == .setValue ? nil : arguments["delta"]))
            let target = rawTargetStr
            let page = asDouble(
                arguments["page"]
                ?? arguments["target_page"]
                ?? arguments["page_number"]
                ?? arguments["page_index"]
                ?? arguments["slide"]
                ?? arguments["slide_number"]
            ).map { Int($0.rounded()) }
            if op == .turnPage, page == nil, (direction == nil || direction?.isEmpty == true), let delta {
                if delta < 0 { direction = "prev" }
                else if delta > 0 { direction = "next" }
            }
            let scale = asDouble(arguments["scale"])
            let tool = (arguments["tool_kind"] as? String)
                ?? (arguments["brush"] as? String)
                ?? (arguments["mode"] as? String)
                ?? ((arguments["tool"] as? String).flatMap { ($0 == "ui_action" || $0 == "switch_tool") ? nil : $0 })
            let parseBoolArg: ([String]) -> Bool = { keys in
                for k in keys {
                    if let b = arguments[k] as? Bool { return b }
                    if let s = (arguments[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                        if ["true", "1", "yes"].contains(s) { return true }
                        if ["false", "0", "no"].contains(s) { return false }
                    }
                }
                return false
            }
            let createNewPage = isExplicitAddPageOp
                || parseBoolArg(["create_new_page", "createNewPage", "new_page", "add_blank_page"])
                || (op == .turnPage && (direction == "new" || direction == "add" || direction == "create" || direction == "blank"))
            let createIfAtEnd = parseBoolArg(["create_if_needed", "createIfNeeded", "create_if_at_end", "createIfAtEnd", "auto_create"])
            return .uiAction(UIInteractionCommand(
                id: commandID,
                op: op,
                point: point,
                endPoint: endPoint,
                direction: direction,
                amount: amount,
                target: target,
                page: page,
                scale: scale,
                tool: tool,
                value: rawValue,
                delta: delta,
                createNewPage: createNewPage,
                createIfAtEnd: createIfAtEnd
            ))

        default:
            return nil
        }
    }

    private static func parseAnchorMode(_ raw: String) -> RealtimeAnchorMode? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = RealtimeAnchorMode(rawValue: key) { return exact }
        switch key {
        case "inside", "in_laser", "laser_in": return .laserInside
        default: return nil
        }
    }

    private static func pointFromXY(_ rawX: Any?, _ rawY: Any?) -> RealtimeNormPoint? {
        guard let x = asDouble(rawX), let y = asDouble(rawY) else { return nil }
        return RealtimeNormPoint(x: x, y: y)
    }

    private static func parseLandmarkID(from arguments: [String: Any]) -> String? {
        let raw = (
            arguments["target_landmark_id"] as? String
            ?? arguments["targetLandmarkID"] as? String
            ?? arguments["landmark_id"] as? String
            ?? arguments["landmarkId"] as? String
            ?? arguments["target_id"] as? String
            ?? arguments["targetId"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private static func parseNearLandmarkID(from arguments: [String: Any]) -> String? {
        let raw = (
            arguments["near_landmark_id"] as? String
            ?? arguments["nearLandmarkID"] as? String
            ?? arguments["near_landmark"] as? String
            ?? arguments["related_landmark_id"] as? String
            ?? arguments["subject_landmark_id"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private static func parseStickyNoteAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawAction = (
            arguments["action"] as? String
            ?? arguments["op"] as? String
            ?? arguments["operation"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let inferredFromTool: StickyNoteActionCommand.Operation? = {
            switch normalizedToolName {
            case "add_sticky_note", "create_sticky_note": return .create
            case "append_sticky_note": return .append
            case "peel_sticky_note": return .peel
            case "unpeel_sticky_note": return .unpeel
            case "delete_sticky_note", "remove_sticky_note": return .delete
            case "delete_all_sticky_notes", "clear_sticky_notes": return .deleteAll
            case "move_sticky_note": return .move
            case "resize_sticky_note": return .resize
            case "list_sticky_notes": return .list
            default: return nil
            }
        }()

        let op: StickyNoteActionCommand.Operation? = {
            if let exact = StickyNoteActionCommand.Operation(rawValue: rawAction) {
                return exact
            }
            switch rawAction {
            case "add", "new", "open_note", "stick", "place", "write", "add_sticky_note", "create_sticky_note":
                return .create
            case "continue", "write_more", "append_text", "add_lines", "append_sticky_note":
                return .append
            case "fold", "lift", "open", "reveal", "hide", "collapse", "peel_sticky_note":
                return .peel
            case "unfold", "cover", "restore", "flatten", "show", "expand", "unpeel_sticky_note":
                return .unpeel
            case "delete", "remove", "discard", "dismiss", "destroy", "erase", "close", "delete_sticky_note", "remove_sticky_note":
                return .delete
            case "delete_all", "remove_all", "clear", "clear_all", "delete_all_sticky_notes", "clear_sticky_notes":
                return .deleteAll
            case "move", "reposition", "drag", "move_sticky_note":
                return .move
            case "resize", "scale", "resize_sticky_note":
                return .resize
            case "update_title", "rename", "set_title", "edit_title":
                return .updateTitle
            case "restyle", "change_style", "set_style", "change_color":
                return .restyle
            case "list", "get", "query", "list_sticky_notes":
                return .list
            default:
                return inferredFromTool
            }
        }()

        let resolvedOp: StickyNoteActionCommand.Operation
        if let op {
            resolvedOp = op
        } else if arguments["text"] != nil || arguments["lines"] != nil || arguments["title"] != nil {
            resolvedOp = (arguments["sticky_note_id"] != nil || arguments["stickyNoteID"] != nil) ? .append : .create
        } else {
            return nil
        }

        // 支持 text 字符串或 lines 字符串数组（自动拼接为多行过程并清洗 JSON 协议残留）
        let rawText: String? = {
            if let str = arguments["text"] as? String ?? arguments["content"] as? String ?? arguments["body"] as? String {
                let clean = RealtimeFallbackActionSynthesizer.sanitizeCanvasInkText(
                    MathInkParser.repairControlEscapedLatex(str)
                )
                if !clean.isEmpty { return clean }
            }
            if let arr = arguments["lines"] as? [Any] {
                let joined = arr.compactMap { item -> String? in
                    guard let s = item as? String else { return nil }
                    let repaired = MathInkParser.repairControlEscapedLatex(s)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return repaired.isEmpty ? nil : repaired
                }.joined(separator: "\n")
                let clean = RealtimeFallbackActionSynthesizer.sanitizeCanvasInkText(joined)
                if !clean.isEmpty { return clean }
            }
            return nil
        }()

        let bounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"])
        let anchor = RealtimeNormPoint.parse(arguments["anchor"] ?? arguments["point"] ?? arguments["at"] ?? arguments["origin"])
            ?? pointFromXY(arguments["x"], arguments["y"])
            ?? bounds.map { RealtimeNormPoint(x: $0.x, y: $0.y) }
        let width = asDouble(arguments["width"] ?? arguments["w"]) ?? bounds?.width
        let height = asDouble(arguments["height"] ?? arguments["h"]) ?? bounds?.height
        let style = RealtimeStickyNoteStyle.parse(
            arguments["style"] as? String
            ?? arguments["note_style"] as? String
            ?? arguments["paper_style"] as? String
        )
        let stickyNoteID = (
            arguments["sticky_note_id"] as? String
            ?? arguments["stickyNoteID"] as? String
            ?? arguments["note_id"] as? String
            ?? arguments["noteId"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (arguments["title"] as? String ?? arguments["header"] as? String ?? arguments["label"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cmd = StickyNoteActionCommand(
            id: commandID,
            op: resolvedOp,
            stickyNoteID: stickyNoteID,
            title: title,
            anchor: anchor,
            width: width,
            height: height,
            style: style,
            text: rawText,
            colorHex: arguments["color"] as? String,
            fontSizePt: asDouble(arguments["font_size"] ?? arguments["fontSize"]),
            nearLandmarkID: parseNearLandmarkID(from: arguments) ?? parseLandmarkID(from: arguments)
        )
        return .stickyNote(cmd)
    }

    private static func parseAIItemAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? arguments["operation"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inferred: AIItemActionCommand.Operation? = {
            switch normalizedToolName {
            case "list_ai_items": return .list
            case "move_ai_item": return .move
            case "replace_ai_item", "update_ai_item", "fix_ai_item": return .replace
            case "delete_ai_item": return .delete
            default: return nil
            }
        }()
        let op: AIItemActionCommand.Operation? = AIItemActionCommand.Operation(rawValue: rawOp) ?? {
            switch rawOp {
            case "list", "query", "get": return .list
            case "move", "shift", "reposition", "nudge", "offset": return .move
            case "replace", "update", "edit", "fix", "rewrite": return .replace
            case "delete", "remove", "erase": return .delete
            default: return inferred
            }
        }()
        guard let op else { return nil }
        let itemID = (
            arguments["item_id"] as? String
            ?? arguments["itemId"] as? String
            ?? arguments["id"] as? String
            ?? arguments["target_id"] as? String
            ?? arguments["target"] as? String
        )
        let itemIDs = (arguments["item_ids"] as? [Any] ?? arguments["ids"] as? [Any] ?? []).compactMap { $0 as? String }
        let targetAnchor = RealtimeNormPoint.parse(
            arguments["target_anchor"] ?? arguments["anchor"] ?? arguments["point"] ?? arguments["to"] ?? arguments["end_point"]
        ) ?? pointFromXY(arguments["x"] ?? arguments["target_x"], arguments["y"] ?? arguments["target_y"])
        let targetBounds = RealtimeNormRect.parse(arguments["target_bounds"] ?? arguments["bounds"] ?? arguments["rect"])
        let dx = asDouble(arguments["dx"] ?? arguments["dx_1000"] ?? arguments["delta_x"] ?? arguments["offset_x"])
        let dy = asDouble(arguments["dy"] ?? arguments["dy_1000"] ?? arguments["delta_y"] ?? arguments["offset_y"])
        let rawText = (arguments["text"] as? String ?? arguments["new_text"] as? String ?? arguments["latex"] as? String)
            .map { RealtimeFallbackActionSynthesizer.sanitizeCanvasInkText(MathInkParser.repairControlEscapedLatex($0)) }
        let verticalAlign = WriteInkVerticalAlign.parse(arguments["vertical_align"] as? String ?? arguments["align"] as? String)
        let targetBlankID = arguments["target_blank_id"] as? String ?? arguments["blank_id"] as? String
        return .aiItemAction(AIItemActionCommand(
            id: commandID,
            op: op,
            itemID: itemID,
            itemIDs: itemIDs,
            targetAnchor: targetAnchor,
            targetBounds: targetBounds,
            dx: dx,
            dy: dy,
            newText: rawText,
            colorHex: arguments["color"] as? String ?? arguments["new_color"] as? String,
            fontSizePt: asDouble(arguments["font_size"] ?? arguments["fontSize"]),
            verticalAlign: verticalAlign,
            targetBlankID: targetBlankID
        ))
    }

    private static func parseLassoAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? arguments["operation"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inferred: LassoActionCommand.Operation? = {
            switch normalizedToolName {
            case "lasso_select", "select_lasso": return .select
            case "lasso_duplicate": return .duplicate
            case "lasso_copy", "lasso_copy_snapshot": return .copySnapshot
            case "lasso_convert_math", "lasso_to_math": return .convertMath
            case "lasso_ask_ai": return .askAI
            case "lasso_teach": return .teach
            case "lasso_clear": return .clear
            default: return nil
            }
        }()
        let op: LassoActionCommand.Operation? = LassoActionCommand.Operation(rawValue: rawOp) ?? {
            switch rawOp {
            case "select", "lasso_select", "box_select", "rect_select", "pick", "highlight_select": return .select
            case "move", "lasso_move": return .move
            case "delete", "remove", "lasso_delete": return .delete
            case "recolor", "color", "lasso_recolor": return .recolor
            case "rotate", "lasso_rotate": return .rotate
            case "scale", "resize", "lasso_scale": return .scale
            case "duplicate", "clone", "lasso_duplicate": return .duplicate
            case "copy", "copy_snapshot", "snapshot", "screenshot", "lasso_copy": return .copySnapshot
            case "convert_math", "to_math", "typeset", "formula", "lasso_convert_math": return .convertMath
            case "ask_ai", "send_ai", "ai", "explain", "solve", "lasso_ask_ai": return .askAI
            case "teach", "start_lesson", "lesson", "lasso_teach": return .teach
            case "clear", "deselect", "cancel", "lasso_clear": return .clear
            default: return inferred ?? (normalizedToolName == "lasso" ? .select : nil)
            }
        }()
        guard let op else { return nil }
        let mode = arguments["mode"] as? String ?? arguments["lasso_mode"] as? String ?? arguments["selection_mode"] as? String
        let bounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"] ?? arguments["region"])
        let pts = (arguments["points"] as? [Any] ?? []).compactMap(RealtimeNormPoint.parse)
        let endPoint = RealtimeNormPoint.parse(arguments["end_point"] ?? arguments["endPoint"] ?? arguments["to"])
            ?? pointFromXY(arguments["end_x"], arguments["end_y"])
        let pivot = RealtimeNormPoint.parse(arguments["point"] ?? arguments["pivot"] ?? arguments["center"])
        let itemIDs = (arguments["item_ids"] as? [Any] ?? []).compactMap { $0 as? String }
        return .lassoAction(LassoActionCommand(
            id: commandID,
            op: op,
            mode: mode,
            bounds: bounds,
            points: pts,
            endPoint: endPoint,
            pivot: pivot,
            colorHex: arguments["color"] as? String,
            angleDeg: asDouble(arguments["angle_deg"] ?? arguments["angle"]),
            scaleFactor: asDouble(arguments["scale_factor"] ?? arguments["scale"]),
            targetLandmarkID: parseLandmarkID(from: arguments),
            targetText: parseOverlayTargetText(from: arguments),
            itemIDs: itemIDs,
            aiMode: arguments["ai_mode"] as? String ?? arguments["task_mode"] as? String,
            attachMode: arguments["attach_mode"] as? String
        ))
    }

    private static func parseProjectionAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? arguments["operation"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inferred: ProjectionActionCommand.Operation? = {
            switch normalizedToolName {
            case "start_projection": return .start
            case "stop_projection": return .stop
            case "standby_wallpaper", "privacy_wallpaper": return .standbyWallpaper
            case "presentation_mode": return .setPresentationMode
            default: return nil
            }
        }()
        let op: ProjectionActionCommand.Operation? = ProjectionActionCommand.Operation(rawValue: rawOp) ?? {
            switch rawOp {
            case "start", "on", "open", "begin", "enable", "mirror", "cast": return .start
            case "stop", "off", "close", "end", "disable": return .stop
            case "standby", "standby_wallpaper", "wallpaper", "privacy", "privacy_mode", "pause", "hide": return .standbyWallpaper
            case "set_alignment", "alignment", "aspect", "fit", "full_page", "fit_to_projector_aspect": return .setAlignment
            case "fit_guide", "align_guide": return .fitGuide
            case "toggle_guide", "toggle_guide_overlay", "guide", "show_guide", "hide_guide": return .toggleGuideOverlay
            case "presentation", "presentation_mode", "set_presentation_mode", "present": return .setPresentationMode
            case "status", "info", "query": return .status
            default: return inferred
            }
        }()
        guard let op else { return nil }
        var alignMode = arguments["alignment_mode"] as? String ?? arguments["mode"] as? String
        if alignMode == nil && (rawOp == "full_page" || rawOp == "fit_to_projector_aspect") {
            alignMode = rawOp
        }
        var enabled = arguments["enabled"] as? Bool ?? arguments["visible"] as? Bool ?? arguments["preview"] as? Bool
        if enabled == nil {
            if rawOp == "show_guide" { enabled = true }
            else if rawOp == "hide_guide" { enabled = false }
        }
        return .projectionAction(ProjectionActionCommand(
            id: commandID,
            op: op,
            alignmentMode: alignMode,
            enabled: enabled
        ))
    }

    private static func parseCanvasEntityAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? arguments["operation"] as? String
            ?? normalizedToolName
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let op: CanvasEntityActionCommand.Operation? = CanvasEntityActionCommand.Operation(rawValue: rawOp) ?? {
            switch rawOp {
            case "delete_page", "remove_page": return .deletePage
            case "switch_layer", "toggle_blackboard", "blackboard": return .switchLayer
            case "edit_text_box", "update_text_box": return .editTextBox
            case "move_text_box": return .moveTextBox
            case "delete_text_box", "remove_text_box": return .deleteTextBox
            case "remove_all_tapes", "clear_tapes", "delete_all_tapes": return .removeAllTapes
            default: return nil
            }
        }()
        guard let op else { return nil }
        let page = asDouble(arguments["page"] ?? arguments["page_number"]).map { Int($0.rounded()) }
        let layer = arguments["layer"] as? String ?? arguments["target"] as? String ?? (rawOp == "blackboard" ? "blackboard" : nil)
        let point = RealtimeNormPoint.parse(arguments["point"] ?? arguments["at"]) ?? pointFromXY(arguments["x"], arguments["y"])
        let endPoint = RealtimeNormPoint.parse(arguments["end_point"] ?? arguments["to"])
        let bounds = RealtimeNormRect.parse(arguments["bounds"] ?? arguments["rect"])
        return .entityAction(CanvasEntityActionCommand(
            id: commandID,
            op: op,
            page: page,
            layer: layer,
            itemID: arguments["item_id"] as? String ?? arguments["id"] as? String,
            point: point,
            endPoint: endPoint,
            bounds: bounds,
            text: arguments["text"] as? String ?? arguments["content"] as? String,
            colorHex: arguments["color"] as? String,
            fontSizePt: asDouble(arguments["font_size"] ?? arguments["fontSize"])
        ))
    }

    private static func parsePipelineControlAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? arguments["operation"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inferred: PipelineControlCommand.Operation? = {
            switch normalizedToolName {
            case "set_plan": return .setPlan
            case "inspect_canvas": return .inspectCanvas
            case "pipeline_complete": return .complete
            case "pipeline_abort": return .abort
            default: return nil
            }
        }()
        let op: PipelineControlCommand.Operation? = PipelineControlCommand.Operation(rawValue: rawOp) ?? {
            switch rawOp {
            case "plan", "set_plan": return .setPlan
            case "inspect", "inspect_canvas", "check", "verify": return .inspectCanvas
            case "done", "finish", "complete": return .complete
            case "abort", "stop", "cancel": return .abort
            default: return inferred
            }
        }()
        guard let op else { return nil }
        let steps = (arguments["steps"] as? [Any] ?? arguments["plan"] as? [Any] ?? []).compactMap { $0 as? String }
        let region = RealtimeNormRect.parse(arguments["region"] ?? arguments["bounds"] ?? arguments["rect"])
        let summary = arguments["summary"] as? String ?? arguments["reason"] as? String ?? arguments["message"] as? String
        return .pipelineControl(PipelineControlCommand(
            id: commandID,
            op: op,
            steps: steps,
            region: region,
            summary: summary
        ))
    }

    private static func parseTeachingAction(
        normalizedToolName: String,
        arguments: [String: Any],
        commandID: String
    ) -> RealtimeCanvasAction? {
        let rawOp = (
            arguments["op"] as? String
            ?? arguments["action"] as? String
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let op: TeachingActionCommand.Operation = {
            if rawOp == "stop_lesson" || rawOp == "stop" || normalizedToolName == "stop_lesson" {
                return .stopLesson
            }
            return .startLesson
        }()
        return .teachingAction(TeachingActionCommand(
            id: commandID,
            op: op,
            prompt: arguments["prompt"] as? String ?? arguments["instruction"] as? String ?? arguments["text"] as? String,
            region: RealtimeNormRect.parse(arguments["region"] ?? arguments["bounds"] ?? arguments["rect"]),
            attachMode: arguments["attach_mode"] as? String
        ))
    }

    private static func parseOverlayTargetText(from arguments: [String: Any]) -> String? {
        let raw = (
            arguments["target_text"] as? String
            ?? arguments["targetText"] as? String
            ?? arguments["overlay_target"] as? String
            ?? arguments["overlayTarget"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private static func parseAnnotateExistingFlag(from arguments: [String: Any]) -> Bool {
        for key in ["annotate_existing", "annotateExisting", "overlay", "on_existing", "is_annotation"] {
            if let b = arguments[key] as? Bool { return b }
            if let s = (arguments[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if s == "true" || s == "1" || s == "yes" { return true }
                if s == "false" || s == "0" || s == "no" { return false }
            }
        }
        return false
    }
}

// MARK: - 增量流式 NDJSON / 多对象解析器（每闭合一个 JSON 立即产出一个动作，首笔零等待）

public struct RealtimeParsedStreamItem: Equatable, Sendable {
    public var action: RealtimeCanvasAction?
    public var spokenText: String?

    public init(action: RealtimeCanvasAction? = nil, spokenText: String? = nil) {
        self.action = action
        self.spokenText = spokenText
    }
}

/// 增量括号深度追踪（brace-depth）流式 JSON 对象提取器：
/// 同时兼容单行 NDJSON、多行格式化 JSON、Markdown ```json 代码围栏、JSON 数组 `[{...}]`、
/// 外层包装对象（`actions`/`commands`/`tool_calls`）及前置说明文字夹杂；每闭合一个对象即刻产出，首笔零等待。
public struct RealtimeNDJSONActionParser: Sendable {
    private var byteBuffer: [UInt8] = []
    private var scanIndex = 0
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var objectStartOffset: Int?

    public init() {}

    public mutating func reset() {
        byteBuffer.removeAll(keepingCapacity: true)
        scanIndex = 0
        depth = 0
        inString = false
        escaped = false
        objectStartOffset = nil
    }

    /// 喂入一段新到达的流式文本，立刻返回所有已完整闭合的指令与语音播报片段。
    public mutating func feed(_ chunk: String) -> [RealtimeParsedStreamItem] {
        guard !chunk.isEmpty else { return [] }
        byteBuffer.append(contentsOf: chunk.utf8)
        var results: [RealtimeParsedStreamItem] = []

        while scanIndex < byteBuffer.count {
            let byte = byteBuffer[scanIndex]
            if depth > 0 {
                // 仅在已经进入 JSON 对象内部时追踪字符串引号与转义，绝不被外部说明文字中的孤立双引号破坏
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == 0x5C { // '\'
                        escaped = true
                    } else if byte == 0x22 { // '"'
                        inString = false
                    }
                } else {
                    if byte == 0x22 { // '"'
                        inString = true
                    } else if byte == 0x7B { // '{'
                        depth += 1
                    } else if byte == 0x7D { // '}'
                        depth -= 1
                        if depth == 0, let start = objectStartOffset {
                            let slice = Data(byteBuffer[start...scanIndex])
                            let decoded = Self.decodeItems(from: slice)
                            results.append(contentsOf: decoded)
                            objectStartOffset = nil
                            inString = false
                            escaped = false
                        }
                    }
                }
            } else {
                // depth == 0：忽略普通文字、Markdown 围栏、数组括号与逗号，遇到 `{` 立即开启对象采集
                if byte == 0x7B { // '{'
                    objectStartOffset = scanIndex
                    depth = 1
                    inString = false
                    escaped = false
                }
            }
            scanIndex += 1
        }

        // 及时释放已消费完毕的字节缓冲，避免长会话内存增长
        if depth == 0 {
            byteBuffer.removeAll(keepingCapacity: true)
            scanIndex = 0
            objectStartOffset = nil
        } else if let start = objectStartOffset, start > 4096 {
            byteBuffer.removeFirst(start)
            scanIndex -= start
            objectStartOffset = 0
        }

        return results
    }

    /// 流结束时调用：若末尾存在轻微截断的未闭合 JSON 对象，尝试自动补全闭合括号并尽力提取。
    public mutating func finish() -> [RealtimeParsedStreamItem] {
        defer { reset() }
        guard depth > 0, let start = objectStartOffset, start < byteBuffer.count else {
            return []
        }
        var tail = Data(byteBuffer[start...])
        if inString {
            tail.append(0x22) // '"'
        }
        for _ in 0..<depth {
            tail.append(0x7D) // '}'
        }
        return Self.decodeItems(from: tail)
    }

    private static func decodeItems(from data: Data) -> [RealtimeParsedStreamItem] {
        guard let root = parseJSONObjectLeniently(data) else {
            return []
        }
        return extractItems(from: root)
    }

    private static func extractItems(from obj: [String: Any]) -> [RealtimeParsedStreamItem] {
        var out: [RealtimeParsedStreamItem] = []

        let spoken = (obj["speak"] as? String ?? obj["speech"] as? String ?? obj["say"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 兼容包装数组：{"speak": "...", "actions": [...]} / {"commands": [...]} / {"tool_calls": [...]} / {"functionCalls": [...]} / {"sequence": [...]} 等
        let nestedKeys = ["actions", "commands", "tool_calls", "toolCalls", "functionCalls", "steps", "items", "sequence", "operations", "calls", "plan", "tasks"]
        var extractedNested = false
        for key in nestedKeys {
            if let rawList = obj[key] as? [Any], !rawList.isEmpty {
                var childItems: [RealtimeParsedStreamItem] = []
                for entry in rawList {
                    if let dict = entry as? [String: Any] {
                        childItems.append(contentsOf: extractItems(from: dict))
                    } else if let str = entry as? String,
                              let data = str.data(using: .utf8),
                              let dict = parseJSONObjectLeniently(data) {
                        childItems.append(contentsOf: extractItems(from: dict))
                    }
                }
                if !childItems.isEmpty {
                    extractedNested = true
                    out.append(contentsOf: childItems)
                    if let spoken, !spoken.isEmpty {
                        out.append(RealtimeParsedStreamItem(action: nil, spokenText: spoken))
                    }
                    break
                }
            }
        }
        if extractedNested {
            return out
        }

        // 2. 兼容 OpenAI function call 嵌套结构：{"function": {"name": "...", "arguments": "{...}"}}
        var toolName = (
            obj["tool"] as? String
            ?? obj["action"] as? String
            ?? obj["name"] as? String
            ?? obj["type"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        var rawArgs: Any? = obj["arguments"] ?? obj["args"] ?? obj["params"] ?? obj["parameters"] ?? obj["input"]

        if let fn = obj["function"] as? [String: Any] {
            if toolName == nil || toolName == "function" {
                toolName = (fn["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if rawArgs == nil {
                rawArgs = fn["arguments"] ?? fn["args"] ?? fn["parameters"]
            }
        }

        let resolvedArgs: [String: Any]
        if let dict = rawArgs as? [String: Any] {
            resolvedArgs = dict
        } else if let str = rawArgs as? String,
                  let strData = str.data(using: .utf8),
                  let parsed = parseJSONObjectLeniently(strData) {
            resolvedArgs = parsed
        } else {
            resolvedArgs = obj
        }

        let action = toolName.flatMap { RealtimeToolSchemaRegistry.parseAction(toolName: $0, arguments: resolvedArgs) }
        if action != nil || (spoken?.isEmpty == false) {
            out.append(RealtimeParsedStreamItem(
                action: action,
                spokenText: (spoken?.isEmpty == false) ? spoken : nil
            ))
        }
        return out
    }

    internal static func parseJSONObjectLeniently(_ data: Data) -> [String: Any]? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let sanitized = sanitizeMalformedJSONString(raw)
        guard let sanitizedData = sanitized.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: sanitizedData) as? [String: Any]
    }

    /// 修复模型偶发在 JSON 字符串内部输出裸换行符、未双写的 LaTeX 单反斜杠（如 `\begin` / `\frac` / `\underline` / `\ne` / `\kappa` / `\parallel` / `\Rightarrow`）或末尾多打逗号的问题。
    private static func sanitizeMalformedJSONString(_ raw: String) -> String {
        var escapedNewlines = ""
        escapedNewlines.reserveCapacity(raw.count + 24)
        var inStr = false
        var esc = false
        // 注意 `"u"` 不直接放行，必须校验后续 4 位全为合法十六进制数字（如 \u4e2d），否则按 LaTeX 单反斜杠补双写（如 \underline / \uparrow / \underbrace / \upsilon）
        let validSimpleJSONEscapeFollowers = Set<Character>(["\"", "\\", "/", "b", "f", "n", "r", "t"])
        let chars = Array(raw)
        let latexControlEscapePrefixes: [Character: [String]] = [
            "b": ["egin", "eta", "ecause", "oxed", "inom", "matrix", "smallmatrix", "oldsymbol", "ig", "ar", "ot", "ullet", "mod"],
            "f": ["rac", "orall", "lat"],
            "n": ["eq", "abla", "otin", "olimits", "exists", "ewline", "onumber", "otag"],
            "r": ["ightarrow", "ight", "ho", "cases", "angle", "ceil", "floor", "brace", "brack", "vert", "Vert"],
            "t": ["imes", "heta", "riangle", "herefore", "au", "ext", "frac", "binom", "anh", "ilde"]
        ]

        func isHexDigit(_ c: Character) -> Bool {
            ("0"..."9").contains(c) || ("a"..."f").contains(c) || ("A"..."F").contains(c)
        }

        func isValidUnicodeEscape(at hexStart: Int) -> Bool {
            guard hexStart + 3 < chars.count else { return false }
            return (0..<4).allSatisfy { isHexDigit(chars[hexStart + $0]) }
        }

        func looksLikeLatexControlEscape(lead: Character, nextIndex: Int) -> Bool {
            guard nextIndex < chars.count else { return false }
            let remaining = String(chars[nextIndex..<min(chars.count, nextIndex + 14)])
            if let tails = latexControlEscapePrefixes[lead] {
                let matched = tails.contains { tail in
                    guard remaining.hasPrefix(tail) else { return false }
                    let afterTailIdx = nextIndex + tail.count
                    if afterTailIdx < chars.count && chars[afterTailIdx].isLetter && (tail == "ig" || tail == "ext" || tail == "ight") {
                        return true
                    }
                    return afterTailIdx >= chars.count || !chars[afterTailIdx].isLetter
                }
                if matched { return true }
            }
            // 上下文受控短命令：\ne、\nu、\neg、\nmid、\tan、\to、\top（严防误伤真实 \n/\t 正文）
            let prevIndex = nextIndex - 3 // 指向 `\` 之前的字符
            let prevChar: Character? = prevIndex >= 0 ? chars[prevIndex] : nil
            if lead == "n" {
                if remaining.hasPrefix("e") {
                    let after = nextIndex + 1
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    let rhsLooksMath = after < chars.count && (chars[after] == " " || chars[after] == "\\" || chars[after].isNumber)
                    let prevLooksMath = prevChar == " " || prevChar == "{" || prevChar == "(" || prevChar == "$"
                    if wordEnd && rhsLooksMath && prevLooksMath { return true }
                }
                if remaining.hasPrefix("u") {
                    let after = nextIndex + 1
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    let prevOk = prevChar == "\"" || prevChar == " " || prevChar == "{" || prevChar == "(" || prevChar == "=" || prevChar == "+" || prevChar == "-" || prevChar == "$"
                    let afterTrim = (after..<min(chars.count, after + 4)).first { chars[$0] != " " }.map { chars[$0] }
                    let rhsOk = afterTrim == nil || afterTrim == "=" || afterTrim == "+" || afterTrim == "-" || afterTrim == ")" || afterTrim == "}" || afterTrim == "^" || afterTrim == "_" || afterTrim == "," || afterTrim == "\""
                    if wordEnd && prevOk && rhsOk { return true }
                }
                if remaining.hasPrefix("eg") {
                    let after = nextIndex + 2
                    let wordEnd = after >= chars.count || (!chars[after].isLetter && chars[after] != ".")
                    let prevOk = prevChar == "\"" || prevChar == " " || prevChar == "{" || prevChar == "(" || prevChar == "$"
                    if wordEnd && prevOk { return true }
                }
                if remaining.hasPrefix("mid") {
                    let after = nextIndex + 3
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    let prevOk = prevChar == " " || prevChar == "{" || prevChar == "("
                    if wordEnd && prevOk { return true }
                }
            } else if lead == "t" {
                if remaining.hasPrefix("an") {
                    let after = nextIndex + 2
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    if wordEnd {
                        var p = after
                        while p < chars.count && chars[p] == " " { p += 1 }
                        let followedByEnglishWord = (p + 1 < chars.count && chars[p].isLetter && chars[p + 1].isLetter)
                        if !followedByEnglishWord { return true }
                    }
                }
                if remaining.hasPrefix("o") {
                    let after = nextIndex + 1
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    if wordEnd {
                        let prevIsMultiLetterWord = prevIndex >= 1 && chars[prevIndex].isLetter && chars[prevIndex - 1].isLetter
                        var p = after
                        while p < chars.count && chars[p] == " " { p += 1 }
                        let followedByEnglishWord = (p + 1 < chars.count && chars[p].isLetter && chars[p + 1].isLetter)
                        if !prevIsMultiLetterWord && !followedByEnglishWord { return true }
                    }
                }
                if remaining.hasPrefix("op") {
                    let after = nextIndex + 2
                    let wordEnd = after >= chars.count || !chars[after].isLetter
                    if wordEnd && (prevChar == "^" || prevChar == "{") { return true }
                }
            }
            return false
        }

        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if inStr {
                if esc {
                    let isValidEscape: Bool
                    if ch == "u" {
                        isValidEscape = isValidUnicodeEscape(at: idx + 1)
                    } else if validSimpleJSONEscapeFollowers.contains(ch) {
                        isValidEscape = !looksLikeLatexControlEscape(lead: ch, nextIndex: idx + 1)
                    } else {
                        isValidEscape = false
                    }
                    if !isValidEscape {
                        // 例如 `\begin`、`\frac`、`\underline`、`\ne`、`\kappa`、`\parallel`、`\Rightarrow`、`\alpha`、`\sqrt`、`\left` 中的未双写单反斜杠自动补为合法 `\\`
                        escapedNewlines.append("\\")
                    }
                    escapedNewlines.append(ch)
                    esc = false
                } else if ch == "\\" {
                    escapedNewlines.append(ch)
                    esc = true
                } else if ch == "\"" {
                    escapedNewlines.append(ch)
                    inStr = false
                } else if ch == "\n" {
                    escapedNewlines.append("\\n")
                } else if ch == "\r" {
                    escapedNewlines.append("\\r")
                } else if ch == "\t" {
                    escapedNewlines.append("\\t")
                } else {
                    escapedNewlines.append(ch)
                }
            } else {
                if ch == "\"" {
                    inStr = true
                }
                escapedNewlines.append(ch)
            }
            idx += 1
        }
        // 移除对象/数组闭合前的非法尾逗号（例如 `, }` -> `}`）
        let pattern = #",\s*([\}\]])"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(escapedNewlines.startIndex..., in: escapedNewlines)
            return regex.stringByReplacingMatches(in: escapedNewlines, range: range, withTemplate: "$1")
        }
        return escapedNewlines
    }
}

// MARK: - 场景 A / 场景 B 零死角智能兜底推导器（模型忘包工具时自动补发动作或清晰播报）

public enum RealtimeFallbackActionSynthesizer {
    public struct Result: Equatable, Sendable {
        /// 按时间先后顺序排列的一组可执行动作（单步指令含 1 条，多步复合指令含 2~N 条）。
        public var actions: [RealtimeCanvasAction]
        public var spokenText: String?

        /// 向后兼容单动作访问（等价于 `actions.first`）。
        public var action: RealtimeCanvasAction? {
            get { actions.first }
            set { actions = newValue.map { [$0] } ?? [] }
        }

        public init(action: RealtimeCanvasAction? = nil, spokenText: String? = nil) {
            self.actions = action.map { [$0] } ?? []
            self.spokenText = spokenText
        }

        public init(actions: [RealtimeCanvasAction], spokenText: String? = nil) {
            self.actions = actions
            self.spokenText = spokenText
        }
    }

    /// 当模型本轮回复未产出任何显式工具调用时，根据用户口述与模型纯文本回复智能兜底（支持单步与多步连续复合指令）：
    /// - 场景 A（`includeCoursewareTools == true`）：命中翻页/预览/新建/修改等明确课件口令时自动补发 `courseware_live_action`；
    /// - 场景 B（纸张/HTML）：先剥离任意 JSON 协议包装（严禁把 `"speak":"..."` 或 `{...}` 写到画布），
    ///   若命中多步连续复合指令（如「跳转到下一页然后在新页面画抛物线」「新建一页再写公式」「翻到第 3 页再清空笔迹」），按先后顺序拆分并产出多条有序动作；
    ///   否则按单步优先级依次推导擦除/工具箱/地标标注/坐标轴补全/UI操控/书写或图形动作。
    public static func synthesize(
        utterance: String,
        assistantText: String,
        includeCoursewareTools: Bool,
        isHarnessBusy: Bool = false,
        currentPage: Int? = nil,
        alreadySpoken: Bool = false,
        pageLandmarks: [RealtimePageLandmark] = []
    ) -> Result {
        let cleanUtterance = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReply = extractHumanText(from: assistantText)

        if includeCoursewareTools {
            if let coursewareAction = inferCoursewareAction(
                utterance: cleanUtterance,
                assistantReply: cleanReply,
                isHarnessBusy: isHarnessBusy,
                currentPage: currentPage
            ) {
                let brief = cleanReply.isEmpty ? "已按指令更新课件。" : String(cleanReply.prefix(64))
                return Result(action: .coursewareLiveAction(coursewareAction), spokenText: brief)
            }
            if !cleanReply.isEmpty {
                return Result(action: nil, spokenText: String(cleanReply.prefix(120)))
            }
            return Result()
        }

        // 0) 复合连续多步指令优先按先后顺序拆解（避免后半句的画图/擦除短路覆盖掉前半句的翻页/新建页！）
        let compoundActions = synthesizeCompoundActions(
            utterance: cleanUtterance,
            assistantReply: cleanReply,
            alreadySpoken: alreadySpoken,
            pageLandmarks: pageLandmarks
        )
        if compoundActions.count >= 2 {
            let spoken = cleanReply.isEmpty ? nil : String(cleanReply.prefix(60))
            return Result(actions: compoundActions, spokenText: spoken)
        }

        // 只有明确要求给每张已有图补解析式时才由宿主读取原参数，不能把口头答复整段写到第一张图下。
        if PlotCaptionIntent(cleanUtterance).canFillFromPlots {
            var command = WriteInkCommand(text: "")
            command.targetPlotID = "all"
            return Result(action: .writeInk(command), spokenText: cleanReply.isEmpty ? nil : String(cleanReply.prefix(80)))
        }
        // 场景 B：纸张 / PDF / 无限白板 / HTML 互动课件
        // 1) 优先识别明确的擦除 / 工具箱口令（擦掉、胶带、文本框、直尺）
        if let eraseOrToolbox = inferEraseOrToolboxAction(utterance: cleanUtterance) {
            return Result(action: eraseOrToolbox, spokenText: nil)
        }
        if ["画", "补上", "作出", "加上"].contains(where: cleanUtterance.contains),
           let construction = PolygonCircleConstruction.requested(in: cleanUtterance).first {
            var shape = DrawShapeCommand(kind: .circle)
            shape.construction = construction
            return Result(action: .drawShape(shape))
        }
        // 1.2) 若用户明确要求圈出/框出/划出/高亮页面已有公式或文字，但模型只回了口头「圈好了」漏发工具，结合 pageLandmarks 自动精准补发
        if !pageLandmarks.isEmpty,
           let landmarkAnnotation = PageLandmarkResolver.inferFallbackAnnotationAction(
               utterance: cleanUtterance,
               landmarks: pageLandmarks
           ) {
            let spoken = cleanReply.isEmpty ? "已标出。" : String(cleanReply.prefix(40))
            return Result(action: landmarkAnnotation, spokenText: spoken)
        }
        // 1.5) 识别追问补画坐标轴口令（例如模型仅口头回“坐标轴补上了”却忘了发工具指令时自动补发空坐标系，由布局协调器精准吸附到上一图形中心）
        if let axesSupplement = inferAxesSupplementFallbackAction(utterance: cleanUtterance) {
            let spoken = cleanReply.isEmpty ? "坐标轴补上了。" : String(cleanReply.prefix(40))
            return Result(action: axesSupplement, spokenText: spoken)
        }
        // 2) 其次识别点击/调滑块/滑动/翻页/新建页/缩放/撤销/切换工具口令（即使用极速或纯文本模型也能直接办事）
        if let uiAction = inferUIInteractionAction(utterance: cleanUtterance) {
            return Result(action: .uiAction(uiAction), spokenText: nil)
        }
        // 2.5) 明确基础几何/函数绘图口令兜底（如「画一个抛物线」「画一个圆」「画一个椭圆」）
        if let directDraw = inferBasicDrawingFallbackAction(utterance: cleanUtterance) {
            let spoken = cleanReply.isEmpty ? nil : String(cleanReply.prefix(60))
            return Result(action: directDraw, spokenText: spoken)
        }

        if let writableText = extractWritableInkText(
            utterance: cleanUtterance,
            assistantReply: cleanReply,
            alreadySpoken: alreadySpoken
        ) {
            let cmd = WriteInkCommand(
                text: writableText,
                anchorMode: .laserRight,
                fontSizePt: 28
            )
            let spoken = cleanReply.isEmpty
                ? "已帮你写好。"
                : String(cleanReply.prefix(60))
            return Result(action: .writeInk(cmd), spokenText: spoken)
        }

        if !cleanReply.isEmpty {
            return Result(action: nil, spokenText: String(cleanReply.prefix(120)))
        }
        return Result()
    }

    /// 将复合连续中文/英文口令按时间顺序拆分为有序子句（保留坐标括号内的逗号不误拆）。
    public static func splitCompoundClauses(_ utterance: String) -> [String] {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 先按括号外的显式顺序连接词与分句标点切分
        let connectors: [String] = [
            "然后再去", "然后再在", "然后再到", "然后再把", "然后再",
            "然后去", "然后在", "然后到", "然后把", "然后",
            "接着去", "接着在", "接着到", "接着把", "接着",
            "紧接着",
            "之后再去", "之后在", "之后去", "之后",
            "以后再去", "以后在", "以后去", "以后",
            "后在新页面", "后在新页", "后在那一页", "后在那页", "后到新页面", "后到新页", "后去新页面", "后去新页", "后去画", "后去写", "后再",
            "并且去", "并且在", "并且",
            "再去", "再在", "再到", "再把", "再",
            "并在", "并去", "并",
            "顺便",
            " and then ", " then ",
            "；", ";", "。", "，", ","
        ]

        var clauses: [String] = []
        var current = ""
        var parenDepth = 0
        var idx = trimmed.startIndex

        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if ch == "(" || ch == "（" || ch == "[" || ch == "{" {
                parenDepth += 1
                current.append(ch)
                idx = trimmed.index(after: idx)
                continue
            }
            if ch == ")" || ch == "）" || ch == "]" || ch == "}" {
                parenDepth = max(0, parenDepth - 1)
                current.append(ch)
                idx = trimmed.index(after: idx)
                continue
            }

            if parenDepth == 0 {
                let tail = trimmed[idx...]
                if let matched = connectors.first(where: { conn in
                    guard tail.lowercased().hasPrefix(conn) else { return false }
                    // 避免把单字「再」「并」从常见词汇中间误切（如「再见」「再次」「并且」「合并」「并行」）
                    if conn == "再" {
                        let afterIdx = trimmed.index(idx, offsetBy: conn.count, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
                        let nextChar = afterIdx < trimmed.endIndex ? trimmed[afterIdx] : nil
                        if let nextChar, "见次生试说".contains(nextChar) { return false }
                        // 只有前文已有实质动作时「再」才作为顺序分隔符
                        if current.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 { return false }
                    }
                    if conn == "并" {
                        let afterIdx = trimmed.index(idx, offsetBy: conn.count, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
                        let nextChar = afterIdx < trimmed.endIndex ? trimmed[afterIdx] : nil
                        if let nextChar, "行且列排非".contains(nextChar) { return false }
                        if current.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 { return false }
                    }
                    return true
                }) {
                    let piece = current.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,；;。")))
                    if !piece.isEmpty {
                        clauses.append(piece)
                    }
                    current.removeAll(keepingCapacity: true)
                    // 保留「在新页面 / 在新页 / 去画 / 去写 / 把」等后半句语境前缀，避免丢失目标动词
                    if matched.hasPrefix("后在新页面") {
                        current = "在新页面"
                    } else if matched.hasPrefix("后在新页") {
                        current = "在新页"
                    } else if matched.hasPrefix("后去画") {
                        current = "画"
                    } else if matched.hasPrefix("后去写") {
                        current = "写"
                    } else if matched.hasSuffix("把") {
                        current = "把"
                    }
                    idx = trimmed.index(idx, offsetBy: matched.count)
                    continue
                }
            }

            current.append(ch)
            idx = trimmed.index(after: idx)
        }

        let finalPiece = current.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,；;。")))
        if !finalPiece.isEmpty {
            clauses.append(finalPiece)
        }
        return clauses
    }

    /// 识别复合连续指令中「明确位于前半句的前置翻页 / 跳页 / 新建页动作」（且后半句包含实质性后续动作）：
    /// - 用于双重防护：① 若模型漏发前置翻页而直接只发了后半句的画图/写字工具，自动补做前置翻页并稳定后再落笔；
    ///   ② 在 `t=0` 告知视觉排版导演线程跳过基于旧页面的无谓排版请求。
    /// - 严格排除「像上一页那样画」「参考下一页」「把图移到下一页」等指代/搬移句，以及纯单步翻页或翻页在后半句的场景。
    public static func inferLeadingNavigationAction(from utterance: String) -> UIInteractionCommand? {
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowerWhole = trimmed.lowercased()

        // 排除纯粹提及旧页/移到其他页、否定翻页或明示留在当前页的非先跳页语义
        let nonNavContextPhrases = [
            "像上一页", "像下一页", "和上一页", "跟上一页", "参考上一页", "参考下一页", "参考第",
            "对照上一页", "对照下一页", "对比上一页", "对比下一页",
            "把这", "把图移", "把刚才", "移到下一页", "移动到下一页", "移到第", "搬到下一页", "复制到下一页"
        ]
        if containsAny(lowerWhole, nonNavContextPhrases) {
            return nil
        }

        let clauses = splitCompoundClauses(trimmed)
        guard clauses.count >= 2 else { return nil }
        let firstClause = clauses[0]
        let lowerFirst = firstClause.lowercased()
        let trailingText = clauses.dropFirst().joined(separator: "，")
        let lowerTrail = trailingText.lowercased()

        // 后半句若显式要求在当前页/原地落笔，说明前半句仅是背景提及或否定，绝不可补做前置翻页
        let explicitStayCurrentPageMarkers = [
            "就在这里", "直接在这里", "就在这页", "就在这一页",
            "在当前页", "当前页画", "当前页写", "在本页", "本页画", "本页写",
            "原地", "就地", "right here", "on this page", "on the current page"
        ]
        if containsAny(lowerTrail, explicitStayCurrentPageMarkers) {
            return nil
        }
        if lowerFirst.contains("看看") && containsAny(lowerTrail, ["在这里", "这页", "这一页"]) {
            return nil
        }

        // 后半句必须包含实质性画布操作意图（画/写/标/擦/清/贴便签/胶带/文本框/高亮/函数/图形/公式）
        let followUpMarkers = [
            "画", "绘", "写", "标", "算", "推导", "解题", "公式", "算式",
            "抛物线", "双曲线", "椭圆", "坐标系", "坐标轴", "函数", "三角形", "圆", "矩形", "正方形", "多边形",
            "便签", "胶带", "文本框", "高亮", "荧光笔", "擦", "清空", "清除", "圈", "框", "下划线",
            "draw", "plot", "write", "sketch", "clear", "erase", "note", "parabola", "ellipse", "circle", "triangle"
        ]
        guard containsAny(lowerTrail, followUpMarkers) else { return nil }

        guard var nav = inferPageNavigationCommand(from: firstClause, isCompoundClause: true) else {
            return nil
        }
        // 当用户说「跳转到下一页然后在新页面画图」且没有显式页码时，末页允许自动新建一页，彻底避免原地画回当前页
        if nav.op == .turnPage && nav.page == nil && !nav.createNewPage && nav.direction == "next" {
            nav.createIfAtEnd = true
        }
        return nav
    }

    private static func synthesizeCompoundActions(
        utterance: String,
        assistantReply: String,
        alreadySpoken: Bool,
        pageLandmarks: [RealtimePageLandmark]
    ) -> [RealtimeCanvasAction] {
        let clauses = splitCompoundClauses(utterance)
        guard clauses.count >= 2 else { return [] }

        var actions: [RealtimeCanvasAction] = []
        var navigatedBefore = false
        for (idx, clause) in clauses.enumerated() {
            let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let hasSubsequentClauses = idx < clauses.count - 1

            // 1) 优先识别翻页 / 新建页子句（不让画图/擦除吞掉前置翻页）
            if var nav = inferPageNavigationCommand(from: trimmed, isCompoundClause: true) {
                if nav.op == .turnPage && nav.page == nil && !nav.createNewPage && nav.direction == "next" && hasSubsequentClauses {
                    nav.createIfAtEnd = true
                }
                actions.append(.uiAction(nav))
                navigatedBefore = true
                continue
            }
            // 2) 擦除 / 便签 / 工具箱子句
            if let eraseOrTool = inferEraseOrToolboxAction(utterance: trimmed) {
                actions.append(eraseOrTool)
                continue
            }
            // 3) 若未翻页且命中当前页已有元素圈画/高亮
            if !navigatedBefore, !pageLandmarks.isEmpty,
               let landmark = PageLandmarkResolver.inferFallbackAnnotationAction(utterance: trimmed, landmarks: pageLandmarks) {
                actions.append(landmark)
                continue
            }
            // 4) 其他 UI 操作（滑动/缩放/撤销/调滑块/点击/切工具）
            if let ui = inferUIInteractionAction(utterance: trimmed, isCompoundClause: true) {
                actions.append(.uiAction(ui))
                continue
            }
            // 5) 基础函数/圆锥曲线/几何图形绘制子句（如「在新页面画一个抛物线」「再画一个圆」）
            if let draw = inferBasicDrawingFallbackAction(utterance: trimmed) {
                actions.append(draw)
                continue
            }
            // 6) 书写文字/公式子句（如「再写顶点坐标 (0, 0)」「写 y = x^2」）
            if let writable = extractWritableInkText(
                utterance: trimmed,
                assistantReply: idx == clauses.count - 1 ? assistantReply : "",
                alreadySpoken: alreadySpoken
            ) {
                actions.append(.writeInk(WriteInkCommand(text: writable, anchorMode: navigatedBefore ? .viewport : .laserRight, fontSizePt: 28)))
                continue
            }
        }
        return actions
    }

    private static func inferPageNavigationCommand(from clause: String, isCompoundClause: Bool) -> UIInteractionCommand? {
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let maxLen = isCompoundClause ? 32 : 20

        // 严格否定守卫：明确说「别翻页 / 不要新建空白页 / 不用跳到第3页 / 留在当前页」时绝不误判为翻页
        let negationMarkers = [
            "别", "不要", "不用", "不必", "先别", "千万别", "无需", "不需要", "没必要",
            "不翻", "不跳", "不换", "不切", "不新建", "不新增", "不加页", "不插入",
            "留在当前", "留在这", "停留在",
            "don't", "do not", "dont", "without", "no need to", "stay on"
        ]
        if containsAny(lower, negationMarkers) {
            return nil
        }

        // 跨页内容指代 / 定语修饰守卫：如「看看下一页提到的那个公式」「上一页那个思路」「参考上一页」均不是翻页指令
        let crossPageReferenceMarkers = [
            "提到的", "讲的", "讲到", "说的", "写的", "画的", "里的", "里面的", "中的", "上面的", "上的",
            "那道", "那个", "那张", "那条", "那段", "那种",
            "的公式", "的思路", "的题", "的图", "的定义", "的定理", "的结论", "的例子", "的方法", "的内容", "的步骤", "的解法",
            "像上一页", "像下一页", "和上一页", "跟上一页", "参考上一页", "参考下一页", "参考第",
            "对照上一页", "对照下一页", "对比上一页", "对比下一页",
            "移到", "移动到", "搬到", "复制到", "粘贴到"
        ]
        if containsAny(lower, crossPageReferenceMarkers) {
            return nil
        }

        // 原地落笔或混含画布编辑动词的单子句绝不是纯翻页命令（防止「别翻页直接在这里画抛物线」「看看下一页提到的公式在这里画出来」误触）
        let stayOrCanvasEditMarkers = [
            "就在这里", "直接在这里", "在这里", "在当前页", "当前页", "在本页", "原地", "就地",
            "right here", "on this page", "on the current page",
            "画", "绘", "写", "标出", "标注", "圈出", "框出", "高亮", "擦", "清空", "清除",
            "便签", "胶带", "文本框", "抛物线", "双曲线", "椭圆", "三角形", "正方形", "矩形", "公式", "算式",
            "draw", "plot", "write", "sketch", "erase", "clear"
        ]
        if containsAny(lower, stayOrCanvasEditMarkers) {
            return nil
        }

        // 1) 新建空白页
        if containsAny(lower, [
            "新建一页", "新建空白页", "新建一个空白页", "新建一个页面", "新建页面", "新建页",
            "新增一页", "新增空白页", "加一页", "加个空白页", "加一个空白页", "加一张空白页",
            "增加一页", "插入一页", "插入空白页", "开一页", "开个新页", "建一个新页", "建个新页",
            "add page", "add a page", "new page", "create page", "insert page", "blank page"
        ]) && trimmed.count <= maxLen {
            return UIInteractionCommand(op: .turnPage, direction: "new", createNewPage: true)
        }

        // 2) 指定页码（支持阿拉伯数字及常见中文数字「第1~99页 / 第三页」）
        if containsAny(lower, ["翻到", "跳到", "跳转到", "跳转至", "翻至", "切到", "切换到", "去第", "进入第", "打开第", "转到", "go to", "jump to", "page "]) {
            if let pageRegex = try? NSRegularExpression(pattern: #"(?:第|page\s*|slide\s*)\s*(\d{1,3})\s*页?"#, options: [.caseInsensitive]) {
                let range = NSRange(trimmed.startIndex..., in: trimmed)
                if let m = pageRegex.firstMatch(in: trimmed, range: range),
                   let r = Range(m.range(at: 1), in: trimmed),
                   let pageNum = Int(trimmed[r]), pageNum >= 1 {
                    return UIInteractionCommand(op: .turnPage, page: pageNum)
                }
            }
            if let cnPage = parseChinesePageNumber(in: trimmed) {
                return UIInteractionCommand(op: .turnPage, page: cnPage)
            }
        }

        // 3) 下一页 / 上一页
        if containsAny(lower, ["下一页", "下页", "下一张", "往后翻", "向后翻", "翻页", "跳转页面", "跳到新页", "跳到新页面", "跳转到新页", "跳转到新页面", "去新页面", "去新页", "next page", "next slide"]) && trimmed.count <= maxLen {
            let wantsNew = containsAny(lower, ["新页面", "新页"])
            return UIInteractionCommand(op: .turnPage, direction: "next", createIfAtEnd: wantsNew)
        }
        if containsAny(lower, ["上一页", "上页", "上一张", "往前翻", "向前翻", "前一页", "prev page", "previous page", "prev slide", "previous slide"]) && trimmed.count <= maxLen {
            return UIInteractionCommand(op: .turnPage, direction: "prev")
        }
        return nil
    }

    private static func parseChinesePageNumber(in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"第([一二两三四五六七八九十]{1,3})页"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else { return nil }
        let token = String(text[r])
        let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if token == "十" { return 10 }
        let chars = Array(token)
        if chars.count == 1, let v = digits[chars[0]] { return v }
        if chars.count == 2 {
            if chars[0] == "十", let ones = digits[chars[1]] { return 10 + ones }
            if chars[1] == "十", let tens = digits[chars[0]] { return tens * 10 }
        }
        if chars.count == 3, chars[1] == "十", let tens = digits[chars[0]], let ones = digits[chars[2]] {
            return tens * 10 + ones
        }
        return nil
    }

    private static func inferBasicDrawingFallbackAction(utterance: String) -> RealtimeCanvasAction? {
        let lower = utterance.lowercased()
        guard containsAny(lower, ["画", "绘", "draw", "plot", "sketch"]) else { return nil }
        // 抛物线 / 二次函数
        if containsAny(lower, ["抛物线", "parabola", "x^2", "x²"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF", label: "y = x^2")],
                conics: [],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        // 椭圆
        if containsAny(lower, ["椭圆", "ellipse"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -5, xMax: 5, yMin: -4, yMax: 4,
                curves: [],
                conics: [PlotConicSpec(kind: .ellipse, a: 3.0, b: 2.0, colorHex: "#1E78FF")],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        // 双曲线
        if containsAny(lower, ["双曲线", "hyperbola"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -5, xMax: 5, yMin: -4, yMax: 4,
                curves: [],
                conics: [PlotConicSpec(kind: .hyperbola, a: 1.6, b: 1.2, showAsymptotes: true, colorHex: "#1E78FF")],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        // 正弦 / 余弦函数
        if containsAny(lower, ["正弦", "sin"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -6.3, xMax: 6.3, yMin: -2, yMax: 2,
                curves: [PlotCurveSpec(expr: "sin(x)", colorHex: "#1E78FF", label: "y = sin(x)")],
                conics: [],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        if containsAny(lower, ["余弦", "cos"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -6.3, xMax: 6.3, yMin: -2, yMax: 2,
                curves: [PlotCurveSpec(expr: "cos(x)", colorHex: "#1E78FF", label: "y = cos(x)")],
                conics: [],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        // 坐标系
        if containsAny(lower, ["坐标系", "坐标轴"]) {
            return .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.22, y: 0.20, width: 0.54, height: 0.42),
                xMin: -5, xMax: 5, yMin: -4, yMax: 4,
                curves: [],
                conics: [],
                keyPoints: [],
                hasExplicitBounds: false
            ))
        }
        // 基础几何图形：三角形 / 圆 / 正方形 / 矩形
        if containsAny(lower, ["三角形", "triangle"]) {
            return .drawShape(DrawShapeCommand(
                kind: .polygon,
                points: [
                    RealtimeNormPoint(x: 0.50, y: 0.26),
                    RealtimeNormPoint(x: 0.34, y: 0.56),
                    RealtimeNormPoint(x: 0.66, y: 0.56)
                ],
                colorHex: "#1E4FB8"
            ))
        }
        if containsAny(lower, ["圆", "circle"]) && !containsAny(lower, ["椭圆", "内切圆", "内接圆", "外接圆"]) {
            return .drawShape(DrawShapeCommand(
                kind: .circle,
                center: RealtimeNormPoint(x: 0.50, y: 0.42),
                radius: 0.16,
                colorHex: "#1E4FB8"
            ))
        }
        if containsAny(lower, ["正方形", "square"]) {
            return .drawShape(DrawShapeCommand(
                kind: .polygon,
                center: RealtimeNormPoint(x: 0.50, y: 0.42),
                radius: 0.16,
                sides: 4,
                colorHex: "#1E4FB8"
            ))
        }
        if containsAny(lower, ["矩形", "长方形", "rectangle"]) {
            return .drawShape(DrawShapeCommand(
                kind: .rect,
                points: [
                    RealtimeNormPoint(x: 0.32, y: 0.28),
                    RealtimeNormPoint(x: 0.68, y: 0.54)
                ],
                colorHex: "#1E4FB8"
            ))
        }
        return nil
    }

    /// 清洗即将写到画布上的文本，彻底拦截任何意外残留的 JSON 协议包装（如 `{"speak":"..."}` / `"speak":"..."`）与 Markdown 代码围栏。
    public static func sanitizeCanvasInkText(_ raw: String) -> String {
        let strippedFence = raw.contains("```") ? stripThinkTagsAndFences(raw) : raw
        let trimmed = strippedFence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if looksLikeProtocolJSONFragment(trimmed) {
            let unwrapped = extractHumanText(from: trimmed)
            return unwrapped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// 从可能包含 `<think>`、Markdown 围栏或 NDJSON/JSON 协议对象的模型原文中提取纯人类可读文本；
    /// 绝不把 `"speak":"..."`、`"tool":"..."` 或 `{...}` 原始结构泄漏到字幕或画布笔迹中。
    public static func extractHumanText(from raw: String) -> String {
        let stripped = stripThinkTagsAndFences(raw)
        guard !stripped.isEmpty else { return "" }

        // 1) 若整段就是一个或多个 JSON 对象，仅提取其中的自然语言字段（speak / speech / say / message / reply / answer）
        if stripped.contains("{") && stripped.contains("}") {
            var parser = RealtimeNDJSONActionParser()
            var items = parser.feed(stripped)
            items.append(contentsOf: parser.finish())
            let spokenFromJSON = items.compactMap { $0.spokenText?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !spokenFromJSON.isEmpty {
                return spokenFromJSON.joined(separator: "\n")
            }
            if let data = stripped.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["speak", "speech", "say", "message", "reply", "answer", "text"] {
                    if let val = obj[key] as? String {
                        let clean = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty { return clean }
                    }
                }
                return ""
            }
        }

        // 2) 逐行过滤并解包残缺多行 JSON 片段（例如 `"speak": "对，就是这条..."`、`{`、`}`、`"tool": ...`）
        var cleanLines: [String] = []
        let speakKeyRegex = try? NSRegularExpression(
            pattern: #"^\s*\{?\s*"(?:speak|speech|say|message|reply|answer)"\s*:\s*"(.*?)"\s*,?\s*\}?\s*$"#,
            options: [.caseInsensitive]
        )
        let protocolKeyRegex = try? NSRegularExpression(
            pattern: #"^\s*\{?\s*"(?:tool|tool_kind|op|operation|action|anchor|anchor_mode|point|end_point|points|bounds|kind|color|font_size|width|height|dashed|direction|amount|target|page|scale|x_range|y_range|curves|instruction|sticky_note_id|near_landmark_id|lines|style|title)"\s*:"#,
            options: [.caseInsensitive]
        )

        for rawLine in stripped.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line == "{" || line == "}" || line == "[" || line == "]" || line == "}," || line == "]," {
                continue
            }
            // 若该行本身是独立 JSON 对象，直接提取 speak 字段或跳过纯工具行
            if line.hasPrefix("{") && line.hasSuffix("}"),
               let data = line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["speak", "speech", "say", "message", "reply", "answer"] {
                    if let val = obj[key] as? String {
                        let t = val.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { cleanLines.append(t) }
                    }
                }
                continue
            }
            let nsRange = NSRange(line.startIndex..., in: line)
            if let m = speakKeyRegex?.firstMatch(in: line, range: nsRange),
               let r = Range(m.range(at: 1), in: line) {
                let extracted = String(line[r])
                    .replacingOccurrences(of: #"\""#, with: "\"")
                    .replacingOccurrences(of: #"\n"#, with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !extracted.isEmpty {
                    cleanLines.append(extracted)
                }
                continue
            }
            if protocolKeyRegex?.firstMatch(in: line, range: nsRange) != nil {
                continue
            }
            cleanLines.append(line)
        }
        return cleanLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeProtocolJSONFragment(_ text: String) -> Bool {
        let lower = text.lowercased()
        if (lower.hasPrefix("{") && lower.hasSuffix("}") && (lower.contains("\"") || lower == "{}"))
            || lower.contains(#""speak""#)
            || lower.contains(#""speech""#)
            || lower.contains(#""tool""#)
            || lower.contains(#""anchor_mode""#) {
            return true
        }
        return false
    }

    private static func inferAxesSupplementFallbackAction(utterance: String) -> RealtimeCanvasAction? {
        guard !utterance.isEmpty, utterance.count <= 26 else { return nil }
        let lower = utterance.lowercased()
        let asksAxes = containsAny(lower, ["坐标轴", "坐标系", "x轴", "y轴", "横轴", "纵轴", "轴呢"])
        guard asksAxes else { return nil }
        let supplementCues = ["补上", "补画", "补一下", "加上", "加个", "画上", "坐标轴呢", "坐标系呢", "轴呢", "少画", "漏画", "没画", "没有画", "忘了画", "给它"]
        guard containsAny(lower, supplementCues) else { return nil }
        // 若用户同时要求画具体函数/新曲线，则不抢发空坐标轴
        let hasNewCurve = containsAny(lower, ["双曲线", "椭圆", "抛物线", "sin", "cos", "x^2", "x²", "函数"])
        if hasNewCurve { return nil }
        return .drawAxesPlot(DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.48, y: 0.28, width: 0.34, height: 0.28),
            xMin: -5,
            xMax: 5,
            yMin: -4,
            yMax: 4,
            curves: [],
            conics: [],
            keyPoints: [],
            hasExplicitBounds: false
        ))
    }

    private static func inferEraseOrToolboxAction(utterance: String) -> RealtimeCanvasAction? {
        guard !utterance.isEmpty else { return nil }
        let lower = utterance.lowercased()

        // 仅清空本会话 AI 临时笔迹（100% 保留用户自己手写的内容）
        if containsAny(lower, [
            "清空ai笔迹", "清除ai笔迹", "擦掉ai笔迹", "擦除ai笔迹",
            "清空ai画的", "清除ai画的", "清掉ai画的", "擦掉ai画的", "删掉ai画的", "删除ai画的",
            "清空你画的", "清除你画的", "清掉你画的", "擦掉你画的", "删掉你画的",
            "把你画的清掉", "把你画的擦掉", "把ai画的清掉", "把ai画的擦掉", "只清空ai",
            "clear ai ink", "erase ai ink"
        ]) {
            return .eraseInk(EraseInkCommand(scope: .aiAll, target: "ai_all", includeItems: false))
        }

        // 真实擦除口令（避免被模型误回画白线或纯文字假装已擦）
        if containsAny(lower, ["全部擦掉", "全擦掉", "擦掉全部", "擦掉所有", "清空全部笔迹", "清空本页批注", "清空批注", "清空笔迹"]) {
            return .eraseInk(EraseInkCommand(scope: .all))
        }
        if containsAny(lower, ["擦掉我画的", "擦掉刚才", "擦掉这个", "擦掉这一个", "擦掉那条", "擦掉这条", "把刚才擦掉", "把我画的擦掉", "擦掉"]) && utterance.count <= 22 {
            return .eraseInk(EraseInkCommand(scope: .last))
        }

        // 套索旋转 / 缩放最近图形口令（避免与页面视口缩放混淆，仅匹配指向图形/笔迹的短指令）
        if containsAny(lower, ["把图缩小", "把图形缩小", "把刚画的缩小", "把刚才画的缩小", "把笔迹缩小", "图形缩小"]) {
            let factor: Double = containsAny(lower, ["一半", "0.5"]) ? 0.5 : 0.7
            return .toolboxAction(ToolboxActionCommand(op: .lassoScale, scaleFactor: factor))
        }
        if containsAny(lower, ["把图放大", "把图形放大", "把刚画的放大", "把刚才画的放大", "把笔迹放大", "图形放大"]) {
            let factor: Double = containsAny(lower, ["两倍", "2倍"]) ? 2.0 : 1.4
            return .toolboxAction(ToolboxActionCommand(op: .lassoScale, scaleFactor: factor))
        }
        if containsAny(lower, ["把图旋转", "把图形旋转", "把刚画的旋转", "把刚才画的旋转", "旋转图形", "顺时针旋转", "逆时针旋转"]) {
            let isCCW = lower.contains("逆时针")
            let angle: Double
            if lower.contains("180") { angle = 180 }
            else if lower.contains("45") { angle = isCCW ? -45 : 45 }
            else if lower.contains("60") { angle = isCCW ? -60 : 60 }
            else if lower.contains("30") { angle = isCCW ? -30 : 30 }
            else { angle = isCCW ? -90 : 90 }
            return .toolboxAction(ToolboxActionCommand(op: .lassoRotate, angleDeg: angle))
        }

        // 可揭开便签口令（删除 / 清空 / 揭开 / 盖回 / 贴新便签 / 续写）
        if containsAny(lower, [
            "删除全部便签", "删除所有便签", "清空便签", "清空全部便签", "清空所有便签", "删掉所有便签", "删掉全部便签",
            "delete all sticky", "clear sticky notes"
        ]) {
            return .stickyNote(StickyNoteActionCommand(op: .deleteAll))
        }
        if containsAny(lower, [
            "删除便签", "删掉便签", "移除便签", "去掉便签", "把便签删", "把便签移除", "关闭便签", "关掉便签",
            "删除变迁", "删掉变迁", "delete sticky", "remove sticky"
        ]) {
            return .stickyNote(StickyNoteActionCommand(op: .delete))
        }
        if containsAny(lower, ["揭开便签", "掀开便签", "把便签揭开", "把便签掀开", "收起便签", "把便签收起来", "卷起便签", "打开便签看底下", "peel sticky"]) {
            return .stickyNote(StickyNoteActionCommand(op: .peel))
        }
        if containsAny(lower, ["盖上便签", "盖回便签", "把便签盖上", "把便签盖回", "把便签盖回去", "合上便签", "放下便签", "恢复便签", "unpeel sticky"]) {
            return .stickyNote(StickyNoteActionCommand(op: .unpeel))
        }

        // 外接投屏控制口令（开启/关闭投屏、隐私待机壁纸、全页/比例贴合、演示模式）
        if containsAny(lower, ["隐私壁纸", "待机壁纸", "隐私保护", "暂停投屏", "切待机", "切壁纸", "保护屏幕", "standby wallpaper"]) {
            return .projectionAction(ProjectionActionCommand(op: .standbyWallpaper))
        }
        if containsAny(lower, ["关闭投屏", "停止投屏", "结束投屏", "退出投屏", "关掉投屏", "stop projection"]) {
            return .projectionAction(ProjectionActionCommand(op: .stop))
        }
        if containsAny(lower, ["全页投屏", "全页模式", "投屏全页"]) {
            return .projectionAction(ProjectionActionCommand(op: .setAlignment, alignmentMode: "full_page"))
        }
        if containsAny(lower, ["贴合投影", "投影比例", "适配投影", "比例对齐"]) {
            return .projectionAction(ProjectionActionCommand(op: .setAlignment, alignmentMode: "fit_to_projector_aspect"))
        }
        if containsAny(lower, ["退出演示", "结束演示", "关闭演示模式"]) {
            return .projectionAction(ProjectionActionCommand(op: .setPresentationMode, enabled: false))
        }
        if containsAny(lower, ["演示模式", "进入演示", "开启演示"]) && utterance.count <= 16 {
            return .projectionAction(ProjectionActionCommand(op: .setPresentationMode, enabled: true))
        }
        if containsAny(lower, ["开启投屏", "开始投屏", "打开投屏", "投屏到外接", "开始外接投屏", "start projection"]) {
            return .projectionAction(ProjectionActionCommand(op: .start))
        }

        // 套索真实选中（避免被拆成画圈或仅切图标）
        if containsAny(lower, ["套索选中", "套锁选中", "用套索选", "用套锁选", "框选题目", "框选这一题", "框选这道题", "框选这一页"]) {
            let isRect = containsAny(lower, ["框选", "题目", "底图", "这一题", "这道题", "这一页"])
            return .lassoAction(LassoActionCommand(op: .select, mode: isRect ? "rectangle" : "freehand", targetText: utterance))
        }
        if containsAny(lower, ["取消套索", "取消选区", "清除选区"]) {
            return .lassoAction(LassoActionCommand(op: .clear))
        }

        // 删除当前页 / 切换黑板
        if containsAny(lower, ["删除这一页", "删除当前页", "删掉这一页", "删掉当前页", "删除本页", "delete page"]) && utterance.count <= 18 {
            return .entityAction(CanvasEntityActionCommand(op: .deletePage))
        }
        if containsAny(lower, ["打开黑板", "切到黑板", "切换到黑板", "全局黑板"]) && utterance.count <= 16 {
            return .entityAction(CanvasEntityActionCommand(op: .switchLayer, layer: "blackboard"))
        }
        if containsAny(lower, ["关闭黑板", "退出黑板", "回到课件层", "切回本页"]) && utterance.count <= 16 {
            return .entityAction(CanvasEntityActionCommand(op: .switchLayer, layer: "page"))
        }
        for trigger in ["便签里接着写", "在便签里接着写", "便签续写", "便签上接着写", "在便签上接着写"] {
            if let r = utterance.range(of: trigger) {
                let body = String(utterance[r.upperBound...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。")))
                if !body.isEmpty {
                    return .stickyNote(StickyNoteActionCommand(op: .append, text: body))
                }
            }
        }
        for trigger in ["贴个便签写", "贴一张便签写", "用便签写", "在便签里写", "便签里写", "便签上写"] {
            if let r = utterance.range(of: trigger) {
                let body = String(utterance[r.upperBound...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。")))
                if !body.isEmpty {
                    return .stickyNote(StickyNoteActionCommand(op: .create, title: "解题过程", text: body))
                }
            }
        }
        if containsAny(lower, ["贴个便签", "贴一张便签", "加个便签", "新建便签", "添加便签"]) && utterance.count <= 16 {
            return .stickyNote(StickyNoteActionCommand(op: .create, title: "便签笔记"))
        }

        // 工具箱：复习胶带
        if containsAny(lower, ["揭开全部胶带", "揭开所有胶带", "打开所有胶带", "显示所有胶带"]) {
            return .toolboxAction(ToolboxActionCommand(op: .revealAllTapes))
        }
        if containsAny(lower, ["盖上全部胶带", "盖上所有胶带", "遮住所有胶带", "隐藏所有胶带"]) {
            return .toolboxAction(ToolboxActionCommand(op: .coverAllTapes))
        }
        if containsAny(lower, ["贴个胶带", "贴一个胶带", "加个胶带", "加一个胶带", "放个胶带", "添加胶带", "添加复习胶带"]) {
            return .toolboxAction(ToolboxActionCommand(op: .addTape))
        }
        if containsAny(lower, ["删掉胶带", "删除胶带", "去掉胶带", "移除胶带"]) {
            return .toolboxAction(ToolboxActionCommand(op: .removeTape))
        }

        // 工具箱：直尺
        if containsAny(lower, ["打开直尺", "显示直尺", "拿直尺", "用直尺", "开直尺"]) {
            return .toolboxAction(ToolboxActionCommand(op: .toggleRuler, visible: true))
        }
        if containsAny(lower, ["关闭直尺", "收起直尺", "隐藏直尺", "关掉直尺"]) {
            return .toolboxAction(ToolboxActionCommand(op: .toggleRuler, visible: false))
        }

        // 工具箱：文本框
        for trigger in ["插个文本框写", "加个文本框写", "新建文本框写", "添加文本框写", "文本框里写"] {
            if let r = utterance.range(of: trigger) {
                let body = String(utterance[r.upperBound...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。")))
                if !body.isEmpty {
                    return .toolboxAction(ToolboxActionCommand(op: .addTextBox, text: body))
                }
            }
        }
        if containsAny(lower, ["插个文本框", "加个文本框", "新建文本框", "添加文本框"]) && utterance.count <= 16 {
            return .toolboxAction(ToolboxActionCommand(op: .addTextBox, text: "笔记备注"))
        }
        return nil
    }

    private static func inferUIInteractionAction(utterance: String, isCompoundClause: Bool = false) -> UIInteractionCommand? {
        guard !utterance.isEmpty else { return nil }
        let lower = utterance.lowercased()

        // 撤销 / 重做
        if containsAny(lower, ["撤销", "撤回", "上一步", "undo"]) && utterance.count <= 14 {
            return UIInteractionCommand(op: .undo)
        }
        if containsAny(lower, ["重做", "恢复刚才", "redo"]) && utterance.count <= 14 {
            return UIInteractionCommand(op: .redo)
        }

        // 翻页 / 新建空白页（支持指定页码如「翻到第 3 页」「翻到第三页」、新建页或上下页）
        if let nav = inferPageNavigationCommand(from: utterance, isCompoundClause: isCompoundClause) {
            return nav
        }

        // 滑块 / 角度 / 数值精准设值（如「把倾斜角调成70度」「我说调成70度」「调到 45°」「挑成60度」）
        if let setValRegex = try? NSRegularExpression(
            pattern: #"(?:把|将)?([^，。！？!?]{0,18}?)(?:调成|调到|调至|挑成|挑到|设为|设置为|改成|改为|拉到|拖到|变成)\s*(-?\d+(?:\.\d+)?)\s*(?:度|°|%|px|倍)?"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(utterance.startIndex..., in: utterance)
            if let m = setValRegex.firstMatch(in: utterance, range: range),
               let valRange = Range(m.range(at: 2), in: utterance) {
                let valueStr = String(utterance[valRange])
                var targetStr: String?
                if let tRange = Range(m.range(at: 1), in: utterance) {
                    var candidate = String(utterance[tRange])
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。！!？?")))
                    for prefix in ["我说", "帮我把", "请你把", "帮我", "请你", "给我", "你把", "把", "将", "这个", "那个"] {
                        if candidate.hasPrefix(prefix) {
                            candidate = String(candidate.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                        }
                    }
                    for suffix in ["滑块", "的值", "数值", "参数", "的"] {
                        if candidate.hasSuffix(suffix) && candidate.count > suffix.count {
                            candidate = String(candidate.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                        }
                    }
                    if !candidate.isEmpty && candidate.count <= 16 {
                        targetStr = candidate
                    }
                }
                return UIInteractionCommand(op: .setValue, target: targetStr, value: valueStr)
            }
        }

        // 滑块相对微调（如「再往左调一点」「往右调一点」「调大一点」「调小一点」；注意不得误拦截「放大一点」「缩小一点」缩放口令）
        if containsAny(lower, ["往左调", "向左调", "调小一点", "调小", "往左拉", "向左拉"]) {
            return UIInteractionCommand(op: .setValue, direction: "left", delta: -10)
        }
        if containsAny(lower, ["往右调", "向右调", "调大一点", "调大", "往右拉", "向右拉"]) {
            return UIInteractionCommand(op: .setValue, direction: "right", delta: 10)
        }

        // 滚动 / 滑动
        if containsAny(lower, ["往下滑", "向下滑", "往下滚", "向下滚", "下滑一点", "下滑", "scroll down"]) {
            return UIInteractionCommand(op: .scroll, direction: "down", amount: 0.5)
        }
        if containsAny(lower, ["往上滑", "向上滑", "往上滚", "向上滚", "上滑一点", "上滑", "scroll up"]) {
            return UIInteractionCommand(op: .scroll, direction: "up", amount: 0.5)
        }
        if containsAny(lower, ["往左滑", "向左滑", "左滑", "scroll left", "swipe left"]) {
            return UIInteractionCommand(op: .scroll, direction: "left", amount: 0.5)
        }
        if containsAny(lower, ["往右滑", "向右滑", "右滑", "scroll right", "swipe right"]) {
            return UIInteractionCommand(op: .scroll, direction: "right", amount: 0.5)
        }

        // 缩放
        if containsAny(lower, ["放大一点", "放大画面", "放大视图", "zoom in"]) || lower == "放大" {
            return UIInteractionCommand(op: .zoom, direction: "in")
        }
        if containsAny(lower, ["缩小一点", "缩小画面", "缩小视图", "zoom out"]) || lower == "缩小" {
            return UIInteractionCommand(op: .zoom, direction: "out")
        }
        if containsAny(lower, ["还原缩放", "重置缩放", "恢复缩放", "原始大小", "reset zoom"]) {
            return UIInteractionCommand(op: .zoom, direction: "reset")
        }

        // 切换工具
        if containsAny(lower, ["切到橡皮", "切换橡皮", "换橡皮", "用橡皮"]) {
            return UIInteractionCommand(op: .switchTool, tool: "eraser")
        }
        if containsAny(lower, ["切到激光笔", "用激光笔", "开激光笔"]) {
            return UIInteractionCommand(op: .switchTool, tool: "laser")
        }
        if containsAny(lower, ["切到荧光笔", "用荧光笔", "换荧光笔"]) {
            return UIInteractionCommand(op: .switchTool, tool: "highlighter")
        }
        if containsAny(lower, ["切到钢笔", "切到画笔", "用钢笔", "换笔"]) {
            return UIInteractionCommand(op: .switchTool, tool: "pen")
        }
        if containsAny(lower, ["切到套索", "用套索"]) {
            return UIInteractionCommand(op: .switchTool, tool: "lasso")
        }
        if containsAny(lower, ["切到浏览", "浏览模式", "手掌模式"]) {
            return UIInteractionCommand(op: .switchTool, tool: "hand")
        }

        // 点击指定标签文字（如「点一下开始按钮」「点击提交」）
        let tapTriggers = ["点一下", "点击一下", "点击", "按下", "按一下", "点开", "打开"]
        for trigger in tapTriggers {
            if let range = utterance.range(of: trigger) {
                var tail = String(utterance[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。！!？?\"'「」“”")))
                for suffix in ["按钮", "按键", "这个按钮", "吧", "呀"] {
                    if tail.hasSuffix(suffix) && tail.count > suffix.count {
                        tail = String(tail.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                    }
                }
                if !tail.isEmpty, tail.count <= 20 {
                    return UIInteractionCommand(op: .tap, target: tail)
                }
            }
        }
        return nil
    }

    private static func inferCoursewareAction(
        utterance: String,
        assistantReply: String,
        isHarnessBusy: Bool,
        currentPage: Int?
    ) -> CoursewareLiveActionCommand? {
        guard !utterance.isEmpty else { return nil }
        let lower = utterance.lowercased()

        if containsAny(lower, ["下一页", "下一张", "向后翻", "往后翻", "next slide", "next page"]) {
            return CoursewareLiveActionCommand(op: .nextSlide, page: currentPage, instruction: utterance)
        }
        if containsAny(lower, ["上一页", "上一张", "向前翻", "往前翻", "prev slide", "previous page"]) {
            return CoursewareLiveActionCommand(op: .prevSlide, page: currentPage, instruction: utterance)
        }
        if containsAny(lower, ["预览检查", "视觉验收", "检查页面", "检查一下排版", "preview check"]) {
            return CoursewareLiveActionCommand(op: .previewCheck, page: currentPage, instruction: utterance)
        }
        if containsAny(lower, ["新建一页", "加一页", "增加一页", "新增一页", "生成课件", "做一页", "做一个", "新建课件", "create slide"]) {
            let detail = assistantReply.isEmpty ? utterance : "\(utterance)\n（参考要点：\(String(assistantReply.prefix(160)))）"
            return CoursewareLiveActionCommand(op: .createSlide, page: currentPage, instruction: detail)
        }
        if containsAny(lower, [
            "修改", "改成", "改为", "换成", "换个", "换一下", "调大", "调小", "放大", "缩小",
            "删掉", "删除", "去掉", "加上", "添加", "增加", "调整", "优化", "重做", "润色",
            "配色", "字体", "动画", "排版", "布局", "标题", "按钮", "图表", "公式", "这一页", "这页"
        ]) {
            let op: CoursewareLiveActionCommand.Operation = isHarnessBusy ? .steerRunning : .editCurrentSlide
            return CoursewareLiveActionCommand(op: op, page: currentPage, instruction: utterance)
        }
        return nil
    }

    private static func extractWritableInkText(
        utterance: String,
        assistantReply: String,
        alreadySpoken: Bool
    ) -> String? {
        let trimmedUtterance = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerUtterance = trimmedUtterance.lowercased()
        let writeIntentKeywords = [
            "写个", "写一个", "写上", "写出", "写下", "帮我写", "这里写", "旁边写", "新页面写", "新页写", "上面写", "标出", "标上",
            "算一下", "算出", "解答", "解题", "推导", "化简", "求值", "因式分解", "写公式", "写算式",
            "write ", "solve "
        ]
        let nonWriteVerbs = ["写错", "写歪", "写坏", "写完", "写好", "写得", "写的", "写不", "写什么", "写吗", "写呢"]
        let startsWithBareWrite = trimmedUtterance.hasPrefix("写")
            && trimmedUtterance.count >= 2
            && !containsAny(lowerUtterance, nonWriteVerbs)
        let hasExplicitWriteIntent = containsAny(lowerUtterance, writeIntentKeywords) || startsWithBareWrite

        // 若模型已经明确只回了口语回答（如 {"speak":"对，就是这条 y=x² 的抛物线。"}）且用户并未要求写字/解题，
        // 严禁把闲聊/解释句误判为公式强行写到画布上！
        if alreadySpoken && !hasExplicitWriteIntent {
            return nil
        }

        // 优先从模型回复中提取干净的独立算式或板书行
        if !assistantReply.isEmpty {
            let lines = assistantReply
                .components(separatedBy: .newlines)
                .map { cleanBoardLine($0) }
                .filter { !$0.isEmpty && !looksLikeProtocolJSONFragment($0) }

            let formulaLines = lines.filter { looksLikeMathOrFormula($0) }
            if !formulaLines.isEmpty {
                return formulaLines.prefix(3).joined(separator: "\n")
            }
            if hasExplicitWriteIntent, let first = lines.first {
                let candidate = String(lines.prefix(2).joined(separator: "\n").prefix(64))
                if !candidate.isEmpty {
                    return candidate
                }
                return String(first.prefix(64))
            }
        }

        // 如果模型根本没给算式文本，但用户明确口述了“写个 1+2=3”这类直接内容，也能提取出来落笔
        if hasExplicitWriteIntent {
            if let extracted = extractQuotedOrDirectFormula(from: utterance) {
                return extracted
            }
        }
        return nil
    }

    private static func cleanBoardLine(_ raw: String) -> String {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        line = line.replacingOccurrences(of: "$$", with: "")
        line = line.replacingOccurrences(of: "$", with: "")
        line = line.replacingOccurrences(of: "**", with: "")
        line = line.replacingOccurrences(of: "`", with: "")
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeMathOrFormula(_ text: String) -> Bool {
        guard text.count <= 80, !looksLikeProtocolJSONFragment(text) else { return false }
        // 拦截口语解释句（例如「对，就是这条 y=x² 的抛物线。」），防止对话句子里含 `=` 被误写成板书
        let conversationalMarkers = ["。", "！", "？", "对，", "是的", "好的", "就是", "这条", "这是", "帮你", "已经", "请问", "你好", "你看", "因为这个"]
        if conversationalMarkers.contains(where: { text.contains($0) }) {
            return false
        }
        let cjkCount = text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
        if cjkCount > 5 {
            return false
        }
        let markers = ["=", "+", "−", "×", "÷", "\\frac", "\\sqrt", "^", "²", "³", "≤", "≥", "≠", "∫", "∑", "π", "∠", "△"]
        if markers.contains(where: { text.contains($0) }) {
            return true
        }
        return text.contains("/") && text.rangeOfCharacter(from: .decimalDigits) != nil
    }

    private static func extractQuotedOrDirectFormula(from utterance: String) -> String? {
        let triggers = ["写个", "写一个", "写上", "写出", "写下", "写公式", "写算式", "标上", "标出", "新页面写", "新页写", "旁边写", "这里写", "帮我写", "write "]
        for trigger in triggers {
            if let range = utterance.range(of: trigger, options: .caseInsensitive) {
                var tail = String(utterance[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。！!？?\"'「」“”")))
                if tail.hasSuffix("吧") || tail.hasSuffix("呀") {
                    tail.removeLast()
                }
                if !tail.isEmpty, tail.count <= 48 {
                    return tail
                }
            }
        }
        let trimmed = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("写"), trimmed.count >= 2 {
            var tail = String(trimmed.dropFirst())
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "：:，,。！!？?\"'「」“”")))
            if tail.hasSuffix("吧") || tail.hasSuffix("呀") {
                tail.removeLast()
            }
            if !tail.isEmpty, tail.count <= 48 {
                return tail
            }
        }
        return nil
    }

    private static func stripThinkTagsAndFences(_ raw: String) -> String {
        var text = raw
        if let thinkRegex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..., in: text)
            text = thinkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        if let fenceRegex = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9_-]*\s*"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = fenceRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        text = text.replacingOccurrences(of: "```", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}

private func asDouble(_ raw: Any?) -> Double? {
    if let d = raw as? Double, d.isFinite { return d }
    if let i = raw as? Int { return Double(i) }
    if let f = raw as? Float, f.isFinite { return Double(f) }
    if let n = raw as? NSNumber {
        let v = n.doubleValue
        return v.isFinite ? v : nil
    }
    if let s = raw as? String, let v = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), v.isFinite {
        return v
    }
    return nil
}
