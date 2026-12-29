import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest
import ZIPFoundation

private actor ReceivedPackageBox {
    var packages: [ImportedCoursewarePackage] = []
    func append(_ pkg: ImportedCoursewarePackage) {
        packages.append(pkg)
    }
    func all() -> [ImportedCoursewarePackage] { packages }
}

final class LANReceiverServerTests: XCTestCase {

    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-lan-server-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testLANNetworkHelperPrivateIPv4Classification() {
        XCTAssertTrue(LANNetworkHelper.isRFC1918PrivateIPv4("192.168.1.25"))
        XCTAssertTrue(LANNetworkHelper.isRFC1918PrivateIPv4("10.0.0.8"))
        XCTAssertTrue(LANNetworkHelper.isRFC1918PrivateIPv4("172.16.4.2"))
        XCTAssertTrue(LANNetworkHelper.isRFC1918PrivateIPv4("172.31.255.1"))
        XCTAssertFalse(LANNetworkHelper.isRFC1918PrivateIPv4("172.32.0.1"))
        XCTAssertFalse(LANNetworkHelper.isRFC1918PrivateIPv4("8.8.8.8"))
        // 枚举本机网卡不应崩溃
        _ = LANNetworkHelper.localIPv4Addresses()
    }

    func testFlyingFoxEndToEndUploadWebPageInfoBinaryAndMultipartPush() async throws {
        let storageDir = tempRoot.appendingPathComponent("lan-storage", isDirectory: true)
        let receivedBox = ReceivedPackageBox()

        let server = LANReceiverServer(
            configuration: LANReceiverConfiguration(
                port: 0,
                deviceName: "测试 iPad Pro 13",
                subjects: ["高一数学", "七年级几何"],
                storageRootURL: storageDir
            ),
            onCoursewareReceived: { pkg in
                await receivedBox.append(pkg)
            }
        )

        let port = try await server.start()
        XCTAssertGreaterThan(port, 0)
        let running = await server.isRunning
        XCTAssertTrue(running)

        // 1. 验证 GET / 返回清爽中文拖拽上传网页
        let rootURL = URL(string: "http://127.0.0.1:\(port)/")!
        let (rootData, rootResp) = try await URLSession.shared.data(from: rootURL)
        XCTAssertEqual((rootResp as? HTTPURLResponse)?.statusCode, 200)
        let rootHTML = String(data: rootData, encoding: .utf8) ?? ""
        XCTAssertTrue(rootHTML.contains("墨页 · 局域网课件发送"))
        XCTAssertTrue(rootHTML.contains("测试 iPad Pro 13"))
        XCTAssertTrue(rootHTML.contains("七年级几何"))

        // 2. 验证 GET /api/info 返回设备名、版本与主题列表
        let infoURL = URL(string: "http://127.0.0.1:\(port)/api/info")!
        let (infoData, infoResp) = try await URLSession.shared.data(from: infoURL)
        XCTAssertEqual((infoResp as? HTTPURLResponse)?.statusCode, 200)
        let info = try JSONDecoder().decode(LANServerInfoResponse.self, from: infoData)
        XCTAssertEqual(info.deviceName, "测试 iPad Pro 13")
        XCTAssertEqual(info.serviceVersion, InkBridgeKitInfo.version)
        XCTAssertEqual(info.subjects, ["高一数学", "七年级几何"])

        // 3. 验证 POST /api/push（原始二进制 + X-InkBridge-* Header，含中文 URL 编码）
        let pushURL = URL(string: "http://127.0.0.1:\(port)/api/push")!
        var binaryRequest = URLRequest(url: pushURL)
        binaryRequest.httpMethod = "POST"
        binaryRequest.setValue("text/html; charset=utf-8", forHTTPHeaderField: "Content-Type")
        binaryRequest.setValue("q18-q19.html", forHTTPHeaderField: "X-InkBridge-Filename")
        binaryRequest.setValue(
            "第18题压轴精讲".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
            forHTTPHeaderField: "X-InkBridge-Title"
        )
        binaryRequest.setValue(
            "高一数学".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
            forHTTPHeaderField: "X-InkBridge-Subject"
        )
        binaryRequest.httpBody = Data("<!doctype html><html><body><h1>第18题</h1></body></html>".utf8)

        let (binRespData, binResp) = try await URLSession.shared.data(for: binaryRequest)
        XCTAssertEqual((binResp as? HTTPURLResponse)?.statusCode, 201)
        let binReceipt = try JSONDecoder().decode(LANPushResponse.self, from: binRespData)
        XCTAssertTrue(binReceipt.ok)
        XCTAssertEqual(binReceipt.title, "第18题压轴精讲")
        XCTAssertEqual(binReceipt.subject, "高一数学")
        XCTAssertEqual(binReceipt.documentType, .htmlBundle)

        // 4. 验证 POST /api/push（multipart/form-data 上传真实 ZIP 课件包）
        let zipData = try makeSampleCoursewareZIPData()
        let boundary = "InkBridgeBoundary-\(UUID().uuidString)"
        let multipartBody = buildMultipartBody(
            boundary: boundary,
            fields: [
                ("title", "微积分交互实验包"),
                ("subject", "大学微积分")
            ],
            fileFieldName: "file",
            filename: "calculus-lab.zip",
            fileContentType: "application/zip",
            fileData: zipData
        )

        var mpRequest = URLRequest(url: pushURL)
        mpRequest.httpMethod = "POST"
        mpRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        mpRequest.httpBody = multipartBody

        let (mpRespData, mpResp) = try await URLSession.shared.data(for: mpRequest)
        XCTAssertEqual((mpResp as? HTTPURLResponse)?.statusCode, 201)
        let mpReceipt = try JSONDecoder().decode(LANPushResponse.self, from: mpRespData)
        XCTAssertTrue(mpReceipt.ok)
        XCTAssertEqual(mpReceipt.title, "微积分交互实验包")
        XCTAssertEqual(mpReceipt.subject, "大学微积分")
        XCTAssertEqual(mpReceipt.entryRelativePath, "lab/index.html")
        XCTAssertEqual(mpReceipt.extractedFileCount, 2)

        // 确认新主题已自动写入 /api/info，且回调已按顺序收到 2 份课件
        let (updatedInfoData, _) = try await URLSession.shared.data(from: infoURL)
        let updatedInfo = try JSONDecoder().decode(LANServerInfoResponse.self, from: updatedInfoData)
        XCTAssertTrue(updatedInfo.subjects.contains("大学微积分"))

        let received = await receivedBox.all()
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received[0].title, "第18题压轴精讲")
        XCTAssertEqual(received[1].title, "微积分交互实验包")
        XCTAssertTrue(FileManager.default.fileExists(atPath: received[1].entryFileURL.path))

