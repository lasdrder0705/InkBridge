import CoreGraphics
import Foundation
import InkBridgeKit
import Observation
import PencilKit
import UIKit

// MARK: - 跨模块公开接口契约（严格对齐 #13，供 HomeQADeskView 与双编辑器直接调用）

/// 套索或页面取材的图像发送形态。
public enum LessonMaterialAttachMode: String, CaseIterable, Identifiable, Sendable {
    case composite        // 手写 + 底图合成图
    case inkOnly          // 仅选中手写
    case fullViewport     // 当前完整视口截图
    case dualAttachments  // 分离双图（手写图 + 页面截图同时发送）

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .composite: return "手写 + 底图合成"
        case .inkOnly: return "仅选中手写"
        case .fullViewport: return "整页视口截图"
        case .dualAttachments: return "分离双图对照"
        }
    }

    public var shortTitle: String {
        switch self {
        case .composite: return "合成图"
        case .inkOnly: return "仅手写"
        case .fullViewport: return "整页"
        case .dualAttachments: return "双图"
        }
    }
}

/// 从纸页、HTML 课件、结果卡或首页上传送入讲题会话的素材草稿。
public struct LessonMaterialDraft: Sendable {
    public var source: LessonSource
    public var compositeImageData: Data?
    public var inkOnlyImageData: Data?
    public var backdropImageData: Data?
    public var fullViewportImageData: Data?
    public var preferredMode: LessonMaterialAttachMode
    public var existingResultSteps: [AISolutionStep]
    public var existingSummary: String
    public var initialQuestion: String?
    public var initialGeometrySpec: GeometrySpec?

    public init(
        source: LessonSource,
        compositeImageData: Data? = nil,
        inkOnlyImageData: Data? = nil,
        backdropImageData: Data? = nil,
        fullViewportImageData: Data? = nil,
        preferredMode: LessonMaterialAttachMode = .composite,
        existingResultSteps: [AISolutionStep] = [],
        existingSummary: String = "",
        initialQuestion: String? = nil,
        initialGeometrySpec: GeometrySpec? = nil
    ) {
        self.source = source
        self.compositeImageData = compositeImageData
        self.inkOnlyImageData = inkOnlyImageData
        self.backdropImageData = backdropImageData
        self.fullViewportImageData = fullViewportImageData
        self.preferredMode = preferredMode
        self.existingResultSteps = existingResultSteps
        self.existingSummary = existingSummary
        self.initialQuestion = initialQuestion
        self.initialGeometrySpec = initialGeometrySpec
    }

    /// 按当前选择的附加模式解析可用的展示主图（仅作核对条预览与左图底图，绝不私自修改原笔记）。
    public func primaryPreviewData(for mode: LessonMaterialAttachMode) -> Data? {
        switch mode {
        case .composite:
            return compositeImageData ?? backdropImageData ?? fullViewportImageData ?? inkOnlyImageData
        case .inkOnly:
            return inkOnlyImageData ?? compositeImageData ?? fullViewportImageData ?? backdropImageData
        case .fullViewport:
            return fullViewportImageData ?? compositeImageData ?? backdropImageData ?? inkOnlyImageData
        case .dualAttachments:
            return compositeImageData ?? backdropImageData ?? inkOnlyImageData ?? fullViewportImageData
        }
    }

    /// 返回当前草稿支持切换的所有有效附加模式。
    public var availableAttachModes: [LessonMaterialAttachMode] {
        var modes: [LessonMaterialAttachMode] = []
        if compositeImageData != nil { modes.append(.composite) }
        if inkOnlyImageData != nil { modes.append(.inkOnly) }
        if fullViewportImageData != nil { modes.append(.fullViewport) }
        if inkOnlyImageData != nil && (backdropImageData != nil || fullViewportImageData != nil) {
            modes.append(.dualAttachments)
        }
        return modes
    }
}

