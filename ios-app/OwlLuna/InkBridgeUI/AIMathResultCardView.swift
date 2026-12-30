import SwiftUI
import UIKit
import WebKit
import InkBridgeKit

// MARK: - 单笔记对话协调器 SwiftUI 环境注入

extension EnvironmentValues {
    @Entry var noteAIConversationCoordinator: AIInkCaptureCoordinator? = nil
}

// MARK: - AI 悬浮结果卡状态

public enum AIMathCardViewState: Equatable {
    case hidden
    case loading(stageText: String)
    case result(AIAnalysisResult, elapsedSeconds: Double?)
    case error(String)
}

// MARK: - AI 近期记录轻量展示模型

public struct AIHistoryRecordItem: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var subtitle: String
    public var modeLabel: String
    public var createdAt: Date
    public var elapsedSeconds: Double?

    public init(
        id: UUID,
        title: String,
        subtitle: String,
        modeLabel: String,
        createdAt: Date,
        elapsedSeconds: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.modeLabel = modeLabel
        self.createdAt = createdAt
        self.elapsedSeconds = elapsedSeconds
    }
}

// MARK: - 1. 单行 32pt AI 意图切换与历史记录悬浮胶囊（仅 AI 开启时呈现）

public struct AIIntentControlPill: View {
    @Binding public var selectedMode: AITaskMode
    public var historyItems: [AIHistoryRecordItem]
    public var quickActionTitle: String?
    public var isTeachingActive: Bool
    public var onSelectMode: (AITaskMode) -> Void
    public var onRestoreHistoryItem: (UUID) -> Void
    public var onQuickAction: (() -> Void)?
    public var onTeach: (() -> Void)?

    @Environment(\.noteAIConversationCoordinator) private var envConversationCoordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showingHistoryPopover = false

    public init(
        selectedMode: Binding<AITaskMode>,
        historyItems: [AIHistoryRecordItem],
        quickActionTitle: String? = nil,
        isTeachingActive: Bool = false,
        onSelectMode: @escaping (AITaskMode) -> Void = { _ in },
        onRestoreHistoryItem: @escaping (UUID) -> Void = { _ in },
        onQuickAction: (() -> Void)? = nil,
        onTeach: (() -> Void)? = nil
    ) {
        self._selectedMode = selectedMode
        self.historyItems = Array(historyItems.prefix(24))
        self.quickActionTitle = quickActionTitle
        self.isTeachingActive = isTeachingActive
        self.onSelectMode = onSelectMode
        self.onRestoreHistoryItem = onRestoreHistoryItem
        self.onQuickAction = onQuickAction
        self.onTeach = onTeach
    }

    init(
        selectedMode: Binding<AITaskMode>,
        history: [AIInkSessionResult],
        quickActionTitle: String? = nil,
        isTeachingActive: Bool = false,
        onSelectMode: @escaping (AITaskMode) -> Void = { _ in },
        onRestoreHistory: @escaping (AIInkSessionResult) -> Void = { _ in },
        onQuickAction: (() -> Void)? = nil,
        onTeach: (() -> Void)? = nil
    ) {
        let recent = Array(history.prefix(24))
        self._selectedMode = selectedMode
        self.historyItems = recent.map { item in
            let summaryClean = AIMathPreviewSanitizer.clean(item.analysisResult.summary)
            let exprClean = AIMathPreviewSanitizer.clean(item.analysisResult.recognizedExpression)
            let subtitle = summaryClean.isEmpty ? exprClean : summaryClean
            let modeLabel = item.analysisResult.taskMode?.capsuleLabel
                ?? AIMathPreviewSanitizer.intentBadgeLabel(item.analysisResult.intent)
            return AIHistoryRecordItem(
                id: item.id,
                title: AIMathPreviewSanitizer.clean(item.title),
                subtitle: subtitle,
                modeLabel: modeLabel,
                createdAt: item.createdAt,
                elapsedSeconds: item.elapsedSeconds
            )
        }
        self.quickActionTitle = quickActionTitle
        self.isTeachingActive = isTeachingActive
        self.onSelectMode = onSelectMode
        self.onRestoreHistoryItem = { targetID in
            if let matched = recent.first(where: { $0.id == targetID }) {
                onRestoreHistory(matched)
            }
        }
        self.onQuickAction = onQuickAction
        self.onTeach = onTeach
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            pillRow(foldTeachIntoMore: horizontalSizeClass == .compact, foldSecondaryModes: false)
            pillRow(foldTeachIntoMore: true, foldSecondaryModes: false)
            pillRow(foldTeachIntoMore: true, foldSecondaryModes: true)
        }
        .padding(.horizontal, 5)
        .frame(height: 32)
        .ibLiquidGlass(in: Capsule(style: .continuous), style: .clear, tint: nil, interactive: true)
    }

    @ViewBuilder
    private func pillRow(foldTeachIntoMore: Bool, foldSecondaryModes: Bool) -> some View {
        let visibleModes: [AITaskMode] = foldSecondaryModes
            ? [.concise, .plotOnly, .detailed]
            : AITaskMode.capsuleModes
        let overflowModes: [AITaskMode] = foldSecondaryModes
            ? AITaskMode.capsuleModes.filter { !visibleModes.contains($0) }
            : []

        HStack(spacing: 3) {
            InkBridgeIcon(.aiSpark, size: 13.5, color: IBColor.aiCyan)
                .padding(.leading, 4)
                .padding(.trailing, 2)

            ForEach(visibleModes, id: \.self) { mode in
                modeButton(for: mode)
                if mode == .detailed, !foldTeachIntoMore, let onTeach {
                    teachButton(action: onTeach)
                }
            }

            if (foldTeachIntoMore && onTeach != nil) || !overflowModes.isEmpty {
                overflowMoreMenu(includeTeach: foldTeachIntoMore, overflowModes: overflowModes)
            }

            if let quickActionTitle, let onQuickAction {
                Rectangle()
                    .fill(IBColor.line)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                Button(action: onQuickAction) {
                    Text(quickActionTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IBColor.onAccent)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Capsule().fill(IBColor.accent))
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: Capsule(), prominent: true)
            }

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            historyToggleButton
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// 独立讲题入口（绝不修改 `selectedMode`、绝不替代 `onQuickAction`、绝不触发二次识别）。
    private func teachButton(action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 3.5) {
                InkBridgeIcon(
                    .aiTutor,
                    size: 12.5,
                    color: isTeachingActive ? IBColor.accent : IBColor.textSecondary
                )
                Text("讲题")
                    .font(.system(size: 12, weight: isTeachingActive ? .semibold : .medium))
                    .foregroundStyle(isTeachingActive ? IBColor.accent : IBColor.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(isTeachingActive ? IBColor.accentSoft : .clear)
            )
            .overlay(
                Capsule()
                    .strokeBorder(isTeachingActive ? IBColor.accentRing.opacity(0.65) : .clear, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Capsule(), prominent: true)
        .accessibilityLabel("进入实时 AI 讲题")
        .accessibilityIdentifier("ai.pill.teachButton")
    }

    private func overflowMoreMenu(includeTeach: Bool, overflowModes: [AITaskMode]) -> some View {
        Menu {
            if includeTeach, let onTeach {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onTeach()
                } label: {
                    Text(isTeachingActive ? "讲题（进行中）" : "讲题")
                }
            }
            if !overflowModes.isEmpty {
                if includeTeach && onTeach != nil {
                    Divider()
                }
                ForEach(overflowModes, id: \.self) { mode in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        selectedMode = mode
                        onSelectMode(mode)
                    } label: {
                        Text(selectedMode == mode ? "✓ \(mode.capsuleLabel)" : mode.capsuleLabel)
                    }
                }
            }
        } label: {
            InkBridgeIcon(
                .more,
                size: 13.5,
                color: isTeachingActive ? IBColor.accent : IBColor.textSecondary
            )
            .frame(width: 24, height: 24)
            .background(
                Capsule()
                    .fill(isTeachingActive ? IBColor.accentSoft : .clear)
            )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Capsule(), prominent: true)
        .accessibilityLabel("更多 AI 操作")
    }

    private var historyToggleButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if let coordinator = envConversationCoordinator, coordinator.boundNoteID != nil {
                if coordinator.isConversationDrawerOpen {
                    coordinator.closeConversationDrawer()
                } else {
                    coordinator.openConversationDrawer()
                }
            } else {
                showingHistoryPopover.toggle()
            }
        } label: {
            let boundCount = envConversationCoordinator?.conversations.count ?? 0
            let badgeCount = max(historyItems.count, boundCount)
            let isActive = showingHistoryPopover || (envConversationCoordinator?.isConversationDrawerOpen == true)
            HStack(spacing: 3) {
                InkBridgeIcon(
                    boundCount > 0 || envConversationCoordinator?.boundNoteID != nil ? .chat : .clock,
                    size: 13.5,
                    color: isActive
                        ? IBColor.accent
                        : (badgeCount == 0 ? IBColor.textTertiary : IBColor.textSecondary)
                )
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isActive ? IBColor.accent : IBColor.textTertiary)
                }
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 26)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(isActive ? IBColor.accentSoft : .clear)
            )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Capsule(), prominent: true)
        .accessibilityLabel("打开本笔记 AI 历史对话")
        .popover(isPresented: $showingHistoryPopover, arrowEdge: .top) {
            AIHistoryPopoverContent(
                items: historyItems,
                onSelect: { id in
                    showingHistoryPopover = false
                    onRestoreHistoryItem(id)
                }
            )
        }
    }

    private func modeButton(for mode: AITaskMode) -> some View {
        let isSelected = selectedMode == mode
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selectedMode = mode
            onSelectMode(mode)
        } label: {
            Text(mode.capsuleLabel)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    Capsule()
                        .fill(isSelected ? IBColor.accentSoft : .clear)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? IBColor.accentRing.opacity(0.65) : .clear, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: Capsule(), prominent: true)
        .accessibilityLabel("切换 AI 模式为\(mode.displayName)")
    }
}

