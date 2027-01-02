import SwiftUI
import SwiftData
import UIKit
import PhotosUI
import PDFKit
import InkBridgeKit
import InkBridgeAuthoring

// MARK: - 书架导航筛选范围与搜索维度

public enum IBLibraryNavFilter: Hashable, Sendable {
    case all
    case recent
    case unfiled
    case starred
    case aiStaging
    case trash
    case subject(UUID)
}

public enum IBLibraryViewMode: String, CaseIterable, Sendable {
    case grid
    case list
}

public enum IBLibrarySearchScope: String, CaseIterable, Sendable {
    case byName
    case byContent

    var title: String {
        switch self {
        case .byName: return "按名称"
        case .byContent: return "按内容"
        }
    }
}

// MARK: - InkBridgeLibraryChrome（墨页中文书架主视图）

struct InkBridgeLibraryChrome: View {
    private struct StagedLinkNotice: Equatable {
        let id = UUID()
        let item: HTMLCoursewareItem
        let destinationName: String
    }

    private struct BatchTransferWarning: Equatable {
        let documents: [UnifiedShelfDocument]
        let totalBytes: Int64
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    @AppStorage(SettingsKey.evenHighlights) private var evenHighlights = false
    @Query(sort: \NotebookRecord.modifiedAt, order: .reverse) private var nativeRecords: [NotebookRecord]

    @Bindable var coursewareStore: CoursewareStore

    var onOpenNativeNotebook: (UUID) -> Void
    var onOpenHTMLCourseware: (HTMLCoursewareItem) -> Void
    var onCreatePaperNote: (PaperPattern, UUID?) -> Void
    var onCreateNotebookWithSpec: (IBNotebookCreationSpec) -> Void
    var onCreateWhiteboard: (UUID?) -> Void
    var onImportFiles: () -> Void
    var onImportLocalFiles: (UUID?) -> Void
    var onImportPhotos: ([UIImage], UUID?) -> Void
    var onScanDocument: (UUID?) -> Void
    var onOpenLANImport: () -> Void
    var onOpenHomeQA: () -> Void
    var onOpenSettings: () -> Void
    var onExportDocumentPDF: (UnifiedShelfDocument) -> Void
    var onExportDocumentHTML: (UnifiedShelfDocument) -> Void
    var onBatchExportDocuments: ([UnifiedShelfDocument], DocumentExportSheet.Format) -> Void

    @State private var selectedFilter: IBLibraryNavFilter = .all
    @State private var viewMode: IBLibraryViewMode = .grid
    @State private var sortOrder: UnifiedShelfSortOrder = .modifiedDescending
    @State private var searchQuery: String = ""
    @State private var isSearchExpanded: Bool = false
    @State private var searchScope: IBLibrarySearchScope = .byName
    @State private var contentSearchMatchIDs: Set<UUID>? = nil
    @State private var isSearchingContent: Bool = false
    @FocusState private var isSearchFieldFocused: Bool
    @Namespace private var topBarGlassNS
    @State private var selectedDocumentID: UUID?

    // 新建/导入液态玻璃悬浮操作卡片状态
    @State private var showingCreateImportCard = false

    // 主页多选模式状态
    @State private var isMultiSelectMode = false
    @State private var selectedMultiIDs: Set<UUID> = []
    @State private var confirmingBatchDelete = false
    @State private var pendingBatchTransferWarning: BatchTransferWarning?
    @State private var isPreparingBatchTransfer = false
    @State private var batchNoticeText: String?
    @State private var batchNoticeDismissTask: Task<Void, Never>?

    // 局域网传输脉冲状态
    @State private var lanPulseAnimating = false

    // 新建分隔线 / 主题 / 重命名弹窗状态
    @State private var showingNewDividerAlert = false
    @State private var newDividerName = ""
    @State private var addingSubjectDividerID: UUID?
    @State private var showingNewSubjectAlert = false
    @State private var newSubjectName = ""
    @State private var newSubjectColorHex = "#1E78FF"

    @State private var renamingDoc: UnifiedShelfDocument?
    @State private var renameText = ""
    @State private var confirmingCatalogReset = false
    @State private var catalogResetAbortMessage: String?
    @State private var pendingDeleteSubject: CoursewareSubject?
    @State private var pendingCoursewarePurge: HTMLCoursewareItem?
    @State private var pendingDeleteStaged: InkStagedCourseware?
    @State private var busyStagedIDs: Set<String> = []
    @State private var stagedLinkNotice: StagedLinkNotice?
    @State private var linkNoticeDismissTask: Task<Void, Never>?
    @State private var archiveErrorMessage: String?
    @State private var authoring: CourseAuthoringPresenter

    init(
        coursewareStore: CoursewareStore = .shared,
        authoringTasks: CourseAuthoringTasks? = nil,
        onOpenNativeNotebook: @escaping (UUID) -> Void = { _ in },
        onOpenHTMLCourseware: @escaping (HTMLCoursewareItem) -> Void = { _ in },
        onCreatePaperNote: @escaping (PaperPattern, UUID?) -> Void = { _, _ in },
        onCreateNotebookWithSpec: @escaping (IBNotebookCreationSpec) -> Void = { _ in },
        onCreateWhiteboard: @escaping (UUID?) -> Void = { _ in },
        onImportFiles: @escaping () -> Void = {},
        onImportLocalFiles: @escaping (UUID?) -> Void = { _ in },
        onImportPhotos: @escaping ([UIImage], UUID?) -> Void = { _, _ in },
        onScanDocument: @escaping (UUID?) -> Void = { _ in },
        onOpenLANImport: @escaping () -> Void = {},
        onOpenHomeQA: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {},
        onExportDocumentPDF: @escaping (UnifiedShelfDocument) -> Void = { _ in },
        onExportDocumentHTML: @escaping (UnifiedShelfDocument) -> Void = { _ in },
        onBatchExportDocuments: @escaping ([UnifiedShelfDocument], DocumentExportSheet.Format) -> Void = { _, _ in }
    ) {
        self._authoring = State(initialValue: CourseAuthoringPresenter(tasks: authoringTasks))
        self.coursewareStore = coursewareStore
        self.onOpenNativeNotebook = onOpenNativeNotebook
        self.onOpenHTMLCourseware = onOpenHTMLCourseware
        self.onCreatePaperNote = onCreatePaperNote
        self.onCreateNotebookWithSpec = onCreateNotebookWithSpec
        self.onCreateWhiteboard = onCreateWhiteboard
        self.onImportFiles = onImportFiles
        self.onImportLocalFiles = onImportLocalFiles
        self.onImportPhotos = onImportPhotos
        self.onScanDocument = onScanDocument
        self.onOpenLANImport = onOpenLANImport
        self.onOpenHomeQA = onOpenHomeQA
        self.onOpenSettings = onOpenSettings
        self.onExportDocumentPDF = onExportDocumentPDF
        self.onExportDocumentHTML = onExportDocumentHTML
        self.onBatchExportDocuments = onBatchExportDocuments
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: IBLayout.sidebarWidth)
                mainWorkspace
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(IBColor.bgWorkbench.ignoresSafeArea())