        // 5. 验证上传含 Zip-Slip 的恶意 ZIP 返回 HTTP 422 且不触发回调
        let evilZipData = try makeMaliciousZipSlipData()
        var evilReq = URLRequest(url: pushURL)
        evilReq.httpMethod = "POST"
        evilReq.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        evilReq.setValue("evil.zip", forHTTPHeaderField: "X-InkBridge-Filename")
        evilReq.httpBody = evilZipData

        let (evilRespData, evilResp) = try await URLSession.shared.data(for: evilReq)
        XCTAssertEqual((evilResp as? HTTPURLResponse)?.statusCode, 422)
        let errReceipt = try JSONDecoder().decode(LANErrorResponse.self, from: evilRespData)
        XCTAssertFalse(errReceipt.ok)

        let receivedAfterEvil = await receivedBox.all()
        XCTAssertEqual(receivedAfterEvil.count, 2)

        // 6. 验证裸二进制上传缺失 X-InkBridge-Filename 时仍可通过魔数准确识别 ZIP 与 PDF
        var headerlessZIPReq = URLRequest(url: pushURL)
        headerlessZIPReq.httpMethod = "POST"
        headerlessZIPReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        headerlessZIPReq.httpBody = zipData
        let (hlZipData, hlZipResp) = try await URLSession.shared.data(for: headerlessZIPReq)
        XCTAssertEqual((hlZipResp as? HTTPURLResponse)?.statusCode, 201)
        let hlZipReceipt = try JSONDecoder().decode(LANPushResponse.self, from: hlZipData)
        XCTAssertTrue(hlZipReceipt.ok)
        XCTAssertEqual(hlZipReceipt.documentType, .htmlBundle)
        XCTAssertEqual(hlZipReceipt.entryRelativePath, "lab/index.html")

