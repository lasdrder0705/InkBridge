import CoreGraphics
import Foundation

// MARK: - 填空槽精细地标模型（支持 PDF 一行多空与横线基线精准对齐）

/// 页面中单个可填空槽位的精确视口地标（由 PDF 文本行内切分或 HTML 控件扫描产出，坐标统一 `0..1` 并在提示词中输出 `0..1000`）。
public struct RealtimeBlankSlot: Codable, Hashable, Sendable {
    public var id: String
    public var lineText: String
    public var slotIndexInLine: Int
    public var bounds: RealtimeNormRect
    /// 印刷下划线或行基线在视口中的归一化 Y 坐标（`0..1`），供 `above_line` / `baseline` 对齐防分母穿线。
    public var baselineY: Double

    public init(
        id: String,
        lineText: String,
        slotIndexInLine: Int = 1,
        bounds: RealtimeNormRect,
        baselineY: Double? = nil
    ) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lineText = String(lineText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.slotIndexInLine = max(1, slotIndexInLine)
        self.bounds = bounds
        let fallbackBaseline = min(max(bounds.y + bounds.height, 0), 1)
        if let raw = baselineY, raw.isFinite {
            let norm = abs(raw) > 1.0001 ? raw / 1000.0 : raw
            self.baselineY = min(max(norm, 0), 1)
        } else {
            self.baselineY = fallbackBaseline
        }
    }

    public var bbox1000: [Int] {
        let x0 = Int((bounds.x * 1000.0).rounded())
        let y0 = Int((bounds.y * 1000.0).rounded())
        let x1 = Int(((bounds.x + bounds.width) * 1000.0).rounded())
        let y1 = Int(((bounds.y + bounds.height) * 1000.0).rounded())
        return [
            min(max(x0, 0), 1000),
            min(max(y0, 0), 1000),
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000)
        ]
    }

    public var baselineY1000: Int {
        min(max(Int((baselineY * 1000.0).rounded()), 0), 1000)
    }

    public func rect(in viewport: CGRect) -> CGRect {
        bounds.toRect(in: viewport)
    }

    public func baselinePointY(in viewport: CGRect) -> CGFloat {
        viewport.minY + CGFloat(baselineY) * viewport.height
    }

    public func writingRect(in viewport: CGRect) -> CGRect {
        let box = rect(in: viewport)
        let pad = min(8, max(3, box.width * 0.04))
        return CGRect(x: box.minX + pad, y: box.minY, width: max(0, box.width - 2 * pad),
                      height: max(0, baselinePointY(in: viewport) - 3 - box.minY))
    }

    /// 填空时模型有时只返回目测坐标。先按题行，再按该行空格的水平范围匹配。
    public static func nearby(for command: WriteInkCommand, utterance: String, in viewport: CGRect,
                              slots: [Self]) -> Self? {
        guard command.targetBlankID == nil, command.targetPlotID == nil, command.targetLandmarkID == nil,
              command.nearLandmarkID == nil, !command.annotateExisting, command.anchorMode == .viewport,
              let point = command.anchor?.toPoint(in: viewport),
              SkydivePipelineIntentClassifier.isFillBlankIntent(utterance),
              !SkydivePipelineIntentClassifier.isCorrectionOrMoveIntent(utterance) else { return nil }
        var best: (slot: Self, score: CGFloat)?
        for slot in slots {
            let box = slot.rect(in: viewport)
            let dy = max(0, box.minY - point.y, point.y - box.maxY)
            let dx = max(0, box.minX - point.x, point.x - box.maxX)
            guard dy <= box.height * 0.6, dx <= min(viewport.width * 0.12, box.height * 2.6) else { continue }
            let score = dy * 3 + dx + abs(point.x - box.minX) * 0.12
            if best == nil || score < best!.score { best = (slot, score) }
        }
        return best?.slot
    }

    public var promptJSONObject: [String: Any] {
        [
            "id": id,
            "line": lineText,
            "slot": slotIndexInLine,
            "bbox_1000": bbox1000,
            "baseline_y_1000": baselineY1000
        ]
    }
}

// MARK: - AI 落墨对象台账（Committed AI Item Registry）

/// 注入给实时多模态模型与导演 AI 的已落墨 AI 对象轻量摘要（实时反投影至当前视口 `0..1000`）。
public struct RealtimeCommittedAIItemPromptSummary: Codable, Hashable, Sendable {
    public var id: String
    public var kind: String
    public var text: String
    public var bounds: RealtimeNormRect
    public var page: Int?
    public var scene: String?
    public var strokeCount: Int
    public var colorHex: String?
    public var entityID: String?