            if showingCreateImportCard {
                createImportOverlay
                    .zIndex(40)
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: showingCreateImportCard)
        .courseAuthoring(authoring, open: onOpenHTMLCourseware)
        .onAppear {
            coursewareStore.syncSubjectsWithLibrary(libraryStore)
            if coursewareStore.lanVisualStatus == .transferring {
                lanPulseAnimating = true
            }
        }
        .onChange(of: coursewareStore.lanVisualStatus) { _, status in
            lanPulseAnimating = (status == .transferring)
        }
        .task(id: authoring.refresh) {
            await authoring.refreshStaged()
        }
        .task(id: parkedStagingRefreshKey) {
            await authoring.refreshStaged()
        }
        .task(id: contentSearchTaskKey) {
            await runContentSearchIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await authoring.refreshStaged() }
            }
        }
        .onChange(of: selectedFilter) { _, filter in
            if filter == .aiStaging {
                Task { await authoring.refreshStaged() }
            }
            if isMultiSelectMode {
                selectedMultiIDs.removeAll()
            }
            InkBridgeDiagnosticLogger.shared.log(.shelf, action: "filter.change", detail: currentHeaderTitle)
        }
        .onReceive(NotificationCenter.default.publisher(for: .inkBridgeCoursewareHTMLDidUpdate).receive(on: DispatchQueue.main)) { _ in
            Task { await authoring.refreshStaged() }
        }
        .onDisappear {
            linkNoticeDismissTask?.cancel()
            linkNoticeDismissTask = nil
            batchNoticeDismissTask?.cancel()
            batchNoticeDismissTask = nil
        }
        .alert("移入废纸篓？", isPresented: $confirmingBatchDelete) {
            Button("取消", role: .cancel) {}
            Button("移入废纸篓（\(selectedMultiDocuments.count) 份）", role: .destructive) {
                performBatchTrash()
            }
        } message: {
            Text("选中的 \(selectedMultiDocuments.count) 份笔记与课件将被移入废纸篓，稍后仍可在废纸篓中恢复。")
        }
        .alert(
            "选中文件较多，确认转入「AI 制作课件」？",
            isPresented: Binding(
                get: { pendingBatchTransferWarning != nil },
                set: { if !$0 { pendingBatchTransferWarning = nil } }
            ),
            presenting: pendingBatchTransferWarning
        ) { warning in
            Button("取消", role: .cancel) { pendingBatchTransferWarning = nil }
            Button("继续转入") {
                let docs = warning.documents
                pendingBatchTransferWarning = nil
                Task { await executeBatchTransferToAuthoring(docs) }
            }
        } message: { warning in
            let sizeText = ByteCountFormatter.string(fromByteCount: warning.totalBytes, countStyle: .file)
            Text("当前已选中 \(warning.documents.count) 份文件（预计约 \(sizeText)）。一次转入较多或较大文件可能耗时较长并占用较多 AI 上下文，是否继续转入「AI 制作课件」进行批量改编？")
        }
        .alert("新建分隔线", isPresented: $showingNewDividerAlert) {
            TextField("例如：高三 · 一轮复习", text: $newDividerName)
            Button("取消", role: .cancel) { newDividerName = "" }
            Button("创建") {
                _ = coursewareStore.createDivider(name: newDividerName)
                newDividerName = ""
            }
        }
        .alert("新建主题", isPresented: $showingNewSubjectAlert) {
            TextField("例如：数学 / 物理 / 化学", text: $newSubjectName)
            Button("取消", role: .cancel) { newSubjectName = "" }
            Button("创建") {
                let hex = IBPalette.subjectColors.first(where: { $0.name == newSubjectName.trimmingCharacters(in: .whitespaces) })?.hex ?? newSubjectColorHex
                _ = coursewareStore.createSubject(
                    name: newSubjectName,
                    colorHex: hex,
                    dividerId: addingSubjectDividerID,
                    syncToLibrary: libraryStore
                )
                newSubjectName = ""
            }
        }
        .alert("重命名笔记", isPresented: Binding(get: { renamingDoc != nil }, set: { if !$0 { renamingDoc = nil } })) {
            TextField("输入新名称", text: $renameText)
            Button("取消", role: .cancel) { renamingDoc = nil }
            Button("保存") {
                if let doc = renamingDoc {
                    commitRename(doc, to: renameText)
                }
                renamingDoc = nil
            }
        }
        .alert("保留备份并新建空目录？", isPresented: $confirmingCatalogReset) {
            Button("取消", role: .cancel) {}
            Button("确认重建目录", role: .destructive) {
                let succeeded = coursewareStore.resetCatalogAfterBackup()
                if !succeeded {
                    catalogResetAbortMessage = coursewareStore.catalogLoadError
                        ?? "备份原目录失败，已中止重建以保护原数据。"
                }
            }
        } message: {
            Text(catalogResetConfirmationMessage)
        }
        .alert(
            "目录重建已中止",
            isPresented: Binding(get: { catalogResetAbortMessage != nil }, set: { if !$0 { catalogResetAbortMessage = nil } })
        ) {
            Button("确定", role: .cancel) { catalogResetAbortMessage = nil }
        } message: {
            Text(catalogResetAbortMessage ?? "")
        }
        .alert(
            "移除主题「\(pendingDeleteSubject?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteSubject != nil }, set: { if !$0 { pendingDeleteSubject = nil } })
        ) {
            Button("取消", role: .cancel) { pendingDeleteSubject = nil }
            Button("仅移除主题分类", role: .destructive) {
                if let subject = pendingDeleteSubject {
                    if selectedFilter == .subject(subject.id) { selectedFilter = .all }
                    coursewareStore.deleteSubject(id: subject.id)
                }
                pendingDeleteSubject = nil
            }
        } message: {
            Text("仅移除主题分类，不会删除该主题下的原有笔记与文件夹。")
        }
        .alert(
            "彻底删除课件？",
            isPresented: Binding(get: { pendingCoursewarePurge != nil }, set: { if !$0 { pendingCoursewarePurge = nil } }),
            presenting: pendingCoursewarePurge
        ) { item in
            Button("取消", role: .cancel) {}
            Button("彻底删除", role: .destructive) {
                archiveErrorMessage = coursewareStore.permanentlyDeleteTrashedItem(id: item.id)
            }
        } message: { item in
            Text("「\(item.title)」的课件、手写批注、备份及关联的 AI 编辑草稿、版本和对话都会被删除。此操作无法撤销。")
        }
        .alert(
            "删除暂存课件？",
            isPresented: Binding(get: { pendingDeleteStaged != nil }, set: { if !$0 { pendingDeleteStaged = nil } }),
            presenting: pendingDeleteStaged
        ) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await deleteStagedCourseware(item) }
            }
        } message: { item in
            Text("「\(AIStagingFilter.displayTitle(for: item))」（\(item.name)）及其对应的草稿与对话记录将被永久删除，此操作无法撤销。")
        }
        .alert(
            "操作提示",
            isPresented: Binding(get: { archiveErrorMessage != nil }, set: { if !$0 { archiveErrorMessage = nil } })
        ) {
            Button("确定", role: .cancel) { archiveErrorMessage = nil }
        } message: {
            Text(archiveErrorMessage ?? "")
        }
    }

    // MARK: - 左侧 256pt 书架导航栏

    /// 全屏隐藏状态栏态保持紧凑 16pt 左边距零多余留白；仅当窗口化模式或 Mac 出现左上角红黄绿灯时平滑右让。
    private var sidebarHeaderLeadingPadding: CGFloat {
        windowChromeMetrics.hasLeadingTrafficLights
            ? windowChromeMetrics.leadingTrafficLightsInset + 8
            : 16
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 品牌头：高度严格对齐右侧 60pt libraryTopBar，全屏零多余留白，窗口化态自动避让左上角红黄绿灯
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(IBColor.textPrimary)
                        .frame(width: 24, height: 24)
                    InkBridgeIcon(.fountainPen, size: 14, color: IBColor.paper)
                }
                Text("墨页")
                    .font(IBFont.headlineBold)
                    .foregroundStyle(IBColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onOpenSettings) {
                    InkBridgeIcon(.settings, size: IBLayout.iconSm, color: IBColor.textSecondary)
                        .frame(width: 32, height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: IBRadius.md))
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous), prominent: true)
                .accessibilityLabel("设置")
            }
            .frame(height: 60)
            .padding(.leading, sidebarHeaderLeadingPadding)
            .padding(.trailing, 14)
            .animation(IBMotion.easeBase, value: sidebarHeaderLeadingPadding)

            Rectangle().fill(IBColor.line).frame(height: 1)

            VStack(alignment: .leading, spacing: 1) {
                ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    navItem(filter: .all, icon: .note, title: "全部笔记", count: allActiveCount)
                    navItem(filter: .recent, icon: .clock, title: "最近", count: recentCount)
                    navItem(filter: .unfiled, icon: .tray, title: "未分类", count: unfiledCount)
                    navItem(filter: .starred, icon: .star, title: "收藏", count: starredCount)
                    navItem(filter: .aiStaging, icon: .aiSpark, title: "AI 课件暂存", count: authoring.staged.count)
                    navItem(filter: .trash, icon: .trash, title: "废纸篓", count: trashedRecords.count + coursewareStore.trashedItems.count)

                    // 可折叠分隔线 + 学科色标主题
                    ForEach(coursewareStore.dividers.sorted(by: { $0.sortOrder < $1.sortOrder })) { divider in
                        dividerSection(divider)
                    }

                    // 未归属任何分隔线的独立主题
                    let orphanSubjects = coursewareStore.subjects
                        .filter { $0.dividerId == nil }
                        .sorted(by: { $0.sortOrder < $1.sortOrder })
                    if !orphanSubjects.isEmpty {
                        HStack(spacing: 4) {
                            Text("其他主题")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.textTertiary)
                            Spacer()
                            Button {
                                addingSubjectDividerID = nil
                                newSubjectColorHex = "#1E78FF"
                                showingNewSubjectAlert = true
                            } label: {
                                InkBridgeIcon(.plus, size: 13, color: IBColor.textTertiary)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(height: 30)
                        .padding(.top, 12)
                        .padding(.horizontal, 6)

                        ForEach(orphanSubjects) { subject in
                            subjectRow(subject)
                        }
                    }

                    // 快捷新建分隔线/主题按钮
                    HStack(spacing: 14) {
                        Button {
                            showingNewDividerAlert = true
                        } label: {
                            HStack(spacing: 5) {
                                InkBridgeIcon(.folderDivider, size: 15, color: IBColor.textTertiary)
                                Text("新建分隔线")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            addingSubjectDividerID = coursewareStore.dividers.first?.id
                            showingNewSubjectAlert = true
                        } label: {
                            HStack(spacing: 5) {
                                InkBridgeIcon(.plus, size: 14, color: IBColor.textTertiary)
                                Text("新建主题")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 8)
                }
            }

            Spacer(minLength: 10)

            // 左侧栏最下方：左右并排两块（左：AI 实时答疑，右：AI 制作课件），克制高级纸墨玻璃层级，彻底移除原局域网 IP 条
            sidebarBottomDualActionDock
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .background(IBColor.surfaceSunken.ignoresSafeArea(edges: .vertical))
        .overlay(alignment: .trailing) {
            Rectangle().fill(IBColor.line).frame(width: 1).ignoresSafeArea(edges: .vertical)
        }
    }

    private var sidebarBottomDualActionDock: some View {
        let qaEnabled = UnifiedAIServiceStore.shared.bindings.teaching.isEnabled
        return VStack(spacing: 0) {
            Rectangle()
                .fill(IBColor.line)
                .frame(height: 1)
                .padding(.bottom, 10)

            HStack(spacing: 8) {
                // 左块：AI 实时答疑
                Button {
                    InkBridgeDiagnosticLogger.shared.log(.teaching, action: "shelf.openHomeQA")
                    onOpenHomeQA()
                } label: {
                    VStack(spacing: 7) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .fill(IBColor.sRGB("#0E7C94", opacity: qaEnabled ? 0.12 : 0.06))
                                .frame(width: 30, height: 30)
                            IBQASidebarEmblem(color: qaEnabled ? IBColor.sRGB("#0E7C94") : IBColor.textTertiary)
                                .frame(width: 17, height: 17)
                        }
                        Text("AI 实时答疑")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(qaEnabled ? IBColor.textPrimary : IBColor.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.88)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 68)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(IBColor.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(IBColor.line, lineWidth: 1)
                    )
                    .ibShadow(.xs)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("AI 实时答疑")
                .accessibilityIdentifier("shelf.aiHomeQAButton")

                // 右块：AI 制作课件
                Button {
                    InkBridgeDiagnosticLogger.shared.log(.authoring, action: "shelf.openAuthoring")
                    authoring.openAuthoring(in: coursewareStore, subject: currentSubjectID)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        VStack(spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .fill(IBColor.sRGB("#1E56C5", opacity: 0.12))
                                    .frame(width: 30, height: 30)
                                IBCourseForgeEmblem(color: IBColor.sRGB("#1E56C5"))
                                    .frame(width: 17, height: 17)
                            }
                            Text("AI 制作课件")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 68)

                        if authoring.hasRunningTask {
                            Circle()
                                .fill(IBColor.accent)
                                .frame(width: 6, height: 6)
                                .padding(8)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(IBColor.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(IBColor.line, lineWidth: 1)
                    )
                    .ibShadow(.xs)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel(authoring.hasRunningTask ? "AI 制作课件，生成中" : "AI 制作课件")
                .accessibilityIdentifier("shelf.aiAuthoringButton")
            }
            .padding(.horizontal, 2)
        }
    }

    private func navItem(filter: IBLibraryNavFilter, icon: InkBridgeIconName, title: String, count: Int) -> some View {
        let isActive = selectedFilter == filter
        return Button {
            selectedFilter = filter
        } label: {
            HStack(spacing: 10) {
                InkBridgeIcon(icon, size: 19, color: isActive ? IBColor.accent : IBColor.textSecondary)
                Text(title)
                    .font(.system(size: 15.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(isActive ? IBColor.accent.opacity(0.85) : IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(isActive ? IBColor.accentSoft : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
    }

    private func dividerSection(_ divider: CoursewareDivider) -> some View {
        let childSubjects = coursewareStore.subjects
            .filter { $0.dividerId == divider.id }
            .sorted(by: { $0.sortOrder < $1.sortOrder })

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(IBMotion.easeBase) {
                        coursewareStore.toggleDividerExpanded(id: divider.id)
                    }
                } label: {
                    HStack(spacing: 5) {
                        InkBridgeIcon(.chevronDown, size: 15, color: IBColor.textTertiary)
                            .rotationEffect(.degrees(divider.isExpanded ? 0 : -90))
                        Text(divider.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(IBColor.textSecondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    addingSubjectDividerID = divider.id
                    newSubjectColorHex = "#1E78FF"
                    showingNewSubjectAlert = true
                } label: {
                    InkBridgeIcon(.plus, size: 14, color: IBColor.textTertiary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在\(divider.name)下新建主题")
            }
            .frame(height: 34)
            .padding(.top, 10)
            .padding(.horizontal, 4)
            .contextMenu {
                Button(role: .destructive) {
                    coursewareStore.deleteDivider(id: divider.id)
                } label: {
                    Label("删除分隔线", systemImage: "trash")
                }
            }

            if divider.isExpanded {
                ForEach(childSubjects) { subject in
                    subjectRow(subject)
                }
            }
        }
    }

    private func subjectRow(_ subject: CoursewareSubject) -> some View {
        let filter = IBLibraryNavFilter.subject(subject.id)
        let isActive = selectedFilter == filter
        let count = documentCount(forSubject: subject.id)

        return Button {
            selectedFilter = filter
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(IBColor.sRGB(subject.colorHex))
                    .frame(width: 11, height: 11)
                    .padding(.horizontal, 4)

                Text(subject.name)
                    .font(.system(size: 15.5, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                    .lineLimit(1)

                Spacer()

                Text("\(count)")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(isActive ? IBColor.accent.opacity(0.85) : IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(isActive ? IBColor.accentSoft : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        .contextMenu {
            Menu("更改主题颜色") {
                ForEach(IBPalette.subjectColors, id: \.name) { entry in
                    Button(entry.name) {
                        coursewareStore.updateSubjectColor(id: subject.id, colorHex: entry.hex)
                    }
                }
            }
            Button(role: .destructive) {
                pendingDeleteSubject = subject
            } label: {
                Label("删除主题（保留笔记）", systemImage: "trash")
            }
        }
    }

    // MARK: - 右侧主工作区

    private var mainWorkspace: some View {
        VStack(spacing: 0) {
            libraryTopBar
            Rectangle().fill(IBColor.line).frame(height: 1)

            if let loadError = coursewareStore.catalogLoadError {
                catalogRecoveryBanner(errorText: loadError)
                Rectangle().fill(IBColor.line).frame(height: 1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // 大标题、份数统计与多选快捷控制条
                    HStack(alignment: .center, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(currentHeaderTitle)
                                .font(IBFont.title1)
                                .foregroundStyle(IBColor.textPrimary)
                            Text("\(currentHeaderCount) 份")
                                .font(IBFont.footnote.monospacedDigit())
                                .foregroundStyle(IBColor.textTertiary)
                            if searchScope == .byContent && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                HStack(spacing: 5) {
                                    if isSearchingContent {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(isSearchingContent ? "正在检索可见正文…" : "按可见内容匹配")
                                        .font(IBFont.caption)
                                        .foregroundStyle(IBColor.accent)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(Capsule().fill(IBColor.accentSoft))
                            }
                        }

                        Spacer(minLength: 8)

                        if isMultiSelectMode && canMultiSelectInCurrentFilter {
                            multiSelectHeaderControls
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .padding(.bottom, 6)

                    if selectedFilter == .trash {
                        trashSectionContent
                    } else if selectedFilter == .aiStaging {
                        aiStagingSectionContent
                    } else if filteredDocuments.isEmpty {
                        emptyLibraryPlaceholder
                    } else if viewMode == .grid {
                        IBLibraryDocumentGrid(documents: filteredDocuments,
                                              revision: coursewareStore.authoringUpdateRevision,
                                              cell: gridCard)
                    } else {
                        compactListContent
                            .modifier(IBLibraryContentRevision(revision: coursewareStore.authoringUpdateRevision))
                    }
                }
                .padding(.bottom, isMultiSelectMode && !selectedMultiDocuments.isEmpty ? 104 : 32)
            }
        }
        .background(IBColor.bgWorkbench)
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let batchNoticeText {
                    batchNoticeToast(batchNoticeText)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let notice = stagedLinkNotice {
                    stagedLinkToast(notice)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if isMultiSelectMode && canMultiSelectInCurrentFilter && !selectedMultiDocuments.isEmpty {
                    multiSelectBottomCapsule
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: isMultiSelectMode)
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: selectedMultiIDs.count)
        .animation(IBMotion.easeBase, value: stagedLinkNotice?.id)
        .animation(IBMotion.easeBase, value: batchNoticeText)
    }

    // MARK: 60pt 书架顶部操作条（极简纯图标 + 液态玻璃丝滑展开搜索栏 + 局域网状态圆点）

    private var libraryTopBar: some View {
        HStack(spacing: 8) {
            // 左侧：Apple Liquid Glass 高帧率丝滑展开搜索栏（默认仅保留放大镜图标）
            liquidGlassSearchControl

            Spacer(minLength: 8)

            // 排序（纯矢量图标，保留完整排序菜单）
            Menu {
                Button {
                    sortOrder = .modifiedDescending
                    InkBridgeDiagnosticLogger.shared.log(.shelf, action: "sort.change", detail: "modifiedDescending")
                } label: {
                    HStack {
                        Text("按修改日期")
                        if sortOrder == .modifiedDescending { Image(systemName: "checkmark") }
                    }
                }
                Button {
                    sortOrder = .createdDescending
                    InkBridgeDiagnosticLogger.shared.log(.shelf, action: "sort.change", detail: "createdDescending")
                } label: {
                    HStack {
                        Text("按创建日期")
                        if sortOrder == .createdDescending { Image(systemName: "checkmark") }
                    }
                }
                Button {
                    sortOrder = .titleAscending
                    InkBridgeDiagnosticLogger.shared.log(.shelf, action: "sort.change", detail: "titleAscending")
                } label: {
                    HStack {
                        Text("按名称排序")
                        if sortOrder == .titleAscending { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                InkBridgeIcon(.sort, size: 17, color: IBColor.textSecondary)
                    .frame(width: 36, height: 36)
                    .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), style: .clear)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .help("排序方式（当前：\(sortOrderLabel)）")
            .accessibilityLabel("排序方式，当前\(sortOrderLabel)")
            .accessibilityIdentifier("shelf.sortButton")
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 网格 / 列表切换（纯图标）
            HStack(spacing: 2) {
                viewModeButton(.grid, icon: .gridView, label: "网格视图")
                viewModeButton(.list, icon: .listView, label: "列表视图")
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

            // 多选模式开关按钮（纯矢量图标）
            if canMultiSelectInCurrentFilter {
                Button {
                    toggleMultiSelectMode()
                } label: {
                    IBMultiSelectIcon(
                        active: isMultiSelectMode,
                        color: isMultiSelectMode ? IBColor.onAccent : IBColor.textPrimary
                    )
                    .frame(width: 17, height: 17)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isMultiSelectMode ? IBColor.accent : Color.clear)
                    )
                    .ibLiquidGlass(
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                        style: .clear,
                        tint: isMultiSelectMode ? IBColor.accent.opacity(0.28) : nil
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(isMultiSelectMode ? "退出多选" : "批量多选")
                .accessibilityLabel(isMultiSelectMode ? "退出多选模式" : "开启多选模式")
                .accessibilityIdentifier("shelf.multiSelectButton")
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 2)

            // 局域网收发（纯矢量图标 + 右下角四态彩色状态圆点：绿/蓝脉冲/红/浅灰）
            Button {
                InkBridgeDiagnosticLogger.shared.log(.lan, action: "shelf.openLANSheet", detail: coursewareStore.lanVisualStatus.rawValue)
                onOpenLANImport()
            } label: {
                ZStack {
                    InkBridgeIcon(.lanPush, size: 17, color: IBColor.textPrimary)
                        .frame(width: 36, height: 36)
                        .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), style: .clear)

                    lanStatusIndicatorDot
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 3)
                        .padding(.bottom, 3)
                }
                .frame(width: 36, height: 36)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("局域网收发（\(coursewareStore.lanVisualStatus.accessibilityDescription)）")
            .accessibilityLabel("局域网收发，\(coursewareStore.lanVisualStatus.accessibilityDescription)")
            .accessibilityIdentifier("shelf.lanButton")
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 新建与导入融合主按钮（纯 + 矢量图标，点击弹出 Apple Liquid Glass 悬浮操作卡片）
            Button {
                if isMultiSelectMode { exitMultiSelectMode() }
                Task { await authoring.refreshStaged() }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    showingCreateImportCard = true
                }
                InkBridgeDiagnosticLogger.shared.log(.shelf, action: "createImportCard.open")
            } label: {
                InkBridgeIcon(.plus, size: 17, color: IBColor.onAccent)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IBColor.accent)
                    )
                    .ibShadow(.xs)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("新建或导入笔记")
            .accessibilityLabel("新建或导入笔记")
            .accessibilityIdentifier("shelf.createOrImportButton")
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), prominent: true)
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
        .background(IBColor.surface.ignoresSafeArea(edges: .top))
    }

    // MARK: 顶栏液态玻璃高帧率丝滑展开搜索栏

    private var liquidGlassSearchControl: some View {
        IBLiquidGlassContainer(spacing: 8) {
            HStack(spacing: 0) {
                if !isSearchExpanded {
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                            isSearchExpanded = true
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            isSearchFieldFocused = true
                        }
                        InkBridgeDiagnosticLogger.shared.log(.shelf, action: "search.expand", detail: searchScope.rawValue)
                    } label: {
                        InkBridgeIcon(.search, size: 17, color: IBColor.textSecondary)
                            .frame(width: 36, height: 36)
                            .ibLiquidGlass(in: Capsule(style: .continuous), style: .clear)
                            .ibGlassMorph(id: "shelfSearchBar", in: topBarGlassNS)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("搜索笔记与课件")
                    .accessibilityLabel("展开搜索栏")
                    .accessibilityIdentifier("shelf.searchExpandButton")
                    .ibPencilHover(shape: Capsule())
                } else {
                    HStack(spacing: 8) {
                        InkBridgeIcon(.search, size: 16, color: IBColor.accent)

                        TextField(
                            selectedFilter == .aiStaging
                                ? "搜索暂存课件标题或摘要"
                                : (searchScope == .byName ? "搜索笔记名称…" : "搜索页面可见正文与手写…"),
                            text: $searchQuery
                        )
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textPrimary)
                        .focused($isSearchFieldFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()

                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                InkBridgeIcon(.close, size: 11, color: IBColor.textTertiary)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(IBColor.surfaceHover))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清空搜索内容")
                        }

                        // 按名称 / 按内容切换胶囊
                        if selectedFilter != .aiStaging {
                            HStack(spacing: 2) {
                                ForEach(IBLibrarySearchScope.allCases, id: \.self) { scope in
                                    let active = searchScope == scope
                                    Button {
                                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                                            searchScope = scope
                                        }
                                        InkBridgeDiagnosticLogger.shared.log(.shelf, action: "search.scope", detail: scope.rawValue)
                                    } label: {
                                        Text(scope.title)
                                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? IBColor.onAccent : IBColor.textSecondary)
                                            .padding(.horizontal, 8)
                                            .frame(height: 24)
                                            .background(
                                                Capsule(style: .continuous)
                                                    .fill(active ? IBColor.accent : Color.clear)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .background(Capsule(style: .continuous).fill(IBColor.surfaceSunken))
                        }

                        // 收起按钮
                        Button {
                            collapseSearchBar()
                        } label: {
                            InkBridgeIcon(.chevronLeft, size: 13, color: IBColor.textSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("收起搜索栏")
                        .accessibilityLabel("收起搜索栏")
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
                    .frame(width: 396, height: 36)
                    .ibLiquidGlass(in: Capsule(style: .continuous), style: .regular, interactive: true)
                    .ibGlassMorph(id: "shelfSearchBar", in: topBarGlassNS)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.88, anchor: .leading).combined(with: .opacity),
                        removal: .scale(scale: 0.88, anchor: .leading).combined(with: .opacity)
                    ))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: isSearchExpanded)
        }
    }

    private func collapseSearchBar() {
        isSearchFieldFocused = false
        searchQuery = ""
        contentSearchMatchIDs = nil
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            isSearchExpanded = false
        }
    }

    /// 局域网图标右下角彩色状态小圆点：翠绿正常 / 蓝色脉冲传输 / 红色异常 / 浅灰关闭。
    @ViewBuilder
    private var lanStatusIndicatorDot: some View {
        let status = coursewareStore.lanVisualStatus
        let dotColor: Color = {
            switch status {
            case .running: return IBColor.sRGB("#16A34A")
            case .transferring: return IBColor.accent
            case .error: return IBColor.danger
            case .stopped: return IBColor.textDisabled
            }
        }()

        ZStack {
            if status == .transferring {
                Circle()
                    .fill(dotColor.opacity(0.42))
                    .frame(width: 14, height: 14)
                    .scaleEffect(lanPulseAnimating ? 1.35 : 0.72)
                    .opacity(lanPulseAnimating ? 0.0 : 0.85)
                    .animation(.easeOut(duration: 1.05).repeatForever(autoreverses: false), value: lanPulseAnimating)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(IBColor.surface, lineWidth: 1.5))
        }
        .frame(width: 10, height: 10)
        .allowsHitTesting(false)
    }

    private func viewModeButton(_ mode: IBLibraryViewMode, icon: InkBridgeIconName, label: String) -> some View {
        let isActive = viewMode == mode
        return Button {
            viewMode = mode
        } label: {
            InkBridgeIcon(icon, size: 16, color: isActive ? IBColor.textPrimary : IBColor.textSecondary)
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .fill(isActive ? IBColor.surfaceRaised : .clear)
                        .ibShadow(isActive ? .sm : .xs)
                )
        }
        .buttonStyle(.plain)
        .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
        .accessibilityLabel(label)
    }

    // MARK: 多选顶部快捷条（全选 / 按课程全选 / 完成）与底部液态玻璃批量操作胶囊

    private var canMultiSelectInCurrentFilter: Bool {
        selectedFilter != .trash && selectedFilter != .aiStaging
    }

    private var selectedMultiDocuments: [UnifiedShelfDocument] {
        filteredDocuments.filter { selectedMultiIDs.contains($0.id) }
    }

    private var multiSelectHeaderControls: some View {
        let visibleIDs = Set(filteredDocuments.map(\.id))
        let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedMultiIDs)

        return HStack(spacing: 8) {
            Text("已选 \(selectedMultiDocuments.count) 份")
                .font(IBFont.footnoteSemibold.monospacedDigit())
                .foregroundStyle(IBColor.accent)

            Button(allSelected ? "取消全选" : "全选") {
                if allSelected {
                    selectedMultiIDs.subtract(visibleIDs)
                } else {
                    selectedMultiIDs.formUnion(visibleIDs)
                }
                InkBridgeDiagnosticLogger.shared.log(.shelf, action: "multiSelect.toggleAll", detail: "selected=\(selectedMultiIDs.count)")
            }
            .font(IBFont.caption)
            .fontWeight(.semibold)
            .foregroundStyle(IBColor.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(IBColor.surface))
            .overlay(Capsule().stroke(IBColor.line, lineWidth: 1))
            .buttonStyle(.plain)
            .disabled(filteredDocuments.isEmpty)

            // 按课程全选菜单
            Menu {
                let unfiledDocs = filteredDocuments.filter { $0.subjectId == nil && $0.folderID == nil }
                if !unfiledDocs.isEmpty {
                    let unfiledIDs = Set(unfiledDocs.map(\.id))
                    let unfiledAllPicked = unfiledIDs.isSubset(of: selectedMultiIDs)
                    Button {
                        toggleCourseSelection(ids: unfiledIDs, label: "未分类")
                    } label: {
                        HStack {
                            Text("未分类（\(unfiledDocs.count) 份）")
                            if unfiledAllPicked { Image(systemName: "checkmark") }
                        }
                    }
                }

                if !coursewareStore.subjects.isEmpty {
                    Divider()
                    ForEach(coursewareStore.subjects.sorted(by: { $0.sortOrder < $1.sortOrder })) { subject in
                        let courseDocs = documentsInFilteredList(forSubject: subject)
                        let courseIDs = Set(courseDocs.map(\.id))
                        let courseAllPicked = !courseIDs.isEmpty && courseIDs.isSubset(of: selectedMultiIDs)
                        Button {
                            toggleCourseSelection(ids: courseIDs, label: subject.name)
                        } label: {
                            HStack {
                                Text("\(subject.name)（\(courseDocs.count) 份）")
                                if courseAllPicked { Image(systemName: "checkmark") }
                            }
                        }
                        .disabled(courseDocs.isEmpty)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("按课程全选")
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                    InkBridgeIcon(.chevronDown, size: 12, color: IBColor.accent)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(IBColor.accentSoft))
            }

            Button("完成") {
                exitMultiSelectMode()
            }
            .font(IBFont.caption)
            .fontWeight(.semibold)
            .foregroundStyle(IBColor.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(IBColor.surfaceSunken))
            .buttonStyle(.plain)
        }
    }

    private var multiSelectBottomCapsule: some View {
        let count = selectedMultiDocuments.count
        return HStack(spacing: 10) {
            Text("已选 \(count) 份")
                .font(IBFont.footnoteSemibold.monospacedDigit())
                .foregroundStyle(IBColor.textPrimary)
                .padding(.leading, 6)

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 18)

            // 批量导出
            Menu {
                Button("批量导出为 PDF") {
                    let docs = selectedMultiDocuments
                    onBatchExportDocuments(docs, .pdf)
                }
                Button("批量导出为离线 HTML") {
                    let docs = selectedMultiDocuments
                    onBatchExportDocuments(docs, .html)
                }
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.share, size: 15, color: IBColor.textPrimary)
                    Text("批量导出")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(IBColor.surface.opacity(0.85)))
                .overlay(Capsule().stroke(IBColor.lineHairline, lineWidth: 1))
            }

            // 批量编辑（转移至 AI 制作课件）
            Button {
                requestBatchTransferToAuthoring()
            } label: {
                HStack(spacing: 6) {
                    if isPreparingBatchTransfer {
                        ProgressView().controlSize(.mini).tint(IBColor.onAccent)
                    } else {
                        IBCourseForgeEmblem(color: IBColor.onAccent)
                            .frame(width: 15, height: 15)
                    }
                    Text(isPreparingBatchTransfer ? "正在整理…" : "转至 AI 制作课件")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.onAccent)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule().fill(IBColor.accent))
            }
            .buttonStyle(.plain)
            .disabled(isPreparingBatchTransfer)

            // 批量删除
            Button {
                confirmingBatchDelete = true
            } label: {
                HStack(spacing: 5) {
                    InkBridgeIcon(.trash, size: 15, color: IBColor.danger)
                    Text("批量删除")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.danger)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(IBColor.dangerSoft))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .ibLiquidGlass(in: Capsule(style: .continuous), style: .regular, interactive: true)
        .ibShadow(.lg)
    }

    private func batchNoticeToast(_ message: String) -> some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.check, size: 14, color: IBColor.success)
            Text(message)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(2)
            Button {
                batchNoticeDismissTask?.cancel()
                batchNoticeText = nil
            } label: {
                InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .ibLiquidGlass(in: Capsule(style: .continuous), style: .regular, interactive: false)
        .ibShadow(.md)
    }

    // MARK: 网格模式（按时间分组：今天 / 本周 / 更早）

    private func gridCard(_ doc: UnifiedShelfDocument) -> some View {
        let isPicked = isMultiSelectMode ? selectedMultiIDs.contains(doc.id) : (selectedDocumentID == doc.id)
        let subject = doc.subjectId.flatMap { id in coursewareStore.subjects.first(where: { $0.id == id }) }

        return Button {
            if isMultiSelectMode {
                toggleSelection(for: doc.id)
            } else {
                selectedDocumentID = doc.id
                openDocument(doc)
            }
        } label: {
            IBLibraryGridLabel(
                title: doc.title,
                subject: subject,
                date: formattedRelativeDate(doc.modifiedAt),
                isSelected: isPicked
            ) {
                documentThumbnailContent(doc, isCompact: false)
            } badges: {
                ZStack {
                    // 左下角文件类型微标（HTML / 实时 / PDF / 纸张）
                    typeBadge(doc.documentType)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(7)

                    // 右下角页数微标（仅原生多页 PDF 展示）
                    if doc.documentType == .pdf && doc.pageCount > 1 {
                        pdfPageCountBadge(doc.pageCount)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(7)
                    }

                    // 右上角星标（非多选态展示）
                    if doc.isFavorite && !isMultiSelectMode {
                        InkBridgeIcon(.star, size: 14, color: IBColor.warning, filled: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(8)
                    }

                    // 多选复选框（多选态右上角清晰展示）
                    if isMultiSelectMode {
                        selectionCheckBadge(isSelected: selectedMultiIDs.contains(doc.id))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(8)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .modifier(IBLibraryDocumentHover())
        .contextMenu { documentContextMenu(doc) }
    }

    private func selectionCheckBadge(isSelected: Bool) -> some View {
        ZStack {
            Circle()
                .fill(isSelected ? IBColor.accent : IBColor.surface.opacity(0.92))
                .frame(width: 24, height: 24)
            Circle()
                .stroke(isSelected ? IBColor.accent : IBColor.lineStrong, lineWidth: 1.6)
                .frame(width: 24, height: 24)
            if isSelected {
                InkBridgeIcon(.check, size: 13, color: IBColor.onAccent)
            }
        }
        .ibShadow(.xs)
    }

    // MARK: 紧凑列表模式（60pt 行）

    private var compactListContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if isMultiSelectMode {
                    Color.clear.frame(width: 26, height: 1)
                }
                Color.clear.frame(width: 40, height: 1)
                Text("名称").frame(maxWidth: .infinity, alignment: .leading)
                Text("主题").frame(width: 110, alignment: .leading)
                Text("类型").frame(width: 64, alignment: .leading)
                Text("修改日期").frame(width: 120, alignment: .leading)
                Text("页数").frame(width: 54, alignment: .trailing)
            }
            .font(IBFont.caption)
            .foregroundStyle(IBColor.textTertiary)
            .frame(height: 32)
            .padding(.horizontal, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(IBColor.line).frame(height: 1) }

            ForEach(filteredDocuments) { doc in
                let isPicked = isMultiSelectMode ? selectedMultiIDs.contains(doc.id) : (selectedDocumentID == doc.id)
                let subject = doc.subjectId.flatMap { id in coursewareStore.subjects.first(where: { $0.id == id }) }

                Button {
                    if isMultiSelectMode {
                        toggleSelection(for: doc.id)
                    } else {
                        selectedDocumentID = doc.id
                        openDocument(doc)
                    }
                } label: {
                    HStack(spacing: 14) {
                        if isMultiSelectMode {
                            selectionCheckBadge(isSelected: selectedMultiIDs.contains(doc.id))
                                .frame(width: 26)
                        }

                        documentThumbnailContent(doc, isCompact: true)
                            .frame(width: 34, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                                    .stroke(IBColor.line, lineWidth: 1)
                            )

                        HStack(spacing: 6) {
                            Text(doc.title.isEmpty ? "未命名笔记" : doc.title)
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                            if doc.isFavorite {
                                InkBridgeIcon(.star, size: 12, color: IBColor.warning, filled: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 6) {
                            if let subject {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(IBColor.sRGB(subject.colorHex))
                                    .frame(width: 8, height: 8)
                                Text(subject.name)
                                    .foregroundStyle(IBColor.textSecondary)
                                    .lineLimit(1)
                            } else {
                                Text("未分类")
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                        }
                        .font(IBFont.footnote)
                        .frame(width: 110, alignment: .leading)

                        typeBadge(doc.documentType)
                            .frame(width: 64, alignment: .leading)

                        Text(formattedRelativeDate(doc.modifiedAt))
                            .font(IBFont.footnote.monospacedDigit())
                            .foregroundStyle(IBColor.textTertiary)
                            .frame(width: 120, alignment: .leading)

                        Text("\(doc.pageCount)")
                            .font(IBFont.footnote.monospacedDigit())
                            .foregroundStyle(IBColor.textTertiary)
                            .frame(width: 54, alignment: .trailing)
                    }
                    .frame(height: 60)
                    .padding(.horizontal, 10)
                    .background(isPicked ? IBColor.accentSoft : .clear)
                    .overlay(alignment: .bottom) { Rectangle().fill(IBColor.line).frame(height: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(IBLibraryDocumentHover())
                .contextMenu { documentContextMenu(doc) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    // MARK: AI 课件暂存内容

    private var aiStagingSectionContent: some View {
        let items = filteredStagedCoursewares
        return Group {
            if items.isEmpty {
                emptyAIStagingPlaceholder
            } else if sortOrder == .titleAscending {
                VStack(alignment: .leading, spacing: 0) {
                    stagedCoursewareSheet(items)
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
            } else {
                let groups = groupedStagedByDate(items)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(groups, id: \.title) { group in
                        Text(group.title)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                            .padding(.horizontal, 24)
                            .padding(.top, 14)
                            .padding(.bottom, 8)

                        stagedCoursewareSheet(group.items)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 4)
                    }
                }
            }
        }
    }

    private func stagedCoursewareSheet(_ items: [InkStagedCourseware]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                stagedCoursewareRow(item)
                if index < items.count - 1 {
                    Rectangle()
                        .fill(IBColor.line)
                        .frame(height: 1)
                        .padding(.leading, 64)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .fill(IBColor.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                .stroke(IBColor.line, lineWidth: 1)
        )
    }

    private func stagedCoursewareRow(_ item: InkStagedCourseware) -> some View {
        let displayTitle = AIStagingFilter.displayTitle(for: item)
        let summary = item.chatTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRunning = authoring.isRunning(stagedID: item.id)
        let isBusy = busyStagedIDs.contains(item.id)
        let subjects = coursewareStore.subjects.sorted { $0.sortOrder < $1.sortOrder }

        return HStack(spacing: 14) {
            Button {
                authoring.openStaged(item, in: coursewareStore, subject: nil)
            } label: {
                HStack(spacing: 14) {
                    stagedDocumentEmblem(isRunning: isRunning, hasContent: item.hasContent)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(displayTitle)
                                .font(IBFont.subheadSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                                .lineLimit(1)
                                .layoutPriority(2)

                            Text(item.name)
                                .font(IBFont.mono(11))
                                .foregroundStyle(IBColor.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 6)
                                .frame(height: 19)
                                .background(
                                    RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                                        .fill(IBColor.surfaceSunken)
                                )
                                .layoutPriority(1)

                            if isRunning {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(IBColor.accent)
                                        .frame(width: 5, height: 5)
                                    Text("生成中")
                                        .font(IBFont.caption2)
                                        .foregroundStyle(IBColor.accent)
                                }
                                .fixedSize()
                                .padding(.horizontal, 6)
                                .frame(height: 19)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(IBColor.accentSoft)
                                )
                            } else if !item.hasContent {
                                Text("空白草稿")
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.textTertiary)
                                    .fixedSize()
                                    .padding(.horizontal, 6)
                                    .frame(height: 19)
                                    .background(
                                        RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                                            .fill(IBColor.surfaceSunken)
                                    )
                            }
                        }

                        HStack(spacing: 6) {
                            InkBridgeIcon(.chat, size: 12, color: IBColor.textTertiary)
                            Text(summary.isEmpty ? "尚无对话摘要" : summary)
                                .font(IBFont.footnote)
                                .foregroundStyle(summary.isEmpty ? IBColor.textTertiary : IBColor.textSecondary)
                                .lineLimit(1)

                            if item.updated > 0 {
                                Text("·")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textDisabled)
                                Text(formattedRelativeDate(AIStagingFilter.date(for: item.updated)))
                                    .font(IBFont.caption.monospacedDigit())
                                    .foregroundStyle(IBColor.textTertiary)
                                    .fixedSize()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            .accessibilityLabel("打开暂存课件，\(displayTitle)，文件名 \(item.name)")

            HStack(spacing: 8) {
                stagedPutIntoNotesControl(item: item, subjects: subjects, isRunning: isRunning, isBusy: isBusy)

                Button {
                    pendingDeleteStaged = item
                } label: {
                    HStack(spacing: 4) {
                        InkBridgeIcon(.trash, size: 14, color: IBColor.textSecondary)
                        Text("删除")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                    }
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
                    .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isRunning || isBusy)
                .opacity((isRunning || isBusy) ? 0.45 : 1)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                .accessibilityLabel("删除暂存课件 \(displayTitle)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contextMenu {
            Button {
                authoring.openStaged(item, in: coursewareStore, subject: nil)
            } label: {
                Label("继续预览与编辑", systemImage: "doc.text.magnifyingglass")
            }

            Button {
                Task { await moveStagedCoursewareToNotes(item, subject: nil) }
            } label: {
                Label("放入笔记（未分类）", systemImage: "tray.and.arrow.down")
            }
            .disabled(isRunning || isBusy)

            if !subjects.isEmpty {
                Menu("放入指定主题") {
                    ForEach(subjects) { subject in
                        Button(subject.name) {
                            Task { await moveStagedCoursewareToNotes(item, subject: subject) }
                        }
                    }
                }
                .disabled(isRunning || isBusy)
            }

            Divider()

            Button(role: .destructive) {
                pendingDeleteStaged = item
            } label: {
                Label("删除暂存课件", systemImage: "trash")
            }
            .disabled(isRunning || isBusy)
        }
    }

    @ViewBuilder
    private func stagedPutIntoNotesControl(
        item: InkStagedCourseware,
        subjects: [CoursewareSubject],
        isRunning: Bool,
        isBusy: Bool
    ) -> some View {
        let disabled = isRunning || isBusy
        if isBusy {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("放入中")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(IBColor.accentSoft)
            )
        } else if subjects.isEmpty {
            Button {
                Task { await moveStagedCoursewareToNotes(item, subject: nil) }
            } label: {
                HStack(spacing: 5) {
                    InkBridgeIcon(.importDoc, size: 13, color: IBColor.accent)
                    Text("放入笔记")
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                }
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .stroke(IBColor.accent.opacity(0.22), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        } else {
            HStack(spacing: 0) {
                Button {
                    Task { await moveStagedCoursewareToNotes(item, subject: nil) }
                } label: {
                    HStack(spacing: 5) {
                        InkBridgeIcon(.importDoc, size: 13, color: IBColor.accent)
                        Text("放入笔记")
                            .font(IBFont.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(IBColor.accent)
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, 9)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)

                Rectangle()
                    .fill(IBColor.accent.opacity(0.22))
                    .frame(width: 1, height: 16)

                Menu {
                    Button("未分类") {
                        Task { await moveStagedCoursewareToNotes(item, subject: nil) }
                    }
                    Divider()
                    ForEach(subjects) { subject in
                        Button(subject.name) {
                            Task { await moveStagedCoursewareToNotes(item, subject: subject) }
                        }
                    }
                } label: {
                    InkBridgeIcon(.chevronDown, size: 12, color: IBColor.accent)
                        .frame(width: 26, height: 32)
                        .contentShape(Rectangle())
                }
                .disabled(disabled)
                .accessibilityLabel("选择放入主题")
            }
            .background(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .fill(IBColor.accentSoft)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                    .stroke(IBColor.accent.opacity(0.22), lineWidth: 1)
            )
            .opacity(disabled ? 0.45 : 1)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
    }

    private func stagedDocumentEmblem(isRunning: Bool, hasContent: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                .fill(IBColor.paper)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(isRunning ? IBColor.accent.opacity(0.22) : IBColor.accentSoft)
                        .frame(height: 9)
                }
                .overlay(alignment: .center) {
                    if isRunning {
                        InkBridgeIcon(.aiSpark, size: 14, color: IBColor.accent)
                            .offset(y: -2)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(hasContent ? IBColor.textPrimary.opacity(0.55) : IBColor.lineStrong)
                                .frame(width: 18, height: 2.5)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(IBColor.lineStrong)
                                .frame(width: 22, height: 1.8)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(IBColor.lineStrong)
                                .frame(width: 14, height: 1.8)
                        }
                        .offset(y: -2)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous)
                        .stroke(isRunning ? IBColor.accent.opacity(0.45) : IBColor.line, lineWidth: 1)
                )

            Text("HTML")
                .font(IBFont.mono(7.5, weight: .bold))
                .foregroundStyle(IBColor.typeHTML)
                .padding(.horizontal, 3)
                .padding(.bottom, 3)
        }
        .frame(width: 36, height: 44)
    }

    private var emptyAIStagingPlaceholder: some View {
        VStack(spacing: 12) {
            InkBridgeIcon(.aiSpark, size: 34, color: IBColor.textDisabled)
            Text(searchQuery.isEmpty ? "暂无 AI 暂存课件" : "未找到匹配的暂存课件")
                .font(IBFont.headline)
                .foregroundStyle(IBColor.textPrimary)
            Text(
                searchQuery.isEmpty
                    ? "在 AI 课件工坊中生成、尚未放入书架的课件会保存在这里，可随时继续编辑、放入笔记或清理"
                    : "请尝试更换标题、文件名或对话关键词"
            )
            .font(IBFont.footnote)
            .foregroundStyle(IBColor.textTertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 400)

            if searchQuery.isEmpty {
                Button {
                    authoring.openAuthoring(in: coursewareStore, subject: nil)
                } label: {
                    HStack(spacing: 6) {
                        InkBridgeIcon(.aiSpark, size: 15, color: IBColor.onAccent)
                        Text("打开 AI 制作课件")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.onAccent)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.accent))
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            } else {
                Button {
                    searchQuery = ""
                } label: {
                    Text("清空搜索")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.surface))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 90)
    }

    private func stagedLinkToast(_ notice: StagedLinkNotice) -> some View {
        HStack(spacing: 10) {
            InkBridgeIcon(.check, size: 14, color: IBColor.success)
            Text("已放入「\(notice.destinationName)」· \(notice.item.title)")
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(1)

            Button("打开笔记") {
                let target = notice.item
                dismissStagedLinkNotice()
                onOpenHTMLCourseware(target)
            }
            .font(IBFont.footnoteSemibold)
            .foregroundStyle(IBColor.accent)
            .buttonStyle(.plain)

            Button {
                dismissStagedLinkNotice()
            } label: {
                InkBridgeIcon(.close, size: 12, color: IBColor.textTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 40)
        .background(
            Capsule(style: .continuous)
                .fill(IBColor.surfaceRaised)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(IBColor.line, lineWidth: 1)
        )
        .ibShadow(.md)
    }

    // MARK: 废纸篓内容

    private var trashSectionContent: some View {
        Group {
            if trashedRecords.isEmpty && coursewareStore.trashedItems.isEmpty {
                VStack(spacing: 10) {
                    InkBridgeIcon(.trash, size: 32, color: IBColor.textDisabled)
                    Text("废纸篓为空")
                        .font(IBFont.subheadMedium)
                        .foregroundStyle(IBColor.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 80)
            } else {
                VStack(spacing: 0) {
                    ForEach(coursewareStore.trashedItems) { item in
                        HStack(spacing: 14) {
                            Image(systemName: "globe")
                                .foregroundStyle(IBColor.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(IBFont.footnoteSemibold).lineLimit(1)
                                Text("课件及批注 · 删除于 \(formattedRelativeDate(item.deletedAt ?? item.modifiedAt))")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                            Spacer()
                            Button("恢复") { archiveErrorMessage = coursewareStore.restoreItem(id: item.id) }
                                .tint(IBColor.accent)
                            Button("彻底删除", role: .destructive) { pendingCoursewarePurge = item }
                        }
                        .font(IBFont.caption)
                        .buttonStyle(.bordered)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(IBColor.line).frame(height: 1).padding(.leading, 24)
                        }
                    }
                    ForEach(trashedRecords, id: \.id) { record in
                        HStack(spacing: 14) {
                            InkBridgeIcon(.note, size: 18, color: IBColor.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.title.isEmpty ? "未命名笔记" : record.title)
                                    .font(IBFont.footnoteSemibold)
                                    .foregroundStyle(IBColor.textPrimary)
                                Text("删除于 \(formattedRelativeDate(record.deletedAt ?? record.modifiedAt))")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                            Spacer()
                            Button("恢复") {
                                libraryStore.restore([record])
                            }
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(IBColor.accentSoft))
                            .buttonStyle(.plain)

                            Button("彻底删除", role: .destructive) {
                                libraryStore.deletePermanently([record])
                            }
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.danger)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(IBColor.dangerSoft))
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(IBColor.line).frame(height: 1).padding(.leading, 24)
                        }
                    }
                }
            }
        }
    }

    private var emptyLibraryPlaceholder: some View {
        VStack(spacing: 12) {
            InkBridgeIcon(.library, size: 36, color: IBColor.textDisabled)
            Text(searchQuery.isEmpty ? "这里还没有笔记或课件" : "未找到匹配的笔记")
                .font(IBFont.headline)
                .foregroundStyle(IBColor.textPrimary)
            Text(searchQuery.isEmpty ? "可以新建纸张笔记、从「文件」导入 HTML / ZIP / PDF，或通过局域网秒传电脑课件" : "请尝试更换关键词")
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            if searchQuery.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        Task { await authoring.refreshStaged() }
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                            showingCreateImportCard = true
                        }
                    } label: {
                        Text("新建或导入笔记")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.onAccent)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 9).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)

                    Button(action: onOpenLANImport) {
                        Text("局域网收发课件")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 9).fill(IBColor.surface))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(IBColor.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 90)
    }

    // MARK: 缩略图与微标

    @ViewBuilder
    private func documentThumbnailContent(_ doc: UnifiedShelfDocument, isCompact: Bool = false) -> some View {
        switch doc.source {
        case .htmlCourseware:
            IBLibraryHTMLThumbnail(doc: doc)
        case .nativeNotebook(let notebookID):
            let record = nativeRecords.first(where: { $0.id == notebookID }) ?? libraryStore.record(notebookID)
            NativeNotebookCoverThumbnailView(
                root: libraryStore.root,
                notebookID: notebookID,
                record: record,
                documentType: doc.documentType,
                title: doc.title,
                pageCount: doc.pageCount,
                evenHighlights: evenHighlights,
                indexVersion: libraryStore.indexVersion,
                isCompact: isCompact
            )
        }
    }

    private func pdfPageCountBadge(_ count: Int) -> some View {
        Text("\(count) 页")
            .font(IBFont.mono(9.5, weight: .semibold))
            .foregroundStyle(IBColor.textSecondary)
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                    .fill(IBColor.surface.opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                    .stroke(IBColor.line, lineWidth: 1)
            )
    }

    private func typeBadge(_ type: NoteDocumentType) -> some View {
        Text(type.designBadgeText)
            .font(IBFont.mono(9.5, weight: .bold))
            .tracking(0.5)
            .foregroundStyle(type.badgeTintColor)
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                    .fill(IBColor.surface.opacity(0.94))
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.xs, style: .continuous)
                    .stroke(type.badgeTintColor.opacity(0.28), lineWidth: 1)
            )
    }

    // MARK: 上下文菜单

    @ViewBuilder
    private func documentContextMenu(_ doc: UnifiedShelfDocument) -> some View {
        Button {
            openDocument(doc)
        } label: {
            Label("打开", systemImage: "doc.text.magnifyingglass")
        }

        Button {
            toggleStar(doc)
        } label: {
            Label(doc.isFavorite ? "取消收藏" : "加入收藏", systemImage: doc.isFavorite ? "star.slash" : "star")
        }

        Button {
            renameText = doc.title
            renamingDoc = doc
        } label: {
            Label("重命名", systemImage: "pencil")
        }

        Menu("移动至主题") {
            Button("未分类") { moveDocument(doc, toSubjectID: nil) }
            ForEach(coursewareStore.subjects) { subject in
                Button(subject.name) { moveDocument(doc, toSubjectID: subject.id) }
            }
        }

        Menu {
            Button {
                onExportDocumentPDF(doc)
            } label: {
                Label("导出 PDF", systemImage: "doc.richtext")
            }
            Button {
                onExportDocumentHTML(doc)
            } label: {
                Label("导出 HTML", systemImage: "globe")
            }
        } label: {
            Label("导出", systemImage: "square.and.arrow.up")
        }

        if let htmlItem = doc.htmlItem, htmlItem.kind == .htmlLiveURL {
            Button {
                Task {
                    do {
                        _ = try await coursewareStore.archiveLiveCourseware(id: htmlItem.id)
                        let missing = coursewareStore.lastArchiveMissingSubresources
                        if !missing.isEmpty {
                            let sample = missing.prefix(3).joined(separator: "、")
                            archiveErrorMessage = "已部分归档，缺失 \(missing.count) 个外链资源（\(sample)）。"
                        }
                    } catch {
                        archiveErrorMessage = error.localizedDescription
                    }
                }
            } label: {
                Label("离线归档至本地", systemImage: "arrow.down.doc")
            }
        }

        Divider()

        Button(role: .destructive) {
            deleteOrTrashDocument(doc)
        } label: {
            Label("移入废纸篓", systemImage: "trash")
        }
    }

    // MARK: P1-03 目录损坏保护恢复横幅

    private var catalogResetConfirmationMessage: String {
        if let backupName = coursewareStore.catalogBackupFileURL?.lastPathComponent {
            return "原目录文件已完整备份为「\(backupName)」，原有课件包与批注文件不会被删除。确认新建空目录后将恢复正常保存。"
        }
        return "将先保留损坏目录原件备份，再新建空目录以恢复正常保存，原有课件包与批注文件不会被删除。"
    }

    private func catalogRecoveryBanner(errorText: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("课件目录读取异常 · 已自动暂停写入保护原文件")
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.danger)

                Text(errorText)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textSecondary)
                    .lineLimit(2)

                if let backupName = coursewareStore.catalogBackupFileURL?.lastPathComponent {
                    Text("只读备份已保留：\(backupName)")
                        .font(IBFont.mono(11))
                        .foregroundStyle(IBColor.textTertiary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button("重试读取") {
                    _ = coursewareStore.retryLoadCatalog()
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.textPrimary)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.surface))
                .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                .buttonStyle(.plain)

                Button("保留备份并新建空目录") {
                    confirmingCatalogReset = true
                }
                .font(IBFont.caption)
                .foregroundStyle(IBColor.danger)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.dangerSoft))
                .overlay(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).stroke(IBColor.danger.opacity(0.28), lineWidth: 1))
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(IBColor.dangerSoft.opacity(0.55))
    }

    // MARK: 数据源筛选与计算

    private var trashedRecords: [NotebookRecord] {
        nativeRecords.filter(\.isTrashed)
    }

    private var allUnifiedDocuments: [UnifiedShelfDocument] {
        // 引用 nativeRecords.count、indexVersion 与 authoringUpdateRevision 确保原位覆写与 SwiftData 变动实时刷新书架
        _ = nativeRecords.count
        _ = libraryStore.indexVersion
        _ = coursewareStore.authoringUpdateRevision
        return coursewareStore.unifiedDocuments(library: libraryStore, sort: sortOrder)
    }

    private var filteredDocuments: [UnifiedShelfDocument] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return allUnifiedDocuments.filter { doc in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all:
                matchesFilter = true
            case .recent:
                let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
                matchesFilter = doc.modifiedAt >= cutoff
            case .unfiled:
                matchesFilter = doc.subjectId == nil && doc.folderID == nil
            case .starred:
                matchesFilter = doc.isFavorite
            case .aiStaging:
                matchesFilter = false
            case .trash:
                matchesFilter = false
            case .subject(let subjectID):
                let linkedFolder = coursewareStore.subjects.first(where: { $0.id == subjectID })?.linkedFolderID
                matchesFilter = doc.subjectId == subjectID || (linkedFolder != nil && doc.folderID == linkedFolder)
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            switch searchScope {
            case .byName:
                return doc.title.localizedStandardContains(query)
            case .byContent:
                if doc.title.localizedStandardContains(query) { return true }
                if let matched = contentSearchMatchIDs {
                    return matched.contains(doc.id)
                }
                return false
            }
        }
    }

    private var contentSearchTaskKey: String {
        "\(searchScope.rawValue)|\(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))|\(allUnifiedDocuments.count)|\(libraryStore.searchVersion)|\(coursewareStore.authoringUpdateRevision)"
    }

    /// 异步执行按可见内容搜索：HTML 调用 `HTMLVisibleTextExtractor` 仅检索可见正文，PDF/纸张检索手写与文本索引。
    private func runContentSearchIfNeeded() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchScope == .byContent, !query.isEmpty else {
            contentSearchMatchIDs = nil
            isSearchingContent = false
            return
        }
        isSearchingContent = true
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }

        let docs = allUnifiedDocuments
        var matches = Set<UUID>()
        for doc in docs {
            if Task.isCancelled { return }
            if doc.title.localizedStandardContains(query) {
                matches.insert(doc.id)
                continue
            }
            switch doc.source {
            case .htmlCourseware(let item):
                let visibleText = await coursewareStore.visibleText(for: item)
                if visibleText.localizedStandardContains(query) {
                    matches.insert(doc.id)
                }
            case .nativeNotebook(let notebookID):
                let indexed = libraryStore.searchText(for: notebookID)
                if indexed.localizedStandardContains(query) {
                    matches.insert(doc.id)
                } else if doc.documentType == .pdf {
                    let root = libraryStore.root
                    let hit = await Task.detached(priority: .utility) { () -> Bool in
                        let assetsDir = root.package(notebookID).appending(path: "assets", directoryHint: .isDirectory)
                        guard let files = try? FileManager.default.contentsOfDirectory(at: assetsDir, includingPropertiesForKeys: nil) else {
                            return false
                        }
                        for file in files where file.pathExtension.lowercased() == "pdf" {
                            if let pdf = PDFDocument(url: file), let text = pdf.string, text.localizedStandardContains(query) {
                                return true
                            }
                        }
                        return false
                    }.value
                    if hit { matches.insert(doc.id) }
                }
            }
        }
        guard !Task.isCancelled else { return }
        contentSearchMatchIDs = matches
        isSearchingContent = false
        InkBridgeDiagnosticLogger.shared.log(.shelf, action: "search.content", detail: "hits=\(matches.count)")
    }

    // MARK: 多选模式与批量操作逻辑

    private func toggleMultiSelectMode() {
        if isMultiSelectMode {
            exitMultiSelectMode()
        } else {
            isMultiSelectMode = true
            selectedMultiIDs.removeAll()
            InkBridgeDiagnosticLogger.shared.log(.shelf, action: "multiSelect.enter")
        }
    }

    private func exitMultiSelectMode() {
        isMultiSelectMode = false
        selectedMultiIDs.removeAll()
    }

    private func toggleSelection(for id: UUID) {
        if selectedMultiIDs.contains(id) {
            selectedMultiIDs.remove(id)
        } else {
            selectedMultiIDs.insert(id)
        }
    }

    private func documentsInFilteredList(forSubject subject: CoursewareSubject) -> [UnifiedShelfDocument] {
        filteredDocuments.filter { doc in
            doc.subjectId == subject.id || (subject.linkedFolderID != nil && doc.folderID == subject.linkedFolderID)
        }
    }

    private func toggleCourseSelection(ids: Set<UUID>, label: String) {
        guard !ids.isEmpty else { return }
        if ids.isSubset(of: selectedMultiIDs) {
            selectedMultiIDs.subtract(ids)
        } else {
            selectedMultiIDs.formUnion(ids)
        }
        InkBridgeDiagnosticLogger.shared.log(.shelf, action: "multiSelect.byCourse", detail: "\(label) count=\(ids.count)")
    }

    private func performBatchTrash() {
        let targets = selectedMultiDocuments
        guard !targets.isEmpty else { return }
        var nativeToTrash: [NotebookRecord] = []
        var firstError: String?
        for doc in targets {
            switch doc.source {
            case .htmlCourseware(let item):
                if let err = coursewareStore.deleteItem(id: item.id), firstError == nil {
                    firstError = err
                }
            case .nativeNotebook(let id):
                if let record = libraryStore.record(id) {
                    nativeToTrash.append(record)
                }
            }
        }
        if !nativeToTrash.isEmpty {
            libraryStore.moveToTrash(nativeToTrash)
        }
        InkBridgeDiagnosticLogger.shared.log(.shelf, action: "multiSelect.batchTrash", detail: "count=\(targets.count)")
        exitMultiSelectMode()
        if let firstError {
            archiveErrorMessage = firstError
        } else {
            showBatchNotice("已将 \(targets.count) 份笔记移入废纸篓")
        }
    }

    private func requestBatchTransferToAuthoring() {
        let docs = selectedMultiDocuments
        guard !docs.isEmpty else { return }
        let estimatedBytes = coursewareStore.estimatedTotalBytes(for: docs, library: libraryStore)
        let maxRecommendedCount = 5
        let maxRecommendedBytes: Int64 = 30 * 1024 * 1024
        if docs.count > maxRecommendedCount || estimatedBytes > maxRecommendedBytes {
            pendingBatchTransferWarning = BatchTransferWarning(documents: docs, totalBytes: estimatedBytes)
            InkBridgeDiagnosticLogger.shared.log(.authoring, action: "batchTransfer.warn", detail: "count=\(docs.count) bytes=\(estimatedBytes)")
            return
        }
        Task { await executeBatchTransferToAuthoring(docs) }
    }

    private func executeBatchTransferToAuthoring(_ docs: [UnifiedShelfDocument]) async {
        guard !isPreparingBatchTransfer else { return }
        isPreparingBatchTransfer = true
        defer { isPreparingBatchTransfer = false }
        do {
            _ = try await coursewareStore.prepareBatchAuthoringTransfer(documents: docs, library: libraryStore)
            exitMultiSelectMode()
            authoring.openAuthoring(in: coursewareStore, subject: currentSubjectID)
            showBatchNotice("已将 \(docs.count) 份笔记与课件转入「AI 制作课件」，清单已自动复制到剪贴板")
        } catch {
            archiveErrorMessage = "转入 AI 制作课件失败：\(error.localizedDescription)"
        }
    }

    private func showBatchNotice(_ text: String) {
        batchNoticeDismissTask?.cancel()
        batchNoticeText = text
        batchNoticeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            batchNoticeText = nil
        }
    }

    // MARK: 新建与导入融合液态玻璃悬浮操作卡片

    private var createImportOverlay: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showingCreateImportCard = false
                    }
                }

            IBCreateAndImportPopoverCard(
                currentSubjectID: currentSubjectID,
                subjects: coursewareStore.subjects.sorted(by: { $0.sortOrder < $1.sortOrder }),
                stagedItems: authoring.staged,
                isCatalogReadOnly: coursewareStore.isCatalogSaveSuspended,
                onClose: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showingCreateImportCard = false
                    }
                },
                onCreateSpec: { spec in
                    showingCreateImportCard = false
                    onCreateNotebookWithSpec(spec)
                },
                onImportLocalFiles: { subjectID in
                    showingCreateImportCard = false
                    if coursewareStore.isCatalogSaveSuspended {
                        archiveErrorMessage = "目录处于只读保护状态，请先恢复或备份重建目录后再导入。"
                    } else {
                        onImportLocalFiles(subjectID)
                    }
                },
                onImportPhotos: { images, subjectID in
                    showingCreateImportCard = false
                    onImportPhotos(images, subjectID)
                },
                onScanDocument: { subjectID in
                    showingCreateImportCard = false
                    onScanDocument(subjectID)
                },
                onOpenLANImport: {
                    showingCreateImportCard = false
                    onOpenLANImport()
                },
                onImportClipboardURL: { url, subjectID in
                    showingCreateImportCard = false
                    let item = coursewareStore.addLiveURL(url, subjectId: subjectID)
                    onOpenHTMLCourseware(item)
                },
                onImportClipboardHTML: { html, subjectID in
                    showingCreateImportCard = false
                    Task {
                        do {
                            let item = try await coursewareStore.addAuthoredHTML(
                                html,
                                title: "剪贴板导入课件",
                                subjectId: subjectID
                            )
                            onOpenHTMLCourseware(item)
                        } catch {
                            archiveErrorMessage = error.localizedDescription
                        }
                    }
                },
                onImportStagedItems: { items, subject in
                    showingCreateImportCard = false
                    Task {
                        var importedCount = 0
                        var lastAdded: HTMLCoursewareItem?
                        for item in items {
                            do {
                                let added = try await authoring.moveStagedToNotes(item, in: coursewareStore, subject: subject)
                                importedCount += 1
                                lastAdded = added
                            } catch {
                                archiveErrorMessage = error.localizedDescription
                            }
                        }
                        if importedCount == 1, let added = lastAdded {
                            showStagedLinkNotice(item: added, destinationName: subject?.name ?? "未分类")
                        } else if importedCount > 1 {
                            showBatchNotice("已从「AI 制作课件」成功导入 \(importedCount) 份课件到书架")
                        }
                    }
                },
                onOpenAIAuthoring: {
                    showingCreateImportCard = false
                    authoring.openAuthoring(in: coursewareStore, subject: currentSubjectID)
                }
            )
            .padding(24)
            .transition(.scale(scale: 0.94).combined(with: .opacity))
        }
    }

    private var allActiveCount: Int { allUnifiedDocuments.count }
    private var recentCount: Int {
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        return allUnifiedDocuments.filter { $0.modifiedAt >= cutoff }.count
    }
    private var unfiledCount: Int {
        allUnifiedDocuments.filter { $0.subjectId == nil && $0.folderID == nil }.count
    }
    private var starredCount: Int {
        allUnifiedDocuments.filter(\.isFavorite).count
    }

    private func documentCount(forSubject subjectID: UUID) -> Int {
        let linkedFolder = coursewareStore.subjects.first(where: { $0.id == subjectID })?.linkedFolderID
        return allUnifiedDocuments.filter {
            $0.subjectId == subjectID || (linkedFolder != nil && $0.folderID == linkedFolder)
        }.count
    }

    private var currentSubjectID: UUID? {
        if case .subject(let id) = selectedFilter { return id }
        return nil
    }

    private var parkedStagingRefreshKey: [String] {
        authoring.tasks.parked.map {
            "\($0.id.uuidString):\($0.running):\($0.draftID ?? ""):\($0.projectName):\($0.taskTitle)"
        }
    }

    private var filteredStagedCoursewares: [InkStagedCourseware] {
        AIStagingFilter.filter(authoring.staged, query: searchQuery, sort: sortOrder)
    }

    private var currentHeaderCount: Int {
        switch selectedFilter {
        case .aiStaging:
            return filteredStagedCoursewares.count
        case .trash:
            return trashedRecords.count + coursewareStore.trashedItems.count
        default:
            return filteredDocuments.count
        }
    }

    private var currentHeaderTitle: String {
        switch selectedFilter {
        case .all: return "全部笔记"
        case .recent: return "最近"
        case .unfiled: return "未分类"
        case .starred: return "收藏"
        case .aiStaging: return "AI 课件暂存"
        case .trash: return "废纸篓"
        case .subject(let id):
            return coursewareStore.subjects.first(where: { $0.id == id })?.name ?? "主题"
        }
    }

    private var sortOrderLabel: String {
        switch sortOrder {
        case .modifiedDescending: return "修改日期"
        case .createdDescending: return "创建日期"
        case .titleAscending: return "名称"
        }
    }

    private func groupedStagedByDate(_ items: [InkStagedCourseware]) -> [(title: String, items: [InkStagedCourseware])] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let weekStart = cal.date(byAdding: .day, value: -7, to: todayStart) ?? todayStart

        var today: [InkStagedCourseware] = []
        var thisWeek: [InkStagedCourseware] = []
        var earlier: [InkStagedCourseware] = []

        for item in items {
            let date = AIStagingFilter.date(for: item.updated)
            if date >= todayStart {
                today.append(item)
            } else if date >= weekStart {
                thisWeek.append(item)
            } else {
                earlier.append(item)
            }
        }

        var result: [(String, [InkStagedCourseware])] = []
        if !today.isEmpty { result.append(("今天", today)) }
        if !thisWeek.isEmpty { result.append(("本周", thisWeek)) }
        if !earlier.isEmpty { result.append(("更早", earlier)) }
        return result
    }

    private func moveStagedCoursewareToNotes(_ item: InkStagedCourseware, subject: CoursewareSubject?) async {
        guard !busyStagedIDs.contains(item.id) else { return }
        busyStagedIDs.insert(item.id)
        defer { busyStagedIDs.remove(item.id) }
        do {
            let added = try await authoring.moveStagedToNotes(item, in: coursewareStore, subject: subject)
            showStagedLinkNotice(item: added, destinationName: subject?.name ?? "未分类")
        } catch {
            archiveErrorMessage = error.localizedDescription
        }
    }

    private func deleteStagedCourseware(_ item: InkStagedCourseware) async {
        guard !busyStagedIDs.contains(item.id) else { return }
        busyStagedIDs.insert(item.id)
        defer { busyStagedIDs.remove(item.id) }
        do {
            try await authoring.deleteStaged(item)
        } catch {
            archiveErrorMessage = error.localizedDescription
        }
    }

    private func showStagedLinkNotice(item: HTMLCoursewareItem, destinationName: String) {
        linkNoticeDismissTask?.cancel()
        let notice = StagedLinkNotice(item: item, destinationName: destinationName)
        stagedLinkNotice = notice
        linkNoticeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, stagedLinkNotice?.id == notice.id else { return }
            stagedLinkNotice = nil
        }
    }

    private func dismissStagedLinkNotice() {
        linkNoticeDismissTask?.cancel()
        linkNoticeDismissTask = nil
        stagedLinkNotice = nil
    }

    private func formattedRelativeDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        if let weekAgo = cal.date(byAdding: .day, value: -6, to: Date()), date >= weekAgo {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.month().day())
    }

    // MARK: 文档操作

    private func openDocument(_ doc: UnifiedShelfDocument) {
        switch doc.source {
        case .nativeNotebook(let id):
            onOpenNativeNotebook(id)
        case .htmlCourseware(let item):
            onOpenHTMLCourseware(item)
        }
    }

    private func toggleStar(_ doc: UnifiedShelfDocument) {
        switch doc.source {
        case .htmlCourseware(let item):
            coursewareStore.toggleFavorite(id: item.id)
        case .nativeNotebook(let id):
            if let record = libraryStore.record(id) {
                libraryStore.setFavorite(!record.isFavorite, for: [record])
            }
        }
    }

    private func commitRename(_ doc: UnifiedShelfDocument, to newTitle: String) {
        switch doc.source {
        case .htmlCourseware(let item):
            coursewareStore.renameItem(id: item.id, to: newTitle)
        case .nativeNotebook(let id):
            if let record = libraryStore.record(id) {
                libraryStore.rename(record, to: newTitle)
            }
        }
    }

    private func moveDocument(_ doc: UnifiedShelfDocument, toSubjectID subjectID: UUID?) {
        switch doc.source {
        case .htmlCourseware(let item):
            coursewareStore.moveItem(id: item.id, toSubject: subjectID)
        case .nativeNotebook(let id):
            guard let record = libraryStore.record(id) else { return }
            if let subjectID,
               let subject = coursewareStore.subjects.first(where: { $0.id == subjectID }) {
                let folders = (try? libraryStore.context.fetch(FetchDescriptor<FolderRecord>())) ?? []
                let targetFolder = folders.first(where: { $0.id == subject.linkedFolderID })
                    ?? folders.first(where: { $0.name == subject.name })
                    ?? libraryStore.createFolder(name: subject.name, cloth: .slate)
                libraryStore.move([record], to: targetFolder)
            } else {
                libraryStore.move([record], to: nil)
            }
        }
    }

    private func deleteOrTrashDocument(_ doc: UnifiedShelfDocument) {
        switch doc.source {
        case .htmlCourseware(let item):
            archiveErrorMessage = coursewareStore.deleteItem(id: item.id)
        case .nativeNotebook(let id):
            if let record = libraryStore.record(id) {
                libraryStore.moveToTrash([record])
            }
        }
    }
}

