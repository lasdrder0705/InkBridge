import Foundation
import CryptoKit

/// The notebook host is the only writer of the real shelf. The editor can
/// supply HTML but cannot select an arbitrary file, path, or target notebook.
public struct InkAuthoringDocument: Sendable {
    public let id: UUID
    public let name: String
    public let html: String
    public let revision: String
    public let page: Int?
    public let hasInk: Bool
    let markedKeys: [String]
    let entry: URL
    let directory: URL

    public init(id: UUID, name: String, html: String, revision: String, page: Int?,
                hasInk: Bool, entry: URL, directory: URL, markedKeys: [String] = []) {
        self.id = id
        self.name = name
        self.html = html
        self.revision = revision
        self.page = page
        self.hasInk = hasInk
        self.markedKeys = markedKeys
        self.entry = entry
        self.directory = directory
    }
}

public struct InkAuthoringOutput: Sendable {
    public let title: String
    public let html: String
    /// nil when creating a new notebook from a draft or example.
    public let source: InkAuthoringDocument?
    public let replace: Bool
    public let keepOpen: Bool

    public init(title: String, html: String, source: InkAuthoringDocument?, replace: Bool, keepOpen: Bool = false) {
        self.title = title
        self.html = html
        self.source = source
        self.replace = replace
        self.keepOpen = keepOpen
    }
}

public enum InkAuthoringStart: String, Sendable {
    case new, drafts, lesson, resume
}

public struct InkAuthoringActivity: Sendable {
    public let conversation: InkRecentConversation
    public let count: Int
    public let resumable: Bool
}

@MainActor
final class NotebookLink {
    typealias Submit = @MainActor (InkAuthoringOutput) async throws -> UUID
    typealias Revert = @MainActor () async throws -> String?
    let library: LabLibrary
    let sessionID: UUID
    private(set) var source: InkAuthoringDocument?
    private(set) var activeDocument: InkAuthoringDocument?
    let libraryProvider: (any InkAuthoringLibraryProvider)?
    let start: InkAuthoringStart
    let presentationMode: InkAuthoringPresentationMode
    weak var canvasProvider: (any InkAuthoringCanvasProvider)?
    var onRequestExpand: (@MainActor (Bool) -> Void)?
    var onCloseSplit: (@MainActor () -> Void)?
    let connection: WorkshopConnection
    let submit: Submit
    let previous: Revert
    let finish: @MainActor () -> Void

    private var boundID: String?
    private var activeID: String?
    private var available = Set<String>()
    private struct DraftBinding {
        let notebook:String?
        let revision:String?
        let canvasNoteID:String?
    }
    private var selected = [String:DraftBinding]()
    private var sameNotebook = Set<String>()
    private var boundNotebookByProjectID = [String: UUID]()
    private var loadedDocumentsByNotebookID = [UUID: InkAuthoringDocument]()
    private(set) var submitted = false
    private var submitting = false
    private(set) var finished = false
    var onReady: (@MainActor () -> Void)?
    var onFailure: (@MainActor (String) -> Void)?
    var onReload: (@MainActor () -> Void)?
    // Minimize keeps this link and the draft reservations alive. Only leave()
    // ends the editing session and releases them for other windows.
    var onMinimize: (@MainActor (InkAuthoringActivity) throws -> Void)?
    var onActivity: (@MainActor (InkAuthoringActivity) -> Void)?
    private var parked: InkAuthoringActivity?
    var restoreOnStart: InkRecentConversation?
    var restoreProjectOnStart: (id: String, chatID: String?)?

    var currentPreviewDocument: InkAuthoringDocument? {
        activeDocument ?? source
    }

    init(library: LabLibrary, source: InkAuthoringDocument?, start: InkAuthoringStart,
         presentationMode: InkAuthoringPresentationMode = .fullScreen,
         canvasProvider: (any InkAuthoringCanvasProvider)? = nil,
         libraryProvider: (any InkAuthoringLibraryProvider)? = nil,
         onRequestExpand: (@MainActor (Bool) -> Void)? = nil,
         onCloseSplit: (@MainActor () -> Void)? = nil,
         connection: WorkshopConnection, submit: @escaping Submit, previous: @escaping Revert,
         finish: @escaping @MainActor () -> Void) {
        self.library = library
        self.sessionID = library.newSession()
        self.source = source
        self.activeDocument = source
        self.libraryProvider = libraryProvider
        self.start = start
        self.presentationMode = presentationMode
        self.canvasProvider = canvasProvider
        self.onRequestExpand = onRequestExpand
        self.onCloseSplit = onCloseSplit
        self.connection = connection
        self.submit = submit
        self.previous = previous
        self.finish = finish
        if let source {
            loadedDocumentsByNotebookID[source.id] = source
        }
    }