/// 讲题内容「保留」回写方式（首版一次确认仅选一种输出类型，保证一次保留对应一次撤销）。
public enum LessonSaveTargetMode: String, CaseIterable, Identifiable, Sendable {
    case editableInk           // 保留可编辑笔迹至原页/原层
    case boardSnapshotImage    // 保留当前静态画面至原页
    case pinnedDynamicGeometry // 保留动态二维几何图卡
    case newNotebook           // 保存为新笔记（首页答疑台用）

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .editableInk: return "保留可编辑笔迹"
        case .boardSnapshotImage: return "保留当前静态画面"
        case .pinnedDynamicGeometry: return "保留动态几何图卡"
        case .newNotebook: return "保存为新笔记"
        }
    }

    public var subtitle: String {
        switch self {
        case .editableInk: return "仅追加本次确认的新增线条，一次撤销不影响原笔记"
        case .boardSnapshotImage: return "写入当前可见静态图，后续仍可从历史重开动态讲解"
        case .pinnedDynamicGeometry: return "以离线 JSXGraph 图卡贴页，保留当前确认参数"
        case .newNotebook: return "在书架创建独立笔记并写入本次讲题画面"
        }
    }
}

/// 经用户确认后交付给宿主编辑器或书架落盘的保存载荷（含幂等 `saveID`）。
public struct LessonSavePayload: Sendable {
    public var saveID: UUID
    public var mode: LessonSaveTargetMode
    public var boardStrokes: [[CGPoint]] // board550 坐标系折线
    public var strokeColorsHex: [String]
    public var snapshotPNGData: Data?
    public var staticSVG: String?
    public var geometrySpec: GeometrySpec?
    public var geometryState: GeometryState?
    public var title: String
    public var summary: String
    public var targetSource: LessonSource

    public init(
        saveID: UUID = UUID(),
        mode: LessonSaveTargetMode,
        boardStrokes: [[CGPoint]] = [],
        strokeColorsHex: [String] = [],
        snapshotPNGData: Data? = nil,
        staticSVG: String? = nil,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        title: String = "",
        summary: String = "",
        targetSource: LessonSource
    ) {
        self.saveID = saveID
        self.mode = mode
        self.boardStrokes = boardStrokes
        self.strokeColorsHex = strokeColorsHex
        self.snapshotPNGData = snapshotPNGData
        self.staticSVG = staticSVG
        self.geometrySpec = geometrySpec
        self.geometryState = geometryState
        self.title = title
        self.summary = summary
        self.targetSource = targetSource
    }
}

/// 讲题板展现形态。
public enum LessonBoardPresentationMode: Sendable {
    case embeddedPanel   // 编辑器内浮窗/并排讲题板
    case fullScreenDesk  // 首页独立全屏答疑台
}

// MARK: - 纯净外接显示器投屏中心（规范第 12.4 节）

/// 全局外接学生屏讲题快照分发中心：
/// 仅发布 `LessonPresentationSnapshot`（已公开图元、笔尖、高亮与可选已听字幕）及教师公开板书批注/原图视角，
/// 严格隔离教师输入框、聊天记录、私密取材预览、下一步计划与未揭晓答案。
@MainActor
@Observable
public final class LessonExternalProjectionHub {
    public static let shared = LessonExternalProjectionHub()

    public private(set) var activeSnapshot: LessonPresentationSnapshot?
    public private(set) var activeWindowID: String?
    public private(set) var showSubtitles: Bool = true
    /// 仅在存在获准裁切底图时提供给外屏合成，不含整页未裁切原图。
    public private(set) var authorizedBackdropPNGData: Data?
    public private(set) var authorizedBackdropRect: LessonRect?
    /// 仅接收已公开的题干裁片，始终与本窗口当前的题图配对。
    public private(set) var questionTextImage: UIImage?
    /// 外接屏同步画布主题与布局模式（与讲题板一致）。
    public private(set) var canvasTheme: LessonCanvasTheme = .warmIvory
    public private(set) var boardLayoutMode: AITeachingBoardLayoutMode = .auto
    /// 教师在讲题白板上的实时手写批注（board550 坐标系，实时同步至观众屏）。
    public private(set) var teacherAnnotationDrawing: PKDrawing = PKDrawing()
    /// 切换「原题」视图与双指缩放/平移视口（仅在教师主动查看已核准原题时同步至外接屏）。
    public private(set) var showingOriginalSourceOnly: Bool = false
    public private(set) var originalQuestionImage: UIImage?
    public private(set) var originalQuestionNormalizedViewport: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// 动态二维几何当前确认态静态快照（供外接观众屏同步实时几何变换）。
    public private(set) var geometrySnapshotImage: UIImage?
    public private(set) var updatedAt: Date = .distantPast

    private init() {}

