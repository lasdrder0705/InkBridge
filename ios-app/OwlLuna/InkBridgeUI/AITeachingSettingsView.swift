import AVFoundation
import InkBridgeKit
import Speech
import SwiftUI

// MARK: - AITeachingSettingsView（克制分组表单：AI 讲题设置页）

/// 墨页 AI 讲题独立设置视图：
/// - 严格沿用 `IBColor` / `IBFont` / `IBRadius` 与无堆叠分组列表风格，零 emoji、零装饰废话；
/// - 涵盖核心开关与模型摘要、授课风格与布局、语音与同步朗读（动态枚举端侧中文音色 + 真实试听）、
///   连续语音与打断（实时探测中文离线识别支持）、外接学生屏与数据隐私边界。
struct AITeachingSettingsView: View {
    @Bindable var store: UnifiedAIServiceStore
    var onNavigateToModelSettings: (() -> Void)?
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    @State private var viewportWidth: CGFloat = 560
    @State private var installedLocalVoices: [LocalSpeechVoiceDescriptor] = []
    @State private var localVoiceModelStore = LocalVoiceModelStore.shared
    @State private var supportsOnDeviceZhCN: Bool = false
    @State private var auditionEngine = LessonAudioPlaybackEngine()
    @State private var isAuditionSynthesizing = false
    @State private var isAuditionPlaying = false
    @State private var auditionCaption: (text: String, isError: Bool)?
    @State private var auditionTask: Task<Void, Never>?
    @State private var auditionSessionID = UUID()

    private var isNarrowLayout: Bool { viewportWidth < 460 }

    private static let auditionSampleText = "先看这两条边，连接 AB，再观察三角形 ABC 中 f(x) 等于 2x 加 3。"

