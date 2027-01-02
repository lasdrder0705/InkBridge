import SwiftUI
import UIKit
import AVFoundation
import InkBridgeKit

// MARK: - 智能弹窗定位计算（兼容常规顶栏与四边停靠悬浮工具箱）

public struct IBSmartPopoverPlacement: Equatable, Sendable {
    public var origin: CGPoint
    public var caretOffsetX: CGFloat?
    public var transitionAnchor: UnitPoint

    /// 根据触发按钮锚点矩形与视口尺寸计算防裁切弹窗位置：
    /// - 常规模式：位于 52pt 顶栏下方并带指向按钮的小三角；
    /// - 悬浮 / 全屏模式：自动识别锚点所处左/右/上/下方位并向内侧安全区智能避让弹出。
    public static func calculate(
        anchorRect: CGRect,
        containerSize: CGSize,
        popoverSize: CGSize,
        isFullscreen: Bool,
        belowAnchorOffset: CGFloat = 0
    ) -> IBSmartPopoverPlacement {
        let margin: CGFloat = 12
        let gap: CGFloat = 10
        let popW = popoverSize.width
        let popH = popoverSize.height

        if !isFullscreen {
            let desiredX = anchorRect.midX - popW * 0.5
            let clampedX = min(max(desiredX, margin), max(containerSize.width - popW - margin, margin))
            let caretX = anchorRect.midX - clampedX
            return IBSmartPopoverPlacement(
                origin: CGPoint(x: clampedX, y: IBLayout.toolbarHeight + 8),
                caretOffsetX: caretX,
                transitionAnchor: .top
            )
        }

        // 左边缘竖排胶囊 -> 向右弹出
        if anchorRect.midX < 104 {
            let x = min(anchorRect.maxX + gap, max(containerSize.width - popW - margin, margin))
            let desiredY = anchorRect.midY - popH * 0.5
            let y = min(max(desiredY, margin), max(containerSize.height - popH - margin, margin))
            return IBSmartPopoverPlacement(origin: CGPoint(x: x, y: y), caretOffsetX: nil, transitionAnchor: .leading)
        }

        // 右边缘竖排胶囊 -> 向左弹出
        if anchorRect.midX > containerSize.width - 104 {
            let x = max(margin, anchorRect.minX - popW - gap)
            let desiredY = anchorRect.midY - popH * 0.5
            let y = min(max(desiredY, margin), max(containerSize.height - popH - margin, margin))
            return IBSmartPopoverPlacement(origin: CGPoint(x: x, y: y), caretOffsetX: nil, transitionAnchor: .trailing)
        }

        let desiredX = anchorRect.midX - popW * 0.5
        let clampedX = min(max(desiredX, margin), max(containerSize.width - popW - margin, margin))

        // 下半屏横排胶囊 -> 向上弹出
        if anchorRect.midY > containerSize.height * 0.5 {
            let y = max(margin, anchorRect.minY - popH - gap)
            return IBSmartPopoverPlacement(origin: CGPoint(x: clampedX, y: y), caretOffsetX: nil, transitionAnchor: .bottom)
        }

        // 上半屏横排胶囊 -> 向下弹出
        let y = min(
            max(anchorRect.maxY + gap + belowAnchorOffset, margin),
            max(containerSize.height - popH - margin, margin)
        )
        let caretX = anchorRect.midX - clampedX
        return IBSmartPopoverPlacement(origin: CGPoint(x: clampedX, y: y), caretOffsetX: caretX, transitionAnchor: .top)
    }
}

// MARK: - 悬浮工具箱四边停靠枚举与持久化模型

public enum IBFloatingToolboxDock: String, Codable, Hashable, Sendable {
    case bottom
    case top
    case leading
    case trailing
    case floatingHorizontal

    public var isVertical: Bool {
        self == .leading || self == .trailing
    }

    fileprivate func propertiesArrow(expanded: Bool) -> Angle {
        let inward: Double = switch self {
        case .leading: -90
        case .trailing: 90
        case .bottom: 180
        case .top, .floatingHorizontal: 0
        }
        return .degrees(inward + (expanded ? 180 : 0))
    }
}

/// 吸附依据触点位置与未夹紧的工具栏边缘，避免宽横排工具栏中心被夹紧时无法贴左/贴右竖排。
enum IBToolboxDocking {
    static let sideInset: CGFloat = 6

    static func target(
        at point: CGPoint,
        in size: CGSize,
        from dock: IBFloatingToolboxDock,
        translation: CGSize,
        unclampedBarFrame: CGRect? = nil,
        horizontalClampOvershoot: CGFloat = 0
    ) -> IBFloatingToolboxDock {
        guard size.width > 0, size.height > 0 else { return dock }
        let x = min(max(point.x, 0), size.width)
        let y = min(max(point.y, 0), size.height)
        let side = min(x, size.width - x)
        let end = min(y, size.height - y)
        let sideThreshold = min(88, size.width * 0.22)
        let nearSide = side <= sideThreshold
        let nearEnd = end <= min(82, size.height * 0.22)
        if dock.isVertical && abs(translation.width) < 24 && nearSide { return dock }

        // 横排工具栏向右或向左拖动时，拖柄位于最左侧且中心受宽度夹紧；
        // 同时结合未夹紧的工具栏左右边缘（<=76pt）与越界推力判定贴左/贴右竖排。
        if !dock.isVertical, let unclamped = unclampedBarFrame {
            let edgeZone: CGFloat = 76
            let stronglyVerticalToEnd = abs(translation.height) > abs(translation.width) * 1.45 && end <= 54
            if !stronglyVerticalToEnd {
                let hitLeftEdge = translation.width <= -28 && (unclamped.minX <= edgeZone || horizontalClampOvershoot <= -24)
                let hitRightEdge = translation.width >= 28 && (unclamped.maxX >= size.width - edgeZone || horizontalClampOvershoot >= 24)
                if hitLeftEdge && !hitRightEdge { return .leading }
                if hitRightEdge && !hitLeftEdge { return .trailing }
            }
        }

        // 竖栏的拖柄位于顶端。沿边上下移动或横拖到对侧时，不能因拖柄靠上就切成横排。
        if nearSide && (!nearEnd || side <= end || abs(translation.width) >= abs(translation.height)) {
            return x <= size.width / 2 ? .leading : .trailing
        }
        if nearEnd { return y <= size.height / 2 ? .top : .bottom }
        if dock.isVertical && abs(translation.width) < 24 { return dock }
        return .floatingHorizontal
    }

    /// 只让主栏决定靠边位置。属性列、宽度列向屏内展开，不移动主栏。
    static func sideCenter(in width: CGFloat, dock: IBFloatingToolboxDock,
                           mainWidth: CGFloat, translation: CGFloat) -> CGFloat {
        let inset = min(width / 2, sideInset + mainWidth / 2)
        let x = dock == .leading ? inset : width - inset
        return min(max(x + translation, inset), width - inset)
    }
}

/// Computes floating toolbar safe bounds in local stage coordinates, combining container safe area and
/// iPadOS 26/27 / Mac Catalyst top-left windowing-controls clearance.
/// When `chromeMetrics == .zero` and `proxySafeArea == 0`, reduces identically to `(baseTopInset, edgeMargin)`.
private struct IBFloatingSafeBounds {
    let container: CGSize
    let stageGlobalOrigin: CGPoint
    let proxySafeArea: EdgeInsets
    let chromeMetrics: WindowChromeMetrics
    let baseTopInset: CGFloat
    let edgeMargin: CGFloat
    var detachedBackButtonWidth: CGFloat = 0

    var baseTop: CGFloat {
        let missingTopSafe = max(0, chromeMetrics.topSafeInset - max(0, stageGlobalOrigin.y))
        return max(baseTopInset, max(proxySafeArea.top, missingTopSafe) + baseTopInset)
    }

    var bottomMargin: CGFloat {
        max(edgeMargin, proxySafeArea.bottom + 8)
    }

    var localTrafficLightsMaxX: CGFloat {
        guard chromeMetrics.hasLeadingTrafficLights else { return 0 }
        return max(0, chromeMetrics.leadingTrafficLightsInset - max(0, stageGlobalOrigin.x))
    }

    var localTrafficLightsMaxY: CGFloat {
        guard chromeMetrics.hasLeadingTrafficLights else { return 0 }
        return max(0, chromeMetrics.topClearanceBelowTrafficLights - max(0, stageGlobalOrigin.y))
    }

    var hasTopLeftTrafficLights: Bool {
        localTrafficLightsMaxX > 0 && localTrafficLightsMaxY > 0
    }

    var topRowLeadingClearX: CGFloat {
        hasTopLeftTrafficLights ? max(edgeMargin, localTrafficLightsMaxX + 8) : edgeMargin
    }

    var topRowLeadingClearAfterBackButtonX: CGFloat {
        detachedBackButtonWidth > 0 ? (topRowLeadingClearX + detachedBackButtonWidth + 10) : topRowLeadingClearX
    }

    var belowTrafficLightsTop: CGFloat {
        let lightsBottom = hasTopLeftTrafficLights ? max(baseTop, localTrafficLightsMaxY + 6) : baseTop
        if detachedBackButtonWidth > 0 {
            return max(lightsBottom, baseTop + 46)
        }
        return lightsBottom
    }

    func effectiveTopInset(for dock: IBFloatingToolboxDock, horizontalWidth: CGFloat) -> CGFloat {
        guard hasTopLeftTrafficLights || detachedBackButtonWidth > 0 else { return baseTop }
        switch dock {
        case .leading:
            return belowTrafficLightsTop
        case .top:
            let fitsBesideLights = topRowLeadingClearAfterBackButtonX + horizontalWidth + edgeMargin <= container.width
            return fitsBesideLights ? baseTop : (hasTopLeftTrafficLights ? max(baseTop, localTrafficLightsMaxY + 6) : baseTop)
        case .trailing, .bottom, .floatingHorizontal:
            return baseTop
        }
    }

    func minCenterX(for dock: IBFloatingToolboxDock, horizontalWidth: CGFloat, topEdgeY: CGFloat) -> CGFloat {
        let halfW = horizontalWidth * 0.5
        let standardMinX = min(edgeMargin + halfW, container.width * 0.5)
        guard !dock.isVertical else { return standardMinX }
        let topClearY = max(localTrafficLightsMaxY + 4, detachedBackButtonWidth > 0 ? (baseTop + 44) : 0)
        guard topClearY > 0, topEdgeY < topClearY else { return standardMinX }
        let leadX = topRowLeadingClearAfterBackButtonX
        let fitsBeside = leadX + horizontalWidth + edgeMargin <= container.width
        guard fitsBeside else { return standardMinX }
        return min(max(standardMinX, leadX + halfW), max(container.width - edgeMargin - halfW, standardMinX))
    }

    func verticalSpanAllowance(for dock: IBFloatingToolboxDock) -> CGFloat {
        let top = effectiveTopInset(for: dock, horizontalWidth: 46)
        return max(32, top + bottomMargin + 8)
    }
}

private extension View {
    func quickBarAnchor(_ id: String) -> some View {
        // 保留子按钮的定位信息，样式弹窗及触控定位仍需使用各工具自己的锚点。
        transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { anchors, bounds in
            anchors[id] = bounds
        }
    }

    func toolboxPosition(center: CGPoint, dock: IBFloatingToolboxDock,
                         container: CGSize, mainWidth: CGFloat) -> some View {
        // 对齐实际外边缘，不依赖上一次布局上报的总宽度。手势挂在内容上，空白区留给画布。
        let offset = dock == .leading ? center.x - mainWidth / 2 : center.x + mainWidth / 2 - container.width
        return frame(width: dock.isVertical ? container.width : nil,
                     alignment: dock == .leading ? .leading : .trailing)
            .position(x: dock.isVertical ? container.width / 2 + offset : center.x, y: center.y)
    }
}

public struct IBFloatingToolboxState: Codable, Equatable, Sendable {
    public var xRatio: Double
    public var yRatio: Double
    public var dock: IBFloatingToolboxDock
    public var isCollapsed: Bool

    public static let defaultState = IBFloatingToolboxState(
        xRatio: 0.5,
        yRatio: 0.94,
        dock: .bottom,
        isCollapsed: false
    )

    private static let defaultsKey = "inkbridge.ui.fullscreenToolboxState.v1"

    public static func load() -> IBFloatingToolboxState {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(IBFloatingToolboxState.self, from: data) else {
            return .defaultState
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// 统一液态玻璃浮栏持久化停靠状态（v2 键位确保旧安装直接切换至无遮挡顶部居中单浮栏）。
public struct IBNotabilityFloatingBarState: Codable, Equatable, Sendable {
    public var xRatio: Double
    public var yRatio: Double
    public var dock: IBFloatingToolboxDock
    public var isCollapsed: Bool

    public static let defaultState = IBNotabilityFloatingBarState(
        xRatio: 0.5,
        yRatio: 0.0,
        dock: .top,
        isCollapsed: false
    )

    private static let defaultsKey = "inkbridge.ui.notabilityFloatingChrome.v2"

    public static func load() -> IBNotabilityFloatingBarState {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(IBNotabilityFloatingBarState.self, from: data) else {
            return .defaultState
        }
        return decoded
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - 液态玻璃纯净按压样式与共享轻量按钮组件（零灰底遮挡、零巨型 TupleView）

private struct IBLiquidGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(IBMotion.easeFast, value: configuration.isPressed)
    }
}

/// 课件的明暗与系统主题可能相反。衬底只覆盖工具栏，保留液态玻璃的边缘折射和按压反馈。
private struct IBToolGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let backing = reduceTransparency ? IBColor.surfaceRaised
            : IBColor.glassStrong.opacity(contrast == .increased ? 0.80 : 0.30)
        content
            .background(shape.fill(backing))
            .ibLiquidGlass(in: shape, style: .regular, tint: nil, interactive: true)
    }
}

private enum IBToolTint {
    static let glyph = Color(uiColor: .label)
    static let selected = IBColor.accent
}

private extension EnvironmentValues {
    @Entry var ibToolLaserInk: Color = .red
}

/// 由主栏决定长度。属性和精细线宽共用另一排，切换时主栏、玻璃轮廓和停靠位置均不变。
private struct IBToolPanel<Main: View, Properties: View>: View {
    let vertical: Bool
    let propertiesFirst: Bool
    let expanded: Bool
    let isAIEnabled: Bool
    let main: Main
    let properties: Properties

    var body: some View {
        let edge: Edge.Set = vertical ? (propertiesFirst ? .leading : .trailing) : (propertiesFirst ? .top : .bottom)
        let side: Alignment = vertical ? (propertiesFirst ? .leading : .trailing) : (propertiesFirst ? .top : .bottom)
        let divider: Alignment = vertical ? (propertiesFirst ? .trailing : .leading) : (propertiesFirst ? .bottom : .top)
        let shape = RoundedRectangle(cornerRadius: expanded ? 19 : 23, style: .continuous)
        main
            .quickBarAnchor("quick-main")
            .padding(edge, expanded ? 46 : 0)
            .overlay(alignment: side) {
                if expanded {
                    properties
                        .frame(width: vertical ? 46 : nil, height: vertical ? nil : 46)
                        .quickBarAnchor("quick-properties")
                        .overlay(alignment: divider) {
                            Rectangle().fill(IBToolTint.glyph.opacity(0.22))
                                .frame(width: vertical ? 0.65 : nil, height: vertical ? nil : 0.65)
                                .allowsHitTesting(false)
                        }
                }
            }
            .clipShape(shape)
            .modifier(IBToolGlass(shape: shape))
            .overlay {
                if isAIEnabled {
                    shape.strokeBorder(LinearGradient(colors: [IBColor.aiCyan, IBColor.accent],
                                                      startPoint: .leading, endPoint: .trailing), lineWidth: 1.2)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// 仅给选中的笔身上色。保留笔帽、笔尖的分界，白色笔在浅底上也有清晰轮廓。
struct IBToolSymbol: View {
    let icon: InkBridgeIconName
    let size: CGFloat
    let active: Bool
    let disabled: Bool
    let ink: Color?
    @Environment(\.ibToolLaserInk) private var laserInk
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let laser = icon == .laserDot || icon == .laserTrail
        let pen = icon == .pen || icon == .pencil || icon == .highlighter
        let tint = ink ?? (laser ? laserInk : (scheme == .dark ? Color.cyan : IBToolTint.selected))
        let pigment = Color(uiColor: UIColor(tint).withAlphaComponent(1))
        let selected = active && !disabled
        let glyphSize = selected && pen ? size + 3 : size
        ZStack {
            if selected && pen {
                InkBridgeVectorShape(name: icon)
                    .fill(pigment)
                    .frame(width: glyphSize, height: glyphSize)
                InkBridgeIcon(icon, size: glyphSize, color: .white, strokeWidth: 1.35)
                    .shadow(color: .black.opacity(0.55), radius: 0.8)
            } else {
                InkBridgeIcon(icon, size: glyphSize,
                              color: selected ? pigment : IBToolTint.glyph.opacity(disabled ? 0.35 : 0.87),
                              strokeWidth: selected ? 2.65 : 2.0)
                    .shadow(color: .black.opacity(selected && laser ? 0.35 : 0), radius: 0.8)
            }
        }
        .offset(y: selected ? -1.5 : 0)
        .overlay(alignment: .bottom) {
            if selected {
                Capsule().fill(pigment).frame(width: size * 0.85, height: 1.8)
                    .shadow(color: .black.opacity(0.34), radius: 0.6)
                    .offset(y: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct IBFloatingActionButton: View {
    let anchorID: String?
    let icon: InkBridgeIconName
    let label: String
    var size: CGFloat = 34
    var iconSize: CGFloat = 21
    var isActive: Bool = false
    var isDisabled: Bool = false
    var inkBarColor: Color? = nil
    var showsSuccessBadge: Bool = false
    var action: () -> Void

    var body: some View {
        let shape = Circle()
        Button(action: action) {
            ZStack {
                IBToolSymbol(icon: icon, size: iconSize, active: isActive, disabled: isDisabled, ink: inkBarColor)

                if showsSuccessBadge {
                    Circle()
                        .fill(IBColor.success)
                        .frame(width: 6.5, height: 6.5)
                        .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.3))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                }
            }
            .frame(width: size, height: size)
            .contentShape(shape)
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .disabled(isDisabled)
        .ibPencilHover(shape: shape, prominent: true, toolName: label)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { anchors, bounds in
            if let anchorID { anchors[anchorID] = bounds }
        }
    }
}

private struct IBFloatingCapsuleDivider: View {
    let isVertical: Bool

    var body: some View {
        if isVertical {
            Rectangle()
                .fill(IBToolTint.glyph.opacity(0.21))
                .frame(width: 18, height: 0.75)
                .padding(.vertical, 3)
        } else {
            Rectangle()
                .fill(IBToolTint.glyph.opacity(0.21))
                .frame(width: 0.75, height: 18)
                .padding(.horizontal, 2.5)
        }
    }
}

private struct IBFloatingAIToggleButton: View {
    let isAIEnabled: Bool
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        let shape = Circle()
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            ZStack {
                InkBridgeIcon(
                    .aiSpark,
                    size: 20,
                    color: isAIEnabled ? IBColor.aiCyan : IBToolTint.glyph,
                    strokeWidth: 2.05
                )
                if isAIEnabled {
                    Circle()
                        .fill(IBColor.aiCyan)
                        .frame(width: 5.5, height: 5.5)
                        .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.2))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                }
            }
            .frame(width: size, height: size)
            .contentShape(shape)
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: shape, prominent: true, toolName: "AI 助手")
        .help(isAIEnabled ? "关闭 AI 算题/画图助手" : "开启 AI 算题/画图助手")
        .accessibilityLabel("AI 助手")
        .accessibilityAddTraits(isAIEnabled ? .isSelected : [])
    }
}

// MARK: - 定制线性矢量图形（零 Emoji / 零外链依赖）

private struct IBBackArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        var path = Path()
        path.move(to: CGPoint(x: 19.0 * sx, y: 12.0 * sy))
        path.addLine(to: CGPoint(x: 5.2 * sx, y: 12.0 * sy))
        path.move(to: CGPoint(x: 11.2 * sx, y: 6.0 * sy))
        path.addLine(to: CGPoint(x: 5.2 * sx, y: 12.0 * sy))
        path.addLine(to: CGPoint(x: 11.2 * sx, y: 18.0 * sy))
        return path
    }
}

private struct IBStrokeWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: w * 0.06, y: h * 0.62))
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.50),
            control1: CGPoint(x: w * 0.20, y: h * 0.08),
            control2: CGPoint(x: w * 0.36, y: h * 0.14)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.94, y: h * 0.38),
            control1: CGPoint(x: w * 0.64, y: h * 0.86),
            control2: CGPoint(x: w * 0.80, y: h * 0.92)
        )
        return path
    }
}

// MARK: - 独立左上角返回主页面按钮（自动避让 iPadOS/Mac Catalyst 窗口红黄绿灯安全区）

/// 独立置顶左上角的圆形液态玻璃返回按钮，彻底与可拖拽浮动工具栏分离，杜绝拖动工具栏时误触返回。
public struct IBStandaloneTopLeftBackButton: View {
    public var title: String
    public var avoidsTrafficLights: Bool
    public var action: () -> Void

    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @State private var measuredGlobalOrigin: CGPoint?

    public init(
        title: String = "返回书架",
        avoidsTrafficLights: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.avoidsTrafficLights = avoidsTrafficLights
        self.action = action
    }

    private var extraLeading: CGFloat {
        guard avoidsTrafficLights, windowChromeMetrics.hasLeadingTrafficLights else { return 0 }
        let origin = measuredGlobalOrigin ?? CGPoint(x: 0, y: windowChromeMetrics.topSafeInset)
        return windowChromeMetrics.leadingClearance(at: origin, existingLeadingPadding: 12)
    }

    private var extraTop: CGFloat {
        guard avoidsTrafficLights, windowChromeMetrics.topSafeInset > 0, let origin = measuredGlobalOrigin else { return 0 }
        return max(0, windowChromeMetrics.topSafeInset - max(0, origin.y))
    }

    public var body: some View {
        let shape = Circle()
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            IBBackArrowShape()
                .stroke(IBToolTint.glyph, style: StrokeStyle(lineWidth: 2.15, lineCap: .round, lineJoin: .round))
                .frame(width: 19, height: 19)
                .frame(width: 38, height: 38)
                .contentShape(shape)
                .modifier(IBToolGlass(shape: shape))
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: shape, prominent: true, toolName: title)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("toolbar.standalone.back")
        .padding(.leading, extraLeading)
        .padding(.top, extraTop)
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin in
            if avoidsTrafficLights {
                measuredGlobalOrigin = origin
            }
        }
    }
}

