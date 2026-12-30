import CoreGraphics
import Foundation
import InkBridgeKit
import UIKit

// MARK: - 单笔记多历史对话冻结契约类型

/// 笔记级 AI 历史对话所属文档类型。
public enum NoteAIConversationKind: String, Codable, Hashable, Sendable {
    case htmlCourseware
    case paperNotebook
}

/// 单轮提问或整条对话在原笔记中的精确位置锚点（用于点击跳回原页或 HTML 章节）。
public struct NoteAIConversationAnchor: Codable, Hashable, Sendable {
    public let sceneKey: String?
    public let pageIndex: Int?
    public let pageUUID: UUID?
    public let layerKey: String?

    public init(
        sceneKey: String? = nil,
        pageIndex: Int? = nil,
        pageUUID: UUID? = nil,
        layerKey: String? = nil
    ) {
        self.sceneKey = sceneKey
        self.pageIndex = pageIndex
        self.pageUUID = pageUUID
        self.layerKey = layerKey
    }

    private enum CodingKeys: String, CodingKey {
        case sceneKey, pageIndex, pageUUID, layerKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sceneKey = try c.decodeIfPresent(String.self, forKey: .sceneKey)
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex)
        pageUUID = try c.decodeIfPresent(UUID.self, forKey: .pageUUID)
        layerKey = try c.decodeIfPresent(String.self, forKey: .layerKey)
    }

    public var displayBadge: String? {
        if let pageIndex {
            return "第 \(pageIndex + 1) 页"
        }
        let rawScene = sceneKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLayer = layerKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (rawScene?.isEmpty == false) ? rawScene : rawLayer
        if let effectiveKey, !effectiveKey.isEmpty {
            if effectiveKey == HTMLCoursewareDocument.defaultSceneKey {
                return "主课件页"
            }
            if effectiveKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
                return "全局黑板"
            }
            let cleaned = effectiveKey
                .replacingOccurrences(of: "slide:", with: "幻灯片 ")
                .replacingOccurrences(of: "draft:", with: "草稿 · ")
                .replacingOccurrences(of: "modal:", with: "弹窗 · ")
                .replacingOccurrences(of: "nav:", with: "")
                .replacingOccurrences(of: "hash:", with: "")
                .replacingOccurrences(of: "heading:", with: "")
                .replacingOccurrences(of: "explicit:", with: "")
                .replacingOccurrences(of: "__tab:", with: " · ")
            let trimmed = cleaned.removingPercentEncoding ?? cleaned
            return trimmed.count > 16 ? String(trimmed.prefix(16)) + "…" : trimmed
        }
        return nil
    }
}

// MARK: - 索引条目、对话轮次与线程持久化模型

/// `index.json` 中的轻量单条对话摘要（供抽屉快速列表、置顶排序与全文检索）。
public struct NoteAIConversationSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var noteID: UUID
    public var title: String
    public var customName: String?
    public var pinned: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var anchor: NoteAIConversationAnchor?
    public var turnCount: Int
    public var snippet: String
    /// 供本地全文检索的压缩关键词索引（不展示在 UI 上）。
    public var searchableText: String
    /// 关联的实时讲题检查点记录标识（存在时历史抽屉可直接触发「继续讲解」）。
    public var latestLessonRecordID: UUID?
    /// 最近一次讲题检查点摘要。
    public var latestLessonCheckpointSummary: String?

    public init(
        id: UUID,
        noteID: UUID,
        title: String,
        customName: String? = nil,
        pinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        anchor: NoteAIConversationAnchor? = nil,
        turnCount: Int = 0,
        snippet: String = "",
        searchableText: String = "",
        latestLessonRecordID: UUID? = nil,
        latestLessonCheckpointSummary: String? = nil
    ) {
        self.id = id
        self.noteID = noteID
        self.title = title
        self.customName = customName
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.anchor = anchor
        self.turnCount = turnCount
        self.snippet = snippet
        self.searchableText = searchableText
        self.latestLessonRecordID = latestLessonRecordID
        self.latestLessonCheckpointSummary = latestLessonCheckpointSummary
    }

    public var displayTitle: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名对话" : trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case id, noteID, title, customName, pinned, createdAt, updatedAt, anchor, turnCount, snippet, searchableText
        case latestLessonRecordID, latestLessonCheckpointSummary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        noteID = try c.decode(UUID.self, forKey: .noteID)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "未命名对话"
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        anchor = try c.decodeIfPresent(NoteAIConversationAnchor.self, forKey: .anchor)
        turnCount = try c.decodeIfPresent(Int.self, forKey: .turnCount) ?? 0
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet) ?? ""
        searchableText = try c.decodeIfPresent(String.self, forKey: .searchableText) ?? ""
        latestLessonRecordID = try c.decodeIfPresent(UUID.self, forKey: .latestLessonRecordID)
        latestLessonCheckpointSummary = try c.decodeIfPresent(String.self, forKey: .latestLessonCheckpointSummary)
    }
}