    public init(
        id: String,
        kind: String,
        text: String,
        bounds: RealtimeNormRect,
        page: Int? = nil,
        scene: String? = nil,
        strokeCount: Int = 0,
        colorHex: String? = nil,
        entityID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.bounds = bounds
        self.page = page
        self.scene = scene
        self.strokeCount = max(0, strokeCount)
        self.colorHex = colorHex
        self.entityID = entityID
    }

    public var bbox1000: [Int] {
        let x0 = Int((bounds.x * 1000.0).rounded())
        let y0 = Int((bounds.y * 1000.0).rounded())
        let x1 = Int(((bounds.x + bounds.width) * 1000.0).rounded())
        let y1 = Int(((bounds.y + bounds.height) * 1000.0).rounded())
        return [
            min(max(x0, 0), 1000),
            min(max(y0, 0), 1000),
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000)
        ]
    }

    public var promptJSONObject: [String: Any] {
        var dict: [String: Any] = [
            "id": id,
            "kind": kind,
            "text": text,
            "bbox_1000": bbox1000,
            "strokes": strokeCount
        ]
        if let page { dict["page"] = page }
        if let scene, !scene.isEmpty { dict["scene"] = scene }
        if let colorHex, !colorHex.isEmpty { dict["color"] = colorHex }
        if let entityID, !entityID.isEmpty { dict["entity_id"] = entityID }
        return dict
    }
}