/// 拖动工具栏进入左/右边缘区时的贴边竖排吸附反馈导轨。
private struct IBSideDockSnapPreviewRail: View {
    let dock: IBFloatingToolboxDock
    let container: CGSize
    let safeBounds: IBFloatingSafeBounds

    var body: some View {
        let railHeight = min(max(container.height * 0.44, 180), max(container.height - safeBounds.verticalSpanAllowance(for: dock) - 24, 180))
        let topOffset = safeBounds.effectiveTopInset(for: dock, horizontalWidth: 46)
        let centerY = min(max(container.height * 0.5, topOffset + railHeight * 0.5 + 8), max(container.height - safeBounds.bottomMargin - railHeight * 0.5 - 8, topOffset + railHeight * 0.5))
        let centerX = dock == .leading ? (IBToolboxDocking.sideInset + 23) : (container.width - IBToolboxDocking.sideInset - 23)
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)

        shape
            .fill(IBColor.accent.opacity(0.14))
            .overlay(
                shape.strokeBorder(IBColor.accent.opacity(0.62), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            )
            .frame(width: 46, height: railHeight)
            .position(x: centerX, y: centerY)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }
}

// MARK: - 分页工具区（第一页常用工具 + 第二页剩余工具/图片/录音/计时，滑动切换不误触工具栏拖拽）

private struct IBPaginatedCoreToolsStrip: View {
    let isVertical: Bool
    let buttonSize: CGFloat
    let iconSize: CGFloat
    let spacing: CGFloat
    let primaryTools: [IBEditorTool]
    let secondaryTools: [IBEditorTool]
    let activeTool: IBEditorTool
    let penColor: Color
    let pencilColor: Color
    let highlighterColor: Color
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isRulerActive: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    @Binding var toolPage: Int
    let onTapTool: (IBEditorTool) -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?

    private var hasSecondPage: Bool {
        !secondaryTools.isEmpty || onAddImage != nil || onToggleAudioRecorder != nil || onToggleStudyTimer != nil
    }

    private var hasLiveUtilityOnPageTwo: Bool {
        toolPage == 0 && (isAudioRecording || isStudyTimerActive)
    }

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))

        layout {
            Group {
                if toolPage == 0 || !hasSecondPage {
                    pageOneButtons
                } else {
                    pageTwoButtons
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 14)
                    .onEnded { value in
                        guard hasSecondPage else { return }
                        let mainDelta = isVertical ? value.translation.height : value.translation.width
                        let crossDelta = isVertical ? value.translation.width : value.translation.height
                        guard abs(mainDelta) > 20, abs(mainDelta) > abs(crossDelta) * 1.15 else { return }
                        let nextPage = mainDelta < 0 ? 1 : 0
                        guard nextPage != toolPage else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(IBMotion.springBase) {
                            toolPage = nextPage
                        }
                    }
            )

            if hasSecondPage {
                IBToolPageSwitcherButton(
                    isVertical: isVertical,
                    page: toolPage,
                    showsLiveDot: hasLiveUtilityOnPageTwo,
                    liveDotColor: isAudioRecording ? IBColor.danger : IBColor.accent
                ) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(IBMotion.springBase) {
                        toolPage = toolPage == 0 ? 1 : 0
                    }
                }
            }
        }
        .onChange(of: hasSecondPage) { _, available in
            if !available && toolPage != 0 {
                toolPage = 0
            }
        }
    }

    private var pageOneButtons: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        return layout {
            ForEach(primaryTools) { tool in
                toolButton(tool)
            }
        }
    }

    private var pageTwoButtons: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        return layout {
            ForEach(secondaryTools) { tool in
                toolButton(tool)
            }

            if let onAddImage {
                IBFloatingActionButton(
                    anchorID: "add-image",
                    icon: .addImage,
                    label: "添加图片",
                    size: buttonSize,
                    iconSize: iconSize,
                    action: onAddImage
                )
            }

            if let onToggleAudioRecorder {
                IBFloatingActionButton(
                    anchorID: "audio-recorder",
                    icon: .audioMic,
                    label: isAudioRecording ? "录音中" : "录音",
                    size: buttonSize,
                    iconSize: iconSize,
                    isActive: isAudioRecording,
                    inkBarColor: isAudioRecording ? IBColor.danger : nil,
                    showsSuccessBadge: false,
                    action: onToggleAudioRecorder
                )
                .overlay(alignment: .topTrailing) {
                    if isAudioRecording {
                        Circle()
                            .fill(IBColor.danger)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.2))
                            .padding(.top, 3)
                            .padding(.trailing, 3)
                            .allowsHitTesting(false)
                    }
                }
            }

            if let onToggleStudyTimer {
                IBFloatingActionButton(
                    anchorID: "study-timer",
                    icon: .timer,
                    label: isStudyTimerActive ? "计时中" : "计时器",
                    size: buttonSize,
                    iconSize: iconSize,
                    isActive: isStudyTimerActive,
                    action: onToggleStudyTimer
                )
                .overlay(alignment: .topTrailing) {
                    if isStudyTimerActive {
                        Circle()
                            .fill(IBColor.accent)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.2))
                            .padding(.top, 3)
                            .padding(.trailing, 3)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func toolButton(_ tool: IBEditorTool) -> some View {
        IBFloatingActionButton(
            anchorID: tool.rawValue,
            icon: iconForTool(tool),
            label: tool.chineseLabel,
            size: buttonSize,
            iconSize: iconSize,
            isActive: tool == .ruler ? (activeTool == .ruler || isRulerActive) : (activeTool == tool),
            inkBarColor: inkBarColor(for: tool),
            action: { onTapTool(tool) }
        )
    }

    private func iconForTool(_ tool: IBEditorTool) -> InkBridgeIconName {
        switch tool {
        case .pen: return .pen
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .eraser: return eraserMode.iconName
        case .text: return .text
        case .lasso: return lassoMode.iconName
        case .tape: return .tape
        case .stickyNote: return .stickyNote
        case .laser: return laserMode == .trail ? .laserTrail : .laserDot
        case .ruler: return .ruler
        }
    }

    private func inkBarColor(for tool: IBEditorTool) -> Color? {
        switch tool {
        case .pen: return penColor
        case .pencil: return pencilColor
        case .highlighter: return highlighterColor
        default: return nil
        }
    }
}

private struct IBToolPageSwitcherButton: View {
    let isVertical: Bool
    let page: Int
    let showsLiveDot: Bool
    let liveDotColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isVertical {
                    VStack(spacing: 2.5) {
                        InkBridgeIcon(
                            page == 0 ? .chevronDown : .chevronLeft,
                            size: 11,
                            color: IBToolTint.glyph.opacity(0.75),
                            strokeWidth: 2.1
                        )
                        .rotationEffect(.degrees(page == 0 ? 0 : 90))
                        VStack(spacing: 2) {
                            Capsule()
                                .fill(page == 0 ? IBToolTint.selected : IBToolTint.glyph.opacity(0.28))
                                .frame(width: 3.5, height: page == 0 ? 6.5 : 3.5)
                            Capsule()
                                .fill(page == 1 ? IBToolTint.selected : IBToolTint.glyph.opacity(0.28))
                                .frame(width: 3.5, height: page == 1 ? 6.5 : 3.5)
                        }
                    }
                    .frame(width: 30, height: 28)
                } else {
                    VStack(spacing: 2.5) {
                        InkBridgeIcon(
                            page == 0 ? .chevronRight : .chevronLeft,
                            size: 11.5,
                            color: IBToolTint.glyph.opacity(0.78),
                            strokeWidth: 2.1
                        )
                        HStack(spacing: 2.5) {
                            Capsule()
                                .fill(page == 0 ? IBToolTint.selected : IBToolTint.glyph.opacity(0.28))
                                .frame(width: page == 0 ? 7 : 3.5, height: 3.5)
                            Capsule()
                                .fill(page == 1 ? IBToolTint.selected : IBToolTint.glyph.opacity(0.28))
                                .frame(width: page == 1 ? 7 : 3.5, height: 3.5)
                        }
                    }
                    .frame(width: 24, height: 30)
                }

                if showsLiveDot {
                    Circle()
                        .fill(liveDotColor)
                        .frame(width: 5.5, height: 5.5)
                        .overlay(Circle().stroke(IBColor.surfaceRaised, lineWidth: 1.0))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 2)
                        .padding(.trailing, 2)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Capsule(), prominent: true, toolName: page == 0 ? "更多工具（第 2 页）" : "常用工具（第 1 页）")
        .help(page == 0 ? "切换至第二页更多工具（文本、胶带、便签、激光、图片、录音、计时）" : "返回第一页常用工具")
        .accessibilityLabel(page == 0 ? "切换到第二页更多工具" : "返回第一页常用工具")
        .accessibilityIdentifier("toolbar.page.switch")
    }
}

