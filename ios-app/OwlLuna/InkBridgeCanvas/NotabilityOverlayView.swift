import CoreGraphics
import CoreVideo
import InkBridgeKit
import IOSurface
import Metal
import PencilKit
import QuartzCore
import UIKit
import WebKit

// MARK: - 画布工具与笔刷样式模型（供 HTMLCoursewareWorkspace 与 ios-ui 共用）

/// 编辑器工具大类。
enum CanvasToolKind: String, CaseIterable, Hashable, Sendable, Identifiable {
    case pen
    case highlighter
    case eraser
    case lasso
    case tape
    case stickyNote
    case laser
    case text
    case hand

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pen: return "钢笔"
        case .highlighter: return "荧光笔"
        case .eraser: return "橡皮"
        case .lasso: return "套索"
        case .tape: return "胶带"
        case .stickyNote: return "便签"
        case .laser: return "激光笔"
        case .text: return "文本框"
        case .hand: return "浏览"
        }
    }
}

/// 橡皮擦除模式（部分擦除 / 整笔擦除）。
enum CanvasEraserMode: String, CaseIterable, Hashable, Sendable, Identifiable {
    case partial
    case wholeStroke

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .partial: return "部分擦除"
        case .wholeStroke: return "整笔擦除"
        }
    }
}

/// 5 色演示激光笔预设。
enum LaserPresetColor: String, CaseIterable, Hashable, Sendable, Identifiable {
    case crimson
    case emerald
    case azure
    case amber
    case violet

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .crimson: return "朱红"
        case .emerald: return "翠绿"
        case .azure: return "天蓝"
        case .amber: return "琥珀"
        case .violet: return "紫罗兰"
        }
    }

    var inkColor: InkColor {
        switch self {
        case .crimson: return InkColor(red: 0.937, green: 0.267, blue: 0.267)
        case .emerald: return InkColor(red: 0.133, green: 0.773, blue: 0.369)
        case .azure: return InkColor(red: 0.118, green: 0.471, blue: 1.0)
        case .amber: return InkColor(red: 0.961, green: 0.620, blue: 0.043)
        case .violet: return InkColor(red: 0.545, green: 0.361, blue: 0.965)
        }
    }

    var uiColor: UIColor { inkColor.uiColor }
}

/// 完整画笔配置（覆盖 Apple PencilKit 全部 8 种 `PKInk.InkType`、压感开关与虚实线）。
struct CanvasBrushConfiguration: Hashable, Sendable {
    var brushKind: ToolBrushKind
    var color: InkColor
    var lineWidth: CGFloat
    var isPressureSensitive: Bool
    var dashStyle: StrokeDashStyle

    init(
        brushKind: ToolBrushKind = .ballpoint,
        color: InkColor = .graphite,
        lineWidth: CGFloat = 2.0,
        isPressureSensitive: Bool = true,
        dashStyle: StrokeDashStyle = .solid
    ) {
        self.brushKind = brushKind
        self.color = color
        self.lineWidth = PencilStrokeWidthMetrics.clamped(lineWidth)
        self.isPressureSensitive = isPressureSensitive
        self.dashStyle = dashStyle
    }

    init(slot: FavoriteToolSlot) {
        self.init(
            brushKind: slot.brushKind,
            color: slot.color,
            lineWidth: CGFloat(slot.lineWidth),
            isPressureSensitive: slot.isPressureSensitive,
            dashStyle: slot.dashStyle
        )
    }

    init(writingStyle: IBWritingStyleState) {
        self.init(
            brushKind: writingStyle.brushKind,
            color: writingStyle.color,
            lineWidth: CGFloat(writingStyle.lineWidth),
            isPressureSensitive: writingStyle.isPressureSensitive,
            dashStyle: writingStyle.dashStyle
        )
    }

    func toFavoriteSlot(id: UUID = UUID(), label: String = "") -> FavoriteToolSlot {
        FavoriteToolSlot(
            id: id,
            label: label,
            brushKind: brushKind,
            color: color,
            lineWidth: Double(lineWidth),
            isPressureSensitive: isPressureSensitive,
            dashStyle: dashStyle
        )
    }

    /// 映射全部 8 种 Apple PencilKit 原生 `PKInk.InkType`（含 `#available(iOS 26.0, *)` 芦苇笔 `.reed`）。
    /// 圆珠笔底层使用 `.monoline` 精确遵循逐点 `PKStrokePoint.size`，杜绝 `.pen` 内置速度缩细导致的落笔跳变。
    var pkInkType: PKInk.InkType {
        switch brushKind {
        case .ballpoint:
            return .monoline
        case .fountainPen:
            return .fountainPen
        case .monoline:
            return .monoline
        case .pencil:
            return .pencil
        case .highlighter:
            return .marker
        case .watercolor:
            return .watercolor
        case .crayon:
            return .crayon
        case .reed:
            if #available(iOS 26.0, *) {
                return .reed
            }
            return .fountainPen
        }
    }

    /// 构造对应的 `PKInk`：颜色严格保存纯净 RGB（`alpha = 1.0`），真实单一透明度统一存入 `PKStrokePoint.opacity`，杜绝双重透明度衰减。
    var pkInk: PKInk {
        PKInk(pkInkType, color: color.uiColor.withAlphaComponent(1.0))
    }

    /// 是否支持 Apple Pencil Pro 轴向滚转角 `rollAngle` 驱动的扁平笔锋动态切角（仅荧光笔与芦苇笔；钢笔采用圆润压感变锋消除 0px 尖刺断带）。
    var usesFlatCalligraphyNib: Bool {
        switch brushKind {
        case .highlighter, .reed:
            return true
        case .ballpoint, .fountainPen, .monoline, .pencil, .watercolor, .crayon:
            return false
        }
    }
}

/// 套索选区旋转手柄的方位（默认在选框正下方，避免与选框上方浮条撞车；贴近底部视口边缘时自动翻转至上方）。
enum LassoRotationHandleSide: Equatable, Sendable {
    case bottom
    case top
}

/// 套索当前选中态快照（供 `ios-ui` 在选区附近展示变色/复制/删除/发送 AI 浮条）。
struct CanvasLassoSelectionSnapshot: Equatable, Sendable {
    var selectedIndices: [Int]
    var contentBounds: CGRect
    var screenBounds: CGRect
    var rotationHandleSide: LassoRotationHandleSide = .bottom
    var mode: IBLassoSelectionMode = .freeform
    var selectedAnnotationCount: Int = 0

    var count: Int { selectedIndices.count }
    var isRegionSelection: Bool { mode == .rectangle }
    var hasSelectedStrokes: Bool { !selectedIndices.isEmpty }
    var hasDeletableContent: Bool { hasSelectedStrokes || selectedAnnotationCount > 0 }
}

/// 空白处笔尖长按 0.6s 上下文菜单位置请求。
struct CanvasContextMenuRequest: Equatable, Sendable {
    var screenPoint: CGPoint
    var contentPoint: CGPoint
}

/// 空白处上下文快捷菜单动作。
enum CanvasQuickContextAction: String, CaseIterable, Hashable, Sendable {
    case paste
    case pickColor
    case newTextBox
    case newTape
    case newStickyNote
    case clearCurrentLayer

    var displayName: String {
        switch self {
        case .paste: return "粘贴"
        case .pickColor: return "吸色 / 调色盘"
        case .newTextBox: return "新建文本框"
        case .newTape: return "新建记忆胶带"
        case .newStickyNote: return "新建便签"
        case .clearCurrentLayer: return "清空当前层"
        }
    }
}

// MARK: - HTML 课件贴图模型与选中快照（支持裁剪、翻转、圆角、墨印、说明文字、笔迹联动与跨滚动窗口归属）

struct HTMLCanvasImageItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    /// 持久化图片文件名（位于 `annotationsRootURL/<itemID>/html_images/` 下）。
    var imageFileName: String
    /// 未旋转基准内容坐标系外框（锚定至所属滚动卡片或页面根坐标）。
    var rect: CGRect
    /// 旋转弧度。
    var rotation: CGFloat
    /// 非破坏性归一化裁剪框（`[0,1]×[0,1]`）。
    var cropRect: CGRect
    var flipHorizontal: Bool
    var flipVertical: Bool
    var isLocked: Bool
    var zIndex: Int
    var isRoundedCorners: Bool
    var textWrapEnabled: Bool
    var captionEnabled: Bool
    var captionText: String
    /// 转换为墨印模式（去除白底并以墨迹叠色呈现，便于直接在其上批注）。
    var isInkStamp: Bool
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        imageFileName: String,
        rect: CGRect,
        rotation: CGFloat = 0,
        cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        isLocked: Bool = false,
        zIndex: Int = 0,
        isRoundedCorners: Bool = false,
        textWrapEnabled: Bool = false,
        captionEnabled: Bool = false,
        captionText: String = "",
        isInkStamp: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.imageFileName = imageFileName
        self.rect = rect
        self.rotation = rotation
        self.cropRect = cropRect
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.isLocked = isLocked
        self.zIndex = zIndex
        self.isRoundedCorners = isRoundedCorners
        self.textWrapEnabled = textWrapEnabled
        self.captionEnabled = captionEnabled
        self.captionText = captionText
        self.isInkStamp = isInkStamp
        self.updatedAt = updatedAt
    }
}

struct HTMLCanvasImageSelectionSnapshot: Equatable, Sendable {
    var item: HTMLCanvasImageItem
    /// 选中图片在当前屏幕坐标系中的无旋转包围框（供浮动操作栏智能定位）。
    var screenBounds: CGRect
    var isCropping: Bool
    var canBringForward: Bool
    var canSendBackward: Bool
}

enum HTMLCanvasImageTransformPhase: Sendable {
    case began
    case changed
    case ended
    case cancelled
}

// MARK: - Notability 级实时在线稳笔、压感速度物理建模与抬笔微钩裁剪引擎（纯值类型，零 UIKit 依赖）

/// 曲率自适应 2D One-Euro 在线稳笔滤波器：
/// - 慢速运笔自动降截止频率抑制细微手抖，高速运笔动态提频保证低滞后（~1.1pt）跟手；
/// - 基于短期轨迹窗口的双弦夹角（入射弦 `>= 2.0pt` vs 出射弦 `>= 1.8pt`）实时探测折角曲率 `kappa`，
///   遇到折角/转弯（`kappa >= 0.50`）瞬时提频并收窄最小采样间距至 `0.35pt`，绝不把汉字折笔或直角圆化。
struct OnlineInkFilter: Sendable {
    private var initialized: Bool = false
    private var filteredPos: CGPoint = .zero
    private var prevRawPos: CGPoint = .zero
    private var prevRawTimestamp: TimeInterval = 0
    private var filteredVelocity: CGVector = .zero
    private var prevAcceptedPos: CGPoint = .zero
    private var prevAcceptedWidth: CGFloat = 0
    private var recentRawPoints: [CGPoint] = []

    mutating func reset() {
        initialized = false
        filteredPos = .zero
        prevRawPos = .zero
        prevRawTimestamp = 0
        filteredVelocity = .zero
        prevAcceptedPos = .zero
        prevAcceptedWidth = 0
        recentRawPoints.removeAll(keepingCapacity: true)
    }

    mutating func markInitialAccepted(location: CGPoint, width: CGFloat) {
        prevAcceptedPos = location
        prevAcceptedWidth = width
    }

    mutating func filter(
        rawLocation: CGPoint,
        timestamp: TimeInterval,
        stabilization: CGFloat,
        bypassPositionFilter: Bool,
        isStrokeEnd: Bool = false
    ) -> (location: CGPoint, speed: CGFloat, curvature: CGFloat, dt: CGFloat) {
        if !initialized {
            initialized = true
            filteredPos = rawLocation
            prevRawPos = rawLocation
            prevRawTimestamp = timestamp
            filteredVelocity = .zero
            prevAcceptedPos = rawLocation
            recentRawPoints = [rawLocation]
            return (rawLocation, 0, 0, CGFloat(1.0 / 240.0))
        }

        let rawDt = timestamp - prevRawTimestamp
        let safeDtSeconds: Double = rawDt > 0.0001 ? rawDt : (1.0 / 240.0)
        let dt = CGFloat(min(max(safeDtSeconds, 0.001), 0.050))

        // 18Hz 速度向量一阶低通
        let rawVx = (rawLocation.x - prevRawPos.x) / dt
        let rawVy = (rawLocation.y - prevRawPos.y) / dt
        let alphaV = Self.lowPassAlpha(cutoffHz: 18.0, dt: dt)
        filteredVelocity.dx += (rawVx - filteredVelocity.dx) * alphaV
        filteredVelocity.dy += (rawVy - filteredVelocity.dy) * alphaV
        let speed = hypot(filteredVelocity.dx, filteredVelocity.dy)

        // 记录短期原始轨迹窗口（仅保留最近 16 点），避免单弦跨越拐点导致 90° 被劈成两段 45° 漏检
        if hypot(rawLocation.x - prevRawPos.x, rawLocation.y - prevRawPos.y) >= 0.25 {
            recentRawPoints.append(rawLocation)
            if recentRawPoints.count > 16 {
                recentRawPoints.removeFirst(recentRawPoints.count - 16)
            }
        }
        let curvature = Self.computeWindowCurvature(recentPoints: recentRawPoints)

        prevRawPos = rawLocation
        prevRawTimestamp = timestamp

        let s = min(max(stabilization, 0.0), 1.0)
        if bypassPositionFilter || s <= 0.001 {
            filteredPos = rawLocation
            return (rawLocation, speed, curvature, dt)
        }

        let fMin = 18.0 * (1.0 - s) * (1.0 - s) + 1.8 * s
        let beta = 0.16 - 0.11 * s
        let cutoff = fMin + beta * speed + curvature * 85.0
        var alphaPos = Self.lowPassAlpha(cutoffHz: cutoff, dt: dt)
        if isStrokeEnd {
            // 抬笔收尾时适度加速收敛至真实落点，消除边缘快画抬笔后的滤波器滞后回缩
            alphaPos = max(alphaPos, 0.85)
        }
        filteredPos = CGPoint(
            x: filteredPos.x + (rawLocation.x - filteredPos.x) * alphaPos,
            y: filteredPos.y + (rawLocation.y - filteredPos.y) * alphaPos
        )
        return (filteredPos, speed, curvature, dt)
    }

    /// 双弦夹角曲率估计：在短期轨迹上取两段相邻有效弦（出射弦 `>= 1.4pt`、入射弦 `>= 2.0pt`），
    /// 对 240Hz 微米抖动天然免疫，同时对 `>= 45°` 折笔（尤其 90° 直角、汉字折钩）100% 灵敏触发提频。
    private static func computeWindowCurvature(recentPoints: [CGPoint]) -> CGFloat {
        let count = recentPoints.count
        guard count >= 3 else { return 0 }
        let tip = recentPoints[count - 1]

        // 1. 从末端往回找第一个距末端 >= 1.4pt 的中转顶点 midIdx（构造出射弦）
        var midIdx = count - 2
        while midIdx > 0 && hypot(tip.x - recentPoints[midIdx].x, tip.y - recentPoints[midIdx].y) < 1.4 {
            midIdx -= 1
        }
        let mid = recentPoints[midIdx]
        let outDx = tip.x - mid.x
        let outDy = tip.y - mid.y
        let outLen = hypot(outDx, outDy)
        guard outLen >= 1.4, midIdx > 0 else { return 0 }

        // 2. 从 midIdx 继续往回找距 mid >= 2.0pt 的前驱点 prevIdx（构造入射弦）
        var prevIdx = midIdx - 1
        while prevIdx > 0 && hypot(mid.x - recentPoints[prevIdx].x, mid.y - recentPoints[prevIdx].y) < 2.0 {
            prevIdx -= 1
        }
        let prev = recentPoints[prevIdx]
        let inDx = mid.x - prev.x
        let inDy = mid.y - prev.y
        let inLen = hypot(inDx, inDy)
        guard inLen >= 2.0 else { return 0 }

        let cosTheta = min(max((inDx * outDx + inDy * outDy) / (inLen * outLen), -1.0), 1.0)
        return min(max((0.70 - cosTheta) / 1.20, 0.0), 1.0)
    }

    mutating func shouldAccept(
        filteredLocation: CGPoint,
        width: CGFloat,
        curvature: CGFloat,
        isStrokeEnd: Bool = false
    ) -> Bool {
        let dist = hypot(filteredLocation.x - prevAcceptedPos.x, filteredLocation.y - prevAcceptedPos.y)
        let widthChangeRatio: CGFloat = prevAcceptedWidth > 0.01
            ? abs(width - prevAcceptedWidth) / prevAcceptedWidth
            : 0
        let minSpacing: CGFloat
        if isStrokeEnd {
            minSpacing = 0.25
        } else {
            minSpacing = (curvature >= 0.50 || widthChangeRatio > 0.15) ? 0.35 : 0.75
        }
        guard dist >= minSpacing else { return false }
        prevAcceptedPos = filteredLocation
        prevAcceptedWidth = width
        return true
    }

    static func lowPassAlpha(cutoffHz: CGFloat, dt: CGFloat) -> CGFloat {
        let omega = 2.0 * CGFloat.pi * max(cutoffHz, 0.1) * dt
        return omega / (1.0 + omega)
    }
}

/// 压感 × 速度 × 起笔渐入 × 非对称宽低通 × 空间斜率限幅物理笔锋引擎。
struct InkStrokePhysics: Sendable {
    private var initialized: Bool = false
    private var smoothedSpeed: CGFloat = 0
    private var smoothedForce: CGFloat = 0.5
    private var smoothedWidth: CGFloat = 2.0
    private var prevLocation: CGPoint = .zero
    private static let tapArcLimit: CGFloat = 2.2
    private var totalArcLength: CGFloat = 0
    private var peakDotForce: CGFloat = 0

    mutating func reset() {
        initialized = false
        smoothedSpeed = 0
        smoothedForce = 0.5
        smoothedWidth = 2.0
        prevLocation = .zero
        totalArcLength = 0
        peakDotForce = 0
    }

    static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    static func velocityTaperGain(for kind: ToolBrushKind) -> CGFloat {
        switch kind {
        case .ballpoint:
            return 0.14
        case .fountainPen:
            return 0.24
        case .pencil:
            return 0.08
        case .monoline, .highlighter, .watercolor, .crayon, .reed:
            return 0.0
        }
    }

    static func entryStartFactor(for kind: ToolBrushKind) -> CGFloat {
        switch kind {
        case .ballpoint:
            return 0.88
        case .fountainPen:
            return 0.78
        case .monoline, .pencil, .highlighter, .watercolor, .crayon, .reed:
            return 1.0
        }
    }

    static func pressureMultiplier(
        forNormalizedForce force: CGFloat,
        brush: CanvasBrushConfiguration,
        curve: CanvasPressureCurve
    ) -> CGFloat {
        guard brush.isPressureSensitive && curve != .off else { return 1.0 }
        let baseM = curve.widthMultiplier(forNormalizedForce: force)
        if brush.brushKind == .fountainPen {
            return min(max(1.0 + (baseM - 1.0) * 1.18, 0.44), 1.48)
        }
        return baseM
    }

    /// 抬笔后才能区分轻点和连续书写。轻点内即便有几个抖动采样也统一用点宽，保留笔尖比例和角度。
    func finishTapIfNeeded(
        _ points: inout [UnifiedInkRibbonPoint],
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve
    ) {
        guard totalArcLength < Self.tapArcLimit, !points.isEmpty else { return }
        let width = Self.dotWidth(forPeakForce: peakDotForce, brush: brush, pressureCurve: pressureCurve)
        for index in points.indices {
            let ratio = points[index].height / points[index].width
            points[index].width = width
            points[index].height = width * ratio
        }
    }

    /// 轻点使用峰值压感驱动点宽，不受起笔渐入影响。
    static func dotWidth(
        forPeakForce peakForce: CGFloat,
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        zoom: CGFloat = 1.0
    ) -> CGFloat {
        let safeZoom = max(zoom, 0.1)
        let baseW = PencilStrokeWidthMetrics.clamped(brush.lineWidth) / safeZoom
        guard brush.isPressureSensitive && pressureCurve != .off else {
            return max(0.3, baseW)
        }
        let mp = pressureMultiplier(forNormalizedForce: peakForce, brush: brush, curve: pressureCurve)
        let clamped = min(max(mp, 0.84), 1.12)
        if brush.brushKind == .pencil {
            return max(baseW * clamped * 1.25, 1.8 / safeZoom)
        }
        return max(0.3, baseW * clamped)
    }

    private static func resolveOpacity(
        force: CGFloat,
        brush: CanvasBrushConfiguration,
        dynamicEnabled: Bool
    ) -> CGFloat {
        let rawAlpha = min(max(CGFloat(brush.color.alpha), 0.05), 1.0)
        switch brush.brushKind {
        case .highlighter:
            return min(max(rawAlpha, 0.30), 0.55)
        case .pencil:
            // 稳定浓郁石墨透明度，彻底杜绝首点轻落笔导致整条铅笔随机发白浅灰
            return min(max(rawAlpha * 0.86, 0.35), 0.92)
        case .watercolor:
            return min(max(rawAlpha * 0.72, 0.20), 0.80)
        case .ballpoint, .fountainPen, .monoline, .crayon, .reed:
            return rawAlpha
        }
    }

    private static func resolveRibbonDimensions(
        majorWidth: CGFloat,
        sample: PencilSamplePoint,
        brush: CanvasBrushConfiguration
    ) -> (width: CGFloat, height: CGFloat, azimuth: CGFloat) {
        let w = max(0.3, majorWidth)
        if brush.usesFlatCalligraphyNib {
            let aspect: CGFloat = (brush.brushKind == .highlighter) ? 0.36 : 0.38
            let h = max(0.35 * w, w * aspect)
            return (w, h, sample.azimuthAngle + sample.rollAngle)
        }
        return (w, w, sample.azimuthAngle)
    }

    mutating func step(
        sample: PencilSamplePoint,
        filteredLocation: CGPoint,
        instantSpeed: CGFloat,
        dt: CGFloat,
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        zoom: CGFloat = 1.0
    ) -> UnifiedInkRibbonPoint {
        let safeZoom = max(zoom, 0.1)
        let baseW = PencilStrokeWidthMetrics.clamped(brush.lineWidth) / safeZoom
        let dynamicEnabled = brush.isPressureSensitive && pressureCurve != .off

        // 首帧硬件预估力兜底，防止首帧估算偏小导致起笔缩成针尖
        let effectiveForce: CGFloat = (!initialized && sample.isForceEstimated && sample.hasForceSensor)
            ? max(sample.normalizedForce, 0.12)
            : sample.normalizedForce

        let stepDist: CGFloat
        if !initialized {
            stepDist = 0
            smoothedSpeed = min(instantSpeed, 140.0)
            // 圆头书写笔的首帧压力可能只是短促峰值，后续实测压力由低通滤波逐步接入。
            let tapered = Self.entryStartFactor(for: brush.brushKind) < 1
            smoothedForce = tapered && sample.hasForceSensor ? min(effectiveForce, 0.08) : effectiveForce
            totalArcLength = 0
            peakDotForce = effectiveForce
            prevLocation = filteredLocation
        } else {
            stepDist = hypot(filteredLocation.x - prevLocation.x, filteredLocation.y - prevLocation.y)
            totalArcLength += stepDist
            if totalArcLength < Self.tapArcLimit {
                peakDotForce = max(peakDotForce, effectiveForce)
            }
            let alphaSpeed = OnlineInkFilter.lowPassAlpha(cutoffHz: 9.0, dt: dt)
            smoothedSpeed += (instantSpeed - smoothedSpeed) * alphaSpeed
            let alphaForce = OnlineInkFilter.lowPassAlpha(cutoffHz: 32.0, dt: dt)
            smoothedForce += (effectiveForce - smoothedForce) * alphaForce
        }

        let mPressure = Self.pressureMultiplier(
            forNormalizedForce: smoothedForce,
            brush: brush,
            curve: pressureCurve
        )
        let etaVel = dynamicEnabled ? Self.velocityTaperGain(for: brush.brushKind) : 0.0
        let uv = Self.smoothstep((smoothedSpeed - 120.0) / 980.0)
        let mVelocity = 1.0 - etaVel * uv

        let lEntry = min(max(baseW * 2.2, 3.0 / safeZoom), 8.0 / safeZoom)
        let mStart = dynamicEnabled ? Self.entryStartFactor(for: brush.brushKind) : 1.0
        let mEntry = mStart + (1.0 - mStart) * Self.smoothstep(totalArcLength / max(lEntry, 0.001))

        let tiltBoost: CGFloat
        if brush.brushKind == .pencil || brush.brushKind == .crayon || brush.brushKind == .watercolor {
            let tiltFactor = max(0, 1 - sample.altitudeAngle / (.pi / 2))
            tiltBoost = 1.0 + tiltFactor * 0.85
        } else {
            tiltBoost = 1.0
        }

        let minDynamicWidth: CGFloat
        if dynamicEnabled && (pressureCurve == .standard || pressureCurve == .gentle) {
            // 为标准与柔和压感提供饱满保底线宽（绝不压成细毛线，同时不反向撑粗用户刻意调细的 <0.9pt 笔宽）
            minDynamicWidth = min(baseW, max(baseW * 0.56, 0.9 / safeZoom))
        } else {
            minDynamicWidth = 0.3
        }

        let wTarget: CGFloat
        if brush.brushKind == .pencil {
            wTarget = max(baseW * mPressure * mVelocity * mEntry * tiltBoost * 1.25, max(1.8 / safeZoom, minDynamicWidth))
        } else {
            wTarget = max(minDynamicWidth, baseW * mPressure * mVelocity * mEntry * tiltBoost)
        }

        if !initialized {
            smoothedWidth = wTarget
            initialized = true
        } else {
            // 非对称宽低通：加粗柔和 22Hz、提笔收锋敏捷 48Hz
            let fcWidth: CGFloat = (wTarget >= smoothedWidth) ? 22.0 : 48.0
            let alphaW = OnlineInkFilter.lowPassAlpha(cutoffHz: fcWidth, dt: dt)
            var nextW = smoothedWidth + (wTarget - smoothedWidth) * alphaW

            // 空间斜率限幅：彻底消灭局部糖葫芦鼓包或骤缩阶梯
            let maxDeltaW = max(0.38 * stepDist, 0.14 * baseW)
            nextW = min(max(nextW, smoothedWidth - maxDeltaW), smoothedWidth + maxDeltaW)
            smoothedWidth = max(minDynamicWidth, nextW)
        }

        prevLocation = filteredLocation

        let dims = Self.resolveRibbonDimensions(majorWidth: smoothedWidth, sample: sample, brush: brush)
        let opacity = Self.resolveOpacity(force: smoothedForce, brush: brush, dynamicEnabled: dynamicEnabled)
        return UnifiedInkRibbonPoint(
            location: filteredLocation,
            width: dims.width,
            height: dims.height,
            azimuth: dims.azimuth,
            opacity: opacity
        )
    }

    /// 非破坏性预测尾段物理演进：严格沿当前已滤波速度与线宽外推，与实笔干段无缝零跳变衔接。
    func previewPredicted(
        _ predicted: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        zoom: CGFloat = 1.0
    ) -> [UnifiedInkRibbonPoint] {
        guard !predicted.isEmpty else { return [] }
        var copy = self
        var lastLoc = copy.prevLocation
        var result: [UnifiedInkRibbonPoint] = []
        result.reserveCapacity(predicted.count)
        let dt = CGFloat(1.0 / 240.0)
        for sample in predicted {
            let d = hypot(sample.location.x - lastLoc.x, sample.location.y - lastLoc.y)
            let instSpeed = d / dt
            let stepped = copy.step(
                sample: sample,
                filteredLocation: sample.location,
                instantSpeed: instSpeed,
                dt: dt,
                brush: brush,
                pressureCurve: pressureCurve,
                zoom: zoom
            )
            result.append(stepped)
            lastLoc = sample.location
        }
        return result
    }
}

/// 抬笔尾端微钩裁剪器（仅在 `.ended` 裁除最后 35ms / 10pt / 最多 4 点中的极低力拖尾与低力折返微钩，绝不改写保留点）：
/// - 短笔（`< 5` 点或 `< 14pt`）、图形吸附、直尺笔迹及无压感设备（USB-C）一律豁免；
/// - 高力正常折笔（如写数字 `2`、`V`、`Z`）与顺滑提锋均 100% 保留。
enum StrokeTailTrimmer {
    static func trimmedCount(
        samples: [PencilSamplePoint],
        isSnapped: Bool,
        isRuler: Bool
    ) -> Int {
        let count = samples.count
        guard count >= 5, !isSnapped, !isRuler else { return count }
        guard samples.first?.hasForceSensor == true else { return count }

        var totalArc: CGFloat = 0
        for i in 1..<count {
            totalArc += hypot(
                samples[i].location.x - samples[i - 1].location.x,
                samples[i].location.y - samples[i - 1].location.y
            )
        }
        guard totalArc >= 14.0 else { return count }

        // 主体（前 75%）原始硬件压感中位数
        let bodyCount = max(3, Int(floor(Double(count) * 0.75)))
        let bodyForces = samples[0..<bodyCount].map(\.rawNormalizedForce).sorted()
        let bodyMedianForce = bodyForces[bodyForces.count / 2]

        // 定位尾窗：最后 35ms、距终点 <= 10.0pt、最多最后 4 个点
        let lastTimestamp = samples[count - 1].timestamp
        var tailWindowStart = count - 1
        var distFromEnd: CGFloat = 0
        var scannedTailPoints = 1
        while tailWindowStart > 2 && scannedTailPoints < 4 {
            let candidate = tailWindowStart - 1
            let seg = hypot(
                samples[tailWindowStart].location.x - samples[candidate].location.x,
                samples[tailWindowStart].location.y - samples[candidate].location.y
            )
            if (lastTimestamp - samples[candidate].timestamp) <= 0.035 && (distFromEnd + seg) <= 10.0 {
                distFromEnd += seg
                tailWindowStart = candidate
                scannedTailPoints += 1
            } else {
                break
            }
        }

        // 规则 A：仅裁除真正近零力残余电容幽灵尾点（<= 2 点且总长 <= 3.0pt），
        // 绝不误剪沿主体方向顺滑前冲或滑向屏幕边缘的正常收锋。
        let lowForceThresholdA = min(0.002, 0.06 * bodyMedianForce)
        var finalCount = count
        var trimmedByA = 0
        var trimmedArcA: CGFloat = 0
        while finalCount > max(tailWindowStart, 2) && trimmedByA < 2 {
            let lastIdx = finalCount - 1
            let fCur = samples[lastIdx].rawNormalizedForce
            let fPrev = samples[lastIdx - 1].rawNormalizedForce
            guard fCur < lowForceThresholdA && fCur <= fPrev + 0.001 else { break }
            let segDx = samples[lastIdx].location.x - samples[lastIdx - 1].location.x
            let segDy = samples[lastIdx].location.y - samples[lastIdx - 1].location.y
            let segLen = hypot(segDx, segDy)
            if trimmedArcA + segLen > 3.0 { break }
            // 若尾段仍有真实微压感（>= 0.0012）且与前段几乎共线（>= cos 32°），属于顺势提锋/贴边出锋，保留！
            if fCur >= 0.0012 && segLen >= 0.4 && lastIdx >= 2 {
                let prevDx = samples[lastIdx - 1].location.x - samples[lastIdx - 2].location.x
                let prevDy = samples[lastIdx - 1].location.y - samples[lastIdx - 2].location.y
                let prevLen = hypot(prevDx, prevDy)
                if prevLen >= 0.4 {
                    let cosTheta = (prevDx * segDx + prevDy * segDy) / (prevLen * segLen)
                    if cosTheta >= 0.85 { break }
                }
            }
            finalCount -= 1
            trimmedByA += 1
            trimmedArcA += segLen
        }

        // 规则 B：尾窗内近零力且相对前段主体切线折返 > 48°（cos 48° ≈ 0.669）的抬笔急钩
        let lowForceThresholdB = max(0.010, 0.14 * bodyMedianForce)
        let scanStart = max(tailWindowStart, 2)
        if scanStart < finalCount {
            for k in scanStart..<finalCount {
                let fCur = samples[k].rawNormalizedForce
                guard fCur < lowForceThresholdB else { continue }
                let stepDx = samples[k].location.x - samples[k - 1].location.x
                let stepDy = samples[k].location.y - samples[k - 1].location.y
                let stepLen = hypot(stepDx, stepDy)
                guard stepLen >= 0.4 else { continue }

                // 在 k-1 之前寻找累计弧长 4~12pt 的主体参考锚点计算主体切向
                var anchorIdx = k - 1
                var backArc: CGFloat = 0
                while anchorIdx > 0 && backArc < 4.0 {
                    let prevIdx = anchorIdx - 1
                    backArc += hypot(
                        samples[anchorIdx].location.x - samples[prevIdx].location.x,
                        samples[anchorIdx].location.y - samples[prevIdx].location.y
                    )
                    anchorIdx = prevIdx
                    if backArc >= 10.0 { break }
                }
                guard backArc >= 2.0 else { continue }
                let bodyDx = samples[k - 1].location.x - samples[anchorIdx].location.x
                let bodyDy = samples[k - 1].location.y - samples[anchorIdx].location.y
                let bodyLen = hypot(bodyDx, bodyDy)
                guard bodyLen >= 2.0 else { continue }

                let cosTheta = (bodyDx * stepDx + bodyDy * stepDy) / (bodyLen * stepLen)
                if cosTheta < 0.669 {
                    finalCount = k
                    break
                }
            }
        }

        return max(2, min(finalCount, count))
    }
}

// MARK: - 跨画布共享单笔物理与稳笔会话（HTML / PDF / 空白纸张 / 无限白板 100% 唯一真实笔迹核心）

/// 落盘 `PKStroke` 笔宽与透明度编码契约：
/// - `.directUnifiedRenderer`：HTML 课件画布（`UnifiedInkRenderer` 直接把 `PKStrokePoint.size` 作为可见直径、`PKInk.color` 恒为 alpha=1 纯色、透明度存入 `PKStrokePoint.opacity`）。
/// - `.nativePencilKit`：PDF / 空白纸张 / 无限白板原生 `PKCanvasView` / `PageRenderer` / `InkVectors`（使用 `InkRestyle.pointSize` 换算 `2 + w/2`，彻底根除 `size.width <= 2` 落盘后 0px 隐形问题，并按 PencilKit 规则写入有效透明度）。
enum StrokePointEncoding: Sendable {
    case directUnifiedRenderer
    case nativePencilKit
}

extension CanvasPressureCurve {
    init(ibCurve: IBPressureCurve) {
        self = CanvasPressureCurve(rawValue: ibCurve.rawValue) ?? .standard
    }
}

/// HTML 与 PDF / 空白纸张 / 无限白板 100% 共用的单笔在线稳笔、物理压感、Draw & Hold 与收尾去钩会话。
struct UnifiedInkStrokeSession: Sendable {
    struct MoveOutcome {
        var snappedShape: SnappedShape?
        var alignedAnglePoint: CGPoint?
        var previousRibbonCount: Int
        var coalescedRibbonPoints: [UnifiedInkRibbonPoint]
        var predictedRibbonPoints: [UnifiedInkRibbonPoint]
        var coalescedSamples: [PencilSamplePoint]
    }

    struct DrawHoldOutcome {
        var shape: SnappedShape
        var startPoint: CGPoint
        var alignedAnglePoint: CGPoint?
    }

    struct CompletedStroke {
        var samples: [PencilSamplePoint]
        var ribbonPoints: [UnifiedInkRibbonPoint]
        var snappedShape: SnappedShape?
        var snappedStart: CGPoint
    }

    private(set) var activeStrokeSamples: [PencilSamplePoint] = []
    private(set) var activeRibbonPoints: [UnifiedInkRibbonPoint] = []
    private var onlineInkFilter = OnlineInkFilter()
    private var strokePhysics = InkStrokePhysics()
    private(set) var activeSnappedShape: SnappedShape?
    private(set) var activeSnappedStart: CGPoint = .zero
    private var lastLineAlignmentDegrees: Int?

    var isActive: Bool { !activeStrokeSamples.isEmpty || !activeRibbonPoints.isEmpty }

    mutating func reset() {
        activeStrokeSamples.removeAll(keepingCapacity: true)
        activeRibbonPoints.removeAll(keepingCapacity: true)
        onlineInkFilter.reset()
        strokePhysics.reset()
        activeSnappedShape = nil
        activeSnappedStart = .zero
        lastLineAlignmentDegrees = nil
    }

    mutating func begin(
        samples: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        stabilization: CGFloat,
        bypassPositionFilter: Bool
    ) -> (ribbonPoints: [UnifiedInkRibbonPoint], samples: [PencilSamplePoint]) {
        reset()
        appendFiltered(
            samples,
            brush: brush,
            pressureCurve: pressureCurve,
            stabilization: stabilization,
            bypassPositionFilter: bypassPositionFilter,
            isStrokeStart: true,
            isStrokeEnd: false
        )
        return (activeRibbonPoints, activeStrokeSamples)
    }

    mutating func move(
        coalesced: [PencilSamplePoint],
        predicted: [PencilSamplePoint],
        primary: PencilSamplePoint,
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        stabilization: CGFloat,
        bypassPositionFilter: Bool,
        viewportBounds: CGRect
    ) -> MoveOutcome {
        if var snapped = activeSnappedShape {
            let cur = primary.location
            var alignedPoint: CGPoint?
            switch snapped {
            case .line(let start, _):
                let aligned = CanvasStrokeEngine.snapLine45Degrees(from: start, to: cur)
                snapped = .line(aligned.start, aligned.end)
                if let deg = aligned.snappedAngleDegrees, deg != lastLineAlignmentDegrees {
                    lastLineAlignmentDegrees = deg
                    alignedPoint = aligned.end
                } else if aligned.snappedAngleDegrees == nil {
                    lastLineAlignmentDegrees = nil
                }
            case .arrow(let tail, _, let head):
                let aligned = CanvasStrokeEngine.snapLine45Degrees(from: tail, to: cur)
                snapped = .arrow(aligned.start, aligned.end, head: head)
                if let deg = aligned.snappedAngleDegrees, deg != lastLineAlignmentDegrees {
                    lastLineAlignmentDegrees = deg
                    alignedPoint = aligned.end
                } else if aligned.snappedAngleDegrees == nil {
                    lastLineAlignmentDegrees = nil
                }
            case .curve(let start, let oldMid, let oldEnd):
                let oldDx = oldEnd.x - start.x
                let oldDy = oldEnd.y - start.y
                let oldChord = hypot(oldDx, oldDy)
                let newDx = cur.x - start.x
                let newDy = cur.y - start.y
                let newChord = hypot(newDx, newDy)
                if oldChord > 4, newChord > 4 {
                    let oldMidX = (start.x + oldEnd.x) * 0.5
                    let oldMidY = (start.y + oldEnd.y) * 0.5
                    let ux = oldDx / oldChord, uy = oldDy / oldChord
                    let nx = -uy, ny = ux
                    let bulgeAlong = ((oldMid.x - oldMidX) * ux + (oldMid.y - oldMidY) * uy) / oldChord
                    let bulgePerp = ((oldMid.x - oldMidX) * nx + (oldMid.y - oldMidY) * ny) / oldChord
                    let nux = newDx / newChord, nuy = newDy / newChord
                    let nnx = -nuy, nny = nux
                    let newMidBaseX = (start.x + cur.x) * 0.5
                    let newMidBaseY = (start.y + cur.y) * 0.5
                    let updatedMid = CGPoint(
                        x: newMidBaseX + (nux * bulgeAlong + nnx * bulgePerp) * newChord,
                        y: newMidBaseY + (nuy * bulgeAlong + nny * bulgePerp) * newChord
                    )
                    snapped = .curve(start: start, mid: updatedMid, end: cur)
                }
            default:
                break
            }
            activeSnappedShape = snapped
            return MoveOutcome(
                snappedShape: snapped,
                alignedAnglePoint: alignedPoint,
                previousRibbonCount: activeRibbonPoints.count,
                coalescedRibbonPoints: activeRibbonPoints,
                predictedRibbonPoints: [],
                coalescedSamples: activeStrokeSamples
            )
        }

        let prevCount = activeRibbonPoints.count
        appendFiltered(
            coalesced,
            brush: brush,
            pressureCurve: pressureCurve,
            stabilization: stabilization,
            bypassPositionFilter: bypassPositionFilter,
            isStrokeStart: false,
            isStrokeEnd: false
        )
        let safePredicted: [PencilSamplePoint]
        if let lastLoc = activeRibbonPoints.last?.location {
            safePredicted = NotabilityOverlayView.clampPredictedSamplesForEdgeAndOvershoot(
                predicted,
                from: lastLoc,
                in: viewportBounds
            )
        } else {
            safePredicted = []
        }
        let predictedRibbon = strokePhysics.previewPredicted(
            safePredicted,
            brush: brush,
            pressureCurve: pressureCurve
        )
        return MoveOutcome(
            snappedShape: nil,
            alignedAnglePoint: nil,
            previousRibbonCount: prevCount,
            coalescedRibbonPoints: activeRibbonPoints,
            predictedRibbonPoints: predictedRibbon,
            coalescedSamples: activeStrokeSamples
        )
    }

    mutating func applyDrawAndHold(
        at sample: PencilSamplePoint,
        fallbackSamples: [PencilSamplePoint],
        holdSnapMode: PencilHoldSnapMode
    ) -> DrawHoldOutcome? {
        guard holdSnapMode != .off else { return nil }
        let sourceSamples = activeStrokeSamples.count >= 4 ? activeStrokeSamples : fallbackSamples
        guard sourceSamples.count >= 4 else { return nil }

        let rawPoints = sourceSamples.map(\.location)
        let box = ShapeRecognizer.bounds(of: rawPoints)
        guard hypot(box.width, box.height) >= 30.0 else { return nil }
        guard var recognized = ShapeRecognizer.recognize(rawPoints) else { return nil }

        // 彻底禁用 .polyline 开折线吸附，杜绝中文折笔/数字误判为折线
        if case .polyline = recognized { return nil }
        if holdSnapMode == .straightLinesOnly {
            switch recognized {
            case .line, .curve:
                break
            default:
                return nil
            }
        }

        var alignedPoint: CGPoint?
        if case .line(let a, let b) = recognized {
            let snapped = CanvasStrokeEngine.snapLine45Degrees(from: a, to: b)
            recognized = .line(snapped.start, snapped.end)
            if let deg = snapped.snappedAngleDegrees {
                lastLineAlignmentDegrees = deg
                alignedPoint = snapped.end
            }
        }

        let start = sourceSamples.first?.location ?? sample.location
        activeSnappedShape = recognized
        activeSnappedStart = start
        return DrawHoldOutcome(shape: recognized, startPoint: start, alignedAnglePoint: alignedPoint)
    }

    mutating func end(
        coalesced: [PencilSamplePoint],
        primary: PencilSamplePoint,
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        stabilization: CGFloat,
        bypassPositionFilter: Bool,
        isRuler: Bool
    ) -> CompletedStroke {
        if !coalesced.isEmpty {
            appendFiltered(
                coalesced,
                brush: brush,
                pressureCurve: pressureCurve,
                stabilization: stabilization,
                bypassPositionFilter: bypassPositionFilter,
                isStrokeStart: false,
                isStrokeEnd: true
            )
        } else if let lastLoc = activeRibbonPoints.last?.location {
            let dx = primary.location.x - lastLoc.x
            let dy = primary.location.y - lastLoc.y
            let gap = hypot(dx, dy)
            let hasValidContact = !primary.hasForceSensor || primary.rawNormalizedForce >= 0.0015
            var isForward = true
            if activeRibbonPoints.count >= 2, gap >= 0.35 {
                let prevLoc = activeRibbonPoints[activeRibbonPoints.count - 2].location
                let pdx = lastLoc.x - prevLoc.x
                let pdy = lastLoc.y - prevLoc.y
                let plen = hypot(pdx, pdy)
                if plen >= 0.35 {
                    isForward = ((pdx * dx + pdy * dy) / (plen * gap)) >= 0.50
                }
            }
            if hasValidContact && isForward && gap >= 0.35 && gap <= 10.0 {
                appendFiltered(
                    [primary],
                    brush: brush,
                    pressureCurve: pressureCurve,
                    stabilization: stabilization,
                    bypassPositionFilter: bypassPositionFilter,
                    isStrokeStart: false,
                    isStrokeEnd: true
                )
            }
        }

        // P2 抬笔微钩裁剪：仅删尾窗极低力拖尾/折返微钩，同步截断样本与物理控制点，零改写保留点
        let keepCount = StrokeTailTrimmer.trimmedCount(
            samples: activeStrokeSamples,
            isSnapped: activeSnappedShape != nil,
            isRuler: isRuler
        )
        if keepCount < activeStrokeSamples.count && keepCount <= activeRibbonPoints.count {
            activeStrokeSamples = Array(activeStrokeSamples.prefix(keepCount))
            activeRibbonPoints = Array(activeRibbonPoints.prefix(keepCount))
        }

        strokePhysics.finishTapIfNeeded(&activeRibbonPoints, brush: brush, pressureCurve: pressureCurve)

        let completed = CompletedStroke(
            samples: activeStrokeSamples,
            ribbonPoints: activeRibbonPoints,
            snappedShape: activeSnappedShape,
            snappedStart: activeSnappedStart
        )
        reset()
        return completed
    }

    private mutating func appendFiltered(
        _ incoming: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve,
        stabilization: CGFloat,
        bypassPositionFilter: Bool,
        isStrokeStart: Bool,
        isStrokeEnd: Bool
    ) {
        guard !incoming.isEmpty else { return }
        let lastIncomingIdx = incoming.count - 1

        for (idx, raw) in incoming.enumerated() {
            let isFinalSample = isStrokeEnd && (idx == lastIncomingIdx)
            let filtered = onlineInkFilter.filter(
                rawLocation: raw.location,
                timestamp: raw.timestamp,
                stabilization: stabilization,
                bypassPositionFilter: bypassPositionFilter,
                isStrokeEnd: isFinalSample
            )
            let ribbon = strokePhysics.step(
                sample: raw,
                filteredLocation: filtered.location,
                instantSpeed: filtered.speed,
                dt: filtered.dt,
                brush: brush,
                pressureCurve: pressureCurve
            )

            if activeRibbonPoints.isEmpty && isStrokeStart && idx == 0 {
                onlineInkFilter.markInitialAccepted(location: ribbon.location, width: ribbon.width)
            } else if !onlineInkFilter.shouldAccept(
                filteredLocation: filtered.location,
                width: ribbon.width,
                curvature: filtered.curvature,
                isStrokeEnd: isFinalSample
            ) {
                continue
            }

            var acceptedSample = raw
            acceptedSample.location = filtered.location
            activeStrokeSamples.append(acceptedSample)
            activeRibbonPoints.append(ribbon)
        }
    }
}

// MARK: - 核心笔迹构造、角度吸附与擦除数学引擎

enum CanvasStrokeEngine {

    /// 计算带压感曲线（支持 standard / gentle / sensitive / off 四档）与 `rollAngle` 扁平切角特征的单点笔宽尺寸与单一透明度。
    /// 实时预览（`LiveStrokePreviewView`）与落盘 `PKStroke` 100% 共用此唯一指标函数，杜绝宽窄与深浅差异。
    static func strokePointMetrics(
        sample: PencilSamplePoint,
        brush: CanvasBrushConfiguration,
        zoom: CGFloat,
        pressureCurve: CanvasPressureCurve = .standard
    ) -> (size: CGSize, azimuth: CGFloat, opacity: CGFloat) {
        let safeZoom = max(zoom, 0.1)
        let baseWidth = PencilStrokeWidthMetrics.clamped(brush.lineWidth) / safeZoom

        let pressureMultiplier: CGFloat
        if brush.isPressureSensitive && pressureCurve != .off {
            pressureMultiplier = pressureCurve.widthMultiplier(forNormalizedForce: sample.normalizedForce)
        } else {
            pressureMultiplier = 1.0
        }

        // 铅笔、蜡笔与水彩受笔杆倾角（侧锋）拓宽影响
        let tiltBoost: CGFloat
        if brush.brushKind == .pencil || brush.brushKind == .crayon || brush.brushKind == .watercolor {
            let tiltFactor = max(0, 1 - sample.altitudeAngle / (.pi / 2))
            tiltBoost = 1.0 + tiltFactor * 0.85
        } else {
            tiltBoost = 1.0
        }

        let major: CGFloat
        if brush.brushKind == .pencil {
            major = max(baseWidth * pressureMultiplier * tiltBoost * 1.25, 1.8 / safeZoom)
        } else {
            major = max(0.3, baseWidth * pressureMultiplier * tiltBoost)
        }

        let minor: CGFloat
        let effectiveAzimuth: CGFloat
        if brush.usesFlatCalligraphyNib {
            let aspect: CGFloat = (brush.brushKind == .highlighter) ? 0.36 : 0.38
            minor = max(0.35 * major, major * aspect)
            // Apple Pencil Pro 轴向滚转角 rollAngle 实时驱动扁平笔锋切角旋转
            effectiveAzimuth = sample.azimuthAngle + sample.rollAngle
        } else {
            minor = major
            effectiveAzimuth = sample.azimuthAngle
        }

        // 单一真实透明度（PKInk.color 恒为 alpha=1.0 纯色，严禁任何双重乘法衰减）
        let rawAlpha = min(max(CGFloat(brush.color.alpha), 0.05), 1.0)
        let opacity: CGFloat
        switch brush.brushKind {
        case .highlighter:
            opacity = min(max(rawAlpha, 0.30), 0.55)
        case .pencil:
            opacity = min(max(rawAlpha * 0.86, 0.35), 0.92)
        case .watercolor:
            opacity = min(max(rawAlpha * 0.72, 0.20), 0.80)
        case .ballpoint, .fountainPen, .monoline, .crayon, .reed:
            opacity = rawAlpha
        }
        return (CGSize(width: major, height: minor), effectiveAzimuth, opacity)
    }

    /// 将实时采样点 1:1 映射为 `PKStrokePoint`（严格复用 `strokePointMetrics` 零覆写，确保与实时预览逐像素同源）。
    private static func makePKStrokePoint(
        contentLocation: CGPoint,
        timeOffset: TimeInterval,
        sample: PencilSamplePoint,
        brush: CanvasBrushConfiguration,
        zoom: CGFloat,
        pressureCurve: CanvasPressureCurve
    ) -> PKStrokePoint {
        let safeZoom = max(zoom, 0.1)
        let metrics = strokePointMetrics(sample: sample, brush: brush, zoom: safeZoom, pressureCurve: pressureCurve)

        return PKStrokePoint(
            location: contentLocation,
            timeOffset: timeOffset,
            size: metrics.size,
            opacity: metrics.opacity,
            force: 1.0,
            azimuth: metrics.azimuth,
            altitude: .pi / 2,
            secondaryScale: 1.0
        )
    }

    /// 直接基于实时物理管线产出的 `UnifiedInkRibbonPoint` 1:1 零改写构造 `PKStroke`（保证抬笔前后 0.00px 视觉一致性）。
    /// - `.directUnifiedRenderer`（默认，HTML 课件画布）：直接写入可见直径，颜色 alpha=1，透明度存点位。
    /// - `.nativePencilKit`（PDF / 空白纸张 / 无限白板）：经 `InkRestyle.pointSize` 换算 PencilKit 原生 `size`（确保 `.monoline` 永不为 0px 隐形），
    ///   并按 PencilKit / `EvenHighlights` / `InkVectors` 契约编码透明度与单点轻点。
    static func makePKStrokes(
        fromRibbonPoints ribbonPoints: [UnifiedInkRibbonPoint],
        samples: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        transform: InkAnchorTransform,
        encoding: StrokePointEncoding = .directUnifiedRenderer
    ) -> [PKStroke] {
        guard !ribbonPoints.isEmpty else { return [] }
        let zoom = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        let t0 = samples.first?.timestamp ?? 0
        let creationDate = Date()

        let resolvedInk: PKInk
        let nativeInkType: PKInk.InkType
        let usesPointOpacity: Bool
        switch encoding {
        case .directUnifiedRenderer:
            nativeInkType = brush.pkInkType
            resolvedInk = brush.pkInk
            usesPointOpacity = true
        case .nativePencilKit:
            let baseOpacity = ribbonPoints.first?.opacity ?? min(max(CGFloat(brush.color.alpha), 0.05), 1.0)
            switch brush.brushKind {
            case .ballpoint, .fountainPen, .monoline:
                // HTML 的圆珠笔/钢笔/等宽笔均为圆头压感变锋丝带；在 PencilKit 中统一落盘为 .monoline，
                // 避免 Apple .pen 速度缩细或 .fountainPen 扁椭圆失真，同时保证 InkVectors 矢量导出与 2+w/2 永不隐形。
                nativeInkType = .monoline
                resolvedInk = PKInk(.monoline, color: brush.color.uiColor.withAlphaComponent(min(max(baseOpacity, 0.05), 1.0)))
                usesPointOpacity = false
            case .highlighter:
                nativeInkType = .marker
                let markerAlpha = min(max(baseOpacity, 0.30), 0.55)
                resolvedInk = PKInk(.marker, color: brush.color.uiColor.withAlphaComponent(markerAlpha))
                usesPointOpacity = false
            case .pencil, .crayon, .watercolor:
                nativeInkType = brush.pkInkType
                resolvedInk = PKInk(nativeInkType, color: brush.color.uiColor.withAlphaComponent(1.0))
                usesPointOpacity = true
            case .reed:
                nativeInkType = brush.pkInkType
                resolvedInk = PKInk(nativeInkType, color: brush.color.uiColor.withAlphaComponent(min(max(baseOpacity, 0.05), 1.0)))
                usesPointOpacity = false
            }
        }

        func makePoint(ribbon: UnifiedInkRibbonPoint, timeOffset: TimeInterval, sampleAltitude: CGFloat) -> PKStrokePoint {
            let contentLoc = ribbon.location.applying(transform.screenToContent)
            switch encoding {
            case .directUnifiedRenderer:
                return PKStrokePoint(
                    location: contentLoc,
                    timeOffset: timeOffset,
                    size: CGSize(width: max(0.3, ribbon.width) / zoom, height: max(0.3, ribbon.height) / zoom),
                    opacity: ribbon.opacity,
                    force: 1.0,
                    azimuth: ribbon.azimuth,
                    altitude: .pi / 2,
                    secondaryScale: 1.0
                )
            case .nativePencilKit:
                let pointOpacity: CGFloat = usesPointOpacity ? min(max(ribbon.opacity, 0.05), 1.0) : 1.0
                let minVisibleBreadth: CGFloat = (nativeInkType == .monoline) ? 0.08 : 0.25
                let visiblePageBreadth = max(minVisibleBreadth, ribbon.width / zoom)
                let pkSize = InkRestyle.pointSize(for: nativeInkType, drawing: visiblePageBreadth, opacity: pointOpacity)
                let altitude: CGFloat = usesPointOpacity ? min(max(sampleAltitude, 0.12), .pi / 2) : (.pi / 2)
                return PKStrokePoint(
                    location: contentLoc,
                    timeOffset: timeOffset,
                    size: pkSize,
                    opacity: pointOpacity,
                    force: 1.0,
                    azimuth: ribbon.azimuth,
                    altitude: altitude,
                    secondaryScale: 1.0
                )
            }
        }

        let indexedRibbons: [(ribbon: UnifiedInkRibbonPoint, timeOffset: TimeInterval, altitude: CGFloat)]
        if encoding == .directUnifiedRenderer, ribbonPoints.count == 1, let only = ribbonPoints.first {
            // HTML 端单点轻点（小数点/句号）：+0.04pt 微偏移共享精确峰值宽与透明度，0.00px 无跳变
            var second = only
            second.location = CGPoint(x: only.location.x + 0.04, y: only.location.y + 0.04)
            let alt = samples.first?.altitudeAngle ?? (.pi / 2)
            indexedRibbons = [(only, 0, alt), (second, 0.006, alt)]
        } else {
            indexedRibbons = ribbonPoints.enumerated().map { idx, rp in
                let ts = idx < samples.count ? max(0, samples[idx].timestamp - t0) : Double(idx) * 0.004
                let alt = idx < samples.count ? samples[idx].altitudeAngle : (.pi / 2)
                return (rp, ts, alt)
            }
        }

        if brush.dashStyle == .solid {
            var controlPoints = indexedRibbons.map {
                makePoint(ribbon: $0.ribbon, timeOffset: $0.timeOffset, sampleAltitude: $0.altitude)
            }
            // PencilKit 与 InkVectors 会把“多点重合在同一点 (<0.01pt)”视作空笔迹，而单点 PKStroke 绘制为圆润墨点；
            // 高倍缩放下轻点可能落入同一点，收拢为单点即可确保 100% 可见圆点。
            if encoding == .nativePencilKit, controlPoints.count > 1, let first = controlPoints.first {
                let isColocated = controlPoints.allSatisfy {
                    abs($0.location.x - first.location.x) < 0.02 && abs($0.location.y - first.location.y) < 0.02
                }
                if isColocated {
                    let widest = controlPoints.max(by: { $0.size.width < $1.size.width }) ?? first
                    controlPoints = [widest]
                }
            }
            let path = PKStrokePath(controlPoints: controlPoints, creationDate: creationDate)
            return [PKStroke(ink: resolvedInk, path: path, transform: .identity)]
        }

        // 虚线 / 点线：先在屏幕坐标计算物理步长并下限保护，再除以 zoom 映射到内容坐标，保证任意缩放下与实时预览 1:1 对齐
        let baseScreenWidth = PencilStrokeWidthMetrics.clamped(brush.lineWidth)
        let screenPattern = brush.dashStyle.dashPattern(forLineWidth: Double(baseScreenWidth))
        let screenDash = max(CGFloat(screenPattern.first ?? Double(baseScreenWidth * 3)), 1.5)
        let screenGap = max(CGFloat(screenPattern.last ?? Double(baseScreenWidth * 2)), 2.0)
        let dashLength = screenDash / zoom
        let gapLength = screenGap / zoom
        let contentItems: [(loc: CGPoint, ribbon: UnifiedInkRibbonPoint)] = indexedRibbons.map { item in
            var uniformRibbon = item.ribbon
            uniformRibbon.width = baseScreenWidth
            if !brush.usesFlatCalligraphyNib {
                uniformRibbon.height = baseScreenWidth
            }
            return (item.ribbon.location.applying(transform.screenToContent), uniformRibbon)
        }

        let runs = splitRibbonIntoDashRuns(contentItems, dashLength: dashLength, gapLength: gapLength)
        let defaultAlt = samples.first?.altitudeAngle ?? (.pi / 2)
        let strokes: [PKStroke] = runs.enumerated().compactMap { runIdx, run in
            guard run.count >= 2 else { return nil }
            let pts = run.enumerated().map { idx, item -> PKStrokePoint in
                switch encoding {
                case .directUnifiedRenderer:
                    return PKStrokePoint(
                        location: item.loc,
                        timeOffset: Double(idx) * 0.004,
                        size: CGSize(width: max(0.3, item.ribbon.width) / zoom, height: max(0.3, item.ribbon.height) / zoom),
                        opacity: item.ribbon.opacity,
                        force: 1.0,
                        azimuth: item.ribbon.azimuth,
                        altitude: .pi / 2,
                        secondaryScale: 1.0
                    )
                case .nativePencilKit:
                    let pointOpacity: CGFloat = usesPointOpacity ? min(max(item.ribbon.opacity, 0.05), 1.0) : 1.0
                    let minVisibleBreadth: CGFloat = (nativeInkType == .monoline) ? 0.08 : 0.25
                    let visiblePageBreadth = max(minVisibleBreadth, item.ribbon.width / zoom)
                    let pkSize = InkRestyle.pointSize(for: nativeInkType, drawing: visiblePageBreadth, opacity: pointOpacity)
                    let altitude: CGFloat = usesPointOpacity ? min(max(defaultAlt, 0.12), .pi / 2) : (.pi / 2)
                    return PKStrokePoint(
                        location: item.loc,
                        timeOffset: Double(idx) * 0.004,
                        size: pkSize,
                        opacity: pointOpacity,
                        force: 1.0,
                        azimuth: item.ribbon.azimuth,
                        altitude: altitude,
                        secondaryScale: 1.0
                    )
                }
            }
            let segDate = creationDate.addingTimeInterval(Double(runIdx) * 0.0001)
            return PKStroke(ink: resolvedInk, path: PKStrokePath(controlPoints: pts, creationDate: segDate), transform: .identity)
        }
        if !strokes.isEmpty {
            return strokes
        }
        // 极短轻点在虚线/点线模式下仍落下一颗清晰圆点，避免轻点无痕
        if encoding == .nativePencilKit, let first = indexedRibbons.first {
            var uniformRibbon = first.ribbon
            uniformRibbon.width = baseScreenWidth
            if !brush.usesFlatCalligraphyNib { uniformRibbon.height = baseScreenWidth }
            let dot = makePoint(ribbon: uniformRibbon, timeOffset: 0, sampleAltitude: first.altitude)
            return [PKStroke(ink: resolvedInk, path: PKStrokePath(controlPoints: [dot], creationDate: creationDate), transform: .identity)]
        }
        return []
    }

    private static func splitRibbonIntoDashRuns(
        _ points: [(loc: CGPoint, ribbon: UnifiedInkRibbonPoint)],
        dashLength: CGFloat,
        gapLength: CGFloat
    ) -> [[(loc: CGPoint, ribbon: UnifiedInkRibbonPoint)]] {
        guard points.count >= 2 else { return [points] }
        var runs: [[(loc: CGPoint, ribbon: UnifiedInkRibbonPoint)]] = []
        var activeRun: [(loc: CGPoint, ribbon: UnifiedInkRibbonPoint)] = [points[0]]
        var isDrawingDash = true
        var phaseRemaining = dashLength

        for idx in 1..<points.count {
            var prev = points[idx - 1]
            let target = points[idx]
            var segLen = ShapeRecognizer.distance(prev.loc, target.loc)
            guard segLen > 0.001 else { continue }

            while segLen >= phaseRemaining {
                let ratio = phaseRemaining / segLen
                let splitPoint = CGPoint(
                    x: prev.loc.x + (target.loc.x - prev.loc.x) * ratio,
                    y: prev.loc.y + (target.loc.y - prev.loc.y) * ratio
                )
                let splitItem = (loc: splitPoint, ribbon: target.ribbon)
                if isDrawingDash {
                    activeRun.append(splitItem)
                    if activeRun.count >= 2 {
                        runs.append(activeRun)
                    }
                    activeRun = []
                    isDrawingDash = false
                    phaseRemaining = gapLength
                } else {
                    isDrawingDash = true
                    activeRun = [splitItem]
                    phaseRemaining = dashLength
                }
                prev = splitItem
                segLen = ShapeRecognizer.distance(prev.loc, target.loc)
            }

            if isDrawingDash {
                activeRun.append(target)
            }
            phaseRemaining -= segLen
        }

        if isDrawingDash && activeRun.count >= 2 {
            runs.append(activeRun)
        }
        return runs
    }

    /// 将实时在线稳笔后的采样序列 1:1 零改写转换为 Apple PencilKit `PKStroke`（严禁抬笔后二次重塑或平滑，实现落笔零跳动）。
    static func makePKStrokes(
        from screenSamples: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        transform: InkAnchorTransform,
        pressureCurve: CanvasPressureCurve = .standard,
        encoding: StrokePointEncoding = .directUnifiedRenderer
    ) -> [PKStroke] {
        guard !screenSamples.isEmpty else { return [] }
        if encoding == .nativePencilKit {
            let ribbon = UnifiedInkRenderer.makeRibbonPoints(
                from: screenSamples,
                brush: brush,
                pressureCurve: pressureCurve
            )
            return makePKStrokes(
                fromRibbonPoints: ribbon.points,
                samples: screenSamples,
                brush: brush,
                transform: transform,
                encoding: .nativePencilKit
            )
        }
        let zoom = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        let t0 = screenSamples.first?.timestamp ?? 0
        let creationDate = Date()

        // 单点轻点补齐极微偏移点满足 PKStrokePath 最小点数要求；多点序列严格保留实时在线稳笔控制点零改动
        let normalizedSamples: [PencilSamplePoint]
        if screenSamples.count == 1, let only = screenSamples.first {
            var second = only
            second.location = CGPoint(x: only.location.x + 0.05, y: only.location.y + 0.05)
            second.timestamp = only.timestamp + 0.008
            normalizedSamples = [only, second]
        } else {
            normalizedSamples = screenSamples
        }

        if brush.dashStyle == .solid {
            let controlPoints = normalizedSamples.map { sample -> PKStrokePoint in
                let contentLoc = sample.location.applying(transform.screenToContent)
                return makePKStrokePoint(
                    contentLocation: contentLoc,
                    timeOffset: max(0, sample.timestamp - t0),
                    sample: sample,
                    brush: brush,
                    zoom: zoom,
                    pressureCurve: pressureCurve
                )
            }
            let path = PKStrokePath(controlPoints: controlPoints, creationDate: creationDate)
            let rawStroke = PKStroke(ink: brush.pkInk, path: path, transform: .identity)
            return [rawStroke]
        }

        // 虚线 / 点线：在屏幕坐标计算并保护步长后除以 zoom 映射到内容坐标，与实时预览 1:1 对齐
        let baseScreenWidth = PencilStrokeWidthMetrics.clamped(brush.lineWidth)
        let screenPattern = brush.dashStyle.dashPattern(forLineWidth: Double(baseScreenWidth))
        let screenDash = max(CGFloat(screenPattern.first ?? Double(baseScreenWidth * 3)), 1.5)
        let screenGap = max(CGFloat(screenPattern.last ?? Double(baseScreenWidth * 2)), 2.0)
        let dashLength = screenDash / zoom
        let gapLength = screenGap / zoom
        let contentSamples: [(loc: CGPoint, sample: PencilSamplePoint)] = normalizedSamples.map {
            ($0.location.applying(transform.screenToContent), $0)
        }

        let runs = splitIntoDashRuns(contentSamples, dashLength: dashLength, gapLength: gapLength)
        return runs.compactMap { run in
            guard run.count >= 2 else { return nil }
            let pts = run.enumerated().map { idx, item -> PKStrokePoint in
                makePKStrokePoint(
                    contentLocation: item.loc,
                    timeOffset: Double(idx) * 0.004,
                    sample: item.sample,
                    brush: brush,
                    zoom: zoom,
                    pressureCurve: pressureCurve
                )
            }
            return PKStroke(ink: brush.pkInk, path: PKStrokePath(controlPoints: pts, creationDate: creationDate), transform: .identity)
        }
    }

    /// 将 Draw & Hold 识别出的 `SnappedShape` 合成标准化采样序列（供实时预览与 `makeSnappedPKStrokes` 100% 共用）。
    static func synthesizedSnappedSamples(
        shape: SnappedShape,
        startingNear screenStart: CGPoint,
        referenceSamples: [PencilSamplePoint]
    ) -> [PencilSamplePoint] {
        let screenControlPoints = shape.controlPoints(startingNear: screenStart)
        guard screenControlPoints.count >= 2 else { return [] }

        let avgForce = referenceSamples.isEmpty
            ? 0.55
            : referenceSamples.map(\.normalizedForce).reduce(0, +) / CGFloat(referenceSamples.count)
        let avgAltitude = referenceSamples.first?.altitudeAngle ?? (.pi / 3)
        let avgAzimuth = referenceSamples.first?.azimuthAngle ?? 0
        let avgRoll = referenceSamples.first?.rollAngle ?? 0
        let baseTime = referenceSamples.first?.timestamp ?? CACurrentMediaTime()

        return screenControlPoints.enumerated().map { idx, pt in
            PencilSamplePoint(
                location: pt,
                timestamp: baseTime + Double(idx) * 0.004,
                normalizedForce: avgForce,
                rawForce: avgForce,
                maximumPossibleForce: 1.0,
                altitudeAngle: avgAltitude,
                azimuthAngle: avgAzimuth,
                azimuthUnitVector: CGVector(dx: cos(avgAzimuth), dy: sin(avgAzimuth)),
                rollAngle: avgRoll,
                isPredicted: false
            )
        }
    }

    /// 将 Draw & Hold 识别出的 `SnappedShape` 转为规则 `PKStroke`（支持 0°/45°/90° 对齐与虚实线）。
    static func makeSnappedPKStrokes(
        shape: SnappedShape,
        startingNear screenStart: CGPoint,
        brush: CanvasBrushConfiguration,
        referenceSamples: [PencilSamplePoint],
        transform: InkAnchorTransform,
        pressureCurve: CanvasPressureCurve = .standard,
        encoding: StrokePointEncoding = .directUnifiedRenderer
    ) -> [PKStroke] {
        let synthesized = synthesizedSnappedSamples(
            shape: shape,
            startingNear: screenStart,
            referenceSamples: referenceSamples
        )
        guard synthesized.count >= 2 else { return [] }
        return makePKStrokes(
            from: synthesized,
            brush: brush,
            transform: transform,
            pressureCurve: pressureCurve,
            encoding: encoding
        )
    }

    /// 直线 0° / 45° / 90° / 135° / 180° 精准角度吸附（配合 `UICanvasFeedbackGenerator.alignmentOccurred(at:)`）。
    static func snapLine45Degrees(
        from start: CGPoint,
        to end: CGPoint,
        toleranceDegrees: CGFloat = 5.0
    ) -> (start: CGPoint, end: CGPoint, snappedAngleDegrees: Int?) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 8 else { return (start, end, nil) }

        let rawAngle = atan2(dy, dx)
        let step = CGFloat.pi / 4.0 // 45°
        let nearestIndex = (rawAngle / step).rounded()
        let snappedAngle = nearestIndex * step
        let diff = abs(rawAngle - snappedAngle)
        let toleranceRad = toleranceDegrees * .pi / 180.0
        guard diff <= toleranceRad else {
            return (start, end, nil)
        }
        let snappedEnd = CGPoint(
            x: start.x + cos(snappedAngle) * length,
            y: start.y + sin(snappedAngle) * length
        )
        let deg = (Int(nearestIndex) * 45 + 360) % 180
        return (start, snappedEnd, deg)
    }

    /// 精确零漂移保形擦除引擎（全路径纳入笔迹自身墨水半宽 `max(size.width, size.height) * 0.5`）：
    /// - 整笔擦除：带墨水半宽采样碰撞检测，橡皮圈触及可见墨边即刻整笔清除；
    /// - 部分擦除：直接遍历原始控制点 `0..<stroke.path.count`，未与含笔宽安全区的 `eraserBox` 相交段原封不动保留原始控制点（0.000pt 移位、零曲率塌缩），
    ///   仅对真正相交的单段按 ~0.6pt 细步长配合 6 次带半宽二分 `boundaryFraction`（<0.02pt 精度）插入精确切口点，自动剔除 `<0.5pt` 极微尘埃残段，并完整合并真实世界包围盒进 `dirtyContentRect`。
    static func erase(
        in drawing: PKDrawing,
        along eraserContentPoints: [CGPoint],
        mode: CanvasEraserMode,
        radius: CGFloat,
        highlighterOnly: Bool,
        scrollLayout: CoursewareScrollLayout? = nil
    ) -> (drawing: PKDrawing, didChange: Bool, dirtyContentRect: CGRect) {
        guard !drawing.strokes.isEmpty, !eraserContentPoints.isEmpty else {
            return (drawing, false, .null)
        }

        let eraserBox = ShapeRecognizer.bounds(of: eraserContentPoints).insetBy(dx: -radius - 4, dy: -radius - 4)
        var resultingStrokes: [PKStroke] = []
        resultingStrokes.reserveCapacity(drawing.strokes.count)
        var didChange = false
        var dirtyContentRect = CGRect.null

        func mergeDirty(_ rect: CGRect) {
            guard !rect.isNull, !rect.isEmpty else { return }
            dirtyContentRect = dirtyContentRect.isNull ? rect : dirtyContentRect.union(rect)
        }

        func worldBounds(of points: [PKStrokePoint], extraPad: CGFloat = 6.0) -> (rect: CGRect, maxHalfWidth: CGFloat) {
            guard let first = points.first else { return (.null, 0) }
            var minX = first.location.x
            var maxX = first.location.x
            var minY = first.location.y
            var maxY = first.location.y
            var maxHalfW = max(first.size.width, first.size.height) * 0.5
            for pt in points.dropFirst() {
                if pt.location.x < minX { minX = pt.location.x }
                if pt.location.x > maxX { maxX = pt.location.x }
                if pt.location.y < minY { minY = pt.location.y }
                if pt.location.y > maxY { maxY = pt.location.y }
                let hw = max(pt.size.width, pt.size.height) * 0.5
                if hw > maxHalfW { maxHalfW = hw }
            }
            let pad = maxHalfW + extraPad
            return (CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2), maxHalfW)
        }

        func polylineArcLength(_ points: [PKStrokePoint]) -> CGFloat {
            guard points.count >= 2 else { return 0 }
            var total: CGFloat = 0
            for idx in 1..<points.count {
                total += ShapeRecognizer.distance(points[idx - 1].location, points[idx].location)
            }
            return total
        }

        for stroke in drawing.strokes {
            let paneClip = scrollLayout?.clip(for: stroke)
            if let paneClip, !paneClip.intersects(eraserBox) || !paneClip.intersects(stroke.renderBounds) {
                resultingStrokes.append(stroke)
                continue
            }
            if highlighterOnly && stroke.ink.inkType != .marker {
                resultingStrokes.append(stroke)
                continue
            }

            let controlCount = stroke.path.count
            guard controlCount > 0 else { continue }

            // 粗筛预留充裕外扩（36pt），避免 PKStroke.renderBounds 偏窄漏检高倍缩放或粗笔刷边缘
            if controlCount > 2 && !stroke.renderBounds.insetBy(dx: -36, dy: -36).intersects(eraserBox) {
                resultingStrokes.append(stroke)
                continue
            }

            let strokeTransform = stroke.transform
            let strokeRotation = atan2(strokeTransform.b, strokeTransform.a)

            // 1:1 提取原始控制点映射至世界坐标，同时计算真实世界包围盒（含 maxHalfWidth + 6）
            var worldPoints: [PKStrokePoint] = []
            worldPoints.reserveCapacity(controlCount)
            for idx in 0..<controlCount {
                let pt = stroke.path[idx]
                let worldLoc = pt.location.applying(strokeTransform)
                worldPoints.append(PKStrokePoint(
                    location: worldLoc,
                    timeOffset: pt.timeOffset,
                    size: scaledSize(pt.size, by: strokeTransform),
                    opacity: pt.opacity,
                    force: pt.force,
                    azimuth: pt.azimuth + strokeRotation,
                    altitude: pt.altitude,
                    secondaryScale: pt.secondaryScale
                ))
            }

            let originalBoundsInfo = worldBounds(of: worldPoints, extraPad: 6.0)
            let originalWorldBox = originalBoundsInfo.rect
            guard originalWorldBox.intersects(eraserBox) else {
                resultingStrokes.append(stroke)
                continue
            }

            switch mode {
            case .wholeStroke:
                let samples = stroke.path.interpolatedPoints(by: .distance(3))
                var hit = worldPoints.contains { pt in
                    let halfW = max(pt.size.width, pt.size.height) * 0.5
                    return (paneClip?.contains(pt.location) ?? true) && isPointNearPolyline(pt.location, polyline: eraserContentPoints, radius: radius + halfW)
                }
                if !hit {
                    hit = samples.contains { pt in
                        let world = pt.location.applying(strokeTransform)
                        let worldSize = scaledSize(pt.size, by: strokeTransform)
                        let halfW = max(worldSize.width, worldSize.height) * 0.5
                        return (paneClip?.contains(world) ?? true) && isPointNearPolyline(world, polyline: eraserContentPoints, radius: radius + halfW)
                    }
                }
                if hit {
                    didChange = true
                    mergeDirty(originalWorldBox)
                    mergeDirty(stroke.renderBounds)
                } else {
                    resultingStrokes.append(stroke)
                }

            case .partial:
                if controlCount == 1 {
                    let only = worldPoints[0]
                    let halfW = max(only.size.width, only.size.height) * 0.5
                    if (paneClip?.contains(only.location) ?? true) && isPointNearPolyline(only.location, polyline: eraserContentPoints, radius: radius + halfW) {
                        didChange = true
                        mergeDirty(originalWorldBox)
                        mergeDirty(stroke.renderBounds)
                    } else {
                        resultingStrokes.append(stroke)
                    }
                    continue
                }

                let originalArcLength = polylineArcLength(worldPoints)
                let isOriginallyDotStroke = (originalArcLength < 0.5)

                var pointInside: [Bool] = []
                pointInside.reserveCapacity(controlCount)
                for pt in worldPoints {
                    let halfW = max(pt.size.width, pt.size.height) * 0.5
                    pointInside.append((paneClip?.contains(pt.location) ?? true) && isPointNearPolyline(pt.location, polyline: eraserContentPoints, radius: radius + halfW))
                }

                // 单点 / 小数点（总弧长 < 0.5pt）：橡皮圈触及墨水边缘即整颗干净清除，绝不残留半颗微尘
                if isOriginallyDotStroke {
                    if pointInside.contains(true) {
                        didChange = true
                        mergeDirty(originalWorldBox)
                        mergeDirty(stroke.renderBounds)
                    } else {
                        resultingStrokes.append(stroke)
                    }
                    continue
                }

                var segments: [[PKStrokePoint]] = []
                var currentRun: [PKStrokePoint] = []
                currentRun.reserveCapacity(controlCount)
                var strokeWasCut = false

                if pointInside[0] {
                    strokeWasCut = true
                } else {
                    currentRun.append(worldPoints[0])
                }

                let fineSubStep: CGFloat = 0.6

                for i in 0..<(controlCount - 1) {
                    let a = worldPoints[i]
                    let b = worldPoints[i + 1]
                    let insideA = pointInside[i]
                    let insideB = pointInside[i + 1]

                    // 局部段安全包围盒必须包含该段自身最大墨水半宽，确保粗笔刷触边绝不走错快路径
                    let segHalfW = max(max(a.size.width, a.size.height), max(b.size.width, b.size.height)) * 0.5
                    let segSafetyMargin = segHalfW + 4.0
                    let minX = min(a.location.x, b.location.x) - segSafetyMargin
                    let maxX = max(a.location.x, b.location.x) + segSafetyMargin
                    let minY = min(a.location.y, b.location.y) - segSafetyMargin
                    let maxY = max(a.location.y, b.location.y) + segSafetyMargin
                    let segBox = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

                    // 快路径：完全未进入含半宽的橡皮包围盒且两端在外部 -> 原封不动保留原始控制点 b（0.000pt 移位）
                    if !insideA && !insideB && !segBox.intersects(eraserBox) {
                        currentRun.append(b)
                        continue
                    }

                    // 局部相交段：仅对当前单段 (a, b) 按 ~0.6pt 细步长检测进出橡皮（含墨水半宽），配合 6 次二分插入精确切口点
                    let segLen = ShapeRecognizer.distance(a.location, b.location)
                    let steps = max(1, min(Int(ceil(segLen / fineSubStep)), 256))
                    var subPrevPt = a
                    var subPrevInside = insideA

                    for step in 1...steps {
                        let u = CGFloat(step) / CGFloat(steps)
                        let subCurPt = (step == steps) ? b : interpolateStrokePoint(a, b, t: u)
                        let subCurHalfW = max(subCurPt.size.width, subCurPt.size.height) * 0.5
                        let subCurInside = (step == steps)
                            ? insideB
                            : (paneClip?.contains(subCurPt.location) ?? true) && isPointNearPolyline(subCurPt.location, polyline: eraserContentPoints, radius: radius + subCurHalfW)

                        if !subPrevInside && subCurInside {
                            // 从外部进入橡皮：6 次带半宽二分求精确边界切口点并收口当前残段
                            strokeWasCut = true
                            let frac = boundaryFraction(
                                from: subPrevPt,
                                to: subCurPt,
                                enteringEraser: true,
                                polyline: eraserContentPoints,
                                baseRadius: radius, clip: paneClip
                            )
                            let cutPt = interpolateStrokePoint(subPrevPt, subCurPt, t: frac)
                            if let last = currentRun.last {
                                if ShapeRecognizer.distance(last.location, cutPt.location) > 0.02 {
                                    currentRun.append(cutPt)
                                }
                            } else {
                                currentRun.append(cutPt)
                            }
                            if currentRun.count >= 2 {
                                segments.append(currentRun)
                            }
                            currentRun.removeAll(keepingCapacity: true)
                        } else if subPrevInside && !subCurInside {
                            // 从橡皮内部穿出到外部：从精确边界切口点开启新残段
                            strokeWasCut = true
                            let frac = boundaryFraction(
                                from: subPrevPt,
                                to: subCurPt,
                                enteringEraser: false,
                                polyline: eraserContentPoints,
                                baseRadius: radius, clip: paneClip
                            )
                            let cutPt = interpolateStrokePoint(subPrevPt, subCurPt, t: frac)
                            currentRun = [cutPt]
                        } else if subCurInside {
                            strokeWasCut = true
                        }

                        subPrevPt = subCurPt
                        subPrevInside = subCurInside
                    }

                    // 仅在段尾仍处于橡皮外部时追加原始端点 b，绝不插入无意义的中间重采样点
                    if !insideB {
                        if let last = currentRun.last {
                            if ShapeRecognizer.distance(last.location, b.location) > 0.02 {
                                currentRun.append(b)
                            }
                        } else {
                            currentRun.append(b)
                        }
                    }
                }

                if currentRun.count >= 2 {
                    segments.append(currentRun)
                }

                if strokeWasCut {
                    didChange = true
                    mergeDirty(originalWorldBox)
                    mergeDirty(stroke.renderBounds)
                    for seg in segments where seg.count >= 2 {
                        // 自动剔除非单点原笔画被切出的极微尘埃残段（总弧长 < 0.5pt），杜绝遗留黑渣
                        if !isOriginallyDotStroke && polylineArcLength(seg) < 0.5 {
                            continue
                        }
                        let newPath = PKStrokePath(controlPoints: seg, creationDate: stroke.path.creationDate)
                        let newStroke = PKStroke(ink: stroke.ink, path: newPath, transform: .identity, mask: nil, randomSeed: stroke.randomSeed)
                        mergeDirty(worldBounds(of: seg, extraPad: 6.0).rect)
                        mergeDirty(newStroke.renderBounds)
                        resultingStrokes.append(newStroke)
                    }
                } else {
                    resultingStrokes.append(stroke)
                }
            }
        }

        if !didChange {
            return (drawing, false, .null)
        }
        mergeDirty(eraserBox)
        return (PKDrawing(strokes: resultingStrokes), true, dirtyContentRect)
    }

    /// 通过 6 次二分逼近求线段与含墨水半宽擦除胶囊边界的精确交点比例 `t ∈ [0, 1]`（误差 < 0.02pt）。
    private static func boundaryFraction(
        from a: PKStrokePoint,
        to b: PKStrokePoint,
        enteringEraser: Bool,
        polyline: [CGPoint],
        baseRadius: CGFloat,
        clip: CGRect?
    ) -> CGFloat {
        var lo: CGFloat = 0
        var hi: CGFloat = 1
        let halfA = max(a.size.width, a.size.height) * 0.5
        let halfB = max(b.size.width, b.size.height) * 0.5
        for _ in 0..<6 {
            let mid = (lo + hi) * 0.5
            let p = CGPoint(x: a.location.x + (b.location.x - a.location.x) * mid, y: a.location.y + (b.location.y - a.location.y) * mid)
            let midHalfW = halfA + (halfB - halfA) * mid
            let midInside = (clip?.contains(p) ?? true) && isPointNearPolyline(p, polyline: polyline, radius: baseRadius + midHalfW)
            if enteringEraser {
                if midInside { hi = mid } else { lo = mid }
            } else {
                if midInside { lo = mid } else { hi = mid }
            }
        }
        return enteringEraser ? lo : hi
    }

    private static func interpolateStrokePoint(_ a: PKStrokePoint, _ b: PKStrokePoint, t: CGFloat) -> PKStrokePoint {
        let clamped = min(max(t, 0), 1)
        return PKStrokePoint(
            location: CGPoint(
                x: a.location.x + (b.location.x - a.location.x) * clamped,
                y: a.location.y + (b.location.y - a.location.y) * clamped
            ),
            timeOffset: a.timeOffset + (b.timeOffset - a.timeOffset) * TimeInterval(clamped),
            size: CGSize(
                width: a.size.width + (b.size.width - a.size.width) * clamped,
                height: a.size.height + (b.size.height - a.size.height) * clamped
            ),
            opacity: a.opacity + (b.opacity - a.opacity) * clamped,
            force: a.force + (b.force - a.force) * clamped,
            azimuth: a.azimuth + (b.azimuth - a.azimuth) * clamped,
            altitude: a.altitude + (b.altitude - a.altitude) * clamped,
            secondaryScale: a.secondaryScale + (b.secondaryScale - a.secondaryScale) * clamped
        )
    }

    private static func isPointNearPolyline(_ point: CGPoint, polyline: [CGPoint], radius: CGFloat) -> Bool {
        if polyline.count == 1 {
            return ShapeRecognizer.distance(point, polyline[0]) <= radius
        }
        for (a, b) in zip(polyline, polyline.dropFirst()) {
            if ShapeRecognizer.distance(point, toSegment: a, b) <= radius {
                return true
            }
        }
        return false
    }

    private static func scaledSize(_ size: CGSize, by transform: CGAffineTransform) -> CGSize {
        let sx = max(hypot(transform.a, transform.b), 0.01)
        let sy = max(hypot(transform.c, transform.d), 0.01)
        return CGSize(width: size.width * sx, height: size.height * sy)
    }

    private static func splitIntoDashRuns(
        _ points: [(loc: CGPoint, sample: PencilSamplePoint)],
        dashLength: CGFloat,
        gapLength: CGFloat
    ) -> [[(loc: CGPoint, sample: PencilSamplePoint)]] {
        guard points.count >= 2 else { return [points] }
        var runs: [[(loc: CGPoint, sample: PencilSamplePoint)]] = []
        var activeRun: [(loc: CGPoint, sample: PencilSamplePoint)] = [points[0]]
        var isDrawingDash = true
        var phaseRemaining = dashLength

        for idx in 1..<points.count {
            var prev = points[idx - 1]
            let target = points[idx]
            var segLen = ShapeRecognizer.distance(prev.loc, target.loc)
            guard segLen > 0.001 else { continue }

            while segLen >= phaseRemaining {
                let ratio = phaseRemaining / segLen
                let splitPoint = CGPoint(
                    x: prev.loc.x + (target.loc.x - prev.loc.x) * ratio,
                    y: prev.loc.y + (target.loc.y - prev.loc.y) * ratio
                )
                let splitItem = (loc: splitPoint, sample: target.sample)
                if isDrawingDash {
                    activeRun.append(splitItem)
                    if activeRun.count >= 2 {
                        runs.append(activeRun)
                    }
                    activeRun = []
                    isDrawingDash = false
                    phaseRemaining = gapLength
                } else {
                    isDrawingDash = true
                    activeRun = [splitItem]
                    phaseRemaining = dashLength
                }
                prev = splitItem
                segLen = ShapeRecognizer.distance(prev.loc, target.loc)
            }

            if isDrawingDash {
                activeRun.append(target)
            }
            phaseRemaining -= segLen
        }

        if isDrawingDash && activeRun.count >= 2 {
            runs.append(activeRun)
        }
        return runs
    }
}

// MARK: - 单引擎同源矢量笔迹渲染器（UnifiedInkRenderer）与 Layer 1 离屏画布视图（UnifiedInkCanvasView）

/// 单引擎同源渲染器消费的标准化屏幕空间笔迹控制点。
struct UnifiedInkRibbonPoint {
    var location: CGPoint
    var width: CGFloat
    var height: CGFloat
    var azimuth: CGFloat
    var opacity: CGFloat
}

/// 墨页（InkBridge）严格单引擎同源渲染器：
/// 实时书写预览（`LiveStrokePreviewView`）、落盘画布（`UnifiedInkCanvasView`）、
/// 外接投屏镜像（`renderCleanExternalFrame`）与 AI 识图截图（`compositeHTMLSnapshot`）
/// 100% 共享同一核心绘制管线 `drawUnifiedRibbon`，彻底杜绝抬笔变淡、变细、跳变与材质突变。
enum UnifiedInkRenderer {

    /// 将实时屏幕采样序列转为标准化 `UnifiedInkRibbonPoint` 序列（严格复用 `CanvasStrokeEngine.strokePointMetrics`）。
    static func makeRibbonPoints(
        from samples: [PencilSamplePoint],
        brush: CanvasBrushConfiguration,
        pressureCurve: CanvasPressureCurve
    ) -> (points: [UnifiedInkRibbonPoint], opaqueColor: UIColor, strokeAlpha: CGFloat, isFlatNib: Bool) {
        let opaqueColor = brush.color.uiColor.withAlphaComponent(1.0)
        var strokeAlpha: CGFloat = min(max(CGFloat(brush.color.alpha), 0.05), 1.0)
        let ribbonPoints: [UnifiedInkRibbonPoint] = samples.map { sample in
            let metrics = CanvasStrokeEngine.strokePointMetrics(
                sample: sample,
                brush: brush,
                zoom: 1.0,
                pressureCurve: pressureCurve
            )
            strokeAlpha = metrics.opacity
            return UnifiedInkRibbonPoint(
                location: sample.location,
                width: metrics.size.width,
                height: metrics.size.height,
                azimuth: metrics.azimuth,
                opacity: metrics.opacity
            )
        }
        return (ribbonPoints, opaqueColor, strokeAlpha, brush.usesFlatCalligraphyNib)
    }

    /// 计算标准化笔迹控制点的紧致屏幕包围盒（含线宽安全外扩），供紧致透明层与脏矩形裁剪使用。
    static func ribbonBounds(of points: [UnifiedInkRibbonPoint], extraPadding: CGFloat = 4.0) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.location.x
        var maxX = first.location.x
        var minY = first.location.y
        var maxY = first.location.y
        var maxW = max(first.width, first.height)
        for pt in points.dropFirst() {
            if pt.location.x < minX { minX = pt.location.x }
            if pt.location.x > maxX { maxX = pt.location.x }
            if pt.location.y < minY { minY = pt.location.y }
            if pt.location.y > maxY { maxY = pt.location.y }
            let m = max(pt.width, pt.height)
            if m > maxW { maxW = m }
        }
        let pad = maxW * 0.65 + extraPadding
        return CGRect(x: minX - pad, y: minY - pad, width: (maxX - minX) + pad * 2, height: (maxY - minY) + pad * 2)
    }

    /// 核心单引擎同源绘制函数：实时预览与已提交 `PKStroke` 100% 共用，半透明笔刷严格采用紧致包围盒局部透明合成。
    static func drawUnifiedRibbon(
        points: [UnifiedInkRibbonPoint],
        opaqueColor: UIColor,
        strokeAlpha: CGFloat,
        isFlatNib: Bool,
        isHighlighter: Bool = false,
        in ctx: CGContext
    ) {
        guard !points.isEmpty else { return }
        let clipBounds = ctx.boundingBoxOfClipPath
        let strokeBounds = ribbonBounds(of: points, extraPadding: 4.0)
        guard !strokeBounds.isNull else { return }

        if isHighlighter, let first = points.first,
           SoftInkRenderer.draw(bounds: strokeBounds, softness: SoftInkRenderer.markerSoftness(first.width),
                                color: opaqueColor.cgColor, alpha: strokeAlpha, in: ctx, mask: { mask in
               drawChiselRibbonSegments(points: points, fromIndex: 0, toIndex: points.count - 1,
                                        includeFirstStamp: true, opaqueColor: .white, in: mask)
           }) {
            return
        }

        var tightLayerRect = strokeBounds
        if !clipBounds.isNull && !clipBounds.isInfinite && !clipBounds.isEmpty {
            tightLayerRect = strokeBounds.intersection(clipBounds)
            guard !tightLayerRect.isNull, tightLayerRect.width > 0.25, tightLayerRect.height > 0.25 else {
                return
            }
        }

        let clampedAlpha = min(max(strokeAlpha, 0.02), 1.0)
        let usesTransparencyLayer = (clampedAlpha < 0.99)

        ctx.saveGState()
        if usesTransparencyLayer {
            ctx.setAlpha(clampedAlpha)
            ctx.beginTransparencyLayer(in: tightLayerRect, auxiliaryInfo: nil)
        }

        if isFlatNib {
            drawChiselRibbonSegments(
                points: points,
                fromIndex: 0,
                toIndex: max(points.count - 1, 0),
                includeFirstStamp: true,
                opaqueColor: opaqueColor,
                in: ctx
            )
        } else {
            drawRoundRibbonFull(points: points, opaqueColor: opaqueColor, in: ctx)
        }

        if usesTransparencyLayer {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }

    /// 构造两点间严格正定向（CCW）凸外公切圆头胶囊并追加到统一包络路径（退化内含态自动降级为同向大圆，零 NaN、零自交、零接缝凸节）。
    static func appendTangentCapsule(
        from p0: CGPoint,
        r0 rawR0: CGFloat,
        to p1: CGPoint,
        r1 rawR1: CGFloat,
        into path: CGMutablePath
    ) {
        let r0 = max(0.15, rawR0)
        let r1 = max(0.15, rawR1)
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let d = hypot(dx, dy)
        let dr = r0 - r1

        if !d.isFinite || d <= abs(dr) + 1e-4 {
            let center = r0 >= r1 ? p0 : p1
            let rMax = max(r0, r1)
            path.move(to: CGPoint(x: center.x + rMax, y: center.y))
            path.addArc(center: center, radius: rMax, startAngle: 0, endAngle: 2.0 * .pi, clockwise: false)
            path.closeSubpath()
            return
        }

        let theta = atan2(dy, dx)
        let cosBeta = min(max(dr / d, -1.0), 1.0)
        let beta = acos(cosBeta)
        let aLeft = theta + beta
        let aRight = theta - beta

        let startPt = CGPoint(x: p0.x + cos(aLeft) * r0, y: p0.y + sin(aLeft) * r0)
        let p1RightPt = CGPoint(x: p1.x + cos(aRight) * r1, y: p1.y + sin(aRight) * r1)

        path.move(to: startPt)
        path.addArc(center: p0, radius: r0, startAngle: aLeft, endAngle: aRight + 2.0 * .pi, clockwise: false)
        path.addLine(to: p1RightPt)
        path.addArc(center: p1, radius: r1, startAngle: aRight, endAngle: aLeft, clockwise: false)
        path.closeSubpath()
    }

    /// 圆头变宽压感曲线完整绘制（外公切圆头胶囊 $C^1$ 二次 B-Spline 联合插值 + 单次 `.winding` 零缝填充 + 等宽硬笔单路径快路径）。
    static func drawRoundRibbonFull(
        points: [UnifiedInkRibbonPoint],
        opaqueColor: UIColor,
        in ctx: CGContext
    ) {
        let count = points.count
        guard count >= 1 else { return }

        // 单点轻点或极短双点（<= 0.2pt）按圆点渲染，确保单点落笔与提交像素 1:1 重合
        if count == 1 || (count == 2 && hypot(points[1].location.x - points[0].location.x, points[1].location.y - points[0].location.y) < 0.2) {
            let p0 = points[0]
            let w = max(0.3, p0.width)
            ctx.setFillColor(opaqueColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: p0.location.x - w * 0.5, y: p0.location.y - w * 0.5, width: w, height: w))
            return
        }

        // 等宽极速单路径快路径（maxW - minW < 0.03pt）：零填充开销、极致光滑圆头折线
        var minW = points[0].width
        var maxW = points[0].width
        for pt in points.dropFirst() {
            if pt.width < minW { minW = pt.width }
            if pt.width > maxW { maxW = pt.width }
        }
        if (maxW - minW) < 0.03 {
            let uniformW = max(0.3, (minW + maxW) * 0.5)
            let path = CGMutablePath()
            if count == 2 {
                path.move(to: points[0].location)
                path.addLine(to: points[1].location)
            } else {
                let firstMid = CGPoint(
                    x: (points[0].location.x + points[1].location.x) * 0.5,
                    y: (points[0].location.y + points[1].location.y) * 0.5
                )
                path.move(to: points[0].location)
                path.addLine(to: firstMid)
                for i in 1..<(count - 1) {
                    let nextMid = CGPoint(
                        x: (points[i].location.x + points[i + 1].location.x) * 0.5,
                        y: (points[i].location.y + points[i + 1].location.y) * 0.5
                    )
                    path.addQuadCurve(to: nextMid, control: points[i].location)
                }
                path.addLine(to: points[count - 1].location)
            }
            ctx.setStrokeColor(opaqueColor.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(uniformW)
            ctx.addPath(path)
            ctx.strokePath()
            return
        }

        // 变宽压感路径：C1 二次 B-Spline (x, y, r) 自适应细分 + 外公切凸胶囊包络 + 单次 fillPath(.winding)
        let clipBox = ctx.boundingBoxOfClipPath
        let checkClip = !clipBox.isNull && !clipBox.isInfinite && !clipBox.isEmpty
        let envelopePath = CGMutablePath()

        if count == 2 {
            appendTangentCapsule(
                from: points[0].location,
                r0: points[0].width * 0.5,
                to: points[1].location,
                r1: points[1].width * 0.5,
                into: envelopePath
            )
            ctx.setFillColor(opaqueColor.cgColor)
            ctx.addPath(envelopePath)
            ctx.fillPath(using: .winding)
            return
        }

        @inline(__always)
        func intersectsClip(minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat, pad: CGFloat) -> Bool {
            guard checkClip else { return true }
            return !((maxX + pad) < clipBox.minX || (minX - pad) > clipBox.maxX
                || (maxY + pad) < clipBox.minY || (minY - pad) > clipBox.maxY)
        }

        // 起笔半段：P0 -> M0
        let firstMid = CGPoint(
            x: (points[0].location.x + points[1].location.x) * 0.5,
            y: (points[0].location.y + points[1].location.y) * 0.5
        )
        let r0 = max(0.15, points[0].width * 0.5)
        let rFirstMid = max(0.15, (points[0].width + points[1].width) * 0.25)
        if intersectsClip(
            minX: min(points[0].location.x, firstMid.x),
            maxX: max(points[0].location.x, firstMid.x),
            minY: min(points[0].location.y, firstMid.y),
            maxY: max(points[0].location.y, firstMid.y),
            pad: max(r0, rFirstMid) + 2.0
        ) {
            appendTangentCapsule(from: points[0].location, r0: r0, to: firstMid, r1: rFirstMid, into: envelopePath)
        }

        // 中段：二次 B-Spline 联合插值 (x, y, r)，按几何与半径曲率自适应 1...8 步细分
        for i in 1..<(count - 1) {
            let pPrev = points[i - 1]
            let pCur = points[i]
            let pNext = points[i + 1]

            let m0 = CGPoint(x: (pPrev.location.x + pCur.location.x) * 0.5, y: (pPrev.location.y + pCur.location.y) * 0.5)
            let ctrl = pCur.location
            let m1 = CGPoint(x: (pCur.location.x + pNext.location.x) * 0.5, y: (pCur.location.y + pNext.location.y) * 0.5)

            let rM0 = max(0.15, (pPrev.width + pCur.width) * 0.25)
            let rCtrl = max(0.15, pCur.width * 0.5)
            let rM1 = max(0.15, (pCur.width + pNext.width) * 0.25)
            let maxSegR = max(rM0, max(rCtrl, rM1))

            if !intersectsClip(
                minX: min(m0.x, min(ctrl.x, m1.x)),
                maxX: max(m0.x, max(ctrl.x, m1.x)),
                minY: min(m0.y, min(ctrl.y, m1.y)),
                maxY: max(m0.y, max(ctrl.y, m1.y)),
                pad: maxSegR + 2.0
            ) {
                continue
            }

            let ePos = 0.25 * hypot(m0.x - 2.0 * ctrl.x + m1.x, m0.y - 2.0 * ctrl.y + m1.y)
            let eR = 0.25 * abs(rM0 - 2.0 * rCtrl + rM1)
            let posSteps = Int(ceil(sqrt(ePos / 0.12)))
            let rSteps = Int(ceil(sqrt(eR / 0.05)))
            let steps = min(max(max(posSteps, rSteps), 1), 8)

            var prevPt = m0
            var prevR = rM0
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                let u = 1.0 - t
                let u2 = u * u
                let twoUT = 2.0 * u * t
                let t2 = t * t
                let curPt = CGPoint(
                    x: u2 * m0.x + twoUT * ctrl.x + t2 * m1.x,
                    y: u2 * m0.y + twoUT * ctrl.y + t2 * m1.y
                )
                let curR = max(0.15, u2 * rM0 + twoUT * rCtrl + t2 * rM1)
                appendTangentCapsule(from: prevPt, r0: prevR, to: curPt, r1: curR, into: envelopePath)
                prevPt = curPt
                prevR = curR
            }
        }

        // 收笔半段：M_{n-2} -> P_{n-1}
        let lastMid = CGPoint(
            x: (points[count - 2].location.x + points[count - 1].location.x) * 0.5,
            y: (points[count - 2].location.y + points[count - 1].location.y) * 0.5
        )
        let rLastMid = max(0.15, (points[count - 2].width + points[count - 1].width) * 0.25)
        let rLast = max(0.15, points[count - 1].width * 0.5)
        if intersectsClip(
            minX: min(lastMid.x, points[count - 1].location.x),
            maxX: max(lastMid.x, points[count - 1].location.x),
            minY: min(lastMid.y, points[count - 1].location.y),
            maxY: max(lastMid.y, points[count - 1].location.y),
            pad: max(rLastMid, rLast) + 2.0
        ) {
            appendTangentCapsule(from: lastMid, r0: rLastMid, to: points[count - 1].location, r1: rLast, into: envelopePath)
        }

        guard !envelopePath.isEmpty else { return }
        ctx.setFillColor(opaqueColor.cgColor)
        ctx.addPath(envelopePath)
        ctx.fillPath(using: .winding)
    }

    /// 扁平笔锋（荧光笔 / 芦苇笔）分段绘制（含 `rollAngle` 动态切角、最小短轴护底与裁剪区跳过）。
    static func drawChiselRibbonSegments(
        points: [UnifiedInkRibbonPoint],
        fromIndex startIdx: Int,
        toIndex endIdx: Int,
        includeFirstStamp: Bool,
        opaqueColor: UIColor,
        in ctx: CGContext
    ) {
        guard !points.isEmpty else { return }
        ctx.setFillColor(opaqueColor.cgColor)

        if points.count == 1 || (points.count == 2 && hypot(points[1].location.x - points[0].location.x, points[1].location.y - points[0].location.y) < 0.2) {
            drawChiselStamp(at: points[0], in: ctx)
            return
        }

        let clipBox = ctx.boundingBoxOfClipPath
        let checkClip = !clipBox.isNull && !clipBox.isInfinite && !clipBox.isEmpty
        let clampedStart = max(0, min(startIdx, points.count - 1))
        let clampedEnd = max(clampedStart, min(endIdx, points.count - 1))

        if includeFirstStamp {
            let p = points[clampedStart]
            if !checkClip || CGRect(x: p.location.x - p.width, y: p.location.y - p.width, width: p.width * 2, height: p.width * 2).intersects(clipBox) {
                drawChiselStamp(at: p, in: ctx)
            }
        }
        if clampedStart < clampedEnd {
            for i in clampedStart..<clampedEnd {
                let a = points[i]
                let b = points[i + 1]
                if checkClip {
                    let pad = max(a.width, b.width) * 0.7 + 2.0
                    let minX = min(a.location.x, b.location.x) - pad
                    let maxX = max(a.location.x, b.location.x) + pad
                    let minY = min(a.location.y, b.location.y) - pad
                    let maxY = max(a.location.y, b.location.y) + pad
                    if maxX < clipBox.minX || minX > clipBox.maxX || maxY < clipBox.minY || minY > clipBox.maxY {
                        continue
                    }
                }
                drawChiselSegment(from: a, to: b, in: ctx)
                drawChiselStamp(at: b, in: ctx)
            }
        }
    }

    private static func drawChiselStamp(at pt: UnifiedInkRibbonPoint, in ctx: CGContext) {
        let w = max(1.0, pt.width)
        let h = max(0.8, pt.height)
        ctx.saveGState()
        ctx.translateBy(x: pt.location.x, y: pt.location.y)
        ctx.rotate(by: pt.azimuth)
        ctx.fillEllipse(in: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h))
        ctx.restoreGState()
    }

    private static func drawChiselSegment(from a: UnifiedInkRibbonPoint, to b: UnifiedInkRibbonPoint, in ctx: CGContext) {
        // 取椭圆笔尖沿行笔法线的两个切点。只连长轴端点会在顺着长轴快划时退化成零面积。
        let nx = a.location.y - b.location.y, ny = b.location.x - a.location.x
        guard nx != 0 || ny != 0 else { return }
        func edgeOffset(_ point: UnifiedInkRibbonPoint) -> CGVector {
            let c = cos(point.azimuth), s = sin(point.azimuth)
            let rx = max(1, point.width) * 0.5, ry = max(0.8, point.height) * 0.5
            let u = rx * (nx * c + ny * s), v = ry * (ny * c - nx * s)
            let length = hypot(u, v)
            return CGVector(dx: (rx * u * c - ry * v * s) / length, dy: (rx * u * s + ry * v * c) / length)
        }
        let va = edgeOffset(a), vb = edgeOffset(b)

        ctx.beginPath()
        ctx.move(to: CGPoint(x: a.location.x - va.dx, y: a.location.y - va.dy))
        ctx.addLine(to: CGPoint(x: a.location.x + va.dx, y: a.location.y + va.dy))
        ctx.addLine(to: CGPoint(x: b.location.x + vb.dx, y: b.location.y + vb.dy))
        ctx.addLine(to: CGPoint(x: b.location.x - vb.dx, y: b.location.y - vb.dy))
        ctx.closePath()
        ctx.fillPath()
    }

    /// 直接渲染单条 `PKStroke`（逐控制点按 `stroke.transform.concatenating(transform)` 转换后送入 `drawUnifiedRibbon`）。
    static func drawStroke(
        _ stroke: PKStroke,
        transform: CGAffineTransform,
        in ctx: CGContext,
        scrollLayout: CoursewareScrollLayout? = nil
    ) {
        let clip = scrollLayout?.clip(for: stroke)
        if let clip {
            guard !clip.isEmpty, clip.intersects(stroke.renderBounds) else { return }
            ctx.saveGState()
            ctx.clip(to: clip.applying(transform))
        }
        defer { if clip != nil { ctx.restoreGState() } }
        let pathCount = stroke.path.count
        guard pathCount > 0 else { return }

        let combined = stroke.transform.concatenating(transform)
        let scale = max(hypot(combined.a, combined.b), 0.05)
        let rotation = atan2(combined.b, combined.a)

        var ribbonPoints: [UnifiedInkRibbonPoint] = []
        ribbonPoints.reserveCapacity(pathCount)
        for idx in 0..<pathCount {
            let pt = stroke.path[idx]
            ribbonPoints.append(UnifiedInkRibbonPoint(
                location: pt.location.applying(combined),
                width: max(0.3, pt.size.width * scale),
                height: max(0.3, pt.size.height * scale),
                azimuth: pt.azimuth + rotation,
                opacity: pt.opacity
            ))
        }

        // 严格提取单一真实透明度（严禁把 ink.color.alpha 与 point.opacity 相乘两次！）
        let opaqueColor = stroke.ink.color.withAlphaComponent(1.0)
        let inkAlpha = stroke.ink.color.cgColor.alpha
        let pointOpacity = ribbonPoints.first?.opacity ?? 1.0
        let strokeAlpha: CGFloat
        if stroke.ink.inkType == .marker {
            if pointOpacity < 0.99 {
                strokeAlpha = min(max(pointOpacity, 0.15), 0.85)
            } else if inkAlpha < 0.99 {
                strokeAlpha = min(max(inkAlpha, 0.15), 0.85)
            } else {
                strokeAlpha = 0.42
            }
        } else {
            strokeAlpha = min(max(min(pointOpacity, inkAlpha), 0.05), 1.0)
        }

        let isFlatNib: Bool = {
            if stroke.ink.inkType == .marker { return true }
            if #available(iOS 26.0, *), stroke.ink.inkType == .reed { return true }
            if let first = ribbonPoints.first, first.width > 0.5, first.height < first.width * 0.85 {
                return true
            }
            return false
        }()

        drawUnifiedRibbon(
            points: ribbonPoints,
            opaqueColor: opaqueColor,
            strokeAlpha: strokeAlpha,
            isFlatNib: isFlatNib,
            isHighlighter: stroke.ink.inkType == .marker,
            in: ctx
        )
    }

    /// 带视口包围盒裁剪地批量渲染整份 `PKDrawing`（供 `UnifiedInkCanvasView`、投屏帧与 AI 截图共用）。
    static func draw(
        drawing: PKDrawing,
        transform: CGAffineTransform,
        visibleRect: CGRect,
        in ctx: CGContext,
        scrollLayout: CoursewareScrollLayout? = nil
    ) {
        guard !drawing.strokes.isEmpty else { return }
        let checkClip = !visibleRect.isEmpty
        for stroke in drawing.strokes {
            if checkClip {
                let screenBounds = stroke.renderBounds.applying(transform).insetBy(dx: -48, dy: -48)
                guard screenBounds.intersects(visibleRect) else { continue }
            }
            drawStroke(stroke, transform: transform, in: ctx, scrollLayout: scrollLayout)
        }
    }
}

/// Layer 1 单引擎同源 256×256pt 稀疏瓦片网格画布视图（保留 100% `PKDrawing` 数据格式兼容）：
/// - 空瓦片零内存分配（`contents = nil`），仅对命中的 1~2 块 256×256pt（~1MB）瓦片执行渲染；
/// - `appendStrokes(_:transform:)`：抬笔时 O(1) 仅增量更新命中瓦片（~0.25ms），同帧 `CATransaction` 零闪零变淡；
/// - `renderDirtyRect(_:drawing:transform:)`：部分擦除与套索实时拖拽仅重绘命中的 1~2 块脏瓦片（<0.5ms）；
/// - `renderFullDrawing(_:transform:)`：预分桶仅重绘有墨水瓦片，所有瓦片随 `self.layer` 共享 0.01ms GPU `setAffineTransform`。
final class UnifiedInkCanvasView: UIView {
    var scrollLayout = CoursewareScrollLayout()
    private static let tileSize: CGFloat = 256

    private struct TileCoord: Hashable {
        let col: Int
        let row: Int
    }

    private var tileLayers: [TileCoord: CALayer] = [:]
    private var tileImages: [TileCoord: UIImage] = [:]
    private let zoomMargin = CALayer()
    private var zoomCoverage = CGRect.null
    private var gridSize: CGSize = .zero
    private var gridScale: CGFloat = 0
    private var gridCols: Int = 0
    private var gridRows: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = false
        layer.anchorPoint = .zero
        layer.position = .zero
    }

    required init?(coder: NSCoder) { fatalError() }

    private var resolvedDisplayScale: CGFloat {
        let scale = window?.screen.scale ?? traitCollection.displayScale
        return max(scale > 0 ? scale : 2.0, 1.0)
    }

    /// 判定稀疏瓦片网格尺寸与屏幕倍率是否与当前视口一致（用于安全执行 O(1) 增量追加或局部脏瓦片重绘）。
    var matchesCurrentBounds: Bool {
        gridSize == bounds.size
            && gridCols > 0
            && gridRows > 0
            && abs(gridScale - resolvedDisplayScale) < 0.01
    }

    private func ensureGridConfigured(for size: CGSize, scale: CGFloat) {
        let nextCols = max(Int(ceil(size.width / Self.tileSize)), 0)
        let nextRows = max(Int(ceil(size.height / Self.tileSize)), 0)
        if gridSize == size && abs(gridScale - scale) < 0.01 && gridCols == nextCols && gridRows == nextRows {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, sublayer) in tileLayers {
            sublayer.contents = nil
            sublayer.removeFromSuperlayer()
        }
        tileLayers.removeAll(keepingCapacity: true)
        tileImages.removeAll(keepingCapacity: true)
        gridSize = size
        gridScale = scale
        gridCols = nextCols
        gridRows = nextRows
        CATransaction.commit()
    }

    private func tileRect(for coord: TileCoord) -> CGRect {
        let x = CGFloat(coord.col) * Self.tileSize
        let y = CGFloat(coord.row) * Self.tileSize
        let w = min(Self.tileSize, max(0, gridSize.width - x))
        let h = min(Self.tileSize, max(0, gridSize.height - y))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func tileCoords(intersecting rect: CGRect) -> [TileCoord] {
        guard gridCols > 0, gridRows > 0, !rect.isNull, !rect.isEmpty else { return [] }
        let clamped = rect.intersection(CGRect(origin: .zero, size: gridSize))
        guard !clamped.isNull, !clamped.isEmpty else { return [] }
        let minCol = max(0, Int(floor(clamped.minX / Self.tileSize)))
        let maxCol = min(gridCols - 1, Int(floor(max(clamped.maxX - 0.001, clamped.minX) / Self.tileSize)))
        let minRow = max(0, Int(floor(clamped.minY / Self.tileSize)))
        let maxRow = min(gridRows - 1, Int(floor(max(clamped.maxY - 0.001, clamped.minY) / Self.tileSize)))
        guard minCol <= maxCol, minRow <= maxRow else { return [] }

        var coords: [TileCoord] = []
        coords.reserveCapacity((maxCol - minCol + 1) * (maxRow - minRow + 1))
        for r in minRow...maxRow {
            for c in minCol...maxCol {
                coords.append(TileCoord(col: c, row: r))
            }
        }
        return coords
    }

    private func strokeScreenBounds(_ stroke: PKStroke, transform: CGAffineTransform) -> CGRect {
        let scale = max(hypot(transform.a, transform.b), 0.1)
        let pad = max(24.0, 24.0 * scale)
        return stroke.renderBounds.applying(transform).insetBy(dx: -pad, dy: -pad)
    }

    /// 放大后停稳时，高清瓦片仅含屏内笔迹。缩回时在原瓦片外一次补齐可能露出的范围，
    /// 后续帧与瓦片共用父层变换。限制位图边长，避免按放大倍率分配整页。
    func revealInkDuringZoom(_ drawing: @autoclosure () -> PKDrawing, transform: CGAffineTransform,
                             delta: CGAffineTransform, minimumScale: CGFloat) {
        guard !bounds.isEmpty, delta.a > 0 else { return }
        let visible = bounds.applying(delta.inverted())
        guard !bounds.contains(visible), !zoomCoverage.contains(visible) else { return }
        let ratio = max(1, transform.a / max(0.05, minimumScale))
        zoomCoverage = visible.insetBy(dx: -bounds.width * ratio, dy: -bounds.height * ratio)
        zoomMargin.removeFromSuperlayer()
        zoomMargin.contents = nil
        let source = drawing()
        guard !source.bounds.isEmpty else { return }
        let zoomPad = max(24.0, 24.0 * max(hypot(transform.a, transform.b), 0.1))
        let area = source.bounds.applying(transform).insetBy(dx: -zoomPad, dy: -zoomPad).intersection(zoomCoverage).integral
        guard !area.isEmpty, !bounds.contains(area) else { return }
        let factor = min(1, 1536 / max(area.width, area.height))
        let pixels = CGSize(width: ceil(area.width * factor), height: ceil(area.height * factor))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: pixels, format: format).image { renderer in
            let ctx = renderer.cgContext
            ctx.scaleBy(x: pixels.width / area.width, y: pixels.height / area.height)
            ctx.translateBy(x: -area.minX, y: -area.minY)
            // 避免半透明荧光笔与原有瓦片叠色。
            ctx.addRect(area)
            ctx.addRect(bounds)
            ctx.clip(using: .evenOdd)
            for stroke in source.strokes {
                let box = stroke.renderBounds.applying(transform).insetBy(dx: -zoomPad, dy: -zoomPad)
                if box.intersects(area), !bounds.contains(box) {
                    UnifiedInkRenderer.drawStroke(stroke, transform: transform, in: ctx, scrollLayout: scrollLayout)
                }
            }
        }
        zoomMargin.frame = area
        zoomMargin.contents = image.cgImage
        layer.insertSublayer(zoomMargin, at: 0)
    }

    private func discardZoomMargin() {
        guard !zoomCoverage.isNull else { return }
        zoomCoverage = .null
        zoomMargin.removeFromSuperlayer()
        zoomMargin.contents = nil
    }

    private func tileLayer(for coord: TileCoord, rect: CGRect, scale: CGFloat) -> CALayer {
        if let existing = tileLayers[coord] {
            if existing.frame != rect { existing.frame = rect }
            existing.contentsScale = scale
            existing.isHidden = false
            return existing
        }
        let sublayer = CALayer()
        sublayer.isOpaque = false
        sublayer.backgroundColor = nil
        sublayer.frame = rect
        sublayer.contentsScale = scale
        sublayer.contentsGravity = .resize
        layer.addSublayer(sublayer)
        tileLayers[coord] = sublayer
        return sublayer
    }

    /// 抬笔瞬间 O(1) 仅增量更新命中的 1~2 块 256×256pt 瓦片，并在同一 `CATransaction` 原子提交。
    func appendStrokes(_ newStrokes: [PKStroke], transform: CGAffineTransform) {
        discardZoomMargin()
        guard !newStrokes.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
        let scale = resolvedDisplayScale
        let size = bounds.size
        ensureGridConfigured(for: size, scale: scale)

        var buckets: [TileCoord: [PKStroke]] = [:]
        for stroke in newStrokes {
            let sBounds = strokeScreenBounds(stroke, transform: transform)
            for coord in tileCoords(intersecting: sBounds) {
                buckets[coord, default: []].append(stroke)
            }
        }
        guard !buckets.isEmpty else { return }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (coord, strokesForTile) in buckets {
            let tRect = tileRect(for: coord)
            guard tRect.width > 0.5, tRect.height > 0.5 else { continue }
            let existing = tileImages[coord]
            let tileTransform = transform.concatenating(CGAffineTransform(translationX: -tRect.minX, y: -tRect.minY))
            let renderer = UIGraphicsImageRenderer(size: tRect.size, format: format)
            let updated = renderer.image { rendererCtx in
                let cgCtx = rendererCtx.cgContext
                existing?.draw(in: CGRect(origin: .zero, size: tRect.size))
                for stroke in strokesForTile {
                    UnifiedInkRenderer.drawStroke(stroke, transform: tileTransform, in: cgCtx, scrollLayout: self.scrollLayout)
                }
            }
            tileImages[coord] = updated
            let sublayer = tileLayer(for: coord, rect: tRect, scale: scale)
            sublayer.contents = updated.cgImage
        }
        CATransaction.commit()
    }

    /// 仅清空并重绘命中 `dirtyScreenRect` 的 1~2 块局部瓦片（部分擦除与套索实时拖拽 < 0.5ms）。
    func renderDirtyRect(_ dirtyScreenRect: CGRect, drawing: PKDrawing, transform: CGAffineTransform) {
        discardZoomMargin()
        guard bounds.width > 1, bounds.height > 1 else {
            clear()
            return
        }
        let scale = resolvedDisplayScale
        if !matchesCurrentBounds {
            renderFullDrawing(drawing, transform: transform)
            return
        }

        let affectedCoords = tileCoords(intersecting: dirtyScreenRect)
        guard !affectedCoords.isEmpty else { return }

        var unionTilesRect = CGRect.null
        for coord in affectedCoords {
            let r = tileRect(for: coord)
            unionTilesRect = unionTilesRect.isNull ? r : unionTilesRect.union(r)
        }

        var buckets: [TileCoord: [PKStroke]] = [:]
        for stroke in drawing.strokes {
            let sBounds = strokeScreenBounds(stroke, transform: transform)
            guard sBounds.intersects(unionTilesRect) else { continue }
            for coord in affectedCoords where sBounds.intersects(tileRect(for: coord)) {
                buckets[coord, default: []].append(stroke)
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for coord in affectedCoords {
            guard let strokesForTile = buckets[coord], !strokesForTile.isEmpty else {
                tileImages.removeValue(forKey: coord)
                if let sublayer = tileLayers[coord] {
                    sublayer.contents = nil
                    sublayer.isHidden = true
                }
                continue
            }
            let tRect = tileRect(for: coord)
            guard tRect.width > 0.5, tRect.height > 0.5 else { continue }
            let tileTransform = transform.concatenating(CGAffineTransform(translationX: -tRect.minX, y: -tRect.minY))
            let renderer = UIGraphicsImageRenderer(size: tRect.size, format: format)
            let rendered = renderer.image { rendererCtx in
                let cgCtx = rendererCtx.cgContext
                for stroke in strokesForTile {
                    UnifiedInkRenderer.drawStroke(stroke, transform: tileTransform, in: cgCtx, scrollLayout: self.scrollLayout)
                }
            }
            tileImages[coord] = rendered
            let sublayer = tileLayer(for: coord, rect: tRect, scale: scale)
            sublayer.contents = rendered.cgImage
        }
        CATransaction.commit()
    }

    /// 预分桶全视口高清重绘：空白瓦片直接置空占 0 字节，仅绘制存在可见笔迹的瓦片。
    func renderFullDrawing(_ drawing: PKDrawing, transform: CGAffineTransform) {
        discardZoomMargin()
        guard bounds.width > 1, bounds.height > 1 else {
            clear()
            return
        }
        let scale = resolvedDisplayScale
        let size = bounds.size
        ensureGridConfigured(for: size, scale: scale)

        if drawing.strokes.isEmpty {
            clearTileContentsOnly()
            return
        }

        let viewportRect = CGRect(origin: .zero, size: size)
        var buckets: [TileCoord: [PKStroke]] = [:]
        for stroke in drawing.strokes {
            let sBounds = strokeScreenBounds(stroke, transform: transform)
            guard sBounds.intersects(viewportRect) else { continue }
            for coord in tileCoords(intersecting: sBounds) {
                buckets[coord, default: []].append(stroke)
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (coord, sublayer) in tileLayers where buckets[coord] == nil {
            tileImages.removeValue(forKey: coord)
            sublayer.contents = nil
            sublayer.isHidden = true
        }
        for (coord, strokesForTile) in buckets {
            let tRect = tileRect(for: coord)
            guard tRect.width > 0.5, tRect.height > 0.5 else { continue }
            let tileTransform = transform.concatenating(CGAffineTransform(translationX: -tRect.minX, y: -tRect.minY))
            let renderer = UIGraphicsImageRenderer(size: tRect.size, format: format)
            let rendered = renderer.image { rendererCtx in
                let cgCtx = rendererCtx.cgContext
                for stroke in strokesForTile {
                    UnifiedInkRenderer.drawStroke(stroke, transform: tileTransform, in: cgCtx, scrollLayout: self.scrollLayout)
                }
            }
            tileImages[coord] = rendered
            let sublayer = tileLayer(for: coord, rect: tRect, scale: scale)
            sublayer.contents = rendered.cgImage
        }
        CATransaction.commit()
    }

    private func clearTileContentsOnly() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tileImages.removeAll(keepingCapacity: true)
        for (_, sublayer) in tileLayers {
            sublayer.contents = nil
            sublayer.isHidden = true
        }
        CATransaction.commit()
    }

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        discardZoomMargin()
        tileImages.removeAll(keepingCapacity: true)
        for (_, sublayer) in tileLayers {
            sublayer.contents = nil
            sublayer.removeFromSuperlayer()
        }
        tileLayers.removeAll(keepingCapacity: true)
        gridSize = .zero
        gridScale = 0
        gridCols = 0
        gridRows = 0
        CATransaction.commit()
    }
}

// MARK: - 120Hz 脏矩形实时预测笔迹预览视图（100% 共享 UnifiedInkRenderer，零 22.4MB 全屏分配、单帧 <0.3ms）

final class LiveStrokePreviewView: UIView {
    /// 仅在当前笔已由投屏所有者接管时连接，工具预览与预测点只留在本机。
    weak var projection: ProjectedInkView?
    var activeBrush: CanvasBrushConfiguration = CanvasBrushConfiguration()
    /// 深色/黑板纸张（`inkAppearance == .dark`）下的实时预览显示色覆盖（与 `PKInkingTool.convertColor` 保持一致；HTML 端保持 `nil`）。
    var displayColorOverride: UIColor?
    var pressureCurve: CanvasPressureCurve = .standard
    var coalescedSamples: [PencilSamplePoint] = []
    var coalescedRibbonPoints: [UnifiedInkRibbonPoint] = []
    var predictedRibbonPoints: [UnifiedInkRibbonPoint] = []
    var snappedShapePreview: SnappedShape? {
        didSet {
            if snappedShapePreview != nil { projection?.invalidateWriting(in: bounds) }
        }
    }
    var snappedStartPoint: CGPoint = .zero
    var activeLassoPoints: [CGPoint] = []
    var activeLassoRect: CGRect?
    var activeTapePreviewRect: CGRect?
    var activeTapeStyle: TapeStyle = .classicCream
    var activeStickyNotePreviewRect: CGRect?
    var activeStickyNoteStyle: StickyNotePaperStyle = .warmButter

    private var lastTailDirtyRect: CGRect = .null
    private var lastFullStrokeDirtyRect: CGRect = .null

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 增量更新已由物理引擎缓存的实时笔迹控制点与预测尾段，仅触发局部脏矩形重绘（-3/-4 样条影响域回看 + 实测最大线宽外扩）。
    func updateActiveRibbon(
        coalesced: [UnifiedInkRibbonPoint],
        predicted: [UnifiedInkRibbonPoint],
        samples: [PencilSamplePoint],
        newCoalescedStartIndex: Int
    ) {
        coalescedRibbonPoints = coalesced
        predictedRibbonPoints = predicted
        coalescedSamples = samples

        var localMaxWidth = PencilStrokeWidthMetrics.clamped(activeBrush.lineWidth)
        var currentDeltaBox = CGRect.null
        let tailStart = max(0, min(newCoalescedStartIndex - 3, max(coalesced.count - 1, 0)))
        if tailStart < coalesced.count {
            for idx in tailStart..<coalesced.count {
                let rp = coalesced[idx]
                localMaxWidth = max(localMaxWidth, max(rp.width, rp.height))
                let r = CGRect(x: rp.location.x, y: rp.location.y, width: 0.1, height: 0.1)
                currentDeltaBox = currentDeltaBox.isNull ? r : currentDeltaBox.union(r)
            }
        }
        for rp in predicted {
            localMaxWidth = max(localMaxWidth, max(rp.width, rp.height))
            let r = CGRect(x: rp.location.x, y: rp.location.y, width: 0.1, height: 0.1)
            currentDeltaBox = currentDeltaBox.isNull ? r : currentDeltaBox.union(r)
        }
        let pad = max(localMaxWidth * 2.4 + 12.0, 24.0)
        if !currentDeltaBox.isNull {
            currentDeltaBox = currentDeltaBox.insetBy(dx: -pad, dy: -pad)
        }

        // 计算下一帧需要清除的“当前预测 + 最后 4 个实点”尾段脏区（完整覆盖二次 B-Spline 邻接段影响域）
        var nextTailBox = CGRect.null
        let keepTailStart = max(0, coalesced.count - 4)
        if keepTailStart < coalesced.count {
            for idx in keepTailStart..<coalesced.count {
                let p = coalesced[idx].location
                let r = CGRect(x: p.x, y: p.y, width: 0.1, height: 0.1)
                nextTailBox = nextTailBox.isNull ? r : nextTailBox.union(r)
            }
        }
        for rp in predicted {
            let r = CGRect(x: rp.location.x, y: rp.location.y, width: 0.1, height: 0.1)
            nextTailBox = nextTailBox.isNull ? r : nextTailBox.union(r)
        }
        if !nextTailBox.isNull {
            nextTailBox = nextTailBox.insetBy(dx: -pad, dy: -pad)
        }

        let dirty: CGRect
        if lastTailDirtyRect.isNull {
            dirty = currentDeltaBox
        } else if currentDeltaBox.isNull {
            dirty = lastTailDirtyRect
        } else {
            dirty = lastTailDirtyRect.union(currentDeltaBox)
        }

        lastTailDirtyRect = nextTailBox
        if !currentDeltaBox.isNull {
            lastFullStrokeDirtyRect = lastFullStrokeDirtyRect.isNull
                ? currentDeltaBox
                : lastFullStrokeDirtyRect.union(currentDeltaBox)
        }

        let clipped = dirty.intersection(bounds)
        if !clipped.isNull && !clipped.isEmpty {
            setNeedsDisplay(clipped)
            projection?.invalidateWriting(in: clipped)
        }
    }

    func clearAll() {
        projection?.cancelWriting()
        let hadFullCanvasOverlay = (snappedShapePreview != nil || !activeLassoPoints.isEmpty || activeLassoRect != nil || activeTapePreviewRect != nil || activeStickyNotePreviewRect != nil)
        let strokeDirtyToClear = lastFullStrokeDirtyRect.union(lastTailDirtyRect).intersection(bounds)

        coalescedSamples.removeAll(keepingCapacity: true)
        coalescedRibbonPoints.removeAll(keepingCapacity: true)
        predictedRibbonPoints.removeAll(keepingCapacity: true)
        snappedShapePreview = nil
        activeLassoPoints.removeAll(keepingCapacity: true)
        activeLassoRect = nil
        activeTapePreviewRect = nil
        activeStickyNotePreviewRect = nil
        displayColorOverride = nil
        lastTailDirtyRect = .null
        lastFullStrokeDirtyRect = .null

        if hadFullCanvasOverlay {
            setNeedsDisplay()
        } else if !strokeDirtyToClear.isNull && !strokeDirtyToClear.isEmpty {
            setNeedsDisplay(strokeDirtyToClear)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        // 1. 正在拉出的记忆胶带预览
        if let tapeRect = activeTapePreviewRect, tapeRect.width > 4, tapeRect.height > 4 {
            TapeStyleRenderer.draw(style: activeTapeStyle, isRevealed: false, in: ctx, rect: tapeRect)
        }

        // 1b. 正在拉出的纸质便签预览
        if let stickyRect = activeStickyNotePreviewRect, stickyRect.width > 8, stickyRect.height > 8 {
            StickyNoteRenderer.drawPlacementPreview(style: activeStickyNoteStyle, in: ctx, rect: stickyRect)
        }

        // 2. 正在圈画的套索虚线路径
        if activeLassoPoints.count >= 2 {
            ctx.saveGState()
            let path = UIBezierPath()
            for (idx, pt) in activeLassoPoints.enumerated() {
                if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            UIColor.white.withAlphaComponent(0.75).setStroke()
            path.lineWidth = 3.5
            path.stroke()
            InkColor.notabilityBlue.uiColor.setStroke()
            path.lineWidth = 2.0
            path.setLineDash([6, 4], count: 2, phase: 0)
            path.stroke()
            ctx.restoreGState()
        }

        // 2b. 正在拖拽的方形框选预览（柔和半透明高亮 + 双层高对比虚线框 + 四角精调标尺角标）
        if let lassoRect = activeLassoRect, lassoRect.width > 1, lassoRect.height > 1 {
            ctx.saveGState()
            let cornerRadius: CGFloat = min(6, min(lassoRect.width, lassoRect.height) * 0.25)
            let rectPath = UIBezierPath(roundedRect: lassoRect, cornerRadius: cornerRadius)
            InkColor.notabilityBlue.uiColor.withAlphaComponent(0.08).setFill()
            rectPath.fill()

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            UIColor.white.withAlphaComponent(0.85).setStroke()
            rectPath.lineWidth = 3.2
            rectPath.stroke()

            InkColor.notabilityBlue.uiColor.setStroke()
            rectPath.lineWidth = 1.8
            rectPath.setLineDash([6, 4], count: 2, phase: 0)
            rectPath.stroke()

            let arm = min(12.0, min(lassoRect.width, lassoRect.height) * 0.28)
            if arm >= 4 {
                let brackets = UIBezierPath()
                // 左上
                brackets.move(to: CGPoint(x: lassoRect.minX, y: lassoRect.minY + arm))
                brackets.addLine(to: CGPoint(x: lassoRect.minX, y: lassoRect.minY))
                brackets.addLine(to: CGPoint(x: lassoRect.minX + arm, y: lassoRect.minY))
                // 右上
                brackets.move(to: CGPoint(x: lassoRect.maxX - arm, y: lassoRect.minY))
                brackets.addLine(to: CGPoint(x: lassoRect.maxX, y: lassoRect.minY))
                brackets.addLine(to: CGPoint(x: lassoRect.maxX, y: lassoRect.minY + arm))
                // 右下
                brackets.move(to: CGPoint(x: lassoRect.maxX, y: lassoRect.maxY - arm))
                brackets.addLine(to: CGPoint(x: lassoRect.maxX, y: lassoRect.maxY))
                brackets.addLine(to: CGPoint(x: lassoRect.maxX - arm, y: lassoRect.maxY))
                // 左下
                brackets.move(to: CGPoint(x: lassoRect.minX + arm, y: lassoRect.maxY))
                brackets.addLine(to: CGPoint(x: lassoRect.minX, y: lassoRect.maxY))
                brackets.addLine(to: CGPoint(x: lassoRect.minX, y: lassoRect.maxY - arm))
                brackets.lineWidth = 2.4
                brackets.lineCapStyle = .round
                brackets.lineJoinStyle = .round
                InkColor.notabilityBlue.uiColor.setStroke()
                brackets.stroke()
            }
            ctx.restoreGState()
        }

        drawWriting(in: ctx, includePrediction: true)
    }

    /// 外屏复用正在书写的笔迹，不带套索、胶带操作框或尚未采到的预测尾段。
    func drawWriting(in ctx: CGContext, includePrediction: Bool) {
        writing(includePrediction: includePrediction).draw(in: ctx)
    }

    func writing(includePrediction: Bool = false, completed: UnifiedInkStrokeSession.CompletedStroke? = nil) -> StrokePreview {
        let shape = completed.map(\.snappedShape) ?? snappedShapePreview
        let points = completed?.ribbonPoints ?? coalescedRibbonPoints
        return StrokePreview(
            activeBrush: activeBrush, displayColorOverride: displayColorOverride, pressureCurve: pressureCurve,
            coalescedSamples: shape == nil ? [] : (completed?.samples ?? coalescedSamples),
            snappedShapePreview: shape, snappedStartPoint: completed?.snappedStart ?? snappedStartPoint,
            allRibbon: includePrediction && !predictedRibbonPoints.isEmpty ? points + predictedRibbonPoints : points
        )
    }
}

/// 抬笔后可独立保留这一笔的绘制数据，下一笔清空本地预览不会影响外屏交接。
@MainActor
struct StrokePreview {
    let activeBrush: CanvasBrushConfiguration
    var displayColorOverride: UIColor?
    let pressureCurve: CanvasPressureCurve
    let coalescedSamples: [PencilSamplePoint]
    let snappedShapePreview: SnappedShape?
    let snappedStartPoint: CGPoint
    let allRibbon: [UnifiedInkRibbonPoint]

    func draw(in ctx: CGContext) {
        if let shape = snappedShapePreview {
            let synthesized = CanvasStrokeEngine.synthesizedSnappedSamples(
                shape: shape,
                startingNear: snappedStartPoint,
                referenceSamples: coalescedSamples
            )
            if synthesized.count >= 2 {
                let ribbon = UnifiedInkRenderer.makeRibbonPoints(
                    from: synthesized,
                    brush: activeBrush,
                    pressureCurve: pressureCurve
                )
                let opaqueColor = displayColorOverride?.withAlphaComponent(1.0) ?? ribbon.opaqueColor
                if activeBrush.dashStyle == .solid {
                    UnifiedInkRenderer.drawUnifiedRibbon(
                        points: ribbon.points,
                        opaqueColor: opaqueColor,
                        strokeAlpha: ribbon.strokeAlpha,
                        isFlatNib: ribbon.isFlatNib,
                        isHighlighter: activeBrush.brushKind == .highlighter,
                        in: ctx
                    )
                } else {
                    drawDashedPreview(
                        locations: synthesized.map(\.location),
                        opaqueColor: opaqueColor,
                        strokeAlpha: ribbon.strokeAlpha,
                        lineWidth: PencilStrokeWidthMetrics.clamped(activeBrush.lineWidth),
                        in: ctx
                    )
                }
            }
            return
        }

        // 4. 120Hz 脏矩形实时预测笔迹（直接消费物理引擎缓存的 UnifiedInkRibbonPoint，与落盘 PKStroke 0.00px 同源）
        guard !allRibbon.isEmpty else { return }

        let opaqueColor = displayColorOverride?.withAlphaComponent(1.0) ?? activeBrush.color.uiColor.withAlphaComponent(1.0)
        let strokeAlpha = allRibbon.first?.opacity ?? min(max(CGFloat(activeBrush.color.alpha), 0.05), 1.0)

        if activeBrush.dashStyle != .solid {
            drawDashedPreview(
                locations: allRibbon.map(\.location),
                opaqueColor: opaqueColor,
                strokeAlpha: strokeAlpha,
                lineWidth: PencilStrokeWidthMetrics.clamped(activeBrush.lineWidth),
                in: ctx
            )
            return
        }

        UnifiedInkRenderer.drawUnifiedRibbon(
            points: allRibbon,
            opaqueColor: opaqueColor,
            strokeAlpha: strokeAlpha,
            isFlatNib: activeBrush.usesFlatCalligraphyNib,
            isHighlighter: activeBrush.brushKind == .highlighter,
            in: ctx
        )
    }

    private func drawDashedPreview(
        locations: [CGPoint],
        opaqueColor: UIColor,
        strokeAlpha: CGFloat,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        guard !locations.isEmpty else { return }
        let path = UIBezierPath()
        for (idx, pt) in locations.enumerated() {
            if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        let pad = max(lineWidth, 2.0) + 4.0
        var tightRect = path.bounds.insetBy(dx: -pad, dy: -pad)
        let pattern = activeBrush.dashStyle.dashPattern(forLineWidth: Double(activeBrush.lineWidth)).map { CGFloat($0) }
        if activeBrush.brushKind == .highlighter,
           SoftInkRenderer.draw(bounds: tightRect, softness: SoftInkRenderer.markerSoftness(lineWidth),
                                color: opaqueColor.cgColor, alpha: strokeAlpha, in: ctx, mask: { mask in
               mask.setLineDash(phase: 0, lengths: pattern)
               mask.setLineWidth(lineWidth)
               mask.setLineCap(.round)
               mask.setLineJoin(.round)
               mask.addPath(path.cgPath)
               mask.strokePath()
           }) {
            return
        }
        let clipBox = ctx.boundingBoxOfClipPath
        if !clipBox.isNull && !clipBox.isInfinite && !clipBox.isEmpty {
            tightRect = tightRect.intersection(clipBox)
            guard !tightRect.isNull, tightRect.width > 0.25, tightRect.height > 0.25 else { return }
        }

        let usesTransparencyLayer = (strokeAlpha < 0.99)
        ctx.saveGState()
        if usesTransparencyLayer {
            ctx.setAlpha(strokeAlpha)
            ctx.beginTransparencyLayer(in: tightRect, auxiliaryInfo: nil)
        }
        opaqueColor.setStroke()
        path.lineWidth = max(0.3, lineWidth)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.setLineDash(pattern, count: pattern.count, phase: 0)
        path.stroke()
        if usesTransparencyLayer {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }
}

// MARK: - Apple Pencil Pro 220×220pt 轻量 GPU 跟随悬停投影视图（0 CPU 高斯模糊、0 全屏分配、纯平移 0 次 draw）

private final class PencilHoverPreviewView: UIView {
    static let canvasSize: CGFloat = 220

    var isPencilTouching: Bool = false {
        didSet { updateVisibilityAndPosition() }
    }
    var hoverState: PencilHoverState = .inactive {
        didSet { updateVisibilityAndPosition() }
    }
    var isHoverPreviewEnabled: Bool = true {
        didSet { updateVisibilityAndPosition() }
    }
    var activeTool: CanvasToolKind = .pen {
        didSet {
            if activeTool != oldValue, !isHidden {
                forceRedrawNextUpdate = true
                setNeedsDisplay()
            }
        }
    }
    var activeBrush: CanvasBrushConfiguration = CanvasBrushConfiguration() {
        didSet {
            if activeBrush != oldValue, !isHidden {
                forceRedrawNextUpdate = true
                setNeedsDisplay()
            }
        }
    }
    var eraserRadius: CGFloat = 7 {
        didSet {
            if abs(eraserRadius - oldValue) > 0.25, !isHidden {
                forceRedrawNextUpdate = true
                setNeedsDisplay()
            }
        }
    }
    var laserColor: UIColor = InkColor.laserRed.uiColor {
        didSet {
            if laserColor != oldValue, !isHidden {
                forceRedrawNextUpdate = true
                setNeedsDisplay()
            }
        }
    }

    private var lastRenderedZ: CGFloat = -1
    private var lastRenderedAlt: CGFloat = -1
    private var lastRenderedAz: CGFloat = -99
    private var lastRenderedRoll: CGFloat = -99
    private var forceRedrawNextUpdate: Bool = true

    private func updateVisibilityAndPosition() {
        let shouldHide = isPencilTouching || !hoverState.isHovering || !isHoverPreviewEnabled
        let wasHidden = isHidden
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = shouldHide
        if !shouldHide {
            center = hoverState.location
        }
        CATransaction.commit()
        guard !shouldHide else { return }

        let z = min(max(hoverState.zOffset, 0), 1)
        let alt = min(max(hoverState.altitudeAngle, 0.14), .pi * 0.5)
        let az = hoverState.azimuthAngle
        let roll = hoverState.rollAngle

        let postureChanged = wasHidden
            || forceRedrawNextUpdate
            || abs(z - lastRenderedZ) > 0.03
            || abs(alt - lastRenderedAlt) > 0.04
            || abs(az - lastRenderedAz) > 0.04
            || abs(roll - lastRenderedRoll) > 0.04

        if postureChanged {
            forceRedrawNextUpdate = false
            lastRenderedZ = z
            lastRenderedAlt = alt
            lastRenderedAz = az
            lastRenderedRoll = roll
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.canvasSize, height: Self.canvasSize))
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard !isPencilTouching, hoverState.isHovering, let ctx = UIGraphicsGetCurrentContext() else { return }
        let pt = CGPoint(x: bounds.midX, y: bounds.midY)
        let z = min(max(hoverState.zOffset, 0), 1)
        let alt = min(max(hoverState.altitudeAngle, 0.14), .pi * 0.5)
        let az = hoverState.azimuthAngle
        let zScale = 1.0 + z * 0.14

        // 1. 双层柔和渐变 3D 锥形笔杆阴影（0 CPU 高斯模糊、0 全屏透明层）
        if activeTool != .laser {
            drawConicalStylusShadow(at: pt, z: z, altitude: alt, azimuth: az, in: ctx)
        }

        // 2. 笔尖 / 扁平滚转切角 / 橡皮虚线圈实时预览
        ctx.saveGState()
        switch activeTool {
        case .pen, .highlighter:
            let w = max(3.6, PencilStrokeWidthMetrics.clamped(activeBrush.lineWidth) * zScale)
            let h = activeBrush.usesFlatCalligraphyNib
                ? max(2.2, w * (activeBrush.brushKind == .highlighter ? 0.34 : 0.42))
                : w
            let nibAngle = az + hoverState.rollAngle

            ctx.translateBy(x: pt.x, y: pt.y)
            ctx.rotate(by: nibAngle)

            let nibRect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            let fillAlpha: CGFloat = activeBrush.brushKind == .highlighter ? 0.38 : 0.28
            ctx.setFillColor(activeBrush.color.uiColor.withAlphaComponent(fillAlpha).cgColor)
            ctx.fillEllipse(in: nibRect)

            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.72).cgColor)
            ctx.setLineWidth(2.1)
            ctx.strokeEllipse(in: nibRect.insetBy(dx: -0.45, dy: -0.45))

            ctx.setStrokeColor(activeBrush.color.uiColor.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: nibRect)

            if activeBrush.usesFlatCalligraphyNib && w >= 5 {
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
                ctx.setLineWidth(1.1)
                ctx.move(to: CGPoint(x: -w * 0.38, y: 0))
                ctx.addLine(to: CGPoint(x: w * 0.38, y: 0))
                ctx.strokePath()
            }

        case .eraser:
            let r = max(3.5, eraserRadius * zScale)
            let ring = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(UIColor.systemBackground.withAlphaComponent(0.24).cgColor)
            ctx.fillEllipse(in: ring)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.68).cgColor)
            ctx.setLineWidth(2.4)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokeEllipse(in: ring)
            ctx.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.strokeEllipse(in: ring)

        case .laser:
            let r: CGFloat = 7 * zScale
            LaserBeamRenderer.drawSpot(at: pt, radius: r, color: laserColor, alpha: 0.85,
                                       halo: true, in: ctx)

        case .stickyNote:
            let s: CGFloat = 11.0 * zScale
            let noteRect = CGRect(x: pt.x - s * 0.5, y: pt.y - s * 0.5, width: s, height: s)
            let path = StickyNoteRenderer.paperOutlinePath(in: noteRect, cornerRadius: 2.0, curlSize: 3.5)
            ctx.setFillColor(StickyNotePaperStyle.warmButter.paperColor.uiColor.withAlphaComponent(0.85).cgColor)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(StickyNotePaperStyle.warmButter.inkAccentColor.uiColor.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.25)
            ctx.addPath(path.cgPath)
            ctx.strokePath()

        case .lasso, .tape, .text, .hand:
            let r: CGFloat = 4.5
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokeEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(InkColor.notabilityBlue.uiColor.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.35)
            ctx.strokeEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()
    }

    private func drawConicalStylusShadow(
        at point: CGPoint,
        z: CGFloat,
        altitude: CGFloat,
        azimuth: CGFloat,
        in ctx: CGContext
    ) {
        let tiltProjection = cos(altitude)
        let coneLength = min(18.0 + tiltProjection * 50.0 + z * 24.0, 86.0)
        let tipRadius = 2.0 + z * 4.8
        let tailRadius = 6.2 + tiltProjection * 8.0 + z * 8.5
        let penumbraPad = 2.5 + z * 6.5
        let tipOffsetX = cos(azimuth) * (1.2 + z * 4.2) + (1.0 + z * 2.8)
        let tipOffsetY = sin(azimuth) * (1.2 + z * 4.2) + (1.6 + z * 3.8)
        let baseOpacity = max(0.045, 0.22 - z * 0.135)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.translateBy(x: point.x + tipOffsetX, y: point.y + tipOffsetY)
        ctx.rotate(by: azimuth)

        // 外层柔和半影锥
        let outerPath = CGMutablePath()
        let outerTipR = tipRadius + penumbraPad
        let outerTailR = tailRadius + penumbraPad * 1.35
        let outerLen = coneLength + penumbraPad
        outerPath.addArc(center: .zero, radius: outerTipR, startAngle: .pi * 0.5, endAngle: -.pi * 0.5, clockwise: false)
        outerPath.addLine(to: CGPoint(x: outerLen, y: -outerTailR))
        outerPath.addArc(center: CGPoint(x: outerLen, y: 0), radius: outerTailR, startAngle: -.pi * 0.5, endAngle: .pi * 0.5, clockwise: false)
        outerPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        let outerColors: [CGColor] = [
            UIColor.black.withAlphaComponent(baseOpacity * 0.36).cgColor,
            UIColor.black.withAlphaComponent(baseOpacity * 0.16).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        if let outerGrad = CGGradient(colorsSpace: colorSpace, colors: outerColors as CFArray, locations: [0.0, 0.45, 1.0]) {
            ctx.drawLinearGradient(
                outerGrad,
                start: CGPoint(x: -outerTipR, y: 0),
                end: CGPoint(x: outerLen + outerTailR, y: 0),
                options: []
            )
        }
        ctx.restoreGState()

        // 内层梯度主锥
        let innerPath = CGMutablePath()
        innerPath.addArc(center: .zero, radius: tipRadius, startAngle: .pi * 0.5, endAngle: -.pi * 0.5, clockwise: false)
        innerPath.addLine(to: CGPoint(x: coneLength, y: -tailRadius))
        innerPath.addArc(center: CGPoint(x: coneLength, y: 0), radius: tailRadius, startAngle: -.pi * 0.5, endAngle: .pi * 0.5, clockwise: false)
        innerPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.clip()
        let innerColors: [CGColor] = [
            UIColor.black.withAlphaComponent(baseOpacity * 0.78).cgColor,
            UIColor.black.withAlphaComponent(baseOpacity * 0.34).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        if let innerGrad = CGGradient(colorsSpace: colorSpace, colors: innerColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(
                innerGrad,
                start: CGPoint(x: -tipRadius, y: 0),
                end: CGPoint(x: coneLength + tailRadius, y: 0),
                options: []
            )
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }
}

// MARK: - 激光笔渲染层（纯 GPU Metal 连续高斯衰减 SDF 光带着色器 + O(1) 增量顶点缓冲，120Hz 零阶梯色带零掉帧）

private struct LaserSegmentVertex {
    var position: SIMD2<Float>
    var segA: SIMD2<Float>
    var segB: SIMD2<Float>
    var outerRadius: Float
    var pad: Float = 0
}

private struct LaserUniforms {
    var viewportSize: SIMD2<Float>
    var headPos: SIMD2<Float>
    var beamColor: SIMD4<Float> // rgb + a(isVividRed: 1 or 0)
    var params0: SIMD4<Float>   // (uniformStrength, showHalo, headActive, headOuterRadius)
}

/// 进程内共享的轻量 Metal 激光渲染管线（运行期仅编译一次极简 SDF + 连续高斯光晕着色器，零外部 .metallib 依赖）。
@MainActor
private final class LaserMetalPipelineCache {
    static let shared = LaserMetalPipelineCache()

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let sdfPipeline: MTLRenderPipelineState?
    let compositePipeline: MTLRenderPipelineState?
    let linearSampler: MTLSamplerState?

    var isAvailable: Bool {
        device != nil && commandQueue != nil && sdfPipeline != nil && compositePipeline != nil && linearSampler != nil
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct LaserSegmentVertex {
        float2 position;
        float2 segA;
        float2 segB;
        float outerRadius;
        float pad;
    };

    struct LaserUniforms {
        float2 viewportSize;
        float2 headPos;
        float4 beamColor;
        float4 params0;
    };

    struct SDFVarying {
        float4 clipPos [[position]];
        float2 fragPoint;
        float2 segA;
        float2 segB;
        float outerRadius;
    };

    vertex SDFVarying laserSDFVertex(
        const device LaserSegmentVertex* vertices [[buffer(0)]],
        constant LaserUniforms& uniforms [[buffer(1)]],
        uint vid [[vertex_id]]
    ) {
        LaserSegmentVertex v = vertices[vid];
        float2 vp = max(uniforms.viewportSize, float2(1.0f, 1.0f));
        float2 ndc = float2(
            (v.position.x / vp.x) * 2.0f - 1.0f,
            1.0f - (v.position.y / vp.y) * 2.0f
        );
        SDFVarying out;
        out.clipPos = float4(ndc, 0.0f, 1.0f);
        out.fragPoint = v.position;
        out.segA = v.segA;
        out.segB = v.segB;
        out.outerRadius = v.outerRadius;
        return out;
    }

    fragment float4 laserSDFFragment(SDFVarying in [[stage_in]]) {
        float2 pa = in.fragPoint - in.segA;
        float2 ba = in.segB - in.segA;
        float baDot = dot(ba, ba);
        float h = (baDot > 1e-5f) ? clamp(dot(pa, ba) / baDot, 0.0f, 1.0f) : 0.0f;
        float dist = length(pa - ba * h);
        float field = clamp(1.0f - dist / max(in.outerRadius, 0.5f), 0.0f, 1.0f);
        return float4(field, 0.0f, 0.0f, 1.0f);
    }

    struct CompositeVarying {
        float4 clipPos [[position]];
        float2 uv;
        float2 fragPoint;
    };

    vertex CompositeVarying laserCompositeVertex(
        constant LaserUniforms& uniforms [[buffer(0)]],
        uint vid [[vertex_id]]
    ) {
        float2 uv = float2(float((vid << 1) & 2), float(vid & 2));
        CompositeVarying out;
        out.uv = uv;
        out.clipPos = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
        out.fragPoint = uv * max(uniforms.viewportSize, float2(1.0f, 1.0f));
        return out;
    }

    static inline float4 evalContinuousLaserGlow(
        float field,
        float strength,
        float showHalo,
        float3 baseColor,
        float isVividRed
    ) {
        if (field <= 0.0004f || strength <= 0.001f) {
            return float4(0.0f);
        }
        float r = clamp(1.0f - field, 0.0f, 1.0f);
        float strengthAlpha = pow(clamp(strength, 0.0f, 1.0f), 1.08f);
        float coreStrength = pow(clamp(strength, 0.0f, 1.0f), 1.45f);

        if (showHalo > 0.5f) {
            // C-infinity 连续双高斯光晕 + 白热亮核，外缘严格 smoothstep 收敛至 0，彻底消除离散分层阶梯感
            float edgeWindow = smoothstep(1.0f, 0.78f, r);
            float bodyWidth = (isVividRed > 0.5f) ? 0.31f : 0.27f;
            float haloWidth = (isVividRed > 0.5f) ? 0.57f : 0.53f;
            float gBody = 0.94f * exp(-pow(r / bodyWidth, 2.7f));
            float gHalo = 0.64f * exp(-pow(r / haloWidth, 1.75f));
            float radialAlpha = (gBody + gHalo - gBody * gHalo) * edgeWindow;
            float alpha = clamp(radialAlpha * strengthAlpha, 0.0f, 1.0f);

            float core = 0.96f * exp(-pow(r / 0.135f, 2.35f)) * smoothstep(0.32f, 0.04f, r) * coreStrength;
            float3 rgb = mix(baseColor, float3(1.0f, 1.0f, 1.0f), clamp(core, 0.0f, 1.0f));
            return float4(rgb * alpha, alpha);
        } else {
            float edgeAlpha = smoothstep(1.0f, 0.74f, r) * 0.94f;
            float alpha = clamp(edgeAlpha * strengthAlpha, 0.0f, 1.0f);
            float core = 0.92f * exp(-pow(r / 0.34f, 2.6f)) * smoothstep(0.58f, 0.15f, r) * coreStrength;
            float3 rgb = mix(baseColor, float3(1.0f, 1.0f, 1.0f), clamp(core, 0.0f, 1.0f));
            return float4(rgb * alpha, alpha);
        }
    }

    fragment float4 laserCompositeFragment(
        CompositeVarying in [[stage_in]],
        constant LaserUniforms& uniforms [[buffer(0)]],
        texture2d<float> fieldTex [[texture(0)]],
        sampler fieldSampler [[sampler(0)]]
    ) {
        float strength = uniforms.params0.x;
        float showHalo = uniforms.params0.y;
        float headActive = uniforms.params0.z;
        float headOuterRadius = uniforms.params0.w;
        float3 baseColor = uniforms.beamColor.rgb;
        float isVividRed = uniforms.beamColor.a;

        float beamField = fieldTex.sample(fieldSampler, in.uv).r;
        float headField = 0.0f;
        if (headActive > 0.5f) {
            float dHead = length(in.fragPoint - uniforms.headPos);
            headField = clamp(1.0f - dHead / max(headOuterRadius, 0.5f), 0.0f, 1.0f);
        }

        if (headActive > 0.5f && strength >= 0.995f) {
            // 落笔期间将光斑头与轨迹距离场无缝融合，消除头尾接缝
            float merged = max(beamField, headField);
            return evalContinuousLaserGlow(merged, 1.0f, showHalo, baseColor, isVividRed);
        }

        float4 beamCol = evalContinuousLaserGlow(beamField, strength, showHalo, baseColor, isVividRed);
        if (headActive > 0.5f) {
            float4 headCol = evalContinuousLaserGlow(headField, 1.0f, showHalo, baseColor, isVividRed);
            return headCol + beamCol * (1.0f - headCol.a);
        }
        return beamCol;
    }
    """

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let library = try? dev.makeLibrary(source: Self.shaderSource, options: nil),
              let sdfVert = library.makeFunction(name: "laserSDFVertex"),
              let sdfFrag = library.makeFunction(name: "laserSDFFragment"),
              let compVert = library.makeFunction(name: "laserCompositeVertex"),
              let compFrag = library.makeFunction(name: "laserCompositeFragment") else {
            self.device = nil
            self.commandQueue = nil
            self.sdfPipeline = nil
            self.compositePipeline = nil
            self.linearSampler = nil
            return
        }

        let sdfDesc = MTLRenderPipelineDescriptor()
        sdfDesc.vertexFunction = sdfVert
        sdfDesc.fragmentFunction = sdfFrag
        sdfDesc.colorAttachments[0].pixelFormat = .r16Float
        sdfDesc.colorAttachments[0].isBlendingEnabled = true
        sdfDesc.colorAttachments[0].rgbBlendOperation = .max
        sdfDesc.colorAttachments[0].alphaBlendOperation = .max
        sdfDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        sdfDesc.colorAttachments[0].destinationRGBBlendFactor = .one
        sdfDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        sdfDesc.colorAttachments[0].destinationAlphaBlendFactor = .one

        let compDesc = MTLRenderPipelineDescriptor()
        compDesc.vertexFunction = compVert
        compDesc.fragmentFunction = compFrag
        compDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        compDesc.colorAttachments[0].isBlendingEnabled = false

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge

        guard let sdfPSO = try? dev.makeRenderPipelineState(descriptor: sdfDesc),
              let compPSO = try? dev.makeRenderPipelineState(descriptor: compDesc),
              let sampler = dev.makeSamplerState(descriptor: samplerDesc) else {
            self.device = nil
            self.commandQueue = nil
            self.sdfPipeline = nil
            self.compositePipeline = nil
            self.linearSampler = nil
            return
        }

        self.device = dev
        self.commandQueue = queue
        self.sdfPipeline = sdfPSO
        self.compositePipeline = compPSO
        self.linearSampler = sampler
    }
}

/// 当运行环境不支持 Metal 时的平滑柔光兜底视图（使用 `LaserBeamRenderer` 连续径向渐变与柔化光晕，绝不退回离散阶梯圈）。
private final class CanvasLaserFallbackView: UIView {
    var samples: [LaserBeamRenderer.BeamSample] = []
    var head: CGPoint?
    var settings: LaserSettings = LaserSettings(mode: .trail, color: .laserRed, dotDiameter: 14, trailFadeDurationSeconds: 1.5, showOuterHalo: true)
    var uniformStrength: CGFloat = 1.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        LaserBeamRenderer.draw(
            samples: samples,
            head: head,
            mode: settings.mode,
            color: settings.color.uiColor,
            dotDiameter: CGFloat(min(max(settings.dotDiameter, 6), 36)),
            showGlowHalo: settings.showOuterHalo,
            trailFadeDuration: max(settings.trailFadeDurationSeconds, 0.3),
            uniformStrength: uniformStrength,
            in: ctx
        )
    }
}

private final class CanvasLaserOverlayView: UIView {
    /// 零拷贝离屏 IOSurface 交换槽（绕开 CAMetalLayer.present，100% 杜绝 iPadOS 右上角 Metal Performance HUD 弹出，同时保持 Apple Silicon 120Hz 零拷贝渲染）。
    private final class LaserSurfaceSlot {
        let surface: IOSurfaceRef
        let texture: MTLTexture
        var inFlight: Bool = false

        init(surface: IOSurfaceRef, texture: MTLTexture) {
            self.surface = surface
            self.texture = texture
        }
    }

    var settings: LaserSettings = LaserSettings(mode: .trail, color: .laserRed, dotDiameter: 14, trailFadeDurationSeconds: 1.5, showOuterHalo: true) {
        didSet {
            if settings != oldValue {
                handleSettingsChanged()
            }
        }
    }

    // 使用普通 CALayer 承载零拷贝 IOSurface，严禁创建 CAMetalLayer 或调用 present(drawable)
    private let surfaceLayer = CALayer()
    private var surfacePool: [LaserSurfaceSlot] = []
    private var surfacePoolPixelSize: CGSize = .zero
    private var presentedSlotIndex: Int?
    private var renderGeneration: UInt64 = 0
    private var frameSerial: UInt64 = 0
    private var latestPresentedSerial: UInt64 = 0
    private var fallbackView: CanvasLaserFallbackView?
    private let pipelineCache = LaserMetalPipelineCache.shared

    // O(1) 增量顶点缓冲（已提交笔段 + 实时尾部微段）
    private var samples: [LaserBeamRenderer.BeamSample] = []
    private var activeStrokePoints: [CGPoint] = []
    private var lastCommittedMidPoint: CGPoint?
    private var committedVertices: [LaserSegmentVertex] = []
    private var tailVertices: [LaserSegmentVertex] = []
    private var uploadedCommittedVertexCount: Int = 0
    private var vertexBuffer: MTLBuffer?
    private var vertexBufferCapacity: Int = 0
    private var fieldTexture: MTLTexture?
    private var fieldTextureSize: CGSize = .zero

    private var head: CGPoint?
    private var isActivelyDrawing: Bool = false
    private var lastLiftTime: CFTimeInterval?
    private var currentUniformStrength: CGFloat = 1.0
    private var needsRender: Bool = false
    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true

        if pipelineCache.isAvailable {
            surfaceLayer.isOpaque = false
            surfaceLayer.backgroundColor = UIColor.clear.cgColor
            surfaceLayer.contentsGravity = .resize
            surfaceLayer.actions = [
                "bounds": NSNull(),
                "position": NSNull(),
                "contents": NSNull(),
                "contentsScale": NSNull(),
                "hidden": NSNull()
            ]
            layer.addSublayer(surfaceLayer)
        } else {
            installFallbackViewIfNeeded()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func installFallbackViewIfNeeded() {
        guard fallbackView == nil else { return }
        let fb = CanvasLaserFallbackView(frame: bounds)
        fb.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(fb)
        fallbackView = fb
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateSurfaceLayerMetrics()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateSurfaceLayerMetrics()
        if !isHidden && (!committedVertices.isEmpty || !tailVertices.isEmpty || head != nil) {
            needsRender = true
            renderFrameIfNeeded()
        }
    }

    private func currentRenderScale() -> CGFloat {
        min(max(window?.screen.scale ?? traitCollection.displayScale, 1.0), 2.0)
    }

    private func updateSurfaceLayerMetrics() {
        guard pipelineCache.isAvailable else { return }
        let scale = currentRenderScale()
        CATransaction.withoutActions {
            surfaceLayer.frame = bounds
            surfaceLayer.contentsScale = scale
        }
    }

    private func ensureSurfacePool(device: MTLDevice, pixelWidth: Int, pixelHeight: Int) -> Bool {
        let targetW = max(1, pixelWidth)
        let targetH = max(1, pixelHeight)
        if !surfacePool.isEmpty,
           Int(surfacePoolPixelSize.width) == targetW,
           Int(surfacePoolPixelSize.height) == targetH {
            return true
        }

        // 尺寸变化时先递增代次使旧在途帧失效，并重建 3 槽零拷贝 IOSurface 环形池
        renderGeneration &+= 1
        surfacePool.removeAll(keepingCapacity: true)
        presentedSlotIndex = nil
        CATransaction.withoutActions {
            surfaceLayer.contents = nil
        }

        let bytesPerElement = 4
        let align = 64
        let bytesPerRow = ((targetW * bytesPerElement + align - 1) / align) * align
        let allocSize = bytesPerRow * targetH
        let props: [CFString: Any] = [
            kIOSurfaceWidth: targetW,
            kIOSurfaceHeight: targetH,
            kIOSurfaceBytesPerElement: bytesPerElement,
            kIOSurfaceBytesPerRow: bytesPerRow,
            kIOSurfaceAllocSize: allocSize,
            kIOSurfacePixelFormat: Int(kCVPixelFormatType_32BGRA)
        ]

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: targetW,
            height: targetH,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget]
        texDesc.storageMode = .shared

        var created: [LaserSurfaceSlot] = []
        created.reserveCapacity(3)
        for _ in 0..<3 {
            guard let surface = IOSurfaceCreate(props as CFDictionary),
                  let texture = device.makeTexture(descriptor: texDesc, iosurface: surface, plane: 0) else {
                surfacePoolPixelSize = .zero
                return false
            }
            created.append(LaserSurfaceSlot(surface: surface, texture: texture))
        }

        surfacePool = created
        surfacePoolPixelSize = CGSize(width: targetW, height: targetH)
        return true
    }

    private func acquireAvailableSurfaceSlotIndex() -> Int? {
        for idx in 0..<surfacePool.count {
            if !surfacePool[idx].inFlight && idx != presentedSlotIndex {
                return idx
            }
        }
        return nil
    }

    private var currentBeamOuterRadius: Float {
        let radius = max(CGFloat(settings.dotDiameter) * 0.5, 4.0)
        let baseBeamWidth = max(radius * 0.92, 4.8)
        let outer = settings.showOuterHalo ? (baseBeamWidth * 1.52) : (baseBeamWidth * 0.56)
        return Float(outer)
    }

    private var currentHeadOuterRadius: Float {
        let radius = max(CGFloat(settings.dotDiameter) * 0.5, 4.0)
        let outer = settings.showOuterHalo ? (radius * 2.38) : (radius * 1.06)
        return Float(outer)
    }

    private static func resolvedBeamColorComponents(from color: UIColor) -> SIMD4<Float> {
        let opaque = color.withAlphaComponent(1.0)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        let isVividRed: Bool
        let resolved: UIColor
        if opaque.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil),
           min(hue, 1 - hue) <= 0.03, saturation >= 0.6, brightness >= 0.6 {
            isVividRed = true
            resolved = UIColor(hue: hue, saturation: max(saturation, 0.96), brightness: 1.0, alpha: 1.0)
        } else {
            isVividRed = false
            resolved = opaque
        }
        var r: CGFloat = 1, g: CGFloat = 0.23, b: CGFloat = 0.18, a: CGFloat = 1
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = resolved.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components, converted.numberOfComponents >= 3 {
            r = comps[0]; g = comps[1]; b = comps[2]
        } else {
            resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        }
        return SIMD4<Float>(Float(r), Float(g), Float(b), isVividRed ? 1.0 : 0.0)
    }

    private func handleSettingsChanged() {
        if settings.mode == .dot {
            samples.removeAll(keepingCapacity: true)
            activeStrokePoints.removeAll(keepingCapacity: true)
            lastCommittedMidPoint = nil
            committedVertices.removeAll(keepingCapacity: true)
            tailVertices.removeAll(keepingCapacity: true)
            uploadedCommittedVertexCount = 0
        } else if !samples.isEmpty {
            rebuildVerticesFromAllSamples()
        }
        if !isHidden {
            needsRender = true
            renderFrameIfNeeded()
        }
    }

    func begin(at points: [CGPoint]) {
        guard let first = points.first else { return }
        let now = CACurrentMediaTime()
        isHidden = false
        updateSurfaceLayerMetrics()

        head = points.last ?? first
        isActivelyDrawing = true
        lastLiftTime = nil
        currentUniformStrength = 1.0

        if settings.mode == .trail {
            activeStrokePoints = [first]
            lastCommittedMidPoint = nil
            samples.append(LaserBeamRenderer.BeamSample(point: first, time: now, isStart: true))
            for pt in points.dropFirst() where LaserBeamRenderer.shouldAppend(point: pt, after: activeStrokePoints.last, minDistance: 2.0) {
                appendIncrementalPoint(pt, now: now)
            }
            trimOverflowIfNeeded()
            rebuildLiveTailVertices()
        } else {
            samples.removeAll(keepingCapacity: true)
            activeStrokePoints.removeAll(keepingCapacity: true)
            lastCommittedMidPoint = nil
            committedVertices.removeAll(keepingCapacity: true)
            tailVertices.removeAll(keepingCapacity: true)
            uploadedCommittedVertexCount = 0
        }

        needsRender = true
        startDisplayLink()
        // 落笔首帧同步提交，确保笔尖零帧延迟亮起
        renderFrameIfNeeded()
    }

    func move(along points: [CGPoint]) {
        guard !points.isEmpty else { return }
        if head == nil {
            begin(at: points)
            return
        }
        let now = CACurrentMediaTime()
        head = points.last
        isActivelyDrawing = true
        lastLiftTime = nil
        currentUniformStrength = 1.0

        if settings.mode == .trail {
            var appendedAny = false
            for pt in points where LaserBeamRenderer.shouldAppend(point: pt, after: activeStrokePoints.last, minDistance: 2.0) {
                appendIncrementalPoint(pt, now: now)
                appendedAny = true
            }
            if appendedAny {
                trimOverflowIfNeeded()
            }
            rebuildLiveTailVertices()
        }
        needsRender = true
        startDisplayLink()
    }

    func end(finalPoints: [CGPoint] = []) {
        let now = CACurrentMediaTime()
        if settings.mode == .trail {
            for pt in finalPoints where LaserBeamRenderer.shouldAppend(point: pt, after: activeStrokePoints.last, minDistance: 1.5) {
                appendIncrementalPoint(pt, now: now)
            }
            finalizeActiveStrokeIntoCommittedVertices()
            trimOverflowIfNeeded()
        }
        head = nil
        isActivelyDrawing = false
        if settings.mode == .dot {
            clear()
        } else {
            lastLiftTime = now
            currentUniformStrength = 1.0
            needsRender = true
            startDisplayLink()
            renderFrameIfNeeded()
        }
    }

    func clear() {
        head = nil
        isActivelyDrawing = false
        lastLiftTime = nil
        currentUniformStrength = 1.0
        needsRender = false
        samples.removeAll(keepingCapacity: true)
        activeStrokePoints.removeAll(keepingCapacity: true)
        lastCommittedMidPoint = nil
        committedVertices.removeAll(keepingCapacity: true)
        tailVertices.removeAll(keepingCapacity: true)
        uploadedCommittedVertexCount = 0
        stopDisplayLink()
        // 递增代次立即丢弃所有在途离屏帧，并释放距离场与 IOSurface 缓冲池，空闲态零 GPU 显存占用
        renderGeneration &+= 1
        presentedSlotIndex = nil
        CATransaction.withoutActions {
            surfaceLayer.contents = nil
        }
        surfacePool.removeAll()
        surfacePoolPixelSize = .zero
        fieldTexture = nil
        fieldTextureSize = .zero
        if let fb = fallbackView {
            fb.samples.removeAll()
            fb.head = nil
            fb.setNeedsDisplay()
        }
        isHidden = true
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { clear() }
    }

    // MARK: O(1) 增量胶囊顶点生成（平滑二次贝塞尔微段细分）

    private func appendIncrementalPoint(_ pt: CGPoint, now: CFTimeInterval) {
        samples.append(LaserBeamRenderer.BeamSample(point: pt, time: now, isStart: false))
        activeStrokePoints.append(pt)
        let n = activeStrokePoints.count
        let outerR = currentBeamOuterRadius
        if n == 2 {
            let p0 = activeStrokePoints[0]
            let p1 = activeStrokePoints[1]
            let mid = CGPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
            Self.appendCapsule(from: p0, to: mid, outerRadius: outerR, into: &committedVertices)
            lastCommittedMidPoint = mid
        } else if n >= 3 {
            let ctrl = activeStrokePoints[n - 2]
            let pCur = activeStrokePoints[n - 1]
            let start = lastCommittedMidPoint ?? activeStrokePoints[0]
            let nextMid = CGPoint(x: (ctrl.x + pCur.x) * 0.5, y: (ctrl.y + pCur.y) * 0.5)
            Self.appendQuadCurveCapsules(from: start, control: ctrl, to: nextMid, outerRadius: outerR, into: &committedVertices)
            lastCommittedMidPoint = nextMid
        }
    }

    private func rebuildLiveTailVertices() {
        tailVertices.removeAll(keepingCapacity: true)
        guard settings.mode == .trail, !activeStrokePoints.isEmpty else { return }
        let outerR = currentBeamOuterRadius
        if activeStrokePoints.count == 1 {
            let p = activeStrokePoints[0]
            Self.appendCapsule(from: p, to: p, outerRadius: outerR, into: &tailVertices)
        } else if let last = activeStrokePoints.last {
            let start = lastCommittedMidPoint ?? activeStrokePoints[0]
            Self.appendCapsule(from: start, to: last, outerRadius: outerR, into: &tailVertices)
        }
    }

    private func finalizeActiveStrokeIntoCommittedVertices() {
        let n = activeStrokePoints.count
        let outerR = currentBeamOuterRadius
        if n == 1 {
            let p = activeStrokePoints[0]
            Self.appendCapsule(from: p, to: p, outerRadius: outerR, into: &committedVertices)
        } else if n >= 2, let last = activeStrokePoints.last {
            let start = lastCommittedMidPoint ?? activeStrokePoints[0]
            Self.appendCapsule(from: start, to: last, outerRadius: outerR, into: &committedVertices)
        }
        activeStrokePoints.removeAll(keepingCapacity: true)
        lastCommittedMidPoint = nil
        tailVertices.removeAll(keepingCapacity: true)
    }

    private func trimOverflowIfNeeded() {
        guard samples.count > LaserBeamRenderer.maxActiveSamples else { return }
        LaserBeamRenderer.trimOverflow(in: &samples)
        rebuildVerticesFromAllSamples()
    }

    private func rebuildVerticesFromAllSamples() {
        committedVertices.removeAll(keepingCapacity: true)
        tailVertices.removeAll(keepingCapacity: true)
        uploadedCommittedVertexCount = 0
        let outerR = currentBeamOuterRadius

        var stroke: [CGPoint] = []
        func flushStroke() {
            let n = stroke.count
            guard n > 0 else { return }
            if n == 1 {
                Self.appendCapsule(from: stroke[0], to: stroke[0], outerRadius: outerR, into: &committedVertices)
            } else if n == 2 {
                Self.appendCapsule(from: stroke[0], to: stroke[1], outerRadius: outerR, into: &committedVertices)
            } else {
                let firstMid = CGPoint(x: (stroke[0].x + stroke[1].x) * 0.5, y: (stroke[0].y + stroke[1].y) * 0.5)
                Self.appendCapsule(from: stroke[0], to: firstMid, outerRadius: outerR, into: &committedVertices)
                var prevMid = firstMid
                for i in 1..<(n - 1) {
                    let nextMid = CGPoint(x: (stroke[i].x + stroke[i + 1].x) * 0.5, y: (stroke[i].y + stroke[i + 1].y) * 0.5)
                    Self.appendQuadCurveCapsules(from: prevMid, control: stroke[i], to: nextMid, outerRadius: outerR, into: &committedVertices)
                    prevMid = nextMid
                }
                Self.appendCapsule(from: prevMid, to: stroke[n - 1], outerRadius: outerR, into: &committedVertices)
            }
            stroke.removeAll(keepingCapacity: true)
        }

        for sample in samples {
            if sample.isStart && !stroke.isEmpty {
                flushStroke()
            }
            stroke.append(sample.point)
        }
        flushStroke()
        activeStrokePoints.removeAll(keepingCapacity: true)
        lastCommittedMidPoint = nil
    }

    private static func appendQuadCurveCapsules(
        from p0: CGPoint,
        control ctrl: CGPoint,
        to p2: CGPoint,
        outerRadius: Float,
        into vertices: inout [LaserSegmentVertex]
    ) {
        let approxLen = hypot(ctrl.x - p0.x, ctrl.y - p0.y) + hypot(p2.x - ctrl.x, p2.y - ctrl.y)
        let steps = min(max(Int(ceil(approxLen / 4.0)), 1), 8)
        var prev = p0
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let mt = 1.0 - t
            let cur = CGPoint(
                x: mt * mt * p0.x + 2.0 * mt * t * ctrl.x + t * t * p2.x,
                y: mt * mt * p0.y + 2.0 * mt * t * ctrl.y + t * t * p2.y
            )
            appendCapsule(from: prev, to: cur, outerRadius: outerRadius, into: &vertices)
            prev = cur
        }
    }

    private static func appendCapsule(
        from a: CGPoint,
        to b: CGPoint,
        outerRadius: Float,
        into vertices: inout [LaserSegmentVertex]
    ) {
        let ax = Float(a.x), ay = Float(a.y)
        let bx = Float(b.x), by = Float(b.y)
        let r = max(outerRadius, 1.0)
        let dx = bx - ax
        let dy = by - ay
        let len = hypot(dx, dy)
        let tx: Float
        let ty: Float
        if len > 1e-4 {
            tx = dx / len
            ty = dy / len
        } else {
            tx = 1.0
            ty = 0.0
        }
        let nx = -ty
        let ny = tx

        // 沿切向和法向各外扩 r（覆盖圆头与完整高斯光晕边缘，外缘严格在 r 处平滑衰减为 0）
        let pad = r + 1.0
        let aExt = SIMD2<Float>(ax - tx * pad, ay - ty * pad)
        let bExt = SIMD2<Float>(bx + tx * pad, by + ty * pad)
        let nVec = SIMD2<Float>(nx * pad, ny * pad)

        let p0 = aExt - nVec
        let p1 = aExt + nVec
        let p2 = bExt - nVec
        let p3 = bExt + nVec

        let sA = SIMD2<Float>(ax, ay)
        let sB = SIMD2<Float>(bx, by)

        vertices.append(LaserSegmentVertex(position: p0, segA: sA, segB: sB, outerRadius: r))
        vertices.append(LaserSegmentVertex(position: p1, segA: sA, segB: sB, outerRadius: r))
        vertices.append(LaserSegmentVertex(position: p2, segA: sA, segB: sB, outerRadius: r))
        vertices.append(LaserSegmentVertex(position: p2, segA: sA, segB: sB, outerRadius: r))
        vertices.append(LaserSegmentVertex(position: p1, segA: sA, segB: sB, outerRadius: r))
        vertices.append(LaserSegmentVertex(position: p3, segA: sA, segB: sB, outerRadius: r))
    }

    // MARK: 120Hz ProMotion 显示循环与纯 GPU Metal 双通道渲染

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        if !isActivelyDrawing && head == nil {
            let strength = LaserBeamRenderer.uniformGroupStrength(
                isActivelyDrawing: false,
                lastLiftTime: lastLiftTime,
                trailFadeDuration: settings.trailFadeDurationSeconds,
                now: CACurrentMediaTime()
            )
            if strength <= 0.001 || samples.isEmpty {
                clear()
                return
            }
            if abs(strength - currentUniformStrength) > 0.003 {
                currentUniformStrength = strength
                needsRender = true
            }
        }
        renderFrameIfNeeded()
    }

    private func ensureFieldTexture(device: MTLDevice, widthPoints: CGFloat, heightPoints: CGFloat) -> MTLTexture? {
        // 离屏 SDF 距离场采用 1x 逻辑点分辨率 + R16Float 浮点精度 + 硬件双线性采样，兼顾零色带精度与极低显存带宽
        let texW = max(1, Int(ceil(widthPoints)))
        let texH = max(1, Int(ceil(heightPoints)))
        if let existing = fieldTexture,
           Int(fieldTextureSize.width) == texW,
           Int(fieldTextureSize.height) == texH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float,
            width: texW,
            height: texH,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        let created = device.makeTexture(descriptor: desc)
        fieldTexture = created
        fieldTextureSize = CGSize(width: texW, height: texH)
        return created
    }

    private func syncIncrementalVertexBuffer(device: MTLDevice) -> (buffer: MTLBuffer, count: Int)? {
        let committedCount = committedVertices.count
        let tailCount = tailVertices.count
        let totalCount = committedCount + tailCount
        guard totalCount > 0 else { return nil }

        let stride = MemoryLayout<LaserSegmentVertex>.stride
        if vertexBuffer == nil || totalCount > vertexBufferCapacity {
            var newCap = max(vertexBufferCapacity, 1024)
            while newCap < totalCount { newCap *= 2 }
            guard let newBuf = device.makeBuffer(length: newCap * stride, options: .storageModeShared) else {
                return nil
            }
            vertexBuffer = newBuf
            vertexBufferCapacity = newCap
            uploadedCommittedVertexCount = 0
        }
        guard let buf = vertexBuffer else { return nil }
        let basePtr = buf.contents()

        // O(1) 仅上传新增 committed 顶点段
        if uploadedCommittedVertexCount > committedCount {
            uploadedCommittedVertexCount = 0
        }
        let newCommitted = committedCount - uploadedCommittedVertexCount
        if newCommitted > 0 {
            let byteOffset = uploadedCommittedVertexCount * stride
            committedVertices.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                memcpy(basePtr.advanced(by: byteOffset), src.advanced(by: byteOffset), newCommitted * stride)
            }
            uploadedCommittedVertexCount = committedCount
        }
        if tailCount > 0 {
            let tailOffset = committedCount * stride
            tailVertices.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                memcpy(basePtr.advanced(by: tailOffset), src, tailCount * stride)
            }
        }
        return (buf, totalCount)
    }

    private func renderFrameIfNeeded() {
        guard needsRender, !isHidden, bounds.width >= 2, bounds.height >= 2 else { return }

        guard pipelineCache.isAvailable,
              let device = pipelineCache.device,
              let queue = pipelineCache.commandQueue,
              let sdfPSO = pipelineCache.sdfPipeline,
              let compPSO = pipelineCache.compositePipeline,
              let sampler = pipelineCache.linearSampler else {
            needsRender = false
            installFallbackViewIfNeeded()
            if let fb = fallbackView {
                fb.samples = samples
                fb.head = head
                fb.settings = settings
                fb.uniformStrength = currentUniformStrength
                fb.setNeedsDisplay()
            }
            return
        }

        let scale = currentRenderScale()
        let pixelW = max(1, Int((bounds.width * scale).rounded()))
        let pixelH = max(1, Int((bounds.height * scale).rounded()))

        guard let fieldTex = ensureFieldTexture(device: device, widthPoints: bounds.width, heightPoints: bounds.height),
              ensureSurfacePool(device: device, pixelWidth: pixelW, pixelHeight: pixelH) else {
            needsRender = false
            installFallbackViewIfNeeded()
            if let fb = fallbackView {
                fb.samples = samples
                fb.head = head
                fb.settings = settings
                fb.uniformStrength = currentUniformStrength
                fb.setNeedsDisplay()
            }
            return
        }

        // 若所有非展示槽均在 GPU 渲染中，保留 needsRender 等待最快完成槽回调立即续绘，绝不阻塞主线程
        guard let slotIndex = acquireAvailableSurfaceSlotIndex(),
              let cmdBuf = queue.makeCommandBuffer() else {
            return
        }

        needsRender = false
        let slot = surfacePool[slotIndex]
        slot.inFlight = true
        let capturedGeneration = renderGeneration
        frameSerial &+= 1
        let capturedSerial = frameSerial

        var uniforms = LaserUniforms(
            viewportSize: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            headPos: head.map { SIMD2<Float>(Float($0.x), Float($0.y)) } ?? SIMD2<Float>(-9999, -9999),
            beamColor: Self.resolvedBeamColorComponents(from: settings.color.uiColor),
            params0: SIMD4<Float>(
                Float(currentUniformStrength),
                settings.showOuterHalo ? 1.0 : 0.0,
                head != nil ? 1.0 : 0.0,
                currentHeadOuterRadius
            )
        )

        // Pass 1：离屏 R16Float Max-SDF 连续欧氏距离场（零拐角/自交亮斑，O(1) 增量顶点）
        let sdfPassDesc = MTLRenderPassDescriptor()
        sdfPassDesc.colorAttachments[0].texture = fieldTex
        sdfPassDesc.colorAttachments[0].loadAction = .clear
        sdfPassDesc.colorAttachments[0].storeAction = .store
        sdfPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        if let sdfEncoder = cmdBuf.makeRenderCommandEncoder(descriptor: sdfPassDesc) {
            if settings.mode == .trail, let (vBuf, vCount) = syncIncrementalVertexBuffer(device: device), vCount > 0 {
                sdfEncoder.setRenderPipelineState(sdfPSO)
                sdfEncoder.setVertexBuffer(vBuf, offset: 0, index: 0)
                sdfEncoder.setVertexBytes(&uniforms, length: MemoryLayout<LaserUniforms>.stride, index: 1)
                sdfEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vCount)
            }
            sdfEncoder.endEncoding()
        }

        // Pass 2：连续双高斯发光色带 + 实时径向光斑离屏合成至零拷贝 IOSurface 纹理（完全不调用 CAMetalLayer.present）
        let compPassDesc = MTLRenderPassDescriptor()
        compPassDesc.colorAttachments[0].texture = slot.texture
        compPassDesc.colorAttachments[0].loadAction = .clear
        compPassDesc.colorAttachments[0].storeAction = .store
        compPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        if let compEncoder = cmdBuf.makeRenderCommandEncoder(descriptor: compPassDesc) {
            compEncoder.setRenderPipelineState(compPSO)
            compEncoder.setVertexBytes(&uniforms, length: MemoryLayout<LaserUniforms>.stride, index: 0)
            compEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<LaserUniforms>.stride, index: 0)
            compEncoder.setFragmentTexture(fieldTex, index: 0)
            compEncoder.setFragmentSamplerState(sampler, index: 0)
            compEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            compEncoder.endEncoding()
        }

        cmdBuf.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard capturedGeneration == self.renderGeneration,
                          slotIndex < self.surfacePool.count else {
                        return
                    }
                    self.surfacePool[slotIndex].inFlight = false
                    guard !self.isHidden else { return }
                    if capturedSerial > self.latestPresentedSerial {
                        self.latestPresentedSerial = capturedSerial
                        let surface = self.surfacePool[slotIndex].surface
                        CATransaction.withoutActions {
                            self.surfaceLayer.contents = surface
                        }
                        self.presentedSlotIndex = slotIndex
                    }
                    if self.needsRender {
                        self.renderFrameIfNeeded()
                    }
                }
            }
        }
        cmdBuf.commit()
    }
}

// MARK: - 记忆胶带纹理渲染器与交互视图

enum TapeStyleRenderer {
    static func palette(for style: TapeStyle) -> (fill: UIColor, accent: UIColor, edge: UIColor) {
        switch style {
        case .classicCream:
            return (UIColor(red: 0.945, green: 0.875, blue: 0.678, alpha: 0.96), UIColor.white.withAlphaComponent(0.36), UIColor(red: 0.63, green: 0.49, blue: 0.19, alpha: 1))
        case .blueprintGrid:
            return (UIColor(red: 0.553, green: 0.690, blue: 0.941, alpha: 0.96), UIColor.white.withAlphaComponent(0.32), UIColor(red: 0.21, green: 0.35, blue: 0.66, alpha: 1))
        case .stripedAmber:
            return (UIColor(red: 0.933, green: 0.710, blue: 0.212, alpha: 0.96), UIColor.white.withAlphaComponent(0.35), UIColor(red: 0.58, green: 0.40, blue: 0.08, alpha: 1))
        case .slateMinimal:
            return (UIColor(red: 0.722, green: 0.753, blue: 0.808, alpha: 0.96), UIColor.white.withAlphaComponent(0.28), UIColor(red: 0.32, green: 0.36, blue: 0.44, alpha: 1))
        case .sageDot:
            return (UIColor(red: 0.584, green: 0.776, blue: 0.631, alpha: 0.96), UIColor.white.withAlphaComponent(0.42), UIColor(red: 0.24, green: 0.46, blue: 0.30, alpha: 1))
        }
    }

    static func draw(style: TapeStyle, isRevealed: Bool, in ctx: CGContext, rect: CGRect) {
        let colors = palette(for: style)
        let shape = TapeArt.outline(in: rect)
        let unit = max(rect.height / TapeArt.defaultSize.height, 0.35)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        if isRevealed {
            ctx.addPath(shape)
            ctx.setFillColor(colors.fill.withAlphaComponent(0.14).cgColor)
            ctx.fillPath()
            ctx.addPath(shape)
            ctx.setStrokeColor(colors.edge.withAlphaComponent(0.82).cgColor)
            ctx.setLineWidth(1.5 * unit)
            ctx.setLineDash(phase: 0, lengths: [5 * unit, 4 * unit])
            ctx.strokePath()
            return
        }

        ctx.addPath(shape)
        ctx.clip()
        ctx.setFillColor(colors.fill.cgColor)
        ctx.fill(rect)

        switch style {
        case .classicCream, .stripedAmber:
            ctx.setStrokeColor(colors.accent.cgColor)
            ctx.setLineWidth(3.5 * unit)
            let lean = rect.height * 0.75
            let gap = 14 * unit
            var x = rect.minX - lean
            while x < rect.maxX + lean {
                ctx.move(to: CGPoint(x: x, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: x + lean, y: rect.minY))
                x += gap
            }
            ctx.strokePath()

        case .blueprintGrid:
            ctx.setStrokeColor(colors.accent.cgColor)
            ctx.setLineWidth(1.0)
            let step = max(10, 12 * unit)
            var x = rect.minX + step
            while x < rect.maxX {
                ctx.move(to: CGPoint(x: x, y: rect.minY))
                ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.minY + step
            while y < rect.maxY {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            ctx.strokePath()

        case .sageDot:
            ctx.setFillColor(colors.accent.cgColor)
            let step = max(10, 12 * unit)
            let dotR = max(1.6, 2.0 * unit)
            var y = rect.minY + step * 0.5
            while y < rect.maxY {
                var x = rect.minX + step * 0.5
                while x < rect.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - dotR, y: y - dotR, width: dotR * 2, height: dotR * 2))
                    x += step
                }
                y += step
            }

        case .slateMinimal:
            ctx.setStrokeColor(colors.accent.cgColor)
            ctx.setLineWidth(1.2)
            ctx.move(to: CGPoint(x: rect.minX, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            ctx.strokePath()
        }

        ctx.setFillColor(colors.edge.withAlphaComponent(0.22).cgColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.maxY - 2 * unit, width: rect.width, height: 2 * unit))
    }
}

private final class TapeStripView: UIView {
    var annotation: TapeAnnotation {
        didSet { setNeedsDisplay() }
    }
    var onTapToggle: ((UUID) -> Void)?
    var onDeleteRequested: ((UUID) -> Void)?

    init(annotation: TapeAnnotation) {
        self.annotation = annotation
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 6))

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.55
        addGestureRecognizer(longPress)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleTap() {
        UIView.transition(with: self, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.onTapToggle?(self.annotation.id)
        }
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        onDeleteRequested?(annotation.id)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        TapeStyleRenderer.draw(style: annotation.style, isRevealed: annotation.isRevealed, in: ctx, rect: bounds.insetBy(dx: 1, dy: 1))
    }
}

// MARK: - 交互式角度直尺（支持双指连续旋转/拖动、柔和磁吸触觉、双击精确设角与沿尺绘直线）

final class InteractiveRulerView: UIView, UIGestureRecognizerDelegate {
    private static let rulerLength: CGFloat = 1400
    static let rulerHeight: CGFloat = 72
    /// 手指触控垂直命中半高（总命中高度 136pt），保持 Apple Pencil 尺边吸附高度 72pt 不变。
    static let fingerTouchHalfHeight: CGFloat = 68
    static let snapStepRadians: CGFloat = .pi / 4.0
    static let snapToleranceRadians: CGFloat = 1.6 * .pi / 180.0
    static let snapMaxAngularVelocity: CGFloat = 1.8
    static let degreeBadgeMinHitSize = CGSize(width: 76, height: 36)

    private(set) var angleRadians: CGFloat = 0
    private(set) var rulerCenter: CGPoint = CGPoint(x: 420, y: 360)
    /// 当前 HTML 页面实时缩放倍率（在 `.followPageScale` 模式下同步缩放厘米刻度）。
    var pageZoomScale: CGFloat = 1.0 {
        didSet {
            if abs(pageZoomScale - oldValue) > 0.002 {
                updateScaleModeBadge()
                setNeedsDisplay()
            }
        }
    }

    var angleDegrees: Double {
        Self.normalizedDegrees(Double(angleRadians) * 180.0 / .pi)
    }

    var degreeBadgeText: String? { degreeBadge.text }
    var degreeBadgeFrameInRuler: CGRect { degreeBadge.frame }

    var onAngleAligned: ((CGPoint, Int) -> Void)?
    var onAngleChanged: ((Double) -> Void)?
    var onRequestExactAngleInput: ((Double) -> Void)?

    private var rotationGestureBaseAngle: CGFloat?
    private var lastRotationMidpointInSuperview: CGPoint?
    private var lastSnappedBucket: Int?
    private let panRecognizer = UIPanGestureRecognizer()
    private let rotationRecognizer = UIRotationGestureRecognizer()
    private let degreeBadgeDoubleTap = UITapGestureRecognizer()
    private let degreeBadge = UILabel()
    private let scaleUnitBadge = UILabel()
    private let backdropView: UIVisualEffectView
    private nonisolated(unsafe) var settingsObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            backdropView = UIVisualEffectView(effect: glass)
        } else {
            backdropView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        }
        super.init(frame: CGRect(x: 0, y: 0, width: Self.rulerLength, height: Self.rulerHeight))
        isOpaque = false
        backgroundColor = .clear
        hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 10))

        backdropView.frame = bounds
        backdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdropView.layer.cornerRadius = 10
        backdropView.layer.masksToBounds = true
        backdropView.layer.borderWidth = 1
        backdropView.layer.borderColor = UIColor.separator.withAlphaComponent(0.55).cgColor
        backdropView.isUserInteractionEnabled = false
        addSubview(backdropView)

        degreeBadge.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        degreeBadge.textColor = .label
        degreeBadge.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.90)
        degreeBadge.textAlignment = .center
        degreeBadge.layer.cornerRadius = 18
        degreeBadge.layer.masksToBounds = true
        degreeBadge.layer.borderWidth = 0.85
        degreeBadge.layer.borderColor = UIColor.separator.cgColor
        let badgeSize = Self.degreeBadgeMinHitSize
        degreeBadge.frame = CGRect(
            x: (Self.rulerLength - badgeSize.width) * 0.5,
            y: (Self.rulerHeight - badgeSize.height) * 0.5,
            width: badgeSize.width,
            height: badgeSize.height
        )
        degreeBadge.text = "0°"
        degreeBadge.isUserInteractionEnabled = true
        degreeBadge.accessibilityIdentifier = "html.ruler.degreeBadge"
        degreeBadge.accessibilityLabel = "直尺角度"
        degreeBadge.accessibilityHint = "双击直接输入精确角度"
        addSubview(degreeBadge)

        scaleUnitBadge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        scaleUnitBadge.textColor = .secondaryLabel
        scaleUnitBadge.textAlignment = .left
        scaleUnitBadge.frame = CGRect(
            x: degreeBadge.frame.maxX + 8,
            y: (Self.rulerHeight - 16) * 0.5,
            width: 84,
            height: 16
        )
        scaleUnitBadge.isUserInteractionEnabled = false
        addSubview(scaleUnitBadge)
        updateScaleModeBadge()

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .inkBridgePencilSettingsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScaleModeBadge()
                self?.setNeedsDisplay()
            }
        }

        degreeBadgeDoubleTap.addTarget(self, action: #selector(handleDegreeBadgeDoubleTap))
        degreeBadgeDoubleTap.numberOfTapsRequired = 2
        degreeBadgeDoubleTap.numberOfTouchesRequired = 1
        degreeBadgeDoubleTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        degreeBadgeDoubleTap.delegate = self
        degreeBadge.addGestureRecognizer(degreeBadgeDoubleTap)

        panRecognizer.addTarget(self, action: #selector(handlePan(_:)))
        panRecognizer.minimumNumberOfTouches = 1
        panRecognizer.maximumNumberOfTouches = 2
        panRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        panRecognizer.delegate = self
        panRecognizer.require(toFail: degreeBadgeDoubleTap)
        addGestureRecognizer(panRecognizer)

        rotationRecognizer.addTarget(self, action: #selector(handleRotation(_:)))
        rotationRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        rotationRecognizer.delegate = self
        addGestureRecognizer(rotationRecognizer)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    /// 计算当前 iPad 屏幕物理 1cm 对应的 UIKit 逻辑点数（iPad mini 326 PPI / @2x = 163 pt/in；其余 iPad 264 PPI / @2x = 132 pt/in）。
    static func physicalPointsPerCentimeter() -> CGFloat {
        let screenBounds = UIScreen.main.bounds
        let shortSide = min(screenBounds.width, screenBounds.height)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let pointsPerInch: CGFloat = shortSide <= 760 ? 163.0 : 132.0
            return pointsPerInch / 2.54
        }
        return 153.0 / 2.54
    }

    /// 按当前设置的直尺刻度基准（跟随 HTML 缩放 vs 按平板物理长度固定）计算每厘米点数。
    func pointsPerCentimeter() -> CGFloat {
        switch InkBridgePreferencesStore.shared.rulerScaleMode {
        case .followPageScale:
            return (96.0 / 2.54) * max(0.25, pageZoomScale)
        case .fixedDeviceLength:
            return Self.physicalPointsPerCentimeter()
        }
    }

    private func updateScaleModeBadge() {
        switch InkBridgePreferencesStore.shared.rulerScaleMode {
        case .followPageScale:
            let pct = Int((max(0.25, pageZoomScale) * 100.0).rounded())
            scaleUnitBadge.text = pct == 100 ? "缩放 · cm" : "\(pct)% · cm"
        case .fixedDeviceLength:
            scaleUnitBadge.text = "实物 · cm"
        }
    }

    static func normalizedDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var mod = degrees.truncatingRemainder(dividingBy: 180.0)
        if mod < 0 { mod += 180.0 }
        if mod >= 180.0 - 1e-6 || abs(mod) < 1e-6 {
            return 0.0
        }
        return mod
    }

    static func formattedAngleText(for degrees: Double) -> String {
        let norm = normalizedDegrees(degrees)
        let roundedTenth = (norm * 10.0).rounded() / 10.0
        let wrapped = roundedTenth >= 180.0 ? 0.0 : roundedTenth
        if abs(wrapped - wrapped.rounded()) < 0.05 {
            return "\(Int(wrapped.rounded()))°"
        }
        return String(format: "%.1f°", wrapped)
    }

    static func editableAngleString(for degrees: Double) -> String {
        let formatted = formattedAngleText(for: degrees)
        return formatted.hasSuffix("°") ? String(formatted.dropLast()) : formatted
    }

    static func fingerHitBounds(for bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.minX,
            y: bounds.midY - fingerTouchHalfHeight,
            width: bounds.width,
            height: fingerTouchHalfHeight * 2
        )
    }

    private static func isPencilOnlyEvent(_ event: UIEvent?) -> Bool {
        guard let touches = event?.allTouches, !touches.isEmpty else { return false }
        return touches.allSatisfy { $0.type == .pencil }
    }

    private func degreeBadgeHitContains(pointInSelf point: CGPoint) -> Bool {
        let badgePoint = convert(point, to: degreeBadge)
        let minW = max(degreeBadge.bounds.width, Self.degreeBadgeMinHitSize.width)
        let minH = max(degreeBadge.bounds.height, Self.degreeBadgeMinHitSize.height)
        let extraW = max(0, (minW - degreeBadge.bounds.width) * 0.5) + 4
        let extraH = max(0, (minH - degreeBadge.bounds.height) * 0.5) + 4
        return degreeBadge.bounds.insetBy(dx: -extraW, dy: -extraH).contains(badgePoint)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden, alpha > 0.01 else { return false }
        if Self.isPencilOnlyEvent(event) {
            return bounds.contains(point)
        }
        if degreeBadgeHitContains(pointInSelf: point) {
            return true
        }
        return Self.fingerHitBounds(for: bounds).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
        if !Self.isPencilOnlyEvent(event), degreeBadgeHitContains(pointInSelf: point) {
            return degreeBadge
        }
        return self.point(inside: point, with: event) ? self : nil
    }

    func placeCentered(in containerBounds: CGRect) {
        rulerCenter = CGPoint(x: containerBounds.midX, y: containerBounds.midY)
        applyTransform()
    }

    /// 以度数直接设定直尺角度（支持 0~360、负角与小数度，自动规范化并同步角标与外部回调）。
    func setAngleDegrees(_ degrees: Double) {
        guard degrees.isFinite else { return }
        let normalized = Self.normalizedDegrees(degrees)
        rotationGestureBaseAngle = nil
        lastRotationMidpointInSuperview = nil
        lastSnappedBucket = nil
        angleRadians = CGFloat(normalized) * .pi / 180.0
        applyTransform()
    }

    func triggerExactAngleInput() {
        onRequestExactAngleInput?(angleDegrees)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        (gestureRecognizer === panRecognizer && otherGestureRecognizer === rotationRecognizer)
            || (gestureRecognizer === rotationRecognizer && otherGestureRecognizer === panRecognizer)
    }

    @objc private func handleDegreeBadgeDoubleTap() {
        triggerExactAngleInput()
    }

    private func clampedCenter(_ candidate: CGPoint, in parent: UIView) -> CGPoint {
        CGPoint(
            x: min(max(candidate.x, 40), max(parent.bounds.width - 40, 40)),
            y: min(max(candidate.y, 40), max(parent.bounds.height - 40, 40))
        )
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let delta = recognizer.translation(in: parent)
        recognizer.setTranslation(.zero, in: parent)
        rulerCenter = clampedCenter(
            CGPoint(x: rulerCenter.x + delta.x, y: rulerCenter.y + delta.y),
            in: parent
        )
        applyTransform()
    }

    @objc private func handleRotation(_ recognizer: UIRotationGestureRecognizer) {
        let midpoint = superview.map { recognizer.location(in: $0) }
        let isPanActive = panRecognizer.state == .began || panRecognizer.state == .changed
        applyRotationGesture(
            state: recognizer.state,
            rotation: recognizer.rotation,
            velocity: recognizer.velocity,
            midpointInSuperview: midpoint,
            isPanActive: isPanActive
        )
    }

    /// 绝对基准连续旋转：`.began` 锁定起始角，`.changed` 始终从 `rotationGestureBaseAngle + rotation` 推算，
    /// 绝不每帧清零 `rotation` 或以磁吸角覆写连续基准，根除 120Hz 低速旋转卡死问题。
    func applyRotationGesture(
        state: UIGestureRecognizer.State,
        rotation: CGFloat,
        velocity: CGFloat = 0,
        midpointInSuperview: CGPoint? = nil,
        isPanActive: Bool = false
    ) {
        switch state {
        case .began:
            rotationGestureBaseAngle = angleRadians
            lastRotationMidpointInSuperview = midpointInSuperview
            let nearestBucket = Int((angleRadians / Self.snapStepRadians).rounded())
            let snappedRad = CGFloat(nearestBucket) * Self.snapStepRadians
            lastSnappedBucket = abs(angleRadians - snappedRad) <= 0.002 ? nearestBucket : nil

        case .changed:
            let base = rotationGestureBaseAngle ?? angleRadians
            if rotationGestureBaseAngle == nil {
                rotationGestureBaseAngle = base
            }
            if !isPanActive,
               let prevMid = lastRotationMidpointInSuperview,
               let curMid = midpointInSuperview {
                let candidate = CGPoint(
                    x: rulerCenter.x + (curMid.x - prevMid.x),
                    y: rulerCenter.y + (curMid.y - prevMid.y)
                )
                if let parent = superview {
                    rulerCenter = clampedCenter(candidate, in: parent)
                } else {
                    rulerCenter = candidate
                }
            }
            lastRotationMidpointInSuperview = midpointInSuperview

            let rawContinuousAngle = base + rotation
            let nearestBucket = Int((rawContinuousAngle / Self.snapStepRadians).rounded())
            let snappedRad = CGFloat(nearestBucket) * Self.snapStepRadians
            let diff = abs(rawContinuousAngle - snappedRad)
            let isLowAngularVelocity = abs(velocity) <= Self.snapMaxAngularVelocity

            let resolvedAngle: CGFloat
            if diff <= Self.snapToleranceRadians && isLowAngularVelocity {
                resolvedAngle = snappedRad
                let normalizedDeg = ((nearestBucket * 45) % 180 + 180) % 180
                if lastSnappedBucket != nearestBucket {
                    lastSnappedBucket = nearestBucket
                    onAngleAligned?(rulerCenter, normalizedDeg)
                }
            } else {
                resolvedAngle = rawContinuousAngle
                if diff > Self.snapToleranceRadians * 1.4 {
                    lastSnappedBucket = nil
                }
            }

            angleRadians = resolvedAngle
            applyTransform()

        case .ended, .cancelled, .failed:
            rotationGestureBaseAngle = nil
            lastRotationMidpointInSuperview = nil
            lastSnappedBucket = nil

        default:
            break
        }
    }

    private func applyTransform() {
        center = rulerCenter
        transform = CGAffineTransform(rotationAngle: angleRadians)
        let currentDegrees = angleDegrees
        degreeBadge.text = Self.formattedAngleText(for: currentDegrees)
        degreeBadge.transform = CGAffineTransform(rotationAngle: -angleRadians)
        onAngleChanged?(currentDegrees)
        setNeedsDisplay()
    }

    /// 若 Apple Pencil 笔尖靠近直尺上边缘或下边缘（`<= snapDistance`），将笔尖坐标投影锁紧到尺边。
    func projectOntoRulerEdgeIfNear(
        _ pointInSuperview: CGPoint,
        snapDistance: CGFloat = 24.0
    ) -> (projected: CGPoint, edgeSign: CGFloat)? {
        guard !isHidden else { return nil }
        let dx = pointInSuperview.x - rulerCenter.x
        let dy = pointInSuperview.y - rulerCenter.y
        let cosA = cos(-angleRadians)
        let sinA = sin(-angleRadians)
        let localX = dx * cosA - dy * sinA
        let localY = dx * sinA + dy * cosA

        let halfH = Self.rulerHeight * 0.5
        let halfL = Self.rulerLength * 0.5
        guard abs(localX) <= halfL else { return nil }

        let distTop = abs(localY - (-halfH))
        let distBottom = abs(localY - halfH)
        let chosenSign: CGFloat
        if distTop <= snapDistance && distTop <= distBottom {
            chosenSign = -1
        } else if distBottom <= snapDistance {
            chosenSign = 1
        } else {
            return nil
        }

        let snappedLocalY = chosenSign * (halfH + 1.5)
        let invCos = cos(angleRadians)
        let invSin = sin(angleRadians)
        let worldX = rulerCenter.x + localX * invCos - snappedLocalY * invSin
        let worldY = rulerCenter.y + localX * invSin + snappedLocalY * invCos
        return (CGPoint(x: worldX, y: worldY), chosenSign)
    }

    /// 锁死已吸附的直尺边缘（`edgeSign == -1` 上边缘 / `1` 下边缘），即使笔尖跨过中线也绝不跳边。
    func projectOntoLockedEdge(_ pointInSuperview: CGPoint, edgeSign: CGFloat) -> CGPoint {
        let dx = pointInSuperview.x - rulerCenter.x
        let dy = pointInSuperview.y - rulerCenter.y
        let cosA = cos(-angleRadians)
        let sinA = sin(-angleRadians)
        let localX = min(max(dx * cosA - dy * sinA, -Self.rulerLength * 0.5), Self.rulerLength * 0.5)
        let snappedLocalY = edgeSign * (Self.rulerHeight * 0.5 + 1.5)
        let invCos = cos(angleRadians)
        let invSin = sin(angleRadians)
        return CGPoint(
            x: rulerCenter.x + localX * invCos - snappedLocalY * invSin,
            y: rulerCenter.y + localX * invSin + snappedLocalY * invCos
        )
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()

        let ptPerCm = max(10.0, pointsPerCentimeter())
        let mmStep = ptPerCm / 10.0
        let drawFineMM = mmStep >= 2.6
        let margin: CGFloat = 18.0
        let totalSpan = bounds.width - margin * 2.0
        let maxMM = Int(floor(totalSpan / mmStep))

        let minorColor = UIColor.label.withAlphaComponent(0.36).cgColor
        let halfCmColor = UIColor.label.withAlphaComponent(0.56).cgColor
        let majorColor = UIColor.label.withAlphaComponent(0.84).cgColor

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: UIColor.label.withAlphaComponent(0.76)
        ]
        let badgeAvoidRect = degreeBadge.frame.insetBy(dx: -8, dy: -2).union(scaleUnitBadge.frame.insetBy(dx: -4, dy: -2))

        for mm in 0...maxMM {
            let isMajor = (mm % 10 == 0)
            let isHalf = (mm % 5 == 0) && !isMajor
            if !isMajor && !isHalf && !drawFineMM { continue }

            let x = margin + CGFloat(mm) * mmStep
            let tickLen: CGFloat = isMajor ? 15.0 : (isHalf ? 10.5 : 6.0)
            ctx.setStrokeColor(isMajor ? majorColor : (isHalf ? halfCmColor : minorColor))
            ctx.setLineWidth(isMajor ? 1.3 : (isHalf ? 1.0 : 0.72))

            // 上边缘精密刻度
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: tickLen))
            // 下边缘精密刻度
            ctx.move(to: CGPoint(x: x, y: bounds.height))
            ctx.addLine(to: CGPoint(x: x, y: bounds.height - tickLen))
            ctx.strokePath()

            if isMajor {
                let cm = mm / 10
                let text = (cm == 0 ? "0 cm" : "\(cm)") as NSString
                let size = text.size(withAttributes: labelAttrs)
                let labelOrigin = CGPoint(x: x - (cm == 0 ? 2 : size.width * 0.5), y: tickLen + 2.0)
                let labelRect = CGRect(origin: labelOrigin, size: size)
                if labelRect.minX >= 6 && labelRect.maxX <= bounds.width - 6 && !labelRect.intersects(badgeAvoidRect) {
                    text.draw(at: labelOrigin, withAttributes: labelAttrs)
                }
            }
        }
        ctx.restoreGState()
    }
}

// MARK: - HTML 贴图渲染层（位于笔迹层下方，保障贴图上的手写笔迹始终清晰可见）与选中手柄编辑覆层

final class HTMLCanvasImageLayerView: UIView {
    private var items: [HTMLCanvasImageItem] = []
    private var imageProvider: ((HTMLCanvasImageItem) -> UIImage?)?
    private var cardViews: [UUID: HTMLRenderedImageCardView] = [:]
    private var scrollLayout = CoursewareScrollLayout()
    private var anchorTransform = InkAnchorTransform(
        contentToScreen: .identity,
        screenToContent: .identity,
        visibleContainerClipRect: .zero,
        isGlobalBlackboard: false
    )

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    /// 将选中 HTML 贴图中的深色文字与线稿矢量化为可被部分/整笔橡皮擦擦除的真实 `[PKStroke]`（输出位于当前可见内容坐标系，已含裁剪、翻转与旋转）。
    static func vectorizeImageToPKStrokes(
        source: UIImage,
        item: HTMLCanvasImageItem,
        displayedRect: CGRect
    ) -> [PKStroke] {
        guard displayedRect.width >= 4, displayedRect.height >= 4 else { return [] }
        var plainItem = item
        plainItem.isInkStamp = false
        guard let prepared = HTMLRenderedImageCardView.processedImage(from: source, item: plainItem),
              let cgImage = prepared.cgImage ?? HTMLRenderedImageCardView.normalizedCGImage(from: prepared) else {
            return []
        }

        let maxDim = max(displayedRect.width, displayedRect.height)
        let aspect = displayedRect.width / max(displayedRect.height, 1)
        let targetLongEdge = min(340.0, max(120.0, maxDim * 1.15))

        func extractStrokes(longEdge: CGFloat) -> [PKStroke] {
            let gridW: Int
            let gridH: Int
            if aspect >= 1 {
                gridW = max(32, Int(longEdge.rounded()))
                gridH = max(24, Int((longEdge / aspect).rounded()))
            } else {
                gridH = max(32, Int(longEdge.rounded()))
                gridW = max(24, Int((longEdge * aspect).rounded()))
            }

            let bytesPerPixel = 4
            let bytesPerRow = gridW * bytesPerPixel
            var pixels = [UInt8](repeating: 255, count: gridH * bytesPerRow)
            guard let ctx = CGContext(
                data: &pixels,
                width: gridW,
                height: gridH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return [] }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: gridW, height: gridH))
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridW, height: gridH))

            // 1. 统计亮度直方图并计算自适应 Otsu 阈值，兼容白底截图、灰底扫描件与彩笔标注
            var hist = [Int](repeating: 0, count: 256)
            var lumaGrid = [UInt8](repeating: 255, count: gridW * gridH)
            let totalPixels = gridW * gridH
            for i in 0..<totalPixels {
                let off = i * 4
                let a = Int(pixels[off + 3])
                if a < 16 {
                    lumaGrid[i] = 255
                    hist[255] += 1
                    continue
                }
                let r = Int(pixels[off])
                let g = Int(pixels[off + 1])
                let b = Int(pixels[off + 2])
                let luma = min(255, max(0, (299 * r + 587 * g + 114 * b) / 1000))
                lumaGrid[i] = UInt8(luma)
                hist[luma] += 1
            }

            var cumulative = 0
            var p5 = 0
            var p85 = 255
            var foundP5 = false
            for level in 0..<256 {
                cumulative += hist[level]
                if !foundP5 && cumulative * 100 >= totalPixels * 5 {
                    p5 = level
                    foundP5 = true
                }
                if cumulative * 100 >= totalPixels * 85 {
                    p85 = level
                    break
                }
            }

            var sumAll: Double = 0
            for level in 0..<256 { sumAll += Double(level * hist[level]) }
            var sumBg: Double = 0
            var wBg = 0
            var maxVar: Double = -1
            var otsuThreshold = 180
            for level in 0..<256 {
                wBg += hist[level]
                if wBg == 0 { continue }
                let wFg = totalPixels - wBg
                if wFg == 0 { break }
                sumBg += Double(level * hist[level])
                let mBg = sumBg / Double(wBg)
                let mFg = (sumAll - sumBg) / Double(wFg)
                let diff = mBg - mFg
                let betweenVar = Double(wBg) * Double(wFg) * diff * diff
                if betweenVar > maxVar {
                    maxVar = betweenVar
                    otsuThreshold = level
                }
            }

            let contrast = p85 - p5
            let threshold: Int
            if contrast < 14 {
                threshold = min(210, max(40, p85 - 12))
            } else {
                threshold = min(max(otsuThreshold, max(55, p5 + 14)), min(228, p85 - 20))
            }

            var dark = [Bool](repeating: false, count: totalPixels)
            var darkCount = 0
            for i in 0..<totalPixels {
                if Int(lumaGrid[i]) <= threshold {
                    dark[i] = true
                    darkCount += 1
                }
            }
            guard darkCount > 0 else { return [] }

            // 2. 双通道扫描：纵向/斜向细笔画链合为连续平滑 PKStroke，横向长段与实心块切为等距多点横向 PKStroke（确保局部橡皮擦可精准切擦）
            let cellW = displayedRect.width / CGFloat(gridW)
            let cellH = displayedRect.height / CGFloat(gridH)
            let cx = displayedRect.midX
            let cy = displayedRect.midY
            let cosA = cos(item.rotation)
            let sinA = sin(item.rotation)
            let now = Date()

            func mapToContent(gx: CGFloat, gy: CGFloat) -> CGPoint {
                let lx = (gx / CGFloat(gridW) - 0.5) * displayedRect.width
                let ly = (gy / CGFloat(gridH) - 0.5) * displayedRect.height
                return CGPoint(
                    x: cx + lx * cosA - ly * sinA,
                    y: cy + lx * sinA + ly * cosA
                )
            }

            func sampleColor(x0: Int, x1: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
                var sr: CGFloat = 0, sg: CGFloat = 0, sb: CGFloat = 0
                let count = max(1, x1 - x0 + 1)
                let rowOff = y * gridW
                for x in x0...x1 {
                    let off = (rowOff + x) * 4
                    sr += CGFloat(pixels[off]) / 255.0
                    sg += CGFloat(pixels[off + 1]) / 255.0
                    sb += CGFloat(pixels[off + 2]) / 255.0
                }
                return (sr / CGFloat(count), sg / CGFloat(count), sb / CGFloat(count))
            }

            func inkColor(r: CGFloat, g: CGFloat, b: CGFloat) -> UIColor {
                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                if maxC - minC < 0.08 {
                    // 灰黑文字统一使用高清晰纸墨深蓝灰
                    return UIColor(red: 0.095, green: 0.133, blue: 0.212, alpha: 1.0)
                }
                let darken: CGFloat = maxC > 0.78 ? 0.82 : 0.94
                return UIColor(
                    red: min(max(r * darken, 0.04), 0.92),
                    green: min(max(g * darken, 0.04), 0.92),
                    blue: min(max(b * darken, 0.04), 0.92),
                    alpha: 1.0
                )
            }

            struct ChainPoint {
                let gx: CGFloat
                let gy: CGFloat
                let widthPt: CGFloat
            }

            struct ActiveChain {
                var points: [ChainPoint]
                var lastXMid: CGFloat
                var lastRunW: Int
                var lastRow: Int
                var sumR: CGFloat
                var sumG: CGFloat
                var sumB: CGFloat
                var colorSamples: Int
            }

            var strokes: [PKStroke] = []
            strokes.reserveCapacity(512)
            var activeChains: [ActiveChain] = []

            func emitChain(_ chain: ActiveChain) {
                let n = CGFloat(max(1, chain.colorSamples))
                let color = inkColor(r: chain.sumR / n, g: chain.sumG / n, b: chain.sumB / n)
                let ink = PKInk(.pen, color: color)
                var controlPoints: [PKStrokePoint] = []
                if chain.points.count == 1 {
                    let p = chain.points[0]
                    let p0 = mapToContent(gx: p.gx - 0.35, gy: p.gy)
                    let p1 = mapToContent(gx: p.gx + 0.35, gy: p.gy)
                    let w = max(1.15, p.widthPt)
                    controlPoints.append(PKStrokePoint(location: p0, timeOffset: 0, size: CGSize(width: w, height: w), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2, secondaryScale: 1))
                    controlPoints.append(PKStrokePoint(location: p1, timeOffset: 0.004, size: CGSize(width: w, height: w), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2, secondaryScale: 1))
                } else {
                    controlPoints.reserveCapacity(chain.points.count)
                    for (idx, p) in chain.points.enumerated() {
                        let loc = mapToContent(gx: p.gx, gy: p.gy)
                        let w = max(1.15, p.widthPt)
                        controlPoints.append(
                            PKStrokePoint(
                                location: loc,
                                timeOffset: Double(idx) * 0.004,
                                size: CGSize(width: w, height: w),
                                opacity: 1,
                                force: 1,
                                azimuth: 0,
                                altitude: .pi / 2,
                                secondaryScale: 1
                            )
                        )
                    }
                }
                let path = PKStrokePath(controlPoints: controlPoints, creationDate: now)
                strokes.append(PKStroke(ink: ink, path: path))
            }

            func emitHorizontalRun(x0: Int, x1: Int, y: Int, rgb: (r: CGFloat, g: CGFloat, b: CGFloat)) {
                let color = inkColor(r: rgb.r, g: rgb.g, b: rgb.b)
                let ink = PKInk(.pen, color: color)
                let startX = CGFloat(x0) + 0.2
                let endX = CGFloat(x1) + 0.8
                let gy = CGFloat(y) + 0.5
                let spanPt = (endX - startX) * cellW
                let segments = max(1, Int((spanPt / 4.0).rounded(.up)))
                let w = max(1.15, cellH * 1.18)
                var controlPoints: [PKStrokePoint] = []
                controlPoints.reserveCapacity(segments + 1)
                for step in 0...segments {
                    let t = CGFloat(step) / CGFloat(segments)
                    let loc = mapToContent(gx: startX + (endX - startX) * t, gy: gy)
                    controlPoints.append(
                        PKStrokePoint(
                            location: loc,
                            timeOffset: Double(step) * 0.004,
                            size: CGSize(width: w, height: w),
                            opacity: 1,
                            force: 1,
                            azimuth: 0,
                            altitude: .pi / 2,
                            secondaryScale: 1
                        )
                    )
                }
                let path = PKStrokePath(controlPoints: controlPoints, creationDate: now)
                strokes.append(PKStroke(ink: ink, path: path))
            }

            for y in 0..<gridH {
                let rowOff = y * gridW
                var runs: [(x0: Int, x1: Int)] = []
                var x = 0
                while x < gridW {
                    if dark[rowOff + x] {
                        let start = x
                        while x + 1 < gridW && dark[rowOff + x + 1] { x += 1 }
                        runs.append((start, x))
                    }
                    x += 1
                }

                var usedChainIndices = Set<Int>()
                var newlyStarted: [ActiveChain] = []

                for run in runs {
                    let runW = run.x1 - run.x0 + 1
                    let midX = (CGFloat(run.x0) + CGFloat(run.x1) + 1.0) * 0.5
                    let rgb = sampleColor(x0: run.x0, x1: run.x1, y: y)

                    if runW <= 6 {
                        var bestIdx: Int?
                        var bestDist: CGFloat = .greatestFiniteMagnitude
                        for (cIdx, chain) in activeChains.enumerated() where chain.lastRow == y - 1 && !usedChainIndices.contains(cIdx) {
                            let maxGap = max(2.4, CGFloat(chain.lastRunW + runW) * 0.55)
                            let dist = abs(chain.lastXMid - midX)
                            let widthDiff = abs(chain.lastRunW - runW)
                            if dist <= maxGap && widthDiff <= max(3, min(chain.lastRunW, runW)) && dist < bestDist {
                                bestDist = dist
                                bestIdx = cIdx
                            }
                        }
                        if let bestIdx {
                            usedChainIndices.insert(bestIdx)
                            let widthPt = min(max(1.15, CGFloat(runW) * cellW * 1.05), max(6.5, cellW * 6.2))
                            activeChains[bestIdx].points.append(ChainPoint(gx: midX, gy: CGFloat(y) + 0.5, widthPt: widthPt))
                            activeChains[bestIdx].lastXMid = midX
                            activeChains[bestIdx].lastRunW = runW
                            activeChains[bestIdx].lastRow = y
                            activeChains[bestIdx].sumR += rgb.r
                            activeChains[bestIdx].sumG += rgb.g
                            activeChains[bestIdx].sumB += rgb.b
                            activeChains[bestIdx].colorSamples += 1
                            continue
                        }
                        if runW <= 3 {
                            let widthPt = min(max(1.15, CGFloat(runW) * cellW * 1.05), max(6.5, cellW * 6.2))
                            newlyStarted.append(
                                ActiveChain(
                                    points: [ChainPoint(gx: midX, gy: CGFloat(y) + 0.5, widthPt: widthPt)],
                                    lastXMid: midX,
                                    lastRunW: runW,
                                    lastRow: y,
                                    sumR: rgb.r,
                                    sumG: rgb.g,
                                    sumB: rgb.b,
                                    colorSamples: 1
                                )
                            )
                            continue
                        }
                    }
                    emitHorizontalRun(x0: run.x0, x1: run.x1, y: y, rgb: rgb)
                }

                // 结束本行未延续的链
                var remaining: [ActiveChain] = []
                remaining.reserveCapacity(activeChains.count + newlyStarted.count)
                for chain in activeChains {
                    if chain.lastRow == y {
                        remaining.append(chain)
                    } else {
                        emitChain(chain)
                    }
                }
                remaining.append(contentsOf: newlyStarted)
                activeChains = remaining
            }

            for chain in activeChains {
                emitChain(chain)
            }
            return strokes
        }

        let primary = extractStrokes(longEdge: targetLongEdge)
        if primary.count > 2400 && targetLongEdge > 180 {
            let reduced = extractStrokes(longEdge: max(160, targetLongEdge * 0.65))
            return reduced.isEmpty ? primary : reduced
        }
        return primary
    }

    func sync(
        items: [HTMLCanvasImageItem],
        scrollLayout: CoursewareScrollLayout,
        transform: InkAnchorTransform,
        imageProvider: @escaping (HTMLCanvasImageItem) -> UIImage?
    ) {
        self.items = items
        self.scrollLayout = scrollLayout
        self.anchorTransform = transform
        self.imageProvider = imageProvider

        let sorted = items.sorted {
            if $0.zIndex != $1.zIndex { return $0.zIndex < $1.zIndex }
            return $0.updatedAt < $1.updatedAt
        }
        let validIDs = Set(sorted.map(\.id))
        for (id, view) in cardViews where !validIDs.contains(id) {
            view.removeFromSuperview()
            cardViews.removeValue(forKey: id)
        }

        for item in sorted {
            let card: HTMLRenderedImageCardView
            if let existing = cardViews[item.id] {
                card = existing
            } else {
                card = HTMLRenderedImageCardView()
                addSubview(card)
                cardViews[item.id] = card
            }
            bringSubviewToFront(card)
            card.configure(item: item, image: imageProvider(item))
            layoutCard(card, for: item)
        }
        applyContainerClipMask()
    }

    func updateTransform(_ transform: InkAnchorTransform, scrollLayout: CoursewareScrollLayout) {
        self.anchorTransform = transform
        self.scrollLayout = scrollLayout
        for item in items {
            guard let card = cardViews[item.id] else { continue }
            layoutCard(card, for: item)
        }
        applyContainerClipMask()
    }

    func previewItem(_ item: HTMLCanvasImageItem, scrollLayout: CoursewareScrollLayout) {
        self.scrollLayout = scrollLayout
        guard let card = cardViews[item.id] else { return }
        card.configure(item: item, image: imageProvider?(item))
        layoutCard(card, for: item)
    }

    private func layoutCard(_ card: HTMLRenderedImageCardView, for item: HTMLCanvasImageItem) {
        let displayedContent = scrollLayout.displayed(item.rect, id: item.id)
        let screenRect = displayedContent.applying(anchorTransform.contentToScreen)
        UIView.performWithoutAnimation {
            card.transform = .identity
            card.bounds = CGRect(origin: .zero, size: screenRect.size)
            card.center = CGPoint(x: screenRect.midX, y: screenRect.midY)
            card.transform = CGAffineTransform(rotationAngle: item.rotation)
        }
        // 旋转后对卡片应用所属滚动分栏裁切（拖拽跨窗口时 scrollLayout.clip 返回 nil 自动解除裁切）
        if let clip = scrollLayout.clip(for: item.id) {
            let clipInScreen = clip.applying(anchorTransform.contentToScreen)
            let localClip = card.convert(clipInScreen, from: self)
            let mask = (card.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.path = clipInScreen.isNull || clipInScreen.isEmpty ? CGMutablePath() : CGPath(rect: localClip, transform: nil)
            if card.layer.mask !== mask { card.layer.mask = mask }
        } else {
            card.layer.mask = nil
        }
    }

    private func applyContainerClipMask() {
        if anchorTransform.isGlobalBlackboard || anchorTransform.visibleContainerClipRect.isEmpty {
            layer.mask = nil
            return
        }
        let maskLayer = CAShapeLayer()
        maskLayer.path = UIBezierPath(rect: anchorTransform.visibleContainerClipRect).cgPath
        layer.mask = maskLayer
    }

    /// 供快照合成/导出把当前可见贴图绘制进指定 `CGContext`。
    func drawForComposite(in ctx: CGContext, cropOrigin: CGPoint, targetSize: CGSize) {
        let sorted = items.sorted {
            if $0.zIndex != $1.zIndex { return $0.zIndex < $1.zIndex }
            return $0.updatedAt < $1.updatedAt
        }
        let targetBounds = CGRect(origin: .zero, size: targetSize)
        for item in sorted {
            guard let rawImage = imageProvider?(item),
                  let rendered = HTMLRenderedImageCardView.processedImage(from: rawImage, item: item) else { continue }
            let displayed = scrollLayout.displayed(item.rect, id: item.id)
            let screenRect = displayed.applying(anchorTransform.contentToScreen)
            let shifted = screenRect.offsetBy(dx: -cropOrigin.x, dy: -cropOrigin.y)
            let inflated = shifted.insetBy(dx: -max(shifted.width, shifted.height) * 0.5, dy: -max(shifted.width, shifted.height) * 0.5)
            guard inflated.intersects(targetBounds) else { continue }

            ctx.saveGState()
            if let clip = scrollLayout.clip(for: item.id) {
                guard !clip.isEmpty else { ctx.restoreGState(); continue }
                let clipShifted = clip.applying(anchorTransform.contentToScreen).offsetBy(dx: -cropOrigin.x, dy: -cropOrigin.y)
                ctx.clip(to: clipShifted)
            }
            ctx.translateBy(x: shifted.midX, y: shifted.midY)
            ctx.rotate(by: item.rotation)
            let localRect = CGRect(x: -shifted.width * 0.5, y: -shifted.height * 0.5, width: shifted.width, height: shifted.height)
            if item.isRoundedCorners {
                UIBezierPath(roundedRect: localRect, cornerRadius: 14).addClip()
            }
            if item.isInkStamp {
                ctx.setBlendMode(.multiply)
            }
            rendered.draw(in: localRect)
            ctx.restoreGState()

            if item.captionEnabled {
                let captionText = item.captionText.isEmpty ? "图片说明" : item.captionText
                ctx.saveGState()
                ctx.translateBy(x: shifted.midX, y: shifted.midY)
                ctx.rotate(by: item.rotation)
                let capRect = CGRect(x: -shifted.width * 0.5 + 4, y: shifted.height * 0.5 + 4, width: max(40, shifted.width - 8), height: 24)
                let pill = UIBezierPath(roundedRect: capRect, cornerRadius: 6)
                UIColor.systemBackground.withAlphaComponent(0.88).setFill()
                pill.fill()
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                style.lineBreakMode = .byTruncatingTail
                (captionText as NSString).draw(
                    in: capRect.insetBy(dx: 6, dy: 4),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                        .foregroundColor: UIColor.secondaryLabel,
                        .paragraphStyle: style
                    ]
                )
                ctx.restoreGState()
            }
        }
    }
}

private final class HTMLRenderedImageCardView: UIView {
    private let imageView = UIImageView()
    private let captionLabel = UILabel()
    private let lockBadge = UIImageView()
    private var lastCacheKey: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false

        imageView.contentMode = .scaleToFill
        imageView.clipsToBounds = true
        addSubview(imageView)

        captionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        captionLabel.textColor = .secondaryLabel
        captionLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.88)
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 2
        captionLabel.layer.cornerRadius = 6
        captionLabel.layer.masksToBounds = true
        captionLabel.isHidden = true
        addSubview(captionLabel)

        lockBadge.image = UIImage(systemName: "lock.fill")
        lockBadge.tintColor = .white
        lockBadge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        lockBadge.contentMode = .center
        lockBadge.layer.cornerRadius = 11
        lockBadge.clipsToBounds = true
        lockBadge.isHidden = true
        addSubview(lockBadge)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        lockBadge.frame = CGRect(x: bounds.width - 28, y: 6, width: 22, height: 22)
        if !captionLabel.isHidden {
            let capH: CGFloat = 26
            captionLabel.frame = CGRect(x: 4, y: bounds.height + 4, width: max(40, bounds.width - 8), height: capH)
        }
    }

    func configure(item: HTMLCanvasImageItem, image: UIImage?) {
        imageView.layer.cornerRadius = item.isRoundedCorners ? 14 : 0
        imageView.layer.borderWidth = item.textWrapEnabled ? 1.5 : 0
        imageView.layer.borderColor = item.textWrapEnabled ? InkColor.notabilityBlue.uiColor.withAlphaComponent(0.62).cgColor : nil
        imageView.alpha = item.isInkStamp ? 0.88 : 1.0
        lockBadge.isHidden = !item.isLocked
        captionLabel.isHidden = !item.captionEnabled
        captionLabel.text = item.captionText.isEmpty ? "图片说明" : item.captionText

        let key = "\(item.id.uuidString)-\(item.cropRect)-\(item.flipHorizontal)-\(item.flipVertical)-\(item.isInkStamp)"
        if key != lastCacheKey || imageView.image == nil {
            lastCacheKey = key
            imageView.image = image.flatMap { Self.processedImage(from: $0, item: item) }
        }
        setNeedsLayout()
    }

    static func processedImage(from source: UIImage, item: HTMLCanvasImageItem) -> UIImage? {
        guard let baseCG = normalizedCGImage(from: source) else { return source }
        let w = CGFloat(baseCG.width)
        let h = CGFloat(baseCG.height)
        let cropX = min(max(item.cropRect.minX, 0), 0.95) * w
        let cropY = min(max(item.cropRect.minY, 0), 0.95) * h
        let cropW = max(8, min(w - cropX, item.cropRect.width * w))
        let cropH = max(8, min(h - cropY, item.cropRect.height * h))
        let croppedCG = baseCG.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH).integral) ?? baseCG

        let targetCG: CGImage
        if item.isInkStamp {
            targetCG = makeInkStampCGImage(from: croppedCG) ?? croppedCG
        } else {
            targetCG = croppedCG
        }

        if !item.flipHorizontal && !item.flipVertical {
            return UIImage(cgImage: targetCG, scale: source.scale, orientation: .up)
        }
        let size = CGSize(width: CGFloat(targetCG.width), height: CGFloat(targetCG.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: item.flipHorizontal ? size.width : 0, y: item.flipVertical ? size.height : 0)
            cg.scaleBy(x: item.flipHorizontal ? -1 : 1, y: item.flipVertical ? -1 : 1)
            UIImage(cgImage: targetCG).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    /// 转换为墨印：将近白色背景透明化，深色线稿转为清晰纸墨主色。
    private static func makeInkStampCGImage(from cgImage: CGImage) -> CGImage? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[offset])
            let g = Int(pixels[offset + 1])
            let b = Int(pixels[offset + 2])
            let a = Int(pixels[offset + 3])
            guard a > 8 else { continue }
            let luma = (299 * r + 587 * g + 114 * b) / 1000
            if luma >= 232 {
                pixels[offset] = 0
                pixels[offset + 1] = 0
                pixels[offset + 2] = 0
                pixels[offset + 3] = 0
            } else {
                let inkStrength = min(255, max(0, (235 - luma) * 255 / 190))
                let outA = (inkStrength * a) / 255
                // 纸墨深蓝灰墨印色调
                pixels[offset] = UInt8((24 * outA) / 255)
                pixels[offset + 1] = UInt8((34 * outA) / 255)
                pixels[offset + 2] = UInt8((54 * outA) / 255)
                pixels[offset + 3] = UInt8(outA)
            }
        }
        return ctx.makeImage()
    }
}

/// 选中贴图交互控制框：四角缩放蓝白圆点、底部旋转旋钮（含磁吸角标）、移动与非破坏性四边裁剪模式。
private final class HTMLCanvasImageSelectionOverlayView: UIView, UIGestureRecognizerDelegate {
    var onMoveDelta: ((CGSize, HTMLCanvasImageTransformPhase) -> Void)?
    var onResizeRect: ((CGRect, HTMLCanvasImageTransformPhase) -> Void)?
    var onRotateAngle: ((CGFloat, HTMLCanvasImageTransformPhase) -> Void)?
    var onCropRectChanged: ((CGRect) -> Void)?
    var onAngleAlignedHaptic: ((CGPoint) -> Void)?

    private(set) var isInteracting = false
    private(set) var isLocked = false
    private(set) var isCropping = false
    private(set) var currentRotation: CGFloat = 0
    private(set) var currentCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    private(set) var pendingSubCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    private let borderLayer = CAShapeLayer()
    private let cropMaskLayer = CAShapeLayer()
    private let cropBorderLayer = CAShapeLayer()
    private var cornerGrips: [LassoCornerGripView] = []
    private let rotationHandle = LassoRotationHandleView()
    private let angleBadge = UILabel()
    private let movePan = UIPanGestureRecognizer()
    private let rotatePan = UIPanGestureRecognizer()
    private var cornerPans: [UIPanGestureRecognizer] = []

    private var initialCenter: CGPoint = .zero
    private var initialSize: CGSize = .zero
    private var initialRotation: CGFloat = 0
    private var initialTouchAngle: CGFloat = 0
    private var initialCrop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var lastSnappedBucket: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false

        borderLayer.fillColor = nil
        borderLayer.strokeColor = InkColor.notabilityBlue.uiColor.cgColor
        borderLayer.lineWidth = 1.8
        layer.addSublayer(borderLayer)

        cropMaskLayer.fillColor = UIColor.black.withAlphaComponent(0.36).cgColor
        cropMaskLayer.fillRule = .evenOdd
        cropMaskLayer.isHidden = true
        layer.addSublayer(cropMaskLayer)

        cropBorderLayer.fillColor = nil
        cropBorderLayer.strokeColor = UIColor.white.cgColor
        cropBorderLayer.lineWidth = 2.0
        cropBorderLayer.isHidden = true
        layer.addSublayer(cropBorderLayer)

        movePan.addTarget(self, action: #selector(handleMove(_:)))
        movePan.minimumNumberOfTouches = 1
        movePan.maximumNumberOfTouches = 1
        movePan.delegate = self
        addGestureRecognizer(movePan)

        for idx in 0..<4 {
            let grip = LassoCornerGripView()
            grip.tag = idx
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCorner(_:)))
            pan.minimumNumberOfTouches = 1
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            movePan.require(toFail: pan)
            grip.addGestureRecognizer(pan)
            addSubview(grip)
            cornerGrips.append(grip)
            cornerPans.append(pan)
        }

        rotatePan.addTarget(self, action: #selector(handleRotate(_:)))
        rotatePan.minimumNumberOfTouches = 1
        rotatePan.maximumNumberOfTouches = 1
        rotatePan.delegate = self
        movePan.require(toFail: rotatePan)
        rotationHandle.addGestureRecognizer(rotatePan)
        addSubview(rotationHandle)

        angleBadge.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        angleBadge.textColor = .white
        angleBadge.backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.92)
        angleBadge.textAlignment = .center
        angleBadge.layer.cornerRadius = 11
        angleBadge.layer.masksToBounds = true
        angleBadge.isHidden = true
        addSubview(angleBadge)
    }

    required init?(coder: NSCoder) { fatalError() }

    func resetPendingCrop() {
        pendingSubCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        setNeedsLayout()
    }

    func configure(screenRect: CGRect, rotation: CGFloat, isLocked: Bool, isCropping: Bool, cropRect: CGRect) {
        let enteringCrop = !self.isCropping && isCropping
        let exitingCrop = self.isCropping && !isCropping
        self.isLocked = isLocked
        self.isCropping = isCropping
        self.currentRotation = rotation
        self.currentCropRect = cropRect
        if enteringCrop || exitingCrop {
            self.pendingSubCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        UIView.performWithoutAnimation {
            transform = .identity
            bounds = CGRect(origin: .zero, size: screenRect.size)
            center = CGPoint(x: screenRect.midX, y: screenRect.midY)
            transform = CGAffineTransform(rotationAngle: rotation)
        }
        rotationHandle.isHidden = isLocked || isCropping
        for grip in cornerGrips { grip.isHidden = isLocked }
        cropMaskLayer.isHidden = !isCropping
        cropBorderLayer.isHidden = !isCropping
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderLayer.path = UIBezierPath(rect: bounds).cgPath
        CATransaction.commit()

        let size = LassoCornerGripView.hitSize
        let inward = LassoCornerGripView.inwardReach
        let outward = LassoCornerGripView.outwardReach
        let activeRect: CGRect = isCropping
            ? CGRect(
                x: pendingSubCropRect.minX * bounds.width,
                y: pendingSubCropRect.minY * bounds.height,
                width: pendingSubCropRect.width * bounds.width,
                height: pendingSubCropRect.height * bounds.height
            )
            : bounds

        if isCropping {
            let maskPath = UIBezierPath(rect: bounds)
            maskPath.append(UIBezierPath(rect: activeRect))
            cropMaskLayer.path = maskPath.cgPath
            cropBorderLayer.path = UIBezierPath(rect: activeRect).cgPath
        }

        let specs: [(origin: CGPoint, dot: CGPoint)] = [
            (CGPoint(x: activeRect.minX - outward, y: activeRect.minY - outward), CGPoint(x: outward, y: outward)),
            (CGPoint(x: activeRect.maxX - inward, y: activeRect.minY - outward), CGPoint(x: inward, y: outward)),
            (CGPoint(x: activeRect.maxX - inward, y: activeRect.maxY - inward), CGPoint(x: inward, y: inward)),
            (CGPoint(x: activeRect.minX - outward, y: activeRect.maxY - inward), CGPoint(x: outward, y: inward))
        ]
        for (grip, spec) in zip(cornerGrips, specs) {
            grip.frame = CGRect(origin: spec.origin, size: CGSize(width: size, height: size))
            grip.visualDotCenter = spec.dot
        }

        let knobHit = LassoRotationHandleView.hitSize
        let knobY = bounds.height + 34
        rotationHandle.frame = CGRect(
            x: bounds.midX - knobHit * 0.5,
            y: knobY - knobHit * 0.5,
            width: knobHit,
            height: knobHit
        )
        angleBadge.frame = CGRect(x: bounds.midX + 24, y: knobY - 11, width: 46, height: 22)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isHidden else { return false }
        let expanded = CGRect(
            x: -34,
            y: -34,
            width: bounds.width + 68,
            height: bounds.height + (rotationHandle.isHidden ? 68 : 108)
        )
        return expanded.contains(point)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isLocked { return false }
        if gestureRecognizer === movePan {
            if isCropping { return false }
            if !rotationHandle.isHidden && rotationHandle.bounds.contains(touch.location(in: rotationHandle)) {
                return false
            }
            for grip in cornerGrips where !grip.isHidden && grip.bounds.contains(touch.location(in: grip)) {
                return false
            }
        }
        return true
    }

    @objc private func handleMove(_ recognizer: UIPanGestureRecognizer) {
        guard !isLocked, let parent = superview else { return }
        let delta = recognizer.translation(in: parent)
        switch recognizer.state {
        case .began:
            isInteracting = true
            initialCenter = center
            onMoveDelta?(.zero, .began)
        case .changed:
            center = CGPoint(x: initialCenter.x + delta.x, y: initialCenter.y + delta.y)
            onMoveDelta?(CGSize(width: delta.x, height: delta.y), .changed)
        case .ended:
            isInteracting = false
            onMoveDelta?(CGSize(width: delta.x, height: delta.y), .ended)
        case .cancelled, .failed:
            isInteracting = false
            center = initialCenter
            onMoveDelta?(.zero, .cancelled)
        default:
            break
        }
    }

    @objc private func handleCorner(_ recognizer: UIPanGestureRecognizer) {
        guard !isLocked, let grip = recognizer.view, let parent = superview else { return }
        if isCropping {
            handleCropCorner(recognizer, cornerIndex: grip.tag)
            return
        }
        let localDelta = recognizer.translation(in: self)
        switch recognizer.state {
        case .began:
            isInteracting = true
            initialCenter = center
            initialSize = bounds.size
            onResizeRect?(CGRect(x: center.x - initialSize.width * 0.5, y: center.y - initialSize.height * 0.5, width: initialSize.width, height: initialSize.height), .began)
        case .changed, .ended:
            let safeW = max(initialSize.width, 1)
            let safeH = max(initialSize.height, 1)
            let sx: CGFloat = (grip.tag == 0 || grip.tag == 3) ? -1 : 1
            let sy: CGFloat = (grip.tag == 0 || grip.tag == 1) ? -1 : 1
            let proposedW = max(24, initialSize.width + localDelta.x * sx)
            let proposedH = max(24, initialSize.height + localDelta.y * sy)
            let rawScale = max(proposedW / safeW, proposedH / safeH)
            let minScale = max(48 / safeW, 48 / safeH)
            let maxScale = min(max(parent.bounds.width * 1.4, 1400) / safeW, max(parent.bounds.height * 1.6, 1800) / safeH)
            let clampedScale = min(max(rawScale, minScale), max(minScale, maxScale))
            let newW = safeW * clampedScale
            let newH = safeH * clampedScale
            let dW = (newW - initialSize.width) * 0.5 * sx
            let dH = (newH - initialSize.height) * 0.5 * sy
            let cosA = cos(currentRotation), sinA = sin(currentRotation)
            let nextCenter = CGPoint(
                x: initialCenter.x + dW * cosA - dH * sinA,
                y: initialCenter.y + dW * sinA + dH * cosA
            )
            UIView.performWithoutAnimation {
                transform = .identity
                bounds = CGRect(origin: .zero, size: CGSize(width: newW, height: newH))
                center = nextCenter
                transform = CGAffineTransform(rotationAngle: currentRotation)
            }
            let nextRect = CGRect(x: nextCenter.x - newW * 0.5, y: nextCenter.y - newH * 0.5, width: newW, height: newH)
            if recognizer.state == .ended {
                isInteracting = false
                onResizeRect?(nextRect, .ended)
            } else {
                onResizeRect?(nextRect, .changed)
            }
        case .cancelled, .failed:
            isInteracting = false
            UIView.performWithoutAnimation {
                transform = .identity
                bounds = CGRect(origin: .zero, size: initialSize)
                center = initialCenter
                transform = CGAffineTransform(rotationAngle: currentRotation)
            }
            onResizeRect?(CGRect(x: initialCenter.x - initialSize.width * 0.5, y: initialCenter.y - initialSize.height * 0.5, width: initialSize.width, height: initialSize.height), .cancelled)
        default:
            break
        }
    }

    private func handleCropCorner(_ recognizer: UIPanGestureRecognizer, cornerIndex: Int) {
        let pt = recognizer.location(in: self)
        let nx = min(max(pt.x / max(bounds.width, 1), 0), 1)
        let ny = min(max(pt.y / max(bounds.height, 1), 0), 1)
        let minSpan: CGFloat = 0.12
        switch recognizer.state {
        case .began:
            isInteracting = true
            initialCrop = pendingSubCropRect
        case .changed, .ended:
            var minX = pendingSubCropRect.minX
            var minY = pendingSubCropRect.minY
            var maxX = pendingSubCropRect.maxX
            var maxY = pendingSubCropRect.maxY
            switch cornerIndex {
            case 0: minX = min(nx, maxX - minSpan); minY = min(ny, maxY - minSpan)
            case 1: maxX = max(nx, minX + minSpan); minY = min(ny, maxY - minSpan)
            case 2: maxX = max(nx, minX + minSpan); maxY = max(ny, minY + minSpan)
            case 3: minX = min(nx, maxX - minSpan); maxY = max(ny, minY + minSpan)
            default: break
            }
            pendingSubCropRect = CGRect(x: minX, y: minY, width: max(minSpan, maxX - minX), height: max(minSpan, maxY - minY))
            setNeedsLayout()
            if recognizer.state == .ended {
                isInteracting = false
            }
        case .cancelled, .failed:
            isInteracting = false
            pendingSubCropRect = initialCrop
            setNeedsLayout()
        default:
            break
        }
    }

    @objc private func handleRotate(_ recognizer: UIPanGestureRecognizer) {
        guard !isLocked, let parent = superview else { return }
        let pt = recognizer.location(in: parent)
        let angle = atan2(pt.y - center.y, pt.x - center.x)
        switch recognizer.state {
        case .began:
            isInteracting = true
            initialRotation = currentRotation
            initialTouchAngle = angle
            lastSnappedBucket = nil
            onRotateAngle?(initialRotation, .began)
        case .changed, .ended:
            var nextAngle = initialRotation + (angle - initialTouchAngle)
            let step = CGFloat.pi / 4.0
            let bucket = Int((nextAngle / step).rounded())
            let snapped = CGFloat(bucket) * step
            if abs(nextAngle - snapped) <= 2.5 * .pi / 180.0 {
                nextAngle = snapped
                if lastSnappedBucket != bucket {
                    lastSnappedBucket = bucket
                    onAngleAlignedHaptic?(center)
                }
            } else {
                lastSnappedBucket = nil
            }
            currentRotation = nextAngle
            transform = CGAffineTransform(rotationAngle: nextAngle)
            let deg = Int((nextAngle * 180.0 / .pi).rounded()) % 360
            angleBadge.text = "\(deg)°"
            angleBadge.isHidden = recognizer.state == .ended
            if recognizer.state == .ended {
                isInteracting = false
                onRotateAngle?(nextAngle, .ended)
            } else {
                onRotateAngle?(nextAngle, .changed)
            }
        case .cancelled, .failed:
            isInteracting = false
            currentRotation = initialRotation
            transform = CGAffineTransform(rotationAngle: initialRotation)
            angleBadge.isHidden = true
            onRotateAngle?(initialRotation, .cancelled)
        default:
            break
        }
    }
}

// MARK: - 文本框标注视图（锚定内容坐标，支持拖动、缩放与直接编辑）

private final class TextAnnotationItemView: UIView, UITextViewDelegate {
    var annotation: TextAnnotation
    var onChanged: ((TextAnnotation) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private let headerBar = UIView()
    private let deleteButton = UIButton(type: .system)
    private let textView = UITextView()
    private let resizeGrip = UIView()

    init(annotation: TextAnnotation) {
        self.annotation = annotation
        super.init(frame: .zero)
        backgroundColor = annotation.backgroundColor?.uiColor ?? UIColor.systemBackground.withAlphaComponent(0.92)
        layer.cornerRadius = 10
        layer.borderWidth = 1.2
        layer.borderColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.45).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        headerBar.backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.08)
        headerBar.layer.cornerRadius = 10
        headerBar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        headerBar.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 10))
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            let glassView = UIVisualEffectView(effect: glass)
            glassView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            glassView.frame = headerBar.bounds
            glassView.layer.cornerRadius = 10
            glassView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            glassView.clipsToBounds = true
            glassView.isUserInteractionEnabled = false
            headerBar.insertSubview(glassView, at: 0)
        }
        addSubview(headerBar)

        deleteButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        deleteButton.tintColor = .secondaryLabel
        deleteButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
        headerBar.addSubview(deleteButton)

        textView.backgroundColor = .clear
        textView.text = annotation.text
        textView.textColor = annotation.textColor.uiColor
        textView.font = annotation.isBold
            ? .boldSystemFont(ofSize: CGFloat(annotation.fontSize))
            : .systemFont(ofSize: CGFloat(annotation.fontSize))
        textView.delegate = self
        textView.textContainerInset = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        addSubview(textView)

        resizeGrip.backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.85)
        resizeGrip.layer.cornerRadius = 6
        resizeGrip.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        addSubview(resizeGrip)

        let dragPan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        headerBar.addGestureRecognizer(dragPan)

        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizeGrip.addGestureRecognizer(resizePan)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let headerH: CGFloat = 24
        headerBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
        deleteButton.frame = CGRect(x: bounds.width - 26, y: 1, width: 22, height: 22)
        textView.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: max(bounds.height - headerH, 28))
        resizeGrip.frame = CGRect(x: bounds.width - 14, y: bounds.height - 14, width: 12, height: 12)
    }

    func focusEditor() {
        textView.becomeFirstResponder()
    }

    func updateAnnotation(_ updated: TextAnnotation) {
        annotation = updated
        if textView.text != updated.text && !textView.isFirstResponder {
            textView.text = updated.text
        }
        textView.textColor = updated.textColor.uiColor
        textView.font = updated.isBold
            ? .boldSystemFont(ofSize: CGFloat(updated.fontSize))
            : .systemFont(ofSize: CGFloat(updated.fontSize))
    }

    func textViewDidChange(_ textView: UITextView) {
        annotation.text = textView.text
        onChanged?(annotation)
    }

    @objc private func handleDelete() {
        onDelete?(annotation.id)
    }

    @objc private func handleDrag(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let delta = recognizer.translation(in: parent)
        recognizer.setTranslation(.zero, in: parent)
        frame = frame.offsetBy(dx: delta.x, dy: delta.y)
        if recognizer.state == .ended || recognizer.state == .cancelled {
            onMovedScreenFrame?(annotation.id, frame)
        }
    }

    @objc private func handleResize(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let delta = recognizer.translation(in: parent)
        recognizer.setTranslation(.zero, in: parent)
        frame.size.width = max(120, frame.size.width + delta.x)
        frame.size.height = max(68, frame.size.height + delta.y)
        if recognizer.state == .ended || recognizer.state == .cancelled {
            onMovedScreenFrame?(annotation.id, frame)
        }
    }

    var onMovedScreenFrame: ((UUID, CGRect) -> Void)?
}

// MARK: - 套索选区控制框视图（44×44 四角缩放手柄、顶部旋转手柄与双指同时缩放旋转）

private enum LassoTransformPhase {
    case changed
    case ended
    case cancelled
}

/// 独立四角缩放手柄：视觉为精致 16×16pt 白底蓝圈，触控热区为外偏 44×44pt（内缩仅 12pt、外扩 32pt），
/// 既确保 Apple Pencil 与手指 100% 命中缩放角柄，又为小字（如单个数字「0」）的选框中心保留充裕的拖拽移动区。
private final class LassoCornerGripView: UIView {
    static let hitSize: CGFloat = 44
    static let inwardReach: CGFloat = 12
    static let outwardReach: CGFloat = 32
    static let visualSize: CGFloat = 16

    var visualDotCenter: CGPoint = CGPoint(x: 22, y: 22) {
        didSet { setNeedsLayout() }
    }

    private let dotView = UIView()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.hitSize, height: Self.hitSize))
        backgroundColor = .clear
        isOpaque = false

        dotView.backgroundColor = .white
        dotView.layer.cornerRadius = Self.visualSize * 0.5
        dotView.layer.borderWidth = 2.2
        dotView.layer.borderColor = InkColor.notabilityBlue.uiColor.cgColor
        dotView.layer.shadowColor = UIColor.black.cgColor
        dotView.layer.shadowOpacity = 0.16
        dotView.layer.shadowRadius = 3
        dotView.layer.shadowOffset = CGSize(width: 0, height: 1)
        dotView.isUserInteractionEnabled = false
        addSubview(dotView)

        hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let v = Self.visualSize
        dotView.frame = CGRect(x: visualDotCenter.x - v * 0.5, y: visualDotCenter.y - v * 0.5, width: v, height: v)
    }
}

/// 顶部旋转手柄：24×24pt 白底蓝圈旋转旋钮，包裹在 44×44pt 触控热区内并配圆形 lift 悬停高亮。
private final class LassoRotationHandleView: UIView {
    static let hitSize: CGFloat = 44
    static let visualSize: CGFloat = 24
    static let stemLength: CGFloat = 24

    private let knobView = UIView()
    private let iconView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.hitSize, height: Self.hitSize))
        backgroundColor = .clear
        isOpaque = false

        knobView.backgroundColor = .white
        knobView.layer.cornerRadius = Self.visualSize * 0.5
        knobView.layer.borderWidth = 2.0
        knobView.layer.borderColor = InkColor.notabilityBlue.uiColor.cgColor
        knobView.layer.shadowColor = UIColor.black.cgColor
        knobView.layer.shadowOpacity = 0.18
        knobView.layer.shadowRadius = 3.5
        knobView.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        knobView.isUserInteractionEnabled = false
        addSubview(knobView)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        iconView.image = UIImage(systemName: "arrow.trianglehead.2.clockwise", withConfiguration: symbolConfig)
            ?? UIImage(systemName: "arrow.clockwise", withConfiguration: symbolConfig)
        iconView.tintColor = InkColor.notabilityBlue.uiColor
        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        knobView.addSubview(iconView)

        hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let v = Self.visualSize
        knobView.frame = CGRect(x: (bounds.width - v) * 0.5, y: (bounds.height - v) * 0.5, width: v, height: v)
        iconView.frame = knobView.bounds.insetBy(dx: 5, dy: 5)
    }
}

private final class LassoSelectionBoxView: UIView, UIGestureRecognizerDelegate {
    private enum InteractionMode {
        case none
        case move
        case cornerScale
        case handleRotate
        case twoFingerPinchRotate
    }

    /// 按旋转手柄所在方位（默认 `.bottom` / 底部贴边自动翻转 `.top`）动态外扩热区：
    /// 手柄所在侧外扩 68pt 完整覆盖 24pt 连杆 + 44×44pt 旋转柄，其余三边外扩 34pt 覆盖四角 44×44pt 缩放柄。
    /// 方形框选模式隐藏旋转柄，四周对称外扩 34pt 覆盖四角微调句柄。
    static func expandedHitRect(
        for bounds: CGRect,
        handleSide: LassoRotationHandleSide = .bottom,
        mode: IBLassoSelectionMode = .freeform
    ) -> CGRect {
        if mode == .rectangle {
            return bounds.insetBy(dx: -34, dy: -34)
        }
        switch handleSide {
        case .bottom:
            return CGRect(
                x: bounds.minX - 34,
                y: bounds.minY - 34,
                width: bounds.width + 68,
                height: bounds.height + 102
            )
        case .top:
            return CGRect(
                x: bounds.minX - 34,
                y: bounds.minY - 68,
                width: bounds.width + 68,
                height: bounds.height + 102
            )
        }
    }

    var selectionMode: IBLassoSelectionMode = .freeform {
        didSet {
            if selectionMode != oldValue {
                applySelectionModeAppearance()
                setNeedsLayout()
            }
        }
    }

    var rotationHandleSide: LassoRotationHandleSide = .bottom {
        didSet {
            if rotationHandleSide != oldValue {
                setNeedsLayout()
            }
        }
    }

    var onMoveDelta: ((CGSize, LassoTransformPhase) -> Void)?
    var onScaleFactor: ((CGFloat, CGPoint, LassoTransformPhase) -> Void)?
    var onRotateAngle: ((CGFloat, CGPoint, LassoTransformPhase) -> Void)?
    var onPinchRotate: ((CGFloat, CGFloat, CGPoint, LassoTransformPhase) -> Void)?
    var onRectBoundsChanged: ((CGRect, LassoTransformPhase) -> Void)?
    var onAngleAlignedHaptic: ((CGPoint) -> Void)?

    private(set) var isInteracting: Bool = false

    private let borderUnderLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let rotationStemLayer = CAShapeLayer()
    private var grips: [LassoCornerGripView] = []
    private let rotationHandle = LassoRotationHandleView()
    private let angleBadgeLabel = UILabel()

    private let movePan = UIPanGestureRecognizer()
    private let pinchRecognizer = UIPinchGestureRecognizer()
    private let rotationRecognizer = UIRotationGestureRecognizer()
    private let rotatePan = UIPanGestureRecognizer()
    private var scalePans: [UIPanGestureRecognizer] = []

    private var activeInteractionMode: InteractionMode = .none
    private var initialBoxFrame: CGRect = .zero
    private var activeScaleAnchor: CGPoint = .zero
    private var initialDragDistance: CGFloat = 1
    private var accumulatedMove: CGSize = .zero

    // 单指/Pencil 顶部旋转柄状态
    private var activeRotateCenter: CGPoint = .zero
    private var initialRotateStartAngle: CGFloat = 0
    private var currentHandleRotation: CGFloat = 0
    private var lastSnappedAngleBucket: Int?

    // 双指同时缩放 + 旋转统一状态
    private var isPinchActive: Bool = false
    private var isTwoFingerRotateActive: Bool = false
    private var twoFingerHasAnyEnded: Bool = false
    private var activePinchScale: CGFloat = 1.0
    private var activeTwoFingerRotation: CGFloat = 0.0
    private var twoFingerAnchor: CGPoint = .zero
    private var hasShownTwoFingerAngleBadge: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.06)
        clipsToBounds = false

        borderUnderLayer.fillColor = nil
        borderUnderLayer.strokeColor = UIColor.white.withAlphaComponent(0.82).cgColor
        borderUnderLayer.lineWidth = 3.2
        borderUnderLayer.isHidden = true
        layer.addSublayer(borderUnderLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = InkColor.notabilityBlue.uiColor.cgColor
        borderLayer.lineWidth = 1.8
        borderLayer.lineDashPattern = [6, 4]
        layer.addSublayer(borderLayer)

        rotationStemLayer.fillColor = nil
        rotationStemLayer.strokeColor = InkColor.notabilityBlue.uiColor.cgColor
        rotationStemLayer.lineWidth = 1.6
        rotationStemLayer.lineCap = .round
        layer.addSublayer(rotationStemLayer)

        movePan.addTarget(self, action: #selector(handleMovePan(_:)))
        movePan.minimumNumberOfTouches = 1
        movePan.maximumNumberOfTouches = 1
        movePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        movePan.delegate = self
        addGestureRecognizer(movePan)

        pinchRecognizer.addTarget(self, action: #selector(handlePinch(_:)))
        pinchRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinchRecognizer.delegate = self
        addGestureRecognizer(pinchRecognizer)

        rotationRecognizer.addTarget(self, action: #selector(handleTwoFingerRotation(_:)))
        rotationRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        rotationRecognizer.delegate = self
        addGestureRecognizer(rotationRecognizer)

        for idx in 0..<4 {
            let grip = LassoCornerGripView()
            grip.tag = idx
            let scalePan = UIPanGestureRecognizer(target: self, action: #selector(handleScalePan(_:)))
            scalePan.minimumNumberOfTouches = 1
            scalePan.maximumNumberOfTouches = 1
            scalePan.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            scalePan.delegate = self
            movePan.require(toFail: scalePan)
            grip.addGestureRecognizer(scalePan)
            addSubview(grip)
            grips.append(grip)
            scalePans.append(scalePan)
        }

        // 旋转手柄放在最顶层，确保小选框时优先于角柄外扩区命中
        rotatePan.addTarget(self, action: #selector(handleRotateHandlePan(_:)))
        rotatePan.minimumNumberOfTouches = 1
        rotatePan.maximumNumberOfTouches = 1
        rotatePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        rotatePan.delegate = self
        movePan.require(toFail: rotatePan)
        rotationHandle.addGestureRecognizer(rotatePan)
        addSubview(rotationHandle)

        angleBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        angleBadgeLabel.textColor = .white
        angleBadgeLabel.backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(0.92)
        angleBadgeLabel.textAlignment = .center
        angleBadgeLabel.layer.cornerRadius = 11
        angleBadgeLabel.layer.masksToBounds = true
        angleBadgeLabel.isUserInteractionEnabled = false
        angleBadgeLabel.isHidden = true
        addSubview(angleBadgeLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    func resetTransientInteractionState() {
        isInteracting = false
        activeInteractionMode = .none
        isPinchActive = false
        isTwoFingerRotateActive = false
        twoFingerHasAnyEnded = false
        activePinchScale = 1.0
        activeTwoFingerRotation = 0.0
        currentHandleRotation = 0.0
        lastSnappedAngleBucket = nil
        hasShownTwoFingerAngleBadge = false
        angleBadgeLabel.isHidden = true
        angleBadgeLabel.transform = .identity
        transform = .identity
    }

    private func applySelectionModeAppearance() {
        let isRect = (selectionMode == .rectangle)
        backgroundColor = InkColor.notabilityBlue.uiColor.withAlphaComponent(isRect ? 0.08 : 0.06)
        borderUnderLayer.isHidden = !isRect
        rotationHandle.isHidden = isRect
        rotationStemLayer.isHidden = isRect
        pinchRecognizer.isEnabled = !isRect
        rotationRecognizer.isEnabled = !isRect
        rotatePan.isEnabled = !isRect
        if isRect {
            hideAngleBadge()
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        Self.expandedHitRect(for: bounds, handleSide: rotationHandleSide, mode: selectionMode).contains(point)
    }

    private func rotationKnobCenterY() -> CGFloat {
        switch rotationHandleSide {
        case .bottom:
            return bounds.height + LassoRotationHandleView.stemLength + LassoRotationHandleView.visualSize * 0.5
        case .top:
            return -(LassoRotationHandleView.stemLength + LassoRotationHandleView.visualSize * 0.5)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius: CGFloat = (selectionMode == .rectangle) ? 6 : 8
        let rectPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        borderUnderLayer.path = rectPath
        borderLayer.path = rectPath

        let stemPath = UIBezierPath()
        switch rotationHandleSide {
        case .bottom:
            stemPath.move(to: CGPoint(x: bounds.midX, y: bounds.height))
            stemPath.addLine(to: CGPoint(x: bounds.midX, y: bounds.height + LassoRotationHandleView.stemLength + 1))
        case .top:
            stemPath.move(to: CGPoint(x: bounds.midX, y: 0))
            stemPath.addLine(to: CGPoint(x: bounds.midX, y: -(LassoRotationHandleView.stemLength + 1)))
        }
        rotationStemLayer.path = stemPath.cgPath

        let size = LassoCornerGripView.hitSize
        let inward = LassoCornerGripView.inwardReach
        let outward = LassoCornerGripView.outwardReach
        let specs: [(origin: CGPoint, dotCenter: CGPoint)] = [
            (CGPoint(x: -outward, y: -outward), CGPoint(x: outward, y: outward)),
            (CGPoint(x: bounds.width - inward, y: -outward), CGPoint(x: inward, y: outward)),
            (CGPoint(x: bounds.width - inward, y: bounds.height - inward), CGPoint(x: inward, y: inward)),
            (CGPoint(x: -outward, y: bounds.height - inward), CGPoint(x: outward, y: inward))
        ]
        for (grip, spec) in zip(grips, specs) {
            grip.frame = CGRect(origin: spec.origin, size: CGSize(width: size, height: size))
            grip.visualDotCenter = spec.dotCenter
        }

        let handleHit = LassoRotationHandleView.hitSize
        let knobCenterY = rotationKnobCenterY()
        rotationHandle.frame = CGRect(
            x: bounds.midX - handleHit * 0.5,
            y: knobCenterY - handleHit * 0.5,
            width: handleHit,
            height: handleHit
        )

        if angleBadgeLabel.isHidden {
            angleBadgeLabel.bounds = CGRect(x: 0, y: 0, width: 46, height: 22)
            angleBadgeLabel.center = CGPoint(x: bounds.midX + 44, y: knobCenterY)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 落点命中顶部旋转手柄或任意四角 44×44pt 缩放手柄时，movePan 立即礼让，0ms 响应旋转/缩放
        if gestureRecognizer === movePan {
            if !rotationHandle.isHidden && rotationHandle.bounds.contains(touch.location(in: rotationHandle)) {
                return false
            }
            for grip in grips {
                let ptInGrip = touch.location(in: grip)
                if grip.bounds.contains(ptInGrip) {
                    return false
                }
            }
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let isTwoFingerGesture = (gestureRecognizer === pinchRecognizer || gestureRecognizer === rotationRecognizer)
        switch activeInteractionMode {
        case .none:
            return true
        case .twoFingerPinchRotate:
            return isTwoFingerGesture
        case .move, .cornerScale, .handleRotate:
            return false
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        (gestureRecognizer === pinchRecognizer && otherGestureRecognizer === rotationRecognizer)
            || (gestureRecognizer === rotationRecognizer && otherGestureRecognizer === pinchRecognizer)
    }

    // MARK: 预览变换、角度磁吸与胶囊角度徽标

    private static func normalizedRadians(_ radians: CGFloat) -> CGFloat {
        var r = radians.truncatingRemainder(dividingBy: 2.0 * .pi)
        if r > .pi { r -= 2.0 * .pi }
        if r < -.pi { r += 2.0 * .pi }
        return r
    }

    /// 0° / ±45° / ±90° / ±135° / ±180°（±3° 容差）柔和磁吸 + 触觉反馈去重。
    private func snapRotationAngle(_ rawRadians: CGFloat, hapticPoint: CGPoint) -> CGFloat {
        let norm = Self.normalizedRadians(rawRadians)
        let step = CGFloat.pi / 4.0
        let nearestBucket = Int((norm / step).rounded())
        let snappedRad = CGFloat(nearestBucket) * step
        let tolerance = 3.0 * CGFloat.pi / 180.0

        if abs(norm - snappedRad) <= tolerance {
            let dedupBucket = (nearestBucket == -4) ? 4 : nearestBucket
            if lastSnappedAngleBucket != dedupBucket {
                lastSnappedAngleBucket = dedupBucket
                onAngleAlignedHaptic?(hapticPoint)
            }
            return snappedRad
        } else {
            lastSnappedAngleBucket = nil
            return norm
        }
    }

    private func applyPreviewTransform(scale: CGFloat, rotation: CGFloat, around anchorInParent: CGPoint) {
        let boxCenter = CGPoint(x: initialBoxFrame.midX, y: initialBoxFrame.midY)
        let dx = anchorInParent.x - boxCenter.x
        let dy = anchorInParent.y - boxCenter.y
        let linear = CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(rotationAngle: rotation))
        let transformedOffset = CGPoint(x: dx, y: dy).applying(linear)
        let tx = dx - transformedOffset.x
        let ty = dy - transformedOffset.y
        transform = linear.concatenating(CGAffineTransform(translationX: tx, y: ty))
    }

    private func showAngleBadge(radians: CGFloat, previewScale: CGFloat) {
        let rawDeg = Int((Self.normalizedRadians(radians) * 180.0 / .pi).rounded())
        let displayDeg = (rawDeg == -180) ? 180 : rawDeg
        let text = "\(displayDeg)°"
        angleBadgeLabel.text = text
        angleBadgeLabel.isHidden = false

        let textWidth = (text as NSString).size(withAttributes: [.font: angleBadgeLabel.font as Any]).width
        let badgeWidth = max(44.0, ceil(textWidth) + 16.0)
        let knobCenterY = rotationKnobCenterY()
        let safeScale = max(previewScale, 0.25)

        angleBadgeLabel.transform = .identity
        angleBadgeLabel.bounds = CGRect(x: 0, y: 0, width: badgeWidth, height: 22)
        angleBadgeLabel.center = CGPoint(x: bounds.midX + 20.0 + badgeWidth * 0.5, y: knobCenterY)
        angleBadgeLabel.transform = CGAffineTransform(scaleX: 1.0 / safeScale, y: 1.0 / safeScale)
            .concatenating(CGAffineTransform(rotationAngle: -radians))
    }

    private func hideAngleBadge() {
        angleBadgeLabel.isHidden = true
        angleBadgeLabel.transform = .identity
    }

    // MARK: 1. 选框拖拽移动

    @objc private func handleMovePan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let delta = recognizer.translation(in: parent)
        if selectionMode == .rectangle {
            switch recognizer.state {
            case .began:
                activeInteractionMode = .move
                isInteracting = true
                initialBoxFrame = frame
            case .changed:
                let nextFrame = NotabilityOverlayView.movedSelectionRect(
                    from: initialBoxFrame,
                    by: CGSize(width: delta.x, height: delta.y),
                    in: parent.bounds
                )
                UIView.performWithoutAnimation {
                    frame = nextFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(nextFrame, .changed)
            case .ended:
                let nextFrame = NotabilityOverlayView.movedSelectionRect(
                    from: initialBoxFrame,
                    by: CGSize(width: delta.x, height: delta.y),
                    in: parent.bounds
                )
                activeInteractionMode = .none
                isInteracting = false
                UIView.performWithoutAnimation {
                    frame = nextFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(nextFrame, .ended)
            case .cancelled, .failed:
                activeInteractionMode = .none
                isInteracting = false
                UIView.performWithoutAnimation {
                    frame = initialBoxFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(initialBoxFrame, .cancelled)
            default:
                break
            }
            return
        }

        switch recognizer.state {
        case .began:
            activeInteractionMode = .move
            isInteracting = true
            accumulatedMove = .zero
        case .changed:
            accumulatedMove = CGSize(width: delta.x, height: delta.y)
            transform = CGAffineTransform(translationX: delta.x, y: delta.y)
            onMoveDelta?(accumulatedMove, .changed)
        case .ended:
            activeInteractionMode = .none
            isInteracting = false
            transform = .identity
            onMoveDelta?(CGSize(width: delta.x, height: delta.y), .ended)
        case .cancelled, .failed:
            activeInteractionMode = .none
            isInteracting = false
            transform = .identity
            onMoveDelta?(.zero, .cancelled)
        default:
            break
        }
    }

    // MARK: 2. 四角等比缩放（自由套索） / 四角自由框选微调（方形框选）

    @objc private func handleScalePan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview, let grip = recognizer.view else { return }
        let currentPoint = recognizer.location(in: parent)
        if selectionMode == .rectangle {
            switch recognizer.state {
            case .began:
                activeInteractionMode = .cornerScale
                isInteracting = true
                initialBoxFrame = frame
            case .changed:
                let nextFrame = NotabilityOverlayView.resizedSelectionRect(
                    from: initialBoxFrame,
                    cornerIndex: grip.tag,
                    to: currentPoint,
                    in: parent.bounds
                )
                UIView.performWithoutAnimation {
                    frame = nextFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(nextFrame, .changed)
            case .ended:
                let nextFrame = NotabilityOverlayView.resizedSelectionRect(
                    from: initialBoxFrame,
                    cornerIndex: grip.tag,
                    to: currentPoint,
                    in: parent.bounds
                )
                activeInteractionMode = .none
                isInteracting = false
                UIView.performWithoutAnimation {
                    frame = nextFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(nextFrame, .ended)
            case .cancelled, .failed:
                activeInteractionMode = .none
                isInteracting = false
                UIView.performWithoutAnimation {
                    frame = initialBoxFrame
                    layoutIfNeeded()
                }
                onRectBoundsChanged?(initialBoxFrame, .cancelled)
            default:
                break
            }
            return
        }

        switch recognizer.state {
        case .began:
            activeInteractionMode = .cornerScale
            isInteracting = true
            initialBoxFrame = frame
            let opposite: CGPoint
            switch grip.tag {
            case 0: opposite = CGPoint(x: initialBoxFrame.maxX, y: initialBoxFrame.maxY)
            case 1: opposite = CGPoint(x: initialBoxFrame.minX, y: initialBoxFrame.maxY)
            case 2: opposite = CGPoint(x: initialBoxFrame.minX, y: initialBoxFrame.minY)
            default: opposite = CGPoint(x: initialBoxFrame.maxX, y: initialBoxFrame.minY)
            }
            activeScaleAnchor = opposite
            initialDragDistance = max(hypot(currentPoint.x - opposite.x, currentPoint.y - opposite.y), 16)

        case .changed:
            let dist = max(hypot(currentPoint.x - activeScaleAnchor.x, currentPoint.y - activeScaleAnchor.y), 12)
            let factor = min(max(dist / initialDragDistance, 0.25), 4.0)
            applyPreviewTransform(scale: factor, rotation: 0, around: activeScaleAnchor)
            onScaleFactor?(factor, activeScaleAnchor, .changed)

        case .ended:
            activeInteractionMode = .none
            isInteracting = false
            let dist = max(hypot(currentPoint.x - activeScaleAnchor.x, currentPoint.y - activeScaleAnchor.y), 12)
            let factor = min(max(dist / initialDragDistance, 0.25), 4.0)
            transform = .identity
            onScaleFactor?(factor, activeScaleAnchor, .ended)

        case .cancelled, .failed:
            activeInteractionMode = .none
            isInteracting = false
            transform = .identity
            onScaleFactor?(1.0, activeScaleAnchor, .cancelled)

        default:
            break
        }
    }

    // MARK: 3. 顶部旋转手柄拖拽（单指 / Apple Pencil）

    @objc private func handleRotateHandlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let curPoint = recognizer.location(in: parent)
        switch recognizer.state {
        case .began:
            activeInteractionMode = .handleRotate
            isInteracting = true
            initialBoxFrame = frame
            activeRotateCenter = CGPoint(x: initialBoxFrame.midX, y: initialBoxFrame.midY)
            initialRotateStartAngle = atan2(curPoint.y - activeRotateCenter.y, curPoint.x - activeRotateCenter.x)
            currentHandleRotation = 0
            lastSnappedAngleBucket = 0
            showAngleBadge(radians: 0, previewScale: 1.0)

        case .changed:
            let curAngle = atan2(curPoint.y - activeRotateCenter.y, curPoint.x - activeRotateCenter.x)
            let rawDelta = curAngle - initialRotateStartAngle
            let snapped = snapRotationAngle(rawDelta, hapticPoint: activeRotateCenter)
            currentHandleRotation = snapped
            applyPreviewTransform(scale: 1.0, rotation: snapped, around: activeRotateCenter)
            showAngleBadge(radians: snapped, previewScale: 1.0)
            onRotateAngle?(snapped, activeRotateCenter, .changed)

        case .ended:
            activeInteractionMode = .none
            isInteracting = false
            let finalRadians = currentHandleRotation
            currentHandleRotation = 0
            lastSnappedAngleBucket = nil
            hideAngleBadge()
            transform = .identity
            onRotateAngle?(finalRadians, activeRotateCenter, .ended)

        case .cancelled, .failed:
            activeInteractionMode = .none
            isInteracting = false
            currentHandleRotation = 0
            lastSnappedAngleBucket = nil
            hideAngleBadge()
            transform = .identity
            onRotateAngle?(0, activeRotateCenter, .cancelled)

        default:
            break
        }
    }

    // MARK: 4. 双指同时缩放 + 旋转（统一会话协调）

    private func beginTwoFingerSessionIfNeeded(from recognizer: UIGestureRecognizer, in parent: UIView) {
        guard !isPinchActive && !isTwoFingerRotateActive else { return }
        activeInteractionMode = .twoFingerPinchRotate
        isInteracting = true
        initialBoxFrame = frame
        activePinchScale = 1.0
        activeTwoFingerRotation = 0.0
        twoFingerHasAnyEnded = false
        hasShownTwoFingerAngleBadge = false
        lastSnappedAngleBucket = 0

        let touchCenter = recognizer.location(in: parent)
        let hitArea = Self.expandedHitRect(for: initialBoxFrame, handleSide: rotationHandleSide)
        twoFingerAnchor = hitArea.contains(touchCenter)
            ? touchCenter
            : CGPoint(x: initialBoxFrame.midX, y: initialBoxFrame.midY)
    }

    private func emitTwoFingerChanged() {
        applyPreviewTransform(scale: activePinchScale, rotation: activeTwoFingerRotation, around: twoFingerAnchor)
        if hasShownTwoFingerAngleBadge || abs(activeTwoFingerRotation) > 0.001 {
            hasShownTwoFingerAngleBadge = true
            showAngleBadge(radians: activeTwoFingerRotation, previewScale: activePinchScale)
        }
        onPinchRotate?(activePinchScale, activeTwoFingerRotation, twoFingerAnchor, .changed)
    }

    private func finishTwoFingerSessionIfComplete() {
        guard !isPinchActive && !isTwoFingerRotateActive else { return }
        let finalPhase: LassoTransformPhase = twoFingerHasAnyEnded ? .ended : .cancelled
        let finalScale = activePinchScale
        let finalRotation = activeTwoFingerRotation
        let finalAnchor = twoFingerAnchor

        activeInteractionMode = .none
        isInteracting = false
        twoFingerHasAnyEnded = false
        hasShownTwoFingerAngleBadge = false
        activePinchScale = 1.0
        activeTwoFingerRotation = 0.0
        lastSnappedAngleBucket = nil
        hideAngleBadge()
        transform = .identity

        if finalPhase == .ended {
            onPinchRotate?(finalScale, finalRotation, finalAnchor, .ended)
        } else {
            onPinchRotate?(1.0, 0, finalAnchor, .cancelled)
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let parent = superview else { return }
        switch recognizer.state {
        case .began:
            beginTwoFingerSessionIfNeeded(from: recognizer, in: parent)
            isPinchActive = true

        case .changed:
            guard isPinchActive else { return }
            activePinchScale = min(max(recognizer.scale, 0.25), 4.0)
            emitTwoFingerChanged()

        case .ended:
            guard isPinchActive else { return }
            activePinchScale = min(max(recognizer.scale, 0.25), 4.0)
            isPinchActive = false
            twoFingerHasAnyEnded = true
            finishTwoFingerSessionIfComplete()

        case .cancelled, .failed:
            guard isPinchActive else { return }
            isPinchActive = false
            finishTwoFingerSessionIfComplete()

        default:
            break
        }
    }

    @objc private func handleTwoFingerRotation(_ recognizer: UIRotationGestureRecognizer) {
        guard let parent = superview else { return }
        switch recognizer.state {
        case .began:
            beginTwoFingerSessionIfNeeded(from: recognizer, in: parent)
            isTwoFingerRotateActive = true

        case .changed:
            guard isTwoFingerRotateActive else { return }
            activeTwoFingerRotation = snapRotationAngle(recognizer.rotation, hapticPoint: twoFingerAnchor)
            emitTwoFingerChanged()

        case .ended:
            guard isTwoFingerRotateActive else { return }
            activeTwoFingerRotation = snapRotationAngle(recognizer.rotation, hapticPoint: twoFingerAnchor)
            isTwoFingerRotateActive = false
            twoFingerHasAnyEnded = true
            finishTwoFingerSessionIfComplete()

        case .cancelled, .failed:
            guard isTwoFingerRotateActive else { return }
            isTwoFingerRotateActive = false
            finishTwoFingerSessionIfComplete()

        default:
            break
        }
    }
}

// MARK: - 已贴入画布的 AI 结果卡（PinnedAICardOverlay）与承载层（位于 PKCanvasView 之下以支持在卡片上方用 Pencil 圈画批注）

/// 承载所有固定 AI 卡片的透明穿透层（置于 Layer 0 `WKWebView` 与 Layer 1 `PKCanvasView` 之间）：
/// - 手指命中卡片顶栏/缩放柄/卡片本体时可自由拖拽、双指缩放、置顶、删除；
/// - 其余空白区域返回 `nil` 直透 `WKWebView`；
/// - Apple Pencil 笔迹落在 Layer 1 `PKCanvasView` 之上，因此教师可在 AI 公式/函数图卡片上方直接圈画批注！
final class PinnedAICardLayerView: UIView {
    var onCardFrameChanged: ((UUID, CGRect) -> Void)?
    var onCardToggleCollapse: ((UUID) -> Void)?
    var onCardBringToFront: ((UUID) -> Void)?
    var onCardDelete: ((UUID) -> Void)?
    var onCardParamValuesChanged: ((UUID, [String: Double]) -> Void)?
    var onCardGeometryStateChanged: ((UUID, GeometryState) -> Void)?

    var scrollLayout = CoursewareScrollLayout()
    private var cardViews: [UUID: PinnedAICardOverlayView] = [:]
    private var orderedIDs: [UUID] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        for subview in subviews.reversed() where !subview.isHidden && subview.alpha > 0.01 {
            let local = convert(point, to: subview)
            if let mask = subview.layer.mask as? CAShapeLayer, mask.path?.contains(local) == false { continue }
            if let hit = subview.hitTest(local, with: event) {
                return hit
            }
        }
        return nil
    }

    func syncCards(_ cards: [PinnedAICard], transform: InkAnchorTransform) {
        let incomingIDs = Set(cards.map(\.id))
        for (id, view) in cardViews where !incomingIDs.contains(id) {
            view.tearDown()
            view.removeFromSuperview()
            cardViews.removeValue(forKey: id)
        }
        orderedIDs.removeAll { !incomingIDs.contains($0) }

        for card in cards {
            let screenRect = scrollLayout.displayed(card.rect, id: card.id).applying(transform.contentToScreen)
            let isStandalone = card.displayMode == .standaloneAsset
            let isFormula = isStandalone && card.assetKind == "formulaBlock"
            let minWidth: CGFloat = isFormula ? 120 : (isStandalone ? 180 : 220)
            let minExpandedHeight: CGFloat = isFormula ? 52 : (isStandalone ? 120 : 140)
            let collapsedHeight: CGFloat = isFormula ? 32 : (isStandalone ? 34 : 40)
            let displayHeight = card.isCollapsed ? collapsedHeight : max(screenRect.height, minExpandedHeight)
            let frame = CGRect(x: screenRect.minX, y: screenRect.minY, width: max(screenRect.width, minWidth), height: displayHeight)

            if let existing = cardViews[card.id] {
                existing.update(card: card, frame: frame)
            } else {
                let view = PinnedAICardOverlayView(card: card)
                view.frame = frame
                view.onFrameCommitted = { [weak self] id, screenFrame in
                    self?.onCardFrameChanged?(id, screenFrame)
                }
                view.onToggleCollapse = { [weak self] id in
                    self?.onCardToggleCollapse?(id)
                }
                view.onBringToFront = { [weak self] id in
                    self?.bringCardToFront(id: id)
                    self?.onCardBringToFront?(id)
                }
                view.onDelete = { [weak self] id in
                    self?.onCardDelete?(id)
                }
                view.onParamValuesChanged = { [weak self] id, values in
                    self?.onCardParamValuesChanged?(id, values)
                }
                view.onGeometryStateChanged = { [weak self] id, state in
                    self?.onCardGeometryStateChanged?(id, state)
                }
                addSubview(view)
                cardViews[card.id] = view
                orderedIDs.append(card.id)
            }
            if let view = cardViews[card.id] { scrollLayout.mask(view, id: card.id, transform: transform.contentToScreen) }
        }
    }

    func bringCardToFront(id: UUID) {
        guard let view = cardViews[id] else { return }
        bringSubviewToFront(view)
        orderedIDs.removeAll { $0 == id }
        orderedIDs.append(id)
    }

    /// 判断屏幕点是否落在任意固定 AI 卡片的顶部交互栏（拖拽/置顶/折叠/删除）或右下角缩放柄上；
    /// 卡片内容区仍返回 `false`，以便 Apple Pencil 可在公式/函数图卡片正上方直接圈画批注。
    func isPointOnCardInteractiveChrome(_ point: CGPoint) -> Bool {
        for subview in subviews.reversed() where !subview.isHidden && subview.alpha > 0.01 {
            guard let cardView = subview as? PinnedAICardOverlayView else { continue }
            let local = convert(point, to: cardView)
            if let mask = cardView.layer.mask as? CAShapeLayer, mask.path?.contains(local) == false { continue }
            if cardView.isPointOnInteractiveChrome(local) {
                return true
            }
        }
        return false
    }

    func applyClipMask(_ clipRect: CGRect, isGlobalBlackboard: Bool) {
        if isGlobalBlackboard || clipRect.isEmpty {
            layer.mask = nil
            return
        }
        let maskLayer = CAShapeLayer()
        maskLayer.path = UIBezierPath(rect: clipRect).cgPath
        layer.mask = maskLayer
    }
}

/// 弱引用脚本消息代理，避免 `PinnedAICardOverlayView` 与 `WKUserContentController` 形成循环引用。
private final class WeakAICardScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// 单张贴入画布的高清离线 AI 结果卡：
/// - 完整解析卡 / `.standaloneAsset` 独立参数化函数图 / SVG / 表格 / 透明融合印刷公式卡；
/// - 拖拽与双指缩放全程采用三段式零白屏 GPU-Frozen + Snapshot Curtain + `window.__inkBridgePlotCommitResize` 矢量提交；
/// - 默认锁定态允许 Apple Pencil 直接在图表/公式正上方圈画批注，同时可通过顶部微缩胶囊展开叠层调参抽屉或临时解锁交互。
final class PinnedAICardOverlayView: UIView, UIGestureRecognizerDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private static let jsBridgeHandlerName = "inkBridgeAICard"

    private(set) var card: PinnedAICard

    var onFrameCommitted: ((UUID, CGRect) -> Void)?
    var onToggleCollapse: ((UUID) -> Void)?
    var onBringToFront: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onParamValuesChanged: ((UUID, [String: Double]) -> Void)?
    var onGeometryStateChanged: ((UUID, GeometryState) -> Void)?

    private let headerBar = UIView()
    private let titleLabel = UILabel()
    private let pinFrontButton = UIButton(type: .system)
    private let collapseButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    // `.standaloneAsset` 顶部全宽透明拖拽热区（置于 webView 之上、操作胶囊之下，按住顶部任意区域均可拖移卡片）
    private let standaloneTopDragStrip = UIView()
    // `.standaloneAsset` 超轻量顶部悬浮操作胶囊（拖拽条 + 可选调参抽屉开关 + 可选锁定开关 + 折叠 + 删除）
    private let standaloneActionPill = UIView()
    private let standaloneDragIndicator = UIView()
    private let standaloneTitleLabel = UILabel()
    private let standaloneParamsButton = UIButton(type: .system)
    private let standaloneLockButton = UIButton(type: .system)
    private let standaloneCollapseButton = UIButton(type: .system)
    private let standaloneDeleteButton = UIButton(type: .system)

    private let webView: WKWebView
    private let geometryFallbackImageView = UIImageView()
    private let resizeGrip = UIView()
    private var pinchGesture: UIPinchGestureRecognizer?

    private var loadedHTMLString: String = ""
    private var hasRegisteredScriptHandler: Bool = false
    private var geometryInstanceID: String = ""
    private var geometryLastInboundSeq: Int = 0
    private var geometryConfirmedState: GeometryState?
    private var geometryCurrentEvaluation: GeometryEvaluationResult?
    private var geometryDraggableHandles: [GeometryDraggableHandle] = []
    private var geometryRecoveryAttempts: Int = 0
    private var pinchBaseFrame: CGRect = .zero
    private var lastWebViewSize: CGSize = .zero
    private var isInteractionLocked: Bool = true
    private var isParamDrawerOpen: Bool = false
    private var paramDrawerLocalRect: CGRect = .zero
    private var isFormulaChromeAwake: Bool = false

    // 零白屏三段式 GPU-Frozen + Snapshot Curtain 缩放状态
    private var isInteractiveResizing: Bool = false
    private var resizeBaseWebFrame: CGRect = .zero
    private var resizeCurtainView: UIView?
    nonisolated(unsafe) private var resizeCurtainFallbackWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var webResizeWorkItem: DispatchWorkItem?
    nonisolated(unsafe) private var formulaFadeWorkItem: DispatchWorkItem?

    private var isStandaloneAsset: Bool {
        card.displayMode == .standaloneAsset
    }

    private var isFormulaBlock: Bool {
        isStandaloneAsset && card.assetKind == "formulaBlock"
    }

    private var isDynamicGeometryCard: Bool {
        card.isDynamicGeometryCard
    }

    private var resolvedGeometrySpec: GeometrySpec? {
        card.geometrySpec ?? card.plotSpec?.geometrySpec
    }

    private var isInteractivePlotCard: Bool {
        (isStandaloneAsset && (card.assetKind == "functionPlot" || card.assetKind == "svgDiagram"))
            || isDynamicGeometryCard
    }

    private var hasInteractiveParameters: Bool {
        !(card.plotSpec?.parameters.isEmpty ?? true)
    }

    init(card: PinnedAICard) {
        self.card = card
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let ucc = WKUserContentController()
        config.userContentController = ucc
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)

        let proxy = WeakAICardScriptMessageProxy(target: self)
        ucc.add(proxy, name: Self.jsBridgeHandlerName)
        ucc.add(proxy, name: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
        hasRegisteredScriptHandler = true
        syncGeometryEvaluationState(from: card)

        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 14
        layer.borderWidth = 1.0
        layer.borderColor = UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.45).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)

        headerBar.backgroundColor = UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.12)
        headerBar.layer.cornerRadius = 14
        headerBar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        headerBar.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 14))
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            let glassView = UIVisualEffectView(effect: glass)
            glassView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            glassView.frame = headerBar.bounds
            glassView.layer.cornerRadius = 14
            glassView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            glassView.clipsToBounds = true
            glassView.isUserInteractionEnabled = false
            headerBar.insertSubview(glassView, at: 0)
        }
        addSubview(headerBar)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.text = card.title.isEmpty ? "AI 解析卡片" : card.title
        headerBar.addSubview(titleLabel)

        pinFrontButton.setImage(UIImage(systemName: "square.2.layers.3d.top.filled"), for: .normal)
        pinFrontButton.tintColor = .secondaryLabel
        pinFrontButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        pinFrontButton.addTarget(self, action: #selector(handleBringToFront), for: .touchUpInside)
        headerBar.addSubview(pinFrontButton)

        collapseButton.setImage(UIImage(systemName: card.isCollapsed ? "chevron.down" : "chevron.up"), for: .normal)
        collapseButton.tintColor = .secondaryLabel
        collapseButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        collapseButton.addTarget(self, action: #selector(handleToggleCollapse), for: .touchUpInside)
        headerBar.addSubview(collapseButton)

        deleteButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        deleteButton.tintColor = .secondaryLabel
        deleteButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        deleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
        headerBar.addSubview(deleteButton)

        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.layer.cornerRadius = 12
        webView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        webView.layer.masksToBounds = true
        addSubview(webView)

        geometryFallbackImageView.contentMode = .scaleAspectFit
        geometryFallbackImageView.isUserInteractionEnabled = false
        geometryFallbackImageView.isHidden = true
        geometryFallbackImageView.layer.cornerRadius = 12
        geometryFallbackImageView.clipsToBounds = true
        addSubview(geometryFallbackImageView)

        // 顶部全宽透明拖拽热区（置于 webView 之上、操作胶囊之下，保证顶部左侧标题/中间空白区与右侧胶囊均可自由拖移）
        standaloneTopDragStrip.backgroundColor = .clear
        standaloneTopDragStrip.isOpaque = false
        standaloneTopDragStrip.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 8))
        addSubview(standaloneTopDragStrip)

        // 超轻量顶部透明悬浮操作胶囊（置顶于 topDragStrip 与 webView 之上，仅在 standaloneAsset 模式展示）
        standaloneActionPill.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.76)
        standaloneActionPill.layer.cornerRadius = 12
        standaloneActionPill.layer.borderWidth = 0.75
        standaloneActionPill.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
        standaloneActionPill.hoverStyle = UIHoverStyle(effect: .highlight, shape: .capsule)
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            let glassView = UIVisualEffectView(effect: glass)
            glassView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            glassView.frame = standaloneActionPill.bounds
            glassView.layer.cornerRadius = 12
            glassView.clipsToBounds = true
            glassView.isUserInteractionEnabled = false
            standaloneActionPill.insertSubview(glassView, at: 0)
        }
        addSubview(standaloneActionPill)

        standaloneDragIndicator.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.55)
        standaloneDragIndicator.layer.cornerRadius = 1.75
        standaloneDragIndicator.isUserInteractionEnabled = false
        standaloneActionPill.addSubview(standaloneDragIndicator)

        standaloneTitleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        standaloneTitleLabel.textColor = .label
        standaloneTitleLabel.lineBreakMode = .byTruncatingTail
        standaloneTitleLabel.isUserInteractionEnabled = false
        standaloneActionPill.addSubview(standaloneTitleLabel)

        let smallSym = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        standaloneParamsButton.setImage(UIImage(systemName: "slider.horizontal.3", withConfiguration: smallSym), for: .normal)
        standaloneParamsButton.tintColor = .secondaryLabel
        standaloneParamsButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        standaloneParamsButton.addTarget(self, action: #selector(handleToggleParamsDrawer), for: .touchUpInside)
        standaloneActionPill.addSubview(standaloneParamsButton)

        standaloneLockButton.setImage(UIImage(systemName: "lock.fill", withConfiguration: smallSym), for: .normal)
        standaloneLockButton.tintColor = .secondaryLabel
        standaloneLockButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        standaloneLockButton.addTarget(self, action: #selector(handleToggleInteractionLock), for: .touchUpInside)
        standaloneActionPill.addSubview(standaloneLockButton)

        standaloneCollapseButton.setImage(UIImage(systemName: card.isCollapsed ? "chevron.down" : "chevron.up", withConfiguration: smallSym), for: .normal)
        standaloneCollapseButton.tintColor = .secondaryLabel
        standaloneCollapseButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        standaloneCollapseButton.addTarget(self, action: #selector(handleToggleCollapse), for: .touchUpInside)
        standaloneActionPill.addSubview(standaloneCollapseButton)

        standaloneDeleteButton.setImage(UIImage(systemName: "xmark", withConfiguration: smallSym), for: .normal)
        standaloneDeleteButton.tintColor = .secondaryLabel
        standaloneDeleteButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        standaloneDeleteButton.addTarget(self, action: #selector(handleDelete), for: .touchUpInside)
        standaloneActionPill.addSubview(standaloneDeleteButton)

        resizeGrip.backgroundColor = UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.85)
        resizeGrip.layer.cornerRadius = 7
        resizeGrip.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        addSubview(resizeGrip)

        let headerPan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        headerPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        headerBar.addGestureRecognizer(headerPan)

        let topStripPan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        topStripPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        standaloneTopDragStrip.addGestureRecognizer(topStripPan)

        let pillPan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        pillPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        standaloneActionPill.addGestureRecognizer(pillPan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = self
        addGestureRecognizer(pinch)
        self.pinchGesture = pinch

        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        resizeGrip.addGestureRecognizer(resizePan)

        // 透明融合公式卡轻触唤醒极简胶囊
        let wakeTap = UITapGestureRecognizer(target: self, action: #selector(handleFormulaWakeTap))
        wakeTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        wakeTap.cancelsTouchesInView = false
        wakeTap.delegate = self
        addGestureRecognizer(wakeTap)

        applyDisplayModeChrome()
        loadOfflineHTMLIfNeeded(card.renderedHTML)
    }

    deinit {
        webResizeWorkItem?.cancel()
        resizeCurtainFallbackWorkItem?.cancel()
        formulaFadeWorkItem?.cancel()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 视图从画布移除前主动注销脚本消息通道、释放 JSXGraph 画板并清理计时器与幕布，杜绝内存泄漏。
    func tearDown() {
        webResizeWorkItem?.cancel()
        webResizeWorkItem = nil
        resizeCurtainFallbackWorkItem?.cancel()
        resizeCurtainFallbackWorkItem = nil
        formulaFadeWorkItem?.cancel()
        formulaFadeWorkItem = nil
        dismissResizeCurtain()
        if isDynamicGeometryCard {
            webView.callAsyncJavaScript(
                "if (typeof window.__inkBridgeGeometryDestroy === 'function') { window.__inkBridgeGeometryDestroy(); }",
                arguments: [:],
                in: nil,
                in: .page
            ) { _ in }
        }
        if hasRegisteredScriptHandler {
            hasRegisteredScriptHandler = false
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.jsBridgeHandlerName)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Apple Pencil 永远优先放行给墨页 PencilKit 手写（仅顶部控柄与右下角缩放柄可被显式操作）
        if isDynamicGeometryCard,
           let touches = event?.allTouches,
           touches.contains(where: { $0.type == .pencil }) {
            let onChromeOnly: Bool
            if isStandaloneAsset {
                onChromeOnly = (!standaloneTopDragStrip.isHidden && standaloneTopDragStrip.frame.contains(point))
                    || (!standaloneActionPill.isHidden && standaloneActionPill.frame.insetBy(dx: -8, dy: -8).contains(point))
                    || (!resizeGrip.isHidden && resizeGrip.frame.insetBy(dx: -14, dy: -14).contains(point))
            } else {
                onChromeOnly = (!headerBar.isHidden && headerBar.frame.contains(point))
                    || (!resizeGrip.isHidden && resizeGrip.frame.insetBy(dx: -14, dy: -14).contains(point))
            }
            if !onChromeOnly {
                return nil
            }
        }
        return super.hitTest(point, with: event)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pinchGesture {
            let local = touch.location(in: self)
            if isParamDrawerOpen && !paramDrawerLocalRect.isEmpty && paramDrawerLocalRect.insetBy(dx: -6, dy: -6).contains(local) {
                return false
            }
            if isInteractivePlotCard && !isInteractionLocked {
                return false
            }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 严禁卡片级拖拽/缩放与 WKWebView 内部参数滑块或解锁图表手势同时触发
        if otherGestureRecognizer.view?.isDescendant(of: webView) == true {
            return false
        }
        return true
    }

    /// 判断卡片局部坐标是否位于交互控柄区（顶部栏 / 独立资产全宽顶部拖拽条与微缩胶囊 / 展开的调参抽屉 / 解锁交互图或可拖几何控制点 / 右下角缩放柄）；
    /// 默认锁定态下图表/公式/几何正文区域始终返回 `false`，以便 Apple Pencil 可直接在图表正上方圈画批注！
    func isPointOnInteractiveChrome(_ localPoint: CGPoint) -> Bool {
        if isStandaloneAsset {
            if !standaloneTopDragStrip.isHidden && standaloneTopDragStrip.frame.contains(localPoint) {
                return true
            }
            if !standaloneActionPill.isHidden && standaloneActionPill.frame.insetBy(dx: -8, dy: -8).contains(localPoint) {
                return true
            }
            if isParamDrawerOpen && !paramDrawerLocalRect.isEmpty && paramDrawerLocalRect.insetBy(dx: -6, dy: -6).contains(localPoint) {
                return true
            }
            if isDynamicGeometryCard && !isInteractionLocked {
                if !geometryDraggableHandles.isEmpty {
                    let inWeb = CGPoint(x: localPoint.x - webView.frame.minX, y: localPoint.y - webView.frame.minY)
                    if LessonGeometryBridgeCoordinator.isPointOnDraggableHandle(
                        inWeb,
                        handles: geometryDraggableHandles,
                        fallbackViewport: geometryCurrentEvaluation?.viewport,
                        canvasSize: webView.bounds.size
                    ) != nil {
                        return true
                    }
                } else if bounds.contains(localPoint) {
                    return true
                }
            } else if isInteractivePlotCard && !isInteractionLocked && bounds.contains(localPoint) {
                return true
            }
        } else {
            if !headerBar.isHidden && headerBar.frame.contains(localPoint) {
                return true
            }
            if isDynamicGeometryCard && !isInteractionLocked && !geometryDraggableHandles.isEmpty {
                let inWeb = CGPoint(x: localPoint.x - webView.frame.minX, y: localPoint.y - webView.frame.minY)
                if LessonGeometryBridgeCoordinator.isPointOnDraggableHandle(
                    inWeb,
                    handles: geometryDraggableHandles,
                    fallbackViewport: geometryCurrentEvaluation?.viewport,
                    canvasSize: webView.bounds.size
                ) != nil {
                    return true
                }
            }
        }
        if !resizeGrip.isHidden && resizeGrip.frame.insetBy(dx: -14, dy: -14).contains(localPoint) {
            return true
        }
        return false
    }

    private func syncWebViewInteractivity() {
        if isDynamicGeometryCard {
            if !geometryFallbackImageView.isHidden {
                webView.isUserInteractionEnabled = false
                return
            }
            if isStandaloneAsset {
                webView.isUserInteractionEnabled = !isInteractionLocked || isParamDrawerOpen
            } else {
                webView.isUserInteractionEnabled = true
            }
            return
        }
        if !isStandaloneAsset {
            webView.isUserInteractionEnabled = true
            return
        }
        if isFormulaBlock {
            webView.isUserInteractionEnabled = false
            return
        }
        webView.isUserInteractionEnabled = !isInteractionLocked
            || isParamDrawerOpen
            || card.assetKind == "table"
            || card.assetKind == "practiceCard"
    }

    private func wakeFormulaChromeTemporarily() {
        guard isFormulaBlock else { return }
        isFormulaChromeAwake = true
        UIView.animate(withDuration: 0.16) {
            self.standaloneActionPill.alpha = 1.0
            self.resizeGrip.alpha = 0.72
        }
        formulaFadeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isFormulaBlock, !self.card.isCollapsed, !self.isInteractiveResizing else { return }
            self.isFormulaChromeAwake = false
            UIView.animate(withDuration: 0.25) {
                self.standaloneActionPill.alpha = 0.14
                self.resizeGrip.alpha = 0.14
            }
        }
        formulaFadeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(2800), execute: item)
    }

    private func applyDisplayModeChrome() {
        // 严格按卡片自身墨迹决定的明暗主题锁定界面外观，彻底脱离系统深浅模式（白底黑字 / 深底白字零串色）
        let resolvedStyle: UIUserInterfaceStyle = (card.resolvedCardTheme == .dark) ? .dark : .light
        overrideUserInterfaceStyle = resolvedStyle
        webView.overrideUserInterfaceStyle = resolvedStyle

        let smallSym = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        if isStandaloneAsset {
            if isFormulaBlock && !card.isCollapsed {
                // 透明印刷公式块：零边框、零底色、零阴影，直接与课件页面无缝融合
                backgroundColor = .clear
                layer.cornerRadius = 8
                layer.borderWidth = 0
                layer.borderColor = nil
                layer.shadowOpacity = 0
                standaloneActionPill.alpha = isFormulaChromeAwake ? 1.0 : 0.14
                resizeGrip.alpha = isFormulaChromeAwake ? 0.72 : 0.14
            } else {
                backgroundColor = .systemBackground
                layer.cornerRadius = 12
                layer.borderWidth = 1.0
                layer.borderColor = UIColor.separator.withAlphaComponent(0.55).cgColor
                layer.shadowOpacity = 0.08
                layer.shadowRadius = 10
                layer.shadowOffset = CGSize(width: 0, height: 4)
                standaloneActionPill.alpha = 1.0
                resizeGrip.alpha = 1.0
            }

            headerBar.isHidden = true
            standaloneTopDragStrip.isHidden = card.isCollapsed
            standaloneActionPill.isHidden = false
            standaloneTitleLabel.text = card.title.isEmpty ? (isFormulaBlock ? "印刷公式" : "AI 图示") : card.title
            standaloneTitleLabel.isHidden = !card.isCollapsed
            standaloneDragIndicator.isHidden = card.isCollapsed

            let showParamsBtn = !card.isCollapsed && hasInteractiveParameters
            let showLockBtn = !card.isCollapsed && isInteractivePlotCard
            standaloneParamsButton.isHidden = !showParamsBtn
            standaloneLockButton.isHidden = !showLockBtn
            standaloneParamsButton.tintColor = isParamDrawerOpen ? InkColor.notabilityBlue.uiColor : .secondaryLabel
            standaloneLockButton.setImage(
                UIImage(systemName: isInteractionLocked ? "lock.fill" : "lock.open.fill", withConfiguration: smallSym),
                for: .normal
            )
            standaloneLockButton.tintColor = isInteractionLocked ? .secondaryLabel : InkColor.notabilityBlue.uiColor

            standaloneCollapseButton.setImage(
                UIImage(systemName: card.isCollapsed ? "chevron.down" : "chevron.up", withConfiguration: smallSym),
                for: .normal
            )

            webView.layer.cornerRadius = isFormulaBlock ? 8 : 12
            webView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            webView.scrollView.isScrollEnabled = (card.assetKind == "table" || card.assetKind == "practiceCard")
            resizeGrip.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.55)
        } else {
            backgroundColor = .secondarySystemBackground
            layer.cornerRadius = 14
            layer.borderWidth = 1.0
            layer.borderColor = UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.45).cgColor
            layer.shadowOpacity = 0.12
            layer.shadowRadius = 14
            layer.shadowOffset = CGSize(width: 0, height: 6)

            headerBar.isHidden = false
            standaloneTopDragStrip.isHidden = true
            standaloneActionPill.isHidden = true
            titleLabel.text = card.title.isEmpty ? "AI 解析卡片" : card.title
            collapseButton.setImage(UIImage(systemName: card.isCollapsed ? "chevron.down" : "chevron.up"), for: .normal)

            webView.layer.cornerRadius = 12
            webView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            webView.scrollView.isScrollEnabled = true
            resizeGrip.backgroundColor = UIColor(red: 0.07, green: 0.72, blue: 0.84, alpha: 0.85)
            resizeGrip.alpha = 1.0
        }
        webView.isHidden = card.isCollapsed
        resizeGrip.isHidden = card.isCollapsed
        syncWebViewInteractivity()
    }

    func update(card: PinnedAICard, frame: CGRect) {
        self.card = card
        syncGeometryEvaluationState(from: card)
        if !isInteractiveResizing {
            self.frame = frame
        }
        applyDisplayModeChrome()
        loadOfflineHTMLIfNeeded(card.renderedHTML)
        setNeedsLayout()
    }

    private func targetWebViewFrame(for cardBounds: CGRect) -> CGRect {
        if isStandaloneAsset {
            return cardBounds
        }
        let headerH: CGFloat = 38
        return CGRect(x: 0, y: headerH, width: cardBounds.width, height: max(cardBounds.height - headerH, 0))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let webTarget = targetWebViewFrame(for: bounds)

        if isStandaloneAsset {
            if card.isCollapsed {
                standaloneTopDragStrip.isHidden = true
                let pillW = max(bounds.width - 8, 120)
                standaloneActionPill.frame = CGRect(x: 4, y: 4, width: pillW, height: max(bounds.height - 8, 24))
                let h = standaloneActionPill.bounds.height
                standaloneDeleteButton.frame = CGRect(x: pillW - 26, y: (h - 22) * 0.5, width: 22, height: 22)
                standaloneCollapseButton.frame = CGRect(x: pillW - 50, y: (h - 22) * 0.5, width: 22, height: 22)
                standaloneTitleLabel.frame = CGRect(x: 10, y: 0, width: max(pillW - 64, 40), height: h)
            } else {
                // 全宽顶部拖拽热区：公式块 28pt、函数图/SVG 32pt（严防遮挡下方 y=32+ 图例芯片）、表格/变式卡 38pt（覆盖标题栏且在 thead 之上）
                let topDragHeight: CGFloat = isFormulaBlock ? 28 : (isInteractivePlotCard ? 32 : 38)
                standaloneTopDragStrip.isHidden = false
                standaloneTopDragStrip.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(topDragHeight, bounds.height))

                let showParams = !standaloneParamsButton.isHidden
                let showLock = !standaloneLockButton.isHidden
                let extraButtonsCount = (showParams ? 1 : 0) + (showLock ? 1 : 0)
                let desiredW: CGFloat = 94 + CGFloat(extraButtonsCount) * 24
                let pillW = min(desiredW, max(bounds.width - 12, 82))
                let pillH: CGFloat = 24
                standaloneActionPill.frame = CGRect(x: bounds.width - pillW - 6, y: 6, width: pillW, height: pillH)
                standaloneDragIndicator.frame = CGRect(x: 10, y: (pillH - 3.5) * 0.5, width: 22, height: 3.5)

                var cursorX = pillW - 24
                standaloneDeleteButton.frame = CGRect(x: cursorX, y: 1, width: 22, height: 22)
                cursorX -= 24
                standaloneCollapseButton.frame = CGRect(x: cursorX, y: 1, width: 22, height: 22)
                if showLock {
                    cursorX -= 24
                    standaloneLockButton.frame = CGRect(x: cursorX, y: 1, width: 22, height: 22)
                }
                if showParams {
                    cursorX -= 24
                    standaloneParamsButton.frame = CGRect(x: cursorX, y: 1, width: 22, height: 22)
                }
            }
            resizeGrip.frame = CGRect(x: bounds.width - 15, y: bounds.height - 15, width: 13, height: 13)
        } else {
            let headerH: CGFloat = 38
            headerBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
            deleteButton.frame = CGRect(x: bounds.width - 34, y: 5, width: 28, height: 28)
            collapseButton.frame = CGRect(x: bounds.width - 66, y: 5, width: 28, height: 28)
            pinFrontButton.frame = CGRect(x: bounds.width - 98, y: 5, width: 28, height: 28)
            titleLabel.frame = CGRect(x: 12, y: 0, width: max(bounds.width - 116, 60), height: headerH)
            resizeGrip.frame = CGRect(x: bounds.width - 16, y: bounds.height - 16, width: 14, height: 14)
        }

        // 三段式零白屏缩放：手势进行中严禁修改 webView.frame，仅用 GPU CGAffineTransform 等比映射
        if isInteractiveResizing {
            updateInteractiveResizeTransform()
            return
        }

        if webView.transform != .identity {
            webView.transform = .identity
        }
        webView.frame = webTarget
        geometryFallbackImageView.frame = webTarget
        resizeCurtainView?.frame = webTarget
        if isDynamicGeometryCard && !geometryFallbackImageView.isHidden {
            refreshStaticGeometryFallbackImage(in: webTarget.size)
        }

        if !webView.isHidden && webView.bounds.size != lastWebViewSize && webView.bounds.width > 20 && webView.bounds.height > 20 {
            let hadPriorSize = lastWebViewSize != .zero
            lastWebViewSize = webView.bounds.size
            if hadPriorSize && resizeCurtainView == nil {
                scheduleWebViewResizeNotification()
            }
        }
    }

    // MARK: 零白屏三段式 GPU-Frozen + Snapshot Curtain 缩放管线

    private func beginInteractiveResize() {
        wakeFormulaChromeTemporarily()
        dismissResizeCurtain()
        isInteractiveResizing = true
        let currentFrame = webView.frame.isEmpty ? targetWebViewFrame(for: bounds) : webView.frame
        resizeBaseWebFrame = currentFrame
        webView.evaluateJavaScript(
            "window.__inkBridgePlotSetResizing && window.__inkBridgePlotSetResizing(true);",
            completionHandler: nil
        )
    }

    private func updateInteractiveResizeTransform() {
        let target = targetWebViewFrame(for: bounds)
        guard resizeBaseWebFrame.width > 1, resizeBaseWebFrame.height > 1,
              target.width > 1, target.height > 1 else {
            return
        }
        let sx = target.width / resizeBaseWebFrame.width
        let sy = target.height / resizeBaseWebFrame.height
        let tx = target.midX - resizeBaseWebFrame.midX
        let ty = target.midY - resizeBaseWebFrame.midY

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webView.transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: sx, y: sy)
        CATransaction.commit()
    }

    private func finishInteractiveResize() {
        guard isInteractiveResizing else { return }
        isInteractiveResizing = false

        let target = targetWebViewFrame(for: bounds)
        guard !webView.isHidden, target.width > 10, target.height > 10 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            webView.transform = .identity
            webView.frame = target
            CATransaction.commit()
            return
        }

        // 第 3 段：放置瞬时快照幕布遮住过渡帧，一次性提交最终 webView.frame 与原地矢量重绘
        if let curtain = webView.snapshotView(afterScreenUpdates: false) {
            curtain.frame = target
            curtain.isUserInteractionEnabled = false
            curtain.layer.cornerRadius = webView.layer.cornerRadius
            curtain.layer.maskedCorners = webView.layer.maskedCorners
            curtain.layer.masksToBounds = true
            resizeCurtainView?.removeFromSuperview()
            insertSubview(curtain, aboveSubview: webView)
            resizeCurtainView = curtain
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        webView.transform = .identity
        webView.frame = target
        CATransaction.commit()
        lastWebViewSize = target.size

        let w = Int(max(target.width.rounded(), 120))
        let h = Int(max(target.height.rounded(), 52))
        if isDynamicGeometryCard {
            sendGeometryResize(width: w, height: h)
        } else {
            let commitJS = """
            if (typeof window.__inkBridgePlotCommitResize === 'function') {
                window.__inkBridgePlotCommitResize(\(w), \(h));
            } else {
                window.dispatchEvent(new Event('resize'));
            }
            """
            webView.evaluateJavaScript(commitJS, completionHandler: nil)
        }

        resizeCurtainFallbackWorkItem?.cancel()
        let fallback = DispatchWorkItem { [weak self] in
            self?.dismissResizeCurtain()
        }
        resizeCurtainFallbackWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180), execute: fallback)
    }

    private func dismissResizeCurtain() {
        resizeCurtainFallbackWorkItem?.cancel()
        resizeCurtainFallbackWorkItem = nil
        resizeCurtainView?.removeFromSuperview()
        resizeCurtainView = nil
    }

    private func scheduleWebViewResizeNotification() {
        webResizeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.webView.isHidden, !self.isInteractiveResizing else { return }
            let w = Int(max(self.webView.bounds.width.rounded(), 120))
            let h = Int(max(self.webView.bounds.height.rounded(), 52))
            if self.isDynamicGeometryCard {
                self.sendGeometryResize(width: w, height: h)
            } else {
                let js = """
                if (typeof window.__inkBridgePlotCommitResize === 'function') {
                    window.__inkBridgePlotCommitResize(\(w), \(h));
                } else {
                    window.dispatchEvent(new Event('resize'));
                }
                """
                self.webView.evaluateJavaScript(js, completionHandler: nil)
            }
        }
        webResizeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(45), execute: item)
    }

    private func loadOfflineHTMLIfNeeded(_ html: String) {
        if isDynamicGeometryCard && !LessonGeometryBridgeCoordinator.hasBundledJSXGraphAssets() {
            loadedHTMLString = html
            showStaticGeometryFallback()
            return
        }
        geometryFallbackImageView.isHidden = true
        guard html != loadedHTMLString else { return }
        loadedHTMLString = html
        geometryInstanceID = ""
        geometryLastInboundSeq = 0
        webView.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
    }

    // MARK: WKNavigationDelegate & WKScriptMessageHandler

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard isDynamicGeometryCard else { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob" {
            return .allow
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard isDynamicGeometryCard else { return }
        geometryRecoveryAttempts += 1
        if geometryRecoveryAttempts > 2 {
            showStaticGeometryFallback()
            return
        }
        geometryInstanceID = ""
        geometryLastInboundSeq = 0
        if !loadedHTMLString.isEmpty {
            webView.loadHTMLString(loadedHTMLString, baseURL: Bundle.main.resourceURL)
        } else {
            showStaticGeometryFallback()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        geometryRecoveryAttempts = 0
        // 页面加载完毕后同步锁定态与历史持久化参数值/几何状态
        if isDynamicGeometryCard {
            sendGeometryLockState(isLocked: isInteractionLocked)
            if let confirmed = geometryConfirmedState, let eval = geometryCurrentEvaluation {
                sendGeometryRestore(state: confirmed, evaluation: eval)
            }
        } else {
            let lockFlag = isInteractionLocked ? "true" : "false"
            webView.evaluateJavaScript(
                "window.__inkBridgePlotSetLocked && window.__inkBridgePlotSetLocked(\(lockFlag));",
                completionHandler: nil
            )
        }
        if let savedParams = card.parameterValues, !savedParams.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: savedParams),
           let json = String(data: data, encoding: .utf8) {
            webView.evaluateJavaScript(
                "window.__inkBridgePlotSetParams && window.__inkBridgePlotSetParams(\(json));",
                completionHandler: nil
            )
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.frameInfo.isMainFrame else { return }

        // 1. 动态二维几何桥接消息统一经 LessonGeometryCardBridge 共享校验
        if message.name == LessonGeometryBridgeCoordinator.sharedMessageHandlerName {
            handleGeometryScriptMessage(body: message.body)
            return
        }

        guard message.name == Self.jsBridgeHandlerName,
              let dict = message.body as? [String: Any] else {
            return
        }

        if (dict["source"] as? String) == "InkBridgeGeometry" {
            handleGeometryScriptMessage(body: dict)
            return
        }

        guard let action = dict["action"] as? String else { return }

        switch action {
        case "resizeSettled", "frameReady":
            dismissResizeCurtain()

        case "drawerLayoutChanged":
            let open = (dict["isOpen"] as? Bool) ?? false
            isParamDrawerOpen = open
            if open, let rectDict = dict["rect"] as? [String: Any] {
                let rx = (rectDict["x"] as? NSNumber)?.doubleValue ?? 0
                let ry = (rectDict["y"] as? NSNumber)?.doubleValue ?? 0
                let rw = (rectDict["width"] as? NSNumber)?.doubleValue ?? 0
                let rh = (rectDict["height"] as? NSNumber)?.doubleValue ?? 0
                paramDrawerLocalRect = CGRect(
                    x: webView.frame.minX + CGFloat(rx),
                    y: webView.frame.minY + CGFloat(ry),
                    width: CGFloat(rw),
                    height: CGFloat(rh)
                )
            } else {
                paramDrawerLocalRect = .zero
            }
            standaloneParamsButton.tintColor = isParamDrawerOpen ? InkColor.notabilityBlue.uiColor : .secondaryLabel
            syncWebViewInteractivity()

        case "paramStateChanged":
            if let rawValues = dict["values"] as? [String: Any] {
                var parsed: [String: Double] = [:]
                for (key, value) in rawValues {
                    if let num = value as? NSNumber {
                        let d = num.doubleValue
                        if d.isFinite { parsed[key] = d }
                    }
                }
                if !parsed.isEmpty {
                    card.parameterValues = parsed
                    onParamValuesChanged?(card.id, parsed)
                }
            }

        default:
            break
        }
    }

    // MARK: 动态二维几何共享桥接校验与参数化下发

    private func syncGeometryEvaluationState(from card: PinnedAICard) {
        guard let spec = card.geometrySpec ?? card.plotSpec?.geometrySpec else {
            geometryConfirmedState = nil
            geometryCurrentEvaluation = nil
            geometryDraggableHandles = []
            return
        }
        let targetState = card.geometryState ?? geometryConfirmedState ?? spec.makeInitialState()
        if case .success(let eval) = GeometryEvaluator.evaluate(spec: spec, state: targetState) {
            geometryConfirmedState = eval.state
            geometryCurrentEvaluation = eval
            geometryDraggableHandles = eval.draggableHandles
        } else if case .success(let initialEval) = GeometryEvaluator.evaluateInitial(spec: spec) {
            geometryConfirmedState = initialEval.state
            geometryCurrentEvaluation = initialEval
            geometryDraggableHandles = initialEval.draggableHandles
        }
    }

    private func handleGeometryScriptMessage(body: Any) {
        guard let spec = resolvedGeometrySpec else { return }
        let rawDict: [String: Any]? = {
            if let d = body as? [String: Any] { return d }
            if let s = body as? String, let data = s.data(using: .utf8) {
                return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            }
            return nil
        }()
        let expectedCardID: String = {
            if let incoming = rawDict?["cardID"] as? String, !incoming.isEmpty {
                return incoming
            }
            return card.id.uuidString
        }()
        if geometryInstanceID.isEmpty,
           let incomingInstance = rawDict?["instanceID"] as? String,
           !incomingInstance.isEmpty {
            geometryInstanceID = incomingInstance
        }
        let currentRevision = geometryConfirmedState?.revision ?? 0
        guard let parsed = LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
            body: body,
            expectedCardID: expectedCardID,
            expectedInstanceID: geometryInstanceID,
            expectedSceneID: spec.sceneID,
            currentRevision: currentRevision,
            lastAcceptedSeq: geometryLastInboundSeq
        ) else {
            return
        }
        geometryLastInboundSeq = parsed.seq

        switch parsed.type {
        case .ready:
            if parsed.payload?.sourceTag == "staticFallback" {
                showStaticGeometryFallback()
            }
            if let handles = parsed.payload?.draggableHandles, !handles.isEmpty {
                geometryDraggableHandles = handles
            }

        case .layoutChanged:
            if let handles = parsed.payload?.draggableHandles {
                geometryDraggableHandles = handles
            }

        case .frameReady:
            dismissResizeCurtain()

        case .geometryStateChanged:
            guard let proposed = parsed.payload?.state,
                  let baseEval = geometryCurrentEvaluation else { return }
            let outcome = GeometryEvaluator.applyTransition(
                spec: spec,
                lastValidResult: baseEval,
                proposedState: proposed,
                commitRevision: true
            )
            if outcome.accepted {
                geometryConfirmedState = outcome.committedState
                geometryCurrentEvaluation = outcome.evaluation
                geometryDraggableHandles = outcome.evaluation.draggableHandles
                card.geometryState = outcome.committedState
                onGeometryStateChanged?(card.id, outcome.committedState)
            } else {
                sendGeometryRollback(state: baseEval.state, evaluation: baseEval, gestureID: parsed.gestureID)
            }

        default:
            break
        }
    }

    private func sendGeometryLockState(isLocked: Bool) {
        guard let spec = resolvedGeometrySpec else { return }
        let msg = GeometryBridgeMessage(
            schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
            cardID: card.id.uuidString,
            instanceID: geometryInstanceID,
            sceneID: spec.sceneID,
            baseRevision: geometryConfirmedState?.revision ?? 0,
            type: .setLocked,
            seq: geometryLastInboundSeq + 1,
            payload: GeometryBridgePayload(isLocked: isLocked)
        )
        sendParameterizedGeometryMessage(msg, evaluation: nil)
    }

    private func sendGeometryResize(width: Int, height: Int) {
        let js = """
        if (typeof window.__inkBridgeGeometryCommitResize === 'function') {
            window.__inkBridgeGeometryCommitResize(w, h);
        } else if (typeof window.__inkBridgePlotCommitResize === 'function') {
            window.__inkBridgePlotCommitResize(w, h);
        } else {
            window.dispatchEvent(new Event('resize'));
        }
        """
        webView.callAsyncJavaScript(js, arguments: ["w": width, "h": height], in: nil, in: .page) { _ in }
    }

    private func sendGeometryRestore(state: GeometryState, evaluation: GeometryEvaluationResult) {
        guard let spec = resolvedGeometrySpec else { return }
        let msg = GeometryBridgeMessage(
            schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
            cardID: card.id.uuidString,
            instanceID: geometryInstanceID,
            sceneID: spec.sceneID,
            baseRevision: state.revision,
            type: .restore,
            seq: geometryLastInboundSeq + 1,
            payload: GeometryBridgePayload(
                state: state,
                viewport: evaluation.viewport,
                revision: state.revision,
                sourceTag: "pinnedCardRestore"
            )
        )
        sendParameterizedGeometryMessage(msg, evaluation: evaluation)
    }

    private func sendGeometryRollback(state: GeometryState, evaluation: GeometryEvaluationResult, gestureID: String?) {
        guard let spec = resolvedGeometrySpec else { return }
        let msg = GeometryBridgeMessage(
            schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
            cardID: card.id.uuidString,
            instanceID: geometryInstanceID,
            sceneID: spec.sceneID,
            baseRevision: state.revision,
            type: .rollback,
            seq: geometryLastInboundSeq + 1,
            gestureID: gestureID,
            payload: GeometryBridgePayload(
                state: state,
                viewport: evaluation.viewport,
                revision: state.revision,
                sourceTag: "pinnedCardRollback"
            )
        )
        sendParameterizedGeometryMessage(msg, evaluation: evaluation)
    }

    private func sendParameterizedGeometryMessage(
        _ message: GeometryBridgeMessage,
        evaluation: GeometryEvaluationResult?
    ) {
        guard let msgData = try? JSONEncoder().encode(message),
              var msgDict = (try? JSONSerialization.jsonObject(with: msgData)) as? [String: Any] else {
            return
        }
        if let evaluation {
            let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: evaluation)
            if let snapData = try? JSONEncoder().encode(snapshot),
               let snapObj = try? JSONSerialization.jsonObject(with: snapData) {
                var payloadDict = (msgDict["payload"] as? [String: Any]) ?? [:]
                payloadDict["snapshot"] = snapObj
                msgDict["payload"] = payloadDict
            }
        }
        let js = "return (typeof window.__inkBridgeGeometryReceive === 'function') ? window.__inkBridgeGeometryReceive(message) : false;"
        webView.callAsyncJavaScript(js, arguments: ["message": msgDict], in: nil, in: .page) { _ in }
    }

    private func showStaticGeometryFallback() {
        geometryFallbackImageView.isHidden = false
        webView.isHidden = true
        refreshStaticGeometryFallbackImage(in: targetWebViewFrame(for: bounds).size)
        syncWebViewInteractivity()
    }

    private func refreshStaticGeometryFallbackImage(in size: CGSize) {
        guard let spec = resolvedGeometrySpec,
              let bridge = LessonGeometryBridgeCoordinator(
                cardID: card.id.uuidString,
                spec: spec,
                initialState: geometryConfirmedState ?? card.geometryState
              ) else {
            return
        }
        let effective = CGSize(width: max(size.width, 180), height: max(size.height, 140))
        geometryFallbackImageView.image = bridge.renderStaticFallbackImage(size: effective, theme: card.resolvedCardTheme)
    }

    // MARK: 拖拽、双指缩放、右下角缩放与顶部胶囊交互动作

    private var minimumCardSize: (width: CGFloat, height: CGFloat, collapsedHeight: CGFloat) {
        if isFormulaBlock {
            return (120, 52, 32)
        }
        if isStandaloneAsset {
            return (180, 120, 34)
        }
        return (220, 160, 40)
    }

    @objc private func handleFormulaWakeTap() {
        wakeFormulaChromeTemporarily()
    }

    @objc private func handleToggleParamsDrawer() {
        wakeFormulaChromeTemporarily()
        onBringToFront?(card.id)
        webView.evaluateJavaScript("window.__inkBridgePlotToggleParams && window.__inkBridgePlotToggleParams();") { [weak self] result, _ in
            guard let self else { return }
            if let open = result as? Bool {
                self.isParamDrawerOpen = open
                self.standaloneParamsButton.tintColor = open ? InkColor.notabilityBlue.uiColor : .secondaryLabel
                self.syncWebViewInteractivity()
            }
        }
    }

    @objc private func handleToggleInteractionLock() {
        wakeFormulaChromeTemporarily()
        onBringToFront?(card.id)
        isInteractionLocked.toggle()
        let smallSym = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        standaloneLockButton.setImage(
            UIImage(systemName: isInteractionLocked ? "lock.fill" : "lock.open.fill", withConfiguration: smallSym),
            for: .normal
        )
        standaloneLockButton.tintColor = isInteractionLocked ? .secondaryLabel : InkColor.notabilityBlue.uiColor
        syncWebViewInteractivity()
        if isDynamicGeometryCard {
            sendGeometryLockState(isLocked: isInteractionLocked)
        } else {
            let flag = isInteractionLocked ? "true" : "false"
            webView.evaluateJavaScript(
                "window.__inkBridgePlotSetLocked && window.__inkBridgePlotSetLocked(\(flag));",
                completionHandler: nil
            )
        }
    }

    @objc private func handleDrag(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        if recognizer.state == .began {
            wakeFormulaChromeTemporarily()
            onBringToFront?(card.id)
        }
        let delta = recognizer.translation(in: parent)
        recognizer.setTranslation(.zero, in: parent)
        frame = frame.offsetBy(dx: delta.x, dy: delta.y)
        if recognizer.state == .ended || recognizer.state == .cancelled {
            onFrameCommitted?(card.id, frame)
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        let mins = minimumCardSize
        switch recognizer.state {
        case .began:
            pinchBaseFrame = frame
            onBringToFront?(card.id)
            if !card.isCollapsed {
                beginInteractiveResize()
            }
        case .changed:
            let scale = min(max(recognizer.scale, 0.45), 2.6)
            let newW = min(max(pinchBaseFrame.width * scale, mins.width), 920)
            let newH = card.isCollapsed ? mins.collapsedHeight : min(max(pinchBaseFrame.height * scale, mins.height), 960)
            let center = CGPoint(x: pinchBaseFrame.midX, y: pinchBaseFrame.midY)
            frame = CGRect(x: center.x - newW * 0.5, y: center.y - newH * 0.5, width: newW, height: newH)
        case .ended, .cancelled:
            if !card.isCollapsed {
                finishInteractiveResize()
            }
            onFrameCommitted?(card.id, frame)
        default:
            break
        }
    }

    @objc private func handleResize(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let mins = minimumCardSize
        switch recognizer.state {
        case .began:
            onBringToFront?(card.id)
            beginInteractiveResize()
        case .changed:
            let delta = recognizer.translation(in: parent)
            recognizer.setTranslation(.zero, in: parent)
            frame.size.width = min(max(frame.size.width + delta.x, mins.width), 920)
            frame.size.height = min(max(frame.size.height + delta.y, mins.height), 960)
        case .ended, .cancelled:
            finishInteractiveResize()
            onFrameCommitted?(card.id, frame)
        default:
            break
        }
    }

    @objc private func handleToggleCollapse() {
        onToggleCollapse?(card.id)
    }

    @objc private func handleBringToFront() {
        onBringToFront?(card.id)
    }

    @objc private func handleDelete() {
        onDelete?(card.id)
    }
}

// MARK: - 投屏比例对齐参考框与 AI 识别高亮辅助层

private final class ProjectionAndAIGuideView: UIView {
    var projectionLayout: ProjectionLayoutResult? {
        didSet { if projectionLayout != oldValue { setNeedsDisplay() } }
    }
    var showProjectionGuide: Bool = false {
        didSet { if showProjectionGuide != oldValue { setNeedsDisplay() } }
    }
    var aiCaptureRect: CGRect? {
        didSet { if aiCaptureRect != oldValue { setNeedsDisplay() } }
    }
    var aiHighlightPolygon: [CGPoint]? {
        didSet { if aiHighlightPolygon != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        // 1. Notability 投屏等比对齐参考框
        if showProjectionGuide, let layout = projectionLayout {
            let guide = layout.projectionGuideRect
            if guide.width > 10 && guide.height > 10 {
                ctx.saveGState()
                // 框外极淡遮罩提示非投影裁切区
                let outsidePath = UIBezierPath(rect: bounds)
                outsidePath.append(UIBezierPath(rect: guide).reversing())
                UIColor.black.withAlphaComponent(0.06).setFill()
                outsidePath.fill()

                // 等比投影边界虚线
                let guidePath = UIBezierPath(roundedRect: guide.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 4)
                InkColor.notabilityBlue.uiColor.withAlphaComponent(0.68).setStroke()
                guidePath.lineWidth = 1.5
                guidePath.setLineDash([7, 5], count: 2, phase: 0)
                guidePath.stroke()

                // 右上角比例角标
                let badgeText = "投屏对齐 · \(layout.aspectBadgeLabel)" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: UIColor.white
                ]
                let textSize = badgeText.size(withAttributes: attrs)
                let pillRect = CGRect(
                    x: guide.maxX - textSize.width - 20,
                    y: guide.minY + 8,
                    width: textSize.width + 14,
                    height: textSize.height + 6
                )
                InkColor.notabilityBlue.uiColor.withAlphaComponent(0.86).setFill()
                UIBezierPath(roundedRect: pillRect, cornerRadius: pillRect.height * 0.5).fill()
                badgeText.draw(at: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3), withAttributes: attrs)
                ctx.restoreGState()
            }
        }

        // 2. AI 倒计时 / 识别中青蓝高亮框
        if let aiRect = aiCaptureRect, !aiRect.isEmpty {
            ctx.saveGState()
            let cyan = UIColor(red: 0.071, green: 0.722, blue: 0.839, alpha: 1.0)
            let boxPath = UIBezierPath(roundedRect: aiRect, cornerRadius: 10)
            cyan.withAlphaComponent(0.08).setFill()
            boxPath.fill()
            cyan.withAlphaComponent(0.88).setStroke()
            boxPath.lineWidth = 2.0
            boxPath.setLineDash([6, 4], count: 2, phase: 0)
            boxPath.stroke()

            if let poly = aiHighlightPolygon, poly.count >= 3 {
                let polyPath = UIBezierPath()
                for (i, pt) in poly.enumerated() {
                    if i == 0 { polyPath.move(to: pt) } else { polyPath.addLine(to: pt) }
                }
                polyPath.close()
                cyan.withAlphaComponent(0.42).setStroke()
                polyPath.lineWidth = 2.5
                polyPath.stroke()
            }
            ctx.restoreGState()
        }
    }
}

// MARK: - 拟真可揭开纸质便签渲染器与交互视图（HTML 课件 + 纸张/PDF 双端共用）

/// 线程安全的便签静态渲染器：供截图合成、外接投屏、PDF/PNG 导出与实时拖拽贴便签预览复用。
enum StickyNoteRenderer {
    static func drawPlacementPreview(style: StickyNotePaperStyle, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 7)
        style.paperColor.uiColor.withAlphaComponent(0.76).setFill()
        path.fill()
        style.borderColor.uiColor.withAlphaComponent(0.95).setStroke()
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.stroke()
        let headerH = min(StickyNoteCardView.visualHeaderHeightBase, rect.height * 0.35)
        let headerRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerH)
        let headerPath = UIBezierPath(roundedRect: headerRect, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 7, height: 7))
        style.headerTapeColor.uiColor.withAlphaComponent(0.82).setFill()
        headerPath.fill()
        ctx.restoreGState()
    }

    static func draw(
        note: StickyNoteAnnotation,
        in ctx: CGContext,
        rect: CGRect,
        drawInk: Bool = true,
        drawTypedText: Bool = true
    ) {
        guard rect.width > 8, rect.height > 8 else { return }
        let scale = max(rect.width / max(note.rect.width, 1), 0.1)

        if note.isPeeled {
            drawPeeledStrip(note: note, in: ctx, rect: rect, scale: scale)
            return
        }

        ctx.saveGState()
        let cornerRadius = max(3, min(10, 6 * scale))
        let curlSize = min(max(14, 24 * scale), min(rect.width * 0.25, rect.height * 0.25))

        // 1. 柔和纸张悬空投影 + 主体裁切路径（右下角折角切口）
        let bodyPath = paperOutlinePath(in: rect, cornerRadius: cornerRadius, curlSize: curlSize)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: max(2, 4 * scale)),
            blur: max(5, 11 * scale),
            color: UIColor.black.withAlphaComponent(0.14).cgColor
        )
        note.style.paperColor.uiColor.setFill()
        ctx.addPath(bodyPath.cgPath)
        ctx.fillPath()
        ctx.restoreGState()

        // 2. 纸面底纹（横线或象牙方格）+ 顶部胶带压条
        ctx.saveGState()
        ctx.addPath(bodyPath.cgPath)
        ctx.clip()

        let headerH = min(rect.height * 0.45, StickyNoteCardView.visualHeaderHeightBase * scale)
        drawPaperTexture(
            style: note.style,
            in: ctx,
            bodyRect: CGRect(x: rect.minX, y: rect.minY + headerH, width: rect.width, height: max(0, rect.height - headerH)),
            scale: scale
        )

        let headerRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: headerH)
        note.style.headerTapeColor.uiColor.withAlphaComponent(0.92).setFill()
        ctx.fill(headerRect)

        // 顶栏底部极细分割线
        note.style.borderColor.uiColor.withAlphaComponent(0.65).setStroke()
        ctx.setLineWidth(max(0.6, 0.8 * scale))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + headerH))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + headerH))
        ctx.strokePath()

        // 标题文字
        let titleText = note.displayTitle as NSString
        let titleFont = UIFont.systemFont(ofSize: max(9, min(14, 12 * scale)), weight: .semibold)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: note.style.inkAccentColor.uiColor
        ]
        let titleSize = titleText.size(withAttributes: titleAttrs)
        let titleRect = CGRect(
            x: rect.minX + 10 * scale,
            y: rect.minY + (headerH - titleSize.height) * 0.5,
            width: max(20, rect.width - 28 * scale),
            height: titleSize.height
        )
        UIGraphicsPushContext(ctx)
        titleText.draw(in: titleRect, withAttributes: titleAttrs)
        UIGraphicsPopContext()

        let writingRect = CGRect(
            x: rect.minX,
            y: rect.minY + headerH,
            width: rect.width,
            height: max(1, rect.height - headerH)
        )

        // 3. 打字文本
        if drawTypedText && !note.typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let insetX = 12 * scale
            let insetY = 10 * scale
            let textRect = CGRect(
                x: writingRect.minX + insetX,
                y: writingRect.minY + insetY,
                width: max(16, writingRect.width - insetX * 2),
                height: max(16, writingRect.height - insetY * 1.6)
            )
            let para = NSMutableParagraphStyle()
            para.lineSpacing = max(2, 5 * scale)
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: max(9, 14.5 * scale), weight: .regular),
                .foregroundColor: UIColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1.0),
                .paragraphStyle: para
            ]
            UIGraphicsPushContext(ctx)
            (note.typedText as NSString).draw(in: textRect, withAttributes: bodyAttrs)
            UIGraphicsPopContext()
        }

        // 4. 便签原生手写笔迹（局部写作纸面坐标）
        if drawInk && !note.drawingData.isEmpty, let drawing = try? PKDrawing(data: note.drawingData), !drawing.strokes.isEmpty {
            let localBodyBounds = CGRect(origin: .zero, size: note.writableSize)
            let sx = writingRect.width / max(localBodyBounds.width, 1)
            let sy = writingRect.height / max(localBodyBounds.height, 1)
            let strokeTransform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: writingRect.minX, ty: writingRect.minY)
            UnifiedInkRenderer.draw(
                drawing: drawing,
                transform: strokeTransform,
                visibleRect: writingRect,
                in: ctx
            )
        }

        // 5. 右下角拟真卷边折角（折痕阴影 + 背面翻折纸角）
        drawCurledCorner(style: note.style, in: ctx, rect: rect, curlSize: curlSize, scale: scale)

        ctx.restoreGState()

        // 6. 纸张外轮廓细描边
        note.style.borderColor.uiColor.withAlphaComponent(0.85).setStroke()
        bodyPath.lineWidth = max(0.75, 0.9 * scale)
        bodyPath.stroke()

        ctx.restoreGState()
    }

    private static func drawPeeledStrip(note: StickyNoteAnnotation, in ctx: CGContext, rect: CGRect, scale: CGFloat) {
        ctx.saveGState()
        let stripH = min(rect.height, max(24, StickyNoteCardView.peeledStripHeightBase * scale))
        let stripRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: stripH)
        let r = min(8, stripH * 0.28)
        let path = UIBezierPath(roundedRect: stripRect, cornerRadius: r)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: UIColor.black.withAlphaComponent(0.10).cgColor)
        note.style.headerTapeColor.uiColor.withAlphaComponent(0.86).setFill()
        path.fill()
        ctx.restoreGState()

        note.style.borderColor.uiColor.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 0.9
        path.stroke()

        // 左侧折角小标识色条
        let tabBar = CGRect(x: stripRect.minX + 5, y: stripRect.minY + 6, width: 3.5, height: max(8, stripH - 12))
        note.style.inkAccentColor.uiColor.withAlphaComponent(0.72).setFill()
        UIBezierPath(roundedRect: tabBar, cornerRadius: 1.75).fill()

        let titleText = note.displayTitle as NSString
        let font = UIFont.systemFont(ofSize: max(10, min(13, 12 * scale)), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: note.style.inkAccentColor.uiColor
        ]
        let tSize = titleText.size(withAttributes: attrs)
        UIGraphicsPushContext(ctx)
        titleText.draw(
            in: CGRect(
                x: stripRect.minX + 14,
                y: stripRect.minY + (stripH - tSize.height) * 0.5,
                width: max(24, stripRect.width - 56),
                height: tSize.height
            ),
            withAttributes: attrs
        )
        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    static func paperOutlinePath(in rect: CGRect, cornerRadius r: CGFloat, curlSize c: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        let x0 = rect.minX, y0 = rect.minY, x1 = rect.maxX, y1 = rect.maxY
        let safeR = min(r, min(rect.width, rect.height) * 0.25)
        let safeC = min(c, min(rect.width, rect.height) * 0.35)
        path.move(to: CGPoint(x: x0 + safeR, y: y0))
        path.addLine(to: CGPoint(x: x1 - safeR, y: y0))
        path.addArc(withCenter: CGPoint(x: x1 - safeR, y: y0 + safeR), radius: safeR, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: x1, y: y1 - safeC))
        path.addLine(to: CGPoint(x: x1 - safeC, y: y1))
        path.addLine(to: CGPoint(x: x0 + safeR, y: y1))
        path.addArc(withCenter: CGPoint(x: x0 + safeR, y: y1 - safeR), radius: safeR, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: x0, y: y0 + safeR))
        path.addArc(withCenter: CGPoint(x: x0 + safeR, y: y0 + safeR), radius: safeR, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        return path
    }

    static func drawPaperTexture(style: StickyNotePaperStyle, in ctx: CGContext, bodyRect: CGRect, scale: CGFloat) {
        guard bodyRect.width > 4, bodyRect.height > 4 else { return }
        ctx.saveGState()
        style.ruleLineColor.uiColor.setStroke()
        ctx.setLineWidth(max(0.5, 0.7 * scale))
        if style.isGridPattern {
            let step = max(10, 20.0 * scale)
            var x = bodyRect.minX + step
            while x < bodyRect.maxX {
                ctx.move(to: CGPoint(x: x, y: bodyRect.minY))
                ctx.addLine(to: CGPoint(x: x, y: bodyRect.maxY))
                x += step
            }
            var y = bodyRect.minY + step
            while y < bodyRect.maxY {
                ctx.move(to: CGPoint(x: bodyRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: bodyRect.maxX, y: y))
                y += step
            }
            ctx.strokePath()
        } else {
            let lineSpacing = max(12, 24.0 * scale)
            var y = bodyRect.minY + lineSpacing
            while y < bodyRect.maxY - 4 {
                ctx.move(to: CGPoint(x: bodyRect.minX + 10 * scale, y: y))
                ctx.addLine(to: CGPoint(x: bodyRect.maxX - 10 * scale, y: y))
                y += lineSpacing
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    static func drawCurledCorner(style: StickyNotePaperStyle, in ctx: CGContext, rect: CGRect, curlSize c: CGFloat, scale: CGFloat) {
        guard c > 4 else { return }
        let x1 = rect.maxX, y1 = rect.maxY
        let pTop = CGPoint(x: x1, y: y1 - c)
        let pLeft = CGPoint(x: x1 - c, y: y1)
        let pFold = CGPoint(x: x1 - c * 0.88, y: y1 - c * 0.88)

        // 折痕下方淡淡的投影三角
        ctx.saveGState()
        let shadowTri = UIBezierPath()
        shadowTri.move(to: CGPoint(x: pTop.x - 1, y: pTop.y - 2))
        shadowTri.addLine(to: CGPoint(x: pFold.x - 3 * scale, y: pFold.y - 3 * scale))
        shadowTri.addLine(to: CGPoint(x: pLeft.x - 2, y: pLeft.y - 1))
        shadowTri.close()
        UIColor.black.withAlphaComponent(0.08).setFill()
        shadowTri.fill()

        // 翻折起来的便签纸背面三角（略带柔和弧边）
        let foldPath = UIBezierPath()
        foldPath.move(to: pTop)
        foldPath.addQuadCurve(to: pFold, controlPoint: CGPoint(x: x1 - c * 0.42, y: y1 - c * 0.96))
        foldPath.addQuadCurve(to: pLeft, controlPoint: CGPoint(x: x1 - c * 0.96, y: y1 - c * 0.42))
        foldPath.close()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: -1.2 * scale, height: -1.2 * scale), blur: 3.5 * scale, color: UIColor.black.withAlphaComponent(0.14).cgColor)
        style.foldBackColor.uiColor.setFill()
        foldPath.fill()
        ctx.restoreGState()

        style.borderColor.uiColor.withAlphaComponent(0.8).setStroke()
        foldPath.lineWidth = max(0.65, 0.8 * scale)
        foldPath.stroke()
        ctx.restoreGState()
    }
}

/// 便签纸面底纹绘制视图（opaque 暖纸底 + 横线/方格 + 顶部胶带压条 + 纸张轮廓）。
private final class StickyNotePaperSurfaceView: UIView {
    var style: StickyNotePaperStyle = .warmButter {
        didSet { if style != oldValue { setNeedsDisplay() } }
    }
    var displayScale: CGFloat = 1.0 {
        didSet { if abs(displayScale - oldValue) > 0.005 { setNeedsDisplay() } }
    }
    var headerHeightPx: CGFloat = StickyNoteCardView.visualHeaderHeightBase {
        didSet { if abs(headerHeightPx - oldValue) > 0.5 { setNeedsDisplay() } }
    }
    var curlSizePx: CGFloat = 24.0 {
        didSet { if abs(curlSizePx - oldValue) > 0.5 { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 8, bounds.height > 8 else { return }
        let cornerRadius = max(4, min(9, 6 * displayScale))
        let bodyPath = StickyNoteRenderer.paperOutlinePath(in: bounds, cornerRadius: cornerRadius, curlSize: curlSizePx)

        ctx.saveGState()
        ctx.addPath(bodyPath.cgPath)
        ctx.clip()

        style.paperColor.uiColor.setFill()
        ctx.fill(bounds)

        let bodyRect = CGRect(x: 0, y: headerHeightPx, width: bounds.width, height: max(0, bounds.height - headerHeightPx))
        StickyNoteRenderer.drawPaperTexture(style: style, in: ctx, bodyRect: bodyRect, scale: displayScale)

        // 顶部半透明胶带压条底色
        let headerRect = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeightPx)
        style.headerTapeColor.uiColor.withAlphaComponent(0.92).setFill()
        ctx.fill(headerRect)

        // 顶边微弱纸张受光高光线
        UIColor.white.withAlphaComponent(0.45).setStroke()
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 1, y: 0.75))
        ctx.addLine(to: CGPoint(x: bounds.width - 1, y: 0.75))
        ctx.strokePath()

        // 顶栏底部极细压线
        style.borderColor.uiColor.withAlphaComponent(0.65).setStroke()
        ctx.setLineWidth(0.75)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: headerHeightPx))
        ctx.addLine(to: CGPoint(x: bounds.width, y: headerHeightPx))
        ctx.strokePath()

        ctx.restoreGState()

        // 外边框
        style.borderColor.uiColor.withAlphaComponent(0.88).setStroke()
        bodyPath.lineWidth = 0.9
        bodyPath.stroke()
    }
}

/// 右下角拟真卷边折角视图（点按或向左上轻扫即可揭开便签）。
private final class StickyNoteCornerCurlView: UIView {
    var style: StickyNotePaperStyle = .warmButter {
        didSet { if style != oldValue { setNeedsDisplay() } }
    }
    var displayScale: CGFloat = 1.0 {
        didSet { if abs(displayScale - oldValue) > 0.005 { setNeedsDisplay() } }
    }
    /// 拖拽轻扫时的卷起进度（0...1），实时放大折角提供触感反馈。
    var liftProgress: CGFloat = 0.0 {
        didSet { if abs(liftProgress - oldValue) > 0.01 { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 6))
        isAccessibilityElement = true
        accessibilityLabel = "揭开便签"
        accessibilityHint = "点按或向左上轻扫揭开便签露出底下书页"
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 4, bounds.height > 4 else { return }
        let baseCurl = min(bounds.width, bounds.height) * (0.72 + 0.24 * min(max(liftProgress, 0), 1))
        StickyNoteRenderer.drawCurledCorner(style: style, in: ctx, rect: bounds, curlSize: baseCurl, scale: displayScale)
    }
}

/// 左下角克制纸张缩放角标（避免与右下角卷边冲突）。
private final class StickyNoteResizeHandleView: UIView {
    var accentColor: UIColor = .secondaryLabel {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        hoverStyle = UIHoverStyle(effect: .highlight, shape: .circle)
        isAccessibilityElement = true
        accessibilityLabel = "缩放便签尺寸"
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        accentColor.withAlphaComponent(0.55).setStroke()
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)
        let x0: CGFloat = 6
        let y1: CGFloat = bounds.height - 6
        ctx.move(to: CGPoint(x: x0, y: y1 - 8))
        ctx.addLine(to: CGPoint(x: x0 + 8, y: y1))
        ctx.move(to: CGPoint(x: x0, y: y1 - 3.5))
        ctx.addLine(to: CGPoint(x: x0 + 3.5, y: y1))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 便签同源矢量笔迹展示层：复用 `UnifiedInkRenderer` 同步绘制全部局部手写 `PKDrawing`，
/// 彻底免疫 iPadOS PencilKit 异步瓦片在程序化写入/新建挂载/自动撑高时空白漏刷的问题，并支持高保真离屏渲染验收。
private final class StickyNoteInkDisplayView: UIView {
    private(set) var drawing: PKDrawing = PKDrawing()
    private(set) var displayScale: CGFloat = 1.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(drawing newDrawing: PKDrawing, scale: CGFloat) {
        let safeScale = max(scale, 0.1)
        drawing = newDrawing
        displayScale = safeScale
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard !drawing.strokes.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let s = max(displayScale, 0.1)
        UnifiedInkRenderer.draw(
            drawing: drawing,
            transform: CGAffineTransform(scaleX: s, y: s),
            visibleRect: rect,
            in: ctx
        )
    }
}

/// 展开态顶部拖拽压条容器：向上适度扩展透明触控热区，绝不向下侵入纸面书写区域。
private final class StickyNoteHeaderBarView: UIView {
    var topHitOutset: CGFloat = StickyNoteCardView.headerTopHitOutset

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hitBounds = CGRect(
            x: 0,
            y: -topHitOutset,
            width: bounds.width,
            height: bounds.height + topHitOutset
        )
        return hitBounds.contains(point)
    }
}

/// 展开态主体容器：配合顶栏向上外扩热区完成精准 hitTest 路由。
private final class StickyNoteExpandedContainerView: UIView {
    var topHitOutset: CGFloat = StickyNoteCardView.headerTopHitOutset

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let hitBounds = CGRect(
            x: 0,
            y: -topHitOutset,
            width: bounds.width,
            height: bounds.height + topHitOutset
        )
        return hitBounds.contains(point)
    }
}

/// 单张贴在书页 / HTML 课件上的拟真物理可揭开便签视图（HTML 与纸张/PDF 双端共用）：
/// - 贴上态：不透明暖纸面 + 细微横线/方格底纹 + 顶部全宽拖拽胶带压条（36pt 基准热区，除右侧功能按钮外任意处均可拖移，轻点标题区可编辑标题）+ 原生 `PKCanvasView`（手写笔迹归属本便签随纸移动与揭开！）+ 右下角卷边折角 + 左下角缩放手柄；
/// - 揭开态：丝滑弹簧翻折收起为锚定在原顶边的 `36pt` 紧凑胶条标签，100% 露出底下书页原文，轻点盖回、按住任意处拖动挪位置且笔迹毫发无损。
final class StickyNoteCardView: UIView, PKCanvasViewDelegate, UITextViewDelegate, UITextFieldDelegate, UIGestureRecognizerDelegate {
    nonisolated static let visualHeaderHeightBase: CGFloat = 36.0
    nonisolated static let minVisualHeaderHeight: CGFloat = 34.0
    nonisolated static let maxVisualHeaderHeight: CGFloat = 42.0
    nonisolated static let headerTopHitOutset: CGFloat = 4.0
    nonisolated static let peeledStripHeightBase: CGFloat = 36.0
    nonisolated static let minPeeledStripHeight: CGFloat = 36.0
    nonisolated static let maxPeeledStripHeight: CGFloat = 44.0
    /// 自动增高时的屏幕可视高度上限（避免便签撑出屏幕底部把右下角揭开折角裁到屏外；超出部分通过便签内纵向滚动查看）。
    nonisolated static let maxAutoExpandedVisibleHeight: CGFloat = 600.0
    nonisolated static let maxAutoExpandedViewportRatio: CGFloat = 0.72
    nonisolated static let maxScrollableContentLogicalHeight: CGFloat = 2400.0

    nonisolated static func resolvedHeaderHeight(forCardHeight h: CGFloat, scale: CGFloat) -> CGFloat {
        let safeScale = max(scale, 0.1)
        let scaled = visualHeaderHeightBase * safeScale
        let clamped = min(max(scaled, minVisualHeaderHeight), maxVisualHeaderHeight)
        return min(clamped, max(minVisualHeaderHeight, h * 0.42))
    }

    nonisolated static func resolvedPeeledStripHeight(scale: CGFloat) -> CGFloat {
        let safeScale = max(scale, 0.1)
        return min(max(peeledStripHeightBase * safeScale, minPeeledStripHeight), maxPeeledStripHeight)
    }

    private(set) var annotation: StickyNoteAnnotation
    private(set) var displayScale: CGFloat = 1.0

    var onAnnotationChanged: ((StickyNoteAnnotation, _ actionName: String) -> Void)?
    var onTogglePeel: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onBringToFront: ((UUID) -> Void)?
    /// 拖拽移动或缩放结束时回传最新屏幕 frame（由宿主反算内容坐标/页面坐标并提交一步撤销）。
    var onCommittedScreenFrame: ((UUID, CGRect, _ actionName: String) -> Void)?

    private let expandedContainer = StickyNoteExpandedContainerView()
    private let paperSurfaceView = StickyNotePaperSurfaceView()
    private let headerBar = StickyNoteHeaderBarView()
    private let gripImageView = UIImageView()
    private let titleField = UITextField()
    private let authorBadgeLabel = UILabel()
    private let typeToggleButton = UIButton(type: .system)
    private let colorButton = UIButton(type: .system)
    private let colorSwatchView = UIView()
    private let peelButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    private let bodyContainerView = UIView()
    private let bodyScrollView = UIScrollView()
    private let bodyContentView = UIView()
    private let typedTextView = UITextView()
    private let inkDisplayView = StickyNoteInkDisplayView()
    private let inkCanvasView = PKCanvasView()
    private let hiddenInkMaskLayer = CALayer()
    private let peelCurlView = StickyNoteCornerCurlView()
    private let resizeHandleView = StickyNoteResizeHandleView()

    // 揭开态紧凑顶边胶条视图
    private let peeledStripView = UIView()
    private let peeledAccentBar = UIView()
    private let peeledTitleLabel = UILabel()
    private let peeledStatusPill = UILabel()
    private let peeledUnpeelButton = UIButton(type: .system)

    // 显式持有全部交互手势以便精确协调（点击/拖动防冲突与父级滚动手势让行）
    private lazy var headerPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleDragPan(_:)))
    private lazy var headerTitleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleHeaderTap(_:)))
    private lazy var peeledPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleDragPan(_:)))
    private lazy var peeledTapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePeelButtonTap))
    private lazy var resizePanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleResizePan(_:)))
    private lazy var curlSwipePanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleCurlSwipePan(_:)))
    private lazy var curlTapGesture = UITapGestureRecognizer(target: self, action: #selector(handlePeelButtonTap))

    private var isTypingMode: Bool = false
    private var isApplyingModelDrawing: Bool = false
    private var lastSyncedDrawingData: Data = Data()
    private var currentDecodedDrawing: PKDrawing = PKDrawing()
    private var hasPendingDrawingSync: Bool = false
    private var isLiveInkCanvasVisible: Bool = false
    private var veilLiveCanvasWorkItem: DispatchWorkItem?
    private var isInteractingFrame: Bool = false
    private var isAnimatingPeel: Bool = false
    private var lastAppliedTool: PKTool = PKInkingTool(.monoline, color: .black, width: 2.0)
    private var lastDrawingPolicy: PKCanvasViewDrawingPolicy = .pencilOnly
    private var allowsInkInput: Bool = true
    private var committedTitleBeforeEdit: String?
    private var lastInkCanvasLayout: (width: CGFloat, height: CGFloat, scale: CGFloat)?

    private static let allInteractiveTouchTypes: [NSNumber] = [
        NSNumber(value: UITouch.TouchType.direct.rawValue),
        NSNumber(value: UITouch.TouchType.pencil.rawValue),
        NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
    ]

    private static let fingerScrollTouchTypes: [NSNumber] = [
        NSNumber(value: UITouch.TouchType.direct.rawValue),
        NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
    ]

    private var headerActionButtons: [UIButton] {
        [typeToggleButton, colorButton, peelButton, deleteButton]
    }

    private var ownDragGestures: [UIPanGestureRecognizer] {
        [headerPanGesture, peeledPanGesture, resizePanGesture, curlSwipePanGesture]
    }

    var isUserActivelyDrawing: Bool {
        let state = inkCanvasView.drawingGestureRecognizer.state
        return state == .began || state == .changed
    }

    /// 便签内容超长且用户正在便签内部纵向滑动查看时返回 true，使外层 PageScrollView 主动礼让滚动。
    var isTrackingScrollInteraction: Bool {
        guard !annotation.isPeeled, !isTypingMode, bodyScrollView.isScrollEnabled else { return false }
        return bodyScrollView.isDragging
            || bodyScrollView.isTracking
            || bodyScrollView.panGestureRecognizer.numberOfTouches > 0
    }

    /// 当前便签是否已捕获或正在执行顶栏/胶条拖移、缩放手柄拖拽或卷边轻扫交互（供父级 UIScrollView 立即让出滚动手势）。
    var isTrackingDragInteraction: Bool {
        if isInteractingFrame { return true }
        if isTrackingScrollInteraction { return true }
        for recognizer in ownDragGestures {
            if recognizer.numberOfTouches > 0
                || recognizer.state == .began
                || recognizer.state == .changed {
                return true
            }
        }
        return false
    }

    /// 判断便签局部坐标是否命中可拖动或可内滚区域（展开态：整条顶栏除右侧功能按钮外、左下缩放柄、右下卷边、或已开启内滚的正文；揭开态：整条折叠胶条）。
    func isPointInDraggableChrome(_ point: CGPoint) -> Bool {
        guard !isHidden, alpha > 0.01 else { return false }
        if annotation.isPeeled {
            let stripHit = peeledStripView.frame.inset(by: UIEdgeInsets(top: -2, left: 0, bottom: -2, right: 0))
            return stripHit.contains(point)
        }
        let headerPt = convert(point, to: headerBar)
        if headerBar.point(inside: headerPt, with: nil) {
            for button in headerActionButtons {
                let btnPt = convert(point, to: button)
                if button.bounds.contains(btnPt) {
                    return false
                }
            }
            if titleField.isFirstResponder {
                let fieldPt = convert(point, to: titleField)
                if titleField.bounds.contains(fieldPt) {
                    return false
                }
            }
            return true
        }
        if resizeHandleView.frame.contains(point) || peelCurlView.frame.contains(point) {
            return true
        }
        return false
    }

    /// 便签纸面是否启用了内部纵向滚动（当超长笔迹超过可视纸面高度时自动启用）。
    func isPointInScrollableBody(_ point: CGPoint) -> Bool {
        guard !isHidden, alpha > 0.01, !annotation.isPeeled, bodyScrollView.isScrollEnabled else { return false }
        return bodyContainerView.frame.contains(point)
    }

    // 仅供单元测试检查布局、渲染与手势契约（internal）
    /// 正文原点包含顶栏高度和便签内部的实际滚动偏移。
    func inkOrigin(in viewport: UIView) -> CGPoint? {
        guard window != nil, window === viewport.window, !bodyContentView.bounds.isEmpty else { return nil }
        return bodyContentView.convert(.zero, to: viewport)
    }

    var testHeaderBarView: UIView { headerBar }
    var testPeeledStripView: UIView { peeledStripView }
    var testBodyContainerView: UIView { bodyContainerView }
    var testBodyScrollView: UIScrollView { bodyScrollView }
    var testInkDisplayView: UIView { inkDisplayView }
    var testPeelCurlView: UIView { peelCurlView }
    var testTitleField: UITextField { titleField }
    var testHeaderActionButtons: [UIButton] { headerActionButtons }
    var testInkCanvasView: PKCanvasView { inkCanvasView }
    var testHeaderPanGesture: UIPanGestureRecognizer { headerPanGesture }
    var testPeeledPanGesture: UIPanGestureRecognizer { peeledPanGesture }
    var testPeeledTapGesture: UITapGestureRecognizer { peeledTapGesture }

    init(annotation: StickyNoteAnnotation, scale: CGFloat = 1.0) {
        self.annotation = annotation
        self.displayScale = max(scale, 0.1)
        super.init(frame: .zero)
        setupHierarchy()
        applyModelAppearance(animatedPeel: false)
        if !annotation.drawingData.isEmpty {
            currentDecodedDrawing = Self.decodeDrawing(from: annotation.drawingData)
            hasPendingDrawingSync = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            veilLiveCanvasWorkItem?.cancel()
            veilLiveCanvasWorkItem = nil
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && !annotation.drawingData.isEmpty && !annotation.isPeeled {
            syncDrawingFromModel(force: true, forceTileRebuild: true)
        }
    }

    private static func decodeDrawing(from data: Data) -> PKDrawing {
        guard !data.isEmpty, let parsed = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return PKDrawing(strokes: parsed.strokes)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if annotation.isPeeled {
            return peeledStripView.frame.inset(by: UIEdgeInsets(top: -2, left: 0, bottom: -2, right: 0)).contains(point)
        }
        let expandedHit = CGRect(
            x: 0,
            y: -Self.headerTopHitOutset,
            width: bounds.width,
            height: bounds.height + Self.headerTopHitOutset
        )
        return expandedHit.contains(point)
    }

    private func setupHierarchy() {
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 11
        layer.shadowOffset = CGSize(width: 0, height: 4)

        // 1. 展开态（贴上态）主体
        expandedContainer.backgroundColor = .clear
        expandedContainer.clipsToBounds = false
        expandedContainer.topHitOutset = Self.headerTopHitOutset
        addSubview(expandedContainer)

        expandedContainer.addSubview(paperSurfaceView)

        // 写作纸面容器（先于顶栏添加，保证顶栏 z-order 稳压纸面之上且绝不向下侵入纸面）
        bodyContainerView.backgroundColor = .clear
        bodyContainerView.clipsToBounds = true
        bodyContainerView.semanticContentAttribute = .forceLeftToRight
        expandedContainer.addSubview(bodyContainerView)

        // 便签内部纵向滚动容器：超长推导自动启用手指内滚，严禁意外横向偏移吃掉每行首字，右下角卷边折角永远留在视口内可见
        bodyScrollView.backgroundColor = .clear
        bodyScrollView.isOpaque = false
        bodyScrollView.showsVerticalScrollIndicator = true
        bodyScrollView.showsHorizontalScrollIndicator = false
        bodyScrollView.alwaysBounceVertical = false
        bodyScrollView.alwaysBounceHorizontal = false
        bodyScrollView.isDirectionalLockEnabled = true
        bodyScrollView.bounces = true
        bodyScrollView.delaysContentTouches = false
        bodyScrollView.contentInsetAdjustmentBehavior = .never
        bodyScrollView.isScrollEnabled = false
        bodyScrollView.semanticContentAttribute = .forceLeftToRight
        bodyScrollView.panGestureRecognizer.allowedTouchTypes = Self.fingerScrollTouchTypes
        bodyContainerView.addSubview(bodyScrollView)

        bodyContentView.backgroundColor = .clear
        bodyContentView.isOpaque = false
        bodyContentView.semanticContentAttribute = .forceLeftToRight
        bodyScrollView.addSubview(bodyContentView)

        typedTextView.backgroundColor = .clear
        typedTextView.isOpaque = false
        typedTextView.font = .systemFont(ofSize: 14.5, weight: .regular)
        typedTextView.textColor = UIColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1.0)
        typedTextView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 28, right: 12)
        typedTextView.isScrollEnabled = false
        typedTextView.isEditable = false
        typedTextView.isSelectable = false
        typedTextView.isUserInteractionEnabled = false
        typedTextView.delegate = self
        bodyContentView.addSubview(typedTextView)

        // 确定性矢量展示层（UnifiedInkRenderer 同源渲染，静止与 Skydive 写入 100% 同步清晰呈像）
        bodyContentView.addSubview(inkDisplayView)

        // 原生 PencilKit 手写/擦除/套索交互层（静止态用空 layer.mask 零重影遮蔽，落笔瞬间无动画揭幕零延迟交互）
        inkCanvasView.backgroundColor = .clear
        inkCanvasView.isOpaque = false
        inkCanvasView.isScrollEnabled = false
        inkCanvasView.panGestureRecognizer.isEnabled = false
        inkCanvasView.bounces = false
        inkCanvasView.bouncesZoom = false
        inkCanvasView.showsVerticalScrollIndicator = false
        inkCanvasView.showsHorizontalScrollIndicator = false
        inkCanvasView.contentInsetAdjustmentBehavior = .never
        inkCanvasView.overrideUserInterfaceStyle = .light
        inkCanvasView.drawingPolicy = .pencilOnly
        inkCanvasView.tool = lastAppliedTool
        inkCanvasView.delegate = self
        inkCanvasView.drawingGestureRecognizer.addTarget(self, action: #selector(handleInkCanvasDrawingGesture(_:)))
        hiddenInkMaskLayer.frame = .zero
        inkCanvasView.layer.mask = hiddenInkMaskLayer
        bodyContentView.addSubview(inkCanvasView)

        headerBar.backgroundColor = .clear
        headerBar.topHitOutset = Self.headerTopHitOutset
        headerBar.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 6))
        expandedContainer.addSubview(headerBar)

        let gripCfg = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        gripImageView.image = UIImage(systemName: "line.3.horizontal", withConfiguration: gripCfg)
        gripImageView.contentMode = .center
        gripImageView.isUserInteractionEnabled = false
        headerBar.addSubview(gripImageView)

        // 非编辑态下关闭 titleField 直接拦截触摸，使整条顶栏（含标题文字与中间空白区）100% 透传给 headerPanGesture 丝滑拖动；
        // 仅在标题区原地轻点不拖动时启用编辑，失焦/拖动即自动恢复关闭。
        titleField.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleField.borderStyle = .none
        titleField.returnKeyType = .done
        titleField.clearButtonMode = .never
        titleField.isUserInteractionEnabled = false
        titleField.delegate = self
        titleField.accessibilityLabel = "便签标题"
        headerBar.addSubview(titleField)

        authorBadgeLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        authorBadgeLabel.text = "Skydive"
        authorBadgeLabel.textAlignment = .center
        authorBadgeLabel.layer.cornerRadius = 4
        authorBadgeLabel.layer.borderWidth = 0.75
        authorBadgeLabel.clipsToBounds = true
        authorBadgeLabel.isUserInteractionEnabled = false
        headerBar.addSubview(authorBadgeLabel)

        let btnCfg = UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        typeToggleButton.setImage(UIImage(systemName: "textformat", withConfiguration: btnCfg), for: .normal)
        typeToggleButton.layer.cornerRadius = 6
        typeToggleButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        typeToggleButton.accessibilityLabel = "切换便签打字与手写"
        typeToggleButton.addTarget(self, action: #selector(handleToggleTypingMode), for: .touchUpInside)
        headerBar.addSubview(typeToggleButton)

        colorButton.backgroundColor = .clear
        colorButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        colorButton.accessibilityLabel = "切换便签纸色"
        colorButton.addTarget(self, action: #selector(handleCyclePaperStyle), for: .touchUpInside)
        colorButton.menu = makePaperStyleMenu()
        colorSwatchView.layer.cornerRadius = 7
        colorSwatchView.layer.borderWidth = 1.25
        colorSwatchView.isUserInteractionEnabled = false
        colorButton.addSubview(colorSwatchView)
        headerBar.addSubview(colorButton)

        peelButton.setImage(UIImage(systemName: "chevron.up", withConfiguration: btnCfg), for: .normal)
        peelButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        peelButton.accessibilityLabel = "揭开便签"
        peelButton.addTarget(self, action: #selector(handlePeelButtonTap), for: .touchUpInside)
        headerBar.addSubview(peelButton)

        deleteButton.setImage(UIImage(systemName: "xmark", withConfiguration: btnCfg), for: .normal)
        deleteButton.hoverStyle = UIHoverStyle(effect: .lift, shape: .circle)
        deleteButton.accessibilityLabel = "删除便签"
        deleteButton.addTarget(self, action: #selector(handleDeleteTap), for: .touchUpInside)
        headerBar.addSubview(deleteButton)

        headerPanGesture.maximumNumberOfTouches = 1
        headerPanGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        headerPanGesture.delegate = self
        headerBar.addGestureRecognizer(headerPanGesture)

        headerTitleTapGesture.numberOfTapsRequired = 1
        headerTitleTapGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        headerTitleTapGesture.delegate = self
        headerTitleTapGesture.require(toFail: headerPanGesture)
        headerBar.addGestureRecognizer(headerTitleTapGesture)

        // 右下角拟真卷边折角（支持轻点或向左上轻扫揭开！）
        curlSwipePanGesture.maximumNumberOfTouches = 1
        curlSwipePanGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        curlSwipePanGesture.delegate = self
        peelCurlView.addGestureRecognizer(curlSwipePanGesture)

        curlTapGesture.numberOfTapsRequired = 1
        curlTapGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        curlTapGesture.delegate = self
        curlTapGesture.require(toFail: curlSwipePanGesture)
        peelCurlView.addGestureRecognizer(curlTapGesture)
        expandedContainer.addSubview(peelCurlView)

        // 左下角缩放手柄
        resizePanGesture.maximumNumberOfTouches = 1
        resizePanGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        resizePanGesture.delegate = self
        resizeHandleView.addGestureRecognizer(resizePanGesture)
        expandedContainer.addSubview(resizeHandleView)

        // 2. 揭开态紧凑顶部胶条（>= 36pt 高，半透明露底下原文，轻点盖回 + 按住任意位置直接拖动挪位置）
        peeledStripView.layer.cornerRadius = 8
        peeledStripView.layer.borderWidth = 0.9
        peeledStripView.clipsToBounds = true
        peeledStripView.hoverStyle = UIHoverStyle(effect: .highlight, shape: .rect(cornerRadius: 8))
        addSubview(peeledStripView)

        peeledAccentBar.layer.cornerRadius = 1.75
        peeledAccentBar.isUserInteractionEnabled = false
        peeledStripView.addSubview(peeledAccentBar)

        peeledTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        peeledTitleLabel.lineBreakMode = .byTruncatingTail
        peeledTitleLabel.isUserInteractionEnabled = false
        peeledStripView.addSubview(peeledTitleLabel)

        peeledStatusPill.font = .systemFont(ofSize: 10.5, weight: .medium)
        peeledStatusPill.textAlignment = .right
        peeledStatusPill.isUserInteractionEnabled = false
        peeledStripView.addSubview(peeledStatusPill)

        let unpeelCfg = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        peeledUnpeelButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: unpeelCfg), for: .normal)
        peeledUnpeelButton.isUserInteractionEnabled = false
        peeledStripView.addSubview(peeledUnpeelButton)

        peeledPanGesture.maximumNumberOfTouches = 1
        peeledPanGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        peeledPanGesture.delegate = self
        peeledStripView.addGestureRecognizer(peeledPanGesture)

        peeledTapGesture.numberOfTapsRequired = 1
        peeledTapGesture.allowedTouchTypes = Self.allInteractiveTouchTypes
        peeledTapGesture.delegate = self
        peeledTapGesture.require(toFail: peeledPanGesture)
        peeledStripView.addGestureRecognizer(peeledTapGesture)
    }

    private func makePaperStyleMenu() -> UIMenu {
        let actions = StickyNotePaperStyle.allCases.map { styleOption in
            UIAction(
                title: styleOption.chineseLabel,
                state: styleOption == annotation.style ? .on : .off
            ) { [weak self] _ in
                self?.selectPaperStyle(styleOption)
            }
        }
        return UIMenu(title: "便签纸张风格", children: actions)
    }

    // MARK: - 模型同步与物理揭开/盖回弹簧动画

    func update(annotation newNote: StickyNoteAnnotation, screenFrame: CGRect, scale: CGFloat) {
        let wasPeeled = annotation.isPeeled
        let styleChanged = annotation.style != newNote.style
        let drawingChanged = annotation.drawingData != newNote.drawingData
        annotation = newNote
        displayScale = max(scale, 0.1)
        if drawingChanged {
            currentDecodedDrawing = Self.decodeDrawing(from: newNote.drawingData)
            hasPendingDrawingSync = true
        }

        let targetFrame = resolvedDisplayFrame(fromUnpeeledScreenFrame: screenFrame, isPeeled: newNote.isPeeled)

        if wasPeeled != newNote.isPeeled {
            animatePeelTransition(to: newNote.isPeeled, targetFrame: targetFrame)
        } else if !isInteractingFrame && !isAnimatingPeel {
            let needsCanvasLayout = !newNote.isPeeled
                && (drawingChanged || lastInkCanvasLayout == nil || inkCanvasView.bounds.width <= 1 || inkCanvasView.bounds.height <= 1)
            if frame != targetFrame || needsCanvasLayout {
                UIView.performWithoutAnimation {
                    if frame != targetFrame {
                        frame = targetFrame
                    }
                    setNeedsLayout()
                    layoutIfNeeded()
                }
            }
        }

        applyModelAppearance(animatedPeel: false)
        if styleChanged {
            colorButton.menu = makePaperStyleMenu()
        }
        syncDrawingFromModel(force: drawingChanged, forceTileRebuild: drawingChanged)
        if drawingChanged && !newNote.isPeeled && bodyScrollView.isScrollEnabled {
            bodyScrollView.flashScrollIndicators()
        }
    }

    func updateScreenFrameOnly(_ unpeeledScreenFrame: CGRect, scale: CGFloat) {
        guard !isInteractingFrame && !isAnimatingPeel else { return }
        let nextScale = max(scale, 0.1)
        let scaleChanged = abs(nextScale - displayScale) > 0.0005
        displayScale = nextScale
        let target = resolvedDisplayFrame(fromUnpeeledScreenFrame: unpeeledScreenFrame, isPeeled: annotation.isPeeled)
        let sizeChanged = abs(target.width - frame.width) > 0.01 || abs(target.height - frame.height) > 0.01
        if sizeChanged || scaleChanged {
            if scaleChanged {
                paperSurfaceView.displayScale = nextScale
                peelCurlView.displayScale = nextScale
            }
            frame = target
            setNeedsLayout()
        } else if abs(target.origin.x - frame.origin.x) > 0.005 || abs(target.origin.y - frame.origin.y) > 0.005 {
            // 纯滚动平移仅更新 origin，避免 120Hz 滚动期间每帧重排 live PKCanvasView
            frame.origin = target.origin
        }
    }

    func resolvedDisplayFrame(fromUnpeeledScreenFrame fullFrame: CGRect, isPeeled: Bool) -> CGRect {
        let minW = StickyNoteAnnotation.minSize.width * min(displayScale, 1.0)
        let width = max(fullFrame.width, minW)
        if isPeeled {
            let stripH = Self.resolvedPeeledStripHeight(scale: displayScale)
            return CGRect(x: fullFrame.minX, y: fullFrame.minY, width: width, height: stripH)
        }
        let minH = StickyNoteAnnotation.minSize.height * min(displayScale, 1.0)
        return CGRect(x: fullFrame.minX, y: fullFrame.minY, width: width, height: max(fullFrame.height, minH))
    }

    private func endTitleEditingIfNeeded() {
        if titleField.isFirstResponder {
            titleField.resignFirstResponder()
        }
        titleField.isUserInteractionEnabled = false
    }

    private func animatePeelTransition(to peeled: Bool, targetFrame: CGRect) {
        endTitleEditingIfNeeded()
        if peeled {
            setTypingMode(false, commit: true)
        }
        isAnimatingPeel = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        if !peeled {
            expandedContainer.isHidden = false
            expandedContainer.alpha = 0.0
            // 先按目标完整展开尺寸完成内部布局（使 inkCanvasView 具备真实非零 bounds），再启动弹簧翻折过渡
            UIView.performWithoutAnimation {
                self.frame = targetFrame
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
            bodyContainerView.transform = CGAffineTransform(scaleX: 1.0, y: 0.25)
        } else {
            peeledStripView.isHidden = false
            peeledStripView.alpha = 0.0
        }

        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.82,
            initialSpringVelocity: 0.55,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            if peeled {
                self.frame = targetFrame
                self.layoutIfNeeded()
                self.bodyContainerView.transform = CGAffineTransform(scaleX: 1.0, y: 0.18)
                self.expandedContainer.alpha = 0.0
                self.peeledStripView.alpha = 1.0
                self.layer.shadowOpacity = 0.09
                self.layer.shadowRadius = 6
                self.layer.shadowOffset = CGSize(width: 0, height: 2)
            } else {
                self.bodyContainerView.transform = .identity
                self.expandedContainer.alpha = 1.0
                self.peeledStripView.alpha = 0.0
                self.layer.shadowOpacity = 0.14
                self.layer.shadowRadius = 11
                self.layer.shadowOffset = CGSize(width: 0, height: 4)
            }
        } completion: { _ in
            self.isAnimatingPeel = false
            self.bodyContainerView.transform = .identity
            self.expandedContainer.isHidden = peeled
            self.peeledStripView.isHidden = !peeled
            self.peelCurlView.liftProgress = 0
            if !peeled && (self.hasPendingDrawingSync || !self.annotation.drawingData.isEmpty) {
                self.syncDrawingFromModel(force: true, forceTileRebuild: true)
            }
        }
    }

    private func applyModelAppearance(animatedPeel: Bool) {
        let style = annotation.style
        let accent = style.inkAccentColor.uiColor

        paperSurfaceView.style = style
        paperSurfaceView.displayScale = displayScale
        peelCurlView.style = style
        peelCurlView.displayScale = displayScale
        resizeHandleView.accentColor = accent

        gripImageView.tintColor = accent.withAlphaComponent(0.62)
        titleField.textColor = accent
        titleField.attributedPlaceholder = NSAttributedString(
            string: annotation.author == .skydive ? "Skydive 便签" : "便签",
            attributes: [.foregroundColor: accent.withAlphaComponent(0.48)]
        )
        if !titleField.isFirstResponder {
            titleField.text = annotation.title
            titleField.isUserInteractionEnabled = false
        }

        authorBadgeLabel.isHidden = (annotation.author != .skydive)
        authorBadgeLabel.textColor = accent
        authorBadgeLabel.backgroundColor = style.paperColor.uiColor.withAlphaComponent(0.65)
        authorBadgeLabel.layer.borderColor = style.borderColor.uiColor.cgColor

        typeToggleButton.tintColor = isTypingMode ? UIColor.white : accent
        typeToggleButton.backgroundColor = isTypingMode ? accent.withAlphaComponent(0.85) : .clear

        colorSwatchView.backgroundColor = style.paperColor.uiColor
        colorSwatchView.layer.borderColor = accent.withAlphaComponent(0.65).cgColor
        peelButton.tintColor = accent
        deleteButton.tintColor = accent.withAlphaComponent(0.72)

        if !typedTextView.isFirstResponder && typedTextView.text != annotation.typedText {
            typedTextView.text = annotation.typedText
        }

        peeledStripView.backgroundColor = style.headerTapeColor.uiColor.withAlphaComponent(0.86)
        peeledStripView.layer.borderColor = style.borderColor.uiColor.withAlphaComponent(0.92).cgColor
        peeledAccentBar.backgroundColor = accent.withAlphaComponent(0.75)
        peeledTitleLabel.textColor = accent
        peeledTitleLabel.text = annotation.displayTitle
        peeledStatusPill.textColor = accent.withAlphaComponent(0.82)
        peeledStatusPill.text = annotation.drawingData.isEmpty ? "盖回" : "含手写 · 盖回"
        peeledUnpeelButton.tintColor = accent

        if !isAnimatingPeel {
            expandedContainer.isHidden = annotation.isPeeled
            expandedContainer.alpha = annotation.isPeeled ? 0 : 1
            peeledStripView.isHidden = !annotation.isPeeled
            peeledStripView.alpha = annotation.isPeeled ? 1 : 0
            layer.shadowOpacity = annotation.isPeeled ? 0.09 : 0.14
            layer.shadowRadius = annotation.isPeeled ? 6 : 11
            layer.shadowOffset = CGSize(width: 0, height: annotation.isPeeled ? 2 : 4)
        }
    }

    func applyTool(_ tool: PKTool, drawingPolicy: PKCanvasViewDrawingPolicy, allowInkInput: Bool) {
        let wasLasso = lastAppliedTool is PKLassoTool
        let isLasso = tool is PKLassoTool
        lastAppliedTool = tool
        lastDrawingPolicy = drawingPolicy
        allowsInkInput = allowInkInput
        inkCanvasView.tool = tool
        inkCanvasView.drawingPolicy = drawingPolicy
        inkCanvasView.panGestureRecognizer.isEnabled = false
        inkCanvasView.isUserInteractionEnabled = allowInkInput && !isTypingMode && !annotation.isPeeled
        if wasLasso && !isLasso && !isUserActivelyDrawing {
            setLiveInkCanvasVisible(false)
        }
    }

    private func setLiveInkCanvasVisible(_ visible: Bool) {
        guard isLiveInkCanvasVisible != visible else { return }
        isLiveInkCanvasVisible = visible
        CATransaction.withoutActions {
            if visible {
                inkCanvasView.layer.mask = nil
                inkDisplayView.isHidden = true
            } else {
                inkDisplayView.isHidden = false
                inkCanvasView.layer.mask = hiddenInkMaskLayer
            }
        }
    }

    @objc private func handleInkCanvasDrawingGesture(_ recognizer: UIGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            veilLiveCanvasWorkItem?.cancel()
            veilLiveCanvasWorkItem = nil
            setLiveInkCanvasVisible(true)
        case .ended, .cancelled, .failed:
            if inkCanvasView.tool is PKLassoTool {
                // 套索选区蚂蚁线由原生 PKCanvasView 持续绘制，直至切回普通工具或模型刷新
                return
            }
            veilLiveCanvasWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.isUserActivelyDrawing, !(self.inkCanvasView.tool is PKLassoTool) else { return }
                let latest = PKDrawing(strokes: self.inkCanvasView.drawing.strokes)
                self.currentDecodedDrawing = latest
                self.inkDisplayView.update(drawing: latest, scale: self.displayScale)
                self.setLiveInkCanvasVisible(false)
            }
            veilLiveCanvasWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        default:
            break
        }
    }

    private func syncDrawingFromModel(force: Bool, forceTileRebuild: Bool = false) {
        if !force && !hasPendingDrawingSync && annotation.drawingData == lastSyncedDrawingData {
            return
        }
        let decoded = Self.decodeDrawing(from: annotation.drawingData)
        currentDecodedDrawing = decoded

        // 1. 始终第一时间刷新 UnifiedInkRenderer 确定性矢量展示层（0 瓦片空白风险）
        inkDisplayView.update(drawing: decoded, scale: displayScale)
        if !isUserActivelyDrawing && !(inkCanvasView.tool is PKLassoTool) {
            setLiveInkCanvasVisible(false)
        }

        // 2. 避免在 PKCanvasView bounds 仍为 .zero 时提前写入并锁死 lastSyncedDrawingData，防止原生手写/擦除层失步
        if inkCanvasView.bounds.width <= 1 || inkCanvasView.bounds.height <= 1 {
            if annotation.drawingData.isEmpty {
                isApplyingModelDrawing = true
                inkCanvasView.drawing = PKDrawing()
                isApplyingModelDrawing = false
                lastSyncedDrawingData = Data()
                hasPendingDrawingSync = false
            } else {
                hasPendingDrawingSync = true
            }
            return
        }
        isApplyingModelDrawing = true
        if forceTileRebuild && !decoded.strokes.isEmpty {
            inkCanvasView.drawing = PKDrawing()
        }
        inkCanvasView.drawing = decoded
        inkCanvasView.setNeedsDisplay()
        isApplyingModelDrawing = false
        lastSyncedDrawingData = annotation.drawingData
        hasPendingDrawingSync = false
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 8, h > 8 else { return }

        // 揭开态胶条布局（>= 36pt 高）
        let stripH = min(h, Self.resolvedPeeledStripHeight(scale: displayScale))
        peeledStripView.frame = CGRect(x: 0, y: 0, width: w, height: stripH)
        peeledAccentBar.frame = CGRect(x: 8, y: 8, width: 3.5, height: max(8, stripH - 16))
        let unpeelBtnSize: CGFloat = 22
        peeledUnpeelButton.frame = CGRect(x: w - unpeelBtnSize - 8, y: (stripH - unpeelBtnSize) * 0.5, width: unpeelBtnSize, height: unpeelBtnSize)
        let statusW: CGFloat = annotation.drawingData.isEmpty ? 32 : 78
        peeledStatusPill.frame = CGRect(x: peeledUnpeelButton.frame.minX - statusW - 2, y: 0, width: statusW, height: stripH)
        peeledTitleLabel.frame = CGRect(
            x: peeledAccentBar.frame.maxX + 7,
            y: 0,
            width: max(20, peeledStatusPill.frame.minX - peeledAccentBar.frame.maxX - 12),
            height: stripH
        )

        // 展开态布局（顶栏 100% 宽 × 34–38pt 视觉高，叠加顶边外扩后触控热区始终 >= 36pt 且绝不遮挡纸面）
        expandedContainer.frame = bounds
        let headerH = Self.resolvedHeaderHeight(forCardHeight: h, scale: displayScale)
        let curlSize = min(max(22, 28 * displayScale), min(w * 0.25, h * 0.25))
        paperSurfaceView.headerHeightPx = headerH
        paperSurfaceView.curlSizePx = curlSize
        paperSurfaceView.frame = bounds

        headerBar.frame = CGRect(x: 0, y: 0, width: w, height: headerH)
        let btnW: CGFloat = w < 220 ? 23 : min(26, max(24, headerH - 10))
        let btnH: CGFloat = min(32, max(26, headerH - 2))
        let btnY = (headerH - btnH) * 0.5
        let btnSpacing: CGFloat = w < 220 ? 1 : 2
        deleteButton.frame = CGRect(x: w - btnW - 4, y: btnY, width: btnW, height: btnH)
        peelButton.frame = CGRect(x: deleteButton.frame.minX - btnW - btnSpacing, y: btnY, width: btnW, height: btnH)
        colorButton.frame = CGRect(x: peelButton.frame.minX - btnW - btnSpacing, y: btnY, width: btnW, height: btnH)
        let dotSize: CGFloat = 14
        colorSwatchView.frame = CGRect(
            x: (btnW - dotSize) * 0.5,
            y: (btnH - dotSize) * 0.5,
            width: dotSize,
            height: dotSize
        )
        typeToggleButton.frame = CGRect(x: colorButton.frame.minX - btnW - btnSpacing, y: btnY, width: btnW, height: btnH)

        gripImageView.frame = CGRect(x: 7, y: (headerH - 18) * 0.5, width: 14, height: 18)

        let titleStartX = gripImageView.frame.maxX + 5
        let availableLeftOfButtons = typeToggleButton.frame.minX - titleStartX - 4
        let showBadge = (annotation.author == .skydive) && availableLeftOfButtons >= 92
        authorBadgeLabel.isHidden = !showBadge
        let badgeW: CGFloat = showBadge ? 44 : 0
        let badgeGap: CGFloat = showBadge ? 5 : 0
        if showBadge {
            authorBadgeLabel.frame = CGRect(
                x: typeToggleButton.frame.minX - badgeW - 4,
                y: (headerH - 16) * 0.5,
                width: badgeW,
                height: 16
            )
        }
        let titleEndX = typeToggleButton.frame.minX - badgeW - badgeGap - 4
        titleField.frame = CGRect(x: titleStartX, y: 2, width: max(20, titleEndX - titleStartX), height: max(20, headerH - 4))

        let bodyRect = CGRect(x: 0, y: headerH, width: w, height: max(1, h - headerH))
        bodyContainerView.frame = bodyRect
        bodyScrollView.frame = bodyContainerView.bounds

        // 按真实手写笔迹底边与便签可视区自动计算内部可滚动逻辑高度（底部预留 36pt 防右下角折角遮挡末行）
        let writable = annotation.writableSize
        let uniformScale = max(displayScale, 0.1)
        let visibleBodyLogicalW = bodyRect.width / uniformScale
        let visibleBodyLogicalH = bodyRect.height / uniformScale
        let inkBounds = currentDecodedDrawing.bounds
        let inkRequiredH: CGFloat = (!inkBounds.isNull && !inkBounds.isEmpty) ? (inkBounds.maxY + 36.0) : 0
        let canvasLogicalW = max(writable.width, visibleBodyLogicalW)
        let canvasLogicalH = min(
            Self.maxScrollableContentLogicalHeight,
            max(visibleBodyLogicalH, max(writable.height, inkRequiredH))
        )
        // 横向严格锁定等于 bodyRect.width，彻底杜绝垂直滚动期间意外横向漂移把每行首字推到左边界外
        let scaledContentSize = CGSize(
            width: bodyRect.width,
            height: max(bodyRect.height, canvasLogicalH * uniformScale)
        )

        if bodyScrollView.contentSize != scaledContentSize {
            bodyScrollView.contentSize = scaledContentSize
        }
        let shouldScrollInternally = !isTypingMode && !annotation.isPeeled && (scaledContentSize.height > bodyRect.height + 2.0)
        if bodyScrollView.isScrollEnabled != shouldScrollInternally {
            bodyScrollView.isScrollEnabled = shouldScrollInternally
            if !shouldScrollInternally && bodyScrollView.contentOffset != .zero {
                bodyScrollView.contentOffset = .zero
            }
        }
        if abs(bodyScrollView.contentOffset.x) > 0.1 {
            bodyScrollView.contentOffset.x = 0
        }
        bodyContentView.frame = CGRect(origin: .zero, size: scaledContentSize)
        typedTextView.frame = isTypingMode ? bodyContainerView.bounds : bodyContentView.bounds
        if inkDisplayView.frame != bodyContentView.bounds {
            inkDisplayView.frame = bodyContentView.bounds
        }

        // 使用苹果原生 zoomScale（不再对 PKCanvasView 强加 CGAffineTransform 或改写 contentScaleFactor），彻底避免 iPadOS PencilKit 瓦片空白
        let prevCanvasLayout = lastInkCanvasLayout
        let needsInkCanvasRelayout: Bool = {
            guard let prev = prevCanvasLayout else { return true }
            return abs(prev.width - canvasLogicalW) > 0.25
                || abs(prev.height - canvasLogicalH) > 0.25
                || abs(prev.scale - uniformScale) > 0.0005
        }()
        if needsInkCanvasRelayout {
            let initializedOrGrew: Bool = {
                guard let prev = prevCanvasLayout else { return true }
                return canvasLogicalW > prev.width + 0.5 || canvasLogicalH > prev.height + 0.5
            }()
            lastInkCanvasLayout = (width: canvasLogicalW, height: canvasLogicalH, scale: uniformScale)
            CATransaction.withoutActions {
                if inkCanvasView.transform != .identity {
                    inkCanvasView.transform = .identity
                }
                if abs(inkCanvasView.zoomScale - uniformScale) > 0.0005
                    || abs(inkCanvasView.minimumZoomScale - uniformScale) > 0.0005
                    || abs(inkCanvasView.maximumZoomScale - uniformScale) > 0.0005 {
                    inkCanvasView.minimumZoomScale = min(inkCanvasView.minimumZoomScale, uniformScale)
                    inkCanvasView.maximumZoomScale = max(inkCanvasView.maximumZoomScale, uniformScale)
                    inkCanvasView.zoomScale = uniformScale
                    inkCanvasView.minimumZoomScale = uniformScale
                    inkCanvasView.maximumZoomScale = uniformScale
                }
                let canvasFrame = CGRect(origin: .zero, size: scaledContentSize)
                if inkCanvasView.frame != canvasFrame {
                    inkCanvasView.frame = canvasFrame
                }
                if inkCanvasView.contentSize != scaledContentSize {
                    inkCanvasView.contentSize = scaledContentSize
                }
                if inkCanvasView.contentOffset != .zero {
                    inkCanvasView.contentOffset = .zero
                }
            }
            inkDisplayView.update(drawing: currentDecodedDrawing, scale: uniformScale)
            if !annotation.isPeeled && !isUserActivelyDrawing && (hasPendingDrawingSync || (initializedOrGrew && !annotation.drawingData.isEmpty)) {
                syncDrawingFromModel(force: true, forceTileRebuild: true)
            }
        } else if hasPendingDrawingSync && !annotation.isPeeled && !isUserActivelyDrawing {
            syncDrawingFromModel(force: true, forceTileRebuild: true)
        }

        // 右下角卷边折角（扩大触控热区至 38×38pt）
        let curlHit = max(36, curlSize + 8)
        peelCurlView.frame = CGRect(x: w - curlHit, y: h - curlHit, width: curlHit, height: curlHit)

        // 左下角缩放手柄（34×34pt 触控热区）
        let resizeHit: CGFloat = 34
        resizeHandleView.frame = CGRect(x: 0, y: h - resizeHit, width: resizeHit, height: resizeHit)
    }

    // MARK: - 交互动作

    private func setTypingMode(_ typing: Bool, commit: Bool) {
        guard isTypingMode != typing else { return }
        if typing {
            endTitleEditingIfNeeded()
        }
        isTypingMode = typing
        typedTextView.isEditable = typing
        typedTextView.isSelectable = typing
        typedTextView.isUserInteractionEnabled = typing
        typedTextView.isScrollEnabled = typing
        inkCanvasView.isUserInteractionEnabled = allowsInkInput && !typing && !annotation.isPeeled
        setNeedsLayout()
        applyModelAppearance(animatedPeel: false)
        if typing {
            onBringToFront?(annotation.id)
            typedTextView.becomeFirstResponder()
        } else {
            if typedTextView.isFirstResponder {
                typedTextView.resignFirstResponder()
            }
            if commit {
                commitTypedTextIfChanged()
            }
        }
    }

    @objc private func handleHeaderTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !annotation.isPeeled, !isInteractingFrame else { return }
        onBringToFront?(annotation.id)
        let pt = recognizer.location(in: headerBar)
        // 仅在点击标题区（且未命中功能按钮）时开启标题编辑，按住拖动绝不误弹键盘
        for button in headerActionButtons where button.frame.contains(pt) {
            return
        }
        if titleField.frame.insetBy(dx: -4, dy: -4).contains(pt) {
            titleField.isUserInteractionEnabled = true
            if !titleField.becomeFirstResponder() {
                titleField.isUserInteractionEnabled = false
            }
        }
    }

    @objc private func handleToggleTypingMode() {
        UISelectionFeedbackGenerator().selectionChanged()
        setTypingMode(!isTypingMode, commit: true)
    }

    @objc private func handleCyclePaperStyle() {
        selectPaperStyle(annotation.style.nextStyle)
    }

    private func selectPaperStyle(_ next: StickyNotePaperStyle) {
        guard annotation.style != next else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        annotation.style = next
        annotation.updatedAt = Date()
        colorButton.menu = makePaperStyleMenu()
        applyModelAppearance(animatedPeel: false)
        onAnnotationChanged?(annotation, "更换便签颜色")
    }

    @objc private func handlePeelButtonTap() {
        endTitleEditingIfNeeded()
        onBringToFront?(annotation.id)
        onTogglePeel?(annotation.id)
    }

    @objc private func handleDeleteTap() {
        endTitleEditingIfNeeded()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onDelete?(annotation.id)
    }

    private func setDraggingElevation(_ elevated: Bool) {
        if elevated {
            layer.shadowOpacity = annotation.isPeeled ? 0.16 : 0.22
            layer.shadowRadius = annotation.isPeeled ? 10 : 15
            layer.shadowOffset = CGSize(width: 0, height: annotation.isPeeled ? 4 : 7)
        } else {
            layer.shadowOpacity = annotation.isPeeled ? 0.09 : 0.14
            layer.shadowRadius = annotation.isPeeled ? 6 : 11
            layer.shadowOffset = CGSize(width: 0, height: annotation.isPeeled ? 2 : 4)
        }
    }

    @objc private func handleDragPan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        switch recognizer.state {
        case .began:
            endTitleEditingIfNeeded()
            isInteractingFrame = true
            onBringToFront?(annotation.id)
            setDraggingElevation(true)
        case .changed:
            let delta = recognizer.translation(in: parent)
            recognizer.setTranslation(.zero, in: parent)
            frame.origin.x += delta.x
            frame.origin.y += delta.y
        case .ended, .cancelled:
            isInteractingFrame = false
            setDraggingElevation(false)
            // 揭开态移动时保持完整展开尺寸，仅更新锚点 origin
            let committedFrame: CGRect
            if annotation.isPeeled {
                let fullW = annotation.rect.width * displayScale
                let fullH = annotation.rect.height * displayScale
                committedFrame = CGRect(x: frame.minX, y: frame.minY, width: fullW, height: fullH)
            } else {
                committedFrame = frame
            }
            onCommittedScreenFrame?(annotation.id, committedFrame, "移动便签")
        default:
            break
        }
    }

    @objc private func handleResizePan(_ recognizer: UIPanGestureRecognizer) {
        guard let parent = superview, !annotation.isPeeled else { return }
        let minW = StickyNoteAnnotation.minSize.width * displayScale
        let maxW = StickyNoteAnnotation.maxWidth * displayScale
        let minH = StickyNoteAnnotation.minSize.height * displayScale
        let maxH = StickyNoteAnnotation.maxHeight * displayScale
        switch recognizer.state {
        case .began:
            endTitleEditingIfNeeded()
            isInteractingFrame = true
            onBringToFront?(annotation.id)
        case .changed:
            let delta = recognizer.translation(in: parent)
            recognizer.setTranslation(.zero, in: parent)
            // 左下角手柄：向左拉展宽（右缘锚定），向下拉增高（顶缘锚定）
            let proposedW = frame.width - delta.x
            let clampedW = min(max(proposedW, minW), maxW)
            let actualDx = frame.width - clampedW
            let clampedH = min(max(frame.height + delta.y, minH), maxH)
            frame = CGRect(x: frame.minX + actualDx, y: frame.minY, width: clampedW, height: clampedH)
            setNeedsLayout()
        case .ended, .cancelled:
            isInteractingFrame = false
            onCommittedScreenFrame?(annotation.id, frame, "调整便签尺寸")
        default:
            break
        }
    }

    @objc private func handleCurlSwipePan(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: self)
        let pullDistance = max(0, (-translation.x * 0.65) + (-translation.y * 0.75))
        switch recognizer.state {
        case .began:
            endTitleEditingIfNeeded()
            onBringToFront?(annotation.id)
        case .changed:
            peelCurlView.liftProgress = min(max(pullDistance / 56.0, 0), 1.0)
        case .ended:
            if pullDistance >= 22.0 {
                peelCurlView.liftProgress = 0
                onTogglePeel?(annotation.id)
            } else {
                UIView.animate(withDuration: 0.18) {
                    self.peelCurlView.liftProgress = 0
                }
            }
        case .cancelled, .failed:
            peelCurlView.liftProgress = 0
        default:
            break
        }
    }

    // MARK: - PKCanvasViewDelegate（便签局部手写笔迹绑定持久化）

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingModelDrawing else { return }
        let snapshotDrawing = PKDrawing(strokes: canvasView.drawing.strokes)
        let data = snapshotDrawing.dataRepresentation()
        guard data != lastSyncedDrawingData else { return }
        lastSyncedDrawingData = data
        currentDecodedDrawing = snapshotDrawing
        hasPendingDrawingSync = false
        inkDisplayView.update(drawing: snapshotDrawing, scale: displayScale)
        annotation.drawingData = data
        annotation.updatedAt = Date()
        setNeedsLayout()
        onAnnotationChanged?(annotation, "便签手写")
    }

    // MARK: - UITextViewDelegate / UITextFieldDelegate

    func textViewDidEndEditing(_ textView: UITextView) {
        commitTypedTextIfChanged()
        setTypingMode(false, commit: false)
    }

    private func commitTypedTextIfChanged() {
        let next = typedTextView.text ?? ""
        guard next != annotation.typedText else { return }
        annotation.typedText = next
        annotation.updatedAt = Date()
        onAnnotationChanged?(annotation, "编辑便签文字")
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        committedTitleBeforeEdit = annotation.title
        onBringToFront?(annotation.id)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        titleField.isUserInteractionEnabled = false
        let trimmed = textField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard normalized != committedTitleBeforeEdit else { return }
        annotation.title = normalized
        annotation.updatedAt = Date()
        applyModelAppearance(animatedPeel: false)
        onAnnotationChanged?(annotation, "修改便签标题")
    }

    // MARK: - UIGestureRecognizerDelegate

    private func isTouchOnHeaderActionButton(_ touch: UITouch) -> Bool {
        guard let hit = touch.view else { return false }
        return headerActionButtons.contains { hit === $0 || hit.isDescendant(of: $0) }
    }

    private func isOwnDragGesture(_ recognizer: UIGestureRecognizer) -> Bool {
        ownDragGestures.contains { $0 === recognizer }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === headerPanGesture || gestureRecognizer === headerTitleTapGesture {
            // 仅礼让右侧明确的功能按钮（打字/换色/揭开/删除）与正在输入焦点中的标题输入框；
            // 其余整条顶栏（左侧抓手、中间标题文字、标题空白区、Skydive 徽章）100% 接收拖动！
            if isTouchOnHeaderActionButton(touch) {
                return false
            }
            if titleField.isFirstResponder,
               let hit = touch.view,
               hit === titleField || hit.isDescendant(of: titleField) {
                return false
            }
            return true
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === headerPanGesture || gestureRecognizer === headerTitleTapGesture {
            return !annotation.isPeeled && !isAnimatingPeel
        }
        if gestureRecognizer === peeledPanGesture || gestureRecognizer === peeledTapGesture {
            return annotation.isPeeled && !isAnimatingPeel
        }
        if gestureRecognizer === resizePanGesture || gestureRecognizer === curlSwipePanGesture || gestureRecognizer === curlTapGesture {
            return !annotation.isPeeled && !isAnimatingPeel
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 便签拖移/缩放/卷边绝不与外层 UIScrollView（PageStack / WKWebView）并发滚动
        return false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard isOwnDragGesture(gestureRecognizer) else { return false }
        if let otherView = otherGestureRecognizer.view,
           otherView is UIScrollView,
           !otherView.isDescendant(of: self),
           otherGestureRecognizer is UIPanGestureRecognizer {
            return true
        }
        return false
    }
}

// MARK: - Layer 2: NotabilityOverlayView（核心穿透覆层 + 全部交互标注引擎）

/// Layer 2 覆层视图：
/// - 严格覆写 `hitTest(_:with:)`：仅命中可点击胶带条、已选套索控制框/手柄、文本框、直尺本体时拦截；其余全部区域返回 `nil` 让手指 100% 穿透至 `WKWebView`！
/// - 承载 120Hz 实时预测笔迹预览、Draw & Hold 图形吸附、部分/整笔擦除、套索选择/拖动/缩放/变色/复制/删除、记忆胶带、激光笔、角度直尺与 Apple Pencil Pro 悬停预览。
final class NotabilityOverlayView: UIView {
    var scrollLayout = CoursewareScrollLayout()

    // MARK: 外部回调接口（供 HTMLCoursewareViewController 接入持久化、AI 调度与外接投屏）

    var onDrawingCommitted: ((PKDrawing, _ actionName: String) -> Void)?
    /// 套索移动/缩放/旋转/复制或图形控制点拖拽提交回调（附带需重算滚动分栏锚点的笔迹索引集合）。
    var onDrawingCommittedWithReanchor: ((PKDrawing, _ actionName: String, _ reanchorIndices: Set<Int>) -> Void)?
    /// 实时变换预览期间的临时免裁剪笔迹集合回调（传空数组结束免裁切，防止被旧分栏 clipRect 截断）。
    var onTransformPreviewStrokesChanged: (([PKStroke]) -> Void)?
    /// 单笔抬笔增量提交回调（供 `UnifiedInkCanvasView` 同帧 `CATransaction` 增量落盘，实现 0ms 零闪零变淡交接）。
    var onIncrementalStrokesCommitted: ((_ newStrokes: [PKStroke], _ fullDrawing: PKDrawing, _ actionName: String) -> Void)?
    var onWritingBeganForProjection: ((LiveStrokePreviewView) -> Void)?
    var onStrokeCompletedForAI: ((_ screenPoints: [CGPoint], _ viewportBounds: CGRect, _ inkColor: UIColor) -> Void)?
    var onStrokeBeganForAI: (() -> Void)?
    var onShapeSnappedHaptic: ((CGPoint) -> Void)?
    var onAngleAlignedHaptic: ((CGPoint) -> Void)?
    var onTapeCreated: ((TapeAnnotation) -> Void)?
    var onTapeToggled: ((UUID) -> Void)?
    var onTapeDeleted: ((UUID) -> Void)?
    var onTextBoxChanged: ((TextAnnotation) -> Void)?
    var onTextBoxDeleted: ((UUID) -> Void)?
    var onTextBoxCreated: ((TextAnnotation) -> Void)?
    var onStickyNoteCreated: ((StickyNoteAnnotation) -> Void)?
    var onStickyNoteChanged: ((StickyNoteAnnotation, _ actionName: String) -> Void)?
    var onStickyNotePeeledToggled: ((UUID) -> Void)?
    var onStickyNoteDeleted: ((UUID) -> Void)?
    var onStickyNoteBroughtToFront: ((UUID) -> Void)?
    var onLassoSelectionChanged: ((CanvasLassoSelectionSnapshot?) -> Void)?
    var onLaserEvent: ((LaserEvent, CGPoint?, LaserSettings) -> Void)?
    /// 供 Skydive 实时语音看屏融合引擎读取的只读激光轨迹回调（不干扰原有激光显示与投屏）。
    var onLaserTrajectoryForLiveAI: ((_ points: [CGPoint], _ viewportBounds: CGRect, _ isEnded: Bool) -> Void)?
    var onRulerAngleChanged: ((Double) -> Void)?
    var onRulerExactAngleInputRequested: ((Double) -> Void)?
    var onImageMoveDelta: ((UUID, CGSize, HTMLCanvasImageTransformPhase) -> Void)?
    var onImageResizeRect: ((UUID, CGRect, HTMLCanvasImageTransformPhase) -> Void)?
    var onImageRotateAngle: ((UUID, CGFloat, HTMLCanvasImageTransformPhase) -> Void)?
    var onImageCropRectChanged: ((UUID, CGRect) -> Void)?
    var onImageSelectionHitTest: ((CGPoint) -> UUID?)?
    var onImageTapped: ((UUID?) -> Void)?

    private var liveLaserStrokePoints: [CGPoint] = []
    private var lastLiveLaserNotifyTime: CFTimeInterval = 0

    // MARK: 当前工具与锚定变换状态

    var activeTool: CanvasToolKind = .pen {
        willSet {
            // 第二只手在投屏书写中切换工具时，先用原笔刷完成本笔，避免后续事件被派给新工具。
            if newValue != activeTool, livePreviewView.projection != nil,
               isPencilCurrentlyTouching, let last = strokeSession.activeStrokeSamples.last {
                handlePencilEvent(.init(phase: .ended, coalescedSamples: [], predictedSamples: [], primarySample: last))
            }
        }
        didSet {
            if oldValue != activeTool { shapeControls.dismiss() }
            hoverPreviewView.activeTool = activeTool
            if activeTool != .lasso {
                clearLassoSelection()
            }
            if activeTool != .laser {
                laserOverlayView.clear()
            }
            syncStickyNoteTools()
        }
    }

    var brush: CanvasBrushConfiguration = CanvasBrushConfiguration() {
        didSet {
            livePreviewView.activeBrush = brush
            hoverPreviewView.activeBrush = brush
            syncStickyNoteTools()
        }
    }

    /// Apple Pencil 压感灵敏度曲线（与设置页 `inkbridge.ui.pressureCurve.v1` 实时同步）。
    var pressureCurve: CanvasPressureCurve = .standard {
        didSet {
            livePreviewView.pressureCurve = pressureCurve
        }
    }

    /// 笔迹实时稳笔防抖系数（`0.0 ... 1.0`，默认 `0.24`，采用曲率自适应 2D One-Euro 滤波，与最终落笔共用同一批控制点）。
    var inkStabilization: CGFloat = 0.24

    var eraserMode: CanvasEraserMode = .partial {
        didSet { syncStickyNoteTools() }
    }
    var eraserWidth: CGFloat = 14 {
        didSet {
            let r = max(2.0, eraserWidth * 0.5)
            hoverPreviewView.eraserRadius = r
            if !eraserCursorLayer.isHidden {
                updateEraserCursorLayer(at: eraserCursorLayer.position, radius: r, visible: true)
            }
            syncStickyNoteTools()
        }
    }
    var eraserHighlighterOnly: Bool = false

    var tapeStyle: TapeStyle = .classicCream {
        didSet { livePreviewView.activeTapeStyle = tapeStyle }
    }
    var tapeWidth: CGFloat = 32
    var stickyNoteStyle: StickyNotePaperStyle = .warmButter {
        didSet { livePreviewView.activeStickyNoteStyle = stickyNoteStyle }
    }

    /// 套索选择属性模式（自由套索选笔迹 / 方形框选含底图与笔迹）。切换模式时清理旧选区与临时拖拽预览。
    var lassoMode: IBLassoSelectionMode = .freeform {
        didSet {
            guard oldValue != lassoMode else { return }
            clearLassoSelection()
            activeLassoScreenPoints.removeAll(keepingCapacity: true)
            activeLassoRectOriginScreen = nil
            livePreviewView.activeLassoPoints.removeAll(keepingCapacity: true)
            livePreviewView.activeLassoRect = nil
            livePreviewView.setNeedsDisplay()
        }
    }

    var laserSettings: LaserSettings = LaserSettings(
        mode: .trail,
        color: .laserRed,
        dotDiameter: 14,
        trailFadeDurationSeconds: 1.5,
        showOuterHalo: true
    ) {
        didSet {
            laserOverlayView.settings = laserSettings
            hoverPreviewView.laserColor = laserSettings.color.uiColor
        }
    }

    var isRulerVisible: Bool {
        get { !rulerView.isHidden }
        set {
            rulerView.isHidden = !newValue
            if newValue && rulerView.rulerCenter == .zero {
                rulerView.placeCentered(in: bounds)
            }
        }
    }

    /// 由 `InkAnchorEngine` 同步过来的最新双向变换矩阵。
    private(set) var anchorTransform: InkAnchorTransform = InkAnchorTransform(
        contentToScreen: .identity,
        screenToContent: .identity,
        visibleContainerClipRect: .zero,
        isGlobalBlackboard: false
    )

    /// 当前活跃图层（`sceneKey` 或全局悬浮黑板）的权威内容坐标系 `PKDrawing`。
    private(set) var contentDrawing: PKDrawing = PKDrawing()

    /// 当前套索选中的笔迹索引集合。
    private(set) var selectedStrokeIndices: [Int] = []

    /// 方形框选模式下的内容坐标系区域选框（即使框内 0 条笔迹也非空）。
    private(set) var selectedRegionContentRect: CGRect?

    // MARK: 内部子视图

    private let anchoredContentContainer = UIView()
    private let livePreviewView = LiveStrokePreviewView()

    func drawActiveWritingForPresentation(in ctx: CGContext) {
        livePreviewView.drawWriting(in: ctx, includePrediction: false)
    }
    private let eraserCursorLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.white.withAlphaComponent(0.28).cgColor
        layer.strokeColor = UIColor.label.withAlphaComponent(0.65).cgColor
        layer.lineWidth = 1.5
        layer.isHidden = true
        return layer
    }()
    private var lastEraserCursorRadius: CGFloat = -1
    private let laserOverlayView = CanvasLaserOverlayView()
    private let hoverPreviewView = PencilHoverPreviewView()
    private let guideOverlayView = ProjectionAndAIGuideView()
    private let lassoSelectionBoxView = LassoSelectionBoxView()
    private let imageSelectionOverlayView = HTMLCanvasImageSelectionOverlayView()
    let shapeControls = DirectShapeControls()
    let rulerView = InteractiveRulerView()
    private var selectedImageItemID: UUID?
    var isEditingSelectedImage: Bool { imageSelectionOverlayView.isInteracting }
    var isPencilTouchingScreen: Bool { isPencilCurrentlyTouching }

    private var tapeViews: [UUID: TapeStripView] = [:]
    private var textViews: [UUID: TextAnnotationItemView] = [:]
    func stickyNoteCard(for id: UUID) -> StickyNoteCardView? { stickyNoteViews[id] }

    private var stickyNoteViews: [UUID: StickyNoteCardView] = [:]
    private var currentTapes: [TapeAnnotation] = []
    private var currentTextBoxes: [TextAnnotation] = []
    private var currentStickyNotes: [StickyNoteAnnotation] = []

    // MARK: 正在进行中的单笔状态

    private var strokeSession = UnifiedInkStrokeSession()
    private var lastEraserContentPoint: CGPoint?
    /// 橡皮接触期间仅更新预览。已提交的 contentDrawing 保留给取消和一次性撤销。
    private(set) var eraserPreview: PKDrawing?
    private var isPencilCurrentlyTouching: Bool = false
    var isAnyStickyNoteDrawingActive: Bool {
        stickyNoteViews.values.contains { $0.isUserActivelyDrawing }
    }
    /// 供 Skydive 防冲突笔迹提交器判断用户是否正在落笔、擦除或套索交互。
    var isUserActivelyWriting: Bool {
        isPencilCurrentlyTouching || strokeSession.isActive || eraserPreview != nil || isTransformingLasso || isAnyStickyNoteDrawingActive
    }
    private var activeTapeStartScreen: CGPoint?
    private var activeStickyNoteStartScreen: CGPoint?
    private var activeLassoScreenPoints: [CGPoint] = []
    private var activeLassoRectOriginScreen: CGPoint?
    private var activeRulerEdgeSign: CGFloat?

    // 套索缩放预览缓存与脏矩形追踪
    private var lassoPreTransformDrawing: PKDrawing?
    private var lassoPreAdjustRegionContentRect: CGRect?
    private var lastLassoPreviewScreenRect: CGRect = .null
    private var hasActivePreviewUnclip: Bool = false
    private var activeShapeEditIndex: Int?
    var lassoPreview: PKDrawing? { lassoPreTransformDrawing == nil ? nil : contentDrawing }
    var isTransformingLasso: Bool {
        lassoSelectionBoxView.isInteracting
            || lassoPreTransformDrawing != nil
            || lassoPreAdjustRegionContentRect != nil
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true

        // 锚定容器（随 visibleContainerClipRect 裁切，承载胶带与文本框）
        anchoredContentContainer.backgroundColor = .clear
        anchoredContentContainer.isOpaque = false
        addSubview(anchoredContentContainer)

        addSubview(guideOverlayView)
        addSubview(livePreviewView)
        layer.addSublayer(eraserCursorLayer)
        addSubview(lassoSelectionBoxView)
        imageSelectionOverlayView.isHidden = true
        imageSelectionOverlayView.onMoveDelta = { [weak self] delta, phase in
            guard let self, let id = self.selectedImageItemID else { return }
            self.onImageMoveDelta?(id, delta, phase)
        }
        imageSelectionOverlayView.onResizeRect = { [weak self] rect, phase in
            guard let self, let id = self.selectedImageItemID else { return }
            self.onImageResizeRect?(id, rect, phase)
        }
        imageSelectionOverlayView.onRotateAngle = { [weak self] angle, phase in
            guard let self, let id = self.selectedImageItemID else { return }
            self.onImageRotateAngle?(id, angle, phase)
        }
        imageSelectionOverlayView.onCropRectChanged = { [weak self] cropRect in
            guard let self, let id = self.selectedImageItemID else { return }
            self.onImageCropRectChanged?(id, cropRect)
        }
        imageSelectionOverlayView.onAngleAlignedHaptic = { [weak self] pt in
            self?.onAngleAlignedHaptic?(pt)
        }
        addSubview(imageSelectionOverlayView)
        addSubview(shapeControls)
        shapeControls.onPreview = { [weak self] drawing, dirty in
            guard let self else { return }
            if self.shapeControls.preview != nil, let idx = self.shapeControls.selection?.index {
                self.activeShapeEditIndex = idx
                self.setPreviewUnclipped(indices: [idx], in: drawing)
            } else {
                self.activeShapeEditIndex = nil
                self.clearPreviewUnclippedIfNeeded()
            }
            self.dispatchDirtyDrawingPreview(drawing, contentDirtyRect: dirty)
        }
        shapeControls.onCommit = { [weak self] drawing in
            guard let self else { return }
            let editedIndex = self.shapeControls.selection?.index ?? self.activeShapeEditIndex
            self.activeShapeEditIndex = nil
            self.clearPreviewUnclippedIfNeeded()
            self.contentDrawing = drawing
            self.commitDrawing(drawing, actionName: "调整图形", reanchorIndices: editedIndex.map { [$0] })
        }
        shapeControls.onSnap = { [weak self] point in self?.onAngleAlignedHaptic?(point) }
        addSubview(laserOverlayView)
        addSubview(rulerView)
        hoverPreviewView.bounds = CGRect(x: 0, y: 0, width: PencilHoverPreviewView.canvasSize, height: PencilHoverPreviewView.canvasSize)
        addSubview(hoverPreviewView)

        lassoSelectionBoxView.isHidden = true
        lassoSelectionBoxView.onMoveDelta = { [weak self] screenDelta, phase in
            self?.handleLassoMove(screenDelta: screenDelta, phase: phase)
        }
        lassoSelectionBoxView.onScaleFactor = { [weak self] factor, screenAnchor, phase in
            self?.handleLassoTransform(
                scale: factor,
                rotation: 0,
                screenAnchor: screenAnchor,
                phase: phase,
                actionName: "缩放选中笔迹"
            )
        }
        lassoSelectionBoxView.onRotateAngle = { [weak self] radians, screenCenter, phase in
            self?.handleLassoTransform(
                scale: 1.0,
                rotation: radians,
                screenAnchor: screenCenter,
                phase: phase,
                actionName: "旋转选中笔迹"
            )
        }
        lassoSelectionBoxView.onPinchRotate = { [weak self] scale, rotation, screenAnchor, phase in
            let hasRotate = abs(rotation) > 0.001
            let hasScale = abs(scale - 1.0) > 0.005
            let actionName: String
            if hasRotate && hasScale {
                actionName = "缩放并旋转笔迹"
            } else if hasRotate {
                actionName = "旋转选中笔迹"
            } else {
                actionName = "缩放选中笔迹"
            }
            self?.handleLassoTransform(
                scale: scale,
                rotation: rotation,
                screenAnchor: screenAnchor,
                phase: phase,
                actionName: actionName
            )
        }
        lassoSelectionBoxView.onAngleAlignedHaptic = { [weak self] location in
            self?.onAngleAlignedHaptic?(location)
        }
        lassoSelectionBoxView.onRectBoundsChanged = { [weak self] screenRect, phase in
            self?.handleLassoRectAdjusted(screenRect: screenRect, phase: phase)
        }

        rulerView.isHidden = true
        rulerView.onAngleAligned = { [weak self] center, _ in
            self?.onAngleAlignedHaptic?(center)
        }
        rulerView.onAngleChanged = { [weak self] deg in
            self?.onRulerAngleChanged?(deg)
        }
        rulerView.onRequestExactAngleInput = { [weak self] deg in
            self?.onRulerExactAngleInputRequested?(deg)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        anchoredContentContainer.frame = bounds
        shapeControls.frame = bounds
        guideOverlayView.frame = bounds
        livePreviewView.frame = bounds
        laserOverlayView.frame = bounds
        // hoverPreviewView 恒为 220×220pt GPU 跟随视图，严禁扩展为全屏 bounds
        if !rulerView.isHidden && rulerView.rulerCenter == .zero {
            rulerView.placeCentered(in: bounds)
        }
        if !currentTapes.isEmpty || !currentTextBoxes.isEmpty || !currentStickyNotes.isEmpty {
            relayoutAnchoredItems()
        }
        if !selectedStrokeIndices.isEmpty || selectedRegionContentRect != nil {
            updateLassoSelectionBoxFrame()
        }
    }

    // MARK: - 精确穿透 hitTest（仅命中胶带、套索框、文本框、直尺时拦截；其余 100% 穿透至 WKWebView）

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // 1. 直尺本体
        if !rulerView.isHidden {
            let local = convert(point, to: rulerView)
            if let hit = rulerView.hitTest(local, with: event) {
                return hit
            }
        }
        if shapeControls.handle(at: point) != nil { return shapeControls }
        // 2. 已选套索控制框与四角手柄
        if !lassoSelectionBoxView.isHidden {
            let local = convert(point, to: lassoSelectionBoxView)
            if let hit = lassoSelectionBoxView.hitTest(local, with: event) {
                return hit
            }
        }
        // 2b. 已选贴图控制框与四角缩放/底部旋转手柄
        if !imageSelectionOverlayView.isHidden {
            let local = convert(point, to: imageSelectionOverlayView)
            if let hit = imageSelectionOverlayView.hitTest(local, with: event) {
                return hit
            }
        }
        // 3. 文本框、记忆胶带条与可揭开便签（倒序优先命中上层）
        for subview in anchoredContentContainer.subviews.reversed() where !subview.isHidden && subview.alpha > 0.01 {
            let local = convert(point, to: subview)
            if let mask = subview.layer.mask as? CAShapeLayer, mask.path?.contains(local) == false { continue }
            if let hit = subview.hitTest(local, with: event) {
                return hit
            }
        }
        // 与 .tape / .text 保持严格一致的穿透契约：空白处一律返回 nil，让手指 100% 穿透至 WKWebView 滚动/缩放/点按钮；
        // Apple Pencil 落笔由外层 pencilCaptureRecognizer 路由至 handleStickyNotePencilEvent，工具栏/浮层/长按菜单亦可一键贴出便签。
        return nil
    }

    private func shapeClip(for index: Int?) -> CGRect {
        if let index, contentDrawing.strokes.indices.contains(index),
           let clip = scrollLayout.clip(for: contentDrawing.strokes[index]) {
            return clip.applying(anchorTransform.contentToScreen)
        }
        return anchorTransform.visibleContainerClipRect
    }

    /// 判断屏幕坐标是否落在可交互的覆层元素（胶带/文本框/套索/直尺）上，用于决定是否允许空白处长按菜单。
    func isPointOnInteractiveAnnotation(_ point: CGPoint) -> Bool {
        hitTest(point, with: nil) != nil
    }

    /// 当前套索选区快照（与 UI 选框几何、旋转手柄方位完全同步，供宿主 controller 直接读取）。
    private(set) var currentLassoSelectionSnapshot: CanvasLassoSelectionSnapshot?

    /// 判断 Apple Pencil 落点是否应交还给激活中的套索控制框/手柄（含底部/顶部旋转柄）或已有文本框（支持套索笔拖与 `UITextView` Scribble 随手写）。
    func shouldYieldPencilTouchToInteractiveSubview(at point: CGPoint) -> Bool {
        // 激光笔模式下 Apple Pencil 100% 直达顶层激光画布，不被便签/文本框/套索拦截
        if activeTool == .laser { return false }
        if shapeControls.handle(at: point) != nil { return true }
        if !lassoSelectionBoxView.isHidden {
            let local = convert(point, to: lassoSelectionBoxView)
            if LassoSelectionBoxView.expandedHitRect(
                for: lassoSelectionBoxView.bounds,
                handleSide: lassoSelectionBoxView.rotationHandleSide,
                mode: lassoSelectionBoxView.selectionMode
            ).contains(local) {
                return true
            }
        }
        if !imageSelectionOverlayView.isHidden {
            let local = convert(point, to: imageSelectionOverlayView)
            if imageSelectionOverlayView.point(inside: local, with: nil) {
                return true
            }
        }
        for textView in textViews.values where !textView.isHidden && textView.alpha > 0.01 {
            let local = convert(point, to: textView)
            if let mask = textView.layer.mask as? CAShapeLayer, mask.path?.contains(local) == false { continue }
            if textView.bounds.insetBy(dx: -6, dy: -6).contains(local) {
                return true
            }
        }
        // 可揭开便签：除非当前为激光笔演示模式，否则 Apple Pencil 落于便签纸面/顶栏（含顶边外扩热区）/卷边时全部交还给便签自身原生 PKCanvasView 与物理交互控件！
        if activeTool != .laser {
            for noteView in stickyNoteViews.values where !noteView.isHidden && noteView.alpha > 0.01 {
                let local = convert(point, to: noteView)
                if let mask = noteView.layer.mask as? CAShapeLayer, mask.path?.contains(local) == false { continue }
                if noteView.point(inside: local, with: nil) {
                    return true
                }
            }
        }
        return false
    }

    func shapeAt(_ point: CGPoint) -> (index: Int, shape: SnappedShape)? {
        guard activeTool == .pen || activeTool == .highlighter || activeTool == .lasso,
              !isPointOnInteractiveAnnotation(point), lastEraserContentPoint == nil else { return nil }
        let clip = anchorTransform.visibleContainerClipRect
        guard anchorTransform.isGlobalBlackboard || clip.isEmpty || clip.contains(point) else { return nil }
        let t = anchorTransform.contentToScreen
        return ShapeGeometry.hit(at: point.applying(anchorTransform.screenToContent), in: contentDrawing,
                                 tolerance: 13 / max(0.01, hypot(t.a, t.b)), scrollLayout: scrollLayout)
    }

    @discardableResult
    func selectShapeForEditing(at point: CGPoint) -> Bool {
        guard let hit = shapeAt(point) else { return false }
        clearLassoSelection()
        shapeControls.show(index: hit.index, shape: hit.shape, drawing: contentDrawing,
                           toView: anchorTransform.contentToScreen, clip: shapeClip(for: hit.index))
        onShapeSnappedHaptic?(point)
        return true
    }

    // MARK: - 状态同步入口（锚定矩阵 / 图层内容 / 悬停 / 投屏对齐框 / AI 识别框）

    func syncLayerState(
        drawing: PKDrawing,
        tapes: [TapeAnnotation],
        textBoxes: [TextAnnotation],
        stickyNotes: [StickyNoteAnnotation] = [],
        transform: InkAnchorTransform
    ) {
        shapeControls.dismiss(restoring: false)
        activeShapeEditIndex = nil
        clearPreviewUnclippedIfNeeded()
        self.contentDrawing = drawing
        self.currentTapes = tapes
        self.currentTextBoxes = textBoxes
        self.currentStickyNotes = stickyNotes
        self.anchorTransform = transform
        applyAnchorClipMask()
        syncTapeViews()
        syncTextViews()
        syncStickyNoteViews()
        // 方形框选模式：保留区域选框并按最新笔迹刷新框内包含的笔迹索引（允许 0 笔迹）
        if lassoMode == .rectangle, let regionRect = selectedRegionContentRect {
            selectedStrokeIndices = strokeIndices(inContentRect: regionRect)
            updateLassoSelectionBoxFrame()
            return
        }
        // 分栏滚出视口或消失时禁止操作不可见笔迹，也不允许失效的索引指向下一笔。
        if !selectedStrokeIndices.isEmpty {
            let strokes = drawing.strokes
            for i in selectedStrokeIndices {
                guard strokes.indices.contains(i),
                      scrollLayout.clip(for: strokes[i])?.intersects(strokes[i].renderBounds) != false else {
                    clearLassoSelection()
                    return
                }
            }
        }
        updateLassoSelectionBoxFrame()
    }

    var pendingImageCropRect: CGRect {
        imageSelectionOverlayView.pendingSubCropRect
    }

    func resetPendingImageCropRect() {
        imageSelectionOverlayView.resetPendingCrop()
    }

    func syncSelectedImageOverlay(
        id: UUID?,
        screenRect: CGRect?,
        rotation: CGFloat = 0,
        isLocked: Bool = false,
        isCropping: Bool = false,
        cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) {
        selectedImageItemID = id
        guard let id, let screenRect, !screenRect.isNull, !screenRect.isEmpty else {
            imageSelectionOverlayView.isHidden = true
            return
        }
        guard !imageSelectionOverlayView.isInteracting else { return }
        _ = id
        imageSelectionOverlayView.isHidden = false
        imageSelectionOverlayView.configure(
            screenRect: screenRect,
            rotation: rotation,
            isLocked: isLocked,
            isCropping: isCropping,
            cropRect: cropRect
        )
    }

    func updateAnchorTransform(_ transform: InkAnchorTransform) {
        self.anchorTransform = transform
        let zoomScale = max(hypot(transform.contentToScreen.a, transform.contentToScreen.b), 0.1)
        rulerView.pageZoomScale = zoomScale
        shapeControls.update(toView: transform.contentToScreen, clip: shapeClip(for: shapeControls.selection?.index))
        applyAnchorClipMask()
        if !currentTapes.isEmpty || !currentTextBoxes.isEmpty || !currentStickyNotes.isEmpty {
            relayoutAnchoredItems()
        }
        if !selectedStrokeIndices.isEmpty || selectedRegionContentRect != nil {
            updateLassoSelectionBoxFrame()
        }
    }

    func updateHoverState(_ hover: PencilHoverState, enabled: Bool) {
        hoverPreviewView.isHoverPreviewEnabled = enabled
        if isPencilCurrentlyTouching {
            hoverPreviewView.isPencilTouching = true
            hoverPreviewView.hoverState = .inactive
            return
        }
        hoverPreviewView.isPencilTouching = false
        hoverPreviewView.hoverState = hover
    }

    func updateProjectionGuide(layout: ProjectionLayoutResult?, visible: Bool) {
        guideOverlayView.projectionLayout = layout
        guideOverlayView.showProjectionGuide = visible
    }

    func updateAICaptureHighlight(rect: CGRect?, polygon: [CGPoint]?) {
        guideOverlayView.aiCaptureRect = rect
        guideOverlayView.aiHighlightPolygon = polygon
    }

    func resetRulerPosition() {
        rulerView.placeCentered(in: bounds)
    }

    func setRulerAngleDegrees(_ degrees: Double) {
        rulerView.setAngleDegrees(degrees)
    }

    // MARK: - 240Hz Apple Pencil 事件处理（由 PencilCaptureGestureRecognizer 驱动）

    /// 笔尖已经着地才捏住笔杆。原地按住的墨点直接换成橡皮；已写出的线段先正常收笔，
    /// 从下一次落笔开始擦除，避免整笔橡皮沿着刚写好的终点把它反擦掉。
    func transitionInkContactToEraser() -> Bool {
        guard activeTool == .pen || activeTool == .highlighter else { return false }
        guard isPencilCurrentlyTouching else { return true }
        guard let first = strokeSession.activeStrokeSamples.first, let last = strokeSession.activeStrokeSamples.last else { return false }
        let moved = strokeSession.activeStrokeSamples.contains {
            hypot($0.location.x - first.location.x, $0.location.y - first.location.y) >= 5
        }
        if moved {
            handlePencilEvent(.init(phase: .ended, coalescedSamples: [], predictedSamples: [], primarySample: last))
            return false
        }
        handleInkPencilEvent(.init(phase: .cancelled, coalescedSamples: [], predictedSamples: [], primarySample: last))
        handleEraserPencilEvent(.init(phase: .began, coalescedSamples: [last], predictedSamples: [], primarySample: last))
        return true
    }

    func finishTemporaryEraserContact() {
        guard lastEraserContentPoint != nil else { return }
        setPencilTouching(false)
        commitEraserPreview()
    }

    private func setPencilTouching(_ touching: Bool) {
        isPencilCurrentlyTouching = touching
        hoverPreviewView.isPencilTouching = touching
        hoverPreviewView.hoverState = .inactive
    }

    func handlePencilEvent(_ event: PencilCaptureEvent) {
        guard event.phase == .began || isPencilCurrentlyTouching else { return }
        if event.phase == .began {
            cancelEraserPreview()
            shapeControls.dismiss()
        }
        setPencilTouching(event.phase == .began || event.phase == .moved)

        // 普通橡皮仍按原手势收尾，长捏触发的擦除由笔杆松开或笔尖抬起中先到的事件收尾。
        if lastEraserContentPoint != nil && event.phase != .began {
            handleEraserPencilEvent(event)
            return
        }
        switch activeTool {
        case .pen, .highlighter:
            handleInkPencilEvent(event)
        case .eraser:
            handleEraserPencilEvent(event)
        case .lasso:
            handleLassoPencilEvent(event)
        case .tape:
            handleTapePencilEvent(event)
        case .stickyNote:
            handleStickyNotePencilEvent(event)
        case .laser:
            handleLaserPencilEvent(event)
        case .text:
            handleTextPencilEvent(event)
        case .hand:
            break
        }
    }

    /// 处理「画完停顿自动吸附（Draw & Hold）」回调。
    func handleDrawAndHold(at sample: PencilSamplePoint, accumulatedSamples: [PencilSamplePoint], holdSnapMode: PencilHoldSnapMode) {
        guard (activeTool == .pen || activeTool == .highlighter),
              let outcome = strokeSession.applyDrawAndHold(
                at: sample,
                fallbackSamples: accumulatedSamples,
                holdSnapMode: holdSnapMode
              ) else {
            return
        }
        if let alignedPoint = outcome.alignedAnglePoint {
            onAngleAlignedHaptic?(alignedPoint)
        }
        livePreviewView.snappedShapePreview = outcome.shape
        livePreviewView.snappedStartPoint = outcome.startPoint
        livePreviewView.setNeedsDisplay()

        // 触发 Apple 原生 UICanvasFeedbackGenerator.pathCompleted(at:)
        onShapeSnappedHaptic?(sample.location)
    }

    // MARK: 1. 书写 / 荧光笔（曲率自适应稳笔 + 压感速度物理建模 + 尾钩裁剪 + 0.00px 同源落盘）

    private func handleInkPencilEvent(_ event: PencilCaptureEvent) {
        switch event.phase {
        case .began:
            livePreviewView.clearAll()
            onWritingBeganForProjection?(livePreviewView)
            onStrokeBeganForAI?()
            activeRulerEdgeSign = nil

            var adjusted = event.coalescedSamples
            if !rulerView.isHidden, let first = adjusted.first,
               let snapped = rulerView.projectOntoRulerEdgeIfNear(first.location) {
                activeRulerEdgeSign = snapped.edgeSign
                adjusted = projectSamplesOntoRuler(adjusted, lockedEdgeSign: snapped.edgeSign)
            }
            let started = strokeSession.begin(
                samples: adjusted,
                brush: brush,
                pressureCurve: pressureCurve,
                stabilization: inkStabilization,
                bypassPositionFilter: activeRulerEdgeSign != nil
            )
            livePreviewView.activeBrush = brush
            livePreviewView.pressureCurve = pressureCurve
            // 落笔首帧一律关闭预测尾段，杜绝轻触抖动虚影
            livePreviewView.updateActiveRibbon(
                coalesced: started.ribbonPoints,
                predicted: [],
                samples: started.samples,
                newCoalescedStartIndex: 0
            )

        case .moved:
            let incoming = activeRulerEdgeSign.map { projectSamplesOntoRuler(event.coalescedSamples, lockedEdgeSign: $0) } ?? event.coalescedSamples
            let predicted = activeRulerEdgeSign.map { projectSamplesOntoRuler(event.predictedSamples, lockedEdgeSign: $0) } ?? event.predictedSamples
            let primary = activeRulerEdgeSign.map {
                var copy = event.primarySample
                copy.location = rulerView.projectOntoLockedEdge(copy.location, edgeSign: $0)
                return copy
            } ?? event.primarySample

            let outcome = strokeSession.move(
                coalesced: incoming,
                predicted: predicted,
                primary: primary,
                brush: brush,
                pressureCurve: pressureCurve,
                stabilization: inkStabilization,
                bypassPositionFilter: activeRulerEdgeSign != nil,
                viewportBounds: bounds
            )
            if let alignedPoint = outcome.alignedAnglePoint {
                onAngleAlignedHaptic?(alignedPoint)
            }
            if let snapped = outcome.snappedShape {
                livePreviewView.snappedShapePreview = snapped
                livePreviewView.setNeedsDisplay()
                return
            }
            livePreviewView.updateActiveRibbon(
                coalesced: outcome.coalescedRibbonPoints,
                predicted: outcome.predictedRibbonPoints,
                samples: outcome.coalescedSamples,
                newCoalescedStartIndex: outcome.previousRibbonCount
            )

        case .ended:
            let finalIncoming = activeRulerEdgeSign.map { projectSamplesOntoRuler(event.coalescedSamples, lockedEdgeSign: $0) } ?? event.coalescedSamples
            let primary = activeRulerEdgeSign.map {
                var copy = event.primarySample
                copy.location = rulerView.projectOntoLockedEdge(copy.location, edgeSign: $0)
                return copy
            } ?? event.primarySample

            let completed = strokeSession.end(
                coalesced: finalIncoming,
                primary: primary,
                brush: brush,
                pressureCurve: pressureCurve,
                stabilization: inkStabilization,
                bypassPositionFilter: activeRulerEdgeSign != nil,
                isRuler: activeRulerEdgeSign != nil
            )
            activeRulerEdgeSign = nil

            let screenPointsForAI = completed.ribbonPoints.map(\.location)
            let newStrokes: [PKStroke]
            if let snapped = completed.snappedShape {
                newStrokes = CanvasStrokeEngine.makeSnappedPKStrokes(
                    shape: snapped,
                    startingNear: completed.snappedStart,
                    brush: brush,
                    referenceSamples: completed.samples,
                    transform: anchorTransform,
                    pressureCurve: pressureCurve,
                    encoding: .directUnifiedRenderer
                )
            } else {
                newStrokes = CanvasStrokeEngine.makePKStrokes(
                    fromRibbonPoints: completed.ribbonPoints,
                    samples: completed.samples,
                    brush: brush,
                    transform: anchorTransform,
                    encoding: .directUnifiedRenderer
                )
            }

            if !newStrokes.isEmpty {
                var strokes = contentDrawing.strokes
                strokes.append(contentsOf: newStrokes)
                let updatedDrawing = PKDrawing(strokes: strokes)
                contentDrawing = updatedDrawing
                let actionName = brush.brushKind == .highlighter ? "荧光标注" : "手写笔迹"
                // 同一帧 CATransaction 原子交接：Layer 1 增量绘入 + Layer 2 立即清空，0ms 延迟、0 帧闪烁、0.00px 变化
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let incrementalHandler = onIncrementalStrokesCommitted {
                    incrementalHandler(newStrokes, updatedDrawing, actionName)
                } else {
                    onDrawingCommitted?(updatedDrawing, actionName)
                }
                livePreviewView.projection?.commitWriting(completed)
                livePreviewView.clearAll()
                CATransaction.commit()
                // 若刚落笔的是「三点光滑曲线」，立即可视化展示前端/中间/末端 3 个拖拽控制点方便直接微调
                if case .curve = completed.snappedShape, newStrokes.count == 1 {
                    let committedIndex = updatedDrawing.strokes.count - 1
                    if let editable = ShapeGeometry.shape(of: updatedDrawing.strokes[committedIndex]) {
                        shapeControls.show(
                            index: committedIndex,
                            shape: editable,
                            drawing: updatedDrawing,
                            toView: anchorTransform.contentToScreen,
                            clip: shapeClip(for: committedIndex)
                        )
                    }
                }
                let committedInkColor = newStrokes.first?.ink.color ?? brush.color.uiColor
                onStrokeCompletedForAI?(screenPointsForAI, bounds, committedInkColor)
            } else {
                livePreviewView.clearAll()
            }

        case .cancelled:
            strokeSession.reset()
            activeRulerEdgeSign = nil
            livePreviewView.clearAll()
        }
    }

    /// 限制预测尾段超前距离并在临近屏幕四边时平滑衰减，杜绝手写笔滑向左右边缘时预览虚长 10–15pt、抬笔瞬间回缩。
    nonisolated static func clampPredictedSamplesForEdgeAndOvershoot(
        _ predicted: [PencilSamplePoint],
        from lastCommitted: CGPoint,
        in viewportBounds: CGRect,
        maxLeadDistance: CGFloat = 6.0,
        edgeTaperMargin: CGFloat = 20.0
    ) -> [PencilSamplePoint] {
        guard !predicted.isEmpty else { return [] }
        let hasBounds = viewportBounds.width > 40 && viewportBounds.height > 40
        var clamped: [PencilSamplePoint] = []
        clamped.reserveCapacity(predicted.count)

        for sample in predicted {
            let rawDx = sample.location.x - lastCommitted.x
            let rawDy = sample.location.y - lastCommitted.y
            let rawDist = hypot(rawDx, rawDy)
            guard rawDist >= 0.25 else { continue }

            var allowedLead = maxLeadDistance
            if hasBounds {
                let innerGuard: CGFloat = 4.0
                let taperSpan = max(edgeTaperMargin - innerGuard, 1.0)
                if rawDx < -0.1 {
                    let distLeft = lastCommitted.x - viewportBounds.minX
                    if distLeft < edgeTaperMargin {
                        allowedLead *= max(0, min(1, (distLeft - innerGuard) / taperSpan))
                    }
                } else if rawDx > 0.1 {
                    let distRight = viewportBounds.maxX - lastCommitted.x
                    if distRight < edgeTaperMargin {
                        allowedLead *= max(0, min(1, (distRight - innerGuard) / taperSpan))
                    }
                }
                if rawDy < -0.1 {
                    let distTop = lastCommitted.y - viewportBounds.minY
                    if distTop < edgeTaperMargin {
                        allowedLead *= max(0, min(1, (distTop - innerGuard) / taperSpan))
                    }
                } else if rawDy > 0.1 {
                    let distBottom = viewportBounds.maxY - lastCommitted.y
                    if distBottom < edgeTaperMargin {
                        allowedLead *= max(0, min(1, (distBottom - innerGuard) / taperSpan))
                    }
                }
            }
            guard allowedLead >= 0.5 else { break }

            var adjusted = sample
            let factor = rawDist > allowedLead ? (allowedLead / rawDist) : 1.0
            var loc = CGPoint(
                x: lastCommitted.x + rawDx * factor,
                y: lastCommitted.y + rawDy * factor
            )
            if hasBounds {
                loc.x = min(max(loc.x, viewportBounds.minX), viewportBounds.maxX)
                loc.y = min(max(loc.y, viewportBounds.minY), viewportBounds.maxY)
            }
            adjusted.location = loc
            clamped.append(adjusted)
            if factor < 1.0 { break }
        }
        return clamped
    }

    private func projectSamplesOntoRuler(_ samples: [PencilSamplePoint], lockedEdgeSign: CGFloat) -> [PencilSamplePoint] {
        guard !rulerView.isHidden else { return samples }
        return samples.map { sample in
            var copy = sample
            copy.location = rulerView.projectOntoLockedEdge(sample.location, edgeSign: lockedEdgeSign)
            return copy
        }
    }

    // MARK: 2. 橡皮擦（部分擦除 / 整笔擦除：CAShapeLayer 纯 GPU 光标 + 局部脏瓦片重绘）

    private func updateEraserCursorLayer(at screenPoint: CGPoint, radius: CGFloat, visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        eraserCursorLayer.isHidden = !visible
        if visible {
            if abs(radius - lastEraserCursorRadius) > 0.25 {
                lastEraserCursorRadius = radius
                eraserCursorLayer.path = UIBezierPath(
                    ovalIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
                ).cgPath
            }
            eraserCursorLayer.position = screenPoint
        }
        CATransaction.commit()
    }

    func cancelEraserPreview() {
        guard lastEraserContentPoint != nil else { return }
        let needsRedraw = eraserPreview != nil
        lastEraserContentPoint = nil
        eraserPreview = nil
        updateEraserCursorLayer(at: .zero, radius: eraserWidth * 0.5, visible: false)
        if needsRedraw { onLiveDrawingPreviewUpdated?(contentDrawing) }
    }

    private func handleEraserPencilEvent(_ event: PencilCaptureEvent) {
        if event.phase == .cancelled {
            cancelEraserPreview()
            return
        }
        guard event.phase == .began || lastEraserContentPoint != nil else { return }

        let zoom = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
        let cursorRadius = max(2.0, eraserWidth * 0.5)
        if event.phase != .ended {
            updateEraserCursorLayer(at: event.primarySample.location, radius: cursorRadius, visible: true)
        }

        // 一个事件已合并本帧的真实采样。每次命中立即刷新一次，不能依赖下一次命中或抬笔。
        var sweep = [CGPoint]()
        if let lastEraserContentPoint { sweep.append(lastEraserContentPoint) }
        let samples = event.coalescedSamples.isEmpty ? [event.primarySample] : event.coalescedSamples
        sweep.append(contentsOf: samples.map { $0.location.applying(anchorTransform.screenToContent) })
        lastEraserContentPoint = sweep.last

        let result = CanvasStrokeEngine.erase(
            in: eraserPreview ?? contentDrawing,
            along: sweep,
            mode: eraserMode,
            radius: max(0.25, cursorRadius / zoom),
            highlighterOnly: eraserHighlighterOnly,
            scrollLayout: scrollLayout
        )
        if result.didChange {
            eraserPreview = result.drawing
            dispatchDirtyDrawingPreview(result.drawing, contentDirtyRect: result.dirtyContentRect)
        }

        if event.phase == .ended { commitEraserPreview() }
    }

    private func commitEraserPreview() {
        lastEraserContentPoint = nil
        updateEraserCursorLayer(at: .zero, radius: eraserWidth * 0.5, visible: false)
        if let drawing = eraserPreview {
            eraserPreview = nil
            contentDrawing = drawing
            onDrawingCommitted?(drawing, "擦除笔迹")
        }
    }

    private func dispatchDirtyDrawingPreview(_ drawing: PKDrawing, contentDirtyRect: CGRect) {
        if let dirtyHandler = onDirtyDrawingPreviewUpdated, !contentDirtyRect.isNull, !contentDirtyRect.isEmpty {
            // 按当前屏幕缩放倍率动态外扩（严格大于 UnifiedInkCanvasView.strokeScreenBounds 的 24*scale），彻底杜绝 3x 放大跨瓦片冻结残影
            let scale = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
            let pad = max(48.0, 36.0 * scale)
            let screenDirty = contentDirtyRect.applying(anchorTransform.contentToScreen).insetBy(dx: -pad, dy: -pad)
            dirtyHandler(drawing, screenDirty)
        } else {
            onLiveDrawingPreviewUpdated?(drawing)
        }
    }

    /// 全量实时无撤销栈预览刷新回调（兜底路径）。
    var onLiveDrawingPreviewUpdated: ((PKDrawing) -> Void)?
    /// 局部脏矩形无撤销栈实时预览刷新回调（部分擦除与套索实时拖拽/缩放仅重绘命中的 1~2 块 256×256pt 瓦片）。
    var onDirtyDrawingPreviewUpdated: ((PKDrawing, CGRect) -> Void)?

    // MARK: 3. 套索工具（自由套索复用 OwlLuna InkLasso；方形框选支持 0 笔迹底图+笔迹区域选区）

    /// 将拖拽起止点归一化为矩形并防越界钳制在画布视口内。
    static func normalizedSelectionRect(from start: CGPoint, to end: CGPoint, clampedTo bounds: CGRect) -> CGRect {
        let clampedStart: CGPoint
        let clampedEnd: CGPoint
        if bounds.width > 1 && bounds.height > 1 {
            clampedStart = CGPoint(
                x: min(max(start.x, bounds.minX), bounds.maxX),
                y: min(max(start.y, bounds.minY), bounds.maxY)
            )
            clampedEnd = CGPoint(
                x: min(max(end.x, bounds.minX), bounds.maxX),
                y: min(max(end.y, bounds.minY), bounds.maxY)
            )
        } else {
            clampedStart = start
            clampedEnd = end
        }
        return CGRect(
            x: min(clampedStart.x, clampedEnd.x),
            y: min(clampedStart.y, clampedEnd.y),
            width: abs(clampedEnd.x - clampedStart.x),
            height: abs(clampedEnd.y - clampedStart.y)
        )
    }

    /// 方形框选四角手柄自由调整矩形尺寸（严格防越界与最小尺寸保护）。
    /// `cornerIndex`: 0=左上, 1=右上, 2=右下, 3=左下。
    static func resizedSelectionRect(
        from initialRect: CGRect,
        cornerIndex: Int,
        to point: CGPoint,
        in bounds: CGRect,
        minSize: CGSize = CGSize(width: 28, height: 28)
    ) -> CGRect {
        let hasBounds = bounds.width > 1 && bounds.height > 1
        let minW = hasBounds ? min(minSize.width, bounds.width) : minSize.width
        let minH = hasBounds ? min(minSize.height, bounds.height) : minSize.height
        let px = hasBounds ? min(max(point.x, bounds.minX), bounds.maxX) : point.x
        let py = hasBounds ? min(max(point.y, bounds.minY), bounds.maxY) : point.y

        var minX = initialRect.minX
        var maxX = initialRect.maxX
        var minY = initialRect.minY
        var maxY = initialRect.maxY

        switch cornerIndex {
        case 0: // 左上角（锚定右下角）
            minX = min(px, maxX - minW)
            minY = min(py, maxY - minH)
        case 1: // 右上角（锚定左下角）
            maxX = max(px, minX + minW)
            minY = min(py, maxY - minH)
        case 2: // 右下角（锚定左上角）
            maxX = max(px, minX + minW)
            maxY = max(py, minY + minH)
        default: // 左下角（锚定右上角）
            minX = min(px, maxX - minW)
            maxY = max(py, minY + minH)
        }

        if hasBounds {
            minX = max(bounds.minX, min(minX, bounds.maxX - minW))
            minY = max(bounds.minY, min(minY, bounds.maxY - minH))
            maxX = min(bounds.maxX, max(maxX, minX + minW))
            maxY = min(bounds.maxY, max(maxY, minY + minH))
        }
        return CGRect(
            x: minX,
            y: minY,
            width: max(maxX - minX, minW),
            height: max(maxY - minY, minH)
        )
    }

    /// 方形框选整体平移并钳制在视口内，防止移出画布被裁切。
    static func movedSelectionRect(from initialRect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        var originX = initialRect.origin.x + delta.width
        var originY = initialRect.origin.y + delta.height
        if bounds.width > 1 && bounds.height > 1 {
            let maxOriginX = max(bounds.minX, bounds.maxX - initialRect.width)
            let maxOriginY = max(bounds.minY, bounds.maxY - initialRect.height)
            originX = min(max(originX, bounds.minX), maxOriginX)
            originY = min(max(originY, bounds.minY), maxOriginY)
        }
        return CGRect(origin: CGPoint(x: originX, y: originY), size: initialRect.size)
    }

    /// 线段-矩形精确相交检测（Liang-Barsky 裁剪），用于方形套索命中穿过框内的笔迹线段。
    static func segmentIntersectsRect(_ p0: CGPoint, _ p1: CGPoint, rect: CGRect) -> Bool {
        if rect.contains(p0) || rect.contains(p1) { return true }
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        var t0: CGFloat = 0
        var t1: CGFloat = 1
        let tests: [(CGFloat, CGFloat)] = [
            (-dx, p0.x - rect.minX),
            (dx, rect.maxX - p0.x),
            (-dy, p0.y - rect.minY),
            (dy, rect.maxY - p0.y)
        ]
        for (p, q) in tests {
            if abs(p) < 1e-9 {
                if q < 0 { return false }
            } else {
                let r = q / p
                if p < 0 {
                    if r > t1 { return false }
                    if r > t0 { t0 = r }
                } else {
                    if r < t0 { return false }
                    if r < t1 { t1 = r }
                }
            }
        }
        return t0 <= t1
    }

    private func strokeIndices(inContentRect contentRect: CGRect) -> [Int] {
        guard !contentDrawing.strokes.isEmpty, !contentRect.isNull, !contentRect.isEmpty else { return [] }
        var matched: [Int] = []
        for (index, stroke) in contentDrawing.strokes.enumerated() {
            guard stroke.renderBounds.intersects(contentRect) else { continue }
            let effectiveRect: CGRect
            if let clip = scrollLayout.clip(for: stroke) {
                let clipped = contentRect.intersection(clip)
                guard !clipped.isNull, !clipped.isEmpty else { continue }
                effectiveRect = clipped
            } else {
                effectiveRect = contentRect
            }
            guard stroke.renderBounds.intersects(effectiveRect) else { continue }

            var previousPoint: CGPoint?
            var hit = false
            for sample in stroke.path.interpolatedPoints(by: .distance(6)) {
                let point = sample.location.applying(stroke.transform)
                if effectiveRect.contains(point) {
                    hit = true
                    break
                }
                if let prev = previousPoint, Self.segmentIntersectsRect(prev, point, rect: effectiveRect) {
                    hit = true
                    break
                }
                previousPoint = point
            }
            if !hit, previousPoint == nil, let first = stroke.path.first {
                let point = first.location.applying(stroke.transform)
                hit = effectiveRect.contains(point)
            }
            if hit {
                matched.append(index)
            }
        }
        return matched
    }

    private func annotationIntersectsContentRect(_ rect: CGRect, id: UUID, contentRect: CGRect) -> Bool {
        let displayed = scrollLayout.displayed(rect, id: id)
        let visible: CGRect
        if let clip = scrollLayout.clip(for: id) {
            visible = displayed.intersection(clip)
            guard !visible.isNull, !visible.isEmpty else { return false }
        } else {
            visible = displayed
        }
        return visible.intersects(contentRect)
    }

    func selectedAnnotationIDs(inContentRect contentRect: CGRect) -> (tapes: [UUID], textBoxes: [UUID], stickyNotes: [UUID]) {
        guard !contentRect.isNull, !contentRect.isEmpty else { return ([], [], []) }
        let tapes = currentTapes.compactMap { tape in
            annotationIntersectsContentRect(tape.rect, id: tape.id, contentRect: contentRect) ? tape.id : nil
        }
        let textBoxes = currentTextBoxes.compactMap { box in
            annotationIntersectsContentRect(box.rect, id: box.id, contentRect: contentRect) ? box.id : nil
        }
        let stickyNotes = currentStickyNotes.compactMap { note in
            annotationIntersectsContentRect(note.rect, id: note.id, contentRect: contentRect) ? note.id : nil
        }
        return (tapes, textBoxes, stickyNotes)
    }

    private func selectedAnnotationCount(inContentRect contentRect: CGRect) -> Int {
        let matched = selectedAnnotationIDs(inContentRect: contentRect)
        return matched.tapes.count + matched.textBoxes.count + matched.stickyNotes.count
    }

    private func handleLassoPencilEvent(_ event: PencilCaptureEvent) {
        if lassoMode == .rectangle {
            handleRectangleLassoPencilEvent(event)
            return
        }
        switch event.phase {
        case .began:
            clearLassoSelection()
            activeLassoScreenPoints = event.coalescedSamples.map(\.location)
            livePreviewView.activeLassoPoints = activeLassoScreenPoints
            livePreviewView.setNeedsDisplay()

        case .moved:
            activeLassoScreenPoints.append(contentsOf: event.coalescedSamples.map(\.location))
            livePreviewView.activeLassoPoints = activeLassoScreenPoints
            livePreviewView.setNeedsDisplay()

        case .ended:
            activeLassoScreenPoints.append(contentsOf: event.coalescedSamples.map(\.location))
            let screenOutline = InkLasso.outline(from: activeLassoScreenPoints)
            activeLassoScreenPoints.removeAll(keepingCapacity: true)
            livePreviewView.activeLassoPoints.removeAll(keepingCapacity: true)
            livePreviewView.setNeedsDisplay()

            let contentPolygon = screenOutline.map { $0.applying(anchorTransform.screenToContent) }
            // 裁剪在实际采样与顶点命中处执行，不能再用圈的外框剔除三角形远端的闭合边。
            selectedStrokeIndices = InkLasso.strokes(in: contentDrawing, inside: contentPolygon,
                includingShapeCorners: true, cornerClip: { [scrollLayout] in scrollLayout.clip(for: $0) })
            updateLassoSelectionBoxFrame()

        case .cancelled:
            activeLassoScreenPoints.removeAll(keepingCapacity: true)
            livePreviewView.activeLassoPoints.removeAll(keepingCapacity: true)
            livePreviewView.setNeedsDisplay()
        }
    }

    private func handleRectangleLassoPencilEvent(_ event: PencilCaptureEvent) {
        switch event.phase {
        case .began:
            clearLassoSelection()
            let start = event.coalescedSamples.first?.location ?? event.primarySample.location
            activeLassoRectOriginScreen = start
            livePreviewView.activeLassoRect = nil

        case .moved:
            guard let origin = activeLassoRectOriginScreen else { return }
            let current = event.coalescedSamples.last?.location ?? event.primarySample.location
            let previewRect = Self.normalizedSelectionRect(from: origin, to: current, clampedTo: bounds)
            if previewRect.width >= 3 || previewRect.height >= 3 {
                livePreviewView.activeLassoRect = previewRect
                livePreviewView.setNeedsDisplay()
            }

        case .ended:
            defer {
                activeLassoRectOriginScreen = nil
                livePreviewView.activeLassoRect = nil
                livePreviewView.setNeedsDisplay()
            }
            guard let origin = activeLassoRectOriginScreen else { return }
            let end = event.coalescedSamples.last?.location ?? event.primarySample.location
            let rect = Self.normalizedSelectionRect(from: origin, to: end, clampedTo: bounds)
            // 轻点外部（位移 < 14pt）仅清除已有选区，不误建微小空白选框
            guard rect.width >= 14 && rect.height >= 14 else { return }
            establishRectangleSelection(screenRect: rect)

        case .cancelled:
            activeLassoRectOriginScreen = nil
            livePreviewView.activeLassoRect = nil
            livePreviewView.setNeedsDisplay()
        }
    }

    /// 建立方形区域选区（供拖拽完成或测试直驱复用；0 笔迹同样合法建立选区）。
    func establishRectangleSelection(screenRect: CGRect) {
        let safeRect: CGRect
        if bounds.width > 1 && bounds.height > 1 {
            let clamped = screenRect.intersection(bounds)
            guard !clamped.isNull, clamped.width >= 8, clamped.height >= 8 else { return }
            safeRect = clamped
        } else {
            guard screenRect.width >= 8, screenRect.height >= 8 else { return }
            safeRect = screenRect
        }
        let contentRect = safeRect.applying(anchorTransform.screenToContent)
        selectedRegionContentRect = contentRect
        selectedStrokeIndices = strokeIndices(inContentRect: contentRect)
        updateLassoSelectionBoxFrame()
    }

    /// 以四角索引微调当前方形区域选框（供手柄交互与单测复用）。
    func adjustRectangleSelection(cornerIndex: Int, to screenPoint: CGPoint) {
        guard lassoMode == .rectangle, let current = currentLassoSelectionSnapshot else { return }
        let resized = Self.resizedSelectionRect(
            from: current.screenBounds,
            cornerIndex: cornerIndex,
            to: screenPoint,
            in: bounds
        )
        handleLassoRectAdjusted(screenRect: resized, phase: .ended)
    }

    /// 平移当前方形区域选框（供内部拖拽与单测复用）。
    func moveRectangleSelection(by screenDelta: CGSize) {
        guard lassoMode == .rectangle, let current = currentLassoSelectionSnapshot else { return }
        let moved = Self.movedSelectionRect(from: current.screenBounds, by: screenDelta, in: bounds)
        handleLassoRectAdjusted(screenRect: moved, phase: .ended)
    }

    private func handleLassoRectAdjusted(screenRect: CGRect, phase: LassoTransformPhase) {
        guard lassoMode == .rectangle else { return }
        if lassoPreAdjustRegionContentRect == nil {
            lassoPreAdjustRegionContentRect = selectedRegionContentRect
        }
        switch phase {
        case .cancelled:
            selectedRegionContentRect = lassoPreAdjustRegionContentRect
            lassoPreAdjustRegionContentRect = nil
            if let restored = selectedRegionContentRect {
                selectedStrokeIndices = strokeIndices(inContentRect: restored)
            } else {
                selectedStrokeIndices = []
            }
            updateLassoSelectionBoxFrame()

        case .changed:
            let contentRect = screenRect.applying(anchorTransform.screenToContent)
            selectedRegionContentRect = contentRect
            selectedStrokeIndices = strokeIndices(inContentRect: contentRect)
            let snapshot = CanvasLassoSelectionSnapshot(
                selectedIndices: selectedStrokeIndices,
                contentBounds: contentRect,
                screenBounds: screenRect,
                rotationHandleSide: .bottom,
                mode: .rectangle,
                selectedAnnotationCount: selectedAnnotationCount(inContentRect: contentRect)
            )
            if snapshot != currentLassoSelectionSnapshot {
                currentLassoSelectionSnapshot = snapshot
                onLassoSelectionChanged?(snapshot)
            }

        case .ended:
            lassoPreAdjustRegionContentRect = nil
            let contentRect = screenRect.applying(anchorTransform.screenToContent)
            selectedRegionContentRect = contentRect
            selectedStrokeIndices = strokeIndices(inContentRect: contentRect)
            updateLassoSelectionBoxFrame()
        }
    }

    private func commitDrawing(_ drawing: PKDrawing, actionName: String, reanchorIndices: Set<Int>? = nil) {
        if let reanchorIndices, !reanchorIndices.isEmpty, let handler = onDrawingCommittedWithReanchor {
            handler(drawing, actionName, reanchorIndices)
        } else {
            onDrawingCommitted?(drawing, actionName)
        }
    }

    private func setPreviewUnclipped(indices: [Int], in drawing: PKDrawing) {
        let strokes = drawing.strokes
        let previewStrokes = indices.compactMap { strokes.indices.contains($0) ? strokes[$0] : nil }
        guard !previewStrokes.isEmpty else {
            clearPreviewUnclippedIfNeeded()
            return
        }
        hasActivePreviewUnclip = true
        scrollLayout.setPreviewUnclipped(previewStrokes)
        onTransformPreviewStrokesChanged?(previewStrokes)
    }

    private func clearPreviewUnclippedIfNeeded() {
        guard hasActivePreviewUnclip else { return }
        hasActivePreviewUnclip = false
        scrollLayout.clearPreviewUnclipped()
        onTransformPreviewStrokesChanged?([])
    }

    /// 供 Skydive / 自动化测试以编程方式真实拉起 HTML 画布套索选区（自由套索选笔迹或方形框选底图），与手绘套索共享完全一致的命中逻辑与选区框 UI。
    @discardableResult
    func selectLassoProgrammatically(
        mode: IBLassoSelectionMode,
        contentRect: CGRect?,
        contentPolygon: [CGPoint]
    ) -> CanvasLassoSelectionSnapshot? {
        clearLassoSelection()
        lassoMode = mode
        if mode == .rectangle {
            let resolvedRect: CGRect? = {
                if let r = contentRect, !r.isNull, !r.isEmpty { return r }
                guard contentPolygon.count >= 3 else { return nil }
                return ShapeRecognizer.bounds(of: contentPolygon)
            }()
            guard let rect = resolvedRect, !rect.isNull, !rect.isEmpty else { return nil }
            selectedRegionContentRect = rect
            selectedStrokeIndices = strokeIndices(inContentRect: rect)
            updateLassoSelectionBoxFrame(notify: true)
            return currentLassoSelectionSnapshot
        } else {
            let polygon: [CGPoint]
            if contentPolygon.count >= 3 {
                polygon = contentPolygon
            } else if let r = contentRect, !r.isNull, !r.isEmpty {
                polygon = [
                    CGPoint(x: r.minX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY),
                    CGPoint(x: r.minX, y: r.maxY)
                ]
            } else {
                return nil
            }
            selectedRegionContentRect = nil
            selectedStrokeIndices = InkLasso.strokes(
                in: contentDrawing,
                inside: polygon,
                includingShapeCorners: false,
                cornerClip: { [scrollLayout] in scrollLayout.clip(for: $0) }
            )
            updateLassoSelectionBoxFrame(notify: true)
            return currentLassoSelectionSnapshot
        }
    }

    func clearLassoSelection() {
        guard !selectedStrokeIndices.isEmpty || selectedRegionContentRect != nil || !lassoSelectionBoxView.isHidden else { return }
        clearPreviewUnclippedIfNeeded()
        if let original = lassoPreTransformDrawing {
            contentDrawing = original
            lassoPreTransformDrawing = nil
            onLiveDrawingPreviewUpdated?(original)
        }
        lassoPreAdjustRegionContentRect = nil
        selectedStrokeIndices = []
        selectedRegionContentRect = nil
        currentLassoSelectionSnapshot = nil
        lastLassoPreviewScreenRect = .null
        lassoSelectionBoxView.resetTransientInteractionState()
        lassoSelectionBoxView.isHidden = true
        onLassoSelectionChanged?(nil)
    }

    func recolorLassoSelection(to color: UIColor) {
        guard !selectedStrokeIndices.isEmpty else { return }
        let opaqueColor = color.withAlphaComponent(1.0)
        var strokes = contentDrawing.strokes
        for idx in selectedStrokeIndices where strokes.indices.contains(idx) {
            let old = strokes[idx]
            let newInk = PKInk(old.ink.inkType, color: opaqueColor)
            strokes[idx] = PKStroke(ink: newInk, path: old.path, transform: old.transform, mask: old.mask, randomSeed: old.randomSeed)
        }
        let updated = PKDrawing(strokes: strokes)
        contentDrawing = updated
        onDrawingCommitted?(updated, "套索变色")
        updateLassoSelectionBoxFrame()
    }

    /// 直接基于内容坐标系对选中笔迹施加仿射变换（彻底移除伪造 `-100_000` page frame 导致的坐标瞬移 Bug）。
    private func transformSelectedStrokes(
        in baseDrawing: PKDrawing,
        indices: [Int],
        by contentTransform: CGAffineTransform
    ) -> PKDrawing {
        let chosen = Set(indices)
        var strokes = baseDrawing.strokes
        for idx in chosen where strokes.indices.contains(idx) {
            strokes[idx] = InkLasso.changed(strokes[idx], by: contentTransform)
        }
        return PKDrawing(strokes: strokes)
    }

    func duplicateLassoSelection() {
        guard !selectedStrokeIndices.isEmpty else { return }
        let zoom = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
        let offset = 22.0 / zoom
        let shift = CGAffineTransform(translationX: offset, y: offset)

        var strokes = contentDrawing.strokes
        var usedSeeds = Set(strokes.map(\.randomSeed))
        let startCount = strokes.count
        var duplicatedIndices: [Int] = []
        for idx in selectedStrokeIndices where strokes.indices.contains(idx) {
            let moved = InkLasso.changed(strokes[idx], by: shift)
            // 分配不冲突的 randomSeed，避免复制笔迹与原笔迹在 CoursewareScrollLayout.StrokeKey 发生哈希碰撞
            var nextSeed = moved.randomSeed &+ 1
            while usedSeeds.contains(nextSeed) {
                nextSeed &+= 1
            }
            usedSeeds.insert(nextSeed)
            let copy = PKStroke(
                ink: moved.ink,
                path: moved.path,
                transform: moved.transform,
                mask: moved.mask,
                randomSeed: nextSeed
            )
            duplicatedIndices.append(startCount + duplicatedIndices.count)
            strokes.append(copy)
        }
        guard !duplicatedIndices.isEmpty else { return }
        let updated = PKDrawing(strokes: strokes)
        contentDrawing = updated
        selectedStrokeIndices = duplicatedIndices
        commitDrawing(updated, actionName: "复制选中笔迹", reanchorIndices: Set(duplicatedIndices))
        updateLassoSelectionBoxFrame()
    }

    func deleteLassoSelection(clearRegionSelection: Bool = false) {
        if lassoMode == .rectangle, let regionRect = selectedRegionContentRect {
            let hasStrokes = !selectedStrokeIndices.isEmpty
            let ann = selectedAnnotationIDs(inContentRect: regionRect)
            let hasAnnotations = !ann.tapes.isEmpty || !ann.textBoxes.isEmpty || !ann.stickyNotes.isEmpty
            guard hasStrokes || hasAnnotations else { return }
            if hasStrokes {
                let updated = contentDrawing.removingStrokes(at: Set(selectedStrokeIndices))
                contentDrawing = updated
                selectedStrokeIndices = []
                onDrawingCommitted?(updated, "删除框内笔迹")
            }
            for id in ann.tapes { onTapeDeleted?(id) }
            for id in ann.textBoxes { onTextBoxDeleted?(id) }
            for id in ann.stickyNotes { onStickyNoteDeleted?(id) }
            if clearRegionSelection {
                clearLassoSelection()
            } else {
                updateLassoSelectionBoxFrame()
            }
            return
        }
        guard !selectedStrokeIndices.isEmpty else { return }
        let updated = contentDrawing.removingStrokes(at: Set(selectedStrokeIndices))
        contentDrawing = updated
        clearLassoSelection()
        onDrawingCommitted?(updated, "删除选中笔迹")
    }

    private func selectedStrokesScreenBounds(in drawing: PKDrawing) -> CGRect {
        var contentUnion = CGRect.null
        for idx in selectedStrokeIndices where drawing.strokes.indices.contains(idx) {
            let b = drawing.strokes[idx].renderBounds
            contentUnion = contentUnion.isNull ? b : contentUnion.union(b)
        }
        guard !contentUnion.isNull, !contentUnion.isEmpty else { return .null }
        let scale = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
        let pad = max(48.0, 36.0 * scale)
        return contentUnion.applying(anchorTransform.contentToScreen).insetBy(dx: -pad, dy: -pad)
    }

    private func dispatchLassoDirtyPreview(updated: PKDrawing) {
        let nextBounds = selectedStrokesScreenBounds(in: updated)
        let dirty: CGRect
        if lastLassoPreviewScreenRect.isNull {
            dirty = nextBounds
        } else if nextBounds.isNull {
            dirty = lastLassoPreviewScreenRect
        } else {
            dirty = lastLassoPreviewScreenRect.union(nextBounds)
        }
        lastLassoPreviewScreenRect = nextBounds
        if let dirtyHandler = onDirtyDrawingPreviewUpdated, !dirty.isNull, !dirty.isEmpty {
            dirtyHandler(updated, dirty)
        } else {
            onLiveDrawingPreviewUpdated?(updated)
        }
    }

    private func handleLassoMove(screenDelta: CGSize, phase: LassoTransformPhase) {
        guard !selectedStrokeIndices.isEmpty else { return }
        let baseDrawing = lassoPreTransformDrawing ?? contentDrawing
        if lassoPreTransformDrawing == nil {
            lassoPreTransformDrawing = baseDrawing
            lastLassoPreviewScreenRect = selectedStrokesScreenBounds(in: baseDrawing)
        }

        switch phase {
        case .cancelled:
            clearPreviewUnclippedIfNeeded()
            contentDrawing = baseDrawing
            lassoPreTransformDrawing = nil
            dispatchLassoDirtyPreview(updated: baseDrawing)
            lastLassoPreviewScreenRect = .null
            updateLassoSelectionBoxFrame()

        case .changed:
            let zoom = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
            let change = CGAffineTransform(translationX: screenDelta.width / zoom, y: screenDelta.height / zoom)
            let updated = transformSelectedStrokes(in: baseDrawing, indices: selectedStrokeIndices, by: change)
            setPreviewUnclipped(indices: selectedStrokeIndices, in: updated)
            contentDrawing = updated
            dispatchLassoDirtyPreview(updated: updated)

        case .ended:
            let zoom = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
            let change = CGAffineTransform(translationX: screenDelta.width / zoom, y: screenDelta.height / zoom)
            let updated = transformSelectedStrokes(in: baseDrawing, indices: selectedStrokeIndices, by: change)
            clearPreviewUnclippedIfNeeded()
            lassoPreTransformDrawing = nil
            lastLassoPreviewScreenRect = .null
            contentDrawing = updated
            commitDrawing(updated, actionName: "移动选中笔迹", reanchorIndices: Set(selectedStrokeIndices))
            updateLassoSelectionBoxFrame()
        }
    }

    private func handleLassoTransform(
        scale: CGFloat,
        rotation: CGFloat,
        screenAnchor: CGPoint,
        phase: LassoTransformPhase,
        actionName: String
    ) {
        guard !selectedStrokeIndices.isEmpty else { return }
        let baseDrawing = lassoPreTransformDrawing ?? contentDrawing
        if lassoPreTransformDrawing == nil {
            lassoPreTransformDrawing = baseDrawing
            lastLassoPreviewScreenRect = selectedStrokesScreenBounds(in: baseDrawing)
        }

        switch phase {
        case .cancelled:
            clearPreviewUnclippedIfNeeded()
            contentDrawing = baseDrawing
            lassoPreTransformDrawing = nil
            dispatchLassoDirtyPreview(updated: baseDrawing)
            lastLassoPreviewScreenRect = .null
            updateLassoSelectionBoxFrame()

        case .changed:
            let clampedScale = min(max(scale, 0.25), 4.0)
            let contentAnchor = screenAnchor.applying(anchorTransform.screenToContent)
            let change = CGAffineTransform(translationX: -contentAnchor.x, y: -contentAnchor.y)
                .concatenating(CGAffineTransform(scaleX: clampedScale, y: clampedScale))
                .concatenating(CGAffineTransform(rotationAngle: rotation))
                .concatenating(CGAffineTransform(translationX: contentAnchor.x, y: contentAnchor.y))
            let updated = transformSelectedStrokes(in: baseDrawing, indices: selectedStrokeIndices, by: change)
            setPreviewUnclipped(indices: selectedStrokeIndices, in: updated)
            contentDrawing = updated
            dispatchLassoDirtyPreview(updated: updated)

        case .ended:
            let clampedScale = min(max(scale, 0.25), 4.0)
            let isIdentityTransform = abs(clampedScale - 1.0) < 0.001 && abs(rotation) < 0.001
            if isIdentityTransform {
                clearPreviewUnclippedIfNeeded()
                contentDrawing = baseDrawing
                lassoPreTransformDrawing = nil
                dispatchLassoDirtyPreview(updated: baseDrawing)
                lastLassoPreviewScreenRect = .null
                updateLassoSelectionBoxFrame()
                return
            }
            let contentAnchor = screenAnchor.applying(anchorTransform.screenToContent)
            let change = CGAffineTransform(translationX: -contentAnchor.x, y: -contentAnchor.y)
                .concatenating(CGAffineTransform(scaleX: clampedScale, y: clampedScale))
                .concatenating(CGAffineTransform(rotationAngle: rotation))
                .concatenating(CGAffineTransform(translationX: contentAnchor.x, y: contentAnchor.y))
            let updated = transformSelectedStrokes(in: baseDrawing, indices: selectedStrokeIndices, by: change)
            clearPreviewUnclippedIfNeeded()
            lassoPreTransformDrawing = nil
            lastLassoPreviewScreenRect = .null
            contentDrawing = updated
            commitDrawing(updated, actionName: actionName, reanchorIndices: Set(selectedStrokeIndices))
            updateLassoSelectionBoxFrame()
        }
    }

    private func updateLassoSelectionBoxFrame(notify: Bool = true) {
        guard !lassoSelectionBoxView.isInteracting else { return }
        if lassoMode == .rectangle {
            guard let contentBox = selectedRegionContentRect, !contentBox.isNull, !contentBox.isEmpty else {
                lassoSelectionBoxView.isHidden = true
                currentLassoSelectionSnapshot = nil
                if notify { onLassoSelectionChanged?(nil) }
                return
            }
            let screenBox = contentBox.applying(anchorTransform.contentToScreen)
            UIView.performWithoutAnimation {
                lassoSelectionBoxView.selectionMode = .rectangle
                lassoSelectionBoxView.rotationHandleSide = .bottom
                lassoSelectionBoxView.isHidden = false
                lassoSelectionBoxView.transform = .identity
                lassoSelectionBoxView.frame = screenBox
            }
            let snapshot = CanvasLassoSelectionSnapshot(
                selectedIndices: selectedStrokeIndices,
                contentBounds: contentBox,
                screenBounds: screenBox,
                rotationHandleSide: .bottom,
                mode: .rectangle,
                selectedAnnotationCount: selectedAnnotationCount(inContentRect: contentBox)
            )
            let changed = snapshot != currentLassoSelectionSnapshot
            currentLassoSelectionSnapshot = snapshot
            if notify && changed {
                onLassoSelectionChanged?(snapshot)
            }
            return
        }

        guard !selectedStrokeIndices.isEmpty else {
            lassoSelectionBoxView.isHidden = true
            currentLassoSelectionSnapshot = nil
            if notify { onLassoSelectionChanged?(nil) }
            return
        }
        var contentUnion: CGRect?
        for idx in selectedStrokeIndices where contentDrawing.strokes.indices.contains(idx) {
            let b = contentDrawing.strokes[idx].renderBounds
            contentUnion = contentUnion?.union(b) ?? b
        }
        guard let contentBox = contentUnion, !contentBox.isNull, !contentBox.isEmpty else {
            lassoSelectionBoxView.isHidden = true
            currentLassoSelectionSnapshot = nil
            if notify { onLassoSelectionChanged?(nil) }
            return
        }
        let rawScreenBox = contentBox.applying(anchorTransform.contentToScreen).insetBy(dx: -8, dy: -8)
        // 为单字符（如「0」「x」）等小笔迹选框保障至少 52×52pt 视觉尺寸，确保中心移动区与四角缩放柄互不挤压
        let minSide: CGFloat = 52
        let padW = max(0, (minSide - rawScreenBox.width) * 0.5)
        let padH = max(0, (minSide - rawScreenBox.height) * 0.5)
        let screenBox = rawScreenBox.insetBy(dx: -padW, dy: -padH)

        // 默认置于选框正下方，避免与选框顶部操作浮条撞车；若底部空间 < 76pt 自动翻转至正上方
        let handleSide: LassoRotationHandleSide = (bounds.height > 10 && screenBox.maxY + 76.0 > bounds.height)
            ? .top
            : .bottom
        UIView.performWithoutAnimation {
            lassoSelectionBoxView.selectionMode = .freeform
            lassoSelectionBoxView.rotationHandleSide = handleSide
            lassoSelectionBoxView.isHidden = false
            lassoSelectionBoxView.transform = .identity
            lassoSelectionBoxView.frame = screenBox
        }

        let snapshot = CanvasLassoSelectionSnapshot(
            selectedIndices: selectedStrokeIndices,
            contentBounds: contentBox,
            screenBounds: screenBox,
            rotationHandleSide: handleSide,
            mode: .freeform
        )
        let changed = snapshot != currentLassoSelectionSnapshot
        currentLassoSelectionSnapshot = snapshot
        if notify && changed {
            onLassoSelectionChanged?(snapshot)
        }
    }

    // MARK: 4. 记忆胶带（拉出遮盖条 & 轻点切换遮盖/揭晓）

    private func handleTapePencilEvent(_ event: PencilCaptureEvent) {
        switch event.phase {
        case .began:
            activeTapeStartScreen = event.primarySample.location
            livePreviewView.activeTapeStyle = tapeStyle

        case .moved:
            guard let start = activeTapeStartScreen else { return }
            let end = event.primarySample.location
            livePreviewView.activeTapePreviewRect = computeTapeScreenRect(from: start, to: end)
            livePreviewView.setNeedsDisplay()

        case .ended:
            defer {
                activeTapeStartScreen = nil
                livePreviewView.activeTapePreviewRect = nil
                livePreviewView.setNeedsDisplay()
            }
            guard let start = activeTapeStartScreen else { return }
            let end = event.primarySample.location
            let dist = hypot(end.x - start.x, end.y - start.y)

            // 轻点已有胶带条 -> 平滑切换遮盖/揭晓态
            if dist < 12 {
                if let hitTape = tapeView(at: end) {
                    onTapeToggled?(hitTape.annotation.id)
                }
                return
            }

            let screenRect = computeTapeScreenRect(from: start, to: end)
            let contentRect = screenRect.applying(anchorTransform.screenToContent)
            let tape = TapeAnnotation(rect: contentRect, style: tapeStyle, isRevealed: false)
            onTapeCreated?(tape)

        case .cancelled:
            activeTapeStartScreen = nil
            livePreviewView.activeTapePreviewRect = nil
            livePreviewView.setNeedsDisplay()
        }
    }

    private func computeTapeScreenRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        let width = max(abs(end.x - start.x), 36)
        let height = max(tapeWidth, 18)
        let minX = min(start.x, end.x)
        let midY = (start.y + end.y) * 0.5
        return CGRect(x: minX, y: midY - height * 0.5, width: width, height: height)
    }

    private func tapeView(at screenPoint: CGPoint) -> TapeStripView? {
        for view in tapeViews.values where view.frame.contains(screenPoint) {
            return view
        }
        return nil
    }

    // MARK: 5. 激光笔（全量 240Hz coalescedSamples 平滑连续光束 + 同步至 ExternalDisplay）

    private func handleLaserPencilEvent(_ event: PencilCaptureEvent) {
        let coalescedPoints = event.coalescedSamples.isEmpty
            ? [event.primarySample.location]
            : event.coalescedSamples.map(\.location)
        let pt = coalescedPoints.last ?? event.primarySample.location
        let unit = CGPoint(
            x: bounds.width > 0 ? pt.x / bounds.width : 0,
            y: bounds.height > 0 ? pt.y / bounds.height : 0
        )
        switch event.phase {
        case .began:
            laserOverlayView.begin(at: coalescedPoints)
            onLaserEvent?(.began(unit), pt, laserSettings)
            liveLaserStrokePoints = coalescedPoints
            lastLiveLaserNotifyTime = CACurrentMediaTime()
        case .moved:
            laserOverlayView.move(along: coalescedPoints)
            onLaserEvent?(.moved(unit), pt, laserSettings)
            liveLaserStrokePoints.append(contentsOf: coalescedPoints)
            if liveLaserStrokePoints.count > 240 {
                liveLaserStrokePoints.removeFirst(liveLaserStrokePoints.count - 240)
            }
            let now = CACurrentMediaTime()
            if now - lastLiveLaserNotifyTime >= 0.60 {
                lastLiveLaserNotifyTime = now
                onLaserTrajectoryForLiveAI?(liveLaserStrokePoints, bounds, false)
                LaserTrajectoryBus.shared.publish(
                    sourceView: self,
                    points: liveLaserStrokePoints,
                    viewportBounds: bounds,
                    isEnded: false
                )
            }
        case .ended:
            laserOverlayView.end(finalPoints: coalescedPoints)
            onLaserEvent?(.ended, nil, laserSettings)
            liveLaserStrokePoints.append(contentsOf: coalescedPoints)
            if !liveLaserStrokePoints.isEmpty {
                onLaserTrajectoryForLiveAI?(liveLaserStrokePoints, bounds, true)
                LaserTrajectoryBus.shared.publish(
                    sourceView: self,
                    points: liveLaserStrokePoints,
                    viewportBounds: bounds,
                    isEnded: true
                )
            }
            liveLaserStrokePoints.removeAll(keepingCapacity: true)
        case .cancelled:
            laserOverlayView.clear()
            onLaserEvent?(.cleared, nil, laserSettings)
            liveLaserStrokePoints.removeAll(keepingCapacity: true)
        }
    }

    // MARK: 6. 文本框工具点击创建

    private func handleTextPencilEvent(_ event: PencilCaptureEvent) {
        guard event.phase == .ended else { return }
        let pt = event.primarySample.location
        let screenRect = CGRect(x: max(16, pt.x - 110), y: max(16, pt.y - 38), width: 220, height: 84)
        let contentRect = screenRect.applying(anchorTransform.screenToContent)
        let textBox = TextAnnotation(rect: contentRect, text: "", fontSize: 16, textColor: brush.color)
        onTextBoxCreated?(textBox)
    }

    // MARK: 7. 可揭开便签工具轻点/拖拽创建

    private func handleStickyNotePencilEvent(_ event: PencilCaptureEvent) {
        switch event.phase {
        case .began:
            activeStickyNoteStartScreen = event.primarySample.location
            livePreviewView.activeStickyNoteStyle = stickyNoteStyle

        case .moved:
            guard let start = activeStickyNoteStartScreen else { return }
            let end = event.primarySample.location
            let rect = computeStickyNotePreviewRect(from: start, to: end)
            livePreviewView.activeStickyNotePreviewRect = rect
            livePreviewView.setNeedsDisplay()

        case .ended:
            defer {
                activeStickyNoteStartScreen = nil
                livePreviewView.activeStickyNotePreviewRect = nil
                livePreviewView.setNeedsDisplay()
            }
            guard let start = activeStickyNoteStartScreen else { return }
            let end = event.primarySample.location
            let dist = hypot(end.x - start.x, end.y - start.y)
            let screenRect: CGRect
            if dist < 24 {
                let sz = StickyNoteAnnotation.defaultSize
                let clampedX = min(max(14, end.x - sz.width * 0.5), max(14, bounds.width - sz.width - 14))
                let clampedY = min(max(14, end.y - sz.height * 0.35), max(14, bounds.height - sz.height - 14))
                screenRect = CGRect(x: clampedX, y: clampedY, width: sz.width, height: sz.height)
            } else {
                screenRect = computeStickyNotePreviewRect(from: start, to: end)
            }
            let contentRect = screenRect.applying(anchorTransform.screenToContent)
            let note = StickyNoteAnnotation(rect: contentRect, style: stickyNoteStyle, author: .user)
            onStickyNoteCreated?(note)

        case .cancelled:
            activeStickyNoteStartScreen = nil
            livePreviewView.activeStickyNotePreviewRect = nil
            livePreviewView.setNeedsDisplay()
        }
    }

    private func computeStickyNotePreviewRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        let minW = StickyNoteAnnotation.minSize.width
        let minH = StickyNoteAnnotation.minSize.height
        let rawW = abs(end.x - start.x)
        let rawH = abs(end.y - start.y)
        let w = max(rawW, minW)
        let h = max(rawH, minH)
        let x = end.x >= start.x ? start.x : (start.x - w)
        let y = end.y >= start.y ? start.y : (start.y - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 仅供单元测试核查激光笔 GPU 渲染层状态（internal）。
    var testLaserOverlayView: UIView { laserOverlayView }

    func bringStickyNoteToFront(id: UUID) {
        if let view = stickyNoteViews[id] {
            anchoredContentContainer.bringSubviewToFront(view)
        }
    }

    private func resolvedStickyNotePKTool() -> (tool: PKTool, allowInk: Bool) {
        switch activeTool {
        case .pen, .highlighter:
            let inkColor = brush.color.uiColor.withAlphaComponent(brush.brushKind == .highlighter ? min(max(CGFloat(brush.color.alpha), 0.35), 0.55) : CGFloat(brush.color.alpha))
            return (PKInkingTool(brush.pkInkType, color: inkColor, width: brush.lineWidth), true)
        case .eraser:
            let type: PKEraserTool.EraserType = (eraserMode == .wholeStroke) ? .vector : .bitmap
            return (PKEraserTool(type, width: max(4, eraserWidth)), true)
        case .lasso:
            return (PKLassoTool(), true)
        case .stickyNote:
            let inkColor = brush.color.uiColor
            return (PKInkingTool(brush.pkInkType, color: inkColor, width: brush.lineWidth), true)
        case .tape, .laser, .text, .hand:
            return (PKInkingTool(brush.pkInkType, color: brush.color.uiColor, width: brush.lineWidth), false)
        }
    }

    private func syncStickyNoteTools() {
        let resolved = resolvedStickyNotePKTool()
        for view in stickyNoteViews.values {
            view.applyTool(resolved.tool, drawingPolicy: .pencilOnly, allowInkInput: resolved.allowInk)
        }
    }

    func focusTextBox(id: UUID) {
        textViews[id]?.focusEditor()
    }

    // MARK: - 锚定视图同步与容器裁剪

    private func applyAnchorClipMask() {
        if anchorTransform.isGlobalBlackboard || anchorTransform.visibleContainerClipRect.isEmpty {
            anchoredContentContainer.layer.mask = nil
            return
        }
        let maskLayer = CAShapeLayer()
        maskLayer.path = UIBezierPath(rect: anchorTransform.visibleContainerClipRect).cgPath
        anchoredContentContainer.layer.mask = maskLayer
    }

    private func syncTapeViews() {
        let ids = Set(currentTapes.map(\.id))
        for (id, view) in tapeViews where !ids.contains(id) {
            view.removeFromSuperview()
            tapeViews.removeValue(forKey: id)
        }
        for tape in currentTapes {
            let screenRect = scrollLayout.displayed(tape.rect, id: tape.id).applying(anchorTransform.contentToScreen)
            if let existing = tapeViews[tape.id] {
                existing.annotation = tape
                existing.frame = screenRect
            } else {
                let view = TapeStripView(annotation: tape)
                view.frame = screenRect
                view.onTapToggle = { [weak self] id in self?.onTapeToggled?(id) }
                view.onDeleteRequested = { [weak self] id in self?.onTapeDeleted?(id) }
                anchoredContentContainer.addSubview(view)
                tapeViews[tape.id] = view
            }
            if let view = tapeViews[tape.id] { scrollLayout.mask(view, id: tape.id, transform: anchorTransform.contentToScreen) }
        }
    }

    private func syncTextViews() {
        let ids = Set(currentTextBoxes.map(\.id))
        for (id, view) in textViews where !ids.contains(id) {
            view.removeFromSuperview()
            textViews.removeValue(forKey: id)
        }
        for box in currentTextBoxes {
            let screenRect = scrollLayout.displayed(box.rect, id: box.id).applying(anchorTransform.contentToScreen)
            if let existing = textViews[box.id] {
                existing.updateAnnotation(box)
                existing.frame = screenRect
            } else {
                let view = TextAnnotationItemView(annotation: box)
                view.frame = screenRect
                view.onChanged = { [weak self] updated in
                    self?.onTextBoxChanged?(updated)
                }
                view.onDelete = { [weak self] id in
                    self?.onTextBoxDeleted?(id)
                }
                view.onMovedScreenFrame = { [weak self] id, movedScreenRect in
                    guard let self, var target = self.currentTextBoxes.first(where: { $0.id == id }) else { return }
                    target.rect = self.scrollLayout.stored(movedScreenRect.applying(self.anchorTransform.screenToContent), id: id)
                    self.onTextBoxChanged?(target)
                }
                anchoredContentContainer.addSubview(view)
                textViews[box.id] = view
            }
            if let view = textViews[box.id] { scrollLayout.mask(view, id: box.id, transform: anchorTransform.contentToScreen) }
        }
    }

    private func syncStickyNoteViews() {
        let ids = Set(currentStickyNotes.map(\.id))
        for (id, view) in stickyNoteViews where !ids.contains(id) {
            view.removeFromSuperview()
            stickyNoteViews.removeValue(forKey: id)
        }
        let scale = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
        let resolvedTool = resolvedStickyNotePKTool()
        for note in currentStickyNotes {
            let screenRect = scrollLayout.displayed(note.rect, id: note.id).applying(anchorTransform.contentToScreen)
            if let existing = stickyNoteViews[note.id] {
                existing.update(annotation: note, screenFrame: screenRect, scale: scale)
                existing.applyTool(resolvedTool.tool, drawingPolicy: .pencilOnly, allowInkInput: resolvedTool.allowInk)
            } else {
                let view = StickyNoteCardView(annotation: note, scale: scale)
                view.frame = view.resolvedDisplayFrame(fromUnpeeledScreenFrame: screenRect, isPeeled: note.isPeeled)
                view.applyTool(resolvedTool.tool, drawingPolicy: .pencilOnly, allowInkInput: resolvedTool.allowInk)
                view.onAnnotationChanged = { [weak self] updated, actionName in
                    self?.onStickyNoteChanged?(updated, actionName)
                }
                view.onTogglePeel = { [weak self] id in
                    self?.onStickyNotePeeledToggled?(id)
                }
                view.onDelete = { [weak self] id in
                    self?.onStickyNoteDeleted?(id)
                }
                view.onBringToFront = { [weak self] id in
                    self?.bringStickyNoteToFront(id: id)
                    self?.onStickyNoteBroughtToFront?(id)
                }
                view.onCommittedScreenFrame = { [weak self] id, movedScreenRect, actionName in
                    guard let self, var target = self.currentStickyNotes.first(where: { $0.id == id }) else { return }
                    let contentRect = self.scrollLayout.stored(movedScreenRect.applying(self.anchorTransform.screenToContent), id: id)
                    target.rect = CGRect(
                        x: contentRect.origin.x,
                        y: contentRect.origin.y,
                        width: min(max(contentRect.width, StickyNoteAnnotation.minSize.width), StickyNoteAnnotation.maxWidth),
                        height: min(max(contentRect.height, StickyNoteAnnotation.minSize.height), StickyNoteAnnotation.maxHeight)
                    )
                    target.updatedAt = Date()
                    self.onStickyNoteChanged?(target, actionName)
                }
                anchoredContentContainer.addSubview(view)
                view.setNeedsLayout()
                view.layoutIfNeeded()
                stickyNoteViews[note.id] = view
            }
            if let view = stickyNoteViews[note.id] {
                scrollLayout.mask(view, id: note.id, transform: anchorTransform.contentToScreen)
            }
        }
    }

    private func relayoutAnchoredItems() {
        for tape in currentTapes {
            scrollLayout.place(tapeViews[tape.id], id: tape.id, rect: tape.rect, transform: anchorTransform.contentToScreen)
        }
        for box in currentTextBoxes {
            scrollLayout.place(textViews[box.id], id: box.id, rect: box.rect, transform: anchorTransform.contentToScreen)
        }
        let scale = max(hypot(anchorTransform.contentToScreen.a, anchorTransform.contentToScreen.b), 0.1)
        for note in currentStickyNotes {
            guard let view = stickyNoteViews[note.id] else { continue }
            let screenRect = scrollLayout.displayed(note.rect, id: note.id).applying(anchorTransform.contentToScreen)
            view.updateScreenFrameOnly(screenRect, scale: scale)
            scrollLayout.mask(view, id: note.id, transform: anchorTransform.contentToScreen)
        }
    }
}
