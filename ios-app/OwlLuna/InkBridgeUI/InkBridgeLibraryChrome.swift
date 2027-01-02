import SwiftUI
import SwiftData
import UIKit
import InkBridgeKit
import InkBridgeAuthoring

// MARK: - 书架导航筛选范围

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

// MARK: - InkBridgeLibraryChrome（经典 Notability 中文书架视图组件）

/// 严格 1:1 复刻 `design/design-tokens.json` & `ui-reference.html` 的经典 Notability 中文书架：
/// - 左侧 256pt 侧栏：全部笔记 / 最近 / 未分类 / 收藏 / 废纸篓 + 可折叠分隔线（Dividers）与色标主题（Subjects）+ 底部局域网接收态芯片
/// - 右侧主区：60pt 顶栏（搜索框 + 排序 + 网格/列表切换 + 局域网接收 + 导入 HTML·ZIP·PDF + 新建笔记）、3:4 网格卡（含 HTML/实时/PDF/纸张微标）与 60pt 紧凑列表行
struct InkBridgeLibraryChrome: View {
    private struct StagedLinkNotice: Equatable {
        let id = UUID()
        let item: HTMLCoursewareItem
        let destinationName: String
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
    var onCreateWhiteboard: (UUID?) -> Void
    var onImportFiles: () -> Void
    var onOpenLANImport: () -> Void
    var onOpenHomeQA: () -> Void
    var onOpenSettings: () -> Void
    var onExportDocumentPDF: (UnifiedShelfDocument) -> Void
    var onExportDocumentHTML: (UnifiedShelfDocument) -> Void

