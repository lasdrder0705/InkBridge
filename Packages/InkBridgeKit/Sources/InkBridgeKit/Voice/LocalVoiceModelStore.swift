import CryptoKit
import Foundation
import Observation

// MARK: - 本地语音模型下载、SHA-256 强校验、本地导入与磁盘生命周期仓库

/// 统一管理 NeuTTS Mini 1 与 SenseVoice-Small 本地模型权重文件的下载、SHA-256 校验、原子落盘、本地导入与清理。
///
/// 安全与可靠性保证：
/// - 全部文件先落入临时 staging 目录，按 1 MB 分块流式计算 SHA-256 与精确字节数校验；
/// - 任意文件大小或 SHA-256 不一致时立即删除临时文件并报错，绝不向正式目录写入损坏或被篡改权重；
/// - 所有权重自动设置 `isExcludedFromBackup = true`，避免撑爆用户 iCloud 备份额度；
/// - 删除 NeuTTS 模型时自动同步清理 `.neutts-tiles` / `.neutts-sme` 运行时重排缓存；
/// - 绝不硬编码任何 Token；可选 HF Token 仅由用户在设置页填入并安全存于本地 Keychain。
@MainActor
@Observable
public final class LocalVoiceModelStore {
    public static let defaultRelativeRootPath = "InkBridge/Models"