    public func update(
        windowID: String,
        snapshot: LessonPresentationSnapshot,
        showSubtitles: Bool
    ) {
        if activeWindowID != windowID {
            questionTextImage = nil
            authorizedBackdropPNGData = nil
            authorizedBackdropRect = nil
            teacherAnnotationDrawing = PKDrawing()
            showingOriginalSourceOnly = false
            originalQuestionImage = nil
            originalQuestionNormalizedViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
            geometrySnapshotImage = nil
        }
        self.activeWindowID = windowID
        self.activeSnapshot = snapshot
        self.showSubtitles = showSubtitles
        self.updatedAt = Date()
    }

    public func updateBackdrop(
        windowID: String,
        pngData: Data?,
        boardRect: LessonRect?
    ) {
        guard activeWindowID == nil || activeWindowID == windowID else { return }
        self.authorizedBackdropPNGData = pngData
        self.authorizedBackdropRect = boardRect
        self.updatedAt = Date()
    }

    public func updateQuestionTextImage(windowID: String, image: UIImage?) {
        guard activeWindowID == windowID else { return }
        questionTextImage = image
        updatedAt = Date()
    }

    public func updateDisplayStyle(
        windowID: String,
        canvasTheme: LessonCanvasTheme,
        boardLayoutMode: AITeachingBoardLayoutMode
    ) {
        guard activeWindowID == nil || activeWindowID == windowID else { return }
        guard self.canvasTheme != canvasTheme || self.boardLayoutMode != boardLayoutMode else { return }
        self.canvasTheme = canvasTheme
        self.boardLayoutMode = boardLayoutMode
        self.updatedAt = Date()
    }

    public func updateTeacherAnnotation(windowID: String, drawing: PKDrawing) {
        guard activeWindowID == nil || activeWindowID == windowID else { return }
        self.teacherAnnotationDrawing = drawing
        self.updatedAt = Date()
    }

    public func updateOriginalSourceMode(
        windowID: String,
        showingOriginalOnly: Bool,
        originalImage: UIImage?,
        normalizedViewport: CGRect
    ) {
        guard activeWindowID == nil || activeWindowID == windowID else { return }
        self.showingOriginalSourceOnly = showingOriginalOnly
        self.originalQuestionImage = originalImage
        self.originalQuestionNormalizedViewport = normalizedViewport
        self.updatedAt = Date()
    }

    public func updateGeometrySnapshot(windowID: String, image: UIImage?) {
        guard activeWindowID == nil || activeWindowID == windowID else { return }
        self.geometrySnapshotImage = image
        self.updatedAt = Date()
    }

    public func clear(windowID: String) {
        guard activeWindowID == windowID else { return }
        resetState()
    }

    public func clearAll() {
        resetState()
    }

    private func resetState() {
        activeSnapshot = nil
        activeWindowID = nil
        authorizedBackdropPNGData = nil
        authorizedBackdropRect = nil
        questionTextImage = nil
        canvasTheme = .warmIvory
        boardLayoutMode = .auto
        teacherAnnotationDrawing = PKDrawing()
        showingOriginalSourceOnly = false
        originalQuestionImage = nil
        originalQuestionNormalizedViewport = CGRect(x: 0, y: 0, width: 1, height: 1)
        geometrySnapshotImage = nil
        updatedAt = Date()
    }
}

// MARK: - 原子持久化讲题历史仓库（规范第 12.3 节）

/// 轻量索引条目（便于历史抽屉瞬时列表展示，不一次载入全部大检查点）。
public struct LessonHistoryIndexEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var summary: String
    public var sourceKind: LessonSourceKind
    public var documentID: String?
    public var pageID: UUID?
    public var courseID: String?
    public var sceneKey: String?
    public var layerKey: String?
    public var stepCount: Int
    public var completedStepCount: Int
    public var hasDynamicGeometry: Bool

    public init(
        id: UUID,
        createdAt: Date,
        updatedAt: Date,
        title: String,
        summary: String,
        sourceKind: LessonSourceKind,
        documentID: String? = nil,
        pageID: UUID? = nil,
        courseID: String? = nil,
        sceneKey: String? = nil,
        layerKey: String? = nil,
        stepCount: Int = 0,
        completedStepCount: Int = 0,
        hasDynamicGeometry: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title
        self.summary = summary
        self.sourceKind = sourceKind
        self.documentID = documentID
        self.pageID = pageID
        self.courseID = courseID
        self.sceneKey = sceneKey
        self.layerKey = layerKey
        self.stepCount = stepCount
        self.completedStepCount = completedStepCount
        self.hasDynamicGeometry = hasDynamicGeometry
    }
}

