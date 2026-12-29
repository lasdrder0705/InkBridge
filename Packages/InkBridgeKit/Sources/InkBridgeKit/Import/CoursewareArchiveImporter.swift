import CoreGraphics
import Foundation
import ZIPFoundation

// MARK: - 导入结果与错误类型

/// 已落盘至本地沙盒的课件或讲义包元数据。
public struct ImportedCoursewarePackage: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var subject: String?
    public var documentType: NoteDocumentType
    /// 课件包根目录（位于 `storageRootURL/<id>/`）。
    public var bundleDirectoryURL: URL
    /// 入口文件完整路径（`.html` / `.htm` / `.pdf`）。
    public var entryFileURL: URL
    /// 入口文件相对于 `bundleDirectoryURL` 的相对路径。
    public var entryRelativePath: String
    public var extractedFileCount: Int
    public var totalBytes: Int64
    public var sourceURL: URL?
    /// 局域网离线归档时未能成功抓取的同源子资源列表（完整成功时为空数组）。
    public var missingSubresources: [String]
    public var importedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        subject: String? = nil,
        documentType: NoteDocumentType,
        bundleDirectoryURL: URL,
        entryFileURL: URL,
        entryRelativePath: String,
        extractedFileCount: Int,
        totalBytes: Int64,
        sourceURL: URL? = nil,
        missingSubresources: [String] = [],
        importedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subject = subject
        self.documentType = documentType
        self.bundleDirectoryURL = bundleDirectoryURL
        self.entryFileURL = entryFileURL
        self.entryRelativePath = entryRelativePath
        self.extractedFileCount = extractedFileCount
        self.totalBytes = totalBytes
        self.sourceURL = sourceURL
        self.missingSubresources = missingSubresources
        self.importedAt = importedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subject, documentType
        case bundleDirectoryURL, entryFileURL, entryRelativePath
        case extractedFileCount, totalBytes, sourceURL
        case missingSubresources, importedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        documentType = try c.decode(NoteDocumentType.self, forKey: .documentType)
        bundleDirectoryURL = try c.decode(URL.self, forKey: .bundleDirectoryURL)
        entryFileURL = try c.decode(URL.self, forKey: .entryFileURL)
        entryRelativePath = try c.decode(String.self, forKey: .entryRelativePath)
        extractedFileCount = try c.decode(Int.self, forKey: .extractedFileCount)
        totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        sourceURL = try c.decodeIfPresent(URL.self, forKey: .sourceURL)
        missingSubresources = try c.decodeIfPresent([String].self, forKey: .missingSubresources) ?? []
        importedAt = try c.decode(Date.self, forKey: .importedAt)
    }
}

/// 课件导入与解包错误类型。
public enum CoursewareImportError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedFileType(String)
    case emptyPayload
    case invalidArchive(String)
    case invalidPDF(String)
    case unsafeArchivePath(String)
    case symlinkEntryNotAllowed(String)
    case archiveTooLarge(maxBytes: Int64)
    case entryHTMLNotFound
    case invalidEntryPath(String)
    case invalidRemoteURL(String)
    case remoteFetchFailed(statusCode: Int?, detail: String)
    case fileSystemError(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let ext):
            return "不支持的文件格式：\(ext.isEmpty ? "未知类型" : ext)（仅支持 .zip / .html / .htm / .pdf）。"
        case .emptyPayload:
            return "导入的文件内容为空。"
        case .invalidArchive(let detail):
            return "ZIP 压缩包损坏或无法读取：\(detail)"
        case .invalidPDF(let detail):
            return "无效或已损坏的 PDF 文件：\(detail)"
        case .unsafeArchivePath(let path):
            return "检测到非法路径穿越条目，已阻止解压：\(path)"
        case .symlinkEntryNotAllowed(let path):
            return "出于安全限制，ZIP 课件中不允许包含符号链接：\(path)"
        case .archiveTooLarge(let maxBytes):
            return "解压后体积超出安全上限（\(maxBytes / (1024 * 1024)) MB）。"
        case .entryHTMLNotFound:
            return "ZIP 课件包中未找到可作为入口的 .html / .htm 文件。"
        case .invalidEntryPath(let path):
            return "指定的 HTML 入口路径无效或不存在：\(path)"
        case .invalidRemoteURL(let raw):
            return "无效的局域网课件地址：\(raw)"
        case .remoteFetchFailed(let code, let detail):
            if let code {
                return "抓取远端课件失败（HTTP \(code)）：\(detail)"
            }
            return "抓取远端课件失败：\(detail)"
        case .fileSystemError(let detail):
            return "本地文件写入失败：\(detail)"
        }
    }
}

// MARK: - CoursewareArchiveImporter

/// 基于 `ZIPFoundation` 的安全课件导入引擎：
/// - 安全 ZIP 解包（严格防御 `../` Zip-Slip 路径穿越与符号链接逃逸，自动定位入口 `.html`）
/// - 单 `.html` / `.htm` 与 `.pdf` 文件导入
/// - 局域网 URL 主页面 + 同源子资源一键离线归档为本地课件包
public final class CoursewareArchiveImporter: Sendable {
    public let storageRootURL: URL
    public let maxUncompressedBytes: Int64
    public let maxEntryCount: Int
    private let urlSession: URLSession

    public init(
        storageRootURL: URL,
        maxUncompressedBytes: Int64 = 512 * 1024 * 1024,
        maxEntryCount: Int = 5_000,
        urlSession: URLSession = .shared
    ) {
        self.storageRootURL = storageRootURL
        self.maxUncompressedBytes = maxUncompressedBytes
        self.maxEntryCount = maxEntryCount
        self.urlSession = urlSession
    }

    // MARK: 统一文件 / 二进制导入入口

    /// 自动识别本地文件扩展名（`.zip` / `.html` / `.htm` / `.pdf`）并导入至本地课件仓库。
    public func importFile(
        at sourceURL: URL,
        title: String? = nil,
        subject: String? = nil,
        preferredEntryRelativePath: String? = nil
    ) throws -> ImportedCoursewarePackage {
        let ext = sourceURL.pathExtension.lowercased()
        switch ext {
        case "zip":
            return try importZIPArchive(
                at: sourceURL,
                title: title,
                subject: subject,
                preferredEntryRelativePath: preferredEntryRelativePath
            )
        case "html", "htm":
            return try importSingleHTML(at: sourceURL, title: title, subject: subject)
        case "pdf":
            return try importPDF(at: sourceURL, title: title, subject: subject)
        default:
            throw CoursewareImportError.unsupportedFileType(ext)
        }
    }

