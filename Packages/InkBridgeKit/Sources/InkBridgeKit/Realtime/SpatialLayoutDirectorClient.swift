import CoreGraphics
import Foundation
#if canImport(CoreText)
import CoreText
#endif
#if canImport(ImageIO)
import ImageIO
#endif

// MARK: - 视觉排版导演 AI 结构化决策模型（双 AI 并行架构线程 2 输出契约）

/// 伴生「视觉排版导演 AI」返回的完整视觉空间与笔刷样式决策：
/// - 线程 1（内容与教学 AI）专心思考教学讲解、数学步骤与工具动作；
/// - 线程 2（视觉排版导演 AI）专职阅读带 `0..1000` 坐标标尺网格的私有截图与结构化场景摘要，
///   自主决定写字/画图区域、是否创建或复用可揭开便签、原位标注目标以及字号/笔粗/笔刷/颜色，程序忠实执行。
public struct SpatialLayoutDirective: Codable, Hashable, Sendable {
    public enum PlacementMode: String, Codable, Hashable, Sendable {
        case blankCanvas = "blank_canvas"
        case stickyNote = "sticky_note"
        case existingStickyNote = "existing_sticky_note"
        case overlayTarget = "overlay_target"
        case laserRegion = "laser_region"
        case none = "none"

        public static func parse(_ raw: String?) -> PlacementMode? {
            guard let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "-", with: "_")
                .lowercased(),
                  !key.isEmpty else {
                return nil
            }
            if let exact = PlacementMode(rawValue: key) {
                return exact
            }
            switch key {
            case "blankcanvas", "blank", "canvas", "main_canvas", "maincanvas", "free_canvas":
                return .blankCanvas
            case "stickynote", "sticky", "new_sticky_note", "create_sticky_note", "note":
                return .stickyNote
            case "existingstickynote", "existing_sticky", "append_sticky_note", "append_sticky", "reuse_sticky_note":
                return .existingStickyNote
            case "overlaytarget", "overlay", "annotate_existing", "annotate", "landmark":
                return .overlayTarget
            case "laserregion", "laser", "laser_inside", "laser_box":
                return .laserRegion
            case "none", "no_ink", "speech_only", "control_only", "ui_only":
                return PlacementMode.none
            default:
                return nil
            }
        }
    }

    public struct StickyNotePlan: Codable, Hashable, Sendable {
        /// 便签在 `0..1000` 归一化视口坐标中的目标外框 `[x0, y0, x1, y1]`。
        public var rect1000: [Double]
        /// 便签纸面质感（五款纸色任选）。
        public var style: RealtimeStickyNoteStyle
        /// 便签短标题。
        public var title: String?

        public init(
            rect1000: [Double],
            style: RealtimeStickyNoteStyle = .warmButter,
            title: String? = nil
        ) {
            self.rect1000 = rect1000
            self.style = style
            let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = (trimmed?.isEmpty == false) ? trimmed : nil
        }

        public var normalizedRect: RealtimeNormRect? {
            SpatialLayoutDirective.normRect(fromBBox1000: rect1000)
        }

        public func rect(in viewport: CGRect) -> CGRect? {
            SpatialLayoutDirective.rectFromBBox1000(rect1000, in: viewport)
        }
    }

    public struct Typography: Codable, Hashable, Sendable {
        /// 建议手写字号（pt，执行时仅保留物理安全限 `14...42pt`）。
        public var fontSize: Double?
        /// 建议笔迹粗细（pt，执行时仅保留物理安全限 `0.9...6.0pt`）。
        public var lineWidth: Double?
        /// 建议笔刷工具（`pen` / `fountainPen` / `marker` / `highlighter`）。
        public var penTool: RealtimeInkTool?
        /// 建议墨色十六进制值（如 `"#1E4FB8"`、`"#8B2635"`）。
        public var colorHex: String?

        public init(
            fontSize: Double? = nil,
            lineWidth: Double? = nil,
            penTool: RealtimeInkTool? = nil,
            colorHex: String? = nil
        ) {
            self.fontSize = fontSize.flatMap { $0.isFinite ? $0 : nil }
            self.lineWidth = lineWidth.flatMap { $0.isFinite ? $0 : nil }
            self.penTool = penTool
            let trimmed = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.colorHex = (trimmed?.isEmpty == false) ? trimmed : nil
        }

        public var clampedFontSize: CGFloat? {
            fontSize.map { CGFloat(min(max($0, 14.0), 42.0)) }
        }

        public var clampedLineWidth: CGFloat? {
            lineWidth.map { CGFloat(min(max($0, 0.9), 6.0)) }
        }
    }

    public var placementMode: PlacementMode
    public var shouldCreateStickyNote: Bool
    public var stickyNotePlan: StickyNotePlan?
    public var targetStickyNoteID: String?
    public var drawDiagramInStickyNote: Bool?
    public var writeRegion1000: [Double]?
    public var plotRegion1000: [Double]?
    public var overlayTargetLandmarkID: String?
    public var overlayRect1000: [Double]?
    public var typography: Typography?
    public var reason: String?

    public init(
        placementMode: PlacementMode,
        shouldCreateStickyNote: Bool = false,
        stickyNotePlan: StickyNotePlan? = nil,
        targetStickyNoteID: String? = nil,
        drawDiagramInStickyNote: Bool? = nil,
        writeRegion1000: [Double]? = nil,
        plotRegion1000: [Double]? = nil,
        overlayTargetLandmarkID: String? = nil,
        overlayRect1000: [Double]? = nil,
        typography: Typography? = nil,
        reason: String? = nil
    ) {
        self.placementMode = placementMode
        self.shouldCreateStickyNote = shouldCreateStickyNote || (placementMode == .stickyNote)
        self.stickyNotePlan = stickyNotePlan
        let trimmedTargetNote = targetStickyNoteID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetStickyNoteID = (trimmedTargetNote?.isEmpty == false) ? trimmedTargetNote : nil
        self.drawDiagramInStickyNote = drawDiagramInStickyNote
        self.writeRegion1000 = Self.sanitizeBBox1000(writeRegion1000)
        self.plotRegion1000 = Self.sanitizeBBox1000(plotRegion1000)
        let trimmedLandmark = overlayTargetLandmarkID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.overlayTargetLandmarkID = (trimmedLandmark?.isEmpty == false) ? trimmedLandmark : nil
        self.overlayRect1000 = Self.sanitizeBBox1000(overlayRect1000)
        self.typography = typography
        let trimmedReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reason = (trimmedReason?.isEmpty == false) ? trimmedReason : nil
    }

    public var wantsStickyNoteSession: Bool {
        placementMode == .stickyNote || placementMode == .existingStickyNote || shouldCreateStickyNote
    }

    public var hasActivePlacement: Bool {
        placementMode != .none
    }

    public func writeRegion(in viewport: CGRect) -> CGRect? {
        Self.rectFromBBox1000(writeRegion1000, in: viewport)
    }

    public func plotRegion(in viewport: CGRect) -> CGRect? {
        Self.rectFromBBox1000(plotRegion1000, in: viewport)
    }

    public func overlayRect(in viewport: CGRect) -> CGRect? {
        Self.rectFromBBox1000(overlayRect1000, in: viewport)
    }

    public func stickyNoteRect(in viewport: CGRect) -> CGRect? {
        stickyNotePlan?.rect(in: viewport)
    }

    /// 将 `[x0, y0, x1, y1]`（兼容 `0..1000` 或 `0..1`）转为合法 `RealtimeNormRect`。
    public static func normRect(fromBBox1000 raw: [Double]?) -> RealtimeNormRect? {
        guard let box = sanitizeBBox1000(raw) else { return nil }
        let x0 = box[0] / 1000.0
        let y0 = box[1] / 1000.0
        let x1 = box[2] / 1000.0
        let y1 = box[3] / 1000.0
        guard x1 - x0 >= 0.015, y1 - y0 >= 0.015 else { return nil }
        return RealtimeNormRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 将 `[x0, y0, x1, y1]` 转换为视口坐标系 `CGRect`。
    public static func rectFromBBox1000(_ raw: [Double]?, in viewport: CGRect) -> CGRect? {
        guard viewport.width > 10, viewport.height > 10,
              let norm = normRect(fromBBox1000: raw) else {
            return nil
        }
        let r = norm.toRect(in: viewport)
        return (r.width >= 16 && r.height >= 12) ? r : nil
    }

    private static func sanitizeBBox1000(_ raw: [Double]?) -> [Double]? {
        guard let raw, raw.count >= 4,
              raw[0].isFinite, raw[1].isFinite, raw[2].isFinite, raw[3].isFinite else {
            return nil
        }
        let maxAbs = max(abs(raw[0]), max(abs(raw[1]), max(abs(raw[2]), abs(raw[3]))))
        let scale: Double = (maxAbs > 0 && maxAbs <= 1.0001) ? 1000.0 : 1.0
        let a = min(max(raw[0] * scale, 0.0), 1000.0)
        let b = min(max(raw[1] * scale, 0.0), 1000.0)
        let c = min(max(raw[2] * scale, 0.0), 1000.0)
        let d = min(max(raw[3] * scale, 0.0), 1000.0)
        let x0 = min(a, c)
        let y0 = min(b, d)
        let x1 = max(a, c)
        let y1 = max(b, d)
        guard x1 - x0 >= 15.0, y1 - y0 >= 15.0 else { return nil }
        return [x0, y0, x1, y1]
    }

    // MARK: - 宽松容错 JSON 解析器（支持 Markdown 代码块、`<think>` 块、snake_case / camelCase 混排与字段容错）

    public static func parse(fromRawText raw: String) -> SpatialLayoutDirective? {
        let stripped = stripThinkTagsAndMarkdownFences(raw)
        guard !stripped.isEmpty else { return nil }
        guard let root = extractFirstJSONObject(from: stripped) else { return nil }
        return parse(fromJSONObject: root)
    }

    public static func parse(fromJSONObject dict: [String: Any]) -> SpatialLayoutDirective? {
        // 兼容模型偶发套一层 {"directive": {...}} 或 {"layout": {...}}
        let obj: [String: Any]
        if let nested = (dict["directive"] as? [String: Any])
            ?? (dict["layout_directive"] as? [String: Any])
            ?? (dict["layout"] as? [String: Any]) {
            obj = nested
        } else {
            obj = dict
        }

        let rawMode = obj["placement_mode"] as? String
            ?? obj["placementMode"] as? String
            ?? obj["mode"] as? String
        let parsedMode = PlacementMode.parse(rawMode)

        let rawShouldCreate = parseBool(
            obj["should_create_sticky_note"]
            ?? obj["shouldCreateStickyNote"]
            ?? obj["create_sticky_note"]
            ?? obj["createStickyNote"]
        )

        let stickyPlan: StickyNotePlan? = {
            guard let planDict = (obj["sticky_note_plan"] as? [String: Any])
                ?? (obj["stickyNotePlan"] as? [String: Any])
                ?? (obj["sticky_plan"] as? [String: Any]) else {
                return nil
            }
            let rect = parseBBox1000(
                planDict["rect_1000"]
                ?? planDict["rect1000"]
                ?? planDict["bbox_1000"]
                ?? planDict["bbox1000"]
                ?? planDict["rect"]
                ?? planDict["bounds"]
            ) ?? [520, 220, 910, 560]
            let style = RealtimeStickyNoteStyle.parse(
                planDict["style"] as? String
                ?? planDict["paper_style"] as? String
                ?? planDict["color_theme"] as? String
            )
            let title = planDict["title"] as? String ?? planDict["header"] as? String
            return StickyNotePlan(rect1000: rect, style: style, title: title)
        }()

        let targetStickyID = (
            obj["target_sticky_note_id"] as? String
            ?? obj["targetStickyNoteID"] as? String
            ?? obj["targetStickyNoteId"] as? String
            ?? obj["sticky_note_id"] as? String
            ?? obj["stickyNoteID"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)

        let drawDiagramInSticky = parseBool(
            obj["draw_diagram_in_sticky_note"]
            ?? obj["drawDiagramInStickyNote"]
            ?? obj["diagram_in_sticky_note"]
            ?? obj["diagramInStickyNote"]
            ?? obj["plot_in_sticky_note"]
            ?? obj["plotInStickyNote"]
        )

        let writeRegion = parseBBox1000(
            obj["write_region_1000"]
            ?? obj["writeRegion1000"]
            ?? obj["write_region"]
            ?? obj["writeRegion"]
        )
        let plotRegion = parseBBox1000(
            obj["plot_region_1000"]
            ?? obj["plotRegion1000"]
            ?? obj["plot_region"]
            ?? obj["plotRegion"]
        )
        let overlayLandmarkID = (
            obj["overlay_target_landmark_id"] as? String
            ?? obj["overlayTargetLandmarkID"] as? String
            ?? obj["overlayTargetLandmarkId"] as? String
            ?? obj["target_landmark_id"] as? String
            ?? obj["targetLandmarkID"] as? String
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let overlayRect = parseBBox1000(
            obj["overlay_rect_1000"]
            ?? obj["overlayRect1000"]
            ?? obj["overlay_rect"]
            ?? obj["overlayRect"]
        )

        let typography: Typography? = {
            let typoDict = (obj["typography"] as? [String: Any])
                ?? (obj["style_spec"] as? [String: Any])
                ?? (obj["brush"] as? [String: Any])
            let fontSize = parseDouble(
                typoDict?["font_size"]
                ?? typoDict?["fontSize"]
                ?? typoDict?["font_size_pt"]
                ?? obj["font_size"]
                ?? obj["fontSize"]
            )
            let lineWidth = parseDouble(
                typoDict?["line_width"]
                ?? typoDict?["lineWidth"]
                ?? typoDict?["stroke_width"]
                ?? typoDict?["width"]
                ?? obj["line_width"]
                ?? obj["lineWidth"]
            )
            let rawPenTool = typoDict?["pen_tool"] as? String
                ?? typoDict?["penTool"] as? String
                ?? typoDict?["tool"] as? String
                ?? obj["pen_tool"] as? String
                ?? obj["penTool"] as? String
            let penTool: RealtimeInkTool? = rawPenTool.flatMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : RealtimeInkTool.parse(trimmed)
            }
            let colorHex = (
                typoDict?["color_hex"] as? String
                ?? typoDict?["colorHex"] as? String
                ?? typoDict?["color"] as? String
                ?? obj["color_hex"] as? String
                ?? obj["colorHex"] as? String
            )?.trimmingCharacters(in: .whitespacesAndNewlines)

            if fontSize == nil && lineWidth == nil && penTool == nil && (colorHex?.isEmpty ?? true) {
                return nil
            }
            return Typography(
                fontSize: fontSize,
                lineWidth: lineWidth,
                penTool: penTool,
                colorHex: colorHex
            )
        }()

        let reason = obj["reason"] as? String ?? obj["note"] as? String

        // 推断最终 placementMode（字段缺失时按已给空间计划智能补全，保证高容错）
        let resolvedMode: PlacementMode
        if let parsedMode {
            resolvedMode = parsedMode
        } else if rawShouldCreate == true || stickyPlan != nil {
            resolvedMode = .stickyNote
        } else if targetStickyID?.isEmpty == false {
            resolvedMode = .existingStickyNote
        } else if overlayLandmarkID?.isEmpty == false || overlayRect != nil {
            resolvedMode = .overlayTarget
        } else if writeRegion != nil || plotRegion != nil {
            resolvedMode = .blankCanvas
        } else {
            return nil
        }

        let shouldCreate = rawShouldCreate ?? (resolvedMode == .stickyNote)
        return SpatialLayoutDirective(
            placementMode: resolvedMode,
            shouldCreateStickyNote: shouldCreate,
            stickyNotePlan: stickyPlan,
            targetStickyNoteID: targetStickyID,
            drawDiagramInStickyNote: drawDiagramInSticky,
            writeRegion1000: writeRegion,
            plotRegion1000: plotRegion,
            overlayTargetLandmarkID: overlayLandmarkID,
            overlayRect1000: overlayRect,
            typography: typography,
            reason: reason
        )
    }

    private static func parseBBox1000(_ raw: Any?) -> [Double]? {
        if let arr = raw as? [Any], arr.count >= 4,
           let a = parseDouble(arr[0]),
           let b = parseDouble(arr[1]),
           let c = parseDouble(arr[2]),
           let d = parseDouble(arr[3]) {
            return sanitizeBBox1000([a, b, c, d])
        }
        if let dict = raw as? [String: Any] {
            if let x0 = parseDouble(dict["x0"] ?? dict["left"]),
               let y0 = parseDouble(dict["y0"] ?? dict["top"]),
               let x1 = parseDouble(dict["x1"] ?? dict["right"]),
               let y1 = parseDouble(dict["y1"] ?? dict["bottom"]) {
                return sanitizeBBox1000([x0, y0, x1, y1])
            }
            if let x = parseDouble(dict["x"]),
               let y = parseDouble(dict["y"]),
               let w = parseDouble(dict["w"] ?? dict["width"]),
               let h = parseDouble(dict["h"] ?? dict["height"]) {
                return sanitizeBBox1000([x, y, x + w, y + h])
            }
        }
        return nil
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double, d.isFinite { return d }
        if let i = raw as? Int { return Double(i) }
        if let f = raw as? Float, f.isFinite { return Double(f) }
        if let n = raw as? NSNumber {
            // 避免把 Bool 的 NSNumber 当作 0/1 坐标
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let v = n.doubleValue
            return v.isFinite ? v : nil
        }
        if let s = raw as? String,
           let v = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)),
           v.isFinite {
            return v
        }
        return nil
    }

    private static func parseBool(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let s = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ["true", "1", "yes"].contains(s) { return true }
            if ["false", "0", "no"].contains(s) { return false }
        }
        return nil
    }

    private static func stripThinkTagsAndMarkdownFences(_ raw: String) -> String {
        var text = raw
        if let thinkRegex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..., in: text)
            text = thinkRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        if let fenceRegex = try? NSRegularExpression(pattern: #"```[a-zA-Z0-9_-]*\s*"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = fenceRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        text = text.replacingOccurrences(of: "```", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFirstJSONObject(from text: String) -> [String: Any]? {
        let bytes = Array(text.utf8)
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: Int?

        for i in 0..<bytes.count {
            let b = bytes[i]
            if depth > 0 {
                if inString {
                    if escaped {
                        escaped = false
                    } else if b == 0x5C {
                        escaped = true
                    } else if b == 0x22 {
                        inString = false
                    }
                } else {
                    if b == 0x22 {
                        inString = true
                    } else if b == 0x7B {
                        depth += 1
                    } else if b == 0x7D {
                        depth -= 1
                        if depth == 0, let start = startIdx {
                            let slice = Data(bytes[start...i])
                            if let obj = decodeLenientJSONObject(slice) {
                                return obj
                            }
                            startIdx = nil
                        }
                    }
                }
            } else if b == 0x7B {
                startIdx = i
                depth = 1
                inString = false
                escaped = false
            }
        }
        // 截断兜底：若对象未闭合则尝试自动补全闭合括号
        if depth > 0, let start = startIdx {
            var tail = Data(bytes[start...])
            if inString { tail.append(0x22) }
            for _ in 0..<depth { tail.append(0x7D) }
            return decodeLenientJSONObject(tail)
        }
        return nil
    }

    private static func decodeLenientJSONObject(_ data: Data) -> [String: Any]? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard var str = String(data: data, encoding: .utf8) else { return nil }
        // 移除非法尾逗号（如 `, }` 或 `, ]`）
        if let trailingComma = try? NSRegularExpression(pattern: #",\s*([\}\]])"#) {
            let range = NSRange(str.startIndex..., in: str)
            str = trailingComma.stringByReplacingMatches(in: str, range: range, withTemplate: "$1")
        }
        guard let cleanedData = str.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: cleanedData) as? [String: Any]
    }
}

