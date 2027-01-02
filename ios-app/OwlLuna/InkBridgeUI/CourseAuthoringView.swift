import SwiftUI
import CryptoKit
import Speech
import AVFoundation
import InkBridgeKit
import InkBridgeAuthoring

/// 纯函数过滤与显示规则，供书架「AI 课件暂存」分组与单元测试复用。
enum AIStagingFilter {
    static func filter(
        _ items: [InkStagedCourseware],
        query: String,
        sort: UnifiedShelfSortOrder = .modifiedDescending
    ) -> [InkStagedCourseware] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [InkStagedCourseware]
        if trimmed.isEmpty {
            matched = items
        } else {
            matched = items.filter { item in
                item.title.localizedStandardContains(trimmed)
                    || item.name.localizedStandardContains(trimmed)
                    || item.chatTitle.localizedStandardContains(trimmed)
            }
        }
        switch sort {
        case .titleAscending:
            return matched.sorted {
                let lhs = displayTitle(for: $0)
                let rhs = displayTitle(for: $1)
                let order = lhs.localizedStandardCompare(rhs)
                if order != .orderedSame { return order == .orderedAscending }
                if $0.updated != $1.updated { return $0.updated > $1.updated }
                return $0.id < $1.id
            }
        case .modifiedDescending, .createdDescending:
            return matched.sorted {
                if $0.updated != $1.updated { return $0.updated > $1.updated }
                return $0.id < $1.id
            }
        }
    }

    static func displayTitle(for item: InkStagedCourseware) -> String {
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            if trimmedName.lowercased().hasSuffix(".html") {
                let stem = String(trimmedName.dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !stem.isEmpty { return stem }
            }
            return trimmedName
        }
        return "未命名课件"
    }

    static func date(for updated: Double) -> Date {
        let seconds = updated > 10_000_000_000 ? updated / 1000.0 : updated
        return Date(timeIntervalSince1970: seconds)
    }
}

// MARK: - 分屏 AI 开发工坊纯布局 math / 数学识别保护 / 350ms 画布变更节流

/// 空白纸张 / 无限白板右侧分屏 AI 开发工坊的宽度约束与窄屏全屏降级计算。
enum SplitCanvasLayoutMath {
    static let dividerWidth: CGFloat = 14
    static let defaultRightWidth: CGFloat = 460
    static let minRightWidth: CGFloat = 420
    static let maxRightWidth: CGFloat = 620
    static let minSideBySideTotalWidth: CGFloat = 820
    /// 820 - 14 - 420 = 386，保证并排模式下左侧纸张/白板始终有舒适书写宽度。
    static let minLeftWidth: CGFloat = 386
    static let preferredWidthDefaultsKey = "inkbridge.splitAuthoring.preferredWidth.v1"

    struct Resolution: Equatable, Sendable {
        let canShowSideBySide: Bool
        let isEffectivelyExpanded: Bool
        let showsDivider: Bool
        let coversLeft: Bool
        let leftWidth: CGFloat
        let rightWidth: CGFloat
        let rightOriginX: CGFloat
    }

    static func clampRightWidth(_ proposed: CGFloat, totalWidth: CGFloat? = nil) -> CGFloat {
        var upper = maxRightWidth
        if let totalWidth, totalWidth >= minSideBySideTotalWidth {
            upper = min(maxRightWidth, max(minRightWidth, totalWidth - dividerWidth - minLeftWidth))
        }
        return min(max(proposed, minRightWidth), upper)
    }

    static func resolve(
        totalWidth: CGFloat,
        preferredRightWidth: CGFloat,
        isSplitOpen: Bool,
        isExpanded: Bool
    ) -> Resolution {
        let safeTotal = max(totalWidth, 0)
        let canSideBySide = safeTotal >= minSideBySideTotalWidth
        guard isSplitOpen else {
            return Resolution(
                canShowSideBySide: canSideBySide,
                isEffectivelyExpanded: false,
                showsDivider: false,
                coversLeft: false,
                leftWidth: safeTotal,
                rightWidth: 0,
                rightOriginX: safeTotal
            )
        }
        let clampedRight = clampRightWidth(preferredRightWidth, totalWidth: safeTotal)
        if isExpanded || !canSideBySide {
            // 宽屏下全屏展开时保持左侧并排宽度，避免展开/收起额外触发两次 PageStack 重排。
            let keptLeftWidth = canSideBySide
                ? max(safeTotal - dividerWidth - clampedRight, minLeftWidth)
                : safeTotal
            return Resolution(
                canShowSideBySide: canSideBySide,
                isEffectivelyExpanded: true,
                showsDivider: false,
                coversLeft: true,
                leftWidth: keptLeftWidth,
                rightWidth: safeTotal,
                rightOriginX: 0
            )
        }
        let leftWidth = max(safeTotal - dividerWidth - clampedRight, 0)
        return Resolution(
            canShowSideBySide: true,
            isEffectivelyExpanded: false,
            showsDivider: true,
            coversLeft: false,
            leftWidth: leftWidth,
            rightWidth: clampedRight,
            rightOriginX: leftWidth + dividerWidth
        )
    }

    static func loadPreferredWidth(from defaults: UserDefaults = .standard) -> CGFloat {
        let stored = defaults.double(forKey: preferredWidthDefaultsKey)
        guard stored > 0 else { return defaultRightWidth }
        return clampRightWidth(CGFloat(stored))
    }

    static func savePreferredWidth(_ width: CGFloat, to defaults: UserDefaults = .standard) {
        defaults.set(Double(clampRightWidth(width)), forKey: preferredWidthDefaultsKey)
    }
}

/// 开启右侧 AI 开发分屏时自动暂停左侧数学识别捕捉（防止画线框图误触发），关闭分屏后自动恢复原状。
struct SplitMathRecognitionGuard: Equatable, Sendable {
    private(set) var didAutoPause = false

    /// 开启分屏时调用；返回需要写入 `isAIEnabled` 的值（nil 表示保持现状）。
    mutating func beginSplit(currentAIEnabled: Bool) -> Bool? {
        guard !didAutoPause, currentAIEnabled else { return nil }
        didAutoPause = true
        return false
    }

    /// 若用户在分屏打开期间主动切换了左侧数学识别开关，则尊重用户选择，关闭分屏时不再覆盖。
    mutating func noteManualUserToggle() {
        didAutoPause = false
    }

    /// 关闭分屏或离开编辑器时调用；返回需要恢复写入 `isAIEnabled` 的值（nil 表示无需改动）。
    mutating func endSplit(currentAIEnabled: Bool) -> Bool? {
        guard didAutoPause else { return nil }
        didAutoPause = false
        return currentAIEnabled ? nil : true
    }
}

/// 窗口节流器（默认 350ms）：高频书写合并推送，每窗口最多触发一次且始终投递最新画布版本。
@MainActor
final class CanvasChangeThrottler<Payload: Sendable> {
    let interval: Duration
    private let deliver: @MainActor (Payload) -> Void
    private var pending: Payload?
    private var task: Task<Void, Never>?

    init(interval: Duration = .milliseconds(350), deliver: @escaping @MainActor (Payload) -> Void) {
        self.interval = interval
        self.deliver = deliver
    }

    func enqueue(_ payload: Payload) {
        pending = payload
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.interval)
            guard !Task.isCancelled else { return }
            self.flush()
        }
    }

    func flush() {
        task?.cancel()
        task = nil
        guard let payload = pending else { return }
        pending = nil
        deliver(payload)
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = nil
    }
}