// MARK: - 书架文件卡片

/// 工坊原位覆盖沿用原 UUID，但同时更换封面、修改日期和分组位置。
/// 只更新文件区的布局身份，保留外层 ScrollView、筛选和选中项，避免退出工坊时沿用旧格子的动画。
private struct IBLibraryContentRevision: ViewModifier {
    let revision: Int

    func body(content: Content) -> some View {
        content
            .id(revision)
            .transition(.identity)
            .transaction(value: revision) { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }
}

struct IBLibraryDocumentGrid<Cell: View>: View {
    let documents: [UnifiedShelfDocument]
    let revision: Int
    @ViewBuilder let cell: (UnifiedShelfDocument) -> Cell

    var body: some View {
        let groups = groupedDocumentsByDate(documents)
        let columns = [GridItem(.adaptive(minimum: IBLayout.cardMinWidth, maximum: 224), spacing: 22)]

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(groups, id: \.title) { group in
                Text(group.title)
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 8)

                LazyVGrid(columns: columns, spacing: 26) {
                    ForEach(group.docs) { doc in
                        cell(doc)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
        }
        .modifier(IBLibraryContentRevision(revision: revision))
    }

    private func groupedDocumentsByDate(_ docs: [UnifiedShelfDocument]) -> [(title: String, docs: [UnifiedShelfDocument])] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let weekStart = cal.date(byAdding: .day, value: -7, to: todayStart) ?? todayStart

        var today: [UnifiedShelfDocument] = []
        var thisWeek: [UnifiedShelfDocument] = []
        var earlier: [UnifiedShelfDocument] = []

        for doc in docs {
            if doc.modifiedAt >= todayStart {
                today.append(doc)
            } else if doc.modifiedAt >= weekStart {
                thisWeek.append(doc)
            } else {
                earlier.append(doc)
            }
        }

        var result: [(String, [UnifiedShelfDocument])] = []
        if !today.isEmpty { result.append(("今天", today)) }
        if !thisWeek.isEmpty { result.append(("本周", thisWeek)) }
        if !earlier.isEmpty { result.append(("更早", earlier)) }
        return result
    }
}

struct IBLibraryHTMLThumbnail: View {
    let doc: UnifiedShelfDocument