/// 「自定义常用工具第一页」弹窗（勾选增删 + 自由排序 + 实时预览）。
private struct IBPrimaryToolbarToolsCustomizerSheet: View {
    @Bindable var store: InkBridgePreferencesStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.primaryToolbarTools) { tool in
                                HStack(spacing: 5) {
                                    InkBridgeIcon(iconName(for: tool), size: 15, color: IBColor.accent)
                                    Text(tool.chineseLabel)
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textPrimary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(Capsule().fill(IBColor.surfaceSunken))
                                .overlay(Capsule().stroke(IBColor.lineHairline, lineWidth: 0.8))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("第一页工具栏实时预览（共 \(store.primaryToolbarTools.count) 项）")
                }

                Section {
                    ForEach(Array(store.primaryToolbarTools.enumerated()), id: \.element.id) { index, tool in
                        HStack(spacing: 12) {
                            InkBridgeIcon(iconName(for: tool), size: 18, color: IBColor.textPrimary)
                                .frame(width: 24)
                            Text(tool.chineseLabel)
                                .font(IBFont.subheadMedium)
                                .foregroundStyle(IBColor.textPrimary)
                            Spacer()

                            HStack(spacing: 4) {
                                Button {
                                    movePrimary(from: index, to: index - 1)
                                } label: {
                                    InkBridgeIcon(.chevronLeft, size: 14, color: index == 0 ? IBColor.textDisabled : IBColor.textSecondary)
                                        .rotationEffect(.degrees(90))
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(IBColor.surfaceSunken))
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)
                                .accessibilityLabel("上移\(tool.chineseLabel)")

                                Button {
                                    movePrimary(from: index, to: index + 1)
                                } label: {
                                    InkBridgeIcon(.chevronDown, size: 14, color: index == store.primaryToolbarTools.count - 1 ? IBColor.textDisabled : IBColor.textSecondary)
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(IBColor.surfaceSunken))
                                }
                                .buttonStyle(.plain)
                                .disabled(index == store.primaryToolbarTools.count - 1)
                                .accessibilityLabel("下移\(tool.chineseLabel)")

                                Button {
                                    removePrimary(tool)
                                } label: {
                                    InkBridgeIcon(.close, size: 13, color: store.primaryToolbarTools.count <= 1 ? IBColor.textDisabled : IBColor.danger)
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(IBColor.surfaceSunken))
                                }
                                .buttonStyle(.plain)
                                .disabled(store.primaryToolbarTools.count <= 1)
                                .accessibilityLabel("移出第一页：\(tool.chineseLabel)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { offsets, destination in
                        var updated = store.primaryToolbarTools
                        updated.move(fromOffsets: offsets, toOffset: destination)
                        store.primaryToolbarTools = updated
                    }
                } header: {
                    Text("第一页常用工具（支持拖拽或点按箭头排序）")
                }

                if !store.secondaryToolbarTools.isEmpty {
                    Section {
                        ForEach(store.secondaryToolbarTools) { tool in
                            Button {
                                addPrimary(tool)
                            } label: {
                                HStack(spacing: 12) {
                                    InkBridgeIcon(iconName(for: tool), size: 18, color: IBColor.textSecondary)
                                        .frame(width: 24)
                                    Text(tool.chineseLabel)
                                        .font(IBFont.subhead)
                                        .foregroundStyle(IBColor.textPrimary)
                                    Spacer()
                                    HStack(spacing: 4) {
                                        InkBridgeIcon(.plus, size: 13, color: IBColor.accent)
                                        Text("加入第一页")
                                            .font(IBFont.caption)
                                            .foregroundStyle(IBColor.accent)
                                    }
                                    .padding(.horizontal, 9)
                                    .frame(height: 26)
                                    .background(Capsule().fill(IBColor.accentSoft))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text("第二页更多工具（向右滑动工具区可见，并附带图片/录音/计时）")
                    }
                }
            }
            .navigationTitle("自定义常用工具第一页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认 6 项") {
                        UISelectionFeedbackGenerator().selectionChanged()
                        store.resetPrimaryToolbarTools()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func movePrimary(from source: Int, to destination: Int) {
        var list = store.primaryToolbarTools
        guard list.indices.contains(source), list.indices.contains(destination) else { return }
        let item = list.remove(at: source)
        list.insert(item, at: destination)
        store.primaryToolbarTools = list
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func removePrimary(_ tool: IBEditorTool) {
        guard store.primaryToolbarTools.count > 1 else { return }
        store.primaryToolbarTools = store.primaryToolbarTools.filter { $0 != tool }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func addPrimary(_ tool: IBEditorTool) {
        var list = store.primaryToolbarTools
        guard !list.contains(tool) else { return }
        list.append(tool)
        store.primaryToolbarTools = list
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func iconName(for tool: IBEditorTool) -> InkBridgeIconName {
        switch tool {
        case .pen: return .pen
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .eraser: return .eraserPartial
        case .lasso: return .lasso
        case .ruler: return .ruler
        case .text: return .text
        case .tape: return .tape
        case .stickyNote: return .stickyNote
        case .laser: return .laserDot
        }
    }
}

// MARK: - FloatingFullscreenToolboxView（极简全屏唯一液态玻璃悬浮工具箱 + 内置弹出属性栏）

/// 极简全屏纯净画布下唯一保留的原生 `Glass.regular.interactive()` 液态玻璃悬浮工具箱：
/// - 全部子视图均拆分为独立轻量 `struct` + `ForEach`，杜绝 Debug 栈溢出；
/// - 自由拖拽 + 四边自适应横/竖排吸附 + 一键折叠为极小贴边微囊；
/// - 点击当前已选工具或 `⌄`/`⌃` 按钮，直接在全屏态弹出/隐藏上下文属性栏与 12 格蓝色粗细条，无需退出全屏即可快速换色与调粗细。
public struct FloatingFullscreenToolboxView: View {
    public var activeTool: IBEditorTool
    public var penColor: Color
    public var pencilColor: Color
    public var highlighterColor: Color
    public var activeInkColor: Color
    public var activeInkColorModel: InkColor
    public var activeLineWidth: Double
    public var eraserMode: IBEraserMode
    public var eraserSize: Double
    public var lassoMode: IBLassoSelectionMode
    public var tapeStyle: TapeStyle
    public var stickyNoteStyle: StickyNotePaperStyle
    public var laserMode: LaserPointerMode
    public var laserSettings: LaserSettings
    public var isRulerActive: Bool
    public var canUndo: Bool
    public var canRedo: Bool
    public var isAIEnabled: Bool
    public var isProjecting: Bool
    public var showsExternalProjectionButton: Bool
    public var isPageDrawerOpen: Bool
    public var isStylePopoverOpen: Bool
    public var isAudioRecording: Bool
    public var isStudyTimerActive: Bool

    @Binding public var favorites: FavoriteToolBarCollection

    public var onUndo: () -> Void
    public var onRedo: () -> Void
    public var onSelectTool: (IBEditorTool) -> Void
    public var onOpenStylePopover: ((IBEditorTool) -> Void)?
    public var onSelectQuickColor: ((InkColor) -> Void)?
    public var onSelectQuickLineWidth: ((Double) -> Void)?
    public var onSelectEraserMode: ((IBEraserMode) -> Void)?
    public var onSelectEraserSize: ((Double) -> Void)?
    public var onSelectTapeStyle: ((TapeStyle) -> Void)?
    public var onRevealAllTapes: (() -> Void)?
    public var onCoverAllTapes: (() -> Void)?
    public var onSelectStickyNoteStyle: ((StickyNotePaperStyle) -> Void)?
    public var onAddStickyNote: (() -> Void)?
    public var onPeelAllStickyNotes: (() -> Void)?
    public var onUnpeelAllStickyNotes: (() -> Void)?
    public var onSelectLaserColor: ((InkColor) -> Void)?
    public var onSelectLaserMode: ((LaserPointerMode) -> Void)?
    public var onSelectLassoMode: ((IBLassoSelectionMode) -> Void)?
    public var onLassoSendToAI: (() -> Void)?
    public var onClearCurrentLayer: (() -> Void)?
    public var onAddTextBox: (() -> Void)?
    public var onAddImage: (() -> Void)?
    public var onToggleAudioRecorder: (() -> Void)?
    public var onToggleStudyTimer: (() -> Void)?
    public var onSelectFavoriteSlot: (FavoriteToolSlot) -> Void
    public var onAddCurrentToolToFavorites: () -> Void
    public var onEditFavoriteSlot: ((FavoriteToolSlot) -> Void)?
    public var onToggleAI: () -> Void
    public var onTogglePageManager: () -> Void
    public var onToggleProjection: () -> Void
    public var onExitFullscreen: () -> Void
    public var onTopOccupiedHeightChanged: ((CGFloat) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @Namespace private var glassNamespace
    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var dockState: IBFloatingToolboxState = IBFloatingToolboxState.load()
    @State private var toolPage: Int = 0
    @State private var isPropertiesExpanded = false
    @State private var isWidthScaleExpanded = false
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging = false
    @State private var dragSnapPreviewDock: IBFloatingToolboxDock?
    @State private var showFavoritesQuickPopover = false
    @State private var measuredStackSize: CGSize = CGSize(width: 540, height: 46)

    func initiallyExpanded(at dock: IBFloatingToolboxDock, withWidthScale: Bool) -> Self {
        var view = self
        view._dockState = State(initialValue: IBFloatingToolboxState(xRatio: 0.5, yRatio: 0.5, dock: dock, isCollapsed: false))
        view._isPropertiesExpanded = State(initialValue: true)
        view._isWidthScaleExpanded = State(initialValue: withWidthScale && activeTool.isWritingTool)
        return view
    }

    private var supportsInlineProperties: Bool {
        onSelectQuickColor != nil || onOpenStylePopover != nil
    }

    public init(
        activeTool: IBEditorTool,
        penColor: Color,
        pencilColor: Color,
        highlighterColor: Color,
        activeInkColor: Color,
        activeInkColorModel: InkColor? = nil,
        activeLineWidth: Double = 2.4,
        eraserMode: IBEraserMode,
        eraserSize: Double = 14.0,
        lassoMode: IBLassoSelectionMode = .freeform,
        tapeStyle: TapeStyle = .classicCream,
        stickyNoteStyle: StickyNotePaperStyle = .warmButter,
        laserMode: LaserPointerMode,
        laserSettings: LaserSettings = LaserSettings(),
        isRulerActive: Bool,
        canUndo: Bool,
        canRedo: Bool,
        isAIEnabled: Bool,
        isProjecting: Bool,
        showsExternalProjectionButton: Bool = false,
        isPageDrawerOpen: Bool,
        isStylePopoverOpen: Bool = false,
        isAudioRecording: Bool = false,
        isStudyTimerActive: Bool = false,
        favorites: Binding<FavoriteToolBarCollection>,
        onUndo: @escaping () -> Void,
        onRedo: @escaping () -> Void,
        onSelectTool: @escaping (IBEditorTool) -> Void,
        onOpenStylePopover: ((IBEditorTool) -> Void)? = nil,
        onSelectQuickColor: ((InkColor) -> Void)? = nil,
        onSelectQuickLineWidth: ((Double) -> Void)? = nil,
        onSelectEraserMode: ((IBEraserMode) -> Void)? = nil,
        onSelectEraserSize: ((Double) -> Void)? = nil,
        onSelectTapeStyle: ((TapeStyle) -> Void)? = nil,
        onRevealAllTapes: (() -> Void)? = nil,
        onCoverAllTapes: (() -> Void)? = nil,
        onSelectStickyNoteStyle: ((StickyNotePaperStyle) -> Void)? = nil,
        onAddStickyNote: (() -> Void)? = nil,
        onPeelAllStickyNotes: (() -> Void)? = nil,
        onUnpeelAllStickyNotes: (() -> Void)? = nil,
        onSelectLaserColor: ((InkColor) -> Void)? = nil,
        onSelectLaserMode: ((LaserPointerMode) -> Void)? = nil,
        onSelectLassoMode: ((IBLassoSelectionMode) -> Void)? = nil,
        onLassoSendToAI: (() -> Void)? = nil,
        onClearCurrentLayer: (() -> Void)? = nil,
        onAddTextBox: (() -> Void)? = nil,
        onAddImage: (() -> Void)? = nil,
        onToggleAudioRecorder: (() -> Void)? = nil,
        onToggleStudyTimer: (() -> Void)? = nil,
        onSelectFavoriteSlot: @escaping (FavoriteToolSlot) -> Void,
        onAddCurrentToolToFavorites: @escaping () -> Void,
        onEditFavoriteSlot: ((FavoriteToolSlot) -> Void)? = nil,
        onToggleAI: @escaping () -> Void,
        onTogglePageManager: @escaping () -> Void,
        onToggleProjection: @escaping () -> Void,
        onExitFullscreen: @escaping () -> Void,
        onTopOccupiedHeightChanged: ((CGFloat) -> Void)? = nil
    ) {
        self.activeTool = activeTool
        self.penColor = penColor
        self.pencilColor = pencilColor
        self.highlighterColor = highlighterColor
        self.activeInkColor = activeInkColor
        self.activeInkColorModel = activeInkColorModel ?? InkColor(uiColor: UIColor(activeInkColor))
        self.activeLineWidth = activeLineWidth
        self.eraserMode = eraserMode
        self.eraserSize = eraserSize
        self.lassoMode = lassoMode
        self.tapeStyle = tapeStyle
        self.stickyNoteStyle = stickyNoteStyle
        self.laserMode = laserMode
        self.laserSettings = laserSettings
        self.isRulerActive = isRulerActive
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isAIEnabled = isAIEnabled
        self.isProjecting = isProjecting
        self.showsExternalProjectionButton = showsExternalProjectionButton
        self.isPageDrawerOpen = isPageDrawerOpen
        self.isStylePopoverOpen = isStylePopoverOpen
        self.isAudioRecording = isAudioRecording
        self.isStudyTimerActive = isStudyTimerActive
        self._favorites = favorites
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onSelectTool = onSelectTool
        self.onOpenStylePopover = onOpenStylePopover
        self.onSelectQuickColor = onSelectQuickColor
        self.onSelectQuickLineWidth = onSelectQuickLineWidth
        self.onSelectEraserMode = onSelectEraserMode
        self.onSelectEraserSize = onSelectEraserSize
        self.onSelectTapeStyle = onSelectTapeStyle
        self.onRevealAllTapes = onRevealAllTapes
        self.onCoverAllTapes = onCoverAllTapes
        self.onSelectStickyNoteStyle = onSelectStickyNoteStyle
        self.onAddStickyNote = onAddStickyNote
        self.onPeelAllStickyNotes = onPeelAllStickyNotes
        self.onUnpeelAllStickyNotes = onUnpeelAllStickyNotes
        self.onSelectLaserColor = onSelectLaserColor
        self.onSelectLaserMode = onSelectLaserMode
        self.onSelectLassoMode = onSelectLassoMode
        self.onLassoSendToAI = onLassoSendToAI
        self.onClearCurrentLayer = onClearCurrentLayer
        self.onAddTextBox = onAddTextBox
        self.onAddImage = onAddImage
        self.onToggleAudioRecorder = onToggleAudioRecorder
        self.onToggleStudyTimer = onToggleStudyTimer
        self.onSelectFavoriteSlot = onSelectFavoriteSlot
        self.onAddCurrentToolToFavorites = onAddCurrentToolToFavorites
        self.onEditFavoriteSlot = onEditFavoriteSlot
        self.onToggleAI = onToggleAI
        self.onTogglePageManager = onTogglePageManager
        self.onToggleProjection = onToggleProjection
        self.onExitFullscreen = onExitFullscreen
        self.onTopOccupiedHeightChanged = onTopOccupiedHeightChanged
    }

    private func effectiveTopOccupiedHeight(topInset: CGFloat) -> CGFloat {
        let occupiesTop = (dockState.dock == .top)
            || (dockState.dock == .floatingHorizontal && dockState.yRatio < 0.25)
        guard occupiesTop else { return 0 }
        let extraTop = max(0, topInset - 12)
        if dockState.isCollapsed { return 54 + extraTop }
        return (isPropertiesExpanded && supportsInlineProperties ? 104 : 62) + extraTop
    }

    public var body: some View {
        GeometryReader { proxy in
            let container = proxy.size
            let isVertical = dockState.dock.isVertical
            let safeBounds = IBFloatingSafeBounds(
                container: container,
                stageGlobalOrigin: proxy.frame(in: .global).origin,
                proxySafeArea: proxy.safeAreaInsets,
                chromeMetrics: windowChromeMetrics,
                baseTopInset: 12,
                edgeMargin: 12
            )
            let horizontalSpan = dockState.isCollapsed ? CGFloat(64) : min(measuredStackSize.width, max(container.width - 24, 160))
            let resolvedTopInset = safeBounds.effectiveTopInset(for: dockState.dock, horizontalWidth: horizontalSpan)
            let topOccupiedHeight = effectiveTopOccupiedHeight(topInset: resolvedTopInset)
            let center = resolvedCenter(in: container, isVertical: isVertical, safeBounds: safeBounds)
            let openAbove = !isVertical && (dockState.dock == .bottom || (dockState.dock == .floatingHorizontal && dockState.yRatio >= 0.65))

            ZStack(alignment: .topLeading) {
                if showFavoritesQuickPopover && !dockState.isCollapsed {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(IBMotion.easeFast) {
                                showFavoritesQuickPopover = false
                                isWidthScaleExpanded = false
                            }
                        }
                }

                if isDragging, let previewDock = dragSnapPreviewDock, previewDock.isVertical {
                    IBSideDockSnapPreviewRail(dock: previewDock, container: container, safeBounds: safeBounds)
                        .zIndex(1)
                }

                IBLiquidGlassContainer(spacing: 10) {
                    ZStack(alignment: .topLeading) {
                        if showFavoritesQuickPopover && !dockState.isCollapsed {
                            IBFullscreenFavoritesPopover(
                                activeTool: activeTool,
                                favorites: $favorites,
                                dock: dockState.dock,
                                toolboxCenter: center,
                                container: container,
                                topSafeMargin: max(12, safeBounds.belowTrafficLightsTop),
                                onSelectFavoriteSlot: { slot in
                                    onSelectFavoriteSlot(slot)
                                    withAnimation(IBMotion.easeFast) {
                                        showFavoritesQuickPopover = false
                                    }
                                },
                                onAddCurrentToolToFavorites: onAddCurrentToolToFavorites,
                                onEditFavoriteSlot: onEditFavoriteSlot.map { callback in
                                    { slot in
                                        showFavoritesQuickPopover = false
                                        callback(slot)
                                    }
                                }
                            )
                            .ibGlassMorph(id: "fs-favorites-pop", in: glassNamespace)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            .zIndex(2)
                        }

                        if dockState.isCollapsed {
                            IBFullscreenCollapsedPill(
                                dock: dockState.dock,
                                activeInkColor: activeInkColor,
                                isAIEnabled: isAIEnabled,
                                onExpand: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                                        dockState.isCollapsed = false
                                    }
                                    dockState.save()
                                }
                            )
                            .ibGlassMorph(id: "fs-main-capsule", in: glassNamespace)
                            .simultaneousGesture(dragGesture(in: container, safeBounds: safeBounds))
                            .toolboxPosition(center: center, dock: dockState.dock, container: container, mainWidth: 40)
                            .transition(.scale(scale: 0.88).combined(with: .opacity))
                            .zIndex(3)
                        } else {
                            fullscreenStackView(container: container, safeBounds: safeBounds, isVertical: isVertical, openAbove: openAbove)
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                    if size.width > 20, size.height > 20 { measuredStackSize = size }
                                }
                                .toolboxPosition(center: center, dock: dockState.dock, container: container, mainWidth: 46)
                                .transition(.scale(scale: 0.92).combined(with: .opacity))
                                .zIndex(3)
                        }
                    }
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: dockState.isCollapsed)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: dockState.dock)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isPropertiesExpanded)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isWidthScaleExpanded)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: measuredStackSize)
                }
            }
            .coordinateSpace(name: "fullscreenToolboxStage")
            .onChange(of: activeTool) { _, nextTool in
                if !nextTool.isWritingTool && isWidthScaleExpanded {
                    isWidthScaleExpanded = false
                }
            }
            .onChange(of: isStylePopoverOpen) { _, open in
                if open && isWidthScaleExpanded {
                    isWidthScaleExpanded = false
                }
            }
            .onChange(of: topOccupiedHeight, initial: true) { _, height in
                onTopOccupiedHeightChanged?(height)
            }
            .onDisappear {
                onTopOccupiedHeightChanged?(0)
            }
        }
    }

    @ViewBuilder
    private func fullscreenStackView(container: CGSize, safeBounds: IBFloatingSafeBounds, isVertical: Bool, openAbove: Bool) -> some View {
        let mainCapsule = IBFullscreenExpandedCapsule(
            container: container,
            verticalAllowance: safeBounds.verticalSpanAllowance(for: dockState.dock),
            dock: dockState.dock,
            activeTool: activeTool,
            penColor: penColor,
            pencilColor: pencilColor,
            highlighterColor: highlighterColor,
            activeInkColor: activeInkColor,
            eraserMode: eraserMode,
            lassoMode: lassoMode,
            laserMode: laserMode,
            isRulerActive: isRulerActive,
            canUndo: canUndo,
            canRedo: canRedo,
            isAIEnabled: isAIEnabled,
            isProjecting: isProjecting,
            showsExternalProjectionButton: showsExternalProjectionButton,
            isPageDrawerOpen: isPageDrawerOpen,
            isAudioRecording: isAudioRecording,
            isStudyTimerActive: isStudyTimerActive,
            primaryTools: prefs.primaryToolbarTools,
            secondaryTools: prefs.secondaryToolbarTools,
            toolPage: $toolPage,
            showFavoritesQuickPopover: showFavoritesQuickPopover,
            supportsInlineProperties: supportsInlineProperties,
            isPropertiesExpanded: isPropertiesExpanded,
            isDragging: isDragging,
            onDragGesture: dragGesture(in: container, safeBounds: safeBounds),
            onCollapse: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showFavoritesQuickPopover = false
                isPropertiesExpanded = false
                isWidthScaleExpanded = false
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    dockState.isCollapsed = true
                }
                dockState.save()
            },
            onUndo: onUndo,
            onRedo: onRedo,
            onSelectTool: handleFullscreenToolTap,
            onAddImage: onAddImage,
            onToggleAudioRecorder: onToggleAudioRecorder,
            onToggleStudyTimer: onToggleStudyTimer,
            onToggleProperties: toggleFullscreenProperties,
            onToggleFavoritesPopover: {
                isWidthScaleExpanded = false
                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    showFavoritesQuickPopover.toggle()
                }
            },
            onToggleAI: {
                showFavoritesQuickPopover = false
                onToggleAI()
            },
            onTogglePageManager: {
                showFavoritesQuickPopover = false
                onTogglePageManager()
            },
            onToggleProjection: {
                showFavoritesQuickPopover = false
                onToggleProjection()
            },
            onExitFullscreen: {
                showFavoritesQuickPopover = false
                isPropertiesExpanded = false
                isWidthScaleExpanded = false
                onExitFullscreen()
            }
        )

        let propsCluster = IBToolPropertiesGroup(
            isVertical: isVertical,
            activeTool: activeTool,
            activeInkColor: activeInkColorModel,
            activeLineWidth: activeLineWidth,
            eraserMode: eraserMode,
            eraserSize: eraserSize,
            lassoMode: lassoMode,
            tapeStyle: tapeStyle,
            stickyNoteStyle: stickyNoteStyle,
            laserSettings: laserSettings,
            isRulerActive: isRulerActive,
            isStylePopoverOpen: isStylePopoverOpen,
            isWidthScaleExpanded: isWidthScaleExpanded,
            onSelectQuickColor: { onSelectQuickColor?($0) },
            onTapQuickLineWidth: handleFullscreenQuickWidthTap,
            onOpenStylePopover: { tool in
                isWidthScaleExpanded = false
                if let cb = onOpenStylePopover {
                    cb(tool)
                } else {
                    onSelectTool(tool)
                }
            },
            onSelectEraserMode: { onSelectEraserMode?($0) },
            onSelectEraserSize: { onSelectEraserSize?($0) },
            onSelectTapeStyle: { onSelectTapeStyle?($0) },
            onRevealAllTapes: { onRevealAllTapes?() },
            onCoverAllTapes: { onCoverAllTapes?() },
            onSelectStickyNoteStyle: { onSelectStickyNoteStyle?($0) },
            onAddStickyNote: { onAddStickyNote?() },
            onPeelAllStickyNotes: { onPeelAllStickyNotes?() },
            onUnpeelAllStickyNotes: { onUnpeelAllStickyNotes?() },
            onSelectLaserColor: { onSelectLaserColor?($0) },
            onSelectLaserMode: { onSelectLaserMode?($0) },
            onSelectLassoMode: { onSelectLassoMode?($0) },
            onLassoSendToAI: { onLassoSendToAI?() },
            onClearCurrentLayer: onClearCurrentLayer,
            onAddTextBox: { onAddTextBox?() },
            onToggleRuler: { onSelectTool(.ruler) }
        )

        IBToolPanel(
            vertical: isVertical, propertiesFirst: isVertical ? dockState.dock == .trailing : openAbove,
            expanded: isPropertiesExpanded && supportsInlineProperties, isAIEnabled: isAIEnabled,
            main: mainCapsule, properties: propsCluster
        )
        .environment(\.ibToolLaserInk, laserSettings.color.swiftUIColor)
        .ibGlassMorph(id: "fs-main-capsule", in: glassNamespace)
    }

    private func handleFullscreenToolTap(_ tool: IBEditorTool) {
        showFavoritesQuickPopover = false
        if tool == .ruler {
            onSelectTool(.ruler)
            return
        }
        if supportsInlineProperties && tool == activeTool {
            toggleFullscreenProperties()
            return
        }
        isWidthScaleExpanded = false
        onSelectTool(tool)
    }

    private func toggleFullscreenProperties() {
        UISelectionFeedbackGenerator().selectionChanged()
        showFavoritesQuickPopover = false
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            isPropertiesExpanded.toggle()
            if !isPropertiesExpanded {
                isWidthScaleExpanded = false
            }
        }
    }

    private func handleFullscreenQuickWidthTap(_ width: Double, isAlreadySelected: Bool) {
        UISelectionFeedbackGenerator().selectionChanged()
        if isAlreadySelected {
            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                isWidthScaleExpanded.toggle()
            }
        } else {
            onSelectQuickLineWidth?(width)
        }
    }

    private func resolvedGeometry(
        in container: CGSize,
        isVertical: Bool,
        safeBounds: IBFloatingSafeBounds,
        translation: CGSize? = nil
    ) -> (center: CGPoint, unclampedFrame: CGRect, horizontalOvershoot: CGFloat) {
        let delta = translation ?? dragTranslation
        let edgeMargin = safeBounds.edgeMargin
        let bottomMargin = safeBounds.bottomMargin
        let activeSize: CGSize
        if dockState.isCollapsed {
            activeSize = isVertical ? CGSize(width: 40, height: 56) : CGSize(width: 64, height: 42)
        } else {
            let maxW = max(container.width - edgeMargin * 2, 160)
            let verticalTop = safeBounds.effectiveTopInset(for: dockState.dock, horizontalWidth: 46)
            let maxH = max(container.height - verticalTop - bottomMargin, 160)
            activeSize = CGSize(
                width: min(measuredStackSize.width, maxW),
                height: isVertical ? min(measuredStackSize.height, maxH)
                    : (isPropertiesExpanded && supportsInlineProperties ? 92 : 46)
            )
        }

        let topInset = safeBounds.effectiveTopInset(for: dockState.dock, horizontalWidth: activeSize.width)
        let halfW = activeSize.width * 0.5
        let halfH = activeSize.height * 0.5
        let standardMinX = min(edgeMargin + halfW, container.width * 0.5)
        let maxX = max(container.width - edgeMargin - halfW, container.width * 0.5)
        let minY = min(topInset + halfH, container.height * 0.5)
        let maxY = max(container.height - bottomMargin - halfH, minY)

        let baseX: CGFloat
        let baseY: CGFloat
        switch dockState.dock {
        case .leading:
            baseX = standardMinX
            baseY = container.height * CGFloat(dockState.yRatio)
        case .trailing:
            baseX = maxX
            baseY = container.height * CGFloat(dockState.yRatio)
        case .top:
            baseX = container.width * CGFloat(dockState.xRatio)
            baseY = minY
        case .bottom:
            baseX = container.width * CGFloat(dockState.xRatio)
            baseY = maxY
        case .floatingHorizontal:
            baseX = container.width * CGFloat(dockState.xRatio)
            baseY = container.height * CGFloat(dockState.yRatio)
        }

        var liveY = min(max(baseY + delta.height, minY), maxY)
        let minX = safeBounds.minCenterX(for: dockState.dock, horizontalWidth: activeSize.width, topEdgeY: liveY - halfH)
        let unclampedX = baseX + delta.width
        let clampedX = min(max(unclampedX, minX), maxX)
        let horizontalOvershoot = isVertical ? 0 : (unclampedX - clampedX)
        let rubberX = isDragging ? (clampedX + min(max(horizontalOvershoot * 0.14, -20), 20)) : clampedX
        var liveX = isVertical
            ? IBToolboxDocking.sideCenter(in: container.width, dock: dockState.dock,
                                         mainWidth: dockState.isCollapsed ? 40 : 46, translation: delta.width)
            : rubberX

        if !isVertical && safeBounds.hasTopLeftTrafficLights
            && liveY - halfH < safeBounds.localTrafficLightsMaxY + 4
            && liveX - halfW < safeBounds.topRowLeadingClearX - 1 {
            if safeBounds.topRowLeadingClearX + activeSize.width + edgeMargin <= container.width {
                liveX = min(max(liveX, safeBounds.topRowLeadingClearX + halfW), maxX)
            } else {
                liveY = min(max(liveY, safeBounds.belowTrafficLightsTop + halfH), maxY)
            }
        }
        let unclampedFrame = CGRect(
            x: unclampedX - halfW,
            y: liveY - halfH,
            width: activeSize.width,
            height: activeSize.height
        )
        return (CGPoint(x: liveX, y: liveY), unclampedFrame, horizontalOvershoot)
    }

    private func resolvedCenter(in container: CGSize, isVertical: Bool, safeBounds: IBFloatingSafeBounds, translation: CGSize? = nil) -> CGPoint {
        resolvedGeometry(in: container, isVertical: isVertical, safeBounds: safeBounds, translation: translation).center
    }

    private func dragGesture(in container: CGSize, safeBounds: IBFloatingSafeBounds) -> _EndedGesture<_ChangedGesture<DragGesture>> {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("fullscreenToolboxStage"))
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    showFavoritesQuickPopover = false
                }
                dragTranslation = value.translation
                let geom = resolvedGeometry(
                    in: container,
                    isVertical: dockState.dock.isVertical,
                    safeBounds: safeBounds,
                    translation: value.translation
                )
                let candidate = IBToolboxDocking.target(
                    at: value.location,
                    in: container,
                    from: dockState.dock,
                    translation: value.translation,
                    unclampedBarFrame: geom.unclampedFrame,
                    horizontalClampOvershoot: geom.horizontalOvershoot
                )
                let nextPreview: IBFloatingToolboxDock? = candidate.isVertical ? candidate : nil
                if nextPreview != dragSnapPreviewDock {
                    if nextPreview != nil {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    withAnimation(IBMotion.easeFast) {
                        dragSnapPreviewDock = nextPreview
                    }
                }
            }
            .onEnded { value in
                let geom = resolvedGeometry(
                    in: container,
                    isVertical: dockState.dock.isVertical,
                    safeBounds: safeBounds,
                    translation: value.translation
                )
                isDragging = false
                dragSnapPreviewDock = nil
                let nextDock = IBToolboxDocking.target(
                    at: value.location,
                    in: container,
                    from: dockState.dock,
                    translation: value.translation,
                    unclampedBarFrame: geom.unclampedFrame,
                    horizontalClampOvershoot: geom.horizontalOvershoot
                )
                let changedAxis = nextDock.isVertical != dockState.dock.isVertical
                let target = changedAxis ? value.location : geom.center
                let nextXRatio = Double(target.x / max(1, container.width))
                let nextYRatio = Double(target.y / max(1, container.height))

                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    dockState.dock = nextDock
                    dockState.xRatio = min(max(nextXRatio, 0.05), 0.95)
                    dockState.yRatio = min(max(nextYRatio, 0.05), 0.95)
                    dragTranslation = .zero
                }
                dockState.save()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

// MARK: 全屏悬浮工具箱独立轻量结构体

private struct IBFullscreenCollapsedPill: View {
    let dock: IBFloatingToolboxDock
    let activeInkColor: Color
    let isAIEnabled: Bool
    let onExpand: () -> Void

    private var chevron: InkBridgeIconName {
        switch dock {
        case .leading: return .chevronRight
        case .trailing: return .chevronLeft
        case .top: return .chevronDown
        case .bottom, .floatingHorizontal: return .fullscreen
        }
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: onExpand) {
            Group {
                if dock.isVertical {
                    VStack(spacing: 6) {
                        dot
                        InkBridgeIcon(chevron, size: 16, color: IBToolTint.glyph, strokeWidth: 2.05)
                    }
                    .frame(width: 40, height: 56)
                } else {
                    HStack(spacing: 6) {
                        dot
                        InkBridgeIcon(chevron, size: 16, color: IBToolTint.glyph, strokeWidth: 2.05)
                    }
                    .frame(width: 64, height: 42)
                }
            }
            .modifier(IBToolGlass(shape: shape))
            .overlay {
                if isAIEnabled {
                    shape.stroke(IBColor.aiLine, lineWidth: 1.2)
                }
            }
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: shape, prominent: true, toolName: "展开工具栏")
        .accessibilityLabel("展开全屏悬浮工具箱")
    }

    private var dot: some View {
        Circle()
            .fill(activeInkColor)
            .frame(width: 12, height: 12)
            .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.4))
    }
}

private struct IBFullscreenExpandedCapsule<DragG: Gesture>: View {
    let container: CGSize
    var verticalAllowance: CGFloat = 32
    let dock: IBFloatingToolboxDock
    let activeTool: IBEditorTool
    let penColor: Color
    let pencilColor: Color
    let highlighterColor: Color
    let activeInkColor: Color
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isRulerActive: Bool
    let canUndo: Bool
    let canRedo: Bool
    let isAIEnabled: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let isPageDrawerOpen: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    let primaryTools: [IBEditorTool]
    let secondaryTools: [IBEditorTool]
    @Binding var toolPage: Int
    let showFavoritesQuickPopover: Bool
    let supportsInlineProperties: Bool
    let isPropertiesExpanded: Bool
    let isDragging: Bool
    let onDragGesture: DragG
    let onCollapse: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onSelectTool: (IBEditorTool) -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?
    let onToggleProperties: () -> Void
    let onToggleFavoritesPopover: () -> Void
    let onToggleAI: () -> Void
    let onTogglePageManager: () -> Void
    let onToggleProjection: () -> Void
    let onExitFullscreen: () -> Void

    var body: some View {
        let isVertical = dock.isVertical
        let maxSpan = isVertical
            ? max(container.height - verticalAllowance, 1)
            : max(container.width - 28, 1)

        let coreStrip = IBFullscreenCoreStrip(
            dock: dock,
            activeTool: activeTool,
            penColor: penColor,
            pencilColor: pencilColor,
            highlighterColor: highlighterColor,
            activeInkColor: activeInkColor,
            eraserMode: eraserMode,
            lassoMode: lassoMode,
            laserMode: laserMode,
            isRulerActive: isRulerActive,
            canUndo: canUndo,
            canRedo: canRedo,
            isAIEnabled: isAIEnabled,
            isProjecting: isProjecting,
            showsExternalProjectionButton: showsExternalProjectionButton,
            isPageDrawerOpen: isPageDrawerOpen,
            isAudioRecording: isAudioRecording,
            isStudyTimerActive: isStudyTimerActive,
            primaryTools: primaryTools,
            secondaryTools: secondaryTools,
            toolPage: $toolPage,
            showFavoritesQuickPopover: showFavoritesQuickPopover,
            supportsInlineProperties: supportsInlineProperties,
            isPropertiesExpanded: isPropertiesExpanded,
            onUndo: onUndo,
            onRedo: onRedo,
            onSelectTool: onSelectTool,
            onAddImage: onAddImage,
            onToggleAudioRecorder: onToggleAudioRecorder,
            onToggleStudyTimer: onToggleStudyTimer,
            onToggleProperties: onToggleProperties,
            onToggleFavoritesPopover: onToggleFavoritesPopover,
            onToggleAI: onToggleAI,
            onTogglePageManager: onTogglePageManager,
            onToggleProjection: onToggleProjection
        )

        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        let axis: Axis.Set = isVertical ? .vertical : .horizontal
        let tools = coreStrip.padding(isVertical ? .vertical : .horizontal, 2).fixedSize()
        layout {
            IBFullscreenDragCollapseGroup(dock: dock, onDragGesture: onDragGesture, onCollapse: onCollapse)
            IBFloatingCapsuleDivider(isVertical: isVertical)
            ViewThatFits(in: axis) {
                tools
                ScrollView(axis, showsIndicators: false) { tools }
            }
            IBFloatingCapsuleDivider(isVertical: isVertical)
            IBFullscreenExitButton(action: onExitFullscreen)
        }
        .padding(.vertical, isVertical ? 6 : 5)
        .padding(.horizontal, isVertical ? 5 : 7)
        .frame(width: isVertical ? 46 : nil, height: isVertical ? nil : 46)
        .frame(maxWidth: isVertical ? nil : maxSpan, maxHeight: isVertical ? maxSpan : nil)
        .scaleEffect(isDragging ? 1.02 : 1.0)
        .animation(IBMotion.easeFast, value: isDragging)
    }
}