/// The editor is presented over the current document. The notebook owns
/// its ID, storage, open editing session and final navigation.
@MainActor @Observable
final class CourseEditingSession: Identifiable {
    let id = UUID()
    let store: CoursewareStore
    let source: InkAuthoringDocument?
    let start: InkAuthoringStart
    let subject: UUID?
    let presentationMode: InkAuthoringPresentationMode
    private(set) var canvasProvider: (any InkAuthoringCanvasProvider)?
    private var editorID: UUID?
    private var returnedFromLibrary = false
    private(set) var currentSourceRevision: String?
    private(set) var currentAnnotationRevision: String?
    private var currentSourceDocument: InkAuthoringDocument?
    private(set) var lastSyncedItem: HTMLCoursewareItem?
    weak var controller: HTMLCoursewareWorkspaceController?
    private(set) var savedItem: HTMLCoursewareItem?
    @ObservationIgnored weak var presenter: CourseAuthoringPresenter?
    @ObservationIgnored fileprivate var editor: InkAuthoringViewController?
    @ObservationIgnored private var libraryAdapter: CoursewareLibraryAuthoringAdapter?
    @ObservationIgnored fileprivate var parkedConversation: InkRecentConversation?
    @ObservationIgnored fileprivate var targetProjectID: String?
    @ObservationIgnored fileprivate var targetChatID: String?
    @ObservationIgnored fileprivate var parked = false
    @ObservationIgnored fileprivate weak var pool: CourseAuthoringTasks?
    @ObservationIgnored var onSplitRequestExpand: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var onSplitClose: (@MainActor () -> Void)?
    @ObservationIgnored var onSplitFinish: (@MainActor () -> Void)?
    private var releasable = false
    private(set) var draftID: String?
    private(set) var taskTitle = ""
    private(set) var projectName = ""
    private(set) var running = 0

    var canvasNoteID: UUID? { canvasProvider?.canvasNoteID }
    var hostedEditor: InkAuthoringViewController? { editor }

    fileprivate func updateCanvasProvider(_ provider: (any InkAuthoringCanvasProvider)?) {
        guard let provider else { return }
        canvasProvider = provider
    }

    func notifyCanvasChanged(revision: String, pageIndex: Int, isBoard: Bool, strokeCount: Int) {
        editor?.notifyCanvasChanged(revision: revision, pageIndex: pageIndex, isBoard: isBoard, strokeCount: strokeCount)
    }

    func setSplitExpanded(_ expanded: Bool) {
        editor?.setSplitExpanded(expanded)
    }

    var isEditorFocused: Bool {
        editor?.viewIfLoaded?.ibHasFirstResponderInside ?? false
    }

    func endEditorEditingIfFocused() {
        guard let view = editor?.viewIfLoaded, view.ibHasFirstResponderInside else { return }
        view.endEditing(true)
    }

    fileprivate func invalidateEditorIfUnparked() {
        guard !parked else { return }
        editor?.invalidate()
        editor = nil
    }

    /// 统一创建或复用本会话持有的 `InkAuthoringViewController`，确保全屏与分屏切换零重建 `WKWebView`。
    fileprivate func ensureEditor(
        presenter: CourseAuthoringPresenter,
        mode: InkAuthoringPresentationMode
    ) -> (controller: InkAuthoringViewController, resuming: Bool) {
        CourseAuthoringVoiceInputService.installIfNeeded()
        self.presenter = presenter
        if let existing = editor {
            return (existing, true)
        }
        let adapter = libraryAdapter ?? CoursewareLibraryAuthoringAdapter(
            store: store,
            session: self,
            defaultSubjectID: subject
        )
        libraryAdapter = adapter
        let controller = InkAuthoringViewController(
            source: currentSourceDocument ?? source,
            start: start,
            storage: presenter.workspaceURL,
            fillsVerticalEdges: mode == .fullScreen && Device.isPad,
            presentationMode: mode,
            canvasProvider: canvasProvider,
            libraryProvider: adapter,
            onRequestExpand: { [weak self] expanded in
                self?.onSplitRequestExpand?(expanded)
            },
            onCloseSplit: { [weak self] in
                self?.onSplitClose?()
            },
            submit: { [weak self] output in
                guard let self else { throw CoursewareAuthoringError.changed }
                return try await self.storeResult(output)
            },
            previous: { [weak self] in try await self?.previous() },
            finish: { [weak self] in
                guard let self else { return }
                if self.presenter?.request === self {
                    self.presenter?.close(self)
                } else if let onSplitFinish = self.onSplitFinish {
                    onSplitFinish()
                } else {
                    self.presenter?.close(self)
                }
            }
        )
        controller.setTaskCallbacks(minimize: { [weak self] activity in
            guard let self, let owner = self.presenter else { throw CoursewareAuthoringError.changed }
            if owner.request === self {
                try owner.minimize(self, activity: activity)
            } else {
                guard self.savedItem == nil else { throw CoursewareAuthoringError.changed }
                self.editor?.viewIfLoaded?.endEditing(true)
                self.updateActivity(activity)
                owner.parkSplitSession(self)
                self.onSplitClose?()
            }
        }, activity: { [weak self] activity in
            self?.updateActivity(activity)
        })
        if let projectID = targetProjectID {
            controller.showProject(id: projectID, chatID: targetChatID)
        } else if let item = parkedConversation {
            controller.showConversation(item)
        }
        editor = controller
        return (controller, false)
    }

    fileprivate func updateActivity(_ activity: InkAuthoringActivity) {
        let item = activity.conversation
        draftID = item.id
        taskTitle = item.title
        projectName = item.name
        running = activity.count
        releasable = activity.resumable
        parkedConversation = item
        targetProjectID = nil
        targetChatID = nil
        if running == 0 { pool?.releaseSavedEditors(except: self) }
    }

    fileprivate func releaseIfSaved() {
        // Never discard pending input, attachments or a failed save. The
        // editor explicitly reports when the shelf can reopen a saved draft.
        guard parked, running == 0, releasable, parkedConversation != nil else { return }
        editor?.invalidate()
        editor = nil
    }

    isolated deinit {
        // The retained editor has no SwiftUI presentation to dismantle if
        // the actual iPad window is closed while its assistant is minimized.
        editor?.invalidate()
    }

    fileprivate func attach(_ owner: HTMLCoursewareWorkspaceController) throws {
        guard owner.item.id == source?.id, owner.store === store else { throw CoursewareAuthoringError.changed }
        // Preserve the original source and annotation revisions across a return.
        // A note edited while the assistant ran must still pass the write guard.
        controller = owner
        editorID = owner.authoringSessionID
        returnedFromLibrary = false
        owner.isEditingCoursewareSource = true
    }

    fileprivate func returnFromLibrary() {
        // A library resume has no annotation editor. The store will require
        // zero open editors AND the original source and annotation revisions.
        // No editor from the previously visited note may be used to publish.
        returnedFromLibrary = source != nil && (editorID != nil || returnedFromLibrary)
        controller = nil
        editorID = nil
    }

    init(store: CoursewareStore, start: InkAuthoringStart, subject: UUID? = nil,
         source: InkAuthoringDocument? = nil, controller: HTMLCoursewareWorkspaceController? = nil,
         annotationRevision: String? = nil,
         targetProjectID: String? = nil, targetChatID: String? = nil,
         canvasProvider: (any InkAuthoringCanvasProvider)? = nil,
         presentationMode: InkAuthoringPresentationMode = .fullScreen) {
        self.store = store
        self.start = start
        self.subject = subject
        self.source = source
        self.controller = controller
        self.editorID = controller?.authoringSessionID
        self.currentSourceRevision = source?.revision
        self.currentAnnotationRevision = annotationRevision
        self.currentSourceDocument = source
        self.targetProjectID = targetProjectID
        self.targetChatID = targetChatID
        self.draftID = targetProjectID
        self.canvasProvider = canvasProvider
        self.presentationMode = presentationMode
    }