/// 持久化在 `threads/<threadID>.json` 中的单轮问答与识别结果。
public struct NoteAIConversationTurn: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var question: String
    public var taskMode: AITaskMode
    public var captureKindRaw: String
    public var anchor: NoteAIConversationAnchor?
    public var captureRectInViewport: CGRect
    public var captureRectInContent: CGRect
    /// 相对于笔记对话目录的压缩 JPEG 路径（例如 `snapshots/<turnID>.jpg`）。
    public var snapshotFileName: String?
    public var analysisResult: AIAnalysisResult
    public var renderedHTML: String
    public var renderedPinHTML: String
    public var elapsedSeconds: Double?
    public var cardTheme: AIMathCardTheme
    /// 关联的实时讲题持久化记录 ID（向后兼容旧 JSON，默认 `nil`）。
    public var lessonRecordID: UUID?
    /// 最近一次讲题检查点的公开摘要（向后兼容旧 JSON，默认 `nil`）。
    public var lessonCheckpointSummary: String?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        question: String,
        taskMode: AITaskMode,
        captureKindRaw: String,
        anchor: NoteAIConversationAnchor? = nil,
        captureRectInViewport: CGRect = .zero,
        captureRectInContent: CGRect = .zero,
        snapshotFileName: String? = nil,
        analysisResult: AIAnalysisResult,
        renderedHTML: String,
        renderedPinHTML: String,
        elapsedSeconds: Double? = nil,
        cardTheme: AIMathCardTheme = .light,
        lessonRecordID: UUID? = nil,
        lessonCheckpointSummary: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.question = question
        self.taskMode = taskMode
        self.captureKindRaw = captureKindRaw
        self.anchor = anchor
        self.captureRectInViewport = captureRectInViewport
        self.captureRectInContent = captureRectInContent
        self.snapshotFileName = snapshotFileName
        self.analysisResult = analysisResult
        self.renderedHTML = renderedHTML
        self.renderedPinHTML = renderedPinHTML
        self.elapsedSeconds = elapsedSeconds
        self.cardTheme = cardTheme
        self.lessonRecordID = lessonRecordID
        self.lessonCheckpointSummary = lessonCheckpointSummary
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, question, taskMode, captureKindRaw, anchor
        case captureRectInViewport, captureRectInContent
        case snapshotFileName, analysisResult, renderedHTML, renderedPinHTML
        case elapsedSeconds, cardTheme
        case lessonRecordID, lessonCheckpointSummary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        taskMode = try c.decodeIfPresent(AITaskMode.self, forKey: .taskMode) ?? .concise
        captureKindRaw = try c.decodeIfPresent(String.self, forKey: .captureKindRaw) ?? "handwrittenExpression"
        anchor = try c.decodeIfPresent(NoteAIConversationAnchor.self, forKey: .anchor)
        captureRectInViewport = try c.decodeIfPresent(CGRect.self, forKey: .captureRectInViewport) ?? .zero
        captureRectInContent = try c.decodeIfPresent(CGRect.self, forKey: .captureRectInContent) ?? .zero
        snapshotFileName = try c.decodeIfPresent(String.self, forKey: .snapshotFileName)
        analysisResult = try c.decode(AIAnalysisResult.self, forKey: .analysisResult)
        renderedHTML = try c.decodeIfPresent(String.self, forKey: .renderedHTML) ?? ""
        renderedPinHTML = try c.decodeIfPresent(String.self, forKey: .renderedPinHTML) ?? ""
        elapsedSeconds = try c.decodeIfPresent(Double.self, forKey: .elapsedSeconds)
        cardTheme = try c.decodeIfPresent(AIMathCardTheme.self, forKey: .cardTheme) ?? .light
        lessonRecordID = try c.decodeIfPresent(UUID.self, forKey: .lessonRecordID)
        lessonCheckpointSummary = try c.decodeIfPresent(String.self, forKey: .lessonCheckpointSummary)
    }
}