    var body: some View {
        if let data = doc.thumbnailData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            ProceduralDocumentThumbnail(type: doc.documentType, title: doc.title)
        }
    }
}

/// 滚动时系统 lift 与整卡缩放叠加会使旧卡片停留在偏移的预览位置。
/// 高亮只覆盖原有边界，封面、标题和菜单的命中区域始终使用同一个坐标系。
private struct IBLibraryDocumentHover: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
        content
            .hoverEffectDisabled()
            .contentShape(.contextMenuPreview, shape)
            .overlay {
                shape.fill(IBColor.accent.opacity(isHovering ? 0.09 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { isHovering = $0 }
            .onDisappear { isHovering = false }
    }
}

struct IBLibraryGridLabel<Thumbnail: View, Badges: View>: View {
    let title: String
    let subject: CoursewareSubject?
    let date: String
    let isSelected: Bool
    @ViewBuilder let thumbnail: () -> Thumbnail
    @ViewBuilder let badges: () -> Badges

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // 由网格列宽决定封面尺寸，异步缩略图和角标不参与测量。
            IBColor.paper
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { thumbnail() }
                .overlay { badges() }
                .clipShape(shape)
                .overlay(shape.strokeBorder(isSelected ? IBColor.accent : IBColor.line, lineWidth: isSelected ? 2 : 1))
                .ibShadow(.sm)

            Text(title.isEmpty ? "未命名笔记" : title)
                .font(IBFont.footnoteSemibold)
                .foregroundStyle(IBColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

            HStack(spacing: 6) {
                if let subject {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(IBColor.sRGB(subject.colorHex))
                        .frame(width: 7, height: 7)
                    Text(subject.name)
                        .lineLimit(1)
                    Text("·")
                }
                Text(date)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(IBFont.caption.monospacedDigit())
            .foregroundStyle(IBColor.textTertiary)
            .padding(.top, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - 原生 PDF / 纸张 / 白板高清第 1 页实景封面渲染视图

/// 直接读取并高清渲染原生 PDF / 纸张 / 白板笔记本的第 1 页内容（含纸张底纹、PDF 原页、手写笔迹、高亮、胶带与便签），
/// 彻底替代静态占位骨架，分辨率（720px）与排版质感与 HTML 课件卡齐平。
private struct NativeNotebookCoverThumbnailView: View {
    let root: StorageRoot
    let notebookID: UUID
    let firstPageID: UUID?
    let firstPageThumbKey: String?
    let modifiedAt: Date?
    let isLocked: Bool
    let documentType: NoteDocumentType
    let title: String
    let pageCount: Int
    let evenHighlights: Bool
    let indexVersion: Int
    let isCompact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?
    @State private var hasAttemptedLoad = false

    init(
        root: StorageRoot,
        notebookID: UUID,
        record: NotebookRecord?,
        documentType: NoteDocumentType,
        title: String,
        pageCount: Int,
        evenHighlights: Bool,
        indexVersion: Int,
        isCompact: Bool
    ) {
        self.root = root
        self.notebookID = notebookID
        self.firstPageID = record?.firstPageID
        self.firstPageThumbKey = record?.firstPageThumbKey
        self.modifiedAt = record?.modifiedAt
        self.isLocked = record?.isLocked ?? false
        self.documentType = documentType
        self.title = title
        self.pageCount = pageCount
        self.evenHighlights = evenHighlights
        self.indexVersion = indexVersion
        self.isCompact = isCompact
        _image = State(initialValue: PageThumbnailer.cachedFirstPageCover(
            root: root,
            notebookID: notebookID,
            firstPageID: record?.firstPageID,
            firstPageThumbKey: record?.firstPageThumbKey,
            even: evenHighlights
        ))
    }

    private var refreshToken: String {
        let pagePart = firstPageID?.uuidString ?? "none"
        let keyPart = firstPageThumbKey ?? "none"
        let modPart = modifiedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
        return "\(notebookID.uuidString)|\(pagePart)|\(keyPart)|\(modPart)|\(evenHighlights)|\(indexVersion)"
    }

    var body: some View {
        ZStack {
            if let uiImage = image {
                renderedCover(uiImage)
                    .blur(radius: isLocked ? (isCompact ? 3 : 10) : 0, opaque: true)
            } else if hasAttemptedLoad {
                ProceduralDocumentThumbnail(type: documentType, title: title)
            } else {
                // 首帧异步加载前保持温润纸面占位，避免骨架与真图闪烁跳变
                IBColor.paper
            }

            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: isCompact ? 10 : 18, weight: .semibold))
                    .foregroundStyle(IBColor.textPrimary)
                    .frame(width: isCompact ? 20 : 38, height: isCompact ? 20 : 38)
                    .background(IBColor.surface.opacity(0.9), in: Circle())
                    .overlay(Circle().stroke(IBColor.line, lineWidth: 1))
            }
        }
        .task(id: refreshToken) {
            if let hit = PageThumbnailer.cachedFirstPageCover(
                root: root,
                notebookID: notebookID,
                firstPageID: firstPageID,
                firstPageThumbKey: firstPageThumbKey,
                even: evenHighlights
            ) {
                image = hit
                hasAttemptedLoad = true
                return
            }
            let rendered = await PageThumbnailer.firstPageCover(
                root: root,
                notebookID: notebookID,
                night: false,
                even: evenHighlights
            )
            guard !Task.isCancelled else { return }
            if let rendered {
                image = rendered
            }
            hasAttemptedLoad = true
        }
    }

    @ViewBuilder
    private func renderedCover(_ uiImage: UIImage) -> some View {
        let framing = NativeCoverFraming.resolve(imageSize: uiImage.size)
        GeometryReader { geo in
            switch framing {
            case .topAlignedFill:
                ZStack {
                    IBColor.paper
                    Image(uiImage: uiImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .clipped()
                    if colorScheme == .dark && documentType == .pdf {
                        Color.black.opacity(0.06)
                    }
                }

            case .editorialSheetFit:
                if isCompact {
                    ZStack {
                        IBColor.surfaceSunken
                        Image(uiImage: uiImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .padding(2)
                    }
                } else {
                    ZStack {
                        // 温润纸台衬底（浅色暖白工作台 / 深色低眩暗面，告别难看黑灰边与裁切文字）
                        colorScheme == .dark ? IBColor.surfaceSunken : IBColor.bgWorkbench
                        Image(uiImage: uiImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .overlay {
                                if colorScheme == .dark && documentType == .pdf {
                                    Color.black.opacity(0.06)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(IBColor.line, lineWidth: 0.75)
                            )
                            .background {
                                if documentType == .pdf && pageCount > 1 {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(IBColor.paper.opacity(colorScheme == .dark ? 0.72 : 0.94))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .stroke(IBColor.line, lineWidth: 0.75)
                                        )
                                        .offset(x: 3.5, y: 3.5)
                                }
                            }
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.11),
                                radius: 5,
                                x: 0,
                                y: 2
                            )
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 28)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
    }
}

// MARK: - 3:4 程序化文档缩略图占位（清爽纸墨风，无 AI 味）

private struct ProceduralDocumentThumbnail: View {
    let type: NoteDocumentType
    let title: String

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size)
            ctx.fill(Path(rect), with: .color(IBColor.paper))

            switch type {
            case .htmlBundle, .htmlLiveURL:
                // 顶部交互课件眉栏
                let header = CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.14)
                ctx.fill(Path(header), with: .color(IBColor.accentSoft))
                let bar = CGRect(x: size.width * 0.09, y: header.midY - 2, width: size.width * 0.42, height: 4)
                ctx.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(IBColor.accent))

                // 课件标题与段落骨架
                let titleRect = CGRect(x: size.width * 0.09, y: size.height * 0.21, width: size.width * 0.62, height: 5)
                ctx.fill(Path(roundedRect: titleRect, cornerRadius: 1.5), with: .color(IBColor.textPrimary.opacity(0.65)))
                for i in 0..<3 {
                    let y = size.height * (0.29 + CGFloat(i) * 0.04)
                    let w = size.width * (i == 2 ? 0.56 : 0.80)
                    ctx.fill(Path(roundedRect: CGRect(x: size.width * 0.09, y: y, width: w, height: 2), cornerRadius: 1), with: .color(IBColor.lineStrong))
                }

                // 坐标系与抛物线图示
                var axes = Path()
                axes.move(to: CGPoint(x: size.width * 0.15, y: size.height * 0.78))
                axes.addLine(to: CGPoint(x: size.width * 0.85, y: size.height * 0.78))
                axes.move(to: CGPoint(x: size.width * 0.35, y: size.height * 0.48))
                axes.addLine(to: CGPoint(x: size.width * 0.35, y: size.height * 0.86))
                ctx.stroke(axes, with: .color(IBColor.lineStrong), lineWidth: 1)

                var curve = Path()
                curve.move(to: CGPoint(x: size.width * 0.22, y: size.height * 0.54))
                curve.addQuadCurve(
                    to: CGPoint(x: size.width * 0.72, y: size.height * 0.54),
                    control: CGPoint(x: size.width * 0.47, y: size.height * 0.96)
                )
                ctx.stroke(curve, with: .color(IBColor.sRGB("#1E4FB8")), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            case .pdf:
                // 双栏学术讲义骨架
                let head = CGRect(x: size.width * 0.09, y: size.height * 0.09, width: size.width * 0.52, height: 4.5)
                ctx.fill(Path(roundedRect: head, cornerRadius: 1.5), with: .color(IBColor.textSecondary.opacity(0.6)))
                for row in 0..<6 {
                    let y = size.height * (0.17 + CGFloat(row) * 0.036)
                    ctx.fill(Path(CGRect(x: size.width * 0.09, y: y, width: size.width * 0.38, height: 2)), with: .color(IBColor.lineStrong))
                    ctx.fill(Path(CGRect(x: size.width * 0.53, y: y, width: size.width * 0.38, height: 2)), with: .color(IBColor.lineStrong))
                }
                let box = CGRect(x: size.width * 0.22, y: size.height * 0.44, width: size.width * 0.56, height: size.height * 0.22)
                ctx.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(IBColor.lineStrong), lineWidth: 1)
                for row in 0..<4 {
                    let y = size.height * (0.72 + CGFloat(row) * 0.038)
                    ctx.fill(Path(CGRect(x: size.width * 0.09, y: y, width: size.width * (row == 3 ? 0.55 : 0.82), height: 2)), with: .color(IBColor.lineStrong))
                }

            case .paper:
                // 经典暖白横线与红色装订线
                var rules = Path()
                var y = size.height * 0.16
                while y < size.height * 0.90 {
                    rules.move(to: CGPoint(x: 0, y: y))
                    rules.addLine(to: CGPoint(x: size.width, y: y))
                    y += size.height * 0.075
                }
                ctx.stroke(rules, with: .color(IBColor.paperRule), lineWidth: 0.9)

                var margin = Path()
                margin.move(to: CGPoint(x: size.width * 0.13, y: 0))
                margin.addLine(to: CGPoint(x: size.width * 0.13, y: size.height))
                ctx.stroke(margin, with: .color(IBColor.paperMargin), lineWidth: 0.9)

                var ink = Path()
                ink.move(to: CGPoint(x: size.width * 0.20, y: size.height * 0.38))
                ink.addCurve(
                    to: CGPoint(x: size.width * 0.72, y: size.height * 0.37),
                    control1: CGPoint(x: size.width * 0.35, y: size.height * 0.34),
                    control2: CGPoint(x: size.width * 0.54, y: size.height * 0.41)
                )
                ctx.stroke(ink, with: .color(IBColor.textPrimary.opacity(0.65)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
        }
    }
}

// MARK: - 书架定制精雕矢量图标（零 Emoji，纯矢量 Path）

/// 左侧栏「AI 实时答疑」专属克制线性图标（简洁白板对话与题解笔触）。
private struct IBQASidebarEmblem: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)

            // 精致圆角问答气泡框
            let bubble = Path(roundedRect: CGRect(x: w * 0.08, y: h * 0.10, width: w * 0.84, height: h * 0.64), cornerRadius: w * 0.18)
            ctx.stroke(bubble, with: .color(color), style: stroke)

            // 左下角收尾小折角
            var tail = Path()
            tail.move(to: CGPoint(x: w * 0.26, y: h * 0.74))
            tail.addLine(to: CGPoint(x: w * 0.20, y: h * 0.90))
            tail.addLine(to: CGPoint(x: w * 0.44, y: h * 0.74))
            ctx.stroke(tail, with: .color(color), style: stroke)

            // 内部几何图示 + 两条简洁演算线
            var tri = Path()
            tri.move(to: CGPoint(x: w * 0.24, y: h * 0.56))
            tri.addLine(to: CGPoint(x: w * 0.36, y: h * 0.28))
            tri.addLine(to: CGPoint(x: w * 0.48, y: h * 0.56))
            tri.closeSubpath()
            ctx.stroke(tri, with: .color(color), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))

            var lines = Path()
            lines.move(to: CGPoint(x: w * 0.58, y: h * 0.36))
            lines.addLine(to: CGPoint(x: w * 0.78, y: h * 0.36))
            lines.move(to: CGPoint(x: w * 0.58, y: h * 0.52))
            lines.addLine(to: CGPoint(x: w * 0.74, y: h * 0.52))
            ctx.stroke(lines, with: .color(color), style: stroke)
        }
    }
}