    @State private var selectedFilter: IBLibraryNavFilter = .all
    @State private var viewMode: IBLibraryViewMode = .grid
    @State private var sortOrder: UnifiedShelfSortOrder = .modifiedDescending
    @State private var searchQuery: String = ""
    @State private var selectedDocumentID: UUID?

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
        onCreateWhiteboard: @escaping (UUID?) -> Void = { _ in },
        onImportFiles: @escaping () -> Void = {},
        onOpenLANImport: @escaping () -> Void = {},
        onOpenHomeQA: @escaping () -> Void = {},
        onOpenSettings: @escaping () -> Void = {},
        onExportDocumentPDF: @escaping (UnifiedShelfDocument) -> Void = { _ in },
        onExportDocumentHTML: @escaping (UnifiedShelfDocument) -> Void = { _ in }
    ) {
        self._authoring = State(initialValue: CourseAuthoringPresenter(tasks: authoringTasks))
        self.coursewareStore = coursewareStore
        self.onOpenNativeNotebook = onOpenNativeNotebook
        self.onOpenHTMLCourseware = onOpenHTMLCourseware
        self.onCreatePaperNote = onCreatePaperNote
        self.onCreateWhiteboard = onCreateWhiteboard
        self.onImportFiles = onImportFiles
        self.onOpenLANImport = onOpenLANImport
        self.onOpenHomeQA = onOpenHomeQA
        self.onOpenSettings = onOpenSettings
        self.onExportDocumentPDF = onExportDocumentPDF
        self.onExportDocumentHTML = onExportDocumentHTML
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: IBLayout.sidebarWidth)
            mainWorkspace
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(IBColor.bgWorkbench.ignoresSafeArea())
        .courseAuthoring(authoring, open: onOpenHTMLCourseware)
        .onAppear {
            coursewareStore.syncSubjectsWithLibrary(libraryStore)
        }
        .task(id: authoring.refresh) {
            await authoring.refreshStaged()
        }
        .task(id: parkedStagingRefreshKey) {
            await authoring.refreshStaged()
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
        }
        .onReceive(NotificationCenter.default.publisher(for: .inkBridgeCoursewareHTMLDidUpdate).receive(on: DispatchQueue.main)) { _ in
            Task { await authoring.refreshStaged() }
        }
        .onDisappear {
            linkNoticeDismissTask?.cancel()
            linkNoticeDismissTask = nil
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
                    HStack(spacing: 12) {
                        Button {
                            showingNewDividerAlert = true
                        } label: {
                            HStack(spacing: 4) {
                                InkBridgeIcon(.folderDivider, size: 14, color: IBColor.textTertiary)
                                Text("新建分隔线")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            addingSubjectDividerID = coursewareStore.dividers.first?.id
                            showingNewSubjectAlert = true
                        } label: {
                            HStack(spacing: 4) {
                                InkBridgeIcon(.plus, size: 13, color: IBColor.textTertiary)
                                Text("新建主题")
                                    .font(IBFont.caption)
                                    .foregroundStyle(IBColor.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 8)
                }
            }

            Spacer(minLength: 8)

            if UnifiedAIServiceStore.shared.bindings.teaching.isEnabled {
                Button(action: onOpenHomeQA) {
                    HStack(spacing: 8) {
                        InkBridgeIcon(.qaDesk, size: 16, color: IBColor.aiCyan)
                        Text("AI 实时答疑")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        InkBridgeIcon(.chevronRight, size: 12, color: IBColor.textTertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IBColor.aiSoft)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(IBColor.aiCyan.opacity(0.24), lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("AI 实时答疑")
                .accessibilityIdentifier("shelf.aiHomeQAButton")
                .padding(.horizontal, 2)
                .padding(.bottom, 6)
            }

            Button {
                authoring.openAuthoring(in: coursewareStore, subject: currentSubjectID)
            } label: {
                HStack(spacing: 8) {
                    InkBridgeIcon(.aiSpark, size: 16, color: IBColor.accent)
                    Text("AI 制作课件")
                        .font(IBFont.footnoteSemibold)
                        .foregroundStyle(IBColor.accent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if authoring.hasRunningTask {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(IBColor.accent)
                                .frame(width: 6, height: 6)
                            Text("生成中")
                                .font(IBFont.caption2)
                                .foregroundStyle(IBColor.accent)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(
                            Capsule(style: .continuous)
                                .fill(IBColor.surface.opacity(0.9))
                        )
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(IBColor.accentSoft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(IBColor.accent.opacity(0.16), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityLabel(authoring.hasRunningTask ? "AI 制作课件，生成中" : "AI 制作课件")
            .accessibilityIdentifier("shelf.aiAuthoringButton")
            .padding(.horizontal, 2)
            .padding(.bottom, 8)

            // 底部局域网接收状态条
            Button(action: onOpenLANImport) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coursewareStore.isLANServerRunning ? IBColor.success : IBColor.textDisabled)
                            .frame(width: 6, height: 6)
                        Text(coursewareStore.isLANServerRunning ? "局域网接收中" : "开启局域网接收")
                            .font(IBFont.caption)
                            .foregroundStyle(coursewareStore.isLANServerRunning ? IBColor.success : IBColor.textSecondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .continuous)
                            .fill(coursewareStore.isLANServerRunning ? IBColor.successSoft : IBColor.surfaceHover)
                    )

                    if let ip = LANNetworkHelper.preferredLANIPv4Address(), coursewareStore.isLANServerRunning {
                        Text(ip)
                            .font(IBFont.mono(10.5))
                            .foregroundStyle(IBColor.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) {
                Rectangle().fill(IBColor.line).frame(height: 1)
            }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .background(IBColor.surfaceSunken.ignoresSafeArea(edges: .vertical))
        .overlay(alignment: .trailing) {
            Rectangle().fill(IBColor.line).frame(width: 1).ignoresSafeArea(edges: .vertical)
        }
    }

    private func navItem(filter: IBLibraryNavFilter, icon: InkBridgeIconName, title: String, count: Int) -> some View {
        let isActive = selectedFilter == filter
        return Button {
            selectedFilter = filter
        } label: {
            HStack(spacing: 10) {
                InkBridgeIcon(icon, size: IBLayout.iconSm, color: isActive ? IBColor.accent : IBColor.textSecondary)
                Text(title)
                    .font(.system(size: 14, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                Spacer()
                Text("\(count)")
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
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

        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(IBMotion.easeBase) {
                        coursewareStore.toggleDividerExpanded(id: divider.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        InkBridgeIcon(.chevronDown, size: 14, color: IBColor.textTertiary)
                            .rotationEffect(.degrees(divider.isExpanded ? 0 : -90))
                        Text(divider.name)
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.textTertiary)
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
                    InkBridgeIcon(.plus, size: 13, color: IBColor.textTertiary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在\(divider.name)下新建主题")
            }
            .frame(height: 30)
            .padding(.top, 12)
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
                    .frame(width: 10, height: 10)
                    .padding(.horizontal, 4)

                Text(subject.name)
                    .font(.system(size: 14, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                    .lineLimit(1)

                Spacer()

                Text("\(count)")
                    .font(IBFont.caption.monospacedDigit())
                    .foregroundStyle(IBColor.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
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
                    // 大标题与份数统计
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(currentHeaderTitle)
                            .font(IBFont.title1)
                            .foregroundStyle(IBColor.textPrimary)
                        Text("\(currentHeaderCount) 份")
                            .font(IBFont.footnote.monospacedDigit())
                            .foregroundStyle(IBColor.textTertiary)
                        Spacer()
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
                .padding(.bottom, 32)
            }
        }
        .background(IBColor.bgWorkbench)
        .overlay(alignment: .bottom) {
            if let notice = stagedLinkNotice {
                stagedLinkToast(notice)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(IBMotion.easeBase, value: stagedLinkNotice?.id)
    }

    // MARK: 60pt 书架顶部操作条

    private var libraryTopBar: some View {
        HStack(spacing: 8) {
            // 搜索栏
            HStack(spacing: 8) {
                InkBridgeIcon(.search, size: 17, color: IBColor.textTertiary)
                TextField(
                    selectedFilter == .aiStaging ? "搜索暂存课件标题、文件名或对话摘要" : "搜索笔记、手写与课件内容",
                    text: $searchQuery
                )
                    .font(IBFont.footnote)
                    .foregroundStyle(IBColor.textPrimary)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        InkBridgeIcon(.close, size: 13, color: IBColor.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: 340)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(IBColor.lineHairline, lineWidth: 1)
            )

            Spacer(minLength: 8)

            // 排序菜单
            Menu {
                Button("按修改日期") { sortOrder = .modifiedDescending }
                Button("按创建日期") { sortOrder = .createdDescending }
                Button("按名称排序") { sortOrder = .titleAscending }
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.sort, size: 16, color: IBColor.textSecondary)
                    Text(sortOrderLabel)
                        .font(IBFont.footnote)
                        .foregroundStyle(IBColor.textSecondary)
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(RoundedRectangle(cornerRadius: 9))
            }

            // 网格 / 列表切换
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

            Rectangle()
                .fill(IBColor.line)
                .frame(width: 1, height: 20)
                .padding(.horizontal, 4)

            // 局域网接收
            Button(action: onOpenLANImport) {
                HStack(spacing: 6) {
                    InkBridgeIcon(.lanPush, size: 16, color: IBColor.textPrimary)
                    Text("局域网接收")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.surface))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(IBColor.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 9, style: .continuous))

            // 导入 HTML / ZIP / PDF
            Button {
                if coursewareStore.isCatalogSaveSuspended {
                    archiveErrorMessage = "目录处于只读保护状态，请先恢复或备份重建目录后再导入。"
                } else {
                    onImportFiles()
                }
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.importDoc, size: 16, color: IBColor.textPrimary)
                    Text("导入")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.textPrimary)
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.surface))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(IBColor.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 9, style: .continuous))

            // 主按钮：新建笔记（支持直接点选或展开纸张模板菜单）
            Menu {
                Button("AI 制作课件") { authoring.openAuthoring(in: coursewareStore, subject: currentSubjectID) }
                Divider()
                Button("横线纸笔记") { onCreatePaperNote(.ruled, currentSubjectID) }
                Button("数学方格纸") { onCreatePaperNote(.grid, currentSubjectID) }
                Button("点阵纸笔记") { onCreatePaperNote(.dotted, currentSubjectID) }
                Button("空白纸笔记") { onCreatePaperNote(.plain, currentSubjectID) }
                Divider()
                Button("自由无限白板") { onCreateWhiteboard(currentSubjectID) }
            } label: {
                HStack(spacing: 6) {
                    InkBridgeIcon(.plus, size: 16, color: IBColor.onAccent)
                    Text("新建笔记")
                        .font(IBFont.footnote)
                        .fontWeight(.medium)
                        .foregroundStyle(IBColor.onAccent)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(IBColor.accent))
            } primaryAction: {
                onCreatePaperNote(.ruled, currentSubjectID)
            }
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), prominent: true)
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
        .background(IBColor.surface.ignoresSafeArea(edges: .top))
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

    // MARK: 网格模式（按时间分组：今天 / 本周 / 更早）

    private func gridCard(_ doc: UnifiedShelfDocument) -> some View {
        let isSelected = selectedDocumentID == doc.id
        let subject = doc.subjectId.flatMap { id in coursewareStore.subjects.first(where: { $0.id == id }) }

        return Button {
            selectedDocumentID = doc.id
            openDocument(doc)
        } label: {
            IBLibraryGridLabel(
                title: doc.title,
                subject: subject,
                date: formattedRelativeDate(doc.modifiedAt),
                isSelected: isSelected
            ) {
                documentThumbnailContent(doc, isCompact: false)
            } badges: {
                ZStack {
                    // 左下角文件类型微标（HTML / 实时 / PDF / 纸张）
                    typeBadge(doc.documentType)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(7)

                    // 右下角页数微标（仅原生多页 PDF 展示，与左下角 PDF 微标呼应且不遮挡页面主体）
                    if doc.documentType == .pdf && doc.pageCount > 1 {
                        pdfPageCountBadge(doc.pageCount)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .padding(7)
                    }

                    // 右上角星标
                    if doc.isFavorite {
                        InkBridgeIcon(.star, size: 14, color: IBColor.warning, filled: true)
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

    // MARK: 紧凑列表模式（60pt 行）

    private var compactListContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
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
                let isSelected = selectedDocumentID == doc.id
                let subject = doc.subjectId.flatMap { id in coursewareStore.subjects.first(where: { $0.id == id }) }

                Button {
                    selectedDocumentID = doc.id
                    openDocument(doc)
                } label: {
                    HStack(spacing: 14) {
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
                    .background(isSelected ? IBColor.accentSoft : .clear)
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
                        onCreatePaperNote(.ruled, currentSubjectID)
                    } label: {
                        Text("新建纸张笔记")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.onAccent)
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 9).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)

                    Button(action: onOpenLANImport) {
                        Text("局域网接收课件")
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
            if !query.isEmpty {
                return doc.title.localizedStandardContains(query)
            }
            return true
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
