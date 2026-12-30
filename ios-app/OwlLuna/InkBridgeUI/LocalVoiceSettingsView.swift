import InkBridgeKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - LocalVoiceSettingsView（离线语音引擎与模型管理设置页）

/// 墨页本地端侧语音引擎设置视图：
/// - 统一管理 NeuTTS Mini 1（播报）与 SenseVoice-Small（抗口音识别）的启用开关、权重下载/校验/导入/清理、音色试听与语言偏好；
/// - 严格沿用 `IBColor` / `IBFont` / `IBRadius` 低堆叠分组列表规范，零 emoji、零装饰噪音；
/// - 所有模型状态直接绑定 `LocalVoiceModelStore.shared`，所有偏好与 HF Keychain Token 直接绑定 `UnifiedAIServiceStore.shared`。
struct LocalVoiceSettingsView: View {
    typealias AuditionHandler = @MainActor (_ voiceID: String, _ sampleText: String) async throws -> String?

    /// 供 App 启动或集成层注册全局 NeuTTS 试听回调（无需改写 `InkBridgeSettingsModalView` 即可接入真实试听）。
    @MainActor static var defaultAuditionHandler: AuditionHandler?
    @MainActor static var defaultStopAuditionHandler: (@MainActor () -> Void)?

    fileprivate static let auditionSampleText = "你好，在三角形 ABC 中，已知 f(x) 等于 2x 加 3F，求点 F 到线段 AB 的距离。"

    @Bindable var store: UnifiedAIServiceStore
    @Bindable var modelStore: LocalVoiceModelStore
    var onAuditionVoice: AuditionHandler?
    var onStopAudition: (@MainActor () -> Void)?

    @State private var viewportWidth: CGFloat = 560
    @State private var showAdvancedOptions = false
    @State private var isImportingFolder = false
    @State private var pendingImportModelID: LocalVoiceModelID?
    @State private var pendingDeleteModelID: LocalVoiceModelID?
    @State private var operationErrorMessage: String?
    @State private var auditionController = LocalVoiceAuditionController()

    private var isNarrowLayout: Bool { viewportWidth < 460 }