/// 左侧栏「AI 制作课件」专属克制线性图标（交互课件画框 + 精密版式模块）。
private struct IBCourseForgeEmblem: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)

            // 外框页面
            let frame = Path(roundedRect: CGRect(x: w * 0.08, y: h * 0.12, width: w * 0.84, height: h * 0.76), cornerRadius: w * 0.16)
            ctx.stroke(frame, with: .color(color), style: stroke)

            // 顶部细分隔线
            var topLine = Path()
            topLine.move(to: CGPoint(x: w * 0.10, y: h * 0.34))
            topLine.addLine(to: CGPoint(x: w * 0.90, y: h * 0.34))
            ctx.stroke(topLine, with: .color(color), style: StrokeStyle(lineWidth: 1.35, lineCap: .round))

            // 左侧坐标曲线微图
            var curve = Path()
            curve.move(to: CGPoint(x: w * 0.22, y: h * 0.70))
            curve.addQuadCurve(to: CGPoint(x: w * 0.52, y: h * 0.50), control: CGPoint(x: w * 0.34, y: h * 0.48))
            ctx.stroke(curve, with: .color(color), style: stroke)

            // 右侧交互滑块与短线
            var slider = Path()
            slider.move(to: CGPoint(x: w * 0.62, y: h * 0.52))
            slider.addLine(to: CGPoint(x: w * 0.80, y: h * 0.52))
            slider.move(to: CGPoint(x: w * 0.62, y: h * 0.68))
            slider.addLine(to: CGPoint(x: w * 0.76, y: h * 0.68))
            ctx.stroke(slider, with: .color(color), style: stroke)
        }
    }
}

