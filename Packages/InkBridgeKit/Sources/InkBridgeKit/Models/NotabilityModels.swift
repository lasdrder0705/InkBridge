import CoreGraphics
import Foundation

// MARK: - 文档类型

/// 墨页支持的文档载体类型。
public enum NoteDocumentType: String, Codable, Hashable, Sendable, CaseIterable {
    case paper
    case pdf
    case htmlBundle
    case htmlLiveURL

    /// 用于书架微标与界面的中文显示名称。
    public var displayName: String {
        switch self {
        case .paper: return "纸张笔记"
        case .pdf: return "PDF 讲义"
        case .htmlBundle: return "离线 HTML 课件"
        case .htmlLiveURL: return "局域网实时课件"
        }
    }

    /// 紧凑类型标签（用于卡片角标）。
    public var badgeLabel: String {
        switch self {
        case .paper: return "笔记"
        case .pdf: return "PDF"
        case .htmlBundle: return "HTML"
        case .htmlLiveURL: return "实时"
        }
    }

    /// 是否为交互式 HTML 载体。
    public var isHTMLBased: Bool {
        self == .htmlBundle || self == .htmlLiveURL
    }
}

// MARK: - 颜色模型

/// 跨平台可序列化的 RGBA / Hex 墨水颜色。
public struct InkColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = Self.clamp01(red)
        self.green = Self.clamp01(green)
        self.blue = Self.clamp01(blue)
        self.alpha = Self.clamp01(alpha)
    }

    /// 支持 `#RGB`、`#RRGGBB`、`#RRGGBBAA`（有无 `#` 前缀均可）。
    public init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard let value = UInt64(cleaned, radix: 16) else { return nil }

        switch cleaned.count {
        case 3:
            let r = Double((value >> 8) & 0xF) / 15.0
            let g = Double((value >> 4) & 0xF) / 15.0
            let b = Double(value & 0xF) / 15.0
            self.init(red: r, green: g, blue: b, alpha: 1.0)
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b, alpha: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b, alpha: a)
        default:
            return nil
        }
    }

    /// 导出标准大写 Hex 字符串（当 alpha < 1 时附带 2 位透明度）。
    public var hexString: String {
        let r = Int(round(red * 255.0))
        let g = Int(round(green * 255.0))
        let b = Int(round(blue * 255.0))
        let a = Int(round(alpha * 255.0))
        if a < 255 {
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func clamp01(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }

    // 经典克制色板预设
    public static let graphite = InkColor(red: 0.11, green: 0.12, blue: 0.14)
    public static let notabilityBlue = InkColor(red: 0.118, green: 0.471, blue: 1.0)
    public static let crimson = InkColor(red: 0.863, green: 0.149, blue: 0.149)
    public static let emerald = InkColor(red: 0.02, green: 0.588, blue: 0.412)
    public static let amberHighlighter = InkColor(red: 0.996, green: 0.878, blue: 0.278, alpha: 0.42)
    public static let cyanHighlighter = InkColor(red: 0.404, green: 0.847, blue: 0.996, alpha: 0.38)
    public static let laserRed = InkColor(red: 0.937, green: 0.267, blue: 0.267)
    public static let warmPaper = InkColor(red: 0.984, green: 0.984, blue: 0.976)
    public static let gridLine = InkColor(red: 0.84, green: 0.86, blue: 0.89, alpha: 0.72)
}

// MARK: - 收藏笔条（FavoriteToolSlot，最多 12 槽）

/// 支持的书写与标注笔刷种类（对齐经典 Notability 工具体系）。
public enum ToolBrushKind: String, Codable, Hashable, Sendable, CaseIterable {
    case fountainPen
    case ballpoint
    case monoline
    case pencil
    case highlighter
    case watercolor
    case crayon
    case reed
}

/// 线条虚实样式。
public enum StrokeDashStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case solid
    case dashed
    case dotted

    /// CoreGraphics / Canvas 虚线模式数组（相对于线宽的倍数值）。
    public func dashPattern(forLineWidth lineWidth: Double) -> [Double] {
        let width = max(lineWidth, 1.0)
        switch self {
        case .solid:
            return []
        case .dashed:
            return [width * 3.5, width * 2.2]
        case .dotted:
            return [width * 0.2, width * 2.0]
        }
    }
}

