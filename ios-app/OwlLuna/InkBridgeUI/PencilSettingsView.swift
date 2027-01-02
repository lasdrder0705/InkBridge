import SwiftUI
import InkBridgeKit

// MARK: - PencilSettingsView（Apple Pencil Pro 压感、轻捏、双击、长按与图形吸附设置）

/// 完整 Apple Pencil Pro 交互配置面板（1:1 对齐 `design/notability-design-system.css` `.ib-keymap` 规范）：
/// - 压感灵敏度曲线开关（标准 / 柔和 / 高灵敏 / 关闭压感等宽硬笔）
/// - 轻捏（Squeeze）动作映射（环形工具盘 / 跟随系统 / 临时橡皮 / 激光笔 / 触发 AI / 撤销等）
/// - 双击（Double-Tap）动作映射
/// - 空白处笔尖长按菜单动作映射
/// - 停顿图形吸附模式 + 停顿秒数滑块
/// - 悬停笔尖预览开关 & 触觉反馈开关
public struct PencilSettingsView: View {
    @Bindable public var store: InkBridgePreferencesStore

    public init(store: InkBridgePreferencesStore = .shared) {
        self.store = store
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PencilPressureCurveSectionView(store: store)
                PencilProKeymapSectionView(store: store)
                PencilRulerScaleSectionView(store: store)
                PencilHoldToSnapAndFeedbackSectionView(store: store)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .background(IBColor.surfaceSunken)
    }
}

// MARK: - 1. 压感灵敏度曲线（独立子视图）

private struct PencilPressureCurveSectionView: View {
    @Bindable var store: InkBridgePreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple Pencil 压感曲线")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(IBPressureCurve.allCases.enumerated()), id: \.element.id) { idx, curve in
                    PencilPressureCurveRow(
                        curve: curve,
                        isSelected: store.pressureCurve == curve
                    ) {
                        store.pressureCurve = curve
                    }
                    if idx < IBPressureCurve.allCases.count - 1 {
                        Rectangle().fill(IBColor.line).frame(height: 1)
                    }
                }

                Rectangle().fill(IBColor.line).frame(height: 1)

                PencilStabilizationRow(value: $store.inkStabilization)
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }
}