private struct AIHistoryPopoverContent: View {
    let items: [AIHistoryRecordItem]
    let onSelect: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("近期解析记录")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Text("\(items.count) / 24")
                    .font(IBFont.caption2.monospacedDigit())
                    .foregroundStyle(IBColor.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(IBColor.line).frame(height: 1)

            if items.isEmpty {
                VStack(spacing: 6) {
                    InkBridgeIcon(.clock, size: 22, color: IBColor.textDisabled)
                    Text("暂无本次会话解析记录")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            historyRow(item)
                            if index < items.count - 1 {
                                Rectangle()
                                    .fill(IBColor.line)
                                    .frame(height: 1)
                                    .padding(.leading, 14)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
        }
        .frame(width: 296)
        .background(IBColor.surfaceRaised)
    }

    private func historyRow(_ item: AIHistoryRecordItem) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onSelect(item.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(item.modeLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(IBColor.accent)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                            .fill(IBColor.accentSoft)
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title.isEmpty ? "数学解析" : item.title)
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)

                    if !item.subtitle.isEmpty && item.subtitle != item.title {
                        Text(item.subtitle)
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Self.timeString(item.createdAt))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(IBColor.textTertiary)

                    if let elapsed = item.elapsedSeconds {
                        Text(String(format: "%.1f s", elapsed))
                            .font(.system(size: 10, weight: .regular).monospacedDigit())
                            .foregroundStyle(IBColor.textDisabled)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static func timeString(_ date: Date) -> String {
        let delta = max(0, Date().timeIntervalSince(date))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
        return timeFormatter.string(from: date)
    }
}

// MARK: - 2. 手写停顿倒计时环胶囊（立即发送 / 继续写 / 取消）

public struct AIHandwritingCountdownPill: View {
    public var remainingSeconds: Double
    public var totalSeconds: Double
    public var actionLabel: String
    public var onSendNow: () -> Void
    public var onContinueWriting: () -> Void
    public var onCancel: () -> Void

    public init(
        remainingSeconds: Double,
        totalSeconds: Double,
        actionLabel: String = "后识别",
        onSendNow: @escaping () -> Void = {},
        onContinueWriting: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {}
    ) {
        self.remainingSeconds = max(remainingSeconds, 0)
        self.totalSeconds = max(totalSeconds, 0.1)
        self.actionLabel = actionLabel
        self.onSendNow = onSendNow
        self.onContinueWriting = onContinueWriting
        self.onCancel = onCancel
    }

    public var body: some View {
        let progress = min(max(remainingSeconds / totalSeconds, 0), 1)
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(IBColor.line, lineWidth: 2.25)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(IBColor.aiCyan, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.1), value: progress)
            }
            .frame(width: 22, height: 22)

            HStack(spacing: 3) {
                Text(String(format: "%.1f s", remainingSeconds))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(IBColor.textPrimary)
                Text(actionLabel)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
            }

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 14)

            Button("立即发送", action: onSendNow)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IBColor.accent)
                .buttonStyle(.plain)
                .ibPencilHover(shape: Capsule())

            Button("继续写", action: onContinueWriting)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textSecondary)
                .buttonStyle(.plain)
                .ibPencilHover(shape: Capsule())

            Button(action: onCancel) {
                InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(IBColor.surfaceSunken))
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: Circle(), prominent: true)
            .accessibilityLabel("取消本次 AI 识别")
        }
        .padding(.leading, 5)
        .padding(.trailing, 6)
        .frame(height: 36)
        .ibLiquidGlass(in: Capsule(style: .continuous), style: .clear, tint: nil, interactive: true)
    }
}

// MARK: - 3. 手写区域识别框（带柔和青蓝扫描光带与四角圆点）

public struct AIRecognitionCaptureOverlay: View {
    public var rect: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scanProgress: CGFloat = -0.4

    public init(rect: CGRect) {
        self.rect = rect
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(IBColor.aiSoft)

            if !reduceMotion {
                LinearGradient(
                    colors: [.clear, IBColor.aiCyan.opacity(0.16), IBColor.aiLine],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: max(rect.height * 0.36, 18))
                .offset(y: scanProgress * rect.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onAppear {
                    scanProgress = -0.68
                    withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false)) {
                        scanProgress = 0.68
                    }
                }
            }

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(IBColor.aiLine, style: StrokeStyle(lineWidth: 1.25, dash: [6, 4]))

            // 四角锚点圆环
            cornerHandle.position(x: 0, y: 0)
            cornerHandle.position(x: rect.width, y: 0)
            cornerHandle.position(x: 0, y: rect.height)
            cornerHandle.position(x: rect.width, y: rect.height)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }

    private var cornerHandle: some View {
        Circle()
            .fill(IBColor.surfaceRaised)
            .frame(width: 8, height: 8)
            .overlay(Circle().stroke(IBColor.aiCyan, lineWidth: 1.5))
    }
}

// MARK: - 4. AIMathResultCardView（360pt 宽 AI 助手悬浮结果卡 + 离线 KaTeX/function-plot）

public struct AIMathResultCardView: View {
    public var state: AIMathCardViewState
    public var theme: AIMathCardTheme
    public var canRetry: Bool
    public var maxWidth: CGFloat
    public var maxWebHeight: CGFloat
    public var stageBounds: CGSize
    public var onPinToCanvas: (AIAnalysisResult, String) -> Void
    public var onPinStandaloneAsset: (AIAnalysisResult, AIStandaloneAsset) -> Void
    public var onCopyLatex: (String) -> Void
    public var onFollowUp: (String) -> Void
    public var onSwitchModeReanalyze: (AITaskMode) -> Void
    public var onReplaceHandwritingWithFormula: (AIAnalysisResult, AIStandaloneAsset) -> Void
    public var onTeachResult: ((AIAnalysisResult) -> Void)?
    public var onTeachFromStep: ((AIAnalysisResult, Int) -> Void)?
    public var onTeachAsset: ((AIAnalysisResult, AIStandaloneAsset) -> Void)?
    public var onResumeHistoryLesson: ((UUID) -> Void)?
    public var onTeachHistoryThread: ((NoteAIConversationThread) -> Void)?
    public var onRetry: () -> Void
    public var onClose: () -> Void

    @Environment(\.noteAIConversationCoordinator) private var envCoordinator
    @Environment(\.openCourseAuthoring) private var openCourseAuthoring
    private let explicitCoordinator: AIInkCaptureCoordinator?

    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var measuredWebHeight: CGFloat = 148
    @State private var liveParameterValues: [String: Double] = [:]
    @State private var liveGeometryState: GeometryState?
    @State private var copiedFeedback = false
    @State private var showingFollowUpInput = false
    @State private var followUpText = ""
    @State private var dragOffset: CGSize = .zero
    @GestureState private var liveDragDelta: CGSize = .zero

    public init(
        state: AIMathCardViewState,
        theme: AIMathCardTheme = .light,
        canRetry: Bool = true,
        maxWidth: CGFloat = IBLayout.aiCardWidth,
        maxWebHeight: CGFloat = 520,
        stageBounds: CGSize = .zero,
        onPinToCanvas: @escaping (AIAnalysisResult, String) -> Void = { _, _ in },
        onPinStandaloneAsset: @escaping (AIAnalysisResult, AIStandaloneAsset) -> Void = { _, _ in },
        onCopyLatex: @escaping (String) -> Void = { _ in },
        onFollowUp: @escaping (String) -> Void = { _ in },
        onSwitchModeReanalyze: @escaping (AITaskMode) -> Void = { _ in },
        onReplaceHandwritingWithFormula: @escaping (AIAnalysisResult, AIStandaloneAsset) -> Void = { _, _ in },
        onTeachResult: ((AIAnalysisResult) -> Void)? = nil,
        onTeachFromStep: ((AIAnalysisResult, Int) -> Void)? = nil,
        onTeachAsset: ((AIAnalysisResult, AIStandaloneAsset) -> Void)? = nil,
        onResumeHistoryLesson: ((UUID) -> Void)? = nil,
        onTeachHistoryThread: ((NoteAIConversationThread) -> Void)? = nil,
        onRetry: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.state = state
        self.theme = theme
        self.canRetry = canRetry
        self.maxWidth = maxWidth
        self.maxWebHeight = maxWebHeight
        self.stageBounds = stageBounds
        self.onPinToCanvas = onPinToCanvas
        self.onPinStandaloneAsset = onPinStandaloneAsset
        self.onCopyLatex = onCopyLatex
        self.onFollowUp = onFollowUp
        self.onSwitchModeReanalyze = onSwitchModeReanalyze
        self.onReplaceHandwritingWithFormula = onReplaceHandwritingWithFormula
        self.onTeachResult = onTeachResult
        self.onTeachFromStep = onTeachFromStep
        self.onTeachAsset = onTeachAsset
        self.onResumeHistoryLesson = onResumeHistoryLesson
        self.onTeachHistoryThread = onTeachHistoryThread
        self.onRetry = onRetry
        self.onClose = onClose
        self.explicitCoordinator = nil
    }

    init(
        state: AIMathCardViewState,
        theme: AIMathCardTheme = .light,
        canRetry: Bool = true,
        maxWidth: CGFloat = IBLayout.aiCardWidth,
        maxWebHeight: CGFloat = 520,
        stageBounds: CGSize = .zero,
        conversationCoordinator: AIInkCaptureCoordinator?,
        onPinToCanvas: @escaping (AIAnalysisResult, String) -> Void = { _, _ in },
        onPinStandaloneAsset: @escaping (AIAnalysisResult, AIStandaloneAsset) -> Void = { _, _ in },
        onCopyLatex: @escaping (String) -> Void = { _ in },
        onFollowUp: @escaping (String) -> Void = { _ in },
        onSwitchModeReanalyze: @escaping (AITaskMode) -> Void = { _ in },
        onReplaceHandwritingWithFormula: @escaping (AIAnalysisResult, AIStandaloneAsset) -> Void = { _, _ in },
        onTeachResult: ((AIAnalysisResult) -> Void)? = nil,
        onTeachFromStep: ((AIAnalysisResult, Int) -> Void)? = nil,
        onTeachAsset: ((AIAnalysisResult, AIStandaloneAsset) -> Void)? = nil,
        onResumeHistoryLesson: ((UUID) -> Void)? = nil,
        onTeachHistoryThread: ((NoteAIConversationThread) -> Void)? = nil,
        onRetry: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.state = state
        self.theme = theme
        self.canRetry = canRetry
        self.maxWidth = maxWidth
        self.maxWebHeight = maxWebHeight
        self.stageBounds = stageBounds
        self.onPinToCanvas = onPinToCanvas
        self.onPinStandaloneAsset = onPinStandaloneAsset
        self.onCopyLatex = onCopyLatex
        self.onFollowUp = onFollowUp
        self.onSwitchModeReanalyze = onSwitchModeReanalyze
        self.onReplaceHandwritingWithFormula = onReplaceHandwritingWithFormula
        self.onTeachResult = onTeachResult
        self.onTeachFromStep = onTeachFromStep
        self.onTeachAsset = onTeachAsset
        self.onResumeHistoryLesson = onResumeHistoryLesson
        self.onTeachHistoryThread = onTeachHistoryThread
        self.onRetry = onRetry
        self.onClose = onClose
        self.explicitCoordinator = conversationCoordinator
    }