    static func open(
        _ controller: HTMLCoursewareWorkspaceController,
        in store: CoursewareStore,
        canvasProvider: (any InkAuthoringCanvasProvider)? = nil
    ) async throws -> CourseEditingSession {
        let id = controller.item.id
        let editor = controller.authoringSessionID
        let page = try await controller.prepareForAuthoring()
        let file = try await store.authoringSource(for: id)
        try Task.checkCancellation()
        guard controller.item.id == id, controller.authoringSessionID == editor else { throw CoursewareAuthoringError.changed }
        let document = InkAuthoringDocument(
            id: id, name: file.item.title, html: file.html, revision: file.revision, page: page,
            hasInk: controller.authoringHasInk, entry: file.entryURL, directory: file.directoryURL,
            markedKeys: controller.authoringMarkedSceneKeys
        )
        return CourseEditingSession(store: store, start: .lesson, subject: file.item.subjectId,
                                    source: document, controller: controller, annotationRevision: file.annotationRevision,
                                    canvasProvider: canvasProvider)
    }

    private static func htmlRevisionDigest(_ html: String) -> String {
        SHA256.hash(data: Data(html.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    fileprivate func recordInPlaceSync(item: HTMLCoursewareItem, document: InkAuthoringDocument) {
        lastSyncedItem = item
        if source?.id == item.id {
            currentSourceRevision = document.revision
            currentSourceDocument = document
        }
    }

    func storeResult(_ output: InkAuthoringOutput) async throws -> UUID {
        guard savedItem == nil else { throw CoursewareAuthoringError("课件已保存，请返回笔记。") }
        if let bound = output.source {
            guard bound.id == source?.id, bound.revision == currentSourceRevision else {
                throw CoursewareAuthoringError.changed
            }
        }
        let item: HTMLCoursewareItem
        if output.replace {
            guard let source, output.source?.id == source.id,
                  let expectedRevision = currentSourceRevision else {
                throw CoursewareAuthoringError.changed
            }
            if let controller, let editorID, controller.item.id == source.id, controller.authoringSessionID == editorID {
                guard controller.saveBeforeLeaving() else {
                    throw CoursewareAuthoringError("当前笔迹尚未保存，请先返回笔记处理。改稿已保存在草稿中。")
                }
            } else if !returnedFromLibrary || editorID != nil {
                throw CoursewareAuthoringError.changed
            }
            item = try await store.applyAuthoredHTML(
                output.html,
                to: source.id,
                expectedRevision: expectedRevision,
                expectedAnnotationRevision: currentAnnotationRevision,
                editorSessionID: editorID,
                allowBackgroundAnnotationChanges: true
            )
            if output.keepOpen {
                let nextRevision = Self.htmlRevisionDigest(output.html)
                currentSourceRevision = nextRevision
                if let refreshed = try? await store.authoringSource(for: source.id),
                   refreshed.revision == nextRevision {
                    currentAnnotationRevision = refreshed.annotationRevision
                    currentSourceDocument = InkAuthoringDocument(
                        id: source.id,
                        name: refreshed.item.title,
                        html: output.html,
                        revision: nextRevision,
                        page: source.page,
                        hasInk: controller?.authoringHasInk ?? source.hasInk,
                        entry: refreshed.entryURL,
                        directory: refreshed.directoryURL,
                        markedKeys: controller?.authoringMarkedSceneKeys ?? []
                    )
                }
                lastSyncedItem = item
                if let controller, controller.item.id == source.id {
                    controller.reloadAuthoredCourse(item, page: source.page)
                }
                return item.id
            }
        } else {
            let origin = output.source.flatMap { store.item(id: $0.id) }
            let expectedRevision = output.source != nil ? (currentSourceRevision ?? output.source?.revision) : nil
            item = try await store.addAuthoredHTML(output.html, title: output.title,
                                                   subjectId: origin?.subjectId ?? subject, dividerId: origin?.dividerId,
                                                   copyingPackageFrom: output.source?.id, expectedRevision: expectedRevision)
        }
        savedItem = item
        return item.id
    }

    func previous() async throws -> String? {
        guard let source else { return nil }
        return try await store.previousAuthoredHTML(for: source.id)
    }
}

/// 将 `CoursewareStore` 适配为 `InkAuthoringLibraryProvider`，统一打通书架主入口、笔记内入口、暂存入口与分屏入口的
/// 「1 HTML = 1 项目文件夹」动态加载、原位覆写更新、显式另存新副本与暂存晋升书架能力。
@MainActor
final class CoursewareLibraryAuthoringAdapter: InkAuthoringLibraryProvider {
    let store: CoursewareStore
    weak var session: CourseEditingSession?
    let defaultSubjectID: UUID?

    init(store: CoursewareStore, session: CourseEditingSession?, defaultSubjectID: UUID?) {
        self.store = store
        self.session = session
        self.defaultSubjectID = defaultSubjectID
    }

    func listShelfHTMLCourses() -> [InkAuthoringShelfCourseSummary] {
        store.authoringShelfSummaries()
    }

    func trashedShelfHTMLCourseIDs() -> Set<UUID> {
        store.trashedHTMLCoursewareIDs()
    }

    func loadShelfHTMLDocument(notebookID: UUID) async throws -> InkAuthoringDocument {
        let file = try await store.authoringSource(for: notebookID)
        let activeController = session?.controller?.item.id == notebookID ? session?.controller : nil
        let hasInk = activeController?.authoringHasInk ?? store.hasAnnotations(for: notebookID)
        let markedKeys = activeController?.authoringMarkedSceneKeys ?? store.markedSceneKeysForAuthoring(for: notebookID)
        let page = activeController != nil ? session?.source?.page : nil
        return InkAuthoringDocument(
            id: notebookID,
            name: file.item.title,
            html: file.html,
            revision: file.revision,
            page: page,
            hasInk: hasInk,
            entry: file.entryURL,
            directory: file.directoryURL,
            markedKeys: markedKeys
        )
    }

    func overwriteShelfHTML(
        notebookID: UUID,
        html: String,
        expectedRevision: String?
    ) async throws -> InkAuthoringDocument {
        let activeController = session?.controller?.item.id == notebookID ? session?.controller : nil
        var activeSessionID: UUID?
        if let activeController {
            guard activeController.saveBeforeLeaving() else {
                throw CoursewareAuthoringError("当前笔迹尚未保存，请先返回笔记处理。改稿已保存在草稿中。")
            }
            activeSessionID = activeController.authoringSessionID
        }
        let updatedItem = try await store.applyAuthoredHTML(
            html,
            to: notebookID,
            expectedRevision: expectedRevision,
            expectedAnnotationRevision: nil,
            editorSessionID: activeSessionID,
            allowBackgroundAnnotationChanges: true
        )
        let refreshedDoc = try await loadShelfHTMLDocument(notebookID: notebookID)
        session?.recordInPlaceSync(item: updatedItem, document: refreshedDoc)
        if let activeController {
            activeController.reloadAuthoredCourse(updatedItem, page: session?.source?.page)
        }
        return refreshedDoc
    }

    func createShelfHTML(
        title: String,
        html: String,
        copyingPackageFrom sourceNotebookID: UUID?,
        subjectID: UUID?
    ) async throws -> InkAuthoringDocument {
        let expectedRevision: String?
        if let sourceNotebookID {
            expectedRevision = try await store.authoringSource(for: sourceNotebookID).revision
        } else {
            expectedRevision = nil
        }
        let origin = sourceNotebookID.flatMap { store.item(id: $0) }
        let targetSubjectID = subjectID ?? origin?.subjectId ?? defaultSubjectID
        let targetDividerID = subjectID == nil ? origin?.dividerId : nil
        let added = try await store.addAuthoredHTML(
            html,
            title: title,
            subjectId: targetSubjectID,
            dividerId: targetDividerID,
            copyingPackageFrom: sourceNotebookID,
            expectedRevision: expectedRevision
        )
        return try await loadShelfHTMLDocument(notebookID: added.id)
    }

    func loadPreviousShelfHTML(notebookID: UUID) async throws -> String? {
        try await store.previousAuthoredHTML(for: notebookID)
    }

    func importShelfPDF(title: String, data: Data, subjectID: UUID?) async throws -> UUID? {
        guard !data.isEmpty else {
            throw CoursewareAuthoringError("PDF 内容为空，无法放入书架。")
        }
        let cleanTitle = title
            .replacingOccurrences(of: #"\.pdf$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? "新建文档" : String(cleanTitle.prefix(90))
        let safeFileName = finalTitle
            .replacingOccurrences(of: #"[/\\:*?"<>|\r\n]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-authoring-pdf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent((safeFileName.isEmpty ? "文档" : safeFileName) + ".pdf")
        try data.write(to: fileURL, options: .atomic)
        let targetSubjectID = subjectID ?? defaultSubjectID
        let outcome = try await store.importLocalFile(
            at: fileURL,
            title: finalTitle,
            subjectId: targetSubjectID
        )
        switch outcome {
        case .nativePDFNotebook(let notebookID, _):
            return notebookID
        case .standalonePDFPackage(let package):
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            return nil
        case .htmlCourseware:
            return nil
        }
    }
}

/// Owned by the notebook window, so closing one note or opening another
/// never destroys a running editor or transfers it to a different iPad scene.
@MainActor @Observable
final class CourseAuthoringTasks {
    fileprivate(set) var parked: [CourseEditingSession] = []

    var hasRunningTask: Bool {
        parked.contains { $0.running > 0 }
    }

    func isRunning(projectID: String) -> Bool {
        parked.contains { $0.draftID == projectID && $0.running > 0 }
    }

    func preferredSessionToResume() -> CourseEditingSession? {
        parked.first(where: { $0.running > 0 }) ?? parked.first
    }

    func discardIfIdle(draftID: String) {
        for session in parked where session.draftID == draftID && session.running == 0 {
            session.editor?.invalidate()
            session.editor = nil
            session.pool = nil
            session.parked = false
        }
        parked.removeAll { $0.draftID == draftID && $0.running == 0 }
    }

    fileprivate func park(_ session: CourseEditingSession) {
        session.parked = true
        session.pool = self
        parked.removeAll { $0 === session }
        parked.insert(session, at: 0)
        releaseSavedEditors(except: session)
    }

    fileprivate func take(_ session: CourseEditingSession) {
        parked.removeAll { $0 === session }
        session.pool = nil
        session.parked = false
    }

    func releaseSavedEditors(except active: CourseEditingSession? = nil) {
        for item in parked where item !== active { item.releaseIfSaved() }
    }
}

@MainActor @Observable
final class CourseAuthoringPresenter {
    var request: CourseEditingSession?
    var preparing = false
    var error: String?
    let tasks: CourseAuthoringTasks
    private(set) var staged: [InkStagedCourseware] = []
    private(set) var isLoadingStaged = false
    private(set) var refresh = 0
    private var completed: CourseEditingSession?
    private var stagedRefreshGeneration = 0
    // A host-backed test can inject a private temporary workspace.
    let workspaceURL: URL?

    var hasRunningTask: Bool {
        tasks.hasRunningTask
    }

    func isRunning(stagedID: String) -> Bool {
        tasks.isRunning(projectID: stagedID)
    }

    init(workspaceURL: URL? = nil, tasks: CourseAuthoringTasks? = nil) {
        self.workspaceURL = workspaceURL
        self.tasks = tasks ?? CourseAuthoringTasks()
        CourseAuthoringVoiceInputService.installIfNeeded()
        CourseAuthoringMediaDecoderService.installIfNeeded()
    }

    func refreshStaged() async {
        stagedRefreshGeneration += 1
        let generation = stagedRefreshGeneration
        let expected = refresh
        guard request == nil else { return }
        if staged.isEmpty { isLoadingStaged = true }
        defer {
            if stagedRefreshGeneration == generation {
                isLoadingStaged = false
            }
        }
        guard let items = try? await InkAuthoringViewController.stagedCoursewares(storage: workspaceURL),
              !Task.isCancelled, request == nil, refresh == expected,
              stagedRefreshGeneration == generation else { return }
        staged = items
    }

    /// 书架「AI 制作课件」主入口：若有后台运行中或暂挂的 session 优先续接，否则以 `.resume` 打开上次对话。
    func openAuthoring(in store: CoursewareStore, subject: UUID?) {
        guard request == nil, completed == nil, !preparing else { return }
        if let parked = tasks.preferredSessionToResume() {
            resume(parked, fromLibrary: true)
            return
        }
        request = CourseEditingSession(store: store, start: .resume, subject: subject)
    }

    /// 从书架「AI 课件暂存」打开指定项目与对话，支持直接预览或继续编辑。
    func openStaged(_ item: InkStagedCourseware, in store: CoursewareStore, subject: UUID? = nil) {
        guard request == nil, completed == nil, !preparing else { return }
        if let parked = tasks.parked.first(where: { $0.draftID == item.id }) {
            resume(parked, fromLibrary: true)
            return
        }
        request = CourseEditingSession(
            store: store,
            start: .resume,
            subject: subject,
            targetProjectID: item.id,
            targetChatID: item.chatID
        )
    }

    func minimize(_ session: CourseEditingSession, activity: InkAuthoringActivity) throws {
        guard request === session, session.savedItem == nil else { throw CoursewareAuthoringError.changed }
        session.editor?.viewIfLoaded?.endEditing(true)
        session.updateActivity(activity)
        tasks.park(session)
        close(session)
    }

    func resume(_ session: CourseEditingSession, fromLibrary: Bool = true) {
        guard request == nil, completed == nil, tasks.parked.contains(where: { $0 === session }) else { return }
        if fromLibrary { session.returnFromLibrary() }
        tasks.take(session)
        request = session
    }

    func create(in store: CoursewareStore, subject: UUID?, start: InkAuthoringStart = .new) {
        guard request == nil, completed == nil, !preparing else { return }
        request = CourseEditingSession(store: store, start: start, subject: subject)
    }

    /// 将暂存课件提取为正式笔记并写入书架，同时标记原 `.inklab` 已关联（保留其历史对话）。
    @discardableResult
    func moveStagedToNotes(
        _ item: InkStagedCourseware,
        in store: CoursewareStore,
        subject: CoursewareSubject? = nil
    ) async throws -> HTMLCoursewareItem {
        guard !store.isCatalogSaveSuspended else {
            throw CoursewareAuthoringError("目录处于只读保护状态，请先恢复或备份重建目录后再放入笔记。")
        }
        guard !tasks.isRunning(projectID: item.id) else {
            throw CoursewareAuthoringError("该课件正在后台生成中，请先点击进入或等待完成后再放入笔记。")
        }
        tasks.discardIfIdle(draftID: item.id)
        let extracted = try await InkAuthoringViewController.extractStagedHTML(
            id: item.id,
            storage: workspaceURL
        )
        let extractedTitle = extracted.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = extractedTitle.isEmpty
            ? AIStagingFilter.displayTitle(for: item)
            : extractedTitle
        let added = try await store.addAuthoredHTML(
            extracted.html,
            title: resolvedTitle,
            subjectId: subject?.id,
            dividerId: subject?.dividerId
        )
        do {
            try await InkAuthoringViewController.markStagedAsLinked(
                id: item.id,
                notebookID: added.id,
                html: extracted.html,
                storage: workspaceURL
            )
        } catch {
            await refreshStaged()
            throw CoursewareAuthoringError("课件已保存到书架「\(added.title)」，但更新暂存状态失败：\(error.localizedDescription)")
        }
        staged.removeAll { $0.id == item.id }
        await refreshStaged()
        return added
    }

    /// 永久删除一条未入库的暂存课件草稿。
    func deleteStaged(_ item: InkStagedCourseware) async throws {
        guard !tasks.isRunning(projectID: item.id) else {
            throw CoursewareAuthoringError("该课件正在后台生成中，请先等待完成或停止后再删除。")
        }
        tasks.discardIfIdle(draftID: item.id)
        try await InkAuthoringViewController.deleteStagedCourseware(
            id: item.id,
            storage: workspaceURL
        )
        staged.removeAll { $0.id == item.id }
        await refreshStaged()
    }

    func edit(
        _ controller: HTMLCoursewareWorkspaceController,
        in store: CoursewareStore,
        canvasProvider: (any InkAuthoringCanvasProvider)? = nil
    ) {
        guard request == nil, !preparing else { return }
        guard controller.item.kind != .htmlLiveURL else {
            error = "请先在课件上方点「离线归档」，再编辑本地副本。原网页不会被修改。"
            return
        }
        preparing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { preparing = false }
            do {
                if let parked = tasks.parked.first(where: { $0.source?.id == controller.item.id && $0.store === store }) {
                    _ = try await controller.prepareForAuthoring()
                    parked.updateCanvasProvider(canvasProvider)
                    try parked.attach(controller)
                    resume(parked, fromLibrary: false)
                    return
                }
                let session = try await CourseEditingSession.open(controller, in: store, canvasProvider: canvasProvider)
                controller.isEditingCoursewareSource = true
                request = session
            }
            catch { self.error = error.localizedDescription }
        }
    }

    /// 为空白纸张或无限白板创建/续接嵌入式分屏 AI 开发工坊会话。
    func openOrResumeSplit(
        in store: CoursewareStore,
        subject: UUID? = nil,
        canvasProvider: any InkAuthoringCanvasProvider
    ) -> CourseEditingSession {
        if let parked = tasks.parked.first(where: { $0.canvasNoteID == canvasProvider.canvasNoteID && $0.store === store }) {
            parked.updateCanvasProvider(canvasProvider)
            tasks.take(parked)
            return parked
        }
        return CourseEditingSession(
            store: store,
            start: .resume,
            subject: subject,
            canvasProvider: canvasProvider,
            presentationMode: .embeddedSplit
        )
    }

    func parkSplitSession(_ session: CourseEditingSession) {
        session.editor?.viewIfLoaded?.endEditing(true)
        session.onSplitRequestExpand = nil
        session.onSplitClose = nil
        session.onSplitFinish = nil
        tasks.park(session)
    }

    /// 收起分屏会话：若后台仍有 AI 生成任务在跑则暂存到窗口任务池不中断；空闲则安全释放 WebKit。
    func closeSplitSession(_ session: CourseEditingSession) {
        session.editor?.viewIfLoaded?.endEditing(true)
        session.onSplitRequestExpand = nil
        session.onSplitClose = nil
        session.onSplitFinish = nil
        if session.running > 0 {
            tasks.park(session)
        } else {
            session.invalidateEditorIfUnparked()
        }
    }

    func close(_ session: CourseEditingSession) {
        guard request === session else { return }
        completed = session
        request = nil
    }

    func didDismiss(open: (HTMLCoursewareItem) -> Void) {
        completed?.controller?.isEditingCoursewareSource = false
        defer { completed = nil; refresh += 1 }
        guard let session = completed else { return }
        if let item = session.savedItem {
            if let controller = session.controller, controller.item.id == item.id {
                controller.reloadAuthoredCourse(item, page: session.source?.page)
            } else {
                open(item)
            }
        } else if let synced = session.lastSyncedItem,
                  let controller = session.controller,
                  controller.item.id == synced.id,
                  controller.webErrorMessage != nil {
            controller.reloadAuthoredCourse(synced, page: session.source?.page)
        }
    }
}

private extension UIView {
    var ibHasFirstResponderInside: Bool {
        if isFirstResponder { return true }
        for child in subviews {
            if child.ibHasFirstResponderInside { return true }
        }
        return false
    }
}

@MainActor
private protocol CourseEditorParentContainer: UIViewController {
    func detachHostedEditor()
}

/// 场景 A（Harness 课件工坊）与 `HarnessLiveVoiceBridge` 之间的轻量宿主适配器。
@MainActor
private final class CourseAuthoringVoiceBridgeAdapter: HarnessLiveVoiceDelegate {
    private weak var editor: InkAuthoringViewController?

    init(editor: InkAuthoringViewController) {
        self.editor = editor
    }

    func readVoiceState() async -> HarnessLiveVoiceState {
        guard let raw = await editor?.readVoiceState() else { return HarnessLiveVoiceState() }
        return HarnessLiveVoiceState(
            busy: (raw["busy"] as? Bool) ?? false,
            chatID: (raw["chatID"] as? String) ?? "",
            title: (raw["title"] as? String) ?? "",
            page: (raw["page"] as? NSNumber)?.intValue ?? 0,
            linked: (raw["linked"] as? Bool) ?? false
        )
    }

    func dispatchVoiceCommand(_ command: CoursewareLiveActionCommand) async -> String {
        guard let editor else {
            return #"{"ok":false,"error":"editor_unavailable"}"#
        }
        do {
            return try await editor.dispatchVoiceCommand(
                op: command.op.rawValue,
                page: command.page,
                instruction: command.instruction
            )
        } catch {
            return error.localizedDescription
        }
    }

    func capturePreviewSnapshot() async -> UIImage? {
        await editor?.capturePreviewSnapshotImage()
    }

    func currentSlideSummary() async -> String? {
        await editor?.readCurrentSlideSummary()
    }

    func performPreviewUIAction(_ command: UIInteractionCommand) async -> String {
        guard let editor else {
            return #"{"ok":false,"error":"editor_unavailable"}"#
        }
        return await editor.performPreviewUIAction(
            op: command.op.rawValue,
            nx: command.point?.x,
            ny: command.point?.y,
            endX: command.endPoint?.x,
            endY: command.endPoint?.y,
            direction: command.direction,
            amount: command.amount,
            targetLabel: command.target,
            page: command.page,
            value: command.value,
            delta: command.delta
        )
    }
}

/// Each presentation owns just a container. The session owns the actual
/// editor so a return to the shelf or split/fullscreen toggle never creates a second WKWebView or job.
final class CourseEditorContainer: UIViewController, CourseEditorParentContainer {
    let session: CourseEditingSession
    let editor: InkAuthoringViewController
    private var resuming: Bool
    private var chromeMetrics: WindowChromeMetrics
    private lazy var voiceAdapter = CourseAuthoringVoiceBridgeAdapter(editor: editor)

    init(session: CourseEditingSession, presenter: CourseAuthoringPresenter, chromeMetrics: WindowChromeMetrics = .zero) {
        self.session = session
        self.chromeMetrics = chromeMetrics
        session.onSplitRequestExpand = nil
        session.onSplitClose = nil
        session.onSplitFinish = nil
        let ensured = session.ensureEditor(presenter: presenter, mode: .fullScreen)
        editor = ensured.controller
        resuming = ensured.resuming
        super.init(nibName: nil, bundle: nil)
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var childForStatusBarHidden: UIViewController? { editor }
    override var childForHomeIndicatorAutoHidden: UIViewController? { editor }

    override func viewDidLoad() {
        super.viewDidLoad()
        CourseAuthoringVoiceInputService.installIfNeeded()
        CourseAuthoringMediaDecoderService.installIfNeeded()
        view.backgroundColor = .systemBackground
        if let previous = editor.parent as? any CourseEditorParentContainer, previous !== self {
            previous.detachHostedEditor()
        }
        addChild(editor)
        editor.view.frame = view.bounds
        editor.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(editor.view)
        editor.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        editor.updateWindowChromeInsets(top: chromeMetrics.topSafeInset, leading: chromeMetrics.leadingTrafficLightsInset)
        HarnessLiveVoiceBridge.shared.register(voiceAdapter)
        // The previous request can finish even during the cover animation.
        // Rebind before the user can tap Back again, without waiting for it.
        if resuming { resuming = false; editor.resumeEditor() }
    }

    func updateChromeMetrics(_ metrics: WindowChromeMetrics) {
        guard chromeMetrics != metrics else { return }
        chromeMetrics = metrics
        editor.updateWindowChromeInsets(top: metrics.topSafeInset, leading: metrics.leadingTrafficLightsInset)
    }

    fileprivate func detachHostedEditor() {
        HarnessLiveVoiceBridge.shared.unregister(voiceAdapter)
        guard editor.parent === self else { return }
        editor.willMove(toParent: nil)
        editor.view.removeFromSuperview()
        editor.removeFromParent()
    }

    func dismissEditor() {
        HarnessLiveVoiceBridge.shared.unregister(voiceAdapter)
        if let parent = editor.parent, parent !== self { return }
        detachHostedEditor()
        if !session.parked {
            editor.invalidate()
            session.editor = nil
        }
    }
}

/// 笔记右侧嵌入式分屏 AI 开发工坊容器：与 `CourseEditorContainer` 共享同一个 `InkAuthoringViewController` 实例，
/// 支持分屏（420–620pt）与一键全屏展开之间零重建 `WKWebView`、不中断正在运行的 AI 任务。
final class CourseSplitEditorContainer: UIViewController, CourseEditorParentContainer {
    let session: CourseEditingSession
    let editor: InkAuthoringViewController
    private var resuming: Bool
    private var isExpanded: Bool
    private var chromeMetrics: WindowChromeMetrics
    private lazy var voiceAdapter = CourseAuthoringVoiceBridgeAdapter(editor: editor)

    init(
        session: CourseEditingSession,
        presenter: CourseAuthoringPresenter,
        isExpanded: Bool,
        chromeMetrics: WindowChromeMetrics = .zero,
        onRequestExpand: (@MainActor (Bool) -> Void)? = nil,
        onCloseSplit: (@MainActor () -> Void)? = nil,
        onFinish: (@MainActor () -> Void)? = nil
    ) {
        self.session = session
        self.isExpanded = isExpanded
        self.chromeMetrics = chromeMetrics
        session.onSplitRequestExpand = onRequestExpand
        session.onSplitClose = onCloseSplit
        session.onSplitFinish = onFinish
        let ensured = session.ensureEditor(presenter: presenter, mode: .embeddedSplit)
        editor = ensured.controller
        resuming = ensured.resuming
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        CourseAuthoringVoiceInputService.installIfNeeded()
        CourseAuthoringMediaDecoderService.installIfNeeded()
        view.backgroundColor = .systemBackground
        if let previous = editor.parent as? any CourseEditorParentContainer, previous !== self {
            previous.detachHostedEditor()
        }
        addChild(editor)
        editor.view.frame = view.bounds
        editor.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(editor.view)
        editor.didMove(toParent: self)
        editor.setSplitExpanded(isExpanded)
        editor.updateWindowChromeInsets(top: chromeMetrics.topSafeInset, leading: chromeMetrics.leadingTrafficLightsInset)
        HarnessLiveVoiceBridge.shared.register(voiceAdapter)
        if resuming {
            resuming = false
            editor.resumeEditor()
        }
    }

    func update(
        isExpanded: Bool,
        chromeMetrics: WindowChromeMetrics = .zero,
        onRequestExpand: (@MainActor (Bool) -> Void)?,
        onCloseSplit: (@MainActor () -> Void)?,
        onFinish: (@MainActor () -> Void)?
    ) {
        session.onSplitRequestExpand = onRequestExpand
        session.onSplitClose = onCloseSplit
        session.onSplitFinish = onFinish
        if self.chromeMetrics != chromeMetrics {
            self.chromeMetrics = chromeMetrics
            editor.updateWindowChromeInsets(top: chromeMetrics.topSafeInset, leading: chromeMetrics.leadingTrafficLightsInset)
        }
        guard self.isExpanded != isExpanded else { return }
        self.isExpanded = isExpanded
        editor.setSplitExpanded(isExpanded)
    }

    fileprivate func detachHostedEditor() {
        HarnessLiveVoiceBridge.shared.unregister(voiceAdapter)
        guard editor.parent === self else { return }
        editor.willMove(toParent: nil)
        editor.view.removeFromSuperview()
        editor.removeFromParent()
    }

    func dismissEditor() {
        HarnessLiveVoiceBridge.shared.unregister(voiceAdapter)
        if let parent = editor.parent, parent !== self { return }
        detachHostedEditor()
        if !session.parked {
            editor.invalidate()
            session.editor = nil
        }
    }
}

private struct CourseSplitEditorRepresentable: UIViewControllerRepresentable {
    let session: CourseEditingSession
    let presenter: CourseAuthoringPresenter
    let isExpanded: Bool
    let chromeMetrics: WindowChromeMetrics
    let onRequestExpand: @MainActor (Bool) -> Void
    let onCloseSplit: @MainActor () -> Void
    let onFinish: @MainActor () -> Void

    func makeUIViewController(context: Context) -> CourseSplitEditorContainer {
        CourseSplitEditorContainer(
            session: session,
            presenter: presenter,
            isExpanded: isExpanded,
            chromeMetrics: chromeMetrics,
            onRequestExpand: onRequestExpand,
            onCloseSplit: onCloseSplit,
            onFinish: onFinish
        )
    }

    func updateUIViewController(_ controller: CourseSplitEditorContainer, context: Context) {
        controller.update(
            isExpanded: isExpanded,
            chromeMetrics: chromeMetrics,
            onRequestExpand: onRequestExpand,
            onCloseSplit: onCloseSplit,
            onFinish: onFinish
        )
    }

    static func dismantleUIViewController(_ controller: CourseSplitEditorContainer, coordinator: ()) {
        controller.dismissEditor()
    }
}

/// 面向 Harness 对话输入框的原生神经网络语音转文字服务：
/// 直接复用软件既有端侧识别链路（`RealtimeAudioEngine` + `SherpaSenseVoiceEngine.shared` SenseVoice-Small int8 + Silero VAD），
/// 未下载本地模型时自动回退端侧 `SFSpeechRecognizer`，支持点击开始流式转写、再次点击定稿停止及随时取消。
@MainActor
final class CourseAuthoringVoiceInputService: InkAuthoringVoiceInputProvider {
    static let shared = CourseAuthoringVoiceInputService()

    static func installIfNeeded() {
        InkAuthoringViewController.sharedVoiceInputProvider = shared
    }

    private let engine = RealtimeAudioEngine()
    private var isRecording = false
    private var activeEngineKind = "unavailable"
    private var committedSegments: [String] = []
    private var currentPartial = ""
    private var latestLevel: Double = 0
    private var lastLevelEmitTime: TimeInterval = 0
    private var updateHandler: (@MainActor @Sendable (InkAuthoringVoiceInputEvent) -> Void)?
    private var stopFlushContinuation: CheckedContinuation<Void, Never>?
    private var sessionToken: UInt64 = 0

    private init() {}

    private var combinedTranscript: String {
        let joined = committedSegments.joined()
        if currentPartial.isEmpty { return joined }
        if joined.isEmpty { return currentPartial }
        let needsSpace = joined.last?.isASCII == true && currentPartial.first?.isASCII == true
            && (joined.last?.isLetter == true || joined.last?.isNumber == true)
            && (currentPartial.first?.isLetter == true || currentPartial.first?.isNumber == true)
        return needsSpace ? "\(joined) \(currentPartial)" : "\(joined)\(currentPartial)"
    }

    private func resolveAvailableEngineKind() async -> String {
        let localVoice = UnifiedAIServiceStore.shared.bindings.localVoice
        if localVoice.preferLocalSenseVoiceASR, await SherpaSenseVoiceEngine.shared.isAvailable {
            return "sensevoice"
        }
        if !localVoice.preferLocalSenseVoiceASR || localVoice.fallbackToSystemVoiceWhenModelMissing {
            if SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))?.isAvailable == true
                || SFSpeechRecognizer()?.isAvailable == true {
                return "system"
            }
        }
        return "unavailable"
    }

    func voiceInputStatus() async -> InkAuthoringVoiceInputEvent {
        let kind = isRecording ? activeEngineKind : await resolveAvailableEngineKind()
        return InkAuthoringVoiceInputEvent(
            recording: isRecording,
            text: combinedTranscript,
            isFinal: !isRecording && !combinedTranscript.isEmpty,
            level: isRecording ? latestLevel : 0,
            engine: kind
        )
    }

    func startVoiceInput(
        locale: String,
        onUpdate: @escaping @MainActor @Sendable (InkAuthoringVoiceInputEvent) -> Void
    ) async throws -> InkAuthoringVoiceInputEvent {
        cancelVoiceInput()

        sessionToken &+= 1
        let expectedToken = sessionToken
        updateHandler = onUpdate
        committedSegments.removeAll(keepingCapacity: true)
        currentPartial = ""
        latestLevel = 0
        lastLevelEmitTime = 0

        let trimmedLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        engine.preferredSpeechLocale = trimmedLocale.isEmpty ? "zh-CN" : trimmedLocale
        engine.extraContextualStrings = [
            "HTML", "CSS", "JavaScript", "SVG", "Canvas", "KaTeX", "Markdown",
            "课件", "交互", "公式", "函数", "几何", "画布", "代码"
        ]
        engine.onMicLevelChanged = { [weak self] level in
            guard let self, self.sessionToken == expectedToken, self.isRecording else { return }
            let clamped = min(1.0, max(0.0, level))
            self.latestLevel = clamped
            let now = CACurrentMediaTime()
            guard now - self.lastLevelEmitTime >= 0.065 else { return }
            self.lastLevelEmitTime = now
            self.updateHandler?(InkAuthoringVoiceInputEvent(
                recording: true,
                text: self.combinedTranscript,
                isFinal: false,
                level: clamped,
                engine: self.activeEngineKind
            ))
        }
        engine.onFallbackTranscript = { [weak self] text, isFinal in
            guard let self, self.sessionToken == expectedToken else { return }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isFinal {
                if !cleaned.isEmpty {
                    self.committedSegments.append(cleaned)
                }
                self.currentPartial = ""
                if let cont = self.stopFlushContinuation {
                    self.stopFlushContinuation = nil
                    cont.resume()
                    return
                }
            } else {
                self.currentPartial = cleaned
            }
            guard self.isRecording else { return }
            self.updateHandler?(InkAuthoringVoiceInputEvent(
                recording: true,
                text: self.combinedTranscript,
                isFinal: false,
                level: self.latestLevel,
                engine: self.activeEngineKind
            ))
        }
        engine.onRecognitionError = { [weak self] message in
            guard let self, self.sessionToken == expectedToken, self.isRecording else { return }
            self.finishWithExternalStop(error: message)
        }
        engine.onAudioInterrupted = { [weak self] reason in
            guard let self, self.sessionToken == expectedToken, self.isRecording else { return }
            self.finishWithExternalStop(error: reason)
        }
        engine.onGiveWayToRecording = { [weak self] reason in
            guard let self, self.sessionToken == expectedToken, self.isRecording else { return }
            self.finishWithExternalStop(error: reason)
        }

        do {
            try await engine.start(
                inputSampleRate: 16_000,
                outputSampleRate: 24_000,
                enableBargeIn: false,
                useFallbackSpeechRecognition: true
            )
        } catch {
            clearEngineCallbacks()
            updateHandler = nil
            isRecording = false
            activeEngineKind = "unavailable"
            throw error
        }

        guard sessionToken == expectedToken else {
            engine.stop()
            clearEngineCallbacks()
            return InkAuthoringVoiceInputEvent(recording: false, text: "", isFinal: false, level: 0, engine: "unavailable")
        }

        isRecording = true
        activeEngineKind = engine.isUsingLocalSenseVoiceASR ? "sensevoice" : "system"
        return InkAuthoringVoiceInputEvent(
            recording: true,
            text: "",
            isFinal: false,
            level: 0,
            engine: activeEngineKind
        )
    }

    func stopVoiceInput() async -> InkAuthoringVoiceInputEvent {
        guard isRecording else {
            return await voiceInputStatus()
        }
        let expectedToken = sessionToken
        let kind = activeEngineKind
        isRecording = false
        engine.setMuted(true, flushPendingSpeech: true)

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, self.sessionToken == expectedToken, let cont = self.stopFlushContinuation else { return }
            self.stopFlushContinuation = nil
            cont.resume()
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            guard self.sessionToken == expectedToken else {
                cont.resume()
                return
            }
            self.stopFlushContinuation = cont
        }
        timeoutTask.cancel()

        let finalText = combinedTranscript
        engine.stop()
        clearEngineCallbacks()
        committedSegments.removeAll(keepingCapacity: true)
        currentPartial = ""
        latestLevel = 0
        updateHandler = nil
        return InkAuthoringVoiceInputEvent(
            recording: false,
            text: finalText,
            isFinal: true,
            level: 0,
            engine: kind
        )
    }

    func cancelVoiceInput() {
        sessionToken &+= 1
        isRecording = false
        if let cont = stopFlushContinuation {
            stopFlushContinuation = nil
            cont.resume()
        }
        engine.stop()
        clearEngineCallbacks()
        committedSegments.removeAll(keepingCapacity: true)
        currentPartial = ""
        latestLevel = 0
        updateHandler = nil
    }

    private func finishWithExternalStop(error: String) {
        let finalText = combinedTranscript
        let kind = activeEngineKind
        let handler = updateHandler
        cancelVoiceInput()
        handler?(InkAuthoringVoiceInputEvent(
            recording: false,
            text: finalText,
            isFinal: !finalText.isEmpty,
            level: 0,
            engine: kind,
            error: error
        ))
    }

    private func clearEngineCallbacks() {
        engine.onMicLevelChanged = nil
        engine.onFallbackTranscript = nil
        engine.onRecognitionError = nil
        engine.onAudioInterrupted = nil
        engine.onGiveWayToRecording = nil
    }
}

/// 面向 Harness `decodeFile` 的原生音视频离线转写服务：
/// 优先调用软件内置 `SherpaSenseVoiceEngine.shared`（SenseVoice-Small int8 + Silero VAD），
/// 未下载本地模型时自动回退系统 `SFSpeechRecognizer`，供工程内音频与视频音轨解码复用。
@MainActor
final class CourseAuthoringMediaDecoderService: InkAuthoringMediaDecoderProvider {
    static let shared = CourseAuthoringMediaDecoderService()

    static func installIfNeeded() {
        InkAuthoringViewController.sharedMediaDecoderProvider = shared
    }

    private init() {}

    func transcribeAudioFile(at url: URL, locale: String) async throws -> InkAuthoringAudioTranscriptionResult {
        let localVoice = UnifiedAIServiceStore.shared.bindings.localVoice
        if localVoice.preferLocalSenseVoiceASR, await SherpaSenseVoiceEngine.shared.isAvailable {
            let result = try await SherpaSenseVoiceEngine.shared.transcribeAudioFile(
                at: url,
                language: .auto,
                contextHints: ["HTML", "CSS", "JavaScript", "SVG", "KaTeX", "课件", "公式", "函数", "几何"]
            )
            return InkAuthoringAudioTranscriptionResult(
                transcript: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                engine: "sensevoice",
                durationSec: result.audioDurationSeconds
            )
        }
        let targetLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "zh-CN" : locale
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: targetLocale)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            return InkAuthoringAudioTranscriptionResult(
                transcript: "",
                engine: "unavailable",
                durationSec: nil,
                error: "端侧语音识别模型未下载且系统语音识别暂不可用。"
            )
        }
        return await withCheckedContinuation { continuation in
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.shouldReportPartialResults = false
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: InkAuthoringAudioTranscriptionResult(
                        transcript: result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines),
                        engine: "system-speech",
                        durationSec: nil
                    ))
                } else if let error {
                    resumed = true
                    continuation.resume(returning: InkAuthoringAudioTranscriptionResult(
                        transcript: "",
                        engine: "system-speech",
                        durationSec: nil,
                        error: error.localizedDescription
                    ))
                }
            }
        }
    }
}

