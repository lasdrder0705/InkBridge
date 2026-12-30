import SwiftUI
import InkBridgeKit

// MARK: - AISettingsView（克制分栏式 AI 配置界面：模型 / 服务商 / 偏好）

/// 墨页统一 AI 设置视图：
/// - 顶栏固定三段切换（模型 / 服务商 / 偏好），零卡片堆叠、零内部术语外泄；
/// - 「模型」：笔记识别、AI 开发、视觉复检、实时语音、AI 讲题统一双层行，模型名称原样直出，组合下拉选模型；
/// - 「服务商」：极简列表（整行点击编辑 + 行尾「⋯」执行测试/拉取/删除），顶栏单一「+ 添加」菜单；
/// - 「偏好」：笔记识别触发与风格、实时语音行为选项、可折叠系统提示词。
///
/// 架构说明：所有分段、角色行、弹窗与编辑器 Section 均拆分为独立子 `struct: View`，
/// 将单视图 `Body` 值类型与 Debug (`-Onone`) 栈帧压低至安全区间，根治 iPadOS 1MB 主线程栈溢出。
struct AISettingsView: View {
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var prefs: InkBridgePreferencesStore
    @Bindable var store: UnifiedAIServiceStore
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    @State private var selectedTab: AISettingsSectionTab = .models
    @State private var editorDraft: UnifiedProfileEditorDraft?
    @State private var statusBannerError: String?
    @State private var viewportWidth: CGFloat = 560
    @State private var localVoiceModelStore = LocalVoiceModelStore.shared
    @State private var audition = AIVoiceAuditionController()

    private let visionClient = AIVisionClient()
    private var isNarrowLayout: Bool { viewportWidth < 460 }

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
            AIStickyTopTabBar(
                store: store,
                selectedTab: $selectedTab,
                isNarrowLayout: isNarrowLayout,
                onAddBlank: { editorDraft = UnifiedProfileEditorDraft.blank() },
                onAddTemplate: { editorDraft = UnifiedProfileEditorDraft(template: $0) }
            )

            Rectangle()
                .fill(IBColor.lineHairline)
                .frame(height: 0.5)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    AIAlertBannersView(
                        coordinator: coordinator,
                        store: store,
                        statusBannerError: $statusBannerError
                    )

                    AISettingsTabRouter(
                        selectedTab: selectedTab,
                        coordinator: coordinator,
                        prefs: prefs,
                        store: store,
                        localVoiceModelStore: localVoiceModelStore,
                        audition: audition,
                        visionClient: visionClient,
                        isNarrowLayout: isNarrowLayout,
                        editorDraft: $editorDraft,
                        statusBannerError: $statusBannerError,
                        onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
                    )
                }
                .padding(.horizontal, isNarrowLayout ? 14 : 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
            _ = UnifiedAIAuthoringBridge.shared.runMigrationIfNeeded()
            RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
            localVoiceModelStore.refreshStatuses()
            audition.wireCallbacks()
        }
        .task {
            await audition.refreshInstalledLocalVoicesAsync()
        }
        .onDisappear {
            audition.stop()
        }
        .sheet(item: $editorDraft) { draft in
            UnifiedServiceProfileEditorSheet(
                store: store,
                client: visionClient,
                draft: draft
            )
            .presentationSizing(.form)
        }
    }
}

// MARK: - 共享枚举、试听控制器与工具函数

private enum AISettingsSectionTab: String, CaseIterable, Identifiable {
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

private enum AIRoleFocusField: Hashable {
    case recognition
    case authoring
    case critic
    case realtimeVoice
    case teaching
}

@MainActor
@Observable
private final class AIVoiceAuditionController {
    var isLoading = false
    var isPlaying = false
    var status: RealtimeVoiceAuditionPlayer.AuditionStatus?
    var installedLocalVoices: [LocalSpeechVoiceDescriptor] = []

    @ObservationIgnored private let player = RealtimeVoiceAuditionPlayer()

    func wireCallbacks() {
        player.onStateChanged = { [weak self] loading, playing, status in
            self?.isLoading = loading
            self?.isPlaying = playing
            if let status {
                self?.status = status
            }
        }
    }

    func refreshInstalledLocalVoicesAsync() async {
        let voices = await Task.detached(priority: .userInitiated) {
            LocalChineseVoiceSelector.installedChineseVoices()
        }.value
        installedLocalVoices = voices
    }

    func start(store: UnifiedAIServiceStore) {
        let binding = store.bindings.realtimeVoice
        player.preview(
            rawVoiceName: binding.voiceName,
            allowPaidCloudTTS: binding.allowPaidCloudTTS,
            store: store
        )
    }

    func stop() {
        player.stop(notify: false)
        isLoading = false
        isPlaying = false
    }

    func selectVoicePreset(_ rawVoiceName: String?, store: UnifiedAIServiceStore) {
        UISelectionFeedbackGenerator().selectionChanged()
        stop()
        store.updateRealtimeVoiceBinding { $0.voiceName = rawVoiceName }
        if let rawVoiceName, rawVoiceName.lowercased().hasPrefix("neutts:") {
            store.updateLocalVoiceBinding { $0.preferredNeuTTSVoiceID = rawVoiceName }
        }
    }
}

private enum AISettingsModelSuggestions {
    static func candidateModels(for profile: AIServiceProfile?) -> [String] {
        guard let profile else { return [] }
        return AIServiceProfile.dedupeModels(
            [profile.defaultModel] + profile.cachedModels + profile.provider.suggestedModels
        )
    }

    static func realtimeCandidateModels(for profile: AIServiceProfile?) -> [String] {
        guard let profile else { return [] }
        return AIServiceProfile.dedupeModels(
            [profile.defaultModel] + profile.cachedModels + profile.provider.suggestedModels + profile.provider.suggestedRealtimeVoiceModels
        )
    }
}

// MARK: - 顶栏粘性分段控制器 + 异常横幅 + Tab 路由

private struct AIStickyTopTabBar: View {
    @Bindable var store: UnifiedAIServiceStore
    @Binding var selectedTab: AISettingsSectionTab
    let isNarrowLayout: Bool
    let onAddBlank: () -> Void
    let onAddTemplate: (AIServicePresetTemplate) -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(AISettingsSectionTab.allCases) { tab in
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
                AIAddProviderMenu(onAddBlank: onAddBlank, onAddTemplate: onAddTemplate)

            case .preferences:
                EmptyView()
            }
        }
        .padding(.horizontal, isNarrowLayout ? 14 : 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
    }
}

private struct AIAddProviderMenu: View {
    let onAddBlank: () -> Void
    let onAddTemplate: (AIServicePresetTemplate) -> Void

    private let categories = ["常用服务", "国内服务", "更多服务", "本地服务"]

