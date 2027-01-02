import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - 轻捏环形盘扇区动作

/// 严格按 `design/design-tokens.json` 顺序排列的 8 扇区快捷动作（0° 顶部顺时针）。
public enum IBRadialSectorAction: Int, CaseIterable, Hashable, Sendable, Identifiable {
    case pen = 0
    case pencil = 1
    case highlighter = 2
    case eraser = 3
    case colors6 = 4
    case lasso = 5
    case laser = 6
    case undo = 7

    public var id: Int { rawValue }

    public var chineseLabel: String {
        switch self {
        case .pen: return "钢笔"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光笔"
        case .eraser: return "橡皮"
        case .colors6: return "常用色"
        case .lasso: return "套索"
        case .laser: return "激光笔"
        case .undo: return "撤销"
        }
    }

    public var iconName: InkBridgeIconName? {
        switch self {
        case .pen: return .pen
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .eraser: return .eraserWhole
        case .colors6: return nil
        case .lasso: return .lasso
        case .laser: return .laserDot
        case .undo: return .undo
        }
    }

    /// 对应中心角度（度，0° = 正上方，顺时针递增 45°）。
    public var angleDegrees: Double {
        Double(rawValue) * 45.0
    }
}

// MARK: - Apple 备忘录深色烟熏磨砂视觉常量

enum IBRadialSmokedPalette {
    static let shellFill = Color(red: 0.115, green: 0.118, blue: 0.132)
    static let innerHubFill = Color(red: 0.082, green: 0.085, blue: 0.098)
    static let capsuleFill = Color(red: 0.225, green: 0.230, blue: 0.252)
    static let capsuleActiveFill = Color(red: 0.30, green: 0.32, blue: 0.36)
    static let outerSpecular = LinearGradient(
        colors: [
            Color.white.opacity(0.36),
            Color.white.opacity(0.11),
            Color.white.opacity(0.22)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let innerRingStroke = Color.white.opacity(0.16)
    static let dividerStroke = Color.white.opacity(0.085)
    static let primaryGlyph = Color.white.opacity(0.92)
    static let secondaryGlyph = Color.white.opacity(0.58)
    static let spectrumGradient = AngularGradient(
        colors: [
            Color(red: 1.00, green: 0.28, blue: 0.34),
            Color(red: 1.00, green: 0.62, blue: 0.18),
            Color(red: 0.98, green: 0.88, blue: 0.22),
            Color(red: 0.30, green: 0.85, blue: 0.48),
            Color(red: 0.18, green: 0.78, blue: 0.96),
            Color(red: 0.34, green: 0.48, blue: 1.00),
            Color(red: 0.72, green: 0.36, blue: 0.98),
            Color(red: 1.00, green: 0.28, blue: 0.34)
        ],
        center: .center
    )
}

// MARK: - SqueezeRadialPaletteView（210pt Apple Pencil Pro 轻捏环形快捷工具盘）

/// 锚定笔尖的 210pt Apple 备忘录风格深色烟熏磨砂玻璃环形工具盘：
/// - 完整保留外圈 8 个 45° 扇区（钢笔 / 铅笔 / 荧光 / 橡皮 / 6 色光谱快选 / 套索 / 激光 / 撤销）
/// - 按住中央 72pt 圆盘上下拖动实时调笔宽，长按撤销进入双圈放射刻度历史转盘
/// - 支持点选与连贯滑动选中，带微触觉反馈与弹性动效
public struct SqueezeRadialPaletteView: View {
    public var anchorPoint: CGPoint
    public var currentTool: IBEditorTool
    public var eraserMode: IBEraserMode
    public var currentColor: InkColor
    public var currentLineWidth: Double
    public var quickColors: [IBPenSwatch]
    public var enableHaptics: Bool

    public var onSelectTool: (IBEditorTool) -> Void
    public var onSelectColor: (InkColor) -> Void
    public var onSelectLineWidth: (Double) -> Void
    public var canUndo: () -> Bool
    public var canRedo: () -> Bool
    public var onUndo: () -> Void
    public var onRedo: () -> Void
    public var onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var readout: IBRadialReadout?
    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    @State private var hoveredSector: IBRadialSectorAction?

    public init(
        anchorPoint: CGPoint,
        currentTool: IBEditorTool,
        eraserMode: IBEraserMode = .wholeStroke,
        currentColor: InkColor = InkColor(hex: "#1E4FB8") ?? .notabilityBlue,
        currentLineWidth: Double = 2.4,
        quickColors: [IBPenSwatch] = IBPalette.radialQuickColors,
        enableHaptics: Bool = true,
        onSelectTool: @escaping (IBEditorTool) -> Void = { _ in },
        onSelectColor: @escaping (InkColor) -> Void = { _ in },
        onSelectLineWidth: @escaping (Double) -> Void = { _ in },
        canUndo: @escaping () -> Bool = { true },
        canRedo: @escaping () -> Bool = { false },
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.anchorPoint = anchorPoint
        self.currentTool = currentTool
        self.eraserMode = eraserMode
        self.currentColor = currentColor
        self.currentLineWidth = currentLineWidth
        self.quickColors = Array(quickColors.prefix(6))
        self.enableHaptics = enableHaptics
        self.onSelectTool = onSelectTool
        self.onSelectColor = onSelectColor
        self.onSelectLineWidth = onSelectLineWidth
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onDismiss = onDismiss
    }

    public var body: some View {
        GeometryReader { proxy in
            let safeCenter = clampedCenter(for: anchorPoint, in: proxy.size)

            ZStack {
                // 透明背景轻点即收起
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissWithAnimation()
                    }

                radialWheel
                    .scaleEffect(appeared ? 1.0 : 0.86)
                    .position(safeCenter)
                    .opacity(appeared ? 1.0 : 0.0)
                    .animation(IBMotion.adaptive(IBMotion.springRadialIn, reduceMotion: reduceMotion), value: appeared)
            }
        }
        .onAppear {
            if enableHaptics {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            appeared = true
        }
    }

    // MARK: 环形主体（直径 210pt，深色烟熏磨砂双层高光玻璃）

    private var radialWheel: some View {
        ZStack {
            // 深色烟熏磨砂基底 + 柔和径向顶部微光
            Circle()
                .fill(IBRadialSmokedPalette.shellFill.opacity(0.90))
                .overlay(
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.white.opacity(0.08), Color.clear],
                                center: .init(x: 0.35, y: 0.22),
                                startRadius: 6,
                                endRadius: IBLayout.radialDiameter * 0.56
                            )
                        )
                )
                .allowsHitTesting(false)

            sectors
                .opacity(readout == nil ? 1 : 0)
                .allowsHitTesting(readout == nil)

            switch readout {
            case .width(let width):
                IBRadialWidthMeter(width: width, color: currentColor).allowsHitTesting(false)
            case .history(let dial):
                IBRadialHistoryMeter(dial: dial).allowsHitTesting(false)
            case nil:
                EmptyView()
            }

            // 精致双层微高光描边（外圈液态高光 + 次内圈微折射描边）
            if readout == nil {
                Circle()
                    .strokeBorder(IBRadialSmokedPalette.outerSpecular, lineWidth: 1.15)
                    .allowsHitTesting(false)
                Circle()
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.65)
                    .padding(2.5)
                    .allowsHitTesting(false)
            }