/// 嵌入式分屏 AI 开发工坊 SwiftUI 宿主（内置 `.ignoresSafeArea(.keyboard)` 避免与 `LabHost.KeyboardOverlap` 双重扣减键盘高度）。
struct CourseSplitEditorHost: View {
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics

    let session: CourseEditingSession
    let presenter: CourseAuthoringPresenter
    let isExpanded: Bool
    let onRequestExpand: @MainActor (Bool) -> Void
    let onCloseSplit: @MainActor () -> Void
    var onFinish: (@MainActor () -> Void)? = nil

    var body: some View {
        CourseSplitEditorRepresentable(
            session: session,
            presenter: presenter,
            isExpanded: isExpanded,
            chromeMetrics: windowChromeMetrics,
            onRequestExpand: onRequestExpand,
            onCloseSplit: onCloseSplit,
            onFinish: onFinish ?? onCloseSplit
        )
        // LabHost 内部自行测量键盘重叠并抬升输入区，宿主必须忽略键盘安全区防止双重扣减；
        // iPad 下同时忽略垂直容器安全区防止分屏底白。
        .ignoresSafeArea(.container, edges: Device.isPad ? .vertical : [])
        .ignoresSafeArea(.keyboard)
        .onAppear {
            CourseAuthoringVoiceInputService.installIfNeeded()
            CourseAuthoringMediaDecoderService.installIfNeeded()
        }
        .onDisappear {
            CourseAuthoringVoiceInputService.shared.cancelVoiceInput()
        }
    }
}

