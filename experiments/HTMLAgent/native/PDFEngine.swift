import Foundation
import PDFKit
import WebKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 离线原生 PDF 引擎：
/// - 基于系统 `PDFKit` 提供高清页面渲染、完整 Unicode/中文文本提取、大纲与元数据检查；
/// - 基于离线沙盒 `WKWebView` + `UIPrintPageRenderer` / `WKWebView.pdf` 提供中文与 KaTeX 数学公式高精度矢量 HTML→PDF 排版。
enum PDFEngine {
    static let maxPDFBytes = 20 * 1024 * 1024
    static let maxHTMLBytes = 16 * 1024 * 1024

    static func isPDFData(_ data: Data) -> Bool {
        guard data.count >= 5 else { return false }
        let prefixCount = min(data.count, 1024)
        let prefix = data.prefix(prefixCount)
        let marker = Data([0x25, 0x50, 0x44, 0x46, 0x2D]) // "%PDF-"
        return prefix.range(of: marker) != nil
    }

    static func decodePDFBase64(_ raw: String) throws -> Data {
        guard raw.utf8.count <= (maxPDFBytes * 4 / 3 + 4096),
              let data = Data(base64Encoded: raw, options: .ignoreUnknownCharacters),
              !data.isEmpty, data.count <= maxPDFBytes else {
            throw LabError("PDF 数据无效或超过 20 MiB 上限。")
        }
        guard isPDFData(data) else {
            throw LabError("文件内容不是有效的 PDF 文档（缺少 %PDF- 文件头）。")
        }
        return data
    }

    /// 离线检查 PDF：返回页数、每页尺寸与旋转角度、元数据、大纲目录与全 Unicode/中文页面文本。
    static func inspect(
        pdfData: Data,
        includeText: Bool = true,
        maxTextCharsPerPage: Int = 2400,
        maxPages: Int = 40
    ) throws -> [String: Any] {
        guard isPDFData(pdfData), let doc = PDFDocument(data: pdfData) else {
            throw LabError("无法解析此 PDF 文档，请确认文件未损坏。")
        }
        let pageCount = doc.pageCount
        var metadata = [String: Any]()
        if let attrs = doc.documentAttributes {
            func stringAttr(_ key: PDFDocumentAttribute) -> String? {
                if let str = attrs[key] as? String {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : String(trimmed.prefix(400))
                }
                return nil
            }
            if let v = stringAttr(.titleAttribute) { metadata["title"] = v }
            if let v = stringAttr(.authorAttribute) { metadata["author"] = v }
            if let v = stringAttr(.subjectAttribute) { metadata["subject"] = v }
            if let v = stringAttr(.creatorAttribute) { metadata["creator"] = v }
            if let v = stringAttr(.producerAttribute) { metadata["producer"] = v }
            if let keywords = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String], !keywords.isEmpty {
                metadata["keywords"] = keywords.prefix(20).map { String($0.prefix(80)) }
            }
        }

        var outline = [[String: Any]]()
        if let root = doc.outlineRoot {
            func walk(_ node: PDFOutline, depth: Int) {
                guard outline.count < 40, depth <= 4 else { return }
                for i in 0..<node.numberOfChildren {
                    guard outline.count < 40, let child = node.child(at: i) else { break }
                    let label = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !label.isEmpty {
                        var entry: [String: Any] = [
                            "title": String(label.prefix(160)),
                            "level": depth
                        ]
                        if let page = child.destination?.page {
                            let idx = doc.index(for: page)
                            if idx >= 0 && idx < pageCount { entry["page"] = idx + 1 }
                        }
                        outline.append(entry)
                    }
                    walk(child, depth: depth + 1)
                }
            }
            walk(root, depth: 0)
        }