        var headerlessPDFReq = URLRequest(url: pushURL)
        headerlessPDFReq.httpMethod = "POST"
        headerlessPDFReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        headerlessPDFReq.httpBody = makeValidOnePagePDFData()
        let (hlPdfData, hlPdfResp) = try await URLSession.shared.data(for: headerlessPDFReq)
        XCTAssertEqual((hlPdfResp as? HTTPURLResponse)?.statusCode, 201)
        let hlPdfReceipt = try JSONDecoder().decode(LANPushResponse.self, from: hlPdfData)
        XCTAssertTrue(hlPdfReceipt.ok)
        XCTAssertEqual(hlPdfReceipt.documentType, .pdf)
        XCTAssertEqual(hlPdfReceipt.entryRelativePath, "handout.pdf")

        // 7. 截断伪造 PDF 返回 HTTP 422 拒绝
        var brokenPDFReq = URLRequest(url: pushURL)
        brokenPDFReq.httpMethod = "POST"
        brokenPDFReq.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
        brokenPDFReq.setValue("broken.pdf", forHTTPHeaderField: "X-InkBridge-Filename")
        brokenPDFReq.httpBody = Data("%PDF-1.7".utf8)
        let (_, brokenPDFResp) = try await URLSession.shared.data(for: brokenPDFReq)
        XCTAssertEqual((brokenPDFResp as? HTTPURLResponse)?.statusCode, 422)

        // 8. 验证 X-InkBridge-Entry Header 与 multipart entry 字段保留显式 HTML 入口
        let multiEntryZipData = try makeMultiEntryCoursewareZIPData()
        var headerEntryReq = URLRequest(url: pushURL)
        headerEntryReq.httpMethod = "POST"
        headerEntryReq.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        headerEntryReq.setValue("multi.zip", forHTTPHeaderField: "X-InkBridge-Filename")
        headerEntryReq.setValue("lesson.html", forHTTPHeaderField: "X-InkBridge-Entry")
        headerEntryReq.httpBody = multiEntryZipData
        let (heData, heResp) = try await URLSession.shared.data(for: headerEntryReq)
        XCTAssertEqual((heResp as? HTTPURLResponse)?.statusCode, 201)
        let heReceipt = try JSONDecoder().decode(LANPushResponse.self, from: heData)
        XCTAssertEqual(heReceipt.entryRelativePath, "lesson.html")

        let mpEntryBoundary = "InkBridgeEntryBoundary-\(UUID().uuidString)"
        let mpEntryBody = buildMultipartBody(
            boundary: mpEntryBoundary,
            fields: [
                ("title", "指定入口 B"),
                ("entry", "lesson.html")
            ],
            fileFieldName: "file",
            filename: "multi.zip",
            fileContentType: "application/zip",
            fileData: multiEntryZipData
        )
        var mpEntryReq = URLRequest(url: pushURL)
        mpEntryReq.httpMethod = "POST"
        mpEntryReq.setValue("multipart/form-data; boundary=\(mpEntryBoundary)", forHTTPHeaderField: "Content-Type")
        mpEntryReq.httpBody = mpEntryBody
        let (mpeData, mpeResp) = try await URLSession.shared.data(for: mpEntryReq)
        XCTAssertEqual((mpeResp as? HTTPURLResponse)?.statusCode, 201)
        let mpeReceipt = try JSONDecoder().decode(LANPushResponse.self, from: mpeData)
        XCTAssertEqual(mpeReceipt.entryRelativePath, "lesson.html")

