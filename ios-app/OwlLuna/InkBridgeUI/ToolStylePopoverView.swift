import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - 弹窗参数快照模型

/// 工具样式弹窗绑定的书写笔刷状态。
public struct IBWritingStyleState: Codable, Equatable, Hashable, Sendable {
    public var brushKind: ToolBrushKind
    public var color: InkColor
    public var lineWidth: Double
    public var isPressureSensitive: Bool
    public var dashStyle: StrokeDashStyle

    public init(
        brushKind: ToolBrushKind = .ballpoint,
        color: InkColor = InkColor(hex: "#1E4FB8") ?? .notabilityBlue,
        lineWidth: Double = 2.0,
        isPressureSensitive: Bool = true,
        dashStyle: StrokeDashStyle = .solid
    ) {
        self.brushKind = brushKind
        self.color = color
        self.lineWidth = min(max(lineWidth, 0.3), 36.0)
        self.isPressureSensitive = isPressureSensitive
        self.dashStyle = dashStyle
    }

    init(slot: FavoriteToolSlot) {
        self.init(brushKind: slot.brushKind, color: slot.color, lineWidth: slot.lineWidth,
                  isPressureSensitive: slot.isPressureSensitive, dashStyle: slot.dashStyle)
    }

    var toolbarTool: IBEditorTool {
        switch brushKind {
        case .pencil: .pencil
        case .highlighter: .highlighter
        default: .pen
        }
    }

    public func toFavoriteSlot(label: String = "") -> FavoriteToolSlot {
        FavoriteToolSlot(
            label: label.isEmpty ? brushKind.fullChineseTitle : label,
            brushKind: brushKind,
            color: color,
            lineWidth: lineWidth,
            isPressureSensitive: isPressureSensitive,
            dashStyle: dashStyle
        )
    }
}

/// 橡皮擦工具配置状态。
public struct IBEraserStyleState: Equatable, Hashable, Sendable {
    public var mode: IBEraserMode
    public var size: Double
    public var highlighterOnly: Bool

    public init(mode: IBEraserMode = .wholeStroke, size: Double = 14.0, highlighterOnly: Bool = false) {
        self.mode = mode
        self.size = min(max(size, 4.0), 48.0)
        self.highlighterOnly = highlighterOnly
    }

    init(_ eraser: Eraser) {
        self.init(mode: eraser.kind == .part ? .partial : .wholeStroke,
                  size: eraser.width, highlighterOnly: eraser.highlighterOnly)
    }

    var eraser: Eraser {
        Eraser(kind: mode == .partial ? .part : .strokes,
               width: min(max(size, 4), 48), highlighterOnly: highlighterOnly)
    }
}

/// 复习胶带工具配置状态。
public struct IBTapeToolState: Equatable, Hashable, Sendable {
    public var style: TapeStyle
    public var bandWidth: Double

    public init(style: TapeStyle = .classicCream, bandWidth: Double = 32.0) {
        self.style = style
        self.bandWidth = min(max(bandWidth, 18.0), 72.0)
    }
}

// MARK: - ToolStylePopoverView（328pt 经典工具样式弹窗）

/// 严格 1:1 复刻 `design/design-tokens.json` 的 328pt 宽经典工具样式弹窗：
/// - 书写工具：Apple 原生压感开关（`UITouch.force` vs 等宽硬笔）、8 种 PencilKit 笔刷类型网格、
///   5 档快捷粗细点 + `0.3~36pt` 连续滑块、实线/虚线/点线、16 色精调色盘 + 原生 `UIColorPickerViewController` 全色域吸管 + 不透明度 + 一键收藏到左侧笔条。
/// - 橡皮：部分擦除 / 整笔擦除 + 仅擦荧光笔 + 尺寸调节。
/// - 胶带：4 种纹理样式 + 带宽滑块 + 全部揭晓 / 全部盖上。
/// - 激光笔：光点 / 拖尾双模式 + 5 色切换 + 外圈光晕 + 光斑直径。
public struct ToolStylePopoverView: View {
    public var activeTool: IBEditorTool
    @Binding public var writingStyle: IBWritingStyleState
    @Binding public var eraserStyle: IBEraserStyleState
    @Binding public var lassoMode: IBLassoSelectionMode
    @Binding public var tapeState: IBTapeToolState
    @Binding public var stickyNoteStyle: StickyNotePaperStyle
    @Binding public var laserSettings: LaserSettings
    public var canAddFavorite: Bool
    public var caretOffsetX: CGFloat?

