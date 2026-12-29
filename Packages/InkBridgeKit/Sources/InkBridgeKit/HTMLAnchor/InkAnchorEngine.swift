import CoreGraphics
import Foundation

// MARK: - 多章节图层与文档模型

/// The CSS document position of a pane's content origin when an annotation was made.
public struct HTMLScrollAnchor: Codable, Hashable, Sendable {
    public var containerId: String
    public var origin: CGPoint

    public init(containerId: String, origin: CGPoint) {
        self.containerId = containerId
        self.origin = origin
    }
}

/// 单个 `sceneKey`（章节/题目/Tab）对应的独立笔迹与标注图层。
public struct HTMLSceneLayerState: Codable, Hashable, Sendable {
    public var sceneKey: String
    /// 该图层归属章节的可读标题（用于界面展示与旧版 v1 数据迁移参考，v2 起不再参与现行图层身份比对）。
    public var sceneTitle: String?
    /// 不可变的原始章节身份（如 `rawSceneId` `"q/1"` / `"chapter1"`），彻底与可读展示标题 `sceneTitle` 解耦。
    public var sourceSceneIdentity: String?
    /// 图层数据结构版本（新建/迁移图层默认为 `2`；解码历史缺失该字段的 JSON 时回退为 `1`）。
    public var layerSchemaVersion: Int
    /// PencilKit `PKDrawing.dataRepresentation()` 或跨端笔迹二进制流。
    public var drawingData: Data
    public var tapes: [TapeAnnotation]
    public var textBoxes: [TextAnnotation]
    public var pinnedAICards: [PinnedAICard]
    public var stickyNotes: [StickyNoteAnnotation]
    public var scrollAnchors: [String: HTMLScrollAnchor]
    public var lastScrollOffset: CGPoint
    public var updatedAt: Date

    public init(
        sceneKey: String,
        sceneTitle: String? = nil,
        drawingData: Data = Data(),
        tapes: [TapeAnnotation] = [],
        textBoxes: [TextAnnotation] = [],
        pinnedAICards: [PinnedAICard] = [],
        stickyNotes: [StickyNoteAnnotation] = [],
        scrollAnchors: [String: HTMLScrollAnchor] = [:],
        lastScrollOffset: CGPoint = .zero,
        updatedAt: Date = Date(),
        sourceSceneIdentity: String? = nil,
        layerSchemaVersion: Int = 2
    ) {
        self.sceneKey = sceneKey
        self.sceneTitle = sceneTitle
        self.sourceSceneIdentity = sourceSceneIdentity
        self.layerSchemaVersion = layerSchemaVersion
        self.drawingData = drawingData
        self.tapes = tapes
        self.textBoxes = textBoxes
        self.pinnedAICards = pinnedAICards
        self.stickyNotes = stickyNotes
        self.scrollAnchors = scrollAnchors
        self.lastScrollOffset = lastScrollOffset
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case sceneKey, sceneTitle, sourceSceneIdentity, layerSchemaVersion
        case drawingData, tapes, textBoxes, pinnedAICards, stickyNotes, scrollAnchors, lastScrollOffset, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sceneKey = try c.decode(String.self, forKey: .sceneKey)
        sceneTitle = try c.decodeIfPresent(String.self, forKey: .sceneTitle)
        sourceSceneIdentity = try c.decodeIfPresent(String.self, forKey: .sourceSceneIdentity)
        layerSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .layerSchemaVersion) ?? 1
        drawingData = try c.decodeIfPresent(Data.self, forKey: .drawingData) ?? Data()
        tapes = try c.decodeIfPresent([TapeAnnotation].self, forKey: .tapes) ?? []
        textBoxes = try c.decodeIfPresent([TextAnnotation].self, forKey: .textBoxes) ?? []
        pinnedAICards = try c.decodeIfPresent([PinnedAICard].self, forKey: .pinnedAICards) ?? []
        stickyNotes = try c.decodeIfPresent([StickyNoteAnnotation].self, forKey: .stickyNotes) ?? []
        scrollAnchors = try c.decodeIfPresent([String: HTMLScrollAnchor].self, forKey: .scrollAnchors) ?? [:]
        lastScrollOffset = try c.decodeIfPresent(CGPoint.self, forKey: .lastScrollOffset) ?? .zero
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public var isEmpty: Bool {
        drawingData.isEmpty && tapes.isEmpty && textBoxes.isEmpty && pinnedAICards.isEmpty && stickyNotes.isEmpty
    }
}

/// 交互式 HTML 课件文档状态（含全部 `sceneKey` 分层与全局悬浮黑板层）。
public struct HTMLCoursewareDocument: Codable, Hashable, Sendable, Identifiable {
    public static let globalBlackboardSceneKey = "__inkbridge_global_blackboard__"
    public static let defaultSceneKey = "doc:default"

