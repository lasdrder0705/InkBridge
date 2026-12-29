import Darwin
import FlyingFox
import FlyingSocks
import Foundation

// MARK: - 局域网网络接口探测

/// 本机单个活跃 IPv4 网络接口信息。
public struct LANInterfaceAddress: Codable, Hashable, Sendable {
    public var interfaceName: String
    public var address: String
    public var isPrivateLAN: Bool

    public init(interfaceName: String, address: String, isPrivateLAN: Bool) {
        self.interfaceName = interfaceName
        self.address = address
        self.isPrivateLAN = isPrivateLAN
    }
}

/// 局域网本机 IPv4 地址探测工具。
public enum LANNetworkHelper: Sendable {

    /// 枚举当前设备全部可用的非回环 IPv4 地址（优先排序 Wi-Fi `en0` 与局域网私网段）。
    public static func localIPv4Addresses() -> [LANInterfaceAddress] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var results: [LANInterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            let flags = Int32(ptr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback else { continue }
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }

            let ipBytes = hostname.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let ipString = String(decoding: ipBytes, as: UTF8.self)
            guard !ipString.isEmpty, !ipString.hasPrefix("169.254.") else { continue }

            let ifName = String(cString: ptr.pointee.ifa_name)
            results.append(LANInterfaceAddress(
                interfaceName: ifName,
                address: ipString,
                isPrivateLAN: isRFC1918PrivateIPv4(ipString)
            ))
        }

        return results.sorted { lhs, rhs in
            let lScore = priorityScore(lhs)
            let rScore = priorityScore(rhs)
            if lScore != rScore { return lScore > rScore }
            return lhs.address < rhs.address
        }
    }

    /// 返回最适合展示给同局域网电脑访问的首选 IPv4 地址（若无局域网连接则返回 nil）。
    public static func preferredLANIPv4Address() -> String? {
        localIPv4Addresses().first?.address
    }

    /// 判断是否为 RFC 1918 局域网私有 IPv4（`10.x`, `172.16-31.x`, `192.168.x`）。
    public static func isRFC1918PrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    private static func priorityScore(_ iface: LANInterfaceAddress) -> Int {
        var score = 0
        if iface.interfaceName == "en0" { score += 100 }
        else if iface.interfaceName.hasPrefix("en") { score += 70 }
        else if iface.interfaceName.hasPrefix("bridge") { score += 40 }
        if iface.isPrivateLAN { score += 50 }
        return score
    }
}

// MARK: - LAN 服务配置与响应载荷

/// `LANReceiverServer` 配置项。
public struct LANReceiverConfiguration: Sendable, Hashable {
    public var port: UInt16
    public var deviceName: String
    public var serviceVersion: String
    public var subjects: [String]
    public var storageRootURL: URL
    public var maxUploadBytes: Int

    public init(
        port: UInt16 = 8421,
        deviceName: String = "墨页 iPad",
        serviceVersion: String = InkBridgeKitInfo.version,
        subjects: [String] = ["未分类"],
        storageRootURL: URL,
        maxUploadBytes: Int = 200 * 1024 * 1024
    ) {
        self.port = port
        self.deviceName = deviceName
        self.serviceVersion = serviceVersion
        self.subjects = subjects
        self.storageRootURL = storageRootURL
        self.maxUploadBytes = maxUploadBytes
    }
}

/// `GET /api/info` 返回的服务与书架主题信息。
public struct LANServerInfoResponse: Codable, Hashable, Sendable {
    public var appName: String
    public var deviceName: String
    public var serviceVersion: String
    public var port: UInt16
    public var subjects: [String]
    public var acceptedExtensions: [String]
    public var maxUploadBytes: Int

    public init(
        appName: String = "墨页",
        deviceName: String,
        serviceVersion: String,
        port: UInt16,
        subjects: [String],
        acceptedExtensions: [String] = ["html", "htm", "zip", "pdf"],
        maxUploadBytes: Int
    ) {
        self.appName = appName
        self.deviceName = deviceName
        self.serviceVersion = serviceVersion
        self.port = port
        self.subjects = subjects
        self.acceptedExtensions = acceptedExtensions
        self.maxUploadBytes = maxUploadBytes
    }
}