    public var onAddToFavorites: () -> Void
    public var onLassoSendToAI: (() -> Void)?
    public var onClearCurrentLayer: (() -> Void)?
    public var onRevealAllTapes: () -> Void
    public var onCoverAllTapes: () -> Void
    public var onAddStickyNote: () -> Void
    public var onPeelAllStickyNotes: () -> Void
    public var onUnpeelAllStickyNotes: () -> Void

    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var showingSystemColorPicker = false
    @State private var justSavedFavorite = false

    public init(
        activeTool: IBEditorTool,
        writingStyle: Binding<IBWritingStyleState>,
        eraserStyle: Binding<IBEraserStyleState>,
        lassoMode: Binding<IBLassoSelectionMode> = .constant(.freeform),
        tapeState: Binding<IBTapeToolState>,
        stickyNoteStyle: Binding<StickyNotePaperStyle> = .constant(.warmButter),
        laserSettings: Binding<LaserSettings>,
        canAddFavorite: Bool = true,
        caretOffsetX: CGFloat? = nil,
        onAddToFavorites: @escaping () -> Void = {},
        onLassoSendToAI: (() -> Void)? = nil,
        onClearCurrentLayer: (() -> Void)? = nil,
        onRevealAllTapes: @escaping () -> Void = {},
        onCoverAllTapes: @escaping () -> Void = {},
        onAddStickyNote: @escaping () -> Void = {},
        onPeelAllStickyNotes: @escaping () -> Void = {},
        onUnpeelAllStickyNotes: @escaping () -> Void = {}
    ) {
        self.activeTool = activeTool
        self._writingStyle = writingStyle
        self._eraserStyle = eraserStyle
        self._lassoMode = lassoMode
        self._tapeState = tapeState
        self._stickyNoteStyle = stickyNoteStyle
        self._laserSettings = laserSettings
        self.canAddFavorite = canAddFavorite
        self.caretOffsetX = caretOffsetX
        self.onAddToFavorites = onAddToFavorites
        self.onLassoSendToAI = onLassoSendToAI
        self.onClearCurrentLayer = onClearCurrentLayer
        self.onRevealAllTapes = onRevealAllTapes
        self.onCoverAllTapes = onCoverAllTapes
        self.onAddStickyNote = onAddStickyNote
        self.onPeelAllStickyNotes = onPeelAllStickyNotes
        self.onUnpeelAllStickyNotes = onUnpeelAllStickyNotes
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch activeTool {
            case .pen, .pencil, .highlighter:
                writingContent
            case .eraser:
                eraserContent
            case .lasso:
                lassoContent
            case .tape:
                tapeContent
            case .stickyNote:
                stickyNoteContent
            case .laser:
                laserContent
            default:
                EmptyView()
            }
        }
        .padding(12)
        .frame(width: IBLayout.popoverWidth)
        .ibLiquidGlass(
            in: RoundedRectangle(cornerRadius: 22, style: .continuous),
            style: .regular,
            tint: nil,
            interactive: false
        )
        .overlay(alignment: .topLeading) {
            if let caretOffsetX {
                if #available(iOS 26.0, *) {
                    EmptyView()
                } else {
                    popoverCaret
                        .offset(x: min(max(caretOffsetX - 6, 18), IBLayout.popoverWidth - 30), y: -6)
                }
            }
        }
        .sheet(isPresented: $showingSystemColorPicker) {
            IBSystemColorPickerView(
                selectedColor: Binding(
                    get: { writingStyle.color.uiColor },
                    set: { uiColor in
                        writingStyle.color = InkColor(uiColor: uiColor)
                    }
                ),
                supportsAlpha: true
            )
            .ignoresSafeArea()
        }
    }

    private var popoverCaret: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(IBColor.surfaceRaised)
            .frame(width: 12, height: 12)
            .overlay(
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
            .rotationEffect(.degrees(45))
            .mask(
                Rectangle()
                    .frame(width: 20, height: 10)
                    .offset(y: -4)
            )
    }

    // MARK: 1. 书写工具（钢笔 / 铅笔 / 荧光笔 / 8 种 PencilKit 笔刷）

    private var writingContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题与 Apple 原生压感开关
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(writingStyle.brushKind.fullChineseTitle)
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(writingStyle.isPressureSensitive ? "Apple Pencil 压感变锋" : "等宽硬笔输出")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Text("压感")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Toggle("压感", isOn: $writingStyle.isPressureSensitive)
                        .labelsHidden()
                        .tint(IBColor.accent)
                        .scaleEffect(0.84)
                }
            }
            .padding(.bottom, 10)

            sectionDivider

            // 8 种 PencilKit 笔刷类型 4×2 网格
            let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(ToolBrushKind.allCases, id: \.self) { kind in
                    let isSelected = writingStyle.brushKind == kind
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        writingStyle.brushKind = kind
                    } label: {
                        VStack(spacing: 3) {
                            InkBridgeIcon(
                                kind.iconName,
                                size: 20,
                                color: isSelected ? IBColor.accent : IBColor.textSecondary
                            )
                            Text(kind.chineseLabel)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isSelected ? IBColor.accentSoft : .clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
                }
            }
            .padding(.vertical, 10)

            sectionDivider

            // 5 档快捷粗细点 + 0.3~36pt 连续滑块 + 实线/虚线/点线
            VStack(spacing: 10) {
                let presets: [Double] = writingStyle.brushKind == .highlighter
                    ? [6.0, 12.0, 18.0, 26.0, 34.0]
                    : [0.8, 1.4, 2.0, 3.2, 5.5]
                let dotSizes: [CGFloat] = [3.5, 5.5, 8.0, 11.0, 14.0]

                HStack(spacing: 4) {
                    ForEach(Array(presets.enumerated()), id: \.offset) { idx, presetWidth in
                        let isMatched = abs(writingStyle.lineWidth - presetWidth) < (writingStyle.brushKind == .highlighter ? 1.5 : 0.25)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            writingStyle.lineWidth = presetWidth
                        } label: {
                            Circle()
                                .fill(writingStyle.color.swiftUIColor)
                                .frame(width: dotSizes[idx], height: dotSizes[idx])
                                .frame(width: 28, height: 28)
                                .background(
                                    Circle()
                                        .fill(isMatched ? IBColor.accentSoft : .clear)
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(isMatched ? IBColor.accent : .clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: Circle(), prominent: true)
                        .accessibilityLabel("\(String(format: "%.1f", presetWidth)) 磅")
                    }

                    Slider(
                        value: Binding<Double>(
                            get: {
                                Double(PencilStrokeWidthMetrics.sliderValue(forWidth: CGFloat(writingStyle.lineWidth)))
                            },
                            set: { fraction in
                                let mapped = Double(PencilStrokeWidthMetrics.width(forSliderValue: CGFloat(fraction)))
                                writingStyle.lineWidth = (mapped * 10.0).rounded() / 10.0
                            }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(IBColor.accent)
                    .padding(.leading, 4)

                    Text(String(format: "%.1f pt", writingStyle.lineWidth))
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                        .frame(minWidth: 44, alignment: .trailing)
                }

                // 实线 / 虚线 / 点线分段控件
                HStack(spacing: 2) {
                    ForEach(StrokeDashStyle.allCases, id: \.self) { dash in
                        let isSelected = writingStyle.dashStyle == dash
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            writingStyle.dashStyle = dash
                        } label: {
                            LineStylePreview(dashStyle: dash)
                                .stroke(
                                    isSelected ? IBColor.textPrimary : IBColor.textSecondary,
                                    style: StrokeStyle(
                                        lineWidth: 2,
                                        lineCap: .round,
                                        dash: dash == .solid ? [] : (dash == .dashed ? [6, 5] : [0.5, 5])
                                    )
                                )
                                .frame(width: 36, height: 2)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                        .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                        .ibShadow(isSelected ? .sm : .xs)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                        .accessibilityLabel(dash == .solid ? "实线" : (dash == .dashed ? "虚线" : "点线"))
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.lineHairline, lineWidth: 1)
                )

                // 稳手防抖（0%–100%，实时同步至 Canvas 在线平滑）
                HStack(spacing: 8) {
                    Text("稳手防抖")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                        .frame(width: 50, alignment: .leading)
                    Slider(value: $prefs.inkStabilization, in: 0.0...1.0, step: 0.02)
                        .tint(IBColor.accent)
                    Text("\(Int(round(prefs.inkStabilization * 100)))%")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                        .frame(width: 38, alignment: .trailing)
                }

                // 停顿自动拉直图形快捷开关
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("停顿自动拉直图形")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("关闭可彻底防止写字停顿时误吸附形状")
                            .font(.system(size: 10.5))
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Toggle(
                        "停顿自动拉直图形",
                        isOn: Binding(
                            get: { prefs.pencilPreferences.holdToSnapMode != .off },
                            set: { enabled in
                                var next = prefs.pencilPreferences
                                next.holdToSnapMode = enabled ? .geometricShapes : .off
                                prefs.pencilPreferences = next
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.80)
                }
            }
            .padding(.vertical, 10)

            sectionDivider

            // 16 色精调色盘 + 不透明度 + 全色盘吸管 + 收藏按钮
            VStack(spacing: 10) {
                if writingStyle.brushKind == .highlighter {
                    HStack(spacing: 8) {
                        Text("荧光预设")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                        ForEach(IBPalette.highlighterColors) { swatch in
                            let isSelected = writingStyle.color.matchesRGB(swatch.inkColor)
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                writingStyle.color = swatch.inkColor
                            } label: {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(swatch.color)
                                    .frame(width: 36, height: 20)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(isSelected ? IBColor.accent : IBColor.lineHairline, lineWidth: isSelected ? 1.75 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 6, style: .continuous), prominent: true)
                            .accessibilityLabel(swatch.name)
                        }
                        Spacer()
                    }
                }

                let swatchColumns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 8)
                LazyVGrid(columns: swatchColumns, spacing: 8) {
                    ForEach(IBPalette.penColors) { swatch in
                        let isSelected = writingStyle.color.matchesRGB(swatch.inkColor)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            let keepAlpha = writingStyle.color.alpha
                            var next = swatch.inkColor
                            next.alpha = keepAlpha
                            writingStyle.color = next
                        } label: {
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Circle()
                                        .strokeBorder(swatch.isLight ? IBColor.lineStrong : Color.black.opacity(0.10), lineWidth: 1)
                                )
                                .overlay {
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(IBColor.surfaceRaised, lineWidth: 2)
                                            .padding(-2)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(swatch.color, lineWidth: 1.5)
                                                    .padding(-3.5)
                                            )
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: Circle(), prominent: true)
                        .accessibilityLabel(swatch.name)
                    }
                }

                // 不透明度连续滑块
                HStack(spacing: 8) {
                    Text("不透明度")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                        .frame(width: 50, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { writingStyle.color.alpha },
                            set: { writingStyle.color.alpha = $0 }
                        ),
                        in: 0.10...1.0,
                        step: 0.05
                    )
                    .tint(IBColor.accent)
                    Text("\(Int(round(writingStyle.color.alpha * 100)))%")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                        .frame(width: 38, alignment: .trailing)
                }

                // 全色盘（UIColorPickerViewController）+ Hex + 收藏到笔条
                HStack(spacing: 8) {
                    Button {
                        showingSystemColorPicker = true
                    } label: {
                        HStack(spacing: 7) {
                            ColorWheelRing()
                                .frame(width: 24, height: 24)
                            Text("全色盘")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textSecondary)
                            Text(writingStyle.color.rgbHexString)
                                .font(IBFont.mono(11))
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityLabel("打开全色域取色器与吸管")

                    Spacer()

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onAddToFavorites()
                        justSavedFavorite = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.2))
                            justSavedFavorite = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(
                                justSavedFavorite ? .check : .star,
                                size: 14,
                                color: justSavedFavorite ? IBColor.success : (canAddFavorite ? IBColor.textPrimary : IBColor.textDisabled)
                            )
                            Text(justSavedFavorite ? "已收藏" : "收藏到笔条")
                                .font(IBFont.caption)
                                .foregroundStyle(justSavedFavorite ? IBColor.success : (canAddFavorite ? IBColor.textPrimary : IBColor.textDisabled))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(IBColor.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: 7, style: .continuous), prominent: true)
                    .disabled(!canAddFavorite)
                }
            }
            .padding(.top, 10)
        }
    }

    // MARK: 2. 橡皮擦配置

    private var eraserContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("橡皮擦")
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)

            HStack(spacing: 2) {
                ForEach([IBEraserMode.wholeStroke, IBEraserMode.partial]) { mode in
                    let isSelected = eraserStyle.mode == mode
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        eraserStyle.mode = mode
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(
                                mode.iconName,
                                size: 17,
                                color: isSelected ? IBColor.textPrimary : IBColor.textSecondary
                            )
                            Text(mode == .wholeStroke ? "完整的（整笔）" : "不完整的（局部）")
                                .font(IBFont.caption)
                                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                .ibShadow(isSelected ? .sm : .xs)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            sectionDivider

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("橡皮尺寸")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Spacer()
                    Text("\(Int(round(eraserStyle.size))) pt")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                }

                HStack(spacing: 6) {
                    ForEach([6.0, 14.0, 28.0], id: \.self) { size in
                        let isSelected = abs(eraserStyle.size - size) < 2.5
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            eraserStyle.size = size
                        } label: {
                            let dotDiameter = min(max(size * 0.52 + 2.8, 6), 18)
                            Circle()
                                .strokeBorder(isSelected ? IBColor.accent : IBColor.textSecondary, lineWidth: 1.5)
                                .frame(width: dotDiameter, height: dotDiameter)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(isSelected ? IBColor.accentSoft : .clear))
                                .overlay(Circle().strokeBorder(isSelected ? IBColor.accent : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: Circle(), prominent: true)
                    }

                    Slider(value: $eraserStyle.size, in: 4...48, step: 1)
                        .tint(IBColor.accent)
                }
            }

            sectionDivider

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("仅擦除荧光笔")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                    Text("保留底层手写字迹，只清除荧光高亮")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
                Toggle("仅擦除荧光笔", isOn: $eraserStyle.highlighterOnly)
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.84)
            }
        }
    }

    // MARK: 3. 复习遮挡胶带配置

    private var tapeContent: some View {
        let styles: [TapeStyle] = [.classicCream, .blueprintGrid, .stripedAmber, .slateMinimal]
        return VStack(alignment: .leading, spacing: 12) {
            Text("记忆遮挡胶带")
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(styles, id: \.self) { style in
                    let isSelected = tapeState.style == style
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        tapeState.style = style
                    } label: {
                        VStack(spacing: 6) {
                            TapeTexturePreview(style: style)
                                .frame(height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                        .stroke(isSelected ? IBColor.accent : IBColor.lineHairline, lineWidth: isSelected ? 1.75 : 1)
                                )
                            Text(style.chineseLabel)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                        }
                        .padding(6)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
                }
            }

            sectionDivider

            HStack(spacing: 8) {
                Text("胶带宽度")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                Slider(value: $tapeState.bandWidth, in: 18...72, step: 2)
                    .tint(IBColor.accent)
                Text("\(Int(round(tapeState.bandWidth))) pt")
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(IBColor.textSecondary)
                    .frame(width: 40, alignment: .trailing)
            }

            sectionDivider

            HStack(spacing: 8) {
                Button(action: onRevealAllTapes) {
                    Text("全部揭晓")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))

                Button(action: onCoverAllTapes) {
                    Text("全部盖上")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accentSoft)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            }
        }
    }

    // MARK: 3b. 可揭开纸质便签配置（5 款纸墨质感色 + 贴出/全部揭开/全部盖回）

    private var stickyNoteContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("可揭开便签")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Text("在页上轻点或拖拽贴纸，点右下折角随时揭开")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
            }

            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(StickyNotePaperStyle.allCases) { style in
                    let isSelected = stickyNoteStyle == style
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        stickyNoteStyle = style
                    } label: {
                        VStack(spacing: 5) {
                            StickyNoteStyleSwatchPreview(style: style)
                                .frame(height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                        .stroke(isSelected ? IBColor.accent : style.borderSwiftUIColor, lineWidth: isSelected ? 1.85 : 1)
                                )
                            Text(style.chineseLabel)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isSelected ? IBColor.accentSoft : .clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
                    .accessibilityLabel(style.chineseLabel)
                }
            }

            sectionDivider

            HStack(spacing: 8) {
                Button(action: onAddStickyNote) {
                    Text("贴一张新便签")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accent)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
            }

            HStack(spacing: 8) {
                Button(action: onPeelAllStickyNotes) {
                    Text("全部揭开")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))

                Button(action: onUnpeelAllStickyNotes) {
                    Text("全部盖回")
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accentSoft)
                        )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            }
        }
    }

    // MARK: 4. 演示激光笔配置

    private var laserContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("演示激光笔")
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)

            HStack(spacing: 2) {
                ForEach(LaserPointerMode.allCases, id: \.self) { mode in
                    let isSelected = laserSettings.mode == mode
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        laserSettings.mode = mode
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(
                                mode == .dot ? .laserDot : .laserTrail,
                                size: 17,
                                color: isSelected ? IBColor.textPrimary : IBColor.textSecondary
                            )
                            Text(mode == .dot ? "光点模式" : "渐隐拖尾")
                                .font(IBFont.caption)
                                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                .ibShadow(isSelected ? .sm : .xs)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            sectionDivider

            HStack(spacing: 12) {
                Text("光斑颜色")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                Spacer()
                ForEach(IBPalette.laserColors) { swatch in
                    let isSelected = laserSettings.color.matchesRGB(swatch.inkColor)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        laserSettings.color = swatch.inkColor
                    } label: {
                        Circle()
                            .fill(swatch.color)
                            .frame(width: 24, height: 24)
                            .shadow(color: swatch.color.opacity(0.45), radius: 4, x: 0, y: 0)
                            .overlay {
                                if isSelected {
                                    Circle()
                                        .strokeBorder(IBColor.surfaceRaised, lineWidth: 2)
                                        .padding(-2)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(swatch.color, lineWidth: 1.5)
                                                .padding(-3.5)
                                        )
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: Circle(), prominent: true)
                    .accessibilityLabel(swatch.name)
                }
            }

            HStack(spacing: 8) {
                Text("光点直径")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                Slider(value: $laserSettings.dotDiameter, in: 6...32, step: 1)
                    .tint(IBColor.accent)
                Text("\(Int(round(laserSettings.dotDiameter))) pt")
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(IBColor.textSecondary)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }

    private var lassoContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("套索模式")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(lassoMode.hintText)
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
            }

            sectionDivider

            VStack(spacing: 6) {
                ForEach(IBLassoSelectionMode.allCases) { mode in
                    let isSelected = (lassoMode == mode)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        lassoMode = mode
                    } label: {
                        HStack(spacing: 10) {
                            InkBridgeIcon(
                                mode.iconName,
                                size: 19,
                                color: isSelected ? IBColor.accent : IBColor.textSecondary
                            )
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                    .fill(isSelected ? IBColor.accent.opacity(0.14) : IBColor.surfaceSunken)
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.chineseLabel)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                                Text(mode.detailDescription)
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.textTertiary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            if isSelected {
                                InkBridgeIcon(.check, size: 14, color: IBColor.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(isSelected ? IBColor.accent.opacity(0.45) : IBColor.lineHairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            if onLassoSendToAI != nil || onClearCurrentLayer != nil {
                sectionDivider
                HStack(spacing: 8) {
                    if let onLassoSendToAI {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onLassoSendToAI()
                        } label: {
                            HStack(spacing: 5) {
                                InkBridgeIcon(.aiSpark, size: 14, color: IBColor.accent)
                                Text("发给 AI")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(IBColor.accent)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.accentSoft)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if let onClearCurrentLayer {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onClearCurrentLayer()
                        } label: {
                            Text("清空当前层")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(IBColor.danger)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(IBColor.dangerSoft)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(IBColor.line)
            .frame(height: 1)
    }
}

// MARK: - 辅助矢量组件

private struct LineStylePreview: Shape {
    let dashStyle: StrokeDashStyle
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY))
        return path
    }
}

private struct ColorWheelRing: View {
    var body: some View {
        AngularGradient(
            colors: [
                IBColor.sRGB("#E0453A"),
                IBColor.sRGB("#F2C230"),
                IBColor.sRGB("#2E9E62"),
                IBColor.sRGB("#19A9C9"),
                IBColor.sRGB("#1E78FF"),
                IBColor.sRGB("#8A4FD8"),
                IBColor.sRGB("#C42F6B"),
                IBColor.sRGB("#E0453A")
            ],
            center: .center
        )
        .clipShape(Circle())
        .overlay(
            Circle()
                .fill(IBColor.surfaceRaised)
                .frame(width: 11, height: 11)
        )
    }
}

/// 便签 5 款纸张质感缩略预览块（含顶栏胶条、底纹线条与右下角小卷边）。
public struct StickyNoteStyleSwatchPreview: View {
    public let style: StickyNotePaperStyle

    public init(style: StickyNotePaperStyle) {
        self.style = style
    }

    public var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(style.paperSwiftUIColor))
            let headerH = size.height * 0.28
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: headerH)), with: .color(style.headerSwiftUIColor))

            if style.isGridPattern {
                var p = Path()
                var x: CGFloat = 8
                while x < size.width {
                    p.move(to: CGPoint(x: x, y: headerH))
                    p.addLine(to: CGPoint(x: x, y: size.height))
                    x += 8
                }
                var y: CGFloat = headerH + 8
                while y < size.height {
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: size.width, y: y))
                    y += 8
                }
                ctx.stroke(p, with: .color(style.ruleSwiftUIColor), lineWidth: 0.65)
            } else {
                var p = Path()
                var y: CGFloat = headerH + 8
                while y < size.height - 4 {
                    p.move(to: CGPoint(x: 4, y: y))
                    p.addLine(to: CGPoint(x: size.width - 4, y: y))
                    y += 8
                }
                ctx.stroke(p, with: .color(style.ruleSwiftUIColor), lineWidth: 0.7)
            }

            let c: CGFloat = min(9, size.width * 0.24)
            var fold = Path()
            fold.move(to: CGPoint(x: size.width, y: size.height - c))
            fold.addLine(to: CGPoint(x: size.width - c, y: size.height - c))
            fold.addLine(to: CGPoint(x: size.width - c, y: size.height))
            fold.closeSubpath()
            ctx.fill(fold, with: .color(style.foldBackSwiftUIColor))
        }
    }
}

