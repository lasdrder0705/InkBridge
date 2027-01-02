import Foundation
import Testing
@testable import InkBridgeKit

@Suite("拍题条件、跨轮追问与历史回放")
struct LessonDiagramReplayTests {
    private typealias P = LessonPoint

    private func board(_ question: String, points: [String: P], ops: [LessonDrawOp]) throws -> LessonState {
        var source = LessonSource(kind: .photoAttachment, summary: question)
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        let draft = LessonStep(say: "", ops: ops.map { .init(op: $0) },
            anchors: points.map { LessonAnchorSpec(name: $0.key, point: $0.value) }, problemText: question)
        try #require(LessonPhotoBoard.install(draft, in: &state))
        return state
    }

    private func enqueue(_ step: LessonStep, in state: inout LessonState) throws -> LessonStep {
        let index = state.plan.steps.count
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(identity: state.identity,
            stepIndex: index, step: LessonPhotoBoard.align(step, to: state), baseRevision: state.activeTurnExpectedBaseRevision))
        try #require(state.plan.steps.count == index + 1)
        return state.plan.steps[index]
    }

    private func ellipse() throws -> LessonState {
        try board("已知椭圆的短轴顶点 B，求标准方程。", points: ["O": .init(x: 275,y: 275), "B": .init(x: 275,y: 395)],
                  ops: [.ring(center: .named("O"), rx: 175, ry: 120, color: nil, dashed: false),
                        .line(from: .named("O"), to: .named("B"), color: nil, dashed: false)])
    }

    @Test("追问传入矢量底图的真实半径，未讲到的线和已擦除轮廓不会泄露")
    func boardContext() throws {
        let state = try ellipse()
        var objects = Array(state.objects.values)
        for (i, status) in [LessonObjectStatus.queued, .erased, .pausedPartial].enumerated() {
            objects.append(.init(objectID: "hidden-\(i)", kind: .ring,
                geometry: .init(points: [.init(x: 30,y: 42)], rx: 91, ry: 19),
                visibleFraction: status == .pausedPartial ? 0.4 : 1, status: status))
        }
        let context = LessonPromptBuilder.buildContext(source: state.source, teachingStyle: .detailed,
            sceneRevision: 1, originalPoints: state.originalPoints, visiblePoints: state.visiblePoints,
            pointingAt: [], visibleObjects: objects, shownHistory: [], question: "再讲焦点三角形。")
        #expect(context.lastOps.count == 2)
        #expect(context.lastOps.first?.contains("ring center=(275.0,275.0) rx=175.0 ry=120.0") == true)
        #expect(!context.lastOps.contains { $0.contains("hidden-") })
        #expect(!context.objectIds.contains("hidden-0"))
        #expect(context.sourceImage == nil)
    }

    @Test("图2沿用同名点，引用第一问不切图，板书里的最终根式在写出后替换 x")
    func twoFigures() throws {
        let points: [String: P] = [
            "A": .init(x: 35,y: 420), "B": .init(x: 235,y: 420), "C": .init(x: 135,y: 320),
            "P": .init(x: 112,y: 380), "Q": .init(x: 195,y: 343),
            "A2": .init(x: 300,y: 420), "B2": .init(x: 500,y: 420), "C2": .init(x: 400,y: 320),
            "P2": .init(x: 360,y: 360), "Q2": .init(x: 420,y: 300)]
        let text = "∠ACB=90°，CA=CB=4，CP=CQ=2。（1）如图1，求证 AP=BQ；（2）如图2，求 AP。"
        var state = try board(text, points: points, ops: ["", "2"].map { suffix in
            .poly(points: ["A","C","B"].map { .named($0 + suffix) }, color: nil, dashed: false)
        })
        let initial = state.persistentSyncVisuals
        #expect(initial.count == 10)
        #expect(initial.filter { $0.contentText == "90°" }.count == 2)
        let first = try enqueue(.init(say: "先看AP。"), in: &state)
        #expect(first.syncActions.first?.resolvedPoints == [points["A"]!, points["P"]!])
        _ = try enqueue(.init(say: "第二问中，A、P、Q 共线。"), in: &state)
        let values = try enqueue(.init(say: "设 A P 等于 x，由第一问 B Q 也是 x，P Q 等于二倍根号二，所以 A Q 等于 x 加二倍根号二。",
            line: "BQ = x，PQ = 2√2，AQ = x + 2√2"), in: &state)
        #expect(values.syncActions.first { $0.op == .highlighterStroke }?.resolvedPoints == [points["A2"]!, points["P2"]!])
        #expect(values.syncActions.filter { $0.op == .badgeTag }.count == 4)
        let square = try enqueue(.init(say: "AB 的平方等于三十二。", line: "AB²=4²+4²=32"), in: &state)
        #expect(!square.syncActions.contains { $0.op == .badgeTag })
        let result = try enqueue(.init(say: "取正根就得到答案。", line: "(x+2√2)²+x²=32，AP=x=√14−√2"), in: &state)
        let marker = try #require(result.syncActions.first { $0.op == .badgeTag })
        #expect(marker.contentText == "√14−√2")
        #expect(marker.afterLineUTF16 == result.line.utf16.count)
        let plan = LessonTimelineEngine.planStep(result)
        let writtenCue = try #require(result.syncActions.first { $0.op == .highlighterStroke })
        #expect(writtenCue.resolvedPoints == [points["A2"]!, points["P2"]!])
        #expect((writtenCue.afterLineUTF16 ?? 0) == NSMaxRange((result.line as NSString).range(of: "AP")))
        let clickable = try #require(plan.references.first(where: { $0.label == "AP" }))
        #expect(clickable.directionPreservedPoints == ["A2", "P2"])
        let early = LessonTimelineEngine.frame(at: 0.01, plan: plan, step: result, sceneState: state)
        #expect(!early.presentationSnapshot.activeSyncVisuals.contains { $0.id == marker.id })
        let restored = LessonReducer.rebuildPersistentSyncVisuals(
            from: state.plan.steps, upToExclusive: 5, knownPoints: points, baseVisuals: initial)
        #expect(restored.filter { $0.points == marker.resolvedPoints }.map(\.contentText) == ["√14−√2"])
        let auxiliary = try enqueue(.init(say: "连接 AP 的中点与顶点 C。", ops: [
            .init(op: .line(from: .mid(.named("A"), .named("P")), to: .named("C"), color: nil, dashed: true))
        ]), in: &state)
        #expect(auxiliary.ops.first?.op == .line(from: .mid(.named("A2"), .named("P2")),
                                                 to: .named("C2"), color: nil, dashed: true))
    }

    @Test("保留同一条边已标明的长，后续反向的边名及代号不会盖掉它")
    func keepNumericMeasurement() {
        let a = P(x: 120, y: 200), b = P(x: 200, y: 200), mark = P(x: 160, y: 184)
        var notes = [LessonActiveSyncVisual(id: "known", beatID: 0, stepIndex: -1, op: .badgeTag,
            zone: .zoneVisual, points: [mark, a, b], targetText: "AB", contentText: "4")]
        var later = LessonActiveSyncVisual(id: "next", beatID: 1, stepIndex: 1, op: .badgeTag,
            zone: .zoneVisual, points: [mark, b, a], targetText: "BA", contentText: "x")
        LessonActiveSyncVisual.merge(later, into: &notes)
        #expect(notes.map(\.contentText) == ["4"])
        later.contentText = "√14−√2"
        LessonActiveSyncVisual.merge(later, into: &notes)
        #expect(notes.map(\.contentText) == ["√14−√2"])
    }

    @Test("重复的贝塞尔椭圆和短轴被合并，但不同椭圆、弧线和新辅助线仍可落笔")
    func duplicateCurve() throws {
        var state = try ellipse()
        let path = try LessonPathSanitizer.parseAndRebuild("M90 290 C90 150 470 150 470 290 C470 430 90 430 90 290").get()
        let curve = LessonDrawOp.path(commands: path.commands, canonicalData: path.canonicalData, closedPolygon: nil, color: nil, dashed: false)
        let duplicate = LessonStep(say: "画出椭圆的半轴。", ops: [
            .init(op: curve), .init(op: .line(from: .named("B"), to: .named("O"), color: nil, dashed: true)),
            .init(op: .line(from: .named("A1"), to: .named("A2"), color: nil, dashed: true))
        ], anchors: [.init(name: "A1", point: .init(x: 90,y: 290)), .init(name: "A2", point: .init(x: 470,y: 290))])
        let merged = try enqueue(duplicate, in: &state)
        #expect(merged.ops.map(\.op.kind) == [.line])
        #expect(merged.anchors.map(\.point) == [P(x: 100,y: 275), P(x: 450,y: 275)])
        let compare = LessonStep(say: "再画一个椭圆作比较。", ops: [.init(op: curve)])
        #expect(LessonDiagramReconciliation.align(compare, with: state) == compare)
        let partial = LessonStep(say: "只画上半弧。", ops: [.init(op: .path(commands: Array(path.commands.prefix(2)),
            canonicalData: "M90 290 C90 150 470 150 470 290", closedPolygon: nil, color: nil, dashed: false))])
        #expect(LessonDiagramReconciliation.align(partial, with: state) == partial)
    }

    @Test("旧记录未下发绘图指令，也能补三角形、角弧、旁注，重播不提前曝光后续图形")
    func historyWithNoDrawing() throws {
        var state = try ellipse()
        state.plan.steps = [
            .init(say: "焦点三角形是点 P 和两个焦点 F 一、F 二围成的三角形。", line: "焦点三角形：△PF₁F₂"),
            .init(say: "设角 F 一 P F 二等于西塔。", line: "∠F₁PF₂ = θ"),
            .init(say: "焦点三角形的面积公式是这个。", line: "S△PF₁F₂ = b²·tan(θ/2)"),
            .init(say: "根据余弦定理。", line: "mn = 2b²/(1+cosθ)")]
        state.currentStepIndex = 3
        state.shownHistory = state.plan.steps.map { .init(stepID: $0.stepID, say: $0.say, line: $0.line, percent: 100) }
        LessonReducer.restoreVectorBoard(in: &state, before: 4, migrateLegacy: true)
        #expect(Set(["P","F1","F2"]).isSubset(of: state.visiblePoints.keys))
        #expect(state.objects.values.filter { $0.kind == .ring }.count == 1)
        #expect(state.objects.values.filter { $0.kind == .arc }.count == 1)
        let badges = state.persistentSyncVisuals.filter { $0.op == .badgeTag }.compactMap(\.contentText)
        #expect(Set(["θ", "m", "n", "S=b²·tan(θ/2)"]).isSubset(of: badges))
        #expect(state.plan.steps[1].syncActions.contains { $0.target?.hasPrefix("∠") == true && $0.op == .highlighterStroke })
        LessonReducer.rewindVectorBoard(in: &state, to: 0)
        #expect(!state.visiblePoints.keys.contains("P"))
        #expect(state.objects.values.allSatisfy { $0.origin == .problem })
    }

    @Test("一般椭圆面积使用实际两条半轴，已有下半轴不另画一条，不混入焦点三角形")
    func ellipseArea() throws {
        var state = try ellipse()
        let area = try enqueue(.init(say: "椭圆的面积等于圆周率乘以两个半轴的长。", line: "S=πab"), in: &state)
        let tags = area.syncActions.filter { $0.op == .badgeTag }
        #expect(Set(tags.compactMap(\.contentText)) == ["S=πab", "a", "b"])
        #expect(tags.first { $0.contentText == "b" }?.resolvedPoints.last == state.originalPoints["B"])
        #expect(tags.first { $0.contentText == "a" }?.resolvedPoints.last == P(x: 450, y: 275))
        #expect(area.ops.map(\.op.kind) == [.chain])
        #expect(area.anchors.isEmpty)
        #expect(state.visiblePoints["P"] == nil)
        LessonReducer.restoreVectorBoard(in: &state, before: 1, migrateLegacy: true)
        #expect(state.objects.values.filter { $0.kind == .chain }.count == 1)
        #expect(Set(state.persistentSyncVisuals.compactMap(\.contentText)) == ["S=πab", "a", "b"])
    }

    @Test("分支和新轮均不混入同序号旧公式，返回主线能继续原板书")
    func isolateTurns() throws {
        var state = try ellipse()
        let old = LessonStep(say: "旧第四行", line: "a²=100")
        state.plan.steps = [old]
        state.shownHistory = [.init(stepID: old.stepID, say: old.say, line: old.line, percent: 75)]
        state.formulaDockItems = ["旧公式"]
        state.persistentSyncVisuals = [
            .init(id: "old-4", beatID: 4, stepIndex: 3, op: .writeFormulaTokens, zone: .zoneDerivation, contentText: old.line),
            .init(id: "known", beatID: 1, stepIndex: 0, op: .badgeTag, zone: .zoneVisual, contentText: "8")]
        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(question: "焦点三角形？", newTurnID: UUID(), isBranch: true))
        #expect(state.shownHistory.isEmpty && state.formulaDockItems.isEmpty)
        #expect(state.persistentSyncVisuals.map(\.id) == ["known"])
        _ = LessonReducer.reduce(state: &state, event: .returnToParentBranch)
        #expect(state.shownHistory.first?.line == old.line && state.formulaDockItems == ["旧公式"])
        #expect(state.persistentSyncVisuals.map(\.id) == ["old-4", "known"])
        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(question: "另一个公式", newTurnID: UUID(), isBranch: false))
        #expect(state.shownHistory.isEmpty && state.formulaDockItems.isEmpty && state.lastCheckpoint == nil)
        #expect(state.persistentSyncVisuals.map(\.id) == ["known"])
    }
}

