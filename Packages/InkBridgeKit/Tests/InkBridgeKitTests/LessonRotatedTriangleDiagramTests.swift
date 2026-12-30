import Foundation
import Testing
@testable import InkBridgeKit

@Suite("按已知条件校正旋转三角板")
struct LessonRotatedTriangleDiagramTests {
    private let statement = "已知 Rt△ABC 中，∠ACB=90°，CA=CB=4，另有一块等腰直角三角板的直角顶点放在 C 处，CP=CQ=2，将三角板 CPQ 绕点 C 旋转（保持点 P 在△ABC 内部），连接 AP、BP、BQ.（1）如图 1 求证：AP=BQ；（2）如图 2 当三角板 CPQ 绕点 C 旋转到点 A、P、Q 在同一直线时，求 AP 长."
    private let original: [String: LessonPoint] = [
        "A": .init(x: 40, y: 440), "B": .init(x: 250, y: 440), "C": .init(x: 145, y: 230),
        "P": .init(x: 135, y: 365), "Q": .init(x: 225, y: 265),
        "A2": .init(x: 300, y: 440), "B2": .init(x: 510, y: 440), "C2": .init(x: 405, y: 230),
        "P2": .init(x: 370, y: 367), "Q2": .init(x: 455, y: 280)
    ]

    private func verify(_ points: [String: LessonPoint], names: [String], ratio: Double, collinear: Bool) throws {
        let vertices = names.compactMap { points[$0] }
        try #require(vertices.count == 5)
        let a = vertices[0], b = vertices[1], c = vertices[2], p = vertices[3], q = vertices[4]
        func dot(_ x: LessonPoint, _ y: LessonPoint) -> Double { x.x * y.x + x.y * y.y }
        #expect(abs(dot(a - c, b - c)) < 1e-7)
        #expect(abs(dot(p - c, q - c)) < 1e-7)
        #expect(abs(a.distance(to: c) - b.distance(to: c)) < 1e-7)
        #expect(abs(p.distance(to: c) - q.distance(to: c)) < 1e-7)
        #expect(abs(p.distance(to: c) / a.distance(to: c) - ratio) < 1e-7)
        let u = dot(p - c, a - c), v = dot(p - c, b - c)
        #expect(u > 0 && v > 0 && u + v < dot(a - c, a - c))
        #expect(abs(a.distance(to: p) - b.distance(to: q)) < 1e-7)
        let gap = a.distance(to: p) + p.distance(to: q) - a.distance(to: q)
        #expect(collinear ? abs(gap) < 1e-7 : gap > 0.01)
    }

    @Test("录屏两组旧点保持底边和布局，只让图二的内点落在对应直线上")
    func capturedFigures() throws {
        let result = LessonRotatedTriangleDiagram.correctedPoints(statement: statement, points: original)
        #expect(result.keys == original.keys)
        for name in ["A", "B", "A2", "B2"] { #expect(result[name] == original[name]) }
        try verify(result, names: ["A", "B", "C", "P", "Q"], ratio: 0.5, collinear: false)
        try verify(result, names: ["A2", "B2", "C2", "P2", "Q2"], ratio: 0.5, collinear: true)
        #expect(LessonRotatedTriangleDiagram.correctedPoints(statement: statement, points: result) == result)
    }

    @Test("反转图号、更换字母及长短边比例后，约束随题干和图形方向旋转")
    func differentLabelsAndScale() throws {
        let text = #"△KLT中，\angle LTK=90^\circ，TK=TL=7.5厘米，∠MTN=90°，TM=TN=2.5厘米，将△TMN绕点T旋转，点M位于三角形KLT内部。如图一，K、M、N共线。如图三，旋转三角形。"#
        var renamed = ["Z": LessonPoint(x: 300, y: 270)]
        for (old, new) in zip(["A", "B", "C", "P", "Q"], ["K", "L", "T", "M", "N"]) {
            for (initial, suffix) in [("", ""), ("2", "_3")] {
                let point = try #require(original[old + initial])
                renamed[new + suffix] = .init(x: 548 - point.y, y: point.x)
            }
        }
        let result = LessonRotatedTriangleDiagram.correctedPoints(statement: text, points: renamed)
        try verify(result, names: ["K", "L", "T", "M", "N"], ratio: 1.0 / 3, collinear: true)
        try verify(result, names: ["K_3", "L_3", "T_3", "M_3", "N_3"], ratio: 1.0 / 3, collinear: false)
        #expect(result["Z"] == renamed["Z"])
    }

    @Test("缺少已知条件、数值矛盾或顶点不全时不改图")
    func missingOrContradictoryConstraints() {
        for (from, to) in [
            ("90°", "80°"), ("CP=CQ=2", "CP=2，CQ=1"), ("CP=CQ=2", "CP=CQ=5"),
            ("等腰直角三角板", "三角板"), ("放在 C 处", "放在 B 处"),
            ("绕点 C 旋转", "沿边移动"), ("在△ABC 内部", "在△ABC 外部")
        ] {
            let text = statement.replacingOccurrences(of: from, with: to)
            #expect(LessonRotatedTriangleDiagram.correctedPoints(statement: text, points: original) == original)
        }
        let fragment = original.filter { !$0.key.hasPrefix("P") }
        #expect(LessonRotatedTriangleDiagram.correctedPoints(statement: statement, points: fragment) == fragment)
    }
}