/// 单篇笔记内的一条完整多轮对话线程。
public struct NoteAIConversationThread: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var noteID: UUID
    public var kind: NoteAIConversationKind
    public var title: String
    public var customName: String?
    public var pinned: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var anchor: NoteAIConversationAnchor?
    public var turns: [NoteAIConversationTurn]

    public init(
        id: UUID = UUID(),
        noteID: UUID,
        kind: NoteAIConversationKind,
        title: String,
        customName: String? = nil,
        pinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        anchor: NoteAIConversationAnchor? = nil,
        turns: [NoteAIConversationTurn] = []
    ) {
        self.id = id
        self.noteID = noteID
        self.kind = kind
        self.title = title
        self.customName = customName
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.anchor = anchor
        self.turns = turns
    }

    public var displayTitle: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "新对话" : trimmed
    }

    /// 供追问时传给 AI 模型的最近多轮上下文摘要（最多保留最近 4 轮，严格控制长度）。
    public func recentContextDigest(maxTurns: Int = 4, maxChars: Int = 1400) -> String? {
        guard !turns.isEmpty else { return nil }
        let slice = turns.suffix(max(1, maxTurns))
        var lines: [String] = []
        for (offset, turn) in slice.enumerated() {
            let round = turns.count - slice.count + offset + 1
            var pieces: [String] = []
            let q = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { pieces.append("问：\(q)") }
            let rec = turn.analysisResult.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rec.isEmpty { pieces.append("识别：\(rec)") }
            let ans = turn.analysisResult.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ans.isEmpty { pieces.append("结论：\(ans)") }
            let sum = turn.analysisResult.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sum.isEmpty { pieces.append("要点：\(sum)") }
            if !pieces.isEmpty {
                lines.append("第\(round)轮：\(pieces.joined(separator: "；"))")
            }
        }
        guard !lines.isEmpty else { return nil }
        let joined = lines.joined(separator: "\n")
        if joined.count <= maxChars { return joined }
        return String(joined.suffix(maxChars))
    }

    public func makeSummary() -> NoteAIConversationSummary {
        let latest = turns.last
        let rawSnippet: String = {
            if let latest {
                let sum = latest.analysisResult.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sum.isEmpty { return sum }
                let ans = latest.analysisResult.finalAnswerLatex.trimmingCharacters(in: .whitespacesAndNewlines)
                if !ans.isEmpty { return ans }
                let rec = latest.analysisResult.recognizedExpression.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rec.isEmpty { return rec }
                return latest.question
            }
            return ""
        }()
        let latestLessonTurn = turns.last(where: { $0.lessonRecordID != nil })
        let searchableParts: [String] = turns.flatMap { turn in
            [
                turn.question,
                turn.analysisResult.recognizedExpression,
                turn.analysisResult.finalAnswerLatex,
                turn.analysisResult.summary,
                turn.analysisResult.plotSpec?.title ?? "",
                turn.lessonCheckpointSummary ?? "",
                turn.anchor?.displayBadge ?? ""
            ]
        }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var searchable = searchableParts.joined(separator: " ")
        if searchable.count > 2000 {
            searchable = String(searchable.prefix(2000))
        }
        return NoteAIConversationSummary(
            id: id,
            noteID: noteID,
            title: title,
            customName: customName,
            pinned: pinned,
            createdAt: createdAt,
            updatedAt: updatedAt,
            anchor: latest?.anchor ?? anchor,
            turnCount: turns.count,
            snippet: String(rawSnippet.prefix(120)),
            searchableText: searchable,
            latestLessonRecordID: latestLessonTurn?.lessonRecordID,
            latestLessonCheckpointSummary: latestLessonTurn?.lessonCheckpointSummary
        )
    }
}