    init(
        store: UnifiedAIServiceStore = .shared,
        onNavigateToModelSettings: (() -> Void)? = nil,
        onNavigateToLocalVoiceSettings: (() -> Void)? = nil
    ) {
        self.store = store
        self.onNavigateToModelSettings = onNavigateToModelSettings
        self.onNavigateToLocalVoiceSettings = onNavigateToLocalVoiceSettings
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                coreSwitchesSection
                teachingStyleAndLayoutSection
                speechAndSyncSection
                continuousVoiceAndBargeInSection
                externalDisplayAndPrivacySection
            }
            .padding(.horizontal, isNarrowLayout ? 14 : 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IBColor.surfaceSunken)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0, abs(width - viewportWidth) > 1 {
                viewportWidth = width
            }
        }
        .onAppear {
            RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
            localVoiceModelStore.refreshStatuses()
            refreshLocalCapabilities()
            bindAuditionEngineCallbacks()
        }
        .onDisappear {
            stopAudition()
        }
    }

    // MARK: - 1. 核心开关与模型摘要

    private var coreSwitchesSection: some View {
        let binding = store.bindings.teaching
        let resolvedProfile = store.resolvedTeachingProfile()
        let resolvedModel = store.resolvedTeachingModel()
        let isReady: Bool = {
            guard let resolvedProfile else { return false }
            return store.hasAPIKey(for: resolvedProfile.id) || resolvedProfile.auth == .none
        }()

        return settingsSection(title: "核心开关与模型") {
            toggleRow(
                title: "启用 AI 讲题模式",
                subtitle: "开启后可在工具栏、套索与结果卡进入实时边讲边画；关闭后完全回到既有助手行为",
                isOn: Binding(
                    get: { store.bindings.teaching.isEnabled },
                    set: { value in store.updateTeachingBinding { $0.isEnabled = value } }
                )
            )

            rowDivider

            toggleRow(
                title: "启用动态二维几何图卡",
                subtitle: "由本地离线 JSXGraph 1.14.4 驱动，支持手指拖点与关系联动；关闭后自动回退为静态图",
                isOn: Binding(
                    get: { store.bindings.teaching.isDynamicGeometryEnabled },
                    set: { value in store.updateTeachingBinding { $0.isDynamicGeometryEnabled = value } }
                )
            )
            .opacity(binding.isEnabled ? 1.0 : 0.48)

            rowDivider

            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                onNavigateToModelSettings?()
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("当前讲题模型")
                                .font(IBFont.footnote)
                                .fontWeight(.medium)
                                .foregroundStyle(IBColor.textPrimary)
                            Text(binding.followMode.displayName)
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.accent)
                                .padding(.horizontal, 6)
                                .frame(height: 18)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                                        .fill(IBColor.accentSoft)
                                )
                        }

                        if let resolvedProfile {
                            let providerTitle = AIProfileDisplayFormatter.displayName(for: resolvedProfile, in: store.profiles)
                            HStack(spacing: 6) {
                                statusDot(isReady: isReady)
                                Text("\(providerTitle) · \(resolvedModel)")
                                    .font(IBFont.mono(11.5))
                                    .foregroundStyle(isReady ? IBColor.textSecondary : IBColor.warning)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        } else {
                            Text("尚未配置服务商，点击前往「AI 助手」配置")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.warning)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Text("去配置")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.accent)
                    InkBridgeIcon(.chevronRight, size: 13, color: IBColor.textTertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 2. 授课风格与布局

    private var teachingStyleAndLayoutSection: some View {
        let enabled = store.bindings.teaching.isEnabled
        let thinkingProfile = store.resolvedTeachingThinkingProfile()
        return settingsSection(title: "授课风格与布局") {
            formRow(label: "默认教学风格") {
                HStack(spacing: 2) {
                    styleSegment("精讲", style: .detailed)
                    styleSegment("仅提示", style: .hintsOnly)
                    styleSegment("错步精讲", style: .errorFocused)
                }
                .padding(2)
                .background(segmentedTrackBackground)
            }

            if thinkingProfile.supportsThinkingControl {
                rowDivider
                teachingThinkingEffortRow(profile: thinkingProfile)
            }

            rowDivider

            formRow(label: "默认学段") {
                HStack(spacing: 2) {
                    gradeLevelSegment("自动", level: .auto)
                    gradeLevelSegment("小学", level: .elementary)
                    gradeLevelSegment("初中", level: .middle)
                    gradeLevelSegment("高中", level: .high)
                }
                .padding(2)
                .background(segmentedTrackBackground)
            }

            rowDivider

            formRow(label: "护眼画布主题") {
                HStack(spacing: 2) {
                    canvasThemeSegment("护眼米黄", theme: .warmIvory)
                    canvasThemeSegment("深黑板", theme: .blackboardDark)
                    canvasThemeSegment("跟随系统", theme: .followSystem)
                }
                .padding(2)
                .background(segmentedTrackBackground)
            }

            rowDivider

            formRow(label: "讲题板布局") {
                HStack(spacing: 2) {
                    layoutSegment("自动适配", mode: .auto)
                    layoutSegment("左右分栏", mode: .sideBySide)
                    layoutSegment("上下堆叠", mode: .stacked)
                }
                .padding(2)
                .background(segmentedTrackBackground)
            }

            rowDivider

            toggleRow(
                title: "取材发送前显示核对条",
                subtitle: "套索、拍题或选图后先预览实际发送区域与识别锚点，确认无误再发给模型",
                isOn: Binding(
                    get: { store.bindings.teaching.confirmMaterialBeforeSend },
                    set: { value in store.updateTeachingBinding { $0.confirmMaterialBeforeSend = value } }
                )
            )

            rowDivider

            toggleRow(
                title: "追问结束后自动回主线",
                subtitle: "关闭时追问讲完先停在「继续原题 / 再问一句」，把节奏交给学生与教师",
                isOn: Binding(
                    get: { store.bindings.teaching.autoContinueAfterBranch },
                    set: { value in store.updateTeachingBinding { $0.autoContinueAfterBranch = value } }
                )
            )
        }
        .opacity(enabled ? 1.0 : 0.48)
    }

    private func teachingThinkingEffortRow(profile: AIModelThinkingProfile) -> some View {
        let current = profile.clamped(store.bindings.teaching.thinkingEffort)
        let levels = profile.recognitionPickerLevels
        let currentLabel = current == .auto ? "自动（极速优先）" : current.displayName
        return VStack(alignment: .leading, spacing: 4) {
            formRow(label: "思考强度") {
                Menu {
                    Section("默认自动启用低延迟快速思考以缩短首字等待") {
                        ForEach(levels) { level in
                            let itemTitle = level == .auto ? "自动（极速优先）" : level.displayName
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                store.updateTeachingBinding { $0.thinkingEffort = level }
                            } label: {
                                if current == level {
                                    Label(itemTitle, systemImage: "checkmark")
                                } else {
                                    Text(itemTitle)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(currentLabel)
                            .font(IBFont.footnote)
                            .foregroundStyle(IBColor.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(inputBoxBackground)
                }
            }
            Text("默认「自动（极速优先）」会自动启用低延迟快速思考（当前模型推荐：\(profile.recommendedRealtimeLevel.displayName)），显著缩短每次讲题的首字等待时间。")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }

    // MARK: - 3. 语音与同步朗读

    private var speechAndSyncSection: some View {
        let binding = store.bindings.teaching
        let allowPaidCloudTTS = store.bindings.realtimeVoice.allowPaidCloudTTS
        let localVoice = store.bindings.localVoice
        let neuTTSReady = localVoice.preferLocalNeuTTS && localVoiceModelStore.isInstalled(.neuTTSMiniCore)

        return settingsSection(title: "语音与同步朗读") {
            compactLocalModelStatusRow(
                isReady: neuTTSReady,
                text: neuTTSReady
                    ? "本地播报引擎：NeuTTS Mini 1 已就绪（24kHz 离线神经人声 + 逐词同步）"
                    : "NeuTTS Mini 1 未下载（前往「设置 → 离线语音」下载 78.5 MB，当前临时回退系统人声）"
            )

            rowDivider

            formRow(label: "默认语速") {
                HStack(spacing: 2) {
                    ForEach(AITeachingRoleBinding.supportedSpeechRates, id: \.self) { rate in
                        speechRateSegment(rate)
                    }
                }
                .padding(2)
                .background(segmentedTrackBackground)
            }

            rowDivider

            VStack(alignment: .leading, spacing: 6) {
                formRow(label: "本地中文音色") {
                    HStack(spacing: 8) {
                        localVoicePickerMenu
                            .frame(minWidth: 0, maxWidth: .infinity)
                        auditionButton
                    }
                }

                if let caption = auditionCaption {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(caption.isError ? IBColor.danger : (isAuditionPlaying ? IBColor.success : IBColor.accent))
                            .frame(width: 6, height: 6)
                        Text(caption.text)
                            .font(IBFont.caption2)
                            .foregroundStyle(caption.isError ? IBColor.danger : IBColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 9)
                } else if !neuTTSReady && !installedLocalVoices.isEmpty && !LocalChineseVoiceSelector.hasHighQualityChineseVoice(in: installedLocalVoices) {
                    Text("推荐前往「设置 → 离线语音」下载 NeuTTS Mini 1 核心语音包（78.5 MB），显著改善英文字母与几何点名朗读。")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 9)
                }
            }

            rowDivider

            toggleRow(
                title: "允许使用付费云端语音合成",
                subtitle: allowPaidCloudTTS
                    ? "已与「实时语音」同步开启（可能按服务商 API 计费）；需要逐词同步落笔时仍优先本机免费词标合成"
                    : "默认关闭（零 API 费用），关闭时绝不发起任何收费云合成（含预热、试听与重试）",
                isOn: Binding(
                    get: { store.bindings.realtimeVoice.allowPaidCloudTTS },
                    set: { value in
                        stopAudition()
                        store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = value }
                    }
                )
            )
        }
        .opacity(binding.isEnabled ? 1.0 : 0.48)
    }

    // MARK: - 4. 连续语音与打断

    private var continuousVoiceAndBargeInSection: some View {
        let binding = store.bindings.teaching
        return settingsSection(title: "连续语音与打断") {
            toggleRow(
                title: "播音期免按键开口打断",
                subtitle: "在支持硬件回声消除的音频路由下，老师讲解中直接开口即可停声停笔并保留首音节；不支持路由自动提供「点按追问」",
                isOn: Binding(
                    get: { store.bindings.teaching.handsFreeBargeInEnabled },
                    set: { value in store.updateTeachingBinding { $0.handsFreeBargeInEnabled = value } }
                )
            )

            rowDivider

            VStack(alignment: .leading, spacing: 4) {
                formRow(label: "打断灵敏度") {
                    HStack(spacing: 10) {
                        Text("较稳")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                        Slider(
                            value: Binding(
                                get: { store.bindings.teaching.bargeInSensitivity },
                                set: { value in store.updateTeachingBinding { $0.bargeInSensitivity = value } }
                            ),
                            in: AITeachingRoleBinding.minBargeInSensitivity...AITeachingRoleBinding.maxBargeInSensitivity,
                            step: 0.05
                        )
                        .tint(IBColor.accent)
                        .disabled(!binding.handsFreeBargeInEnabled)
                        Text("敏捷")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                        Text("\(Int((binding.bargeInSensitivity * 100).rounded()))%")
                            .font(IBFont.caption.monospacedDigit())
                            .foregroundStyle(IBColor.textSecondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
            .opacity(binding.handsFreeBargeInEnabled ? 1.0 : 0.45)

            rowDivider

            VStack(alignment: .leading, spacing: 4) {
                formRow(label: "停顿自动提交") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { store.bindings.teaching.silenceCommitSeconds },
                                set: { value in store.updateTeachingBinding { $0.silenceCommitSeconds = value } }
                            ),
                            in: AITeachingRoleBinding.minSilenceCommitSeconds...AITeachingRoleBinding.maxSilenceCommitSeconds,
                            step: 0.1
                        )
                        .tint(IBColor.accent)

                        Text(String(format: "%.1f s", binding.silenceCommitSeconds))
                            .font(IBFont.caption.monospacedDigit())
                            .foregroundStyle(IBColor.textSecondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                Text("自然停顿达到此时长后自动提交本句；念单个几何字母或数学公式时会自动适度延长防误断。")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            rowDivider

            VStack(alignment: .leading, spacing: 6) {
                toggleRow(
                    title: "仅本机端侧语音识别",
                    subtitle: "开启后严格要求设备端离线转写（优先 SenseVoice-Small），不可用时报错并引导改用键盘，绝不暗中走云端",
                    isOn: Binding(
                        get: { store.bindings.teaching.onDeviceSpeechRecognitionOnly },
                        set: { value in store.updateTeachingBinding { $0.onDeviceSpeechRecognitionOnly = value } }
                    )
                )

                let localVoice = store.bindings.localVoice
                let senseVoiceReady = localVoice.preferLocalSenseVoiceASR
                    && localVoiceModelStore.isInstalled(.senseVoiceSmallInt8)
                let statusReady = senseVoiceReady || supportsOnDeviceZhCN
                let statusText: String = {
                    if senseVoiceReady {
                        return "离线识别已就绪：SenseVoice-Small + Silero VAD（抗口音中英混排，免系统离线听写包）"
                    }
                    if localVoice.preferLocalSenseVoiceASR {
                        return supportsOnDeviceZhCN
                            ? "SenseVoice-Small 未下载（前往「设置 → 离线语音」下载 228 MB）；当前可临时回退系统 zh-CN 离线听写"
                            : "SenseVoice-Small 未下载（前往「设置 → 离线语音」下载 228 MB），且系统未检测到 zh-CN 离线听写包"
                    }
                    return supportsOnDeviceZhCN
                        ? "设备状态：已就绪（当前设备支持系统 zh-CN 端侧离线语音识别）"
                        : "设备状态：未检测到可用的 zh-CN 离线语音识别模型（开启后将引导改用键盘输入）"
                }()

                compactLocalModelStatusRow(
                    isReady: statusReady,
                    text: statusText,
                    verticalPadding: 4
                )
                .padding(.bottom, 6)
            }
        }
        .opacity(binding.isEnabled ? 1.0 : 0.48)
    }

    // MARK: - 5. 外屏与数据隐私

    private var externalDisplayAndPrivacySection: some View {
        settingsSection(title: "外屏与数据隐私") {
            toggleRow(
                title: "外接学生屏显示公开字幕",
                subtitle: "学生屏仅展示已公开板书、图元、笔尖与字幕；始终严格隔离教师提问框、历史记录与未讲答案",
                isOn: Binding(
                    get: { store.bindings.teaching.showSubtitlesOnExternalDisplay },
                    set: { value in store.updateTeachingBinding { $0.showSubtitlesOnExternalDisplay = value } }
                )
            )

            rowDivider

            VStack(alignment: .leading, spacing: 6) {
                Text("数据边界说明")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)

                Text("• 讲题请求仅在您确认后，将本次题框/选图与当前已公开板书发送至您自行配置的 AI 服务商端点；未选中的其他页面、课堂录音与私密草稿不会上传。")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("• 端侧朗读合成与离线二维几何求值均在 iPad 本机运行；API 密钥仅加密保存于系统钥匙串，不会写入笔记、历史或导出文件。")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func compactLocalModelStatusRow(
        isReady: Bool,
        text: String,
        verticalPadding: CGFloat = 10
    ) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isReady ? IBColor.success : IBColor.warning)
                .frame(width: 6, height: 6)
            Text(text)
                .font(IBFont.caption2)
                .foregroundStyle(isReady ? IBColor.textSecondary : IBColor.warning)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let onNavigateToLocalVoiceSettings {
                Button("管理") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onNavigateToLocalVoiceSettings()
                }
                .font(IBFont.caption2)
                .fontWeight(.medium)
                .foregroundStyle(IBColor.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, verticalPadding)
    }

    // MARK: - 本地音色选择器与试听

    private var localVoicePickerMenu: some View {
        let selectedID = store.bindings.teaching.preferredLocalVoiceID
        let localVoice = store.bindings.localVoice
        let neuReady = localVoice.preferLocalNeuTTS && localVoiceModelStore.isInstalled(.neuTTSMiniCore)
        let currentTitle: String = {
            if let selectedID, let neuPreset = LocalTTSVoicePreset.preset(id: selectedID) {
                return neuPreset.title
            }
            if let selectedID,
               let matched = installedLocalVoices.first(where: { $0.identifier == selectedID }) {
                return matched.displayTitle
            }
            if neuReady, let defaultNeu = LocalTTSVoicePreset.preset(id: localVoice.preferredNeuTTSVoiceID) {
                return "自动优选（\(defaultNeu.title)）"
            }
            if let autoBest = installedLocalVoices.first {
                return "自动优选（\(autoBest.displayTitle)）"
            }
            return "自动优选（NeuTTS / 系统人声）"
        }()

        return Menu {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                stopAudition()
                store.updateTeachingBinding { $0.preferredLocalVoiceID = nil }
            } label: {
                if selectedID == nil {
                    Label("自动优选（优先 NeuTTS 离线神经人声）", systemImage: "checkmark")
                } else {
                    Text("自动优选（优先 NeuTTS 离线神经人声）")
                }
            }

            Divider()

            Section(neuReady ? "NeuTTS Mini 1 离线神经人声（已就绪）" : "NeuTTS Mini 1 离线神经人声（需先在离线语音页下载 78.5 MB）") {
                ForEach(LocalTTSVoicePreset.builtInPresets) { preset in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        stopAudition()
                        store.updateTeachingBinding { $0.preferredLocalVoiceID = preset.id }
                        store.updateLocalVoiceBinding { $0.preferredNeuTTSVoiceID = preset.id }
                    } label: {
                        if selectedID?.caseInsensitiveCompare(preset.id) == .orderedSame {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text("\(preset.title) · \(preset.subtitle)")
                        }
                    }
                }
            }

            if !installedLocalVoices.isEmpty {
                Divider()
                Section("本机已安装的系统中文音色（共 \(installedLocalVoices.count) 个）") {
                    ForEach(installedLocalVoices) { voice in
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            stopAudition()
                            store.updateTeachingBinding { $0.preferredLocalVoiceID = voice.identifier }
                        } label: {
                            if selectedID == voice.identifier {
                                Label(voice.displayTitle, systemImage: "checkmark")
                            } else {
                                Text(voice.displayTitle)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentTitle)
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(inputBoxBackground)
        }
    }

    private var auditionButton: some View {
        let active = isAuditionSynthesizing || isAuditionPlaying
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if active {
                stopAudition()
            } else {
                startAudition()
            }
        } label: {
            HStack(spacing: 5) {
                if isAuditionSynthesizing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    TeachingAuditionGlyph(isStop: isAuditionPlaying)
                        .fill(active ? IBColor.danger : IBColor.accent)
                        .frame(width: 8, height: 8)
                }
                Text(active ? "停止" : "试听")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(active ? IBColor.danger : IBColor.accent)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(active ? IBColor.dangerSoft : IBColor.accentSoft)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func bindAuditionEngineCallbacks() {
        auditionEngine.allowPaidCloudTTS = false
        auditionEngine.managesAudioSession = true
        auditionEngine.onClipCompleted = { _, _ in
            isAuditionSynthesizing = false
            isAuditionPlaying = false
        }
        auditionEngine.onInterrupted = { reason in
            isAuditionSynthesizing = false
            isAuditionPlaying = false
            auditionCaption = (reason, true)
        }
    }

    private func startAudition() {
        stopAudition()
        let binding = store.bindings.teaching
        let rate = binding.speechRate
        let voiceID = binding.preferredLocalVoiceID
        let sessionID = auditionSessionID

        auditionEngine.allowPaidCloudTTS = false
        auditionEngine.setSoundEnabled(true)
        auditionEngine.setPlaybackRate(rate)
        isAuditionSynthesizing = true
        isAuditionPlaying = false
        auditionCaption = ("正在使用本地免费音色合成试听…", false)

        auditionTask = Task { @MainActor in
            let clip = await auditionEngine.prepareClip(
                originalText: Self.auditionSampleText,
                preferredVoiceID: voiceID,
                language: "zh-CN",
                sessionID: sessionID,
                epoch: 1
            )
            guard !Task.isCancelled else { return }
            isAuditionSynthesizing = false

            if let downloadNotice = clip.requiresLocalModelDownloadNotice {
                isAuditionPlaying = false
                auditionCaption = (downloadNotice, true)
                return
            }

            let qualityLabel: String
            switch clip.timingQuality {
            case .marked: qualityLabel = clip.usedLocalNeuTTS ? "NeuTTS 离线 24kHz · \(clip.wordMarks.count) 词标" : "同次合成词标 · \(clip.wordMarks.count) 词"
            case .phrase: qualityLabel = clip.usedLocalNeuTTS ? "NeuTTS 离线 24kHz" : "句级时间点"
            case .estimated: qualityLabel = "本地朗读（无词标估算模式）"
            case .silent: qualityLabel = "端侧语音不可用（静音时钟）"
            }

            do {
                isAuditionPlaying = true
                auditionCaption = ("\(clip.voiceDisplayTitle) · \(formatRate(rate)) · \(qualityLabel)", false)
                try await auditionEngine.play(clip: clip)
            } catch {
                isAuditionPlaying = false
                auditionCaption = (error.localizedDescription, true)
            }
        }
    }

    private func stopAudition() {
        auditionTask?.cancel()
        auditionTask = nil
        auditionEngine.stop(releaseSession: true)
        isAuditionSynthesizing = false
        isAuditionPlaying = false
    }

    private func refreshLocalCapabilities() {
        installedLocalVoices = LocalChineseVoiceSelector.installedChineseVoices()
        supportsOnDeviceZhCN = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?.supportsOnDeviceRecognition ?? false
    }

    // MARK: - 分段控件与通用表单构建器

    private func styleSegment(_ title: String, style: AITeachingDefaultStyle) -> some View {
        let selected = store.bindings.teaching.defaultStyle == style
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.updateTeachingBinding { $0.defaultStyle = style }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(selected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(selected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func layoutSegment(_ title: String, mode: AITeachingBoardLayoutMode) -> some View {
        let selected = store.bindings.teaching.defaultBoardLayout == mode
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.updateTeachingBinding { $0.defaultBoardLayout = mode }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(selected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(selected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func gradeLevelSegment(_ title: String, level: AITeachingGradeLevel) -> some View {
        let selected = store.bindings.teaching.defaultGradeLevel == level
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.updateTeachingBinding { $0.defaultGradeLevel = level }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(selected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(selected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func canvasThemeSegment(_ title: String, theme: AITeachingCanvasTheme) -> some View {
        let selected = store.bindings.teaching.canvasTheme == theme
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.updateTeachingBinding { $0.canvasTheme = theme }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(selected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(selected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func speechRateSegment(_ rate: Double) -> some View {
        let selected = abs(store.bindings.teaching.speechRate - rate) < 0.01
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            store.updateTeachingBinding { $0.speechRate = rate }
            auditionEngine.setPlaybackRate(rate)
        } label: {
            Text(formatRate(rate))
                .font(IBFont.caption.monospacedDigit())
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(selected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(selected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func formatRate(_ rate: Double) -> String {
        if abs(rate - 1.25) < 0.01 { return "1.25x" }
        return String(format: "%.1fx", rate)
    }

    private func settingsSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(subtitle)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func formRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        if isNarrowLayout {
            VStack(alignment: .leading, spacing: 8) {
                Text(label)
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        } else {
            HStack(alignment: .center, spacing: 12) {
                Text(label)
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                    .frame(width: 96, alignment: .leading)
                content()
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 46)
        }
    }

    private var segmentedTrackBackground: some View {
        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
    }

    private var inputBoxBackground: some View {
        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
    }

    private var rowDivider: some View {
        Rectangle().fill(IBColor.line).frame(height: 1)
    }

    @ViewBuilder
    private func statusDot(isReady: Bool) -> some View {
        if isReady {
            Circle()
                .fill(IBColor.success)
                .frame(width: 6, height: 6)
        } else {
            Circle()
                .stroke(IBColor.warning, lineWidth: 1.4)
                .frame(width: 6, height: 6)
        }
    }
}

/// 试听按钮极简矢量播放三角 / 停止方块（零 emoji）。
private struct TeachingAuditionGlyph: Shape {
    let isStop: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if isStop {
            path.addRoundedRect(in: rect.insetBy(dx: 0.5, dy: 0.5), cornerSize: CGSize(width: 1.5, height: 1.5))
        } else {
            path.move(to: CGPoint(x: rect.minX + 1, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