/// `POST /api/push` 成功落盘后的 JSON 回执。
public struct LANPushResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var id: UUID
    public var title: String
    public var subject: String?
    public var documentType: NoteDocumentType
    public var entryRelativePath: String
    public var extractedFileCount: Int
    public var totalBytes: Int64

    public init(package: ImportedCoursewarePackage) {
        self.ok = true
        self.id = package.id
        self.title = package.title
        self.subject = package.subject
        self.documentType = package.documentType
        self.entryRelativePath = package.entryRelativePath
        self.extractedFileCount = package.extractedFileCount
        self.totalBytes = package.totalBytes
    }
}

/// 错误回执模型。
public struct LANErrorResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var error: String

    public init(error: String) {
        self.ok = false
        self.error = error
    }
}

// MARK: - LANReceiverServer（基于 FlyingFox）

/// 嵌入式局域网课件接收服务（基于 MIT 开源 `FlyingFox`）：
/// - `GET /`：中文拖拽上传网页
/// - `GET /api/info`：返回设备名、服务版本与现有主题分类列表
/// - `POST /api/push`：接收 `multipart/form-data` 或原始二进制上传并实时触发书架回调
public actor LANReceiverServer {
    public static let filenameHeader = HTTPHeader("X-InkBridge-Filename")
    public static let titleHeader = HTTPHeader("X-InkBridge-Title")
    public static let subjectHeader = HTTPHeader("X-InkBridge-Subject")
    public static let entryHeader = HTTPHeader("X-InkBridge-Entry")

    public typealias CoursewareReceivedHandler = @Sendable (ImportedCoursewarePackage) async throws -> Void

    private var configuration: LANReceiverConfiguration
    private let importer: CoursewareArchiveImporter
    private var onCoursewareReceived: CoursewareReceivedHandler?

    private var httpServer: HTTPServer?
    private var serverTask: Task<Void, Never>?
    private var activePort: UInt16?

    public init(
        configuration: LANReceiverConfiguration,
        importer: CoursewareArchiveImporter? = nil,
        onCoursewareReceived: CoursewareReceivedHandler? = nil
    ) {
        self.configuration = configuration
        self.importer = importer ?? CoursewareArchiveImporter(storageRootURL: configuration.storageRootURL)
        self.onCoursewareReceived = onCoursewareReceived
    }

    public var isRunning: Bool {
        activePort != nil
    }

    public var boundPort: UInt16? {
        activePort
    }

    /// 返回局域网内其他设备可直接打开的访问 URL 列表。
    public var accessURLStrings: [String] {
        guard let port = activePort else { return [] }
        let lanIPs = LANNetworkHelper.localIPv4Addresses().map(\.address)
        if lanIPs.isEmpty {
            return ["http://127.0.0.1:\(port)"]
        }
        return lanIPs.map { "http://\($0):\(port)" }
    }

    /// 动态更新现有主题列表（`GET /api/info` 与拖拽页会即时反映）。
    public func updateSubjects(_ subjects: [String]) {
        configuration.subjects = subjects
    }

    /// 动态更新收到新课件时的实时回调。
    public func setOnCoursewareReceived(_ handler: CoursewareReceivedHandler?) {
        self.onCoursewareReceived = handler
    }

    /// 启动 FlyingFox 嵌入式 HTTP 服务并返回实际监听端口号（配置 `port: 0` 时返回系统分配的空闲端口）。
    @discardableResult
    public func start() async throws -> UInt16 {
        if let port = activePort {
            return port
        }

        let server = HTTPServer(
            port: configuration.port,
            timeout: 30,
            logger: .disabled
        )

        await server.appendRoute("/", for: [.GET]) { [weak self] _ in
            guard let self else {
                return Self.jsonErrorResponse(status: .serviceUnavailable, message: "服务已停止")
            }
            let info = await self.currentInfoResponse()
            let html = Self.renderUploadWebPage(info: info)
            return HTTPResponse(
                statusCode: .ok,
                headers: Self.corsHeaders(contentType: "text/html; charset=utf-8"),
                body: Data(html.utf8)
            )
        }

        await server.appendRoute("/api/info", for: [.GET]) { [weak self] _ in
            guard let self else {
                return Self.jsonErrorResponse(status: .serviceUnavailable, message: "服务已停止")
            }
            let info = await self.currentInfoResponse()
            return Self.jsonResponse(status: .ok, encodable: info)
        }

        await server.appendRoute("/api/info", for: [.OPTIONS]) { _ in
            HTTPResponse(statusCode: .noContent, headers: Self.corsHeaders())
        }

        await server.appendRoute("/api/push", for: [.OPTIONS]) { _ in
            HTTPResponse(statusCode: .noContent, headers: Self.corsHeaders())
        }

        await server.appendRoute("/api/push", for: [.POST]) { [weak self] request in
            guard let self else {
                return Self.jsonErrorResponse(status: .serviceUnavailable, message: "服务已停止")
            }
            return await self.handlePushRequest(request)
        }

        let runTask = Task {
            do {
                try await server.run()
            } catch {
                // 正常 stop() 或端口释放引起的退出由停止流程处理
            }
        }

        do {
            try await server.waitUntilListening(timeout: 5)
        } catch {
            runTask.cancel()
            await server.stop(timeout: 0)
            throw error
        }

        let resolvedPort: UInt16
        if let address = await server.listeningAddress {
            switch address {
            case .ip4(_, let port), .ip6(_, let port):
                resolvedPort = port
            case .unix:
                resolvedPort = configuration.port
            }
        } else {
            resolvedPort = configuration.port
        }

        self.httpServer = server
        self.serverTask = runTask
        self.activePort = resolvedPort
        return resolvedPort
    }

    /// 停止服务并释放监听端口。
    public func stop() async {
        let server = self.httpServer
        let task = self.serverTask
        self.httpServer = nil
        self.serverTask = nil
        self.activePort = nil

        if let server {
            await server.stop(timeout: 2)
        }
        task?.cancel()
    }

    // MARK: 请求处理

    private func currentInfoResponse() -> LANServerInfoResponse {
        LANServerInfoResponse(
            deviceName: configuration.deviceName,
            serviceVersion: configuration.serviceVersion,
            port: activePort ?? configuration.port,
            subjects: configuration.subjects,
            maxUploadBytes: configuration.maxUploadBytes
        )
    }

    private func handlePushRequest(_ request: HTTPRequest) async -> HTTPResponse {
        let rawBody: Data
        do {
            rawBody = try await request.bodyData
        } catch {
            return Self.jsonErrorResponse(status: .badRequest, message: "读取上传请求体失败：\(error.localizedDescription)")
        }

        guard !rawBody.isEmpty else {
            return Self.jsonErrorResponse(status: .badRequest, message: "上传内容不能为空。")
        }

        if rawBody.count > configuration.maxUploadBytes {
            return Self.jsonErrorResponse(
                status: .payloadTooLarge,
                message: "文件大小超出上限（\(configuration.maxUploadBytes / (1024 * 1024)) MB）。"
            )
        }

        let contentType = request.headers[.contentType] ?? ""
        var fileData: Data
        var filename: String?
        var title: String?
        var subject: String?
        var entryRelativePath: String?

        if contentType.lowercased().contains("multipart/form-data"),
           let boundary = Self.extractMultipartBoundary(from: contentType) {
            let parsed = Self.parseMultipartFormData(rawBody, boundary: boundary)
            guard let uploaded = parsed.fileData, !uploaded.isEmpty else {
                return Self.jsonErrorResponse(status: .badRequest, message: "未在 multipart 表单中找到有效文件字段。")
            }
            fileData = uploaded
            filename = parsed.filename
            title = parsed.fields["title"]
            subject = parsed.fields["subject"]
            entryRelativePath = parsed.fields["entry"] ?? parsed.fields["entryRelativePath"]
            if filename == nil {
                filename = parsed.fields["filename"]
            }
        } else {
            fileData = rawBody
        }

        // 兼容 HTTP Header 传递元信息（支持原始 UTF-8 与 URL 百分号编码）
        if filename == nil, let headerFilename = Self.decodeHeaderValue(request.headers[Self.filenameHeader]) {
            filename = headerFilename
        }
        if title == nil, let headerTitle = Self.decodeHeaderValue(request.headers[Self.titleHeader]) {
            title = headerTitle
        }
        if subject == nil, let headerSubject = Self.decodeHeaderValue(request.headers[Self.subjectHeader]) {
            subject = headerSubject
        }
        if entryRelativePath == nil, let headerEntry = Self.decodeHeaderValue(request.headers[Self.entryHeader]) {
            entryRelativePath = headerEntry
        }

        // 兼容 Query 参数兜底
        for queryItem in request.query {
            let name = queryItem.name.lowercased()
            if name == "filename", filename == nil { filename = queryItem.value }
            if name == "title", title == nil { title = queryItem.value }
            if name == "subject", subject == nil { subject = queryItem.value }
            if (name == "entry" || name == "entryrelativepath"), entryRelativePath == nil {
                entryRelativePath = queryItem.value
            }
        }

        let resolvedFilename = filename ?? ""

        do {
            let package = try importer.importData(
                fileData,
                filename: resolvedFilename,
                title: title,
                subject: subject,
                preferredEntryRelativePath: entryRelativePath
            )

            // 下游业务回调（如 iPad 原生 PDF 导入）若抛错，自动清理落盘临时包并返回 HTTP 422，绝不误报 201
            if let handler = onCoursewareReceived {
                do {
                    try await handler(package)
                } catch {
                    try? FileManager.default.removeItem(at: package.bundleDirectoryURL)
                    return Self.jsonErrorResponse(status: .unprocessableContent, message: error.localizedDescription)
                }
            }

            // 回调确认成功后，再将新主题纳入已知主题列表
            if let pkgSubject = package.subject, !configuration.subjects.contains(pkgSubject) {
                configuration.subjects.append(pkgSubject)
            }

            return Self.jsonResponse(status: .created, encodable: LANPushResponse(package: package))
        } catch let importError as CoursewareImportError {
            let status: HTTPStatusCode
            switch importError {
            case .unsafeArchivePath, .symlinkEntryNotAllowed, .unsupportedFileType, .entryHTMLNotFound, .invalidEntryPath, .invalidArchive, .invalidPDF:
                status = .unprocessableContent
            case .archiveTooLarge:
                status = .payloadTooLarge
            default:
                status = .badRequest
            }
            return Self.jsonErrorResponse(status: status, message: importError.localizedDescription)
        } catch {
            return Self.jsonErrorResponse(status: .internalServerError, message: error.localizedDescription)
        }
    }

    // MARK: Multipart 解析器（纯二进制 Data 安全解析）

    internal struct MultipartParseResult: Sendable {
        var fileData: Data?
        var filename: String?
        var fields: [String: String] = [:]
    }

    internal static func extractMultipartBoundary(from contentType: String) -> String? {
        for segment in contentType.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    internal static func parseMultipartFormData(_ body: Data, boundary: String) -> MultipartParseResult {
        var result = MultipartParseResult()
        let delimiter = Data("--\(boundary)".utf8)
        let headerSeparator = Data("\r\n\r\n".utf8)
        let crlf = Data("\r\n".utf8)

        var searchStart = body.startIndex
        var partRanges: [Range<Data.Index>] = []

        while let boundaryRange = body.range(of: delimiter, options: [], in: searchStart..<body.endIndex) {
            if !partRanges.isEmpty {
                let prevIndex = partRanges.count - 1
                partRanges[prevIndex] = partRanges[prevIndex].lowerBound..<boundaryRange.lowerBound
            }
            var afterBoundary = boundaryRange.upperBound
            // 结束标记 `--boundary--`
            if afterBoundary + 2 <= body.endIndex,
               body[afterBoundary] == UInt8(ascii: "-"),
               body[afterBoundary + 1] == UInt8(ascii: "-") {
                break
            }
            if afterBoundary + 2 <= body.endIndex,
               body[afterBoundary..<(afterBoundary + 2)] == crlf {
                afterBoundary += 2
            }
            partRanges.append(afterBoundary..<body.endIndex)
            searchStart = afterBoundary
        }

        for range in partRanges {
            guard range.lowerBound < range.upperBound else { continue }
            guard let sepRange = body.range(of: headerSeparator, options: [], in: range) else { continue }

            let headerData = body[range.lowerBound..<sepRange.lowerBound]
            guard let headerString = String(data: headerData, encoding: .utf8) else { continue }

            var payloadEnd = range.upperBound
            if payloadEnd >= sepRange.upperBound + 2,
               body[(payloadEnd - 2)..<payloadEnd] == crlf {
                payloadEnd -= 2
            }
            let payloadData = Data(body[sepRange.upperBound..<payloadEnd])

            guard let disposition = extractContentDisposition(from: headerString) else { continue }
            let fieldName = disposition.name

            if let partFilename = disposition.filename {
                result.filename = partFilename
                result.fileData = payloadData
            } else if fieldName == "file" && result.fileData == nil {
                result.fileData = payloadData
            } else if let name = fieldName, let value = String(data: payloadData, encoding: .utf8) {
                result.fields[name] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return result
    }

    private static func extractContentDisposition(from headers: String) -> (name: String?, filename: String?)? {
        for line in headers.components(separatedBy: "\r\n") {
            guard line.lowercased().hasPrefix("content-disposition:") else { continue }
            let name = extractQuotedParameter("name", in: line)
            let filename = extractQuotedParameter("filename", in: line)
            return (name, filename)
        }
        return nil
    }

    private static func extractQuotedParameter(_ key: String, in line: String) -> String? {
        let pattern = "(?i)\\b\(key)=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let val = ns.substring(with: match.range(at: 1))
        return val.isEmpty ? nil : val
    }

    private static func decodeHeaderValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let decoded = trimmed.removingPercentEncoding, !decoded.isEmpty {
            return decoded
        }
        return trimmed
    }

    // MARK: HTTP 响应与内置中文拖拽上传页

    private static func corsHeaders(contentType: String? = nil) -> HTTPHeaders {
        var headers = HTTPHeaders()
        if let contentType {
            headers[.contentType] = contentType
        }
        headers[HTTPHeader("Access-Control-Allow-Origin")] = "*"
        headers[HTTPHeader("Access-Control-Allow-Methods")] = "GET, POST, OPTIONS"
        headers[HTTPHeader("Access-Control-Allow-Headers")] = "Content-Type, X-InkBridge-Filename, X-InkBridge-Title, X-InkBridge-Subject, X-InkBridge-Entry"
        return headers
    }

    private static func jsonResponse<T: Encodable>(status: HTTPStatusCode, encodable: T) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(encodable)) ?? Data("{}".utf8)
        return HTTPResponse(
            statusCode: status,
            headers: corsHeaders(contentType: "application/json; charset=utf-8"),
            body: data
        )
    }

    private static func jsonErrorResponse(status: HTTPStatusCode, message: String) -> HTTPResponse {
        jsonResponse(status: status, encodable: LANErrorResponse(error: message))
    }

    /// 渲染清爽克制的中文局域网拖拽上传网页（零 Emoji，零外网依赖）。
    public static func renderUploadWebPage(info: LANServerInfoResponse) -> String {
        let escapedDevice = escapeHTML(info.deviceName)
        let subjectOptions = info.subjects
            .map { "<option value=\"\(escapeHTML($0))\"></option>" }
            .joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>墨页 · 局域网课件发送台</title>
          <style>
            :root {
              --bg: #F6F5F1;
              --surface: #FFFFFF;
              --ink: #181A1F;
              --muted: #5A6270;
              --border: #E2E4E9;
              --accent: #1E78FF;
              --accent-hover: #1462D8;
              --accent-soft: #EEF5FF;
              --ok: #047857;
              --ok-bg: #ECFDF5;
              --err: #B91C1C;
              --err-bg: #FEF2F2;
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              min-height: 100vh;
              display: grid;
              place-items: center;
              padding: 24px;
              background: var(--bg);
              color: var(--ink);
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif;
            }
            .shell {
              width: 100%;
              max-width: 520px;
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 18px;
              padding: 28px;
              box-shadow: 0 12px 36px rgba(15, 23, 42, 0.06);
            }
            .top-row {
              display: flex;
              align-items: center;
              justify-content: space-between;
              margin-bottom: 20px;
            }
            .brand {
              display: flex;
              align-items: center;
              gap: 10px;
            }
            .brand-badge {
              width: 34px;
              height: 34px;
              border-radius: 9px;
              background: var(--accent);
              display: grid;
              place-items: center;
              color: #FFFFFF;
            }
            .brand h1 {
              margin: 0;
              font-size: 18px;
              font-weight: 700;
              letter-spacing: -0.01em;
            }
            .device-tag {
              font-size: 12px;
              font-weight: 600;
              color: var(--accent);
              background: var(--accent-soft);
              padding: 4px 10px;
              border-radius: 999px;
            }
            .dropzone {
              border: 1.5px dashed #C7CED9;
              border-radius: 14px;
              padding: 32px 20px;
              text-align: center;
              cursor: pointer;
              background: #FAFBFD;
              transition: border-color 0.16s ease, background-color 0.16s ease;
            }
            .dropzone.dragging {
              border-color: var(--accent);
              background: var(--accent-soft);
            }
            .dropzone svg {
              color: var(--accent);
              margin-bottom: 10px;
            }
            .drop-title {
              font-size: 15px;
              font-weight: 600;
              margin-bottom: 4px;
            }
            .drop-hint {
              font-size: 12px;
              color: var(--muted);
            }
            .selected-file {
              margin-top: 12px;
              font-size: 13px;
              font-weight: 600;
              color: var(--accent);
              word-break: break-all;
            }
            .fields {
              margin-top: 18px;
              display: grid;
              gap: 12px;
            }
            .field label {
              display: block;
              font-size: 12px;
              font-weight: 600;
              color: var(--muted);
              margin-bottom: 5px;
            }
            .field input {
              width: 100%;
              height: 40px;
              padding: 0 12px;
              border: 1px solid var(--border);
              border-radius: 10px;
              font-size: 14px;
              color: var(--ink);
              background: var(--surface);
            }
            .field input:focus {
              outline: none;
              border-color: var(--accent);
              box-shadow: 0 0 0 3px rgba(30, 120, 255, 0.14);
            }
            .submit-btn {
              margin-top: 18px;
              width: 100%;
              height: 44px;
              border: none;
              border-radius: 11px;
              background: var(--accent);
              color: #FFFFFF;
              font-size: 14px;
              font-weight: 600;
              cursor: pointer;
              transition: background-color 0.15s ease;
            }
            .submit-btn:hover:not(:disabled) { background: var(--accent-hover); }
            .submit-btn:disabled { opacity: 0.48; cursor: not-allowed; }
            .status {
              margin-top: 14px;
              padding: 10px 12px;
              border-radius: 10px;
              font-size: 13px;
              display: none;
            }
            .status.ok { display: block; background: var(--ok-bg); color: var(--ok); }
            .status.err { display: block; background: var(--err-bg); color: var(--err); }
          </style>
        </head>
        <body>
          <main class="shell">
            <div class="top-row">
              <div class="brand">
                <div class="brand-badge" aria-hidden="true">
                  <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                    <path d="M12 19l7-7 3 3-7 7-3-3z"></path>
                    <path d="M18 13l-1.5-7.5L2 2l3.5 14.5L13 18l5-5z"></path>
                  </svg>
                </div>
                <h1>墨页 · 局域网课件发送</h1>
              </div>
              <span class="device-tag">\(escapedDevice)</span>
            </div>

            <form id="push-form">
              <div id="dropzone" class="dropzone" tabindex="0" role="button" aria-label="拖拽或选择课件文件">
                <svg width="32" height="32" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
                  <path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"></path>
                  <polyline points="17 8 12 3 7 8"></polyline>
                  <line x1="12" y1="3" x2="12" y2="15"></line>
                </svg>
                <div class="drop-title">拖拽 .html / .zip / .pdf 课件至此处</div>
                <div class="drop-hint">或点击浏览本地文件，发送后 iPad 书架实时同步</div>
                <div id="selected-file" class="selected-file"></div>
                <input id="file-input" type="file" accept=".html,.htm,.zip,.pdf" hidden />
              </div>

              <div class="fields">
                <div class="field">
                  <label for="title-input">课件标题（可选，默认取文件名）</label>
                  <input id="title-input" name="title" type="text" placeholder="例如：第1章 相交线与平行线" />
                </div>
                <div class="field">
                  <label for="subject-input">归入主题分类</label>
                  <input id="subject-input" name="subject" list="subject-list" type="text" placeholder="选择已有主题或输入新主题" />
                  <datalist id="subject-list">
                    \(subjectOptions)
                  </datalist>
                </div>
              </div>

              <button id="submit-btn" class="submit-btn" type="submit" disabled>发送到 iPad</button>
              <div id="status-box" class="status" role="status" aria-live="polite"></div>
            </form>
          </main>

          <script>
            (function () {
              var dropzone = document.getElementById('dropzone');
              var fileInput = document.getElementById('file-input');
              var selectedFileLabel = document.getElementById('selected-file');
              var titleInput = document.getElementById('title-input');
              var subjectInput = document.getElementById('subject-input');
              var submitBtn = document.getElementById('submit-btn');
              var statusBox = document.getElementById('status-box');
              var chosenFile = null;

              function setFile(file) {
                if (!file) return;
                chosenFile = file;
                selectedFileLabel.textContent = file.name + ' (' + (file.size / 1024).toFixed(1) + ' KB)';
                if (!titleInput.value.trim()) {
                  titleInput.value = file.name.replace(/\\.[^.]+$/, '');
                }
                submitBtn.disabled = false;
                statusBox.className = 'status';
              }

              dropzone.addEventListener('click', function () { fileInput.click(); });
              dropzone.addEventListener('keydown', function (e) {
                if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); fileInput.click(); }
              });
              fileInput.addEventListener('change', function () {
                if (fileInput.files && fileInput.files[0]) setFile(fileInput.files[0]);
              });

              ['dragenter', 'dragover'].forEach(function (ev) {
                dropzone.addEventListener(ev, function (e) {
                  e.preventDefault();
                  dropzone.classList.add('dragging');
                });
              });
              ['dragleave', 'drop'].forEach(function (ev) {
                dropzone.addEventListener(ev, function (e) {
                  e.preventDefault();
                  dropzone.classList.remove('dragging');
                });
              });
              dropzone.addEventListener('drop', function (e) {
                if (e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0]) {
                  setFile(e.dataTransfer.files[0]);
                }
              });

              document.getElementById('push-form').addEventListener('submit', async function (e) {
                e.preventDefault();
                if (!chosenFile) return;
                submitBtn.disabled = true;
                submitBtn.textContent = '正在发送...';
                statusBox.className = 'status';

                var form = new FormData();
                form.append('file', chosenFile, chosenFile.name);
                if (titleInput.value.trim()) form.append('title', titleInput.value.trim());
                if (subjectInput.value.trim()) form.append('subject', subjectInput.value.trim());

                try {
                  var resp = await fetch('/api/push', { method: 'POST', body: form });
                  var payload = await resp.json();
                  if (!resp.ok || !payload.ok) {
                    throw new Error(payload.error || ('上传失败 (' + resp.status + ')'));
                  }
                  statusBox.textContent = '已送达 iPad：「' + payload.title + '」（入口：' + payload.entryRelativePath + '）';
                  statusBox.className = 'status ok';
                } catch (err) {
                  statusBox.textContent = err.message || '发送失败，请确认与 iPad 处于同一局域网。';
                  statusBox.className = 'status err';
                } finally {
                  submitBtn.disabled = false;
                  submitBtn.textContent = '发送到 iPad';
                }
              });
            })();
          </script>
        </body>
        </html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