/// 抽屉中按「置顶 + 时间区间」分组展示的分组键。
public enum NoteAIConversationSectionKind: Int, CaseIterable, Identifiable, Sendable {
    case pinned = 0
    case today = 1
    case yesterday = 2
    case thisWeek = 3
    case earlier = 4

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .pinned: return "置顶"
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .thisWeek: return "近 7 天"
        case .earlier: return "更早"
        }
    }
}

public struct NoteAIConversationSection: Identifiable, Sendable {
    public let kind: NoteAIConversationSectionKind
    public let items: [NoteAIConversationSummary]
    public var id: Int { kind.rawValue }
}

private struct NoteAIConversationIndexFile: Codable {
    var version: Int = 1
    var noteID: UUID
    var kind: NoteAIConversationKind
    var conversations: [NoteAIConversationSummary]
}

// MARK: - NoteAIConversationStore（单笔记独立磁盘持久化 + 50MB 截图 LRU 清理）

/// 单笔记多历史对话磁盘存储仓库：
/// - 目录结构：
///   - `index.json`（轻量列表，驱动抽屉瞬间打开与全文搜索）
///   - `threads/<threadID>.json`（完整多轮分析结果与离线 HTML）
///   - `snapshots/<turnID>.jpg`（压缩 JPEG 截图，默认单笔记 50MB LRU 自动清理）
final class NoteAIConversationStore: Sendable {
    static let defaultMaxScreenshotBytes: Int = 50 * 1024 * 1024
    static let defaultMaxImageDimension: CGFloat = 1600
    static let defaultTargetJPEGBytes: Int = 420 * 1024

    let noteID: UUID
    let kind: NoteAIConversationKind
    let rootDirectory: URL
    let maxScreenshotBytes: Int

    var indexFileURL: URL {
        rootDirectory.appendingPathComponent("index.json", isDirectory: false)
    }

    var threadsDirectoryURL: URL {
        rootDirectory.appendingPathComponent("threads", isDirectory: true)
    }

    var snapshotsDirectoryURL: URL {
        rootDirectory.appendingPathComponent("snapshots", isDirectory: true)
    }

    init(
        noteID: UUID,
        kind: NoteAIConversationKind,
        storageDirectory: URL,
        maxScreenshotBytes: Int = NoteAIConversationStore.defaultMaxScreenshotBytes
    ) {
        self.noteID = noteID
        self.kind = kind
        self.rootDirectory = storageDirectory
        self.maxScreenshotBytes = max(1024, maxScreenshotBytes)
    }

    func threadFileURL(for threadID: UUID) -> URL {
        threadsDirectoryURL.appendingPathComponent("\(threadID.uuidString.lowercased()).json", isDirectory: false)
    }

    func snapshotFileURL(relativeFileName: String) -> URL {
        let clean = relativeFileName
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")
        return rootDirectory.appendingPathComponent(clean, isDirectory: false)
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: threadsDirectoryURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: snapshotsDirectoryURL, withIntermediateDirectories: true)
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - 列表读取与排序分组

    func loadIndex() -> [NoteAIConversationSummary] {
        let fm = FileManager.default
        if fm.fileExists(atPath: indexFileURL.path),
           let data = try? Data(contentsOf: indexFileURL),
           let index = try? makeDecoder().decode(NoteAIConversationIndexFile.self, from: data) {
            return Self.sortedSummaries(index.conversations)
        }
        // 索引缺失或损坏时自动从 threads/*.json 无损重建
        let rebuilt = rebuildIndexFromDiskThreads()
        if !rebuilt.isEmpty {
            try? saveIndex(rebuilt)
        }
        return rebuilt
    }