    init(
        store: UnifiedAIServiceStore = .shared,
        modelStore: LocalVoiceModelStore = .shared,
        onAuditionVoice: AuditionHandler? = nil,
        onStopAudition: (@MainActor () -> Void)? = nil
    ) {
        self.store = store
        self.modelStore = modelStore
        self.onAuditionVoice = onAuditionVoice
        self.onStopAudition = onStopAudition
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                if let errorText = operationErrorMessage, !errorText.isEmpty {
                    LocalVoiceInlineErrorBanner(message: errorText) {
                        operationErrorMessage = nil
                    }
                }

                LocalVoiceTTSSectionView(
                    store: store,
                    modelStore: modelStore,
                    audition: auditionController,
                    isNarrowLayout: isNarrowLayout,
                    onDownload: { startDownload($0) },
                    onImport: { beginImport($0) },
                    onRequestDelete: { pendingDeleteModelID = $0 },
                    onToggleAudition: { toggleAudition() },
                    onStopAudition: { stopAudition() }
                )

                LocalVoiceASRSectionView(
                    store: store,
                    modelStore: modelStore,
                    isNarrowLayout: isNarrowLayout,
                    onDownload: { startDownload($0) },
                    onImport: { beginImport($0) },
                    onRequestDelete: { pendingDeleteModelID = $0 }
                )

                LocalVoiceAdvancedOptionsSectionView(
                    store: store,
                    modelStore: modelStore,
                    isExpanded: $showAdvancedOptions,
                    isNarrowLayout: isNarrowLayout
                )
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
            modelStore.refreshStatuses()
        }
        .onDisappear {
            stopAudition()
        }
        .fileImporter(
            isPresented: $isImportingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            handleFolderImportResult(result)
        }
        .alert(
            "删除本地语音模型",
            isPresented: Binding(
                get: { pendingDeleteModelID != nil },
                set: { if !$0 { pendingDeleteModelID = nil } }
            ),
            presenting: pendingDeleteModelID
        ) { modelID in
            Button("取消", role: .cancel) {
                pendingDeleteModelID = nil
            }
            Button("确认删除", role: .destructive) {
                performDelete(modelID)
            }
        } message: { modelID in
            Text(Self.deleteConfirmationMessage(for: modelID))
        }
    }

    // MARK: - 操作逻辑

    private func beginImport(_ modelID: LocalVoiceModelID) {
        pendingImportModelID = modelID
        isImportingFolder = true
    }

    private func startDownload(_ modelID: LocalVoiceModelID) {
        operationErrorMessage = nil
        let source = store.bindings.localVoice.effectiveDownloadSource
        Task { @MainActor in
            do {
                _ = try await modelStore.download(modelID, source: source)
            } catch let voiceError as LocalVoiceError {
                if voiceError == .cancelled { return }
                if case .authenticationRequired = voiceError {
                    withAnimation(IBMotion.easeFast) {
                        showAdvancedOptions = true
                    }
                }
            } catch {
                // 失败详情已写入 `modelStore.statuses[modelID]`
            }
        }
    }

    private func handleFolderImportResult(_ result: Result<[URL], Error>) {
        guard let modelID = pendingImportModelID else { return }
        pendingImportModelID = nil
        operationErrorMessage = nil

        switch result {
        case .failure(let error):
            operationErrorMessage = "无法打开本地文件夹：\(error.localizedDescription)"
        case .success(let urls):
            guard let folderURL = urls.first else { return }
            Task { @MainActor in
                let scoped = folderURL.startAccessingSecurityScopedResource()
                defer {
                    if scoped { folderURL.stopAccessingSecurityScopedResource() }
                }
                do {
                    _ = try await modelStore.importLocalModel(modelID, from: folderURL)
                } catch {
                    // 失败详情已由 `modelStore` 写入该模型状态行
                }
            }
        }
    }

    private func performDelete(_ modelID: LocalVoiceModelID) {
        pendingDeleteModelID = nil
        operationErrorMessage = nil
        if modelID.kind == .tts {
            stopAudition()
        }
        do {
            try modelStore.deleteModel(modelID)
        } catch {
            operationErrorMessage = "删除模型失败：\(error.localizedDescription)"
        }
    }

    private func toggleAudition() {
        if auditionController.isLoading || auditionController.isPlaying {
            stopAudition()
        } else {
            auditionController.start(
                voiceID: store.bindings.localVoice.preferredNeuTTSVoiceID,
                isCoreInstalled: modelStore.isInstalled(.neuTTSMiniCore),
                handler: onAuditionVoice ?? Self.defaultAuditionHandler,
                stopHandler: onStopAudition ?? Self.defaultStopAuditionHandler
            )
        }
    }

    private func stopAudition() {
        auditionController.stop(stopHandler: onStopAudition ?? Self.defaultStopAuditionHandler)
    }

    private static func deleteConfirmationMessage(for modelID: LocalVoiceModelID) -> String {
        switch modelID {
        case .neuTTSMiniCore:
            return "将删除 NeuTTS Mini 1 核心语音权重及运行时重排缓存（.neutts-tiles / .neutts-sme），释放本地存储空间。需要时可随时重新下载。"
        case .neuTTSMiniANE:
            return "将删除可选 ANE CoreML 加速包（约 122 MB），保留核心语音包继续以纯 CPU 运行。"
        case .senseVoiceSmallInt8:
            return "将删除 SenseVoice-Small 本地识别权重（约 228 MB）。删除后如开启回退，将临时使用系统语音识别。"
        }
    }
}

// MARK: - 试听状态控制器（引用类型收拢瞬态字段，减少 View 值拷贝体积）

@MainActor
@Observable
private final class LocalVoiceAuditionController {
    var isLoading = false
    var isPlaying = false
    var caption: (text: String, isError: Bool)?
    @ObservationIgnored private var auditionTask: Task<Void, Never>?

    func start(
        voiceID: String,
        isCoreInstalled: Bool,
        handler: LocalVoiceSettingsView.AuditionHandler?,
        stopHandler: (@MainActor () -> Void)?
    ) {
        stop(stopHandler: stopHandler)
        let preset = LocalTTSVoicePreset.preset(id: voiceID) ?? LocalTTSVoicePreset.builtInPresets[0]

        guard isCoreInstalled else {
            caption = ("请先下载 NeuTTS Mini 1 核心语音包（78.5 MB）后再试听音色。", true)
            return
        }

        guard let handler else {
            caption = ("\(preset.title) 权重已就绪，将在语音播报链路就绪后自动支持试听。", false)
            return
        }

        isLoading = true
        isPlaying = false
        caption = ("正在合成「\(preset.title)」试听样本…", false)

        auditionTask = Task { @MainActor [weak self] in
            do {
                let statusText = try await handler(preset.id, LocalVoiceSettingsView.auditionSampleText)
                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                self.isPlaying = false
                self.caption = (statusText ?? "试听完成 · \(preset.title)", false)
            } catch is CancellationError {
                self?.isLoading = false
                self?.isPlaying = false
            } catch {
                self?.isLoading = false
                self?.isPlaying = false
                self?.caption = (error.localizedDescription, true)
            }
        }
    }

    func stop(stopHandler: (@MainActor () -> Void)?) {
        auditionTask?.cancel()
        auditionTask = nil
        stopHandler?()
        isLoading = false
        isPlaying = false
    }
}

// MARK: - 1. 本地语音播报（NeuTTS Mini 1）独立子视图