    deinit { library.endSession(sessionID) }

    private func noteDictionary(
        projectID: String,
        document: InkAuthoringDocument,
        resume: Bool,
        externalChange: Bool
    ) -> [String: Any] {
        [
            "id": projectID,
            "notebookID": document.id.uuidString.lowercased(),
            "revision": document.revision,
            "name": document.name,
            "html": document.html,
            "page": document.page ?? 0,
            "hasInk": document.hasInk,
            "markedKeys": document.markedKeys,
            "resume": resume,
            "externalChange": externalChange,
            "separateWindow": false
        ]
    }

    private var projectScopeNotebook: String? {
        libraryProvider != nil ? nil : source?.id.uuidString.lowercased()
    }

    func initial() async throws -> [String:Any] {
        guard !finished, !submitted, !submitting else { throw LabError("本次课件编辑已结束。") }
        _ = try? await library.consolidateDuplicatesIfNeeded(session: sessionID)
        let visibleRecords = try await projects()
        var result: [String:Any] = [
            "mode": start.rawValue,
            "presentationMode": presentationMode.rawValue,
            "splitPane": presentationMode == .embeddedSplit,
            "hasUnifiedModelProvider": connection.hasUnifiedProvider,
            "hasLibraryFolders": libraryProvider != nil,
            "openedFromNote": source != nil
        ]
        if let canvasProvider {
            result["canvas"] = [
                "noteID": canvasProvider.canvasNoteID.uuidString.lowercased(),
                "title": canvasProvider.canvasNoteTitle,
                "kind": canvasProvider.canvasKind
            ] as [String: Any]
        }
        if onMinimize != nil {result["canMinimize"]=true}
        if let target=parked?.conversation, available.contains(target.id), selected[target.id] != nil {
            result["restoreID"]=target.id
            result["restoreChatID"]=target.chatID
        } else if let target=restoreProjectOnStart, activeID == nil {
            guard available.contains(target.id) else {
                throw LabError("这份课件已被移除或正在其他窗口编辑。请返回书架刷新。")
            }
            if let source {
                let owner=source.id.uuidString.lowercased()
                let record=try await library.reserve(target.id,session:sessionID,notebook:projectScopeNotebook,existing:true)
                guard record?.notebook==owner else {
                    throw LabError("原课件已更新，请从最新版本重新打开。")
                }
                boundID=target.id
            }
            result["restoreID"]=target.id
            if let chatID=target.chatID, !chatID.isEmpty, chatID.utf8.count <= 160 {
                result["restoreChatID"]=chatID
            }
            restoreProjectOnStart=nil
        } else if let recent=restoreOnStart,activeID == nil {
            guard available.contains(recent.id), recent.boundSource == source?.id else {
                throw LabError("这条对话已被移除、与原稿不符或正在其他窗口编辑。请返回书架刷新。")
            }
            if let source {
                let owner=source.id.uuidString.lowercased()
                let record=try await library.reserve(recent.id,session:sessionID,notebook:projectScopeNotebook,existing:true)
                guard record?.notebook==owner else {
                    throw LabError("原课件已更新，请从最新版本重新打开。")
                }
                boundID=recent.id
            }
            result["restoreID"]=recent.id
            result["restoreChatID"]=recent.chatID
            restoreOnStart=nil
        } else if let activeID, available.contains(activeID) {
            result["restoreID"] = activeID
        } else if source == nil, start == .resume,
                  let target = try await library.resumeTarget(
                    for: sessionID,
                    notebook: nil,
                    canvasNoteID: canvasProvider?.canvasNoteID.uuidString.lowercased()
                  ),
                  available.contains(target.id) {
            result["restoreID"] = target.id
            if let chatID = target.chatID { result["restoreChatID"] = chatID }
            result["autoResume"] = true
        }
        self.activeID = nil
        connection.restoreIfNeeded()
        if let fields=connection.fields { result["config"] = fields }
        if let critic=connection.criticFields { result["criticConfig"] = critic }
        if connection.hasUnifiedProvider { result["unifiedProfiles"] = connection.listUnifiedProfiles() }
        if let warning=connection.warning { result["connectionWarning"] = warning }
        if libraryProvider != nil {
            result["workspaceFolders"] = try await workspaceFolders()
        }
        if let source {
            let opened: LabLibrary.OpenedFolderProject
            if let boundID {
                let storedRev = visibleRecords.first(where: { $0.id == boundID })?.revision
                opened = LabLibrary.OpenedFolderProject(
                    id: boundID,
                    exists: available.contains(boundID),
                    externalChange: storedRev != nil && storedRev != source.revision,
                    storedRevision: storedRev
                )
            } else {
                opened = try await library.openOrCreateProject(
                    forNotebook: source.id.uuidString.lowercased(),
                    currentRevision: source.revision,
                    session: sessionID
                )
            }
            let id = opened.id
            boundID = id
            activeDocument = source
            loadedDocumentsByNotebookID[source.id] = source
            boundNotebookByProjectID[id] = source.id
            if opened.exists { available.insert(id); sameNotebook.insert(id) }
            result["note"] = noteDictionary(
                projectID: id,
                document: source,
                resume: opened.exists,
                externalChange: opened.externalChange
            )
        } else if let restoreID = result["restoreID"] as? String,
                  let provider = libraryProvider,
                  let record = visibleRecords.first(where: { $0.id == restoreID }),
                  let nbStr = record.notebook,
                  let nbUUID = UUID(uuidString: nbStr),
                  let doc = try? await provider.loadShelfHTMLDocument(notebookID: nbUUID) {
            boundID = restoreID
            activeDocument = doc
            loadedDocumentsByNotebookID[nbUUID] = doc
            boundNotebookByProjectID[restoreID] = nbUUID
            sameNotebook.insert(restoreID)
            result["activeFolderNote"] = noteDictionary(
                projectID: restoreID,
                document: doc,
                resume: true,
                externalChange: record.revision != doc.revision
            )
        }
        return result
    }