    public static let shared: LocalVoiceModelStore = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = appSupport.appendingPathComponent(defaultRelativeRootPath, isDirectory: true)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { $0.appendingPathComponent("InkBridge/VoiceModelCaches", isDirectory: true) }
        let keychainService = UnifiedAIServiceStore.unifiedKeychainService
        let tokenAccount = UnifiedAIServiceStore.huggingFaceTokenKeychainAccount
        return LocalVoiceModelStore(
            rootDirectory: root,
            auxiliaryCachesDirectory: caches,
            sessionConfiguration: .default,
            hfTokenProvider: {
                let keychain = AIKeychainStore(service: keychainService)
                return try? keychain.loadAPIKey(for: tokenAccount)
            }
        )
    }()

    // MARK: 公开可观测状态

    public let rootDirectory: URL
    public let auxiliaryCachesDirectory: URL?
    public private(set) var statuses: [LocalVoiceModelID: LocalVoiceModelStatus] = [:]

    // MARK: 内部状态（支持单测注入自定义描述符与 URLSessionConfiguration）

    @ObservationIgnored private let descriptorProvider: @Sendable (LocalVoiceModelID) -> LocalVoiceModelDescriptor
    @ObservationIgnored private let sessionConfiguration: URLSessionConfiguration
    @ObservationIgnored private let hfTokenProvider: (@Sendable () -> String?)?
    @ObservationIgnored private var activeDownloadTasks: [LocalVoiceModelID: Task<URL, Error>] = [:]
    @ObservationIgnored private var activeDownloadCancels: [LocalVoiceModelID: @Sendable () -> Void] = [:]

    public init(
        rootDirectory: URL,
        auxiliaryCachesDirectory: URL? = nil,
        sessionConfiguration: URLSessionConfiguration = .default,
        hfTokenProvider: (@Sendable () -> String?)? = nil,
        descriptorProvider: @escaping @Sendable (LocalVoiceModelID) -> LocalVoiceModelDescriptor = LocalVoiceModelCatalog.descriptor(for:)
    ) {
        self.rootDirectory = rootDirectory
        self.auxiliaryCachesDirectory = auxiliaryCachesDirectory
        self.sessionConfiguration = sessionConfiguration
        self.hfTokenProvider = hfTokenProvider
        self.descriptorProvider = descriptorProvider
        refreshStatuses()
    }

    // MARK: - 路径与状态查询

    public func descriptor(for modelID: LocalVoiceModelID) -> LocalVoiceModelDescriptor {
        descriptorProvider(modelID)
    }

    public func status(for modelID: LocalVoiceModelID) -> LocalVoiceModelStatus {
        statuses[modelID] ?? .notInstalled
    }

    public func isInstalled(_ modelID: LocalVoiceModelID) -> Bool {
        status(for: modelID).isInstalled
    }

    /// 返回模型所在的正式存储目录（如 `<root>/TTS/neutts-mini-1` 或 `<root>/ASR/sensevoice-small-int8-2024-07-17`）。
    public func modelDirectory(for modelID: LocalVoiceModelID) -> URL {
        let sub = descriptorProvider(modelID).storageSubdirectory
        return rootDirectory.appendingPathComponent(sub, isDirectory: true)
    }

    /// 返回指定模型内某相对路径文件的正式路径。
    public func fileURL(for modelID: LocalVoiceModelID, relativePath: String) -> URL {
        var url = modelDirectory(for: modelID)
        for part in relativePath.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        return url
    }

    /// 若模型所有必需文件均存在于正式目录且字节数匹配，返回正式目录 URL；否则返回 `nil`。
    public func installedDirectoryIfReady(for modelID: LocalVoiceModelID) -> URL? {
        let desc = descriptorProvider(modelID)
        let dir = modelDirectory(for: modelID)
        guard Self.inspectInstalledFiles(in: dir, descriptor: desc) != nil else {
            return nil
        }
        return dir
    }

    /// 重新扫描磁盘并更新全部模型状态（不覆盖正在下载/校验中的进行态）。
    public func refreshStatuses() {
        for modelID in LocalVoiceModelID.allCases {
            if let existing = statuses[modelID], existing.isBusy {
                continue
            }
            let desc = descriptorProvider(modelID)
            let dir = modelDirectory(for: modelID)
            if let info = Self.inspectInstalledFiles(in: dir, descriptor: desc) {
                statuses[modelID] = .installed(installedAt: info.installedAt, diskBytes: info.diskBytes)
            } else {
                statuses[modelID] = .notInstalled
            }
        }
    }

    /// 计算单个模型当前实际占用的磁盘字节数（含同目录内由其产生的 `.neutts-tiles` / `.neutts-sme` 缓存）。
    public func diskBytes(for modelID: LocalVoiceModelID) -> Int64 {
        let desc = descriptorProvider(modelID)
        let dir = modelDirectory(for: modelID)
        var total: Int64 = 0
        let fm = FileManager.default
        for spec in desc.files {
            let url = Self.resolveRelativePath(spec.relativePath, under: dir)
            if let size = Self.regularFileSize(at: url, fileManager: fm) {
                total += size
            }
        }
        if modelID == .neuTTSMiniCore {
            total += Self.auxiliaryCacheBytes(in: dir, suffixes: desc.auxiliaryCacheSuffixes)
            if let auxDir = auxiliaryCachesDirectory {
                total += Self.auxiliaryCacheBytes(in: auxDir, suffixes: desc.auxiliaryCacheSuffixes)
            }
        }
        return total
    }

    /// 统计所有已安装本地语音模型占用的总磁盘字节数。
    public func totalInstalledDiskBytes() -> Int64 {
        var total: Int64 = 0
        for modelID in LocalVoiceModelID.allCases where isInstalled(modelID) {
            total += diskBytes(for: modelID)
        }
        return total
    }

    // MARK: - 下载与取消（URLSessionDownloadTask 流式落盘 + SHA-256 强校验 + 原子移入）

    /// 下载并强校验目标本地语音模型；若同一模型已有下载在进行中则直接复用该任务。
    @discardableResult
    public func download(
        _ modelID: LocalVoiceModelID,
        source: LocalVoiceDownloadSource = .verifiedMirror,
        hfToken: String? = nil
    ) async throws -> URL {
        if let existing = activeDownloadTasks[modelID] {
            return try await existing.value
        }

        let desc = descriptorProvider(modelID)
        let effectiveToken = Self.normalizedToken(hfToken) ?? Self.normalizedToken(hfTokenProvider?())
        let mirrors = try Self.resolveMirrors(
            descriptor: desc,
            source: source,
            hasHFToken: effectiveToken != nil
        )
        guard !mirrors.isEmpty else {
            throw LocalVoiceError.invalidSourceURL("未指定可用的模型下载源。")
        }

        let totalBytes = desc.totalExpectedBytes
        statuses[modelID] = .downloading(
            progress: 0,
            downloadedBytes: 0,
            totalBytes: totalBytes,
            currentFile: desc.files.first?.displayFilename ?? desc.displayName
        )

        let task = Task<URL, Error> { @MainActor [weak self] in
            guard let self else { throw LocalVoiceError.cancelled }
            defer {
                self.activeDownloadTasks.removeValue(forKey: modelID)
                self.activeDownloadCancels.removeValue(forKey: modelID)
            }
            do {
                let installedDir = try await self.executeDownloadPipeline(
                    modelID: modelID,
                    descriptor: desc,
                    mirrors: mirrors,
                    hfToken: effectiveToken
                )
                return installedDir
            } catch is CancellationError {
                self.restoreIdleStatusAfterAbort(for: modelID)
                throw LocalVoiceError.cancelled
            } catch let voiceError as LocalVoiceError {
                if voiceError == .cancelled {
                    self.restoreIdleStatusAfterAbort(for: modelID)
                } else {
                    self.statuses[modelID] = .failed(voiceError.localizedDescription)
                }
                throw voiceError
            } catch {
                self.statuses[modelID] = .failed(error.localizedDescription)
                throw error
            }
        }

        activeDownloadTasks[modelID] = task
        return try await task.value
    }

    /// 取消正在进行中的模型下载，并立即回收临时文件。
    public func cancelDownload(_ modelID: LocalVoiceModelID) {
        activeDownloadCancels[modelID]?()
        activeDownloadCancels.removeValue(forKey: modelID)
        activeDownloadTasks[modelID]?.cancel()
        activeDownloadTasks.removeValue(forKey: modelID)
        restoreIdleStatusAfterAbort(for: modelID)
    }

    // MARK: - 本地目录离线导入（同样强制执行 SHA-256 与大小校验）

    /// 从用户选取的本地目录离线导入模型权重：先复制到 staging 目录做完整大小与 SHA-256 校验，通过后原子移入正式目录。
    @discardableResult
    public func importLocalModel(
        _ modelID: LocalVoiceModelID,
        from sourceDirectory: URL
    ) async throws -> URL {
        guard activeDownloadTasks[modelID] == nil else {
            throw LocalVoiceError.ioFailed("模型正在下载中，请先取消下载后再导入。")
        }

        let desc = descriptorProvider(modelID)
        statuses[modelID] = .verifying

        let stagingDir = makeStagingDirectory(for: modelID)
        let finalDir = modelDirectory(for: modelID)

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try Self.performLocalImportOffMain(
                    sourceDirectory: sourceDirectory,
                    stagingDirectory: stagingDir,
                    finalDirectory: finalDir,
                    descriptor: desc
                )
            }.value

            statuses[modelID] = .installed(installedAt: result.installedAt, diskBytes: result.diskBytes)
            refreshStatuses()
            return finalDir
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: stagingDir)
            restoreIdleStatusAfterAbort(for: modelID)
            throw LocalVoiceError.cancelled
        } catch let voiceError as LocalVoiceError {
            try? FileManager.default.removeItem(at: stagingDir)
            statuses[modelID] = .failed(voiceError.localizedDescription)
            throw voiceError
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            let wrapped = LocalVoiceError.ioFailed(error.localizedDescription)
            statuses[modelID] = .failed(wrapped.localizedDescription)
            throw wrapped
        }
    }

    // MARK: - 删除模型与运行时缓存清理（含 .neutts-tiles / .neutts-sme）

    /// 删除目标模型及其全部自有文件与关联的运行时重排缓存（如 `.neutts-tiles` / `.neutts-sme`）。
    public func deleteModel(_ modelID: LocalVoiceModelID) throws {
        cancelDownload(modelID)

        let desc = descriptorProvider(modelID)
        let dir = modelDirectory(for: modelID)
        let fm = FileManager.default

        if fm.fileExists(atPath: dir.path) {
            for entry in desc.topLevelOwnedEntries {
                let target = dir.appendingPathComponent(entry)
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
            }
            // 同步清理模型目录内所有 `.neutts-tiles` / `.neutts-sme` 等运行时派生缓存文件
            try Self.removeAuxiliaryCaches(in: dir, suffixes: desc.auxiliaryCacheSuffixes, fileManager: fm)

            // 若目录内已无其他有效模型文件（仅剩元数据或 .DS_Store），清理空目录
            let remaining = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            let meaningful = remaining.filter { name in
                name != ".DS_Store" && !name.hasPrefix(".inkbridge-manifest-")
            }
            if meaningful.isEmpty {
                try? fm.removeItem(at: dir)
            } else {
                let marker = dir.appendingPathComponent(Self.manifestMarkerFilename(for: modelID))
                try? fm.removeItem(at: marker)
            }
        }

        if let auxDir = auxiliaryCachesDirectory, fm.fileExists(atPath: auxDir.path) {
            try? Self.removeAuxiliaryCaches(in: auxDir, suffixes: desc.auxiliaryCacheSuffixes, fileManager: fm)
        }

        statuses[modelID] = .notInstalled
        refreshStatuses()
    }

    // MARK: - 纯函数流式 SHA-256 与文件完整性校验（1 MB 分块，零内存峰值）

    /// 以 1 MB 固定缓冲区流式计算文件 SHA-256 小写十六进制摘要（239 MB ONNX 仅占 ~1 MB 内存）。
    public nonisolated static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1_048_576 // 1 MiB
        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: chunkSize)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 严格校验单个文件的字节大小与 SHA-256；任一项不匹配立即抛出精确错误。
    @discardableResult
    public nonisolated static func verifyFile(at url: URL, spec: LocalVoiceModelFileSpec) throws -> Int64 {
        let fm = FileManager.default
        guard let actualSize = regularFileSize(at: url, fileManager: fm) else {
            throw LocalVoiceError.ioFailed("无法读取待校验文件：\(spec.relativePath)")
        }
        if spec.expectedBytes > 0 && actualSize != spec.expectedBytes {
            throw LocalVoiceError.fileSizeMismatch(
                file: spec.relativePath,
                expected: spec.expectedBytes,
                actual: actualSize
            )
        }
        if let expectedHash = spec.expectedSHA256, !expectedHash.isEmpty {
            let actualHash = try sha256Hex(ofFileAt: url)
            if actualHash.lowercased() != expectedHash.lowercased() {
                throw LocalVoiceError.checksumMismatch(
                    file: spec.relativePath,
                    expected: expectedHash.lowercased(),
                    actual: actualHash.lowercased()
                )
            }
        }
        return actualSize
    }

    // MARK: - 内部下载管线

    private func executeDownloadPipeline(
        modelID: LocalVoiceModelID,
        descriptor: LocalVoiceModelDescriptor,
        mirrors: [LocalVoiceModelMirror],
        hfToken: String?
    ) async throws -> URL {
        let finalDir = modelDirectory(for: modelID)
        var lastError: Error = LocalVoiceError.ioFailed("没有可用的下载镜像。")

        for mirror in mirrors {
            try Task.checkCancellation()
            let stagingDir = makeStagingDirectory(for: modelID)
            defer {
                try? FileManager.default.removeItem(at: stagingDir)
            }

            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                let totalExpectedBytes = max(1, descriptor.totalExpectedBytes)
                var completedBytesBeforeCurrentFile: Int64 = 0
                // 同一次下载内若多个文件拥有相同已验证 SHA-256（例如 NeuTTS ANE 8 个 seanet 共享 7.8 MB weight.bin），直接本地拷贝免重复传输
                var verifiedLocalBySHA256: [String: URL] = [:]

                for fileSpec in descriptor.files {
                    try Task.checkCancellation()
                    let stagedFileURL = Self.resolveRelativePath(fileSpec.relativePath, under: stagingDir)
                    try FileManager.default.createDirectory(
                        at: stagedFileURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )

                    // 优先复用本次会话内已通过 SHA-256 校验的完全同内容文件
                    if let expectedHash = fileSpec.expectedSHA256,
                       let reusable = verifiedLocalBySHA256[expectedHash],
                       FileManager.default.fileExists(atPath: reusable.path) {
                        try FileManager.default.copyItem(at: reusable, to: stagedFileURL)
                        let verifiedSize = try await Task.detached(priority: .userInitiated) {
                            try Self.verifyFile(at: stagedFileURL, spec: fileSpec)
                        }.value
                        completedBytesBeforeCurrentFile += verifiedSize
                        let fraction = min(1.0, Double(completedBytesBeforeCurrentFile) / Double(totalExpectedBytes))
                        statuses[modelID] = .downloading(
                            progress: fraction,
                            downloadedBytes: completedBytesBeforeCurrentFile,
                            totalBytes: descriptor.totalExpectedBytes,
                            currentFile: fileSpec.displayFilename
                        )
                        continue
                    }

                    guard let remoteURL = mirror.fileURL(for: fileSpec.relativePath) else {
                        throw LocalVoiceError.invalidSourceURL(mirror.baseURL)
                    }

                    var request = URLRequest(url: remoteURL)
                    request.timeoutInterval = 120
                    if let token = hfToken, Self.shouldAttachHuggingFaceAuth(for: remoteURL, mirror: mirror) {
                        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    }

                    let fileDisplayName = fileSpec.displayFilename
                    let baseCompleted = completedBytesBeforeCurrentFile
                    let totalBytesSnapshot = descriptor.totalExpectedBytes

                    try await downloadSingleFile(
                        request: request,
                        destinationURL: stagedFileURL,
                        modelID: modelID,
                        expectedFileBytes: fileSpec.expectedBytes
                    ) { [weak self] bytesWritten, _ in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let aggregate = min(totalBytesSnapshot, baseCompleted + bytesWritten)
                            let fraction = totalBytesSnapshot > 0
                                ? min(0.99, Double(aggregate) / Double(totalBytesSnapshot))
                                : 0
                            self.statuses[modelID] = .downloading(
                                progress: fraction,
                                downloadedBytes: aggregate,
                                totalBytes: totalBytesSnapshot,
                                currentFile: fileDisplayName
                            )
                        }
                    }

                    try Task.checkCancellation()
                    statuses[modelID] = .verifying

                    // 严格校验字节数与 SHA-256；失败立刻删除临时文件并抛出错误
                    let verifiedSize: Int64
                    do {
                        verifiedSize = try await Task.detached(priority: .userInitiated) {
                            try Self.verifyFile(at: stagedFileURL, spec: fileSpec)
                        }.value
                    } catch {
                        try? FileManager.default.removeItem(at: stagedFileURL)
                        throw error
                    }

                    if let expectedHash = fileSpec.expectedSHA256, !expectedHash.isEmpty {
                        verifiedLocalBySHA256[expectedHash] = stagedFileURL
                    }
                    completedBytesBeforeCurrentFile += verifiedSize
                }

                try Task.checkCancellation()
                statuses[modelID] = .verifying

                let commitResult = try await Task.detached(priority: .userInitiated) {
                    try Self.commitStagingToFinalDirectory(
                        stagingDirectory: stagingDir,
                        finalDirectory: finalDir,
                        descriptor: descriptor
                    )
                }.value

                statuses[modelID] = .installed(
                    installedAt: commitResult.installedAt,
                    diskBytes: commitResult.diskBytes
                )
                return finalDir
            } catch is CancellationError {
                throw LocalVoiceError.cancelled
            } catch let err as LocalVoiceError {
                if err == .cancelled { throw err }
                lastError = err
                // 单源且校验失败或鉴权失败直接终止；多源时继续尝试下一校验镜像
                if mirrors.count == 1 {
                    throw err
                }
                continue
            } catch {
                lastError = error
                if mirrors.count == 1 {
                    throw error
                }
                continue
            }
        }

        throw lastError
    }

    private func downloadSingleFile(
        request: URLRequest,
        destinationURL: URL,
        modelID: LocalVoiceModelID,
        expectedFileBytes: Int64,
        onProgress: @escaping @Sendable (_ written: Int64, _ expected: Int64) -> Void
    ) async throws {
        let config = sessionConfiguration
        let runner = FileDownloadRunner(
            destinationURL: destinationURL,
            modelID: modelID,
            expectedFileBytes: expectedFileBytes,
            onProgress: onProgress
        )
        let session = URLSession(configuration: config, delegate: runner, delegateQueue: nil)
        defer {
            session.finishTasksAndInvalidate()
        }

        let task = session.downloadTask(with: request)
        activeDownloadCancels[modelID] = {
            task.cancel()
        }
        defer {
            activeDownloadCancels.removeValue(forKey: modelID)
        }

        try await withTaskCancellationHandler {
            try await runner.run(task: task)
        } onCancel: {
            task.cancel()
        }
    }

    private func makeStagingDirectory(for modelID: LocalVoiceModelID) -> URL {
        rootDirectory
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent("\(modelID.rawValue)-\(UUID().uuidString)", isDirectory: true)
    }

    private func restoreIdleStatusAfterAbort(for modelID: LocalVoiceModelID) {
        let desc = descriptorProvider(modelID)
        let dir = modelDirectory(for: modelID)
        if let info = Self.inspectInstalledFiles(in: dir, descriptor: desc) {
            statuses[modelID] = .installed(installedAt: info.installedAt, diskBytes: info.diskBytes)
        } else {
            statuses[modelID] = .notInstalled
        }
    }

    // MARK: - 静态磁盘原子落盘与校验辅助（nonisolated，可在后台线程安全执行）

    private nonisolated static func resolveMirrors(
        descriptor: LocalVoiceModelDescriptor,
        source: LocalVoiceDownloadSource,
        hasHFToken: Bool
    ) throws -> [LocalVoiceModelMirror] {
        switch source {
        case .localImport:
            return []
        case .huggingFaceOfficial:
            return [descriptor.officialSource]
        case .customBaseURL(let rawURL):
            let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard UnifiedAIServiceStore.isValidBaseURL(trimmed) else {
                throw LocalVoiceError.invalidSourceURL(rawURL)
            }
            return [
                LocalVoiceModelMirror(
                    label: "自定义镜像源",
                    baseURL: trimmed,
                    requiresHFToken: false,
                    isOfficial: false
                )
            ]
        case .verifiedMirror:
            if !descriptor.officialSource.requiresHFToken || hasHFToken {
                return [descriptor.officialSource] + descriptor.publicMirrors
            }
            return descriptor.publicMirrors
        }
    }

    private nonisolated static func shouldAttachHuggingFaceAuth(for url: URL, mirror: LocalVoiceModelMirror) -> Bool {
        if mirror.requiresHFToken { return true }
        guard let host = url.host?.lowercased() else { return false }
        return host == "huggingface.co" || host.hasSuffix(".huggingface.co")
    }

    private nonisolated static func normalizedToken(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private nonisolated static func resolveRelativePath(_ relativePath: String, under directory: URL) -> URL {
        var url = directory
        for component in relativePath.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    private nonisolated static func regularFileSize(at url: URL, fileManager: FileManager) -> Int64? {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    private nonisolated static func inspectInstalledFiles(
        in directory: URL,
        descriptor: LocalVoiceModelDescriptor
    ) -> (installedAt: Date, diskBytes: Int64)? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return nil }

        var totalBytes: Int64 = 0
        var latestModification: Date = .distantPast
        for spec in descriptor.requiredFiles {
            let fileURL = resolveRelativePath(spec.relativePath, under: directory)
            guard let size = regularFileSize(at: fileURL, fileManager: fm) else {
                return nil
            }
            if spec.expectedBytes > 0 && size != spec.expectedBytes {
                return nil
            }
            totalBytes += size
            if let modDate = (try? fm.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date,
               modDate > latestModification {
                latestModification = modDate
            }
        }
        let installedAt = latestModification == .distantPast ? Date() : latestModification
        return (installedAt, totalBytes)
    }

    private nonisolated static func performLocalImportOffMain(
        sourceDirectory: URL,
        stagingDirectory: URL,
        finalDirectory: URL,
        descriptor: LocalVoiceModelDescriptor
    ) throws -> (installedAt: Date, diskBytes: Int64) {
        let fm = FileManager.default
        let resolvedSource = locateEffectiveSourceDirectory(sourceDirectory, descriptor: descriptor, fileManager: fm)

        var missing: [String] = []
        for spec in descriptor.requiredFiles {
            let candidate = resolveRelativePath(spec.relativePath, under: resolvedSource)
            if regularFileSize(at: candidate, fileManager: fm) == nil {
                missing.append(spec.relativePath)
            }
        }
        guard missing.isEmpty else {
            throw LocalVoiceError.incompleteLocalImport(missingFiles: missing)
        }

        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        for spec in descriptor.files {
            let src = resolveRelativePath(spec.relativePath, under: resolvedSource)
            guard fm.fileExists(atPath: src.path) else {
                if spec.isRequired {
                    throw LocalVoiceError.incompleteLocalImport(missingFiles: [spec.relativePath])
                }
                continue
            }
            let dst = resolveRelativePath(spec.relativePath, under: stagingDirectory)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: dst)
            _ = try verifyFile(at: dst, spec: spec)
        }

        return try commitStagingToFinalDirectory(
            stagingDirectory: stagingDirectory,
            finalDirectory: finalDirectory,
            descriptor: descriptor
        )
    }

    /// 兼容用户选中了外层包装目录（例如目录内仅有一个子文件夹承载模型文件）的场景。
    private nonisolated static func locateEffectiveSourceDirectory(
        _ directory: URL,
        descriptor: LocalVoiceModelDescriptor,
        fileManager: FileManager
    ) -> URL {
        if let first = descriptor.requiredFiles.first {
            let direct = resolveRelativePath(first.relativePath, under: directory)
            if regularFileSize(at: direct, fileManager: fileManager) != nil {
                return directory
            }
            if let children = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for child in children {
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        let nested = resolveRelativePath(first.relativePath, under: child)
                        if regularFileSize(at: nested, fileManager: fileManager) != nil {
                            return child
                        }
                    }
                }
            }
        }
        return directory
    }

    private nonisolated static func commitStagingToFinalDirectory(
        stagingDirectory: URL,
        finalDirectory: URL,
        descriptor: LocalVoiceModelDescriptor
    ) throws -> (installedAt: Date, diskBytes: Int64) {
        let fm = FileManager.default
        try fm.createDirectory(at: finalDirectory, withIntermediateDirectories: true)
        excludeFromBackup(finalDirectory)

        var totalBytes: Int64 = 0
        for spec in descriptor.files {
            let stagedURL = resolveRelativePath(spec.relativePath, under: stagingDirectory)
            guard fm.fileExists(atPath: stagedURL.path) else {
                if spec.isRequired {
                    throw LocalVoiceError.ioFailed("暂存目录缺少必需文件：\(spec.relativePath)")
                }
                continue
            }
            let targetURL = resolveRelativePath(spec.relativePath, under: finalDirectory)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: stagedURL)
            } else {
                try fm.moveItem(at: stagedURL, to: targetURL)
            }
            excludeFromBackup(targetURL)
            totalBytes += regularFileSize(at: targetURL, fileManager: fm) ?? spec.expectedBytes
        }

        let now = Date()
        let marker: [String: String] = [
            "modelID": descriptor.id.rawValue,
            "versionTag": descriptor.versionTag,
            "installedAtISO8601": ISO8601DateFormatter().string(from: now),
            "diskBytes": String(totalBytes)
        ]
        if let data = try? JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted, .sortedKeys]) {
            let markerURL = finalDirectory.appendingPathComponent(manifestMarkerFilename(for: descriptor.id))
            try? data.write(to: markerURL, options: .atomic)
            excludeFromBackup(markerURL)
        }
        return (now, totalBytes)
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    private nonisolated static func manifestMarkerFilename(for id: LocalVoiceModelID) -> String {
        ".inkbridge-manifest-\(id.rawValue).json"
    }

    private nonisolated static func isAuxiliaryCacheEntry(_ name: String, suffixes: [String]) -> Bool {
        guard !suffixes.isEmpty else { return false }
        let lower = name.lowercased()
        for suffix in suffixes {
            let lowerSuffix = suffix.lowercased()
            if lower.hasSuffix(lowerSuffix) || lower.contains("\(lowerSuffix).") || lower == lowerSuffix {
                return true
            }
        }
        return false
    }

    private nonisolated static func auxiliaryCacheBytes(in directory: URL, suffixes: [String]) -> Int64 {
        guard !suffixes.isEmpty else { return 0 }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return 0
        }
        var total: Int64 = 0
        for item in items where isAuxiliaryCacheEntry(item.lastPathComponent, suffixes: suffixes) {
            total += directoryOrFileBytes(at: item, fileManager: fm)
        }
        return total
    }

    private nonisolated static func removeAuxiliaryCaches(
        in directory: URL,
        suffixes: [String],
        fileManager: FileManager
    ) throws {
        guard !suffixes.isEmpty,
              let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where isAuxiliaryCacheEntry(item.lastPathComponent, suffixes: suffixes) {
            try fileManager.removeItem(at: item)
        }
    }

    private nonisolated static func directoryOrFileBytes(at url: URL, fileManager: FileManager) -> Int64 {
        if let size = regularFileSize(at: url, fileManager: fileManager) {
            return size
        }
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var sum: Int64 = 0
        for case let child as URL in enumerator {
            if let size = regularFileSize(at: child, fileManager: fileManager) {
                sum += size
            }
        }
        return sum
    }
}

