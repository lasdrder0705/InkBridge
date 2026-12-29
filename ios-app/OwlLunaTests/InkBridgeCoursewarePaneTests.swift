import XCTest
import WebKit
import PencilKit
import InkBridgeKit
@testable import OwlLuna

/// Exercise the production WKWebView, injected bridge, canvas and storage together.
/// Local decks can be added to the fixture with INKBRIDGE_LOCAL_SIMILAR and INKBRIDGE_LOCAL_PARALLEL.
@MainActor
final class InkBridgeCoursewarePaneTests: XCTestCase {
    private func find<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let found = root as? T { return found }
        for child in root.subviews {
            if let found = find(type, in: child) { return found }
        }
        return nil
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(condition(), "Timed out waiting for a bridge event")
    }

    private func draw(at point: CGPoint, in overlay: NotabilityOverlayView, loop: Bool = false) {
        let time = CACurrentMediaTime()
        for i in 0...12 {
            let angle = CGFloat(i) * .pi / 6
            let location = loop
                ? CGPoint(x: point.x + 35 * cos(angle), y: point.y + 35 * sin(angle))
                : CGPoint(x: point.x, y: point.y + CGFloat(i - 6) * 3)
            let sample = PencilSamplePoint(location: location, timestamp: time + Double(i) * 0.012,
                normalizedForce: 0.5, rawForce: 1, maximumPossibleForce: 2,
                altitudeAngle: .pi / 2, azimuthAngle: 0, azimuthUnitVector: .zero, rollAngle: 0, isPredicted: false)
            let phase: PencilStrokePhase = i == 0 ? .began : (i == 12 ? .ended : .moved)
            overlay.handlePencilEvent(PencilCaptureEvent(phase: phase, coalescedSamples: [sample],
                                                         predictedSamples: [], primarySample: sample))
        }
    }

    func testRevealingStepsAndScrollingKeepsLeftInkAndMovesRightInk() async throws {
        let fixture = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0} .slide{display:none} .slide.is-active{display:flex}
        .left,.right{width:50vw;height:75vh} .right{overflow:auto}</style></head>
        <body><main><section class="slide is-active" data-slide="0"><div class="left">Figure</div>
        <div class="right" data-ink-scroll-region><div id="steps">Proof</div></div></section></main>
        <script>window.__DECK__={go:function(){},revealAll:function(){document.getElementById('steps').style.height='1650px'}}</script>
        </body></html>
        """
        try await run(Data(fixture.utf8), page: 0, selector: ".right", width: 1300, height: 888)
        let options = [("INKBRIDGE_LOCAL_SIMILAR", 11, ".reveal-zone", 1300, 888),
                       ("INKBRIDGE_LOCAL_PARALLEL", 24, ".reveal-scroll-area", 1280, 618)]
        for (key, page, selector, width, height) in options {
            guard let path = ProcessInfo.processInfo.environment[key] else { continue }
            try await run(Data(contentsOf: URL(fileURLWithPath: path)), page: page, selector: selector,
                          width: CGFloat(width), height: CGFloat(height))
        }
    }

    private func run(_ data: Data, page: Int, selector: String, width: CGFloat, height: CGFloat) async throws {
        let root = temporaryRoot(self)
        let store = CoursewareStore(rootURL: root.url)
        let outcome = try await store.importData(data, filename: "lesson.html")
        guard case .htmlCourseware(let item) = outcome else { return XCTFail("Not a course") }
        let name = UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        let prefs = InkBridgePreferencesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        let workspace = HTMLCoursewareWorkspaceController(item: item, store: store, prefs: prefs, toolbox: Toolbox(defaults: nil))
        let host = HTMLCoursewareViewController(controller: workspace)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        parent.addChild(host)
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        host.view.layoutIfNeeded()
        defer { window.isHidden = true }
        let web = try XCTUnwrap(find(WKWebView.self, in: host.view))
        let overlay = try XCTUnwrap(find(NotabilityOverlayView.self, in: host.view))
        let canvas = try XCTUnwrap(find(UnifiedInkCanvasView.self, in: host.view))
        try await waitUntil { web.url != nil && !web.isLoading }
        _ = try await web.evaluateJavaScript("(() => {const api = window.DeckAPI || window.__DECK__; (api.goTo || api.go)(\(page)); window.__inkBridgeForceSync('scroll')})()")
        try await waitUntil { workspace.currentSceneKey == "slide:\(page)" && !overlay.scrollLayout.regions.isEmpty }
        try await Task.sleep(for: .milliseconds(320))
        let current = try await web.evaluateJavaScript("(() => { const e=document.querySelector('.slide.is-active \(selector)'),r=e.getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2] })()")
        let center = try XCTUnwrap(current as? [Double])
        let right = CGPoint(x: center[0], y: center[1])
        let left = CGPoint(x: width * 0.24, y: height * 0.48)
        let before = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerRect.contains(right) })
        draw(at: left.applying(overlay.anchorTransform.contentToScreen), in: overlay)
        draw(at: right.applying(overlay.anchorTransform.contentToScreen), in: overlay)
        let old = overlay.contentDrawing.strokes
        guard old.count == 2 else { return XCTFail("Expected two strokes, got \(old.count)") }
        XCTAssertNotNil(canvas.scrollLayout.clip(for: old[1]))
        if page == 0 {
            let t = overlay.anchorTransform.contentToScreen
            XCTAssertTrue(overlay.selectShapeForEditing(at: left.applying(t)))
            let controls = overlay.shapeControls
            let shape = try XCTUnwrap(controls.selection?.shape)
            let handle = try XCTUnwrap(ShapeGeometry.handles(of: shape).last)
            let start = handle.point.applying(t)
            let end = CGPoint(x: start.x + 65, y: start.y + 32)
            controls.begin(at: start)
            controls.move(to: end)
            _ = try await web.evaluateJavaScript("window.__inkBridgeForceSync('ready')")
            try await Task.sleep(for: .milliseconds(160))
            XCTAssertNotNil(controls.preview, "A same-slide resync must not discard a control point drag")
            controls.move(to: end, finishing: true)
            let edited = try XCTUnwrap(overlay.contentDrawing.strokes.first).renderBounds
            XCTAssertGreaterThan(edited.width, old[0].renderBounds.width + 35)
            host.performUndo()
            XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)
            XCTAssertEqual(overlay.contentDrawing.strokes.first?.renderBounds, old[0].renderBounds)
            host.performRedo()
            XCTAssertEqual(overlay.contentDrawing.strokes.first?.renderBounds, edited)
            host.performUndo()
            // A single turn may consume multiple undo entries before SwiftUI draws another frame.
            workspace.radialPalettePoint = left
            var dial = IBHistoryDial(at: CGPoint(x: 78, y: 0))
            func step(_ direction: IBHistoryDirection) -> Bool {
                if direction == .undo {
                    guard workspace.canUndo else { return false }
                    workspace.undo()
                } else {
                    guard workspace.canRedo else { return false }
                    workspace.redo()
                }
                return true
            }
            dial.move(to: CGPoint(x: 78 * cos(CGFloat.pi / 6), y: -39), perform: step)
            XCTAssertEqual(dial.position, -2)
            XCTAssertTrue(overlay.contentDrawing.strokes.isEmpty)
            XCTAssertFalse(workspace.canUndo)
            dial.move(to: CGPoint(x: 78, y: 0), perform: step)
            XCTAssertEqual(dial.position, 0)
            XCTAssertEqual(overlay.contentDrawing.strokes.count, 2)
            XCTAssertEqual(workspace.radialPalettePoint, left)
            workspace.dismissRadialPalette()
        }
        _ = try await web.evaluateJavaScript("(() => {const api=window.DeckAPI||window.__DECK__; if(api.revealAll)api.revealAll();else for(let i=0;i<api.getState().maxSteps;i++)api.nextStep()})()")
        try await Task.sleep(for: .milliseconds(680))
        // The supplied decks scroll to the last answer on reveal. Bring the original ink back into view.
        _ = try await web.evaluateJavaScript("(() => { const e=document.querySelector('.slide.is-active \(selector)'); e.scrollTo({top:0,behavior:'instant'}); window.__inkBridgeForceSync('scroll') })()")
        try await waitUntil { overlay.scrollLayout.regions.contains { $0.containerId == before.containerId && $0.scrollY == 0 } }
        workspace.selectTool(.lasso)
        let target = overlay.contentDrawing.strokes[1].renderBounds.applying(overlay.anchorTransform.contentToScreen)
        let clip = try XCTUnwrap(overlay.scrollLayout.clip(for: overlay.contentDrawing.strokes[1]))
        XCTAssertTrue(clip.contains(overlay.contentDrawing.strokes[1].renderBounds))
        draw(at: CGPoint(x: target.midX, y: target.midY), in: overlay, loop: true)
        XCTAssertEqual(overlay.selectedStrokeIndices, [1])
        _ = try await web.evaluateJavaScript("(() => { const e=document.querySelector('.slide.is-active \(selector)'); e.scrollTop=80; window.__inkBridgeForceSync('scroll') })()")
        try await waitUntil { overlay.scrollLayout.regions.contains { $0.containerId == before.containerId && $0.scrollY > 0 } }
        let after = try XCTUnwrap(overlay.scrollLayout.regions.first { $0.containerId == before.containerId })
        XCTAssertEqual(workspace.currentSceneKey, "slide:\(page)")
        let strokes = overlay.contentDrawing.strokes
        guard strokes.count == 2 else { return XCTFail("Missing ink after reveal") }
        let selected = try XCTUnwrap(workspace.lassoSelection)
        XCTAssertEqual(selected.selectedIndices, [1])
        let visibleBounds = strokes[1].renderBounds.applying(overlay.anchorTransform.contentToScreen)
        XCTAssertEqual(selected.screenBounds.midY, visibleBounds.midY, accuracy: 0.5)
        XCTAssertEqual(selected.screenBounds.midX, visibleBounds.midX, accuracy: 0.5)
        if page == 0 {
            _ = try await web.evaluateJavaScript("(() => {document.querySelector('.right').scrollTop=900;window.__inkBridgeForceSync('scroll')})()")
            try await waitUntil { overlay.scrollLayout.regions.contains { $0.containerId == before.containerId && $0.scrollY > 800 } }
            XCTAssertNil(workspace.lassoSelection, "Clipped ink must not leave a floating selection behind")
            _ = try await web.evaluateJavaScript("(() => {document.querySelector('.right').scrollTop=80;window.__inkBridgeForceSync('scroll')})()")
            try await waitUntil { overlay.scrollLayout.regions.contains { $0.containerId == before.containerId && $0.scrollY == 80 } }
        }
        let delta = after.containerRect.minY - before.containerRect.minY + before.scrollY - after.scrollY
        // PencilKit rounds renderBounds outwards. Check the actual continuous path coordinates instead.
        func firstPoint(_ stroke: PKStroke) throws -> CGPoint {
            try XCTUnwrap(stroke.path.first).location.applying(stroke.transform)
        }
        XCTAssertEqual(try firstPoint(strokes[0]), try firstPoint(old[0]))
        XCTAssertEqual(try firstPoint(strokes[1]).y, try firstPoint(old[1]).y + delta, accuracy: 0.001)
        XCTAssertTrue(overlay.anchorTransform.visibleContainerClipRect.isEmpty)
        if page > 0 {
            workspace.radialPalettePoint = left
            _ = try await web.evaluateJavaScript("(() => {const a=window.DeckAPI||window.__DECK__; (a.goTo||a.go)(0);})()")
            try await waitUntil { workspace.currentSceneKey == "slide:0" }
            XCTAssertNil(workspace.lassoSelection)
            XCTAssertNil(workspace.radialPalettePoint, "History gestures must not continue on another slide")
            XCTAssertTrue(overlay.contentDrawing.strokes.isEmpty)
            _ = try await web.evaluateJavaScript("(() => {const a=window.DeckAPI||window.__DECK__; (a.goTo||a.go)(\(page));})()")
            try await waitUntil { workspace.currentSceneKey == "slide:\(page)" && overlay.contentDrawing.strokes.count == 2 }
            XCTAssertEqual(try firstPoint(XCTUnwrap(overlay.contentDrawing.strokes.first)).x, try firstPoint(old[0]).x, accuracy: 0.01)
        }
        host.handleDocumentClosed()
        let layer = store.loadSceneLayer(itemID: item.id, sceneKey: workspace.currentSceneKey)
        let reloaded = try PKDrawing(data: layer.drawingData)
        XCTAssertEqual(reloaded.strokes.count, 2)
        let layout = CoursewareScrollLayout(regions: [after], drawing: reloaded, stored: layer.scrollAnchors)
        let reprojected = layout.projected(reloaded)
        XCTAssertEqual(try firstPoint(XCTUnwrap(reprojected.strokes.last)).y, try firstPoint(strokes[1]).y, accuracy: 0.01)
        XCTAssertEqual(layer.scrollAnchors["1"]?.containerId, before.containerId)
        print("WK pane \(selector), page \(page + 1), \(width)x\(height), offset \(delta), 2 strokes")
    }
}
