import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - 墨页（InkBridge）视觉设计 Token（1:1 严格对齐 design/design-tokens.json v1.0）

/// 43 个浅色 / 深色自适应语义色 Token。
public enum IBColor {
    // MARK: 底色层级
    public static let bgWorkbench = adaptive(light: (243, 242, 238, 1.0), dark: (18, 19, 21, 1.0))
    public static let bgCanvas = adaptive(light: (236, 235, 230, 1.0), dark: (13, 14, 16, 1.0))
    public static let paper = adaptive(light: (255, 253, 248, 1.0), dark: (28, 29, 32, 1.0))
    public static let paperRule = adaptive(light: (227, 234, 243, 1.0), dark: (42, 46, 54, 1.0))
    public static let paperGrid = adaptive(light: (236, 233, 225, 1.0), dark: (38, 40, 45, 1.0))
    public static let paperMargin = adaptive(light: (242, 201, 196, 1.0), dark: (74, 43, 42, 1.0))
    public static let surface = adaptive(light: (255, 255, 255, 1.0), dark: (30, 31, 35, 1.0))
    public static let surfaceRaised = adaptive(light: (255, 255, 255, 1.0), dark: (38, 39, 44, 1.0))
    public static let surfaceSunken = adaptive(light: (246, 245, 241, 1.0), dark: (23, 24, 27, 1.0))
    public static let surfaceHover = adaptive(light: (28, 30, 34, 0.05), dark: (255, 255, 255, 0.06))
    public static let surfacePressed = adaptive(light: (28, 30, 34, 0.09), dark: (255, 255, 255, 0.10))
    public static let glass = adaptive(light: (255, 255, 255, 0.74), dark: (36, 37, 42, 0.72))
    public static let glassStrong = adaptive(light: (250, 250, 248, 0.84), dark: (32, 33, 38, 0.84))
    public static let scrim = adaptive(light: (18, 19, 22, 0.28), dark: (0, 0, 0, 0.50))

    // MARK: 描边
    public static let line = adaptive(light: (228, 226, 220, 1.0), dark: (46, 48, 54, 1.0))
    public static let lineStrong = adaptive(light: (210, 207, 199, 1.0), dark: (58, 61, 68, 1.0))
    public static let lineHairline = adaptive(light: (20, 22, 26, 0.08), dark: (255, 255, 255, 0.07))

    // MARK: 文字
    public static let textPrimary = adaptive(light: (28, 30, 34, 1.0), dark: (236, 237, 239, 1.0))
    public static let textSecondary = adaptive(light: (90, 94, 102, 1.0), dark: (166, 169, 176, 1.0))
    public static let textTertiary = adaptive(light: (141, 144, 152, 1.0), dark: (116, 119, 126, 1.0))
    public static let textDisabled = adaptive(light: (185, 187, 192, 1.0), dark: (80, 83, 90, 1.0))
    public static let textInverse = adaptive(light: (255, 255, 255, 1.0), dark: (17, 18, 20, 1.0))

    // MARK: 主题色（亮蓝）
    public static let accent = adaptive(light: (30, 120, 255, 1.0), dark: (61, 139, 255, 1.0))
    public static let accentHover = adaptive(light: (22, 104, 230, 1.0), dark: (90, 156, 255, 1.0))
    public static let accentPressed = adaptive(light: (15, 88, 201, 1.0), dark: (44, 122, 240, 1.0))
    public static let accentSoft = adaptive(light: (30, 120, 255, 0.10), dark: (61, 139, 255, 0.16))
    public static let accentRing = adaptive(light: (30, 120, 255, 0.32), dark: (61, 139, 255, 0.40))
    public static let onAccent = adaptive(light: (255, 255, 255, 1.0), dark: (255, 255, 255, 1.0))

    // MARK: AI 青蓝
    public static let aiCyan = adaptive(light: (18, 184, 214, 1.0), dark: (47, 208, 234, 1.0))
    public static let aiSoft = adaptive(light: (18, 184, 214, 0.10), dark: (47, 208, 234, 0.12))
    public static let aiLine = adaptive(light: (18, 184, 214, 0.55), dark: (47, 208, 234, 0.60))

