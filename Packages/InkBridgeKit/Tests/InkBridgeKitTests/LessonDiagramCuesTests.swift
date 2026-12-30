import Foundation
import XCTest
@testable import InkBridgeKit

final class LessonDiagramCuesTests: XCTestCase {
    private let a = LessonPoint(x: 120, y: 80)
    private let b = LessonPoint(x: 120, y: 380)
    private let left = LessonPoint(x: 120, y: 230)
    private let right = LessonPoint(x: 420, y: 230)

    private func diagram() -> LessonState {
        var state = LessonState()
        state.originalPoints = ["A": a, "B": b, "F₁": left, "F_2": right]
        state.objects["ellipse"] = LessonObject(objectID: "ellipse", origin: .problem, kind: .ring,
            geometry: .init(points: [.init(x: 270, y: 230)], rx: 200, ry: 132),
            visibleFraction: 1, status: .completed)
        return state
    }

    private func starts(_ step: LessonStep) -> [Int] {
        step.syncActions.map { action in
            step.speechAnchors.first { $0.anchorID == action.anchor }?.utf16Offset ?? -1
        }
    }

    func testSpokenSubsegmentsAndLeftFocusUseOriginalPhotoCoordinatesAndUTF16() throws {
        let speech = "👋把AB分成AF一和BF一，再利用AB经过左焦点。"
        let result = LessonDiagramCues.synchronize(.init(say: speech, line: "AB=AF₁+BF₁"), in: diagram())
        XCTAssertEqual(result.syncActions.map(\.resolvedPoints), [[a,b], [a,left], [b,left], [a,b], [left]])
        XCTAssertEqual(result.syncActions.map(\.op), [.highlighterStroke, .highlighterStroke, .highlighterStroke,
                                                       .highlighterStroke, .pointerTap])
        XCTAssertEqual(starts(result), ["AB", "AF一", "BF一", "AB经过", "左焦点"].map { (speech as NSString).range(of: $0).location })
        XCTAssertTrue(result.syncActions.allSatisfy(\.ephemeral))
        XCTAssertEqual(result.say, speech)
        XCTAssertEqual(LessonDiagramCues.synchronize(result, in: diagram()), result)
    }

    func testTrueContoursForEllipseTriangleAndCircleAndNoFormulaVariables() throws {
        var state = diagram()
        let center = LessonPoint(x: 260, y: 300)
        state.visiblePoints = ["O": center, "x": a, "y": b]
        state.objects["circle"] = LessonObject(objectID: "circle", kind: .circle,
            geometry: .init(points: [center], radius: 74), visibleFraction: 1, status: .completed)
        let say = "看看椭圆，x²/25+y²/9=1，再看△ABF二，最后看圆O。"
        let result = LessonDiagramCues.synchronize(.init(say: say), in: state)
        XCTAssertEqual(result.syncActions.count, 3)
        guard result.syncActions.count == 3 else { return }
        let ellipse = result.syncActions[0].resolvedPoints
        XCTAssertGreaterThan(ellipse.count, 20)
        XCTAssertEqual(ellipse.first, ellipse.last)
        for p in ellipse {
            XCTAssertEqual(pow((p.x - 270) / 200, 2) + pow((p.y - 230) / 132, 2), 1, accuracy: 1e-8)
        }
        XCTAssertEqual(result.syncActions[1].resolvedPoints, [a, b, right, a])
        let circle = result.syncActions[2].resolvedPoints
        XCTAssertEqual(circle.first, circle.last)
        for p in circle { XCTAssertEqual(p.distance(to: center), 74, accuracy: 1e-8) }
    }

