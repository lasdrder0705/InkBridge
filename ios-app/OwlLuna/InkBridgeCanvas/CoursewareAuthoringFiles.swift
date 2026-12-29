import Foundation
import CryptoKit
import Darwin
import InkBridgeKit

/// 仅在本机原生层使用。网页只会收到入口内容，不能指定或回传任意文件路径。
struct CoursewareAuthoringSource: Sendable {
    let item: HTMLCoursewareItem
    let html: String
    let revision: String
    let annotationRevision: String
    let entryURL: URL
    let directoryURL: URL
}

struct CoursewareAuthoringError: LocalizedError, Sendable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    static let changed = Self("课件已在其他地方更改，请重新打开后再应用，或将改稿另存为新课件。")
    static let invalidPath = Self("课件入口或资源不在受信任的本地课件包中，已停止读写。")
    static let invalidHTML = Self("请选择非空的 UTF-8 HTML 课件，入口文件最多 20 MiB。")
}

/// 对书架当前入口进行物理定位。不沿用旧沙盒中的绝对路径，不越过任何一级符号链接。
struct CoursewareAuthoringLocation: Sendable, Equatable {
    typealias Failure = CoursewareAuthoringError
    private static let maxSize = 20 * 1024 * 1024
    private static let manifest = "inkbridge-manifest.json"

    fileprivate struct Node: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64