    // MARK: 语义状态
    public static let danger = adaptive(light: (224, 69, 58, 1.0), dark: (255, 99, 89, 1.0))
    public static let dangerSoft = adaptive(light: (224, 69, 58, 0.10), dark: (255, 99, 89, 0.14))
    public static let success = adaptive(light: (46, 158, 98, 1.0), dark: (63, 194, 126, 1.0))
    public static let successSoft = adaptive(light: (46, 158, 98, 0.12), dark: (63, 194, 126, 0.14))
    public static let warning = adaptive(light: (217, 146, 22, 1.0), dark: (240, 176, 60, 1.0))
    public static let warningSoft = adaptive(light: (217, 146, 22, 0.12), dark: (240, 176, 60, 0.14))

    // MARK: 投屏对齐框
    public static let projection = adaptive(light: (30, 120, 255, 1.0), dark: (90, 156, 255, 1.0))
    public static let projectionLine = adaptive(light: (30, 120, 255, 0.50), dark: (90, 156, 255, 0.55))
    public static let projectionOutside = adaptive(light: (20, 22, 26, 0.035), dark: (0, 0, 0, 0.18))

    // MARK: 文档类型微标
    public static let typeHTML = adaptive(light: (30, 120, 255, 1.0), dark: (90, 156, 255, 1.0))
    public static let typePDF = adaptive(light: (216, 71, 60, 1.0), dark: (255, 122, 110, 1.0))
    public static let typePaper = adaptive(light: (138, 122, 92, 1.0), dark: (194, 176, 140, 1.0))

    // MARK: 自适应 sRGB 构造
    private static func adaptive(
        light: (Double, Double, Double, Double),
        dark: (Double, Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0 / 255.0, green: c.1 / 255.0, blue: c.2 / 255.0, alpha: c.3)
        })
    }

    public static func sRGB(_ hex: String, opacity: Double = 1.0) -> Color {
        guard let ink = InkColor(hex: hex) else { return .primary }
        return Color(.sRGB, red: ink.red, green: ink.green, blue: ink.blue, opacity: ink.alpha * opacity)
    }
}

// MARK: - 16 色精调笔色板 / 荧光色 / 学科主题色 / 激光笔色

public struct IBPenSwatch: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let hex: String
    public let defaultOpacity: Double
    public let isLight: Bool

    public init(name: String, hex: String, defaultOpacity: Double = 1.0, isLight: Bool = false) {
        self.id = hex
        self.name = name
        self.hex = hex
        self.defaultOpacity = defaultOpacity
        self.isLight = isLight
    }

    public var inkColor: InkColor {
        var base = InkColor(hex: hex) ?? .graphite
        base.alpha = defaultOpacity
        return base
    }

    public var color: Color {
        IBColor.sRGB(hex, opacity: defaultOpacity)
    }
}

public enum IBPalette {
    /// 16 色精调笔色板（严格按 design-tokens.json 顺序）
    public static let penColors: [IBPenSwatch] = [
        IBPenSwatch(name: "石墨黑", hex: "#1C1E22"),
        IBPenSwatch(name: "铁灰", hex: "#5A5E66"),
        IBPenSwatch(name: "银灰", hex: "#9AA3AE"),
        IBPenSwatch(name: "象牙白", hex: "#F4F2EC", isLight: true),
        IBPenSwatch(name: "钢笔蓝", hex: "#1E4FB8"),
        IBPenSwatch(name: "亮蓝", hex: "#1E78FF"),
        IBPenSwatch(name: "青", hex: "#19A9C9"),
        IBPenSwatch(name: "松绿", hex: "#2E9E62"),
        IBPenSwatch(name: "草绿", hex: "#7DBB3C"),
        IBPenSwatch(name: "明黄", hex: "#F2C230"),
        IBPenSwatch(name: "橙", hex: "#F28C28"),
        IBPenSwatch(name: "朱红", hex: "#E0453A"),
        IBPenSwatch(name: "洋红", hex: "#C42F6B"),
        IBPenSwatch(name: "粉", hex: "#F07FA8"),
        IBPenSwatch(name: "紫", hex: "#8A4FD8"),
        IBPenSwatch(name: "棕", hex: "#6D4C3D")
    ]

    /// 4 种柔和荧光色（严格对齐 design-tokens.json）
    public static let highlighterColors: [IBPenSwatch] = [
        IBPenSwatch(name: "荧光黄", hex: "#FFDE46", defaultOpacity: 0.55),
        IBPenSwatch(name: "荧光青", hex: "#19A9C9", defaultOpacity: 0.40),
        IBPenSwatch(name: "荧光粉", hex: "#F07FA8", defaultOpacity: 0.45),
        IBPenSwatch(name: "荧光绿", hex: "#7DBB3C", defaultOpacity: 0.45)
    ]