/// 左侧悬浮收藏笔条的单个预设槽。
public struct FavoriteToolSlot: Codable, Hashable, Sendable, Identifiable {
    /// 经典 Notability 左侧收藏笔条上限（12 槽）。
    public static let maxSlotCount = 12
    public static let minLineWidth: Double = 0.3
    public static let maxLineWidth: Double = 40.0

    public var id: UUID
    public var label: String
    public var brushKind: ToolBrushKind
    public var color: InkColor
    public var lineWidth: Double
    public var isPressureSensitive: Bool
    public var dashStyle: StrokeDashStyle

    public init(
        id: UUID = UUID(),
        label: String = "",
        brushKind: ToolBrushKind,
        color: InkColor,
        lineWidth: Double,
        isPressureSensitive: Bool = true,
        dashStyle: StrokeDashStyle = .solid
    ) {
        self.id = id
        self.label = label
        self.brushKind = brushKind
        self.color = color
        self.lineWidth = min(max(lineWidth, Self.minLineWidth), Self.maxLineWidth)
        self.isPressureSensitive = isPressureSensitive
        self.dashStyle = dashStyle
    }

    /// 经典开箱 6 支常用笔预设（黑细压感笔、蓝标准压感笔、红批注笔、绿等宽笔、黄荧光笔、青荧光笔）。
    public static let classicDefaults: [FavoriteToolSlot] = [
        FavoriteToolSlot(label: "石墨钢笔", brushKind: .ballpoint, color: .graphite, lineWidth: 2.0, isPressureSensitive: true, dashStyle: .solid),
        FavoriteToolSlot(label: "墨页蓝笔", brushKind: .ballpoint, color: .notabilityBlue, lineWidth: 2.2, isPressureSensitive: true, dashStyle: .solid),
        FavoriteToolSlot(label: "朱红批注", brushKind: .ballpoint, color: .crimson, lineWidth: 2.0, isPressureSensitive: false, dashStyle: .solid),
        FavoriteToolSlot(label: "辅助虚线", brushKind: .monoline, color: .emerald, lineWidth: 2.0, isPressureSensitive: false, dashStyle: .dashed),
        FavoriteToolSlot(label: "暖黄荧光", brushKind: .highlighter, color: .amberHighlighter, lineWidth: 16.0, isPressureSensitive: false, dashStyle: .solid),
        FavoriteToolSlot(label: "浅青荧光", brushKind: .highlighter, color: .cyanHighlighter, lineWidth: 16.0, isPressureSensitive: false, dashStyle: .solid)
    ]
}

/// 收藏笔条集合状态管理（严格限制 12 槽以内）。
public struct FavoriteToolBarCollection: Codable, Hashable, Sendable {
    public private(set) var slots: [FavoriteToolSlot]
    public var activeSlotID: UUID?
    public var isCollapsed: Bool
    /// 停靠在屏幕左侧的纵向比例位置（0.15 ~ 0.85）。
    public var verticalPositionRatio: Double

    public init(
        slots: [FavoriteToolSlot] = FavoriteToolSlot.classicDefaults,
        activeSlotID: UUID? = nil,
        isCollapsed: Bool = false,
        verticalPositionRatio: Double = 0.5
    ) {
        let clamped = Array(slots.prefix(FavoriteToolSlot.maxSlotCount))
        self.slots = clamped
        self.activeSlotID = activeSlotID ?? clamped.first?.id
        self.isCollapsed = isCollapsed
        self.verticalPositionRatio = min(max(verticalPositionRatio, 0.15), 0.85)
    }

    public var isFull: Bool {
        slots.count >= FavoriteToolSlot.maxSlotCount
    }

    @discardableResult
    public mutating func addSlot(_ slot: FavoriteToolSlot) -> Bool {
        guard slots.count < FavoriteToolSlot.maxSlotCount else { return false }
        slots.append(slot)
        activeSlotID = slot.id
        return true
    }

    public mutating func updateSlot(_ slot: FavoriteToolSlot) {
        guard let index = slots.firstIndex(where: { $0.id == slot.id }) else { return }
        slots[index] = slot
    }