private struct LocalVoiceTTSSectionView: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var modelStore: LocalVoiceModelStore
    let audition: LocalVoiceAuditionController
    let isNarrowLayout: Bool
    let onDownload: (LocalVoiceModelID) -> Void
    let onImport: (LocalVoiceModelID) -> Void
    let onRequestDelete: (LocalVoiceModelID) -> Void
    let onToggleAudition: () -> Void
    let onStopAudition: () -> Void

    var body: some View {
        let binding = store.bindings.localVoice
        let ttsDiskBytes = (modelStore.isInstalled(.neuTTSMiniCore) ? modelStore.diskBytes(for: .neuTTSMiniCore) : 0)
            + (modelStore.isInstalled(.neuTTSMiniANE) ? modelStore.diskBytes(for: .neuTTSMiniANE) : 0)
        let trailingBadge = ttsDiskBytes > 0 ? "已占 \(LocalVoiceFormatting.formatBytes(ttsDiskBytes))" : "未下载"

        LocalVoiceSectionCard(title: "本地语音播报（NeuTTS Mini 1）", trailing: trailingBadge) {
            LocalVoiceToggleRow(
                title: "启用本地 NeuTTS Mini 1 播报",
                subtitle: "24kHz 离线端侧自然中文人声，默认替代系统机械播报，零云端 API 费用",
                isOn: Binding(
                    get: { store.bindings.localVoice.preferLocalNeuTTS },
                    set: { value in store.updateLocalVoiceBinding { $0.preferLocalNeuTTS = value } }
                )
            )

            LocalVoiceRowDivider()

            LocalVoiceModelPackageRowView(
                modelStore: modelStore,
                modelID: .neuTTSMiniCore,
                title: "核心语音包",
                sizeTag: "78.5 MB",
                idleSubtitle: "Backbone + Decoder Q8_0 GGUF · 纯 CPU 即可本地实时流式发声",
                runtimeNote: LocalVoiceRuntimeSupport.isMacCatalyst
                    ? "当前为 Mac Catalyst，将自动沿用系统语音"
                    : nil,
                onDownload: { onDownload(.neuTTSMiniCore) },
                onImport: { onImport(.neuTTSMiniCore) },
                onRequestDelete: { onRequestDelete(.neuTTSMiniCore) }
            )

            LocalVoiceRowDivider()

            LocalVoiceModelPackageRowView(
                modelStore: modelStore,
                modelID: .neuTTSMiniANE,
                title: "神经网络加速包（可选）",
                sizeTag: "122 MB",
                idleSubtitle: modelStore.isInstalled(.neuTTSMiniCore)
                    ? "Apple Neural Engine CoreML 权重 · 进一步降低真机首音延迟与功耗"
                    : "可选扩展 · 需配合核心语音包使用，真机启用 ANE 硬件加速",
                runtimeNote: nil,
                onDownload: { onDownload(.neuTTSMiniANE) },
                onImport: { onImport(.neuTTSMiniANE) },
                onRequestDelete: { onRequestDelete(.neuTTSMiniANE) }
            )

            if modelStore.isInstalled(.neuTTSMiniANE) {
                LocalVoiceRowDivider()
                LocalVoiceToggleRow(
                    title: "启用 ANE 神经网络引擎加速",
                    subtitle: "真机自动调用 CoreML 加速首音推理；模拟器构建始终安全走纯 CPU",
                    isOn: Binding(
                        get: { store.bindings.localVoice.enableNeuTTSANEAcceleration },
                        set: { value in store.updateLocalVoiceBinding { $0.enableNeuTTSANEAcceleration = value } }
                    )
                )
                .opacity(binding.preferLocalNeuTTS ? 1.0 : 0.48)
            }

            LocalVoiceRowDivider()

            LocalVoicePresetAuditionBlock(
                store: store,
                audition: audition,
                isNarrowLayout: isNarrowLayout,
                onToggleAudition: onToggleAudition,
                onStopAudition: onStopAudition
            )
            .opacity(binding.preferLocalNeuTTS ? 1.0 : 0.48)

            LocalVoiceRowDivider()

            LocalVoiceToggleRow(
                title: "数学与字母读音优化",
                subtitle: "规范孤立英文字母、几何顶点串（如 AB / △ABC）与数学公式口播，避免吞音与误拼",
                isOn: Binding(
                    get: { store.bindings.localVoice.enableMathLetterSpeechNormalization },
                    set: { value in store.updateLocalVoiceBinding { $0.enableMathLetterSpeechNormalization = value } }
                )
            )
            .opacity(binding.preferLocalNeuTTS ? 1.0 : 0.48)
        }
    }
}