    /// 从内存二进制流导入课件（供 `LANReceiverServer` HTTP 上传直接调用）。
    public func importData(
        _ data: Data,
        filename: String,
        title: String? = nil,
        subject: String? = nil,
        preferredEntryRelativePath: String? = nil
    ) throws -> ImportedCoursewarePackage {
        guard !data.isEmpty else {
            throw CoursewareImportError.emptyPayload
        }

        let safeFilename = sanitizedFileName(filename, fallback: inferDefaultFilename(from: data))
        let ext = resolveExtension(filename: safeFilename, data: data)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkbridge-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFileName: String
        if URL(fileURLWithPath: safeFilename).pathExtension.isEmpty {
            tempFileName = "\(safeFilename).\(ext)"
        } else {
            tempFileName = safeFilename
        }
        let tempFileURL = tempDir.appendingPathComponent(tempFileName)
        try data.write(to: tempFileURL, options: .atomic)

        let resolvedTitle = resolvedPackageTitle(explicit: title, fallbackFilename: safeFilename)
        switch ext {
        case "zip":
            return try importZIPArchive(
                at: tempFileURL,
                title: resolvedTitle,
                subject: subject,
                preferredEntryRelativePath: preferredEntryRelativePath
            )
        case "html", "htm":
            return try importSingleHTML(at: tempFileURL, title: resolvedTitle, subject: subject)
        case "pdf":
            return try importPDF(at: tempFileURL, title: resolvedTitle, subject: subject)
        default:
            throw CoursewareImportError.unsupportedFileType(ext)
        }
    }

    // MARK: 1. 安全 ZIP 课件解包（ZIPFoundation + Zip-Slip 强校验）

    public func importZIPArchive(
        at zipURL: URL,
        title: String? = nil,
        subject: String? = nil,
        preferredEntryRelativePath: String? = nil
    ) throws -> ImportedCoursewarePackage {
        let fm = FileManager.default
        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw CoursewareImportError.invalidArchive(error.localizedDescription)
        }

        let packageID = UUID()
        let bundleDir = try createBundleDirectory(id: packageID)
        let canonicalRoot = bundleDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        var entryCount = 0
        var totalExtractedBytes: Int64 = 0
        var extractedFiles: [(relativePath: String, url: URL, size: Int64)] = []

        do {
            for entry in archive {
                let rawPath = entry.path

                // 忽略 macOS Finder 产生的无害元数据目录
                if shouldIgnoreMetadataEntry(rawPath) {
                    continue
                }

                // 严禁符号链接逃逸
                if entry.type == .symlink {
                    throw CoursewareImportError.symlinkEntryNotAllowed(rawPath)
                }

                // 严格防御 Zip-Slip（绝对路径、反斜杠穿越、空字节、.. 组件）
                let safeRelativePath = try validateArchiveEntryPath(rawPath)

                entryCount += 1
                if entryCount > maxEntryCount {
                    throw CoursewareImportError.archiveTooLarge(maxBytes: maxUncompressedBytes)
                }

                totalExtractedBytes += Int64(entry.uncompressedSize)
                if totalExtractedBytes > maxUncompressedBytes {
                    throw CoursewareImportError.archiveTooLarge(maxBytes: maxUncompressedBytes)
                }

                let destinationURL = canonicalRoot
                    .appendingPathComponent(safeRelativePath)
                    .standardizedFileURL

                guard destinationURL.path == canonicalRoot.path || destinationURL.path.hasPrefix(rootPrefix) else {
                    throw CoursewareImportError.unsafeArchivePath(rawPath)
                }

                if entry.type == .directory {
                    try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)
                    continue
                }

                let parentDir = destinationURL.deletingLastPathComponent()
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: destinationURL, skipCRC32: false)

