import Foundation

/// 统一 AI 服务商池向编程工坊暴露的只读配置摘要（绝不包含原始密钥）。
public struct InkAuthoringModelProfileSummary: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let provider: String
    public let baseURL: String
    public let defaultModel: String
    public let cachedModels: [String]
    public let auth: String
    public let hasKey: Bool

    public init(
        id: String,
        name: String,
        provider: String,
        baseURL: String,
        defaultModel: String,
        cachedModels: [String] = [],
        auth: String = "auto",
        hasKey: Bool = false
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.cachedModels = cachedModels
        self.auth = auth
        self.hasKey = hasKey
    }

    var dictionary: [String: Any] {
        [
            "id": id,
            "name": name,
            "provider": provider,
            "baseURL": baseURL,
            "defaultModel": defaultModel,
            "cachedModels": cachedModels,
            "auth": auth,
            "hasKey": hasKey
        ]
    }
}

/// 墨页主应用向内置编程工坊注入的统一 AI 模型池桥接协议。
@MainActor
public protocol InkAuthoringModelProvider: AnyObject {
    func loadAuthoringConnectionFields() -> [String: Any]?
    func loadCriticConnectionFields() -> [String: Any]?
    func listUnifiedProfiles() -> [InkAuthoringModelProfileSummary]
    func selectUnifiedProfile(role: String, profileID: String, model: String?) throws -> [String: Any]
    func saveAuthoringConnectionFields(_ fields: [String: Any]) throws
    func openUnifiedAISettings()
}

/// 笔记画布双通道快照（视觉 JPEG Data URL + 结构化 OCR/几何/DOM JSON）。
public struct InkCanvasSnapshotPayload: Sendable {
    public let revision: String
    public let kind: String
    public let pageIndex: Int
    public let pageCount: Int
    public let scope: String
    public let imageDataURL: String?
    public let structuredJSON: String

    public init(
        revision: String,
        kind: String,
        pageIndex: Int,
        pageCount: Int,
        scope: String,
        imageDataURL: String?,
        structuredJSON: String
    ) {
        self.revision = revision
        self.kind = kind
        self.pageIndex = pageIndex
        self.pageCount = pageCount
        self.scope = scope
        self.imageDataURL = imageDataURL
        self.structuredJSON = structuredJSON
    }
}

/// 笔记页/章节列表摘要，供开发 AI 浏览多页笔记与带手写记号的章节。
public struct InkCanvasPageSummary: Sendable, Codable, Equatable {
    public let pageIndex: Int
    public let title: String
    public let isBoard: Bool
    public let hasInk: Bool
    public let textPreview: String
    public let sceneKey: String?

    public init(
        pageIndex: Int,
        title: String,
        isBoard: Bool,
        hasInk: Bool,
        textPreview: String,
        sceneKey: String? = nil
    ) {
        self.pageIndex = pageIndex
        self.title = title
        self.isBoard = isBoard
        self.hasInk = hasInk
        self.textPreview = textPreview
        self.sceneKey = sceneKey
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = [
            "pageIndex": pageIndex,
            "title": title,
            "isBoard": isBoard,
            "hasInk": hasInk,
            "textPreview": textPreview
        ]
        if let sceneKey { result["sceneKey"] = sceneKey }
        return result
    }
}

/// 从笔记画布导入的贴图素材数据。
public struct InkCanvasImportedImage: Sendable {
    public let name: String
    public let mime: String
    public let dataBase64: String

    public init(name: String, mime: String, dataBase64: String) {
        self.name = name
        self.mime = mime
        self.dataBase64 = dataBase64
    }
}

/// 纸张笔记、无限白板或 HTML 课件向编程工坊暴露的实时画布读取协议。
@MainActor
public protocol InkAuthoringCanvasProvider: AnyObject {
    var canvasNoteID: UUID { get }
    var canvasNoteTitle: String { get }
    var canvasKind: String { get }
    func readNoteCanvas(scope: String, pageIndex: Int?, includeImage: Bool, includeOCR: Bool, includeShapes: Bool) async throws -> InkCanvasSnapshotPayload
    func listNotePages() async throws -> [InkCanvasPageSummary]
    func importNoteImage(itemID: String) async throws -> InkCanvasImportedImage
}