/// 完整可恢复的讲题历史记录（不含 WebView、原始录音、访问凭据或网络任务）。
public struct LessonHistoryRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var summary: String
    public var checkpoint: LessonCheckpoint
    public var plan: LessonPlan
    public var teachingStyle: LessonTeachingStyle
    public var geometrySpec: GeometrySpec?
    public var geometryState: GeometryState?
    public var staticSVGBackup: String?
    public var backdropJPEGData: Data?
    public var backdropBoardRect: LessonRect?
    public var questionHistory: [String]

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        title: String,
        summary: String,
        checkpoint: LessonCheckpoint,
        plan: LessonPlan,
        teachingStyle: LessonTeachingStyle = .detailed,
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        staticSVGBackup: String? = nil,
        backdropJPEGData: Data? = nil,
        backdropBoardRect: LessonRect? = nil,
        questionHistory: [String] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title
        self.summary = summary
        self.checkpoint = checkpoint
        self.plan = plan
        self.teachingStyle = teachingStyle
        self.geometrySpec = geometrySpec
        self.geometryState = geometryState
        self.staticSVGBackup = staticSVGBackup
        self.backdropJPEGData = backdropJPEGData
        self.backdropBoardRect = backdropBoardRect
        self.questionHistory = questionHistory
    }

    public var indexEntry: LessonHistoryIndexEntry {
        let completed = Set(checkpoint.shownHistory.lazy.filter { $0.percent >= 100 }.map(\.stepID))
        return LessonHistoryIndexEntry(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            title: title,
            summary: summary,
            sourceKind: checkpoint.source.kind,
            documentID: checkpoint.source.documentID,
            pageID: checkpoint.source.pageID,
            courseID: checkpoint.source.courseID,
            sceneKey: checkpoint.source.sceneKey,
            layerKey: checkpoint.source.layerKey,
            stepCount: plan.steps.count,
            completedStepCount: plan.steps.filter { completed.contains($0.stepID) }.count,
            hasDynamicGeometry: geometrySpec != nil
        )
    }
}

/// 讲题历史与检查点持久化仓库：先原子写完整快照再切换索引，保留上一有效版本应对异常中断；
/// 删除历史仅回收本历史独占文件，绝不破坏用户已保留至笔记的内容。
@MainActor
@Observable
public final class LessonHistoryStore {
    public static let shared = LessonHistoryStore()

    public private(set) var entries: [LessonHistoryIndexEntry] = []

    private let baseDirectory: URL
    private let recordsDirectory: URL
    private let indexURL: URL
    private let maxEntries = 120

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            root = appSupport.appendingPathComponent("InkBridge/TeachingHistory", isDirectory: true)
        }
        self.baseDirectory = root
        self.recordsDirectory = root.appendingPathComponent("records", isDirectory: true)
        self.indexURL = root.appendingPathComponent("index.json")
        ensureDirectories()
        reloadIndex()
    }

    public func reloadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([LessonHistoryIndexEntry].self, from: data) else {
            let backupURL = indexURL.appendingPathExtension("bak")
            if let bakData = try? Data(contentsOf: backupURL),
               let bakDecoded = try? JSONDecoder().decode([LessonHistoryIndexEntry].self, from: bakData) {
                entries = bakDecoded.sorted { $0.updatedAt > $1.updatedAt }
            } else {
                entries = []
            }
            return
        }
        entries = decoded.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveRecord(_ record: LessonHistoryRecord) {
        ensureDirectories()
        let fileURL = recordFileURL(for: record.id)
        let backupURL = fileURL.appendingPathExtension("bak")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let payload = try? encoder.encode(record) else { return }

        // 先保留上一有效版本，再原子写入新快照
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        }
        do {
            try payload.write(to: fileURL, options: .atomic)
        } catch {
            return
        }

        var next = entries.filter { $0.id != record.id }
        next.insert(record.indexEntry, at: 0)
        if next.count > maxEntries {
            let evicted = next.dropFirst(maxEntries)
            for item in evicted {
                removeRecordFiles(id: item.id)
            }
            next = Array(next.prefix(maxEntries))
        }
        entries = next
        persistIndex(next)
    }

    public func loadRecord(id: UUID) -> LessonHistoryRecord? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let primary = recordFileURL(for: id)
        if let data = try? Data(contentsOf: primary),
           let record = try? decoder.decode(LessonHistoryRecord.self, from: data) {
            return record
        }
        let backup = primary.appendingPathExtension("bak")
        if let data = try? Data(contentsOf: backup),
           let record = try? decoder.decode(LessonHistoryRecord.self, from: data) {
            return record
        }
        return nil
    }

    /// 仅删除历史记录本身独占文件，绝不影响用户已经保留至纸页或课件的内容。
    public func deleteRecord(id: UUID) {
        removeRecordFiles(id: id)
        entries.removeAll { $0.id == id }
        persistIndex(entries)
    }

    public func records(forDocumentID documentID: String?, courseID: String?) -> [LessonHistoryIndexEntry] {
        entries.filter { entry in
            if let doc = documentID, !doc.isEmpty {
                return entry.documentID == doc
            }
            if let course = courseID, !course.isEmpty {
                return entry.courseID == course
            }
            return true
        }
    }

    private func recordFileURL(for id: UUID) -> URL {
        recordsDirectory.appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    private func removeRecordFiles(id: UUID) {
        let primary = recordFileURL(for: id)
        try? FileManager.default.removeItem(at: primary)
        try? FileManager.default.removeItem(at: primary.appendingPathExtension("bak"))
    }

    private func persistIndex(_ list: [LessonHistoryIndexEntry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        let backup = indexURL.appendingPathExtension("bak")
        if FileManager.default.fileExists(atPath: indexURL.path) {
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: indexURL, to: backup)
        }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
    }
}