    func projects() async throws -> [LabRecord] {
        let records = try await library.projects(for: sessionID, notebook: projectScopeNotebook)
        available = Set(records.map(\.id))
        let owner = source?.id.uuidString.lowercased()
        sameNotebook = Set(records.filter { owner != nil && $0.notebook?.lowercased() == owner }.map(\.id))
        for record in records {
            if let nb = record.notebook, let uuid = UUID(uuidString: nb) {
                boundNotebookByProjectID[record.id] = uuid
            }
        }
        return records
    }

    func workspaceFolders() async throws -> [String: Any] {
        _ = try await projects()
        let courses = libraryProvider?.listShelfHTMLCourses() ?? []
        let trashed = Set((libraryProvider?.trashedShelfHTMLCourseIDs() ?? []).map { $0.uuidString.lowercased() })
        let payload = try await library.workspaceFolders(
            shelfCourses: courses,
            trashedNotebookIDs: trashed,
            includeOrphans: libraryProvider != nil,
            session: sessionID
        )
        for key in ["htmlFolders", "stagingFolders"] {
            if let rows = payload[key] as? [[String: Any]] {
                for row in rows {
                    if let pid = row["projectID"] as? String,
                       row["lockedByOtherWindow"] as? Bool != true {
                        available.insert(pid)
                    }
                    if let pid = row["projectID"] as? String,
                       let nb = row["notebookID"] as? String,
                       let uuid = UUID(uuidString: nb) {
                        boundNotebookByProjectID[pid] = uuid
                    }
                }
            }
        }
        return payload
    }

