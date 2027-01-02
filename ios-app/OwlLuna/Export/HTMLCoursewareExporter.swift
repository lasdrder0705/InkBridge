import Foundation
import InkBridgeKit
import PDFKit
import PencilKit
import UIKit
import WebKit

enum HTMLCoursewareExportError: LocalizedError {
    case missingSourceHTML
    case pdfGenerationFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSourceHTML:
            return "未找到可导出的 HTML 课件源文件，请先将实时课件离线归档后重试。"
        case .pdfGenerationFailed(let detail):
            return "PDF 生成失败：\(detail)"
        }
    }
}

/// HTML 互动课件双格式导出器：
/// 1. 导出离线自包含单文件 `.html`（内联本地资源、嵌入离线 KaTeX 数学运行时、保留用户矢量 SVG 笔迹/荧光笔/便签/胶带/文本框/固定 AI 卡片）；
/// 2. 导出高清晰度矢量 `.pdf`（通过 `WKWebView.createPDF` 保留清晰中文与数学公式，并矢量叠绘全部手写笔迹、荧光笔、便签、胶带与文本框，不裁切、不丢墨）。
enum HTMLCoursewareExporter {

    struct ExportLayerContext: Sendable {
        var document: HTMLCoursewareDocument
        var activeDrawing: PKDrawing
        var activeSceneKey: String
        var scrollLayout: CoursewareScrollLayout
    }

    /// 局域网点对点互传内嵌的可编辑批注数据包（随离线 HTML 一起传输，接收端自动剥离并完整还原到书架）。
    struct TransferAnnotationBundle: Codable, Sendable {
        static let currentVersion = 1
        static let startMarker = "<!-- INKBRIDGE_TRANSFER_BUNDLE_START -->"
        static let endMarker = "<!-- INKBRIDGE_TRANSFER_BUNDLE_END -->"
        static let overlayStartMarker = "<!-- INKBRIDGE_EXPORT_OVERLAY_START -->"
        static let overlayEndMarker = "<!-- INKBRIDGE_EXPORT_OVERLAY_END -->"

        var version: Int = currentVersion
        var activeSceneKey: String
        var isGlobalBlackboardActive: Bool
        var referenceViewportWidth: Double?
        var layers: [HTMLSceneLayerState]
        var globalBlackboardLayer: HTMLSceneLayerState
    }

    // MARK: - 1. 导出离线自包含单文件 HTML

    @MainActor
    static func exportHTML(
        item: HTMLCoursewareItem,
        store: CoursewareStore,
        liveWebView: WKWebView? = nil,
        liveDocument: HTMLCoursewareDocument? = nil,
        activeDrawingOverride: PKDrawing? = nil,
        activeSceneKeyOverride: String? = nil,
        includeAnnotations: Bool = true,
        embedEditableAnnotationPayload: Bool = false,
        progress: @escaping @Sendable (Double) async -> Void = { _ in }
    ) async throws -> URL {
        let directory = try ExportFolder.make(.export)
        do {
            try Task.checkCancellation()
            await progress(0.12)

            let data = try await buildSelfContainedHTMLData(
                item: item,
                store: store,
                liveWebView: liveWebView,
                liveDocument: liveDocument,
                activeDrawingOverride: activeDrawingOverride,
                activeSceneKeyOverride: activeSceneKeyOverride,
                includeAnnotations: includeAnnotations,
                embedEditableAnnotationPayload: embedEditableAnnotationPayload,
                progress: progress
            )
            try Task.checkCancellation()

            let url = directory.appending(path: NotebookExporter.fileName(item.title, extension: "html"))
            try data.write(to: url, options: .atomic)
            await progress(1.0)
            return url
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    @MainActor
    static func buildSelfContainedHTMLData(
        item: HTMLCoursewareItem,
        store: CoursewareStore,
        liveWebView: WKWebView? = nil,
        liveDocument: HTMLCoursewareDocument? = nil,
        activeDrawingOverride: PKDrawing? = nil,
        activeSceneKeyOverride: String? = nil,
        includeAnnotations: Bool = true,
        embedEditableAnnotationPayload: Bool = false,
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> Data {
        let bundleDir = item.resolvedBundleDirectoryURL(packagesRoot: store.packagesRootURL)
        let entryURL = item.resolvedEntryFileURL(packagesRoot: store.packagesRootURL)

        var sourceHTML: String?
        if let entryURL, let raw = try? Data(contentsOf: entryURL) {
            sourceHTML = String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
        } else if let liveWebView {
            if let outer = try? await liveWebView.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") as? String,
               !outer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceHTML = outer.lowercased().hasPrefix("<!doctype") ? outer : "<!DOCTYPE html>\n" + outer
            }
        }

        guard var html = sourceHTML, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HTMLCoursewareExportError.missingSourceHTML
        }
        if let progress { await progress(0.28) }

        // 1. 内联本地包内相对路径 CSS / JS / 图片资源，确保单文件双击离线可用
        if let bundleDir {
            let baseDir = entryURL?.deletingLastPathComponent() ?? bundleDir
            html = inlineLocalAssets(in: html, baseDirectory: baseDir, bundleRoot: bundleDir)
        }
        if let progress { await progress(0.48) }

        // 2. 嵌入离线 KaTeX 样式与运行时（同时替换任何外链/相对 KaTeX 标签）
        html = OfflineKaTeXAssetInliner.injectOfflineKaTeX(into: html)
        if let progress { await progress(0.66) }

        // 3. 按需构建用户手写笔迹（纯矢量 SVG）、便签、胶带、文本框与固定 AI 卡片叠层
        if includeAnnotations {
            var document = liveDocument ?? store.loadDocument(for: item.id)
            let activeSceneKey = activeSceneKeyOverride ?? (
                document.isGlobalBlackboardActive
                    ? HTMLCoursewareDocument.globalBlackboardSceneKey
                    : document.activeSceneKey
            )
            if let activeDrawingOverride {
                let encodedDrawing = activeDrawingOverride.dataRepresentation()
                if activeSceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
                    document.globalBlackboardLayer.drawingData = encodedDrawing
                } else {
                    var layer = document.layers[activeSceneKey] ?? HTMLSceneLayerState(sceneKey: activeSceneKey)
                    layer.drawingData = encodedDrawing
                    document.layers[activeSceneKey] = layer
                }
            }
            let overlayFragment = buildAnnotationOverlayHTML(
                document: document,
                activeSceneKey: activeSceneKey,
                activeDrawingOverride: activeDrawingOverride,
                referenceWidth: CGFloat(item.referenceViewportWidth ?? document.referenceViewportWidth ?? 1024)
            )
            if !overlayFragment.isEmpty {
                let wrappedOverlay = "\(TransferAnnotationBundle.overlayStartMarker)\n\(overlayFragment)\n\(TransferAnnotationBundle.overlayEndMarker)"
                html = injectBeforeClosingBody(wrappedOverlay, into: html)
            }
            if embedEditableAnnotationPayload,
               let transferFragment = buildTransferAnnotationScript(from: document, item: item) {
                html = injectBeforeClosingBody(transferFragment, into: html)
            }
        }

        if let progress { await progress(0.92) }
        return Data(html.utf8)
    }

