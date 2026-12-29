import Foundation
import CryptoKit
import InkBridgeKit

/// Whole-library backups carry each course's complete offline package and every scene, including the blackboard,
/// revision backups and the trash. Thumbnail caches and unrelated files never enter a notebook-only export.
struct CoursewareBackup: Sendable {
    static let folder = "InkBridgeCourseware"
    static let catalog = "catalog.json"
    private let base: URL
    private let snapshot: CoursewareCatalogSnapshot
    private let catalogBytes: Data
    private(set) var directories: [String] = []
    private(set) var checksums: [String: String] = [:]

    static func digest(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let part = try handle.read(upToCount: 512 * 1024), !part.isEmpty { digest.update(data: part) }
        return Data(digest.finalize()).base64EncodedString()
    }

    private static func readCatalog(_ base: URL) throws -> (CoursewareCatalogSnapshot, Data)? {
        let url = base.appending(path: catalog)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let bytes = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(CoursewareCatalogSnapshot.self, from: bytes),
              snapshot.schemaVersion == CoursewareCatalogSnapshot.currentSchemaVersion,
              Set(snapshot.items.map(\.id)).count == snapshot.items.count,
              Set(snapshot.dividers.map(\.id)).count == snapshot.dividers.count,
              Set(snapshot.subjects.map(\.id)).count == snapshot.subjects.count else {
            throw LibraryBackup.Failure.unreadable
        }
        return (snapshot, bytes)
    }

    private static func safe(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\\") && !path.contains("\0") &&
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func annotations(_ id: UUID) -> String { "Annotations/\(id.uuidString.lowercased())" }

    static func capture(_ root: StorageRoot) throws -> Self? {
        let base = root.url.appending(path: folder, directoryHint: .isDirectory)
        guard let (snapshot, data) = try readCatalog(base) else {
            for name in ["Packages", "Annotations"] {
                let url = base.appending(path: name)
                if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                   try !FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).isEmpty {
                    throw LibraryBackup.Failure.unverified
                }
            }
            return nil
        }
        var result = Self(base: base, snapshot: snapshot, catalogBytes: data)
        result.checksums["\(folder)/\(catalog)"] = Data(SHA256.hash(data: data)).base64EncodedString()
        var packages: Set<String> = []
        for item in snapshot.items {
            if item.kind == .htmlBundle {
                guard let name = item.packageDirectoryName, safe(name), !name.contains("/"),
                      let entry = item.entryRelativePath, safe(entry), packages.insert(name).inserted else {
                    throw LibraryBackup.Failure.unverified
                }
                let package = "Packages/\(name)"
                try result.include(package)
                guard result.checksums["\(folder)/\(package)/\(entry)"] != nil else { throw LibraryBackup.Failure.unverified }
            } else if item.kind != .htmlLiveURL {
                throw LibraryBackup.Failure.unverified
            }
            let notes = annotations(item.id)
            if FileManager.default.fileExists(atPath: base.appending(path: notes).path(percentEncoded: false)) {
                try result.include(notes)
            }
        }
        return result
    }

