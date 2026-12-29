import Foundation
import CryptoKit
import os

struct LabError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct LabRecord: Codable, Sendable {
    let id: String
    let name: String
    let updated: Double
    var notebook: String?
    var revision: String?
    var canvasNoteID: String?
    var info: [String: Any] {
        var result: [String: Any] = ["id": id, "name": name, "updated": updated, "linked": notebook != nil]
        if let notebook { result["notebook"] = notebook }
        if let revision { result["revision"] = revision }
        if let canvasNoteID { result["canvasNoteID"] = canvasNoteID }
        return result
    }
}

/// 书架只显示会话索引。id 是打开工作副本所需的编号，chatID 定位副本内的对话。
public struct InkRecentConversation: Identifiable, Sendable, Equatable {
    public let id: String
    public let chatID: String
    public let title: String
    public let name: String
    public let updated: Double
    public let needsReview: Bool
    // 仅由当前窗口的原生绑定签发，不从书架索引或网页参数推断。
    var boundSource: UUID? = nil
}

/// 书架「AI 课件暂存」分组展示的独立草稿摘要（仅对应 `notebook == nil` 的 `.inklab`）。
public struct InkStagedCourseware: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let title: String
    public let chatID: String?
    public let chatTitle: String
    public let updated: Double
    public let hasContent: Bool

    public init(id: String, name: String, title: String, chatID: String?,
                chatTitle: String, updated: Double, hasContent: Bool) {
        self.id = id
        self.name = name
        self.title = title
        self.chatID = chatID
        self.chatTitle = chatTitle
        self.updated = updated
        self.hasContent = hasContent
    }
}

private let labBlankPlaceholder = "在源码里编辑，或告诉编程助手你想做的课件。"
private let labDefaultTitles: Set<String> = ["新课件", "未命名课件", "document", "untitled"]