/// 顶栏多选模式开关矢量图标。
private struct IBMultiSelectIcon: View {
    let active: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)

            let box = Path(roundedRect: CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.72), cornerRadius: w * 0.20)
            ctx.stroke(box, with: .color(color), style: stroke)

            var check = Path()
            check.move(to: CGPoint(x: w * 0.32, y: h * 0.51))
            check.addLine(to: CGPoint(x: w * 0.45, y: h * 0.64))
            check.addLine(to: CGPoint(x: w * 0.70, y: h * 0.37))
            ctx.stroke(check, with: .color(color), style: StrokeStyle(lineWidth: active ? 2.0 : 1.7, lineCap: .round, lineJoin: .round))
        }
    }
}

/// 相册图片导入矢量图标。
private struct IBPhotoIcon: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            let frame = Path(roundedRect: CGRect(x: w * 0.10, y: h * 0.16, width: w * 0.80, height: h * 0.68), cornerRadius: w * 0.16)
            ctx.stroke(frame, with: .color(color), style: stroke)
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.26, y: h * 0.30, width: w * 0.14, height: w * 0.14)), with: .color(color))
            var ridge = Path()
            ridge.move(to: CGPoint(x: w * 0.14, y: h * 0.74))
            ridge.addLine(to: CGPoint(x: w * 0.42, y: h * 0.50))
            ridge.addLine(to: CGPoint(x: w * 0.58, y: h * 0.63))
            ridge.addLine(to: CGPoint(x: w * 0.72, y: h * 0.48))
            ridge.addLine(to: CGPoint(x: w * 0.86, y: h * 0.74))
            ctx.stroke(ridge, with: .color(color), style: stroke)
        }
    }
}

