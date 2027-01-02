import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
import InkBridgeAuthoring
import InkBridgeKit
import Observation
import PencilKit
import SwiftData
import UIKit

// MARK: - InkColor <-> UIColor 桥接

extension InkColor {
    var uiColor: UIColor {
        UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    init(uiColor: UIColor) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        let resolved = uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        if !resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            var white: CGFloat = 0
            if resolved.getWhite(&white, alpha: &a) {
                r = white
                g = white
                b = white
            }
        }
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }
}

// MARK: - 书架分组（分隔线 Divider / 主题 Subject）

/// 经典 Notability 风格一级分组：分隔线（Divider）。
struct CoursewareDivider: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var isExpanded: Bool
    var sortOrder: Int
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        isExpanded: Bool = true,
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

/// 经典 Notability 风格二级分组：主题（Subject），可归属于某个分隔线，也可关联 OwlLuna 原生 `FolderRecord`。
struct CoursewareSubject: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var dividerId: UUID?
    var name: String
    var colorHex: String
    var iconName: String
    var sortOrder: Int
    var createdAt: Date
    /// 与 OwlLuna 原生 SwiftData `FolderRecord.id` 的可选双向关联，便于统一书架展示纸张/PDF 与 HTML 课件。
    var linkedFolderID: UUID?

    init(
        id: UUID = UUID(),
        dividerId: UUID? = nil,
        name: String,
        colorHex: String = "#1E78FF",
        iconName: String = "folder",
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        linkedFolderID: UUID? = nil
    ) {
        self.id = id
        self.dividerId = dividerId
        self.name = name
        self.colorHex = colorHex
        self.iconName = iconName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.linkedFolderID = linkedFolderID
    }
}

// MARK: - HTML 课件元数据模型

/// 本地持久化的一份交互式 HTML 课件条目（支持单 `.html`、ZIP 解包目录与局域网实时 URL）。
struct HTMLCoursewareItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    /// 废纸篓只改变目录状态，原课件包、批注及缩略图在恢复前仍保留。
    var deletedAt: Date? = nil
    var title: String
    var subjectId: UUID?
    var dividerId: UUID?
    var kind: NoteDocumentType
    /// 本地入口 HTML 文件 URL（`.htmlBundle` 时有效；加载时会自动按当前沙盒目录重锚定防路径漂移）。
    var entryFileURL: URL?
    /// 课件解包目录 URL（用于 `WKWebView.loadFileURL(_:allowingReadAccessTo:)` 授权目录读取）。
    var bundleDirectoryURL: URL?
    /// 相对于 `packagesRootURL` 的包目录名（用于跨升级容器 UUID 变化时恢复 `entryFileURL`）。
    var packageDirectoryName: String?
    /// 相对于包根目录的入口 HTML 路径。
    var entryRelativePath: String?
    /// 局域网实时课件地址（`.htmlLiveURL` 时有效；离线归档后仍可保留来源 URL）。
    var liveURL: URL?
    var createdAt: Date
    var modifiedAt: Date
    var isFavorite: Bool
    var thumbnailData: Data?
    var activeSceneKey: String
    var isGlobalBlackboardActive: Bool
    var extractedFileCount: Int
    var totalBytes: Int64
    /// 首次落笔锚定时锁定的参考 CSS 视口宽度（供 Stage Manager / 分屏窗口化 `pageZoom` 零漂移使用）。
    var referenceViewportWidth: Double?

    init(
        id: UUID = UUID(),
        title: String,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil,
        kind: NoteDocumentType,
        entryFileURL: URL? = nil,
        bundleDirectoryURL: URL? = nil,
        packageDirectoryName: String? = nil,
        entryRelativePath: String? = nil,
        liveURL: URL? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        isFavorite: Bool = false,
        thumbnailData: Data? = nil,
        activeSceneKey: String = HTMLCoursewareDocument.defaultSceneKey,
        isGlobalBlackboardActive: Bool = false,
        extractedFileCount: Int = 1,
        totalBytes: Int64 = 0,
        referenceViewportWidth: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.subjectId = subjectId
        self.dividerId = dividerId
        self.kind = kind
        self.entryFileURL = entryFileURL
        self.bundleDirectoryURL = bundleDirectoryURL
        self.packageDirectoryName = packageDirectoryName
        self.entryRelativePath = entryRelativePath
        self.liveURL = liveURL
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.isFavorite = isFavorite
        self.thumbnailData = thumbnailData
        self.activeSceneKey = activeSceneKey
        self.isGlobalBlackboardActive = isGlobalBlackboardActive
        self.extractedFileCount = extractedFileCount
        self.totalBytes = totalBytes
        self.referenceViewportWidth = referenceViewportWidth
    }

    /// 解析当前沙盒内真实可读的课件包目录（容错容器 UUID 变更）。
    func resolvedBundleDirectoryURL(packagesRoot: URL) -> URL? {
        if let dirName = packageDirectoryName, !dirName.isEmpty {
            let candidate = packagesRoot.appending(path: dirName, directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
        }
        if let stored = bundleDirectoryURL, FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)) {
            return stored
        }
        return entryFileURL?.deletingLastPathComponent()
    }

    /// 解析当前沙盒内真实可读的入口 HTML 文件 URL。
    func resolvedEntryFileURL(packagesRoot: URL) -> URL? {
        if let bundle = resolvedBundleDirectoryURL(packagesRoot: packagesRoot),
           let rel = entryRelativePath, !rel.isEmpty {
            let candidate = bundle.appending(path: rel)
            if FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
        }
        if let stored = entryFileURL, FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)) {
            return stored
        }
        return nil
    }
}

// MARK: - 统一书架文档视图模型（兼容纸张/PDF 笔记与 HTML 课件）

/// 供 `ios-ui` 书架无缝呈现的统一文档条目，兼容 OwlLuna 原生纸张/PDF 笔记与墨页 HTML 互动课件。
struct UnifiedShelfDocument: Identifiable, Hashable, Sendable {
    enum Source: Hashable, Sendable {
        case nativeNotebook(notebookID: UUID)
        case htmlCourseware(HTMLCoursewareItem)
    }

    var id: UUID
    var title: String
    var documentType: NoteDocumentType
    var subjectId: UUID?
    var dividerId: UUID?
    var folderID: UUID?
    var createdAt: Date
    var modifiedAt: Date
    var isFavorite: Bool
    var pageCount: Int
    var thumbnailData: Data?
    var source: Source

    var isHTML: Bool { documentType.isHTMLBased }
    var isNativeNotebook: Bool {
        if case .nativeNotebook = source { return true }
        return false
    }

    var htmlItem: HTMLCoursewareItem? {
        if case .htmlCourseware(let item) = source { return item }
        return nil
    }

    var nativeNotebookID: UUID? {
        if case .nativeNotebook(let notebookID) = source { return notebookID }
        return nil
    }
}

/// 统一书架排序维度。
enum UnifiedShelfSortOrder: String, Codable, Hashable, Sendable, CaseIterable {
    case modifiedDescending
    case createdDescending
    case titleAscending
}

/// 顶栏局域网图标右下角指示圆点的视觉状态语义。
enum LANServiceVisualStatus: String, Hashable, Sendable {
    /// 服务正常运行且存在可用局域网 IP（翠绿色）
    case running
    /// 正在接收或向同伴批量发送文件（蓝色脉冲）
    case transferring
    /// 服务出错或开启但无可用局域网连接（红色）
    case error
    /// 服务已关闭（浅灰色）
    case stopped

    var accessibilityDescription: String {
        switch self {
        case .running: return "局域网服务运行正常"
        case .transferring: return "正在进行局域网传输"
        case .error: return "局域网连接异常"
        case .stopped: return "局域网服务已关闭"
        }
    }
}

/// 统一导入返回值（自动区分 HTML 课件与导入 OwlLuna 书库的 PDF 讲义）。
enum CoursewareImportOutcome: Sendable {
    case htmlCourseware(HTMLCoursewareItem)
    case nativePDFNotebook(notebookID: UUID, title: String)
    case standalonePDFPackage(ImportedCoursewarePackage)
}

// MARK: - 多窗口图层保存通知、冲突结果与局域网 PDF 校验错误

extension Notification.Name {
    /// 某个 HTML 课件的单个 `sceneKey` 图层成功写入磁盘后发出，供多窗口热刷新未编辑窗口。
    static let inkBridgeSceneLayerDidSave = Notification.Name("InkBridgeSceneLayerDidSaveNotification")
    /// 某个 HTML 课件的入口 HTML 被 Harness 原位覆盖更新后发出，供已打开的课件工作台与书架热刷新。
    static let inkBridgeCoursewareHTMLDidUpdate = Notification.Name("InkBridgeCoursewareHTMLDidUpdateNotification")
    /// 永久删除写入书架后，仅通知本仓库对应 UUID 的工坊清理工作副本。移至废纸篓不发送。
    static let inkBridgeDidPurgeAuthoringData = Notification.Name("InkBridgeDidPurgeAuthoringData")
}

/// 场景图层保存状态。
enum SceneLayerSaveStatus: String, Sendable, Hashable {
    case saved
    case conflict
    case failed
}

/// 场景图层落盘结果（含状态、最新版本号、多窗口冲突备份信息与错误原因）。
struct SceneLayerSaveResult: Sendable, Hashable {
    var itemID: UUID
    var sceneKey: String
    var savedRevision: Int
    var didDetectConflict: Bool
    var conflictBackupURL: URL?
    var status: SceneLayerSaveStatus
    var errorMessage: String?

    var didSucceed: Bool { status == .saved }

    init(
        itemID: UUID,
        sceneKey: String,
        savedRevision: Int,
        didDetectConflict: Bool,
        conflictBackupURL: URL?,
        status: SceneLayerSaveStatus? = nil,
        errorMessage: String? = nil
    ) {
        self.itemID = itemID
        self.sceneKey = sceneKey
        self.savedRevision = savedRevision
        self.didDetectConflict = didDetectConflict
        self.conflictBackupURL = conflictBackupURL
        if let status {
            self.status = status
        } else {
            self.status = didDetectConflict ? .conflict : .saved
        }
        self.errorMessage = errorMessage
    }
}

/// 局域网与书架导入专用错误（用于阻止损坏/受保护 PDF 落入 HTML 课件库，以及在目录损坏只读保护期间拒绝无法持久化的导入）。
enum CoursewareLANImportError: Error, LocalizedError, Sendable {
    case invalidPDF(String)
    case pdfLibraryUnavailable
    case catalogReadOnlySuspended(String)

    var errorDescription: String? {
        switch self {
        case .invalidPDF(let detail):
            return "无效或无法打开的 PDF 文件：\(detail)"
        case .pdfLibraryUnavailable:
            return "PDF 书库尚未就绪，无法导入收到的 PDF 讲义。"
        case .catalogReadOnlySuspended(let detail):
            return "目录处于损坏保护只读态（\(detail)），已拒绝本次写入/导入，请先在书架恢复或验证备份后再重试。"
        }
    }
}

// MARK: - 按 sceneKey 隔离存储的磁盘载荷

private struct SceneLayerMetadataRecord: Codable {
    var sceneKey: String
    var sceneTitle: String?
    var sourceSceneIdentity: String?
    var layerSchemaVersion: Int?
    var tapes: [TapeAnnotation]
    var textBoxes: [TextAnnotation]
    // 旧版尚未写入 AI 卡片或便签，缺少该字段不代表整层损坏。
    var pinnedAICards: [PinnedAICard]?
    var stickyNotes: [StickyNoteAnnotation]? = nil
    var scrollAnchors: [String: HTMLScrollAnchor]? = nil
    var drawingByteCount: Int? = nil
    var lastScrollOffset: CGPoint
    var updatedAt: Date
    var revision: Int?

    var readableRevision: Int {
        guard let revision, revision > 0, revision < Int.max else { return 1 }
        return revision
    }
}

struct CoursewareCatalogSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = CoursewareCatalogSnapshot.currentSchemaVersion
    var dividers: [CoursewareDivider]
    var subjects: [CoursewareSubject]
    var items: [HTMLCoursewareItem]
    var favoriteToolBar: FavoriteToolBarCollection?
    var dismissedLibraryFolderIDs: Set<UUID>?
}

// MARK: - CoursewareStore 主仓库

/// 墨页（InkBridge）HTML 互动课件库、按 `sceneKey` 隔离批注存储、局域网 `FlyingFox` 接收服务与统一书架数据源。
@MainActor
@Observable
final class CoursewareStore {
    static let shared = CoursewareStore()
    @ObservationIgnored var purgeAuthoringProjects: (@MainActor (UUID) throws -> Void)?

    // MARK: 可观察书架与分组状态

    private(set) var items: [HTMLCoursewareItem] = []
    private(set) var trashedItems: [HTMLCoursewareItem] = []
    /// 每次 HTML 课件原位覆写或新入库成功后递增，驱动书架封面与修改时间即时刷新。
    private(set) var authoringUpdateRevision: Int = 0
    private(set) var dividers: [CoursewareDivider] = []
    private(set) var subjects: [CoursewareSubject] = []
    /// 用户显式删除的主题所关联的原生 `FolderRecord.id`（防止重启同步时已删除主题复活，且不误删原生文件夹与笔记）。
    private(set) var dismissedLibraryFolderIDs: Set<UUID> = []
    /// 目录读取/解析失败时的可读错误描述（非 nil 时 UI 应提示用户重试或备份后重建）。
    private(set) var catalogLoadError: String?
    /// 当 `catalog.json` 读取或版本校验失败时暂停一切自动保存与生命周期落盘，保护原文件字节不被覆盖。
    private(set) var isCatalogSaveSuspended: Bool = false
    /// 目录解析失败时生成的原件只读备份路径（`catalog.backup.<timestamp>.json`）。
    private(set) var catalogBackupFileURL: URL?
    /// 最近一次离线归档成功但存在缺失子资源时的相对/绝对 URL 清单（空数组表示全部子资源完整落盘）。
    private(set) var lastArchiveMissingSubresources: [String] = []
    /// 左侧 Notability 收藏笔条（最多 12 槽）统一持久化状态，供 `ios-ui` 与画布共享。
    var favoriteToolBar: FavoriteToolBarCollection = FavoriteToolBarCollection() {
        didSet {
            guard !isHydratingCatalog, favoriteToolBar != oldValue else { return }
            scheduleCatalogSave()
        }
    }

    // MARK: 局域网接收服务状态（FlyingFox + Bonjour 同伴发现）