    private var coordinator: AIInkCaptureCoordinator? {
        explicitCoordinator ?? envCoordinator
    }

    private var isDrawerOpen: Bool {
        coordinator?.isConversationDrawerOpen == true
    }

    private var shouldShowCard: Bool {
        state != .hidden || isDrawerOpen
    }

    private var isSideBySideDrawerLayout: Bool {
        guard isDrawerOpen, coordinator != nil else { return false }
        return stageBounds.width == 0 || stageBounds.width >= 680
    }

    private var activeResult: AIAnalysisResult? {
        if case .result(let result, _) = state { return result }
        return nil
    }

    private var effectiveDragOffset: CGSize {
        clampedDragOffset(CGSize(
            width: dragOffset.width + liveDragDelta.width,
            height: dragOffset.height + liveDragDelta.height
        ))
    }

    private func clampedDragOffset(_ candidate: CGSize) -> CGSize {
        let baseCardWidth = min(IBLayout.aiCardWidth, max(280, maxWidth))
        let totalWidth = baseCardWidth + (isSideBySideDrawerLayout ? 248 : 0)
        let minX: CGFloat = stageBounds.width > totalWidth + 32
            ? -(stageBounds.width - totalWidth - 30)
            : -520
        let maxX: CGFloat = 12
        let minY: CGFloat = -56
        let maxY: CGFloat = stageBounds.height > 260
            ? max(80, stageBounds.height - 260)
            : 420
        return CGSize(
            width: min(max(candidate.width, minX), maxX),
            height: min(max(candidate.height, minY), maxY)
        )
    }