// MARK: - 视觉排版导演 AI 场景结构化摘要

/// 喂给线程 2（视觉排版导演 AI）的紧凑结构化空间感知摘要（全部坐标统一为 `0..1000`）。
public struct SpatialLayoutSceneSummary: Sendable {
    public var utterance: String
    public var surfaceKind: String
    public var viewportSize: CGSize
    public var safeBounds1000: [Int]
    public var pageLandmarks: [RealtimePageLandmark]
    public var occupiedBoxes1000: [[Int]]
    public var blankZones1000: [[Int]]
    public var activeStickyNotes: [RealtimeActiveStickyNoteSummary]
    public var laserBox1000: [Int]?
    public var laserGesture: RealtimeLaserContextMetadata.GestureKind?
    public var laserIsBlank: Bool?
    public var recentAIFigureBox1000: [Int]?
    public var recentAIFigureKind: String?
    public var canvasGeometryJSON: String?
    /// 当前页面已落墨的 AI 对象台账摘要（`AI1/AI2...`），供导演 AI 识别纠偏目标并防叠写。
    public var committedAIItems: [RealtimeCommittedAIItemPromptSummary]
    /// 当前页面提取出的独立填空槽位（`B1/B2...`）。
    public var blankSlots: [RealtimeBlankSlot]