    public mutating func removeSlot(id: UUID) {
        slots.removeAll { $0.id == id }
        if activeSlotID == id {
            activeSlotID = slots.first?.id
        }
    }

    public mutating func moveSlot(from sourceIndex: Int, to destinationIndex: Int) {
        guard slots.indices.contains(sourceIndex) else { return }
        let target = min(max(destinationIndex, 0), slots.count - 1)
        guard sourceIndex != target else { return }
        let element = slots.remove(at: sourceIndex)
        slots.insert(element, at: target)
    }
}

// MARK: - Apple Pencil Pro 手势偏好设置

/// Apple Pencil Pro 手势可映射的操作。
public enum PencilGestureAction: String, Codable, Hashable, Sendable, CaseIterable {
    case followSystem
    case showRadialPalette
    case switchToEraser
    case switchToPreviousTool
    case toggleLaserPointer
    case toggleTape
    case toggleAIAssistant
    case undo
    case redo
    case disabled
}

/// 笔尖停顿吸附模式。
public enum PencilHoldSnapMode: String, Codable, Hashable, Sendable, CaseIterable {
    case geometricShapes
    case straightLinesOnly
    case off
}

/// Apple Pencil Pro（轻捏 / 双击 / 停顿吸附 / 长按）完整手势偏好配置。
public struct PencilGesturePreferences: Codable, Hashable, Sendable {
    /// 是否全局跟随 iPadOS 系统 Apple Pencil 设置。
    public var followSystemSettings: Bool
    /// Apple Pencil Pro 轻捏（Squeeze）自定义动作。
    public var squeezeAction: PencilGestureAction
    /// 长捏 Apple Pencil Pro 笔杆时临时擦除，松开恢复原工具。独立于轻捏和笔尖长按。
    public var holdToEraseEnabled: Bool
    /// Apple Pencil 双击（Double-Tap）自定义动作。
    public var doubleTapAction: PencilGestureAction
    /// 绘制末尾停顿吸附几何图形模式。
    public var holdToSnapMode: PencilHoldSnapMode
    /// 触发图形吸附的停顿时长（秒，范围 0.2 ~ 1.5s）。
    public var holdToSnapDelaySeconds: Double
    /// 笔尖长按动作（例如激活激光笔或召唤 AI 框选）。
    public var longPressAction: PencilGestureAction
    /// 轻捏与图形吸附时是否启用触觉反馈（Haptics）。
    public var enableHapticFeedback: Bool
    /// 是否启用 Apple Pencil 悬停预览。
    public var enableHoverPreview: Bool

    public init(
        followSystemSettings: Bool = false,
        squeezeAction: PencilGestureAction = .showRadialPalette,
        holdToEraseEnabled: Bool = true,
        doubleTapAction: PencilGestureAction = .switchToEraser,
        holdToSnapMode: PencilHoldSnapMode = .geometricShapes,
        holdToSnapDelaySeconds: Double = 0.75,
        longPressAction: PencilGestureAction = .toggleLaserPointer,
        enableHapticFeedback: Bool = true,
        enableHoverPreview: Bool = true
    ) {
        self.followSystemSettings = followSystemSettings
        self.squeezeAction = squeezeAction
        self.holdToEraseEnabled = holdToEraseEnabled
        self.doubleTapAction = doubleTapAction
        self.holdToSnapMode = holdToSnapMode
        self.holdToSnapDelaySeconds = min(max(holdToSnapDelaySeconds, 0.2), 1.5)
        self.longPressAction = longPressAction
        self.enableHapticFeedback = enableHapticFeedback
        self.enableHoverPreview = enableHoverPreview
    }

