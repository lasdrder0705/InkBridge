import Foundation
import Testing
@testable import InkBridgeKit

@Suite("拍题重建可单独引用的题面图元")
struct LessonDiagramReconstructionTests {
    private let question = "如图48-1所示，已知椭圆 x²/25 + y²/9=1 的焦点分别为 F₁ 和 F₂，经过左焦点 F₁ 的直线与椭圆相交于 A,B 两点，则△ABF₂ 的周长为____。"

    private func scene(_ step: LessonStep) throws -> LessonSceneIndex {
        var state = LessonState(source: .blank())
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(
            identity: state.identity, stepIndex: 0, step: step, baseRevision: 0))
        let accepted = try #require(state.plan.steps.first)
        LessonReducer.applyPlaybackProgress(state: &state, step: accepted, stepProgress: 1,
            opProgresses: Array(repeating: 1, count: accepted.ops.count))
        return LessonReducer.buildSceneIndex(from: state)
    }

    private func verify(_ step: LessonStep, aspect: Double, through: String, other: String,
                        from a: String, to b: String) throws -> LessonSceneIndex {
        let index = try scene(step)
        let ellipse = try #require(index.objects.values.first { $0.kind == .ring })
        let center = try #require(ellipse.geometry.points.first)
        let rx = try #require(ellipse.geometry.rx), ry = try #require(ellipse.geometry.ry)
        #expect(abs(rx / ry - aspect) < 1e-8)
        let f = try #require(index.point(named: through)), g = try #require(index.point(named: other))
        let p = try #require(index.point(named: a)), q = try #require(index.point(named: b))
        #expect(((f + g) * 0.5).distance(to: center) < 1e-6)
        #expect(abs(f.distance(to: center) - sqrt(abs(rx * rx - ry * ry))) < 1e-6)
        #expect(LessonReferenceResolver.pointLiesOnSegment(f, segStart: p, segEnd: q, tol: 1e-6))
        for vertex in [p, q] {
            let x = (vertex.x - center.x) / rx, y = (vertex.y - center.y) / ry
            #expect(abs(x * x + y * y - 1) < 1e-8)
            #expect(abs(vertex.distance(to: f) + vertex.distance(to: g) - 2 * max(rx, ry)) < 1e-6)
        }
        for (kind, names): (LessonReferenceKind, [String]) in [
            (.point, [through]), (.segment, [a, through]), (.segment, [b, other]),
            (.angle, [a, other, b]), (.polygon, [a, b, other])
        ] {
            let ref = LessonReference(key: names.joined(), label: names.joined(), kind: kind, pointNames: names)
            #expect(LessonReferenceResolver.resolve(ref, in: index)?.certainty == .exact)
        }
        return index
    }

    @Test("空草图也能按标准方程还原两焦点、弦和三角形，讲解可高亮弦的一部分与整个三角形")
    func firstQuestion() throws {
        let draft = LessonStep(say: "", problemText: question)
        let step = LessonDiagramReconstruction.rebuild(draft, statement: question)
        let index = try verify(step, aspect: 5.0 / 3, through: "F₁", other: "F_2", from: "A", to: "B")
        let f1 = try #require(index.point(named: "F1")), f2 = try #require(index.point(named: "F2"))
        #expect(f1.x < f2.x && f1.y == f2.y)
        #expect(index.objects.values.filter { $0.kind == .arrow }.count == 2)
        #expect(index.objects.values.filter { $0.kind == .line }.count == 3)
        #expect(index.objects.values.filter { $0.kind == .point }.count == 5)
        let center = try #require(index.point(named: "O"))
        #expect(center.distance(to: (f1 + f2) * 0.5) < 1e-6)
        #expect(Set(index.objects.values.compactMap(\.geometry.text)) == Set(["x", "y"]))
        #expect(step.problemText == question && step.line.isEmpty && step.say.isEmpty)
        #expect(step.ops.count == LessonDiagramReconstruction.rebuild(step, statement: question).ops.count)
    }

    @Test("竖轴、交换字母、右焦点和带小数的 LaTeX 分式")
    func otherOrientations() throws {
        let vertical = #"已知椭圆 \dfrac{y^{2}}{64}+\frac{x^2}{16}=1 的焦点为 U 和 V，过下焦点 V 的直线交椭圆于 M、N，求 \triangle MNU 的面积。"#
        let one = LessonDiagramReconstruction.rebuild(LessonStep(say: ""), statement: vertical)
        let index = try verify(one, aspect: 0.5, through: "V", other: "U", from: "M", to: "N")
        let u = try #require(index.point(named: "U")), v = try #require(index.point(named: "V"))
        #expect(v.y > u.y && v.x == u.x)
        let right = #"椭圆 x^2/6.25+y^2/2.25=1 的左右焦点分别为 G_{1}、G_{2}，过右焦点G_2的直线斜率为-2，交于P,Q两点，求三角形G₁PQ的周长。"#
        let two = LessonDiagramReconstruction.rebuild(LessonStep(say: ""), statement: right)
        let other = try verify(two, aspect: 2.5 / 1.5, through: "G2", other: "G1", from: "P", to: "Q")
        let p = try #require(other.point(named: "P")), q = try #require(other.point(named: "Q"))
        #expect(abs((p.y - q.y) / (p.x - q.x) - 2) < 1e-8)
    }

    @Test("修正焦点和不准的弦端，保留草图的中心、弦倾向、边样式和对象身份")
    func repairDraft() throws {
        let c = LessonPoint(x: 280, y: 279)
        let draft = LessonStep(say: "", ops: [
            .init(objectID: "ell", op: .ring(center: .named("O"), rx: 171, ry: 142, color: .defaultBlue, dashed: false)),
            .init(objectID: "chord", op: .line(from: .named("B"), to: .named("A"), color: .init(token: .red), dashed: true)),
            .init(op: .point(name: "F1", at: .coordinate(c), color: nil, dx: 5, dy: -20))
        ], anchors: [
            .init(name: "O", point: c), .init(name: "F1", point: c), .init(name: "F2", point: c),
            .init(name: "A", point: .init(x: 101, y: 190)), .init(name: "B", point: .init(x: 220, y: 309))
        ])
        let step = LessonDiagramReconstruction.rebuild(draft, statement: question)
        let index = try verify(step, aspect: 5.0 / 3, through: "F1", other: "F2", from: "A", to: "B")
        let a = try #require(index.point(named: "A")), b = try #require(index.point(named: "B"))
        #expect(a.y < b.y && abs((b.y - a.y) / (b.x - a.x) - 1) < 1e-8)
        #expect(index.objects["ell"]?.geometry.points.first == c)
        #expect(index.objects["chord"]?.style.dashed == true)
        #expect(index.objects.values.filter { $0.localName == "F1" && $0.kind == .point }.count == 1)
        #expect(index.objects.values.filter { $0.kind == .line }.count == 3)
    }

    @Test("无方程可沿用唯一明确椭圆，不从双曲线、圆或空信息猜椭圆")
    func fallbackRequiresEvidence() throws {
        let plain = "椭圆的焦点为P和Q，过左焦点P的直线与椭圆相交于M、N，求△MNQ的面积。"
        let blank = LessonStep(say: "")
        #expect(LessonDiagramReconstruction.rebuild(blank, statement: plain) == blank)
        let draft = LessonStep(say: "", ops: [
            .init(op: .ring(center: .coordinate(.init(x: 254, y: 244)), rx: 150, ry: 88, color: nil, dashed: false))
        ])
        let repaired = LessonDiagramReconstruction.rebuild(draft, statement: plain)
        _ = try verify(repaired, aspect: 150.0 / 88, through: "P", other: "Q", from: "M", to: "N")
        for formula in ["x²/4-y²/9=1", "x²/4+y²/4=1", "(x-3)²/25+y²/9=1", "x²/0+y²/9=1"] {
            let malformed = plain.replacingOccurrences(of: "椭圆的焦点", with: "椭圆\(formula)的焦点")
            #expect(LessonDiagramReconstruction.rebuild(draft, statement: malformed) == draft)
        }
    }

    @Test("一般题面仅补缺边和可确定的圆，保留已有标签，不臆造对角线、半径或点名")
    func simpleGeometry() throws {
        let draft = LessonStep(say: "", ops: [
            .init(op: .line(from: .named("D"), to: .named("A"), color: .defaultBlue, dashed: false)),
            .init(op: .text(at: .coordinate(.init(x: 95, y: 94)), text: "A", color: nil, size: 16))
        ], anchors: [
            .init(name: "A", point: .init(x: 110, y: 106)), .init(name: "B", point: .init(x: 390, y: 106)),
            .init(name: "C", point: .init(x: 390, y: 386)), .init(name: "D", point: .init(x: 110, y: 386)),
            .init(name: "O", point: .init(x: 250, y: 246)), .init(name: "unused", point: .zero)
        ])
        let step = LessonDiagramReconstruction.rebuild(draft, statement: "在正方形ABCD中，点A在圆O上。")
        #expect(step.ops.filter { $0.op.kind == .line }.count == 4)
        #expect(step.ops.filter { $0.op.kind == .circle }.count == 1)
        let labels = step.ops.compactMap { item -> String? in
            if case .point(let name, _, _, _, _) = item.op { return name }
            return nil
        }
        #expect(Set(labels) == Set(["B", "C", "D", "O"]))
        let index = try scene(step)
        #expect(index.circles.first?.center == LessonPoint(x: 250, y: 246))
        let missing = LessonDiagramReconstruction.rebuild(draft, statement: "圆O与三角形AXZ的关系是什么？")
        #expect(!missing.ops.contains { $0.op.kind == .circle })
        #expect(missing.ops.filter { $0.op.kind == .line }.count == 1)
        let construction = LessonDiagramReconstruction.rebuild(draft, statement:
            "在正方形ABCD中，连接AC，不连接BD，以O为圆心、OA为半径画圆。")
        #expect(construction.ops.filter { $0.op.kind == .line }.count == 5)
        #expect(construction.ops.filter { $0.op.kind == .circle }.count == 1)
    }

    @Test("两焦点分散在题干中时仅按明确点名连线")
    func separateFoci() throws {
        let source = "椭圆x²/16+y²/4=1，经过左焦点M的直线交椭圆于D和E，另一焦点为N，求△DEN的面积。"
        let step = LessonDiagramReconstruction.rebuild(LessonStep(say: ""), statement: source)
        _ = try verify(step, aspect: 2, through: "M", other: "N", from: "D", to: "E")
        let ambiguous = "椭圆x²/16+y²/4=1，经过左焦点P4的直线交椭圆于D和E，求△DEP5的面积。"
        #expect(LessonDiagramReconstruction.rebuild(LessonStep(say: ""), statement: ambiguous).ops.isEmpty)
    }
}