private struct LocalVoicePresetAuditionBlock: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: LocalVoiceAuditionController
    let isNarrowLayout: Bool
    let onToggleAudition: () -> Void
    let onStopAudition: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LocalVoiceFormRow(label: "中文音色", isNarrowLayout: isNarrowLayout) {
                if isNarrowLayout {
                    VStack(alignment: .leading, spacing: 8) {
                        LocalVoicePresetSegmentedControl(
                            store: store,
                            audition: audition,
                            onStopAudition: onStopAudition
                        )
                        HStack {
                            Spacer()
                            LocalVoiceAuditionButton(
                                isLoading: audition.isLoading,
                                isPlaying: audition.isPlaying,
                                action: onToggleAudition
                            )
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        LocalVoicePresetSegmentedControl(
                            store: store,
                            audition: audition,
                            onStopAudition: onStopAudition
                        )
                        .frame(minWidth: 0, maxWidth: .infinity)
                        LocalVoiceAuditionButton(
                            isLoading: audition.isLoading,
                            isPlaying: audition.isPlaying,
                            action: onToggleAudition
                        )
                    }
                }
            }

            if let caption = audition.caption {
                HStack(spacing: 6) {
                    Circle()
                        .fill(caption.isError ? IBColor.danger : (audition.isPlaying ? IBColor.success : IBColor.accent))
                        .frame(width: 6, height: 6)
                    Text(caption.text)
                        .font(IBFont.caption2)
                        .foregroundStyle(caption.isError ? IBColor.danger : IBColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
    }
}

private struct LocalVoicePresetSegmentedControl: View {
    @Bindable var store: UnifiedAIServiceStore
    let audition: LocalVoiceAuditionController
    let onStopAudition: () -> Void

    var body: some View {
        let selectedVoiceID = store.bindings.localVoice.preferredNeuTTSVoiceID
        let activeKey = LocalTTSVoicePreset.preset(id: selectedVoiceID)?.voiceKey ?? "lin"

        HStack(spacing: 2) {
            ForEach(LocalTTSVoicePreset.builtInPresets) { preset in
                let selected = preset.voiceKey == activeKey
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onStopAudition()
                    audition.caption = nil
                    store.updateLocalVoiceBinding { $0.preferredNeuTTSVoiceID = preset.id }
                } label: {
                    Text(LocalVoiceFormatting.shortVoiceLabel(for: preset))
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
        }
        .padding(2)
        .background(LocalVoiceSegmentedTrackBackground())
    }
}

private struct LocalVoiceAuditionButton: View {
    let isLoading: Bool
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        let active = isLoading || isPlaying
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 5) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    LocalVoiceAuditionGlyph(isStop: isPlaying)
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
}

// MARK: - 2. 本地语音识别（SenseVoice-Small）独立子视图

private struct LocalVoiceASRSectionView: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var modelStore: LocalVoiceModelStore
    let isNarrowLayout: Bool
    let onDownload: (LocalVoiceModelID) -> Void
    let onImport: (LocalVoiceModelID) -> Void
    let onRequestDelete: (LocalVoiceModelID) -> Void

    var body: some View {
        let binding = store.bindings.localVoice
        let asrDiskBytes = modelStore.isInstalled(.senseVoiceSmallInt8)
            ? modelStore.diskBytes(for: .senseVoiceSmallInt8)
            : 0
        let trailingBadge = asrDiskBytes > 0 ? "已占 \(LocalVoiceFormatting.formatBytes(asrDiskBytes))" : "未下载"

        LocalVoiceSectionCard(title: "本地语音识别（SenseVoice-Small）", trailing: trailingBadge) {
            LocalVoiceToggleRow(
                title: "启用本地 SenseVoice-Small 抗口音识别",
                subtitle: "离线高精度多语种识别，统一覆盖实时语音协同、AI 讲题与课堂录音转写",
                isOn: Binding(
                    get: { store.bindings.localVoice.preferLocalSenseVoiceASR },
                    set: { value in store.updateLocalVoiceBinding { $0.preferLocalSenseVoiceASR = value } }
                )
            )

            LocalVoiceRowDivider()

            LocalVoiceModelPackageRowView(
                modelStore: modelStore,
                modelID: .senseVoiceSmallInt8,
                title: "核心识别模型（2024-07-17 int8）",
                sizeTag: "228 MB",
                idleSubtitle: "内置 Silero VAD v5 零等待断句 · 支持带口音普通话与中英混说，免登录直接下载",
                runtimeNote: LocalVoiceRuntimeSupport.isMacCatalyst
                    ? "当前为 Mac Catalyst，将自动沿用系统听写"
                    : nil,
                onDownload: { onDownload(.senseVoiceSmallInt8) },
                onImport: { onImport(.senseVoiceSmallInt8) },
                onRequestDelete: { onRequestDelete(.senseVoiceSmallInt8) }
            )

            LocalVoiceRowDivider()

            LocalVoiceFormRow(label: "语言偏好", isNarrowLayout: isNarrowLayout) {
                LocalVoiceASRLanguageBar(store: store)
            }
            .opacity(binding.preferLocalSenseVoiceASR ? 1.0 : 0.48)

            LocalVoiceRowDivider()

            LocalVoiceToggleRow(
                title: "数学字母与同音词后处理",
                subtitle: "自动规整几何点名（如三角形 ABC）、函数符号与课堂高频同音误识",
                isOn: Binding(
                    get: { store.bindings.localVoice.enableASRMathPostProcessing },
                    set: { value in store.updateLocalVoiceBinding { $0.enableASRMathPostProcessing = value } }
                )
            )
            .opacity(binding.preferLocalSenseVoiceASR ? 1.0 : 0.48)
        }
    }
}

private struct LocalVoiceASRLanguageBar: View {
    @Bindable var store: UnifiedAIServiceStore

    private let options: [(title: String, mode: LocalASRLanguageMode)] = [
        ("自动混说", .auto),
        ("普通话", .zh),
        ("英文", .en),
        ("粤语", .yue),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.mode) { option in
                let selected = store.bindings.localVoice.asrLanguageMode == option.mode
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    store.updateLocalVoiceBinding { $0.asrLanguageMode = option.mode }
                } label: {
                    Text(option.title)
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
        }
        .padding(2)
        .background(LocalVoiceSegmentedTrackBackground())
    }
}

