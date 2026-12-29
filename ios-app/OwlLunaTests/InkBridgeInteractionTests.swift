import XCTest
import PencilKit
import InkBridgeKit
@testable import OwlLuna

@MainActor
final class InkBridgeInteractionTests: XCTestCase {
    private func line(_ x: CGFloat) -> PKStroke {
        ShapeSnap.stroke(.line(CGPoint(x: x, y: 80), CGPoint(x: x + 100, y: 80)),
                         tool: PKInkingTool(.pen, color: .black, width: 4), startingNear: .zero)
    }

    func testReplacingInkIsBoundToOriginalPageStrokesAndSelection() throws {
        let doc = UUID(), a = line(30), b = line(350)
        let ink = PKDrawing(strokes: [a, b])
        let source = try XCTUnwrap(AIInkSource(documentID: doc, layer: "A", drawing: ink, indices: [0]))
        XCTAssertTrue(source.matches(documentID: doc, layer: "A", drawing: ink, selection: [0]))
        XCTAssertTrue(source.matches(documentID: doc, layer: "A", drawing: PKDrawing(strokes: [a, b, line(560)]), selection: []))
        XCTAssertFalse(source.matches(documentID: doc, layer: "B", drawing: ink, selection: []))
        XCTAssertFalse(source.matches(documentID: UUID(), layer: "A", drawing: ink, selection: [0]))
        XCTAssertFalse(source.matches(documentID: doc, layer: "A", drawing: ink, selection: [1]))
        XCTAssertFalse(source.matches(documentID: doc, layer: "A", drawing: PKDrawing(strokes: [b]), selection: []))
        let cropped = AILassoCapture(sources: [source], viewportRect: ink.bounds)
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(cropped.imageData())))
        XCTAssertLessThan(image.size.width, 480, "No pixels of the neighbouring question at +320 points")
        XCTAssertGreaterThan(image.size.width, 270)
        XCTAssertEqual(try PKDrawing(data: source.selectedData).strokes.count, 1)
        let auto = try XCTUnwrap(AIInkSource.capture(in: a.renderBounds, documentID: doc, layer: "A", drawing: ink))
        XCTAssertEqual(auto.indices, [0])
    }

    func testLassoFollowsWhatIsVisibleButMatchesOnlyTheOriginalInk() throws {
        let doc = UUID()
        let a = line(45), b = line(190)
        var layout = CoursewareScrollLayout(regions: [
            HTMLBridgeScrollRegion(containerId: "proof", containerRect: CGRect(x: 0, y: 0, width: 320, height: 160))
        ])
        layout.registerNew([a])
        layout.regions[0].scrollY = 40
        layout.registerNew([b])
        let ink = PKDrawing(strokes: [a, b, line(430)])
        let source = try XCTUnwrap(AIInkSource(documentID: doc, layer: "A", drawing: ink,
                                               indices: [0, 1], scrollLayout: layout))
        let rendered = try PKDrawing(data: source.selectedData)
        XCTAssertEqual(rendered.strokes.count, 2)
        XCTAssertEqual(rendered.strokes[1].renderBounds.midY - rendered.strokes[0].renderBounds.midY, 40, accuracy: 0.5)
        XCTAssertTrue(source.matches(documentID: doc, layer: "A", drawing: ink, selection: [0, 1]))
        layout.regions[0].scrollY = 82
        XCTAssertNil(AIInkSource(documentID: doc, layer: "A", drawing: ink, indices: [0, 1], scrollLayout: layout))
    }

    func testLeavingPageInvalidatesPendingCaptureEvenBeforeSnapshotStarts() async {
        let ai = AIInkCaptureCoordinator()
        var snapshots = 0
        ai.snapshotProvider = { _, _ in snapshots += 1; return nil }
        ai.triggerForManualRect(CGRect(x: 10, y: 10, width: 150, height: 90),
                                viewportBounds: CGRect(x: 0, y: 0, width: 1000, height: 600))
        ai.invalidatePendingViewport()
        ai.triggerNow()
        await Task.yield()
        XCTAssertNil(ai.pendingCaptureRect)
        XCTAssertFalse(ai.canRetryLastAnalysis)
        XCTAssertEqual(snapshots, 0)
    }

    func testExternalDisplayHasOneOwnerAndOldStopCannotDisconnectNewOwner() {
        final class Owner: ExternalDisplayOwner {
            var lost = 0
            func didYieldExternalDisplay() { lost += 1 }
        }
        let a = Owner(), b = Owner(), screen = ExternalDisplay.shared
        screen.begin(for: a)
        XCTAssertFalse(screen.canStartAutomatically)
        screen.begin(for: b)
        XCTAssertEqual(a.lost, 1)
        XCTAssertTrue(screen.ownsDisplay(b))
        screen.end(for: a)
        XCTAssertTrue(screen.ownsDisplay(b))
        screen.pauseAutomaticStart(for: b)
        screen.end(for: b)
        XCTAssertFalse(screen.ownsDisplay(b))
        XCTAssertFalse(screen.canStartAutomatically)
        screen.begin(for: a)
        screen.end(for: a)
        XCTAssertTrue(screen.canStartAutomatically)
    }
}