    /// 构造供局域网接收端完整还原可编辑手写/标注图层的 Base64 JSON 块。
    private static func buildTransferAnnotationScript(
        from document: HTMLCoursewareDocument,
        item: HTMLCoursewareItem
    ) -> String? {
        let nonEmptyLayers = document.layers.values
            .filter { !$0.isEmpty }
            .sorted { $0.sceneKey < $1.sceneKey }
        let hasBlackboard = !document.globalBlackboardLayer.isEmpty
        guard !nonEmptyLayers.isEmpty || hasBlackboard else { return nil }
        let bundle = TransferAnnotationBundle(
            activeSceneKey: document.activeSceneKey,
            isGlobalBlackboardActive: document.isGlobalBlackboardActive,
            referenceViewportWidth: item.referenceViewportWidth ?? document.referenceViewportWidth,
            layers: nonEmptyLayers,
            globalBlackboardLayer: document.globalBlackboardLayer
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let jsonData = try? encoder.encode(bundle) else { return nil }
        let base64 = jsonData.base64EncodedString()
        return """
        \(TransferAnnotationBundle.startMarker)
        <script type="application/x-inkbridge-annotations" id="inkbridge-transfer-annotations">\(base64)</script>
        \(TransferAnnotationBundle.endMarker)
        """
    }

    /// 接收端解析并剥离局域网互传 HTML 中内嵌的可编辑批注数据包及静态导出叠层，返回「干净原 HTML + 可还原批注包」。
    static func extractEmbeddedTransferPayload(fromHTML html: String) -> (cleanedHTML: String, bundle: TransferAnnotationBundle)? {
        guard let startRange = html.range(of: TransferAnnotationBundle.startMarker),
              let endRange = html.range(of: TransferAnnotationBundle.endMarker, range: startRange.upperBound..<html.endIndex) else {
            return nil
        }
        let block = String(html[startRange.upperBound..<endRange.lowerBound])
        guard let tagStart = block.range(of: ">"),
              let tagEnd = block.range(of: "</script>", options: [.caseInsensitive], range: tagStart.upperBound..<block.endIndex) else {
            return nil
        }
        let base64 = block[tagStart.upperBound..<tagEnd.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawJSON = Data(base64Encoded: base64) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let bundle = try? decoder.decode(TransferAnnotationBundle.self, from: rawJSON) else {
            return nil
        }

        var cleaned = html
        cleaned.removeSubrange(startRange.lowerBound..<endRange.upperBound)
        if let oStart = cleaned.range(of: TransferAnnotationBundle.overlayStartMarker),
           let oEnd = cleaned.range(of: TransferAnnotationBundle.overlayEndMarker, range: oStart.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(oStart.lowerBound..<oEnd.upperBound)
        }
        return (cleaned, bundle)
    }

    // MARK: - 2. 导出高清晰度矢量 PDF（HTML + 手写笔迹/荧光笔/便签/胶带/文本框）

    @MainActor
    static func exportPDF(
        item: HTMLCoursewareItem,
        store: CoursewareStore,
        liveWebView: WKWebView? = nil,
        liveDocument: HTMLCoursewareDocument? = nil,
        activeDrawingOverride: PKDrawing? = nil,
        activeSceneKeyOverride: String? = nil,
        scrollLayout: CoursewareScrollLayout? = nil,
        includeAnnotations: Bool = true,
        pageIndices: [Int]? = nil,
        progress: @escaping @Sendable (Double) async -> Void = { _ in }
    ) async throws -> URL {
        let directory = try ExportFolder.make(.export)
        do {
            try Task.checkCancellation()
            await progress(0.10)

            let document = liveDocument ?? store.loadDocument(for: item.id)
            let activeSceneKey = activeSceneKeyOverride ?? (
                document.isGlobalBlackboardActive
                    ? HTMLCoursewareDocument.globalBlackboardSceneKey
                    : document.activeSceneKey
            )
            let activeLayer = includeAnnotations ? resolveLayer(in: document, sceneKey: activeSceneKey) : HTMLSceneLayerState(sceneKey: activeSceneKey)
            let activeDrawing = includeAnnotations ? (activeDrawingOverride ?? decodeDrawing(activeLayer.drawingData)) : PKDrawing()
            let blackboardDrawing: PKDrawing = (!includeAnnotations || activeSceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey)
                ? PKDrawing()
                : decodeDrawing(document.globalBlackboardLayer.drawingData)
            let resolvedScrollLayout = scrollLayout ?? CoursewareScrollLayout(
                regions: [],
                drawing: activeDrawing,
                stored: activeLayer.scrollAnchors
            )

            // 1. 准备可用于 `createPDF` 的 WebView（优先使用当前活页 WebView 保留交互态，书架导出时启用离屏 WebView）
            let referenceWidth = CGFloat(max(680, min(1600, item.referenceViewportWidth ?? document.referenceViewportWidth ?? 1024)))
            let webView: WKWebView
            var headlessHost: HeadlessWebViewHost?
            if let liveWebView {
                webView = liveWebView
            } else {
                let host = HeadlessWebViewHost(viewportSize: CGSize(width: referenceWidth, height: 1366))
                headlessHost = host
                if let entryURL = item.resolvedEntryFileURL(packagesRoot: store.packagesRootURL),
                   let bundleDir = item.resolvedBundleDirectoryURL(packagesRoot: store.packagesRootURL) {
                    try await host.loadFile(entryURL: entryURL, accessDirectory: bundleDir)
                } else {
                    let htmlData = try await buildSelfContainedHTMLData(
                        item: item,
                        store: store,
                        liveDocument: document,
                        activeDrawingOverride: PKDrawing(),
                        includeAnnotations: false
                    )
                    let htmlString = String(decoding: htmlData, as: UTF8.self)
                    try await host.loadHTML(htmlString, baseURL: Bundle.main.resourceURL)
                }
                webView = host.webView
            }
            defer { headlessHost?.teardown() }

            try Task.checkCancellation()
            await progress(0.35)

            // 2. 测量完整文档尺寸并外扩包含全部笔迹与标注，杜绝任何裁切
            let webMetrics = await measureDocumentSize(in: webView, fallbackWidth: referenceWidth)
            let annotationExtent: CGRect = includeAnnotations
                ? computeLayerExtent(
                    layer: activeLayer,
                    drawing: activeDrawing,
                    scrollLayout: resolvedScrollLayout
                ).union(
                    computeLayerExtent(
                        layer: document.globalBlackboardLayer,
                        drawing: blackboardDrawing,
                        scrollLayout: CoursewareScrollLayout()
                    )
                )
                : .null
            let docWidth = max(webMetrics.width, annotationExtent.isNull ? 0 : (annotationExtent.maxX + 24), 320)
            let docHeight = max(webMetrics.height, annotationExtent.isNull ? 0 : (annotationExtent.maxY + 24), 320)
            let captureRect = CGRect(x: 0, y: 0, width: ceil(docWidth), height: ceil(docHeight))

            // 3. 调用 WebKit 原生矢量 createPDF 捕获清晰中文与 KaTeX 公式
            let pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = captureRect
            let rawWebPDFData: Data
            do {
                rawWebPDFData = try await createPDFData(webView: webView, configuration: pdfConfig)
            } catch {
                // 兜底：若页面特殊属性导致指定 rect 失败，尝试默认全文 createPDF
                let fallbackConfig = WKPDFConfiguration()
                do {
                    rawWebPDFData = try await createPDFData(webView: webView, configuration: fallbackConfig)
                } catch {
                    throw HTMLCoursewareExportError.pdfGenerationFailed(error.localizedDescription)
                }
            }
            try Task.checkCancellation()
            await progress(0.68)

            // 4. 在矢量 PDF 之上叠加绘制全部用户手写笔迹、荧光笔、便签、胶带、文本框与固定 AI 卡片并按页输出
            let finalURL = directory.appending(path: NotebookExporter.fileName(item.title, extension: "pdf"))
            try compositeVectorPDF(
                webPDFData: rawWebPDFData,
                canvasSize: captureRect.size,
                title: item.title,
                activeLayer: activeLayer,
                activeDrawing: activeDrawing,
                scrollLayout: resolvedScrollLayout,
                blackboardLayer: (!includeAnnotations || activeSceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey) ? nil : document.globalBlackboardLayer,
                blackboardDrawing: blackboardDrawing,
                includeAnnotations: includeAnnotations,
                pageIndices: pageIndices,
                outputURL: finalURL
            )

            guard let verified = PDFDocument(url: finalURL), verified.pageCount > 0 else {
                throw HTMLCoursewareExportError.pdfGenerationFailed("生成的 PDF 文件无效或页数为 0。")
            }
            await progress(1.0)
            return finalURL
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    // MARK: - 矢量 PDF 合成叠绘

    private static func compositeVectorPDF(
        webPDFData: Data,
        canvasSize: CGSize,
        title: String,
        activeLayer: HTMLSceneLayerState,
        activeDrawing: PKDrawing,
        scrollLayout: CoursewareScrollLayout,
        blackboardLayer: HTMLSceneLayerState?,
        blackboardDrawing: PKDrawing,
        includeAnnotations: Bool = true,
        pageIndices: [Int]? = nil,
        outputURL: URL
    ) throws {
        guard let provider = CGDataProvider(data: webPDFData as CFData),
              let sourceDoc = CGPDFDocument(provider),
              let firstPage = sourceDoc.page(at: 1) else {
            throw HTMLCoursewareExportError.pdfGenerationFailed("无法解析 WebKit 生成的 PDF 数据。")
        }

        let sourceBox = firstPage.getBoxRect(.mediaBox)
        let totalWidth = max(canvasSize.width, sourceBox.width, 320)
        let totalHeight = max(canvasSize.height, sourceBox.height, 320)

        // 单屏或紧凑课件保留单页完整幅面；超长连续滚动课件按 A4 舒适比例分页，不裁切、不压扁
        let maxSinglePageHeight: CGFloat = 1600
        let pageHeight: CGFloat = totalHeight <= maxSinglePageHeight
            ? totalHeight
            : min(1450, max(900, (totalWidth * 1.4142).rounded()))
        let pageCount = max(1, Int(ceil(totalHeight / pageHeight)))
        let targetIndices: [Int]
        if let requested = pageIndices, !requested.isEmpty {
            let valid = requested.filter { $0 >= 0 && $0 < pageCount }
            targetIndices = valid.isEmpty ? Array(0..<pageCount) : valid
        } else {
            targetIndices = Array(0..<pageCount)
        }

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title.isEmpty ? "InkBridge Courseware" : title,
            kCGPDFContextCreator as String: "InkBridge"
        ]
        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(x: 0, y: 0, width: totalWidth, height: pageHeight),
            format: format
        )

        try renderer.writePDF(to: outputURL) { context in
            for pageIndex in targetIndices {
                autoreleasepool {
                    let topY = CGFloat(pageIndex) * pageHeight
                    let sliceHeight = min(pageHeight, max(120, totalHeight - topY))
                    let pageBounds = CGRect(x: 0, y: 0, width: totalWidth, height: sliceHeight)
                    context.beginPage(withBounds: pageBounds, pageInfo: [:])

                    let cg = context.cgContext
                    UIColor.white.setFill()
                    cg.fill(pageBounds)

                    // 1. 绘制底层 WebKit 矢量 PDF 切片（CoreGraphics Y 轴向上翻转至 UIKit Y 轴向下）
                    cg.saveGState()
                    cg.clip(to: pageBounds)
                    cg.translateBy(x: 0, y: sourceBox.height - topY)
                    cg.scaleBy(x: 1, y: -1)
                    cg.translateBy(x: -sourceBox.minX, y: -sourceBox.minY)
                    cg.drawPDFPage(firstPage)
                    cg.restoreGState()

                    if includeAnnotations {
                        // 2. 矢量叠绘活动图层全部批注（笔迹、荧光笔、胶带、便签、文本框、固定 AI 卡片）
                        let shiftTransform = CGAffineTransform(translationX: 0, y: -topY)
                        drawLayerAnnotations(
                            layer: activeLayer,
                            drawing: activeDrawing,
                            scrollLayout: scrollLayout,
                            transform: shiftTransform,
                            pageBounds: pageBounds,
                            in: cg
                        )

                        // 3. 若存在非空全局黑板层，同步叠加绘制
                        if let blackboardLayer, !blackboardLayer.isEmpty || !blackboardDrawing.strokes.isEmpty {
                            drawLayerAnnotations(
                                layer: blackboardLayer,
                                drawing: blackboardDrawing,
                                scrollLayout: CoursewareScrollLayout(),
                                transform: shiftTransform,
                                pageBounds: pageBounds,
                                in: cg
                            )
                        }
                    }
                }
            }
        }
    }

    private static func drawLayerAnnotations(
        layer: HTMLSceneLayerState,
        drawing: PKDrawing,
        scrollLayout: CoursewareScrollLayout,
        transform: CGAffineTransform,
        pageBounds: CGRect,
        in cg: CGContext
    ) {
        // 固定 AI 卡片位于笔迹之下，与编辑态层级一致
        for card in layer.pinnedAICards {
            let shifted = scrollLayout.displayed(card.rect, id: card.id).applying(transform)
            guard shifted.intersects(pageBounds) else { continue }
            drawPinnedAICard(card, in: cg, rect: shifted)
        }

        // 手写笔迹与荧光笔（纯矢量 CoreGraphics 绘制，无位图锯齿）
        if !drawing.strokes.isEmpty {
            cg.saveGState()
            cg.clip(to: pageBounds)
            UnifiedInkRenderer.draw(
                drawing: drawing,
                transform: transform,
                visibleRect: pageBounds,
                in: cg,
                scrollLayout: scrollLayout
            )
            cg.restoreGState()
        }

        // 复习遮挡胶带
        for tape in layer.tapes {
            let shifted = scrollLayout.displayed(tape.rect, id: tape.id).applying(transform)
            guard shifted.intersects(pageBounds) else { continue }
            cg.saveGState()
            TapeStyleRenderer.draw(style: tape.style, isRevealed: tape.isRevealed, in: cg, rect: shifted)
            cg.restoreGState()
        }

        // 可揭开纸质便签（含便签局部手写笔迹与文字）
        for note in layer.stickyNotes {
            let shifted = scrollLayout.displayed(note.rect, id: note.id).applying(transform)
            guard shifted.intersects(pageBounds) else { continue }
            cg.saveGState()
            StickyNoteRenderer.draw(note: note, in: cg, rect: shifted)
            cg.restoreGState()
        }

        // 文本框批注
        for box in layer.textBoxes {
            let shifted = scrollLayout.displayed(box.rect, id: box.id).applying(transform)
            guard shifted.intersects(pageBounds) else { continue }
            cg.saveGState()
            let cardPath = UIBezierPath(roundedRect: shifted, cornerRadius: 8)
            if let bg = box.backgroundColor {
                bg.uiColor.setFill()
                cardPath.fill()
            }
            let font: UIFont = box.isBold
                ? .boldSystemFont(ofSize: max(8, CGFloat(box.fontSize)))
                : .systemFont(ofSize: max(8, CGFloat(box.fontSize)))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: box.textColor.uiColor,
                .paragraphStyle: paragraph
            ]
            (box.text as NSString).draw(in: shifted.insetBy(dx: 8, dy: 6), withAttributes: attrs)
            cg.restoreGState()
        }
    }

    private static func drawPinnedAICard(_ card: PinnedAICard, in cg: CGContext, rect: CGRect) {
        cg.saveGState()
        defer { cg.restoreGState() }
        let isDark = card.resolvedCardTheme == .dark
        let bg = isDark
            ? UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 0.96)
            : UIColor(red: 0.99, green: 0.99, blue: 0.97, alpha: 0.96)
        let border = isDark
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor(red: 0.12, green: 0.16, blue: 0.24, alpha: 0.14)
        let textColor = isDark ? UIColor.white : UIColor(red: 0.12, green: 0.15, blue: 0.20, alpha: 1.0)

        let path = UIBezierPath(roundedRect: rect, cornerRadius: 10)
        bg.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 1
        path.stroke()

        let title = card.title.isEmpty ? "AI 数学卡片" : card.title
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: textColor
        ]
        (title as NSString).draw(in: CGRect(x: rect.minX + 12, y: rect.minY + 10, width: max(20, rect.width - 24), height: 22), withAttributes: titleAttrs)