// MARK: - 3. 下载源与高级选项（独立子视图，按需管理草稿状态）

private enum LocalVoiceDownloadSourceOption: String, CaseIterable, Identifiable {
    case verifiedMirror = "校验镜像"
    case huggingFaceOfficial = "官方源"
    case customBaseURL = "自定义镜像"

    var id: String { rawValue }
}

private struct LocalVoiceAdvancedOptionsSectionView: View {
    @Bindable var store: UnifiedAIServiceStore
    @Bindable var modelStore: LocalVoiceModelStore
    @Binding var isExpanded: Bool
    let isNarrowLayout: Bool

    @State private var selectedSourceKind: LocalVoiceDownloadSourceOption = .verifiedMirror
    @State private var customMirrorDraft: String = ""
    @State private var customMirrorFeedback: (text: String, isError: Bool)?
    @State private var hfTokenDraft: String = ""
    @State private var hasSavedHFToken: Bool = false
    @State private var hfTokenFeedback: (text: String, isError: Bool)?

    private var summaryText: String {
        let sourceText = selectedSourceKind.rawValue
        let tokenText = hasSavedHFToken ? "HF 令牌已保存" : "未配置 HF 令牌"
        let fallbackText = store.bindings.localVoice.fallbackToSystemVoiceWhenModelMissing ? "缺失自动回退" : "严格离线"
        return "\(sourceText) · \(tokenText) · \(fallbackText)"
    }

