import InkBridgeKit
import SwiftUI

// MARK: - 克制纸墨液态玻璃实时语音悬浮微囊（零无意义 HUD、零 emoji、零焦点抢占）

/// 编辑器左下角常驻极简语音入口与实时协同微囊：
/// - 闲置态：单枚 34pt 清透玻璃触发胶囊 + 轻点可展开快捷口令输入框（安静环境或调试可直测「写个 1+2=3」立即落笔）；
/// - 活跃态：原位平滑展开为单行控制胶囊（实时 4 柱声纹 + 简短中文态 + 实时字幕开关 + 快捷口令 + 静音 + 扬声器 + 结束）；
/// - 字幕/操作提示：检测到人声或正在识别时实时呈现「你说的话 → 思考/执行 → 已落笔/已下发」；关闭字幕后仅隐藏正常字幕，始终保留真实报错与一键重试。
struct LiveVoiceFloatingPill: View {
    @Bindable var controller: LiveVoiceSessionController
    var compact: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showQuickInput: Bool = false
    @State private var quickCommandText: String = ""
    @FocusState private var isQuickInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 1. 错误提示条始终展示（不受关闭字幕影响），附带一键重试与关闭
            if let error = controller.lastError, !error.isEmpty {
                errorNoticeStrip(error)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let pipelineText = controller.pipelineProgressText, !pipelineText.isEmpty {
                // 1.5 多步/循环/自检流水线极简进度条（零 emoji、单行液态玻璃，附一键中止按钮）
                pipelineProgressStrip(pipelineText)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let hint = controller.activeActionHint, !hint.isEmpty {
                // 2. 动作与切换结果提示（如“已自动切至流式极速模式”“正在书写”“已落笔（12 笔）”）
                captionStrip(prefix: nil, text: hint, tint: IBColor.accent, translucent: false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if controller.isActive, controller.showSubtitles {
                // 3. 实时字幕微条：你说的话（半透明实时字幕）→ 思考中 → AI 回复
                if !controller.userLiveTranscript.isEmpty && (controller.isSpeechDetected || controller.state == .listening || controller.state == .thinking) {
                    captionStrip(
                        prefix: controller.state == .thinking ? "思考中" : "你",
                        text: controller.userLiveTranscript,
                        tint: controller.state == .thinking ? IBColor.accent : IBColor.aiCyan,
                        translucent: true
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !controller.assistantLiveTranscript.isEmpty {
                    captionStrip(
                        prefix: nil,
                        text: controller.assistantLiveTranscript,
                        tint: IBColor.textSecondary,
                        translucent: false
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if controller.state == .thinking {
                    captionStrip(
                        prefix: nil,
                        text: "正在思考并生成动作…",
                        tint: IBColor.accent,
                        translucent: true
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if controller.isSpeechDetected && !controller.isMuted {
                    captionStrip(
                        prefix: nil,
                        text: "正在识别你的语音…",
                        tint: IBColor.aiCyan,
                        translucent: true
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }

            // 4. 极简快捷口令输入条（仅由用户主动点开，提交后自动收起并释放焦点）
            if showQuickInput {
                quickCommandBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // 5. 主胶囊（单一持久玻璃表面原位平滑伸缩，严禁在 iPadOS 27 Metal/WKWebView 上拆建 .glassEffect 引发闪屏）
            mainCapsule
        }
        .onAppear {
            controller.syncSubtitlePreferenceFromStore()
        }
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.isActive)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.state)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.activeActionHint)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.userLiveTranscript)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.assistantLiveTranscript)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.showSubtitles)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.lastError)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: controller.pipelineProgressText)
        .animation(IBMotion.adaptive(IBMotion.easeFast, reduceMotion: reduceMotion), value: showQuickInput)
    }

    // MARK: - 单一持久液态玻璃主胶囊（零拆建、零背景闪白）

    private var isCapsuleExpanded: Bool {
        controller.isActive || controller.state == .connecting
    }

    private var mainCapsule: some View {
        Group {
            if isCapsuleExpanded {
                activeCapsuleContent
            } else {
                idleCapsuleContent
            }
        }
        .frame(height: 36)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(
                isCapsuleExpanded ? statusTintColor.opacity(0.32) : IBColor.lineHairline,
                lineWidth: 1
            )
        )
    }

    // MARK: - 闲置态内芯（融合极简快捷口令入口）

    private var idleCapsuleContent: some View {
        HStack(spacing: 0) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.toggleSession()
            } label: {
                HStack(spacing: 6) {
                    LiveVoiceMicGlyph(isMuted: false, color: IBColor.textPrimary)
                        .frame(width: 15, height: 15)
                    if !compact {
                        Text("实时语音")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textPrimary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, compact ? 10 : 12)
                .padding(.trailing, compact ? 8 : 10)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("开启实时语音看屏协同")

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                toggleQuickInput()
            } label: {
                LiveVoiceKeyboardGlyph(
                    color: showQuickInput ? IBColor.accent : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 30, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showQuickInput ? "收起快捷口令输入" : "展开快捷口令输入")
        }
    }

    // MARK: - 活跃态单行控制内芯

    private var activeCapsuleContent: some View {
        HStack(spacing: 6) {
            Button {
                if controller.state == .speaking {
                    controller.interruptNow()
                }
            } label: {
                HStack(spacing: 7) {
                    LiveVoiceMeterGlyph(
                        level: controller.isMuted ? 0 : controller.micLevel,
                        state: controller.state,
                        isWriting: controller.isWritingInk,
                        tint: statusTintColor
                    )
                    .frame(width: 18, height: 14)

                    Text(statusLabel)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.state == .speaking ? "轻点立即打断播报" : statusLabel)

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)

            // 实时字幕开关（会话中一键开关并同步持久化）
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.toggleSubtitles()
            } label: {
                LiveVoiceSubtitleGlyph(
                    isEnabled: controller.showSubtitles,
                    color: controller.showSubtitles ? IBColor.aiCyan : IBColor.textTertiary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(controller.showSubtitles ? IBColor.aiSoft : .clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.showSubtitles ? "关闭实时字幕" : "开启实时字幕")

            // 快捷口令输入开关
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                toggleQuickInput()
            } label: {
                LiveVoiceKeyboardGlyph(
                    color: showQuickInput ? IBColor.accent : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(showQuickInput ? IBColor.accentSoft : .clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showQuickInput ? "收起快捷口令输入" : "输入快捷口令")

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.toggleMute()
            } label: {
                LiveVoiceMicGlyph(
                    isMuted: controller.isMuted,
                    color: controller.isMuted ? IBColor.danger : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(controller.isMuted ? IBColor.dangerSoft : .clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isMuted ? "开启麦克风" : "麦克风静音")

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.toggleSpeaker()
            } label: {
                LiveVoiceSpeakerGlyph(
                    isMuted: controller.isSpeakerMuted,
                    color: controller.isSpeakerMuted ? IBColor.textTertiary : IBColor.textSecondary
                )
                .frame(width: 15, height: 15)
                .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isSpeakerMuted ? "开启语音播报" : "关闭语音播报")

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                isQuickInputFocused = false
                showQuickInput = false
                controller.stop()
            } label: {
                LiveVoiceStopGlyph(color: IBColor.danger)
                    .frame(width: 11, height: 11)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("结束实时语音协同")
        }
        .padding(.leading, 11)
        .padding(.trailing, 6)
    }

    // MARK: - 极简快捷口令输入条

    private var quickCommandBar: some View {
        let canSend = !quickCommandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 6) {
            TextField("输入口令，如：写个 1+2=3", text: $quickCommandText)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .textInputAutocapitalization(.never)
                .submitLabel(.send)
                .focused($isQuickInputFocused)
                .onSubmit { submitQuickCommand() }
                .frame(minWidth: 150, maxWidth: 230)

            Button {
                submitQuickCommand()
            } label: {
                LiveVoiceSendGlyph(color: canSend ? IBColor.surface : IBColor.textTertiary)
                    .frame(width: 12, height: 12)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(canSend ? IBColor.accent : IBColor.surfaceSunken))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("立即发送口令")

            Button {
                isQuickInputFocused = false
                showQuickInput = false
            } label: {
                InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起口令输入框")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 34)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(IBColor.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private func toggleQuickInput() {
        showQuickInput.toggle()
        if showQuickInput {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                isQuickInputFocused = true
            }
        } else {
            isQuickInputFocused = false
        }
    }

    private func submitQuickCommand() {
        let trimmed = quickCommandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        quickCommandText = ""
        isQuickInputFocused = false
        showQuickInput = false
        controller.sendQuickText(trimmed)
    }

    // MARK: - 单行克制字幕与错误提示条

    private func pipelineProgressStrip(_ text: String) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(IBColor.accent)
                .frame(width: 5, height: 5)
            Text(text)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.abortActivePipeline()
            } label: {
                Text("中止")
                    .font(IBFont.caption2)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("中止当前指令流水线")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .frame(maxWidth: 350, alignment: .leading)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .overlay(
            Capsule().stroke(IBColor.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private func captionStrip(prefix: String?, text: String, tint: Color, translucent: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            if let prefix, !prefix.isEmpty {
                Text(prefix)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text(text)
                .font(IBFont.caption)
                .foregroundStyle(translucent ? IBColor.textPrimary.opacity(0.84) : IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(maxWidth: 340, alignment: .leading)
        .ibLiquidGlass(in: Capsule(), style: .regular, interactive: false)
        .opacity(translucent ? 0.92 : 1.0)
    }

    private func errorNoticeStrip(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(IBColor.danger)
                .frame(width: 6, height: 6)
            Text(message)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                controller.retrySession()
            } label: {
                Text("重试")
                    .font(IBFont.caption2)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(IBColor.accentSoft))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("重试实时语音")
            Button {
                controller.dismissError()
            } label: {
                InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭语音提示")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .frame(maxWidth: 370, alignment: .leading)
        .ibLiquidGlass(in: RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous), style: .regular, interactive: false)
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.danger.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - 状态语义映射

    private var statusLabel: String {
        if controller.isTextOnlySession {
            switch controller.state {
            case .thinking: return "思考中"
            default: return controller.isWritingInk ? "落笔中" : "文字模式"
            }
        }
        if controller.isMuted { return "已静音" }
        if controller.isWritingInk { return "落笔中" }
        switch controller.state {
        case .connecting, .reconnecting: return "连接中"
        case .connected, .listening: return controller.isSpeechDetected ? "识别中" : "聆听中"
        case .thinking: return "思考中"
        case .speaking: return "播报中"
        case .idle, .disconnected, .failed: return "实时语音"
        }
    }

    private var statusTintColor: Color {
        if controller.isTextOnlySession { return IBColor.accent }
        if controller.isMuted { return IBColor.danger }
        if controller.isWritingInk { return IBColor.accent }
        switch controller.state {
        case .connecting, .reconnecting: return IBColor.warning
        case .connected, .listening, .speaking: return IBColor.aiCyan
        case .thinking: return IBColor.accent
        case .failed: return IBColor.danger
        case .idle, .disconnected: return IBColor.textTertiary
        }
    }
}

// MARK: - 定制线性矢量图标（24×24 viewBox，1.75pt 圆角描边，零 emoji）

private struct LiveVoiceMicGlyph: View {
    let isMuted: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.85 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var capsule = Path()
            capsule.addRoundedRect(
                in: CGRect(x: 9 * sx, y: 3.25 * sy, width: 6 * sx, height: 10.5 * sy),
                cornerSize: CGSize(width: 3 * sx, height: 3 * sy)
            )
            ctx.stroke(capsule, with: .color(color), style: stroke)

            var arc = Path()
            arc.addArc(
                center: CGPoint(x: 12 * sx, y: 11 * sy),
                radius: 6.2 * min(sx, sy),
                startAngle: .degrees(10),
                endAngle: .degrees(170),
                clockwise: false
            )
            ctx.stroke(arc, with: .color(color), style: stroke)

            var stem = Path()
            stem.move(to: CGPoint(x: 12 * sx, y: 17.2 * sy))
            stem.addLine(to: CGPoint(x: 12 * sx, y: 20.5 * sy))
            stem.move(to: CGPoint(x: 8.75 * sx, y: 20.5 * sy))
            stem.addLine(to: CGPoint(x: 15.25 * sx, y: 20.5 * sy))
            ctx.stroke(stem, with: .color(color), style: stroke)

            if isMuted {
                var slash = Path()
                slash.move(to: CGPoint(x: 4.25 * sx, y: 4.25 * sy))
                slash.addLine(to: CGPoint(x: 19.75 * sx, y: 19.75 * sy))
                ctx.stroke(slash, with: .color(color), style: stroke)
            }
        }
    }
}

private struct LiveVoiceSpeakerGlyph: View {
    let isMuted: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.85 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var bodyPath = Path()
            bodyPath.move(to: CGPoint(x: 4.5 * sx, y: 9.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 8.5 * sx, y: 9.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 13.5 * sx, y: 5.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 13.5 * sx, y: 18.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 8.5 * sx, y: 14.5 * sy))
            bodyPath.addLine(to: CGPoint(x: 4.5 * sx, y: 14.5 * sy))
            bodyPath.closeSubpath()
            ctx.stroke(bodyPath, with: .color(color), style: stroke)

            if isMuted {
                var xPath = Path()
                xPath.move(to: CGPoint(x: 16.5 * sx, y: 9.5 * sy))
                xPath.addLine(to: CGPoint(x: 20.5 * sx, y: 14.5 * sy))
                xPath.move(to: CGPoint(x: 20.5 * sx, y: 9.5 * sy))
                xPath.addLine(to: CGPoint(x: 16.5 * sx, y: 14.5 * sy))
                ctx.stroke(xPath, with: .color(color), style: stroke)
            } else {
                var wave = Path()
                wave.addArc(
                    center: CGPoint(x: 14 * sx, y: 12 * sy),
                    radius: 3.4 * min(sx, sy),
                    startAngle: .degrees(-48),
                    endAngle: .degrees(48),
                    clockwise: false
                )
                ctx.stroke(wave, with: .color(color), style: stroke)

                var outerWave = Path()
                outerWave.addArc(
                    center: CGPoint(x: 14 * sx, y: 12 * sy),
                    radius: 6.2 * min(sx, sy),
                    startAngle: .degrees(-44),
                    endAngle: .degrees(44),
                    clockwise: false
                )
                ctx.stroke(outerWave, with: .color(color), style: stroke)
            }
        }
    }
}

private struct LiveVoiceStopGlyph: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2.4, style: .continuous)
            .fill(color)
    }
}

/// 定制 24×24 实时字幕框矢量图标（零 emoji，关闭态附带对角斜线）。
private struct LiveVoiceSubtitleGlyph: View {
    let isEnabled: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.8 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var frame = Path()
            frame.addRoundedRect(
                in: CGRect(x: 3.0 * sx, y: 5.0 * sy, width: 18.0 * sx, height: 14.0 * sy),
                cornerSize: CGSize(width: 3.0 * sx, height: 3.0 * sy)
            )
            ctx.stroke(frame, with: .color(color), style: stroke)

