import XCTest
@testable import InkBridgeKit

final class LessonDiagramMarksTests: XCTestCase {
    private typealias P = LessonPoint
    private let points: [String: P] = [
        "A": .init(x: 326, y: 82), "B": .init(x: 356, y: 270), "C": .init(x: 173, y: 460),
        "D": .init(x: 460, y: 226), "E": .init(x: 101, y: 377), "F": .init(x: 214, y: 82),
        "G": .init(x: 440, y: 82), "M": .init(x: 50, y: 270), "N": .init(x: 500, y: 270),
        "P": .init(x: 50, y: 460), "Q": .init(x: 500, y: 460)
    ]

    private func visual(_ name: String, _ text: String, _ path: [P]) -> LessonActiveSyncVisual {
        .init(id: name, beatID: 1, stepIndex: 0, op: .badgeTag, zone: .zoneVisual, points: path,
              targetText: name, contentText: text)
    }

    private func board() -> LessonState {
        var source = LessonSource(kind: .photoAttachment, summary: "")
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        state.originalPoints = points
        state.visiblePoints = points
        return state
    }

    private func measures(_ line: String) -> [LessonActiveSyncVisual] {
        let step = LessonDiagramCues.synchronize(.init(say: "把结果写在图上。", line: line), in: board())
        return step.syncActions.filter { $0.op == .badgeTag }.map {
            visual($0.target ?? "", $0.contentText ?? "", $0.resolvedPoints)
        }
    }