/// 编程工坊的宿主呈现形态：全屏独立覆盖或笔记右侧分屏面板。
public enum InkAuthoringPresentationMode: String, Sendable {
    case fullScreen
    case embeddedSplit
}

/// 主界面书架上每篇本地离线 HTML 课件的只读摘要，映射为 Harness 左侧的「1 HTML = 1 项目文件夹」。
public struct InkAuthoringShelfCourseSummary: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let entryFileName: String
    public let subjectID: UUID?
    public let subjectName: String?
    public let modifiedAt: Double
    public let hasInk: Bool
    public let isMultiFilePackage: Bool

    public init(
        id: UUID,
        title: String,
        entryFileName: String,
        subjectID: UUID? = nil,
        subjectName: String? = nil,
        modifiedAt: Double,
        hasInk: Bool = false,
        isMultiFilePackage: Bool = false
    ) {
        self.id = id
        self.title = title
        self.entryFileName = entryFileName
        self.subjectID = subjectID
        self.subjectName = subjectName
        self.modifiedAt = modifiedAt
        self.hasInk = hasInk
        self.isMultiFilePackage = isMultiFilePackage
    }

    public var notebookIDString: String {
        id.uuidString.lowercased()
    }
}

/// 墨页主应用书架向内置编程工坊暴露的受控「HTML 项目文件夹」读写协议。
/// 网页端绝不接触任何物理文件路径，所有读写均通过 `notebookID` 经由原生安全层校验。
@MainActor
public protocol InkAuthoringLibraryProvider: AnyObject {
    /// 列出主界面所有活跃的本地离线 HTML 课件（不含废纸篓与未归档局域网实时 URL）。
    func listShelfHTMLCourses() -> [InkAuthoringShelfCourseSummary]
    /// 列出当前处于废纸篓中的 HTML 课件 UUID，用于区分暂删与永久移除，避免误降级绑定关系。
    func trashedShelfHTMLCourseIDs() -> Set<UUID>
    /// 按 `notebookID` 动态读取原 HTML 源码、SHA-256 revision、入口/资源目录与笔迹元数据。
    func loadShelfHTMLDocument(notebookID: UUID) async throws -> InkAuthoringDocument
    /// 原位覆盖更新指定 HTML 笔记（保留 UUID、同包素材与全部手写笔迹，并写入回退备份），
    /// 同时热刷新当前打开该笔记的窗口；返回更新后的最新文档快照。
    func overwriteShelfHTML(
        notebookID: UUID,
        html: String,
        expectedRevision: String?
    ) async throws -> InkAuthoringDocument
    /// 仅当用户显式选择「另存为新笔记副本」或「暂存课件首次放入书架」时创建新 HTML 笔记，返回新建文档快照。
    func createShelfHTML(
        title: String,
        html: String,
        copyingPackageFrom sourceNotebookID: UUID?,
        subjectID: UUID?
    ) async throws -> InkAuthoringDocument
    /// 读取指定 HTML 笔记上一次原位覆盖前的回退备份。
    func loadPreviousShelfHTML(notebookID: UUID) async throws -> String?
}

public extension InkAuthoringLibraryProvider {
    func trashedShelfHTMLCourseIDs() -> Set<UUID> { [] }
    /// 可选桥接：将编程工坊生成的 `.pdf` 直接导入墨页书架作为可手写 PDF 笔记。
    /// 返回新建笔记 UUID；返回 `nil` 时由工坊自动降级到系统导出/分享面板。
    func importShelfPDF(title: String, data: Data, subjectID: UUID?) async throws -> UUID? { nil }
}

