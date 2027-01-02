import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - InkBridgeSettingsModalView（墨页统一经典分栏设置面板）

/// 严格复刻 `design/notability-design-system.css` `.ib-settings`（196pt 左侧导航 + 右侧分组表单）的墨页统一设置面板：
/// - `AI 助手`：`AISettingsView`（多方案 / 协议 / Base URL / Keychain API Key / 停顿秒数 / 系统提示词 / 测试连接）
/// - `AI 讲题`：`AITeachingSettingsView`（讲题开关、授课风格、同步朗读与连续对话参数）
/// - `离线语音`：`LocalVoiceSettingsView`（本地 NeuTTS Mini 1 播报与 SenseVoice-Small 抗口音识别模型管理）
/// - `Apple Pencil`：`PencilSettingsView`（压感灵敏度曲线 / 轻捏 / 双击 / 空白长按 / 图形吸附 / 悬停 / 触觉）
/// - `投屏与演示`：外接屏状态、默认对齐模式（贴合投影比例 / 全页）、对齐框与遮罩开关
/// - `局域网传输`：局域网一键接收服务、监听端口与快捷扫码
/// - `通用与纸张`：外观主题、纸张默认模板、数据备份与关于墨页
struct InkBridgeSettingsModalView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case aiAssistant = "AI 助手"
        case aiTeaching = "AI 讲题"
        case localVoice = "离线语音"
        case applePencil = "Apple Pencil"
        case projection = "投屏与演示"
        case lanTransfer = "局域网传输"
        case general = "通用与纸张"
        case diagnostics = "运行诊断与日志"

        var id: String { rawValue }

        var iconName: InkBridgeIconName {
            switch self {
            case .aiAssistant: return .aiSpark
            case .aiTeaching: return .aiTutor
            case .localVoice: return .chat
            case .applePencil: return .squeeze
            case .projection: return .projector
            case .lanTransfer: return .lanPush
            case .general: return .settings
            case .diagnostics: return .diagnostics
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: SectionTab
    @State private var showLegacyAdvancedSheet = false

    init(initialTab: SectionTab = .aiAssistant) {
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        HStack(spacing: 0) {
            InkBridgeSettingsSidebarView(selectedTab: $selectedTab)

            VStack(spacing: 0) {
                InkBridgeSettingsHeaderBar(title: selectedTab.rawValue) {
                    dismiss()
                }

                InkBridgeSettingsDetailRouter(
                    selectedTab: $selectedTab,
                    onOpenLegacyAdvanced: { showLegacyAdvancedSheet = true }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(IBColor.surfaceSunken)
        .sheet(isPresented: $showLegacyAdvancedSheet) {
            OwlLunaSettingsView()
                .appModels()
                .presentationSizing(.page)
        }
    }
}

// MARK: - 左侧导航与顶栏（独立轻量子视图，避免膨胀外壳 Body 泛型树）

private struct InkBridgeSettingsSidebarView: View {
    @Binding var selectedTab: InkBridgeSettingsModalView.SectionTab

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("设置")
                    .font(IBFont.headlineBold)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 10)

            ForEach(InkBridgeSettingsModalView.SectionTab.allCases) { tab in
                InkBridgeSettingsSidebarRow(
                    tab: tab,
                    isSelected: selectedTab == tab
                ) {
                    selectedTab = tab
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 2) {
                Text("墨页 InkBridge")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                Text("iPadOS 原生互动课件与手写笔记")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .frame(width: 196)
        .background(IBColor.surface)
        .overlay(alignment: .trailing) {
            Rectangle().fill(IBColor.line).frame(width: 1)
        }
    }
}

private struct InkBridgeSettingsSidebarRow: View {
    let tab: InkBridgeSettingsModalView.SectionTab
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if tab == .localVoice {
                    LocalVoiceSidebarGlyph(
                        size: IBLayout.iconSm,
                        color: isSelected ? IBColor.accent : IBColor.textSecondary
                    )
                } else {
                    InkBridgeIcon(tab.iconName, size: IBLayout.iconSm, color: isSelected ? IBColor.accent : IBColor.textSecondary)
                }
                Text(tab.rawValue)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? IBColor.accent : IBColor.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(isSelected ? IBColor.accentSoft : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: IBRadius.md))
        }
        .buttonStyle(.plain)
    }
}

private struct InkBridgeSettingsHeaderBar: View {
    let title: String
    let onDone: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(IBFont.headline)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Button("完成", action: onDone)
                .font(IBFont.subheadMedium)
                .foregroundStyle(IBColor.accent)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.accentSoft))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .background(IBColor.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(IBColor.line).frame(height: 1)
        }
    }
}