    func testParallelLinesAngleValuesHaveTheirOwnRaysAndNestedArcs() throws {
        let badges = measures("∠DBN = x，∠ECP = y，∠ABN = 5x，∠ACP = 5y，∠BEC = x+y")
        XCTAssertEqual(badges.compactMap(\.contentText), ["x", "y", "5x", "5y", "x+y"])
        let marks = LessonDiagramMark.resolve(badges)
        XCTAssertEqual(marks["∠DBN"]?.ink, .orange)
        XCTAssertNotEqual(marks["∠DBN"]?.ink, marks["∠ABN"]?.ink)
        XCTAssertNotEqual(marks["∠ECP"]?.ink, marks["∠ACP"]?.ink)
        var radii = [String: Double]()
        for name in ["∠DBN", "∠ECP", "∠ABN", "∠ACP", "∠BEC"] {
            let p = name.dropFirst().compactMap { points[String($0)] }
            guard case .angle(let arc) = marks[name]?.shape else { return XCTFail(name) }
            radii[name] = arc.radius
            XCTAssertEqual(arc.vertex, p[1])
            for i in 0...40 {
                XCTAssertEqual(arc.point(Double(i) / 40).distance(to: p[1]), arc.radius, accuracy: 1e-8)
            }
            for (fraction, end) in [(0.0, p[0]), (1.0, p[2])] {
                let projected = p[1] + (end - p[1]) * (arc.radius / end.distance(to: p[1]))
                XCTAssertLessThan(arc.point(fraction).distance(to: projected), 0.001)
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(radii["∠ABN"]), try XCTUnwrap(radii["∠DBN"]))
        XCTAssertGreaterThan(try XCTUnwrap(radii["∠ACP"]), try XCTUnwrap(radii["∠ECP"]))
    }

    func testAdjacentWrittenEquationsKeepValuesAndOffsets() throws {
        let text = "🎯 ∠GAB = 180°−5x ∠FAC = 180°−5y"
        let facts = LessonDiagramMeasurements.facts(in: text)
        XCTAssertEqual(facts.map(\.target), ["∠GAB", "∠FAC"])
        XCTAssertEqual(facts.map(\.value), ["180°−5x", "180°−5y"])
        XCTAssertEqual(facts.map(\.utf16Offset), ["x","y"].map { (text as NSString).range(of: $0).location })
        XCTAssertEqual(LessonDiagramMeasurements.facts(in: "AB = BC = 4 CD = 5").map(\.value), ["4", "4", "5"])
        XCTAssertTrue(LessonDiagramMeasurements.facts(in: "2 AB = 8，AB + BC = 7").isEmpty)
    }

    func testHistoryRebindsOldVertexLabelsAndCombinesUpdatedResults() throws {
        let labels = points.map { PlacedVertexLabel(name: $0.key, vertex: $0.value, labelCenter: $0.value,
                                                     box: .init(x: 0, y: 0, width: 20, height: 24)) }
        let e = try XCTUnwrap(points["E"])
        let old = visual("∠BEC", "x+y", [.zero, e])
        var bracket = visual("∠CEB", "46°", [.zero, .zero])
        bracket.op = .arcLabel
        var row = bracket
        row.id = "row"
        row.targetText = "row_1(x:0->50%)"
        let raw = LessonPresentationSnapshot(lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
              visibleVertexLabels: labels, activeSyncVisuals: [old, bracket, row])
        let prepared = LessonDiagramMark.preparing(raw)
        XCTAssertEqual(raw.activeSyncVisuals.count, 3)
        XCTAssertEqual(prepared.activeSyncVisuals.count, 2)
        let revised = try XCTUnwrap(prepared.activeSyncVisuals.first)
        XCTAssertEqual(revised.contentText, "46°")
        XCTAssertEqual(LessonAngleMark(revised)?.vertex, e)
        XCTAssertEqual(prepared.activeSyncVisuals.last, row)
        XCTAssertEqual(LessonDiagramMark.preparing(prepared), prepared)
    }

    func testShortSampledAngleNearRaysIsSmoothedAndNeverDoubled() throws {
        let a = P(x: 100, y: 24), b = P(x: 100, y: 150), c = P(x: 260, y: 150)
        func shape(_ id: String, _ kind: LessonOpKind, _ path: [P], names: [String?] = []) -> LessonObject {
            .init(objectID: id, origin: .problem, kind: kind,
                  geometry: .init(points: path, vertexNames: names), visibleFraction: 1, status: .completed)
        }
        let sample = shape("angle", .chain, [.init(x: 100, y: 128), .init(x: 116, y: 134), .init(x: 122, y: 150)])
        let right = shape("right", .right, [.init(x: 100,y: 135), .init(x: 115,y: 135), .init(x: 115,y: 150)])
        let other = shape("other", .chain, [a, c, b])
        let text = shape("number", .text, [.init(x: 122, y: 125)])
        var raw = LessonPresentationSnapshot(lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
              visibleObjects: [shape("AB", .line, [a,b], names:["A","B"]), shape("BC", .line, [b,c], names:["B","C"]),
                               sample, right, other, text])
        raw.visibleObjects[5].geometry.text = "90°"
        let before = LessonDiagramMark.preparing(raw)
        XCTAssertEqual(before.visibleObjects[2].kind, .arc)
        XCTAssertEqual(before.visibleObjects[2].geometry.points, [b])
        XCTAssertEqual(before.visibleObjects[3], right)
        XCTAssertEqual(before.visibleObjects[4], other)
        raw.activeSyncVisuals = [visual("∠ABC", "90°", [.init(x: 123,y: 127), b, a, c])]
        let after = LessonDiagramMark.preparing(raw)
        XCTAssertEqual(after.visibleObjects.map(\.objectID), ["AB","BC","right","other"])
        XCTAssertEqual(raw.visibleObjects[2], sample)
        raw.photoLayout = nil
        XCTAssertEqual(LessonDiagramMark.preparing(raw), raw)
    }

    func testAreaAndLengthRetainTheirGeometryAndSeparateInks() throws {
        let badges = measures("AB=8，三角形ABC的面积为36平方厘米")
        let marks = LessonDiagramMark.resolve(badges)
        let a = try XCTUnwrap(points["A"]), b = try XCTUnwrap(points["B"]), c = try XCTUnwrap(points["C"])
        XCTAssertEqual(marks["AB"]?.shape, .segment(a, b))
        XCTAssertEqual(marks["△ABC"]?.shape, .region([a,b,c,a]))
        XCTAssertNotEqual(marks["AB"]?.ink, marks["△ABC"]?.ink)
    }

    func testLineFragmentsAndPointAnnotationGiveWayToTheAngleWithoutErasingUserInk() throws {
        let center = P(x: 110, y: 150)
        let a = P(x: 110, y: 0), b = P(x: 240, y: 150)
        let start = P(x: 110, y: 128), mid = P(x: 126, y: 134), end = P(x: 132, y: 150)
        func line(_ id: String, _ from: P, _ to: P, _ origin: LessonObjectOrigin = .aiTemporary) -> LessonObject {
            .init(objectID: id, origin: origin, kind: .line, geometry: .init(points: [from, to]),
                  visibleFraction: 1, status: .completed)
        }
        let input = LessonPresentationSnapshot(lessonID: UUID(), sceneRevision: 0, photoLayout: .vectorBoard,
            visibleObjects: [line("one",start,mid), line("two",mid,end), line("pencil",mid,end,.user),
                             line("separate",P(x: 110,y: 122),P(x: 118,y: 125))],
            activeSyncVisuals: [visual("B", "α", [center]), visual("∠ABC", "α", [mid,center,a,b])])
        let frame = LessonDiagramMark.preparing(input)
        XCTAssertEqual(frame.visibleObjects.map(\.objectID), ["pencil","separate"])
        XCTAssertEqual(frame.activeSyncVisuals.map(\.targetText), ["∠ABC"])
    }

    func testArcCrossingAngleBranchCutUsesSmallSweepAndNoDormantBadges() throws {
        let vertex = P(x: 200, y: 210)
        let a = P(x: 60, y: 200), b = P(x: 100, y: 220)
        let mark = try XCTUnwrap(LessonAngleMark(vertex: vertex, from: a, to: b))
        XCTAssertLessThan(abs(mark.sweep), 0.18)
        XCTAssertLessThan(mark.point(0.5).x, vertex.x)
        XCTAssertNil(LessonAngleMark(vertex: vertex, from: vertex, to: b))
        XCTAssertNil(LessonAngleMark(vertex: vertex, from: a, to: vertex + (vertex - a)))
        var hidden = visual("∠KLM", "60°", [.zero,vertex,a,b])
        hidden.progress = 0
        XCTAssertTrue(LessonDiagramMark.resolve([hidden]).isEmpty)
    }

    func testSameVertexFiveAnglesUseOrangeFirstFiveInksAndConcentricOrderRegardlessOfInputOrder() throws {
        let vertex = P(x: 260, y: 260)
        let rays: [P] = [0.0, 0.28, 0.62, 1.05, 1.55, 2.15].map { theta in
            vertex + P(x: cos(theta) * 180, y: sin(theta) * 180)
        }
        // 故意先给大角再给小角，验证同心分层仍严格满足小角在内、大角在外且首角橙色优先 5 色无冲突。
        let specs: [(String, String, P, P)] = [
            ("∠A5", "5x", rays[0], rays[5]),
            ("∠A4", "4x", rays[0], rays[4]),
            ("∠A3", "3x", rays[0], rays[3]),
            ("∠A2", "2x", rays[0], rays[2]),
            ("∠A1", "x", rays[0], rays[1])
        ]
        let badges = specs.map { visual($0.0, $0.1, [vertex, vertex, $0.2, $0.3]) }
        let marks = LessonDiagramMark.resolve(badges)
        XCTAssertEqual(
            specs.compactMap { marks[$0.0]?.ink },
            [.orange, .teal, .violet, .rose, .blue]
        )
        let radii = ["∠A1", "∠A2", "∠A3", "∠A4", "∠A5"].map { id -> Double in
            guard case .angle(let arc) = marks[id]?.shape else {
                XCTFail("缺少角弧 \(id)")
                return 0
            }
            return arc.radius
        }
        for pair in zip(radii, radii.dropFirst()) {
            XCTAssertLessThan(pair.0, pair.1, "同顶点多角应按小角在内、大角在外同心分层")
        }
    }

    func testRealIpadHistoryDriftedOrangeChainsAndConcaveDoubleArcsAreSmoothedOrHiddenWhilePreservingParallelArrowsAndRightAngle() throws {
        // 还原真机历史 F8911F44-F8F2-4E57-BAFE-57565E319668 真实几何坐标
        let pts: [String: P] = [
            "A": .init(x: 300, y: 70), "B": .init(x: 345, y: 285), "C": .init(x: 185, y: 470),
            "D": .init(x: 485, y: 200), "E": .init(x: 95, y: 420),
            "M": .init(x: 35, y: 285), "N": .init(x: 505, y: 285),
            "P": .init(x: 35, y: 470), "Q": .init(x: 505, y: 470),
            "R": .init(x: 35, y: 120)
        ]
        func line(_ id: String, _ a: String, _ b: String) -> LessonObject {
            .init(objectID: id, origin: .problem, kind: .line,
                  geometry: .init(points: [pts[a]!, pts[b]!], vertexNames: [a, b]),
                  visibleFraction: 1, status: .completed)
        }
        func chain(_ id: String, _ path: [P], origin: LessonObjectOrigin = .problem, color: String = "#E9652B") -> LessonObject {
            .init(objectID: id, origin: origin, kind: .chain,
                  geometry: .init(points: path),
                  style: .init(colorHex: color), visibleFraction: 1, status: .completed)
        }
        let op2 = chain("op2", [.init(x: 115, y: 280), .init(x: 125, y: 285), .init(x: 115, y: 290)], color: "#101727")
        let op3 = chain("op3", [.init(x: 420, y: 465), .init(x: 430, y: 470), .init(x: 420, y: 475)], color: "#101727")
        let op8 = chain("op8", [.init(x: 279, y: 100), .init(x: 289, y: 103), .init(x: 301, y: 99)], color: "#315FE7")
        let op10 = chain("op10", [.init(x: 335, y: 254), .init(x: 348, y: 258), .init(x: 361, y: 265), .init(x: 367, y: 276)])
        let op11 = chain("op11", [.init(x: 369, y: 280), .init(x: 375, y: 271), .init(x: 382, y: 265), .init(x: 391, y: 260)])
        let op12 = chain("op12", [.init(x: 156, y: 465), .init(x: 159, y: 458), .init(x: 166, y: 454)], color: "#058267")
        let op13 = chain("op13", [.init(x: 117, y: 411), .init(x: 114, y: 419), .init(x: 117, y: 429)], color: "#DF4438")
        let op14 = chain("op14", [.init(x: 122, y: 413), .init(x: 119, y: 420), .init(x: 122, y: 427)], color: "#DF4438")
        // 直角方框 ∟（以 3 点 chain 形态位于 M(35,285) 处 RM⊥MN）以及用户手写折线均必须保护
        let rightSquare = chain("rightSquare", [.init(x: 35, y: 270), .init(x: 50, y: 270), .init(x: 50, y: 285)], color: "#101727")
        let userStroke = chain("userInk", [.init(x: 335, y: 254), .init(x: 348, y: 258), .init(x: 361, y: 265)], origin: .user)

        let baseObjects: [LessonObject] = [
            line("MN", "M", "N"), line("PQ", "P", "Q"), line("AC", "A", "C"),
            line("AB", "A", "B"), line("ED", "E", "D"), line("EC", "E", "C"), line("RM", "R", "M"),
            op2, op3, op8, op10, op11, op12, op13, op14, rightSquare, userStroke
        ]
        let vertexLabels = pts.map { PlacedVertexLabel(name: $0.key, vertex: $0.value, labelCenter: $0.value,
                                                       box: .init(x: 0, y: 0, width: 20, height: 24)) }

        // 1. 尚无任何数值角标时：op8/op10/op11/op12/op13/op14 全部平滑改写为 .arc，op13/op14 保持同心间距，op2/op3/rightSquare/userInk 保持原样
        let preBadge = LessonPresentationSnapshot(
            lessonID: UUID(), sceneRevision: 1, photoLayout: .vectorBoard,
            visibleObjects: baseObjects, visibleVertexLabels: vertexLabels
        )
        let smoothed = LessonDiagramMark.preparing(preBadge)
        let byID = Dictionary(uniqueKeysWithValues: smoothed.visibleObjects.map { ($0.objectID, $0) })
        for arcID in ["op8", "op10", "op11", "op12", "op13", "op14"] {
            let obj = try XCTUnwrap(byID[arcID], "应保留平滑后的 \(arcID)")
            XCTAssertEqual(obj.kind, .arc, "\(arcID) 应由折线平滑改写为圆弧")
            XCTAssertLessThanOrEqual(obj.geometry.radius ?? 999, 36, "\(arcID) 圆弧半径应受控")
        }
        let r13 = try XCTUnwrap(byID["op13"]?.geometry.radius)
        let r14 = try XCTUnwrap(byID["op14"]?.geometry.radius)
        XCTAssertGreaterThanOrEqual(abs(r14 - r13), 5.9, "∠E 双弧应保持清晰同心间距")
        XCTAssertEqual(byID["op2"]?.kind, .chain, "平行箭头 op2 不得误改")
        XCTAssertEqual(byID["op3"]?.kind, .chain, "平行箭头 op3 不得误改")
        XCTAssertEqual(byID["rightSquare"]?.kind, .chain, "90° 直角方框不得误转为圆弧")
        XCTAssertEqual(byID["userInk"]?.kind, .chain, "用户手写笔迹不得修改")
        XCTAssertEqual(LessonDiagramMark.preparing(smoothed), smoothed, "preparing 必须幂等")

        // 2. 活跃帧出现数值角标后：op8/op10/op11/op12/op13/op14 全部彻底隐藏，无橙色折线残留；op2/op3/rightSquare/userInk 完好
        var withBadges = preBadge
        withBadges.activeSyncVisuals = [
            visual("∠BAC", "α", [pts["A"]!, pts["A"]!, pts["B"]!, pts["C"]!]),
            visual("∠DBN", "x", [pts["B"]!, pts["B"]!, pts["D"]!, pts["N"]!]),
            visual("∠ABN", "5x", [pts["B"]!, pts["B"]!, pts["A"]!, pts["N"]!]),
            visual("∠ECP", "y", [pts["C"]!, pts["C"]!, pts["E"]!, pts["P"]!]),
            visual("∠BEC", "46°", [pts["E"]!, pts["E"]!, pts["B"]!, pts["C"]!]),
            visual("∠RMN", "90°", [pts["M"]!, pts["M"]!, pts["R"]!, pts["N"]!])
        ]
        let cleaned = LessonDiagramMark.preparing(withBadges)
        let remainingIDs = Set(cleaned.visibleObjects.map(\.objectID))
        for hiddenID in ["op8", "op10", "op11", "op12", "op13", "op14"] {
            XCTAssertFalse(remainingIDs.contains(hiddenID), "活跃角标出现后 \(hiddenID) 必须彻底隐藏")
        }
        XCTAssertTrue(remainingIDs.contains("op2"), "平行箭头 op2 必须保留")
        XCTAssertTrue(remainingIDs.contains("op3"), "平行箭头 op3 必须保留")
        XCTAssertTrue(remainingIDs.contains("rightSquare"), "90° 直角方框必须保留")
        XCTAssertTrue(remainingIDs.contains("userInk"), "用户手写笔迹必须保留")
    }
}