    func testExplicitTargetsOverridePlaceholderWithoutTouchingBoardOrRowActions() throws {
        let diagram = diagram()
        let row = LessonSyncBeatAction(op: .highlighterStroke, target: "row_1(x:0->60%)", resolvedPoints: [left, right])
        let coordinates = LessonSyncBeatAction(op: .laserSweep, target: "[0,1]->[5,7]")
        let write = LessonSyncBeatAction(op: .writeFormulaTokens, zone: .zoneDerivation, contentText: "AF1")
        let action = LessonSyncBeatAction(id: "explicit", anchor: "real", op: .pointerTap, target: "A->F₁",
                                          resolvedPoints: [.init(x: 94, y: 156)])
        let bad = LessonSyncBeatAction(op: .highlighterStroke, target: "不存在的边")
        let step = LessonStep(say: "先画AF1。", speechAnchors: [.init(anchorID: "real", utf16Offset: 2)],
                              syncActions: [action, row, coordinates, write, bad])
        let result = LessonDiagramCues.synchronize(step, in: diagram)
        XCTAssertEqual(result.syncActions.count, 4)
        let first = try XCTUnwrap(result.syncActions.first)
        XCTAssertEqual(first.anchor, "real")
        XCTAssertEqual(first.id, "explicit")
        XCTAssertEqual(first.resolvedPoints, [a, left])
        XCTAssertEqual(Array(result.syncActions.dropFirst()), [row, coordinates, write])
        XCTAssertEqual(result.speechAnchors, step.speechAnchors)
    }

    func testSpokenEllipseLengthsWaitForTheirOwnNumberAndFollowBothAxisDirections() throws {
        var state = diagram()
        let center = LessonPoint(x: 270, y: 230)
        state.problemText = "求椭圆的半长轴和半短轴。"
        for vertical in [false, true] {
            state.objects["ellipse"]?.geometry.rx = vertical ? 120 : 200
            state.objects["ellipse"]?.geometry.ry = vertical ? 200 : 120
            let speech = "a²=25，半长轴a等于五，b是3，半焦距为四。"
            let result = LessonDiagramCues.synchronize(.init(say: speech), in: state)
            let tags = result.syncActions.filter { $0.op == .badgeTag }
            XCTAssertEqual(tags.compactMap(\.contentText), ["a=5", "b=3", "c=4"])
            XCTAssertEqual(result.syncActions.filter { $0.op == .highlighterStroke }.map(\.resolvedPoints), [
                [center, vertical ? .init(x: 270, y: 30) : .init(x: 470, y: 230)],
                [center, vertical ? .init(x: 390, y: 230) : .init(x: 270, y: 110)],
                [center, vertical ? .init(x: 270, y: 70) : .init(x: 430, y: 230)]
            ])
            XCTAssertEqual(tags.compactMap { tag in
                result.speechAnchors.first { $0.anchorID == tag.anchor }?.utf16Offset
            }, ["五", "3", "四"].map { (speech as NSString).range(of: $0).location })
            XCTAssertEqual(LessonDiagramCues.synchronize(result, in: state), result)
        }
        state.objects["other"] = LessonObject(objectID: "other", kind: .ring,
            geometry: .init(points: [center], rx: 27, ry: 60), visibleFraction: 1, status: .completed)
        XCTAssertTrue(LessonDiagramCues.synchronize(.init(say: "a等于五。"), in: state).syncActions.isEmpty)
    }

    func testAngleArcAndSpokenValuesAppearOnlyOnResult() throws {
        var state = diagram()
        state.visiblePoints["C"] = LessonPoint(x: 360, y: b.y)
        let say = "角ABC等于九十度，所以AB的长度是12厘米。"
        let result = LessonDiagramCues.synchronize(.init(say: say), in: state)
        let arc = try XCTUnwrap(result.syncActions.first?.resolvedPoints)
        XCTAssertGreaterThan(arc.count, 3)
        for p in arc { XCTAssertEqual(p.distance(to: b), 26, accuracy: 1e-8) }
        let tags = result.syncActions.filter { $0.op == .badgeTag }
        XCTAssertEqual(tags.compactMap(\.contentText), ["90°", "12厘米"])
        let middle = try XCTUnwrap(tags.last?.resolvedPoints.first)
        XCTAssertEqual(middle.distance(to: left), 16, accuracy: 1e-8)
        let offsets = starts(result)
        XCTAssertTrue(offsets.contains((say as NSString).range(of: "十度").location))
        XCTAssertTrue(offsets.contains((say as NSString).range(of: "2厘米").location))
        XCTAssertTrue(tags.allSatisfy { !$0.ephemeral })
    }

