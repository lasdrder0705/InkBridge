import InkBridgeKit
import PencilKit
import UIKit
import XCTest
@testable import OwlLuna

@MainActor
final class InkBridgeLayerPersistenceTests: XCTestCase {
    private struct Fixture {
        let store: CoursewareStore
        let item: HTMLCoursewareItem
        let defaults: UserDefaults

        @MainActor func open() -> HTMLCoursewareViewController {
            let state = HTMLCoursewareWorkspaceController(
                item: item, store: store, prefs: InkBridgePreferencesStore(defaults: defaults),
                toolbox: Toolbox(defaults: defaults)
            )
            let host = HTMLCoursewareViewController(controller: state)
            host.loadViewIfNeeded()
            return host
        }
    }

    private func fixture() async throws -> Fixture {
        let name = "InkBridgeLayerTests-\(UUID())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = CoursewareStore(rootURL: root)
        let imported = try await store.importData(Data("<html><body>Local</body></html>".utf8), filename: "local.html")
        guard case .htmlCourseware(let item) = imported else { throw CocoaError(.fileReadCorruptFile) }
        return Fixture(store: store, item: item, defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
    }

    private func seed(_ f: Fixture, text: [TextAnnotation] = []) throws -> (metadata: URL, drawing: URL) {
        let points = (0..<8).map { index in
            PKStrokePoint(location: CGPoint(x: 42, y: 65 + CGFloat(index) * 5), timeOffset: Double(index) / 100,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.monoline, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let layer = HTMLSceneLayerState(sceneKey: f.item.activeSceneKey,
                                        drawingData: PKDrawing(strokes: [stroke]).dataRepresentation(),
                                        textBoxes: text)
        XCTAssertEqual(f.store.saveSceneLayer(layer, for: f.item.id, immediately: true)?.status, .saved)
        let directory = f.store.annotationsRootURL.appendingPathComponent(f.item.id.uuidString.lowercased())
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (try XCTUnwrap(files.first { $0.pathExtension == "json" }),
                try XCTUnwrap(files.first { $0.pathExtension == "pkdrawing" }))
    }

    func testConflictButtonCannotDiscardAnotherLayerOrLaterEdit() async throws {
        let f = try await fixture()
        let a = f.open(), b = f.open()
        defer { a.handleDocumentClosed(); b.handleDocumentClosed() }
        a.createDefaultTape(atContentPoint: CGPoint(x: 200, y: 90))
        b.createDefaultTape(atContentPoint: CGPoint(x: 200, y: 130))
        XCTAssertTrue(a.controller.saveBeforeLeaving())
        XCTAssertTrue(b.controller.saveBeforeLeaving())
        let old = try XCTUnwrap(b.controller.lastConflictNotice)
        XCTAssertEqual(f.store.conflictBackupFiles(for: f.item.id).count, 1)

        b.switchScene(to: "draft:next")
        b.createDefaultTape(atContentPoint: CGPoint(x: 200, y: 150))
        XCTAssertNil(b.controller.lastConflictNotice)
        b.controller.reloadActiveLayerFromDisk(old)
        b.reloadActiveLayerFromDisk(old)
        XCTAssertTrue(b.controller.hasUnsavedChanges)
        XCTAssertTrue(b.controller.canUndo)
        XCTAssertTrue(b.controller.saveBeforeLeaving())
        XCTAssertEqual(f.store.loadSceneLayer(itemID: f.item.id, sceneKey: "draft:next").tapes.count, 1)

        b.switchScene(to: old.sceneKey)
        b.createDefaultTape(atContentPoint: CGPoint(x: 200, y: 210))
        b.controller.reloadActiveLayerFromDisk(old)
        let recent = try XCTUnwrap(b.controller.lastConflictNotice)
        XCTAssertNotEqual(recent, old)
        XCTAssertEqual(f.store.conflictBackupFiles(for: f.item.id).count, 2)
        b.controller.reloadActiveLayerFromDisk(old)
        XCTAssertEqual(b.controller.lastConflictNotice, recent)
        b.controller.reloadActiveLayerFromDisk(recent)
        XCTAssertNil(b.controller.lastConflictNotice)
        XCTAssertEqual(f.store.loadSceneLayer(itemID: f.item.id, sceneKey: old.sceneKey).tapes.first?.rect.midY, 90)
    }

    func testLastWindowMustCloseBeforeTrashAndRestoredItemKeepsAnnotations() async throws {
        let f = try await fixture()
        let a = f.open(), b = f.open()
        a.createDefaultTape(atContentPoint: CGPoint(x: 180, y: 110))
        XCTAssertNotNil(f.store.deleteItem(id: f.item.id))
        try f.store.flushForBackup()
        a.handleDocumentClosed()
        XCTAssertNotNil(f.store.deleteItem(id: f.item.id))
        b.handleDocumentClosed()
        XCTAssertNil(f.store.deleteItem(id: f.item.id))
        let stale = HTMLSceneLayerState(sceneKey: f.item.activeSceneKey)
        XCTAssertEqual(f.store.saveSceneLayer(stale, for: f.item.id, immediately: true)?.status, .failed)

        let reloaded = CoursewareStore(rootURL: f.store.rootURL)
        XCTAssertNil(reloaded.item(id: f.item.id))
        XCTAssertEqual(reloaded.trashedItems.first?.id, f.item.id)
        XCTAssertNil(reloaded.restoreItem(id: f.item.id))
        let restored = CoursewareStore(rootURL: f.store.rootURL)
        XCTAssertNotNil(restored.item(id: f.item.id))
        XCTAssertEqual(restored.loadSceneLayer(itemID: f.item.id, sceneKey: f.item.activeSceneKey).tapes.count, 1)
    }

    func testLegacyMetadataAndMalformedJSONDoNotEraseInk() async throws {
        let f = try await fixture()
        let files = try seed(f)
        let ink = try Data(contentsOf: files.drawing)
        let bytes = try Data(contentsOf: files.metadata)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json.removeValue(forKey: "pinnedAICards")
        json.removeValue(forKey: "drawingByteCount")
        try JSONSerialization.data(withJSONObject: json).write(to: files.metadata, options: .atomic)
        let key = f.item.activeSceneKey
        XCTAssertEqual(f.store.loadDocument(for: f.item.id).layers[key]?.drawingData, ink)
        XCTAssertFalse(f.store.inspectSceneFiles(itemID: f.item.id, sceneKey: key).needsBackup)

        let malformed = Data("{".utf8)
        try malformed.write(to: files.metadata, options: .atomic)
        XCTAssertEqual(f.store.loadDocument(for: f.item.id).layers[key]?.drawingData, ink)
        let host = f.open()
        defer { host.handleDocumentClosed() }
        XCTAssertTrue(host.controller.hasDamagedLayerNotice)
        host.createDefaultTape(atContentPoint: CGPoint(x: 180, y: 110))

        let recovery = files.metadata.deletingLastPathComponent().appendingPathComponent("Recovery")
        try Data([1]).write(to: recovery)
        XCTAssertFalse(host.controller.saveBeforeLeaving())
        XCTAssertEqual(try Data(contentsOf: files.metadata), malformed)
        XCTAssertEqual(try Data(contentsOf: files.drawing), ink)
        try FileManager.default.removeItem(at: recovery)
        XCTAssertTrue(host.controller.saveBeforeLeaving())
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent(files.metadata.lastPathComponent)), malformed)
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent(files.drawing.lastPathComponent)), ink)
        let saved = f.store.loadSceneLayer(itemID: f.item.id, sceneKey: key)
        XCTAssertEqual(try PKDrawing(data: saved.drawingData).strokes.count, 1)
        XCTAssertEqual(saved.tapes.count, 1)
    }

    func testSavingOtherPageCannotDismissFailureOrAllowSilentExit() async throws {
        let f = try await fixture()
        let files = try seed(f)
        let host = f.open()
        defer { host.handleDocumentClosed() }
        let fm = FileManager.default
        let original = files.drawing.appendingPathExtension("original")
        try fm.moveItem(at: files.drawing, to: original)
        try fm.createDirectory(at: files.drawing, withIntermediateDirectories: false)
        host.createDefaultTape(atContentPoint: CGPoint(x: 180, y: 130))
        XCTAssertFalse(host.controller.saveBeforeLeaving())
        host.switchScene(to: "draft:next")
        host.createDefaultTape(atContentPoint: CGPoint(x: 200, y: 150))
        XCTAssertFalse(host.controller.saveBeforeLeaving())
        XCTAssertNotNil(host.controller.lastSaveErrorNotice)
        XCTAssertThrowsError(try f.store.flushForBackup())
        XCTAssertEqual(f.store.loadSceneLayer(itemID: f.item.id, sceneKey: "draft:next").tapes.count, 1)

        try fm.removeItem(at: files.drawing)
        try fm.moveItem(at: original, to: files.drawing)
        host.controller.retrySaveActiveLayer()
        XCTAssertNil(host.controller.lastSaveErrorNotice)
        XCTAssertFalse(host.controller.hasUnsavedChanges)
        XCTAssertEqual(f.store.loadSceneLayer(itemID: f.item.id, sceneKey: f.item.activeSceneKey).tapes.count, 1)
    }

    func testEditingTextAfterUndoInvalidatesStaleClearRedo() async throws {
        let f = try await fixture()
        var box = TextAnnotation(rect: CGRect(x: 25, y: 35, width: 170, height: 60), text: "A")
        _ = try seed(f, text: [box])
        let host = f.open()
        defer { host.handleDocumentClosed() }
        let overlay = try XCTUnwrap(host.view.subviews.flatMap(\.subviews).compactMap { $0 as? NotabilityOverlayView }.first)
        host.clearCurrentLayer()
        host.performUndo()
        XCTAssertTrue(host.controller.canRedo)
        box.text = "B"
        overlay.onTextBoxChanged?(box)
        XCTAssertFalse(host.controller.canRedo)
        host.performRedo()
        XCTAssertTrue(host.controller.saveBeforeLeaving())
        XCTAssertEqual(f.store.loadSceneLayer(itemID: f.item.id, sceneKey: f.item.activeSceneKey).textBoxes.first?.text, "B")
    }
}