    public var id: UUID
    public var title: String
    public var documentType: NoteDocumentType
    public var entryPath: String
    public var subject: String?
    public var activeSceneKey: String
    public var layers: [String: HTMLSceneLayerState]
    /// 独立于章节与页面滚动的「全局悬浮黑板层」。
    public var globalBlackboardLayer: HTMLSceneLayerState
    public var isGlobalBlackboardActive: Bool
    /// 该课件首次落笔锚定时记录的基准视口宽度（供 iPad 窗口化 / Stage Manager 等比缩放零漂移锚定）。
    public var referenceViewportWidth: Double?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        documentType: NoteDocumentType = .htmlBundle,
        entryPath: String,
        subject: String? = nil,
        activeSceneKey: String = HTMLCoursewareDocument.defaultSceneKey,
        layers: [String: HTMLSceneLayerState] = [:],
        globalBlackboardLayer: HTMLSceneLayerState = HTMLSceneLayerState(
            sceneKey: HTMLCoursewareDocument.globalBlackboardSceneKey
        ),
        isGlobalBlackboardActive: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        referenceViewportWidth: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.documentType = documentType
        self.entryPath = entryPath
        self.subject = subject
        self.activeSceneKey = activeSceneKey
        var resolvedLayers = layers
        if resolvedLayers[activeSceneKey] == nil {
            resolvedLayers[activeSceneKey] = HTMLSceneLayerState(sceneKey: activeSceneKey)
        }
        self.layers = resolvedLayers
        self.globalBlackboardLayer = globalBlackboardLayer
        self.isGlobalBlackboardActive = isGlobalBlackboardActive
        self.referenceViewportWidth = referenceViewportWidth
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, documentType, entryPath, subject, activeSceneKey
        case layers, globalBlackboardLayer, isGlobalBlackboardActive
        case referenceViewportWidth, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        documentType = try c.decodeIfPresent(NoteDocumentType.self, forKey: .documentType) ?? .htmlBundle
        entryPath = try c.decode(String.self, forKey: .entryPath)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        activeSceneKey = try c.decodeIfPresent(String.self, forKey: .activeSceneKey) ?? Self.defaultSceneKey
        var resolvedLayers = try c.decodeIfPresent([String: HTMLSceneLayerState].self, forKey: .layers) ?? [:]
        if resolvedLayers[activeSceneKey] == nil {
            resolvedLayers[activeSceneKey] = HTMLSceneLayerState(sceneKey: activeSceneKey)
        }
        layers = resolvedLayers
        globalBlackboardLayer = try c.decodeIfPresent(HTMLSceneLayerState.self, forKey: .globalBlackboardLayer)
            ?? HTMLSceneLayerState(sceneKey: Self.globalBlackboardSceneKey)
        isGlobalBlackboardActive = try c.decodeIfPresent(Bool.self, forKey: .isGlobalBlackboardActive) ?? false
        referenceViewportWidth = try c.decodeIfPresent(Double.self, forKey: .referenceViewportWidth)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

// MARK: - 坐标变换矩阵结果

/// 屏幕/视口坐标与文档/容器锚定坐标之间的双向仿射变换快照。
public struct InkAnchorTransform: Hashable, Sendable {
    /// 锚定内容坐标 -> 屏幕视口坐标。
    public var contentToScreen: CGAffineTransform
    /// 屏幕视口坐标 -> 锚定内容坐标。
    public var screenToContent: CGAffineTransform
    /// 当前活跃容器在屏幕中的可见裁剪区域。
    public var visibleContainerClipRect: CGRect
    /// 当前是否处于全局悬浮黑板模式（脱离滚动锚定）。
    public var isGlobalBlackboard: Bool

    public init(
        contentToScreen: CGAffineTransform,
        screenToContent: CGAffineTransform,
        visibleContainerClipRect: CGRect,
        isGlobalBlackboard: Bool
    ) {
        self.contentToScreen = contentToScreen
        self.screenToContent = screenToContent
        self.visibleContainerClipRect = visibleContainerClipRect
        self.isGlobalBlackboard = isGlobalBlackboard
    }
}

/// 处理 `HTMLBridgeMessage` 后返回的状态变化摘要。
public struct InkAnchorUpdateEffect: Hashable, Sendable {
    public var didChangeScene: Bool
    public var previousSceneKey: String
    public var currentSceneKey: String
    public var transform: InkAnchorTransform

    public init(
        didChangeScene: Bool,
        previousSceneKey: String,
        currentSceneKey: String,
        transform: InkAnchorTransform
    ) {
        self.didChangeScene = didChangeScene
        self.previousSceneKey = previousSceneKey
        self.currentSceneKey = currentSceneKey
        self.transform = transform
    }
}

// MARK: - InkAnchorEngine 核心引擎

/// 用户手动选择草稿层/自定义层后，当网页发生真正换章时的切换策略。
public enum ManualLayerNavigationPolicy: String, Codable, Hashable, Sendable {
    /// 网页同章滚动/缩放保持手动草稿层，仅在网页真正导航到不同 `webSceneKey` 时跟随切章（默认）。
    case followOnWebSceneChange
    /// 始终锁定在手动草稿层，直到用户显式切回网页章节或调用 `unlockManualLayerAndFollowWebScene()`。
    case keepManualUntilExplicitUnlock
}

/// 管理 HTML 课件多 `sceneKey` 独立笔迹图层、坐标双向锚定变换与全局悬浮黑板模式的核心引擎。
public struct InkAnchorEngine: Sendable, Hashable {
    public private(set) var document: HTMLCoursewareDocument
    public private(set) var viewportState: HTMLBridgeViewportState
    /// 网页实际所处的章节键（与用户手动选中的草稿/自定义书写层独立维护）。
    public private(set) var lastWebSceneKey: String
    /// 当前是否锁定在用户手动选择的草稿/自定义层（同章滚动/缩放不会切回正文层）。
    public private(set) var isManualLayerLocked: Bool
    /// 手动草稿层锁定期间，网页真正导航到新章节时的切换策略。
    public var manualLayerPolicy: ManualLayerNavigationPolicy