    private(set) var isLANServerRunning: Bool = false
    private(set) var isLANTransferring: Bool = false
    private(set) var lanServerPort: UInt16 = 8421
    private(set) var lanAccessURLs: [String] = []
    private(set) var lanLastError: String?
    private(set) var lanReceivedCount: Int = 0
    private(set) var lastReceivedCourseware: HTMLCoursewareItem?
    /// 同局域网 Bonjour 设备发现与点对点批量互传服务。
    let lanDiscoveryService = LANPeerDiscoveryService()
    /// 最近一次批量转移到「AI 制作课件」的上下文摘要（供跨界面衔接）。
    private(set) var pendingBatchAuthoringSummary: String?

    /// 供顶栏局域网图标右下角圆点直接绑定的四态语义状态。
    var lanVisualStatus: LANServiceVisualStatus {
        if isLANTransferring { return .transferring }
        if lanLastError != nil { return .error }
        if isLANServerRunning {
            let hasRealLAN = LANNetworkHelper.preferredLANIPv4Address() != nil
            return hasRealLAN ? .running : .error
        }
        return .stopped
    }

    /// 供扫码与电脑端浏览器输入的首选局域网地址（例如 `http://192.168.1.24:8421`）。
    var primaryLANURL: String? {
        lanAccessURLs.first
    }

    // MARK: 回调钩子（供 ios-ui 实时刷新书架或弹出 Toast）

    @ObservationIgnored var onCoursewareImported: ((HTMLCoursewareItem) -> Void)?
    @ObservationIgnored var onPDFNotebookImported: ((UUID, String) -> Void)?
    @ObservationIgnored weak var attachedLibraryStore: LibraryStore?

    // MARK: 存储根目录与内部组件

    let rootURL: URL
    let packagesRootURL: URL
    let annotationsRootURL: URL
    let thumbnailsRootURL: URL
    let catalogFileURL: URL
    let importer: CoursewareArchiveImporter

