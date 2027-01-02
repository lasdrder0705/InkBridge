import CoreGraphics
import Foundation
import InkBridgeAuthoring
import InkBridgeKit
import PencilKit
import UIKit
import Vision
import WebKit

// MARK: - 双向统一上下文结构化模型（纸张/白板 & HTML 课件共用）

/// 归一化矩形坐标（左上原点，`0...1`，保留 3 位小数，显著压缩提示词体积）。
struct UnifiedNormRect: Codable, Hashable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = Self.round3(x)
        self.y = Self.round3(y)
        self.width = Self.round3(max(0, width))
        self.height = Self.round3(max(0, height))
    }

    init(rect: CGRect, in reference: CGRect) {
        let rw = max(reference.width, 1)
        let rh = max(reference.height, 1)
        self.init(
            x: Double((rect.minX - reference.minX) / rw),
            y: Double((rect.minY - reference.minY) / rh),
            width: Double(rect.width / rw),
            height: Double(rect.height / rh)
        )
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    var center: UnifiedNormPoint {
        UnifiedNormPoint(x: x + width * 0.5, y: y + height * 0.5)
    }

    private static func round3(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (value * 1000).rounded() / 1000
    }
}

struct UnifiedNormPoint: Codable, Hashable, Sendable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = Self.round3(x)
        self.y = Self.round3(y)
    }

    init(point: CGPoint, in reference: CGRect) {
        let rw = max(reference.width, 1)
        let rh = max(reference.height, 1)
        self.init(
            x: Double((point.x - reference.minX) / rw),
            y: Double((point.y - reference.minY) / rh)
        )
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    private static func round3(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return (value * 1000).rounded() / 1000
    }
}

/// 阅读序手写 OCR 文本块或页面内文本框条目。
struct UnifiedOCRTextBlock: Codable, Hashable, Sendable {
    let id: String
    let text: String
    let bounds: UnifiedNormRect
    let source: String
}

/// 从 `PKStroke` 解析出的几何标记（矩形/圆/椭圆/箭头/直线/折线/高亮）与框内文字归属。
struct UnifiedInkShapeMark: Codable, Hashable, Sendable {
    let id: String
    let markIndex: Int
    let kind: String
    let color: String
    let bounds: UnifiedNormRect
    let tail: UnifiedNormPoint?
    let tip: UnifiedNormPoint?
    let points: [UnifiedNormPoint]?
    var containedTextIds: [String]
}

/// 由箭头（起终点）推导出的框间/文字间语义连线关系。
struct UnifiedArrowLink: Codable, Hashable, Sendable {
    let arrowId: String
    let color: String
    let fromShapeId: String?
    let toShapeId: String?
    let fromTextIds: [String]
    let toTextIds: [String]
}

/// 笔记页上已贴入图片素材摘要（携带 `itemID` 供 `importNoteImage` 无损导入）。
struct UnifiedNoteImageItem: Codable, Hashable, Sendable {
    let itemID: String
    let fileName: String?
    let bounds: UnifiedNormRect
}

/// 统一笔记上下文快照（纸张/白板/HTML 课件均输出同一结构，双向服务识别 AI 与开发 AI）。
struct UnifiedNoteContext: Sendable {
    var kind: String
    var noteTitle: String
    var pageIndex: Int
    var pageCount: Int
    var sceneKey: String?
    var sceneTitle: String?
    var isBoard: Bool
    var strokeCount: Int
    var ocrTexts: [UnifiedOCRTextBlock]
    var shapes: [UnifiedInkShapeMark]
    var arrowLinks: [UnifiedArrowLink]
    var images: [UnifiedNoteImageItem]
    var tapesCount: Int
    var pinnedCards: [String]
    /// 来自 `window.__inkBridgeExtractContext(captureRect, inkMarks)` 的紧凑 JSON 字符串（已按 <= 6000 字符预算裁剪）。
    var htmlContextJSON: String?

    /// 序列化为紧凑且受总字符预算保护的 JSON 字符串（可安全直接喂给识别 AI 或开发 AI）。
    func toCompactJSONString(maxChars: Int = 9000) -> String {
        var root: [String: Any] = [
            "kind": kind,
            "noteTitle": noteTitle,
            "pageIndex": pageIndex,
            "pageCount": pageCount,
            "isBoard": isBoard,
            "strokeCount": strokeCount
        ]
        if let sceneKey, !sceneKey.isEmpty { root["sceneKey"] = sceneKey }
        if let sceneTitle, !sceneTitle.isEmpty { root["sceneTitle"] = sceneTitle }
        if tapesCount > 0 { root["tapesCount"] = tapesCount }
        if !pinnedCards.isEmpty { root["pinnedCards"] = Array(pinnedCards.prefix(10)) }

        if !ocrTexts.isEmpty {
            root["ocrTexts"] = ocrTexts.prefix(48).map { block -> [String: Any] in
                [
                    "id": block.id,
                    "source": block.source,
                    "text": block.text,
                    "bounds": [
                        "x": block.bounds.x,
                        "y": block.bounds.y,
                        "w": block.bounds.width,
                        "h": block.bounds.height
                    ]
                ]
            }
        }
        if !shapes.isEmpty {
            root["shapes"] = shapes.prefix(36).map { shape -> [String: Any] in
                var dict: [String: Any] = [
                    "id": shape.id,
                    "markIndex": shape.markIndex,
                    "kind": shape.kind,
                    "color": shape.color,
                    "bounds": [
                        "x": shape.bounds.x,
                        "y": shape.bounds.y,
                        "w": shape.bounds.width,
                        "h": shape.bounds.height
                    ]
                ]
                if let tail = shape.tail { dict["tail"] = ["x": tail.x, "y": tail.y] }
                if let tip = shape.tip { dict["tip"] = ["x": tip.x, "y": tip.y] }
                if !shape.containedTextIds.isEmpty { dict["containedTextIds"] = shape.containedTextIds }
                return dict
            }
        }
        if !arrowLinks.isEmpty {
            root["arrowLinks"] = arrowLinks.prefix(24).map { link -> [String: Any] in
                var dict: [String: Any] = [
                    "arrowId": link.arrowId,
                    "color": link.color
                ]
                if let from = link.fromShapeId { dict["fromShapeId"] = from }
                if let to = link.toShapeId { dict["toShapeId"] = to }
                if !link.fromTextIds.isEmpty { dict["fromTextIds"] = link.fromTextIds }
                if !link.toTextIds.isEmpty { dict["toTextIds"] = link.toTextIds }
                return dict
            }
        }
        if !images.isEmpty {
            root["images"] = images.prefix(16).map { img -> [String: Any] in
                var dict: [String: Any] = [
                    "itemID": img.itemID,
                    "bounds": [
                        "x": img.bounds.x,
                        "y": img.bounds.y,
                        "w": img.bounds.width,
                        "h": img.bounds.height
                    ]
                ]
                if let fileName = img.fileName { dict["fileName"] = fileName }
                return dict
            }
        }
        if let htmlContextJSON,
           let data = htmlContextJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data),
           JSONSerialization.isValidJSONObject(parsed) {
            root["htmlContext"] = parsed
        }

