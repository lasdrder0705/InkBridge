import Foundation
import Synchronization

public enum LessonPhotoTurnEvent: Sendable {
    case prepared(LessonStep?)
    case lesson(LessonTransportEvent)
}

/// 题面未就绪时只缓存解题流。即使首句比题面更早到达，也不能先开口或先画辅助线。
private actor LessonPhotoTurnGate {
    let output: AsyncThrowingStream<LessonPhotoTurnEvent, Error>.Continuation
    private var waiting: [LessonTransportEvent] = []
    private var ready = false

    init(_ output: AsyncThrowingStream<LessonPhotoTurnEvent, Error>.Continuation) {
        self.output = output
    }

    func prepare(_ step: LessonStep?) {
        guard !ready, !Task.isCancelled else { return }
        ready = true
        output.yield(.prepared(step))
        for event in waiting { output.yield(.lesson(event)) }
        waiting.removeAll()
    }

    func receive(_ event: LessonTransportEvent) {
        guard !Task.isCancelled else { return }
        if ready {
            output.yield(.lesson(event))
            return
        }
        // partialSay 为累计文本。只保留同一步连续草稿的最新版本，避免开讲时积压数百次界面刷新。
        if case .streamingSpeechDelta(_, let index, _) = event,
           case .streamingSpeechDelta(_, let previous, _)? = waiting.last, previous == index {
            waiting.removeLast()
        }
        waiting.append(event)
    }
}

final class LessonPhotoTurnCoordinator: Sendable {
    private struct Job: Sendable {
        let preparationID: UUID
        let task: Task<Void, Never>
    }

    private let jobs = Mutex<[UUID: Job]>([:])

    func cancel(turnID: UUID) async -> Bool {
        guard let task = jobs.withLock({ $0[turnID]?.task }) else { return false }
        task.cancel()
        await task.value
        return true
    }

    func stream(
        _ request: LessonModelRequest, transport: any LessonModelTransport, timeout: Duration,
        solve: @escaping @Sendable (LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error>
    ) -> AsyncThrowingStream<LessonPhotoTurnEvent, Error> {
        var preparation = request
        preparation.identity.turnID = UUID()
        preparation.identity.requestID = UUID()
        preparation.endpoint.outputProtocol = .jsonlStream
        preparation.systemPrompt = LessonPhotoBoard.preparationPrompt
        preparation.repairMessage = nil
        preparation.toolCallHistory = []
        preparation.conversationHistory = []
        var solution = request
        if solution.identity.requestID == nil { solution.identity.requestID = UUID() }
        solution.systemPrompt += """

        本轮为拍题讲解。另一位老师根据同一张照片在左侧逐笔重画已知图形，右侧写题干；你的讲解将在重画完成后开始。先自行核对题意和解法，再像面对学生那样一步步引导观察、分析和验证。首拍的 problem_text 可写准确题干用于校对，勿抄图号和菜单。
        沿用照片中的点名与 originalPoints 的人工锚点，F₁ 写作 F1。系统按名称关联重画后的真实位置，引用已有点无需重给坐标。每次提到哪一个点、边、角、图形，就在这一拍按说话顺序给 focus 和 cue。讲角指明顶点及两边，讲图形给出完整点序。拆分、比较线段时必须依次指出原段和每个分段。不要使用照片像素或 sourceUV。词到才指，算到才在对应边角上写小字。需要新辅助线时引用命名点画虚线。因底图正在并行重画、你未知各顶点的实际画板坐标，新增中点、分点、交点、垂足等辅助点严禁在 anchors 或 point 中手填数字坐标 [x,y]，必须使用基于已有点名的相对表达式，例如 ["let","F",["mid","A1","B1"]] 或 ["point","F",["mid","A1","B1"],"orange"]（支持 mid/along/cross/foot/perp/offset），且勿在同拍 anchors 里再写该点数字坐标。
        多幅图分小问时，切换时明确说“看图几”并指向那一幅图，引用上一问结论仍在当前图讲。先引导观察再点出关系，多讲为什么，右栏只写关键数学推导，单纯指图可不写 line。
        讲到数据时高亮对应几何对象，把已算出的边长、角度、面积或简短变量留作就近小字旁注（badge_tag）。口述和板书写清对象与数值，例如 PQ=2√2，不提前展示结论。需要新辅助点与连线时用上述相对表达式补画，无需重复已有轮廓。不要展示内部思考过程。
        """
        let turnID = solution.identity.turnID
        let preparationID = preparation.identity.turnID
        return AsyncThrowingStream { [preparation, solution] output in
            let gate = LessonPhotoTurnGate(output)
            let (task, previous) = jobs.withLock { jobs in
                let task = Task { [self] in
                    defer {
                        self.jobs.withLock { active in
                            if active[turnID]?.preparationID == preparationID { active[turnID] = nil }
                        }
                    }
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            group.addTask {
                                let board = await Self.firstBoard(preparation, transport: transport, timeout: timeout)
                                await gate.prepare(board)
                            }
                            group.addTask {
                                try Task.checkCancellation()
                                for try await event in solve(solution) {
                                    try Task.checkCancellation()
                                    await gate.receive(event)
                                }
                            }
                            // 解题失败时立刻停止题面请求，不等待备图超时。
                            for try await _ in group {}
                        }
                        try Task.checkCancellation()
                        output.finish()
                    } catch {
                        if Task.isCancelled || error is CancellationError || error as? LessonModelClientError == .cancelled {
                            if self.jobs.withLock({ $0[turnID]?.preparationID == preparationID }) {
                                await transport.cancelTurn(turnID: turnID)
                            }
                            output.finish(throwing: LessonModelClientError.cancelled)
                        } else {
                            await gate.prepare(nil)
                            output.finish(throwing: error)
                        }
                    }
                }
                let previous = jobs.updateValue(Job(preparationID: preparationID, task: task), forKey: turnID)
                return (task, previous?.task)
            }
            previous?.cancel()
            output.onTermination = { @Sendable reason in
                if case .cancelled = reason { task.cancel() }
            }
        }
    }

    /// 题面只请求一次。合法步骤、失败、超时或取消都会关闭这条独立连接。
    private static func firstBoard(
        _ request: LessonModelRequest, transport: any LessonModelTransport, timeout: Duration
    ) async -> LessonStep? {
        await withTaskGroup(of: LessonStep?.self) { group in
            group.addTask {
                guard !Task.isCancelled else { return nil }
                do {
                    for try await event in transport.streamTurn(request) {
                        guard !Task.isCancelled else { return nil }
                        switch event {
                        case .stepValidated(let identity, _, var step) where identity.matchesTurn(request.identity):
                            step.say = ""
                            step.line = ""
                            step.speechAnchors = []
                            step.pauseAfterMs = 0
                            step.waitForStudent = false
                            return step
                        case .completed: return nil
                        default: continue
                        }
                    }
                } catch {
                    // 解题流继续；由宿主按题面文字和已知几何重建，不能把原照铺到课堂上。
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            await transport.cancelTurn(turnID: request.identity.turnID)
            return result
        }
    }
}