private struct CourseEditorHost: UIViewControllerRepresentable {
    let session: CourseEditingSession
    let presenter: CourseAuthoringPresenter
    let chromeMetrics: WindowChromeMetrics
    func makeUIViewController(context: Context) -> CourseEditorContainer {
        CourseEditorContainer(session: session, presenter: presenter, chromeMetrics: chromeMetrics)
    }
    func updateUIViewController(_ controller: CourseEditorContainer, context: Context) {
        controller.updateChromeMetrics(chromeMetrics)
    }
    static func dismantleUIViewController(_ controller: CourseEditorContainer, coordinator: ()) {
        controller.dismissEditor()
    }
}

private struct CourseAuthoringCoverContent: View {
    @Environment(\.windowChromeMetrics) private var windowChromeMetrics
    let session: CourseEditingSession
    let presenter: CourseAuthoringPresenter

    var body: some View {
        CourseEditorHost(session: session, presenter: presenter, chromeMetrics: windowChromeMetrics)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .ignoresSafeArea(.container, edges: Device.isPad ? .vertical : [])
            .statusBarHidden(Device.isPad)
            .persistentSystemOverlays(Device.isPad ? .hidden : .automatic)
            .ignoresSafeArea(.keyboard)
            .interactiveDismissDisabled()
            .onAppear {
                CourseAuthoringVoiceInputService.installIfNeeded()
            }
            .onDisappear {
                CourseAuthoringVoiceInputService.shared.cancelVoiceInput()
            }
    }
}