        func encode(_ dict: [String: Any]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }

        var encoded = encode(root)
        if encoded.count <= maxChars { return encoded }

        // 按优先级逐级压缩，确保始终输出合法 JSON
        if var texts = root["ocrTexts"] as? [[String: Any]], texts.count > 20 {
            texts = Array(texts.prefix(20))
            root["ocrTexts"] = texts
            encoded = encode(root)
            if encoded.count <= maxChars { return encoded }
        }
        if var shapesList = root["shapes"] as? [[String: Any]], shapesList.count > 16 {
            shapesList = Array(shapesList.prefix(16))
            root["shapes"] = shapesList
            encoded = encode(root)
            if encoded.count <= maxChars { return encoded }
        }
        if var htmlObj = root["htmlContext"] as? [String: Any],
           var outline = htmlObj["visibleOutline"] as? [String: Any] {
            outline["summary"] = ""
            htmlObj["visibleOutline"] = outline
            root["htmlContext"] = htmlObj
            encoded = encode(root)
            if encoded.count <= maxChars { return encoded }
        }
        if encoded.count > maxChars {
            root.removeValue(forKey: "pinnedCards")
            root.removeValue(forKey: "images")
            encoded = encode(root)
        }
        return encoded
    }
}

// MARK: - 按 NotebookFind.fingerprint 缓存的纯笔迹异步 Vision OCR 引擎

