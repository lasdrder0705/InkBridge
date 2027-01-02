import SwiftUI
import UIKit
import InkBridgeKit

// MARK: - 页面 / 章节图层抽屉数据源模型

public struct IBPageSummaryItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let pageIndex: Int
    public let title: String
    public let isPDF: Bool
    public let isBoard: Bool
    public let hasInk: Bool

    public init(id: UUID, pageIndex: Int, title: String, isPDF: Bool = false, isBoard: Bool = false, hasInk: Bool = false) {
        self.id = id
        self.pageIndex = pageIndex
        self.title = title
        self.isPDF = isPDF
        self.isBoard = isBoard
        self.hasInk = hasInk
    }
}

public struct IBHTMLSceneSummaryItem: Identifiable, Hashable, Sendable {
    public var id: String { sceneKey }
    public let sceneKey: String
    public let displayTitle: String
    public let hasInk: Bool
    public let tapeCount: Int
    public let textCount: Int
    public let aiCardCount: Int
    public let updatedAt: Date

    public init(
        sceneKey: String,
        displayTitle: String,
        hasInk: Bool,
        tapeCount: Int,
        textCount: Int,
        aiCardCount: Int,
        updatedAt: Date
    ) {
        self.sceneKey = sceneKey
        self.displayTitle = displayTitle
        self.hasInk = hasInk
        self.tapeCount = tapeCount
        self.textCount = textCount
        self.aiCardCount = aiCardCount
        self.updatedAt = updatedAt
    }
}

public enum IBPageDrawerContentMode {
    case paperPages(
        pages: [IBPageSummaryItem],
        currentIndex: Int,
        onSelectPage: (Int) -> Void,
        onAddBlankPage: () -> Void,
        onAddWhiteboard: () -> Void,
        onDuplicatePage: (Int) -> Void,
        onDeletePage: (Int) -> Void
    )
    case htmlScenes(
        currentSceneKey: String,
        currentSceneTitle: String,
        scenes: [IBHTMLSceneSummaryItem],
        isGlobalBlackboardActive: Bool,
        isManualLayerLocked: Bool = false,
        onSelectScene: (String) -> Void,
        onToggleGlobalBlackboard: () -> Void,
        onUnlockManualLayer: () -> Void = {},
        onAddDraftLayer: () -> Void,
        onClearCurrentLayer: () -> Void
    )
}

// MARK: - 纸张 / PDF 页面筛选枚举

enum PDFPageFilterMode: String, CaseIterable, Identifiable {
    case all = "所有页面"
    case bookmarked = "书签"
    case annotated = "已批注"

    var id: String { rawValue }
}

// MARK: - 画布右下悬浮快捷翻页器（∧ 当前页 / 总页数 ∨，1:1 对标 cd1306d1.jpg）

struct IBFloatingPageQuickPager: View {
    let currentPageIndex: Int
    let totalPages: Int
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onTapPageBadge: (() -> Void)?

    private var shownNumber: Int { min(max(currentPageIndex + 1, 1), max(totalPages, 1)) }
    private var safeTotal: Int { max(totalPages, 1) }