        let bodyText = [card.recognizedExpressionLatex, card.finalAnswerLatex]
            .map { LessonMathTextFormatter.formatPlainMath($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if !bodyText.isEmpty {
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: textColor.withAlphaComponent(0.86)
            ]
            (bodyText as NSString).draw(
                in: CGRect(x: rect.minX + 12, y: rect.minY + 34, width: max(20, rect.width - 24), height: max(20, rect.height - 44)),
                withAttributes: bodyAttrs
            )
        }
    }

    // MARK: - 离线 HTML 批注叠层构造（矢量 SVG 笔迹 + 便签 + 胶带 + 文本框 + AI 卡）

    private static func buildAnnotationOverlayHTML(
        document: HTMLCoursewareDocument,
        activeSceneKey: String,
        activeDrawingOverride: PKDrawing?,
        referenceWidth: CGFloat
    ) -> String {
        struct ExportedLayer {
            let key: String
            let title: String
            let layer: HTMLSceneLayerState
            let drawing: PKDrawing
            let isDefaultVisible: Bool
        }

        var entries: [ExportedLayer] = []
        let primaryLayer = resolveLayer(in: document, sceneKey: activeSceneKey)
        let primaryDrawing = activeDrawingOverride ?? decodeDrawing(primaryLayer.drawingData)
        if !primaryLayer.isEmpty || !primaryDrawing.strokes.isEmpty {
            entries.append(ExportedLayer(
                key: primaryLayer.sceneKey,
                title: friendlyLayerTitle(primaryLayer),
                layer: primaryLayer,
                drawing: primaryDrawing,
                isDefaultVisible: true
            ))
        }

        if activeSceneKey != HTMLCoursewareDocument.globalBlackboardSceneKey {
            let bb = document.globalBlackboardLayer
            let bbDrawing = decodeDrawing(bb.drawingData)
            if !bb.isEmpty || !bbDrawing.strokes.isEmpty {
                entries.append(ExportedLayer(
                    key: bb.sceneKey,
                    title: "全局黑板层",
                    layer: bb,
                    drawing: bbDrawing,
                    isDefaultVisible: true
                ))
            }
        }

        for (key, layer) in document.layers.sorted(by: { $0.key < $1.key }) where key != activeSceneKey {
            let drawing = decodeDrawing(layer.drawingData)
            if !layer.isEmpty || !drawing.strokes.isEmpty {
                entries.append(ExportedLayer(
                    key: key,
                    title: friendlyLayerTitle(layer),
                    layer: layer,
                    drawing: drawing,
                    isDefaultVisible: false
                ))
            }
        }

        guard !entries.isEmpty else { return "" }

        var layersHTML = ""
        for (idx, entry) in entries.enumerated() {
            let extent = computeLayerExtent(
                layer: entry.layer,
                drawing: entry.drawing,
                scrollLayout: CoursewareScrollLayout()
            )
            let canvasW = max(referenceWidth, extent.isNull ? referenceWidth : ceil(extent.maxX + 32))
            let canvasH = max(600, extent.isNull ? 600 : ceil(extent.maxY + 32))
            let fullRect = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)

            var inner = ""
            // 1. 固定 AI 卡片
            for card in entry.layer.pinnedAICards {
                let r = card.rect
                let escapedTitle = escapeHTML(card.title.isEmpty ? "AI 卡片" : card.title)
                let bodyContent: String
                if let svg = card.geometryStaticSVG, !svg.isEmpty {
                    bodyContent = svg
                } else {
                    let answer = LessonMathTextFormatter.formatPlainMath(
                        card.finalAnswerLatex.isEmpty ? card.recognizedExpressionLatex : card.finalAnswerLatex
                    )
                    bodyContent = "<div class=\"ib-exp-card-math\">\(escapeHTML(answer))</div>"
                }
                inner += """
                <div class="ib-exp-aicard" style="left:\(px(r.minX));top:\(px(r.minY));width:\(px(r.width));height:\(px(r.height));">
                  <div class="ib-exp-aicard-title">\(escapedTitle)</div>
                  <div class="ib-exp-aicard-body">\(bodyContent)</div>
                </div>\n
                """
            }

            // 2. 纯矢量 SVG 手写笔迹与荧光笔
            if !entry.drawing.strokes.isEmpty {
                let inkStyle = InkVectors.Style(
                    appearance: .light,
                    multipliesHighlighter: true,
                    pictureScale: 2,
                    evenHighlights: EvenHighlights.isOn
                )
                let inkGroup = InkSVG.group(entry.drawing, from: fullRect, size: fullRect.size, style: inkStyle)
                inner += """
                <svg class="ib-exp-ink-svg" xmlns="http://www.w3.org/2000/svg" width="\(Int(canvasW))" height="\(Int(canvasH))" viewBox="0 0 \(Int(canvasW)) \(Int(canvasH))" style="position:absolute;left:0;top:0;width:\(Int(canvasW))px;height:\(Int(canvasH))px;pointer-events:none;overflow:visible;">
                  \(inkGroup)
                </svg>\n
                """
            }

            // 3. 可点按揭开/盖回胶带
            for tape in entry.layer.tapes {
                let r = tape.rect
                let bg = tapeBackgroundCSS(for: tape.style)
                let border = tapeBorderCSS(for: tape.style)
                let label = tape.label.map { escapeHTML($0) } ?? ""
                inner += """
                <div class="ib-exp-tape\(tape.isRevealed ? " is-revealed" : "")" data-ib-tape="1" style="left:\(px(r.minX));top:\(px(r.minY));width:\(px(r.width));height:\(px(r.height));--ib-tape-bg:\(bg);--ib-tape-border:\(border);" title="点击切换揭开/遮盖">\(label)</div>\n
                """
            }

            // 4. 可揭开纸质便签（含手写矢量 SVG 与文字）
            for note in entry.layer.stickyNotes {
                let r = note.rect
                let palette = stickyPaletteCSS(for: note.style)
                let title = escapeHTML(note.title ?? "便签")
                let typed = escapeHTML(note.typedText).replacingOccurrences(of: "\n", with: "<br>")
                let noteDrawing = decodeDrawing(note.drawingData)
                let bodyH = max(40, r.height - StickyNoteAnnotation.headerHeight)
                let noteSVG: String
                if !noteDrawing.strokes.isEmpty {
                    let noteRect = CGRect(x: 0, y: 0, width: r.width, height: bodyH)
                    let group = InkSVG.group(noteDrawing, from: noteRect, size: noteRect.size, style: InkVectors.Style(appearance: .light, multipliesHighlighter: true))
                    noteSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(Int(r.width)) \(Int(bodyH))\" style=\"position:absolute;inset:0;width:100%;height:100%;pointer-events:none;\">\(group)</svg>"
                } else {
                    noteSVG = ""
                }
                inner += """
                <div class="ib-exp-sticky\(note.isPeeled ? " is-peeled" : "")" data-ib-sticky="1" style="left:\(px(r.minX));top:\(px(r.minY));width:\(px(r.width));height:\(px(r.height));background:\(palette.bg);border-color:\(palette.border);">
                  <div class="ib-exp-sticky-head" style="background:\(palette.header);" title="点击展开/收起便签">\(title)</div>
                  <div class="ib-exp-sticky-body">
                    \(typed.isEmpty ? "" : "<div class=\"ib-exp-sticky-text\">\(typed)</div>")
                    \(noteSVG)
                  </div>
                </div>\n
                """
            }

            // 5. 文本框批注
            for box in entry.layer.textBoxes {
                let r = box.rect
                let fg = cssRGBA(box.textColor)
                let bg = box.backgroundColor.map { cssRGBA($0) } ?? "transparent"
                let weight = box.isBold ? "700" : "400"
                let escaped = escapeHTML(box.text).replacingOccurrences(of: "\n", with: "<br>")
                inner += """
                <div class="ib-exp-textbox" style="left:\(px(r.minX));top:\(px(r.minY));width:\(px(r.width));min-height:\(px(r.height));color:\(fg);background:\(bg);font-size:\(String(format: "%.1f", box.fontSize))px;font-weight:\(weight);">\(escaped)</div>\n
                """
            }

            let visibleAttr = entry.isDefaultVisible ? "" : " style=\"display:none;\""
            layersHTML += """
            <div class="ib-exp-layer" data-ib-layer-index="\(idx)" data-ib-layer-key="\(escapeHTML(entry.key))"\(visibleAttr)>
              \(inner)
            </div>\n
            """
        }

