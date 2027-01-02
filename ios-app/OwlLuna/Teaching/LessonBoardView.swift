import InkBridgeKit
import PencilKit
import SwiftUI
import UIKit

// MARK: - 四色护眼画布语义令牌（亮色护眼米黄 #FAF6E9 / 深色黑板 #121619）

private struct LessonBoardCanvasPalette {
    let isBlackboardDark: Bool

    /// 主画布背景色：护眼米黄 #FAF6E9 / 深黑板 #121619
    var background: Color {
        isBlackboardDark
            ? Color(red: 18.0 / 255.0, green: 22.0 / 255.0, blue: 25.0 / 255.0)
            : Color(red: 250.0 / 255.0, green: 246.0 / 255.0, blue: 233.0 / 255.0)
    }

    /// 顶部原题区 / 右下公式停靠区微区分底色
    var secondarySurface: Color {
        isBlackboardDark
            ? Color(red: 24.0 / 255.0, green: 29.0 / 255.0, blue: 34.0 / 255.0)
            : Color(red: 244.0 / 255.0, green: 239.0 / 255.0, blue: 223.0 / 255.0)
    }

    /// 细腻 1px 分隔线
    var divider: Color {
        isBlackboardDark
            ? Color.white.opacity(0.11)
            : Color(red: 176.0 / 255.0, green: 166.0 / 255.0, blue: 143.0 / 255.0).opacity(0.36)
    }

    /// 微点阵坐标底纹
    var dotGrid: Color {
        isBlackboardDark
            ? Color.white.opacity(0.055)
            : Color(red: 158.0 / 255.0, green: 147.0 / 255.0, blue: 122.0 / 255.0).opacity(0.24)
    }

    /// 1. default 主墨色（亮底 #1F242B / 暗底 #EAECEF）
    var defaultInk: Color {
        isBlackboardDark
            ? Color(red: 234.0 / 255.0, green: 236.0 / 255.0, blue: 239.0 / 255.0)
            : Color(red: 31.0 / 255.0, green: 36.0 / 255.0, blue: 43.0 / 255.0)
    }

    var secondaryInk: Color {
        defaultInk.opacity(isBlackboardDark ? 0.64 : 0.60)
    }

    var tertiaryInk: Color {
        defaultInk.opacity(isBlackboardDark ? 0.44 : 0.42)
    }

    /// 2. derivation 演算绿 / 暗底亮白（#2E7D32 / #F5F5F5）
    var derivation: Color {
        isBlackboardDark
            ? Color(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 245.0 / 255.0)
            : Color(red: 46.0 / 255.0, green: 125.0 / 255.0, blue: 50.0 / 255.0)
    }

    /// 3. strategy 策略/辅助线朱红（#D32F2F / #FF6B6B）
    var strategy: Color {
        isBlackboardDark
            ? Color(red: 255.0 / 255.0, green: 107.0 / 255.0, blue: 107.0 / 255.0)
            : Color(red: 211.0 / 255.0, green: 47.0 / 255.0, blue: 47.0 / 255.0)
    }

    /// 4. focus 聚焦深蓝 / 暗底青蓝（#1565C0 / #4FC3F7）
    var focus: Color {
        isBlackboardDark
            ? Color(red: 79.0 / 255.0, green: 195.0 / 255.0, blue: 247.0 / 255.0)
            : Color(red: 21.0 / 255.0, green: 101.0 / 255.0, blue: 192.0 / 255.0)
    }

    /// 5. highlighter 半透明橙黄荧光涂亮
    var highlighter: Color {
        Color(red: 1.0, green: 0.757, blue: 0.027, opacity: 0.35)
    }

    /// 标记、引线和数值共用一支笔；暖纸用深色，黑板用高亮色。
    func measurementInk(_ badge: LessonActiveSyncVisual, mark: LessonDiagramMark?) -> Color {
        guard let mark else { return badge.colorRole == .highlighter ? strategy : color(for: badge.colorRole) }
        switch mark.ink {
        case .orange:
            return isBlackboardDark ? Color(red: 1, green: 0.69, blue: 0.35) : Color(red: 0.77, green: 0.30, blue: 0.02)
        case .teal:
            return isBlackboardDark ? Color(red: 0.32, green: 0.89, blue: 0.76) : Color(red: 0, green: 0.44, blue: 0.35)
        case .violet:
            return isBlackboardDark ? Color(red: 0.79, green: 0.67, blue: 1) : Color(red: 0.44, green: 0.25, blue: 0.72)
        case .rose:
            return isBlackboardDark ? Color(red: 1, green: 0.56, blue: 0.71) : Color(red: 0.72, green: 0.12, blue: 0.32)
        case .blue: return focus
        }
    }

    /// 当前拍柔和背景底色
    var activeStepHighlight: Color {
        focus.opacity(isBlackboardDark ? 0.14 : 0.09)
    }

    /// 里程碑边框与背景
    var milestoneBackground: Color {
        derivation.opacity(isBlackboardDark ? 0.10 : 0.08)
    }

    var milestoneBorder: Color {
        derivation.opacity(isBlackboardDark ? 0.34 : 0.30)
    }

    /// 按语义角色映射四色护眼色彩令牌
    func color(for role: LessonSemanticColorRole) -> Color {
        switch role {
        case .default: return defaultInk
        case .derivation: return derivation
        case .strategy: return strategy
        case .focus: return focus
        case .highlighter: return highlighter
        }
    }
}

// MARK: - 独立全屏答疑台顶栏注入配置（三合一单顶栏，兼容编辑器内嵌模式）

/// 首页全屏答疑台（`HomeQADeskView`）向 `LessonBoardView` 注入的顶栏扩展动作，
/// 使全屏答疑台彻底消除嵌套双顶栏，收敛为唯一一条 50pt 清爽顶栏。
public struct LessonBoardDeskChrome {
    public var backTitle: String
    public var topBarLeadingInset: CGFloat
    public var onBack: () -> Void
    public var onPickCamera: () -> Void
    public var onPickPhoto: () -> Void
    public var onImportFile: () -> Void
    public var onOpenScratchpad: () -> Void
    public var onPasteClipboard: () -> Void
    public var onStartBlankVoice: () -> Void
    public var onSaveAsNewNotebook: () -> Void
    public var isSavingNotebook: Bool
    public var hasExternalToast: Bool
    public var onOpenTeachingSettings: () -> Void

    public init(
        backTitle: String = "返回书架",
        topBarLeadingInset: CGFloat = 14,
        onBack: @escaping () -> Void,
        onPickCamera: @escaping () -> Void,
        onPickPhoto: @escaping () -> Void,
        onImportFile: @escaping () -> Void,
        onOpenScratchpad: @escaping () -> Void,
        onPasteClipboard: @escaping () -> Void,
        onStartBlankVoice: @escaping () -> Void,
        onSaveAsNewNotebook: @escaping () -> Void,
        isSavingNotebook: Bool = false,
        hasExternalToast: Bool = false,
        onOpenTeachingSettings: @escaping () -> Void
    ) {
        self.backTitle = backTitle
        self.topBarLeadingInset = topBarLeadingInset
        self.onBack = onBack
        self.onPickCamera = onPickCamera
        self.onPickPhoto = onPickPhoto
        self.onImportFile = onImportFile
        self.onOpenScratchpad = onOpenScratchpad
        self.onPasteClipboard = onPasteClipboard
        self.onStartBlankVoice = onStartBlankVoice
        self.onSaveAsNewNotebook = onSaveAsNewNotebook
        self.isSavingNotebook = isSavingNotebook
        self.hasExternalToast = hasExternalToast
        self.onOpenTeachingSettings = onOpenTeachingSettings
    }
}

// MARK: - 讲题板主视图（单顶栏 + 悬浮胶囊 Toast + 暖白双栏白板 + 2pt 进度条 + 极简播放/输入区）

public struct LessonBoardView: View {
    private enum FloatingToastKind: Equatable {
        case error
        case warning
        case success
        case info
    }

    private enum FloatingToastAction: Equatable {
        case openSettings
        case retryQuestion
        case retrySave(LessonSaveTargetMode)
        case customToastCallback
    }

    private enum FloatingToastDismissTarget: Equatable {
        case bannerError
        case saveFeedback
        case transientToast
    }

    private enum PrimaryPlayMode {
        case pause, thinking, resume, replay, start
    }

    private struct FloatingToastItem: Equatable {
        let id: String
        let kind: FloatingToastKind
        let message: String
        let actionTitle: String?
        let action: FloatingToastAction?
        let dismissTarget: FloatingToastDismissTarget
    }

    @Bindable public var controller: LessonSessionController
    public var presentationMode: LessonBoardPresentationMode
    public var deskChrome: LessonBoardDeskChrome?
    public var onClose: () -> Void

    @State private var showingHistorySheet = false
    @State private var shareSVGFileURL: URL?
    @State private var showingShareSheet = false
    @State private var dismissedToastID: String?
    @State private var externalDisplay = ExternalDisplay.shared
    @Environment(\.colorScheme) private var colorScheme

    public init(
        controller: LessonSessionController,
        presentationMode: LessonBoardPresentationMode = .embeddedPanel,
        deskChrome: LessonBoardDeskChrome? = nil,
        onClose: @escaping () -> Void
    ) {
        self.controller = controller
        self.presentationMode = presentationMode
        self.deskChrome = deskChrome
        self.onClose = onClose
    }

    private static let speechRateChoices: [Double] = [0.8, 1.0, 1.25, 1.5]

    public var body: some View {
        VStack(spacing: 0) {
            unifiedHeaderBar
            Rectangle().fill(IBColor.line).frame(height: 1)

            // 主白板 / 核对舞台：所有非阻塞提示以居中悬浮胶囊 Toast 呈现，绝不挤压下方双栏白板
            ZStack(alignment: .top) {
                if controller.isConfirmingMaterial, controller.stagingDraft != nil {
                    LessonMaterialConfirmationView(controller: controller)
                } else if controller.showingOriginalSourceOnly, let original = controller.originalQuestionImage ?? controller.activeBackdropImage {
                    LessonOriginalQuestionView(
                        image: original,
                        onViewportChange: { viewport in
                            controller.originalQuestionNormalizedViewport = viewport
                        }
                    )
                    .accessibilityIdentifier("lesson.originalQuestion")
                } else {
                    whiteboardStage
                }

                if let toast = activeFloatingToast {
                    floatingNoticeToast(toast)
                        .padding(.top, 10)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.18), value: activeFloatingToast?.id)

            if !controller.isConfirmingMaterial {
                lessonProgressRuler
                playerControlBar
                Rectangle().fill(IBColor.lineHairline).frame(height: 1)
                askComposerBar
            }
        }
        .background(IBColor.surface)
        .onChange(of: rawToastSignature) { _, _ in
            dismissedToastID = nil
        }
        .onAppear {
            controller.syncExternalProjectionPreference()
        }
        .onReceive(NotificationCenter.default.publisher(for: .owlLunaExternalDisplayChanged)) { _ in
            controller.syncExternalProjectionPreference()
        }
        .sheet(isPresented: $showingHistorySheet) {
            LessonHistoryDrawerSheet(controller: controller) {
                showingHistorySheet = false
            }
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showingShareSheet, onDismiss: cleanupSharedSVG) {
            if let url = shareSVGFileURL {
                LessonActivityShareSheet(items: [url])
            }
        }
    }

    // MARK: 四区固定护眼白板（zone_problem + zone_visual + zone_derivation + zone_formula_dock）

    private var activeCanvasPalette: LessonBoardCanvasPalette {
        LessonBoardCanvasPalette(isBlackboardDark: controller.canvasTheme == .blackboardDark)
    }