private struct IBFullscreenDragCollapseGroup<DragG: Gesture>: View {
    let dock: IBFloatingToolboxDock
    let onDragGesture: DragG
    let onCollapse: () -> Void

    private var collapseIcon: InkBridgeIconName {
        switch dock {
        case .leading: return .chevronLeft
        case .trailing: return .chevronRight
        case .top, .bottom, .floatingHorizontal: return .chevronDown
        }
    }

    var body: some View {
        let isVertical = dock.isVertical
        let grip = InkBridgeIcon(.grip, size: 17, color: IBToolTint.glyph.opacity(0.65), strokeWidth: 2.05)
            .rotationEffect(.degrees(isVertical ? 90 : 0))
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .gesture(onDragGesture)
            .accessibilityLabel("拖动全屏悬浮工具箱")

        let collapseBtn = Button(action: onCollapse) {
            InkBridgeIcon(collapseIcon, size: 17, color: IBToolTint.glyph, strokeWidth: 2.05)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Circle(), toolName: "收起工具栏")
        .accessibilityLabel("折叠为贴边微囊")

        if isVertical {
            VStack(spacing: 2) {
                grip
                collapseBtn
            }
        } else {
            HStack(spacing: 1) {
                grip
                collapseBtn
            }
        }
    }
}

private struct IBFullscreenCoreStrip: View {
    let dock: IBFloatingToolboxDock
    private var isVertical: Bool { dock.isVertical }
    let activeTool: IBEditorTool
    let penColor: Color
    let pencilColor: Color
    let highlighterColor: Color
    let activeInkColor: Color
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isRulerActive: Bool
    let canUndo: Bool
    let canRedo: Bool
    let isAIEnabled: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let isPageDrawerOpen: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    let primaryTools: [IBEditorTool]
    let secondaryTools: [IBEditorTool]
    @Binding var toolPage: Int
    let showFavoritesQuickPopover: Bool
    let supportsInlineProperties: Bool
    let isPropertiesExpanded: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onSelectTool: (IBEditorTool) -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?
    let onToggleProperties: () -> Void
    let onToggleFavoritesPopover: () -> Void
    let onToggleAI: () -> Void
    let onTogglePageManager: () -> Void
    let onToggleProjection: () -> Void

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(spacing: 2))

        layout {
            IBFullscreenUndoRedoGroup(
                isVertical: isVertical,
                canUndo: canUndo,
                canRedo: canRedo,
                onUndo: onUndo,
                onRedo: onRedo
            )

            IBFloatingCapsuleDivider(isVertical: isVertical)

            IBPaginatedCoreToolsStrip(
                isVertical: isVertical,
                buttonSize: 34,
                iconSize: 21,
                spacing: 2,
                primaryTools: primaryTools,
                secondaryTools: secondaryTools,
                activeTool: activeTool,
                penColor: penColor,
                pencilColor: pencilColor,
                highlighterColor: highlighterColor,
                eraserMode: eraserMode,
                lassoMode: lassoMode,
                laserMode: laserMode,
                isRulerActive: isRulerActive,
                isAudioRecording: isAudioRecording,
                isStudyTimerActive: isStudyTimerActive,
                toolPage: $toolPage,
                onTapTool: onSelectTool,
                onAddImage: onAddImage,
                onToggleAudioRecorder: onToggleAudioRecorder,
                onToggleStudyTimer: onToggleStudyTimer
            )

            if supportsInlineProperties {
                IBFloatingCapsuleDivider(isVertical: isVertical)
                Button(action: onToggleProperties) {
                    ZStack {
                        InkBridgeIcon(.chevronDown, size: 17, color: isPropertiesExpanded ? IBToolTint.selected : IBToolTint.glyph, strokeWidth: 2.05)
                            .rotationEffect(dock.propertiesArrow(expanded: isPropertiesExpanded))
                    }
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
                }
                .buttonStyle(IBLiquidGlassButtonStyle())
                .ibPencilHover(shape: Circle(), prominent: true, toolName: isPropertiesExpanded ? "隐藏工具属性" : "展开工具属性")
                .help(isPropertiesExpanded ? "隐藏工具属性栏" : "展开工具属性栏")
                .accessibilityLabel(isPropertiesExpanded ? "隐藏工具属性栏" : "展开工具属性栏")
            }

            IBFloatingCapsuleDivider(isVertical: isVertical)

            IBFullscreenUtilityGroup(
                isVertical: isVertical,
                activeInkColor: activeInkColor,
                showFavoritesQuickPopover: showFavoritesQuickPopover,
                isAIEnabled: isAIEnabled,
                isPageDrawerOpen: isPageDrawerOpen,
                isProjecting: isProjecting,
                showsExternalProjectionButton: showsExternalProjectionButton,
                onToggleFavoritesPopover: onToggleFavoritesPopover,
                onToggleAI: onToggleAI,
                onTogglePageManager: onTogglePageManager,
                onToggleProjection: onToggleProjection
            )
        }
    }
}

private struct IBFullscreenUndoRedoGroup: View {
    let isVertical: Bool
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(spacing: 2))
        layout {
            IBFloatingActionButton(anchorID: "fs-undo", icon: .undo, label: "撤销", isDisabled: !canUndo, action: onUndo)
            IBFloatingActionButton(anchorID: "fs-redo", icon: .redo, label: "重做", isDisabled: !canRedo, action: onRedo)
        }
    }
}

private struct IBFullscreenUtilityGroup: View {
    let isVertical: Bool
    let activeInkColor: Color
    let showFavoritesQuickPopover: Bool
    let isAIEnabled: Bool
    let isPageDrawerOpen: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let onToggleFavoritesPopover: () -> Void
    let onToggleAI: () -> Void
    let onTogglePageManager: () -> Void
    let onToggleProjection: () -> Void

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(spacing: 2))

        layout {
            Button(action: onToggleFavoritesPopover) {
                ZStack {
                    if showFavoritesQuickPopover {
                        Circle().fill(IBColor.accent.opacity(0.16)).padding(1)
                    }
                    Circle()
                        .fill(activeInkColor)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.4))
                    Circle()
                        .fill(IBColor.surfaceRaised)
                        .frame(width: 10, height: 10)
                        .overlay(InkBridgeIcon(.star, size: 7, color: IBColor.accent))
                        .offset(x: 7, y: 7)
                }
                .frame(width: 34, height: 34)
                .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Circle(), prominent: true, toolName: "收藏笔")
            .accessibilityLabel("收藏笔速切面板")

            IBFloatingAIToggleButton(isAIEnabled: isAIEnabled, size: 34, action: onToggleAI)
            IBCourseAuthoringButton(onGlass: true)

            IBFloatingActionButton(
                anchorID: "fs-pages",
                icon: .pages,
                label: "页面与图层",
                isActive: isPageDrawerOpen,
                action: onTogglePageManager
            )
            if showsExternalProjectionButton || isProjecting {
                IBFloatingActionButton(
                    anchorID: "fs-projection",
                    icon: .projector,
                    label: "投屏控制",
                    isActive: isProjecting,
                    showsSuccessBadge: isProjecting,
                    action: onToggleProjection
                )
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
    }
}

private struct IBFullscreenExitButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(IBColor.accent.opacity(0.16))
                    .padding(1)
                InkBridgeIcon(.exitFullscreen, size: 20, color: IBToolTint.glyph, strokeWidth: 2.05)
            }
            .frame(width: 34, height: 34)
            .contentShape(Circle())
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Circle(), prominent: true, toolName: "退出全屏")
        .help("退出全屏模式")
        .accessibilityLabel("退出全屏")
    }
}

private struct IBFullscreenFavoritesPopover: View {
    let activeTool: IBEditorTool
    @Binding var favorites: FavoriteToolBarCollection
    let dock: IBFloatingToolboxDock
    let toolboxCenter: CGPoint
    let container: CGSize
    var topSafeMargin: CGFloat = 12
    let onSelectFavoriteSlot: (FavoriteToolSlot) -> Void
    let onAddCurrentToolToFavorites: () -> Void
    let onEditFavoriteSlot: ((FavoriteToolSlot) -> Void)?

    var body: some View {
        let popW: CGFloat = 246
        let rows = max(1, (favorites.slots.count + 5) / 6)
        let popH: CGFloat = CGFloat(rows) * 40 + 68
        let margin: CGFloat = 12
        let minTop: CGFloat = max(margin, topSafeMargin)
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        let origin: CGPoint = {
            if dock == .leading {
                let x = min(toolboxCenter.x + 36, max(container.width - popW - margin, margin))
                let y = min(max(toolboxCenter.y - popH * 0.5, minTop), max(container.height - popH - margin, minTop))
                return CGPoint(x: x, y: y)
            }
            if dock == .trailing {
                let x = max(margin, toolboxCenter.x - 36 - popW)
                let y = min(max(toolboxCenter.y - popH * 0.5, minTop), max(container.height - popH - margin, minTop))
                return CGPoint(x: x, y: y)
            }
            let x = min(max(toolboxCenter.x - popW * 0.5, margin), max(container.width - popW - margin, margin))
            if toolboxCenter.y > container.height * 0.5 {
                let y = max(minTop, toolboxCenter.y - 34 - popH)
                return CGPoint(x: x, y: y)
            } else {
                let y = min(max(toolboxCenter.y + 34, minTop), max(container.height - popH - margin, minTop))
                return CGPoint(x: x, y: y)
            }
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("常用收藏笔（\(favorites.slots.count)/\(FavoriteToolSlot.maxSlotCount)）")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                Spacer()
                Button(action: onAddCurrentToolToFavorites) {
                    HStack(spacing: 3) {
                        InkBridgeIcon(.plus, size: 12, color: favorites.isFull ? IBColor.textDisabled : IBColor.accent)
                        Text("收藏当前笔")
                            .font(IBFont.caption2)
                            .foregroundStyle(favorites.isFull ? IBColor.textDisabled : IBColor.accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(favorites.isFull)
                .ibPencilHover(shape: Capsule())
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
                ForEach(favorites.slots) { slot in
                    IBFullscreenFavoriteSlotButton(
                        slot: slot,
                        isSelected: favorites.activeSlotID == slot.id && activeTool.isWritingTool,
                        onSelect: {
                            favorites.activeSlotID = slot.id
                            onSelectFavoriteSlot(slot)
                        },
                        onEdit: onEditFavoriteSlot.map { cb in
                            {
                                favorites.activeSlotID = slot.id
                                cb(slot)
                            }
                        },
                        onRemove: {
                            favorites.removeSlot(id: slot.id)
                        }
                    )
                }
            }
        }
        .padding(12)
        .frame(width: popW)
        .ibLiquidGlass(in: shape, style: .regular, tint: nil, interactive: false)
        .offset(x: origin.x, y: origin.y)
    }
}

private struct IBFullscreenFavoriteSlotButton: View {
    let slot: FavoriteToolSlot
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        let dotSize = min(max(CGFloat(slot.lineWidth) * 1.45 + 6, 8), 20)
        Button(action: onSelect) {
            ZStack {
                if slot.brushKind == .highlighter {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(slot.color.swiftUIColor.opacity(0.68))
                        .frame(width: 20, height: 10)
                } else {
                    Circle()
                        .fill(slot.color.swiftUIColor)
                        .frame(width: dotSize, height: dotSize)
                }
                if slot.dashStyle != .solid {
                    Circle()
                        .strokeBorder(IBColor.surfaceRaised, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: max(dotSize - 3, 5), height: max(dotSize - 3, 5))
                }
            }
            .frame(width: 34, height: 34)
            .background(Circle().fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken))
            .overlay(Circle().stroke(isSelected ? IBColor.accent : IBColor.lineHairline, lineWidth: isSelected ? 1.5 : 0.8))
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Circle(), prominent: true)
        .contextMenu {
            if let onEdit {
                Button("调整此笔样式", action: onEdit)
            }
            Button("移除该收藏", role: .destructive, action: onRemove)
        }
    }
}

// MARK: - NotabilityFloatingChromeView（单一可自由拖拽四边停靠的统一液态玻璃工具栏）

/// 彻底消除固定死角按钮（无左上角/右上角钉子户），合并全部控制项为唯一可拖拽、四边自适应横/竖排停靠的原生 `Glass.regular.interactive()` 液态玻璃胶囊：
/// - 默认停靠顶部正中（`46pt` 纯 `Capsule()`），左右两侧彻底留空，HTML 课件左上角标题与右上角全部按钮 100% 露出可点；
/// - 顺序：`[拖柄] [返回←] | [撤销][重做] | [钢笔][铅笔][荧光笔][橡皮][文本][套索][胶带][激光][标尺] | [AI] | [⌄属性] | [投屏][图层][•••] | [>收起]`；
/// - 默认收起属性栏（`isPropertiesExpanded = false`），点已选工具或 `⌄`/`⌃` 在工具栏外侧智能方向弹出/隐藏属性栏与 12 格蓝色粗细条，全部处于同一 `IBLiquidGlassContainer` 呈现液态融合动效。
public struct NotabilityFloatingChromeView: View {
    public var activeTool: IBEditorTool
    public var penColor: Color
    public var pencilColor: Color
    public var highlighterColor: Color
    public var activeInkColor: InkColor
    public var activeLineWidth: Double
    public var eraserMode: IBEraserMode
    public var eraserSize: Double
    public var lassoMode: IBLassoSelectionMode
    public var tapeStyle: TapeStyle
    public var stickyNoteStyle: StickyNotePaperStyle
    public var laserSettings: LaserSettings
    public var isRulerActive: Bool
    public var canUndo: Bool
    public var canRedo: Bool
    public var isAIEnabled: Bool
    public var isProjecting: Bool
    public var showsExternalProjectionButton: Bool
    public var rendersDetachedTopLeftBackButton: Bool
    public var isPageDrawerOpen: Bool
    public var isStylePopoverOpen: Bool
    public var showsLeftFavoritesBar: Bool
    public var isAudioRecording: Bool
    public var isStudyTimerActive: Bool