extension LessonDiagramReplayTests {
    @Test("无几何的存档按平行条件和角比恢复可引用的图，换点名或比值也成立")
    func restoreEmptyParallelDiagram() throws {
        let sentence = "直线 UV∥XY，点 G 在 UV 上，点 H 在 XY 上，点 F、R 在 UV 上方，点 S 在射线 RG 的延长线上，位于 UV 与 XY 之间，连接 SH。∠FGR∶∠RGV=3∶1，∠FHS∶∠SHX=5∶1，若∠GFH=α，当α=42°时求∠S。"
        var source = LessonSource(kind: .photoAttachment, summary: sentence)
        source.photoLayout = .vectorBoard
        var state = LessonState(source: source)
        state.plan.steps = [LessonStep(say: "看角 FGR。", focus: [.init(target: "∠FGR")])]
        LessonReducer.restoreVectorBoard(in: &state, before: 1, migrateLegacy: false)
        let p = state.originalPoints
        try #require(p.count == 9)
        #expect(state.objects.values.filter { $0.kind == .line }.count == 6)
        #expect(p.values.allSatisfy { LessonRect.board550.contains($0) })
        func angle(_ a: String, _ b: String, _ c: String) -> Double {
            let u = p[a]! - p[b]!, v = p[c]! - p[b]!
            return atan2(abs(u.x * v.y - u.y * v.x), u.x * v.x + u.y * v.y) * 180 / .pi
        }
        #expect(abs(angle("F","G","R") / angle("R","G","V") - 3) < 1e-6)
        #expect(abs(angle("F","H","S") / angle("S","H","X") - 5) < 1e-6)
        #expect(abs(angle("G","F","H") - 42) < 1e-6)
        #expect(abs(angle("R","G","S") - 180) < 1e-6)
        #expect(p["G"]?.y == p["U"]?.y && p["H"]?.y == p["X"]?.y)
        let ids = state.objectOrder
        LessonReducer.restoreVectorBoard(in: &state, before: 1, migrateLegacy: false)
        #expect(state.objectOrder == ids)
        #expect(state.plan.steps[0].syncActions.contains { $0.target == "∠FGR" && !$0.resolvedPoints.isEmpty })
        #expect(LessonDiagramReconstruction.parallelRayOutline(statement: "直线 MN∥PQ，求图中角。") == nil)
        #expect(LessonDiagramReconstruction.parallelRayOutline(statement: sentence.replacingOccurrences(of: "射线RG", with: "射线GR").replacingOccurrences(of: "射线 RG", with: "射线 GR")) == nil)
    }
}