    func loadThread(id: UUID) -> NoteAIConversationThread? {
        let url = threadFileURL(for: id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(NoteAIConversationThread.self, from: data)
    }

    func loadAllThreads() -> [NoteAIConversationThread] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: threadsDirectoryURL, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = makeDecoder()
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(NoteAIConversationThread.self, from: data)
            }
            .sorted { lhs, rhs in
                if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    private func rebuildIndexFromDiskThreads() -> [NoteAIConversationSummary] {
        Self.sortedSummaries(loadAllThreads().map { $0.makeSummary() })
    }

    private func saveIndex(_ summaries: [NoteAIConversationSummary]) throws {
        try ensureDirectories()
        let file = NoteAIConversationIndexFile(
            version: 1,
            noteID: noteID,
            kind: kind,
            conversations: Self.sortedSummaries(summaries)
        )
        let data = try makeEncoder().encode(file)
        try data.write(to: indexFileURL, options: .atomic)
    }

    private func saveThread(_ thread: NoteAIConversationThread) throws {
        try ensureDirectories()
        let data = try makeEncoder().encode(thread)
        try data.write(to: threadFileURL(for: thread.id), options: .atomic)
    }

    static func sortedSummaries(_ items: [NoteAIConversationSummary]) -> [NoteAIConversationSummary] {
        items.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    static func groupSummaries(
        _ items: [NoteAIConversationSummary],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [NoteAIConversationSection] {
        let sorted = sortedSummaries(items)
        var buckets: [NoteAIConversationSectionKind: [NoteAIConversationSummary]] = [:]
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let startOfWeek = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfYesterday

        for item in sorted {
            let section: NoteAIConversationSectionKind
            if item.pinned {
                section = .pinned
            } else if item.updatedAt >= startOfToday {
                section = .today
            } else if item.updatedAt >= startOfYesterday {
                section = .yesterday
            } else if item.updatedAt >= startOfWeek {
                section = .thisWeek
            } else {
                section = .earlier
            }
            buckets[section, default: []].append(item)
        }

        return NoteAIConversationSectionKind.allCases.compactMap { kind in
            guard let list = buckets[kind], !list.isEmpty else { return nil }
            return NoteAIConversationSection(kind: kind, items: list)
        }
    }

    // MARK: - 写入、追问追加与管理动作

    @discardableResult
    func appendTurn(
        _ turn: NoteAIConversationTurn,
        toThreadID threadID: UUID?,
        suggestedTitle: String,
        snapshotImageData: Data?
    ) throws -> (thread: NoteAIConversationThread, index: [NoteAIConversationSummary]) {
        try ensureDirectories()

        var storedTurn = turn
        var savedRelativeFile: String?
        if let snapshotImageData, !snapshotImageData.isEmpty {
            let compressed = Self.compressSnapshotJPEG(
                from: snapshotImageData,
                maxDimension: Self.defaultMaxImageDimension,
                maxBytes: Self.defaultTargetJPEGBytes
            )
            let fileName = "snapshots/\(storedTurn.id.uuidString.lowercased()).jpg"
            let fileURL = snapshotFileURL(relativeFileName: fileName)
            try compressed.write(to: fileURL, options: .atomic)
            storedTurn.snapshotFileName = fileName
            savedRelativeFile = fileName
        }

        var thread: NoteAIConversationThread
        if let threadID, let existing = loadThread(id: threadID) {
            thread = existing
        } else {
            let resolvedTitle = suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            thread = NoteAIConversationThread(
                id: threadID ?? UUID(),
                noteID: noteID,
                kind: kind,
                title: resolvedTitle.isEmpty ? "AI 对话" : resolvedTitle,
                createdAt: storedTurn.createdAt,
                updatedAt: storedTurn.createdAt,
                anchor: storedTurn.anchor,
                turns: []
            )
        }

        if thread.turns.isEmpty {
            let resolvedTitle = suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolvedTitle.isEmpty {
                thread.title = resolvedTitle
            }
            if thread.anchor == nil {
                thread.anchor = storedTurn.anchor
            }
        }
        thread.turns.append(storedTurn)
        thread.updatedAt = storedTurn.createdAt
        if let turnAnchor = storedTurn.anchor {
            thread.anchor = turnAnchor
        }

        try saveThread(thread)

        var summaries = loadIndex()
        let summary = thread.makeSummary()
        if let existingIdx = summaries.firstIndex(where: { $0.id == thread.id }) {
            summaries[existingIdx] = summary
        } else {
            summaries.insert(summary, at: 0)
        }
        summaries = Self.sortedSummaries(summaries)
        try saveIndex(summaries)

        _ = pruneScreenshotsIfNeeded(protectingFileName: savedRelativeFile)
        return (thread, summaries)
    }

    /// 将实时讲题检查点关联到指定对话线程/轮次（不伪造识别结果，不破坏既有分析字段）。
    @discardableResult
    func attachLessonCheckpoint(
        recordID: UUID,
        summary: String?,
        toThreadID threadID: UUID,
        turnID: UUID? = nil
    ) throws -> [NoteAIConversationSummary] {
        guard var thread = loadThread(id: threadID), !thread.turns.isEmpty else {
            return loadIndex()
        }
        let targetIndex: Int = {
            if let turnID, let idx = thread.turns.firstIndex(where: { $0.id == turnID }) {
                return idx
            }
            return thread.turns.count - 1
        }()
        thread.turns[targetIndex].lessonRecordID = recordID
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            thread.turns[targetIndex].lessonCheckpointSummary = String(summary.prefix(200))
        }
        thread.updatedAt = Date()
        try saveThread(thread)

        var summaries = loadIndex()
        let updatedSummary = thread.makeSummary()
        if let idx = summaries.firstIndex(where: { $0.id == thread.id }) {
            summaries[idx] = updatedSummary
        } else {
            summaries.insert(updatedSummary, at: 0)
        }
        summaries = Self.sortedSummaries(summaries)
        try saveIndex(summaries)
        return summaries
    }

    @discardableResult
    func renameThread(id: UUID, customName: String?) throws -> [NoteAIConversationSummary] {
        let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil

        if var thread = loadThread(id: id) {
            thread.customName = normalized
            try saveThread(thread)
        }
        var summaries = loadIndex()
        if let idx = summaries.firstIndex(where: { $0.id == id }) {
            summaries[idx].customName = normalized
            summaries = Self.sortedSummaries(summaries)
            try saveIndex(summaries)
        }
        return summaries
    }

    @discardableResult
    func setPinned(id: UUID, pinned: Bool) throws -> [NoteAIConversationSummary] {
        if var thread = loadThread(id: id) {
            thread.pinned = pinned
            try saveThread(thread)
        }
        var summaries = loadIndex()
        if let idx = summaries.firstIndex(where: { $0.id == id }) {
            summaries[idx].pinned = pinned
            summaries = Self.sortedSummaries(summaries)
            try saveIndex(summaries)
        }
        return summaries
    }

    @discardableResult
    func deleteThread(id: UUID) throws -> [NoteAIConversationSummary] {
        let fm = FileManager.default
        if let thread = loadThread(id: id) {
            for turn in thread.turns {
                if let snap = turn.snapshotFileName {
                    try? fm.removeItem(at: snapshotFileURL(relativeFileName: snap))
                }
            }
        }
        let threadURL = threadFileURL(for: id)
        if fm.fileExists(atPath: threadURL.path) {
            try fm.removeItem(at: threadURL)
        }
        var summaries = loadIndex()
        summaries.removeAll { $0.id == id }
        summaries = Self.sortedSummaries(summaries)
        try saveIndex(summaries)
        return summaries
    }

    /// 关键词全文搜索（同时匹配标题、自定义名称、摘要、公式与各轮问答索引，大小写与空白不敏感）。
    func search(query: String, in cachedSummaries: [NoteAIConversationSummary]? = nil) -> [NoteAIConversationSummary] {
        let all = cachedSummaries ?? loadIndex()
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map { String($0).lowercased() }
        guard !tokens.isEmpty else { return Self.sortedSummaries(all) }

        let matched = all.filter { item in
            let haystack = [
                item.displayTitle,
                item.title,
                item.snippet,
                item.searchableText,
                item.anchor?.displayBadge ?? ""
            ].joined(separator: " ").lowercased()
            if tokens.allSatisfy({ haystack.contains($0) }) {
                return true
            }
            // 对历史索引未包含全部轮次文本的老记录回退读取线程原文
            if let thread = loadThread(id: item.id) {
                let fullText = thread.turns.map {
                    "\($0.question) \($0.analysisResult.recognizedExpression) \($0.analysisResult.finalAnswerLatex) \($0.analysisResult.summary) \($0.analysisResult.steps.map(\.explanation).joined(separator: " "))"
                }.joined(separator: " ").lowercased()
                return tokens.allSatisfy { fullText.contains($0) }
            }
            return false
        }
        return Self.sortedSummaries(matched)
    }

    // MARK: - 截图读取与 50MB LRU 清理

    func loadSnapshotData(relativeFileName: String) -> Data? {
        let url = snapshotFileURL(relativeFileName: relativeFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // 更新访问/修改时间戳作为 LRU 热度信号，保证最近查看的对话截图最后被回收
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func totalScreenshotBytes() -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: snapshotsDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        return urls.reduce(0) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + size
        }
    }

    /// 按最近最少使用（文件 mtime 升序）淘汰旧截图，确保单笔记截图总体积不超过 `maxScreenshotBytes`（默认 50MB）。
    @discardableResult
    func pruneScreenshotsIfNeeded(protectingFileName: String? = nil) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: snapshotsDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        struct Entry {
            let url: URL
            let relativeName: String
            let size: Int
            let modifiedAt: Date
        }

        var entries: [Entry] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return Entry(
                url: url,
                relativeName: "snapshots/\(url.lastPathComponent)",
                size: values?.fileSize ?? 0,
                modifiedAt: values?.contentModificationDate ?? .distantPast
            )
        }

        var totalBytes = entries.reduce(0) { $0 + $1.size }
        guard totalBytes > maxScreenshotBytes else { return 0 }

        entries.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
            return lhs.relativeName < rhs.relativeName
        }

