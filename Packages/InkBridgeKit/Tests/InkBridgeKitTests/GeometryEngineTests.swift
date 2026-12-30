import CoreGraphics
import Foundation
@testable import InkBridgeKit
import XCTest

final class GeometryEngineTests: XCTestCase {

    // MARK: - 16.3 用例 1：两条平行线 y=52, y=128 被截线绕 (160, 90) 旋转，逐度扫描 25°..155°（131 档）

    func testParallelLinesTransversal131DegreeScanInfiniteIntersectionAndReset() throws {
        let spec = makeParallelLinesTransversalSpec(initialAngleDeg: 58.0)
        let initial = try GeometryEvaluator.evaluateInitial(spec: spec).get()

        // 1. 初始 58°：验证 58° 与 122° 补角关系及交点精确在 y=52, y=128
        let p58 = try XCTUnwrap(initial.point("P"))
        let q58 = try XCTUnwrap(initial.point("Q"))
        XCTAssertEqual(p58.y, 52.0, accuracy: 1e-6)
        XCTAssertEqual(q58.y, 128.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(initial.angleDegrees("ang_acute")), 58.0, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(initial.angleDegrees("ang_supp")), 122.0, accuracy: 1e-3)
        XCTAssertEqual(initial.goalCheck?.isSatisfied, true)
        XCTAssertEqual(initial.goalCheck?.isOriginalProblemConclusion, true)

        // 2. 逐度扫描 25°..155° 共 131 档（包含 25° 极端斜角与 90° 垂直态）
        var scannedCount = 0
        var lastEval = initial
        for deg in 25...155 {
            var nextState = lastEval.state
            nextState.drivers["angleDeg"] = Double(deg)
            let outcome = GeometryEvaluator.applyTransition(
                spec: spec,
                lastValidResult: lastEval,
                proposedState: nextState,
                changedKeys: ["angleDeg"],
                commitRevision: false
            )
            XCTAssertTrue(outcome.accepted, "角度 \(deg)° 必须有效求值，失败：\(String(describing: outcome.rejectionError))")
            let eval = outcome.evaluation

            // 增量求值验证：固定平行线 L1/L2 未受 angleDeg 驱动影响，不应被重复重算
            XCTAssertFalse(eval.recomputedIDs.contains("L1"))
            XCTAssertFalse(eval.recomputedIDs.contains("L2"))
            XCTAssertTrue(eval.recomputedIDs.contains("T"))
            XCTAssertTrue(eval.recomputedIDs.contains("P"))
            XCTAssertTrue(eval.recomputedIDs.contains("Q"))

            let p = try XCTUnwrap(eval.point("P"))
            let q = try XCTUnwrap(eval.point("Q"))
            XCTAssertEqual(p.y, 52.0, accuracy: 1e-6, "角度 \(deg)° 交点 P 必须落在 y=52")
            XCTAssertEqual(q.y, 128.0, accuracy: 1e-6, "角度 \(deg)° 交点 Q 必须落在 y=128")

            // 在 25° 时，|OP| = 38 / sin(25°) ≈ 89.915 > 78，验证确为无限直线真实交点而非固定半长 78 截断
            if deg == 25 {
                let o = try XCTUnwrap(eval.point("O"))
                XCTAssertGreaterThan(o.distance(to: p), 89.0)
                XCTAssertGreaterThan(o.distance(to: q), 89.0)
            }

            // 验证无限直线裁剪后的可视端点严格落在画框 [0,320]×[0,180] 内
            if case .line(let tLine) = eval.objects["T"]?.value {
                let cs = try XCTUnwrap(tLine.clippedStart)
                let ce = try XCTUnwrap(tLine.clippedEnd)
                XCTAssertTrue(eval.viewport.contains(cs, margin: 1e-5))
                XCTAssertTrue(eval.viewport.contains(ce, margin: 1e-5))
            } else {
                XCTFail("截线 T 应为直线")
            }

            // 验证同旁内角互补且位于正确角区
            let a1 = try XCTUnwrap(eval.angleDegrees("ang_acute"))
            let a2 = try XCTUnwrap(eval.angleDegrees("ang_supp"))
            XCTAssertEqual(a1, Double(deg), accuracy: 1e-3)
            XCTAssertEqual(a2, 180.0 - Double(deg), accuracy: 1e-3)
            XCTAssertEqual(a1 + a2, 180.0, accuracy: 1e-3)

            lastEval = eval
            scannedCount += 1
        }
        XCTAssertEqual(scannedCount, 131)

        // 3. 拖到 70° 提交后验证 70° / 110°，然后复位回到 58° / 122°
        var state70 = initial.state
        state70.drivers["angleDeg"] = 70.0
        let committed70 = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: initial,
            proposedState: state70,
            changedKeys: ["angleDeg"],
            commitRevision: true
        )
        XCTAssertTrue(committed70.accepted)
        XCTAssertEqual(committed70.committedState.revision, 1)
        XCTAssertEqual(try XCTUnwrap(committed70.evaluation.angleDegrees("ang_acute")), 70.0, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(committed70.evaluation.angleDegrees("ang_supp")), 110.0, accuracy: 1e-3)

        let resetState = spec.resetState(from: committed70.committedState)
        let restored = try GeometryEvaluator.evaluate(spec: spec, state: resetState).get()
        XCTAssertEqual(restored.state.revision, 2)
        XCTAssertEqual(try XCTUnwrap(restored.angleDegrees("ang_acute")), 58.0, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(restored.angleDegrees("ang_supp")), 122.0, accuracy: 1e-3)