    /// 环形盘 6 色快捷色点（对齐 ui-reference.html）
    public static let radialQuickColors: [IBPenSwatch] = [
        IBPenSwatch(name: "钢笔蓝", hex: "#1E4FB8"),
        IBPenSwatch(name: "石墨黑", hex: "#1C1E22"),
        IBPenSwatch(name: "朱红", hex: "#E0453A"),
        IBPenSwatch(name: "松绿", hex: "#2E9E62"),
        IBPenSwatch(name: "橙", hex: "#F28C28"),
        IBPenSwatch(name: "紫", hex: "#8A4FD8")
    ]

    /// 5 色演示激光笔
    public static let laserColors: [IBPenSwatch] = [
        IBPenSwatch(name: "激光红", hex: "#E0453A"),
        IBPenSwatch(name: "激光蓝", hex: "#1E78FF"),
        IBPenSwatch(name: "激光绿", hex: "#2E9E62"),
        IBPenSwatch(name: "激光橙", hex: "#F28C28"),
        IBPenSwatch(name: "激光紫", hex: "#8A4FD8")
    ]

    /// 学科主题色（严格对齐 design-tokens.json）
    public static let subjectColors: [(name: String, hex: String)] = [
        ("数学", "#1E78FF"),
        ("物理", "#F28C28"),
        ("化学", "#2E9E62"),
        ("生物", "#19A9C9"),
        ("语文", "#E0453A"),
        ("英语", "#8A4FD8")
    ]

    public static func subjectColor(for name: String?) -> Color {
        guard let name else { return IBColor.textTertiary }
        if let hit = subjectColors.first(where: { $0.name == name }) {
            return IBColor.sRGB(hit.hex)
        }
        let palette = ["#1E78FF", "#F28C28", "#2E9E62", "#19A9C9", "#E0453A", "#8A4FD8", "#C42F6B", "#6D4C3D"]
        let hash = abs(name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return IBColor.sRGB(palette[hash % palette.count])
    }
}

// MARK: - 字号阶梯 / 字体体系

public enum IBFont {
    public static let caption2 = Font.system(size: 11, weight: .medium)
    public static let caption = Font.system(size: 12, weight: .medium)
    public static let footnote = Font.system(size: 13, weight: .regular)
    public static let footnoteSemibold = Font.system(size: 13, weight: .semibold)
    public static let subhead = Font.system(size: 14, weight: .regular)
    public static let subheadMedium = Font.system(size: 14, weight: .medium)
    public static let subheadSemibold = Font.system(size: 14, weight: .semibold)
    public static let body = Font.system(size: 15, weight: .regular)
    public static let headline = Font.system(size: 17, weight: .semibold)
    public static let headlineBold = Font.system(size: 17, weight: .bold)
    public static let title3 = Font.system(size: 20, weight: .semibold)
    public static let title2 = Font.system(size: 24, weight: .semibold)
    public static let title1 = Font.system(size: 28, weight: .bold)
    public static let large = Font.system(size: 34, weight: .bold)

    /// 首页左侧目录栏专用字号令牌（适度放大，兼顾 iPad mini 等小尺寸平板清晰可读）
    public static let sidebarDirectoryItem = Font.system(size: 15.5, weight: .medium)
    public static let sidebarDirectoryItemSelected = Font.system(size: 15.5, weight: .semibold)
    public static let sidebarDirectorySection = Font.system(size: 13.5, weight: .semibold)
    public static let sidebarDirectoryCount = Font.system(size: 13, weight: .medium).monospacedDigit()

    public static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        Font.system(size: size, weight: weight, design: .monospaced)
    }

    public static func rounded(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        Font.system(size: size, weight: weight, design: .rounded)
    }

    /// STIX 数学体优先（不可用时安全回退衬线体）。
    public static func math(_ size: CGFloat, italic: Bool = false) -> Font {
        let preferred = italic ? "STIXTwoMath-Regular" : "STIXTwoText-Regular"
        if UIFont(name: preferred, size: size) != nil {
            return .custom(preferred, size: size)
        }
        return Font.system(size: size, weight: .regular, design: .serif)
    }
}