/// 单条由 Skydive 落盘的画布对象真值记录（保存缩放/滚动不变的内容坐标与关联 `PKStroke.path.creationDate` 指纹）。
public struct CommittedAIItem: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case writeInk = "write_ink"
        case shape = "shape"
        case polyline = "polyline"
        case plot = "plot"
        case highlight = "highlight"
        case stickyNote = "sticky_note"
        case tape = "tape"
        case textBox = "text_box"
    }

    public enum SurfaceLocation: Codable, Hashable, Sendable {
        case paper(pageID: UUID, pageIndex: Int)
        case html(sceneKey: String)
        case stickyNote(noteID: UUID)
    }

    public var id: String
    public var kind: Kind
    public var text: String
    public var colorHex: String?
    public var fontSizePt: Double?
    public var tool: RealtimeInkTool?
    public var verticalAlign: WriteInkVerticalAlign?
    public var surface: SurfaceLocation
    /// 页内点坐标（Paper）或内容坐标（HTML / 便签局部），缩放与滚动后实时反投影回当前视口绝不漂移。
    public var contentBounds: CGRect
    /// 该项所属全部 `PKStroke.path.creationDate` 唯一指纹（删除/移动/替换均严格按此集合精准命中，零残笔、零误伤用户手写）。
    public var strokeCreationDates: [Date]
    /// 若该项对应实体对象（便签/胶带/文本框），记录其实体 UUID。
    public var entityID: UUID?
    public var turnID: Int
    public var createdAt: Date
    public var updatedAt: Date

    public var strokeDateSet: Set<Date> { Set(strokeCreationDates) }

    public init(
        id: String,
        kind: Kind,
        text: String,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        tool: RealtimeInkTool? = nil,
        verticalAlign: WriteInkVerticalAlign? = nil,
        surface: SurfaceLocation,
        contentBounds: CGRect,
        strokeCreationDates: [Date] = [],
        entityID: UUID? = nil,
        turnID: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.colorHex = colorHex
        self.fontSizePt = fontSizePt
        self.tool = tool
        self.verticalAlign = verticalAlign
        self.surface = surface
        self.contentBounds = contentBounds
        self.strokeCreationDates = strokeCreationDates
        self.entityID = entityID
        self.turnID = turnID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 会话级 AI 落墨对象台账：支持自动分配短 ID（`AI1, AI2...`）、按 ID/文案/位置检索、原子更新、存活对账与视口反投影。
public struct CommittedAIItemRegistry: Sendable {
    private var nextSequence: Int = 1
    private var items: [CommittedAIItem] = []

    public init() {}

    public var allItems: [CommittedAIItem] { items }
    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    /// 登记一条新落盘的 AI 对象，自动分配短 ID（`AI1`, `AI2`, ...）并保持最多 160 条活跃记录。
    @discardableResult
    public mutating func register(
        kind: CommittedAIItem.Kind,
        text: String,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        tool: RealtimeInkTool? = nil,
        verticalAlign: WriteInkVerticalAlign? = nil,
        surface: CommittedAIItem.SurfaceLocation,
        contentBounds: CGRect,
        strokeCreationDates: [Date] = [],
        entityID: UUID? = nil,
        turnID: Int = 0,
        now: Date = Date()
    ) -> CommittedAIItem {
        let id = "AI\(nextSequence)"
        nextSequence += 1
        let item = CommittedAIItem(
            id: id,
            kind: kind,
            text: text,
            colorHex: colorHex,
            fontSizePt: fontSizePt,
            tool: tool,
            verticalAlign: verticalAlign,
            surface: surface,
            contentBounds: contentBounds,
            strokeCreationDates: strokeCreationDates,
            entityID: entityID,
            turnID: turnID,
            createdAt: now,
            updatedAt: now
        )
        items.append(item)
        if items.count > 160 {
            items.removeFirst(items.count - 160)
        }
        return item
    }

    public func item(id: String) -> CommittedAIItem? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return items.first { $0.id.lowercased() == key }
    }

    public func items(onPaperPageID pageID: UUID) -> [CommittedAIItem] {
        items.filter {
            if case .paper(let pid, _) = $0.surface { return pid == pageID }
            return false
        }
    }

    public func items(onHTMLSceneKey sceneKey: String) -> [CommittedAIItem] {
        items.filter {
            if case .html(let key) = $0.surface { return key == sceneKey }
            return false
        }
    }

    public func items(onPaperPageIDs pageIDs: Set<UUID>) -> [CommittedAIItem] {
        items.filter {
            if case .paper(let pid, _) = $0.surface { return pageIDs.contains(pid) }
            return false
        }
    }

    /// 宽松解析目标 AI 项：支持 `"AI5"` / `"ai5"` / `"5"` / `"latest"` / `"last"` / 实体 UUID / 内容子串 / 近邻点命中。
    public func resolve(
        idOrQuery: String?,
        onPaperPageID pageID: UUID? = nil,
        htmlSceneKey: String? = nil,
        nearContentPoint: CGPoint? = nil,
        nearTolerance: CGFloat = 48.0
    ) -> CommittedAIItem? {
        let pool: [CommittedAIItem]
        if let pageID {
            pool = items(onPaperPageID: pageID)
        } else if let htmlSceneKey {
            pool = items(onHTMLSceneKey: htmlSceneKey)
        } else {
            pool = items
        }
        guard !pool.isEmpty else { return nil }

        let raw = idOrQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !raw.isEmpty {
            let lower = raw.lowercased()
            if lower == "latest" || lower == "last" || lower == "recent" || lower == "刚才" || lower == "上一个" {
                return pool.last
            }
            if let exact = pool.first(where: { $0.id.lowercased() == lower }) {
                return exact
            }
            if let num = Int(lower), let byNum = pool.first(where: { $0.id.lowercased() == "ai\(num)" }) {
                return byNum
            }
            if let uuid = UUID(uuidString: raw),
               let byEntity = pool.first(where: { $0.entityID == uuid }) {
                return byEntity
            }
            let normalizedQuery = Self.normalizeTextKey(raw)
            if !normalizedQuery.isEmpty {
                // 优先精确归一化命中，再查子串包含（优先匹配最新的同名项）
                if let exactText = pool.last(where: { Self.normalizeTextKey($0.text) == normalizedQuery }) {
                    return exactText
                }
                if let subHit = pool.last(where: {
                    let t = Self.normalizeTextKey($0.text)
                    return !t.isEmpty && (t.contains(normalizedQuery) || normalizedQuery.contains(t))
                }) {
                    return subHit
                }
            }
        }

        if let pt = nearContentPoint {
            if let direct = pool.last(where: { $0.contentBounds.insetBy(dx: -8, dy: -8).contains(pt) }) {
                return direct
            }
            let nearest = pool.min { lhs, rhs in
                let d1 = hypot(lhs.contentBounds.midX - pt.x, lhs.contentBounds.midY - pt.y)
                let d2 = hypot(rhs.contentBounds.midX - pt.x, rhs.contentBounds.midY - pt.y)
                return d1 < d2
            }
            if let nearest,
               hypot(nearest.contentBounds.midX - pt.x, nearest.contentBounds.midY - pt.y) <= nearTolerance {
                return nearest
            }
        }
        return raw.isEmpty ? pool.last : nil
    }

    /// 按视口参考框（如激光笔红圈）命中重叠面积最大或距离最近的已落墨 AI 对象。
    public func resolveIntersecting(
        viewportRect: CGRect,
        in candidates: [CommittedAIItem],
        projectBounds: (CommittedAIItem) -> CGRect?
    ) -> CommittedAIItem? {
        guard !candidates.isEmpty, !viewportRect.isNull, !viewportRect.isEmpty else { return nil }
        var best: (item: CommittedAIItem, score: CGFloat)?
        let expanded = viewportRect.insetBy(dx: -16, dy: -16)
        for item in candidates {
            guard let rect = projectBounds(item), !rect.isNull, !rect.isEmpty else { continue }
            let inter = rect.intersection(expanded)
            if !inter.isNull && !inter.isEmpty {
                let area = inter.width * inter.height
                let itemArea = max(rect.width * rect.height, 1)
                let coverage = area / itemArea
                let score = 100.0 + coverage * 100.0 + area * 0.001
                if best == nil || score > best!.score {
                    best = (item, score)
                }
            } else {
                let d = hypot(rect.midX - viewportRect.midX, rect.midY - viewportRect.midY)
                if d <= 90 {
                    let score = 90.0 - d
                    if best == nil || score > best!.score {
                        best = (item, score)
                    }
                }
            }
        }
        return best?.item
    }

    /// 更新指定 AI 对象的包围盒、笔画指纹及可选文案/样式（用于 `replace_ai_item` 保持同 ID 连续追踪）。
    @discardableResult
    public mutating func update(
        id: String,
        contentBounds: CGRect,
        strokeCreationDates: [Date],
        text: String? = nil,
        colorHex: String? = nil,
        fontSizePt: Double? = nil,
        verticalAlign: WriteInkVerticalAlign? = nil,
        now: Date = Date()
    ) -> CommittedAIItem? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = items.firstIndex(where: { $0.id.lowercased() == key }) else { return nil }
        items[idx].contentBounds = contentBounds
        items[idx].strokeCreationDates = strokeCreationDates
        if let text { items[idx].text = text }
        if let colorHex { items[idx].colorHex = colorHex }
        if let fontSizePt { items[idx].fontSizePt = fontSizePt }
        if let verticalAlign { items[idx].verticalAlign = verticalAlign }
        items[idx].updatedAt = now
        return items[idx]
    }

    /// 平移指定 AI 对象的内容包围盒（用于 `move_ai_item`）。
    @discardableResult
    public mutating func offsetItem(id: String, dx: CGFloat, dy: CGFloat, now: Date = Date()) -> CommittedAIItem? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = items.firstIndex(where: { $0.id.lowercased() == key }) else { return nil }
        items[idx].contentBounds = items[idx].contentBounds.offsetBy(dx: dx, dy: dy)
        items[idx].updatedAt = now
        return items[idx]
    }

    /// 对命中套索区域的内容项同步做几何变换或删除。
    public mutating func applyTransform(
        _ transform: CGAffineTransform,
        toItemsMatchingStrokeDates touchedDates: Set<Date>,
        now: Date = Date()
    ) {
        guard !touchedDates.isEmpty else { return }
        for idx in items.indices {
            if items[idx].strokeCreationDates.contains(where: { touchedDates.contains($0) }) {
                items[idx].contentBounds = items[idx].contentBounds.applying(transform)
                items[idx].updatedAt = now
            }
        }
    }

    @discardableResult
    public mutating func remove(id: String) -> CommittedAIItem? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let idx = items.firstIndex(where: { $0.id.lowercased() == key }) else { return nil }
        return items.remove(at: idx)
    }

    @discardableResult
    public mutating func remove(ids: [String]) -> [CommittedAIItem] {
        let keys = Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var removed: [CommittedAIItem] = []
        items.removeAll { item in
            if keys.contains(item.id.lowercased()) {
                removed.append(item)
                return true
            }
            return false
        }
        return removed
    }

    public mutating func removeByEntityID(_ entityID: UUID) {
        items.removeAll { $0.entityID == entityID }
    }

    public mutating func removeAll(onPaperPageID pageID: UUID, includeEntities: Bool = false) {
        items.removeAll { item in
            guard case .paper(let pid, _) = item.surface, pid == pageID else { return false }
            if !includeEntities && item.entityID != nil && item.strokeCreationDates.isEmpty {
                return false
            }
            return true
        }
    }

    public mutating func removeAll(onHTMLSceneKey sceneKey: String, includeEntities: Bool = false) {
        items.removeAll { item in
            guard case .html(let key) = item.surface, key == sceneKey else { return false }
            if !includeEntities && item.entityID != nil && item.strokeCreationDates.isEmpty {
                return false
            }
            return true
        }
    }

    /// 存活对账（Reconcile）：与当前真实图层中仍存活的 `PKStroke.path.creationDate` 及实体 UUID 对账，自动剔除已被用户撤销或擦除的过期项。
    public mutating func reconcile(
        survivingStrokeDates: Set<Date>,
        survivingEntityIDs: Set<UUID>? = nil,
        onPaperPageID pageID: UUID
    ) {
        reconcileFiltered(survivingStrokeDates: survivingStrokeDates, survivingEntityIDs: survivingEntityIDs) {
            if case .paper(let pid, _) = $0.surface { return pid == pageID }
            return false
        }
    }

    public mutating func reconcile(
        survivingStrokeDates: Set<Date>,
        survivingEntityIDs: Set<UUID>? = nil,
        onHTMLSceneKey sceneKey: String
    ) {
        reconcileFiltered(survivingStrokeDates: survivingStrokeDates, survivingEntityIDs: survivingEntityIDs) {
            if case .html(let key) = $0.surface { return key == sceneKey }
            return false
        }
    }

    private mutating func reconcileFiltered(
        survivingStrokeDates: Set<Date>,
        survivingEntityIDs: Set<UUID>?,
        matchesSurface: (CommittedAIItem) -> Bool
    ) {
        var next: [CommittedAIItem] = []
        next.reserveCapacity(items.count)
        for var item in items {
            guard matchesSurface(item) else {
                next.append(item)
                continue
            }
            if let entityID = item.entityID {
                if let survivingEntityIDs, !survivingEntityIDs.contains(entityID) {
                    continue
                }
                next.append(item)
                continue
            }
            if !item.strokeCreationDates.isEmpty {
                let alive = item.strokeCreationDates.filter { survivingStrokeDates.contains($0) }
                if alive.isEmpty {
                    continue
                }
                item.strokeCreationDates = alive
            }
            next.append(item)
        }
        items = next
    }

    /// 将当前可见项反投影到视口坐标系，构造发给模型与标尺网格渲染器的 `RealtimeCommittedAIItemPromptSummary` 列表。
    public func promptSummaries(
        for candidates: [CommittedAIItem],
        projectBounds: (CommittedAIItem) -> CGRect?,
        viewportBounds: CGRect,
        maxCount: Int = 24
    ) -> [RealtimeCommittedAIItemPromptSummary] {
        guard viewportBounds.width > 10, viewportBounds.height > 10 else { return [] }
        var out: [RealtimeCommittedAIItemPromptSummary] = []
        for item in candidates.suffix(maxCount) {
            guard let vpRect = projectBounds(item),
                  !vpRect.isNull, !vpRect.isEmpty,
                  vpRect.intersects(viewportBounds) else { continue }
            let clipped = vpRect.intersection(viewportBounds)
            guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { continue }
            let norm = RealtimeNormRect.from(rect: clipped, in: viewportBounds)
            let pageNum: Int?
            let sceneStr: String?
            switch item.surface {
            case .paper(_, let idx):
                pageNum = idx + 1
                sceneStr = nil
            case .html(let key):
                pageNum = nil
                sceneStr = key
            case .stickyNote(let noteID):
                pageNum = nil
                sceneStr = "sticky:\(noteID.uuidString.prefix(8))"
            }
            out.append(RealtimeCommittedAIItemPromptSummary(
                id: item.id,
                kind: item.kind.rawValue,
                text: item.text,
                bounds: norm,
                page: pageNum,
                scene: sceneStr,
                strokeCount: item.strokeCreationDates.count,
                colorHex: item.colorHex,
                entityID: item.entityID?.uuidString
            ))
        }
        return out
    }

    public mutating func reset() {
        items.removeAll()
        nextSequence = 1
    }

    private static func normalizeTextKey(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "α", with: "alpha")
            .replacingOccurrences(of: "β", with: "beta")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
    }
}