private struct InkBridgeSettingsDetailRouter: View {
    @Binding var selectedTab: InkBridgeSettingsModalView.SectionTab
    let onOpenLegacyAdvanced: () -> Void

    var body: some View {
        switch selectedTab {
        case .aiAssistant:
            AISettingsView(
                onNavigateToLocalVoiceSettings: {
                    withAnimation(IBMotion.easeFast) {
                        selectedTab = .localVoice
                    }
                }
            )
        case .aiTeaching:
            AITeachingSettingsView(
                onNavigateToModelSettings: {
                    withAnimation(IBMotion.easeFast) {
                        selectedTab = .aiAssistant
                    }
                },
                onNavigateToLocalVoiceSettings: {
                    withAnimation(IBMotion.easeFast) {
                        selectedTab = .localVoice
                    }
                }
            )
        case .localVoice:
            LocalVoiceSettingsView()
        case .applePencil:
            PencilSettingsView()
        case .projection:
            InkBridgeProjectionSettingsView()
        case .lanTransfer:
            InkBridgeLANSettingsView()
        case .general:
            InkBridgeGeneralSettingsView(onOpenLegacyAdvanced: onOpenLegacyAdvanced)
        case .diagnostics:
            InkBridgeDiagnosticsSettingsView()
        }
    }
}

// MARK: - 投屏与演示设置页（独立子视图）

private struct InkBridgeProjectionSettingsView: View {
    @State private var externalDisplay = ExternalDisplay.shared
    @State private var prefs = InkBridgePreferencesStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                InkBridgeSettingsCardSection(title: "外接投屏比例对齐") {
                    connectionStatusRow
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    autoPresentRow
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    alignmentModeRow
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    alignmentGuideRow
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    dimOutsideRow
                }
            }
            .padding(20)
        }
        .background(IBColor.surfaceSunken)
    }

    private var connectionStatusRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("当前屏幕共享状态")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(
                    externalDisplay.isConnected
                        ? "\(externalDisplay.screenSharingDisplayName) · \(externalDisplay.externalAspectBadge ?? "") \(externalDisplay.isShowing ? "正在独立演示" : (externalDisplay.isShowingStandbyWallpaper ? "待机壁纸保护中" : "可独立演示"))"
                        : (externalDisplay.isSystemScreenCaptured
                            ? "仅检测到镜像或录屏，尚未获得独立外屏"
                            : "在笔记或课件中接入 HDMI 或 AirPlay 后可独立演示")
                )
                .font(IBFont.caption)
                .foregroundStyle(externalDisplay.isConnected ? IBColor.success : IBColor.textTertiary)
            }
            Spacer()
            Circle()
                .fill(externalDisplay.isConnected ? IBColor.success : IBColor.textDisabled)
                .frame(width: 8, height: 8)
        }
        .padding(14)
    }

    private var autoPresentRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("连接外屏时自动演示")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text("外屏只显示课件、批注和激光笔，工具栏留在 iPad 上")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer()
            Toggle("自动进入屏幕共享", isOn: $prefs.autoEnterScreenSharingOnMirror)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(14)
    }

    private var alignmentModeRow: some View {
        HStack {
            Text("默认画面对齐方式")
                .font(IBFont.footnote)
                .fontWeight(.medium)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Picker("对齐方式", selection: $externalDisplay.alignmentMode) {
                Text("贴合投影比例").tag(ProjectionAlignmentMode.fitToProjectorAspect)
                Text("全页显示").tag(ProjectionAlignmentMode.fullPage)
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
        }
        .padding(14)
    }

    private var alignmentGuideRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("在 iPad 端绘制投屏对齐参考框")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text("精准标示 16:9 / 16:10 投影边界，防止板书超出幕布")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            Spacer()
            Toggle("投屏对齐框", isOn: $externalDisplay.showAlignmentGuideOnIPad)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(14)
    }

    private var dimOutsideRow: some View {
        HStack {
            Text("暗化对齐框外区域")
                .font(IBFont.footnote)
                .fontWeight(.medium)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Toggle("暗化框外", isOn: $prefs.dimOutsideProjection)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(14)
    }
}

// MARK: - 局域网传输设置页（独立子视图）

