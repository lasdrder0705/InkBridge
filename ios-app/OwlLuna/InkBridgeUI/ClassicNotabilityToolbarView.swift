import SwiftUI
import InkBridgeKit

// MARK: - 编辑器工具枚举与橡皮模式

/// 经典 Notability 顶部工具栏的核心编辑工具。
public enum IBEditorTool: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case text
    case pen
    case pencil
    case highlighter
    case eraser
    case lasso
    case tape
    case stickyNote
    case laser
    case ruler

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .text: return "文本"
        case .pen: return "钢笔"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光笔"
        case .eraser: return "橡皮"
        case .lasso: return "套索"
        case .tape: return "胶带"
        case .stickyNote: return "便签"
        case .laser: return "激光笔"
        case .ruler: return "标尺"
        }
    }

    public var isWritingTool: Bool {
        self == .pen || self == .pencil || self == .highlighter
    }

    public var supportsStylePopover: Bool {
        switch self {
        case .pen, .pencil, .highlighter, .eraser, .lasso, .tape, .stickyNote, .laser:
            return true
        case .text, .ruler:
            return false
        }
    }
}

/// 套索选择属性模式：自由套索（选笔迹） / 方形框选（含背景 HTML/PDF + 笔迹）。
public enum IBLassoSelectionMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case freeform
    case rectangle

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .freeform: return "自由套索"
        case .rectangle: return "方形框选"
        }
    }

    public var compactVerticalLabel: String {
        switch self {
        case .freeform: return "自由\n套索"
        case .rectangle: return "方形\n框选"
        }
    }

    public var hintText: String {
        switch self {
        case .freeform: return "圈选笔迹可移动、变色或算题"
        case .rectangle: return "框选题目或区域，含背景与笔迹"
        }
    }

    public var detailDescription: String {
        switch self {
        case .freeform: return "随手划圈选中手写笔迹，支持移动、旋转、变色与转公式"
        case .rectangle: return "拖拽矩形框选底层 HTML / PDF 题目与笔迹，无笔迹也可发给 AI 或讲题"
        }
    }

    public var iconName: InkBridgeIconName {
        switch self {
        case .freeform: return .lasso
        case .rectangle: return .lassoRect
        }
    }
}

/// 橡皮擦除粒度模式。
public enum IBEraserMode: String, CaseIterable, Hashable, Sendable, Identifiable {
    case partial
    case wholeStroke

    public var id: String { rawValue }

    public var chineseLabel: String {
        switch self {
        case .partial: return "部分擦除"
        case .wholeStroke: return "整笔擦除"
        }
    }

    public var iconName: InkBridgeIconName {
        switch self {
        case .partial: return .eraserPartial
        case .wholeStroke: return .eraserWhole
        }
    }
}

// MARK: - 工具按钮坐标锚点 PreferenceKey（用于精准锚定工具样式弹窗）

public struct IBToolbarButtonAnchorsKey: PreferenceKey {
    public nonisolated(unsafe) static var defaultValue: [String: Anchor<CGRect>] = [:]