// MARK: - 公开画面光栅化与保存载荷构造器（规范第 12.1 & 12.2 节）

/// 从纯净公开快照生成可编辑笔迹折线、静态高清 PNG 与安全离线 SVG：
/// 严格排除瞬时笔尖、脉冲高亮、未公开步骤与未来答案。
public enum LessonSavePayloadBuilder {
    public static func buildPayload(
        saveID: UUID = UUID(),
        mode: LessonSaveTargetMode,
        snapshot: LessonPresentationSnapshot,
        source: LessonSource,
        backdropImage: UIImage? = nil,
        backdropBoardRect: LessonRect? = nil,
        teacherAnnotationDrawing: PKDrawing = PKDrawing(),
        geometrySpec: GeometrySpec? = nil,
        geometryState: GeometryState? = nil,
        includeHighlightsInSnapshot: Bool = false,
        title: String,
        summary: String
    ) -> LessonSavePayload {
        // 1. 提取可编辑折线（仅纳入已公开的 AI 临时图元，排除原题/已保留/已擦除对象防重复写入）
        var strokes: [[CGPoint]] = []
        var colorsHex: [String] = []
        for obj in snapshot.visibleObjects where obj.origin == .aiTemporary && obj.visibleFraction > 0 && obj.status != .erased {
            let polylines = samplePolylines(for: obj)
            for poly in polylines where poly.count >= 2 {
                strokes.append(poly)
                colorsHex.append(obj.style.colorHex)
            }
        }
        // 附加教师在讲题白板上绘制的临时手写批注（保持在 board550 空间）
        for pkStroke in teacherAnnotationDrawing.strokes {
            var pts: [CGPoint] = []
            for p in pkStroke.path {
                pts.append(p.location)
            }
            if pts.count >= 2 {
                strokes.append(pts)
                colorsHex.append(hexString(from: pkStroke.ink.color))
            }
        }

        // 2. 生成纯净静态 SVG（仅含获准裁切底图，不含笔尖与未公开步骤）
        let backdropURI: String?
        if let backdropImage, let jpeg = backdropImage.jpegData(compressionQuality: 0.85) {
            backdropURI = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
        } else {
            backdropURI = nil
        }
        let cleanSnapshot = LessonPresentationSnapshot(
            lessonID: snapshot.lessonID,
            sceneRevision: snapshot.sceneRevision,
            title: snapshot.title,
            boardSize: snapshot.boardSize,
            visibleObjects: snapshot.visibleObjects,
            visibleVertexLabels: snapshot.visibleVertexLabels,
            penTips: [], // 保留/导出绝不带瞬时笔尖
            activeHighlights: includeHighlightsInSnapshot ? snapshot.activeHighlights : [],
            revealedLines: snapshot.revealedLines,
            publicSubtitle: nil
        )
        let staticSVG = LessonSVGExporter.exportStaticSVG(
            from: cleanSnapshot,
            options: LessonSVGExporter.ExportOptions(
                includeBoardLines: mode == .newNotebook || !cleanSnapshot.revealedLines.isEmpty,
                includeHighlights: includeHighlightsInSnapshot,
                authorizedCroppedBackdropDataURI: backdropURI,
                backdropRect: backdropBoardRect
            )
        )

        // 3. 高清 CoreGraphics 渲染静态 PNG（供纸页贴图或保存为新笔记使用）
        let pngData = rasterizeSnapshotPNG(
            snapshot: cleanSnapshot,
            backdropImage: backdropImage,
            backdropBoardRect: backdropBoardRect,
            teacherAnnotationDrawing: teacherAnnotationDrawing,
            includeBoardLines: mode == .newNotebook || !cleanSnapshot.revealedLines.isEmpty
        )

        return LessonSavePayload(
            saveID: saveID,
            mode: mode,
            boardStrokes: strokes,
            strokeColorsHex: colorsHex,
            snapshotPNGData: pngData,
            staticSVG: staticSVG,
            geometrySpec: geometrySpec,
            geometryState: geometryState,
            title: title.isEmpty ? (snapshot.title ?? "AI 讲题记录") : title,
            summary: summary,
            targetSource: source
        )
    }