        let cappedMaxPages = max(1, min(maxPages, pageCount))
        let cappedMaxChars = max(120, min(maxTextCharsPerPage, 8000))
        var pages = [[String: Any]]()
        pages.reserveCapacity(pageCount)
        for idx in 0..<pageCount {
            guard let page = doc.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            let rotation = ((page.rotation % 360) + 360) % 360
            let effectiveW = (rotation == 90 || rotation == 270) ? box.height : box.width
            let effectiveH = (rotation == 90 || rotation == 270) ? box.width : box.height
            var info: [String: Any] = [
                "page": idx + 1,
                "width": (effectiveW * 100).rounded() / 100,
                "height": (effectiveH * 100).rounded() / 100,
                "rotation": rotation
            ]
            if includeText && idx < cappedMaxPages {
                let rawText = (page.string ?? "")
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                info["charCount"] = rawText.count
                info["text"] = rawText.count <= cappedMaxChars
                    ? rawText
                    : String(rawText.prefix(cappedMaxChars)) + "…"
            }
            pages.append(info)
        }

        return [
            "ok": true,
            "engine": "pdfkit",
            "pageCount": pageCount,
            "byteLength": pdfData.count,
            "isEncrypted": doc.isEncrypted,
            "isLocked": doc.isLocked,
            "metadata": metadata,
            "outline": outline,
            "pages": pages
        ]
    }

    /// 离线高清渲染指定页为白底 JPEG Data URL（兼容严格 CSP `img-src data:`）。
    static func renderPage(
        pdfData: Data,
        pageIndex: Int,
        maxSide: Int = 1400,
        quality: Double = 0.86
    ) throws -> [String: Any] {
        guard isPDFData(pdfData), let doc = PDFDocument(data: pdfData) else {
            throw LabError("无法解析此 PDF 文档。")
        }
        guard !doc.isLocked else {
            throw LabError("该 PDF 已受密码保护，无法渲染预览，请先解密后再试。")
        }
        let count = doc.pageCount
        guard count > 0, pageIndex >= 0, pageIndex < count, let page = doc.page(at: pageIndex) else {
            throw LabError("页码超出范围（共 \(count) 页，请求第 \(pageIndex + 1) 页）。")
        }
        let box = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        let pageW = max(1.0, (rotation == 90 || rotation == 270) ? box.height : box.width)
        let pageH = max(1.0, (rotation == 90 || rotation == 270) ? box.width : box.height)
        let clampedSide = CGFloat(max(240, min(maxSide, 2400)))
        let scale = min(clampedSide / pageW, clampedSide / pageH)
        let pixelW = max(1, Int((pageW * scale).rounded()))
        let pixelH = max(1, Int((pageH * scale).rounded()))

        let thumbSize = CGSize(width: pixelW, height: pixelH)
        let rendered = page.thumbnail(of: thumbSize, for: .cropBox)
        #if os(macOS)
        var rect = CGRect(origin: .zero, size: rendered.size)
        guard let cgThumb = rendered.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw LabError("无法渲染该 PDF 页面。")
        }
        #else
        guard let cgThumb = rendered.cgImage else {
            throw LabError("无法渲染该 PDF 页面。")
        }
        #endif

        let outW = cgThumb.width
        let outH = cgThumb.height
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw LabError("无法创建 PDF 预览画布。")
        }
        let drawRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(drawRect)
        ctx.interpolationQuality = .high
        ctx.draw(cgThumb, in: drawRect)

        let outData = NSMutableData()
        guard let composited = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LabError("无法编码 PDF 页面预览图。")
        }
        let clampedQ = max(0.5, min(quality, 0.96))
        CGImageDestinationAddImage(dest, composited, [kCGImageDestinationLossyCompressionQuality: clampedQ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw LabError("PDF 预览图编码失败。")
        }
        let jpeg = outData as Data
        return [
            "ok": true,
            "page": pageIndex + 1,
            "pageCount": count,
            "width": (pageW * 100).rounded() / 100,
            "height": (pageH * 100).rounded() / 100,
            "rotation": rotation,
            "pixelWidth": outW,
            "pixelHeight": outH,
            "dataURL": "data:image/jpeg;base64," + jpeg.base64EncodedString()
        ]
    }

    /// 离线高精度 HTML + CSS + KaTeX + PingFang SC 中文 → 矢量多页 PDF。
    @MainActor
    static func renderHTMLToPDF(html: String, options: [String: Any] = [:]) async throws -> [String: Any] {
        guard !html.isEmpty, html.utf8.count <= maxHTMLBytes else {
            throw LabError("HTML 内容为空或超过 16 MiB 上限，无法生成 PDF。")
        }
        let spec = PDFPageSpec(options: options)
        let renderer = OfflineHTMLPDFRenderer(html: html, spec: spec)
        let pdfData = try await renderer.render()
        guard !pdfData.isEmpty, pdfData.count <= maxPDFBytes, isPDFData(pdfData) else {
            throw LabError("生成的 PDF 无效或超过 20 MiB 上限。")
        }
        let pageCount = PDFDocument(data: pdfData)?.pageCount ?? 1
        return [
            "ok": true,
            "engine": "native-webkit-pdf",
            "data": pdfData.base64EncodedString(),
            "pageCount": pageCount,
            "byteLength": pdfData.count,
            "width": spec.size.width,
            "height": spec.size.height
        ]
    }
}