    private var headerDragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($liveDragDelta) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                dragOffset = clampedDragOffset(CGSize(
                    width: dragOffset.width + value.translation.width,
                    height: dragOffset.height + value.translation.height
                ))
            }
    }

    public var body: some View {
        if shouldShowCard {
            let offset = effectiveDragOffset
            let cardWidth = min(IBLayout.aiCardWidth, max(280, maxWidth))
            let drawerWidth: CGFloat = 248
            let drawerMaxHeight = min(max(maxWebHeight + 48, 320), 560)

            HStack(alignment: .top, spacing: 0) {
                if isSideBySideDrawerLayout, let coordinator {
                    NoteAIConversationDrawerView(
                        coordinator: coordinator,
                        openCourseAuthoring: openCourseAuthoring,
                        compactMode: false,
                        maxHeight: drawerMaxHeight,
                        onResumeHistoryLesson: onResumeHistoryLesson,
                        onTeachHistoryThread: onTeachHistoryThread,
                        onDismissDrawer: { coordinator.closeConversationDrawer() }
                    )
                    .frame(width: drawerWidth)

                    Rectangle()
                        .fill(IBColor.line)
                        .frame(width: 1)
                }

                VStack(spacing: 0) {
                    cardHeader

                    if isDrawerOpen && !isSideBySideDrawerLayout, let coordinator {
                        NoteAIConversationDrawerView(
                            coordinator: coordinator,
                            openCourseAuthoring: openCourseAuthoring,
                            compactMode: true,
                            maxHeight: drawerMaxHeight,
                            onResumeHistoryLesson: onResumeHistoryLesson,
                            onTeachHistoryThread: onTeachHistoryThread,
                            onDismissDrawer: { coordinator.closeConversationDrawer() }
                        )
                    } else {
                        if let coordinator {
                            conversationTurnStrip(coordinator: coordinator)
                        }

                        switch state {
                        case .hidden:
                            emptyDrawerDetailView

                        case .loading(let stageText):
                            loadingSkeleton(stageText: stageText)

                        case .error(let message):
                            errorBody(message: message)

                        case .result(let result, _):
                            resultContentView(for: result)
                        }
                    }
                }
                .frame(width: cardWidth)
            }
            .background(IBColor.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
            .ibShadow(.popover)
            .environment(\.colorScheme, theme == .dark ? .dark : .light)
            .scaleEffect(liveDragDelta == .zero ? 1.0 : 1.006)
            .offset(x: offset.width, y: offset.height)
            .onChange(of: activeResult) { _, _ in
                liveParameterValues = [:]
                liveGeometryState = nil
                measuredWebHeight = 148
                showingFollowUpInput = false
            }
            .onChange(of: shouldShowCard) { _, visible in
                if !visible {
                    dragOffset = .zero
                }
            }
            .onChange(of: stageBounds) { _, _ in
                dragOffset = clampedDragOffset(dragOffset)
            }
        }
    }

    private var emptyDrawerDetailView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                InkBridgeIcon(.chat, size: 16, color: IBColor.accent)
                Text("本笔记 AI 对话已就绪")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
            }

            Text("在左侧选择历史对话继续追问，或直接在页面上圈选公式与手写表达式开启新对话。")
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let openCourseAuthoring {
                Button {
                    coordinator?.closeConversationDrawer()
                    openCourseAuthoring.perform()
                } label: {
                    HStack(spacing: 6) {
                        InkBridgeIcon(.aiSpark, size: 13.5, color: IBColor.accent)
                        Text(coordinator?.boundNoteKind == .htmlCourseware ? "切换到 AI 改课件" : "切换到 AI 开发工坊")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(IBColor.accent)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(IBColor.accentSoft))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func conversationTurnStrip(coordinator: AIInkCaptureCoordinator) -> some View {
        if let thread = coordinator.activeThread, !thread.turns.isEmpty {
            let currentTurn = thread.turns.first(where: { $0.id == coordinator.activeTurnID }) ?? thread.turns.last
            let currentAnchor = currentTurn?.anchor ?? thread.anchor
            if thread.turns.count > 1 || currentAnchor?.displayBadge != nil {
                HStack(spacing: 6) {
                    if thread.turns.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                                    let isSelected = turn.id == (currentTurn?.id)
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        coordinator.selectTurn(turn, in: thread, navigateToAnchor: false)
                                    } label: {
                                        Text("第\(index + 1)轮 · \(turn.taskMode.capsuleLabel)")
                                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                                            .lineLimit(1)
                                            .padding(.horizontal, 7)
                                            .frame(height: 22)
                                            .background(
                                                Capsule()
                                                    .fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    } else {
                        Text(AIMathPreviewSanitizer.clean(thread.displayTitle))
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }

                    if let anchor = currentAnchor, let badge = anchor.displayBadge {
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            coordinator.navigateToAnchor(anchor)
                        } label: {
                            HStack(spacing: 3) {
                                InkBridgeIcon(.pages, size: 11, color: IBColor.accent)
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(IBColor.accent)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(Capsule().fill(IBColor.accentSoft))
                        }
                        .buttonStyle(.plain)
                        .help("跳回当时提问的位置")
                        .accessibilityLabel("跳回提问位置 \(badge)")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(IBColor.surface)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(IBColor.line).frame(height: 1)
                }
            }
        }
    }

    @ViewBuilder
    private func resultContentView(for result: AIAnalysisResult) -> some View {
        let previewHTML = renderedHTML(for: result, parameterValues: nil)
        let previewAssets = standaloneAssets(for: result, includeFormulaAsset: false, parameterValues: nil)
        let shouldShowQuickBar = shouldDisplayQuickBar(for: result, assets: previewAssets)

        let extraChromeHeight: CGFloat = (showingFollowUpInput ? 48 : 0) + (shouldShowQuickBar ? 38 : 0)
        let adaptiveWebUpperBound = max(180, min(520, maxWebHeight - extraChromeHeight))

        AIMathCardWebView(
            html: previewHTML,
            baseURL: Bundle.main.resourceURL,
            strictOffline: prefs.offlineFirstMath,
            theme: cardTheme,
            geometrySpec: result.plotSpec?.geometrySpec,
            geometryCardID: coordinator?.activeTurnID?.uuidString ?? "floating-result-card",
            contentHeight: $measuredWebHeight,
            onPinAssetRequested: { assetID, bridgedParams in
                handlePinAssetRequest(assetID: assetID, bridgedParams: bridgedParams, result: result)
            },
            onPinFormulaRequested: { latex, isCorrection in
                handlePinFormulaRequest(latex: latex, isCorrection: isCorrection, result: result)
            },
            onParameterValuesChanged: { values in
                liveParameterValues = values
            },
            onGeometryStateChanged: { state in
                liveGeometryState = state
            }
        )
        .frame(height: min(max(measuredWebHeight, 104), adaptiveWebUpperBound))
        .background(IBColor.surfaceRaised)

        if showingFollowUpInput {
            followUpComposer
        }

        if shouldShowQuickBar {
            AIStandaloneAssetsQuickBar(
                assets: previewAssets,
                onPinAsset: { previewAsset in
                    handlePinAssetRequest(assetID: previewAsset.id, bridgedParams: nil, result: result)
                },
                onTeachAsset: onTeachAsset.map { handler in
                    { previewAsset in
                        let updatedAssets = standaloneAssets(
                            for: result,
                            includeFormulaAsset: false,
                            parameterValues: liveParameterValues.isEmpty ? nil : liveParameterValues
                        )
                        let resolved = updatedAssets.first(where: { $0.id == previewAsset.id }) ?? previewAsset
                        handler(result, resolved)
                    }
                }
            )
        }

        AIMathCardActionBar(
            result: result,
            assets: previewAssets,
            copiedFeedback: copiedFeedback,
            showingFollowUpInput: showingFollowUpInput,
            onPinFullCard: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let effectiveParams = liveParameterValues.isEmpty ? nil : liveParameterValues
                let pinHTML = renderedHTML(for: result, parameterValues: effectiveParams)
                onPinToCanvas(result, pinHTML)
            },
            onPinAssetID: { assetID in
                handlePinAssetRequest(assetID: assetID, bridgedParams: nil, result: result)
            },
            onPinFormula: {
                let targetLatex = preferredFormulaLatex(for: result)
                guard !targetLatex.isEmpty else { return }
                handlePinFormulaRequest(latex: targetLatex, isCorrection: false, result: result)
            },
            onReplaceHandwritingWithFormula: {
                let targetLatex = preferredFormulaLatex(for: result)
                guard !targetLatex.isEmpty else { return }
                let asset = AIMathCardRenderer.makeFormulaStandaloneAsset(
                    latex: targetLatex,
                    title: "印刷公式",
                    assetPaths: cardAssetPaths,
                    theme: cardTheme
                )
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onReplaceHandwritingWithFormula(result, asset)
            },
            onCopyLatex: {
                copyLatex(for: result)
            },
            onSwitchMode: { mode in
                UISelectionFeedbackGenerator().selectionChanged()
                onSwitchModeReanalyze(mode)
            },
            onToggleFollowUp: {
                withAnimation(IBMotion.springBase) {
                    showingFollowUpInput.toggle()
                }
            },
            onTeachResult: onTeachResult.map { handler in
                {
                    UISelectionFeedbackGenerator().selectionChanged()
                    handler(result)
                }
            },
            onTeachFromStep: onTeachFromStep.map { handler in
                { stepIdx in
                    UISelectionFeedbackGenerator().selectionChanged()
                    handler(result, stepIdx)
                }
            },
            onTeachAsset: onTeachAsset.map { handler in
                { asset in
                    UISelectionFeedbackGenerator().selectionChanged()
                    let updatedAssets = standaloneAssets(
                        for: result,
                        includeFormulaAsset: false,
                        parameterValues: liveParameterValues.isEmpty ? nil : liveParameterValues
                    )
                    let resolved = updatedAssets.first(where: { $0.id == asset.id }) ?? asset
                    handler(result, resolved)
                }
            }
        )
    }

    private func shouldDisplayQuickBar(for result: AIAnalysisResult, assets: [AIStandaloneAsset]) -> Bool {
        guard !assets.isEmpty, result.intent != .typeset else { return false }
        if assets.count > 1 { return true }
        // 单个函数图 / 几何图 / 变式题卡已提升为底部主按钮，避免出现三份重复放置按钮；仅单独表格保留轻快捷条
        return assets.first?.kind == .table
    }

    private func handlePinAssetRequest(
        assetID: String,
        bridgedParams: [String: Double]?,
        result: AIAnalysisResult
    ) {
        let effectiveParams = mergedParameterValues(bridged: bridgedParams)
        let includeFormula = (assetID == AIMathCardRenderer.formulaBlockAssetID) || (result.intent == .typeset)
        let updatedAssets = standaloneAssets(
            for: result,
            includeFormulaAsset: includeFormula,
            parameterValues: effectiveParams
        )
        if let matched = updatedAssets.first(where: { $0.id == assetID }) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onPinStandaloneAsset(result, matched)
        }
    }

    private func handlePinFormulaRequest(latex: String, isCorrection: Bool, result: AIAnalysisResult) {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = preferredFormulaLatex(for: result)
        let finalLatex = trimmed.isEmpty ? fallback : trimmed
        guard !finalLatex.isEmpty else { return }
        let asset = AIMathCardRenderer.makeFormulaStandaloneAsset(
            latex: finalLatex,
            title: isCorrection ? "订正公式" : "印刷公式",
            assetPaths: cardAssetPaths,
            theme: cardTheme
        )
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onPinStandaloneAsset(result, asset)
    }

    private func mergedParameterValues(bridged: [String: Double]?) -> [String: Double]? {
        if let bridged, !bridged.isEmpty {
            return bridged
        }
        return liveParameterValues.isEmpty ? nil : liveParameterValues
    }

    private func preferredFormulaLatex(for result: AIAnalysisResult) -> String {
        if result.intent == .typeset {
            let rec = result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rec.isEmpty { return rec }
        }
        let ans = result.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ans.isEmpty { return ans }
        return result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func copyLatex(for result: AIAnalysisResult) {
        let latexToCopy = [result.recognizedExpression, result.finalAnswerLatex]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        UIPasteboard.general.string = latexToCopy
        UISelectionFeedbackGenerator().selectionChanged()
        onCopyLatex(latexToCopy)
        copiedFeedback = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copiedFeedback = false
        }
    }

    // MARK: 卡片顶栏（44pt，唯一标题栏；HTML 内部 header 已关闭；除关闭按钮外全区按住可自由拖移）

    private var cardHeader: some View {
        HStack(spacing: 4) {
            if let coordinator, coordinator.boundNoteID != nil {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(IBMotion.springBase) {
                        if coordinator.isConversationDrawerOpen {
                            coordinator.closeConversationDrawer()
                        } else {
                            coordinator.openConversationDrawer()
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        InkBridgeIcon(
                            .chat,
                            size: 13.5,
                            color: isDrawerOpen ? IBColor.accent : IBColor.textSecondary
                        )
                        if !coordinator.conversations.isEmpty {
                            Text("\(coordinator.conversations.count)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(isDrawerOpen ? IBColor.accent : IBColor.textTertiary)
                        }
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isDrawerOpen ? IBColor.accentSoft : IBColor.surfaceSunken)
                    )
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: 7, style: .continuous), prominent: true)
                .accessibilityLabel("切换本笔记历史对话列表")
                .padding(.leading, 8)
            }

            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [IBColor.aiSoft, IBColor.accentSoft],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(IBColor.lineHairline, lineWidth: 1)
                        )
                    InkBridgeIcon(.aiSpark, size: 15, color: IBColor.accent)
                }
                .frame(width: 24, height: 24)

                Text(headerTitle)
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)

                Text(headerTag)
                    .font(IBFont.mono(10, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(IBColor.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )

                Spacer(minLength: 4)

                if case .result(_, let elapsed) = state, let elapsed {
                    Text(String(format: "%.1f s", elapsed))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(IBColor.textTertiary)
                }
            }
            .padding(.leading, (coordinator?.boundNoteID != nil) ? 4 : 12)
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(headerDragGesture)

            Button {
                coordinator?.closeConversationDrawer()
                onClose()
            } label: {
                InkBridgeIcon(.close, size: 15, color: IBColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: Circle(), prominent: true)
            .accessibilityLabel("关闭 AI 解析卡")
            .padding(.trailing, 8)
        }
        .frame(height: 44)
        .background(IBColor.surfaceRaised)
        .overlay(alignment: .bottom) {
            Rectangle().fill(IBColor.line).frame(height: 1)
        }
    }

    private var headerTitle: String {
        switch state {
        case .hidden: return "本笔记对话"
        case .loading: return "数学视觉解析"
        case .error: return "解析未完成"
        case .result(let result, _):
            switch result.intent {
            case .solve:
                return result.steps.isEmpty ? "极简结论" : "分步解答"
            case .plot:
                if result.plotSpec?.geometrySpec != nil {
                    return "动态几何"
                }
                let hasCurves = result.plotSpec?.curves.isEmpty == false
                return hasCurves ? "函数图像" : "几何图示"
            case .both:
                return "解答与图解"
            case .typeset:
                return "印刷公式"
            case .grade:
                return "作业批改"
            case .practice:
                return "同型变式"
            }
        }
    }

    private var headerTag: String {
        switch state {
        case .result(let result, _):
            switch result.intent {
            case .plot:
                return prefs.offlineFirstMath ? "离线绘图" : "交互绘图"
            case .typeset:
                return "LaTeX 排版"
            case .grade:
                return "逐行核查"
            case .practice:
                return "变式演练"
            case .solve, .both:
                return prefs.offlineFirstMath ? "KaTeX · 离线" : "KaTeX · 标准"
            }
        default:
            return prefs.offlineFirstMath ? "KaTeX · 离线" : "KaTeX · 标准"
        }
    }

    // MARK: 加载骨架态

    private func loadingSkeleton(stageText: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(IBColor.aiCyan)
                Text(stageText)
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textSecondary)
            }

            AISkeletonShimmerBar(height: 32, cornerRadius: IBRadius.lg)
            VStack(alignment: .leading, spacing: 8) {
                AISkeletonShimmerBar(width: 210, height: 14, cornerRadius: 5)
                AISkeletonShimmerBar(height: 22, cornerRadius: 6)
            }
            AISkeletonShimmerBar(height: 36, cornerRadius: IBRadius.md)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    // MARK: 错误态

    private func errorBody(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .fill(IBColor.dangerSoft)
                )

            HStack {
                if canRetry {
                    Button(action: onRetry) {
                        Text("重新识别")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.onAccent)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("请重新圈选或手写后再识别")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }

                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 14)
    }

    // MARK: 追问输入栏

    private var followUpComposer: some View {
        HStack(spacing: 8) {
            TextField("输入追问，如：求单调区间或换几何证法", text: $followUpText)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )
                .submitLabel(.send)
                .onSubmit(submitFollowUp)

            Button(action: submitFollowUp) {
                Text("发送")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? IBColor.textDisabled : IBColor.accent)
                    )
            }
            .buttonStyle(.plain)
            .disabled(followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(IBColor.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(IBColor.line).frame(height: 1)
        }
    }

    private func submitFollowUp() {
        let trimmed = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        followUpText = ""
        showingFollowUpInput = false
        onFollowUp(trimmed)
    }

    private var cardTheme: AIMathCardTheme {
        theme
    }

    private var cardAssetPaths: AIMathCardAssetPaths {
        AIMathCardAssetPaths.appBundle
    }

    private func renderedHTML(
        for result: AIAnalysisResult,
        parameterValues: [String: Double]?
    ) -> String {
        AIMathCardRenderer.renderHTML(
            result: result,
            assetPaths: cardAssetPaths,
            theme: cardTheme,
            includeActionBar: false,
            includeCardHeader: false,
            initialParameterValues: parameterValues
        )
    }

    private func standaloneAssets(
        for result: AIAnalysisResult,
        includeFormulaAsset: Bool,
        parameterValues: [String: Double]?
    ) -> [AIStandaloneAsset] {
        AIMathCardRenderer.extractStandaloneAssets(
            from: result,
            assetPaths: cardAssetPaths,
            theme: cardTheme,
            includeFormulaAsset: includeFormulaAsset,
            parameterValues: parameterValues,
            geometryState: liveGeometryState
        )
    }
}

// MARK: - 情境化精简底部操作栏（严格 ≤ 4 键，无重复关闭键）

private struct AIMathCardActionBar: View {
    let result: AIAnalysisResult
    let assets: [AIStandaloneAsset]
    let copiedFeedback: Bool
    let showingFollowUpInput: Bool
    let onPinFullCard: () -> Void
    let onPinAssetID: (String) -> Void
    let onPinFormula: () -> Void
    let onReplaceHandwritingWithFormula: () -> Void
    let onCopyLatex: () -> Void
    let onSwitchMode: (AITaskMode) -> Void
    let onToggleFollowUp: () -> Void
    var onTeachResult: (() -> Void)? = nil
    var onTeachFromStep: ((Int) -> Void)? = nil
    var onTeachAsset: ((AIStandaloneAsset) -> Void)? = nil