// MARK: - URLSessionDownloadDelegate 并发安全桥接器（满速直落盘 + 精确进度 + 取消安全）

private final class FileDownloadRunner: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let modelID: LocalVoiceModelID
    private let expectedFileBytes: Int64
    private let onProgress: @Sendable (_ written: Int64, _ expected: Int64) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private var moveError: Error?

    init(
        destinationURL: URL,
        modelID: LocalVoiceModelID,
        expectedFileBytes: Int64,
        onProgress: @escaping @Sendable (_ written: Int64, _ expected: Int64) -> Void
    ) {
        self.destinationURL = destinationURL
        self.modelID = modelID
        self.expectedFileBytes = expectedFileBytes
        self.onProgress = onProgress
    }

    func run(task: URLSessionDownloadTask) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.withLock {
                self.continuation = cont
            }
            task.resume()
        }
    }

    private func complete(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let c = continuation
            continuation = nil
            return c
        }
        guard let cont else { return }
        switch result {
        case .success:
            cont.resume(returning: ())
        case .failure(let error):
            cont.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedFileBytes
        onProgress(totalBytesWritten, expected)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let urlString = downloadTask.originalRequest?.url?.absoluteString ?? ""
            let err: Error
            if http.statusCode == 401 || http.statusCode == 403 {
                err = LocalVoiceError.authenticationRequired(
                    modelID: modelID,
                    detail: "HTTP \(http.statusCode)（请在设置页填写 Hugging Face Read Token 或切换免登录校验镜像）。"
                )
            } else {
                err = LocalVoiceError.httpError(
                    statusCode: http.statusCode,
                    url: urlString,
                    detail: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                )
            }
            lock.withLock { self.moveError = err }
            return
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.withLock {
                self.moveError = LocalVoiceError.ioFailed(error.localizedDescription)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let recordedMoveError = lock.withLock { moveError }
        if let recordedMoveError {
            complete(with: .failure(recordedMoveError))
            return
        }
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                complete(with: .failure(LocalVoiceError.cancelled))
            } else {
                complete(with: .failure(error))
            }
            return
        }
        if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let urlString = task.originalRequest?.url?.absoluteString ?? ""
            if http.statusCode == 401 || http.statusCode == 403 {
                complete(with: .failure(LocalVoiceError.authenticationRequired(
                    modelID: modelID,
                    detail: "HTTP \(http.statusCode)"
                )))
            } else {
                complete(with: .failure(LocalVoiceError.httpError(
                    statusCode: http.statusCode,
                    url: urlString,
                    detail: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                )))
            }
            return
        }
        complete(with: .success(()))
    }
}