    var body: some View {
        let totalBytes = modelStore.totalInstalledDiskBytes()
        let trailing = totalBytes > 0 ? "合计 \(LocalVoiceFormatting.formatBytes(totalBytes))" : nil

        LocalVoiceSectionCard(title: "下载源与高级选项", trailing: trailing) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(IBMotion.easeFast) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下载源、访问令牌与回退策略")
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                        Text(summaryText)
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    InkBridgeIcon(
                        isExpanded ? .chevronDown : .chevronRight,
                        size: 13,
                        color: IBColor.textTertiary
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                LocalVoiceRowDivider()
                LocalVoiceDownloadSourceControlsView(
                    selectedSourceKind: selectedSourceKind,
                    customMirrorDraft: $customMirrorDraft,
                    feedback: customMirrorFeedback,
                    isNarrowLayout: isNarrowLayout,
                    onSelectOption: { applyDownloadSourceOption($0) },
                    onSaveCustomMirror: { saveCustomMirrorURL() }
                )

                LocalVoiceRowDivider()
                LocalVoiceHFTokenControlsView(
                    hfTokenDraft: $hfTokenDraft,
                    hasSavedHFToken: hasSavedHFToken,
                    feedback: hfTokenFeedback,
                    isNarrowLayout: isNarrowLayout,
                    onSave: { saveHFToken() },
                    onClear: { clearHFToken() }
                )

                LocalVoiceRowDivider()
                LocalVoiceToggleRow(
                    title: "模型未就绪时临时回退系统语音",
                    subtitle: "尚未下载本地模型时自动临时使用 Apple 系统语音播报与听写，避免功能中断",
                    isOn: Binding(
                        get: { store.bindings.localVoice.fallbackToSystemVoiceWhenModelMissing },
                        set: { value in store.updateLocalVoiceBinding { $0.fallbackToSystemVoiceWhenModelMissing = value } }
                    )
                )
            }
        }
        .onAppear {
            syncDraftsFromStore()
        }
    }

    private func syncDraftsFromStore() {
        let local = store.bindings.localVoice
        switch local.preferredDownloadSource {
        case .verifiedMirror, .localImport:
            selectedSourceKind = .verifiedMirror
        case .huggingFaceOfficial:
            selectedSourceKind = .huggingFaceOfficial
        case .customBaseURL(let embedded):
            selectedSourceKind = .customBaseURL
            customMirrorDraft = embedded.isEmpty ? (local.customModelMirrorBaseURL ?? "") : embedded
        }
        if customMirrorDraft.isEmpty {
            customMirrorDraft = local.customModelMirrorBaseURL ?? ""
        }
        hasSavedHFToken = store.hasHuggingFaceToken()
    }

    private func applyDownloadSourceOption(_ option: LocalVoiceDownloadSourceOption) {
        selectedSourceKind = option
        customMirrorFeedback = nil
        switch option {
        case .verifiedMirror:
            store.updateLocalVoiceBinding { $0.preferredDownloadSource = .verifiedMirror }
        case .huggingFaceOfficial:
            store.updateLocalVoiceBinding { $0.preferredDownloadSource = .huggingFaceOfficial }
        case .customBaseURL:
            let existing = customMirrorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if UnifiedAIServiceStore.isValidBaseURL(existing) {
                store.updateLocalVoiceBinding {
                    $0.customModelMirrorBaseURL = existing
                    $0.preferredDownloadSource = .customBaseURL(existing)
                }
            }
        }
    }

    private func saveCustomMirrorURL() {
        let trimmed = customMirrorDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UnifiedAIServiceStore.isValidBaseURL(trimmed) else {
            customMirrorFeedback = ("请输入有效的 http:// 或 https:// 镜像根目录地址。", true)
            return
        }
        customMirrorDraft = trimmed
        store.updateLocalVoiceBinding {
            $0.customModelMirrorBaseURL = trimmed
            $0.preferredDownloadSource = .customBaseURL(trimmed)
        }
        customMirrorFeedback = ("已保存自定义镜像地址。", false)
    }

    private func saveHFToken() {
        let trimmed = hfTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try store.saveHuggingFaceToken(trimmed)
            hfTokenDraft = ""
            hasSavedHFToken = store.hasHuggingFaceToken()
            hfTokenFeedback = ("访问令牌已安全保存至本机 Keychain。", false)
        } catch {
            hfTokenFeedback = ("保存失败：\(error.localizedDescription)", true)
        }
    }

    private func clearHFToken() {
        do {
            try store.deleteHuggingFaceToken()
            hfTokenDraft = ""
            hasSavedHFToken = store.hasHuggingFaceToken()
            hfTokenFeedback = ("已清除本机保存的访问令牌。", false)
        } catch {
            hfTokenFeedback = ("清除失败：\(error.localizedDescription)", true)
        }
    }
}

private struct LocalVoiceDownloadSourceControlsView: View {
    let selectedSourceKind: LocalVoiceDownloadSourceOption
    @Binding var customMirrorDraft: String
    let feedback: (text: String, isError: Bool)?
    let isNarrowLayout: Bool
    let onSelectOption: (LocalVoiceDownloadSourceOption) -> Void
    let onSaveCustomMirror: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LocalVoiceFormRow(label: "下载源", isNarrowLayout: isNarrowLayout) {
                HStack(spacing: 2) {
                    ForEach(LocalVoiceDownloadSourceOption.allCases) { option in
                        let selected = selectedSourceKind == option
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            onSelectOption(option)
                        } label: {
                            Text(option.rawValue)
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
                }
                .padding(2)
                .background(LocalVoiceSegmentedTrackBackground())
            }

            if selectedSourceKind == .customBaseURL {
                LocalVoiceFormRow(label: "镜像根地址", isNarrowLayout: isNarrowLayout) {
                    HStack(spacing: 8) {
                        TextField("https://example.com/models/", text: $customMirrorDraft)
                            .font(IBFont.mono(12))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .foregroundStyle(IBColor.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(LocalVoiceInputBoxBackground())

                        Button("保存", action: onSaveCustomMirror)
                            .font(IBFont.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.onAccent)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.accent)
                            )
                            .buttonStyle(.plain)
                    }
                }

                if let feedback {
                    Text(feedback.text)
                        .font(IBFont.caption2)
                        .foregroundStyle(feedback.isError ? IBColor.danger : IBColor.success)
                        .padding(.horizontal, 16)
                }
            }

            Text("所有下载源与本地导入均强制执行官方 SHA-256 校验，文件损坏或不完整会自动删除。")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }
}

private struct LocalVoiceHFTokenControlsView: View {
    @Binding var hfTokenDraft: String
    let hasSavedHFToken: Bool
    let feedback: (text: String, isError: Bool)?
    let isNarrowLayout: Bool
    let onSave: () -> Void
    let onClear: () -> Void