/// 供宿主可选监听的 PDF 放入书架广播通知（userInfo 含 `title: String`、`data: Data`）。
public enum InkAuthoringPDFBridge {
    public static let importToShelfNotification = Notification.Name("InkBridgeAuthoring.ImportPDFToShelf")
}

/// 神经网络语音转文字实时事件（原生语音识别链路 → Harness Web 对话输入框）。
public struct InkAuthoringVoiceInputEvent: Sendable, Equatable {
    public let recording: Bool
    public let text: String
    public let isFinal: Bool
    public let level: Double
    public let engine: String
    public let error: String?

    public init(
        recording: Bool,
        text: String = "",
        isFinal: Bool = false,
        level: Double = 0,
        engine: String = "unavailable",
        error: String? = nil
    ) {
        self.recording = recording
        self.text = text
        self.isFinal = isFinal
        self.level = level
        self.engine = engine
        self.error = error
    }

    public var dictionary: [String: Any] {
        var result: [String: Any] = [
            "recording": recording,
            "text": text,
            "isFinal": isFinal,
            "level": level,
            "engine": engine
        ]
        if let error, !error.isEmpty {
            result["error"] = error
        }
        return result
    }
}

/// 墨页主应用向内置编程工坊注入的神经网络语音转文字提供器协议。
@MainActor
public protocol InkAuthoringVoiceInputProvider: AnyObject {
    func startVoiceInput(
        locale: String,
        onUpdate: @escaping @MainActor @Sendable (InkAuthoringVoiceInputEvent) -> Void
    ) async throws -> InkAuthoringVoiceInputEvent
    func stopVoiceInput() async -> InkAuthoringVoiceInputEvent
    func cancelVoiceInput()
    func voiceInputStatus() async -> InkAuthoringVoiceInputEvent
}

/// 音频/视频音轨离线语音转写结果（由主应用注入的端侧 SherpaSenseVoiceEngine / SFSpeechRecognizer 返回）。
public struct InkAuthoringAudioTranscriptionResult: Sendable, Equatable {
    public let transcript: String
    public let engine: String
    public let durationSec: Double?
    public let error: String?

    public init(
        transcript: String,
        engine: String,
        durationSec: Double? = nil,
        error: String? = nil
    ) {
        self.transcript = transcript
        self.engine = engine
        self.durationSec = durationSec
        self.error = error
    }
}

/// 墨页主应用向内置编程工坊注入的端侧音视频语音转写桥接协议。
@MainActor
public protocol InkAuthoringMediaDecoderProvider: AnyObject {
    func transcribeAudioFile(at url: URL, locale: String) async throws -> InkAuthoringAudioTranscriptionResult
}

@MainActor
enum AuthoringBridgeHub {
    static weak var fallbackModelProvider: (any InkAuthoringModelProvider)?
    static weak var fallbackVoiceInputProvider: (any InkAuthoringVoiceInputProvider)?
    static weak var fallbackMediaDecoderProvider: (any InkAuthoringMediaDecoderProvider)?
    static let unifiedModelConfigDidChange = Notification.Name("InkBridgeAuthoring.UnifiedModelConfigDidChange")

    static var activeModelProvider: (any InkAuthoringModelProvider)? {
        #if os(iOS)
        return InkAuthoringViewController.sharedModelProvider ?? fallbackModelProvider
        #else
        return fallbackModelProvider
        #endif
    }

    static var activeVoiceInputProvider: (any InkAuthoringVoiceInputProvider)? {
        #if os(iOS)
        return InkAuthoringViewController.sharedVoiceInputProvider ?? fallbackVoiceInputProvider
        #else
        return fallbackVoiceInputProvider
        #endif
    }

    static var activeMediaDecoderProvider: (any InkAuthoringMediaDecoderProvider)? {
        #if os(iOS)
        return InkAuthoringViewController.sharedMediaDecoderProvider ?? fallbackMediaDecoderProvider
        #else
        return fallbackMediaDecoderProvider
        #endif
    }
}