    public init(
        utterance: String,
        surfaceKind: String = "html",
        viewportSize: CGSize = CGSize(width: 1024, height: 768),
        safeBounds1000: [Int] = [40, 60, 940, 840],
        pageLandmarks: [RealtimePageLandmark] = [],
        occupiedBoxes1000: [[Int]] = [],
        blankZones1000: [[Int]] = [],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary] = [],
        laserBox1000: [Int]? = nil,
        laserGesture: RealtimeLaserContextMetadata.GestureKind? = nil,
        laserIsBlank: Bool? = nil,
        recentAIFigureBox1000: [Int]? = nil,
        recentAIFigureKind: String? = nil,
        committedAIItems: [RealtimeCommittedAIItemPromptSummary] = [],
        blankSlots: [RealtimeBlankSlot] = []
    ) {
        self.utterance = utterance
        self.surfaceKind = surfaceKind
        self.viewportSize = viewportSize
        self.safeBounds1000 = safeBounds1000
        self.pageLandmarks = pageLandmarks
        self.occupiedBoxes1000 = occupiedBoxes1000
        self.blankZones1000 = blankZones1000
        self.activeStickyNotes = activeStickyNotes
        self.laserBox1000 = laserBox1000
        self.laserGesture = laserGesture
        self.laserIsBlank = laserIsBlank
        self.recentAIFigureBox1000 = recentAIFigureBox1000
        self.recentAIFigureKind = recentAIFigureKind
        self.committedAIItems = committedAIItems
        self.blankSlots = blankSlots
    }

    public static func from(
        utterance: String,
        surfaceKind: String,
        context: StrokeSynthesisAnchorContext,
        activeStickyNotes: [RealtimeActiveStickyNoteSummary],
        laserGesture: RealtimeLaserContextMetadata.GestureKind? = nil,
        laserIsBlank: Bool? = nil,
        recentFigure: RecentAIFigureMemory? = nil,
        committedAIItems: [RealtimeCommittedAIItemPromptSummary] = [],
        blankSlots: [RealtimeBlankSlot] = []
    ) -> SpatialLayoutSceneSummary {
        let vp = context.viewportBounds
        let safe = context.effectiveSafeBounds
        let computedBlanks = StrokeSynthesizer.computeBlankZoneCandidates(
            in: safe,
            avoiding: context.avoidRects,
            seededWith: context.preferredBlankZones
        )
        let occupied1000 = context.avoidRects.prefix(28).map { bbox1000(for: $0, in: vp) }
        let blanks1000 = computedBlanks.prefix(10).map { bbox1000(for: $0, in: vp) }
        let laser1000 = context.laserBoxInViewport.map { bbox1000(for: $0, in: vp) }
        let fig1000 = recentFigure.map { bbox1000(for: $0.boundsInViewport, in: vp) }
            ?? context.recentAIFigureBounds.map { bbox1000(for: $0, in: vp) }

        return SpatialLayoutSceneSummary(
            utterance: utterance,
            surfaceKind: surfaceKind,
            viewportSize: vp.size,
            safeBounds1000: bbox1000(for: safe, in: vp),
            pageLandmarks: Array(context.pageLandmarks.prefix(24)),
            occupiedBoxes1000: occupied1000,
            blankZones1000: blanks1000,
            activeStickyNotes: activeStickyNotes,
            laserBox1000: laser1000,
            laserGesture: laserGesture,
            laserIsBlank: laserIsBlank,
            recentAIFigureBox1000: fig1000,
            recentAIFigureKind: recentFigure?.figureKind,
            committedAIItems: Array(committedAIItems.prefix(24)),
            blankSlots: Array((blankSlots.isEmpty ? context.blankSlots : blankSlots).prefix(24))
        )
    }

    public static func bbox1000(for rect: CGRect, in viewport: CGRect) -> [Int] {
        let w = max(viewport.width, 1)
        let h = max(viewport.height, 1)
        let x0 = Int((((rect.minX - viewport.minX) / w) * 1000.0).rounded())
        let y0 = Int((((rect.minY - viewport.minY) / h) * 1000.0).rounded())
        let x1 = Int((((rect.maxX - viewport.minX) / w) * 1000.0).rounded())
        let y1 = Int((((rect.maxY - viewport.minY) / h) * 1000.0).rounded())
        return [
            min(max(x0, 0), 1000),
            min(max(y0, 0), 1000),
            min(max(x1, 0), 1000),
            min(max(y1, 0), 1000)
        ]
    }

    public func toPromptJSON() -> String {
        var root: [String: Any] = [
            "utterance": utterance,
            "surface_kind": surfaceKind,
            "viewport_size": [Int(viewportSize.width.rounded()), Int(viewportSize.height.rounded())],
            "safe_bounds_1000": safeBounds1000
        ]
        if let data = canvasGeometryJSON?.data(using: .utf8),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["visible_pages", "visible_polygons", "visible_plots"] { root[key] = info[key] }
        }
        if !pageLandmarks.isEmpty {
            root["page_landmarks"] = pageLandmarks.map(\.promptJSONObject)
        }
        if !occupiedBoxes1000.isEmpty {
            root["occupied_boxes"] = occupiedBoxes1000
        }
        if !blankZones1000.isEmpty {
            root["blank_zones"] = blankZones1000
        }
        if !activeStickyNotes.isEmpty {
            root["active_sticky_notes"] = activeStickyNotes.enumerated().map { idx, note -> [String: Any] in
                var entry = note.promptJSONObject
                entry["short_id"] = "S\(idx + 1)"
                return entry
            }
        }
        if !committedAIItems.isEmpty {
            root["committed_ai_items"] = committedAIItems.map(\.promptJSONObject)
        }
        if !blankSlots.isEmpty {
            root["blank_slots"] = blankSlots.map(\.promptJSONObject)
        }
        if let laserBox1000 {
            var laserObj: [String: Any] = ["bbox_1000": laserBox1000]
            if let laserGesture { laserObj["gesture"] = laserGesture.rawValue }
            if let laserIsBlank { laserObj["is_blank"] = laserIsBlank }
            root["laser_box"] = laserObj
        }
        if let recentAIFigureBox1000 {
            var figObj: [String: Any] = ["bbox_1000": recentAIFigureBox1000]
            if let recentAIFigureKind, !recentAIFigureKind.isEmpty {
                figObj["kind"] = recentAIFigureKind
            }
            root["recent_ai_figure_box"] = figObj
        }
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}

// MARK: - 纯 CoreGraphics `0..1000` 标尺网格叠加器（仅供导演 AI 私有副本图，绝不触碰用户屏幕）

public enum SpatialLayoutGridOverlayRenderer {