/// 复习胶带 4 种花纹预览块（奶油斜纹 / 蓝图方格 / 琥珀条纹 / 青灰极简）。
public struct TapeTexturePreview: View {
    public let style: TapeStyle

    public init(style: TapeStyle) {
        self.style = style
    }

    public var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(style.baseFillColor))
            switch style {
            case .classicCream, .stripedAmber:
                var p = Path()
                var x: CGFloat = -size.height
                while x < size.width + size.height {
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x + size.height * 0.75, y: 0))
                    x += 12
                }
                ctx.stroke(p, with: .color(style.accentStripeColor.opacity(0.42)), lineWidth: 3.5)
            case .blueprintGrid:
                var p = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: size.height))
                    x += 10
                }
                var y: CGFloat = 0
                while y <= size.height {
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: size.width, y: y))
                    y += 10
                }
                ctx.stroke(p, with: .color(style.accentStripeColor.opacity(0.35)), lineWidth: 0.8)
            case .slateMinimal:
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height - 2.5))
                p.addLine(to: CGPoint(x: size.width, y: size.height - 2.5))
                ctx.stroke(p, with: .color(style.accentStripeColor.opacity(0.5)), lineWidth: 2.5)
            case .sageDot:
                var y: CGFloat = 6
                while y < size.height {
                    var x: CGFloat = 6
                    while x < size.width {
                        let dot = CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)
                        ctx.fill(Path(ellipseIn: dot), with: .color(style.accentStripeColor.opacity(0.5)))
                        x += 10
                    }
                    y += 10
                }
            }
        }
    }
}

// MARK: - 原生 UIColorPickerViewController（全色域 + 系统吸管）

public struct IBSystemColorPickerView: UIViewControllerRepresentable {
    @Binding public var selectedColor: UIColor
    public var supportsAlpha: Bool

    public init(selectedColor: Binding<UIColor>, supportsAlpha: Bool = true) {
        self._selectedColor = selectedColor
        self.supportsAlpha = supportsAlpha
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(selectedColor: $selectedColor)
    }

    public func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.selectedColor = selectedColor
        picker.supportsAlpha = supportsAlpha
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ uiViewController: UIColorPickerViewController, context: Context) {
        if uiViewController.selectedColor != selectedColor {
            uiViewController.selectedColor = selectedColor
        }
    }

    public final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        @Binding var selectedColor: UIColor

        init(selectedColor: Binding<UIColor>) {
            self._selectedColor = selectedColor
        }

        public func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            selectedColor = viewController.selectedColor
        }

        public func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            selectedColor = color
        }
    }
}