    private var whiteboardStage: some View {
        let palette = activeCanvasPalette
        let problemText = resolvedProblemZoneText
        let problemVisuals = controller.currentSnapshot.activeSyncVisuals.filter { $0.zone == .zoneProblem }
        let photo = controller.currentSnapshot.photoLayout
        let hasProblemZone = photo == nil && (!problemText.isEmpty || !problemVisuals.isEmpty)

        return VStack(spacing: 0) {
            // 1. zone_problem：顶部固定原题干条（支持激光扫读、瞬态圈画淡出与原地微注）
            if hasProblemZone {
                LessonBoardProblemZoneView(
                    problemText: problemText,
                    visuals: problemVisuals,
                    currentStage: controller.currentSnapshot.currentStage,
                    palette: palette
                )
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)
            }

            // 2. zone_visual（左图）+ zone_derivation（右演算）+ zone_formula_dock（右下常驻公式停靠条）
            GeometryReader { proxy in
                let useSideBySide: Bool = {
                    switch controller.boardLayoutMode {
                    case .sideBySide: return true
                    case .stacked: return false
                    case .auto: return proxy.size.width >= 720
                    }
                }()

                if photo == .textOnly, !LessonDiagramLayout.hasDrawing(controller.currentSnapshot),
                   controller.geometryCoordinator == nil, !controller.isTeacherAnnotationEnabled {
                    questionAndWork(palette: palette)
                } else if useSideBySide {
                    HStack(spacing: 0) {
                        LessonBoardLeftStageView(controller: controller, palette: palette)
                            .frame(width: max(300, proxy.size.width * 0.50))
                        Rectangle()
                            .fill(palette.divider)
                            .frame(width: 1)
                        questionAndWork(palette: palette)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        LessonBoardLeftStageView(controller: controller, palette: palette)
                            .frame(height: min(proxy.size.height * 0.48, 430))
                        Rectangle()
                            .fill(palette.divider)
                            .frame(height: 1)
                        questionAndWork(palette: palette)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .background(palette.background)
    }

    @ViewBuilder
    private func questionAndWork(palette: LessonBoardCanvasPalette) -> some View {
        if controller.currentSnapshot.photoLayout != nil {
            LessonPhotoQuestionColumn(
                snapshot: controller.currentSnapshot, questionTextImage: controller.questionTextImage,
                theme: controller.canvasTheme
            ) {
                LessonBoardRightColumnView(controller: controller, palette: palette)
            }
        } else {
            LessonBoardRightColumnView(controller: controller, palette: palette)
        }
    }

    private var resolvedProblemZoneText: String {
        let primary = controller.problemZoneText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { return primary }
        let snap = controller.currentSnapshot.problemText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !snap.isEmpty { return snap }
        return controller.state.source.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 唯一一条清爽顶栏（全屏答疑台 50pt / 编辑器内嵌板 44pt）

    @ViewBuilder
    private var unifiedHeaderBar: some View {
        if let chrome = deskChrome {
            fullScreenDeskHeaderBar(chrome: chrome)
        } else {
            embeddedPanelHeaderBar
        }
    }

    private func fullScreenDeskHeaderBar(chrome: LessonBoardDeskChrome) -> some View {
        HStack(spacing: 8) {
            Button(action: chrome.onBack) {
                HStack(spacing: 4) {
                    InkBridgeIcon(.chevronLeft, size: 15, color: IBColor.textPrimary)
                    Text(chrome.backTitle)
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("homeQA.backButton")

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 16)

            HStack(spacing: 6) {
                InkBridgeIcon(.aiTutor, size: 16, color: IBColor.accent)
                Text("AI 讲题")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
            }

            compactStatusIndicator

            Spacer(minLength: 8)

            // 原题 / 当前图切换（仅带原题底图时出现）
            if (controller.activeBackdropImage != nil || controller.originalQuestionImage != nil) && !controller.isConfirmingMaterial {
                sourceTogglePill(compact: false)
            }

            // 外接显示器纯净投屏开关（仅连接外接屏时出现，克制零冗余 HUD）
            if externalDisplay.isConnected && !controller.isConfirmingMaterial {
                projectionTogglePill(compact: false)
            }

            // 传图 / 拍照统一入口菜单
            Menu {
                Button("拍照拍题", action: chrome.onPickCamera)
                Button("从相册选取题图", action: chrome.onPickPhoto)
                Button("导入文件（PDF / 图片 / 文本 / HTML）", action: chrome.onImportFile)
                Button("临时手写草稿板", action: chrome.onOpenScratchpad)
                Button("粘贴剪贴板图片", action: chrome.onPasteClipboard)
                Divider()
                Button("空白白板直接语音提问", action: chrome.onStartBlankVoice)
            } label: {
                HStack(spacing: 5) {
                    InkBridgeIcon(.importDoc, size: 14, color: IBColor.textPrimary)
                    Text("传图 / 拍照")
                        .font(IBFont.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceRaised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )
            }
            .accessibilityIdentifier("homeQA.uploadMenu")

            // 批注开关
            if !controller.isConfirmingMaterial {
                annotationTogglePill(compact: false)
            }

            // 历史抽屉
            Button {
                LessonHistoryStore.shared.reloadIndex()
                showingHistorySheet = true
            } label: {
                HStack(spacing: 4) {
                    InkBridgeIcon(.clock, size: 14, color: IBColor.textSecondary)
                    Text("历史")
                        .font(IBFont.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("homeQA.historyButton")

            // 保存菜单（保存为新笔记 / 导出静态 SVG）
            Menu {
                Button("保存为新笔记", action: chrome.onSaveAsNewNotebook)
                    .disabled(chrome.isSavingNotebook || controller.isSaving)
                Button("导出离线静态 SVG") {
                    exportStaticSVGFile()
                }
            } label: {
                HStack(spacing: 5) {
                    if chrome.isSavingNotebook || controller.isSaving {
                        ProgressView().controlSize(.mini)
                    } else {
                        InkBridgeIcon(.note, size: 14, color: IBColor.accent)
                    }
                    Text(chrome.isSavingNotebook || controller.isSaving ? "保存中" : "保存")
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.accentSoft)
                )
            }
            .disabled(chrome.isSavingNotebook || controller.isSaving)
            .accessibilityIdentifier("homeQA.saveAsNotebookButton")

            // ⋯ 次要与偏好菜单
            overflowOptionsMenu(onOpenSettings: chrome.onOpenTeachingSettings, compact: false)
        }
        .padding(.leading, chrome.topBarLeadingInset)
        .padding(.trailing, 14)
        .frame(height: 50)
        .background(IBColor.surface)
    }

    private var embeddedPanelHeaderBar: some View {
        HStack(spacing: 7) {
            HStack(spacing: 5) {
                InkBridgeIcon(.aiTutor, size: 15, color: IBColor.accent)
                Text("AI 讲题")
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
            }

            compactStatusIndicator

            Spacer(minLength: 6)

            if (controller.activeBackdropImage != nil || controller.originalQuestionImage != nil) && !controller.isConfirmingMaterial {
                sourceTogglePill(compact: true)
            }

            if externalDisplay.isConnected && !controller.isConfirmingMaterial {
                projectionTogglePill(compact: true)
            }

            if !controller.isConfirmingMaterial {
                annotationTogglePill(compact: true)
            }

            // 保留回写菜单（明确区分一次保留一种类型）
            Menu {
                if presentationMode == .fullScreenDesk {
                    Button("保存为新笔记") {
                        controller.requestSave(mode: .newNotebook)
                    }
                } else {
                    Button("保留可编辑笔迹至原页") {
                        controller.requestSave(mode: .editableInk)
                    }
                    Button("保留当前静态画面至原页") {
                        controller.requestSave(mode: .boardSnapshotImage)
                    }
                    if controller.geometryCoordinator != nil {
                        Button("保留动态二维几何图卡") {
                            controller.requestSave(mode: .pinnedDynamicGeometry)
                        }
                    }
                }
                Divider()
                Button("导出离线静态 SVG") {
                    exportStaticSVGFile()
                }
            } label: {
                HStack(spacing: 4) {
                    if controller.isSaving {
                        ProgressView().controlSize(.mini)
                    } else {
                        InkBridgeIcon(.share, size: 13, color: IBColor.accent)
                    }
                    Text(controller.isSaving ? "保存中" : "保留")
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(IBColor.accentSoft, in: Capsule())
            }
            .disabled(controller.isSaving)

            Button {
                LessonHistoryStore.shared.reloadIndex()
                showingHistorySheet = true
            } label: {
                InkBridgeIcon(.clock, size: 14, color: IBColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(IBColor.surfaceSunken, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("讲题历史")

            overflowOptionsMenu(onOpenSettings: controller.onOpenAISettings, compact: true)

            Button(action: onClose) {
                InkBridgeIcon(.close, size: 14, color: IBColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(IBColor.surfaceSunken, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭讲题板")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(IBColor.surface)
    }

    private func sourceTogglePill(compact: Bool) -> some View {
        Button {
            controller.showingOriginalSourceOnly.toggle()
        } label: {
            Text(controller.showingOriginalSourceOnly ? "返回讲解" : "原题")
                .font(IBFont.caption)
                .foregroundStyle(controller.showingOriginalSourceOnly ? IBColor.onAccent : IBColor.textSecondary)
                .padding(.horizontal, compact ? 8 : 10)
                .frame(height: compact ? 28 : 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(controller.showingOriginalSourceOnly ? IBColor.accent : IBColor.surfaceSunken)
                )
        }
        .buttonStyle(.plain)
    }

    private func projectionTogglePill(compact: Bool) -> some View {
        let isProjecting = controller.isExternalProjectionEnabled
        return Button {
            controller.toggleExternalProjection()
        } label: {
            HStack(spacing: 4) {
                InkBridgeIcon(
                    .projector,
                    size: 13.5,
                    color: isProjecting ? IBColor.onAccent : IBColor.textSecondary
                )
                Text(isProjecting ? "投屏中" : "投屏")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .lineLimit(1)
            }
            .foregroundStyle(isProjecting ? IBColor.onAccent : IBColor.textSecondary)
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: compact ? 28 : 30)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(isProjecting ? IBColor.accent : IBColor.surfaceSunken)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lesson.projectionToggle")
        .accessibilityLabel(isProjecting ? "停止 AI 讲题投屏" : "投屏 AI 讲题到外接显示器")
    }

    private func annotationTogglePill(compact: Bool) -> some View {
        Button {
            controller.isTeacherAnnotationEnabled.toggle()
        } label: {
            HStack(spacing: 4) {
                InkBridgeIcon(
                    .pen,
                    size: 13,
                    color: controller.isTeacherAnnotationEnabled ? IBColor.onAccent : IBColor.textSecondary
                )
                Text("批注")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
            }
            .foregroundStyle(controller.isTeacherAnnotationEnabled ? IBColor.onAccent : IBColor.textSecondary)
            .padding(.horizontal, compact ? 8 : 9)
            .frame(height: compact ? 28 : 30)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(controller.isTeacherAnnotationEnabled ? IBColor.accent : IBColor.surfaceSunken)
            )
        }
        .buttonStyle(.plain)
    }

    private func overflowOptionsMenu(onOpenSettings: (() -> Void)?, compact: Bool) -> some View {
        Menu {
            Menu("学段 · \(controller.gradeLevel.displayTitle)") {
                ForEach(LessonGradeLevel.allCases) { level in
                    Button {
                        controller.gradeLevel = level
                    } label: {
                        if controller.gradeLevel == level {
                            Label(level.displayTitle, systemImage: "checkmark")
                        } else {
                            Text(level.displayTitle)
                        }
                    }
                }
            }

            Menu("画布主题 · \(controller.canvasTheme.displayTitle)") {
                ForEach(LessonCanvasTheme.allCases) { theme in
                    Button {
                        controller.canvasTheme = theme
                    } label: {
                        if controller.canvasTheme == theme {
                            Label(theme.displayTitle, systemImage: "checkmark")
                        } else {
                            Text(theme.displayTitle)
                        }
                    }
                }
            }

            Menu("语速 · \(formattedRate(controller.speechRate))") {
                ForEach(Self.speechRateChoices, id: \.self) { rate in
                    Button {
                        controller.speechRate = rate
                    } label: {
                        if abs(controller.speechRate - rate) < 0.01 {
                            Label(formattedRate(rate), systemImage: "checkmark")
                        } else {
                            Text(formattedRate(rate))
                        }
                    }
                }
            }

            Menu("教学风格 · \(shortStyleLabel(controller.teachingStyle))") {
                Button("正常精讲") { controller.teachingStyle = .detailed }
                Button("仅给提示") { controller.teachingStyle = .hintsOnly }
                Button("从错步讲") { controller.teachingStyle = .errorFocused }
            }

            Button(controller.showSubtitles ? "隐藏口播字幕" : "显示口播字幕") {
                controller.showSubtitles.toggle()
            }

            Menu("白板布局") {
                Button("自动双栏") { controller.boardLayoutMode = .auto }
                Button("左右分栏") { controller.boardLayoutMode = .sideBySide }
                Button("上下分栏") { controller.boardLayoutMode = .stacked }
            }

            Divider()

            if !controller.previousBoardStates.isEmpty {
                Button("上一板") {
                    controller.goToPreviousBoard()
                }
            }

            if !controller.state.plan.steps.isEmpty {
                Button("重讲本步") {
                    controller.replayCurrentStep()
                }
                Button("重播整轮") {
                    controller.replayFullTurn()
                }
            }

            Button("清空演示", role: .destructive) {
                controller.clearCurrentDemo()
            }

            if let onOpenSettings {
                Divider()
                Button("AI 讲题设置", action: onOpenSettings)
            }
        } label: {
            InkBridgeIcon(.more, size: compact ? 14 : 15, color: IBColor.textSecondary)
                .frame(width: compact ? 28 : 30, height: compact ? 28 : 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
        }
        .accessibilityLabel("更多讲题控制")
    }

    /// 精巧单行实时状态点 + 短词（绝不用长句撑破顶栏）
    private var compactStatusIndicator: some View {
        let info = compactStatusDescriptor
        return HStack(spacing: 5) {
            Circle()
                .fill(info.color)
                .frame(width: 6.5, height: 6.5)
            Text(info.text)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textSecondary)
                .lineLimit(1)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(IBColor.surfaceSunken, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactStatusDescriptor: (color: Color, text: String) {
        switch controller.uiStatus {
        case .listening:
            return controller.isMicMuted ? (IBColor.textTertiary, "已关麦") : (IBColor.success, "聆听中")
        case .transcribing:
            return (IBColor.success, "识别中")
        case .teachingStep(let current, let total):
            return (IBColor.accent, "\(current)/\(max(current, total)) 拍")
        case .viewingProblem:
            return (IBColor.aiCyan, "看题中")
        case .waitingForAnswer:
            return (IBColor.aiCyan, "构思中")
        case .awaitingMicrophone:
            return (IBColor.aiCyan, "开启语音")
        case .paused:
            return (IBColor.warning, "已暂停")
        case .waitingForStudent:
            return (IBColor.accent, "等你作答")
        case .anchorConfirmationNeeded:
            return (IBColor.warning, "核对题图")
        case .needsModelConfiguration:
            return (IBColor.danger, "需配置")
        case .savePendingRetry:
            return (IBColor.warning, "待重试")
        case .recoverableError:
            return (IBColor.danger, "需重试")
        case .ready, .awaitingMaterial:
            return (IBColor.textTertiary, "就绪")
        }
    }

    // MARK: 居中悬浮半透明胶囊 Toast（替代旧全宽红色横幅，绝不挤压白板）

    private var rawToastSignature: String {
        let err = controller.bannerErrorMessage ?? ""
        let save = controller.saveFeedbackMessage ?? ""
        let transient = controller.toastMessage ?? ""
        return "\(err)|\(save)|\(transient)"
    }

    private var activeFloatingToast: FloatingToastItem? {
        if deskChrome?.hasExternalToast == true {
            return nil
        }

        if let err = controller.bannerErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !err.isEmpty {
            let id = "err:\(err)"
            if dismissedToastID != id {
                if controller.needsModelSetup {
                    return FloatingToastItem(
                        id: id,
                        kind: .warning,
                        message: err,
                        actionTitle: "去设置",
                        action: .openSettings,
                        dismissTarget: .bannerError
                    )
                }
                if !controller.lastSubmittedQuestionText.isEmpty {
                    return FloatingToastItem(
                        id: id,
                        kind: .error,
                        message: err,
                        actionTitle: "重试",
                        action: .retryQuestion,
                        dismissTarget: .bannerError
                    )
                }
                return FloatingToastItem(
                    id: id,
                    kind: .error,
                    message: err,
                    actionTitle: nil,
                    action: nil,
                    dismissTarget: .bannerError
                )
            }
        }

        if let saveMsg = controller.saveFeedbackMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saveMsg.isEmpty {
            let id = "save:\(saveMsg)"
            if dismissedToastID != id {
                if let retryMode = controller.pendingRetrySaveMode {
                    return FloatingToastItem(
                        id: id,
                        kind: .warning,
                        message: saveMsg,
                        actionTitle: "重试保留",
                        action: .retrySave(retryMode),
                        dismissTarget: .saveFeedback
                    )
                }
                return FloatingToastItem(
                    id: id,
                    kind: .success,
                    message: saveMsg,
                    actionTitle: nil,
                    action: nil,
                    dismissTarget: .saveFeedback
                )
            }
        }

        if let transient = controller.toastMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
           !transient.isEmpty {
            let hasCallback = controller.onToastAction != nil && !(controller.toastActionTitle?.isEmpty ?? true)
            return FloatingToastItem(
                id: "toast:\(transient)",
                kind: .info,
                message: transient,
                actionTitle: hasCallback ? controller.toastActionTitle : nil,
                action: hasCallback ? .customToastCallback : nil,
                dismissTarget: .transientToast
            )
        }

        return nil
    }

    private func floatingNoticeToast(_ toast: FloatingToastItem) -> some View {
        let dotColor: Color = {
            switch toast.kind {
            case .error: return IBColor.danger
            case .warning: return IBColor.warning
            case .success: return IBColor.success
            case .info: return IBColor.accent
            }
        }()

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)

            Text(toast.message)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let actionTitle = toast.actionTitle, let action = toast.action {
                Button(actionTitle) {
                    switch action {
                    case .openSettings:
                        controller.onOpenAISettings?()
                    case .retryQuestion:
                        controller.retryLastQuestion()
                    case .retrySave(let mode):
                        controller.requestSave(mode: mode)
                    case .customToastCallback:
                        let cb = controller.onToastAction
                        controller.dismissToast()
                        cb?()
                    }
                }
                .font(IBFont.caption)
                .fontWeight(.semibold)
                .foregroundStyle(toast.kind == .warning && action == .openSettings ? IBColor.onAccent : IBColor.accent)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(toast.kind == .warning && action == .openSettings ? IBColor.accent : IBColor.accentSoft)
                )
                .buttonStyle(.plain)
            }

            Button {
                switch toast.dismissTarget {
                case .saveFeedback:
                    controller.saveFeedbackMessage = nil
                case .transientToast:
                    controller.dismissToast()
                case .bannerError:
                    dismissedToastID = toast.id
                }
            } label: {
                InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .background(IBColor.glassStrong.opacity(0.65), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .stroke(IBColor.lineStrong.opacity(0.7), lineWidth: 0.75)
        )
        .ibShadow(.sm)
        .frame(maxWidth: 560)
    }

    // MARK: 2pt 贴底细进度条（直观呈现当前讲解推进进度，零冗余占高）

    private var lessonProgressFraction: Double {
        let steps = controller.state.plan.steps
        guard !steps.isEmpty else { return 0 }
        if controller.state.phase == .ended { return 1.0 }
        let idx = min(max(0, controller.state.currentStepIndex), steps.count - 1)
        let stepProgress = min(1.0, max(0.0, controller.currentFrame?.normalizedProgress ?? controller.state.currentStepProgress))
        return min(1.0, max(0.0, (Double(idx) + stepProgress) / Double(steps.count)))
    }

    private var lessonProgressRuler: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(IBColor.surfaceSunken)
                Rectangle()
                    .fill(IBColor.accent)
                    .frame(width: max(0, geo.size.width * lessonProgressFraction))
                    .animation(.linear(duration: 0.14), value: lessonProgressFraction)
            }
        }
        .frame(height: 2)
    }

    // MARK: 精简播放器控制条（对齐 BoardTutorMVP .player：唯一主播放键 + ‹ 2/5 › + 口播字幕 + 语速 + 静音）

    private var playerControlBar: some View {
        let steps = controller.state.plan.steps
        let totalSteps = steps.count
        let displayStep = totalSteps > 0 ? min(controller.state.currentStepIndex + 1, totalSteps) : 0

        return HStack(spacing: 8) {
            primaryPlaybackButton

            // 步进器 ‹ 2 / 5 ›
            HStack(spacing: 2) {
                Button {
                    controller.stepPrevious()
                } label: {
                    InkBridgeIcon(
                        .chevronLeft,
                        size: 13,
                        color: (totalSteps > 0 && controller.state.currentStepIndex > 0)
                            ? IBColor.textPrimary
                            : IBColor.textDisabled
                    )
                    .frame(width: 28, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(totalSteps == 0 || controller.state.currentStepIndex <= 0)
                .accessibilityLabel("上一步")

                Text(totalSteps > 0 ? "\(displayStep) / \(totalSteps)" : "— / —")
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(totalSteps > 0 ? IBColor.textSecondary : IBColor.textTertiary)
                    .frame(minWidth: 38)
                    .multilineTextAlignment(.center)

                Button {
                    controller.stepNext()
                } label: {
                    InkBridgeIcon(
                        .chevronRight,
                        size: 13,
                        color: (totalSteps > 0 && controller.state.currentStepIndex + 1 < totalSteps)
                            ? IBColor.textPrimary
                            : IBColor.textDisabled
                    )
                    .frame(width: 28, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(totalSteps == 0 || controller.state.currentStepIndex + 1 >= totalSteps)
                .accessibilityLabel("下一步")
            }

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 18)

            // 当前口播短字幕或实时流式输出草稿（自然占位，不再遮盖左图几何区域）
            HStack(spacing: 5) {
                if playerCaptionDescriptor.isStreaming {
                    LessonStreamingPulseDot(color: IBColor.accent)
                }
                Text(playerCaptionDescriptor.text)
                    .font(IBFont.footnote)
                    .foregroundStyle(playerCaptionDescriptor.color)
                    .lineLimit(2)
                if playerCaptionDescriptor.showCursor {
                    LessonStreamingCursorView(color: IBColor.accent, height: 13)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 学段微标（快捷查看与一键切换：自动 / 小学 / 初中 / 高中）
            Menu {
                ForEach(LessonGradeLevel.allCases) { level in
                    Button {
                        controller.gradeLevel = level
                    } label: {
                        if controller.gradeLevel == level {
                            Label(level.displayTitle, systemImage: "checkmark")
                        } else {
                            Text(level.displayTitle)
                        }
                    }
                }
            } label: {
                Text(controller.gradeLevel == .auto ? "自动学段" : controller.gradeLevel.displayTitle)
                    .font(IBFont.caption2)
                    .foregroundStyle(controller.gradeLevel == .auto ? IBColor.textTertiary : IBColor.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        Capsule(style: .continuous)
                            .fill(controller.gradeLevel == .auto ? IBColor.surfaceSunken : IBColor.accentSoft)
                    )
            }
            .accessibilityLabel("切换学段")

            // 1.0× 轻点循环语速按钮
            Button {
                cycleSpeechRate()
            } label: {
                Text(formattedRate(controller.speechRate))
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(IBColor.textSecondary)
                    .frame(minWidth: 42)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换语速")

            // 静音图标按钮
            Button {
                controller.toggleMuteOutput()
            } label: {
                LessonMiniIcon(
                    controller.isSoundMuted ? .volumeMuted : .volumeOn,
                    size: 16,
                    color: controller.isSoundMuted ? IBColor.textTertiary : IBColor.textSecondary
                )
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(controller.isSoundMuted ? IBColor.surfaceSunken : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isSoundMuted ? "开启语音播报" : "静音")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(IBColor.surface)
    }

    private var primaryPlaybackButton: some View {
        let phase = controller.state.phase
        let steps = controller.state.plan.steps
        let currentProgress = controller.currentFrame?.normalizedProgress ?? controller.state.currentStepProgress
        let isAtFinishedEnd = !steps.isEmpty && (
            phase == .ended
            || (phase == .waiting && controller.state.currentStepIndex + 1 >= steps.count && currentProgress >= 0.96)
        )

        let mode: PrimaryPlayMode = {
            if phase == .playing || phase == .answeringBranch {
                return .pause
            }
            if phase == .requesting || phase == .buffering {
                return .thinking
            }
            if phase == .paused || phase == .interrupted {
                return .resume
            }
            if isAtFinishedEnd {
                return .replay
            }
            if !steps.isEmpty {
                return .resume
            }
            return .start
        }()

        let labelText: String = {
            switch mode {
            case .pause: return "暂停"
            case .thinking: return "暂停"
            case .resume: return "继续"
            case .replay: return "回放"
            case .start: return "开始讲解"
            }
        }()

        return Button {
            switch mode {
            case .pause:
                controller.pause()
            case .thinking:
                controller.interrupt(reason: "已暂停")
            case .resume:
                controller.resume()
            case .replay:
                controller.replayFullTurn()
            case .start:
                controller.startTeaching()
            }
        } label: {
            HStack(spacing: 6) {
                switch mode {
                case .pause:
                    LessonMiniIcon(.pause, size: 13, color: IBColor.onAccent)
                case .thinking:
                    ProgressView()
                        .controlSize(.mini)
                        .tint(IBColor.onAccent)
                case .resume, .start:
                    LessonMiniIcon(.play, size: 13, color: IBColor.onAccent)
                case .replay:
                    LessonMiniIcon(.replay, size: 13, color: IBColor.onAccent)
                }
                Text(labelText)
                    .font(IBFont.footnoteSemibold)
                    .lineLimit(1)
            }
            .foregroundStyle(IBColor.onAccent)
            .padding(.horizontal, 13)
            .frame(minWidth: 84)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(IBColor.accent)
            )
        }
        .buttonStyle(.plain)
    }

    private var playerCaptionDescriptor: (text: String, color: Color, isStreaming: Bool, showCursor: Bool) {
        let isMicActive = controller.isListening && !controller.isMicMuted
        let liveSpeech = controller.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if isMicActive && !liveSpeech.isEmpty {
            return ("正在听：\(liveSpeech)", IBColor.accent, false, false)
        }
        let streamingDraft = controller.liveStreamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isStreamingNow = controller.isStreamingNextBeat
            || controller.state.phase == .requesting
            || controller.state.phase == .buffering
        // 首拍或下一拍刚吐出实时字符时优先呈现流式输出，1~2 秒内即见回复
        if !streamingDraft.isEmpty && (controller.state.phase != .playing || controller.currentSnapshot.publicSubtitle?.isEmpty != false) {
            return (LessonMathTextFormatter.formatPlainMath(streamingDraft), IBColor.textPrimary, true, true)
        }
        if controller.showSubtitles,
           let subtitle = controller.currentSnapshot.publicSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subtitle.isEmpty {
            return (LessonMathTextFormatter.formatPlainMath(subtitle), IBColor.textPrimary, false, false)
        }
        if isStreamingNow {
            return (controller.statusMessage, IBColor.textSecondary, true, false)
        }
        if controller.state.plan.steps.isEmpty {
            return ("点击「开始讲解」，或直接在下方输入或语音提问", IBColor.textTertiary, false, false)
        }
        if controller.showSubtitles,
           let stepTitle = controller.state.currentStep?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stepTitle.isEmpty {
            return (LessonMathTextFormatter.formatPlainMath(stepTitle), IBColor.textSecondary, false, false)
        }
        return (controller.statusMessage, IBColor.textTertiary, false, false)
    }

    // MARK: 最底一行输入与对话条（对齐 BoardTutorMVP #ask：麦克风胶囊 + IME 安全输入框 + 条件「说完了」+ 发送）

    private var askComposerBar: some View {
        let isMicActive = controller.isListening && !controller.isMicMuted
        let liveSpeech = controller.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSpeakingNow = isMicActive && (!liveSpeech.isEmpty || controller.uiStatus == .transcribing)

        return HStack(spacing: 8) {
            // 左侧醒目「开始对话 / 结束对话」麦克风胶囊
            Button {
                controller.toggleMicrophone()
            } label: {
                HStack(spacing: 6) {
                    if isMicActive {
                        micLevelBars
                    } else {
                        LessonMiniIcon(.mic, size: 15, color: IBColor.accent)
                    }
                    Text(isMicActive ? "结束对话" : "开始对话")
                        .font(IBFont.footnoteSemibold)
                        .lineLimit(1)
                }
                .foregroundStyle(isMicActive ? IBColor.onAccent : IBColor.accent)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isMicActive ? IBColor.danger : IBColor.accentSoft)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isMicActive ? "结束语音对话" : "开始连续语音对话")

            // 中央：实时转写或中文输入法组合态安全文本输入框
            if isSpeakingNow && !liveSpeech.isEmpty {
                Text(liveSpeech)
                    .font(IBFont.subhead)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .padding(.horizontal, 4)
            } else {
                LessonIMESafeTextField(
                    text: $controller.draftQuestionText,
                    placeholder: isMicActive
                        ? "正在聆听，说完停顿自动发送，或直接输入问题…"
                        : "直接提问，或点左侧麦克风连续对话（回车发送）",
                    onCommitConfirmed: {
                        controller.submitTextQuestion(controller.draftQuestionText)
                    }
                )
                .frame(height: 34)

                if !controller.lastSubmittedQuestionText.isEmpty && controller.draftQuestionText.isEmpty && !isMicActive {
                    Button("改上问") {
                        controller.editLastQuestion()
                    }
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .buttonStyle(.plain)
                }
            }

            // 仅在说话中显示的「说完了」按钮
            if isSpeakingNow {
                Button("说完了") {
                    controller.commitSpokenUtteranceNow()
                }
                .font(IBFont.caption)
                .fontWeight(.semibold)
                .foregroundStyle(IBColor.danger)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(IBColor.dangerSoft)
                )
                .buttonStyle(.plain)
            }

            // 右侧发送图标按钮
            Button {
                controller.submitTextQuestion(controller.draftQuestionText)
            } label: {
                LessonMiniIcon(.send, size: 15, color: canSendDraft ? IBColor.onAccent : IBColor.textDisabled)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(canSendDraft ? IBColor.accent : IBColor.surfaceSunken)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canSendDraft)
            .accessibilityLabel("发送问题")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(IBColor.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    isMicActive ? IBColor.danger.opacity(0.45) : IBColor.lineStrong.opacity(0.75),
                    lineWidth: 1
                )
        )
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(IBColor.surface)
    }

    private var canSendDraft: Bool {
        !controller.draftQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var micLevelBars: some View {
        HStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { idx in
                let h = max(4.0, min(14.0, 4.0 + controller.micLevel * (idx == 1 ? 12.0 : 8.0)))
                RoundedRectangle(cornerRadius: 1)
                    .fill(IBColor.onAccent)
                    .frame(width: 2.5, height: h)
            }
        }
    }

    private func cycleSpeechRate() {
        let choices = Self.speechRateChoices
        if let idx = choices.firstIndex(where: { abs($0 - controller.speechRate) < 0.05 }) {
            controller.speechRate = choices[(idx + 1) % choices.count]
        } else {
            controller.speechRate = 1.0
        }
    }

    private func formattedRate(_ rate: Double) -> String {
        if abs(rate - 1.25) < 0.01 { return "1.25×" }
        return String(format: "%.1f×", rate)
    }

    private func shortStyleLabel(_ style: LessonTeachingStyle) -> String {
        switch style {
        case .detailed: return "精讲"
        case .hintsOnly: return "仅提示"
        case .errorFocused: return "错因"
        }
    }

    private func exportStaticSVGFile() {
        let svg = controller.exportCurrentStaticSVG()
        let filename = "InkBridge-Lesson-\(Int(Date().timeIntervalSince1970)).svg"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try svg.write(to: url, atomically: true, encoding: .utf8)
            shareSVGFileURL = url
            showingShareSheet = true
        } catch {
            controller.saveFeedbackMessage = "导出 SVG 失败：\(error.localizedDescription)"
        }
    }

    private func cleanupSharedSVG() {
        if let url = shareSVGFileURL {
            try? FileManager.default.removeItem(at: url)
            shareSVGFileURL = nil
        }
    }
}

// MARK: - 1. 待发素材核对条（预览/切图形态/旋转/可拖锚点校正/可编辑题面）

private struct LessonMaterialConfirmationView: View {
    @Bindable var controller: LessonSessionController

    var body: some View {
        let isPhoto = controller.stagingDraft?.source.kind == .photoAttachment
        let anchors = isPhoto ? [] : controller.stagingEditableAnchors
        ScrollView {
            VStack(alignment: .leading, spacing: IBSpacing.sp5) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("确认本次发送给 AI 老师的题目内容")
                            .font(IBFont.subheadSemibold)
                            .foregroundStyle(IBColor.textPrimary)
                        Text(isPhoto ? "发送下方预览的题图和你补充的条件，原笔记保持不变"
                                     : "仅发送下方预览的题图与核对后的题面，不会自动改动原笔记")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                    }
                    Spacer()
                    Button("移除图片") {
                        controller.discardStagingAttachment()
                    }
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.danger)
                    .buttonStyle(.plain)
                }

                // 切换取材形态（手写+底图合成 / 仅手写 / 整页视口 / 分离双图）
                if let draft = controller.stagingDraft {
                    let modes = draft.availableAttachModes
                    if modes.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: IBSpacing.sp3) {
                                ForEach(modes) { mode in
                                    let selected = controller.stagingAttachMode == mode
                                    Button {
                                        controller.selectStagingAttachMode(mode)
                                    } label: {
                                        Text(mode.displayTitle)
                                            .font(IBFont.caption)
                                            .foregroundStyle(selected ? IBColor.onAccent : IBColor.textSecondary)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(selected ? IBColor.accent : IBColor.surfaceSunken, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                // 带可拖动低置信锚点叠加的题图预览
                if let previewImage = controller.activeBackdropImage {
                    ZStack(alignment: .topTrailing) {
                        GeometryReader { geo in
                            let fitted = aspectFit(imageSize: previewImage.size, in: geo.size)
                            ZStack(alignment: .topLeading) {
                                Image(uiImage: previewImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: fitted.width, height: fitted.height)
                                    .position(x: fitted.midX, y: fitted.midY)

                                // 叠加 OCR 与几何锚点（低置信度标橙色支持拖拽校正与点击确认）
                                ForEach(anchors) { anchor in
                                    let px = fitted.minX + anchor.sourceUV.x * fitted.width
                                    let py = fitted.minY + anchor.sourceUV.y * fitted.height
                                    anchorMarker(anchor)
                                        .position(x: px, y: py)
                                        .gesture(
                                            DragGesture(minimumDistance: 2)
                                                .onChanged { val in
                                                    let u = (val.location.x - fitted.minX) / max(1, fitted.width)
                                                    let v = (val.location.y - fitted.minY) / max(1, fitted.height)
                                                    controller.updateStagingAnchor(id: anchor.id, normalizedUV: CGPoint(x: u, y: v))
                                                }
                                        )
                                        .onTapGesture {
                                            controller.confirmStagingAnchor(id: anchor.id)
                                        }
                                }
                            }
                        }
                        .frame(height: 260)
                        .background(IBColor.paper)
                        .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg))
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.lg)
                                .stroke(IBColor.line, lineWidth: 1)
                        )

                        HStack(spacing: 6) {
                            if !isPhoto && controller.isRecognizingAnchors {
                                Text("识别锚点中…")
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            Button("旋转 90°") {
                                controller.rotateStagingImage()
                            }
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                    }

                    if !anchors.isEmpty {
                        Text("已定位顶点：\(anchors.map(\.name).joined(separator: "、"))（橙色点可拖动微调至交点并自动吸附）")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                    }
                }

                // 拍题只提供可选的补充条件，其他材料保留题面校对。
                VStack(alignment: .leading, spacing: 6) {
                    Text(isPhoto ? "补充条件（可选，AI 直接看图）" : "题面文字与补充条件（可校对修改）")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textSecondary)
                    TextField(isPhoto ? "例如，只讲第（2）问" : "例如：已知 AB = AC，D 是 BC 中点，求证 AD 垂直 BC",
                              text: $controller.stagingEditedSummary, axis: .vertical)
                        .lineLimit(2...4)
                        .font(IBFont.subhead)
                        .padding(10)
                        .background(IBColor.surfaceSunken, in: RoundedRectangle(cornerRadius: IBRadius.md))
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md)
                                .stroke(IBColor.line, lineWidth: 1)
                        )
                }

                // 确认进入实时讲题
                HStack(spacing: IBSpacing.sp4) {
                    Button {
                        controller.confirmMaterialAndProceed(startVoice: true)
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(.chat, size: 16, color: IBColor.onAccent)
                            Text("确认并开始对话")
                                .font(IBFont.subheadSemibold)
                        }
                        .foregroundStyle(IBColor.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(IBColor.accent, in: RoundedRectangle(cornerRadius: IBRadius.lg))
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.confirmMaterialAndProceed(startVoice: false)
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(.aiTutor, size: 16, color: IBColor.textPrimary)
                            Text("确认并开始讲解")
                                .font(IBFont.subheadSemibold)
                        }
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(IBColor.surfaceSunken, in: RoundedRectangle(cornerRadius: IBRadius.lg))
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.lg)
                                .stroke(IBColor.lineStrong, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(IBSpacing.sp6)
        }
    }

    private func anchorMarker(_ anchor: EditableStagingAnchor) -> some View {
        let color = anchor.needsUserConfirmation ? IBColor.warning : IBColor.accent
        return HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
            Text(anchor.name)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(color, in: Capsule())
        }
    }

    private func aspectFit(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let s = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * s
        let h = imageSize.height * s
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

// MARK: - 1.5 四区之一：顶部固定原题干区（zone_problem：激光扫读 / 瞬态圈画淡出 / 原地微注）

/// 拍题的题干固定在推导上方。重绘课堂只展示排版后的数学题干，旧课程仍可展示原裁片。
struct LessonPhotoQuestionColumn<Work: View>: View {
    let snapshot: LessonPresentationSnapshot
    let questionTextImage: UIImage?
    var theme: LessonCanvasTheme = .warmIvory
    var onExternalDisplay = false
    @ViewBuilder var work: () -> Work
    @State private var measuredHeight: CGFloat = 0

    var body: some View {
        let palette = LessonBoardCanvasPalette(isBlackboardDark: theme == .blackboardDark)
        let text = snapshot.problemText.trimmingCharacters(in: .whitespacesAndNewlines)
        GeometryReader { proxy in
            let cap = max(1, proxy.size.height * 0.45)
            VStack(spacing: 0) {
                if snapshot.photoLayout != .vectorBoard, let image = questionTextImage, image.size.width > 0, image.size.height > 0 {
                    let width = max(1, proxy.size.width - 24)
                    let naturalHeight = width * image.size.height / image.size.width
                    let height = min(naturalHeight, max(1, cap - 16))
                    Group {
                        if !onExternalDisplay, naturalHeight > height {
                            ScrollView(.vertical) {
                                Image(uiImage: image).resizable().scaledToFit().frame(width: width)
                            }
                        } else {
                            Image(uiImage: image).resizable().scaledToFit()
                        }
                    }
                    .frame(width: width, height: height)
                    .accessibilityLabel(text.isEmpty ? "原题题干" : text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.secondarySurface)
                    Rectangle().fill(palette.divider).frame(height: 1)
                } else if !text.isEmpty {
                    ScrollView {
                        LessonBoardProblemZoneView(
                            problemText: text, visuals: snapshot.activeSyncVisuals.filter { $0.zone == .zoneProblem },
                            currentStage: snapshot.currentStage, palette: palette, inColumn: true,
                            vectorBoard: snapshot.photoLayout == .vectorBoard
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(cap, measuredHeight > 0 ? measuredHeight : cap))
                    Rectangle().fill(palette.divider).frame(height: 1)
                }
                work().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// 只接收公开快照与原题裁片，投屏不读取教师会话或未揭晓步骤。
struct LessonProjectedPhotoBoard: View {
    let snapshot: LessonPresentationSnapshot
    let backdrop: UIImage?
    let imageRect: LessonRect?
    let questionTextImage: UIImage?
    var theme: LessonCanvasTheme = .warmIvory
    var teacherAnnotation: PKDrawing = PKDrawing()
    var geometrySnapshotImage: UIImage? = nil

    var body: some View {
        let palette = LessonBoardCanvasPalette(isBlackboardDark: theme == .blackboardDark)
        GeometryReader { proxy in
            let horizontal = proxy.size.width >= 640
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if snapshot.photoLayout != .textOnly || LessonDiagramLayout.hasDrawing(snapshot) || !teacherAnnotation.strokes.isEmpty || geometrySnapshotImage != nil {
                    LessonProjectedDiagram(
                        snapshot: snapshot,
                        backdrop: backdrop,
                        imageRect: imageRect,
                        theme: theme,
                        teacherAnnotation: teacherAnnotation,
                        geometrySnapshotImage: geometrySnapshotImage
                    )
                    .frame(width: horizontal ? proxy.size.width * 0.52 : nil,
                           height: horizontal ? nil : proxy.size.height * 0.48)
                    Rectangle().fill(palette.divider).frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
                }
                LessonPhotoQuestionColumn(snapshot: snapshot, questionTextImage: questionTextImage, theme: theme, onExternalDisplay: true) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(snapshot.revealedLines.filter { !$0.visibleText.isEmpty }, id: \.stepID) { line in
                                HStack(alignment: .top, spacing: 10) {
                                    Text("\(line.stepIndex + 1)").font(IBFont.body.monospacedDigit())
                                        .foregroundStyle(palette.focus)
                                    LessonMathRichLineView(
                                        text: line.visibleText, highlightRanges: line.highlightRanges,
                                        baseInkColor: palette.defaultInk, fontSize: 20
                                    )
                                    .equatable()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(14)
                    }
                    .defaultScrollAnchor(.bottom)
                    .defaultScrollAnchor(.top, for: .alignment)
                }
            }
        }
        .background(palette.background)
    }
}

/// 纯净观众版 AI 讲题全屏外接投屏视图：
/// - 支持原题放大/平移实时同步、图文黄金比例双栏与纯文本大字号板书；
/// - 统一使用标准数学排版组件（上下真分数、上下标、语义高亮），严禁裸露原始 ASCII 数学公式；
/// - 实时叠绘教师手写批注（`PKDrawing`）、动态几何快照与激光提示；
/// - 绝不包含任何 iPad 端按钮、历史抽屉、拍照入口、语音输入框或未揭晓步骤。
struct LessonExternalAudienceBoardView: View {
    let snapshot: LessonPresentationSnapshot
    let backdrop: UIImage?
    let imageRect: LessonRect?
    let questionTextImage: UIImage?
    let showSubtitles: Bool
    let canvasTheme: LessonCanvasTheme
    let boardLayoutMode: AITeachingBoardLayoutMode
    let teacherAnnotationDrawing: PKDrawing
    let showingOriginalSourceOnly: Bool
    let originalQuestionImage: UIImage?
    let originalQuestionNormalizedViewport: CGRect
    let geometrySnapshotImage: UIImage?

    private var palette: LessonBoardCanvasPalette {
        LessonBoardCanvasPalette(isBlackboardDark: canvasTheme == .blackboardDark)
    }

    private var hasVisualStage: Bool {
        if snapshot.photoLayout == .textOnly {
            return LessonDiagramLayout.hasDrawing(snapshot)
                || !teacherAnnotationDrawing.strokes.isEmpty
                || geometrySnapshotImage != nil
        }
        return backdrop != nil
            || !snapshot.visibleObjects.isEmpty
            || !snapshot.activeHighlights.isEmpty
            || !snapshot.visibleVertexLabels.isEmpty
            || snapshot.activeSyncVisuals.contains { $0.zone == .zoneVisual && $0.opacity > 0.01 }
            || !teacherAnnotationDrawing.strokes.isEmpty
            || geometrySnapshotImage != nil
    }

    private var hasTextBoardContent: Bool {
        let hasProblem = !snapshot.problemText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLines = snapshot.revealedLines.contains { !$0.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasDock = !snapshot.formulaDockItems.isEmpty
        return questionTextImage != nil || hasProblem || hasLines || hasDock
    }

    private var cleanSubtitle: String? {
        guard showSubtitles,
              let raw = snapshot.publicSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return LessonMathTextFormatter.formatPlainMath(raw)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            palette.background

            if showingOriginalSourceOnly, let original = originalQuestionImage {
                originalQuestionStage(original)
            } else if !hasVisualStage && !hasTextBoardContent {
                standbyAudienceBoard
            } else {
                teachingAudienceStage
            }

            if let subtitle = cleanSubtitle {
                Text(subtitle)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Color(white: 0.08, opacity: 0.86), in: Capsule(style: .continuous))
                    .padding(.horizontal, 36)
                    .padding(.bottom, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func originalQuestionStage(_ image: UIImage) -> some View {
        GeometryReader { proxy in
            let viewport = originalQuestionNormalizedViewport
            let safeViewport = (viewport.width > 0.01 && viewport.height > 0.01 && viewport.minX.isFinite && viewport.minY.isFinite)
                ? viewport
                : CGRect(x: 0, y: 0, width: 1, height: 1)
            let frame = PresentationStage.pageFrame(pageSize: image.size, viewport: safeViewport, in: proxy.size)
            Image(uiImage: image)
                .resizable()
                .frame(width: max(1, frame.width), height: max(1, frame.height))
                .position(x: frame.midX, y: frame.midY)
        }
        .clipped()
    }

    private var standbyAudienceBoard: some View {
        ZStack {
            draftingDotGrid
            VStack(spacing: 12) {
                Text("墨页 · AI 讲题")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(palette.defaultInk.opacity(0.76))
                Text("板书与讲解画面将在此同步呈现")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private var teachingAudienceStage: some View {
        GeometryReader { proxy in
            let useSideBySide: Bool = {
                switch boardLayoutMode {
                case .sideBySide: return true
                case .stacked: return false
                case .auto: return proxy.size.width >= 640
                }
            }()

            if !hasVisualStage {
                rightBoardColumn(wideFont: true)
                    .frame(maxWidth: min(proxy.size.width, 1080), maxHeight: .infinity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !hasTextBoardContent {
                visualStagePanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if useSideBySide {
                HStack(spacing: 0) {
                    visualStagePanel
                        .frame(width: proxy.size.width * 0.52)
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 1)
                    rightBoardColumn(wideFont: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    visualStagePanel
                        .frame(height: proxy.size.height * 0.48)
                    Rectangle()
                        .fill(palette.divider)
                        .frame(height: 1)
                    rightBoardColumn(wideFont: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var visualStagePanel: some View {
        ZStack {
            palette.background
            draftingDotGrid
            LessonProjectedDiagram(
                snapshot: snapshot,
                backdrop: backdrop,
                imageRect: imageRect,
                theme: canvasTheme,
                teacherAnnotation: teacherAnnotationDrawing,
                geometrySnapshotImage: geometrySnapshotImage
            )
            .padding(14)
        }
    }

    private var draftingDotGrid: some View {
        Canvas { ctx, size in
            let step: CGFloat = 28
            var dots = Path()
            var y = step * 0.5
            while y < size.height {
                var x = step * 0.5
                while x < size.width {
                    dots.addEllipse(in: CGRect(x: x - 0.85, y: y - 0.85, width: 1.7, height: 1.7))
                    x += step
                }
                y += step
            }
            ctx.fill(dots, with: .color(palette.dotGrid))
        }
    }

    private func rightBoardColumn(wideFont: Bool) -> some View {
        let revealed = snapshot.revealedLines.filter { !$0.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let lineFontSize: CGFloat = wideFont ? 24 : 21
        let bottomReserve: CGFloat = cleanSubtitle != nil ? 76 : 20

        return LessonPhotoQuestionColumn(
            snapshot: snapshot,
            questionTextImage: questionTextImage,
            theme: canvasTheme,
            onExternalDisplay: true
        ) {
            VStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        if let title = snapshot.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !title.isEmpty,
                           snapshot.problemText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(LessonMathTextFormatter.formatPlainMath(title))
                                .font(.system(size: wideFont ? 24 : 21, weight: .semibold))
                                .foregroundStyle(palette.defaultInk)
                        }

                        ForEach(revealed, id: \.stepID) { line in
                            HStack(alignment: .top, spacing: 12) {
                                Text("\(line.stepIndex + 1)")
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(palette.focus)
                                    .frame(width: 26, height: 26)
                                    .background(palette.focus.opacity(palette.isBlackboardDark ? 0.20 : 0.12), in: Circle())
                                    .padding(.top, 2)

                                LessonMathRichLineView(
                                    text: line.visibleText,
                                    highlightRanges: line.highlightRanges,
                                    baseInkColor: palette.defaultInk,
                                    fontSize: lineFontSize
                                )
                                .equatable()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(line.stepID == revealed.last?.stepID ? palette.activeStepHighlight : Color.clear)
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, bottomReserve)
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)

                if !snapshot.formulaDockItems.isEmpty {
                    Rectangle().fill(palette.divider).frame(height: 1)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(Array(snapshot.formulaDockItems.enumerated()), id: \.offset) { _, formula in
                                LessonMathRichLineView(
                                    text: formula,
                                    highlightRanges: [],
                                    baseInkColor: palette.derivation,
                                    fontSize: 17
                                )
                                .equatable()
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.milestoneBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(palette.milestoneBorder, lineWidth: 1)
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                    }
                    .background(palette.secondarySurface)
                }
            }
        }
    }
}

/// 查看未裁切的完整原题，双指可放大，旋转屏幕时重新适配，并实时向外接屏同步当前缩放视口。
private struct LessonOriginalQuestionView: UIViewRepresentable {
    let image: UIImage
    var onViewportChange: ((CGRect) -> Void)? = nil

    func makeUIView(context: Context) -> Viewer {
        let viewer = Viewer(frame: .zero)
        viewer.onViewportChange = onViewportChange
        return viewer
    }

    func updateUIView(_ view: Viewer, context: Context) {
        view.onViewportChange = onViewportChange
        view.display(image)
    }

    final class Viewer: UIScrollView, UIScrollViewDelegate {
        private let photo = UIImageView()
        private var fittedSize = CGSize.zero
        private var lastReportedViewport: CGRect = .zero
        var onViewportChange: ((CGRect) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(photo)
            delegate = self
            maximumZoomScale = 6
            contentInsetAdjustmentBehavior = .never
        }

        required init?(coder: NSCoder) { fatalError() }

        func display(_ image: UIImage) {
            guard photo.image !== image else { return }
            photo.image = image
            fittedSize = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = photo.image?.size, size.width > 0, size.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            if fittedSize != bounds.size {
                fittedSize = bounds.size
                setZoomScale(1, animated: false)
                let scale = min(bounds.width / size.width, bounds.height / size.height)
                photo.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
                contentSize = photo.frame.size
            }
            photo.center = CGPoint(x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
            reportCurrentViewport()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            reportCurrentViewport()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            photo.center = CGPoint(x: max(bounds.width, contentSize.width) / 2, y: max(bounds.height, contentSize.height) / 2)
            reportCurrentViewport()
        }

        private func reportCurrentViewport() {
            let photoFrame = photo.frame
            guard photoFrame.width > 1, photoFrame.height > 1, bounds.width > 1, bounds.height > 1 else { return }
            let visible = CGRect(origin: contentOffset, size: bounds.size)
            let clipped = visible.intersection(photoFrame)
            guard !clipped.isNull, !clipped.isEmpty else { return }
            let normalized = CGRect(
                x: max(0, min(1, (clipped.minX - photoFrame.minX) / photoFrame.width)),
                y: max(0, min(1, (clipped.minY - photoFrame.minY) / photoFrame.height)),
                width: max(0.05, min(1, clipped.width / photoFrame.width)),
                height: max(0.05, min(1, clipped.height / photoFrame.height))
            )
            if abs(normalized.minX - lastReportedViewport.minX) > 0.004
                || abs(normalized.minY - lastReportedViewport.minY) > 0.004
                || abs(normalized.width - lastReportedViewport.width) > 0.004
                || abs(normalized.height - lastReportedViewport.height) > 0.004 {
                lastReportedViewport = normalized
                onViewportChange?(normalized)
            }
        }
    }
}

private struct LessonBoardProblemZoneView: View {
    let problemText: String
    let visuals: [LessonActiveSyncVisual]
    let currentStage: LessonBeatStage?
    let palette: LessonBoardCanvasPalette
    var inColumn = false
    var vectorBoard = false

    private struct ProblemTextSpan: Identifiable {
        let id: Int
        let text: String
        let matchedVisual: LessonActiveSyncVisual?
    }

    var body: some View {
        let formattedProblem = LessonMathTextFormatter.formatPlainMath(problemText)
        let badges = visuals.filter { $0.op == .badgeTag && $0.opacity > 0.02 }
        let activeLaser = visuals.first { $0.op == .laserSweep && $0.opacity > 0.02 }
        let inlineVisuals = visuals.filter {
            $0.opacity > 0.02 && ($0.op == .tempCircle || $0.op == .tempBox || $0.op == .tempUnderline || $0.op == .highlighterStroke || $0.op == .laserSweep || $0.op == .pointerTap)
        }

        let arrangement = inColumn
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        VStack(alignment: .leading, spacing: 6) {
            arrangement {
                HStack(spacing: 5) {
                    Text("原题")
                        .font(IBFont.caption2)
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.focus)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.focus.opacity(palette.isBlackboardDark ? 0.18 : 0.11), in: Capsule())

                    if let stage = currentStage {
                        Text(stage.displayTitle)
                            .font(IBFont.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.divider.opacity(0.45), in: Capsule())
                    }
                }
                .padding(.top, 2)

                if inColumn, !formattedProblem.isEmpty, (vectorBoard || inlineVisuals.isEmpty) {
                    LessonMathRichLineView(
                        text: problemText, highlightRanges: problemHighlights(inlineVisuals),
                        baseInkColor: palette.defaultInk, fontSize: vectorBoard ? 18 : 17, wrapProse: vectorBoard
                    )
                        .equatable()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if !formattedProblem.isEmpty {
                    let spans = splitProblemSpans(formattedProblem, visuals: inlineVisuals)
                    LessonWrapFlowLayout(horizontalSpacing: 1, verticalSpacing: 4) {
                        ForEach(spans) { span in
                            problemSpanView(span)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer(minLength: 0)
                }

                // zone_problem 原地微注（如 45° / 10元 / ↑ / ↓）
                if !badges.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(badges) { badge in
                            let label = LessonMathTextFormatter.formatPlainMath(badge.contentText ?? badge.targetText ?? "")
                            if !label.isEmpty {
                                let tint = palette.color(for: badge.colorRole)
                                Text(label)
                                    .font(IBFont.caption2)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(tint.opacity(palette.isBlackboardDark ? 0.18 : 0.12), in: Capsule())
                                    .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 0.8))
                                    .opacity(badge.opacity)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.secondarySurface)
        .overlay(alignment: .bottomLeading) {
            // 激光笔扫读题干柔光轨迹
            if let laser = activeLaser {
                GeometryReader { geo in
                    let p = CGFloat(min(max(laser.progress, 0.0), 1.0))
                    let xPos = max(12, min(geo.size.width - 12, geo.size.width * p))
                    let laserTint = palette.color(for: laser.colorRole == .default ? .strategy : laser.colorRole)
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [laserTint.opacity(0.0), laserTint.opacity(0.28 * laser.opacity), laserTint.opacity(0.85 * laser.opacity)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: xPos, height: 2.2)
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.white, laserTint.opacity(0.95), laserTint.opacity(0.0)],
                                    center: .center,
                                    startRadius: 0.5,
                                    endRadius: 9
                                )
                            )
                            .frame(width: 18, height: 18)
                            .position(x: xPos, y: 1.1)
                    }
                    .opacity(laser.opacity)
                }
                .frame(height: 2.2)
                .allowsHitTesting(false)
            }
        }
    }

    /// 从原文取 UTF-16 范围，沿用整行分式解析，讲到某处时不会把上下分式换成斜杠。
    private func problemHighlights(_ visuals: [LessonActiveSyncVisual]) -> [LessonLineHighlightRange] {
        let source = problemText as NSString
        return visuals.compactMap { visual in
            let phrase = (visual.targetText ?? visual.contentText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { return nil }
            let range = source.range(of: phrase)
            guard range.location != NSNotFound else { return nil }
            let hex: String
            switch visual.colorRole {
            case .strategy: hex = palette.isBlackboardDark ? "#FF8787" : "#BD332B"
            case .derivation: hex = palette.isBlackboardDark ? "#80EABC" : "#137651"
            case .highlighter: hex = palette.isBlackboardDark ? "#FFD673" : "#A75602"
            default: hex = palette.isBlackboardDark ? "#7CD1FF" : "#145BB4"
            }
            return LessonLineHighlightRange(
                range: .init(start: range.location, end: NSMaxRange(range)), colorHex: hex,
                referenceKey: visual.id, label: phrase
            )
        }
    }

    @ViewBuilder
    private func problemSpanView(_ span: ProblemTextSpan) -> some View {
        if let visual = span.matchedVisual {
            let tint = palette.color(for: visual.colorRole == .default ? .focus : visual.colorRole)
            let alpha = visual.opacity
            let prog = CGFloat(min(max(visual.progress, 0.0), 1.0))
            Text(span.text)
                .font(IBFont.subheadMedium)
                .foregroundStyle(palette.defaultInk)
                .padding(.horizontal, (visual.op == .tempCircle || visual.op == .tempBox) ? 5 : 2)
                .padding(.vertical, 1)
                .background {
                    if visual.op == .highlighterStroke || visual.op == .laserSweep {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(visual.op == .highlighterStroke ? palette.highlighter : tint.opacity(0.18))
                            .scaleEffect(x: max(0.05, prog), y: 1, anchor: .leading)
                            .opacity(alpha)
                    } else if visual.op == .tempBox {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(tint.opacity(0.10 * alpha))
                    } else if visual.op == .tempCircle {
                        Capsule(style: .continuous)
                            .fill(tint.opacity(0.09 * alpha))
                    }
                }
                .overlay {
                    if visual.op == .tempCircle {
                        Capsule(style: .continuous)
                            .trim(from: 0, to: prog)
                            .stroke(tint.opacity(0.92 * alpha), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    } else if visual.op == .tempBox {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .trim(from: 0, to: prog)
                            .stroke(tint.opacity(0.92 * alpha), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    } else if visual.op == .tempUnderline {
                        GeometryReader { g in
                            Path { path in
                                let y = g.size.height - 1
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: g.size.width * prog, y: y))
                            }
                            .stroke(tint.opacity(0.95 * alpha), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                        }
                    } else if visual.op == .pointerTap {
                        Circle()
                            .stroke(tint.opacity(0.85 * alpha * (1 - prog * 0.5)), lineWidth: 1.6)
                            .scaleEffect(0.6 + prog * 0.8)
                    }
                }
        } else {
            Text(span.text)
                .font(IBFont.subhead)
                .foregroundStyle(palette.defaultInk.opacity(0.92))
        }
    }

    private func splitProblemSpans(_ text: String, visuals: [LessonActiveSyncVisual]) -> [ProblemTextSpan] {
        guard !visuals.isEmpty else {
            return [ProblemTextSpan(id: 0, text: text, matchedVisual: nil)]
        }
        let ns = text as NSString
        var matches: [(range: NSRange, visual: LessonActiveSyncVisual)] = []
        for visual in visuals {
            let needleRaw = visual.targetText ?? visual.contentText ?? ""
            let needle = LessonMathTextFormatter.formatPlainMath(needleRaw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let r = ns.range(of: needle, options: [.caseInsensitive])
            if r.location != NSNotFound && r.length > 0 {
                matches.append((r, visual))
            }
        }
        guard !matches.isEmpty else {
            // 若没有命中特定短语但有激光扫读/下划线，则按整句柔和渲染
            if let fallback = visuals.first(where: { $0.op == .highlighterStroke || $0.op == .tempUnderline }) {
                return [ProblemTextSpan(id: 0, text: text, matchedVisual: fallback)]
            }
            return [ProblemTextSpan(id: 0, text: text, matchedVisual: nil)]
        }
        matches.sort { $0.range.location < $1.range.location }
        var spans: [ProblemTextSpan] = []
        var cursor = 0
        var nextID = 0
        for item in matches {
            if item.range.location < cursor { continue }
            if item.range.location > cursor {
                let pre = ns.substring(with: NSRange(location: cursor, length: item.range.location - cursor))
                spans.append(ProblemTextSpan(id: nextID, text: pre, matchedVisual: nil))
                nextID += 1
            }
            let hit = ns.substring(with: item.range)
            spans.append(ProblemTextSpan(id: nextID, text: hit, matchedVisual: item.visual))
            nextID += 1
            cursor = item.range.location + item.range.length
        }
        if cursor < ns.length {
            spans.append(ProblemTextSpan(id: nextID, text: ns.substring(from: cursor), matchedVisual: nil))
        }
        return spans
    }
}

// MARK: - 2. 四区之二：左图固定图形舞台（zone_visual：护眼微点阵 + 既有矢量/JSXGraph + 五大名师同步原语）

/// 纸面图、板书和点击共用一次等比变换。坐标保存在 board550 中，旋转设备或投屏仅重新取景。
struct LessonDiagramLayout {
    let boardFrame: CGRect
    let drawingFrame: CGRect
    let imageFrame: CGRect?
    let sourceBoardFrame: CGRect
    let separate: Bool

    static func hasDrawing(_ snapshot: LessonPresentationSnapshot) -> Bool {
        snapshot.visibleObjects.contains { $0.origin != .problem || snapshot.photoLayout == .textOnly || snapshot.photoLayout == .vectorBoard }
            || !snapshot.activeHighlights.isEmpty || snapshot.activeSyncVisuals.contains {
                $0.zone == .zoneVisual && $0.opacity > 0.01 &&
                    !LessonSymbolicTargetResolver.isSourceImageTarget($0.targetText)
            }
    }

    init(size: CGSize, snapshot: LessonPresentationSnapshot, imageRect: LessonRect?, sourceOnly: Bool = false) {
        let width = max(1, snapshot.boardSize.width)
        let height = max(1, snapshot.boardSize.height)
        let board = CGRect(x: 0, y: 0, width: width, height: height)
        let inset = max(0, min(16, min(size.width, size.height) * 0.05))
        var panel = CGRect(x: inset, y: inset, width: max(1, size.width - 2 * inset), height: max(1, size.height - 2 * inset))
        var photoPanel: CGRect?
        let image = snapshot.photoLayout == .vectorBoard ? nil : imageRect.flatMap {
            $0.isValidPositive ? CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) : nil
        }
        let hasBarDiagram = snapshot.activeSyncVisuals.contains {
            $0.zone == .zoneVisual && $0.op == .drawSegment && $0.targetText?.lowercased().hasPrefix("row") == true
        }
        separate = !sourceOnly && image != nil && (snapshot.sourceImageAsReference || hasBarDiagram) && Self.hasDrawing(snapshot)
        if separate, let image {
            let horizontal = panel.width > panel.height * 1.2
            let axis: CGRectEdge = horizontal ? .minXEdge : .minYEdge
            let limit = (horizontal ? panel.width : panel.height) * 0.36
            let ideal = horizontal ? panel.height * image.width / image.height : panel.width * image.height / image.width
            let (reference, rest) = panel.divided(atDistance: min(limit, ideal), from: axis)
            photoPanel = reference
            panel = rest.divided(atDistance: min(inset, limit * 0.2), from: axis).remainder
        }

        // 一笔从起点画到终点时始终使用完整图形的范围。圈注和边缘标记也计入，避免只露出一截弧线。
        let extent = sourceOnly ? board : Self.visibleBounds(snapshot, board: board)
        let scale = min(panel.width / extent.width, panel.height / extent.height)
        let drawing = Self.fit(extent.size, in: panel)
        drawingFrame = drawing
        let frame = CGRect(
            x: drawing.minX - extent.minX * scale, y: drawing.minY - extent.minY * scale,
            width: width * scale, height: height * scale
        )
        boardFrame = frame
        if let image, let photoPanel {
            let displayed = Self.fit(image.size, in: photoPanel)
            imageFrame = displayed
            let imageScale = displayed.width / image.width
            sourceBoardFrame = CGRect(
                x: displayed.minX - image.minX * imageScale, y: displayed.minY - image.minY * imageScale,
                width: width * imageScale, height: height * imageScale
            )
        } else {
            imageFrame = image.map {
                CGRect(x: frame.minX + $0.minX * scale, y: frame.minY + $0.minY * scale,
                       width: $0.width * scale, height: $0.height * scale)
            }
            sourceBoardFrame = frame
        }
    }

    func boardPoint(at location: CGPoint) -> LessonPoint? {
        guard drawingFrame.contains(location), boardFrame.width > 0 else { return nil }
        let scale = LessonSize.board550.width / boardFrame.width
        return LessonPoint(x: (location.x - boardFrame.minX) * scale, y: (location.y - boardFrame.minY) * scale)
    }

    func sourceUV(at location: CGPoint) -> LessonPoint? {
        guard let imageFrame, imageFrame.contains(location) else { return nil }
        return LessonPoint(x: (location.x - imageFrame.minX) / imageFrame.width,
                           y: (location.y - imageFrame.minY) / imageFrame.height)
    }

    private static func fit(_ size: CGSize, in frame: CGRect) -> CGRect {
        let scale = min(frame.width / size.width, frame.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    }

    private static func visibleBounds(_ snapshot: LessonPresentationSnapshot, board: CGRect) -> CGRect {
        // 入场时所有原题对象已带完整的静态几何。按整张图预留点名和注释边距，
        // 不随每一笔的可见长度、临时圈画或解题小字反复改变缩放。
        let vector = snapshot.photoLayout == .vectorBoard
        let hasDiagram = vector && snapshot.visibleObjects.contains { $0.origin == .problem }
        var result = hasDiagram ? CGRect.null : board
        func include(_ point: LessonPoint, x: Double = 0, y: Double = 0) {
            guard point.isFinite, x.isFinite, y.isFinite else { return }
            result = result.union(CGRect(x: point.x - x - 4, y: point.y - y - 4, width: 2 * x + 8, height: 2 * y + 8))
        }
        for obj in snapshot.visibleObjects where obj.visibleFraction > 0 || (vector && obj.origin == .problem) {
            let g = obj.geometry
            for p in g.points { include(p, x: abs(g.rx ?? g.radius ?? 0), y: abs(g.ry ?? g.radius ?? 0)) }
            if obj.kind == .text, let start = g.points.first, let text = g.text {
                let font = g.fontSize ?? 20
                include(LessonPoint(x: start.x + font * Double(text.count), y: start.y - font * 1.25))
            }
            if obj.kind == .path, g.points.isEmpty, let data = g.pathData,
               case .success(let path) = LessonPathSanitizer.parseAndRebuild(data) {
                let bounds = LessonBoardVectorCanvasView.buildPath(from: path.commands, scale: 1, ox: 0, oy: 0).boundingRect
                if !bounds.isNull { result = result.union(bounds.insetBy(dx: -4, dy: -4)) }
            }
        }
        if vector {
            guard !result.isNull else { return board }
            guard hasDiagram else { return result }
            let margin: CGFloat = 32
            return result.insetBy(
                dx: -max(margin, (board.width * 0.70 - result.width) / 2),
                dy: -max(margin, (board.height * 0.70 - result.height) / 2)
            )
        }
        for visual in snapshot.activeSyncVisuals where visual.zone == .zoneVisual && visual.opacity > 0.01 {
            if let r = visual.rect, r.isValidPositive {
                result = result.union(CGRect(x: r.x - 4, y: r.y - 4, width: r.width + 8, height: r.height + 8))
            } else {
                for p in visual.points { include(p, x: 24, y: 24) }
            }
        }
        return result
    }
}

/// 本机和学生屏使用相同的公开图层，不把教师输入、临时批注或未揭示的步骤传给外屏。
struct LessonDiagramSurface: View {
    let snapshot: LessonPresentationSnapshot
    let backdrop: UIImage?
    let layout: LessonDiagramLayout
    var theme: LessonCanvasTheme = .warmIvory
    var sourceOnly = false
    var geometry: LessonGeometryBridgeCoordinator?
    var allowsGeometryInteraction = false

    private func vectors(onPhoto: Bool) -> LessonPresentationSnapshot {
        var layer = snapshot
        layer.visibleObjects.removeAll { ($0.origin == .problem) != onPhoto }
        if onPhoto {
            layer.activeHighlights = []
            layer.penTips = []
            layer.visibleVertexLabels = []
        }
        return layer
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if snapshot.photoLayout != .vectorBoard, let backdrop, let frame = layout.imageFrame {
                Image(uiImage: backdrop)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
            if !sourceOnly {
                if let geometry {
                    LessonGeometryInteractiveView(
                        coordinator: geometry, theme: theme == .blackboardDark ? .dark : .light,
                        isInteractionUnlocked: allowsGeometryInteraction, showExplorationBar: true
                    )
                    .frame(width: layout.boardFrame.width, height: layout.boardFrame.height)
                    .position(x: layout.boardFrame.midX, y: layout.boardFrame.midY)
                }
                let palette = LessonBoardCanvasPalette(isBlackboardDark: theme == .blackboardDark)
                let displayed = LessonVectorBoardGeometry.arrangingCoordinates(in: snapshot)
                if layout.separate && snapshot.visibleObjects.contains(where: { $0.origin == .problem }) {
                    // 独立示意图区出现时，备图老师的只读条件仍跟着左上方的原题，不能一起移到新画板上。
                    LessonBoardVectorCanvasView(snapshot: vectors(onPhoto: true), canvasTheme: theme,
                                                boardFrame: layout.sourceBoardFrame).allowsHitTesting(false)
                    LessonBoardVectorCanvasView(snapshot: vectors(onPhoto: false), canvasTheme: theme,
                                                boardFrame: layout.boardFrame).allowsHitTesting(false)
                } else {
                    LessonBoardVectorCanvasView(snapshot: displayed, canvasTheme: theme, boardFrame: layout.boardFrame)
                        .allowsHitTesting(false)
                }
                LessonBoardSyncVisualCanvasView(
                    snapshot: displayed, palette: palette, boardFrame: layout.boardFrame,
                    photoLayer: layout.separate ? false : nil
                ).allowsHitTesting(false)
                if layout.separate {
                    LessonBoardSyncVisualCanvasView(
                        snapshot: snapshot, palette: palette, boardFrame: layout.sourceBoardFrame, photoLayer: true
                    ).allowsHitTesting(false)
                }
            }
        }
    }
}

struct LessonProjectedDiagram: View {
    let snapshot: LessonPresentationSnapshot
    let backdrop: UIImage?
    let imageRect: LessonRect?
    var theme: LessonCanvasTheme = .warmIvory
    var teacherAnnotation: PKDrawing = PKDrawing()
    var geometrySnapshotImage: UIImage? = nil

    var body: some View {
        GeometryReader { geometry in
            let layout = LessonDiagramLayout(size: geometry.size, snapshot: snapshot, imageRect: imageRect)
            ZStack(alignment: .topLeading) {
                if let geoImage = geometrySnapshotImage {
                    Image(uiImage: geoImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: layout.boardFrame.width, height: layout.boardFrame.height)
                        .position(x: layout.boardFrame.midX, y: layout.boardFrame.midY)
                }
                LessonDiagramSurface(
                    snapshot: snapshot,
                    backdrop: backdrop,
                    layout: layout,
                    theme: theme
                )
                if !teacherAnnotation.strokes.isEmpty {
                    let boardRect = CGRect(origin: .zero, size: CGSize(width: LessonSize.board550.width, height: LessonSize.board550.height))
                    let annotationImage = teacherAnnotation.image(from: boardRect, scale: 2.0)
                    Image(uiImage: annotationImage)
                        .resizable()
                        .frame(width: layout.boardFrame.width, height: layout.boardFrame.height)
                        .position(x: layout.boardFrame.midX, y: layout.boardFrame.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

private struct LessonBoardLeftStageView: View {
    @Bindable var controller: LessonSessionController
    let palette: LessonBoardCanvasPalette

    var body: some View {
        ZStack(alignment: .top) {
            palette.background

            // 细腻护眼微点阵
            Canvas { ctx, size in
                let step: CGFloat = 24
                var dots = Path()
                var y = step * 0.5
                while y < size.height {
                    var x = step * 0.5
                    while x < size.width {
                        dots.addEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
                        x += step
                    }
                    y += step
                }
                ctx.fill(dots, with: .color(palette.dotGrid))
            }
            .allowsHitTesting(false)

            GeometryReader { geo in
                let layout = LessonDiagramLayout(
                    size: geo.size, snapshot: controller.currentSnapshot, imageRect: controller.activeBackdropBoardRect,
                    sourceOnly: controller.showingOriginalSourceOnly
                )
                ZStack(alignment: .topLeading) {
                    LessonDiagramSurface(
                        snapshot: controller.currentSnapshot, backdrop: controller.activeBackdropImage,
                        layout: layout, theme: controller.canvasTheme, sourceOnly: controller.showingOriginalSourceOnly,
                        geometry: controller.geometryCoordinator, allowsGeometryInteraction: controller.isGeometryInteractionUnlocked
                    )
                    if controller.isTeacherAnnotationEnabled {
                        LessonBoardPKCanvasRepresentable(drawing: $controller.teacherAnnotationDrawing)
                            .frame(width: LessonSize.board550.width, height: LessonSize.board550.height)
                            .scaleEffect(layout.boardFrame.width / LessonSize.board550.width)
                            .position(x: layout.boardFrame.midX, y: layout.boardFrame.midY)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard !controller.isTeacherAnnotationEnabled, !controller.isGeometryInteractionUnlocked else { return }
                    if (layout.separate || controller.showingOriginalSourceOnly), let uv = layout.sourceUV(at: location) {
                        controller.tapSourceImage(at: uv)
                    } else if let point = layout.boardPoint(at: location) {
                        controller.tapBoardPoint(point, sourceUV: layout.sourceUV(at: location))
                    }
                }
            }

            // 顶角轻浮控：仅在动态几何或临时批注开启时展示
            if (controller.geometryCoordinator != nil && !controller.showingOriginalSourceOnly)
                || controller.isTeacherAnnotationEnabled {
                HStack(spacing: 8) {
                    if controller.geometryCoordinator != nil && !controller.showingOriginalSourceOnly {
                        Button {
                            controller.isGeometryInteractionUnlocked.toggle()
                        } label: {
                            Text(controller.isGeometryInteractionUnlocked ? "拖动已解锁" : "解锁动态拖动")
                                .font(IBFont.caption2)
                                .foregroundStyle(controller.isGeometryInteractionUnlocked ? IBColor.onAccent : IBColor.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    controller.isGeometryInteractionUnlocked ? IBColor.accent : IBColor.glassStrong,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(IBColor.line, lineWidth: controller.isGeometryInteractionUnlocked ? 0 : 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if controller.isTeacherAnnotationEnabled && !controller.teacherAnnotationDrawing.strokes.isEmpty {
                        Button("清空批注") {
                            controller.teacherAnnotationDrawing = PKDrawing()
                        }
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.danger)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(IBColor.glassStrong, in: Capsule())
                        .overlay(Capsule().stroke(IBColor.line, lineWidth: 0.75))
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
        }
    }


}

// MARK: - 2.5 Sync-Beat 五大名师视觉原语 Canvas 渲染器（zone_visual 全 11 种视觉原语 + 柔光激光光标）

private struct LessonBoardSyncVisualCanvasView: View {
    let snapshot: LessonPresentationSnapshot
    let palette: LessonBoardCanvasPalette
    var boardFrame: CGRect?
    var photoLayer: Bool?
    @State private var badgeLayout = LessonVectorBadgeLayoutCache()

    var body: some View {
        let visuals = snapshot.activeSyncVisuals.filter { visual in
            guard visual.zone == .zoneVisual, visual.opacity > 0.01, visual.progress > 0 else { return false }
            guard let photoLayer else { return true }
            return LessonSymbolicTargetResolver.isSourceImageTarget(visual.targetText) == photoLayer
        }
        let vectorBoard = snapshot.photoLayout == .vectorBoard
        let badges = vectorBoard ? visuals.filter { $0.op == .badgeTag && $0.points.first?.isFinite == true } : []
        let marks = LessonDiagramMark.resolve(badges)
        let laserPoint = photoLayer == nil || visuals.contains(where: { $0.op == .laserSweep }) ? snapshot.laserCursorPoint : nil
        let lassoOverlay: LessonLassoOverlay? = {
            guard photoLayer != true, let overlay = snapshot.activeLassoOverlay,
                  overlay.opacity > 0.01,
                  overlay.rect.isValidPositive else { return nil }
            return overlay
        }()

        if visuals.isEmpty && laserPoint == nil && lassoOverlay == nil {
            Color.clear
        } else {
            Canvas { context, size in
                let scaleX = (boardFrame?.width ?? size.width) / CGFloat(max(1, snapshot.boardSize.width))
                let scaleY = (boardFrame?.height ?? size.height) / CGFloat(max(1, snapshot.boardSize.height))
                let s = min(scaleX, scaleY)
                let ox = boardFrame?.minX ?? (size.width - CGFloat(snapshot.boardSize.width) * s) * 0.5
                let oy = boardFrame?.minY ?? (size.height - CGFloat(snapshot.boardSize.height) * s) * 0.5

                func pt(_ p: LessonPoint) -> CGPoint {
                    CGPoint(x: ox + CGFloat(p.x) * s, y: oy + CGFloat(p.y) * s)
                }

                func rect(_ r: LessonRect) -> CGRect {
                    CGRect(x: ox + CGFloat(r.x) * s, y: oy + CGFloat(r.y) * s, width: CGFloat(r.width) * s, height: CGFloat(r.height) * s)
                }

                // Pass A：半透明荧光涂亮底层（highlighter_stroke）
                for v in visuals where v.op == .highlighterStroke {
                    let mark = badges.first { $0.targetText != nil && $0.targetText == v.targetText }
                        .flatMap { marks[$0.id] }
                    drawHighlighter(v, mark: mark, in: &context, s: s, pt: pt, rect: rect)
                }

                // Pass B：持久态几何线段、虚线辅助线、对齐虚线、弧线括号标签与原地微标
                for v in visuals {
                    switch v.op {
                    case .drawSegment, .drawAuxLine, .dashedAlign:
                        drawLinePrimitive(v, in: &context, s: s, pt: pt)
                    case .arcLabel:
                        drawArcLabel(v, in: &context, s: s, pt: pt)
                    case .badgeTag where !vectorBoard:
                        drawBadgeTag(v, in: &context, s: s, pt: pt, rect: rect)
                    default:
                        break
                    }
                }

                if !badges.isEmpty {
                    let hasEllipse = snapshot.visibleObjects.contains { $0.kind == .ring && $0.visibleFraction > 0 }
                    drawMeasurements(badges, marks: marks, hasEllipse: hasEllipse, in: &context, scale: s, pt: pt)
                    var requests: [LessonVectorBadgeRequest] = []
                    var symbols: [(LessonActiveSyncVisual, GraphicsContext.ResolvedSymbol, CGFloat)] = []
                    for badge in badges {
                        guard let label = context.resolveSymbol(id: badge.id),
                              label.size.width > 0, label.size.height > 0 else { continue }
                        let factor = min(1, max(1, size.width - 16) / label.size.width,
                                        max(1, size.height - 16) / label.size.height)
                        let points = badge.points.filter(\.isFinite).map(pt)
                        requests.append(.init(
                            id: badge.id,
                            size: CGSize(width: label.size.width * factor, height: label.size.height * factor),
                            points: points,
                            isArea: badge.contentText?.hasPrefix("S=") == true,
                            measurement: hasEllipse ? LessonAxisMeasurement(target: badge.targetText, points: points) : nil,
                            arc: LessonVectorAngle(marks[badge.id], scale: s, map: pt)
                        ))
                        symbols.append((badge, label, factor))
                    }
                    let frames = badgeLayout.resolve(
                        requests, snapshot: snapshot, canvasSize: size, scale: s, origin: CGPoint(x: ox, y: oy)
                    )
                    for (request, symbol) in zip(requests, symbols) {
                        let (badge, label, factor) = symbol
                        guard let frame = frames[badge.id] else { continue }
                        var layer = context
                        layer.opacity = badge.opacity * min(1, badge.progress * 2)
                        let ink = palette.measurementInk(badge, mark: marks[badge.id])
                        if let measurement = request.measurement {
                            var scaleLine = Path()
                            scaleLine.move(to: measurement.start)
                            scaleLine.addLine(to: measurement.end)
                            let n = measurement.normal
                            for p in [measurement.start, measurement.end] {
                                scaleLine.move(to: CGPoint(x: p.x - 3 * n.x, y: p.y - 3 * n.y))
                                scaleLine.addLine(to: CGPoint(x: p.x + 3 * n.x, y: p.y + 3 * n.y))
                            }
                            layer.stroke(scaleLine, with: .color(ink.opacity(0.82)),
                                         style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
                        }
                        if let end = frame.leaderEnd {
                            var guide = Path()
                            guide.move(to: frame.anchor)
                            guide.addLine(to: end)
                            layer.stroke(guide, with: .color(ink.opacity(0.78)),
                                         style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [2, 3]))
                        }
                        layer.translateBy(x: frame.box.midX, y: frame.box.midY)
                        layer.scaleBy(x: factor, y: factor)
                        layer.draw(label, at: .zero, anchor: .center)
                    }
                }

                // Pass C：瞬态圈画聚焦原语（temp_circle / temp_box / temp_underline，按帧自动 fade_out）
                for v in visuals {
                    switch v.op {
                    case .tempCircle:
                        drawTempCircle(v, in: &context, s: s, pt: pt, rect: rect)
                    case .tempBox:
                        drawTempBox(v, in: &context, s: s, pt: pt, rect: rect)
                    case .tempUnderline where vectorBoard && v.points.count == 1 && v.rect == nil:
                        drawPointerTap(v, in: &context, s: s, pt: pt, rect: rect)
                    case .tempUnderline:
                        drawTempUnderline(v, in: &context, s: s, pt: pt, rect: rect)
                    default:
                        break
                    }
                }

                // Pass D：顶层实时指示原语（pointer_tap / laser_sweep / AI 套索选框 / 全局激光光标）
                for v in visuals {
                    switch v.op {
                    case .pointerTap:
                        drawPointerTap(v, in: &context, s: s, pt: pt, rect: rect)
                    case .laserSweep:
                        drawLaserSweep(v, in: &context, s: s, pt: pt, rect: rect)
                    default:
                        break
                    }
                }

                if let lasso = lassoOverlay {
                    drawLassoOverlay(lasso, canvasSize: size, s: s, rect: rect, in: &context)
                }

                if let cursor = laserPoint {
                    drawSoftLaserHead(at: pt(cursor), color: palette.strategy, opacity: 1.0, scale: s, in: &context)
                }
            } symbols: {
                ForEach(badges) { badge in
                    if let label = badge.contentText?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                        let ink = palette.measurementInk(badge, mark: marks[badge.id])
                        let scale = (boardFrame?.width ?? 550) / 550
                        LessonMathRichLineView(text: label, baseInkColor: ink, fontSize: min(18, max(13.5, 15.5 * scale)))
                            .equatable()
                            .fixedSize()
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(palette.background.opacity(0.90), in: RoundedRectangle(cornerRadius: 4))
                            .tag(badge.id)
                    }
                }
            }
        }
    }

    private func drawMeasurements(
        _ badges: [LessonActiveSyncVisual], marks: [String: LessonDiagramMark], hasEllipse: Bool,
        in context: inout GraphicsContext, scale: CGFloat, pt: (LessonPoint) -> CGPoint
    ) {
        // 先铺透明面积，再描线和角，最后由文字层写数值。每个标记和它的数值共享进度。
        for areaPass in [true, false] {
            for badge in badges {
                guard let mark = marks[badge.id] else { continue }
                let color = palette.measurementInk(badge, mark: mark).opacity(badge.opacity)
                var path = Path()
                let width = max(1.8, min(3.2, scale * 2.2))
                let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
                switch mark.shape {
                case .angle(let arc) where !areaPass:
                    path.addArc(center: pt(arc.vertex), radius: arc.radius * scale,
                                startAngle: .radians(arc.start), endAngle: .radians(arc.start + arc.sweep * badge.progress),
                                clockwise: arc.sweep < 0)
                    context.stroke(path, with: .color(color), style: style)
                case .segment(let a, let b) where !areaPass:
                    // 长半轴和焦距已有同色的尺寸线。
                    if hasEllipse, badge.targetText == "a" || badge.targetText == "c" { continue }
                    let inset = min(0.15, 4.5 / a.distance(to: b))
                    path.move(to: pt(a + (b - a) * inset))
                    path.addLine(to: pt(a + (b - a) * (inset + (1 - 2 * inset) * badge.progress)))
                    context.stroke(path, with: .color(color), style: style)
                case .region(let points) where areaPass:
                    path.addLines(points.map(pt))
                    path.closeSubpath()
                    if badge.contentText?.hasPrefix("周长=") != true {
                        context.fill(path, with: .color(color.opacity(0.12 * badge.progress)))
                    }
                    context.stroke(path, with: .color(color.opacity(0.78 * badge.progress)), style: style)
                default: continue
                }
            }
        }
    }

    /// 渲染 AI 套索选框与变换提示（细腻虚线框 + 制图角标 + 顶部防裁切微标签）
    private func drawLassoOverlay(
        _ overlay: LessonLassoOverlay,
        canvasSize: CGSize,
        s: CGFloat,
        rect: (LessonRect) -> CGRect,
        in context: inout GraphicsContext
    ) {
        let alpha = min(max(overlay.opacity, 0.0), 1.0)
        guard alpha > 0.01 else { return }

        let rawRect = rect(overlay.rect)
        let pad = 6.0 * s
        let minX = max(pad, rawRect.minX)
        let minY = max(pad, rawRect.minY)
        let maxX = min(canvasSize.width - pad, rawRect.maxX)
        let maxY = min(canvasSize.height - pad, rawRect.maxY)
        let marquee = CGRect(
            x: minX,
            y: minY,
            width: max(24 * s, maxX - minX),
            height: max(24 * s, maxY - minY)
        )

        let color = palette.focus
        let cornerRadius = 10.0 * s
        let marqueePath = Path(roundedRect: marquee, cornerRadius: cornerRadius)

        // 轻柔选区底纹 + 细腻虚线框
        context.fill(marqueePath, with: .color(color.opacity(0.075 * alpha)))
        context.stroke(
            marqueePath,
            with: .color(color.opacity(0.20 * alpha)),
            style: StrokeStyle(lineWidth: 5.5 * s, lineCap: .round, lineJoin: .round)
        )
        context.stroke(
            marqueePath,
            with: .color(color.opacity(0.92 * alpha)),
            style: StrokeStyle(lineWidth: max(1.8, 2.0 * s), lineCap: .round, lineJoin: .round, dash: [7.0 * s, 5.0 * s])
        )

        // 四角精调制图折角短标
        let tick = min(9.0 * s, min(marquee.width, marquee.height) * 0.22)
        var corners = Path()
        // 左上
        corners.move(to: CGPoint(x: marquee.minX, y: marquee.minY + tick))
        corners.addLine(to: CGPoint(x: marquee.minX, y: marquee.minY))
        corners.addLine(to: CGPoint(x: marquee.minX + tick, y: marquee.minY))
        // 右上
        corners.move(to: CGPoint(x: marquee.maxX - tick, y: marquee.minY))
        corners.addLine(to: CGPoint(x: marquee.maxX, y: marquee.minY))
        corners.addLine(to: CGPoint(x: marquee.maxX, y: marquee.minY + tick))
        // 左下
        corners.move(to: CGPoint(x: marquee.minX, y: marquee.maxY - tick))
        corners.addLine(to: CGPoint(x: marquee.minX, y: marquee.maxY))
        corners.addLine(to: CGPoint(x: marquee.minX + tick, y: marquee.maxY))
        // 右下
        corners.move(to: CGPoint(x: marquee.maxX - tick, y: marquee.maxY))
        corners.addLine(to: CGPoint(x: marquee.maxX, y: marquee.maxY))
        corners.addLine(to: CGPoint(x: marquee.maxX, y: marquee.maxY - tick))
        context.stroke(
            corners,
            with: .color(color.opacity(alpha)),
            style: StrokeStyle(lineWidth: max(2.2, 2.4 * s), lineCap: .round, lineJoin: .round)
        )

        // 顶部轻胶囊标签（如「套索选中 · 旋转」），自动避开画布边界防裁切
        let rawLabel = (overlay.label?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "套索选中"
        let labelY = marquee.minY >= 28 * s ? (marquee.minY - 14 * s) : (marquee.minY + 14 * s)
        let labelX = min(max(marquee.midX, 64 * s), max(64 * s, canvasSize.width - 64 * s))
        drawPillLabel(
            LessonMathTextFormatter.formatPlainMath(rawLabel),
            at: CGPoint(x: labelX, y: labelY),
            color: color,
            fontSize: max(11, 12.5 * s),
            opacity: alpha,
            in: &context
        )
    }

    private func drawHighlighter(
        _ v: LessonActiveSyncVisual,
        mark: LessonDiagramMark?,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        if snapshot.photoLayout == .vectorBoard {
            // 沿实际的边、角弧或曲线走笔。即使模型给的是闭合形状，也只描边，不填满内部。
            if v.points.count == 1 {
                drawPointerTap(v, in: &context, s: s, pt: pt, rect: rect)
                return
            }
            let path: Path
            if case .angle(let arc) = mark?.shape {
                var traced = Path()
                traced.addArc(center: pt(arc.vertex), radius: s * arc.radius, startAngle: .radians(arc.start),
                              endAngle: .radians(arc.start + arc.sweep * v.progress), clockwise: arc.sweep < 0)
                path = traced
            } else if let ellipse = LessonVectorBoardGeometry.targetEllipse(v, in: snapshot.visibleObjects) {
                let full = Path(ellipseIn: rect(ellipse))
                path = v.progress >= 1 ? full : full.trimmedPath(from: 0, to: v.progress)
            } else {
                let points = LessonVectorBoardGeometry.highlightedPoints(v.points, progress: v.progress)
                guard points.count >= 2 else { return }
                path = Path { line in
                    line.addLines(points.map { pt(LessonPoint(x: $0.x, y: $0.y)) })
                }
            }
            let warm = mark == nil && (v.colorRole == .highlighter || v.colorRole == .default)
            let ink = warm ? Color(red: 0.95, green: 0.47, blue: 0.04) : palette.measurementInk(v, mark: mark)
            let wash = warm ? palette.highlighter : ink.opacity(0.24)
            context.stroke(path, with: .color(wash.opacity(v.opacity)),
                           style: StrokeStyle(lineWidth: min(19, max(8, 13 * s)), lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(ink.opacity(0.90 * v.opacity)),
                           style: StrokeStyle(lineWidth: min(4, max(2, 2.8 * s)), lineCap: .round, lineJoin: .round))
            if let tip = path.currentPoint, v.progress < 1 || v.ephemeral {
                drawSoftLaserHead(at: tip, color: ink, opacity: v.opacity, scale: s, in: &context)
            }
            return
        }
        let color = (v.colorRole == .highlighter || v.colorRole == .default)
            ? palette.highlighter.opacity(v.opacity)
            : palette.color(for: v.colorRole).opacity(0.32 * v.opacity)
        let prog = CGFloat(v.progress)

        if v.points.count >= 2 {
            var path = Path()
            path.move(to: pt(v.points[0]))
            for p in v.points.dropFirst() { path.addLine(to: pt(p)) }
            let trimmed = prog >= 0.999 ? path : path.trimmedPath(from: 0, to: prog)
            context.stroke(trimmed, with: .color(color), style: StrokeStyle(lineWidth: 18 * s, lineCap: .round, lineJoin: .round))
        } else if let r = v.rect {
            let cg = rect(r)
            let clipped = CGRect(x: cg.minX, y: cg.minY, width: cg.width * prog, height: cg.height)
            context.fill(Path(roundedRect: clipped, cornerRadius: 5 * s), with: .color(color))
        }
    }

    private func drawLinePrimitive(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint
    ) {
        guard v.points.count >= 2 else { return }
        let color = palette.color(for: v.colorRole).opacity(v.opacity)
        let isDashed = v.lineStyle == .dashed || v.op == .drawAuxLine || v.op == .dashedAlign
        let lineWidth: CGFloat = {
            switch v.op {
            case .drawSegment: return max(2.2, 2.8 * s)
            case .drawAuxLine: return max(1.8, 2.2 * s)
            case .dashedAlign: return max(1.4, 1.7 * s)
            default: return 2.2 * s
            }
        }()
        let dash: [CGFloat] = isDashed ? (v.op == .dashedAlign ? [4.5 * s, 4.5 * s] : [7.5 * s, 5.5 * s]) : []

        var fullPath = Path()
        fullPath.move(to: pt(v.points[0]))
        for p in v.points.dropFirst() {
            fullPath.addLine(to: pt(p))
        }
        let prog = CGFloat(v.progress)
        let trimmed = prog >= 0.999 ? fullPath : fullPath.trimmedPath(from: 0, to: prog)
        context.stroke(
            trimmed,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash)
        )

        // 小学线段图/实线段端点短竖标（仅对水平实线段增强清晰度）
        if v.op == .drawSegment && v.points.count == 2 {
            let a = pt(v.points[0])
            let b = pt(v.points[1])
            let isHorizontalBar = abs(a.y - b.y) < 3.0 * s && abs(a.x - b.x) > 24.0 * s
            if isHorizontalBar {
                let tickH = 5.5 * s
                var startTick = Path()
                startTick.move(to: CGPoint(x: a.x, y: a.y - tickH))
                startTick.addLine(to: CGPoint(x: a.x, y: a.y + tickH))
                context.stroke(startTick, with: .color(color), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
                if prog >= 0.96 {
                    var endTick = Path()
                    endTick.move(to: CGPoint(x: b.x, y: b.y - tickH))
                    endTick.addLine(to: CGPoint(x: b.x, y: b.y + tickH))
                    context.stroke(endTick, with: .color(color), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round))
                }
            }
        }

        // 实时落笔微笔尖（正在书写中显示）
        if prog > 0.02 && prog < 0.98, let tip = interpolatePolyline(v.points, progress: v.progress) {
            let tc = pt(tip)
            let r = 4.2 * s
            let dot = Path(ellipseIn: CGRect(x: tc.x - r, y: tc.y - r, width: r * 2, height: r * 2))
            context.fill(dot, with: .color(color))
            context.stroke(dot, with: .color(palette.background), lineWidth: 1.5 * s)
        }

        // 线段附带短文字标注
        if prog > 0.55, let rawLabel = v.contentText?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLabel.isEmpty {
            let a = pt(v.points[0])
            let b = pt(v.points[v.points.count - 1])
            let mid = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5 - 12 * s)
            let formatted = LessonMathTextFormatter.formatPlainMath(rawLabel)
            drawHaloLabel(formatted, at: mid, color: color, fontSize: max(11, 14 * s), in: &context)
        }
    }

    private func drawArcLabel(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint
    ) {
        guard v.points.count >= 2 else { return }
        let a = pt(v.points[0])
        let b = pt(v.points[v.points.count - 1])
        let dx = b.x - a.x
        let dy = b.y - a.y
        let dist = hypot(dx, dy)
        guard dist > 6 else { return }

        let color = palette.color(for: v.colorRole).opacity(v.opacity)
        let prog = CGFloat(v.progress)

        // 若提供 3 个点，中间点作为控制点；否则向上拱起优雅弧线括号（适配小学线段图）
        let ctrl: CGPoint
        if v.points.count >= 3 {
            ctrl = pt(v.points[1])
        } else {
            let lift = min(30 * s, max(14 * s, dist * 0.20))
            let nx = -dy / dist
            let ny = dx / dist
            // 优先朝上方弯曲（y 较小方向）
            let sign: CGFloat = ny <= 0 ? 1.0 : -1.0
            ctrl = CGPoint(x: (a.x + b.x) * 0.5 + nx * lift * sign, y: (a.y + b.y) * 0.5 + ny * lift * sign)
        }

        var arc = Path()
        arc.move(to: a)
        arc.addQuadCurve(to: b, control: ctrl)
        let trimmed = prog >= 0.999 ? arc : arc.trimmedPath(from: 0, to: prog)
        let dash: [CGFloat] = v.lineStyle == .dashed ? [5 * s, 4 * s] : []
        context.stroke(
            trimmed,
            with: .color(color),
            style: StrokeStyle(lineWidth: max(1.6, 1.9 * s), lineCap: .round, dash: dash)
        )

        // 弧顶标签（Quadratic Bezier 在 t=0.5 的真实顶点）
        if prog > 0.35, let raw = v.contentText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let apex = CGPoint(
                x: 0.25 * a.x + 0.5 * ctrl.x + 0.25 * b.x,
                y: 0.25 * a.y + 0.5 * ctrl.y + 0.25 * b.y - 11 * s
            )
            let formatted = LessonMathTextFormatter.formatPlainMath(raw)
            drawPillLabel(formatted, at: apex, color: color, fontSize: max(11, 13.5 * s), opacity: v.opacity * Double(min(1.0, (prog - 0.35) / 0.45)), in: &context)
        }
    }

    private func drawBadgeTag(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let raw = (v.contentText ?? v.targetText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let anchor: CGPoint
        if let first = v.points.first {
            anchor = pt(first)
        } else if let r = v.rect {
            let cg = rect(r)
            anchor = CGPoint(x: cg.midX, y: cg.midY)
        } else {
            return
        }
        let color = palette.color(for: v.colorRole)
        let formatted = LessonMathTextFormatter.formatPlainMath(raw)
        drawPillLabel(formatted, at: anchor, color: color, fontSize: max(11, 13.5 * s), opacity: v.opacity * v.progress, in: &context)
    }

    private func drawTempCircle(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let ellipseRect: CGRect
        if let r = v.rect {
            ellipseRect = rect(r)
        } else if v.points.count >= 2 {
            let c = pt(v.points[0])
            let edge = pt(v.points[1])
            let rad = max(14 * s, hypot(edge.x - c.x, edge.y - c.y))
            ellipseRect = CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)
        } else if let p = v.points.first {
            let c = pt(p)
            let rad = 24 * s
            ellipseRect = CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)
        } else {
            return
        }

        let color = palette.color(for: v.colorRole == .default ? .strategy : v.colorRole)
        let prog = CGFloat(v.progress)
        let circlePath = Path(ellipseIn: ellipseRect)
        let trimmed = prog >= 0.999 ? circlePath : circlePath.trimmedPath(from: 0, to: prog)
        context.fill(circlePath, with: .color(color.opacity(0.08 * v.opacity * Double(prog))))
        context.stroke(trimmed, with: .color(color.opacity(0.24 * v.opacity)), style: StrokeStyle(lineWidth: 7 * s, lineCap: .round))
        context.stroke(trimmed, with: .color(color.opacity(0.95 * v.opacity)), style: StrokeStyle(lineWidth: 2.3 * s, lineCap: .round))
    }

    private func drawTempBox(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let boxRect: CGRect
        if let r = v.rect {
            boxRect = rect(r)
        } else if v.points.count >= 2 {
            let pts = v.points.map(pt)
            let minX = pts.map(\.x).min() ?? 0
            let maxX = pts.map(\.x).max() ?? 0
            let minY = pts.map(\.y).min() ?? 0
            let maxY = pts.map(\.y).max() ?? 0
            boxRect = CGRect(x: minX - 8 * s, y: minY - 8 * s, width: max(24 * s, maxX - minX + 16 * s), height: max(24 * s, maxY - minY + 16 * s))
        } else if let p = v.points.first {
            let c = pt(p)
            boxRect = CGRect(x: c.x - 28 * s, y: c.y - 18 * s, width: 56 * s, height: 36 * s)
        } else {
            return
        }

        let color = palette.color(for: v.colorRole == .default ? .focus : v.colorRole)
        let prog = CGFloat(v.progress)
        let boxPath = Path(roundedRect: boxRect, cornerRadius: 8 * s)
        let trimmed = prog >= 0.999 ? boxPath : boxPath.trimmedPath(from: 0, to: prog)
        context.fill(boxPath, with: .color(color.opacity(0.09 * v.opacity * Double(prog))))
        context.stroke(trimmed, with: .color(color.opacity(0.92 * v.opacity)), style: StrokeStyle(lineWidth: 2.2 * s, lineCap: .round, lineJoin: .round))
    }

    private func drawTempUnderline(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let start: CGPoint
        let end: CGPoint
        if v.points.count >= 2 {
            start = pt(v.points[0])
            end = pt(v.points[v.points.count - 1])
        } else if let r = v.rect {
            let cg = rect(r)
            start = CGPoint(x: cg.minX, y: cg.maxY)
            end = CGPoint(x: cg.maxX, y: cg.maxY)
        } else {
            return
        }

        let color = palette.color(for: v.colorRole == .default ? .strategy : v.colorRole)
        let prog = CGFloat(v.progress)
        var line = Path()
        line.move(to: start)
        line.addLine(to: end)
        let trimmed = prog >= 0.999 ? line : line.trimmedPath(from: 0, to: prog)
        context.stroke(trimmed, with: .color(color.opacity(0.22 * v.opacity)), style: StrokeStyle(lineWidth: 6 * s, lineCap: .round))
        context.stroke(trimmed, with: .color(color.opacity(0.95 * v.opacity)), style: StrokeStyle(lineWidth: 2.3 * s, lineCap: .round))
    }

    private func drawPointerTap(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let center: CGPoint
        if let p = v.points.first {
            center = pt(p)
        } else if let r = v.rect {
            let cg = rect(r)
            center = CGPoint(x: cg.midX, y: cg.midY)
        } else {
            return
        }

        let vector = snapshot.photoLayout == .vectorBoard
        let color = (vector && v.colorRole == .highlighter) ? palette.strategy :
            palette.color(for: v.colorRole == .default ? .focus : v.colorRole)
        let prog = CGFloat(v.progress)
        let scale = vector ? min(1.4, max(0.8, s)) : s
        let outerR = (8 + (vector ? 15 : 22) * prog) * scale
        let innerR = (4.5 + 8 * prog) * scale
        let fade = v.opacity * Double(max(0, 1.0 - prog * 0.72))

        let outer = Path(ellipseIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
        context.stroke(outer, with: .color(color.opacity(0.85 * fade)), lineWidth: 2.0 * s)

        let inner = Path(ellipseIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
        context.fill(inner, with: .color(color.opacity(0.24 * fade)))

        let dotR = (vector ? 5.2 : 4.0) * scale
        let dot = Path(ellipseIn: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
        context.fill(dot, with: .color(color.opacity(v.opacity)))
        if vector { context.stroke(dot, with: .color(palette.background.opacity(v.opacity)), lineWidth: 1.4) }
    }

    private func drawLaserSweep(
        _ v: LessonActiveSyncVisual,
        in context: inout GraphicsContext,
        s: CGFloat,
        pt: (LessonPoint) -> CGPoint,
        rect: (LessonRect) -> CGRect
    ) {
        let sweepPoints: [LessonPoint]
        if v.points.count >= 2 {
            sweepPoints = v.points
        } else if let r = v.rect {
            sweepPoints = [LessonPoint(x: r.minX, y: r.midY), LessonPoint(x: r.maxX, y: r.midY)]
        } else if let p = v.points.first {
            drawSoftLaserHead(at: pt(p), color: palette.color(for: v.colorRole == .default ? .strategy : v.colorRole), opacity: v.opacity, scale: s, in: &context)
            return
        } else {
            return
        }

        let color = palette.color(for: v.colorRole == .default ? .strategy : v.colorRole)
        let prog = CGFloat(v.progress)
        let tailStart = max(0, prog - 0.32)

        var full = Path()
        full.move(to: pt(sweepPoints[0]))
        for p in sweepPoints.dropFirst() { full.addLine(to: pt(p)) }
        let trail = full.trimmedPath(from: tailStart, to: max(tailStart + 0.001, prog))

        // 连续柔光外晕 + 内核轨迹
        context.stroke(trail, with: .color(color.opacity(0.14 * v.opacity)), style: StrokeStyle(lineWidth: 16 * s, lineCap: .round, lineJoin: .round))
        context.stroke(trail, with: .color(color.opacity(0.38 * v.opacity)), style: StrokeStyle(lineWidth: 7.5 * s, lineCap: .round, lineJoin: .round))
        context.stroke(trail, with: .color(color.opacity(0.92 * v.opacity)), style: StrokeStyle(lineWidth: 2.6 * s, lineCap: .round, lineJoin: .round))

        if let head = interpolatePolyline(sweepPoints, progress: v.progress) {
            drawSoftLaserHead(at: pt(head), color: color, opacity: v.opacity, scale: s, in: &context)
        }
    }

    private func drawSoftLaserHead(
        at center: CGPoint,
        color: Color,
        opacity: Double,
        scale s: CGFloat,
        in context: inout GraphicsContext
    ) {
        let glowR = max(12, 16 * s)
        let haloRect = CGRect(x: center.x - glowR, y: center.y - glowR, width: glowR * 2, height: glowR * 2)
        let gradient = Gradient(stops: [
            .init(color: Color.white.opacity(0.96 * opacity), location: 0.0),
            .init(color: color.opacity(0.92 * opacity), location: 0.28),
            .init(color: color.opacity(0.32 * opacity), location: 0.62),
            .init(color: color.opacity(0.0), location: 1.0)
        ])
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(gradient, center: center, startRadius: 0.5, endRadius: glowR)
        )
    }

    private func drawHaloLabel(
        _ text: String,
        at center: CGPoint,
        color: Color,
        fontSize: CGFloat,
        in context: inout GraphicsContext
    ) {
        let halo = context.resolve(Text(text).font(.system(size: fontSize, weight: .semibold)).foregroundStyle(palette.background))
        for dx in [-1.5, 0.0, 1.5] {
            for dy in [-1.5, 0.0, 1.5] where dx != 0 || dy != 0 {
                context.draw(halo, at: CGPoint(x: center.x + dx, y: center.y + dy), anchor: .center)
            }
        }
        let fg = context.resolve(Text(text).font(.system(size: fontSize, weight: .semibold)).foregroundStyle(color))
        context.draw(fg, at: center, anchor: .center)
    }

    private func drawPillLabel(
        _ text: String,
        at center: CGPoint,
        color: Color,
        fontSize: CGFloat,
        opacity: Double,
        in context: inout GraphicsContext
    ) {
        guard opacity > 0.02 else { return }
        let resolved = context.resolve(Text(text).font(.system(size: fontSize, weight: .semibold)).foregroundStyle(color.opacity(opacity)))
        let textSize = resolved.measure(in: CGSize(width: 240, height: 48))
        let padX: CGFloat = 7
        let padY: CGFloat = 3
        let pillRect = CGRect(
            x: center.x - (textSize.width * 0.5 + padX),
            y: center.y - (textSize.height * 0.5 + padY),
            width: textSize.width + padX * 2,
            height: textSize.height + padY * 2
        )
        let pillPath = Path(roundedRect: pillRect, cornerRadius: pillRect.height * 0.5)
        context.fill(pillPath, with: .color(palette.background.opacity(0.92 * opacity)))
        context.fill(pillPath, with: .color(color.opacity((palette.isBlackboardDark ? 0.16 : 0.10) * opacity)))
        context.stroke(pillPath, with: .color(color.opacity(0.45 * opacity)), lineWidth: 1.0)
        context.draw(resolved, at: center, anchor: .center)
    }

    private func interpolatePolyline(_ pts: [LessonPoint], progress: Double) -> LessonPoint? {
        guard let first = pts.first else { return nil }
        guard pts.count >= 2 else { return first }
        let clamped = min(max(progress, 0.0), 1.0)
        var lengths: [Double] = []
        var total = 0.0
        for i in 0..<(pts.count - 1) {
            let d = pts[i].distance(to: pts[i + 1])
            lengths.append(d)
            total += d
        }
        guard total > 1e-6 else { return pts.last }
        var target = total * clamped
        for i in 0..<lengths.count {
            let segLen = lengths[i]
            if target <= segLen || i == lengths.count - 1 {
                let localT = segLen > 1e-6 ? min(max(target / segLen, 0.0), 1.0) : 1.0
                let a = pts[i], b = pts[i + 1]
                return LessonPoint(x: a.x + (b.x - a.x) * localT, y: a.y + (b.y - a.y) * localT)
            }
            target -= segLen
        }
        return pts.last
    }
}

// MARK: - 3. 四区之三 & 之四：右侧固定演算区（zone_derivation）+ 右下常驻公式停靠区（zone_formula_dock）

struct LessonDerivationRow: Identifiable {
    let id: String
    let stepIndex: Int
    let text: String
    let highlightRanges: [LessonLineHighlightRange]
    let colorRole: LessonSemanticColorRole
    let isMilestone: Bool
    let stageLabel: String?

    /// 每轮都从第 1 步开始。快照与计划交接时，序号相同并不代表同一步或同一段书写。
    static func rows(in plan: LessonPlan, currentStepIndex: Int, snapshot: LessonPresentationSnapshot) -> [Self] {
        guard plan.lessonID == snapshot.lessonID, !plan.steps.isEmpty else { return [] }
        var lines: [Int: LessonRevealedBoardLine] = [:]
        for line in snapshot.revealedLines where plan.steps.indices.contains(line.stepIndex) {
            if plan.steps[line.stepIndex].stepID == line.stepID { lines[line.stepIndex] = line }
        }
        let visuals = snapshot.activeSyncVisuals.filter { visual in
            guard visual.zone == .zoneDerivation, visual.opacity > 0.02,
                  visual.op == .writeFormulaTokens || visual.op == .commitMilestone,
                  plan.steps.indices.contains(visual.stepIndex), visual.stepIndex <= currentStepIndex else { return false }
            return plan.steps[visual.stepIndex].syncActions.contains {
                $0.id == visual.id && $0.zone == visual.zone && $0.op == visual.op
            }
        }
        let grouped = Dictionary(grouping: visuals, by: \.stepIndex)
        return plan.steps.indices.compactMap { index in
            let line = lines[index]
            let actions = grouped[index] ?? []
            guard line != nil || !actions.isEmpty else { return nil }
            let step = plan.steps[index]
            let milestone = actions.last { $0.op == .commitMilestone }
            let writing = actions.last { $0.op == .writeFormulaTokens }
            var text = line?.visibleText ?? ""
            if let writing, !writing.tokens.isEmpty {
                let shown = LessonMathTextFormatter.revealedTokenText(
                    writing.tokens, count: writing.revealedTokenCount, sourceLine: step.line
                )
                if !shown.isEmpty { text = shown }
            } else if text.isEmpty, let visual = milestone ?? actions.last {
                text = visual.contentText ?? visual.targetText ?? ""
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let isMilestone = milestone != nil || step.syncMode == .milestoneCommit || step.stage == .conclude
            let title = step.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = step.stage?.displayTitle ?? (isMilestone ? "阶段结论" : nil)
            return Self(
                id: step.stepID,
                stepIndex: index,
                text: text,
                highlightRanges: step.line.hasPrefix(text) ? (line?.highlightRanges ?? []) : [],
                colorRole: milestone?.colorRole ?? writing?.colorRole ?? (isMilestone ? .derivation : .default),
                isMilestone: isMilestone,
                stageLabel: title?.isEmpty == false && title != trimmed ? title : fallback
            )
        }
    }
}

private struct LessonBoardRightColumnView: View {
    @Bindable var controller: LessonSessionController
    let palette: LessonBoardCanvasPalette

    var body: some View {
        let displayItems = LessonDerivationRow.rows(
            in: controller.state.plan, currentStepIndex: controller.state.currentStepIndex, snapshot: controller.currentSnapshot
        )
        let dockItems = resolvedFormulaDockItems
        let streamingDraft = controller.liveStreamingDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isStreamingNext = controller.isStreamingNextBeat
            || controller.state.phase == .requesting
            || controller.state.phase == .buffering
        let showLiveDraftRow = !streamingDraft.isEmpty || isStreamingNext
        let hasPreviousBoard = !controller.previousBoardStates.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            // 顶部栏头：追问分支回主线 + 一键「上一板」回看胶囊
            if !controller.state.branchStack.isEmpty || hasPreviousBoard {
                HStack(spacing: 8) {
                    if !controller.state.branchStack.isEmpty {
                        Text("追问第 \(controller.state.branchStack.count) 层")
                            .font(IBFont.caption2)
                            .foregroundStyle(palette.focus)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.focus.opacity(palette.isBlackboardDark ? 0.18 : 0.11), in: Capsule())

                        if controller.state.branchStack.count > 1 {
                            Button("回上一问") {
                                controller.returnToParentBranch()
                            }
                            .font(IBFont.caption)
                            .foregroundStyle(palette.defaultInk)
                            .buttonStyle(.plain)
                        }
                        Button("继续原题") {
                            controller.returnToMainline()
                        }
                        .font(IBFont.caption)
                        .foregroundStyle(palette.focus)
                        .buttonStyle(.plain)
                    } else {
                        Text("本轮板书")
                            .font(IBFont.caption2)
                            .foregroundStyle(palette.tertiaryInk)
                    }

                    Spacer(minLength: 0)

                    if hasPreviousBoard {
                        Button {
                            controller.goToPreviousBoard()
                        } label: {
                            HStack(spacing: 4) {
                                InkBridgeIcon(.undo, size: 12, color: palette.focus)
                                Text(controller.previousBoardStates.count > 1
                                     ? "上一板（\(controller.previousBoardStates.count)）"
                                     : "上一板")
                                    .font(IBFont.caption2)
                                    .fontWeight(.medium)
                                    .foregroundStyle(palette.focus)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(
                                palette.focus.opacity(palette.isBlackboardDark ? 0.16 : 0.10),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("回看上一板板书")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Rectangle().fill(palette.divider).frame(height: 1)
            }

            // zone_derivation：左对齐严格对应当前轮 1...N 步骤，超过 6 行平滑自动滚动并支持回看
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if displayItems.isEmpty && !showLiveDraftRow && controller.currentSnapshot.photoLayout == nil {
                            VStack(alignment: .leading, spacing: 10) {
                                if !controller.currentQuestionText.isEmpty {
                                    Text("当前问题")
                                        .font(IBFont.caption)
                                        .foregroundStyle(palette.tertiaryInk)
                                    Text(LessonMathTextFormatter.formatPlainMath(controller.currentQuestionText))
                                        .font(IBFont.body)
                                        .foregroundStyle(palette.defaultInk)
                                } else {
                                    Text("演算推导区")
                                        .font(IBFont.caption)
                                        .foregroundStyle(palette.tertiaryInk)
                                    Text("点击下方「开始讲解」或「开始对话」，左侧同步画图，右侧按拍写出关键推导与结论。点击公式中的彩色符号可暂停反查左图。")
                                        .font(IBFont.subhead)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineSpacing(4)
                                }
                            }
                            .padding(.top, 12)
                        } else {
                            if displayItems.isEmpty && !controller.currentQuestionText.isEmpty && controller.currentSnapshot.photoLayout == nil {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("当前问题")
                                        .font(IBFont.caption2)
                                        .foregroundStyle(palette.tertiaryInk)
                                    Text(LessonMathTextFormatter.formatPlainMath(controller.currentQuestionText))
                                        .font(IBFont.subheadMedium)
                                        .foregroundStyle(palette.secondaryInk)
                                }
                                .padding(.horizontal, 10)
                                .padding(.bottom, 4)
                            }

                            ForEach(displayItems) { item in
                                let isActive = item.stepIndex == controller.state.currentStepIndex
                                let semanticColor = semanticInkColor(for: item, isActive: isActive)
                                // 严格使用 stepIndex + 1，确保右栏编号 1...N 与底栏 k / N 100% 同步
                                let badgeNumber = item.stepIndex + 1

                                HStack(alignment: .top, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(
                                            isActive
                                                ? palette.focus
                                                : (item.isMilestone ? palette.derivation.opacity(0.7) : Color.clear)
                                        )
                                        .frame(width: 2.5)
                                        .padding(.vertical, 3)

                                    Text("\(badgeNumber)")
                                        .font(IBFont.caption.monospacedDigit())
                                        .fontWeight(isActive || item.isMilestone ? .semibold : .medium)
                                        .foregroundStyle(
                                            isActive
                                                ? Color.white
                                                : (item.isMilestone ? palette.derivation : palette.secondaryInk)
                                        )
                                        .frame(width: 23, height: 23)
                                        .background(
                                            isActive
                                                ? palette.focus
                                                : (item.isMilestone ? palette.milestoneBackground : palette.divider.opacity(0.45)),
                                            in: Circle()
                                        )
                                        .padding(.top, 2)

                                    VStack(alignment: .leading, spacing: 4) {
                                        if let tag = item.stageLabel {
                                            Text(LessonMathTextFormatter.formatPlainMath(tag))
                                                .font(IBFont.caption2)
                                                .foregroundStyle(
                                                    item.isMilestone
                                                        ? palette.derivation
                                                        : (isActive ? palette.focus : palette.tertiaryInk)
                                                )
                                                .lineLimit(1)
                                        }

                                        LessonMathRichLineView(
                                            text: item.text,
                                            highlightRanges: item.highlightRanges,
                                            isActiveStep: isActive,
                                            baseInkColor: semanticColor,
                                            controller: controller,
                                            stepIndex: item.stepIndex
                                        )
                                        .equatable()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(
                                            item.isMilestone
                                                ? palette.milestoneBackground
                                                : (isActive ? palette.activeStepHighlight : Color.clear)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(
                                            item.isMilestone ? palette.milestoneBorder : Color.clear,
                                            lineWidth: item.isMilestone ? 1 : 0
                                        )
                                )
                                .id(item.id)
                            }

                            // 实时流式输出草稿行（首拍或下一拍 JSON 尚未闭合前即逐字生长，无缝切换为正式步进项）
                            if showLiveDraftRow {
                                liveStreamingDraftRow(
                                    draftText: streamingDraft,
                                    nextBadgeNumber: (displayItems.last?.stepIndex ?? -1) + 2
                                )
                                .id("live-streaming-draft")
                            }
                        }
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 14)
                }
                .onChange(of: controller.state.currentStepIndex) { _, newIdx in
                    if let target = displayItems.last(where: { $0.stepIndex == newIdx }) {
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo(target.id, anchor: .center)
                        }
                    }
                }
                .onChange(of: displayItems.count) { _, _ in
                    if let last = displayItems.last {
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: controller.liveStreamingDraftText.isEmpty) { _, isEmpty in
                    if !isEmpty {
                        withAnimation(.easeOut(duration: 0.20)) {
                            scrollProxy.scrollTo("live-streaming-draft", anchor: .bottom)
                        }
                    }
                }
            }

            // zone_formula_dock：右下方紧凑常驻公式 / 二级结论停靠条（不与演算步骤混排）
            if !dockItems.isEmpty {
                Rectangle().fill(palette.divider).frame(height: 1)
                LessonBoardFormulaDockView(items: dockItems, palette: palette)
            }
        }
        .background(palette.background)
    }

    private func liveStreamingDraftRow(draftText: String, nextBadgeNumber: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(palette.focus.opacity(0.65))
                .frame(width: 2.5)
                .padding(.vertical, 3)

            ZStack {
                Circle()
                    .fill(palette.focus.opacity(palette.isBlackboardDark ? 0.20 : 0.12))
                    .frame(width: 23, height: 23)
                if draftText.isEmpty {
                    LessonStreamingPulseDot(color: palette.focus)
                } else {
                    Text("\(nextBadgeNumber)")
                        .font(IBFont.caption.monospacedDigit())
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.focus)
                }
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(draftText.isEmpty ? "构思中" : "实时讲解")
                    .font(IBFont.caption2)
                    .foregroundStyle(palette.focus)

                if !draftText.isEmpty {
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        LessonMathRichLineView(
                            text: draftText,
                            isActiveStep: false,
                            baseInkColor: palette.defaultInk.opacity(0.92),
                            fontSize: 18
                        )
                        .equatable()
                        LessonStreamingCursorView(color: palette.focus, height: 15)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text(controller.statusMessage)
                            .font(IBFont.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                .fill(palette.activeStepHighlight.opacity(0.65))
        )
    }

    private var resolvedFormulaDockItems: [String] {
        var items = controller.formulaDockItems
        let syncDock = controller.currentSnapshot.activeSyncVisuals
            .filter { $0.zone == .zoneFormulaDock && $0.opacity > 0.02 }
            .compactMap { v -> String? in
                let raw = (v.contentText ?? v.tokens.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
                return raw.isEmpty ? nil : raw
            }
        for entry in syncDock where !items.contains(entry) {
            items.append(entry)
        }
        return items
    }

    private func semanticInkColor(for item: LessonDerivationRow, isActive: Bool) -> Color {
        switch item.colorRole {
        case .default:
            return isActive ? palette.defaultInk : palette.defaultInk.opacity(0.86)
        case .derivation:
            return palette.derivation
        case .strategy:
            return palette.strategy
        case .focus:
            return palette.focus
        case .highlighter:
            return palette.defaultInk
        }
    }
}

// MARK: - 3.5 四区之四：右下常驻公式与二级结论停靠条（zone_formula_dock）

private struct LessonBoardFormulaDockView: View {
    let items: [String]
    let palette: LessonBoardCanvasPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("常驻公式")
                .font(IBFont.caption2)
                .fontWeight(.semibold)
                .foregroundStyle(palette.tertiaryInk)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, raw in
                        LessonMathRichLineView(
                            text: raw,
                            highlightRanges: [],
                            isActiveStep: true,
                            baseInkColor: palette.derivation,
                            fontSize: 15
                        )
                        .equatable()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                .fill(palette.background)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                .stroke(palette.divider, lineWidth: 0.9)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.secondarySurface)
    }
}

// MARK: - 4. 标准数学排版器（零原始 ASCII 数学符号、真分数上下显示且支持同色点击热区）

struct LessonMathRichLineView: View, Equatable {
    let text: String
    var highlightRanges: [LessonLineHighlightRange] = []
    var isActiveStep: Bool = true
    var baseInkColor: Color = IBColor.textPrimary
    var fontSize: CGFloat = 19
    var wrapProse = false
    var controller: LessonSessionController?
    var stepIndex: Int?

    // 音频和左图每帧更新，已写完且未改变高亮的行无需重新分词和测量。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.highlightRanges == rhs.highlightRanges &&
            lhs.isActiveStep == rhs.isActiveStep && lhs.baseInkColor == rhs.baseInkColor &&
            lhs.fontSize == rhs.fontSize && lhs.wrapProse == rhs.wrapProse &&
            lhs.controller === rhs.controller && lhs.stepIndex == rhs.stepIndex
    }

    var body: some View {
        if wrapProse && text.contains(where: \.isNewline) {
            let rows = LessonMathTextFormatter.tokenizeProseRows(text, highlights: highlightRanges)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.indices, id: \.self) { i in
                    mathRow(rows[i])
                }
            }
        } else {
            mathRow(LessonMathTextFormatter.tokenizeLine(text, highlights: highlightRanges, wrapProse: wrapProse))
        }
    }

    private func mathRow(_ segments: [LessonMathTextFormatter.Segment]) -> some View {
        LessonWrapFlowLayout(horizontalSpacing: 2, verticalSpacing: 6) {
            ForEach(segments) { segment in
                switch segment {
                case .text(let part):
                    partView(part, inFraction: false)
                case .fraction(let numerator, let denominator):
                    VStack(spacing: 1) {
                        partView(numerator, inFraction: true)
                        Rectangle()
                            .fill(baseInkColor)
                            .frame(height: 1.15)
                            .frame(minWidth: 16)
                        partView(denominator, inFraction: true)
                    }
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func partView(_ part: LessonMathTextFormatter.Part, inFraction: Bool) -> some View {
        let size = inFraction ? max(11, fontSize * 0.74) : fontSize
        if let highlight = part.highlight, let controller, let stepIndex {
            let tint = Color(uiColor: LessonSavePayloadBuilder.uiColor(hex: highlight.colorHex))
            Button {
                controller.selectLineReference(at: part.tapOffset, stepIndex: stepIndex)
            } label: {
                Text(part.text)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, inFraction ? 3 : 5)
                    .padding(.vertical, 1)
                    .background(tint.opacity(highlight.isSelected ? 0.24 : 0.12), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(tint.opacity(highlight.isSelected ? 0.65 : 0.25), lineWidth: highlight.isSelected ? 1.2 : 0.6)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("高亮符号 \(highlight.label)")
        } else {
            let tint = part.highlight.map { Color(uiColor: LessonSavePayloadBuilder.uiColor(hex: $0.colorHex)) }
            Text(part.text)
                .font(.system(size: size, weight: inFraction ? .semibold : (isActiveStep ? .medium : .regular)))
                .foregroundStyle(tint ?? baseInkColor)
                .background((tint ?? .clear).opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

/// 轻量自换行流式排版（保证含上下分式与彩色可点符号的公式行对齐不重叠）。
private struct LessonWrapFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 2
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 420
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var totalW: CGFloat = 0

        for view in subviews {
            let sz = view.sizeThatFits(ProposedViewSize(width: maxW, height: nil))
            if x > 0 && x + sz.width > maxW {
                y += rowH + verticalSpacing
                x = 0
                rowH = 0
            }
            x += sz.width + horizontalSpacing
            totalW = max(totalW, x)
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: min(maxW, totalW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(LayoutSubview, CGSize)]] = []
        var current: [(LayoutSubview, CGSize)] = []
        var x: CGFloat = 0

        for view in subviews {
            let sz = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if !current.isEmpty && x + sz.width > bounds.width {
                rows.append(current)
                current = []
                x = 0
            }
            current.append((view, sz))
            x += sz.width + horizontalSpacing
        }
        if !current.isEmpty { rows.append(current) }

        var y = bounds.minY
        for row in rows {
            let rowH = row.map(\.1.height).max() ?? 0
            var rx = bounds.minX
            for (view, sz) in row {
                let centeredY = y + (rowH - sz.height) * 0.5
                view.place(at: CGPoint(x: rx, y: centeredY), proposal: ProposedViewSize(sz))
                rx += sz.width + horizontalSpacing
            }
            y += rowH + verticalSpacing
        }
    }
}

// MARK: - 5. 透明画布演示叠加层（供双编辑器直接挂接，普通高亮完全触摸穿透不挡 PencilKit）

public struct LessonCanvasOverlayView: View {
    public var controller: LessonSessionController

    public init(controller: LessonSessionController) {
        self.controller = controller
    }

    public var body: some View {
        Group {
            if controller.isSessionActive && (
                !controller.currentSnapshot.visibleObjects.isEmpty
                || !controller.currentSnapshot.activeHighlights.isEmpty
                || !controller.currentSnapshot.activeSyncVisuals.isEmpty
                || controller.currentSnapshot.activeLassoOverlay != nil
                || controller.currentSnapshot.laserCursorPoint != nil
            ) {
                let displayed = LessonVectorBoardGeometry.arrangingCoordinates(in: controller.currentSnapshot)
                ZStack {
                    LessonBoardVectorCanvasView(
                        snapshot: displayed,
                        canvasTheme: controller.canvasTheme
                    )
                    LessonBoardSyncVisualCanvasView(
                        snapshot: displayed,
                        palette: LessonBoardCanvasPalette(isBlackboardDark: controller.canvasTheme == .blackboardDark)
                    )
                }
                .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - 6. 原生 SwiftUI Canvas 矢量动画渲染器（路径逐笔显露、裁剪高亮、笔尖、外侧避让字母）

public struct LessonBoardVectorCanvasView: View {
    public let snapshot: LessonPresentationSnapshot
    public var canvasTheme: LessonCanvasTheme?
    private let boardFrame: CGRect?
    @Environment(\.colorScheme) private var colorScheme

    public init(snapshot: LessonPresentationSnapshot, canvasTheme: LessonCanvasTheme? = nil, boardFrame: CGRect? = nil) {
        self.snapshot = snapshot
        self.canvasTheme = canvasTheme
        self.boardFrame = boardFrame
    }

    public var body: some View {
        let useDarkHalo = canvasTheme.map { $0 == .blackboardDark } ?? (colorScheme == .dark)
        let vectorBoard = snapshot.photoLayout == .vectorBoard
        let paperHaloColor = useDarkHalo
            ? Color(red: 18.0 / 255.0, green: 22.0 / 255.0, blue: 25.0 / 255.0)
            : Color(red: 250.0 / 255.0, green: 246.0 / 255.0, blue: 233.0 / 255.0)
        Canvas { context, size in
            let scaleX = (boardFrame?.width ?? size.width) / CGFloat(max(1, snapshot.boardSize.width))
            let scaleY = (boardFrame?.height ?? size.height) / CGFloat(max(1, snapshot.boardSize.height))
            let s = min(scaleX, scaleY)
            let ox = boardFrame?.minX ?? (size.width - CGFloat(snapshot.boardSize.width) * s) * 0.5
            let oy = boardFrame?.minY ?? (size.height - CGFloat(snapshot.boardSize.height) * s) * 0.5

            func pt(_ p: LessonPoint) -> CGPoint {
                CGPoint(x: ox + CGFloat(p.x) * s, y: oy + CGFloat(p.y) * s)
            }

            func ink(_ hex: String) -> Color {
                if vectorBoard && useDarkHalo {
                    switch hex.uppercased() {
                    case "#183B60", "#1C2A42", "#101727", "#000000": return .white.opacity(0.92)
                    case "#315FE7": return Color(red: 0.40, green: 0.75, blue: 1.0)
                    case "#058267": return Color(red: 0.35, green: 0.87, blue: 0.70)
                    default: break
                    }
                }
                return Color(uiColor: LessonSavePayloadBuilder.uiColor(hex: hex))
            }

            func drawTip(_ center: CGPoint, color: Color, in layer: inout GraphicsContext) {
                let r = max(3.5, min(7, 4.8 * s))
                let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
                layer.fill(circle, with: .color(color))
                layer.stroke(circle, with: .color(paperHaloColor), lineWidth: max(1, 1.5 * s))
            }

            // 1. 公开几何图元
            for obj in snapshot.visibleObjects where obj.visibleFraction > 0 && obj.status != .erased && obj.status != .rejected {
                let redrawing = vectorBoard && obj.origin == .problem
                let needsTip = redrawing && obj.visibleFraction < 1 && obj.status != .pausedPartial &&
                    !snapshot.penTips.contains { $0.objectID == obj.objectID }
                let color = ink(obj.style.colorHex).opacity(obj.style.opacity)
                let lw = max(1.8, CGFloat(obj.style.lineWidth) * s)
                let dash: [CGFloat] = obj.style.dashed ? [8 * s, 6 * s] : []
                let style = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round, dash: dash)

                if vectorBoard, obj.kind == .arc, let c = obj.geometry.points.first, c.isFinite,
                   let r = obj.geometry.radius, r.isFinite, r > 0,
                   let start = obj.geometry.startDeg, let end = obj.geometry.endDeg, start.isFinite, end.isFinite {
                    var path = Path()
                    path.addArc(center: pt(c), radius: r * s, startAngle: .degrees(start),
                                endAngle: .degrees(start + (end - start) * obj.visibleFraction), clockwise: end < start)
                    context.stroke(path, with: .color(color), style: style)
                    if needsTip, let tip = path.currentPoint { drawTip(tip, color: color, in: &context) }
                } else if vectorBoard, let ellipse = LessonVectorBoardGeometry.completedEllipse(obj) {
                    let bounds = CGRect(x: ox + ellipse.x * s, y: oy + ellipse.y * s,
                                        width: ellipse.width * s, height: ellipse.height * s)
                    context.stroke(Path(ellipseIn: bounds), with: .color(color), style: style)
                } else if obj.kind == .text, let p = obj.geometry.points.first, let text = obj.geometry.text {
                    if redrawing, snapshot.visibleVertexLabels.contains(where: {
                        LessonSafetyValidator.canonicalPointName($0.name) == LessonSafetyValidator.canonicalPointName(text) &&
                            $0.vertex.distance(to: p) < 42
                    }) { continue }
                    let fs = max(12, CGFloat(obj.geometry.fontSize ?? 20) * s)
                    let value = redrawing ? LessonMathTextFormatter.formatPlainMath(text) : text
                    let alpha = redrawing ? min(1, obj.visibleFraction * 2) : 1
                    let resolved = context.resolve(Text(value).font(.system(size: fs, weight: .semibold)).foregroundStyle(color.opacity(alpha)))
                    context.draw(resolved, at: pt(p), anchor: .bottomLeading)
                } else if obj.kind == .path, let pathData = obj.geometry.pathData,
                          case .success(let sanitized) = LessonPathSanitizer.parseAndRebuild(pathData) {
                    let fullPath = Self.buildPath(from: sanitized.commands, scale: s, ox: ox, oy: oy)
                    let trimmed = obj.visibleFraction >= 1.0 ? fullPath : fullPath.trimmedPath(from: 0, to: CGFloat(obj.visibleFraction))
                    context.stroke(trimmed, with: .color(color), style: style)
                    if needsTip, let tip = trimmed.currentPoint { drawTip(tip, color: color, in: &context) }
                } else if obj.kind == .point, let p = obj.geometry.points.first {
                    // 点名图层本身带点。两次描点会遮掉细短线段，尤其是相邻的两个焦点。
                    if redrawing, snapshot.visibleVertexLabels.contains(where: { $0.vertex.distance(to: p) < 0.5 }) {
                        continue
                    }
                    let center = pt(p)
                    let r = redrawing ? max(3, 4.0 * s) * sqrt(min(1, obj.visibleFraction)) : 5.4 * s
                    let dotPath = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                    context.fill(dotPath, with: .color(color))
                    context.stroke(dotPath, with: .color(paperHaloColor), lineWidth: 1.8 * s)
                } else {
                    let polylines = redrawing ? LessonVectorBoardGeometry.polylines(for: obj) :
                        LessonSavePayloadBuilder.samplePolylines(for: obj)
                    for poly in polylines where poly.count >= 2 {
                        var path = Path()
                        path.move(to: CGPoint(x: ox + poly[0].x * s, y: oy + poly[0].y * s))
                        for c in poly.dropFirst() {
                            path.addLine(to: CGPoint(x: ox + c.x * s, y: oy + c.y * s))
                        }
                        context.stroke(path, with: .color(color), style: style)
                    }
                    if needsTip, let end = polylines.first?.last {
                        drawTip(CGPoint(x: ox + end.x * s, y: oy + end.y * s), color: color, in: &context)
                    }
                }
            }

            // 2. 已裁剪高亮层（绝不提前露出未画完线条）
            for h in snapshot.activeHighlights {
                let color = Color(uiColor: LessonSavePayloadBuilder.uiColor(hex: h.colorHex))
                let p = h.pulse
                switch h.kind {
                case .segment where h.points.count >= 2:
                    var path = Path()
                    path.move(to: pt(h.points[0]))
                    path.addLine(to: pt(h.points[1]))
                    context.stroke(path, with: .color(color.opacity(0.22 + 0.08 * p)), style: StrokeStyle(lineWidth: CGFloat(13 + 4 * p) * s, lineCap: .round))
                    context.stroke(path, with: .color(color.opacity(0.95)), style: StrokeStyle(lineWidth: CGFloat(2.8 + 0.4 * p) * s, lineCap: .round))
                    for ep in [h.points[0], h.points[1]] {
                        let c = pt(ep)
                        let r = 4.6 * s
                        context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(color))
                    }

                case .polygon where h.points.count >= 3:
                    var path = Path()
                    path.move(to: pt(h.points[0]))
                    for v in h.points.dropFirst() { path.addLine(to: pt(v)) }
                    path.closeSubpath()
                    context.fill(path, with: .color(color.opacity(0.11 + 0.05 * p)))
                    context.stroke(path, with: .color(color.opacity(0.24 + 0.08 * p)), style: StrokeStyle(lineWidth: 11 * s, lineJoin: .round))
                    context.stroke(path, with: .color(color.opacity(0.94)), style: StrokeStyle(lineWidth: 2.6 * s, lineJoin: .round))

                case .angle where h.points.count == 3:
                    let a = h.points[0], o = h.points[1], b = h.points[2]
                    let u = LessonPoint(x: a.x - o.x, y: a.y - o.y)
                    let v = LessonPoint(x: b.x - o.x, y: b.y - o.y)
                    let lu = hypot(u.x, u.y), lv = hypot(v.x, v.y)
                    if min(lu, lv) > 1e-4 {
                        let cross = u.x * v.y - u.y * v.x
                        let dot = u.x * v.x + u.y * v.y
                        let turn = atan2(cross, dot)
                        let r = min(min(lu, lv) * 0.52, 27 + 14 * (1 - abs(turn) / .pi))
                        let startAng = atan2(u.y, u.x)
                        var sector = Path()
                        sector.move(to: pt(o))
                        sector.addArc(
                            center: pt(o),
                            radius: CGFloat(r) * s,
                            startAngle: .radians(startAng),
                            endAngle: .radians(startAng + turn),
                            clockwise: turn < 0
                        )
                        sector.closeSubpath()
                        context.fill(sector, with: .color(color.opacity(0.25 + 0.08 * p)))
                        context.stroke(sector, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: 2.4 * s, lineJoin: .round))
                    }

                case .point where !h.points.isEmpty:
                    let c = pt(h.points[0])
                    let r = CGFloat(10 + 2 * p) * s
                    let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    context.fill(ring, with: .color(color.opacity(0.16)))
                    context.stroke(ring, with: .color(color.opacity(0.95)), lineWidth: 2.5 * s)

                case .circle where !h.points.isEmpty && (h.radius ?? 0) > 0:
                    let c = pt(h.points[0])
                    let r = CGFloat(h.radius!) * s
                    let circ = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    context.fill(circ, with: .color(color.opacity(0.09)))
                    context.stroke(circ, with: .color(color.opacity(0.24)), lineWidth: 11 * s)
                    context.stroke(circ, with: .color(color.opacity(0.95)), lineWidth: 2.6 * s)

                default:
                    break
                }
            }

            // 3. 动态落笔笔尖（冻结或导出时自动为空）
            for tip in snapshot.penTips {
                let c = pt(tip.position)
                let col = ink(tip.colorHex)
                let r = 4.8 * s
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                context.fill(circle, with: .color(col))
                context.stroke(circle, with: .color(paperHaloColor), lineWidth: 1.8 * s)
            }

            // 4. 外侧避让顶点字母、圆点与细引导线（深浅模式自适应纸色描边，清晰醒目）
            let fontSize = max(12, 21.0 * s)
            for v in snapshot.visibleVertexLabels {
                let col = ink(v.colorHex)
                if let ls = v.leaderStart, let le = v.leaderEnd {
                    var lp = Path()
                    lp.move(to: pt(ls))
                    lp.addLine(to: pt(le))
                    context.stroke(lp, with: .color(col.opacity(0.75)), style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round, dash: [2.2 * s, 2.4 * s]))
                }
                let vc = pt(v.vertex)
                let vr = 3.8 * s
                let dotPath = Path(ellipseIn: CGRect(x: vc.x - vr, y: vc.y - vr, width: vr * 2, height: vr * 2))
                context.fill(dotPath, with: .color(col))
                context.stroke(dotPath, with: .color(paperHaloColor), lineWidth: 2.2 * s)

                let lc = pt(v.labelCenter)
                let name = vectorBoard ? LessonVectorBoardGeometry.vertexTitle(v.name) : v.name
                let halo = context.resolve(Text(name).font(.system(size: fontSize, weight: .bold)).foregroundStyle(paperHaloColor))
                for dx in [-1.6, 0.0, 1.6] {
                    for dy in [-1.6, 0.0, 1.6] where dx != 0 || dy != 0 {
                        context.draw(halo, at: CGPoint(x: lc.x + dx, y: lc.y + dy), anchor: .center)
                    }
                }
                let fg = context.resolve(Text(name).font(.system(size: fontSize, weight: .bold)).foregroundStyle(col))
                context.draw(fg, at: lc, anchor: .center)
            }
        }
    }

    nonisolated fileprivate static func buildPath(from commands: [LessonPathCommand], scale s: CGFloat, ox: CGFloat, oy: CGFloat) -> Path {
        var path = Path()
        var cur = CGPoint.zero
        var subStart = CGPoint.zero

        func toCanvas(_ p: CGPoint) -> CGPoint {
            CGPoint(x: ox + p.x * s, y: oy + p.y * s)
        }

        for cmd in commands {
            switch cmd {
            case .moveTo(let rel, let x, let y):
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                subStart = cur
                path.move(to: toCanvas(cur))
            case .lineTo(let rel, let x, let y):
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: toCanvas(cur))
            case .horizontalLineTo(let rel, let x):
                cur.x = rel ? cur.x + x : x
                path.addLine(to: toCanvas(cur))
            case .verticalLineTo(let rel, let y):
                cur.y = rel ? cur.y + y : y
                path.addLine(to: toCanvas(cur))
            case .quadCurveTo(let rel, let cx, let cy, let x, let y):
                let c = rel ? CGPoint(x: cur.x + cx, y: cur.y + cy) : CGPoint(x: cx, y: cy)
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: toCanvas(cur), control: toCanvas(c))
            case .smoothQuadTo(let rel, let x, let y):
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: toCanvas(cur))
            case .cubicCurveTo(let rel, let c1x, let c1y, let c2x, let c2y, let x, let y):
                let c1 = rel ? CGPoint(x: cur.x + c1x, y: cur.y + c1y) : CGPoint(x: c1x, y: c1y)
                let c2 = rel ? CGPoint(x: cur.x + c2x, y: cur.y + c2y) : CGPoint(x: c2x, y: c2y)
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: toCanvas(cur), control1: toCanvas(c1), control2: toCanvas(c2))
            case .smoothCubicTo(let rel, let c2x, let c2y, let x, let y):
                let c2 = rel ? CGPoint(x: cur.x + c2x, y: cur.y + c2y) : CGPoint(x: c2x, y: c2y)
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: toCanvas(cur), control: toCanvas(c2))
            case .arcTo(let rel, _, _, _, _, _, let x, let y):
                cur = rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: toCanvas(cur))
            case .closePath:
                path.closeSubpath()
                cur = subStart
            }
        }
        return path
    }
}

// MARK: - 7. 严防中文输入法组合态误提交的 UITextField（规范第 4.2.4 节）

private struct LessonIMESafeTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onCommitConfirmed: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator
        tf.placeholder = placeholder
        tf.font = UIFont.systemFont(ofSize: 14)
        tf.returnKeyType = .send
        tf.clearButtonMode = .whileEditing
        tf.autocorrectionType = .default
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.markedTextRange == nil && uiView.text != text {
            uiView.text = text
        }
        uiView.placeholder = placeholder
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LessonIMESafeTextField
        init(parent: LessonIMESafeTextField) { self.parent = parent }

        @objc func textDidChange(_ sender: UITextField) {
            if sender.markedTextRange == nil {
                parent.text = sender.text ?? ""
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            // 严禁在中文拼音/手写输入法候选组合态回车误发送！
            guard textField.markedTextRange == nil else {
                return false
            }
            let current = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !current.isEmpty else { return false }
            parent.text = current
            parent.onCommitConfirmed()
            return false
        }
    }
}

// MARK: - 8. 临时白板 PencilKit 手写画布与历史/分享弹窗

private struct LessonBoardPKCanvasRepresentable: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: UIColor(red: 0.88, green: 0.27, blue: 0.23, alpha: 1.0), width: 3.0)
        canvas.drawing = drawing
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if uiView.drawing.strokes.count != drawing.strokes.count {
            uiView.drawing = drawing
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: LessonBoardPKCanvasRepresentable
        init(parent: LessonBoardPKCanvasRepresentable) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.drawing = canvasView.drawing
        }
    }
}

/// 旧记录缺少标题时会直接截取题干前 24 个字符，截断的位置可能落在分式中。
/// 仅整理列表预览，保留历史文件中的完整题面及播放文本。
struct LessonHistoryPreview {
    let title: String
    let summary: String

    init(title: String, summary: String, source: LessonSourceKind) {
        let raw = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let derived = String(summary.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = raw.isEmpty || raw == derived
            ? (source == .photoAttachment ? "拍题讲解" : "AI 讲题")
            : Self.preview(raw, budget: 30)
        self.summary = Self.preview(summary.trimmingCharacters(in: .whitespacesAndNewlines), budget: 68)
    }

    /// 长题只在普通文字中间或完整分式之间省略，横线、上下标与分母作为整体保留。
    private static func preview(_ source: String, budget: Int) -> String {
        guard source.count > budget else { return source }
        var result = ""
        var left = budget
        for part in LessonMathTextFormatter.tokenizeLine(source) {
            switch part {
            case .text(let plain):
                guard plain.text.count <= left else { return result + plain.text.prefix(left) + "…" }
                result += plain.text
                left -= plain.text.count
            case .fraction(let top, let bottom):
                let width = max(top.text.count, bottom.text.count) + 2
                guard width <= left else { return result + "…" }
                result += "\\frac{\(top.text)}{\(bottom.text)}"
                left -= width
            }
        }
        return result
    }
}

public struct LessonHistoryDrawerSheet: View {
    public var controller: LessonSessionController
    public var onDismiss: () -> Void
    private let store = LessonHistoryStore.shared

    public init(controller: LessonSessionController, onDismiss: @escaping () -> Void) {
        self.controller = controller
        self.onDismiss = onDismiss
    }

    public var body: some View {
        NavigationStack {
            List {
                if store.entries.isEmpty {
                    Text("暂无讲题历史记录")
                        .font(IBFont.subhead)
                        .foregroundStyle(IBColor.textSecondary)
                } else {
                    ForEach(store.entries) { entry in
                        let preview = LessonHistoryPreview(title: entry.title, summary: entry.summary, source: entry.sourceKind)
                        Button {
                            controller.restoreFromHistory(recordID: entry.id)
                            onDismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .top) {
                                    LessonMathRichLineView(text: preview.title, fontSize: 16)
                                        .equatable()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(entry.updatedAt, style: .relative)
                                        .font(IBFont.caption2)
                                        .foregroundStyle(IBColor.textTertiary)
                                        .fixedSize()
                                }
                                if !preview.summary.isEmpty {
                                    LessonMathRichLineView(
                                        text: preview.summary, isActiveStep: false, baseInkColor: IBColor.textSecondary,
                                        fontSize: 14, wrapProse: true
                                    )
                                    .equatable()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                HStack(spacing: 8) {
                                    Text("已讲 \(entry.completedStepCount)/\(max(entry.stepCount, entry.completedStepCount)) 步")
                                        .font(IBFont.caption2)
                                        .foregroundStyle(IBColor.textTertiary)
                                    if entry.hasDynamicGeometry {
                                        Text("含动态几何")
                                            .font(IBFont.caption2)
                                            .foregroundStyle(IBColor.accent)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteRecord(id: entry.id)
                            } label: {
                                Text("删除")
                            }
                        }
                    }
                }
            }
            .navigationTitle("讲题历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", action: onDismiss)
                }
            }
        }
    }
}

private struct LessonActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 9. 讲题板定制轻量线性矢量图标与实时流式脉冲光标（零 emoji、与 InkBridgeIcon 1.75pt 线框风格统一）

private struct LessonStreamingCursorView: View {
    var color: Color
    var height: CGFloat = 15
    @State private var isBright = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(color)
            .frame(width: 2.2, height: height)
            .opacity(isBright ? 0.95 : 0.22)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    isBright = false
                }
            }
            .accessibilityHidden(true)
    }
}

private struct LessonStreamingPulseDot: View {
    var color: Color
    @State private var isExpanded = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6.5, height: 6.5)
            .scaleEffect(isExpanded ? 1.18 : 0.82)
            .opacity(isExpanded ? 1.0 : 0.45)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) {
                    isExpanded = true
                }
            }
            .accessibilityHidden(true)
    }
}

private struct LessonMiniIcon: View {
    enum Kind {
        case play
        case pause
        case replay
        case mic
        case volumeOn
        case volumeMuted
        case send
    }

    let kind: Kind
    var size: CGFloat = 16
    var color: Color = IBColor.textPrimary

    init(_ kind: Kind, size: CGFloat = 16, color: Color = IBColor.textPrimary) {
        self.kind = kind
        self.size = size
        self.color = color
    }

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height) / 24.0
            let ox = (sz.width - 24.0 * s) * 0.5
            let oy = (sz.height - 24.0 * s) * 0.5
            let strokeStyle = StrokeStyle(lineWidth: 1.85 * s, lineCap: .round, lineJoin: .round)

            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * s, y: oy + y * s)
            }

            switch kind {
            case .play:
                var path = Path()
                path.move(to: p(7.2, 5.2))
                path.addLine(to: p(19.0, 12.0))
                path.addLine(to: p(7.2, 18.8))
                path.closeSubpath()
                ctx.fill(path, with: .color(color))

            case .pause:
                let left = Path(roundedRect: CGRect(x: ox + 6.5 * s, y: oy + 5.2 * s, width: 3.6 * s, height: 13.6 * s), cornerRadius: 1.1 * s)
                let right = Path(roundedRect: CGRect(x: ox + 13.9 * s, y: oy + 5.2 * s, width: 3.6 * s, height: 13.6 * s), cornerRadius: 1.1 * s)
                ctx.fill(left, with: .color(color))
                ctx.fill(right, with: .color(color))

            case .replay:
                var arc = Path()
                arc.addArc(
                    center: p(12, 12.2),
                    radius: 6.8 * s,
                    startAngle: .degrees(-135),
                    endAngle: .degrees(165),
                    clockwise: false
                )
                ctx.stroke(arc, with: .color(color), style: strokeStyle)
                var head = Path()
                head.move(to: p(6.6, 5.4))
                head.addLine(to: p(6.8, 9.4))
                head.addLine(to: p(10.8, 9.0))
                ctx.stroke(head, with: .color(color), style: strokeStyle)

            case .mic:
                let capsule = Path(roundedRect: CGRect(x: ox + 8.8 * s, y: oy + 3.4 * s, width: 6.4 * s, height: 10.2 * s), cornerRadius: 3.2 * s)
                ctx.stroke(capsule, with: .color(color), style: strokeStyle)
                var cradle = Path()
                cradle.addArc(
                    center: p(12, 10.8),
                    radius: 6.0 * s,
                    startAngle: .degrees(10),
                    endAngle: .degrees(170),
                    clockwise: false
                )
                ctx.stroke(cradle, with: .color(color), style: strokeStyle)
                var stand = Path()
                stand.move(to: p(12, 16.8))
                stand.addLine(to: p(12, 20.4))
                stand.move(to: p(8.8, 20.4))
                stand.addLine(to: p(15.2, 20.4))
                ctx.stroke(stand, with: .color(color), style: strokeStyle)

            case .volumeOn:
                var cone = Path()
                cone.move(to: p(4.5, 9.5))
                cone.addLine(to: p(8.2, 9.5))
                cone.addLine(to: p(13.0, 5.5))
                cone.addLine(to: p(13.0, 18.5))
                cone.addLine(to: p(8.2, 14.5))
                cone.addLine(to: p(4.5, 14.5))
                cone.closeSubpath()
                ctx.stroke(cone, with: .color(color), style: strokeStyle)
                var w1 = Path()
                w1.addArc(center: p(14.8, 12), radius: 3.2 * s, startAngle: .degrees(-48), endAngle: .degrees(48), clockwise: false)
                ctx.stroke(w1, with: .color(color), style: strokeStyle)
                var w2 = Path()
                w2.addArc(center: p(15.2, 12), radius: 6.0 * s, startAngle: .degrees(-48), endAngle: .degrees(48), clockwise: false)
                ctx.stroke(w2, with: .color(color), style: strokeStyle)

            case .volumeMuted:
                var cone = Path()
                cone.move(to: p(4.2, 9.5))
                cone.addLine(to: p(7.9, 9.5))
                cone.addLine(to: p(12.6, 5.5))
                cone.addLine(to: p(12.6, 18.5))
                cone.addLine(to: p(7.9, 14.5))
                cone.addLine(to: p(4.2, 14.5))
                cone.closeSubpath()
                ctx.stroke(cone, with: .color(color), style: strokeStyle)
                var cross = Path()
                cross.move(to: p(16.0, 9.2))
                cross.addLine(to: p(20.6, 14.8))
                cross.move(to: p(20.6, 9.2))
                cross.addLine(to: p(16.0, 14.8))
                ctx.stroke(cross, with: .color(color), style: strokeStyle)

            case .send:
                var arrow = Path()
                arrow.move(to: p(12.0, 18.4))
                arrow.addLine(to: p(12.0, 5.8))
                arrow.move(to: p(6.8, 10.8))
                arrow.addLine(to: p(12.0, 5.6))
                arrow.addLine(to: p(17.2, 10.8))
                ctx.stroke(arrow, with: .color(color), style: StrokeStyle(lineWidth: 2.0 * s, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