    public init(
        document: HTMLCoursewareDocument,
        viewportState: HTMLBridgeViewportState = HTMLBridgeViewportState(),
        lastWebSceneKey: String? = nil,
        isManualLayerLocked: Bool = false,
        manualLayerPolicy: ManualLayerNavigationPolicy = .followOnWebSceneChange
    ) {
        self.document = document
        self.viewportState = viewportState
        self.lastWebSceneKey = lastWebSceneKey ?? document.activeSceneKey
        self.isManualLayerLocked = isManualLayerLocked
        self.manualLayerPolicy = manualLayerPolicy
    }

    // MARK: 图层读取与切换

    /// 当前实际承接笔迹的图层键（若开启全局悬浮黑板则为黑板键，否则为 `document.activeSceneKey`）。
    public var activeEditingLayerKey: String {
        document.isGlobalBlackboardActive
            ? HTMLCoursewareDocument.globalBlackboardSceneKey
            : document.activeSceneKey
    }

    /// 当前正在书写的目标图层（若开启全局悬浮黑板，则返回黑板层；否则返回当前 `sceneKey` 图层）。
    public var currentEditingLayer: HTMLSceneLayerState {
        if document.isGlobalBlackboardActive {
            return document.globalBlackboardLayer
        }
        return document.layers[document.activeSceneKey]
            ?? HTMLSceneLayerState(sceneKey: document.activeSceneKey)
    }

    /// 返回指定 `sceneKey` 的图层状态（不存在则返回 nil）。
    public func layer(for sceneKey: String) -> HTMLSceneLayerState? {
        document.layers[sceneKey]
    }

    /// 返回所有已有内容的章节键列表（按更新时间倒序）。
    public var nonEmptySceneKeys: [String] {
        document.layers.values
            .filter { !$0.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(\.sceneKey)
    }

    /// 手动切换当前活跃书写层（如新建或切入草稿层 `draft:1`，或切回某网页章节）。
    /// 当目标图层键与网页当前 `lastWebSceneKey` 不同时自动锁定手动层，防止同章滚动把书写目标切回正文。
    @discardableResult
    public mutating func switchScene(to rawSceneKey: String, now: Date = Date()) -> HTMLSceneLayerState {
        let normalizedKey = rawSceneKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetKey = normalizedKey.isEmpty ? HTMLCoursewareDocument.defaultSceneKey : normalizedKey

        // 保存旧图层离开前的滚动偏移
        if var previous = document.layers[document.activeSceneKey] {
            previous.lastScrollOffset = CGPoint(x: viewportState.scrollX, y: viewportState.scrollY)
            document.layers[document.activeSceneKey] = previous
        }

        document.activeSceneKey = targetKey
        if document.layers[targetKey] == nil {
            document.layers[targetKey] = HTMLSceneLayerState(sceneKey: targetKey, updatedAt: now)
        }
        isManualLayerLocked = (targetKey != lastWebSceneKey)
        document.updatedAt = now
        return currentEditingLayer
    }

    /// 显式解除手动草稿层锁定并切回网页当前所在章节。
    @discardableResult
    public mutating func unlockManualLayerAndFollowWebScene(now: Date = Date()) -> HTMLSceneLayerState {
        isManualLayerLocked = false
        return switchScene(to: lastWebSceneKey, now: now)
    }

    /// 切换「全局悬浮黑板层」开关（开启后笔迹浮于屏幕坐标，切换章节或滚动页面均保持不动）。
    public mutating func setGlobalBlackboardActive(_ active: Bool, now: Date = Date()) {
        document.isGlobalBlackboardActive = active
        document.updatedAt = now
    }

    /// 快捷反转全局悬浮黑板模式。
    public mutating func toggleGlobalBlackboard(now: Date = Date()) -> Bool {
        setGlobalBlackboardActive(!document.isGlobalBlackboardActive, now: now)
        return document.isGlobalBlackboardActive
    }

    // MARK: 笔迹 / 胶带 / 文本框 / 固定 AI 卡片更新

    /// 更新当前编辑层的笔迹二进制数据。
    public mutating func updateDrawingData(_ data: Data, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.drawingData = data
        }
    }

    /// 安全更新指定章节（或全局黑板）的笔迹数据，供跨页异步落盘（如实时语音 AI 写入）使用。
    @discardableResult
    public mutating func updateLayerDrawingData(
        _ data: Data,
        forSceneKey sceneKey: String,
        now: Date = Date()
    ) -> HTMLSceneLayerState {
        if sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            document.globalBlackboardLayer.drawingData = data
            document.globalBlackboardLayer.updatedAt = now
            document.updatedAt = now
            return document.globalBlackboardLayer
        }
        var target = document.layers[sceneKey] ?? HTMLSceneLayerState(sceneKey: sceneKey)
        target.drawingData = data
        target.updatedAt = now
        document.layers[sceneKey] = target
        document.updatedAt = now
        return target
    }

    public mutating func updateScrollAnchors(_ anchors: [String: HTMLScrollAnchor], now: Date = Date()) {
        guard currentEditingLayer.scrollAnchors != anchors else { return }
        mutateCurrentLayer(now: now) { $0.scrollAnchors = anchors }
    }