        var evicted = 0
        for entry in entries where totalBytes > maxScreenshotBytes {
            if let protectingFileName, entry.relativeName == protectingFileName {
                continue
            }
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
                evicted += 1
            }
        }
        return evicted
    }

    // MARK: - 高清 JPEG 压缩（最长边 <= 1600px，目标 <= 420KB）

    static func compressSnapshotJPEG(
        from rawData: Data,
        maxDimension: CGFloat = defaultMaxImageDimension,
        maxBytes: Int = defaultTargetJPEGBytes
    ) -> Data {
        guard let image = UIImage(data: rawData) else { return rawData }
        return compressUIImageToJPEG(image, maxDimension: maxDimension, maxBytes: maxBytes) ?? rawData
    }

    static func compressUIImageToJPEG(
        _ image: UIImage,
        maxDimension: CGFloat = defaultMaxImageDimension,
        maxBytes: Int = defaultTargetJPEGBytes
    ) -> Data? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let maxSide = max(pixelWidth, pixelHeight)
        let targetImage: UIImage
        if maxSide > maxDimension && maxSide > 1 {
            let ratio = maxDimension / maxSide
            let targetSize = CGSize(
                width: max(1, (pixelWidth * ratio).rounded()),
                height: max(1, (pixelHeight * ratio).rounded())
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            targetImage = UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: targetSize))
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            targetImage = image
        }

        let qualities: [CGFloat] = [0.84, 0.72, 0.60, 0.48, 0.36]
        var smallest: Data?
        for q in qualities {
            if let data = targetImage.jpegData(compressionQuality: q) {
                smallest = data
                if data.count <= maxBytes {
                    return data
                }
            }
        }
        return smallest
    }
}
