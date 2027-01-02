import Foundation
import Synchronization

public enum LessonPhotoTurnEvent: Sendable {
    case prepared(LessonStep?)
    case lesson(LessonTransportEvent)
}

/// 只带回备图结果和可反馈的校验信息，不回传网络错误正文或原始响应。
private struct PhotoBoardReply: Sendable {
    var step: LessonStep?
    var issue: String?
}

/// 题面未就绪时只缓存解题流。即使首句比题面更早到达，也不能先开口或先画辅助线。
private actor LessonPhotoTurnGate {
    let output: AsyncThrowingStream<LessonPhotoTurnEvent, Error>.Continuation
    private var waiting: [LessonTransportEvent] = []
    private var ready = false
    private var preparation: PhotoBoardReply?
    private var checking = false
    private var first: LessonStep?
    private var lessonEnded = false
    typealias Check = @Sendable (PhotoBoardReply, LessonStep) async throws -> LessonStep
    private let check: Check?

    init(_ output: AsyncThrowingStream<LessonPhotoTurnEvent, Error>.Continuation, check: Check?) {
        self.output = output
        self.check = check
    }

    func prepare(_ reply: PhotoBoardReply) async throws {
        preparation = reply
        try await openIfReady()
    }

    private func openIfReady() async throws {
        guard let preparation, !ready, !checking else { return }
        var prepared = preparation.step
        if let check, let first {
            // 校验期间另一条连接可继续交付后续拍次，只能排队，不能重复发起补图。
            checking = true
            prepared = try await check(preparation, first)
        } else if check != nil && !lessonEnded {
            return
        }
        try Task.checkCancellation()
        ready = true
        output.yield(.prepared(prepared))
        for event in waiting { output.yield(.lesson(event)) }
        waiting.removeAll()
    }

    func receive(_ event: LessonTransportEvent) async throws {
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
        if case .stepValidated(_, _, let step) = event, first == nil { first = step }
        if case .completed = event { lessonEnded = true }
        try await openIfReady()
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
        _ request: LessonModelRequest, source: LessonSource?, transport: any LessonModelTransport, timeout: Duration,
        solve: @escaping @Sendable (LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error>
    ) -> AsyncThrowingStream<LessonPhotoTurnEvent, Error> {
        var preparation = request
        preparation.identity.turnID = UUID()
        preparation.identity.requestID = UUID()
        preparation.endpoint.outputProtocol = .jsonlStream
        preparation.isPhotoPreparation = true
        preparation.systemPrompt = LessonPhotoBoard.preparationPrompt
        preparation.repairMessage = nil
        preparation.toolCallHistory = []
        preparation.conversationHistory = []
        var solution = request
        if solution.identity.requestID == nil { solution.identity.requestID = UUID() }
        solution.systemPrompt += """

        本轮为拍题讲解。直接看所附整张原图，以学生指定的题目为准。另一位老师根据同一张照片在左侧逐笔重画已知图形，右侧写题干；你的讲解将在重画完成后开始。先自行核对题意和解法，再像面对学生那样一步步引导观察、分析和验证。首拍必须给出准确题干 problem_text，以及是否需要题图的布尔值 has_figure。忽略菜单、页眉、操作说明和其它题。
        沿用照片中的点名与 originalPoints 的人工锚点，F₁ 写作 F1。系统按名称关联重画后的真实位置，引用已有点无需重给坐标。每次提到哪一个点、边、角、图形，就在这一拍按说话顺序给 focus 和 cue。讲角指明顶点及两边，讲图形给出完整点序。拆分、比较线段时必须依次指出原段和每个分段。不要使用照片像素或 sourceUV。词到才指，算到才在对应边角上写小字。需要新辅助线时引用命名点画虚线。因底图正在并行重画、你未知各顶点的实际画板坐标，新增中点、分点、交点、垂足等辅助点严禁在 anchors 或 point 中手填数字坐标 [x,y]，必须使用基于已有点名的相对表达式，例如 ["let","F",["mid","A1","B1"]] 或 ["point","F",["mid","A1","B1"],"orange"]（支持 mid/along/cross/foot/perp/offset），且勿在同拍 anchors 里再写该点数字坐标。
        多幅图分小问时，切换时明确说“看图几”并指向那一幅图，引用上一问结论仍在当前图讲。先引导观察再点出关系，多讲为什么，右栏只写关键数学推导，单纯指图可不写 line。
        讲到数据时高亮对应几何对象，把已算出的边长、角度、面积或简短变量留作就近小字旁注（badge_tag）。口述和板书写清对象与数值，例如 PQ=2√2，不提前展示结论。需要新辅助点与连线时用上述相对表达式补画，无需重复已有轮廓。不要展示内部思考过程。
        """
        let turnID = solution.identity.turnID
        let preparationID = preparation.identity.turnID
        return AsyncThrowingStream { [preparation, solution] output in
            let check: LessonPhotoTurnGate.Check?
            if let source, source.photoLayout == .vectorBoard {
                check = { reply, first in
                    let opening = LessonPhotoBoard.opening(source: source, prepared: reply.step, first: first)
                    // 未收到备图回复时不能依据解题路抄出的文字判断有无图，交由看过原图的模型确认。
                    let unconfirmed = reply.step == nil && first.hasFigure == nil && opening.board.hasFigure != true
                    guard opening.missing != nil || unconfirmed else { return opening.board }
                    let details = [reply.issue, opening.missing?.detail].compactMap { $0 }.joined(separator: "，")
                    try Task.checkCancellation()
                    // 只重试缺失的底图，保留已生成的讲解。不给模型看答案或尚未讲到的辅助构造。
                    var repair = preparation
                    repair.identity.turnID = UUID()
                    repair.identity.requestID = UUID()
                    repair.contextPayload.renderingErrors = [details]
                    repair.repairMessage = """
                    上次备图未完成，\(details)。请重新看随附的原图，按学生指定题目重新交付一份完整的 JSON。
                    给出 problem_text、has_figure、全部已知点 anchors 和完整轮廓 ops。每条线必须有两端，先声明所有引用的点。有图不能只交锚点或文字，勿添加题图外的辅助线。若确实无需配图，给出准确题干和 has_figure=false。
                    """ + "\n" + LessonPromptBuilder.renderUserMessage(for: repair.contextPayload)
                    let repaired = await Self.firstBoard(repair, transport: transport, timeout: timeout)
                    try Task.checkCancellation()
                    guard var replacement = repaired.step else {
                        throw LessonPhotoBoard.MissingDiagram(names: opening.missing?.names ?? [], issue: repaired.issue)
                    }
                    if replacement.problemText?.isEmpty != false { replacement.problemText = opening.board.problemText }
                    if opening.board.hasFigure == true { replacement.hasFigure = true }
                    let result = LessonPhotoBoard.opening(source: source, prepared: replacement, first: first)
                    guard let failure = result.missing else { return result.board }
                    throw failure
                }
            } else {
                check = nil
            }
            let gate = LessonPhotoTurnGate(output, check: check)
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
                                try await gate.prepare(board)
                            }
                            group.addTask {
                                try Task.checkCancellation()
                                for try await event in solve(solution) {
                                    try Task.checkCancellation()
                                    try await gate.receive(event)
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
                            // 失败时不能把等待中的讲解当作已通过题图校验放行。
                            if error is LessonPhotoBoard.MissingDiagram,
                               self.jobs.withLock({ $0[turnID]?.preparationID == preparationID }) {
                                await transport.cancelTurn(turnID: turnID)
                            }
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

    /// 每条备图连接只消费一个步骤。合法步骤、失败、超时或取消都会关闭该连接。
    private static func firstBoard(
        _ request: LessonModelRequest, transport: any LessonModelTransport, timeout: Duration
    ) async -> PhotoBoardReply {
        await withTaskGroup(of: PhotoBoardReply.self) { group in
            group.addTask {
                guard !Task.isCancelled else { return PhotoBoardReply() }
                var issue = "未收到完整的备图 JSON"
                do {
                    for try await event in transport.streamTurn(request) {
                        guard !Task.isCancelled else { return PhotoBoardReply() }
                        switch event {
                        case .stepValidated(let identity, _, var step) where identity.matchesTurn(request.identity):
                            step.say = ""
                            step.line = ""
                            step.speechAnchors = []
                            step.pauseAfterMs = 0
                            step.waitForStudent = false
                            return PhotoBoardReply(step: step)
                        case .stepRejected(let identity, _, let rejection) where identity.matchesTurn(request.identity):
                            let field = rejection.failedField ?? "ops"
                            issue = String("\(field) 校验失败，\(rejection.detail)".prefix(240))
                        case .completed: return PhotoBoardReply(issue: issue)
                        default: continue
                        }
                    }
                } catch {
                    issue = "未能接收备图响应"
                }
                return PhotoBoardReply(issue: issue)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return PhotoBoardReply(issue: "备图请求超时")
            }
            let result = await group.next() ?? PhotoBoardReply(issue: "未收到备图响应")
            group.cancelAll()
            await transport.cancelTurn(turnID: request.identity.turnID)
            return result
        }
    }
}