    public var onBackToLibrary: () -> Void
    public var onUndo: () -> Void
    public var onRedo: () -> Void
    public var onSelectTool: (IBEditorTool) -> Void
    public var onOpenStylePopover: (IBEditorTool) -> Void
    public var onSelectQuickColor: (InkColor) -> Void
    public var onSelectQuickLineWidth: (Double) -> Void
    public var onSelectEraserMode: (IBEraserMode) -> Void
    public var onSelectEraserSize: (Double) -> Void
    public var onSelectTapeStyle: (TapeStyle) -> Void
    public var onRevealAllTapes: () -> Void
    public var onCoverAllTapes: () -> Void
    public var onSelectStickyNoteStyle: ((StickyNotePaperStyle) -> Void)?
    public var onAddStickyNote: (() -> Void)?
    public var onPeelAllStickyNotes: (() -> Void)?
    public var onUnpeelAllStickyNotes: (() -> Void)?
    public var onSelectLaserColor: (InkColor) -> Void
    public var onSelectLaserMode: (LaserPointerMode) -> Void
    public var onSelectLassoMode: ((IBLassoSelectionMode) -> Void)?
    public var onLassoSendToAI: () -> Void
    public var onClearCurrentLayer: (() -> Void)?
    public var onAddTextBox: () -> Void
    public var onAddImage: (() -> Void)?
    public var onToggleAudioRecorder: (() -> Void)?
    public var onToggleStudyTimer: (() -> Void)?
    public var onToggleAI: () -> Void
    public var onTogglePageManager: () -> Void
    public var onToggleProjection: () -> Void
    public var onShare: () -> Void
    public var onInsert: () -> Void
    public var onToggleLeftFavoritesBar: () -> Void
    public var onEnterMinimalFullscreen: () -> Void
    public var onSwitchToClassicBar: () -> Void
    public var onOpenSettings: () -> Void
    public var onTopOccupiedHeightChanged: ((CGFloat) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @Namespace private var glassNamespace
    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var barState: IBNotabilityFloatingBarState = IBNotabilityFloatingBarState.load()
    @State private var toolPage: Int = 0
    @State private var showCustomizePrimaryToolsSheet = false
    @State private var isPropertiesExpanded = false
    @State private var isWidthScaleExpanded = false
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging = false
    @State private var dragSnapPreviewDock: IBFloatingToolboxDock?
    @State private var barSize: CGSize = CGSize(width: 470, height: 46)

    func initiallyExpanded(at dock: IBFloatingToolboxDock, withWidthScale: Bool) -> Self {
        var view = self
        view._barState = State(initialValue: IBNotabilityFloatingBarState(xRatio: 0.5, yRatio: 0.5, dock: dock, isCollapsed: false))
        view._isPropertiesExpanded = State(initialValue: true)
        view._isWidthScaleExpanded = State(initialValue: withWidthScale && activeTool.isWritingTool)
        return view
    }

    public init(
        activeTool: IBEditorTool,
        penColor: Color,
        pencilColor: Color,
        highlighterColor: Color,
        activeInkColor: InkColor,
        activeLineWidth: Double,
        eraserMode: IBEraserMode,
        eraserSize: Double,
        lassoMode: IBLassoSelectionMode = .freeform,
        tapeStyle: TapeStyle,
        stickyNoteStyle: StickyNotePaperStyle = .warmButter,
        laserSettings: LaserSettings,
        isRulerActive: Bool,
        canUndo: Bool,
        canRedo: Bool,
        isAIEnabled: Bool,
        isProjecting: Bool,
        showsExternalProjectionButton: Bool = false,
        rendersDetachedTopLeftBackButton: Bool = true,
        isPageDrawerOpen: Bool,
        isStylePopoverOpen: Bool,
        showsLeftFavoritesBar: Bool,
        isAudioRecording: Bool = false,
        isStudyTimerActive: Bool = false,
        onBackToLibrary: @escaping () -> Void,
        onUndo: @escaping () -> Void,
        onRedo: @escaping () -> Void,
        onSelectTool: @escaping (IBEditorTool) -> Void,
        onOpenStylePopover: @escaping (IBEditorTool) -> Void,
        onSelectQuickColor: @escaping (InkColor) -> Void,
        onSelectQuickLineWidth: @escaping (Double) -> Void,
        onSelectEraserMode: @escaping (IBEraserMode) -> Void,
        onSelectEraserSize: @escaping (Double) -> Void,
        onSelectTapeStyle: @escaping (TapeStyle) -> Void,
        onRevealAllTapes: @escaping () -> Void,
        onCoverAllTapes: @escaping () -> Void,
        onSelectStickyNoteStyle: ((StickyNotePaperStyle) -> Void)? = nil,
        onAddStickyNote: (() -> Void)? = nil,
        onPeelAllStickyNotes: (() -> Void)? = nil,
        onUnpeelAllStickyNotes: (() -> Void)? = nil,
        onSelectLaserColor: @escaping (InkColor) -> Void,
        onSelectLaserMode: @escaping (LaserPointerMode) -> Void,
        onSelectLassoMode: ((IBLassoSelectionMode) -> Void)? = nil,
        onLassoSendToAI: @escaping () -> Void,
        onClearCurrentLayer: (() -> Void)? = nil,
        onAddTextBox: @escaping () -> Void,
        onAddImage: (() -> Void)? = nil,
        onToggleAudioRecorder: (() -> Void)? = nil,
        onToggleStudyTimer: (() -> Void)? = nil,
        onToggleAI: @escaping () -> Void,
        onTogglePageManager: @escaping () -> Void,
        onToggleProjection: @escaping () -> Void,
        onShare: @escaping () -> Void,
        onInsert: @escaping () -> Void,
        onToggleLeftFavoritesBar: @escaping () -> Void,
        onEnterMinimalFullscreen: @escaping () -> Void,
        onSwitchToClassicBar: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onTopOccupiedHeightChanged: ((CGFloat) -> Void)? = nil
    ) {
        self.activeTool = activeTool
        self.penColor = penColor
        self.pencilColor = pencilColor
        self.highlighterColor = highlighterColor
        self.activeInkColor = activeInkColor
        self.activeLineWidth = activeLineWidth
        self.eraserMode = eraserMode
        self.eraserSize = eraserSize
        self.lassoMode = lassoMode
        self.tapeStyle = tapeStyle
        self.stickyNoteStyle = stickyNoteStyle
        self.laserSettings = laserSettings
        self.isRulerActive = isRulerActive
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isAIEnabled = isAIEnabled
        self.isProjecting = isProjecting
        self.showsExternalProjectionButton = showsExternalProjectionButton
        self.rendersDetachedTopLeftBackButton = rendersDetachedTopLeftBackButton
        self.isPageDrawerOpen = isPageDrawerOpen
        self.isStylePopoverOpen = isStylePopoverOpen
        self.showsLeftFavoritesBar = showsLeftFavoritesBar
        self.isAudioRecording = isAudioRecording
        self.isStudyTimerActive = isStudyTimerActive
        self.onBackToLibrary = onBackToLibrary
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onSelectTool = onSelectTool
        self.onOpenStylePopover = onOpenStylePopover
        self.onSelectQuickColor = onSelectQuickColor
        self.onSelectQuickLineWidth = onSelectQuickLineWidth
        self.onSelectEraserMode = onSelectEraserMode
        self.onSelectEraserSize = onSelectEraserSize
        self.onSelectTapeStyle = onSelectTapeStyle
        self.onRevealAllTapes = onRevealAllTapes
        self.onCoverAllTapes = onCoverAllTapes
        self.onSelectStickyNoteStyle = onSelectStickyNoteStyle
        self.onAddStickyNote = onAddStickyNote
        self.onPeelAllStickyNotes = onPeelAllStickyNotes
        self.onUnpeelAllStickyNotes = onUnpeelAllStickyNotes
        self.onSelectLaserColor = onSelectLaserColor
        self.onSelectLaserMode = onSelectLaserMode
        self.onSelectLassoMode = onSelectLassoMode
        self.onLassoSendToAI = onLassoSendToAI
        self.onClearCurrentLayer = onClearCurrentLayer
        self.onAddTextBox = onAddTextBox
        self.onAddImage = onAddImage
        self.onToggleAudioRecorder = onToggleAudioRecorder
        self.onToggleStudyTimer = onToggleStudyTimer
        self.onToggleAI = onToggleAI
        self.onTogglePageManager = onTogglePageManager
        self.onToggleProjection = onToggleProjection
        self.onShare = onShare
        self.onInsert = onInsert
        self.onToggleLeftFavoritesBar = onToggleLeftFavoritesBar
        self.onEnterMinimalFullscreen = onEnterMinimalFullscreen
        self.onSwitchToClassicBar = onSwitchToClassicBar
        self.onOpenSettings = onOpenSettings
        self.onTopOccupiedHeightChanged = onTopOccupiedHeightChanged
    }

    private func effectiveTopOccupiedHeight(topInset: CGFloat) -> CGFloat {
        let occupiesTop = (barState.dock == .top)
            || (barState.dock == .floatingHorizontal && barState.yRatio < 0.25)
        guard occupiesTop else { return 0 }
        let extraTop = max(0, topInset - 8)
        if barState.isCollapsed { return 50 + extraTop }
        return (isPropertiesExpanded ? 100 : 56) + extraTop
    }

    public var body: some View {
        GeometryReader { proxy in
            let container = proxy.size
            let safeBounds = IBFloatingSafeBounds(
                container: container,
                stageGlobalOrigin: proxy.frame(in: .global).origin,
                proxySafeArea: proxy.safeAreaInsets,
                chromeMetrics: windowChromeMetrics,
                baseTopInset: 8,
                edgeMargin: 12,
                detachedBackButtonWidth: rendersDetachedTopLeftBackButton ? 38 : 0
            )
            let horizontalSpan = barState.isCollapsed ? CGFloat(68) : min(max(barSize.width, 46), max(container.width - 24, 160))
            let resolvedTopInset = safeBounds.effectiveTopInset(for: barState.dock, horizontalWidth: horizontalSpan)
            let topOccupiedHeight = effectiveTopOccupiedHeight(topInset: resolvedTopInset)
            let center = resolvedBarCenter(in: container, safeBounds: safeBounds)

            ZStack(alignment: .topLeading) {
                if rendersDetachedTopLeftBackButton {
                    IBStandaloneTopLeftBackButton(avoidsTrafficLights: false, action: onBackToLibrary)
                        .offset(x: safeBounds.topRowLeadingClearX, y: safeBounds.baseTop + 4)
                        .zIndex(4)
                }

                if isDragging, let previewDock = dragSnapPreviewDock, previewDock.isVertical {
                    IBSideDockSnapPreviewRail(dock: previewDock, container: container, safeBounds: safeBounds)
                        .zIndex(1)
                }

                floatingStackBody(container: container, safeBounds: safeBounds)
                    .fixedSize(horizontal: barState.dock.isVertical, vertical: false)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured in
                        if measured.width > 30 && measured.height > 20 {
                            barSize = measured
                        }
                    }
                    .scaleEffect(isDragging ? 1.015 : 1.0)
                    .toolboxPosition(center: center, dock: barState.dock, container: container,
                                     mainWidth: barState.isCollapsed ? 42 : 46)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: barSize)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isPropertiesExpanded)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: isWidthScaleExpanded)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: barState.isCollapsed)
                    .animation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion), value: barState.dock)
                    .zIndex(3)
            }
            .coordinateSpace(name: "notabilityChromeStage")
            .sheet(isPresented: $showCustomizePrimaryToolsSheet) {
                IBPrimaryToolbarToolsCustomizerSheet(store: prefs)
            }
            .onChange(of: activeTool) { _, nextTool in
                if !nextTool.isWritingTool && isWidthScaleExpanded {
                    isWidthScaleExpanded = false
                }
            }
            .onChange(of: isStylePopoverOpen) { _, open in
                if open && isWidthScaleExpanded {
                    isWidthScaleExpanded = false
                }
            }
            .onChange(of: topOccupiedHeight, initial: true) { _, height in
                onTopOccupiedHeightChanged?(height)
            }
            .onDisappear {
                onTopOccupiedHeightChanged?(0)
            }
        }
    }

    private func floatingStackBody(container: CGSize, safeBounds: IBFloatingSafeBounds) -> some View {
        let isVertical = barState.dock.isVertical
        let openAbove = !isVertical && (barState.dock == .bottom || (barState.dock == .floatingHorizontal && barState.yRatio >= 0.68))

        return IBLiquidGlassContainer(spacing: 10) {
            if barState.isCollapsed {
                IBNotabilityCollapsedPill(
                    dock: barState.dock,
                    activeTool: activeTool,
                    activeInkColor: activeInkColor,
                    eraserMode: eraserMode,
                    lassoMode: lassoMode,
                    laserMode: laserSettings.mode,
                    isAIEnabled: isAIEnabled,
                    onExpand: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            barState.isCollapsed = false
                            barState.save()
                        }
                    }
                )
                .ibGlassMorph(id: "nb-main-bar", in: glassNamespace)
                .simultaneousGesture(barDragGesture(in: container, safeBounds: safeBounds))
                .transition(.scale(scale: 0.90).combined(with: .opacity))
            } else {
                let mainBar = IBNotabilityUnifiedMainBar(
                    drag: barDragGesture(in: container, safeBounds: safeBounds),
                    container: container,
                    verticalAllowance: safeBounds.verticalSpanAllowance(for: barState.dock),
                    dock: barState.dock,
                    activeTool: activeTool,
                    penColor: penColor,
                    pencilColor: pencilColor,
                    highlighterColor: highlighterColor,
                    eraserMode: eraserMode,
                    lassoMode: lassoMode,
                    laserMode: laserSettings.mode,
                    isRulerActive: isRulerActive,
                    canUndo: canUndo,
                    canRedo: canRedo,
                    isAIEnabled: isAIEnabled,
                    isProjecting: isProjecting,
                    showsExternalProjectionButton: showsExternalProjectionButton,
                    isPageDrawerOpen: isPageDrawerOpen,
                    isPropertiesExpanded: isPropertiesExpanded,
                    showsLeftFavoritesBar: showsLeftFavoritesBar,
                    isAudioRecording: isAudioRecording,
                    isStudyTimerActive: isStudyTimerActive,
                    primaryTools: prefs.primaryToolbarTools,
                    secondaryTools: prefs.secondaryToolbarTools,
                    toolPage: $toolPage,
                    onUndo: onUndo,
                    onRedo: onRedo,
                    onTapTool: handleMainBarToolTap,
                    onAddImage: onAddImage ?? onInsert,
                    onToggleAudioRecorder: onToggleAudioRecorder,
                    onToggleStudyTimer: onToggleStudyTimer,
                    onToggleAI: onToggleAI,
                    onToggleProperties: togglePropertiesExpanded,
                    onToggleProjection: onToggleProjection,
                    onTogglePageManager: onTogglePageManager,
                    onQuickDock: applyQuickDock,
                    onOpenCustomizePrimaryTools: { showCustomizePrimaryToolsSheet = true },
                    onShare: onShare,
                    onInsert: onInsert,
                    onToggleLeftFavoritesBar: onToggleLeftFavoritesBar,
                    onEnterMinimalFullscreen: onEnterMinimalFullscreen,
                    onSwitchToClassicBar: onSwitchToClassicBar,
                    onOpenSettings: onOpenSettings,
                    onCollapse: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                            isWidthScaleExpanded = false
                            isPropertiesExpanded = false
                            barState.isCollapsed = true
                            barState.save()
                        }
                    }
                )

                let propsStack = IBToolPropertiesGroup(
                    isVertical: isVertical,
                    activeTool: activeTool,
                    activeInkColor: activeInkColor,
                    activeLineWidth: activeLineWidth,
                    eraserMode: eraserMode,
                    eraserSize: eraserSize,
                    lassoMode: lassoMode,
                    tapeStyle: tapeStyle,
                    stickyNoteStyle: stickyNoteStyle,
                    laserSettings: laserSettings,
                    isRulerActive: isRulerActive,
                    isStylePopoverOpen: isStylePopoverOpen,
                    isWidthScaleExpanded: isWidthScaleExpanded,
                    onSelectQuickColor: onSelectQuickColor,
                    onTapQuickLineWidth: handleQuickLineWidthTap,
                    onOpenStylePopover: { tool in
                        withAnimation(IBMotion.easeFast) {
                            isWidthScaleExpanded = false
                        }
                        onOpenStylePopover(tool)
                    },
                    onSelectEraserMode: onSelectEraserMode,
                    onSelectEraserSize: onSelectEraserSize,
                    onSelectTapeStyle: onSelectTapeStyle,
                    onRevealAllTapes: onRevealAllTapes,
                    onCoverAllTapes: onCoverAllTapes,
                    onSelectStickyNoteStyle: { onSelectStickyNoteStyle?($0) },
                    onAddStickyNote: { onAddStickyNote?() },
                    onPeelAllStickyNotes: { onPeelAllStickyNotes?() },
                    onUnpeelAllStickyNotes: { onUnpeelAllStickyNotes?() },
                    onSelectLaserColor: onSelectLaserColor,
                    onSelectLaserMode: onSelectLaserMode,
                    onSelectLassoMode: { onSelectLassoMode?($0) },
                    onLassoSendToAI: onLassoSendToAI,
                    onClearCurrentLayer: onClearCurrentLayer,
                    onAddTextBox: onAddTextBox,
                    onToggleRuler: { onSelectTool(.ruler) }
                )

                IBToolPanel(
                    vertical: isVertical, propertiesFirst: isVertical ? barState.dock == .trailing : openAbove,
                    expanded: isPropertiesExpanded, isAIEnabled: isAIEnabled,
                    main: mainBar, properties: propsStack
                )
                .environment(\.ibToolLaserInk, laserSettings.color.swiftUIColor)
                .ibGlassMorph(id: "nb-main-bar", in: glassNamespace)
            }
        }
    }

    private func applyQuickDock(_ dock: IBFloatingToolboxDock) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            barState.dock = dock
            switch dock {
            case .top:
                barState.xRatio = 0.5
                barState.yRatio = 0.0
            case .bottom:
                barState.xRatio = 0.5
                barState.yRatio = 1.0
            case .leading:
                barState.xRatio = 0.0
                barState.yRatio = 0.5
            case .trailing:
                barState.xRatio = 1.0
                barState.yRatio = 0.5
            case .floatingHorizontal:
                barState.xRatio = 0.5
                barState.yRatio = 0.5
            }
            dragTranslation = .zero
        }
        barState.save()
    }

    private func handleMainBarToolTap(_ tool: IBEditorTool) {
        if tool == .ruler {
            onSelectTool(.ruler)
            return
        }
        if tool == activeTool {
            togglePropertiesExpanded()
            return
        }
        if isWidthScaleExpanded {
            withAnimation(IBMotion.easeFast) {
                isWidthScaleExpanded = false
            }
        }
        onSelectTool(tool)
    }

    private func togglePropertiesExpanded() {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
            isPropertiesExpanded.toggle()
            if !isPropertiesExpanded {
                isWidthScaleExpanded = false
            }
        }
    }

    private func handleQuickLineWidthTap(_ presetWidth: Double, isAlreadySelected: Bool) {
        UISelectionFeedbackGenerator().selectionChanged()
        if isAlreadySelected {
            withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                isWidthScaleExpanded.toggle()
            }
        } else {
            onSelectQuickLineWidth(presetWidth)
        }
    }

    // MARK: - 四边自适应停靠与安全区防裁切夹紧

    private func resolvedBarGeometry(
        in container: CGSize,
        safeBounds: IBFloatingSafeBounds,
        translation: CGSize? = nil
    ) -> (center: CGPoint, unclampedFrame: CGRect, horizontalOvershoot: CGFloat) {
        let delta = translation ?? dragTranslation
        let isVertical = barState.dock.isVertical
        let edgeMargin = safeBounds.edgeMargin
        let bottomMargin = safeBounds.bottomMargin
        let maxW = max(container.width - edgeMargin * 2, 160)
        let verticalTop = safeBounds.effectiveTopInset(for: barState.dock, horizontalWidth: 46)
        let maxH = max(container.height - verticalTop - bottomMargin, 160)
        let effectiveW: CGFloat
        let effectiveH: CGFloat
        if barState.isCollapsed {
            effectiveW = isVertical ? 42 : 68
            effectiveH = isVertical ? 60 : 44
        } else {
            effectiveW = min(max(barSize.width, 46), maxW)
            effectiveH = isVertical ? min(max(barSize.height, 44), maxH) : (isPropertiesExpanded ? 92 : 46)
        }

        let topInset = safeBounds.effectiveTopInset(for: barState.dock, horizontalWidth: effectiveW)
        let halfW = effectiveW * 0.5
        let halfH = effectiveH * 0.5
        let standardMinX = min(edgeMargin + halfW, container.width * 0.5)
        let maxX = max(container.width - edgeMargin - halfW, container.width * 0.5)
        let minY = min(topInset + halfH, container.height * 0.5)
        let maxY = max(container.height - bottomMargin - halfH, minY)

        let baseX: CGFloat
        let baseY: CGFloat
        switch barState.dock {
        case .leading:
            baseX = standardMinX
            baseY = minY + (maxY - minY) * CGFloat(min(max(barState.yRatio, 0), 1))
        case .trailing:
            baseX = maxX
            baseY = minY + (maxY - minY) * CGFloat(min(max(barState.yRatio, 0), 1))
        case .top:
            baseX = standardMinX + (maxX - standardMinX) * CGFloat(min(max(barState.xRatio, 0), 1))
            baseY = minY
        case .bottom:
            baseX = standardMinX + (maxX - standardMinX) * CGFloat(min(max(barState.xRatio, 0), 1))
            baseY = maxY
        case .floatingHorizontal:
            baseX = standardMinX + (maxX - standardMinX) * CGFloat(min(max(barState.xRatio, 0), 1))
            baseY = minY + (maxY - minY) * CGFloat(min(max(barState.yRatio, 0), 1))
        }

        var liveY = min(max(baseY + delta.height, minY), maxY)
        let minX = safeBounds.minCenterX(for: barState.dock, horizontalWidth: effectiveW, topEdgeY: liveY - halfH)
        let unclampedX = baseX + delta.width
        let clampedX = min(max(unclampedX, minX), maxX)
        let horizontalOvershoot = isVertical ? 0 : (unclampedX - clampedX)
        let rubberX = isDragging ? (clampedX + min(max(horizontalOvershoot * 0.14, -20), 20)) : clampedX
        var liveX = isVertical
            ? IBToolboxDocking.sideCenter(in: container.width, dock: barState.dock,
                                         mainWidth: barState.isCollapsed ? 42 : 46, translation: delta.width)
            : rubberX

        if !isVertical && (safeBounds.hasTopLeftTrafficLights || safeBounds.detachedBackButtonWidth > 0)
            && liveY - halfH < max(safeBounds.localTrafficLightsMaxY + 4, safeBounds.baseTop + 44)
            && liveX - halfW < safeBounds.topRowLeadingClearAfterBackButtonX - 1 {
            if safeBounds.topRowLeadingClearAfterBackButtonX + effectiveW + edgeMargin <= container.width {
                liveX = min(max(liveX, safeBounds.topRowLeadingClearAfterBackButtonX + halfW), maxX)
            } else if safeBounds.hasTopLeftTrafficLights {
                liveY = min(max(liveY, safeBounds.belowTrafficLightsTop + halfH), maxY)
            }
        }
        let unclampedFrame = CGRect(
            x: unclampedX - halfW,
            y: liveY - halfH,
            width: effectiveW,
            height: effectiveH
        )
        return (CGPoint(x: liveX, y: liveY), unclampedFrame, horizontalOvershoot)
    }

    private func resolvedBarCenter(in container: CGSize, safeBounds: IBFloatingSafeBounds,
                                   translation: CGSize? = nil) -> CGPoint {
        resolvedBarGeometry(in: container, safeBounds: safeBounds, translation: translation).center
    }

    private func barDragGesture(in container: CGSize, safeBounds: IBFloatingSafeBounds) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .named("notabilityChromeStage"))
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                }
                dragTranslation = value.translation
                let geom = resolvedBarGeometry(in: container, safeBounds: safeBounds, translation: value.translation)
                let candidate = IBToolboxDocking.target(
                    at: value.location,
                    in: container,
                    from: barState.dock,
                    translation: value.translation,
                    unclampedBarFrame: geom.unclampedFrame,
                    horizontalClampOvershoot: geom.horizontalOvershoot
                )
                let nextPreview: IBFloatingToolboxDock? = candidate.isVertical ? candidate : nil
                if nextPreview != dragSnapPreviewDock {
                    if nextPreview != nil {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    withAnimation(IBMotion.easeFast) {
                        dragSnapPreviewDock = nextPreview
                    }
                }
            }
            .onEnded { value in
                let edgeMargin = safeBounds.edgeMargin
                let bottomMargin = safeBounds.bottomMargin
                let geom = resolvedBarGeometry(in: container, safeBounds: safeBounds,
                                               translation: value.translation)
                let current = geom.center
                let nextDock = IBToolboxDocking.target(
                    at: value.location,
                    in: container,
                    from: barState.dock,
                    translation: value.translation,
                    unclampedBarFrame: geom.unclampedFrame,
                    horizontalClampOvershoot: geom.horizontalOvershoot
                )
                let changedAxis = nextDock.isVertical != barState.dock.isVertical
                let halfW = max(barSize.width * 0.5, 28)
                let halfH = max(barSize.height * 0.5, 22)
                let topInset = safeBounds.effectiveTopInset(for: nextDock, horizontalWidth: max(barSize.width, 46))
                let minX = min(edgeMargin + halfW, container.width * 0.5)
                let maxX = max(container.width - edgeMargin - halfW, container.width * 0.5)
                let minY = min(topInset + halfH, container.height * 0.5)
                let maxY = max(container.height - bottomMargin - halfH, minY)

                var targetX = current.x
                if abs(targetX - container.width * 0.5) < 32 {
                    targetX = container.width * 0.5
                }
                let spanX = max(maxX - minX, 1)
                let spanY = max(maxY - minY, 1)
                // 转向时旧尺寸的可移动范围往往为零，沿新轴改用松手点在整个窗口的比例。
                let xRatio = changedAxis ? value.location.x / max(container.width, 1) : (targetX - minX) / spanX
                let yRatio = changedAxis ? value.location.y / max(container.height, 1) : (current.y - minY) / spanY
                let nextXRatio = nextDock == .leading ? 0 : nextDock == .trailing ? 1 : Double(min(max(xRatio, 0), 1))
                let nextYRatio = nextDock == .top ? 0 : nextDock == .bottom ? 1 : Double(min(max(yRatio, 0), 1))

                withAnimation(IBMotion.adaptive(IBMotion.springBase, reduceMotion: reduceMotion)) {
                    barState.dock = nextDock
                    barState.xRatio = nextXRatio
                    barState.yRatio = nextYRatio
                    dragTranslation = .zero
                    isDragging = false
                    dragSnapPreviewDock = nil
                }
                barState.save()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

// MARK: - 统一浮栏独立轻量结构体（零固定死角、零超大 TupleView、46pt 原生 clear Liquid Glass）

private struct IBToolPropertiesGroup: View {
    let isVertical: Bool
    let activeTool: IBEditorTool
    let activeInkColor: InkColor
    let activeLineWidth: Double
    let eraserMode: IBEraserMode
    let eraserSize: Double
    let lassoMode: IBLassoSelectionMode
    let tapeStyle: TapeStyle
    let stickyNoteStyle: StickyNotePaperStyle
    let laserSettings: LaserSettings
    let isRulerActive: Bool
    let isStylePopoverOpen: Bool
    let isWidthScaleExpanded: Bool
    let onSelectQuickColor: (InkColor) -> Void
    let onTapQuickLineWidth: (Double, Bool) -> Void
    let onOpenStylePopover: (IBEditorTool) -> Void
    let onSelectEraserMode: (IBEraserMode) -> Void
    let onSelectEraserSize: (Double) -> Void
    let onSelectTapeStyle: (TapeStyle) -> Void
    let onRevealAllTapes: () -> Void
    let onCoverAllTapes: () -> Void
    let onSelectStickyNoteStyle: (StickyNotePaperStyle) -> Void
    let onAddStickyNote: () -> Void
    let onPeelAllStickyNotes: () -> Void
    let onUnpeelAllStickyNotes: () -> Void
    let onSelectLaserColor: (InkColor) -> Void
    let onSelectLaserMode: (LaserPointerMode) -> Void
    let onSelectLassoMode: (IBLassoSelectionMode) -> Void
    let onLassoSendToAI: () -> Void
    let onClearCurrentLayer: (() -> Void)?
    let onAddTextBox: () -> Void
    let onToggleRuler: () -> Void

    var body: some View {
        if isWidthScaleExpanded && activeTool.isWritingTool {
            GeometryReader { geo in
                IBNotabilityTwelveSegmentWidthBar(
                    isVertical: isVertical,
                    span: isVertical ? geo.size.height : geo.size.width,
                    isHighlighter: activeTool == .highlighter,
                    activeLineWidth: activeLineWidth,
                    onBack: { onTapQuickLineWidth(activeLineWidth, true) },
                    onSelectLineWidth: { onTapQuickLineWidth($0, false) }
                )
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .quickBarAnchor("quick-fine")
        } else {
            IBNotabilityPropertiesStrip(
                isVertical: isVertical,
                activeTool: activeTool,
                activeInkColor: activeInkColor,
                activeLineWidth: activeLineWidth,
                eraserMode: eraserMode,
                eraserSize: eraserSize,
                lassoMode: lassoMode,
                tapeStyle: tapeStyle,
                stickyNoteStyle: stickyNoteStyle,
                laserSettings: laserSettings,
                isRulerActive: isRulerActive,
                isStylePopoverOpen: isStylePopoverOpen,
                onSelectQuickColor: onSelectQuickColor,
                onTapQuickLineWidth: onTapQuickLineWidth,
                onOpenStylePopover: onOpenStylePopover,
                onSelectEraserMode: onSelectEraserMode,
                onSelectEraserSize: onSelectEraserSize,
                onSelectTapeStyle: onSelectTapeStyle,
                onRevealAllTapes: onRevealAllTapes,
                onCoverAllTapes: onCoverAllTapes,
                onSelectStickyNoteStyle: onSelectStickyNoteStyle,
                onAddStickyNote: onAddStickyNote,
                onPeelAllStickyNotes: onPeelAllStickyNotes,
                onUnpeelAllStickyNotes: onUnpeelAllStickyNotes,
                onSelectLaserColor: onSelectLaserColor,
                onSelectLaserMode: onSelectLaserMode,
                onSelectLassoMode: onSelectLassoMode,
                onLassoSendToAI: onLassoSendToAI,
                onClearCurrentLayer: onClearCurrentLayer,
                onAddTextBox: onAddTextBox,
                onToggleRuler: onToggleRuler
            )
        }
    }
}

private struct IBNotabilityCollapsedPill: View {
    let dock: IBFloatingToolboxDock
    let activeTool: IBEditorTool
    let activeInkColor: InkColor
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isAIEnabled: Bool
    let onExpand: () -> Void

    private var aiGradient: LinearGradient {
        LinearGradient(
            colors: [IBColor.aiCyan, IBColor.accent],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var collapsedIcon: InkBridgeIconName {
        switch activeTool {
        case .eraser: return eraserMode.iconName
        case .text: return .text
        case .lasso: return lassoMode.iconName
        case .tape: return .tape
        case .stickyNote: return .stickyNote
        case .laser: return laserMode == .dot ? .laserDot : .laserTrail
        case .ruler: return .ruler
        case .pen: return .pen
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        }
    }

    private var expandChevron: InkBridgeIconName {
        switch dock {
        case .leading: return .chevronRight
        case .trailing: return .chevronLeft
        default: return .chevronLeft
        }
    }

    var body: some View {
        let shape = Capsule()
        let isVertical = dock.isVertical
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 6))
            : AnyLayout(HStackLayout(spacing: 6))

        Button(action: onExpand) {
            layout {
                InkBridgeIcon(.grip, size: 12, color: IBColor.textSecondary)
                    .rotationEffect(.degrees(isVertical ? 90 : 0))
                if activeTool.isWritingTool {
                    Circle()
                        .fill(activeInkColor.swiftUIColor)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.4))
                } else {
                    InkBridgeIcon(collapsedIcon, size: 16, color: IBColor.accent)
                }
                if isAIEnabled {
                    Circle()
                        .fill(IBColor.aiCyan)
                        .frame(width: 6, height: 6)
                }
                InkBridgeIcon(expandChevron, size: 16, color: IBToolTint.glyph, strokeWidth: 2.05)
            }
            .padding(.horizontal, isVertical ? 8 : 12)
            .padding(.vertical, isVertical ? 10 : 0)
            .frame(width: isVertical ? 42 : nil, height: isVertical ? nil : 44)
            .modifier(IBToolGlass(shape: shape))
            .overlay {
                if isAIEnabled {
                    shape.strokeBorder(aiGradient, lineWidth: 1.2)
                }
            }
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: shape, prominent: true, toolName: "展开工具栏")
        .help("展开悬浮工具栏")
        .accessibilityLabel("展开悬浮工具栏")
    }
}