private struct PDFPageSpec {
    let size: CGSize
    let margins: (top: CGFloat, right: CGFloat, bottom: CGFloat, left: CGFloat)
    let paginate: Bool

    init(options: [String: Any]) {
        let presetName = (options["pageSize"] as? String ?? options["page_size"] as? String ?? "A4").lowercased()
        var base: CGSize
        switch presetName {
        case "letter": base = CGSize(width: 612, height: 792)
        case "a5": base = CGSize(width: 419.53, height: 595.28)
        case "a3": base = CGSize(width: 841.89, height: 1190.55)
        case "slide16x9", "16:9", "slide": base = CGSize(width: 960, height: 540)
        case "ipad": base = CGSize(width: 834, height: 595.28)
        default: base = CGSize(width: 595.28, height: 841.89) // A4
        }
        if let customW = (options["width"] as? NSNumber)?.doubleValue,
           let customH = (options["height"] as? NSNumber)?.doubleValue,
           customW.isFinite, customH.isFinite, customW >= 180, customH >= 180,
           customW <= 2400, customH <= 2400 {
            base = CGSize(width: customW, height: customH)
        }
        let landscape = options["landscape"] as? Bool == true
        if landscape && base.width < base.height {
            base = CGSize(width: base.height, height: base.width)
        }
        size = base
        let m = options["margins"] as? [String: Any]
        func margin(_ key: String, fallback: CGFloat) -> CGFloat {
            if let v = (m?[key] as? NSNumber)?.doubleValue, v.isFinite {
                return CGFloat(max(0, min(v, 144)))
            }
            return fallback
        }
        margins = (
            top: margin("top", fallback: 36),
            right: margin("right", fallback: 36),
            bottom: margin("bottom", fallback: 36),
            left: margin("left", fallback: 36)
        )
        paginate = (options["paginate"] as? Bool) ?? true
    }
}