private struct PencilPressureCurveRow: View {
    let curve: IBPressureCurve
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(curve.chineseLabel)
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(curve.descriptionText)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
                if isSelected {
                    InkBridgeIcon(.check, size: 16, color: IBColor.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PencilStabilizationRow: View {
    @Binding var value: Double

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("稳手防抖（速度自适应）")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text("慢写更稳、快写低延迟，与笔刷弹窗双向实时同步")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer(minLength: 8)
            Slider(value: $value, in: 0.0...1.0, step: 0.02)
                .tint(IBColor.accent)
                .frame(width: 150)
            Text("\(Int(round(value * 100)))%")
                .font(IBFont.caption.monospacedDigit())
                .foregroundStyle(IBColor.textSecondary)
                .frame(width: 38, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - 2. Apple Pencil Pro 手势（独立子视图）

private struct PencilProKeymapSectionView: View {
    @Bindable var store: InkBridgePreferencesStore

    private var holdToEraseHint: String {
        if store.pencilPreferences.effectiveSqueezeAction == .switchToEraser {
            return "轻捏已设为临时橡皮擦。即使关闭长捏，捏住笔杆仍可立即擦除。"
        }
        return "捏住笔杆立即擦除，松开恢复原工具。没落笔就松开，执行轻捏动作。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple Pencil Pro 手势")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                holdToEraseRow
                Rectangle().fill(IBColor.line).frame(height: 1)
                followSystemRow
                Rectangle().fill(IBColor.line).frame(height: 1)
                PencilKeymapActionRowView(
                    icon: .squeeze,
                    title: "轻捏（Squeeze）",
                    hint: store.pencilPreferences.effectiveSqueezeAction == .switchToEraser
                        ? "捏住即擦，松开恢复原工具"
                        : "短暂轻捏笔杆后松开，执行所选动作",
                    selection: $store.pencilPreferences.squeezeAction,
                    disabled: store.pencilPreferences.followSystemSettings,
                    eraserLabel: "临时橡皮擦"
                )
                Rectangle().fill(IBColor.line).frame(height: 1)
                PencilKeymapActionRowView(
                    icon: .doubleTap,
                    title: "双击（Double-Tap）",
                    hint: "轻点 Apple Pencil 笔身下端两次",
                    selection: $store.pencilPreferences.doubleTapAction,
                    disabled: store.pencilPreferences.followSystemSettings
                )
                Rectangle().fill(IBColor.line).frame(height: 1)
                PencilKeymapActionRowView(
                    icon: .barrelRoll,
                    title: "空白处笔尖长按菜单",
                    hint: "笔尖按住画布空白区域呼出快捷操作",
                    selection: $store.pencilPreferences.longPressAction,
                    disabled: store.pencilPreferences.followSystemSettings
                )
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }

    private var holdToEraseRow: some View {
        HStack(spacing: 10) {
            PencilKeymapIconBadge(icon: .eraserPartial)
            VStack(alignment: .leading, spacing: 2) {
                Text("长捏笔杆临时擦除")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(holdToEraseHint)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("长捏笔杆临时擦除", isOn: $store.pencilPreferences.holdToEraseEnabled)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
                .accessibilityIdentifier("settings.pencil.holdToErase")
                .accessibilityHint(Text(holdToEraseHint))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var followSystemRow: some View {
        HStack(spacing: 10) {
            PencilKeymapIconBadge(icon: .settings)
            VStack(alignment: .leading, spacing: 2) {
                Text("跟随 iPadOS 系统 Apple Pencil 设置")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text("轻捏和双击跟随系统设置，长捏笔杆可单独开关")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer()
            Toggle("跟随系统", isOn: $store.pencilPreferences.followSystemSettings)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 2.5 直尺刻度基准（独立子视图）

private struct PencilRulerScaleSectionView: View {
    @Bindable var store: InkBridgePreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("直尺刻度基准")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(IBRulerScaleMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                    let isSelected = store.rulerScaleMode == mode
                    Button {
                        store.rulerScaleMode = mode
                    } label: {
                        HStack(spacing: 10) {
                            PencilKeymapIconBadge(icon: .ruler)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.chineseLabel)
                                    .font(IBFont.footnote)
                                    .fontWeight(.medium)
                                    .foregroundStyle(IBColor.textPrimary)
                                Text(mode.descriptionText)
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if isSelected {
                                InkBridgeIcon(.check, size: 16, color: IBColor.accent)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < IBRulerScaleMode.allCases.count - 1 {
                        Rectangle().fill(IBColor.line).frame(height: 1)
                    }
                }
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }
}

// MARK: - 3. 停顿图形吸附、悬停预览与触觉反馈（独立子视图）

private struct PencilHoldToSnapAndFeedbackSectionView: View {
    @Bindable var store: InkBridgePreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图形吸附与反馈")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                PencilHoldSnapControlsView(
                    mode: $store.pencilPreferences.holdToSnapMode,
                    delaySeconds: $store.pencilPreferences.holdToSnapDelaySeconds
                )
                Rectangle().fill(IBColor.line).frame(height: 1)
                PencilFeedbackToggleRow(
                    icon: .hover,
                    title: "悬停笔尖预览",
                    subtitle: "笔尖距屏幕 12 mm 内实时显示笔迹落点与粗细预览",
                    toggleLabel: "悬停笔尖预览",
                    isOn: $store.pencilPreferences.enableHoverPreview
                )
                Rectangle().fill(IBColor.line).frame(height: 1)
                PencilFeedbackToggleRow(
                    icon: .aiSpark,
                    title: "Apple Pencil 触觉反馈",
                    subtitle: "轻捏呼出环形盘、图形吸附成直线与角度贴齐时轻微震动提示",
                    toggleLabel: "触觉反馈",
                    isOn: $store.pencilPreferences.enableHapticFeedback
                )
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }
}

private struct PencilHoldSnapControlsView: View {
    @Binding var mode: PencilHoldSnapMode
    @Binding var delaySeconds: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PencilKeymapIconBadge(icon: .ruler)
                VStack(alignment: .leading, spacing: 2) {
                    Text("画完停顿自动图形吸附")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                    Text("画完直线、圆、椭圆、矩形、三角形或箭头后停笔即自动规整")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }
            }

            HStack(spacing: 2) {
                ForEach(PencilHoldSnapMode.allCases, id: \.self) { option in
                    let isSelected = mode == option
                    Button {
                        mode = option
                    } label: {
                        Text(Self.holdSnapLabel(option))
                            .font(IBFont.caption)
                            .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                    .fill(isSelected ? IBColor.surfaceRaised : .clear)
                                    .ibShadow(isSelected ? .sm : .xs)
                            )
                    }
                    .buttonStyle(.plain)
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

            if mode != .off {
                HStack(spacing: 10) {
                    Text("停顿触发时长")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Slider(value: $delaySeconds, in: 0.2...1.5, step: 0.05)
                        .tint(IBColor.accent)
                    Text(String(format: "%.2f s", delaySeconds))
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private static func holdSnapLabel(_ mode: PencilHoldSnapMode) -> String {
        switch mode {
        case .geometricShapes: return "完整几何图形"
        case .straightLinesOnly: return "仅直线与箭头"
        case .off: return "关闭吸附"
        }
    }
}

private struct PencilFeedbackToggleRow: View {
    let icon: InkBridgeIconName
    let title: String
    let subtitle: String
    let toggleLabel: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            PencilKeymapIconBadge(icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(subtitle)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer()
            Toggle(toggleLabel, isOn: $isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - 通用行视图组件（独立叶节点）

private struct PencilKeymapActionRowView: View {
    let icon: InkBridgeIconName
    let title: String
    let hint: String
    @Binding var selection: PencilGestureAction
    let disabled: Bool
    var eraserLabel: String = "切换橡皮擦"

    var body: some View {
        HStack(spacing: 10) {
            PencilKeymapIconBadge(icon: icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(disabled ? IBColor.textDisabled : IBColor.textPrimary)
                Text(hint)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer()
            Menu {
                ForEach(PencilGestureAction.allCases, id: \.self) { action in
                    Button {
                        selection = action
                    } label: {
                        HStack {
                            Text(Self.actionChineseLabel(action, eraserLabel: eraserLabel))
                            if selection == action {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(disabled ? "跟随系统" : Self.actionChineseLabel(selection, eraserLabel: eraserLabel))
                        .font(IBFont.caption)
                        .foregroundStyle(disabled ? IBColor.textDisabled : IBColor.textPrimary)
                    InkBridgeIcon(.chevronDown, size: 13, color: IBColor.textTertiary)
                }
                .padding(.leading, 11)
                .padding(.trailing, 8)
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
            .disabled(disabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }

    private static func actionChineseLabel(_ action: PencilGestureAction, eraserLabel: String) -> String {
        switch action {
        case .followSystem: return "跟随系统"
        case .showRadialPalette: return "环形工具盘"
        case .switchToEraser: return eraserLabel
        case .switchToPreviousTool: return "切换上个工具"
        case .toggleLaserPointer: return "激光笔"
        case .toggleTape: return "复习胶带"
        case .toggleAIAssistant: return "触发 AI 助手"
        case .undo: return "撤销"
        case .redo: return "重做"
        case .disabled: return "关闭"
        }
    }
}

private struct PencilKeymapIconBadge: View {
    let icon: InkBridgeIconName

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(IBColor.surfaceSunken)
            InkBridgeIcon(icon, size: 18, color: IBColor.textSecondary)
        }
        .frame(width: 34, height: 34)
    }
}
