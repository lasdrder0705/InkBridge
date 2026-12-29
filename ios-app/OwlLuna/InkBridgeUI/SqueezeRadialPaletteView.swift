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

// MARK: - SqueezeRadialPaletteView（210pt Apple Pencil Pro 轻捏环形快捷工具盘）

/// 锚定笔尖的 210pt 快捷工具盘，按住中央上下调笔宽，长按撤销后沿刻度滑动。
/// - 外圈 8 个 45° 扇区（钢笔 / 铅笔 / 荧光 / 橡皮 / 6 色快捷圆点 / 套索 / 激光 / 撤销）
/// - 支持点选与连贯滑动选中，带微触觉反馈与 `spring(response: 0.36, dampingFraction: 0.72)` 弹性动效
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

    // MARK: 环形主体（直径 210pt）

    private var radialWheel: some View {
        ZStack {
            sectors
                .opacity(readout == nil ? 1 : 0)
                .allowsHitTesting(readout == nil)
            switch readout {
            case .width(let width):
                IBRadialWidthMeter(width: width, color: currentColor).allowsHitTesting(false)
            case .history(let dial):
                IBRadialHistoryMeter(dial: dial).allowsHitTesting(false)
            case nil: EmptyView()
            }
            // Keep both touch surfaces mounted until release, including drags outside the wheel.
            pad(.width)
            pad(.history)
        }
        .frame(width: IBLayout.radialDiameter, height: IBLayout.radialDiameter)
        .background(Circle().fill(IBColor.glassStrong.opacity(0.72)))
        .ibLiquidGlass(in: Circle(), style: .regular, tint: nil, interactive: false)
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
        // Recheck on every tick. One coalesced Pencil sample may cover several steps.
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
            // 悬停/高亮扇区柔和蓝底
            if let highlighted = hoveredSector ?? currentMatchingSector {
                RadialSectorWedgeShape(
                    centerAngleDegrees: highlighted.angleDegrees,
                    sectorSpanDegrees: 45,
                    innerRadius: 43,
                    outerRadius: radius - 4
                )
                .fill(IBColor.accentSoft)
                .animation(IBMotion.easeFast, value: highlighted)
            }

            // 8 条环带分隔细线（仅 r=46 ~ r=98pt 区间）
            RadialSectorDividersShape(sectorCount: 8, innerRadius: 46, outerRadius: 98)
                .stroke(IBColor.line.opacity(0.9), lineWidth: 0.75)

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
            // 6 色快捷圆点（3×2 网格，每点 8pt，间距 4pt）
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(8), spacing: 4), count: 3),
                spacing: 4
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
                            .frame(width: 8, height: 8)
                            .overlay(
                                Circle()
                                    .stroke(Color.black.opacity(0.15), lineWidth: 0.5)
                            )
                            .overlay {
                                if isColorActive {
                                    Circle()
                                        .stroke(IBColor.glassStrong, lineWidth: 1.5)
                                        .padding(-1.5)
                                        .overlay(
                                            Circle()
                                                .stroke(swatch.color, lineWidth: 1.25)
                                                .padding(-2.75)
                                        )
                                }
                            }
                            .frame(width: 12, height: 12)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: Circle(), prominent: true)
                    .accessibilityLabel("切换笔色：\(swatch.name)")
                }
            }
            .frame(width: 44, height: 36)
        } else if let icon = sector.iconName {
            Button {
                triggerSector(sector)
            } label: {
                ZStack {
                    InkBridgeIcon(
                        sector == .eraser ? eraserMode.iconName : icon,
                        size: 21,
                        color: (isHovered || isCurrent) ? IBColor.accent : IBColor.textSecondary
                    )

                    if isCurrent {
                        Circle()
                            .fill(IBColor.accent)
                            .frame(width: 4, height: 4)
                            .offset(y: 15)
                    }
                }
                .frame(width: 40, height: 40)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: Circle(), prominent: true)
            .accessibilityLabel(sector == .eraser ? eraserMode.chineseLabel : sector.chineseLabel)
            .accessibilityHint(sector == .undo ? "长按后逆时针滑动撤销，顺时针重做" : "")
        }
    }

    private var centerDisc: some View {
        let previewSize = min(max(CGFloat(currentLineWidth) * 2.2 + 3.0, 4.5), 16.0)
        return Button {
            dismissWithAnimation()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IBColor.textTertiary)
                Text(String(format: "%.1f pt", currentLineWidth))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(IBColor.textPrimary)
                Circle()
                    .fill(currentColor.swiftUIColor)
                    .frame(width: previewSize, height: previewSize)
                    .overlay(Circle().stroke(Color.black.opacity(0.10), lineWidth: 0.5))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IBColor.textTertiary)
            }
            .frame(width: IBLayout.radialCenter, height: IBLayout.radialCenter)
            .background(Circle().fill(IBColor.surfaceRaised))
            .overlay(Circle().strokeBorder(IBColor.lineHairline, lineWidth: 1))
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
        // 0° 指向正上方（-Y），顺时针递增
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
