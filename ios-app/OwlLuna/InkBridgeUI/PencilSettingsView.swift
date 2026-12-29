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
                pressureCurveSection
                pencilProKeymapSection
                holdToSnapAndFeedbackSection
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .background(IBColor.surfaceSunken)
    }

    // MARK: 1. 压感灵敏度曲线

    private var pressureCurveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple Pencil 压感曲线")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                ForEach(Array(IBPressureCurve.allCases.enumerated()), id: \.element.id) { idx, curve in
                    let isSelected = store.pressureCurve == curve
                    Button {
                        store.pressureCurve = curve
                    } label: {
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

                    if idx < IBPressureCurve.allCases.count - 1 {
                        rowDivider
                    }
                }

                rowDivider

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
                    Slider(value: $store.inkStabilization, in: 0.0...1.0, step: 0.02)
                        .tint(IBColor.accent)
                        .frame(width: 150)
                    Text("\(Int(round(store.inkStabilization * 100)))%")
                        .font(IBFont.caption.monospacedDigit())
                        .foregroundStyle(IBColor.textSecondary)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }

    // MARK: 2. Apple Pencil Pro 手势

    private var holdToEraseHint: String {
        if store.pencilPreferences.effectiveSqueezeAction == .switchToEraser {
            return "轻捏已设为临时橡皮擦。即使关闭长捏，捏住笔杆仍可立即擦除。"
        }
        return "捏住笔杆立即擦除，松开恢复原工具。没落笔就松开，执行轻捏动作。"
    }

    private var holdToEraseRow: some View {
        HStack(spacing: 10) {
            keymapIconBadge(.eraserPartial)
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

    private var pencilProKeymapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apple Pencil Pro 手势")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                holdToEraseRow

                rowDivider

                HStack(spacing: 10) {
                    keymapIconBadge(.settings)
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

                rowDivider

                keymapActionRow(
                    icon: .squeeze,
                    title: "轻捏（Squeeze）",
                    hint: store.pencilPreferences.effectiveSqueezeAction == .switchToEraser
                        ? "捏住即擦，松开恢复原工具"
                        : "短暂轻捏笔杆后松开，执行所选动作",
                    selection: $store.pencilPreferences.squeezeAction,
                    disabled: store.pencilPreferences.followSystemSettings,
                    eraserLabel: "临时橡皮擦"
                )

                rowDivider

                keymapActionRow(
                    icon: .doubleTap,
                    title: "双击（Double-Tap）",
                    hint: "轻点 Apple Pencil 笔身下端两次",
                    selection: $store.pencilPreferences.doubleTapAction,
                    disabled: store.pencilPreferences.followSystemSettings
                )

                rowDivider

                keymapActionRow(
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

    // MARK: 3. 停顿图形吸附、悬停预览与触觉反馈

    private var holdToSnapAndFeedbackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图形吸附与反馈")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        keymapIconBadge(.ruler)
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
                        ForEach(PencilHoldSnapMode.allCases, id: \.self) { mode in
                            let isSelected = store.pencilPreferences.holdToSnapMode == mode
                            Button {
                                store.pencilPreferences.holdToSnapMode = mode
                            } label: {
                                Text(holdSnapLabel(mode))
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

                    if store.pencilPreferences.holdToSnapMode != .off {
                        HStack(spacing: 10) {
                            Text("停顿触发时长")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            Slider(value: $store.pencilPreferences.holdToSnapDelaySeconds, in: 0.2...1.5, step: 0.05)
                                .tint(IBColor.accent)
                            Text(String(format: "%.2f s", store.pencilPreferences.holdToSnapDelaySeconds))
                                .font(IBFont.caption.monospacedDigit())
                                .foregroundStyle(IBColor.textSecondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                rowDivider

                HStack(spacing: 10) {
                    keymapIconBadge(.hover)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("悬停笔尖预览")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("笔尖距屏幕 12 mm 内实时显示笔迹落点与粗细预览")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Toggle("悬停笔尖预览", isOn: $store.pencilPreferences.enableHoverPreview)
                        .labelsHidden()
                        .tint(IBColor.accent)
                        .scaleEffect(0.84)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                rowDivider

                HStack(spacing: 10) {
                    keymapIconBadge(.aiSpark)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Pencil 触觉反馈")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("轻捏呼出环形盘、图形吸附成直线与角度贴齐时轻微震动提示")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Toggle("触觉反馈", isOn: $store.pencilPreferences.enableHapticFeedback)
                        .labelsHidden()
                        .tint(IBColor.accent)
                        .scaleEffect(0.84)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }

    // MARK: 行视图辅助

    private func keymapActionRow(
        icon: InkBridgeIconName,
        title: String,
        hint: String,
        selection: Binding<PencilGestureAction>,
        disabled: Bool,
        eraserLabel: String = "切换橡皮擦"
    ) -> some View {
        HStack(spacing: 10) {
            keymapIconBadge(icon)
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
                        selection.wrappedValue = action
                    } label: {
                        HStack {
                            Text(actionChineseLabel(action, eraserLabel: eraserLabel))
                            if selection.wrappedValue == action {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(disabled ? "跟随系统" : actionChineseLabel(selection.wrappedValue, eraserLabel: eraserLabel))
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

    private func keymapIconBadge(_ icon: InkBridgeIconName) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(IBColor.surfaceSunken)
            InkBridgeIcon(icon, size: 18, color: IBColor.textSecondary)
        }
        .frame(width: 34, height: 34)
    }

    private var rowDivider: some View {
        Rectangle().fill(IBColor.line).frame(height: 1)
    }

    private func actionChineseLabel(_ action: PencilGestureAction, eraserLabel: String) -> String {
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

    private func holdSnapLabel(_ mode: PencilHoldSnapMode) -> String {
        switch mode {
        case .geometricShapes: return "完整几何图形"
        case .straightLinesOnly: return "仅直线与箭头"
        case .off: return "关闭吸附"
        }
    }
}