    func testNeverLabelsIndividualSegmentWithSumOrHiddenBoardValue() {
        for say in ["AF一加上AF二等于10。", "AF1+AF2=10。", "AB等于5加3。", "AB是多少？", "先看AB。"] {
            let result = LessonDiagramCues.synchronize(.init(say: say, line: "AB=8"), in: diagram())
            XCTAssertFalse(result.syncActions.contains(where: { $0.op == .badgeTag }), say)
        }
    }

    func testPreciseFocusCueWithoutSpokenLabelAndNoAmbiguousEllipse() {
        var state = diagram()
        state.objects["another"] = LessonObject(objectID: "another", kind: .ring,
            geometry: .init(points: [a], rx: 50, ry: 42), visibleFraction: 1, status: .completed)
        let focus = LessonFocusSpec(target: "AF_2", cue: "这一段")
        let say = "看两个椭圆，重点是这一段。"
        let result = LessonDiagramCues.synchronize(.init(say: say, focus: [focus]), in: state)
        XCTAssertEqual(result.syncActions.map(\.resolvedPoints), [[a,right]])
        XCTAssertEqual(starts(result), [(say as NSString).range(of: "这一段").location])
        let unknown = LessonDiagramCues.synchronize(.init(say: "点Z与XY无关。", syncActions: [
            .init(op: .pointerTap, target: "Z", resolvedPoints: [.init(x: 180, y: 148)])
        ]), in: state)
        XCTAssertTrue(unknown.syncActions.isEmpty)
    }

    func testDecodedExplicitBadgeShowsOnlySpokenNumberAndRepairsDefaultPlacement() throws {
        let input = LessonStepNormalizer.normalizeStepDictionary([
            "speech": "先看[#early]AB，算得AB等于十二厘米。",
            "actions": [
                ["op": "badge_tag", "target": "AB", "anchor": "early", "content": "AB=12厘米"],
                ["op": "badge_tag", "target": "AF₁", "anchor": "early", "content": "AF₁+AF₂=10"],
                ["op": "pointer_tap", "target": "不存在的焦点"]
            ]
        ])
        guard case .validated(let step) = input else { return XCTFail("同步动作解码失败") }
        var state = diagram()
        state.visiblePoints = state.originalPoints
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(
            identity: state.identity, stepIndex: 0, step: step, baseRevision: state.activeTurnExpectedBaseRevision))
        let queued = try XCTUnwrap(state.plan.steps.first)
        let tags = queued.syncActions.filter { $0.op == .badgeTag }
        XCTAssertEqual(tags.compactMap(\.contentText), ["12厘米"])
        let tag = try XCTUnwrap(tags.first)
        let point = try XCTUnwrap(tag.resolvedPoints.first)
        XCTAssertEqual(point.distance(to: left), 16, accuracy: 0.001)
        XCTAssertEqual(queued.speechAnchors.first(where: { $0.anchorID == tag.anchor })?.utf16Offset,
                       (queued.say as NSString).range(of: "二厘米").location)
        XCTAssertFalse(queued.syncActions.contains(where: { $0.op == .pointerTap }))
    }

    func testQueuedGeometryIsAvailableToNextStepWithoutShowingFuturePoints() throws {
        var state = LessonState()
        let first = LessonStepNormalizer.normalizeStepDictionary([
            "say": "先把题图画出来。",
            "anchors": ["A": [120, 80], "B": [120, 380], "C": [350, 380]],
            "ops": [["poly", ["A", "B", "C"], "blue"]]
        ])
        guard case .validated(let geometry) = first else { return XCTFail("三角形解码失败") }
        for (index, step) in [geometry, LessonStep(say: "看边AB，再看三角形ABC。")].enumerated() {
            _ = LessonReducer.reduce(state: &state, event: .stepReceived(
                identity: state.identity, stepIndex: index, step: step, baseRevision: state.activeTurnExpectedBaseRevision))
        }
        XCTAssertTrue(state.visiblePoints.isEmpty)
        XCTAssertTrue(state.objects.isEmpty)
        let queued = try XCTUnwrap(state.plan.steps.last)
        XCTAssertEqual(queued.syncActions.map(\.resolvedPoints), [[a, b], [a, b, LessonPoint(x: 350, y: 380), a]])
    }
}