    /// 旧版偏好没有长捏开关。升级时只补该项，保留已配置的轻捏、双击和笔尖手势。
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            followSystemSettings: values.decode(Bool.self, forKey: .followSystemSettings),
            squeezeAction: values.decode(PencilGestureAction.self, forKey: .squeezeAction),
            holdToEraseEnabled: values.decodeIfPresent(Bool.self, forKey: .holdToEraseEnabled) ?? true,
            doubleTapAction: values.decode(PencilGestureAction.self, forKey: .doubleTapAction),
            holdToSnapMode: values.decode(PencilHoldSnapMode.self, forKey: .holdToSnapMode),
            holdToSnapDelaySeconds: values.decode(Double.self, forKey: .holdToSnapDelaySeconds),
            longPressAction: values.decode(PencilGestureAction.self, forKey: .longPressAction),
            enableHapticFeedback: values.decode(Bool.self, forKey: .enableHapticFeedback),
            enableHoverPreview: values.decode(Bool.self, forKey: .enableHoverPreview)
        )
    }

    /// 实际生效的轻捏动作（考虑「跟随系统」总开关）。
    public var effectiveSqueezeAction: PencilGestureAction {
        followSystemSettings ? .followSystem : squeezeAction
    }

    /// 实际生效的双击动作（考虑「跟随系统」总开关）。
    public var effectiveDoubleTapAction: PencilGestureAction {
        followSystemSettings ? .followSystem : doubleTapAction
    }

    /// 实际生效的长按动作。
    public var effectiveLongPressAction: PencilGestureAction {
        followSystemSettings ? .followSystem : longPressAction
    }
}

// MARK: - 胶带遮挡、文本框、固定 AI 卡片、激光笔、纸张样式

/// 复习胶带视觉花纹样式。
public enum TapeStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case classicCream
    case blueprintGrid
    case stripedAmber
    case slateMinimal
    case sageDot
}

/// 锚定在页面/课件坐标上的复习遮挡胶带（点按揭开/重新盖上）。
public struct TapeAnnotation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var rect: CGRect
    public var style: TapeStyle
    public var isRevealed: Bool
    public var label: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        rect: CGRect,
        style: TapeStyle = .classicCream,
        isRevealed: Bool = false,
        label: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.rect = rect
        self.style = style
        self.isRevealed = isRevealed
        self.label = label
        self.createdAt = createdAt
    }

    public mutating func toggleReveal() {
        isRevealed.toggle()
    }
}

/// 锚定在画布坐标上的文本框注释。
public struct TextAnnotation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var rect: CGRect
    public var text: String
    public var fontSize: Double
    public var fontName: String
    public var textColor: InkColor
    public var backgroundColor: InkColor?
    public var isBold: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        rect: CGRect,
        text: String,
        fontSize: Double = 16.0,
        fontName: String = "PingFangSC-Regular",
        textColor: InkColor = .graphite,
        backgroundColor: InkColor? = nil,
        isBold: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.rect = rect
        self.text = text
        self.fontSize = min(max(fontSize, 8.0), 96.0)
        self.fontName = fontName
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.isBold = isBold
        self.createdAt = createdAt
    }
}

/// 贴入画布的 AI 卡片展示模式。
public enum PinnedAICardDisplayMode: String, Codable, Hashable, Sendable, CaseIterable {
    case fullCard
    case standaloneAsset
}