extension InkBridgeInteractionTests {
    func testHoldOnSavedHTMLShapesPreviewsCancelsAndEditsAtZoom() throws {
        let origin = CGPoint(x: 60, y: 80)
        let shapes: [SnappedShape] = [
            .line(origin, CGPoint(x: 260, y: 80)),
            .ellipse(center: CGPoint(x: 150, y: 150), radii: CGSize(width: 70, height: 70), rotation: 0),
            .polygon([origin, CGPoint(x: 250, y: 80), CGPoint(x: 115, y: 240)]),
            .polygon([origin, CGPoint(x: 250, y: 80), CGPoint(x: 250, y: 200), CGPoint(x: 60, y: 200)])
        ]
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 720)
        let t = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 50, ty: 15)
        let transform = InkAnchorTransform(contentToScreen: t, screenToContent: t.inverted(),
                                           visibleContainerClipRect: bounds, isGlobalBlackboard: false)
        let identity = InkAnchorTransform(contentToScreen: .identity, screenToContent: .identity,
                                          visibleContainerClipRect: bounds, isGlobalBlackboard: false)
        for shape in shapes {
            let strokes = CanvasStrokeEngine.makeSnappedPKStrokes(shape: shape, startingNear: origin,
                brush: CanvasBrushConfiguration(), referenceSamples: [], transform: identity)
            let drawing = try PKDrawing(data: PKDrawing(strokes: strokes).dataRepresentation())
            let overlay = NotabilityOverlayView(frame: bounds)
            overlay.layoutIfNeeded()
            overlay.syncLayerState(drawing: drawing, tapes: [], textBoxes: [], transform: transform)
            let touch = try XCTUnwrap(drawing.strokes.first?.path.first?.location).applying(t)
            XCTAssertFalse(overlay.selectShapeForEditing(at: CGPoint(x: 815, y: 30)))
            XCTAssertTrue(overlay.selectShapeForEditing(at: touch), "Select \(shape)")
            let controls = overlay.shapeControls
            let selected = try XCTUnwrap(controls.selection)
            XCTAssertEqual(ShapeGeometry.kind(of: selected.shape), ShapeGeometry.kind(of: shape))
            let handles = ShapeGeometry.handles(of: selected.shape)
            let handle = try XCTUnwrap(handles.last)
            let start = handle.point.applying(t)
            XCTAssertTrue(overlay.shouldYieldPencilTouchToInteractiveSubview(at: start))
            XCTAssertTrue(overlay.hitTest(start, with: nil) === controls)
            let end = CGPoint(x: start.x + 90, y: start.y + 48)
            var changes = [PKDrawing]()
            overlay.onDrawingCommitted = { drawing, _ in changes.append(drawing) }
            controls.begin(at: start)
            controls.move(to: end)
            XCTAssertNotNil(controls.preview)
            XCTAssertTrue(changes.isEmpty)
            controls.cancel()
            XCTAssertNil(controls.preview)
            XCTAssertTrue(changes.isEmpty)
            controls.begin(at: start)
            controls.move(to: end, finishing: true)
            XCTAssertEqual(changes.count, 1)
            let saved = try PKDrawing(data: XCTUnwrap(changes.last).dataRepresentation())
            let edited = try XCTUnwrap(ShapeGeometry.editableShape(of: saved.strokes[0]))
            XCTAssertEqual(ShapeGeometry.kind(of: edited), ShapeGeometry.kind(of: shape))
            if case .line(let a, let b) = edited {
                XCTAssertEqual(a.x, origin.x, accuracy: 0.5)
                XCTAssertEqual(a.y, origin.y, accuracy: 0.5)
                XCTAssertEqual(b.x, 305, accuracy: 0.5)
                XCTAssertEqual(b.y, 104, accuracy: 0.5)
            } else if case .ellipse(let center, let radii, _) = edited {
                XCTAssertEqual(center.x, 150, accuracy: 1.0)
                XCTAssertEqual(center.y, 150, accuracy: 1.0)
                XCTAssertGreaterThan(radii.width, 105)
            }
            overlay.activeTool = .eraser
            XCTAssertTrue(controls.isHidden)
            XCTAssertFalse(overlay.selectShapeForEditing(at: touch))
        }
    }
}