    public static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// 在整个编辑器上绘制，避免提示被工具栏内部的 ScrollView 裁掉。
extension View {
    func ibToolNameOverlay() -> some View {
        overlayPreferenceValue(IBToolbarButtonAnchorsKey.self) { anchors in
            if let hint = anchors.first(where: { $0.key.hasPrefix("hover:") }) {
                GeometryReader { proxy in
                    let button = proxy[hint.value]
                    let bars = ["quick-main", "quick-properties", "quick-fine"].compactMap { id in
                        anchors[id].map { proxy[$0] }
                    }
                    let vertical = anchors["quick-main"].map { proxy[$0].height > proxy[$0].width } ?? false
                    IBToolNameBubble(title: String(hint.key.dropFirst(6)), button: button,
                                     bars: bars, vertical: vertical, area: proxy.size)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.identity)
            }
        }
    }
}

private struct IBToolNameBubble: View {
    let title: String
    let button: CGRect
    let bars: [CGRect]
    let vertical: Bool
    let area: CGSize
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let labelWidth = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .semibold)]).width
        let width = min(max(1, area.width - 12), min(148, ceil(labelWidth) + 22))
        let height: CGFloat = 28
        let occupied = bars.filter { bar in
            vertical ? abs(button.midY - bar.midY) < (bar.height + height)/2 + 1
                     : abs(button.midX - bar.midX) < (bar.width + width)/2 + 1
        }.reduce(button) { $0.union($1) }
        let x = vertical ? (occupied.midX < area.width / 2 ? occupied.maxX + 8 + width/2 : occupied.minX - 8 - width/2) : button.midX
        let y = vertical ? button.midY : (occupied.midY < area.height / 2 ? occupied.maxY + 24 : occupied.minY - 24)
        let center = CGPoint(x: max(width/2 + 6, min(x, area.width - width/2 - 6)),
                             y: max(height/2 + 6, min(y, area.height - height/2 - 6)))
        let rect = CGRect(x: center.x - width/2, y: center.y - height/2, width: width, height: height)
        if scenePhase == .active && !rect.intersects(button) && !bars.contains(where: { $0.intersects(rect) }) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(.white)
                .frame(width: width, height: height)
                .background(.black.opacity(0.84), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.75))
                #if DEBUG
                .anchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { ["probe-hint": $0] }
                #endif
                .position(center)
        }
    }
}

// MARK: - ClassicNotabilityToolbarView（52pt 经典顶部固定整条工具栏）

/// 严格 1:1 复刻 `design/design-tokens.json` 的 52pt 经典 Notability 顶部固定工具栏。
/// - 左区：返回书架、分享/导出、分隔线、撤销、重做、笔记标题（紧凑宽自动隐藏）
/// - 中区：T文本、钢笔、铅笔、荧光笔、橡皮、套索、胶带、激光笔、标尺、AI 助手徽章开关
/// - 右区：插入/导入、页面/图层管理、投屏状态、视图与设置
public struct ClassicNotabilityToolbarView: View {
    public var documentTitle: String
    public var activeTool: IBEditorTool
    public var penColor: Color
    public var pencilColor: Color
    public var highlighterColor: Color
    public var eraserMode: IBEraserMode
    public var lassoMode: IBLassoSelectionMode
    public var laserColor: Color
    public var laserMode: LaserPointerMode
    public var isRulerActive: Bool
    public var canUndo: Bool
    public var canRedo: Bool
    public var isAIEnabled: Bool
    public var isProjecting: Bool
    public var showsExternalProjectionButton: Bool
    public var isPageDrawerOpen: Bool
    public var isAudioRecording: Bool
    public var isStudyTimerActive: Bool

    public var onBackToLibrary: () -> Void
    public var onShare: () -> Void
    public var onUndo: () -> Void
    public var onRedo: () -> Void
    public var onSelectTool: (IBEditorTool) -> Void
    public var onToggleAI: () -> Void
    public var onInsert: () -> Void
    public var onAddImage: (() -> Void)?
    public var onToggleAudioRecorder: (() -> Void)?
    public var onToggleStudyTimer: (() -> Void)?
    public var onTogglePageManager: () -> Void
    public var onToggleProjection: () -> Void
    public var onToggleFullscreen: () -> Void
    public var onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @State private var toolbarWidth: CGFloat = 1024
    @State private var globalFrame: CGRect?