/// 贴入画布并随章节滚动锚定的 AI 解析/图像卡片。
public struct PinnedAICard: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var rect: CGRect
    public var title: String
    public var recognizedExpressionLatex: String
    public var finalAnswerLatex: String
    public var renderedHTML: String
    public var isCollapsed: Bool
    public var createdAt: Date
    public var displayMode: PinnedAICardDisplayMode
    public var assetKind: String?
    public var plotSpec: AIPlotSpec?
    public var parameterValues: [String: Double]?
    public var cardTheme: AIMathCardTheme?
    public var geometrySpec: GeometrySpec?
    public var geometryState: GeometryState?
    public var geometryStaticSVG: String?

    public init(
        id: UUID = UUID(),
        rect: CGRect,
        title: String,
        recognizedExpressionLatex: String,
        finalAnswerLatex: String,
        renderedHTML: String,
        isCollapsed: Bool = false,
        createdAt: Date = Date(),
        displayMode: PinnedAICardDisplayMode = .fullCard,
        assetKind: String? = nil,
        plotSpec: AIPlotSpec? = nil,
        parameterValues: [String: Double]? = nil,
        cardTheme: AIMathCardTheme? = nil,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        geometryStaticSVG: String? = nil
    ) {
        self.id = id
        self.rect = rect
        self.title = title
        self.recognizedExpressionLatex = recognizedExpressionLatex
        self.finalAnswerLatex = finalAnswerLatex
        self.renderedHTML = renderedHTML
        self.isCollapsed = isCollapsed
        self.createdAt = createdAt
        self.displayMode = displayMode
        self.assetKind = assetKind
        self.plotSpec = plotSpec
        self.parameterValues = parameterValues
        self.cardTheme = cardTheme
        self.geometrySpec = geometrySpec
        self.geometryState = geometryState
        self.geometryStaticSVG = geometryStaticSVG
    }

    public var resolvedCardTheme: AIMathCardTheme {
        if let cardTheme { return cardTheme }
        return renderedHTML.contains("data-theme=\"dark\"") ? .dark : .light
    }

    /// 是否承载动态二维几何构造（独立几何卡或包含几何规格的解析卡）。
    public var isDynamicGeometryCard: Bool {
        geometrySpec != nil
            || plotSpec?.geometrySpec != nil
            || assetKind == AIStandaloneAssetKind.geometry.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case id, rect, title, recognizedExpressionLatex, finalAnswerLatex
        case renderedHTML, isCollapsed, createdAt, displayMode, assetKind
        case plotSpec, parameterValues, cardTheme
        case geometrySpec, geometryState, geometryStaticSVG
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        rect = try c.decode(CGRect.self, forKey: .rect)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        recognizedExpressionLatex = try c.decodeIfPresent(String.self, forKey: .recognizedExpressionLatex) ?? ""
        finalAnswerLatex = try c.decodeIfPresent(String.self, forKey: .finalAnswerLatex) ?? ""
        renderedHTML = try c.decodeIfPresent(String.self, forKey: .renderedHTML) ?? ""
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        displayMode = (try? c.decodeIfPresent(PinnedAICardDisplayMode.self, forKey: .displayMode)) ?? .fullCard
        assetKind = try c.decodeIfPresent(String.self, forKey: .assetKind)
        plotSpec = try c.decodeIfPresent(AIPlotSpec.self, forKey: .plotSpec)
        parameterValues = try c.decodeIfPresent([String: Double].self, forKey: .parameterValues)
        cardTheme = try? c.decodeIfPresent(AIMathCardTheme.self, forKey: .cardTheme)
        geometrySpec = try? c.decodeIfPresent(GeometrySpec.self, forKey: .geometrySpec)
        geometryState = try? c.decodeIfPresent(GeometryState.self, forKey: .geometryState)
        geometryStaticSVG = try? c.decodeIfPresent(String.self, forKey: .geometryStaticSVG)
    }
}

/// 激光笔模式。
public enum LaserPointerMode: String, Codable, Hashable, Sendable, CaseIterable {
    case dot
    case trail
}

/// 激光笔演示配置。
public struct LaserSettings: Codable, Hashable, Sendable {
    public var mode: LaserPointerMode
    public var color: InkColor
    public var dotDiameter: Double
    public var trailFadeDurationSeconds: Double
    public var showOuterHalo: Bool

    public init(
        mode: LaserPointerMode = .trail,
        color: InkColor = .laserRed,
        dotDiameter: Double = 14.0,
        trailFadeDurationSeconds: Double = 1.4,
        showOuterHalo: Bool = true
    ) {
        self.mode = mode
        self.color = color
        self.dotDiameter = min(max(dotDiameter, 6.0), 36.0)
        self.trailFadeDurationSeconds = min(max(trailFadeDurationSeconds, 0.3), 5.0)
        self.showOuterHalo = showOuterHalo
    }
}

/// 纸张网格/纹理模板。
public enum PaperPattern: String, Codable, Hashable, Sendable, CaseIterable {
    case plain
    case ruled
    case grid
    case dotted
    case cornell
}

/// 纸张版面方向。
public enum PaperOrientation: String, Codable, Hashable, Sendable, CaseIterable {
    case portrait
    case landscape
}

/// 纸张笔记背景样式。
public struct PaperStyle: Codable, Hashable, Sendable {
    public var pattern: PaperPattern
    public var lineSpacing: Double
    public var backgroundColor: InkColor
    public var lineColor: InkColor
    public var showLeftMargin: Bool
    public var orientation: PaperOrientation