    /// 在发给导演 AI 的私有副本图上叠加清晰的 `0..1000` 10×10 标尺网格、四边刻度 `100..900`、
    /// `page_landmarks` 编号框（`L1/L2...`）、已有便签虚线框（`S1/S2...`）、活跃红激光圈及近期 AI 图形框。
    /// 输出尺寸与输入 `baseImage` 严格 1:1 一致，纯 CoreGraphics + CoreText 跨平台零 UIKit 依赖。
    public static func renderGridOverlay(
        baseImage: CGImage,
        pageLandmarks: [RealtimePageLandmark] = [],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary] = [],
        laserBox: RealtimeNormRect? = nil,
        laserPoints: [RealtimeNormPoint] = [],
        recentAIFigureBox: RealtimeNormRect? = nil,
        committedAIItems: [RealtimeCommittedAIItemPromptSummary] = [],
        blankSlots: [RealtimeBlankSlot] = []
    ) -> CGImage? {
        let w = baseImage.width
        let h = baseImage.height
        guard w >= 16, h >= 16 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let cg = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let cw = CGFloat(w)
        let ch = CGFloat(h)
        let fullRect = CGRect(x: 0, y: 0, width: cw, height: ch)
        cg.interpolationQuality = .high
        cg.draw(baseImage, in: fullRect)

        // 屏幕归一化坐标 (0..1, 左上原点) → CoreGraphics 坐标 (左下原点)
        func toCGPoint(_ nx: Double, _ ny: Double) -> CGPoint {
            CGPoint(x: CGFloat(nx) * cw, y: (1.0 - CGFloat(ny)) * ch)
        }
        func toCGRect(_ norm: RealtimeNormRect) -> CGRect {
            let x = CGFloat(norm.x) * cw
            let yTop = CGFloat(norm.y) * ch
            let rw = CGFloat(norm.width) * cw
            let rh = CGFloat(norm.height) * ch
            return CGRect(x: x, y: ch - (yTop + rh), width: rw, height: rh)
        }

        let shortEdge = min(cw, ch)
        let labelFontSize = max(9.0, min(14.0, (shortEdge * 0.019).rounded()))
        let badgeFontSize = max(9.0, min(13.0, (shortEdge * 0.018).rounded()))

        // 1) 10×10 0..1000 坐标标尺网格线（每 100 格细虚线 + 微弱白底晕线，明暗背景皆清晰可读）
        cg.saveGState()
        let dashLengths: [CGFloat] = [4.0, 4.0]
        for step in stride(from: 100, through: 900, by: 100) {
            let t = Double(step) / 1000.0
            let vx = CGFloat(t) * cw
            let hy = (1.0 - CGFloat(t)) * ch

            // 白晕垫底
            cg.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.42)
            cg.setLineWidth(1.8)
            cg.setLineDash(phase: 0, lengths: dashLengths)
            cg.move(to: CGPoint(x: vx, y: 0)); cg.addLine(to: CGPoint(x: vx, y: ch))
            cg.move(to: CGPoint(x: 0, y: hy)); cg.addLine(to: CGPoint(x: cw, y: hy))
            cg.strokePath()

            // 主标尺蓝灰细虚线
            let isMajorMid = (step == 500)
            cg.setStrokeColor(red: 0.12, green: 0.31, blue: 0.72, alpha: isMajorMid ? 0.56 : 0.36)
            cg.setLineWidth(isMajorMid ? 1.2 : 0.9)
            cg.setLineDash(phase: 0, lengths: dashLengths)
            cg.move(to: CGPoint(x: vx, y: 0)); cg.addLine(to: CGPoint(x: vx, y: ch))
            cg.move(to: CGPoint(x: 0, y: hy)); cg.addLine(to: CGPoint(x: cw, y: hy))
            cg.strokePath()
        }
        cg.restoreGState()

        // 2) 四边刻度数字 100..900
        let tickPillBg = CGColor(colorSpace: colorSpace, components: [0.08, 0.14, 0.28, 0.74])!
        let whiteText = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.98])!
        for step in stride(from: 100, through: 900, by: 100) {
            let label = "\(step)"
            let t = Double(step) / 1000.0
            let vx = CGFloat(t) * cw
            let hy = (1.0 - CGFloat(t)) * ch
            // 上边 & 下边 X 刻度
            drawBadge(label, centeredAt: CGPoint(x: vx, y: ch - labelFontSize * 0.82), fontSize: labelFontSize, bgColor: tickPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
            drawBadge(label, centeredAt: CGPoint(x: vx, y: labelFontSize * 0.82), fontSize: labelFontSize, bgColor: tickPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
            // 左边 & 右边 Y 刻度
            let sideOffset = labelFontSize * 1.45
            drawBadge(label, centeredAt: CGPoint(x: sideOffset, y: hy), fontSize: labelFontSize, bgColor: tickPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
            drawBadge(label, centeredAt: CGPoint(x: cw - sideOffset, y: hy), fontSize: labelFontSize, bgColor: tickPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 3) 页面语义锚点 page_landmarks 编号框（L1/L2...）
        for lm in pageLandmarks.prefix(24) {
            let r = toCGRect(lm.bounds)
            guard r.width >= 4, r.height >= 4 else { continue }
            let rgb: (CGFloat, CGFloat, CGFloat) = {
                switch lm.kind {
                case .formula: return (0.85, 0.42, 0.08)
                case .diagram: return (0.06, 0.56, 0.54)
                case .heading, .callout: return (0.24, 0.36, 0.78)
                case .text, .control: return (0.38, 0.44, 0.54)
                }
            }()
            cg.saveGState()
            cg.setStrokeColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 0.72)
            cg.setLineWidth(1.25)
            cg.stroke(r)
            cg.restoreGState()

            let pillBg = CGColor(colorSpace: colorSpace, components: [rgb.0, rgb.1, rgb.2, 0.88])!
            let badgeCenter = CGPoint(
                x: min(max(r.minX + badgeFontSize * 0.9, badgeFontSize), cw - badgeFontSize),
                y: min(max(r.maxY - badgeFontSize * 0.65, badgeFontSize), ch - badgeFontSize)
            )
            drawBadge(lm.id, centeredAt: badgeCenter, fontSize: badgeFontSize, bgColor: pillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 4) 已有可揭开便签虚线框（S1/S2...）
        let stickyStroke = (r: CGFloat(0.56), g: CGFloat(0.24), b: CGFloat(0.76))
        let stickyPillBg = CGColor(colorSpace: colorSpace, components: [stickyStroke.r, stickyStroke.g, stickyStroke.b, 0.90])!
        for (idx, note) in activeStickyNotes.enumerated() {
            let r = toCGRect(note.bounds)
            guard r.width >= 4, r.height >= 4 else { continue }
            cg.saveGState()
            cg.setStrokeColor(red: stickyStroke.r, green: stickyStroke.g, blue: stickyStroke.b, alpha: note.isPeeled ? 0.55 : 0.88)
            cg.setLineWidth(note.isPeeled ? 1.4 : 2.0)
            cg.setLineDash(phase: 0, lengths: note.isPeeled ? [3, 3] : [6, 3])
            cg.stroke(r)
            cg.restoreGState()

            let tag = note.isPeeled ? "S\(idx + 1)*" : "S\(idx + 1)"
            let badgeCenter = CGPoint(
                x: min(max(r.minX + badgeFontSize * 1.1, badgeFontSize), cw - badgeFontSize),
                y: min(max(r.maxY - badgeFontSize * 0.65, badgeFontSize), ch - badgeFontSize)
            )
            drawBadge(tag, centeredAt: badgeCenter, fontSize: badgeFontSize, bgColor: stickyPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 5) 近期 AI 图形框（FIG）
        if let figNorm = recentAIFigureBox, figNorm.width > 0.01, figNorm.height > 0.01 {
            let r = toCGRect(figNorm)
            cg.saveGState()
            cg.setStrokeColor(red: 0.14, green: 0.62, blue: 0.42, alpha: 0.78)
            cg.setLineWidth(1.6)
            cg.setLineDash(phase: 0, lengths: [5, 4])
            cg.stroke(r)
            cg.restoreGState()
            let figBg = CGColor(colorSpace: colorSpace, components: [0.12, 0.55, 0.36, 0.86])!
            drawBadge("FIG", centeredAt: CGPoint(x: r.minX + badgeFontSize * 1.3, y: r.maxY - badgeFontSize * 0.65), fontSize: badgeFontSize, bgColor: figBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 5b) 已落墨 AI 对象青色虚线框（AI1/AI2...），方便模型视觉核验自己填的位置是否压等号/偏移
        let aiStroke = (r: CGFloat(0.05), g: CGFloat(0.58), b: CGFloat(0.76))
        let aiPillBg = CGColor(colorSpace: colorSpace, components: [aiStroke.r, aiStroke.g, aiStroke.b, 0.92])!
        for item in committedAIItems.prefix(24) {
            let r = toCGRect(item.bounds)
            guard r.width >= 3, r.height >= 3 else { continue }
            cg.saveGState()
            cg.setStrokeColor(red: aiStroke.r, green: aiStroke.g, blue: aiStroke.b, alpha: 0.88)
            cg.setLineWidth(1.6)
            cg.setLineDash(phase: 0, lengths: [4, 3])
            cg.stroke(r)
            cg.restoreGState()
            let badgeCenter = CGPoint(
                x: min(max(r.minX + badgeFontSize * 1.15, badgeFontSize), cw - badgeFontSize),
                y: min(max(r.maxY + badgeFontSize * 0.55, badgeFontSize), ch - badgeFontSize)
            )
            drawBadge(item.id, centeredAt: badgeCenter, fontSize: max(8.5, badgeFontSize - 1), bgColor: aiPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 5c) 检测到的填空槽（B1/B2...）绿色细基线与标号
        let blankStroke = (r: CGFloat(0.12), g: CGFloat(0.64), b: CGFloat(0.34))
        let blankPillBg = CGColor(colorSpace: colorSpace, components: [blankStroke.r, blankStroke.g, blankStroke.b, 0.85])!
        for slot in blankSlots.prefix(24) {
            let r = toCGRect(slot.bounds)
            guard r.width >= 6, r.height >= 4 else { continue }
            cg.saveGState()
            cg.setStrokeColor(red: blankStroke.r, green: blankStroke.g, blue: blankStroke.b, alpha: 0.65)
            cg.setLineWidth(1.2)
            cg.setLineDash(phase: 0, lengths: [3, 3])
            cg.stroke(r)
            cg.restoreGState()
            let badgeCenter = CGPoint(
                x: min(max(r.maxX - badgeFontSize * 0.9, badgeFontSize), cw - badgeFontSize),
                y: min(max(r.minY - badgeFontSize * 0.5, badgeFontSize), ch - badgeFontSize)
            )
            drawBadge(slot.id, centeredAt: badgeCenter, fontSize: max(8.5, badgeFontSize - 1), bgColor: blankPillBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        // 6) 活跃红激光轨迹与红虚线框（LASER）
        if laserPoints.count >= 2 {
            cg.saveGState()
            cg.setStrokeColor(red: 0.94, green: 0.20, blue: 0.16, alpha: 0.88)
            cg.setLineWidth(2.8)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            let p0 = toCGPoint(laserPoints[0].x, laserPoints[0].y)
            cg.move(to: p0)
            for pt in laserPoints.dropFirst() {
                cg.addLine(to: toCGPoint(pt.x, pt.y))
            }
            cg.strokePath()
            cg.restoreGState()
        }
        if let laserBox, laserBox.width > 0.005, laserBox.height > 0.005 {
            let r = toCGRect(laserBox)
            cg.saveGState()
            cg.setStrokeColor(red: 0.92, green: 0.18, blue: 0.14, alpha: 0.90)
            cg.setLineWidth(2.2)
            cg.setLineDash(phase: 0, lengths: [6, 4])
            cg.stroke(r)
            cg.restoreGState()
            let laserBg = CGColor(colorSpace: colorSpace, components: [0.88, 0.16, 0.14, 0.92])!
            drawBadge("LASER", centeredAt: CGPoint(x: r.minX + badgeFontSize * 1.9, y: r.maxY - badgeFontSize * 0.65), fontSize: badgeFontSize, bgColor: laserBg, textColor: whiteText, in: cg, canvasSize: fullRect.size)
        }

        return cg.makeImage()
    }

    /// 将 JPEG 字节流解码 → 叠加 `0..1000` 标尺网格 → 重新编码为紧凑 JPEG 字节流（纯 CoreGraphics + ImageIO，跨平台可测）。
    public static func renderGridOverlayJPEG(
        fromJPEGData jpegData: Data,
        pageLandmarks: [RealtimePageLandmark] = [],
        activeStickyNotes: [RealtimeActiveStickyNoteSummary] = [],
        laserBox: RealtimeNormRect? = nil,
        laserPoints: [RealtimeNormPoint] = [],
        recentAIFigureBox: RealtimeNormRect? = nil,
        committedAIItems: [RealtimeCommittedAIItemPromptSummary] = [],
        blankSlots: [RealtimeBlankSlot] = [],
        compressionQuality: CGFloat = 0.68
    ) -> Data? {
        guard let baseImage = decodeImage(from: jpegData),
              let overlaid = renderGridOverlay(
                  baseImage: baseImage,
                  pageLandmarks: pageLandmarks,
                  activeStickyNotes: activeStickyNotes,
                  laserBox: laserBox,
                  laserPoints: laserPoints,
                  recentAIFigureBox: recentAIFigureBox,
                  committedAIItems: committedAIItems,
                  blankSlots: blankSlots
              ) else {
            return nil
        }
        return encodeJPEG(overlaid, quality: compressionQuality)
    }

    public static func decodeImage(from data: Data) -> CGImage? {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
        #else
        return nil
        #endif
    }

    public static func encodeJPEG(_ image: CGImage, quality: CGFloat = 0.68) -> Data? {
        #if canImport(ImageIO)
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(max(quality, 0.1), 1.0)
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
        #else
        return nil
        #endif
    }

    private static func drawBadge(
        _ text: String,
        centeredAt rawCenter: CGPoint,
        fontSize: CGFloat,
        bgColor: CGColor,
        textColor: CGColor,
        in cg: CGContext,
        canvasSize: CGSize
    ) {
        #if canImport(CoreText)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: textColor
        ]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let textH = max(ascent + descent, fontSize)
        let padX: CGFloat = 3.5
        let padY: CGFloat = 1.8
        let pillW = textW + padX * 2
        let pillH = textH + padY * 2

        let cx = min(max(rawCenter.x, pillW * 0.5 + 1), max(pillW * 0.5 + 1, canvasSize.width - pillW * 0.5 - 1))
        let cy = min(max(rawCenter.y, pillH * 0.5 + 1), max(pillH * 0.5 + 1, canvasSize.height - pillH * 0.5 - 1))
        let pillRect = CGRect(x: cx - pillW * 0.5, y: cy - pillH * 0.5, width: pillW, height: pillH)

        cg.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
        cg.addPath(path)
        cg.setFillColor(bgColor)
        cg.fillPath()

        cg.textMatrix = .identity
        cg.textPosition = CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY + descent * 0.8)
        CTLineDraw(line, cg)
        cg.restoreGState()
        #endif
    }
}

// MARK: - 视觉排版导演 AI 并发客户端（复用当前 Skydive 同款模型发起第二条独立线程）

public final class SpatialLayoutDirectorClient: @unchecked Sendable {
    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let transport: HTTPTransport
    private let stateLock = NSLock()
    private var sessionDisablesVision = false
    private var sessionDisablesThinkingControl = false
    private var sessionDisablesTemperature = false
    private var sessionUseMaxCompletionTokensOverride: Bool?

    public init(session: URLSession = .shared) {
        self.transport = { request in
            try await session.data(for: request)
        }
    }

    public init(transport: @escaping HTTPTransport) {
        self.transport = transport
    }

    /// 复用当前 Skydive 同款模型与协议构造导演线程配置（若主通道为原生音频 WebSocket 模型则平滑复用其常规 HTTP 模型）。
    public static func resolveDirectorConfig(from primary: RealtimeSessionConfig) -> RealtimeSessionConfig {
        if primary.transportKind == .geminiLive
            || primary.transportKind == .openAIRealtime
            || UnifiedAIServiceStore.isNativeRealtimeModel(primary.model, provider: primary.protocolKind) {
            return RealtimeTransportFactory.makeStreamingFallbackConfig(from: primary)
        }
        return primary
    }

    /// 精炼专注的导演 AI 系统提示词（只做空间排版、便签与笔刷样式决策，不生成教学讲解正文，确保 ~0.5–1.5s 极速返回）。
    public static func systemPrompt() -> String {
        """
        你是墨页（InkBridge）并发视觉排版导演 AI。你只负责视觉空间、便签与笔刷样式决策，绝不写教学讲解正文。
        画面已叠加 0..1000 标尺网格（左上 0,0，右下 1000,1000）、页面元素标号 L1/L2、已有便签虚线框 S1/S2 与红激光圈 LASER，并附带场景 JSON 摘要。
        请严格仅输出单个合法 JSON 对象（不要任何解释或 Markdown 围栏，不需要的区域字段请设为 null，切勿随手填充无关坐标）：
        {
          "placement_mode": "blank_canvas" | "sticky_note" | "existing_sticky_note" | "overlay_target" | "laser_region" | "none",
          "should_create_sticky_note": true | false,
          "sticky_note_plan": { "rect_1000": [x0,y0,x1,y1], "style": "warmButter"|"sageMint"|"skyMist"|"blushPeach"|"ivoryGrid", "title": "短标题" },
          "target_sticky_note_id": "latest" | "S1" | "<uuid>",
          "draw_diagram_in_sticky_note": true | false,
          "write_region_1000": [x0,y0,x1,y1] | null,
          "plot_region_1000": [x0,y0,x1,y1] | null,
          "overlay_target_landmark_id": "L1" | null,
          "overlay_rect_1000": [x0,y0,x1,y1] | null,
          "typography": { "font_size": 22, "line_width": 2.2, "pen_tool": "pen"|"fountain_pen"|"marker"|"highlighter", "color_hex": "#1E4FB8" },
          "reason": "≤15字简短理由"
        }
        决策准则：
        画图位置由你结合用户指向和可见内容决定，safe_bounds_1000 和 blank_zones 是建议。纸张上以 visible_pages 的实际边界为准。内切圆、内接圆、外接圆等补图要与 visible_polygons 原图同层同位置，严禁另找空白区或另建便签。
        用户要分别标注多个图像时，每张图按 visible_plots 独立定位，返回 placement_mode="none"，不要用统一 write_region 把多个解析式挤到同一列。
        1. 纯语音问答、翻页/滚动/点击/调滑块/擦除/删除或揭盖便签/套索/投屏等无需单区落笔任务，或「先翻页/跳页/新建页再在新页面画图写字」类跨页复合指令，以及**批量多空填空、公式默写、位置纠偏/移动已有 AI 项（AI1/AI2...）**任务 → 务必返回 placement_mode="none"（交由精确空格坐标或 ai_item_action 处理，严禁把多空答案或待挪移的旧答案死锁进单个 write_region 或红激光框内！）。
        2. 圈出/框出/下划线/高亮/箭头指向页面已有公式或文字 → placement_mode="overlay_target"，填 overlay_target_landmark_id（优先 L1..Ln）与 overlay_rect_1000，选用醒目红 #E0453A 或荧光黄 #F2C230。
        3. 有活跃红激光圈且圈内为空白且用户不是在纠偏/挪走圈内错位笔迹 → placement_mode="laser_region"，write_region_1000/plot_region_1000 对齐红圈内部。
        4. 页面干净空白区充足（参考网格与 blank_zones，且避开工具栏、标题与正文）→ placement_mode="blank_canvas"，亲自选定靠近关联题目的 write_region_1000 和/或 plot_region_1000，并自主决定合适字号（16~32pt）、笔粗（1.2~3.5pt）、笔刷与墨色。
        5. 用户要求用便签写/画，或页面文字密集空间不足以工整容纳多步推导与配图 → placement_mode="sticky_note", should_create_sticky_note=true，自主选定不遮挡原题/关联公式的 sticky_note_plan（rect_1000、五款纸色、标题）与便签内 typography；若已有未揭开便签适合同题续写或继续画图，选 placement_mode="existing_sticky_note" + target_sticky_note_id（如 "S1"）。
           - 便签内画图规则：只要用户要求把推导与图像（如双曲线/椭圆/函数/几何图）一起写画进便签，或未要求在便签外画图，务必令 draw_diagram_in_sticky_note=true 且 plot_region_1000=null、write_region_1000=null，系统会按便签局部坐标把图工整画在便签内文字正下方；
           - 仅当用户明确要求“把图画在便签旁边的空白区/主画布上”时，才设 draw_diagram_in_sticky_note=false，并给出避开页面标题与正文的 plot_region_1000！
        """
    }

    /// 判断模型是否要求使用 `max_completion_tokens`（OpenAI `o1/o3/o4/gpt-5` 推理系列拒绝 `max_tokens` 会直接返回 HTTP 400）。
    public static func usesMaxCompletionTokens(model: String) -> Bool {
        var lower = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let slash = lower.lastIndex(of: "/") {
            lower = String(lower[lower.index(after: slash)...])
        }
        return lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4") || lower.hasPrefix("gpt-5")
    }

    private struct BuiltRequestMetadata {
        let request: URLRequest
        let sentTemperature: Bool
        let sentThinkingControl: Bool
        let sentMaxCompletionTokens: Bool
        let sentImage: Bool
    }

    /// 构造多协议（Gemini 原生 / OpenAI 兼容 / Kimi 省略 temperature / Anthropic Claude / DeepSeek）单发极速 JSON 请求。
    public static func buildDirectorRequest(
        config rawConfig: RealtimeSessionConfig,
        summary: SpatialLayoutSceneSummary,
        gridAnnotatedJPEGData: Data?,
        allowImage: Bool = true,
        allowThinkingControl: Bool = true,
        allowTemperature: Bool = true,
        useMaxCompletionTokensOverride: Bool? = nil,
        requestTimeout: TimeInterval = 5.0
    ) throws -> URLRequest {
        try buildDirectorRequestWithMetadata(
            config: rawConfig,
            summary: summary,
            gridAnnotatedJPEGData: gridAnnotatedJPEGData,
            allowImage: allowImage,
            allowThinkingControl: allowThinkingControl,
            allowTemperature: allowTemperature,
            useMaxCompletionTokensOverride: useMaxCompletionTokensOverride,
            requestTimeout: requestTimeout
        ).request
    }

    private static func buildDirectorRequestWithMetadata(
        config rawConfig: RealtimeSessionConfig,
        summary: SpatialLayoutSceneSummary,
        gridAnnotatedJPEGData: Data?,
        allowImage: Bool = true,
        allowThinkingControl: Bool = true,
        allowTemperature: Bool = true,
        useMaxCompletionTokensOverride: Bool? = nil,
        requestTimeout: TimeInterval = 5.0
    ) throws -> BuiltRequestMetadata {
        let config = resolveDirectorConfig(from: rawConfig)
        let sysPrompt = systemPrompt()
        let userText = "[场景空间摘要]\n\(summary.toPromptJSON())\n\n请立刻输出单条 JSON 视觉排版决策："
        let imageBase64 = (allowImage && gridAnnotatedJPEGData?.isEmpty == false)
            ? gridAnnotatedJPEGData?.base64EncodedString()
            : nil
        let thinkingProfile = AIModelThinkingCapabilities.resolve(
            provider: config.protocolKind,
            baseURL: config.baseURL,
            model: config.model
        )

        switch config.protocolKind {
        case .anthropic:
            let endpoint = try resolveEndpoint(
                baseURL: config.baseURL,
                defaultBase: AIProtocolKind.anthropic.defaultBaseURL,
                suffix: "/messages",
                overridePath: config.generationPath
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = requestTimeout
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            applyAuth(config: config, to: &request)

            var contentBlocks: [[String: Any]] = []
            if let imageBase64 {
                contentBlocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": imageBase64
                    ]
                ])
            }
            contentBlocks.append(["type": "text", "text": userText])

            // 导演线程明确关闭长思考（不下发 thinking），限制 max_tokens: 450 保证极速返回
            var body: [String: Any] = [
                "model": config.model,
                "max_tokens": 450,
                "stream": false,
                "system": sysPrompt,
                "messages": [
                    ["role": "user", "content": contentBlocks]
                ]
            ]
            if allowTemperature {
                body["temperature"] = 0.1
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return BuiltRequestMetadata(
                request: request,
                sentTemperature: allowTemperature,
                sentThinkingControl: false,
                sentMaxCompletionTokens: false,
                sentImage: imageBase64 != nil
            )

        case .google:
            let endpoint = try resolveGoogleGenerateEndpoint(
                baseURL: config.baseURL,
                model: config.model,
                overridePath: config.generationPath
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = requestTimeout
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuth(config: config, to: &request)

            var parts: [[String: Any]] = [["text": userText]]
            if let imageBase64 {
                parts.append([
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": imageBase64
                    ]
                ])
            }

            var sentThinkingControl = false
            var maxOutputTokens = 450
            var genConfig: [String: Any] = [:]
            if allowTemperature {
                genConfig["temperature"] = 0.1
            }
            let lowerGoogleModel = config.model.lowercased()
            if allowThinkingControl {
                if AIModelThinkingCapabilities.isGemini3OrNewer(config.model) {
                    let fastLevel = thinkingProfile.supportsThinkingControl
                        ? thinkingProfile.clamped(.minimal)
                        : .minimal
                    genConfig["thinkingConfig"] = [
                        "thinkingLevel": AIModelThinkingCapabilities.geminiThinkingLevelWireValue(for: fastLevel)
                    ]
                    sentThinkingControl = true
                    if fastLevel != .none {
                        maxOutputTokens = 1600
                    }
                } else if lowerGoogleModel.contains("2.5") || lowerGoogleModel.contains("thinking") {
                    let fastLevel = thinkingProfile.supportsThinkingControl
                        ? thinkingProfile.clamped(.none)
                        : .none
                    let budget = AIModelThinkingCapabilities.geminiThinkingBudget(for: fastLevel, realtimeMode: true)
                    genConfig["thinkingConfig"] = [
                        "thinkingBudget": budget
                    ]
                    sentThinkingControl = true
                    if budget > 0 {
                        // Gemini 2.5 Pro 等模型最小思考预算为 1024，且思考 token 计入 maxOutputTokens，必须留足余量防 400 或空正文
                        maxOutputTokens = max(1600, budget + 600)
                    }
                }
            } else if AIModelThinkingCapabilities.isGemini3OrNewer(config.model)
                        || lowerGoogleModel.contains("2.5-pro")
                        || lowerGoogleModel.contains("thinking") {
                maxOutputTokens = 1600
            }
            genConfig["maxOutputTokens"] = maxOutputTokens

            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": sysPrompt]]],
                "contents": [
                    ["role": "user", "parts": parts]
                ],
                "generationConfig": genConfig
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return BuiltRequestMetadata(
                request: request,
                sentTemperature: allowTemperature,
                sentThinkingControl: sentThinkingControl,
                sentMaxCompletionTokens: false,
                sentImage: imageBase64 != nil
            )

        default:
            // OpenAI 兼容全家族：OpenAI / Kimi（含 k3.2-flash） / DeepSeek / 通义千问 / 智谱 / Mistral / Ollama
            let trimmedLowerBase = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let suffix: String = {
                if config.protocolKind == .ollama {
                    return trimmedLowerBase.hasSuffix("/v1") ? "/chat/completions" : "/v1/chat/completions"
                }
                return "/chat/completions"
            }()
            let endpoint = try resolveEndpoint(
                baseURL: config.baseURL,
                defaultBase: config.protocolKind.defaultBaseURL,
                suffix: suffix,
                overridePath: config.generationPath
            )
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = requestTimeout
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            applyAuth(config: config, to: &request)

            var messages: [[String: Any]] = [
                ["role": "system", "content": sysPrompt]
            ]
            let willAttachImage = (imageBase64 != nil && config.protocolKind != .deepseek)
            if let imageBase64, willAttachImage {
                messages.append([
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userText],
                        [
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(imageBase64)"]
                        ]
                    ]
                ])
            } else {
                messages.append(["role": "user", "content": userText])
            }

            var body: [String: Any] = [
                "model": config.model,
                "stream": false,
                "messages": messages
            ]
            // 严格遵守 Kimi（k3.2-flash / kimi-k2.5 / kimi-for-coding）与 OpenAI 推理系列温度兼容策略
            let willSendTemp = allowTemperature && !StreamingVoiceFallbackTransport.requiresOmittedTemperature(baseURL: config.baseURL, model: config.model)
            if willSendTemp {
                body["temperature"] = 0.1
            }

            // 关闭长思考或压至最低可用档位以保证 ~0.5–1.5s 极速返回；
            // 若模型仍处于思考开启态（如 k3.2-flash reasoning_effort="low"、deepseek-reasoner、o1/o3/o4/gpt-5），
            // 因思考 token 计入输出上限，须将 token 上限提升至 >= 1600 防止思考吃光额度导致空正文！
            var sentThinkingControl = false
            var thinkingRemainsEnabled = false
            let lowerModel = config.model.lowercased()
            if allowThinkingControl {
                switch thinkingProfile.wireStrategy {
                case .deepseekThinking:
                    let isReasoner = lowerModel.contains("reasoner") || lowerModel.contains("-r")
                    if isReasoner {
                        body["reasoning_effort"] = "low"
                        thinkingRemainsEnabled = true
                    } else {
                        body["thinking"] = ["type": "disabled"]
                    }
                    sentThinkingControl = true
                case .alibabaThinking:
                    body["enable_thinking"] = false
                    sentThinkingControl = true
                case .kimiCodeReasoningEffort:
                    body["reasoning_effort"] = AIModelThinkingCapabilities.kimiCodeReasoningWireValue(for: .low)
                    sentThinkingControl = true
                    thinkingRemainsEnabled = true
                case .openAIReasoningEffort:
                    let fastLevel = thinkingProfile.clamped(.minimal)
                    body["reasoning_effort"] = AIModelThinkingCapabilities.openAIReasoningWireValue(for: fastLevel)
                    sentThinkingControl = true
                    thinkingRemainsEnabled = (fastLevel != .none)
                case .zhipuThinking:
                    body["thinking"] = ["type": "disabled"]
                    sentThinkingControl = true
                case .ollamaThink:
                    body["think"] = false
                    sentThinkingControl = true
                case .unsupported, .geminiThinkingLevel, .geminiThinkingBudget, .anthropicThinking, .mistralReasoning:
                    break
                }
            } else {
                // 即使剥离了思考控制参数，原生默认思考模型仍会消耗推理 token
                thinkingRemainsEnabled = thinkingProfile.supportsThinkingControl && !thinkingProfile.supportedLevels.contains(.none)
            }

            let tokenLimit = thinkingRemainsEnabled ? 1600 : 450
            let useMaxCompletion = useMaxCompletionTokensOverride ?? Self.usesMaxCompletionTokens(model: config.model)
            if useMaxCompletion {
                body["max_completion_tokens"] = tokenLimit
            } else {
                body["max_tokens"] = tokenLimit
            }

            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            return BuiltRequestMetadata(
                request: request,
                sentTemperature: willSendTemp,
                sentThinkingControl: sentThinkingControl,
                sentMaxCompletionTokens: useMaxCompletion,
                sentImage: willAttachImage
            )
        }
    }

    /// 并发发起视觉排版导演请求并施加软超时保护（默认 `3.8s`）：
    /// - 超时、网络故障、HTTP 错误或 Barge-In 取消时均平滑返回 `nil`，绝不抛出或阻塞主线程 1！
    public func requestDirective(
        config rawConfig: RealtimeSessionConfig,
        summary: SpatialLayoutSceneSummary,
        gridAnnotatedJPEGData: Data?,
        timeoutSeconds: TimeInterval = 3.8
    ) async -> SpatialLayoutDirective? {
        guard !Task.isCancelled else { return nil }
        let clampedTimeout = max(0.05, timeoutSeconds)
        let config = Self.resolveDirectorConfig(from: rawConfig)

        return await withTaskGroup(of: SpatialLayoutDirective?.self) { group in
            group.addTask { [weak self] in
                guard let self else { return nil }
                return await self.executeWithCompatRetries(
                    config: config,
                    summary: summary,
                    gridAnnotatedJPEGData: gridAnnotatedJPEGData,
                    requestTimeout: clampedTimeout + 1.0
                )
            }
            group.addTask {
                let ns = UInt64(clampedTimeout * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
                return nil
            }
            let firstResult = await group.next() ?? nil
            group.cancelAll()
            return firstResult
        }
    }

    private func executeWithCompatRetries(
        config: RealtimeSessionConfig,
        summary: SpatialLayoutSceneSummary,
        gridAnnotatedJPEGData: Data?,
        requestTimeout: TimeInterval
    ) async -> SpatialLayoutDirective? {
        var allowImage = stateLock.withLock { !sessionDisablesVision }
            && gridAnnotatedJPEGData?.isEmpty == false
            && config.protocolKind != .deepseek
        var allowThinking = stateLock.withLock { !sessionDisablesThinkingControl }
        var allowTemp = stateLock.withLock { !sessionDisablesTemperature }
        var maxCompletionOverride = stateLock.withLock { sessionUseMaxCompletionTokensOverride }
        var hasFlippedTokenKey = false

        for _ in 0..<6 {
            if Task.isCancelled { return nil }
            let built: BuiltRequestMetadata
            do {
                built = try Self.buildDirectorRequestWithMetadata(
                    config: config,
                    summary: summary,
                    gridAnnotatedJPEGData: gridAnnotatedJPEGData,
                    allowImage: allowImage,
                    allowThinkingControl: allowThinking,
                    allowTemperature: allowTemp,
                    useMaxCompletionTokensOverride: maxCompletionOverride,
                    requestTimeout: requestTimeout
                )
            } catch {
                return nil
            }

            do {
                let (data, response) = try await transport(built.request)
                if Task.isCancelled { return nil }
                let rawBody = String(data: data, encoding: .utf8) ?? ""
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    if [400, 415, 422].contains(http.statusCode) {
                        let lower = rawBody.lowercased()
                        let isExplicitVisionError = lower.contains("image")
                            || lower.contains("vision")
                            || lower.contains("multimodal")
                            || lower.contains("image_url")
                            || lower.contains("inline_data")
                            || lower.contains("inlinedata")
                            || lower.contains("media_type")

                        // 优先剥离可选推理/采样/上限参数，绝不因参数 400 误把视觉能力永久关掉！
                        if built.sentTemperature && lower.contains("temperature") {
                            stateLock.withLock { self.sessionDisablesTemperature = true }
                            allowTemp = false
                            continue
                        }
                        if config.protocolKind != .google && config.protocolKind != .anthropic,
                           !hasFlippedTokenKey,
                           (lower.contains("max_tokens") || lower.contains("max_completion_tokens")) {
                            let nextUseMaxCompletion = !built.sentMaxCompletionTokens
                            stateLock.withLock { self.sessionUseMaxCompletionTokensOverride = nextUseMaxCompletion }
                            maxCompletionOverride = nextUseMaxCompletion
                            hasFlippedTokenKey = true
                            continue
                        }
                        if built.sentThinkingControl && (
                            lower.contains("thinking")
                            || lower.contains("reasoning")
                            || lower.contains("budget")
                            || lower.contains("effort")
                            || lower.contains("unknown field")
                            || lower.contains("extra_forbidden")
                            || !built.sentImage
                        ) {
                            stateLock.withLock { self.sessionDisablesThinkingControl = true }
                            allowThinking = false
                            continue
                        }
                        if isExplicitVisionError && built.sentImage {
                            stateLock.withLock { self.sessionDisablesVision = true }
                            allowImage = false
                            continue
                        }
                        // 未明确命中关键词时，先剥离已发出的可选参数（thinking -> temperature），最后才考虑降级关视觉
                        if built.sentThinkingControl {
                            stateLock.withLock { self.sessionDisablesThinkingControl = true }
                            allowThinking = false
                            continue
                        }
                        if built.sentTemperature {
                            stateLock.withLock { self.sessionDisablesTemperature = true }
                            allowTemp = false
                            continue
                        }
                        if built.sentImage {
                            stateLock.withLock { self.sessionDisablesVision = true }
                            allowImage = false
                            continue
                        }
                    }
                    return nil
                }

                let text = StreamingVoiceFallbackTransport.extractNonStreamingText(
                    from: rawBody,
                    protocolKind: config.protocolKind
                ) ?? rawBody
                return SpatialLayoutDirective.parse(fromRawText: text)
            } catch {
                return nil
            }
        }
        return nil
    }

    private static func resolveGoogleGenerateEndpoint(
        baseURL: String,
        model: String,
        overridePath: String? = nil
    ) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = base.isEmpty ? AIProtocolKind.google.defaultBaseURL : base
        var trimmed = resolvedBase
        while trimmed.hasSuffix("/") { trimmed.removeLast() }

        // 已含完整 :generateContent 端点时直接复用，绝不重复拼接
        if trimmed.lowercased().contains(":generatecontent") {
            guard let endpoint = URL(string: trimmed) else {
                throw AIVisionClientError.invalidBaseURL(resolvedBase)
            }
            return endpoint
        }
        if let override = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            if override.lowercased().hasPrefix("http://") || override.lowercased().hasPrefix("https://") {
                guard let url = URL(string: override) else {
                    throw AIVisionClientError.invalidBaseURL(override)
                }
                return url
            }
            let normalized = override.hasPrefix("/") ? override : "/\(override)"
            let finalStr = trimmed.lowercased().hasSuffix(normalized.lowercased()) ? trimmed : (trimmed + normalized)
            guard let endpoint = URL(string: finalStr) else {
                throw AIVisionClientError.invalidBaseURL(resolvedBase)
            }
            return endpoint
        }
        if let comps = URLComponents(string: trimmed), comps.path.isEmpty || comps.path == "/" {
            trimmed += "/v1beta"
        }
        let modelSegment = model.hasPrefix("models/") ? model : "models/\(model)"
        guard let endpoint = URL(string: "\(trimmed)/\(modelSegment):generateContent") else {
            throw AIVisionClientError.invalidBaseURL(resolvedBase)
        }
        return endpoint
    }

    private static func resolveEndpoint(
        baseURL: String,
        defaultBase: String,
        suffix: String,
        overridePath: String?
    ) throws -> URL {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = defaultBase }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if let override = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            let normalized = override.hasPrefix("/") ? override : "/\(override)"
            guard let url = URL(string: trimmed + normalized) else {
                throw AIVisionClientError.invalidBaseURL(trimmed)
            }
            return url
        }
        if trimmed.lowercased().hasSuffix(suffix.lowercased()) {
            guard let url = URL(string: trimmed) else {
                throw AIVisionClientError.invalidBaseURL(trimmed)
            }
            return url
        }
        guard let url = URL(string: trimmed + suffix) else {
            throw AIVisionClientError.invalidBaseURL(trimmed)
        }
        return url
    }

    private static func applyAuth(config: RealtimeSessionConfig, to request: inout URLRequest) {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        switch config.authMode {
        case .none:
            break
        case .azure:
            request.setValue(key, forHTTPHeaderField: "api-key")
        case .raw:
            request.setValue(key, forHTTPHeaderField: "Authorization")
        case .bearer:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .auto:
            switch config.protocolKind {
            case .anthropic:
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .google:
                request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            default:
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
    }
}

// MARK: - 双 AI 单轮统一便签绑定与落笔路由器（彻底根治「建了空便签、字却写到别处」与重复便签）

/// 新建便签执行规格（已合并视觉排版导演 AI 的位置/尺寸/样式/笔刷决策与内容 AI 的文字内容）。
public struct StickyNoteTurnCreationSpec: Equatable, Sendable {
    public var preferredViewportRect: CGRect?
    public var anchor: RealtimeNormPoint?
    public var explicitSize: CGSize?
    public var title: String?
    public var style: RealtimeStickyNoteStyle
    public var text: String?
    public var colorHex: String?
    public var fontSizePt: CGFloat
    public var lineWidth: Double?
    public var penTool: RealtimeInkTool
    public var nearLandmarkID: String?

    public init(
        preferredViewportRect: CGRect? = nil,
        anchor: RealtimeNormPoint? = nil,
        explicitSize: CGSize? = nil,
        title: String? = nil,
        style: RealtimeStickyNoteStyle = .warmButter,
        text: String? = nil,
        colorHex: String? = nil,
        fontSizePt: CGFloat = 21.0,
        lineWidth: Double? = nil,
        penTool: RealtimeInkTool = .pen,
        nearLandmarkID: String? = nil
    ) {
        self.preferredViewportRect = preferredViewportRect
        self.anchor = anchor
        self.explicitSize = explicitSize
        self.title = title
        self.style = style
        self.text = text
        self.colorHex = colorHex
        self.fontSizePt = fontSizePt
        self.lineWidth = lineWidth
        self.penTool = penTool
        self.nearLandmarkID = nearLandmarkID
    }
}

/// 单条工具动作经双 AI 路由器判定后的精确落位去向。
public enum RealtimeDualAIActionRoute: Equatable, Sendable {
    /// 新建本轮唯一便签（可带初始手写文字，或空便签供紧随其后的 `write_ink` 自动写入），创建后须立刻调用 `bindActiveTurnStickyNote(id:)`。
    case createStickyNote(StickyNoteTurnCreationSpec)
    /// 新建本轮唯一便签并直接把简图画入其内部局部画布，创建后须立刻调用 `bindActiveTurnStickyNote(id:)`。
    case createStickyNoteWithDiagram(StickyNoteTurnCreationSpec, diagramAction: RealtimeCanvasAction, typography: SpatialLayoutDirective.Typography?)
    /// 将文本/公式手写直接追加至指定便签内部 `.localBody`（绝不泄漏至主页面画布）。
    case appendTextToStickyNote(
        targetID: String,
        text: String,
        colorHex: String?,
        fontSizePt: CGFloat,
        lineWidth: Double?,
        penTool: RealtimeInkTool
    )
    /// 将简图/坐标系直接绘制至指定便签内部 `.localBody`（自动撑高零裁切）。
    case appendDiagramToStickyNote(
        targetID: String,
        diagramAction: RealtimeCanvasAction,
        typography: SpatialLayoutDirective.Typography?
    )
    /// 揭开或盖回便签。
    case stickyNoteControl(op: StickyNoteActionCommand.Operation, targetID: String?)
    /// 同轮已创建并绑定便签，吞掉重复的空 `sticky_note(create)` 杜绝重复便签。
    case reuseBoundStickyNoteNoOp(targetID: String)
    /// 落笔到主画布（携带生效的 `SpatialLayoutDirective?` 交给 `RealtimeTurnLayoutCoordinator` / `StrokeSynthesizer` 忠实执行）。
    case drawOnMainCanvas(RealtimeCanvasAction, directive: SpatialLayoutDirective?)
    /// 非落笔类动作原样透传（`erase_ink` / `toolbox_action` / `ui_action` / `courseware_live_action`）。
    case passthrough(RealtimeCanvasAction)
}

/// 管理单轮「内容 AI + 视觉排版导演 AI」统一便签会话绑定（`activeTurnStickyNoteID`）与空间决策路由：
/// 1. 若导演 AI 或内容 AI 在本轮创建/指定了便签，立即绑定唯一的 `activeTurnStickyNoteID`，绝不重复建便签；
/// 2. 本轮所有普通 `write_ink` 只要存在 `activeTurnStickyNoteID`（且非明确的页面已有公式圈画），100% 路由写入该便签内部 `.localBody`；
/// 3. 完整忠实应用导演 AI 指定的字号、笔粗、笔刷、墨色、便签位置尺寸纸色以及便签内外简图分流。
public struct RealtimeDualAITurnRouter: Sendable {
    public private(set) var activeTurnStickyNoteID: String?
    public private(set) var activeDirective: SpatialLayoutDirective?

    public init() {}

    public mutating func beginTurn() {
        activeTurnStickyNoteID = nil
        activeDirective = nil
    }

    public mutating func resetAll() {
        activeTurnStickyNoteID = nil
        activeDirective = nil
    }

    public mutating func applyLayoutDirective(_ directive: SpatialLayoutDirective?) {
        activeDirective = directive
    }

    public mutating func bindActiveTurnStickyNote(id: String?) {
        let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            activeTurnStickyNoteID = trimmed
        }
    }

    /// 解析目标便签 ID（支持 UUID、UUID 前缀、`"S1"`/`"S2"` 标号、标题子串与 `"latest"`）。
    public static func resolveStickyNoteID(
        requested: String?,
        in existingNotes: [RealtimeActiveStickyNoteSummary]
    ) -> String? {
        guard !existingNotes.isEmpty else { return nil }
        guard let raw = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return existingNotes.last?.id
        }
        let lower = raw.lowercased()
        if lower == "latest" || lower == "last" || lower == "current" {
            return existingNotes.last?.id
        }
        // 支持导演 AI 按画面标号 "S1" / "S2" 指定已有便签
        if lower.hasPrefix("s"), let idx = Int(lower.dropFirst()), idx >= 1, idx <= existingNotes.count {
            return existingNotes[idx - 1].id
        }
        if let exact = existingNotes.first(where: { $0.id.lowercased() == lower }) {
            return exact.id
        }
        if let prefix = existingNotes.first(where: { $0.id.lowercased().hasPrefix(lower) }) {
            return prefix.id
        }
        if let titleHit = existingNotes.first(where: { $0.title.lowercased().contains(lower) }) {
            return titleHit.id
        }
        return existingNotes.last?.id
    }

    public mutating func routeAction(
        _ action: RealtimeCanvasAction,
        existingNotes: [RealtimeActiveStickyNoteSummary],
        viewportBounds: CGRect,
        defaultColorHex: String = "#1E4FB8"
    ) -> RealtimeDualAIActionRoute {
        if action.requestsExactPlacement {
            return .drawOnMainCanvas(action, directive: nil)
        }
        let directive = activeDirective
        let typo = directive?.typography

        switch action {
        case .eraseInk, .toolboxAction, .uiAction, .coursewareLiveAction,
             .aiItemAction, .lassoAction, .projectionAction, .entityAction, .pipelineControl, .teachingAction:
            return .passthrough(action)

        case .stickyNote(let cmd):
            switch cmd.op {
            case .delete, .deleteAll, .move, .resize, .updateTitle, .restyle, .list:
                return .passthrough(.stickyNote(cmd))

            case .peel, .unpeel:
                let resolvedID = cmd.stickyNoteID.flatMap { Self.resolveStickyNoteID(requested: $0, in: existingNotes) }
                    ?? activeTurnStickyNoteID
                    ?? existingNotes.last?.id
                return .stickyNoteControl(op: cmd.op, targetID: resolvedID)

            case .create:
                // 防止同轮重复建便签：只要本轮已绑定了唯一便签，立刻合并为向该便签续写或复用！
                if let boundID = activeTurnStickyNoteID {
                    if let body = cmd.text, !body.isEmpty {
                        return .appendTextToStickyNote(
                            targetID: boundID,
                            text: body,
                            colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                            fontSizePt: typo?.clampedFontSize ?? CGFloat(cmd.fontSizePt ?? 21.0),
                            lineWidth: typo?.clampedLineWidth.map(Double.init),
                            penTool: typo?.penTool ?? .pen
                        )
                    }
                    return .reuseBoundStickyNoteNoOp(targetID: boundID)
                }

                // 若导演 AI 明确决定复用已有便签且页内确实存在，绑定该已有便签
                if directive?.placementMode == .existingStickyNote,
                   let targetID = Self.resolveStickyNoteID(requested: directive?.targetStickyNoteID ?? cmd.stickyNoteID, in: existingNotes) {
                    activeTurnStickyNoteID = targetID
                    if let body = cmd.text, !body.isEmpty {
                        return .appendTextToStickyNote(
                            targetID: targetID,
                            text: body,
                            colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                            fontSizePt: typo?.clampedFontSize ?? CGFloat(cmd.fontSizePt ?? 21.0),
                            lineWidth: typo?.clampedLineWidth.map(Double.init),
                            penTool: typo?.penTool ?? .pen
                        )
                    }
                    return .reuseBoundStickyNoteNoOp(targetID: targetID)
                }

                // 新建本轮唯一便签：位置、尺寸、样式优先采用导演 AI 的 stickyNotePlan！
                let directorRect = directive?.stickyNoteRect(in: viewportBounds)
                let explicitSize: CGSize? = {
                    guard directorRect == nil, (cmd.width != nil || cmd.height != nil) else { return nil }
                    let w = cmd.width.map { CGFloat($0) * viewportBounds.width } ?? StickyNoteAnnotation.defaultSize.width
                    let h = cmd.height.map { CGFloat($0) * viewportBounds.height } ?? StickyNoteAnnotation.defaultSize.height
                    return CGSize(width: w, height: h)
                }()
                let spec = StickyNoteTurnCreationSpec(
                    preferredViewportRect: directorRect,
                    anchor: directorRect == nil ? cmd.anchor : nil,
                    explicitSize: explicitSize,
                    title: directive?.stickyNotePlan?.title ?? cmd.title,
                    style: directive?.stickyNotePlan?.style ?? cmd.style,
                    text: cmd.text,
                    colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                    fontSizePt: typo?.clampedFontSize ?? CGFloat(cmd.fontSizePt ?? 21.0),
                    lineWidth: typo?.clampedLineWidth.map(Double.init),
                    penTool: typo?.penTool ?? .pen,
                    nearLandmarkID: cmd.nearLandmarkID
                )
                return .createStickyNote(spec)

            case .append:
                let resolvedTarget = Self.resolveStickyNoteID(
                    requested: cmd.stickyNoteID ?? activeTurnStickyNoteID ?? directive?.targetStickyNoteID,
                    in: existingNotes
                ) ?? activeTurnStickyNoteID
                if let targetID = resolvedTarget {
                    activeTurnStickyNoteID = targetID
                    if let body = cmd.text, !body.isEmpty {
                        return .appendTextToStickyNote(
                            targetID: targetID,
                            text: body,
                            colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                            fontSizePt: typo?.clampedFontSize ?? CGFloat(cmd.fontSizePt ?? 21.0),
                            lineWidth: typo?.clampedLineWidth.map(Double.init),
                            penTool: typo?.penTool ?? .pen
                        )
                    }
                    return .reuseBoundStickyNoteNoOp(targetID: targetID)
                }
                // 页内暂无便签时平滑升格为新建便签
                let spec = StickyNoteTurnCreationSpec(
                    preferredViewportRect: directive?.stickyNoteRect(in: viewportBounds),
                    anchor: cmd.anchor,
                    title: directive?.stickyNotePlan?.title ?? cmd.title,
                    style: directive?.stickyNotePlan?.style ?? cmd.style,
                    text: cmd.text,
                    colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                    fontSizePt: typo?.clampedFontSize ?? CGFloat(cmd.fontSizePt ?? 21.0),
                    lineWidth: typo?.clampedLineWidth.map(Double.init),
                    penTool: typo?.penTool ?? .pen,
                    nearLandmarkID: cmd.nearLandmarkID
                )
                return .createStickyNote(spec)
            }

        case .writeInk(let cmd):
            // 明确针对页面已有公式/文字的原位标注（如打勾/旁注）走主画布，不拦截进便签
            let isExplicitPageFormulaAnnotation = cmd.annotateExisting || cmd.targetLandmarkID != nil
            if !isExplicitPageFormulaAnnotation {
                // 1) 只要本轮已绑定了唯一便签（无论是导演 AI 还是内容 AI 创建/指定的），100% 写入该便签内部！
                if let boundID = activeTurnStickyNoteID {
                    return .appendTextToStickyNote(
                        targetID: boundID,
                        text: cmd.text,
                        colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                        fontSizePt: typo?.clampedFontSize ?? CGFloat(min(cmd.fontSizePt, 24.0)),
                        lineWidth: typo?.clampedLineWidth.map(Double.init) ?? cmd.lineWidth,
                        penTool: typo?.penTool ?? cmd.tool
                    )
                }

                // 2) 导演 AI 自主决定了用已有便签续写
                if directive?.placementMode == .existingStickyNote,
                   let targetID = Self.resolveStickyNoteID(requested: directive?.targetStickyNoteID, in: existingNotes) {
                    activeTurnStickyNoteID = targetID
                    return .appendTextToStickyNote(
                        targetID: targetID,
                        text: cmd.text,
                        colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                        fontSizePt: typo?.clampedFontSize ?? CGFloat(min(cmd.fontSizePt, 24.0)),
                        lineWidth: typo?.clampedLineWidth.map(Double.init) ?? cmd.lineWidth,
                        penTool: typo?.penTool ?? cmd.tool
                    )
                }

                // 3) 导演 AI 自主决定了新建便签（即便内容 AI 只发了普通 write_ink！）
                if directive?.placementMode == .stickyNote || directive?.shouldCreateStickyNote == true
                    || (directive?.placementMode == .existingStickyNote && existingNotes.isEmpty) {
                    let spec = StickyNoteTurnCreationSpec(
                        preferredViewportRect: directive?.stickyNoteRect(in: viewportBounds),
                        title: directive?.stickyNotePlan?.title,
                        style: directive?.stickyNotePlan?.style ?? .warmButter,
                        text: cmd.text,
                        colorHex: typo?.colorHex ?? cmd.colorHex ?? defaultColorHex,
                        fontSizePt: typo?.clampedFontSize ?? CGFloat(min(cmd.fontSizePt, 24.0)),
                        lineWidth: typo?.clampedLineWidth.map(Double.init) ?? cmd.lineWidth,
                        penTool: typo?.penTool ?? cmd.tool,
                        nearLandmarkID: cmd.nearLandmarkID
                    )
                    return .createStickyNote(spec)
                }
            }
            return .drawOnMainCanvas(action, directive: directive)

        case .drawAxesPlot, .drawShape, .drawPolyline:
            let isExplicitPageOverlay: Bool = {
                switch action {
                case .drawShape(let c):
                    return c.annotateExisting || c.targetLandmarkID != nil || c.targetText != nil
                case .drawPolyline(let c):
                    return c.annotateExisting || c.targetLandmarkID != nil || c.targetText != nil || c.tool == .highlighter
                default:
                    return false
                }
            }()
            guard !isExplicitPageOverlay else {
                return .drawOnMainCanvas(action, directive: directive)
            }

            let isStickySessionActive = (activeTurnStickyNoteID != nil) || (directive?.wantsStickyNoteSession == true)
            if isStickySessionActive {
                // 查找当前绑定或目标便签的真实视口外框（兼容新建 stickyNotePlan 与已有 existingStickyNote）
                let activeStickyViewportRect: CGRect? = {
                    if let planRect = directive?.stickyNoteRect(in: viewportBounds) {
                        return planRect
                    }
                    let candidateID = activeTurnStickyNoteID ?? directive?.targetStickyNoteID
                    if let resolvedID = Self.resolveStickyNoteID(requested: candidateID, in: existingNotes),
                       let note = existingNotes.first(where: { $0.id == resolvedID }) {
                        return note.bounds.toRect(in: viewportBounds)
                    }
                    return nil
                }()

                // 仅当导演 AI 未要求把图画进便签（drawDiagramInStickyNote != true），
                // 且明确给出了位于便签之外的独立 plot_region_1000 时，才把图画在便签旁的主画布空白处；
                // 其余所有情况（含 draw_diagram_in_sticky_note=true、plot_region_1000=null、plot_region_1000 落在便签内、
                // 或导演 AI 超时返回 nil 但本轮已绑定 activeTurnStickyNoteID）一律工整画进同一张便签内！
                let hasExplicitSeparatePlotRegion: Bool = {
                    if directive?.drawDiagramInStickyNote == true {
                        return false
                    }
                    guard let plotRect = directive?.plotRegion(in: viewportBounds) else {
                        return false
                    }
                    if let stickyRect = activeStickyViewportRect {
                        let inter = plotRect.intersection(stickyRect)
                        let overlap = (inter.isNull || inter.isEmpty)
                            ? 0
                            : (inter.width * inter.height) / max(plotRect.width * plotRect.height, 1)
                        return overlap < 0.45
                    }
                    return directive?.drawDiagramInStickyNote == false
                }()

                if hasExplicitSeparatePlotRegion {
                    var plotDirective = directive
                    plotDirective?.placementMode = .blankCanvas
                    return .drawOnMainCanvas(action, directive: plotDirective)
                }

                if let boundID = activeTurnStickyNoteID {
                    return .appendDiagramToStickyNote(targetID: boundID, diagramAction: action, typography: typo)
                }
                if directive?.placementMode == .existingStickyNote,
                   let targetID = Self.resolveStickyNoteID(requested: directive?.targetStickyNoteID, in: existingNotes) {
                    activeTurnStickyNoteID = targetID
                    return .appendDiagramToStickyNote(targetID: targetID, diagramAction: action, typography: typo)
                }
                let spec = StickyNoteTurnCreationSpec(
                    preferredViewportRect: directive?.stickyNoteRect(in: viewportBounds),
                    title: directive?.stickyNotePlan?.title,
                    style: directive?.stickyNotePlan?.style ?? .warmButter,
                    text: nil,
                    colorHex: typo?.colorHex ?? defaultColorHex,
                    fontSizePt: typo?.clampedFontSize ?? 21.0,
                    lineWidth: typo?.clampedLineWidth.map(Double.init),
                    penTool: typo?.penTool ?? .pen
                )
                return .createStickyNoteWithDiagram(spec, diagramAction: action, typography: typo)
            }

            return .drawOnMainCanvas(action, directive: directive)
        }
    }
}