private func sanitizeTitle(_ raw: String) -> String {
    let cleaned = raw
        .replacingOccurrences(of: #"[/\\:*?"<>|\r\n]+"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(cleaned.prefix(90))
}

private func stripHTMLExtension(_ fileName: String) -> String {
    let stripped = fileName.replacingOccurrences(of: #"\.html?$"#, with: "", options: [.regularExpression, .caseInsensitive])
    return sanitizeTitle(stripped)
}

private func decodeBasicHTMLEntities(_ text: String) -> String {
    text.replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&nbsp;", with: " ")
}

private func extractHTMLTitle(_ html: String) -> String? {
    let range = NSRange(html.startIndex..<html.endIndex, in: html)
    guard let regex = try? NSRegularExpression(pattern: #"<title\b[^>]*>([\s\S]*?)</title>"#, options: [.caseInsensitive]),
          let match = regex.firstMatch(in: html, options: [], range: range),
          let bodyRange = Range(match.range(at: 1), in: html) else { return nil }
    let raw = decodeBasicHTMLEntities(String(html[bodyRange]))
    let clean = sanitizeTitle(raw)
    return clean.isEmpty ? nil : clean
}

private func resolvedCoursewareTitle(html: String?, fileName: String, chatTitle: String) -> String {
    if let html, let htmlTitle = extractHTMLTitle(html),
       !labDefaultTitles.contains(htmlTitle.lowercased()) {
        return htmlTitle
    }
    let fileTitle = stripHTMLExtension(fileName)
    if !fileTitle.isEmpty, !labDefaultTitles.contains(fileTitle.lowercased()) {
        return fileTitle
    }
    let chatClean = sanitizeTitle(chatTitle)
    if !chatClean.isEmpty, chatClean != "新对话", chatClean != "新建对话" {
        return chatClean
    }
    return fileTitle.isEmpty ? "未命名课件" : fileTitle
}

private func normalizeNotebookHTML(_ source: String) -> String {
    if source.hasPrefix("\u{FEFF}") || source.utf8.allSatisfy({ $0 < 0x80 }) {
        return source
    }
    let prefix = String(source.prefix(1024))
    let stripped = prefix.replacingOccurrences(of: #"<!--[\s\S]*?(?:-->|$)"#, with: "", options: .regularExpression)
    if stripped.range(of: #"<meta\b[^>]*\bcharset\s*=\s*["']?utf-?8\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
        return source
    }
    return "\u{FEFF}" + source
}

private func validChatTimestamp(_ time: Double?, fallback: Double) -> Double {
    if let time, time > 0, time <= 8_640_000_000_000_000 { return time }
    return fallback
}

// 与 snapshotBook 的 format 2 一致。只解码选取最近会话和跨项目索引需要的字段，
// 不建立或持久化消息、素材、历史版本的第二份索引。
private struct ConversationSnapshot: Decodable {
    let format: Int
    let id: String
    let name: String
    let blank: Bool?
    let example: Bool?
    let git: Git
    let pending: Pending?
    let buffer: Int?
    let sources: ArrayShape?
    let urls: ArrayShape?
    let messages: ArrayShape?
    struct ArrayShape: Decodable {
        let count: Int
        init(from decoder: Decoder) throws {
            count = try decoder.unkeyedContainer().count ?? 0
        }
    }
    struct Pending: Decodable { let chatID: String? }
    struct Git: Decodable {
        let current: String
        let branches: [Branch]
        let commits: [Commit]
    }
    struct Commit: Decodable { let n: Int; let source: Int }
    struct Branch: Decodable {
        let name: String
        let head: Int
        let workspace: Workspace?
    }
    struct Workspace: Decodable {
        let activeChat: String?
        let chats: [Chat]
    }
    struct Chat: Decodable {
        let id: String
        let name: String
        let updatedAt: Double?
        let pinned: Bool?
        let archived: Bool?
        let unread: Bool?
        let folder: String?
        let customName: Bool?
        let items: [Message]
    }
    struct Message: Decodable {
        let role: String
        let text: String
        let status: String?
        let demo: Bool?
    }

    private func reviewState(_ chat: Chat) -> Bool? {
        // 旧版的演示标记只在助手消息上。跳过整组演示，保留后来在示例里发起的真实请求。
        var answer: Message?
        for item in chat.items.reversed() {
            if item.role == "assistant" { answer = item; continue }
            guard item.role == "user" else { continue }
            defer { answer = nil }
            guard item.demo != true, answer?.demo != true,
                  !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return pending?.chatID == chat.id || answer == nil || answer?.status == "busy" ||
                answer?.status == "error" || answer?.text == "任务已停止。"
        }
        return nil
    }

    private func hasRealMessages(_ chat: Chat) -> Bool {
        if reviewState(chat) != nil { return true }
        return chat.items.contains {
            ($0.role == "user" || $0.role == "assistant") && $0.demo != true &&
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func validCurrentWorkspace(for record: LabRecord) -> Workspace? {
        guard format == 2, id == record.id, !name.isEmpty, !git.current.isEmpty,
              let current = git.branches.first(where: { $0.name == git.current }),
              git.commits.contains(where: { $0.n == current.head }) else { return nil }
        return current.workspace
    }

    func latest(for record: LabRecord) -> InkRecentConversation? {
        guard let workspace = validCurrentWorkspace(for: record) else { return nil }
        var latest: InkRecentConversation?
        for chat in workspace.chats where chat.archived != true {
            let title = chat.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chat.id.isEmpty, chat.id.utf8.count <= 160, !title.isEmpty,
                  let needsReview = reviewState(chat) else { continue }
            let updated = validChatTimestamp(chat.updatedAt, fallback: record.updated)
            if let prior = latest, prior.updated >= updated { continue }
            latest = InkRecentConversation(id: record.id, chatID: chat.id, title: String(title.prefix(80)),
                                           name: record.name, updated: updated, needsReview: needsReview)
        }
        return latest
    }

    struct IndexedChat: Sendable {
        let id: String
        let projectID: String
        let projectName: String
        let linked: Bool
        let notebook: String?
        let revision: String?
        let canvasNoteID: String?
        let name: String
        let updatedAt: Double
        let pinned: Bool
        let archived: Bool
        let unread: Bool
        let folder: String
        let pending: Bool
        let messageCount: Int
        let snippet: String

        var dictionary: [String: Any] {
            var dict: [String: Any] = [
                "id": id,
                "projectID": projectID,
                "projectName": projectName,
                "linked": linked,
                "canDeleteProject": !linked,
                "name": name,
                "updatedAt": updatedAt,
                "pinned": pinned,
                "archived": archived,
                "unread": unread,
                "folder": folder,
                "pending": pending,
                "messageCount": messageCount,
                "snippet": snippet
            ]
            if let notebook { dict["notebook"] = notebook }
            if let revision { dict["revision"] = revision }
            if let canvasNoteID { dict["canvasNoteID"] = canvasNoteID }
            return dict
        }
    }

    func indexedChats(for record: LabRecord) -> [IndexedChat] {
        guard let workspace = validCurrentWorkspace(for: record) else { return [] }
        var rows = [IndexedChat]()
        for chat in workspace.chats {
            guard !chat.id.isEmpty, chat.id.utf8.count <= 160 else { continue }
            let rawName = chat.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? "新对话" : String(rawName.prefix(80))
            let pinned = chat.pinned == true
            let archived = chat.archived == true
            let unread = chat.unread == true
            let folder = (chat.folder ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let customized = pinned || archived || !folder.isEmpty || chat.customName == true || name != "新对话"
            if chat.items.isEmpty && !customized { continue }
            let updatedAt = validChatTimestamp(chat.updatedAt, fallback: record.updated)
            let isPending = pending != nil && (pending?.chatID == chat.id || (pending?.chatID == nil && workspace.activeChat == chat.id))
            var snippetParts = [String]()
            var budget = 360
            for item in chat.items where budget > 0 {
                let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let slice = String(text.prefix(min(120, budget)))
                snippetParts.append(slice)
                budget -= slice.count
            }
            rows.append(IndexedChat(
                id: chat.id,
                projectID: record.id,
                projectName: record.name,
                linked: record.notebook != nil,
                notebook: record.notebook,
                revision: record.revision,
                canvasNoteID: record.canvasNoteID,
                name: name,
                updatedAt: updatedAt,
                pinned: pinned,
                archived: archived,
                unread: unread,
                folder: String(folder.prefix(48)),
                pending: isPending,
                messageCount: chat.items.count,
                snippet: snippetParts.joined(separator: " ")
            ))
        }
        return rows
    }

    struct ResumeCandidate: Sendable {
        let projectID: String
        let chatID: String?
        let meaningful: Bool
        let hasNonArchivedChat: Bool
        let projectUpdated: Double
        let chatUpdated: Double
    }

    func resumeCandidate(for record: LabRecord) -> ResumeCandidate? {
        guard format == 2, id == record.id, !name.isEmpty, !git.current.isEmpty,
              let current = git.branches.first(where: { $0.name == git.current }),
              git.commits.contains(where: { $0.n == current.head }) else { return nil }
        let chats = current.workspace?.chats ?? []
        let nonArchived = chats.filter { $0.archived != true && !$0.id.isEmpty && $0.id.utf8.count <= 160 }
        let activeID = current.workspace?.activeChat
        let activeChat = nonArchived.first(where: { $0.id == activeID })
        let realNonArchived = nonArchived.filter { hasRealMessages($0) }
        let chosen: Chat?
        if let activeChat, hasRealMessages(activeChat) {
            chosen = activeChat
        } else if let newestReal = realNonArchived.max(by: {
            validChatTimestamp($0.updatedAt, fallback: record.updated) < validChatTimestamp($1.updatedAt, fallback: record.updated)
        }) {
            chosen = newestReal
        } else if let activeChat {
            chosen = activeChat
        } else {
            chosen = nonArchived.max(by: {
                validChatTimestamp($0.updatedAt, fallback: record.updated) < validChatTimestamp($1.updatedAt, fallback: record.updated)
            })
        }
        let hasNonBlankEdit = blank != true || git.commits.count > 1 || pending != nil || buffer != nil
        let hasMeaningfulChat = !realNonArchived.isEmpty || nonArchived.contains {
            $0.pinned == true || !($0.folder ?? "").isEmpty || $0.customName == true ||
            ($0.name.trimmingCharacters(in: .whitespacesAndNewlines) != "新对话" && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        let meaningful = hasNonBlankEdit || hasMeaningfulChat
        let chatUpdated = chosen.map { validChatTimestamp($0.updatedAt, fallback: record.updated) } ?? record.updated
        return ResumeCandidate(
            projectID: record.id,
            chatID: chosen?.id,
            meaningful: meaningful,
            hasNonArchivedChat: chosen != nil,
            projectUpdated: record.updated,
            chatUpdated: chatUpdated
        )
    }
}

/// 完整工作副本解码器，兼容 format 2 与历史 format 1，用于暂存课件元数据提取与 HTML 还原。
private struct FullBookSnapshot: Decodable {
    let format: Int
    let id: String
    let name: String
    let blank: Bool?
    let example: Bool?
    let git: Git?
    let versions: [Revision]?
    let pending: Revision?
    let buffer: Int?
    let sources: [String]
    let urls: [String]
    let messages: [Message]?

    struct Git: Decodable {
        let current: String
        let branches: [Branch]
        let commits: [Revision]
    }
    struct Branch: Decodable {
        let name: String
        let head: Int
        let workspace: Workspace?
    }
    struct Workspace: Decodable {
        let activeChat: String?
        let chats: [Chat]
    }
    struct Chat: Decodable {
        let id: String
        let name: String
        let updatedAt: Double?
        let archived: Bool?
        let customName: Bool?
        let items: [Message]
    }
    struct Message: Decodable {
        let role: String
        let text: String
        let demo: Bool?
    }
    struct Revision: Decodable {
        let n: Int
        let source: Int
        let assets: [Asset]
    }
    struct Asset: Decodable {
        let id: String
        let name: String
        let mime: String
        let data: Int
    }

    private func hasRealMessage(_ items: [Message]) -> Bool {
        items.contains {
            ($0.role == "user" || $0.role == "assistant") && $0.demo != true &&
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func activeRevisionAndCount() throws -> (revision: Revision, commitCount: Int) {
        if format == 2, let git {
            guard let branch = git.branches.first(where: { $0.name == git.current }) else {
                throw LabError("课件分支信息不完整。")
            }
            guard let base = git.commits.first(where: { $0.n == branch.head }) ?? git.commits.last else {
                throw LabError("课件缺少有效版本。")
            }
            return (pending ?? base, git.commits.count)
        }
        if format == 1, let versions, let base = versions.last {
            return (pending ?? base, versions.count)
        }
        throw LabError("无法识别此课件副本格式。")
    }

    private func rawSourceAndAssets() throws -> (source: String, assets: [Asset], commitCount: Int) {
        let (revision, commitCount) = try activeRevisionAndCount()
        let source: String
        if let buffer, sources.indices.contains(buffer),
           !sources[buffer].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            source = sources[buffer]
        } else if sources.indices.contains(revision.source) {
            source = sources[revision.source]
        } else {
            throw LabError("课件缺少对应的源码内容。")
        }
        return (source, revision.assets, commitCount)
    }

    func materializeHTML() throws -> String {
        let (source, assets, _) = try rawSourceAndAssets()
        var assetMap = [String: String]()
        assetMap.reserveCapacity(assets.count)
        for asset in assets {
            guard urls.indices.contains(asset.data) else {
                throw LabError("课件引用的素材数据缺失。")
            }
            assetMap["inkasset://\(asset.id)"] = urls[asset.data]
        }
        let maxHTMLBytes = 20 * 1024 * 1024
        let regex = try NSRegularExpression(pattern: #"inkasset://[\w-]*"#, options: [])
        let nsRange = NSRange(source.startIndex..<source.endIndex, in: source)
        let matches = regex.matches(in: source, options: [], range: nsRange)
        let materialized: String
        if matches.isEmpty {
            materialized = source
        } else {
            var out = ""
            out.reserveCapacity(source.count)
            var cursor = source.startIndex
            for match in matches {
                guard let range = Range(match.range, in: source) else { continue }
                out.append(contentsOf: source[cursor..<range.lowerBound])
                let token = String(source[range])
                guard let replacement = assetMap[token] else {
                    throw LabError("找不到课件引用的素材「\(String(token.prefix(64)))」，请先在编辑器中检查。")
                }
                out.append(replacement)
                cursor = range.upperBound
            }
            out.append(contentsOf: source[cursor...])
            materialized = out
        }
        let normalized = normalizeNotebookHTML(materialized)
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              normalized.utf8.count <= maxHTMLBytes else {
            throw LabError("课件 HTML 为空或超过 20 MB，无法放入笔记。")
        }
        return normalized
    }

    func latestChatInfo(fallbackUpdated: Double) -> (chatID: String?, chatTitle: String, hasRealChat: Bool) {
        if format == 2, let git {
            let currentWorkspace = git.branches.first(where: { $0.name == git.current })?.workspace
            let chats = currentWorkspace?.chats ?? []
            let nonArchived = chats.filter { $0.archived != true && !$0.id.isEmpty && $0.id.utf8.count <= 160 }
            let realChats = nonArchived.filter { hasRealMessage($0.items) }
            let anyRealAcrossBranches = git.branches.contains { branch in
                (branch.workspace?.chats ?? []).contains { hasRealMessage($0.items) }
            }
            let picked: Chat?
            if let newestReal = realChats.max(by: {
                validChatTimestamp($0.updatedAt, fallback: fallbackUpdated) < validChatTimestamp($1.updatedAt, fallback: fallbackUpdated)
            }) {
                picked = newestReal
            } else if let activeID = currentWorkspace?.activeChat,
                      let active = nonArchived.first(where: { $0.id == activeID }) {
                picked = active
            } else {
                picked = nonArchived.max(by: {
                    validChatTimestamp($0.updatedAt, fallback: fallbackUpdated) < validChatTimestamp($1.updatedAt, fallback: fallbackUpdated)
                })
            }
            let rawName = picked?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let chatTitle: String
            if let picked, hasRealMessage(picked.items) || picked.customName == true || (!rawName.isEmpty && rawName != "新对话") {
                chatTitle = String(rawName.prefix(80))
            } else {
                chatTitle = ""
            }
            return (picked?.id, chatTitle, anyRealAcrossBranches)
        }
        let hasReal = hasRealMessage(messages ?? [])
        return (nil, "", hasReal)
    }

    func stagedCourseware(for record: LabRecord) throws -> InkStagedCourseware {
        guard id == record.id else { throw LabError("课件副本编号不一致。") }
        let (source, assets, commitCount) = try rawSourceAndAssets()
        let chat = latestChatInfo(fallbackUpdated: record.updated)
        let title = resolvedCoursewareTitle(html: source, fileName: record.name, chatTitle: chat.chatTitle)
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasHTMLContent: Bool
        if blank != true {
            hasHTMLContent = !trimmed.isEmpty
        } else {
            let isUntouchedTemplate = source.contains(labBlankPlaceholder) && commitCount <= 1 && pending == nil && assets.isEmpty
            hasHTMLContent = !isUntouchedTemplate && !trimmed.isEmpty
        }
        return InkStagedCourseware(
            id: record.id,
            name: record.name,
            title: title,
            chatID: chat.chatID,
            chatTitle: chat.chatTitle,
            updated: record.updated,
            hasContent: hasHTMLContent || chat.hasRealChat
        )
    }

    func extractedTitle(for record: LabRecord, html: String) -> String {
        let chat = latestChatInfo(fallbackUpdated: record.updated)
        return resolvedCoursewareTitle(html: html, fileName: record.name, chatTitle: chat.chatTitle)
    }
}

/// 唯一持久化区域。项目文件首行是列表元数据，随后是含修订和素材的工作副本。
actor LabLibrary {
    private let root: URL
    private let maxSize = 64 * 1024 * 1024
    private let purgedNotebooks = OSAllocatedUnfairLock(initialState: Set<String>())

    // 预览、读写和切换课件都经过同一 actor。窗口销毁时需要同步撤销所有保留，
    // 防止新窗口刚打开就读到仍被旧窗口占用的记录。
    private struct Windows: Sendable {
        var owners = [String:UUID]()
        var preferences = [UUID:Data]()
    }
    private let windows = OSAllocatedUnfairLock(initialState: Windows())
    private struct CachedConversation {
        let updated: Double
        let modified: Date
        let size: Int
        let item: InkRecentConversation?
    }
    private struct CachedProjectIndex {
        let updated: Double
        let notebook: String?
        let revision: String?
        let canvasNoteID: String?
        let modified: Date
        let size: Int
        let chats: [ConversationSnapshot.IndexedChat]
        let resume: ConversationSnapshot.ResumeCandidate?
        let hasPendingOrBuffer: Bool
        let commitCount: Int
    }
    private struct CachedStaged {
        let updated: Double
        let modified: Date
        let size: Int
        let item: InkStagedCourseware?
    }
    private var conversationCache = [String: CachedConversation]()
    private var projectIndexCache = [String: CachedProjectIndex]()
    private var stagedCache = [String: CachedStaged]()

    private func invalidateCaches(for id: String) {
        let key = id.lowercased()
        conversationCache[key] = nil
        projectIndexCache[key] = nil
        stagedCache[key] = nil
    }

    nonisolated func newSession() -> UUID {
        let id = UUID()
        windows.withLock { $0.preferences[id] = Data() }
        return id
    }

    nonisolated func endSession(_ session:UUID) {
        windows.withLock { state in
            state.owners = state.owners.filter { $0.value != session }
            state.preferences[session] = nil
        }
    }

    private func ensureAvailable(_ id:String, session:UUID?, reserve:Bool = false, mustOwn:Bool = false) throws {
        try windows.withLock { state in
            if let session, state.preferences[session] == nil { throw LabError("课件编辑已关闭。") }
            if let holder = state.owners[id], holder != session {
                throw LabError("这份草稿正在另一窗口编辑。")
            }
            if mustOwn, let session, state.owners[id] != session {
                throw LabError("请先打开要保存的工作副本。")
            }
            if reserve, let session { state.owners[id] = session }
        }
    }

    func projects(for session:UUID, notebook:String?) throws -> [LabRecord] {
        let all=try records()
        return windows.withLock { state in
            all.filter { record in
                (notebook == nil || record.notebook == nil || record.notebook == notebook) &&
                (state.owners[record.id] == nil || state.owners[record.id] == session)
            }
        }
    }

    struct OpenedFolderProject: Sendable, Equatable {
        let id: String
        let exists: Bool
        let externalChange: Bool
        let storedRevision: String?
    }

    private func isSubstantiveChatDict(_ chat: [String: Any]) -> Bool {
        if let items = chat["items"] as? [[String: Any]], !items.isEmpty { return true }
        if chat["pinned"] as? Bool == true || chat["archived"] as? Bool == true || chat["customName"] as? Bool == true {
            return true
        }
        if let folder = chat["folder"] as? String, !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let name = chat["name"] as? String {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && clean != "新对话" && clean != "新建对话" { return true }
        }
        return false
    }

    /// 无损归拢历史同源 `.inklab`：确保每个 `notebookID` 至多对应 1 个规范 `.inklab`。
    /// 合并全部有效对话至主副本，并将次副本的独立 HEAD 提交保留为归档分支 `legacy/<short-id>`，
    /// 原子写盘验证通过后再将次副本移至隐藏目录 `.migrated-backup/`，绝不丢失任何历史对话或版本。
    @discardableResult
    func consolidateDuplicatesIfNeeded(forNotebook targetOwner: String? = nil, session: UUID? = nil) throws -> Int {
        let normalizedTarget = targetOwner?.lowercased()
        let all = try records()
        var grouped = [String: [LabRecord]]()
        for record in all {
            guard let nb = record.notebook?.lowercased(), !nb.isEmpty else { continue }
            if let normalizedTarget, nb != normalizedTarget { continue }
            grouped[nb, default: []].append(record)
        }
        var mergedCount = 0
        let fm = FileManager.default
        let backupDir = root.appendingPathComponent(".migrated-backup", isDirectory: true)

        for (owner, group) in grouped where group.count > 1 {
            let lockedByOther = windows.withLock { state in
                group.contains { record in
                    if let holder = state.owners[record.id], holder != session { return true }
                    return false
                }
            }
            if lockedByOther { continue }

            struct LoadedCandidate {
                let record: LabRecord
                let raw: [String: Any]
                let chatCount: Int
                let commitCount: Int
                let ownedBySession: Bool
            }

            let sessionOwnedIDs: Set<String> = windows.withLock { state in
                guard let session else { return [] }
                return Set(state.owners.compactMap { $0.value == session ? $0.key : nil })
            }

            var decoded = [LoadedCandidate]()
            for record in group {
                guard let payload = try? read(id: record.id),
                      let obj = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
                      obj["format"] as? Int == 2,
                      obj["id"] as? String == record.id,
                      let git = obj["git"] as? [String: Any],
                      let branches = git["branches"] as? [[String: Any]],
                      let commits = git["commits"] as? [[String: Any]],
                      !branches.isEmpty, !commits.isEmpty,
                      obj["sources"] is [String], obj["urls"] is [String] else { continue }
                let substantiveCount = branches.reduce(0) { acc, b in
                    let chats = ((b["workspace"] as? [String: Any])?["chats"] as? [[String: Any]]) ?? []
                    return acc + chats.filter { isSubstantiveChatDict($0) }.count
                }
                decoded.append(LoadedCandidate(
                    record: record,
                    raw: obj,
                    chatCount: substantiveCount,
                    commitCount: commits.count,
                    ownedBySession: sessionOwnedIDs.contains(record.id)
                ))
            }
            guard decoded.count > 1 else { continue }

            decoded.sort { lhs, rhs in
                if lhs.ownedBySession != rhs.ownedBySession { return lhs.ownedBySession }
                if lhs.chatCount != rhs.chatCount { return lhs.chatCount > rhs.chatCount }
                if lhs.commitCount != rhs.commitCount { return lhs.commitCount > rhs.commitCount }
                if lhs.record.updated != rhs.record.updated { return lhs.record.updated > rhs.record.updated }
                return lhs.record.id < rhs.record.id
            }

            let primary = decoded[0]
            let secondaries = Array(decoded.dropFirst())

            func buildMerged(includeArchiveBranches: Bool) -> (payload: Data, mergedIDs: [String])? {
                var raw = primary.raw
                guard var git = raw["git"] as? [String: Any],
                      var branches = git["branches"] as? [[String: Any]],
                      var commits = git["commits"] as? [[String: Any]],
                      var sources = raw["sources"] as? [String],
                      var urls = raw["urls"] as? [String] else { return nil }
                let currentName = git["current"] as? String ?? (branches.first?["name"] as? String ?? "main")
                guard let currentIdx = branches.firstIndex(where: { $0["name"] as? String == currentName }) else { return nil }
                var workspace = branches[currentIdx]["workspace"] as? [String: Any] ?? [:]
                var primaryChats = workspace["chats"] as? [[String: Any]] ?? []
                var seenChatIDs = Set(primaryChats.compactMap { $0["id"] as? String })
                var existingBranchNames = Set(branches.compactMap { $0["name"] as? String })
                var maxCommitN = commits.compactMap { $0["n"] as? Int }.max() ?? 1
                let rootCommitN = commits.first?["n"] as? Int ?? 1

                var sourceIndex = [String: Int]()
                for (idx, s) in sources.enumerated() { sourceIndex[s] = idx }
                var urlIndex = [String: Int]()
                for (idx, u) in urls.enumerated() { urlIndex[u] = idx }

                let primaryHeadN = branches[currentIdx]["head"] as? Int ?? maxCommitN
                let primaryHeadSource: String? = commits.first(where: { $0["n"] as? Int == primaryHeadN })
                    .flatMap { ($0["source"] as? Int).flatMap { sources.indices.contains($0) ? sources[$0] : nil } }

                var mergedIDs = [String]()
                for sec in secondaries {
                    guard let secGit = sec.raw["git"] as? [String: Any],
                          let secBranches = secGit["branches"] as? [[String: Any]],
                          let secCommits = secGit["commits"] as? [[String: Any]],
                          let secSources = sec.raw["sources"] as? [String],
                          let secUrls = sec.raw["urls"] as? [String] else { continue }

                    // 1. 归拢次副本各分支中的全部有效对话
                    let secCurrentName = secGit["current"] as? String
                    let orderedSecBranches = secBranches.sorted { lhs, rhs in
                        (lhs["name"] as? String == secCurrentName) && (rhs["name"] as? String != secCurrentName)
                    }
                    for secBranch in orderedSecBranches {
                        guard let secWS = secBranch["workspace"] as? [String: Any],
                              let secChats = secWS["chats"] as? [[String: Any]] else { continue }
                        for var chat in secChats {
                            guard isSubstantiveChatDict(chat) || primaryChats.isEmpty else { continue }
                            var cid = (chat["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if cid.isEmpty || seenChatIDs.contains(cid) {
                                cid = UUID().uuidString.lowercased()
                                chat["id"] = cid
                            }
                            seenChatIDs.insert(cid)
                            primaryChats.append(chat)
                        }
                    }

                    // 2. 若次副本最新源码与主副本不同，保留为归档 Git 分支（legacy/<short-id>）
                    if includeArchiveBranches,
                       let secHeadBranch = orderedSecBranches.first,
                       let secHeadN = secHeadBranch["head"] as? Int,
                       let secHeadCommit = secCommits.first(where: { $0["n"] as? Int == secHeadN }) ?? secCommits.last,
                       let secSrcIdx = secHeadCommit["source"] as? Int,
                       secSources.indices.contains(secSrcIdx) {
                        let secSourceText = secSources[secSrcIdx]
                        if secSourceText != primaryHeadSource {
                            let mappedSrcIdx: Int
                            if let existing = sourceIndex[secSourceText] {
                                mappedSrcIdx = existing
                            } else {
                                mappedSrcIdx = sources.count
                                sources.append(secSourceText)
                                sourceIndex[secSourceText] = mappedSrcIdx
                            }
                            var mappedAssets = [[String: Any]]()
                            if let rawAssets = secHeadCommit["assets"] as? [[String: Any]] {
                                for asset in rawAssets {
                                    guard let aid = asset["id"] as? String,
                                          let aname = asset["name"] as? String,
                                          let amime = asset["mime"] as? String,
                                          let dataIdx = asset["data"] as? Int,
                                          secUrls.indices.contains(dataIdx) else { continue }
                                    let urlVal = secUrls[dataIdx]
                                    let mappedUrlIdx: Int
                                    if let existing = urlIndex[urlVal] {
                                        mappedUrlIdx = existing
                                    } else {
                                        mappedUrlIdx = urls.count
                                        urls.append(urlVal)
                                        urlIndex[urlVal] = mappedUrlIdx
                                    }
                                    mappedAssets.append(["id": aid, "name": aname, "mime": amime, "data": mappedUrlIdx])
                                }
                            }
                            maxCommitN += 1
                            let shortID = String(sec.record.id.prefix(8))
                            let at = (secHeadCommit["at"] as? Int) ?? Int(sec.record.updated)
                            commits.append([
                                "n": maxCommitN,
                                "parents": [rootCommitN],
                                "label": "历史归拢副本 (\(shortID))",
                                "at": max(0, at),
                                "source": mappedSrcIdx,
                                "assets": mappedAssets
                            ])
                            var branchName = "legacy/\(shortID)"
                            var suffix = 2
                            while existingBranchNames.contains(branchName) {
                                branchName = "legacy/\(shortID)-\(suffix)"
                                suffix += 1
                            }
                            existingBranchNames.insert(branchName)
                            branches.append(["name": branchName, "head": maxCommitN])
                        }
                    }
                    mergedIDs.append(sec.record.id)
                }

                primaryChats.sort { lhs, rhs in
                    let lTime = lhs["updatedAt"] as? Double ?? 0
                    let rTime = rhs["updatedAt"] as? Double ?? 0
                    return lTime > rTime
                }
                let activeID = workspace["activeChat"] as? String
                let activeHasItems = primaryChats.first(where: { $0["id"] as? String == activeID })
                    .map { (($0["items"] as? [[String: Any]])?.isEmpty == false) } ?? false
                if !activeHasItems {
                    if let best = primaryChats.first(where: { ($0["archived"] as? Bool) != true && (($0["items"] as? [[String: Any]])?.isEmpty == false) }),
                       let bestID = best["id"] as? String {
                        workspace["activeChat"] = bestID
                    } else if activeID == nil || !primaryChats.contains(where: { $0["id"] as? String == activeID }),
                              let firstID = primaryChats.first?["id"] as? String {
                        workspace["activeChat"] = firstID
                    }
                }
                workspace["chats"] = primaryChats
                branches[currentIdx]["workspace"] = workspace
                git["branches"] = branches
                git["commits"] = commits
                raw["git"] = git
                raw["sources"] = sources
                raw["urls"] = urls
                guard let encoded = try? JSONSerialization.data(withJSONObject: raw, options: .withoutEscapingSlashes),
                      encoded.count <= maxSize else { return nil }
                return (encoded, mergedIDs)
            }

            guard let built = buildMerged(includeArchiveBranches: true) ?? buildMerged(includeArchiveBranches: false),
                  !built.mergedIDs.isEmpty else { continue }

            let mergedUpdated = max(primary.record.updated, secondaries.map(\.record.updated).max() ?? primary.record.updated)
            let updatedRecord = LabRecord(
                id: primary.record.id,
                name: primary.record.name,
                updated: mergedUpdated,
                notebook: owner,
                revision: primary.record.revision,
                canvasNoteID: primary.record.canvasNoteID
            )
            var diskBytes = try JSONEncoder().encode(updatedRecord)
            diskBytes.append(10)
            diskBytes.append(built.payload)
            let primaryURL = try path(primary.record.id)
            let bytes = diskBytes
            try purgedNotebooks.withLock { removed in
                if removed.contains(owner) { throw LabError("原笔记已删除。") }
                try bytes.write(to: primaryURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
            guard (try? JSONSerialization.jsonObject(with: built.payload)) is [String: Any] else { continue }
            invalidateCaches(for: primary.record.id)

            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            for secID in built.mergedIDs {
                if let secURL = try? path(secID), fm.fileExists(atPath: secURL.path) {
                    let backupURL = backupDir.appendingPathComponent("\(secID)-\(stamp).inklab")
                    do {
                        try fm.moveItem(at: secURL, to: backupURL)
                        invalidateCaches(for: secID)
                        windows.withLock { $0.owners[secID] = nil }
                        mergedCount += 1
                    } catch {
                        // 备份移动失败时保持次副本不动，下次幂等重试
                    }
                }
            }
        }
        return mergedCount
    }

    /// 严格 1:1 映射：每个 `notebookID` 至多对应 1 个规范 `.inklab`。
    /// - 已有副本：始终复用（即使外部更新了原 HTML 导致 `revision` 变化，也不新建第二份 `.inklab`，而是标记 `externalChange` 在原副本内同步提交）；
    /// - 尚无副本：首次打开时分配 1:1 项目编号（优先直接使用 `owner` UUID）；
    /// - 已被另一窗口占用：拒绝并提示，绝不静默克隆分裂两份独立 `.inklab`。
    func openOrCreateProject(forNotebook owner: String, currentRevision: String, session: UUID) throws -> OpenedFolderProject {
        let normalizedOwner = owner.lowercased()
        _ = try? consolidateDuplicatesIfNeeded(forNotebook: normalizedOwner, session: session)
        let all = try records().filter { $0.notebook?.lowercased() == normalizedOwner }
        if let canonical = all.first {
            try ensureAvailable(canonical.id, session: session, reserve: true)
            let externalChange = canonical.revision != currentRevision
            return OpenedFolderProject(
                id: canonical.id,
                exists: true,
                externalChange: externalChange,
                storedRevision: canonical.revision
            )
        }
        let candidateID: String
        if let preferredURL = try? path(normalizedOwner),
           !FileManager.default.fileExists(atPath: preferredURL.path),
           windows.withLock({ $0.owners[normalizedOwner] == nil }) {
            candidateID = normalizedOwner
        } else {
            candidateID = UUID().uuidString.lowercased()
        }
        try ensureAvailable(candidateID, session: session, reserve: true)
        return OpenedFolderProject(id: candidateID, exists: false, externalChange: false, storedRevision: nil)
    }

    // 保留原签名，内部统一收敛至 1:1 `openOrCreateProject`，彻底消除按 revision 分裂与多窗口克隆。
    func openNotebook(_ owner:String, revision:String, session:UUID) throws
        -> (id:String, resume:Bool, externalChange:Bool, separate:Bool) {
        let opened = try openOrCreateProject(forNotebook: owner, currentRevision: revision, session: session)
        return (opened.id, opened.exists, opened.externalChange, false)
    }

    /// 将指定 `.inklab` 绑定（或刷新绑定）到唯一 `notebookID` 与最新 HTML `revision`，
    /// 保留原有全部对话、分支与 Git 版本历史（用于暂存晋升为正式项目及原位覆写后刷新索引）。
    @discardableResult
    func bindProjectToNotebook(
        id: String,
        notebookID: UUID,
        revision: String,
        name: String? = nil,
        session: UUID? = nil
    ) throws -> LabRecord {
        let normalizedID = id.lowercased()
        let owner = notebookID.uuidString.lowercased()
        try ensureAvailable(normalizedID, session: session, mustOwn: session != nil)
        let all = try records()
        if let conflicting = all.first(where: { $0.notebook?.lowercased() == owner && $0.id != normalizedID }) {
            throw LabError("目标 HTML 笔记已关联项目「\(conflicting.name)」，不能重复绑定。")
        }
        let url = try path(normalizedID)
        let props = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard props.isSymbolicLink == false, (props.fileSize ?? 0) <= maxSize + 4097 else {
            throw LabError("副本大小异常。")
        }
        let rawData = try Data(contentsOf: url)
        let record = try header(rawData)
        guard record.id == normalizedID, let newline = rawData.firstIndex(of: 10) else {
            throw LabError("无法读取这个课件副本。")
        }
        if let existingNotebook = record.notebook?.lowercased(), existingNotebook != owner {
            throw LabError("这份课件已关联到其他笔记。")
        }
        let resolvedName: String
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
        } else {
            resolvedName = record.name
        }
        let updatedRecord = LabRecord(
            id: normalizedID,
            name: resolvedName,
            updated: Date().timeIntervalSince1970 * 1000,
            notebook: owner,
            revision: revision,
            canvasNoteID: record.canvasNoteID
        )
        var data = try JSONEncoder().encode(updatedRecord)
        data.append(10)
        data.append(rawData[(newline + 1)...])
        let bytes = data
        try purgedNotebooks.withLock { removed in
            if removed.contains(owner) { throw LabError("原笔记已删除。") }
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        invalidateCaches(for: normalizedID)
        return updatedRecord
    }

    /// 返回 Harness 左侧工作区所需的完整「1 HTML = 1 项目文件夹 + 专属多对话群」与「AI 课件暂存」树结构。
    func workspaceFolders(
        shelfCourses: [InkAuthoringShelfCourseSummary],
        trashedNotebookIDs: Set<String> = [],
        includeOrphans: Bool = true,
        session: UUID
    ) throws -> [String: Any] {
        _ = try? consolidateDuplicatesIfNeeded(session: session)
        let all = try records()
        let owners = windows.withLock { $0.owners }
        var linkedByNotebook = [String: LabRecord]()
        for record in all {
            guard let nb = record.notebook?.lowercased(), !nb.isEmpty else { continue }
            if linkedByNotebook[nb] == nil {
                linkedByNotebook[nb] = record
            }
        }

        var htmlFolders = [[String: Any]]()
        htmlFolders.reserveCapacity(shelfCourses.count)
        let shelfIDs = Set(shelfCourses.map(\.notebookIDString))

        for course in shelfCourses {
            let nbID = course.notebookIDString
            let rec = linkedByNotebook[nbID]
            let lockedByOther = rec.map { owners[$0.id] != nil && owners[$0.id] != session } ?? false
            let index = (!lockedByOther ? rec.flatMap { loadProjectIndex(for: $0) } : nil)
            let chats = (index?.chats ?? []).sorted {
                if $0.pinned != $1.pinned { return $0.pinned }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id < $1.id
            }
            var dict: [String: Any] = [
                "kind": "shelfHTML",
                "notebookID": nbID,
                "materialized": rec != nil,
                "title": course.title,
                "entryFileName": course.entryFileName,
                "hasInk": course.hasInk,
                "isMultiFile": course.isMultiFilePackage,
                "updatedAt": max(course.modifiedAt, rec?.updated ?? 0),
                "noteModifiedAt": course.modifiedAt,
                "hasPendingEdits": index?.hasPendingOrBuffer ?? false,
                "lockedByOtherWindow": lockedByOther,
                "canDeleteProject": false,
                "chatCount": chats.count,
                "chats": chats.map(\.dictionary)
            ]
            if let rec { dict["projectID"] = rec.id }
            if let rev = rec?.revision { dict["revision"] = rev }
            if let subjectID = course.subjectID { dict["subjectID"] = subjectID.uuidString.lowercased() }
            if let subjectName = course.subjectName { dict["subjectName"] = subjectName }
            htmlFolders.append(dict)
        }
        htmlFolders.sort {
            let l = $0["updatedAt"] as? Double ?? 0
            let r = $1["updatedAt"] as? Double ?? 0
            if l != r { return l > r }
            return ($0["notebookID"] as? String ?? "") < ($1["notebookID"] as? String ?? "")
        }

        var stagingFolders = [[String: Any]]()
        let knownNotebooks = shelfIDs.union(trashedNotebookIDs)
        for rec in all {
            let nb = rec.notebook?.lowercased()
            let isUnlinked = nb == nil || nb!.isEmpty
            let isOrphanLinked = includeOrphans && !isUnlinked && !knownNotebooks.contains(nb!)
            guard isUnlinked || isOrphanLinked else { continue }
            if let holder = owners[rec.id], holder != session { continue }
            let index = loadProjectIndex(for: rec)
            let chats = (index?.chats ?? []).sorted {
                if $0.pinned != $1.pinned { return $0.pinned }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id < $1.id
            }
            let title = stripHTMLExtension(rec.name)
            var dict: [String: Any] = [
                "kind": "staging",
                "projectID": rec.id,
                "materialized": true,
                "title": title.isEmpty ? "未命名课件" : title,
                "entryFileName": rec.name,
                "updatedAt": rec.updated,
                "hasPendingEdits": index?.hasPendingOrBuffer ?? false,
                "orphanNotebook": isOrphanLinked,
                "lockedByOtherWindow": false,
                "canDeleteProject": isUnlinked,
                "chatCount": chats.count,
                "chats": chats.map(\.dictionary)
            ]
            if let canvasNoteID = rec.canvasNoteID { dict["canvasNoteID"] = canvasNoteID }
            if let rev = rec.revision { dict["revision"] = rev }
            stagingFolders.append(dict)
        }
        stagingFolders.sort {
            let l = $0["updatedAt"] as? Double ?? 0
            let r = $1["updatedAt"] as? Double ?? 0
            if l != r { return l > r }
            return ($0["projectID"] as? String ?? "") < ($1["projectID"] as? String ?? "")
        }

        return [
            "htmlFolders": htmlFolders,
            "stagingFolders": stagingFolders
        ]
    }

    func reserve(_ id:String, session:UUID, notebook:String?, existing:Bool) throws -> LabRecord? {
        let record=try records().first { $0.id==id }
        guard (record != nil)==existing,
              notebook == nil || record?.notebook == nil || record?.notebook == notebook else {
            throw LabError("这份草稿已变化，请从对应课件重新打开。")
        }
        try ensureAvailable(id,session:session,reserve:true)
        return record
    }

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cn.inkbridge.html-lab/Projects", isDirectory: true)
    }

    private nonisolated func path(_ id: String) throws -> URL {
        guard let uuid = UUID(uuidString: id),
              uuid.uuidString.lowercased() == id.lowercased() else { throw LabError("无效的项目编号。") }
        return root.appendingPathComponent(uuid.uuidString.lowercased()).appendingPathExtension("inklab")
    }

    private nonisolated func header(_ data: Data) throws -> LabRecord {
        guard let index = data.firstIndex(of: 10), index <= 4096 else { throw LabError("课件副本信息损坏。") }
        return try JSONDecoder().decode(LabRecord.self, from: data[..<index])
    }

    func list() throws -> [LabRecord] {
        try records()
    }

    func recentConversations(limit: Int = 4) throws -> [InkRecentConversation] {
        guard limit > 0 else { return [] }
        let records = try records()
        let occupied = windows.withLock { Set($0.owners.keys) }
        let candidates = records.lazy.filter { $0.notebook == nil && !occupied.contains($0.id) }.prefix(max(16, limit))
        var cache = [String: CachedConversation]()
        var rows = [InkRecentConversation]()
        for record in candidates {
            guard let url = try? path(record.id),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, size <= maxSize + 4097, let modified = info.contentModificationDate else { continue }
            if let entry = conversationCache[record.id], entry.updated == record.updated,
               entry.modified == modified, entry.size == size {
                cache[record.id] = entry
            } else {
                guard let snapshot = try? conversationSnapshot(at: url, size: size, record: record, requireUnlinked: true) else { continue }
                cache[record.id] = CachedConversation(updated: record.updated, modified: modified, size: size,
                                                       item: snapshot.latest(for: record))
            }
            if let row = cache[record.id]?.item { rows.append(row) }
        }
        conversationCache = cache
        // 打开旧草稿也会触发保存。按对话时间排序，避免它挤掉刚中断的对话。
        return Array(rows.sorted {
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            if $0.needsReview != $1.needsReview { return $0.needsReview }
            return $0.id < $1.id
        }.prefix(limit))
    }

    private func loadProjectIndex(for record: LabRecord) -> CachedProjectIndex? {
        guard let url = try? path(record.id),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, size <= maxSize + 4097, let modified = info.contentModificationDate else { return nil }
        if let entry = projectIndexCache[record.id], entry.updated == record.updated,
           entry.notebook == record.notebook, entry.revision == record.revision,
           entry.canvasNoteID == record.canvasNoteID, entry.modified == modified, entry.size == size {
            return entry
        }
        guard let snapshot = try? conversationSnapshot(at: url, size: size, record: record, requireUnlinked: false) else { return nil }
        let entry = CachedProjectIndex(
            updated: record.updated,
            notebook: record.notebook,
            revision: record.revision,
            canvasNoteID: record.canvasNoteID,
            modified: modified,
            size: size,
            chats: snapshot.indexedChats(for: record),
            resume: snapshot.resumeCandidate(for: record),
            hasPendingOrBuffer: snapshot.pending != nil || snapshot.buffer != nil,
            commitCount: snapshot.git.commits.count
        )
        projectIndexCache[record.id] = entry
        return entry
    }

    func allConversations(for session: UUID? = nil, notebook: String? = nil) throws -> [[String: Any]] {
        let visible = if let session { try projects(for: session, notebook: notebook) } else { try records() }
        let visibleIDs = Set(visible.map(\.id))
        var rows = [ConversationSnapshot.IndexedChat]()
        for record in visible {
            if let index = loadProjectIndex(for: record) {
                rows.append(contentsOf: index.chats)
            }
        }
        projectIndexCache = projectIndexCache.filter { visibleIDs.contains($0.key) }
        rows.sort {
            if $0.pinned != $1.pinned { return $0.pinned }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        return rows.map(\.dictionary)
    }

    func resumeTarget(for session: UUID, notebook: String? = nil, canvasNoteID: String? = nil) throws -> (id: String, chatID: String?)? {
        let allVisible = try projects(for: session, notebook: notebook)
        let visible = if let canvasNoteID {
            allVisible.filter { $0.canvasNoteID == canvasNoteID }
        } else {
            allVisible
        }
        guard !visible.isEmpty else { return nil }
        var candidates = [ConversationSnapshot.ResumeCandidate]()
        for record in visible {
            if let candidate = loadProjectIndex(for: record)?.resume {
                candidates.append(candidate)
            }
        }
        guard !candidates.isEmpty else { return nil }
        let best = candidates.sorted { lhs, rhs in
            if lhs.meaningful != rhs.meaningful { return lhs.meaningful }
            if lhs.hasNonArchivedChat != rhs.hasNonArchivedChat { return lhs.hasNonArchivedChat }
            if lhs.projectUpdated != rhs.projectUpdated { return lhs.projectUpdated > rhs.projectUpdated }
            if lhs.chatUpdated != rhs.chatUpdated { return lhs.chatUpdated > rhs.chatUpdated }
            return lhs.projectID < rhs.projectID
        }.first
        return best.map { ($0.projectID, $0.chatID) }
    }

    func updateConversation(id: String, chatID: String, action: String, changes: [String: Any],
                            session: UUID? = nil, notebook: String? = nil) throws {
        let normalizedID = id.lowercased()
        guard !chatID.isEmpty, chatID.utf8.count <= 160 else { throw LabError("无效的对话编号。") }
        try ensureAvailable(normalizedID, session: session, reserve: false, mustOwn: false)
        guard let record = try records().first(where: { $0.id == normalizedID }) else {
            throw LabError("找不到目标课件副本。")
        }
        if session != nil {
            guard notebook == nil || record.notebook == nil || record.notebook == notebook else {
                throw LabError("这份草稿已变化，请从对应课件重新打开。")
            }
        }
        let payloadText = try read(id: normalizedID)
        guard var raw = (try? JSONSerialization.jsonObject(with: Data(payloadText.utf8))) as? [String: Any],
              raw["format"] as? Int == 2, raw["id"] as? String == normalizedID,
              var git = raw["git"] as? [String: Any],
              var branches = git["branches"] as? [[String: Any]] else {
            throw LabError("课件副本格式不支持修改对话。")
        }
        let currentBranchName = git["current"] as? String
        func findBranchIndex() -> Int? {
            if let currentBranchName,
               let idx = branches.firstIndex(where: {
                   $0["name"] as? String == currentBranchName &&
                   (($0["workspace"] as? [String: Any])?["chats"] as? [[String: Any]])?.contains(where: { $0["id"] as? String == chatID }) == true
               }) {
                return idx
            }
            let matches = branches.indices.filter {
                ((branches[$0]["workspace"] as? [String: Any])?["chats"] as? [[String: Any]])?.contains(where: { $0["id"] as? String == chatID }) == true
            }
            return matches.count == 1 ? matches[0] : nil
        }
        guard let branchIndex = findBranchIndex(),
              var workspace = branches[branchIndex]["workspace"] as? [String: Any],
              var chats = workspace["chats"] as? [[String: Any]],
              let chatIndex = chats.firstIndex(where: { $0["id"] as? String == chatID }) else {
            throw LabError("找不到要修改的对话记录。")
        }
        switch action {
        case "patch":
            var chat = chats[chatIndex]
            for (key, value) in changes {
                switch key {
                case "name":
                    guard let s = value as? String else { throw LabError("无效的对话名称。") }
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { throw LabError("对话名称不能为空。") }
                    chat["name"] = String(trimmed.prefix(80))
                case "customName":
                    guard let b = value as? Bool else { throw LabError("无效的名称标记。") }
                    chat["customName"] = b
                case "pinned":
                    guard let b = value as? Bool else { throw LabError("无效的置顶状态。") }
                    chat["pinned"] = b
                case "archived":
                    guard let b = value as? Bool else { throw LabError("无效的归档状态。") }
                    chat["archived"] = b
                case "unread":
                    guard let b = value as? Bool else { throw LabError("无效的未读状态。") }
                    chat["unread"] = b
                case "folder":
                    guard let s = value as? String else { throw LabError("无效的文件夹名称。") }
                    chat["folder"] = String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
                default:
                    throw LabError("不支持修改此对话属性。")
                }
            }
            chats[chatIndex] = chat
            if (chat["archived"] as? Bool) == true, workspace["activeChat"] as? String == chatID {
                let remaining = chats.filter { ($0["archived"] as? Bool) != true }
                let newest = remaining.max { ($0["updatedAt"] as? Double ?? 0) < ($1["updatedAt"] as? Double ?? 0) }
                if let nextID = newest?["id"] as? String {
                    workspace["activeChat"] = nextID
                }
            }
        case "delete":
            chats.remove(at: chatIndex)
            if chats.isEmpty {
                let freshID = UUID().uuidString.lowercased()
                chats.append([
                    "id": freshID,
                    "name": "新对话",
                    "updatedAt": Date().timeIntervalSince1970 * 1000,
                    "pinned": false,
                    "archived": false,
                    "unread": false,
                    "folder": "",
                    "customName": false,
                    "items": [] as [[String: Any]]
                ])
                workspace["activeChat"] = freshID
            } else if workspace["activeChat"] as? String == chatID {
                let remaining = chats.filter { ($0["archived"] as? Bool) != true }
                let fallback = (remaining.isEmpty ? chats : remaining).max {
                    ($0["updatedAt"] as? Double ?? 0) < ($1["updatedAt"] as? Double ?? 0)
                }
                workspace["activeChat"] = fallback?["id"] as? String ?? chats[0]["id"]
            }
            if var pending = raw["pending"] as? [String: Any], pending["chatID"] as? String == chatID {
                pending.removeValue(forKey: "chatID")
                raw["pending"] = pending
            }
        default:
            throw LabError("不支持的对话操作。")
        }
        workspace["chats"] = chats
        branches[branchIndex]["workspace"] = workspace
        git["branches"] = branches
        raw["git"] = git
        let updatedPayload = try JSONSerialization.data(withJSONObject: raw, options: .withoutEscapingSlashes)
        guard updatedPayload.count <= maxSize else {
            throw LabError("副本超过大小限制。")
        }
        let url = try path(normalizedID)
        var data = try JSONEncoder().encode(record)
        data.append(10)
        data.append(updatedPayload)
        let bytes = data
        try purgedNotebooks.withLock { removed in
            if let linked = record.notebook, removed.contains(linked) { throw LabError("原笔记已删除。") }
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        invalidateCaches(for: normalizedID)
    }

    func stagedCoursewares() throws -> [InkStagedCourseware] {
        let unlinked = try records().filter { $0.notebook == nil }
        var cache = [String: CachedStaged]()
        var items = [InkStagedCourseware]()
        for record in unlinked {
            guard let url = try? path(record.id),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false,
                  let size = info.fileSize, size <= maxSize + 4097, let modified = info.contentModificationDate else { continue }
            if let entry = stagedCache[record.id], entry.updated == record.updated,
               entry.modified == modified, entry.size == size {
                cache[record.id] = entry
            } else {
                let summary: InkStagedCourseware?
                if let payload = try? read(id: record.id),
                   let snapshot = try? JSONDecoder().decode(FullBookSnapshot.self, from: Data(payload.utf8)),
                   let staged = try? snapshot.stagedCourseware(for: record) {
                    summary = staged
                } else {
                    summary = nil
                }
                cache[record.id] = CachedStaged(updated: record.updated, modified: modified, size: size, item: summary)
            }
            if let item = cache[record.id]?.item { items.append(item) }
        }
        stagedCache = cache
        return items.sorted {
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            return $0.id < $1.id
        }
    }

    func extractStagedHTML(id: String) throws -> (title: String, html: String) {
        let normalizedID = id.lowercased()
        try ensureAvailable(normalizedID, session: nil)
        guard let record = try records().first(where: { $0.id == normalizedID }) else {
            throw LabError("找不到这份暂存课件。")
        }
        guard record.notebook == nil else {
            throw LabError("这份课件已放入笔记。")
        }
        let payload = try read(id: normalizedID)
        let snapshot = try JSONDecoder().decode(FullBookSnapshot.self, from: Data(payload.utf8))
        guard snapshot.id == normalizedID else { throw LabError("课件副本编号不一致。") }
        let html = try snapshot.materializeHTML()
        let title = snapshot.extractedTitle(for: record, html: html)
        return (title: title, html: html)
    }

    func markStagedAsLinked(id: String, notebookID: UUID, html: String) throws {
        let normalizedID = id.lowercased()
        let owner = notebookID.uuidString.lowercased()
        try ensureAvailable(normalizedID, session: nil)
        let url = try path(normalizedID)
        let props = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard props.isSymbolicLink == false, (props.fileSize ?? 0) <= maxSize + 4097 else {
            throw LabError("副本大小异常。")
        }
        let rawData = try Data(contentsOf: url)
        let record = try header(rawData)
        guard record.id == normalizedID, let newline = rawData.firstIndex(of: 10) else {
            throw LabError("无法读取这个课件副本。")
        }
        if let existingNotebook = record.notebook, existingNotebook != owner {
            throw LabError("这份课件已关联到其他笔记。")
        }
        let digest = SHA256.hash(data: Data(html.utf8)).map { String(format: "%02x", $0) }.joined()
        let updatedRecord = LabRecord(
            id: normalizedID,
            name: record.name,
            updated: Date().timeIntervalSince1970 * 1000,
            notebook: owner,
            revision: digest,
            canvasNoteID: record.canvasNoteID
        )
        var data = try JSONEncoder().encode(updatedRecord)
        data.append(10)
        data.append(rawData[(newline + 1)...])
        let bytes = data
        try purgedNotebooks.withLock { removed in
            if removed.contains(owner) { throw LabError("原笔记已删除。") }
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        invalidateCaches(for: normalizedID)
    }

    func deleteStagedCourseware(id: String) throws {
        let normalizedID = id.lowercased()
        try ensureAvailable(normalizedID, session: nil)
        guard let record = try records().first(where: { $0.id == normalizedID }) else {
            throw LabError("找不到这份暂存课件。")
        }
        guard record.notebook == nil else {
            throw LabError("已放入笔记的课件不能作为暂存草稿删除。")
        }
        try FileManager.default.removeItem(at: path(normalizedID))
        invalidateCaches(for: normalizedID)
        windows.withLock { $0.owners[normalizedID] = nil }
    }

    private func conversationSnapshot(at url: URL, size: Int, record: LabRecord, requireUnlinked: Bool) throws -> ConversationSnapshot? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let first = try file.read(upToCount: 4097), let newline = first.firstIndex(of: 10),
              let current = try? header(first), current.id == record.id,
              (requireUnlinked ? current.notebook == nil : current.notebook == record.notebook),
              current.updated == record.updated, size - newline - 1 <= maxSize else { return nil }
        let payloadSize = size - newline - 1
        let page = 64 * 1024
        // 旧版与当前版本都先写 git、pending、buffer，然后写源码、素材和空 messages。
        // 只对符合此布局的长文件跳过大字段，其他布局按完整 JSON 解码并限制读取量。
        let tail = Data(#"],"messages":[]}"#.utf8)
        var compact = false
        if payloadSize > page {
            try file.seek(toOffset: UInt64(size - tail.count))
            compact = try file.read(upToCount: tail.count) == tail
        }
        try file.seek(toOffset: UInt64(newline + 1))
        var data = Data()
        let buffer = Data(#","buffer":"#.utf8)
        let sources = Data(#","sources":["#.utf8)
        // 单个分支的工作区上限为 4 MiB，书架不在打开时遍历整份 Git 历史和所有图片。
        let budget = min(payloadSize, 8 * 1024 * 1024)
        while data.count < budget {
            let start = max(0, data.count - 64)
            guard let chunk = try file.read(upToCount: min(page, budget - data.count)), !chunk.isEmpty else { return nil }
            data.append(chunk)
            if compact, let marker = data.range(of: buffer, in: start..<data.endIndex),
               let end = data.range(of: sources, in: marker.upperBound..<data.endIndex) {
                let index = String(decoding: data[marker.upperBound..<end.lowerBound], as: UTF8.self)
                if index == "null" || Int(index) != nil {
                    data.removeSubrange(end.lowerBound...)
                    data.append(0x7d)
                    return try JSONDecoder().decode(ConversationSnapshot.self, from: data)
                }
            }
        }
        guard data.count == payloadSize else { return nil }
        let snapshot = try JSONDecoder().decode(ConversationSnapshot.self, from: data)
        guard let count = snapshot.sources?.count, count > 0, snapshot.urls != nil,
              snapshot.git.commits.allSatisfy({ (0..<count).contains($0.source) }) else { return nil }
        return snapshot
    }

    private nonisolated func records() throws -> [LabRecord] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)
        let records: [LabRecord] = urls.compactMap { url in
            guard url.pathExtension == "inklab", (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard let slice = try? file.read(upToCount: 4097),
                  let record = try? header(slice), record.id == url.deletingPathExtension().lastPathComponent else { return nil }
            return record
        }
        return records.sorted { $0.updated > $1.updated }
    }

    func read(id: String) throws -> String {
        let url = try path(id)
        let props = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard props.isSymbolicLink == false, (props.fileSize ?? 0) <= maxSize + 4097 else { throw LabError("副本大小异常。") }
        let data = try Data(contentsOf: url)
        guard try header(data).id == id, let i = data.firstIndex(of: 10),
              let payload = String(data: data[(i+1)...], encoding: .utf8) else { throw LabError("无法读取这个课件副本。") }
        return payload
    }

    func save(id: String, name: String, payload: String, linkedTo notebook:String? = nil, revision:String? = nil, canvasNoteID:String? = nil, session:UUID? = nil) throws -> LabRecord {
        try ensureAvailable(id.lowercased(),session:session,mustOwn:true)
        let url = try path(id)
        guard !payload.isEmpty, payload.utf8.count <= maxSize, !name.isEmpty, name.utf8.count <= 600 else {
            throw LabError("副本过大或文件名过长，请先导出当前 HTML。")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let record = LabRecord(id:id.lowercased(), name:name, updated:Date().timeIntervalSince1970 * 1000,
                               notebook:notebook,revision:revision,canvasNoteID:canvasNoteID)
        var data = try JSONEncoder().encode(record)
        data.append(10)
        data.append(contentsOf: payload.utf8)
        let bytes = data
        try purgedNotebooks.withLock { removed in
            if let notebook, removed.contains(notebook) { throw LabError("原笔记已删除。") }
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
        invalidateCaches(for: record.id)
        return record
    }

    func delete(id:String, session:UUID?=nil, notebook:String?=nil) throws {
        try ensureAvailable(id.lowercased(),session:session)
        if session != nil {
            guard let record=try records().first(where:{$0.id==id}) else {
                throw LabError("这份草稿已变化，请从对应课件重新打开。")
            }
            if record.notebook != nil && record.notebook != notebook {
                throw LabError(notebook == nil ? "已放入笔记的课件草稿不能在此删除。" : "这份草稿已变化，请从对应课件重新打开。")
            }
        }
        try FileManager.default.removeItem(at:path(id))
        invalidateCaches(for: id)
        windows.withLock { $0.owners[id.lowercased()]=nil }
    }

    nonisolated func removeProjects(for notebook: UUID) throws {
        let owner = notebook.uuidString.lowercased()
        _ = purgedNotebooks.withLock { $0.insert(owner) }
        var failed = false
        for record in try records() where record.notebook == owner {
            do { try FileManager.default.removeItem(at: path(record.id)) }
            catch { failed = true }
        }
        if failed { throw LabError("部分 AI 编辑草稿未能删除。") }
    }

    // Only editor preferences and user-created prompt snippets, never model credentials.
    func preferences(_ value:String?=nil, session:UUID?=nil) throws -> String {
        let file=root.appendingPathComponent(".workshop-preferences.json")
        let maxBytes=1024*1024
        func object(_ data:Data) throws -> [String:Any] {
            guard data.count<=maxBytes,
                  let dict=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else {
                throw LabError("无法读取偏好设置或已超出 1 MiB。")
            }
            // Ignore legacy run limits on load and omit them on the next save.
            var cleaned = dict
            cleaned["steps"] = nil
            if var harness = cleaned["harness"] as? [String: Any], harness.removeValue(forKey: "peerSteps") != nil {
                cleaned["harness"] = harness
            }
            return cleaned
        }
        var data=Data("{}".utf8)
        if FileManager.default.fileExists(atPath:file.path) {
            let info=try file.resourceValues(forKeys:[.isSymbolicLinkKey,.fileSizeKey])
            guard info.isSymbolicLink==false,(info.fileSize ?? 0)<=maxBytes else { throw LabError("偏好设置文件异常。") }
            data=try Data(contentsOf:file)
        }
        var current=try object(data)
        if let value {
            let allowed:Set<String>=["context","memory","turns","vision","efforts","presets","suggest","webEngine","permission","online","chatAccess","harness","dockSide","autoSyncCanvas","autoSyncBoundHTML","autoCompact","compactThreshold","webDownload"]
            let patch=try object(Data(value.utf8))
            guard Set(patch.keys).isSubset(of:allowed) else {throw LabError("无法保存未知偏好设置。")}
            var previous=current
            if let session {
                guard let baseline=windows.withLock({$0.preferences[session]}) else { throw LabError("课件编辑已关闭。") }
                if !baseline.isEmpty {previous=try object(baseline)}
            }
            // 不同窗口改动不同偏好时合并；同一偏好若发生冲突，保留已落盘内容。
            for (key,new) in patch {
                if let saved=current[key] as? NSObject, !saved.isEqual(new), !saved.isEqual(previous[key]) {
                    if let old=previous[key] as? NSObject,old.isEqual(new) {continue}
                    throw LabError("另一窗口已修改同一设置，请重新打开课件后再保存。")
                }
                current[key]=new
            }
        }
        data=try JSONSerialization.data(withJSONObject:current,options:.withoutEscapingSlashes)
        guard data.count<=maxBytes else {throw LabError("偏好设置超过 1 MiB，请精简后重试。")}
        if value != nil {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            try data.write(to:file,options:[.atomic,.completeFileProtectionUnlessOpen])
        }
        let snapshot=data
        if let session {windows.withLock { if $0.preferences[session] != nil { $0.preferences[session]=snapshot } }}
        return String(decoding:data,as:UTF8.self)
    }
}
