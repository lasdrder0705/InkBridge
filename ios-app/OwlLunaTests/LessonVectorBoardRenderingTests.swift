import InkBridgeKit
import SwiftUI
import UIKit
import XCTest
@testable import OwlLuna

@MainActor
final class LessonVectorBoardRenderingTests: XCTestCase {
    func testHistoryAndQuestionWrapBeforeAndAfterCoordinatesInsteadOfInside() {
        let line = "📐若点（0，-8）在椭圆上，经过(-3,4)作直线。"
        let parts = LessonMathTextFormatter.tokenizeLine(line, wrapProse: true).compactMap { segment in
            if case .text(let part) = segment { return part }
            return nil
        }
        XCTAssertEqual(parts.map(\.text), ["📐若点", "（0，-8）", "在椭圆上，", "经过", "(-3,4)", "作直线。"])
        XCTAssertEqual(parts.map(\.utf16Start), parts.map { (line as NSString).range(of: $0.text).location })
        let followed = LessonMathTextFormatter.tokenizeLine("坐标为（0，-8），求方程。", wrapProse: true)
        XCTAssertEqual(followed.count, 3)
        XCTAssertEqual(LessonMathTextFormatter.tokenizeLine(line).count, 1)
    }

    func testFollowUpRejectsPreviousFourthLineAndItsTokenAndMilestoneActions() {
        let action = LessonSyncBeatAction(
            op: .writeFormulaTokens, zone: .zoneDerivation, contentTokens: ["S=", "b²", "·tan(θ/2)"]
        )
        let step = LessonStep(say: "再求面积", line: "S=b²·tan(θ/2)", syncActions: [action])
        let plan = LessonPlan(steps: (1...3).map { LessonStep(say: "第\($0)步") } + [step])
        var snapshot = LessonPresentationSnapshot(
            lessonID: plan.lessonID, sceneRevision: 10,
            revealedLines: [.init(stepID: "old", stepIndex: 3, fullTextLength: 6, visibleText: "旧题周长", revealFraction: 1)],
            activeSyncVisuals: [
                .init(id: "old-tokens", beatID: 4, stepIndex: 3, op: .writeFormulaTokens, zone: .zoneDerivation,
                      tokens: ["旧题周长"], revealedTokenCount: 1),
                .init(id: "old-milestone", beatID: 4, stepIndex: 3, op: .commitMilestone, zone: .zoneDerivation,
                      contentText: "旧题结论")
            ]
        )
        func rows() -> [LessonDerivationRow] {
            LessonDerivationRow.rows(in: plan, currentStepIndex: 3, snapshot: snapshot)
        }
        XCTAssertTrue(rows().isEmpty)
        let line = LessonRevealedBoardLine(
            stepID: step.stepID, stepIndex: 3, fullTextLength: step.line.count, visibleText: "S=", revealFraction: 0.15
        )
        snapshot.revealedLines.insert(line, at: 0)
        XCTAssertEqual(rows().map(\.text), ["S="])
        XCTAssertEqual(rows().first?.isMilestone, false)
        snapshot.revealedLines.removeAll()
        snapshot.activeSyncVisuals.insert(.init(
            id: action.id, beatID: 4, stepIndex: 3, op: .writeFormulaTokens, zone: .zoneDerivation,
            tokens: action.contentTokens, revealedTokenCount: 2
        ), at: 0)
        XCTAssertEqual(rows().map(\.text), ["S=b²"])
        XCTAssertEqual(rows().first?.id, step.stepID)
        snapshot.revealedLines = [line]
        snapshot.activeSyncVisuals[0].revealedTokenCount = 3
        XCTAssertEqual(rows().map(\.text), [step.line])
        XCTAssertEqual(rows().first?.id, step.stepID)
    }