/// 扫描文档矢量图标。
private struct IBScanDocIcon: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
            var corners = Path()
            // 四角扫描框
            corners.move(to: CGPoint(x: w * 0.14, y: h * 0.34))
            corners.addLine(to: CGPoint(x: w * 0.14, y: h * 0.14))
            corners.addLine(to: CGPoint(x: w * 0.34, y: h * 0.14))

            corners.move(to: CGPoint(x: w * 0.66, y: h * 0.14))
            corners.addLine(to: CGPoint(x: w * 0.86, y: h * 0.14))
            corners.addLine(to: CGPoint(x: w * 0.86, y: h * 0.34))

            corners.move(to: CGPoint(x: w * 0.86, y: h * 0.66))
            corners.addLine(to: CGPoint(x: w * 0.86, y: h * 0.86))
            corners.addLine(to: CGPoint(x: w * 0.66, y: h * 0.86))

            corners.move(to: CGPoint(x: w * 0.34, y: h * 0.86))
            corners.addLine(to: CGPoint(x: w * 0.14, y: h * 0.86))
            corners.addLine(to: CGPoint(x: w * 0.14, y: h * 0.66))

            // 居中扫描线
            corners.move(to: CGPoint(x: w * 0.20, y: h * 0.50))
            corners.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            ctx.stroke(corners, with: .color(color), style: stroke)
        }
    }
}

// MARK: - 新建笔记与导入融合液态玻璃悬浮操作卡片

private struct IBCreateAndImportPopoverCard: View {
    enum CompactTab: String, CaseIterable, Identifiable {
        case create = "新建空白笔记"
        case importDoc = "导入笔记与课件"
        var id: String { rawValue }
    }

    let currentSubjectID: UUID?
    let subjects: [CoursewareSubject]
    let stagedItems: [InkStagedCourseware]
    let isCatalogReadOnly: Bool

    let onClose: () -> Void
    let onCreateSpec: (IBNotebookCreationSpec) -> Void
    let onImportLocalFiles: (UUID?) -> Void
    let onImportPhotos: ([UIImage], UUID?) -> Void
    let onScanDocument: (UUID?) -> Void
    let onOpenLANImport: () -> Void
    let onImportClipboardURL: (URL, UUID?) -> Void
    let onImportClipboardHTML: (String, UUID?) -> Void
    let onImportStagedItems: ([InkStagedCourseware], CoursewareSubject?) -> Void
    let onOpenAIAuthoring: () -> Void

    @State private var compactTab: CompactTab = .create
    @State private var titleInput: String = ""
    @State private var selectedStyle: IBPaperStylePreset = .narrowRuled
    @State private var selectedColor: PaperColor = UserDefaults.standard.defaultPaperColor
    @State private var selectedSize: IBPaperSizePreset = .a4
    @State private var targetSubjectID: UUID?

    // 导入板块状态
    @State private var showingShareGuide = false
    @State private var clipboardFeedback: String?
    @State private var pickedPhotoItems: [PhotosPickerItem] = []
    @State private var isLoadingPhotos = false
    @State private var selectedStagedIDs: Set<String> = []

