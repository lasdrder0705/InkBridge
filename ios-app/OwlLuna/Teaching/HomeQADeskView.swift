import AVFoundation
import InkBridgeKit
import PDFKit
import PencilKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - HomeQADeskView（首页全屏独立 AI 实时答疑台）

/// 书架侧栏「AI 实时答疑」全屏独立答疑台：
/// - 完整支持拍照拍题、相册选图、文件上传（PDF 多页选页渲染 / 图片 / 文本 / Markdown / HTML）、
///   临时 PencilKit 手写草稿、剪贴板粘贴、拖放图片、纯语音直接提问与文字输入；
/// - 直接复用 `LessonSessionController` 与 `LessonBoardView(presentationMode: .fullScreenDesk)`；
/// - 支持一键「保存为新笔记」（写入原生 `.owlluna` 笔记本含首屏画面与可编辑笔迹，保存后可一键打开）、
///   导出离线静态 SVG、切换讲题设置，全界面零 emoji、克制高信息密度。
struct HomeQADeskView: View {
    private struct SavedNotebookToast: Equatable {
        let id: UUID
        let title: String
    }

    private struct PendingPDFDocument: Identifiable {
        let id = UUID()
        let fileName: String
        let document: PDFDocument
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics

    var initialAutoSubmitImage: UIImage? = nil
    var initialPrompt: String? = nil
    var backButtonTitle: String = "返回书架"
    var onClose: () -> Void
    var onOpenSavedNotebook: ((UUID) -> Void)? = nil

    init(
        initialAutoSubmitImage: UIImage? = nil,
        initialPrompt: String? = nil,
        backButtonTitle: String = "返回书架",
        onClose: @escaping () -> Void,
        onOpenSavedNotebook: ((UUID) -> Void)? = nil
    ) {
        self.initialAutoSubmitImage = initialAutoSubmitImage
        self.initialPrompt = initialPrompt
        self.backButtonTitle = backButtonTitle
        self.onClose = onClose
        self.onOpenSavedNotebook = onOpenSavedNotebook
    }

    @StateObject private var lessonOwner = LessonSessionOwner(windowID: "home-qa-\(UUID().uuidString)")
    private var controller: LessonSessionController { lessonOwner.controller }
    @State private var store = UnifiedAIServiceStore.shared
    @State private var externalDisplay = ExternalDisplay.shared
    @State private var didAutoSubmitInitialMaterial = false

    // 多模态输入弹窗状态
    @State private var showingCamera = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var photoImport: Task<Void, Never>?
    @State private var showingFileImporter = false
    @State private var pendingPDF: PendingPDFDocument?
    @State private var showingScratchpad = false
    @State private var showingHistory = false
    @State private var showingSettings = false
    @State private var showingSettingsModelTab = false
    @State private var quickQuestionText = ""
    @State private var isDropTargeted = false

    // 反馈与保存提示
    @State private var statusMessage: String?
    @State private var isStatusError = false
    @State private var savedToast: SavedNotebookToast?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var pendingSaveNotice: SaveNotice?
    @State private var cameraUnavailableAlert: String?

    private enum SaveNotice: Equatable {
        case saved(SavedNotebookToast)
        case failed(String)
    }

    /// 在空台只展示显式配置。实时语音的自动选型会验证候选密钥，留到实际请求时再做。
    static func modelSummary(in store: UnifiedAIServiceStore) -> (label: String, configured: Bool) {
        let bindings = store.bindings
        guard !store.profiles.isEmpty else { return ("尚未配置 AI 模型，请先前往设置填写服务商", false) }
        let profileID: UUID?
        let inheritedModel: String?
        let automatic: String
        switch bindings.teaching.followMode {
        case .followRealtimeVoice:
            profileID = bindings.realtimeVoice.profileID
            inheritedModel = bindings.realtimeVoice.modelOverride
            automatic = "讲题模型跟随实时语音自动选择"
        case .followRecognition:
            profileID = bindings.recognition.profileID
            inheritedModel = bindings.recognition.modelOverride
            automatic = "讲题模型跟随笔记识别自动选择"
        case .custom:
            profileID = bindings.teaching.profileID
            inheritedModel = nil
            automatic = "未指定讲题方案，自动跟随笔记识别"
        }
        guard let profile = store.profile(id: profileID) else { return (automatic, true) }
        let name = AIProfileDisplayFormatter.displayName(for: profile, in: store.profiles)
        let model = (bindings.teaching.modelOverride ?? inheritedModel ?? profile.defaultModel)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (model.isEmpty ? "讲题方案 · \(name)" : "讲题方案 · \(name) · \(model)", true)
    }

    private static var supportedImportTypes: [UTType] {
        OfficeAndMarkdownImporter.qaSupportedImportContentTypes
    }

    private var hasActiveBoardOrDraft: Bool {
        controller.stagingDraft != nil || controller.isSessionActive || controller.isPresented
    }

    private var topBarLeadingPadding: CGFloat {
        windowChromeMetrics.hasLeadingTrafficLights
            ? windowChromeMetrics.leadingTrafficLightsInset + 10
            : 16
    }

