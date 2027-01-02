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

    func testSameVertexAnglesRenderDistinctColorsPointLeadersToArcsAndMatchProjection() throws {
        let size = CGSize(width: 550, height: 550)
        let b = LessonPoint(x: 340, y: 270)
        let n = LessonPoint(x: 500, y: 270)
        let d = LessonPoint(x: 470, y: 215)
        let a = LessonPoint(x: 300, y: 90)
        let lines: [LessonObject] = [
            .init(objectID: "MN", origin: .problem, kind: .line,
                  geometry: .init(points: [.init(x: 60, y: 270), n]), visibleFraction: 1, status: .completed),
            .init(objectID: "BD", origin: .problem, kind: .line,
                  geometry: .init(points: [b, d]), visibleFraction: 1, status: .completed),
            .init(objectID: "BA", origin: .problem, kind: .line,
                  geometry: .init(points: [b, a]), visibleFraction: 1, status: .completed)
        ]
        let small = LessonActiveSyncVisual(
            id: "small", beatID: 1, stepIndex: 0, op: .badgeTag, zone: .zoneVisual,
            points: [.init(x: 382, y: 256), b, d, n], targetText: "∠DBN", contentText: "x"
        )
        let large = LessonActiveSyncVisual(
            id: "large", beatID: 2, stepIndex: 0, op: .badgeTag, zone: .zoneVisual,
            points: [.init(x: 375, y: 225), b, a, n], targetText: "∠ABN", contentText: "5x"
        )
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
            visibleObjects: lines, activeSyncVisuals: [small, large]
        )

        // 1. 验证窄角引线指向该角弧而非顶点，且两角采用不同同心弧与不同色
        let marks = LessonDiagramMark.resolve([small, large])
        XCTAssertEqual(marks["small"]?.ink, .orange)
        XCTAssertEqual(marks["large"]?.ink, .teal)
        let smallArc = try XCTUnwrap(LessonVectorAngle(marks["small"], scale: 1, map: { CGPoint(x: $0.x, y: $0.y) }))
        let largeArc = try XCTUnwrap(LessonVectorAngle(marks["large"], scale: 1, map: { CGPoint(x: $0.x, y: $0.y) }))
        XCTAssertGreaterThan(largeArc.radius, smallArc.radius)
        let frames = LessonVectorBadgeLayoutCache().resolve([
            .init(id: "small", size: CGSize(width: 44, height: 26),
                  points: small.points.map { CGPoint(x: $0.x, y: $0.y) }, isArea: false, arc: smallArc),
            .init(id: "large", size: CGSize(width: 52, height: 26),
                  points: large.points.map { CGPoint(x: $0.x, y: $0.y) }, isArea: false, arc: largeArc)
        ], snapshot: snapshot, canvasSize: size, scale: 1, origin: .zero)
        let smallFrame = try XCTUnwrap(frames["small"])
        let largeFrame = try XCTUnwrap(frames["large"])
        XCTAssertFalse(smallFrame.box.intersects(largeFrame.box))
        XCTAssertEqual(
            hypot(smallFrame.anchor.x - smallArc.center.x, smallFrame.anchor.y - smallArc.center.y),
            smallArc.radius, accuracy: 0.5, "窄角标注锚点与引线必须指向角弧而非顶点"
        )
        XCTAssertEqual(
            hypot(largeFrame.anchor.x - largeArc.center.x, largeFrame.anchor.y - largeArc.center.y),
            largeArc.radius, accuracy: 0.5, "外层大角标注锚点必须指向外层角弧"
        )

        // 2. 验证 iPad 板书视图（LessonDiagramSurface）与外接投屏视图（LessonProjectedDiagram）逐像素同源一致，且两角弧呈橙/青双色
        let layout = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: nil)
        let ipadView = LessonDiagramSurface(snapshot: snapshot, backdrop: nil, layout: layout, theme: .warmIvory)
            .frame(width: size.width, height: size.height).background(Color.white)
        let projectedView = LessonProjectedDiagram(snapshot: snapshot, backdrop: nil, imageRect: nil, theme: .warmIvory)
            .frame(width: size.width, height: size.height).background(Color.white)

        func renderBytes(_ view: some View) throws -> [UInt8] {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let cg = try XCTUnwrap(renderer.cgImage)
            var data = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            try data.withUnsafeMutableBytes { buf in
                let ctx = try XCTUnwrap(CGContext(
                    data: buf.baseAddress, width: cg.width, height: cg.height,
                    bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            return data
        }

        let ipadBytes = try renderBytes(ipadView)
        let projectedBytes = try renderBytes(projectedView)
        XCTAssertEqual(ipadBytes, projectedBytes, "iPad 板书与外接投屏的矢量标角渲染应完全一致")

        let scale = layout.boardFrame.width / 550
        func sampleRGB(near boardPoint: LessonPoint) -> (r: Int, g: Int, b: Int) {
            let cx = Int(round(layout.boardFrame.minX + boardPoint.x * scale))
            let cy = Int(round(layout.boardFrame.minY + boardPoint.y * scale))
            var best = (r: 255, g: 255, b: 255)
            var lowestLuma = 255 * 3
            for dy in -2...2 {
                for dx in -2...2 {
                    let x = max(0, min(Int(size.width) - 1, cx + dx))
                    let y = max(0, min(Int(size.height) - 1, cy + dy))
                    let offset = (y * Int(size.width) + x) * 4
                    let r = Int(projectedBytes[offset]), g = Int(projectedBytes[offset + 1]), b = Int(projectedBytes[offset + 2])
                    if r + g + b < lowestLuma {
                        lowestLuma = r + g + b
                        best = (r, g, b)
                    }
                }
            }
            return best
        }

        guard case .angle(let innerMark) = marks["small"]?.shape,
              case .angle(let outerMark) = marks["large"]?.shape else {
            return XCTFail("角弧标记缺失")
        }
        let innerRGB = sampleRGB(near: innerMark.point(0.5))
        let outerRGB = sampleRGB(near: outerMark.point(0.5))
        XCTAssertGreaterThan(innerRGB.r, innerRGB.b + 40, "内层小角弧应为橙色而非默认蓝色")
        XCTAssertGreaterThan(outerRGB.g, outerRGB.r + 20, "外层大角弧应为青绿色以区分同顶点小角")
    }

    func testDriftedOrangeChainsAreHiddenInRenderedBoardAndProjectionWhileParallelArrowsRemain() throws {
        // 还原真机历史 F8911F44 在顶点 B(345,285) 处残留两条橙色折线（op10/op11）的场景
        let size = CGSize(width: 550, height: 550)
        let a = LessonPoint(x: 300, y: 70), b = LessonPoint(x: 345, y: 285), c = LessonPoint(x: 185, y: 470)
        let d = LessonPoint(x: 485, y: 200), e = LessonPoint(x: 95, y: 420)
        let m = LessonPoint(x: 35, y: 285), n = LessonPoint(x: 505, y: 285)
        let p = LessonPoint(x: 35, y: 470), q = LessonPoint(x: 505, y: 470)

        let op2 = LessonObject(
            objectID: "op2", origin: .problem, kind: .chain,
            geometry: .init(points: [.init(x: 115, y: 280), .init(x: 125, y: 285), .init(x: 115, y: 290)]),
            style: .init(colorHex: "#101727"), visibleFraction: 1, status: .completed
        )
        let op10 = LessonObject(
            objectID: "op10", origin: .problem, kind: .chain,
            geometry: .init(points: [.init(x: 335, y: 254), .init(x: 348, y: 258), .init(x: 361, y: 265), .init(x: 367, y: 276)]),
            style: .init(colorHex: "#E9652B"), visibleFraction: 1, status: .completed
        )
        let op11 = LessonObject(
            objectID: "op11", origin: .problem, kind: .chain,
            geometry: .init(points: [.init(x: 369, y: 280), .init(x: 375, y: 271), .init(x: 382, y: 265), .init(x: 391, y: 260)]),
            style: .init(colorHex: "#E9652B"), visibleFraction: 1, status: .completed
        )
        let op13 = LessonObject(
            objectID: "op13", origin: .problem, kind: .chain,
            geometry: .init(points: [.init(x: 117, y: 411), .init(x: 114, y: 419), .init(x: 117, y: 429)]),
            style: .init(colorHex: "#DF4438"), visibleFraction: 1, status: .completed
        )
        let op14 = LessonObject(
            objectID: "op14", origin: .problem, kind: .chain,
            geometry: .init(points: [.init(x: 122, y: 413), .init(x: 119, y: 420), .init(x: 122, y: 427)]),
            style: .init(colorHex: "#DF4438"), visibleFraction: 1, status: .completed
        )
        let objects: [LessonObject] = [
            .init(objectID: "MN", origin: .problem, kind: .line, geometry: .init(points: [m, n], vertexNames: ["M", "N"]), visibleFraction: 1, status: .completed),
            .init(objectID: "PQ", origin: .problem, kind: .line, geometry: .init(points: [p, q], vertexNames: ["P", "Q"]), visibleFraction: 1, status: .completed),
            .init(objectID: "AB", origin: .problem, kind: .line, geometry: .init(points: [a, b], vertexNames: ["A", "B"]), visibleFraction: 1, status: .completed),
            .init(objectID: "AC", origin: .problem, kind: .line, geometry: .init(points: [a, c], vertexNames: ["A", "C"]), visibleFraction: 1, status: .completed),
            .init(objectID: "ED", origin: .problem, kind: .line, geometry: .init(points: [e, d], vertexNames: ["E", "D"]), visibleFraction: 1, status: .completed),
            .init(objectID: "EC", origin: .problem, kind: .line, geometry: .init(points: [e, c], vertexNames: ["E", "C"]), visibleFraction: 1, status: .completed),
            op2, op10, op11, op13, op14
        ]
        let badges: [LessonActiveSyncVisual] = [
            .init(id: "dbn", beatID: 1, stepIndex: 2, op: .badgeTag, zone: .zoneVisual,
                  points: [.init(x: 384, y: 274), b, d, n], targetText: "∠DBN", contentText: "x"),
            .init(id: "abn", beatID: 2, stepIndex: 4, op: .badgeTag, zone: .zoneVisual,
                  points: [.init(x: 374, y: 244), b, a, n], targetText: "∠ABN", contentText: "5x"),
            .init(id: "bec", beatID: 3, stepIndex: 9, op: .badgeTag, zone: .zoneVisual,
                  points: [.init(x: 136, y: 420), e, b, c], targetText: "∠BEC", contentText: "46°")
        ]
        let snapshot = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 12, photoLayout: .vectorBoard,
            visibleObjects: objects, activeSyncVisuals: badges
        )

        let arranged = LessonVectorBoardGeometry.arrangingCoordinates(in: snapshot)
        let ids = Set(arranged.visibleObjects.map(\.objectID))
        XCTAssertFalse(ids.contains("op10"))
        XCTAssertFalse(ids.contains("op11"))
        XCTAssertFalse(ids.contains("op13"))
        XCTAssertFalse(ids.contains("op14"))
        XCTAssertTrue(ids.contains("op2"))

        // 验证渲染后的画板上，原 op11 外飘末端 (391, 260) 处已彻底无橙色折线残留，且 iPad 与投屏完全一致
        let layout = LessonDiagramLayout(size: size, snapshot: snapshot, imageRect: nil)
        let ipadView = GeometryReader { geo in
            let stageLayout = LessonDiagramLayout(size: geo.size, snapshot: snapshot, imageRect: nil)
            ZStack(alignment: .topLeading) {
                LessonDiagramSurface(snapshot: snapshot, backdrop: nil, layout: stageLayout, theme: .warmIvory)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color.white)
        let projectedView = LessonProjectedDiagram(snapshot: snapshot, backdrop: nil, imageRect: nil, theme: .warmIvory)
            .frame(width: size.width, height: size.height)
            .background(Color.white)

        func bitmapBytes(_ view: some View) throws -> (width: Int, height: Int, bytes: [UInt8]) {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            renderer.proposedSize = .init(size)
            let cg = try XCTUnwrap(renderer.cgImage)
            var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            try bytes.withUnsafeMutableBytes { buf in
                let ctx = try XCTUnwrap(CGContext(
                    data: buf.baseAddress, width: cg.width, height: cg.height,
                    bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            return (cg.width, cg.height, bytes)
        }

        let ipad = try bitmapBytes(ipadView)
        let projected = try bitmapBytes(projectedView)
        XCTAssertEqual(ipad.width, projected.width)
        XCTAssertEqual(ipad.height, projected.height)
        var diffPixels = 0
        var maxChannelDelta = 0
        var firstDiff = ""
        let pixelCount = min(ipad.bytes.count, projected.bytes.count) / 4
        for idx in 0..<pixelCount {
            let o = idx * 4
            let d = max(
                abs(Int(ipad.bytes[o]) - Int(projected.bytes[o])),
                abs(Int(ipad.bytes[o + 1]) - Int(projected.bytes[o + 1])),
                abs(Int(ipad.bytes[o + 2]) - Int(projected.bytes[o + 2])),
                abs(Int(ipad.bytes[o + 3]) - Int(projected.bytes[o + 3]))
            )
            if d > 2 {
                diffPixels += 1
                if firstDiff.isEmpty {
                    let x = idx % max(1, projected.width)
                    let y = idx / max(1, projected.width)
                    firstDiff = "(\(x),\(y)) ipad=\(Array(ipad.bytes[o..<(o + 4)])) proj=\(Array(projected.bytes[o..<(o + 4)]))"
                }
            }
            if d > maxChannelDelta { maxChannelDelta = d }
        }
        XCTAssertEqual(diffPixels, 0, "iPad 与投屏像素不一致（允许 ≤2 抗锯齿舍入）：diffPixels=\(diffPixels) maxDelta=\(maxChannelDelta) first=\(firstDiff)")
        XCTAssertLessThanOrEqual(maxChannelDelta, 2, "抗锯齿最大通道差不应超过 2（实际 \(maxChannelDelta)）")

        let scale = layout.boardFrame.width / 550
        let driftedX = Int(round(layout.boardFrame.minX + 391 * scale))
        let driftedY = Int(round(layout.boardFrame.minY + 260 * scale))
        let offset = (driftedY * projected.width + driftedX) * 4
        let r = Int(projected.bytes[offset]), g = Int(projected.bytes[offset + 1]), bVal = Int(projected.bytes[offset + 2])
        XCTAssertFalse(r > 200 && g < 140 && bVal < 90, "op11 外飘橙色折线末端不应再残留橙色像素")
    }
}
