import Foundation
import Testing
@testable import InkBridgeKit

@Suite("实时答疑绘图")
struct LessonDrawingTests {
    private func decode(_ json: String) throws -> LessonStep {
        var decoder = LessonStreamDecoder()
        let steps = decoder.append(text: json, final: true).compactMap { event -> LessonStep? in
            if case .stepValidated(_, let step) = event { return step }
            return nil
        }
        return try #require(steps.first)
    }

    private func enqueue(_ step: LessonStep, in state: inout LessonState) throws {
        let index = state.plan.steps.count
        _ = LessonReducer.reduce(state: &state, event: .stepReceived(
            identity: state.identity, stepIndex: index, step: step, baseRevision: state.activeTurnExpectedBaseRevision
        ))
        try #require(state.plan.steps.count == index + 1, "步骤被拒绝 \(state.renderingErrors)")
    }

    private func start(_ state: inout LessonState) {
        let clip = LessonVoiceClip(sayText: state.currentStep?.say ?? "", duration: 2)
        _ = LessonReducer.reduce(state: &state, event: .stepMediaPrepared(
            identity: state.identity, stepIndex: state.currentStepIndex, clip: clip
        ))
    }

    private func tick(_ state: inout LessonState, _ progress: [Double]) {
        let t = progress.last ?? 1
        _ = LessonReducer.reduce(state: &state, event: .playbackTick(
            playbackToken: state.playbackToken, mediaTime: t * 2, stepProgress: t, opProgresses: progress,
            heardText: "", writtenText: ""
        ))
    }

    private func finish(_ state: inout LessonState) {
        _ = LessonReducer.reduce(state: &state, event: .stepPlaybackCompleted(
            playbackToken: state.playbackToken, stepIndex: state.currentStepIndex
        ))
    }

    private let triangle = #"{"say":"画三角形 O A B。","anchors":{"O":[200,260],"A":[280,260],"B":[240,180]},"ops":[["id","tri",["poly",["O","A","B"]]]]}"#
    private let rotate = #"{"say":"绕 O 复制旋转九十度。","ops":[["lasso_group","g",["tri"]],["rotate","g","O",90,true]]}"#