    /// 将白名单矢量图元采样为 `board550` 折线，便于宿主转为 `PKStroke` 或 HTML 笔迹。
    public static func samplePolylines(for obj: LessonObject) -> [[CGPoint]] {
        let pts = obj.geometry.points
        let frac = min(1.0, max(0.0, obj.visibleFraction))
        guard frac > 0 else { return [] }

        switch obj.kind {
        case .line, .arrow:
            guard pts.count >= 2 else { return [] }
            let endPt = (frac < 1.0 ? obj.geometry.currentEnd : nil) ?? pts[1]
            var result: [[CGPoint]] = [[CGPoint(x: pts[0].x, y: pts[0].y), CGPoint(x: endPt.x, y: endPt.y)]]
            if obj.kind == .arrow && frac > 0.78 {
                let dx = pts[1].x - pts[0].x, dy = pts[1].y - pts[0].y
                let len = hypot(dx, dy)
                if len > 1e-6 {
                    let ux = dx / len, uy = dy / len
                    let k = min(14.0, len * 0.4) * min(1.0, (frac - 0.78) / 0.22)
                    let bx = endPt.x - ux * k, by = endPt.y - uy * k
                    for sign in [-1.0, 1.0] {
                        let wx = bx - uy * sign * k * 0.48
                        let wy = by + ux * sign * k * 0.48
                        result.append([CGPoint(x: endPt.x, y: endPt.y), CGPoint(x: wx, y: wy)])
                    }
                }
            }
            return result

        case .poly, .chain:
            guard pts.count >= 2 else { return [] }
            var full = pts.map { CGPoint(x: $0.x, y: $0.y) }
            if obj.geometry.isClosed, let first = full.first {
                full.append(first)
            }
            return [trimPolyline(full, fraction: frac)]

        case .circle:
            guard let c = pts.first, let r = obj.geometry.radius, r > 0 else { return [] }
            let steps = 64
            let sweep = 2.0 * Double.pi * frac
            let poly = (0...steps).map { i -> CGPoint in
                let a = -Double.pi * 0.5 + sweep * Double(i) / Double(steps)
                return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            }
            return [poly]

        case .ring:
            guard let c = pts.first, let rx = obj.geometry.rx, let ry = obj.geometry.ry else { return [] }
            let steps = 56
            let sweep = 2.0 * Double.pi * frac
            let poly = (0...steps).map { i -> CGPoint in
                let a = -Double.pi * 0.5 + sweep * Double(i) / Double(steps)
                return CGPoint(x: c.x + rx * cos(a), y: c.y + ry * sin(a))
            }
            return [poly]

        case .rect:
            guard pts.count >= 4 else { return [] }
            let loop = pts.map { CGPoint(x: $0.x, y: $0.y) } + [CGPoint(x: pts[0].x, y: pts[0].y)]
            return [trimPolyline(loop, fraction: frac)]

        case .arc:
            guard let c = pts.first, let r = obj.geometry.radius,
                  let sDeg = obj.geometry.startDeg, let eDeg = obj.geometry.endDeg else { return [] }
            let delta = (eDeg - sDeg) * frac
            let steps = max(12, Int(abs(delta) / 5.0))
            let poly = (0...steps).map { i -> CGPoint in
                let rad = (sDeg + delta * Double(i) / Double(steps)) * .pi / 180.0
                return CGPoint(x: c.x + r * cos(rad), y: c.y + r * sin(rad))
            }
            return [poly]

        case .right:
            guard pts.count == 3 else { return [] }
            let poly = pts.map { CGPoint(x: $0.x, y: $0.y) }
            return [trimPolyline(poly, fraction: frac)]

        case .point:
            guard let p = pts.first else { return [] }
            let r = 3.5
            let poly = (0...16).map { i -> CGPoint in
                let a = 2.0 * Double.pi * Double(i) / 16.0
                return CGPoint(x: p.x + r * cos(a), y: p.y + r * sin(a))
            }
            return [poly]

        default:
            return []
        }
    }