    init(
        currentSubjectID: UUID?,
        subjects: [CoursewareSubject],
        stagedItems: [InkStagedCourseware],
        isCatalogReadOnly: Bool,
        onClose: @escaping () -> Void,
        onCreateSpec: @escaping (IBNotebookCreationSpec) -> Void,
        onImportLocalFiles: @escaping (UUID?) -> Void,
        onImportPhotos: @escaping ([UIImage], UUID?) -> Void,
        onScanDocument: @escaping (UUID?) -> Void,
        onOpenLANImport: @escaping () -> Void,
        onImportClipboardURL: @escaping (URL, UUID?) -> Void,
        onImportClipboardHTML: @escaping (String, UUID?) -> Void,
        onImportStagedItems: @escaping ([InkStagedCourseware], CoursewareSubject?) -> Void,
        onOpenAIAuthoring: @escaping () -> Void
    ) {
        self.currentSubjectID = currentSubjectID
        self.subjects = subjects
        self.stagedItems = stagedItems
        self.isCatalogReadOnly = isCatalogReadOnly
        self.onClose = onClose
        self.onCreateSpec = onCreateSpec
        self.onImportLocalFiles = onImportLocalFiles
        self.onImportPhotos = onImportPhotos
        self.onScanDocument = onScanDocument
        self.onOpenLANImport = onOpenLANImport
        self.onImportClipboardURL = onImportClipboardURL
        self.onImportClipboardHTML = onImportClipboardHTML
        self.onImportStagedItems = onImportStagedItems
        self.onOpenAIAuthoring = onOpenAIAuthoring
        self._targetSubjectID = State(initialValue: currentSubjectID)
    }

    private var targetSubject: CoursewareSubject? {
        guard let targetSubjectID else { return nil }
        return subjects.first(where: { $0.id == targetSubjectID })
    }

    var body: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 680
            let cardWidth = min(isWide ? 760 : 480, geo.size.width)
            let cardMaxHeight = min(isWide ? 600 : 660, geo.size.height)

            VStack(spacing: 0) {
                // 顶部标题与目标主题选择器 + 关闭按钮
                HStack(spacing: 12) {
                    Text("新建与导入")
                        .font(IBFont.headlineBold)
                        .foregroundStyle(IBColor.textPrimary)

                    Menu {
                        Button("存入：未分类") { targetSubjectID = nil }
                        if !subjects.isEmpty {
                            Divider()
                            ForEach(subjects) { subject in
                                Button(subject.name) { targetSubjectID = subject.id }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if let subject = targetSubject {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(IBColor.sRGB(subject.colorHex))
                                    .frame(width: 8, height: 8)
                                Text(subject.name)
                                    .foregroundStyle(IBColor.textPrimary)
                            } else {
                                Text("未分类")
                                    .foregroundStyle(IBColor.textSecondary)
                            }
                            InkBridgeIcon(.chevronDown, size: 12, color: IBColor.textTertiary)
                        }
                        .font(IBFont.caption)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(IBColor.surfaceSunken))
                        .overlay(Capsule().stroke(IBColor.line, lineWidth: 1))
                    }

                    Spacer()

                    Button(action: onClose) {
                        InkBridgeIcon(.close, size: 14, color: IBColor.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(IBColor.surfaceSunken))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭悬浮卡片")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                Rectangle().fill(IBColor.line).frame(height: 1)

                if isWide {
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView(.vertical, showsIndicators: false) {
                            createNotebookSection
                                .padding(18)
                        }
                        .frame(width: cardWidth * 0.54)

                        Rectangle().fill(IBColor.line).frame(width: 1)

                        ScrollView(.vertical, showsIndicators: false) {
                            importSection
                                .padding(18)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    // 窄屏自动分段，避免信息挤压
                    HStack(spacing: 2) {
                        ForEach(CompactTab.allCases) { tab in
                            let active = compactTab == tab
                            Button {
                                withAnimation(IBMotion.easeFast) { compactTab = tab }
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 13, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? IBColor.textPrimary : IBColor.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(active ? IBColor.surfaceRaised : .clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.surfaceSunken))
                    .padding(.horizontal, 18)
                    .padding(.top, 12)

                    ScrollView(.vertical, showsIndicators: false) {
                        if compactTab == .create {
                            createNotebookSection.padding(18)
                        } else {
                            importSection.padding(18)
                        }
                    }
                }
            }
            .frame(width: cardWidth)
            .frame(maxHeight: cardMaxHeight)
            .ibLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), style: .regular, interactive: false)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )
            .ibShadow(.popover)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .onChange(of: pickedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPickedPhotos(items) }
        }
    }

    // MARK: 板块 (a) 新建空白笔记

    private var createNotebookSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("新建空白笔记")
                    .font(IBFont.subheadSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                Spacer()
                Text("\(selectedStyle.title) · \(selectedSize.title)")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)
            }

            TextField("笔记名称（留空按样式与日期自动命名）", text: $titleInput)
                .font(IBFont.footnote)
                .foregroundStyle(IBColor.textPrimary)
                .padding(.horizontal, 11)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(IBColor.surfaceSunken)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(IBColor.line, lineWidth: 1)
                )

            // 8 种纸张样式缩略图网格
            VStack(alignment: .leading, spacing: 8) {
                Text("纸张样式")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74, maximum: 92), spacing: 9)], spacing: 10) {
                    ForEach(IBPaperStylePreset.allCases) { preset in
                        let isSelected = selectedStyle == preset
                        Button {
                            withAnimation(IBMotion.easeFast) { selectedStyle = preset }
                        } label: {
                            VStack(spacing: 5) {
                                IBPaperStyleThumbnailView(
                                    preset: preset,
                                    paperColor: selectedColor,
                                    isSelected: isSelected
                                )
                                .frame(height: 76)
                                Text(preset.title)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? IBColor.accent : IBColor.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 纸张底色
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("纸张底色")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Spacer()
                    Text(selectedColor.chineseLabel)
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textSecondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PaperColor.allCases) { colorOption in
                            let active = selectedColor == colorOption
                            Button {
                                selectedColor = colorOption
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(colorOption.previewColor)
                                        .frame(width: 24, height: 24)
                                        .overlay(Circle().stroke(IBColor.lineStrong, lineWidth: 0.8))
                                    if active {
                                        Circle()
                                            .stroke(IBColor.accent, lineWidth: 2.2)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                                .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(colorOption.chineseLabel)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            // 纸张尺寸（A4 / A3 / A5 / B5 / iPad 比例 / 无限白板）
            VStack(alignment: .leading, spacing: 7) {
                Text("纸张尺寸")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.textTertiary)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                    spacing: 7
                ) {
                    ForEach(IBPaperSizePreset.allCases) { sizeOption in
                        let active = selectedSize == sizeOption
                        Button {
                            withAnimation(IBMotion.easeFast) { selectedSize = sizeOption }
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sizeOption.title)
                                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? IBColor.accent : IBColor.textPrimary)
                                    .lineLimit(1)
                                Text(sizeOption.dimensionHint)
                                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                                    .foregroundStyle(IBColor.textTertiary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? IBColor.accentSoft : IBColor.surfaceSunken)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(active ? IBColor.accent : IBColor.line, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                let spec = IBNotebookCreationSpec(
                    title: titleInput,
                    style: selectedStyle,
                    paperColor: selectedColor,
                    sizePreset: selectedSize,
                    subjectID: targetSubjectID
                )
                onCreateSpec(spec)
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.plus, size: 15, color: IBColor.onAccent)
                    Text(selectedSize.isWhiteboard ? "创建无限白板" : "创建\(selectedStyle.title)笔记")
                        .font(IBFont.subheadSemibold)
                        .foregroundStyle(IBColor.onAccent)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.accent))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
    }

    // MARK: 板块 (b) 导入笔记与课件（4 大渠道）

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导入笔记与课件")
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)

            // ① 本地文件夹 / 系统文件（PDF / Word / Excel / PPT / MD / HTML / ZIP / OwlLuna）
            Button {
                onImportLocalFiles(targetSubjectID)
            } label: {
                importSourceRow(
                    title: "本地文件夹 / 系统文件",
                    subtitle: "支持 PDF / Word / Excel / PPT / MD / HTML / ZIP / OwlLuna"
                ) {
                    InkBridgeIcon(.importDoc, size: 17, color: IBColor.accent)
                }
            }
            .buttonStyle(.plain)

            // ② 微信或其他应用分享传入
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(IBMotion.easeFast) { showingShareGuide.toggle() }
                } label: {
                    importSourceRow(
                        title: "微信或其他应用分享传入",
                        subtitle: "在微信、Safari 或文件 App 选择「用其他应用打开 → 墨页」"
                    ) {
                        InkBridgeIcon(.share, size: 17, color: IBColor.sRGB("#0E7C94"))
                    }
                }
                .buttonStyle(.plain)

                if showingShareGuide {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 在微信或第三方应用中打开 PDF / Word / Excel / PPT / MD / HTML / ZIP 文件，点击右上角「用其他应用打开」并选择「墨页」即可自动导入。")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)
                        Text("2. 也可复制网页链接或 HTML 代码后，点下方按钮直接导入。")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textSecondary)

                        HStack(spacing: 8) {
                            Button("检测剪贴板导入") {
                                handleClipboardImport()
                            }
                            .font(IBFont.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(IBColor.accent)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(IBColor.accentSoft))
                            .buttonStyle(.plain)

                            Button("打开局域网接收") {
                                onOpenLANImport()
                            }
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(IBColor.surface))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                            .buttonStyle(.plain)
                        }

                        if let clipboardFeedback {
                            Text(clipboardFeedback)
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.surfaceSunken))
                }
            }

            // ③ 相册图片 / 扫描文档
            HStack(spacing: 8) {
                PhotosPicker(selection: $pickedPhotoItems, maxSelectionCount: 20, matching: .images) {
                    HStack(spacing: 8) {
                        if isLoadingPhotos {
                            ProgressView().controlSize(.mini)
                        } else {
                            IBPhotoIcon(color: IBColor.textPrimary)
                                .frame(width: 17, height: 17)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("相册图片")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                            Text("多选转为笔记")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isLoadingPhotos)

                Button {
                    onScanDocument(targetSubjectID)
                } label: {
                    HStack(spacing: 8) {
                        IBScanDocIcon(color: IBColor.textPrimary)
                            .frame(width: 17, height: 17)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("扫描文档")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(IBColor.textPrimary)
                            Text("纸质资料入库")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.textTertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(IBColor.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            // ④ 从「AI 制作课件」已制作好的课件列表勾选导入
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    HStack(spacing: 6) {
                        IBCourseForgeEmblem(color: IBColor.accent)
                            .frame(width: 15, height: 15)
                        Text("从「AI 制作课件」勾选导入")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.textPrimary)
                    }
                    Spacer()
                    if !stagedItems.isEmpty {
                        let allIDs = Set(stagedItems.map(\.id))
                        let allPicked = allIDs.isSubset(of: selectedStagedIDs)
                        Button(allPicked ? "取消全选" : "全选") {
                            if allPicked {
                                selectedStagedIDs.removeAll()
                            } else {
                                selectedStagedIDs = allIDs
                            }
                        }
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.accent)
                        .buttonStyle(.plain)
                    }
                }

                if stagedItems.isEmpty {
                    HStack(spacing: 10) {
                        Text("暂无待导入的 AI 制作课件")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
                        Spacer()
                        Button("去制作") {
                            onOpenAIAuthoring()
                        }
                        .font(IBFont.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(IBColor.accent)
                        .buttonStyle(.plain)
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IBColor.surfaceSunken))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(stagedItems.prefix(8).enumerated()), id: \.element.id) { idx, item in
                            let picked = selectedStagedIDs.contains(item.id)
                            let title = AIStagingFilter.displayTitle(for: item)
                            Button {
                                if picked {
                                    selectedStagedIDs.remove(item.id)
                                } else {
                                    selectedStagedIDs.insert(item.id)
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    ZStack {
                                        Circle()
                                            .fill(picked ? IBColor.accent : .clear)
                                            .frame(width: 18, height: 18)
                                        Circle()
                                            .stroke(picked ? IBColor.accent : IBColor.lineStrong, lineWidth: 1.4)
                                            .frame(width: 18, height: 18)
                                        if picked {
                                            InkBridgeIcon(.check, size: 10, color: IBColor.onAccent)
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(title)
                                            .font(IBFont.caption)
                                            .fontWeight(.semibold)
                                            .foregroundStyle(IBColor.textPrimary)
                                            .lineLimit(1)
                                        Text(item.chatTitle.isEmpty ? item.name : item.chatTitle)
                                            .font(IBFont.caption2)
                                            .foregroundStyle(IBColor.textTertiary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(picked ? IBColor.accentSoft.opacity(0.45) : .clear)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if idx < min(stagedItems.count, 8) - 1 {
                                Rectangle().fill(IBColor.line).frame(height: 1).padding(.leading, 36)
                            }
                        }
                    }
                    .background(IBColor.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(IBColor.line, lineWidth: 1))

                    let chosenStaged = stagedItems.filter { selectedStagedIDs.contains($0.id) }
                    Button {
                        guard !chosenStaged.isEmpty else { return }
                        onImportStagedItems(chosenStaged, targetSubject)
                    } label: {
                        Text(chosenStaged.isEmpty ? "请勾选上方课件导入" : "导入所选课件（\(chosenStaged.count) 份）")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(chosenStaged.isEmpty ? IBColor.textTertiary : IBColor.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(chosenStaged.isEmpty ? IBColor.surfaceSunken : IBColor.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(chosenStaged.isEmpty || isCatalogReadOnly)
                }
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(IBColor.surfaceSunken.opacity(0.65)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(IBColor.lineHairline, lineWidth: 1))
        }
    }

    private func importSourceRow<Icon: View>(
        title: String,
        subtitle: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(IBColor.surfaceSunken)
                    .frame(width: 34, height: 34)
                icon()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IBFont.footnoteSemibold)
                    .foregroundStyle(IBColor.textPrimary)
                Text(subtitle)
                    .font(IBFont.caption2)
                    .foregroundStyle(IBColor.textTertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            InkBridgeIcon(.chevronRight, size: 13, color: IBColor.textTertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(IBColor.surface))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(IBColor.line, lineWidth: 1))
    }

    private func handleClipboardImport() {
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            clipboardFeedback = "剪贴板为空，请先复制网页地址或 HTML 课件源码。"
            return
        }
        if let url = URL(string: raw),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           url.host != nil {
            onImportClipboardURL(url, targetSubjectID)
            return
        }
        let lower = raw.lowercased()
        if lower.contains("<html") || lower.contains("<!doctype") || lower.contains("<body") {
            onImportClipboardHTML(raw, targetSubjectID)
            return
        }
        clipboardFeedback = "未识别为网址或 HTML 源码；如需导入文件，请使用上方「本地文件夹」或在微信中「用其他应用打开 → 墨页」。"
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        isLoadingPhotos = true
        defer {
            isLoadingPhotos = false
            pickedPhotoItems = []
        }
        var images: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                images.append(img)
            }
        }
        if !images.isEmpty {
            onImportPhotos(images, targetSubjectID)
        }
    }
}