/// 严格离线自定义协议处理器：确保 HTML→PDF 渲染过程零外部网络请求、零文件访问。
@MainActor
private final class OfflinePDFSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "inkbridge-pdf-render"
    private let htmlData: Data
    private let expectedURL: URL

    private static let csp = [
        "default-src 'none'",
        "base-uri 'none'",
        "form-action 'none'",
        "object-src 'none'",
        "frame-src 'none'",
        "worker-src 'none'",
        "connect-src 'none'",
        "media-src 'none'",
        "script-src 'unsafe-inline'",
        "style-src 'unsafe-inline'",
        "img-src data:",
        "font-src data:"
    ].joined(separator: "; ")

    init(htmlData: Data, url: URL) {
        self.htmlData = htmlData
        self.expectedURL = url
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard urlSchemeTask.request.url == expectedURL else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        guard let response = HTTPURLResponse(
            url: expectedURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "text/html; charset=utf-8",
                "Content-Length": String(htmlData.count),
                "Cache-Control": "no-store",
                "Content-Security-Policy": Self.csp
            ]
        ) else {
            urlSchemeTask.didFailWithError(URLError(.cannotLoadFromNetwork))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(htmlData)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

#if !os(macOS)
@MainActor
private final class PaginatedPDFPrintRenderer: UIPrintPageRenderer {
    private let customPaperRect: CGRect
    private let customPrintableRect: CGRect

    init(paperRect: CGRect, printableRect: CGRect) {
        self.customPaperRect = paperRect
        self.customPrintableRect = printableRect
        super.init()
    }

    override var paperRect: CGRect { customPaperRect }
    override var printableRect: CGRect { customPrintableRect }
}
#endif

/// 单次结算等待器：保证无论取消早于还是晚于 continuation 登记，都不会挂起或泄漏离屏 WKWebView。
@MainActor
private final class SingleShotWaiter<T: Sendable> {
    private var continuation: CheckedContinuation<T, Error>?
    private var outcome: Result<T, Error>?
    private var timer: Task<Void, Never>?

    func wait(timeoutSeconds: Double, timeoutMessage: String, start: @MainActor () -> Void) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { cont in
                if let settled = outcome {
                    cont.resume(with: settled)
                    return
                }
                self.continuation = cont
                let nanos = UInt64(max(0.1, timeoutSeconds) * 1_000_000_000)
                self.timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: nanos) } catch { return }
                    self?.finish(.failure(LabError(timeoutMessage)))
                }
                start()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(.failure(CancellationError()))
            }
        }
    }

    func finish(_ result: Result<T, Error>) {
        guard outcome == nil else { return }
        outcome = result
        timer?.cancel()
        timer = nil
        if let cont = continuation {
            continuation = nil
            cont.resume(with: result)
        }
    }
}

@MainActor
private final class OfflineHTMLPDFRenderer: NSObject, WKNavigationDelegate {
    private let html: String
    private let spec: PDFPageSpec
    private var webView: WKWebView?
    private var schemeHandler: OfflinePDFSchemeHandler?
    private var loadWaiter: SingleShotWaiter<Void>?
    private var settleWaiter: SingleShotWaiter<Double>?
    private var pdfWaiter: SingleShotWaiter<Data>?
    private var allowedURL: URL?

    init(html: String, spec: PDFPageSpec) {
        self.html = html
        self.spec = spec
    }

    private func abortActiveWaiters(_ error: Error) {
        loadWaiter?.finish(.failure(error))
        settleWaiter?.finish(.failure(error))
        pdfWaiter?.finish(.failure(error))
    }

