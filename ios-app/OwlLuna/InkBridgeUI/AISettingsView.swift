import SwiftUI
import InkBridgeKit

// MARK: - AISettingsView（克制分栏式 AI 配置界面：模型 / 服务商 / 偏好）

/// 墨页统一 AI 设置视图：
/// - 顶栏固定三段切换（模型 / 服务商 / 偏好），零卡片堆叠、零内部术语外泄；
/// - 「模型」：笔记识别、AI 开发、视觉复检、实时语音统一双层四行，模型名称原样直出，组合下拉选模型；
/// - 「服务商」：极简列表（整行点击编辑 + 行尾「⋯」执行测试/拉取/删除），顶栏单一「+ 添加」菜单；
/// - 「偏好」：笔记识别触发与风格、实时语音行为选项、可折叠系统提示词。
struct AISettingsView: View {
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var prefs: InkBridgePreferencesStore
    @Bindable var store: UnifiedAIServiceStore
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    private enum SectionTab: String, CaseIterable, Identifiable {
        case models
        case providers
        case preferences

        var id: String { rawValue }

        var title: String {
            switch self {
            case .models: return "模型"
            case .providers: return "服务商"
            case .preferences: return "偏好"
            }
        }
    }

    private enum RoleFocusField: Hashable {
        case recognition
        case authoring
        case critic
        case realtimeVoice
        case teaching
    }

    @State private var selectedTab: SectionTab = .models
    @State private var showVoiceParamsPopover = false
    @State private var editorDraft: UnifiedProfileEditorDraft?
    @State private var pendingDeletion: AIServiceProfile?
    @State private var testingProfileIDs: Set<UUID> = []
    @State private var testResults: [UUID: AIConnectionTestResult] = [:]
    @State private var discoveringProfileIDs: Set<UUID> = []
    @State private var discoveryBanner: (profileID: UUID, message: String, isError: Bool)?
    @State private var discoveredPickerProfileID: UUID?
    @State private var discoveredModels: [AIDiscoveredModel] = []
    @State private var modelFilterText = ""
    @State private var statusBannerError: String?
    @State private var promptExpanded = false
    @State private var recognitionModelDraft = ""
    @State private var authoringModelDraft = ""
    @State private var criticModelDraft = ""
    @State private var realtimeVoiceModelDraft = ""
    @State private var teachingModelDraft = ""
    @State private var activeTasks: [UUID: Task<Void, Never>] = [:]
    @State private var viewportWidth: CGFloat = 560
    @State private var auditionPlayer = RealtimeVoiceAuditionPlayer()
    @State private var isAuditionLoading = false
    @State private var isAuditionPlaying = false
    @State private var auditionStatus: RealtimeVoiceAuditionPlayer.AuditionStatus?
    @State private var installedLocalVoices: [LocalSpeechVoiceDescriptor] = []
    @State private var localVoiceModelStore = LocalVoiceModelStore.shared
    @FocusState private var focusedRoleField: RoleFocusField?

    private var isNarrowLayout: Bool { viewportWidth < 460 }
    private let visionClient = AIVisionClient()

    init(
        coordinator: AIInkCaptureCoordinator = .shared,
        prefs: InkBridgePreferencesStore = .shared,
        store: UnifiedAIServiceStore = .shared,
        onNavigateToLocalVoiceSettings: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.prefs = prefs
        self.store = store
        self.onNavigateToLocalVoiceSettings = onNavigateToLocalVoiceSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            stickyTopTabBar
            Rectangle()
                .fill(IBColor.lineHairline)
                .frame(height: 0.5)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    alertBanners
                    switch selectedTab {
                    case .models:
                        modelsTabContent
                    case .providers:
                        providersTabContent
                    case .preferences:
                        preferencesTabContent
                    }
                }
                .padding(.horizontal, isNarrowLayout ? 14 : 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0, abs(width - viewportWidth) > 1 {
                viewportWidth = width
            }
        }
        .background(IBColor.surfaceSunken)
        .onAppear {
            _ = UnifiedAIAuthoringBridge.shared.runMigrationIfNeeded()
            RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
            localVoiceModelStore.refreshStatuses()
            syncRoleModelDraftsFromStore()
            refreshInstalledLocalVoices()
            auditionPlayer.onStateChanged = { loading, playing, status in
                isAuditionLoading = loading
                isAuditionPlaying = playing
                if let status {
                    auditionStatus = status
                }
            }
        }
        .onDisappear {
            commitAllRoleModelDrafts()
            cancelAllTransientTasks()
            auditionPlayer.stop(notify: false)
            isAuditionLoading = false
            isAuditionPlaying = false
        }
        .onChange(of: selectedTab) { _, _ in
            focusedRoleField = nil
            commitAllRoleModelDrafts()
        }
        .onChange(of: focusedRoleField) { previous, _ in
            guard let previous else { return }
            commitRoleModelDraft(for: previous)
        }
        .onChange(of: store.bindings) { _, _ in
            syncRoleModelDraftsFromStore()
        }
        .onChange(of: store.profiles) { _, _ in
            syncRoleModelDraftsFromStore()
        }
        .sheet(item: $editorDraft) { draft in
            UnifiedServiceProfileEditorSheet(
                store: store,
                client: visionClient,
                draft: draft
            )
            .presentationSizing(.form)
        }
        .alert(
            "删除服务商？",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { target in
            Button("删除", role: .destructive) { deleteProfile(target) }
            Button("取消", role: .cancel) {}
        } message: { target in
            let name = AIProfileDisplayFormatter.displayName(for: target, in: store.profiles)
            Text("将移除「\(name)」及其本地钥匙串密钥；已绑定该服务商的功能会自动切至其他可用服务商。")
        }
    }

    // MARK: - 顶栏粘性分段控制器 + 上下文轻动作