    func openShelfFolder(notebookID rawID: String) async throws -> [String: Any] {
        guard !finished, !submitted, !submitting else { throw LabError("本次课件编辑已结束。") }
        guard let provider = libraryProvider else {
            throw LabError("当前运行模式未连接主书架 HTML 文件夹。")
        }
        guard let uuid = UUID(uuidString: rawID) else {
            throw LabError("无效的 HTML 笔记编号。")
        }
        let nbStr = uuid.uuidString.lowercased()
        let doc = try await provider.loadShelfHTMLDocument(notebookID: uuid)
        let opened = try await library.openOrCreateProject(
            forNotebook: nbStr,
            currentRevision: doc.revision,
            session: sessionID
        )
        let payload: String? = opened.exists ? try await library.read(id: opened.id) : nil
        activeDocument = doc
        loadedDocumentsByNotebookID[uuid] = doc
        boundNotebookByProjectID[opened.id] = uuid
        if source?.id == uuid { source = doc }
        boundID = opened.id
        activeID = opened.id
        available.insert(opened.id)
        sameNotebook.insert(opened.id)
        let existingCanvas = (try? await library.list().first(where: { $0.id == opened.id }))?.canvasNoteID
        selected[opened.id] = DraftBinding(notebook: nbStr, revision: opened.storedRevision ?? doc.revision, canvasNoteID: existingCanvas)

        var result: [String: Any] = [
            "projectID": opened.id,
            "notebookID": nbStr,
            "exists": opened.exists,
            "externalChange": opened.externalChange,
            "storedRevision": opened.storedRevision ?? "",
            "usesPackage": true,
            "note": noteDictionary(
                projectID: opened.id,
                document: doc,
                resume: opened.exists,
                externalChange: opened.externalChange
            )
        ]
        if let payload { result["payload"] = payload }
        return result
    }

    func conversations() async throws -> [[String:Any]] {
        _ = try await projects()
        return try await library.allConversations(for: sessionID, notebook: projectScopeNotebook)
    }

    func updateConversation(id: String, chatID: String, action: String, changes: [String:Any]) async throws {
        let target = try validated(id)
        guard available.contains(target), target != activeID else {
            throw LabError("请在当前对话中直接操作。")
        }
        try await library.updateConversation(
            id: target,
            chatID: chatID,
            action: action,
            changes: changes,
            session: sessionID,
            notebook: projectScopeNotebook
        )
    }

    private func validated(_ id:String) throws -> String {
        guard !finished,!submitted,!submitting,
              let uuid=UUID(uuidString:id),uuid.uuidString.lowercased()==id else {
            throw LabError("课件已经切换，请重新打开。")
        }
        return id
    }

    func startFresh(_ id:String) throws -> String {
        let targetDoc = activeDocument ?? source
        guard targetDoc != nil, activeID == nil, try validated(id)==boundID, available.contains(id) else {
            throw LabError("请重新打开原笔记。")
        }
        let fresh=UUID().uuidString.lowercased()
        selected[id]=nil
        boundID=fresh
        if let targetDoc {
            boundNotebookByProjectID[fresh] = targetDoc.id
        }
        return fresh
    }

    func select(_ id:String) async throws -> Bool {
        let next = try validated(id)
        let existing = try await library.reserve(next, session: sessionID,
            notebook: projectScopeNotebook, existing: available.contains(next))
        _ = try validated(next)
        var linkedDoc: InkAuthoringDocument?
        if let nbStr = existing?.notebook, let nbUUID = UUID(uuidString: nbStr) {
            boundNotebookByProjectID[next] = nbUUID
            if let provider = libraryProvider {
                if let doc = try? await provider.loadShelfHTMLDocument(notebookID: nbUUID) {
                    linkedDoc = doc
                    loadedDocumentsByNotebookID[nbUUID] = doc
                    boundID = next
                    sameNotebook.insert(next)
                }
            } else if nbStr.lowercased() == source?.id.uuidString.lowercased() {
                sameNotebook.insert(next)
                linkedDoc = source
            }
        } else if next == boundID, let currentDoc = activeDocument ?? source {
            linkedDoc = currentDoc
            boundNotebookByProjectID[next] = currentDoc.id
        }

        if let linkedDoc {
            activeDocument = linkedDoc
            if selected[next] == nil {
                selected[next] = DraftBinding(
                    notebook: linkedDoc.id.uuidString.lowercased(),
                    revision: next == boundID ? linkedDoc.revision : (existing?.revision ?? linkedDoc.revision),
                    canvasNoteID: existing?.canvasNoteID
                )
            }
        } else {
            activeDocument = nil
            if selected[next] == nil {
                let defaultCanvasID = source == nil ? canvasProvider?.canvasNoteID.uuidString.lowercased() : nil
                selected[next] = DraftBinding(
                    notebook: existing?.notebook,
                    revision: existing?.revision,
                    canvasNoteID: existing?.canvasNoteID ?? defaultCanvasID
                )
            }
        }
        activeID = next
        return linkedDoc != nil || next == boundID || sameNotebook.contains(next)
    }