actor UnifiedNoteOCRCache {
    static let shared = UnifiedNoteOCRCache()

    private var cache: [String: [UnifiedOCRTextBlock]] = [:]
    private var order: [String] = []
    private let capacity = 64

    func cached(forKey cacheKey: String) -> [UnifiedOCRTextBlock]? {
        cache[cacheKey]
    }

    func recognizeAndCache(image: UIImage, forKey cacheKey: String) async -> [UnifiedOCRTextBlock] {
        if let hit = cache[cacheKey] {
            return hit
        }
        guard let lines = await NotebookFind.readInBackground(image) else {
            return []
        }

        var rawBlocks: [(text: String, rect: CGRect)] = []
        rawBlocks.reserveCapacity(lines.count)
        for line in lines {
            let trimmed = line.text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let box: CGRect
            if let rangeBox = try? line.text.boundingBox(for: line.text.string.startIndex..<line.text.string.endIndex)?.boundingBox {
                // Vision 坐标系原点在左下角 -> 翻转为左上原点归一化 [0...1]
                box = CGRect(
                    x: rangeBox.minX,
                    y: max(0, 1.0 - rangeBox.maxY),
                    width: rangeBox.width,
                    height: rangeBox.height
                )
            } else {
                box = CGRect(x: 0, y: 0, width: 1, height: 0.05)
            }
            rawBlocks.append((trimmed, box))
        }

        let ordered = NotebookFind.inReadingOrder(rawBlocks, by: \.rect)
        let blocks = ordered.enumerated().map { idx, item in
            UnifiedOCRTextBlock(
                id: "hw\(idx)",
                text: item.text,
                bounds: UnifiedNormRect(
                    x: Double(item.rect.minX),
                    y: Double(item.rect.minY),
                    width: Double(item.rect.width),
                    height: Double(item.rect.height)
                ),
                source: "handwriting"
            )
        }

        store(blocks, forKey: cacheKey)
        return blocks
    }

    private func store(_ blocks: [UnifiedOCRTextBlock], forKey key: String) {
        if cache[key] == nil {
            order.append(key)
        }
        cache[key] = blocks
        while order.count > capacity {
            let evicted = order.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }
}

// MARK: - UnifiedNoteContextExtractor（几何图形识别 + 框内文字归属 + 箭头拓扑 + 纯笔迹 OCR + HTML DOM 对齐）

/// 单条笔迹几何在内容坐标系中的原始包围盒与箭头端点（用于 HTML DOM 空间对齐）。
struct UnifiedRawInkMark: Sendable {
    let markIndex: Int
    let kind: String
    let color: String
    let contentRect: CGRect
    let contentTail: CGPoint?
    let contentTip: CGPoint?
}

/// 几何提取综合结果（规避匿名三元组在 Swift 6 三目表达式下的类型推导问题）。
struct UnifiedShapeExtractionResult: Sendable {
    let shapes: [UnifiedInkShapeMark]
    let arrowLinks: [UnifiedArrowLink]
    let rawMarks: [UnifiedRawInkMark]

    static let empty = UnifiedShapeExtractionResult(shapes: [], arrowLinks: [], rawMarks: [])
}

enum UnifiedNoteContextExtractor {

    /// 提取给定笔迹集合中的几何图形、高亮条、框内文字归属 (`containedTextIds`) 与框间箭头连线 (`arrowLinks`)。
    static func extractShapesAndLinks(
        from drawing: PKDrawing,
        in referenceRect: CGRect,
        textBlocks: [UnifiedOCRTextBlock]
    ) -> UnifiedShapeExtractionResult {
        guard !drawing.strokes.isEmpty, referenceRect.width > 1, referenceRect.height > 1 else {
            return .empty
        }

        var shapes: [UnifiedInkShapeMark] = []
        var rawMarks: [UnifiedRawInkMark] = []

        for stroke in drawing.strokes {
            let strokeBounds = stroke.renderBounds
            guard !strokeBounds.isNull, !strokeBounds.isEmpty, strokeBounds.intersects(referenceRect) else {
                continue
            }
            let points = stroke.path.map { $0.location.applying(stroke.transform) }
            guard points.count >= 2 else { continue }

            let colorHex = hexColor(of: stroke.ink.color)
            let markIdx = shapes.count

            // 1. 荧光笔高亮条直接记为 highlight
            if stroke.ink.inkType == .marker {
                let normRect = UnifiedNormRect(rect: strokeBounds, in: referenceRect)
                shapes.append(UnifiedInkShapeMark(
                    id: "s\(markIdx)",
                    markIndex: markIdx,
                    kind: "highlight",
                    color: colorHex,
                    bounds: normRect,
                    tail: UnifiedNormPoint(point: points.first ?? strokeBounds.origin, in: referenceRect),
                    tip: UnifiedNormPoint(point: points.last ?? CGPoint(x: strokeBounds.maxX, y: strokeBounds.maxY), in: referenceRect),
                    points: nil,
                    containedTextIds: []
                ))
                rawMarks.append(UnifiedRawInkMark(
                    markIndex: markIdx,
                    kind: "highlight",
                    color: colorHex,
                    contentRect: strokeBounds,
                    contentTail: points.first,
                    contentTip: points.last
                ))
                continue
            }

            // 2. 优先复用已规整几何图形 ShapeGeometry.shape(of:) 与自由手绘 ShapeRecognizer.recognize(_:)
            if let snapped = ShapeGeometry.shape(of: stroke) ?? ShapeRecognizer.recognize(points) {
                let shapeKind = classifyShapeKind(snapped)
                var tailPt: CGPoint?
                var tipPt: CGPoint?
                var normPoints: [UnifiedNormPoint]?

                switch snapped {
                case .line(let a, let b):
                    tailPt = a
                    tipPt = b
                case .arrow(let tail, let tip, _):
                    tailPt = tail
                    tipPt = tip
                case .polyline(let corners):
                    tailPt = corners.first
                    tipPt = corners.last
                    normPoints = corners.prefix(8).map { UnifiedNormPoint(point: $0, in: referenceRect) }
                case .polygon(let corners):
                    normPoints = corners.prefix(8).map { UnifiedNormPoint(point: $0, in: referenceRect) }
                case .ellipse:
                    break
                case .curve(let start, let mid, let end):
                    tailPt = start
                    tipPt = end
                    normPoints = [start, mid, end].map { UnifiedNormPoint(point: $0, in: referenceRect) }
                }

                let normBounds = UnifiedNormRect(rect: strokeBounds, in: referenceRect)
                shapes.append(UnifiedInkShapeMark(
                    id: "s\(markIdx)",
                    markIndex: markIdx,
                    kind: shapeKind,
                    color: colorHex,
                    bounds: normBounds,
                    tail: tailPt.map { UnifiedNormPoint(point: $0, in: referenceRect) },
                    tip: tipPt.map { UnifiedNormPoint(point: $0, in: referenceRect) },
                    points: normPoints,
                    containedTextIds: []
                ))
                rawMarks.append(UnifiedRawInkMark(
                    markIndex: markIdx,
                    kind: shapeKind,
                    color: colorHex,
                    contentRect: strokeBounds,
                    contentTail: tailPt,
                    contentTip: tipPt
                ))
                continue
            }

            // 3. 兜底检测手绘闭合圈选（如在网页公式或草图模块上随手画红圈）
            let diagonal = hypot(strokeBounds.width, strokeBounds.height)
            if diagonal >= 32, strokeBounds.width >= 20, strokeBounds.height >= 16,
               LoopRecognizer.outline(points) != nil {
                let normBounds = UnifiedNormRect(rect: strokeBounds, in: referenceRect)
                shapes.append(UnifiedInkShapeMark(
                    id: "s\(markIdx)",
                    markIndex: markIdx,
                    kind: "circle",
                    color: colorHex,
                    bounds: normBounds,
                    tail: nil,
                    tip: nil,
                    points: nil,
                    containedTextIds: []
                ))
                rawMarks.append(UnifiedRawInkMark(
                    markIndex: markIdx,
                    kind: "circle",
                    color: colorHex,
                    contentRect: strokeBounds,
                    contentTail: nil,
                    contentTip: nil
                ))
            }
        }

        // 计算框内文字归属（containedTextIds）
        let areaKinds: Set<String> = ["rectangle", "circle", "ellipse", "triangle", "quadrilateral", "polygon", "highlight"]
        for i in shapes.indices where areaKinds.contains(shapes[i].kind) {
            let expanded = shapes[i].bounds.cgRect.insetBy(dx: -0.015, dy: -0.015)
            var contained: [String] = []
            for block in textBlocks {
                let textRect = block.bounds.cgRect
                let centerInside = expanded.contains(block.bounds.center.cgPoint)
                let inter = expanded.intersection(textRect)
                let textArea = max(textRect.width * textRect.height, 1e-6)
                let overlapRatio = inter.isNull ? 0 : (inter.width * inter.height) / textArea
                if centerInside || overlapRatio >= 0.4 {
                    contained.append(block.id)
                }
            }
            shapes[i].containedTextIds = contained
        }

        // 计算箭头起终点关联的源/目标图形与文字（arrowLinks）
        var arrowLinks: [UnifiedArrowLink] = []
        let targetableShapes = shapes.filter { areaKinds.contains($0.kind) }

        for shape in shapes where shape.kind == "arrow" {
            guard let tail = shape.tail?.cgPoint, let tip = shape.tip?.cgPoint else { continue }
            let fromShape = nearestShape(to: tail, among: targetableShapes, excludingID: shape.id, maxDistance: 0.08)
            let toShape = nearestShape(to: tip, among: targetableShapes, excludingID: shape.id, maxDistance: 0.08)
            let fromTexts = fromShape?.containedTextIds.isEmpty == false
                ? (fromShape?.containedTextIds ?? [])
                : nearestTextIDs(to: tail, among: textBlocks, maxDistance: 0.07)
            let toTexts = toShape?.containedTextIds.isEmpty == false
                ? (toShape?.containedTextIds ?? [])
                : nearestTextIDs(to: tip, among: textBlocks, maxDistance: 0.07)

            if fromShape != nil || toShape != nil || !fromTexts.isEmpty || !toTexts.isEmpty {
                arrowLinks.append(UnifiedArrowLink(
                    arrowId: shape.id,
                    color: shape.color,
                    fromShapeId: fromShape?.id,
                    toShapeId: toShape?.id,
                    fromTextIds: fromTexts,
                    toTextIds: toTexts
                ))
            }
        }

        return UnifiedShapeExtractionResult(shapes: shapes, arrowLinks: arrowLinks, rawMarks: rawMarks)
    }

    private static func classifyShapeKind(_ shape: SnappedShape) -> String {
        switch ShapeGeometry.kind(of: shape) {
        case .line: return "line"
        case .arrow: return "arrow"
        case .polyline: return "polyline"
        case .triangle: return "triangle"
        case .rectangle: return "rectangle"
        case .quadrilateral: return "quadrilateral"
        case .polygon: return "polygon"
        case .circle: return "circle"
        case .ellipse:
            if case .ellipse(_, let radii, _) = shape {
                let maxR = max(radii.width, radii.height, 1)
                if abs(radii.width - radii.height) <= max(2.0, maxR * 0.16) {
                    return "circle"
                }
            }
            return "ellipse"
        case .curve:
            return "curve"
        }
    }

    private static func nearestShape(
        to point: CGPoint,
        among shapes: [UnifiedInkShapeMark],
        excludingID: String,
        maxDistance: CGFloat
    ) -> UnifiedInkShapeMark? {
        var best: UnifiedInkShapeMark?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for candidate in shapes where candidate.id != excludingID {
            let rect = candidate.bounds.cgRect
            let dist = pointToRectDistance(point, rect)
            guard dist <= maxDistance else { continue }
            // 命中内部时优先面积更小的具体框
            let areaBias = dist == 0 ? (rect.width * rect.height * 0.05) : 0
            let score = dist + areaBias
            if score < bestScore {
                bestScore = score
                best = candidate
            }
        }
        return best
    }

    private static func nearestTextIDs(
        to point: CGPoint,
        among blocks: [UnifiedOCRTextBlock],
        maxDistance: CGFloat
    ) -> [String] {
        blocks
            .map { ($0.id, pointToRectDistance(point, $0.bounds.cgRect)) }
            .filter { $0.1 <= maxDistance }
            .sorted { $0.1 < $1.1 }
            .prefix(2)
            .map(\.0)
    }

    private static func pointToRectDistance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx: CGFloat
        if point.x < rect.minX { dx = rect.minX - point.x }
        else if point.x > rect.maxX { dx = point.x - rect.maxX }
        else { dx = 0 }

        let dy: CGFloat
        if point.y < rect.minY { dy = rect.minY - point.y }
        else if point.y > rect.maxY { dy = point.y - rect.maxY }
        else { dy = 0 }

        return hypot(dx, dy)
    }

    static func hexColor(of color: UIColor) -> String {
        let rgb: (r: Double, g: Double, b: Double)
        if let srgb = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = color.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil),
           let comps = converted.components,
           converted.numberOfComponents >= 3 {
            rgb = (Double(comps[0]), Double(comps[1]), Double(comps[2]))
        } else {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                rgb = (Double(r), Double(g), Double(b))
            } else {
                var w: CGFloat = 0
                if color.getWhite(&w, alpha: &a) {
                    rgb = (Double(w), Double(w), Double(w))
                } else {
                    return "#14161A"
                }
            }
        }
        let ri = Int((min(max(rgb.r, 0), 1) * 255).rounded())
        let gi = Int((min(max(rgb.g, 0), 1) * 255).rounded())
        let bi = Int((min(max(rgb.b, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    /// 渲染纯笔迹白底图供 Vision OCR 识别（HTML 课件及无 `NotebookPage` 场景使用）。
    static func renderPureInkImage(
        drawing: PKDrawing,
        in contentRect: CGRect,
        maxWidth: CGFloat = 1400
    ) -> UIImage? {
        guard !drawing.strokes.isEmpty, contentRect.width > 2, contentRect.height > 2 else { return nil }
        let targetWidth = min(maxWidth, max(640, contentRect.width * 1.5))
        let scale = targetWidth / contentRect.width
        let targetSize = CGSize(
            width: targetWidth.rounded(),
            height: max(1, (contentRect.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let appearance = UITraitCollection(userInterfaceStyle: .light)
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            var img: UIImage?
            appearance.performAsCurrent {
                img = drawing.image(from: contentRect, scale: scale)
            }
            img?.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// 调用页面内只读 `window.__inkBridgeExtractContext(captureRect, inkMarks)` 并返回紧凑 JSON 字符串。
    @MainActor
    static func evaluateHTMLBridgeContextJSON(
        webView: WKWebView,
        captureViewportRect: CGRect?,
        inkMarks: [[String: Any]]
    ) async -> String? {
        var rectArg: Any = NSNull()
        if let r = captureViewportRect, !r.isNull, !r.isEmpty {
            let localRect = webView.convert(r, from: webView.superview).intersection(webView.bounds)
            let useRect = (!localRect.isNull && !localRect.isEmpty) ? localRect : r
            rectArg = [
                "x": Double(useRect.minX),
                "y": Double(useRect.minY),
                "width": Double(useRect.width),
                "height": Double(useRect.height)
            ]
        }

        let script = """
        if (typeof window.__inkBridgeExtractContext !== 'function') return null;
        var ctx = window.__inkBridgeExtractContext(captureRect, inkMarks);
        return ctx ? JSON.stringify(ctx) : null;
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: [
                    "captureRect": rectArg,
                    "inkMarks": inkMarks
                ],
                contentWorld: .page
            )
            return raw as? String
        } catch {
            return nil
        }
    }
}

// MARK: - 1. 纸张 / 无限白板画布提供器（冻结接口契约，供 ClassicPaperEditorView 实例化）

@MainActor
final class PaperCanvasAuthoringProvider: InkAuthoringCanvasProvider {
    private let noteID: UUID
    private let noteTitleClosure: @MainActor () -> String
    private let currentPageIndexClosure: @MainActor () -> Int
    private let pageCountClosure: @MainActor () -> Int
    private let pageProviderClosure: @MainActor (Int) -> NotebookPage?
    private let inkProviderClosure: @MainActor (UUID) -> PKDrawing
    private let assetsRootURLClosure: @MainActor () -> URL?
    private let viewportSnapshotClosure: @MainActor () -> UIImage?
    private let selectionSnapshotClosure: @MainActor () -> UIImage?
    private let revisionProviderClosure: @MainActor (UUID) -> String

    init(
        noteID: UUID,
        noteTitle: @escaping @MainActor () -> String,
        currentPageIndex: @escaping @MainActor () -> Int,
        pageCount: @escaping @MainActor () -> Int,
        pageProvider: @escaping @MainActor (Int) -> NotebookPage?,
        inkProvider: @escaping @MainActor (UUID) -> PKDrawing,
        assetsRootURL: @escaping @MainActor () -> URL?,
        viewportSnapshot: @escaping @MainActor () -> UIImage?,
        selectionSnapshot: @escaping @MainActor () -> UIImage?,
        revisionProvider: @escaping @MainActor (UUID) -> String
    ) {
        self.noteID = noteID
        self.noteTitleClosure = noteTitle
        self.currentPageIndexClosure = currentPageIndex
        self.pageCountClosure = pageCount
        self.pageProviderClosure = pageProvider
        self.inkProviderClosure = inkProvider
        self.assetsRootURLClosure = assetsRootURL
        self.viewportSnapshotClosure = viewportSnapshot
        self.selectionSnapshotClosure = selectionSnapshot
        self.revisionProviderClosure = revisionProvider
    }

    var canvasNoteID: UUID { noteID }

    var canvasNoteTitle: String { noteTitleClosure() }

    var canvasKind: String {
        let idx = currentPageIndexClosure()
        if let page = pageProviderClosure(idx), page.isBoard {
            return "whiteboard"
        }
        return "paper"
    }

    func readNoteCanvas(
        scope: String,
        pageIndex: Int?,
        includeImage: Bool,
        includeOCR: Bool,
        includeShapes: Bool
    ) async throws -> InkCanvasSnapshotPayload {
        let totalPages = max(1, pageCountClosure())
        let targetIndex = min(max(pageIndex ?? currentPageIndexClosure(), 0), totalPages - 1)
        guard let page = pageProviderClosure(targetIndex) else {
            throw NSError(
                domain: "InkBridge.NoteContext",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未找到第 \(targetIndex + 1) 页笔记画布。"]
            )
        }

        let ink = inkProviderClosure(page.id)
        let piece = Whiteboard.whole(page, ink: ink)
        let assetsDir = assetsRootURLClosure()
        let revision = revisionProviderClosure(page.id)
        let kindString = page.isBoard ? "whiteboard" : "paper"

        // 1. 视觉通道：按 scope 选取选区 / 当前视口 / 整页渲染图并压缩为 <= 1600px / <= 420KB JPEG
        var imageDataURL: String?
        if includeImage {
            let normalizedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let candidateImage: UIImage?
            if normalizedScope == "selection" {
                candidateImage = selectionSnapshotClosure() ?? viewportSnapshotClosure() ?? renderPageImage(piece: piece, ink: ink, assetsDir: assetsDir)
            } else if normalizedScope == "viewport" && (pageIndex == nil || pageIndex == currentPageIndexClosure()) {
                candidateImage = viewportSnapshotClosure() ?? renderPageImage(piece: piece, ink: ink, assetsDir: assetsDir)
            } else {
                candidateImage = renderPageImage(piece: piece, ink: ink, assetsDir: assetsDir) ?? viewportSnapshotClosure()
            }
            if let candidateImage,
               let jpeg = NoteAIConversationStore.compressUIImageToJPEG(
                   candidateImage,
                   maxDimension: NoteAIConversationStore.defaultMaxImageDimension,
                   maxBytes: NoteAIConversationStore.defaultTargetJPEGBytes
               ) {
                imageDataURL = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
            }
        }

        // 2. 结构化通道：提取页面文本框、贴图（含 itemID）、纯笔迹 OCR 与几何/框内文字/箭头关系
        let context = await extractStructuredContext(
            page: page,
            piece: piece,
            ink: ink,
            pageIndex: targetIndex,
            pageCount: totalPages,
            assetsDir: assetsDir,
            includeOCR: includeOCR,
            includeShapes: includeShapes
        )

        return InkCanvasSnapshotPayload(
            revision: revision,
            kind: kindString,
            pageIndex: targetIndex,
            pageCount: totalPages,
            scope: scope.isEmpty ? "viewport" : scope,
            imageDataURL: imageDataURL,
            structuredJSON: context.toCompactJSONString()
        )
    }

    /// 同步/异步复用同一结构化抽取逻辑，供笔记内识别/画图 AI 读取当前页完整上下文。
    func extractStructuredContextForVisionAI(pageIndex: Int? = nil) async -> String? {
        let totalPages = max(1, pageCountClosure())
        let targetIndex = min(max(pageIndex ?? currentPageIndexClosure(), 0), totalPages - 1)
        guard let page = pageProviderClosure(targetIndex) else { return nil }
        let ink = inkProviderClosure(page.id)
        let piece = Whiteboard.whole(page, ink: ink)
        let context = await extractStructuredContext(
            page: page,
            piece: piece,
            ink: ink,
            pageIndex: targetIndex,
            pageCount: totalPages,
            assetsDir: assetsRootURLClosure(),
            includeOCR: true,
            includeShapes: true
        )
        return context.toCompactJSONString(maxChars: 5000)
    }

    func listNotePages() async throws -> [InkCanvasPageSummary] {
        let count = max(0, pageCountClosure())
        var summaries: [InkCanvasPageSummary] = []
        summaries.reserveCapacity(count)

        for idx in 0..<count {
            guard let page = pageProviderClosure(idx) else { continue }
            let ink = inkProviderClosure(page.id)
            let hasInk = !ink.strokes.isEmpty || page.inkHash != nil
            var textSnippets: [String] = []
            if page.hasItems {
                for item in page.items {
                    if let box = item.text {
                        let clean = box.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty { textSnippets.append(clean) }
                    }
                }
            }
            let notes = page.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty { textSnippets.append(notes) }
            let preview = String(textSnippets.joined(separator: " / ").prefix(120))
            let title = page.isBoard ? "白板 \(idx + 1)" : "第 \(idx + 1) 页"
            summaries.append(InkCanvasPageSummary(
                pageIndex: idx,
                title: title,
                isBoard: page.isBoard,
                hasInk: hasInk,
                textPreview: preview,
                sceneKey: nil
            ))
        }
        return summaries
    }

    func importNoteImage(itemID: String) async throws -> InkCanvasImportedImage {
        let trimmedID = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw NSError(
                domain: "InkBridge.NoteContext",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "缺少要导入的图片素材 itemID。"]
            )
        }
        guard let assetsDir = assetsRootURLClosure() else {
            throw NSError(
                domain: "InkBridge.NoteContext",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "当前笔记资源目录不可用。"]
            )
        }

        let count = max(0, pageCountClosure())
        for idx in 0..<count {
            guard let page = pageProviderClosure(idx), page.hasItems else { continue }
            for item in page.items where item.id.uuidString.caseInsensitiveCompare(trimmedID) == .orderedSame {
                guard let file = item.assetFile else { continue }
                let fileURL = assetsDir.appending(path: file)
                if item.crop == nil, let raw = try? Data(contentsOf: fileURL), !raw.isEmpty {
                    let ext = fileURL.pathExtension.lowercased()
                    let mime: String
                    switch ext {
                    case "png": mime = "image/png"
                    case "webp": mime = "image/webp"
                    default: mime = "image/jpeg"
                    }
                    return InkCanvasImportedImage(
                        name: fileURL.lastPathComponent,
                        mime: mime,
                        dataBase64: raw.base64EncodedString()
                    )
                }
                if let cgImage = PageItemRenderer.image(file, assets: assetsDir, crop: item.crop, cached: false) {
                    let uiImage = UIImage(cgImage: cgImage)
                    if let jpeg = NoteAIConversationStore.compressUIImageToJPEG(uiImage, maxDimension: 1600, maxBytes: 900 * 1024) {
                        let base = (fileURL.lastPathComponent as NSString).deletingPathExtension
                        return InkCanvasImportedImage(
                            name: "\(base).jpg",
                            mime: "image/jpeg",
                            dataBase64: jpeg.base64EncodedString()
                        )
                    }
                }
            }
        }

        throw NSError(
            domain: "InkBridge.NoteContext",
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: "未在笔记中找到 itemID 为 \(trimmedID) 的图片素材。"]
        )
    }

    private func renderPageImage(piece: NotebookPage, ink: PKDrawing, assetsDir: URL?) -> UIImage? {
        let dir = assetsDir ?? FileManager.default.temporaryDirectory
        let width = min(NoteAIConversationStore.defaultMaxImageDimension, max(1024, piece.size.width * 1.5))
        return PageRenderer.image(of: piece, ink: ink, assets: dir, width: width, scale: 1.0, includeBackground: true)
    }

    private func extractStructuredContext(
        page: NotebookPage,
        piece: NotebookPage,
        ink: PKDrawing,
        pageIndex: Int,
        pageCount: Int,
        assetsDir: URL?,
        includeOCR: Bool,
        includeShapes: Bool
    ) async -> UnifiedNoteContext {
        let referenceRect = piece.inkRect
        var textBlocks: [UnifiedOCRTextBlock] = []
        var imageItems: [UnifiedNoteImageItem] = []
        var tapesCount = 0

        if page.hasItems {
            for item in page.items {
                switch item.content {
                case .text(let box):
                    let clean = box.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { continue }
                    let boxRect = item.boundingBox
                    if !boxRect.intersects(referenceRect) { continue }
                    textBlocks.append(UnifiedOCRTextBlock(
                        id: "tb\(textBlocks.count)",
                        text: String(clean.prefix(240)),
                        bounds: UnifiedNormRect(rect: boxRect, in: referenceRect),
                        source: "textBox"
                    ))
                case .image(let file):
                    let boxRect = item.boundingBox
                    if !boxRect.intersects(referenceRect) { continue }
                    imageItems.append(UnifiedNoteImageItem(
                        itemID: item.id.uuidString,
                        fileName: file,
                        bounds: UnifiedNormRect(rect: boxRect, in: referenceRect)
                    ))
                case .tape:
                    tapesCount += 1
                default:
                    break
                }
            }
        }

        if includeOCR && !ink.strokes.isEmpty {
            let cutKey = piece.cut.map { "\(Int($0.x))x\(Int($0.y))" } ?? "full"
            let cacheKey = "paper-\(page.id.uuidString)-\(NotebookFind.fingerprint(ink))-\(cutKey)"
            let hwBlocks: [UnifiedOCRTextBlock]
            if let hit = await UnifiedNoteOCRCache.shared.cached(forKey: cacheKey) {
                hwBlocks = hit
            } else {
                let dir = assetsDir ?? FileManager.default.temporaryDirectory
                let readWidth = Whiteboard.readingWidth(for: piece)
                let pureInkImage = PageRenderer.image(of: piece, ink: ink, assets: dir, width: readWidth, scale: 1.0, includeBackground: false)
                hwBlocks = await UnifiedNoteOCRCache.shared.recognizeAndCache(image: pureInkImage, forKey: cacheKey)
            }
            textBlocks.append(contentsOf: hwBlocks)
        }

        let orderedTexts = NotebookFind.inReadingOrder(textBlocks, by: { $0.bounds.cgRect })

        let shapes: [UnifiedInkShapeMark]
        let arrowLinks: [UnifiedArrowLink]
        if includeShapes && !ink.strokes.isEmpty {
            let extracted = UnifiedNoteContextExtractor.extractShapesAndLinks(
                from: ink,
                in: referenceRect,
                textBlocks: orderedTexts
            )
            shapes = extracted.shapes
            arrowLinks = extracted.arrowLinks
        } else {
            shapes = []
            arrowLinks = []
        }

        return UnifiedNoteContext(
            kind: page.isBoard ? "whiteboard" : "paper",
            noteTitle: noteTitleClosure(),
            pageIndex: pageIndex,
            pageCount: pageCount,
            sceneKey: nil,
            sceneTitle: page.isBoard ? "白板 \(pageIndex + 1)" : "第 \(pageIndex + 1) 页",
            isBoard: page.isBoard,
            strokeCount: ink.strokes.count,
            ocrTexts: orderedTexts,
            shapes: shapes,
            arrowLinks: arrowLinks,
            images: imageItems,
            tapesCount: tapesCount,
            pinnedCards: [],
            htmlContextJSON: nil
        )
    }
}

// MARK: - 2. HTML 互动课件画布提供器（同时服务页内识别 AI 与 HTML 开发 AI）

/// 预捕获的 HTML 课件当前页合成视觉图与结构化批注上下文（用于全屏打开「AI 改课件」前缓存当前页）。
struct HTMLCoursewareCachedCanvasSnapshot: Sendable {
    let revision: String
    let sceneKey: String
    let sceneTitle: String
    let pageIndex: Int
    let imageDataURL: String?
    let structuredJSON: String
}

@MainActor
final class HTMLCoursewareCanvasProvider: InkAuthoringCanvasProvider {
    private weak var controller: HTMLCoursewareWorkspaceController?
    private let noteID: UUID
    private let fallbackTitle: String
    private var cachedSnapshot: HTMLCoursewareCachedCanvasSnapshot?

    init(controller: HTMLCoursewareWorkspaceController) {
        self.controller = controller
        self.noteID = controller.item.id
        self.fallbackTitle = controller.item.title
    }

    var canvasNoteID: UUID { noteID }

    var canvasNoteTitle: String { controller?.item.title ?? fallbackTitle }

    var canvasKind: String { "htmlCourseware" }

    /// 在全屏打开「AI 改课件」前预缓存当前页的高清合成图 + DOM/LaTeX/笔迹空间对齐结构，防止全屏盖住 WebView 后抓拍失效。
    func precacheCurrentPage() async {
        guard let controller, let host = controller.hostViewController else { return }
        if let snap = await host.captureAuthoringCanvasSnapshot(
            scope: "viewport",
            includeImage: true,
            includeOCR: true,
            includeShapes: true
        ) {
            cachedSnapshot = snap
        }
    }

    func readNoteCanvas(
        scope: String,
        pageIndex: Int?,
        includeImage: Bool,
        includeOCR: Bool,
        includeShapes: Bool
    ) async throws -> InkCanvasSnapshotPayload {
        guard let controller else {
            if let cached = cachedSnapshot {
                return InkCanvasSnapshotPayload(
                    revision: cached.revision,
                    kind: "htmlCourseware",
                    pageIndex: cached.pageIndex,
                    pageCount: 1,
                    scope: scope,
                    imageDataURL: includeImage ? cached.imageDataURL : nil,
                    structuredJSON: cached.structuredJSON
                )
            }
            throw NSError(
                domain: "InkBridge.NoteContext",
                code: 410,
                userInfo: [NSLocalizedDescriptionKey: "HTML 课件工作台已关闭。"]
            )
        }

        let pages = try await listNotePages()
        let activeSceneKey = controller.currentSceneKey
        let activePageIdx = pages.firstIndex(where: { $0.sceneKey == activeSceneKey }) ?? 0

        // 若请求指定了其他章节（pageIndex 不同于当前章节或 scope="scene:..."），直接从磁盘读取该章节笔迹与批注结构
        let requestedSceneKey: String? = {
            if scope.hasPrefix("scene:") {
                return String(scope.dropFirst("scene:".count))
            }
            if let pageIndex, pages.indices.contains(pageIndex), pageIndex != activePageIdx {
                return pages[pageIndex].sceneKey
            }
            return nil
        }()

        if let targetSceneKey = requestedSceneKey, targetSceneKey != activeSceneKey {
            let doc = controller.store.loadDocument(for: controller.item.id)
            let layer = doc.layers[targetSceneKey] ?? HTMLSceneLayerState(sceneKey: targetSceneKey)
            let drawing = (try? PKDrawing(data: layer.drawingData)) ?? PKDrawing()
            let targetIdx = pages.firstIndex(where: { $0.sceneKey == targetSceneKey }) ?? (pageIndex ?? 0)
            let context = await buildLayerOnlyContext(
                noteTitle: controller.item.title,
                layer: layer,
                drawing: drawing,
                pageIndex: targetIdx,
                pageCount: max(1, pages.count),
                includeOCR: includeOCR,
                includeShapes: includeShapes
            )
            var dataURL: String?
            if includeImage, !drawing.strokes.isEmpty {
                let bounds = drawing.bounds.insetBy(dx: -24, dy: -24)
                if let img = UnifiedNoteContextExtractor.renderPureInkImage(drawing: drawing, in: bounds),
                   let jpeg = NoteAIConversationStore.compressUIImageToJPEG(img) {
                    dataURL = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
                }
            }
            return InkCanvasSnapshotPayload(
                revision: "\(targetSceneKey)-\(Int(layer.updatedAt.timeIntervalSince1970))",
                kind: "htmlCourseware",
                pageIndex: targetIdx,
                pageCount: max(1, pages.count),
                scope: scope,
                imageDataURL: dataURL,
                structuredJSON: context.toCompactJSONString()
            )
        }

        // 当前页：优先使用全屏前预缓存（若正在全屏编辑源码遮挡了 WebView），否则实时采集
        if controller.isEditingCoursewareSource, let cached = cachedSnapshot, cached.sceneKey == activeSceneKey {
            return InkCanvasSnapshotPayload(
                revision: cached.revision,
                kind: "htmlCourseware",
                pageIndex: activePageIdx,
                pageCount: max(1, pages.count),
                scope: scope,
                imageDataURL: includeImage ? cached.imageDataURL : nil,
                structuredJSON: cached.structuredJSON
            )
        }

        if let host = controller.hostViewController,
           let live = await host.captureAuthoringCanvasSnapshot(
               scope: scope,
               includeImage: includeImage,
               includeOCR: includeOCR,
               includeShapes: includeShapes
           ) {
            cachedSnapshot = live
            return InkCanvasSnapshotPayload(
                revision: live.revision,
                kind: "htmlCourseware",
                pageIndex: activePageIdx,
                pageCount: max(1, pages.count),
                scope: scope,
                imageDataURL: includeImage ? live.imageDataURL : nil,
                structuredJSON: live.structuredJSON
            )
        }

        if let cached = cachedSnapshot {
            return InkCanvasSnapshotPayload(
                revision: cached.revision,
                kind: "htmlCourseware",
                pageIndex: activePageIdx,
                pageCount: max(1, pages.count),
                scope: scope,
                imageDataURL: includeImage ? cached.imageDataURL : nil,
                structuredJSON: cached.structuredJSON
            )
        }

        return InkCanvasSnapshotPayload(
            revision: activeSceneKey,
            kind: "htmlCourseware",
            pageIndex: activePageIdx,
            pageCount: max(1, pages.count),
            scope: scope,
            imageDataURL: nil,
            structuredJSON: "{\"kind\":\"htmlCourseware\",\"sceneKey\":\"\(activeSceneKey)\"}"
        )
    }

    func listNotePages() async throws -> [InkCanvasPageSummary] {
        guard let controller else { return [] }
        let doc = controller.store.loadDocument(for: controller.item.id)
        var orderedKeys: [String] = []
        let activeKey = controller.currentSceneKey
        orderedKeys.append(activeKey)

        let otherKeys = doc.layers.values
            .filter { $0.sceneKey != activeKey && !$0.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(\.sceneKey)
        orderedKeys.append(contentsOf: otherKeys)

        return orderedKeys.enumerated().map { idx, key in
            let layer = doc.layers[key]
            let isCurrent = (key == activeKey)
            let hasInk: Bool
            if isCurrent {
                hasInk = controller.authoringHasInk || !(layer?.drawingData.isEmpty ?? true)
            } else {
                hasInk = !(layer?.drawingData.isEmpty ?? true)
            }
            let title: String
            if isCurrent && !controller.currentSceneTitle.isEmpty {
                title = controller.currentSceneTitle
            } else if let layerTitle = layer?.sceneTitle, !layerTitle.isEmpty {
                title = layerTitle
            } else if key == HTMLCoursewareDocument.defaultSceneKey {
                title = "主课件页"
            } else {
                title = key
            }
            var previewParts: [String] = []
            if let boxes = layer?.textBoxes {
                previewParts.append(contentsOf: boxes.map(\.text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            }
            if let cards = layer?.pinnedAICards {
                previewParts.append(contentsOf: cards.map(\.title).filter { !$0.isEmpty })
            }
            return InkCanvasPageSummary(
                pageIndex: idx,
                title: title,
                isBoard: false,
                hasInk: hasInk,
                textPreview: String(previewParts.joined(separator: " / ").prefix(120)),
                sceneKey: key
            )
        }
    }

    func importNoteImage(itemID: String) async throws -> InkCanvasImportedImage {
        throw NSError(
            domain: "InkBridge.NoteContext",
            code: 404,
            userInfo: [NSLocalizedDescriptionKey: "HTML 课件批注层暂不含可单独导出的贴图素材（itemID: \(itemID)）。"]
        )
    }

    private func buildLayerOnlyContext(
        noteTitle: String,
        layer: HTMLSceneLayerState,
        drawing: PKDrawing,
        pageIndex: Int,
        pageCount: Int,
        includeOCR: Bool,
        includeShapes: Bool
    ) async -> UnifiedNoteContext {
        var referenceRect = drawing.bounds
        for box in layer.textBoxes {
            referenceRect = referenceRect.isNull ? box.rect : referenceRect.union(box.rect)
        }
        if referenceRect.isNull || referenceRect.width < 10 || referenceRect.height < 10 {
            referenceRect = CGRect(x: 0, y: 0, width: 1024, height: 768)
        } else {
            referenceRect = referenceRect.insetBy(dx: -24, dy: -24)
        }

        var textBlocks: [UnifiedOCRTextBlock] = layer.textBoxes.enumerated().compactMap { idx, box in
            let clean = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            return UnifiedOCRTextBlock(
                id: "tb\(idx)",
                text: String(clean.prefix(240)),
                bounds: UnifiedNormRect(rect: box.rect, in: referenceRect),
                source: "textBox"
            )
        }

        if includeOCR && !drawing.strokes.isEmpty {
            let cacheKey = "html-layer-\(noteID.uuidString)-\(layer.sceneKey)-\(NotebookFind.fingerprint(drawing))"
            let hw: [UnifiedOCRTextBlock]
            if let hit = await UnifiedNoteOCRCache.shared.cached(forKey: cacheKey) {
                hw = hit
            } else if let pureInkImage = UnifiedNoteContextExtractor.renderPureInkImage(drawing: drawing, in: referenceRect) {
                hw = await UnifiedNoteOCRCache.shared.recognizeAndCache(image: pureInkImage, forKey: cacheKey)
            } else {
                hw = []
            }
            textBlocks.append(contentsOf: hw)
        }

        let orderedTexts = NotebookFind.inReadingOrder(textBlocks, by: { $0.bounds.cgRect })
        let extracted: UnifiedShapeExtractionResult = includeShapes
            ? UnifiedNoteContextExtractor.extractShapesAndLinks(from: drawing, in: referenceRect, textBlocks: orderedTexts)
            : .empty

        return UnifiedNoteContext(
            kind: "htmlCourseware",
            noteTitle: noteTitle,
            pageIndex: pageIndex,
            pageCount: pageCount,
            sceneKey: layer.sceneKey,
            sceneTitle: layer.sceneTitle ?? layer.sceneKey,
            isBoard: false,
            strokeCount: drawing.strokes.count,
            ocrTexts: orderedTexts,
            shapes: extracted.shapes,
            arrowLinks: extracted.arrowLinks,
            images: [],
            tapesCount: layer.tapes.count,
            pinnedCards: layer.pinnedAICards.map(\.title),
            htmlContextJSON: nil
        )
    }
}
