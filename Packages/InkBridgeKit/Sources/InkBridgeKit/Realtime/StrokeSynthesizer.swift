import CoreGraphics
import Foundation
#if canImport(CoreText)
import CoreText
#endif

// MARK: - 跨平台矢量笔迹输出模型（1:1 映射 PencilKit PKStroke / PKStrokePoint）

/// 单点矢量笔迹采样（与 PencilKit `PKStrokePoint` 严格同构，支持笔锋宽窄、透明度和书写时序动画）。
public struct SynthesizedStrokePoint: Hashable, Sendable {
    public var location: CGPoint
    public var size: CGSize
    public var opacity: CGFloat
    public var azimuth: CGFloat
    public var force: CGFloat
    public var timeOffset: TimeInterval

    public init(
        location: CGPoint,
        size: CGSize,
        opacity: CGFloat = 1.0,
        azimuth: CGFloat = 0,
        force: CGFloat = 0.5,
        timeOffset: TimeInterval = 0
    ) {
        self.location = location
        self.size = size
        self.opacity = opacity
        self.azimuth = azimuth
        self.force = force
        self.timeOffset = timeOffset
    }
}

/// 一条可无损转为原生 `PKStroke` 的合成笔迹。
public struct SynthesizedStroke: Hashable, Sendable {
    public var tool: RealtimeInkTool
    public var colorHex: String
    public var lineWidth: CGFloat
    public var opacity: CGFloat
    public var points: [SynthesizedStrokePoint]
    /// 严格按 OwlLuna `SnappedShape` 控制点规范生成的几何图形标记（不加抖动，保证套索单选可唤出原生几何拖拽手柄）。
    public var isSnappedShape: Bool
    /// 笔迹整体书写动画时长（秒），用于 Staging 层 120Hz 拟真逐笔绘出。
    public var animationDuration: TimeInterval

    public init(
        tool: RealtimeInkTool = .pen,
        colorHex: String = "#1E4FB8",
        lineWidth: CGFloat = 2.4,
        opacity: CGFloat = 1.0,
        points: [SynthesizedStrokePoint],
        isSnappedShape: Bool = false,
        animationDuration: TimeInterval = 0.22
    ) {
        self.tool = tool
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.points = points
        self.isSnappedShape = isSnappedShape
        self.animationDuration = animationDuration
    }

    public var boundingRect: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.location.x, maxX = first.location.x
        var minY = first.location.y, maxY = first.location.y
        for p in points {
            minX = min(minX, p.location.x); maxX = max(maxX, p.location.x)
            minY = min(minY, p.location.y); maxY = max(maxY, p.location.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// 最近一轮 AI 在画布上绘制的图形记忆（用于跨轮上下文提示 `last_ai_figure_box_1000` 及追问补画坐标轴/渐近线/焦点时的原位精准对齐）。
public struct RecentAIFigureMemory: Equatable, Sendable {
    public var sceneKey: String
    /// 该图形在视口坐标系中的联合包围盒。
    public var boundsInViewport: CGRect
    /// 记录时的视口尺寸（用于归一化 0~1000 坐标输出）。
    public var viewportBounds: CGRect
    /// 图形类型简述（如 `"hyperbola"`、`"ellipse"`、`"parabola"`、`"draw_axes_plot"`、`"draw_polyline"`）。
    public var figureKind: String
    /// 组成该图形的各条笔迹包围盒（便于原位补全时从 `avoidRects` 中精准豁免）。
    public var constituentRects: [CGRect]
    public var updatedAt: Date

    public init(
        sceneKey: String,
        boundsInViewport: CGRect,
        viewportBounds: CGRect,
        figureKind: String,
        constituentRects: [CGRect] = [],
        updatedAt: Date = Date()
    ) {
        self.sceneKey = sceneKey
        self.boundsInViewport = boundsInViewport
        self.viewportBounds = viewportBounds
        self.figureKind = figureKind
        self.constituentRects = constituentRects.isEmpty ? [boundsInViewport] : constituentRects
        self.updatedAt = updatedAt
    }

    public var normalizedBounds: RealtimeNormRect {
        RealtimeNormRect.from(rect: boundsInViewport, in: viewportBounds)
    }

    /// 供视觉上下文注入给 AI 模型的精简位置提示（0~1000 归一化坐标 + 中心点）。
    public var promptContextSnippet: String {
        let norm = normalizedBounds
        let x = Int((norm.x * 1000).rounded())
        let y = Int((norm.y * 1000).rounded())
        let w = Int((norm.width * 1000).rounded())
        let h = Int((norm.height * 1000).rounded())
        let cx = Int(((norm.x + norm.width * 0.5) * 1000).rounded())
        let cy = Int(((norm.y + norm.height * 0.5) * 1000).rounded())
        return "[last_ai_figure_box_1000: {\"x\":\(x),\"y\":\(y),\"w\":\(w),\"h\":\(h),\"cx\":\(cx),\"cy\":\(cy),\"kind\":\"\(figureKind)\"}；补图应在原位叠加。外框中心仅用于定位，内切圆和外接圆以 visible_polygons 中实时顶点为准。]"
    }
}

/// 激光笔或上下文锚定信息（用于把 `laser_inside` / `laser_right` / `laser_below` / `laser_center` 转换为具体视口起点，并自动避让已有正文、滑块、配图与底部导航按钮）。
public struct StrokeSynthesisAnchorContext: Sendable {
    public var viewportBounds: CGRect
    public var laserBoxInViewport: CGRect?
    public var suggestedWriteZoneInViewport: CGRect?
    public var defaultColorHex: String
    public var defaultLineWidth: CGFloat
    /// 近期 AI 落笔或页面已占用正文/图表/滑块矩形；未显式激光定点覆盖时自动避开，防止叠字或压住正文/配图。
    public var avoidRects: [CGRect]
    /// 页面真实无文字、无控件的优先空白候选区（按面积降序，视口坐标系），供图形、函数图像与板书优先落位。
    public var preferredBlankZones: [CGRect]
    /// 激光笔结合占用率分析后推荐的锚点策略（如空白红圈 -> `.laserInside`，密集红圈 -> `.laserRight`/`.laserBelow`）。
    public var laserPreferredAnchorMode: RealtimeAnchorMode?
    /// 安全可书写/绘图内容区（例如 HTML 避开顶部工具栏与底部导航按钮带 `y <= 0.84`）。未设置时按默认视口边距推导。
    public var safeContentBounds: CGRect?
    /// 是否允许直接在原图/已有正文上叠画（仅用户明说「在原图上标注」时为 true）。
    public var allowOverlayOnExistingContent: Bool
    /// 连续书写流式游标建议起点（同一轮/同一激光会话的后续 `write_ink` 紧跟上一行排布）。
    public var continuationOrigin: CGPoint?
    /// 连续书写目标区边界（用于按宽自动换行与圈内约束）。
    public var continuationZone: CGRect?
    /// 成组几何图形/标签共享刚体平移偏移（保持椭圆、焦点、通径与标注之间的相对位置不拆散）。
    public var groupTranslation: CGPoint?
    /// 成组几何图形共享相似缩放倍率（默认 1.0，红圈内适配缩放时保持同组标签与图元相对比例一致）。
    public var groupScale: CGFloat
    /// 成组几何图形共享相似缩放中心（视口坐标系）。
    public var groupScalePivot: CGPoint
    /// 最近一轮 AI 所画图形在视口中的包围盒（供跨轮原位补画坐标轴/渐近线/焦点）。
    public var recentAIFigureBounds: CGRect?
    /// 最近一轮 AI 所画图形的子矩形列表（原位补全时从 `avoidRects` 中豁免）。
    public var recentAIFigureConstituentRects: [CGRect]
    /// 当前轮是否为对上一 AI 图形的原位补全（如「坐标轴呢」「补上坐标轴」「加上渐近线」「标上焦点」）。
    public var isSupplementingRecentFigure: Bool
    /// 当前轮是否特指补画坐标轴（允许程序将偏离的坐标轴强制中心对齐并适度外扩包住上一图形）。
    public var isAxesSupplementIntent: Bool
    /// 当前页面可见元素的语义坐标锚点清单（HTML 真实 DOM `getBoundingClientRect()` 或纸张文本框，用于 0 像素误差圈画/框选/下划线/高亮）。
    public var pageLandmarks: [RealtimePageLandmark]
    /// 真实画布硬裁切边界（如居中窄 A4 纸面 `pageCanvas` 外沿；未设置时对显式原位标注使用视口内缩 10pt，绝不误用 HTML 底部 `y <= 0.84` 软边界把下部公式红圈顶偏）。
    public var canvasClipBounds: CGRect?
    /// 可选：关联页面主体的参考框（视口坐标系，如屏幕上相关的椭圆解析式/题目框），用于让新建图像、手写推导与便签优先落在紧邻该主体的干净空白处（零重叠）。
    public var subjectProximityRect: CGRect?
    /// 可选：伴生「视觉排版导演 AI」本轮下发的结构化空间与笔刷决策；有效时样式与位置优先忠实听从 AI，绝不被程序启发式越权踢飞。
    public var layoutDirective: SpatialLayoutDirective?
    /// 当前页面提取出的精确填空槽位（支持一行多空精准落位与 `above_line` 基线对齐）。
    public var blankSlots: [RealtimeBlankSlot]
    /// 当前轮是否属于位置纠偏/移动指令（为 true 时严禁激光红圈或旧导演区域强行锁回错误旧坐标）。
    public var isCorrectionOrMoveTurn: Bool

    public init(
        viewportBounds: CGRect,
        laserBoxInViewport: CGRect? = nil,
        suggestedWriteZoneInViewport: CGRect? = nil,
        defaultColorHex: String = "#1E4FB8",
        defaultLineWidth: CGFloat = 2.4,
        avoidRects: [CGRect] = [],
        preferredBlankZones: [CGRect] = [],
        laserPreferredAnchorMode: RealtimeAnchorMode? = nil,
        safeContentBounds: CGRect? = nil,
        allowOverlayOnExistingContent: Bool = false,
        continuationOrigin: CGPoint? = nil,
        continuationZone: CGRect? = nil,
        groupTranslation: CGPoint? = nil,
        groupScale: CGFloat = 1.0,
        groupScalePivot: CGPoint = .zero,
        recentAIFigureBounds: CGRect? = nil,
        recentAIFigureConstituentRects: [CGRect] = [],
        isSupplementingRecentFigure: Bool = false,
        isAxesSupplementIntent: Bool = false,
        pageLandmarks: [RealtimePageLandmark] = [],
        canvasClipBounds: CGRect? = nil,
        subjectProximityRect: CGRect? = nil,
        layoutDirective: SpatialLayoutDirective? = nil,
        blankSlots: [RealtimeBlankSlot] = [],
        isCorrectionOrMoveTurn: Bool = false
    ) {
        self.viewportBounds = viewportBounds
        self.laserBoxInViewport = laserBoxInViewport
        self.suggestedWriteZoneInViewport = suggestedWriteZoneInViewport
        self.defaultColorHex = defaultColorHex
        self.defaultLineWidth = defaultLineWidth
        self.avoidRects = avoidRects
        self.preferredBlankZones = preferredBlankZones
        self.laserPreferredAnchorMode = laserPreferredAnchorMode
        self.safeContentBounds = safeContentBounds
        self.allowOverlayOnExistingContent = allowOverlayOnExistingContent
        self.continuationOrigin = continuationOrigin
        self.continuationZone = continuationZone
        self.groupTranslation = groupTranslation
        self.groupScale = groupScale
        self.groupScalePivot = groupScalePivot
        self.recentAIFigureBounds = recentAIFigureBounds
        self.recentAIFigureConstituentRects = recentAIFigureConstituentRects
        self.isSupplementingRecentFigure = isSupplementingRecentFigure
        self.isAxesSupplementIntent = isAxesSupplementIntent
        self.pageLandmarks = pageLandmarks
        self.canvasClipBounds = canvasClipBounds
        self.subjectProximityRect = subjectProximityRect
        self.layoutDirective = layoutDirective
        self.blankSlots = blankSlots
        self.isCorrectionOrMoveTurn = isCorrectionOrMoveTurn
    }

    /// 实际生效的安全可视书写区（默认严格收紧在 `x ∈ [0.04, 0.94]`、`y ∈ [0.06, 0.84]`，严防贴边溢出裁切或掉到顶部工具栏/底部导航按钮上）。
    public var effectiveSafeBounds: CGRect {
        if let safe = safeContentBounds, !safe.isNull, safe.width >= 40, safe.height >= 40 {
            let clipped = safe.intersection(viewportBounds)
            if !clipped.isNull, clipped.width >= 40, clipped.height >= 40 {
                return clipped
            }
        }
        return Self.defaultSafeBounds(in: viewportBounds)
    }

    /// 默认 Skydive 安全可视区：`x ∈ [0.04, 0.94]`、`y ∈ [0.06, 0.84]`（防画布左右贴边裁切与底部导航遮挡）。
    public static func defaultSafeBounds(in viewport: CGRect) -> CGRect {
        let minX = viewport.minX + viewport.width * 0.04
        let maxX = viewport.minX + viewport.width * 0.94
        let minY = viewport.minY + viewport.height * 0.06
        let maxY = viewport.minY + viewport.height * 0.84
        return CGRect(
            x: minX,
            y: minY,
            width: max(80, maxX - minX),
            height: max(80, maxY - minY)
        )
    }

    /// 为 HTML 互动课件构造默认安全可视区（`x ∈ [0.04, 0.94]`，顶部避让工具栏 `y >= 0.085`，底部严格钳制在 `y <= 0.84` 防盖住「上一题 / 下一题」导航栏）。
    public static func defaultHTMLSafeBounds(in viewport: CGRect) -> CGRect {
        let minX = viewport.minX + viewport.width * 0.04
        let maxX = viewport.minX + viewport.width * 0.94
        let topPad = max(20, viewport.height * 0.085)
        let bottomLimit = viewport.minY + viewport.height * 0.84
        let h = max(80, bottomLimit - (viewport.minY + topPad))
        return CGRect(
            x: minX,
            y: viewport.minY + topPad,
            width: max(80, maxX - minX),
            height: h
        )
    }
}

/// `write_ink` 落位结果状态（用于区分按原位书写、自动找空白折行落笔，以及全屏过满需自动贴可揭开便签兜底）。
public enum WriteInkPlacementStatus: String, Equatable, Sendable {
    case placedAsRequested
    case placedInBlankZone
    case crowdedNeedsStickyNote
}

/// `write_ink` 结构化落位结果反馈。
public struct WriteInkPlacementOutcome: Sendable {
    public var strokes: [SynthesizedStroke]
    public var status: WriteInkPlacementStatus
    public var placedBounds: CGRect
    public var selectedBlankZone: CGRect?
    public var effectiveFontSize: CGFloat
    public var recommendedStickyNoteRect: CGRect?

    public var crowdedNeedsStickyNote: Bool { status == .crowdedNeedsStickyNote }

    public init(
        strokes: [SynthesizedStroke],
        status: WriteInkPlacementStatus,
        placedBounds: CGRect,
        selectedBlankZone: CGRect? = nil,
        effectiveFontSize: CGFloat = 26,
        recommendedStickyNoteRect: CGRect? = nil
    ) {
        self.strokes = strokes
        self.status = status
        self.placedBounds = placedBounds
        self.selectedBlankZone = selectedBlankZone
        self.effectiveFontSize = effectiveFontSize
        self.recommendedStickyNoteRect = recommendedStickyNoteRect
    }
}

/// 可揭开便签内部手写笔迹合成结果（支持自动折行与自适应撑高便签高度，保证零裁切）。
public struct StickyNoteInkSynthesisResult: Sendable {
    public var strokes: [SynthesizedStroke]
    public var finalNoteRect: CGRect
    public var inkBounds: CGRect
    public var effectiveFontSize: CGFloat
    public var nextCursorY: CGFloat
    public var didExpandHeight: Bool

    public init(
        strokes: [SynthesizedStroke],
        finalNoteRect: CGRect,
        inkBounds: CGRect,
        effectiveFontSize: CGFloat,
        nextCursorY: CGFloat,
        didExpandHeight: Bool
    ) {
        self.strokes = strokes
        self.finalNoteRect = finalNoteRect
        self.inkBounds = inkBounds
        self.effectiveFontSize = effectiveFontSize
        self.nextCursorY = nextCursorY
        self.didExpandHeight = didExpandHeight
    }
}

// MARK: - 激光笔目标区智能判定（空白圈内 `laser_inside` vs 密集内容避让 `laser_right`/`laser_below`）

public struct LaserZoneResolution: Equatable, Sendable {
    public var isBlankTarget: Bool
    public var recommendedAnchorMode: RealtimeAnchorMode
    public var suggestedWriteZone: CGRect
    public var rectOverlapRatio: CGFloat
    public var pixelNonBlankRatio: CGFloat?

    public init(
        isBlankTarget: Bool,
        recommendedAnchorMode: RealtimeAnchorMode,
        suggestedWriteZone: CGRect,
        rectOverlapRatio: CGFloat,
        pixelNonBlankRatio: CGFloat? = nil
    ) {
        self.isBlankTarget = isBlankTarget
        self.recommendedAnchorMode = recommendedAnchorMode
        self.suggestedWriteZone = suggestedWriteZone
        self.rectOverlapRatio = rectOverlapRatio
        self.pixelNonBlankRatio = pixelNonBlankRatio
    }
}

public enum LaserWriteZoneResolver {
    /// 判断口述是否明确要求在激光圈/所指空白区域内部书写或绘图。
    public static func hasInsideLaserVoiceIntent(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let keywords = [
            "圈里", "圈内", "框里", "框内", "圆圈里", "圆圈内", "红圈里", "红圈内", "画的圈", "画在圈",
            "画的地方", "圈的地方", "指的地方", "我画的", "我圈的", "圈出来", "圈中",
            "写在这", "写这里", "放这", "画在这", "画这里", "标在这", "就在这",
            "这块", "这片", "这个空白", "空白里", "空白处", "这里面", "里面写", "里面画", "写进去", "填进去"
        ]
        return keywords.contains { raw.contains($0) }
    }

    /// 判断口述是否明确要求圈出、框出、划出、下划线、波浪线、高亮、勾出、箭头指出或标记页面上已有的公式/文字/配图。
    /// 注意：严格区分「在我圈出来的地方画双曲线」（用户在空白激光圈内画新图）与「画一个椭圆并标出通径」（新建示意图并附带标签）。
    public static func hasExistingContentAnnotationVoiceIntent(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()

        // 排除「在我圈的/我圈出来的地方画/写…」这类指代用户激光笔空白选区的新建指令
        let userLaserInsidePhrases = ["我圈的", "我圈出", "圈出来的地方", "圈出的地方", "我画的圈", "红圈里", "红圈内", "圆圈里", "圆圈内"]
        if userLaserInsidePhrases.contains(where: { lower.contains($0) }) {
            let postCues = ["圈出", "框出", "下划线", "波浪线", "高亮"]
            // 除非句子里明确另含框出/下划线/高亮动作，否则按 laser_inside 处理
            let stripped = userLaserInsidePhrases.reduce(lower) { $0.replacingOccurrences(of: $1, with: "") }
            if !postCues.contains(where: { stripped.contains($0) }) {
                return false
            }
        }

        // 1) 强圈选/框选/划线/勾画/高亮/箭头指向动词（100% 针对屏幕既有内容）
        let directAnnotationCues = [
            "圈出", "圈一下", "圈起来", "圈住", "圈一圈", "用红圈", "画个圈把", "画圈把", "画圈标",
            "框出", "框一下", "框起来", "框住", "用方框", "用红框",
            "划出", "划一下", "划起来", "划重点", "划掉", "删除线",
            "下划线", "波浪线", "画条线标",
            "勾出", "勾一下", "勾起来", "打勾", "打个勾",
            "高亮", "用荧光笔",
            "指出", "指一下", "指出来", "箭头指", "用箭头标",
            "circle the ", "underline ", "highlight ", "box the "
        ]
        if directAnnotationCues.contains(where: { lower.contains($0) }) {
            return true
        }

        // 2) 「标出 / 标一下 / 标注」：严格区分「在页面上画一个椭圆 / 在页面空白处画双曲线」（新建图元，须避让原图并记录 RecentAIFigureMemory）
        //    与「把页面上的椭圆方程标出来」（标注已有内容）；严禁单字匹配（「标」误中「标准」、「指」误中「指数」）。
        let blankNewCreationCues = ["空白处", "空白区", "空白地方", "空白的地方", "空白位置", "空白里"]
        let newFigureCreationCues = [
            "画一个", "画个", "画一条", "画条", "画一幅", "画幅", "画张", "绘制", "新建", "作一个",
            "画双曲线", "画椭圆", "画抛物线", "画函数", "画坐标系", "画圆", "写个", "写一个"
        ]
        if blankNewCreationCues.contains(where: { lower.contains($0) }) || newFigureCreationCues.contains(where: { lower.contains($0) }) {
            return false
        }

        let existingPageAnchors = [
            "页面", "课件", "屏幕", "文中", "题干", "题目", "原文", "原式",
            "这个公式", "这条公式", "那个公式", "这个方程", "这条方程", "标准方程", "椭圆方程", "椭圆公式",
            "双曲线方程", "双曲线公式", "抛物线方程", "抛物线公式", "第一定义", "第二定义", "红线", "提示框"
        ]
        let multiCharMarkCues = [
            "标出", "标一下", "标起来", "标记出", "标注出", "标注一下", "把公式标", "把方程标",
            "圈在", "框在", "划在", "勾在", "高亮一下"
        ]
        if multiCharMarkCues.contains(where: { lower.contains($0) }) {
            return true
        }
        if existingPageAnchors.contains(where: { lower.contains($0) }),
           ["把公式圈", "把方程圈", "把标题圈", "给公式画", "给方程画", "在公式上", "在方程上", "在原文上", "在原式上"].contains(where: { lower.contains($0) }) {
            return true
        }

        return false
    }

    /// 判断口述是否明确要求在课件原有图形、公式、文字或刚画图形上直接标注（允许叠画而不触发 `avoidRects` 避让推开）。
    public static func hasExplicitOverlayVoiceIntent(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if hasExistingContentAnnotationVoiceIntent(raw) {
            return true
        }
        let keywords = [
            "原图上", "在图上", "图上标", "图上画", "原有图", "原来的图", "左图上", "右图上",
            "配图上", "直接标在", "直接在图", "在椭圆上", "在圆上", "在三角形上", "在图像上",
            "在曲线上", "在双曲线上", "在抛物线上", "在坐标系上", "在这张图上", "在这个图上",
            "在刚才的图上", "在刚画的图上", "把原图", "给它画", "给它标", "给这个图",
            "在公式上", "公式上标", "在方程上", "在原文上", "原文上", "原式上"
        ]
        return keywords.contains { raw.contains($0) }
    }

    /// 判断用户是否在追问对上一图形补画坐标轴（如「坐标轴呢？」「把坐标轴补上」「加上坐标轴」「少画了坐标轴」）。
    public static func isAxesSupplementVoiceIntent(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        let disallowNewElsewhere = ["换一个", "另画", "旁边画", "左边画", "右边画", "重新画", "再画一个新"]
        if disallowNewElsewhere.contains(where: { lower.contains($0) }) {
            return false
        }
        let axisKeywords = ["坐标轴", "坐标系", "x轴", "y轴", "横轴", "纵轴", "轴呢", "把轴", "加轴", "补轴"]
        guard axisKeywords.contains(where: { lower.contains($0) }) else {
            return false
        }
        // 若用户同时要求画一条全新曲线且未说补/加，视为新建带轴图像而非纯补坐标轴
        let supplementCues = [
            "补上", "补画", "补一下", "补充", "添上", "加上", "加个", "加一下", "画上",
            "呢", "少画", "漏画", "没画", "没有画", "没有坐标", "忘了画", "忘画",
            "给它", "给这个", "给刚才", "也画", "也加", "再画", "再加", "画出来", "画个坐标轴", "画一个坐标轴"
        ]
        let newCurveWords = ["双曲线", "椭圆", "抛物线", "正弦", "余弦", "sin", "cos"]
        let mentionsNewCurve = newCurveWords.contains { lower.contains($0) }
        if mentionsNewCurve {
            // 例如「给刚才的双曲线补上坐标轴」仍属于补坐标轴
            let explicitBackRef = ["补", "加", "呢", "少画", "漏画", "没画", "给它", "给刚才", "给这个", "刚才的", "上面的"]
            return explicitBackRef.contains { lower.contains($0) }
        }
        return supplementCues.contains { lower.contains($0) } || raw.count <= 10
    }

    /// 判断用户口述是否在追问对上一轮 AI 所画图形进行原位补全/叠加（补坐标轴、加渐近线、标焦点、画准线/切线/顶点/标注等）。
    public static func hasFigureSupplementVoiceIntent(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if !PolygonCircleConstruction.requested(in: raw).isEmpty { return true }
        if isAxesSupplementVoiceIntent(raw) {
            return true
        }
        let lower = raw.lowercased()
        let disallowNewElsewhere = ["换一个", "另画", "旁边画", "左边画", "右边画", "重新画", "再画一个新"]
        if disallowNewElsewhere.contains(where: { lower.contains($0) }) {
            return false
        }
        let figurePartNouns = [
            "坐标轴", "坐标系", "x轴", "y轴", "横轴", "纵轴", "原点",
            "渐近线", "焦点", "准线", "切线", "法线", "通径", "对称轴",
            "顶点", "实轴", "虚轴", "长轴", "短轴", "焦距", "刻度", "标注", "标签", "箭头"
        ]
        guard figurePartNouns.contains(where: { lower.contains($0) }) else {
            return false
        }
        let supplementCues = [
            "补上", "补画", "补一下", "补充", "添上", "加上", "加个", "加一下", "画上",
            "标上", "标出", "标一下", "标注", "呢", "少画", "漏画", "没画", "没有",
            "忘了", "忘画", "给它", "给这个", "给刚才", "在这", "上面", "顺便", "也画", "也标", "再画", "再标"
        ]
        return supplementCues.contains { lower.contains($0) } || raw.count <= 12
    }

    /// 综合语音意图、上一 AI 图形包围盒与当前活跃激光圈位置，判断是否应原位补全上一 AI 图形。
    public static func shouldSupplementRecentFigure(
        utterance: String?,
        recentFigureBounds: CGRect?,
        activeLaserBox: CGRect?
    ) -> Bool {
        guard let fig = recentFigureBounds, !fig.isNull, !fig.isEmpty else {
            return false
        }
        guard hasFigureSupplementVoiceIntent(utterance) else {
            return false
        }
        // 若用户刚在远离上一图形的另一处画了新激光圈，优先尊重用户新圈位置，不强行拉回旧图
        if let laser = activeLaserBox, !laser.isNull, !laser.isEmpty {
            let nearFig = fig.insetBy(dx: -70, dy: -70).intersects(laser)
            if !nearFig {
                return false
            }
        }
        return true
    }

    /// 评估视口矩形内部在原始纯画面 `CGImage` 中的非背景像素占用率（0~1，自动适应白底/米纸/深色底，忽略极淡网格线）。
    public static func estimatePixelNonBlankRatio(
        in rectInViewport: CGRect,
        viewportBounds: CGRect,
        cgImage: CGImage
    ) -> CGFloat {
        guard viewportBounds.width > 10, viewportBounds.height > 10,
              rectInViewport.width >= 12, rectInViewport.height >= 12,
              cgImage.width >= 8, cgImage.height >= 8 else {
            return 0
        }

        // 1) 采样全图 16x16 缩略图估算页面底色（中位数 RGB），兼容白底、米色纸与深色模式
        let bgSize = 16
        var bgPixels = [UInt8](repeating: 255, count: bgSize * bgSize * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let bgCtx = CGContext(
            data: &bgPixels,
            width: bgSize,
            height: bgSize,
            bitsPerComponent: 8,
            bytesPerRow: bgSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return 0 }
        bgCtx.interpolationQuality = .low
        bgCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: bgSize, height: bgSize))

        var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
        rs.reserveCapacity(bgSize * bgSize)
        gs.reserveCapacity(bgSize * bgSize)
        bs.reserveCapacity(bgSize * bgSize)
        for i in stride(from: 0, to: bgPixels.count, by: 4) {
            rs.append(bgPixels[i])
            gs.append(bgPixels[i + 1])
            bs.append(bgPixels[i + 2])
        }
        rs.sort(); gs.sort(); bs.sort()
        let mid = rs.count / 2
        let bgR = Int(rs[mid]), bgG = Int(gs[mid]), bgB = Int(bs[mid])

        // 2) 向内微缩 12% 避开圈选边沿，将目标区域采样到 32x32 计算非背景像素比例
        let inner = rectInViewport.insetBy(
            dx: min(14, rectInViewport.width * 0.12),
            dy: min(14, rectInViewport.height * 0.12)
        ).intersection(viewportBounds)
        guard !inner.isNull, inner.width >= 6, inner.height >= 6 else { return 0 }

        let sx = CGFloat(cgImage.width) / viewportBounds.width
        let sy = CGFloat(cgImage.height) / viewportBounds.height
        let cropRect = CGRect(
            x: max(0, (inner.minX - viewportBounds.minX) * sx),
            y: max(0, (inner.minY - viewportBounds.minY) * sy),
            width: max(2, inner.width * sx),
            height: max(2, inner.height * sy)
        ).intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        guard !cropRect.isNull, cropRect.width >= 2, cropRect.height >= 2,
              let cropped = cgImage.cropping(to: cropRect) else {
            return 0
        }

        let patchSize = 32
        var patchPixels = [UInt8](repeating: 255, count: patchSize * patchSize * 4)
        guard let patchCtx = CGContext(
            data: &patchPixels,
            width: patchSize,
            height: patchSize,
            bitsPerComponent: 8,
            bytesPerRow: patchSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return 0 }
        patchCtx.interpolationQuality = .medium
        patchCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: patchSize, height: patchSize))

        var nonBlank = 0
        let total = patchSize * patchSize
        for i in stride(from: 0, to: patchPixels.count, by: 4) {
            let dr = abs(Int(patchPixels[i]) - bgR)
            let dg = abs(Int(patchPixels[i + 1]) - bgG)
            let db = abs(Int(patchPixels[i + 2]) - bgB)
            let maxDelta = max(dr, max(dg, db))
            let sumDelta = dr + dg + db
            // 淡灰背景网格线通常 maxDelta <= 18，真实文字/曲线/图标/按钮显著高于此阈值
            if maxDelta >= 28 || sumDelta >= 54 {
                nonBlank += 1
            }
        }
        return CGFloat(nonBlank) / CGFloat(total)
    }

    /// 用 16x12 微网格计算矩形内部被 `occupiedRects` 覆盖的去重占比（0~1）。
    public static func occupiedCoverageRatio(
        inside rect: CGRect,
        occupiedRects: [CGRect]
    ) -> CGFloat {
        guard !rect.isNull, rect.width >= 4, rect.height >= 4, !occupiedRects.isEmpty else {
            return 0
        }
        let inner = rect.insetBy(
            dx: min(8, rect.width * 0.08),
            dy: min(8, rect.height * 0.08)
        )
        let probe = (inner.width >= 4 && inner.height >= 4) ? inner : rect
        let intersecting = occupiedRects.filter { !$0.isNull && !$0.isEmpty && $0.intersects(probe) }
        guard !intersecting.isEmpty else { return 0 }

        let cols = 16, rows = 12
        var hit = 0
        for r in 0..<rows {
            let py = probe.minY + (CGFloat(r) + 0.5) / CGFloat(rows) * probe.height
            for c in 0..<cols {
                let px = probe.minX + (CGFloat(c) + 0.5) / CGFloat(cols) * probe.width
                let pt = CGPoint(x: px, y: py)
                if intersecting.contains(where: { $0.contains(pt) }) {
                    hit += 1
                }
            }
        }
        return CGFloat(hit) / CGFloat(cols * rows)
    }

    /// 综合激光手势形状、DOM/笔迹占用率、图像像素占用率与语音意图，决策落笔策略（`laser_inside` 或圈外避让区）。
    public static func resolve(
        gestureKind: RealtimeLaserContextMetadata.GestureKind,
        rawLaserBox: CGRect,
        viewportBounds: CGRect,
        safeBounds: CGRect? = nil,
        occupiedRects: [CGRect] = [],
        pixelNonBlankRatio: CGFloat? = nil,
        utteranceHint: String? = nil
    ) -> LaserZoneResolution {
        let safe = (safeBounds?.intersection(viewportBounds)).flatMap {
            (!$0.isNull && $0.width >= 80 && $0.height >= 60) ? $0 : nil
        } ?? StrokeSynthesisAnchorContext.defaultSafeBounds(in: viewportBounds)

        let overlapRatio = occupiedCoverageRatio(inside: rawLaserBox, occupiedRects: occupiedRects)
        let pixelRatio = pixelNonBlankRatio
        let hasInsideIntent = hasInsideLaserVoiceIntent(utteranceHint)

        let isLargeEnoughForInside = rawLaserBox.width >= 80 && rawLaserBox.height >= 42
        let isPredominantlyBlank = overlapRatio <= 0.18 && (pixelRatio ?? 0) <= 0.08
        let isAcceptableWithIntent = overlapRatio <= 0.34 && (pixelRatio ?? 0) <= 0.14

        // 1) 用户圈出大片空白区（或明说「写在这里/圈里」且圈内较空）-> 严格落位在激光圈内部 `laser_inside`
        if ((gestureKind == .circle || gestureKind == .freehand) && isLargeEnoughForInside && isPredominantlyBlank)
            || (hasInsideIntent && isLargeEnoughForInside && isAcceptableWithIntent) {
            // 圆形/椭圆激光轨迹的四角内收（内接矩形边距 ≈ 14.5%），避免左上角起笔压到红圈弧线
            let insetX: CGFloat
            let insetY: CGFloat
            if gestureKind == .circle && rawLaserBox.width >= 140 && rawLaserBox.height >= 80 {
                insetX = min(56, max(14, rawLaserBox.width * 0.145))
                insetY = min(40, max(12, rawLaserBox.height * 0.15))
            } else {
                insetX = min(24, max(10, rawLaserBox.width * 0.10))
                insetY = min(20, max(8, rawLaserBox.height * 0.12))
            }
            var insideZone = rawLaserBox.insetBy(dx: insetX, dy: insetY)
            if insideZone.width < 60 || insideZone.height < 28 {
                insideZone = rawLaserBox.insetBy(dx: 6, dy: 6)
            }
            let clamped = clampZone(insideZone, inside: safe, preserveOriginIfPossible: true)
            return LaserZoneResolution(
                isBlankTarget: true,
                recommendedAnchorMode: .laserInside,
                suggestedWriteZone: clamped,
                rectOverlapRatio: overlapRatio,
                pixelNonBlankRatio: pixelRatio
            )
        }

        // 2) 用户在纯空白处点指并明说「写在这里」-> 从点指处向右下展开安全空白区
        if gestureKind == .point && isPredominantlyBlank && hasInsideIntent {
            let startX = min(max(rawLaserBox.midX, safe.minX + 6), max(safe.minX + 6, safe.maxX - 180))
            let startY = min(max(rawLaserBox.midY - 14, safe.minY + 6), max(safe.minY + 6, safe.maxY - 90))
            let zone = CGRect(
                x: startX,
                y: startY,
                width: min(360, max(160, safe.maxX - startX)),
                height: min(180, max(80, safe.maxY - startY))
            )
            return LaserZoneResolution(
                isBlankTarget: true,
                recommendedAnchorMode: .laserInside,
                suggestedWriteZone: zone,
                rectOverlapRatio: overlapRatio,
                pixelNonBlankRatio: pixelRatio
            )
        }

        // 3) 圈住的是已有密集文字/公式/配图：按右 -> 下 -> 上 -> 左探测避开占用区且不超 safeBounds 的最佳圈外空白区
        let gap: CGFloat = 18
        let paddedBox = rawLaserBox
            .insetBy(dx: -max(12, rawLaserBox.width < 32 ? 20 : 12), dy: -max(12, rawLaserBox.height < 32 ? 20 : 12))
            .intersection(viewportBounds)
        let box = paddedBox.isEmpty ? rawLaserBox : paddedBox

        var candidates: [(mode: RealtimeAnchorMode, rect: CGRect, priority: CGFloat)] = []

        let rightAvail = safe.maxX - (box.maxX + gap)
        if rightAvail >= 130 {
            let y = min(max(box.minY, safe.minY), max(safe.minY, safe.maxY - 120))
            let h = min(max(box.height, 120), safe.maxY - y)
            if h >= 64 {
                candidates.append((.laserRight, CGRect(x: box.maxX + gap, y: y, width: min(rightAvail, 360), height: h), 1.0))
            }
        }
        let belowAvail = safe.maxY - (box.maxY + gap)
        if belowAvail >= 84 {
            let x = min(max(box.minX, safe.minX), max(safe.minX, safe.maxX - 200))
            let w = min(max(box.width, 280), safe.maxX - x)
            if w >= 130 {
                candidates.append((.laserBelow, CGRect(x: x, y: box.maxY + gap, width: w, height: min(belowAvail, 200)), 0.92))
            }
        }
        let aboveAvail = (box.minY - gap) - safe.minY
        if aboveAvail >= 84 {
            let x = min(max(box.minX, safe.minX), max(safe.minX, safe.maxX - 200))
            let w = min(max(box.width, 280), safe.maxX - x)
            let h = min(aboveAvail, 180)
            if w >= 130 {
                candidates.append((.laserAbove, CGRect(x: x, y: box.minY - gap - h, width: w, height: h), 0.85))
            }
        }
        let leftAvail = (box.minX - gap) - safe.minX
        if leftAvail >= 130 {
            let w = min(leftAvail, 320)
            let x = max(safe.minX, box.minX - gap - w)
            let y = min(max(box.minY, safe.minY), max(safe.minY, safe.maxY - 120))
            let h = min(max(box.height, 120), safe.maxY - y)
            if h >= 64 {
                candidates.append((.viewport, CGRect(x: x, y: y, width: w, height: h), 0.78))
            }
        }

        if let best = candidates.max(by: { lhs, rhs in
            let lOv = occupiedCoverageRatio(inside: lhs.rect, occupiedRects: occupiedRects)
            let rOv = occupiedCoverageRatio(inside: rhs.rect, occupiedRects: occupiedRects)
            let lScore = lhs.priority * 100 - lOv * 260 + min(lhs.rect.width * lhs.rect.height, 60_000) / 3000
            let rScore = rhs.priority * 100 - rOv * 260 + min(rhs.rect.width * rhs.rect.height, 60_000) / 3000
            return lScore < rScore
        }) {
            return LaserZoneResolution(
                isBlankTarget: false,
                recommendedAnchorMode: best.mode,
                suggestedWriteZone: best.rect,
                rectOverlapRatio: overlapRatio,
                pixelNonBlankRatio: pixelRatio
            )
        }

        // 兜底：若四周均拥挤，在安全可视区中找一个尽量不挡底部按钮的区域
        let fallback = CGRect(
            x: safe.minX,
            y: safe.minY,
            width: min(320, safe.width),
            height: min(140, safe.height)
        )
        return LaserZoneResolution(
            isBlankTarget: false,
            recommendedAnchorMode: .viewport,
            suggestedWriteZone: fallback,
            rectOverlapRatio: overlapRatio,
            pixelNonBlankRatio: pixelRatio
        )
    }

    private static func clampZone(_ rect: CGRect, inside safe: CGRect, preserveOriginIfPossible: Bool) -> CGRect {
        let inter = rect.intersection(safe)
        if !inter.isNull, inter.width >= 60, inter.height >= 28 {
            return inter
        }
        let w = min(max(rect.width, 60), safe.width)
        let h = min(max(rect.height, 28), safe.height)
        let x = preserveOriginIfPossible
            ? min(max(rect.minX, safe.minX), max(safe.minX, safe.maxX - w))
            : safe.minX
        let y = preserveOriginIfPossible
            ? min(max(rect.minY, safe.minY), max(safe.minY, safe.maxY - h))
            : safe.minY
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

// MARK: - 轮次级连贯排布与成组几何避让协调器（纯值类型状态机，跨平台可单测）

/// 管理单轮对话与连续激光书写中的两类核心空间约束：
/// 1. 同一轮成组几何图元（椭圆 + 焦点 + 通径弦 + 邻近短标签）共享同一个刚体平移偏移，整体避开既有配图/正文，绝不拆散；
/// 2. 同一轮/同一激光会话的连续 `write_ink` 维护连续换行游标，保持在同目标区内排布且严防掉到底部导航按钮带。
public struct RealtimeTurnLayoutCoordinator: Sendable {
    public struct WriteFlowCursor: Equatable, Sendable {
        public var sceneKey: String
        public var targetZone: CGRect
        public var nextOrigin: CGPoint
        public var laserBoxSignature: CGRect?
        public var isLaserInside: Bool
    }

    public struct ActiveGeometryGroup: Equatable, Sendable {
        public var sceneKey: String
        public var rawUnionRect: CGRect
        public var appliedShift: CGPoint
        public var shiftedUnionRect: CGRect
        public var appliedScale: CGFloat
        public var scalePivot: CGPoint
        public var isLaserInsideGroup: Bool
        public var isSupplementGroup: Bool

        public init(
            sceneKey: String,
            rawUnionRect: CGRect,
            appliedShift: CGPoint,
            shiftedUnionRect: CGRect,
            appliedScale: CGFloat = 1.0,
            scalePivot: CGPoint = .zero,
            isLaserInsideGroup: Bool = false,
            isSupplementGroup: Bool = false
        ) {
            self.sceneKey = sceneKey
            self.rawUnionRect = rawUnionRect
            self.appliedShift = appliedShift
            self.shiftedUnionRect = shiftedUnionRect
            self.appliedScale = appliedScale
            self.scalePivot = scalePivot
            self.isLaserInsideGroup = isLaserInsideGroup
            self.isSupplementGroup = isSupplementGroup
        }
    }

    public private(set) var writeCursor: WriteFlowCursor?
    public private(set) var activeGeometryGroup: ActiveGeometryGroup?
    public private(set) var currentTurnUtterance: String = ""
    public private(set) var currentTurnID: Int = 0
    public private(set) var lastWriteOutcome: WriteInkPlacementOutcome?
    private var recentFigureByScene: [String: RecentAIFigureMemory] = [:]
    private var recentFigureTurnIDByScene: [String: Int] = [:]
    /// 当前轮开启时从上一轮冻结快照下来的目标图形记忆（严禁同轮内第 1 笔误触发同轮第 2 笔的跨轮补全逻辑，并保证同轮多笔补全共用同一基准中心）。
    private var previousTurnFigureSnapshot: RecentAIFigureMemory?
    /// 本轮已输出过的原始直线段端点对（视口坐标），用于拦截模型在画三角形/多边形后重复叠画完全重合的边。
    private var emittedRawSegments: [(CGPoint, CGPoint)] = []

    public init() {}

    /// 查询指定场景最近一轮 AI 所画图形的精确包围盒记忆（供下一轮视觉帧上下文注入 `last_ai_figure_box_1000`）。
    public func recentAIFigure(for sceneKey: String) -> RecentAIFigureMemory? {
        recentFigureByScene[sceneKey]
    }

    /// 查询「上一轮（非当前轮）」冻结的目标图形记忆（专供当前轮判断跨轮原位补全，绝不误把本轮第 1 笔当成上一轮图形）。
    public func previousTurnFigure(for sceneKey: String) -> RecentAIFigureMemory? {
        if let snap = previousTurnFigureSnapshot, snap.sceneKey == sceneKey {
            return snap
        }
        if let mem = recentFigureByScene[sceneKey],
           let recordedTurn = recentFigureTurnIDByScene[sceneKey],
           recordedTurn != currentTurnID {
            return mem
        }
        return nil
    }

    /// 清除指定场景的最近 AI 图形记忆（如执行 `erase_ink(scope="last")` 后调用）。
    public mutating func clearRecentFigure(for sceneKey: String) {
        recentFigureByScene.removeValue(forKey: sceneKey)
        recentFigureTurnIDByScene.removeValue(forKey: sceneKey)
        if previousTurnFigureSnapshot?.sceneKey == sceneKey {
            previousTurnFigureSnapshot = nil
        }
    }

    /// 开启新一轮用户口述：重置本轮几何成组状态并冻结上一轮图形快照（供本轮跨轮原位补全使用）；
    /// 若激光圈未变化则保留同一激光会话内的连续书写游标。
    public mutating func beginTurn(
        utterance: String,
        sceneKey: String,
        activeLaserBox: CGRect?
    ) {
        currentTurnID += 1
        currentTurnUtterance = utterance
        activeGeometryGroup = nil
        previousTurnFigureSnapshot = recentFigureByScene[sceneKey]
        emittedRawSegments.removeAll(keepingCapacity: true)

        if let cursor = writeCursor {
            let sameScene = cursor.sceneKey == sceneKey
            let sameLaser: Bool
            if let curLaser = activeLaserBox, let prevLaser = cursor.laserBoxSignature {
                sameLaser = abs(curLaser.minX - prevLaser.minX) < 12
                    && abs(curLaser.minY - prevLaser.minY) < 12
                    && abs(curLaser.width - prevLaser.width) < 16
                    && abs(curLaser.height - prevLaser.height) < 16
            } else {
                sameLaser = false
            }
            if !(sameScene && sameLaser) {
                writeCursor = nil
            }
        }
    }

    public mutating func resetAll() {
        writeCursor = nil
        activeGeometryGroup = nil
        currentTurnUtterance = ""
        lastWriteOutcome = nil
        previousTurnFigureSnapshot = nil
        emittedRawSegments.removeAll()
        recentFigureByScene.removeAll()
        recentFigureTurnIDByScene.removeAll()
    }

    private func isDuplicateRawSegment(_ a: CGPoint, _ b: CGPoint, tolerance: CGFloat = 6.0) -> Bool {
        emittedRawSegments.contains { prevA, prevB in
            let forward = hypot(a.x - prevA.x, a.y - prevA.y) <= tolerance
                && hypot(b.x - prevB.x, b.y - prevB.y) <= tolerance
            let backward = hypot(a.x - prevB.x, a.y - prevB.y) <= tolerance
                && hypot(b.x - prevA.x, b.y - prevA.y) <= tolerance
            return forward || backward
        }
    }

    private mutating func recordEmittedRawSegments(for action: RealtimeCanvasAction, in viewport: CGRect) {
        switch action {
        case .drawShape(let cmd):
            let pts = cmd.points.map { $0.toPoint(in: viewport) }
            switch cmd.kind {
            case .line where pts.count >= 2:
                emittedRawSegments.append((pts[0], pts[1]))
            case .rect:
                let corners = StrokeSynthesizer.resolvedRectCorners(for: cmd, in: viewport)
                if corners.count >= 3 {
                    for i in corners.indices {
                        emittedRawSegments.append((corners[i], corners[(i + 1) % corners.count]))
                    }
                }
            case .polygon:
                let corners = StrokeSynthesizer.resolvedPolygonCorners(for: cmd, in: viewport)
                if corners.count >= 3 {
                    for i in corners.indices {
                        emittedRawSegments.append((corners[i], corners[(i + 1) % corners.count]))
                    }
                }
            default:
                break
            }
        case .drawPolyline(let cmd):
            let pts = cmd.points.map { $0.toPoint(in: viewport) }
            if pts.count == 2 {
                emittedRawSegments.append((pts[0], pts[1]))
            } else if pts.count >= 4 {
                let classified = StrokeSynthesizer.classifyPolylineForRendering(pts, tool: cmd.tool)
                if classified.mode == .closedPolygon && classified.corners.count >= 3 {
                    for i in classified.corners.indices {
                        emittedRawSegments.append((classified.corners[i], classified.corners[(i + 1) % classified.corners.count]))
                    }
                }
            }
        default:
            break
        }
        if emittedRawSegments.count > 96 {
            emittedRawSegments.removeFirst(emittedRawSegments.count - 96)
        }
    }

    private mutating func recordRecentFigure(
        sceneKey: String,
        placedRect rawPlacedRect: CGRect,
        viewportBounds: CGRect,
        action: RealtimeCanvasAction,
        isSupplement: Bool
    ) {
        guard !rawPlacedRect.isNull else { return }
        let placedRect = StrokeSynthesizer.nonEmptyGeometryRect(rawPlacedRect)
        guard !placedRect.isEmpty else { return }
        let kind = Self.inferFigureKind(action: action, utterance: currentTurnUtterance)
        if var existing = recentFigureByScene[sceneKey],
           (recentFigureTurnIDByScene[sceneKey] == currentTurnID || isSupplement) {
            existing.boundsInViewport = existing.boundsInViewport.union(placedRect)
            existing.viewportBounds = viewportBounds
            if !existing.constituentRects.contains(placedRect) {
                existing.constituentRects.append(placedRect)
                if existing.constituentRects.count > 24 {
                    existing.constituentRects.removeFirst(existing.constituentRects.count - 24)
                }
            }
            if !isSupplement && existing.figureKind == "draw_polyline" && kind != "draw_polyline" {
                existing.figureKind = kind
            }
            existing.updatedAt = Date()
            recentFigureByScene[sceneKey] = existing
        } else {
            recentFigureByScene[sceneKey] = RecentAIFigureMemory(
                sceneKey: sceneKey,
                boundsInViewport: placedRect,
                viewportBounds: viewportBounds,
                figureKind: kind,
                constituentRects: [placedRect]
            )
            recentFigureTurnIDByScene[sceneKey] = currentTurnID
        }
    }

    private static func inferFigureKind(action: RealtimeCanvasAction, utterance: String) -> String {
        switch action {
        case .drawAxesPlot(let cmd):
            if let conic = cmd.conics.first { return conic.kind.rawValue }
            return cmd.curves.isEmpty ? "axes" : "axes_plot"
        case .drawShape(let cmd):
            return cmd.kind.rawValue
        case .drawPolyline:
            if utterance.contains("双曲线") { return "hyperbola" }
            if utterance.contains("椭圆") { return "ellipse" }
            if utterance.contains("抛物线") { return "parabola" }
            return "draw_polyline"
        default:
            return action.toolName
        }
    }

    /// 逐条合成并应用轮次级成组避让、激光圈内居中适配、关联主体就近原则、跨轮原位补全与连续换行游标，返回最终视口坐标系下的 `[SynthesizedStroke]`。
    public mutating func synthesizeNext(
        action: RealtimeCanvasAction,
        baseContext: StrokeSynthesisAnchorContext,
        sceneKey: String,
        externalGlyphProvider: StrokeSynthesizer.ExternalGlyphProvider? = nil
    ) -> [SynthesizedStroke] {
        synthesizeNextWithOutcome(
            action: action,
            baseContext: baseContext,
            sceneKey: sceneKey,
            externalGlyphProvider: externalGlyphProvider
        ).strokes
    }

    /// 逐条合成并同步返回 `write_ink` 落位结果（含是否拥挤需自动贴便签兜底及推荐便签位置尺寸）。
    public mutating func synthesizeNextWithOutcome(
        action: RealtimeCanvasAction,
        baseContext: StrokeSynthesisAnchorContext,
        sceneKey: String,
        externalGlyphProvider: StrokeSynthesizer.ExternalGlyphProvider? = nil
    ) -> (strokes: [SynthesizedStroke], writeOutcome: WriteInkPlacementOutcome?) {
        lastWriteOutcome = nil
        var ctx = baseContext
        if action.requestsExactPlacement {
            ctx.allowOverlayOnExistingContent = true
            ctx.layoutDirective = nil
            ctx.laserPreferredAnchorMode = nil
            ctx.laserBoxInViewport = nil
            ctx.isSupplementingRecentFigure = false
            ctx.safeContentBounds = ctx.canvasClipBounds ?? ctx.viewportBounds
            ctx.canvasClipBounds = ctx.safeContentBounds
            if case .writeInk(let cmd) = action {
                // 独立文字不使用段落游标，也不覆盖上一张图的记忆。
                let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
                    cmd, context: ctx, externalGlyphProvider: externalGlyphProvider)
                lastWriteOutcome = outcome
                return (outcome.strokes, outcome)
            }
            let strokes = StrokeSynthesizer.synthesize(action: action, context: ctx, externalGlyphProvider: externalGlyphProvider)
            let bounds = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !bounds.isNull {
                recordEmittedRawSegments(for: action, in: ctx.viewportBounds)
                recordRecentFigure(sceneKey: sceneKey, placedRect: bounds, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
            }
            return (strokes, nil)
        }
        if !ctx.allowOverlayOnExistingContent && LaserWriteZoneResolver.hasExplicitOverlayVoiceIntent(currentTurnUtterance) {
            ctx.allowOverlayOnExistingContent = true
        }

        // 仅当存在「上一轮」冻结的 AI 图形记忆时才启用跨轮原位补全（严禁同轮内第 1 笔误把第 2 笔当成跨轮补全拆散同组几何）
        let prevTurnFigure: RecentAIFigureMemory? = {
            if let snap = previousTurnFigureSnapshot, snap.sceneKey == sceneKey {
                return snap
            }
            if let mem = recentFigureByScene[sceneKey],
               let recordedTurn = recentFigureTurnIDByScene[sceneKey],
               recordedTurn != currentTurnID {
                return mem
            }
            return nil
        }()
        if ctx.recentAIFigureBounds == nil, let mem = prevTurnFigure {
            ctx.recentAIFigureBounds = mem.boundsInViewport
            ctx.recentAIFigureConstituentRects = mem.constituentRects
        }
        let hasPrevTurnTarget = (prevTurnFigure != nil) || (baseContext.recentAIFigureBounds != nil)
        let isSupplement = hasPrevTurnTarget && (
            ctx.isSupplementingRecentFigure
            || LaserWriteZoneResolver.shouldSupplementRecentFigure(
                utterance: currentTurnUtterance,
                recentFigureBounds: ctx.recentAIFigureBounds,
                activeLaserBox: ctx.laserBoxInViewport
            )
        )
        let isAxesSupplement = isSupplement && (
            ctx.isAxesSupplementIntent
            || LaserWriteZoneResolver.isAxesSupplementVoiceIntent(currentTurnUtterance)
        )
        if isSupplement {
            ctx.isSupplementingRecentFigure = true
            ctx.isAxesSupplementIntent = isAxesSupplement
            if let figRect = ctx.recentAIFigureBounds {
                let exempt = figRect.insetBy(dx: -24, dy: -24)
                let parts = ctx.recentAIFigureConstituentRects
                ctx.avoidRects = ctx.avoidRects.filter { r in
                    !exempt.intersects(r) && !parts.contains(r)
                }
            }
        }

        // 若本轮已有成组图形落笔，后续非标签文字须避开刚画好的图形
        let groupAvoid: [CGRect] = (activeGeometryGroup?.sceneKey == sceneKey)
            ? [activeGeometryGroup!.shiftedUnionRect]
            : []

        var effectiveAction = action
        var hasExplicitAnnotationTarget = false
        let explicitExistingVoiceAnnotation = LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent(currentTurnUtterance)
        let activeDirective = ctx.layoutDirective

        // 视觉排版导演 AI 指定 overlayTarget 时：原位精准叠加，绝不走 avoidRects 踢走
        if let dir = activeDirective, dir.placementMode == .overlayTarget {
            ctx.allowOverlayOnExistingContent = true
            switch effectiveAction {
            case .drawShape(var shapeCmd):
                if shapeCmd.targetLandmarkID == nil, let lmID = dir.overlayTargetLandmarkID {
                    shapeCmd.targetLandmarkID = lmID
                    shapeCmd.annotateExisting = true
                    effectiveAction = .drawShape(shapeCmd)
                } else if shapeCmd.targetLandmarkID == nil, let overlayRect = dir.overlayRect(in: ctx.viewportBounds) {
                    shapeCmd = PageLandmarkResolver.fitShape(
                        shapeCmd,
                        around: overlayRect,
                        utterance: currentTurnUtterance,
                        context: ctx
                    )
                    effectiveAction = .drawShape(shapeCmd)
                    hasExplicitAnnotationTarget = true
                }
            case .drawPolyline(var polyCmd):
                if polyCmd.targetLandmarkID == nil, let lmID = dir.overlayTargetLandmarkID {
                    polyCmd.targetLandmarkID = lmID
                    polyCmd.annotateExisting = true
                    effectiveAction = .drawPolyline(polyCmd)
                } else if dir.overlayRect(in: ctx.viewportBounds) != nil {
                    polyCmd.annotateExisting = true
                    effectiveAction = .drawPolyline(polyCmd)
                    hasExplicitAnnotationTarget = true
                }
            case .writeInk(var writeCmd):
                if writeCmd.targetLandmarkID == nil, let lmID = dir.overlayTargetLandmarkID {
                    writeCmd.targetLandmarkID = lmID
                    writeCmd.annotateExisting = true
                    effectiveAction = .writeInk(writeCmd)
                } else if dir.overlayRect(in: ctx.viewportBounds) != nil {
                    writeCmd.annotateExisting = true
                    effectiveAction = .writeInk(writeCmd)
                }
            default:
                break
            }
        }

        switch effectiveAction {
        case .drawShape(let shapeCmd):
            let hasExplicitFields = shapeCmd.targetLandmarkID != nil || shapeCmd.targetText != nil || shapeCmd.annotateExisting
            if !hasExplicitAnnotationTarget && !isSupplement && (ctx.laserPreferredAnchorMode != .laserInside || explicitExistingVoiceAnnotation || hasExplicitFields) {
                let adapted = PageLandmarkResolver.adaptShapeCommand(
                    shapeCmd,
                    utterance: currentTurnUtterance,
                    context: ctx
                )
                effectiveAction = .drawShape(adapted.command)
                if adapted.isAnnotation {
                    hasExplicitAnnotationTarget = true
                    ctx.allowOverlayOnExistingContent = true
                }
            }
        case .drawPolyline(let polyCmd):
            let hasExplicitFields = polyCmd.targetLandmarkID != nil || polyCmd.targetText != nil || polyCmd.annotateExisting
            if !hasExplicitAnnotationTarget && !isSupplement && (ctx.laserPreferredAnchorMode != .laserInside || explicitExistingVoiceAnnotation || hasExplicitFields) {
                let adapted = PageLandmarkResolver.adaptPolylineCommand(
                    polyCmd,
                    utterance: currentTurnUtterance,
                    context: ctx
                )
                effectiveAction = .drawPolyline(adapted.command)
                if adapted.isAnnotation {
                    hasExplicitAnnotationTarget = true
                    ctx.allowOverlayOnExistingContent = true
                }
            }
        case .writeInk(let writeCmd):
            if writeCmd.targetLandmarkID != nil || (writeCmd.targetText != nil && writeCmd.annotateExisting) {
                let adapted = PageLandmarkResolver.adaptWriteInkCommand(
                    writeCmd,
                    utterance: currentTurnUtterance,
                    context: ctx
                )
                effectiveAction = .writeInk(adapted.command)
                ctx = adapted.adjustedContext
            }
        default:
            break
        }

        // 解析关联主体参考框（仅在无导演 AI 明确空间指令时启用的几何兜底引力）
        let hasDirectorManagedRegion = activeDirective?.hasActivePlacement == true
        if !hasDirectorManagedRegion && !hasExplicitAnnotationTarget && !isSupplement && ctx.laserPreferredAnchorMode != .laserInside {
            if let proximityRect = PageLandmarkResolver.resolveSubjectProximityRect(
                utterance: currentTurnUtterance,
                action: effectiveAction,
                context: ctx
            ) {
                ctx.subjectProximityRect = proximityRect
            }
        }

        switch effectiveAction {
        case .drawShape, .drawPolyline:
            // 同轮重复线段去重：若模型在画完多边形或直线后又发出与已有边完全重合的直线段，直接跳过杜绝叠画
            if !hasExplicitAnnotationTarget {
                if case .drawShape(let lineCmd) = effectiveAction,
                   lineCmd.kind == .line,
                   lineCmd.label == nil,
                   lineCmd.points.count >= 2 {
                    let a = lineCmd.points[0].toPoint(in: ctx.viewportBounds)
                    let b = lineCmd.points[1].toPoint(in: ctx.viewportBounds)
                    if isDuplicateRawSegment(a, b) {
                        return ([], nil)
                    }
                } else if case .drawPolyline(let polyCmd) = effectiveAction,
                          polyCmd.tool != .highlighter,
                          !polyCmd.arrowEnd,
                          polyCmd.points.count == 2 {
                    let a = polyCmd.points[0].toPoint(in: ctx.viewportBounds)
                    let b = polyCmd.points[1].toPoint(in: ctx.viewportBounds)
                    if isDuplicateRawSegment(a, b) {
                        return ([], nil)
                    }
                }
            }

            var rawCtx = ctx
            rawCtx.avoidRects = []
            rawCtx.preferredBlankZones = []
            rawCtx.allowOverlayOnExistingContent = true
            rawCtx.groupTranslation = nil
            rawCtx.groupScale = 1.0
            rawCtx.groupScalePivot = .zero
            rawCtx.laserPreferredAnchorMode = nil
            rawCtx.isSupplementingRecentFigure = false
            rawCtx.isAxesSupplementIntent = false
            // 保留导演 AI 的 typography 样式（颜色/笔粗/笔刷），由外层统一控制位置变换
            if let typo = ctx.layoutDirective?.typography {
                rawCtx.layoutDirective = SpatialLayoutDirective(
                    placementMode: .none,
                    typography: typo
                )
            } else {
                rawCtx.layoutDirective = nil
            }
            let rawStrokes = StrokeSynthesizer.synthesize(
                action: effectiveAction,
                context: rawCtx,
                externalGlyphProvider: externalGlyphProvider
            )
            guard !rawStrokes.isEmpty else { return ([], nil) }
            let rawUnion = rawStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            guard !rawUnion.isNull else { return (rawStrokes, nil) }
            // 纯水平/垂直直线在 CoreGraphics 中 width==0 或 height==0，需扩充到非空最小包围盒避免避让求解器跳过
            let rawRect = StrokeSynthesizer.nonEmptyGeometryRect(rawUnion)
            recordEmittedRawSegments(for: effectiveAction, in: ctx.viewportBounds)

            let isHighlighterPolyline: Bool = {
                if case .drawPolyline(let poly) = effectiveAction, poly.tool == .highlighter { return true }
                return false
            }()
            let hardBounds = StrokeSynthesizer.hardClipGuardBounds(for: ctx)
            let safeBounds = ctx.effectiveSafeBounds

            // 0) 显式圈出/框出/下划线/指向页面已有元素：直接原位落笔（仅做视口边缘防裁切保护，绝不走 avoidRects 踢飞或误覆盖上一 AI 图形记忆）
            if hasExplicitAnnotationTarget {
                return (StrokeSynthesizer.clampStrokesToBoundsPublic(rawStrokes, bounds: hardBounds), nil)
            }

            // 1) 跨轮原位补全（例如首轮画了双曲线，第二轮用户问「坐标轴呢 / 补上坐标轴 / 加渐近线 / 标焦点」）：
            //    绝不把上一图形当障碍物推开；若模型给错坐标（如偏飞到屏幕正中），直接对齐/贴合到上一图形中心！
            if isSupplement, let figRect = ctx.recentAIFigureBounds, !isHighlighterPolyline {
                let axesFrame = StrokeSynthesizer.expandedAxesFrame(around: figRect, within: hardBounds)

                // 1a) 补画坐标轴且模型输出水平/垂直箭头或线段（draw_shape arrow/line）：直接精准穿过 figRect 中心并合理外扩
                if isAxesSupplement,
                   case .drawShape(var shapeCmd) = effectiveAction,
                   (shapeCmd.kind == .arrow || shapeCmd.kind == .line),
                   shapeCmd.points.count >= 2 {
                    let p0 = shapeCmd.points[0].toPoint(in: ctx.viewportBounds)
                    let p1 = shapeCmd.points[1].toPoint(in: ctx.viewportBounds)
                    let dxRaw = abs(p1.x - p0.x)
                    let dyRaw = abs(p1.y - p0.y)
                    let isHorizontalAxis = dxRaw > max(24, dyRaw * 2.2)
                    let isVerticalAxis = dyRaw > max(24, dxRaw * 2.2)

                    if isHorizontalAxis || isVerticalAxis {
                        let needsAlign = abs(rawRect.midX - figRect.midX) > 20
                            || abs(rawRect.midY - figRect.midY) > 20
                            || (isHorizontalAxis && rawRect.width < figRect.width * 1.08)
                            || (isVerticalAxis && rawRect.height < figRect.height * 1.08)
                        let finalStrokes: [SynthesizedStroke]
                        if needsAlign {
                            let newP0: CGPoint
                            let newP1: CGPoint
                            if isHorizontalAxis {
                                let leftToRight = p1.x >= p0.x
                                newP0 = CGPoint(x: leftToRight ? axesFrame.minX : axesFrame.maxX, y: figRect.midY)
                                newP1 = CGPoint(x: leftToRight ? axesFrame.maxX : axesFrame.minX, y: figRect.midY)
                            } else {
                                let bottomToTop = p1.y <= p0.y
                                newP0 = CGPoint(x: figRect.midX, y: bottomToTop ? axesFrame.maxY : axesFrame.minY)
                                newP1 = CGPoint(x: figRect.midX, y: bottomToTop ? axesFrame.minY : axesFrame.maxY)
                            }
                            let vp = ctx.viewportBounds
                            shapeCmd.points = [
                                RealtimeNormPoint(x: Double((newP0.x - vp.minX) / max(vp.width, 1)),
                                                  y: Double((newP0.y - vp.minY) / max(vp.height, 1))),
                                RealtimeNormPoint(x: Double((newP1.x - vp.minX) / max(vp.width, 1)),
                                                  y: Double((newP1.y - vp.minY) / max(vp.height, 1)))
                            ]
                            let rebuilt = StrokeSynthesizer.synthesize(
                                action: .drawShape(shapeCmd),
                                context: rawCtx,
                                externalGlyphProvider: externalGlyphProvider
                            )
                            finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(rebuilt, bounds: hardBounds)
                        } else {
                            finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(rawStrokes, bounds: hardBounds)
                        }

                        let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                        let shiftToFig = CGPoint(x: figRect.midX - rawRect.midX, y: figRect.midY - rawRect.midY)
                        if var group = activeGeometryGroup, group.sceneKey == sceneKey, group.isSupplementGroup {
                            group.rawUnionRect = group.rawUnionRect.union(rawRect)
                            if !finalRect.isNull { group.shiftedUnionRect = group.shiftedUnionRect.union(finalRect) }
                            group.appliedShift = CGPoint(
                                x: figRect.midX - group.rawUnionRect.midX,
                                y: figRect.midY - group.rawUnionRect.midY
                            )
                            activeGeometryGroup = group
                        } else {
                            activeGeometryGroup = ActiveGeometryGroup(
                                sceneKey: sceneKey,
                                rawUnionRect: rawRect,
                                appliedShift: shiftToFig,
                                shiftedUnionRect: finalRect.isNull ? axesFrame : finalRect,
                                isSupplementGroup: true
                            )
                        }
                        if !finalRect.isNull {
                            recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: true)
                        }
                        return (finalStrokes, nil)
                    }
                }

                // 1b) 其余补全图元（渐近线、焦点、准线、切线等）：同组共享偏移；若模型给错位置则整体吸附到上一图形中心
                if var group = activeGeometryGroup,
                   group.sceneKey == sceneKey,
                   group.isSupplementGroup,
                   group.rawUnionRect.insetBy(dx: -160, dy: -160).intersects(rawRect) {
                    var transformed = StrokeSynthesizer.transformStrokesPublic(
                        rawStrokes,
                        scale: group.appliedScale,
                        pivot: group.scalePivot,
                        dx: group.appliedShift.x,
                        dy: group.appliedShift.y
                    )
                    transformed = StrokeSynthesizer.clampStrokesToBoundsPublic(transformed, bounds: hardBounds)
                    let shiftedRect = transformed.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    group.rawUnionRect = group.rawUnionRect.union(rawRect)
                    if !shiftedRect.isNull {
                        group.shiftedUnionRect = group.shiftedUnionRect.union(shiftedRect)
                        recordRecentFigure(sceneKey: sceneKey, placedRect: shiftedRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: true)
                    }
                    activeGeometryGroup = group
                    return (transformed, nil)
                }

                let alreadyOnFigure = rawRect.insetBy(dx: -48, dy: -48).intersects(figRect)
                let fit: (scale: CGFloat, pivot: CGPoint, shift: CGPoint)
                if alreadyOnFigure {
                    fit = (1.0, .zero, .zero)
                } else {
                    fit = StrokeSynthesizer.fitGeometryTransformPublic(from: rawRect, into: axesFrame, allowUpscale: false)
                }
                var finalStrokes = StrokeSynthesizer.transformStrokesPublic(
                    rawStrokes,
                    scale: fit.scale,
                    pivot: fit.pivot,
                    dx: fit.shift.x,
                    dy: fit.shift.y
                )
                finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(finalStrokes, bounds: hardBounds)
                let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                activeGeometryGroup = ActiveGeometryGroup(
                    sceneKey: sceneKey,
                    rawUnionRect: rawRect,
                    appliedShift: fit.shift,
                    shiftedUnionRect: finalRect.isNull ? rawRect.offsetBy(dx: fit.shift.x, dy: fit.shift.y) : finalRect,
                    appliedScale: fit.scale,
                    scalePivot: fit.pivot,
                    isSupplementGroup: true
                )
                if !finalRect.isNull {
                    recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: true)
                }
                return (finalStrokes, nil)
            }

            if ctx.allowOverlayOnExistingContent || isHighlighterPolyline {
                let clamped = StrokeSynthesizer.clampStrokesToBoundsPublic(rawStrokes, bounds: hardBounds)
                if !isHighlighterPolyline {
                    let finalRect = clamped.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
                }
                return (clamped, nil)
            }

            // 2) 检查是否属于本轮同一示意图组（含红圈内图组与导演 AI 指定区域图组，严格共享相似变换与刚体平移）
            //    放宽同轮并排图形聚类半径（如左右并排的一组相似三角形 △ABC 与 △DEF），严禁把第二个三角形叠画到第一个中心！
            if var group = activeGeometryGroup,
               group.sceneKey == sceneKey,
               group.rawUnionRect.insetBy(dx: -340, dy: -260).intersects(rawRect) {
                var shifted = StrokeSynthesizer.transformStrokesPublic(
                    rawStrokes,
                    scale: group.appliedScale,
                    pivot: group.scalePivot,
                    dx: group.appliedShift.x,
                    dy: group.appliedShift.y
                )
                // 导演 AI 管控区域仅做视口硬边界防出屏保护；无导演指令时收束在 safeBounds 内
                let clipLimit = hasDirectorManagedRegion ? hardBounds : safeBounds
                shifted = StrokeSynthesizer.clampStrokesToBoundsPublic(shifted, bounds: clipLimit)
                let shiftedRect = shifted.reduce(CGRect.null) { $0.union($1.boundingRect) }
                group.rawUnionRect = group.rawUnionRect.union(rawRect)
                if !shiftedRect.isNull {
                    group.shiftedUnionRect = group.shiftedUnionRect.union(StrokeSynthesizer.nonEmptyGeometryRect(shiftedRect))
                    recordRecentFigure(sceneKey: sceneKey, placedRect: shiftedRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
                }
                activeGeometryGroup = group
                return (shifted, nil)
            }

            // 2.5) 视觉排版导演 AI 指定 blankCanvas / laserRegion：忠实落入导演 AI 选定区域，绝不被 avoidRects 启发式乱踢飞！
            if let dir = activeDirective,
               (dir.placementMode == .blankCanvas || dir.placementMode == .laserRegion) {
                let targetRegion: CGRect? = {
                    if dir.placementMode == .laserRegion {
                        return dir.plotRegion(in: ctx.viewportBounds)
                            ?? dir.writeRegion(in: ctx.viewportBounds)
                            ?? StrokeSynthesizer.resolveLaserInsideZone(for: ctx)
                            ?? ctx.laserBoxInViewport
                    }
                    return dir.plotRegion(in: ctx.viewportBounds)
                        ?? dir.writeRegion(in: ctx.viewportBounds)
                }()
                if let targetRegion, targetRegion.width >= 32, targetRegion.height >= 24 {
                    let alreadyInside = targetRegion.insetBy(dx: -8, dy: -8).contains(rawRect)
                        && (activeGeometryGroup == nil || !activeGeometryGroup!.shiftedUnionRect.intersects(rawRect))
                    let fit: (scale: CGFloat, pivot: CGPoint, shift: CGPoint)
                    if alreadyInside {
                        fit = (1.0, .zero, .zero)
                    } else if let prevGroup = activeGeometryGroup,
                              prevGroup.sceneKey == sceneKey,
                              prevGroup.shiftedUnionRect.intersects(targetRegion) {
                        // 本轮已有图形占据该导演区，自动避让前一个图形（优先并排摆放）而不叠在同一中心
                        fit = StrokeSynthesizer.resolveNonOverlappingGeometryTransform(
                            for: rawRect,
                            avoiding: ctx.avoidRects + [prevGroup.shiftedUnionRect],
                            preferredBlankZones: [targetRegion] + ctx.preferredBlankZones,
                            safeBounds: hardBounds,
                            subjectProximityRect: prevGroup.shiftedUnionRect
                        )
                    } else {
                        let allowUpscale: Bool = {
                            if case .drawShape(let cmd) = effectiveAction {
                                return [.circle, .ellipse, .rect, .polygon].contains(cmd.kind)
                            }
                            return false
                        }()
                        fit = StrokeSynthesizer.fitGeometryTransformPublic(
                            from: rawRect,
                            into: targetRegion,
                            allowUpscale: allowUpscale
                        )
                    }
                    var finalStrokes = StrokeSynthesizer.transformStrokesPublic(
                        rawStrokes,
                        scale: fit.scale,
                        pivot: fit.pivot,
                        dx: fit.shift.x,
                        dy: fit.shift.y
                    )
                    finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(finalStrokes, bounds: hardBounds)
                    let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    activeGeometryGroup = ActiveGeometryGroup(
                        sceneKey: sceneKey,
                        rawUnionRect: rawRect,
                        appliedShift: fit.shift,
                        shiftedUnionRect: finalRect.isNull ? targetRegion : StrokeSynthesizer.nonEmptyGeometryRect(finalRect),
                        appliedScale: fit.scale,
                        scalePivot: fit.pivot,
                        isLaserInsideGroup: dir.placementMode == .laserRegion
                    )
                    if !finalRect.isNull {
                        recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
                    }
                    return (finalStrokes, nil)
                }
            }

            // 3) 空白红圈内精准居中构图（laser_inside 对 draw_shape / draw_polyline 同样生效，绝不被 avoidRects 踢出红圈）
            if ctx.laserPreferredAnchorMode == .laserInside,
               let laserZone = StrokeSynthesizer.resolveLaserInsideZone(for: ctx) {
                let allowUpscale: Bool = {
                    if case .drawShape(let cmd) = action {
                        return [.circle, .ellipse, .rect, .polygon].contains(cmd.kind)
                    }
                    return false
                }()
                let fit = StrokeSynthesizer.fitGeometryTransformPublic(
                    from: rawRect,
                    into: laserZone,
                    allowUpscale: allowUpscale
                )
                var finalStrokes = StrokeSynthesizer.transformStrokesPublic(
                    rawStrokes,
                    scale: fit.scale,
                    pivot: fit.pivot,
                    dx: fit.shift.x,
                    dy: fit.shift.y
                )
                finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(finalStrokes, bounds: safeBounds)
                let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                activeGeometryGroup = ActiveGeometryGroup(
                    sceneKey: sceneKey,
                    rawUnionRect: rawRect,
                    appliedShift: fit.shift,
                    shiftedUnionRect: finalRect.isNull ? laserZone : finalRect,
                    appliedScale: fit.scale,
                    scalePivot: fit.pivot,
                    isLaserInsideGroup: true
                )
                if !finalRect.isNull {
                    recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
                }
                return (finalStrokes, nil)
            }

            // 4) 独立新图元/新图组：计算避开已有配图/正文、优先靠近关联主体（如屏幕上的解析式）且在安全可视区内的相似变换/刚体平移
            let geomFit = StrokeSynthesizer.resolveNonOverlappingGeometryTransform(
                for: rawRect,
                avoiding: ctx.avoidRects + groupAvoid,
                preferredBlankZones: ctx.preferredBlankZones,
                safeBounds: safeBounds,
                subjectProximityRect: ctx.subjectProximityRect
            )
            var finalStrokes = StrokeSynthesizer.transformStrokesPublic(
                rawStrokes,
                scale: geomFit.scale,
                pivot: geomFit.pivot,
                dx: geomFit.shift.x,
                dy: geomFit.shift.y
            )
            finalStrokes = StrokeSynthesizer.clampStrokesToBoundsPublic(finalStrokes, bounds: safeBounds)
            let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            activeGeometryGroup = ActiveGeometryGroup(
                sceneKey: sceneKey,
                rawUnionRect: rawRect,
                appliedShift: geomFit.shift,
                shiftedUnionRect: finalRect.isNull ? rawRect.offsetBy(dx: geomFit.shift.x, dy: geomFit.shift.y) : finalRect,
                appliedScale: geomFit.scale,
                scalePivot: geomFit.pivot
            )
            if !finalRect.isNull {
                recordRecentFigure(sceneKey: sceneKey, placedRect: finalRect, viewportBounds: ctx.viewportBounds, action: action, isSupplement: false)
            }
            return (finalStrokes, nil)

        case .writeInk(var cmd):
            // 1) 判断是否是紧贴本轮成组几何图形的短标签（如 "A"、"B"、"C"、"通径"、"F₂"、"x"、"y"、"O"、"2b²/a"），若是则随图形组刚体平移绝不拆散
            if var group = activeGeometryGroup,
               group.sceneKey == sceneKey,
               cmd.anchorMode == .viewport,
               let anchor = cmd.anchor,
               !cmd.text.contains("\n"),
               cmd.text.count <= 18 {
                let rawAnchorPt = anchor.toPoint(in: ctx.viewportBounds)
                let isShortVertexLabel = cmd.text.trimmingCharacters(in: .whitespacesAndNewlines).count <= 6
                let padX: CGFloat = isShortVertexLabel ? 150 : 105
                let padY: CGFloat = isShortVertexLabel ? 120 : 85
                if group.rawUnionRect.insetBy(dx: -padX, dy: -padY).contains(rawAnchorPt) {
                    var labelCtx = ctx
                    labelCtx.avoidRects = []
                    labelCtx.allowOverlayOnExistingContent = true
                    labelCtx.groupTranslation = group.appliedShift
                    labelCtx.groupScale = group.appliedScale
                    labelCtx.groupScalePivot = group.scalePivot
                    let labelOutcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
                        cmd,
                        context: labelCtx,
                        externalGlyphProvider: externalGlyphProvider
                    )
                    let labelStrokes = labelOutcome.strokes
                    let labelRect = labelStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    if !labelRect.isNull {
                        group.shiftedUnionRect = group.shiftedUnionRect.union(labelRect)
                        activeGeometryGroup = group
                    }
                    lastWriteOutcome = labelOutcome
                    return (labelStrokes, labelOutcome)
                }
            }

            // 1.5) 追问补标短标签（如「标出焦点 F₁、F₂」）且无新激光圈时，若直接标在上一图形附近，允许原位标注不被推开
            if isSupplement,
               let figRect = ctx.recentAIFigureBounds,
               cmd.anchorMode == .viewport,
               let anchor = cmd.anchor,
               !cmd.text.contains("\n"),
               cmd.text.count <= 18 {
                let pt = anchor.toPoint(in: ctx.viewportBounds)
                if figRect.insetBy(dx: -85, dy: -75).contains(pt) {
                    var labelCtx = ctx
                    labelCtx.avoidRects = []
                    labelCtx.allowOverlayOnExistingContent = true
                    let labelOutcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
                        cmd,
                        context: labelCtx,
                        externalGlyphProvider: externalGlyphProvider
                    )
                    lastWriteOutcome = labelOutcome
                    return (labelOutcome.strokes, labelOutcome)
                }
            }

            // 2) 若当前活跃激光笔圈住的是空白区，自动将默认的 laser_right 或贴边坐标提升为 laser_inside；
            //    但在纠偏/移动语境（用户圈出写偏的旧笔迹要求挪走）且模型已明确给新 anchor 时，严禁反锁回旧红圈！
            let isCorrectionTurn = ctx.isCorrectionOrMoveTurn || SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(currentTurnUtterance)
            let hasInsideIntent = LaserWriteZoneResolver.hasInsideLaserVoiceIntent(currentTurnUtterance)
            if !(isCorrectionTurn && cmd.anchor != nil),
               ctx.laserPreferredAnchorMode == .laserInside,
               let laserBox = ctx.laserBoxInViewport {
                if cmd.anchorMode == .laserRight || cmd.anchorMode == .laserBelow || cmd.anchorMode == .laserAbove {
                    cmd.anchorMode = .laserInside
                } else if cmd.anchorMode == .viewport {
                    if let anchor = cmd.anchor {
                        let pt = anchor.toPoint(in: ctx.viewportBounds)
                        // 模型把坐标定在红圈内、红圈边缘或红圈右侧紧邻处时，统一收束到红圈内部
                        let nearLaser = laserBox.insetBy(dx: -90, dy: -45).contains(pt)
                            || CGRect(x: laserBox.maxX, y: laserBox.minY - 30, width: 120, height: laserBox.height + 60).contains(pt)
                        if hasInsideIntent || nearLaser {
                            cmd.anchorMode = .laserInside
                        }
                    } else {
                        cmd.anchorMode = .laserInside
                    }
                }
            }

            // 3) 连续书写流式游标：
            //    - 纠偏/移位轮或显式指定基线对齐/填空槽的独立落笔不接续段落游标，也不让激光红圈导演指令覆写新坐标；
            //    - 若存在视觉排版导演 AI 指定的 writeRegion（blankCanvas / laserRegion），多段连续写字直接在 writeRegion 内顺序下排，绝不被 avoidRects 踢走；
            //    - 仅当无导演 AI 指令时，启用原有避撞校验与空白区重排兜底。
            var effectiveCtx = ctx
            if isCorrectionTurn {
                effectiveCtx.isCorrectionOrMoveTurn = true
                if cmd.anchor != nil {
                    effectiveCtx.allowOverlayOnExistingContent = true
                }
            }
            effectiveCtx.avoidRects = ctx.avoidRects + groupAvoid
            let safeBounds = effectiveCtx.effectiveSafeBounds
            let hardBounds = StrokeSynthesizer.hardClipGuardBounds(for: effectiveCtx)
            let directorWriteRegion: CGRect? = {
                guard let dir = activeDirective else { return nil }
                if isCorrectionTurn && cmd.anchor != nil && dir.placementMode == .laserRegion {
                    return nil
                }
                switch dir.placementMode {
                case .blankCanvas:
                    return dir.writeRegion(in: effectiveCtx.viewportBounds)
                case .laserRegion:
                    return dir.writeRegion(in: effectiveCtx.viewportBounds)
                        ?? StrokeSynthesizer.resolveLaserInsideZone(for: effectiveCtx)
                        ?? effectiveCtx.laserBoxInViewport
                default:
                    return nil
                }
            }()

            let suppressWriteCursor = (cmd.verticalAlign != nil) || (cmd.targetBlankID != nil) || (isCorrectionTurn && cmd.anchor != nil)
            if !suppressWriteCursor, let cursor = writeCursor, cursor.sceneKey == sceneKey {
                if let dirRegion = directorWriteRegion {
                    let probeH = max(effectiveCtx.layoutDirective?.typography?.clampedFontSize ?? CGFloat(cmd.fontSizePt), 18)
                    if cursor.targetZone.insetBy(dx: -8, dy: -8).intersects(dirRegion),
                       cursor.nextOrigin.y + probeH <= hardBounds.maxY {
                        effectiveCtx.continuationOrigin = cursor.nextOrigin
                        effectiveCtx.continuationZone = dirRegion
                    }
                } else {
                    let sameTargetIntent: Bool
                    if cmd.anchorMode == .laserInside || cmd.anchorMode == .laserRight || cmd.anchorMode == .laserBelow || cmd.anchorMode == .laserAbove {
                        sameTargetIntent = true
                    } else if let anchor = cmd.anchor {
                        let pt = anchor.toPoint(in: effectiveCtx.viewportBounds)
                        sameTargetIntent = cursor.targetZone.insetBy(dx: -110, dy: -160).contains(pt)
                    } else {
                        sameTargetIntent = true
                    }

                    if sameTargetIntent {
                        let probeH = max(CGFloat(cmd.fontSizePt) * 1.45, 34)
                        let probeW = min(max(80, cursor.targetZone.width - 12), max(120, CGFloat(cmd.fontSizePt) * 5.0))
                        let probeRect = CGRect(x: cursor.nextOrigin.x, y: cursor.nextOrigin.y, width: probeW, height: probeH)
                        let cursorOutOfSafe = probeRect.maxY > safeBounds.maxY - 2 || probeRect.minY < safeBounds.minY
                        let cursorHitsAvoid = !effectiveCtx.allowOverlayOnExistingContent
                            && !cursor.isLaserInside
                            && effectiveCtx.avoidRects.contains { probeRect.insetBy(dx: -4, dy: -4).intersects($0) }

                        if !cursorOutOfSafe && !cursorHitsAvoid {
                            effectiveCtx.continuationOrigin = cursor.nextOrigin
                            effectiveCtx.continuationZone = cursor.targetZone
                            if cursor.isLaserInside {
                                cmd.anchorMode = .laserInside
                            }
                        } else if cursor.isLaserInside && !cursorOutOfSafe {
                            effectiveCtx.continuationOrigin = cursor.nextOrigin
                            effectiveCtx.continuationZone = cursor.targetZone
                            cmd.anchorMode = .laserInside
                        } else {
                            // 当前游标下方已撞 HTML 文字或触底：释放旧游标，让合成器自动寻下一个干净空白区或触发便签兜底
                            writeCursor = nil
                        }
                    }
                }
            }

            let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(
                cmd,
                context: effectiveCtx,
                externalGlyphProvider: externalGlyphProvider
            )
            lastWriteOutcome = outcome
            let strokes = outcome.strokes
            guard !strokes.isEmpty else { return ([], outcome) }
            let placedRect = outcome.placedBounds
            if !placedRect.isNull && !outcome.crowdedNeedsStickyNote {
                let isInsideLaser = (cmd.anchorMode == .laserInside && outcome.status == .placedAsRequested)
                    || (activeDirective?.placementMode == .laserRegion)
                let zone: CGRect
                if let dirRegion = directorWriteRegion {
                    zone = dirRegion
                } else if let pickedBlank = outcome.selectedBlankZone {
                    zone = pickedBlank
                } else if isInsideLaser, let sug = effectiveCtx.suggestedWriteZoneInViewport {
                    zone = sug.intersection(safeBounds).isEmpty ? safeBounds : sug.intersection(safeBounds)
                } else if let prevCursor = writeCursor, prevCursor.sceneKey == sceneKey, prevCursor.targetZone.insetBy(dx: -24, dy: -24).intersects(placedRect) {
                    zone = prevCursor.targetZone
                } else {
                    let zoneX = max(safeBounds.minX, placedRect.minX)
                    zone = CGRect(
                        x: zoneX,
                        y: max(safeBounds.minY, placedRect.minY),
                        width: max(140, safeBounds.maxX - zoneX),
                        height: max(80, safeBounds.maxY - max(safeBounds.minY, placedRect.minY))
                    )
                }
                let lineGap = max(10, outcome.effectiveFontSize * 0.44)
                let nextX = (directorWriteRegion != nil || isInsideLaser)
                    ? max(zone.minX, placedRect.minX)
                    : max(zone.minX, placedRect.minX)
                writeCursor = WriteFlowCursor(
                    sceneKey: sceneKey,
                    targetZone: zone,
                    nextOrigin: CGPoint(x: nextX, y: placedRect.maxY + lineGap),
                    laserBoxSignature: effectiveCtx.laserBoxInViewport,
                    isLaserInside: isInsideLaser
                )
            }
            return (strokes, outcome)

        case .drawAxesPlot:
            var effectiveCtx = ctx
            effectiveCtx.avoidRects = isSupplement ? ctx.avoidRects : (ctx.avoidRects + groupAvoid)
            let strokes = StrokeSynthesizer.synthesize(
                action: action,
                context: effectiveCtx,
                externalGlyphProvider: externalGlyphProvider
            )
            let placedRect = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !placedRect.isNull {
                recordRecentFigure(
                    sceneKey: sceneKey,
                    placedRect: placedRect,
                    viewportBounds: ctx.viewportBounds,
                    action: action,
                    isSupplement: isSupplement
                )
            }
            return (strokes, nil)

        case .eraseInk, .toolboxAction, .stickyNote, .uiAction, .coursewareLiveAction,
             .aiItemAction, .lassoAction, .projectionAction, .entityAction, .pipelineControl, .teachingAction:
            return ([], nil)
        }
    }
}

// MARK: - 核心笔迹合成器（AI 矢量指令 -> 原生可编辑 PencilKit 笔迹）

public enum StrokeSynthesizer {
    public typealias ExternalGlyphProvider = @Sendable (_ character: Character, _ box: CGRect) -> [[CGPoint]]

    /// 将任意 `RealtimeCanvasAction` 合成为一组按自然板书顺序排列的 `[SynthesizedStroke]`（视口坐标系）。
    public static func synthesize(
        action: RealtimeCanvasAction,
        context: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider? = nil
    ) -> [SynthesizedStroke] {
        switch action {
        case .writeInk(let cmd):
            return synthesizeWriteInk(cmd, context: context, externalGlyphProvider: externalGlyphProvider)
        case .drawShape(let cmd):
            return synthesizeShape(cmd, context: context, externalGlyphProvider: externalGlyphProvider)
        case .drawPolyline(let cmd):
            return synthesizePolyline(cmd, context: context)
        case .drawAxesPlot(let cmd):
            return synthesizeAxesPlot(cmd, context: context, externalGlyphProvider: externalGlyphProvider)
        case .eraseInk, .toolboxAction, .stickyNote, .uiAction, .coursewareLiveAction,
             .aiItemAction, .lassoAction, .projectionAction, .entityAction, .pipelineControl, .teachingAction:
            return []
        }
    }

    /// 供工具箱 `highlight` 动作合成原生可编辑荧光笔笔迹（半透明宽笔触，支持橡皮与套索）。
    public static func synthesizeHighlight(
        bounds: RealtimeNormRect?,
        points: [RealtimeNormPoint],
        colorHex: String?,
        lineWidth: Double?,
        context: StrokeSynthesisAnchorContext
    ) -> [SynthesizedStroke] {
        let vp = context.viewportBounds
        let resolvedColor = normalizeColorHex(colorHex, fallback: "#F2C230")
        if points.count >= 2 {
            let pts = smoothPolyline(points.map { $0.toPoint(in: vp) })
            let width = CGFloat(lineWidth ?? 18.0)
            return [buildHandwritingStroke(points: pts, tool: .highlighter, colorHex: resolvedColor, lineWidth: width)]
        }
        let targetRect: CGRect
        if let bounds {
            targetRect = bounds.toRect(in: vp)
        } else if let laser = context.laserBoxInViewport {
            targetRect = laser
        } else {
            return []
        }
        guard targetRect.width >= 8 else { return [] }
        let bandHeight = max(14, min(36, CGFloat(lineWidth ?? Double(targetRect.height))))
        let left = CGPoint(x: targetRect.minX + 2, y: targetRect.midY)
        let right = CGPoint(x: targetRect.maxX - 2, y: targetRect.midY)
        return [buildHandwritingStroke(points: [left, right], tool: .highlighter, colorHex: resolvedColor, lineWidth: bandHeight / 4.2)]
    }

    /// 将一组相关的画布指令（例如椭圆 + 焦点 + 通径弦 + 邻近标注）作为一个刚体图组批量合成，
    /// 保持所有图形与标签之间的相对几何关系完全不变，一起平移避开已有课件图形/正文并落在安全空白区。
    public static func synthesizeGroup(
        actions: [RealtimeCanvasAction],
        context: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider? = nil
    ) -> [SynthesizedStroke] {
        guard !actions.isEmpty else { return [] }
        if actions.count == 1 {
            return synthesize(action: actions[0], context: context, externalGlyphProvider: externalGlyphProvider)
        }
        let hasGeometry = actions.contains {
            if case .drawShape = $0 { return true }
            if case .drawPolyline = $0 { return true }
            return false
        }
        guard hasGeometry else {
            var coordinator = RealtimeTurnLayoutCoordinator()
            var all: [SynthesizedStroke] = []
            for act in actions {
                let s = coordinator.synthesizeNext(
                    action: act,
                    baseContext: context,
                    sceneKey: "batch",
                    externalGlyphProvider: externalGlyphProvider
                )
                all.append(contentsOf: s)
            }
            return all
        }

        // 先按原始相对坐标合成全部同组图元与标签，计算整体外接包围盒后统一刚体平移或红圈居中适配
        var rawCtx = context
        rawCtx.avoidRects = []
        rawCtx.preferredBlankZones = []
        rawCtx.allowOverlayOnExistingContent = true
        rawCtx.groupTranslation = nil
        rawCtx.groupScale = 1.0
        rawCtx.groupScalePivot = .zero
        rawCtx.laserPreferredAnchorMode = nil

        var rawStrokes: [SynthesizedStroke] = []
        for act in actions {
            rawStrokes.append(contentsOf: synthesize(action: act, context: rawCtx, externalGlyphProvider: externalGlyphProvider))
        }
        guard !rawStrokes.isEmpty else { return [] }
        if context.allowOverlayOnExistingContent {
            return clampStrokesToBounds(rawStrokes, bounds: hardClipGuardBounds(for: context))
        }
        let unionRect = rawStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        guard !unionRect.isNull else { return rawStrokes }

        let safeBounds = context.effectiveSafeBounds
        if context.laserPreferredAnchorMode == .laserInside,
           let laserZone = resolveLaserInsideZone(for: context) {
            let fit = fitGeometryTransformPublic(from: unionRect, into: laserZone, allowUpscale: true)
            let moved = transformStrokes(rawStrokes, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
            return clampStrokesToBounds(moved, bounds: safeBounds)
        }
        let proximityRect = context.subjectProximityRect ?? actions.compactMap { act in
            PageLandmarkResolver.resolveSubjectProximityRect(utterance: nil, action: act, context: context)
        }.first
        let fit = resolveNonOverlappingGeometryTransform(
            for: unionRect,
            avoiding: context.avoidRects,
            preferredBlankZones: context.preferredBlankZones,
            safeBounds: safeBounds,
            subjectProximityRect: proximityRect
        )
        let moved = transformStrokes(rawStrokes, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
        return clampStrokesToBounds(moved, bounds: safeBounds)
    }

    // MARK: 1. 文字与标准数学公式手写合成（含上下分式、上下标、根号、自动找空白折行与 CJK 单线骨架）

    private static func synthesizeWriteInk(
        _ rawCmd: WriteInkCommand,
        context rawContext: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider?
    ) -> [SynthesizedStroke] {
        synthesizeWriteInkWithOutcome(
            rawCmd,
            context: rawContext,
            externalGlyphProvider: externalGlyphProvider
        ).strokes
    }

    /// 合成 `write_ink` 手写笔迹并返回结构化落位结果（`placedAsRequested` / `placedInBlankZone` / `crowdedNeedsStickyNote`）：
    /// - 对所有非显式叠加、非 `laserCenter` 的落笔，自动基于 `safeBounds \ avoidRects` 实时提取最大空白矩形并按空白宽智能折行（必要时温和缩字至底线 `16pt`），确保零重叠；
    /// - 结合 `subjectProximityRect`（关联公式/题目框）优先选取紧邻关联主体的干净空白区并向主体一侧靠拢落笔；
    /// - 当全屏文字密集、所有空白区均放不下完整过程时，标记 `crowdedNeedsStickyNote = true` 并给出靠近关联主体、最少遮挡的推荐便签矩形。
    public static func synthesizeWriteInkWithOutcome(
        _ rawCmd: WriteInkCommand,
        context rawContext: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider? = nil
    ) -> WriteInkPlacementOutcome {
        let adaptedWrite: (command: WriteInkCommand, adjustedContext: StrokeSynthesisAnchorContext)
        if rawCmd.targetLandmarkID != nil || (rawCmd.targetText != nil && rawCmd.annotateExisting) {
            adaptedWrite = PageLandmarkResolver.adaptWriteInkCommand(rawCmd, utterance: nil, context: rawContext)
        } else {
            var c = rawContext
            if rawCmd.annotateExisting { c.allowOverlayOnExistingContent = true }
            adaptedWrite = (rawCmd, c)
        }
        let cmd = adaptedWrite.command
        var context = adaptedWrite.adjustedContext
        let safeBounds = context.effectiveSafeBounds
        let hardBounds = hardClipGuardBounds(for: context)
        let activeDirective = context.layoutDirective
        let directiveTypo = activeDirective?.typography

        var effectiveMode = cmd.anchorMode
        if context.laserPreferredAnchorMode == .laserInside,
           context.laserBoxInViewport != nil,
           (effectiveMode == .laserRight || effectiveMode == .laserBelow || effectiveMode == .laserAbove) {
            effectiveMode = .laserInside
        }

        if context.subjectProximityRect == nil,
           activeDirective == nil,
           !context.allowOverlayOnExistingContent,
           effectiveMode != .laserInside,
           effectiveMode != .laserCenter {
            context.subjectProximityRect = PageLandmarkResolver.resolveSubjectProximityRect(
                utterance: nil,
                action: .writeInk(cmd),
                context: context
            )
        }

        // 样式完全听导演 AI（仅保留物理安全限：字号 14...42pt、笔粗 0.9...6.0pt）
        let colorHex = normalizeColorHex(directiveTypo?.colorHex ?? cmd.colorHex, fallback: context.defaultColorHex)
        let effectiveTool = directiveTypo?.penTool ?? cmd.tool
        let baseFontSize = directiveTypo?.clampedFontSize ?? CGFloat(cmd.fontSizePt)
        let explicitLineWidth: Double? = directiveTypo?.clampedLineWidth.map(Double.init) ?? cmd.lineWidth
        let fallbackProvider = externalGlyphProvider ?? defaultCoreTextGlyphProvider

        let lines = MathInkParser.splitLogicalLines(cmd.text)

        func buildBlock(at blockOrigin: CGPoint, fontSize: CGFloat, lineMaxWidth: CGFloat) -> (strokes: [SynthesizedStroke], bounds: CGRect) {
            let clampedExplicitLW: CGFloat? = explicitLineWidth.map { CGFloat(min(max($0, 0.9), 6.0)) }
            let mathLineWidth = clampedExplicitLW ?? CGFloat(max(1.4, min(3.4, Double(fontSize) * 0.075)))
            let cjkLineWidth: CGFloat = clampedExplicitLW ?? min(3.2, max(1.2, fontSize * 0.068))

            var builtStrokes: [SynthesizedStroke] = []
            var cursorY = blockOrigin.y

            for rawLine in lines {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    cursorY += fontSize * 1.12
                    continue
                }
                let nodes = MathInkParser.parse(trimmed)
                let layout = MathInkLayoutEngine.layoutStyled(
                    nodes: nodes,
                    origin: CGPoint(x: blockOrigin.x, y: cursorY),
                    fontSize: fontSize,
                    maxWidth: lineMaxWidth,
                    glyphProvider: fallbackProvider
                )
                for path in layout.styledPaths where !path.points.isEmpty {
                    let built = buildHandwritingStroke(
                        points: path.points,
                        tool: effectiveTool,
                        colorHex: colorHex,
                        lineWidth: path.isCJK ? cjkLineWidth : mathLineWidth,
                        fineResampling: path.isCJK
                    )
                    builtStrokes.append(built)
                }
                cursorY += max(layout.bounds.height + fontSize * 0.48, fontSize * 1.44)
            }
            let unionRect = builtStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            return (builtStrokes, unionRect)
        }

        func alignBlockVertically(
            _ strokes: [SynthesizedStroke],
            bounds: CGRect,
            referenceY: CGFloat,
            verticalAlign: WriteInkVerticalAlign?
        ) -> (strokes: [SynthesizedStroke], bounds: CGRect) {
            guard !strokes.isEmpty, !bounds.isNull, let verticalAlign else {
                return (strokes, bounds)
            }
            let targetBottomY: CGFloat
            switch verticalAlign {
            case .top:
                return (strokes, bounds)
            case .baseline:
                targetBottomY = referenceY
            case .aboveLine:
                // 留 3pt 呼吸间隙，避免分式分母或下伸笔画撞上印刷横线
                targetBottomY = referenceY - 3.0
            }
            let dy = targetBottomY - bounds.maxY
            guard abs(dy) > 0.25 else { return (strokes, bounds) }
            let moved = clampStrokesToBounds(translateStrokes(strokes, dx: 0, dy: dy), bounds: hardBounds)
            let movedBounds = moved.reduce(CGRect.null) { $0.union($1.boundingRect) }
            return (moved, movedBounds)
        }

        // 图像 ID 由宿主在实际笔迹中解析，失效时不得退回左上角写一个无关公式。
        if rawCmd.targetPlotID != nil {
            return WriteInkPlacementOutcome(strokes: [], status: .placedAsRequested, placedBounds: .null)
        }

        // 按整组笔迹的真实边界缩放与对齐，不单独裁切分子、分母或越过相邻等号。
        if let blankID = rawCmd.targetBlankID {
            let empty = WriteInkPlacementOutcome(strokes: [], status: .placedAsRequested, placedBounds: .null)
            guard let slot = context.blankSlots.first(where: { $0.id.caseInsensitiveCompare(blankID) == .orderedSame }) else { return empty }
            let slotRect = slot.rect(in: context.viewportBounds)
            var area = slot.writingRect(in: context.viewportBounds)
            if rawCmd.verticalAlign == .baseline { area.size.height += 3 }
            area = area.intersection(context.canvasClipBounds ?? context.viewportBounds)
            guard area.width >= 4, area.height >= 4 else { return empty }
            let built = buildBlock(at: .zero, fontSize: baseFontSize, lineMaxWidth: max(2000, area.width))
            guard !built.bounds.isNull else { return empty }
            let scale = min(1, area.width / max(1, built.bounds.width), area.height / max(1, built.bounds.height))
            let startX = area.midX - built.bounds.width * scale / 2
            let startY = rawCmd.verticalAlign == .top ? area.minY : area.maxY - built.bounds.height * scale
            var fitted = transformStrokes(built.strokes, scale: scale, pivot: built.bounds.origin,
                                          dx: startX - built.bounds.minX, dy: startY - built.bounds.minY)
            if scale < 1 {
                for i in fitted.indices {
                    fitted[i].lineWidth *= scale
                    for j in fitted[i].points.indices {
                        fitted[i].points[j].size.width *= scale
                        fitted[i].points[j].size.height *= scale
                    }
                }
            }
            return WriteInkPlacementOutcome(
                strokes: fitted,
                status: .placedAsRequested,
                placedBounds: fitted.reduce(CGRect.null) { $0.union($1.boundingRect) },
                selectedBlankZone: slotRect,
                effectiveFontSize: baseFontSize * scale
            )
        }

        if rawCmd.exactPlacement, let anchor = rawCmd.anchor {
            let point = anchor.toPoint(in: context.viewportBounds)
            let block = buildBlock(at: point, fontSize: baseFontSize,
                                   lineMaxWidth: max(64, hardBounds.maxX - point.x))
            let aligned = alignBlockVertically(
                block.strokes,
                bounds: block.bounds,
                referenceY: point.y,
                verticalAlign: rawCmd.verticalAlign
            )
            return WriteInkPlacementOutcome(strokes: aligned.strokes, status: .placedAsRequested,
                                            placedBounds: aligned.bounds, effectiveFontSize: baseFontSize)
        }

        // 视觉排版导演 AI 自主决策落位直通车（blankCanvas / overlayTarget / laserRegion）：
        // 忠实按导演 AI 选定区域折行书写，仅做视口边缘防出屏硬裁切保底，绝不让 avoidRects 启发式乱踢飞！
        // 注意：纠偏/移位轮次若模型已明确指定新 anchor，严禁让滞留的 laserRegion 把新字反锁回错误旧位置！
        if context.groupTranslation == nil,
           let dir = activeDirective,
           dir.placementMode != .none,
           !(context.isCorrectionOrMoveTurn && cmd.anchor != nil && dir.placementMode == .laserRegion) {
            let directorRegion: CGRect? = {
                switch dir.placementMode {
                case .blankCanvas:
                    return dir.writeRegion(in: context.viewportBounds)
                case .overlayTarget:
                    if let overlayR = dir.overlayRect(in: context.viewportBounds) {
                        return overlayR
                    }
                    if let lmID = dir.overlayTargetLandmarkID,
                       let lm = context.pageLandmarks.first(where: { $0.id.caseInsensitiveCompare(lmID) == .orderedSame }) {
                        return lm.rect(in: context.viewportBounds)
                    }
                    return nil
                case .laserRegion:
                    return dir.writeRegion(in: context.viewportBounds)
                        ?? resolveLaserInsideZone(for: context)
                        ?? context.laserBoxInViewport
                case .stickyNote, .existingStickyNote, .none:
                    return nil
                }
            }()

            if let region = directorRegion, region.width >= 32, region.height >= 18 {
                let padX = min(8, max(3, region.width * 0.03))
                let padY = min(6, max(2, region.height * 0.03))
                let startX = region.minX + padX
                let startY: CGFloat = {
                    if let cont = context.continuationOrigin,
                       cont.y >= region.minY - 4,
                       cont.y <= hardBounds.maxY - baseFontSize {
                        return cont.y
                    }
                    return region.minY + padY
                }()
                let regionOrigin = CGPoint(x: startX, y: startY)
                let regionMaxWidth = max(64, region.maxX - padX - startX)
                let builtInRegion = buildBlock(at: regionOrigin, fontSize: baseFontSize, lineMaxWidth: regionMaxWidth)
                let clampedStrokes = clampStrokesToBounds(builtInRegion.strokes, bounds: hardBounds)
                let finalBounds = clampedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                return WriteInkPlacementOutcome(
                    strokes: clampedStrokes,
                    status: .placedAsRequested,
                    placedBounds: finalBounds,
                    selectedBlankZone: region,
                    effectiveFontSize: baseFontSize
                )
            }
        }

        // 确定目标容器区域与起点（优先尊重 laser_inside 圈内与连续书写游标）
        let insideZone: CGRect? = {
            guard effectiveMode == .laserInside else { return nil }
            if let contZone = context.continuationZone, !contZone.isNull, contZone.width >= 50 {
                let clipped = contZone.intersection(safeBounds)
                return clipped.isEmpty ? contZone : clipped
            }
            if let sug = context.suggestedWriteZoneInViewport, !sug.isNull, sug.width >= 50 {
                let clipped = sug.intersection(safeBounds)
                return clipped.isEmpty ? sug : clipped
            }
            if let box = context.laserBoxInViewport, !box.isNull {
                let inset = box.insetBy(dx: min(20, max(10, box.width * 0.09)), dy: min(16, max(8, box.height * 0.12)))
                let base = (inset.width >= 50 && inset.height >= 24) ? inset : box
                let clipped = base.intersection(safeBounds)
                return clipped.isEmpty ? base : clipped
            }
            return nil
        }()

        let activeZone: CGRect? = insideZone ?? context.continuationZone.flatMap { z in
            let clipped = z.intersection(safeBounds)
            return clipped.width >= 60 ? clipped : nil
        }

        var origin: CGPoint
        if context.groupTranslation != nil, let anchor = cmd.anchor {
            origin = anchor.toPoint(in: context.viewportBounds)
        } else if let cont = context.continuationOrigin {
            let clampedX = min(max(cont.x, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - 80))
            let clampedY = min(max(cont.y, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - baseFontSize * 1.15))
            origin = CGPoint(x: clampedX, y: clampedY)
        } else {
            origin = resolveOrigin(
                anchor: cmd.anchor,
                mode: effectiveMode,
                fontSize: baseFontSize,
                context: context
            )
        }

        let maxRightX: CGFloat
        if let insideZone {
            maxRightX = max(origin.x + 64, insideZone.maxX)
        } else if let activeZone {
            maxRightX = max(origin.x + 96, min(activeZone.maxX, safeBounds.maxX))
        } else {
            maxRightX = max(origin.x + 120, safeBounds.maxX)
        }
        let maxWidth = max(64, maxRightX - origin.x)

        var fontSize = baseFontSize
        var built = buildBlock(at: origin, fontSize: fontSize, lineMaxWidth: maxWidth)

        // 当锚定在空白红圈内（laser_inside）且多行内容略微超出圈高或圈宽时，自动适度缩小字号（底线 15pt）以工整收敛在圈内
        if effectiveMode == .laserInside, let insideZone, !built.bounds.isNull {
            let availW = max(60, insideZone.maxX - origin.x)
            let availH = max(24, insideZone.maxY - origin.y)
            let overflowW = built.bounds.width > availW + 4
            let overflowH = built.bounds.maxY > insideZone.maxY + 4
            if (overflowW || overflowH) && fontSize > 15.5 {
                let scaleW = overflowW ? (availW / max(built.bounds.width, 1)) : 1.0
                let scaleH = overflowH ? (availH / max(built.bounds.height, 1)) : 1.0
                let ratio = max(15.0 / fontSize, min(scaleW, scaleH) * 0.94)
                if ratio < 0.97 {
                    fontSize = max(15.0, (fontSize * ratio).rounded(.down))
                    built = buildBlock(at: origin, fontSize: fontSize, lineMaxWidth: availW)
                }
            }
        }

        var strokes = built.strokes
        guard !strokes.isEmpty else {
            return WriteInkPlacementOutcome(
                strokes: [],
                status: .placedAsRequested,
                placedBounds: .null,
                effectiveFontSize: fontSize
            )
        }

        // 若属于成组图形的附属标签，直接施加同组相似偏移与刚体平移（仅做极轻量安全区边界保护）
        if let groupShift = context.groupTranslation {
            let effectiveShift: CGPoint
            if abs(context.groupScale - 1.0) > 1e-4, let anchor = cmd.anchor {
                let rawPt = anchor.toPoint(in: context.viewportBounds)
                let pivot = context.groupScalePivot
                let scaledX = (rawPt.x - pivot.x) * context.groupScale + pivot.x + groupShift.x
                let scaledY = (rawPt.y - pivot.y) * context.groupScale + pivot.y + groupShift.y
                effectiveShift = CGPoint(x: scaledX - rawPt.x, y: scaledY - rawPt.y)
            } else {
                effectiveShift = groupShift
            }
            strokes = translateStrokes(strokes, dx: effectiveShift.x, dy: effectiveShift.y)
            let moved = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            let clampShift = clampShiftInside(rect: moved, safeBounds: safeBounds)
            if clampShift != .zero {
                strokes = translateStrokes(strokes, dx: clampShift.x, dy: clampShift.y)
            }
            let finalBounds = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            return WriteInkPlacementOutcome(
                strokes: strokes,
                status: .placedAsRequested,
                placedBounds: finalBounds,
                effectiveFontSize: fontSize
            )
        }

        // 显式原图覆盖、laser_center 或带 verticalAlign 的填空精确落位：仅做视口/纸面保底硬保护，绝不踢飞或触发便签兜底
        if context.allowOverlayOnExistingContent || effectiveMode == .laserCenter || rawCmd.verticalAlign != nil {
            let aligned = alignBlockVertically(
                strokes,
                bounds: strokes.reduce(CGRect.null) { $0.union($1.boundingRect) },
                referenceY: origin.y,
                verticalAlign: rawCmd.verticalAlign
            )
            strokes = clampStrokesToBounds(aligned.strokes, bounds: hardClipGuardBounds(for: context))
            let finalBounds = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            return WriteInkPlacementOutcome(
                strokes: strokes,
                status: .placedAsRequested,
                placedBounds: finalBounds,
                effectiveFontSize: fontSize
            )
        }

        // 非显式叠加、非 laser_center 的防重叠与空白区智能折行落笔管道
        func isInsideSafe(_ r: CGRect) -> Bool {
            !r.isNull
                && r.minX >= safeBounds.minX - 1.5
                && r.maxX <= safeBounds.maxX + 1.5
                && r.minY >= safeBounds.minY - 1.5
                && r.maxY <= safeBounds.maxY + 1.5
        }
        func hasAnyOverlap(_ r: CGRect, pad: CGFloat = 0) -> Bool {
            guard !r.isNull, !context.avoidRects.isEmpty else { return false }
            let probe = pad > 0 ? r.insetBy(dx: -pad, dy: -pad) : r
            return context.avoidRects.contains { probe.intersects($0) }
        }

        let blockRect = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let outOfSafe = !isInsideSafe(blockRect)
        let hasRealCollision: Bool = {
            guard !blockRect.isNull, !context.avoidRects.isEmpty else { return false }
            if effectiveMode == .laserInside {
                return overlapFraction(of: blockRect, with: context.avoidRects) > 0.08
            }
            return hasAnyOverlap(blockRect, pad: 4)
        }()

        let subjectProx = context.subjectProximityRect
        let farFromSubject: Bool = {
            guard let prox = subjectProx,
                  effectiveMode != .laserInside,
                  context.continuationOrigin == nil,
                  !blockRect.isNull else {
                return false
            }
            return rectEdgeDistance(blockRect, prox) > 140
        }()

        // 若初始位置干净无冲突、完全在安全区内且不远离关联主体，直接按原位落笔
        if !hasRealCollision && !outOfSafe && !farFromSubject {
            return WriteInkPlacementOutcome(
                strokes: strokes,
                status: .placedAsRequested,
                placedBounds: blockRect,
                effectiveFontSize: fontSize
            )
        }

        // 1) 基于 safeBounds \ avoidRects + preferredBlankZones 实时提取最大空白矩形候选（并优先靠近关联主体 / 请求落点）
        let proximityRef = subjectProx ?? CGRect(x: origin.x - 16, y: origin.y - 16, width: 32, height: 32)
        let blankCandidates = computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: context.avoidRects,
            seededWith: context.preferredBlankZones,
            near: proximityRef
        )

        var fontSizesToTry: [CGFloat] = [baseFontSize]
        if baseFontSize > 16.5 {
            for ratio: CGFloat in [0.88, 0.78, 0.68] {
                let candidateSize = max(16.0, (baseFontSize * ratio).rounded(.down))
                if candidateSize < (fontSizesToTry.last ?? baseFontSize) - 0.5 {
                    fontSizesToTry.append(candidateSize)
                }
            }
            if (fontSizesToTry.last ?? 16.0) > 16.5 {
                fontSizesToTry.append(16.0)
            }
        }

        struct ReflowPlacement {
            var strokes: [SynthesizedStroke]
            var bounds: CGRect
            var zone: CGRect
            var fontSize: CGFloat
            var score: CGFloat
        }

        var bestPlacement: ReflowPlacement?

        // 1a) 若无需重排（仅轻度刚体平移即可在安全区内零重叠），也纳入候选比选（保留完整字号与自然列宽）
        if !farFromSubject,
           let shift = findNonCollidingShift(
               for: blockRect,
               avoiding: context.avoidRects,
               preferredBlankZones: blankCandidates,
               in: safeBounds
           ) {
            let shiftedRect = blockRect.offsetBy(dx: shift.x, dy: shift.y)
            if isInsideSafe(shiftedRect) && !hasAnyOverlap(shiftedRect, pad: 0) {
                let movedStrokes = (shift == .zero) ? strokes : translateStrokes(strokes, dx: shift.x, dy: shift.y)
                let distScore: CGFloat = {
                    if let prox = subjectProx {
                        let d = rectEdgeDistance(shiftedRect, prox)
                        return 320.0 / (1.0 + d / 85.0)
                    }
                    let d = hypot(shift.x, shift.y)
                    return 145.0 / (1.0 + d / 160.0)
                }()
                let containingZone = blankCandidates.first { $0.insetBy(dx: -4, dy: -4).contains(shiftedRect) } ?? shiftedRect
                let score = distScore + 185.0 + min(shiftedRect.width, 360) * 0.22
                bestPlacement = ReflowPlacement(
                    strokes: movedStrokes,
                    bounds: shiftedRect,
                    zone: containingZone,
                    fontSize: fontSize,
                    score: score
                )
            }
        }

        // 1b) 依次在每个最大空白矩形中按实际可用宽度重新自动折行（必要时温和缩字至底线 16pt）并验证严格零重叠
        for zone in blankCandidates {
            let padX = min(10, max(4, zone.width * 0.05))
            let padY = min(8, max(4, zone.height * 0.06))
            let inner = zone.insetBy(dx: padX, dy: padY)
            guard inner.width >= 48, inner.height >= 22 else { continue }

            for trySize in fontSizesToTry {
                let trial = buildBlock(at: inner.origin, fontSize: trySize, lineMaxWidth: inner.width)
                guard !trial.strokes.isEmpty, !trial.bounds.isNull else { continue }

                // 验证折行后的文字块宽高均严格容纳在空白区内（零溢出、零裁切）
                guard trial.bounds.width <= inner.width + 2.0,
                      trial.bounds.height <= inner.height + 2.0 else {
                    continue
                }

                // 在空白区内部优先向关联主体一侧靠拢对齐（无关联主体时靠近请求坐标或左上留边距）
                let placedRect = placeRectHuggingProximity(
                    size: trial.bounds.size,
                    inside: inner,
                    hugging: subjectProx,
                    fallbackPoint: origin,
                    preferTopLeftWhenNoProximity: true
                )
                let dx = placedRect.minX - trial.bounds.minX
                let dy = placedRect.minY - trial.bounds.minY
                let finalStrokes = (abs(dx) < 0.25 && abs(dy) < 0.25)
                    ? trial.strokes
                    : translateStrokes(trial.strokes, dx: dx, dy: dy)
                let finalRect = finalStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }

                guard isInsideSafe(finalRect), !hasAnyOverlap(finalRect, pad: 0) else {
                    continue
                }

                let sizeRatio = trySize / max(baseFontSize, 1)
                let score: CGFloat
                if let prox = subjectProx {
                    let dist = rectEdgeDistance(finalRect, prox)
                    let proxTerm = 340.0 / (1.0 + dist / 80.0)
                    let fontTerm = sizeRatio * 105.0
                    let comfortTerm = min(inner.width, 340) * 0.14
                    let breathingTerm = min(max(0, inner.maxY - finalRect.maxY), 100) * 0.10
                    score = proxTerm + fontTerm + comfortTerm + breathingTerm
                } else {
                    let dist = hypot(finalRect.minX - origin.x, finalRect.minY - origin.y)
                    let proxTerm = 140.0 / (1.0 + dist / 160.0)
                    let fontTerm = sizeRatio * 195.0
                    let comfortTerm = min(inner.width, 360) * 0.24
                    let breathingTerm = min(max(0, inner.maxY - finalRect.maxY), 120) * 0.12
                    score = proxTerm + fontTerm + comfortTerm + breathingTerm
                }

                if bestPlacement == nil || score > bestPlacement!.score {
                    bestPlacement = ReflowPlacement(
                        strokes: finalStrokes,
                        bounds: finalRect,
                        zone: zone,
                        fontSize: trySize,
                        score: score
                    )
                }
                // 在当前空白区找到最大的可容字号即可，无需继续向更小字号试探
                break
            }
        }

        // 若初始本就零重叠且仅因距离关联主体较远而触发探测，仅当找到了显著更近的干净空白区时才迁移
        if !hasRealCollision && !outOfSafe && farFromSubject, let prox = subjectProx {
            let initialDist = rectEdgeDistance(blockRect, prox)
            if let best = bestPlacement, rectEdgeDistance(best.bounds, prox) + 60 < initialDist {
                return WriteInkPlacementOutcome(
                    strokes: best.strokes,
                    status: .placedInBlankZone,
                    placedBounds: best.bounds,
                    selectedBlankZone: best.zone,
                    effectiveFontSize: best.fontSize
                )
            }
            return WriteInkPlacementOutcome(
                strokes: strokes,
                status: .placedAsRequested,
                placedBounds: blockRect,
                effectiveFontSize: fontSize
            )
        }

        if let best = bestPlacement {
            return WriteInkPlacementOutcome(
                strokes: best.strokes,
                status: .placedInBlankZone,
                placedBounds: best.bounds,
                selectedBlankZone: best.zone,
                effectiveFontSize: best.fontSize
            )
        }

        // 2) 全屏文字过满：所有空白区即便重新折行并温和缩字到 16pt 仍无法零重叠容纳 -> 标记 crowdedNeedsStickyNote 并推荐最佳便签位置尺寸！
        let recommendedSticky = computeRecommendedStickyNoteRect(
            forText: cmd.text,
            preferredAnchor: nil,
            preferredSize: nil,
            in: safeBounds,
            viewportBounds: context.viewportBounds,
            avoiding: context.avoidRects,
            preferredBlankZones: context.preferredBlankZones,
            subjectProximityRect: subjectProx,
            fontSizePt: min(baseFontSize, 22)
        )

        // 兼容仅消费 strokes 的旧调用方：仍在最少冲突处返回安全钳制后的兜底笔迹
        if let shift = findNonCollidingShift(
            for: blockRect,
            avoiding: context.avoidRects,
            preferredBlankZones: blankCandidates,
            in: safeBounds
        ), shift != .zero {
            strokes = translateStrokes(strokes, dx: shift.x, dy: shift.y)
        }
        strokes = clampStrokesToBounds(strokes, bounds: safeBounds)
        let fallbackBounds = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        return WriteInkPlacementOutcome(
            strokes: strokes,
            status: .crowdedNeedsStickyNote,
            placedBounds: fallbackBounds,
            selectedBlankZone: nil,
            effectiveFontSize: fontSize,
            recommendedStickyNoteRect: recommendedSticky
        )
    }

    // MARK: 1B. 最大空白矩形搜索（safeBounds \ avoidRects）与可揭开便签手写合成

    /// 结合 `preferredBlankZones` 与对 `safeBounds \ avoidRects` 的高效 2D 网格最大空白矩形提取（Maximal Empty Rectangles），
    /// 自动发现页面上所有足够写字或绘图的干净留白（左右边距、上下空隙、卡片间空白），去重后按「靠近关联主体 + 可用面积」综合排序。
    public static func computeBlankZoneCandidates(
        in safeBounds: CGRect,
        avoiding avoidRects: [CGRect],
        seededWith preferredBlankZones: [CGRect] = [],
        near proximityRect: CGRect? = nil
    ) -> [CGRect] {
        guard !safeBounds.isNull, safeBounds.width >= 40, safeBounds.height >= 24 else {
            return []
        }

        let obstaclePad: CGFloat = 5.0
        let paddedObstacles: [CGRect] = avoidRects.compactMap { rect in
            guard !rect.isNull, !rect.isEmpty else { return nil }
            let clipped = rect.insetBy(dx: -obstaclePad, dy: -obstaclePad).intersection(safeBounds)
            return (!clipped.isNull && clipped.width > 0.5 && clipped.height > 0.5) ? clipped : nil
        }

        // 若页面完全无障碍物，整个 safeBounds 即为唯一最大空白区
        if paddedObstacles.isEmpty {
            return [safeBounds]
        }

        // 1) 构建坐标压缩（必要时自适应限幅）2D 网格，确保任意障碍物相交的单元一律标为 blocked（严格零重叠）
        func buildCompressedAxis(minVal: CGFloat, maxVal: CGFloat, edges: [CGFloat], maxTicks: Int) -> [CGFloat] {
            var sorted = edges
            sorted.append(minVal)
            sorted.append(maxVal)
            sorted.sort()
            var deduped: [CGFloat] = [minVal]
            let mergeEps: CGFloat = 2.0
            for v in sorted {
                let clamped = min(max(v, minVal), maxVal)
                if clamped - deduped.last! >= mergeEps {
                    deduped.append(clamped)
                }
            }
            if maxVal - deduped.last! > 0.5 {
                deduped.append(maxVal)
            } else {
                deduped[deduped.count - 1] = maxVal
            }
            guard deduped.count > maxTicks else { return deduped }
            // 障碍物极多时按最小步长抽样压缩坐标轴，同时保留精确首尾边界
            let minStep = (maxVal - minVal) / CGFloat(max(maxTicks - 2, 8))
            var compact: [CGFloat] = [minVal]
            for v in deduped.dropFirst().dropLast() {
                if v - compact.last! >= minStep && (maxVal - v) >= minStep * 0.5 {
                    compact.append(v)
                }
            }
            compact.append(maxVal)
            return compact
        }

        var xEdges: [CGFloat] = []
        var yEdges: [CGFloat] = []
        xEdges.reserveCapacity(paddedObstacles.count * 2 + 2)
        yEdges.reserveCapacity(paddedObstacles.count * 2 + 2)
        for obs in paddedObstacles {
            xEdges.append(obs.minX)
            xEdges.append(obs.maxX)
            yEdges.append(obs.minY)
            yEdges.append(obs.maxY)
        }
        let xs = buildCompressedAxis(minVal: safeBounds.minX, maxVal: safeBounds.maxX, edges: xEdges, maxTicks: 64)
        let ys = buildCompressedAxis(minVal: safeBounds.minY, maxVal: safeBounds.maxY, edges: yEdges, maxTicks: 52)

        let cols = xs.count - 1
        let rows = ys.count - 1
        var rawCandidates: [(rect: CGRect, isSeeded: Bool)] = []

        if cols >= 1 && rows >= 1 {
            var blocked = Array(repeating: Array(repeating: false, count: cols), count: rows)
            for r in 0..<rows {
                let y0 = ys[r], y1 = ys[r + 1]
                for c in 0..<cols {
                    let x0 = xs[c], x1 = xs[c + 1]
                    for obs in paddedObstacles {
                        if obs.minX < x1 - 0.1 && obs.maxX > x0 + 0.1
                            && obs.minY < y1 - 0.1 && obs.maxY > y0 + 0.1 {
                            blocked[r][c] = true
                            break
                        }
                    }
                }
            }

            // O(rows * cols) 单调栈柱状图算法：一次性精确提取所有水平与垂直方向均不可继续扩展的最大空白矩形（MER）
            var heights = Array(repeating: 0, count: cols)
            var stack: [(startCol: Int, height: Int)] = []
            stack.reserveCapacity(cols + 1)

            for r in 0..<rows {
                for c in 0..<cols {
                    heights[c] = blocked[r][c] ? 0 : (heights[c] + 1)
                }
                stack.removeAll(keepingCapacity: true)
                for c in 0...cols {
                    let curH = (c < cols) ? heights[c] : 0
                    var start = c
                    while let top = stack.last, top.height > curH {
                        stack.removeLast()
                        let topRow = r - top.height + 1
                        let leftCol = top.startCol
                        let rightCol = c
                        var canExtendDown = false
                        if r + 1 < rows {
                            canExtendDown = true
                            for cc in leftCol..<rightCol {
                                if blocked[r + 1][cc] {
                                    canExtendDown = false
                                    break
                                }
                            }
                        }
                        if !canExtendDown {
                            let rect = CGRect(
                                x: xs[leftCol],
                                y: ys[topRow],
                                width: xs[rightCol] - xs[leftCol],
                                height: ys[r + 1] - ys[topRow]
                            )
                            if rect.width >= 56 && rect.height >= 26 {
                                rawCandidates.append((rect, false))
                            }
                        }
                        start = top.startCol
                    }
                    if curH > 0 && (stack.last?.height ?? 0) < curH {
                        stack.append((start, curH))
                    }
                }
            }
        }

        // 2) 合并外部传入的 preferredBlankZones（仅纳入真实与 avoidRects 零相交的干净种子区）
        for seed in preferredBlankZones {
            let clipped = seed.intersection(safeBounds)
            guard !clipped.isNull, clipped.width >= 56, clipped.height >= 26 else { continue }
            let clean = !avoidRects.contains { !$0.isNull && !$0.isEmpty && clipped.intersects($0) }
            if clean {
                rawCandidates.append((clipped, true))
            }
        }

        guard !rawCandidates.isEmpty else { return [] }

        // 3) 去重与剪枝（剔除被更大空白区完全覆盖或 IoU >= 0.85 的冗余候选）
        rawCandidates.sort { lhs, rhs in
            let lArea = lhs.rect.width * lhs.rect.height
            let rArea = rhs.rect.width * rhs.rect.height
            if abs(lArea - rArea) > 1 { return lArea > rArea }
            return lhs.isSeeded && !rhs.isSeeded
        }

        func rectIoU(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let inter = a.intersection(b)
            guard !inter.isNull, !inter.isEmpty else { return 0 }
            let interArea = inter.width * inter.height
            let unionArea = a.width * a.height + b.width * b.height - interArea
            return unionArea > 0 ? interArea / unionArea : 0
        }

        var unique: [(rect: CGRect, isSeeded: Bool)] = []
        for item in rawCandidates {
            let dominated = unique.contains { kept in
                kept.rect.insetBy(dx: -3, dy: -3).contains(item.rect) || rectIoU(kept.rect, item.rect) >= 0.85
            }
            if !dominated {
                unique.append(item)
            } else if item.isSeeded {
                // 若更大空白区包住了某个种子区，保留更大空白区并继承种子加分标记
                if let idx = unique.firstIndex(where: { $0.rect.insetBy(dx: -3, dy: -3).contains(item.rect) }) {
                    unique[idx].isSeeded = true
                }
            }
        }

        // 4) 综合排序：有关联主体时以「离关联主体边缘最近」为第一优先级（兼顾可用性）；无关联主体时按可用面积降序
        func rankScore(_ item: (rect: CGRect, isSeeded: Bool)) -> CGFloat {
            let r = item.rect
            let usableFactor: CGFloat
            if r.width >= 110 && r.height >= 44 {
                usableFactor = 1.0
            } else if r.width >= 76 && r.height >= 32 {
                usableFactor = 0.68
            } else {
                usableFactor = 0.34
            }
            if let prox = proximityRect {
                let dist = rectEdgeDistance(r, prox)
                let proxScore = 260.0 / (1.0 + dist / 75.0)
                let areaTieBreaker = min(r.width * r.height, 90_000) / 90_000.0 * 38.0
                let alignedHoriz = (r.minX < prox.maxX && r.maxX > prox.minX)
                let alignedVert = (r.minY < prox.maxY && r.maxY > prox.minY)
                let sideBonus: CGFloat = (alignedHoriz || alignedVert) ? 14.0 : 0.0
                let seedBonus: CGFloat = item.isSeeded ? 6.0 : 0.0
                return (proxScore + areaTieBreaker + sideBonus + seedBonus) * usableFactor
            } else {
                let effArea = min(r.width, 540) * min(r.height, 440)
                let widthFactor: CGFloat = r.width >= 110 ? 1.0 : 0.58
                let seedMult: CGFloat = item.isSeeded ? 1.06 : 1.0
                return effArea * widthFactor * seedMult
            }
        }

        unique.sort { rankScore($0) > rankScore($1) }
        return Array(unique.prefix(24).map(\.rect))
    }

    /// 两个矩形边缘之间的最小欧氏距离（相邻或相交为 0），避免用中心距误伤宽大空白区。
    public static func rectEdgeDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let dx = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
        let dy = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
        return hypot(dx, dy)
    }

    /// 在选定的空白矩形 `zone` 内部确定尺寸为 `size` 的子块落位：
    /// 若存在 `proximityRect`，优先靠拢 `zone` 离关联主体最近的一侧边界（留 `breathingGap` 呼吸间距）并沿另一轴对齐，
    /// 绝不把图形或文字扔到空白区远端；无关联主体时按自然左上/请求点或居中落位。
    public static func placeRectHuggingProximity(
        size: CGSize,
        inside zone: CGRect,
        hugging proximityRect: CGRect?,
        fallbackPoint: CGPoint? = nil,
        breathingGap: CGFloat = 14,
        preferTopLeftWhenNoProximity: Bool = false
    ) -> CGRect {
        let w = min(size.width, zone.width)
        let h = min(size.height, zone.height)
        let minX = zone.minX
        let maxX = max(zone.minX, zone.maxX - w)
        let minY = zone.minY
        let maxY = max(zone.minY, zone.maxY - h)

        func clamp(_ val: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            min(max(val, lo), hi)
        }

        if let prox = proximityRect {
            let x: CGFloat
            let y: CGFloat
            if zone.minY >= prox.maxY - 8 {
                // 空白区位于关联主体下方：紧贴顶部向下留呼吸间距，水平中心对齐关联主体
                y = clamp(max(zone.minY, prox.maxY + breathingGap), minY, maxY)
                x = clamp(prox.midX - w * 0.5, minX, maxX)
            } else if zone.maxY <= prox.minY + 8 {
                // 空白区位于关联主体上方：紧贴底部向上留呼吸间距，水平中心对齐关联主体
                y = clamp(min(zone.maxY - h, prox.minY - breathingGap - h), minY, maxY)
                x = clamp(prox.midX - w * 0.5, minX, maxX)
            } else if zone.minX >= prox.maxX - 8 {
                // 空白区位于关联主体右侧：紧贴左沿向右留呼吸间距，垂直中心对齐关联主体
                x = clamp(max(zone.minX, prox.maxX + breathingGap), minX, maxX)
                y = clamp(prox.midY - h * 0.5, minY, maxY)
            } else if zone.maxX <= prox.minX + 8 {
                // 空白区位于关联主体左侧：紧贴右沿向左留呼吸间距，垂直中心对齐关联主体
                x = clamp(min(zone.maxX - w, prox.minX - breathingGap - w), minX, maxX)
                y = clamp(prox.midY - h * 0.5, minY, maxY)
            } else {
                // 斜向相邻：同时向关联主体中心方向靠拢并钳制在空白区内
                x = clamp(prox.midX - w * 0.5, minX, maxX)
                y = clamp(prox.midY - h * 0.5, minY, maxY)
            }
            return CGRect(x: x, y: y, width: w, height: h)
        }

        if preferTopLeftWhenNoProximity {
            if let pt = fallbackPoint,
               zone.insetBy(dx: -80, dy: -80).contains(pt) {
                let y = clamp(pt.y, minY, maxY)
                let x = (pt.x >= minX && pt.x <= maxX) ? pt.x : minX
                return CGRect(x: x, y: y, width: w, height: h)
            }
            return CGRect(x: minX, y: minY, width: w, height: h)
        }

        return CGRect(
            x: clamp(zone.midX - w * 0.5, minX, maxX),
            y: clamp(zone.midY - h * 0.5, minY, maxY),
            width: w,
            height: h
        )
    }

    /// 在可揭开便签内接安全边距内，用 `StrokeSynthesizer` 高清中文单线骨架 + 标准上下分式排版生成原生手写笔迹：
    /// - 按便签可用宽度自动折行；
    /// - 若推导步骤较长则自动撑高便签高度（`finalNoteRect.height`），确保全部内容整齐容纳、零裁切；
    /// - 支持 `startYOffset` 便于 `append` 跨轮续写；
    /// - 坐标系与传入 `noteRect` 完全一致（传 `(0, 0, w, h)` 生成便签局部坐标笔迹，传视口 `frame` 生成视口坐标笔迹）。
    public static func synthesizeStickyNoteInk(
        text: String,
        noteRect rawNoteRect: CGRect,
        headerHeight: CGFloat = StickyNoteAnnotation.headerHeight,
        contentInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) = (14, 22, 18, 20),
        startYOffset: CGFloat? = nil,
        fontSizePt: CGFloat = 21,
        colorHex: String? = nil,
        tool: RealtimeInkTool = .pen,
        lineWidth: Double? = nil,
        maxNoteHeight: CGFloat? = nil,
        externalGlyphProvider: ExternalGlyphProvider? = nil
    ) -> StickyNoteInkSynthesisResult {
        let baseNoteRect = CGRect(
            x: rawNoteRect.minX,
            y: rawNoteRect.minY,
            width: max(160, rawNoteRect.width),
            height: max(120, rawNoteRect.height)
        )
        let cleanedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTop = max(contentInsets.top, 10.0)
        let safeBottom = max(contentInsets.bottom, 14.0)
        let safeLeft = min(max(contentInsets.left, 18.0), max(18.0, baseNoteRect.width * 0.28))
        let safeRight = min(max(contentInsets.right, 16.0), max(16.0, baseNoteRect.width * 0.24))
        let baseStartY = baseNoteRect.minY + headerHeight + safeTop
        let effectiveStartY = startYOffset.map { max(baseStartY, baseNoteRect.minY + $0) } ?? baseStartY

        guard !cleanedText.isEmpty else {
            return StickyNoteInkSynthesisResult(
                strokes: [],
                finalNoteRect: baseNoteRect,
                inkBounds: .null,
                effectiveFontSize: fontSizePt,
                nextCursorY: effectiveStartY - baseNoteRect.minY,
                didExpandHeight: false
            )
        }

        let resolvedColor = normalizeColorHex(colorHex, fallback: "#1E3A6E")
        let fallbackProvider = externalGlyphProvider ?? defaultCoreTextGlyphProvider
        let estimatedLineWidth = lineWidth.map { CGFloat(min(max($0, 0.9), 6.0)) }
            ?? CGFloat(max(1.35, min(2.8, Double(fontSizePt) * 0.072)))
        let strokePad = ceil(estimatedLineWidth * 0.65) + 1.0
        let innerMinX = baseNoteRect.minX + safeLeft + strokePad
        let innerMaxWidth = max(72, baseNoteRect.width - safeLeft - safeRight - strokePad * 2)
        let lines = MathInkParser.splitLogicalLines(cleanedText)

        func renderAt(fontSize: CGFloat) -> (strokes: [SynthesizedStroke], bounds: CGRect, endCursorY: CGFloat) {
            let clampedExplicitLW: CGFloat? = lineWidth.map { CGFloat(min(max($0, 0.9), 6.0)) }
            let mathLineWidth = clampedExplicitLW ?? CGFloat(max(1.35, min(2.8, Double(fontSize) * 0.072)))
            let cjkLineWidth = clampedExplicitLW ?? min(2.6, max(1.15, fontSize * 0.066))

            var out: [SynthesizedStroke] = []
            var cursorY = effectiveStartY
            for rawLine in lines {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    cursorY += fontSize * 0.95
                    continue
                }
                let nodes = MathInkParser.parse(trimmed)
                let layout = MathInkLayoutEngine.layoutStyled(
                    nodes: nodes,
                    origin: CGPoint(x: innerMinX, y: cursorY),
                    fontSize: fontSize,
                    maxWidth: innerMaxWidth,
                    glyphProvider: fallbackProvider
                )
                for path in layout.styledPaths where !path.points.isEmpty {
                    out.append(buildHandwritingStroke(
                        points: path.points,
                        tool: tool,
                        colorHex: resolvedColor,
                        lineWidth: path.isCJK ? cjkLineWidth : mathLineWidth,
                        fineResampling: path.isCJK
                    ))
                }
                cursorY += max(layout.bounds.height + fontSize * 0.44, fontSize * 1.40)
            }
            let bounds = out.reduce(CGRect.null) { $0.union($1.boundingRect) }
            return (out, bounds, cursorY)
        }

        var effectiveFont = min(max(fontSizePt, 14), 42)
        var rendered = renderAt(fontSize: effectiveFont)

        // 若单行宽分式/长公式略宽于便签内容区，先温和缩字（底线 15pt）确保绝不冲出便签右边距
        if !rendered.bounds.isNull && rendered.bounds.width > innerMaxWidth + 2 && effectiveFont > 15.5 {
            let ratio = max(15.0 / effectiveFont, (innerMaxWidth / max(rendered.bounds.width, 1)) * 0.95)
            if ratio < 0.97 {
                effectiveFont = max(15.0, (effectiveFont * ratio).rounded(.down))
                rendered = renderAt(fontSize: effectiveFont)
            }
        }

        // 若提供了最大高度上限且略超，尝试先温和微缩字号（底线 16pt）再按实际需求撑高便签避免裁切
        if let maxH = maxNoteHeight, !rendered.bounds.isNull {
            let neededH = (rendered.bounds.maxY - baseNoteRect.minY) + safeBottom
            if neededH > maxH && effectiveFont > 16.5 {
                let availInkH = max(48, maxH - (effectiveStartY - baseNoteRect.minY) - safeBottom)
                let scale = max(16.0 / effectiveFont, sqrt(availInkH / max(rendered.bounds.height, 1)) * 0.95)
                if scale < 0.96 {
                    effectiveFont = max(16.0, (effectiveFont * scale).rounded(.down))
                    rendered = renderAt(fontSize: effectiveFont)
                }
            }
        }

        // 左边距守卫与续写 Y 锚定保底适配：严禁将内容向左推破 safeLeft，也严禁在 append 时把续写笔迹居中拉回旧内容之上
        let safeMinX = baseNoteRect.minX + safeLeft
        let safeMaxX = max(safeMinX + 60.0, baseNoteRect.maxX - safeRight)
        let safeMinY = startYOffset != nil
            ? effectiveStartY
            : (baseNoteRect.minY + headerHeight + max(8.0, safeTop * 0.6))

        var fittedStrokes = rendered.strokes
        let usableW = max(60.0, safeMaxX - safeMinX)
        let rawBounds = fittedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        if !rawBounds.isNull, !rawBounds.isEmpty {
            if rawBounds.width > usableW + 0.5 {
                let targetMinX = safeMinX + min(strokePad, 2.0)
                let availW = max(48.0, safeMaxX - targetMinX)
                let fitScale = max(0.25, min(1.0, availW / rawBounds.width))
                let pivot = CGPoint(x: rawBounds.minX, y: rawBounds.minY)
                let targetMinY = max(rawBounds.minY, safeMinY)
                fittedStrokes = transformStrokes(
                    fittedStrokes,
                    scale: fitScale,
                    pivot: pivot,
                    dx: targetMinX - rawBounds.minX,
                    dy: targetMinY - rawBounds.minY
                )
            } else {
                if rawBounds.minX < safeMinX {
                    fittedStrokes = translateStrokes(fittedStrokes, dx: safeMinX - rawBounds.minX, dy: 0)
                }
                let afterLeft = fittedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                if !afterLeft.isNull && afterLeft.maxX > safeMaxX + 0.5 {
                    let overflow = afterLeft.maxX - safeMaxX
                    let leftSlack = max(0.0, afterLeft.minX - safeMinX)
                    if overflow <= leftSlack {
                        fittedStrokes = translateStrokes(fittedStrokes, dx: -overflow, dy: 0)
                    } else {
                        if leftSlack > 0.1 {
                            fittedStrokes = translateStrokes(fittedStrokes, dx: -leftSlack, dy: 0)
                        }
                        let shifted = fittedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
                        if !shifted.isNull && shifted.maxX > safeMaxX + 0.5 {
                            let availFromMinX = max(48.0, safeMaxX - shifted.minX)
                            let fitScale = max(0.25, min(1.0, availFromMinX / max(shifted.width, 1.0)))
                            fittedStrokes = transformStrokes(
                                fittedStrokes,
                                scale: fitScale,
                                pivot: CGPoint(x: shifted.minX, y: shifted.minY),
                                dx: 0,
                                dy: 0
                            )
                        }
                    }
                }
            }

            let afterHoriz = fittedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !afterHoriz.isNull && afterHoriz.minY < safeMinY {
                fittedStrokes = translateStrokes(fittedStrokes, dx: 0, dy: safeMinY - afterHoriz.minY)
            }
        }

        let finalBounds = fittedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let neededHeight: CGFloat = finalBounds.isNull
            ? baseNoteRect.height
            : ceil((finalBounds.maxY - baseNoteRect.minY) + safeBottom)
        let finalHeight = max(baseNoteRect.height, neededHeight)
        let finalNoteRect = CGRect(
            x: baseNoteRect.minX,
            y: baseNoteRect.minY,
            width: baseNoteRect.width,
            height: finalHeight
        )
        let nextCursorY: CGFloat = finalBounds.isNull
            ? (effectiveStartY - finalNoteRect.minY)
            : (finalBounds.maxY - finalNoteRect.minY) + max(10, effectiveFont * 0.44)

        return StickyNoteInkSynthesisResult(
            strokes: fittedStrokes,
            finalNoteRect: finalNoteRect,
            inkBounds: finalBounds,
            effectiveFontSize: effectiveFont,
            nextCursorY: nextCursorY,
            didExpandHeight: finalHeight > baseNoteRect.height + 0.5
        )
    }

    /// 在可揭开便签内部局部画布（`.localBody`）直接绘制简图或坐标系（支持 `drawAxesPlot` / `drawShape` / `drawPolyline`），
    /// 自动贴合便签宽度、紧接 `startYOffset` 下方并自适应撑高便签，零裁切。
    public static func synthesizeStickyNoteDiagram(
        action: RealtimeCanvasAction,
        noteRect rawNoteRect: CGRect,
        headerHeight: CGFloat = 0,
        contentInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) = (14, 22, 18, 20),
        startYOffset: CGFloat? = nil,
        typography: SpatialLayoutDirective.Typography? = nil,
        externalGlyphProvider: ExternalGlyphProvider? = nil
    ) -> StickyNoteInkSynthesisResult {
        let baseNoteRect = CGRect(
            x: rawNoteRect.minX,
            y: rawNoteRect.minY,
            width: max(160, rawNoteRect.width),
            height: max(120, rawNoteRect.height)
        )
        let baseStartY = baseNoteRect.minY + headerHeight + max(contentInsets.top, 10.0)
        let effectiveStartY = startYOffset.map { max(baseStartY, baseNoteRect.minY + $0) } ?? baseStartY
        let safeLeft = min(max(contentInsets.left, 18.0), max(18.0, baseNoteRect.width * 0.28))
        let safeRight = min(max(contentInsets.right, 16.0), max(16.0, baseNoteRect.width * 0.24))
        let innerW = max(96, baseNoteRect.width - safeLeft - safeRight)
        let targetH = min(230, max(130, innerW * 0.68))
        let diagramBox = CGRect(
            x: baseNoteRect.minX + safeLeft,
            y: effectiveStartY,
            width: innerW,
            height: targetH
        )

        let rawStrokes: [SynthesizedStroke]
        switch action {
        case .drawAxesPlot(var plotCmd):
            plotCmd.bounds = RealtimeNormRect(x: 0, y: 0, width: 1, height: 1)
            if let lw = typography?.clampedLineWidth {
                plotCmd.lineWidth = Double(lw)
            }
            let localCtx = StrokeSynthesisAnchorContext(
                viewportBounds: diagramBox,
                defaultColorHex: typography?.colorHex ?? "#1E4FB8",
                safeContentBounds: diagramBox,
                allowOverlayOnExistingContent: true,
                canvasClipBounds: diagramBox,
                layoutDirective: typography.map { SpatialLayoutDirective(placementMode: .none, typography: $0) }
            )
            rawStrokes = synthesizeAxesPlot(plotCmd, context: localCtx, externalGlyphProvider: externalGlyphProvider)

        case .drawShape, .drawPolyline:
            let virtualVP = CGRect(x: 0, y: 0, width: 1000, height: 750)
            let virtualCtx = StrokeSynthesisAnchorContext(
                viewportBounds: virtualVP,
                defaultColorHex: typography?.colorHex ?? "#1E4FB8",
                safeContentBounds: virtualVP,
                allowOverlayOnExistingContent: true,
                canvasClipBounds: virtualVP,
                layoutDirective: typography.map { SpatialLayoutDirective(placementMode: .none, typography: $0) }
            )
            let unscaled = synthesize(action: action, context: virtualCtx, externalGlyphProvider: externalGlyphProvider)
            let rawBounds = unscaled.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !unscaled.isEmpty, !rawBounds.isNull, !rawBounds.isEmpty {
                // 便签中首幅多边形给外接圆预留真实边距，尤其避免直角三角形的外接圆顶端被裁。
                let vertices: [CGPoint]
                switch action {
                case .drawShape(let c) where c.kind == .polygon: vertices = resolvedPolygonCorners(for: c, in: virtualVP)
                case .drawShape(let c) where c.kind == .rect: vertices = resolvedRectCorners(for: c, in: virtualVP)
                case .drawPolyline(let c):
                    let path = classifyPolylineForRendering(c.points.map { $0.toPoint(in: virtualVP) }, tool: c.tool)
                    vertices = path.mode == .closedPolygon ? path.corners : []
                default: vertices = []
                }
                var footprint = rawBounds
                if let circle = PolygonCircleConstruction.circumcircle.resolve(vertices: vertices),
                   circle.radius <= max(rawBounds.width, rawBounds.height) {
                    footprint = footprint.union(circle.bounds)
                }
                let fit = fitGeometryTransformPublic(from: footprint, into: diagramBox, allowUpscale: true)
                rawStrokes = transformStrokes(unscaled, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
            } else {
                rawStrokes = []
            }

        default:
            rawStrokes = []
        }

        let clampedStrokes = clampStrokesToBounds(rawStrokes, bounds: diagramBox)
        let finalBounds = clampedStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let neededHeight: CGFloat = finalBounds.isNull
            ? baseNoteRect.height
            : ceil((finalBounds.maxY - baseNoteRect.minY) + contentInsets.bottom)
        let finalHeight = max(baseNoteRect.height, neededHeight)
        let finalNoteRect = CGRect(
            x: baseNoteRect.minX,
            y: baseNoteRect.minY,
            width: baseNoteRect.width,
            height: finalHeight
        )
        let nextCursorY: CGFloat = finalBounds.isNull
            ? (effectiveStartY - finalNoteRect.minY)
            : (finalBounds.maxY - finalNoteRect.minY) + 14.0

        return StickyNoteInkSynthesisResult(
            strokes: clampedStrokes,
            finalNoteRect: finalNoteRect,
            inkBounds: finalBounds,
            effectiveFontSize: typography?.clampedFontSize ?? 20,
            nextCursorY: nextCursorY,
            didExpandHeight: finalHeight > baseNoteRect.height + 0.5
        )
    }

    /// 计算密集页面或显式贴便签时的最优便签位置与自适应尺寸：
    /// 1) 根据内容行数与长度自适应宽高（确保容纳完整推导不拥挤）；
    /// 2) 若存在关联算式/题目 `subjectProximityRect`，优先贴在关联算式正下方或紧邻侧边（重罚遮盖关联算式本身，让原算式清晰可见对照推导）；
    /// 3) 若存在能容下整张便签的干净空白区则优先零遮挡放置，否则在 `safeBounds` 中挑选总遮挡面积最小且最靠近关联主体的位置。
    public static func computeRecommendedStickyNoteRect(
        forText text: String,
        preferredAnchor: RealtimeNormPoint? = nil,
        preferredSize: CGSize? = nil,
        in safeBounds: CGRect,
        viewportBounds: CGRect,
        avoiding avoidRects: [CGRect],
        preferredBlankZones: [CGRect] = [],
        subjectProximityRect: CGRect? = nil,
        fontSizePt: CGFloat = 21,
        headerHeight: CGFloat = StickyNoteAnnotation.headerHeight
    ) -> CGRect {
        let maxW = max(180, min(460, safeBounds.width - 16))
        let maxH = max(140, min(620, safeBounds.height - 16))

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineCount = max(1, trimmed.components(separatedBy: .newlines).count)
        let defaultW: CGFloat = {
            if lineCount >= 5 || trimmed.count >= 85 {
                return min(maxW, max(280, safeBounds.width * 0.44))
            }
            if lineCount >= 3 || trimmed.count >= 36 {
                return min(maxW, max(250, safeBounds.width * 0.38))
            }
            return min(maxW, max(220, safeBounds.width * 0.34))
        }()

        let noteW = min(maxW, max(180, preferredSize?.width ?? defaultW))
        let measuredH: CGFloat = {
            if let explicitH = preferredSize?.height {
                return min(maxH, max(130, explicitH))
            }
            let probe = synthesizeStickyNoteInk(
                text: trimmed.isEmpty ? "解题过程" : trimmed,
                noteRect: CGRect(x: 0, y: 0, width: noteW, height: 170),
                headerHeight: headerHeight,
                fontSizePt: fontSizePt,
                maxNoteHeight: maxH
            )
            return min(maxH, max(150, probe.finalNoteRect.height))
        }()
        let noteSize = CGSize(width: noteW, height: measuredH)

        // 若模型显式指定了 anchor，尊重并安全钳制在 safeBounds 内
        if let anchor = preferredAnchor {
            let pt = anchor.toPoint(in: viewportBounds)
            let x = min(max(pt.x, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - noteSize.width))
            let y = min(max(pt.y, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - noteSize.height))
            return CGRect(origin: CGPoint(x: x, y: y), size: noteSize)
        }

        // 1) 若页面有足够放整张便签的干净空白区，直接放在最靠近关联主体的干净空白处（零遮挡！）
        let blanks = computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: avoidRects,
            seededWith: preferredBlankZones,
            near: subjectProximityRect
        )
        for zone in blanks {
            if zone.width >= noteSize.width + 6 && zone.height >= noteSize.height + 6 {
                let inner = zone.insetBy(dx: 3, dy: 3)
                let placed = placeRectHuggingProximity(
                    size: noteSize,
                    inside: inner,
                    hugging: subjectProximityRect,
                    breathingGap: 14
                )
                return placed
            }
        }

        // 2) 密集页面：生成关联主体紧邻候选（正下方 / 右侧 / 左侧 / 上方）+ 7×7 网格，挑选不盖原算式且总遮挡最小的落位
        var candidates: [CGRect] = []
        let clampOrigin: (CGFloat, CGFloat) -> CGPoint = { rx, ry in
            CGPoint(
                x: min(max(rx, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - noteSize.width)),
                y: min(max(ry, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - noteSize.height))
            )
        }

        if let prox = subjectProximityRect {
            let gap: CGFloat = 12
            // 正下方（居中 / 左对齐）
            candidates.append(CGRect(origin: clampOrigin(prox.midX - noteSize.width * 0.5, prox.maxY + gap), size: noteSize))
            candidates.append(CGRect(origin: clampOrigin(prox.minX, prox.maxY + gap), size: noteSize))
            // 紧邻右侧 / 左侧 / 正上方
            candidates.append(CGRect(origin: clampOrigin(prox.maxX + gap, prox.minY), size: noteSize))
            candidates.append(CGRect(origin: clampOrigin(prox.minX - gap - noteSize.width, prox.minY), size: noteSize))
            candidates.append(CGRect(origin: clampOrigin(prox.midX - noteSize.width * 0.5, prox.minY - gap - noteSize.height), size: noteSize))
        }

        let gridX = 6, gridY = 6
        let spanX = max(0, safeBounds.width - noteSize.width)
        let spanY = max(0, safeBounds.height - noteSize.height)
        for iy in 0...gridY {
            for ix in 0...gridX {
                let x = safeBounds.minX + spanX * CGFloat(ix) / CGFloat(gridX)
                let y = safeBounds.minY + spanY * CGFloat(iy) / CGFloat(gridY)
                candidates.append(CGRect(origin: CGPoint(x: x, y: y), size: noteSize))
            }
        }

        var bestRect = candidates.first ?? CGRect(origin: safeBounds.origin, size: noteSize)
        var bestPenalty: CGFloat = .greatestFiniteMagnitude

        for cand in candidates {
            var bgOverlap: CGFloat = 0
            for obs in avoidRects {
                let inter = cand.intersection(obs)
                if !inter.isNull && !inter.isEmpty {
                    bgOverlap += inter.width * inter.height
                }
            }
            var subjectOverlap: CGFloat = 0
            var distPenalty: CGFloat = 0
            if let prox = subjectProximityRect {
                let inter = cand.intersection(prox)
                if !inter.isNull && !inter.isEmpty {
                    subjectOverlap = inter.width * inter.height
                }
                distPenalty = rectEdgeDistance(cand, prox) * 42.0
            } else {
                // 无关联主体时轻微偏好右侧偏下，避免一上来盖住左上角标题
                let prefX = safeBounds.maxX - noteSize.width - 12
                let prefY = safeBounds.minY + safeBounds.height * 0.25
                distPenalty = hypot(cand.minX - prefX, cand.minY - prefY) * 8.0
            }
            let penalty = bgOverlap + subjectOverlap * 7.5 + distPenalty
            if penalty < bestPenalty {
                bestPenalty = penalty
                bestRect = cand
            }
        }
        return bestRect
    }

    private static func overlapFraction(of rect: CGRect, with avoidRects: [CGRect]) -> CGFloat {
        let area = max(rect.width * rect.height, 1)
        var total: CGFloat = 0
        for r in avoidRects {
            let inter = rect.intersection(r)
            if !inter.isNull && !inter.isEmpty {
                total += inter.width * inter.height
            }
        }
        return min(1.0, total / area)
    }

    private static func clampShiftInside(rect: CGRect, safeBounds: CGRect) -> CGPoint {
        guard !rect.isNull, !rect.isEmpty else { return .zero }
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if rect.width <= safeBounds.width {
            if rect.minX < safeBounds.minX { dx = safeBounds.minX - rect.minX }
            else if rect.maxX > safeBounds.maxX { dx = safeBounds.maxX - rect.maxX }
        } else if rect.minX < safeBounds.minX {
            dx = safeBounds.minX - rect.minX
        }
        if rect.height <= safeBounds.height {
            if rect.minY < safeBounds.minY { dy = safeBounds.minY - rect.minY }
            else if rect.maxY > safeBounds.maxY { dy = safeBounds.maxY - rect.maxY }
        } else if rect.maxY > safeBounds.maxY {
            dy = safeBounds.maxY - rect.maxY
        }
        return CGPoint(x: dx, y: dy)
    }

    private static func findNonCollidingShift(
        for block: CGRect,
        avoiding avoidRects: [CGRect],
        preferredBlankZones: [CGRect] = [],
        in safeBounds: CGRect
    ) -> CGPoint? {
        guard !block.isNull, !block.isEmpty else { return nil }
        let padX: CGFloat = 8
        let padY: CGFloat = 8
        func collides(_ rect: CGRect) -> Bool {
            let expanded = rect.insetBy(dx: -padX, dy: -padY)
            return avoidRects.contains { expanded.intersects($0) }
        }
        func insideSafe(_ rect: CGRect) -> Bool {
            rect.minX >= safeBounds.minX - 1
                && rect.maxX <= safeBounds.maxX + 1
                && rect.minY >= safeBounds.minY - 1
                && rect.maxY <= safeBounds.maxY + 1
        }
        if insideSafe(block) && !collides(block) {
            return .zero
        }

        let rowStep = max(block.height + 16, 40)
        let colStep = max(block.width + 22, 148)

        var candidates: [CGPoint] = []
        // 0) 若仅仅是越界（如贴近底部按钮带），先尝试最小拉回安全区
        let baseClamp = clampShiftInside(rect: block, safeBounds: safeBounds)
        if baseClamp != .zero {
            candidates.append(baseClamp)
        }
        // 1) 优先垂直向下依次顺排（最符合白板逐行推导习惯）
        for step in 1...8 {
            candidates.append(CGPoint(x: baseClamp.x, y: baseClamp.y + CGFloat(step) * rowStep))
        }
        // 2) 其次尝试垂直向上（避免掉到底部导航栏时立刻向上找空行）
        for step in 1...8 {
            candidates.append(CGPoint(x: baseClamp.x, y: baseClamp.y - CGFloat(step) * rowStep))
        }
        // 3) 优先考察页面扫描出的真实无字空白区（clipped to safeBounds）
        for rawZone in preferredBlankZones {
            let zone = rawZone.intersection(safeBounds).insetBy(dx: 8, dy: 8)
            guard !zone.isNull, zone.width >= 40, zone.height >= 24 else { continue }
            let targetX = min(max(zone.minX, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - block.width))
            let targetY = min(max(zone.minY, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - block.height))
            candidates.append(CGPoint(x: targetX - block.minX, y: targetY - block.minY))
            // 也尝试空白区中部偏上
            let midX = min(max(zone.midX - block.width * 0.5, safeBounds.minX), max(safeBounds.minX, safeBounds.maxX - block.width))
            let midY = min(max(zone.midY - block.height * 0.5, safeBounds.minY), max(safeBounds.minY, safeBounds.maxY - block.height))
            candidates.append(CGPoint(x: midX - block.minX, y: midY - block.minY))
        }
        // 4) 若上下与优先空白均满，尝试向右/向左换列，并配竖向偏移
        for dx in [colStep, -colStep, colStep * 2, -colStep * 2] {
            for row in [0, 1, -1, 2, -2, -3, 3] {
                candidates.append(CGPoint(x: baseClamp.x + dx, y: baseClamp.y + CGFloat(row) * rowStep))
            }
        }

        for shift in candidates {
            let moved = block.offsetBy(dx: shift.x, dy: shift.y)
            if insideSafe(moved) && !collides(moved) {
                return shift
            }
        }

        // 兜底：在安全可视区网格采样找与所有避让区交集面积最小且距离原位最近的位移
        var bestShift: CGPoint?
        var bestScore: CGFloat = .greatestFiniteMagnitude
        var gridCandidates = candidates
        let stepsX = 6, stepsY = 6
        let spanX = max(0, safeBounds.width - block.width)
        let spanY = max(0, safeBounds.height - block.height)
        for iy in 0...stepsY {
            for ix in 0...stepsX {
                let tx = safeBounds.minX + spanX * CGFloat(ix) / CGFloat(stepsX)
                let ty = safeBounds.minY + spanY * CGFloat(iy) / CGFloat(stepsY)
                gridCandidates.append(CGPoint(x: tx - block.minX, y: ty - block.minY))
            }
        }
        for shift in gridCandidates {
            let moved = block.offsetBy(dx: shift.x, dy: shift.y)
            guard insideSafe(moved) else { continue }
            let area = avoidRects.reduce(CGFloat(0)) { acc, r in
                let inter = moved.intersection(r)
                return acc + (inter.isNull ? 0 : inter.width * inter.height)
            }
            let distPenalty = hypot(shift.x, shift.y) * 0.08
            let score = area + distPenalty
            if score < bestScore {
                bestScore = score
                bestShift = shift
            }
        }
        return bestShift ?? (baseClamp != .zero ? baseClamp : nil)
    }

    /// 供 `draw_shape`、`draw_polyline` 与成组几何图元使用的刚体避让位移求解器：
    /// 结合 `computeBlankZoneCandidates` 与关联主体就近原则，仅当图形压住已有配图/正文/滑块、超出安全区，或远离关联算式而近旁有干净空白区时，
    /// 自动落位到离关联主体最近且零重叠的空白区（并向主体一侧靠拢对齐）。
    public static func resolveNonOverlappingGeometryShift(
        for block: CGRect,
        avoiding avoidRects: [CGRect],
        preferredBlankZones: [CGRect],
        safeBounds: CGRect,
        subjectProximityRect: CGRect? = nil
    ) -> CGPoint {
        resolveNonOverlappingGeometryTransform(
            for: block,
            avoiding: avoidRects,
            preferredBlankZones: preferredBlankZones,
            safeBounds: safeBounds,
            subjectProximityRect: subjectProximityRect,
            allowScaleDown: false
        ).shift
    }

    /// 将非空但宽或高为 0 的直线包围盒补足为至少 2pt 厚度，防止水平/垂直边被 `CGRect.isEmpty` 误跳过。
    internal static func nonEmptyGeometryRect(_ rect: CGRect) -> CGRect {
        guard !rect.isNull else { return rect }
        let minDim: CGFloat = 2.0
        var r = rect
        if r.width < minDim {
            let cx = r.midX
            r = CGRect(x: cx - minDim * 0.5, y: r.minY, width: minDim, height: r.height)
        }
        if r.height < minDim {
            let cy = r.midY
            r = CGRect(x: r.minX, y: cy - minDim * 0.5, width: r.width, height: minDim)
        }
        return r
    }

    /// 支持就近微缩（仅当紧邻关联主体的空白区略窄于原图宽/高时按 `0.62~1.0` 等比微缩以就近落位）的几何图元避让求解器。
    public static func resolveNonOverlappingGeometryTransform(
        for rawBlock: CGRect,
        avoiding avoidRects: [CGRect],
        preferredBlankZones: [CGRect],
        safeBounds: CGRect,
        subjectProximityRect: CGRect? = nil,
        allowScaleDown: Bool = true
    ) -> (scale: CGFloat, pivot: CGPoint, shift: CGPoint) {
        let identity: (CGFloat, CGPoint, CGPoint) = (1.0, .zero, .zero)
        guard !rawBlock.isNull else { return identity }
        let block = nonEmptyGeometryRect(rawBlock)
        guard !block.isEmpty else { return identity }

        let currentOverlap = overlapFraction(of: block, with: avoidRects)
        let outOfSafe = block.minX < safeBounds.minX - 2
            || block.maxX > safeBounds.maxX + 2
            || block.minY < safeBounds.minY - 2
            || block.maxY > safeBounds.maxY + 2
        let farFromSubject = subjectProximityRect.map { rectEdgeDistance(block, $0) > 130 } ?? false

        // 未压住已有元素、完全在安全区内且不远离关联主体 -> 保持原位
        if currentOverlap <= 0.05 && !outOfSafe && !farFromSubject {
            return identity
        }

        let blankZones = computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: avoidRects,
            seededWith: preferredBlankZones,
            near: subjectProximityRect
        )
        let pivot = CGPoint(x: block.midX, y: block.midY)

        var bestTransform: (scale: CGFloat, pivot: CGPoint, shift: CGPoint, rect: CGRect, overlap: CGFloat, score: CGFloat)?

        for rawZone in blankZones {
            let zone = rawZone.intersection(safeBounds).insetBy(dx: 8, dy: 8)
            guard !zone.isNull, zone.width >= 52, zone.height >= 40 else { continue }

            let fitScaleW = zone.width / max(block.width, 1)
            let fitScaleH = zone.height / max(block.height, 1)
            let neededScale = min(1.0, min(fitScaleW, fitScaleH))
            let appliedScale: CGFloat
            if neededScale >= 0.99 {
                appliedScale = 1.0
            } else if allowScaleDown && neededScale >= 0.60 {
                appliedScale = neededScale
            } else if !allowScaleDown {
                // 刚体平移模式下，若空白区放不下原宽原高，仍可考察最小偏移（但扣分）
                appliedScale = 1.0
            } else {
                continue
            }

            let scaledSize = CGSize(width: block.width * appliedScale, height: block.height * appliedScale)
            guard scaledSize.width <= zone.width + 1 || !allowScaleDown,
                  scaledSize.height <= zone.height + 1 || !allowScaleDown else {
                continue
            }

            let placed = placeRectHuggingProximity(
                size: scaledSize,
                inside: zone,
                hugging: subjectProximityRect,
                breathingGap: 14
            )
            let clampedShift = clampShiftInside(rect: placed, safeBounds: safeBounds)
            let finalRect = placed.offsetBy(dx: clampedShift.x, dy: clampedShift.y)
            let ov = overlapFraction(of: finalRect, with: avoidRects)

            let score: CGFloat
            if let prox = subjectProximityRect {
                let dist = rectEdgeDistance(finalRect, prox)
                let proxTerm = 380.0 / (1.0 + dist / 80.0)
                let scaleTerm = appliedScale * 75.0
                let areaTie = min(zone.width * zone.height, 80_000) / 80_000.0 * 24.0
                score = proxTerm + scaleTerm + areaTie - ov * 560.0
            } else {
                let fitRatio = min(1.0, zone.width / max(block.width, 1)) * min(1.0, zone.height / max(block.height, 1))
                let distFromOrig = hypot(finalRect.midX - block.midX, finalRect.midY - block.midY)
                score = fitRatio * 140.0 + appliedScale * 60.0 + min(zone.width * zone.height, 90_000) / 4000.0 - ov * 500.0 - distFromOrig * 0.08
            }

            let shift = CGPoint(x: finalRect.midX - block.midX, y: finalRect.midY - block.midY)
            if bestTransform == nil || score > bestTransform!.score {
                bestTransform = (appliedScale, pivot, shift, finalRect, ov, score)
            }
        }

        if let best = bestTransform {
            if currentOverlap <= 0.05 && !outOfSafe, let prox = subjectProximityRect {
                // 仅当新位置同样零重叠且显著更靠近关联主体时才迁移
                if best.overlap <= 0.02 && rectEdgeDistance(best.rect, prox) + 60 < rectEdgeDistance(block, prox) {
                    return (best.scale, best.pivot, best.shift)
                }
                return identity
            }
            if best.overlap < currentOverlap * 0.70 || (outOfSafe && best.overlap <= 0.10) || best.overlap <= 0.02 {
                return (best.scale, best.pivot, best.shift)
            }
        }

        // 2) 其次在安全可视区内搜索无重叠刚体位移
        if let shift = findNonCollidingShift(
            for: block,
            avoiding: avoidRects,
            preferredBlankZones: blankZones,
            in: safeBounds
        ) {
            let moved = block.offsetBy(dx: shift.x, dy: shift.y)
            if overlapFraction(of: moved, with: avoidRects) < currentOverlap || outOfSafe {
                return (1.0, .zero, shift)
            }
        }

        let clamp = clampShiftInside(rect: block, safeBounds: safeBounds)
        return (1.0, .zero, clamp)
    }

    /// 显式覆盖 / 荧光高亮 / laser_center / 页面已有元素圈画标注的保底防裁切硬边界：
    /// - 若宿主显式给定真实画布裁切边 `canvasClipBounds`（如纸张 `pageCanvas` 外沿），严格收在其内；
    /// - 若宿主未给 `canvasClipBounds`，但 `safeContentBounds` 代表横屏居中窄纸面（左右缩进 > 10% 视口宽），保留纸面左右硬边界；
    /// - 对铺满全视口的 HTML 课件，直接使用视口内缩 10pt，绝不用 `defaultHTMLSafeBounds(y <= 0.84, x <= 0.94)` 把屏幕下部或右侧已有公式上的红圈强行顶偏！
    internal static func hardClipGuardBounds(for context: StrokeSynthesisAnchorContext) -> CGRect {
        let vp = context.viewportBounds
        let padX = min(10, vp.width * 0.02)
        let padY = min(10, vp.height * 0.02)
        let vpInset = vp.insetBy(dx: padX, dy: padY)
        if let clip = context.canvasClipBounds, !clip.isNull, clip.width >= 40, clip.height >= 40 {
            let inter = clip.intersection(vp)
            if !inter.isNull, inter.width >= 40, inter.height >= 40 {
                return inter
            }
        }
        if let safe = context.safeContentBounds, !safe.isNull, safe.width >= 40, safe.height >= 40 {
            let isNarrowPaperSurface = (safe.minX > vp.minX + vp.width * 0.10)
                || (safe.maxX < vp.maxX - vp.width * 0.10)
            if isNarrowPaperSurface {
                let relaxed = safe.insetBy(dx: -8, dy: -8).intersection(vpInset)
                if !relaxed.isNull, relaxed.width >= 40, relaxed.height >= 40 {
                    return relaxed
                }
            }
        }
        return vpInset
    }

    internal static func clampStrokesToBoundsPublic(_ strokes: [SynthesizedStroke], bounds: CGRect) -> [SynthesizedStroke] {
        clampStrokesToBounds(strokes, bounds: bounds)
    }

    /// 优先整组刚体平移回到目标边界内；若单组图形自身宽高仍超出目标边界，先按中心等比缩放入框（严禁逐点 y 钳制把三角形/正方形/八边形底部压扁成一堆叠加水平线！），最后仅做浮点误差保护。
    private static func clampStrokesToBounds(_ strokes: [SynthesizedStroke], bounds: CGRect) -> [SynthesizedStroke] {
        guard !strokes.isEmpty, !bounds.isNull, bounds.width >= 10, bounds.height >= 10 else {
            return strokes
        }
        var result = strokes
        let rect = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
        guard !rect.isNull else { return result }

        if rect.width > bounds.width + 0.5 || rect.height > bounds.height + 0.5 {
            let scaleX = rect.width > 0.5 ? (bounds.width * 0.96) / rect.width : 1.0
            let scaleY = rect.height > 0.5 ? (bounds.height * 0.96) / rect.height : 1.0
            let uniformScale = max(0.15, min(1.0, min(scaleX, scaleY)))
            let pivot = CGPoint(x: rect.midX, y: rect.midY)
            let dx = bounds.midX - rect.midX
            let dy = bounds.midY - rect.midY
            result = transformStrokes(result, scale: uniformScale, pivot: pivot, dx: dx, dy: dy)
        }

        let afterScale = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
        if !afterScale.isNull {
            let shift = clampShiftInside(rect: afterScale, safeBounds: bounds)
            if shift != .zero {
                result = translateStrokes(result, dx: shift.x, dy: shift.y)
            }
        }

        let after = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
        if !after.isNull,
           (after.minX < bounds.minX - 0.5 || after.maxX > bounds.maxX + 0.5
            || after.minY < bounds.minY - 0.5 || after.maxY > bounds.maxY + 0.5) {
            result = result.map { stroke in
                var copy = stroke
                copy.points = stroke.points.map { pt in
                    var p = pt
                    p.location = CGPoint(
                        x: min(max(pt.location.x, bounds.minX), bounds.maxX),
                        y: min(max(pt.location.y, bounds.minY), bounds.maxY)
                    )
                    return p
                }
                return copy
            }
        }
        return result
    }

    internal static func translateStrokesPublic(_ strokes: [SynthesizedStroke], dx: CGFloat, dy: CGFloat) -> [SynthesizedStroke] {
        translateStrokes(strokes, dx: dx, dy: dy)
    }

    internal static func transformStrokesPublic(
        _ strokes: [SynthesizedStroke],
        scale: CGFloat,
        pivot: CGPoint,
        dx: CGFloat,
        dy: CGFloat
    ) -> [SynthesizedStroke] {
        transformStrokes(strokes, scale: scale, pivot: pivot, dx: dx, dy: dy)
    }

    /// 解析空白红圈 `laser_inside` 的安全内接绘图框（严格位于 `safeBounds` 内部）。
    public static func resolveLaserInsideZone(for context: StrokeSynthesisAnchorContext) -> CGRect? {
        let safe = context.effectiveSafeBounds
        if let sug = context.suggestedWriteZoneInViewport, !sug.isNull, sug.width >= 50, sug.height >= 36 {
            let clipped = sug.intersection(safe)
            if !clipped.isNull, clipped.width >= 50, clipped.height >= 36 {
                return clipped
            }
            return sug
        }
        if let box = context.laserBoxInViewport, !box.isNull, box.width >= 60, box.height >= 40 {
            let insetX = min(56, max(12, box.width * 0.145))
            let insetY = min(40, max(10, box.height * 0.15))
            var inner = box.insetBy(dx: insetX, dy: insetY)
            if inner.width < 50 || inner.height < 36 {
                inner = box.insetBy(dx: 6, dy: 6)
            }
            let clipped = inner.intersection(safe)
            if !clipped.isNull, clipped.width >= 50, clipped.height >= 36 {
                return clipped
            }
            return inner
        }
        return nil
    }

    /// 以最近 AI 图形包围盒中心为原点，计算合理外扩的对称坐标系矩形（使坐标轴漂亮穿过双曲线中心与顶点，同时不越出安全边界）。
    public static func expandedAxesFrame(around figureRect: CGRect, within bounds: CGRect) -> CGRect {
        let cx = min(max(figureRect.midX, bounds.minX + 44), bounds.maxX - 44)
        let cy = min(max(figureRect.midY, bounds.minY + 44), bounds.maxY - 44)
        let padX = max(36, figureRect.width * 0.34)
        let padY = max(32, figureRect.height * 0.30)
        let desiredHalfW = max(84, figureRect.width * 0.5 + padX)
        let desiredHalfH = max(74, figureRect.height * 0.5 + padY)

        let maxSymHalfW = min(cx - bounds.minX, bounds.maxX - cx)
        let maxSymHalfH = min(cy - bounds.minY, bounds.maxY - cy)

        // 优先保持严格以 (cx, cy) 为中心对称，确保坐标轴原点 O 与双曲线中心 0px 对齐
        let halfW: CGFloat
        if maxSymHalfW >= figureRect.width * 0.5 + 10 {
            halfW = min(desiredHalfW, maxSymHalfW)
        } else {
            halfW = max(44, min(desiredHalfW, bounds.width * 0.48))
        }
        let halfH: CGFloat
        if maxSymHalfH >= figureRect.height * 0.5 + 10 {
            halfH = min(desiredHalfH, maxSymHalfH)
        } else {
            halfH = max(44, min(desiredHalfH, bounds.height * 0.48))
        }

        var rect = CGRect(x: cx - halfW, y: cy - halfH, width: halfW * 2, height: halfH * 2)
        let clamp = clampShiftInside(rect: rect, safeBounds: bounds)
        rect = rect.offsetBy(dx: clamp.x, dy: clamp.y)
        let clipped = rect.intersection(bounds)
        return (!clipped.isNull && clipped.width >= 60 && clipped.height >= 60) ? clipped : rect
    }

    /// 将坐标系矩形居中且等比舒展地适配进空白红圈内接安全框（绝不偏小偏右，也不被推离红圈）。
    public static func fitPlotRectIntoLaserZone(_ laserZone: CGRect, proposed: CGRect, safeBounds: CGRect) -> CGRect {
        let inset = laserZone.insetBy(dx: min(6, laserZone.width * 0.03), dy: min(6, laserZone.height * 0.03))
        let target = (inset.width >= 60 && inset.height >= 50) ? inset : laserZone
        let maxW = max(60, target.width)
        let maxH = max(50, target.height)
        // 保持自然可读纵横比（不超过 1.95:1 或 1:1.6），并充分填满红圈居中构图
        var w = maxW * 0.94
        var h = maxH * 0.94
        if w > h * 1.95 {
            w = min(maxW * 0.94, h * 1.95)
        } else if h > w * 1.55 {
            h = min(maxH * 0.94, w * 1.55)
        }
        w = max(min(maxW, 80), w)
        h = max(min(maxH, 68), h)
        var fitted = CGRect(
            x: target.midX - w * 0.5,
            y: target.midY - h * 0.5,
            width: w,
            height: h
        )
        let clamp = clampShiftInside(rect: fitted, safeBounds: safeBounds)
        fitted = fitted.offsetBy(dx: clamp.x, dy: clamp.y)
        return fitted
    }

    /// 计算将几何图形居中适配到目标框（红圈内框或上一图形外扩框）的相似变换（中心对齐 + 必要缩放）。
    internal static func fitGeometryTransformPublic(
        from rawRect: CGRect,
        into targetZone: CGRect,
        allowUpscale: Bool
    ) -> (scale: CGFloat, pivot: CGPoint, shift: CGPoint) {
        let pivot = CGPoint(x: rawRect.midX, y: rawRect.midY)
        let shift = CGPoint(x: targetZone.midX - rawRect.midX, y: targetZone.midY - rawRect.midY)
        let maxW = max(32, targetZone.width * 0.88)
        let maxH = max(32, targetZone.height * 0.88)
        let w = max(rawRect.width, 1)
        let h = max(rawRect.height, 1)

        var scale: CGFloat = 1.0
        if rawRect.width > maxW || rawRect.height > maxH {
            scale = min(maxW / w, maxH / h)
            scale = max(0.25, min(1.0, scale))
        } else if allowUpscale {
            let coverage = max(rawRect.width / max(targetZone.width, 1), rawRect.height / max(targetZone.height, 1))
            if coverage < 0.58 && rawRect.width >= 12 && rawRect.height >= 12 {
                let ideal = min((targetZone.width * 0.78) / w, (targetZone.height * 0.78) / h)
                scale = min(2.2, max(1.0, ideal))
            }
        }
        return (scale, pivot, shift)
    }

    private static func transformStrokes(
        _ strokes: [SynthesizedStroke],
        scale: CGFloat,
        pivot: CGPoint,
        dx: CGFloat,
        dy: CGFloat
    ) -> [SynthesizedStroke] {
        if abs(scale - 1.0) < 1e-4 {
            return (dx == 0 && dy == 0) ? strokes : translateStrokes(strokes, dx: dx, dy: dy)
        }
        return strokes.map { stroke in
            var copy = stroke
            copy.points = stroke.points.map { pt in
                var p = pt
                p.location = CGPoint(
                    x: (pt.location.x - pivot.x) * scale + pivot.x + dx,
                    y: (pt.location.y - pivot.y) * scale + pivot.y + dy
                )
                return p
            }
            return copy
        }
    }

    private static func translateStrokes(_ strokes: [SynthesizedStroke], dx: CGFloat, dy: CGFloat) -> [SynthesizedStroke] {
        strokes.map { stroke in
            var copy = stroke
            copy.points = stroke.points.map { pt in
                var p = pt
                p.location = CGPoint(x: pt.location.x + dx, y: pt.location.y + dy)
                return p
            }
            return copy
        }
    }

    // MARK: 2. 几何图元合成（严格对齐 OwlLuna ShapeGeometry / SnappedShape 控制点规范）

    private static func synthesizeShape(
        _ rawCmd: DrawShapeCommand,
        context rawContext: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider?
    ) -> [SynthesizedStroke] {
        // 关系作图必须在宿主读取实际图形后执行，不能在原图缺失时退化成默认位置的圆。
        guard rawCmd.construction == nil else { return [] }
        let adapted: (command: DrawShapeCommand, matchedLandmark: RealtimePageLandmark?, isAnnotation: Bool)
        if rawCmd.targetLandmarkID != nil || rawCmd.targetText != nil || rawCmd.annotateExisting {
            adapted = PageLandmarkResolver.adaptShapeCommand(rawCmd, utterance: nil, context: rawContext)
        } else {
            adapted = (rawCmd, nil, rawContext.allowOverlayOnExistingContent)
        }
        let cmd = adapted.command
        var context = rawContext
        if adapted.isAnnotation {
            context.allowOverlayOnExistingContent = true
        }
        let viewport = context.viewportBounds
        let dirTypo = context.layoutDirective?.typography
        let colorHex = normalizeColorHex(dirTypo?.colorHex ?? cmd.colorHex, fallback: context.defaultColorHex)
        let width = dirTypo?.clampedLineWidth ?? CGFloat(cmd.lineWidth)
        let viewPoints = cmd.points.map { $0.toPoint(in: viewport) }
        var result: [SynthesizedStroke] = []

        switch cmd.kind {
        case .line:
            guard viewPoints.count >= 2 else { return [] }
            let pts = snappedPolylinePoints(corners: [viewPoints[0], viewPoints[1]], closed: false)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .arrow:
            guard viewPoints.count >= 2 else { return [] }
            let tail = viewPoints[0], tip = viewPoints[1]
            let shaft = hypot(tip.x - tail.x, tip.y - tail.y)
            guard shaft >= 2 else { return [] }
            let headLen = min(max(width * 5.2, 12), shaft * 0.36)
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            let wingA = CGPoint(x: tip.x + cos(angle + 2.62) * headLen, y: tip.y + sin(angle + 2.62) * headLen)
            let wingB = CGPoint(x: tip.x + cos(angle - 2.62) * headLen, y: tip.y + sin(angle - 2.62) * headLen)
            // 按 ShapeGeometry.straight 箭头 5 顶角规范：[tail, tip, wingA, tip, wingB]（每顶角 3 重叠点）
            let pts = snappedPolylinePoints(corners: [tail, tip, wingA, tip, wingB], closed: false)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .rect:
            let corners = Self.resolvedRectCorners(for: cmd, in: viewport)
            guard corners.count >= 4 else { return [] }
            let pts = snappedPolylinePoints(corners: corners, closed: true)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .polygon:
            let corners = Self.resolvedPolygonCorners(for: cmd, in: viewport)
            guard corners.count >= 3 else { return [] }
            let pts = snappedPolylinePoints(corners: corners, closed: true)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .circle:
            let center = cmd.center?.toPoint(in: viewport) ?? viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY)
            let refEdge = min(viewport.width, viewport.height)
            let radius: CGFloat
            if let r = cmd.radius {
                radius = max(8, CGFloat(r) * refEdge)
            } else if viewPoints.count >= 2 {
                radius = max(8, hypot(viewPoints[1].x - viewPoints[0].x, viewPoints[1].y - viewPoints[0].y))
            } else {
                radius = 48
            }
            let pts = snappedEllipsePoints(center: center, rx: radius, ry: radius, rotationRad: 0)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .ellipse:
            let center = cmd.center?.toPoint(in: viewport) ?? viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY)
            let rx = max(8, CGFloat(cmd.rx ?? cmd.radius ?? 0.08) * viewport.width)
            let ry = max(8, CGFloat(cmd.ry ?? cmd.radius ?? 0.05) * viewport.height)
            let rot = CGFloat(cmd.rotationDeg) * .pi / 180.0
            let pts = snappedEllipsePoints(center: center, rx: rx, ry: ry, rotationRad: rot)
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: !cmd.dashed))

        case .arc:
            let center = cmd.center?.toPoint(in: viewport) ?? viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY)
            let radius = max(8, CGFloat(cmd.radius ?? 0.06) * min(viewport.width, viewport.height))
            let start = CGFloat(cmd.startDeg ?? 0) * .pi / 180.0
            let end = CGFloat(cmd.endDeg ?? 180) * .pi / 180.0
            let steps = max(12, Int(abs(end - start) / (.pi / 24.0)))
            let pts = (0...steps).map { i -> CGPoint in
                let a = start + (end - start) * CGFloat(i) / CGFloat(steps)
                return CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
            }
            result.append(contentsOf: emitShapeStrokes(pts, colorHex: colorHex, lineWidth: width, dashed: cmd.dashed, snapped: false))

        case .angle:
            let vertex = cmd.center?.toPoint(in: viewport) ?? (viewPoints.count >= 2 ? viewPoints[1] : viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY))
            let rayA: CGPoint
            let rayB: CGPoint
            if viewPoints.count >= 3 {
                rayA = viewPoints[0]
                rayB = viewPoints[2]
            } else if viewPoints.count == 2 {
                rayA = viewPoints[0]
                rayB = viewPoints[1]
            } else {
                let r = max(28, CGFloat(cmd.radius ?? 0.07) * min(viewport.width, viewport.height))
                let s = CGFloat(cmd.startDeg ?? 0) * .pi / 180.0
                let e = CGFloat(cmd.endDeg ?? 60) * .pi / 180.0
                rayA = CGPoint(x: vertex.x + cos(s) * r * 1.6, y: vertex.y + sin(s) * r * 1.6)
                rayB = CGPoint(x: vertex.x + cos(e) * r * 1.6, y: vertex.y + sin(e) * r * 1.6)
            }
            // 两条射线
            let sides = snappedPolylinePoints(corners: [rayA, vertex, rayB], closed: false)
            result.append(contentsOf: emitShapeStrokes(sides, colorHex: colorHex, lineWidth: width, dashed: false, snapped: true))
            // 内角弧（若近似 90° 则绘制直角小方框）
            let a1 = atan2(rayA.y - vertex.y, rayA.x - vertex.x)
            var diff = atan2(rayB.y - vertex.y, rayB.x - vertex.x) - a1
            while diff > .pi { diff -= 2 * .pi }
            while diff < -.pi { diff += 2 * .pi }
            let arcR = min(max(14, CGFloat(cmd.radius ?? 0.03) * min(viewport.width, viewport.height)),
                           min(hypot(rayA.x - vertex.x, rayA.y - vertex.y), hypot(rayB.x - vertex.x, rayB.y - vertex.y)) * 0.45)
            if abs(abs(diff) - .pi / 2) < 0.09 {
                let u1 = CGPoint(x: cos(a1) * arcR, y: sin(a1) * arcR)
                let u2 = CGPoint(x: cos(a1 + diff) * arcR, y: sin(a1 + diff) * arcR)
                let p1 = CGPoint(x: vertex.x + u1.x, y: vertex.y + u1.y)
                let p2 = CGPoint(x: vertex.x + u1.x + u2.x, y: vertex.y + u1.y + u2.y)
                let p3 = CGPoint(x: vertex.x + u2.x, y: vertex.y + u2.y)
                result.append(buildUniformStroke(points: [p1, p2, p3], colorHex: colorHex, lineWidth: max(1.4, width * 0.8), snapped: false))
            } else {
                let steps = 16
                let arcPts = (0...steps).map { i -> CGPoint in
                    let a = a1 + diff * CGFloat(i) / CGFloat(steps)
                    return CGPoint(x: vertex.x + cos(a) * arcR, y: vertex.y + sin(a) * arcR)
                }
                result.append(buildUniformStroke(points: arcPts, colorHex: colorHex, lineWidth: max(1.4, width * 0.8), snapped: false))
            }
        }

        // 可选几何标签（如 "90°"、"h"、"r = 3"）
        if let label = cmd.label, !label.isEmpty {
            let bounds = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if !bounds.isNull {
                let labelOrigin = CGPoint(x: bounds.midX + 10, y: max(viewport.minY + 12, bounds.minY - 22))
                let nodes = MathInkParser.parse(label)
                let layout = MathInkLayoutEngine.layoutStyled(
                    nodes: nodes,
                    origin: labelOrigin,
                    fontSize: 20,
                    maxWidth: 180,
                    glyphProvider: externalGlyphProvider ?? defaultCoreTextGlyphProvider
                )
                for path in layout.styledPaths where !path.points.isEmpty {
                    let lw = path.isCJK ? min(1.6, max(1.15, 20 * 0.066)) : max(1.6, width * 0.8)
                    result.append(buildHandwritingStroke(points: path.points, tool: .pen, colorHex: colorHex, lineWidth: lw, fineResampling: path.isCJK))
                }
            }
        }

        // 成组刚体偏移、导演 AI 选定区域、红圈内居中构图或防叠画避让
        guard !result.isEmpty else { return [] }
        // 精确落位时原样交给宿主按目标纸页校验。若跨越纸边，应让模型重选，而不能平移到另一页。
        if rawCmd.exactPlacement && (rawCmd.center != nil || !rawCmd.points.isEmpty) { return result }
        let safeBounds = context.effectiveSafeBounds
        let hardBounds = hardClipGuardBounds(for: context)
        if let groupShift = context.groupTranslation {
            let moved = transformStrokes(result, scale: context.groupScale, pivot: context.groupScalePivot, dx: groupShift.x, dy: groupShift.y)
            let clipLimit = (context.layoutDirective?.hasActivePlacement == true) ? hardBounds : safeBounds
            return clampStrokesToBounds(moved, bounds: clipLimit)
        }
        if let dir = context.layoutDirective, dir.placementMode != .none {
            switch dir.placementMode {
            case .overlayTarget:
                return clampStrokesToBounds(result, bounds: hardBounds)
            case .blankCanvas, .laserRegion:
                let targetZone: CGRect? = (dir.placementMode == .laserRegion)
                    ? (dir.plotRegion(in: viewport) ?? dir.writeRegion(in: viewport) ?? resolveLaserInsideZone(for: context))
                    : (dir.plotRegion(in: viewport) ?? dir.writeRegion(in: viewport))
                if let targetZone, targetZone.width >= 32, targetZone.height >= 24 {
                    let unionRect = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    if !unionRect.isNull, !targetZone.insetBy(dx: -8, dy: -8).contains(unionRect) {
                        let allowUpscale = [.circle, .ellipse, .rect, .polygon].contains(cmd.kind)
                        let fit = fitGeometryTransformPublic(from: unionRect, into: targetZone, allowUpscale: allowUpscale)
                        result = transformStrokes(result, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
                    }
                    return clampStrokesToBounds(result, bounds: hardBounds)
                }
                return clampStrokesToBounds(result, bounds: hardBounds)
            case .stickyNote, .existingStickyNote, .none:
                break
            }
        }
        if !context.allowOverlayOnExistingContent {
            let unionRect = result.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if context.laserPreferredAnchorMode == .laserInside,
               let laserZone = resolveLaserInsideZone(for: context),
               !unionRect.isNull {
                let allowUpscale = [.circle, .ellipse, .rect, .polygon].contains(cmd.kind)
                let fit = fitGeometryTransformPublic(from: unionRect, into: laserZone, allowUpscale: allowUpscale)
                result = transformStrokes(result, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
                return clampStrokesToBounds(result, bounds: safeBounds)
            }
            let proximityRect = context.subjectProximityRect ?? PageLandmarkResolver.resolveSubjectProximityRect(
                utterance: nil,
                action: .drawShape(cmd),
                context: context
            )
            let fit = resolveNonOverlappingGeometryTransform(
                for: unionRect,
                avoiding: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                safeBounds: safeBounds,
                subjectProximityRect: proximityRect
            )
            result = transformStrokes(result, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
            return clampStrokesToBounds(result, bounds: safeBounds)
        }
        return clampStrokesToBounds(result, bounds: hardClipGuardBounds(for: context))
    }

    // MARK: 3. 自由路径合成（支持荧光笔、虚线笔与尾端箭头）

    private static func synthesizePolyline(
        _ rawCmd: DrawPolylineCommand,
        context rawContext: StrokeSynthesisAnchorContext
    ) -> [SynthesizedStroke] {
        let adapted: (command: DrawPolylineCommand, matchedLandmark: RealtimePageLandmark?, isAnnotation: Bool)
        if rawCmd.targetLandmarkID != nil || rawCmd.targetText != nil || rawCmd.annotateExisting {
            adapted = PageLandmarkResolver.adaptPolylineCommand(rawCmd, utterance: nil, context: rawContext)
        } else {
            adapted = (rawCmd, nil, rawContext.allowOverlayOnExistingContent)
        }
        let cmd = adapted.command
        var context = rawContext
        if adapted.isAnnotation {
            context.allowOverlayOnExistingContent = true
        }
        guard cmd.points.count >= 2 else { return [] }
        let viewport = context.viewportBounds
        let pts = cmd.points.map { $0.toPoint(in: viewport) }
        let dirTypo = context.layoutDirective?.typography
        let colorHex = normalizeColorHex(dirTypo?.colorHex ?? cmd.colorHex, fallback: context.defaultColorHex)
        let width = dirTypo?.clampedLineWidth ?? CGFloat(cmd.lineWidth)
        let effectiveTool = (cmd.tool == .highlighter || cmd.tool == .dashed) ? cmd.tool : (dirTypo?.penTool ?? cmd.tool)

        // 自动识别模型通过 draw_polyline 发送的闭合多边形（如 4 点三角形、5 点正方形、9 点八边形）或稀疏折线：
        // 严禁对多边形顶点执行 smoothPolyline 二次贝塞尔切角（会导致起点一个尖角、其余顶角被切成一堆碎直线弧）！
        let classified = Self.classifyPolylineForRendering(pts, tool: effectiveTool)
        var out: [SynthesizedStroke] = []
        switch classified.mode {
        case .closedPolygon:
            let snappedPts = snappedPolylinePoints(corners: classified.corners, closed: true)
            out.append(contentsOf: emitShapeStrokes(
                snappedPts,
                colorHex: colorHex,
                lineWidth: width,
                dashed: effectiveTool == .dashed,
                snapped: effectiveTool != .dashed
            ))

        case .openSharpPolyline:
            let snappedPts = snappedPolylinePoints(corners: classified.corners, closed: false)
            out.append(contentsOf: emitShapeStrokes(
                snappedPts,
                colorHex: colorHex,
                lineWidth: width,
                dashed: effectiveTool == .dashed,
                snapped: effectiveTool != .dashed && !cmd.arrowEnd
            ))
            if cmd.arrowEnd, classified.corners.count >= 2 {
                let prev = classified.corners[classified.corners.count - 2]
                let tip = classified.corners[classified.corners.count - 1]
                let angle = atan2(tip.y - prev.y, tip.x - prev.x)
                let headLen = max(10, width * 4.5)
                let wingA = CGPoint(x: tip.x + cos(angle + 2.6) * headLen, y: tip.y + sin(angle + 2.6) * headLen)
                let wingB = CGPoint(x: tip.x + cos(angle - 2.6) * headLen, y: tip.y + sin(angle - 2.6) * headLen)
                out.append(buildUniformStroke(points: [wingA, tip, wingB], colorHex: colorHex, lineWidth: width, snapped: false))
            }

        case .smoothFreehand:
            let smooth = smoothPolyline(pts)
            if effectiveTool == .dashed {
                for run in splitDashed(points: smooth, dashLength: max(8, width * 3.2), gapLength: max(6, width * 2.4)) {
                    out.append(buildHandwritingStroke(points: run, tool: .pen, colorHex: colorHex, lineWidth: width))
                }
            } else {
                out.append(buildHandwritingStroke(points: smooth, tool: effectiveTool, colorHex: colorHex, lineWidth: width))
            }
            if cmd.arrowEnd, smooth.count >= 2 {
                let prev = smooth[smooth.count - 2], tip = smooth[smooth.count - 1]
                let angle = atan2(tip.y - prev.y, tip.x - prev.x)
                let headLen = max(10, width * 4.5)
                let wingA = CGPoint(x: tip.x + cos(angle + 2.6) * headLen, y: tip.y + sin(angle + 2.6) * headLen)
                let wingB = CGPoint(x: tip.x + cos(angle - 2.6) * headLen, y: tip.y + sin(angle - 2.6) * headLen)
                out.append(buildUniformStroke(points: [wingA, tip, wingB], colorHex: colorHex, lineWidth: width, snapped: false))
            }
        }
        guard !out.isEmpty else { return [] }
        if rawCmd.exactPlacement { return out }
        let safeBounds = context.effectiveSafeBounds
        let hardBounds = hardClipGuardBounds(for: context)
        if let groupShift = context.groupTranslation {
            let moved = transformStrokes(out, scale: context.groupScale, pivot: context.groupScalePivot, dx: groupShift.x, dy: groupShift.y)
            let clipLimit = (context.layoutDirective?.hasActivePlacement == true) ? hardBounds : safeBounds
            return clampStrokesToBounds(moved, bounds: clipLimit)
        }
        if let dir = context.layoutDirective, dir.placementMode != .none, effectiveTool != .highlighter {
            switch dir.placementMode {
            case .overlayTarget:
                return clampStrokesToBounds(out, bounds: hardBounds)
            case .blankCanvas, .laserRegion:
                let targetZone: CGRect? = (dir.placementMode == .laserRegion)
                    ? (dir.plotRegion(in: viewport) ?? dir.writeRegion(in: viewport) ?? resolveLaserInsideZone(for: context))
                    : (dir.plotRegion(in: viewport) ?? dir.writeRegion(in: viewport))
                if let targetZone, targetZone.width >= 32, targetZone.height >= 24 {
                    let unionRect = out.reduce(CGRect.null) { $0.union($1.boundingRect) }
                    if !unionRect.isNull, !targetZone.insetBy(dx: -8, dy: -8).contains(unionRect) {
                        let fit = fitGeometryTransformPublic(from: unionRect, into: targetZone, allowUpscale: false)
                        out = transformStrokes(out, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
                    }
                    return clampStrokesToBounds(out, bounds: hardBounds)
                }
                return clampStrokesToBounds(out, bounds: hardBounds)
            case .stickyNote, .existingStickyNote, .none:
                break
            }
        }
        // 荧光笔下划线/高亮通常意在标注原文，不强制移走，但仍需保底钳制在视口硬边界内防越界消失；其余普通自由线条优先遵循红圈居中或防叠画避让
        if effectiveTool != .highlighter && !context.allowOverlayOnExistingContent {
            let unionRect = out.reduce(CGRect.null) { $0.union($1.boundingRect) }
            if context.laserPreferredAnchorMode == .laserInside,
               let laserZone = resolveLaserInsideZone(for: context),
               !unionRect.isNull {
                let fit = fitGeometryTransformPublic(from: unionRect, into: laserZone, allowUpscale: false)
                out = transformStrokes(out, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
                return clampStrokesToBounds(out, bounds: safeBounds)
            }
            let proximityRect = context.subjectProximityRect ?? PageLandmarkResolver.resolveSubjectProximityRect(
                utterance: nil,
                action: .drawPolyline(cmd),
                context: context
            )
            let fit = resolveNonOverlappingGeometryTransform(
                for: unionRect,
                avoiding: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                safeBounds: safeBounds,
                subjectProximityRect: proximityRect
            )
            out = transformStrokes(out, scale: fit.scale, pivot: fit.pivot, dx: fit.shift.x, dy: fit.shift.y)
            return clampStrokesToBounds(out, bounds: safeBounds)
        }
        return clampStrokesToBounds(out, bounds: hardClipGuardBounds(for: context))
    }

    // MARK: 4. 原生笔迹坐标系、函数图像与标准圆锥曲线合成

    private static func synthesizeAxesPlot(
        _ cmd: DrawAxesPlotCommand,
        context: StrokeSynthesisAnchorContext,
        externalGlyphProvider: ExternalGlyphProvider?
    ) -> [SynthesizedStroke] {
        var rect = cmd.bounds.toRect(in: context.viewportBounds)
        let safeBounds = context.effectiveSafeBounds
        let hardBounds = hardClipGuardBounds(for: context)

        // 1) 跨轮原位补全（如首轮画了双曲线，第二轮用户说「坐标轴呢 / 把坐标轴补上」）：
        //    绝不被 avoidRects 推开；若模型未给 bounds 或给错坐标偏离上一图形，强制以对称外扩框居中包住上一图形！
        if cmd.exactPlacement && cmd.hasExplicitBounds {
            rect = cmd.bounds.toRect(in: context.viewportBounds)
        } else if context.isSupplementingRecentFigure, let figRect = context.recentAIFigureBounds, !figRect.isNull, !figRect.isEmpty {
            let axesFrame = expandedAxesFrame(around: figRect, within: hardBounds)
            let centerDist = hypot(rect.midX - figRect.midX, rect.midY - figRect.midY)
            let offTarget = !cmd.hasExplicitBounds
                || !rect.intersects(figRect)
                || centerDist > max(figRect.width, figRect.height) * 0.35 + 24
                || rect.width < figRect.width * 1.05
                || rect.height < figRect.height * 1.05
            if offTarget || context.isAxesSupplementIntent {
                rect = axesFrame
            } else {
                let clamp = clampShiftInside(rect: rect, safeBounds: hardBounds)
                rect = rect.offsetBy(dx: clamp.x, dy: clamp.y).intersection(hardBounds)
            }
        } else if let dir = context.layoutDirective,
                  dir.placementMode != .none,
                  let dirPlotRect: CGRect = {
                      switch dir.placementMode {
                      case .blankCanvas:
                          return dir.plotRegion(in: context.viewportBounds)
                              ?? dir.writeRegion(in: context.viewportBounds)
                      case .laserRegion:
                          return dir.plotRegion(in: context.viewportBounds)
                              ?? dir.writeRegion(in: context.viewportBounds)
                              ?? resolveLaserInsideZone(for: context)
                      case .overlayTarget:
                          return dir.overlayRect(in: context.viewportBounds)
                              ?? dir.plotRegion(in: context.viewportBounds)
                      case .stickyNote, .existingStickyNote, .none:
                          return dir.plotRegion(in: context.viewportBounds)
                      }
                  }() {
            // 1.5) 视觉排版导演 AI 选定的画图/坐标系区域：忠实落入 plotRegion，仅做视口硬边界防裁切保底，绝不被 avoidRects 踢走！
            let clamp = clampShiftInside(rect: dirPlotRect, safeBounds: hardBounds)
            let shifted = dirPlotRect.offsetBy(dx: clamp.x, dy: clamp.y)
            let clipped = shifted.intersection(hardBounds)
            rect = (!clipped.isNull && clipped.width >= 40 && clipped.height >= 40) ? clipped : shifted
        } else if (context.laserPreferredAnchorMode == .laserInside || cmd.anchorMode == .laserInside),
                  let laserZone = resolveLaserInsideZone(for: context) {
            // 2) 空白红圈内精准构图（laser_inside）：直接居中适配红圈安全内框，绝不偏小偏右，也不被 avoidRects 踢出红圈
            rect = fitPlotRectIntoLaserZone(laserZone, proposed: rect, safeBounds: safeBounds)
        } else if !context.allowOverlayOnExistingContent && context.laserBoxInViewport == nil {
            // 3) 常规独立函数/圆锥曲线图：结合关联主体就近原则与最大空白矩形提取，零重叠落位并优先紧邻关联解析式
            guard rect.width >= 40, rect.height >= 40 else { return [] }
            let proximityRect = context.subjectProximityRect ?? PageLandmarkResolver.resolveSubjectProximityRect(
                utterance: nil,
                action: .drawAxesPlot(cmd),
                context: context
            )
            rect = resolveNonOverlappingPlotRect(
                proposed: rect,
                avoidRects: context.avoidRects,
                preferredBlankZones: context.preferredBlankZones,
                safeBounds: safeBounds,
                subjectProximityRect: proximityRect
            )
        } else {
            let clamp = clampShiftInside(rect: rect, safeBounds: hardBounds)
            rect = rect.offsetBy(dx: clamp.x, dy: clamp.y).intersection(hardBounds)
        }
        guard rect.width >= 40, rect.height >= 40 else { return [] }

        // 解析显式 conics + 从 curves 中自动识别隐式圆锥曲线方程（如 x^2/4 - y^2/9 = 1、y^2 = 4x）
        var resolvedConics = cmd.conics
        var explicitCurves: [PlotCurveSpec] = []
        let initialXSpan = max(cmd.xMax - cmd.xMin, 2.0)
        let initialYSpan = max(cmd.yMax - cmd.yMin, 2.0)
        for curve in cmd.curves {
            if let parsedConic = ImplicitConicParser.parse(
                curve: curve,
                xSpan: initialXSpan,
                ySpan: initialYSpan
            ) {
                resolvedConics.append(parsedConic)
            } else {
                explicitCurves.append(curve)
            }
        }

        // 若圆锥曲线参数超过给定坐标范围，自动对称微扩坐标范围确保双支/完整椭圆清晰可见
        var effXMin = cmd.xMin
        var effXMax = cmd.xMax
        var effYMin = cmd.yMin
        var effYMax = cmd.yMax
        for conic in resolvedConics {
            switch conic.kind {
            case .hyperbola:
                if conic.cx + conic.a >= effXMax * 0.85 || conic.cx - conic.a <= effXMin * 0.85 {
                    let spanX = max(conic.a * 2.5, (effXMax - effXMin) * 0.5)
                    effXMin = min(effXMin, conic.cx - spanX)
                    effXMax = max(effXMax, conic.cx + spanX)
                }
                if conic.cy + conic.b >= effYMax * 0.85 || conic.cy - conic.b <= effYMin * 0.85 {
                    let spanY = max(conic.b * 2.5, (effYMax - effYMin) * 0.5)
                    effYMin = min(effYMin, conic.cy - spanY)
                    effYMax = max(effYMax, conic.cy + spanY)
                }
            case .hyperbolaVertical:
                if conic.cy + conic.a >= effYMax * 0.85 || conic.cy - conic.a <= effYMin * 0.85 {
                    let spanY = max(conic.a * 2.5, (effYMax - effYMin) * 0.5)
                    effYMin = min(effYMin, conic.cy - spanY)
                    effYMax = max(effYMax, conic.cy + spanY)
                }
                if conic.cx + conic.b >= effXMax * 0.85 || conic.cx - conic.b <= effXMin * 0.85 {
                    let spanX = max(conic.b * 2.5, (effXMax - effXMin) * 0.5)
                    effXMin = min(effXMin, conic.cx - spanX)
                    effXMax = max(effXMax, conic.cx + spanX)
                }
            case .ellipse, .circle:
                let rx = conic.a
                let ry = (conic.kind == .circle) ? conic.a : conic.b
                if conic.cx + rx > effXMax * 0.92 || conic.cx - rx < effXMin * 0.92 {
                    effXMin = min(effXMin, conic.cx - rx * 1.35)
                    effXMax = max(effXMax, conic.cx + rx * 1.35)
                }
                if conic.cy + ry > effYMax * 0.92 || conic.cy - ry < effYMin * 0.92 {
                    effYMin = min(effYMin, conic.cy - ry * 1.35)
                    effYMax = max(effYMax, conic.cy + ry * 1.35)
                }
            case .parabola:
                break
            }
        }

        let axisColor = normalizeColorHex(cmd.axisColorHex, fallback: "#1C1E22")
        let width = context.layoutDirective?.typography?.clampedLineWidth ?? CGFloat(cmd.lineWidth)
        let fallbackGlyphs = externalGlyphProvider ?? defaultCoreTextGlyphProvider

        func mapPoint(x: Double, y: Double) -> CGPoint {
            let tx = (x - effXMin) / max(effXMax - effXMin, 1e-6)
            let ty = (y - effYMin) / max(effYMax - effYMin, 1e-6)
            return CGPoint(
                x: rect.minX + CGFloat(tx) * rect.width,
                y: rect.maxY - CGFloat(ty) * rect.height
            )
        }

        var strokes: [SynthesizedStroke] = []
        let zeroX = min(max(0, effXMin), effXMax)
        let zeroY = min(max(0, effYMin), effYMax)
        let xAxisLeft = mapPoint(x: effXMin, y: zeroY)
        let xAxisRight = mapPoint(x: effXMax, y: zeroY)
        let yAxisBottom = mapPoint(x: zeroX, y: effYMin)
        let yAxisTop = mapPoint(x: zeroX, y: effYMax)

        // X 轴 & Y 轴（带原生箭头）
        let xArrow = arrowCorners(tail: xAxisLeft, tip: xAxisRight, head: 9)
        let yArrow = arrowCorners(tail: yAxisBottom, tip: yAxisTop, head: 9)
        strokes.append(buildUniformStroke(points: snappedPolylinePoints(corners: xArrow, closed: false), colorHex: axisColor, lineWidth: width, snapped: true))
        strokes.append(buildUniformStroke(points: snappedPolylinePoints(corners: yArrow, closed: false), colorHex: axisColor, lineWidth: width, snapped: true))

        // 刻度短线（最多 8 档）
        let xStep = niceTickStep(range: effXMax - effXMin)
        var tx = ceil(effXMin / xStep) * xStep
        while tx < effXMax - xStep * 0.25 {
            if abs(tx) > 1e-6 {
                let p = mapPoint(x: tx, y: zeroY)
                strokes.append(buildUniformStroke(points: [CGPoint(x: p.x, y: p.y - 4), CGPoint(x: p.x, y: p.y + 4)], colorHex: axisColor, lineWidth: max(1.2, width * 0.7), snapped: false))
            }
            tx += xStep
        }
        let yStep = niceTickStep(range: effYMax - effYMin)
        var ty = ceil(effYMin / yStep) * yStep
        while ty < effYMax - yStep * 0.25 {
            if abs(ty) > 1e-6 {
                let p = mapPoint(x: zeroX, y: ty)
                strokes.append(buildUniformStroke(points: [CGPoint(x: p.x - 4, y: p.y), CGPoint(x: p.x + 4, y: p.y)], colorHex: axisColor, lineWidth: max(1.2, width * 0.7), snapped: false))
            }
            ty += yStep
        }

        // 坐标轴字母 x, y, O（严格夹紧在 rect 内部防飘到旁边正文区）
        let originPt = mapPoint(x: zeroX, y: zeroY)
        let axisLabels: [(String, CGPoint)] = [
            ("x", CGPoint(x: min(rect.maxX - 18, xAxisRight.x - 14), y: min(rect.maxY - 20, xAxisRight.y + 6))),
            ("y", CGPoint(x: min(rect.maxX - 20, yAxisTop.x + 8), y: max(rect.minY + 4, yAxisTop.y + 2))),
            ("O", CGPoint(x: max(rect.minX + 4, originPt.x - 16), y: min(rect.maxY - 20, originPt.y + 5)))
        ]
        for (text, pt) in axisLabels {
            let layout = MathInkLayoutEngine.layout(nodes: MathInkParser.parse(text), origin: pt, fontSize: 15, maxWidth: 36, glyphProvider: fallbackGlyphs)
            for poly in layout.polylines where !poly.isEmpty {
                strokes.append(buildHandwritingStroke(points: poly, tool: .pen, colorHex: axisColor, lineWidth: max(1.4, width * 0.75)))
            }
        }

        // 若曲线或圆锥曲线携带表达式标签，贴在坐标系左上角内侧方便辨识
        let topCornerLabel: (text: String, colorHex: String)? = {
            if let first = cmd.curves.first?.label?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
                return (first, normalizeColorHex(cmd.curves.first?.colorHex, fallback: "#1E78FF"))
            }
            if let firstConic = resolvedConics.first?.label?.trimmingCharacters(in: .whitespacesAndNewlines), !firstConic.isEmpty {
                return (firstConic, normalizeColorHex(resolvedConics.first?.colorHex, fallback: "#1E78FF"))
            }
            return nil
        }()
        if let labelInfo = topCornerLabel {
            let labelPt = CGPoint(x: rect.minX + 10, y: rect.minY + 6)
            let layout = MathInkLayoutEngine.layout(
                nodes: MathInkParser.parse(labelInfo.text),
                origin: labelPt,
                fontSize: 16,
                maxWidth: max(100, rect.width - 20),
                glyphProvider: fallbackGlyphs
            )
            for poly in layout.polylines where !poly.isEmpty {
                strokes.append(buildHandwritingStroke(points: poly, tool: .pen, colorHex: labelInfo.colorHex, lineWidth: 1.5))
            }
        }

        // 4a) 标准圆锥曲线（双曲线左右/上下双支 + 可选虚线渐近线与焦点、椭圆、圆、抛物线）
        let directorColor = context.layoutDirective?.typography?.colorHex
        let palette = [directorColor ?? "#1E78FF", "#E0453A", "#2E9E62", "#8A4FD8"]
        for (idx, conic) in resolvedConics.enumerated() {
            let preferred = (idx == 0 ? directorColor : nil) ?? conic.colorHex
            let conicColor = normalizeColorHex(preferred, fallback: palette[idx % palette.count])
            strokes.append(contentsOf: synthesizeConicStrokes(
                conic,
                xMin: effXMin,
                xMax: effXMax,
                yMin: effYMin,
                yMax: effYMax,
                mapPoint: mapPoint,
                colorHex: conicColor,
                width: width,
                fallbackGlyphs: fallbackGlyphs
            ))
        }

        // 4b) 单值及 ± 双支显式函数曲线采样
        for (idx, curve) in explicitCurves.enumerated() {
            let preferred = (idx == 0 && resolvedConics.isEmpty ? directorColor : nil) ?? curve.colorHex
            let curveColor = normalizeColorHex(preferred, fallback: palette[(idx + resolvedConics.count) % palette.count])
            let branchExprs = expandPlusMinusBranches(curve.expr)
            for expr in branchExprs {
                let samples = 140
                var segment: [CGPoint] = []
                var prevY: Double?
                let ySpan = effYMax - effYMin

                func flushSegment() {
                    guard segment.count >= 2 else { segment.removeAll(); return }
                    if curve.dashed {
                        for run in splitDashed(points: segment, dashLength: 8, gapLength: 6) {
                            strokes.append(buildHandwritingStroke(points: run, tool: .pen, colorHex: curveColor, lineWidth: width + 0.3))
                        }
                    } else {
                        strokes.append(buildHandwritingStroke(points: segment, tool: .pen, colorHex: curveColor, lineWidth: width + 0.3))
                    }
                    segment.removeAll()
                }

                for i in 0...samples {
                    let x = effXMin + (effXMax - effXMin) * Double(i) / Double(samples)
                    guard let y = MathCurveEvaluator.evaluate(expr, x: x), y.isFinite else {
                        flushSegment()
                        prevY = nil
                        continue
                    }
                    if let pY = prevY, abs(y - pY) > ySpan * 0.85 {
                        flushSegment()
                    }
                    if y >= effYMin - ySpan * 0.05 && y <= effYMax + ySpan * 0.05 {
                        let clampedY = min(max(y, effYMin), effYMax)
                        segment.append(mapPoint(x: x, y: clampedY))
                    } else {
                        flushSegment()
                    }
                    prevY = y
                }
                flushSegment()
            }
        }

        // 关键点小圆点与标注
        for kp in cmd.keyPoints {
            guard kp.x >= effXMin && kp.x <= effXMax && kp.y >= effYMin && kp.y <= effYMax else { continue }
            let center = mapPoint(x: kp.x, y: kp.y)
            let dot = snappedEllipsePoints(center: center, rx: 3.5, ry: 3.5, rotationRad: 0, steps: 16)
            strokes.append(buildUniformStroke(points: dot, colorHex: "#E0453A", lineWidth: 2.2, snapped: false))
            if let label = kp.label, !label.isEmpty {
                let layout = MathInkLayoutEngine.layout(
                    nodes: MathInkParser.parse(label),
                    origin: CGPoint(x: center.x + 8, y: center.y - 18),
                    fontSize: 16,
                    maxWidth: 140,
                    glyphProvider: fallbackGlyphs
                )
                for poly in layout.polylines where !poly.isEmpty {
                    strokes.append(buildHandwritingStroke(points: poly, tool: .pen, colorHex: "#E0453A", lineWidth: 1.5))
                }
            }
        }

        return strokes
    }

    /// 展开 `y = ±...` 或 `y = +-...` 双支表达式，兼容模型以显函数形式写双曲线或抛物线上下半支。
    private static func expandPlusMinusBranches(_ raw: String) -> [String] {
        if raw.contains("±") {
            return [
                raw.replacingOccurrences(of: "±", with: "+"),
                raw.replacingOccurrences(of: "±", with: "-")
            ]
        }
        if raw.contains("+-") {
            return [
                raw.replacingOccurrences(of: "+-", with: "+"),
                raw.replacingOccurrences(of: "+-", with: "-")
            ]
        }
        return [raw]
    }

    /// 参数化光滑合成标准圆锥曲线（双曲线左右/上下双支 + 渐近线 + 焦点、椭圆、圆、抛物线），顶点处连续无断口。
    private static func synthesizeConicStrokes(
        _ conic: PlotConicSpec,
        xMin: Double,
        xMax: Double,
        yMin: Double,
        yMax: Double,
        mapPoint: (Double, Double) -> CGPoint,
        colorHex: String,
        width: CGFloat,
        fallbackGlyphs: ExternalGlyphProvider
    ) -> [SynthesizedStroke] {
        var out: [SynthesizedStroke] = []
        let curveWidth = width + 0.35

        func emitBranch(_ pts: [CGPoint], color: String = colorHex, dashed: Bool = conic.dashed, lw: CGFloat = curveWidth) {
            guard pts.count >= 2 else { return }
            if dashed {
                for run in splitDashed(points: pts, dashLength: 7, gapLength: 5) {
                    out.append(buildHandwritingStroke(points: run, tool: .pen, colorHex: color, lineWidth: lw))
                }
            } else {
                out.append(buildHandwritingStroke(points: pts, tool: .pen, colorHex: color, lineWidth: lw))
            }
        }

        func emitFocus(x: Double, y: Double, label: String) {
            guard x >= xMin && x <= xMax && y >= yMin && y <= yMax else { return }
            let center = mapPoint(x, y)
            let dot = snappedEllipsePoints(center: center, rx: 3.2, ry: 3.2, rotationRad: 0, steps: 16)
            out.append(buildUniformStroke(points: dot, colorHex: "#E0453A", lineWidth: 2.0, snapped: false))
            let layout = MathInkLayoutEngine.layout(
                nodes: MathInkParser.parse(label),
                origin: CGPoint(x: center.x + 5, y: center.y + 4),
                fontSize: 13,
                maxWidth: 40,
                glyphProvider: fallbackGlyphs
            )
            for poly in layout.polylines where !poly.isEmpty {
                out.append(buildHandwritingStroke(points: poly, tool: .pen, colorHex: "#E0453A", lineWidth: 1.35))
            }
        }

        func emitAsymptote(slope: Double) {
            // Liang-Barsky 裁剪直线 y - cy = slope * (x - cx) 至 [xMin, xMax] × [yMin, yMax]
            let dx = 1.0
            let dy = slope
            var t0 = -1e9
            var t1 = 1e9
            let p = [-dx, dx, -dy, dy]
            let q = [conic.cx - xMin, xMax - conic.cx, conic.cy - yMin, yMax - conic.cy]
            for i in 0..<4 {
                if abs(p[i]) < 1e-12 {
                    if q[i] < 0 { return }
                } else {
                    let t = q[i] / p[i]
                    if p[i] < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
                }
            }
            guard t1 > t0 + 1e-4 else { return }
            let aPt = mapPoint(conic.cx + t0 * dx, conic.cy + t0 * dy)
            let bPt = mapPoint(conic.cx + t1 * dx, conic.cy + t1 * dy)
            emitBranch([aPt, bPt], color: "#7B8794", dashed: true, lw: max(1.2, width * 0.62))
        }

        let steps = 64
        switch conic.kind {
        case .hyperbola:
            let a = conic.a, b = conic.b
            if conic.showAsymptotes {
                emitAsymptote(slope: b / a)
                emitAsymptote(slope: -b / a)
            }
            let tTop = asinh((yMax - conic.cy) / b)
            let tBot = asinh((yMin - conic.cy) / b)
            // 右支 x = cx + a cosh(t), y = cy + b sinh(t)
            if xMax > conic.cx + a {
                let tMaxX = acosh(max(1.0, (xMax - conic.cx) / a))
                let tStart = max(-tMaxX, tBot)
                let tEnd = min(tMaxX, tTop)
                if tEnd > tStart + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let t = tStart + (tEnd - tStart) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + a * cosh(t), conic.cy + b * sinh(t))
                    }
                    emitBranch(pts)
                }
            }
            // 左支 x = cx - a cosh(t), y = cy + b sinh(t)
            if xMin < conic.cx - a {
                let tMaxX = acosh(max(1.0, (conic.cx - xMin) / a))
                let tStart = max(-tMaxX, tBot)
                let tEnd = min(tMaxX, tTop)
                if tEnd > tStart + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let t = tStart + (tEnd - tStart) * Double(i) / Double(steps)
                        return mapPoint(conic.cx - a * cosh(t), conic.cy + b * sinh(t))
                    }
                    emitBranch(pts)
                }
            }
            if conic.showFoci {
                let c = hypot(a, b)
                emitFocus(x: conic.cx - c, y: conic.cy, label: "F_1")
                emitFocus(x: conic.cx + c, y: conic.cy, label: "F_2")
            }

        case .hyperbolaVertical:
            let a = conic.a, b = conic.b
            if conic.showAsymptotes {
                emitAsymptote(slope: a / b)
                emitAsymptote(slope: -a / b)
            }
            let tRight = asinh((xMax - conic.cx) / b)
            let tLeft = asinh((xMin - conic.cx) / b)
            // 上支 y = cy + a cosh(t), x = cx + b sinh(t)
            if yMax > conic.cy + a {
                let tMaxY = acosh(max(1.0, (yMax - conic.cy) / a))
                let tStart = max(-tMaxY, tLeft)
                let tEnd = min(tMaxY, tRight)
                if tEnd > tStart + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let t = tStart + (tEnd - tStart) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + b * sinh(t), conic.cy + a * cosh(t))
                    }
                    emitBranch(pts)
                }
            }
            // 下支 y = cy - a cosh(t), x = cx + b sinh(t)
            if yMin < conic.cy - a {
                let tMaxY = acosh(max(1.0, (conic.cy - yMin) / a))
                let tStart = max(-tMaxY, tLeft)
                let tEnd = min(tMaxY, tRight)
                if tEnd > tStart + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let t = tStart + (tEnd - tStart) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + b * sinh(t), conic.cy - a * cosh(t))
                    }
                    emitBranch(pts)
                }
            }
            if conic.showFoci {
                let c = hypot(a, b)
                emitFocus(x: conic.cx, y: conic.cy - c, label: "F_1")
                emitFocus(x: conic.cx, y: conic.cy + c, label: "F_2")
            }

        case .ellipse, .circle:
            let rx = conic.a
            let ry = (conic.kind == .circle) ? conic.a : conic.b
            let ringSteps = 84
            var seg: [CGPoint] = []
            for i in 0...ringSteps {
                let theta = Double(i) / Double(ringSteps) * 2.0 * .pi
                let x = conic.cx + rx * cos(theta)
                let y = conic.cy + ry * sin(theta)
                if x >= xMin && x <= xMax && y >= yMin && y <= yMax {
                    seg.append(mapPoint(x, y))
                } else {
                    emitBranch(seg)
                    seg.removeAll()
                }
            }
            emitBranch(seg)
            if conic.showFoci && conic.kind == .ellipse && abs(rx - ry) > 1e-4 {
                if rx > ry {
                    let c = sqrt(rx * rx - ry * ry)
                    emitFocus(x: conic.cx - c, y: conic.cy, label: "F_1")
                    emitFocus(x: conic.cx + c, y: conic.cy, label: "F_2")
                } else {
                    let c = sqrt(ry * ry - rx * rx)
                    emitFocus(x: conic.cx, y: conic.cy - c, label: "F_1")
                    emitFocus(x: conic.cx, y: conic.cy + c, label: "F_2")
                }
            }

        case .parabola:
            let orient = conic.orientation ?? "up"
            let pVal = abs(conic.p ?? conic.a)
            let twoP = max(0.4, 2.0 * pVal)
            switch orient {
            case "right", "horizontal":
                let maxDx = max(0, xMax - conic.cx)
                let yBound = sqrt(twoP * maxDx)
                let yLo = max(yMin - conic.cy, -yBound)
                let yHi = min(yMax - conic.cy, yBound)
                if yHi > yLo + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let dy = yLo + (yHi - yLo) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + (dy * dy) / twoP, conic.cy + dy)
                    }
                    emitBranch(pts)
                }
                if conic.showFoci { emitFocus(x: conic.cx + pVal * 0.5, y: conic.cy, label: "F") }

            case "left":
                let maxDx = max(0, conic.cx - xMin)
                let yBound = sqrt(twoP * maxDx)
                let yLo = max(yMin - conic.cy, -yBound)
                let yHi = min(yMax - conic.cy, yBound)
                if yHi > yLo + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let dy = yLo + (yHi - yLo) * Double(i) / Double(steps)
                        return mapPoint(conic.cx - (dy * dy) / twoP, conic.cy + dy)
                    }
                    emitBranch(pts)
                }
                if conic.showFoci { emitFocus(x: conic.cx - pVal * 0.5, y: conic.cy, label: "F") }

            case "down":
                let maxDy = max(0, conic.cy - yMin)
                let xBound = sqrt(twoP * maxDy)
                let xLo = max(xMin - conic.cx, -xBound)
                let xHi = min(xMax - conic.cx, xBound)
                if xHi > xLo + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let dx = xLo + (xHi - xLo) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + dx, conic.cy - (dx * dx) / twoP)
                    }
                    emitBranch(pts)
                }
                if conic.showFoci { emitFocus(x: conic.cx, y: conic.cy - pVal * 0.5, label: "F") }

            default: // "up" / "vertical"
                let maxDy = max(0, yMax - conic.cy)
                let xBound = sqrt(twoP * maxDy)
                let xLo = max(xMin - conic.cx, -xBound)
                let xHi = min(xMax - conic.cx, xBound)
                if xHi > xLo + 1e-4 {
                    let pts = (0...steps).map { i -> CGPoint in
                        let dx = xLo + (xHi - xLo) * Double(i) / Double(steps)
                        return mapPoint(conic.cx + dx, conic.cy + (dx * dx) / twoP)
                    }
                    emitBranch(pts)
                }
                if conic.showFoci { emitFocus(x: conic.cx, y: conic.cy + pVal * 0.5, label: "F") }
            }
        }
        return out
    }

    /// 坐标系防盖正文 + 关联主体就近重定位器：
    /// - 基于 `computeBlankZoneCandidates`（实时最大空白矩形 + `preferredBlankZones`）寻找零重叠落位；
    /// - 当存在关联主体（如屏幕上的椭圆解析式 `x²/25 + y²/16 = 1`）时，即便模型把图像画到了屏幕另一端的远端空白，
    ///   只要关联解析式紧邻处有足够画图的干净空白区，就自动拉近至解析式旁（留 14pt 呼吸间距）且零重叠！
    private static func resolveNonOverlappingPlotRect(
        proposed: CGRect,
        avoidRects: [CGRect],
        preferredBlankZones: [CGRect],
        safeBounds: CGRect,
        subjectProximityRect: CGRect? = nil
    ) -> CGRect {
        let proposedArea = max(proposed.width * proposed.height, 1)
        func overlapRatio(_ candidate: CGRect) -> CGFloat {
            guard !avoidRects.isEmpty else { return 0 }
            var total: CGFloat = 0
            for r in avoidRects {
                let inter = candidate.intersection(r)
                if !inter.isNull && !inter.isEmpty {
                    total += inter.width * inter.height
                }
            }
            return total / max(candidate.width * candidate.height, 1)
        }

        let currentOv = overlapRatio(proposed)
        let outOfSafe = proposed.minX < safeBounds.minX - 2
            || proposed.maxX > safeBounds.maxX + 2
            || proposed.minY < safeBounds.minY - 2
            || proposed.maxY > safeBounds.maxY + 2
        let farFromSubject = subjectProximityRect.map { rectEdgeDistance(proposed, $0) > 130 } ?? false

        if currentOv <= 0.08 && !outOfSafe && !farFromSubject {
            return proposed
        }

        // 1) 基于 safeBounds \ avoidRects 与 preferredBlankZones 提取干净空白候选，并优先靠近关联主体
        let blankZones = computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: avoidRects,
            seededWith: preferredBlankZones,
            near: subjectProximityRect
        )
        let minZoneW: CGFloat = subjectProximityRect != nil ? 132 : 148
        let minZoneH: CGFloat = subjectProximityRect != nil ? 104 : 118
        let insetZones = blankZones
            .map { $0.intersection(safeBounds).insetBy(dx: 8, dy: 8) }
            .filter { !$0.isNull && $0.width >= minZoneW && $0.height >= minZoneH }

        var bestZoneFit: CGRect?
        var bestScore: CGFloat = -1e9
        for zone in insetZones {
            let targetW = min(zone.width, max(min(210, zone.width), min(proposed.width, zone.width)))
            let targetH = min(zone.height, max(min(160, zone.height), min(proposed.height, zone.height)))
            let fit = placeRectHuggingProximity(
                size: CGSize(width: targetW, height: targetH),
                inside: zone,
                hugging: subjectProximityRect,
                breathingGap: 14
            )
            let ov = overlapRatio(fit)
            let score: CGFloat
            if let prox = subjectProximityRect {
                let dist = rectEdgeDistance(fit, prox)
                let proxTerm = 400.0 / (1.0 + dist / 80.0)
                // 只要面积达到够画清晰坐标图的阈值（如 220×170 ≈ 37,400）即趋于饱和，绝不为了屏幕另一端极大空白牺牲就近性
                let adequacy = min(1.0, (targetW * targetH) / max(min(proposedArea, 44_000), 18_000))
                score = proxTerm + adequacy * 72.0 - ov * 650.0
            } else {
                let areaScore = (targetW * targetH) / proposedArea
                score = areaScore * 100.0 - ov * 480.0
            }
            if score > bestScore {
                bestScore = score
                bestZoneFit = fit
            }
        }

        if let bestZoneFit {
            let bestOv = overlapRatio(bestZoneFit)
            if currentOv <= 0.08 && !outOfSafe, let prox = subjectProximityRect {
                if bestOv <= 0.02 && rectEdgeDistance(bestZoneFit, prox) + 60 < rectEdgeDistance(proposed, prox) {
                    return bestZoneFit
                }
                return proposed
            }
            if bestOv < currentOv * 0.65 || outOfSafe || bestOv <= 0.02 {
                return bestZoneFit
            }
        }

        // 2) 其次尝试在安全可视区内做平滑平移避让
        if let shift = findNonCollidingShift(
            for: proposed,
            avoiding: avoidRects,
            preferredBlankZones: blankZones,
            in: safeBounds
        ) {
            let shifted = proposed.offsetBy(dx: shift.x, dy: shift.y)
            if overlapRatio(shifted) < currentOv || outOfSafe {
                return shifted
            }
        }
        let clamp = clampShiftInside(rect: proposed, safeBounds: safeBounds)
        return proposed.offsetBy(dx: clamp.x, dy: clamp.y)
    }

    // MARK: - 锚点定位与控制点构造辅助

    public static func resolveOrigin(
        anchor: RealtimeNormPoint?,
        mode: RealtimeAnchorMode,
        fontSize: CGFloat,
        context: StrokeSynthesisAnchorContext
    ) -> CGPoint {
        let vp = context.viewportBounds
        let safe = context.effectiveSafeBounds
        let raw: CGPoint
        switch mode {
        case .viewport:
            if let anchor {
                raw = anchor.toPoint(in: vp)
            } else if let zone = context.suggestedWriteZoneInViewport {
                raw = CGPoint(x: zone.minX + 8, y: zone.minY + 8)
            } else {
                raw = CGPoint(x: safe.minX + safe.width * 0.12, y: safe.minY + safe.height * 0.20)
            }
        case .laserInside:
            if let zone = context.suggestedWriteZoneInViewport {
                raw = CGPoint(x: zone.minX + 6, y: zone.minY + 6)
            } else if let box = context.laserBoxInViewport {
                let insetX = min(20, max(10, box.width * 0.10))
                let insetY = min(18, max(8, box.height * 0.12))
                raw = CGPoint(x: box.minX + insetX, y: box.minY + insetY)
            } else {
                raw = anchor?.toPoint(in: vp) ?? CGPoint(x: safe.minX + 24, y: safe.minY + 24)
            }
        case .laserCenter:
            if let box = context.laserBoxInViewport {
                raw = CGPoint(x: box.midX - fontSize * 1.4, y: box.midY - fontSize * 0.5)
            } else {
                raw = anchor?.toPoint(in: vp) ?? CGPoint(x: safe.midX - 60, y: safe.midY)
            }
        case .laserRight:
            if let zone = context.suggestedWriteZoneInViewport {
                raw = CGPoint(x: zone.minX + 8, y: zone.minY + 8)
            } else if let box = context.laserBoxInViewport {
                raw = CGPoint(x: box.maxX + 20, y: box.minY + 6)
            } else {
                raw = anchor?.toPoint(in: vp) ?? CGPoint(x: safe.midX, y: safe.midY)
            }
        case .laserBelow:
            if let box = context.laserBoxInViewport {
                raw = CGPoint(x: box.minX, y: box.maxY + 18)
            } else {
                raw = anchor?.toPoint(in: vp) ?? CGPoint(x: safe.midX - 80, y: safe.midY + 40)
            }
        case .laserAbove:
            if let box = context.laserBoxInViewport {
                raw = CGPoint(x: box.minX, y: box.minY - fontSize * 1.6)
            } else {
                raw = anchor?.toPoint(in: vp) ?? CGPoint(x: safe.midX - 80, y: safe.midY - 60)
            }
        }
        if mode == .laserCenter || context.allowOverlayOnExistingContent {
            let marginX: CGFloat = 20
            let marginY: CGFloat = 20
            return CGPoint(
                x: min(max(raw.x, vp.minX + marginX), max(vp.minX + marginX, vp.maxX - 96)),
                y: min(max(raw.y, vp.minY + marginY), max(vp.minY + marginY, vp.maxY - fontSize * 1.4))
            )
        }
        return CGPoint(
            x: min(max(raw.x, safe.minX), max(safe.minX, safe.maxX - 84)),
            y: min(max(raw.y, safe.minY), max(safe.minY, safe.maxY - fontSize * 1.35))
        )
    }

    internal enum PolylineRenderMode: Equatable {
        case closedPolygon
        case openSharpPolyline
        case smoothFreehand
    }

    /// 清洗多边形/折线顶点：去除相邻重合点、闭合时去除尾部重复起点、移除同一直线边上的多余共线中间点，
    /// 确保三角形严格输出 3 顶点（3 条直线边）、正方形 4 顶点（4 条直线边）、八边形 8 顶点（8 条直线边）。
    public static func cleanPolygonCorners(_ raw: [CGPoint], closed: Bool) -> [CGPoint] {
        guard !raw.isEmpty else { return [] }
        let rawBounds = raw.reduce(CGRect.null) { acc, pt in
            acc.isNull ? CGRect(origin: pt, size: .zero) : acc.union(CGRect(origin: pt, size: .zero))
        }
        let diag = hypot(rawBounds.width, rawBounds.height)
        let dupTol = max(1.5, min(4.0, diag * 0.012))

        // 1) 去相邻重合点
        var dedup: [CGPoint] = []
        dedup.reserveCapacity(raw.count)
        for pt in raw {
            if let prev = dedup.last, hypot(pt.x - prev.x, pt.y - prev.y) <= dupTol {
                continue
            }
            dedup.append(pt)
        }

        // 2) 闭合多边形：剥离尾部重复的起点，防止 snappedPolylinePoints 多拼一条 0 长度退化边
        if closed, dedup.count >= 4 {
            let closeTol = max(2.0, min(14.0, diag * 0.06))
            while dedup.count >= 4,
                  let first = dedup.first,
                  let last = dedup.last,
                  hypot(last.x - first.x, last.y - first.y) <= closeTol {
                dedup.removeLast()
            }
        }

        // 3) 闭合多边形：移除严格共线的多余边中点（偏转角 < 3.5° 且偏离弦 < 1.2pt）
        if closed, dedup.count >= 4 {
            var simplified = dedup
            var changed = true
            while changed && simplified.count > 3 {
                changed = false
                let count = simplified.count
                for i in 0..<count {
                    let prev = simplified[(i + count - 1) % count]
                    let curr = simplified[i]
                    let next = simplified[(i + 1) % count]
                    let v1x = curr.x - prev.x, v1y = curr.y - prev.y
                    let v2x = next.x - curr.x, v2y = next.y - curr.y
                    let l1 = hypot(v1x, v1y), l2 = hypot(v2x, v2y)
                    guard l1 > 0.001, l2 > 0.001 else {
                        simplified.remove(at: i)
                        changed = true
                        break
                    }
                    let cosAngle = min(max((v1x * v2x + v1y * v2y) / (l1 * l2), -1.0), 1.0)
                    let turn = acos(cosAngle)
                    let chord = hypot(next.x - prev.x, next.y - prev.y)
                    let perpDist = chord > 0.001
                        ? abs((next.y - prev.y) * curr.x - (next.x - prev.x) * curr.y + next.x * prev.y - next.y * prev.x) / chord
                        : 0
                    if turn < 3.5 * .pi / 180.0 && perpDist <= 1.2 {
                        simplified.remove(at: i)
                        changed = true
                        break
                    }
                }
            }
            return simplified
        }
        return dedup
    }

    /// 按真实视口尺寸生成几何精确的正 N 边形顶点（默认底边水平、等边长无纵横比拉伸）。
    public static func regularPolygonCorners(
        center: CGPoint,
        rx: CGFloat,
        ry: CGFloat,
        sides: Int,
        rotationRad: CGFloat = 0
    ) -> [CGPoint] {
        let n = min(max(sides, 3), 24)
        let baseStartAngle: CGFloat = {
            if n == 6 { return 0 }
            if n % 2 == 0 { return .pi / CGFloat(n) }
            return -.pi / 2.0
        }()
        let start = baseStartAngle + rotationRad
        var corners: [CGPoint] = []
        corners.reserveCapacity(n)
        for i in 0..<n {
            let a = start + (2.0 * .pi * CGFloat(i)) / CGFloat(n)
            corners.append(CGPoint(
                x: center.x + cos(a) * rx,
                y: center.y + sin(a) * ry
            ))
        }
        return corners
    }

    /// 解析 `draw_shape(kind: .rect)` 的 4 个角点：同时支持对角 2 点、4 顶点数组（不再把 `[TL, TR, BR, BL]` 压扁成水平线！）以及 `center + rx/ry/radius`。
    internal static func resolvedRectCorners(for cmd: DrawShapeCommand, in viewport: CGRect) -> [CGPoint] {
        let viewPoints = cmd.points.map { $0.toPoint(in: viewport) }
        if viewPoints.count == 2 {
            let a = viewPoints[0], b = viewPoints[1]
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
            if dx >= 2 && dy >= 2 {
                return [
                    CGPoint(x: min(a.x, b.x), y: min(a.y, b.y)),
                    CGPoint(x: max(a.x, b.x), y: min(a.y, b.y)),
                    CGPoint(x: max(a.x, b.x), y: max(a.y, b.y)),
                    CGPoint(x: min(a.x, b.x), y: max(a.y, b.y))
                ]
            }
        }
        if viewPoints.count >= 3 {
            let cleaned = cleanPolygonCorners(viewPoints, closed: true)
            if cleaned.count == 4 {
                return cleaned
            }
            let xs = viewPoints.map(\.x), ys = viewPoints.map(\.y)
            if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
               maxX - minX >= 2, maxY - minY >= 2 {
                return [
                    CGPoint(x: minX, y: minY),
                    CGPoint(x: maxX, y: minY),
                    CGPoint(x: maxX, y: maxY),
                    CGPoint(x: minX, y: maxY)
                ]
            }
        }
        let center = cmd.center?.toPoint(in: viewport) ?? viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY)
        let refEdge = min(viewport.width, viewport.height)
        let defaultHalf = max(24, CGFloat(cmd.radius ?? 0.12) * refEdge)
        let halfW = cmd.rx.map { max(12, CGFloat($0) * viewport.width) } ?? defaultHalf
        let halfH = cmd.ry.map { max(12, CGFloat($0) * viewport.height) } ?? defaultHalf
        let rot = CGFloat(cmd.rotationDeg) * .pi / 180.0
        let raw = [
            CGPoint(x: -halfW, y: -halfH),
            CGPoint(x: halfW, y: -halfH),
            CGPoint(x: halfW, y: halfH),
            CGPoint(x: -halfW, y: halfH)
        ]
        let cosR = cos(rot), sinR = sin(rot)
        return raw.map { p in
            CGPoint(
                x: center.x + p.x * cosR - p.y * sinR,
                y: center.y + p.x * sinR + p.y * cosR
            )
        }
    }

    /// 解析 `draw_shape(kind: .polygon)` 的干净顶点：支持任意 `points`（去重/去闭合重复/去共线）与 `sides + center + radius` 精确正多边形生成。
    internal static func resolvedPolygonCorners(for cmd: DrawShapeCommand, in viewport: CGRect) -> [CGPoint] {
        let viewPoints = cmd.points.map { $0.toPoint(in: viewport) }
        if viewPoints.count >= 3 {
            let cleaned = cleanPolygonCorners(viewPoints, closed: true)
            if cleaned.count >= 3 {
                return cleaned
            }
        }
        if let sides = cmd.sides, sides >= 3 {
            let rot = CGFloat(cmd.rotationDeg) * .pi / 180.0
            let refEdge = min(viewport.width, viewport.height)
            if viewPoints.count == 2 {
                let a = viewPoints[0], b = viewPoints[1]
                let center = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
                let r = max(18, min(abs(b.x - a.x), abs(b.y - a.y)) * 0.5)
                return regularPolygonCorners(center: center, rx: r, ry: r, sides: sides, rotationRad: rot)
            }
            let center = cmd.center?.toPoint(in: viewport) ?? viewPoints.first ?? CGPoint(x: viewport.midX, y: viewport.midY)
            let defaultR = max(24, CGFloat(cmd.radius ?? 0.14) * refEdge)
            let rx: CGFloat
            let ry: CGFloat
            if let explicitR = cmd.radius {
                let r = max(18, CGFloat(explicitR) * refEdge)
                rx = r
                ry = r
            } else if let explicitRx = cmd.rx, let explicitRy = cmd.ry {
                rx = max(16, CGFloat(explicitRx) * viewport.width)
                ry = max(16, CGFloat(explicitRy) * viewport.height)
            } else if let explicitRx = cmd.rx {
                let r = max(18, CGFloat(explicitRx) * refEdge)
                rx = r
                ry = r
            } else {
                rx = defaultR
                ry = defaultR
            }
            return regularPolygonCorners(center: center, rx: rx, ry: ry, sides: sides, rotationRad: rot)
        }
        return []
    }

    /// 识别 `draw_polyline` 传入点列属于「闭合多边形」「稀疏直边折线」还是「自由手绘曲线」：
    /// 闭合多边形与直边折线严格保留锐利顶点与直线边，绝不运行 `smoothPolyline` 切角变形！
    internal static func classifyPolylineForRendering(
        _ pts: [CGPoint],
        tool: RealtimeInkTool
    ) -> (mode: PolylineRenderMode, corners: [CGPoint]) {
        guard tool != .highlighter, pts.count >= 3 else {
            return (.smoothFreehand, pts)
        }
        let dedup = cleanPolygonCorners(pts, closed: false)
        guard dedup.count >= 3 else {
            return (.smoothFreehand, dedup)
        }
        let rawBounds = dedup.reduce(CGRect.null) { acc, pt in
            acc.isNull ? CGRect(origin: pt, size: .zero) : acc.union(CGRect(origin: pt, size: .zero))
        }
        let diag = hypot(rawBounds.width, rawBounds.height)
        guard diag >= 16 else {
            return (.smoothFreehand, dedup)
        }

        // 1) 闭合多边形判定：首尾距离小且顶点数稀疏（<= 24，避开 36 点光滑红圈椭圆）且存在明显折角（>= 26°）
        let closeDist = hypot(dedup.last!.x - dedup.first!.x, dedup.last!.y - dedup.first!.y)
        let isClosedLoop = dedup.count >= 4 && closeDist <= max(16.0, diag * 0.14)
        if isClosedLoop && dedup.count <= 24 {
            let corners = cleanPolygonCorners(dedup, closed: true)
            if corners.count >= 3 && corners.count <= 14 {
                var maxTurn: CGFloat = 0
                for i in 0..<corners.count {
                    let prev = corners[(i + corners.count - 1) % corners.count]
                    let curr = corners[i]
                    let next = corners[(i + 1) % corners.count]
                    let a1 = atan2(curr.y - prev.y, curr.x - prev.x)
                    let a2 = atan2(next.y - curr.y, next.x - curr.x)
                    var turn = abs(a2 - a1)
                    if turn > .pi { turn = 2 * .pi - turn }
                    maxTurn = max(maxTurn, turn)
                }
                if maxTurn >= 26.0 * .pi / 180.0 {
                    return (.closedPolygon, corners)
                }
            }
        }

        // 2) 开放直边折线判定（如直角符号、折线图、开放三角形两边）：3~10 个稀疏顶点、平均边长 >= 20pt、非波浪抖动
        if !isClosedLoop && dedup.count <= 10 {
            var segLengths: [CGFloat] = []
            for i in 0..<(dedup.count - 1) {
                segLengths.append(hypot(dedup[i + 1].x - dedup[i].x, dedup[i + 1].y - dedup[i].y))
            }
            let meanLen = segLengths.reduce(0, +) / CGFloat(max(segLengths.count, 1))
            var turns: [CGFloat] = []
            var signedTurns: [CGFloat] = []
            for i in 1..<(dedup.count - 1) {
                let a1 = atan2(dedup[i].y - dedup[i - 1].y, dedup[i].x - dedup[i - 1].x)
                let a2 = atan2(dedup[i + 1].y - dedup[i].y, dedup[i + 1].x - dedup[i].x)
                var diff = a2 - a1
                while diff > .pi { diff -= 2 * .pi }
                while diff < -.pi { diff += 2 * .pi }
                turns.append(abs(diff))
                signedTurns.append(diff)
            }
            let isAlternatingWave: Bool = {
                guard signedTurns.count >= 4, rawBounds.height <= 18 else { return false }
                var flips = 0
                for i in 1..<signedTurns.count where signedTurns[i] * signedTurns[i - 1] < 0 {
                    flips += 1
                }
                return flips >= 3
            }()
            if !isAlternatingWave && meanLen >= 20.0 && (turns.max() ?? 0) >= 25.0 * .pi / 180.0 {
                return (.openSharpPolyline, dedup)
            }
        }

        return (.smoothFreehand, dedup)
    }

    /// 严格按照 `ShapeGeometry.straight` 规范生成角点 3 重叠 + 均匀边插值点列（自动清洗重复闭合点，严防退化 0 长度边）。
    public static func snappedPolylinePoints(corners rawCorners: [CGPoint], closed: Bool) -> [CGPoint] {
        let corners = closed ? cleanPolygonCorners(rawCorners, closed: true) : cleanPolygonCorners(rawCorners, closed: false)
        guard corners.count >= 2 else { return corners }
        let ordered = closed ? corners + [corners[0]] : corners
        var out: [CGPoint] = []
        for idx in 0..<(ordered.count - 1) {
            let a = ordered[idx], b = ordered[idx + 1]
            if idx == 0 {
                out.append(contentsOf: [a, a, a])
            }
            let dist = hypot(b.x - a.x, b.y - a.y)
            guard dist > 0.05 else { continue }
            let steps = max(2, Int((dist / 14.0).rounded(.up)))
            for s in 1..<steps {
                let t = CGFloat(s) / CGFloat(steps)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            out.append(contentsOf: [b, b, b])
        }
        return out
    }

    /// 严格按照 `ShapeGeometry.ellipse` 规范生成等步角点列 + 末尾 3 点闭合重叠。
    public static func snappedEllipsePoints(
        center: CGPoint,
        rx: CGFloat,
        ry: CGFloat,
        rotationRad: CGFloat,
        steps: Int = 48
    ) -> [CGPoint] {
        let count = max(steps, 32)
        let cosR = cos(rotationRad), sinR = sin(rotationRad)
        var ring: [CGPoint] = []
        ring.reserveCapacity(count + 3)
        for i in 0..<count {
            let a = (CGFloat(i) / CGFloat(count)) * 2.0 * .pi
            let lx = rx * cos(a)
            let ly = ry * sin(a)
            ring.append(CGPoint(
                x: center.x + lx * cosR - ly * sinR,
                y: center.y + lx * sinR + ly * cosR
            ))
        }
        ring.append(ring[0])
        ring.append(ring[1])
        ring.append(ring[2])
        return ring
    }

    private static func arrowCorners(tail: CGPoint, tip: CGPoint, head: CGFloat) -> [CGPoint] {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        let wingA = CGPoint(x: tip.x + cos(angle + 2.62) * head, y: tip.y + sin(angle + 2.62) * head)
        let wingB = CGPoint(x: tip.x + cos(angle - 2.62) * head, y: tip.y + sin(angle - 2.62) * head)
        return [tail, tip, wingA, tip, wingB]
    }

    internal static func emitShapeStrokes(
        _ points: [CGPoint],
        colorHex: String,
        lineWidth: CGFloat,
        dashed: Bool,
        snapped: Bool
    ) -> [SynthesizedStroke] {
        if dashed {
            return splitDashed(points: points, dashLength: max(8, lineWidth * 3.2), gapLength: max(6, lineWidth * 2.4)).map {
                buildUniformStroke(points: $0, colorHex: colorHex, lineWidth: lineWidth, snapped: false)
            }
        }
        return [buildUniformStroke(points: points, colorHex: colorHex, lineWidth: lineWidth, snapped: snapped)]
    }

    private static func buildUniformStroke(
        points: [CGPoint],
        colorHex: String,
        lineWidth: CGFloat,
        snapped: Bool
    ) -> SynthesizedStroke {
        let totalLen = pathLength(points)
        let duration = min(max(0.14 + Double(totalLen) / 900.0, 0.14), 0.45)
        var acc: CGFloat = 0
        var built: [SynthesizedStrokePoint] = []
        built.reserveCapacity(points.count)
        let countMinusOne = Double(max(points.count - 1, 1))
        var lastTime: TimeInterval = -1
        for i in points.indices {
            if i > 0 { acc += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
            // 与 ShapeSnap 对齐：确保三重角点 [c, c, c] 的 timeOffset 严格单调递增，防止 PencilKit 合并相邻角点控制点
            let arcFrac = totalLen > 0.001 ? Double(acc / totalLen) : (Double(i) / countMinusOne)
            let idxFrac = Double(i) / countMinusOne
            let blended = (arcFrac * 0.96 + idxFrac * 0.04) * duration
            let t = max(blended, lastTime + 0.0002)
            lastTime = t
            built.append(SynthesizedStrokePoint(
                location: points[i],
                size: CGSize(width: lineWidth, height: lineWidth),
                opacity: 1.0,
                azimuth: 0,
                force: 0.55,
                timeOffset: t
            ))
        }
        return SynthesizedStroke(
            tool: .monoline,
            colorHex: colorHex,
            lineWidth: lineWidth,
            opacity: 1.0,
            points: built,
            isSnappedShape: snapped,
            animationDuration: duration
        )
    }

    /// 拟真手写笔锋合成：根据曲率放慢、起收笔轻微收锋，使 AI 板书具有真实 Apple Pencil 呼吸感。
    private static func buildHandwritingStroke(
        points: [CGPoint],
        tool: RealtimeInkTool,
        colorHex: String,
        lineWidth: CGFloat,
        fineResampling: Bool = false
    ) -> SynthesizedStroke {
        let opacity: CGFloat = {
            switch tool {
            case .highlighter: return 0.42
            case .pencil: return 0.86
            case .marker: return 0.95
            default: return 1.0
            }
        }()
        let effectiveWidth: CGFloat = {
            switch tool {
            case .highlighter: return max(14, lineWidth * 4.2)
            case .marker: return lineWidth * 1.15
            default: return lineWidth
            }
        }()

        if points.count == 1 {
            let dot = SynthesizedStrokePoint(
                location: points[0],
                size: CGSize(width: effectiveWidth * 1.15, height: effectiveWidth * 1.15),
                opacity: opacity,
                force: 0.6,
                timeOffset: 0
            )
            return SynthesizedStroke(
                tool: tool,
                colorHex: colorHex,
                lineWidth: effectiveWidth,
                opacity: opacity,
                points: [dot],
                isSnappedShape: false,
                animationDuration: 0.06
            )
        }

        let step = fineResampling ? max(1.0, effectiveWidth * 0.52) : max(1.8, effectiveWidth * 0.65)
        let resampled = resamplePath(points, step: step)
        let totalLen = max(pathLength(resampled), 0.1)
        let duration = min(max(0.06 + Double(totalLen) / 760.0, 0.06), 0.30)
        var acc: CGFloat = 0
        var built: [SynthesizedStrokePoint] = []
        built.reserveCapacity(resampled.count)

        for i in resampled.indices {
            if i > 0 {
                acc += hypot(resampled[i].x - resampled[i - 1].x, resampled[i].y - resampled[i - 1].y)
            }
            let frac = acc / totalLen
            let taperIn: CGFloat = fineResampling
                ? min(1.0, 0.90 + 0.10 * (frac / 0.12))
                : min(1.0, 0.82 + 0.18 * (frac / 0.14))
            let taperOut: CGFloat = fineResampling
                ? min(1.0, 0.88 + 0.12 * ((1.0 - frac) / 0.14))
                : min(1.0, 0.78 + 0.22 * ((1.0 - frac) / 0.16))
            let w: CGFloat = (tool == .highlighter || tool == .monoline || tool == .marker)
                ? effectiveWidth
                : max(0.8, effectiveWidth * min(taperIn, taperOut))
            let h: CGFloat = tool == .highlighter ? w * 0.38 : w
            built.append(SynthesizedStrokePoint(
                location: resampled[i],
                size: CGSize(width: w, height: h),
                opacity: opacity,
                azimuth: 0,
                force: 0.52,
                timeOffset: Double(frac) * duration
            ))
        }

        return SynthesizedStroke(
            tool: tool,
            colorHex: colorHex,
            lineWidth: effectiveWidth,
            opacity: opacity,
            points: built,
            isSnappedShape: false,
            animationDuration: duration
        )
    }

    private static func resamplePath(_ pts: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        var out: [CGPoint] = [pts[0]]
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let d = hypot(b.x - a.x, b.y - a.y)
            if d > step * 1.4 {
                let n = max(2, Int((d / step).rounded(.up)))
                for k in 1...n {
                    let t = CGFloat(k) / CGFloat(n)
                    out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
            } else if d >= 0.4 {
                out.append(b)
            }
        }
        if let last = pts.last, let outLast = out.last, hypot(last.x - outLast.x, last.y - outLast.y) > 0.2 {
            out.append(last)
        }
        return out
    }

    private static func smoothPolyline(_ pts: [CGPoint]) -> [CGPoint] {
        guard pts.count >= 3 else { return pts }
        var out: [CGPoint] = [pts[0]]
        for i in 1..<(pts.count - 1) {
            let prev = pts[i - 1], curr = pts[i], next = pts[i + 1]
            let mid1 = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
            let mid2 = CGPoint(x: (curr.x + next.x) * 0.5, y: (curr.y + next.y) * 0.5)
            for s in 1...4 {
                let t = CGFloat(s) / 4.0
                let mt = 1 - t
                let p = CGPoint(
                    x: mt * mt * mid1.x + 2 * mt * t * curr.x + t * t * mid2.x,
                    y: mt * mt * mid1.y + 2 * mt * t * curr.y + t * t * mid2.y
                )
                out.append(p)
            }
        }
        out.append(pts.last!)
        return out
    }

    private static func splitDashed(points: [CGPoint], dashLength: CGFloat, gapLength: CGFloat) -> [[CGPoint]] {
        guard points.count >= 2 else { return [points] }
        var runs: [[CGPoint]] = []
        var active: [CGPoint] = [points[0]]
        var isDash = true
        var remaining = dashLength
        for i in 1..<points.count {
            var prev = points[i - 1]
            let target = points[i]
            var segLen = hypot(target.x - prev.x, target.y - prev.y)
            while segLen > remaining && segLen > 0.001 {
                let r = remaining / segLen
                let split = CGPoint(x: prev.x + (target.x - prev.x) * r, y: prev.y + (target.y - prev.y) * r)
                if isDash {
                    active.append(split)
                    if active.count >= 2 { runs.append(active) }
                    active = []
                    isDash = false
                    remaining = gapLength
                } else {
                    isDash = true
                    active = [split]
                    remaining = dashLength
                }
                prev = split
                segLen = hypot(target.x - prev.x, target.y - prev.y)
            }
            if isDash { active.append(target) }
            remaining -= segLen
        }
        if isDash && active.count >= 2 { runs.append(active) }
        return runs
    }

    private static func pathLength(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        }
        return total
    }

    private static func niceTickStep(range: Double) -> Double {
        let raw = max(range, 0.001) / 6.0
        let mag = pow(10.0, floor(log10(raw)))
        let norm = raw / mag
        if norm <= 1.2 { return 1 * mag }
        if norm <= 2.5 { return 2 * mag }
        if norm <= 6.0 { return 5 * mag }
        return 10 * mag
    }

    private static func normalizeColorHex(_ raw: String?, fallback: String) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return fallback
        }
        if trimmed.hasPrefix("#") && (trimmed.count == 7 || trimmed.count == 9) {
            return trimmed
        }
        switch trimmed.lowercased() {
        case "red", "crimson": return "#E0453A"
        case "blue", "accent": return "#1E78FF"
        case "navy", "pen": return "#1E4FB8"
        case "green": return "#2E9E62"
        case "orange", "amber": return "#F28C28"
        case "purple", "violet": return "#8A4FD8"
        case "yellow": return "#F2C230"
        case "black", "ink": return "#1C1E22"
        default: return fallback
        }
    }

    // MARK: - CoreText CJK 单线中轴骨架提取与通用字形回退（纯 Swift 零依赖，线程安全缓存）

    public static let defaultCoreTextGlyphProvider: ExternalGlyphProvider = { character, box in
        #if canImport(CoreText)
        let isCJK = isCJKIdeographOrSymbol(character)
        if isCJK {
            let normalized = CJKSkeletonGlyphEngine.shared.normalizedStrokes(for: character)
            if !normalized.isEmpty {
                return normalized.map { stroke in
                    stroke.map { pt in
                        CGPoint(
                            x: box.minX + pt.x * box.width,
                            y: box.minY + pt.y * box.height
                        )
                    }
                }
            }
        }
        return coreTextOutlineFallback(character: character, box: box)
        #else
        return []
        #endif
    }

    public static func isCJKIdeographOrSymbol(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar)
            || (0x20000...0x2FA1F).contains(scalar)
    }

    #if canImport(CoreText)
    private static func coreTextOutlineFallback(character: Character, box: CGRect) -> [[CGPoint]] {
        let str = String(character)
        let fontSize = max(box.height * 0.90, 12)
        let baseFont = CTFontCreateWithName("PingFangSC-Ultralight" as CFString, fontSize, nil)
        var utf16 = Array(str.utf16)
        var glyphs = Array<CGGlyph>(repeating: 0, count: utf16.count)
        var resolvedFont = baseFont

        if !CTFontGetGlyphsForCharacters(baseFont, &utf16, &glyphs, utf16.count) || (glyphs.first ?? 0) == 0 {
            let fallbackFont = CTFontCreateForString(baseFont, str as CFString, CFRange(location: 0, length: utf16.count))
            if CTFontGetGlyphsForCharacters(fallbackFont, &utf16, &glyphs, utf16.count), (glyphs.first ?? 0) != 0 {
                resolvedFont = fallbackFont
            } else {
                let regularFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, fontSize, nil)
                let fallbackRegular = CTFontCreateForString(regularFont, str as CFString, CFRange(location: 0, length: utf16.count))
                guard CTFontGetGlyphsForCharacters(fallbackRegular, &utf16, &glyphs, utf16.count),
                      (glyphs.first ?? 0) != 0 else {
                    return []
                }
                resolvedFont = fallbackRegular
            }
        }
        guard let glyph = glyphs.first, glyph != 0,
              let cgPath = CTFontCreatePathForGlyph(resolvedFont, glyph, nil) else {
            return []
        }
        let pathBounds = cgPath.boundingBoxOfPath
        guard !pathBounds.isNull, pathBounds.width > 0.05, pathBounds.height > 0.05 else { return [] }

        let ascent = max(CTFontGetAscent(resolvedFont), fontSize * 0.72)
        let descent = max(CTFontGetDescent(resolvedFont), fontSize * 0.18)
        let emHeight = max(ascent + descent, 1)
        let naturalScale = (box.height * 0.94) / emHeight
        let fitScale = min(box.width * 0.96 / pathBounds.width, box.height * 0.96 / pathBounds.height)
        let scale = min(naturalScale, fitScale)

        let offsetX = box.midX - pathBounds.midX * scale
        var baselineY = box.minY + box.height * 0.80
        let mappedTop = baselineY - pathBounds.maxY * scale
        let mappedBottom = baselineY - pathBounds.minY * scale
        if mappedTop < box.minY {
            baselineY += (box.minY - mappedTop)
        } else if mappedBottom > box.maxY {
            baselineY -= (mappedBottom - box.maxY)
        }

        var subpaths: [[CGPoint]] = []
        var current: [CGPoint] = []

        cgPath.applyWithBlock { elementPtr in
            let el = elementPtr.pointee
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * scale + offsetX, y: baselineY - p.y * scale)
            }
            switch el.type {
            case .moveToPoint:
                if current.count >= 2 { subpaths.append(current) }
                current = [map(el.points[0])]
            case .addLineToPoint:
                current.append(map(el.points[0]))
            case .addQuadCurveToPoint:
                let p0 = current.last ?? map(el.points[0])
                let c = map(el.points[0])
                let p1 = map(el.points[1])
                for s in 1...4 {
                    let t = CGFloat(s) / 4.0, mt = 1 - t
                    current.append(CGPoint(
                        x: mt * mt * p0.x + 2 * mt * t * c.x + t * t * p1.x,
                        y: mt * mt * p0.y + 2 * mt * t * c.y + t * t * p1.y
                    ))
                }
            case .addCurveToPoint:
                let p0 = current.last ?? map(el.points[0])
                let c1 = map(el.points[0])
                let c2 = map(el.points[1])
                let p1 = map(el.points[2])
                for s in 1...5 {
                    let t = CGFloat(s) / 5.0, mt = 1 - t
                    current.append(CGPoint(
                        x: mt*mt*mt*p0.x + 3*mt*mt*t*c1.x + 3*mt*t*t*c2.x + t*t*t*p1.x,
                        y: mt*mt*mt*p0.y + 3*mt*mt*t*c1.y + 3*mt*t*t*c2.y + t*t*t*p1.y
                    ))
                }
            case .closeSubpath:
                if let first = current.first, current.count >= 2 {
                    current.append(first)
                    subpaths.append(current)
                }
                current = []
            @unknown default:
                break
            }
        }
        if current.count >= 2 { subpaths.append(current) }
        return subpaths
    }
    #endif
}

// MARK: - 纯 Swift CJK 单线中轴骨架矢量化引擎（高分辨率光栅化 + Guo-Hall 细化 + 交叉切线顺滑接续 + 线程安全缓存）

#if canImport(CoreText)
public final class CJKSkeletonGlyphEngine: @unchecked Sendable {
    public static let shared = CJKSkeletonGlyphEngine()

    public struct Config: Hashable, Sendable {
        public var gridSize: Int
        public var fontName: String
        public var fontSizeRatio: CGFloat
        public var threshold: UInt8
        public var maxSpurPixels: Int
        public var tangentContinueMinDot: CGFloat
        public var rdpEpsilon: CGFloat

        public init(
            gridSize: Int = 72,
            fontName: String = "PingFangSC-Regular",
            fontSizeRatio: CGFloat = 0.80,
            threshold: UInt8 = 128,
            maxSpurPixels: Int = 2,
            tangentContinueMinDot: CGFloat = 0.62,
            rdpEpsilon: CGFloat = 0.55
        ) {
            self.gridSize = gridSize
            self.fontName = fontName
            self.fontSizeRatio = fontSizeRatio
            self.threshold = threshold
            self.maxSpurPixels = maxSpurPixels
            self.tangentContinueMinDot = tangentContinueMinDot
            self.rdpEpsilon = rdpEpsilon
        }
    }

    private let lock = NSLock()
    private var cache: [Character: [[CGPoint]]] = [:]
    private let config: Config
    private let cachedFont: CTFont

    public init(config: Config = Config()) {
        self.config = config
        let pt = CGFloat(config.gridSize) * config.fontSizeRatio
        self.cachedFont = Self.resolvePreferredCJKFont(name: config.fontName, size: pt)
    }

    public func clearCache() {
        lock.withLock { cache.removeAll(keepingCapacity: true) }
    }

    public var cachedGlyphCount: Int {
        lock.withLock { cache.count }
    }

    /// 返回归一化到 `[0, 1] × [0, 1]` 的单线中轴笔迹集合（已按自然书写顺序排序并做线程安全缓存）。
    public func normalizedStrokes(for character: Character) -> [[CGPoint]] {
        if let hit = lock.withLock({ cache[character] }) {
            return hit
        }
        let extracted = extractNormalizedStrokes(for: character)
        lock.withLock {
            if cache.count > 2048 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[character] = extracted
        }
        return extracted
    }

    private static func resolvePreferredCJKFont(name: String, size: CGFloat) -> CTFont {
        let candidates = [name, "PingFangSC-Regular", "STHeitiSC-Medium", "HiraginoSansGB-W3", "Heiti SC"]
        for cand in candidates {
            let f = CTFontCreateWithName(cand as CFString, size, nil)
            let psName = CTFontCopyPostScriptName(f) as String
            if psName.lowercased().contains(cand.lowercased().replacingOccurrences(of: " ", with: ""))
                || psName.lowercased().contains("pingfang")
                || psName.lowercased().contains("heiti")
                || psName.lowercased().contains("hiragino") {
                return f
            }
        }
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    private func extractNormalizedStrokes(for character: Character) -> [[CGPoint]] {
        let n = config.gridSize
        guard var grid = rasterizeBinaryGrid(for: character, size: n) else {
            return []
        }

        // 1) Guo-Hall 双子迭代形态学细化 -> 严格 1px 中轴骨架
        guoHallThin(&grid, size: n)
        // 2) 清理交叉点附近的多余 3-clique 阶梯像素，保持 L 拐角锐利
        pruneJunctionCliques(&grid, size: n)
        // 3) 8-邻域连通图提取 + 交叉聚簇 + 短毛刺剔除 + 共线切线顺滑接续
        let rawPolylines = traceContinuousStrokes(from: grid, size: n)
        guard !rawPolylines.isEmpty else { return [] }

        // 4) 保持拐角锐利的轻度平滑 + RDP 压缩 + 归一化到 [0, 1] × [0, 1] + 自然书写顺序排序
        let pad = CGFloat(n) * 0.08
        let usable = max(1, CGFloat(n) - pad * 2)
        var normalized: [[CGPoint]] = []
        normalized.reserveCapacity(rawPolylines.count)

        for poly in rawPolylines where !poly.isEmpty {
            let smoothed = cornerPreservingSmoothAndSimplify(poly, epsilon: config.rdpEpsilon)
            let oriented = orientStrokeNaturally(smoothed)
            let mapped = oriented.map { pt in
                CGPoint(
                    x: min(max((pt.x - pad) / usable, 0.0), 1.0),
                    y: min(max((pt.y - pad) / usable, 0.0), 1.0)
                )
            }
            if !mapped.isEmpty {
                normalized.append(mapped)
            }
        }

        // 按从上到下、从左到右近似自然汉字笔顺排序（提升 120Hz 逐笔动画观感）
        normalized.sort { lhs, rhs in
            let lFirst = lhs[0], rFirst = rhs[0]
            let lScore = lFirst.y * 0.72 + lFirst.x * 0.28
            let rScore = rFirst.y * 0.72 + rFirst.x * 0.28
            return lScore < rScore
        }
        return normalized
    }

    /// 用 CoreText 将单个汉字高分辨率光栅化为 `size × size` 二值位图（严格固定 em 基线，绝不拉伸小字/扁字）。
    private func rasterizeBinaryGrid(for character: Character, size n: Int) -> [UInt8]? {
        let str = String(character)
        var utf16 = Array(str.utf16)
        var glyphs = Array<CGGlyph>(repeating: 0, count: utf16.count)
        var font = cachedFont

        if !CTFontGetGlyphsForCharacters(font, &utf16, &glyphs, utf16.count) || (glyphs.first ?? 0) == 0 {
            let fb = CTFontCreateForString(font, str as CFString, CFRange(location: 0, length: utf16.count))
            guard CTFontGetGlyphsForCharacters(fb, &utf16, &glyphs, utf16.count), (glyphs.first ?? 0) != 0 else {
                return nil
            }
            font = fb
        }
        guard var glyph = glyphs.first, glyph != 0 else { return nil }

        var boundingRect = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &boundingRect, 1)
        guard !boundingRect.isNull, boundingRect.width > 0.5 || boundingRect.height > 0.5 else {
            return nil
        }

        var pixels = [UInt8](repeating: 0, count: n * n)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: n,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)

        // 统一汉字方块基线（PingFangSC/Heiti 中 58pt 汉字视觉范围约 [-0.12*pt, +0.88*pt]，垂直中点 ~0.38*pt）
        let pt = CTFontGetSize(font)
        let margin: CGFloat = max(3, CGFloat(n) * 0.06)
        let drawX = (CGFloat(n) - boundingRect.width) * 0.5 - boundingRect.origin.x
        var baselineY = CGFloat(n) * 0.5 - pt * 0.375
        // 若个别超高/超低字形贴边，仅作最小钳制避免裁切
        let topY = baselineY + boundingRect.maxY
        let bottomY = baselineY + boundingRect.minY
        if topY > CGFloat(n) - margin {
            baselineY -= (topY - (CGFloat(n) - margin))
        }
        if bottomY < margin {
            baselineY += (margin - bottomY)
        }

        var position = CGPoint(x: drawX, y: baselineY)
        CTFontDrawGlyphs(font, &glyph, &position, 1, ctx)

        var binary = [UInt8](repeating: 0, count: n * n)
        let thresh = config.threshold
        var hasInk = false
        pixels.withUnsafeBufferPointer { src in
            binary.withUnsafeMutableBufferPointer { dst in
                for y in 1..<(n - 1) {
                    let row = y * n
                    for x in 1..<(n - 1) {
                        if src[row + x] >= thresh {
                            dst[row + x] = 1
                            hasInk = true
                        }
                    }
                }
            }
        }
        return hasInk ? binary : nil
    }

    /// Guo-Hall (1989) 双子迭代并行细化算法（紧包围盒 + UnsafeBuffer 零边界检查开销）：严格保留 8-连通性与端点，产出无锯齿 1px 中轴骨架。
    private func guoHallThin(_ grid: inout [UInt8], size n: Int) {
        var minX = n, maxX = 0, minY = n, maxY = 0
        grid.withUnsafeBufferPointer { buf in
            for y in 1..<(n - 1) {
                let row = y * n
                for x in 1..<(n - 1) {
                    if buf[row + x] != 0 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
        }
        guard minX <= maxX, minY <= maxY else { return }
        let y0 = max(1, minY), y1 = min(n - 2, maxY)
        let x0 = max(1, minX), x1 = min(n - 2, maxX)

        var toDelete = [Int]()
        toDelete.reserveCapacity(n * 4)

        grid.withUnsafeMutableBufferPointer { buf in
            for _ in 0..<40 {
                var changed = false
                for subIter in 0..<2 {
                    toDelete.removeAll(keepingCapacity: true)
                    for y in y0...y1 {
                        let row = y * n
                        let rowUp = row - n
                        let rowDn = row + n
                        for x in x0...x1 {
                            let idx = row + x
                            if buf[idx] == 0 { continue }

                            let p2 = buf[rowUp + x]
                            let p3 = buf[rowUp + x + 1]
                            let p4 = buf[row + x + 1]
                            let p5 = buf[rowDn + x + 1]
                            let p6 = buf[rowDn + x]
                            let p7 = buf[rowDn + x - 1]
                            let p8 = buf[row + x - 1]
                            let p9 = buf[rowUp + x - 1]

                            let c = ((p2 ^ 1) & (p3 | p4))
                                &+ ((p4 ^ 1) & (p5 | p6))
                                &+ ((p6 ^ 1) & (p7 | p8))
                                &+ ((p8 ^ 1) & (p9 | p2))
                            if c != 1 { continue }

                            let n1 = (p9 | p2) &+ (p3 | p4) &+ (p5 | p6) &+ (p7 | p8)
                            let n2 = (p2 | p3) &+ (p4 | p5) &+ (p6 | p7) &+ (p8 | p9)
                            let nn = n1 < n2 ? n1 : n2
                            if nn < 2 || nn > 3 { continue }

                            let m: UInt8 = (subIter == 0)
                                ? ((p6 | p7 | (p9 ^ 1)) & p8)
                                : ((p2 | p3 | (p5 ^ 1)) & p4)
                            if m == 0 {
                                toDelete.append(idx)
                            }
                        }
                    }
                    if !toDelete.isEmpty {
                        changed = true
                        for idx in toDelete {
                            buf[idx] = 0
                        }
                    }
                }
                if !changed { break }
            }
        }
    }

    /// 清理交叉处残留的 3-像素小三角冗余点（仅在保持 8-连通且不圆化普通 90° L 拐角的前提下删除）。
    private func pruneJunctionCliques(_ grid: inout [UInt8], size n: Int) {
        grid.withUnsafeMutableBufferPointer { buf in
            for y in 1..<(n - 1) {
                let row = y * n
                let rowUp = row - n
                let rowDn = row + n
                for x in 1..<(n - 1) {
                    let idx = row + x
                    if buf[idx] == 0 { continue }

                    let p2 = buf[rowUp + x]
                    let p3 = buf[rowUp + x + 1]
                    let p4 = buf[row + x + 1]
                    let p5 = buf[rowDn + x + 1]
                    let p6 = buf[rowDn + x]
                    let p7 = buf[rowDn + x - 1]
                    let p8 = buf[row + x - 1]
                    let p9 = buf[rowUp + x - 1]

                    let deg = p2 &+ p3 &+ p4 &+ p5 &+ p6 &+ p7 &+ p8 &+ p9
                    if deg < 3 { continue }

                    let c = ((p2 ^ 1) & (p3 | p4))
                        &+ ((p4 ^ 1) & (p5 | p6))
                        &+ ((p6 ^ 1) & (p7 | p8))
                        &+ ((p8 ^ 1) & (p9 | p2))
                    let hasOrthPair = (p2 & p4) | (p4 & p6) | (p6 & p8) | (p8 & p2)
                    if c == 1 && hasOrthPair != 0 {
                        buf[idx] = 0
                    }
                }
            }
        }
    }

    private struct RawEdge {
        var points: [CGPoint]
        var startJunction: Int?
        var endJunction: Int?
        var isClosedLoop: Bool
        var pruned: Bool = false
    }

    private struct EdgeEndRef: Hashable {
        let edgeIndex: Int
        let isStart: Bool
    }

    /// 8-邻域单笔路径提取：交叉聚簇 + 剔除交叉短毛刺 + 交叉处按切线方向顺滑接续共线笔画。
    private func traceContinuousStrokes(from grid: [UInt8], size n: Int) -> [[CGPoint]] {
        let offsets: [(Int, Int)] = [
            (0, -1), (1, -1), (1, 0), (1, 1),
            (0, 1), (-1, 1), (-1, 0), (-1, -1)
        ]

        var neighbors: [Int: [Int]] = [:]
        neighbors.reserveCapacity(n * 6)
        var activePixels: [Int] = []
        activePixels.reserveCapacity(n * 6)

        for y in 1..<(n - 1) {
            let row = y * n
            for x in 1..<(n - 1) {
                let idx = row + x
                if grid[idx] == 0 { continue }
                activePixels.append(idx)
                var nbs: [Int] = []
                nbs.reserveCapacity(4)
                for (dx, dy) in offsets {
                    let ni = (y + dy) * n + (x + dx)
                    if grid[ni] != 0 {
                        nbs.append(ni)
                    }
                }
                neighbors[idx] = nbs
            }
        }
        guard !activePixels.isEmpty else { return [] }

        @inline(__always)
        func pointOf(_ idx: Int) -> CGPoint {
            CGPoint(x: CGFloat(idx % n) + 0.5, y: CGFloat(idx / n) + 0.5)
        }

        // 1) 将相邻的交叉像素（degree >= 3）聚簇为统一的交叉节点（解决十字交叉形成双 T 微桥的问题）
        var junctionOfPixel: [Int: Int] = [:]
        var junctionCentroids: [CGPoint] = []
        var junctionMembers: [[Int]] = []

        for pid in activePixels {
            guard (neighbors[pid]?.count ?? 0) >= 3, junctionOfPixel[pid] == nil else { continue }
            let jID = junctionCentroids.count
            var queue = [pid]
            var head = 0
            junctionOfPixel[pid] = jID
            var sumX: CGFloat = 0
            var sumY: CGFloat = 0
            while head < queue.count {
                let cur = queue[head]
                head += 1
                let pt = pointOf(cur)
                sumX += pt.x
                sumY += pt.y
                for nb in neighbors[cur] ?? [] {
                    if (neighbors[nb]?.count ?? 0) >= 3 && junctionOfPixel[nb] == nil {
                        junctionOfPixel[nb] = jID
                        queue.append(nb)
                    }
                }
            }
            junctionMembers.append(queue)
            junctionCentroids.append(CGPoint(x: sumX / CGFloat(queue.count), y: sumY / CGFloat(queue.count)))
        }

        var edges: [RawEdge] = []
        var visitedChainPixel = Set<Int>()
        var visitedEndpoint = Set<Int>()
        var visitedDirectPair = Set<UInt64>()

        @inline(__always)
        func pairKey(_ a: Int, _ b: Int) -> UInt64 {
            let lo = UInt64(min(a, b))
            let hi = UInt64(max(a, b))
            return (lo << 32) | hi
        }

        // 2a) 孤立单像素点（如短点 `丶` 细化到 1px）保留为自然短斜点，绝不丢失
        for pid in activePixels {
            let deg = neighbors[pid]?.count ?? 0
            if deg == 0 {
                let pt = pointOf(pid)
                edges.append(RawEdge(
                    points: [CGPoint(x: pt.x - 0.55, y: pt.y - 0.45), CGPoint(x: pt.x + 0.65, y: pt.y + 0.55)],
                    startJunction: nil,
                    endJunction: nil,
                    isClosedLoop: false
                ))
            }
        }

        // 2b) 从所有端点（degree == 1）出发追踪非分支链，直至另一端点或交叉节点
        for start in activePixels {
            guard (neighbors[start]?.count ?? 0) == 1, !visitedEndpoint.contains(start) else { continue }
            guard let firstNext = neighbors[start]?.first else { continue }

            visitedEndpoint.insert(start)
            var pts: [CGPoint] = [pointOf(start)]
            var prev = start
            var cur = firstNext
            var endJ: Int?

            while true {
                if let jID = junctionOfPixel[cur] {
                    pts.append(junctionCentroids[jID])
                    endJ = jID
                    break
                }
                let deg = neighbors[cur]?.count ?? 0
                pts.append(pointOf(cur))
                if deg == 1 {
                    visitedEndpoint.insert(cur)
                    break
                }
                visitedChainPixel.insert(cur)
                let nexts = (neighbors[cur] ?? []).filter { $0 != prev }
                guard let next = nexts.first else { break }
                prev = cur
                cur = next
            }
            edges.append(RawEdge(points: pts, startJunction: nil, endJunction: endJ, isClosedLoop: false))
        }

        // 2c) 从每个交叉节点出发，追踪连接两个交叉节点（或形成闭合环回到自身）的链
        for jID in 0..<junctionMembers.count {
            let startCentroid = junctionCentroids[jID]
            for member in junctionMembers[jID] {
                for nb in neighbors[member] ?? [] {
                    if junctionOfPixel[nb] != nil { continue }
                    let deg = neighbors[nb]?.count ?? 0
                    if deg == 1 { continue } // 已由 2b 从端点侧追踪完毕
                    if visitedChainPixel.contains(nb) { continue }
                    let key = pairKey(member, nb)
                    if visitedDirectPair.contains(key) { continue }
                    visitedDirectPair.insert(key)

                    var pts: [CGPoint] = [startCentroid]
                    var prev = member
                    var cur = nb
                    var endJ: Int?

                    while true {
                        if let hitJ = junctionOfPixel[cur] {
                            pts.append(junctionCentroids[hitJ])
                            endJ = hitJ
                            visitedDirectPair.insert(pairKey(prev, cur))
                            break
                        }
                        pts.append(pointOf(cur))
                        visitedChainPixel.insert(cur)
                        let degCur = neighbors[cur]?.count ?? 0
                        if degCur <= 1 {
                            visitedEndpoint.insert(cur)
                            break
                        }
                        // 避开立刻回头撞回同聚簇像素（除非已走过至少 2 步形成真正回路）
                        let cands = (neighbors[cur] ?? []).filter { $0 != prev }
                        let preferred = cands.first { cand in
                            if let cj = junctionOfPixel[cand], cj == jID, pts.count <= 2 {
                                return false
                            }
                            return true
                        } ?? cands.first
                        guard let next = preferred else { break }
                        prev = cur
                        cur = next
                        if pts.count > n * n { break }
                    }

                    // 丢弃交叉聚簇边沿上的微三角自环（<= 3 点且首尾同交叉）
                    if endJ == jID && pts.count <= 4 {
                        continue
                    }
                    edges.append(RawEdge(
                        points: pts,
                        startJunction: jID,
                        endJunction: endJ,
                        isClosedLoop: (endJ == jID)
                    ))
                }
            }
        }

        // 2d) 提取所有无交叉的纯闭合环（如独立的「口」「回」框，全部像素 degree == 2）
        for pid in activePixels {
            guard junctionOfPixel[pid] == nil,
                  (neighbors[pid]?.count ?? 0) == 2,
                  !visitedChainPixel.contains(pid) else { continue }

            // 先收集整个闭合环像素，选取左上角像素作为起笔点
            var component: [Int] = []
            var q = [pid]
            var qHead = 0
            visitedChainPixel.insert(pid)
            while qHead < q.count {
                let u = q[qHead]
                qHead += 1
                component.append(u)
                for nb in neighbors[u] ?? [] {
                    if junctionOfPixel[nb] == nil && !visitedChainPixel.contains(nb) {
                        visitedChainPixel.insert(nb)
                        q.append(nb)
                    }
                }
            }
            guard let startPixel = component.min(by: { a, b in
                let ay = a / n, ax = a % n
                let by = b / n, bx = b % n
                return (ay + ax) < (by + bx)
            }) else { continue }

            var ringPts: [CGPoint] = [pointOf(startPixel)]
            var prev = startPixel
            // 优先向右走（顺时针画口字）
            let startNbs = neighbors[startPixel] ?? []
            var cur = startNbs.max(by: { ($0 % n) < ($1 % n) }) ?? startNbs[0]
            var seenInRing = Set<Int>([startPixel])
            while cur != startPixel && ringPts.count <= component.count + 2 {
                ringPts.append(pointOf(cur))
                seenInRing.insert(cur)
                let nexts = (neighbors[cur] ?? []).filter { $0 != prev }
                if let next = nexts.first(where: { $0 == startPixel && ringPts.count >= 3 }) {
                    cur = next
                    break
                }
                guard let next = nexts.first(where: { !seenInRing.contains($0) }) else { break }
                prev = cur
                cur = next
            }
            if ringPts.count >= 3 {
                ringPts.append(ringPts[0])
                edges.append(RawEdge(points: ringPts, startJunction: nil, endJunction: nil, isClosedLoop: true))
            }
        }

        // 3) 仅剔除挂在交叉点上的 1~2px 短毛刺（孤立点/短撇均不带交叉节点，100% 保留！）
        let maxSpur = config.maxSpurPixels
        for i in edges.indices {
            let e = edges[i]
            let isOneSideJunction = (e.startJunction != nil) != (e.endJunction != nil)
            if isOneSideJunction && !e.isClosedLoop {
                let pixelSteps = e.points.count - 1
                let euclidLen = pathLengthSimple(e.points)
                if pixelSteps <= maxSpur && euclidLen <= CGFloat(maxSpur) + 0.8 {
                    edges[i].pruned = true
                }
            }
        }

        // 4) 在每个交叉节点处按出射切线共线性配对笔画（横过竖保持直线贯通，不折成怪异 L 形）
        var junctionIncidents: [Int: [EdgeEndRef]] = [:]
        for (idx, e) in edges.enumerated() where !e.pruned {
            if let sj = e.startJunction {
                junctionIncidents[sj, default: []].append(EdgeEndRef(edgeIndex: idx, isStart: true))
            }
            if let ej = e.endJunction {
                junctionIncidents[ej, default: []].append(EdgeEndRef(edgeIndex: idx, isStart: false))
            }
        }

        func outwardTangent(for ref: EdgeEndRef) -> CGVector {
            let pts = edges[ref.edgeIndex].points
            guard pts.count >= 2 else { return CGVector(dx: 1, dy: 0) }
            let origin = ref.isStart ? pts[0] : pts[pts.count - 1]
            let sampleOffset = min(pts.count - 1, 5)
            let samplePt = ref.isStart ? pts[sampleOffset] : pts[pts.count - 1 - sampleOffset]
            let dx = samplePt.x - origin.x
            let dy = samplePt.y - origin.y
            let len = hypot(dx, dy)
            guard len > 1e-4 else { return CGVector(dx: 1, dy: 0) }
            return CGVector(dx: dx / len, dy: dy / len)
        }

        var pairedEnd: [EdgeEndRef: EdgeEndRef] = [:]
        for (_, refs) in junctionIncidents {
            guard refs.count >= 2 else { continue }
            let tangents = refs.map { outwardTangent(for: $0) }
            struct CandidatePair {
                let a: Int
                let b: Int
                let score: CGFloat
            }
            var candidates: [CandidatePair] = []
            for i in 0..<refs.count {
                for j in (i + 1)..<refs.count {
                    // 不把同一个自环的两端自连，保持环清晰
                    if refs[i].edgeIndex == refs[j].edgeIndex { continue }
                    let alignment = -(tangents[i].dx * tangents[j].dx + tangents[i].dy * tangents[j].dy)
                    // 仅当两支在交叉处近似共线（夹角偏转 <= ~52°），或毛刺清理后仅剩 2 支且较平缓时接续
                    let threshold: CGFloat = (refs.count == 2) ? 0.45 : config.tangentContinueMinDot
                    if alignment >= threshold {
                        candidates.append(CandidatePair(a: i, b: j, score: alignment))
                    }
                }
            }
            candidates.sort { $0.score > $1.score }
            var used = Set<Int>()
            for c in candidates {
                if used.contains(c.a) || used.contains(c.b) { continue }
                used.insert(c.a)
                used.insert(c.b)
                pairedEnd[refs[c.a]] = refs[c.b]
                pairedEnd[refs[c.b]] = refs[c.a]
            }
        }

        // 5) 沿交叉配对关系拼接成顺滑连贯的最终单笔轨迹
        var consumedEdge = Array(repeating: false, count: edges.count)
        var finalStrokes: [[CGPoint]] = []

        func stitchChain(startingFrom edgeIdx: Int, forward: Bool) -> [CGPoint] {
            var combined: [CGPoint] = []
            var curIdx = edgeIdx
            var curForward = forward
            while !consumedEdge[curIdx] {
                consumedEdge[curIdx] = true
                let seg = curForward ? edges[curIdx].points : Array(edges[curIdx].points.reversed())
                if combined.isEmpty {
                    combined.append(contentsOf: seg)
                } else if let last = combined.last, let first = seg.first, hypot(last.x - first.x, last.y - first.y) < 1.5 {
                    combined.append(contentsOf: seg.dropFirst())
                } else {
                    combined.append(contentsOf: seg)
                }
                let exitEnd = EdgeEndRef(edgeIndex: curIdx, isStart: !curForward)
                guard let nextEntry = pairedEnd[exitEnd], !consumedEdge[nextEntry.edgeIndex] else {
                    break
                }
                curIdx = nextEntry.edgeIndex
                curForward = nextEntry.isStart
            }
            return combined
        }

        // 先从具有未配对自由端点的边出发拼接完整开放笔画
        for idx in edges.indices where !edges[idx].pruned && !consumedEdge[idx] {
            let startPaired = pairedEnd[EdgeEndRef(edgeIndex: idx, isStart: true)] != nil
            let endPaired = pairedEnd[EdgeEndRef(edgeIndex: idx, isStart: false)] != nil
            if !startPaired {
                finalStrokes.append(stitchChain(startingFrom: idx, forward: true))
            } else if !endPaired {
                finalStrokes.append(stitchChain(startingFrom: idx, forward: false))
            }
        }
        // 再处理剩余的纯闭合环或全配对环
        for idx in edges.indices where !edges[idx].pruned && !consumedEdge[idx] {
            finalStrokes.append(stitchChain(startingFrom: idx, forward: true))
        }

        return finalStrokes
    }

    /// 拐角保护型轻量平滑 + Ramer-Douglas-Peucker 压缩：横平竖直、撇捺流畅，同时「横折/口」的锐角绝不糊成圆角。
    private func cornerPreservingSmoothAndSimplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count >= 3 else { return points }
        let isClosed = hypot(points[0].x - points[points.count - 1].x, points[0].y - points[points.count - 1].y) < 1.0

        // 检测显著折角（如 90° 横折 / 竖折），锁定拐角点坐标不被平滑磨圆
        var pinned = Array(repeating: false, count: points.count)
        pinned[0] = true
        pinned[points.count - 1] = true

        let win = 3
        for i in 1..<(points.count - 1) {
            let prevIdx = max(0, i - win)
            let nextIdx = min(points.count - 1, i + win)
            let v1x = points[i].x - points[prevIdx].x
            let v1y = points[i].y - points[prevIdx].y
            let v2x = points[nextIdx].x - points[i].x
            let v2y = points[nextIdx].y - points[i].y
            let l1 = hypot(v1x, v1y)
            let l2 = hypot(v2x, v2y)
            if l1 > 1.2 && l2 > 1.2 {
                let cosAngle = (v1x * v2x + v1y * v2y) / (l1 * l2)
                if cosAngle < 0.72 { // 折角 > ~44°
                    pinned[i] = true
                }
            }
        }

        // 仅对非拐角内部点做 2 轮轻度 Laplacian 平滑，消除 1px 阶梯锯齿
        var smoothed = points
        for _ in 0..<2 {
            var next = smoothed
            for i in 1..<(smoothed.count - 1) where !pinned[i] {
                next[i] = CGPoint(
                    x: 0.25 * smoothed[i - 1].x + 0.50 * smoothed[i].x + 0.25 * smoothed[i + 1].x,
                    y: 0.25 * smoothed[i - 1].y + 0.50 * smoothed[i].y + 0.25 * smoothed[i + 1].y
                )
            }
            smoothed = next
        }

        // 分段 RDP（在每个锁定拐角处切段，确保折角像素精确保留）
        var simplified: [CGPoint] = []
        var segStart = 0
        for i in 1..<smoothed.count {
            if pinned[i] || i == smoothed.count - 1 {
                let sub = rdpSimplify(Array(smoothed[segStart...i]), epsilon: epsilon)
                if simplified.isEmpty {
                    simplified.append(contentsOf: sub)
                } else {
                    simplified.append(contentsOf: sub.dropFirst())
                }
                segStart = i
            }
        }
        if isClosed, let first = simplified.first, let last = simplified.last, hypot(first.x - last.x, first.y - last.y) > 0.5 {
            simplified.append(first)
        }
        return simplified
    }

    private func rdpSimplify(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let first = pts[0], last = pts[pts.count - 1]
        let dx = last.x - first.x
        let dy = last.y - first.y
        let lenSq = dx * dx + dy * dy

        var maxDist: CGFloat = 0
        var maxIdx = 0
        for i in 1..<(pts.count - 1) {
            let d: CGFloat
            if lenSq < 1e-6 {
                d = hypot(pts[i].x - first.x, pts[i].y - first.y)
            } else {
                let cross = abs((pts[i].x - first.x) * dy - (pts[i].y - first.y) * dx)
                d = cross / sqrt(lenSq)
            }
            if d > maxDist {
                maxDist = d
                maxIdx = i
            }
        }
        if maxDist > epsilon {
            let left = rdpSimplify(Array(pts[0...maxIdx]), epsilon: epsilon)
            let right = rdpSimplify(Array(pts[maxIdx..<pts.count]), epsilon: epsilon)
            return left + right.dropFirst()
        }
        return [first, last]
    }

    private func orientStrokeNaturally(_ pts: [CGPoint]) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        let a = pts[0], b = pts[pts.count - 1]
        if hypot(a.x - b.x, a.y - b.y) < 1.0 {
            return pts // 闭合环维持左上顺时针
        }
        let dx = b.x - a.x
        let dy = b.y - a.y
        if abs(dx) >= abs(dy) * 1.15 {
            return dx < 0 ? Array(pts.reversed()) : pts // 横画从左到右
        } else {
            return dy < 0 ? Array(pts.reversed()) : pts // 竖/撇/捺从上到下
        }
    }

    private func pathLengthSimple(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<pts.count {
            total += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        }
        return total
    }
}
#endif

// MARK: - 数学公式解析与标准上下排版引擎（零原始 ASCII / LaTeX 命令符号泄漏）

public enum MathInkDelimiter: Equatable, Sendable {
    case none
    case brace
    case paren
    case bracket
    case pipe
    case doublePipe
    case angle
}

public enum MathInkMatrixStyle: Equatable, Sendable {
    case cases
    case aligned
    case gathered
    case matrix
}

public enum MathInkAccentKind: Equatable, Sendable {
    case overline
    case underline
    case vec
    case overleftarrow
    case overleftrightarrow
    case hat
    case tilde
    case dot
    case ddot
}

public indirect enum MathInkNode: Equatable, Sendable {
    case glyph(Character)
    case fraction(numerator: [MathInkNode], denominator: [MathInkNode])
    case script(base: MathInkNode, superscript: [MathInkNode]?, subscriptNodes: [MathInkNode]?)
    case sqrt([MathInkNode])
    case nthRoot(index: [MathInkNode], radicand: [MathInkNode])
    case group([MathInkNode])
    case matrix(
        rows: [[[MathInkNode]]],
        leftDelimiter: MathInkDelimiter,
        rightDelimiter: MathInkDelimiter,
        style: MathInkMatrixStyle
    )
    case boxed([MathInkNode])
    case accent(kind: MathInkAccentKind, body: [MathInkNode])
}

public enum MathInkParser {
    private static let bsLatexRegex = try? NSRegularExpression(pattern: #"\x08([A-Za-z]+)"#)
    private static let ffLatexRegex = try? NSRegularExpression(pattern: #"\x0C([A-Za-z]+)"#)
    // 显式 LaTeX \r... 命令白名单，严防把普通裸 \r 换行后的英文单词（如 "Step 1\rSolve x = 1"）误改写成未知命令并吞掉
    private static let crLatexRegex = try? NSRegularExpression(
        pattern: #"\x0D(ightarrow|ight|ho|cases|angle|ceil|floor|brace|brack|vert|Vert|m|elax|ule|aisebox|ank)(?![A-Za-z])"#
    )
    // 无歧义 \t... LaTeX 命令白名单（移除非真实命令 quad，补齐 anh -> \tanh 与 oprule -> \toprule）
    private static let tabLatexRegex = try? NSRegularExpression(
        pattern: #"\x09(imes|heta|riangle|herefore|au|extstyle|extbf|extit|extrm|extsf|exttt|extcolor|extnormal|ext|frac|binom|anh|ilde|iny|hickspace|hinspace|oprule)(?![A-Za-z])"#
    )
    // 上下文受控 \t 短命令：\tan、\to、\top（严防误伤 "Col1\tan example" / "Point\to origin"）
    private static let tabTanLatexRegex = try? NSRegularExpression(
        pattern: #"\x09(an)(?=\s*(?:[\(\{\^_\\0-9]|[A-Za-z](?![A-Za-z])|$))"#
    )
    private static let tabToLatexRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z]{2})\x09(o)(?=\s*(?:[\\0-9\+\-∞]|[A-Za-z](?![A-Za-z])))"#
    )
    private static let tabTopLatexRegex = try? NSRegularExpression(
        pattern: #"(?<=[\^\{])\x09(op)(?![A-Za-z])"#
    )
    // 无歧义 \n... LaTeX 命令白名单（严防误伤 "Step 1\nmid point" / "Example\neg. x = 1"）
    private static let nlLatexRegex = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[A-Za-z0-9\)\]\}\s=,\+\-\(\{]))\n(eq|abla|otin|olimits|exists|ewline|onumber|otag)(?![A-Za-z])"#
    )
    // 上下文受控 \n 短命令：\ne、\nu、\neg、\nmid
    private static let nlNeLatexRegex = try? NSRegularExpression(
        pattern: #"(?<=[A-Za-z0-9\)\]\}\}]\s)\n(e)(?=\s+(?:[-+]?\d|[A-Za-z](?![A-Za-z])|\\|\())"#
    )
    private static let nlNuLatexRegex = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[=\+\-\(\{,\s]))\n(u)(?=\s*(?:[=\+\-\*\/\^_,\)\]]|$))"#
    )
    private static let nlNegLatexRegex = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[=\(\{\[,\s]))\n(eg)(?=\s+(?:[A-Za-z\(\\¬]))"#
    )
    private static let nlNmidLatexRegex = try? NSRegularExpression(
        pattern: #"(?<=\s)\n(mid)(?=\s+(?:[-+]?\d|[A-Za-z](?![A-Za-z])|\\|\())"#
    )
    private static let texDimBracketRegex = try? NSRegularExpression(
        pattern: #"^\s*[-+]?(?:\d+(?:\.\d*)?|\.\d+)\s*(?:pt|em|ex|mm|cm|in|px|pc|bp|dd|cc|sp|mu)?\s*$"#,
        options: [.caseInsensitive]
    )
    private static let codeFenceLineRegex = try? NSRegularExpression(
        pattern: #"(?m)^\s*```[A-Za-z0-9_-]*\s*$"#
    )
    private static let maskLatexCommandRegex = try? NSRegularExpression(pattern: #"\\([A-Za-z]+)"#)

    /// 修复模型在 JSON 字符串中遗漏双写反斜杠导致的控制字符污染（如 `\begin` -> `\u{0008}egin`、`\frac` -> `\u{000C}rac`），
    /// 并剥离 Markdown 代码围栏与纯数学定界符（`$$`、`$`、`\[`、`\]`、`\\(`、`\\)`）。
    public static func repairControlEscapedLatex(_ input: String) -> String {
        var s = input.replacingOccurrences(of: "\r\n", with: "\n")
        if let rx = bsLatexRegex {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\b$1"#)
        }
        s = s.replacingOccurrences(of: "\u{0008}", with: "")
        if let rx = ffLatexRegex {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\f$1"#)
        }
        s = s.replacingOccurrences(of: "\u{000C}", with: "")
        if let rx = crLatexRegex {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\r$1"#)
        }
        s = s.replacingOccurrences(of: "\r", with: "\n")
        for rx in [tabLatexRegex, tabTanLatexRegex, tabToLatexRegex, tabTopLatexRegex] {
            if let rx {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\t$1"#)
            }
        }
        s = s.replacingOccurrences(of: "\t", with: " ")
        for rx in [nlLatexRegex, nlNeLatexRegex, nlNuLatexRegex, nlNegLatexRegex, nlNmidLatexRegex] {
            if let rx {
                s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\n$1"#)
            }
        }
        if s.contains("```"), let rx = codeFenceLineRegex {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            s = s.replacingOccurrences(of: "```", with: "")
        }
        return s
    }

    /// 将可能包含多行 LaTeX 环境（如 `\begin{cases}\n...\n\end{cases}`、`\left\{\n\begin{aligned}...\end{aligned}\n\right.`）
    /// 与展示公式定界符（`$$`、`\[...\]`）的文本拆分为逻辑排版行，确保多行环境绝不被 `\n` 撕碎，同时支持顶层 `\\` 自动换行。
    public static func splitLogicalLines(_ raw: String) -> [String] {
        let repaired = repairControlEscapedLatex(raw)
        var logicalLines: [String] = []
        var current = ""
        var envDepth = 0
        var idx = repaired.startIndex

        func flushLine(allowEmpty: Bool) {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if trimmed == "$$" || trimmed == "$" || trimmed == "\\[" || trimmed == "\\]" || trimmed == "\\(" || trimmed == "\\)" {
                current = ""
                return
            }
            if allowEmpty || !trimmed.isEmpty {
                logicalLines.append(current)
            }
            current = ""
        }

        while idx < repaired.endIndex {
            // 识别 \left<delim> 后跨行紧跟 \begin{...}，保持在同一逻辑行中
            if envDepth == 0, let leftMatch = matchLeftOrRightDelimiter(in: repaired, at: idx, isLeft: true) {
                var probe = leftMatch.nextIndex
                skipWhitespaceAndNewlines(in: repaired, index: &probe)
                if matchBeginOrEnd(in: repaired, at: probe)?.isBegin == true {
                    current.append(contentsOf: repaired[idx..<probe])
                    idx = probe
                    continue
                }
            }

            if let envToken = matchBeginOrEnd(in: repaired, at: idx) {
                current.append(contentsOf: repaired[idx..<envToken.nextIndex])
                if envToken.isBegin {
                    envDepth += 1
                    idx = envToken.nextIndex
                } else {
                    envDepth = max(0, envDepth - 1)
                    idx = envToken.nextIndex
                    // 若 \end{...} 后跨空格/换行紧跟 \right<delim>，将其并入同一逻辑行
                    if envDepth == 0 {
                        var probe = idx
                        skipWhitespaceAndNewlines(in: repaired, index: &probe)
                        if let rightMatch = matchLeftOrRightDelimiter(in: repaired, at: probe, isLeft: false) {
                            current.append(contentsOf: repaired[idx..<rightMatch.nextIndex])
                            idx = rightMatch.nextIndex
                        }
                    }
                }
                continue
            }

            let ch = repaired[idx]
            if envDepth == 0 {
                // 顶层 `\\`（带可选 `*` 与 `[4pt]` 间距）自动折为新逻辑行
                if ch == "\\", let afterRowBreak = matchLatexRowBreak(in: repaired, at: idx) {
                    flushLine(allowEmpty: false)
                    idx = afterRowBreak
                    while idx < repaired.endIndex, repaired[idx] == " " {
                        idx = repaired.index(after: idx)
                    }
                    if idx < repaired.endIndex, repaired[idx] == "\n" {
                        idx = repaired.index(after: idx)
                    }
                    continue
                }
                if ch == "\n" {
                    flushLine(allowEmpty: true)
                    idx = repaired.index(after: idx)
                    continue
                }
            }

            current.append(ch)
            idx = repaired.index(after: idx)
        }

        if !current.isEmpty || logicalLines.isEmpty {
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if trimmed != "$$" && trimmed != "$" && trimmed != "\\[" && trimmed != "\\]" && trimmed != "\\(" && trimmed != "\\)" {
                logicalLines.append(current)
            }
        }
        return logicalLines
    }

    /// 将标准 LaTeX 或口述数学式解析为结构化排版树：
    /// - `\begin{cases}...\end{cases}`、`\begin{dcases}`、`\left\{\begin{aligned}...\end{aligned}\right.`、`\left\{\begin{array}{...}...\end{array}\right.` -> 带标准大括号的多行方程组 `.matrix`
    /// - `\begin{aligned}`/`align`/`gather`/`equation`/`split`/`pmatrix`/`bmatrix`/`vmatrix`/`Vmatrix`/`Bmatrix`/`matrix`/`array` -> 多行对齐/矩阵 `.matrix`
    /// - `\frac`/`\dfrac`/`\tfrac`/`\cfrac` 与 `1/2` / `3/4` -> 上下分式 `.fraction`
    /// - `x^2` / `x^{n+1}` / `a_1` / `a_{ij}` -> 标准上下标 `.script`
    /// - `\sqrt{x+1}` / `\sqrt[3]{x}` -> 扩展横杠根号 `.sqrt` / `.nthRoot`
    /// - `\boxed{...}` -> 带方框公式 `.boxed`；`\overline`/`\vec`/`\hat`/`\tilde`/`\underline` -> 数学修饰 `.accent`
    /// - 全部未知 LaTeX 命令与半残缺环境标签均安全清理，确保零 `begincases`/`endcases`/`left`/`right`/`text`/`quad` 等残字泄漏。
    public static func parse(_ raw: String) -> [MathInkNode] {
        let repaired = repairControlEscapedLatex(raw)
        let stripped = stripOuterMathDelimiters(repaired)
        if containsEnvironmentOrTopLevelRowBreak(stripped) {
            return parseWithEnvironments(stripped)
        }
        return parseInlineSegment(stripped)
    }

    private static func stripOuterMathDelimiters(_ input: String) -> String {
        // 单遍扫描：
        // 1) 优先把 `\\` 与 `\$` 作为整体保留，严防 `\\[6pt]`、`\\(x+1)`、`\$100`、`\$x` 被误破坏；
        // 2) 剥离 `$$`、`\[`、`\]`、`\(`、`\)`；
        // 3) 对未转义单个 `$`，仅当它与同行后续 `$` 构成合法成对行内数学定界符 `$...$`（非货币如 `$100`、`从 $100 到 $200`）时剥离，否则保留 `$`。
        var out = ""
        out.reserveCapacity(input.count)
        var idx = input.startIndex
        var activeInlineMathClosing: String.Index?

        func findClosingInlineMathDollar(after openDollar: String.Index) -> String.Index? {
            let contentStart = input.index(after: openDollar)
            guard contentStart < input.endIndex else { return nil }
            // 行内数学公式开头若是空格且紧接货币或空内容，仍按 Pandoc 规则检查闭合条件
            var scan = contentStart
            while scan < input.endIndex {
                let c = input[scan]
                if c == "\n" { return nil }
                if c == "\\" {
                    let next = input.index(after: scan)
                    scan = next < input.endIndex ? input.index(after: next) : next
                    continue
                }
                if c == "$" {
                    let nextAfterClose = input.index(after: scan)
                    // 遇到 `$$` 不算行内单 `$` 闭合
                    if nextAfterClose < input.endIndex, input[nextAfterClose] == "$" {
                        return nil
                    }
                    // 闭合 `$` 前不得是空白，闭合 `$` 后不得紧接数字（保护「从 $100 到 $200」「$50 + $30」）
                    let inner = input[contentStart..<scan]
                    guard !inner.isEmpty,
                          inner.last?.isWhitespace == false,
                          !(nextAfterClose < input.endIndex && input[nextAfterClose].isNumber) else {
                        return nil
                    }
                    return scan
                }
                scan = input.index(after: scan)
            }
            return nil
        }

        while idx < input.endIndex {
            let ch = input[idx]
            if let closeIdx = activeInlineMathClosing, idx == closeIdx {
                activeInlineMathClosing = nil
                idx = input.index(after: idx)
                continue
            }
            if ch == "\\" {
                let next = input.index(after: idx)
                if next < input.endIndex {
                    let nch = input[next]
                    if nch == "\\" || nch == "$" {
                        out.append("\\")
                        out.append(nch)
                        idx = input.index(after: next)
                        continue
                    }
                    if nch == "[" || nch == "]" || nch == "(" || nch == ")" {
                        idx = input.index(after: next)
                        continue
                    }
                }
            }
            if ch == "$" {
                let next = input.index(after: idx)
                if next < input.endIndex, input[next] == "$" {
                    // 展示公式定界符 `$$`
                    idx = input.index(after: next)
                    continue
                }
                if activeInlineMathClosing == nil, let closeIdx = findClosingInlineMathDollar(after: idx) {
                    activeInlineMathClosing = closeIdx
                    idx = next
                    continue
                }
                // 独立或货币符号 `$`（如 `$100`、`从 $100 到 $200`）原样保留
                out.append("$")
                idx = next
                continue
            }
            out.append(ch)
            idx = input.index(after: idx)
        }
        return out
    }

    private static func containsEnvironmentOrTopLevelRowBreak(_ text: String) -> Bool {
        if text.contains("\\begin") || text.contains("\\end") || text.contains("\\\\") || text.contains("\\cr") || text.contains("\\newline") {
            return true
        }
        return false
    }

    // MARK: - 环境级递归解析（\begin{...}...\end{...}、\left...\right 配对、多行方程组与矩阵）

    private static func parseWithEnvironments(_ text: String) -> [MathInkNode] {
        var result: [MathInkNode] = []
        var plainBuffer = ""
        var idx = text.startIndex

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            result.append(contentsOf: parseInlineSegment(plainBuffer))
            plainBuffer = ""
        }

        // 若整体不含 \begin / \end，仅含顶层 `\\`（例如直接调用 MathInkParser.parse("a = 1 \\\\ b = 2")），按多行堆叠为无括号公式组
        if !text.contains("\\begin") && !text.contains("\\end") {
            let rows = splitEnvironmentRowsAndCols(text, allowSingleSlashFallback: false)
            if rows.count >= 2 {
                let parsedRows = rows.map { row in row.map { parse($0) } }
                return [.matrix(rows: parsedRows, leftDelimiter: .none, rightDelimiter: .none, style: .gathered)]
            }
        }

        while idx < text.endIndex {
            // 1) \left<delim> 紧跟 \begin{...}...\end{...}（带可选 \right<delim>）
            if let leftMatch = matchLeftOrRightDelimiter(in: text, at: idx, isLeft: true) {
                var probe = leftMatch.nextIndex
                skipWhitespaceAndNewlines(in: text, index: &probe)
                if let beginMatch = matchBeginOrEnd(in: text, at: probe), beginMatch.isBegin {
                    flushPlain()
                    idx = beginMatch.nextIndex
                    let envNode = parseMatchedEnvironment(
                        envName: beginMatch.envName,
                        outerLeft: leftMatch.delimiter,
                        in: text,
                        index: &idx
                    )
                    if let envNode { result.append(envNode) }
                    continue
                }
            }

            // 2) 直接出现的 \begin{...} 或孤立 \end{...}
            if let envToken = matchBeginOrEnd(in: text, at: idx) {
                flushPlain()
                idx = envToken.nextIndex
                if envToken.isBegin {
                    if let envNode = parseMatchedEnvironment(
                        envName: envToken.envName,
                        outerLeft: nil,
                        in: text,
                        index: &idx
                    ) {
                        result.append(envNode)
                    }
                }
                // 孤立 \end{...} 直接静默丢弃，绝不泄漏 endcases / endaligned
                continue
            }

            plainBuffer.append(text[idx])
            idx = text.index(after: idx)
        }
        flushPlain()
        return result
    }

    private static func parseMatchedEnvironment(
        envName: String,
        outerLeft: MathInkDelimiter?,
        in text: String,
        index: inout String.Index
    ) -> MathInkNode? {
        let arrayColSpec = consumeEnvHeaderArgs(envName: envName, in: text, index: &index)
        let body = extractEnvironmentBody(in: text, index: &index)

        var outerRight: MathInkDelimiter?
        if outerLeft != nil {
            var probe = index
            skipWhitespaceAndNewlines(in: text, index: &probe)
            if let rightMatch = matchLeftOrRightDelimiter(in: text, at: probe, isLeft: false) {
                outerRight = rightMatch.delimiter
                index = rightMatch.nextIndex
            }
        }

        let (envLeft, envRight, style) = resolveEnvironmentPresentation(
            envName: envName,
            outerLeft: outerLeft,
            outerRight: outerRight,
            arrayColSpec: arrayColSpec
        )
        let allowSingleSlashRowFallback = (style == .cases || style == .aligned || style == .gathered)
        let rawRows = splitEnvironmentRowsAndCols(body, allowSingleSlashFallback: allowSingleSlashRowFallback)
        guard !rawRows.isEmpty else { return nil }

        let parsedRows: [[[MathInkNode]]] = rawRows.compactMap { cols in
            let parsedCols = cols.map { cellText -> [MathInkNode] in
                parse(cellText)
            }
            if parsedCols.allSatisfy({ $0.isEmpty }) {
                return nil
            }
            return parsedCols
        }
        guard !parsedRows.isEmpty else { return nil }

        // 单行单列且无外框定界符的 equation / displaymath 直接作为组节点返回，保持自然行内基线
        if parsedRows.count == 1, parsedRows[0].count == 1, envLeft == .none, envRight == .none, style == .gathered {
            return .group(parsedRows[0][0])
        }

        return .matrix(
            rows: parsedRows,
            leftDelimiter: envLeft,
            rightDelimiter: envRight,
            style: style
        )
    }

    private static func resolveEnvironmentPresentation(
        envName: String,
        outerLeft: MathInkDelimiter?,
        outerRight: MathInkDelimiter?,
        arrayColSpec: String?
    ) -> (MathInkDelimiter, MathInkDelimiter, MathInkMatrixStyle) {
        let strippedStar = envName.hasSuffix("*") ? String(envName.dropLast()) : envName
        let baseLeft: MathInkDelimiter
        let baseRight: MathInkDelimiter
        let style: MathInkMatrixStyle

        switch strippedStar {
        case "Bmatrix", "Bsmallmatrix":
            (baseLeft, baseRight, style) = (.brace, .brace, .matrix)
        case "Vmatrix", "Vsmallmatrix":
            (baseLeft, baseRight, style) = (.doublePipe, .doublePipe, .matrix)
        default:
            switch strippedStar.lowercased() {
            case "cases", "dcases":
                (baseLeft, baseRight, style) = (.brace, .none, .cases)
            case "rcases", "drcases":
                (baseLeft, baseRight, style) = (.none, .brace, .cases)
            case "aligned", "align", "alignat", "alignedat", "flalign", "split", "eqnarray":
                (baseLeft, baseRight, style) = (.none, .none, .aligned)
            case "gather", "gathered", "equation", "multline", "subequations", "displaymath", "math":
                (baseLeft, baseRight, style) = (.none, .none, .gathered)
            case "pmatrix", "psmallmatrix":
                (baseLeft, baseRight, style) = (.paren, .paren, .matrix)
            case "bmatrix", "bsmallmatrix":
                (baseLeft, baseRight, style) = (.bracket, .bracket, .matrix)
            case "vmatrix", "vsmallmatrix":
                (baseLeft, baseRight, style) = (.pipe, .pipe, .matrix)
            case "matrix", "smallmatrix":
                (baseLeft, baseRight, style) = (.none, .none, .matrix)
            case "array", "tabular":
                let alignLetters = (arrayColSpec ?? "").lowercased().filter { $0 == "l" || $0 == "c" || $0 == "r" }
                let isLeftAlignedSystem = !alignLetters.isEmpty && alignLetters.allSatisfy({ $0 == "l" })
                    && (outerLeft == .brace || alignLetters.count == 1)
                (baseLeft, baseRight, style) = (.none, .none, isLeftAlignedSystem ? .cases : .matrix)
            default:
                (baseLeft, baseRight, style) = (.none, .none, .gathered)
            }
        }

        let finalLeft: MathInkDelimiter = {
            if let outerLeft, outerLeft != .none { return outerLeft }
            return baseLeft
        }()
        let finalRight: MathInkDelimiter = {
            if let outerRight, outerRight != .none { return outerRight }
            return baseRight
        }()
        return (finalLeft, finalRight, style)
    }

    private static func skipWhitespaceAndNewlines(in text: String, index: inout String.Index) {
        while index < text.endIndex, text[index].isWhitespace || text[index].isNewline {
            index = text.index(after: index)
        }
    }

    private static func matchLeftOrRightDelimiter(
        in text: String,
        at start: String.Index,
        isLeft: Bool
    ) -> (delimiter: MathInkDelimiter, nextIndex: String.Index)? {
        let keyword = isLeft ? "\\left" : "\\right"
        guard text[start...].hasPrefix(keyword) else { return nil }
        var idx = text.index(start, offsetBy: keyword.count)
        // 严防匹配 \leftarrow / \rightarrow 等前缀命令
        if idx < text.endIndex, text[idx].isLetter { return nil }
        while idx < text.endIndex, text[idx] == " " || text[idx] == "\t" {
            idx = text.index(after: idx)
        }
        guard idx < text.endIndex else { return nil }
        let ch = text[idx]
        if ch == "." {
            return (.none, text.index(after: idx))
        }
        if ch == "(" || ch == ")" {
            return (.paren, text.index(after: idx))
        }
        if ch == "[" || ch == "]" {
            return (.bracket, text.index(after: idx))
        }
        if ch == "|" {
            return (.pipe, text.index(after: idx))
        }
        if ch == "{" || ch == "}" {
            return (.brace, text.index(after: idx))
        }
        if ch == "\\" {
            let afterSlash = text.index(after: idx)
            guard afterSlash < text.endIndex else { return nil }
            let nextCh = text[afterSlash]
            if nextCh == "{" || nextCh == "}" {
                return (.brace, text.index(after: afterSlash))
            }
            if nextCh == "|" {
                return (.doublePipe, text.index(after: afterSlash))
            }
            if nextCh.isLetter {
                var wIdx = afterSlash
                let cmd = readWord(in: text, index: &wIdx)
                switch cmd {
                case "lbrace", "rbrace": return (.brace, wIdx)
                case "lbrack", "rbrack": return (.bracket, wIdx)
                case "vert", "lvert", "rvert": return (.pipe, wIdx)
                case "Vert", "lVert", "rVert": return (.doublePipe, wIdx)
                case "langle", "rangle": return (.angle, wIdx)
                default: return nil
                }
            }
        }
        return nil
    }

    private static func matchBeginOrEnd(
        in text: String,
        at start: String.Index
    ) -> (isBegin: Bool, envName: String, nextIndex: String.Index)? {
        let isBegin: Bool
        let keyword: String
        if text[start...].hasPrefix("\\begin") {
            isBegin = true
            keyword = "\\begin"
        } else if text[start...].hasPrefix("\\end") {
            isBegin = false
            keyword = "\\end"
        } else {
            return nil
        }
        var idx = text.index(start, offsetBy: keyword.count)
        if idx < text.endIndex, text[idx].isLetter { return nil }
        while idx < text.endIndex, text[idx] == " " || text[idx] == "\t" {
            idx = text.index(after: idx)
        }
        guard idx < text.endIndex, text[idx] == "{" else { return nil }
        idx = text.index(after: idx)
        let nameStart = idx
        while idx < text.endIndex, text[idx] != "}", text[idx] != "\n" {
            // 防止半残缺 `\begin{cases 16a` 吞掉整行
            if text[idx].isWhitespace { break }
            idx = text.index(after: idx)
        }
        let envName = String(text[nameStart..<idx]).trimmingCharacters(in: .whitespaces)
        if idx < text.endIndex, text[idx] == "}" {
            idx = text.index(after: idx)
        }
        return (isBegin, envName, idx)
    }

    private static func consumeEnvHeaderArgs(
        envName: String,
        in text: String,
        index: inout String.Index
    ) -> String? {
        let strippedStar = envName.hasSuffix("*") ? String(envName.dropLast()) : envName
        let lower = strippedStar.lowercased()
        // 可选定位参数 [t] / [b] / [c]
        var probe = index
        while probe < text.endIndex, text[probe] == " " || text[probe] == "\t" {
            probe = text.index(after: probe)
        }
        if probe < text.endIndex, text[probe] == "[" {
            let afterOpen = text.index(after: probe)
            if let closeIdx = text[afterOpen...].firstIndex(of: "]") {
                let opt = String(text[afterOpen..<closeIdx]).trimmingCharacters(in: .whitespaces)
                if opt == "t" || opt == "b" || opt == "c" {
                    index = text.index(after: closeIdx)
                }
            }
        }
        // array / tabular / alignat / alignedat 的必选花括号配置参数（如 {ll}、{|c|c|}、{2}）
        if lower == "array" || lower == "tabular" || lower == "alignat" || lower == "alignedat" {
            var p = index
            while p < text.endIndex, text[p] == " " || text[p] == "\t" {
                p = text.index(after: p)
            }
            if p < text.endIndex, text[p] == "{" {
                let contentStart = text.index(after: p)
                var depth = 1
                var scan = contentStart
                while scan < text.endIndex, depth > 0 {
                    if text[scan] == "{" { depth += 1 }
                    else if text[scan] == "}" { depth -= 1 }
                    if depth > 0 { scan = text.index(after: scan) }
                }
                let spec = String(text[contentStart..<scan])
                index = scan < text.endIndex ? text.index(after: scan) : scan
                return spec
            }
        }
        return nil
    }

    private static func extractEnvironmentBody(
        in text: String,
        index: inout String.Index
    ) -> String {
        let bodyStart = index
        var depth = 0
        var scan = index
        while scan < text.endIndex {
            if let token = matchBeginOrEnd(in: text, at: scan) {
                if token.isBegin {
                    depth += 1
                    scan = token.nextIndex
                    continue
                } else {
                    if depth == 0 {
                        let body = String(text[bodyStart..<scan])
                        index = token.nextIndex
                        return body
                    }
                    depth -= 1
                    scan = token.nextIndex
                    continue
                }
            }
            scan = text.index(after: scan)
        }
        // 半残缺未闭合环境：优雅截取到文末，绝不泄漏 begin/end
        index = text.endIndex
        return String(text[bodyStart..<text.endIndex])
    }

    private static func matchLatexRowBreak(in text: String, at start: String.Index) -> String.Index? {
        guard start < text.endIndex, text[start] == "\\" else { return nil }
        let second = text.index(after: start)
        guard second < text.endIndex else { return nil }
        var after: String.Index
        if text[second] == "\\" {
            after = text.index(after: second)
            if after < text.endIndex, text[after] == "*" {
                after = text.index(after: after)
            }
        } else if text[second].isLetter {
            var w = second
            let word = readWord(in: text, index: &w)
            guard word == "cr" || word == "newline" else { return nil }
            after = w
        } else {
            return nil
        }
        // 消费可选行距方括号（仅当括号内确实是 TeX 长度，如 [4pt]、[0.5em]，绝不误吞区间 [a, b]）
        var probe = after
        while probe < text.endIndex, text[probe] == " " || text[probe] == "\t" {
            probe = text.index(after: probe)
        }
        if probe < text.endIndex, text[probe] == "[" {
            let contentStart = text.index(after: probe)
            if let closeIdx = text[contentStart...].firstIndex(of: "]") {
                let inside = String(text[contentStart..<closeIdx])
                if let rx = texDimBracketRegex,
                   rx.firstMatch(in: inside, range: NSRange(inside.startIndex..., in: inside)) != nil {
                    after = text.index(after: closeIdx)
                }
            }
        }
        return after
    }

    private static func splitEnvironmentRowsAndCols(
        _ body: String,
        allowSingleSlashFallback: Bool
    ) -> [[String]] {
        // 1) 按嵌套深度 0 的 `\\` / `\cr` / `\newline` 分行
        var rawRows = splitAtDepthZero(body) { text, idx in
            matchLatexRowBreak(in: text, at: idx)
        }

        // 2) 若某行内部仍包含深度 0 的 `\n` 且分隔出多段非空子式，也继续按 `\n` 拆分（兼容模型用换行代替 `\\`）
        var expandedRows: [String] = []
        for row in rawRows {
            let byNewline = splitAtDepthZero(row) { text, idx in
                text[idx] == "\n" ? text.index(after: idx) : nil
            }
            let nonEmpty = byNewline.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if nonEmpty.count >= 2 {
                expandedRows.append(contentsOf: nonEmpty)
            } else if let only = nonEmpty.first {
                expandedRows.append(only)
            }
        }
        rawRows = expandedRows

        // 3) 兼容模型在 JSON 中将 `\\\\` 少打成 `\\`（解码后变为单反斜杠 + 空格 `\ `）：仅在当前只有 1 行时启用
        if allowSingleSlashFallback, rawRows.count == 1 {
            let single = rawRows[0]
            let bySingleSlashSpace = splitAtDepthZero(single) { text, idx in
                guard text[idx] == "\\" else { return nil }
                let next = text.index(after: idx)
                guard next < text.endIndex, text[next] == " " || text[next] == "\t" else { return nil }
                return text.index(after: next)
            }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if bySingleSlashSpace.count >= 2 {
                rawRows = bySingleSlashSpace
            }
        }

        // 4) 过滤纯表格线行（\hline / \cline{...}）与空行，再按深度 0 的非转义 `&` 分列
        var table: [[String]] = []
        for rawRow in rawRows {
            let cleanedRow = stripRowControlMacros(rawRow)
            if cleanedRow.isEmpty { continue }
            let cols = splitAtDepthZero(cleanedRow) { text, idx in
                guard text[idx] == "&" else { return nil }
                if idx > text.startIndex, text[text.index(before: idx)] == "\\" {
                    return nil
                }
                return text.index(after: idx)
            }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if cols.allSatisfy({ $0.isEmpty }) { continue }
            table.append(cols)
        }
        return table
    }

    private static func stripRowControlMacros(_ row: String) -> String {
        var s = row.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rx = try? NSRegularExpression(pattern: #"\\(?:hline|toprule|midrule|bottomrule|nonumber|notag)(?![A-Za-z])"#) {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        if let rx = try? NSRegularExpression(pattern: #"\\(?:cline|label)\{[^{}]*\}"#) {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitAtDepthZero(
        _ text: String,
        separatorMatch: (String, String.Index) -> String.Index?
    ) -> [String] {
        var parts: [String] = []
        var partStart = text.startIndex
        var idx = text.startIndex
        var braceDepth = 0
        var envDepth = 0

        while idx < text.endIndex {
            if let envToken = matchBeginOrEnd(in: text, at: idx) {
                envDepth = envToken.isBegin ? (envDepth + 1) : max(0, envDepth - 1)
                idx = envToken.nextIndex
                continue
            }
            if braceDepth == 0, envDepth == 0, let afterSep = separatorMatch(text, idx) {
                parts.append(String(text[partStart..<idx]))
                idx = afterSep
                partStart = idx
                continue
            }
            let ch = text[idx]
            if ch == "\\" {
                let next = text.index(after: idx)
                if next < text.endIndex, (text[next] == "{" || text[next] == "}" || text[next] == "\\") {
                    idx = text.index(after: next)
                    continue
                }
            } else if ch == "{" {
                braceDepth += 1
            } else if ch == "}" {
                braceDepth = max(0, braceDepth - 1)
            }
            idx = text.index(after: idx)
        }
        parts.append(String(text[partStart..<text.endIndex]))
        return parts
    }

    // MARK: - 行内公式规范化与递归下降解析

    private static func parseInlineSegment(_ raw: String) -> [MathInkNode] {
        var source = raw
        // 和答疑板书共用分式识别规则。先解析完整的带空格、小数或上下标的分子分母，
        // 再交给原生笔迹排版，避免把 x² / 2.25 写成 (x² / 2).25。
        // 传入前先用私有区占位符保护非分式 LaTeX 命令（如 \cdots / \leqslant / \geqslant / \simeq / \sqrt），
        // 彻底杜绝 formatPlainMath 前缀替换造成 ·s / ≤slant / ≥slant / ∽eq 残字泄漏。
        if source.contains(where: { "/／⁄∕".contains($0) }) {
            var savedCommands: [String] = []
            var masked = source
            if source.contains("\\"), let rx = maskLatexCommandRegex {
                let ns = source as NSString
                let matches = rx.matches(in: source, range: NSRange(location: 0, length: ns.length))
                if !matches.isEmpty {
                    var rebuilt = ""
                    rebuilt.reserveCapacity(source.count)
                    var cursor = 0
                    for m in matches {
                        let full = m.range(at: 0)
                        let name = ns.substring(with: m.range(at: 1))
                        if full.location > cursor {
                            rebuilt.append(ns.substring(with: NSRange(location: cursor, length: full.location - cursor)))
                        }
                        if name == "frac" || name == "dfrac" || name == "tfrac" {
                            rebuilt.append(ns.substring(with: full))
                        } else {
                            let tokenIdx = savedCommands.count
                            savedCommands.append(ns.substring(with: full))
                            rebuilt.append("\u{E000}\(tokenIdx)\u{E001}")
                        }
                        cursor = full.location + full.length
                    }
                    if cursor < ns.length {
                        rebuilt.append(ns.substring(from: cursor))
                    }
                    masked = rebuilt
                }
            }
            let pieces = LessonMathTextFormatter.tokenizeLine(masked)
            if pieces.contains(where: {
                if case .fraction = $0 { return true }
                return false
            }) {
                var joined = pieces.map { part in
                    switch part {
                    case .text(let p): return p.text
                    case .fraction(let n, let d): return "\\frac{\(n.text)}{\(d.text)}"
                    }
                }.joined()
                for (i, original) in savedCommands.enumerated() {
                    joined = joined.replacingOccurrences(of: "\u{E000}\(i)\u{E001}", with: original)
                }
                source = joined
            }
        }
        let preNormalized = normalizeInlineOperators(source)
        var idx = preNormalized.startIndex
        return parseSequence(in: preNormalized, index: &idx, stopAt: nil)
    }

    private static let latexCommandSymbolMap: [String: String] = [
        // 希腊字母（小写）
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
        "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "θ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
        "pi": "π", "varpi": "π", "rho": "ρ", "varrho": "ρ",
        "sigma": "σ", "varsigma": "σ", "tau": "τ", "upsilon": "υ",
        "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        // 希腊字母（大写）
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        // 比较、推理与箭头
        "le": "≤", "leq": "≤", "leqslant": "≤",
        "ge": "≥", "geq": "≥", "geqslant": "≥",
        "ne": "≠", "neq": "≠",
        "ll": "≪", "gg": "≫",
        "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅",
        "propto": "∝", "doteq": "≐", "asymp": "≍",
        "prec": "≺", "succ": "≻", "preceq": "⪯", "succeq": "⪰",
        "mid": "|", "nmid": "∤", "colon": ":",
        "Rightarrow": "⇒", "implies": "⇒", "Longrightarrow": "⇒",
        "Leftarrow": "⇐", "impliedby": "⇐", "Longleftarrow": "⇐",
        "Leftrightarrow": "⇔", "iff": "⇔", "Longleftrightarrow": "⇔",
        "rightarrow": "→", "longrightarrow": "→", "to": "→",
        "leftarrow": "←", "longleftarrow": "←", "gets": "←",
        "leftrightarrow": "↔", "longleftrightarrow": "↔",
        "mapsto": "↦", "longmapsto": "↦",
        "uparrow": "↑", "downarrow": "↓", "updownarrow": "↕",
        "nearrow": "↗", "searrow": "↘",
        // 算符、逻辑、集合、微积分、省略号与几何
        "times": "×", "cdot": "·", "cdotp": "·", "bullet": "·", "ast": "·", "star": "·",
        "div": "÷", "pm": "±", "mp": "∓",
        "oplus": "⊕", "otimes": "⊗",
        "infty": "∞", "angle": "∠", "measuredangle": "∠", "sphericalangle": "∠",
        "perp": "⊥", "bot": "⊥", "top": "⊤", "parallel": "∥",
        "triangle": "△", "bigtriangleup": "△",
        "square": "□", "Box": "□", "qed": "□",
        "circ": "°", "degree": "°", "prime": "′",
        "therefore": "∴", "because": "∵",
        "in": "∈", "notin": "∉", "ni": "∋", "owns": "∋",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
        "subsetneq": "⊊", "supsetneq": "⊋",
        "cup": "∪", "bigcup": "∪", "cap": "∩", "bigcap": "∩",
        "setminus": "\\", "smallsetminus": "\\",
        "emptyset": "∅", "varnothing": "∅",
        "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨", "lnot": "¬", "neg": "¬",
        "partial": "∂", "nabla": "∇", "forall": "∀", "exists": "∃", "nexists": "∄",
        "ell": "ℓ", "hbar": "ℏ", "aleph": "ℵ",
        "sum": "∑", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮",
        "prod": "∏", "coprod": "∐",
        "cdots": "…", "ldots": "…", "dots": "…", "dotsb": "…", "dotsc": "…", "dotsm": "…", "dotsi": "…",
        "vdots": "⋮", "ddots": "⋱",
        "vert": "|", "lvert": "|", "rvert": "|",
        "Vert": "∥", "lVert": "∥", "rVert": "∥",
        "langle": "⟨", "rangle": "⟩",
        "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "lbrace": "{", "rbrace": "}", "lbrack": "[", "rbrack": "]",
        "backslash": "\\",
        // 间距命令
        "quad": " ", "qquad": "  ", "enspace": " ",
        "thinspace": " ", "medspace": " ", "thickspace": " ", "space": " ",
        "negthinspace": "", "negmedspace": "", "negthickspace": ""
    ]

    private static let mathFunctionNames: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc",
        "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp",
        "lim", "limsup", "liminf",
        "max", "min", "sup", "inf",
        "arg", "deg", "det", "dim", "gcd", "lcm",
        "hom", "ker", "Pr", "sgn", "mod", "bmod",
        "Re", "Im", "rank", "tr", "diag", "span"
    ]

    private static let unwrapSingleArgCommands: Set<String> = [
        "text", "textrm", "textbf", "textit", "textsf", "texttt", "textnormal",
        "hbox", "mbox",
        "mathrm", "mathbf", "mathit", "mathcal", "mathbb", "mathfrak", "mathscr",
        "mathsf", "mathtt", "mathnormal", "mathring", "boldsymbol", "bm", "pmb",
        "operatorname", "underbrace", "overbrace",
        "mathord", "mathbin", "mathrel", "mathopen", "mathclose", "mathpunct", "mathinner", "mathop",
        "intertext", "shortintertext", "substack"
    ]

    private static let delimiterSizingCommands: Set<String> = [
        "left", "right", "middle",
        "big", "Big", "bigg", "Bigg",
        "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr",
        "bigm", "Bigm", "biggm", "Biggm"
    ]

    private static let silentNoArgCommands: Set<String> = [
        "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle",
        "limits", "nolimits", "hline", "toprule", "midrule", "bottomrule",
        "nonumber", "notag", "noindent", "centering", "allowbreak", "displaybreak",
        "smallskip", "medskip", "bigskip", "strut", "mathstrut", "relax",
        "rm", "bf", "it", "sf", "tt", "cal",
        "tiny", "scriptsize", "footnotesize", "small", "normalsize", "large", "Large", "LARGE", "huge", "Huge"
    ]

    private static let discardSingleArgCommands: Set<String> = [
        "color", "label", "cline", "vphantom", "vspace"
    ]

    private static let spaceSingleArgCommands: Set<String> = [
        "phantom", "hphantom", "hspace"
    ]

    private static func normalizeInlineOperators(_ input: String) -> String {
        var s = input
            // 角度符号 ^{\circ} / ^\circ 直接归一为标准 °，避免被二次缩小上移
            .replacingOccurrences(of: "^{\\circ}", with: "°")
            .replacingOccurrences(of: "^\\circ", with: "°")
            // 多字符 ASCII 算符优先长匹配替换
            .replacingOccurrences(of: "<==>", with: "⇔")
            .replacingOccurrences(of: "<=>", with: "⇔")
            .replacingOccurrences(of: "==>", with: "⇒")
            .replacingOccurrences(of: "=>", with: "⇒")
            .replacingOccurrences(of: "<=", with: "≤")
            .replacingOccurrences(of: ">=", with: "≥")
            .replacingOccurrences(of: "!=", with: "≠")
            .replacingOccurrences(of: "->", with: "→")
            .replacingOccurrences(of: "<-", with: "←")
            .replacingOccurrences(of: "+-", with: "±")

        // 兜底修复模型忘写反斜杠的常见裸几何/推理关键字（仅按整词边界且前无反斜杠匹配，严防把 \kappa 改写成 \κ）
        let bareTokenReplacements: [(String, String)] = [
            (#"(?<!\\)\bRightarrow\b"#, "⇒"),
            (#"(?<!\\)\bLeftarrow\b"#, "⇐"),
            (#"(?<!\\)\bLeftrightarrow\b"#, "⇔"),
            (#"(?<!\\)\bparallel\b"#, "∥"),
            (#"(?<!\\)\bkappa\b"#, "κ")
        ]
        for (pattern, sym) in bareTokenReplacements {
            if let rx = try? NSRegularExpression(pattern: pattern) {
                let r = NSRange(s.startIndex..., in: s)
                s = rx.stringByReplacingMatches(in: s, range: r, withTemplate: sym)
            }
        }

        // 乘号 * 转为标准 ·（保护带星号的 LaTeX 命令如 \operatorname* / \hspace* / \tag*）
        s = replaceStandaloneAsterisks(in: s)
        // 把所有 Unicode 上下标（如 y=x²、a₁₂、2ⁿ⁺¹）统一转为结构化 ^{...} / _{...}，确保以清晰单线手写字形渲染且零空洞
        s = expandUnicodeScripts(s)
        return s
    }

    private static func replaceStandaloneAsterisks(in input: String) -> String {
        guard input.contains("*") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" {
                out.append("\\")
                i += 1
                while i < chars.count, chars[i].isLetter {
                    out.append(chars[i])
                    i += 1
                }
                if i < chars.count, chars[i] == "*" {
                    out.append("*")
                    i += 1
                }
                continue
            }
            if chars[i] == "*" {
                out.append("·")
            } else {
                out.append(chars[i])
            }
            i += 1
        }
        return out
    }

    private static let unicodeSuperscriptMap: [Character: Character] = [
        "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
        "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
        "⁺": "+", "⁻": "-", "⁼": "=", "⁽": "(", "⁾": ")",
        "ⁿ": "n", "ⁱ": "i", "ˣ": "x", "ʸ": "y"
    ]

    private static let unicodeSubscriptMap: [Character: Character] = [
        "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
        "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
        "₊": "+", "₋": "-", "₌": "=", "₍": "(", "₎": ")",
        "ₐ": "a", "ₑ": "e", "ᵢ": "i", "ⱼ": "j", "ₖ": "k", "ₙ": "n", "ₓ": "x"
    ]

    private static func expandUnicodeScripts(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count + 8)
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            if unicodeSuperscriptMap[chars[i]] != nil {
                var group = ""
                while i < chars.count, let mapped = unicodeSuperscriptMap[chars[i]] {
                    group.append(mapped)
                    i += 1
                }
                out.append("^{\(group)}")
                continue
            }
            if unicodeSubscriptMap[chars[i]] != nil {
                var group = ""
                while i < chars.count, let mapped = unicodeSubscriptMap[chars[i]] {
                    group.append(mapped)
                    i += 1
                }
                out.append("_{\(group)}")
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func parseSequence(
        in text: String,
        index: inout String.Index,
        stopAt: Character?
    ) -> [MathInkNode] {
        var nodes: [MathInkNode] = []

        while index < text.endIndex {
            let ch = text[index]
            if let stop = stopAt, ch == stop {
                index = text.index(after: index)
                break
            }

            if ch == "\\" {
                let parsed = parseBackslashCommand(in: text, index: &index)
                if parsed.isEmpty {
                    // 静默剥离修饰符（如 \displaystyle、\left、\right.）后，清理行首或重复空格，避免产生残余前导空白
                    if nodes.isEmpty || nodes.last == .glyph(" ") {
                        while index < text.endIndex, text[index] == " " {
                            index = text.index(after: index)
                        }
                    }
                } else {
                    // 合并 \text{ 时} / \text{if } 边界处与相邻字符叠加的多余双空格（保留 \qquad 自身的两格间距）
                    var toAppend = parsed
                    if nodes.last == .glyph(" "), toAppend.first == .glyph(" "), toAppend.count > 1, toAppend != [.glyph(" "), .glyph(" ")] {
                        toAppend.removeFirst()
                    }
                    nodes.append(contentsOf: toAppend)
                    if toAppend.last == .glyph(" "), toAppend.count > 1, toAppend != [.glyph(" "), .glyph(" ")] {
                        while index < text.endIndex, text[index] == " " {
                            index = text.index(after: index)
                        }
                    }
                }
                continue
            }

            if ch == "^" || ch == "_" {
                let isSuper = (ch == "^")
                index = text.index(after: index)
                let scriptNodes = readGroupOrAtom(in: text, index: &index)
                if isSuper, scriptNodes == [.glyph("°")] {
                    nodes.append(.glyph("°"))
                    continue
                }
                if let last = nodes.popLast() {
                    switch last {
                    case .script(let base, let sup, let sub):
                        nodes.append(.script(
                            base: base,
                            superscript: isSuper ? scriptNodes : sup,
                            subscriptNodes: isSuper ? sub : scriptNodes
                        ))
                    default:
                        nodes.append(.script(
                            base: last,
                            superscript: isSuper ? scriptNodes : nil,
                            subscriptNodes: isSuper ? nil : scriptNodes
                        ))
                    }
                } else {
                    nodes.append(.script(
                        base: .glyph(" "),
                        superscript: isSuper ? scriptNodes : nil,
                        subscriptNodes: isSuper ? nil : scriptNodes
                    ))
                }
                continue
            }

            // 行内真分数 a/b（前后均为紧凑数字/单变量）自动升级为标准上下分式
            if ch == "/" {
                let nextIdx = text.index(after: index)
                if !nodes.isEmpty, nextIdx < text.endIndex, isCompactFractionAtomStart(text[nextIdx]) {
                    let num = popCompactNumerator(from: &nodes)
                    if !num.isEmpty {
                        index = nextIdx
                        let den = readCompactDenominator(in: text, index: &index)
                        if !den.isEmpty {
                            nodes.append(.fraction(numerator: num, denominator: den))
                            continue
                        }
                    }
                }
            }

            if ch == "√" {
                index = text.index(after: index)
                let optIdx = readOptionalBracketGroup(in: text, index: &index)
                let inner = readGroupOrAtom(in: text, index: &index)
                if !inner.isEmpty {
                    if let optIdx, !optIdx.isEmpty {
                        nodes.append(.nthRoot(index: optIdx, radicand: inner))
                    } else {
                        nodes.append(.sqrt(inner))
                    }
                    continue
                }
            }

            if ch == "{" {
                index = text.index(after: index)
                let inner = parseSequence(in: text, index: &index, stopAt: "}")
                nodes.append(.group(inner))
                continue
            }

            // 孤立多余的 `}` 或孤立对齐符 `&` 绝不原样污染手写板书
            if ch == "}" {
                index = text.index(after: index)
                continue
            }
            if ch == "&" {
                index = text.index(after: index)
                if let last = nodes.last, last != .glyph(" ") {
                    nodes.append(.glyph(" "))
                }
                continue
            }

            nodes.append(.glyph(ch))
            index = text.index(after: index)
        }
        return nodes
    }

    private static func parseBackslashCommand(
        in text: String,
        index: inout String.Index
    ) -> [MathInkNode] {
        guard index < text.endIndex, text[index] == "\\" else { return [] }
        let slashIdx = index
        index = text.index(after: index)
        guard index < text.endIndex else { return [] }

        let nextCh = text[index]
        // 1) 非字母转义控制符号（如 \{、\}、\|、\,、\;、\:、\!、\%、\&、\_、\(、\)、\[、\]、\\）
        if !nextCh.isLetter {
            if nextCh == "\\" {
                if let afterBreak = matchLatexRowBreak(in: text, at: slashIdx) {
                    index = afterBreak
                } else {
                    index = text.index(after: index)
                }
                return [.glyph(" ")]
            }
            index = text.index(after: index)
            switch nextCh {
            case "{", "}", "%", "$", "&", "#", "_":
                return [.glyph(nextCh)]
            case "|":
                return [.glyph("∥")]
            case ",", ";", ":", " ":
                return [.glyph(" ")]
            case "!", "(", ")", "[", "]":
                return []
            default:
                return []
            }
        }

        // 2) 完整字母命令名（含可选星号尾缀如 \operatorname* / \hspace* / \tag*）
        let cmd = readWord(in: text, index: &index)
        if index < text.endIndex, text[index] == "*" {
            index = text.index(after: index)
        }

        // 2.1) 结构化命令：分式、二项式、根式、方框、修饰符
        if cmd == "frac" || cmd == "dfrac" || cmd == "tfrac" || cmd == "cfrac" {
            let num = readGroupOrAtom(in: text, index: &index)
            let den = readGroupOrAtom(in: text, index: &index)
            return [.fraction(numerator: num, denominator: den)]
        }
        if cmd == "binom" || cmd == "dbinom" || cmd == "tbinom" {
            let top = readGroupOrAtom(in: text, index: &index)
            let bot = readGroupOrAtom(in: text, index: &index)
            return [.matrix(rows: [[top], [bot]], leftDelimiter: .paren, rightDelimiter: .paren, style: .matrix)]
        }
        if cmd == "sqrt" {
            let optIdx = readOptionalBracketGroup(in: text, index: &index)
            let inner = readGroupOrAtom(in: text, index: &index)
            if let optIdx, !optIdx.isEmpty {
                return [.nthRoot(index: optIdx, radicand: inner)]
            }
            return [.sqrt(inner)]
        }
        if cmd == "boxed" || cmd == "fbox" {
            let inner = readGroupOrAtom(in: text, index: &index)
            return inner.isEmpty ? [] : [.boxed(inner)]
        }
        if let accentKind = accentKind(for: cmd) {
            let body = readGroupOrAtom(in: text, index: &index)
            return body.isEmpty ? [] : [.accent(kind: accentKind, body: body)]
        }

        // 2.2) 文本/字体/算子名包装命令：支持任意层嵌套花括号
        if unwrapSingleArgCommands.contains(cmd) {
            return readGroupOrAtom(in: text, index: &index)
        }
        if cmd == "textcolor" {
            _ = readRawBraceGroup(in: text, index: &index)
            return readGroupOrAtom(in: text, index: &index)
        }
        if cmd == "overset" || cmd == "stackrel" || cmd == "underset" {
            _ = readGroupOrAtom(in: text, index: &index)
            return readGroupOrAtom(in: text, index: &index)
        }
        if cmd == "pmod" {
            let inner = readGroupOrAtom(in: text, index: &index)
            return [.glyph(" "), .glyph("("), .glyph("m"), .glyph("o"), .glyph("d"), .glyph(" ")] + inner + [.glyph(")")]
        }
        if cmd == "tag" {
            let inner = readGroupOrAtom(in: text, index: &index)
            guard !inner.isEmpty else { return [] }
            return [.glyph(" "), .glyph("(")] + inner + [.glyph(")")]
        }
        if discardSingleArgCommands.contains(cmd) {
            _ = readRawBraceGroup(in: text, index: &index)
            return []
        }
        if spaceSingleArgCommands.contains(cmd) {
            _ = readRawBraceGroup(in: text, index: &index)
            return [.glyph(" ")]
        }

        // 2.3) 括号尺寸修饰符（含吞掉不可见占位点 \left. / \right.）
        if delimiterSizingCommands.contains(cmd) {
            var probe = index
            while probe < text.endIndex, text[probe] == " " || text[probe] == "\t" {
                probe = text.index(after: probe)
            }
            if probe < text.endIndex, text[probe] == "." {
                index = text.index(after: probe)
            }
            return []
        }

        // 2.4) 否定前缀 \not
        if cmd == "not" {
            while index < text.endIndex, text[index] == " " {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { return [] }
            if text[index] == "=" {
                index = text.index(after: index)
                return [.glyph("≠")]
            }
            if text[index] == "<" {
                index = text.index(after: index)
                return [.glyph("≮")]
            }
            if text[index] == ">" {
                index = text.index(after: index)
                return [.glyph("≯")]
            }
            if text[index] == "\\" {
                var probe = text.index(after: index)
                let nextCmd = readWord(in: text, index: &probe)
                switch nextCmd {
                case "in":
                    index = probe
                    return [.glyph("∉")]
                case "equiv":
                    index = probe
                    return [.glyph("≢")]
                case "subset":
                    index = probe
                    return [.glyph("⊄")]
                case "subseteq":
                    index = probe
                    return [.glyph("⊈")]
                default:
                    return []
                }
            }
            return []
        }

        // 2.5) 兜底吞掉任何残留的 \begin{...} / \end{...}（如深层花括号内的异常残留）
        if cmd == "begin" || cmd == "end" {
            let envName = readRawBraceGroup(in: text, index: &index) ?? ""
            if cmd == "begin" {
                _ = consumeEnvHeaderArgs(envName: envName, in: text, index: &index)
            }
            return []
        }

        // 2.6) 无参排版修饰符直接静默剥离
        if silentNoArgCommands.contains(cmd) {
            return []
        }

        // 2.7) 标准符号映射表
        if let mapped = latexCommandSymbolMap[cmd] {
            return mapped.map { .glyph($0) }
        }

        // 2.8) 标准命名数学函数白名单（sin, cos, tan, log, ln, lim, max, min 等）
        if mathFunctionNames.contains(cmd) {
            return cmd.map { .glyph($0) }
        }

        // 2.9) 未知 LaTeX 命令安全静默忽略，彻底杜绝任何源码命令词泄漏到笔迹画布
        return []
    }

    private static func accentKind(for cmd: String) -> MathInkAccentKind? {
        switch cmd {
        case "overline", "bar": return .overline
        case "underline": return .underline
        case "vec", "overrightarrow": return .vec
        case "overleftarrow": return .overleftarrow
        case "overleftrightarrow": return .overleftrightarrow
        case "hat", "widehat": return .hat
        case "tilde", "widetilde": return .tilde
        case "dot": return .dot
        case "ddot": return .ddot
        default: return nil
        }
    }

    private static func readOptionalBracketGroup(in text: String, index: inout String.Index) -> [MathInkNode]? {
        var probe = index
        while probe < text.endIndex, text[probe] == " " {
            probe = text.index(after: probe)
        }
        guard probe < text.endIndex, text[probe] == "[" else { return nil }
        index = text.index(after: probe)
        return parseSequence(in: text, index: &index, stopAt: "]")
    }

    private static func readRawBraceGroup(in text: String, index: inout String.Index) -> String? {
        var probe = index
        while probe < text.endIndex, text[probe] == " " {
            probe = text.index(after: probe)
        }
        guard probe < text.endIndex, text[probe] == "{" else { return nil }
        let start = text.index(after: probe)
        var scan = start
        var depth = 1
        while scan < text.endIndex, depth > 0 {
            if text[scan] == "{" { depth += 1 }
            else if text[scan] == "}" { depth -= 1 }
            if depth > 0 { scan = text.index(after: scan) }
        }
        let content = String(text[start..<scan])
        index = scan < text.endIndex ? text.index(after: scan) : scan
        return content
    }

    private static func readWord(in text: String, index: inout String.Index) -> String {
        let start = index
        while index < text.endIndex, text[index].isLetter {
            index = text.index(after: index)
        }
        return String(text[start..<index])
    }

    private static func readGroupOrAtom(in text: String, index: inout String.Index) -> [MathInkNode] {
        while index < text.endIndex, text[index] == " " {
            index = text.index(after: index)
        }
        guard index < text.endIndex else { return [] }
        if text[index] == "{" {
            index = text.index(after: index)
            return parseSequence(in: text, index: &index, stopAt: "}")
        }
        if text[index] == "(" {
            index = text.index(after: index)
            return parseSequence(in: text, index: &index, stopAt: ")")
        }
        if text[index] == "\\" {
            return parseBackslashCommand(in: text, index: &index)
        }
        let atom = text[index]
        index = text.index(after: index)
        return [.glyph(atom)]
    }

    private static func isCompactFractionAtomStart(_ c: Character) -> Bool {
        c.isNumber || (c.isASCII && c.isLetter)
    }

    private static func popCompactNumerator(from nodes: inout [MathInkNode]) -> [MathInkNode] {
        var collected: [MathInkNode] = []
        while let last = nodes.last {
            switch last {
            case .glyph(let c) where c.isNumber || (c.isASCII && c.isLetter):
                collected.append(nodes.removeLast())
            case .script(let base, _, _):
                if case .glyph(let c) = base, (c.isNumber || (c.isASCII && c.isLetter)) {
                    collected.append(nodes.removeLast())
                } else {
                    return collected.reversed()
                }
            default:
                return collected.reversed()
            }
        }
        return collected.reversed()
    }

    private static func readCompactDenominator(in text: String, index: inout String.Index) -> [MathInkNode] {
        var den: [MathInkNode] = []
        guard index < text.endIndex else { return [] }
        if text[index].isNumber {
            // 数字分母后紧跟字母（如 3/4x）时不吞变量 x
            while index < text.endIndex, text[index].isNumber {
                den.append(.glyph(text[index]))
                index = text.index(after: index)
            }
        } else if text[index].isASCII && text[index].isLetter {
            while index < text.endIndex, text[index].isASCII && text[index].isLetter {
                den.append(.glyph(text[index]))
                index = text.index(after: index)
            }
        }
        // 支持分母紧跟幂次/下标（如 x^2/a^2 或 b^2/a_1）
        while !den.isEmpty, index < text.endIndex, (text[index] == "^" || text[index] == "_") {
            let isSuper = (text[index] == "^")
            index = text.index(after: index)
            let scriptNodes = readGroupOrAtom(in: text, index: &index)
            if let last = den.popLast() {
                switch last {
                case .script(let base, let sup, let sub):
                    den.append(.script(
                        base: base,
                        superscript: isSuper ? scriptNodes : sup,
                        subscriptNodes: isSuper ? sub : scriptNodes
                    ))
                default:
                    den.append(.script(
                        base: last,
                        superscript: isSuper ? scriptNodes : nil,
                        subscriptNodes: isSuper ? nil : scriptNodes
                    ))
                }
            }
        }
        return den
    }
}

public struct MathInkStrokePath: Sendable {
    public var points: [CGPoint]
    public var isCJK: Bool

    public init(points: [CGPoint], isCJK: Bool) {
        self.points = points
        self.isCJK = isCJK
    }
}

public struct MathInkLayoutResult: Sendable {
    public var polylines: [[CGPoint]]
    public var styledPaths: [MathInkStrokePath]
    public var bounds: CGRect

    public init(polylines: [[CGPoint]], styledPaths: [MathInkStrokePath] = [], bounds: CGRect) {
        self.polylines = polylines
        self.styledPaths = styledPaths.isEmpty ? polylines.map { MathInkStrokePath(points: $0, isCJK: false) } : styledPaths
        self.bounds = bounds
    }
}

public enum MathInkLayoutEngine {
    public static func layout(
        nodes: [MathInkNode],
        origin: CGPoint,
        fontSize: CGFloat,
        maxWidth: CGFloat,
        glyphProvider: StrokeSynthesizer.ExternalGlyphProvider
    ) -> MathInkLayoutResult {
        layoutStyled(
            nodes: nodes,
            origin: origin,
            fontSize: fontSize,
            maxWidth: maxWidth,
            glyphProvider: glyphProvider
        )
    }

    /// 支持按 `maxWidth` 自动折行、中文避头标点保护、中英数混排基线对齐并区分 CJK / 数学笔宽标记的布局引擎。
    public static func layoutStyled(
        nodes: [MathInkNode],
        origin: CGPoint,
        fontSize: CGFloat,
        maxWidth: CGFloat,
        glyphProvider: StrokeSynthesizer.ExternalGlyphProvider
    ) -> MathInkLayoutResult {
        let effectiveMaxW = max(fontSize * 1.4, maxWidth)
        let interGap = fontSize * 0.08
        let noLineStartPunct: Set<Character> = ["，", "。", "、", "：", "；", "！", "？", "）", ")", "]", "}", "」", "》", "】", ",", ".", ":", ";", "!", "?"]

        var renderedBoxes: [(node: MathInkNode, box: BoxOutput)] = []
        renderedBoxes.reserveCapacity(nodes.count)
        for node in nodes {
            renderedBoxes.append((node, renderNode(node, fontSize: fontSize, glyphProvider: glyphProvider)))
        }

        // 按 maxWidth 自动换行（绝不从分式/根号/上下标内部硬切，同时避免标点孤立出现在行首）
        var rows: [[BoxOutput]] = []
        var currentRow: [BoxOutput] = []
        var currentW: CGFloat = 0

        for item in renderedBoxes {
            let isSpace: Bool = {
                if case .glyph(" ") = item.node { return true }
                return false
            }()
            let isTrailingPunct: Bool = {
                if case .glyph(let ch) = item.node { return noLineStartPunct.contains(ch) }
                return false
            }()
            if currentRow.isEmpty && isSpace {
                continue
            }
            let added = currentRow.isEmpty ? item.box.width : (interGap + item.box.width)
            let allowTrailingPunctHang = isTrailingPunct && (currentW + added) <= effectiveMaxW + fontSize * 0.48
            if !currentRow.isEmpty && (currentW + added) > effectiveMaxW && !allowTrailingPunctHang {
                rows.append(currentRow)
                currentRow = isSpace ? [] : [item.box]
                currentW = isSpace ? 0 : item.box.width
            } else {
                currentRow.append(item.box)
                currentW += added
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        var allStyled: [MathInkStrokePath] = []
        var cursorY: CGFloat = 0
        var totalMaxW: CGFloat = 0
        let lineSpacing = fontSize * 0.42

        for (rowIdx, row) in rows.enumerated() {
            var cursorX: CGFloat = 0
            var maxAscent: CGFloat = fontSize * 0.78
            var maxDescent: CGFloat = fontSize * 0.24
            var placed: [(box: BoxOutput, x: CGFloat)] = []
            placed.reserveCapacity(row.count)

            for box in row {
                placed.append((box, cursorX))
                cursorX += box.width + interGap
                maxAscent = max(maxAscent, box.ascent)
                maxDescent = max(maxDescent, box.descent)
            }
            let rowW = max(0, cursorX - (placed.isEmpty ? 0 : interGap))
            totalMaxW = max(totalMaxW, rowW)

            for entry in placed {
                let dy = cursorY + (maxAscent - entry.box.ascent)
                for path in entry.box.paths {
                    allStyled.append(MathInkStrokePath(
                        points: path.points.map { CGPoint(x: $0.x + origin.x + entry.x, y: $0.y + origin.y + dy) },
                        isCJK: path.isCJK
                    ))
                }
            }
            cursorY += (maxAscent + maxDescent)
            if rowIdx + 1 < rows.count {
                cursorY += lineSpacing
            }
        }

        return MathInkLayoutResult(
            polylines: allStyled.map(\.points),
            styledPaths: allStyled,
            bounds: CGRect(origin: origin, size: CGSize(width: totalMaxW, height: cursorY))
        )
    }

    private struct BoxOutput {
        var paths: [MathInkStrokePath]
        var width: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
        var height: CGFloat { ascent + descent }
    }

    private static func renderNodes(
        _ nodes: [MathInkNode],
        fontSize: CGFloat,
        glyphProvider: StrokeSynthesizer.ExternalGlyphProvider
    ) -> BoxOutput {
        var all: [MathInkStrokePath] = []
        var cursorX: CGFloat = 0
        var maxAscent: CGFloat = fontSize * 0.78
        var maxDescent: CGFloat = fontSize * 0.24

        var pending: [(paths: [MathInkStrokePath], x: CGFloat, ascent: CGFloat, descent: CGFloat)] = []
        for node in nodes {
            let box = renderNode(node, fontSize: fontSize, glyphProvider: glyphProvider)
            pending.append((box.paths, cursorX, box.ascent, box.descent))
            cursorX += box.width + fontSize * 0.08
            maxAscent = max(maxAscent, box.ascent)
            maxDescent = max(maxDescent, box.descent)
        }

        // 所有元素围绕统一基线对齐
        for item in pending {
            let dy = maxAscent - item.ascent
            for path in item.paths {
                all.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + item.x, y: $0.y + dy) },
                    isCJK: path.isCJK
                ))
            }
        }
        return BoxOutput(
            paths: all,
            width: max(0, cursorX - (pending.isEmpty ? 0 : fontSize * 0.08)),
            ascent: maxAscent,
            descent: maxDescent
        )
    }

    private static func renderNode(
        _ node: MathInkNode,
        fontSize: CGFloat,
        glyphProvider: StrokeSynthesizer.ExternalGlyphProvider
    ) -> BoxOutput {
        switch node {
        case .group(let children):
            return renderNodes(children, fontSize: fontSize, glyphProvider: glyphProvider)

        case .glyph(let ch):
            if ch == " " {
                return BoxOutput(paths: [], width: fontSize * 0.36, ascent: fontSize * 0.76, descent: fontSize * 0.22)
            }
            if let vector = SingleStrokeGlyphLibrary.strokes(for: ch) {
                let w = fontSize * vector.advance
                let h = fontSize * 0.88
                let mapped = vector.strokes.map { stroke in
                    MathInkStrokePath(
                        points: stroke.map { CGPoint(x: $0.x * w, y: $0.y * h) },
                        isCJK: false
                    )
                }
                return BoxOutput(paths: mapped, width: w, ascent: h * 0.84, descent: h * 0.16)
            }
            let isCJK = StrokeSynthesizer.isCJKIdeographOrSymbol(ch)
            // CJK 汉字预留舒展字距（advance ≈ 1.08 × fontSize，含 0.08 字间留白 -> cell width 1.00，字形主体 0.94 居中，杜绝粘连）
            let cellW = isCJK ? fontSize * 1.00 : fontSize * 0.64
            let drawW = isCJK ? fontSize * 0.94 : fontSize * 0.60
            let h = isCJK ? fontSize * 0.96 : fontSize * 0.90
            let box = CGRect(x: (cellW - drawW) * 0.5, y: 0, width: drawW, height: h)
            let fallback = glyphProvider(ch, box).map { MathInkStrokePath(points: $0, isCJK: isCJK) }
            return BoxOutput(paths: fallback, width: cellW, ascent: h * 0.80, descent: h * 0.20)

        case .fraction(let numNodes, let denNodes):
            let subSize = max(12, fontSize * 0.72)
            let num = renderNodes(numNodes, fontSize: subSize, glyphProvider: glyphProvider)
            let den = renderNodes(denNodes, fontSize: subSize, glyphProvider: glyphProvider)
            let padX = fontSize * 0.16
            let barW = max(num.width, den.width) + padX * 2
            let gap = fontSize * 0.19
            let barY = num.height + gap
            let totalH = barY + gap + den.height

            var paths: [MathInkStrokePath] = []
            let numOffsetX = (barW - num.width) * 0.5
            for path in num.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + numOffsetX, y: $0.y) },
                    isCJK: path.isCJK
                ))
            }
            // 上下分式分数横线
            paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: barY), CGPoint(x: barW, y: barY)], isCJK: false))
            let denOffsetX = (barW - den.width) * 0.5
            let denOffsetY = barY + gap
            for path in den.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + denOffsetX, y: $0.y + denOffsetY) },
                    isCJK: path.isCJK
                ))
            }
            let mathAxisOffset = fontSize * 0.30
            return BoxOutput(
                paths: paths,
                width: barW + fontSize * 0.06,
                ascent: barY + mathAxisOffset,
                descent: max(fontSize * 0.25, totalH - barY - mathAxisOffset)
            )

        case .script(let baseNode, let supNodes, let subNodes):
            let base = renderNode(baseNode, fontSize: fontSize, glyphProvider: glyphProvider)
            let scriptSize = max(11, fontSize * 0.60)
            let sup = supNodes.map { renderNodes($0, fontSize: scriptSize, glyphProvider: glyphProvider) }
            let sub = subNodes.map { renderNodes($0, fontSize: scriptSize, glyphProvider: glyphProvider) }

            let supShiftUp = fontSize * 0.36
            let subShiftDown = fontSize * 0.28
            let extraAscent = sup.map { max(0, $0.height + supShiftUp - base.ascent) } ?? 0
            let extraDescent = sub.map { max(0, $0.height + subShiftDown - base.descent) } ?? 0
            let baseY = extraAscent

            var paths = base.paths.map { path in
                MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x, y: $0.y + baseY) },
                    isCJK: path.isCJK
                )
            }
            let scriptX = base.width + fontSize * 0.05
            if let sup {
                let supY = max(0, baseY + base.ascent - supShiftUp - sup.height)
                for path in sup.paths {
                    paths.append(MathInkStrokePath(
                        points: path.points.map { CGPoint(x: $0.x + scriptX, y: $0.y + supY) },
                        isCJK: path.isCJK
                    ))
                }
            }
            if let sub {
                let subY = baseY + base.ascent + subShiftDown - sub.ascent * 0.6
                for path in sub.paths {
                    paths.append(MathInkStrokePath(
                        points: path.points.map { CGPoint(x: $0.x + scriptX, y: $0.y + subY) },
                        isCJK: path.isCJK
                    ))
                }
            }
            let scriptW = max(sup?.width ?? 0, sub?.width ?? 0)
            return BoxOutput(
                paths: paths,
                width: base.width + fontSize * 0.05 + scriptW,
                ascent: base.ascent + extraAscent,
                descent: base.descent + extraDescent
            )

        case .sqrt(let innerNodes):
            let inner = renderNodes(innerNodes, fontSize: fontSize * 0.92, glyphProvider: glyphProvider)
            let hookW = fontSize * 0.42
            let topPad = fontSize * 0.14
            let innerX = hookW + fontSize * 0.08
            let totalH = inner.height + topPad
            let radicalStroke: [CGPoint] = [
                CGPoint(x: 0, y: totalH * 0.62),
                CGPoint(x: hookW * 0.34, y: totalH * 0.56),
                CGPoint(x: hookW * 0.64, y: totalH * 0.96),
                CGPoint(x: hookW, y: 0),
                CGPoint(x: innerX + inner.width + fontSize * 0.08, y: 0)
            ]
            var paths: [MathInkStrokePath] = [MathInkStrokePath(points: radicalStroke, isCJK: false)]
            for path in inner.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + innerX, y: $0.y + topPad) },
                    isCJK: path.isCJK
                ))
            }
            return BoxOutput(
                paths: paths,
                width: innerX + inner.width + fontSize * 0.12,
                ascent: inner.ascent + topPad,
                descent: inner.descent
            )

        case .nthRoot(let indexNodes, let radicandNodes):
            let idxSize = max(10, fontSize * 0.48)
            let idxBox = renderNodes(indexNodes, fontSize: idxSize, glyphProvider: glyphProvider)
            let inner = renderNodes(radicandNodes, fontSize: fontSize * 0.92, glyphProvider: glyphProvider)
            let hookW = max(fontSize * 0.48, idxBox.width + fontSize * 0.26)
            let topPad = max(fontSize * 0.16, idxBox.height * 0.50)
            let innerX = hookW + fontSize * 0.08
            let totalH = inner.height + topPad
            let radicalStroke: [CGPoint] = [
                CGPoint(x: max(0, hookW - fontSize * 0.42), y: totalH * 0.64),
                CGPoint(x: hookW - fontSize * 0.28, y: totalH * 0.58),
                CGPoint(x: hookW - fontSize * 0.14, y: totalH * 0.96),
                CGPoint(x: hookW, y: 0),
                CGPoint(x: innerX + inner.width + fontSize * 0.08, y: 0)
            ]
            var paths: [MathInkStrokePath] = []
            let idxY = max(0, totalH * 0.42 - idxBox.height)
            for path in idxBox.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x, y: $0.y + idxY) },
                    isCJK: path.isCJK
                ))
            }
            paths.append(MathInkStrokePath(points: radicalStroke, isCJK: false))
            for path in inner.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + innerX, y: $0.y + topPad) },
                    isCJK: path.isCJK
                ))
            }
            return BoxOutput(
                paths: paths,
                width: innerX + inner.width + fontSize * 0.12,
                ascent: inner.ascent + topPad,
                descent: inner.descent
            )

        case .boxed(let innerNodes):
            let inner = renderNodes(innerNodes, fontSize: fontSize, glyphProvider: glyphProvider)
            let padX = fontSize * 0.24
            let padY = fontSize * 0.18
            let boxW = inner.width + padX * 2
            let boxH = inner.height + padY * 2
            let rectStroke: [CGPoint] = [
                CGPoint(x: 0, y: 0),
                CGPoint(x: boxW, y: 0),
                CGPoint(x: boxW, y: boxH),
                CGPoint(x: 0, y: boxH),
                CGPoint(x: 0, y: 0)
            ]
            var paths: [MathInkStrokePath] = [MathInkStrokePath(points: rectStroke, isCJK: false)]
            for path in inner.paths {
                paths.append(MathInkStrokePath(
                    points: path.points.map { CGPoint(x: $0.x + padX, y: $0.y + padY) },
                    isCJK: path.isCJK
                ))
            }
            return BoxOutput(
                paths: paths,
                width: boxW,
                ascent: inner.ascent + padY,
                descent: inner.descent + padY
            )

        case .accent(let kind, let bodyNodes):
            let body = renderNodes(bodyNodes, fontSize: fontSize, glyphProvider: glyphProvider)
            let w = max(body.width, fontSize * 0.36)
            switch kind {
            case .underline:
                let barY = body.height + fontSize * 0.10
                var paths = body.paths
                paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: barY), CGPoint(x: w, y: barY)], isCJK: false))
                return BoxOutput(paths: paths, width: w, ascent: body.ascent, descent: body.descent + fontSize * 0.16)
            default:
                let isArrow = (kind == .vec || kind == .overleftarrow || kind == .overleftrightarrow)
                let topPad = fontSize * (isArrow ? 0.28 : 0.20)
                var paths: [MathInkStrokePath] = []
                switch kind {
                case .overline:
                    paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: topPad * 0.35), CGPoint(x: w, y: topPad * 0.35)], isCJK: false))
                case .vec:
                    let ay = topPad * 0.48
                    let head = min(fontSize * 0.18, max(3.0, w * 0.28))
                    paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: ay), CGPoint(x: w, y: ay)], isCJK: false))
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w - head, y: max(0, ay - head * 0.65)),
                        CGPoint(x: w, y: ay),
                        CGPoint(x: w - head, y: ay + head * 0.65)
                    ], isCJK: false))
                case .overleftarrow:
                    let ay = topPad * 0.48
                    let head = min(fontSize * 0.18, max(3.0, w * 0.28))
                    paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: ay), CGPoint(x: w, y: ay)], isCJK: false))
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: head, y: max(0, ay - head * 0.65)),
                        CGPoint(x: 0, y: ay),
                        CGPoint(x: head, y: ay + head * 0.65)
                    ], isCJK: false))
                case .overleftrightarrow:
                    let ay = topPad * 0.48
                    let head = min(fontSize * 0.16, max(2.8, w * 0.22))
                    paths.append(MathInkStrokePath(points: [CGPoint(x: 0, y: ay), CGPoint(x: w, y: ay)], isCJK: false))
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: head, y: max(0, ay - head * 0.65)),
                        CGPoint(x: 0, y: ay),
                        CGPoint(x: head, y: ay + head * 0.65)
                    ], isCJK: false))
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w - head, y: max(0, ay - head * 0.65)),
                        CGPoint(x: w, y: ay),
                        CGPoint(x: w - head, y: ay + head * 0.65)
                    ], isCJK: false))
                case .hat:
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w * 0.12, y: topPad * 0.72),
                        CGPoint(x: w * 0.50, y: topPad * 0.10),
                        CGPoint(x: w * 0.88, y: topPad * 0.72)
                    ], isCJK: false))
                case .tilde:
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w * 0.08, y: topPad * 0.58),
                        CGPoint(x: w * 0.34, y: topPad * 0.16),
                        CGPoint(x: w * 0.66, y: topPad * 0.70),
                        CGPoint(x: w * 0.92, y: topPad * 0.28)
                    ], isCJK: false))
                case .dot:
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w * 0.47, y: topPad * 0.35),
                        CGPoint(x: w * 0.53, y: topPad * 0.45)
                    ], isCJK: false))
                case .ddot:
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w * 0.33, y: topPad * 0.35),
                        CGPoint(x: w * 0.39, y: topPad * 0.45)
                    ], isCJK: false))
                    paths.append(MathInkStrokePath(points: [
                        CGPoint(x: w * 0.61, y: topPad * 0.35),
                        CGPoint(x: w * 0.67, y: topPad * 0.45)
                    ], isCJK: false))
                case .underline:
                    break
                }
                for path in body.paths {
                    paths.append(MathInkStrokePath(
                        points: path.points.map { CGPoint(x: $0.x, y: $0.y + topPad) },
                        isCJK: path.isCJK
                    ))
                }
                return BoxOutput(paths: paths, width: w, ascent: body.ascent + topPad, descent: body.descent)
            }

        case .matrix(let rows, let leftDelimiter, let rightDelimiter, let style):
            return renderMatrix(
                rows: rows,
                leftDelimiter: leftDelimiter,
                rightDelimiter: rightDelimiter,
                style: style,
                fontSize: fontSize,
                glyphProvider: glyphProvider
            )
        }
    }

    private static func renderMatrix(
        rows: [[[MathInkNode]]],
        leftDelimiter: MathInkDelimiter,
        rightDelimiter: MathInkDelimiter,
        style: MathInkMatrixStyle,
        fontSize: CGFloat,
        glyphProvider: StrokeSynthesizer.ExternalGlyphProvider
    ) -> BoxOutput {
        guard !rows.isEmpty else {
            return BoxOutput(paths: [], width: 0, ascent: fontSize * 0.78, descent: fontSize * 0.22)
        }
        let rowFontSize: CGFloat = {
            switch style {
            case .cases, .aligned, .gathered:
                return max(13, fontSize * 0.94)
            case .matrix:
                return max(12, fontSize * (rows.count >= 3 ? 0.84 : 0.90))
            }
        }()

        let maxCols = rows.map(\.count).max() ?? 1
        var cellBoxes: [[BoxOutput]] = []
        cellBoxes.reserveCapacity(rows.count)
        var rowAscents = Array(repeating: rowFontSize * 0.76, count: rows.count)
        var rowDescents = Array(repeating: rowFontSize * 0.22, count: rows.count)
        var colWidths = Array(repeating: CGFloat(0), count: maxCols)

        for (r, row) in rows.enumerated() {
            var renderedRow: [BoxOutput] = []
            renderedRow.reserveCapacity(row.count)
            for (c, cellNodes) in row.enumerated() {
                let box = renderNodes(cellNodes, fontSize: rowFontSize, glyphProvider: glyphProvider)
                renderedRow.append(box)
                rowAscents[r] = max(rowAscents[r], box.ascent)
                rowDescents[r] = max(rowDescents[r], box.descent)
                colWidths[c] = max(colWidths[c], box.width)
            }
            cellBoxes.append(renderedRow)
        }

        // 判断 aligned 风格中第 c+1 列是否以关系算符开头（如 &=、&\le），若是则采用紧凑算符间距实现标准公式等号对齐
        let relationStarters: Set<Character> = ["=", "≤", "≥", "<", ">", "≠", "≈", "≡", "⇒", "⇔", "+", "-", "−"]
        func colGapAfter(_ col: Int) -> CGFloat {
            switch style {
            case .aligned:
                if col % 2 == 0, col + 1 < maxCols {
                    let startsWithRelation = rows.contains { row in
                        guard col + 1 < row.count else { return false }
                        let firstChar: Character? = row[col + 1].first.flatMap { node in
                            if case .glyph(let ch) = node { return ch }
                            return nil
                        }
                        return firstChar.map(relationStarters.contains) ?? false
                    }
                    return startsWithRelation ? fontSize * 0.44 : fontSize * 0.58
                }
                return fontSize * 0.90
            case .cases:
                return fontSize * 0.92
            case .gathered:
                return fontSize * 0.70
            case .matrix:
                return fontSize * 0.78
            }
        }

        var colOriginX = Array(repeating: CGFloat(0), count: maxCols)
        var contentW: CGFloat = 0
        for c in 0..<maxCols {
            colOriginX[c] = contentW
            contentW += colWidths[c]
            if c + 1 < maxCols {
                contentW += colGapAfter(c)
            }
        }

        let rowGap = max(fontSize * 0.34, 8.0)
        let padY = fontSize * 0.12
        let rowHeights = zip(rowAscents, rowDescents).map { $0 + $1 }
        let contentH = rowHeights.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * rowGap
        let totalH = max(fontSize * 1.15, contentH + padY * 2)

        let leftW = delimiterWidth(for: leftDelimiter, totalHeight: totalH, fontSize: fontSize)
        let rightW = delimiterWidth(for: rightDelimiter, totalHeight: totalH, fontSize: fontSize)
        let delimGap = fontSize * 0.24
        let contentX = leftW > 0 ? (leftW + delimGap) : 0
        let rightDelimX = contentX + contentW + (rightW > 0 ? delimGap : 0)
        let totalW = rightDelimX + rightW

        var allPaths: [MathInkStrokePath] = []
        if leftDelimiter != .none, leftW > 0 {
            let strokes = makeTallDelimiterStrokes(
                kind: leftDelimiter,
                isLeft: true,
                originX: 0,
                width: leftW,
                height: totalH,
                fontSize: fontSize
            )
            allPaths.append(contentsOf: strokes.map { MathInkStrokePath(points: $0, isCJK: false) })
        }

        var currentRowY = padY
        for r in 0..<rows.count {
            let row = cellBoxes[r]
            let rowAsc = rowAscents[r]
            for c in 0..<row.count {
                let cell = row[c]
                let alignOffsetX: CGFloat = {
                    switch style {
                    case .cases, .gathered:
                        return 0
                    case .aligned:
                        // 成对对齐列：偶数且存在配对右列时右对齐（例如 16a - 4b + 4 &= 0 的左端贴齐等号）
                        if c % 2 == 0, c + 1 < row.count {
                            return max(0, colWidths[c] - cell.width)
                        }
                        return 0
                    case .matrix:
                        return max(0, (colWidths[c] - cell.width) * 0.5)
                    }
                }()
                let cellX = contentX + colOriginX[c] + alignOffsetX
                let cellY = currentRowY + (rowAsc - cell.ascent)
                for path in cell.paths {
                    allPaths.append(MathInkStrokePath(
                        points: path.points.map { CGPoint(x: $0.x + cellX, y: $0.y + cellY) },
                        isCJK: path.isCJK
                    ))
                }
            }
            currentRowY += rowHeights[r] + rowGap
        }

        if rightDelimiter != .none, rightW > 0 {
            let strokes = makeTallDelimiterStrokes(
                kind: rightDelimiter,
                isLeft: false,
                originX: rightDelimX,
                width: rightW,
                height: totalH,
                fontSize: fontSize
            )
            allPaths.append(contentsOf: strokes.map { MathInkStrokePath(points: $0, isCJK: false) })
        }

        // 将多行方程组/矩阵的垂直中心对齐到数学主轴（与前后「解：」「解得」「=」自然居中对齐）
        let mathAxisOffset = fontSize * 0.32
        let ascent = totalH * 0.5 + mathAxisOffset
        let descent = max(fontSize * 0.25, totalH - ascent)
        return BoxOutput(
            paths: allPaths,
            width: totalW + fontSize * 0.06,
            ascent: ascent,
            descent: descent
        )
    }

    private static func delimiterWidth(
        for kind: MathInkDelimiter,
        totalHeight: CGFloat,
        fontSize: CGFloat
    ) -> CGFloat {
        switch kind {
        case .none:
            return 0
        case .brace:
            return min(max(fontSize * 0.50, totalHeight * 0.16), fontSize * 0.76)
        case .paren:
            return min(max(fontSize * 0.36, totalHeight * 0.11), fontSize * 0.56)
        case .bracket:
            return fontSize * 0.36
        case .pipe:
            return fontSize * 0.26
        case .doublePipe:
            return fontSize * 0.44
        case .angle:
            return min(max(fontSize * 0.40, totalHeight * 0.12), fontSize * 0.60)
        }
    }

    private static func sampleCubicBezier(
        _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint,
        steps: Int,
        includeStart: Bool
    ) -> [CGPoint] {
        let startStep = includeStart ? 0 : 1
        var pts: [CGPoint] = []
        pts.reserveCapacity(steps + 1)
        for s in startStep...steps {
            let t = CGFloat(s) / CGFloat(steps)
            let mt = 1 - t
            let x = mt * mt * mt * p0.x + 3 * mt * mt * t * p1.x + 3 * mt * t * t * p2.x + t * t * t * p3.x
            let y = mt * mt * mt * p0.y + 3 * mt * mt * t * p1.y + 3 * mt * t * t * p2.y + t * t * t * p3.y
            pts.append(CGPoint(x: x, y: y))
        }
        return pts
    }

    private static func makeTallDelimiterStrokes(
        kind: MathInkDelimiter,
        isLeft: Bool,
        originX: CGFloat,
        width w: CGFloat,
        height h: CGFloat,
        fontSize: CGFloat
    ) -> [[CGPoint]] {
        func mapX(_ normalizedX: CGFloat) -> CGFloat {
            let lx = isLeft ? normalizedX : (1.0 - normalizedX)
            return originX + lx * w
        }

        switch kind {
        case .none:
            return []

        case .brace:
            // 标准手写大花括号 `{`（或镜像 `}`）：顶钩 -> 竖干 -> 中尖喙 -> 竖干 -> 底钩，一笔流畅成型
            let xOuter = mapX(0.92)
            let xStem = mapX(0.50)
            let xTip = mapX(0.06)
            let yTop: CGFloat = 0
            let yMid = h * 0.5
            let yBot = h
            let hookH = min(h * 0.20, fontSize * 0.44)

            var pts: [CGPoint] = []
            // 1) 上圆弧钩
            pts.append(contentsOf: sampleCubicBezier(
                CGPoint(x: xOuter, y: yTop),
                CGPoint(x: xStem, y: yTop),
                CGPoint(x: xStem, y: yTop + hookH * 0.42),
                CGPoint(x: xStem, y: yTop + hookH),
                steps: 6,
                includeStart: true
            ))
            // 2) 上竖干到中尖喙起点
            if yMid - hookH > yTop + hookH + 1.0 {
                pts.append(CGPoint(x: xStem, y: yMid - hookH))
            }
            // 3) 上半中尖喙
            pts.append(contentsOf: sampleCubicBezier(
                CGPoint(x: xStem, y: yMid - hookH),
                CGPoint(x: xStem, y: yMid - hookH * 0.30),
                CGPoint(x: (xStem + xTip) * 0.5, y: yMid),
                CGPoint(x: xTip, y: yMid),
                steps: 6,
                includeStart: false
            ))
            // 4) 下半中尖喙
            pts.append(contentsOf: sampleCubicBezier(
                CGPoint(x: xTip, y: yMid),
                CGPoint(x: (xStem + xTip) * 0.5, y: yMid),
                CGPoint(x: xStem, y: yMid + hookH * 0.30),
                CGPoint(x: xStem, y: yMid + hookH),
                steps: 6,
                includeStart: false
            ))
            // 5) 下竖干到底钩起点
            if yBot - hookH > yMid + hookH + 1.0 {
                pts.append(CGPoint(x: xStem, y: yBot - hookH))
            }
            // 6) 下圆弧钩
            pts.append(contentsOf: sampleCubicBezier(
                CGPoint(x: xStem, y: yBot - hookH),
                CGPoint(x: xStem, y: yBot - hookH * 0.42),
                CGPoint(x: xStem, y: yBot),
                CGPoint(x: xOuter, y: yBot),
                steps: 6,
                includeStart: false
            ))
            return [pts]

        case .paren:
            let xOuter = mapX(0.88)
            let xInner = mapX(0.14)
            let pts = sampleCubicBezier(
                CGPoint(x: xOuter, y: 0),
                CGPoint(x: xInner, y: h * 0.24),
                CGPoint(x: xInner, y: h * 0.76),
                CGPoint(x: xOuter, y: h),
                steps: 14,
                includeStart: true
            )
            return [pts]

        case .bracket:
            let xOuter = mapX(0.90)
            let xBar = mapX(0.22)
            return [[
                CGPoint(x: xOuter, y: 0),
                CGPoint(x: xBar, y: 0),
                CGPoint(x: xBar, y: h),
                CGPoint(x: xOuter, y: h)
            ]]

        case .pipe:
            let xMid = originX + w * 0.5
            return [[CGPoint(x: xMid, y: 0), CGPoint(x: xMid, y: h)]]

        case .doublePipe:
            let x1 = originX + w * 0.30
            let x2 = originX + w * 0.70
            return [
                [CGPoint(x: x1, y: 0), CGPoint(x: x1, y: h)],
                [CGPoint(x: x2, y: 0), CGPoint(x: x2, y: h)]
            ]

        case .angle:
            let xOuter = mapX(0.88)
            let xTip = mapX(0.12)
            return [[
                CGPoint(x: xOuter, y: 0),
                CGPoint(x: xTip, y: h * 0.5),
                CGPoint(x: xOuter, y: h)
            ]]
        }
    }
}

// MARK: - 内置单线矢量手写字库（数字 / 字母 / 数学算符与希腊字母）

public enum SingleStrokeGlyphLibrary {
    public struct Glyph: Sendable {
        public let advance: CGFloat
        public let strokes: [[CGPoint]]
    }

    public static func strokes(for character: Character) -> Glyph? {
        table[character]
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static let table: [Character: Glyph] = [
        // 数字 0-9
        "0": Glyph(advance: 0.58, strokes: [[p(0.5, 0.05), p(0.22, 0.14), p(0.1, 0.48), p(0.22, 0.86), p(0.5, 0.95), p(0.78, 0.86), p(0.9, 0.48), p(0.78, 0.14), p(0.5, 0.05)]]),
        "1": Glyph(advance: 0.42, strokes: [[p(0.26, 0.24), p(0.54, 0.06), p(0.54, 0.94)], [p(0.26, 0.94), p(0.82, 0.94)]]),
        "2": Glyph(advance: 0.56, strokes: [[p(0.14, 0.25), p(0.28, 0.08), p(0.62, 0.06), p(0.84, 0.22), p(0.8, 0.44), p(0.12, 0.94), p(0.88, 0.94)]]),
        "3": Glyph(advance: 0.56, strokes: [[p(0.16, 0.18), p(0.45, 0.06), p(0.78, 0.16), p(0.76, 0.38), p(0.42, 0.48), p(0.8, 0.58), p(0.84, 0.8), p(0.52, 0.95), p(0.14, 0.84)]]),
        "4": Glyph(advance: 0.58, strokes: [[p(0.66, 0.06), p(0.12, 0.66), p(0.88, 0.66)], [p(0.66, 0.06), p(0.66, 0.94)]]),
        "5": Glyph(advance: 0.56, strokes: [[p(0.82, 0.08), p(0.2, 0.08), p(0.16, 0.44), p(0.56, 0.4), p(0.84, 0.56), p(0.82, 0.82), p(0.5, 0.95), p(0.14, 0.86)]]),
        "6": Glyph(advance: 0.58, strokes: [[p(0.78, 0.12), p(0.46, 0.06), p(0.18, 0.32), p(0.12, 0.68), p(0.32, 0.94), p(0.68, 0.94), p(0.86, 0.72), p(0.74, 0.5), p(0.38, 0.46), p(0.14, 0.62)]]),
        "7": Glyph(advance: 0.56, strokes: [[p(0.14, 0.08), p(0.86, 0.08), p(0.38, 0.94)]]),
        "8": Glyph(advance: 0.58, strokes: [[p(0.5, 0.48), p(0.22, 0.36), p(0.22, 0.16), p(0.5, 0.06), p(0.78, 0.16), p(0.78, 0.36), p(0.5, 0.48), p(0.16, 0.64), p(0.16, 0.84), p(0.5, 0.95), p(0.84, 0.84), p(0.84, 0.64), p(0.5, 0.48)]]),
        "9": Glyph(advance: 0.58, strokes: [[p(0.84, 0.34), p(0.68, 0.52), p(0.32, 0.52), p(0.14, 0.32), p(0.32, 0.08), p(0.68, 0.08), p(0.86, 0.32), p(0.8, 0.68), p(0.54, 0.94), p(0.22, 0.92)]]),

        // 运算符与标点
        "+": Glyph(advance: 0.60, strokes: [[p(0.12, 0.52), p(0.88, 0.52)], [p(0.5, 0.18), p(0.5, 0.86)]]),
        "-": Glyph(advance: 0.56, strokes: [[p(0.14, 0.52), p(0.86, 0.52)]]),
        "−": Glyph(advance: 0.56, strokes: [[p(0.14, 0.52), p(0.86, 0.52)]]),
        "=": Glyph(advance: 0.60, strokes: [[p(0.12, 0.38), p(0.88, 0.38)], [p(0.12, 0.66), p(0.88, 0.66)]]),
        "≠": Glyph(advance: 0.62, strokes: [[p(0.12, 0.38), p(0.88, 0.38)], [p(0.12, 0.66), p(0.88, 0.66)], [p(0.74, 0.16), p(0.26, 0.88)]]),
        "×": Glyph(advance: 0.58, strokes: [[p(0.18, 0.24), p(0.82, 0.80)], [p(0.82, 0.24), p(0.18, 0.80)]]),
        "·": Glyph(advance: 0.34, strokes: [[p(0.46, 0.50), p(0.54, 0.54)]]),
        "÷": Glyph(advance: 0.60, strokes: [[p(0.14, 0.52), p(0.86, 0.52)], [p(0.48, 0.24), p(0.52, 0.28)], [p(0.48, 0.78), p(0.52, 0.82)]]),
        "±": Glyph(advance: 0.60, strokes: [[p(0.14, 0.42), p(0.86, 0.42)], [p(0.5, 0.14), p(0.5, 0.70)], [p(0.14, 0.84), p(0.86, 0.84)]]),
        "∓": Glyph(advance: 0.60, strokes: [[p(0.14, 0.20), p(0.86, 0.20)], [p(0.14, 0.62), p(0.86, 0.62)], [p(0.5, 0.34), p(0.5, 0.90)]]),
        "<": Glyph(advance: 0.56, strokes: [[p(0.82, 0.22), p(0.18, 0.52), p(0.82, 0.82)]]),
        ">": Glyph(advance: 0.56, strokes: [[p(0.18, 0.22), p(0.82, 0.52), p(0.18, 0.82)]]),
        "≪": Glyph(advance: 0.74, strokes: [[p(0.56, 0.22), p(0.14, 0.52), p(0.56, 0.82)], [p(0.88, 0.22), p(0.46, 0.52), p(0.88, 0.82)]]),
        "≫": Glyph(advance: 0.74, strokes: [[p(0.12, 0.22), p(0.54, 0.52), p(0.12, 0.82)], [p(0.44, 0.22), p(0.86, 0.52), p(0.44, 0.82)]]),
        "≤": Glyph(advance: 0.58, strokes: [[p(0.82, 0.16), p(0.18, 0.44), p(0.82, 0.70)], [p(0.18, 0.86), p(0.82, 0.86)]]),
        "≥": Glyph(advance: 0.58, strokes: [[p(0.18, 0.16), p(0.82, 0.44), p(0.18, 0.70)], [p(0.18, 0.86), p(0.82, 0.86)]]),
        "≈": Glyph(advance: 0.62, strokes: [
            [p(0.12, 0.40), p(0.32, 0.28), p(0.68, 0.48), p(0.88, 0.36)],
            [p(0.12, 0.66), p(0.32, 0.54), p(0.68, 0.74), p(0.88, 0.62)]
        ]),
        "(": Glyph(advance: 0.34, strokes: [[p(0.74, 0.04), p(0.34, 0.28), p(0.26, 0.52), p(0.34, 0.76), p(0.74, 0.98)]]),
        ")": Glyph(advance: 0.34, strokes: [[p(0.26, 0.04), p(0.66, 0.28), p(0.74, 0.52), p(0.66, 0.76), p(0.26, 0.98)]]),
        "[": Glyph(advance: 0.34, strokes: [[p(0.76, 0.06), p(0.30, 0.06), p(0.30, 0.96), p(0.76, 0.96)]]),
        "]": Glyph(advance: 0.34, strokes: [[p(0.24, 0.06), p(0.70, 0.06), p(0.70, 0.96), p(0.24, 0.96)]]),
        ".": Glyph(advance: 0.24, strokes: [[p(0.46, 0.88), p(0.54, 0.94)]]),
        ",": Glyph(advance: 0.26, strokes: [[p(0.52, 0.84), p(0.48, 0.94), p(0.32, 1.06)]]),
        "，": Glyph(advance: 0.44, strokes: [[p(0.34, 0.78), p(0.32, 0.88), p(0.20, 0.99)]]),
        "。": Glyph(advance: 0.48, strokes: [[
            p(0.32, 0.73), p(0.21, 0.77), p(0.18, 0.85), p(0.23, 0.93),
            p(0.34, 0.94), p(0.43, 0.87), p(0.41, 0.77), p(0.32, 0.73)
        ]]),
        "、": Glyph(advance: 0.44, strokes: [[p(0.22, 0.76), p(0.40, 0.92)]]),
        ":": Glyph(advance: 0.28, strokes: [[p(0.48, 0.36), p(0.52, 0.40)], [p(0.48, 0.82), p(0.52, 0.86)]]),
        "：": Glyph(advance: 0.44, strokes: [[p(0.35, 0.36), p(0.41, 0.42)], [p(0.35, 0.74), p(0.41, 0.80)]]),
        ";": Glyph(advance: 0.28, strokes: [[p(0.48, 0.36), p(0.52, 0.40)], [p(0.52, 0.80), p(0.36, 1.04)]]),
        "；": Glyph(advance: 0.44, strokes: [[p(0.36, 0.38), p(0.40, 0.42)], [p(0.38, 0.78), p(0.34, 0.88), p(0.22, 1.00)]]),
        "!": Glyph(advance: 0.28, strokes: [[p(0.50, 0.08), p(0.50, 0.68)], [p(0.48, 0.88), p(0.52, 0.94)]]),
        "！": Glyph(advance: 0.42, strokes: [[p(0.44, 0.10), p(0.44, 0.68)], [p(0.42, 0.86), p(0.46, 0.92)]]),
        "?": Glyph(advance: 0.50, strokes: [[p(0.20, 0.24), p(0.48, 0.06), p(0.80, 0.22), p(0.76, 0.42), p(0.50, 0.56), p(0.50, 0.70)], [p(0.48, 0.88), p(0.52, 0.94)]]),
        "？": Glyph(advance: 0.56, strokes: [[p(0.22, 0.24), p(0.48, 0.08), p(0.78, 0.22), p(0.74, 0.42), p(0.50, 0.56), p(0.50, 0.70)], [p(0.48, 0.86), p(0.52, 0.92)]]),
        "（": Glyph(advance: 0.44, strokes: [[p(0.74, 0.06), p(0.40, 0.28), p(0.32, 0.52), p(0.40, 0.76), p(0.74, 0.96)]]),
        "）": Glyph(advance: 0.44, strokes: [[p(0.26, 0.06), p(0.60, 0.28), p(0.68, 0.52), p(0.60, 0.76), p(0.26, 0.96)]]),
        "「": Glyph(advance: 0.46, strokes: [[p(0.76, 0.12), p(0.34, 0.12), p(0.34, 0.54)]]),
        "」": Glyph(advance: 0.46, strokes: [[p(0.66, 0.46), p(0.66, 0.88), p(0.24, 0.88)]]),
        "《": Glyph(advance: 0.56, strokes: [[p(0.62, 0.18), p(0.22, 0.52), p(0.62, 0.86)], [p(0.86, 0.18), p(0.46, 0.52), p(0.86, 0.86)]]),
        "》": Glyph(advance: 0.56, strokes: [[p(0.14, 0.18), p(0.54, 0.52), p(0.14, 0.86)], [p(0.38, 0.18), p(0.78, 0.52), p(0.38, 0.86)]]),
        "【": Glyph(advance: 0.46, strokes: [[p(0.78, 0.08), p(0.32, 0.08), p(0.32, 0.94), p(0.78, 0.94)]]),
        "】": Glyph(advance: 0.46, strokes: [[p(0.22, 0.08), p(0.68, 0.08), p(0.68, 0.94), p(0.22, 0.94)]]),
        "\"": Glyph(advance: 0.34, strokes: [[p(0.30, 0.10), p(0.26, 0.30)], [p(0.70, 0.10), p(0.66, 0.30)]]),
        "'": Glyph(advance: 0.22, strokes: [[p(0.52, 0.10), p(0.44, 0.30)]]),
        "“": Glyph(advance: 0.40, strokes: [[p(0.42, 0.12), p(0.28, 0.24), p(0.30, 0.34)], [p(0.76, 0.12), p(0.62, 0.24), p(0.64, 0.34)]]),
        "”": Glyph(advance: 0.40, strokes: [[p(0.34, 0.12), p(0.36, 0.22), p(0.22, 0.34)], [p(0.68, 0.12), p(0.70, 0.22), p(0.56, 0.34)]]),
        "‘": Glyph(advance: 0.26, strokes: [[p(0.58, 0.12), p(0.42, 0.24), p(0.46, 0.34)]]),
        "’": Glyph(advance: 0.26, strokes: [[p(0.52, 0.12), p(0.54, 0.22), p(0.40, 0.34)]]),
        "—": Glyph(advance: 0.76, strokes: [[p(0.08, 0.52), p(0.92, 0.52)]]),
        "–": Glyph(advance: 0.58, strokes: [[p(0.12, 0.52), p(0.88, 0.52)]]),
        "~": Glyph(advance: 0.60, strokes: [[p(0.10, 0.56), p(0.32, 0.40), p(0.68, 0.64), p(0.90, 0.48)]]),
        "～": Glyph(advance: 0.66, strokes: [[p(0.10, 0.56), p(0.32, 0.40), p(0.68, 0.64), p(0.90, 0.48)]]),
        "…": Glyph(advance: 0.68, strokes: [[p(0.16, 0.56), p(0.20, 0.60)], [p(0.48, 0.56), p(0.52, 0.60)], [p(0.80, 0.56), p(0.84, 0.60)]]),
        "/": Glyph(advance: 0.46, strokes: [[p(0.80, 0.08), p(0.20, 0.94)]]),
        "|": Glyph(advance: 0.28, strokes: [[p(0.50, 0.06), p(0.50, 0.96)]]),
        "\\": Glyph(advance: 0.46, strokes: [[p(0.20, 0.08), p(0.80, 0.94)]]),
        "_": Glyph(advance: 0.56, strokes: [[p(0.08, 0.94), p(0.92, 0.94)]]),
        "{": Glyph(advance: 0.38, strokes: [[p(0.76, 0.06), p(0.48, 0.16), p(0.48, 0.42), p(0.24, 0.52), p(0.48, 0.62), p(0.48, 0.88), p(0.76, 0.96)]]),
        "}": Glyph(advance: 0.38, strokes: [[p(0.24, 0.06), p(0.52, 0.16), p(0.52, 0.42), p(0.76, 0.52), p(0.52, 0.62), p(0.52, 0.88), p(0.24, 0.96)]]),
        "∥": Glyph(advance: 0.48, strokes: [[p(0.34, 0.12), p(0.34, 0.90)], [p(0.66, 0.12), p(0.66, 0.90)]]),
        "≡": Glyph(advance: 0.62, strokes: [[p(0.12, 0.30), p(0.88, 0.30)], [p(0.12, 0.52), p(0.88, 0.52)], [p(0.12, 0.74), p(0.88, 0.74)]]),
        "∼": Glyph(advance: 0.60, strokes: [[p(0.10, 0.56), p(0.32, 0.40), p(0.68, 0.64), p(0.90, 0.48)]]),
        "≅": Glyph(advance: 0.62, strokes: [[p(0.12, 0.30), p(0.34, 0.18), p(0.66, 0.38), p(0.88, 0.26)], [p(0.12, 0.56), p(0.88, 0.56)], [p(0.12, 0.76), p(0.88, 0.76)]]),
        "∴": Glyph(advance: 0.56, strokes: [[p(0.48, 0.26), p(0.52, 0.30)], [p(0.24, 0.74), p(0.28, 0.78)], [p(0.72, 0.74), p(0.76, 0.78)]]),
        "∵": Glyph(advance: 0.56, strokes: [[p(0.24, 0.26), p(0.28, 0.30)], [p(0.72, 0.26), p(0.76, 0.30)], [p(0.48, 0.74), p(0.52, 0.78)]]),
        "∈": Glyph(advance: 0.58, strokes: [[p(0.80, 0.24), p(0.36, 0.24), p(0.16, 0.52), p(0.36, 0.80), p(0.80, 0.80)], [p(0.18, 0.52), p(0.76, 0.52)]]),
        "∉": Glyph(advance: 0.58, strokes: [[p(0.80, 0.24), p(0.36, 0.24), p(0.16, 0.52), p(0.36, 0.80), p(0.80, 0.80)], [p(0.18, 0.52), p(0.76, 0.52)], [p(0.72, 0.14), p(0.28, 0.90)]]),
        "⊂": Glyph(advance: 0.58, strokes: [[p(0.82, 0.26), p(0.38, 0.26), p(0.16, 0.52), p(0.38, 0.78), p(0.82, 0.78)]]),
        "⊆": Glyph(advance: 0.58, strokes: [[p(0.82, 0.20), p(0.38, 0.20), p(0.16, 0.46), p(0.38, 0.70), p(0.82, 0.70)], [p(0.16, 0.86), p(0.82, 0.86)]]),
        "⊃": Glyph(advance: 0.58, strokes: [[p(0.18, 0.26), p(0.62, 0.26), p(0.84, 0.52), p(0.62, 0.78), p(0.18, 0.78)]]),
        "⊇": Glyph(advance: 0.58, strokes: [[p(0.18, 0.20), p(0.62, 0.20), p(0.84, 0.46), p(0.62, 0.70), p(0.18, 0.70)], [p(0.18, 0.86), p(0.84, 0.86)]]),
        "∀": Glyph(advance: 0.62, strokes: [[p(0.12, 0.10), p(0.50, 0.92), p(0.88, 0.10)], [p(0.24, 0.40), p(0.76, 0.40)]]),
        "∃": Glyph(advance: 0.56, strokes: [[p(0.16, 0.12), p(0.82, 0.12), p(0.82, 0.90), p(0.16, 0.90)], [p(0.26, 0.50), p(0.82, 0.50)]]),
        "∧": Glyph(advance: 0.56, strokes: [[p(0.16, 0.82), p(0.50, 0.22), p(0.84, 0.82)]]),
        "∨": Glyph(advance: 0.56, strokes: [[p(0.16, 0.22), p(0.50, 0.82), p(0.84, 0.22)]]),
        "¬": Glyph(advance: 0.58, strokes: [[p(0.12, 0.44), p(0.84, 0.44), p(0.84, 0.76)]]),
        "∏": Glyph(advance: 0.66, strokes: [[p(0.10, 0.12), p(0.90, 0.12)], [p(0.28, 0.12), p(0.28, 0.92)], [p(0.72, 0.12), p(0.72, 0.92)]]),
        "↦": Glyph(advance: 0.78, strokes: [[p(0.14, 0.34), p(0.14, 0.70)], [p(0.14, 0.52), p(0.90, 0.52)], [p(0.68, 0.30), p(0.90, 0.52), p(0.68, 0.74)]]),
        "∝": Glyph(advance: 0.70, strokes: [[p(0.88, 0.32), p(0.62, 0.42), p(0.32, 0.74), p(0.12, 0.52), p(0.32, 0.30), p(0.62, 0.62), p(0.88, 0.72)]]),
        "≃": Glyph(advance: 0.62, strokes: [[p(0.12, 0.40), p(0.34, 0.28), p(0.66, 0.48), p(0.88, 0.36)], [p(0.12, 0.72), p(0.88, 0.72)]]),
        "↑": Glyph(advance: 0.50, strokes: [[p(0.50, 0.92), p(0.50, 0.10)], [p(0.26, 0.34), p(0.50, 0.10), p(0.74, 0.34)]]),
        "↓": Glyph(advance: 0.50, strokes: [[p(0.50, 0.10), p(0.50, 0.92)], [p(0.26, 0.68), p(0.50, 0.92), p(0.74, 0.68)]]),
        "⟨": Glyph(advance: 0.36, strokes: [[p(0.78, 0.08), p(0.24, 0.52), p(0.78, 0.96)]]),
        "⟩": Glyph(advance: 0.36, strokes: [[p(0.22, 0.08), p(0.76, 0.52), p(0.22, 0.96)]]),
        "′": Glyph(advance: 0.22, strokes: [[p(0.64, 0.08), p(0.36, 0.38)]]),
        "□": Glyph(advance: 0.58, strokes: [[p(0.16, 0.20), p(0.84, 0.20), p(0.84, 0.88), p(0.16, 0.88), p(0.16, 0.20)]]),
        "τ": Glyph(advance: 0.52, strokes: [[p(0.14, 0.36), p(0.86, 0.36)], [p(0.52, 0.36), p(0.46, 0.84), p(0.62, 0.94), p(0.76, 0.88)]]),
        "η": Glyph(advance: 0.54, strokes: [[p(0.18, 0.38), p(0.18, 0.92)], [p(0.18, 0.54), p(0.48, 0.36), p(0.76, 0.48), p(0.74, 1.12)]]),
        "ν": Glyph(advance: 0.50, strokes: [[p(0.16, 0.38), p(0.44, 0.92), p(0.84, 0.36)]]),
        "ψ": Glyph(advance: 0.64, strokes: [[p(0.16, 0.36), p(0.22, 0.72), p(0.50, 0.84), p(0.78, 0.72), p(0.84, 0.36)], [p(0.50, 0.14), p(0.50, 1.08)]]),
        "χ": Glyph(advance: 0.56, strokes: [[p(0.18, 0.36), p(0.82, 1.04)], [p(0.82, 0.36), p(0.18, 1.04)]]),
        "Σ": Glyph(advance: 0.62, strokes: [[p(0.84, 0.10), p(0.16, 0.10), p(0.56, 0.52), p(0.16, 0.92), p(0.84, 0.92)]]),
        "Π": Glyph(advance: 0.64, strokes: [[p(0.12, 0.10), p(0.88, 0.10)], [p(0.28, 0.10), p(0.28, 0.92)], [p(0.72, 0.10), p(0.72, 0.92)]]),
        "Ω": Glyph(advance: 0.68, strokes: [[p(0.10, 0.92), p(0.32, 0.92), p(0.18, 0.64), p(0.20, 0.30), p(0.50, 0.10), p(0.80, 0.30), p(0.82, 0.64), p(0.68, 0.92), p(0.90, 0.92)]]),
        "Φ": Glyph(advance: 0.64, strokes: [[p(0.50, 0.08), p(0.50, 0.94)], [p(0.50, 0.24), p(0.20, 0.36), p(0.18, 0.66), p(0.50, 0.78), p(0.82, 0.66), p(0.80, 0.36), p(0.50, 0.24)]]),
        "Ψ": Glyph(advance: 0.66, strokes: [[p(0.50, 0.08), p(0.50, 0.94)], [p(0.16, 0.22), p(0.20, 0.56), p(0.50, 0.70), p(0.80, 0.56), p(0.84, 0.22)]]),
        "Λ": Glyph(advance: 0.62, strokes: [[p(0.12, 0.92), p(0.50, 0.08), p(0.88, 0.92)]]),
        "Θ": Glyph(advance: 0.64, strokes: [[p(0.50, 0.08), p(0.18, 0.24), p(0.14, 0.76), p(0.50, 0.94), p(0.86, 0.76), p(0.82, 0.24), p(0.50, 0.08)], [p(0.28, 0.50), p(0.72, 0.50)]]),
        "Γ": Glyph(advance: 0.54, strokes: [[p(0.82, 0.10), p(0.22, 0.10), p(0.22, 0.92)]]),
        "∪": Glyph(advance: 0.58, strokes: [[p(0.18, 0.20), p(0.18, 0.68), p(0.36, 0.86), p(0.64, 0.86), p(0.82, 0.68), p(0.82, 0.20)]]),
        "∩": Glyph(advance: 0.58, strokes: [[p(0.18, 0.86), p(0.18, 0.38), p(0.36, 0.20), p(0.64, 0.20), p(0.82, 0.38), p(0.82, 0.86)]]),
        "∅": Glyph(advance: 0.58, strokes: [[p(0.50, 0.18), p(0.22, 0.30), p(0.16, 0.52), p(0.24, 0.76), p(0.50, 0.86), p(0.76, 0.76), p(0.84, 0.52), p(0.78, 0.30), p(0.50, 0.18)], [p(0.80, 0.14), p(0.20, 0.90)]]),
        "∑": Glyph(advance: 0.64, strokes: [[p(0.84, 0.10), p(0.16, 0.10), p(0.56, 0.52), p(0.16, 0.94), p(0.84, 0.94)]]),
        "∫": Glyph(advance: 0.44, strokes: [[p(0.78, 0.08), p(0.60, 0.04), p(0.52, 0.22), p(0.46, 0.84), p(0.36, 0.98), p(0.18, 0.94)]]),
        "λ": Glyph(advance: 0.58, strokes: [[p(0.20, 0.12), p(0.46, 0.46), p(0.84, 0.92)], [p(0.50, 0.50), p(0.16, 0.92)]]),
        "ω": Glyph(advance: 0.68, strokes: [[p(0.24, 0.36), p(0.12, 0.64), p(0.24, 0.90), p(0.44, 0.84), p(0.50, 0.54), p(0.56, 0.84), p(0.76, 0.90), p(0.88, 0.64), p(0.76, 0.36)]]),
        "φ": Glyph(advance: 0.58, strokes: [[p(0.50, 0.26), p(0.20, 0.42), p(0.20, 0.74), p(0.50, 0.88), p(0.80, 0.74), p(0.80, 0.42), p(0.50, 0.26)], [p(0.56, 0.08), p(0.44, 1.06)]]),
        "μ": Glyph(advance: 0.58, strokes: [[p(0.18, 1.12), p(0.24, 0.38)], [p(0.24, 0.72), p(0.46, 0.92), p(0.74, 0.74)], [p(0.76, 0.38), p(0.78, 0.92), p(0.90, 0.92)]]),
        "σ": Glyph(advance: 0.60, strokes: [[p(0.88, 0.36), p(0.46, 0.36), p(0.18, 0.52), p(0.20, 0.80), p(0.46, 0.92), p(0.74, 0.78), p(0.72, 0.50), p(0.50, 0.36)]]),
        "°": Glyph(advance: 0.36, strokes: [[p(0.5, 0.08), p(0.28, 0.18), p(0.36, 0.34), p(0.64, 0.34), p(0.72, 0.18), p(0.5, 0.08)]]),
        "%": Glyph(advance: 0.72, strokes: [
            [p(0.82, 0.12), p(0.18, 0.90)],
            [p(0.28, 0.14), p(0.14, 0.24), p(0.28, 0.34), p(0.42, 0.24), p(0.28, 0.14)],
            [p(0.72, 0.68), p(0.58, 0.78), p(0.72, 0.88), p(0.86, 0.78), p(0.72, 0.68)]
        ]),
        "→": Glyph(advance: 0.74, strokes: [[p(0.08, 0.52), p(0.90, 0.52)], [p(0.68, 0.30), p(0.90, 0.52), p(0.68, 0.74)]]),
        "←": Glyph(advance: 0.74, strokes: [[p(0.92, 0.52), p(0.10, 0.52)], [p(0.32, 0.30), p(0.10, 0.52), p(0.32, 0.74)]]),
        "↔": Glyph(advance: 0.80, strokes: [[p(0.12, 0.52), p(0.88, 0.52)], [p(0.30, 0.30), p(0.10, 0.52), p(0.30, 0.74)], [p(0.70, 0.30), p(0.90, 0.52), p(0.70, 0.74)]]),
        "⇒": Glyph(advance: 0.80, strokes: [[p(0.10, 0.42), p(0.76, 0.42)], [p(0.10, 0.62), p(0.76, 0.62)], [p(0.64, 0.24), p(0.90, 0.52), p(0.64, 0.80)]]),
        "⇐": Glyph(advance: 0.80, strokes: [[p(0.24, 0.42), p(0.90, 0.42)], [p(0.24, 0.62), p(0.90, 0.62)], [p(0.36, 0.24), p(0.10, 0.52), p(0.36, 0.80)]]),
        "⇔": Glyph(advance: 0.82, strokes: [
            [p(0.22, 0.42), p(0.78, 0.42)], [p(0.22, 0.62), p(0.78, 0.62)],
            [p(0.34, 0.24), p(0.10, 0.52), p(0.34, 0.80)],
            [p(0.66, 0.24), p(0.90, 0.52), p(0.66, 0.80)]
        ]),
        "∂": Glyph(advance: 0.56, strokes: [[p(0.26, 0.20), p(0.56, 0.08), p(0.82, 0.28), p(0.78, 0.68), p(0.52, 0.94), p(0.20, 0.84), p(0.20, 0.56), p(0.50, 0.44), p(0.78, 0.56)]]),
        "∇": Glyph(advance: 0.66, strokes: [[p(0.10, 0.14), p(0.90, 0.14), p(0.50, 0.92), p(0.10, 0.14)]]),
        "κ": Glyph(advance: 0.54, strokes: [[p(0.22, 0.36), p(0.18, 0.94)], [p(0.82, 0.38), p(0.24, 0.64), p(0.84, 0.92)]]),
        "δ": Glyph(advance: 0.54, strokes: [[p(0.72, 0.14), p(0.42, 0.08), p(0.30, 0.22), p(0.68, 0.48), p(0.76, 0.74), p(0.48, 0.94), p(0.18, 0.80), p(0.24, 0.52), p(0.56, 0.44)]]),
        "ε": Glyph(advance: 0.50, strokes: [[p(0.78, 0.38), p(0.44, 0.34), p(0.20, 0.48), p(0.36, 0.62), p(0.66, 0.62)], [p(0.36, 0.62), p(0.18, 0.78), p(0.44, 0.94), p(0.80, 0.88)]]),
        "ρ": Glyph(advance: 0.54, strokes: [[p(0.20, 1.12), p(0.26, 0.50), p(0.52, 0.34), p(0.82, 0.48), p(0.78, 0.78), p(0.48, 0.92), p(0.24, 0.78)]]),
        "∠": Glyph(advance: 0.64, strokes: [[p(0.80, 0.18), p(0.14, 0.86), p(0.88, 0.86)]]),
        "⊥": Glyph(advance: 0.60, strokes: [[p(0.50, 0.14), p(0.50, 0.88)], [p(0.12, 0.88), p(0.88, 0.88)]]),
        "△": Glyph(advance: 0.68, strokes: [[p(0.50, 0.12), p(0.10, 0.90), p(0.90, 0.90), p(0.50, 0.12)]]),

        // 希腊字母
        "π": Glyph(advance: 0.62, strokes: [[p(0.10, 0.34), p(0.90, 0.32)], [p(0.32, 0.34), p(0.28, 0.92)], [p(0.68, 0.34), p(0.72, 0.88), p(0.84, 0.92)]]),
        "θ": Glyph(advance: 0.54, strokes: [[p(0.5, 0.08), p(0.2, 0.24), p(0.16, 0.74), p(0.5, 0.94), p(0.84, 0.74), p(0.8, 0.24), p(0.5, 0.08)], [p(0.18, 0.50), p(0.82, 0.50)]]),
        "α": Glyph(advance: 0.60, strokes: [[p(0.86, 0.32), p(0.66, 0.74), p(0.40, 0.92), p(0.16, 0.76), p(0.18, 0.44), p(0.44, 0.30), p(0.70, 0.56), p(0.86, 0.90)]]),
        "β": Glyph(advance: 0.54, strokes: [[p(0.22, 1.04), p(0.26, 0.12), p(0.58, 0.06), p(0.78, 0.22), p(0.64, 0.42), p(0.36, 0.46), p(0.76, 0.58), p(0.80, 0.80), p(0.46, 0.92), p(0.24, 0.84)]]),
        "γ": Glyph(advance: 0.56, strokes: [[p(0.14, 0.32), p(0.48, 0.82), p(0.52, 1.08)], [p(0.84, 0.32), p(0.48, 0.82)]]),
        "Δ": Glyph(advance: 0.66, strokes: [[p(0.50, 0.08), p(0.10, 0.92), p(0.90, 0.92), p(0.50, 0.08)]]),
        "∞": Glyph(advance: 0.78, strokes: [[p(0.50, 0.52), p(0.28, 0.30), p(0.10, 0.52), p(0.28, 0.74), p(0.50, 0.52), p(0.72, 0.30), p(0.90, 0.52), p(0.72, 0.74), p(0.50, 0.52)]]),

        // 大写英文字母 A-Z
        "A": Glyph(advance: 0.64, strokes: [[p(0.10, 0.94), p(0.50, 0.06), p(0.90, 0.94)], [p(0.24, 0.64), p(0.76, 0.64)]]),
        "B": Glyph(advance: 0.60, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.18, 0.06), p(0.64, 0.06), p(0.80, 0.22), p(0.66, 0.46), p(0.18, 0.48), p(0.70, 0.52), p(0.86, 0.72), p(0.68, 0.94), p(0.18, 0.94)]]),
        "C": Glyph(advance: 0.60, strokes: [[p(0.84, 0.20), p(0.58, 0.06), p(0.24, 0.18), p(0.12, 0.50), p(0.24, 0.82), p(0.58, 0.94), p(0.84, 0.80)]]),
        "D": Glyph(advance: 0.62, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.18, 0.06), p(0.56, 0.08), p(0.84, 0.28), p(0.86, 0.68), p(0.58, 0.92), p(0.18, 0.94)]]),
        "E": Glyph(advance: 0.56, strokes: [[p(0.82, 0.08), p(0.18, 0.08), p(0.18, 0.92), p(0.84, 0.92)], [p(0.18, 0.48), p(0.72, 0.48)]]),
        "F": Glyph(advance: 0.54, strokes: [[p(0.82, 0.08), p(0.18, 0.08), p(0.18, 0.94)], [p(0.18, 0.48), p(0.72, 0.48)]]),
        "G": Glyph(advance: 0.64, strokes: [[p(0.82, 0.20), p(0.54, 0.06), p(0.22, 0.20), p(0.12, 0.52), p(0.24, 0.84), p(0.58, 0.94), p(0.84, 0.78), p(0.84, 0.54), p(0.54, 0.54)]]),
        "H": Glyph(advance: 0.62, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.82, 0.06), p(0.82, 0.94)], [p(0.18, 0.48), p(0.82, 0.48)]]),
        "I": Glyph(advance: 0.38, strokes: [[p(0.22, 0.08), p(0.78, 0.08)], [p(0.50, 0.08), p(0.50, 0.92)], [p(0.22, 0.92), p(0.78, 0.92)]]),
        "J": Glyph(advance: 0.52, strokes: [[p(0.74, 0.08), p(0.74, 0.72), p(0.56, 0.94), p(0.24, 0.88), p(0.16, 0.72)]]),
        "K": Glyph(advance: 0.60, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.84, 0.08), p(0.20, 0.54), p(0.86, 0.94)]]),
        "L": Glyph(advance: 0.54, strokes: [[p(0.20, 0.06), p(0.20, 0.92), p(0.84, 0.92)]]),
        "M": Glyph(advance: 0.74, strokes: [[p(0.12, 0.94), p(0.16, 0.08), p(0.50, 0.62), p(0.84, 0.08), p(0.88, 0.94)]]),
        "N": Glyph(advance: 0.64, strokes: [[p(0.16, 0.94), p(0.16, 0.08), p(0.84, 0.92), p(0.84, 0.06)]]),
        "O": Glyph(advance: 0.64, strokes: [[p(0.50, 0.06), p(0.18, 0.22), p(0.12, 0.50), p(0.20, 0.80), p(0.50, 0.94), p(0.80, 0.80), p(0.88, 0.50), p(0.82, 0.22), p(0.50, 0.06)]]),
        "P": Glyph(advance: 0.58, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.18, 0.08), p(0.66, 0.08), p(0.84, 0.24), p(0.80, 0.44), p(0.60, 0.54), p(0.18, 0.54)]]),
        "Q": Glyph(advance: 0.66, strokes: [[p(0.50, 0.06), p(0.18, 0.22), p(0.12, 0.50), p(0.20, 0.80), p(0.50, 0.94), p(0.80, 0.80), p(0.88, 0.50), p(0.82, 0.22), p(0.50, 0.06)], [p(0.58, 0.68), p(0.90, 0.98)]]),
        "R": Glyph(advance: 0.60, strokes: [[p(0.18, 0.06), p(0.18, 0.94)], [p(0.18, 0.08), p(0.66, 0.08), p(0.84, 0.24), p(0.76, 0.46), p(0.18, 0.52)], [p(0.52, 0.50), p(0.86, 0.94)]]),
        "S": Glyph(advance: 0.58, strokes: [[p(0.80, 0.18), p(0.54, 0.06), p(0.22, 0.16), p(0.20, 0.36), p(0.54, 0.50), p(0.84, 0.66), p(0.80, 0.86), p(0.48, 0.95), p(0.16, 0.84)]]),
        "T": Glyph(advance: 0.58, strokes: [[p(0.10, 0.08), p(0.90, 0.08)], [p(0.50, 0.08), p(0.50, 0.94)]]),
        "U": Glyph(advance: 0.62, strokes: [[p(0.16, 0.08), p(0.16, 0.72), p(0.36, 0.94), p(0.64, 0.94), p(0.84, 0.72), p(0.84, 0.08)]]),
        "V": Glyph(advance: 0.62, strokes: [[p(0.12, 0.08), p(0.50, 0.94), p(0.88, 0.08)]]),
        "W": Glyph(advance: 0.78, strokes: [[p(0.08, 0.08), p(0.28, 0.94), p(0.50, 0.40), p(0.72, 0.94), p(0.92, 0.08)]]),
        "X": Glyph(advance: 0.60, strokes: [[p(0.14, 0.08), p(0.86, 0.94)], [p(0.86, 0.08), p(0.14, 0.94)]]),
        "Y": Glyph(advance: 0.60, strokes: [[p(0.12, 0.08), p(0.50, 0.50), p(0.88, 0.08)], [p(0.50, 0.50), p(0.50, 0.94)]]),
        "Z": Glyph(advance: 0.58, strokes: [[p(0.14, 0.08), p(0.86, 0.08), p(0.14, 0.92), p(0.86, 0.92)]]),

        // 小写英文字母 a-z（手写数学体风格）
        "a": Glyph(advance: 0.52, strokes: [[p(0.76, 0.42), p(0.48, 0.34), p(0.18, 0.50), p(0.16, 0.78), p(0.42, 0.94), p(0.74, 0.76), p(0.76, 0.36), p(0.78, 0.92), p(0.90, 0.92)]]),
        "b": Glyph(advance: 0.54, strokes: [[p(0.20, 0.04), p(0.20, 0.94)], [p(0.20, 0.52), p(0.52, 0.36), p(0.82, 0.54), p(0.80, 0.82), p(0.48, 0.94), p(0.20, 0.80)]]),
        "c": Glyph(advance: 0.48, strokes: [[p(0.80, 0.44), p(0.50, 0.34), p(0.20, 0.52), p(0.20, 0.78), p(0.50, 0.94), p(0.82, 0.82)]]),
        "d": Glyph(advance: 0.54, strokes: [[p(0.78, 0.50), p(0.48, 0.36), p(0.18, 0.54), p(0.20, 0.82), p(0.50, 0.94), p(0.78, 0.76)], [p(0.78, 0.04), p(0.78, 0.94)]]),
        "e": Glyph(advance: 0.50, strokes: [[p(0.18, 0.62), p(0.82, 0.60), p(0.76, 0.40), p(0.46, 0.34), p(0.18, 0.54), p(0.22, 0.82), p(0.54, 0.94), p(0.82, 0.84)]]),
        "f": Glyph(advance: 0.42, strokes: [[p(0.78, 0.14), p(0.54, 0.04), p(0.38, 0.22), p(0.36, 1.06)], [p(0.14, 0.44), p(0.74, 0.44)]]),
        "g": Glyph(advance: 0.54, strokes: [[p(0.78, 0.44), p(0.48, 0.34), p(0.18, 0.52), p(0.22, 0.80), p(0.52, 0.88), p(0.78, 0.68), p(0.78, 0.36), p(0.76, 1.02), p(0.50, 1.16), p(0.20, 1.08)]]),
        "h": Glyph(advance: 0.54, strokes: [[p(0.20, 0.04), p(0.20, 0.94)], [p(0.20, 0.56), p(0.48, 0.36), p(0.76, 0.48), p(0.78, 0.94)]]),
        "i": Glyph(advance: 0.28, strokes: [[p(0.50, 0.38), p(0.50, 0.94)], [p(0.48, 0.16), p(0.52, 0.20)]]),
        "j": Glyph(advance: 0.32, strokes: [[p(0.58, 0.38), p(0.58, 1.04), p(0.38, 1.16), p(0.18, 1.06)], [p(0.56, 0.16), p(0.60, 0.20)]]),
        "k": Glyph(advance: 0.52, strokes: [[p(0.20, 0.04), p(0.20, 0.94)], [p(0.78, 0.36), p(0.22, 0.66), p(0.82, 0.94)]]),
        "l": Glyph(advance: 0.28, strokes: [[p(0.48, 0.04), p(0.48, 0.88), p(0.64, 0.94)]]),
        "m": Glyph(advance: 0.74, strokes: [[p(0.12, 0.38), p(0.12, 0.94)], [p(0.12, 0.52), p(0.32, 0.36), p(0.50, 0.50), p(0.50, 0.94)], [p(0.50, 0.52), p(0.70, 0.36), p(0.88, 0.50), p(0.88, 0.94)]]),
        "n": Glyph(advance: 0.54, strokes: [[p(0.18, 0.38), p(0.18, 0.94)], [p(0.18, 0.54), p(0.48, 0.36), p(0.78, 0.50), p(0.80, 0.94)]]),
        "o": Glyph(advance: 0.52, strokes: [[p(0.50, 0.36), p(0.20, 0.48), p(0.16, 0.74), p(0.46, 0.94), p(0.78, 0.80), p(0.82, 0.52), p(0.50, 0.36)]]),
        "p": Glyph(advance: 0.54, strokes: [[p(0.20, 0.36), p(0.20, 1.14)], [p(0.20, 0.50), p(0.52, 0.36), p(0.82, 0.54), p(0.78, 0.82), p(0.48, 0.92), p(0.20, 0.78)]]),
        "q": Glyph(advance: 0.54, strokes: [[p(0.78, 0.48), p(0.48, 0.36), p(0.18, 0.54), p(0.22, 0.82), p(0.50, 0.92), p(0.78, 0.76)], [p(0.78, 0.36), p(0.78, 1.14)]]),
        "r": Glyph(advance: 0.42, strokes: [[p(0.24, 0.38), p(0.24, 0.94)], [p(0.24, 0.54), p(0.52, 0.36), p(0.80, 0.40)]]),
        "s": Glyph(advance: 0.48, strokes: [[p(0.76, 0.42), p(0.46, 0.34), p(0.20, 0.46), p(0.26, 0.60), p(0.74, 0.70), p(0.78, 0.84), p(0.46, 0.94), p(0.18, 0.86)]]),
        "t": Glyph(advance: 0.40, strokes: [[p(0.44, 0.14), p(0.44, 0.86), p(0.62, 0.94), p(0.78, 0.88)], [p(0.18, 0.40), p(0.74, 0.40)]]),
        "u": Glyph(advance: 0.54, strokes: [[p(0.18, 0.38), p(0.18, 0.78), p(0.44, 0.94), p(0.76, 0.74)], [p(0.78, 0.38), p(0.78, 0.94)]]),
        "v": Glyph(advance: 0.50, strokes: [[p(0.16, 0.38), p(0.50, 0.94), p(0.84, 0.38)]]),
        "w": Glyph(advance: 0.72, strokes: [[p(0.10, 0.38), p(0.30, 0.94), p(0.50, 0.56), p(0.70, 0.94), p(0.90, 0.38)]]),
        "x": Glyph(advance: 0.52, strokes: [[p(0.18, 0.38), p(0.82, 0.94)], [p(0.82, 0.38), p(0.18, 0.94)]]),
        "y": Glyph(advance: 0.52, strokes: [[p(0.18, 0.38), p(0.50, 0.88)], [p(0.82, 0.38), p(0.40, 1.14), p(0.20, 1.16)]]),
        "z": Glyph(advance: 0.50, strokes: [[p(0.18, 0.38), p(0.82, 0.38), p(0.18, 0.92), p(0.84, 0.92)]])
    ]
}

// MARK: - 隐式圆锥曲线方程识别器（兼容模型把双曲线/椭圆/抛物线/圆方程直接写入 draw_axes_plot.curves）

public enum ImplicitConicParser {
    /// 尝试把隐式标准圆锥曲线方程（如 `x^2/4 - y^2/9 = 1`、`x^2/a^2 - y^2/b^2 = 1`、`y^2 = 4x`、`x^2 + y^2 = 9`）
    /// 转换为参数化 `PlotConicSpec`，彻底解决单值函数求值器无法绘制左右支双曲线/封闭椭圆的问题。
    public static func parse(
        curve: PlotCurveSpec,
        xSpan: Double,
        ySpan: Double
    ) -> PlotConicSpec? {
        var s = curve.expr
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\\left", with: "")
            .replacingOccurrences(of: "\\right", with: "")
        // 转换常见 LaTeX \frac{x^2}{4} -> x^2/4
        if let fracRegex = try? NSRegularExpression(pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#) {
            let nsRange = NSRange(s.startIndex..., in: s)
            s = fracRegex.stringByReplacingMatches(in: s, range: nsRange, withTemplate: "($1)/($2)")
        }
        s = s.replacingOccurrences(of: "(x^2)", with: "x^2")
            .replacingOccurrences(of: "(y^2)", with: "y^2")
            .lowercased()

        let defaultA = max(1.2, xSpan * 0.16)
        let defaultB = max(1.0, ySpan * 0.15)
        let defaultEllA = max(1.6, xSpan * 0.34)
        let defaultEllB = max(1.2, ySpan * 0.24)

        func parseDenomSqrt(_ raw: String, fallback: Double) -> Double {
            let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            if clean.isEmpty { return 1.0 }
            if let num = Double(clean), num > 0 { return sqrt(num) }
            // 支持 "2^2" / "3^2"
            if clean.hasSuffix("^2"), let base = Double(String(clean.dropLast(2))), base > 0 {
                return base
            }
            return fallback
        }

        // 1) 左右支双曲线：x^2/A - y^2/B = C（含 x^2/a^2 - y^2/b^2 = 1、x^2 - y^2 = 4）
        if let rx = try? NSRegularExpression(pattern: #"^x\^2(?:/\(?([0-9a-z.^]+)\)?)?-y\^2(?:/\(?([0-9a-z.^]+)\)?)?=([0-9.]+)$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let rhs = matchString(s, m, 3).flatMap(Double.init) ?? 1.0
            guard rhs > 0 else { return nil }
            let scale = sqrt(rhs)
            let d1 = matchString(s, m, 1)
            let d2 = matchString(s, m, 2)
            let a = (d1 != nil ? parseDenomSqrt(d1!, fallback: defaultA) : 1.0) * scale
            let b = (d2 != nil ? parseDenomSqrt(d2!, fallback: defaultB) : 1.0) * scale
            return PlotConicSpec(
                kind: .hyperbola,
                a: a,
                b: b,
                showAsymptotes: true,
                colorHex: curve.colorHex,
                dashed: curve.dashed,
                label: curve.label
            )
        }

        // 2) 上下支双曲线：y^2/A - x^2/B = C
        if let rx = try? NSRegularExpression(pattern: #"^y\^2(?:/\(?([0-9a-z.^]+)\)?)?-x\^2(?:/\(?([0-9a-z.^]+)\)?)?=([0-9.]+)$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let rhs = matchString(s, m, 3).flatMap(Double.init) ?? 1.0
            guard rhs > 0 else { return nil }
            let scale = sqrt(rhs)
            let d1 = matchString(s, m, 1)
            let d2 = matchString(s, m, 2)
            let a = (d1 != nil ? parseDenomSqrt(d1!, fallback: defaultB) : 1.0) * scale
            let b = (d2 != nil ? parseDenomSqrt(d2!, fallback: defaultA) : 1.0) * scale
            return PlotConicSpec(
                kind: .hyperbolaVertical,
                a: a,
                b: b,
                showAsymptotes: true,
                colorHex: curve.colorHex,
                dashed: curve.dashed,
                label: curve.label
            )
        }

        // 3) 椭圆 / 圆：x^2/A + y^2/B = C（含 x^2 + y^2 = 9、x^2/a^2 + y^2/b^2 = 1）
        if let rx = try? NSRegularExpression(pattern: #"^x\^2(?:/\(?([0-9a-z.^]+)\)?)?\+y\^2(?:/\(?([0-9a-z.^]+)\)?)?=([0-9a-z.^]+)$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let rhsStr = matchString(s, m, 3) ?? "1"
            let scale = parseDenomSqrt(rhsStr, fallback: min(defaultEllA, defaultEllB))
            let d1 = matchString(s, m, 1)
            let d2 = matchString(s, m, 2)
            let a = (d1 != nil ? parseDenomSqrt(d1!, fallback: defaultEllA) : 1.0) * scale
            let b = (d2 != nil ? parseDenomSqrt(d2!, fallback: defaultEllB) : 1.0) * scale
            let isCircle = d1 == nil && d2 == nil
            return PlotConicSpec(
                kind: isCircle ? .circle : .ellipse,
                a: a,
                b: isCircle ? a : b,
                showAsymptotes: false,
                colorHex: curve.colorHex,
                dashed: curve.dashed,
                label: curve.label
            )
        }

        // 4) 水平抛物线：y^2 = 4x / y^2 = -4x / y^2 = 2px
        if let rx = try? NSRegularExpression(pattern: #"^y\^2=([+-]?)([0-9.]*)\*?p?\*?x$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let sign = matchString(s, m, 1) ?? ""
            let coeffStr = matchString(s, m, 2) ?? ""
            let twoP: Double = {
                if let c = Double(coeffStr), c > 0 { return c }
                return max(1.6, xSpan * 0.25)
            }()
            return PlotConicSpec(
                kind: .parabola,
                orientation: sign == "-" ? "left" : "right",
                p: twoP * 0.5,
                showAsymptotes: false,
                colorHex: curve.colorHex,
                dashed: curve.dashed,
                label: curve.label
            )
        }

        // 5) 竖直抛物线：x^2 = 4y / x^2 = -4y / x^2 = 2py
        if let rx = try? NSRegularExpression(pattern: #"^x\^2=([+-]?)([0-9.]*)\*?p?\*?y$"#),
           let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            let sign = matchString(s, m, 1) ?? ""
            let coeffStr = matchString(s, m, 2) ?? ""
            let twoP: Double = {
                if let c = Double(coeffStr), c > 0 { return c }
                return max(1.6, ySpan * 0.25)
            }()
            return PlotConicSpec(
                kind: .parabola,
                orientation: sign == "-" ? "down" : "up",
                p: twoP * 0.5,
                showAsymptotes: false,
                colorHex: curve.colorHex,
                dashed: curve.dashed,
                label: curve.label
            )
        }

        return nil
    }

    private static func matchString(_ s: String, _ match: NSTextCheckingResult, _ idx: Int) -> String? {
        guard idx < match.numberOfRanges else { return nil }
        let r = match.range(at: idx)
        guard r.location != NSNotFound, let range = Range(r, in: s) else { return nil }
        return String(s[range])
    }
}

// MARK: - 安全纯 Swift 函数表达式求值器（用于 draw_axes_plot 原生笔迹函数绘图）

public enum MathCurveEvaluator {
    public static func evaluate(_ rawExpression: String, x: Double) -> Double? {
        var expr = rawExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        if let eqIdx = expr.firstIndex(of: "=") {
            expr = String(expr[expr.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !expr.isEmpty else { return nil }
        var parser = ExprParser(input: expr, x: x)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else { return nil }
        return value
    }

    private struct ExprParser {
        let chars: [Character]
        var pos = 0
        let x: Double

        init(input: String, x: Double) {
            self.chars = Array(input.replacingOccurrences(of: " ", with: ""))
            self.x = x
        }

        var isAtEnd: Bool { pos >= chars.count }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while pos < chars.count {
                let c = chars[pos]
                if c == "+" {
                    pos += 1
                    guard let rhs = parseTerm() else { return nil }
                    lhs += rhs
                } else if c == "-" {
                    pos += 1
                    guard let rhs = parseTerm() else { return nil }
                    lhs -= rhs
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while pos < chars.count {
                let c = chars[pos]
                if c == "*" || c == "·" {
                    pos += 1
                    guard let rhs = parsePower() else { return nil }
                    lhs *= rhs
                } else if c == "/" {
                    pos += 1
                    guard let rhs = parsePower(), abs(rhs) > 1e-12 else { return nil }
                    lhs /= rhs
                } else if c == "(" || c.isLetter {
                    // 隐式乘法：2x、3(x+1)、xsin(x)
                    guard let rhs = parsePower() else { return nil }
                    lhs *= rhs
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if pos < chars.count && chars[pos] == "^" {
                pos += 1
                guard let exp = parsePower() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if pos < chars.count && chars[pos] == "+" {
                pos += 1
                return parseUnary()
            }
            if pos < chars.count && chars[pos] == "-" {
                pos += 1
                return parseUnary().map { -$0 }
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard pos < chars.count else { return nil }
            let c = chars[pos]
            if c == "(" {
                pos += 1
                guard let inner = parseExpression(), pos < chars.count, chars[pos] == ")" else { return nil }
                pos += 1
                return inner
            }
            if c.isNumber || c == "." {
                let start = pos
                while pos < chars.count, chars[pos].isNumber || chars[pos] == "." {
                    pos += 1
                }
                return Double(String(chars[start..<pos]))
            }
            if c.isLetter {
                let start = pos
                while pos < chars.count, chars[pos].isLetter {
                    pos += 1
                }
                let word = String(chars[start..<pos]).lowercased()
                if word == "x" { return x }
                if word == "pi" { return .pi }
                if word == "e" { return M_E }
                guard let arg = parsePrimary() else { return nil }
                switch word {
                case "sin": return sin(arg)
                case "cos": return cos(arg)
                case "tan": return tan(arg)
                case "abs": return abs(arg)
                case "sqrt": return arg >= 0 ? sqrt(arg) : nil
                case "ln": return arg > 0 ? log(arg) : nil
                case "log": return arg > 0 ? log10(arg) : nil
                case "exp": return exp(arg)
                default: return nil
                }
            }
            return nil
        }
    }
}

// MARK: - 页面可见 DOM / 文本锚点精准匹配与几何贴合解析器（根治圈出公式/文字偏位与 avoidRects 误踢）

public enum PageLandmarkResolver {
    public struct MatchResult: Equatable, Sendable {
        public var landmark: RealtimePageLandmark
        public var score: Double
        public var isExactID: Bool

        public init(landmark: RealtimePageLandmark, score: Double, isExactID: Bool) {
            self.landmark = landmark
            self.score = score
            self.isExactID = isExactID
        }
    }

    /// 估算 `DrawShapeCommand` 在未贴合锚点前的原始视口包围盒（用于计算空间邻近度）。
    public static func estimateRawShapeRect(_ cmd: DrawShapeCommand, in viewport: CGRect) -> CGRect? {
        switch cmd.kind {
        case .circle:
            guard let center = cmd.center?.toPoint(in: viewport) else {
                let pts = cmd.points.map { $0.toPoint(in: viewport) }
                guard pts.count >= 2 else { return nil }
                let r = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
                return CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2)
            }
            let r = max(8, CGFloat(cmd.radius ?? 0.06) * min(viewport.width, viewport.height))
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        case .ellipse:
            guard let center = cmd.center?.toPoint(in: viewport) ?? cmd.points.first?.toPoint(in: viewport) else {
                return nil
            }
            let rx = max(8, CGFloat(cmd.rx ?? cmd.radius ?? 0.08) * viewport.width)
            let ry = max(8, CGFloat(cmd.ry ?? cmd.radius ?? 0.05) * viewport.height)
            return CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)

        case .rect, .line, .arrow, .polygon, .angle:
            let pts = cmd.points.map { $0.toPoint(in: viewport) }
            guard !pts.isEmpty else { return nil }
            var minX = pts[0].x, maxX = pts[0].x, minY = pts[0].y, maxY = pts[0].y
            for p in pts.dropFirst() {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: max(4, maxX - minX), height: max(4, maxY - minY))

        case .arc:
            guard let center = cmd.center?.toPoint(in: viewport) else { return nil }
            let r = max(8, CGFloat(cmd.radius ?? 0.06) * min(viewport.width, viewport.height))
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        }
    }

    /// 估算 `DrawPolylineCommand` 的原始视口包围盒。
    public static func estimateRawPolylineRect(_ cmd: DrawPolylineCommand, in viewport: CGRect) -> CGRect? {
        guard cmd.points.count >= 2 else { return nil }
        let pts = cmd.points.map { $0.toPoint(in: viewport) }
        var minX = pts[0].x, maxX = pts[0].x, minY = pts[0].y, maxY = pts[0].y
        for p in pts.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(4, maxX - minX), height: max(4, maxY - minY))
    }

    /// 综合显式 `targetLandmarkID`、`targetText`、用户语音口述数学语义与模型估算坐标邻近度，匹配目标页面锚点。
    /// 低置信场景（如用户仅说「把左上角这里圈一下」且附近无匹配锚点）严格返回 `nil`，绝不跨屏误吸。
    public static func matchTargetLandmark(
        targetLandmarkID: String?,
        targetText: String?,
        utterance: String?,
        proposedRectInViewport: CGRect?,
        viewportBounds: CGRect,
        landmarks: [RealtimePageLandmark],
        allowProximityOnlySnap: Bool = false
    ) -> MatchResult? {
        guard !landmarks.isEmpty else { return nil }

        // 1) 显式 target_landmark_id 精确命中 -> 0 像素误差直连真实 DOM 外框
        if let rawID = targetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
            let cleaned = rawID.trimmingCharacters(in: CharacterSet(charactersIn: "#[]() ")).lowercased()
            if let exact = landmarks.first(where: { $0.id.lowercased() == cleaned }) {
                return MatchResult(landmark: exact, score: 1000.0, isExactID: true)
            }
            let digitsOnly = cleaned.hasPrefix("l") ? String(cleaned.dropFirst()) : cleaned
            if !digitsOnly.isEmpty,
               let byNum = landmarks.first(where: { $0.id.lowercased() == "l\(digitsOnly)" }) {
                return MatchResult(landmark: byNum, score: 980.0, isExactID: true)
            }
        }

        // 2) 数学结构感知 + 文本语义 + 坐标邻近度联合置信匹配
        let rawTarget = targetText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawUtterance = utterance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combinedLower = (rawTarget + " " + rawUtterance).lowercased()
        let normTarget = normalizeMathAndText(rawTarget)
        let coreSubject = extractCoreSubject(from: rawUtterance)
        let normSubject = normalizeMathAndText(coreSubject)

        let formulaCueWords = [
            "公式", "方程", "表达式", "算式", "等式", "不等式", "关系式", "解析式", "函数式", "标准式"
        ]
        let targetLooksMath = !normTarget.isEmpty && ["=", "^", "/", "sqrt", "√", "pf_1", "pf1", "f_1"].contains(where: { normTarget.contains($0) })
        let wantsFormula = formulaCueWords.contains(where: { combinedLower.contains($0) }) || targetLooksMath
        let wantsEllipseEq = combinedLower.contains("椭圆") && (wantsFormula || combinedLower.contains("标准"))
        let wantsHyperbolaEq = combinedLower.contains("双曲线") && (wantsFormula || combinedLower.contains("标准"))
        let wantsParabolaEq = combinedLower.contains("抛物线") && (wantsFormula || combinedLower.contains("标准"))
        let wantsEccentricity = combinedLower.contains("离心率")
        let wantsCallout = ["红线", "容易", "易错", "注意", "提示", "警告", "重点框", "说明框"].contains { combinedLower.contains($0) }
        let wantsFocalDef = !wantsCallout && ["第一定义", "焦距", "定长之和", "pf1", "pf2", "pf_1", "2a"].contains { combinedLower.contains($0) }
        let wantsHeading = ["标题", "章节", "小节名", "大标题"].contains { combinedLower.contains($0) }
        let wantsDiagram = !wantsFormula && ["配图", "示意图", "轨迹图", "图1", "图 1", "动画图"].contains { combinedLower.contains($0) }

        let prefersRight = ["右边", "右侧", "右上", "右下", "右卡", "右栏"].contains { combinedLower.contains($0) }
        let prefersLeft = ["左边", "左侧", "左上", "左下", "左图", "左栏"].contains { combinedLower.contains($0) }
        let prefersTop = ["上面", "上方", "顶部", "最上"].contains { combinedLower.contains($0) }
        let prefersBottom = ["下面", "下方", "底部", "最下", "例题"].contains { combinedLower.contains($0) }

        // 若用户显式圈选「空白/空白处/空白区」且未指名任何公式/提示框/标题/配图，直接禁止锚点吸附！
        let targetsExplicitBlank = normTarget.isEmpty
            && ["空白处", "空白区", "空白地方", "空白"].contains(where: { rawUtterance.lowercased().contains($0) })
            && !wantsFormula && !wantsCallout && !wantsHeading && !wantsDiagram
        if targetsExplicitBlank {
            return nil
        }

        // 若用户仅说「把左上角这里圈一下」这类纯空间指代且无具体公式/文字描述，禁止远距离强吸
        let deicticOnly = normTarget.isEmpty && normSubject.count <= 2 && !wantsFormula && !wantsCallout && !wantsHeading && !wantsDiagram

        struct ScoredCandidate {
            let landmark: RealtimePageLandmark
            let semanticScore: Double
            let totalScore: Double
            let normDistance: Double
            let hasProposed: Bool
            let intersectsProposed: Bool
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(landmarks.count)

        for lm in landmarks {
            let lmNorm = normalizeMathAndText(lm.label)
            let cjkCount = countCJKScalars(in: lm.label)
            let hasEquals = lmNorm.contains("=")
            let hasX2 = lmNorm.contains("x^2")
            let hasY2 = lmNorm.contains("y^2")

            let isCanonicalEllipseEq = hasX2 && hasY2 && lmNorm.contains("+")
                && !lmNorm.contains("x^2-") && !lmNorm.contains("-y^2")
                && (lmNorm.contains("=1") || hasEquals) && cjkCount <= 6
            let isCanonicalHyperbolaEq = hasX2 && hasY2 && lmNorm.contains("-")
                && (lmNorm.contains("=1") || hasEquals) && cjkCount <= 6
            let isCanonicalParabolaEq = ((hasY2 && lmNorm.contains("x") && !hasX2) || (hasX2 && lmNorm.contains("y") && !hasY2))
                && hasEquals && cjkCount <= 6
            let isFocalSumFormula = (lmNorm.contains("pf_1") || lmNorm.contains("pf1") || lmNorm.contains("r_1+r_2"))
                && (lmNorm.contains("2a") || lmNorm.contains("+") || hasEquals)
            let isEccentricityFormula = lmNorm.contains("e=c/a") || (lmNorm.contains("e=") && lmNorm.contains("c/a"))
            let isPureMathFormula = (lm.kind == .formula || cjkCount <= 6)
                && cjkCount <= 8
                && (hasEquals || lmNorm.contains("/") || lmNorm.contains("^") || lmNorm.contains("√"))

            var semScore: Double = 0

            // 2a) targetText 显式文本/公式匹配
            if !normTarget.isEmpty {
                if lmNorm == normTarget {
                    semScore += 185
                } else if normTarget.count >= 3 && lmNorm.contains(normTarget) {
                    semScore += 145
                } else if lmNorm.count >= 4 && normTarget.contains(lmNorm) {
                    semScore += 125
                } else {
                    semScore += bigramOverlapScore(query: normTarget, candidate: lmNorm, maxBonus: 88)
                }
            }

            // 2b) 数学公式类型与语义类别打分（严格区分纯数学标准方程 vs 含「椭圆」二字的易错提示长段落）
            if wantsEllipseEq {
                if isCanonicalEllipseEq {
                    semScore += 155
                } else if lm.kind == .formula && isFocalSumFormula {
                    semScore += 42
                } else if isPureMathFormula && hasEquals {
                    semScore += 34
                }
                if lm.kind == .callout || cjkCount > 12 {
                    semScore -= 78
                }
            } else if wantsHyperbolaEq {
                if isCanonicalHyperbolaEq {
                    semScore += 155
                } else if isPureMathFormula && hasEquals {
                    semScore += 34
                }
                if lm.kind == .callout || cjkCount > 12 {
                    semScore -= 78
                }
            } else if wantsParabolaEq {
                if isCanonicalParabolaEq {
                    semScore += 155
                } else if isPureMathFormula && hasEquals {
                    semScore += 34
                }
                if lm.kind == .callout || cjkCount > 12 {
                    semScore -= 78
                }
            } else if wantsEccentricity {
                if isEccentricityFormula {
                    semScore += 150
                } else if lmNorm.contains("离心率") {
                    semScore += 80
                }
            } else if wantsFocalDef {
                if isFocalSumFormula {
                    semScore += 135
                } else if lmNorm.contains("第一定义") || lmNorm.contains("pf_1") {
                    semScore += 85
                }
            } else if wantsFormula {
                if isPureMathFormula {
                    semScore += 95
                } else if lm.kind == .formula {
                    semScore += 65
                } else if cjkCount > 14 {
                    semScore -= 58
                }
            }

            if wantsCallout {
                if lm.kind == .callout {
                    semScore += 115
                }
                if isPureMathFormula && cjkCount == 0 {
                    semScore -= 45
                }
            }
            if wantsHeading && lm.kind == .heading {
                semScore += 115
            }
            if wantsDiagram && lm.kind == .diagram {
                semScore += 115
            }

            // 2c) 核心主题词 n-gram / 子串重合（当用户明确找公式而候选是长段中文提示时，屏蔽泛词「椭圆/双曲线」造成的误命中）
            if !normSubject.isEmpty {
                let suppressProseTopicLeak = wantsFormula && cjkCount > 12 && !wantsCallout
                if !suppressProseTopicLeak {
                    if normSubject.count >= 2 && lmNorm.contains(normSubject) {
                        semScore += 125
                    } else if lmNorm.count >= 3 && normSubject.contains(lmNorm) {
                        semScore += 105
                    } else {
                        semScore += bigramOverlapScore(query: normSubject, candidate: lmNorm, maxBonus: 96)
                    }
                }
            }

            // 2d) 方位词加减分（如「右边的椭圆方程」「下面的公式」）
            let cx = lm.bounds.center.x
            let cy = lm.bounds.center.y
            if prefersRight { semScore += (cx >= 0.48) ? 24 : -28 }
            if prefersLeft { semScore += (cx <= 0.52) ? 24 : -28 }
            if prefersTop { semScore += (cy <= 0.52) ? 22 : -24 }
            if prefersBottom { semScore += (cy >= 0.48) ? 22 : -24 }

            // 2e) 模型估算坐标的空间邻近度（容忍 VLM 10%~25% 的视觉估测偏差，同时拦截跨屏误吸）
            var proxScore: Double = 0
            var normDist: Double = 1.0
            var hasProposed = false
            var intersects = false
            if let prop = proposedRectInViewport,
               !prop.isNull, !prop.isEmpty,
               viewportBounds.width > 10, viewportBounds.height > 10 {
                hasProposed = true
                let lmRect = lm.rect(in: viewportBounds)
                let dx = Double((prop.midX - lmRect.midX) / viewportBounds.width)
                let dy = Double((prop.midY - lmRect.midY) / viewportBounds.height)
                normDist = hypot(dx, dy)
                intersects = prop.intersects(lmRect)
                if intersects {
                    proxScore += 34
                }
                if normDist <= 0.32 {
                    proxScore += (0.32 - normDist) * 190.0
                } else if normDist > 0.48 {
                    proxScore -= (normDist - 0.48) * 130.0
                }
            }

            scored.append(ScoredCandidate(
                landmark: lm,
                semanticScore: semScore,
                totalScore: semScore + proxScore,
                normDistance: normDist,
                hasProposed: hasProposed,
                intersectsProposed: intersects
            ))
        }

        scored.sort { $0.totalScore > $1.totalScore }
        guard let best = scored.first else { return nil }
        let runnerUpScore = scored.count >= 2 ? scored[1].totalScore : -999.0
        let margin = best.totalScore - runnerUpScore

        // 安全置信门限：高语义置信（如明确指名「椭圆方程/容易红线」）允许纠偏 10%~40% 视觉偏差或无坐标直吸；
        // 中等语义置信必须同时具备真实邻近坐标（<=25%）；纯指代词（「把这里圈一下」）绝不跨屏乱吸！
        if !deicticOnly {
            if best.semanticScore >= 85 && best.totalScore >= 95 && margin >= 16 && (!best.hasProposed || best.normDistance <= 0.55) {
                return MatchResult(landmark: best.landmark, score: best.totalScore, isExactID: false)
            }
            if best.hasProposed && best.semanticScore >= 42 && best.normDistance <= 0.25 && best.totalScore >= 82 && margin >= 12 {
                return MatchResult(landmark: best.landmark, score: best.totalScore, isExactID: false)
            }
        }
        if allowProximityOnlySnap,
           best.intersectsProposed,
           best.normDistance <= 0.065,
           best.landmark.kind == .formula,
           best.totalScore >= 72,
           margin >= 20 {
            return MatchResult(landmark: best.landmark, score: best.totalScore, isExactID: false)
        }
        return nil
    }

    /// 对 `DrawShapeCommand` 执行页面既有元素标注判定与真实 DOM 外框 0 像素误差贴合。
    public static func adaptShapeCommand(
        _ cmd: DrawShapeCommand,
        utterance: String?,
        context: StrokeSynthesisAnchorContext
    ) -> (command: DrawShapeCommand, matchedLandmark: RealtimePageLandmark?, isAnnotation: Bool) {
        let voiceIsAnnotation = LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent(utterance)
        let explicitFlag = cmd.annotateExisting || cmd.targetLandmarkID != nil || cmd.targetText != nil
        let isAnnotation = explicitFlag || voiceIsAnnotation || context.allowOverlayOnExistingContent

        guard isAnnotation else {
            return (cmd, nil, false)
        }

        let vp = context.viewportBounds
        let proposedRect = estimateRawShapeRect(cmd, in: vp)
        guard let matched = matchTargetLandmark(
            targetLandmarkID: cmd.targetLandmarkID,
            targetText: cmd.targetText,
            utterance: utterance,
            proposedRectInViewport: proposedRect,
            viewportBounds: vp,
            landmarks: context.pageLandmarks,
            allowProximityOnlySnap: cmd.annotateExisting
        ) else {
            var flagged = cmd
            flagged.annotateExisting = true
            return (flagged, nil, true)
        }

        let targetRect = matched.landmark.rect(in: vp)
        guard !targetRect.isNull, targetRect.width >= 4, targetRect.height >= 4 else {
            var flagged = cmd
            flagged.annotateExisting = true
            return (flagged, matched.landmark, true)
        }

        let adapted = fitShape(cmd, around: targetRect, utterance: utterance, context: context)
        return (adapted, matched.landmark, true)
    }

    /// 将几何标注图元（椭圆红圈 / 矩形框 / 下划线 / 删除线 / 指向箭头）零误差紧包在真实 DOM `targetRect` 周围。
    public static func fitShape(
        _ original: DrawShapeCommand,
        around targetRect: CGRect,
        utterance: String? = nil,
        context: StrokeSynthesisAnchorContext
    ) -> DrawShapeCommand {
        var cmd = original
        cmd.annotateExisting = true
        let vp = context.viewportBounds
        let hardBounds = StrokeSynthesizer.hardClipGuardBounds(for: context)
        let vpW = max(vp.width, 1)
        let vpH = max(vp.height, 1)

        func normPt(_ x: CGFloat, _ y: CGFloat) -> RealtimeNormPoint {
            RealtimeNormPoint(
                x: Double((x - vp.minX) / vpW),
                y: Double((y - vp.minY) / vpH)
            )
        }

        switch cmd.kind {
        case .circle, .ellipse:
            // 外接椭圆留白系数 κ = 1.18：数学上保证 targetRect 四个角全部严格位于红圈内部 ((W/2)/rx)² + ((H/2)/ry)² < 1，
            // 同时上下仅微扩 ~10pt，绝不误圈入下方相邻公式或「容易红线」提示框！
            let padX = min(20, max(8, targetRect.width * 0.08))
            let padY = min(13, max(6, targetRect.height * 0.14))
            let paddedW = targetRect.width + padX * 2
            let paddedH = targetRect.height + padY * 2
            let kappa: CGFloat = 1.18
            let aspect = paddedW / max(paddedH, 1)

            cmd.center = normPt(targetRect.midX, targetRect.midY)
            cmd.points = []
            cmd.rotationDeg = 0
            if cmd.kind == .circle && aspect >= 0.75 && aspect <= 1.35 {
                let r = max(paddedW, paddedH) * 0.5 * kappa
                cmd.radius = Double(r / max(min(vpW, vpH), 1))
                cmd.rx = nil
                cmd.ry = nil
            } else {
                cmd.kind = .ellipse
                let rx = min(hardBounds.width * 0.49, (paddedW * 0.5) * kappa)
                let ry = min(hardBounds.height * 0.49, (paddedH * 0.5) * kappa)
                cmd.rx = Double(rx / vpW)
                cmd.ry = Double(ry / vpH)
                cmd.radius = nil
            }

        case .rect:
            let padX = min(15, max(7, targetRect.width * 0.05))
            let padY = min(11, max(5, targetRect.height * 0.12))
            let box = targetRect.insetBy(dx: -padX, dy: -padY).intersection(hardBounds)
            let finalBox = box.isNull ? targetRect : box
            cmd.points = [
                normPt(finalBox.minX, finalBox.minY),
                normPt(finalBox.maxX, finalBox.maxY)
            ]

        case .line:
            let lower = (utterance ?? "").lowercased()
            let isStrikethrough = lower.contains("划掉") || lower.contains("删除线")
            let y = isStrikethrough
                ? targetRect.midY
                : min(hardBounds.maxY - 2, targetRect.maxY + 4)
            let x0 = max(hardBounds.minX, targetRect.minX - 4)
            let x1 = min(hardBounds.maxX, targetRect.maxX + 4)
            cmd.points = [normPt(x0, y), normPt(x1, y)]

        case .arrow:
            let existingPts = cmd.points.map { $0.toPoint(in: vp) }
            let rawTail: CGPoint
            if let first = existingPts.first,
               hypot(first.x - targetRect.midX, first.y - targetRect.midY) > 16 {
                rawTail = first
            } else if targetRect.minX - hardBounds.minX >= 76 {
                rawTail = CGPoint(x: targetRect.minX - 66, y: targetRect.midY)
            } else {
                rawTail = CGPoint(x: min(hardBounds.maxX - 8, targetRect.maxX + 66), y: targetRect.midY)
            }
            let paddedTarget = targetRect.insetBy(dx: -6, dy: -6)
            let dx = rawTail.x - targetRect.midX
            let dy = rawTail.y - targetRect.midY
            let halfW = max(paddedTarget.width * 0.5, 4)
            let halfH = max(paddedTarget.height * 0.5, 4)
            let scaleToEdge = 1.0 / max(abs(dx) / halfW, max(abs(dy) / halfH, 1e-3))
            let tip = CGPoint(
                x: min(max(targetRect.midX + dx * scaleToEdge, hardBounds.minX), hardBounds.maxX),
                y: min(max(targetRect.midY + dy * scaleToEdge, hardBounds.minY), hardBounds.maxY)
            )
            let dirLen = max(hypot(dx, dy), 1e-3)
            let ux = dx / dirLen, uy = dy / dirLen
            let shaftLen = min(max(hypot(rawTail.x - tip.x, rawTail.y - tip.y), 48), 110)
            let tail = CGPoint(
                x: min(max(tip.x + ux * shaftLen, hardBounds.minX), hardBounds.maxX),
                y: min(max(tip.y + uy * shaftLen, hardBounds.minY), hardBounds.maxY)
            )
            cmd.points = [normPt(tail.x, tail.y), normPt(tip.x, tip.y)]

        case .polygon, .arc, .angle:
            if let prop = estimateRawShapeRect(cmd, in: vp), !prop.isEmpty {
                let shiftX = targetRect.midX - prop.midX
                let shiftY = targetRect.midY - prop.midY
                if let c = cmd.center?.toPoint(in: vp) {
                    cmd.center = normPt(c.x + shiftX, c.y + shiftY)
                }
                cmd.points = cmd.points.map { pt in
                    let p = pt.toPoint(in: vp)
                    return normPt(p.x + shiftX, p.y + shiftY)
                }
            }
        }
        return cmd
    }

    /// 对 `DrawPolylineCommand`（手绘圈选、波浪下划线、荧光笔高亮）执行页面锚点零误差贴合。
    public static func adaptPolylineCommand(
        _ cmd: DrawPolylineCommand,
        utterance: String?,
        context: StrokeSynthesisAnchorContext
    ) -> (command: DrawPolylineCommand, matchedLandmark: RealtimePageLandmark?, isAnnotation: Bool) {
        let voiceIsAnnotation = LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent(utterance)
        let explicitFlag = cmd.annotateExisting || cmd.targetLandmarkID != nil || cmd.targetText != nil
        let isAnnotation = explicitFlag || voiceIsAnnotation || cmd.tool == .highlighter || context.allowOverlayOnExistingContent

        guard isAnnotation else {
            return (cmd, nil, false)
        }

        let vp = context.viewportBounds
        let vpW = max(vp.width, 1)
        let vpH = max(vp.height, 1)
        let proposedRect = estimateRawPolylineRect(cmd, in: vp)

        guard let matched = matchTargetLandmark(
            targetLandmarkID: cmd.targetLandmarkID,
            targetText: cmd.targetText,
            utterance: utterance,
            proposedRectInViewport: proposedRect,
            viewportBounds: vp,
            landmarks: context.pageLandmarks,
            allowProximityOnlySnap: cmd.annotateExisting
        ) else {
            var flagged = cmd
            flagged.annotateExisting = true
            return (flagged, nil, true)
        }

        let targetRect = matched.landmark.rect(in: vp)
        guard !targetRect.isNull, targetRect.width >= 4, targetRect.height >= 4 else {
            var flagged = cmd
            flagged.annotateExisting = true
            return (flagged, matched.landmark, true)
        }

        var out = cmd
        out.annotateExisting = true
        let pts = cmd.points.map { $0.toPoint(in: vp) }
        let polyRect = proposedRect ?? targetRect

        func normPt(_ x: CGFloat, _ y: CGFloat) -> RealtimeNormPoint {
            RealtimeNormPoint(x: Double((x - vp.minX) / vpW), y: Double((y - vp.minY) / vpH))
        }

        let lower = (utterance ?? "").lowercased()
        let asksCircleOrBox = ["圈", "框"].contains { lower.contains($0) }
        let isClosedLoop: Bool = {
            guard pts.count >= 6 else { return false }
            let first = pts[0], last = pts[pts.count - 1]
            let diag = max(hypot(polyRect.width, polyRect.height), 1)
            return hypot(last.x - first.x, last.y - first.y) <= max(36, diag * 0.36) && polyRect.height >= 14
        }()

        if out.tool == .highlighter {
            out.points = [
                normPt(targetRect.minX + 1, targetRect.midY),
                normPt(targetRect.maxX - 1, targetRect.midY)
            ]
            out.lineWidth = max(14, min(32, Double(targetRect.height * 0.82)))
        } else if isClosedLoop || (asksCircleOrBox && pts.count == 2 && cmd.targetLandmarkID != nil) {
            // 拟真闭合椭圆圈包裹目标公式/文字
            let padX = min(20, max(8, targetRect.width * 0.08))
            let padY = min(13, max(6, targetRect.height * 0.14))
            let rx = (targetRect.width * 0.5 + padX) * 1.18
            let ry = (targetRect.height * 0.5 + padY) * 1.18
            let steps = 36
            out.points = (0...steps).map { i in
                let a = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
                return normPt(targetRect.midX + cos(a) * rx, targetRect.midY + sin(a) * ry)
            }
        } else if lower.contains("波浪") {
            let x0 = targetRect.minX - 3
            let x1 = targetRect.maxX + 3
            let baseY = targetRect.maxY + 5
            let span = max(24, x1 - x0)
            let waves = max(3, Int((span / 18.0).rounded()))
            let samples = waves * 4
            out.points = (0...samples).map { i in
                let t = CGFloat(i) / CGFloat(samples)
                let x = x0 + span * t
                let y = baseY + sin(t * CGFloat(waves) * 2.0 * .pi) * 3.0
                return normPt(x, y)
            }
        } else {
            // 水平下划线或将多点轨迹等比平移至目标下方
            let x0 = targetRect.minX - 3
            let x1 = targetRect.maxX + 3
            let baseY = targetRect.maxY + 4
            if pts.count <= 3 || polyRect.width < 12 {
                out.points = [normPt(x0, baseY), normPt(x1, baseY)]
            } else {
                let srcW = max(polyRect.width, 1)
                let dstW = max(x1 - x0, 12)
                out.points = pts.map { p in
                    let nx = x0 + ((p.x - polyRect.minX) / srcW) * dstW
                    let ny = baseY + (p.y - polyRect.midY)
                    return normPt(nx, ny)
                }
            }
        }
        return (out, matched.landmark, true)
    }

    /// 对显式绑定了 `targetLandmarkID` 的 `WriteInkCommand` 解析旁注落位区或原位打勾坐标。
    public static func adaptWriteInkCommand(
        _ cmd: WriteInkCommand,
        utterance: String?,
        context: StrokeSynthesisAnchorContext
    ) -> (command: WriteInkCommand, adjustedContext: StrokeSynthesisAnchorContext) {
        var outCmd = cmd
        var outCtx = context
        if cmd.annotateExisting {
            outCtx.allowOverlayOnExistingContent = true
        }
        let vp = context.viewportBounds
        let proposedPt = cmd.anchor?.toPoint(in: vp)
        let proposedRect = proposedPt.map { CGRect(x: $0.x, y: $0.y, width: 48, height: 28) }
        guard let matched = matchTargetLandmark(
            targetLandmarkID: cmd.targetLandmarkID,
            targetText: cmd.targetText,
            utterance: utterance,
            proposedRectInViewport: proposedRect,
            viewportBounds: vp,
            landmarks: context.pageLandmarks
        ) else {
            return (outCmd, outCtx)
        }

        let lmRect = matched.landmark.rect(in: vp)
        let trimmed = cmd.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortTicks: Set<String> = ["✓", "✔", "√", "★", "☆", "?", "？", "!", "！", "×"]
        if trimmed.count <= 2 && shortTicks.contains(trimmed) {
            let x = min(vp.maxX - 28, lmRect.maxX + 8)
            let y = max(vp.minY + 12, lmRect.midY - CGFloat(cmd.fontSizePt) * 0.48)
            outCmd.anchor = RealtimeNormPoint(
                x: Double((x - vp.minX) / max(vp.width, 1)),
                y: Double((y - vp.minY) / max(vp.height, 1))
            )
            outCmd.anchorMode = .viewport
            outCtx.allowOverlayOnExistingContent = true
            return (outCmd, outCtx)
        }

        let zoneRes = LaserWriteZoneResolver.resolve(
            gestureKind: .freehand,
            rawLaserBox: lmRect,
            viewportBounds: vp,
            safeBounds: context.effectiveSafeBounds,
            occupiedRects: context.avoidRects
        )
        outCtx.laserBoxInViewport = lmRect
        outCtx.suggestedWriteZoneInViewport = zoneRes.suggestedWriteZone
        outCtx.laserPreferredAnchorMode = zoneRes.recommendedAnchorMode
        if outCmd.anchor == nil {
            outCmd.anchorMode = zoneRes.recommendedAnchorMode
        }
        return (outCmd, outCtx)
    }

    /// 为工具箱动作（荧光笔 `highlight`、复习胶带 `add_tape`、激光笔指示 `laser_point`）解析真实 DOM 锚点边界。
    public static func resolveToolboxCommand(
        _ cmd: ToolboxActionCommand,
        utterance: String?,
        landmarks: [RealtimePageLandmark],
        viewportBounds: CGRect
    ) -> ToolboxActionCommand {
        guard [.highlight, .addTape, .laserPoint].contains(cmd.op), !landmarks.isEmpty else {
            return cmd
        }
        let needsSnap = cmd.targetLandmarkID != nil
            || cmd.targetText != nil
            || cmd.bounds == nil
            || LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent(utterance)
        guard needsSnap else { return cmd }

        let proposed = cmd.bounds?.toRect(in: viewportBounds)
            ?? cmd.point.map { pt in
                let p = pt.toPoint(in: viewportBounds)
                return CGRect(x: p.x - 24, y: p.y - 14, width: 48, height: 28)
            }
        guard let matched = matchTargetLandmark(
            targetLandmarkID: cmd.targetLandmarkID,
            targetText: cmd.targetText,
            utterance: utterance,
            proposedRectInViewport: proposed,
            viewportBounds: viewportBounds,
            landmarks: landmarks
        ) else {
            return cmd
        }

        var updated = cmd
        let lmRect = matched.landmark.rect(in: viewportBounds).insetBy(dx: -4, dy: -2).intersection(viewportBounds)
        let norm = lmRect.isNull ? matched.landmark.bounds : RealtimeNormRect.from(rect: lmRect, in: viewportBounds)
        updated.bounds = norm
        updated.point = norm.center
        return updated
    }

    /// 当模型仅回了口头「椭圆公式圈好了」却漏发工具调用时，在页面锚点高置信命中下自动补发精准圈画/框选/下划线/高亮动作。
    public static func inferFallbackAnnotationAction(
        utterance: String,
        landmarks: [RealtimePageLandmark]
    ) -> RealtimeCanvasAction? {
        guard !landmarks.isEmpty,
              LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent(utterance) else {
            return nil
        }
        let vp = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        guard let matched = matchTargetLandmark(
            targetLandmarkID: nil,
            targetText: nil,
            utterance: utterance,
            proposedRectInViewport: nil,
            viewportBounds: vp,
            landmarks: landmarks
        ) else {
            return nil
        }
        let lower = utterance.lowercased()
        if lower.contains("高亮") || lower.contains("荧光笔") {
            return .toolboxAction(ToolboxActionCommand(
                op: .highlight,
                bounds: matched.landmark.bounds,
                colorHex: "#F2C230",
                targetLandmarkID: matched.landmark.id
            ))
        }
        if lower.contains("波浪") {
            return .drawPolyline(DrawPolylineCommand(
                points: [RealtimeNormPoint(x: 0.45, y: 0.50), RealtimeNormPoint(x: 0.55, y: 0.50)],
                tool: .pen,
                colorHex: "#E0453A",
                lineWidth: 2.6,
                targetLandmarkID: matched.landmark.id,
                annotateExisting: true
            ))
        }
        let kind: RealtimeShapeKind
        if lower.contains("框") {
            kind = .rect
        } else if lower.contains("下划线") || lower.contains("划出") || lower.contains("划一下") || lower.contains("划重点") || lower.contains("删除线") {
            kind = .line
        } else if lower.contains("箭头") || lower.contains("指出") || lower.contains("指一下") {
            kind = .arrow
        } else {
            kind = .ellipse
        }
        return .drawShape(DrawShapeCommand(
            kind: kind,
            colorHex: "#E0453A",
            lineWidth: 2.8,
            targetLandmarkID: matched.landmark.id,
            targetText: matched.landmark.label,
            annotateExisting: true
        ))
    }

    // MARK: 关联主体就近引力解析（自动识别与画图/写字/便签最相关的屏幕算式或题目框）

    /// 判断用户口述是否明确指定了屏幕方位（如「在左上角画」「在左边空白处画」），此时尊重用户显式方位不强行拉向另一侧关联公式。
    public static func hasExplicitSpatialDirectionCue(_ utterance: String?) -> Bool {
        guard let raw = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let cues = [
            "左上角", "左下角", "右上角", "右下角",
            "最左边", "最左侧", "最右边", "最右侧", "最上面", "最下面",
            "屏幕左", "屏幕右", "左边空白", "左侧空白", "右边空白", "右侧空白",
            "在左边", "在左侧", "在右边", "在右侧"
        ]
        return cues.contains { raw.contains($0) }
    }

    /// 结合 `nearLandmarkID`、用户口述与动作内容（如 `PlotConicSpec.kind` / 函数表达式 / 便签标题与过程），
    /// 在 `landmarks` 中解析最相关的算式或题目框，作为空白区与便签落位的「就近引力中心」（注意：是靠近它旁边的空白，绝不压盖它）。
    public static func resolveSubjectProximityLandmark(
        nearLandmarkID: String? = nil,
        utterance: String?,
        action: RealtimeCanvasAction,
        landmarks: [RealtimePageLandmark]
    ) -> RealtimePageLandmark? {
        guard !landmarks.isEmpty else { return nil }

        // 1) 显式 near_landmark_id 零歧义直配
        if let rawID = nearLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
            if let exact = landmarks.first(where: { $0.id.caseInsensitiveCompare(rawID) == .orderedSame }) {
                return exact
            }
        }

        // 若用户显式指定了屏幕方位（且未传 near_landmark_id），尊重用户指定方位
        if hasExplicitSpatialDirectionCue(utterance) {
            return nil
        }

        // 2) 从口述 + 动作结构中提取几何/数学语义特征
        var textParts: [String] = []
        if let u = utterance?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty {
            textParts.append(u)
        }
        var wantsEllipse = false
        var wantsHyperbola = false
        var wantsParabola = false
        var wantsCircle = false
        var mathExprQueries: [String] = []

        switch action {
        case .drawAxesPlot(let cmd):
            for conic in cmd.conics {
                switch conic.kind {
                case .ellipse: wantsEllipse = true
                case .hyperbola, .hyperbolaVertical: wantsHyperbola = true
                case .parabola: wantsParabola = true
                case .circle: wantsCircle = true
                }
                if let label = conic.label, !label.isEmpty {
                    textParts.append(label)
                    mathExprQueries.append(label)
                }
            }
            for curve in cmd.curves {
                mathExprQueries.append(curve.expr)
                if let label = curve.label, !label.isEmpty {
                    textParts.append(label)
                    mathExprQueries.append(label)
                }
            }
            for kp in cmd.keyPoints {
                if let label = kp.label, !label.isEmpty { textParts.append(label) }
            }

        case .drawShape(let cmd):
            if cmd.kind == .ellipse { wantsEllipse = true }
            if cmd.kind == .circle { wantsCircle = true }
            if let label = cmd.label, !label.isEmpty {
                textParts.append(label)
                mathExprQueries.append(label)
            }

        case .drawPolyline:
            break

        case .writeInk(let cmd):
            textParts.append(cmd.text)
            mathExprQueries.append(cmd.text)

        case .stickyNote(let cmd):
            if let title = cmd.title, !title.isEmpty { textParts.append(title) }
            if let text = cmd.text, !text.isEmpty {
                textParts.append(text)
                mathExprQueries.append(text)
            }

        case .eraseInk, .toolboxAction, .uiAction, .coursewareLiveAction,
             .aiItemAction, .lassoAction, .projectionAction, .entityAction, .pipelineControl, .teachingAction:
            return nil
        }

        let combinedRaw = textParts.joined(separator: " ")
        let lower = combinedRaw.lowercased()
        if lower.contains("椭圆") || lower.contains("ellipse") {
            wantsEllipse = true
            wantsCircle = false
        }
        if lower.contains("双曲线") || lower.contains("hyperbola") {
            wantsHyperbola = true
        }
        if lower.contains("抛物线") || lower.contains("parabola") {
            wantsParabola = true
        }
        if !wantsEllipse && (lower.contains("圆方程") || lower.contains("画个圆") || lower.contains("画一个圆") || lower.contains("circle")) {
            wantsCircle = true
        }
        let wantsFocal = lower.contains("焦点") || lower.contains("焦距") || lower.contains("第一定义") || lower.contains("pf_1") || lower.contains("pf1")
        let wantsEccentricity = lower.contains("离心率") || lower.contains("e=c/a") || lower.contains("e = c/a")
        let wantsAsymptote = lower.contains("渐近线")
        let wantsLatusRectum = lower.contains("通径")
        let wantsExample = lower.contains("例题") || lower.contains("例1") || lower.contains("例 1") || lower.contains("题目") || lower.contains("这道题")

        let normalizedQueries = mathExprQueries.map { normalizeMathAndText($0) }.filter { $0.count >= 3 }
        let subjectCore = normalizeMathAndText(extractCoreSubject(from: combinedRaw))

        var bestLandmark: RealtimePageLandmark?
        var bestScore: Double = 0

        for lm in landmarks {
            let lmNorm = normalizeMathAndText(lm.label)
            let cjkCount = countCJKScalars(in: lm.label)
            let hasEquals = lmNorm.contains("=")
            let hasX2 = lmNorm.contains("x^2")
            let hasY2 = lmNorm.contains("y^2")

            let isCanonicalEllipseEq = hasX2 && hasY2 && lmNorm.contains("+")
                && !lmNorm.contains("x^2-") && !lmNorm.contains("-y^2")
                && (lmNorm.contains("=1") || lmNorm.contains("/")) && hasEquals && cjkCount <= 8
            let isCanonicalHyperbolaEq = hasX2 && hasY2 && lmNorm.contains("-")
                && (lmNorm.contains("=1") || hasEquals) && cjkCount <= 8
            let isCanonicalParabolaEq = ((hasY2 && lmNorm.contains("x") && !hasX2) || (hasX2 && lmNorm.contains("y") && !hasY2))
                && hasEquals && cjkCount <= 8
            let isCanonicalCircleEq = hasX2 && hasY2 && lmNorm.contains("+") && !lmNorm.contains("/") && hasEquals && cjkCount <= 8
            let isFocalSumFormula = (lmNorm.contains("pf_1") || lmNorm.contains("pf1") || lmNorm.contains("r_1+r_2"))
                && (lmNorm.contains("2a") || lmNorm.contains("+") || hasEquals)
            let isEccentricityFormula = lmNorm.contains("e=c/a") || (lmNorm.contains("e=") && lmNorm.contains("c/a"))
            let isPureFormula = (lm.kind == .formula || cjkCount <= 6) && (hasEquals || lmNorm.contains("/") || lmNorm.contains("^"))

            var score: Double = 0

            if wantsEllipse {
                if isCanonicalEllipseEq {
                    score += 180
                } else if isFocalSumFormula || (lm.kind == .formula && lmNorm.contains("椭圆")) {
                    score += 95
                } else if lm.kind == .heading && lmNorm.contains("椭圆") {
                    score += 52
                } else if lm.kind == .diagram && lmNorm.contains("椭圆") {
                    // 优先靠拢解析式而非旧配图
                    score += 24
                }
                if lm.kind == .callout || cjkCount > 14 {
                    score -= 48
                }
            }
            if wantsHyperbola {
                if isCanonicalHyperbolaEq {
                    score += 180
                } else if lm.kind == .formula && (lmNorm.contains("双曲线") || (wantsAsymptote && lmNorm.contains("b/a"))) {
                    score += 95
                } else if lm.kind == .heading && lmNorm.contains("双曲线") {
                    score += 52
                }
                if lm.kind == .callout || cjkCount > 14 {
                    score -= 48
                }
            }
            if wantsParabola {
                if isCanonicalParabolaEq {
                    score += 180
                } else if lm.kind == .formula && lmNorm.contains("抛物线") {
                    score += 95
                }
                if lm.kind == .callout || cjkCount > 14 {
                    score -= 48
                }
            }
            if wantsCircle {
                if isCanonicalCircleEq {
                    score += 170
                } else if lm.kind == .formula && lmNorm.contains("圆") && !lmNorm.contains("椭圆") {
                    score += 85
                }
            }

            if wantsFocal && isFocalSumFormula { score += 110 }
            if wantsEccentricity && isEccentricityFormula { score += 110 }
            if wantsLatusRectum && (isCanonicalEllipseEq || isCanonicalHyperbolaEq || isCanonicalParabolaEq) {
                score += 65
            }
            if wantsExample && (lmNorm.contains("例") || lmNorm.contains("题") || isPureFormula) {
                score += 75
            }

            // 表达式 / 文本精确或片段重合（例如 write_ink 推导里带 a=5, b=4, x^2/25 与页面方程共振）
            for q in normalizedQueries {
                if lmNorm == q {
                    score += 160
                } else if q.count >= 4 && lmNorm.contains(q) {
                    score += 115
                } else if lmNorm.count >= 4 && q.contains(lmNorm) {
                    score += 110
                } else if isPureFormula {
                    let overlap = bigramOverlapScore(query: q, candidate: lmNorm, maxBonus: 72)
                    if overlap >= 48 { score += overlap }
                }
            }

            if !subjectCore.isEmpty && subjectCore.count >= 2 {
                let suppressProse = (wantsEllipse || wantsHyperbola || wantsParabola) && cjkCount > 14
                if !suppressProse {
                    if lmNorm.contains(subjectCore) {
                        score += (lm.kind == .formula ? 85 : 55)
                    } else {
                        let bg = bigramOverlapScore(query: subjectCore, candidate: lmNorm, maxBonus: 72)
                        if bg >= 48 { score += bg }
                    }
                }
            }

            if score > bestScore {
                bestScore = score
                bestLandmark = lm
            }
        }

        return bestScore >= 72 ? bestLandmark : nil
    }

    /// 解析动作对应的关联主体视口矩形（供 `write_ink`、`draw_axes_plot`、`draw_shape`、`draw_polyline`、`sticky_note` 就近落位）。
    public static func resolveSubjectProximityRect(
        nearLandmarkID explicitNearID: String? = nil,
        utterance: String?,
        action: RealtimeCanvasAction,
        context: StrokeSynthesisAnchorContext
    ) -> CGRect? {
        if let preset = context.subjectProximityRect, !preset.isNull, !preset.isEmpty {
            return preset
        }
        let actionNearID: String? = {
            if let explicitNearID, !explicitNearID.isEmpty { return explicitNearID }
            switch action {
            case .writeInk(let cmd): return cmd.nearLandmarkID
            case .drawShape(let cmd): return cmd.nearLandmarkID
            case .drawPolyline(let cmd): return cmd.nearLandmarkID
            case .drawAxesPlot(let cmd): return cmd.nearLandmarkID
            case .stickyNote(let cmd): return cmd.nearLandmarkID
            default: return nil
            }
        }()
        guard let lm = resolveSubjectProximityLandmark(
            nearLandmarkID: actionNearID,
            utterance: utterance,
            action: action,
            landmarks: context.pageLandmarks
        ) else {
            return nil
        }
        let rect = lm.rect(in: context.viewportBounds)
        return (!rect.isNull && !rect.isEmpty) ? rect : nil
    }

    // MARK: 内部文本与数学公式规范化工具

    internal static func normalizeMathAndText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var s = MathInkParser.repairControlEscapedLatex(raw).lowercased()
        if let envRx = try? NSRegularExpression(pattern: #"\\(?:begin|end)\{[^{}]*\}(?:\{[^{}]*\})?"#) {
            s = envRx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        let replacements: [(String, String)] = [
            ("\\left", ""), ("\\right", ""), ("\\displaystyle", ""), ("\\textstyle", ""),
            ("\\quad", ""), ("\\qquad", ""), ("\\\\", ""), ("&", ""),
            ("²", "^2"), ("³", "^3"), ("⁴", "^4"),
            ("₀", "_0"), ("₁", "_1"), ("₂", "_2"), ("₃", "_3"),
            ("−", "-"), ("—", "-"), ("–", "-"), ("×", "*"), ("·", "*"),
            ("\\cdot", "*"), ("\\times", "*"), ("\\sqrt", "√"), ("sqrt", "√"),
            ("{", ""), ("}", ""), ("$", "")
        ]
        for (k, v) in replacements {
            s = s.replacingOccurrences(of: k, with: v)
        }
        // 将 \fracab 或简单分式规范化以便与 x^2/25.00 比对
        s = s.components(separatedBy: .whitespacesAndNewlines).joined()
        return s
    }

    private static func extractCoreSubject(from utterance: String) -> String {
        var s = utterance
        // 严格长词优先剥离：确保「圈一下/框一下/左上角/空白处/这里」完整清除，不残留孤字「圈/角/空」干扰 deicticOnly
        let stopPhrases = [
            "请你帮我把", "请帮我把", "帮我把", "请你把", "请把", "麻烦把",
            "页面上的", "页面里的", "页面中的", "页面上", "课件上的", "课件里的", "课件上", "屏幕上的", "屏幕上",
            "左上角的", "右上角的", "左下角的", "右下角的", "左上方的", "右上方的", "左下方的", "右下方的",
            "左上角", "右上角", "左下角", "右下角", "左上方", "右上方", "左下方", "右下方",
            "右边的", "右侧的", "左边的", "左侧的", "上面的", "上方的", "下面的", "下方的",
            "空白处的", "空白区的", "空白地方", "空白处", "空白区", "空白",
            "这里的", "那里的", "这块的", "那块的", "这里", "那里", "这块", "那块", "这儿", "那儿",
            "这条", "这个", "那条", "那个",
            "用红圈", "用红框", "用红笔", "用荧光笔", "用波浪线", "用下划线", "用箭头",
            "圈出来", "圈起来", "圈一下", "圈一圈", "圈出", "圈住",
            "框出来", "框起来", "框一下", "框一框", "框出", "框住",
            "划出来", "划起来", "划一下", "划重点", "划出", "划掉",
            "画条下划线", "画下划线", "加下划线", "下划线", "波浪线",
            "勾出来", "勾起来", "勾一下", "勾出", "打个勾", "打勾",
            "高亮出来", "高亮一下", "高亮",
            "标注出来", "标记出来", "标注一下", "标出来", "标起来", "标一下", "标注出", "标记出", "标出",
            "指出来", "指一下", "指出",
            "一下", "帮我", "请你", "给我", "把", "将", "给", "吧", "呢", "呀", "啊",
            "。", "，", "！", "？", "?", "!"
        ]
        for phrase in stopPhrases {
            s = s.replacingOccurrences(of: phrase, with: " ")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func bigramOverlapScore(query: String, candidate: String, maxBonus: Double) -> Double {
        let qChars = Array(query)
        guard qChars.count >= 2, !candidate.isEmpty else { return 0 }
        var seen = Set<String>()
        var hits = 0
        for i in 0..<(qChars.count - 1) {
            let bg = String([qChars[i], qChars[i + 1]])
            if seen.insert(bg).inserted, candidate.contains(bg) {
                hits += 1
            }
        }
        guard hits > 0 else { return 0 }
        return min(maxBonus, Double(hits) * 24.0)
    }

    private static func countCJKScalars(in text: String) -> Int {
        text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
    }
}