        init(_ attrs: [FileAttributeKey: Any]) throws {
            guard let device = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber else {
                throw Failure.invalidPath
            }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
        }
    }

    private struct FileStamp: Equatable, Sendable {
        let node: Node
        let modified: Date
        let bytes: Int

        init(_ url: URL) throws {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                  let date = attrs[.modificationDate] as? Date, let size = attrs[.size] as? NSNumber else {
                throw Failure.invalidPath
            }
            node = try Node(attrs)
            modified = date
            bytes = size.intValue
        }
    }

    let entryURL: URL
    let directoryURL: URL
    let entryRelativePath: String
    private let directories: [Node]
    private let stamp: FileStamp

    /// A rollback replaces the inode with freshly staged, byte-identical data. The revision
    /// protects the file bytes, while directory identity guards against switching packages.
    func sameTarget(as other: Self) -> Bool {
        directories == other.directories && entryURL == other.entryURL
    }

    static func verifyDirectory(_ url: URL) throws {
        _ = try directoryNode(url)
    }

    private static func directoryNode(_ url: URL) throws -> Node {
        guard url.isFileURL else { throw Failure.invalidPath }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw Failure.invalidPath }
        return try Node(attrs)
    }

    private static func validComponent(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." &&
        part.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
    }

    init(item: HTMLCoursewareItem, packagesRoot: URL) throws {
        guard let name = item.packageDirectoryName, Self.validComponent(name),
              let path = item.entryRelativePath, !path.isEmpty else { throw Failure.invalidPath }
        let parts = path.components(separatedBy: "/")
        guard parts.allSatisfy(Self.validComponent), let filename = parts.last,
              ["htm","html"].contains((filename as NSString).pathExtension.lowercased()) else {
            throw Failure.invalidPath
        }
        var nodes = try [Self.directoryNode(packagesRoot.deletingLastPathComponent()), Self.directoryNode(packagesRoot)]
        let directory = packagesRoot.appending(path: name, directoryHint: .isDirectory)
        nodes.append(try Self.directoryNode(directory))
        var parent = directory
        for component in parts.dropLast() {
            parent.append(path: component, directoryHint: .isDirectory)
            nodes.append(try Self.directoryNode(parent))
        }
        let entry = parent.appending(path: filename, directoryHint: .notDirectory)
        // Rehydrated URLs must agree with the package coordinates. They are never used as a fallback.
        for (stored, local) in [(item.bundleDirectoryURL,directory), (item.entryFileURL,entry)] {
            if let stored {
                guard stored.isFileURL, stored.resolvingSymlinksInPath().standardizedFileURL.path ==
                    local.resolvingSymlinksInPath().standardizedFileURL.path else { throw Failure.invalidPath }
            }
        }
        stamp = try FileStamp(entry)
        guard (1...Self.maxSize).contains(stamp.bytes) else { throw Failure.invalidHTML }
        directoryURL = directory
        entryURL = entry
        entryRelativePath = path
        directories = nodes
    }

    static func validatedBytes(_ html: String) throws -> Data {
        guard (1...maxSize).contains(html.utf8.count), !html.utf8.contains(0),
              html.contains(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) else { throw Failure.invalidHTML }
        return Data(html.utf8)
    }

    private static func load(_ url: URL, expected: FileStamp) throws -> Data {
        guard (1...maxSize).contains(expected.bytes) else { throw Failure.invalidHTML }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: expected.bytes + 1),
              data.count == expected.bytes, try FileStamp(url) == expected else { throw Failure.changed }
        return data
    }

    private static func decode(_ data: Data) throws -> String {
        // String(data:encoding:) strips a UTF-8 BOM, breaking the raw byte revision and a no-op round trip.
        guard let html = String(validating: data, as: UTF8.self), !html.utf8.contains(0),
              html.contains(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) else { throw Failure.invalidHTML }
        return html
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// 图层按文件原子替换。只比较名称、文件身份、大小与修改时刻，不加载或解码大笔迹。
    /// 缩略图、收藏、目录重排等都不属于批注版本。无图层和空目录是同一状态。
    static func annotationRevision(in directory: URL) throws -> String {
        try verifyDirectory(directory.deletingLastPathComponent())
        let fm = FileManager.default
        do {
            try verifyDirectory(directory)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return digest(Data())
        }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" || $0.pathExtension == "pkdrawing" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var list = Data()
        for file in files {
            let stamp = try FileStamp(file)
            list.append(contentsOf: file.lastPathComponent.utf8)
            list.append(0)
            list.append(contentsOf: "\(stamp.node.device):\(stamp.node.inode):\(stamp.bytes):\(stamp.modified.timeIntervalSinceReferenceDate.bitPattern)\n".utf8)
        }
        return digest(list)
    }

    func read() throws -> (html: String, revision: String) {
        let bytes = try Self.load(entryURL, expected: stamp)
        return (try Self.decode(bytes), Self.digest(bytes))
    }

    private func checkedEntry(_ revision: String) throws -> Data {
        let original = try Self.load(entryURL, expected: stamp)
        guard Self.digest(original) == revision else { throw Failure.changed }
        _ = try Self.decode(original)
        return original
    }

    /// 回退副本永远位于 Packages 之外，课件脚本没有读取权限。
    static func backupURL(root: URL, id: UUID, createDirectory: Bool) throws -> URL? {
        let fm = FileManager.default
        let dir = root.appending(path: "AuthoringBackups", directoryHint: .isDirectory)
        try verifyDirectory(root)
        if !fm.fileExists(atPath: dir.path) {
            guard createDirectory else { return nil }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try verifyDirectory(dir)
        let file = dir.appending(path: id.uuidString.lowercased() + ".html")
        if fm.fileExists(atPath: file.path) { _ = try FileStamp(file) }
        else if !createDirectory { return nil }
        return file
    }

    static func previous(root: URL, id: UUID) throws -> String? {
        guard let url = try backupURL(root: root, id: id, createDirectory: false) else { return nil }
        return try decode(load(url, expected: FileStamp(url)))
    }

    struct PreparedEdit: Sendable {
        let stage: URL
        let backup: URL
        let byteDelta: Int64
        fileprivate let stageID: Node
        fileprivate let backupDirectoryID: Node
        fileprivate var keepForRecovery = false

        func discard() {
            guard !keepForRecovery, (try? directoryNode(backup.deletingLastPathComponent())) == backupDirectoryID,
                  (try? directoryNode(stage)) == stageID else { return }
            try? FileManager.default.removeItem(at: stage)
        }

        /// POSIX rename replaces a single file in place. Both sides live on the same app volume.
        private func replace(_ source: URL, _ target: URL) throws {
            guard rename(source.path, target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        /// 无悬挂点。提交目录失败时用已暂存的原始字节原子恢复，无须在磁盘已满时再分配一份文件。
        mutating func install(at target: URL, commit: () throws -> Void) throws {
            let old = stage.appending(path: "old")
            let new = stage.appending(path: "new")
            let prior = stage.appending(path: "prior")
            guard try directoryNode(backup.deletingLastPathComponent()) == backupDirectoryID,
                  try directoryNode(stage) == stageID else { throw Failure.invalidPath }
            _ = try FileStamp(new)
            _ = try FileStamp(old)
            let fm = FileManager.default
            let hadBackup = fm.fileExists(atPath: backup.path)
            if hadBackup {
                _ = try FileStamp(backup)
                try replace(backup, prior)
            }
            var saved = false
            var installed = false
            do {
                try replace(old, backup)
                saved = true
                try replace(new, target)
                installed = true
                try commit()
            } catch {
                do {
                    if installed { try replace(backup, target) }
                    else if saved { try replace(backup, old) }
                    if hadBackup { try replace(prior, backup) }
                } catch {
                    keepForRecovery = true
                    throw Failure("无法自动恢复写入前的课件，请保留当前工作副本并检查存储空间。")
                }
                throw error
            }
        }
    }

    func prepareEdit(_ html: String, root: URL, id: UUID, revision: String) throws -> PreparedEdit? {
        let new = try Self.validatedBytes(html)
        let old = try checkedEntry(revision)
        guard new != old else { return nil }
        guard let backup = try Self.backupURL(root: root, id: id, createDirectory: true) else { throw Failure.invalidPath }
        let parent = backup.deletingLastPathComponent()
        let stage = parent.appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
            try old.write(to: stage.appending(path: "old"), options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
            try new.write(to: stage.appending(path: "new"), options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
            return PreparedEdit(stage: stage, backup: backup, byteDelta: Int64(new.count - old.count),
                                stageID: try Self.directoryNode(stage), backupDirectoryID: try Self.directoryNode(parent))
        } catch {
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }

    /// 另存时保留嵌套入口相对路径及同包图片、脚本等依赖，不复制笔迹、旧清单或工坊的私有数据。
    func copyPackage(html: Data, title: String, revision: String,
                     importer: CoursewareArchiveImporter) throws -> ImportedCoursewarePackage {
        _ = try checkedEntry(revision)
        let fm = FileManager.default
        let id = UUID()
        let dest = importer.storageRootURL.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory)
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        do {
            let target = dest.appending(path: entryRelativePath, directoryHint: .notDirectory)
            var bytes = Int64(html.count), count = 0, copiedEntry = false
            var todo = [(directoryURL, dest)]
            while let (from, to) = todo.popLast() {
                try Self.verifyDirectory(from)
                for file in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
                    let name = file.lastPathComponent
                    guard Self.validComponent(name) else { throw Failure.invalidPath }
                    let copy = to.appending(path: name)
                    if from == directoryURL && name.lowercased() == Self.manifest { continue }
                    let attrs = try fm.attributesOfItem(atPath: file.path)
                    if attrs[.type] as? FileAttributeType == .typeDirectory {
                        try fm.createDirectory(at: copy, withIntermediateDirectories: false)
                        todo.append((file,copy))
                    } else {
                        let fileStamp = try FileStamp(file)
                        count += 1
                        guard count <= importer.maxEntryCount else { throw Failure("课件资源过多，请先精简。") }
                        if fileStamp.node == stamp.node {
                            guard fileStamp == stamp else { throw Failure.changed }
                            copiedEntry = true
                            continue
                        }
                        let size = Int64(fileStamp.bytes)
                        guard size >= 0, size <= importer.maxUncompressedBytes - bytes else {
                            throw Failure("课件资源过大，请先精简。")
                        }
                        bytes += size
                        try fm.copyItem(at: file, to: copy)
                    }
                }
            }
            guard copiedEntry else { throw Failure.changed }
            try html.write(to: target, options: .withoutOverwriting)
            let package = ImportedCoursewarePackage(id: id, title: title, documentType: .htmlBundle,
                bundleDirectoryURL: dest, entryFileURL: target, entryRelativePath: entryRelativePath,
                extractedFileCount: count, totalBytes: bytes)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(package).write(to: dest.appending(path: Self.manifest), options: .withoutOverwriting)
            return package
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
    }
}