extension View {
    func courseAuthoring(_ presenter: CourseAuthoringPresenter,
                         open: @escaping (HTMLCoursewareItem) -> Void) -> some View {
        @Bindable var route = presenter
        return fullScreenCover(item: $route.request, onDismiss: { presenter.didDismiss(open: open) }) { session in
            CourseAuthoringCoverContent(session: session, presenter: presenter)
                .inkBridgeFullScreen()
        }
        .alert("无法打开课件编辑器", isPresented: Binding(
            get: { presenter.error != nil },
            set: { if !$0 { presenter.error = nil } }
        )) { Button("知道了", role: .cancel) {} } message: { Text(presenter.error ?? "") }
    }
}

struct CourseAuthoringAction: Equatable, Sendable {
    let owner: ObjectIdentifier
    let title: String
    let isActive: Bool
    let perform: @MainActor @Sendable () -> Void

    init(
        owner: ObjectIdentifier,
        title: String = "AI 改课件",
        isActive: Bool = false,
        perform: @escaping @MainActor @Sendable () -> Void
    ) {
        self.owner = owner
        self.title = title
        self.isActive = isActive
        self.perform = perform
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.title == rhs.title && lhs.isActive == rhs.isActive
    }
}

extension EnvironmentValues {
    @Entry var openCourseAuthoring: CourseAuthoringAction?
}

struct IBCourseAuthoringButton: View {
    @Environment(\.openCourseAuthoring) private var open
    var size: CGFloat = 34
    var menu = false
    var onGlass = false

    var body: some View {
        if let action = open {
            if menu {
                Button(action: action.perform) {
                    Label(action.title, systemImage: "chevron.left.forwardslash.chevron.right")
                }
            } else {
                Button(action: action.perform) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: onGlass ? 17 : 15, weight: .semibold))
                        .foregroundStyle(action.isActive ? IBColor.accent : (onGlass ? Color(uiColor: .label) : IBColor.accent))
                        .frame(width: size, height: size)
                        .background {
                            if action.isActive {
                                Circle().fill(IBColor.accentSoft)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .ibPencilHover(shape: Circle(), prominent: true, toolName: action.title)
                .help(action.title)
                .accessibilityLabel(action.title)
                .accessibilityAddTraits(action.isActive ? .isSelected : [])
                .transformAnchorPreference(key: IBToolbarButtonAnchorsKey.self, value: .bounds) { $0["quick-authoring"] = $1 }
            }
        }
    }
}