    var body: some View {
        VStack(spacing: 2) {
            Button(action: onPrevious) {
                pagerChevron(up: true, enabled: currentPageIndex > 0)
                    .frame(width: 34, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(currentPageIndex <= 0)
            .accessibilityLabel("上一页")

            Button {
                onTapPageBadge?()
            } label: {
                VStack(spacing: 3) {
                    Text("\(shownNumber)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                    Rectangle()
                        .fill(Color.white.opacity(0.26))
                        .frame(width: 14, height: 0.9)
                    Text("\(safeTotal)")
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.68))
                }
                .padding(.vertical, 2)
                .frame(width: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("当前第 \(shownNumber) 页，共 \(safeTotal) 页")

            Button(action: onNext) {
                pagerChevron(up: false, enabled: currentPageIndex + 1 < safeTotal)
                    .frame(width: 34, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(currentPageIndex + 1 >= safeTotal)
            .accessibilityLabel("下一页")
        }
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(red: 0.14, green: 0.145, blue: 0.165).opacity(0.92))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.26), radius: 10, y: 4)
    }

    private func pagerChevron(up: Bool, enabled: Bool) -> some View {
        Canvas { ctx, size in
            var p = Path()
            let midX = size.width * 0.5
            let midY = size.height * 0.5
            if up {
                p.move(to: CGPoint(x: midX - 4.5, y: midY + 2.2))
                p.addLine(to: CGPoint(x: midX, y: midY - 2.3))
                p.addLine(to: CGPoint(x: midX + 4.5, y: midY + 2.2))
            } else {
                p.move(to: CGPoint(x: midX - 4.5, y: midY - 2.2))
                p.addLine(to: CGPoint(x: midX, y: midY + 2.3))
                p.addLine(to: CGPoint(x: midX + 4.5, y: midY - 2.2))
            }
            ctx.stroke(p, with: .color(.white.opacity(enabled ? 0.88 : 0.28)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - PDF 右侧精致页面预览栏 + 全屏 6 列网格视图（1:1 对标 cd1306d1 / fc73a999 / b09dcbb1 / 8dae836d）

struct PDFPagePreviewSidebarView: View {
    let document: NotebookDocument
    let currentIndex: Int
    let hasClipboardPages: Bool
    var onSelectPage: (Int) -> Void
    var onToggleBookmark: (UUID) -> Void
    var onAddPageAfter: (Int) -> Void
    var onAddCoverPage: () -> Void
    var onCutPages: ([UUID]) -> Void
    var onCopyPages: ([UUID]) -> Void
    var onPastePagesAfter: (Int) -> Void
    var onRotatePages: ([UUID]) -> Void
    var onDuplicateBackgrounds: ([UUID]) -> Void
    var onDuplicatePages: ([UUID]) -> Void
    var onCreateTemplateFromPage: (UUID) -> Void
    var onClearPages: ([UUID]) -> Void
    var onDeletePages: ([UUID]) -> Void
    var onClose: () -> Void

    @State private var isSelecting = false
    @State private var selectedPageIDs: Set<UUID> = []
    @State private var searchText = ""
    @State private var filterMode: PDFPageFilterMode = .all
    @State private var isFullScreenGridOpen = false

    private var filteredEntries: [(index: Int, page: NotebookPage)] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return document.pages.enumerated().compactMap { idx, page in
            switch filterMode {
            case .all:
                break
            case .bookmarked:
                guard page.bookmark != nil else { return nil }
            case .annotated:
                let annotated = page.inkHash != nil
                    || (document.loadedInk(page.id)?.strokes.isEmpty == false)
                    || page.hasItems
                    || page.hasStickyNotes
                guard annotated else { return nil }
            }
            if !query.isEmpty {
                let pageNumStr = "\(idx + 1)"
                let bm = (page.bookmark ?? "").lowercased()
                let typed = page.typedText.lowercased()
                let matches = pageNumStr.contains(query) || bm.contains(query) || typed.contains(query)
                if !matches { return nil }
            }
            return (idx, page)
        }
    }

    private var allFilteredSelected: Bool {
        let ids = Set(filteredEntries.map(\.page.id))
        return !ids.isEmpty && ids.isSubset(of: selectedPageIDs)
    }

    var body: some View {
        VStack(spacing: 0) {
            sidebarTopBar
            sidebarSearchAndFilter
            pageThumbnailScrollList
        }
        .frame(width: 236)
        .background(Color(red: 0.085, green: 0.09, blue: 0.105))
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
        .shadow(color: .black.opacity(0.32), radius: 18, x: -6)
        .fullScreenCover(isPresented: $isFullScreenGridOpen) {
            fullScreenGridSheet
        }
    }

    // MARK: 侧栏顶栏：[全屏展开↖↘] [选择 / 已选择 N + ✓] [✕]

    private var sidebarTopBar: some View {
        HStack(spacing: 8) {
            Button {
                isFullScreenGridOpen = true
            } label: {
                expandGridIcon(expanded: false)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.11)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开全屏页面网格")
            .accessibilityIdentifier("pdf.pages.expandGrid")

            Spacer(minLength: 4)

            if isSelecting {
                Text("已选择 \(selectedPageIDs.count)")
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSelecting = false
                        selectedPageIDs.removeAll()
                    }
                } label: {
                    InkBridgeIcon(.check, size: 15, color: .white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color(red: 0.22, green: 0.51, blue: 0.98)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("完成选择")
                .accessibilityIdentifier("pdf.pages.finishSelect")
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSelecting = true
                        if document.pages.indices.contains(currentIndex) {
                            selectedPageIDs = [document.pages[currentIndex].id]
                        }
                    }
                } label: {
                    Text("选择")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pdf.pages.toggleSelect")

                Spacer(minLength: 4)

                Button(action: onClose) {
                    InkBridgeIcon(.close, size: 13.5, color: Color.white.opacity(0.86))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.11)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭页面预览栏")
                .accessibilityIdentifier("pdf.pages.close")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    // MARK: 搜索胶囊与「所有页面 ∨」筛选

    private var sidebarSearchAndFilter: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                InkBridgeIcon(.search, size: 14, color: Color.white.opacity(0.5))
                TextField("搜索", text: $searchText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .tint(Color(red: 0.25, green: 0.55, blue: 1.0))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        InkBridgeIcon(.close, size: 11, color: Color.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))

            HStack {
                Menu {
                    ForEach(PDFPageFilterMode.allCases) { mode in
                        Button {
                            filterMode = mode
                        } label: {
                            HStack {
                                Text(mode.rawValue)
                                if filterMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(filterMode.rawValue)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                        InkBridgeIcon(.chevronDown, size: 12, color: Color.white.opacity(0.75))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if isSelecting && !selectedPageIDs.isEmpty {
                    batchMoreMenuButton(anchorIndex: currentIndex, compact: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: 侧栏真实缩略图列表

    private var pageThumbnailScrollList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(filteredEntries, id: \.page.id) { entry in
                        PDFPageThumbnailCard(
                            document: document,
                            page: entry.page,
                            index: entry.index,
                            isCurrent: entry.index == currentIndex,
                            isSelecting: isSelecting,
                            isSelected: selectedPageIDs.contains(entry.page.id),
                            onTapCard: {
                                if isSelecting {
                                    toggleSelection(entry.page.id)
                                } else {
                                    onSelectPage(entry.index)
                                }
                            },
                            onToggleBookmark: {
                                onToggleBookmark(entry.page.id)
                            },
                            moreMenu: {
                                AnyView(cardMoreMenu(for: entry))
                            }
                        )
                        .id(entry.page.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 22)
            }
            .onAppear {
                if document.pages.indices.contains(currentIndex) {
                    proxy.scrollTo(document.pages[currentIndex].id, anchor: .center)
                }
            }
        }
    }

    // MARK: 全屏 6 列页面网格（1:1 对标 fc73a999.jpg）

    private var fullScreenGridSheet: some View {
        GeometryReader { proxy in
            let colCount = proxy.size.width >= 900 ? 6 : (proxy.size.width >= 660 ? 4 : 3)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 18), count: colCount)

            VStack(spacing: 0) {
                // 全屏网格顶栏：[收起↘↖]  页面  [选择 / 已选择 N + ✓]
                HStack(spacing: 12) {
                    Button {
                        isFullScreenGridOpen = false
                    } label: {
                        expandGridIcon(expanded: true)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.white.opacity(0.11)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起全屏网格")

                    Spacer()

                    Text(isSelecting ? "已选择 \(selectedPageIDs.count) 页" : "页面")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)

                    Spacer()

                    if isSelecting {
                        HStack(spacing: 10) {
                            batchMoreMenuButton(anchorIndex: currentIndex, compact: false)
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isSelecting = false
                                    selectedPageIDs.removeAll()
                                }
                            } label: {
                                InkBridgeIcon(.check, size: 15, color: .white)
                                    .frame(width: 36, height: 36)
                                    .background(Circle().fill(Color(red: 0.22, green: 0.51, blue: 0.98)))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isSelecting = true
                                if document.pages.indices.contains(currentIndex) {
                                    selectedPageIDs = [document.pages[currentIndex].id]
                                }
                            }
                        } label: {
                            Text("选择")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .frame(height: 36)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)

                // 次级行：左「所有页面 ∨」，右圆角「搜索」
                HStack {
                    Menu {
                        ForEach(PDFPageFilterMode.allCases) { mode in
                            Button {
                                filterMode = mode
                            } label: {
                                HStack {
                                    Text(mode.rawValue)
                                    if filterMode == mode { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(filterMode.rawValue)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                            InkBridgeIcon(.chevronDown, size: 13, color: Color.white.opacity(0.75))
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    HStack(spacing: 8) {
                        InkBridgeIcon(.search, size: 14, color: Color.white.opacity(0.5))
                        TextField("搜索", text: $searchText)
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                InkBridgeIcon(.close, size: 11, color: Color.white.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(width: min(260, proxy.size.width * 0.36), height: 38)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 14)

                ScrollView {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(filteredEntries, id: \.page.id) { entry in
                            PDFPageThumbnailCard(
                                document: document,
                                page: entry.page,
                                index: entry.index,
                                isCurrent: entry.index == currentIndex,
                                isSelecting: isSelecting,
                                isSelected: selectedPageIDs.contains(entry.page.id),
                                onTapCard: {
                                    if isSelecting {
                                        toggleSelection(entry.page.id)
                                    } else {
                                        onSelectPage(entry.index)
                                        isFullScreenGridOpen = false
                                    }
                                },
                                onToggleBookmark: {
                                    onToggleBookmark(entry.page.id)
                                },
                                moreMenu: {
                                    AnyView(cardMoreMenu(for: entry))
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 32)
                }
            }
            .background(Color(red: 0.08, green: 0.085, blue: 0.098).ignoresSafeArea())
        }
        .preferredColorScheme(.dark)
    }

    // MARK: 单页 / 多选 `•••` 菜单（1:1 覆盖 cd1306d1.jpg & b09dcbb1.jpg 全部操作）

    @ViewBuilder
    private func cardMoreMenu(for entry: (index: Int, page: NotebookPage)) -> some View {
        if isSelecting {
            batchMoreMenu(anchorIndex: entry.index, fallbackID: entry.page.id)
        } else {
            singlePageMoreMenu(for: entry)
        }
    }

    private func singlePageMoreMenu(for entry: (index: Int, page: NotebookPage)) -> some View {
        Menu {
            Button {
                onAddPageAfter(entry.index)
            } label: {
                Label("添加页面", systemImage: "doc.badge.plus")
            }
            Button {
                onAddCoverPage()
            } label: {
                Label("添加封面", systemImage: "book.closed")
            }
            Divider()
            Button {
                onCutPages([entry.page.id])
            } label: {
                Label("剪切", systemImage: "scissors")
            }
            Button {
                onCopyPages([entry.page.id])
            } label: {
                Label("拷贝", systemImage: "doc.on.doc")
            }
            if hasClipboardPages {
                Button {
                    onPastePagesAfter(entry.index)
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
            }
            Divider()
            Button {
                onRotatePages([entry.page.id])
            } label: {
                Label("旋转", systemImage: "rotate.right")
            }
            Button {
                onDuplicateBackgrounds([entry.page.id])
            } label: {
                Label("复制背景", systemImage: "square.dashed")
            }
            Button {
                onDuplicatePages([entry.page.id])
            } label: {
                Label("复制", systemImage: "plus.square.on.square")
            }
            Button {
                onCreateTemplateFromPage(entry.page.id)
            } label: {
                Label("创建模板", systemImage: "doc.richtext")
            }
            Divider()
            Button {
                onClearPages([entry.page.id])
            } label: {
                Label("清除页面", systemImage: "paintbrush.pointed")
            }
            if document.pages.count > 1 {
                Button(role: .destructive) {
                    onDeletePages([entry.page.id])
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        } label: {
            moreCircleLabel
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(entry.index + 1) 页操作菜单")
    }

    private func batchMoreMenuButton(anchorIndex: Int, compact: Bool) -> some View {
        batchMoreMenu(anchorIndex: anchorIndex, fallbackID: nil, showTextLabel: !compact)
    }

    private func batchMoreMenu(anchorIndex: Int, fallbackID: UUID?, showTextLabel: Bool = false) -> some View {
        let activeIDs: [UUID] = {
            let ordered = document.pages.map(\.id).filter { selectedPageIDs.contains($0) }
            if !ordered.isEmpty { return ordered }
            if let fallbackID { return [fallbackID] }
            return []
        }()

        return Menu {
            Button {
                if allFilteredSelected {
                    selectedPageIDs.removeAll()
                } else {
                    selectedPageIDs = Set(filteredEntries.map(\.page.id))
                }
            } label: {
                Label(allFilteredSelected ? "取消全选" : "全选", systemImage: "checkmark.square.fill")
            }
            Button {
                onAddCoverPage()
            } label: {
                Label("添加封面", systemImage: "book.closed")
            }
            Divider()
            Button {
                onCutPages(activeIDs)
                selectedPageIDs.removeAll()
            } label: {
                Label("剪切", systemImage: "scissors")
            }
            .disabled(activeIDs.isEmpty)

            Button {
                onCopyPages(activeIDs)
            } label: {
                Label("拷贝", systemImage: "doc.on.doc")
            }
            .disabled(activeIDs.isEmpty)

            if hasClipboardPages {
                Button {
                    onPastePagesAfter(anchorIndex)
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
            }
            Divider()
            Button {
                onRotatePages(activeIDs)
            } label: {
                Label("旋转", systemImage: "rotate.right")
            }
            .disabled(activeIDs.isEmpty)

            Button {
                onDuplicateBackgrounds(activeIDs)
            } label: {
                Label("复制背景", systemImage: "square.dashed")
            }
            .disabled(activeIDs.isEmpty)

            Button {
                if let first = activeIDs.first {
                    onCreateTemplateFromPage(first)
                }
            } label: {
                Label("创建模板", systemImage: "doc.richtext")
            }
            .disabled(activeIDs.isEmpty)

            Button {
                for id in activeIDs {
                    onToggleBookmark(id)
                }
            } label: {
                Label("书签", systemImage: "bookmark")
            }
            .disabled(activeIDs.isEmpty)

            Divider()
            Button {
                onClearPages(activeIDs)
            } label: {
                Label("清除页面", systemImage: "paintbrush.pointed")
            }
            .disabled(activeIDs.isEmpty)

            Button(role: .destructive) {
                onDeletePages(activeIDs)
                selectedPageIDs.removeAll()
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(activeIDs.isEmpty)
        } label: {
            if showTextLabel {
                HStack(spacing: 5) {
                    InkBridgeIcon(.more, size: 14, color: .white)
                    Text("批量操作")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(Color.white.opacity(0.12)))
            } else {
                moreCircleLabel
            }
        }
        .buttonStyle(.plain)
    }

    private var moreCircleLabel: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.14, green: 0.145, blue: 0.17).opacity(0.92))
                .frame(width: 24, height: 24)
            HStack(spacing: 2.2) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.white.opacity(0.92)).frame(width: 3, height: 3)
                }
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }

    private func toggleSelection(_ id: UUID) {
        if selectedPageIDs.contains(id) {
            selectedPageIDs.remove(id)
        } else {
            selectedPageIDs.insert(id)
        }
    }

    private func expandGridIcon(expanded: Bool) -> some View {
        Canvas { ctx, sz in
            var p = Path()
            if expanded {
                // 收起向内对角箭头 ↘↖
                p.move(to: CGPoint(x: 4.5, y: 4.5))
                p.addLine(to: CGPoint(x: 9.2, y: 9.2))
                p.move(to: CGPoint(x: 9.2, y: 5.5))
                p.addLine(to: CGPoint(x: 9.2, y: 9.2))
                p.addLine(to: CGPoint(x: 5.5, y: 9.2))

                p.move(to: CGPoint(x: 15.5, y: 15.5))
                p.addLine(to: CGPoint(x: 10.8, y: 10.8))
                p.move(to: CGPoint(x: 10.8, y: 14.5))
                p.addLine(to: CGPoint(x: 10.8, y: 10.8))
                p.addLine(to: CGPoint(x: 14.5, y: 10.8))
            } else {
                // 展开向外对角箭头 ↖↘
                p.move(to: CGPoint(x: 9.2, y: 9.2))
                p.addLine(to: CGPoint(x: 4.5, y: 4.5))
                p.move(to: CGPoint(x: 8.5, y: 4.5))
                p.addLine(to: CGPoint(x: 4.5, y: 4.5))
                p.addLine(to: CGPoint(x: 4.5, y: 8.5))

                p.move(to: CGPoint(x: 10.8, y: 10.8))
                p.addLine(to: CGPoint(x: 15.5, y: 15.5))
                p.move(to: CGPoint(x: 11.5, y: 15.5))
                p.addLine(to: CGPoint(x: 15.5, y: 15.5))
                p.addLine(to: CGPoint(x: 15.5, y: 11.5))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.88)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 20, height: 20)
    }
}

private struct PDFPageThumbnailCard: View {
    let document: NotebookDocument
    let page: NotebookPage
    let index: Int
    let isCurrent: Bool
    let isSelecting: Bool
    let isSelected: Bool
    var onTapCard: () -> Void
    var onToggleBookmark: () -> Void
    var moreMenu: () -> AnyView

    @PaperNight private var night
    @AppStorage(SettingsKey.evenHighlights) private var evenHighlights = false
    @State private var image: UIImage?

    private var aspectRatio: CGFloat {
        let sz = page.shownSize
        guard sz.height > 1 else { return 595.0 / 842.0 }
        return min(max(sz.width / sz.height, 0.45), 1.8)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Group {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color(uiColor: page.paperShown(night: night)))
                    }
                }
                .aspectRatio(aspectRatio, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            (isSelecting ? isSelected : isCurrent)
                                ? Color(red: 0.24, green: 0.54, blue: 0.99)
                                : Color.white.opacity(0.14),
                            lineWidth: (isSelecting ? isSelected : isCurrent) ? 2.6 : 1
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapCard)

                // 右上角书签按钮
                VStack {
                    HStack {
                        if isSelecting {
                            ZStack {
                                Circle()
                                    .fill(isSelected ? Color(red: 0.24, green: 0.54, blue: 0.99) : Color.black.opacity(0.45))
                                    .frame(width: 22, height: 22)
                                if isSelected {
                                    InkBridgeIcon(.check, size: 11, color: .white)
                                } else {
                                    Circle().stroke(Color.white.opacity(0.72), lineWidth: 1.4).frame(width: 22, height: 22)
                                }
                            }
                            .padding(6)
                            .onTapGesture(perform: onTapCard)
                        }

                        Spacer()

                        Button(action: onToggleBookmark) {
                            bookmarkRibbon(isBookmarked: page.bookmark != nil)
                                .frame(width: 24, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 5)
                        .padding(.top, -1)
                        .accessibilityLabel(page.bookmark != nil ? "取消书签" : "添加书签")
                    }
                    Spacer()
                    // 左下角 ••• 菜单按钮
                    HStack {
                        moreMenu()
                            .padding(6)
                        Spacer()
                    }
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)

            Text("\(index + 1)")
                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(isCurrent ? Color(red: 0.36, green: 0.65, blue: 1.0) : Color.white.opacity(0.68))
        }
        .task(id: "\(page.id)-\(page.inkHash ?? "")-\(page.appearanceKey)-\(night)-\(evenHighlights)") {
            image = await document.thumbnail(for: page, night: night)
        }
    }

    private func bookmarkRibbon(isBookmarked: Bool) -> some View {
        Canvas { ctx, sz in
            var p = Path()
            let w: CGFloat = 14
            let h: CGFloat = 20
            let x = (sz.width - w) * 0.5
            let y: CGFloat = 2
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + w, y: y))
            p.addLine(to: CGPoint(x: x + w, y: y + h))
            p.addLine(to: CGPoint(x: x + w * 0.5, y: y + h - 5))
            p.addLine(to: CGPoint(x: x, y: y + h))
            p.closeSubpath()
            if isBookmarked {
                ctx.fill(p, with: .color(Color(red: 0.24, green: 0.54, blue: 0.99)))
            } else {
                ctx.fill(p, with: .color(Color.black.opacity(0.45)))
                ctx.stroke(p, with: .color(Color.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1))
            }
        }
    }
}

// MARK: - PageManagerDrawerView（兼容 HTML 课件章节抽屉与经典纸张页抽屉）

public struct PageManagerDrawerView: View {
    public var mode: IBPageDrawerContentMode
    public var onRevealAllTapes: () -> Void
    public var onCoverAllTapes: () -> Void
    public var onClose: () -> Void

    public init(
        mode: IBPageDrawerContentMode,
        onRevealAllTapes: @escaping () -> Void = {},
        onCoverAllTapes: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.mode = mode
        self.onRevealAllTapes = onRevealAllTapes
        self.onCoverAllTapes = onCoverAllTapes
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            drawerHeader
            Rectangle().fill(IBColor.line).frame(height: 1)

            tapeQuickBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Rectangle().fill(IBColor.line).frame(height: 1)

            ScrollView {
                switch mode {
                case let .htmlScenes(
                    currentSceneKey,
                    currentSceneTitle,
                    scenes,
                    isGlobalBlackboardActive,
                    isManualLayerLocked,
                    onSelectScene,
                    onToggleGlobalBlackboard,
                    onUnlockManualLayer,
                    onAddDraftLayer,
                    onClearCurrentLayer
                ):
                    htmlScenesBody(
                        currentSceneKey: currentSceneKey,
                        currentSceneTitle: currentSceneTitle,
                        scenes: scenes,
                        isGlobalBlackboardActive: isGlobalBlackboardActive,
                        isManualLayerLocked: isManualLayerLocked,
                        onSelectScene: onSelectScene,
                        onToggleGlobalBlackboard: onToggleGlobalBlackboard,
                        onUnlockManualLayer: onUnlockManualLayer,
                        onAddDraftLayer: onAddDraftLayer,
                        onClearCurrentLayer: onClearCurrentLayer
                    )

                case let .paperPages(
                    pages,
                    currentIndex,
                    onSelectPage,
                    onAddBlankPage,
                    onAddWhiteboard,
                    onDuplicatePage,
                    onDeletePage
                ):
                    paperPagesBody(
                        pages: pages,
                        currentIndex: currentIndex,
                        onSelectPage: onSelectPage,
                        onAddBlankPage: onAddBlankPage,
                        onAddWhiteboard: onAddWhiteboard,
                        onDuplicatePage: onDuplicatePage,
                        onDeletePage: onDeletePage
                    )
                }
            }
        }
        .frame(width: 304)
        .background(IBColor.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(IBColor.line).frame(width: 1)
        }
        .ibShadow(.lg)
    }

    private var drawerHeader: some View {
        HStack(spacing: 8) {
            InkBridgeIcon(.pages, size: 18, color: IBColor.accent)
            Text(drawerTitle)
                .font(IBFont.subheadSemibold)
                .foregroundStyle(IBColor.textPrimary)
            Spacer()
            Button(action: onClose) {
                InkBridgeIcon(.close, size: 16, color: IBColor.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.sm, style: .continuous))
            .accessibilityLabel("关闭页面与图层抽屉")
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private var drawerTitle: String {
        switch mode {
        case .htmlScenes: return "章节图层与草稿"
        case .paperPages(let pages, _, _, _, _, _, _): return "页面管理（\(pages.count) 页）"
        }
    }

    private var tapeQuickBar: some View {
        HStack(spacing: 8) {
            Button(action: onRevealAllTapes) {
                HStack(spacing: 5) {
                    InkBridgeIcon(.tape, size: 14, color: IBColor.textSecondary)
                    Text("揭晓全部胶带")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 30)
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
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))

            Button(action: onCoverAllTapes) {
                Text("盖上全部")
                    .font(IBFont.caption)
                    .foregroundStyle(IBColor.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.accentSoft)
                    )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
        }
    }

    private func htmlScenesBody(
        currentSceneKey: String,
        currentSceneTitle: String,
        scenes: [IBHTMLSceneSummaryItem],
        isGlobalBlackboardActive: Bool,
        isManualLayerLocked: Bool,
        onSelectScene: @escaping (String) -> Void,
        onToggleGlobalBlackboard: @escaping () -> Void,
        onUnlockManualLayer: @escaping () -> Void,
        onAddDraftLayer: @escaping () -> Void,
        onClearCurrentLayer: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("全局悬浮黑板层")
                                .font(IBFont.footnoteSemibold)
                                .foregroundStyle(isGlobalBlackboardActive ? IBColor.accent : IBColor.textPrimary)
                            if isGlobalBlackboardActive {
                                Text("书写中")
                                    .font(IBFont.caption2)
                                    .foregroundStyle(IBColor.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(IBColor.accentSoft))
                            }
                        }
                        Text("脱离网页滚动与章节切换，适合跨页演算推导")
                            .font(IBFont.caption2)
                            .foregroundStyle(IBColor.textTertiary)
                    }
                    Spacer()
                    Toggle(
                        "全局黑板",
                        isOn: Binding(
                            get: { isGlobalBlackboardActive },
                            set: { _ in onToggleGlobalBlackboard() }
                        )
                    )
                    .labelsHidden()
                    .tint(IBColor.accent)
                    .scaleEffect(0.84)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .fill(isGlobalBlackboardActive ? IBColor.accentSoft.opacity(0.65) : IBColor.surfaceSunken)
            )
            .overlay(
                RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                    .stroke(isGlobalBlackboardActive ? IBColor.accentRing : IBColor.lineHairline, lineWidth: 1)
            )

            if isManualLayerLocked && !isGlobalBlackboardActive {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(IBColor.accent)
                            .frame(width: 6, height: 6)
                        Text("已锁定手动草稿层")
                            .font(IBFont.footnoteSemibold)
                            .foregroundStyle(IBColor.accent)
                    }
                    Text("同章滚动保持当前草稿层与撤销记录，不自动跳回正文层。")
                        .font(IBFont.caption2)
                        .foregroundStyle(IBColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: onUnlockManualLayer) {
                        Text("恢复跟随网页章节")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.onAccent)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous).fill(IBColor.accent))
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .fill(IBColor.accentSoft.opacity(0.55))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: IBRadius.lg, style: .continuous)
                        .stroke(IBColor.accentRing, lineWidth: 1)
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("课件章节独立图层")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textTertiary)
                    Spacer()
                    Button(action: onAddDraftLayer) {
                        HStack(spacing: 4) {
                            InkBridgeIcon(.plus, size: 13, color: IBColor.accent)
                            Text("新增草稿页")
                                .font(IBFont.caption)
                                .foregroundStyle(IBColor.accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: Capsule())
                }

                let displayedScenes: [IBHTMLSceneSummaryItem] = {
                    var list = scenes
                    if !list.contains(where: { $0.sceneKey == currentSceneKey }) {
                        list.insert(
                            IBHTMLSceneSummaryItem(
                                sceneKey: currentSceneKey,
                                displayTitle: currentSceneTitle,
                                hasInk: false,
                                tapeCount: 0,
                                textCount: 0,
                                aiCardCount: 0,
                                updatedAt: Date()
                            ),
                            at: 0
                        )
                    }
                    return list
                }()

                ForEach(displayedScenes) { scene in
                    let isActive = !isGlobalBlackboardActive && scene.sceneKey == currentSceneKey
                    Button {
                        onSelectScene(scene.sceneKey)
                    } label: {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(isActive ? IBColor.accent : IBColor.lineStrong)
                                .frame(width: 3, height: 32)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(scene.displayTitle)
                                    .font(IBFont.footnoteSemibold)
                                    .foregroundStyle(isActive ? IBColor.accent : IBColor.textPrimary)
                                    .lineLimit(1)

                                HStack(spacing: 8) {
                                    Text(scene.sceneKey)
                                        .font(IBFont.mono(10))
                                        .foregroundStyle(IBColor.textTertiary)
                                        .lineLimit(1)
                                    if scene.hasInk || scene.tapeCount > 0 || scene.aiCardCount > 0 {
                                        Text(layerBadgeSummary(scene))
                                            .font(IBFont.caption2)
                                            .foregroundStyle(IBColor.textSecondary)
                                    }
                                }
                            }
                            Spacer()
                            if isActive {
                                InkBridgeIcon(.check, size: 15, color: IBColor.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(isActive ? IBColor.accentSoft : IBColor.surfaceSunken)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .stroke(isActive ? IBColor.accentRing : IBColor.lineHairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
                }
            }

            Button(role: .destructive, action: onClearCurrentLayer) {
                HStack(spacing: 6) {
                    InkBridgeIcon(.trash, size: 14, color: IBColor.danger)
                    Text(isGlobalBlackboardActive ? "清空悬浮黑板笔迹" : "清空当前章节图层")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.danger)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                        .fill(IBColor.dangerSoft)
                )
            }
            .buttonStyle(.plain)
            .ibPencilHover(shape: RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous))
            .padding(.top, 4)
        }
        .padding(14)
    }

    private func paperPagesBody(
        pages: [IBPageSummaryItem],
        currentIndex: Int,
        onSelectPage: @escaping (Int) -> Void,
        onAddBlankPage: @escaping () -> Void,
        onAddWhiteboard: @escaping () -> Void,
        onDuplicatePage: @escaping (Int) -> Void,
        onDeletePage: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button(action: onAddBlankPage) {
                    HStack(spacing: 5) {
                        InkBridgeIcon(.plus, size: 14, color: IBColor.onAccent)
                        Text("新增草稿页")
                            .font(IBFont.caption)
                            .foregroundStyle(IBColor.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                            .fill(IBColor.accent)
                    )
                }
                .buttonStyle(.plain)

                Button(action: onAddWhiteboard) {
                    Text("新增白板")
                        .font(IBFont.caption)
                        .foregroundStyle(IBColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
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
            }

            let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(pages) { page in
                    let isCurrent = page.pageIndex == currentIndex
                    Button {
                        onSelectPage(page.pageIndex)
                    } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                .fill(IBColor.paper)
                                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                .overlay(
                                    RoundedRectangle(cornerRadius: IBRadius.md, style: .continuous)
                                        .stroke(isCurrent ? IBColor.accent : IBColor.line, lineWidth: isCurrent ? 2 : 1)
                                )
                            Text("第 \(page.pageIndex + 1) 页")
                                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(isCurrent ? IBColor.accent : IBColor.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { onDuplicatePage(page.pageIndex) } label: { Label("复制此页", systemImage: "plus.square.on.square") }
                        if pages.count > 1 {
                            Button(role: .destructive) { onDeletePage(page.pageIndex) } label: { Label("删除此页", systemImage: "trash") }
                        }
                    }
                }
            }
        }
        .padding(14)
    }

    private func layerBadgeSummary(_ scene: IBHTMLSceneSummaryItem) -> String {
        var parts: [String] = []
        if scene.hasInk { parts.append("笔迹") }
        if scene.tapeCount > 0 { parts.append("\(scene.tapeCount) 胶带") }
        if scene.aiCardCount > 0 { parts.append("\(scene.aiCardCount) AI卡") }
        return parts.joined(separator: " · ")
    }
}