    @Test("连续旋转和缩放只更新一份副本，暂停、结束和追问不会继续复制")
    func repeatedTransformFrames() throws {
        var state = LessonState()
        try enqueue(decode(triangle), in: &state)
        try enqueue(decode(rotate), in: &state)
        start(&state)
        finish(&state)
        start(&state)
        for i in 1...120 {
            let t = Double(i) / 120
            tick(&state, [1, t])
            try #require(state.objects.count == 2)
            try #require(state.objectOrder.count == 2)
            let p = try #require(state.visiblePoints["A'"])
            #expect(abs(p.x - (200 + 80 * cos(t * .pi / 2))) < 1e-6)
            #expect(abs(p.y - (260 + 80 * sin(t * .pi / 2))) < 1e-6)
            if i == 60 {
                _ = LessonReducer.reduce(state: &state, event: .interrupt(
                    reason: .tapPause, sourceTurnID: nil, mediaTime: 1, stepProgress: t,
                    opProgresses: [1, t], heardText: "", writtenText: ""
                ))
                _ = LessonReducer.reduce(state: &state, event: .resumeFromPause)
                start(&state)
            }
        }
        finish(&state)
        #expect(Set(state.visiblePoints.keys) == ["O", "A", "B", "A'", "B'"])
        let clone = try #require(state.objects.values.first { $0.objectID != "tri" })
        #expect(clone.geometry.vertexNames == ["O", "A'", "B'"])
        #expect(clone.parents == ["O", "A'", "B'"])
        #expect(clone.groupID != "g")
        #expect(state.visiblePoints["A"] == LessonPoint(x: 280, y: 260))

        _ = LessonReducer.reduce(state: &state, event: .submitQuestion(question: "把原图放大", newTurnID: UUID(), isBranch: false))
        try enqueue(decode(#"{"say":"把原图放大。","ops":[["scale","g","O",1.5,true]]}"#), in: &state)
        start(&state)
        for i in 1...30 {
            tick(&state, [Double(i) / 30])
            try #require(state.objects.count == 3)
        }
        finish(&state)
        #expect(state.objects.count == 3)
        #expect(state.objects[clone.objectID] == clone)
        #expect(state.visiblePoints["A'"] == LessonPoint(x: 200, y: 340))
    }

    @Test("清板并同拍作图保留本拍锚点，随后可按新点名连线")
    func clearAndDrawSameBeat() throws {
        var state = LessonState()
        try enqueue(decode(triangle), in: &state)
        start(&state)
        finish(&state)
        try enqueue(decode(#"{"speech":"清板并画新图。","anchors":{"A":[40,40],"B":[160,40],"C":[40,160]},"actions":[{"op":"clear_ai"}],"ops":[["id","newTri",["poly",["A","B","C"]]]]}"#), in: &state)
        try enqueue(decode(#"{"speech":"连接 A C。","ops":[["line","A","C"]]}"#), in: &state)
        start(&state)
        tick(&state, [1, 0.1])
        let revision = state.sceneRevision
        tick(&state, [1, 0.8])
        finish(&state)
        #expect(state.sceneRevision == revision + 1)
        #expect(state.objects["tri"] == nil)
        #expect(state.objects["newTri"]?.geometry.points == [.init(x: 40, y: 40), .init(x: 160, y: 40), .init(x: 40, y: 160)])
        #expect(state.visiblePoints["O"] == nil)
        #expect(state.visiblePoints["A"] == LessonPoint(x: 40, y: 40))
    }

    @Test("同拍图形和同步标注保留几何动作，队列中允许引用变换结果")
    func mixedActionsAndQueuedTransform() throws {
        let mixed = try decode(#"{"speech":"画三角形。","anchors":{"O":[200,260],"A":[280,260],"B":[240,180]},"actions":[{"op":"polygon","id":"tri","points":["O","A","B"]},{"op":"temp_box","target":"△OAB","zone":"zone_visual"}]}"#)
        try #require(mixed.ops.first?.op.kind == .poly)
        #expect(mixed.syncActions.count == 1)
        var state = LessonState()
        try enqueue(mixed, in: &state)
        try enqueue(decode(rotate), in: &state)
        try enqueue(decode(#"{"speech":"连接两个对应点。","ops":[["id","link",["line","A","A'"]]]}"#), in: &state)
        #expect(state.visiblePoints.isEmpty)
        #expect(state.objects.isEmpty)
        for _ in 0..<3 { start(&state); finish(&state) }
        #expect(state.objects["link"]?.geometry.points == [.init(x: 280, y: 260), .init(x: 200, y: 340)])
    }

    @Test("未带 beat_id 的同步辅助线沿用上一步真实坐标，清板回放不复活旧图")
    func namedSyncLines() throws {
        var state = LessonState()
        try enqueue(decode(triangle), in: &state)
        try enqueue(decode(rotate), in: &state)
        for target in [#""target":"AA′""#, #""from":"B","to":"B'""#] {
            let step = try decode(#"{"speech":"连接对应点。","actions":[{"op":"draw_aux_line","zone":"zone_visual",\#(target)}]}"#)
            #expect(step.syncActions.first?.resolvedPoints.isEmpty == true)
            try enqueue(step, in: &state)
        }
        for _ in 0..<4 { start(&state); finish(&state) }
        try #require(state.persistentSyncVisuals.count == 2)
        #expect(state.persistentSyncVisuals[0].points == [.init(x: 280, y: 260), .init(x: 200, y: 340)])
        #expect(state.persistentSyncVisuals[1].points == [.init(x: 240, y: 180), .init(x: 280, y: 300)])
        try enqueue(decode(#"{"speech":"开始下一题。","ops":[["clear_ai"]]}"#), in: &state)
        #expect(LessonReducer.rebuildPersistentSyncVisuals(from: state.plan.steps, upToExclusive: 5).isEmpty)
    }

    @Test("变换只作用于指定对象，副本编号仍可用于后续工具")
    func transformSelection() throws {
        let name = String(repeating: "t", count: LessonProtocolLimits.maxIdentifierLength)
        let drawing = triangle.replacingOccurrences(of: #""tri""#, with: "\"\(name)\"")
        var state = LessonState()
        try enqueue(decode(drawing), in: &state)
        try enqueue(decode(#"{"speech":"再画一条辅助线。","ops":[["id","aux",["line","A","B"]]]}"#), in: &state)
        try enqueue(decode(#"{"speech":"只复制三角形。","actions":[{"op":"rotate","target":"\#(name)","center":"O","angle":90,"copy":true}]}"#), in: &state)
        for _ in 0..<3 { start(&state); finish(&state) }
        #expect(state.objects.count == 3)
        let copyID = try #require(state.objects.keys.first { $0 != name && $0 != "aux" })
        #expect(LessonSafetyValidator.isValidIdentifier(copyID))
        let invalid = try decode(#"{"speech":"未指定目标。","ops":[["scale",[],"O",1.5,true]]}"#)
        #expect(invalid.ops.isEmpty)
        #expect(invalid.skippedOpCount == 1)
    }

    @Test("同拍先清板、作图，再复制旋转，逐帧结果与一次完成一致")
    func drawAndTransformSameBeat() throws {
        let step = try decode(#"{"speech":"画三角形并旋转。","anchors":{"O":[200,260],"A":[280,260],"B":[240,180]},"ops":[["id","tri",["poly",["O","A","B"]]]],"actions":[{"op":"clear_ai"},{"op":"rotate","target":"tri","center":"O","angle":90,"copy":true}]}"#)
        #expect(step.ops.map(\.op.kind) == [.clearAI, .poly, .rotate])
        var state = LessonState()
        try enqueue(step, in: &state)
        start(&state)
        var fast = state
        finish(&fast)
        tick(&state, [1, 0.6, 0.1])
        tick(&state, [1, 1, 0.8])
        finish(&state)
        #expect(state.objects == fast.objects)
        #expect(state.visiblePoints == fast.visiblePoints)
        #expect(state.visiblePoints["A'"] == LessonPoint(x: 200, y: 340))
        #expect(state.objects.count == 2)
    }

    @Test("首轮几何讲解缺图最多补一次，已有图、纯文字和等待学生时不补图")
    func missingDiagramRecovery() async throws {
        struct Mock: LessonModelTransport {
            var initial: LessonStep
            var supplement: LessonStep
            var failRepair: Bool
            func streamTurn(_ request: LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error> {
                AsyncThrowingStream { stream in
                    let needsRepair = request.repairMessage != nil
                    if let message = request.repairMessage {
                        #expect(message.contains(request.contextPayload.question))
                        #expect(message.contains("△OAB"))
                        #expect(request.attachments.isEmpty)
                        if failRepair {
                            stream.finish(throwing: LessonModelClientError.transportFailure("模拟断网"))
                            return
                        }
                    }
                    let steps = needsRepair ? [supplement, supplement] : [initial]
                    for (i, step) in steps.enumerated() {
                        stream.yield(.stepValidated(identity: request.identity, index: i, step: step))
                    }
                    stream.yield(.completed(identity: request.identity, totalSteps: steps.count))
                    stream.finish()
                }
            }
            func cancelTurn(turnID: UUID) async {}
        }
        let diagram = try decode(triangle)
        let onlyText = LessonStep(say: "看这两个三角形。", line: "△OAB")
        let prompt = "讲一下手拉手相似"
        func run(_ question: String, _ initial: LessonStep, enabled: Bool = true, existing: Bool = false, failRepair: Bool = false) async throws -> [LessonStep] {
            let client = LessonModelClient(transport: Mock(initial: initial, supplement: diagram, failRepair: failRepair))
            let request = LessonModelRequest(
                identity: LessonSessionIdentity(), endpoint: LessonEndpointConfig(), apiKey: "",
                contextPayload: LessonContextPayload(objectIds: existing ? ["tri"] : [], question: question)
            )
            var result: [LessonStep] = []
            var sawFailure = false
            for try await event in client.runTurn(request, enableSingleRepair: enabled) {
                if case .stepRejected = event { sawFailure = true }
                if case .stepValidated(_, let index, let step) = event {
                    #expect(index == result.count)
                    result.append(step)
                }
            }
            #expect(sawFailure == failRepair)
            return result
        }
        #expect(try await run(prompt, onlyText) == [onlyText, diagram])
        #expect(try await run(prompt, diagram) == [diagram])
        #expect(try await run("化简 2/4", onlyText) == [onlyText])
        #expect(try await run("不要画图，" + prompt, onlyText) == [onlyText])
        #expect(try await run(prompt, onlyText, enabled: false) == [onlyText])
        #expect(try await run(prompt, onlyText, existing: true) == [onlyText])
        #expect(try await run(prompt, onlyText, failRepair: true) == [onlyText])
        let asking = LessonStep(say: "已知哪些条件？", waitForStudent: true)
        #expect(try await run(prompt, asking) == [asking])
    }
}