    var body: some View {
        Menu {
            Button(action: onAddBlank) {
                Text("自定义服务商…")
            }

            Divider()

            ForEach(categories, id: \.self) { category in
                Section(category) {
                    ForEach(AIServicePresetTemplate.catalog.filter { $0.category == category }) { tpl in
                        Button(tpl.name) {
                            onAddTemplate(tpl)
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
}

private struct AIAlertBannersView: View {
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var store: UnifiedAIServiceStore
    @Binding var statusBannerError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
    }
}

private struct AISettingsTabRouter: View {
    let selectedTab: AISettingsSectionTab
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var prefs: InkBridgePreferencesStore
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let visionClient: AIVisionClient
    let isNarrowLayout: Bool
    @Binding var editorDraft: UnifiedProfileEditorDraft?
    @Binding var statusBannerError: String?
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    var body: some View {
        switch selectedTab {
        case .models:
            AIModelsTabView(
                store: store,
                localVoiceModelStore: localVoiceModelStore,
                audition: audition,
                isNarrowLayout: isNarrowLayout,
                onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
            )
        case .providers:
            AIProvidersTabView(
                store: store,
                visionClient: visionClient,
                editorDraft: $editorDraft,
                statusBannerError: $statusBannerError
            )
        case .preferences:
            AIPreferencesTabView(
                coordinator: coordinator,
                prefs: prefs,
                store: store,
                localVoiceModelStore: localVoiceModelStore,
                audition: audition,
                isNarrowLayout: isNarrowLayout,
                onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
            )
        }
    }
}

// MARK: - 分段 1：「模型」（5 个独立角色行子视图）

private struct AIModelsTabView: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let isNarrowLayout: Bool
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    @State private var recognitionModelDraft = ""
    @State private var authoringModelDraft = ""
    @State private var criticModelDraft = ""
    @State private var realtimeVoiceModelDraft = ""
    @State private var teachingModelDraft = ""
    @FocusState private var focusedRoleField: AIRoleFocusField?

    var body: some View {
        VStack(spacing: 0) {
            AIRecognitionRoleRow(
                store: store,
                draft: $recognitionModelDraft,
                focusedField: $focusedRoleField,
                isNarrowLayout: isNarrowLayout,
                onCommit: { commitRecognitionModel($0) }
            )
            AIRowDivider()
            AIAuthoringRoleRow(
                store: store,
                draft: $authoringModelDraft,
                focusedField: $focusedRoleField,
                isNarrowLayout: isNarrowLayout,
                onCommit: { commitAuthoringModel($0) }
            )
            AIRowDivider()
            AICriticRoleRow(
                store: store,
                draft: $criticModelDraft,
                focusedField: $focusedRoleField,
                isNarrowLayout: isNarrowLayout,
                onCommit: { commitCriticModel($0) }
            )
            AIRowDivider()
            AIRealtimeVoiceRoleRow(
                store: store,
                localVoiceModelStore: localVoiceModelStore,
                audition: audition,
                draft: $realtimeVoiceModelDraft,
                focusedField: $focusedRoleField,
                isNarrowLayout: isNarrowLayout,
                onCommit: { commitRealtimeVoiceModel($0) },
                onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
            )
            AIRowDivider()
            AITeachingRoleRow(
                store: store,
                draft: $teachingModelDraft,
                focusedField: $focusedRoleField,
                isNarrowLayout: isNarrowLayout,
                onCommit: { commitTeachingModel($0) }
            )
        }
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.lineHairline, lineWidth: 1)
        )
        .onAppear {
            syncRoleModelDraftsFromStore()
        }
        .onDisappear {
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

    private func commitRoleModelDraft(for role: AIRoleFocusField) {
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
}

private struct AIRecognitionRoleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Binding var draft: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let isNarrowLayout: Bool
    let onCommit: (String) -> Void

    var body: some View {
        let boundProfile = store.resolvedRecognitionProfile()
        let models = AISettingsModelSuggestions.candidateModels(for: boundProfile)
        let enabled = store.bindings.recognition.isEnabled
        let liveModel = draft.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let warningText: String? = (boundProfile != nil && boundProfile?.provider.supportsNoteVision == false)
            ? "当前服务商协议不支持手写识别"
            : nil

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.aiSpark, size: 15, color: IBColor.aiCyan)
                Text("笔记识别")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if thinkingProfile.supportsThinkingControl {
                        AIRecognitionThinkingMenu(store: store, profile: thinkingProfile)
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
            }
            .frame(minHeight: 24)

            AIRoleProviderAndModelPair(
                store: store,
                isNarrowLayout: isNarrowLayout,
                selectedProfileID: boundProfile?.id,
                nilTitle: nil,
                pickerPlaceholder: "选择服务商",
                onSelectProfile: { pickedID in
                    store.updateRecognitionBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                },
                modelText: $draft,
                focusTag: .recognition,
                focusedField: focusedField,
                modelPlaceholder: boundProfile?.defaultModel ?? "模型名称",
                suggestions: models,
                onCommit: onCommit
            )
            .opacity(enabled ? 1.0 : 0.45)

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
}

private struct AIAuthoringRoleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Binding var draft: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let isNarrowLayout: Bool
    let onCommit: (String) -> Void

    var body: some View {
        let boundProfile = store.resolvedAuthoringProfile()
        let models = AISettingsModelSuggestions.candidateModels(for: boundProfile)

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.note, size: 15, color: IBColor.accent)
                Text("AI 开发")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .frame(minHeight: 24)

            AIRoleProviderAndModelPair(
                store: store,
                isNarrowLayout: isNarrowLayout,
                selectedProfileID: boundProfile?.id,
                nilTitle: nil,
                pickerPlaceholder: "选择服务商",
                onSelectProfile: { pickedID in
                    store.updateAuthoringBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                },
                modelText: $draft,
                focusTag: .authoring,
                focusedField: focusedField,
                modelPlaceholder: boundProfile?.defaultModel ?? "模型名称",
                suggestions: models,
                onCommit: onCommit
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AICriticRoleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Binding var draft: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let isNarrowLayout: Bool
    let onCommit: (String) -> Void

    var body: some View {
        let effectiveProfile = store.resolvedCriticProfile() ?? store.resolvedAuthoringProfile()
        let inheritedModel = store.resolvedAuthoringModel()
        let models = AISettingsModelSuggestions.candidateModels(for: effectiveProfile)

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.search, size: 15, color: IBColor.textSecondary)
                Text("视觉复检")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .frame(minHeight: 24)

            AIRoleProviderAndModelPair(
                store: store,
                isNarrowLayout: isNarrowLayout,
                selectedProfileID: store.bindings.critic.profileID,
                nilTitle: "跟随 AI 开发",
                pickerPlaceholder: "跟随 AI 开发",
                onSelectProfile: { pickedID in
                    store.updateCriticBinding { binding in
                        binding.profileID = pickedID
                        binding.modelOverride = nil
                    }
                },
                modelText: $draft,
                focusTag: .critic,
                focusedField: focusedField,
                modelPlaceholder: inheritedModel.isEmpty ? "模型名称" : inheritedModel,
                suggestions: models,
                onCommit: onCommit
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIRealtimeVoiceRoleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    @Binding var draft: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let isNarrowLayout: Bool
    let onCommit: (String) -> Void
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    @State private var showVoiceParamsPopover = false

    var body: some View {
        let binding = store.bindings.realtimeVoice
        let boundProfile = store.resolvedRealtimeVoiceProfile()
        let resolvedModel = store.resolvedRealtimeVoiceModel(for: boundProfile)
        let suggestions = AISettingsModelSuggestions.realtimeCandidateModels(for: boundProfile)

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.chat, size: 15, color: IBColor.aiCyan)
                Text("实时语音")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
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
                    AIVoiceParametersPopoverView(
                        store: store,
                        localVoiceModelStore: localVoiceModelStore,
                        audition: audition,
                        realtimeVoiceModelDraft: draft,
                        onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
                    )
                }
            }
            .frame(minHeight: 24)

            AIRoleProviderAndModelPair(
                store: store,
                isNarrowLayout: isNarrowLayout,
                selectedProfileID: binding.profileID,
                nilTitle: "自动",
                pickerPlaceholder: "自动",
                onSelectProfile: { pickedID in
                    store.updateRealtimeVoiceBinding { item in
                        item.profileID = pickedID
                        item.modelOverride = nil
                    }
                },
                modelText: $draft,
                focusTag: .realtimeVoice,
                focusedField: focusedField,
                modelPlaceholder: resolvedModel.isEmpty ? "模型名称" : resolvedModel,
                suggestions: suggestions,
                onCommit: onCommit
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AITeachingRoleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Binding var draft: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let isNarrowLayout: Bool
    let onCommit: (String) -> Void

    var body: some View {
        let binding = store.bindings.teaching
        let resolvedProfile = store.resolvedTeachingProfile()
        let resolvedModel = store.resolvedTeachingModel()
        let suggestions = AISettingsModelSuggestions.candidateModels(for: resolvedProfile)
        let liveModel: String = {
            if binding.followMode == .custom {
                let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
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

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 8) {
                InkBridgeIcon(.aiTutor, size: 15, color: IBColor.aiCyan)
                Text("AI 讲题")
                    .font(IBFont.subheadMedium)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if thinkingProfile.supportsThinkingControl {
                        AITeachingThinkingMenu(store: store, profile: thinkingProfile)
                    }
                    AITeachingProtocolMenu(store: store, current: binding.protocolPreference)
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
                AITeachingFollowModeBar(store: store, focusedField: focusedField)

                if binding.followMode == .custom {
                    AIRoleProviderAndModelPair(
                        store: store,
                        isNarrowLayout: isNarrowLayout,
                        selectedProfileID: binding.profileID ?? resolvedProfile?.id,
                        nilTitle: nil,
                        pickerPlaceholder: "选择服务商",
                        onSelectProfile: { pickedID in
                            store.updateTeachingBinding { item in
                                item.followMode = .custom
                                item.profileID = pickedID
                                item.modelOverride = nil
                            }
                        },
                        modelText: $draft,
                        focusTag: .teaching,
                        focusedField: focusedField,
                        modelPlaceholder: resolvedProfile?.defaultModel ?? "模型名称",
                        suggestions: suggestions,
                        onCommit: onCommit
                    )
                } else {
                    AITeachingInheritedSummaryRow(
                        store: store,
                        resolvedProfile: resolvedProfile,
                        resolvedModel: resolvedModel
                    )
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
}

private struct AITeachingFollowModeBar: View {
    @Bindable var store: UnifiedAIServiceStore
    var focusedField: FocusState<AIRoleFocusField?>.Binding

    private let options: [(title: String, mode: AITeachingModelFollowMode)] = [
        ("跟随笔记识别", .followRecognition),
        ("跟随实时语音", .followRealtimeVoice),
        ("自定义", .custom),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.mode) { option in
                let isSelected = store.bindings.teaching.followMode == option.mode
                Button {
                    guard store.bindings.teaching.followMode != option.mode else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    focusedField.wrappedValue = nil
                    store.updateTeachingBinding { item in
                        item.followMode = option.mode
                        if option.mode == .custom {
                            if item.profileID == nil {
                                item.profileID = store.resolvedRecognitionProfile()?.id ?? store.profiles.first?.id
                            }
                        } else {
                            item.modelOverride = nil
                        }
                    }
                } label: {
                    Text(option.title)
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
    }
}

private struct AITeachingInheritedSummaryRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let resolvedProfile: AIServiceProfile?
    let resolvedModel: String

    var body: some View {
        HStack(spacing: 8) {
            AIProviderStatusDot(store: store, profile: resolvedProfile, isAutoOption: false)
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
        .background(AIInputBoxBackground())
    }
}

private struct AITeachingThinkingMenu: View {
    @Bindable var store: UnifiedAIServiceStore
    let profile: AIModelThinkingProfile

    var body: some View {
        let current = profile.clamped(store.bindings.teaching.thinkingEffort)
        let levels = profile.recognitionPickerLevels
        let pillLabel = current == .auto ? "思考 · 自动" : "思考 · \(current.shortDisplayName)"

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
}

private struct AITeachingProtocolMenu: View {
    @Bindable var store: UnifiedAIServiceStore
    let current: AITeachingProtocolPreference

    var body: some View {
        Menu {
            ForEach(AITeachingProtocolPreference.allCases) { pref in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.updateTeachingBinding { $0.protocolPreference = pref }
                } label: {
                    if current == pref {
                        Label(Self.menuLabel(pref), systemImage: "checkmark")
                    } else {
                        Text(Self.menuLabel(pref))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("协议 · \(Self.menuLabel(current))")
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

    private static func menuLabel(_ pref: AITeachingProtocolPreference) -> String {
        switch pref {
        case .auto: return "自动"
        case .toolCall: return "工具调用"
        case .jsonlStream: return "流式文本"
        }
    }
}

private struct AIRecognitionThinkingMenu: View {
    @Bindable var store: UnifiedAIServiceStore
    let profile: AIModelThinkingProfile

    var body: some View {
        let current = profile.clamped(store.bindings.recognition.thinkingEffort)
        let levels = profile.recognitionPickerLevels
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
}

// MARK: - 独立轻量子组件：服务商选择 + 组合模型输入框（根治原 combinedModelField 24 alloca 溢出）

private struct AIRoleProviderAndModelPair: View {
    @Bindable var store: UnifiedAIServiceStore
    let isNarrowLayout: Bool
    let selectedProfileID: UUID?
    let nilTitle: String?
    let pickerPlaceholder: String
    let onSelectProfile: (UUID?) -> Void
    @Binding var modelText: String
    let focusTag: AIRoleFocusField
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let modelPlaceholder: String
    let suggestions: [String]
    let onCommit: (String) -> Void

    var body: some View {
        if isNarrowLayout {
            VStack(alignment: .leading, spacing: 8) {
                AIProviderPickerMenu(
                    store: store,
                    selectedID: selectedProfileID,
                    nilTitle: nilTitle,
                    placeholder: pickerPlaceholder,
                    onSelect: onSelectProfile
                )
                .frame(maxWidth: .infinity)

                AICombinedModelField(
                    text: $modelText,
                    focusTag: focusTag,
                    focusedField: focusedField,
                    placeholder: modelPlaceholder,
                    suggestions: suggestions,
                    onCommit: onCommit
                )
                .frame(maxWidth: .infinity)
            }
        } else {
            HStack(spacing: 8) {
                AIProviderPickerMenu(
                    store: store,
                    selectedID: selectedProfileID,
                    nilTitle: nilTitle,
                    placeholder: pickerPlaceholder,
                    onSelect: onSelectProfile
                )
                .frame(minWidth: 156, idealWidth: 188, maxWidth: 214)

                AICombinedModelField(
                    text: $modelText,
                    focusTag: focusTag,
                    focusedField: focusedField,
                    placeholder: modelPlaceholder,
                    suggestions: suggestions,
                    onCommit: onCommit
                )
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
    }
}

private struct AIProviderPickerMenu: View {
    @Bindable var store: UnifiedAIServiceStore
    let selectedID: UUID?
    let nilTitle: String?
    let placeholder: String
    let onSelect: (UUID?) -> Void

    var body: some View {
        let currentProfile = store.profile(id: selectedID)
        let title: String = {
            if let currentProfile {
                return AIProfileDisplayFormatter.displayName(for: currentProfile, in: store.profiles)
            }
            return nilTitle ?? placeholder
        }()
        let readyProfiles = store.profiles.filter { store.hasAPIKey(for: $0.id) || $0.auth == .none }
        let unconfiguredProfiles = store.profiles.filter { !store.hasAPIKey(for: $0.id) && $0.auth != .none }

        Menu {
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
                AIProviderStatusDot(store: store, profile: currentProfile, isAutoOption: nilTitle != nil && selectedID == nil)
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
            .background(AIInputBoxBackground())
        }
    }
}

/// 组合模型输入框：拆分内层输入与下拉菜单为独立子视图，避免深层泛型修饰符链撑爆 mangled type 与栈帧。
private struct AICombinedModelField: View {
    @Binding var text: String
    let focusTag: AIRoleFocusField
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let placeholder: String
    let suggestions: [String]
    let onCommit: (String) -> Void

    var body: some View {
        HStack(spacing: 0) {
            AICombinedModelTextField(
                text: $text,
                focusTag: focusTag,
                focusedField: focusedField,
                placeholder: placeholder,
                hasSuggestions: !suggestions.isEmpty,
                onCommit: onCommit
            )

            if !suggestions.isEmpty {
                Rectangle()
                    .fill(IBColor.lineHairline)
                    .frame(width: 1, height: 16)

                AICombinedModelSuggestionMenu(
                    text: $text,
                    focusedField: focusedField,
                    placeholder: placeholder,
                    suggestions: suggestions,
                    onCommit: onCommit
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .background(AIInputBoxBackground())
    }
}

private struct AICombinedModelTextField: View {
    @Binding var text: String
    let focusTag: AIRoleFocusField
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let placeholder: String
    let hasSuggestions: Bool
    let onCommit: (String) -> Void

    var body: some View {
        TextField(placeholder, text: $text)
            .font(IBFont.mono(12.5))
            .foregroundStyle(IBColor.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused(focusedField, equals: focusTag)
            .onSubmit { onCommit(text) }
            .padding(.leading, 10)
            .padding(.trailing, hasSuggestions ? 4 : 10)
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: 34)
    }
}

private struct AICombinedModelSuggestionMenu: View {
    @Binding var text: String
    var focusedField: FocusState<AIRoleFocusField?>.Binding
    let placeholder: String
    let suggestions: [String]
    let onCommit: (String) -> Void

    var body: some View {
        let currentValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Menu {
            ForEach(Array(suggestions.prefix(40)), id: \.self) { modelID in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    text = modelID
                    focusedField.wrappedValue = nil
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

// MARK: - 实时语音参数 Popover（独立子视图）

private struct AIVoiceParametersPopoverView: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let realtimeVoiceModelDraft: String
    var onNavigateToLocalVoiceSettings: (() -> Void)?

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

    var body: some View {
        let thinkingProfile = resolvedLiveRealtimeThinkingProfile()
        VStack(alignment: .leading, spacing: 12) {
            AIVoicePopoverTransportRow(store: store)
            AIVoicePopoverThinkingRow(store: store, thinkingProfile: thinkingProfile)
            AIRowDivider()
            HStack(spacing: 8) {
                Text("语音音色")
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer(minLength: 6)
                AIVoicePickerMenu(store: store, audition: audition, compact: true)
                AIVoiceAuditionButton(store: store, audition: audition, compact: true)
            }
            AICompactLocalVoiceStatusRow(
                store: store,
                localVoiceModelStore: localVoiceModelStore,
                compact: true,
                onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
            )
            if let status = audition.status {
                AIVoiceAuditionStatusCaption(status: status, isPlaying: audition.isPlaying)
            }
            AIVoicePopoverTogglesBlock(store: store, audition: audition)
        }
        .padding(14)
        .frame(width: 304)
        .background(IBColor.surface)
    }
}

private struct AIVoicePopoverTransportRow: View {
    @Bindable var store: UnifiedAIServiceStore

    var body: some View {
        let binding = store.bindings.realtimeVoice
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
                .background(AIInputBoxBackground())
            }
        }
    }
}

private struct AIVoicePopoverThinkingRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let thinkingProfile: AIModelThinkingProfile

    var body: some View {
        let binding = store.bindings.realtimeVoice
        let activeLevel = thinkingProfile.effectiveRealtimeLevel(for: binding.thinkingEffort.asThinkingLevel)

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
                        .background(AIInputBoxBackground())
                    }
                }
            } else {
                Text("当前模型不支持")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
            }
        }
    }
}

private struct AIVoicePopoverTogglesBlock: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AIVoiceCompactToggleRow(
                title: "允许付费 API 语音",
                isOn: Binding(
                    get: { store.bindings.realtimeVoice.allowPaidCloudTTS },
                    set: { val in
                        audition.stop()
                        store.updateRealtimeVoiceBinding { $0.allowPaidCloudTTS = val }
                    }
                )
            )
            AIRowDivider()
            AIVoiceCompactToggleRow(
                title: "实时字幕",
                isOn: Binding(
                    get: { store.bindings.realtimeVoice.showSubtitles },
                    set: { val in store.updateRealtimeVoiceBinding { $0.showSubtitles = val } }
                )
            )
            AIVoiceCompactToggleRow(
                title: "语音播报",
                isOn: Binding(
                    get: { store.bindings.realtimeVoice.enableVoicePlayback },
                    set: { val in store.updateRealtimeVoiceBinding { $0.enableVoicePlayback = val } }
                )
            )
            AIVoiceCompactToggleRow(
                title: "插话打断",
                isOn: Binding(
                    get: { store.bindings.realtimeVoice.enableBargeIn },
                    set: { val in store.updateRealtimeVoiceBinding { $0.enableBargeIn = val } }
                )
            )
        }
    }
}

private struct AIVoiceCompactToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.82)
                .fixedSize()
        }
    }
}

// MARK: - 分段 2：「服务商」（独立列表与行视图）

private struct AIProvidersTabView: View {
    @Bindable var store: UnifiedAIServiceStore
    let visionClient: AIVisionClient
    @Binding var editorDraft: UnifiedProfileEditorDraft?
    @Binding var statusBannerError: String?

    @State private var pendingDeletion: AIServiceProfile?
    @State private var testingProfileIDs: Set<UUID> = []
    @State private var testResults: [UUID: AIConnectionTestResult] = [:]
    @State private var discoveringProfileIDs: Set<UUID> = []
    @State private var discoveryBanner: (profileID: UUID, message: String, isError: Bool)?
    @State private var discoveredPickerProfileID: UUID?
    @State private var discoveredModels: [AIDiscoveredModel] = []
    @State private var modelFilterText = ""
    @State private var activeTasks: [UUID: Task<Void, Never>] = [:]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(store.profiles.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    AIRowDivider()
                }
                AIProviderRowView(
                    store: store,
                    profile: item,
                    isBusy: testingProfileIDs.contains(item.id) || discoveringProfileIDs.contains(item.id),
                    testResult: testResults[item.id],
                    discoveryBanner: (discoveryBanner?.profileID == item.id) ? discoveryBanner : nil,
                    showDiscoveredPicker: discoveredPickerProfileID == item.id && !discoveredModels.isEmpty,
                    discoveredModels: discoveredModels,
                    modelFilterText: $modelFilterText,
                    onEdit: { editorDraft = UnifiedProfileEditorDraft(existing: item, store: store) },
                    onTest: { runConnectionTest(for: item) },
                    onDiscover: { runModelDiscovery(for: item) },
                    onRequestDelete: { pendingDeletion = item },
                    onDismissTestResult: { testResults.removeValue(forKey: item.id) },
                    onDismissDiscoveryBanner: { discoveryBanner = nil },
                    onCollapseDiscoveredPicker: { discoveredPickerProfileID = nil }
                )
            }
        }
        .frame(maxWidth: .infinity)
        .background(IBColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.lineHairline, lineWidth: 1)
        )
        .onDisappear {
            cancelAllTransientTasks()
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
    }
}

private struct AIProviderRowView: View {
    @Bindable var store: UnifiedAIServiceStore
    let profile: AIServiceProfile
    let isBusy: Bool
    let testResult: AIConnectionTestResult?
    let discoveryBanner: (profileID: UUID, message: String, isError: Bool)?
    let showDiscoveredPicker: Bool
    let discoveredModels: [AIDiscoveredModel]
    @Binding var modelFilterText: String
    let onEdit: () -> Void
    let onTest: () -> Void
    let onDiscover: () -> Void
    let onRequestDelete: () -> Void
    let onDismissTestResult: () -> Void
    let onDismissDiscoveryBanner: () -> Void
    let onCollapseDiscoveredPicker: () -> Void

    private var roleLabels: [String] {
        var tags: [String] = []
        if store.bindings.recognition.profileID == profile.id { tags.append("识别") }
        if store.bindings.authoring.profileID == profile.id { tags.append("开发") }
        if store.bindings.critic.profileID == profile.id { tags.append("复检") }
        if store.bindings.realtimeVoice.profileID == profile.id { tags.append("语音") }
        if store.bindings.teaching.followMode == .custom && store.bindings.teaching.profileID == profile.id {
            tags.append("讲题")
        }
        return tags
    }

    var body: some View {
        let hasKey = store.hasAPIKey(for: profile.id)
        let isReady = hasKey || profile.auth == .none
        let title = AIProfileDisplayFormatter.displayName(for: profile, in: store.profiles)
        let subtitle = AIProfileDisplayFormatter.subtitle(for: profile, in: store.profiles, hasKey: hasKey)
        let roles = roleLabels

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onEdit) {
                    HStack(alignment: .center, spacing: 10) {
                        AIStatusCircle(isReady: isReady)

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
                        AIProviderActionMenuItems(
                            canDelete: store.profiles.count > 1,
                            onTest: onTest,
                            onDiscover: onDiscover,
                            onEdit: onEdit,
                            onRequestDelete: onRequestDelete
                        )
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

            if let res = testResult {
                AIProviderTestResultBanner(result: res, onDismiss: onDismissTestResult)
            }

            if let banner = discoveryBanner {
                AIProviderDiscoveryBanner(message: banner.message, isError: banner.isError, onDismiss: onDismissDiscoveryBanner)
            }

            if showDiscoveredPicker {
                AIDiscoveredModelsPickerView(
                    store: store,
                    profile: profile,
                    discoveredModels: discoveredModels,
                    modelFilterText: $modelFilterText,
                    onCollapse: onCollapseDiscoveredPicker
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            AIProviderActionMenuItems(
                canDelete: store.profiles.count > 1,
                onTest: onTest,
                onDiscover: onDiscover,
                onEdit: onEdit,
                onRequestDelete: onRequestDelete
            )
        }
    }
}

private struct AIProviderActionMenuItems: View {
    let canDelete: Bool
    let onTest: () -> Void
    let onDiscover: () -> Void
    let onEdit: () -> Void
    let onRequestDelete: () -> Void

    var body: some View {
        Button(action: onTest) { Text("测试连接") }
        Button(action: onDiscover) { Text("拉取模型列表") }
        Button(action: onEdit) { Text("编辑") }
        if canDelete {
            Divider()
            Button(role: .destructive, action: onRequestDelete) { Text("删除") }
        }
    }
}

private struct AIProviderTestResultBanner: View {
    let result: AIConnectionTestResult
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            InkBridgeIcon(
                result.isReachable ? .check : .close,
                size: 12,
                color: result.isReachable ? IBColor.success : IBColor.danger
            )
            .padding(.top, 2)
            Text(result.detail)
                .font(IBFont.caption2)
                .foregroundStyle(result.isReachable ? IBColor.success : IBColor.danger)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                .fill(result.isReachable ? IBColor.successSoft : IBColor.dangerSoft)
        )
    }
}

private struct AIProviderDiscoveryBanner: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            InkBridgeIcon(
                isError ? .close : .check,
                size: 12,
                color: isError ? IBColor.warning : IBColor.success
            )
            .padding(.top, 2)
            Text(message)
                .font(IBFont.caption2)
                .foregroundStyle(isError ? IBColor.textSecondary : IBColor.success)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                InkBridgeIcon(.close, size: 10, color: IBColor.textTertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct AIDiscoveredModelsPickerView: View {
    @Bindable var store: UnifiedAIServiceStore
    let profile: AIServiceProfile
    let discoveredModels: [AIDiscoveredModel]
    @Binding var modelFilterText: String
    let onCollapse: () -> Void

    var body: some View {
        let keyword = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = keyword.isEmpty ? discoveredModels : discoveredModels.filter {
            $0.id.lowercased().contains(keyword) || $0.displayName.lowercased().contains(keyword)
        }

        VStack(alignment: .leading, spacing: 6) {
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
                Button("收起", action: onCollapse)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textSecondary)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(AIInputBoxBackground())

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 4) {
                    ForEach(Array(filtered.prefix(60))) { model in
                        AIDiscoveredModelAssignmentRow(store: store, profileID: profile.id, modelID: model.id)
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
}

private struct AIDiscoveredModelAssignmentRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let profileID: UUID
    let modelID: String

    var body: some View {
        HStack(spacing: 8) {
            Text(modelID)
                .font(IBFont.mono(11.5))
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button("识别") {
                store.updateRecognitionBinding {
                    $0.profileID = profileID
                    $0.modelOverride = modelID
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
                    $0.profileID = profileID
                    $0.modelOverride = modelID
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
                    $0.profileID = profileID
                    $0.modelOverride = modelID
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
                    $0.profileID = profileID
                    $0.modelOverride = modelID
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

// MARK: - 分段 3：「偏好」（3 个独立分组子视图）

private struct AIPreferencesTabView: View {
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var prefs: InkBridgePreferencesStore
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let isNarrowLayout: Bool
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AIRecognitionPreferencesGroup(
                coordinator: coordinator,
                prefs: prefs,
                store: store,
                isNarrowLayout: isNarrowLayout
            )
            AIRealtimeVoicePreferencesGroup(
                store: store,
                localVoiceModelStore: localVoiceModelStore,
                audition: audition,
                isNarrowLayout: isNarrowLayout,
                onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
            )
            AISystemPromptGroup(store: store)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIRecognitionPreferencesGroup: View {
    @Bindable var coordinator: AIInkCaptureCoordinator
    @Bindable var prefs: InkBridgePreferencesStore
    @Bindable var store: UnifiedAIServiceStore
    let isNarrowLayout: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("笔记识别")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                AIFormRow(label: "触发方式", isNarrowLayout: isNarrowLayout) {
                    HStack(spacing: 2) {
                        AISegmentPill(title: "停笔自动", isSelected: store.bindings.recognition.triggerMode == .autoAfterPause) {
                            store.updateRecognitionBinding { $0.triggerMode = .autoAfterPause }
                        }
                        AISegmentPill(title: "仅手动", isSelected: store.bindings.recognition.triggerMode == .manualOnly) {
                            store.updateRecognitionBinding { $0.triggerMode = .manualOnly }
                        }
                    }
                    .padding(2)
                    .background(AISegmentedTrackBackground())
                }

                if store.bindings.recognition.triggerMode == .autoAfterPause {
                    AIRowDivider()
                    AIFormRow(label: "停顿等待", isNarrowLayout: isNarrowLayout) {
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

                AIRowDivider()

                AIFormRow(label: "默认输出", isNarrowLayout: isNarrowLayout) {
                    HStack(spacing: 2) {
                        AISegmentPill(title: "极简", isSelected: store.bindings.recognition.defaultTaskMode == .concise) {
                            store.updateRecognitionBinding { $0.defaultTaskMode = .concise }
                            coordinator.selectedTaskMode = .concise
                        }
                        AISegmentPill(title: "仅画图", isSelected: store.bindings.recognition.defaultTaskMode == .plotOnly) {
                            store.updateRecognitionBinding { $0.defaultTaskMode = .plotOnly }
                            coordinator.selectedTaskMode = .plotOnly
                        }
                        AISegmentPill(title: "详解", isSelected: store.bindings.recognition.defaultTaskMode == .detailed) {
                            store.updateRecognitionBinding { $0.defaultTaskMode = .detailed }
                            coordinator.selectedTaskMode = .detailed
                        }
                    }
                    .padding(2)
                    .background(AISegmentedTrackBackground())
                }

                AIRowDivider()

                AIRecognitionThinkingControlRow(store: store, isNarrowLayout: isNarrowLayout)

                AIRowDivider()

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
}

private struct AIRecognitionThinkingControlRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let isNarrowLayout: Bool

    var body: some View {
        let recThinkingProfile = store.resolvedRecognitionThinkingProfile()
        AIFormRow(label: "思考强度", isNarrowLayout: isNarrowLayout) {
            if recThinkingProfile.supportsThinkingControl {
                let levels = recThinkingProfile.recognitionPickerLevels
                let current = recThinkingProfile.clamped(store.bindings.recognition.thinkingEffort)
                if levels.count <= 5 {
                    HStack(spacing: 2) {
                        ForEach(levels) { level in
                            AISegmentPill(title: level.shortDisplayName, isSelected: current == level) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                store.updateRecognitionBinding { $0.thinkingEffort = level }
                            }
                        }
                    }
                    .padding(2)
                    .background(AISegmentedTrackBackground())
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
                        .background(AIInputBoxBackground())
                    }
                }
            } else {
                Text("当前模型不支持思考调节")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

private struct AIRealtimeVoicePreferencesGroup: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let isNarrowLayout: Bool
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    var body: some View {
        let binding = store.bindings.realtimeVoice
        VStack(alignment: .leading, spacing: 8) {
            Text("实时语音")
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                AIFormRow(label: "传输协议", isNarrowLayout: isNarrowLayout) {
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
                        .background(AIInputBoxBackground())
                    }
                }

                AIRowDivider()

                AIRealtimeThinkingControlRow(store: store, isNarrowLayout: isNarrowLayout)

                AIRowDivider()

                AIRealtimeVoiceSelectionBlock(
                    store: store,
                    localVoiceModelStore: localVoiceModelStore,
                    audition: audition,
                    isNarrowLayout: isNarrowLayout
                )

                AIRowDivider()

                AICompactLocalVoiceStatusRow(
                    store: store,
                    localVoiceModelStore: localVoiceModelStore,
                    compact: false,
                    onNavigateToLocalVoiceSettings: onNavigateToLocalVoiceSettings
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                AIRowDivider()

                AIPaidCloudVoiceToggleRow(store: store, audition: audition)

                AIRowDivider()
                AIPreferenceToggleRow(title: "实时字幕", isOn: Binding(
                    get: { store.bindings.realtimeVoice.showSubtitles },
                    set: { val in store.updateRealtimeVoiceBinding { $0.showSubtitles = val } }
                ))
                AIRowDivider()
                AIPreferenceToggleRow(title: "语音播报", isOn: Binding(
                    get: { store.bindings.realtimeVoice.enableVoicePlayback },
                    set: { val in store.updateRealtimeVoiceBinding { $0.enableVoicePlayback = val } }
                ))
                AIRowDivider()
                AIPreferenceToggleRow(title: "插话打断", isOn: Binding(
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
}

private struct AIRealtimeThinkingControlRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let isNarrowLayout: Bool

    var body: some View {
        let binding = store.bindings.realtimeVoice
        let voiceThinkingProfile = store.resolvedRealtimeVoiceThinkingProfile()

        AIFormRow(label: "思考强度", isNarrowLayout: isNarrowLayout) {
            if voiceThinkingProfile.supportsThinkingControl {
                let levels = voiceThinkingProfile.realtimePickerLevels
                let active = voiceThinkingProfile.effectiveRealtimeLevel(for: binding.thinkingEffort.asThinkingLevel)
                if levels.count <= 5 {
                    HStack(spacing: 2) {
                        ForEach(levels) { level in
                            AISegmentPill(title: level.shortDisplayName, isSelected: active == level) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                store.updateRealtimeVoiceBinding { $0.thinkingEffort = AIRealtimeThinkingEffort.from(level) }
                            }
                        }
                    }
                    .padding(2)
                    .background(AISegmentedTrackBackground())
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
                        .background(AIInputBoxBackground())
                    }
                }
            } else {
                Text("当前模型不支持思考调节")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

private struct AIRealtimeVoiceSelectionBlock: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let audition: AIVoiceAuditionController
    let isNarrowLayout: Bool

    var body: some View {
        let binding = store.bindings.realtimeVoice
        VStack(alignment: .leading, spacing: 6) {
            AIFormRow(label: "语音音色", isNarrowLayout: isNarrowLayout) {
                HStack(spacing: 8) {
                    AIVoicePickerMenu(store: store, audition: audition, compact: false)
                        .frame(minWidth: 0, maxWidth: .infinity)
                    AIVoiceAuditionButton(store: store, audition: audition, compact: false)
                }
            }

            if let status = audition.status {
                AIVoiceAuditionStatusCaption(status: status, isPlaying: audition.isPlaying)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            } else if !binding.allowPaidCloudTTS
                        && !(store.bindings.localVoice.preferLocalNeuTTS && localVoiceModelStore.isInstalled(.neuTTSMiniCore))
                        && !audition.installedLocalVoices.isEmpty
                        && !LocalChineseVoiceSelector.hasHighQualityChineseVoice(in: audition.installedLocalVoices) {
                Text("建议前往「设置 → 离线语音」下载 NeuTTS Mini 1 核心语音包（78.5 MB）以获得清晰本地中文与字母读音。")
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 9)
            }
        }
    }
}

private struct AIPaidCloudVoiceToggleRow: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController

    private var subtitle: String {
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

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("允许使用付费 API 语音")
                    .font(IBFont.footnote)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.textPrimary)
                Text(subtitle)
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
                        audition.stop()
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
    }
}

private struct AIPreferenceToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
                .font(IBFont.footnote)
                .fontWeight(.medium)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct AISystemPromptGroup: View {
    @Bindable var store: UnifiedAIServiceStore
    @State private var promptExpanded = false

    var body: some View {
        let isDefaultPrompt = store.bindings.recognition.systemPrompt == AIConfiguration.defaultSystemPrompt
        VStack(alignment: .leading, spacing: 8) {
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
                    AIRowDivider()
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
                        .background(AIInputBoxBackground())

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
}

// MARK: - 实时语音音色选择、试听按钮与本地状态提示（独立叶视图）

private struct AICompactLocalVoiceStatusRow: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var localVoiceModelStore: LocalVoiceModelStore
    let compact: Bool
    var onNavigateToLocalVoiceSettings: (() -> Void)?

    var body: some View {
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

        HStack(spacing: 6) {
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
}

private struct AIVoicePickerMenu: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController
    let compact: Bool

    var body: some View {
        let binding = store.bindings.realtimeVoice
        let allowPaid = binding.allowPaidCloudTTS
        let currentSelection = NeuralTTSVoiceSelection.parse(binding.voiceName)
        let currentTitle = NeuralTTSVoiceSelection.displayTitle(
            for: binding.voiceName,
            allowPaidCloudTTS: allowPaid,
            installedVoices: audition.installedLocalVoices
        )
        let highQualityLocal = audition.installedLocalVoices.filter(\.isHighQuality)
        let availableCloudProviders = Set(
            allowPaid ? RealtimeTransportFactory.resolveCloudTTSCredentials(from: store).map(\.provider) : []
        )

        Menu {
            AIVoicePickerFreeSections(
                store: store,
                audition: audition,
                allowPaid: allowPaid,
                currentSelection: currentSelection,
                highQualityLocal: highQualityLocal
            )

            if allowPaid {
                AIVoicePickerPaidSections(
                    store: store,
                    audition: audition,
                    currentSelection: currentSelection,
                    availableCloudProviders: availableCloudProviders
                )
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
            .background(AIInputBoxBackground())
        }
    }
}

private struct AIVoicePickerFreeSections: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController
    let allowPaid: Bool
    let currentSelection: NeuralTTSVoiceSelection
    let highQualityLocal: [LocalSpeechVoiceDescriptor]

    var body: some View {
        Section("免费本地人声（NeuTTS 离线优先 · 零 API 费用）") {
            ForEach(NeuralTTSVoicePreset.freePresets) { preset in
                let isSelected: Bool = {
                    if preset.id == "auto" {
                        return currentSelection == .auto || (!allowPaid && currentSelection.isExplicitlyPaidCloud)
                    }
                    return currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                }()
                Button {
                    audition.selectVoicePreset(preset.id == "auto" ? nil : preset.id, store: store)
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
                ForEach(Array(highQualityLocal.prefix(8))) { local in
                    let stored = "system-id:\(local.identifier)"
                    let isSelected = (currentSelection == .systemVoiceIdentifier(local.identifier))
                    Button {
                        audition.selectVoicePreset(stored, store: store)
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
    }
}

private struct AIVoicePickerPaidSections: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController
    let currentSelection: NeuralTTSVoiceSelection
    let availableCloudProviders: Set<NeuralTTSProviderKind>

    var body: some View {
        providerSection(
            provider: .gemini,
            readyTitle: "Gemini 神经人声（已就绪 · 付费）",
            missingTitle: "Gemini 神经人声（需配置 Gemini 密钥）"
        )
        providerSection(
            provider: .openAI,
            readyTitle: "OpenAI 神经人声（已就绪 · 付费）",
            missingTitle: "OpenAI 神经人声（需配置 OpenAI 密钥）"
        )
        providerSection(
            provider: .deepSeek,
            readyTitle: "DeepSeek 神经人声（已就绪 · 付费）",
            missingTitle: "DeepSeek 神经人声（需配置 DeepSeek 密钥）"
        )
    }

    private func providerSection(
        provider: NeuralTTSProviderKind,
        readyTitle: String,
        missingTitle: String
    ) -> some View {
        let presets = NeuralTTSVoicePreset.paidCloudPresets.filter { $0.provider == provider }
        return Section(availableCloudProviders.contains(provider) ? readyTitle : missingTitle) {
            ForEach(presets) { preset in
                let isSelected = currentSelection == NeuralTTSVoiceSelection.parse(preset.id)
                Button {
                    audition.selectVoicePreset(preset.id, store: store)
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
}

private struct AIVoiceAuditionButton: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: AIVoiceAuditionController
    let compact: Bool

    var body: some View {
        let active = audition.isLoading || audition.isPlaying
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if active {
                audition.stop()
            } else {
                audition.start(store: store)
            }
        } label: {
            HStack(spacing: 5) {
                if audition.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    VoiceAuditionGlyph(isStop: audition.isPlaying)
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
}

private struct AIVoiceAuditionStatusCaption: View {
    let status: RealtimeVoiceAuditionPlayer.AuditionStatus
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.isError ? IBColor.danger : (isPlaying ? IBColor.success : IBColor.accent))
                .frame(width: 6, height: 6)
            Text(status.detail.isEmpty ? status.engineLabel : "\(status.engineLabel) · \(status.detail)")
                .font(IBFont.caption2)
                .foregroundStyle(status.isError ? IBColor.danger : IBColor.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 通用轻量基础构件

private struct AIFormRow<Content: View>: View {
    let label: String
    let isNarrowLayout: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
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
}

private struct AISegmentPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
}

private struct AISegmentedTrackBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: IBRadius.md)
            .fill(IBColor.surfaceSunken)
            .overlay(RoundedRectangle(cornerRadius: IBRadius.md).stroke(IBColor.lineHairline, lineWidth: 1))
    }
}

private struct AIInputBoxBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
    }
}

private struct AIRowDivider: View {
    var body: some View {
        Rectangle().fill(IBColor.line).frame(height: 1)
    }
}

private struct AIProviderStatusDot: View {
    @Bindable var store: UnifiedAIServiceStore
    let profile: AIServiceProfile?
    let isAutoOption: Bool

    var body: some View {
        if isAutoOption {
            Circle()
                .fill(IBColor.textTertiary)
                .frame(width: 6, height: 6)
        } else if let profile {
            let ready = store.hasAPIKey(for: profile.id) || profile.auth == .none
            AIStatusCircle(isReady: ready, size: 6)
        } else {
            AIStatusCircle(isReady: false, size: 6)
        }
    }
}

private struct AIStatusCircle: View {
    let isReady: Bool
    var size: CGFloat = 7

    var body: some View {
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

// MARK: - 添加 / 编辑服务商表单（4 个独立 Section 子视图，消除原 2,382 B mangled type 与 26 alloca）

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
                UnifiedProfileBasicInfoSection(draft: $draft, isValidURL: isValidURL)

                if draft.auth != .none {
                    UnifiedProfileAPIKeySection(
                        draft: draft,
                        apiKeyInput: $apiKeyInput,
                        revealKey: $revealKey,
                        removeSavedKey: $removeSavedKey
                    )
                }

                UnifiedProfileDefaultModelSection(
                    draft: $draft,
                    isValidURL: isValidURL,
                    isDiscovering: isDiscovering,
                    discoveredModels: discoveredModels,
                    isTesting: isTesting,
                    testResult: testResult,
                    onDiscover: { runDiscoveryInSheet() },
                    onTest: { runTestInSheet() }
                )

                UnifiedProfileAdvancedSection(
                    draft: $draft,
                    showAdvancedPaths: $showAdvancedPaths
                )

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

private struct UnifiedProfileBasicInfoSection: View {
    @Binding var draft: UnifiedProfileEditorDraft
    let isValidURL: Bool

    var body: some View {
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
    }
}

private struct UnifiedProfileAPIKeySection: View {
    let draft: UnifiedProfileEditorDraft
    @Binding var apiKeyInput: String
    @Binding var revealKey: Bool
    @Binding var removeSavedKey: Bool

    private var keyPlaceholder: String {
        draft.hasExistingKey && !removeSavedKey ? "已保存，留空沿用或输入新密钥" : "粘贴 API Key"
    }

    var body: some View {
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
}

private struct UnifiedProfileDefaultModelSection: View {
    @Binding var draft: UnifiedProfileEditorDraft
    let isValidURL: Bool
    let isDiscovering: Bool
    let discoveredModels: [AIDiscoveredModel]
    let isTesting: Bool
    let testResult: AIConnectionTestResult?
    let onDiscover: () -> Void
    let onTest: () -> Void

    var body: some View {
        Section("默认模型") {
            HStack(spacing: 8) {
                TextField(draft.provider.defaultModel, text: $draft.defaultModel)
                    .font(IBFont.mono(13))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button(isDiscovering ? "拉取中…" : "拉取", action: onDiscover)
                    .buttonStyle(.borderless)
                    .disabled(!isValidURL || isDiscovering)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if !discoveredModels.isEmpty {
                Picker("可选模型", selection: $draft.defaultModel) {
                    ForEach(Array(discoveredModels.prefix(40))) { model in
                        Text(model.id)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .tag(model.id)
                    }
                }
                .pickerStyle(.menu)
            }

            Button(isTesting ? "正在测试…" : "测试连接", action: onTest)
                .disabled(!isValidURL || isTesting)

            if let res = testResult {
                Text(res.detail)
                    .font(IBFont.caption)
                    .foregroundStyle(res.isReachable ? IBColor.success : IBColor.danger)
            }
        }
    }
}

private struct UnifiedProfileAdvancedSection: View {
    @Binding var draft: UnifiedProfileEditorDraft
    @Binding var showAdvancedPaths: Bool

    var body: some View {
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
    }
}