    @ObservationIgnored private var lanServer: LANReceiverServer?
    @ObservationIgnored private var lanServerDesiredRunning: Bool = false
    @ObservationIgnored private var preferredLANPort: UInt16 = 8421
    @ObservationIgnored private var catalogSaveTask: Task<Void, Never>?
    @ObservationIgnored private var sceneSaveTasks: [SceneSaveTaskKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var sceneSaveTaskTokens: [SceneSaveTaskKey: UUID] = [:]
    @ObservationIgnored private var isHydratingCatalog: Bool = false
    @ObservationIgnored private var archivingItemIDs: Set<UUID> = []
    @ObservationIgnored private var authoringOrigins: [UUID: CoursewareAuthoringLocation] = [:]
    @ObservationIgnored private var sceneRevisions: [String: Int] = [:]
    @ObservationIgnored private var unreadableDrawingKeys: Set<String> = []
    @ObservationIgnored private var openEditors: [UUID: EditorRegistration] = [:]
    @ObservationIgnored private var htmlVisibleTextCache: [UUID: (modifiedAt: Date, text: String)] = [:]

    private struct EditorRegistration {
        weak var owner: AnyObject?
        let itemID: UUID
        let flush: @MainActor () -> Bool
    }

    func registerEditor(_ owner: AnyObject, itemID: UUID, sessionID: UUID, flush: @escaping @MainActor () -> Bool) {
        openEditors = openEditors.filter { $0.value.owner != nil }
        openEditors[sessionID] = EditorRegistration(owner: owner, itemID: itemID, flush: flush)
    }

    func unregisterEditor(sessionID: UUID) {
        openEditors.removeValue(forKey: sessionID)
    }

    func flushForBackup() throws {
        guard !isCatalogSaveSuspended else { throw CocoaError(.fileReadCorruptFile) }
        for editor in openEditors.values where editor.owner != nil {
            guard editor.flush() else { throw CocoaError(.fileWriteUnknown) }
        }
        guard sceneSaveTasks.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try writeCatalogSnapshotAtomicallyAndVerify(catalogSnapshot())
    }
    @ObservationIgnored nonisolated(unsafe) private var lifecycleObservers: [NSObjectProtocol] = []

    private enum CatalogLoadOutcome {
        case loaded
        case missingFile
        case failed
    }

    /// 场景防抖保存任务三元组去重键：按 `(itemID, sceneKey, editorSessionID)` 隔离不同窗口会话，互不取消对方防抖写入（修复 N15）。
    private struct SceneSaveTaskKey: Hashable {
        let itemID: UUID
        let sceneKey: String
        let editorSessionID: UUID?
    }

    init(rootURL: URL? = nil) {
        let base = rootURL
            ?? StorageRoot.live.url.appending(path: "InkBridgeCourseware", directoryHint: .isDirectory)
        self.rootURL = base
        self.packagesRootURL = base.appending(path: "Packages", directoryHint: .isDirectory)
        self.annotationsRootURL = base.appending(path: "Annotations", directoryHint: .isDirectory)
        self.thumbnailsRootURL = base.appending(path: "Thumbnails", directoryHint: .isDirectory)
        self.catalogFileURL = base.appending(path: "catalog.json")
        self.importer = CoursewareArchiveImporter(storageRootURL: packagesRootURL)

        ensureDirectoriesExist()
        let loadOutcome = loadCatalogFromDisk()
        if loadOutcome == .missingFile {
            seedDefaultGroupsIfNeeded()
        }
        installAppLifecycleObservers()
    }

    deinit {
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - 局域网接收服务（FlyingFox，自动处理退后台断开与回前台重启）

    /// 启动嵌入式 `FlyingFox` HTTP 课件接收服务并暴露局域网访问 URL 列表。
    @discardableResult
    func startLANServer(port: UInt16 = 8421, deviceName: String? = nil) async -> Bool {
        preferredLANPort = port
        lanServerDesiredRunning = true
        lanLastError = nil

        if let existing = lanServer, await existing.isRunning {
            let urls = await existing.accessURLStrings
            let bound = await existing.boundPort ?? port
            isLANServerRunning = true
            lanServerPort = bound
            lanAccessURLs = urls
            return true
        }

        let resolvedDevice = deviceName ?? UIDevice.current.name
        let subjectNames = currentSubjectNamesForLAN()
        let config = LANReceiverConfiguration(
            port: port,
            deviceName: resolvedDevice,
            subjects: subjectNames,
            storageRootURL: packagesRootURL
        )

        let server = LANReceiverServer(
            configuration: config,
            importer: importer,
            onCoursewareReceived: { [weak self] package in
                guard let self else { return }
                try await self.handleReceivedLANPackage(package)
            }
        )

        do {
            let boundPort = try await server.start()
            let urls = await server.accessURLStrings
            self.lanServer = server
            self.lanServerPort = boundPort
            self.lanAccessURLs = urls
            self.isLANServerRunning = true
            self.lanLastError = nil
            self.lanDiscoveryService.startAdvertising(deviceName: resolvedDevice, port: boundPort)
            InkBridgeDiagnosticLogger.shared.log(.lan, action: "server.start", detail: "port=\(boundPort) urls=\(urls.count)")
            return true
        } catch {
            // 若默认端口被占用，自动回退一次随机空闲端口（port = 0）确保开箱可用
            if port != 0 {
                let fallbackConfig = LANReceiverConfiguration(
                    port: 0,
                    deviceName: resolvedDevice,
                    subjects: subjectNames,
                    storageRootURL: packagesRootURL
                )
                let fallbackServer = LANReceiverServer(
                    configuration: fallbackConfig,
                    importer: importer,
                    onCoursewareReceived: { [weak self] package in
                        guard let self else { return }
                        try await self.handleReceivedLANPackage(package)
                    }
                )
                if let fallbackPort = try? await fallbackServer.start() {
                    let urls = await fallbackServer.accessURLStrings
                    self.lanServer = fallbackServer
                    self.lanServerPort = fallbackPort
                    self.lanAccessURLs = urls
                    self.isLANServerRunning = true
                    self.lanLastError = nil
                    self.lanDiscoveryService.startAdvertising(deviceName: resolvedDevice, port: fallbackPort)
                    InkBridgeDiagnosticLogger.shared.log(.lan, action: "server.start.fallback", detail: "port=\(fallbackPort)")
                    return true
                }
            }
            self.lanLastError = "启动局域网接收服务失败：\(error.localizedDescription)"
            self.isLANServerRunning = false
            self.lanAccessURLs = []
            InkBridgeDiagnosticLogger.shared.log(.error, action: "server.start.failed", detail: error.localizedDescription)
            return false
        }
    }

    /// 主动停止局域网接收服务（用户关闭开关时调用）。
    func stopLANServer() async {
        lanServerDesiredRunning = false
        lanDiscoveryService.stopAdvertising()
        await suspendLANServerForLifecycle()
        InkBridgeDiagnosticLogger.shared.log(.lan, action: "server.stop")
    }

    /// 刷新当前局域网 IP 与可用 URL 列表（例如切换 Wi-Fi 后调用）。
    func refreshLANAccessURLs() async {
        guard let server = lanServer, await server.isRunning else {
            lanAccessURLs = []
            isLANServerRunning = false
            return
        }
        lanAccessURLs = await server.accessURLStrings
    }

    /// 将当前主题列表同步给 `LANReceiverServer`，电脑端网页选择器即时生效。
    func syncSubjectsToLANServer() async {
        guard let server = lanServer else { return }
        await server.updateSubjects(currentSubjectNamesForLAN())
    }

    /// 生成局域网发送台访问二维码（离线纯 CoreImage，无外网依赖）。
    func makeLANQRCodeImage(size: CGFloat = 220) -> UIImage? {
        guard let urlString = primaryLANURL, let data = urlString.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(size / extent.width, size / extent.height)
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func suspendLANServerForLifecycle() async {
        let server = lanServer
        lanServer = nil
        isLANServerRunning = false
        lanAccessURLs = []
        lanDiscoveryService.stopAdvertising()
        if let server {
            await server.stop()
        }
    }

    private func restartLANServerIfWanted() async {
        guard lanServerDesiredRunning else { return }
        if let server = lanServer, await server.isRunning {
            lanAccessURLs = await server.accessURLStrings
            isLANServerRunning = true
            return
        }
        _ = await startLANServer(port: preferredLANPort)
    }

    private func installAppLifecycleObservers() {
        let center = NotificationCenter.default
        let bgToken = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 退后台前立即落盘目录并优雅释放监听套接字，避免 iOS 杀进程或句柄失效
                self.flushCatalogNow()
                if self.isLANServerRunning {
                    await self.suspendLANServerForLifecycle()
                }
            }
        }
        let fgToken = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.restartLANServerIfWanted()
            }
        }
        let activeToken = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.restartLANServerIfWanted()
            }
        }
        lifecycleObservers = [bgToken, fgToken, activeToken]
    }

    private func handleReceivedLANPackage(_ package: ImportedCoursewarePackage) async throws {
        isLANTransferring = true
        defer { isLANTransferring = false }

        if package.documentType == .pdf {
            defer {
                try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            }
            try validatePDFFile(at: package.entryFileURL)

            guard let library = attachedLibraryStore else {
                lanLastError = CoursewareLANImportError.pdfLibraryUnavailable.localizedDescription
                throw CoursewareLANImportError.pdfLibraryUnavailable
            }

            let targetFolder = matchingFolder(forSubjectName: package.subject, in: library)
            do {
                let notebookID = try await library.importPDF(from: package.entryFileURL, folder: targetFolder)
                lanReceivedCount += 1
                lanLastError = nil
                InkBridgeDiagnosticLogger.shared.log(.lan, action: "receive.pdf", detail: "title=\(package.title) bytes=\(package.totalBytes)")
                onPDFNotebookImported?(notebookID, package.title)
                return
            } catch {
                let err = CoursewareLANImportError.invalidPDF(error.localizedDescription)
                lanLastError = err.localizedDescription
                InkBridgeDiagnosticLogger.shared.log(.error, action: "receive.pdf.failed", detail: error.localizedDescription)
                throw err
            }
        }

        // 目录处于损坏保护只读态时，严禁登记无法持久化的 HTML 课件，并立即清理刚解压的临时包
        if isCatalogSaveSuspended {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            let err = CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
            lanLastError = err.localizedDescription
            throw err
        }

        // 检查是否包含同局域网墨页设备发送的可编辑手写批注数据包；若有则剥离静态叠层写回干净原 HTML 并在入库后还原全部图层
        var embeddedAnnotations: HTMLCoursewareExporter.TransferAnnotationBundle?
        if let rawData = try? Data(contentsOf: package.entryFileURL),
           let rawHTML = String(data: rawData, encoding: .utf8),
           let extracted = HTMLCoursewareExporter.extractEmbeddedTransferPayload(fromHTML: rawHTML) {
            try? Data(extracted.cleanedHTML.utf8).write(to: package.entryFileURL, options: .atomic)
            embeddedAnnotations = extracted.bundle
        }

        let subject = resolveOrCreateSubject(named: package.subject)
        let item = registerImportedPackage(package, subjectId: subject?.id, dividerId: subject?.dividerId)

        if let bundle = embeddedAnnotations {
            restoreTransferredAnnotations(bundle, for: item.id)
        }

        lanReceivedCount += 1
        lanLastError = nil
        lastReceivedCourseware = self.item(id: item.id) ?? item
        InkBridgeDiagnosticLogger.shared.log(
            .lan,
            action: "receive.html",
            detail: "title=\(item.title) bytes=\(package.totalBytes) restoredAnnotations=\(embeddedAnnotations != nil)"
        )
        onCoursewareImported?(self.item(id: item.id) ?? item)
    }

    /// 将局域网点对点互传接收到的可编辑手写与标注数据包完整还原至新入库课件的批注目录。
    private func restoreTransferredAnnotations(_ bundle: HTMLCoursewareExporter.TransferAnnotationBundle, for itemID: UUID) {
        if let idx = items.firstIndex(where: { $0.id == itemID }) {
            items[idx].activeSceneKey = bundle.activeSceneKey
            items[idx].isGlobalBlackboardActive = bundle.isGlobalBlackboardActive
            if let refW = bundle.referenceViewportWidth {
                items[idx].referenceViewportWidth = refW
            }
        }
        for layer in bundle.layers {
            saveSceneLayer(layer, for: itemID, immediately: true)
        }
        if !bundle.globalBlackboardLayer.isEmpty {
            saveSceneLayer(bundle.globalBlackboardLayer, for: itemID, immediately: true)
        }
        if let idx = items.firstIndex(where: { $0.id == itemID }) {
            items[idx].activeSceneKey = bundle.activeSceneKey
        }
        scheduleCatalogSave()
    }

    /// 向同局域网同伴批量发送书架中的 PDF/纸张笔记与 HTML 课件（支持 PDF 页码子集与是否包含手写笔记、HTML 包含可编辑手写批注）。
    func sendDocumentsToLANPeer(
        documents: [UnifiedShelfDocument],
        library: LibraryStore? = nil,
        targetBaseURL: String,
        options: LANPeerTransferOptions,
        onProgress: (@MainActor (Int, Int, String) -> Void)? = nil
    ) async -> LANPeerBatchTransferResult {
        isLANTransferring = true
        defer { isLANTransferring = false }

        InkBridgeDiagnosticLogger.shared.log(
            .lan,
            action: "peer.batchSend.start",
            detail: "count=\(documents.count) target=\(targetBaseURL) pdfInk=\(options.includePDFHandwriting) htmlInk=\(options.includeHTMLHandwriting) pages=\(options.pdfPageRangeExpression ?? "all")"
        )

        let effectiveLibrary = library ?? attachedLibraryStore
        var transferItems: [LANPeerTransferItem] = []
        var prepFailures: [LANPeerBatchItemResult] = []
        let totalCount = max(documents.count, 1)

        for (index, doc) in documents.enumerated() {
            onProgress?(index, totalCount, "正在打包「\(doc.title)」…")
            let subjectName = doc.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.name }

            do {
                switch doc.source {
                case .nativeNotebook(let notebookID):
                    guard let lib = effectiveLibrary else {
                        throw CoursewareLANImportError.pdfLibraryUnavailable
                    }
                    var input = try await NotebookExporter.input(for: notebookID, root: lib.root)
                    if let indices = LANPeerTransferOptions.parsePageIndices(
                        options.pdfPageRangeExpression,
                        totalPages: input.pages.count
                    ), !indices.isEmpty {
                        input = input.narrowed(toIndices: indices)
                    }
                    var exportOpts = NotebookExporter.Options()
                    exportOpts.evenHighlights = EvenHighlights.isOn
                    exportOpts.includeInk = options.includePDFHandwriting
                    let pdfURL = try await NotebookExporter.export(input, options: exportOpts) { _ in }
                    defer { ExportFolder.discard([pdfURL]) }
                    let data = try Data(contentsOf: pdfURL)
                    let filename = NotebookExporter.fileName(doc.title, extension: "pdf")
                    transferItems.append(LANPeerTransferItem(
                        data: data,
                        filename: filename,
                        title: doc.title,
                        subject: subjectName,
                        options: options
                    ))

                case .htmlCourseware(let item):
                    let htmlData = try await HTMLCoursewareExporter.buildSelfContainedHTMLData(
                        item: item,
                        store: self,
                        includeAnnotations: options.includeHTMLHandwriting,
                        embedEditableAnnotationPayload: options.includeHTMLHandwriting
                    )
                    let filename = NotebookExporter.fileName(item.title, extension: "html")
                    transferItems.append(LANPeerTransferItem(
                        data: htmlData,
                        filename: filename,
                        title: item.title,
                        subject: subjectName,
                        options: options
                    ))
                }
            } catch {
                prepFailures.append(LANPeerBatchItemResult(
                    filename: doc.title,
                    title: doc.title,
                    response: nil,
                    errorMessage: "打包失败：\(error.localizedDescription)"
                ))
            }
        }

        if transferItems.isEmpty {
            let result = LANPeerBatchTransferResult(targetBaseURL: targetBaseURL, items: prepFailures)
            InkBridgeDiagnosticLogger.shared.log(.error, action: "peer.batchSend.prepFailed", detail: "failed=\(prepFailures.count)")
            return result
        }

        let sentResult = await lanDiscoveryService.sendBatch(
            items: transferItems,
            toBaseURL: targetBaseURL,
            onProgress: { done, total, currentName in
                onProgress?(done, total, "正在发送「\(currentName)」…")
            }
        )

        let mergedItems = prepFailures + sentResult.items
        let finalResult = LANPeerBatchTransferResult(targetBaseURL: targetBaseURL, items: mergedItems)
        InkBridgeDiagnosticLogger.shared.log(
            .lan,
            action: "peer.batchSend.finish",
            detail: "ok=\(finalResult.succeededCount) failed=\(finalResult.failedCount)"
        )
        return finalResult
    }

    // MARK: - 按页面可见正文搜索（HTML 使用 HTMLVisibleTextExtractor，绝不匹配代码关键字）

    /// 读取并缓存单个 HTML 课件的页面可见文本（异步离主线程解析，按修改时间自动失效）。
    func visibleText(for item: HTMLCoursewareItem) async -> String {
        if let cached = htmlVisibleTextCache[item.id], cached.modifiedAt == item.modifiedAt {
            return cached.text
        }
        guard let entryURL = item.resolvedEntryFileURL(packagesRoot: packagesRootURL) else {
            return ""
        }
        let extracted = await Task.detached(priority: .utility) { () -> String in
            guard let data = try? Data(contentsOf: entryURL),
                  let html = String(data: data, encoding: .utf8) ?? Optional(String(decoding: data, as: UTF8.self)) else {
                return ""
            }
            return HTMLVisibleTextExtractor.extractVisibleText(fromHTML: html)
        }.value
        htmlVisibleTextCache[item.id] = (modifiedAt: item.modifiedAt, text: extracted)
        return extracted
    }

    func invalidateVisibleTextCache(for itemID: UUID) {
        htmlVisibleTextCache.removeValue(forKey: itemID)
    }

    // MARK: - 批量转移至「AI 制作课件」估算体积与上下文整理

    /// 估算多选文档总字节数（用于触发文件较多/体积过大友好提醒）。
    func estimatedTotalBytes(for documents: [UnifiedShelfDocument], library: LibraryStore? = nil) -> Int64 {
        let effectiveLibrary = library ?? attachedLibraryStore
        let fm = FileManager.default
        var total: Int64 = 0
        for doc in documents {
            switch doc.source {
            case .htmlCourseware(let item):
                total += max(item.totalBytes, 4096)
            case .nativeNotebook(let notebookID):
                if let root = effectiveLibrary?.root {
                    let pkgURL = root.package(notebookID)
                    if let enumerator = fm.enumerator(at: pkgURL, includingPropertiesForKeys: [.fileSizeKey]) {
                        for case let fileURL as URL in enumerator {
                            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                                total += Int64(size)
                            }
                        }
                    } else {
                        total += Int64(max(doc.pageCount, 1)) * 250_000
                    }
                } else {
                    total += Int64(max(doc.pageCount, 1)) * 250_000
                }
            }
        }
        return total
    }

    /// 将多选文档打包整理为批量改编上下文（写入本地暂存目录并同步摘要到剪贴板，便于进入「AI 制作课件」后直接批量改编）。
    func prepareBatchAuthoringTransfer(
        documents: [UnifiedShelfDocument],
        library: LibraryStore? = nil
    ) async throws -> (summary: String, directoryURL: URL, primaryHTMLItem: HTMLCoursewareItem?) {
        let effectiveLibrary = library ?? attachedLibraryStore
        let transferDir = rootURL
            .appending(path: "BatchAuthoringTransfers", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: transferDir, withIntermediateDirectories: true)

        var lines: [String] = ["以下为从书架批量转入「AI 制作课件」的 \(documents.count) 份笔记与课件，请按需统一改编或整合："]
        var primaryHTML: HTMLCoursewareItem?

        for (idx, doc) in documents.enumerated() {
            let ordinal = idx + 1
            switch doc.source {
            case .htmlCourseware(let item):
                if primaryHTML == nil { primaryHTML = item }
                let visible = await visibleText(for: item)
                let preview = String(visible.prefix(400)).replacingOccurrences(of: "\n", with: " ")
                if let entryURL = item.resolvedEntryFileURL(packagesRoot: packagesRootURL),
                   let data = try? Data(contentsOf: entryURL) {
                    let outFile = transferDir.appending(path: "\(ordinal)-\(NotebookExporter.fileName(item.title, extension: "html"))")
                    try? data.write(to: outFile, options: .atomic)
                }
                lines.append("\(ordinal). [HTML课件] \(item.title)（摘要：\(preview.isEmpty ? "互动页面" : preview)）")

            case .nativeNotebook(let notebookID):
                let searchText = effectiveLibrary?.searchText(for: notebookID) ?? ""
                let preview = String(searchText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
                    .replacingOccurrences(of: "\n", with: " ")
                if let lib = effectiveLibrary,
                   let input = try? await NotebookExporter.input(for: notebookID, root: lib.root) {
                    if let pdfURL = try? await NotebookExporter.export(input, options: NotebookExporter.Options(), progress: { _ in }) {
                        let dest = transferDir.appending(path: "\(ordinal)-\(NotebookExporter.fileName(doc.title, extension: "pdf"))")
                        try? FileManager.default.copyItem(at: pdfURL, to: dest)
                        ExportFolder.discard([pdfURL])
                    }
                }
                let kindLabel = doc.documentType == .pdf ? "PDF笔记" : "纸张笔记"
                lines.append("\(ordinal). [\(kindLabel)] \(doc.title)（共 \(doc.pageCount) 页\(preview.isEmpty ? "" : "，内容摘录：\(preview)")）")
            }
        }

        let summary = lines.joined(separator: "\n")
        try? Data(summary.utf8).write(to: transferDir.appending(path: "batch-manifest.txt"), options: .atomic)
        pendingBatchAuthoringSummary = summary
        UIPasteboard.general.string = summary
        InkBridgeDiagnosticLogger.shared.log(.authoring, action: "shelf.batchTransfer", detail: "count=\(documents.count)")
        return (summary, transferDir, primaryHTML)
    }

    /// 使用 CoreGraphics 严格校验 PDF 文件是否可打开、未加密锁定且至少包含 1 个有效页面。
    private func validatePDFFile(at url: URL) throws {
        guard let document = CGPDFDocument(url as CFURL) else {
            throw CoursewareLANImportError.invalidPDF("PDF 文件已损坏或数据不完整，无法解析。")
        }
        if document.isEncrypted && !document.isUnlocked && !document.unlockWithPassword("") {
            throw CoursewareLANImportError.invalidPDF("该 PDF 已受密码保护，请先解锁后再导入。")
        }
        guard document.numberOfPages > 0, document.page(at: 1) != nil else {
            throw CoursewareLANImportError.invalidPDF("该 PDF 不包含任何可显示页面。")
        }
    }

    // MARK: - 课件导入与局域网 URL 离线归档

    /// 从本地文件（`.html` / `.htm` / `.zip` / `.pdf` 及 Word / Excel / PPT / Markdown / CSV / TXT / RTF / 图片）导入课件或笔记；
    /// PDF 与 Office / Markdown 文档自动离线转为可手写批注的 PDF 笔记无缝入库书架。
    @discardableResult
    func importLocalFile(
        at sourceURL: URL,
        title: String? = nil,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil,
        library: LibraryStore? = nil,
        password: PDFImport.Password? = nil,
        progress: PDFImport.Progress? = nil
    ) async throws -> CoursewareImportOutcome {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        let effectiveLibrary = library ?? attachedLibraryStore
        if (ext == "pdf" || IncomingPDFs.isPDF(sourceURL)), let effectiveLibrary {
            let folder = linkedFolder(forSubjectId: subjectId, in: effectiveLibrary)
            let notebookID = try await effectiveLibrary.importPDF(from: sourceURL, folder: folder, password: password, progress: progress)
            let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? title!
                : sourceURL.deletingPathExtension().lastPathComponent
            onPDFNotebookImported?(notebookID, resolvedTitle)
            return .nativePDFNotebook(notebookID: notebookID, title: resolvedTitle)
        }

        // Word / Excel / PPT / Markdown / CSV / TXT / RTF / 图片 -> 离线双引擎转换为矢量 PDF 并入库书架
        if OfficeAndMarkdownImporter.isConvertibleToPDF(sourceURL) {
            guard let effectiveLibrary else {
                throw CoursewareLANImportError.pdfLibraryUnavailable
            }
            let converted = try await OfficeAndMarkdownImporter.convertToPDF(
                sourceURL: sourceURL,
                title: title
            )
            defer { converted.cleanup() }
            let folder = linkedFolder(forSubjectId: subjectId, in: effectiveLibrary)
            let notebookID = try await effectiveLibrary.importPDF(
                from: converted.pdfURL,
                folder: folder,
                password: nil,
                progress: progress
            )
            if let record = effectiveLibrary.record(notebookID), record.title != converted.title {
                effectiveLibrary.rename(record, to: converted.title)
            }
            if !converted.extractedText.isEmpty {
                effectiveLibrary.updateSearchText(converted.extractedText, for: notebookID)
            }
            InkBridgeDiagnosticLogger.shared.log(
                .shelf,
                action: "import.officeToNotebook",
                detail: "ext=\(ext) pages=\(converted.pageCount) engine=\(converted.engine.rawValue)"
            )
            onPDFNotebookImported?(notebookID, converted.title)
            return .nativePDFNotebook(notebookID: notebookID, title: converted.title)
        }

        if ext != "pdf", isCatalogSaveSuspended {
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        let importerRef = self.importer
        let subjectName = subjectId.flatMap { id in subjects.first(where: { $0.id == id })?.name }
        let package = try await Task.detached(priority: .userInitiated) {
            try importerRef.importFile(at: sourceURL, title: title, subject: subjectName)
        }.value

        if package.documentType == .pdf {
            return .standalonePDFPackage(package)
        }

        if isCatalogSaveSuspended {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        let resolvedDivider = dividerId ?? subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.dividerId }
        let item = registerImportedPackage(package, subjectId: subjectId, dividerId: resolvedDivider)
        onCoursewareImported?(item)
        return .htmlCourseware(item)
    }

    /// 从二进制数据导入课件（例如剪切板/拖放/分享扩展传入）。
    @discardableResult
    func importData(
        _ data: Data,
        filename: String,
        title: String? = nil,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil,
        library: LibraryStore? = nil
    ) async throws -> CoursewareImportOutcome {
        let lowerExt = (filename as NSString).pathExtension.lowercased()
        if lowerExt != "pdf", isCatalogSaveSuspended {
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        let importerRef = self.importer
        let subjectName = subjectId.flatMap { id in subjects.first(where: { $0.id == id })?.name }
        let package = try await Task.detached(priority: .userInitiated) {
            try importerRef.importData(data, filename: filename, title: title, subject: subjectName)
        }.value

        if package.documentType == .pdf, let effectiveLibrary = library ?? attachedLibraryStore {
            defer {
                try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            }
            try validatePDFFile(at: package.entryFileURL)
            let folder = linkedFolder(forSubjectId: subjectId, in: effectiveLibrary)
            let notebookID = try await effectiveLibrary.importPDF(from: package.entryFileURL, folder: folder)
            onPDFNotebookImported?(notebookID, package.title)
            return .nativePDFNotebook(notebookID: notebookID, title: package.title)
        }

        if package.documentType == .pdf {
            do {
                try validatePDFFile(at: package.entryFileURL)
            } catch {
                try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
                throw error
            }
            return .standalonePDFPackage(package)
        }

        if isCatalogSaveSuspended {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        let resolvedDivider = dividerId ?? subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.dividerId }
        let item = registerImportedPackage(package, subjectId: subjectId, dividerId: resolvedDivider)
        onCoursewareImported?(item)
        return .htmlCourseware(item)
    }

    // MARK: - 在本应用内编辑 HTML 课件

    /// 列出主界面所有活跃的本地离线 HTML 课件摘要，供 Harness 映射为「1 HTML = 1 项目文件夹」。
    func authoringShelfSummaries() -> [InkAuthoringShelfCourseSummary] {
        items
            .filter { $0.kind == .htmlBundle && $0.deletedAt == nil }
            .map { item in
                let entryName = URL(fileURLWithPath: item.entryRelativePath ?? "index.html").lastPathComponent
                let subjectName = item.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.name }
                return InkAuthoringShelfCourseSummary(
                    id: item.id,
                    title: item.title,
                    entryFileName: entryName.isEmpty ? "index.html" : entryName,
                    subjectID: item.subjectId,
                    subjectName: subjectName,
                    modifiedAt: item.modifiedAt.timeIntervalSince1970 * 1000.0,
                    hasInk: hasAnnotations(for: item.id),
                    isMultiFilePackage: item.extractedFileCount > 1
                )
            }
    }

    /// 当前在废纸篓中的 HTML 课件 ID 集合，避免 Harness 误将废纸篓项目的 `.inklab` 视作孤儿。
    func trashedHTMLCoursewareIDs() -> Set<UUID> {
        Set(trashedItems.filter { $0.kind == .htmlBundle }.map(\.id))
    }

    /// 读取指定 HTML 课件所有含实质笔迹/标注的非黑板场景键（供从书架或跨项目打开时做结构提醒）。
    func markedSceneKeysForAuthoring(for itemID: UUID) -> [String] {
        let annDir = annotationDirectoryURL(for: itemID)
        guard let files = try? FileManager.default.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = makeJSONDecoder()
        var keys = Set<String>()
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.contains(".conflict-") {
            guard let data = try? Data(contentsOf: file),
                  let record = try? decoder.decode(SceneLayerMetadataRecord.self, from: data),
                  record.sceneKey != HTMLCoursewareDocument.globalBlackboardSceneKey else { continue }
            let drawingURL = file.deletingPathExtension().appendingPathExtension("pkdrawing")
            let hasDrawing = ((try? drawingURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
            let hasMeta = !record.tapes.isEmpty || !record.textBoxes.isEmpty
                || !(record.pinnedAICards ?? []).isEmpty || !(record.stickyNotes ?? []).isEmpty
            if hasDrawing || hasMeta {
                keys.insert(record.sceneKey)
            }
        }
        return Array(keys).sorted()
    }

    private func authoringLocation(_ id: UUID) throws -> CoursewareAuthoringLocation {
        guard !isCatalogSaveSuspended else {
            throw CoursewareAuthoringError(catalogLoadError ?? "书架暂时只读，请先修复课件目录。")
        }
        guard let item = item(id: id), item.deletedAt == nil, !archivingItemIDs.contains(id) else {
            throw CoursewareAuthoringError("该课件已移除或正在离线归档，请稍后从书架重新打开。")
        }
        guard item.kind == .htmlBundle else {
            throw CoursewareAuthoringError("请先把实时课件离线归档，再编辑本机副本。")
        }
        guard let name = item.packageDirectoryName,
              !(items + trashedItems).contains(where: {
                  $0.id != id && $0.packageDirectoryName?.caseInsensitiveCompare(name) == .orderedSame
              }) else { throw CoursewareAuthoringError.invalidPath }
        return try CoursewareAuthoringLocation(item: item, packagesRoot: packagesRootURL)
    }

    func authoringSource(for id: UUID) async throws -> CoursewareAuthoringSource {
        let location = try authoringLocation(id)
        let source = try await Task.detached(priority: .userInitiated) { try location.read() }.value
        try Task.checkCancellation()
        guard try authoringLocation(id) == location, let latest = item(id: id) else {
            throw CoursewareAuthoringError.changed
        }
        let annotations = try CoursewareAuthoringLocation.annotationRevision(in: annotationDirectoryURL(for: id))
        authoringOrigins[id] = location
        return CoursewareAuthoringSource(item: latest, html: source.html, revision: source.revision,
                                         annotationRevision: annotations,
                                         entryURL: location.entryURL, directoryURL: location.directoryURL)
    }

    func previousAuthoredHTML(for id: UUID) async throws -> String? {
        let location = try authoringLocation(id)
        if let original = authoringOrigins[id], !original.sameTarget(as: location) { throw CoursewareAuthoringError.changed }
        let root = rootURL
        let previous = try await Task.detached(priority: .userInitiated) {
            try CoursewareAuthoringLocation.previous(root: root, id: id)
        }.value
        try Task.checkCancellation()
        guard try authoringLocation(id) == location else { throw CoursewareAuthoringError.changed }
        return previous
    }

    private func flushOpenEditorsForAuthoring(id: UUID, sessionID: UUID?) throws {
        openEditors = openEditors.filter { $0.value.owner != nil }
        let live = openEditors.filter { $0.value.itemID == id }
        if let sessionID {
            guard let editor = live[sessionID] else {
                throw CoursewareAuthoringError("原批注窗口已关闭，请重新打开课件再应用。")
            }
            guard editor.flush() else {
                throw CoursewareAuthoringError("原课件仍有未完成的笔迹保存，请先保存批注再应用。")
            }
            for (otherID, otherEditor) in live where otherID != sessionID {
                guard otherEditor.flush() else {
                    throw CoursewareAuthoringError("这份课件也在其他窗口有未保存笔迹，请先保存后再应用。")
                }
            }
        } else {
            // 未传 sessionID（从书架入口或跨项目切换原位覆盖）：若存在已打开窗口，先安全落盘其笔迹，写入后由通知热刷新
            for editor in live.values {
                guard editor.flush() else {
                    throw CoursewareAuthoringError("这份课件正在其他窗口编辑且笔迹尚未保存，请先保存后再更新。")
                }
            }
        }
    }

    /// 保留 UUID、包内相对位置与全部批注。只有提交瞬间才取最新书架状态，保留期间发生的重命名、收藏及章节变化。
    /// 支持无打开控制器时原位覆盖；默认放松后台新增笔迹阻断（仍严格校验 HTML revision 与 AuthoringBackups）。
    @discardableResult
    func applyAuthoredHTML(
        _ html: String,
        to id: UUID,
        expectedRevision: String? = nil,
        expectedAnnotationRevision: String? = nil,
        editorSessionID: UUID? = nil,
        allowBackgroundAnnotationChanges: Bool = true
    ) async throws -> HTMLCoursewareItem {
        let location = try authoringLocation(id)
        if let original = authoringOrigins[id], !original.sameTarget(as: location) { throw CoursewareAuthoringError.changed }
        try flushOpenEditorsForAuthoring(id: id, sessionID: editorSessionID)
        let root = rootURL
        let resolvedExpectedRevision: String
        if let expectedRevision, !expectedRevision.isEmpty {
            resolvedExpectedRevision = expectedRevision
        } else {
            resolvedExpectedRevision = try await Task.detached(priority: .userInitiated) {
                try location.read().revision
            }.value
        }
        var edit = try await Task.detached(priority: .userInitiated) {
            try location.prepareEdit(html, root: root, id: id, revision: resolvedExpectedRevision)
        }.value
        defer { edit?.discard() }
        try Task.checkCancellation()
        try flushOpenEditorsForAuthoring(id: id, sessionID: editorSessionID)
        guard !sceneSaveTasks.keys.contains(where: { $0.itemID == id }) else {
            throw CoursewareAuthoringError("原课件仍有未完成的笔迹保存，请先保存批注再应用。")
        }
        guard try authoringLocation(id) == location, let index = items.firstIndex(where: { $0.id == id }) else {
            throw CoursewareAuthoringError.changed
        }
        if !allowBackgroundAnnotationChanges,
           let expectedAnnotationRevision,
           try CoursewareAuthoringLocation.annotationRevision(in: annotationDirectoryURL(for: id)) != expectedAnnotationRevision {
            throw CoursewareAuthoringError("打开工坊后，原课件的批注已有变化。请重新打开工坊核对，或将改稿另存为新课件。")
        }
        guard let delta = edit?.byteDelta else { return items[index] }
        var latest = items[index]
        let (total, overflow) = latest.totalBytes.addingReportingOverflow(delta)
        guard !overflow, total <= importer.maxUncompressedBytes else {
            throw CoursewareAuthoringError("更新后课件包过大，请先精简。")
        }
        latest.totalBytes = max(Int64(html.utf8.count), total)
        latest.modifiedAt = Date()
        latest.thumbnailData = nil
        var active = items
        active[index] = latest
        try edit?.install(at: location.entryURL) {
            if let reason = commitShelfChange(active: active, trash: trashedItems) {
                throw CoursewareAuthoringError(reason)
            }
        }
        authoringOrigins[id] = try? authoringLocation(id)
        htmlVisibleTextCache.removeValue(forKey: id)
        try? FileManager.default.removeItem(at: thumbnailFileURL(for: id))
        authoringUpdateRevision &+= 1
        var userInfo: [AnyHashable: Any] = ["itemID": id, "item": latest]
        if let editorSessionID {
            userInfo["handledBySessionID"] = editorSessionID
        }
        NotificationCenter.default.post(name: .inkBridgeCoursewareHTMLDidUpdate, object: self, userInfo: userInfo)
        return latest
    }

    /// 新建或另存。由调用窗口决定何时打开，不能让其他窗口的全局导入回调抢走当前文档。
    @discardableResult
    func addAuthoredHTML(_ html: String, title: String, subjectId: UUID? = nil, dividerId: UUID? = nil,
                         copyingPackageFrom sourceID: UUID? = nil,
                         expectedRevision: String? = nil) async throws -> HTMLCoursewareItem {
        guard !isCatalogSaveSuspended else { throw CoursewareAuthoringError("书架暂时只读，无法添加课件。") }
        let source = try sourceID.map { try authoringLocation($0) }
        if let sourceID, let source, let original = authoringOrigins[sourceID], !original.sameTarget(as: source) {
            throw CoursewareAuthoringError.changed
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = name.isEmpty ? "新课件" : name
        let importer = self.importer
        try CoursewareAuthoringLocation.verifyDirectory(rootURL)
        try CoursewareAuthoringLocation.verifyDirectory(packagesRootURL)
        let package = try await Task.detached(priority: .userInitiated) {
            let data = try CoursewareAuthoringLocation.validatedBytes(html)
            if let source {
                guard let expectedRevision else { throw CoursewareAuthoringError.changed }
                return try source.copyPackage(html: data, title: displayTitle, revision: expectedRevision, importer: importer)
            }
            return try importer.importData(data, filename: "index.html", title: displayTitle)
        }.value
        do {
            try Task.checkCancellation()
            if let sourceID, try authoringLocation(sourceID) != source { throw CoursewareAuthoringError.changed }
            // 未显式选择目标位置才沿用原书架位置，以免把新科目误放进原分隔栏。
            let inherited = subjectId == nil && dividerId == nil ? sourceID.flatMap { item(id: $0) } : nil
            let subject = (subjectId ?? inherited?.subjectId).flatMap { id in subjects.first { $0.id == id } }
            let divider = (dividerId ?? inherited?.dividerId ?? subject?.dividerId).flatMap { id in dividers.first { $0.id == id } }
            let added = importedItem(package, subjectId: subject?.id, dividerId: divider?.id)
            _ = try CoursewareAuthoringLocation(item: added, packagesRoot: packagesRootURL)
            if let reason = commitShelfChange(active: [added] + items, trash: trashedItems) {
                throw CoursewareAuthoringError(reason)
            }
            authoringUpdateRevision &+= 1
            return added
        } catch {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw error
        }
    }

    /// 添加局域网实时 URL 课件（支持稍后一键离线归档为本地沙盒包）。
    /// 目录处于损坏只读保护态时拒绝插入书架索引，避免出现重启后消失的“幽灵条目”。
    @discardableResult
    func addLiveURL(
        _ url: URL,
        title: String? = nil,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil
    ) -> HTMLCoursewareItem {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmedTitle?.isEmpty == false ? trimmedTitle! : nil)
            ?? (url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? url.host : url.lastPathComponent)
            ?? "局域网实时课件"
        let resolvedDivider = dividerId ?? subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.dividerId }
        let item = HTMLCoursewareItem(
            title: resolvedTitle,
            subjectId: subjectId,
            dividerId: resolvedDivider,
            kind: .htmlLiveURL,
            liveURL: url
        )
        guard !isCatalogSaveSuspended else {
            return item
        }
        items.insert(item, at: 0)
        scheduleCatalogSave()
        onCoursewareImported?(item)
        return item
    }

    /// 一键将局域网实时 URL 课件抓取并归档为本地离线课件包，同时完整保留所有已书写的笔迹/胶带/文本框/AI 卡片！
    /// 等待网络期间不缓存旧数组下标或旧条目副本，完成后按 UUID 重新定位并仅原位合并离线包字段；失败时原实时条目与全部批注完好保留。
    @discardableResult
    func archiveLiveCourseware(id: UUID) async throws -> HTMLCoursewareItem {
        guard !isCatalogSaveSuspended else {
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }
        guard !archivingItemIDs.contains(id) else {
            throw CoursewareImportError.fileSystemError("该课件正在离线归档中，请勿重复操作。")
        }
        guard let initialItem = items.first(where: { $0.id == id }) else {
            throw CoursewareImportError.invalidRemoteURL("未找到对应课件条目")
        }
        guard let sourceURL = initialItem.liveURL else {
            throw CoursewareImportError.invalidRemoteURL("该课件没有关联的局域网来源 URL")
        }

        let initialTitle = initialItem.title
        let subjectName = initialItem.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.name }

        archivingItemIDs.insert(id)
        defer { archivingItemIDs.remove(id) }

        let package = try await importer.archiveFromLANURL(
            sourceURL,
            title: initialTitle,
            subject: subjectName
        )

        guard !isCatalogSaveSuspended else {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        // await 返回后按 UUID 重新定位最新条目，校验未被删除且来源 URL 未变更
        guard let freshIndex = items.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareImportError.invalidRemoteURL("离线归档完成时对应课件条目已被删除，已清理临时归档包。")
        }
        guard items[freshIndex].liveURL == sourceURL else {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareImportError.invalidRemoteURL("离线归档期间课件来源地址已变更，已取消覆盖并清理临时归档包。")
        }

        let latestItem = items[freshIndex]
        // 若此前已存在离线包，清理旧包目录（绝不删除 Annotations/<id> 目录！）
        if let oldBundle = latestItem.resolvedBundleDirectoryURL(packagesRoot: packagesRootURL),
           oldBundle != package.bundleDirectoryURL {
            try? FileManager.default.removeItem(at: oldBundle)
        }

        // 仅合并离线包相关字段，保留并发期间的标题、主题、分隔线、收藏、缩略图与当前章节状态
        items[freshIndex].kind = .htmlBundle
        items[freshIndex].entryFileURL = package.entryFileURL
        items[freshIndex].bundleDirectoryURL = package.bundleDirectoryURL
        items[freshIndex].packageDirectoryName = package.bundleDirectoryURL.lastPathComponent
        items[freshIndex].entryRelativePath = package.entryRelativePath
        items[freshIndex].extractedFileCount = package.extractedFileCount
        items[freshIndex].totalBytes = package.totalBytes
        items[freshIndex].modifiedAt = Date()
        lastArchiveMissingSubresources = package.missingSubresources

        let updated = items[freshIndex]
        scheduleCatalogSave()
        return updated
    }

    /// 原子完成「先校验目录可写 -> 抓取归档远端局域网 URL -> 成功后登记入书架」；
    /// 若远端返回 HTTP 500 或网络中断，书架零变更，绝不创建半成品条目或误删用户已有批注！
    @discardableResult
    func archiveAndImportLiveURL(
        _ url: URL,
        title: String? = nil,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil
    ) async throws -> HTMLCoursewareItem {
        guard !isCatalogSaveSuspended else {
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (trimmedTitle?.isEmpty == false ? trimmedTitle! : nil)
            ?? (url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? url.host : url.lastPathComponent)
            ?? "局域网实时课件"
        let resolvedDivider = dividerId ?? subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.dividerId }
        let subjectName = subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.name }

        let package = try await importer.archiveFromLANURL(
            url,
            title: resolvedTitle,
            subject: subjectName
        )

        guard !isCatalogSaveSuspended else {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            throw CoursewareLANImportError.catalogReadOnlySuspended(catalogLoadError ?? "catalog.json 解析失败")
        }

        lastArchiveMissingSubresources = package.missingSubresources
        let item = registerImportedPackage(package, subjectId: subjectId, dividerId: resolvedDivider)
        onCoursewareImported?(item)
        return item
    }

    // MARK: - 课件条目管理（CRUD）

    func item(id: UUID) -> HTMLCoursewareItem? {
        items.first { $0.id == id }
    }

    func renameItem(id: UUID, to newTitle: String) {
        guard !isCatalogSaveSuspended else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].title = trimmed
        items[idx].modifiedAt = Date()
        scheduleCatalogSave()
    }

    func toggleFavorite(id: UUID) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite.toggle()
        scheduleCatalogSave()
    }

    func setFavorite(_ isFavorite: Bool, for id: UUID) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isFavorite = isFavorite
        scheduleCatalogSave()
    }

    func moveItem(id: UUID, toSubject subjectId: UUID?, dividerId: UUID? = nil) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].subjectId = subjectId
        if let dividerId {
            items[idx].dividerId = dividerId
        } else if let subjectId, let subj = subjects.first(where: { $0.id == subjectId }) {
            items[idx].dividerId = subj.dividerId
        } else {
            items[idx].dividerId = nil
        }
        items[idx].modifiedAt = Date()
        scheduleCatalogSave()
    }

    private func deletionBlocker(for id: UUID) -> String? {
        if openEditors.values.contains(where: { $0.itemID == id && $0.owner != nil }) {
            return "这份课件仍在其他窗口打开。请先在所有窗口保存并关闭课件，再移除。"
        }
        if archivingItemIDs.contains(id) || sceneSaveTasks.keys.contains(where: { $0.itemID == id }) {
            return "这份课件正在归档或保存批注，请稍后再试。"
        }
        return nil
    }

    /// 先验证新目录已持久化，再更新书架。移入废纸篓和恢复都不移动原始文件。
    private func commitShelfChange(active: [HTMLCoursewareItem], trash: [HTMLCoursewareItem]) -> String? {
        guard !isCatalogSaveSuspended else { return catalogLoadError ?? "当前目录只读，暂时无法更改。" }
        do {
            try writeCatalogSnapshotAtomicallyAndVerify(catalogSnapshot(entries: active + trash))
        } catch {
            return "无法保存课件目录，原文件已保留。\(error.localizedDescription)"
        }
        items = active
        trashedItems = trash
        return nil
    }

    @discardableResult
    func deleteItem(id: UUID) -> String? {
        guard var item = item(id: id) else { return "这份课件已不在书架中。" }
        if let reason = deletionBlocker(for: id) { return reason }
        item.deletedAt = Date()
        return commitShelfChange(active: items.filter { $0.id != id }, trash: [item] + trashedItems)
    }

    func restoreItem(id: UUID) -> String? {
        guard var item = trashedItems.first(where: { $0.id == id }) else { return "这份课件已不在废纸篓中。" }
        guard self.item(id: id) == nil else { return "书架中已有同一份课件，已保留废纸篓中的副本。" }
        item.deletedAt = nil
        if !subjects.contains(where: { $0.id == item.subjectId }) { item.subjectId = nil }
        if !dividers.contains(where: { $0.id == item.dividerId }) { item.dividerId = nil }
        return commitShelfChange(active: [item] + items, trash: trashedItems.filter { $0.id != id })
    }

    func permanentlyDeleteTrashedItem(id: UUID) -> String? {
        guard let removed = trashedItems.first(where: { $0.id == id }), item(id: id) == nil else {
            return "这份课件已不在废纸篓中。"
        }
        if let reason = deletionBlocker(for: id) { return reason }
        let remaining = trashedItems.filter { $0.id != id }
        if let error = commitShelfChange(active: items, trash: remaining) { return error }
        defer {
            NotificationCenter.default.post(name: .inkBridgeDidPurgeAuthoringData, object: self, userInfo: ["itemID": id])
        }
        let prefix = "\(id.uuidString)::"
        sceneRevisions = sceneRevisions.filter { !$0.key.hasPrefix(prefix) }
        unreadableDrawingKeys = unreadableDrawingKeys.filter { !$0.hasPrefix(prefix) }
        authoringOrigins[id] = nil
        var files = [annotationDirectoryURL(for: id), thumbnailFileURL(for: id)]
        var cleanupError: Error?
        do { try purgeAuthoringProjects?(id) }
        catch { cleanupError = error }
        do {
            if let backup = try CoursewareAuthoringLocation.backupURL(root: rootURL, id: id, createDirectory: false) {
                files.append(backup)
            }
        } catch {
            cleanupError = error
        }
        // 只移除本仓库内且没有其他引用的课件包，不能沿用旧沙盒或外部入口的父目录。
        if let bundle = removed.resolvedBundleDirectoryURL(packagesRoot: packagesRootURL)?.standardizedFileURL,
           bundle.deletingLastPathComponent().path == packagesRootURL.standardizedFileURL.path,
           !(items + remaining).contains(where: {
               $0.resolvedBundleDirectoryURL(packagesRoot: packagesRootURL)?.standardizedFileURL.path == bundle.path
           }) {
            files.append(bundle)
        }
        // 书架已确认删除。单个文件清理失败不能阻断其他文件，也不能恢复已部分移除的空条目。
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) }
            catch { cleanupError = cleanupError ?? error }
        }
        return cleanupError.map { "已移除目录条目，部分文件未能清理。\($0.localizedDescription)" }
    }

    /// 保存课件封面缩略图（自动缩放压缩为轻量 JPEG 以兼顾速度与清晰度）。
    func updateThumbnail(_ image: UIImage, for itemID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        let targetSize = CGSize(width: 420, height: 560)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let scaled = renderer.image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            let aspect = min(targetSize.width / max(image.size.width, 1), targetSize.height / max(image.size.height, 1))
            let drawW = image.size.width * aspect
            let drawH = image.size.height * aspect
            let drawRect = CGRect(
                x: (targetSize.width - drawW) * 0.5,
                y: (targetSize.height - drawH) * 0.5,
                width: drawW,
                height: drawH
            )
            image.draw(in: drawRect)
        }
        guard let jpegData = scaled.jpegData(compressionQuality: 0.78) else { return }
        items[idx].thumbnailData = jpegData
        let thumbURL = thumbnailFileURL(for: itemID)
        Task.detached(priority: .utility) {
            try? jpegData.write(to: thumbURL, options: .atomic)
        }
    }

    // MARK: - 分隔线（Divider）与主题（Subject）管理

    @discardableResult
    func createDivider(name: String) -> CoursewareDivider {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let divider = CoursewareDivider(
            name: trimmed.isEmpty ? "新建分隔线" : trimmed,
            sortOrder: (dividers.map(\.sortOrder).max() ?? -1) + 1
        )
        guard !isCatalogSaveSuspended else { return divider }
        dividers.append(divider)
        scheduleCatalogSave()
        return divider
    }

    func renameDivider(id: UUID, to name: String) {
        guard !isCatalogSaveSuspended else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = dividers.firstIndex(where: { $0.id == id }) else { return }
        dividers[idx].name = trimmed
        scheduleCatalogSave()
    }

    func toggleDividerExpanded(id: UUID) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = dividers.firstIndex(where: { $0.id == id }) else { return }
        dividers[idx].isExpanded.toggle()
        scheduleCatalogSave()
    }

    func deleteDivider(id: UUID) {
        guard !isCatalogSaveSuspended else { return }
        dividers.removeAll { $0.id == id }
        for idx in subjects.indices where subjects[idx].dividerId == id {
            subjects[idx].dividerId = nil
        }
        for idx in items.indices where items[idx].dividerId == id {
            items[idx].dividerId = nil
        }
        scheduleCatalogSave()
    }

    @discardableResult
    func createSubject(
        name: String,
        colorHex: String = "#1E78FF",
        iconName: String = "book",
        dividerId: UUID? = nil,
        syncToLibrary library: LibraryStore? = nil
    ) -> CoursewareSubject {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "新建主题" : trimmed
        guard !isCatalogSaveSuspended else {
            return CoursewareSubject(
                dividerId: dividerId,
                name: resolvedName,
                colorHex: colorHex,
                iconName: iconName,
                sortOrder: (subjects.map(\.sortOrder).max() ?? -1) + 1
            )
        }
        var linkedFolderID: UUID?
        if let targetLib = library ?? attachedLibraryStore {
            if let existing = existingFolder(named: resolvedName, in: targetLib) {
                linkedFolderID = existing.id
            } else if let created = targetLib.createFolder(name: resolvedName, cloth: .slate) {
                linkedFolderID = created.id
            }
        }
        if let linkedFolderID {
            dismissedLibraryFolderIDs.remove(linkedFolderID)
        }
        let subject = CoursewareSubject(
            dividerId: dividerId,
            name: resolvedName,
            colorHex: colorHex,
            iconName: iconName,
            sortOrder: (subjects.map(\.sortOrder).max() ?? -1) + 1,
            linkedFolderID: linkedFolderID
        )
        subjects.append(subject)
        scheduleCatalogSave()
        Task { await syncSubjectsToLANServer() }
        return subject
    }

    func renameSubject(id: UUID, to name: String, library: LibraryStore? = nil) {
        guard !isCatalogSaveSuspended else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = subjects.firstIndex(where: { $0.id == id }) else { return }
        subjects[idx].name = trimmed
        if let folderID = subjects[idx].linkedFolderID,
           let targetLib = library ?? attachedLibraryStore,
           let folder = fetchFolder(id: folderID, in: targetLib) {
            targetLib.renameFolder(folder, to: trimmed)
        }
        scheduleCatalogSave()
        Task { await syncSubjectsToLANServer() }
    }

    func updateSubjectColor(id: UUID, colorHex: String) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = subjects.firstIndex(where: { $0.id == id }) else { return }
        subjects[idx].colorHex = colorHex
        scheduleCatalogSave()
    }

    func moveSubject(id: UUID, toDivider dividerId: UUID?) {
        guard !isCatalogSaveSuspended else { return }
        guard let idx = subjects.firstIndex(where: { $0.id == id }) else { return }
        subjects[idx].dividerId = dividerId
        for itemIdx in items.indices where items[itemIdx].subjectId == id {
            items[itemIdx].dividerId = dividerId
        }
        scheduleCatalogSave()
    }

    func deleteSubject(id: UUID) {
        guard !isCatalogSaveSuspended else { return }
        // 若该主题关联了 OwlLuna 原生文件夹，仅记录解除关联并不删除原生文件夹及其中的笔记，防止重启后复活主题
        if let target = subjects.first(where: { $0.id == id }),
           let linkedFolderID = target.linkedFolderID {
            dismissedLibraryFolderIDs.insert(linkedFolderID)
        }
        subjects.removeAll { $0.id == id }
        for idx in items.indices where items[idx].subjectId == id {
            items[idx].subjectId = nil
        }
        scheduleCatalogSave()
        Task { await syncSubjectsToLANServer() }
    }

    /// 将 OwlLuna 原生 `FolderRecord` 与墨页 `CoursewareSubject` 双向同步，确保书架侧栏分组一致；
    /// 已由用户显式删除解绑的 `dismissedLibraryFolderIDs` 不会在重启后复活。
    func syncSubjectsWithLibrary(_ library: LibraryStore) {
        attachedLibraryStore = library
        guard !isCatalogSaveSuspended else { return }
        let folders = (try? library.context.fetch(FetchDescriptor<FolderRecord>(sortBy: [SortDescriptor(\.sortIndex)]))) ?? []
        var changed = false
        for folder in folders {
            if dismissedLibraryFolderIDs.contains(folder.id) {
                continue
            }
            if let existingIdx = subjects.firstIndex(where: { $0.linkedFolderID == folder.id }) {
                if subjects[existingIdx].name != folder.name {
                    subjects[existingIdx].name = folder.name
                    changed = true
                }
            } else if let nameMatchIdx = subjects.firstIndex(where: { $0.linkedFolderID == nil && $0.name == folder.name }) {
                subjects[nameMatchIdx].linkedFolderID = folder.id
                changed = true
            } else {
                let importedSubject = CoursewareSubject(
                    name: folder.name,
                    colorHex: "#1E78FF",
                    iconName: "folder",
                    sortOrder: (subjects.map(\.sortOrder).max() ?? -1) + 1,
                    linkedFolderID: folder.id
                )
                subjects.append(importedSubject)
                changed = true
            }
        }
        if changed {
            scheduleCatalogSave()
            Task { await syncSubjectsToLANServer() }
        }
    }

    // MARK: - 统一书架访问接口（OwlLuna 原生纸张/PDF + HTML 互动课件）

    /// 返回按过滤与排序条件合并后的全部文档列表，供 `ios-ui` 书架直接渲染。
    func unifiedDocuments(
        library: LibraryStore? = nil,
        subjectId: UUID? = nil,
        dividerId: UUID? = nil,
        favoritesOnly: Bool = false,
        kinds: Set<NoteDocumentType>? = nil,
        searchQuery: String = "",
        sort: UnifiedShelfSortOrder = .modifiedDescending
    ) -> [UnifiedShelfDocument] {
        var combined: [UnifiedShelfDocument] = []
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. HTML 互动课件（离线包 + 实时 URL）
        for item in items {
            if favoritesOnly && !item.isFavorite { continue }
            if let kinds, !kinds.contains(item.kind) { continue }
            if let subjectId, item.subjectId != subjectId { continue }
            if let dividerId {
                let itemDivider = item.dividerId ?? item.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.dividerId }
                if itemDivider != dividerId { continue }
            }
            if !trimmedQuery.isEmpty && !item.title.localizedStandardContains(trimmedQuery) { continue }

            combined.append(UnifiedShelfDocument(
                id: item.id,
                title: item.title,
                documentType: item.kind,
                subjectId: item.subjectId,
                dividerId: item.dividerId,
                folderID: item.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.linkedFolderID },
                createdAt: item.createdAt,
                modifiedAt: item.modifiedAt,
                isFavorite: item.isFavorite,
                pageCount: max(item.extractedFileCount, 1),
                thumbnailData: item.thumbnailData,
                source: .htmlCourseware(item)
            ))
        }

        // 2. OwlLuna 原生纸张 / PDF 笔记
        if let activeLibrary = library ?? attachedLibraryStore {
            let records = (try? activeLibrary.context.fetch(FetchDescriptor<NotebookRecord>())) ?? []
            let subjectByFolderID = Dictionary(
                subjects.compactMap { subj -> (UUID, CoursewareSubject)? in
                    guard let fid = subj.linkedFolderID else { return nil }
                    return (fid, subj)
                },
                uniquingKeysWith: { first, _ in first }
            )

            for record in records where !record.isTrashed {
                let docType: NoteDocumentType = record.firstPageIsPDF ? .pdf : .paper
                if favoritesOnly && !record.isFavorite { continue }
                if let kinds, !kinds.contains(docType) { continue }

                let matchedSubject = record.folder.flatMap { subjectByFolderID[$0.id] }
                if let subjectId {
                    let targetFolderID = subjects.first(where: { $0.id == subjectId })?.linkedFolderID
                    if matchedSubject?.id != subjectId && (targetFolderID == nil || record.folder?.id != targetFolderID) {
                        continue
                    }
                }
                if let dividerId, matchedSubject?.dividerId != dividerId { continue }
                if !trimmedQuery.isEmpty && !record.title.localizedStandardContains(trimmedQuery) { continue }

                combined.append(UnifiedShelfDocument(
                    id: record.id,
                    title: record.title,
                    documentType: docType,
                    subjectId: matchedSubject?.id,
                    dividerId: matchedSubject?.dividerId,
                    folderID: record.folder?.id,
                    createdAt: record.createdAt,
                    modifiedAt: record.modifiedAt,
                    isFavorite: record.isFavorite,
                    pageCount: max(record.pageCount, 1),
                    thumbnailData: nil,
                    source: .nativeNotebook(notebookID: record.id)
                ))
            }
        }

        switch sort {
        case .modifiedDescending:
            combined.sort { $0.modifiedAt > $1.modifiedAt }
        case .createdDescending:
            combined.sort { $0.createdAt > $1.createdAt }
        case .titleAscending:
            combined.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return combined
    }

    // MARK: - 按 sceneKey 隔离的笔迹与标注图层持久化

    /// 加载指定 HTML 课件的完整 `HTMLCoursewareDocument`（包含所有已保存的 `sceneKey` 图层与全局悬浮黑板层）。
    func loadDocument(for itemID: UUID) -> HTMLCoursewareDocument {
        let item = items.first(where: { $0.id == itemID })
        let annDir = annotationDirectoryURL(for: itemID)
        var layers: [String: HTMLSceneLayerState] = [:]
        var blackboardLayer = HTMLSceneLayerState(sceneKey: HTMLCoursewareDocument.globalBlackboardSceneKey)

        if let files = try? FileManager.default.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil) {
            let decoder = makeJSONDecoder()
            for file in files where file.pathExtension == "json" && !file.lastPathComponent.contains(".conflict-") {
                guard let metaData = try? Data(contentsOf: file),
                      let record = try? decoder.decode(SceneLayerMetadataRecord.self, from: metaData),
                      file.deletingPathExtension().lastPathComponent == sceneStorageStem(for: record.sceneKey) else {
                    continue
                }
                let drawingURL = file.deletingPathExtension().appendingPathExtension("pkdrawing")
                let drawingData = readDrawingBytes(drawingURL, itemID: itemID, sceneKey: record.sceneKey)
                let state = HTMLSceneLayerState(
                    sceneKey: record.sceneKey,
                    sceneTitle: record.sceneTitle,
                    drawingData: drawingData,
                    tapes: record.tapes,
                    textBoxes: record.textBoxes,
                    pinnedAICards: record.pinnedAICards ?? [],
                    stickyNotes: record.stickyNotes ?? [],
                    scrollAnchors: record.scrollAnchors ?? [:],
                    lastScrollOffset: record.lastScrollOffset,
                    updatedAt: record.updatedAt,
                    sourceSceneIdentity: record.sourceSceneIdentity,
                    layerSchemaVersion: record.layerSchemaVersion ?? 1
                )
                let revKey = sceneRevisionCacheKey(itemID: itemID, sceneKey: record.sceneKey)
                sceneRevisions[revKey] = max(sceneRevisions[revKey] ?? 0, record.readableRevision)
                if record.sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
                    blackboardLayer = state
                } else {
                    layers[record.sceneKey] = state
                }
            }
        }

        // 元数据损坏时文件名不能反推出原始键。已知的活动页和黑板先按键找回绘图，
        // 其余章节在网页首次报告该键时走相同的单层读取路径。
        let activeKey = item?.activeSceneKey ?? HTMLCoursewareDocument.defaultSceneKey
        if layers[activeKey] == nil {
            layers[activeKey] = loadSceneLayer(itemID: itemID, sceneKey: activeKey)
        }
        if blackboardLayer.isEmpty {
            blackboardLayer = loadSceneLayer(itemID: itemID, sceneKey: HTMLCoursewareDocument.globalBlackboardSceneKey)
        }
        let entryPath = item?.entryRelativePath
            ?? item?.liveURL?.absoluteString
            ?? "index.html"
        let subjectName = item?.subjectId.flatMap { sid in subjects.first(where: { $0.id == sid })?.name }

        return HTMLCoursewareDocument(
            id: itemID,
            title: item?.title ?? "未命名课件",
            documentType: item?.kind ?? .htmlBundle,
            entryPath: entryPath,
            subject: subjectName,
            activeSceneKey: item?.activeSceneKey ?? HTMLCoursewareDocument.defaultSceneKey,
            layers: layers,
            globalBlackboardLayer: blackboardLayer,
            isGlobalBlackboardActive: item?.isGlobalBlackboardActive ?? false,
            createdAt: item?.createdAt ?? Date(),
            updatedAt: item?.modifiedAt ?? Date(),
            referenceViewportWidth: item?.referenceViewportWidth
        )
    }

    /// 查询指定 `sceneKey` 图层当前的磁盘持久化版本号（不存在返回 `0`，旧版无版本号文件返回 `1`）。
    func sceneLayerRevision(itemID: UUID, sceneKey: String) -> Int {
        let revKey = sceneRevisionCacheKey(itemID: itemID, sceneKey: sceneKey)
        let diskRev = readDiskSceneRevision(itemID: itemID, sceneKey: sceneKey)
        let resolved = max(sceneRevisions[revKey] ?? 0, diskRev)
        sceneRevisions[revKey] = resolved
        return resolved
    }

    /// 列出指定课件已生成的冲突备份元数据文件（按时间倒序）。
    func conflictBackupFiles(for itemID: UUID) -> [URL] {
        let annDir = annotationDirectoryURL(for: itemID)
        guard let files = try? FileManager.default.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.contains(".conflict-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// 持久化单个 `sceneKey`（或全局悬浮黑板层）的 `PKDrawing`、胶带、文本框与固定 AI 卡片。
    /// 严格采用两阶段提交（先写临时文件再原子替换正式文件，零 `try?` 吞错）：
    /// - 任一步落盘失败立即清理临时文件并返回 `.failed`（保持原磁盘版本不变、不发保存通知、不清除脏标记）；
    /// - 支持乐观锁 `expectedBaseRevision` 检测多窗口并发冲突：仅当冲突备份真正落盘并验证可读后才返回 `.conflict` 与 `conflictBackupURL`。
    @discardableResult
    func saveSceneLayer(
        _ layer: HTMLSceneLayerState,
        for itemID: UUID,
        expectedBaseRevision: Int? = nil,
        editorSessionID: UUID? = nil,
        immediately: Bool = false,
        onComplete: (@MainActor (SceneLayerSaveResult) -> Void)? = nil
    ) -> SceneLayerSaveResult? {
        let revisionKey = sceneRevisionCacheKey(itemID: itemID, sceneKey: layer.sceneKey)
        let taskKey = SceneSaveTaskKey(itemID: itemID, sceneKey: layer.sceneKey, editorSessionID: editorSessionID)
        sceneSaveTasks[taskKey]?.cancel()
        sceneSaveTasks.removeValue(forKey: taskKey)
        sceneSaveTaskTokens.removeValue(forKey: taskKey)

        let executeCommit: @MainActor () -> SceneLayerSaveResult = { [weak self] in
            guard let self else {
                return SceneLayerSaveResult(
                    itemID: itemID,
                    sceneKey: layer.sceneKey,
                    savedRevision: expectedBaseRevision ?? 0,
                    didDetectConflict: false,
                    conflictBackupURL: nil,
                    status: .failed,
                    errorMessage: "课件仓库已释放，图层尚未保存。"
                )
            }
            guard self.item(id: itemID) != nil, !self.isCatalogSaveSuspended else {
                return SceneLayerSaveResult(
                    itemID: itemID, sceneKey: layer.sceneKey, savedRevision: expectedBaseRevision ?? 0,
                    didDetectConflict: false, conflictBackupURL: nil, status: .failed,
                    errorMessage: "课件已移除或目录不可写，无法保存批注。请先恢复课件或修复目录。"
                )
            }
            let disk = self.inspectSceneFiles(itemID: itemID, sceneKey: layer.sceneKey)
            let currentDiskRevision = max(self.sceneRevisions[revisionKey] ?? 0, disk.revision)
            let annDir = self.annotationDirectoryURL(for: itemID)
            let stem = self.sceneStorageStem(for: layer.sceneKey)

            // 乐观锁冲突检测：另一窗口已写入更高版本 -> 保留磁盘最新稿，将本次修改以两阶段提交另存为冲突备份
            if let base = expectedBaseRevision, currentDiskRevision > base {
                do {
                    let conflictURL = try self.writeConflictBackup(
                        layer: layer,
                        in: annDir,
                        stem: stem,
                        baseRevision: base
                    )
                    return SceneLayerSaveResult(
                        itemID: itemID,
                        sceneKey: layer.sceneKey,
                        savedRevision: currentDiskRevision,
                        didDetectConflict: true,
                        conflictBackupURL: conflictURL,
                        status: .conflict,
                        errorMessage: nil
                    )
                } catch {
                    return SceneLayerSaveResult(
                        itemID: itemID,
                        sceneKey: layer.sceneKey,
                        savedRevision: currentDiskRevision,
                        didDetectConflict: false,
                        conflictBackupURL: nil,
                        status: .failed,
                        errorMessage: "写入冲突备份失败：\(error.localizedDescription)"
                    )
                }
            }

            let highestRevision = max(currentDiskRevision, expectedBaseRevision ?? 0)
            guard highestRevision < Int.max else {
                return SceneLayerSaveResult(
                    itemID: itemID, sceneKey: layer.sceneKey, savedRevision: currentDiskRevision,
                    didDetectConflict: false, conflictBackupURL: nil, status: .failed,
                    errorMessage: "图层版本号异常，原文件已保留。"
                )
            }
            let nextRevision = highestRevision + 1
            let metadataURL = annDir.appending(path: "\(stem).json")
            let drawingURL = annDir.appending(path: "\(stem).pkdrawing")
            do {
                if disk.needsBackup {
                    try self.preserveDamagedFiles([metadataURL, drawingURL], in: annDir)
                }
                try Self.writeSceneLayerFiles(
                    layer: layer,
                    revision: nextRevision,
                    annDir: annDir,
                    metadataURL: metadataURL,
                    drawingURL: drawingURL
                )
            } catch {
                // 写入失败绝不推进版本号、绝不发保存通知、绝不污染磁盘原文件
                return SceneLayerSaveResult(
                    itemID: itemID,
                    sceneKey: layer.sceneKey,
                    savedRevision: currentDiskRevision,
                    didDetectConflict: false,
                    conflictBackupURL: nil,
                    status: .failed,
                    errorMessage: "保存图层失败：\(error.localizedDescription)"
                )
            }

            self.sceneRevisions[revisionKey] = nextRevision
            self.unreadableDrawingKeys.remove(revisionKey)

            if !self.isCatalogSaveSuspended, let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                self.items[idx].modifiedAt = layer.updatedAt
                if layer.sceneKey != HTMLCoursewareDocument.globalBlackboardSceneKey {
                    self.items[idx].activeSceneKey = layer.sceneKey
                }
                self.scheduleCatalogSave()
            }

            var userInfo: [AnyHashable: Any] = [
                "itemID": itemID,
                "sceneKey": layer.sceneKey,
                "revision": nextRevision
            ]
            if let editorSessionID {
                userInfo["editorSessionID"] = editorSessionID
            }
            NotificationCenter.default.post(name: .inkBridgeSceneLayerDidSave, object: self, userInfo: userInfo)

            return SceneLayerSaveResult(
                itemID: itemID,
                sceneKey: layer.sceneKey,
                savedRevision: nextRevision,
                didDetectConflict: false,
                conflictBackupURL: nil,
                status: .saved,
                errorMessage: nil
            )
        }

        if immediately {
            let result = executeCommit()
            onComplete?(result)
            return result
        }

        let token = UUID()
        sceneSaveTaskTokens[taskKey] = token
        sceneSaveTasks[taskKey] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, self.sceneSaveTaskTokens[taskKey] == token else { return }
            self.sceneSaveTasks.removeValue(forKey: taskKey)
            self.sceneSaveTaskTokens.removeValue(forKey: taskKey)
            let result = executeCommit()
            onComplete?(result)
        }
        return nil
    }

    private func sceneRevisionCacheKey(itemID: UUID, sceneKey: String) -> String {
        "\(itemID.uuidString)::\(sceneKey)"
    }

    private func readDiskSceneRevision(itemID: UUID, sceneKey: String) -> Int {
        inspectSceneFiles(itemID: itemID, sceneKey: sceneKey).revision
    }

    private func readDrawingBytes(_ url: URL, itemID: UUID, sceneKey: String) -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { return Data() }
        do {
            let bytes = try Data(contentsOf: url)
            if bytes.isEmpty { noteUnreadableDrawing(itemID: itemID, sceneKey: sceneKey) }
            return bytes
        } catch {
            noteUnreadableDrawing(itemID: itemID, sceneKey: sceneKey)
            return Data()
        }
    }

    func noteUnreadableDrawing(itemID: UUID, sceneKey: String) {
        unreadableDrawingKeys.insert(sceneRevisionCacheKey(itemID: itemID, sceneKey: sceneKey))
    }

    /// 写盘前重查元数据、绘图长度及读取异常。旧文件没有长度字段，仍允许合法的纯文本图层。
    func inspectSceneFiles(itemID: UUID, sceneKey: String) -> (revision: Int, needsBackup: Bool) {
        let annDir = annotationDirectoryURL(for: itemID)
        let stem = sceneStorageStem(for: sceneKey)
        let metaURL = annDir.appending(path: "\(stem).json")
        let drawingURL = annDir.appending(path: "\(stem).pkdrawing")
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let hasDrawing = fm.fileExists(atPath: drawingURL.path, isDirectory: &isDirectory)
        let drawingIsDirectory = isDirectory.boolValue
        let unreadable = unreadableDrawingKeys.contains(sceneRevisionCacheKey(itemID: itemID, sceneKey: sceneKey))
        guard fm.fileExists(atPath: metaURL.path, isDirectory: &isDirectory) else {
            return (hasDrawing && !drawingIsDirectory ? 1 : 0, hasDrawing || unreadable)
        }
        if isDirectory.boolValue { return (0, true) }
        guard let metaData = try? Data(contentsOf: metaURL),
              let record = try? makeJSONDecoder().decode(SceneLayerMetadataRecord.self, from: metaData),
              record.sceneKey == sceneKey, (record.revision ?? 1) == record.readableRevision else {
            return (1, true)
        }
        let revision = record.readableRevision
        let byteCount: Int
        if hasDrawing {
            guard let info = try? drawingURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  info.isRegularFile == true, let size = info.fileSize, size > 0 else {
                return (revision, true)
            }
            byteCount = size
        } else {
            byteCount = 0
        }
        let invalidSize = record.drawingByteCount.map { $0 != byteCount } ?? false
        return (revision, unreadable || invalidSize || (record.layerSchemaVersion ?? 1) > 2)
    }

    /// 异常图层首次再次写入时，把尚存的原始文件逐字节保存在独立子目录。
    /// 任一文件不可读取、备份或校验失败时直接拒绝本次写入，保留脏标记供重试。
    private func preserveDamagedFiles(_ originals: [URL], in directory: URL) throws {
        let folder = directory.appending(path: "Recovery", directoryHint: .isDirectory)
            .appending(path: "\(Self.makeBackupTimestamp())-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fm = FileManager.default
        let sources = originals.filter { fm.fileExists(atPath: $0.path) }
        guard !sources.isEmpty else { return }
        for source in sources {
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for source in sources {
            let backup = folder.appending(path: source.lastPathComponent)
            let bytes = try Data(contentsOf: source)
            try bytes.write(to: backup, options: .atomic)
            guard try Data(contentsOf: backup) == bytes else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func writeConflictBackup(
        layer: HTMLSceneLayerState,
        in annDir: URL,
        stem: String,
        baseRevision: Int
    ) throws -> URL {
        let stamp = Self.makeBackupTimestamp() + "-" + UUID().uuidString
        let conflictMetaURL = annDir.appending(path: "\(stem).conflict-\(stamp).json")
        let conflictDrawingURL = annDir.appending(path: "\(stem).conflict-\(stamp).pkdrawing")
        try Self.writeSceneLayerFiles(
            layer: layer,
            revision: baseRevision,
            annDir: annDir,
            metadataURL: conflictMetaURL,
            drawingURL: conflictDrawingURL
        )
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: conflictMetaURL.path(percentEncoded: false), isDirectory: &isDir),
              !isDir.boolValue else {
            throw CocoaError(.fileWriteUnknown)
        }
        if !layer.drawingData.isEmpty {
            var isDrawDir: ObjCBool = false
            guard fm.fileExists(atPath: conflictDrawingURL.path(percentEncoded: false), isDirectory: &isDrawDir),
                  !isDrawDir.boolValue else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        return conflictMetaURL
    }

    /// 严格两阶段原子写入（先全部落盘至临时文件，再按「绘图 -> 元数据」顺序提交并在失败时回滚绘图，杜绝半写状态与静默吞错）。
    private nonisolated static func writeSceneLayerFiles(
        layer: HTMLSceneLayerState,
        revision: Int,
        annDir: URL,
        metadataURL: URL,
        drawingURL: URL
    ) throws {
        let fm = FileManager.default
        let annDirPath = annDir.path(percentEncoded: false)
        var annIsDir: ObjCBool = false
        if fm.fileExists(atPath: annDirPath, isDirectory: &annIsDir) {
            if !annIsDir.boolValue {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            try fm.createDirectory(at: annDir, withIntermediateDirectories: true)
        }

        let metaPath = metadataURL.path(percentEncoded: false)
        var metaIsDir: ObjCBool = false
        if fm.fileExists(atPath: metaPath, isDirectory: &metaIsDir), metaIsDir.boolValue {
            throw CocoaError(.fileWriteFileExists)
        }

        let drawPath = drawingURL.path(percentEncoded: false)
        var drawIsDir: ObjCBool = false
        if fm.fileExists(atPath: drawPath, isDirectory: &drawIsDir), drawIsDir.boolValue {
            throw CocoaError(.fileWriteFileExists)
        }

        let record = SceneLayerMetadataRecord(
            sceneKey: layer.sceneKey,
            sceneTitle: layer.sceneTitle,
            sourceSceneIdentity: layer.sourceSceneIdentity,
            layerSchemaVersion: layer.layerSchemaVersion,
            tapes: layer.tapes,
            textBoxes: layer.textBoxes,
            pinnedAICards: layer.pinnedAICards,
            stickyNotes: layer.stickyNotes.isEmpty ? nil : layer.stickyNotes,
            scrollAnchors: layer.scrollAnchors.isEmpty ? nil : layer.scrollAnchors,
            drawingByteCount: layer.drawingData.count,
            lastScrollOffset: layer.lastScrollOffset,
            updatedAt: layer.updatedAt,
            revision: revision
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let metaBytes = try encoder.encode(record)

        let stageToken = UUID().uuidString.lowercased()
        let baseName = metadataURL.deletingPathExtension().lastPathComponent
        let tmpDrawingURL = annDir.appending(path: ".\(baseName).\(stageToken).pkdrawing.tmp")
        let tmpMetaURL = annDir.appending(path: ".\(baseName).\(stageToken).json.tmp")
        let rollbackDrawingURL = annDir.appending(path: ".\(baseName).\(stageToken).pkdrawing.rollback")

        var drawingMutated = false
        var hadPreviousDrawing = false

        do {
            // 第一阶段：先将全部数据完整写入临时文件
            if !layer.drawingData.isEmpty {
                try layer.drawingData.write(to: tmpDrawingURL, options: .atomic)
            }
            try metaBytes.write(to: tmpMetaURL, options: .atomic)

            // 第二阶段：先备份旧绘图以备回滚，再按「绘图 -> 元数据」顺序提交
            if fm.fileExists(atPath: drawPath) {
                try fm.copyItem(at: drawingURL, to: rollbackDrawingURL)
                hadPreviousDrawing = true
            }

            if layer.drawingData.isEmpty {
                if fm.fileExists(atPath: drawPath) {
                    try fm.removeItem(at: drawingURL)
                    drawingMutated = true
                }
            } else {
                if fm.fileExists(atPath: drawPath) {
                    _ = try fm.replaceItemAt(drawingURL, withItemAt: tmpDrawingURL, backupItemName: nil, options: [])
                } else {
                    try fm.moveItem(at: tmpDrawingURL, to: drawingURL)
                }
                drawingMutated = true
            }

            if fm.fileExists(atPath: metaPath) {
                _ = try fm.replaceItemAt(metadataURL, withItemAt: tmpMetaURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: tmpMetaURL, to: metadataURL)
            }

            if hadPreviousDrawing {
                try? fm.removeItem(at: rollbackDrawingURL)
            }
        } catch {
            // 清理暂存临时文件；若绘图已提交而元数据提交失败，回滚恢复原绘图文件避免新旧错配
            try? fm.removeItem(at: tmpDrawingURL)
            try? fm.removeItem(at: tmpMetaURL)
            if drawingMutated {
                if hadPreviousDrawing, fm.fileExists(atPath: rollbackDrawingURL.path(percentEncoded: false)) {
                    if fm.fileExists(atPath: drawPath) {
                        _ = try? fm.replaceItemAt(drawingURL, withItemAt: rollbackDrawingURL, backupItemName: nil, options: [])
                    } else {
                        try? fm.moveItem(at: rollbackDrawingURL, to: drawingURL)
                    }
                } else if !hadPreviousDrawing {
                    try? fm.removeItem(at: drawingURL)
                }
            }
            try? fm.removeItem(at: rollbackDrawingURL)
            throw error
        }
    }

    /// 立即持久化整份 `HTMLCoursewareDocument` 的所有图层与黑板层。
    func saveDocument(_ document: HTMLCoursewareDocument) {
        if let idx = items.firstIndex(where: { $0.id == document.id }) {
            items[idx].isGlobalBlackboardActive = document.isGlobalBlackboardActive
            items[idx].modifiedAt = document.updatedAt
            if let refWidth = document.referenceViewportWidth {
                items[idx].referenceViewportWidth = refWidth
            }
        }
        for layer in document.layers.values {
            saveSceneLayer(layer, for: document.id, immediately: true)
        }
        saveSceneLayer(document.globalBlackboardLayer, for: document.id, immediately: true)
        // 逐层保存会更新活动页面，不能让字典的随机遍历顺序决定再次打开课件时显示哪一页。
        if let idx = items.firstIndex(where: { $0.id == document.id }) {
            items[idx].activeSceneKey = document.activeSceneKey
        }
        flushCatalogNow()
    }

    /// 持久化指定 HTML 课件锁定的参考 CSS 视口宽度（供 Stage Manager / Split View 窗口化防重排漂移使用）。
    func setReferenceViewportWidth(_ width: Double?, for itemID: UUID) {
        guard !isCatalogSaveSuspended,
              let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        if let old = items[idx].referenceViewportWidth, let newW = width, abs(old - newW) < 0.5 {
            return
        }
        if items[idx].referenceViewportWidth == nil && width == nil {
            return
        }
        items[idx].referenceViewportWidth = width
        scheduleCatalogSave()
    }

    /// 便捷读取指定 `sceneKey` 的 `PKDrawing`。
    func loadDrawing(itemID: UUID, sceneKey: String) -> PKDrawing {
        let drawingURL = annotationDirectoryURL(for: itemID)
            .appending(path: "\(sceneStorageStem(for: sceneKey)).pkdrawing")
        guard let data = try? Data(contentsOf: drawingURL),
              let drawing = try? PKDrawing(data: data) else {
            return PKDrawing()
        }
        return drawing
    }

    /// 便捷读取指定 `sceneKey` 的独立图层状态。
    func loadSceneLayer(itemID: UUID, sceneKey: String) -> HTMLSceneLayerState {
        let annDir = annotationDirectoryURL(for: itemID)
        let stem = sceneStorageStem(for: sceneKey)
        let metaURL = annDir.appending(path: "\(stem).json")
        let drawingURL = annDir.appending(path: "\(stem).pkdrawing")
        let drawingData = readDrawingBytes(drawingURL, itemID: itemID, sceneKey: sceneKey)
        if let metaData = try? Data(contentsOf: metaURL),
           let record = try? makeJSONDecoder().decode(SceneLayerMetadataRecord.self, from: metaData),
           record.sceneKey == sceneKey {
            let revKey = sceneRevisionCacheKey(itemID: itemID, sceneKey: record.sceneKey)
            sceneRevisions[revKey] = max(sceneRevisions[revKey] ?? 0, record.readableRevision)
            return HTMLSceneLayerState(
                sceneKey: record.sceneKey,
                sceneTitle: record.sceneTitle,
                drawingData: drawingData,
                tapes: record.tapes,
                textBoxes: record.textBoxes,
                pinnedAICards: record.pinnedAICards ?? [],
                stickyNotes: record.stickyNotes ?? [],
                scrollAnchors: record.scrollAnchors ?? [:],
                lastScrollOffset: record.lastScrollOffset,
                updatedAt: record.updatedAt,
                sourceSceneIdentity: record.sourceSceneIdentity,
                layerSchemaVersion: record.layerSchemaVersion ?? 1
            )
        }
        return HTMLSceneLayerState(sceneKey: sceneKey, drawingData: drawingData)
    }

    // MARK: - 内部持久化与工具方法

    private func importedItem(
        _ package: ImportedCoursewarePackage,
        subjectId: UUID?,
        dividerId: UUID?
    ) -> HTMLCoursewareItem {
        HTMLCoursewareItem(
            id: package.id,
            title: package.title,
            subjectId: subjectId,
            dividerId: dividerId,
            kind: package.documentType,
            entryFileURL: package.entryFileURL,
            bundleDirectoryURL: package.bundleDirectoryURL,
            packageDirectoryName: package.bundleDirectoryURL.lastPathComponent,
            entryRelativePath: package.entryRelativePath,
            liveURL: package.sourceURL,
            createdAt: package.importedAt,
            modifiedAt: package.importedAt,
            isFavorite: false,
            thumbnailData: nil,
            extractedFileCount: package.extractedFileCount,
            totalBytes: package.totalBytes
        )
    }

    private func registerImportedPackage(
        _ package: ImportedCoursewarePackage,
        subjectId: UUID?,
        dividerId: UUID?
    ) -> HTMLCoursewareItem {
        let item = importedItem(package, subjectId: subjectId, dividerId: dividerId)
        // 目录处于损坏只读保护态时拒绝落入内存列表并立即清理刚解压的孤儿包目录
        guard !isCatalogSaveSuspended else {
            try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
            return item
        }
        items.insert(item, at: 0)
        scheduleCatalogSave()
        return item
    }

    private func resolveOrCreateSubject(named rawName: String?) -> CoursewareSubject? {
        guard let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "未分类" else {
            return nil
        }
        if let existing = subjects.first(where: { $0.name == trimmed }) {
            return existing
        }
        return createSubject(name: trimmed)
    }

    private func currentSubjectNamesForLAN() -> [String] {
        let names = subjects.map(\.name)
        return names.isEmpty ? ["未分类", "数学", "物理", "英语"] : names
    }

    private func matchingFolder(forSubjectName name: String?, in library: LibraryStore) -> FolderRecord? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return existingFolder(named: trimmed, in: library)
    }

    private func linkedFolder(forSubjectId subjectId: UUID?, in library: LibraryStore) -> FolderRecord? {
        guard let subjectId, let subj = subjects.first(where: { $0.id == subjectId }) else { return nil }
        if let fid = subj.linkedFolderID, let match = fetchFolder(id: fid, in: library) {
            return match
        }
        return existingFolder(named: subj.name, in: library)
    }

    private func existingFolder(named name: String, in library: LibraryStore) -> FolderRecord? {
        let folders = (try? library.context.fetch(FetchDescriptor<FolderRecord>())) ?? []
        return folders.first { $0.name == name }
    }

    private func fetchFolder(id: UUID, in library: LibraryStore) -> FolderRecord? {
        let folders = (try? library.context.fetch(FetchDescriptor<FolderRecord>())) ?? []
        return folders.first { $0.id == id }
    }

    private func annotationDirectoryURL(for itemID: UUID) -> URL {
        annotationsRootURL.appending(path: itemID.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// 检查指定课件是否已有已保存的笔迹/胶带/文本框/AI 卡片批注文件。
    func hasAnnotations(for itemID: UUID) -> Bool {
        let annDir = annotationDirectoryURL(for: itemID)
        guard let files = try? FileManager.default.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil) else {
            return false
        }
        return files.contains { $0.pathExtension == "json" || $0.pathExtension == "pkdrawing" }
    }

    private func thumbnailFileURL(for itemID: UUID) -> URL {
        thumbnailsRootURL.appending(path: "\(itemID.uuidString.lowercased()).jpg")
    }

    private func sceneStorageStem(for sceneKey: String) -> String {
        if sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            return "global_blackboard"
        }
        let digest = SHA256.hash(data: Data(sceneKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "scene_\(hex.prefix(24))"
    }

    private func ensureDirectoriesExist() {
        let fm = FileManager.default
        for dir in [rootURL, packagesRootURL, annotationsRootURL, thumbnailsRootURL] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - 目录加载保护与恢复入口（防损坏/不兼容版本被空目录覆盖）

    /// 重试从磁盘读取 `catalog.json`；若恢复成功则解除自动保存暂停并返回 `true`。
    @discardableResult
    func retryLoadCatalog() -> Bool {
        let outcome = loadCatalogFromDisk()
        switch outcome {
        case .loaded:
            return true
        case .missingFile:
            catalogLoadError = nil
            isCatalogSaveSuspended = false
            seedDefaultGroupsIfNeeded()
            return true
        case .failed:
            return false
        }
    }

    /// 在严格验证存在可读且与当前 `catalog.json` 逐字节一致的备份文件后，先将全新默认目录原子写盘并重新读回解码校验成功，
    /// 才允许更新内存目录、解除自动保存暂停并返回 `true`（修复 N6）。
    /// 若备份失败或新目录写盘/校验失败，立即中止重建、保持原 `catalog.json` 与 `isCatalogSaveSuspended = true` 并返回 `false`。
    @discardableResult
    func resetCatalogAfterBackup() -> Bool {
        let catalogPath = catalogFileURL.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: catalogPath) {
            guard let currentOriginalBytes = try? Data(contentsOf: catalogFileURL) else {
                catalogLoadError = "目录重建已中止：无法读取当前 catalog.json 原件，已保持保护状态避免数据丢失。"
                isCatalogSaveSuspended = true
                return false
            }

            if !hasVerifiedCatalogBackup(matching: currentOriginalBytes) {
                if let newBackup = createCatalogBackup(originalData: currentOriginalBytes) {
                    catalogBackupFileURL = newBackup
                }
            }

            guard hasVerifiedCatalogBackup(matching: currentOriginalBytes) else {
                catalogLoadError = "目录重建已中止：未能创建可读且与原文件逐字节一致的备份文件，原 catalog.json 已原样保留。"
                isCatalogSaveSuspended = true
                return false
            }
        }

        let freshDivider = CoursewareDivider(name: "我的课程", isExpanded: true, sortOrder: 0)
        let freshSubjects = [
            CoursewareSubject(dividerId: freshDivider.id, name: "数学", colorHex: "#1E78FF", iconName: "function", sortOrder: 0),
            CoursewareSubject(dividerId: freshDivider.id, name: "物理", colorHex: "#0D9488", iconName: "atom", sortOrder: 1),
            CoursewareSubject(dividerId: freshDivider.id, name: "英语", colorHex: "#D97706", iconName: "book", sortOrder: 2)
        ]
        let freshToolBar = FavoriteToolBarCollection()
        let freshSnapshot = CoursewareCatalogSnapshot(
            schemaVersion: CoursewareCatalogSnapshot.currentSchemaVersion,
            dividers: [freshDivider],
            subjects: freshSubjects,
            items: [],
            favoriteToolBar: freshToolBar,
            dismissedLibraryFolderIDs: nil
        )

        // 先将新目录原子写盘并重新读回解码校验成功；任一步失败均严禁清空内存或解除保护态
        do {
            try writeCatalogSnapshotAtomicallyAndVerify(freshSnapshot)
        } catch {
            catalogLoadError = "目录重建失败：无法将全新目录写入磁盘（\(error.localizedDescription)），已保留原文件与备份并保持保护状态。"
            isCatalogSaveSuspended = true
            return false
        }

        catalogSaveTask?.cancel()
        catalogSaveTask = nil
        isHydratingCatalog = true
        dividers = [freshDivider]
        subjects = freshSubjects
        items = []
        trashedItems = []
        dismissedLibraryFolderIDs = []
        favoriteToolBar = freshToolBar
        isHydratingCatalog = false

        catalogLoadError = nil
        isCatalogSaveSuspended = false
        return true
    }

    private func writeCatalogSnapshotAtomicallyAndVerify(_ snapshot: CoursewareCatalogSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        ensureDirectoriesExist()
        try data.write(to: catalogFileURL, options: .atomic)

        var isDir: ObjCBool = false
        let catalogPath = catalogFileURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: catalogPath, isDirectory: &isDir),
              !isDir.boolValue else {
            throw CocoaError(.fileWriteUnknown)
        }
        let readBack = try Data(contentsOf: catalogFileURL)
        guard readBack == data else {
            throw CocoaError(.fileWriteUnknown)
        }
        let decoded = try makeJSONDecoder().decode(CoursewareCatalogSnapshot.self, from: readBack)
        guard (1...CoursewareCatalogSnapshot.currentSchemaVersion).contains(decoded.schemaVersion) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private func hasVerifiedCatalogBackup(matching expectedBytes: Data) -> Bool {
        guard let backupURL = catalogBackupFileURL else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: backupURL.path(percentEncoded: false), isDirectory: &isDir),
              !isDir.boolValue,
              let backupBytes = try? Data(contentsOf: backupURL) else {
            return false
        }
        return backupBytes == expectedBytes
    }

    private func seedDefaultGroupsIfNeeded() {
        guard !isCatalogSaveSuspended else { return }
        guard dividers.isEmpty && subjects.isEmpty else { return }
        let divider = CoursewareDivider(name: "我的课程", isExpanded: true, sortOrder: 0)
        dividers = [divider]
        subjects = [
            CoursewareSubject(dividerId: divider.id, name: "数学", colorHex: "#1E78FF", iconName: "function", sortOrder: 0),
            CoursewareSubject(dividerId: divider.id, name: "物理", colorHex: "#0D9488", iconName: "atom", sortOrder: 1),
            CoursewareSubject(dividerId: divider.id, name: "英语", colorHex: "#D97706", iconName: "book", sortOrder: 2)
        ]
        scheduleCatalogSave()
    }

    private func loadCatalogFromDisk() -> CatalogLoadOutcome {
        let catalogPath = catalogFileURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: catalogPath) else {
            catalogLoadError = nil
            isCatalogSaveSuspended = false
            return .missingFile
        }

        let data: Data
        do {
            data = try Data(contentsOf: catalogFileURL)
        } catch {
            enterCatalogLoadFailureState(
                reason: "读取目录文件失败（\(error.localizedDescription)），已暂停自动保存以保护原文件。",
                originalData: nil
            )
            return .failed
        }

        let snapshot: CoursewareCatalogSnapshot
        do {
            snapshot = try makeJSONDecoder().decode(CoursewareCatalogSnapshot.self, from: data)
        } catch {
            enterCatalogLoadFailureState(
                reason: "目录文件解析失败（格式不完整或已损坏），已保留原文件并暂停自动保存。",
                originalData: data
            )
            return .failed
        }

        guard (1...CoursewareCatalogSnapshot.currentSchemaVersion).contains(snapshot.schemaVersion) else {
            enterCatalogLoadFailureState(
                reason: "不支持的目录版本（schemaVersion = \(snapshot.schemaVersion)），已保留原文件并暂停自动保存。",
                originalData: data
            )
            return .failed
        }

        catalogLoadError = nil
        isCatalogSaveSuspended = false

        isHydratingCatalog = true
        defer { isHydratingCatalog = false }

        self.dividers = snapshot.dividers
        self.subjects = snapshot.subjects
        self.dismissedLibraryFolderIDs = snapshot.dismissedLibraryFolderIDs ?? []
        if let savedBar = snapshot.favoriteToolBar {
            self.favoriteToolBar = savedBar
        }
        // 重新锚定本地文件路径并水合缩略图缓存
        let hydrated = snapshot.items.map { item in
            var copy = item
            if let resolvedBundle = copy.resolvedBundleDirectoryURL(packagesRoot: packagesRootURL) {
                copy.bundleDirectoryURL = resolvedBundle
            }
            if let resolvedEntry = copy.resolvedEntryFileURL(packagesRoot: packagesRootURL) {
                copy.entryFileURL = resolvedEntry
            }
            if copy.thumbnailData == nil {
                let thumbURL = thumbnailFileURL(for: copy.id)
                copy.thumbnailData = try? Data(contentsOf: thumbURL)
            }
            return copy
        }
        self.items = hydrated.filter { $0.deletedAt == nil }
        self.trashedItems = hydrated.filter { $0.deletedAt != nil }
        return .loaded
    }

    private func enterCatalogLoadFailureState(reason: String, originalData: Data?) {
        catalogSaveTask?.cancel()
        catalogSaveTask = nil
        isCatalogSaveSuspended = true
        catalogLoadError = reason
        if catalogBackupFileURL == nil {
            catalogBackupFileURL = createCatalogBackup(originalData: originalData)
        }
    }

    private func createCatalogBackup(originalData: Data?) -> URL? {
        ensureDirectoriesExist()
        let fm = FileManager.default
        let expectedBytes: Data
        if let originalData {
            expectedBytes = originalData
        } else if let diskBytes = try? Data(contentsOf: catalogFileURL) {
            expectedBytes = diskBytes
        } else {
            return nil
        }

        let stamp = Self.makeBackupTimestamp()
        let backupURL = rootURL.appending(path: "catalog.backup.\(stamp).json")
        let backupPath = backupURL.path(percentEncoded: false)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: backupPath, isDirectory: &isDir), isDir.boolValue {
            return nil
        }

        do {
            try expectedBytes.write(to: backupURL, options: .atomic)
            var verifyDir: ObjCBool = false
            guard fm.fileExists(atPath: backupPath, isDirectory: &verifyDir),
                  !verifyDir.boolValue,
                  let readBack = try? Data(contentsOf: backupURL),
                  readBack == expectedBytes else {
                return nil
            }
            return backupURL
        } catch {
            return nil
        }
    }

    private static func makeBackupTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }

    private func scheduleCatalogSave() {
        guard !isCatalogSaveSuspended else { return }
        catalogSaveTask?.cancel()
        catalogSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.flushCatalogNow()
        }
    }

    /// 立即原子落盘目录快照（缩略图二进制存于独立文件，避免 JSON 膨胀）。
    /// 当 `isCatalogSaveSuspended == true`（目录解析失败）时严格跳过，绝不覆盖原文件。
    func flushCatalogNow() {
        guard !isCatalogSaveSuspended else { return }
        let snapshot = catalogSnapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        ensureDirectoriesExist()
        try? data.write(to: catalogFileURL, options: .atomic)
    }

    private func catalogSnapshot(entries: [HTMLCoursewareItem]? = nil) -> CoursewareCatalogSnapshot {
        let strippedItems = (entries ?? (items + trashedItems)).map { item -> HTMLCoursewareItem in
            var copy = item
            copy.thumbnailData = nil
            return copy
        }
        return CoursewareCatalogSnapshot(
            schemaVersion: CoursewareCatalogSnapshot.currentSchemaVersion,
            dividers: dividers,
            subjects: subjects,
            items: strippedItems,
            favoriteToolBar: favoriteToolBar,
            dismissedLibraryFolderIDs: dismissedLibraryFolderIDs.isEmpty ? nil : dismissedLibraryFolderIDs
        )
    }

    private func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