    func testHistoryKeepsWholeFractionsInsteadOfTruncatedPhotoTitles() {
        XCTAssertEqual(LessonMathTextFormatter.formatPlainMath(#"\(\sqrt{14}−\sqrt{2}，90^{\circ}\)"#), "√14−√2，90°")
        let area = LessonMathTextFormatter.tokenizeLine(#"S=b^2\cdot\tan\left(\frac{\theta}{2}\right)"#)
        XCTAssertEqual(area.map { part in
            switch part {
            case .text(let t): return t.text
            case .fraction(let n, let d): return "\(n.text)/\(d.text)"
            }
        }, ["S=b²·tan(", "θ/2", ")"])
        let source = #"已知椭圆 \frac{x^2}{25} + \frac{y^2}{9} = 1，求焦点三角形面积。"#
        let preview = LessonHistoryPreview(title: String(source.prefix(24)), summary: source, source: .photoAttachment)
        XCTAssertEqual(preview.title, "拍题讲解")
        let denominators = LessonMathTextFormatter.tokenizeLine(preview.summary).compactMap { part -> String? in
            if case .fraction(_, let bottom) = part { return bottom.text }
            return nil
        }
        XCTAssertEqual(denominators, ["25", "9"])
        let long = LessonHistoryPreview(
            title: #"面积 \frac{1}{2}"#, summary: String(repeating: "甲", count: 66) + #"\frac{25}{16}。"#,
            source: .photoAttachment
        )
        XCTAssertEqual(long.summary, String(repeating: "甲", count: 66) + "…")
        XCTAssertTrue(LessonMathTextFormatter.tokenizeLine(long.title).contains {
            if case .fraction = $0 { return true }
            return false
        })
    }

    func testWholeRingHighlightFollowsNamedEllipseEvenWhenCachedPointsDiffer() {
        let first = LessonObject(objectID: "first", origin: .problem, kind: .ring,
                                 geometry: .init(points: [.init(x: 140, y: 120)], rx: 90, ry: 50),
                                 visibleFraction: 1, status: .completed)
        var second = first
        second.objectID = "second"
        second.geometry = .init(points: [.init(x: 370, y: 380)], rx: 125, ry: 80)
        let path = LessonVectorBoardGeometry.polylines(for: first).first ?? []
        var visual = LessonActiveSyncVisual(
            id: "trace", beatID: 4, stepIndex: 3, op: .highlighterStroke, zone: .zoneVisual, ephemeral: true,
            points: path.map { LessonPoint(x: $0.x, y: $0.y) }, targetText: "#second"
        )
        let expected = LessonRect(x: 245, y: 300, width: 250, height: 160)
        XCTAssertEqual(LessonVectorBoardGeometry.targetEllipse(visual, in: [first, second]), expected)
        XCTAssertNil(LessonVectorBoardGeometry.targetEllipse(visual, in: [first]))
        visual.points.removeLast()
        XCTAssertNil(LessonVectorBoardGeometry.targetEllipse(visual, in: [first, second]), "局部弧线仍按实际点集描画")
    }

    func testEllipseMeasurementsUseTrueEndpointsAndCoordinateTextClearsTheCurve() throws {
        let o = CGPoint(x: 327, y: 420), a = CGPoint(x: 536, y: 420), f = CGPoint(x: 452, y: 420)
        let major = try XCTUnwrap(LessonAxisMeasurement(target: "a", points: [.zero, o, a]))
        let focal = try XCTUnwrap(LessonAxisMeasurement(target: "c", points: [.zero, o, f]))
        XCTAssertEqual(major.start.x, o.x)
        XCTAssertEqual(major.end.x, a.x)
        XCTAssertEqual(focal.start.x, o.x)
        XCTAssertEqual(focal.end.x, f.x)
        XCTAssertLessThan(major.end.y, a.y)
        XCTAssertGreaterThan(focal.end.y, f.y)
        XCTAssertNil(LessonAxisMeasurement(target: "b", points: [.zero, o, a]))
        XCTAssertNil(LessonAxisMeasurement(target: "a", points: [o]))

        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
            visibleObjects: [
                .init(objectID: "curve", origin: .problem, kind: .ring,
                      geometry: .init(points: [.init(x: 327, y: 420)], rx: 209, ry: 143), visibleFraction: 1, status: .completed),
                .init(objectID: "y", origin: .problem, kind: .line,
                      geometry: .init(points: [.init(x: 327, y: 137), .init(x: 327, y: 712)]), visibleFraction: 1, status: .completed),
                .init(objectID: "coord", origin: .problem, kind: .text,
                      geometry: .init(points: [.init(x: 346, y: 564)], text: "(0,-8)"), visibleFraction: 1, status: .completed)
            ]
        )
        let surface = LessonVectorBoardGeometry.arrangingCoordinates(in: snapshot)
        XCTAssertEqual(snapshot.visibleObjects.count, 3)
        XCTAssertEqual(surface.visibleObjects.count, 2)
        let label = try XCTUnwrap(surface.activeSyncVisuals.first)
        XCTAssertEqual(label.contentText, "(0,-8)")
        let p = try XCTUnwrap(label.points.first)
        let frames = LessonVectorBadgeLayoutCache().resolve([
            .init(id: "a", size: .init(width: 55, height: 27), points: [.zero, o, a], isArea: false, measurement: major),
            .init(id: "c", size: .init(width: 55, height: 27), points: [.zero, o, f], isArea: false, measurement: focal),
            .init(id: label.id, size: .init(width: 62, height: 26), points: [.init(x: p.x, y: p.y)], isArea: false)
        ], snapshot: surface, canvasSize: .init(width: 688, height: 824), scale: 1, origin: .zero)
        let majorBox = try XCTUnwrap(frames["a"])
        let focalBox = try XCTUnwrap(frames["c"])
        XCTAssertLessThan(majorBox.box.maxY, major.start.y)
        XCTAssertGreaterThan(focalBox.box.minY, focal.start.y)
        XCTAssertNil(majorBox.leaderEnd, "半长轴不能再用单个引线指向焦点")
        let box = try XCTUnwrap(frames[label.id]?.box)
        let contour = try XCTUnwrap(LessonVectorBoardGeometry.polylines(for: surface.visibleObjects[0]).first)
        XCTAssertFalse(contour.contains(where: box.contains))
        XCTAssertFalse(box.contains(CGPoint(x: o.x, y: box.midY)))
    }

    func testCrowdedAreaAngleAndLengthBadgesFitWithoutOverlapping() throws {
        let origin = LessonPoint(x: 190, y: 140)
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
            visibleObjects: [
                .init(objectID: "ring", origin: .problem, kind: .ring,
                      geometry: .init(points: [origin], rx: 145, ry: 102), visibleFraction: 1, status: .completed),
                .init(objectID: "axis", origin: .problem, kind: .line,
                      geometry: .init(points: [.init(x: 0, y: 140), .init(x: 380, y: 140)]),
                      visibleFraction: 1, status: .completed)
            ]
        )
        let canvas = CGSize(width: 380, height: 280)
        var placement = LessonVectorBadgePlacement(snapshot: snapshot, canvasSize: canvas, scale: 1, origin: .zero)
        var boxes = [CGRect]()
        for name in ["S=b²·tan(θ/2)", "x+2√2", "√14−√2", "S=πab", "90°", "m"] {
            let content = LessonMathRichLineView(text: name, fontSize: 15.5)
                .fixedSize().padding(.horizontal, 4).padding(.vertical, 2)
            let size = try XCTUnwrap(ImageRenderer(content: content).uiImage?.size)
            if name.contains("/") { XCTAssertGreaterThan(size.height, 28, "角度分式应上下显示") }
            let box = placement.place(size: size, by: CGPoint(x: 190, y: 140))
            XCTAssertTrue(CGRect(origin: .zero, size: canvas).insetBy(dx: 7, dy: 7).contains(box), name)
            XCTAssertFalse(boxes.contains(where: box.intersects), name)
            boxes.append(box)
        }
    }

    func testAreaAndRootLabelsClearRealEdgesAndLeadBackToTheirTargets() throws {
        let layout = LessonVectorBadgeLayoutCache()
        let size = CGSize(width: 688, height: 824)
        func line(_ a: CGPoint, _ b: CGPoint) -> LessonObject {
            .init(objectID: UUID().uuidString, origin: .problem, kind: .line,
                  geometry: .init(points: [a, b].map { LessonPoint(x: $0.x, y: $0.y) }),
                  visibleFraction: 1, status: .completed)
        }
        func hasClearance(_ label: CGRect, from lines: [LessonObject]) -> Bool {
            let padded = label.insetBy(dx: -1, dy: -1)
            return lines.allSatisfy { line in
                let a = line.geometry.points[0], b = line.geometry.points[1]
                return (0...100).allSatisfy { i in
                    let p = a + (b - a) * (Double(i) / 100)
                    return !padded.contains(CGPoint(x: p.x, y: p.y))
                }
            }
        }
        let p = CGPoint(x: 244, y: 273), f1 = CGPoint(x: 224, y: 412), f2 = CGPoint(x: 464, y: 412)
        let center = CGPoint(x: 310, y: 365)
        let axes = [line(.init(x: 344, y: 116), .init(x: 344, y: 706)),
                    line(.init(x: 63, y: 412), .init(x: 624, y: 412))]
        let edges = [line(p, f1), line(p, f2)] + axes
        var snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
            visibleObjects: edges + [
                .init(objectID: "oval", origin: .problem, kind: .ring,
                      geometry: .init(points: [.init(x: 344, y: 412)], rx: 200, ry: 160),
                      visibleFraction: 1, status: .completed)
            ]
        )
        let area = layout.resolve([
            .init(id: "m", size: .init(width: 26, height: 26), points: [.init(x: 214, y: 340), p, f1], isArea: false),
            .init(id: "n", size: .init(width: 22, height: 26), points: [.init(x: 364, y: 325), p, f2], isArea: false),
            .init(id: "S", size: .init(width: 128, height: 44), points: [center], isArea: true)
        ], snapshot: snapshot, canvasSize: size, scale: 1, origin: .zero)
        let formula = try XCTUnwrap(area["S"])
        XCTAssertTrue(hasClearance(formula.box, from: edges))
        XCTAssertEqual(formula.anchor, center)
        XCTAssertNotNil(formula.leaderEnd)
        for letter in ["m", "n"] {
            let side = try XCTUnwrap(area[letter])
            XCTAssertLessThan(hypot(side.box.midX - side.anchor.x, side.box.midY - side.anchor.y), 31)
        }

        let a = CGPoint(x: 374, y: 514), c = CGPoint(x: 502, y: 261), b = CGPoint(x: 628, y: 514)
        let r = CGPoint(x: 459, y: 426), q = CGPoint(x: 562, y: 322)
        let triangle = [line(a, c), line(b, c), line(a, b), line(c, r), line(c, q), line(a, q), line(r, b), line(q, b)]
        snapshot.visibleObjects = triangle
        let labels = layout.resolve([
            .init(id: "AQ", size: .init(width: 66, height: 26), points: [.init(x: 454, y: 385), a, q], isArea: false),
            .init(id: "AP", size: .init(width: 78, height: 26), points: [.init(x: 402, y: 456), a, r], isArea: false),
            .init(id: "90°", size: .init(width: 42, height: 26), points: [.init(x: 493, y: 311), c], isArea: false)
        ], snapshot: snapshot, canvasSize: size, scale: 1, origin: .zero)
        for (id, label) in labels { XCTAssertTrue(hasClearance(label.box, from: triangle), id) }
        let ap = try XCTUnwrap(labels["AP"])
        XCTAssertNotNil(ap.leaderEnd)
        XCTAssertEqual((ap.anchor.x - a.x) / (r.x - a.x), (ap.anchor.y - a.y) / (r.y - a.y), accuracy: 0.001)
        let angle = try XCTUnwrap(labels["90°"])
        XCTAssertEqual(angle.anchor, c)
        XCTAssertLessThan(hypot(angle.box.midX - c.x, angle.box.midY - c.y), 48)
    }