        let layerPickerHTML: String
        if entries.count > 1 {
            let options = entries.enumerated().map { idx, item in
                "<option value=\"\(idx)\"\(item.isDefaultVisible ? " selected" : "")>\(escapeHTML(item.title))</option>"
            }.joined()
            layerPickerHTML = "<select id=\"ibExpLayerSelect\" class=\"ib-exp-select\" aria-label=\"切换批注图层\"><option value=\"all\">全部图层</option>\(options)</select>"
        } else {
            layerPickerHTML = ""
        }

        return """
        <style id="inkbridge-export-overlay-style">
        #inkbridge-export-annotations {
          position: absolute;
          top: 0;
          left: 0;
          width: 100%;
          height: 0;
          overflow: visible;
          pointer-events: none;
          z-index: 2147483000;
        }
        #inkbridge-export-annotations.is-hidden .ib-exp-layer { display: none !important; }
        .ib-exp-layer { position: absolute; top: 0; left: 0; overflow: visible; pointer-events: none; }
        .ib-exp-tape {
          position: absolute;
          pointer-events: auto;
          cursor: pointer;
          border-radius: 5px;
          background: var(--ib-tape-bg);
          border: 1px solid var(--ib-tape-border);
          box-shadow: 0 1px 3px rgba(0, 0, 0, 0.08);
          display: flex;
          align-items: center;
          justify-content: center;
          font-size: 12px;
          color: rgba(31, 36, 43, 0.72);
          transition: opacity 0.16s ease;
          user-select: none;
        }
        .ib-exp-tape.is-revealed {
          opacity: 0.18;
          border-style: dashed;
        }
        .ib-exp-sticky {
          position: absolute;
          pointer-events: auto;
          border: 1px solid rgba(0, 0, 0, 0.12);
          border-radius: 8px;
          box-shadow: 0 6px 18px rgba(15, 23, 42, 0.12);
          overflow: hidden;
          display: flex;
          flex-direction: column;
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
        }
        .ib-exp-sticky.is-peeled { height: 34px !important; }
        .ib-exp-sticky.is-peeled .ib-exp-sticky-body { display: none; }
        .ib-exp-sticky-head {
          height: 32px;
          flex: 0 0 32px;
          padding: 0 10px;
          display: flex;
          align-items: center;
          font-size: 12px;
          font-weight: 600;
          color: rgba(31, 36, 43, 0.78);
          cursor: pointer;
          user-select: none;
          border-bottom: 1px solid rgba(0, 0, 0, 0.07);
        }
        .ib-exp-sticky-body {
          position: relative;
          flex: 1 1 auto;
          padding: 8px 10px;
          overflow: hidden;
        }
        .ib-exp-sticky-text {
          font-size: 13.5px;
          line-height: 1.5;
          color: #1f242b;
          white-space: pre-wrap;
          word-break: break-word;
        }
        .ib-exp-textbox {
          position: absolute;
          pointer-events: none;
          padding: 6px 8px;
          border-radius: 6px;
          line-height: 1.45;
          word-break: break-word;
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
        }
        .ib-exp-aicard {
          position: absolute;
          pointer-events: auto;
          background: rgba(255, 253, 248, 0.96);
          border: 1px solid rgba(24, 28, 36, 0.14);
          border-radius: 10px;
          box-shadow: 0 6px 20px rgba(15, 23, 42, 0.10);
          padding: 10px 12px;
          overflow: auto;
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
        }
        .ib-exp-aicard-title { font-size: 12.5px; font-weight: 600; color: #1f242b; margin-bottom: 6px; }
        .ib-exp-card-math { font-size: 14px; line-height: 1.6; color: #1f242b; }
        .ib-exp-controls {
          position: fixed;
          right: 14px;
          bottom: 14px;
          z-index: 2147483600;
          display: inline-flex;
          align-items: center;
          gap: 6px;
          padding: 5px 8px;
          border-radius: 999px;
          background: rgba(255, 255, 255, 0.92);
          backdrop-filter: blur(12px);
          -webkit-backdrop-filter: blur(12px);
          border: 1px solid rgba(24, 28, 36, 0.14);
          box-shadow: 0 6px 20px rgba(15, 23, 42, 0.12);
          font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
          pointer-events: auto;
        }
        .ib-exp-btn, .ib-exp-select {
          height: 28px;
          padding: 0 10px;
          border-radius: 999px;
          border: 1px solid rgba(24, 28, 36, 0.12);
          background: #ffffff;
          color: #1f242b;
          font-size: 12px;
          font-weight: 500;
          cursor: pointer;
        }
        .ib-exp-btn:hover { background: #f3f4f6; }
        @media print {
          .ib-exp-controls { display: none !important; }
        }
        </style>
        <div id="inkbridge-export-annotations" data-inkbridge-export="1">
          \(layersHTML)
        </div>
        <div class="ib-exp-controls" data-inkbridge-export-controls="1">
          <button type="button" class="ib-exp-btn" id="ibExpToggleBtn">隐藏批注</button>
          \(layerPickerHTML)
          <button type="button" class="ib-exp-btn" onclick="window.print()">打印</button>
        </div>
        <script>
        (() => {
          const root = document.getElementById('inkbridge-export-annotations');
          const toggle = document.getElementById('ibExpToggleBtn');
          if (root && toggle) {
            toggle.addEventListener('click', () => {
              const hidden = root.classList.toggle('is-hidden');
              toggle.textContent = hidden ? '显示批注' : '隐藏批注';
            });
          }
          document.querySelectorAll('[data-ib-tape]').forEach((el) => {
            el.addEventListener('click', () => el.classList.toggle('is-revealed'));
          });
          document.querySelectorAll('[data-ib-sticky] .ib-exp-sticky-head').forEach((head) => {
            head.addEventListener('click', () => head.parentElement?.classList.toggle('is-peeled'));
          });
          const sel = document.getElementById('ibExpLayerSelect');
          if (sel && root) {
            sel.addEventListener('change', () => {
              const val = sel.value;
              root.querySelectorAll('.ib-exp-layer').forEach((layer) => {
                layer.style.display = (val === 'all' || layer.dataset.ibLayerIndex === val) ? '' : 'none';
              });
            });
          }
        })();
        </script>
        """
    }

    // MARK: - 相对资源内联

    private static func inlineLocalAssets(in html: String, baseDirectory: URL, bundleRoot: URL) -> String {
        var result = html
        var remainingBudget = 16 * 1024 * 1024
        let canonicalRoot = bundleRoot.standardizedFileURL.path
        let canonicalRootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"

        func resolveLocalFile(_ rawRef: String) -> URL? {
            let trimmed = rawRef.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("http://"),
                  !trimmed.hasPrefix("https://"),
                  !trimmed.hasPrefix("//"),
                  !trimmed.hasPrefix("data:"),
                  !trimmed.hasPrefix("#"),
                  !trimmed.hasPrefix("mailto:"),
                  !trimmed.hasPrefix("javascript:") else { return nil }
            let cleanPath = trimmed.components(separatedBy: CharacterSet(charactersIn: "?#")).first ?? trimmed
            guard !cleanPath.isEmpty else { return nil }
            let candidate = URL(fileURLWithPath: cleanPath, relativeTo: baseDirectory).standardizedFileURL
            guard candidate.path.hasPrefix(canonicalRootPrefix),
                  FileManager.default.fileExists(atPath: candidate.path) else { return nil }
            return candidate
        }

        // 1. 内联本地 <link rel="stylesheet" href="...">
        if let cssRegex = try? NSRegularExpression(
            pattern: #"<link\b[^>]*rel=["']stylesheet["'][^>]*href=["']([^"']+)["'][^>]*>|<link\b[^>]*href=["']([^"']+)["'][^>]*rel=["']stylesheet["'][^>]*>"#,
            options: [.caseInsensitive]
        ) {
            let matches = cssRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                let refRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                guard let fullSwiftRange = Range(match.range, in: result),
                      let refSwiftRange = Range(refRange, in: result) else { continue }
                let ref = String(result[refSwiftRange])
                if ref.lowercased().contains("katex") { continue }
                guard let fileURL = resolveLocalFile(ref),
                      let data = try? Data(contentsOf: fileURL),
                      data.count <= remainingBudget,
                      let cssText = String(data: data, encoding: .utf8) else { continue }
                remainingBudget -= data.count
                let safeCSS = cssText.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
                result.replaceSubrange(fullSwiftRange, with: "<style data-inlined-href=\"\(escapeHTML(ref))\">\n\(safeCSS)\n</style>")
            }
        }

        // 2. 内联本地 <script src="..."></script>
        if let jsRegex = try? NSRegularExpression(
            pattern: #"<script\b[^>]*src=["']([^"']+)["'][^>]*>\s*</script>"#,
            options: [.caseInsensitive]
        ) {
            let matches = jsRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let fullSwiftRange = Range(match.range, in: result),
                      let refSwiftRange = Range(match.range(at: 1), in: result) else { continue }
                let ref = String(result[refSwiftRange])
                if ref.lowercased().contains("katex") { continue }
                guard let fileURL = resolveLocalFile(ref),
                      let data = try? Data(contentsOf: fileURL),
                      data.count <= remainingBudget,
                      let jsText = String(data: data, encoding: .utf8) else { continue }
                remainingBudget -= data.count
                let safeJS = jsText.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
                result.replaceSubrange(fullSwiftRange, with: "<script data-inlined-src=\"\(escapeHTML(ref))\">\n\(safeJS)\n</script>")
            }
        }

        // 3. 内联本地 <img src="...">
        if let imgRegex = try? NSRegularExpression(
            pattern: #"(<img\b[^>]*?\bsrc=["'])([^"']+)(["'])"#,
            options: [.caseInsensitive]
        ) {
            let matches = imgRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let refSwiftRange = Range(match.range(at: 2), in: result) else { continue }
                let ref = String(result[refSwiftRange])
                guard let fileURL = resolveLocalFile(ref),
                      let data = try? Data(contentsOf: fileURL),
                      data.count <= remainingBudget else { continue }
                remainingBudget -= data.count
                let mime = mimeType(for: fileURL.pathExtension.lowercased())
                let dataURI = "data:\(mime);base64,\(data.base64EncodedString())"
                result.replaceSubrange(refSwiftRange, with: dataURI)
            }
        }

        return result
    }

    // MARK: - 辅助工具

    @MainActor
    private static func createPDFData(webView: WKWebView, configuration: WKPDFConfiguration) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            webView.createPDF(configuration: configuration) { result in
                continuation.resume(with: result)
            }
        }
    }

    @MainActor
    private static func measureDocumentSize(in webView: WKWebView, fallbackWidth: CGFloat) async -> CGSize {
        let js = """
        (() => {
          const de = document.documentElement;
          const b = document.body;
          const w = Math.max(de ? de.scrollWidth : 0, b ? b.scrollWidth : 0, window.innerWidth || 0);
          const h = Math.max(de ? de.scrollHeight : 0, b ? b.scrollHeight : 0, window.innerHeight || 0);
          return [w, h];
        })()
        """
        if let arr = try? await webView.evaluateJavaScript(js) as? [Any],
           arr.count == 2,
           let w = (arr[0] as? NSNumber)?.doubleValue,
           let h = (arr[1] as? NSNumber)?.doubleValue,
           w.isFinite, h.isFinite, w > 50, h > 50 {
            return CGSize(width: max(CGFloat(w), fallbackWidth * 0.5), height: CGFloat(h))
        }
        let scrollSize = webView.scrollView.contentSize
        return CGSize(
            width: max(scrollSize.width, webView.bounds.width, fallbackWidth),
            height: max(scrollSize.height, webView.bounds.height, 768)
        )
    }

    private static func resolveLayer(in document: HTMLCoursewareDocument, sceneKey: String) -> HTMLSceneLayerState {
        if sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey {
            return document.globalBlackboardLayer
        }
        return document.layers[sceneKey]
            ?? document.layers[document.activeSceneKey]
            ?? HTMLSceneLayerState(sceneKey: sceneKey)
    }

    private static func decodeDrawing(_ data: Data) -> PKDrawing {
        guard !data.isEmpty else { return PKDrawing() }
        return (try? PKDrawing(data: data)) ?? PKDrawing()
    }

    private static func computeLayerExtent(
        layer: HTMLSceneLayerState,
        drawing: PKDrawing,
        scrollLayout: CoursewareScrollLayout
    ) -> CGRect {
        var box = CGRect.null
        if !drawing.strokes.isEmpty {
            let strokeBounds = drawing.bounds
            if !strokeBounds.isNull && !strokeBounds.isEmpty {
                box = box.union(strokeBounds)
            }
        }
        for tape in layer.tapes {
            box = box.union(scrollLayout.displayed(tape.rect, id: tape.id))
        }
        for note in layer.stickyNotes {
            box = box.union(scrollLayout.displayed(note.rect, id: note.id))
        }
        for tb in layer.textBoxes {
            box = box.union(scrollLayout.displayed(tb.rect, id: tb.id))
        }
        for card in layer.pinnedAICards {
            box = box.union(scrollLayout.displayed(card.rect, id: card.id))
        }
        return box
    }

    private static func injectBeforeClosingBody(_ fragment: String, into html: String) -> String {
        if let range = html.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            var updated = html
            updated.insert(contentsOf: "\n\(fragment)\n", at: range.lowerBound)
            return updated
        }
        return html + "\n" + fragment
    }

    private static func friendlyLayerTitle(_ layer: HTMLSceneLayerState) -> String {
        if layer.sceneKey == HTMLCoursewareDocument.globalBlackboardSceneKey { return "全局黑板层" }
        if layer.sceneKey == HTMLCoursewareDocument.defaultSceneKey { return "主课件批注" }
        if let title = layer.sceneTitle, !title.isEmpty { return title }
        return layer.sceneKey
    }

    private static func px(_ value: CGFloat) -> String {
        String(format: "%.2fpx", value)
    }

    private static func cssRGBA(_ color: InkColor) -> String {
        let r = Int((color.red * 255).rounded())
        let g = Int((color.green * 255).rounded())
        let b = Int((color.blue * 255).rounded())
        return String(format: "rgba(%d,%d,%d,%.3f)", r, g, b, color.alpha)
    }

    private static func tapeBackgroundCSS(for style: TapeStyle) -> String {
        switch style {
        case .classicCream: return "#f5e9c8"
        case .blueprintGrid: return "#d7e8fb"
        case .stripedAmber: return "repeating-linear-gradient(45deg,#fde6a8,#fde6a8 8px,#f7d378 8px,#f7d378 16px)"
        case .slateMinimal: return "#dce3ec"
        case .sageDot: return "#dcecdf"
        }
    }

    private static func tapeBorderCSS(for style: TapeStyle) -> String {
        switch style {
        case .classicCream: return "rgba(181,148,78,0.45)"
        case .blueprintGrid: return "rgba(56,118,199,0.38)"
        case .stripedAmber: return "rgba(198,136,24,0.42)"
        case .slateMinimal: return "rgba(86,104,128,0.36)"
        case .sageDot: return "rgba(74,132,90,0.38)"
        }
    }

    private static func stickyPaletteCSS(for style: StickyNotePaperStyle) -> (bg: String, header: String, border: String) {
        switch style {
        case .warmButter: return ("#fff8d6", "#f8ebae", "rgba(196,164,62,0.40)")
        case .sageMint:   return ("#e8f6ea", "#cfead4", "rgba(82,150,98,0.38)")
        case .skyMist:    return ("#e6f2fd", "#cde3fa", "rgba(76,136,204,0.38)")
        case .blushPeach: return ("#fde8ec", "#f7cfd7", "rgba(198,108,128,0.38)")
        case .ivoryGrid:  return ("#fdfbf4", "#f1ece0", "rgba(148,138,118,0.38)")
        }
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - 离线 KaTeX 运行时内联器（将本地 Bundle katex 打包为单文件离线可用）

enum OfflineKaTeXAssetInliner {
    private static let cacheLock = NSLock()
    private static nonisolated(unsafe) var cachedPayload: (css: String, js: String)?

    static func injectOfflineKaTeX(into html: String) -> String {
        guard let payload = loadBundledKaTeX() else { return html }
        var output = html

        // 1. 移除指向外网 CDN 或相对路径的 KaTeX <link>/<script>，改用完全离线内联版本
        if let linkRegex = try? NSRegularExpression(
            pattern: #"<link\b[^>]*href=["'][^"']*katex[^"']*\.css[^"']*["'][^>]*>"#,
            options: [.caseInsensitive]
        ) {
            output = linkRegex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: ""
            )
        }
        if let scriptRegex = try? NSRegularExpression(
            pattern: #"<script\b[^>]*src=["'][^"']*katex[^"']*\.js[^"']*["'][^>]*>\s*</script>"#,
            options: [.caseInsensitive]
        ) {
            output = scriptRegex.stringByReplacingMatches(
                in: output,
                range: NSRange(output.startIndex..., in: output),
                withTemplate: ""
            )
        }

        let safeCSS = payload.css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        let safeJS = payload.js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let katexBlock = """
        <style id="inkbridge-offline-katex-css" data-inkbridge-katex="offline">
        \(safeCSS)
        </style>
        <script id="inkbridge-offline-katex-js" data-inkbridge-katex="offline">
        \(safeJS)
        </script>
        <script data-inkbridge-katex-boot="1">
        (() => {
          function renderPendingMath() {
            if (typeof window.katex === 'undefined' || typeof window.katex.render !== 'function') return;
            document.querySelectorAll('[data-latex],[data-tex]').forEach((node) => {
              if (node.querySelector('.katex')) return;
              const tex = (node.getAttribute('data-latex') || node.getAttribute('data-tex') || '').trim();
              if (!tex) return;
              const display = node.getAttribute('data-display') === 'true' || node.classList.contains('katex-display');
              try { window.katex.render(tex, node, { displayMode: display, throwOnError: false, strict: 'ignore' }); } catch (_) {}
            });
          }
          if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', renderPendingMath, { once: true });
          } else {
            renderPendingMath();
          }
        })();
        </script>
        """

        if let headClose = output.range(of: "</head>", options: [.caseInsensitive]) {
            output.insert(contentsOf: "\n\(katexBlock)\n", at: headClose.lowerBound)
        } else if let htmlOpen = output.range(of: "<html", options: [.caseInsensitive]),
                  let tagEnd = output[htmlOpen.lowerBound...].range(of: ">") {
            output.insert(contentsOf: "\n<head>\n\(katexBlock)\n</head>\n", at: tagEnd.upperBound)
        } else {
            output = katexBlock + "\n" + output
        }
        return output
    }

    static func locateKaTeXDirectory() -> URL? {
        if let res = Bundle.main.resourceURL?.appending(path: "katex", directoryHint: .isDirectory),
           FileManager.default.fileExists(atPath: res.appending(path: "katex.min.js").path) {
            return res
        }
        for bundle in Bundle.allBundles {
            if let res = bundle.resourceURL?.appending(path: "katex", directoryHint: .isDirectory),
               FileManager.default.fileExists(atPath: res.appending(path: "katex.min.js").path) {
                return res
            }
        }
        // 单元测试或离线开发目录兜底
        let sourceURL = URL(fileURLWithPath: #filePath)
        var probe = sourceURL.deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = probe.appending(path: "vendor/katex", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: candidate.appending(path: "katex.min.js").path) {
                return candidate
            }
            probe = probe.deletingLastPathComponent()
        }
        return nil
    }

    private static func loadBundledKaTeX() -> (css: String, js: String)? {
        cacheLock.lock()
        if let cached = cachedPayload {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let dir = locateKaTeXDirectory(),
              let rawCSS = try? String(contentsOf: dir.appending(path: "katex.min.css"), encoding: .utf8),
              let rawJS = try? String(contentsOf: dir.appending(path: "katex.min.js"), encoding: .utf8) else {
            return nil
        }

        // 将 woff2 字体内联为 data URI，去掉冗余 woff/ttf 回退以控制单文件体积
        var inlinedCSS = rawCSS
        let fontsDir = dir.appending(path: "fonts", directoryHint: .isDirectory)
        if let srcRegex = try? NSRegularExpression(
            pattern: #"src:url\(fonts/([^)]+\.woff2)\) format\("woff2"\)(?:,url\(fonts/[^)]+\) format\("[^"]+"\))*"#
        ) {
            let matches = srcRegex.matches(in: inlinedCSS, range: NSRange(inlinedCSS.startIndex..., in: inlinedCSS)).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: inlinedCSS),
                      let nameRange = Range(match.range(at: 1), in: inlinedCSS) else { continue }
                let fontName = String(inlinedCSS[nameRange])
                let fontURL = fontsDir.appending(path: fontName)
                if let fontData = try? Data(contentsOf: fontURL) {
                    let b64 = fontData.base64EncodedString()
                    inlinedCSS.replaceSubrange(fullRange, with: "src:url(data:font/woff2;base64,\(b64)) format(\"woff2\")")
                }
            }
        }

        let built = (css: inlinedCSS, js: rawJS)
        cacheLock.lock()
        cachedPayload = built
        cacheLock.unlock()
        return built
    }
}