    public static func trimPolyline(_ points: [CGPoint], fraction: Double) -> [CGPoint] {
        guard points.count >= 2 else { return points }
        if fraction >= 1.0 { return points }
        if fraction <= 0.0 { return [] }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        guard total > 1e-4 else { return [points[0], points[1]] }
        var remaining = total * CGFloat(fraction)
        var out: [CGPoint] = [points[0]]
        for i in 1..<points.count {
            let p0 = points[i - 1], p1 = points[i]
            let seg = hypot(p1.x - p0.x, p1.y - p0.y)
            if remaining >= seg {
                out.append(p1)
                remaining -= seg
            } else if seg > 1e-6 {
                let t = remaining / seg
                out.append(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                break
            }
        }
        return out
    }

    public static func rasterizeSnapshotPNG(
        snapshot: LessonPresentationSnapshot,
        backdropImage: UIImage?,
        backdropBoardRect: LessonRect?,
        teacherAnnotationDrawing: PKDrawing,
        includeBoardLines: Bool
    ) -> Data? {
        let logicalWidth: CGFloat = includeBoardLines ? 1120 : CGFloat(snapshot.boardSize.width)
        let logicalHeight: CGFloat = CGFloat(snapshot.boardSize.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: logicalWidth, height: logicalHeight), format: format)

        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            UIColor(red: 1.0, green: 0.992, blue: 0.973, alpha: 1.0).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: logicalWidth, height: logicalHeight))

            // 1. 授权底图
            if let backdropImage {
                let rect = backdropBoardRect.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
                    ?? CGRect(x: 20, y: 20, width: 510, height: 508)
                let fitted = aspectFitRect(imageSize: backdropImage.size, in: rect)
                backdropImage.draw(in: fitted)
            }

            // 2. 公开几何图元
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for obj in snapshot.visibleObjects where obj.visibleFraction > 0 && obj.status != .erased {
                let strokeColor = uiColor(hex: obj.style.colorHex).withAlphaComponent(obj.style.opacity)
                cg.setStrokeColor(strokeColor.cgColor)
                cg.setLineWidth(CGFloat(obj.style.lineWidth))
                if obj.style.dashed {
                    cg.setLineDash(phase: 0, lengths: [8, 6])
                } else {
                    cg.setLineDash(phase: 0, lengths: [])
                }

                if obj.kind == .text, let p = obj.geometry.points.first, let text = obj.geometry.text {
                    let font = UIFont.systemFont(ofSize: CGFloat(obj.geometry.fontSize ?? 20), weight: .semibold)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: strokeColor,
                        .strokeColor: UIColor.white,
                        .strokeWidth: -3.5
                    ]
                    (text as NSString).draw(at: CGPoint(x: p.x, y: p.y - font.lineHeight * 0.8), withAttributes: attrs)
                } else {
                    for poly in samplePolylines(for: obj) where poly.count >= 2 {
                        cg.beginPath()
                        cg.move(to: poly[0])
                        for pt in poly.dropFirst() { cg.addLine(to: pt) }
                        cg.strokePath()
                    }
                }
            }
            cg.setLineDash(phase: 0, lengths: [])

            // 3. 教师临时手写批注
            if !teacherAnnotationDrawing.strokes.isEmpty {
                let drawRect = CGRect(x: 0, y: 0, width: 550, height: 548)
                let img = teacherAnnotationDrawing.image(from: drawRect, scale: 2.0)
                img.draw(in: drawRect)
            }

            // 4. 顶点圆点、细引导线与避让字母
            let vFont = UIFont.systemFont(ofSize: 20, weight: .bold)
            for v in snapshot.visibleVertexLabels {
                let col = uiColor(hex: v.colorHex)
                if let ls = v.leaderStart, let le = v.leaderEnd {
                    cg.setStrokeColor(col.withAlphaComponent(0.72).cgColor)
                    cg.setLineWidth(1.35)
                    cg.setLineDash(phase: 0, lengths: [2, 2.4])
                    cg.beginPath()
                    cg.move(to: CGPoint(x: ls.x, y: ls.y))
                    cg.addLine(to: CGPoint(x: le.x, y: le.y))
                    cg.strokePath()
                    cg.setLineDash(phase: 0, lengths: [])
                }
                let dotRect = CGRect(x: v.vertex.x - 3.5, y: v.vertex.y - 3.5, width: 7, height: 7)
                cg.setFillColor(col.cgColor)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(2.2)
                cg.fillEllipse(in: dotRect)
                cg.strokeEllipse(in: dotRect)

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: vFont,
                    .foregroundColor: col,
                    .strokeColor: UIColor.white,
                    .strokeWidth: -4.0
                ]
                let ns = v.name as NSString
                let sz = ns.size(withAttributes: attrs)
                ns.draw(
                    at: CGPoint(x: v.labelCenter.x - sz.width * 0.5, y: v.labelCenter.y - sz.height * 0.5),
                    withAttributes: attrs
                )
            }

            // 5. 可选右侧已公开推导板书
            if includeBoardLines {
                cg.setStrokeColor(UIColor(red: 0.86, green: 0.90, blue: 0.95, alpha: 1.0).cgColor)
                cg.setLineWidth(1.3)
                cg.beginPath()
                cg.move(to: CGPoint(x: 558, y: 40))
                cg.addLine(to: CGPoint(x: 558, y: 508))
                cg.strokePath()

                if let title = snapshot.title, !title.isEmpty {
                    let titleAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 26, weight: .semibold),
                        .foregroundColor: UIColor(red: 0.11, green: 0.16, blue: 0.26, alpha: 1.0)
                    ]
                    (title as NSString).draw(in: CGRect(x: 596, y: 48, width: 492, height: 38), withAttributes: titleAttrs)
                }

                let lineFont = UIFont.systemFont(ofSize: 21, weight: .medium)
                for (idx, line) in snapshot.revealedLines.prefix(6).enumerated() where !line.visibleText.isEmpty {
                    let y = 114.0 + CGFloat(idx) * 66.0
                    let badgeRect = CGRect(x: 596, y: y + 2, width: 24, height: 24)
                    cg.setFillColor(UIColor(red: 0.93, green: 0.95, blue: 0.99, alpha: 1.0).cgColor)
                    cg.fillEllipse(in: badgeRect)
                    let numAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                        .foregroundColor: UIColor(red: 0.19, green: 0.37, blue: 0.91, alpha: 1.0)
                    ]
                    let numStr = "\(idx + 1)" as NSString
                    let nSz = numStr.size(withAttributes: numAttrs)
                    numStr.draw(at: CGPoint(x: badgeRect.midX - nSz.width * 0.5, y: badgeRect.midY - nSz.height * 0.5), withAttributes: numAttrs)

                    let lineAttrs: [NSAttributedString.Key: Any] = [
                        .font: lineFont,
                        .foregroundColor: UIColor(red: 0.11, green: 0.16, blue: 0.26, alpha: 1.0)
                    ]
                    (line.visibleText as NSString).draw(in: CGRect(x: 632, y: y, width: 456, height: 54), withAttributes: lineAttrs)
                }
            }
        }
        return image.pngData()
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let s = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * s
        let h = imageSize.height * s
        return CGRect(x: bounds.minX + (bounds.width - w) * 0.5, y: bounds.minY + (bounds.height - h) * 0.5, width: w, height: h)
    }

    public static func uiColor(hex: String) -> UIColor {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return UIColor(red: 0.11, green: 0.16, blue: 0.26, alpha: 1.0)
        }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    private static func hexString(from color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}