    func testProblemGeometryUsesPlaybackFractionEvenWithCompletedEndpoints() throws {
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("F1"), "F₁")
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("F_2"), "F₂")
        XCTAssertEqual(LessonVectorBoardGeometry.vertexTitle("AB"), "AB")
        let start = LessonPoint(x: 100, y: 100)
        let end = LessonPoint(x: 300, y: 100)
        var stroke = LessonObject(
            objectID: "chord", origin: .problem, kind: .line,
            geometry: .init(points: [start, end], currentEnd: end), visibleFraction: 0.25, status: .completed
        )
        for kind in [LessonOpKind.line, .arrow] {
            stroke.kind = kind
            XCTAssertEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 150, y: 100))
        }
        stroke.kind = .ring
        stroke.geometry = .init(points: [start], rx: 60, ry: 30)
        let arc = try XCTUnwrap(LessonVectorBoardGeometry.polylines(for: stroke).first)
        XCTAssertEqual(arc.last?.x ?? 0, 160, accuracy: 0.001)
        XCTAssertEqual(arc.last?.y ?? 0, 100, accuracy: 0.001)
        stroke.kind = .circle
        stroke.geometry = .init(points: [start], radius: 60)
        stroke.visibleFraction = 0.5
        let circle = try XCTUnwrap(LessonVectorBoardGeometry.polylines(for: stroke).first)
        XCTAssertEqual(circle.last?.x ?? 0, 100, accuracy: 0.001)
        XCTAssertEqual(circle.last?.y ?? 0, 160, accuracy: 0.001)
        stroke.kind = .poly
        stroke.geometry = .init(points: [start, end, .init(x: 300, y: 300)])
        XCTAssertNotEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 100, y: 100))
        stroke.visibleFraction = 1
        XCTAssertEqual(LessonVectorBoardGeometry.polylines(for: stroke).first?.last, CGPoint(x: 100, y: 100))
        stroke.visibleFraction = 0
        XCTAssertTrue(LessonVectorBoardGeometry.polylines(for: stroke).isEmpty)
    }

    func testUnevenPathRevealsByDistanceAndLabelsAvoidPointsAndEdges() throws {
        let path = [LessonPoint(x: 0, y: 0), LessonPoint(x: 60, y: 0), LessonPoint(x: 60, y: 180)]
        let half = LessonVectorBoardGeometry.highlightedPoints(path, progress: 0.5)
        XCTAssertEqual(half, [.zero, CGPoint(x: 60, y: 0), CGPoint(x: 60, y: 60)])
        let vertex = LessonPoint(x: 200, y: 110)
        let label = LessonRect(x: 184, y: 80, width: 32, height: 22)
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 0, photoLayout: .vectorBoard,
            visibleObjects: [.init(objectID: "base", origin: .problem, kind: .line,
                                   geometry: .init(points: [.init(x: 0, y: 110), .init(x: 400, y: 110)]),
                                   visibleFraction: 1, status: .completed)],
            visibleVertexLabels: [.init(name: "O", vertex: vertex, labelCenter: .init(x: 200, y: 91), box: label)]
        )
        let area = CGSize(width: 400, height: 240)
        var layout = LessonVectorBadgePlacement(snapshot: snapshot, canvasSize: area, scale: 1, origin: .zero)
        let first = layout.place(size: CGSize(width: 32, height: 30), by: CGPoint(x: 200, y: 110))
        let second = layout.place(size: CGSize(width: 42, height: 18), by: CGPoint(x: 200, y: 110))
        let corner = layout.place(size: CGSize(width: 56, height: 20), by: CGPoint(x: 399, y: 238))
        XCTAssertFalse(first.intersects(second))
        XCTAssertFalse(first.intersects(CGRect(x: 184, y: 80, width: 32, height: 22)))
        XCTAssertGreaterThan(first.minY, 110)
        XCTAssertTrue(CGRect(origin: .zero, size: area).insetBy(dx: 7, dy: 7).contains(corner))
    }

    func testProjectionKeepsTheSameViewAndStrokesWithoutFillingOrShowingAPhoto() throws {
        let size = CGSize(width: 640, height: 500)
        let triangle = [LessonPoint(x: 100, y: 100), .init(x: 450, y: 100), .init(x: 275, y: 400)]
        var snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 0, sourceImageAsReference: true, photoLayout: .vectorBoard,
            visibleObjects: [.init(objectID: "triangle", origin: .problem, kind: .poly,
                                   geometry: .init(points: triangle), visibleFraction: 0, status: .completed)]
        )
        let initial = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: .board550)
        XCTAssertNil(initial.imageFrame)
        XCTAssertFalse(initial.separate)
        snapshot.visibleObjects[0].visibleFraction = 1
        snapshot.activeSyncVisuals = [
            .init(id: "outline", beatID: 1, stepIndex: 0, op: .highlighterStroke, zone: .zoneVisual,
                  colorRole: .strategy, points: triangle + [triangle[0]]),
            .init(id: "point", beatID: 1, stepIndex: 0, op: .pointerTap, zone: .zoneVisual,
                  points: [.init(x: 3, y: 2)]),
            .init(id: "length", beatID: 1, stepIndex: 0, op: .badgeTag, zone: .zoneVisual,
                  points: [.init(x: 275, y: 100)], contentText: "1/2")
        ]
        let frame = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: .board550)
        XCTAssertEqual(initial.boardFrame, frame.boardFrame)
        let stale = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let content = LessonProjectedDiagram(snapshot: snapshot, backdrop: stale, imageRect: .board550)
            .frame(width: size.width, height: size.height).background(Color.white)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        let bitmap = try XCTUnwrap(renderer.cgImage)
        let scale = frame.boardFrame.width / 550
        func color(_ x: CGFloat, _ y: CGFloat) throws -> [UInt8] {
            let pixel = CGRect(x: floor(frame.boardFrame.minX + x * scale), y: floor(frame.boardFrame.minY + y * scale),
                               width: 1, height: 1)
            let sampled = try XCTUnwrap(bitmap.cropping(to: pixel))
            var rgba = [UInt8](repeating: 0, count: 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(sampled, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return rgba
        }
        let edge = try color(175, 100)
        XCTAssertGreaterThan(edge[0], edge[2], "原有蓝色边上应出现红色轨迹")
        let blank = try color(275, 250)
        XCTAssertTrue(blank.prefix(3).allSatisfy { $0 > 240 }, "闭合高亮不能填充内部或透出旧底图")
    }
}
