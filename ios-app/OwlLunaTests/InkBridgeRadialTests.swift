import SwiftUI
import PencilKit
import InkBridgeKit
import XCTest
@testable import OwlLuna

@MainActor
final class InkBridgeRadialTests: XCTestCase {
    private func rim(_ degrees: CGFloat, radius: CGFloat = 78) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(x: radius * cos(angle), y: radius * sin(angle))
    }

    func testRadialWidthIsSavedWithoutSwitchingToolsOrModifyingOtherAttributes() throws {
        let suite = "InkBridgeRadial-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let toolbox = Toolbox(defaults: defaults)
        toolbox.takePen()
        var expected = try XCTUnwrap(toolbox.pen)
        toolbox.setWritingWidth(6.3)
        expected.width = 6.3
        XCTAssertEqual(toolbox.pen, expected)
        toolbox.switchEraser()
        let eraser = toolbox.eraser
        toolbox.setWritingWidth(12.5)
        XCTAssertEqual(toolbox.choice, .eraser)
        XCTAssertEqual(toolbox.eraser, eraser)
        toolbox.switchEraser()
        expected.width = 12.5
        XCTAssertEqual(toolbox.pen, expected)
        XCTAssertEqual(Toolbox(defaults: defaults).pen, expected)
    }

    func testHistoryTurnsAreContinuousAndIgnoreJitterAtTheSeam() {
        var dial = IBHistoryDial(at: rim(-135))
        var steps = [IBHistoryDirection]()
        func perform(_ step: IBHistoryDirection) -> Bool { steps.append(step); return true }
        for angle in [-136, -141, -135, -134, -148, -136] as [CGFloat] {
            dial.move(to: rim(angle), perform: perform)
        }
        XCTAssertTrue(steps.isEmpty)
        for i in 1...144 {
            dial.move(to: rim(-135 - CGFloat(i) * 5), perform: perform)
        }
        XCTAssertEqual(steps, Array(repeating: .undo, count: 48))
        XCTAssertEqual(dial.position, -48)
        dial.move(to: rim(-90), perform: perform)
        XCTAssertEqual(Array(steps.suffix(3)), [.redo, .redo, .redo])
        XCTAssertEqual(dial.position, -45)
        dial.move(to: .zero, perform: perform)
        dial.move(to: rim(90), perform: perform)
        dial.move(to: rim(-60, radius: 180), perform: perform)
        dial.move(to: rim(-50), perform: perform)
        XCTAssertEqual(steps.count, 51, "Crossing the centre or leaving the wheel must not jump in history")
    }

    func testNoDebtBuildsAtEitherEndOfTheHistory() {
        var index = 2
        var dial = IBHistoryDial(at: rim(-135))
        func perform(_ direction: IBHistoryDirection) -> Bool {
            let next = index + direction.rawValue
            guard (0...2).contains(next) else { return false }
            index = next
            return true
        }
        for i in 1...12 { dial.move(to: rim(-135 - CGFloat(i) * 30), perform: perform) }
        XCTAssertEqual(index, 0)
        XCTAssertEqual(dial.position, -2)
        XCTAssertEqual(dial.limit, .undo)
        dial.move(to: rim(-120), perform: perform)
        XCTAssertEqual(index, 1)
        dial.move(to: rim(-60), perform: perform)
        XCTAssertEqual(index, 2)
        XCTAssertEqual(dial.limit, .redo)
        dial.move(to: rim(-75), perform: perform)
        XCTAssertEqual(index, 1)
        XCTAssertEqual(dial.position, -1)
    }

    private final class Actions {
        var values = [Double]()
        var otherTools = [IBEditorTool]()
        var dismissed = 0
        var edits = 7
        var undoCount = 0
        var redoCount = 0
    }

    private func find(_ target: IBRadialTarget, in view: UIView) -> IBRadialTouchView? {
        if let pad = view as? IBRadialTouchView, pad.input.target == target { return pad }
        for child in view.subviews {
            if let pad = find(target, in: child) { return pad }
        }
        return nil
    }

    private func attachWheel(_ name: String, in window: UIWindow, around width: IBRadialTouchView) {
        let midpoint = width.convert(CGPoint(x: width.bounds.midX, y: width.bounds.midY), to: window)
        let square = CGRect(x: midpoint.x - 118, y: midpoint.y - 118, width: 236, height: 236)
        let image = UIGraphicsImageRenderer(size: square.size).image { context in
            context.cgContext.translateBy(x: -square.minX, y: -square.minY)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func open(_ log: Actions) async throws -> (UIWindow, IBRadialTouchView, IBRadialTouchView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let view = SqueezeRadialPaletteView(
            anchorPoint: CGPoint(x: 16, y: 20), currentTool: .pen, currentLineWidth: 2.0, enableHaptics: false,
            onSelectTool: { log.otherTools.append($0) },
            onSelectLineWidth: { log.values.append($0) },
            canUndo: { log.edits > 0 }, canRedo: { log.edits < 7 },
            onUndo: { log.edits -= 1; log.undoCount += 1 },
            onRedo: { log.edits += 1; log.redoCount += 1 },
            onDismiss: { log.dismissed += 1 }
        )
        .frame(width: 320, height: 320)
        .background(Color.white)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let width = try XCTUnwrap(find(.width, in: host.view))
        let undo = try XCTUnwrap(find(.history, in: host.view))
        for pad in [width, undo] {
            let point = pad.convert(CGPoint(x: pad.bounds.midX, y: pad.bounds.midY), to: window)
            XCTAssertTrue(window.hitTest(point, with: nil) === pad, "The visible pad must receive direct touches")
        }
        let c = width.convert(CGPoint(x: width.bounds.midX, y: width.bounds.midY), to: window)
        let u = undo.convert(CGPoint(x: undo.bounds.midX, y: undo.bounds.midY), to: window)
        XCTAssertEqual(hypot(c.x - u.x, c.y - u.y), IBLayout.radialOrbit, accuracy: 1)
        let pen = CGPoint(x: c.x, y: c.y - IBLayout.radialOrbit)
        XCTAssertFalse(window.hitTest(pen, with: nil) is IBRadialTouchView)
        return (window, width, undo)
    }

    func testWidthDragPreviewsAndCommitsOnceEvenOutsideTheWheel() async throws {
        let log = Actions()
        let (window, width, _) = try await open(log)
        width.begin(at: .zero)
        width.move(to: CGPoint(x: -1, y: -12))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(try XCTUnwrap(find(.history, in: window)).input.enabled)
        XCTAssertTrue(log.values.isEmpty, "A width preview must not write preferences at the display refresh rate")
        width.move(to: CGPoint(x: 3, y: -220))
        width.end(at: CGPoint(x: 3, y: -220))
        XCTAssertEqual(log.values, [36.0])
        width.begin(at: .zero)
        width.end(at: CGPoint(x: 1, y: 130))
        XCTAssertEqual(log.values, [36.0, 0.3])
        width.begin(at: .zero)
        width.move(to: CGPoint(x: 0, y: 180))
        width.end(at: CGPoint(x: 0, y: 175))
        XCTAssertEqual(log.values.last, 0.4, "Reversing five points at minimum width must change the preview")
        width.begin(at: .zero)
        width.move(to: CGPoint(x: 0, y: -20))
        width.cancel()
        try await Task.sleep(for: .milliseconds(190))
        XCTAssertTrue(try XCTUnwrap(find(.history, in: window)).input.enabled)
        XCTAssertEqual(log.values.count, 3)
        XCTAssertEqual(log.dismissed, 0)
        XCTAssertTrue(log.otherTools.isEmpty)
        XCTAssertEqual(log.undoCount, 0)
    }

    func testLongHoldAndTapAreExclusiveAndTheDialSurvivesReversing() async throws {
        let log = Actions()
        let (window, width, undo) = try await open(log)
        attachWheel("Tool wheel", in: window, around: width)
        width.begin(at: .zero)
        try await Task.sleep(for: .milliseconds(240))
        attachWheel("Width", in: window, around: width)
        XCTAssertFalse(undo.input.enabled)
        width.end(at: .zero)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(log.values.isEmpty)
        XCTAssertTrue(undo.input.enabled)
        undo.begin(at: rim(-135))
        try await Task.sleep(for: .milliseconds(425))
        XCTAssertFalse(width.input.enabled)
        XCTAssertEqual(log.undoCount, 0)
        undo.move(to: rim(-195))
        XCTAssertEqual(log.edits, 3)
        try await Task.sleep(for: .milliseconds(80))
        attachWheel("History", in: window, around: width)
        XCTAssertTrue(try XCTUnwrap(find(.history, in: window)) === undo)
        undo.move(to: rim(-165))
        XCTAssertEqual(log.edits, 5)
        undo.end(at: rim(-165))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(log.undoCount, 4)
        XCTAssertEqual(log.redoCount, 2)
        XCTAssertEqual(log.dismissed, 0)
        XCTAssertTrue(log.otherTools.isEmpty)
        undo.begin(at: rim(-135))
        undo.end(at: rim(-134))
        try await Task.sleep(for: .milliseconds(395))
        XCTAssertEqual(log.undoCount, 5)
        XCTAssertEqual(log.dismissed, 1)
    }
}