    var body: some View {
        let canSave = !hfTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 6) {
            LocalVoiceFormRow(label: "HF 令牌", isNarrowLayout: isNarrowLayout) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        SecureField(
                            hasSavedHFToken ? "已保存（输入新令牌可覆盖）" : "可选，官方源下载 NeuTTS 时填写（hf_…）",
                            text: $hfTokenDraft
                        )
                        .font(IBFont.mono(12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(IBColor.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(LocalVoiceInputBoxBackground())

                        Button("保存", action: onSave)
                            .font(IBFont.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.accentSoft)
                            )
                            .buttonStyle(.plain)
                            .disabled(!canSave)
                            .opacity(canSave ? 1.0 : 0.45)

                        if hasSavedHFToken {
                            Button("清除", action: onClear)
                                .font(IBFont.caption)
                                .fontWeight(.medium)
                                .foregroundStyle(IBColor.danger)
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(IBColor.dangerSoft)
                                )
                                .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(hasSavedHFToken ? IBColor.success : IBColor.textDisabled)
                            .frame(width: 6, height: 6)
                        Text(hasSavedHFToken ? "状态：已保存至本机 Keychain（不回显明文）" : "状态：未配置（使用默认校验镜像可免令牌下载）")
                            .font(IBFont.caption2)
                            .foregroundStyle(hasSavedHFToken ? IBColor.success : IBColor.textTertiary)
                    }
                }
            }

            if let feedback {
                Text(feedback.text)
                    .font(IBFont.caption2)
                    .foregroundStyle(feedback.isError ? IBColor.danger : IBColor.success)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: - 模型包通用管理行（独立子视图）

private struct LocalVoiceModelPackageRowView: View {
    @Bindable var modelStore: LocalVoiceModelStore
    let modelID: LocalVoiceModelID
    let title: String
    let sizeTag: String
    let idleSubtitle: String
    let runtimeNote: String?
    let onDownload: () -> Void
    let onImport: () -> Void
    let onRequestDelete: () -> Void

    var body: some View {
        let status = modelStore.status(for: modelID)
        let installedBytes = status.isInstalled ? modelStore.diskBytes(for: modelID) : 0

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        LocalVoiceModelStatusDot(status: status)
                        Text(title)
                            .font(IBFont.footnote)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textPrimary)
                            .lineLimit(1)
                        Text(installedBytes > 0 ? LocalVoiceFormatting.formatBytes(installedBytes) : sizeTag)
                            .font(IBFont.mono(10.5, weight: .medium))
                            .foregroundStyle(status.isInstalled ? IBColor.success : IBColor.textSecondary)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                                    .fill(status.isInstalled ? IBColor.successSoft : IBColor.surfaceSunken)
                            )
                    }

                    LocalVoiceModelStatusSubtitle(
                        status: status,
                        idleSubtitle: idleSubtitle,
                        installedBytes: installedBytes
                    )

                    if let runtimeNote {
                        Text(runtimeNote)
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.warning)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                LocalVoiceModelActionButtons(
                    status: status,
                    onDownload: onDownload,
                    onImport: onImport,
                    onCancel: { modelStore.cancelDownload(modelID) },
                    onDelete: onRequestDelete
                )
            }

            if case .downloading(let progress, let downloaded, let total, let currentFile) = status {
                LocalVoiceDownloadProgressView(
                    progress: progress,
                    downloaded: downloaded,
                    total: total,
                    currentFile: currentFile
                )
            } else if case .verifying = status {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在执行 SHA-256 完整性校验…")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.accent)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct LocalVoiceModelStatusDot: View {
    let status: LocalVoiceModelStatus

    var body: some View {
        switch status {
        case .installed:
            Circle().fill(IBColor.success).frame(width: 6, height: 6)
        case .downloading, .verifying:
            Circle().fill(IBColor.accent).frame(width: 6, height: 6)
        case .failed:
            Circle().fill(IBColor.danger).frame(width: 6, height: 6)
        case .notInstalled:
            Circle().stroke(IBColor.textTertiary, lineWidth: 1.4).frame(width: 6, height: 6)
        }
    }
}

private struct LocalVoiceModelStatusSubtitle: View {
    let status: LocalVoiceModelStatus
    let idleSubtitle: String
    let installedBytes: Int64