    private var hasSteps: Bool { !result.steps.isEmpty }

    private var primaryPlotAsset: AIStandaloneAsset? {
        assets.first(where: { $0.kind == .geometry || $0.kind == .functionPlot || $0.kind == .svgDiagram })
    }

    private var singlePracticeAsset: AIStandaloneAsset? {
        assets.count == 1 && assets.first?.kind == .practiceCard ? assets.first : nil
    }

    private var hasFormula: Bool {
        !result.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !result.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func plotPinTitle(for asset: AIStandaloneAsset) -> String {
        switch asset.kind {
        case .geometry: return "单放动态图"
        case .svgDiagram: return "单放几何图"
        case .functionPlot: return "单放函数图"
        case .table: return "单放表格"
        case .formulaBlock: return "单放公式"
        case .practiceCard: return "单放题卡"
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                contextualButtons
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(IBColor.surfaceSunken)
        .overlay(alignment: .top) {
            Rectangle().fill(IBColor.line).frame(height: 1)
        }
    }

    @ViewBuilder
    private var contextualButtons: some View {
        if result.intent == .typeset {
            actionButton(title: "贴印刷公式", icon: .pasteCanvas, prominent: true, action: onPinFormula)
            actionButton(title: "替换手写", icon: .aiSpark, tint: IBColor.aiCyan, action: onReplaceHandwritingWithFormula)
            copyButton
            teachActionControl
        } else if result.intent == .plot || (primaryPlotAsset != nil && !hasSteps && result.intent != .grade && result.intent != .practice) {
            if let plot = primaryPlotAsset {
                actionButton(
                    title: plotPinTitle(for: plot),
                    icon: .pasteCanvas,
                    prominent: true,
                    action: { onPinAssetID(plot.id) }
                )
                if let onTeachAsset {
                    actionButton(title: "讲这张图", icon: .aiTutor, tint: IBColor.accent, action: { onTeachAsset(plot) })
                }
            } else {
                teachActionControl
            }
            actionButton(title: "贴入完整卡", icon: .note, action: onPinFullCard)
            actionButton(title: "展开详解", icon: .aiSpark, action: { onSwitchMode(.detailed) })
            followUpButton
        } else if result.intent == .solve && !hasSteps && primaryPlotAsset == nil {
            actionButton(title: "展开详解", icon: .aiSpark, prominent: true, action: { onSwitchMode(.detailed) })
            teachActionControl
            if hasFormula {
                actionButton(title: "贴公式", icon: .pasteCanvas, action: onPinFormula)
            } else {
                actionButton(title: "贴入完整卡", icon: .pasteCanvas, action: onPinFullCard)
            }
            actionButton(title: "变式", icon: .plus, action: { onSwitchMode(.practice) })
            followUpButton
        } else if result.intent == .practice {
            if let practice = singlePracticeAsset {
                actionButton(title: "单放题卡", icon: .pasteCanvas, prominent: true, action: { onPinAssetID(practice.id) })
                actionButton(title: "贴入完整卡", icon: .note, action: onPinFullCard)
            } else {
                actionButton(title: "贴入完整卡", icon: .pasteCanvas, prominent: true, action: onPinFullCard)
                actionButton(title: "再出变式", icon: .plus, action: { onSwitchMode(.practice) })
            }
            teachActionControl
            copyButton
            followUpButton
        } else if result.intent == .grade {
            actionButton(title: "贴入完整卡", icon: .pasteCanvas, prominent: true, action: onPinFullCard)
            if let onTeachResult {
                actionButton(title: "讲错因", icon: .aiTutor, tint: IBColor.accent, action: onTeachResult)
            }
            actionButton(title: "展开详解", icon: .aiSpark, action: { onSwitchMode(.detailed) })
            followUpButton
        } else {
            if let plot = primaryPlotAsset, assets.count == 1 {
                actionButton(
                    title: plotPinTitle(for: plot),
                    icon: .pasteCanvas,
                    prominent: true,
                    action: { onPinAssetID(plot.id) }
                )
                actionButton(title: "贴入完整卡", icon: .note, action: onPinFullCard)
            } else {
                actionButton(title: "贴入完整卡", icon: .pasteCanvas, prominent: true, action: onPinFullCard)
                if hasFormula {
                    actionButton(title: "贴公式", icon: .text, action: onPinFormula)
                }
            }
            teachActionControl
            copyButton
            followUpButton
        }
    }

    @ViewBuilder
    private var teachActionControl: some View {
        if result.steps.count > 1, let onTeachFromStep {
            Menu {
                if let onTeachResult {
                    Button("讲这道题（从头）", action: onTeachResult)
                }
                if let plot = primaryPlotAsset, let onTeachAsset {
                    Button("讲这张图") { onTeachAsset(plot) }
                }
                Divider()
                ForEach(Array(result.steps.enumerated()), id: \.offset) { idx, step in
                    let cleanTitle = AIMathPreviewSanitizer.clean(step.title)
                    let label = cleanTitle.isEmpty ? "从第 \(idx + 1) 步讲" : "从第 \(idx + 1) 步讲 · \(cleanTitle)"
                    Button(label) {
                        onTeachFromStep(idx)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    InkBridgeIcon(.aiTutor, size: 13.5, color: IBColor.accent)
                    Text("讲这道题")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(IBColor.accent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(IBColor.accentSoft.opacity(0.65))
                )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 7, style: .continuous), prominent: true)
        } else if let onTeachResult {
            actionButton(
                title: result.intent == .grade ? "讲错因" : "讲这道题",
                icon: .aiTutor,
                tint: IBColor.accent,
                action: onTeachResult
            )
        } else if let plot = primaryPlotAsset, let onTeachAsset {
            actionButton(
                title: "讲这张图",
                icon: .aiTutor,
                tint: IBColor.accent,
                action: { onTeachAsset(plot) }
            )
        }
    }

    private var copyButton: some View {
        actionButton(
            title: copiedFeedback ? "已复制" : "复制 LaTeX",
            icon: copiedFeedback ? .check : .copy,
            tint: copiedFeedback ? IBColor.success : IBColor.textSecondary,
            action: onCopyLatex
        )
    }

    private var followUpButton: some View {
        actionButton(
            title: "追问",
            icon: .chat,
            tint: showingFollowUpInput ? IBColor.accent : IBColor.textSecondary,
            action: onToggleFollowUp
        )
    }

    private func actionButton(
        title: String,
        icon: InkBridgeIconName,
        prominent: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let fg = prominent ? IBColor.accent : (tint ?? IBColor.textSecondary)
        return Button(action: action) {
            HStack(spacing: 4) {
                InkBridgeIcon(icon, size: 13.5, color: fg)
                Text(title)
                    .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .padding(.horizontal, prominent ? 9 : 7)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(prominent ? IBColor.accentSoft : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: 7, style: .continuous), prominent: prominent)
    }
}

// MARK: - 多元素一键单放快捷条（仅多资产或独立表格时呈现，零重复拥挤）

private struct AIStandaloneAssetsQuickBar: View {
    let assets: [AIStandaloneAsset]
    let onPinAsset: (AIStandaloneAsset) -> Void
    var onTeachAsset: ((AIStandaloneAsset) -> Void)? = nil

    var body: some View {
        let sameKindCounts = Dictionary(grouping: assets, by: \.kind).mapValues(\.count)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("单放元素")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .padding(.leading, 2)

                ForEach(assets) { asset in
                    let hasDuplicates = (sameKindCounts[asset.kind] ?? 0) > 1
                    Button {
                        onPinAsset(asset)
                    } label: {
                        HStack(spacing: 4) {
                            InkBridgeIcon(.pasteCanvas, size: 12, color: IBColor.accent)
                            Text(chipTitle(for: asset, includeDetail: hasDuplicates))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(IBColor.accent)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(Capsule().fill(IBColor.accentSoft))
                        .overlay(Capsule().stroke(IBColor.accentRing.opacity(0.6), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: Capsule(), prominent: true)
                    .help("将「\(asset.title)」单独放到页面上")

                    if let onTeachAsset,
                       asset.kind == .geometry || asset.kind == .functionPlot || asset.kind == .svgDiagram {
                        Button {
                            onTeachAsset(asset)
                        } label: {
                            HStack(spacing: 3.5) {
                                InkBridgeIcon(.aiTutor, size: 11.5, color: IBColor.textSecondary)
                                Text("讲这张图")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(IBColor.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Capsule().fill(IBColor.surfaceSunken))
                        }
                        .buttonStyle(.plain)
                        .ibPencilHover(shape: Capsule(), prominent: true)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(IBColor.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(IBColor.line).frame(height: 1)
        }
    }

    private func chipTitle(for asset: AIStandaloneAsset, includeDetail: Bool) -> String {
        let base: String
        switch asset.kind {
        case .functionPlot: base = "单放函数图"
        case .svgDiagram: base = "单放几何图"
        case .geometry: base = "单放动态图"
        case .table: base = "单放表格"
        case .formulaBlock: base = "单放公式"
        case .practiceCard: base = "单放题卡"
        }
        guard includeDetail else { return base }
        let trimmed = asset.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        let short = trimmed.count > 8 ? String(trimmed.prefix(8)) + "…" : trimmed
        return "\(base) · \(short)"
    }
}

// MARK: - 历史记录预览文本清洗（零原始 ASCII 数学符号泄漏）

private enum AIMathPreviewSanitizer {
    static func intentBadgeLabel(_ intent: AIAnalysisIntent) -> String {
        switch intent {
        case .solve: return "解答"
        case .plot: return "画图"
        case .both: return "图解"
        case .typeset: return "排版"
        case .grade: return "批改"
        case .practice: return "变式"
        }
    }

    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 0. 彻底剥离全部数学定界符与常见排版控制词（$$ / $ / \( / \) / \[ / \]）
        let delimiterRemovals: [(String, String)] = [
            ("$$", ""),
            ("$", ""),
            (#"\("#, ""),
            (#"\)"#, ""),
            (#"\["#, ""),
            (#"\]"#, ""),
            (#"\left"#, ""),
            (#"\right"#, ""),
            (#"\displaystyle"#, ""),
            (#"\textstyle"#, ""),
            (#"\scriptstyle"#, ""),
            (#"\,"#, " "),
            (#"\;"#, " "),
            (#"\:"#, " "),
            (#"\!"#, "")
        ]
        for (old, new) in delimiterRemovals {
            text = text.replacingOccurrences(of: old, with: new)
        }

        // 1. 保留 \text{...} / \mathrm{...} / \operatorname{...} 等文本包裹内容
        text = unwrapTextWrappers(in: text)

        // 2. 先转换 \frac / \dfrac / \tfrac / \cfrac，避免后续剥离失真
        text = replaceLatexFractions(in: text)

        // 3. 转换 \sqrt{...} 为根号符号
        text = replaceLatexSquareRoots(in: text)

        // 4. 转换完整上标（^0–^9, ^-, ^+, ^n, ^x）与数字下标（_0–_9）
        text = replaceSuperscriptsAndSubscripts(in: text)

        // 5. 保留常见数学函数名并转换符号为标准 Unicode
        let replacements: [(String, String)] = [
            (#"\ln"#, "ln"),
            (#"\log"#, "log"),
            (#"\exp"#, "exp"),
            (#"\sin"#, "sin"),
            (#"\cos"#, "cos"),
            (#"\tan"#, "tan"),
            (#"\cot"#, "cot"),
            (#"\sec"#, "sec"),
            (#"\csc"#, "csc"),
            (#"\lim"#, "lim"),
            (#"\max"#, "max"),
            (#"\min"#, "min"),
            (#"\times"#, "×"),
            (#"\cdot"#, "·"),
            (#"\div"#, "÷"),
            (#"\pm"#, "±"),
            (#"\mp"#, "∓"),
            (#"\circ"#, "°"),
            (#"\leq"#, "≤"),
            (#"\le"#, "≤"),
            (#"\geq"#, "≥"),
            (#"\ge"#, "≥"),
            (#"\neq"#, "≠"),
            (#"\ne"#, "≠"),
            (#"\approx"#, "≈"),
            (#"\infty"#, "∞"),
            (#"\pi"#, "π"),
            (#"\theta"#, "θ"),
            (#"\alpha"#, "α"),
            (#"\beta"#, "β"),
            (#"\gamma"#, "γ"),
            (#"\delta"#, "δ"),
            (#"\Delta"#, "Δ"),
            (#"\lambda"#, "λ"),
            (#"\mu"#, "μ"),
            (#"\sigma"#, "σ"),
            (#"\omega"#, "ω"),
            (#"\phi"#, "φ"),
            (#"\rightarrow"#, "→"),
            (#"\to"#, "→"),
            (#"\Rightarrow"#, "⇒"),
            (#"\Leftrightarrow"#, "⇔"),
            ("<=", "≤"),
            (">=", "≥"),
            ("!=", "≠"),
            ("->", "→")
        ]
        for (old, new) in replacements {
            text = text.replacingOccurrences(of: old, with: new)
        }

        // 6. 清理残余 LaTeX 控制词、定界符与花括号，避免历史预览泄漏原始语法
        if text.contains(#"\"#) || text.contains("{") || text.contains("}") || text.contains("^") || text.contains("_") || text.contains("$") {
            text = text
                .replacingOccurrences(of: #"\\[A-Za-z]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"[\{\}\^_\\$]"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            text = text
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text.count > 30 ? String(text.prefix(30)) + "…" : text
    }

    private static let vulgarFractions: [String: String] = [
        "1/2": "½", "1/3": "⅓", "2/3": "⅔", "1/4": "¼", "3/4": "¾",
        "1/5": "⅕", "2/5": "⅖", "3/5": "⅗", "4/5": "⅘",
        "1/6": "⅙", "5/6": "⅚", "1/8": "⅛", "3/8": "⅜", "5/8": "⅝", "7/8": "⅞"
    ]

    private static let superscriptDigits: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "n": "ⁿ", "x": "ˣ"
    ]

    private static let subscriptDigits: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉"
    ]

    private static func unwrapTextWrappers(in input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\\(?:text|textrm|mathrm|mathbf|mathit|operatorname|mbox)\{([^{}]+)\}"#
        ) else {
            return input
        }
        var current = input
        for _ in 0..<2 {
            let ns = current as NSString
            let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { break }
            for match in matches.reversed() {
                let inner = ns.substring(with: match.range(at: 1))
                if let range = Range(match.range, in: current) {
                    current.replaceSubrange(range, with: inner)
                }
            }
        }
        return current
    }

    private static func replaceLatexFractions(in input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\\(?:d|t|c)?frac\{([^{}]+)\}\{([^{}]+)\}"#) else {
            return input
        }
        var current = input
        for _ in 0..<2 {
            let ns = current as NSString
            let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { break }
            for match in matches.reversed() {
                let rawNum = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawDen = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                let formatted: String
                if let vulgar = vulgarFractions["\(rawNum)/\(rawDen)"] {
                    formatted = vulgar
                } else {
                    let numPart = needsGrouping(rawNum) ? "(\(rawNum))" : rawNum
                    let denPart = needsGrouping(rawDen) ? "(\(rawDen))" : rawDen
                    formatted = "\(numPart)⁄\(denPart)"
                }
                if let range = Range(match.range, in: current) {
                    current.replaceSubrange(range, with: formatted)
                }
            }
        }
        return current
    }

    private static func needsGrouping(_ token: String) -> Bool {
        token.contains("+") || token.contains("-") || token.contains(" ")
    }

    private static func replaceLatexSquareRoots(in input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\\sqrt\{([^{}]+)\}"#) else {
            return input
        }
        var current = input
        let ns = current as NSString
        let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = inner.count <= 2 && !needsGrouping(inner) ? "√\(inner)" : "√(\(inner))"
            if let range = Range(match.range, in: current) {
                current.replaceSubrange(range, with: replacement)
            }
        }
        return current
    }

    private static func replaceSuperscriptsAndSubscripts(in input: String) -> String {
        var current = input
        if let braceSup = try? NSRegularExpression(pattern: #"\^\{([0-9+\-nx]+)\}"#) {
            current = mapCapturedCharacters(in: current, regex: braceSup, table: superscriptDigits)
        }
        if let singleSup = try? NSRegularExpression(pattern: #"\^([0-9+\-nx])"#) {
            current = mapCapturedCharacters(in: current, regex: singleSup, table: superscriptDigits)
        }
        if let braceSub = try? NSRegularExpression(pattern: #"_\{([0-9]+)\}"#) {
            current = mapCapturedCharacters(in: current, regex: braceSub, table: subscriptDigits)
        }
        if let singleSub = try? NSRegularExpression(pattern: #"_([0-9])"#) {
            current = mapCapturedCharacters(in: current, regex: singleSub, table: subscriptDigits)
        }
        return current
    }

    private static func mapCapturedCharacters(
        in input: String,
        regex: NSRegularExpression,
        table: [Character: Character]
    ) -> String {
        var current = input
        let ns = current as NSString
        let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let captured = ns.substring(with: match.range(at: 1))
            let mapped = String(captured.map { table[$0] ?? $0 })
            if let range = Range(match.range, in: current) {
                current.replaceSubrange(range, with: mapped)
            }
        }
        return current
    }
}

// MARK: - 离线 WKWebView 渲染容器（加载 Bundle.main 的 katex 与 function-plot）

private final class WeakAICardScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var coordinator: AIMathCardWebView.Coordinator?

    init(coordinator: AIMathCardWebView.Coordinator) {
        self.coordinator = coordinator
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        coordinator?.handleScriptMessage(message)
    }
}

public struct AIMathCardWebView: UIViewRepresentable {
    public let html: String
    public let baseURL: URL?
    public var strictOffline: Bool = true
    public var theme: AIMathCardTheme = .light
    public var geometrySpec: GeometrySpec? = nil
    public var geometryCardID: String = "floating-card"
    @Binding public var contentHeight: CGFloat
    public var onPinAssetRequested: ((String, [String: Double]?) -> Void)?
    public var onPinFormulaRequested: ((String, Bool) -> Void)?
    public var onParameterValuesChanged: (([String: Double]) -> Void)?
    public var onGeometryStateChanged: ((GeometryState) -> Void)?

    public init(
        html: String,
        baseURL: URL?,
        strictOffline: Bool = true,
        theme: AIMathCardTheme = .light,
        geometrySpec: GeometrySpec? = nil,
        geometryCardID: String = "floating-card",
        contentHeight: Binding<CGFloat>,
        onPinAssetRequested: ((String, [String: Double]?) -> Void)? = nil,
        onPinFormulaRequested: ((String, Bool) -> Void)? = nil,
        onParameterValuesChanged: (([String: Double]) -> Void)? = nil,
        onGeometryStateChanged: ((GeometryState) -> Void)? = nil
    ) {
        self.html = html
        self.baseURL = baseURL
        self.strictOffline = strictOffline
        self.theme = theme
        self.geometrySpec = geometrySpec
        self.geometryCardID = geometryCardID
        self._contentHeight = contentHeight
        self.onPinAssetRequested = onPinAssetRequested
        self.onPinFormulaRequested = onPinFormulaRequested
        self.onParameterValuesChanged = onParameterValuesChanged
        self.onGeometryStateChanged = onGeometryStateChanged
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            contentHeight: $contentHeight,
            strictOffline: strictOffline,
            geometrySpec: geometrySpec,
            geometryCardID: geometryCardID,
            onPinAssetRequested: onPinAssetRequested,
            onPinFormulaRequested: onPinFormulaRequested,
            onParameterValuesChanged: onParameterValuesChanged,
            onGeometryStateChanged: onGeometryStateChanged
        )
    }

    public func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let weakHandler = WeakAICardScriptMessageHandler(coordinator: context.coordinator)
        config.userContentController.add(weakHandler, name: "inkBridgeAICard")
        config.userContentController.add(weakHandler, name: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.overrideUserInterfaceStyle = (theme == .dark ? .dark : .light)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.isDirectionalLockEnabled = true
        webView.scrollView.bounces = true
        context.coordinator.webView = webView
        context.coordinator.strictOffline = strictOffline
        context.coordinator.updateGeometryContext(spec: geometrySpec, cardID: geometryCardID)
        context.coordinator.onPinAssetRequested = onPinAssetRequested
        context.coordinator.onPinFormulaRequested = onPinFormulaRequested
        context.coordinator.onParameterValuesChanged = onParameterValuesChanged
        context.coordinator.onGeometryStateChanged = onGeometryStateChanged
        context.coordinator.lastLoadedHTML = html
        webView.loadHTMLString(html, baseURL: baseURL)
        return webView
    }

    public func updateUIView(_ webView: WKWebView, context: Context) {
        let targetStyle: UIUserInterfaceStyle = (theme == .dark ? .dark : .light)
        if webView.overrideUserInterfaceStyle != targetStyle {
            webView.overrideUserInterfaceStyle = targetStyle
        }
        context.coordinator.webView = webView
        context.coordinator.strictOffline = strictOffline
        context.coordinator.updateGeometryContext(spec: geometrySpec, cardID: geometryCardID)
        context.coordinator.onPinAssetRequested = onPinAssetRequested
        context.coordinator.onPinFormulaRequested = onPinFormulaRequested
        context.coordinator.onParameterValuesChanged = onParameterValuesChanged
        context.coordinator.onGeometryStateChanged = onGeometryStateChanged
        guard context.coordinator.lastLoadedHTML != html else { return }
        context.coordinator.lastLoadedHTML = html
        context.coordinator.resetGeometryBridgeSession()
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    public static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.callAsyncJavaScript(
            "if (typeof window.__inkBridgeGeometryDestroy === 'function') { window.__inkBridgeGeometryDestroy(); }",
            arguments: [:],
            in: nil,
            in: .page
        ) { _ in }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "inkBridgeAICard")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: LessonGeometryBridgeCoordinator.sharedMessageHandlerName)
    }

    public final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var contentHeight: CGFloat
        weak var webView: WKWebView?
        var strictOffline: Bool
        var geometrySpec: GeometrySpec?
        var geometryCardID: String
        var geometryInstanceID: String = ""
        var geometryConfirmedState: GeometryState?
        var geometryLastEvaluation: GeometryEvaluationResult?
        var geometryLastInboundSeq: Int = 0
        var onPinAssetRequested: ((String, [String: Double]?) -> Void)?
        var onPinFormulaRequested: ((String, Bool) -> Void)?
        var onParameterValuesChanged: (([String: Double]) -> Void)?
        var onGeometryStateChanged: ((GeometryState) -> Void)?
        var lastLoadedHTML: String = ""

        init(
            contentHeight: Binding<CGFloat>,
            strictOffline: Bool,
            geometrySpec: GeometrySpec?,
            geometryCardID: String,
            onPinAssetRequested: ((String, [String: Double]?) -> Void)?,
            onPinFormulaRequested: ((String, Bool) -> Void)?,
            onParameterValuesChanged: (([String: Double]) -> Void)?,
            onGeometryStateChanged: ((GeometryState) -> Void)?
        ) {
            self._contentHeight = contentHeight
            self.strictOffline = strictOffline
            self.geometrySpec = geometrySpec
            self.geometryCardID = geometryCardID
            self.onPinAssetRequested = onPinAssetRequested
            self.onPinFormulaRequested = onPinFormulaRequested
            self.onParameterValuesChanged = onParameterValuesChanged
            self.onGeometryStateChanged = onGeometryStateChanged
            super.init()
            updateGeometryContext(spec: geometrySpec, cardID: geometryCardID)
        }

        func updateGeometryContext(spec: GeometrySpec?, cardID: String) {
            let changed = (geometrySpec != spec) || (geometryCardID != cardID)
            geometrySpec = spec
            geometryCardID = cardID
            guard changed else { return }
            resetGeometryBridgeSession()
        }

        func resetGeometryBridgeSession() {
            geometryInstanceID = ""
            geometryLastInboundSeq = 0
            if let spec = geometrySpec, case .success(let eval) = GeometryEvaluator.evaluateInitial(spec: spec) {
                geometryConfirmedState = eval.state
                geometryLastEvaluation = eval
            } else {
                geometryConfirmedState = nil
                geometryLastEvaluation = nil
            }
        }

        func handleScriptMessage(_ message: WKScriptMessage) {
            guard let activeWebView = webView, message.webView === activeWebView, message.frameInfo.isMainFrame else {
                return
            }

            // 1. 接入 LessonGeometryCardBridge 共享桥接校验（支持离线 JSXGraph 动态二维几何双向消息）
            if message.name == LessonGeometryBridgeCoordinator.sharedMessageHandlerName {
                handleGeometryBridgeMessage(body: message.body)
                return
            }

            guard message.name == "inkBridgeAICard",
                  let dict = message.body as? [String: Any] else {
                return
            }

            if (dict["source"] as? String) == "InkBridgeGeometry" {
                handleGeometryBridgeMessage(body: dict)
                return
            }

            guard let action = dict["action"] as? String else { return }

            switch action {
            case "paramStateChanged":
                if let parsed = Self.parseParameterMap(dict["values"]) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onParameterValuesChanged?(parsed)
                    }
                }

            case "pinAsset":
                guard let assetID = dict["assetId"] as? String, !assetID.isEmpty else { return }
                let bridgedParams = Self.parseParameterMap(dict["parameterValues"])
                DispatchQueue.main.async { [weak self] in
                    if let bridgedParams, !bridgedParams.isEmpty {
                        self?.onParameterValuesChanged?(bridgedParams)
                    }
                    self?.onPinAssetRequested?(assetID, bridgedParams)
                }

            case "pinFormula", "pinCorrectionFormula":
                let latex = (dict["latex"] as? String) ?? ""
                let isCorrection = (action == "pinCorrectionFormula")
                DispatchQueue.main.async { [weak self] in
                    self?.onPinFormulaRequested?(latex, isCorrection)
                }

            case "contentHeightChanged":
                if let heightNumber = dict["height"] as? NSNumber {
                    let reported = CGFloat(truncating: heightNumber)
                    if reported.isFinite && reported > 40 {
                        DispatchQueue.main.async { [weak self] in
                            self?.contentHeight = min(reported, 2000)
                        }
                        return
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let webView = self.webView else { return }
                    self.measureHeight(in: webView)
                }

            case "resizeSettled", "frameReady":
                DispatchQueue.main.async { [weak self] in
                    guard let self, let webView = self.webView else { return }
                    self.measureHeight(in: webView)
                }

            default:
                break
            }
        }

        private func handleGeometryBridgeMessage(body: Any) {
            guard let spec = geometrySpec else { return }
            let rawDict: [String: Any]? = {
                if let d = body as? [String: Any] { return d }
                if let s = body as? String, let data = s.data(using: .utf8) {
                    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                }
                return nil
            }()
            // 首次收到同源模板 ready/frameReady 时锁定该模板的 cardID / instanceID
            let resolvedCardID: String = {
                if let incomingCard = rawDict?["cardID"] as? String, !incomingCard.isEmpty {
                    return incomingCard
                }
                return geometryCardID
            }()
            if geometryInstanceID.isEmpty,
               let incomingInstance = rawDict?["instanceID"] as? String,
               !incomingInstance.isEmpty {
                geometryInstanceID = incomingInstance
            }
            let currentRev = geometryConfirmedState?.revision ?? 0
            guard let parsed = LessonGeometryBridgeCoordinator.parseAndValidateBridgeMessage(
                body: body,
                expectedCardID: resolvedCardID,
                expectedInstanceID: geometryInstanceID,
                expectedSceneID: spec.sceneID,
                currentRevision: currentRev,
                lastAcceptedSeq: geometryLastInboundSeq
            ) else {
                return
            }
            geometryLastInboundSeq = parsed.seq

            switch parsed.type {
            case .ready, .layoutChanged, .frameReady:
                DispatchQueue.main.async { [weak self] in
                    guard let self, let webView = self.webView else { return }
                    self.measureHeight(in: webView)
                }

            case .geometryStateChanged:
                guard let proposed = parsed.payload?.state,
                      let baseEval = geometryLastEvaluation else { return }
                let outcome = GeometryEvaluator.applyTransition(
                    spec: spec,
                    lastValidResult: baseEval,
                    proposedState: proposed,
                    commitRevision: true
                )
                if outcome.accepted {
                    geometryConfirmedState = outcome.committedState
                    geometryLastEvaluation = outcome.evaluation
                    let committed = outcome.committedState
                    DispatchQueue.main.async { [weak self] in
                        self?.onGeometryStateChanged?(committed)
                    }
                } else {
                    // 拒绝非法或退化状态并参数化回滚画板至最后有效态
                    let rollback = GeometryBridgeMessage(
                        schemaVersion: GeometryBridgeMessage.currentSchemaVersion,
                        cardID: resolvedCardID,
                        instanceID: geometryInstanceID,
                        sceneID: spec.sceneID,
                        baseRevision: baseEval.state.revision,
                        type: .rollback,
                        seq: geometryLastInboundSeq + 1,
                        gestureID: parsed.gestureID,
                        payload: GeometryBridgePayload(
                            state: baseEval.state,
                            viewport: baseEval.viewport,
                            revision: baseEval.state.revision,
                            sourceTag: "floatingCardRollback"
                        )
                    )
                    sendParameterizedGeometryMessage(rollback, evaluation: baseEval)
                }

            default:
                break
            }
        }

        private func sendParameterizedGeometryMessage(
            _ message: GeometryBridgeMessage,
            evaluation: GeometryEvaluationResult
        ) {
            guard let webView,
                  let msgData = try? JSONEncoder().encode(message),
                  var msgDict = (try? JSONSerialization.jsonObject(with: msgData)) as? [String: Any] else {
                return
            }
            let snapshot = GeometryRuntimeTemplate.buildRenderSnapshot(from: evaluation)
            if let snapData = try? JSONEncoder().encode(snapshot),
               let snapObj = try? JSONSerialization.jsonObject(with: snapData) {
                var payloadDict = (msgDict["payload"] as? [String: Any]) ?? [:]
                payloadDict["snapshot"] = snapObj
                msgDict["payload"] = payloadDict
            }
            let js = "return (typeof window.__inkBridgeGeometryReceive === 'function') ? window.__inkBridgeGeometryReceive(message) : false;"
            webView.callAsyncJavaScript(js, arguments: ["message": msgDict], in: nil, in: .page) { _ in }
        }

        public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !lastLoadedHTML.isEmpty else { return }
            resetGeometryBridgeSession()
            webView.loadHTMLString(lastLoadedHTML, baseURL: Bundle.main.resourceURL)
        }

        private static func parseParameterMap(_ raw: Any?) -> [String: Double]? {
            guard let dict = raw as? [String: Any] else { return nil }
            var result: [String: Double] = [:]
            for (key, value) in dict {
                if let number = value as? NSNumber {
                    let doubleValue = number.doubleValue
                    if doubleValue.isFinite {
                        result[key] = doubleValue
                    }
                } else if let doubleValue = value as? Double, doubleValue.isFinite {
                    result[key] = doubleValue
                }
            }
            return result.isEmpty ? nil : result
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else {
                return .allow
            }
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "file" || scheme == "about" || scheme == "data" || scheme == "blob" {
                return .allow
            }
            if strictOffline {
                return .cancel
            }
            if navigationAction.navigationType == .linkActivated, scheme == "http" || scheme == "https" {
                await MainActor.run {
                    UIApplication.shared.open(url)
                }
                return .cancel
            }
            return .allow
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            measureHeight(in: webView)
            // KaTeX、图例、function-plot 与参数滑块异步挂载后复测高度，确保底部滑块零截断
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak webView, weak self] in
                guard let webView, let self else { return }
                self.measureHeight(in: webView)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak webView, weak self] in
                guard let webView, let self else { return }
                self.measureHeight(in: webView)
            }
        }

        private func measureHeight(in webView: WKWebView) {
            let script = """
            (function() {
              var root = document.querySelector('main, .card, article') || document.body;
              var rectH = root ? Math.ceil(root.getBoundingClientRect().height) : 0;
              var rootScrollH = root ? Math.ceil(root.scrollHeight || 0) : 0;
              var bodyScrollH = document.body ? Math.ceil(document.body.scrollHeight || 0) : 0;
              var docScrollH = document.documentElement ? Math.ceil(document.documentElement.scrollHeight || 0) : 0;
              var best = Math.max(rectH, rootScrollH, bodyScrollH);
              return best > 40 ? best : docScrollH;
            })();
            """
            webView.evaluateJavaScript(script) { [weak self] value, _ in
                guard let self, let number = value as? NSNumber else { return }
                let measured = CGFloat(truncating: number)
                if measured.isFinite && measured > 40 {
                    DispatchQueue.main.async {
                        self.contentHeight = min(measured, 2000)
                    }
                }
            }
        }
    }
}

// MARK: - 单笔记可抽拉历史对话管理抽屉（置顶+时间分组、全文搜索、新建/重命名/置顶/删除、锚点回跳与工坊切换）

private struct NoteAIConversationDrawerView: View {
    let coordinator: AIInkCaptureCoordinator
    let openCourseAuthoring: CourseAuthoringAction?
    let compactMode: Bool
    let maxHeight: CGFloat
    var onResumeHistoryLesson: ((UUID) -> Void)? = nil
    var onTeachHistoryThread: ((NoteAIConversationThread) -> Void)? = nil
    let onDismissDrawer: () -> Void

    @State private var searchQuery: String = ""
    @State private var renamingThreadID: UUID?
    @State private var renameDraftText: String = ""

    var body: some View {
        let sections = coordinator.groupedConversations(query: searchQuery)

        VStack(spacing: 0) {
            // 1. 抽屉顶栏（本笔记对话 + 新建按钮）
            HStack(spacing: 6) {
                Text("本笔记对话")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)

                if !coordinator.conversations.isEmpty {
                    Text("\(coordinator.conversations.count)")
                        .font(IBFont.caption2.monospacedDigit())
                        .foregroundStyle(IBColor.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(IBColor.surfaceSunken))
                }

                Spacer(minLength: 4)

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    coordinator.startNewConversation()
                } label: {
                    HStack(spacing: 3) {
                        InkBridgeIcon(.plus, size: 12, color: IBColor.accent)
                        Text("新建")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(IBColor.accent)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(IBColor.accentSoft))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新建对话")
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(IBColor.surfaceRaised)
            .overlay(alignment: .bottom) {
                Rectangle().fill(IBColor.line).frame(height: 1)
            }

            // 2. 关键词全文搜索条
            HStack(spacing: 6) {
                InkBridgeIcon(.search, size: 13, color: IBColor.textTertiary)
                TextField("搜索对话、公式或关键词", text: $searchQuery)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textPrimary)
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(IBColor.line).frame(height: 1)
            }

            // 3. 置顶 + 时间分组列表
            if sections.isEmpty {
                VStack(spacing: 8) {
                    InkBridgeIcon(.chat, size: 22, color: IBColor.textDisabled)
                    Text(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "本笔记暂无已保存的 AI 对话"
                         : "未找到匹配的对话记录")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 36)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections) { section in
                            Text(section.kind.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(IBColor.textTertiary)
                                .padding(.horizontal, 12)
                                .padding(.top, 10)
                                .padding(.bottom, 4)

                            ForEach(section.items) { summary in
                                conversationRow(summary)
                                Rectangle()
                                    .fill(IBColor.line)
                                    .frame(height: 1)
                                    .padding(.leading, 12)
                            }
                        }
                    }
                }
                .frame(maxHeight: max(180, maxHeight - 132))
            }

            // 4. 底部一键切换到当前笔记的「AI 改课件 / 开发工坊」入口
            if let openCourseAuthoring {
                Rectangle().fill(IBColor.line).frame(height: 1)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onDismissDrawer()
                    openCourseAuthoring.perform()
                } label: {
                    HStack(spacing: 6) {
                        InkBridgeIcon(.aiSpark, size: 13.5, color: IBColor.accent)
                        Text(coordinator.boundNoteKind == .htmlCourseware ? "AI 改课件" : "AI 开发工坊")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(IBColor.accent)
                        Spacer()
                        InkBridgeIcon(.chevronRight, size: 12, color: IBColor.textTertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(IBColor.surface)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(IBColor.surface)
    }

    @ViewBuilder
    private func conversationRow(_ summary: NoteAIConversationSummary) -> some View {
        let isActive = coordinator.activeThreadID == summary.id
        let isRenaming = renamingThreadID == summary.id

        VStack(alignment: .leading, spacing: 5) {
            if isRenaming {
                HStack(spacing: 6) {
                    TextField("输入对话名称", text: $renameDraftText)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(IBColor.surfaceRaised)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(IBColor.accentRing, lineWidth: 1)
                        )
                        .submitLabel(.done)
                        .onSubmit { commitRename(for: summary.id) }

                    Button {
                        commitRename(for: summary.id)
                    } label: {
                        InkBridgeIcon(.check, size: 13, color: IBColor.accent)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)

                    Button {
                        renamingThreadID = nil
                    } label: {
                        InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(alignment: .top, spacing: 6) {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        coordinator.selectConversation(id: summary.id, navigateToAnchor: false)
                        if compactMode {
                            onDismissDrawer()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if summary.pinned {
                                    InkBridgeIcon(.star, size: 11, color: IBColor.accent)
                                }
                                Text(AIMathPreviewSanitizer.clean(summary.displayTitle))
                                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                                    .lineLimit(1)
                            }

                            let cleanSnippet = AIMathPreviewSanitizer.clean(summary.snippet)
                            if !cleanSnippet.isEmpty && cleanSnippet != AIMathPreviewSanitizer.clean(summary.displayTitle) {
                                Text(cleanSnippet)
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.textTertiary)
                                    .lineLimit(1)
                            }

                            HStack(spacing: 6) {
                                Text(Self.relativeTimeString(summary.updatedAt))
                                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                                    .foregroundStyle(IBColor.textDisabled)

                                Text("\(max(summary.turnCount, 1)) 轮")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(IBColor.textTertiary)

                                if let lessonID = summary.latestLessonRecordID, let onResumeHistoryLesson {
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        onDismissDrawer()
                                        onResumeHistoryLesson(lessonID)
                                    } label: {
                                        HStack(spacing: 2) {
                                            InkBridgeIcon(.aiTutor, size: 9.5, color: IBColor.accent)
                                            Text("继续讲解")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(IBColor.accent)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 5)
                                        .frame(height: 17)
                                        .background(Capsule().fill(IBColor.accentSoft))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if let anchor = summary.anchor, let badge = anchor.displayBadge {
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        coordinator.selectConversation(id: summary.id, navigateToAnchor: true)
                                        if compactMode {
                                            onDismissDrawer()
                                        }
                                    } label: {
                                        HStack(spacing: 2) {
                                            InkBridgeIcon(.pages, size: 9.5, color: IBColor.accent)
                                            Text(badge)
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(IBColor.accent)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 5)
                                        .frame(height: 17)
                                        .background(Capsule().fill(IBColor.accentSoft))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        if let lessonID = summary.latestLessonRecordID, let onResumeHistoryLesson {
                            Button {
                                onDismissDrawer()
                                onResumeHistoryLesson(lessonID)
                            } label: {
                                Text("继续讲解")
                            }
                        } else if let onTeachHistoryThread {
                            Button {
                                if let thread = coordinator.loadPersistedThread(id: summary.id) {
                                    onDismissDrawer()
                                    onTeachHistoryThread(thread)
                                }
                            } label: {
                                Text("继续讲解")
                            }
                        }

                        Button {
                            coordinator.togglePinConversation(id: summary.id)
                        } label: {
                            Text(summary.pinned ? "取消置顶" : "置顶对话")
                        }

                        Button {
                            renameDraftText = summary.displayTitle
                            renamingThreadID = summary.id
                        } label: {
                            Text("重命名")
                        }

                        if summary.anchor != nil {
                            Button {
                                coordinator.selectConversation(id: summary.id, navigateToAnchor: true)
                                if compactMode {
                                    onDismissDrawer()
                                }
                            } label: {
                                Text("跳回提问位置")
                            }
                        }

                        Divider()

                        Button(role: .destructive) {
                            coordinator.deleteConversation(id: summary.id)
                        } label: {
                            Text("删除对话")
                        }
                    } label: {
                        InkBridgeIcon(.more, size: 13, color: IBColor.textTertiary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("更多对话操作")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(isActive ? IBColor.accentSoft.opacity(0.45) : .clear)
    }

    private func commitRename(for id: UUID) {
        coordinator.renameConversation(id: id, customName: renameDraftText)
        renamingThreadID = nil
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd"
        return f
    }()

    private static func relativeTimeString(_ date: Date) -> String {
        let delta = max(0, Date().timeIntervalSince(date))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60))分钟前" }
        if Calendar.current.isDateInToday(date) { return clockFormatter.string(from: date) }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return dateFormatter.string(from: date)
    }
}

// MARK: - 骨架闪烁条

private struct AISkeletonShimmerBar: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var cornerRadius: CGFloat
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .frame(maxWidth: width == nil ? .infinity : width)
            .frame(height: height)
            .opacity(pulse ? 0.52 : 0.95)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}
