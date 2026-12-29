import CoreGraphics
import FlyingFox
import Foundation
@testable import InkBridgeKit
import XCTest
import ZIPFoundation

final class CoursewareArchiveImporterTests: XCTestCase {

    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-importer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: 1. 真实 ZIP 创建、安全解压与入口 HTML 自动定位

    func testSafeZIPImportExtractsAndLocatesNestedEntryHTML() throws {
        let zipURL = tempRoot.appendingPathComponent("parallel-lines.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)

        let htmlData = Data("<!doctype html><html><head><title>平行线课件</title></head><body><h1>1.1 相交线</h1></body></html>".utf8)
        let jsData = Data("console.log('courseware ready');".utf8)
        let junkData = Data([0x00, 0x01, 0x02])

        try addBytes(htmlData, path: "lesson/index.html", to: archive)
        try addBytes(jsData, path: "lesson/assets/app.js", to: archive)
        try addBytes(junkData, path: "__MACOSX/lesson/._index.html", to: archive)
        try addBytes(junkData, path: "lesson/.DS_Store", to: archive)

        let storageDir = tempRoot.appendingPathComponent("storage", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)
        let package = try importer.importZIPArchive(at: zipURL, title: "七年级平行线", subject: "初中数学")

        XCTAssertEqual(package.documentType, .htmlBundle)
        XCTAssertEqual(package.title, "七年级平行线")
        XCTAssertEqual(package.subject, "初中数学")
        XCTAssertEqual(package.entryRelativePath, "lesson/index.html")
        XCTAssertEqual(package.extractedFileCount, 2) // 自动忽略 __MACOSX 和 .DS_Store
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.entryFileURL.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: package.bundleDirectoryURL.appendingPathComponent("lesson/assets/app.js").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: package.bundleDirectoryURL.appendingPathComponent("inkbridge-manifest.json").path
            )
        )
    }

    func testExplicitPreferredEntryAndManifestEntryOverrideIndexHTML() throws {
        let storageDir = tempRoot.appendingPathComponent("storage-explicit-entry", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)

        // 1. 同目录含 index.html (A) 与 lesson.html (B)，显式传 preferredEntryRelativePath 选 B
        let zipNoManifest = tempRoot.appendingPathComponent("multi-no-manifest.zip")
        let a1 = try Archive(url: zipNoManifest, accessMode: .create)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "index.html", to: a1)
        try addBytes(Data("<html><title>B</title><body>B</body></html>".utf8), path: "lesson.html", to: a1)

        let pkgExplicit = try importer.importZIPArchive(
            at: zipNoManifest,
            title: "B",
            preferredEntryRelativePath: "lesson.html"
        )
        XCTAssertEqual(pkgExplicit.entryRelativePath, "lesson.html")
        XCTAssertTrue((try String(contentsOf: pkgExplicit.entryFileURL, encoding: .utf8)).contains("<body>B</body>"))

        // 2. ZIP 内置 inkbridge-manifest.json 指定 entryRelativePath = lesson.html，无需调用方显式传参即选 B
        let zipWithManifest = tempRoot.appendingPathComponent("multi-with-manifest.zip")
        let a2 = try Archive(url: zipWithManifest, accessMode: .create)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "index.html", to: a2)
        try addBytes(Data("<html><title>B</title><body>B</body></html>".utf8), path: "lesson.html", to: a2)
        try addBytes(Data(#"{"entryRelativePath":"lesson.html"}"#.utf8), path: "inkbridge-manifest.json", to: a2)

        let pkgManifest = try importer.importFile(at: zipWithManifest, title: "B")
        XCTAssertEqual(pkgManifest.entryRelativePath, "lesson.html")
        XCTAssertTrue((try String(contentsOf: pkgManifest.entryFileURL, encoding: .utf8)).contains("<body>B</body>"))

        // 3. 带顶层单一目录的嵌套清单（pack/inkbridge-manifest.json 指向 lesson.html -> pack/lesson.html）
        let nestedZip = tempRoot.appendingPathComponent("nested-manifest.zip")
        let a3 = try Archive(url: nestedZip, accessMode: .create)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "pack/index.html", to: a3)
        try addBytes(Data("<html><title>B</title><body>B</body></html>".utf8), path: "pack/lesson.html", to: a3)
        try addBytes(Data(#"{"entryRelativePath":"lesson.html"}"#.utf8), path: "pack/inkbridge-manifest.json", to: a3)

        let pkgNested = try importer.importFile(at: nestedZip)
        XCTAssertEqual(pkgNested.entryRelativePath, "pack/lesson.html")
        XCTAssertTrue((try String(contentsOf: pkgNested.entryFileURL, encoding: .utf8)).contains("<body>B</body>"))

        // 4. 清单显式指定不存在入口或损坏 JSON 时严格抛出 invalidEntryPath，绝不静默回退猜测 index.html
        let badManifestZip = tempRoot.appendingPathComponent("bad-manifest-entry.zip")
        let a4 = try Archive(url: badManifestZip, accessMode: .create)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "pack/index.html", to: a4)
        try addBytes(Data(#"{"entryRelativePath":"missing.html"}"#.utf8), path: "pack/inkbridge-manifest.json", to: a4)
        XCTAssertThrowsError(try importer.importFile(at: badManifestZip)) { error in
            XCTAssertEqual(error as? CoursewareImportError, .invalidEntryPath("missing.html"))
        }

        // 5. 拒绝越界或非 HTML 入口
        XCTAssertThrowsError(
            try importer.importZIPArchive(at: zipNoManifest, preferredEntryRelativePath: "../escape.html")
        ) { error in
            guard case CoursewareImportError.unsafeArchivePath = error else {
                XCTFail("期望拦截 unsafeArchivePath，实际：\(error)")
                return
            }
        }
        XCTAssertThrowsError(
            try importer.importZIPArchive(at: zipNoManifest, preferredEntryRelativePath: "nonexistent.html")
        ) { error in
            XCTAssertEqual(error as? CoursewareImportError, .invalidEntryPath("nonexistent.html"))
        }
    }

    // MARK: 2. Zip-Slip 路径穿越与绝对路径强防御测试

    func testZipSlipTraversalIsBlockedAndLeavesNoEscapedFiles() throws {
        let storageDir = tempRoot.appendingPathComponent("storage-zipslip", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)

        // 构造含 ../../escaped.txt 的恶意 ZIP
        let maliciousZipURL = tempRoot.appendingPathComponent("evil.zip")
        let archive = try Archive(url: maliciousZipURL, accessMode: .create)
        try addBytes(Data("<html></html>".utf8), path: "index.html", to: archive)
        try addBytes(Data("PWNED".utf8), path: "../../escaped.txt", to: archive)

        XCTAssertThrowsError(try importer.importZIPArchive(at: maliciousZipURL)) { error in
            guard case CoursewareImportError.unsafeArchivePath(let badPath) = error else {
                XCTFail("期望拦截 unsafeArchivePath，实际得到：\(error)")
                return
            }
            XCTAssertEqual(badPath, "../../escaped.txt")
        }

        // 确认逃逸目标文件绝对不存在
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("escaped.txt").path))

        // 确认路径验证器拦截 Windows 反斜杠穿越与绝对路径
        XCTAssertThrowsError(try importer.validateArchiveEntryPath(#"foo\..\..\bar.html"#))
        XCTAssertThrowsError(try importer.validateArchiveEntryPath("/etc/passwd"))
        XCTAssertThrowsError(try importer.validateArchiveEntryPath("C:/Windows/win.ini"))

        // 确认 ZIP 内符号链接条目被拒绝
        let symlinkZipURL = tempRoot.appendingPathComponent("symlink.zip")
        let symArchive = try Archive(url: symlinkZipURL, accessMode: .create)
        try addBytes(Data("<html></html>".utf8), path: "index.html", to: symArchive)
        let targetBytes = Data("/etc/passwd".utf8)
        try symArchive.addEntry(
            with: "secret-link",
            type: .symlink,
            uncompressedSize: Int64(targetBytes.count),
            compressionMethod: .none
        ) { position, size in
            let start = Int(position)
            let end = min(start + size, targetBytes.count)
            return targetBytes.subdata(in: start..<end)
        }
        XCTAssertThrowsError(try importer.importZIPArchive(at: symlinkZipURL)) { error in
            XCTAssertEqual(error as? CoursewareImportError, .symlinkEntryNotAllowed("secret-link"))
        }
    }

    // MARK: 3. 单 HTML 与 PDF 导入

    func testSingleHTMLAndPDFImport() throws {
        let storageDir = tempRoot.appendingPathComponent("storage-single", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)

        let htmlFile = tempRoot.appendingPathComponent("chapter3.html")
        try Data("<!doctype html><html><body>函数讲义</body></html>".utf8).write(to: htmlFile)
        let htmlPkg = try importer.importFile(at: htmlFile, title: "第三章函数", subject: "高一数学")
        XCTAssertEqual(htmlPkg.documentType, .htmlBundle)
        XCTAssertEqual(htmlPkg.entryRelativePath, "chapter3.html")

        let pdfFile = tempRoot.appendingPathComponent("exam.pdf")
        try makeValidOnePagePDFData().write(to: pdfFile)
        let pdfPkg = try importer.importFile(at: pdfFile, subject: "周测试卷")
        XCTAssertEqual(pdfPkg.documentType, .pdf)
        XCTAssertEqual(pdfPkg.title, "exam")
        XCTAssertEqual(pdfPkg.entryRelativePath, "exam.pdf")

        // 截断的 8 字节 "%PDF-1.7" 必须被 CoreGraphics 严格校验拒绝，且不产生落盘包
        let brokenStorage = tempRoot.appendingPathComponent("storage-broken-pdf", isDirectory: true)
        let brokenImporter = CoursewareArchiveImporter(storageRootURL: brokenStorage)
        XCTAssertThrowsError(try brokenImporter.importData(Data("%PDF-1.7".utf8), filename: "broken.pdf")) { error in
            guard case CoursewareImportError.invalidPDF = error else {
                XCTFail("期望抛出 invalidPDF，实际：\(error)")
                return
            }
        }
        let brokenLeftovers = (try? FileManager.default.contentsOfDirectory(atPath: brokenStorage.path)) ?? []
        XCTAssertTrue(brokenLeftovers.isEmpty)
    }

    // MARK: 4. 局域网 URL 主页面 + 同源子资源一键离线归档

    func testArchiveFromLANURLDownloadsSameOriginAssetsAndSkipsExternal() async throws {
        let server = HTTPServer(port: 0, logger: .disabled)
        await server.appendRoute("/course/index.html", for: [.GET]) { _ in
            let html = """
            <!doctype html>
            <html>
            <head>
              <title>双曲线互动课件</title>
              <link rel="stylesheet" href="/course/styles/main.css" />
              <script src="https://external.example.invalid/analytics.js"></script>
            </head>
            <body>
              <img src="img/diagram.svg" />
              <script src="/course/app.js"></script>
            </body>
            </html>
            """
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/html; charset=utf-8"]), body: Data(html.utf8))
        }
        await server.appendRoute("/course/styles/main.css", for: [.GET]) { _ in
            HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/css"]), body: Data("body { color: #111; }".utf8))
        }
        await server.appendRoute("/course/img/diagram.svg", for: [.GET]) { _ in
            HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "image/svg+xml"]), body: Data("<svg></svg>".utf8))
        }
        await server.appendRoute("/course/app.js", for: [.GET]) { _ in
            HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "application/javascript"]), body: Data("window.ready=true;".utf8))
        }

        let runTask = Task { try? await server.run() }
        try await server.waitUntilListening(timeout: 5)
        defer {
            Task {
                await server.stop(timeout: 1)
                runTask.cancel()
            }
        }

        let port: UInt16
        switch await server.listeningAddress {
        case .ip4(_, let p), .ip6(_, let p): port = p
        default:
            XCTFail("无法读取本地测试服务监听端口")
            return
        }

        let sourceURL = URL(string: "http://127.0.0.1:\(port)/course/index.html")!
        let storageDir = tempRoot.appendingPathComponent("storage-lan-archive", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)

        let archived = try await importer.archiveFromLANURL(sourceURL, subject: "解析几何")
        XCTAssertEqual(archived.documentType, .htmlBundle)
        XCTAssertEqual(archived.title, "双曲线互动课件")
        XCTAssertEqual(archived.subject, "解析几何")
        XCTAssertEqual(archived.extractedFileCount, 4) // index.html + 3 同源子资源（跳过外链）

        let archivedHTML = try String(contentsOf: archived.entryFileURL, encoding: .utf8)
        XCTAssertTrue(archivedHTML.contains("assets/0_main.css"))
        XCTAssertTrue(archivedHTML.contains("assets/1_diagram.svg"))
        XCTAssertTrue(archivedHTML.contains("assets/2_app.js"))
        // 外链未被下载，保持原样
        XCTAssertTrue(archivedHTML.contains("https://external.example.invalid/analytics.js"))

        // 验证超大子资源触发 maxUncompressedBytes 限制并自动清理临时包目录
        let tightStorageDir = tempRoot.appendingPathComponent("storage-lan-tight", isDirectory: true)
        let tightImporter = CoursewareArchiveImporter(storageRootURL: tightStorageDir, maxUncompressedBytes: 300)
        do {
            _ = try await tightImporter.archiveFromLANURL(sourceURL)
            XCTFail("期望超出 maxUncompressedBytes 时抛出 archiveTooLarge")
        } catch let error as CoursewareImportError {
            XCTAssertEqual(error, .archiveTooLarge(maxBytes: 300))
        }
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: tightStorageDir.path)) ?? []
        XCTAssertTrue(leftover.isEmpty)
    }

    func testArchiveFromLANURLRecursivelyFetchesExternalCSSAssetsAndRecordsMissing() async throws {
        let server = HTTPServer(port: 0, logger: .disabled)
        await server.appendRoute("/index.html", for: [.GET]) { _ in
            let html = #"<html><head><link rel="stylesheet" href="css/site.css"></head><body><h1>Test</h1></body></html>"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/html; charset=utf-8"]), body: Data(html.utf8))
        }
        await server.appendRoute("/css/site.css", for: [.GET]) { _ in
            let css = #"h1{background:url(../img/title.svg)} @import "nested.css";"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/css"]), body: Data(css.utf8))
        }
        await server.appendRoute("/css/nested.css", for: [.GET]) { _ in
            // 含循环 @import 与一个 404 缺项
            let css = #"@import "site.css"; p{background:url(../img/missing.png)}"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/css"]), body: Data(css.utf8))
        }
        await server.appendRoute("/img/title.svg", for: [.GET]) { _ in
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "image/svg+xml"]), body: Data(svg.utf8))
        }
        await server.appendRoute("/img/missing.png", for: [.GET]) { _ in
            HTTPResponse(statusCode: .notFound)
        }

        let runTask = Task { try? await server.run() }
        try await server.waitUntilListening(timeout: 5)
        defer {
            Task {
                await server.stop(timeout: 1)
                runTask.cancel()
            }
        }

        let port: UInt16
        switch await server.listeningAddress {
        case .ip4(_, let p), .ip6(_, let p): port = p
        default:
            XCTFail("无法读取测试服务端口")
            return
        }

        let sourceURL = URL(string: "http://127.0.0.1:\(port)/index.html")!
        let storageDir = tempRoot.appendingPathComponent("storage-css-recursive", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)
        let archived = try await importer.archiveFromLANURL(sourceURL)

        // index.html + assets/0_site.css + assets/1_title.svg + assets/2_nested.css 共 4 个成功文件
        XCTAssertEqual(archived.extractedFileCount, 4)
        let cssOnDisk = try String(
            contentsOf: archived.bundleDirectoryURL.appendingPathComponent("assets/0_site.css"),
            encoding: .utf8
        )
        // assets/0_site.css 与 assets/1_title.svg 位于同一 assets/ 目录，相对引用重写为 1_title.svg
        XCTAssertTrue(cssOnDisk.contains("url(1_title.svg)"))
        XCTAssertTrue(cssOnDisk.contains("\"2_nested.css\""))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: archived.bundleDirectoryURL.appendingPathComponent("assets/1_title.svg").path
            )
        )
        // 404 子资源应记录在 missingSubresources 中
        XCTAssertEqual(archived.missingSubresources, ["http://127.0.0.1:\(port)/img/missing.png"])
    }

    func testArchiveFromLANURLRewritesCSSWithSpacesUppercaseURLAndSkipsComments() async throws {
        let server = HTTPServer(port: 0, logger: .disabled)
        await server.appendRoute("/index.html", for: [.GET]) { _ in
            let html = #"<html><head><link rel="stylesheet" href="css/site.css"><style>/* url(../img/commented.svg) */ body{background:URL( img/title.svg )}</style></head><body><h1>Test</h1></body></html>"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/html; charset=utf-8"]), body: Data(html.utf8))
        }
        await server.appendRoute("/css/site.css", for: [.GET]) { _ in
            let css = #"/* url(../img/ghost.svg) */ h1{background:url(../img/title.svg)} h2{background:url( ../img/title.svg )} h3{background:URL(../img/title.svg)} h4{background:url("../img/title.svg")}"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/css"]), body: Data(css.utf8))
        }
        await server.appendRoute("/img/title.svg", for: [.GET]) { _ in
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "image/svg+xml"]), body: Data(svg.utf8))
        }

        let runTask = Task { try? await server.run() }
        try await server.waitUntilListening(timeout: 5)
        defer {
            Task {
                await server.stop(timeout: 1)
                runTask.cancel()
            }
        }

        let port: UInt16
        switch await server.listeningAddress {
        case .ip4(_, let p), .ip6(_, let p): port = p
        default:
            XCTFail("无法读取测试服务端口")
            return
        }

        let sourceURL = URL(string: "http://127.0.0.1:\(port)/index.html")!
        let storageDir = tempRoot.appendingPathComponent("storage-css-r7", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)
        let archived = try await importer.archiveFromLANURL(sourceURL)

        // 仅应归档 index.html + assets/0_site.css + assets/1_title.svg（注释内 ghost.svg/commented.svg 不被抓取）
        XCTAssertEqual(archived.extractedFileCount, 3)
        XCTAssertTrue(archived.missingSubresources.isEmpty)

        let cssOnDisk = try String(
            contentsOf: archived.bundleDirectoryURL.appendingPathComponent("assets/0_site.css"),
            encoding: .utf8
        )
        XCTAssertTrue(cssOnDisk.contains("h1{background:url(1_title.svg)}"))
        XCTAssertTrue(cssOnDisk.contains("h2{background:url(1_title.svg)}"))
        XCTAssertTrue(cssOnDisk.contains("h3{background:url(1_title.svg)}"))
        XCTAssertTrue(cssOnDisk.contains(#"h4{background:url("1_title.svg")}"#))
        XCTAssertFalse(cssOnDisk.contains("../img/title.svg"))

        let htmlOnDisk = try String(contentsOf: archived.entryFileURL, encoding: .utf8)
        XCTAssertTrue(htmlOnDisk.contains("body{background:url(assets/1_title.svg)}"))
    }

    func testN12ArchiveFromLANURLPreservesScriptNewURLAndRewritesStyleTagAndInlineStyle() async throws {
        let server = HTTPServer(port: 0, logger: .disabled)
        await server.appendRoute("/script.html", for: [.GET]) { req in
            let hostHeader = req.headers[HTTPHeader("Host")] ?? "127.0.0.1"
            let html = """
            <html>
            <head>
              <style>h1 { background: URL( img/title.svg ); }</style>
            </head>
            <body>
              <div style="background-image: URL('img/title.svg')">Hero</div>
              <script>const endpoint = new URL("http://\(hostHeader)/data.json"); document.body.textContent = "loaded";</script>
            </body>
            </html>
            """
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "text/html; charset=utf-8"]), body: Data(html.utf8))
        }
        await server.appendRoute("/img/title.svg", for: [.GET]) { _ in
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#
            return HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "image/svg+xml"]), body: Data(svg.utf8))
        }
        await server.appendRoute("/data.json", for: [.GET]) { _ in
            HTTPResponse(statusCode: .ok, headers: HTTPHeaders([.contentType: "application/json"]), body: Data("{}".utf8))
        }

        let runTask = Task { try? await server.run() }
        try await server.waitUntilListening(timeout: 5)
        defer {
            Task {
                await server.stop(timeout: 1)
                runTask.cancel()
            }
        }

        let capturedPort: UInt16
        switch await server.listeningAddress {
        case .ip4(_, let p), .ip6(_, let p): capturedPort = p
        default:
            XCTFail("无法读取本地测试服务监听端口")
            return
        }

        let sourceURL = URL(string: "http://127.0.0.1:\(capturedPort)/script.html")!
        let storageDir = tempRoot.appendingPathComponent("storage-n12", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)
        let archived = try await importer.archiveFromLANURL(sourceURL)

        let htmlOnDisk = try String(contentsOf: archived.entryFileURL, encoding: .utf8)
        // <script> 内的 new URL(...) 必须原封不动，绝不可被改写成 CSS url(...)
        XCTAssertTrue(htmlOnDisk.contains(#"new URL("http://127.0.0.1:\#(capturedPort)/data.json")"#))
        XCTAssertFalse(htmlOnDisk.contains("new url("))
        // <style> 标签体与标签内联 style="..." 中的大写 CSS URL(...) 必须正常离线改写
        XCTAssertTrue(htmlOnDisk.contains("h1 { background: url(assets/0_title.svg); }"))
        XCTAssertTrue(htmlOnDisk.contains("background-image: url('assets/0_title.svg')"))
        XCTAssertTrue(archived.missingSubresources.isEmpty)
    }

    func testN13ZIPWithRootDotfilesAndNestedManifestSelectsManifestEntry() throws {
        let storageDir = tempRoot.appendingPathComponent("storage-n13", isDirectory: true)
        let importer = CoursewareArchiveImporter(storageRootURL: storageDir)

        let hiddenZip = tempRoot.appendingPathComponent("hidden.zip")
        let archive = try Archive(url: hiddenZip, accessMode: .create)
        try addBytes(Data("*.tmp\n".utf8), path: ".gitignore", to: archive)
        try addBytes(Data("DEBUG=1\n".utf8), path: ".env", to: archive)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "pack/index.html", to: archive)
        try addBytes(Data("<html><title>B</title><body>B</body></html>".utf8), path: "pack/lesson.html", to: archive)
        try addBytes(Data(#"{"entryRelativePath":"lesson.html"}"#.utf8), path: "pack/inkbridge-manifest.json", to: archive)

        let pkg = try importer.importFile(at: hiddenZip)
        XCTAssertEqual(pkg.entryRelativePath, "pack/lesson.html")
        XCTAssertTrue((try String(contentsOf: pkg.entryFileURL, encoding: .utf8)).contains("<body>B</body>"))
    }

    // MARK: 辅助方法

    private func makeValidOnePagePDFData() -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 40))
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    private func addBytes(_ data: Data, path: String, to archive: Archive) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: .deflate
        ) { position, size in
            let start = Int(position)
            let end = min(start + size, data.count)
            return data.subdata(in: start..<end)
        }
    }
}