            // Keep both touch surfaces mounted until release, including drags outside the wheel.
            pad(.width)
            pad(.history)
        }
        .frame(width: IBLayout.radialDiameter, height: IBLayout.radialDiameter)
        .ibLiquidGlass(in: Circle(), style: .regular, tint: Color.black.opacity(0.32), interactive: false)
        .shadow(color: Color.black.opacity(0.42), radius: 22, x: 0, y: 10)
        .shadow(color: Color.black.opacity(0.24), radius: 4, x: 0, y: 2)
        .allowsHitTesting(appeared)
    }

    private func pad(_ target: IBRadialTarget) -> some View {
        IBRadialInput(
            target: target,
            lineWidth: currentLineWidth,
            onReadout: { next in
                if readout == nil, next != nil, enableHaptics {
                    selectionFeedback.selectionChanged()
                    selectionFeedback.prepare()
                }
                hoveredSector = nil
                readout = next
            },
            onWidth: onSelectLineWidth,
            onStep: stepHistory,
            onTap: {
                if target == .width { dismissWithAnimation() }
                else { triggerSector(.undo) }
            },
            onFlick: { point, finished in pick(at: point, finished: finished) },
            enabled: readout == nil || (target == .width ? showingWidth : !showingWidth)
        )
        .frame(width: target.diameter, height: target.diameter)
        .offset(x: target.offset, y: target.offset)
        .accessibilityHidden(true)
    }

    private var showingWidth: Bool {
        if case .width = readout { return true }
        return false
    }

    private func stepHistory(_ direction: IBHistoryDirection) -> Bool {
        switch direction {
        case .undo:
            guard canUndo() else { return false }
            onUndo()
        case .redo:
            guard canRedo() else { return false }
            onRedo()
        }
        if enableHaptics {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
        }
        return true
    }

    private var sectors: some View {
        let diameter = IBLayout.radialDiameter
        let radius = diameter * 0.5
        let orbit = IBLayout.radialOrbit

        return ZStack {
            // 悬停/高亮扇区柔和烟熏亮面
            if let highlighted = hoveredSector ?? currentMatchingSector {
                let wedge = RadialSectorWedgeShape(
                    centerAngleDegrees: highlighted.angleDegrees,
                    sectorSpanDegrees: 45,
                    innerRadius: 40,
                    outerRadius: radius - 3
                )
                wedge
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(hoveredSector == highlighted ? 0.17 : 0.11),
                                Color.white.opacity(hoveredSector == highlighted ? 0.08 : 0.04)
                            ],
                            center: .center,
                            startRadius: 42,
                            endRadius: radius - 3
                        )
                    )
                    .overlay(
                        wedge.stroke(Color.white.opacity(hoveredSector == highlighted ? 0.24 : 0.12), lineWidth: 0.75)
                    )
                    .animation(IBMotion.easeFast, value: highlighted)
            }

            // 8 条极细径向分隔线（r = 44 ~ 99pt）
            RadialSectorDividersShape(sectorCount: 8, innerRadius: 44, outerRadius: 99)
                .stroke(IBRadialSmokedPalette.dividerStroke, lineWidth: 0.75)

            // 内圈分界精细环
            Circle()
                .strokeBorder(IBRadialSmokedPalette.innerRingStroke, lineWidth: 0.85)
                .frame(width: IBLayout.radialCenter + 8, height: IBLayout.radialCenter + 8)
                .allowsHitTesting(false)

            // 外圈 8 扇区交互项
            ForEach(IBRadialSectorAction.allCases) { sector in
                let rad = (sector.angleDegrees - 90.0) * .pi / 180.0
                let offsetX = CGFloat(cos(rad)) * orbit
                let offsetY = CGFloat(sin(rad)) * orbit

                sectorItemView(sector)
                    .offset(x: offsetX, y: offsetY)
            }

            // 中心 72pt 当前笔色与线宽指示盘
            centerDisc
        }
        .frame(width: diameter, height: diameter)
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .local)
                .onChanged { value in
                    pick(at: CGPoint(x: value.location.x - radius, y: value.location.y - radius), finished: false)
                }
                .onEnded { value in
                    pick(at: CGPoint(x: value.location.x - radius, y: value.location.y - radius), finished: true)
                }
        )
    }

    private func pick(at point: CGPoint, finished: Bool) {
        guard readout == nil else { return }
        guard hypot(point.x, point.y) > IBLayout.radialCenter / 2 else {
            hoveredSector = nil
            if finished { dismissWithAnimation() }
            return
        }
        let sector = sectorForOffset(dx: point.x, dy: point.y)
        if finished {
            hoveredSector = nil
            if sector != .colors6 { triggerSector(sector) }
        } else if sector != hoveredSector {
            hoveredSector = sector
            if enableHaptics { selectionFeedback.selectionChanged() }
        }
    }

    @ViewBuilder
    private func sectorItemView(_ sector: IBRadialSectorAction) -> some View {
        let isCurrent = currentMatchingSector == sector
        let isHovered = hoveredSector == sector

        if sector == .colors6 {
            // 光谱彩环边框 + 6 色快捷珠点（完整保留 6 色一键切换）
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(IBRadialSmokedPalette.capsuleFill.opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(IBRadialSmokedPalette.spectrumGradient, lineWidth: 1.75)
                    )
                    .frame(width: 48, height: 34)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(9), spacing: 4.5), count: 3),
                    spacing: 4.5
                ) {
                    ForEach(quickColors) { swatch in
                        let isColorActive = currentColor.matchesRGB(swatch.inkColor)
                        Button {
                            if enableHaptics {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            var chosen = swatch.inkColor
                            chosen.alpha = currentColor.alpha
                            onSelectColor(chosen)
                            dismissWithAnimation()
                        } label: {
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 9, height: 9)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white.opacity(isColorActive ? 0.95 : 0.22), lineWidth: isColorActive ? 1.5 : 0.5)
                                )
                                .shadow(color: isColorActive ? swatch.color.opacity(0.65) : .clear, radius: 2.5)
                                .frame(width: 12, height: 12)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: Circle(), prominent: true)
                        .accessibilityLabel("切换笔色：\(swatch.name)")
                    }
                }
                .frame(width: 42, height: 28)
            }
            .frame(width: 50, height: 38)
        } else {
            Button {
                triggerSector(sector)
            } label: {
                ZStack {
                    switch sector {
                    case .pen, .pencil, .highlighter, .eraser:
                        IBRadialRealisticToolGlyph(
                            sector: sector,
                            eraserMode: eraserMode,
                            inkColor: currentColor.swiftUIColor,
                            isActive: isCurrent || isHovered
                        )
                    case .lasso, .laser, .undo:
                        IBRadialSmokedCapsuleButton(
                            icon: sector.iconName ?? .undo,
                            isHighlighted: isCurrent || isHovered,
                            accentTint: sector == .laser ? Color(red: 1.0, green: 0.36, blue: 0.34) : IBColor.accent
                        )
                    case .colors6:
                        EmptyView()
                    }

                    if isCurrent {
                        Circle()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: 3.5, height: 3.5)
                            .shadow(color: Color.white.opacity(0.55), radius: 2)
                            .offset(y: 18.5)
                    }
                }
                .frame(width: 42, height: 42)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: Circle(), prominent: true)
            .accessibilityLabel(sector == .eraser ? eraserMode.chineseLabel : sector.chineseLabel)
            .accessibilityHint(sector == .undo ? "长按后逆时针滑动撤销，顺时针重做" : "")
        }
    }

    private var centerDisc: some View {
        let previewSize = min(max(CGFloat(currentLineWidth) * 2.1 + 3.5, 5.0), 16.5)
        return Button {
            dismissWithAnimation()
        } label: {
            VStack(spacing: 3) {
                IBRadialMiniChevron(up: true)
                    .stroke(IBRadialSmokedPalette.secondaryGlyph, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 4.5)

                Text(String(format: "%.1f pt", currentLineWidth))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(IBRadialSmokedPalette.primaryGlyph)

                Circle()
                    .fill(currentColor.swiftUIColor)
                    .frame(width: previewSize, height: previewSize)
                    .overlay(Circle().stroke(Color.white.opacity(0.55), lineWidth: 0.85))
                    .shadow(color: currentColor.swiftUIColor.opacity(0.45), radius: 3)

                IBRadialMiniChevron(up: false)
                    .stroke(IBRadialSmokedPalette.secondaryGlyph, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 4.5)
            }
            .frame(width: IBLayout.radialCenter, height: IBLayout.radialCenter)
            .background(
                Circle()
                    .fill(IBRadialSmokedPalette.innerHubFill.opacity(0.95))
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.0
                            )
                    )
            )
            .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Circle())
        .accessibilityLabel("笔宽")
        .accessibilityValue(String(format: "%.1f pt", currentLineWidth))
        .accessibilityHint("上下滑动调节笔宽，轻点关闭快捷工具盘")
        .accessibilityAdjustableAction { direction in
            let delta: Double = direction == .increment ? 0.1 : -0.1
            let next = ((currentLineWidth + delta) * 10).rounded() / 10
            onSelectLineWidth(Double(PencilStrokeWidthMetrics.clamped(CGFloat(next))))
        }
    }

    // MARK: 逻辑辅助

    private var currentMatchingSector: IBRadialSectorAction? {
        switch currentTool {
        case .pen: return .pen
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .eraser: return .eraser
        case .lasso: return .lasso
        case .laser: return .laser
        default: return nil
        }
    }

    private func triggerSector(_ sector: IBRadialSectorAction) {
        if enableHaptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        switch sector {
        case .pen: onSelectTool(.pen)
        case .pencil: onSelectTool(.pencil)
        case .highlighter: onSelectTool(.highlighter)
        case .eraser: onSelectTool(.eraser)
        case .lasso: onSelectTool(.lasso)
        case .laser: onSelectTool(.laser)
        case .undo: if canUndo() { onUndo() }
        case .colors6:
            if let first = quickColors.first {
                onSelectColor(first.inkColor)
            }
        }
        dismissWithAnimation()
    }

    private func dismissWithAnimation() {
        withAnimation(IBMotion.easeFast) {
            appeared = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            onDismiss()
        }
    }

    private func sectorForOffset(dx: CGFloat, dy: CGFloat) -> IBRadialSectorAction {
        var degrees = atan2(Double(dy), Double(dx)) * 180.0 / .pi + 90.0
        if degrees < 0 { degrees += 360.0 }
        let index = Int(((degrees + 22.5).truncatingRemainder(dividingBy: 360.0)) / 45.0) % 8
        return IBRadialSectorAction(rawValue: index) ?? .pen
    }

    /// 严格防裁切：确保整个 210pt 环形盘始终完整位于容器安全区内。
    private func clampedCenter(for point: CGPoint, in containerSize: CGSize) -> CGPoint {
        let margin = IBLayout.radialDiameter * 0.5 + 16
        let minX = min(margin, containerSize.width * 0.5)
        let maxX = max(containerSize.width - margin, containerSize.width * 0.5)
        let minY = min(margin, containerSize.height * 0.5)
        let maxY = max(containerSize.height - margin, containerSize.height * 0.5)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }
}