// MARK: - 离屏 WKWebView 宿主（供书架离线导出与测试直接渲染 HTML → PDF）

@MainActor
private final class HeadlessWebViewHost: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var fontSettleContinuation: CheckedContinuation<Void, Never>?
    private var fontSettleTimer: Task<Void, Never>?
    private var isCancelled = false

    init(viewportSize: CGSize) {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        self.webView = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
        self.webView.isOpaque = true
        self.webView.backgroundColor = .white
    }

    func loadFile(entryURL: URL, accessDirectory: URL) async throws {
        try await waitForLoad {
            self.webView.loadFileURL(entryURL, allowingReadAccessTo: accessDirectory)
        }
        try Task.checkCancellation()
        await settleFontsAndLayout()
    }

    func loadHTML(_ html: String, baseURL: URL?) async throws {
        try await waitForLoad {
            self.webView.loadHTMLString(html, baseURL: baseURL)
        }
        try Task.checkCancellation()
        await settleFontsAndLayout()
    }

    func teardown() {
        timeoutTask?.cancel()
        timeoutTask = nil
        fontSettleTimer?.cancel()
        fontSettleTimer = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(throwing: CancellationError())
        }
        if let pendingFont = fontSettleContinuation {
            fontSettleContinuation = nil
            pendingFont.resume()
        }
    }

    private func waitForLoad(_ start: @escaping @MainActor () -> Void) async throws {
        try Task.checkCancellation()
        isCancelled = false
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if self.isCancelled || Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.continuation = cont
                start()
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(8))
                    guard let self, let pending = self.continuation else { return }
                    self.continuation = nil
                    pending.resume(returning: ())
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCancelled = true
                self.timeoutTask?.cancel()
                self.timeoutTask = nil
                self.webView.stopLoading()
                if let pending = self.continuation {
                    self.continuation = nil
                    pending.resume(throwing: CancellationError())
                }
            }
        }
    }

    private func settleFontsAndLayout() async {
        guard !Task.isCancelled else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    cont.resume()
                    return
                }
                self.fontSettleContinuation = cont
                self.fontSettleTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    self?.finishFontSettle()
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = try? await self.webView.callAsyncJavaScript(
                        "if (document.fonts && document.fonts.ready) { await document.fonts.ready; } return true;",
                        arguments: [:],
                        in: nil,
                        in: .page
                    )
                    self.finishFontSettle()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishFontSettle()
            }
        }
        guard !Task.isCancelled else { return }
        try? await Task.sleep(for: .milliseconds(120))
    }

    private func finishFontSettle() {
        fontSettleTimer?.cancel()
        fontSettleTimer = nil
        if let pending = fontSettleContinuation {
            fontSettleContinuation = nil
            pending.resume()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(returning: ())
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishWithError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishWithError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishWithError(HTMLCoursewareExportError.pdfGenerationFailed("网页渲染进程意外中断，请重试。"))
    }

    private func finishWithError(_ error: Error) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(throwing: error)
        }
    }
}