// MARK: - 圆角 / 间距 / 布局尺寸 / 动效

public enum IBRadius {
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 6
    public static let md: CGFloat = 8
    public static let lg: CGFloat = 12
    public static let xl: CGFloat = 16
    public static let xxl: CGFloat = 22
    public static let pill: CGFloat = 999
}

public enum IBSpacing {
    public static let sp1: CGFloat = 2
    public static let sp2: CGFloat = 4
    public static let sp3: CGFloat = 6
    public static let sp4: CGFloat = 8
    public static let sp5: CGFloat = 12
    public static let sp6: CGFloat = 16
    public static let sp7: CGFloat = 20
    public static let sp8: CGFloat = 24
    public static let sp9: CGFloat = 32
    public static let sp10: CGFloat = 40
    public static let sp11: CGFloat = 48
}

public enum IBLayout {
    public static let toolbarHeight: CGFloat = 52
    public static let toolbarButtonWidth: CGFloat = 40
    public static let toolbarButtonHeight: CGFloat = 36
    public static let iconSize: CGFloat = 22
    public static let iconSm: CGFloat = 18
    public static let iconXs: CGFloat = 16
    public static let favoritesBarWidth: CGFloat = 48
    public static let favoriteSlotSize: CGFloat = 36
    public static let popoverWidth: CGFloat = 328
    public static let radialDiameter: CGFloat = 210
    public static let radialCenter: CGFloat = 72
    public static let radialOrbit: CGFloat = 78
    public static let sidebarWidth: CGFloat = 256
    public static let sidebarDirectoryRowHeight: CGFloat = 38
    public static let sidebarDirectoryIconSize: CGFloat = 19
    public static let cardMinWidth: CGFloat = 168
    public static let aiCardWidth: CGFloat = 360
    public static let strokeIcon: CGFloat = 1.75
    public static let hairline: CGFloat = 1
}

public enum IBMotion {
    public static let fastDuration: Double = 0.12
    public static let baseDuration: Double = 0.20
    public static let slowDuration: Double = 0.32
    public static let aiFlowDuration: Double = 3.20

    public static let easeFast = Animation.timingCurve(0.2, 0.8, 0.2, 1.0, duration: fastDuration)
    public static let easeBase = Animation.timingCurve(0.2, 0.8, 0.2, 1.0, duration: baseDuration)
    public static let springBase = Animation.spring(response: 0.32, dampingFraction: 0.86)
    public static let springRadialIn = Animation.spring(response: 0.36, dampingFraction: 0.72)

    public static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : animation
    }
}

// MARK: - 阴影层级

public enum IBShadowLevel {
    case xs, sm, md, lg, popover, page
}

public struct IBShadowModifier: ViewModifier {
    let level: IBShadowLevel
    @Environment(\.colorScheme) private var colorScheme

    public func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        switch level {
        case .xs:
            content.shadow(color: isDark ? .black.opacity(0.30) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.04), radius: 1, x: 0, y: 1)
        case .sm:
            content.shadow(color: isDark ? .black.opacity(0.40) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.06), radius: 2, x: 0, y: 1)
        case .md:
            content
                .shadow(color: isDark ? .black.opacity(0.40) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.08), radius: 10, x: 0, y: 4)
                .shadow(color: isDark ? .black.opacity(0.30) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.06), radius: 2, x: 0, y: 1)
        case .lg:
            content
                .shadow(color: isDark ? .black.opacity(0.50) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.12), radius: 20, x: 0, y: 12)
                .shadow(color: isDark ? .black.opacity(0.30) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.06), radius: 4, x: 0, y: 2)
        case .popover:
            content
                .shadow(color: isDark ? .black.opacity(0.60) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.18), radius: 26, x: 0, y: 14)
                .shadow(color: isDark ? .black.opacity(0.35) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.07), radius: 6, x: 0, y: 3)
        case .page:
            content
                .shadow(color: isDark ? .black.opacity(0.35) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.07), radius: 16, x: 0, y: 8)
                .shadow(color: isDark ? .black.opacity(0.40) : Color(red: 20/255, green: 22/255, blue: 26/255, opacity: 0.06), radius: 2, x: 0, y: 1)
        }
    }
}