/// 单一统一液态玻璃主工具栏（`46pt` 纯 `Capsule()`，横/竖排自适应，返回按钮已独立置顶左上角）：
/// `[拖柄] [撤销][重做] | [常用分页工具区 ••>] | [AI] | [⌄属性] | [投屏(按需)][图层][•••] | [>收起]`
private struct IBNotabilityUnifiedMainBar<Drag: Gesture>: View {
    @State private var contentSpan: CGFloat = 0
    let drag: Drag
    let container: CGSize
    var verticalAllowance: CGFloat = 32
    let dock: IBFloatingToolboxDock
    let activeTool: IBEditorTool
    let penColor: Color
    let pencilColor: Color
    let highlighterColor: Color
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isRulerActive: Bool
    let canUndo: Bool
    let canRedo: Bool
    let isAIEnabled: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let isPageDrawerOpen: Bool
    let isPropertiesExpanded: Bool
    let showsLeftFavoritesBar: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    let primaryTools: [IBEditorTool]
    let secondaryTools: [IBEditorTool]
    @Binding var toolPage: Int

    let onUndo: () -> Void
    let onRedo: () -> Void
    let onTapTool: (IBEditorTool) -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?
    let onToggleAI: () -> Void
    let onToggleProperties: () -> Void
    let onToggleProjection: () -> Void
    let onTogglePageManager: () -> Void
    let onQuickDock: (IBFloatingToolboxDock) -> Void
    let onOpenCustomizePrimaryTools: () -> Void
    let onShare: () -> Void
    let onInsert: () -> Void
    let onToggleLeftFavoritesBar: () -> Void
    let onEnterMinimalFullscreen: () -> Void
    let onSwitchToClassicBar: () -> Void
    let onOpenSettings: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        let isVertical = dock.isVertical
        let maxSpan = isVertical
            ? max(container.height - verticalAllowance, 1)
            : max(container.width - 28, 280)

        let innerContent = IBNotabilityMainBarContent(
            isVertical: isVertical,
            dock: dock,
            activeTool: activeTool,
            penColor: penColor,
            pencilColor: pencilColor,
            highlighterColor: highlighterColor,
            eraserMode: eraserMode,
            lassoMode: lassoMode,
            laserMode: laserMode,
            isRulerActive: isRulerActive,
            canUndo: canUndo,
            canRedo: canRedo,
            isAIEnabled: isAIEnabled,
            isProjecting: isProjecting,
            showsExternalProjectionButton: showsExternalProjectionButton,
            isPageDrawerOpen: isPageDrawerOpen,
            isPropertiesExpanded: isPropertiesExpanded,
            showsLeftFavoritesBar: showsLeftFavoritesBar,
            isAudioRecording: isAudioRecording,
            isStudyTimerActive: isStudyTimerActive,
            primaryTools: primaryTools,
            secondaryTools: secondaryTools,
            toolPage: $toolPage,
            onUndo: onUndo,
            onRedo: onRedo,
            onTapTool: onTapTool,
            onAddImage: onAddImage,
            onToggleAudioRecorder: onToggleAudioRecorder,
            onToggleStudyTimer: onToggleStudyTimer,
            onToggleAI: onToggleAI,
            onToggleProperties: onToggleProperties,
            onToggleProjection: onToggleProjection,
            onTogglePageManager: onTogglePageManager,
            onQuickDock: onQuickDock,
            onOpenCustomizePrimaryTools: onOpenCustomizePrimaryTools,
            onShare: onShare,
            onInsert: onInsert,
            onToggleLeftFavoritesBar: onToggleLeftFavoritesBar,
            onEnterMinimalFullscreen: onEnterMinimalFullscreen,
            onSwitchToClassicBar: onSwitchToClassicBar,
            onOpenSettings: onOpenSettings,
            onCollapse: onCollapse
        )

        // The HTML toolbar has one additional action. Measure the controls
        // along their actual axis instead of guessing when they'll fit.
        let handleSpan: CGFloat = 36
        let available = max(1, maxSpan - handleSpan)
        let visibleSpan = min(available, contentSpan > 0 ? contentSpan : available)
        let fits = contentSpan > 0 && contentSpan <= available
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            // A short strip scrolls under a fixed handle. Swiping to a hidden
            // tool must never change the dock, even at the edge of a window.
            InkBridgeIcon(.grip, size: 17, color: IBToolTint.glyph.opacity(0.65), strokeWidth: 2.05)
                .rotationEffect(.degrees(isVertical ? 90 : 0))
                .frame(width: isVertical ? 46 : handleSpan, height: isVertical ? handleSpan : 46)
                .contentShape(Rectangle())
                .gesture(drag)
                .accessibilityLabel("拖动悬浮工具栏")
                .quickBarAnchor("quick-handle")
            ScrollView(isVertical ? .vertical : .horizontal, showsIndicators: false) {
                innerContent
                    .fixedSize()
                    .padding(isVertical ? .bottom : .trailing, 8)
                    .frame(width: isVertical ? 46 : nil, height: isVertical ? nil : 46)
                    .onGeometryChange(for: CGFloat.self) { geo in
                        ceil(isVertical ? geo.size.height : geo.size.width)
                    } action: { span in
                        if span > 0 { contentSpan = span }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: isVertical ? 46 : visibleSpan, height: isVertical ? visibleSpan : 46)
            .simultaneousGesture(drag, isEnabled: fits)
            .quickBarAnchor("quick-tool-window")
        }
        .fixedSize()
    }
}

private struct IBNotabilityMainBarContent: View {
    let isVertical: Bool
    let dock: IBFloatingToolboxDock
    let activeTool: IBEditorTool
    let penColor: Color
    let pencilColor: Color
    let highlighterColor: Color
    let eraserMode: IBEraserMode
    let lassoMode: IBLassoSelectionMode
    let laserMode: LaserPointerMode
    let isRulerActive: Bool
    let canUndo: Bool
    let canRedo: Bool
    let isAIEnabled: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let isPageDrawerOpen: Bool
    let isPropertiesExpanded: Bool
    let showsLeftFavoritesBar: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    let primaryTools: [IBEditorTool]
    let secondaryTools: [IBEditorTool]
    @Binding var toolPage: Int

    let onUndo: () -> Void
    let onRedo: () -> Void
    let onTapTool: (IBEditorTool) -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?
    let onToggleAI: () -> Void
    let onToggleProperties: () -> Void
    let onToggleProjection: () -> Void
    let onTogglePageManager: () -> Void
    let onQuickDock: (IBFloatingToolboxDock) -> Void
    let onOpenCustomizePrimaryTools: () -> Void
    let onShare: () -> Void
    let onInsert: () -> Void
    let onToggleLeftFavoritesBar: () -> Void
    let onEnterMinimalFullscreen: () -> Void
    let onSwitchToClassicBar: () -> Void
    let onOpenSettings: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 1.5))
            : AnyLayout(HStackLayout(spacing: 1.5))

        layout {
            IBNotabilityLeadingControls(
                isVertical: isVertical,
                canUndo: canUndo,
                canRedo: canRedo,
                onUndo: onUndo,
                onRedo: onRedo
            )

            IBFloatingCapsuleDivider(isVertical: isVertical)

            IBPaginatedCoreToolsStrip(
                isVertical: isVertical,
                buttonSize: 32,
                iconSize: 21,
                spacing: 1.5,
                primaryTools: primaryTools,
                secondaryTools: secondaryTools,
                activeTool: activeTool,
                penColor: penColor,
                pencilColor: pencilColor,
                highlighterColor: highlighterColor,
                eraserMode: eraserMode,
                lassoMode: lassoMode,
                laserMode: laserMode,
                isRulerActive: isRulerActive,
                isAudioRecording: isAudioRecording,
                isStudyTimerActive: isStudyTimerActive,
                toolPage: $toolPage,
                onTapTool: onTapTool,
                onAddImage: onAddImage,
                onToggleAudioRecorder: onToggleAudioRecorder,
                onToggleStudyTimer: onToggleStudyTimer
            )

            IBFloatingCapsuleDivider(isVertical: isVertical)

            IBNotabilityTrailingControls(
                isVertical: isVertical,
                dock: dock,
                isAIEnabled: isAIEnabled,
                isPropertiesExpanded: isPropertiesExpanded,
                isProjecting: isProjecting,
                showsExternalProjectionButton: showsExternalProjectionButton,
                isPageDrawerOpen: isPageDrawerOpen,
                showsLeftFavoritesBar: showsLeftFavoritesBar,
                isAudioRecording: isAudioRecording,
                isStudyTimerActive: isStudyTimerActive,
                onToggleAI: onToggleAI,
                onToggleProperties: onToggleProperties,
                onToggleProjection: onToggleProjection,
                onTogglePageManager: onTogglePageManager,
                onQuickDock: onQuickDock,
                onOpenCustomizePrimaryTools: onOpenCustomizePrimaryTools,
                onAddImage: onAddImage,
                onToggleAudioRecorder: onToggleAudioRecorder,
                onToggleStudyTimer: onToggleStudyTimer,
                onShare: onShare,
                onInsert: onInsert,
                onToggleLeftFavoritesBar: onToggleLeftFavoritesBar,
                onEnterMinimalFullscreen: onEnterMinimalFullscreen,
                onSwitchToClassicBar: onSwitchToClassicBar,
                onOpenSettings: onOpenSettings,
                onCollapse: onCollapse
            )
        }
    }
}

private struct IBNotabilityLeadingControls: View {
    let isVertical: Bool
    let canUndo: Bool
    let canRedo: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 1.5))
            : AnyLayout(HStackLayout(spacing: 1.5))

        layout {
            IBFloatingActionButton(anchorID: nil, icon: .undo, label: "撤销", size: 30, iconSize: 20, isDisabled: !canUndo, action: onUndo)
            IBFloatingActionButton(anchorID: nil, icon: .redo, label: "重做", size: 30, iconSize: 20, isDisabled: !canRedo, action: onRedo)
        }
    }
}

private struct IBNotabilityTrailingControls: View {
    let isVertical: Bool
    let dock: IBFloatingToolboxDock
    let isAIEnabled: Bool
    let isPropertiesExpanded: Bool
    let isProjecting: Bool
    let showsExternalProjectionButton: Bool
    let isPageDrawerOpen: Bool
    let showsLeftFavoritesBar: Bool
    let isAudioRecording: Bool
    let isStudyTimerActive: Bool
    let onToggleAI: () -> Void
    let onToggleProperties: () -> Void
    let onToggleProjection: () -> Void
    let onTogglePageManager: () -> Void
    let onQuickDock: (IBFloatingToolboxDock) -> Void
    let onOpenCustomizePrimaryTools: () -> Void
    let onAddImage: (() -> Void)?
    let onToggleAudioRecorder: (() -> Void)?
    let onToggleStudyTimer: (() -> Void)?
    let onShare: () -> Void
    let onInsert: () -> Void
    let onToggleLeftFavoritesBar: () -> Void
    let onEnterMinimalFullscreen: () -> Void
    let onSwitchToClassicBar: () -> Void
    let onOpenSettings: () -> Void
    let onCollapse: () -> Void

    private var collapseIcon: InkBridgeIconName {
        switch dock {
        case .leading: return .chevronLeft
        case .trailing: return .chevronRight
        default: return .chevronRight
        }
    }

    var body: some View {
        let layout = isVertical
            ? AnyLayout(VStackLayout(spacing: 1.5))
            : AnyLayout(HStackLayout(spacing: 1.5))

        layout {
            IBFloatingAIToggleButton(isAIEnabled: isAIEnabled, size: 32, action: onToggleAI)
            IBCourseAuthoringButton(size: 32, onGlass: true)

            IBFloatingCapsuleDivider(isVertical: isVertical)

            // 展开 / 隐藏工具属性栏（⌄ / ⌃）
            Button(action: onToggleProperties) {
                ZStack {
                    InkBridgeIcon(.chevronDown, size: 17, color: isPropertiesExpanded ? IBToolTint.selected : IBToolTint.glyph, strokeWidth: 2.05)
                        .rotationEffect(dock.propertiesArrow(expanded: isPropertiesExpanded))
                }
                .frame(width: 30, height: 30)
                .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Circle(), prominent: true, toolName: isPropertiesExpanded ? "隐藏工具属性" : "展开工具属性")
            .help(isPropertiesExpanded ? "隐藏工具属性栏" : "展开工具属性栏")
            .accessibilityLabel(isPropertiesExpanded ? "隐藏工具属性栏" : "展开工具属性栏")

            IBFloatingCapsuleDivider(isVertical: isVertical)

            if showsExternalProjectionButton || isProjecting {
                IBFloatingActionButton(
                    anchorID: nil,
                    icon: .projector,
                    label: "投屏与比例对齐",
                    size: 30,
                    iconSize: 20,
                    isActive: isProjecting,
                    showsSuccessBadge: isProjecting,
                    action: onToggleProjection
                )
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
            IBFloatingActionButton(
                anchorID: nil,
                icon: .pages,
                label: "页面与章节图层",
                size: 30,
                iconSize: 20,
                isActive: isPageDrawerOpen,
                action: onTogglePageManager
            )

            Menu {
                Button("自定义常用工具第一页", action: onOpenCustomizePrimaryTools)
                Section("工具栏停靠位置") {
                    Button("移至顶部居中") { onQuickDock(.top) }
                    Button("移至底部居中") { onQuickDock(.bottom) }
                    Button("贴靠右侧竖排") { onQuickDock(.trailing) }
                    Button("贴靠左侧竖排") { onQuickDock(.leading) }
                }
                Divider()
                if let onAddImage {
                    Button("添加图片", action: onAddImage)
                }
                if let onToggleAudioRecorder {
                    Button(isAudioRecording ? "录音中（打开面板）" : "开始录音", action: onToggleAudioRecorder)
                }
                if let onToggleStudyTimer {
                    Button(isStudyTimerActive ? "计时中（打开面板）" : "学习计时器", action: onToggleStudyTimer)
                }
                Button("分享与导出", action: onShare)
                IBCourseAuthoringButton(menu: true)
                Button("插入与导入", action: onInsert)
                Divider()
                Button(showsLeftFavoritesBar ? "隐藏左侧收藏笔条" : "显示左侧收藏笔条", action: onToggleLeftFavoritesBar)
                Button("极简全屏（仅留单悬浮盒）", action: onEnterMinimalFullscreen)
                Button("切换经典顶部固定栏", action: onSwitchToClassicBar)
                Divider()
                Button("视图与设置", action: onOpenSettings)
            } label: {
                InkBridgeIcon(.more, size: 20, color: IBToolTint.glyph, strokeWidth: 2.05)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Circle(), prominent: true, toolName: "更多操作")
            .help("更多操作与停靠位置")
            .accessibilityLabel("更多操作")

            IBFloatingCapsuleDivider(isVertical: isVertical)

            Button(action: onCollapse) {
                InkBridgeIcon(collapseIcon, size: 17, color: IBToolTint.glyph, strokeWidth: 2.05)
                    .frame(width: 26, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Circle(), toolName: "收起工具栏")
            .help("收起悬浮工具栏")
            .accessibilityLabel("收起悬浮工具栏")
        }
    }
}

// MARK: - 上下文可弹出液态玻璃属性栏（按当前工具动态切换）

/// 切换排列轴，按钮、文字和笔刷纹理本身始终保持正向。
private struct IBPropertyStack<Content: View>: View {
    let vertical: Bool
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
    }
}

private struct IBPropertyDivider: View {
    let vertical: Bool

    var body: some View {
        Rectangle().fill(IBColor.textPrimary.opacity(0.14))
            .frame(width: vertical ? 16 : 0.75, height: vertical ? 0.75 : 16)
    }
}

private struct IBNotabilityPropertiesStrip: View {
    let isVertical: Bool
    let activeTool: IBEditorTool
    let activeInkColor: InkColor
    let activeLineWidth: Double
    let eraserMode: IBEraserMode
    let eraserSize: Double
    let lassoMode: IBLassoSelectionMode
    let tapeStyle: TapeStyle
    let stickyNoteStyle: StickyNotePaperStyle
    let laserSettings: LaserSettings
    let isRulerActive: Bool
    let isStylePopoverOpen: Bool
    let onSelectQuickColor: (InkColor) -> Void
    let onTapQuickLineWidth: (Double, Bool) -> Void
    let onOpenStylePopover: (IBEditorTool) -> Void
    let onSelectEraserMode: (IBEraserMode) -> Void
    let onSelectEraserSize: (Double) -> Void
    let onSelectTapeStyle: (TapeStyle) -> Void
    let onRevealAllTapes: () -> Void
    let onCoverAllTapes: () -> Void
    let onSelectStickyNoteStyle: (StickyNotePaperStyle) -> Void
    let onAddStickyNote: () -> Void
    let onPeelAllStickyNotes: () -> Void
    let onUnpeelAllStickyNotes: () -> Void
    let onSelectLaserColor: (InkColor) -> Void
    let onSelectLaserMode: (LaserPointerMode) -> Void
    let onSelectLassoMode: (IBLassoSelectionMode) -> Void
    let onLassoSendToAI: () -> Void
    let onClearCurrentLayer: (() -> Void)?
    let onAddTextBox: () -> Void
    let onToggleRuler: () -> Void