        // 4. 越界与近平行（如 0.001°）被拒绝并安全回退最后有效状态
        var invalidState = committed70.committedState
        invalidState.drivers["angleDeg"] = 0.001
        let rejected = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: committed70.evaluation,
            proposedState: invalidState,
            changedKeys: ["angleDeg"],
            commitRevision: true
        )
        XCTAssertFalse(rejected.accepted)
        XCTAssertNotNil(rejected.rejectionError)
        XCTAssertEqual(rejected.committedState, committed70.committedState)
        XCTAssertEqual(try XCTUnwrap(rejected.evaluation.angleDegrees("ang_acute")), 70.0, accuracy: 1e-3)
    }

    // MARK: - 16.3 用例 2：等腰三角形与中线（含 13.2 示例解码、阶段揭示、防近零退化、探索打破条件）

    func testIsoscelesTriangleAndMedianSpecDecodeRevealDegeneracyAndExploration() throws {
        // 直接解析规范第 13.2 节 JSON 示例（并补充等长标记与待证角）
        let specJSON = Data(#"""
        {
          "schemaVersion": 1,
          "sceneID": "iso_1",
          "space": "mathXY",
          "givens": [
            {"id":"g1","relation":"equalLength","segments":[["A","B"],["A","C"]],"source":"problemText"},
            {"id":"g2","relation":"midpoint","point":"D","of":["B","C"],"source":"problemText"}
          ],
          "goal":{"relation":"perpendicular","lines":[["A","D"],["B","C"]]},
          "objects":[
            {"id":"B","kind":"fixedPoint","xy":[-3,0]},
            {"id":"C","kind":"fixedPoint","xy":[3,0]},
            {"id":"D","kind":"midpoint","parents":["B","C"]},
            {"id":"A","kind":"equidistantPoint","parents":["B","C"],"driver":"height"},
            {"id":"AB","kind":"segment","parents":["A","B"]},
            {"id":"AC","kind":"segment","parents":["A","C"]},
            {"id":"BC","kind":"segment","parents":["B","C"]},
            {"id":"eq_AB","kind":"equalMark","parents":["A","B"],"givenID":"g1"},
            {"id":"eq_AC","kind":"equalMark","parents":["A","C"],"givenID":"g1"},
            {"id":"aux_AD","kind":"segment","parents":["A","D"],"revealAt":"s3"},
            {"id":"ang_ADC","kind":"angle","parents":["A","D","C"],"markRightAngle":true,"revealAt":"s3"}
          ],
          "initialState":{"drivers":{"height":4},"branch":"aboveBC"},
          "limits":{"height":[0.5,8]}
        }
        """#.utf8)

        let spec = try JSONDecoder().decode(GeometrySpec.self, from: specJSON)
        let eval0 = try GeometryEvaluator.evaluateInitial(spec: spec).get()

        // 验证初始位置与题设/目标
        XCTAssertEqual(eval0.point("D"), GeometryPoint2D(0, 0))
        XCTAssertEqual(eval0.point("A"), GeometryPoint2D(0, 4))
        XCTAssertEqual(try XCTUnwrap(eval0.distance(between: "A", and: "B")), 5.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(eval0.distance(between: "A", and: "C")), 5.0, accuracy: 1e-6)
        XCTAssertTrue(eval0.invalidatedGivenIDs.isEmpty)
        XCTAssertEqual(eval0.goalCheck?.isSatisfied, true)
        XCTAssertEqual(eval0.goalCheck?.isOriginalProblemConclusion, true)

        // 辅助线 aux_AD 与目标角在 s3 揭示前不可见，且拖动不可提前揭晓直角方框
        XCTAssertEqual(eval0.objects["aux_AD"]?.isVisible, false)
        XCTAssertEqual(eval0.objects["ang_ADC"]?.isVisible, false)
        if case .angle(let ang) = eval0.objects["ang_ADC"]?.value {
            XCTAssertFalse(ang.showRightAngleBox)
        }

        // 沿等距轨迹拖动 height，并揭示 s3
        var stateMoved = eval0.state
        stateMoved.drivers["height"] = 6.25
        stateMoved.revealedStages = ["s3"]
        let evalMoved = try GeometryEvaluator.evaluate(spec: spec, state: stateMoved).get()
        XCTAssertEqual(evalMoved.objects["aux_AD"]?.isVisible, true)
        XCTAssertEqual(evalMoved.point("D"), GeometryPoint2D(0, 0))
        XCTAssertEqual(try XCTUnwrap(evalMoved.point("A")?.y), 6.25, accuracy: 1e-6)
        XCTAssertEqual(
            try XCTUnwrap(evalMoved.distance(between: "A", and: "B")),
            try XCTUnwrap(evalMoved.distance(between: "A", and: "C")),
            accuracy: 1e-6
        )
        XCTAssertEqual(evalMoved.goalCheck?.isSatisfied, true)
        // allowGoalMarkers 默认 false，揭示辅助线但尚未讲出结论前不显示直角标记
        if case .angle(let ang) = evalMoved.objects["ang_ADC"]?.value {
            XCTAssertFalse(ang.showRightAngleBox)
        }
        // 讲到结论并授权 allowGoalMarkers = true 后，显示直角方框标记
        var stateGoalRevealed = stateMoved
        stateGoalRevealed.allowGoalMarkers = true
        let evalGoalRevealed = try GeometryEvaluator.evaluate(spec: spec, state: stateGoalRevealed).get()
        if case .angle(let ang) = evalGoalRevealed.objects["ang_ADC"]?.value {
            XCTAssertTrue(ang.showRightAngleBox)
        }

        // 高度近零 / 超出 limits 下限拒绝并安全回退
        var degenerateState = evalMoved.state
        degenerateState.drivers["height"] = 0.0001
        let rejected = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: evalMoved,
            proposedState: degenerateState,
            changedKeys: ["height"],
            commitRevision: true
        )
        XCTAssertFalse(rejected.accepted)
        XCTAssertEqual(rejected.committedState.drivers["height"], 6.25)

        // 进入探索模式打破等腰条件 -> 失效 g1、取消等长标记、原题结论不再沿用
        var exploreState = evalMoved.state
        exploreState.isExplorationMode = true
        exploreState.allowGoalMarkers = true
        exploreState.freePoints["A"] = GeometryPoint2D(1.8, 4.0)
        let evalExplored = try GeometryEvaluator.evaluate(spec: spec, state: exploreState).get()

        XCTAssertTrue(evalExplored.invalidatedGivenIDs.contains("g1"))
        XCTAssertEqual(evalExplored.goalCheck?.isSatisfied, false)
        XCTAssertEqual(evalExplored.goalCheck?.isOriginalProblemConclusion, false)
        XCTAssertTrue(evalExplored.goalCheck?.statusLabel.contains("探索观察值") == true)
        if case .equalMark(let markAB) = evalExplored.objects["eq_AB"]?.value {
            XCTAssertFalse(markAB.isActive, "打破等腰条件后必须自动取消等长标记")
        } else {
            XCTFail("缺少 eq_AB")
        }
        if case .angle(let ang) = evalExplored.objects["ang_ADC"]?.value {
            XCTAssertFalse(ang.showRightAngleBox)
        }
    }

    // MARK: - 16.3 用例 3：一般三角形中点、垂足与高（钝角外垂足延长虚线 + 底边近零回退）

    func testGeneralTriangleMidpointAltitudeObtuseExtensionAndZeroBaseRollback() throws {
        let spec = GeometrySpec(
            sceneID: "tri_alt_1",
            goal: GeometryGoal(relation: .perpendicular, lines: [["A", "H"], ["B", "C"]]),
            objects: [
                GeometryObjectSpec(id: "A", kind: .freePoint, xy: GeometryPoint2D(1.5, 4.0)),
                GeometryObjectSpec(id: "B", kind: .freePoint, xy: GeometryPoint2D(0.0, 0.0)),
                GeometryObjectSpec(id: "C", kind: .freePoint, xy: GeometryPoint2D(5.0, 0.0)),
                GeometryObjectSpec(id: "M", kind: .midpoint, parents: ["B", "C"]),
                GeometryObjectSpec(id: "H", kind: .perpendicularFoot, parents: ["A", "B", "C"], projectToSegment: false, showExtensionDashed: true),
                GeometryObjectSpec(id: "H_clamped", kind: .perpendicularFoot, parents: ["A", "B", "C"], projectToSegment: true),
                GeometryObjectSpec(id: "BC", kind: .segment, parents: ["B", "C"]),
                GeometryObjectSpec(id: "AH", kind: .segment, parents: ["A", "H"]),
                GeometryObjectSpec(id: "len_AH", kind: .length, label: "h", parents: ["A", "H"])
            ]
        )

        // 1. 锐角三角形：垂足落在线段 BC 上
        let acute = try GeometryEvaluator.evaluateInitial(spec: spec).get()
        let hAcute = try XCTUnwrap(acute.footInfo("H"))
        XCTAssertTrue(hAcute.isOnSegment)
        XCTAssertFalse(hAcute.isOnExtension)
        XCTAssertEqual(hAcute.foot.x, 1.5, accuracy: 1e-6)
        XCTAssertEqual(hAcute.foot.y, 0.0, accuracy: 1e-6)
        XCTAssertEqual(acute.point("M"), GeometryPoint2D(2.5, 0.0))
        XCTAssertEqual(acute.goalCheck?.isSatisfied, true)

        // 2. 拖动 A 到钝角区域 (-2.5, 3.2)：垂足落在 CB 延长线上，带延长虚线，而线段最近点被钳位在 B
        var obtuseState = acute.state
        obtuseState.freePoints["A"] = GeometryPoint2D(-2.5, 3.2)
        let obtuseOutcome = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: acute,
            proposedState: obtuseState,
            changedKeys: ["A"],
            commitRevision: true
        )
        XCTAssertTrue(obtuseOutcome.accepted)
        let hObtuse = try XCTUnwrap(obtuseOutcome.evaluation.footInfo("H"))
        XCTAssertFalse(hObtuse.isOnSegment)
        XCTAssertTrue(hObtuse.isOnExtension)
        XCTAssertEqual(hObtuse.extensionAnchor, GeometryPoint2D(0.0, 0.0))
        XCTAssertEqual(hObtuse.foot.x, -2.5, accuracy: 1e-6)
        XCTAssertEqual(hObtuse.foot.y, 0.0, accuracy: 1e-6)

        let hClamped = try XCTUnwrap(obtuseOutcome.evaluation.footInfo("H_clamped"))
        XCTAssertEqual(hClamped.foot, GeometryPoint2D(0.0, 0.0))
        XCTAssertFalse(hClamped.isOnExtension)

        let svg = GeometryStaticSVGRenderer.renderSVG(evaluation: obtuseOutcome.evaluation)
        XCTAssertTrue(svg.contains("stroke-dasharray=\"5,4\""), "钝角外垂足必须渲染底边延长虚线")

        // 3. 底边 BC 近零退化 -> 拒绝并回退最后有效状态
        var zeroBaseState = obtuseOutcome.committedState
        zeroBaseState.freePoints["C"] = GeometryPoint2D(1e-9, 0.0)
        let rejected = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: obtuseOutcome.evaluation,
            proposedState: zeroBaseState,
            changedKeys: ["C"],
            commitRevision: true
        )
        XCTAssertFalse(rejected.accepted)
        XCTAssertEqual(rejected.committedState.freePoints["C"], GeometryPoint2D(5.0, 0.0))
    }

    // MARK: - 16.3 用例 4：圆与圆周角（同弧不变、直径 90°、避重合、换弧重选角区）

    func testCircleInscribedAngleDiameterRightAngleCoincidenceAndArcSwitch() throws {
        // 弦 AB 对应 120° 圆心角（A=210°, B=330°），圆周点 P 初始在优弧 90°
        let spec = GeometrySpec(
            sceneID: "circle_inscribed_1",
            givens: [
                GeometryGiven(id: "g_on", relation: .onCircle, point: "P", circle: "c")
            ],
            goal: GeometryGoal(relation: .inscribedAngle, angles: [["A", "P", "B"], ["A", "O", "B"]]),
            objects: [
                GeometryObjectSpec(id: "O", kind: .fixedPoint, xy: GeometryPoint2D(0, 0)),
                GeometryObjectSpec(id: "c", kind: .circle, parents: ["O"], radius: 5.0),
                GeometryObjectSpec(id: "A", kind: .pointOnCircle, parents: ["c"], angleDegrees: 210.0),
                GeometryObjectSpec(id: "B", kind: .pointOnCircle, parents: ["c"], angleDegrees: 330.0),
                GeometryObjectSpec(id: "P", kind: .pointOnCircle, parents: ["c", "A", "B"], driver: "thetaDeg"),
                GeometryObjectSpec(id: "ang_APB", kind: .angle, parents: ["A", "P", "B"]),
                GeometryObjectSpec(id: "ang_AOB", kind: .angle, parents: ["A", "O", "B"])
            ],
            initialState: GeometryInitialState(drivers: ["thetaDeg": 90.0]),
            limits: ["thetaDeg": GeometryDriverLimit(min: 0, max: 360, unit: "deg")]
        )

        let eval0 = try GeometryEvaluator.evaluateInitial(spec: spec).get()
        XCTAssertEqual(try XCTUnwrap(eval0.angleDegrees("ang_AOB")), 120.0, accuracy: 1e-3)
        XCTAssertEqual(try XCTUnwrap(eval0.angleDegrees("ang_APB")), 60.0, accuracy: 1e-3)
        XCTAssertEqual(eval0.updatedBranches["P"], "majorArc")

        // 1. 在同一优弧多个角度拖动：圆周角恒为 60°
        for deg in [15.0, 48.5, 112.0, 165.0, 198.0] {
            var st = eval0.state
            st.drivers["thetaDeg"] = deg
            let ev = try GeometryEvaluator.evaluate(spec: spec, state: st).get()
            XCTAssertEqual(try XCTUnwrap(ev.angleDegrees("ang_APB")), 60.0, accuracy: 1e-3)
            XCTAssertEqual(ev.updatedBranches["P"], "majorArc")
        }

        // 2. 接近弦端点 A(210°) 或 B(330°)：避重合拒绝并回退
        var nearA = eval0.state
        nearA.drivers["thetaDeg"] = 210.2
        let nearAReject = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: eval0,
            proposedState: nearA,
            changedKeys: ["thetaDeg"],
            commitRevision: true
        )
        XCTAssertFalse(nearAReject.accepted)

        // 3. 换到另一条劣弧（270°）：自动重选角区，角度变为补角 120° 且发出换弧提醒
        var minorState = eval0.state
        minorState.drivers["thetaDeg"] = 270.0
        let minorEval = try GeometryEvaluator.evaluate(spec: spec, state: minorState, changedKeys: ["thetaDeg"], previous: eval0).get()
        XCTAssertEqual(minorEval.updatedBranches["P"], "minorArc")
        XCTAssertEqual(try XCTUnwrap(minorEval.angleDegrees("ang_APB")), 120.0, accuracy: 1e-3)
        XCTAssertFalse(minorEval.warnings.isEmpty)

        // 4. 直径所对圆周角恒为 90°
        let diameterSpec = GeometrySpec(
            sceneID: "circle_diameter_90",
            goal: GeometryGoal(relation: .diameterRightAngle, angles: [["A", "P", "B"]]),
            objects: [
                GeometryObjectSpec(id: "O", kind: .fixedPoint, xy: GeometryPoint2D(2.3, -1.7)),
                GeometryObjectSpec(id: "c", kind: .circle, parents: ["O"], radius: 4.5),
                GeometryObjectSpec(id: "A", kind: .pointOnCircle, parents: ["c"], angleDegrees: 180.0),
                GeometryObjectSpec(id: "B", kind: .pointOnCircle, parents: ["c"], angleDegrees: 0.0),
                GeometryObjectSpec(id: "P", kind: .pointOnCircle, parents: ["c", "A", "B"], driver: "thetaDeg"),
                GeometryObjectSpec(id: "ang_APB", kind: .angle, parents: ["A", "P", "B"])
            ],
            initialState: GeometryInitialState(drivers: ["thetaDeg": 64.0]),
            limits: ["thetaDeg": GeometryDriverLimit(min: 0, max: 360, unit: "deg")]
        )
        for deg in [22.0, 64.0, 137.5, 240.0, 315.0] {
            var st = diameterSpec.makeInitialState()
            st.drivers["thetaDeg"] = deg
            let ev = try GeometryEvaluator.evaluate(spec: diameterSpec, state: st).get()
            XCTAssertEqual(try XCTUnwrap(ev.angleDegrees("ang_APB")), 90.0, accuracy: 1e-3)
            XCTAssertEqual(ev.goalCheck?.isSatisfied, true)
        }
    }

    // MARK: - 额外用例：随机点名、非整数坐标、镜像、缩放、交点分支防跳变

    func testRandomNamesNonIntegerCoordinatesMirrorAndScaleInvariance() throws {
        // 构造经过非整数平移 (+143.7, -89.2)、缩放 ×17.3 与 X 镜像的等腰三角形，使用非常规随机点名
        let scale = 17.3
        let shift = GeometryPoint2D(143.7, -89.2)
        let pLeft = GeometryPoint2D(-3.45 * scale + shift.x, 1.12 * scale + shift.y)
        let pRight = GeometryPoint2D(3.45 * scale + shift.x, -0.88 * scale + shift.y)
        // 镜像 X
        let mLeft = GeometryPoint2D(-pLeft.x, pLeft.y)
        let mRight = GeometryPoint2D(-pRight.x, pRight.y)

        let spec = GeometrySpec(
            sceneID: "random_transform_1",
            givens: [
                GeometryGiven(id: "g_eq", relation: .equalLength, segments: [["Apex_7", "Base_L"], ["Apex_7", "Base_R"]]),
                GeometryGiven(id: "g_mid", relation: .midpoint, point: "Mid_K", of: ["Base_L", "Base_R"])
            ],
            goal: GeometryGoal(relation: .perpendicular, lines: [["Apex_7", "Mid_K"], ["Base_L", "Base_R"]]),
            objects: [
                GeometryObjectSpec(id: "Base_L", kind: .fixedPoint, xy: mLeft),
                GeometryObjectSpec(id: "Base_R", kind: .fixedPoint, xy: mRight),
                GeometryObjectSpec(id: "Mid_K", kind: .midpoint, parents: ["Base_L", "Base_R"]),
                GeometryObjectSpec(id: "Apex_7", kind: .equidistantPoint, parents: ["Base_L", "Base_R"], driver: "h_val", branch: "belowBC")
            ],
            initialState: GeometryInitialState(drivers: ["h_val": 42.65]),
            limits: ["h_val": GeometryDriverLimit(min: 5.0, max: 200.0)]
        )

        let ev = try GeometryEvaluator.evaluateInitial(spec: spec).get()
        XCTAssertTrue(ev.invalidatedGivenIDs.isEmpty)
        XCTAssertEqual(ev.goalCheck?.isSatisfied, true)
        XCTAssertLessThan(try XCTUnwrap(ev.goalCheck?.measuredError), GeometryEvaluator.relativeTolerance)
    }

    func testLineCircleIntersectionBranchContinuityAndNoIntersectionRollback() throws {
        let spec = GeometrySpec(
            sceneID: "line_circle_1",
            objects: [
                GeometryObjectSpec(id: "O", kind: .fixedPoint, xy: GeometryPoint2D(0, 0)),
                GeometryObjectSpec(id: "c", kind: .circle, parents: ["O"], radius: 4.0),
                GeometryObjectSpec(id: "S", kind: .freePoint, xy: GeometryPoint2D(0, 2.0)),
                GeometryObjectSpec(id: "L", kind: .line, parents: ["S"], angleDegrees: 0.0),
                GeometryObjectSpec(id: "I_pos", kind: .intersection, parents: ["L", "c"], branch: "second"),
                GeometryObjectSpec(id: "I_neg", kind: .intersection, parents: ["L", "c"], branch: "first")
            ]
        )
        let ev0 = try GeometryEvaluator.evaluateInitial(spec: spec).get()
        let iPos = try XCTUnwrap(ev0.point("I_pos"))
        let iNeg = try XCTUnwrap(ev0.point("I_neg"))
        XCTAssertEqual(iPos.x, sqrt(12.0), accuracy: 1e-6)
        XCTAssertEqual(iNeg.x, -sqrt(12.0), accuracy: 1e-6)

        // 推近相切 y = 3.9999，不跳支
        var nearTangent = ev0.state
        nearTangent.freePoints["S"] = GeometryPoint2D(0, 3.9999)
        let evTan = try GeometryEvaluator.evaluate(spec: spec, state: nearTangent, changedKeys: ["S"], previous: ev0).get()
        XCTAssertGreaterThan(try XCTUnwrap(evTan.point("I_pos")?.x), 0)
        XCTAssertLessThan(try XCTUnwrap(evTan.point("I_neg")?.x), 0)

        // 推出圆外 y = 5.0 -> 相离无实交点，必须拒绝并回退最后有效状态
        var outside = evTan.state
        outside.freePoints["S"] = GeometryPoint2D(0, 5.0)
        let rejected = GeometryEvaluator.applyTransition(
            spec: spec,
            lastValidResult: evTan,
            proposedState: outside,
            changedKeys: ["S"],
            commitRevision: true
        )
        XCTAssertFalse(rejected.accepted)
        if case .noRealIntersection = rejected.rejectionError {
            // expected
        } else {
            XCTFail("期望返回 noRealIntersection，实际为 \(String(describing: rejected.rejectionError))")
        }
        XCTAssertEqual(rejected.committedState.freePoints["S"]?.y, 3.9999)
    }

    // MARK: - 结构防御：环依赖、非法 ID、未知版本、规划器状态回执、桥接校验

    func testValidationRejectsCyclesPrototypePollutionInvalidVersionAndPlannerResponses() throws {
        // 1. 循环依赖检测
        let cyclicSpec = GeometrySpec(
            sceneID: "cycle_test",
            objects: [
                GeometryObjectSpec(id: "A", kind: .midpoint, parents: ["B", "C"]),
                GeometryObjectSpec(id: "B", kind: .midpoint, parents: ["A", "C"]),
                GeometryObjectSpec(id: "C", kind: .fixedPoint, xy: GeometryPoint2D(0, 0))
            ]
        )
        if case .failure(.cyclicDependency(let nodes)) = GeometryEvaluator.validateStructure(cyclicSpec) {
            XCTAssertTrue(nodes.contains("A"))
            XCTAssertTrue(nodes.contains("B"))
        } else {
            XCTFail("必须拒绝循环依赖")
        }

        // 2. prototype 污染键名拒绝
        let protoSpec = GeometrySpec(
            sceneID: "proto_test",
            objects: [
                GeometryObjectSpec(id: "__proto__", kind: .fixedPoint, xy: GeometryPoint2D(0, 0))
            ]
        )
        if case .failure(.invalidObjectID) = GeometryEvaluator.validateStructure(protoSpec) {
            // expected
        } else {
            XCTFail("必须拒绝 __proto__ 污染键名")
        }

        // 3. 未知 schemaVersion 拒绝
        let futureSpec = GeometrySpec(
            schemaVersion: 99,
            sceneID: "future_test",
            objects: [GeometryObjectSpec(id: "A", kind: .fixedPoint, xy: GeometryPoint2D(0, 0))]
        )
        if case .failure(.unsupportedSchemaVersion(99)) = GeometryEvaluator.validateStructure(futureSpec) {
            // expected
        } else {
            XCTFail("必须拒绝未知 schemaVersion")
        }

        // 4. 规划器特殊状态响应与提示词校验
        let confirmResp = try GeometryPlannerResponse.decode(from: Data(#"{"status":"needConfirmation","question":"底边长度是否已知？"}"#.utf8))
        XCTAssertEqual(confirmResp, .needConfirmation(question: "底边长度是否已知？"))
        let staticResp = try GeometryPlannerResponse.decode(from: Data(#"{"status":"static","reason":"包含三次曲线无法用白名单表达"}"#.utf8))
        XCTAssertEqual(staticResp, .staticFallback(reason: "包含三次曲线无法用白名单表达"))
        XCTAssertTrue(GeometryPrompts.plannerSystemZhHans.contains("GeometrySpec"))
        XCTAssertEqual(GeometryPrompts.allowedKinds.count, 20)

        // 5. 双向桥接消息实例/序号/修订校验
        let validMsg = GeometryBridgeMessage(
            cardID: "card-1",
            instanceID: "inst-A",
            sceneID: "iso_1",
            baseRevision: 2,
            type: .frameReady,
            seq: 5,
            payload: GeometryBridgePayload(width: 400, height: 300, revision: 2)
        )
        XCTAssertTrue(validMsg.isValidForSession(
            expectedCardID: "card-1",
            expectedInstanceID: "inst-A",
            expectedSceneID: "iso_1",
            currentRevision: 2,
            lastAcceptedSeq: 4
        ))
        // 旧实例消息被拒绝
        XCTAssertFalse(validMsg.isValidForSession(
            expectedCardID: "card-1",
            expectedInstanceID: "inst-B",
            expectedSceneID: "iso_1",
            currentRevision: 2,
            lastAcceptedSeq: 4
        ))
        // 过期序号被拒绝
        XCTAssertFalse(validMsg.isValidForSession(
            expectedCardID: "card-1",
            expectedInstanceID: "inst-A",
            expectedSceneID: "iso_1",
            currentRevision: 2,
            lastAcceptedSeq: 5
        ))
    }

    // MARK: - 向后兼容解码、Parser 降级隔离、Parameterizer 保留与渲染器纯几何管线

    func testBackwardCompatibilityParserDegradationAndPureGeometryRendering() throws {
        // 1. 旧版 AIPlotSpec 与 PinnedAICard JSON（缺所有几何新字段）100% 兼容解码
        let legacyPlotJSON = Data(#"{"title":"旧抛物线","curves":[{"fn":"x^2"}],"xDomain":[-5,5],"yDomain":[-2,8]}"#.utf8)
        let decodedLegacyPlot = try JSONDecoder().decode(AIPlotSpec.self, from: legacyPlotJSON)
        XCTAssertNil(decodedLegacyPlot.geometrySpec)
        XCTAssertTrue(decodedLegacyPlot.hasRenderableContent)

        let legacyCardJSON = Data(#"""
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "rect": [[0, 0], [360, 260]],
          "title": "旧版函数卡",
          "recognizedExpressionLatex": "y = x^2",
          "finalAnswerLatex": "0",
          "renderedHTML": "<html></html>",
          "isCollapsed": false,
          "createdAt": 0,
          "parameterValues": {"a": 2.0}
        }
        """#.utf8)
        let decodedLegacyCard = try JSONDecoder().decode(PinnedAICard.self, from: legacyCardJSON)
        XCTAssertNil(decodedLegacyCard.geometrySpec)
        XCTAssertNil(decodedLegacyCard.geometryState)
        XCTAssertNil(decodedLegacyCard.geometryStaticSVG)
        XCTAssertEqual(decodedLegacyCard.parameterValues?["a"], 2.0)
        XCTAssertFalse(decodedLegacyCard.isDynamicGeometryCard)

        // 2. 新版纯几何 PinnedAICard 编解码往返一致
        let geoSpec = makeParallelLinesTransversalSpec(initialAngleDeg: 58.0)
        let geoEval = try GeometryEvaluator.evaluateInitial(spec: geoSpec).get()
        let staticSVG = GeometryStaticSVGRenderer.renderSVG(evaluation: geoEval)
        let geoCard = PinnedAICard(
            rect: CGRect(x: 10, y: 20, width: 440, height: 320),
            title: "平行线与截线",
            recognizedExpressionLatex: "",
            finalAnswerLatex: "",
            renderedHTML: "<html>geo</html>",
            displayMode: .standaloneAsset,
            assetKind: AIStandaloneAssetKind.geometry.rawValue,
            plotSpec: AIPlotSpec(title: "平行线与截线", geometrySpec: geoSpec),
            geometrySpec: geoSpec,
            geometryState: geoEval.state,
            geometryStaticSVG: staticSVG
        )
        let encodedCard = try JSONEncoder().encode(geoCard)
        let roundTripCard = try JSONDecoder().decode(PinnedAICard.self, from: encodedCard)
        XCTAssertEqual(roundTripCard, geoCard)
        XCTAssertTrue(roundTripCard.isDynamicGeometryCard)

        // 3. AIResponseParser：几何构造非法/未知版本时仅降级该几何图，绝不连累文字步骤、曲线与静态 SVG
        let mixedBadGeoJSON = #"""
        {
          "intent": "both",
          "recognizedExpression": "y = x^2",
          "steps": [{"title": "第一步", "latex": "y = x^2", "explanation": "开口向上"}],
          "finalAnswerLatex": "y_{\\min}=0",
          "plotSpec": {
            "title": "函数与损坏几何",
            "curves": [{"fn": "x^2"}],
            "svgMarkup": "<svg viewBox=\"0 0 100 100\"><circle cx=\"50\" cy=\"50\" r=\"20\"/></svg>",
            "geometrySpec": {
              "schemaVersion": 999,
              "sceneID": "broken_geo",
              "objects": [{"id": "A", "kind": "fixedPoint", "xy": [0, 0]}]
            }
          }
        }
        """#
        let degraded = try AIResponseParser.parse(rawText: mixedBadGeoJSON)
        XCTAssertEqual(degraded.steps.count, 1)
        XCTAssertEqual(degraded.finalAnswerLatex, #"y_{\min}=0"#)
        XCTAssertEqual(degraded.plotSpec?.curves.count, 1)
        XCTAssertNotNil(degraded.plotSpec?.svgMarkup)
        XCTAssertNil(degraded.plotSpec?.geometrySpec, "未知版本的 geometrySpec 必须单独降级为空而不影响其余内容")

        // 4. AIPlotParameterizer 对纯几何卡（无函数曲线）显式保留 geometrySpec
        let pureGeoPlotSpec = AIPlotSpec(
            title: "纯动态几何卡",
            svgMarkup: #"<svg viewBox="0 0 120 120"><rect x="10" y="10" width="100" height="100"/></svg>"#,
            geometrySpec: geoSpec
        )
        XCTAssertTrue(pureGeoPlotSpec.hasRenderableContent)
        let parameterizedPureGeo = AIPlotParameterizer.parameterize(pureGeoPlotSpec)
        XCTAssertEqual(parameterizedPureGeo.geometrySpec, geoSpec)

        // 5. AIMathCardRenderer：纯几何渲染、离线路径区分、零 CDN、不重复抽取备用 SVG
        XCTAssertEqual(AIMathCardAssetPaths.standard.jsxGraphJSPath, "vendor/jsxgraph/jsxgraphcore.js")
        XCTAssertEqual(AIMathCardAssetPaths.standard.jsxGraphCSSPath, "vendor/jsxgraph/jsxgraph.css")
        XCTAssertEqual(AIMathCardAssetPaths.appBundle.jsxGraphJSPath, "jsxgraph/jsxgraphcore.js")
        XCTAssertEqual(AIMathCardAssetPaths.appBundle.jsxGraphCSSPath, "jsxgraph/jsxgraph.css")

        let pureGeoResult = AIAnalysisResult(
            intent: .plot,
            recognizedExpression: "",
            plotSpec: pureGeoPlotSpec
        )
        let assets = AIMathCardRenderer.extractStandaloneAssets(from: pureGeoResult, assetPaths: .appBundle)
        XCTAssertEqual(assets.count, 1, "存在有效 geometrySpec 时备用 svgMarkup 不得重复抽为第二张图")
        XCTAssertEqual(assets.first?.kind, .geometry)
        XCTAssertEqual(assets.first?.id, AIMathCardRenderer.geometryAssetID)
        XCTAssertNotNil(assets.first?.geometrySpec)
        XCTAssertNotNil(assets.first?.geometryState)
        XCTAssertTrue(assets.first?.geometryStaticSVG?.contains("<svg") == true)

        let standaloneHTML = try XCTUnwrap(assets.first?.renderedHTML)
        XCTAssertTrue(standaloneHTML.contains("jsxgraph/jsxgraphcore.js"))
        XCTAssertTrue(standaloneHTML.contains("jsxgraph/jsxgraph.css"))
        XCTAssertTrue(standaloneHTML.contains("freeBoard"))
        XCTAssertTrue(standaloneHTML.contains("keepaspectratio: true"))
        XCTAssertTrue(standaloneHTML.contains("frameReady"))
        XCTAssertFalse(standaloneHTML.contains("https://"))
        XCTAssertFalse(standaloneHTML.contains("http://cdn"))

        let fullCardHTML = AIMathCardRenderer.renderHTML(result: pureGeoResult, assetPaths: .appBundle)
        XCTAssertTrue(fullCardHTML.contains("data-asset-id=\"\(AIMathCardRenderer.geometryAssetID)\""))
        XCTAssertTrue(fullCardHTML.contains("jsxgraph/jsxgraphcore.js"))
        XCTAssertTrue(fullCardHTML.contains("inkbridge-geometry-fallback"))
        XCTAssertTrue(fullCardHTML.contains("__inkBridgeGeometryCommitResize"))
        XCTAssertFalse(fullCardHTML.contains("data-asset-id=\"\(AIMathCardRenderer.svgDiagramAssetID)\""))
    }

    // MARK: - 全 20 种白名单对象覆盖与静态 SVG 白名单净化校验

    func testAllTwentyWhitelistObjectKindsAndSanitizedStaticSVG() throws {
        let spec = GeometrySpec(
            sceneID: "all_20_kinds",
            title: "全白名单几何构造",
            givens: [
                GeometryGiven(id: "g_par", relation: .parallel, lines: [["L_base"], ["L_par"]]),
                GeometryGiven(id: "g_perp", relation: .perpendicular, lines: [["L_base"], ["L_perp"]])
            ],
            objects: [
                GeometryObjectSpec(id: "F1", kind: .fixedPoint, xy: GeometryPoint2D(0, 0)),
                GeometryObjectSpec(id: "F2", kind: .fixedPoint, xy: GeometryPoint2D(6, 0)),
                GeometryObjectSpec(id: "U1", kind: .freePoint, xy: GeometryPoint2D(2, 4)),
                GeometryObjectSpec(id: "S_base", kind: .segment, parents: ["F1", "F2"]),
                GeometryObjectSpec(id: "L_base", kind: .line, parents: ["F1", "F2"]),
                GeometryObjectSpec(id: "P_line", kind: .pointOnLine, parents: ["L_base"], driver: "tLine"),
                GeometryObjectSpec(id: "P_seg", kind: .pointOnSegment, parents: ["S_base"], driver: "tSeg"),
                GeometryObjectSpec(id: "E1", kind: .equidistantPoint, parents: ["F1", "F2"], driver: "hIso"),
                GeometryObjectSpec(id: "M1", kind: .midpoint, parents: ["F1", "F2"]),
                GeometryObjectSpec(id: "H1", kind: .perpendicularFoot, parents: ["U1", "F1", "F2"]),
                GeometryObjectSpec(id: "R1", kind: .ray, parents: ["F1", "U1"]),
                GeometryObjectSpec(id: "L_par", kind: .parallelLine, parents: ["U1", "L_base"]),
                GeometryObjectSpec(id: "L_perp", kind: .perpendicularLine, parents: ["M1", "L_base"]),
                GeometryObjectSpec(id: "X1", kind: .intersection, parents: ["L_par", "L_perp"]),
                GeometryObjectSpec(id: "C1", kind: .circle, parents: ["M1"], radius: 3.0),
                GeometryObjectSpec(id: "C2", kind: .circle, parents: ["F2"], radius: 3.0),
                GeometryObjectSpec(id: "X_cc", kind: .intersection, parents: ["C1", "C2"], branch: "first"),
                GeometryObjectSpec(id: "P_circ", kind: .pointOnCircle, parents: ["C1"], angleDegrees: 60.0),
                GeometryObjectSpec(id: "Arc1", kind: .arc, parents: ["C1", "F2", "P_circ"], sector: "minor"),
                GeometryObjectSpec(id: "Ang1", kind: .angle, parents: ["F2", "M1", "P_circ"]),
                GeometryObjectSpec(id: "Poly1", kind: .polygon, parents: ["F1", "F2", "U1"]),
                GeometryObjectSpec(id: "Len1", kind: .length, label: "d", parents: ["F1", "F2"]),
                GeometryObjectSpec(id: "Eq1", kind: .equalMark, parents: ["F1", "M1"], markCount: 2)
            ],
            initialState: GeometryInitialState(drivers: ["tLine": 1.5, "tSeg": 1.8, "hIso": 3.5])
        )

        let eval = try GeometryEvaluator.evaluateInitial(spec: spec).get()
        XCTAssertEqual(eval.point("P_line"), GeometryPoint2D(9.0, 0.0))
        // pointOnSegment 必须将超出 1 的参数钳位到端点 F2(6, 0)
        XCTAssertEqual(eval.point("P_seg"), GeometryPoint2D(6.0, 0.0))
        XCTAssertEqual(eval.point("X1"), GeometryPoint2D(3.0, 4.0))
        let xcc = try XCTUnwrap(eval.point("X_cc"))
        XCTAssertEqual(xcc.x, 4.5, accuracy: 1e-6)
        XCTAssertEqual(abs(xcc.y), sqrt(6.75), accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(eval.angleDegrees("Ang1")), 60.0, accuracy: 1e-3)
        XCTAssertTrue(eval.invalidatedGivenIDs.isEmpty)

        // 静态回退 SVG 必须 100% 通过严格安全白名单净化且保留核心几何图元
        let rawSVG = GeometryStaticSVGRenderer.renderSVG(evaluation: eval)
        let sanitized = AIMathCardRenderer.sanitizeSVGMarkup(rawSVG)
        XCTAssertFalse(sanitized.isEmpty)
        XCTAssertTrue(sanitized.contains("<polygon"))
        XCTAssertTrue(sanitized.contains("<circle"))
        XCTAssertTrue(sanitized.contains("<path"))
        XCTAssertTrue(sanitized.contains("<line"))
        XCTAssertTrue(sanitized.contains("<text"))
        XCTAssertFalse(sanitized.lowercased().contains("<script"))
    }

    // MARK: - 测试构造辅助

    private func makeParallelLinesTransversalSpec(initialAngleDeg: Double) -> GeometrySpec {
        GeometrySpec(
            schemaVersion: 1,
            sceneID: "parallel_transversal_1",
            space: .mathXY,
            title: "平行线与截线",
            givens: [
                GeometryGiven(id: "g_par", relation: .parallel, lines: [["L1_A", "L1_B"], ["L2_A", "L2_B"]])
            ],
            goal: GeometryGoal(relation: .supplementaryAngles, angles: [["ang_acute"], ["ang_supp"]]),
            objects: [
                GeometryObjectSpec(id: "L1_A", kind: .fixedPoint, xy: GeometryPoint2D(0, 52)),
                GeometryObjectSpec(id: "L1_B", kind: .fixedPoint, xy: GeometryPoint2D(320, 52)),
                GeometryObjectSpec(id: "L2_A", kind: .fixedPoint, xy: GeometryPoint2D(0, 128)),
                GeometryObjectSpec(id: "L2_B", kind: .fixedPoint, xy: GeometryPoint2D(320, 128)),
                GeometryObjectSpec(id: "O", kind: .fixedPoint, xy: GeometryPoint2D(160, 90)),
                GeometryObjectSpec(id: "L1", kind: .line, parents: ["L1_A", "L1_B"]),
                GeometryObjectSpec(id: "L2", kind: .line, parents: ["L2_A", "L2_B"]),
                GeometryObjectSpec(id: "T", kind: .line, parents: ["O"], driver: "angleDeg"),
                GeometryObjectSpec(id: "P", kind: .intersection, parents: ["T", "L1"]),
                GeometryObjectSpec(id: "Q", kind: .intersection, parents: ["T", "L2"]),
                GeometryObjectSpec(id: "ang_acute", kind: .angle, parents: ["L1_B", "P", "Q"], sector: "interior"),
                GeometryObjectSpec(id: "ang_supp", kind: .angle, parents: ["L2_B", "Q", "P"], sector: "interior")
            ],
            initialState: GeometryInitialState(
                drivers: ["angleDeg": initialAngleDeg],
                viewport: GeometryViewport(minX: 0, maxX: 320, minY: 0, maxY: 180)
            ),
            limits: [
                "angleDeg": GeometryDriverLimit(min: 25, max: 155, step: 1, unit: "deg")
            ],
            viewport: GeometryViewport(minX: 0, maxX: 320, minY: 0, maxY: 180)
        )
    }
}