                extractedFiles.append((
                    relativePath: safeRelativePath,
                    url: destinationURL,
                    size: Int64(entry.uncompressedSize)
                ))
            }

            let entryCandidate = try resolveEntryHTML(
                preferredEntryRelativePath: preferredEntryRelativePath,
                extractedFiles: extractedFiles,
                canonicalRoot: canonicalRoot,
                rootPrefix: rootPrefix
            )

            let resolvedTitle = resolvedPackageTitle(explicit: title, fallbackFilename: zipURL.lastPathComponent)
            let package = ImportedCoursewarePackage(
                id: packageID,
                title: resolvedTitle,
                subject: normalizedOptionalString(subject),
                documentType: .htmlBundle,
                bundleDirectoryURL: canonicalRoot,
                entryFileURL: entryCandidate.url,
                entryRelativePath: entryCandidate.relativePath,
                extractedFileCount: extractedFiles.count,
                totalBytes: totalExtractedBytes
            )
            try writeManifest(package)
            return package
        } catch {
            try? fm.removeItem(at: bundleDir)
            throw error
        }
    }

    // MARK: 2. 单 HTML 文件导入

    public func importSingleHTML(
        at htmlURL: URL,
        title: String? = nil,
        subject: String? = nil
    ) throws -> ImportedCoursewarePackage {
        let fm = FileManager.default
        let data: Data
        do {
            data = try Data(contentsOf: htmlURL)
        } catch {
            throw CoursewareImportError.fileSystemError(error.localizedDescription)
        }
        guard !data.isEmpty else { throw CoursewareImportError.emptyPayload }

        let packageID = UUID()
        let bundleDir = try createBundleDirectory(id: packageID)
        let safeName = sanitizedFileName(htmlURL.lastPathComponent, fallback: "index.html")
        let destURL = bundleDir.appendingPathComponent(safeName)

        do {
            try data.write(to: destURL, options: .atomic)
            let package = ImportedCoursewarePackage(
                id: packageID,
                title: resolvedPackageTitle(explicit: title, fallbackFilename: safeName),
                subject: normalizedOptionalString(subject),
                documentType: .htmlBundle,
                bundleDirectoryURL: bundleDir,
                entryFileURL: destURL,
                entryRelativePath: safeName,
                extractedFileCount: 1,
                totalBytes: Int64(data.count)
            )
            try writeManifest(package)
            return package
        } catch {
            try? fm.removeItem(at: bundleDir)
            throw CoursewareImportError.fileSystemError(error.localizedDescription)
        }
    }

    // MARK: 3. PDF 导入

    public func importPDF(
        at pdfURL: URL,
        title: String? = nil,
        subject: String? = nil
    ) throws -> ImportedCoursewarePackage {
        let fm = FileManager.default
        let data: Data
        do {
            data = try Data(contentsOf: pdfURL)
        } catch {
            throw CoursewareImportError.fileSystemError(error.localizedDescription)
        }
        guard !data.isEmpty else { throw CoursewareImportError.emptyPayload }
        try validatePDFData(data)

        let packageID = UUID()
        let bundleDir = try createBundleDirectory(id: packageID)
        let safeName = sanitizedFileName(pdfURL.lastPathComponent, fallback: "document.pdf")
        let destURL = bundleDir.appendingPathComponent(safeName)

        do {
            try data.write(to: destURL, options: .atomic)
            let package = ImportedCoursewarePackage(
                id: packageID,
                title: resolvedPackageTitle(explicit: title, fallbackFilename: safeName),
                subject: normalizedOptionalString(subject),
                documentType: .pdf,
                bundleDirectoryURL: bundleDir,
                entryFileURL: destURL,
                entryRelativePath: safeName,
                extractedFileCount: 1,
                totalBytes: Int64(data.count)
            )
            try writeManifest(package)
            return package
        } catch {
            try? fm.removeItem(at: bundleDir)
            throw CoursewareImportError.fileSystemError(error.localizedDescription)
        }
    }

    // MARK: 4. 局域网 URL 主 HTML + 同源子资源一键离线归档

    /// 抓取指定 URL 的主 HTML 页面及同源静态子资源（含递归解析外部 CSS 的 `url(...)` 与 `@import`），重写为本地相对路径并归档为离线课件包。
    public func archiveFromLANURL(
        _ sourceURL: URL,
        title: String? = nil,
        subject: String? = nil,
        maxSubresources: Int = 80,
        maxCSSRecursionDepth: Int = 4
    ) async throws -> ImportedCoursewarePackage {
        guard let scheme = sourceURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              sourceURL.host != nil else {
            throw CoursewareImportError.invalidRemoteURL(sourceURL.absoluteString)
        }

        let (mainData, mainResponse): (Data, URLResponse)
        do {
            (mainData, mainResponse) = try await urlSession.data(from: sourceURL)
        } catch {
            throw CoursewareImportError.remoteFetchFailed(statusCode: nil, detail: error.localizedDescription)
        }

        if let http = mainResponse as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CoursewareImportError.remoteFetchFailed(
                statusCode: http.statusCode,
                detail: "主页面响应状态码异常"
            )
        }
        guard !mainData.isEmpty else {
            throw CoursewareImportError.emptyPayload
        }
        if Int64(mainData.count) > maxUncompressedBytes {
            throw CoursewareImportError.archiveTooLarge(maxBytes: maxUncompressedBytes)
        }

        let effectiveBaseURL = mainResponse.url ?? sourceURL
        let rawHTML = String(data: mainData, encoding: .utf8)
            ?? String(decoding: mainData, as: UTF8.self)

        let packageID = UUID()
        let bundleDir = try createBundleDirectory(id: packageID)
        let fm = FileManager.default

        do {
            var state = OfflineArchiveState()
            let discoveredHTMLAttrs = extractHTMLAttributeReferences(from: rawHTML)
            var rewrittenHTML = rawHTML

            // 1. 抓取并重写 HTML 属性引用的同源子资源（<link>, <script>, <img>, <source>, <video>, <audio>）
            for rawRef in discoveredHTMLAttrs {
                guard let resolvedURL = resolveSameOriginSubresource(rawRef, baseURL: effectiveBaseURL) else {
                    continue
                }
                if let localRelativePath = try await fetchAndArchiveAsset(
                    resolvedURL: resolvedURL,
                    depth: 0,
                    maxSubresources: maxSubresources,
                    maxCSSRecursionDepth: maxCSSRecursionDepth,
                    bundleDir: bundleDir,
                    fileManager: fm,
                    state: &state
                ) {
                    rewrittenHTML = replaceHTMLAttributeReference(
                        in: rewrittenHTML,
                        original: rawRef,
                        replacement: localRelativePath
                    )
                }
            }

            // 2. 仅针对 HTML 内的 <style>...</style> 与标签 style="..."/'...' 属性重写 CSS url(...) / @import（严禁触碰 <script> 与正文文本）
            rewrittenHTML = try await rewriteInlineHTMLCSSAssetReferences(
                in: rewrittenHTML,
                baseURL: effectiveBaseURL,
                sourceAssetRelativePath: "index.html",
                depth: 0,
                maxSubresources: maxSubresources,
                maxCSSRecursionDepth: maxCSSRecursionDepth,
                bundleDir: bundleDir,
                fileManager: fm,
                state: &state
            )

            let htmlBytes = Data(rewrittenHTML.utf8)
            if state.totalBytes + Int64(htmlBytes.count) > maxUncompressedBytes {
                throw CoursewareImportError.archiveTooLarge(maxBytes: maxUncompressedBytes)
            }
            let indexURL = bundleDir.appendingPathComponent("index.html")
            try htmlBytes.write(to: indexURL, options: .atomic)
            state.totalBytes += Int64(htmlBytes.count)
            state.fileCount += 1

            // 3. 所有资源与主页面全部落盘后，统一逐个校验每个本地相对引用在离线包内真实存在且可读（兼容 CSS 循环 @import）
            verifyOfflineReferencesReachable(
                inContent: rewrittenHTML,
                sourceRelativePath: "index.html",
                isCSS: false,
                bundleDir: bundleDir,
                fileManager: fm,
                state: &state
            )
            for writtenCSS in state.writtenCSSFiles {
                verifyOfflineReferencesReachable(
                    inContent: writtenCSS.content,
                    sourceRelativePath: writtenCSS.relativePath,
                    isCSS: true,
                    bundleDir: bundleDir,
                    fileManager: fm,
                    state: &state
                )
            }

            let inferredTitle = extractHTMLTitle(from: rawHTML)
                ?? (effectiveBaseURL.lastPathComponent.isEmpty ? effectiveBaseURL.host : effectiveBaseURL.lastPathComponent)
                ?? "局域网离线课件"

            let package = ImportedCoursewarePackage(
                id: packageID,
                title: resolvedPackageTitle(explicit: title, fallbackFilename: inferredTitle),
                subject: normalizedOptionalString(subject),
                documentType: .htmlBundle,
                bundleDirectoryURL: bundleDir,
                entryFileURL: indexURL,
                entryRelativePath: "index.html",
                extractedFileCount: state.fileCount,
                totalBytes: state.totalBytes,
                sourceURL: effectiveBaseURL,
                missingSubresources: state.missingSubresources
            )
            try writeManifest(package)
            return package
        } catch {
            try? fm.removeItem(at: bundleDir)
            throw error
        }
    }

    private struct OfflineArchiveState {
        var downloadedMap: [URL: String] = [:]
        var failedURLs: Set<URL> = []
        var missingSubresources: [String] = []
        var missingSet: Set<String> = []
        var nextAssetIndex: Int = 0
        var totalBytes: Int64 = 0
        var fileCount: Int = 0
        var writtenCSSFiles: [(relativePath: String, content: String)] = []

        mutating func recordMissing(_ url: URL) {
            failedURLs.insert(url)
            recordMissingIdentifier(url.absoluteString)
        }

        mutating func recordMissingIdentifier(_ identifier: String) {
            if missingSet.insert(identifier).inserted {
                missingSubresources.append(identifier)
            }
        }
    }

    private func fetchAndArchiveAsset(
        resolvedURL: URL,
        depth: Int,
        maxSubresources: Int,
        maxCSSRecursionDepth: Int,
        bundleDir: URL,
        fileManager fm: FileManager,
        state: inout OfflineArchiveState
    ) async throws -> String? {
        if let existing = state.downloadedMap[resolvedURL] {
            return existing
        }
        if state.failedURLs.contains(resolvedURL) {
            return nil
        }
        if state.downloadedMap.count >= maxSubresources {
            state.recordMissing(resolvedURL)
            return nil
        }

        let assetData: Data
        let assetResp: URLResponse
        do {
            (assetData, assetResp) = try await urlSession.data(from: resolvedURL)
        } catch {
            state.recordMissing(resolvedURL)
            return nil
        }

        if let http = assetResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            state.recordMissing(resolvedURL)
            return nil
        }
        guard !assetData.isEmpty else {
            state.recordMissing(resolvedURL)
            return nil
        }

        let relPath = makeSafeLocalAssetPath(for: resolvedURL, index: state.nextAssetIndex)
        state.nextAssetIndex += 1
        // 预先占位防 CSS 循环 @import 死循环
        state.downloadedMap[resolvedURL] = relPath

        let contentType = (assetResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let isCSS = resolvedURL.pathExtension.lowercased() == "css" || contentType.contains("text/css")

        var finalData = assetData
        var rewrittenCSSText: String?
        if isCSS && depth < maxCSSRecursionDepth,
           let cssText = String(data: assetData, encoding: .utf8) {
            let cssBaseURL = assetResp.url ?? resolvedURL
            let rewritten = try await rewriteCSSAssetReferences(
                in: cssText,
                baseURL: cssBaseURL,
                sourceAssetRelativePath: relPath,
                depth: depth + 1,
                maxSubresources: maxSubresources,
                maxCSSRecursionDepth: maxCSSRecursionDepth,
                bundleDir: bundleDir,
                fileManager: fm,
                state: &state
            )
            rewrittenCSSText = rewritten
            finalData = Data(rewritten.utf8)
        }

        let projectedBytes = state.totalBytes + Int64(finalData.count)
        if projectedBytes > maxUncompressedBytes {
            throw CoursewareImportError.archiveTooLarge(maxBytes: maxUncompressedBytes)
        }

        let destURL = bundleDir.appendingPathComponent(relPath)
        try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try finalData.write(to: destURL, options: .atomic)

        if let cssOut = rewrittenCSSText {
            state.writtenCSSFiles.append((relativePath: relPath, content: cssOut))
        }

        state.totalBytes = projectedBytes
        state.fileCount += 1
        return relPath
    }

    // MARK: Zip-Slip 安全路径校验与入口 HTML 定位

    /// 严格校验 ZIP 条目路径，彻底阻断绝对路径、`../` 路径穿越与空字节攻击。
    public func validateArchiveEntryPath(_ rawPath: String) throws -> String {
        guard !rawPath.isEmpty, !rawPath.contains("\0") else {
            throw CoursewareImportError.unsafeArchivePath(rawPath)
        }

        // 统一将 Windows 反斜杠转为正斜杠检测
        let normalizedSlashes = rawPath.replacingOccurrences(of: "\\", with: "/")

        if normalizedSlashes.hasPrefix("/") {
            throw CoursewareImportError.unsafeArchivePath(rawPath)
        }
        // 拒绝 Windows 盘符路径（如 C:/...）
        if normalizedSlashes.count >= 2 {
            let idx1 = normalizedSlashes.index(after: normalizedSlashes.startIndex)
            if normalizedSlashes[idx1] == ":" {
                throw CoursewareImportError.unsafeArchivePath(rawPath)
            }
        }

        let components = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: false)
        var cleanComponents: [String] = []
        for comp in components {
            if comp.isEmpty || comp == "." {
                continue
            }
            if comp == ".." {
                throw CoursewareImportError.unsafeArchivePath(rawPath)
            }
            cleanComponents.append(String(comp))
        }

        guard !cleanComponents.isEmpty else {
            throw CoursewareImportError.unsafeArchivePath(rawPath)
        }
        return cleanComponents.joined(separator: "/")
    }

    private func shouldIgnoreMetadataEntry(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/")
        if components.contains("__MACOSX") { return true }
        if let last = components.last, last == ".DS_Store" || last.hasPrefix("._") {
            return true
        }
        return false
    }

    /// 严格解析 ZIP 内入口 HTML：
    /// 1. 优先使用调用方显式传入的 `preferredEntryRelativePath`；
    /// 2. 其次读取包内 `inkbridge-manifest.json` 的 `entryRelativePath` 或 `entry` 字段；
    /// 3. 上述两者均必须通过严格路径边界、无符号链接逃逸、存在性与 `.html`/`.htm` 扩展名校验；
    /// 4. 仅当两者均未提供（旧包）时回退至默认 `index.html` 启发式猜测。
    private func resolveEntryHTML(
        preferredEntryRelativePath: String?,
        extractedFiles: [(relativePath: String, url: URL, size: Int64)],
        canonicalRoot: URL,
        rootPrefix: String
    ) throws -> (relativePath: String, url: URL, size: Int64) {
        if let explicit = normalizedOptionalString(preferredEntryRelativePath) {
            return try validateAndLocateEntryFile(
                rawEntryPath: explicit,
                baseSubdirectory: nil,
                extractedFiles: extractedFiles,
                canonicalRoot: canonicalRoot,
                rootPrefix: rootPrefix
            )
        }

        if let manifestEntry = try extractManifestEntryPath(from: extractedFiles) {
            return try validateAndLocateEntryFile(
                rawEntryPath: manifestEntry.entryPath,
                baseSubdirectory: manifestEntry.manifestDirectory,
                extractedFiles: extractedFiles,
                canonicalRoot: canonicalRoot,
                rootPrefix: rootPrefix
            )
        }

        guard let fallback = selectEntryHTML(from: extractedFiles) else {
            throw CoursewareImportError.entryHTMLNotFound
        }
        return fallback
    }

    private func extractManifestEntryPath(
        from extractedFiles: [(relativePath: String, url: URL, size: Int64)]
    ) throws -> (entryPath: String, manifestDirectory: String?)? {
        // 仅检查解压根目录或唯一顶层包装目录下的 inkbridge-manifest.json
        let rootManifest = extractedFiles.first { $0.relativePath.lowercased() == "inkbridge-manifest.json" }
        let wrapperDir = singleTopLevelDirectory(from: extractedFiles)
        let nestedManifest = wrapperDir.flatMap { dir in
            extractedFiles.first { $0.relativePath.lowercased() == "\(dir.lowercased())/inkbridge-manifest.json" }
        }

        guard let manifest = rootManifest ?? nestedManifest else { return nil }
        guard let data = try? Data(contentsOf: manifest.url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CoursewareImportError.invalidEntryPath(manifest.relativePath)
        }

        let hasExplicitKey = json.keys.contains("entryRelativePath") || json.keys.contains("entry")
        if !hasExplicitKey {
            return nil
        }

        let rawEntry = (json["entryRelativePath"] as? String) ?? (json["entry"] as? String)
        guard let entry = normalizedOptionalString(rawEntry) else {
            throw CoursewareImportError.invalidEntryPath(manifest.relativePath)
        }

        let comps = manifest.relativePath.split(separator: "/")
        let dir = comps.count > 1 ? comps.dropLast().joined(separator: "/") : nil
        return (entry, dir)
    }

    private func singleTopLevelDirectory(
        from extractedFiles: [(relativePath: String, url: URL, size: Int64)]
    ) -> String? {
        guard !extractedFiles.isEmpty else { return nil }
        var firstDir: String?
        for file in extractedFiles {
            let parts = file.relativePath.split(separator: "/")
            guard let top = parts.first else { continue }
            let topName = String(top)
            // 与 Browser Studio 保持一致：忽略根目录全部以 "." 开头的隐藏文件/目录（如 .gitignore/.DS_Store/._*）与 __MACOSX
            if topName == "__MACOSX" || topName.hasPrefix(".") {
                continue
            }
            guard parts.count >= 2 else { return nil }
            if let existing = firstDir {
                if existing != topName { return nil }
            } else {
                firstDir = topName
            }
        }
        return firstDir
    }

    private func validateAndLocateEntryFile(
        rawEntryPath: String,
        baseSubdirectory: String?,
        extractedFiles: [(relativePath: String, url: URL, size: Int64)],
        canonicalRoot: URL,
        rootPrefix: String
    ) throws -> (relativePath: String, url: URL, size: Int64) {
        let safeRelative = try validateArchiveEntryPath(rawEntryPath)

        var candidatePaths: [String] = []
        if let baseSubdirectory, !baseSubdirectory.isEmpty {
            // 清单位于顶层子目录（如 pack/inkbridge-manifest.json）时，严格相对清单所在目录解析
            candidatePaths.append("\(baseSubdirectory)/\(safeRelative)")
            if safeRelative.hasPrefix("\(baseSubdirectory)/") {
                candidatePaths.append(safeRelative)
            }
        } else {
            candidatePaths.append(safeRelative)
            if let wrapper = singleTopLevelDirectory(from: extractedFiles) {
                let wrapped = "\(wrapper)/\(safeRelative)"
                if !candidatePaths.contains(wrapped) {
                    candidatePaths.append(wrapped)
                }
            }
        }

        guard let matched = candidatePaths.compactMap({ path in
            extractedFiles.first(where: { $0.relativePath == path })
        }).first else {
            throw CoursewareImportError.invalidEntryPath(rawEntryPath)
        }

        let ext = matched.url.pathExtension.lowercased()
        guard ext == "html" || ext == "htm" else {
            throw CoursewareImportError.invalidEntryPath(rawEntryPath)
        }

        // 防止通过符号链接或标准化越界逃出解压根目录
        let resolvedFile = matched.url.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedFile.path.hasPrefix(rootPrefix),
              FileManager.default.fileExists(atPath: resolvedFile.path) else {
            throw CoursewareImportError.unsafeArchivePath(rawEntryPath)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: matched.url.path)
        if let fileType = attrs?[.type] as? FileAttributeType, fileType == .typeSymbolicLink {
            throw CoursewareImportError.symlinkEntryNotAllowed(rawEntryPath)
        }

        return matched
    }

    /// 使用 CoreGraphics 严格校验 PDF 文件真实可打开（拦截 8 字节截断头等伪造或损坏 PDF；加密 PDF 允许放行）。
    private func validatePDFData(_ data: Data) throws {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else {
            throw CoursewareImportError.invalidPDF("CoreGraphics 无法解析该 PDF 文档（可能已截断或损坏）。")
        }
        if !document.isEncrypted && document.numberOfPages <= 0 {
            throw CoursewareImportError.invalidPDF("PDF 文档不含有效页面。")
        }
    }

    private func selectEntryHTML(
        from files: [(relativePath: String, url: URL, size: Int64)]
    ) -> (relativePath: String, url: URL, size: Int64)? {
        let htmlFiles = files.filter { file in
            let ext = file.url.pathExtension.lowercased()
            return ext == "html" || ext == "htm"
        }
        guard !htmlFiles.isEmpty else { return nil }

        // 按路径深度优先（越浅越优先），同深度下 index.html > index.htm > main.html > 体积更大者
        return htmlFiles.min { lhs, rhs in
            let lDepth = lhs.relativePath.split(separator: "/").count
            let rDepth = rhs.relativePath.split(separator: "/").count
            if lDepth != rDepth { return lDepth < rDepth }

            let lRank = entryFilenamePriority(lhs.url.lastPathComponent.lowercased())
            let rRank = entryFilenamePriority(rhs.url.lastPathComponent.lowercased())
            if lRank != rRank { return lRank < rRank }

            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.relativePath < rhs.relativePath
        }
    }

    private func entryFilenamePriority(_ lowerFilename: String) -> Int {
        switch lowerFilename {
        case "index.html": return 0
        case "index.htm": return 1
        case "main.html", "course.html", "slides.html": return 2
        default: return 3
        }
    }

    // MARK: 同源子资源解析与按区间精准重写辅助

    private enum CSSReferenceKind {
        case urlFunction(quote: String?)
        case importString(quote: String)
    }

    private struct CSSAssetMatch {
        var replaceRange: NSRange
        var rawReference: String
        var fragmentSuffix: String
        var kind: CSSReferenceKind
    }

    private func extractHTMLAttributeReferences(from html: String) -> [String] {
        var refs: [String] = []
        var seen: Set<String> = []

        // 跳过 HTML 注释 <!-- ... --> 与 <script>...</script> 内部脚本体（保留 <script src="..."> 开始标签本身）
        let commentRanges = findRegexRanges(pattern: #"(?s)<!--[\s\S]*?-->"#, in: html)
        let scriptBodyRanges = findRegexCaptureRanges(pattern: #"(?is)<script\b[^>]*>([\s\S]*?)</script>"#, group: 1, in: html)
        let excludedRanges = commentRanges + scriptBodyRanges

        // 匹配 <script src>, <img src>, <link href>, <source src>, <video src/poster>, <audio src>
        let attrPattern = #"(?i)<(?:script|img|source|video|audio|link)\b[^>]*?\b(?:src|href|poster)\s*=\s*["']([^"'#]+)["']"#
        if let regex = try? NSRegularExpression(pattern: attrPattern) {
            let ns = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 2 {
                if isRangeInsideAny(match.range, containers: excludedRanges) { continue }
                let raw = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty && seen.insert(raw).inserted {
                    refs.append(raw)
                }
            }
        }
        return refs
    }

    /// 精准提取 HTML 中允许应用 CSS `url(...)` / `@import` 重写的区间：仅包含 `<style>...</style>` 标签体与 HTML 标签 `style="..."` / `style='...'` 属性值（严格跳过 `<!-- ... -->` 与 `<script>...</script>`）。
    private func findHTMLCSSContextRanges(in html: String) -> [NSRange] {
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let commentRanges = findRegexRanges(pattern: #"(?s)<!--[\s\S]*?-->"#, in: html)
        let scriptRanges = findRegexRanges(pattern: #"(?is)<script\b[^>]*>[\s\S]*?</script>"#, in: html)
        let excludedForStyleTag = commentRanges + scriptRanges

        var cssRanges: [NSRange] = []
        var styleTagOuterRanges: [NSRange] = []

        // 1. 提取 <style ...>...</style> 标签体
        if let styleTagRegex = try? NSRegularExpression(pattern: #"(?is)<style\b[^>]*>([\s\S]*?)</style>"#) {
            for match in styleTagRegex.matches(in: html, range: fullRange) where match.numberOfRanges >= 2 {
                if isRangeInsideAny(match.range, containers: excludedForStyleTag) { continue }
                styleTagOuterRanges.append(match.range)
                let bodyRange = match.range(at: 1)
                if bodyRange.location != NSNotFound && bodyRange.length > 0 {
                    cssRanges.append(bodyRange)
                }
            }
        }

        // 2. 提取非注释、非脚本、非样式体内的 HTML 开始标签中的 style="..." / style='...' 属性值
        let excludedForTags = excludedForStyleTag + styleTagOuterRanges
        if let openTagRegex = try? NSRegularExpression(pattern: #"<([A-Za-z][A-Za-z0-9:-]*)(?:\s+[^<>]*)?>"#),
           let styleAttrRegex = try? NSRegularExpression(pattern: #"(?i)\bstyle\s*=\s*(?:"([^"]*)"|'([^']*)')"#) {
            for tagMatch in openTagRegex.matches(in: html, range: fullRange) where tagMatch.numberOfRanges >= 2 {
                if isRangeInsideAny(tagMatch.range, containers: excludedForTags) { continue }
                let tagName = ns.substring(with: tagMatch.range(at: 1)).lowercased()
                if tagName == "script" || tagName == "style" { continue }

                let tagSlice = ns.substring(with: tagMatch.range)
                let tagNS = tagSlice as NSString
                for attrMatch in styleAttrRegex.matches(in: tagSlice, range: NSRange(location: 0, length: tagNS.length)) {
                    let localRange: NSRange
                    if attrMatch.range(at: 1).location != NSNotFound {
                        localRange = attrMatch.range(at: 1)
                    } else if attrMatch.range(at: 2).location != NSNotFound {
                        localRange = attrMatch.range(at: 2)
                    } else {
                        continue
                    }
                    if localRange.length > 0 {
                        cssRanges.append(NSRange(
                            location: tagMatch.range.location + localRange.location,
                            length: localRange.length
                        ))
                    }
                }
            }
        }

        return cssRanges.sorted { $0.location < $1.location }
    }

    /// 仅针对 HTML 中的 `<style>...</style>` 标签体与内联 `style="..."` / `style='...'` 属性重写 CSS 资源引用，严禁改写 `<script>` 代码或普通文本。
    private func rewriteInlineHTMLCSSAssetReferences(
        in html: String,
        baseURL: URL,
        sourceAssetRelativePath: String,
        depth: Int,
        maxSubresources: Int,
        maxCSSRecursionDepth: Int,
        bundleDir: URL,
        fileManager fm: FileManager,
        state: inout OfflineArchiveState
    ) async throws -> String {
        let cssContextRanges = findHTMLCSSContextRanges(in: html)
        guard !cssContextRanges.isEmpty else { return html }

        let ns = html as NSString
        var replacements: [(range: NSRange, replacement: String)] = []
        for range in cssContextRanges {
            let slice = ns.substring(with: range)
            let rewritten = try await rewriteCSSAssetReferences(
                in: slice,
                baseURL: baseURL,
                sourceAssetRelativePath: sourceAssetRelativePath,
                depth: depth,
                maxSubresources: maxSubresources,
                maxCSSRecursionDepth: maxCSSRecursionDepth,
                bundleDir: bundleDir,
                fileManager: fm,
                state: &state
            )
            if rewritten != slice {
                replacements.append((range: range, replacement: rewritten))
            }
        }

        guard !replacements.isEmpty else { return html }
        let mutable = NSMutableString(string: html)
        for item in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: item.range, with: item.replacement)
        }
        return mutable as String
    }

    /// 扫描 CSS 文本（跳过 `/* ... */` 注释），按实际匹配范围提取全部 `url(...)`（兼容空白与大小写 `URL()`）及 `@import "..."`。
    private func findCSSAssetMatches(in css: String) -> [CSSAssetMatch] {
        let commentRanges = findRegexRanges(pattern: #"(?s)/\*[\s\S]*?\*/"#, in: css)
        let ns = css as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var matches: [CSSAssetMatch] = []

        // 1. 匹配 url(...) / URL( ... ) / url("...") / url('...')
        let cssURLPattern = #"(?i)\burl\(\s*(?:"([^"]+)"|'([^']+)'|([^"')]+))\s*\)"#
        if let regex = try? NSRegularExpression(pattern: cssURLPattern) {
            for match in regex.matches(in: css, range: fullRange) {
                if isRangeInsideAny(match.range, containers: commentRanges) { continue }
                let rawToken: String
                let quote: String?
                if match.range(at: 1).location != NSNotFound {
                    rawToken = ns.substring(with: match.range(at: 1))
                    quote = "\""
                } else if match.range(at: 2).location != NSNotFound {
                    rawToken = ns.substring(with: match.range(at: 2))
                    quote = "'"
                } else if match.range(at: 3).location != NSNotFound {
                    rawToken = ns.substring(with: match.range(at: 3))
                    quote = nil
                } else {
                    continue
                }
                let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let (refPath, fragment) = splitFragment(trimmed)
                guard !refPath.isEmpty else { continue }
                matches.append(CSSAssetMatch(
                    replaceRange: match.range,
                    rawReference: refPath,
                    fragmentSuffix: fragment,
                    kind: .urlFunction(quote: quote)
                ))
            }
        }

        // 2. 匹配 @import "..." 或 @import '...'（@import url(...) 已由规则 1 覆盖）
        let cssImportPattern = #"(?i)@import\s+(?:"([^"]+)"|'([^']+)')"#
        if let regex = try? NSRegularExpression(pattern: cssImportPattern) {
            for match in regex.matches(in: css, range: fullRange) {
                if isRangeInsideAny(match.range, containers: commentRanges) { continue }
                let targetRange: NSRange
                let quote: String
                if match.range(at: 1).location != NSNotFound {
                    targetRange = match.range(at: 1)
                    quote = "\""
                } else if match.range(at: 2).location != NSNotFound {
                    targetRange = match.range(at: 2)
                    quote = "'"
                } else {
                    continue
                }
                let trimmed = ns.substring(with: targetRange).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let (refPath, fragment) = splitFragment(trimmed)
                guard !refPath.isEmpty else { continue }
                matches.append(CSSAssetMatch(
                    replaceRange: targetRange,
                    rawReference: refPath,
                    fragmentSuffix: fragment,
                    kind: .importString(quote: quote)
                ))
            }
        }

        return matches.sorted { $0.replaceRange.location < $1.replaceRange.location }
    }

    /// 下载并按匹配 `NSRange` 逆序精准重写 CSS 文本中所有同源 `url(...)` / `URL(...)` / `@import` 引用。
    private func rewriteCSSAssetReferences(
        in cssText: String,
        baseURL: URL,
        sourceAssetRelativePath: String,
        depth: Int,
        maxSubresources: Int,
        maxCSSRecursionDepth: Int,
        bundleDir: URL,
        fileManager fm: FileManager,
        state: inout OfflineArchiveState
    ) async throws -> String {
        let matches = findCSSAssetMatches(in: cssText)
        guard !matches.isEmpty else { return cssText }

        var replacements: [(range: NSRange, replacement: String)] = []
        for match in matches {
            guard let childURL = resolveSameOriginSubresource(match.rawReference, baseURL: baseURL) else {
                continue
            }
            guard let childRelPath = try await fetchAndArchiveAsset(
                resolvedURL: childURL,
                depth: depth,
                maxSubresources: maxSubresources,
                maxCSSRecursionDepth: maxCSSRecursionDepth,
                bundleDir: bundleDir,
                fileManager: fm,
                state: &state
            ) else {
                continue
            }

            let relativeTarget = makeRelativePath(fromAsset: sourceAssetRelativePath, toAsset: childRelPath)
                + match.fragmentSuffix
            let rewrittenToken: String
            switch match.kind {
            case .urlFunction(let originalQuote):
                let needsQuotes = relativeTarget.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
                    || relativeTarget.contains(")")
                    || relativeTarget.contains("(")
                if let q = originalQuote {
                    rewrittenToken = "url(\(q)\(relativeTarget)\(q))"
                } else if needsQuotes {
                    rewrittenToken = "url(\"\(relativeTarget)\")"
                } else {
                    rewrittenToken = "url(\(relativeTarget))"
                }
            case .importString:
                rewrittenToken = relativeTarget
            }
            replacements.append((range: match.replaceRange, replacement: rewrittenToken))
        }

        guard !replacements.isEmpty else { return cssText }

        // 按起始偏移逆序替换，确保前面的区间索引完全不受后续替换长度变化影响
        let mutable = NSMutableString(string: cssText)
        for item in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            mutable.replaceCharacters(in: item.range, with: item.replacement)
        }
        return mutable as String
    }

    /// 重写完成后逐个核查文档中所有本地相对资源在离线包目录内真实存在，若存在未下载或不可达项写入 `missingSubresources`。
    private func verifyOfflineReferencesReachable(
        inContent content: String,
        sourceRelativePath: String,
        isCSS: Bool,
        bundleDir: URL,
        fileManager fm: FileManager,
        state: inout OfflineArchiveState
    ) {
        let canonicalBundle = bundleDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalBundle.path.hasSuffix("/") ? canonicalBundle.path : canonicalBundle.path + "/"
        let sourceURL = canonicalBundle.appendingPathComponent(sourceRelativePath)
        let sourceDir = sourceURL.deletingLastPathComponent()

        var localRefs: [String] = []
        if isCSS {
            localRefs = findCSSAssetMatches(in: content).map(\.rawReference)
        } else {
            localRefs = extractHTMLAttributeReferences(from: content)
            let ns = content as NSString
            for cssRange in findHTMLCSSContextRanges(in: content) {
                let slice = ns.substring(with: cssRange)
                localRefs.append(contentsOf: findCSSAssetMatches(in: slice).map(\.rawReference))
            }
        }

        for rawRef in localRefs {
            let trimmed = rawRef.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            if trimmed.isEmpty
                || lower.hasPrefix("http://")
                || lower.hasPrefix("https://")
                || lower.hasPrefix("//")
                || lower.hasPrefix("data:")
                || lower.hasPrefix("blob:")
                || lower.hasPrefix("javascript:")
                || lower.hasPrefix("mailto:")
                || lower.hasPrefix("#") {
                continue
            }
            let pathWithoutQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
            guard !pathWithoutQuery.isEmpty else { continue }

            let candidateURL: URL
            if pathWithoutQuery.hasPrefix("/") {
                candidateURL = canonicalBundle.appendingPathComponent(String(pathWithoutQuery.dropFirst())).standardizedFileURL
            } else {
                candidateURL = sourceDir.appendingPathComponent(pathWithoutQuery).standardizedFileURL
            }

            let isReachable = candidateURL.path.hasPrefix(rootPrefix) && fm.fileExists(atPath: candidateURL.path)
            if !isReachable {
                // 若此前已按完整远端 URL 记录该缺失项，避免重复添加相对路径别名
                let alreadyRecordedByURL = state.missingSubresources.contains { existing in
                    existing.hasSuffix("/\(URL(fileURLWithPath: pathWithoutQuery).lastPathComponent)")
                        || existing == trimmed
                }
                if !alreadyRecordedByURL {
                    state.recordMissingIdentifier(trimmed)
                }
            }
        }
    }

    private func splitFragment(_ raw: String) -> (path: String, fragment: String) {
        guard let hashIndex = raw.firstIndex(of: "#") else {
            return (raw, "")
        }
        return (String(raw[..<hashIndex]), String(raw[hashIndex...]))
    }

    private func findRegexRanges(pattern: String, in text: String) -> [NSRange] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
    }

    private func findRegexCaptureRanges(pattern: String, group: Int, in text: String) -> [NSRange] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard match.numberOfRanges > group else { return nil }
            let r = match.range(at: group)
            return r.location != NSNotFound ? r : nil
        }
    }

    private func isRangeInsideAny(_ range: NSRange, containers: [NSRange]) -> Bool {
        for container in containers {
            if range.location >= container.location && (range.location + range.length) <= (container.location + container.length) {
                return true
            }
        }
        return false
    }

    /// 计算同一离线包内两个资产文件之间的相对引用路径（例如 `assets/0_site.css` 引用 `assets/1_title.svg` 得 `1_title.svg`）。
    private func makeRelativePath(fromAsset sourceRelativePath: String, toAsset targetRelativePath: String) -> String {
        let sourceDir = sourceRelativePath.split(separator: "/").dropLast().map(String.init)
        let targetParts = targetRelativePath.split(separator: "/").map(String.init)
        var common = 0
        while common < sourceDir.count && common < targetParts.count && sourceDir[common] == targetParts[common] {
            common += 1
        }
        let upCount = sourceDir.count - common
        let prefix = Array(repeating: "..", count: upCount)
        let suffix = Array(targetParts[common...])
        return (prefix + suffix).joined(separator: "/")
    }

    private func resolveSameOriginSubresource(_ rawRef: String, baseURL: URL) -> URL? {
        let lower = rawRef.lowercased()
        if lower.hasPrefix("data:") || lower.hasPrefix("blob:") || lower.hasPrefix("javascript:") || lower.hasPrefix("mailto:") || lower.hasPrefix("#") {
            return nil
        }
        guard let resolved = URL(string: rawRef, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        guard isSameOrigin(resolved, baseURL) else {
            return nil
        }
        // 不把当前主页面本身当作子资源重复抓取
        if resolved.path == baseURL.path && resolved.query == baseURL.query {
            return nil
        }
        return resolved
    }

    private func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        let lScheme = lhs.scheme?.lowercased()
        let rScheme = rhs.scheme?.lowercased()
        let lHost = lhs.host?.lowercased()
        let rHost = rhs.host?.lowercased()
        let lPort = lhs.port ?? defaultPort(for: lScheme)
        let rPort = rhs.port ?? defaultPort(for: rScheme)
        return lScheme == rScheme && lHost == rHost && lPort == rPort
    }

    private func defaultPort(for scheme: String?) -> Int {
        scheme == "https" ? 443 : 80
    }

    private func makeSafeLocalAssetPath(for url: URL, index: Int) -> String {
        let rawName = url.lastPathComponent
        let cleanName = sanitizedFileName(rawName, fallback: "asset-\(index)")
        return "assets/\(index)_\(cleanName)"
    }

    private func replaceHTMLAttributeReference(in html: String, original: String, replacement: String) -> String {
        html
            .replacingOccurrences(of: "\"\(original)\"", with: "\"\(replacement)\"")
            .replacingOccurrences(of: "'\(original)'", with: "'\(replacement)'")
    }

    private func extractHTMLTitle(from html: String) -> String? {
        let pattern = #"(?is)<title\b[^>]*>([\s\S]*?)</title>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    // MARK: 文件系统与格式辅助

    private func createBundleDirectory(id: UUID) throws -> URL {
        let fm = FileManager.default
        let dir = storageRootURL.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            throw CoursewareImportError.fileSystemError(error.localizedDescription)
        }
    }

    private func writeManifest(_ package: ImportedCoursewarePackage) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(package)
        let manifestURL = package.bundleDirectoryURL.appendingPathComponent("inkbridge-manifest.json")
        try data.write(to: manifestURL, options: .atomic)
    }

    private func resolveExtension(filename: String, data: Data) -> String {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        if ["zip", "html", "htm", "pdf"].contains(ext) {
            return ext
        }
        // Magic bytes 兜底探测
        if data.count >= 4 {
            let prefix4 = Array(data.prefix(4))
            if prefix4 == [0x50, 0x4B, 0x03, 0x04] || prefix4 == [0x50, 0x4B, 0x05, 0x06] {
                return "zip"
            }
            if prefix4 == [0x25, 0x50, 0x44, 0x46] { // %PDF
                return "pdf"
            }
        }
        if let head = String(data: data.prefix(512), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           (head.contains("<!doctype html") || head.contains("<html") || head.hasPrefix("<head") || head.hasPrefix("<body") || head.hasPrefix("<div") || head.hasPrefix("<h1")) {
            return "html"
        }
        return ext
    }

    private func inferDefaultFilename(from data: Data) -> String {
        switch resolveExtension(filename: "", data: data) {
        case "zip": return "courseware.zip"
        case "pdf": return "handout.pdf"
        case "html", "htm": return "index.html"
        default: return "upload.bin"
        }
    }

    private func sanitizedFileName(_ raw: String, fallback: String) -> String {
        let leaf = raw.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .last
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleaned = leaf.replacingOccurrences(of: "\0", with: "")
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    private func resolvedPackageTitle(explicit: String?, fallbackFilename: String) -> String {
        if let explicit = normalizedOptionalString(explicit) {
            return explicit
        }
        let stem = URL(fileURLWithPath: fallbackFilename).deletingPathExtension().lastPathComponent
        let cleaned = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "未命名课件" : cleaned
    }

    private func normalizedOptionalString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