// MARK: - Apple 备忘录风格圆形深灰胶囊按钮与逼真矢量笔头

private struct IBRadialSmokedCapsuleButton: View {
    let icon: InkBridgeIconName
    let isHighlighted: Bool
    let accentTint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(isHighlighted ? IBRadialSmokedPalette.capsuleActiveFill : IBRadialSmokedPalette.capsuleFill)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isHighlighted ? accentTint.opacity(0.85) : Color.white.opacity(0.16),
                            lineWidth: isHighlighted ? 1.25 : 0.85
                        )
                )
                .frame(width: 34, height: 34)
                .shadow(color: Color.black.opacity(0.28), radius: 3, y: 1)

            InkBridgeIcon(
                icon,
                size: 17.5,
                color: isHighlighted ? Color.white : IBRadialSmokedPalette.primaryGlyph,
                strokeWidth: 1.95
            )
        }
    }
}

/// 逼真矢量笔头轮廓（对标 Apple 备忘录风格：深灰金属笔杆 + 真实着色笔尖 / 珊瑚粉橡皮头）。
private struct IBRadialRealisticToolGlyph: View {
    let sector: IBRadialSectorAction
    let eraserMode: IBEraserMode
    let inkColor: Color
    let isActive: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isActive ? IBRadialSmokedPalette.capsuleActiveFill : IBRadialSmokedPalette.capsuleFill.opacity(0.76))
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? Color.white.opacity(0.36) : Color.white.opacity(0.12),
                            lineWidth: isActive ? 1.15 : 0.75
                        )
                )
                .frame(width: 36, height: 36)

            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let cx = w * 0.5
                switch sector {
                case .pen:
                    drawRealisticPen(ctx: &ctx, cx: cx, h: h)
                case .pencil:
                    drawRealisticPencil(ctx: &ctx, cx: cx, h: h)
                case .highlighter:
                    drawRealisticHighlighter(ctx: &ctx, cx: cx, h: h)
                case .eraser:
                    drawRealisticEraser(ctx: &ctx, cx: cx, h: h)
                default:
                    break
                }
            }
            .frame(width: 30, height: 30)
            .rotationEffect(.degrees(isActive ? -8 : -16))
            .scaleEffect(isActive ? 1.07 : 1.0)
        }
    }

    private func drawRealisticPen(ctx: inout GraphicsContext, cx: CGFloat, h: CGFloat) {
        let tipTint = isActive ? inkColor : Color(red: 0.92, green: 0.28, blue: 0.28)
        // 细笔尖针
        var needle = Path()
        needle.move(to: CGPoint(x: cx, y: h * 0.10))
        needle.addLine(to: CGPoint(x: cx - 1.6, y: h * 0.24))
        needle.addLine(to: CGPoint(x: cx + 1.6, y: h * 0.24))
        needle.closeSubpath()
        ctx.fill(needle, with: .color(tipTint))

        // 锥形笔颈
        var cone = Path()
        cone.move(to: CGPoint(x: cx - 1.8, y: h * 0.24))
        cone.addLine(to: CGPoint(x: cx + 1.8, y: h * 0.24))
        cone.addLine(to: CGPoint(x: cx + 4.4, y: h * 0.48))
        cone.addLine(to: CGPoint(x: cx - 4.4, y: h * 0.48))
        cone.closeSubpath()
        ctx.fill(cone, with: .linearGradient(
            Gradient(colors: [Color(white: 0.34), Color(white: 0.16)]),
            startPoint: CGPoint(x: cx - 4, y: h * 0.35),
            endPoint: CGPoint(x: cx + 4, y: h * 0.35)
        ))

        // 色环装饰带
        let band = CGRect(x: cx - 4.5, y: h * 0.47, width: 9.0, height: 2.3)
        ctx.fill(Path(roundedRect: band, cornerRadius: 0.8), with: .color(tipTint))

        // 圆柱深灰金属笔身
        let barrel = CGRect(x: cx - 4.6, y: h * 0.56, width: 9.2, height: h * 0.36)
        ctx.fill(Path(roundedRect: barrel, cornerRadius: 1.8), with: .linearGradient(
            Gradient(colors: [Color(white: 0.28), Color(white: 0.13), Color(white: 0.22)]),
            startPoint: CGPoint(x: barrel.minX, y: barrel.midY),
            endPoint: CGPoint(x: barrel.maxX, y: barrel.midY)
        ))
        ctx.stroke(Path(roundedRect: barrel, cornerRadius: 1.8), with: .color(Color.white.opacity(0.22)), lineWidth: 0.6)
    }

    private func drawRealisticPencil(ctx: inout GraphicsContext, cx: CGFloat, h: CGFloat) {
        // 石墨铅芯尖
        var lead = Path()
        lead.move(to: CGPoint(x: cx, y: h * 0.11))
        lead.addLine(to: CGPoint(x: cx - 1.8, y: h * 0.25))
        lead.addLine(to: CGPoint(x: cx + 1.8, y: h * 0.25))
        lead.closeSubpath()
        ctx.fill(lead, with: .color(Color(white: 0.82)))

        // 削木锥面
        var wood = Path()
        wood.move(to: CGPoint(x: cx - 1.8, y: h * 0.25))
        wood.addLine(to: CGPoint(x: cx + 1.8, y: h * 0.25))
        wood.addLine(to: CGPoint(x: cx + 4.3, y: h * 0.48))
        wood.addLine(to: CGPoint(x: cx - 4.3, y: h * 0.48))
        wood.closeSubpath()
        ctx.fill(wood, with: .linearGradient(
            Gradient(colors: [Color(red: 0.78, green: 0.68, blue: 0.56), Color(red: 0.52, green: 0.44, blue: 0.36)]),
            startPoint: CGPoint(x: cx - 4, y: h * 0.36),
            endPoint: CGPoint(x: cx + 4, y: h * 0.36)
        ))

        // 六角深灰铅笔杆
        let body = CGRect(x: cx - 4.4, y: h * 0.47, width: 8.8, height: h * 0.45)
        ctx.fill(Path(roundedRect: body, cornerRadius: 1.5), with: .linearGradient(
            Gradient(colors: [Color(white: 0.36), Color(white: 0.20), Color(white: 0.28)]),
            startPoint: CGPoint(x: body.minX, y: body.midY),
            endPoint: CGPoint(x: body.maxX, y: body.midY)
        ))
        // 棱线高光
        var ridge = Path()
        ridge.move(to: CGPoint(x: cx - 1.4, y: body.minY))
        ridge.addLine(to: CGPoint(x: cx - 1.4, y: body.maxY))
        ctx.stroke(ridge, with: .color(Color.white.opacity(0.24)), lineWidth: 0.6)
    }

    private func drawRealisticHighlighter(ctx: inout GraphicsContext, cx: CGFloat, h: CGFloat) {
        let glowColor = Color(red: 0.98, green: 0.80, blue: 0.22)
        // 斜切荧光笔头
        var chisel = Path()
        chisel.move(to: CGPoint(x: cx - 3.6, y: h * 0.16))
        chisel.addLine(to: CGPoint(x: cx + 3.4, y: h * 0.26))
        chisel.addLine(to: CGPoint(x: cx + 3.4, y: h * 0.42))
        chisel.addLine(to: CGPoint(x: cx - 3.6, y: h * 0.42))
        chisel.closeSubpath()
        ctx.fill(chisel, with: .color(glowColor))

        // 笔颈
        let collar = CGRect(x: cx - 4.6, y: h * 0.41, width: 9.2, height: h * 0.10)
        ctx.fill(Path(roundedRect: collar, cornerRadius: 1.2), with: .color(Color(white: 0.26)))

        // 宽扁深灰荧光笔杆 + 荧光条
        let body = CGRect(x: cx - 5.2, y: h * 0.50, width: 10.4, height: h * 0.42)
        ctx.fill(Path(roundedRect: body, cornerRadius: 2.0), with: .linearGradient(
            Gradient(colors: [Color(white: 0.30), Color(white: 0.14)]),
            startPoint: CGPoint(x: body.minX, y: body.midY),
            endPoint: CGPoint(x: body.maxX, y: body.midY)
        ))
        let stripe = CGRect(x: cx - 5.2, y: h * 0.56, width: 10.4, height: 2.6)
        ctx.fill(Path(stripe), with: .color(glowColor.opacity(0.92)))
        ctx.stroke(Path(roundedRect: body, cornerRadius: 2.0), with: .color(Color.white.opacity(0.20)), lineWidth: 0.6)
    }

    private func drawRealisticEraser(ctx: inout GraphicsContext, cx: CGFloat, h: CGFloat) {
        // 珊瑚粉圆润橡皮头（对标 Apple 备忘录参考图）
        let rubberRect = CGRect(x: cx - 4.8, y: h * 0.15, width: 9.6, height: h * 0.34)
        let rubberPath = Path(roundedRect: rubberRect, cornerRadius: 3.4)
        ctx.fill(rubberPath, with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.99, green: 0.66, blue: 0.64),
                Color(red: 0.91, green: 0.49, blue: 0.48)
            ]),
            startPoint: CGPoint(x: rubberRect.minX, y: rubberRect.minY),
            endPoint: CGPoint(x: rubberRect.maxX, y: rubberRect.maxY)
        ))

        // 金属箍环
        let band = CGRect(x: cx - 5.0, y: h * 0.46, width: 10.0, height: 2.4)
        ctx.fill(Path(band), with: .color(Color(white: 0.55)))

        // 哑光黑橡皮套筒
        let sleeve = CGRect(x: cx - 5.0, y: h * 0.54, width: 10.0, height: h * 0.38)
        ctx.fill(Path(roundedRect: sleeve, cornerRadius: 2.0), with: .linearGradient(
            Gradient(colors: [Color(white: 0.28), Color(white: 0.12)]),
            startPoint: CGPoint(x: sleeve.minX, y: sleeve.midY),
            endPoint: CGPoint(x: sleeve.maxX, y: sleeve.midY)
        ))
        ctx.stroke(Path(roundedRect: sleeve, cornerRadius: 2.0), with: .color(Color.white.opacity(0.22)), lineWidth: 0.6)

        // 整笔 / 局部模式微识别横纹
        if eraserMode == .wholeStroke {
            var mark = Path()
            mark.move(to: CGPoint(x: cx - 2.6, y: h * 0.72))
            mark.addLine(to: CGPoint(x: cx + 2.6, y: h * 0.72))
            ctx.stroke(mark, with: .color(Color.white.opacity(0.55)), lineWidth: 1.1)
        }
    }
}