    func read(_ id:String) async throws -> String {
        guard available.contains(try validated(id)) else {throw LabError("该草稿已不可用。")}
        _=try await library.reserve(id,session:sessionID,notebook:projectScopeNotebook,existing:true)
        return try await library.read(id:id)
    }

    func save(_ id:String,name:String,payload:String) async throws -> [String:Any] {
        guard let binding = selected[try validated(id)] else {throw LabError("请先打开要保存的工作副本。")}
        // 在选择时固定草稿归属和基线版本。后台保存不切换当前预览或发布目标，
        // 即使另一窗口删除原笔记并刷新列表，也不能把已删除的稿件复活成独立草稿。
        let record=try await library.save(id:id,name:name,payload:payload,
            linkedTo:binding.notebook,revision:binding.revision,canvasNoteID:binding.canvasNoteID,session:sessionID)
        available.insert(record.id)
        if let owner = source?.id.uuidString.lowercased(), binding.notebook?.lowercased() == owner { sameNotebook.insert(record.id) }
        if let nb = binding.notebook, let uuid = UUID(uuidString: nb) {
            boundNotebookByProjectID[record.id] = uuid
        }
        return record.info
    }

    func delete(_ id:String) async throws {
        guard available.contains(try validated(id)), id != boundID, id != activeID else {
            throw LabError("保留当前笔记及正在使用的草稿。")
        }
        try await library.delete(id:id,session:sessionID,notebook:projectScopeNotebook)
        selected[id]=nil
        available.remove(id)
        sameNotebook.remove(id)
        boundNotebookByProjectID[id] = nil
    }

    func prior(_ id:String) async throws -> String {
        let projectID = try validated(id)
        guard projectID == activeID else {
            throw LabError("请先回到当前笔记的工作副本。")
        }
        if let provider = libraryProvider,
           let nbUUID = boundNotebookByProjectID[projectID] ?? activeDocument?.id ?? source?.id {
            guard let html = try await provider.loadPreviousShelfHTML(notebookID: nbUUID) else {
                throw LabError("这份课件暂时没有应用前的备份。")
            }
            return html
        }
        guard projectID == boundID, source != nil else {
            throw LabError("请先回到当前笔记的工作副本。")
        }
        guard let html=try await previous() else {throw LabError("这份课件暂时没有应用前的备份。")}
        return html
    }