    public init(
        pattern: PaperPattern = .ruled,
        lineSpacing: Double = 28.0,
        backgroundColor: InkColor = .warmPaper,
        lineColor: InkColor = .gridLine,
        showLeftMargin: Bool = false,
        orientation: PaperOrientation = .portrait
    ) {
        self.pattern = pattern
        self.lineSpacing = min(max(lineSpacing, 12.0), 64.0)
        self.backgroundColor = backgroundColor
        self.lineColor = lineColor
        self.showLeftMargin = showLeftMargin
        self.orientation = orientation
    }

    public static let classicWarmRuled = PaperStyle()
    public static let mathGrid = PaperStyle(pattern: .grid, lineSpacing: 24.0)
    public static let blankWhite = PaperStyle(pattern: .plain, backgroundColor: InkColor(red: 1, green: 1, blue: 1))
}

// MARK: - 可揭开纸质便签（Sticky Note，支持手写笔迹归属与翻折揭开）

/// 5 款克制高级的纸墨风便签纸张质感配色（零 AI 霓虹味、零 emoji）。
public enum StickyNotePaperStyle: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case warmButter
    case sageMint
    case skyMist
    case blushPeach
    case ivoryGrid

    public var id: String { rawValue }

    /// 容错解析（支持 camelCase / snake_case / 中文别名，回退 `.warmButter`）。
    public static func parse(_ raw: String?) -> StickyNotePaperStyle {
        guard let raw else { return .warmButter }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "warmbutter", "butter", "yellow", "warm", "暖鹅黄", "鹅黄", "浅黄":
            return .warmButter
        case "sagemint", "sage", "mint", "green", "淡竹青", "竹青", "浅绿":
            return .sageMint
        case "skymist", "sky", "mist", "blue", "浅晴蓝", "晴蓝", "浅蓝":
            return .skyMist
        case "blushpeach", "blush", "peach", "pink", "浅桃粉", "桃粉", "浅粉":
            return .blushPeach
        case "ivorygrid", "ivory", "grid", "white", "象牙方格", "方格", "象牙白":
            return .ivoryGrid
        default:
            return .warmButter
        }
    }

    public var chineseLabel: String {
        switch self {
        case .warmButter: return "暖鹅黄"
        case .sageMint: return "淡竹青"
        case .skyMist: return "浅晴蓝"
        case .blushPeach: return "浅桃粉"
        case .ivoryGrid: return "象牙方格"
        }
    }

    /// 是否采用方格工程纸底纹（其余 4 款为细腻横线底纹）。
    public var isGridPattern: Bool {
        self == .ivoryGrid
    }

    /// 不透明温润便签纸面底色。
    public var paperColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.992, green: 0.965, blue: 0.863) // #FDF6DC
        case .sageMint:   return InkColor(red: 0.918, green: 0.957, blue: 0.925) // #EAF4EC
        case .skyMist:    return InkColor(red: 0.918, green: 0.949, blue: 0.980) // #EAF2FA
        case .blushPeach: return InkColor(red: 0.984, green: 0.941, blue: 0.925) // #FBF0EC
        case .ivoryGrid:  return InkColor(red: 0.980, green: 0.973, blue: 0.949) // #FAF8F2
        }
    }

    /// 顶部半透明压条（胶带感页眉）底色。
    public var headerTapeColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.953, green: 0.902, blue: 0.706) // #F3E6B4
        case .sageMint:   return InkColor(red: 0.827, green: 0.906, blue: 0.847) // #D3E7D8
        case .skyMist:    return InkColor(red: 0.827, green: 0.890, blue: 0.961) // #D3E3F5
        case .blushPeach: return InkColor(red: 0.949, green: 0.867, blue: 0.839) // #F2DDD6
        case .ivoryGrid:  return InkColor(red: 0.925, green: 0.910, blue: 0.863) // #ECE8DC
        }
    }

    /// 细微横线或方格线颜色。
    public var ruleLineColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.855, green: 0.796, blue: 0.588, alpha: 0.52)
        case .sageMint:   return InkColor(red: 0.678, green: 0.792, blue: 0.706, alpha: 0.50)
        case .skyMist:    return InkColor(red: 0.682, green: 0.773, blue: 0.882, alpha: 0.50)
        case .blushPeach: return InkColor(red: 0.855, green: 0.729, blue: 0.690, alpha: 0.48)
        case .ivoryGrid:  return InkColor(red: 0.788, green: 0.769, blue: 0.710, alpha: 0.50)
        }
    }

    /// 便签纸张边缘细描边。
    public var borderColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.847, green: 0.780, blue: 0.541) // #D8C78A
        case .sageMint:   return InkColor(red: 0.663, green: 0.780, blue: 0.694) // #A9C7B1
        case .skyMist:    return InkColor(red: 0.659, green: 0.753, blue: 0.863) // #A8C0DC
        case .blushPeach: return InkColor(red: 0.843, green: 0.706, blue: 0.663) // #D7B4A9
        case .ivoryGrid:  return InkColor(red: 0.780, green: 0.757, blue: 0.690) // #C7C1B0
        }
    }

    /// 右下角卷边折角背面纸色。
    public var foldBackColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.929, green: 0.878, blue: 0.678)
        case .sageMint:   return InkColor(red: 0.784, green: 0.875, blue: 0.808)
        case .skyMist:    return InkColor(red: 0.776, green: 0.855, blue: 0.941)
        case .blushPeach: return InkColor(red: 0.922, green: 0.820, blue: 0.784)
        case .ivoryGrid:  return InkColor(red: 0.886, green: 0.867, blue: 0.816)
        }
    }

    /// 克制高对比度顶栏文字与图标主色。
    public var inkAccentColor: InkColor {
        switch self {
        case .warmButter: return InkColor(red: 0.490, green: 0.369, blue: 0.110)
        case .sageMint:   return InkColor(red: 0.165, green: 0.388, blue: 0.275)
        case .skyMist:    return InkColor(red: 0.153, green: 0.329, blue: 0.545)
        case .blushPeach: return InkColor(red: 0.545, green: 0.271, blue: 0.227)
        case .ivoryGrid:  return InkColor(red: 0.322, green: 0.306, blue: 0.263)
        }
    }

    /// 切换到下一款纸色。
    public var nextStyle: StickyNotePaperStyle {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .warmButter }
        return all[(idx + 1) % all.count]
    }
}