            var lines = Path()
            lines.move(to: CGPoint(x: 6.5 * sx, y: 11.0 * sy))
            lines.addLine(to: CGPoint(x: 11.5 * sx, y: 11.0 * sy))
            lines.move(to: CGPoint(x: 14.0 * sx, y: 11.0 * sy))
            lines.addLine(to: CGPoint(x: 17.5 * sx, y: 11.0 * sy))
            lines.move(to: CGPoint(x: 6.5 * sx, y: 14.8 * sy))
            lines.addLine(to: CGPoint(x: 14.2 * sx, y: 14.8 * sy))
            ctx.stroke(lines, with: .color(color), style: stroke)

            if !isEnabled {
                var slash = Path()
                slash.move(to: CGPoint(x: 4.0 * sx, y: 4.0 * sy))
                slash.addLine(to: CGPoint(x: 20.0 * sx, y: 20.0 * sy))
                ctx.stroke(slash, with: .color(color), style: stroke)
            }
        }
    }
}

/// 定制 24×24 极简键盘口令图标（零 emoji）。
private struct LiveVoiceKeyboardGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 1.8 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var box = Path()
            box.addRoundedRect(
                in: CGRect(x: 2.8 * sx, y: 5.5 * sy, width: 18.4 * sx, height: 13.0 * sy),
                cornerSize: CGSize(width: 2.8 * sx, height: 2.8 * sy)
            )
            ctx.stroke(box, with: .color(color), style: stroke)

            var keys = Path()
            for x in [6.8, 10.3, 13.7, 17.2] {
                keys.move(to: CGPoint(x: x * sx, y: 9.8 * sy))
                keys.addLine(to: CGPoint(x: (x + 0.2) * sx, y: 9.8 * sy))
            }
            keys.move(to: CGPoint(x: 7.5 * sx, y: 14.4 * sy))
            keys.addLine(to: CGPoint(x: 16.5 * sx, y: 14.4 * sy))
            ctx.stroke(keys, with: .color(color), style: stroke)
        }
    }
}