    private var deskChrome: LessonBoardDeskChrome {
        LessonBoardDeskChrome(
            backTitle: backButtonTitle,
            topBarLeadingInset: topBarLeadingPadding,
            onBack: closeDesk,
            onPickCamera: openCameraSafely,
            onPickPhoto: { showingPhotoPicker = true },
            onImportFile: { showingFileImporter = true },
            onOpenScratchpad: { showingScratchpad = true },
            onPasteClipboard: pasteImageFromClipboard,
            onStartBlankVoice: startBlankVoiceQA,
            onSaveAsNewNotebook: {
                guard !controller.isSaving else { return }
                controller.requestSave(mode: .newNotebook)
            },
            isSavingNotebook: controller.isSaving,
            hasExternalToast: savedToast != nil || statusMessage != nil,
            onOpenTeachingSettings: {
                showingSettingsModelTab = false
                showingSettings = true
            }
        )
    }

    var body: some View {
        ZStack {
            if hasActiveBoardOrDraft {
                // 全屏答疑台进入讲题后彻底消除嵌套双顶栏，由 LessonBoardView 渲染唯一一条 50pt 清爽顶栏
                LessonBoardView(
                    controller: controller,
                    presentationMode: .fullScreenDesk,
                    deskChrome: deskChrome,
                    onClose: closeDesk
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    emptyDeskTopToolbar
                    Rectangle().fill(IBColor.line).frame(height: 1)
                    emptyDeskStage
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous)
                    .stroke(IBColor.aiCyan, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.xl, style: .continuous)
                            .fill(IBColor.aiSoft.opacity(0.6))
                    )
                    .overlay {
                        VStack(spacing: 8) {
                            InkBridgeIcon(.importDoc, size: 28, color: IBColor.aiCyan)
                            Text("松手即可将题目图片加入实时答疑")
                                .font(IBFont.subheadSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                        }
                    }
                    .padding(20)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: Data.self) { items, _ in
            guard let first = items.first, let image = UIImage(data: first) else { return false }
            handlePickedImage(image, label: "拖入题图")
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay(alignment: .top) {
            floatingDeskFeedbackOverlay
        }
        .background(IBColor.bgWorkbench.ignoresSafeArea())
        .onAppear {
            configureControllerCallbacks()
            if !didAutoSubmitInitialMaterial, let image = initialAutoSubmitImage {
                didAutoSubmitInitialMaterial = true
                photoImport?.cancel()
                photoImport = Task { await autoSubmitInitialImage(image, prompt: initialPrompt) }
            }
        }
        .onChange(of: pendingSaveNotice) { _, notice in
            guard let notice else { return }
            pendingSaveNotice = nil
            switch notice {
            case .saved(let toast): showSavedToast(toast)
            case .failed(let message): showStatus(message, isError: true)
            }
        }
        .onDisappear {
            // 相机和紧凑模式的全屏选择器会暂时覆盖答疑台，此时仍需保留讲题现场。
            guard !showingCamera, !showingPhotoPicker, !showingFileImporter, pendingPDF == nil,
                  !showingScratchpad, !showingHistory, !showingSettings else { return }
            toastDismissTask?.cancel()
            toastDismissTask = nil
            photoImport?.cancel()
            photoImport = nil
            lessonOwner.detachHost()
            externalDisplay.ensureStandbyDisplayIfConnected()
        }
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images
        )
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            photoImport?.cancel()
            photoImport = Task { await loadPhotosPickerItem(newItem) }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: Self.supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                handleImportedFile(at: url)
            case .failure(let error):
                showStatus("无法打开所选文件：\(error.localizedDescription)", isError: true)
            }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            PhotoCamera(
                take: { data in
                    showingCamera = false
                    if let image = UIImage(data: data) {
                        handlePickedImage(image, label: "拍照题图")
                    } else {
                        showStatus("未能读取拍摄照片，请重试。", isError: true)
                    }
                },
                done: { showingCamera = false }
            )
        }
        .sheet(item: $pendingPDF) { pending in
            HomeQAPDFPagePickerSheet(
                fileName: pending.fileName,
                document: pending.document,
                onSelectPage: { pageIndex in
                    let doc = pending.document
                    let name = pending.fileName
                    pendingPDF = nil
                    renderAndPreparePDFPage(document: doc, pageIndex: pageIndex, fileName: name)
                },
                onCancel: { pendingPDF = nil }
            )
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showingScratchpad) {
            HomeQAScratchpadSheet(
                onSubmit: { pngData in
                    showingScratchpad = false
                    submitSketchImage(pngData)
                },
                onCancel: { showingScratchpad = false }
            )
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showingHistory) {
            LessonHistoryDrawerSheet(
                controller: controller,
                onDismiss: { showingHistory = false }
            )
            .presentationSizing(.page)
        }
        .sheet(isPresented: $showingSettings) {
            InkBridgeSettingsModalView(initialTab: showingSettingsModelTab ? .aiAssistant : .aiTeaching)
                .presentationCornerRadius(Radius.sheet)
                .appModels()
                .presentationSizing(.page)
        }
        .alert(
            "无法打开相机",
            isPresented: Binding(
                get: { cameraUnavailableAlert != nil },
                set: { if !$0 { cameraUnavailableAlert = nil } }
            )
        ) {
            Button("从相册选图") {
                cameraUnavailableAlert = nil
                showingPhotoPicker = true
            }
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Button("打开系统设置") {
                    cameraUnavailableAlert = nil
                    UIApplication.shared.open(settingsURL)
                }
            }
            Button("取消", role: .cancel) { cameraUnavailableAlert = nil }
        } message: {
            Text(cameraUnavailableAlert ?? "")
        }
    }

    // MARK: - 初始空台单顶栏（50pt，与进入讲题后的唯一顶栏完全对齐零跳动）

    private var emptyDeskTopToolbar: some View {
        HStack(spacing: 8) {
            Button(action: closeDesk) {
                HStack(spacing: 4) {
                    InkBridgeIcon(.chevronLeft, size: 15, color: IBColor.textPrimary)
                    Text(backButtonTitle)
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

            HStack(spacing: 5) {
                Circle()
                    .fill(IBColor.textTertiary)
                    .frame(width: 6.5, height: 6.5)
                Text("就绪")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(IBColor.surfaceSunken, in: Capsule())

            Spacer(minLength: 8)

            if externalDisplay.isConnected {
                Button {
                    controller.startBlankSession()
                    controller.setExternalProjectionEnabled(true, userInitiated: true)
                } label: {
                    HStack(spacing: 4) {
                        InkBridgeIcon(.projector, size: 13.5, color: IBColor.textSecondary)
                        Text("投屏")
                            .font(IBFont.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("homeQA.projectionButton")
            }

            Menu {
                Button("拍照拍题") { openCameraSafely() }
                Button("从相册选取题图") { showingPhotoPicker = true }
                Button("导入文件（PDF / Word / Excel / PPT / MD / 图片）") { showingFileImporter = true }
                Button("临时手写草稿板") { showingScratchpad = true }
                Button("粘贴剪贴板图片") { pasteImageFromClipboard() }
                Divider()
                Button("空白白板直接语音提问") { startBlankVoiceQA() }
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

            Button {
                showingHistory = true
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

            Button {
                showingSettingsModelTab = false
                showingSettings = true
            } label: {
                InkBridgeIcon(.settings, size: 15, color: IBColor.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.surfaceSunken)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI 讲题设置")
        }
        .padding(.leading, topBarLeadingPadding)
        .padding(.trailing, 14)
        .frame(height: 50)
        .background(IBColor.surface)
    }

    // MARK: - 初始空白答疑入口舞台（零堆叠、零 AI 味、直达拍照/文件/语音/手写/文字）

    private var emptyDeskStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("选一道题，或直接开口提问")
                        .font(IBFont.title2)
                        .foregroundStyle(IBColor.textPrimary)

                    HStack(spacing: 8) {
                        let summary = Self.modelSummary(in: store)
                        Circle()
                            .fill(summary.configured ? IBColor.accent : IBColor.warning)
                            .frame(width: 6, height: 6)
                        Text(summary.label)
                            .font(IBFont.caption)
                            .foregroundStyle(summary.configured ? IBColor.textSecondary : IBColor.warning)
                        Spacer(minLength: 4)
                        Button("更换模型") {
                            showingSettingsModelTab = true
                            showingSettings = true
                        }
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.accent)
                        .buttonStyle(.plain)
                    }
                }

                // 统一单条多模态输入动作条（拍照 / 相册 / 文件 / 手写草稿 / 粘贴）
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 152), spacing: 10)],
                    spacing: 10
                ) {
                    inputActionTile(
                        icon: .insert,
                        tint: IBColor.accent,
                        title: "拍照拍题",
                        detail: "拍摄纸面或屏幕题目",
                        id: "homeQA.cameraButton"
                    ) { openCameraSafely() }

                    inputActionTile(
                        icon: .pages,
                        tint: IBColor.aiCyan,
                        title: "相册选图",
                        detail: "选取相册中的题目截图",
                        id: "homeQA.photosButton"
                    ) { showingPhotoPicker = true }

                    inputActionTile(
                        icon: .importDoc,
                        tint: IBColor.textPrimary,
                        title: "导入文件",
                        detail: "PDF · Word · Excel · PPT · MD · 图片",
                        id: "homeQA.fileButton"
                    ) { showingFileImporter = true }

                    inputActionTile(
                        icon: .fountainPen,
                        tint: IBColor.textPrimary,
                        title: "临时手写草稿",
                        detail: "用 Apple Pencil 现写发问",
                        id: "homeQA.sketchButton"
                    ) { showingScratchpad = true }
                }

                // 直接语音提问 + 文字输入一体化行（中文输入法组合态回车仅确认候选，不误提交）
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HomeQAIMEAwareTextField(
                            placeholder: "直接输入题目、公式或概念问题，回车立即进入边讲边画…",
                            text: $quickQuestionText,
                            onCommit: { submitQuickTextQuestion() }
                        )
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(IBColor.line, lineWidth: 1)
                        )

                        Button {
                            submitQuickTextQuestion()
                        } label: {
                            Text("开始讲解")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.onAccent)
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .fill(quickQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? IBColor.textDisabled : IBColor.accent)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(quickQuestionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: 10) {
                        Button {
                            startBlankVoiceQA()
                        } label: {
                            HStack(spacing: 6) {
                                InkBridgeIcon(.chat, size: 15, color: IBColor.onAccent)
                                Text("不传图，直接开始连续语音对话")
                                    .font(IBFont.footnoteSemibold)
                                    .foregroundStyle(IBColor.onAccent)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.aiCyan)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("homeQA.voiceStartButton")

                        Button {
                            pasteImageFromClipboard()
                        } label: {
                            HStack(spacing: 5) {
                                InkBridgeIcon(.pasteCanvas, size: 14, color: IBColor.textSecondary)
                                Text("粘贴剪贴板图片")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textSecondary)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .fill(IBColor.surfaceSunken)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                    .stroke(IBColor.line, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 0)
                    }
                }
                .padding(16)
                .background(IBColor.surface)
                .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .stroke(IBColor.lineHairline, lineWidth: 1)
                )

                Text("支持直接从其他 App 拖入题图；解答完成后可随时点击右上角「保存」沉淀到书架，或导出离线 SVG。")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
    }

    private func inputActionTile(
        icon: InkBridgeIconName,
        tint: Color,
        title: String,
        detail: String,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                InkBridgeIcon(icon, size: 19, color: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)
                    Text(detail)
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textTertiary)
                        .lineLimit(2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(IBColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous))
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var floatingDeskFeedbackOverlay: some View {
        VStack(spacing: 8) {
            if let toast = savedToast {
                HStack(spacing: 10) {
                    Circle()
                        .fill(IBColor.success)
                        .frame(width: 6.5, height: 6.5)
                    Text("已保存至书架 · \(toast.title)")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(1)

                    if let onOpenSavedNotebook {
                        Button("打开笔记") {
                            let targetID = toast.id
                            savedToast = nil
                            lessonOwner.detachHost()
                            onOpenSavedNotebook(targetID)
                        }
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(Capsule(style: .continuous).fill(IBColor.accentSoft))
                        .buttonStyle(.plain)
                    }

                    Button {
                        savedToast = nil
                    } label: {
                        InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 13)
                .padding(.trailing, 7)
                .frame(minHeight: 36)
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .background(IBColor.glassStrong.opacity(0.65), in: Capsule(style: .continuous))
                .overlay(Capsule(style: .continuous).stroke(IBColor.lineStrong.opacity(0.7), lineWidth: 0.75))
                .ibShadow(.sm)
            } else if let statusMessage {
                HStack(spacing: 8) {
                    Circle()
                        .fill(isStatusError ? IBColor.danger : IBColor.success)
                        .frame(width: 6.5, height: 6.5)
                    Text(statusMessage)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .lineLimit(2)
                    Button {
                        self.statusMessage = nil
                    } label: {
                        InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 13)
                .padding(.trailing, 7)
                .padding(.vertical, 6)
                .frame(minHeight: 36)
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .background(IBColor.glassStrong.opacity(0.65), in: Capsule(style: .continuous))
                .overlay(Capsule(style: .continuous).stroke(IBColor.lineStrong.opacity(0.7), lineWidth: 0.75))
                .ibShadow(.sm)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 60)
    }

    // MARK: - 控制器绑定与多模态素材接入

    private func configureControllerCallbacks() {
        controller.onOpenAISettings = { [modelTab = $showingSettingsModelTab, settings = $showingSettings] in
            modelTab.wrappedValue = true
            settings.wrappedValue = true
        }
        controller.onCommitSave = { [weak libraryStore, notice = $pendingSaveNotice] payload in
            guard let libraryStore else { return .failure(CancellationError()) }
            switch await Self.savePayloadAsNewNotebook(payload, libraryStore: libraryStore) {
            case .success(let saved):
                notice.wrappedValue = .saved(saved)
                return .success("已保存为新笔记「\(saved.title)」")
            case .failure(let error):
                notice.wrappedValue = .failed("保存笔记失败：\(error.localizedDescription)")
                return .failure(error)
            }
        }
    }

    private func closeDesk() {
        photoImport?.cancel()
        photoImport = nil
        lessonOwner.detachHost()
        externalDisplay.ensureStandbyDisplayIfConnected()
        onClose()
    }

    private func openCameraSafely() {
        guard PhotoCamera.isAvailable else {
            cameraUnavailableAlert = "当前设备（或模拟器）未检测到可用后置相机，你可以改用「相册选图」或「导入文件」。"
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied || status == .restricted {
            cameraUnavailableAlert = "墨页尚未获得相机权限，请在「系统设置 → 墨页」开启相机权限，或直接从相册选图。"
            return
        }
        showingCamera = true
    }

    private func loadPhotosPickerItem(_ item: PhotosPickerItem) async {
        do {
            let result = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            guard let data = result, let image = UIImage(data: data) else {
                showStatus("无法读取所选照片，请换一张重试。", isError: true)
                return
            }
            await preparePickedImage(image, label: "相册题图")
        } catch {
            guard !Task.isCancelled else { return }
            showStatus("读取照片失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func pasteImageFromClipboard() {
        if let image = UIPasteboard.general.image {
            handlePickedImage(image, label: "剪贴板题图")
        } else {
            showStatus("剪贴板中暂无可用图片。", isError: true)
        }
    }

    private func handlePickedImage(_ image: UIImage, label: String) {
        photoImport?.cancel()
        photoImport = Task { await preparePickedImage(image, label: label) }
    }

    private func autoSubmitInitialImage(_ image: UIImage, prompt: String?) async {
        guard !Task.isCancelled else { return }
        let normalized = await Task.detached(priority: .userInitiated) {
            Self.encodeNormalizedJPEG(image: image, maxDimension: 2560)
        }.value
        guard !Task.isCancelled else { return }
        photoImport = nil
        guard let normalizedJPEG = normalized else {
            showStatus("题目图片处理失败，请重试。", isError: true)
            return
        }
        let trimmedPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePrompt = (trimmedPrompt?.isEmpty == false) ? trimmedPrompt : nil
        let source = LessonSource(
            kind: .photoAttachment,
            isReadOnly: true
        )
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: normalizedJPEG,
            preferredMode: .composite,
            initialQuestion: effectivePrompt
        )
        InkBridgeDiagnosticLogger.shared.log(
            .teaching,
            action: "home_qa_auto_submit",
            detail: "back=\(backButtonTitle), hasPrompt=\(effectivePrompt != nil)"
        )
        controller.prepare(material: draft, skipConfirmation: true)
        if let effectivePrompt {
            controller.submitTextQuestion(effectivePrompt)
        } else {
            controller.startTeaching()
        }
    }

    /// 相册退出动画期间不在主线程解码大图和压缩 JPEG。换题或关闭后丢弃迟到结果。
    private func preparePickedImage(_ image: UIImage, label: String) async {
        guard !Task.isCancelled else { return }
        let normalized = await Task.detached(priority: .userInitiated) {
            Self.encodeNormalizedJPEG(image: image, maxDimension: 2560)
        }.value
        guard !Task.isCancelled else { return }
        photoImport = nil
        guard let normalizedJPEG = normalized else {
            showStatus("图片处理失败，请重试。", isError: true)
            return
        }
        if controller.isSessionActive {
            controller.attachTemporaryImage(normalizedJPEG, label: label, mode: .composite)
        } else {
            let source = LessonSource(
                kind: .photoAttachment,
                isReadOnly: true
            )
            let draft = LessonMaterialDraft(
                source: source,
                compositeImageData: normalizedJPEG,
                preferredMode: .composite
            )
            controller.prepare(material: draft, skipConfirmation: !store.bindings.teaching.confirmMaterialBeforeSend)
        }
    }

    private func submitSketchImage(_ pngData: Data) {
        photoImport?.cancel()
        if controller.isSessionActive {
            controller.attachTemporaryImage(pngData, label: "手写草稿", mode: .composite)
        } else {
            let source = LessonSource(
                kind: .photoAttachment,
                isReadOnly: false
            )
            let draft = LessonMaterialDraft(
                source: source,
                compositeImageData: pngData,
                inkOnlyImageData: pngData,
                preferredMode: .composite
            )
            controller.prepare(material: draft, skipConfirmation: !store.bindings.teaching.confirmMaterialBeforeSend)
        }
    }

    private func handleImportedFile(at url: URL) {
        photoImport?.cancel()
        let accessed = url.startAccessingSecurityScopedResource()

        let ext = url.pathExtension.lowercased()
        let fileName = url.deletingPathExtension().lastPathComponent

        if ext == "pdf" {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let pdfDoc = PDFDocument(url: url), pdfDoc.pageCount > 0 else {
                showStatus("PDF 文件无法打开或为空。", isError: true)
                return
            }
            if pdfDoc.pageCount == 1 {
                renderAndPreparePDFPage(document: pdfDoc, pageIndex: 0, fileName: fileName)
            } else {
                pendingPDF = PendingPDFDocument(fileName: fileName, document: pdfDoc)
            }
            return
        }

        if OfficeAndMarkdownImporter.isImageFile(url) {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
                showStatus("无法读取该图片文件。", isError: true)
                return
            }
            handlePickedImage(image, label: fileName)
            return
        }

        // Word / Excel / PPT / RTF 文档：先安全拷贝到临时文件后异步转换为 PDF（支持多页选页或直接解析正文送答疑）
        if OfficeAndMarkdownImporter.wordExtensions.contains(ext)
            || OfficeAndMarkdownImporter.excelExtensions.contains(ext)
            || OfficeAndMarkdownImporter.pptExtensions.contains(ext) {
            let tempCopy = FileManager.default.temporaryDirectory
                .appendingPathComponent("homeqa-office-\(UUID().uuidString).\(ext)")
            let copiedOK: Bool
            do {
                let rawData = try Data(contentsOf: url)
                try rawData.write(to: tempCopy, options: .atomic)
                copiedOK = true
            } catch {
                copiedOK = false
            }
            if accessed { url.stopAccessingSecurityScopedResource() }
            guard copiedOK else {
                showStatus("无法读取文档「\(url.lastPathComponent)」。", isError: true)
                return
            }

            showStatus("正在离线解析「\(fileName)」…", isError: false)
            photoImport = Task { @MainActor in
                defer { try? FileManager.default.removeItem(at: tempCopy) }
                do {
                    let converted = try await OfficeAndMarkdownImporter.convertToPDF(
                        sourceURL: tempCopy,
                        title: fileName
                    )
                    defer { converted.cleanup() }
                    guard !Task.isCancelled else { return }
                    if let pdfData = try? Data(contentsOf: converted.pdfURL),
                       let pdfDoc = PDFDocument(data: pdfData),
                       pdfDoc.pageCount > 0 {
                        statusMessage = nil
                        if pdfDoc.pageCount == 1 {
                            renderAndPreparePDFPage(document: pdfDoc, pageIndex: 0, fileName: fileName)
                        } else {
                            pendingPDF = PendingPDFDocument(fileName: fileName, document: pdfDoc)
                        }
                        return
                    }
                    let fallbackText = String(converted.extractedText.prefix(6_000))
                    if !fallbackText.isEmpty {
                        statusMessage = nil
                        preparePlainTextMaterial(fileName: fileName, text: fallbackText)
                    } else {
                        showStatus("未能从该文档提取有效内容。", isError: true)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    let fallbackText = await OfficeAndMarkdownImporter.extractReadableText(from: tempCopy)
                    let bounded = String(fallbackText.prefix(6_000))
                    if !bounded.isEmpty {
                        statusMessage = nil
                        preparePlainTextMaterial(fileName: fileName, text: bounded)
                    } else {
                        showStatus("导入文档失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
            return
        }

        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        // 纯文本 / Markdown / HTML 文件
        guard let rawData = try? Data(contentsOf: url) else {
            showStatus("无法读取该文件。", isError: true)
            return
        }
        let rawString: String
        if let utf8 = String(data: rawData, encoding: .utf8) {
            rawString = utf8
        } else if let utf16 = String(data: rawData, encoding: .unicode) {
            rawString = utf16
        } else {
            let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            rawString = String(data: rawData, encoding: gbEncoding) ?? String(decoding: rawData, as: UTF8.self)
        }
        let cleanedText = ext == "html" || ext == "htm"
            ? Self.stripHTMLToPlainText(rawString)
            : rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = String(cleanedText.prefix(6_000))
        guard !bounded.isEmpty else {
            showStatus("所选文件内容为空。", isError: true)
            return
        }

        preparePlainTextMaterial(fileName: fileName, text: bounded)
    }

    private func preparePlainTextMaterial(fileName: String, text: String) {
        let source = LessonSource(
            kind: .fileAttachment,
            summary: fileName,
            ocrText: text,
            isReadOnly: true
        )
        let draft = LessonMaterialDraft(
            source: source,
            existingSummary: text,
            initialQuestion: "请结合这份材料帮我讲解重点题目。"
        )
        controller.prepare(material: draft, skipConfirmation: !store.bindings.teaching.confirmMaterialBeforeSend)
    }

    private func renderAndPreparePDFPage(document: PDFDocument, pageIndex: Int, fileName: String) {
        guard let page = document.page(at: pageIndex) else {
            showStatus("未找到指定的 PDF 页面。", isError: true)
            return
        }
        guard let renderedJPEG = Self.renderPDFPageToJPEG(page, maxDimension: 2048) else {
            showStatus("PDF 页面渲染失败。", isError: true)
            return
        }
        let extractedText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageLabel = "\(fileName) · 第 \(pageIndex + 1) 页"
        let source = LessonSource(
            kind: .fileAttachment,
            summary: pageLabel,
            ocrText: extractedText.map { String($0.prefix(4_000)) },
            isReadOnly: true
        )
        let draft = LessonMaterialDraft(
            source: source,
            compositeImageData: renderedJPEG,
            fullViewportImageData: renderedJPEG,
            preferredMode: .composite,
            existingSummary: extractedText.map { String($0.prefix(1_200)) } ?? ""
        )
        controller.prepare(material: draft, skipConfirmation: !store.bindings.teaching.confirmMaterialBeforeSend)
    }

    private func startBlankVoiceQA() {
        photoImport?.cancel()
        controller.startBlankSession()
        controller.startLiveConversation()
    }

    private func submitQuickTextQuestion() {
        let trimmed = quickQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        quickQuestionText = ""
        photoImport?.cancel()
        controller.startBlankSession()
        controller.submitTextQuestion(trimmed)
    }

    // MARK: - 一键保存为原生新笔记 & 导出静态 SVG

    private static func savePayloadAsNewNotebook(
        _ payload: LessonSavePayload, libraryStore: LibraryStore
    ) async -> Result<SavedNotebookToast, Error> {
        let notebookID = UUID()
        let title = payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "AI 答疑 \(Date.now.formatted(date: .abbreviated, time: .shortened))"
            : payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaults = PageDefaults(
            template: .blank,
            paperColor: .white,
            pageSize: UserDefaults.standard.defaultPageSize
        )

        do {
            let savedManifest = try await libraryStore.assemble(notebookID) { package in
                var firstPage = defaults.newPage()
                let pageSize = firstPage.size
                let margin: CGFloat = 36
                let contentWidth = max(120, pageSize.width - margin * 2)
                var items: [PageItem] = []
                var nextTopY: CGFloat = margin

                // 1. 写入静态板书画面（若有）
                if let pngData = payload.snapshotPNGData,
                   !pngData.isEmpty,
                   let img = UIImage(data: pngData),
                   img.size.width > 0, img.size.height > 0 {
                    let assetFile = try await package.writeAsset(pngData, ext: "png")
                    let maxImgHeight = min(pageSize.height * 0.62, 520)
                    let scale = min(contentWidth / img.size.width, maxImgHeight / img.size.height)
                    let fitted = CGSize(
                        width: (img.size.width * scale).rounded(),
                        height: (img.size.height * scale).rounded()
                    )
                    let center = CGPoint(
                        x: pageSize.width * 0.5,
                        y: nextTopY + fitted.height * 0.5
                    )
                    items.append(PageItem(content: .image(file: assetFile), center: center, size: fitted))
                    nextTopY += fitted.height + 20
                }

                // 2. 写入讲题摘要文本框（若有）
                let summary = payload.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !summary.isEmpty {
                    let box = TextBox(string: "\(title)\n\n\(summary)", fontSize: 15, isBold: false)
                    let estimatedHeight = min(max(80, pageSize.height - nextTopY - margin), 240)
                    let center = CGPoint(x: pageSize.width * 0.5, y: nextTopY + estimatedHeight * 0.5)
                    items.append(PageItem(content: .text(box), center: center, size: CGSize(width: contentWidth, height: estimatedHeight)))
                }

                firstPage.items = items

                // 3. 若包含可编辑矢量笔迹，将 board550 折线映射为原生 PKDrawing
                let drawing = Self.buildPKDrawing(
                    fromBoard550Strokes: payload.boardStrokes,
                    colorsHex: payload.strokeColorsHex,
                    targetRect: CGRect(
                        x: margin,
                        y: margin,
                        width: contentWidth,
                        height: min(contentWidth * (548.0 / 550.0), pageSize.height - margin * 2)
                    )
                )

                var cover = CoverSpec.defaultCloth(for: notebookID)
                cover.style = .firstPage
                var manifest = NotebookManifest(
                    id: notebookID,
                    title: title,
                    cover: cover,
                    defaults: defaults,
                    pages: [firstPage]
                )
                manifest.library.lastOpenedAt = .now

                if drawing.strokes.isEmpty {
                    try await package.create(manifest)
                    return manifest
                } else {
                    let receipt = try await package.write(SaveSnapshot(manifest: manifest, ink: [firstPage.id: drawing]))
                    return receipt.manifest
                }
            }

            libraryStore.index(savedManifest)
            return .success(SavedNotebookToast(id: notebookID, title: title))
        } catch {
            return .failure(error)
        }
    }

    private func showSavedToast(_ toast: SavedNotebookToast) {
        toastDismissTask?.cancel()
        savedToast = toast
        statusMessage = nil
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            if savedToast == toast {
                savedToast = nil
            }
        }
    }

    private func showStatus(_ message: String, isError: Bool) {
        toastDismissTask?.cancel()
        savedToast = nil
        statusMessage = message
        isStatusError = isError
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            if statusMessage == message {
                statusMessage = nil
            }
        }
    }

    // MARK: - 图像 / PDF / HTML / PKDrawing 纯辅助方法

    private nonisolated static func encodeNormalizedJPEG(image: UIImage, maxDimension: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let pixelW = size.width * max(image.scale, 1)
        let pixelH = size.height * max(image.scale, 1)
        let ratio = min(1.0, maxDimension / max(pixelW, pixelH))
        let target = CGSize(width: max(1, (pixelW * ratio).rounded()), height: max(1, (pixelH * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.91) { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private static func renderPDFPageToJPEG(_ page: PDFPage, maxDimension: CGFloat) -> Data? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2.5, maxDimension / max(bounds.width, bounds.height))
        let target = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.88) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: target.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
    }

    private static func stripHTMLToPlainText(_ html: String) -> String {
        var text = html
        if let scriptRegex = try? NSRegularExpression(pattern: #"<(script|style)[^>]*>[\s\S]*?</\1>"#, options: [.caseInsensitive]) {
            text = scriptRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        if let tagRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#) {
            text = tagRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
        }
        text = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
        if let spaceRegex = try? NSRegularExpression(pattern: #"[ \t\r\n]{2,}"#) {
            text = spaceRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildPKDrawing(
        fromBoard550Strokes strokes: [[CGPoint]],
        colorsHex: [String],
        targetRect: CGRect
    ) -> PKDrawing {
        guard !strokes.isEmpty else { return PKDrawing() }
        let scale = min(targetRect.width / 550.0, targetRect.height / 548.0)
        let originX = targetRect.minX + (targetRect.width - 550.0 * scale) * 0.5
        let originY = targetRect.minY + (targetRect.height - 548.0 * scale) * 0.5

        var pkStrokes: [PKStroke] = []
        pkStrokes.reserveCapacity(strokes.count)

        for (index, polyline) in strokes.enumerated() {
            guard polyline.count >= 2 else { continue }
            let hex = index < colorsHex.count ? colorsHex[index] : "#1C2A42"
            let inkColor = InkColor(hex: hex) ?? .graphite
            let uiColor = UIColor(
                red: CGFloat(inkColor.red),
                green: CGFloat(inkColor.green),
                blue: CGFloat(inkColor.blue),
                alpha: CGFloat(inkColor.alpha)
            )
            let ink = PKInk(.pen, color: uiColor)
            let points: [PKStrokePoint] = polyline.enumerated().map { ptIdx, pt in
                let mapped = CGPoint(x: originX + pt.x * scale, y: originY + pt.y * scale)
                return PKStrokePoint(
                    location: mapped,
                    timeOffset: TimeInterval(ptIdx) * 0.008,
                    size: CGSize(width: 2.6, height: 2.6),
                    opacity: 1.0,
                    force: 1.0,
                    azimuth: 0,
                    altitude: .pi / 2
                )
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            pkStrokes.append(PKStroke(ink: ink, path: path))
        }
        return PKDrawing(strokes: pkStrokes)
    }
}

// MARK: - PDF 多页选择器（用于首页答疑台选取指定页渲染为题图）

private struct HomeQAPDFPagePickerSheet: View {
    let fileName: String
    let document: PDFDocument
    let onSelectPage: (Int) -> Void
    let onCancel: () -> Void

    @State private var selectedIndex: Int = 0
    @State private var previewImage: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    IBColor.surfaceSunken
                    if let previewImage {
                        Image(uiImage: previewImage)
                            .resizable()
                            .scaledToFit()
                            .padding(20)
                            .ibShadow(.page)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle().fill(IBColor.line).frame(height: 1)

                HStack(spacing: 12) {
                    Button {
                        if selectedIndex > 0 { selectedIndex -= 1 }
                    } label: {
                        InkBridgeIcon(.chevronLeft, size: 15, color: selectedIndex > 0 ? IBColor.textPrimary : IBColor.textDisabled)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedIndex == 0)

                    Text("第 \(selectedIndex + 1) / \(document.pageCount) 页")
                        .font(IBFont.footnoteSemibold.monospacedDigit())
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(minWidth: 96)

                    Button {
                        if selectedIndex + 1 < document.pageCount { selectedIndex += 1 }
                    } label: {
                        InkBridgeIcon(.chevronRight, size: 15, color: selectedIndex + 1 < document.pageCount ? IBColor.textPrimary : IBColor.textDisabled)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedIndex + 1 >= document.pageCount)

                    Spacer()

                    Button("选取此页讲题") {
                        onSelectPage(selectedIndex)
                    }
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.onAccent)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: IBRadius.md).fill(IBColor.accent))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(IBColor.surface)
            }
            .navigationTitle("选择 PDF 页面 · \(fileName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
            .onAppear { updatePreview() }
            .onChange(of: selectedIndex) { _, _ in updatePreview() }
        }
    }

    private func updatePreview() {
        guard let page = document.page(at: selectedIndex) else {
            previewImage = nil
            return
        }
        previewImage = page.thumbnail(of: CGSize(width: 960, height: 1280), for: .mediaBox)
    }
}

// MARK: - 临时手写草稿板（PencilKit，不自动落盘笔记）

private struct HomeQAScratchpadSheet: View {
    let onSubmit: (Data) -> Void
    let onCancel: () -> Void

    @State private var canvasView = PKCanvasView()
    @State private var isEraser = false
    @State private var errorHint: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        isEraser = false
                        canvasView.tool = PKInkingTool(.pen, color: .label, width: 3.0)
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(.pen, size: 14, color: !isEraser ? IBColor.accent : IBColor.textSecondary)
                            Text("黑笔")
                                .font(IBFont.caption)
                                .foregroundStyle(!isEraser ? IBColor.accent : IBColor.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(!isEraser ? IBColor.accentSoft : IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)

                    Button {
                        isEraser = true
                        canvasView.tool = PKEraserTool(.vector)
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(.eraserPartial, size: 14, color: isEraser ? IBColor.accent : IBColor.textSecondary)
                            Text("橡皮")
                                .font(IBFont.caption)
                                .foregroundStyle(isEraser ? IBColor.accent : IBColor.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(isEraser ? IBColor.accentSoft : IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)

                    Button {
                        canvasView.drawing = PKDrawing()
                        errorHint = nil
                    } label: {
                        HStack(spacing: 5) {
                            InkBridgeIcon(.trash, size: 14, color: IBColor.textSecondary)
                            Text("清空")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: IBRadius.sm).fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if let errorHint {
                        Text(errorHint)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.warning)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(IBColor.surface)

                Rectangle().fill(IBColor.line).frame(height: 1)

                HomeQAScratchpadCanvasRepresentable(canvasView: $canvasView)
                    .background(Color.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("临时手写草稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发给老师讲解") {
                        submitDrawing()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func submitDrawing() {
        let drawing = canvasView.drawing
        guard !drawing.strokes.isEmpty else {
            errorHint = "请先写下题目或图形"
            return
        }
        let cropBounds = drawing.bounds.insetBy(dx: -32, dy: -32)
        let renderRect = cropBounds.width > 120 && cropBounds.height > 120
            ? cropBounds
            : CGRect(
                x: cropBounds.midX - max(cropBounds.width, 240) * 0.5,
                y: cropBounds.midY - max(cropBounds.height, 240) * 0.5,
                width: max(cropBounds.width, 240),
                height: max(cropBounds.height, 240)
            )

        let rawImage = drawing.image(from: renderRect, scale: 2.0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let targetSize = CGSize(width: rawImage.size.width * rawImage.scale, height: rawImage.size.height * rawImage.scale)
        let png = UIGraphicsImageRenderer(size: targetSize, format: format).pngData { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            rawImage.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        onSubmit(png)
    }
}

private struct HomeQAScratchpadCanvasRepresentable: UIViewRepresentable {
    @Binding var canvasView: PKCanvasView

    func makeUIView(context: Context) -> PKCanvasView {
        canvasView.drawingPolicy = .anyInput
        canvasView.backgroundColor = .white
        canvasView.overrideUserInterfaceStyle = .light
        canvasView.tool = PKInkingTool(.pen, color: .black, width: 3.0)
        return canvasView
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {}
}

// MARK: - 中文输入法组合态安全输入框（markedTextRange != nil 时回车仅确认候选）

private struct HomeQAIMEAwareTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let onCommit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onCommit: onCommit)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.font = UIFont.systemFont(ofSize: 15, weight: .regular)
        field.textColor = UIColor.label
        field.returnKeyType = .send
        field.enablesReturnKeyAutomatically = false
        field.clearButtonMode = .whileEditing
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.onCommit = onCommit
        if uiView.markedTextRange == nil, uiView.text != text {
            uiView.text = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        @Binding var text: String
        var onCommit: () -> Void

        init(text: Binding<String>, onCommit: @escaping () -> Void) {
            self._text = text
            self.onCommit = onCommit
        }

        @objc func editingChanged(_ sender: UITextField) {
            guard sender.markedTextRange == nil else { return }
            let next = sender.text ?? ""
            if text != next {
                text = next
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            // 组合输入中（拼音候选未上屏）绝不触发提交
            if textField.markedTextRange != nil {
                return false
            }
            let current = textField.text ?? ""
            if text != current {
                text = current
            }
            onCommit()
            return false
        }
    }
}