public extension View {
    func ibShadow(_ level: IBShadowLevel) -> some View {
        modifier(IBShadowModifier(level: level))
    }
}

// MARK: - iOS 26 / iPadOS 27 原生 Apple Liquid Glass 兼容封装

/// 液态玻璃通透层级：
/// - `.clear`：清透高光折射透镜质感（适用于悬浮工具栏、属性条、收藏条、环形盘、微囊等操作浮层）；
/// - `.regular`：柔和可读性玻璃层（适用于文字与表单密集的样式弹窗、投屏控制气泡）。
public enum IBLiquidGlassStyle: Sendable {
    case clear
    case regular
}

/// 原生液态玻璃形态融合容器：iOS 26+ 使用 `GlassEffectContainer(spacing:)`，低版本零开销透传。
public struct IBLiquidGlassContainer<Content: View>: View {
    public var spacing: CGFloat?
    @ViewBuilder private var content: () -> Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

public extension View {
    /// 统一原生液态玻璃表面：
    /// - iOS 26+ 默认使用 `Glass.clear.interactive()`，呈现清透折射与晶莹高光轮廓（不铺设不透明灰底、不覆盖边缘高光）；
    /// - 文字密集浮层显式传入 `style: .regular, interactive: false` 保持高可读性；
    /// - iOS 18 ~ 25 优雅回退至 `.ultraThinMaterial` + 细描边 + 轻阴影。
    @ViewBuilder
    func ibLiquidGlass<S: Shape>(
        in shape: S,
        style: IBLiquidGlassStyle = .clear,
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = {
                var g: Glass = (style == .clear) ? .clear : .regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            self.glassEffect(baseGlass, in: shape)
        } else {
            self
                .background {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint {
                                shape.fill(tint)
                            } else if style == .regular {
                                shape.fill(IBColor.glassStrong)
                            } else {
                                shape.fill(IBColor.glass.opacity(0.65))
                            }
                        }
                }
                .overlay(shape.stroke(IBColor.lineHairline, lineWidth: 0.9))
                .ibShadow(.md)
        }
    }

    /// 液态玻璃形态融合动画锚点（iOS 26+ 绑定 `.glassEffectID` + `.matchedGeometry`）。
    @ViewBuilder
    func ibGlassMorph(id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            self
                .glassEffectID(id, in: namespace)
                .glassEffectTransition(.matchedGeometry)
        } else {
            self
        }
    }
}

// MARK: - Apple Pencil Pro 悬停预选微交互（GPU 平滑放大 + 柔和亮显）

/// Apple Pencil / 指针悬停硬件合成效果（iOS 18+ `CustomHoverEffect`）。
@available(iOS 18.0, *)
public struct IBPencilScaleHoverEffect: CustomHoverEffect {
    public var prominent: Bool

    public init(prominent: Bool = false) {
        self.prominent = prominent
    }

    public func body(content: Content) -> some CustomHoverEffect {
        prominent ? HoverEffect.lift : HoverEffect.highlight
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var probeHoveredTool: String? = nil
}
#endif

private struct IBPencilHoverModifier<S: Shape>: ViewModifier {
    #if DEBUG
    @Environment(\.probeHoveredTool) private var probeHoveredTool
    #endif
    let shape: S
    let prominent: Bool
    let toolName: String?
    @State private var isHovering = false

    private var showName: Bool {
        #if DEBUG
        if let probeHoveredTool { return probeHoveredTool == toolName }
        #endif
        return isHovering
    }

    func body(content: Content) -> some View {
        content
            .contentShape(.hoverEffect, shape)
            .hoverEffect(IBPencilScaleHoverEffect(prominent: prominent))
            .overlay {
                shape
                    .fill(Color.white.opacity(isHovering ? (prominent ? 0.16 : 0.08) : 0))
                    .allowsHitTesting(false)
            }
            .scaleEffect(isHovering ? (prominent ? 1.08 : 1.04) : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
            .onDisappear { isHovering = false }
            .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { anchors, bounds in
                if showName, let toolName {
                    anchors["hover:" + toolName] = bounds
                }
            }
    }
}

public extension View {
    /// 为工具按钮、色点、粗细点、收藏槽与卡片绑定 Apple Pencil 悬停预选微交互。
    func ibPencilHover<S: Shape>(shape: S, prominent: Bool = false, toolName: String? = nil) -> some View {
        modifier(IBPencilHoverModifier(shape: shape, prominent: prominent, toolName: toolName))
    }
}

// MARK: - InkBridgeKit 模型视觉扩展

public extension InkColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    /// 忽略 alpha 的 RGB 近似比对（用于色盘选中态高亮）。
    func matchesRGB(_ other: InkColor, tolerance: Double = 0.025) -> Bool {
        abs(red - other.red) <= tolerance &&
        abs(green - other.green) <= tolerance &&
        abs(blue - other.blue) <= tolerance
    }