private struct IBRadialMiniChevron: Shape {
    let up: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if up {
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        return path
    }
}

// MARK: - 环形几何 Shape

private struct RadialSectorDividersShape: Shape {
    let sectorCount: Int
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let step = 360.0 / Double(sectorCount)
        for i in 0..<sectorCount {
            let angle = (Double(i) * step + step * 0.5 - 90.0) * .pi / 180.0
            let cosA = CGFloat(cos(angle))
            let sinA = CGFloat(sin(angle))
            path.move(to: CGPoint(x: center.x + cosA * innerRadius, y: center.y + sinA * innerRadius))
            path.addLine(to: CGPoint(x: center.x + cosA * outerRadius, y: center.y + sinA * outerRadius))
        }
        return path
    }
}

private struct RadialSectorWedgeShape: Shape {
    let centerAngleDegrees: Double
    let sectorSpanDegrees: Double
    let innerRadius: CGFloat
    let outerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let startAngle = Angle.degrees(centerAngleDegrees - sectorSpanDegrees * 0.5 - 90.0)
        let endAngle = Angle.degrees(centerAngleDegrees + sectorSpanDegrees * 0.5 - 90.0)

        path.addArc(center: center, radius: outerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.addArc(center: center, radius: innerRadius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        path.closeSubpath()
        return path
    }
}