    /// 原位覆盖更新当前绑定文件夹的原 HTML（绝不生成重复 HTML；保留笔迹与回退备份）。
    func applyToFolder(
        id: String,
        notebookID rawNotebookID: String?,
        html: String,
        keepOpen: Bool = true
    ) async throws -> [String: Any] {
        let projectID = try validated(id)
        guard projectID == activeID || selected[projectID] != nil,
              available.contains(projectID),
              !html.isEmpty, html.utf8.count <= 20 * 1024 * 1024 else {
            throw LabError("请先保存当前课件，检查文件大小后再试。")
        }
        let resolvedNB = boundNotebookByProjectID[projectID]
            ?? selected[projectID]?.notebook.flatMap { UUID(uuidString: $0) }
            ?? (projectID == boundID ? (activeDocument?.id ?? source?.id) : nil)
        guard let targetNotebookID = resolvedNB else {
            throw LabError("该项目尚未关联书架 HTML，请先使用「放入书架」。")
        }
        if let rawNotebookID, !rawNotebookID.isEmpty {
            guard let requested = UUID(uuidString: rawNotebookID), requested == targetNotebookID else {
                throw LabError("目标笔记编号与当前项目文件夹不匹配，已阻止写入。")
            }
        }
        guard let provider = libraryProvider else {
            let name = activeDocument?.name ?? source?.name ?? "课件"
            let warning = try await publish(id: projectID, name: name, html: html, replace: true, keepOpen: keepOpen)
            let digest = SHA256.hash(data: Data(html.utf8)).map { String(format: "%02x", $0) }.joined()
            return [
                "projectID": projectID,
                "notebookID": targetNotebookID.uuidString.lowercased(),
                "title": name,
                "revision": digest,
                "hasInk": activeDocument?.hasInk ?? source?.hasInk ?? false,
                "markedKeys": activeDocument?.markedKeys ?? source?.markedKeys ?? [],
                "keepOpen": keepOpen,
                "warning": warning
            ]
        }
        if let currentDoc = loadedDocumentsByNotebookID[targetNotebookID] ?? activeDocument,
           currentDoc.id == targetNotebookID,
           currentDoc.html.utf8.elementsEqual(html.utf8) {
            return [
                "projectID": projectID,
                "notebookID": targetNotebookID.uuidString.lowercased(),
                "title": currentDoc.name,
                "revision": currentDoc.revision,
                "hasInk": currentDoc.hasInk,
                "markedKeys": currentDoc.markedKeys,
                "keepOpen": keepOpen,
                "unchanged": true,
                "warning": ""
            ]
        }
        submitting = true
        defer { submitting = false }
        let expectedRev = loadedDocumentsByNotebookID[targetNotebookID]?.revision
            ?? selected[projectID]?.revision
        let updatedDoc = try await provider.overwriteShelfHTML(
            notebookID: targetNotebookID,
            html: html,
            expectedRevision: expectedRev
        )
        activeDocument = updatedDoc
        loadedDocumentsByNotebookID[targetNotebookID] = updatedDoc
        boundNotebookByProjectID[projectID] = targetNotebookID
        if source?.id == targetNotebookID { source = updatedDoc }
        let nbStr = targetNotebookID.uuidString.lowercased()
        selected[projectID] = DraftBinding(
            notebook: nbStr,
            revision: updatedDoc.revision,
            canvasNoteID: selected[projectID]?.canvasNoteID
        )
        if !keepOpen { submitted = true }
        var warning = ""
        do {
            _ = try await library.bindProjectToNotebook(
                id: projectID,
                notebookID: targetNotebookID,
                revision: updatedDoc.revision,
                session: sessionID
            )
        } catch {
            warning = "已原位更新原 HTML，但项目索引刷新未完成，可继续编辑稍后保存。"
        }
        return [
            "projectID": projectID,
            "notebookID": nbStr,
            "title": updatedDoc.name,
            "revision": updatedDoc.revision,
            "hasInk": updatedDoc.hasInk,
            "markedKeys": updatedDoc.markedKeys,
            "keepOpen": keepOpen,
            "unchanged": false,
            "warning": warning
        ]
    }