    var body: some View {
        GeometryReader { geo in
            ScrollView(isVertical ? .vertical : .horizontal, showsIndicators: false) {
                controls
                    .fixedSize()
                    .padding(isVertical ? .vertical : .horizontal, 14)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    .quickBarAnchor("quick-content")
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch activeTool {
            case .pen, .pencil, .highlighter:
                IBNotabilityWritingPropertiesStrip(
                    isVertical: isVertical,
                    activeTool: activeTool,
                    activeInkColor: activeInkColor,
                    activeLineWidth: activeLineWidth,
                    isStylePopoverOpen: isStylePopoverOpen,
                    onSelectQuickColor: onSelectQuickColor,
                    onTapQuickLineWidth: onTapQuickLineWidth,
                    onOpenStylePopover: { onOpenStylePopover(activeTool) }
                )
            case .eraser:
                IBNotabilityEraserPropertiesStrip(
                    isVertical: isVertical,
                    eraserMode: eraserMode,
                    eraserSize: eraserSize,
                    isStylePopoverOpen: isStylePopoverOpen,
                    onSelectEraserMode: onSelectEraserMode,
                    onSelectEraserSize: onSelectEraserSize,
                    onOpenStylePopover: { onOpenStylePopover(.eraser) }
                )
            case .tape:
                IBNotabilityTapePropertiesStrip(
                    isVertical: isVertical,
                    tapeStyle: tapeStyle,
                    isStylePopoverOpen: isStylePopoverOpen,
                    onSelectTapeStyle: onSelectTapeStyle,
                    onRevealAllTapes: onRevealAllTapes,
                    onCoverAllTapes: onCoverAllTapes,
                    onOpenStylePopover: { onOpenStylePopover(.tape) }
                )
            case .stickyNote:
                IBNotabilityStickyNotePropertiesStrip(
                    isVertical: isVertical,
                    stickyNoteStyle: stickyNoteStyle,
                    isStylePopoverOpen: isStylePopoverOpen,
                    onSelectStickyNoteStyle: onSelectStickyNoteStyle,
                    onAddStickyNote: onAddStickyNote,
                    onPeelAllStickyNotes: onPeelAllStickyNotes,
                    onUnpeelAllStickyNotes: onUnpeelAllStickyNotes,
                    onOpenStylePopover: { onOpenStylePopover(.stickyNote) }
                )
            case .laser:
                IBNotabilityLaserPropertiesStrip(
                    isVertical: isVertical,
                    laserSettings: laserSettings,
                    isStylePopoverOpen: isStylePopoverOpen,
                    onSelectLaserColor: onSelectLaserColor,
                    onSelectLaserMode: onSelectLaserMode,
                    onOpenStylePopover: { onOpenStylePopover(.laser) }
                )
            case .lasso, .text, .ruler:
                IBNotabilityAuxPropertiesStrip(
                    isVertical: isVertical,
                    activeTool: activeTool,
                    lassoMode: lassoMode,
                    isRulerActive: isRulerActive,
                    onSelectLassoMode: onSelectLassoMode,
                    onLassoSendToAI: onLassoSendToAI,
                    onClearCurrentLayer: onClearCurrentLayer,
                    onAddTextBox: onAddTextBox,
                    onToggleRuler: onToggleRuler
                )
        }
    }
}

/// 色环只用于色样。选中色样里的短笔划也能帮助辨认明度相近的颜色。
private struct IBQuickSwatch: View {
    let swatch: IBPenSwatch
    let selected: Bool

    static func choices(_ palette: [IBPenSwatch], current: InkColor) -> [IBPenSwatch] {
        let hex = current.rgbHexString
        guard !palette.contains(where: { $0.hex == hex }) else { return palette }
        return palette + [IBPenSwatch(name: "当前颜色", hex: hex, defaultOpacity: current.alpha)]
    }

    var body: some View {
        let rgb = swatch.inkColor
        let light = rgb.red * 0.299 + rgb.green * 0.587 + rgb.blue * 0.114 > 0.68
        Circle()
            .fill(IBColor.sRGB(swatch.hex))
            .overlay(Circle().strokeBorder(.black.opacity(0.17), lineWidth: 0.6))
            .overlay {
                if selected {
                    Capsule().fill(light ? Color.black : .white)
                        .frame(width: 13, height: 3.5).rotationEffect(.degrees(-45))
                }
            }
            .frame(width: 24, height: 24)
            .frame(width: 30, height: 30)
            .overlay(Circle().strokeBorder(selected ? IBColor.accent : Color.clear, lineWidth: 1.5))
            .contentShape(Circle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct IBNotabilityWritingPropertiesStrip: View {
    let isVertical: Bool
    let activeTool: IBEditorTool
    let activeInkColor: InkColor
    let activeLineWidth: Double
    let isStylePopoverOpen: Bool
    let onSelectQuickColor: (InkColor) -> Void
    let onTapQuickLineWidth: (Double, Bool) -> Void
    let onOpenStylePopover: () -> Void

    private static let penQuickSwatches: [IBPenSwatch] = [
        IBPenSwatch(name: "墨黑", hex: "#14161A"),
        IBPenSwatch(name: "松绿", hex: "#248A4E"),
        IBPenSwatch(name: "亮蓝", hex: "#1E78FF"),
        IBPenSwatch(name: "暖橙", hex: "#E07B22"),
        IBPenSwatch(name: "钢笔蓝", hex: "#1E4FB8"),
        IBPenSwatch(name: "批改红", hex: "#D93F3B"),
        IBPenSwatch(name: "象牙白", hex: "#F4F2EC", isLight: true),
        IBPenSwatch(name: "纯白", hex: "#FFFFFF", isLight: true)
    ]

    private static let highlighterQuickSwatches: [IBPenSwatch] = [
        IBPenSwatch(name: "荧光黄", hex: "#F2C230", defaultOpacity: 0.55),
        IBPenSwatch(name: "荧光青", hex: "#3EC4E6", defaultOpacity: 0.42),
        IBPenSwatch(name: "荧光绿", hex: "#64C86A", defaultOpacity: 0.45),
        IBPenSwatch(name: "荧光粉", hex: "#F28FB0", defaultOpacity: 0.45),
        IBPenSwatch(name: "荧光橙", hex: "#F2994A", defaultOpacity: 0.48),
        IBPenSwatch(name: "荧光红", hex: "#FF4844", defaultOpacity: 0.42),
        IBPenSwatch(name: "荧光紫", hex: "#9E72FF", defaultOpacity: 0.42),
        IBPenSwatch(name: "荧光蓝", hex: "#1E78FF", defaultOpacity: 0.42)
    ]

    private static let penQuickWidths: [Double] = [1.4, 2.6, 5.0]
    private static let highlighterQuickWidths: [Double] = [12.0, 18.0, 28.0]

    var body: some View {
        let isHighlighter = (activeTool == .highlighter)
        let swatches = IBQuickSwatch.choices(isHighlighter ? Self.highlighterQuickSwatches : Self.penQuickSwatches, current: activeInkColor)
        let widths = isHighlighter ? Self.highlighterQuickWidths : Self.penQuickWidths
        let tolerance: Double = isHighlighter ? 2.5 : 0.6

        IBPropertyStack(vertical: isVertical, spacing: 8) {
            IBPropertyStack(vertical: isVertical, spacing: isVertical ? 9 : 14) {
                ForEach(swatches) { swatch in
                    let isSelected = activeInkColor.rgbHexString.caseInsensitiveCompare(swatch.hex) == .orderedSame
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectQuickColor(swatch.inkColor)
                    } label: {
                        IBQuickSwatch(swatch: swatch, selected: isSelected)
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: Circle(), prominent: true, toolName: swatch.name)
                    .help(swatch.name)
                    .accessibilityLabel("快速选择\(swatch.name)")
                }
            }
            .quickBarAnchor("quick-colors")

            IBPropertyDivider(vertical: isVertical)

            IBPropertyStack(vertical: isVertical, spacing: 5) {
                ForEach(Array(widths.enumerated()), id: \.offset) { idx, width in
                    let isSelected = abs(activeLineWidth - width) < tolerance
                    let dotDiameter: CGFloat = isHighlighter
                        ? [8.0, 11.5, 15.0][idx]
                        : [5.5, 8.5, 12.5][idx]
                    Button {
                        onTapQuickLineWidth(width, isSelected)
                    } label: {
                        Circle()
                            .fill(isHighlighter ? activeInkColor.swiftUIColor.opacity(0.78) : IBColor.textPrimary)
                            .frame(width: dotDiameter, height: dotDiameter)
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle()
                                    .stroke(
                                        isSelected ? IBColor.accent : .clear,
                                        lineWidth: 1.65
                                    )
                            )
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: Circle(), prominent: true, toolName: "粗细 \(width.formatted()) pt")
                    .help(isSelected ? "再次点击展开 12 格精细粗细条" : "粗细 \(String(format: width < 10 ? "%.1f" : "%.0f", width)) pt")
                    .accessibilityLabel("笔触粗细 \(Int(round(width))) 点")
                }
            }
            .quickBarAnchor("quick-presets")

            IBPropertyDivider(vertical: isVertical)

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                onOpenStylePopover()
            } label: {
                ZStack {
                    IBStrokeWaveShape()
                        .stroke(
                            isStylePopoverOpen ? IBColor.accent : IBColor.textPrimary,
                            style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: 20, height: 12)
                }
                .frame(width: 32, height: 26)
                .contentShape(Capsule())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Capsule(), prominent: true, toolName: "笔刷样式")
            .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { $0["style-popover-anchor"] = $1 }
            .help("更多笔刷、全色盘、稳手防抖与虚实线样式")
            .accessibilityLabel("打开完整笔刷样式弹窗")
        }
    }
}

// MARK: - 12 格线宽选择，拖动轴与当前排列方向一致

enum IBQuickWidthScale {
    static func stride(vertical: Bool, maxHeight: CGFloat) -> CGFloat {
        // 在当前轴向为返回键、数值及内边距留出空间。
        let reserved: CGFloat = vertical ? 114 : 136
        return min(26, max(4, (maxHeight - reserved) / 12))
    }

    static func index(at point: CGPoint, vertical: Bool, stride: CGFloat) -> Int {
        let distance = vertical ? point.y : point.x
        return min(11, max(0, Int(floor(distance / stride))))
    }
}

private struct IBNotabilityTwelveSegmentWidthBar: View {
    let isVertical: Bool
    let span: CGFloat
    let isHighlighter: Bool
    let activeLineWidth: Double
    let onBack: () -> Void
    let onSelectLineWidth: (Double) -> Void

    private static let penSteps: [Double] = [0.6, 1.0, 1.4, 1.8, 2.2, 2.6, 3.2, 4.0, 5.0, 6.5, 8.5, 12.0]
    private static let highlighterSteps: [Double] = [8, 10, 12, 14, 16, 18, 20, 22, 25, 28, 31, 34]

    @State private var lastDraggedIndex: Int?

    private var steps: [Double] {
        isHighlighter ? Self.highlighterSteps : Self.penSteps
    }

    private var activeIndex: Int {
        var bestIdx = 0
        var bestDist = Double.greatestFiniteMagnitude
        for (idx, val) in steps.enumerated() {
            let d = abs(val - activeLineWidth)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    var body: some View {
        let currentIdx = activeIndex
        let stride = IBQuickWidthScale.stride(vertical: isVertical, maxHeight: span)
        let gap = min(3.5, stride * 0.25)
        let cellLength = stride - gap
        IBPropertyStack(vertical: isVertical, spacing: 10) {
            Button(action: onBack) {
                InkBridgeIcon(.chevronLeft, size: 18, color: IBToolTint.glyph)
                    .rotationEffect(.degrees(isVertical ? 90 : 0))
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .ibPencilHover(shape: Circle(), prominent: true, toolName: "返回颜色和粗细")
            .accessibilityLabel("返回颜色和粗细")
            .quickBarAnchor("quick-width-back")

            IBPropertyStack(vertical: isVertical, spacing: gap) {
                ForEach(0..<steps.count, id: \.self) { idx in
                    let isFilled = idx <= currentIdx
                    let isHead = idx == currentIdx
                    let segHeight: CGFloat = isHead ? 18 : 13
                    let segShape = RoundedRectangle(cornerRadius: 3.5, style: .continuous)

                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectLineWidth(steps[idx])
                    } label: {
                        segShape
                            .fill(isFilled ? IBColor.accent : IBColor.textPrimary.opacity(isVertical ? 0.32 : 0.18))
                            .frame(width: isVertical ? segHeight : max(2, cellLength - 2), height: isVertical ? max(2, cellLength - 2) : segHeight)
                            .frame(width: isVertical ? 32 : cellLength, height: isVertical ? cellLength : 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: segShape, prominent: true, toolName: formattedWidth(steps[idx]))
                    .accessibilityLabel("线宽档位 \(idx + 1)：\(formattedWidth(steps[idx]))")
                }
            }
            .quickBarAnchor("quick-steps")
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let clamped = IBQuickWidthScale.index(at: value.location, vertical: isVertical, stride: stride)
                        if clamped != lastDraggedIndex {
                            lastDraggedIndex = clamped
                            UISelectionFeedbackGenerator().selectionChanged()
                            onSelectLineWidth(steps[clamped])
                        }
                    }
                    .onEnded { _ in
                        lastDraggedIndex = nil
                    }
            )

            Text(formattedWidth(activeLineWidth))
                .font(IBFont.mono(11, weight: .semibold))
                .foregroundStyle(IBColor.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.74)
                .padding(.horizontal, isVertical ? 2 : 8)
                .frame(height: 22)
                .frame(minWidth: isVertical ? 38 : 50, maxWidth: isVertical ? 40 : nil)
        }
        .padding(isVertical ? .vertical : .horizontal, 12)
        .frame(width: isVertical ? 46 : nil, height: isVertical ? nil : 46)
    }

    private func formattedWidth(_ width: Double) -> String {
        isHighlighter && width.rounded() == width ? "\(Int(width)) pt" : String(format: "%.1f pt", width)
    }
}

private struct IBNotabilityEraserPropertiesStrip: View {
    let isVertical: Bool
    let eraserMode: IBEraserMode
    let eraserSize: Double
    let isStylePopoverOpen: Bool
    let onSelectEraserMode: (IBEraserMode) -> Void
    let onSelectEraserSize: (Double) -> Void
    let onOpenStylePopover: () -> Void

    private static let eraserQuickSizes: [Double] = [6.0, 14.0, 28.0]

    var body: some View {
        IBPropertyStack(vertical: isVertical, spacing: 8) {
            IBPropertyStack(vertical: isVertical, spacing: 6) {
                ForEach(Array(Self.eraserQuickSizes.enumerated()), id: \.offset) { idx, size in
                    let isSelected = abs(eraserSize - size) < 2.5
                    let dotDiameter: CGFloat = [6.5, 10.5, 15.0][idx]
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectEraserSize(size)
                    } label: {
                        Circle()
                            .strokeBorder(isSelected ? IBColor.accent : IBColor.textPrimary, lineWidth: 1.55)
                            .background(Circle().fill(isSelected ? IBColor.accent.opacity(0.16) : .clear))
                            .frame(width: dotDiameter, height: dotDiameter)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().stroke(isSelected ? IBColor.accent : .clear, lineWidth: 1.7))
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: Circle(), prominent: true, toolName: "橡皮 \(Int(size)) pt")
                    .help("橡皮直径 \(Int(size)) pt")
                    .accessibilityLabel("橡皮直径 \(Int(size)) 点")
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBPropertyStack(vertical: isVertical, spacing: 2) {
                IBNotabilitySegmentPill(title: isVertical ? "整笔" : "完整的", vertical: isVertical, isSelected: eraserMode == .wholeStroke) {
                    onSelectEraserMode(.wholeStroke)
                }
                IBNotabilitySegmentPill(title: isVertical ? "局部" : "不完整的", vertical: isVertical, isSelected: eraserMode == .partial) {
                    onSelectEraserMode(.partial)
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityStyleMoreButton(isOpen: isStylePopoverOpen, label: "更多橡皮设置", action: onOpenStylePopover)
        }
    }
}

private struct IBNotabilityTapePropertiesStrip: View {
    let isVertical: Bool
    let tapeStyle: TapeStyle
    let isStylePopoverOpen: Bool
    let onSelectTapeStyle: (TapeStyle) -> Void
    let onRevealAllTapes: () -> Void
    let onCoverAllTapes: () -> Void
    let onOpenStylePopover: () -> Void

    private static let quickTapeStyles: [TapeStyle] = [.classicCream, .blueprintGrid, .stripedAmber, .slateMinimal]

    var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        IBPropertyStack(vertical: isVertical, spacing: 8) {
            IBPropertyStack(vertical: isVertical, spacing: 5) {
                ForEach(Self.quickTapeStyles, id: \.self) { style in
                    let isSelected = (tapeStyle == style)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectTapeStyle(style)
                    } label: {
                        TapeTexturePreview(style: style)
                            .frame(width: 26, height: 17)
                            .clipShape(tileShape)
                            .overlay(tileShape.stroke(isSelected ? IBColor.accent : IBColor.lineHairline, lineWidth: isSelected ? 1.7 : 0.8))
                            .padding(.vertical, isVertical ? 5 : 0)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: tileShape, prominent: true, toolName: style.chineseLabel)
                    .help(style.chineseLabel)
                    .accessibilityLabel(style.chineseLabel)
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityInlineChip(title: "全部揭晓", compactTitle: isVertical ? "全部\n揭晓" : nil, action: onRevealAllTapes)
            IBNotabilityInlineChip(title: "全部盖上", compactTitle: isVertical ? "全部\n盖上" : nil, action: onCoverAllTapes)

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityStyleMoreButton(isOpen: isStylePopoverOpen, label: "更多胶带宽度与纹理", action: onOpenStylePopover)
        }
    }
}

private struct IBNotabilityStickyNotePropertiesStrip: View {
    let isVertical: Bool
    let stickyNoteStyle: StickyNotePaperStyle
    let isStylePopoverOpen: Bool
    let onSelectStickyNoteStyle: (StickyNotePaperStyle) -> Void
    let onAddStickyNote: () -> Void
    let onPeelAllStickyNotes: () -> Void
    let onUnpeelAllStickyNotes: () -> Void
    let onOpenStylePopover: () -> Void

    var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        IBPropertyStack(vertical: isVertical, spacing: 8) {
            IBPropertyStack(vertical: isVertical, spacing: 5) {
                ForEach(StickyNotePaperStyle.allCases) { style in
                    let isSelected = (stickyNoteStyle == style)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectStickyNoteStyle(style)
                    } label: {
                        StickyNoteStyleSwatchPreview(style: style)
                            .frame(width: 24, height: 19)
                            .clipShape(tileShape)
                            .overlay(tileShape.stroke(isSelected ? IBColor.accent : style.borderSwiftUIColor, lineWidth: isSelected ? 1.8 : 0.9))
                            .padding(.vertical, isVertical ? 4 : 0)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: tileShape, prominent: true, toolName: style.chineseLabel)
                    .help(style.chineseLabel)
                    .accessibilityLabel(style.chineseLabel)
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityInlineChip(title: "贴便签", compactTitle: isVertical ? "贴\n便签" : nil, accent: true, action: onAddStickyNote)
            IBNotabilityInlineChip(title: "全部揭开", compactTitle: isVertical ? "全部\n揭开" : nil, action: onPeelAllStickyNotes)
            IBNotabilityInlineChip(title: "全部盖回", compactTitle: isVertical ? "全部\n盖回" : nil, action: onUnpeelAllStickyNotes)

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityStyleMoreButton(isOpen: isStylePopoverOpen, label: "更多便签纸色与操作", action: onOpenStylePopover)
        }
    }
}

private struct IBNotabilityLaserPropertiesStrip: View {
    let isVertical: Bool
    let laserSettings: LaserSettings
    let isStylePopoverOpen: Bool
    let onSelectLaserColor: (InkColor) -> Void
    let onSelectLaserMode: (LaserPointerMode) -> Void
    let onOpenStylePopover: () -> Void

    var body: some View {
        IBPropertyStack(vertical: isVertical, spacing: 8) {
            IBPropertyStack(vertical: isVertical, spacing: 6) {
                ForEach(IBQuickSwatch.choices(IBPalette.laserColors, current: laserSettings.color)) { swatch in
                    let isSelected = laserSettings.color.rgbHexString.caseInsensitiveCompare(swatch.hex) == .orderedSame
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onSelectLaserColor(swatch.inkColor)
                    } label: {
                        IBQuickSwatch(swatch: swatch, selected: isSelected)
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                    .ibPencilHover(shape: Circle(), prominent: true, toolName: swatch.name)
                    .help(swatch.name)
                    .accessibilityLabel(swatch.name)
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBPropertyStack(vertical: isVertical, spacing: 2) {
                IBNotabilitySegmentPill(title: "光点", vertical: isVertical, isSelected: laserSettings.mode == .dot) {
                    onSelectLaserMode(.dot)
                }
                IBNotabilitySegmentPill(title: "拖尾", vertical: isVertical, isSelected: laserSettings.mode == .trail) {
                    onSelectLaserMode(.trail)
                }
            }

            IBPropertyDivider(vertical: isVertical)

            IBNotabilityStyleMoreButton(isOpen: isStylePopoverOpen, label: "更多激光笔参数", action: onOpenStylePopover)
        }
    }
}

private struct IBNotabilityAuxPropertiesStrip: View {
    let isVertical: Bool
    let activeTool: IBEditorTool
    let lassoMode: IBLassoSelectionMode
    let isRulerActive: Bool
    let onSelectLassoMode: (IBLassoSelectionMode) -> Void
    let onLassoSendToAI: () -> Void
    let onClearCurrentLayer: (() -> Void)?
    let onAddTextBox: () -> Void
    let onToggleRuler: () -> Void

    private func hint(_ label: String, vertical title: String) -> some View {
        Text(isVertical ? title : label)
            .font(IBFont.caption2)
            .foregroundStyle(IBColor.textSecondary)
            .multilineTextAlignment(.center)
            .accessibilityLabel(label)
    }

    var body: some View {
        IBPropertyStack(vertical: isVertical, spacing: 8) {
            switch activeTool {
            case .lasso:
                IBPropertyStack(vertical: isVertical, spacing: 2) {
                    ForEach(IBLassoSelectionMode.allCases) { mode in
                        IBNotabilityLassoModePill(
                            mode: mode,
                            vertical: isVertical,
                            isSelected: lassoMode == mode
                        ) {
                            onSelectLassoMode(mode)
                        }
                    }
                }
                IBPropertyDivider(vertical: isVertical)
                hint(
                    lassoMode.hintText,
                    vertical: lassoMode == .freeform ? "圈选\n笔迹" : "框选\n底图"
                )
                IBPropertyDivider(vertical: isVertical)
                IBNotabilityInlineChip(title: "发给 AI", compactTitle: isVertical ? "发给\nAI" : nil, accent: true, action: onLassoSendToAI)
                if let onClearCurrentLayer {
                    IBNotabilityInlineChip(title: "清空当前层", compactTitle: isVertical ? "清空\n本层" : nil, danger: true, action: onClearCurrentLayer)
                }
            case .text:
                hint("轻点画布插入或编辑文本框", vertical: "轻点\n画布\n编辑")
                IBPropertyDivider(vertical: isVertical)
                IBNotabilityInlineChip(title: "新建文本框", compactTitle: isVertical ? "新建\n文本" : nil, accent: true, action: onAddTextBox)
            default:
                hint("双指旋转标尺角度，沿边绘制直线", vertical: "双指\n旋转")
                IBPropertyDivider(vertical: isVertical)
                IBNotabilityInlineChip(title: isRulerActive ? "隐藏标尺" : "显示标尺",
                                       compactTitle: isVertical ? (isRulerActive ? "隐藏\n标尺" : "显示\n标尺") : nil,
                                       accent: isRulerActive, action: onToggleRuler)
            }

            if activeTool != .ruler && isRulerActive {
                IBNotabilityInlineChip(title: "隐藏标尺", compactTitle: isVertical ? "隐藏\n标尺" : nil, action: onToggleRuler)
            }
        }
    }
}

private struct IBNotabilityLassoModePill: View {
    let mode: IBLassoSelectionMode
    let vertical: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            if vertical {
                VStack(spacing: 2) {
                    InkBridgeIcon(
                        mode.iconName,
                        size: 13.5,
                        color: isSelected ? IBColor.accent : IBColor.textPrimary
                    )
                    Text(mode == .freeform ? "自由" : "框选")
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                }
                .frame(width: 38, height: 34)
                .background(
                    Capsule()
                        .fill(isSelected ? IBColor.accent.opacity(0.16) : .clear)
                )
            } else {
                HStack(spacing: 4.5) {
                    InkBridgeIcon(
                        mode.iconName,
                        size: 13.5,
                        color: isSelected ? IBColor.accent : IBColor.textPrimary
                    )
                    Text(mode.chineseLabel)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 25)
                .background(
                    Capsule()
                        .fill(isSelected ? IBColor.accent.opacity(0.16) : .clear)
                )
            }
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Capsule(), toolName: mode.chineseLabel)
        .accessibilityLabel(mode.chineseLabel)
        .accessibilityIdentifier("toolbar.lasso.mode.\(mode.rawValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct IBNotabilitySegmentPill: View {
    let title: String
    let vertical: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                .padding(.horizontal, vertical ? 4 : 10)
                .frame(width: vertical ? 38 : nil, height: vertical ? 30 : 24)
                .background(
                    Capsule()
                        .fill(isSelected ? IBColor.accent.opacity(0.16) : .clear)
                )
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Capsule())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct IBNotabilityInlineChip: View {
    let title: String
    var compactTitle: String? = nil
    var accent: Bool = false
    var danger: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(compactTitle ?? title)
                .font(.system(size: 11.5, weight: .medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(danger ? IBColor.danger : (accent ? IBColor.accent : IBColor.textPrimary))
                .padding(.horizontal, compactTitle == nil ? 10 : 2)
                .frame(width: compactTitle == nil ? nil : 38, height: compactTitle == nil ? 25 : 38)
                .background(
                    Capsule()
                        .fill(danger ? IBColor.danger.opacity(0.12) : (accent ? IBColor.accent.opacity(0.16) : IBColor.textPrimary.opacity(0.07)))
                )
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Capsule())
        .accessibilityLabel(title)
    }
}

private struct IBNotabilityStyleMoreButton: View {
    let isOpen: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            ZStack {
                if isOpen {
                    Circle().fill(IBColor.accent.opacity(0.16))
                }
                InkBridgeIcon(.more, size: 15, color: isOpen ? IBColor.accent : IBColor.textPrimary)
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .ibPencilHover(shape: Circle(), prominent: true, toolName: label)
        .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { $0["style-popover-anchor"] = $1 }
        .help(label)
        .accessibilityLabel(label)
    }
}


// MARK: - 独立悬浮录音微囊（AVAudioRecorder / AVAudioPlayer，支持录音/暂停/继续/回放并保存至笔记目录）

@MainActor
@Observable
private final class IBAudioRecorderController {
    struct RecordingItem: Identifiable, Hashable {
        let id: URL
        let url: URL
        let title: String
        let duration: TimeInterval
        let createdAt: Date
    }

    enum RecorderState: Equatable {
        case idle
        case recording
        case paused
    }

    var state: RecorderState = .idle
    var elapsedSeconds: TimeInterval = 0
    var meterLevels: [CGFloat] = Array(repeating: 0.14, count: 14)
    var recordings: [RecordingItem] = []
    var playingURL: URL?
    var playbackElapsed: TimeInterval = 0
    var playbackDuration: TimeInterval = 0
    var errorMessage: String?

    @ObservationIgnored private var storageDirectoryURL: URL?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playerDelegate: PlayerDelegateProxy?
    @ObservationIgnored private var activeRecordingURL: URL?
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored var onRecordingStateChanged: ((Bool) -> Void)?
    @ObservationIgnored var onRecordingSaved: ((URL) -> Void)?

    private final class PlayerDelegateProxy: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
        let onFinish: @Sendable () -> Void
        init(onFinish: @escaping @Sendable () -> Void) {
            self.onFinish = onFinish
        }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            onFinish()
        }
    }

    func configure(storageDirectoryURL: URL?) {
        self.storageDirectoryURL = storageDirectoryURL
        reloadRecordings()
    }

    private var recordingsFolderURL: URL {
        let base: URL
        if let dir = storageDirectoryURL {
            base = dir.appendingPathComponent("Recordings", isDirectory: true)
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            base = docs.appendingPathComponent("InkBridgeRecordings", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func startOrResumeRecording() {
        errorMessage = nil
        if state == .paused, let recorder {
            recorder.record()
            state = .recording
            onRecordingStateChanged?(true)
            startTickTimer()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }

        stopPlayback()

        Task {
            let granted = await requestMicPermission()
            guard granted else {
                errorMessage = "未开启麦克风权限，请在系统设置中允许墨页访问麦克风"
                return
            }
            beginFreshRecording()
        }
    }

    private func requestMicPermission() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .denied:
                return false
            case .undetermined:
                return await withCheckedContinuation { continuation in
                    AVAudioApplication.requestRecordPermission { allowed in
                        continuation.resume(returning: allowed)
                    }
                }
            @unknown default:
                return false
            }
        } else {
            return true
        }
    }

    private func beginFreshRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let filename = "录音_\(formatter.string(from: Date())).m4a"
            let destination = recordingsFolderURL.appendingPathComponent(filename)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]

            let newRecorder = try AVAudioRecorder(url: destination, settings: settings)
            newRecorder.isMeteringEnabled = true
            guard newRecorder.prepareToRecord(), newRecorder.record() else {
                errorMessage = "无法启动录音，请检查麦克风占用情况"
                return
            }

            recorder = newRecorder
            activeRecordingURL = destination
            elapsedSeconds = 0
            meterLevels = Array(repeating: 0.16, count: 14)
            state = .recording
            onRecordingStateChanged?(true)
            startTickTimer()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            errorMessage = "录音启动失败：\(error.localizedDescription)"
        }
    }

    func pauseRecording() {
        guard state == .recording, let recorder else { return }
        recorder.pause()
        state = .paused
        stopTickTimer()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func stopAndSaveRecording() {
        guard state != .idle, let recorder else { return }
        let savedURL = activeRecordingURL
        recorder.stop()
        self.recorder = nil
        activeRecordingURL = nil
        state = .idle
        elapsedSeconds = 0
        meterLevels = Array(repeating: 0.14, count: 14)
        stopTickTimer()
        onRecordingStateChanged?(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        reloadRecordings()
        if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) {
            onRecordingSaved?(savedURL)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func togglePlayback(for item: RecordingItem) {
        errorMessage = nil
        if playingURL == item.url, let player {
            if player.isPlaying {
                player.pause()
                stopTickTimer()
            } else {
                player.play()
                startTickTimer()
            }
            return
        }

        if state != .idle {
            stopAndSaveRecording()
        }
        stopPlayback()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let audioPlayer = try AVAudioPlayer(contentsOf: item.url)
            let delegate = PlayerDelegateProxy { [weak self] in
                Task { @MainActor [weak self] in
                    self?.stopPlayback()
                }
            }
            audioPlayer.delegate = delegate
            audioPlayer.prepareToPlay()
            audioPlayer.play()

            player = audioPlayer
            playerDelegate = delegate
            playingURL = item.url
            playbackElapsed = 0
            playbackDuration = max(audioPlayer.duration, 0.1)
            startTickTimer()
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            errorMessage = "无法回放录音：\(error.localizedDescription)"
        }
    }

    func isCurrentlyPlaying(_ url: URL) -> Bool {
        playingURL == url && (player?.isPlaying == true)
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playerDelegate = nil
        playingURL = nil
        playbackElapsed = 0
        playbackDuration = 0
        if state != .recording {
            stopTickTimer()
        }
    }

    func deleteRecording(_ item: RecordingItem) {
        if playingURL == item.url {
            stopPlayback()
        }
        try? FileManager.default.removeItem(at: item.url)
        reloadRecordings()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func reloadRecordings() {
        let folder = recordingsFolderURL
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let m4aFiles = urls.filter { $0.pathExtension.lowercased() == "m4a" }
        var items: [RecordingItem] = []
        for url in m4aFiles {
            let values = try? url.resourceValues(forKeys: [.creationDateKey])
            let created = values?.creationDate ?? Date()
            let duration = (try? AVAudioPlayer(contentsOf: url).duration) ?? 0
            let title = url.deletingPathExtension().lastPathComponent
            items.append(RecordingItem(id: url, url: url, title: title, duration: duration, createdAt: created))
        }
        recordings = items.sorted { $0.createdAt > $1.createdAt }
    }

    func shutdown() {
        if state != .idle {
            stopAndSaveRecording()
        }
        stopPlayback()
        stopTickTimer()
    }

    private func startTickTimer() {
        stopTickTimer()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleTick()
            }
        }
        tickTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleTick() {
        if state == .recording, let recorder {
            elapsedSeconds = recorder.currentTime
            recorder.updateMeters()
            let power = recorder.averagePower(forChannel: 0)
            let normalized = CGFloat(max(0.12, min(1.0, (power + 54.0) / 50.0)))
            var next = meterLevels
            if !next.isEmpty { next.removeFirst() }
            next.append(normalized)
            meterLevels = next
        } else if let player, playingURL != nil {
            playbackElapsed = player.currentTime
            playbackDuration = max(player.duration, 0.1)
        }
    }
}

/// 独立可拖拽液态玻璃录音悬浮微囊，支持录音、暂停、继续、保存至当前笔记目录与列表回放。
public struct IBAudioRecorderFloatingPill: View {
    public var storageDirectoryURL: URL?
    public var onRecordingStateChanged: ((Bool) -> Void)?
    public var onRecordingSaved: ((URL) -> Void)?
    public var onClose: () -> Void

    @State private var controller = IBAudioRecorderController()
    @State private var isExpanded = true
    @State private var dragOffset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    public init(
        storageDirectoryURL: URL? = nil,
        onRecordingStateChanged: ((Bool) -> Void)? = nil,
        onRecordingSaved: ((URL) -> Void)? = nil,
        onClose: @escaping () -> Void = {}
    ) {
        self.storageDirectoryURL = storageDirectoryURL
        self.onRecordingStateChanged = onRecordingStateChanged
        self.onRecordingSaved = onRecordingSaved
        self.onClose = onClose
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: isExpanded ? 20 : 23, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            headerStrip

            if isExpanded {
                Rectangle()
                    .fill(IBColor.lineHairline)
                    .frame(height: 0.75)

                expandedBody
            }
        }
        .frame(width: isExpanded ? 304 : nil)
        .clipShape(shape)
        .modifier(IBToolGlass(shape: shape))
        .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)
        .offset(x: settledOffset.width + dragOffset.width, y: settledOffset.height + dragOffset.height)
        .onAppear {
            controller.onRecordingStateChanged = onRecordingStateChanged
            controller.onRecordingSaved = onRecordingSaved
            controller.configure(storageDirectoryURL: storageDirectoryURL)
        }
        .onChange(of: storageDirectoryURL) { _, nextURL in
            controller.configure(storageDirectoryURL: nextURL)
        }
        .onDisappear {
            controller.shutdown()
        }
    }

    private var headerStrip: some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.grip, size: 14, color: IBToolTint.glyph.opacity(0.55), strokeWidth: 2.0)
                .frame(width: 20, height: 28)
                .contentShape(Rectangle())
                .gesture(pillDragGesture)

            ZStack {
                Circle()
                    .fill(controller.state == .recording ? IBColor.danger.opacity(0.18) : IBColor.surfaceSunken)
                    .frame(width: 26, height: 26)
                Circle()
                    .fill(controller.state == .recording ? IBColor.danger : (controller.state == .paused ? IBColor.warning : IBToolTint.glyph.opacity(0.45)))
                    .frame(width: 8, height: 8)
            }

            Text(formatClock(controller.elapsedSeconds))
                .font(IBFont.mono(14, weight: .semibold))
                .foregroundStyle(IBColor.textPrimary)

            if controller.state == .recording {
                HStack(spacing: 2) {
                    ForEach(Array(controller.meterLevels.suffix(8).enumerated()), id: \.offset) { _, level in
                        Capsule()
                            .fill(IBColor.danger.opacity(0.85))
                            .frame(width: 2.4, height: max(4, level * 18))
                    }
                }
                .frame(height: 18)
                .animation(.linear(duration: 0.09), value: controller.meterLevels)
            }

            Spacer(minLength: 4)

            if controller.state == .recording {
                pillIconButton(icon: .pause, tint: IBColor.textPrimary, label: "暂停录音") {
                    controller.pauseRecording()
                }
                pillIconButton(icon: .stop, tint: IBColor.danger, label: "停止并保存录音") {
                    controller.stopAndSaveRecording()
                }
            } else if controller.state == .paused {
                pillIconButton(icon: .play, tint: IBColor.danger, label: "继续录音") {
                    controller.startOrResumeRecording()
                }
                pillIconButton(icon: .stop, tint: IBColor.textPrimary, label: "完成并保存录音") {
                    controller.stopAndSaveRecording()
                }
            } else {
                Button {
                    controller.startOrResumeRecording()
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(IBColor.danger).frame(width: 7, height: 7)
                        Text("开始录音")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(IBColor.danger)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(IBColor.dangerSoft))
                }
                .buttonStyle(IBLiquidGlassButtonStyle())
            }