/// 便签创建者身份。
public enum StickyNoteAuthor: String, Codable, Hashable, Sendable {
    case user
    case skydive
}

/// 向便签追加手写笔迹时的输入坐标系约定。
public enum StickyNoteStrokeCoordinateSpace: String, Codable, Hashable, Sendable {
    /// 便签写作纸面局部坐标：原点 `(0, 0)` 位于顶部 `32pt` 压条正下方的纸面左上角，宽高为 `note.writableSize`。
    case localBody
    /// 当前画布视口屏幕坐标：写入时自动换算至目标便签的写作纸面局部坐标。
    case viewport
}

/// 贴在 HTML 课件或纸张/PDF 书页上的拟真可揭开便签（Sticky Note）：
/// - `rect` 锚定在文档/页面内容坐标，随滚动和缩放严丝合缝；
/// - `drawingData` 保存原生 `PKDrawing.dataRepresentation()`（写作纸面局部坐标，原点在 `headerHeight` 之下），
///   便签移动、缩放或揭开/盖回时，手写笔迹与纸张整体联动，绝不残留在底页；
/// - `isPeeled == true` 时收起翻折成贴在原锚点顶部的紧凑胶条（约 `35pt` 高），100% 露出底层书页文字。
public struct StickyNoteAnnotation: Codable, Hashable, Sendable, Identifiable {
    public static let headerHeight: CGFloat = 32.0
    public static let peeledStripHeight: CGFloat = 35.0
    public static let defaultSize = CGSize(width: 280.0, height: 224.0)
    public static let minSize = CGSize(width: 176.0, height: 132.0)
    public static let maxWidth: CGFloat = 680.0
    public static let maxHeight: CGFloat = 960.0