    /// 在当前编辑层新增或更新一条胶带注释。
    public mutating func upsertTape(_ tape: TapeAnnotation, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            if let index = layer.tapes.firstIndex(where: { $0.id == tape.id }) {
                layer.tapes[index] = tape
            } else {
                layer.tapes.append(tape)
            }
        }
    }

    /// 切换指定胶带的揭开/遮盖状态。
    @discardableResult
    public mutating func toggleTape(id: UUID, now: Date = Date()) -> Bool? {
        var newState: Bool?
        mutateCurrentLayer(now: now) { layer in
            guard let index = layer.tapes.firstIndex(where: { $0.id == id }) else { return }
            layer.tapes[index].toggleReveal()
            newState = layer.tapes[index].isRevealed
        }
        return newState
    }

    /// 删除指定胶带。
    public mutating func removeTape(id: UUID, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.tapes.removeAll { $0.id == id }
        }
    }

    /// 新增或更新文本框注释。
    public mutating func upsertTextBox(_ textBox: TextAnnotation, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            if let index = layer.textBoxes.firstIndex(where: { $0.id == textBox.id }) {
                layer.textBoxes[index] = textBox
            } else {
                layer.textBoxes.append(textBox)
            }
        }
    }

    /// 删除指定文本框。
    public mutating func removeTextBox(id: UUID, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.textBoxes.removeAll { $0.id == id }
        }
    }

    /// 贴入或更新 AI 卡片至当前图层。
    public mutating func upsertPinnedAICard(_ card: PinnedAICard, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            if let index = layer.pinnedAICards.firstIndex(where: { $0.id == card.id }) {
                layer.pinnedAICards[index] = card
            } else {
                layer.pinnedAICards.append(card)
            }
        }
    }

    /// 移除指定固定 AI 卡片。
    public mutating func removePinnedAICard(id: UUID, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.pinnedAICards.removeAll { $0.id == id }
        }
    }

    /// 在当前编辑层新增或更新一张可揭开便签。
    public mutating func upsertStickyNote(_ note: StickyNoteAnnotation, now: Date = Date()) {
        var stamped = note
        stamped.updatedAt = now
        mutateCurrentLayer(now: now) { layer in
            if let index = layer.stickyNotes.firstIndex(where: { $0.id == stamped.id }) {
                layer.stickyNotes[index] = stamped
            } else {
                layer.stickyNotes.append(stamped)
            }
        }
    }

    /// 切换指定便签的揭开/盖回状态（返回切换后的 `isPeeled`；未找到返回 `nil`）。
    @discardableResult
    public mutating func toggleStickyNotePeeled(id: UUID, now: Date = Date()) -> Bool? {
        var newState: Bool?
        mutateCurrentLayer(now: now) { layer in
            guard let index = layer.stickyNotes.firstIndex(where: { $0.id == id }) else { return }
            layer.stickyNotes[index].togglePeeled(now: now)
            newState = layer.stickyNotes[index].isPeeled
        }
        return newState
    }

    /// 显式设定指定便签的揭开/盖回状态。
    @discardableResult
    public mutating func setStickyNotePeeled(_ peeled: Bool, id: UUID, now: Date = Date()) -> Bool {
        var found = false
        mutateCurrentLayer(now: now) { layer in
            guard let index = layer.stickyNotes.firstIndex(where: { $0.id == id }) else { return }
            layer.stickyNotes[index].isPeeled = peeled
            layer.stickyNotes[index].updatedAt = now
            found = true
        }
        return found
    }

    /// 删除指定便签。
    public mutating func removeStickyNote(id: UUID, now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.stickyNotes.removeAll { $0.id == id }
        }
    }

    /// 查询当前编辑层中指定便签（未找到返回 `nil`）。
    public func stickyNote(id: UUID) -> StickyNoteAnnotation? {
        currentEditingLayer.stickyNotes.first(where: { $0.id == id })
    }

    /// 清空当前编辑层（不影响其他章节或未激活的黑板层）。
    public mutating func clearCurrentLayer(now: Date = Date()) {
        mutateCurrentLayer(now: now) { layer in
            layer.drawingData = Data()
            layer.scrollAnchors.removeAll()
            layer.tapes.removeAll()
            layer.textBoxes.removeAll()
            layer.pinnedAICards.removeAll()
            layer.stickyNotes.removeAll()
        }
    }

    private mutating func mutateCurrentLayer(now: Date, _ mutate: (inout HTMLSceneLayerState) -> Void) {
        if document.isGlobalBlackboardActive {
            mutate(&document.globalBlackboardLayer)
            document.globalBlackboardLayer.updatedAt = now
        } else {
            var layer = document.layers[document.activeSceneKey]
                ?? HTMLSceneLayerState(sceneKey: document.activeSceneKey)
            mutate(&layer)
            layer.updatedAt = now
            document.layers[document.activeSceneKey] = layer
        }
        document.updatedAt = now
    }

    // MARK: 旧版归一化键安全迁移与防串层

    /// 模拟 JavaScript `encodeURIComponent` 的无损编码，生成与 `InkHTMLBridge.js` 100% 一致的无损章节键。
    public static func losslessSceneKey(forRawId rawId: String, prefix: String) -> String {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "\(prefix)default" }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        return "\(prefix)\(encoded)"
    }

    /// 计算旧版 `normalizeSceneSegment` 归一化章节键（用于识别与迁移旧格式文档图层）。
    public static func legacyNormalizedSceneKey(forRawId rawId: String, prefix: String) -> String? {
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let collapsedSpaces = trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let replaced = collapsedSpaces
            .lowercased()
            .replacingOccurrences(
                of: #"[\s/\\|:：·•—–()（）【】\[\]《》<>.,，。;；!！?？'"`~@#%^&*+=]+"#,
                with: "-",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let truncated = String(replaced.prefix(88))
        guard !truncated.isEmpty else { return nil }
        return "\(prefix)\(truncated)"
    }

    /// 针对 `nav:` / `explicit:` / `hash:` 历史场景键执行安全迁移或防串层归位：
    /// 0. `nav:` 历史组合键迁移：当 SPA 课件从旧版 `hash:<id>__<navNorm>` 统一为 `nav:<navNorm>` 且新 `nav:` 图层尚空时，将旧键完整迁入 `nav:` 并移出旧键（若 `nav:` 已有内容则绝不覆盖）；
    /// 1. 仅当图层具备明确旧版证据（`layerSchemaVersion < 2 && sourceSceneIdentity == nil`）时才允许参与 `explicit:` / `hash:` 旧版碰撞迁移；`layerSchemaVersion >= 2` 的现行图层严禁依据显示标题 `sceneTitle` 比对 `rawSceneId` 或搬迁图层；
    /// 2. 冲突搬迁写入冲突键时自动分配唯一非覆写键（`legacy-conflict:...`、`#2`、`#3`...），杜绝覆盖已有冲突层。
    /// - Returns: 若当前活跃编辑图层因迁移或归位发生内容变更，返回 `true`。
    @discardableResult
    public mutating func reconcileLegacySceneLayer(
        sceneKey: String,
        sceneTitle: String,
        rawSceneId: String? = nil,
        legacySceneKey: String? = nil,
        now: Date = Date()
    ) -> Bool {
        let trimmedRawId = rawSceneId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyRawId = (trimmedRawId?.isEmpty == false) ? trimmedRawId : nil
        let trimmedTitle = sceneTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        // 情况 0：nav: / 页内子标签组合键（...__tab:...）自动兼容迁移历史单层图层
        //（如旧版 hash:<id>__<navNorm> -> nav:<navNorm>，或旧单层 nav:<primary> / heading:<title> / hash:<id> -> ...__tab:<firstTab>；
        // 仅在当前目标层为空时迁移，绝不覆盖已有笔记）
        if sceneKey.hasPrefix("nav:") || sceneKey.contains("__tab:") {
            guard let rawLegacy = legacySceneKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawLegacy.isEmpty,
                  rawLegacy != sceneKey,
                  let legacyLayer = document.layers[rawLegacy],
                  !legacyLayer.isEmpty else {
                return false
            }
            let currentLayerEmpty = document.layers[sceneKey]?.isEmpty ?? true
            guard currentLayerEmpty else { return false }

            var migrated = legacyLayer
            migrated.sceneKey = sceneKey
            if (migrated.sceneTitle ?? "").isEmpty && !trimmedTitle.isEmpty {
                migrated.sceneTitle = trimmedTitle
            }
            if migrated.sourceSceneIdentity == nil {
                migrated.sourceSceneIdentity = nonEmptyRawId
            }
            migrated.layerSchemaVersion = 2
            migrated.updatedAt = now
            document.layers[sceneKey] = migrated
            document.layers.removeValue(forKey: rawLegacy)
            return true
        }

        let keyPrefix: String?
        if sceneKey.hasPrefix("explicit:") {
            keyPrefix = "explicit:"
        } else if sceneKey.hasPrefix("hash:") {
            keyPrefix = "hash:"
        } else {
            keyPrefix = nil
        }
        guard let prefix = keyPrefix else { return false }

        let currentIdentity = nonEmptyRawId ?? trimmedTitle
        guard !currentIdentity.isEmpty else { return false }

        let resolvedLegacyKey = legacySceneKey
            ?? Self.legacyNormalizedSceneKey(forRawId: currentIdentity, prefix: prefix)

        var mutatedCurrentLayer = false

        // 情况 1：当前新键（如 explicit:q%2F1）尚无有效内容，仅检查旧版 v1 层（layerSchemaVersion < 2 && sourceSceneIdentity == nil）是否唯一归属当前章节
        if let legacyKey = resolvedLegacyKey,
           legacyKey != sceneKey,
           let legacyLayer = document.layers[legacyKey],
           !legacyLayer.isEmpty,
           legacyLayer.layerSchemaVersion < 2,
           legacyLayer.sourceSceneIdentity == nil {
            let currentLayerEmpty = document.layers[sceneKey]?.isEmpty ?? true
            let ownerTitle = legacyLayer.sceneTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if currentLayerEmpty && !ownerTitle.isEmpty && ownerTitle == currentIdentity {
                var migrated = legacyLayer
                migrated.sceneKey = sceneKey
                migrated.sceneTitle = trimmedTitle.isEmpty ? ownerTitle : trimmedTitle
                migrated.sourceSceneIdentity = currentIdentity
                migrated.layerSchemaVersion = 2
                migrated.updatedAt = now
                document.layers[sceneKey] = migrated
                document.layers.removeValue(forKey: legacyKey)
                mutatedCurrentLayer = true
            }
        }

        // 情况 2：当前键（如 explicit:q-1）下存有旧版 v1 碰撞层（layerSchemaVersion < 2 && sourceSceneIdentity == nil），
        // 且其记录的 sceneTitle 明确指向另一个独立章节（如 q/1）；现行 v2 层绝对禁止触发标题比对搬迁
        if let existingLayer = document.layers[sceneKey],
           !existingLayer.isEmpty,
           existingLayer.layerSchemaVersion < 2,
           existingLayer.sourceSceneIdentity == nil,
           let existingOwner = existingLayer.sceneTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existingOwner.isEmpty,
           existingOwner != currentIdentity {
            let ownerLosslessKey = Self.losslessSceneKey(forRawId: existingOwner, prefix: prefix)
            if ownerLosslessKey != sceneKey {
                var relocated = existingLayer
                let destinationKey: String
                if document.layers[ownerLosslessKey]?.isEmpty ?? true {
                    destinationKey = ownerLosslessKey
                } else {
                    destinationKey = nextAvailableConflictKey(base: "legacy-conflict:\(ownerLosslessKey)")
                }
                relocated.sceneKey = destinationKey
                relocated.sourceSceneIdentity = existingOwner
                relocated.layerSchemaVersion = 2
                relocated.updatedAt = now
                document.layers[destinationKey] = relocated
                document.layers[sceneKey] = HTMLSceneLayerState(
                    sceneKey: sceneKey,
                    sceneTitle: trimmedTitle.isEmpty ? currentIdentity : trimmedTitle,
                    updatedAt: now,
                    sourceSceneIdentity: currentIdentity,
                    layerSchemaVersion: 2
                )
                mutatedCurrentLayer = true
            }
        }

        return mutatedCurrentLayer
    }

    /// 生成不覆写任何现有非空图层的唯一旧版冲突键。
    private func nextAvailableConflictKey(base: String) -> String {
        if document.layers[base]?.isEmpty ?? true {
            return base
        }
        var suffix = 2
        while true {
            let candidate = "\(base)#\(suffix)"
            if document.layers[candidate]?.isEmpty ?? true {
                return candidate
            }
            suffix += 1
        }
    }

    // MARK: Bridge 消息处理与视口同步

    /// 应用来自 `InkHTMLBridge.js` 的滚动/章节切换消息并返回最新锚定矩阵。
    ///
    /// 行为保障：
    /// - 切章时**先**用更新前的旧视口保存旧章节 `lastScrollOffset`，再应用新消息视口并写入新章节；
    /// - 拆分网页实际章节 `lastWebSceneKey` 与手动草稿层 `isManualLayerLocked`：同章滚动/缩放绝不把手动草稿层切回正文；
    /// - 同章 `.scroll` / `.resize` 绝不触发旧版迁移或图层搬迁；仅在 `.ready` / `.sceneChange` 或章节首次切换时执行 `reconcileLegacySceneLayer`。
    @discardableResult
    public mutating func apply(
        bridgeMessage: HTMLBridgeMessage,
        now: Date = Date()
    ) -> InkAnchorUpdateEffect {
        // 网页全屏请求/退出属于展示态通知，不改变当前章节锚定与视口状态
        if bridgeMessage.type == .fullscreenChange {
            return InkAnchorUpdateEffect(
                didChangeScene: false,
                previousSceneKey: document.activeSceneKey,
                currentSceneKey: document.activeSceneKey,
                transform: currentTransform()
            )
        }

        let previousEditingScene = document.activeSceneKey
        let previousWebScene = lastWebSceneKey
        let oldScrollOffset = CGPoint(x: viewportState.scrollX, y: viewportState.scrollY)
        let newScrollOffset = CGPoint(x: bridgeMessage.viewport.scrollX, y: bridgeMessage.viewport.scrollY)

        let incomingWebScene = bridgeMessage.sceneKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingTitle = bridgeMessage.sceneTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRawId = bridgeMessage.rawSceneId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyRawId = (trimmedRawId?.isEmpty == false) ? trimmedRawId : nil
        let webSceneActuallyChanged = !incomingWebScene.isEmpty && incomingWebScene != previousWebScene
        var didReconcileActiveLayer = false

        // 仅在 ready / sceneChange 或章节首次切换时检查旧版迁移；同章 scroll / resize 绝不触发迁移搬迁
        let shouldCheckLegacyMigration = !incomingWebScene.isEmpty && (
            bridgeMessage.type == .ready
                || bridgeMessage.type == .sceneChange
                || webSceneActuallyChanged
        )
        if shouldCheckLegacyMigration {
            didReconcileActiveLayer = reconcileLegacySceneLayer(
                sceneKey: incomingWebScene,
                sceneTitle: incomingTitle,
                rawSceneId: nonEmptyRawId,
                legacySceneKey: bridgeMessage.legacySceneKey,
                now: now
            )
        }

        if webSceneActuallyChanged {
            // 1. 先用更新前的旧视口保存旧网页章节（及旧编辑层若同为旧网页章节）的滚动偏移
            if var oldWebLayer = document.layers[previousWebScene] {
                oldWebLayer.lastScrollOffset = oldScrollOffset
                document.layers[previousWebScene] = oldWebLayer
            }
            if previousEditingScene != previousWebScene, var oldEditLayer = document.layers[previousEditingScene] {
                oldEditLayer.lastScrollOffset = oldScrollOffset
                document.layers[previousEditingScene] = oldEditLayer
            }

            // 2. 更新网页当前章节与新视口
            viewportState = bridgeMessage.viewport
            lastWebSceneKey = incomingWebScene

            // 3. 记录新章节视口偏移、可读标题与不可变原始身份（v2）
            var targetWebLayer = document.layers[incomingWebScene]
                ?? HTMLSceneLayerState(
                    sceneKey: incomingWebScene,
                    sceneTitle: incomingTitle.isEmpty ? nil : incomingTitle,
                    updatedAt: now,
                    sourceSceneIdentity: nonEmptyRawId,
                    layerSchemaVersion: 2
                )
            if (targetWebLayer.sceneTitle ?? "").isEmpty && !incomingTitle.isEmpty {
                targetWebLayer.sceneTitle = incomingTitle
            }
            if targetWebLayer.sourceSceneIdentity == nil, let nonEmptyRawId {
                targetWebLayer.sourceSceneIdentity = nonEmptyRawId
            }
            targetWebLayer.layerSchemaVersion = max(targetWebLayer.layerSchemaVersion, 2)
            targetWebLayer.lastScrollOffset = newScrollOffset
            document.layers[incomingWebScene] = targetWebLayer

            // 4. 按策略决定是否切出手动草稿层跟随新章节
            let shouldFollowWebScene = !isManualLayerLocked || manualLayerPolicy == .followOnWebSceneChange
            if shouldFollowWebScene {
                isManualLayerLocked = false
                document.activeSceneKey = incomingWebScene
            }
            document.updatedAt = now
        } else {
            // 网页仍在同一章节（scroll / resize / 重复事件）：更新视口与网页层滚动记录，绝不打断手动草稿层
            viewportState = bridgeMessage.viewport
            let webKey = incomingWebScene.isEmpty ? previousWebScene : incomingWebScene
            if var webLayer = document.layers[webKey] {
                if (webLayer.sceneTitle ?? "").isEmpty && !incomingTitle.isEmpty {
                    webLayer.sceneTitle = incomingTitle
                }
                if webLayer.sourceSceneIdentity == nil, let nonEmptyRawId {
                    webLayer.sourceSceneIdentity = nonEmptyRawId
                }
                webLayer.layerSchemaVersion = max(webLayer.layerSchemaVersion, 2)
                webLayer.lastScrollOffset = newScrollOffset
                document.layers[webKey] = webLayer
            }
            if !isManualLayerLocked && document.activeSceneKey == webKey,
               var activeLayer = document.layers[document.activeSceneKey] {
                activeLayer.lastScrollOffset = newScrollOffset
                document.layers[document.activeSceneKey] = activeLayer
            }
            if didReconcileActiveLayer {
                document.updatedAt = now
            }
        }

        let didChangeScene = (document.activeSceneKey != previousEditingScene) || (didReconcileActiveLayer && document.activeSceneKey == incomingWebScene)
        return InkAnchorUpdateEffect(
            didChangeScene: didChangeScene,
            previousSceneKey: previousEditingScene,
            currentSceneKey: document.activeSceneKey,
            transform: currentTransform()
        )
    }

    /// 直接更新视口滚动与缩放状态。
    public mutating func updateViewport(_ newViewport: HTMLBridgeViewportState) {
        viewportState = newViewport
    }

    // MARK: 屏幕坐标 ↔ 文档/容器锚定坐标双向变换

    /// 计算当前视口下的精确双向仿射变换矩阵。
    public func currentTransform() -> InkAnchorTransform {
        Self.computeTransform(
            viewport: viewportState,
            isGlobalBlackboard: document.isGlobalBlackboardActive
        )
    }

    /// 纯函数：根据视口滚动、容器偏移与缩放倍率计算双向变换矩阵。
    ///
    /// 数学关系（非黑板模式）：
    /// - `screenX = originX + (contentX - scrollX) * zoom`
    /// - `screenY = originY + (contentY - scrollY) * zoom`
    /// - `contentX = (screenX - originX) / zoom + scrollX`
    /// - `contentY = (screenY - originY) / zoom + scrollY`
    public static func computeTransform(
        viewport: HTMLBridgeViewportState,
        isGlobalBlackboard: Bool
    ) -> InkAnchorTransform {
        let fullViewportRect = CGRect(
            x: 0,
            y: 0,
            width: max(viewport.viewportWidth, viewport.containerRect.width),
            height: max(viewport.viewportHeight, viewport.containerRect.height)
        )

        if isGlobalBlackboard {
            return InkAnchorTransform(
                contentToScreen: .identity,
                screenToContent: .identity,
                visibleContainerClipRect: fullViewportRect,
                isGlobalBlackboard: true
            )
        }

        let zoom = CGFloat(viewport.zoom > 0 ? viewport.zoom : 1.0)
        let originX = viewport.isDocumentScroll ? CGFloat(0) : viewport.containerRect.origin.x
        let originY = viewport.isDocumentScroll ? CGFloat(0) : viewport.containerRect.origin.y
        let scrollX = CGFloat(viewport.scrollX)
        let scrollY = CGFloat(viewport.scrollY)

        // content -> screen: x' = zoom * x + (originX - scrollX * zoom)
        let contentToScreen = CGAffineTransform(
            a: zoom, b: 0,
            c: 0, d: zoom,
            tx: originX - scrollX * zoom,
            ty: originY - scrollY * zoom
        )

        // screen -> content: x = (x' - originX) / zoom + scrollX
        let invZoom = 1.0 / zoom
        let screenToContent = CGAffineTransform(
            a: invZoom, b: 0,
            c: 0, d: invZoom,
            tx: scrollX - originX * invZoom,
            ty: scrollY - originY * invZoom
        )

        let clipRect: CGRect
        if viewport.isDocumentScroll || viewport.containerRect.isEmpty {
            clipRect = fullViewportRect
        } else {
            clipRect = viewport.containerRect
        }

        return InkAnchorTransform(
            contentToScreen: contentToScreen,
            screenToContent: screenToContent,
            visibleContainerClipRect: clipRect,
            isGlobalBlackboard: false
        )
    }

    /// 原生 `WKWebView.scrollView` 联合仿射变换计算（直连原生 `zoomScale`、`pageZoom` 与 `contentOffset`，消除双指缩放及 Stage Manager 窗口化漂移与内部舞台下半屏误裁切）。
    public static func computeNativeWebViewTransform(
        viewport: HTMLBridgeViewportState,
        isGlobalBlackboard: Bool,
        nativeZoomScale: CGFloat,
        nativeContentOffset: CGPoint,
        cachedBaseContainerRect: CGRect?,
        viewportBounds: CGRect,
        pageZoom: CGFloat = 1.0
    ) -> InkAnchorTransform {
        if isGlobalBlackboard {
            return InkAnchorTransform(
                contentToScreen: .identity,
                screenToContent: .identity,
                visibleContainerClipRect: .zero,
                isGlobalBlackboard: true
            )
        }

        let effectivePageZoom = max(pageZoom, 0.1)
        let S = max(nativeZoomScale * effectivePageZoom, 0.05)
        let invS = 1.0 / S
        let Ox = nativeContentOffset.x
        let Oy = nativeContentOffset.y

        if viewport.isDocumentScroll {
            let contentToScreen = CGAffineTransform(
                a: S, b: 0,
                c: 0, d: S,
                tx: -Ox,
                ty: -Oy
            )
            let screenToContent = CGAffineTransform(
                a: invS, b: 0,
                c: 0, d: invS,
                tx: Ox * invS,
                ty: Oy * invS
            )
            return InkAnchorTransform(
                contentToScreen: contentToScreen,
                screenToContent: screenToContent,
                visibleContainerClipRect: .zero,
                isGlobalBlackboard: false
            )
        }

        // 100dvh 内部可滚动舞台容器：联合 1x 布局基框 + 内部容器滚动 + 原生 scrollView 缩放/平移
        let baseRect: CGRect
        if let cached = cachedBaseContainerRect, !cached.isEmpty {
            baseRect = cached
        } else {
            baseRect = viewport.containerRect
        }

        let cx = baseRect.origin.x
        let cy = baseRect.origin.y
        let cw = baseRect.size.width
        let ch = baseRect.size.height
        let sx = CGFloat(viewport.scrollX)
        let sy = CGFloat(viewport.scrollY)

        let tx = (cx - sx) * S - Ox
        let ty = (cy - sy) * S - Oy
        let contentToScreen = CGAffineTransform(
            a: S, b: 0,
            c: 0, d: S,
            tx: tx,
            ty: ty
        )
        let screenToContent = CGAffineTransform(
            a: invS, b: 0,
            c: 0, d: invS,
            tx: sx - cx + Ox * invS,
            ty: sy - cy + Oy * invS
        )

        let clipRect: CGRect
        if abs(sy) <= 0.5 && abs(sx) <= 0.5 {
            clipRect = .zero
        } else {
            let left: CGFloat = abs(sx) > 0.5 ? max(0, cx * S - Ox) : 0
            let right: CGFloat = abs(sx) > 0.5 ? min(viewportBounds.width, (cx + cw) * S - Ox) : viewportBounds.width
            let top: CGFloat = abs(sy) > 0.5 ? max(0, cy * S - Oy) : 0
            let bottom: CGFloat = abs(sy) > 0.5 ? min(viewportBounds.height, (cy + ch) * S - Oy) : viewportBounds.height
            if right - left > 40 && bottom - top > 40 {
                clipRect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            } else {
                clipRect = .zero
            }
        }

        return InkAnchorTransform(
            contentToScreen: contentToScreen,
            screenToContent: screenToContent,
            visibleContainerClipRect: clipRect,
            isGlobalBlackboard: false
        )
    }

    /// 屏幕点 → 文档/容器锚定坐标点。
    public func screenToContent(_ screenPoint: CGPoint) -> CGPoint {
        screenPoint.applying(currentTransform().screenToContent)
    }

    /// 文档/容器锚定坐标点 → 屏幕点。
    public func contentToScreen(_ contentPoint: CGPoint) -> CGPoint {
        contentPoint.applying(currentTransform().contentToScreen)
    }

    /// 屏幕矩形 → 文档/容器锚定矩形。
    public func screenRectToContent(_ screenRect: CGRect) -> CGRect {
        screenRect.applying(currentTransform().screenToContent)
    }

    /// 文档/容器锚定矩形 → 屏幕矩形。
    public func contentRectToScreen(_ contentRect: CGRect) -> CGRect {
        contentRect.applying(currentTransform().contentToScreen)
    }

    /// 判断屏幕坐标是否位于当前活跃滚动容器的可见区域内。
    public func isScreenPointInActiveContainer(_ screenPoint: CGPoint) -> Bool {
        let clip = currentTransform().visibleContainerClipRect
        if clip.isEmpty { return true }
        return clip.contains(screenPoint)
    }
}