private struct InkBridgeLANSettingsView: View {
    @State private var coursewareStore = CoursewareStore.shared
    @State private var prefs = InkBridgePreferencesStore.shared
    @State private var portDraftText: String = "\(InkBridgePreferencesStore.shared.lanPort)"
    @State private var portStatusMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                InkBridgeSettingsCardSection(title: "嵌入式局域网课件接收台") {
                    serverToggleRow
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    portEditorRow
                }
            }
            .padding(20)
        }
        .background(IBColor.surfaceSunken)
    }

    private var serverToggleRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("局域网一键接收服务")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(coursewareStore.primaryLANURL ?? "开启后即可通过 Mac 浏览器或 push_to_ipad.py 推送课件")
                    .font(IBFont.mono(11.5))
                    .foregroundStyle(coursewareStore.isLANServerRunning ? IBColor.success : IBColor.textTertiary)
            }
            Spacer()
            Toggle(
                "开启接收",
                isOn: Binding(
                    get: { coursewareStore.isLANServerRunning },
                    set: { on in
                        Task {
                            if on {
                                _ = await coursewareStore.startLANServer(port: prefs.lanPort)
                            } else {
                                await coursewareStore.stopLANServer()
                            }
                        }
                    }
                )
            )
            .labelsHidden()
            .tint(IBColor.accent)
            .scaleEffect(0.84)
        }
        .padding(14)
    }

    private var portEditorRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("首选监听端口")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(portStatusMessage ?? "范围 1025 ~ 65534，默认 8421")
                    .font(IBFont.caption)
                    .foregroundStyle(portStatusMessage == nil ? IBColor.textTertiary : IBColor.accent)
            }
            Spacer()
            TextField("8421", text: $portDraftText)
                .font(IBFont.mono(13, weight: .semibold))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(IBColor.textPrimary)
                .padding(.horizontal, 10)
                .frame(width: 82, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md)
                        .fill(IBColor.surfaceSunken)
                        .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.line, lineWidth: 1))
                )

            Button(coursewareStore.isLANServerRunning ? "应用并重启" : "应用端口") {
                applyLANPortChange()
            }
            .font(IBFont.caption)
            .foregroundStyle(IBColor.onAccent)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.accent))
            .buttonStyle(.plain)
        }
        .padding(14)
    }

    private func applyLANPortChange() {
        let trimmed = portDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed), parsed >= 1025, parsed <= 65534 else {
            portStatusMessage = "请输入 1025 ~ 65534 之间的有效端口号"
            portDraftText = "\(prefs.lanPort)"
            return
        }
        let nextPort = UInt16(parsed)
        prefs.lanPort = nextPort
        portDraftText = "\(nextPort)"
        if coursewareStore.isLANServerRunning {
            portStatusMessage = "正在切换至端口 \(nextPort) 并重启接收服务…"
            Task {
                await coursewareStore.stopLANServer()
                _ = await coursewareStore.startLANServer(port: nextPort)
                portStatusMessage = "已重启监听，当前端口：\(nextPort)"
            }
        } else {
            portStatusMessage = "已保存端口 \(nextPort)，下次开启接收服务时生效"
        }
    }
}

// MARK: - 通用与纸张设置页（独立子视图，按区块拆分防止单帧膨胀）

private struct InkBridgeGeneralSettingsView: View {
    let onOpenLegacyAdvanced: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                InkBridgeGeneralAppearanceSection()
                InkBridgeGeneralPaperSection()
                InkBridgeGeneralBackupSection(onOpenLegacyAdvanced: onOpenLegacyAdvanced)
            }
            .padding(20)
        }
        .background(IBColor.surfaceSunken)
    }
}

private struct InkBridgeGeneralAppearanceSection: View {
    @State private var prefs = InkBridgePreferencesStore.shared
    @AppStorage(SettingsKey.appearance) private var appearance: AppAppearance = .initial
    @AppStorage(SettingsKey.darkPaper) private var darkPaper = true