    public var id: UUID
    public var rect: CGRect
    public var style: StickyNotePaperStyle
    public var title: String?
    public var typedText: String
    /// 原生 `PKDrawing.dataRepresentation()`，存用户或 Skydive 写在这张便签上的局部坐标手写笔迹。
    public var drawingData: Data
    /// `false` 贴平覆盖；`true` 揭开翻起露出底下书页原文。
    public var isPeeled: Bool
    public var author: StickyNoteAuthor
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        rect: CGRect,
        style: StickyNotePaperStyle = .warmButter,
        title: String? = nil,
        typedText: String = "",
        drawingData: Data = Data(),
        isPeeled: Bool = false,
        author: StickyNoteAuthor = .user,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.rect = CGRect(
            x: rect.origin.x,
            y: rect.origin.y,
            width: min(max(rect.width, Self.minSize.width), Self.maxWidth),
            height: min(max(rect.height, Self.minSize.height), Self.maxHeight)
        )
        self.style = style
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.typedText = typedText
        self.drawingData = drawingData
        self.isPeeled = isPeeled
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, rect, style, title, typedText, drawingData, isPeeled, author, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let rawRect = try c.decode(CGRect.self, forKey: .rect)
        rect = CGRect(
            x: rawRect.origin.x,
            y: rawRect.origin.y,
            width: min(max(rawRect.width, Self.minSize.width), Self.maxWidth),
            height: min(max(rawRect.height, Self.minSize.height), Self.maxHeight)
        )
        style = (try? c.decodeIfPresent(StickyNotePaperStyle.self, forKey: .style)) ?? .warmButter
        let rawTitle = try c.decodeIfPresent(String.self, forKey: .title)?.trimmingCharacters(in: .whitespacesAndNewlines)
        title = (rawTitle?.isEmpty == false) ? rawTitle : nil
        typedText = try c.decodeIfPresent(String.self, forKey: .typedText) ?? ""
        drawingData = try c.decodeIfPresent(Data.self, forKey: .drawingData) ?? Data()
        isPeeled = try c.decodeIfPresent(Bool.self, forKey: .isPeeled) ?? false
        author = (try? c.decodeIfPresent(StickyNoteAuthor.self, forKey: .author)) ?? .user
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        createdAt = created
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? created
    }

    /// 写作纸面局部可用区域尺寸（扣除顶部 `32pt` 胶条页眉高度）。
    public var writableSize: CGSize {
        CGSize(
            width: max(rect.width, Self.minSize.width),
            height: max(rect.height - Self.headerHeight, Self.minSize.height - Self.headerHeight)
        )
    }

    /// 便签在揭开态胶条与顶栏中的可读标题摘要。
    public var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let firstLine = typedText
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) {
            return String(firstLine.prefix(18))
        }
        if !drawingData.isEmpty {
            return author == .skydive ? "Skydive 推导便签" : "手写便签"
        }
        return author == .skydive ? "Skydive 便签" : "便签"
    }

    /// 切换揭开 / 盖回状态并刷新修改时间。
    public mutating func togglePeeled(now: Date = Date()) {
        isPeeled.toggle()
        updatedAt = now
    }
}

/// 供 Skydive 上下文注入与跨轮续写/揭开使用的当前视口便签只读摘要。
public struct StickyNoteViewportSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var style: StickyNotePaperStyle
    public var isPeeled: Bool
    public var author: StickyNoteAuthor
    /// 当前视口内的归一化坐标框（0...1）。
    public var normalizedRect: CGRect
    /// 当前视口内的屏幕坐标框（pt）。
    public var viewportRect: CGRect
    /// 便签写作纸面局部可用尺寸（内容坐标系 pt，原点在顶部压条正下方）。
    public var writableSize: CGSize
    /// 便签内既有手写笔迹的底部 Y 坐标（写作纸面局部 pt；无笔迹时为 `0`），便于跨轮续写直接紧接下方落笔。
    public var contentInkMaxY: CGFloat
    public var hasInk: Bool
    public var typedTextPreview: String

    public init(
        id: UUID,
        title: String,
        style: StickyNotePaperStyle,
        isPeeled: Bool,
        author: StickyNoteAuthor,
        normalizedRect: CGRect,
        viewportRect: CGRect,
        writableSize: CGSize,
        contentInkMaxY: CGFloat,
        hasInk: Bool,
        typedTextPreview: String = ""
    ) {
        self.id = id
        self.title = title
        self.style = style
        self.isPeeled = isPeeled
        self.author = author
        self.normalizedRect = normalizedRect
        self.viewportRect = viewportRect
        self.writableSize = writableSize
        self.contentInkMaxY = contentInkMaxY
        self.hasInk = hasInk
        self.typedTextPreview = typedTextPreview
    }
}
