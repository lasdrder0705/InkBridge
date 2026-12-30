import CoreGraphics
import XCTest
@testable import InkBridgeKit

final class PolygonCircleTests: XCTestCase {
    func testScaleneTriangleUsesActualVertexDistances() throws {
        let vertices = [CGPoint(x: 30, y: 20), CGPoint(x: 30, y: 320), CGPoint(x: 430, y: 320)]
        let incircle = try XCTUnwrap(PolygonCircleConstruction.incircle.resolve(vertices: vertices))
        XCTAssertEqual(incircle.center.x, 130, accuracy: 0.0001)
        XCTAssertEqual(incircle.center.y, 220, accuracy: 0.0001)
        XCTAssertEqual(incircle.radius, 100, accuracy: 0.0001)
        let outer = try XCTUnwrap(PolygonCircleConstruction.circumcircle.resolve(vertices: vertices.reversed()))
        XCTAssertEqual(outer.center, CGPoint(x: 230, y: 170))
        XCTAssertEqual(outer.radius, 250, accuracy: 0.0001)
        let stroke = try XCTUnwrap(StrokeSynthesizer.synthesizeConstructionCircle(
            outer, colorHex: "#1E4FB8", lineWidth: 2.2
        ).first)
        XCTAssertTrue(stroke.isSnappedShape)
        for point in stroke.points {
            XCTAssertEqual(hypot(point.location.x - 230, point.location.y - 170), 250, accuracy: 0.0001)
        }
    }

    func testRegularPolygonsAfterTranslationRotationAndScale() throws {
        for sides in 3...24 {
            let center = CGPoint(x: 20123.75, y: 19090.25)
            let vertices = StrokeSynthesizer.regularPolygonCorners(
                center: center, rx: 225.33, ry: 225.33, sides: sides, rotationRad: 1.34
            )
            let incircle = try XCTUnwrap(PolygonCircleConstruction.incircle.resolve(vertices: vertices.reversed()))
            let outer = try XCTUnwrap(PolygonCircleConstruction.circumcircle.resolve(vertices: vertices))
            XCTAssertEqual(incircle.radius, 225.33 * cos(.pi / CGFloat(sides)), accuracy: 1e-6)
            XCTAssertEqual(outer.radius, 225.33, accuracy: 1e-6)
            for circle in [incircle, outer] {
                XCTAssertEqual(circle.center.x, center.x, accuracy: 1e-6)
                XCTAssertEqual(circle.center.y, center.y, accuracy: 1e-6)
            }
        }
    }

    func testCannotInventCircleForInvalidPolygon() {
        let rect = [CGPoint.zero, CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 80), CGPoint(x: 0, y: 80)]
        XCTAssertNil(PolygonCircleConstruction.incircle.resolve(vertices: rect))
        XCTAssertNotNil(PolygonCircleConstruction.circumcircle.resolve(vertices: rect))
        var irregular = rect
        irregular[2].y += 20
        XCTAssertNil(PolygonCircleConstruction.circumcircle.resolve(vertices: irregular))
        let line = [CGPoint.zero, CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)]
        for kind: PolygonCircleConstruction in [.incircle, .circumcircle] {
            XCTAssertNil(kind.resolve(vertices: line))
            XCTAssertNil(kind.resolve(vertices: [.zero, .zero, CGPoint(x: 1, y: 2)]))
        }
    }

    func testNativeAndStreamingCircleToolAndFallback() throws {
        let parsed = try XCTUnwrap(RealtimeToolSchemaRegistry.parseAction(
            toolName: "draw_shape", arguments: ["kind": "circle", "target_figure_id": "P123", "construction": "incircle"]
        ))
        guard case .drawShape(let shape) = parsed else { return XCTFail() }
        XCTAssertEqual(shape.construction, .incircle)
        XCTAssertEqual(shape.targetFigureID, "P123")
        XCTAssertTrue(StrokeSynthesizer.synthesize(action: parsed, context: StrokeSynthesisAnchorContext(
            viewportBounds: CGRect(x: 0, y: 0, width: 1200, height: 800))).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(RealtimeCanvasAction.self, from: JSONEncoder().encode(parsed)), parsed)
        var stream = RealtimeNDJSONActionParser()
        let items = stream.feed(#"{"tool":"draw_shape","kind":"circumcircle","target_figure_id":"P123"}"# + "\n")
        guard case .drawShape(let command) = items.first?.action else { return XCTFail() }
        XCTAssertEqual(command.construction, .circumcircle)
        let fallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "在刚刚画的这个三角形里面画一个内接圆", assistantText: "好的", includeCoursewareTools: false)
        guard case .drawShape(let circle) = fallback.action else { return XCTFail() }
        XCTAssertEqual(circle.construction, .incircle)
        XCTAssertEqual(PolygonCircleConstruction.requested(in: "给它再画上外接圆和内切圆"), [.circumcircle, .incircle])
        XCTAssertEqual(PolygonCircleConstruction.requested(in: "不要画内接圆"), [])
    }

    func testExplicitViewportPreservesAIChosenLocationEvenOverInk() throws {
        let action = try XCTUnwrap(RealtimeToolSchemaRegistry.parseAction(
            toolName: "draw_shape", arguments: ["kind": "triangle", "placement": "viewport", "points": [[210, 840], [350, 840], [280, 950]]]
        ))
        XCTAssertTrue(action.requestsExactPlacement)
        let viewport = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let context = StrokeSynthesisAnchorContext(
            viewportBounds: viewport, avoidRects: [viewport],
            safeContentBounds: CGRect(x: 100, y: 70, width: 900, height: 540),
            canvasClipBounds: CGRect(x: 120, y: 0, width: 960, height: 800),
            layoutDirective: SpatialLayoutDirective(placementMode: .stickyNote, shouldCreateStickyNote: true))
        var router = RealtimeDualAITurnRouter()
        router.applyLayoutDirective(context.layoutDirective)
        guard case .drawOnMainCanvas(_, nil) = router.routeAction(action, existingNotes: [], viewportBounds: viewport)
        else { return XCTFail("精确坐标被转投便签") }
        var engine = RealtimeTurnLayoutCoordinator()
        let result = engine.synthesizeNext(action: action, baseContext: context, sceneKey: "paper")
        let bounds = try XCTUnwrap(result.first?.boundingRect)
        XCTAssertEqual(bounds.minX, 252, accuracy: 0.001)
        XCTAssertEqual(bounds.maxX, 420, accuracy: 0.001)
        XCTAssertEqual(bounds.minY, 672, accuracy: 0.001)
        XCTAssertEqual(bounds.maxY, 760, accuracy: 0.001)
    }

    func testViewportClipsProjectedRectsBeforeNormalizing() {
        let vp = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let huge = CGRect(x: -1200, y: -30, width: 1800, height: 880)
        XCTAssertEqual(RealtimeNormRect.from(rect: huge, in: vp), RealtimeNormRect(x: 0, y: 0, width: 0.5, height: 1))
        XCTAssertEqual(RealtimeNormPoint(x: 1, y: 500).toPoint(in: vp).x, 1.2, accuracy: 1e-6)
        XCTAssertEqual(RealtimeNormPoint(x: 1002, y: 500).toPoint(in: vp).x, 1200, accuracy: 1e-6)
    }
}
