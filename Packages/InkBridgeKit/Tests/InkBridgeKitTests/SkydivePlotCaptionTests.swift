import CoreGraphics
import XCTest
@testable import InkBridgeKit

final class SkydivePlotCaptionTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 1376, height: 1032)
    private let conics: [PlotConicSpec] = [
        .init(kind: .ellipse, a: 3, b: 2), .init(kind: .hyperbola, a: 1.5, b: 1.2),
        .init(kind: .parabola, orientation: "up", p: 1.5)
    ]

    func testUseActualConicParametersAndCenterIndependently() throws {
        let equations = [#"\frac{x^2}{9}+\frac{y^2}{4}=1"#, #"\frac{x^2}{2.25}-\frac{y^2}{1.44}=1"#, "x^2=3y"]
        for (i, conic) in conics.enumerated() {
            let plot = CGRect(x: 57 + 427 * i, y: 230, width: 390, height: 270)
            let cmd = DrawAxesPlotCommand(bounds: .from(rect: plot, in: viewport), conics: [conic])
            let info = RealtimePlotDescription(command: cmd)
            XCTAssertEqual(info.equation, equations[i])
            let ink = StrokeSynthesizer.synthesizePlotCaption(.init(text: equations[i]), plot: plot, clip: viewport)
            let box = ink.reduce(CGRect.null) { $0.union($1.boundingRect) }
            XCTAssertEqual(box.midX, plot.midX, accuracy: 0.1)
            XCTAssertGreaterThan(box.minY, plot.maxY)
            XCTAssertLessThan(box.maxX, plot.maxX)
            XCTAssertGreaterThan(box.minX, plot.minX)
            if i != 2 { XCTAssertGreaterThan(box.height, 26) }
            let label = StrokeSynthesizer.synthesizePlotCaption(.init(text: info.name), plot: plot, clip: viewport, above: true)
            XCTAssertLessThan(label.reduce(CGRect.null) { $0.union($1.boundingRect) }.maxY, plot.minY)
            XCTAssertTrue(StrokeSynthesizer.synthesizePlotCaption(.init(text: equations[i]), plot: plot, clip: plot).isEmpty)
        }
    }

    func testDecimalSlashDenominatorsAreNotSplitOff() {
        for text in ["x² / 2.25 - y² / 1.44 = 1", "x^2/2.25-y^2/1.44=1", "x²／2.25−y²／1.44=1"] {
            let nodes = MathInkParser.parse(text)
            let denominators = nodes.compactMap { node -> String? in
                guard case .fraction(_, let denominator) = node else { return nil }
                return String(denominator.compactMap { if case .glyph(let c) = $0 { return c }; return nil })
            }
            XCTAssertEqual(denominators, ["2.25", "1.44"], text)
        }
    }

    func testExactPlacementSkipsStickyNoteAndParagraphCursor() throws {
        let ctx = StrokeSynthesisAnchorContext(viewportBounds: viewport)
        var coordinator = RealtimeTurnLayoutCoordinator()
        var router = RealtimeDualAITurnRouter()
        router.applyLayoutDirective(SpatialLayoutDirective(placementMode: .stickyNote))
        var centers: [CGFloat] = []
        for x in [140, 450, 760] {
            let action = try XCTUnwrap(RealtimeToolSchemaRegistry.parseAction(toolName: "write_ink", arguments: [
                "text": "x² / 9 + y² / 4 = 1", "anchor": [x, 520], "placement": "viewport"
            ]))
            guard case .drawOnMainCanvas(let requested, nil) = router.routeAction(
                action, existingNotes: [], viewportBounds: viewport) else { return XCTFail("独立坐标被重定向") }
            let ink = coordinator.synthesizeNext(action: requested, baseContext: ctx, sceneKey: "board")
            let box = ink.reduce(CGRect.null) { $0.union($1.boundingRect) }
            XCTAssertEqual(box.minX, CGFloat(x) * 1.376, accuracy: 10)
            XCTAssertEqual(box.minY, 520 * 1.032, accuracy: 10)
            centers.append(box.midX)
        }
        XCTAssertEqual(centers[2] - centers[0], 620 * 1.376, accuracy: 2)
        let action = try XCTUnwrap(RealtimeToolSchemaRegistry.parseAction(toolName: "write_ink",
                arguments: ["text": "x²=3y", "target_plot_id": "G123"]))
        guard case .writeInk(let cmd) = action else { return XCTFail() }
        XCTAssertEqual(cmd.targetPlotID, "G123")
        XCTAssertTrue(action.requestsExactPlacement)
        XCTAssertTrue(StrokeSynthesizer.synthesize(action: action, context: ctx).isEmpty)
        let decoded = try JSONDecoder().decode(WriteInkCommand.self, from: JSONEncoder().encode(cmd))
        XCTAssertEqual(decoded.targetPlotID, "G123")
    }

    func testFallbackOnlyForRequestedPlotEquationsAndNoSingleColumn() {
        let fallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "请给每个图像下面分别写这个解析式", assistantText: "我来写", includeCoursewareTools: false)
        guard case .writeInk(let cmd) = fallback.action else { return XCTFail() }
        XCTAssertEqual(cmd.targetPlotID, "all")
        XCTAssertFalse(PlotCaptionIntent("下面我们来讲一下分式").canFillFromPlots)
        XCTAssertFalse(PlotCaptionIntent("每个图像下面不要写解析式").canFillFromPlots)
        XCTAssertFalse(PlotCaptionIntent("把图像和解析式全部擦掉").protectDrawing)
        XCTAssertTrue(PlotCaptionIntent("分数一定是要上下表示的").protectDrawing)
    }
}