    private mutating func include(_ name: String) throws {
        let directory = base.appending(path: name, directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let values = try directory.resourceValues(forKeys: keys)
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw LibraryBackup.Failure.unverified }
        directories.append("\(Self.folder)/\(name)")
        var pending = [(directory, name)]
        while let (dir, prefix) = pending.popLast() {
            for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) {
                let path = "\(prefix)/\(file.lastPathComponent)"
                let values = try file.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { throw LibraryBackup.Failure.unverified }
                if values.isDirectory == true {
                    pending.append((file, path))
                } else if values.isRegularFile == true {
                    checksums["\(Self.folder)/\(path)"] = try Self.digest(file)
                } else {
                    throw LibraryBackup.Failure.unverified
                }
            }
        }
    }

    func stageCatalog(in staging: URL) throws {
        let destination = staging.appending(path: Self.folder, directoryHint: .isDirectory)
        for name in ["Packages", "Annotations"] {
            try FileManager.default.createDirectory(at: destination.appending(path: name), withIntermediateDirectories: true)
        }
        try catalogBytes.write(to: destination.appending(path: Self.catalog))
    }

    struct Changes: Equatable, Sendable {
        var added = 0
        var copies = 0
        var unchanged = 0
        var groups = 0
    }

    /// Compare a course against local bytes, not its original sandbox URL or the last-opened scene.
    private func matches(_ source: HTMLCoursewareItem, _ candidate: HTMLCoursewareItem, at target: URL) -> Bool {
        guard source.kind == candidate.kind, source.liveURL == candidate.liveURL,
              source.entryRelativePath == candidate.entryRelativePath,
              source.referenceViewportWidth == candidate.referenceViewportWidth,
              source.deletedAt == candidate.deletedAt else { return false }
        let fm = FileManager.default
        func equal(_ lhs: String, _ rhs: String) -> Bool {
            let left = base.appending(path: lhs).path(percentEncoded: false)
            let right = target.appending(path: rhs).path(percentEncoded: false)
            return (!fm.fileExists(atPath: left) && !fm.fileExists(atPath: right)) ||
                fm.contentsEqual(atPath: left, andPath: right)
        }
        if source.kind == .htmlBundle {
            guard let name = source.packageDirectoryName, let other = candidate.packageDirectoryName,
                  Self.safe(other), !other.contains("/"), equal("Packages/\(name)", "Packages/\(other)") else { return false }
        }
        return equal(Self.annotations(source.id), Self.annotations(candidate.id))
    }

    /// Stage additions under fresh paths and publish the new catalog last. Never replace local course content.
    func restore(into root: StorageRoot) async throws -> Changes {
        let fm = FileManager.default
        let target = root.url.appending(path: Self.folder, directoryHint: .isDirectory)
        let live = root == .live
        if live { try await CoursewareStore.shared.flushForBackup() }
        let original = try Self.readCatalog(target)?.0
        var merged = original ?? CoursewareCatalogSnapshot(dividers: [], subjects: [], items: [])
        var changes = Changes()
        var dividers: [UUID: UUID] = [:], subjects: [UUID: UUID] = [:]
        for divider in snapshot.dividers {
            if let local = merged.dividers.first(where: { $0.id == divider.id || $0.name == divider.name }) {
                dividers[divider.id] = local.id
            } else {
                merged.dividers.append(divider)
                changes.groups += 1
            }
        }
        for var subject in snapshot.subjects {
            if let id = subject.dividerId { subject.dividerId = dividers[id] ?? id }
            if let local = merged.subjects.first(where: {
                $0.id == subject.id || ($0.linkedFolderID != nil && $0.linkedFolderID == subject.linkedFolderID) ||
                    ($0.name == subject.name && $0.dividerId == subject.dividerId && $0.linkedFolderID == subject.linkedFolderID)
            }) {
                subjects[subject.id] = local.id
            } else {
                merged.subjects.append(subject)
                changes.groups += 1
            }
        }
        if original == nil {
            merged.favoriteToolBar = snapshot.favoriteToolBar
            merged.dismissedLibraryFolderIDs = snapshot.dismissedLibraryFolderIDs
        }
        var moves: [(URL, URL)] = []
        var packageNames = Set(merged.items.compactMap(\.packageDirectoryName))
        for source in snapshot.items {
            var item = source
            let conflict = merged.items.contains { $0.id == source.id }
            let recoveredTitle = "\(source.title)（从备份恢复）"
            if conflict, merged.items.contains(where: {
                ($0.id == source.id || ($0.title == recoveredTitle && $0.createdAt == source.createdAt)) &&
                    matches(source, $0, at: target)
            }) {
                changes.unchanged += 1
                continue
            }
            let oldNotes = base.appending(path: Self.annotations(source.id))
            if conflict || fm.fileExists(atPath: target.appending(path: Self.annotations(item.id)).path(percentEncoded: false)) {
                item.id = UUID()
                item.title = recoveredTitle
                changes.copies += 1
            } else {
                changes.added += 1
            }
            if let id = item.subjectId { item.subjectId = subjects[id] ?? id }
            if let id = item.dividerId { item.dividerId = dividers[id] ?? id }
            item.entryFileURL = nil
            item.bundleDirectoryURL = nil
            item.packageDirectoryName = nil
            if source.kind == .htmlBundle, let name = source.packageDirectoryName, let entry = source.entryRelativePath {
                let directory = target.appending(path: "Packages", directoryHint: .isDirectory)
                let taken = packageNames.contains(name) || fm.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false))
                let selected = taken ? UUID().uuidString.lowercased() : name
                packageNames.insert(selected)
                let newPackage = directory.appending(path: selected, directoryHint: .isDirectory)
                moves.append((base.appending(path: "Packages/\(name)"), newPackage))
                item.packageDirectoryName = selected
                item.bundleDirectoryURL = newPackage
                item.entryFileURL = newPackage.appending(path: entry)
            }
            if fm.fileExists(atPath: oldNotes.path(percentEncoded: false)) {
                moves.append((oldNotes, target.appending(path: Self.annotations(item.id))))
            }
            merged.items.append(item)
        }
        guard original != merged else { return changes }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(merged)
        try await Self.commit(moves, data: data, target: target, original: original, live: live)
        return changes
    }

    @MainActor
    private static func commit(_ moves: [(URL, URL)], data: Data, target: URL,
                               original: CoursewareCatalogSnapshot?, live: Bool) throws {
        let fm = FileManager.default
        if live { try CoursewareStore.shared.flushForBackup() }
        guard try readCatalog(target)?.0 == original else { throw LibraryBackup.Failure.unsaved(["HTML 课件目录已更改，请重试"]) }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        var installed: [URL] = []
        do {
            for (from, to) in moves {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: from, to: to)
                installed.append(to)
            }
            try data.write(to: target.appending(path: catalog), options: .atomic)
        } catch {
            for url in installed { try? fm.removeItem(at: url) }
            throw error
        }
        if live, !CoursewareStore.shared.retryLoadCatalog() { throw LibraryBackup.Failure.unreadable }
    }
}