    private var stickyTopTabBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(SectionTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        guard selectedTab != tab else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(IBMotion.easeFast) {
                            selectedTab = tab
                        }
                    } label: {
                        Text(tab.title)
                            .font(IBFont.caption)
                            .fontWeight(isSelected ? .semibold : .medium)
                            .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, isNarrowLayout ? 10 : 14)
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
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 8)

            switch selectedTab {
            case .models:
                if !store.isRecognitionSharingAuthoringProfile && store.profiles.count > 1 {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        store.shareRecognitionAndAuthoringService()
                    } label: {
                        Text("同步识别与开发")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.accent)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                    .fill(IBColor.accentSoft)
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }

            case .providers:
                addProviderMenu

            case .preferences:
                EmptyView()
            }
        }
        .padding(.horizontal, isNarrowLayout ? 14 : 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
    }

    private var addProviderMenu: some View {
        Menu {
            Button {
                editorDraft = UnifiedProfileEditorDraft.blank()
            } label: {
                Text("自定义服务商…")
            }

            Divider()

            let categories = ["常用服务", "国内服务", "更多服务", "本地服务"]
            ForEach(categories, id: \.self) { category in
                Section(category) {
                    ForEach(AIServicePresetTemplate.catalog.filter { $0.category == category }) { tpl in
                        Button(tpl.name) {
                            editorDraft = UnifiedProfileEditorDraft(template: tpl)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                InkBridgeIcon(.plus, size: 12, color: IBColor.accent)
                Text("添加")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.accent)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .fill(IBColor.accentSoft)
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - 异常横幅（常态严格 0pt 占位）

    @ViewBuilder
    private var alertBanners: some View {
        AIRecognitionRecoveryView(coordinator: coordinator)
            .frame(maxWidth: .infinity, alignment: .leading)

        if let warning = store.lastMigrationWarning {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(IBColor.warning)
                    .frame(width: 7, height: 7)
                Text(warning)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button("重试") {
                    _ = UnifiedAIAuthoringBridge.shared.runMigrationIfNeeded()
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.accent)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous).fill(IBColor.accentSoft))
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(IBColor.warningSoft)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }

        if let error = statusBannerError {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.close, size: 13, color: IBColor.danger)
                Text(error)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button("关闭") { statusBannerError = nil }
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textSecondary)
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(IBColor.dangerSoft)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
    }

    // MARK: - 分段 1：「模型」（5 行统一节奏卡片）

    private var modelsTabContent: some View {
        VStack(spacing: 0) {
            recognitionRoleRow
            rowDivider
            authoringRoleRow
            rowDivider
            criticRoleRow
            rowDivider
            realtimeVoiceRoleRow
            rowDivider
            teachingRoleRow
        }
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.lineHairline, lineWidth: 1)
        )
    }

    private var recognitionRoleRow: some View {
        let boundProfile = store.resolvedRecognitionProfile()
        let models = candidateModels(for: boundProfile)
        let enabled = store.bindings.recognition.isEnabled
        let liveModel = recognitionModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = liveModel.isEmpty ? store.resolvedRecognitionModel() : liveModel
        let thinkingProfile: AIModelThinkingProfile = {
            guard let boundProfile else {
                return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
            }
            return AIModelThinkingCapabilities.resolve(
                provider: boundProfile.provider,
                baseURL: boundProfile.baseURL,
                model: effectiveModel
            )
        }()

        return roleRowContainer(
            icon: .aiSpark,
            iconColor: IBColor.aiCyan,
            title: "笔记识别",
            trailing: {
                HStack(spacing: 8) {
                    if thinkingProfile.supportsThinkingControl {
                        recognitionThinkingMenu(profile: thinkingProfile)
                    }
                    Toggle(
                        "启用笔记识别",
                        isOn: Binding(
                            get: { store.bindings.recognition.isEnabled },
                            set: { value in
                                store.updateRecognitionBinding { $0.isEnabled = value }
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.82)
                    .fixedSize()
                }
            },
            picker: {
                providerPickerMenu(
                    selectedID: boundProfile?.id,
                    nilTitle: nil,
                    placeholder: "选择服务商"
                ) { pickedID in
                    store.updateRecognitionBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                }
            },
            modelField: {
                combinedModelField(
                    text: $recognitionModelDraft,
                    focusTag: .recognition,
                    placeholder: boundProfile?.defaultModel ?? "模型名称",
                    suggestions: models,
                    onCommit: { commitRecognitionModel($0) }
                )
            },
            warningText: (boundProfile != nil && boundProfile?.provider.supportsNoteVision == false)
                ? "当前服务商协议不支持手写识别"
                : nil,
            dimmed: !enabled
        )
    }

    private var authoringRoleRow: some View {
        let boundProfile = store.resolvedAuthoringProfile()
        let models = candidateModels(for: boundProfile)

        return roleRowContainer(
            icon: .note,
            iconColor: IBColor.accent,
            title: "AI 开发",
            trailing: { EmptyView() },
            picker: {
                providerPickerMenu(
                    selectedID: boundProfile?.id,
                    nilTitle: nil,
                    placeholder: "选择服务商"
                ) { pickedID in
                    store.updateAuthoringBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                }
            },
            modelField: {
                combinedModelField(
                    text: $authoringModelDraft,
                    focusTag: .authoring,
                    placeholder: boundProfile?.defaultModel ?? "模型名称",
                    suggestions: models,
                    onCommit: { commitAuthoringModel($0) }
                )
            }
        )
    }

    private var criticRoleRow: some View {
        let effectiveProfile = store.resolvedCriticProfile() ?? store.resolvedAuthoringProfile()
        let inheritedModel = store.resolvedAuthoringModel()
        let models = candidateModels(for: effectiveProfile)

        return roleRowContainer(
            icon: .search,
            iconColor: IBColor.textSecondary,
            title: "视觉复检",
            trailing: { EmptyView() },
            picker: {
                providerPickerMenu(
                    selectedID: store.bindings.critic.profileID,
                    nilTitle: "跟随 AI 开发",
                    placeholder: "跟随 AI 开发"
                ) { pickedID in
                    store.updateCriticBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                }
            },
            modelField: {
                combinedModelField(
                    text: $criticModelDraft,
                    focusTag: .critic,
                    placeholder: inheritedModel.isEmpty ? "模型名称" : inheritedModel,
                    suggestions: models,
                    onCommit: { commitCriticModel($0) }
                )
            }
        )
    }

    private var realtimeVoiceRoleRow: some View {
        let binding = store.bindings.realtimeVoice
        let boundProfile = store.resolvedRealtimeVoiceProfile()
        let resolvedModel = store.resolvedRealtimeVoiceModel(for: boundProfile)
        let suggestions = realtimeCandidateModels(for: boundProfile)

        return roleRowContainer(
            icon: .chat,
            iconColor: IBColor.aiCyan,
            title: "实时语音",
            trailing: {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    showVoiceParamsPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        InkBridgeIcon(.settings, size: 12, color: IBColor.textSecondary)
                        Text("参数")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                            .stroke(IBColor.line, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showVoiceParamsPopover, arrowEdge: .top) {
                    voiceParametersPopover
                }
            },
            picker: {
                providerPickerMenu(
                    selectedID: binding.profileID,
                    nilTitle: "自动",
                    placeholder: "自动"
                ) { pickedID in
                    store.updateRealtimeVoiceBinding { item in
                        item.profileID = pickedID
                        item.modelOverride = nil
                    }
                }
            },
            modelField: {
                combinedModelField(
                    text: $realtimeVoiceModelDraft,
                    focusTag: .realtimeVoice,
                    placeholder: resolvedModel.isEmpty ? "模型名称" : resolvedModel,
                    suggestions: suggestions,
                    onCommit: { commitRealtimeVoiceModel($0) }
                )
            }
        )
    }

    private var teachingRoleRow: some View {
        let binding = store.bindings.teaching
        let resolvedProfile = store.resolvedTeachingProfile()
        let resolvedModel = store.resolvedTeachingModel()
        let suggestions = candidateModels(for: resolvedProfile)
        let liveModel: String = {
            if binding.followMode == .custom {
                let draft = teachingModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !draft.isEmpty { return draft }
            }
            return resolvedModel
        }()
        let thinkingProfile: AIModelThinkingProfile = {
            guard let resolvedProfile else {
                return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
            }
            return AIModelThinkingCapabilities.resolve(
                provider: resolvedProfile.provider,
                baseURL: resolvedProfile.baseURL,
                model: liveModel
            )
        }()
        let customWarning: String? = {
            guard binding.followMode == .custom,
                  let resolvedProfile,
                  !resolvedProfile.provider.supportsNoteVision else {
                return nil
            }
            return "当前自定义服务商协议不支持读图，纯文字问答仍可用"
        }()

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.aiTutor, size: 15, color: IBColor.aiCyan)
                Text("AI 讲题")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if thinkingProfile.supportsThinkingControl {
                        teachingThinkingMenu(profile: thinkingProfile)
                    }
                    teachingProtocolMenu(current: binding.protocolPreference)
                    Toggle(
                        "启用 AI 讲题",
                        isOn: Binding(
                            get: { store.bindings.teaching.isEnabled },
                            set: { value in
                                store.updateTeachingBinding { $0.isEnabled = value }
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.82)
                    .fixedSize()
                }
            }
            .frame(minHeight: 24)

            VStack(alignment: .leading, spacing: 8) {
                // 模型来源切换：跟随笔记识别 / 跟随实时语音 / 自定义
                HStack(spacing: 2) {
                    teachingFollowModeSegment("跟随笔记识别", mode: .followRecognition)
                    teachingFollowModeSegment("跟随实时语音", mode: .followRealtimeVoice)
                    teachingFollowModeSegment("自定义", mode: .custom)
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

                if binding.followMode == .custom {
                    if isNarrowLayout {
                        VStack(alignment: .leading, spacing: 8) {
                            providerPickerMenu(
                                selectedID: binding.profileID ?? resolvedProfile?.id,
                                nilTitle: nil,
                                placeholder: "选择服务商"
                            ) { pickedID in
                                store.updateTeachingBinding { item in
                                    item.followMode = .custom
                                    item.profileID = pickedID
                                    item.modelOverride = nil
                                }
                            }
                            .frame(maxWidth: .infinity)

                            combinedModelField(
                                text: $teachingModelDraft,
                                focusTag: .teaching,
                                placeholder: resolvedProfile?.defaultModel ?? "模型名称",
                                suggestions: suggestions,
                                onCommit: { commitTeachingModel($0) }
                            )
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        HStack(spacing: 8) {
                            providerPickerMenu(
                                selectedID: binding.profileID ?? resolvedProfile?.id,
                                nilTitle: nil,
                                placeholder: "选择服务商"
                            ) { pickedID in
                                store.updateTeachingBinding { item in
                                    item.followMode = .custom
                                    item.profileID = pickedID
                                    item.modelOverride = nil
                                }
                            }
                            .frame(minWidth: 156, idealWidth: 188, maxWidth: 214)

                            combinedModelField(
                                text: $teachingModelDraft,
                                focusTag: .teaching,
                                placeholder: resolvedProfile?.defaultModel ?? "模型名称",
                                suggestions: suggestions,
                                onCommit: { commitTeachingModel($0) }
                            )
                            .frame(minWidth: 0, maxWidth: .infinity)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        providerStatusDot(profile: resolvedProfile, isAutoOption: false)
                        if let resolvedProfile {
                            let providerTitle = AIProfileDisplayFormatter.displayName(for: resolvedProfile, in: store.profiles)
                            Text("当前生效 · \(providerTitle)")
                                .font(IBFont.footnote)
                                .foregroundStyle(IBColor.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 8)
                            Text(resolvedModel)
                                .font(IBFont.mono(12))
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("尚未配置可用服务商")
                                .font(IBFont.footnote)
                                .foregroundStyle(IBColor.warning)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(inputBoxBackground)
                }
            }
            .opacity(binding.isEnabled ? 1.0 : 0.45)

            if let customWarning {
                Text(customWarning)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if thinkingProfile.supportsThinkingControl {
                Text("默认「自动（极速优先）」自动启用低延迟快速思考（\(thinkingProfile.recommendedRealtimeLevel.shortDisplayName)），缩短首字等待时间。")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(binding.isEnabled ? 1.0 : 0.45)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func teachingThinkingMenu(profile: AIModelThinkingProfile) -> some View {
        let current = profile.clamped(store.bindings.teaching.thinkingEffort)
        let levels = profile.recognitionPickerLevels
        let pillLabel = current == .auto ? "思考 · 自动" : "思考 · \(current.shortDisplayName)"
        return Menu {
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
            HStack(spacing: 4) {
                Text(pillLabel)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(1)
                InkBridgeIcon(.chevronDown, size: 11, color: IBColor.textTertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func teachingFollowModeSegment(_ title: String, mode: AITeachingModelFollowMode) -> some View {
        let isSelected = store.bindings.teaching.followMode == mode
        return Button {
            guard store.bindings.teaching.followMode != mode else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            focusedRoleField = nil
            store.updateTeachingBinding { item in
                item.followMode = mode
                if mode == .custom {
                    if item.profileID == nil {
                        item.profileID = store.resolvedRecognitionProfile()?.id ?? store.profiles.first?.id
                    }
                } else {
                    item.modelOverride = nil
                }
            }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(isSelected ? IBColor.surfaceRaised : .clear)
                        .ibShadow(isSelected ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
    }

    private func teachingProtocolMenu(current: AITeachingProtocolPreference) -> some View {
        let menuLabel: (AITeachingProtocolPreference) -> String = { pref in
            switch pref {
            case .auto: return "自动"
            case .toolCall: return "工具调用"
            case .jsonlStream: return "流式文本"
            }
        }
        return Menu {
            ForEach(AITeachingProtocolPreference.allCases) { pref in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.updateTeachingBinding { $0.protocolPreference = pref }
                } label: {
                    if current == pref {
                        Label(menuLabel(pref), systemImage: "checkmark")
                    } else {
                        Text(menuLabel(pref))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("协议 · \(menuLabel(current))")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(1)
                InkBridgeIcon(.chevronDown, size: 11, color: IBColor.textTertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func roleRowContainer<Trailing: View, PickerContent: View, FieldContent: View>(
        icon: InkBridgeIconName,
        iconColor: Color,
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder picker: () -> PickerContent,
        @ViewBuilder modelField: () -> FieldContent,
        warningText: String? = nil,
        dimmed: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(icon, size: 15, color: iconColor)
                Text(title)
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                trailing()
            }
            .frame(minHeight: 24)

            Group {
                if isNarrowLayout {
                    VStack(alignment: .leading, spacing: 8) {
                        picker()
                            .frame(maxWidth: .infinity)
                        modelField()
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    HStack(spacing: 8) {
                        picker()
                            .frame(minWidth: 156, idealWidth: 188, maxWidth: 214)
                        modelField()
                            .frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
            }
            .opacity(dimmed ? 0.45 : 1.0)

            if let warningText {
                Text(warningText)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 极简服务商下拉菜单：已配置密钥的置顶，未配置密钥归入下半区，纯名称零括号、原生勾选态。
    private func providerPickerMenu(
        selectedID: UUID?,
        nilTitle: String?,
        placeholder: String,
        onSelect: @escaping (UUID?) -> Void
    ) -> some View {
        let currentProfile = store.profile(id: selectedID)
        let title: String = {
            if let currentProfile {
                return AIProfileDisplayFormatter.displayName(for: currentProfile, in: store.profiles)
            }
            return nilTitle ?? placeholder
        }()
        let readyProfiles = store.profiles.filter { store.hasAPIKey(for: $0.id) || $0.auth == .none }
        let unconfiguredProfiles = store.profiles.filter { !store.hasAPIKey(for: $0.id) && $0.auth != .none }

        return Menu {
            if let nilTitle {
                Button {
                    onSelect(nil)
                } label: {
                    if selectedID == nil {
                        Label(nilTitle, systemImage: "checkmark")
                    } else {
                        Text(nilTitle)
                    }
                }
                Divider()
            }

            ForEach(readyProfiles) { item in
                let label = AIProfileDisplayFormatter.displayName(for: item, in: store.profiles)
                Button {
                    onSelect(item.id)
                } label: {
                    if selectedID == item.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }

            if !unconfiguredProfiles.isEmpty {
                Section("未配置密钥") {
                    ForEach(unconfiguredProfiles) { item in
                        let label = AIProfileDisplayFormatter.displayName(for: item, in: store.profiles)
                        Button {
                            onSelect(item.id)
                        } label: {
                            if selectedID == item.id {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                providerStatusDot(profile: currentProfile, isAutoOption: nilTitle != nil && selectedID == nil)
                Text(title)
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(inputBoxBackground)
        }
    }

    /// 组合模型输入框：左侧等宽直出原始模型 ID，右侧框内整合下拉选单，消除三盒子割裂感。
    private func combinedModelField(
        text: Binding<String>,
        focusTag: RoleFocusField,
        placeholder: String,
        suggestions: [String],
        onCommit: @escaping (String) -> Void
    ) -> some View {
        let currentValue = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 0) {
            TextField(placeholder, text: text)
                .font(IBFont.mono(12.5))
                .foregroundStyle(IBColor.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedRoleField, equals: focusTag)
                .onSubmit { onCommit(text.wrappedValue) }
                .padding(.leading, 10)
                .padding(.trailing, suggestions.isEmpty ? 10 : 4)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: 34)

            if !suggestions.isEmpty {
                Rectangle()
                    .fill(IBColor.lineHairline)
                    .frame(width: 1, height: 16)

                Menu {
                    ForEach(suggestions.prefix(40), id: \.self) { modelID in
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            text.wrappedValue = modelID
                            focusedRoleField = nil
                            onCommit(modelID)
                        } label: {
                            if currentValue == modelID || (currentValue.isEmpty && placeholder == modelID) {
                                Label(modelID, systemImage: "checkmark")
                            } else {
                                Text(modelID)
                            }
                        }
                    }
                } label: {
                    InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textSecondary)
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("选择模型")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .background(inputBoxBackground)
    }

    private func recognitionThinkingMenu(profile: AIModelThinkingProfile) -> some View {
        let current = profile.clamped(store.bindings.recognition.thinkingEffort)
        let levels = profile.recognitionPickerLevels
        return Menu {
            ForEach(levels) { level in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.updateRecognitionBinding { $0.thinkingEffort = level }
                } label: {
                    if current == level {
                        Label(level.displayName, systemImage: "checkmark")
                    } else {
                        Text(level.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("思考 · \(current.shortDisplayName)")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(1)
                InkBridgeIcon(.chevronDown, size: 11, color: IBColor.textTertiary)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func resolvedLiveRealtimeThinkingProfile() -> AIModelThinkingProfile {
        guard let boundProfile = store.resolvedRealtimeVoiceProfile() else {
            return AIModelThinkingProfile(supportsThinkingControl: false, supportedLevels: [], wireStrategy: .unsupported)
        }
        let draft = realtimeVoiceModelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = draft.isEmpty ? store.resolvedRealtimeVoiceModel(for: boundProfile) : draft
        return AIModelThinkingCapabilities.resolve(
            provider: boundProfile.provider,
            baseURL: boundProfile.baseURL,
            model: effectiveModel
        )
    }

    private var voiceParametersPopover: some View {
        let binding = store.bindings.realtimeVoice
        let thinkingProfile = resolvedLiveRealtimeThinkingProfile()
        let activeLevel = thinkingProfile.effectiveRealtimeLevel(for: binding.thinkingEffort.asThinkingLevel)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("传输协议")
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer(minLength: 12)
                Menu {
                    ForEach(AIRealtimeVoiceTransportKind.allCases) { kind in
                        Button {
                            store.updateRealtimeVoiceBinding { $0.preferredTransport = kind }
                        } label: {
                            if binding.preferredTransport == kind {
                                Label(kind.displayName, systemImage: "checkmark")
                            } else {
                                Text(kind.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(binding.preferredTransport.shortDisplayName)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                        InkBridgeIcon(.chevronDown, size: 11, color: IBColor.textTertiary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(inputBoxBackground)
                }
            }

            HStack {
                Text("思考强度")
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer(minLength: 12)
                if thinkingProfile.supportsThinkingControl {
                    let levels = thinkingProfile.realtimePickerLevels
                    if levels.count <= 4 {
                        HStack(spacing: 2) {
                            ForEach(levels) { level in
                                let selected = activeLevel == level
                                Button {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    store.updateRealtimeVoiceBinding { $0.thinkingEffort = AIRealtimeThinkingEffort.from(level) }
                                } label: {
                                    Text(level.shortDisplayName)
                                        .font(IBFont.caption2)
                                        .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
                                        .padding(.horizontal, 7)
                                        .frame(height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                                                .fill(selected ? IBColor.surfaceRaised : .clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.surfaceSunken))
                    } else {
                        Menu {
                            ForEach(levels) { level in
                                Button {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    store.updateRealtimeVoiceBinding { $0.thinkingEffort = AIRealtimeThinkingEffort.from(level) }
                                } label: {
                                    if activeLevel == level {
                                        Label(level.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(level.displayName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text((activeLevel ?? thinkingProfile.recommendedRealtimeLevel).shortDisplayName)
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textSecondary)
                                InkBridgeIcon(.chevronDown, size: 11, color: IBColor.textTertiary)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(inputBoxBackground)
                        }
                    }
                } else {
                    Text("当前模型不支持")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                }
            }

            rowDivider

            HStack(spacing: 8) {
                Text("语音音色")
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer(minLength: 6)
                voicePickerMenu(compact: true)
                voiceAuditionButton(compact: true)
            }

            compactLocalVoiceStatusRow(compact: true)

            if let status = auditionStatus {
                voiceAuditionStatusCaption(status)
            }

            voiceToggleRow("允许付费 API 语音", isOn: Binding(
                get: { store.bindings.realtimeVoice.allowPaidCloudTTS },
                set: { val in
                    stopVoiceAudition()
                    store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = val }
                }
            ))

            rowDivider

            voiceToggleRow("实时字幕", isOn: Binding(
                get: { store.bindings.realtimeVoice.showSubtitles },
                set: { val in store.updateRealtimeVoiceBinding { $0.showSubtitles = val } }
            ))
            voiceToggleRow("语音播报", isOn: Binding(
                get: { store.bindings.realtimeVoice.enableVoicePlayback },
                set: { val in store.updateRealtimeVoiceBinding { $0.enableVoicePlayback = val } }
            ))
            voiceToggleRow("插话打断", isOn: Binding(
                get: { store.bindings.realtimeVoice.enableBargeIn },
                set: { val in store.updateRealtimeVoiceBinding { $0.enableBargeIn = val } }
            ))
        }
        .padding(14)
        .frame(width: 304)
        .background(IBColor.surface)
    }

    private func voiceToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.82)
                .fixedSize()
        }
    }

    // MARK: - 分段 2：「服务商」（极简行 + 整行编辑 + 行尾「⋯」菜单）

    private var providersTabContent: some View {
        VStack(spacing: 0) {
            ForEach(Array(store.profiles.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    rowDivider
                }
                providerRow(for: item)
            }
        }
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.lineHairline, lineWidth: 1)
        )
    }

    private func providerRow(for profile: AIServiceProfile) -> some View {
        let hasKey = store.hasAPIKey(for: profile.id)
        let isReady = hasKey || profile.auth == .none
        let isBusy = testingProfileIDs.contains(profile.id) || discoveringProfileIDs.contains(profile.id)
        let title = AIProfileDisplayFormatter.displayName(for: profile, in: store.profiles)
        let subtitle = AIProfileDisplayFormatter.subtitle(for: profile, in: store.profiles, hasKey: hasKey)
        let roles = roleLabels(for: profile.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    editorDraft = UnifiedProfileEditorDraft(existing: profile, store: store)
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        statusCircle(isReady: isReady)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(IBFont.subheadMedium)
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(IBFont.mono(11))
                                    .foregroundStyle(isReady ? IBColor.textTertiary : IBColor.warning)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                        if !roles.isEmpty {
                            Text(roles.joined(separator: " · "))
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 28, height: 28)
                } else {
                    Menu {
                        providerActionMenuItems(for: profile)
                    } label: {
                        InkBridgeIcon(.more, size: 15, color: IBColor.textSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多操作 \(title)")
                }

                InkBridgeIcon(.chevronRight, size: 11, color: IBColor.textDisabled)
            }
            .frame(minHeight: 40)

            if let res = testResults[profile.id] {
                HStack(alignment: .top, spacing: 6) {
                    InkBridgeIcon(
                        res.isReachable ? .check : .close,
                        size: 12,
                        color: res.isReachable ? IBColor.success : IBColor.danger
                    )
                    .padding(.top, 2)
                    Text(res.detail)
                        .font(IBFont.caption2)
                        .foregroundStyle(res.isReachable ? IBColor.success : IBColor.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    Button {
                        testResults.removeValue(forKey: profile.id)
                    } label: {
                        InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(res.isReachable ? IBColor.successSoft : IBColor.dangerSoft)
                )
            }

            if let banner = discoveryBanner, banner.profileID == profile.id {
                HStack(alignment: .top, spacing: 6) {
                    InkBridgeIcon(
                        banner.isError ? .close : .check,
                        size: 12,
                        color: banner.isError ? IBColor.warning : IBColor.success
                    )
                    .padding(.top, 2)
                    Text(banner.message)
                        .font(IBFont.caption2)
                        .foregroundStyle(banner.isError ? IBColor.textSecondary : IBColor.success)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    Button {
                        discoveryBanner = nil
                    } label: {
                        InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                }
            }

            if discoveredPickerProfileID == profile.id && !discoveredModels.isEmpty {
                inlineDiscoveredModelsPicker(for: profile)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            providerActionMenuItems(for: profile)
        }
    }

    @ViewBuilder
    private func providerActionMenuItems(for profile: AIServiceProfile) -> some View {
        Button {
            runConnectionTest(for: profile)
        } label: {
            Text("测试连接")
        }

        Button {
            runModelDiscovery(for: profile)
        } label: {
            Text("拉取模型列表")
        }

        Button {
            editorDraft = UnifiedProfileEditorDraft(existing: profile, store: store)
        } label: {
            Text("编辑")
        }

        if store.profiles.count > 1 {
            Divider()
            Button(role: .destructive) {
                pendingDeletion = profile
            } label: {
                Text("删除")
            }
        }
    }

    private func inlineDiscoveredModelsPicker(for profile: AIServiceProfile) -> some View {
        let keyword = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = keyword.isEmpty ? discoveredModels : discoveredModels.filter {
            $0.id.lowercased().contains(keyword) || $0.displayName.lowercased().contains(keyword)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if discoveredModels.count > 6 {
                    InkBridgeIcon(.search, size: 12, color: IBColor.textTertiary)
                    TextField("筛选模型（共 \(discoveredModels.count) 个）", text: $modelFilterText)
                        .font(IBFont.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minWidth: 0, maxWidth: .infinity)
                    if !modelFilterText.isEmpty {
                        Button { modelFilterText = "" } label: {
                            InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text("\(discoveredModels.count) 个模型")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                Button("收起") { discoveredPickerProfileID = nil }
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textSecondary)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(inputBoxBackground)

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 4) {
                    ForEach(filtered.prefix(60)) { model in
                        HStack(spacing: 8) {
                            Text(model.id)
                                .font(IBFont.mono(11.5))
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            Button("识别") {
                                store.updateRecognitionBinding {
                                    $0.profileID = profile.id
                                    $0.modelOverride = model.id
                                }
                            }
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.aiCyan)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.aiSoft))
                            .buttonStyle(.plain)

                            Button("开发") {
                                store.updateAuthoringBinding {
                                    $0.profileID = profile.id
                                    $0.modelOverride = model.id
                                }
                            }
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.accent)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.accentSoft))
                            .buttonStyle(.plain)

                            Button("语音") {
                                store.updateRealtimeVoiceBinding {
                                    $0.profileID = profile.id
                                    $0.modelOverride = model.id
                                }
                            }
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.aiCyan)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.aiSoft))
                            .buttonStyle(.plain)

                            Button("讲题") {
                                store.updateTeachingBinding {
                                    $0.followMode = .custom
                                    $0.profileID = profile.id
                                    $0.modelOverride = model.id
                                }
                            }
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.accent)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.accentSoft))
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.surface))
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .frame(maxWidth: .infinity, maxHeight: 168)
            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
            .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
        }
    }

    // MARK: - 分段 3：「偏好」（笔记识别 / 实时语音 / 系统提示词）

    private var preferencesTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            recognitionPreferencesGroup
            realtimeVoicePreferencesGroup
            systemPromptGroup
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recognitionPreferencesGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("笔记识别")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                formRow(label: "触发方式") {
                    HStack(spacing: 2) {
                        triggerSegment("停笔自动", mode: .autoAfterPause)
                        triggerSegment("仅手动", mode: .manualOnly)
                    }
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                    .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
                }

                if store.bindings.recognition.triggerMode == .autoAfterPause {
                    rowDivider
                    formRow(label: "停顿等待") {
                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(
                                    get: { store.bindings.recognition.autoTriggerDelaySeconds },
                                    set: { val in store.updateRecognitionBinding { $0.autoTriggerDelaySeconds = val } }
                                ),
                                in: AIConfiguration.minAutoTriggerDelaySeconds...AIConfiguration.maxAutoTriggerDelaySeconds,
                                step: 0.1
                            )
                            .tint(IBColor.accent)

                            Text(String(format: "%.1f s", store.bindings.recognition.autoTriggerDelaySeconds))
                                .font(IBFont.caption.monospacedDigit())
                                .foregroundStyle(IBColor.textSecondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                    }
                }

                rowDivider

                formRow(label: "默认输出") {
                    HStack(spacing: 2) {
                        defaultTaskModeSegment("极简", mode: .concise)
                        defaultTaskModeSegment("仅画图", mode: .plotOnly)
                        defaultTaskModeSegment("详解", mode: .detailed)
                    }
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                    .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
                }

                rowDivider

                let recThinkingProfile = store.resolvedRecognitionThinkingProfile()
                formRow(label: "思考强度") {
                    if recThinkingProfile.supportsThinkingControl {
                        let levels = recThinkingProfile.recognitionPickerLevels
                        let current = recThinkingProfile.clamped(store.bindings.recognition.thinkingEffort)
                        if levels.count <= 5 {
                            HStack(spacing: 2) {
                                ForEach(levels) { level in
                                    let selected = current == level
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        store.updateRecognitionBinding { $0.thinkingEffort = level }
                                    } label: {
                                        Text(level.shortDisplayName)
                                            .font(IBFont.caption)
                                            .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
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
                            }
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                            .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
                        } else {
                            Menu {
                                ForEach(levels) { level in
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        store.updateRecognitionBinding { $0.thinkingEffort = level }
                                    } label: {
                                        if current == level {
                                            Label(level.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(level.displayName)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(current.displayName)
                                        .font(IBFont.footnote)
                                        .foregroundStyle(IBColor.textPrimary)
                                    Spacer(minLength: 8)
                                    InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(inputBoxBackground)
                            }
                        }
                    } else {
                        Text("当前模型不支持思考调节")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                rowDivider

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("仅离线排版")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("不加载卡片内的外部网页资源")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Toggle("仅离线排版", isOn: $prefs.offlineFirstMath)
                        .labelsHidden()
                        .tint(IBColor.accent)
                        .scaleEffect(0.84)
                        .fixedSize()
                }
                .padding(.horizontal, 16)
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

    private var realtimeVoicePreferencesGroup: some View {
        let binding = store.bindings.realtimeVoice
        return VStack(alignment: .leading, spacing: 8) {
            Text("实时语音")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                formRow(label: "传输协议") {
                    Menu {
                        ForEach(AIRealtimeVoiceTransportKind.allCases) { kind in
                            Button {
                                store.updateRealtimeVoiceBinding { $0.preferredTransport = kind }
                            } label: {
                                if binding.preferredTransport == kind {
                                    Label(kind.displayName, systemImage: "checkmark")
                                } else {
                                    Text(kind.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(binding.preferredTransport.displayName)
                                .font(IBFont.footnote)
                                .foregroundStyle(IBColor.textPrimary)
                            Spacer(minLength: 8)
                            InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(inputBoxBackground)
                    }
                }

                rowDivider

                let voiceThinkingProfile = store.resolvedRealtimeVoiceThinkingProfile()
                formRow(label: "思考强度") {
                    if voiceThinkingProfile.supportsThinkingControl {
                        let levels = voiceThinkingProfile.realtimePickerLevels
                        let active = voiceThinkingProfile.effectiveRealtimeLevel(for: binding.thinkingEffort.asThinkingLevel)
                        if levels.count <= 5 {
                            HStack(spacing: 2) {
                                ForEach(levels) { level in
                                    let selected = active == level
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        store.updateRealtimeVoiceBinding { $0.thinkingEffort = AIRealtimeThinkingEffort.from(level) }
                                    } label: {
                                        Text(level.shortDisplayName)
                                            .font(IBFont.caption)
                                            .foregroundStyle(selected ? IBColor.textPrimary : IBColor.textSecondary)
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
                            }
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                            .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
                        } else {
                            Menu {
                                ForEach(levels) { level in
                                    Button {
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        store.updateRealtimeVoiceBinding { $0.thinkingEffort = AIRealtimeThinkingEffort.from(level) }
                                    } label: {
                                        if active == level {
                                            Label(level.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(level.displayName)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Text((active ?? voiceThinkingProfile.recommendedRealtimeLevel).displayName)
                                        .font(IBFont.footnote)
                                        .foregroundStyle(IBColor.textPrimary)
                                    Spacer(minLength: 8)
                                    InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(inputBoxBackground)
                            }
                        }
                    } else {
                        Text("当前模型不支持思考调节")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                rowDivider

                VStack(alignment: .leading, spacing: 6) {
                    formRow(label: "语音音色") {
                        HStack(spacing: 8) {
                            voicePickerMenu(compact: false)
                                .frame(minWidth: 0, maxWidth: .infinity)
                            voiceAuditionButton(compact: false)
                        }
                    }

                    if let status = auditionStatus {
                        voiceAuditionStatusCaption(status)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    } else if !binding.allowPaidCloudTTS
                                && !(store.bindings.localVoice.preferLocalNeuTTS && localVoiceModelStore.isInstalled(.neuTTSMiniCore))
                                && !installedLocalVoices.isEmpty
                                && !LocalChineseVoiceSelector.hasHighQualityChineseVoice(in: installedLocalVoices) {
                        Text("建议前往「设置 → 离线语音」下载 NeuTTS Mini 1 核心语音包（78.5 MB）以获得清晰本地中文与字母读音。")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 9)
                    }
                }

                rowDivider

                compactLocalVoiceStatusRow(compact: false)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                rowDivider

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("允许使用付费 API 语音")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text(paidCloudVoiceToggleSubtitle)
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    Toggle(
                        "允许使用付费 API 语音",
                        isOn: Binding(
                            get: { store.bindings.realtimeVoice.allowPaidCloudTTS },
                            set: { val in
                                stopVoiceAudition()
                                store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = val }
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.84)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                rowDivider
                preferenceToggleRow("实时字幕", isOn: Binding(
                    get: { store.bindings.realtimeVoice.showSubtitles },
                    set: { val in store.updateRealtimeVoiceBinding { $0.showSubtitles = val } }
                ))
                rowDivider
                preferenceToggleRow("语音播报", isOn: Binding(
                    get: { store.bindings.realtimeVoice.enableVoicePlayback },
                    set: { val in store.updateRealtimeVoiceBinding { $0.enableVoicePlayback = val } }
                ))
                rowDivider
                preferenceToggleRow("插话打断", isOn: Binding(
                    get: { store.bindings.realtimeVoice.enableBargeIn },
                    set: { val in store.updateRealtimeVoiceBinding { $0.enableBargeIn = val } }
                ))
            }
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
        }
    }

    private func preferenceToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(IBFont.footnote)
                .fontWeight(.medium)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var systemPromptGroup: some View {
        let isDefaultPrompt = store.bindings.recognition.systemPrompt == AIConfiguration.defaultSystemPrompt
        return VStack(alignment: .leading, spacing: 8) {
            Text("系统提示词")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                Button {
                    withAnimation(IBMotion.springBase) {
                        promptExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("笔记识别提示词")
                                .font(IBFont.footnote)
                                .fontWeight(.medium)
                                .foregroundStyle(IBColor.textPrimary)
                            Text("自定义识别与解题的输出格式")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        InkBridgeIcon(.chevronDown, size: 15, color: IBColor.textTertiary)
                            .rotationEffect(.degrees(promptExpanded ? 180 : 0))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if promptExpanded {
                    rowDivider
                    VStack(alignment: .trailing, spacing: 8) {
                        TextEditor(
                            text: Binding(
                                get: { store.bindings.recognition.systemPrompt },
                                set: { text in store.updateRecognitionBinding { $0.systemPrompt = text } }
                            )
                        )
                        .font(IBFont.mono(11.5))
                        .foregroundStyle(IBColor.textPrimary)
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .padding(8)
                        .background(inputBoxBackground)

                        Button("恢复默认") {
                            store.updateRecognitionBinding { $0.systemPrompt = AIConfiguration.defaultSystemPrompt }
                        }
                        .font(IBFont.caption)
                        .foregroundStyle(isDefaultPrompt ? IBColor.textDisabled : IBColor.accent)
                        .disabled(isDefaultPrompt)
                        .buttonStyle(.plain)
                    }
                    .padding(14)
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

    // MARK: - 通用布局与状态辅助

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

    private func triggerSegment(_ title: String, mode: AITriggerMode) -> some View {
        let isSelected = store.bindings.recognition.triggerMode == mode
        return Button {
            store.updateRecognitionBinding { $0.triggerMode = mode }
        } label: {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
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

    private func defaultTaskModeSegment(_ title: String, mode: AITaskMode) -> some View {
        let isSelected = store.bindings.recognition.defaultTaskMode == mode
        return Button {
            store.updateRecognitionBinding { $0.defaultTaskMode = mode }
            coordinator.selectedTaskMode = mode
        } label: {
            Text(title)
                .font(IBFont.caption)
                .foregroundStyle(isSelected ? IBColor.textPrimary : IBColor.textSecondary)
                .lineLimit(1)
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
    private func providerStatusDot(profile: AIServiceProfile?, isAutoOption: Bool) -> some View {
        if isAutoOption {
            Circle()
                .fill(IBColor.textTertiary)
                .frame(width: 6, height: 6)
        } else if let profile {
            let ready = store.hasAPIKey(for: profile.id) || profile.auth == .none
            statusCircle(isReady: ready, size: 6)
        } else {
            statusCircle(isReady: false, size: 6)
        }
    }

    @ViewBuilder
    private func statusCircle(isReady: Bool, size: CGFloat = 7) -> some View {
        if isReady {
            Circle()
                .fill(IBColor.success)
                .frame(width: size, height: size)
        } else {
            Circle()
                .stroke(IBColor.textDisabled, lineWidth: 1.4)
                .frame(width: size, height: size)
        }
    }

    private func roleLabels(for profileID: UUID) -> [String] {
        var tags: [String] = []
        if store.bindings.recognition.profileID == profileID { tags.append("识别") }
        if store.bindings.authoring.profileID == profileID { tags.append("开发") }
        if store.bindings.critic.profileID == profileID { tags.append("复检") }
        if store.bindings.realtimeVoice.profileID == profileID { tags.append("语音") }
        if store.bindings.teaching.followMode == .custom && store.bindings.teaching.profileID == profileID {
            tags.append("讲题")
        }
        return tags
    }

    private func candidateModels(for profile: AIServiceProfile?) -> [String] {
        guard let profile else { return [] }
        return AIServiceProfile.dedupeModels(
            [profile.defaultModel] + profile.cachedModels + profile.provider.suggestedModels
        )
    }

    private func realtimeCandidateModels(for profile: AIServiceProfile?) -> [String] {
        guard let profile else { return [] }
        return AIServiceProfile.dedupeModels(
            [profile.defaultModel] + profile.cachedModels + profile.provider.suggestedModels + profile.provider.suggestedRealtimeVoiceModels
        )
    }

    private func syncRoleModelDraftsFromStore() {
        if focusedRoleField != .recognition {
            let rec = store.resolvedRecognitionModel()
            if recognitionModelDraft != rec { recognitionModelDraft = rec }
        }
        if focusedRoleField != .authoring {
            let auth = store.resolvedAuthoringModel()
            if authoringModelDraft != auth { authoringModelDraft = auth }
        }
        if focusedRoleField != .critic {
            let critic = store.resolvedCriticModel() ?? ""
            if criticModelDraft != critic { criticModelDraft = critic }
        }
        if focusedRoleField != .realtimeVoice {
            let voice = store.resolvedRealtimeVoiceModel()
            if realtimeVoiceModelDraft != voice { realtimeVoiceModelDraft = voice }
        }
        if focusedRoleField != .teaching {
            let teaching = store.resolvedTeachingModel()
            if teachingModelDraft != teaching { teachingModelDraft = teaching }
        }
    }

    private func commitRecognitionModel(_ raw: String) {
        let boundDefault = store.resolvedRecognitionProfile()?.defaultModel
        store.updateRecognitionBinding { binding in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.modelOverride = (trimmed.isEmpty || trimmed == boundDefault) ? nil : trimmed
        }
    }

    private func commitAuthoringModel(_ raw: String) {
        let boundDefault = store.resolvedAuthoringProfile()?.defaultModel
        store.updateAuthoringBinding { binding in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.modelOverride = (trimmed.isEmpty || trimmed == boundDefault) ? nil : trimmed
        }
    }

    private func commitCriticModel(_ raw: String) {
        let boundDefault = store.resolvedCriticProfile()?.defaultModel
        store.updateCriticBinding { binding in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.modelOverride = (trimmed.isEmpty || trimmed == boundDefault) ? nil : trimmed
        }
    }

    private func commitRealtimeVoiceModel(_ raw: String) {
        let boundDefault = store.resolvedRealtimeVoiceProfile()?.defaultModel
        store.updateRealtimeVoiceBinding { binding in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.modelOverride = (trimmed.isEmpty || trimmed == boundDefault) ? nil : trimmed
        }
    }

    private func commitTeachingModel(_ raw: String) {
        guard store.bindings.teaching.followMode == .custom else { return }
        let boundDefault = store.resolvedTeachingProfile()?.defaultModel
        store.updateTeachingBinding { binding in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            binding.modelOverride = (trimmed.isEmpty || trimmed == boundDefault) ? nil : trimmed
        }
    }

    private func commitRoleModelDraft(for role: RoleFocusField) {
        switch role {
        case .recognition: commitRecognitionModel(recognitionModelDraft)
        case .authoring: commitAuthoringModel(authoringModelDraft)
        case .critic: commitCriticModel(criticModelDraft)
        case .realtimeVoice: commitRealtimeVoiceModel(realtimeVoiceModelDraft)
        case .teaching: commitTeachingModel(teachingModelDraft)
        }
    }

    private func commitAllRoleModelDrafts() {
        commitRecognitionModel(recognitionModelDraft)
        commitAuthoringModel(authoringModelDraft)
        if !store.bindings.critic.isFollowingAuthoring || store.bindings.critic.profileID != nil {
            commitCriticModel(criticModelDraft)
        }
        commitRealtimeVoiceModel(realtimeVoiceModelDraft)
        if store.bindings.teaching.followMode == .custom {
            commitTeachingModel(teachingModelDraft)
        }
    }

    private func runConnectionTest(for profile: AIServiceProfile) {
        statusBannerError = nil
        let key: String
        do {
            key = try store.loadAPIKey(for: profile.id) ?? ""
        } catch {
            let name = AIProfileDisplayFormatter.displayName(for: profile, in: store.profiles)
            statusBannerError = "无法读取「\(name)」的钥匙串密钥，请解锁设备后重试。"
            return
        }
        activeTasks[profile.id]?.cancel()
        testingProfileIDs.insert(profile.id)
        testResults.removeValue(forKey: profile.id)
        let model = profile.defaultModel.isEmpty ? profile.provider.defaultModel : profile.defaultModel
        activeTasks[profile.id] = Task { @MainActor in
            let result = await visionClient.testConnection(profile: profile, model: model, apiKey: key)
            guard !Task.isCancelled else { return }
            testingProfileIDs.remove(profile.id)
            testResults[profile.id] = result
        }
    }

    private func runModelDiscovery(for profile: AIServiceProfile) {
        statusBannerError = nil
        let key: String
        do {
            key = try store.loadAPIKey(for: profile.id) ?? ""
        } catch {
            let name = AIProfileDisplayFormatter.displayName(for: profile, in: store.profiles)
            statusBannerError = "无法读取「\(name)」的钥匙串密钥，请解锁设备后重试。"
            return
        }
        activeTasks[profile.id]?.cancel()
        discoveringProfileIDs.insert(profile.id)
        discoveryBanner = nil
        activeTasks[profile.id] = Task { @MainActor in
            do {
                let models = try await visionClient.fetchAvailableModels(profile: profile, apiKey: key)
                guard !Task.isCancelled else { return }
                discoveringProfileIDs.remove(profile.id)
                if models.isEmpty {
                    discoveryBanner = (profile.id, "接口未返回模型列表，可直接在模型栏手动输入。", true)
                } else {
                    store.updateCachedModels(models.map(\.id), for: profile.id)
                    discoveredModels = models
                    discoveredPickerProfileID = profile.id
                    modelFilterText = ""
                    discoveryBanner = (profile.id, "已拉取 \(models.count) 个模型。", false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                discoveringProfileIDs.remove(profile.id)
                discoveryBanner = (profile.id, "拉取模型失败：\(error.localizedDescription)", true)
            }
        }
    }

    private func deleteProfile(_ target: AIServiceProfile) {
        do {
            try store.deleteProfile(id: target.id)
            testResults.removeValue(forKey: target.id)
            if discoveredPickerProfileID == target.id {
                discoveredPickerProfileID = nil
                discoveredModels = []
            }
        } catch {
            statusBannerError = error.localizedDescription
        }
    }

    private func cancelAllTransientTasks() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        testingProfileIDs.removeAll()
        discoveringProfileIDs.removeAll()
        stopVoiceAudition()
    }

    // MARK: - 实时语音音色选择与一键试听

    private func compactLocalVoiceStatusRow(compact: Bool) -> some View {
        let localVoice = store.bindings.localVoice
        let ttsReady = localVoice.preferLocalNeuTTS && localVoiceModelStore.isInstalled(.neuTTSMiniCore)
        let asrReady = localVoice.preferLocalSenseVoiceASR && localVoiceModelStore.isInstalled(.senseVoiceSmallInt8)
        let allReady = ttsReady && asrReady
        let summaryText: String = {
            if allReady {
                return "离线引擎已就绪：NeuTTS Mini 1 + SenseVoice-Small"
            }
            let ttsLabel = ttsReady ? "NeuTTS 已就绪" : "NeuTTS 未下载"
            let asrLabel = asrReady ? "SenseVoice 已就绪" : "SenseVoice 未下载"
            return "\(ttsLabel) · \(asrLabel)（设置 → 离线语音）"
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(allReady ? IBColor.success : IBColor.warning)
                .frame(width: 6, height: 6)
            Text(summaryText)
                .font(IBFont.caption2)
                .foregroundStyle(allReady ? IBColor.textSecondary : IBColor.warning)
                .lineLimit(compact ? 2 : 1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let onNavigateToLocalVoiceSettings, !compact {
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
    }

    private var paidCloudVoiceToggleSubtitle: String {
        if !store.bindings.realtimeVoice.allowPaidCloudTTS {
            return "默认关闭（零 API 费用），优先使用本地 NeuTTS Mini 1 离线人声（未下载时回退系统人声）"
        }
        let creds = RealtimeTransportFactory.resolveCloudTTSCredentials(from: store)
        if creds.isEmpty {
            return "已开启，但尚未检测到可用的 Gemini / OpenAI / DeepSeek 密钥，将优先使用本地 NeuTTS Mini 1 离线人声（未下载时回退系统人声）"
        }
        let names = Array(NSOrderedSet(array: creds.map { $0.provider.displayName }))
            .compactMap { $0 as? String }
            .joined(separator: " / ")
        return "已复用已配置密钥：\(names)（按 API 计费，超时自动回退本地或系统免费人声）"
    }

    private func voicePickerMenu(compact: Bool) -> some View {
        let binding = store.bindings.realtimeVoice
        let allowPaid = binding.allowPaidCloudTTS
        let currentSelection = NeuralTTSVoiceSelection.parse(binding.voiceName)
        let currentTitle = NeuralTTSVoiceSelection.displayTitle(
            for: binding.voiceName,
            allowPaidCloudTTS: allowPaid,
            installedVoices: installedLocalVoices
        )
        let highQualityLocal = installedLocalVoices.filter(\.isHighQuality)
        let availableCloudProviders = Set(
            allowPaid ? RealtimeTransportFactory.resolveCloudTTSCredentials(from: store).map(\.provider) : []
        )

        return Menu {
            Section("免费本地人声（NeuTTS 离线优先 · 零 API 费用）") {
                ForEach(NeuralTTSVoicePreset.freePresets) { preset in
                    let isSelected: Bool = {
                        if preset.id == "auto" {
                            return currentSelection == .auto || (!allowPaid && currentSelection.isExplicitlyPaidCloud)
                        }
                        return currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                    }()
                    Button {
                        selectVoicePreset(preset.id == "auto" ? nil : preset.id)
                    } label: {
                        if isSelected {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text("\(preset.title) · \(preset.subtitle)")
                        }
                    }
                }
            }

            if !highQualityLocal.isEmpty {
                Section("本机已装高音质中文人声") {
                    ForEach(highQualityLocal.prefix(8)) { local in
                        let stored = "system-id:\(local.identifier)"
                        let isSelected = (currentSelection == .systemVoiceIdentifier(local.identifier))
                        Button {
                            selectVoicePreset(stored)
                        } label: {
                            if isSelected {
                                Label(local.displayTitle, systemImage: "checkmark")
                            } else {
                                Text(local.displayTitle)
                            }
                        }
                    }
                }
            }

            if allowPaid {
                let geminiPresets = NeuralTTSVoicePreset.paidCloudPresets.filter { $0.provider == .gemini }
                let openAIPresets = NeuralTTSVoicePreset.paidCloudPresets.filter { $0.provider == .openAI }
                let deepSeekPresets = NeuralTTSVoicePreset.paidCloudPresets.filter { $0.provider == .deepSeek }

                Section(availableCloudProviders.contains(.gemini) ? "Gemini 神经人声（已就绪 · 付费）" : "Gemini 神经人声（需配置 Gemini 密钥）") {
                    ForEach(geminiPresets) { preset in
                        let isSelected = currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                        Button {
                            selectVoicePreset(preset.id)
                        } label: {
                            if isSelected {
                                Label("\(preset.title) · \(preset.subtitle)", systemImage: "checkmark")
                            } else {
                                Text("\(preset.title) · \(preset.subtitle)")
                            }
                        }
                    }
                }

                Section(availableCloudProviders.contains(.openAI) ? "OpenAI 神经人声（已就绪 · 付费）" : "OpenAI 神经人声（需配置 OpenAI 密钥）") {
                    ForEach(openAIPresets) { preset in
                        let isSelected = currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                        Button {
                            selectVoicePreset(preset.id)
                        } label: {
                            if isSelected {
                                Label("\(preset.title) · \(preset.subtitle)", systemImage: "checkmark")
                            } else {
                                Text("\(preset.title) · \(preset.subtitle)")
                            }
                        }
                    }
                }

                Section(availableCloudProviders.contains(.deepSeek) ? "DeepSeek 神经人声（已就绪 · 付费）" : "DeepSeek 神经人声（需配置 DeepSeek 密钥）") {
                    ForEach(deepSeekPresets) { preset in
                        let isSelected = currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                        Button {
                            selectVoicePreset(preset.id)
                        } label: {
                            if isSelected {
                                Label("\(preset.title) · \(preset.subtitle)", systemImage: "checkmark")
                            } else {
                                Text("\(preset.title) · \(preset.subtitle)")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentTitle)
                    .font(compact ? IBFont.caption : IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !compact {
                    Spacer(minLength: 6)
                }
                InkBridgeIcon(.chevronDown, size: compact ? 11 : 12, color: IBColor.textTertiary)
            }
            .padding(.horizontal, compact ? 9 : 10)
            .frame(height: compact ? 26 : 32)
            .background(inputBoxBackground)
        }
    }

    private func voiceAuditionButton(compact: Bool) -> some View {
        let active = isAuditionLoading || isAuditionPlaying
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if active {
                stopVoiceAudition()
            } else {
                startVoiceAudition()
            }
        } label: {
            HStack(spacing: 5) {
                if isAuditionLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    VoiceAuditionGlyph(isStop: isAuditionPlaying)
                        .fill(active ? IBColor.danger : IBColor.accent)
                        .frame(width: 8, height: 8)
                }
                Text(active ? "停止" : "试听")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(active ? IBColor.danger : IBColor.accent)
                    .lineLimit(1)
            }
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: compact ? 26 : 32)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(active ? IBColor.dangerSoft : IBColor.accentSoft)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func voiceAuditionStatusCaption(_ status: RealtimeVoiceAuditionPlayer.AuditionStatus) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.isError ? IBColor.danger : (isAuditionPlaying ? IBColor.success : IBColor.accent))
                .frame(width: 6, height: 6)
            Text(status.detail.isEmpty ? status.engineLabel : "\(status.engineLabel) · \(status.detail)")
                .font(IBFont.caption2)
                .foregroundStyle(status.isError ? IBColor.danger : IBColor.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectVoicePreset(_ rawVoiceName: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        stopVoiceAudition()
        store.updateRealtimeVoiceBinding { $0.voiceName = rawVoiceName }
        if let rawVoiceName, rawVoiceName.lowercased().hasPrefix("neutts:") {
            store.updateLocalVoiceBinding { $0.preferredNeuTTSVoiceID = rawVoiceName }
        }
    }

    private func refreshInstalledLocalVoices() {
        installedLocalVoices = LocalChineseVoiceSelector.installedChineseVoices()
    }

    private func startVoiceAudition() {
        let binding = store.bindings.realtimeVoice
        auditionPlayer.preview(
            rawVoiceName: binding.voiceName,
            allowPaidCloudTTS: binding.allowPaidCloudTTS,
            store: store
        )
    }

    private func stopVoiceAudition() {
        auditionPlayer.stop(notify: false)
        isAuditionLoading = false
        isAuditionPlaying = false
    }
}

/// 试听按钮极简矢量播放三角 / 停止方块（零 emoji，原生几何图形）。
private struct VoiceAuditionGlyph: Shape {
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

// MARK: - 添加 / 编辑服务商表单

private struct UnifiedProfileEditorDraft: Identifiable {
    let id: UUID
    let isNew: Bool
    var name: String
    var provider: AIProtocolKind
    var baseURL: String
    var auth: AIAuthMode
    var defaultModel: String
    var modelsPath: String
    var generationPath: String
    var root: Bool
    var hasExistingKey: Bool
    var existingKeyPreview: String?

    @MainActor
    init(existing: AIServiceProfile, store: UnifiedAIServiceStore) {
        self.id = existing.id
        self.isNew = false
        // 编辑时自动预填清洗后的干净品牌名（如「原开发模型 · api.kimi.com」→「Kimi」），保存即平滑落盘且不改 UUID/密钥
        self.name = AIProfileDisplayFormatter.cleanBaseName(for: existing)
        self.provider = existing.provider
        self.baseURL = existing.baseURL
        self.auth = existing.auth
        self.defaultModel = existing.defaultModel
        self.modelsPath = existing.modelsPath ?? ""
        self.generationPath = existing.generationPath ?? ""
        self.root = existing.root
        let loaded = try? store.loadAPIKey(for: existing.id)
        self.hasExistingKey = (loaded?.isEmpty == false)
        self.existingKeyPreview = loaded
    }

    init(template: AIServicePresetTemplate) {
        self.id = UUID()
        self.isNew = true
        self.name = template.name
        self.provider = template.provider
        self.baseURL = template.baseURL
        self.auth = template.auth
        self.defaultModel = template.defaultModel
        self.modelsPath = template.modelsPath ?? ""
        self.generationPath = ""
        self.root = false
        self.hasExistingKey = false
        self.existingKeyPreview = nil
    }

    static func blank() -> UnifiedProfileEditorDraft {
        UnifiedProfileEditorDraft(
            template: AIServicePresetTemplate(
                id: "custom",
                category: "常用服务",
                name: "",
                provider: .openai,
                baseURL: AIProtocolKind.openai.defaultBaseURL
            )
        )
    }
}

private struct UnifiedServiceProfileEditorSheet: View {
    let store: UnifiedAIServiceStore
    let client: AIVisionClient
    @State var draft: UnifiedProfileEditorDraft
    @Environment(\.dismiss) private var dismiss

    @State private var apiKeyInput = ""
    @State private var revealKey = false
    @State private var removeSavedKey = false
    @State private var showAdvancedPaths = false
    @State private var isTesting = false
    @State private var testResult: AIConnectionTestResult?
    @State private var isDiscovering = false
    @State private var discoveredModels: [AIDiscoveredModel] = []
    @State private var errorMessage: String?
    @State private var confirmDelete = false

    private var trimmedURL: String {
        draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValidURL: Bool {
        UnifiedAIServiceStore.isValidBaseURL(trimmedURL)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("名称（例如 OpenAI、Kimi）", text: $draft.name)

                    Picker("协议", selection: $draft.provider) {
                        ForEach(AIProtocolKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: draft.provider) { oldValue, newValue in
                        if draft.baseURL.isEmpty || draft.baseURL == oldValue.defaultBaseURL {
                            draft.baseURL = newValue.defaultBaseURL
                        }
                        if draft.defaultModel.isEmpty || draft.defaultModel == oldValue.defaultModel {
                            draft.defaultModel = newValue.defaultModel
                        }
                        if newValue == .ollama && UnifiedAIServiceStore.isLoopbackURL(draft.baseURL) {
                            draft.auth = .none
                        }
                    }

                    TextField("接口地址（Base URL）", text: $draft.baseURL)
                        .font(IBFont.mono(13))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if !isValidURL {
                        Text("请输入完整的 http:// 或 https:// 地址。")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.danger)
                    }

                    Picker("鉴权", selection: $draft.auth) {
                        ForEach(AIAuthMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if draft.auth != .none {
                    Section {
                        HStack(spacing: 8) {
                            Group {
                                if revealKey {
                                    TextField(keyPlaceholder, text: $apiKeyInput)
                                } else {
                                    SecureField(keyPlaceholder, text: $apiKeyInput)
                                }
                            }
                            .font(IBFont.mono(13))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            Button(revealKey ? "隐藏" : "显示") {
                                revealKey.toggle()
                            }
                            .buttonStyle(.borderless)
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        if draft.hasExistingKey && !removeSavedKey && apiKeyInput.isEmpty {
                            if revealKey, let existing = draft.existingKeyPreview {
                                Text(existing)
                                    .font(IBFont.mono(12))
                                    .foregroundStyle(IBColor.textSecondary)
                                    .textSelection(.enabled)
                                    .privacySensitive()
                            }
                            Button("清除已存密钥", role: .destructive) {
                                removeSavedKey = true
                            }
                        } else if removeSavedKey {
                            Text("保存后将清除该服务商的已存密钥。")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.warning)
                        }
                    } header: {
                        Text("API Key")
                    } footer: {
                        Text("仅加密保存在本机钥匙串。")
                    }
                }

                Section("默认模型") {
                    HStack(spacing: 8) {
                        TextField(draft.provider.defaultModel, text: $draft.defaultModel)
                            .font(IBFont.mono(13))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button(isDiscovering ? "拉取中…" : "拉取") {
                            runDiscoveryInSheet()
                        }
                        .buttonStyle(.borderless)
                        .disabled(!isValidURL || isDiscovering)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    if !discoveredModels.isEmpty {
                        Picker("可选模型", selection: $draft.defaultModel) {
                            ForEach(discoveredModels.prefix(40)) { model in
                                Text(model.id)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .tag(model.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Button(isTesting ? "正在测试…" : "测试连接") {
                        runTestInSheet()
                    }
                    .disabled(!isValidURL || isTesting)

                    if let res = testResult {
                        Text(res.detail)
                            .font(IBFont.caption)
                            .foregroundStyle(res.isReachable ? IBColor.success : IBColor.danger)
                    }
                }

                Section {
                    DisclosureGroup("高级选项", isExpanded: $showAdvancedPaths) {
                        TextField("模型列表路径（如 /api/v1/models）", text: $draft.modelsPath)
                            .font(IBFont.mono(12))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("生成接口路径（如 /v1/chat/completions）", text: $draft.generationPath)
                            .font(IBFont.mono(12))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("保留根路径（不补全 /v1）", isOn: $draft.root)
                    }
                }

                if !draft.isNew && store.profiles.count > 1 {
                    Section {
                        Button("删除此服务商", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.danger)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .navigationTitle(draft.isNew ? "添加服务商" : "编辑服务商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveDraft() }
                        .disabled(!isValidURL)
                }
            }
            .alert("删除服务商？", isPresented: $confirmDelete) {
                Button("删除", role: .destructive) {
                    do {
                        try store.deleteProfile(id: draft.id)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将移除此服务商及其本地钥匙串密钥。")
            }
            .onAppear {
                showAdvancedPaths = !draft.modelsPath.isEmpty || !draft.generationPath.isEmpty || draft.root
            }
        }
    }

    private var keyPlaceholder: String {
        draft.hasExistingKey && !removeSavedKey ? "已保存，留空沿用或输入新密钥" : "粘贴 API Key"
    }

    private func effectiveKeyForLiveCheck() -> String {
        let typed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        if removeSavedKey { return "" }
        return draft.existingKeyPreview ?? ""
    }

    private func buildProfileSnapshot() -> AIServiceProfile {
        let existingCached = store.profile(id: draft.id)?.cachedModels ?? []
        let mergedCached = AIServiceProfile.dedupeModels(
            discoveredModels.map(\.id) + existingCached + [draft.defaultModel]
        )
        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = AIProfileDisplayFormatter.normalizedHost(from: trimmedURL)
        return AIServiceProfile(
            id: draft.id,
            name: trimmedName.isEmpty ? (fallbackName.isEmpty ? draft.provider.shortDisplayName : fallbackName) : trimmedName,
            provider: draft.provider,
            baseURL: trimmedURL,
            auth: draft.auth,
            modelsPath: draft.modelsPath,
            generationPath: draft.generationPath,
            root: draft.root,
            defaultModel: draft.defaultModel.isEmpty ? draft.provider.defaultModel : draft.defaultModel,
            cachedModels: mergedCached
        )
    }

    private func runDiscoveryInSheet() {
        errorMessage = nil
        isDiscovering = true
        let profile = buildProfileSnapshot()
        let key = effectiveKeyForLiveCheck()
        Task { @MainActor in
            do {
                let models = try await client.fetchAvailableModels(profile: profile, apiKey: key)
                isDiscovering = false
                discoveredModels = models
                if let first = models.first, draft.defaultModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draft.defaultModel = first.id
                }
            } catch {
                isDiscovering = false
                errorMessage = "拉取模型失败：\(error.localizedDescription)"
            }
        }
    }

    private func runTestInSheet() {
        errorMessage = nil
        isTesting = true
        testResult = nil
        let profile = buildProfileSnapshot()
        let key = effectiveKeyForLiveCheck()
        Task { @MainActor in
            let res = await client.testConnection(profile: profile, model: profile.defaultModel, apiKey: key)
            isTesting = false
            testResult = res
        }
    }

    private func saveDraft() {
        errorMessage = nil
        let profile = buildProfileSnapshot()
        let typedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyToWrite: String?
        if draft.auth == .none {
            keyToWrite = ""
        } else if !typedKey.isEmpty {
            keyToWrite = typedKey
        } else if removeSavedKey {
            keyToWrite = ""
        } else {
            keyToWrite = nil
        }

        do {
            try store.upsertProfile(
                profile,
                apiKey: keyToWrite,
                removeKeyIfEmpty: removeSavedKey || draft.auth == .none
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