    public init(
        documentTitle: String,
        activeTool: IBEditorTool,
        penColor: Color = IBColor.sRGB("#1E4FB8"),
        pencilColor: Color = IBColor.sRGB("#5A5E66"),
        highlighterColor: Color = IBColor.sRGB("#F2C230"),
        eraserMode: IBEraserMode = .partial,
        lassoMode: IBLassoSelectionMode = .freeform,
        laserMode: LaserPointerMode = .dot,
        laserColor: Color = .red,
        isRulerActive: Bool = false,
        canUndo: Bool = false,
        canRedo: Bool = false,
        isAIEnabled: Bool = false,
        isProjecting: Bool = false,
        showsExternalProjectionButton: Bool = false,
        isPageDrawerOpen: Bool = false,
        isAudioRecording: Bool = false,
        isStudyTimerActive: Bool = false,
        onBackToLibrary: @escaping () -> Void = {},
        onShare: @escaping () -> Void = {},
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onSelectTool: @escaping (IBEditorTool) -> Void = { _ in },
        onToggleAI: @escaping () -> Void = {},
        onInsert: @escaping () -> Void = {},
        onAddImage: (() -> Void)? = nil,
        onToggleAudioRecorder: (() -> Void)? = nil,
        onToggleStudyTimer: (() -> Void)? = nil,
        onTogglePageManager: @escaping () -> Void = {},
        onToggleProjection: @escaping () -> Void = {},
        onToggleFullscreen: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {}
    ) {
        self.documentTitle = documentTitle
        self.activeTool = activeTool
        self.penColor = penColor
        self.pencilColor = pencilColor
        self.highlighterColor = highlighterColor
        self.eraserMode = eraserMode
        self.lassoMode = lassoMode
        self.laserMode = laserMode
        self.laserColor = laserColor
        self.isRulerActive = isRulerActive
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isAIEnabled = isAIEnabled
        self.isProjecting = isProjecting
        self.showsExternalProjectionButton = showsExternalProjectionButton
        self.isPageDrawerOpen = isPageDrawerOpen
        self.isAudioRecording = isAudioRecording
        self.isStudyTimerActive = isStudyTimerActive
        self.onBackToLibrary = onBackToLibrary
        self.onShare = onShare
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onSelectTool = onSelectTool
        self.onToggleAI = onToggleAI
        self.onInsert = onInsert
        self.onAddImage = onAddImage
        self.onToggleAudioRecorder = onToggleAudioRecorder
        self.onToggleStudyTimer = onToggleStudyTimer
        self.onTogglePageManager = onTogglePageManager
        self.onToggleProjection = onToggleProjection
        self.onToggleFullscreen = onToggleFullscreen
        self.onOpenSettings = onOpenSettings
    }

    /// Top safe-area fallback if an ancestor ever strips the top container safe area.
    private var missingTopSafeInset: CGFloat {
        guard windowChromeMetrics.topSafeInset > 0, let globalFrame else { return 0 }
        return max(0, windowChromeMetrics.topSafeInset - max(0, globalFrame.minY))
    }

    /// Extra leading clearance past iPadOS 26/27 or Mac Catalyst top-left windowing controls when this toolbar
    /// occupies the top-leading band of the window (automatically 0 below TabStrip or in a trailing split pane).
    private func extraLeadingClearance(baseHorizontalPadding: CGFloat, effectiveOrigin: CGPoint? = nil) -> CGFloat {
        guard windowChromeMetrics.hasLeadingTrafficLights else { return 0 }
        let origin = effectiveOrigin ?? CGPoint(
            x: globalFrame?.origin.x ?? 0,
            y: (globalFrame?.origin.y ?? windowChromeMetrics.topSafeInset) + missingTopSafeInset
        )
        return windowChromeMetrics.leadingClearance(at: origin, existingLeadingPadding: baseHorizontalPadding)
    }

    private var effectiveContentWidth: CGFloat {
        let basePad: CGFloat = toolbarWidth < 570 ? 4 : 10
        return max(0, toolbarWidth - extraLeadingClearance(baseHorizontalPadding: basePad))
    }

    private var showsDocumentTitle: Bool { effectiveContentWidth >= 1060 }
    private var isCompact: Bool { effectiveContentWidth < 920 }

