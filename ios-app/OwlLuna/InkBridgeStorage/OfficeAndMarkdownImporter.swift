import Compression
import CoreGraphics
import Foundation
import InkBridgeKit
import PDFKit
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - OfficeAndMarkdownImporter（Word / Excel / PPT / Markdown / CSV / TXT / RTF 100% 离线双引擎 PDF 转换与导入器）

enum OfficeImportError: LocalizedError {
    case unreadableFile(String)
    case emptyDocument(String)
    case pdfGenerationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let name):
            return "无法读取文件「\(name)」，请确认文件完整且未加密。"
        case .emptyDocument(let name):
            return "文件「\(name)」不包含可显示的内容。"
        case .pdfGenerationFailed(let detail):
            return "文档转换为 PDF 失败：\(detail)"
        }
    }
}

/// 离线双引擎文档导入转换器：
/// - 引擎 A（离屏 `WKWebView` QuickLook / 离线 HTML + `UIPrintPageRenderer`）：原生高保真渲染 Word / Excel / PPT / RTF，并将 Markdown / CSV / TXT 排版为精美 HTML 输出矢量分页 PDF；
/// - 引擎 B（纯 Swift OOXML ZIP + XML / Markdown / CSV / RTF 确定性兜底引擎）：零外部依赖离线解析 `.docx` / `.xlsx` / `.pptx` / `.md` / `.csv` / `.rtf` / `.txt` 并用 `UIGraphicsPDFRenderer` 直接绘制清晰多页矢量 PDF。
enum OfficeAndMarkdownImporter {

    enum EngineKind: String, Sendable {
        case webKitPrint
        case nativeOOXMLFallback
        case imageDirect
    }

    struct ConvertedPDFResult: Sendable {
        let pdfURL: URL
        let tempDirectoryURL: URL
        let title: String
        let pageCount: Int
        let engine: EngineKind
        let extractedText: String

        func cleanup() {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
    }

    // MARK: - 扩展名分类与 UTType 清单

    static let wordExtensions: Set<String> = ["docx", "doc", "rtf"]
    static let excelExtensions: Set<String> = ["xlsx", "xls", "csv", "tsv"]
    static let pptExtensions: Set<String> = ["pptx", "ppt"]
    static let markdownExtensions: Set<String> = ["md", "markdown"]
    static let plainTextExtensions: Set<String> = ["txt"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "bmp", "tiff", "tif", "gif"]

    static let officeAndMarkdownExtensions: Set<String> = wordExtensions
        .union(excelExtensions)
        .union(pptExtensions)
        .union(markdownExtensions)
        .union(plainTextExtensions)

    static let allConvertibleExtensions: Set<String> = officeAndMarkdownExtensions.union(imageExtensions)

    static func isOfficeOrMarkdown(_ url: URL) -> Bool {
        officeAndMarkdownExtensions.contains(url.pathExtension.lowercased())
    }

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    static func isConvertibleToPDF(_ url: URL) -> Bool {
        allConvertibleExtensions.contains(url.pathExtension.lowercased())
    }

    static func isPresentation(_ ext: String) -> Bool {
        pptExtensions.contains(ext.lowercased())
    }

    /// 书架统一文件导入支持的全部 `UTType`（包含 PDF / HTML / ZIP / OwlLuna / Word / Excel / PPT / MD / TXT / CSV / RTF / 图片及通用兜底，杜绝文件选择器灰显）。
    static var supportedImportContentTypes: [UTType] {
        var list: [UTType] = [
            .pdf,
            .html,
            .zip,
            .plainText,
            .utf8PlainText,
            .rtf,
            .commaSeparatedText,
            .tabSeparatedText,
            .image,
            .png,
            .jpeg,
            .heic
        ]
        list.append(contentsOf: NotebookFile.importContentTypes)
        let explicitIdentifiers = [
            "org.openxmlformats.wordprocessingml.document",
            "org.openxmlformats.spreadsheetml.sheet",
            "org.openxmlformats.presentationml.presentation",
            "com.microsoft.word.doc",
            "com.microsoft.excel.xls",
            "com.microsoft.powerpoint.ppt",
            "net.daringfireball.markdown",
            "public.markdown"
        ]
        for identifier in explicitIdentifiers {
            if let ut = UTType(identifier) {
                list.append(ut)
            }
        }
        let extensions = [
            "docx", "doc", "rtf",
            "xlsx", "xls", "csv", "tsv",
            "pptx", "ppt",
            "md", "markdown", "txt",
            "html", "htm", "zip", "pdf"
        ]
        for ext in extensions {
            if let ut = UTType(filenameExtension: ext) {
                list.append(ut)
            }
        }
        // 加入通用兜底，彻底防止第三方网盘或未注册扩展名在系统文件选择器中变灰
        list.append(.data)
        list.append(.item)
        return deduplicated(list)
    }

    /// AI 实时答疑台文件导入支持的全部 `UTType`（涵盖 PDF / Word / Excel / PPT / MD / TXT / CSV / RTF / HTML / 图片及通用兜底）。
    static var qaSupportedImportContentTypes: [UTType] {
        supportedImportContentTypes
    }

    private static func deduplicated(_ types: [UTType]) -> [UTType] {
        var seen = Set<String>()
        var result: [UTType] = []
        result.reserveCapacity(types.count)
        for t in types {
            if seen.insert(t.identifier).inserted {
                result.append(t)
            }
        }
        return result
    }

    // MARK: - 主转换入口（双引擎离线转换）