        // 9. 无法识别的未知裸二进制在缺文件名时应被拒绝（HTTP 422）而非伪装为 HTML
        var unknownBinReq = URLRequest(url: pushURL)
        unknownBinReq.httpMethod = "POST"
        unknownBinReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        unknownBinReq.httpBody = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00, 0x01])
        let (_, unknownResp) = try await URLSession.shared.data(for: unknownBinReq)
        XCTAssertEqual((unknownResp as? HTTPURLResponse)?.statusCode, 422)

        let receivedFinal = await receivedBox.all()
        XCTAssertEqual(receivedFinal.count, 6)

        await server.stop()
        let runningAfterStop = await server.isRunning
        XCTAssertFalse(runningAfterStop)
    }

    func testLANReceiverPropagatesCallbackFailureAs422AndCleansUpBundle() async throws {
        struct DownstreamFailure: LocalizedError {
            var errorDescription: String? { "模拟 iPad 原生 PDF 导入失败" }
        }

        let storageDir = tempRoot.appendingPathComponent("lan-storage-callback-fail", isDirectory: true)
        let server = LANReceiverServer(
            configuration: LANReceiverConfiguration(
                port: 0,
                deviceName: "回调测试设备",
                subjects: ["数学"],
                storageRootURL: storageDir
            ),
            onCoursewareReceived: { _ in
                throw DownstreamFailure()
            }
        )

        let port = try await server.start()
        defer { Task { await server.stop() } }

        let pushURL = URL(string: "http://127.0.0.1:\(port)/api/push")!
        var req = URLRequest(url: pushURL)
        req.httpMethod = "POST"
        req.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
        req.setValue("valid.pdf", forHTTPHeaderField: "X-InkBridge-Filename")
        req.setValue("新主题不应入列".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), forHTTPHeaderField: "X-InkBridge-Subject")
        req.httpBody = makeValidOnePagePDFData()

        let (respData, resp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 422)
        let err = try JSONDecoder().decode(LANErrorResponse.self, from: respData)
        XCTAssertFalse(err.ok)
        XCTAssertTrue(err.error.contains("模拟 iPad 原生 PDF 导入失败"))

        // 确认失败后临时落盘包已被自动清理，且未污染 subjects
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: storageDir.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty)

        let (infoData, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/api/info")!)
        let info = try JSONDecoder().decode(LANServerInfoResponse.self, from: infoData)
        XCTAssertFalse(info.subjects.contains("新主题不应入列"))
    }

    // MARK: 辅助构造

    private func makeSampleCoursewareZIPData() throws -> Data {
        let zipURL = tempRoot.appendingPathComponent("sample-upload.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try addBytes(Data("<!doctype html><html><body>Calculus Lab</body></html>".utf8), path: "lab/index.html", to: archive)
        try addBytes(Data("body{margin:0;}".utf8), path: "lab/style.css", to: archive)
        return try Data(contentsOf: zipURL)
    }

    private func makeMultiEntryCoursewareZIPData() throws -> Data {
        let zipURL = tempRoot.appendingPathComponent("multi-entry-upload.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try addBytes(Data("<html><title>A</title><body>A</body></html>".utf8), path: "index.html", to: archive)
        try addBytes(Data("<html><title>B</title><body>B</body></html>".utf8), path: "lesson.html", to: archive)
        return try Data(contentsOf: zipURL)
    }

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

    private func makeMaliciousZipSlipData() throws -> Data {
        let zipURL = tempRoot.appendingPathComponent("evil-upload.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try addBytes(Data("<html></html>".utf8), path: "index.html", to: archive)
        try addBytes(Data("attack".utf8), path: "../outside.txt", to: archive)
        return try Data(contentsOf: zipURL)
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

    private func buildMultipartBody(
        boundary: String,
        fields: [(String, String)],
        fileFieldName: String,
        filename: String,
        fileContentType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: \(fileContentType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