    public var body: some View {
        let topPad = missingTopSafeInset
        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                let proxyOrigin = proxy.frame(in: .global).origin
                let rawBasePad: CGFloat = proxy.size.width < 570 ? 4 : 10
                let tentativeExtraLeading = extraLeadingClearance(baseHorizontalPadding: rawBasePad, effectiveOrigin: proxyOrigin)
                let contentWidth = max(0, proxy.size.width - tentativeExtraLeading)
                let isSmall = contentWidth < 570
                let basePad: CGFloat = isSmall ? 4 : 10
                let leadingPad = basePad + extraLeadingClearance(baseHorizontalPadding: basePad, effectiveOrigin: proxyOrigin)

                HStack(spacing: 0) {
                    if contentWidth < 810 {
                        narrowControls(small: isSmall)
                    } else {
                        leftGroup
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: isCompact ? 1 : IBSpacing.sp1) {
                            centerGroup
                            aiToggleBadge.padding(.leading, 6)
                            IBCourseAuthoringButton()
                        }
                        .layoutPriority(2)
                        rightGroup
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(.leading, leadingPad)
                .padding(.trailing, basePad)
                .frame(width: proxy.size.width, height: IBLayout.toolbarHeight)
            }
            .frame(height: IBLayout.toolbarHeight)
            .padding(.top, topPad)

            // 1pt 底部描边
            Rectangle()
                .fill(IBColor.line)
                .frame(height: IBLayout.hairline)

            // AI 开启时顶栏底边 1.5pt 青蓝微光流光
            if isAIEnabled {
                AIBottomFlowBar(reduceMotion: reduceMotion)
                    .transition(.opacity)
            }
        }
        .frame(height: IBLayout.toolbarHeight + topPad)
        .background(IBColor.surface.ignoresSafeArea(edges: .top))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            globalFrame = frame
            if frame.width > 0 { toolbarWidth = frame.width }
        }
        .animation(IBMotion.adaptive(IBMotion.easeBase, reduceMotion: reduceMotion), value: isAIEnabled)
    }

    // 在窄窗口中只滚动画笔区，保留书架、两种 AI 和设置的固定入口。
    @ViewBuilder
    private func narrowControls(small: Bool) -> some View {
        if small {
            toolbarButton(id: "library", icon: .library, label: "返回书架", action: onBackToLibrary)
        } else {
            leftGroup.fixedSize()
        }
        ScrollView(.horizontal, showsIndicators: false) {
            centerGroup.fixedSize().frame(height: IBLayout.toolbarHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        aiToggleBadge.fixedSize()
        IBCourseAuthoringButton()
        if small {
            Menu {
                Button("撤销", action: onUndo).disabled(!canUndo)
                Button("重做", action: onRedo).disabled(!canRedo)
                Button("页面与图层", action: onTogglePageManager)
                if let onAddImage {
                    Button("添加图片", action: onAddImage)
                }
                if let onToggleAudioRecorder {
                    Button(isAudioRecording ? "录音中（打开面板）" : "录音", action: onToggleAudioRecorder)
                }
                if let onToggleStudyTimer {
                    Button(isStudyTimerActive ? "计时中（打开面板）" : "计时器", action: onToggleStudyTimer)
                }
                Button("插入与导入", action: onInsert)
                Button("分享与导出", action: onShare)
                if showsExternalProjectionButton || isProjecting {
                    Button("投屏状态", action: onToggleProjection)
                }
                Button("进入全屏模式", action: onToggleFullscreen)
            } label: {
                InkBridgeIcon(.more, size: 18, color: IBColor.textPrimary)
                    .frame(width: 34, height: IBLayout.toolbarButtonHeight)
            }
            .accessibilityLabel("更多操作")
            .anchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { ["insert": $0, "pages": $0, "projection": $0] }
            toolbarButton(id: "settings", icon: .settings, label: "视图与设置", action: onOpenSettings)
        } else {
            rightGroup.fixedSize()
        }
    }

    // MARK: 左侧区域

    private var leftGroup: some View {
        HStack(spacing: IBSpacing.sp1) {
            toolbarButton(
                id: "library",
                icon: .library,
                label: "返回书架",
                action: onBackToLibrary
            )
            toolbarButton(
                id: "share",
                icon: .share,
                label: "分享与导出",
                action: onShare
            )

            toolbarSeparator

            toolbarButton(
                id: "undo",
                icon: .undo,
                label: "撤销",
                isDisabled: !canUndo,
                action: onUndo
            )
            toolbarButton(
                id: "redo",
                icon: .redo,
                label: "重做",
                isDisabled: !canRedo,
                action: onRedo
            )

            if showsDocumentTitle, !documentTitle.isEmpty {
                Text(documentTitle)
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading)
                    .padding(.leading, IBSpacing.sp4)
            }
        }
    }

    // MARK: 中央工具区

    private var centerGroup: some View {
        HStack(spacing: isCompact ? 1 : IBSpacing.sp1) {
            toolbarButton(
                id: IBEditorTool.text.rawValue,
                icon: .text,
                label: "文本",
                isActive: activeTool == .text,
                action: { onSelectTool(.text) }
            )
            toolbarButton(
                id: IBEditorTool.pen.rawValue,
                icon: .pen,
                label: "钢笔",
                isActive: activeTool == .pen,
                inkBarColor: penColor,
                action: { onSelectTool(.pen) }
            )
            toolbarButton(
                id: IBEditorTool.pencil.rawValue,
                icon: .pencil,
                label: "铅笔",
                isActive: activeTool == .pencil,
                inkBarColor: pencilColor,
                action: { onSelectTool(.pencil) }
            )
            toolbarButton(
                id: IBEditorTool.highlighter.rawValue,
                icon: .highlighter,
                label: "荧光笔",
                isActive: activeTool == .highlighter,
                inkBarColor: highlighterColor,
                action: { onSelectTool(.highlighter) }
            )
            toolbarButton(
                id: IBEditorTool.eraser.rawValue,
                icon: eraserMode.iconName,
                label: "橡皮",
                isActive: activeTool == .eraser,
                action: { onSelectTool(.eraser) }
            )
            toolbarButton(
                id: IBEditorTool.lasso.rawValue,
                icon: lassoMode.iconName,
                label: lassoMode.chineseLabel,
                isActive: activeTool == .lasso,
                action: { onSelectTool(.lasso) }
            )
            toolbarButton(
                id: IBEditorTool.tape.rawValue,
                icon: .tape,
                label: "胶带",
                isActive: activeTool == .tape,
                action: { onSelectTool(.tape) }
            )
            toolbarButton(
                id: IBEditorTool.stickyNote.rawValue,
                icon: .stickyNote,
                label: "便签",
                isActive: activeTool == .stickyNote,
                action: { onSelectTool(.stickyNote) }
            )
            toolbarButton(
                id: IBEditorTool.laser.rawValue,
                icon: laserMode == .trail ? .laserTrail : .laserDot,
                label: "激光笔",
                isActive: activeTool == .laser,
                inkBarColor: laserColor,
                action: { onSelectTool(.laser) }
            )
            toolbarButton(
                id: IBEditorTool.ruler.rawValue,
                icon: .ruler,
                label: "标尺",
                isActive: activeTool == .ruler || isRulerActive,
                action: { onSelectTool(.ruler) }
            )

        }
    }

    // MARK: 右侧区域

    private var rightGroup: some View {
        HStack(spacing: IBSpacing.sp1) {
            toolbarButton(
                id: "insert",
                icon: .insert,
                label: "插入与导入",
                action: onInsert
            )
            if let onAddImage {
                toolbarButton(
                    id: "add-image",
                    icon: .addImage,
                    label: "添加图片",
                    action: onAddImage
                )
            }
            if let onToggleAudioRecorder {
                toolbarButton(
                    id: "audio-recorder",
                    icon: .audioMic,
                    label: isAudioRecording ? "录音中" : "录音",
                    isActive: isAudioRecording,
                    inkBarColor: isAudioRecording ? IBColor.danger : nil,
                    action: onToggleAudioRecorder
                )
            }
            if let onToggleStudyTimer {
                toolbarButton(
                    id: "study-timer",
                    icon: .timer,
                    label: isStudyTimerActive ? "计时中" : "计时器",
                    isActive: isStudyTimerActive,
                    action: onToggleStudyTimer
                )
            }
            toolbarButton(
                id: "pages",
                icon: .pages,
                label: "页面与图层",
                isActive: isPageDrawerOpen,
                action: onTogglePageManager
            )
            if showsExternalProjectionButton || isProjecting {
                toolbarButton(
                    id: "projection",
                    icon: .projector,
                    label: "投屏状态",
                    isActive: isProjecting,
                    showsSuccessBadge: isProjecting,
                    action: onToggleProjection
                )
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
            toolbarButton(
                id: "fullscreen",
                icon: .fullscreen,
                label: "进入全屏模式（隐藏顶栏与左侧笔条，保留唯一悬浮工具箱）",
                action: onToggleFullscreen
            )
            toolbarButton(
                id: "settings",
                icon: .settings,
                label: "视图与设置",
                action: onOpenSettings
            )
        }
        .animation(IBMotion.adaptive(IBMotion.easeBase, reduceMotion: reduceMotion), value: showsExternalProjectionButton || isProjecting)
    }

    // MARK: 按钮与装饰子视图

    private func toolbarButton(
        id: String,
        icon: InkBridgeIconName,
        label: String,
        isActive: Bool = false,
        isDisabled: Bool = false,
        inkBarColor: Color? = nil,
        showsSuccessBadge: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                IBToolSymbol(icon: icon, size: isCompact ? 20 : IBLayout.iconSize,
                             active: isActive, disabled: isDisabled, ink: inkBarColor)

                // 投屏连接中绿色微标（7pt 圆点）
                if showsSuccessBadge {
                    Circle()
                        .fill(IBColor.success)
                        .frame(width: 7, height: 7)
                        .overlay(
                            Circle()
                                .stroke(IBColor.surface, lineWidth: 2)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 5)
                        .padding(.trailing, 6)
                }
            }
            .frame(width: isCompact ? 34 : IBLayout.toolbarButtonWidth, height: IBLayout.toolbarButtonHeight)
            .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
        .buttonStyle(IBToolbarPressButtonStyle())
        .disabled(isDisabled)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true,
                       toolName: label.components(separatedBy: "（").first)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { $0[id] = $1 }
    }

    private var aiToggleBadge: some View {
        Button(action: onToggleAI) {
            HStack(spacing: 5) {
                InkBridgeIcon(
                    .aiSpark,
                    size: 17,
                    color: isAIEnabled ? IBColor.accent : IBColor.textSecondary
                )
                Text("AI")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.3)
                    .foregroundStyle(isAIEnabled ? IBColor.accent : IBColor.textSecondary)

                Circle()
                    .fill(isAIEnabled ? IBColor.aiCyan : IBColor.textDisabled)
                    .frame(width: 6, height: 6)
                    .overlay {
                        if isAIEnabled {
                            Circle()
                                .stroke(IBColor.aiSoft, lineWidth: 3)
                        }
                    }
            }
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .frame(height: 30)
            .background {
                if isAIEnabled {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [IBColor.aiSoft, IBColor.accentSoft],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                } else {
                    Capsule(style: .continuous)
                        .fill(.clear)
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isAIEnabled ? IBColor.aiLine : IBColor.line, lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(IBToolbarPressButtonStyle())
        .ibPencilHover(shape: Capsule(style: .continuous), prominent: true, toolName: "AI 助手")
        .accessibilityLabel(isAIEnabled ? "关闭 AI 助手" : "开启 AI 助手")
        .accessibilityAddTraits(isAIEnabled ? .isSelected : [])
        .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { $0["ai"] = $1 }
    }

    private var toolbarSeparator: some View {
        Rectangle()
            .fill(IBColor.line)
            .frame(width: 1, height: 20)
            .padding(.horizontal, 6)
    }
}

// MARK: - AI 开启态顶栏底部 1.5pt 青蓝流光条

private struct AIBottomFlowBar: View {
    let reduceMotion: Bool
    @State private var phase: CGFloat = -0.6

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            if reduceMotion {
                LinearGradient(
                    colors: [.clear, IBColor.aiCyan, IBColor.accent, IBColor.aiCyan, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .opacity(0.85)
            } else {
                LinearGradient(
                    colors: [.clear, IBColor.aiCyan, IBColor.accent, IBColor.aiCyan, .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: width * 0.52)
                .offset(x: phase * width)
                .opacity(0.88)
                .onAppear {
                    phase = -0.55
                    withAnimation(.easeInOut(duration: IBMotion.aiFlowDuration).repeatForever(autoreverses: false)) {
                        phase = 1.05
                    }
                }
            }
        }
        .frame(height: 1.5)
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - 轻量按压反馈样式

public struct IBToolbarPressButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(configuration.isPressed ? IBColor.surfacePressed : .clear)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(IBMotion.easeFast, value: configuration.isPressed)
    }
}
