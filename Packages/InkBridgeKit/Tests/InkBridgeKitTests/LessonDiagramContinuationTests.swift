import Foundation
import Testing
@testable import InkBridgeKit

@Suite("沿用已有椭圆逐拍补图")
struct LessonDiagramContinuationTests {
    private let center = LessonPoint(x: 252, y: 242)

    private func original(vertical: Bool = false, showOB: Bool = true) -> LessonState {
        var state = LessonState()
        state.problemText = "椭圆离心率为3/5，短轴顶点为(0,-8)。"
        let b = center + (vertical ? LessonPoint(x: 136, y: 0) : LessonPoint(x: 0, y: 136))
        state.visiblePoints = ["O": center, "B": b]
        state.originalPoints = state.visiblePoints
        state.readOnlyPointNames = ["O", "B"]
        func object(_ id: String, _ kind: LessonOpKind, _ geometry: LessonObjectGeometry) {
            state.objects[id] = LessonObject(objectID: id, origin: .problem, kind: kind,
                geometry: geometry, visibleFraction: 1, status: .completed)
            state.objectOrder.append(id)
        }
        object("ellipse", .ring, .init(points: [center], rx: vertical ? 136 : 170, ry: vertical ? 170 : 136))
        object("x", .arrow, .init(points: [.init(x: 35, y: center.y), .init(x: 505, y: center.y)]))
        object("y", .arrow, .init(points: [.init(x: center.x, y: 495), .init(x: center.x, y: 35)]))
        if showOB { object("OB", .line, .init(points: [center, b])) }
        return state
    }

    private func play(_ step: LessonStep, in state: inout LessonState) throws {
        _ = try LessonStepNormalizer.validateStepAgainstScene(
            step, knownPoints: state.visiblePoints, readOnlyPointNames: state.readOnlyPointNames,
            existingObjects: state.objects, baseRevision: state.sceneRevision, expectedRevision: state.sceneRevision).get()
        LessonReducer.applyPlaybackProgress(state: &state, step: step, stepProgress: 1,
            opProgresses: Array(repeating: 1, count: step.ops.count))
        state.currentStepIndex += 1
    }

    @Test("实际四拍追问先画三角形、再标角，后两拍公式与口播均不重画")
    func followUp() throws {
        var state = original()
        let opening = LessonStep(say: "你说的应该是椭圆里常用的焦点三角形面积公式。它指的是点 P 和两个焦点 F 一、F 二围成的三角形。",
                                 line: "焦点三角形：△PF₁F₂")
        let first = LessonDiagramContinuation.augment(opening, in: state)
        #expect(first.say == opening.say && first.line == opening.line)
        #expect(first.ops.filter { $0.op.kind == .line }.count == 3)
        #expect(first.ops.filter { $0.op.kind == .point }.count == 3)
        #expect(!first.ops.contains { $0.op.kind == .arc || $0.op.kind == .ring || $0.op.kind == .text })
        #expect(state.visiblePoints["P"] == nil)
        try play(first, in: &state)
        let index = LessonReducer.buildSceneIndex(from: state)
        let f1 = try #require(index.point(named: "F₁"))
        let f2 = try #require(index.point(named: "F_2"))
        let p = try #require(index.point(named: "P"))
        #expect(f1 == LessonPoint(x: 150, y: 242))
        #expect(f2 == LessonPoint(x: 354, y: 242))
        #expect(abs(p.distance(to: f1) + p.distance(to: f2) - 340) < 1e-7)
        #expect(abs(p.y - center.y) > 1)
        for (kind, names): (LessonReferenceKind, [String]) in [
            (.segment, ["P", "F1"]), (.segment, ["P", "F2"]),
            (.angle, ["F1", "P", "F2"]), (.polygon, ["P", "F1", "F2"])
        ] {
            let label = names.joined()
            let ref = LessonReference(key: label, label: label, kind: kind, pointNames: names)
            #expect(LessonReferenceResolver.resolve(ref, in: index)?.certainty == .exact)
        }

        let angle = LessonStep(say: "设椭圆长半轴为 a，短半轴为 b，并且角 F 一 P F 二等于西塔。", line: "∠F₁PF₂ = θ")
        let second = LessonDiagramContinuation.augment(angle, in: state)
        #expect(second.ops.count == 1 && second.anchors.isEmpty)
        try play(second, in: &state)
        let arc = try #require(state.objects.values.first { $0.kind == .arc }?.geometry)
        #expect(arc.points.first == p)
        let start = try #require(arc.startDeg), end = try #require(arc.endDeg)
        #expect(abs(end - start) > 0 && abs(end - start) < 180)
        for (deg, focus) in [(start, f1), (end, f2)] {
            let vector = LessonPoint(x: cos(deg * .pi / 180), y: sin(deg * .pi / 180))
            #expect((p + vector * p.distance(to: focus)).distance(to: focus) < 1e-7)
        }
        for step in [angle, LessonStep(say: "", line: "S△PF₁F₂ = b²·tan(θ/2)"),
                     LessonStep(say: "再用余弦定理。", line: "mn = 2b²/(1 + cosθ)")] {
            #expect(LessonDiagramContinuation.augment(step, in: state) == step)
        }
    }