    var body: some View {
        switch status {
        case .notInstalled:
            Text(idleSubtitle)
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        case .downloading:
            Text("正在通过 SHA-256 校验源下载权重…")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.accent)
        case .verifying:
            Text("下载完成，正在核对文件大小与校验摘要…")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.accent)
        case .installed(_, let diskBytes):
            let effective = installedBytes > 0 ? installedBytes : diskBytes
            Text("已就绪 · 磁盘占用 \(LocalVoiceFormatting.formatBytes(effective))（已自动排除 iCloud 备份）")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message)
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LocalVoiceModelActionButtons: View {
    let status: LocalVoiceModelStatus
    let onDownload: () -> Void
    let onImport: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        switch status {
        case .notInstalled, .failed:
            HStack(spacing: 6) {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onDownload()
                } label: {
                    Text(status.errorMessage == nil ? "下载" : "重试")
                        .font(IBFont.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.accent)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.accentSoft)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onImport()
                } label: {
                    Text("导入")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(IBColor.line, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
            }
            .fixedSize(horizontal: true, vertical: false)

        case .downloading:
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                onCancel()
            } label: {
                Text("取消")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.dangerSoft)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)

        case .verifying:
            Text("校验中")
                .font(IBFont.caption2)
                .foregroundStyle(IBColor.textTertiary)
                .padding(.horizontal, 8)
                .frame(height: 28)

        case .installed:
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                onDelete()
            } label: {
                Text("删除")
                    .font(IBFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(IBColor.danger)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.dangerSoft)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct LocalVoiceDownloadProgressView: View {
    let progress: Double
    let downloaded: Int64
    let total: Int64
    let currentFile: String

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: clamped)
                .tint(IBColor.accent)
            HStack(spacing: 8) {
                Text("\(Int((clamped * 100).rounded()))% · \(LocalVoiceFormatting.formatBytes(downloaded)) / \(LocalVoiceFormatting.formatBytes(total))")
                    .font(IBFont.mono(10.5))
                    .foregroundStyle(IBColor.textSecondary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                Text(currentFile)
                    .font(IBFont.mono(10.5))
                    .foregroundStyle(IBColor.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

// MARK: - 通用轻量子视图

private struct LocalVoiceInlineErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(IBColor.danger)
                .frame(width: 6, height: 6)
            Text(message)
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                InkBridgeIcon(.close, size: 12, color: IBColor.danger)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                .fill(IBColor.dangerSoft)
        )
    }
}

private struct LocalVoiceSectionCard<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                    .padding(.leading, 4)
                Spacer()
                if let trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(IBFont.mono(11))
                        .foregroundStyle(IBColor.textTertiary)
                        .padding(.trailing, 4)
                }
            }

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
}

private struct LocalVoiceToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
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

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(IBColor.accent)
                .scaleEffect(0.84)
                .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct LocalVoiceFormRow<Content: View>: View {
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

private struct LocalVoiceSegmentedTrackBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
    }
}

private struct LocalVoiceInputBoxBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
            .fill(IBColor.surfaceSunken)
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
    }
}

private struct LocalVoiceRowDivider: View {
    var body: some View {
        Rectangle().fill(IBColor.line).frame(height: 1)
    }
}

private enum LocalVoiceFormatting {
    static func shortVoiceLabel(for preset: LocalTTSVoicePreset) -> String {
        switch preset.voiceKey {
        case "lin": return "林老师 · 女"
        case "jun": return "俊老师 · 男"
        case "wei": return "伟老师 · 男"
        default: return preset.title
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value >= 1_000_000_000 {
            return String(format: "%.2f GB", value / 1_000_000_000.0)
        }
        if value >= 1_000_000 {
            let mb = value / 1_000_000.0
            return mb >= 100 ? String(format: "%.0f MB", mb) : String(format: "%.1f MB", mb)
        }
        if value >= 1_000 {
            return String(format: "%.0f KB", value / 1_000.0)
        }
        return "\(Int64(value)) B"
    }
}

// MARK: - 自绘矢量图标（匹配 InkBridge 24×24 / 1.75pt 线性规范，零 Emoji）

/// 试听按钮播放三角 / 停止方块。
private struct LocalVoiceAuditionGlyph: Shape {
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

/// 侧栏「离线语音」线性声波矢量图标（与 `InkBridgeIcon` 24×24 viewBox / 1.75pt 圆角描边完全统一）。
struct LocalVoiceSidebarGlyph: View {
    var size: CGFloat = IBLayout.iconSm
    var color: Color = IBColor.textSecondary

    var body: some View {
        let stroke = IBLayout.strokeIcon * (size / 24.0)
        WaveformShape()
            .stroke(color, style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private struct WaveformShape: Shape {
        func path(in rect: CGRect) -> Path {
            let scale = min(rect.width, rect.height) / 24.0
            let dx = rect.minX + (rect.width - 24.0 * scale) * 0.5
            let dy = rect.minY + (rect.height - 24.0 * scale) * 0.5
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: dx + x * scale, y: dy + y * scale)
            }
            var p = Path()
            let bars: [(CGFloat, CGFloat, CGFloat)] = [
                (4.25, 9.75, 14.25),
                (8.125, 6.75, 17.25),
                (12.0, 4.25, 19.75),
                (15.875, 7.75, 16.25),
                (19.75, 10.25, 13.75)
            ]
            for (x, top, bottom) in bars {
                p.move(to: pt(x, top))
                p.addLine(to: pt(x, bottom))
            }
            return p
        }
    }
}