    func render() async throws -> Data {
        let contentW = max(240, spec.size.width - spec.margins.left - spec.margins.right)
        let contentH = max(240, spec.size.height - spec.margins.top - spec.margins.bottom)
        guard let url = URL(string: "\(OfflinePDFSchemeHandler.scheme)://\(UUID().uuidString.lowercased())/index.html") else {
            throw LabError("无法初始化离线 PDF 渲染地址。")
        }
        allowedURL = url
        let handler = OfflinePDFSchemeHandler(htmlData: Data(html.utf8), url: url)
        schemeHandler = handler

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(handler, forURLScheme: OfflinePDFSchemeHandler.scheme)

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: contentW, height: contentH), configuration: config)
        view.navigationDelegate = self
        webView = view
        defer {
            abortActiveWaiters(CancellationError())
            loadWaiter = nil
            settleWaiter = nil
            pdfWaiter = nil
            view.stopLoading()
            view.navigationDelegate = nil
            webView = nil
            schemeHandler = nil
        }

        let loader = SingleShotWaiter<Void>()
        loadWaiter = loader
        try await loader.wait(
            timeoutSeconds: 15,
            timeoutMessage: "离线渲染 HTML 为 PDF 超时，请精简页面后重试。"
        ) {
            view.load(URLRequest(url: url))
        }
        loadWaiter = nil

        // 等待离线 KaTeX / InkBridgeMath 与字体布局就绪（带严格 5s 超时保护）
        let settleScript = """
        return await (async () => {
          try { if (window.InkBridgeMath && typeof window.InkBridgeMath.render === 'function') window.InkBridgeMath.render(document.body); } catch {}
          try { if (document.fonts && document.fonts.ready) await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 800))]); } catch {}
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return Math.max(document.documentElement.scrollHeight || 0, document.body?.scrollHeight || 0, window.innerHeight || 0);
        })();
        """
        let settler = SingleShotWaiter<Double>()
        settleWaiter = settler
        let scrollH: Double
        do {
            scrollH = try await settler.wait(
                timeoutSeconds: 5,
                timeoutMessage: "离线 PDF 布局测算超时。"
            ) {
                view.callAsyncJavaScript(settleScript, arguments: [:], in: nil, in: .page) { result in
                    switch result {
                    case .success(let val):
                        let h = (val as? NSNumber)?.doubleValue ?? Double(contentH)
                        settler.finish(.success(h.isFinite && h > 0 ? h : Double(contentH)))
                    case .failure:
                        settler.finish(.success(Double(contentH)))
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            scrollH = Double(contentH)
        }
        settleWaiter = nil

        #if !os(macOS)
        if spec.paginate {
            let paperRect = CGRect(origin: .zero, size: spec.size)
            let printableRect = CGRect(
                x: spec.margins.left,
                y: spec.margins.top,
                width: max(120, spec.size.width - spec.margins.left - spec.margins.right),
                height: max(120, spec.size.height - spec.margins.top - spec.margins.bottom)
            )
            let printRenderer = PaginatedPDFPrintRenderer(paperRect: paperRect, printableRect: printableRect)
            printRenderer.addPrintFormatter(view.viewPrintFormatter(), startingAtPageAt: 0)
            let pageCount = printRenderer.numberOfPages
            if pageCount > 0 {
                printRenderer.prepare(forDrawingPages: NSRange(location: 0, length: pageCount))
                let pdfRenderer = UIGraphicsPDFRenderer(bounds: paperRect)
                let paginatedData = pdfRenderer.pdfData { ctx in
                    for idx in 0..<pageCount {
                        ctx.beginPage()
                        printRenderer.drawPage(at: idx, in: ctx.pdfContextBounds)
                    }
                }
                if PDFEngine.isPDFData(paginatedData) {
                    return paginatedData
                }
            }
        }
        #endif

        let pdfConfig = WKPDFConfiguration()
        let finalHeight = spec.paginate
            ? max(spec.size.height, CGFloat(min(scrollH + Double(spec.margins.top + spec.margins.bottom), 14400.0)))
            : max(spec.size.height, CGFloat(min(scrollH, 14400.0)))
        pdfConfig.rect = CGRect(x: 0, y: 0, width: spec.size.width, height: finalHeight)

        let pdfGen = SingleShotWaiter<Data>()
        pdfWaiter = pdfGen
        let data = try await pdfGen.wait(
            timeoutSeconds: 15,
            timeoutMessage: "离线生成 PDF 数据超时，请精简页面后重试。"
        ) {
            view.createPDF(configuration: pdfConfig) { result in
                pdfGen.finish(result)
            }
        }
        pdfWaiter = nil
        return data
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == true, navigationAction.request.url == allowedURL {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadWaiter?.finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadWaiter?.finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadWaiter?.finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        abortActiveWaiters(LabError("离线 PDF 渲染进程异常终止，请重试。"))
    }
}