    /// 将本地 Word / Excel / PPT / Markdown / CSV / TXT / RTF / 图片离线转换为矢量 PDF。
    /// 调用方使用完 `result.pdfURL` 后可调用 `result.cleanup()` 释放临时目录。
    static func convertToPDF(
        sourceURL: URL,
        title: String? = nil,
        preferNativeFallbackOnly: Bool = false
    ) async throws -> ConvertedPDFResult {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        let rawTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : sourceURL.deletingPathExtension().lastPathComponent
        let cleanTitle = rawTitle.isEmpty ? "导入文档" : rawTitle

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-office-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        do {
            let safeSourceName = "source.\(ext.isEmpty ? "bin" : ext)"
            let localCopyURL = tempDir.appendingPathComponent(safeSourceName)
            let rawData: Data
            do {
                rawData = try Data(contentsOf: sourceURL)
                try rawData.write(to: localCopyURL, options: .atomic)
            } catch {
                throw OfficeImportError.unreadableFile(sourceURL.lastPathComponent)
            }

            guard !rawData.isEmpty else {
                throw OfficeImportError.emptyDocument(sourceURL.lastPathComponent)
            }

            let outPDFURL = tempDir.appendingPathComponent("\(NotebookExporter.fileName(cleanTitle, extension: "pdf"))")

            // 图片文件：直接高清晰度无损封装为 PDF
            if imageExtensions.contains(ext) {
                let pageCount = try renderImageToPDF(data: rawData, outputURL: outPDFURL, title: cleanTitle)
                InkBridgeDiagnosticLogger.shared.log(.shelf, action: "import.office.imagePDF", detail: "ext=\(ext) pages=\(pageCount)")
                return ConvertedPDFResult(
                    pdfURL: outPDFURL,
                    tempDirectoryURL: tempDir,
                    title: cleanTitle,
                    pageCount: pageCount,
                    engine: .imageDirect,
                    extractedText: ""
                )
            }

            // 先在后台提取结构化文本，供引擎 B 与 AI 答疑共享
            let structured = await Task.detached(priority: .userInitiated) {
                extractStructuredDocument(data: rawData, ext: ext, title: cleanTitle)
            }.value

            // 引擎 A：离屏 WebKit QuickLook / 离线 HTML + UIPrintPageRenderer
            if !preferNativeFallbackOnly {
                let paperSize = isPresentation(ext)
                    ? CGSize(width: 960, height: 540)   // PPT 横向 16:9
                    : CGSize(width: 595.28, height: 841.89) // Word / Excel / MD 标准 A4
                let webKitResult = await tryWebKitRenderToPDF(
                    localFileURL: localCopyURL,
                    tempDir: tempDir,
                    ext: ext,
                    title: cleanTitle,
                    rawData: rawData,
                    structured: structured,
                    paperSize: paperSize,
                    outputURL: outPDFURL
                )
                if let pages = webKitResult, pages > 0 {
                    InkBridgeDiagnosticLogger.shared.log(.shelf, action: "import.office.webKitPDF", detail: "ext=\(ext) pages=\(pages)")
                    return ConvertedPDFResult(
                        pdfURL: outPDFURL,
                        tempDirectoryURL: tempDir,
                        title: cleanTitle,
                        pageCount: pages,
                        engine: .webKitPrint,
                        extractedText: structured.plainTextSummary
                    )
                }
            }

            // 引擎 B：纯 Swift OOXML ZIP XML + Markdown / CSV / RTF 确定性矢量 PDF 兜底
            let fallbackPages = try await Task.detached(priority: .userInitiated) {
                try renderStructuredDocumentToPDF(
                    structured,
                    ext: ext,
                    outputURL: outPDFURL
                )
            }.value

            guard fallbackPages > 0 else {
                throw OfficeImportError.pdfGenerationFailed("未能生成有效 PDF 页面。")
            }
            InkBridgeDiagnosticLogger.shared.log(.shelf, action: "import.office.fallbackPDF", detail: "ext=\(ext) pages=\(fallbackPages)")
            return ConvertedPDFResult(
                pdfURL: outPDFURL,
                tempDirectoryURL: tempDir,
                title: cleanTitle,
                pageCount: fallbackPages,
                engine: .nativeOOXMLFallback,
                extractedText: structured.plainTextSummary
            )
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    /// 快速提取任意 Office / Markdown / CSV / RTF / TXT 文档的可读纯文本（供 AI 实时答疑或摘要检索）。
    static func extractReadableText(from sourceURL: URL) async -> String {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let ext = sourceURL.pathExtension.lowercased()
        let title = sourceURL.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: sourceURL), !data.isEmpty else { return "" }
        return await Task.detached(priority: .userInitiated) {
            extractStructuredDocument(data: data, ext: ext, title: title).plainTextSummary
        }.value
    }

    // MARK: - 结构化文档中间表示

    struct StructuredDocument: Sendable {
        enum Block: Sendable {
            case heading(level: Int, text: String)
            case paragraph(String)
            case bullet(String)
            case code(String)
            case table(headers: [String], rows: [[String]])
            case slideBreak(index: Int, title: String)
            case sheetHeader(String)
            case divider
        }

        var title: String
        var subtitle: String?
        var isPresentation: Bool = false
        var blocks: [Block]

        var plainTextSummary: String {
            var lines: [String] = []
            for block in blocks {
                switch block {
                case .heading(_, let text):
                    lines.append(text)
                case .paragraph(let text):
                    lines.append(text)
                case .bullet(let text):
                    lines.append("• \(text)")
                case .code(let text):
                    lines.append(text)
                case .table(let headers, let rows):
                    if !headers.isEmpty { lines.append(headers.joined(separator: " | ")) }
                    for row in rows { lines.append(row.joined(separator: " | ")) }
                case .slideBreak(let idx, let title):
                    lines.append("第 \(idx) 页 \(title)")
                case .sheetHeader(let name):
                    lines.append("【工作表】\(name)")
                case .divider:
                    break
                }
            }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - 引擎 A：离屏 WebKit QuickLook / 离线 HTML -> UIPrintPageRenderer 矢量 PDF

    @MainActor
    private static func tryWebKitRenderToPDF(
        localFileURL: URL,
        tempDir: URL,
        ext: String,
        title: String,
        rawData: Data,
        structured: StructuredDocument,
        paperSize: CGSize,
        outputURL: URL
    ) async -> Int? {
        let host = OfficeHeadlessWebKitHost(viewportSize: paperSize)
        defer { host.teardown() }

        let loadedOK: Bool
        if markdownExtensions.contains(ext) || plainTextExtensions.contains(ext) || ext == "csv" || ext == "tsv" {
            let html = buildStyledOfflineHTML(from: structured, ext: ext)
            loadedOK = await host.loadHTML(html, timeoutSeconds: 5.0)
        } else {
            // Word (.docx/.doc/.rtf)、Excel (.xlsx/.xls)、PPT (.pptx/.ppt) 走 iPadOS 原生 WebKit QuickLook 渲染
            loadedOK = await host.loadFile(localFileURL, readAccess: tempDir, timeoutSeconds: 6.5)
        }

        guard loadedOK else { return nil }

        // 使用 UIPrintPageRenderer 输出矢量多页 PDF
        let renderer = OfficePrintPageRenderer(paperSize: paperSize, isPresentation: isPresentation(ext))
        let formatter = host.webView.viewPrintFormatter()
        formatter.perPageContentInsets = isPresentation(ext)
            ? UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            : UIEdgeInsets(top: 32, left: 32, bottom: 32, right: 32)
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))

        let pageCount = renderer.numberOfPages
        guard pageCount > 0 else { return nil }

        let pdfData = NSMutableData()
        UIGraphicsBeginPDFContextToData(pdfData, renderer.paperRect, [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "InkBridge"
        ])
        for index in 0..<pageCount {
            UIGraphicsBeginPDFPageWithInfo(renderer.paperRect, nil)
            renderer.drawPage(at: index, in: renderer.paperRect)
        }
        UIGraphicsEndPDFContext()

        guard pdfData.length > 400 else { return nil }
        do {
            try (pdfData as Data).write(to: outputURL, options: .atomic)
            guard let doc = PDFDocument(url: outputURL), doc.pageCount > 0 else {
                try? FileManager.default.removeItem(at: outputURL)
                return nil
            }
            // 对于 OOXML 文档：若引擎 B 明确抽出了非空正文但 WebKit 产出的 PDF 文字为空且体积过小，说明 QuickLook 未渲染出正文，主动回退至引擎 B
            if (ext == "docx" || ext == "xlsx" || ext == "pptx"),
               !structured.plainTextSummary.isEmpty {
                let pdfText = (doc.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if pdfText.isEmpty && pdfData.length < 3_000 {
                    try? FileManager.default.removeItem(at: outputURL)
                    return nil
                }
            }
            return doc.pageCount
        } catch {
            return nil
        }
    }

    // MARK: - 离线精致 HTML 构造（用于 Markdown / CSV / TSV / TXT 高保真排版）

    private static func buildStyledOfflineHTML(from doc: StructuredDocument, ext: String) -> String {
        var bodyHTML = ""
        bodyHTML += "<header class=\"doc-head\"><h1>\(escapeHTML(doc.title))</h1>"
        if let sub = doc.subtitle, !sub.isEmpty {
            bodyHTML += "<div class=\"doc-sub\">\(escapeHTML(sub))</div>"
        }
        bodyHTML += "</header>"

        for block in doc.blocks {
            switch block {
            case .heading(let level, let text):
                let tag = "h\(min(max(level, 1), 6))"
                bodyHTML += "<\(tag)>\(renderInlineMarkdownHTML(text))</\(tag)>"
            case .paragraph(let text):
                bodyHTML += "<p>\(renderInlineMarkdownHTML(text))</p>"
            case .bullet(let text):
                bodyHTML += "<div class=\"bullet\"><span class=\"dot\"></span><span>\(renderInlineMarkdownHTML(text))</span></div>"
            case .code(let code):
                bodyHTML += "<pre><code>\(escapeHTML(code))</code></pre>"
            case .table(let headers, let rows):
                bodyHTML += "<div class=\"tbl-wrap\"><table>"
                if !headers.isEmpty {
                    bodyHTML += "<thead><tr>"
                    for h in headers {
                        bodyHTML += "<th>\(escapeHTML(h))</th>"
                    }
                    bodyHTML += "</tr></thead>"
                }
                bodyHTML += "<tbody>"
                for row in rows {
                    bodyHTML += "<tr>"
                    for cell in row {
                        bodyHTML += "<td>\(escapeHTML(cell))</td>"
                    }
                    bodyHTML += "</tr>"
                }
                bodyHTML += "</tbody></table></div>"
            case .slideBreak(let idx, let slideTitle):
                bodyHTML += "<h2 class=\"slide-head\">第 \(idx) 页 · \(escapeHTML(slideTitle))</h2>"
            case .sheetHeader(let name):
                bodyHTML += "<h2 class=\"sheet-head\">工作表：\(escapeHTML(name))</h2>"
            case .divider:
                bodyHTML += "<hr />"
            }
        }

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <style>
          * { box-sizing: border-box; }
          body {
            margin: 0;
            padding: 8px 4px 20px 4px;
            background: #FFFFFF;
            color: #1C1E22;
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
            font-size: 13px;
            line-height: 1.68;
            word-break: break-word;
          }
          .doc-head {
            border-bottom: 1.5px solid #E4E2DC;
            padding-bottom: 10px;
            margin-bottom: 16px;
          }
          .doc-head h1 {
            margin: 0;
            font-size: 20px;
            font-weight: 700;
            color: #14161A;
          }
          .doc-sub {
            margin-top: 4px;
            font-size: 11px;
            color: #6B7280;
          }
          h1 { font-size: 18px; margin: 18px 0 8px; }
          h2 { font-size: 15.5px; margin: 16px 0 7px; color: #1E3A5F; }
          h3 { font-size: 14px; margin: 13px 0 6px; }
          h4, h5, h6 { font-size: 13px; margin: 10px 0 4px; }
          p { margin: 0 0 9px; }
          .bullet {
            display: flex;
            align-items: flex-start;
            gap: 8px;
            margin: 0 0 6px 4px;
          }
          .bullet .dot {
            width: 5px;
            height: 5px;
            border-radius: 50%;
            background: #1E78FF;
            margin-top: 8px;
            flex: 0 0 5px;
          }
          code {
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 11.5px;
            background: #F4F5F7;
            padding: 1px 4px;
            border-radius: 4px;
          }
          pre {
            background: #F6F7F9;
            border: 1px solid #E4E6EB;
            border-radius: 8px;
            padding: 10px 12px;
            overflow-x: auto;
            white-space: pre-wrap;
            margin: 8px 0 12px;
            page-break-inside: avoid;
          }
          pre code { background: none; padding: 0; font-size: 11px; line-height: 1.5; }
          .tbl-wrap { margin: 10px 0 14px; }
          table {
            width: 100%;
            border-collapse: collapse;
            font-size: 11.5px;
          }
          th, td {
            border: 1px solid #D8DCE3;
            padding: 5px 8px;
            text-align: left;
            vertical-align: top;
          }
          thead th {
            background: #F3F5F8;
            font-weight: 600;
            color: #1C1E22;
          }
          tbody tr:nth-child(even) { background: #FAFBFD; }
          hr { border: none; border-top: 1px solid #E4E2DC; margin: 14px 0; }
        </style>
        </head>
        <body>\(bodyHTML)</body>
        </html>
        """
    }

    private static func renderInlineMarkdownHTML(_ raw: String) -> String {
        var s = escapeHTML(raw)
        if let codeRe = try? NSRegularExpression(pattern: #"`([^`]+)`"#) {
            s = codeRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "<code>$1</code>")
        }
        if let boldRe = try? NSRegularExpression(pattern: #"\*\*([^*]+)\*\*"#) {
            s = boldRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "<strong>$1</strong>")
        }
        if let italicRe = try? NSRegularExpression(pattern: #"(?<!\*)\*([^*]+)\*(?!\*)"#) {
            s = italicRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "<em>$1</em>")
        }
        return s
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - 结构化文档提取器（纯 Swift 离线解析 OOXML / RTF / Markdown / CSV / TXT）

    static func extractStructuredDocument(data: Data, ext: String, title: String) -> StructuredDocument {
        let lower = ext.lowercased()
        switch lower {
        case "docx":
            return parseDOCX(data: data, title: title)
        case "xlsx":
            return parseXLSX(data: data, title: title)
        case "pptx":
            return parsePPTX(data: data, title: title)
        case "csv":
            return parseDelimitedText(data: data, delimiter: ",", title: title, subtitle: "CSV 表格")
        case "tsv":
            return parseDelimitedText(data: data, delimiter: "\t", title: title, subtitle: "TSV 表格")
        case "md", "markdown":
            return parseMarkdown(text: decodeText(data), title: title)
        case "rtf":
            return parseRTF(data: data, title: title)
        case "txt":
            return parsePlainText(text: decodeText(data), title: title)
        case "doc", "xls", "ppt":
            return parseLegacyBinaryOffice(data: data, ext: lower, title: title)
        default:
            return parsePlainText(text: decodeText(data), title: title)
        }
    }

    private static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gb = String(data: data, encoding: gbEncoding) { return gb }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: .docx 解析（word/document.xml）

    private static func parseDOCX(data: Data, title: String) -> StructuredDocument {
        guard let zip = PureSwiftZIPReader(data: data),
              let xmlData = zip.extractEntry(named: "word/document.xml"),
              let xml = String(data: xmlData, encoding: .utf8) else {
            return StructuredDocument(
                title: title,
                subtitle: "Word 文档",
                blocks: [.paragraph("未能从该 Word 文档中解析出正文节点，请检查文件是否完整。")]
            )
        }

        var blocks: [StructuredDocument.Block] = []
        // 按出现顺序提取表格 <w:tbl> 与顶级段落 <w:p>
        let bodyContent = extractFirstInnerXML(tag: "w:body", in: xml) ?? xml
        let topTokens = scanTopLevelWordElements(in: bodyContent)
        for token in topTokens {
            switch token {
            case .table(let tblXML):
                let parsedRows = parseWordTable(tblXML)
                if let first = parsedRows.first, !first.isEmpty {
                    let bodyRows = Array(parsedRows.dropFirst())
                    blocks.append(.table(headers: first, rows: bodyRows))
                }
            case .paragraph(let pXML):
                let text = extractXMLTextNodes(tag: "w:t", in: pXML, lineBreakTag: "w:br")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let headingLevel = detectWordHeadingLevel(in: pXML) {
                    blocks.append(.heading(level: headingLevel, text: text))
                } else if pXML.contains("<w:numPr") {
                    blocks.append(.bullet(text))
                } else {
                    blocks.append(.paragraph(text))
                }
            }
        }

        if blocks.isEmpty {
            let fallbackText = extractXMLTextNodes(tag: "w:t", in: xml, lineBreakTag: "w:br")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !fallbackText.isEmpty {
                blocks.append(.paragraph(fallbackText))
            } else {
                blocks.append(.paragraph("（该 Word 文档正文为空）"))
            }
        }
        return StructuredDocument(title: title, subtitle: "Word 文档（.docx）", blocks: blocks)
    }

    private enum WordElementToken {
        case paragraph(String)
        case table(String)
    }

    private static func scanTopLevelWordElements(in body: String) -> [WordElementToken] {
        var result: [WordElementToken] = []
        var cursor = body.startIndex
        while cursor < body.endIndex {
            let nextP = body.range(of: "<w:p", range: cursor..<body.endIndex)
            let nextTbl = body.range(of: "<w:tbl", range: cursor..<body.endIndex)
            let pickTbl: Bool
            let startIdx: String.Index
            switch (nextP, nextTbl) {
            case (nil, nil):
                return result
            case (let p?, nil):
                pickTbl = false
                startIdx = p.lowerBound
            case (nil, let t?):
                pickTbl = true
                startIdx = t.lowerBound
            case (let p?, let t?):
                if t.lowerBound < p.lowerBound {
                    pickTbl = true
                    startIdx = t.lowerBound
                } else {
                    pickTbl = false
                    startIdx = p.lowerBound
                }
            }

            if pickTbl {
                // 确保是 <w:tbl> 或 <w:tbl ...> 而不是 <w:tblPr>
                let afterTag = body.index(startIdx, offsetBy: 6, limitedBy: body.endIndex) ?? body.endIndex
                if afterTag < body.endIndex, let ch = body[afterTag...].first, ch != ">" && ch != " " && ch != "/" {
                    cursor = afterTag
                    continue
                }
                guard let close = body.range(of: "</w:tbl>", range: startIdx..<body.endIndex) else { break }
                result.append(.table(String(body[startIdx..<close.upperBound])))
                cursor = close.upperBound
            } else {
                let afterTag = body.index(startIdx, offsetBy: 4, limitedBy: body.endIndex) ?? body.endIndex
                if afterTag < body.endIndex, let ch = body[afterTag...].first, ch != ">" && ch != " " && ch != "/" {
                    cursor = afterTag
                    continue
                }
                if let selfClose = body.range(of: "/>", range: startIdx..<body.endIndex),
                   let tagEnd = body.range(of: ">", range: startIdx..<body.endIndex),
                   selfClose.upperBound == tagEnd.upperBound {
                    cursor = selfClose.upperBound
                    continue
                }
                guard let close = body.range(of: "</w:p>", range: startIdx..<body.endIndex) else { break }
                result.append(.paragraph(String(body[startIdx..<close.upperBound])))
                cursor = close.upperBound
            }
        }
        return result
    }

    private static func parseWordTable(_ tblXML: String) -> [[String]] {
        var rows: [[String]] = []
        for trXML in extractAllElements(tag: "w:tr", in: tblXML) {
            var cells: [String] = []
            for tcXML in extractAllElements(tag: "w:tc", in: trXML) {
                let paras = extractAllElements(tag: "w:p", in: tcXML)
                    .map { extractXMLTextNodes(tag: "w:t", in: $0, lineBreakTag: "w:br").trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                cells.append(paras.joined(separator: "\n"))
            }
            if !cells.isEmpty {
                rows.append(cells)
            }
        }
        return rows
    }

    private static func detectWordHeadingLevel(in pXML: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: #"<w:pStyle\b[^>]*w:val=["']([^"']+)["']"#),
              let match = re.firstMatch(in: pXML, range: NSRange(pXML.startIndex..., in: pXML)),
              let range = Range(match.range(at: 1), in: pXML) else { return nil }
        let styleVal = String(pXML[range]).lowercased()
        if styleVal.contains("title") { return 1 }
        if styleVal.contains("heading") || styleVal.hasPrefix("h") || styleVal.contains("标题") {
            let digits = styleVal.filter(\.isNumber)
            if let lv = Int(digits), (1...6).contains(lv) { return lv }
            return 2
        }
        return nil
    }

    // MARK: .xlsx 解析（xl/workbook.xml + xl/sharedStrings.xml + xl/worksheets/sheet*.xml）

    private static func parseXLSX(data: Data, title: String) -> StructuredDocument {
        guard let zip = PureSwiftZIPReader(data: data) else {
            return StructuredDocument(
                title: title,
                subtitle: "Excel 表格",
                blocks: [.paragraph("未能解压该 Excel 文件，请确认文件完整。")]
            )
        }

        // 1. 解析共享字符串表
        var sharedStrings: [String] = []
        if let ssData = zip.extractEntry(named: "xl/sharedStrings.xml"),
           let ssXML = String(data: ssData, encoding: .utf8) {
            for si in extractAllElements(tag: "si", in: ssXML) {
                sharedStrings.append(extractXMLTextNodes(tag: "t", in: si, lineBreakTag: nil))
            }
        }

        // 2. 解析工作表名称
        var sheetNames: [String] = []
        if let wbData = zip.extractEntry(named: "xl/workbook.xml"),
           let wbXML = String(data: wbData, encoding: .utf8),
           let re = try? NSRegularExpression(pattern: #"<sheet\b[^>]*\bname=["']([^"']+)["']"#) {
            for m in re.matches(in: wbXML, range: NSRange(wbXML.startIndex..., in: wbXML)) {
                if let r = Range(m.range(at: 1), in: wbXML) {
                    sheetNames.append(decodeXMLEntities(String(wbXML[r])))
                }
            }
        }

        // 3. 按序号排序读取 xl/worksheets/sheet*.xml
        let sheetEntries = zip.entryNames
            .filter { $0.lowercased().hasPrefix("xl/worksheets/sheet") && $0.lowercased().hasSuffix(".xml") }
            .sorted { numericSheetIndex($0) < numericSheetIndex($1) }

        var blocks: [StructuredDocument.Block] = []
        for (idx, entryName) in sheetEntries.enumerated() {
            guard let sheetData = zip.extractEntry(named: entryName),
                  let sheetXML = String(data: sheetData, encoding: .utf8) else { continue }
            let displayName = idx < sheetNames.count ? sheetNames[idx] : "工作表 \(idx + 1)"
            let matrix = parseWorksheetMatrix(sheetXML, sharedStrings: sharedStrings)
            guard !matrix.isEmpty else { continue }
            blocks.append(.sheetHeader(displayName))
            let headers = matrix[0]
            let rows = Array(matrix.dropFirst().prefix(500))
            blocks.append(.table(headers: headers, rows: rows))
        }

        if blocks.isEmpty {
            blocks.append(.paragraph("（该 Excel 工作簿不包含单元格数据）"))
        }
        return StructuredDocument(title: title, subtitle: "Excel 工作簿（.xlsx）", blocks: blocks)
    }

    private static func numericSheetIndex(_ path: String) -> Int {
        let digits = (path as NSString).lastPathComponent.filter(\.isNumber)
        return Int(digits) ?? 0
    }

    private static func parseWorksheetMatrix(_ xml: String, sharedStrings: [String]) -> [[String]] {
        var rawRows: [[Int: String]] = []
        var maxCol = 0

        let cellRe = try? NSRegularExpression(pattern: #"<c\b([^>]*)>([\s\S]*?)</c>"#)
        let refRe = try? NSRegularExpression(pattern: #"\br=["']([A-Za-z]+)\d+["']"#)
        let typeRe = try? NSRegularExpression(pattern: #"\bt=["']([^"']+)["']"#)

        for rowXML in extractAllElements(tag: "row", in: xml) {
            guard let cellRe else { continue }
            var rowMap: [Int: String] = [:]
            var autoCol = 0
            let nsRange = NSRange(rowXML.startIndex..., in: rowXML)
            for m in cellRe.matches(in: rowXML, range: nsRange) {
                guard let attrRange = Range(m.range(at: 1), in: rowXML),
                      let bodyRange = Range(m.range(at: 2), in: rowXML) else { continue }
                let attrs = String(rowXML[attrRange])
                let body = String(rowXML[bodyRange])

                let colIdx: Int
                if let refRe,
                   let rm = refRe.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                   let cr = Range(rm.range(at: 1), in: attrs) {
                    colIdx = columnLettersToIndex(String(attrs[cr]))
                } else {
                    colIdx = autoCol
                }
                autoCol = colIdx + 1

                var cellType = ""
                if let typeRe,
                   let tm = typeRe.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
                   let tr = Range(tm.range(at: 1), in: attrs) {
                    cellType = String(attrs[tr])
                }

                var value = ""
                if cellType == "s" {
                    if let vText = extractFirstInnerXML(tag: "v", in: body)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       let sIdx = Int(vText), sharedStrings.indices.contains(sIdx) {
                        value = sharedStrings[sIdx]
                    }
                } else if cellType == "inlineStr" {
                    value = extractXMLTextNodes(tag: "t", in: body, lineBreakTag: nil)
                } else if cellType == "b" {
                    let vText = extractFirstInnerXML(tag: "v", in: body)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    value = (vText == "1") ? "TRUE" : "FALSE"
                } else if let vText = extractFirstInnerXML(tag: "v", in: body) {
                    value = decodeXMLEntities(vText.trimmingCharacters(in: .whitespacesAndNewlines))
                }

                if !value.isEmpty {
                    rowMap[colIdx] = value
                    maxCol = max(maxCol, colIdx + 1)
                }
            }
            if !rowMap.isEmpty {
                rawRows.append(rowMap)
            }
        }

        let clampedCols = min(max(maxCol, 1), 24)
        return rawRows.map { rowMap in
            (0..<clampedCols).map { rowMap[$0] ?? "" }
        }
    }

    private static func columnLettersToIndex(_ letters: String) -> Int {
        var result = 0
        for ch in letters.uppercased().utf8 {
            if ch >= 65 && ch <= 90 {
                result = result * 26 + Int(ch - 64)
            }
        }
        return max(0, result - 1)
    }

    // MARK: .pptx 解析（ppt/slides/slide*.xml + notesSlides）

    private static func parsePPTX(data: Data, title: String) -> StructuredDocument {
        guard let zip = PureSwiftZIPReader(data: data) else {
            return StructuredDocument(
                title: title,
                subtitle: "PPT 演示文稿",
                isPresentation: true,
                blocks: [.slideBreak(index: 1, title: title), .paragraph("未能解压该演示文稿，请确认文件完整。")]
            )
        }

        let slideEntries = zip.entryNames
            .filter {
                let lower = $0.lowercased()
                return lower.hasPrefix("ppt/slides/slide") && lower.hasSuffix(".xml") && !lower.contains("_rels")
            }
            .sorted { numericSheetIndex($0) < numericSheetIndex($1) }

        var blocks: [StructuredDocument.Block] = []
        for (idx, entry) in slideEntries.enumerated() {
            guard let slideData = zip.extractEntry(named: entry),
                  let slideXML = String(data: slideData, encoding: .utf8) else { continue }
            let paragraphs = extractAllElements(tag: "a:p", in: slideXML)
                .map { extractXMLTextNodes(tag: "a:t", in: $0, lineBreakTag: "a:br").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let slideTitle = paragraphs.first ?? "幻灯片 \(idx + 1)"
            blocks.append(.slideBreak(index: idx + 1, title: slideTitle))
            for line in paragraphs.dropFirst() {
                blocks.append(.bullet(line))
            }
            // 读取对应演讲者备注（如存在）
            let slideNum = numericSheetIndex(entry)
            let notesPath = "ppt/notesSlides/notesSlide\(slideNum).xml"
            if let noteData = zip.extractEntry(named: notesPath),
               let noteXML = String(data: noteData, encoding: .utf8) {
                let noteText = extractAllElements(tag: "a:p", in: noteXML)
                    .map { extractXMLTextNodes(tag: "a:t", in: $0, lineBreakTag: "a:br").trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && Int($0) == nil }
                    .joined(separator: " ")
                if !noteText.isEmpty {
                    blocks.append(.paragraph("备注：\(noteText)"))
                }
            }
        }

        if blocks.isEmpty {
            blocks.append(.slideBreak(index: 1, title: title))
            blocks.append(.paragraph("（该演示文稿未包含可提取文本）"))
        }
        return StructuredDocument(
            title: title,
            subtitle: "PPT 演示文稿（共 \(max(slideEntries.count, 1)) 页）",
            isPresentation: true,
            blocks: blocks
        )
    }

    // MARK: Markdown / CSV / RTF / TXT / 旧版二进制 Office 解析

    private static func parseMarkdown(text: String, title: String) -> StructuredDocument {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [StructuredDocument.Block] = []
        var i = 0
        var inCodeFence = false
        var codeBuffer: [String] = []
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            let joined = paragraphBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraphBuffer.removeAll()
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                if inCodeFence {
                    blocks.append(.code(codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                i += 1
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                i += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.divider)
                i += 1
                continue
            }

            // 标题 # ...
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                    flushParagraph()
                    let headingText = String(trimmed.dropFirst(hashes + 1)).trimmingCharacters(in: .whitespaces)
                    blocks.append(.heading(level: hashes, text: headingText))
                    i += 1
                    continue
                }
            }

            // GFM 表格检测
            if trimmed.contains("|"), i + 1 < lines.count, isMarkdownTableSeparator(lines[i + 1]) {
                flushParagraph()
                let headers = splitMarkdownTableRow(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !rowTrim.isEmpty && rowTrim.contains("|") else { break }
                    rows.append(splitMarkdownTableRow(rowTrim))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
                continue
            }

            // 列表项
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                blocks.append(.bullet(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }

            // 引用块
            if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.paragraph(String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }

            paragraphBuffer.append(trimmed)
            i += 1
        }
        if inCodeFence && !codeBuffer.isEmpty {
            blocks.append(.code(codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()

        if blocks.isEmpty {
            blocks.append(.paragraph("（空白 Markdown 文档）"))
        }
        return StructuredDocument(title: title, subtitle: "Markdown 文档", blocks: blocks)
    }

    private static func isMarkdownTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitMarkdownTableRow(_ row: String) -> [String] {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseDelimitedText(data: Data, delimiter: Character, title: String, subtitle: String) -> StructuredDocument {
        let text = decodeText(data).replacingOccurrences(of: "\r\n", with: "\n")
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var rows: [[String]] = []
        for line in lines.prefix(600) {
            rows.append(parseCSVLine(line, delimiter: delimiter))
        }
        guard let header = rows.first else {
            return StructuredDocument(title: title, subtitle: subtitle, blocks: [.paragraph("（空白表格）")])
        }
        return StructuredDocument(
            title: title,
            subtitle: "\(subtitle)（共 \(rows.count) 行）",
            blocks: [.table(headers: header, rows: Array(rows.dropFirst()))]
        )
    }

    private static func parseCSVLine(_ line: String, delimiter: Character) -> [String] {
        var cells: [String] = []
        var current = ""
        var inQuotes = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if inQuotes, i + 1 < chars.count, chars[i + 1] == "\"" {
                    current.append("\"")
                    i += 2
                    continue
                }
                inQuotes.toggle()
            } else if c == delimiter && !inQuotes {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(c)
            }
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseRTF(data: Data, title: String) -> StructuredDocument {
        if let attr = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ) {
            return parsePlainText(text: attr.string, title: title, subtitle: "富文本文档（.rtf）")
        }
        return parsePlainText(text: decodeText(data), title: title, subtitle: "富文本文档（.rtf）")
    }

    private static func parsePlainText(text: String, title: String, subtitle: String = "纯文本文档") -> StructuredDocument {
        let paragraphs = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let blocks: [StructuredDocument.Block] = paragraphs.isEmpty
            ? [.paragraph("（空白文档）")]
            : paragraphs.map { .paragraph($0) }
        return StructuredDocument(title: title, subtitle: subtitle, blocks: blocks)
    }

    private static func parseLegacyBinaryOffice(data: Data, ext: String, title: String) -> StructuredDocument {
        // 旧版二进制 .doc/.xls/.ppt 兜底提取可读 UTF-16LE 与 ASCII/UTF-8 段落
        var extractedSegments: [String] = []
        if let utf16 = String(data: data, encoding: .utf16LittleEndian) {
            let cleaned = extractReadableRuns(from: utf16, minLength: 6)
            extractedSegments.append(contentsOf: cleaned)
        }
        if extractedSegments.isEmpty {
            let ascii = String(decoding: data, as: UTF8.self)
            extractedSegments.append(contentsOf: extractReadableRuns(from: ascii, minLength: 8))
        }
        let unique = Array(extractedSegments.prefix(120))
        let blocks: [StructuredDocument.Block] = unique.isEmpty
            ? [.paragraph("已导入传统 Office 文档（.\(ext)）。如需更佳版式，建议在电脑端另存为 .docx / .xlsx / .pptx 或 PDF 后导入。")]
            : unique.map { .paragraph($0) }
        return StructuredDocument(
            title: title,
            subtitle: "Office 文档（.\(ext)）",
            isPresentation: ext == "ppt",
            blocks: blocks
        )
    }

    private static func extractReadableRuns(from raw: String, minLength: Int) -> [String] {
        var runs: [String] = []
        var buf = ""
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x4E00...0x9FFF).contains(v) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
            let isPrintableASCII = (0x20...0x7E).contains(v)
            if isCJK || isPrintableASCII {
                buf.unicodeScalars.append(scalar)
            } else {
                let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= minLength { runs.append(trimmed) }
                buf = ""
            }
        }
        let trimmed = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= minLength { runs.append(trimmed) }
        return runs
    }

    // MARK: - 引擎 B：确定性 UIGraphicsPDFRenderer 多页矢量绘制

    private static func renderStructuredDocumentToPDF(
        _ doc: StructuredDocument,
        ext: String,
        outputURL: URL
    ) throws -> Int {
        let isSlides = doc.isPresentation || isPresentation(ext)
        let pageSize = isSlides
            ? CGSize(width: 960, height: 540)
            : CGSize(width: 595.28, height: 841.89)
        let marginX: CGFloat = isSlides ? 48 : 42
        let marginTop: CGFloat = isSlides ? 40 : 44
        let marginBottom: CGFloat = isSlides ? 36 : 42
        let contentWidth = pageSize.width - marginX * 2
        let maxY = pageSize.height - marginBottom

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: doc.title,
            kCGPDFContextCreator as String: "InkBridge"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)

        var totalPages = 0
        try renderer.writePDF(to: outputURL) { ctx in
            var cursorY = marginTop

            func beginNewPage(drawHeader: Bool) {
                totalPages += 1
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: pageSize), pageInfo: [:])
                let cg = ctx.cgContext
                UIColor.white.setFill()
                cg.fill(CGRect(origin: .zero, size: pageSize))
                cursorY = marginTop

                if isSlides {
                    // 幻灯片顶饰细线与页脚编号
                    UIColor(red: 0.12, green: 0.47, blue: 1.0, alpha: 0.85).setFill()
                    cg.fill(CGRect(x: 0, y: 0, width: pageSize.width, height: 5))
                }

                // 页脚页码
                let footerAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                    .foregroundColor: UIColor(white: 0.52, alpha: 1.0)
                ]
                let footer = "\(doc.title)  ·  第 \(totalPages) 页" as NSString
                footer.draw(
                    in: CGRect(x: marginX, y: pageSize.height - marginBottom + 10, width: contentWidth, height: 16),
                    withAttributes: footerAttrs
                )

                if drawHeader && !isSlides {
                    let titleAttrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 19, weight: .bold),
                        .foregroundColor: UIColor(red: 0.10, green: 0.12, blue: 0.15, alpha: 1.0)
                    ]
                    let titleBox = (doc.title as NSString).boundingRect(
                        with: CGSize(width: contentWidth, height: 120),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: titleAttrs,
                        context: nil
                    )
                    (doc.title as NSString).draw(
                        in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: ceil(titleBox.height) + 4),
                        withAttributes: titleAttrs
                    )
                    cursorY += ceil(titleBox.height) + 6

                    if let sub = doc.subtitle, !sub.isEmpty {
                        let subAttrs: [NSAttributedString.Key: Any] = [
                            .font: UIFont.systemFont(ofSize: 10.5, weight: .medium),
                            .foregroundColor: UIColor(white: 0.45, alpha: 1.0)
                        ]
                        (sub as NSString).draw(
                            in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: 16),
                            withAttributes: subAttrs
                        )
                        cursorY += 18
                    }

                    UIColor(white: 0.86, alpha: 1.0).setFill()
                    cg.fill(CGRect(x: marginX, y: cursorY, width: contentWidth, height: 1))
                    cursorY += 14
                }
            }

            func ensureSpace(_ neededHeight: CGFloat) {
                if totalPages == 0 {
                    beginNewPage(drawHeader: true)
                } else if cursorY + neededHeight > maxY {
                    beginNewPage(drawHeader: false)
                }
            }

            func drawTextBlock(
                _ text: String,
                font: UIFont,
                color: UIColor,
                indent: CGFloat = 0,
                spacingAfter: CGFloat = 7,
                bulletDot: Bool = false,
                backgroundFill: UIColor? = nil
            ) {
                let para = NSMutableParagraphStyle()
                para.lineSpacing = isSlides ? 5 : 3.5
                para.lineBreakMode = .byWordWrapping
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: color,
                    .paragraphStyle: para
                ]
                let usableW = max(60, contentWidth - indent - (backgroundFill != nil ? 16 : 0))
                let bounds = (text as NSString).boundingRect(
                    with: CGSize(width: usableW, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: attrs,
                    context: nil
                )
                let boxH = ceil(bounds.height) + (backgroundFill != nil ? 14 : 2)

                // 超长单段自动切片分页，绝不越界裁切
                if boxH > (maxY - marginTop) {
                    let chunks = splitLongText(text, maxChars: 650)
                    for chunk in chunks {
                        drawTextBlock(chunk, font: font, color: color, indent: indent, spacingAfter: 5, bulletDot: false, backgroundFill: backgroundFill)
                    }
                    return
                }

                ensureSpace(boxH + spacingAfter)
                let drawRect = CGRect(x: marginX + indent, y: cursorY, width: contentWidth - indent, height: boxH)
                if let bg = backgroundFill {
                    let path = UIBezierPath(roundedRect: drawRect, cornerRadius: 6)
                    bg.setFill()
                    path.fill()
                    UIColor(white: 0.86, alpha: 1.0).setStroke()
                    path.lineWidth = 0.75
                    path.stroke()
                    (text as NSString).draw(in: drawRect.insetBy(dx: 8, dy: 7), withAttributes: attrs)
                } else {
                    if bulletDot {
                        UIColor(red: 0.12, green: 0.47, blue: 1.0, alpha: 1.0).setFill()
                        ctx.cgContext.fillEllipse(in: CGRect(x: marginX + indent - 10, y: cursorY + font.lineHeight * 0.36, width: 4.5, height: 4.5))
                    }
                    (text as NSString).draw(in: drawRect, withAttributes: attrs)
                }
                cursorY += boxH + spacingAfter
            }

            func drawTable(headers: [String], rows: [[String]]) {
                let colCount = max(headers.count, rows.map(\.count).max() ?? 1)
                let visibleCols = min(max(colCount, 1), 10)
                let colW = contentWidth / CGFloat(visibleCols)
                let headerFont = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
                let cellFont = UIFont.systemFont(ofSize: 10, weight: .regular)

                func drawTableRow(_ cells: [String], isHeader: Bool, isEven: Bool) {
                    let font = isHeader ? headerFont : cellFont
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 1.0)
                    ]
                    var rowH: CGFloat = 22
                    for c in 0..<visibleCols {
                        let txt = c < cells.count ? cells[c] : ""
                        let b = (txt as NSString).boundingRect(
                            with: CGSize(width: max(20, colW - 8), height: 140),
                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                            attributes: attrs,
                            context: nil
                        )
                        rowH = max(rowH, min(140, ceil(b.height) + 10))
                    }
                    ensureSpace(rowH)
                    let rowRect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: rowH)
                    let bg: UIColor = isHeader
                        ? UIColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
                        : (isEven ? UIColor(red: 0.985, green: 0.99, blue: 0.995, alpha: 1.0) : .white)
                    bg.setFill()
                    ctx.cgContext.fill(rowRect)
                    UIColor(white: 0.82, alpha: 1.0).setStroke()
                    ctx.cgContext.setLineWidth(0.6)
                    ctx.cgContext.stroke(rowRect)

                    for c in 0..<visibleCols {
                        let cellRect = CGRect(x: marginX + CGFloat(c) * colW, y: cursorY, width: colW, height: rowH)
                        if c > 0 {
                            ctx.cgContext.move(to: CGPoint(x: cellRect.minX, y: cellRect.minY))
                            ctx.cgContext.addLine(to: CGPoint(x: cellRect.minX, y: cellRect.maxY))
                            ctx.cgContext.strokePath()
                        }
                        let txt = c < cells.count ? cells[c] : ""
                        (txt as NSString).draw(in: cellRect.insetBy(dx: 4, dy: 4), withAttributes: attrs)
                    }
                    cursorY += rowH
                }

                if !headers.isEmpty {
                    drawTableRow(headers, isHeader: true, isEven: false)
                }
                for (rIdx, row) in rows.enumerated() {
                    drawTableRow(row, isHeader: false, isEven: rIdx % 2 == 1)
                }
                cursorY += 10
            }

            if !isSlides {
                beginNewPage(drawHeader: true)
            }

            for block in doc.blocks {
                switch block {
                case .slideBreak(let idx, let slideTitle):
                    beginNewPage(drawHeader: false)
                    drawTextBlock(
                        "\(idx). \(slideTitle)",
                        font: .systemFont(ofSize: 22, weight: .bold),
                        color: UIColor(red: 0.10, green: 0.13, blue: 0.18, alpha: 1.0),
                        spacingAfter: 16
                    )
                    UIColor(white: 0.88, alpha: 1.0).setFill()
                    ctx.cgContext.fill(CGRect(x: marginX, y: cursorY - 8, width: contentWidth, height: 1))
                case .sheetHeader(let name):
                    ensureSpace(34)
                    drawTextBlock(
                        "工作表：\(name)",
                        font: .systemFont(ofSize: 13.5, weight: .semibold),
                        color: UIColor(red: 0.12, green: 0.30, blue: 0.56, alpha: 1.0),
                        spacingAfter: 8
                    )
                case .heading(let level, let text):
                    let size: CGFloat = level <= 1 ? 16.5 : (level == 2 ? 14.5 : 13)
                    drawTextBlock(
                        text,
                        font: .systemFont(ofSize: size, weight: .bold),
                        color: UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1.0),
                        spacingAfter: 7
                    )
                case .paragraph(let text):
                    drawTextBlock(
                        text,
                        font: .systemFont(ofSize: isSlides ? 15 : 11.8, weight: .regular),
                        color: UIColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0),
                        spacingAfter: isSlides ? 10 : 7
                    )
                case .bullet(let text):
                    drawTextBlock(
                        text,
                        font: .systemFont(ofSize: isSlides ? 15.5 : 11.8, weight: .regular),
                        color: UIColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0),
                        indent: 14,
                        spacingAfter: isSlides ? 10 : 5,
                        bulletDot: true
                    )
                case .code(let code):
                    drawTextBlock(
                        code,
                        font: .monospacedSystemFont(ofSize: 10, weight: .regular),
                        color: UIColor(red: 0.16, green: 0.20, blue: 0.26, alpha: 1.0),
                        spacingAfter: 9,
                        backgroundFill: UIColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)
                    )
                case .table(let headers, let rows):
                    drawTable(headers: headers, rows: rows)
                case .divider:
                    ensureSpace(14)
                    UIColor(white: 0.86, alpha: 1.0).setFill()
                    ctx.cgContext.fill(CGRect(x: marginX, y: cursorY + 4, width: contentWidth, height: 1))
                    cursorY += 14
                }
            }

            if totalPages == 0 {
                beginNewPage(drawHeader: true)
            }
        }

        guard let verified = PDFDocument(url: outputURL), verified.pageCount > 0 else {
            throw OfficeImportError.pdfGenerationFailed("生成的 PDF 文件无效。")
        }
        return verified.pageCount
    }

    private static func splitLongText(_ text: String, maxChars: Int) -> [String] {
        var result: [String] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let next = text.index(idx, offsetBy: maxChars, limitedBy: text.endIndex) ?? text.endIndex
            result.append(String(text[idx..<next]))
            idx = next
        }
        return result
    }

    private static func renderImageToPDF(data: Data, outputURL: URL, title: String) throws -> Int {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            throw OfficeImportError.unreadableFile(title)
        }
        let targetWidth: CGFloat = 595.28
        let targetHeight = max(120, (targetWidth * image.size.height / image.size.width).rounded())
        let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "InkBridge"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: bounds, format: format)
        try renderer.writePDF(to: outputURL) { ctx in
            ctx.beginPage(withBounds: bounds, pageInfo: [:])
            UIColor.white.setFill()
            ctx.cgContext.fill(bounds)
            image.draw(in: bounds)
        }
        return 1
    }

    // MARK: - 轻量 XML 提取工具

    private static func extractFirstInnerXML(tag: String, in xml: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        guard let re = try? NSRegularExpression(pattern: "<\(escaped)\\b[^>]*>([\\s\\S]*?)</\(escaped)>") else { return nil }
        guard let m = re.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let r = Range(m.range(at: 1), in: xml) else { return nil }
        return String(xml[r])
    }

    private static func extractAllElements(tag: String, in xml: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        guard let re = try? NSRegularExpression(pattern: "<\(escaped)\\b[^>]*>[\\s\\S]*?</\(escaped)>") else { return [] }
        return re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { m in
            Range(m.range, in: xml).map { String(xml[$0]) }
        }
    }

    private static func extractXMLTextNodes(tag: String, in xml: String, lineBreakTag: String?) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        let pattern: String
        if let br = lineBreakTag {
            let escapedBr = NSRegularExpression.escapedPattern(for: br)
            pattern = "<\(escaped)\\b[^>]*>([\\s\\S]*?)</\(escaped)>|<\(escapedBr)\\b[^>]*/>"
        } else {
            pattern = "<\(escaped)\\b[^>]*>([\\s\\S]*?)</\(escaped)>"
        }
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "" }
        var out = ""
        for m in re.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)) {
            if m.range(at: 1).location != NSNotFound, let r = Range(m.range(at: 1), in: xml) {
                out.append(decodeXMLEntities(String(xml[r])))
            } else {
                out.append("\n")
            }
        }
        return out
    }

    private static func decodeXMLEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        return raw
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "")
            .replacingOccurrences(of: "&#9;", with: "\t")
    }
}

// MARK: - 纯 Swift 零依赖 ZIP Central Directory 读取器（支持 Stored & Deflate，服务 OOXML 解码）

private struct PureSwiftZIPReader {
    private struct EntryMeta {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    private let entriesByName: [String: EntryMeta]

    var entryNames: [String] { Array(entriesByName.keys) }

    init?(data: Data) {
        let arr = [UInt8](data)
        guard arr.count >= 22 else { return nil }

        // 逆向扫描 End of Central Directory (0x06054b50)
        let minOffset = max(0, arr.count - 65_557)
        var eocdOffset: Int?
        var pos = arr.count - 22
        while pos >= minOffset {
            if arr[pos] == 0x50 && arr[pos + 1] == 0x4B && arr[pos + 2] == 0x05 && arr[pos + 3] == 0x06 {
                eocdOffset = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdOffset else { return nil }

        let entryCount = Int(Self.readUInt16(arr, at: eocd + 10))
        let cdOffset = Int(Self.readUInt32(arr, at: eocd + 16))
        guard cdOffset >= 0 && cdOffset < arr.count else { return nil }

        var map: [String: EntryMeta] = [:]
        var cursor = cdOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= arr.count else { break }
            guard arr[cursor] == 0x50 && arr[cursor + 1] == 0x4B && arr[cursor + 2] == 0x01 && arr[cursor + 3] == 0x02 else { break }
            let method = Self.readUInt16(arr, at: cursor + 10)
            let compSize = Int(Self.readUInt32(arr, at: cursor + 20))
            let uncompSize = Int(Self.readUInt32(arr, at: cursor + 24))
            let nameLen = Int(Self.readUInt16(arr, at: cursor + 28))
            let extraLen = Int(Self.readUInt16(arr, at: cursor + 30))
            let commentLen = Int(Self.readUInt16(arr, at: cursor + 32))
            let localOffset = Int(Self.readUInt32(arr, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= arr.count else { break }
            let name = String(decoding: arr[nameStart..<nameEnd], as: UTF8.self)
            map[name] = EntryMeta(
                name: name,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            )
            cursor = nameEnd + extraLen + commentLen
        }

        self.bytes = arr
        self.entriesByName = map
    }

    func extractEntry(named target: String) -> Data? {
        guard let meta = entriesByName[target] ?? entriesByName.first(where: { $0.key.caseInsensitiveCompare(target) == .orderedSame })?.value else {
            return nil
        }
        // 安全上限（单个 XML 条目不超过 24 MB）
        guard meta.uncompressedSize >= 0, meta.uncompressedSize <= 24 * 1024 * 1024 else { return nil }
        let local = meta.localHeaderOffset
        guard local + 30 <= bytes.count,
              bytes[local] == 0x50 && bytes[local + 1] == 0x4B && bytes[local + 2] == 0x03 && bytes[local + 3] == 0x04 else {
            return nil
        }
        let localNameLen = Int(Self.readUInt16(bytes, at: local + 26))
        let localExtraLen = Int(Self.readUInt16(bytes, at: local + 28))
        let dataStart = local + 30 + localNameLen + localExtraLen
        let dataEnd = dataStart + meta.compressedSize
        guard dataStart >= 0, dataEnd <= bytes.count else { return nil }

        if meta.compressionMethod == 0 {
            return Data(bytes[dataStart..<dataEnd])
        }
        if meta.compressionMethod == 8 {
            let expectedOut = max(meta.uncompressedSize, meta.compressedSize * 4, 4096)
            var outBuffer = [UInt8](repeating: 0, count: min(expectedOut + 64, 24 * 1024 * 1024))
            let decodedCount: Int = bytes.withUnsafeBufferPointer { srcBuf in
                outBuffer.withUnsafeMutableBufferPointer { dstBuf in
                    guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstBase,
                        dstBuf.count,
                        srcBase.advanced(by: dataStart),
                        meta.compressedSize,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            guard decodedCount > 0 else { return nil }
            return Data(outBuffer.prefix(decodedCount))
        }
        return nil
    }

    private static func readUInt16(_ arr: [UInt8], at offset: Int) -> UInt16 {
        UInt16(arr[offset]) | (UInt16(arr[offset + 1]) << 8)
    }

    private static func readUInt32(_ arr: [UInt8], at offset: Int) -> UInt32 {
        UInt32(arr[offset])
            | (UInt32(arr[offset + 1]) << 8)
            | (UInt32(arr[offset + 2]) << 16)
            | (UInt32(arr[offset + 3]) << 24)
    }
}

// MARK: - 离屏 WebKit 与矢量分页打印辅助

private final class OfficePrintPageRenderer: UIPrintPageRenderer {
    private let customPaperRect: CGRect
    private let customPrintableRect: CGRect

    init(paperSize: CGSize, isPresentation: Bool) {
        self.customPaperRect = CGRect(origin: .zero, size: paperSize)
        let inset: CGFloat = isPresentation ? 12 : 24
        self.customPrintableRect = customPaperRect.insetBy(dx: inset, dy: inset)
        super.init()
    }

    override var paperRect: CGRect { customPaperRect }
    override var printableRect: CGRect { customPrintableRect }
}

@MainActor
private final class OfficeHeadlessWebKitHost: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?

    init(viewportSize: CGSize) {
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
        self.webView.isOpaque = true
        self.webView.backgroundColor = .white
    }

    func loadFile(_ fileURL: URL, readAccess: URL, timeoutSeconds: Double) async -> Bool {
        let ok = await waitNavigation(timeoutSeconds: timeoutSeconds) {
            self.webView.loadFileURL(fileURL, allowingReadAccessTo: readAccess)
        }
        if ok {
            try? await Task.sleep(for: .milliseconds(220))
        }
        return ok
    }

    func loadHTML(_ html: String, timeoutSeconds: Double) async -> Bool {
        let ok = await waitNavigation(timeoutSeconds: timeoutSeconds) {
            self.webView.loadHTMLString(html, baseURL: nil)
        }
        if ok {
            try? await Task.sleep(for: .milliseconds(160))
        }
        return ok
    }

    func teardown() {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(returning: false)
        }
    }

    private func waitNavigation(timeoutSeconds: Double, start: @escaping @MainActor () -> Void) async -> Bool {
        await withCheckedContinuation { cont in
            self.continuation = cont
            start()
            self.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, let pending = self.continuation else { return }
                self.continuation = nil
                self.webView.stopLoading()
                pending.resume(returning: false)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(returning: true)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(false)
    }

    private func finish(_ success: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let pending = continuation {
            continuation = nil
            pending.resume(returning: success)
        }
    }
}