    /// 仅展示 `#RRGGBB`（不含透明度后缀）。
    var rgbHexString: String {
        let r = Int(round(red * 255.0))
        let g = Int(round(green * 255.0))
        let b = Int(round(blue * 255.0))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

public extension ToolBrushKind {
    var chineseLabel: String {
        switch self {
        case .fountainPen: return "钢笔"
        case .ballpoint: return "圆珠笔"
        case .monoline: return "等宽"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光"
        case .watercolor: return "水彩"
        case .crayon: return "蜡笔"
        case .reed: return "芦苇"
        }
    }

    var fullChineseTitle: String {
        switch self {
        case .fountainPen: return "钢笔"
        case .ballpoint: return "圆珠笔"
        case .monoline: return "等宽笔"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光笔"
        case .watercolor: return "水彩笔"
        case .crayon: return "蜡笔"
        case .reed: return "芦苇笔"
        }
    }

    var iconName: InkBridgeIconName {
        switch self {
        case .fountainPen: return .fountainPen
        case .ballpoint: return .pen
        case .monoline: return .monoline
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .watercolor: return .watercolor
        case .crayon: return .crayon
        case .reed: return .reed
        }
    }
}

public extension TapeStyle {
    var chineseLabel: String {
        switch self {
        case .classicCream: return "奶油斜纹"
        case .blueprintGrid: return "蓝图方格"
        case .stripedAmber: return "琥珀条纹"
        case .slateMinimal: return "青灰极简"
        case .sageDot: return "鼠尾草点纹"
        }
    }

    var baseFillColor: Color {
        switch self {
        case .classicCream: return IBColor.sRGB("#EFE4C8")
        case .blueprintGrid: return IBColor.sRGB("#DCE9FA")
        case .stripedAmber: return IBColor.sRGB("#F7D47A")
        case .slateMinimal: return IBColor.sRGB("#D6DCE5")
        case .sageDot: return IBColor.sRGB("#CFE4D4")
        }
    }

    var accentStripeColor: Color {
        switch self {
        case .classicCream: return IBColor.sRGB("#D5B97A")
        case .blueprintGrid: return IBColor.sRGB("#699CE8")
        case .stripedAmber: return IBColor.sRGB("#D99216")
        case .slateMinimal: return IBColor.sRGB("#6C7686")
        case .sageDot: return IBColor.sRGB("#4A8F63")
        }
    }
}

public extension StickyNotePaperStyle {
    var paperSwiftUIColor: Color { paperColor.swiftUIColor }
    var headerSwiftUIColor: Color { headerTapeColor.swiftUIColor }
    var ruleSwiftUIColor: Color { ruleLineColor.swiftUIColor }
    var borderSwiftUIColor: Color { borderColor.swiftUIColor }
    var foldBackSwiftUIColor: Color { foldBackColor.swiftUIColor }
    var accentSwiftUIColor: Color { inkAccentColor.swiftUIColor }
}

public extension NoteDocumentType {
    var badgeTintColor: Color {
        switch self {
        case .htmlBundle, .htmlLiveURL: return IBColor.typeHTML
        case .pdf: return IBColor.typePDF
        case .paper: return IBColor.typePaper
        }
    }

    /// 严格对齐 design-tokens.json：`HTML` / `PDF` / `纸张`（实时课件额外标示 `实时`）。
    var designBadgeText: String {
        switch self {
        case .htmlBundle: return "HTML"
        case .htmlLiveURL: return "实时"
        case .pdf: return "PDF"
        case .paper: return "纸张"
        }
    }
}

public extension PaperPattern {
    var chineseLabel: String {
        switch self {
        case .plain: return "空白纸"
        case .ruled: return "横线纸"
        case .grid: return "方格纸"
        case .dotted: return "点阵纸"
        case .cornell: return "康奈尔笔记"
        }
    }
}
