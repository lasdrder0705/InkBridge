import XCTest
import UIKit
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
        store.registerEditor(self, itemID: item.id, sessionID: b) { false }
        await mustReject {
            try await store.applyAuthoredHTML(second, to: item.id, expectedRevision: source.revision, editorSessionID: a)
        }
        // 多窗口均可干净落盘时允许应用，但已注销的旧会话仍必须被拒绝
        let cleanPeer = UUID()
        store.registerEditor(self, itemID: item.id, sessionID: cleanPeer) { true }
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
        store.unregisterEditor(sessionID: cleanPeer)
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
                                              expectedAnnotationRevision: initial.annotationRevision, editorSessionID: a,
                                              allowBackgroundAnnotationChanges: false)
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
                                              expectedAnnotationRevision: rewritten.annotationRevision, editorSessionID: a,
                                              allowBackgroundAnnotationChanges: false)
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
                                          expectedAnnotationRevision: checked.annotationRevision, editorSessionID: a,
                                          allowBackgroundAnnotationChanges: false)
        let saved = try await store.authoringSource(for: item.id)
        XCTAssertEqual(saved.html, second)
        XCTAssertEqual(saved.annotationRevision, checked.annotationRevision)
        XCTAssertTrue(saved.item.isFavorite)
        // 默认 allowBackgroundAnnotationChanges == true 时，后台批注变更不应阻断 HTML 更新
        let extraLayer = HTMLSceneLayerState(sceneKey: "slide:8", drawingData: Data([7, 8, 9]))
        XCTAssertEqual(store.saveSceneLayer(extraLayer, for: item.id, editorSessionID: a, immediately: true)?.status, .saved)
        try await store.applyAuthoredHTML(third, to: item.id, expectedRevision: saved.revision,
                                          expectedAnnotationRevision: saved.annotationRevision, editorSessionID: a)
        let updatedDefault = try await store.authoringSource(for: item.id)
        XCTAssertEqual(updatedDefault.html, third)
        XCTAssertNotEqual(updatedDefault.annotationRevision, saved.annotationRevision)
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

    // MARK: - HTML 笔记标尺连续旋转 / 精确设角 & 方形套索删除笔迹与批注回归测试

    func testInteractiveRulerContinuousRotationNeverDeadlocksAt120HzAndExpandsFingerHitZone() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let ruler = InteractiveRulerView()
        host.addSubview(ruler)
        ruler.placeCentered(in: host.bounds)

        var alignedAngles: [Int] = []
        var latestAngle: Double = -1
        ruler.onAngleAligned = { _, deg in alignedAngles.append(deg) }
        ruler.onAngleChanged = { deg in latestAngle = deg }

        // 1. 120Hz 低角速度连续双指旋转（每帧仅转 0.1° ≈ 12°/s，远低于旧实现 312°/s 死锁阈值）
        ruler.applyRotationGesture(state: .began, rotation: 0, velocity: 0.2, midpointInSuperview: CGPoint(x: 512, y: 384))
        for step in 1...120 {
            let rad = CGFloat(step) * (0.1 * .pi / 180.0) // 累计旋转 12.0°
            let mid = CGPoint(x: 512 + CGFloat(step) * 0.5, y: 384 + CGFloat(step) * 0.25)
            ruler.applyRotationGesture(state: .changed, rotation: rad, velocity: 0.2, midpointInSuperview: mid)
        }
        ruler.applyRotationGesture(state: .ended, rotation: 12.0 * .pi / 180.0, velocity: 0.2)

        XCTAssertEqual(ruler.angleDegrees, 12.0, accuracy: 0.05, "120Hz 低速连续双指旋转必须平滑脱离 0° 磁吸并 1:1 跟手")
        XCTAssertEqual(latestAngle, 12.0, accuracy: 0.05)
        XCTAssertEqual(ruler.degreeBadgeText, "12°")
        XCTAssertEqual(ruler.rulerCenter.x, 512 + 60, accuracy: 0.5, "双指旋转应同步跟随双指中点平移")
        XCTAssertEqual(ruler.rulerCenter.y, 384 + 30, accuracy: 0.5)
        XCTAssertTrue(alignedAngles.isEmpty, "从 0° 起转脱离时不应重复误触发 0° 磁吸触觉")

        // 2. 低速旋至 45° 触发单次柔和磁吸，随后继续旋转平滑脱吸至 50°
        ruler.setAngleDegrees(42.0)
        alignedAngles.removeAll()
        ruler.applyRotationGesture(state: .began, rotation: 0, velocity: 0.3)
        for step in 1...80 {
            let rad = CGFloat(step) * (0.1 * .pi / 180.0) // 42° -> 50°
            ruler.applyRotationGesture(state: .changed, rotation: rad, velocity: 0.3)
            if step == 30 {
                // 42 + 3 = 45° 磁吸命中
                XCTAssertEqual(ruler.angleDegrees, 45.0, accuracy: 0.01)
            }
        }
        ruler.applyRotationGesture(state: .ended, rotation: 8.0 * .pi / 180.0, velocity: 0.3)
        XCTAssertEqual(alignedAngles, [45], "穿过 45° 磁吸区应仅触发一次触觉反馈")
        XCTAssertEqual(ruler.angleDegrees, 50.0, accuracy: 0.05, "越过 45° 后必须平滑脱吸到达 50°")

        // 3. 垂直手指命中热区扩展至 ±68pt（总高 136pt），同时 Apple Pencil 尺边投影仍严格锁在 72pt 视觉尺边
        ruler.setAngleDegrees(0)
        ruler.placeCentered(in: host.bounds)
        let expandedTopPoint = CGPoint(x: ruler.bounds.midX, y: ruler.bounds.midY - 62)
        let expandedBottomPoint = CGPoint(x: ruler.bounds.midX, y: ruler.bounds.midY + 62)
        let outsidePoint = CGPoint(x: ruler.bounds.midX, y: ruler.bounds.midY + 75)
        XCTAssertTrue(ruler.point(inside: expandedTopPoint, with: nil), "尺面上方 ±68pt 内手指应命中直尺")
        XCTAssertTrue(ruler.point(inside: expandedBottomPoint, with: nil), "尺面下方 ±68pt 内手指应命中直尺")
        XCTAssertFalse(ruler.point(inside: outsidePoint, with: nil), "超出 ±68pt 热区应透传给底层页面")

        let pencilNearTop = CGPoint(x: ruler.rulerCenter.x, y: ruler.rulerCenter.y - InteractiveRulerView.rulerHeight * 0.5 - 6)
        let projected = ruler.projectOntoRulerEdgeIfNear(pencilNearTop)
        XCTAssertNotNil(projected)
        XCTAssertEqual(projected?.projected.y ?? 0, ruler.rulerCenter.y - (InteractiveRulerView.rulerHeight * 0.5 + 1.5), accuracy: 0.01)

        // 4. 角度徽标热区 >= 76×36pt 且支持直接命中双击入口
        XCTAssertGreaterThanOrEqual(ruler.degreeBadgeFrameInRuler.width, 76)
        XCTAssertGreaterThanOrEqual(ruler.degreeBadgeFrameInRuler.height, 36)
        let badgeHitView = ruler.hitTest(CGPoint(x: ruler.bounds.midX, y: ruler.bounds.midY), with: nil)
        XCTAssertNotNil(badgeHitView)
        XCTAssertTrue(badgeHitView !== ruler, "命中角度徽标中心应返回可交互的 degreeBadge 子视图")
    }

    func testInteractiveRulerExactAngleInputNormalizationAndWorkspaceSync() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let item = try await store.addAuthoredHTML(first, title: "标尺精确角度")
        let suite = "RulerExactAngle-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed() }

        let overlay = try XCTUnwrap(findView(NotabilityOverlayView.self, in: host.view))
        workspace.isRulerVisible = true
        XCTAssertFalse(overlay.rulerView.isHidden)

        // 双击角度徽标触发精确输入浮层状态
        XCTAssertFalse(workspace.isRulerAngleInputPresented)
        overlay.rulerView.triggerExactAngleInput()
        XCTAssertTrue(workspace.isRulerAngleInputPresented)

        // 小数度 22.5°
        workspace.setRulerAngleDegrees(22.5)
        XCTAssertEqual(workspace.rulerAngleDegrees, 22.5, accuracy: 0.01)
        XCTAssertEqual(overlay.rulerView.angleDegrees, 22.5, accuracy: 0.01)
        XCTAssertEqual(overlay.rulerView.degreeBadgeText, "22.5°")

        // 负角 -45° -> 规范化为 135°
        workspace.setRulerAngleDegrees(-45)
        XCTAssertEqual(workspace.rulerAngleDegrees, 135.0, accuracy: 0.01)
        XCTAssertEqual(overlay.rulerView.degreeBadgeText, "135°")

        // > 180°（210° -> 30°）与 360° -> 0°
        workspace.setRulerAngleDegrees(210)
        XCTAssertEqual(workspace.rulerAngleDegrees, 30.0, accuracy: 0.01)
        XCTAssertEqual(overlay.rulerView.degreeBadgeText, "30°")

        workspace.setRulerAngleDegrees(360)
        XCTAssertEqual(workspace.rulerAngleDegrees, 0.0, accuracy: 0.01)
        XCTAssertEqual(overlay.rulerView.degreeBadgeText, "0°")

        workspace.dismissRulerAngleInput()
        XCTAssertFalse(workspace.isRulerAngleInputPresented)
    }

    func testRectangleLassoSelectsCrossingStrokesDeletesHandwritingAndAnnotationsWithUndo() async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let item = try await store.addAuthoredHTML(first, title: "方形套索删除")
        let suite = "RectLassoDelete-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        host.view.layoutIfNeeded()
        defer { host.handleDocumentClosed() }

        let overlay = try XCTUnwrap(findView(NotabilityOverlayView.self, in: host.view))
        // 笔迹 0：完全在框内；笔迹 1：长横线穿过选框（仅 ~20% 在框内）；笔迹 2：远离选框
        let enclosed = lineStroke(from: CGPoint(x: 160, y: 180), to: CGPoint(x: 240, y: 180), seed: 101)
        let crossing = lineStroke(from: CGPoint(x: 20, y: 220), to: CGPoint(x: 520, y: 220), seed: 102)
        let outside = lineStroke(from: CGPoint(x: 720, y: 540), to: CGPoint(x: 840, y: 540), seed: 103)
        let initialDrawing = PKDrawing(strokes: [enclosed, crossing, outside])
        overlay.onDrawingCommitted?(initialDrawing, "测试手写")
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 3)

        // 在选框内放一张便签与一个文本框，在选框外放一条记忆胶带
        let insideNote = StickyNoteAnnotation(rect: CGRect(x: 170, y: 250, width: 110, height: 80))
        let insideText = TextAnnotation(rect: CGRect(x: 150, y: 130, width: 90, height: 32), text: "待删文本")
        let outsideTape = TapeAnnotation(rect: CGRect(x: 680, y: 420, width: 120, height: 30))
        overlay.onStickyNoteCreated?(insideNote)
        overlay.onTextBoxCreated?(insideText)
        overlay.onTapeCreated?(outsideTape)

        workspace.selectTool(.lasso)
        workspace.lassoMode = .rectangle
        overlay.establishRectangleSelection(screenRect: CGRect(x: 140, y: 120, width: 140, height: 220))

        let snap = try XCTUnwrap(workspace.lassoSelection)
        XCTAssertEqual(snap.mode, .rectangle)
        XCTAssertEqual(snap.selectedIndices, [0, 1], "方形套索必须同时命中完全包围与穿过框内的手写笔迹")
        XCTAssertEqual(snap.selectedAnnotationCount, 2, "方形套索应统计框内的便签与文本框")
        XCTAssertTrue(snap.hasDeletableContent)

        // 删除选中内容 -> 仅保留框外笔迹与框外胶带，并自动清理选框
        workspace.deleteLassoSelection()
        XCTAssertNil(workspace.lassoSelection, "通过方形套索删除按钮删除后应清理选框")
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 1)
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 0)
        XCTAssertTrue(workspace.canUndo, "删除框选内容必须注册 Undo 撤销栈")

        // 一步撤销完整恢复被删除的笔迹与批注
        workspace.undo()
        XCTAssertEqual(overlay.contentDrawing.strokes.count, 3, "Undo 后应恢复全部 3 条笔迹")
        XCTAssertEqual(workspace.visibleStickyNotesInViewport().count, 1, "Undo 后应恢复被删除的便签")
    }

    private func findView<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let hit = root as? T { return hit }
        for sub in root.subviews {
            if let found = findView(type, in: sub) { return found }
        }
        return nil
    }

    private func lineStroke(from start: CGPoint, to end: CGPoint, seed: UInt32) -> PKStroke {
        let steps = 16
        let pts = (0...steps).map { i -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            return PKStrokePoint(
                location: p,
                timeOffset: Double(i) * 0.01,
                size: CGSize(width: 4, height: 4),
                opacity: 1,
                force: 1,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        return PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: pts, creationDate: Date()),
            transform: .identity,
            mask: nil,
            randomSeed: seed
        )
    }
}