    @Test("竖椭圆沿用自选 Q 与反向编号的焦点，保留模型已经画的边")
    func reuseDraftAndQueuedGeometry() throws {
        var state = original(vertical: true)
        state.objectOrder = [] // 私有投影中的对象尚未进入公开顺序
        state.visiblePoints["F₁"] = .init(x: center.x, y: center.y + 102)
        let q = center + LessonPoint(x: 136 * 0.8, y: -170 * 0.6)
        let edge = LessonStepOperation(objectID: "kept", op: .line(from: .named("F1"), to: .named("Q"),
                                                                    color: .init(token: .red), dashed: true))
        let draft = LessonStep(say: "", line: #"\triangle QF_{1}F_{2}"#, ops: [edge], anchors: [.init(name: "Q", point: q)])
        let step = LessonDiagramContinuation.augment(draft, in: state)
        #expect(step.ops.first == edge)
        #expect(step.ops.filter { $0.op.kind == .line }.count == 3)
        #expect(step.anchors.first { $0.name == "Q" }?.point == q)
        #expect(!step.anchors.contains { $0.name == "P" || $0.name == "F1" })
        try play(step, in: &state)
        #expect(state.visiblePoints["F2"] == LessonPoint(x: center.x, y: center.y - 102))
    }

    @Test("独立讲椭圆面积只标半轴，沿用 OB，不擅自命名轴端")
    func semiaxes() throws {
        var state = original()
        let area = LessonStep(say: "椭圆本身的面积等于什么？", line: #"S=\pi ab"#)
        let first = LessonDiagramContinuation.augment(area, in: state)
        #expect(first.anchors.isEmpty && first.ops.count == 1)
        try play(first, in: &state)
        let axis = try #require(state.objects.values.first { $0.kind == .chain })
        #expect(axis.geometry.points == [center, center + LessonPoint(x: 170, y: 0)])
        #expect(LessonDiagramContinuation.augment(area, in: state) == area)
        let two = LessonDiagramContinuation.augment(.init(say: "", line: "S=πab"), in: original(showOB: false))
        #expect(two.ops.count == 2)
    }

    @Test("只收到三角形动作也能补点，泛指已有焦点三角形时不重复标名")
    func namedPolygonOnly() throws {
        var state = original()
        let polygon = LessonStepOperation(op: .poly(points: [.named("Q"), .named("F1"), .named("F2")],
                                                    color: .defaultBlue, dashed: false))
        let step = LessonDiagramContinuation.augment(.init(say: "连接这三个点。", ops: [polygon]), in: state)
        #expect(step.ops.first == polygon)
        #expect(Set(step.anchors.map(\.name)) == Set(["Q", "F1", "F2"]))
        #expect(!step.ops.contains { $0.op.kind == .line })
        try play(step, in: &state)
        let next = LessonStep(say: "看这个焦点三角形。")
        #expect(LessonDiagramContinuation.augment(next, in: state) == next)
    }

    @Test("旧题干、定义、预告、冲突点及多椭圆都不触发任意补画")
    func abstain() {
        var state = original()
        let request = LessonStep(say: "在图上看焦点三角形。", line: "△PF₁F₂")
        for step in [
            LessonStep(say: "复习椭圆的定义。", line: "|PF₁| + |PF₂| = 2a"),
            LessonStep(say: "先看离心率，下一步再讲焦点三角形。"),
            LessonStep(say: "先看长半轴和短半轴。", problemText: "求△PF₁F₂的面积。"),
            LessonStep(say: "求三角形ABC的面积。"), LessonStep(say: "讨论双曲线的焦点三角形。")
        ] {
            #expect(LessonDiagramContinuation.augment(step, in: state) == step)
        }
        #expect(LessonDiagramContinuation.augment(request, in: LessonState()) == request)
        state.visiblePoints["P"] = center
        #expect(LessonDiagramContinuation.augment(request, in: state) == request)
        state.visiblePoints["P"] = nil
        state.objects["second"] = LessonObject(objectID: "second", kind: .ring,
            geometry: .init(points: [center], rx: 98, ry: 50), visibleFraction: 1, status: .completed)
        #expect(LessonDiagramContinuation.augment(request, in: state) == request)
    }
}