/// 定制 24×24 向上发送箭头图标。
private struct LiveVoiceSendGlyph: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 24.0
            let sy = size.height / 24.0
            let stroke = StrokeStyle(lineWidth: 2.2 * min(sx, sy), lineCap: .round, lineJoin: .round)

            var arrow = Path()
            arrow.move(to: CGPoint(x: 12.0 * sx, y: 19.0 * sy))
            arrow.addLine(to: CGPoint(x: 12.0 * sx, y: 5.5 * sy))
            arrow.move(to: CGPoint(x: 6.5 * sx, y: 11.0 * sy))
            arrow.addLine(to: CGPoint(x: 12.0 * sx, y: 5.2 * sy))
            arrow.addLine(to: CGPoint(x: 17.5 * sx, y: 11.0 * sy))
            ctx.stroke(arrow, with: .color(color), style: stroke)
        }
    }
}

private struct LiveVoiceMeterGlyph: View {
    let level: Double
    let state: RealtimeConnectionState
    let isWriting: Bool
    let tint: Color

    var body: some View {
        let clamped = min(max(level, 0.0), 1.0)
        let activeBase: Double = {
            if isWriting { return 0.55 }
            switch state {
            case .speaking: return 0.72
            case .thinking: return 0.42
            case .connecting, .reconnecting: return 0.28
            default: return max(0.22, clamped)
            }
        }()
        let weights: [Double] = [0.58, 1.0, 0.76, 0.48]
        HStack(alignment: .center, spacing: 2.2) {
            ForEach(0..<4, id: \.self) { idx in
                let h = max(3.5, 13.5 * min(1.0, activeBase * weights[idx] + clamped * 0.35))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: 2.4, height: h)
            }
        }
        .animation(.easeOut(duration: 0.11), value: activeBase)
    }
}