            pillIconButton(
                icon: .chevronDown,
                tint: IBColor.textSecondary,
                label: isExpanded ? "收起录音列表" : "展开录音列表"
            ) {
                withAnimation(IBMotion.springBase) {
                    isExpanded.toggle()
                }
            }
            .rotationEffect(.degrees(isExpanded ? 180 : 0))

            pillIconButton(icon: .close, tint: IBColor.textSecondary, label: "关闭录音浮窗") {
                controller.shutdown()
                onClose()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = controller.errorMessage {
                Text(error)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            if controller.recordings.isEmpty {
                HStack(spacing: 8) {
                    InkBridgeIcon(.audioMic, size: 15, color: IBColor.textTertiary)
                    Text("录音将自动保存至当前笔记目录，随时回放复习")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(controller.recordings.prefix(8)) { item in
                            let isPlaying = controller.isCurrentlyPlaying(item.url)
                            HStack(spacing: 8) {
                                Button {
                                    controller.togglePlayback(for: item)
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(isPlaying ? IBColor.accent : IBColor.surfaceSunken)
                                            .frame(width: 28, height: 28)
                                        InkBridgeIcon(
                                            isPlaying ? .pause : .play,
                                            size: 12,
                                            color: isPlaying ? IBColor.onAccent : IBColor.textPrimary,
                                            strokeWidth: 2.0,
                                            filled: true
                                        )
                                    }
                                }
                                .buttonStyle(IBLiquidGlassButtonStyle())
                                .accessibilityLabel(isPlaying ? "暂停播放" : "播放录音")

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(item.title)
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textPrimary)
                                        .lineLimit(1)
                                    Text(
                                        controller.playingURL == item.url
                                            ? "\(formatClock(controller.playbackElapsed)) / \(formatClock(controller.playbackDuration))"
                                            : formatClock(item.duration)
                                    )
                                    .font(IBFont.mono(10.5))
                                    .foregroundStyle(isPlaying ? IBColor.accent : IBColor.textTertiary)
                                }

                                Spacer()

                                Button {
                                    controller.deleteRecording(item)
                                } label: {
                                    InkBridgeIcon(.trash, size: 13.5, color: IBColor.textTertiary)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(IBLiquidGlassButtonStyle())
                                .accessibilityLabel("删除录音")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isPlaying ? IBColor.accentSoft : IBColor.surfaceSunken.opacity(0.65))
                            )
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 168)
            }
        }
    }

    private func pillIconButton(icon: InkBridgeIconName, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            InkBridgeIcon(icon, size: 14, color: tint, strokeWidth: 2.0)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(IBLiquidGlassButtonStyle())
        .accessibilityLabel(label)
    }

    private var pillDragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                dragOffset = value.translation
            }
            .onEnded { value in
                settledOffset.width += value.translation.width
                settledOffset.height += value.translation.height
                dragOffset = .zero
            }
    }

    private func formatClock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - 独立悬浮学习计时微囊（正计时秒表 + 5/15/25/45 分钟与自定义倒计时 + 圆环进度 + 到时触觉提示）

/// 独立可拖拽液态玻璃学习计时微囊，支持正计时秒表与倒计时（含预设与自定义时长、圆环进度及到时触觉提示）。
public struct IBStudyTimerFloatingPill: View {
    public enum TimerMode: String, CaseIterable, Identifiable {
        case countdown = "倒计时"
        case stopwatch = "正计时"
        public var id: String { rawValue }
    }

    public var onActiveStateChanged: ((Bool) -> Void)?
    public var onClose: () -> Void

    @State private var mode: TimerMode = .countdown
    @State private var selectedMinutes: Int = 25
    @State private var remainingSeconds: Double = 25 * 60
    @State private var elapsedSeconds: Double = 0
    @State private var isRunning = false
    @State private var didFinishCountdown = false
    @State private var isExpanded = true
    @State private var dragOffset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    private static let presetMinutes: [Int] = [5, 15, 25, 45]

    public init(
        onActiveStateChanged: ((Bool) -> Void)? = nil,
        onClose: @escaping () -> Void = {}
    ) {
        self.onActiveStateChanged = onActiveStateChanged
        self.onClose = onClose
    }

    private var totalCountdownSeconds: Double {
        Double(max(1, selectedMinutes) * 60)
    }

    private var ringProgress: CGFloat {
        switch mode {
        case .countdown:
            return CGFloat(min(max(remainingSeconds / totalCountdownSeconds, 0), 1))
        case .stopwatch:
            let cycle = elapsedSeconds.truncatingRemainder(dividingBy: 60.0)
            return CGFloat(cycle / 60.0)
        }
    }

    private var displayedTimeText: String {
        let secs = mode == .countdown ? remainingSeconds : elapsedSeconds
        let total = max(0, Int(ceil(secs)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: isExpanded ? 20 : 23, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            compactHeader

            if isExpanded {
                Rectangle()
                    .fill(IBColor.lineHairline)
                    .frame(height: 0.75)

                expandedControls
            }
        }
        .frame(width: isExpanded ? 292 : nil)
        .clipShape(shape)
        .modifier(IBToolGlass(shape: shape))
        .overlay {
            if didFinishCountdown {
                shape.strokeBorder(IBColor.success, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)
        .offset(x: settledOffset.width + dragOffset.width, y: settledOffset.height + dragOffset.height)
        .task(id: isRunning) {
            guard isRunning else { return }
            while !Task.isCancelled && isRunning {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled && isRunning else { break }
                tick()
            }
        }
        .onDisappear {
            isRunning = false
            onActiveStateChanged?(false)
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.grip, size: 14, color: IBToolTint.glyph.opacity(0.55), strokeWidth: 2.0)
                .frame(width: 20, height: 28)
                .contentShape(Rectangle())
                .gesture(pillDragGesture)

            // 精致圆环进度指示器
            ZStack {
                Circle()
                    .stroke(IBColor.lineStrong.opacity(0.45), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: ringProgress)
                    .stroke(
                        didFinishCountdown ? IBColor.success : (isRunning ? IBColor.accent : IBColor.textSecondary),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: ringProgress)
                InkBridgeIcon(.timer, size: 11.5, color: isRunning ? IBColor.accent : IBColor.textSecondary, strokeWidth: 1.9)
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 0) {
                Text(displayedTimeText)
                    .font(IBFont.mono(15, weight: .semibold))
                    .foregroundStyle(didFinishCountdown ? IBColor.success : IBColor.textPrimary)
                if didFinishCountdown {
                    Text("计时结束")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(IBColor.success)
                }
            }

            Spacer(minLength: 4)

            Button {
                toggleStartPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(isRunning ? IBColor.accentSoft : IBColor.accent)
                        .frame(width: 28, height: 28)
                    InkBridgeIcon(
                        isRunning ? .pause : .play,
                        size: 12,
                        color: isRunning ? IBColor.accent : IBColor.onAccent,
                        strokeWidth: 2.0,
                        filled: true
                    )
                }
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .accessibilityLabel(isRunning ? "暂停计时" : "开始计时")

            Button {
                resetTimer()
            } label: {
                InkBridgeIcon(.rotateReset, size: 14, color: IBColor.textSecondary, strokeWidth: 2.0)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .accessibilityLabel("重置计时")

            Button {
                withAnimation(IBMotion.springBase) {
                    isExpanded.toggle()
                }
            } label: {
                InkBridgeIcon(.chevronDown, size: 14, color: IBColor.textSecondary, strokeWidth: 2.0)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 26, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .accessibilityLabel(isExpanded ? "折叠计时设置" : "展开计时设置")

            Button {
                isRunning = false
                onActiveStateChanged?(false)
                onClose()
            } label: {
                InkBridgeIcon(.close, size: 14, color: IBColor.textSecondary, strokeWidth: 2.0)
                    .frame(width: 26, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(IBLiquidGlassButtonStyle())
            .accessibilityLabel("关闭计时器")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    private var expandedControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 模式切换：倒计时 / 正计时
            HStack(spacing: 3) {
                ForEach(TimerMode.allCases) { option in
                    let isSelected = mode == option
                    Button {
                        switchMode(option)
                    } label: {
                        Text(option.rawValue)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                    .ibShadow(isSelected ? .sm : .xs)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.surfaceSunken))

            if mode == .countdown {
                // 5 / 15 / 25 / 45 分钟预设胶囊
                HStack(spacing: 6) {
                    ForEach(Self.presetMinutes, id: \.self) { mins in
                        let isSelected = selectedMinutes == mins
                        Button {
                            applyCountdownMinutes(mins)
                        } label: {
                            Text("\(mins) 分")
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(isSelected ? IBColor.accent.opacity(0.45) : IBColor.lineHairline, lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(IBLiquidGlassButtonStyle())
                    }
                }

                // 自定义时长微调
                HStack(spacing: 8) {
                    Text("自定义时长")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textSecondary)
                    Spacer()
                    Button {
                        applyCountdownMinutes(max(1, selectedMinutes - 1))
                    } label: {
                        Text("−")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(IBColor.textPrimary)
                            .frame(width: 28, height: 26)
                            .background(RoundedRectangle(cornerRadius: 7).fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())

                    Text("\(selectedMinutes) 分钟")
                        .font(IBFont.mono(12.5, weight: .semibold))
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(minWidth: 58)

                    Button {
                        applyCountdownMinutes(min(180, selectedMinutes + 1))
                    } label: {
                        Text("+")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(IBColor.textPrimary)
                            .frame(width: 28, height: 26)
                            .background(RoundedRectangle(cornerRadius: 7).fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(IBLiquidGlassButtonStyle())
                }
            } else {
                Text("记录连续做题、讲解或阅读专注时长，可随时暂停与清零")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
        }
        .padding(12)
    }

    private func switchMode(_ next: TimerMode) {
        guard next != mode else { return }
        isRunning = false
        didFinishCountdown = false
        mode = next
        onActiveStateChanged?(false)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func applyCountdownMinutes(_ mins: Int) {
        isRunning = false
        didFinishCountdown = false
        selectedMinutes = min(max(mins, 1), 180)
        remainingSeconds = Double(selectedMinutes * 60)
        onActiveStateChanged?(false)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func toggleStartPause() {
        if isRunning {
            isRunning = false
            onActiveStateChanged?(false)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            if mode == .countdown && remainingSeconds <= 0 {
                remainingSeconds = totalCountdownSeconds
            }
            didFinishCountdown = false
            isRunning = true
            onActiveStateChanged?(true)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func resetTimer() {
        isRunning = false
        didFinishCountdown = false
        if mode == .countdown {
            remainingSeconds = totalCountdownSeconds
        } else {
            elapsedSeconds = 0
        }
        onActiveStateChanged?(false)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func tick() {
        guard isRunning else { return }
        switch mode {
        case .countdown:
            remainingSeconds = max(0, remainingSeconds - 0.25)
            if remainingSeconds <= 0 {
                isRunning = false
                didFinishCountdown = true
                onActiveStateChanged?(false)
                let feedback = UINotificationFeedbackGenerator()
                feedback.prepare()
                feedback.notificationOccurred(.success)
            }
        case .stopwatch:
            elapsedSeconds += 0.25
        }
    }

    private var pillDragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                dragOffset = value.translation
            }
            .onEnded { value in
                settledOffset.width += value.translation.width
                settledOffset.height += value.translation.height
                dragOffset = .zero
            }
    }
}