    /// 显式「另存为新笔记副本」：新建一条独立书架 HTML，不劫持原项目文件夹的 1:1 绑定。
    func saveAsCopy(
        id: String,
        name: String,
        html: String,
        subjectID rawSubjectID: String? = nil
    ) async throws -> [String: Any] {
        let projectID = try validated(id)
        guard projectID == activeID || selected[projectID] != nil,
              available.contains(projectID),
              !html.isEmpty, html.utf8.count <= 20 * 1024 * 1024 else {
            throw LabError("请先保存当前课件，检查文件大小后再试。")
        }
        let cleanTitle = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw LabError("请输入新笔记名称。") }
        guard let provider = libraryProvider else {
            _ = try await publish(id: projectID, name: cleanTitle, html: html, replace: false, keepOpen: false)
            return ["title": cleanTitle]
        }
        let sourceNotebookID = boundNotebookByProjectID[projectID]
            ?? selected[projectID]?.notebook.flatMap { UUID(uuidString: $0) }
            ?? activeDocument?.id
        let subjectUUID = rawSubjectID.flatMap { UUID(uuidString: $0) }
        submitting = true
        defer { submitting = false }
        let createdDoc = try await provider.createShelfHTML(
            title: cleanTitle,
            html: html,
            copyingPackageFrom: sourceNotebookID,
            subjectID: subjectUUID
        )
        return [
            "notebookID": createdDoc.id.uuidString.lowercased(),
            "title": createdDoc.name,
            "revision": createdDoc.revision
        ]
    }

    /// 将「AI 课件暂存」项目首次放入书架，原地绑定为 1:1 正式 HTML 项目文件夹（保留全部对话与版本，不关闭编辑器）。
    func promoteStaging(
        id: String,
        name: String,
        html: String,
        subjectID rawSubjectID: String? = nil
    ) async throws -> [String: Any] {
        let projectID = try validated(id)
        guard projectID == activeID || selected[projectID] != nil,
              available.contains(projectID),
              !html.isEmpty, html.utf8.count <= 20 * 1024 * 1024 else {
            throw LabError("请先保存当前课件，检查文件大小后再试。")
        }
        let existingRecord = try await library.list().first(where: { $0.id == projectID })
        guard selected[projectID]?.notebook == nil, existingRecord?.notebook == nil else {
            throw LabError("该项目已关联书架 HTML，请直接原位更新原笔记。")
        }
        let cleanTitle = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { throw LabError("请输入新笔记名称。") }
        guard let provider = libraryProvider else {
            throw LabError("当前运行模式未连接主书架。")
        }
        let subjectUUID = rawSubjectID.flatMap { UUID(uuidString: $0) }
        submitting = true
        defer { submitting = false }
        let createdDoc = try await provider.createShelfHTML(
            title: cleanTitle,
            html: html,
            copyingPackageFrom: nil,
            subjectID: subjectUUID
        )
        let nbStr = createdDoc.id.uuidString.lowercased()
        let fileName = createdDoc.name.lowercased().hasSuffix(".html") ? createdDoc.name : (createdDoc.name + ".html")
        _ = try await library.bindProjectToNotebook(
            id: projectID,
            notebookID: createdDoc.id,
            revision: createdDoc.revision,
            name: fileName,
            session: sessionID
        )
        activeDocument = createdDoc
        loadedDocumentsByNotebookID[createdDoc.id] = createdDoc
        boundNotebookByProjectID[projectID] = createdDoc.id
        boundID = projectID
        sameNotebook.insert(projectID)
        selected[projectID] = DraftBinding(
            notebook: nbStr,
            revision: createdDoc.revision,
            canvasNoteID: selected[projectID]?.canvasNoteID ?? existingRecord?.canvasNoteID
        )
        return [
            "projectID": projectID,
            "notebookID": nbStr,
            "title": createdDoc.name,
            "revision": createdDoc.revision,
            "note": noteDictionary(projectID: projectID, document: createdDoc, resume: true, externalChange: false)
        ]
    }

    func publish(id:String,name:String,html:String,replace:Bool,keepOpen:Bool=false) async throws -> String {
        guard try validated(id)==activeID, available.contains(id), !html.isEmpty,
              html.utf8.count<=20*1024*1024 else {throw LabError("请先保存当前课件，检查文件大小后再试。")}
        if replace, libraryProvider != nil,
           let targetNB = boundNotebookByProjectID[id] ?? selected[id]?.notebook.flatMap({ UUID(uuidString: $0) }) {
            let result = try await applyToFolder(id: id, notebookID: targetNB.uuidString.lowercased(), html: html, keepOpen: keepOpen)
            if result["unchanged"] as? Bool == true {
                throw LabError("课件与笔记中的版本相同，点「返回笔记」即可。")
            }
            return result["warning"] as? String ?? ""
        }
        let activeDoc = activeDocument ?? source
        let linked = (id==boundID || sameNotebook.contains(id)) ? activeDoc : nil
        guard !replace || (id==boundID && linked != nil) else {throw LabError("只能将这份课件另存为一条新笔记。")}
        let stayOpen = keepOpen && replace
        if replace,let linked,linked.html.utf8.elementsEqual(html.utf8) {
            throw LabError("课件与笔记中的版本相同，点「返回笔记」即可。")
        }
        submitting=true
        defer {submitting=false}
        let output=InkAuthoringOutput(title:name,html:html,source:linked,replace:replace,keepOpen:stayOpen)
        let savedID=try await submit(output)
        let digest=SHA256.hash(data:Data(html.utf8)).map{String(format:"%02x",$0)}.joined()
        if stayOpen {
            if let existing = activeDoc {
                let refreshed = InkAuthoringDocument(
                    id: existing.id,
                    name: existing.name,
                    html: html,
                    revision: digest,
                    page: existing.page,
                    hasInk: existing.hasInk,
                    entry: existing.entry,
                    directory: existing.directory,
                    markedKeys: existing.markedKeys
                )
                activeDocument = refreshed
                loadedDocumentsByNotebookID[existing.id] = refreshed
                if source?.id == existing.id { source = refreshed }
            }
            if let binding = selected[id] {
                selected[id] = DraftBinding(notebook: binding.notebook, revision: digest, canvasNoteID: binding.canvasNoteID)
            }
        } else {
            submitted=true
        }
        // Remember the project only after the shelf has committed. If this
        // optional index update fails the previous draft remains available.
        do {
            let old = try await library.list().first(where:{$0.id==id})
            if replace || old?.notebook==nil {
                let payload=try await library.read(id:id)
                _ = try await library.save(id:id,name:old?.name ?? name,payload:payload,
                                           linkedTo:savedID.uuidString.lowercased(),revision:digest,
                                           canvasNoteID:old?.canvasNoteID,session:sessionID)
                boundNotebookByProjectID[id] = savedID
            }
            return ""
        } catch {
            return stayOpen
                ? "已同步到笔记，但草稿索引更新未完成。可继续编辑，稍后再保存。"
                : "课件已存到书架。草稿记录保留在原位置，下次打开可能需要从草稿列表找回。"
        }
    }

    func updateActivity(_ args:[String:Any],minimize:Bool,running:Int) throws {
        guard !finished,!submitted,!submitting,let onMinimize,
              let id=args["draftID"] as? String, selected[id] != nil,available.contains(id),
              let chat=args["chatID"] as? String,!chat.isEmpty,chat.utf8.count<=160,
              let title=args["title"] as? String,let name=args["name"] as? String else {
            throw LabError("无法定位任务，已保留当前编辑器。")
        }
        let count=max(running,args["count"] as? Int ?? running)
        let item=InkRecentConversation(id:id,chatID:chat,title:String(title.prefix(80)),name:String(name.prefix(100)),
                                       updated:Date().timeIntervalSince1970*1000,needsReview:args["needsReview"] as? Bool == true,
                                       boundSource:id == boundID ? source?.id : nil)
        // 其他副本即使与主稿版本相同，也只能另存。保留当前窗口和原来的主稿绑定。
        let state=InkAuthoringActivity(conversation:item,count:count,
                                       resumable:count==0 && !minimize && (source == nil || id == boundID)
                                           && args["resumable"] as? Bool == true)
        if minimize {
            try onMinimize(state)
        } else {
            guard parked != nil else {return}
            onActivity?(state)
        }
        parked=state
    }

    func savePDFToShelf(title: String, data: Data, subjectID rawSubjectID: String? = nil) async throws -> [String: Any] {
        guard !finished else { throw LabError("课件编辑已关闭。") }
        guard PDFEngine.isPDFData(data), data.count <= PDFEngine.maxPDFBytes else {
            throw LabError("PDF 数据无效或超过 20 MiB 上限。")
        }
        let cleanTitle = title
            .replacingOccurrences(of: #"\.pdf$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? "新建文档" : String(cleanTitle.prefix(90))
        let subjectUUID = rawSubjectID.flatMap { UUID(uuidString: $0) }
        if let provider = libraryProvider,
           let notebookID = try await provider.importShelfPDF(title: finalTitle, data: data, subjectID: subjectUUID) {
            return [
                "saved": true,
                "mode": "shelf",
                "notebookID": notebookID.uuidString.lowercased(),
                "title": finalTitle
            ]
        }
        NotificationCenter.default.post(
            name: InkAuthoringPDFBridge.importToShelfNotification,
            object: nil,
            userInfo: ["title": finalTitle, "data": data]
        )
        return [
            "saved": false,
            "mode": "exportFallback",
            "title": finalTitle
        ]
    }

    func resume() { parked=nil }

    func interrupted() {
        guard let target=parked?.conversation else {return}
        let item=InkRecentConversation(id:target.id,chatID:target.chatID,title:target.title,name:target.name,
                                       updated:target.updated,needsReview:true)
        parked=InkAuthoringActivity(conversation:item,count:0,resumable:false)
        if let parked {onActivity?(parked)}
    }

    func invalidate() {
        guard !finished else {return}
        finished=true
        library.endSession(sessionID)
    }

    func leave() throws {
        guard !submitting,!finished else {throw LabError("请等待课件保存完成。")}
        invalidate()
        finish()
    }
}