    var body: some View {
        InkBridgeSettingsCardSection(title: "外观与阅读") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("编辑器界面风格")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(prefs.editorChromeStyle.descriptionText)
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
                Picker("编辑器界面风格", selection: $prefs.editorChromeStyle) {
                    ForEach(IBEditorChromeStyle.allCases) { style in
                        Text(style.chineseLabel).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
            }
            .padding(14)

            Rectangle().fill(IBColor.line).frame(height: 1)

            InkBridgeGeneralToggleRow(
                title: "HTML 课件显示左侧收藏笔条",
                subtitle: "使用悬浮工具箱时，关闭此项可避免收藏笔条遮挡课件目录",
                isOn: $prefs.showLeftFavoritesBarInHTML
            )

            Rectangle().fill(IBColor.line).frame(height: 1)

            HStack {
                Text("界面主题")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Picker("界面主题", selection: $appearance) {
                    Text("跟随系统").tag(AppAppearance.system)
                    Text("浅色").tag(AppAppearance.light)
                    Text("深色").tag(AppAppearance.dark)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            .padding(14)

            Rectangle().fill(IBColor.line).frame(height: 1)

            InkBridgeGeneralToggleRow(
                title: "深色模式下保持纸面浅色",
                subtitle: "夜间批注时保持白纸黑字与原始笔记配色",
                isOn: Binding(get: { !darkPaper }, set: { darkPaper = !$0 })
            )
        }
    }
}

private struct InkBridgeGeneralPaperSection: View {
    @State private var prefs = InkBridgePreferencesStore.shared
    @AppStorage(SettingsKey.drawingInput) private var drawingInput: DrawingInput = .initial
    @AppStorage(SettingsKey.leftHanded) private var leftHanded = false
    @AppStorage(SettingsKey.defaultTemplate) private var defaultTemplate: PaperTemplate = .narrowRuled
    @AppStorage(SettingsKey.defaultPageSize) private var defaultPageSize: PageSize = .letter
    @AppStorage(SettingsKey.snapsHighlighter) private var snapsHighlighter = true
    @AppStorage(SettingsKey.scribbleErases) private var scribbleErases = false

    var body: some View {
        InkBridgeSettingsCardSection(title: "书写输入与纸张默认项") {
            HStack {
                Text("书写输入方式")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Picker("书写输入方式", selection: $drawingInput) {
                    Text("跟随系统").tag(DrawingInput.system)
                    Text("仅 Apple Pencil").tag(DrawingInput.pencilOnly)
                    Text("笔与手指").tag(DrawingInput.anyInput)
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }
            .padding(14)

            Rectangle().fill(IBColor.line).frame(height: 1)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("直尺刻度基准")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                    Text(prefs.rulerScaleMode.chineseLabel)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                }
                Spacer()
                Picker("直尺刻度基准", selection: $prefs.rulerScaleMode) {
                    ForEach(IBRulerScaleMode.allCases) { mode in
                        Text(mode.shortLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 224)
            }
            .padding(14)

            Rectangle().fill(IBColor.line).frame(height: 1)

            InkBridgeGeneralToggleRow(
                title: "左手书写模式",
                subtitle: "优化侧边面板与防误触排布",
                isOn: $leftHanded
            )

            Rectangle().fill(IBColor.line).frame(height: 1)

            InkBridgeGeneralToggleRow(
                title: "荧光笔吸附 PDF 文字行",
                subtitle: "沿 PDF 文本行划过时自动拉直贴合",
                isOn: $snapsHighlighter
            )

            Rectangle().fill(IBColor.line).frame(height: 1)

            InkBridgeGeneralToggleRow(
                title: "涂抹擦除（Scribble to Erase）",
                subtitle: "用笔尖来回涂抹既有笔迹即可快速擦除",
                isOn: $scribbleErases
            )

            Rectangle().fill(IBColor.line).frame(height: 1)

            HStack {
                Text("新建纸张默认模板")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Menu {
                    ForEach(PaperFamily.allCases) { family in
                        Section(family.displayName) {
                            ForEach(family.templates) { tpl in
                                Button(tpl.displayName) { defaultTemplate = tpl }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(defaultTemplate.displayName)
                            .font(IBFont.footnote)
                            .foregroundStyle(IBColor.accent)
                        InkBridgeIcon(.chevronDown, size: 12, color: IBColor.accent)
                    }
                }
            }
            .padding(14)

            Rectangle().fill(IBColor.line).frame(height: 1)

            HStack {
                Text("默认纸张尺寸")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Picker("纸张尺寸", selection: $defaultPageSize) {
                    ForEach(PageSize.allCases) { sz in
                        Text(sz.displayName).tag(sz)
                    }
                }
                .pickerStyle(.menu)
                .tint(IBColor.accent)
            }
            .padding(14)
        }
    }
}

private struct InkBridgeGeneralBackupSection: View {
    let onOpenLegacyAdvanced: () -> Void

    var body: some View {
        InkBridgeSettingsCardSection(title: "iCloud 同步与整库备份") {
            Button(action: onOpenLegacyAdvanced) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("打开 iCloud 同步、录音转写与整库备份")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("管理 iCloud 同步状态、整库归档导出与开源组件许可")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    InkBridgeIcon(.chevronRight, size: 14, color: IBColor.textTertiary)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private struct InkBridgeSettingsCardSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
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

private struct InkBridgeGeneralToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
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
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
        }
        .padding(14)
    }
}


// MARK: - 运行诊断与日志设置页（实时 CPU/GPU/内存遥测 + 有界环形操作日志 + 导出与清空）

private struct InkBridgeDiagnosticsSettingsView: View {
    @State private var metrics: IBHardwareMetricsSnapshot = InkBridgeDiagnosticLogger.shared.currentHardwareMetrics()
    @State private var events: [IBDiagnosticEvent] = InkBridgeDiagnosticLogger.shared.recentEvents(limit: 120)
    @State private var diskBytesUsed: Int = InkBridgeDiagnosticLogger.shared.totalDiskBytesUsed
    @State private var selectedCategory: IBDiagnosticCategory? = nil
    @State private var exportedFileURL: URL?
    @State private var showShareSheet = false
    @State private var showClearConfirm = false
    @State private var statusBanner: String?

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        return fmt
    }()

    private var filteredEvents: [IBDiagnosticEvent] {
        guard let selectedCategory else { return events }
        return events.filter { $0.category == selectedCategory }
    }

    private var diskUsageRatio: Double {
        let limit = Double(max(1, InkBridgeDiagnosticLogger.maxTotalDiskBytes))
        return min(max(Double(diskBytesUsed) / limit, 0), 1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hardwareMetricsSection
                storageAndActionsSection
                recentLogsSection
            }
            .padding(20)
        }
        .background(IBColor.surfaceSunken)
        .task {
            refreshSnapshot()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                refreshSnapshot()
            }
        }
        .confirmationDialog("确认清空全部本地诊断日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空日志", role: .destructive) {
                InkBridgeDiagnosticLogger.shared.clearAllLogs()
                refreshSnapshot()
                statusBanner = "已清空全部本地诊断日志与卡顿计数"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该操作仅清除诊断日志文件，不会影响任何笔记或课件内容。")
        }
        .sheet(isPresented: $showShareSheet) {
            if let exportedFileURL {
                IBDiagnosticsShareSheet(items: [exportedFileURL])
            }
        }
    }

    private var hardwareMetricsSection: some View {
        InkBridgeSettingsCardSection(title: "实时硬件与渲染状态（每 2 秒采样）") {
            HStack(spacing: 0) {
                metricCell(
                    label: "CPU 占用",
                    value: String(format: "%.1f%%", metrics.cpuUsagePercent),
                    footnote: "应用进程累计",
                    tint: metrics.cpuUsagePercent > 80 ? IBColor.warning : IBColor.textPrimary
                )
                Rectangle().fill(IBColor.line).frame(width: 1)
                metricCell(
                    label: "内存占用",
                    value: String(format: "%.0f MB", metrics.memoryUsedMB),
                    footnote: String(format: "总计 %.1f GB", metrics.memoryTotalMB / 1024.0),
                    tint: IBColor.textPrimary
                )
                Rectangle().fill(IBColor.line).frame(width: 1)
                metricCell(
                    label: "GPU 显存",
                    value: String(format: "%.1f MB", metrics.gpuAllocatedMB),
                    footnote: "Metal 当前分配",
                    tint: IBColor.textPrimary
                )
                Rectangle().fill(IBColor.line).frame(width: 1)
                metricCell(
                    label: "热状态 / 卡顿",
                    value: metrics.thermalState,
                    footnote: "卡顿 \(metrics.hitchCount) 次",
                    tint: thermalTint(level: metrics.thermalLevel)
                )
            }
            .frame(height: 82)
        }
    }

    private var storageAndActionsSection: some View {
        InkBridgeSettingsCardSection(title: "本地环形日志配额与操作") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地日志占用")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("单机本地有界循环写入，上限 6.0 MB，超出自动覆盖最早分段")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Text("\(formatBytes(diskBytesUsed)) / 6.0 MB")
                        .font(IBFont.mono(12.5, weight: .semibold))
                        .foregroundStyle(IBColor.textSecondary)
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(IBColor.surfaceSunken)
                        Capsule()
                            .fill(diskUsageRatio > 0.85 ? IBColor.warning : IBColor.accent)
                            .frame(width: max(4, proxy.size.width * diskUsageRatio))
                    }
                }
                .frame(height: 6)

                HStack(spacing: 10) {
                    Button {
                        exportLogs()
                    } label: {
                        HStack(spacing: 6) {
                            InkBridgeIcon(.share, size: 14, color: IBColor.onAccent)
                            Text("导出诊断日志")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.onAccent)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)

                    Button {
                        refreshSnapshot()
                        statusBanner = "已刷新实时硬件快照与最近操作日志"
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(.rotateReset, size: 13.5, color: IBColor.textPrimary)
                            Text("刷新")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textPrimary)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.surfaceSunken))
                        .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        showClearConfirm = true
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(.trash, size: 13.5, color: IBColor.danger)
                            Text("清空日志")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.danger)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.dangerSoft))
                    }
                    .buttonStyle(.plain)
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.accent)
                }
            }
            .padding(14)
        }
    }

    private var recentLogsSection: some View {
        InkBridgeSettingsCardSection(title: "最近运行与操作日志（共 \(filteredEvents.count) 条）") {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        categoryChip(title: "全部", category: nil)
                        ForEach(IBDiagnosticCategory.allCases, id: \.rawValue) { cat in
                            categoryChip(title: cat.displayTitle, category: cat)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                Rectangle().fill(IBColor.line).frame(height: 1)

                if filteredEvents.isEmpty {
                    Text("当前筛选条件下暂无诊断日志记录")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredEvents.prefix(80).enumerated()), id: \.element.id) { idx, event in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(Self.timeFormatter.string(from: event.timestamp))
                                        .font(IBFont.mono(11))
                                        .foregroundStyle(IBColor.textTertiary)
                                    Text(event.category.displayTitle)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(categoryColor(event.category))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(categoryColor(event.category).opacity(0.12)))
                                    Text(event.action)
                                        .font(IBFont.footnoteSemibold)
                                        .foregroundStyle(IBColor.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                }

                                if !event.detail.isEmpty {
                                    Text(event.detail)
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                if let hw = event.hardware {
                                    Text(String(
                                        format: "CPU %.1f%% · 内存 %.0f MB · GPU %.1f MB · %@",
                                        hw.cpuUsagePercent, hw.memoryUsedMB, hw.gpuAllocatedMB, hw.thermalState
                                    ))
                                    .font(IBFont.mono(10.5))
                                    .foregroundStyle(IBColor.textTertiary)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)

                            if idx < min(filteredEvents.count, 80) - 1 {
                                Rectangle().fill(IBColor.line).frame(height: 1)
                            }
                        }
                    }
                }
            }
        }
    }

    private func metricCell(label: String, value: String, footnote: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textTertiary)
            Text(value)
                .font(IBFont.mono(16, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(footnote)
                .font(.system(size: 10.5))
                .foregroundStyle(IBColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func categoryChip(title: String, category: IBDiagnosticCategory?) -> some View {
        let isSelected = selectedCategory == category
        return Button {
            selectedCategory = category
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(isSelected ? IBColor.accentSoft : IBColor.surfaceSunken))
        }
        .buttonStyle(.plain)
    }

    private func thermalTint(level: Int) -> Color {
        switch level {
        case 0: return IBColor.success
        case 1: return IBColor.warning
        default: return IBColor.danger
        }
    }

    private func categoryColor(_ category: IBDiagnosticCategory) -> Color {
        switch category {
        case .error: return IBColor.danger
        case .performance: return IBColor.warning
        case .teaching, .authoring: return IBColor.aiCyan
        case .lan, .export: return IBColor.success
        default: return IBColor.accent
        }
    }

    private func refreshSnapshot() {
        metrics = InkBridgeDiagnosticLogger.shared.currentHardwareMetrics()
        events = InkBridgeDiagnosticLogger.shared.recentEvents(limit: 120)
        diskBytesUsed = InkBridgeDiagnosticLogger.shared.totalDiskBytesUsed
    }

    private func exportLogs() {
        let data = InkBridgeDiagnosticLogger.shared.exportLogsArchiveData()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let filename = "inkbridge-diagnostics-\(fmt.string(from: Date())).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            exportedFileURL = url
            showShareSheet = true
            statusBanner = "已生成诊断日志归档（\(formatBytes(data.count))）"
        } catch {
            statusBanner = "导出诊断日志失败：\(error.localizedDescription)"
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.2f MB", Double(bytes) / 1_048_576.0)
        }
        if bytes >= 1_024 {
            return String(format: "%.1f KB", Double(bytes) / 1_024.0)
        }
        return "\(bytes) B"
    }
}

private struct IBDiagnosticsShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
