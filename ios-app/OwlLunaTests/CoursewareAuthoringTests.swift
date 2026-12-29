import XCTest
import CryptoKit
import InkBridgeKit
import PencilKit
@testable import OwlLuna

@MainActor
final class CoursewareAuthoringTests: XCTestCase {
    private let first = "\u{FEFF}<!doctype html><html><body>原稿 🍂</body></html>"
    private let second = "<!doctype html><html><body>新的题目</body></html>"
    private let third = "<html><body>换一幅图</body></html>"

    private func mustReject<T>(_ operation: @MainActor () async throws -> T,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("Expected rejection", file: file, line: line)
        } catch {}
    }

    func testRoundTripKeepsEntireNotebookAndOriginalFile() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let original = root.url.appending(path: "课堂原件.html")
        try Data(first.utf8).write(to: original)
        let subject = store.createSubject(name: "数学")
        let result = try await store.importLocalFile(at: original, subjectId: subject.id)
        guard case .htmlCourseware(let item) = result else { return XCTFail("Missing item") }
        let source = try await store.authoringSource(for: item.id)
        XCTAssertEqual(source.html, first)
        XCTAssertEqual(source.revision, SHA256.hash(data: Data(first.utf8)).map { String(format: "%02x", $0) }.joined())
        let before = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertNil(before)

        let bytes = PKDrawing(strokes: [dot(at: CGPoint(x: 12, y: 24))]).dataRepresentation()
        let slide = "slide:7"
        var document = store.loadDocument(for: item.id)
        document.activeSceneKey = slide
        document.referenceViewportWidth = 1234
        document.isGlobalBlackboardActive = true
        document.globalBlackboardLayer.drawingData = bytes
        document.layers[slide] = HTMLSceneLayerState(sceneKey: slide, drawingData: bytes,
            tapes: [TapeAnnotation(rect: CGRect(x: 10, y: 15, width: 20, height: 8))],
            textBoxes: [TextAnnotation(rect: CGRect(x: 15, y: 40, width: 88, height: 20), text: "已讲到这里")])
        store.saveDocument(document)
        let oldRevision = store.sceneLayerRevision(itemID: item.id, sceneKey: slide)
        store.renameItem(id: item.id, to: "课堂修改")
        store.toggleFavorite(id: item.id)

        let updated = try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision)
        XCTAssertEqual(updated.id, item.id)
        XCTAssertEqual(updated.entryFileURL, item.entryFileURL)
        XCTAssertEqual(updated.totalBytes, Int64(second.utf8.count))
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(second.utf8))
        XCTAssertEqual(try Data(contentsOf: original), Data(first.utf8))
        let previous = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(previous, first)
        let backup = try XCTUnwrap(CoursewareAuthoringLocation.backupURL(root: root.url, id: item.id, createDirectory: false))
        XCTAssertFalse(backup.path.hasPrefix(store.packagesRootURL.path + "/"))

        let restored = CoursewareStore(rootURL: root.url)
        let reopened = try await restored.authoringSource(for: item.id)
        XCTAssertEqual(reopened.html, second)
        XCTAssertTrue(reopened.item.isFavorite)
        XCTAssertEqual(reopened.item.title, "课堂修改")
        XCTAssertEqual(reopened.item.subjectId, subject.id)
        let notebook = restored.loadDocument(for: item.id)
        XCTAssertEqual(notebook.activeSceneKey, slide)
        XCTAssertEqual(notebook.referenceViewportWidth, 1234)
        XCTAssertTrue(notebook.isGlobalBlackboardActive)
        XCTAssertEqual(notebook.globalBlackboardLayer.drawingData, bytes)
        XCTAssertEqual(notebook.layers[slide]?.drawingData, bytes)
        XCTAssertEqual(notebook.layers[slide]?.tapes.count, 1)
        XCTAssertEqual(notebook.layers[slide]?.textBoxes.first?.text, "已讲到这里")
        XCTAssertEqual(restored.sceneLayerRevision(itemID: item.id, sceneKey: slide), oldRevision)

        try await restored.applyAuthoredHTML(second, to: item.id, expectedRevision: reopened.revision)
        let untouched = try await restored.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(untouched, first, "重复应用同一份稿件不应覆盖可用的上一版")
        try await restored.applyAuthoredHTML(first, to: item.id, expectedRevision: reopened.revision)
        let reverted = try await restored.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(reverted, second)
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(first.utf8))
    }

    func testCatalogFailureRollsBackEntryAndPriorBackupAndNewPackage() async throws {
        let root = temporaryRoot(self)
        let fm = FileManager.default
        let store = CoursewareStore(rootURL: root.url)
        let item = try await store.addAuthoredHTML(first, title: "测试")
        let initial = try await store.authoringSource(for: item.id)
        let committed = try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: initial.revision)
        let source = try await store.authoringSource(for: item.id)
        try fm.removeItem(at: store.catalogFileURL)
        try fm.createDirectory(at: store.catalogFileURL, withIntermediateDirectories: false)
        await mustReject { try await store.applyAuthoredHTML(third, to: item.id, expectedRevision: source.revision) }
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(second.utf8))
        XCTAssertEqual(store.item(id: item.id), committed)
        let previous = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(previous, first)
        await mustReject { try await store.addAuthoredHTML(second, title: "不会写入") }
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.packagesRootURL.path).count, 1)
        try fm.removeItem(at: store.catalogFileURL)
        try await store.applyAuthoredHTML(third, to: item.id, expectedRevision: source.revision)
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(third.utf8))
    }

    func testAnotherEditorUnsavedChangesStaleSessionAndConcurrentWriters() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let item = try await store.addAuthoredHTML(first, title: "并发")
        let source = try await store.authoringSource(for: item.id)
        let a = UUID(), b = UUID()
        store.registerEditor(self, itemID: item.id, sessionID: a) { false }
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision, editorSessionID: a)
        }
        store.registerEditor(self, itemID: item.id, sessionID: a) { true }
        store.registerEditor(self, itemID: item.id, sessionID: b) { true }
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision, editorSessionID: a)
        }
        store.unregisterEditor(sessionID: b)
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision, editorSessionID: b)
        }
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(first.utf8))
        let jobs = [second,third].map { text in
            Task { @MainActor in
                try? await store.applyAuthoredHTML(text, to: item.id, expectedRevision: source.revision, editorSessionID: a)
            }
        }
        var count = 0
        for job in jobs { if await job.value != nil { count += 1 } }
        XCTAssertEqual(count, 1)
        let prior = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(prior, first)
        store.unregisterEditor(sessionID: a)
        XCTAssertNil(store.deleteItem(id: item.id))
        await mustReject { try await store.authoringSource(for: item.id) }
        XCTAssertNil(store.restoreItem(id: item.id))
        let previous = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertEqual(previous, first)
        XCTAssertNil(store.deleteItem(id: item.id))
        XCTAssertNil(store.permanentlyDeleteTrashedItem(id: item.id))
        XCTAssertNil(try CoursewareAuthoringLocation.backupURL(root: store.rootURL, id: item.id, createDirectory: false))
    }

    func testSaveAsCopiesRelativeResourcesAndKeepsSourceSeparate() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let divider = store.createDivider(name: "第一册")
        let subject = store.createSubject(name: "几何", dividerId: divider.id)
        let item = try await store.addAuthoredHTML(first, title: "图形", subjectId: subject.id)
        let source = try await store.authoringSource(for: item.id)
        let resources = source.directoryURL.appending(path: "assets")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: false)
        let data = Data(".axes { color: navy }".utf8)
        try data.write(to: resources.appending(path: "axis.css"))
        try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision)
        await mustReject {
            try await store.addAuthoredHTML(third, title: "已过期", copyingPackageFrom: item.id, expectedRevision: source.revision)
        }
        let current = try await store.authoringSource(for: item.id)
        let sibling = try await store.addAuthoredHTML(third, title: "另存", copyingPackageFrom: item.id, expectedRevision: current.revision)
        let copy = try await store.authoringSource(for: sibling.id)
        XCTAssertNotEqual(item.id, sibling.id)
        XCTAssertNotEqual(source.directoryURL, copy.directoryURL)
        XCTAssertEqual(copy.item.subjectId, subject.id)
        XCTAssertEqual(copy.item.dividerId, divider.id)
        XCTAssertEqual(try Data(contentsOf: copy.directoryURL.appending(path: "assets/axis.css")), data)
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(second.utf8))
        XCTAssertEqual(copy.html, third)
        XCTAssertEqual(copy.item.extractedFileCount, 2)
        XCTAssertEqual(copy.item.totalBytes, Int64(third.utf8.count + data.count))
        XCTAssertFalse(store.hasAnnotations(for: sibling.id))
        let backup = try await store.previousAuthoredHTML(for: sibling.id)
        XCTAssertNil(backup)
        let other = store.createSubject(name: "课外")
        let moved = try await store.addAuthoredHTML(third, title: "另存到课外", subjectId: other.id,
                                                    copyingPackageFrom: item.id, expectedRevision: current.revision)
        XCTAssertEqual(moved.subjectId, other.id)
        XCTAssertNil(moved.dividerId)
    }

    func testClosedWritersAndFinalFlushInvalidateOnlyTheAnnotationRevision() async throws {
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let item = try await store.addAuthoredHTML(first, title: "课件")
        let a = UUID(), b = UUID()
        store.registerEditor(self, itemID: item.id, sessionID: a) { true }
        let initial = try await store.authoringSource(for: item.id)
        XCTAssertFalse(store.hasAnnotations(for: item.id))
        store.registerEditor(self, itemID: item.id, sessionID: b) { true }
        let layer = HTMLSceneLayerState(sceneKey: "slide:5", drawingData: Data([1,2,3]))
        XCTAssertEqual(store.saveSceneLayer(layer, for: item.id, editorSessionID: b, immediately: true)?.status, .saved)
        store.unregisterEditor(sessionID: b)
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: initial.revision,
                                              expectedAnnotationRevision: initial.annotationRevision, editorSessionID: a)
        }
        let afterOtherWindow = try await store.authoringSource(for: item.id)
        XCTAssertEqual(afterOtherWindow.revision, initial.revision)
        XCTAssertNotEqual(afterOtherWindow.annotationRevision, initial.annotationRevision)
        XCTAssertEqual(store.loadSceneLayer(itemID: item.id, sceneKey: layer.sceneKey).drawingData, layer.drawingData)
        let annDir = store.annotationsRootURL.appending(path: item.id.uuidString.lowercased())
        let files = try FileManager.default.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil)
        let drawing = try XCTUnwrap(files.first { $0.pathExtension == "pkdrawing" })
        try Data([3,2,1]).write(to: drawing, options: .atomic)
        let rewritten = try await store.authoringSource(for: item.id)
        XCTAssertNotEqual(rewritten.annotationRevision, afterOtherWindow.annotationRevision)
        store.registerEditor(self, itemID: item.id, sessionID: a) { [weak store] in
            let text = TextAnnotation(rect: CGRect(x: 1, y: 2, width: 12, height: 33), text: "批注")
            let notes = HTMLSceneLayerState(sceneKey: "slide:3", textBoxes: [text])
            return store?.saveSceneLayer(notes, for: item.id, editorSessionID: a, immediately: true)?.status == .saved
        }
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: rewritten.revision,
                                              expectedAnnotationRevision: rewritten.annotationRevision, editorSessionID: a)
        }
        let checked = try await store.authoringSource(for: item.id)
        XCTAssertNotEqual(checked.annotationRevision, rewritten.annotationRevision)
        XCTAssertEqual(checked.html, first)
        let unmodified = try await store.previousAuthoredHTML(for: item.id)
        XCTAssertNil(unmodified)
        store.registerEditor(self, itemID: item.id, sessionID: a) { true }
        store.toggleFavorite(id: item.id)
        try Data([9]).write(to: store.thumbnailsRootURL.appending(path: item.id.uuidString.lowercased() + ".jpg"))
        try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: checked.revision,
                                          expectedAnnotationRevision: checked.annotationRevision, editorSessionID: a)
        let saved = try await store.authoringSource(for: item.id)
        XCTAssertEqual(saved.html, second)
        XCTAssertEqual(saved.annotationRevision, checked.annotationRevision)
        XCTAssertTrue(saved.item.isFavorite)
    }

    func testPurgeNotificationIsScopedToCommittedPermanentRemoval() async throws {
        @MainActor final class Recorder { var ids = [UUID]() }
        let recorded = Recorder()
        let store = CoursewareStore(rootURL: temporaryRoot(self).url)
        let fm = FileManager.default
        let victim = try await store.addAuthoredHTML(first, title: "待删除")
        let other = try await store.addAuthoredHTML(first, title: "保留")
        for id in [victim.id, other.id] {
            let opened = try await store.authoringSource(for: id)
            try await store.applyAuthoredHTML(second, to: id, expectedRevision: opened.revision)
        }
        let token = NotificationCenter.default.addObserver(forName: .inkBridgeDidPurgeAuthoringData,
                                                            object: store, queue: nil) { event in
            guard let id = event.userInfo?["itemID"] as? UUID else { return }
            MainActor.assumeIsolated { recorded.ids.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        XCTAssertNil(store.deleteItem(id: victim.id))
        XCTAssertNil(store.restoreItem(id: victim.id))
        let previous = try await store.previousAuthoredHTML(for: victim.id)
        XCTAssertEqual(previous, first)
        XCTAssertNil(store.deleteItem(id: victim.id))
        try fm.removeItem(at: store.catalogFileURL)
        try fm.createDirectory(at: store.catalogFileURL, withIntermediateDirectories: false)
        XCTAssertTrue(store.permanentlyDeleteTrashedItem(id: victim.id) != nil)
        XCTAssertTrue(recorded.ids.isEmpty)
        try fm.removeItem(at: store.catalogFileURL)
        let backup = try XCTUnwrap(CoursewareAuthoringLocation.backupURL(root: store.rootURL, id: victim.id, createDirectory: false))
        // 无法安全清理这个路径时也必须清除对应工作副本，不能回滚为孤立的书架条目。
        try fm.removeItem(at: backup)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        XCTAssertTrue(store.permanentlyDeleteTrashedItem(id: victim.id) != nil)
        XCTAssertEqual(recorded.ids, [victim.id])
        XCTAssertTrue(fm.fileExists(atPath: backup.path))
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(victim.entryFileURL).path))
        let restored = CoursewareStore(rootURL: store.rootURL)
        XCTAssertFalse(restored.trashedItems.contains { $0.id == victim.id })
        XCTAssertNil(restored.item(id: victim.id))
        let untouched = try await restored.previousAuthoredHTML(for: other.id)
        XCTAssertEqual(untouched, first)
        XCTAssertNil(store.deleteItem(id: other.id))
        XCTAssertNil(store.permanentlyDeleteTrashedItem(id: other.id))
        XCTAssertEqual(recorded.ids, [victim.id, other.id])
        XCTAssertNil(try CoursewareAuthoringLocation.backupURL(root: store.rootURL, id: other.id, createDirectory: false))
    }

    func testReplacedPackageAndRedirectedResourcesAreRejected() async throws {
        let root = temporaryRoot(self)
        let fm = FileManager.default
        let store = CoursewareStore(rootURL: root.url)
        let item = try await store.addAuthoredHTML(first, title: "校验目录")
        let source = try await store.authoringSource(for: item.id)
        let outside = root.url.appending(path: "outside", directoryHint: .isDirectory)
        try fm.moveItem(at: source.directoryURL, to: outside)
        try fm.createSymbolicLink(at: source.directoryURL, withDestinationURL: outside)
        await mustReject { try await store.authoringSource(for: item.id) }
        try fm.removeItem(at: source.directoryURL)
        try fm.copyItem(at: outside, to: source.directoryURL)
        await mustReject { try await store.previousAuthoredHTML(for: item.id) }
        await mustReject { try await store.applyAuthoredHTML(third, to: item.id, expectedRevision: source.revision) }
        XCTAssertEqual(try Data(contentsOf: source.entryURL), Data(first.utf8))
        let refreshed = try await store.authoringSource(for: item.id)
        let unsafe = refreshed.directoryURL.appending(path: "external")
        try fm.createSymbolicLink(at: unsafe, withDestinationURL: outside)
        await mustReject {
            try await store.addAuthoredHTML(third, title: "禁止拷贝", copyingPackageFrom: item.id,
                                            expectedRevision: refreshed.revision)
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.packagesRootURL.path).count, 1)
        try fm.removeItem(at: unsafe)
        let handle = try FileHandle(forWritingTo: refreshed.entryURL)
        try handle.truncate(atOffset: 20 * 1024 * 1024 + 1)
        try handle.close()
        await mustReject { try await store.authoringSource(for: item.id) }
    }

    func testInvalidPathsSymlinksAndBrokenHTMLNeverOverwriteExternalFiles() async throws {
        let root = temporaryRoot(self)
        let fm = FileManager.default
        let store = CoursewareStore(rootURL: root.url)
        let item = try await store.addAuthoredHTML(first, title: "安全")
        let source = try await store.authoringSource(for: item.id)
        var malformed = item
        for path in ["../a.html", "pages//index.html", "/a.html", "file:///a.html", "a/./b.html", "not-css.css"] {
            malformed.entryRelativePath = path
            XCTAssertThrowsError(try CoursewareAuthoringLocation(item: malformed, packagesRoot: store.packagesRootURL))
        }
        await mustReject { try await store.applyAuthoredHTML(" \n ", to: item.id, expectedRevision: source.revision) }
        await mustReject { try await store.applyAuthoredHTML("<html>\0</html>", to: item.id, expectedRevision: source.revision) }
        let external = root.url.appending(path: "outside.html")
        try Data(first.utf8).write(to: external)
        malformed = item
        malformed.entryFileURL = external
        XCTAssertThrowsError(try CoursewareAuthoringLocation(item: malformed, packagesRoot: store.packagesRootURL))
        malformed = item
        malformed.bundleDirectoryURL = root.url
        XCTAssertThrowsError(try CoursewareAuthoringLocation(item: malformed, packagesRoot: store.packagesRootURL))
        try fm.removeItem(at: source.entryURL)
        try fm.createSymbolicLink(at: source.entryURL, withDestinationURL: external)
        await mustReject { try await store.authoringSource(for: item.id) }
        await mustReject { try await store.applyAuthoredHTML(third, to: item.id, expectedRevision: source.revision) }
        XCTAssertEqual(try Data(contentsOf: external), Data(first.utf8))
        try fm.removeItem(at: source.entryURL)
        try Data([0xff,0xc0,0x00]).write(to: source.entryURL)
        await mustReject { try await store.authoringSource(for: item.id) }
        let live = store.addLiveURL(URL(string: "https://example.invalid/lesson")!)
        await mustReject { try await store.authoringSource(for: live.id) }
    }
}
