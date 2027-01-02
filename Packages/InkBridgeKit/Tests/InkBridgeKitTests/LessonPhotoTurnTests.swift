import Foundation
import Synchronization
import Testing
@testable import InkBridgeKit

/// 两条连接都暂不响应，测试先确认它们同时在途，再独立控制每一路的到达和结束顺序。
private final class PhotoTurnTransport: LessonModelTransport {
    typealias Output = AsyncThrowingStream<LessonTransportEvent, Error>.Continuation

    private struct State: Sendable {
        var requests: [LessonModelRequest] = []
        var open: [UUID: Output] = [:]
        var cancelled: Set<UUID> = []
    }

    private let state = Mutex(State())
    var requests: [LessonModelRequest] { state.withLock { $0.requests } }
    var cancelled: Set<UUID> { state.withLock { $0.cancelled } }

    func streamTurn(_ request: LessonModelRequest) -> AsyncThrowingStream<LessonTransportEvent, Error> {
        AsyncThrowingStream { output in
            state.withLock {
                $0.requests.append(request)
                $0.open[request.identity.turnID] = output
            }
        }
    }

    func cancelTurn(turnID: UUID) async {
        let output = state.withLock { active in
            active.cancelled.insert(turnID)
            return active.open.removeValue(forKey: turnID)
        }
        output?.finish(throwing: LessonModelClientError.cancelled)
    }

    func output(for request: LessonModelRequest) throws -> Output {
        try #require(state.withLock { $0.open[request.identity.turnID] })
    }

    func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        try #require(condition())
    }

    func awaitBothRequests() async throws -> (board: LessonModelRequest, lesson: LessonModelRequest) {
        try await wait { self.requests.count == 2 }
        let board = try #require(requests.first { $0.systemPrompt == LessonPhotoBoard.preparationPrompt })
        let lesson = try #require(requests.first { $0.systemPrompt != LessonPhotoBoard.preparationPrompt })
        return (board, lesson)
    }
}

@Suite("拍题并行准备与讲解")
struct LessonPhotoTurnTests {
    private let request = LessonModelRequest(
        identity: LessonSessionIdentity(requestID: UUID()),
        endpoint: LessonEndpointConfig(model: "gpt-4o", outputProtocol: .toolCall),
        apiKey: "", systemPrompt: "给学生讲解。",
        contextPayload: LessonContextPayload(originalPoints: ["A": [80, 125]], question: "请讲第一题"),
        attachments: [LessonImageAttachment(data: Data("fixture".utf8))], requiresVision: true
    )

    @Test("真实请求编码和流式解码能把备图 JSON 与解题 JSON 交给同一画板")
    func photoWireFormat() async throws {
        final class Fixture: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func stopLoading() {}
            override func startLoading() {
                var data = request.httpBody ?? Data()
                if data.isEmpty, let input = request.httpBodyStream {
                    input.open()
                    defer { input.close() }
                    var bytes = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let n = input.read(&bytes, maxLength: bytes.count)
                        if n <= 0 { break }
                        data.append(contentsOf: bytes.prefix(n))
                    }
                }
                guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let messages = body["messages"] as? [[String: Any]],
                      let prompt = messages.first?["content"] as? String,
                      let content = messages.last?["content"] as? [[String: Any]],
                      let url = (content.last?["image_url"] as? [String: String])?["url"],
                      url.hasSuffix(Data("fixture".utf8).base64EncodedString()), body["tools"] == nil,
                      let endpoint = request.url else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                    return
                }
                let step = prompt == LessonPhotoBoard.preparationPrompt
                    ? #"{"say":"题面已准备好","problem_text":"已知△ABC，AB=5，∠B=90°，求斜边。","anchors":{"A":[80,125],"B":[80,375],"C":[405,375]},"ops":[["poly",["A","B","C"],"blue"],["right","A","B","C","green"],["text",[58,250],"5","blue"]]}"#
                    : #"{"say":"从 B 向斜边作高。","line":"BD ⊥ AC","anchors":{"B":[120,320],"D":[201,218]},"ops":[["line","B","D","blue",true]]}"#
                let delta = ["choices": [["delta": ["content": step + "\n"]]]]
                let json = try! JSONSerialization.data(withJSONObject: delta)
                let response = HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": "text/event-stream"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("data: \(String(decoding: json, as: UTF8.self))\n\ndata: [DONE]\n\n".utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .textOnly
        var state = LessonState(source: source)
        var photo = request
        photo.identity = state.identity
        photo.endpoint = .init(baseURL: "https://photo.invalid/v1", model: "k3.2-flash", authMode: .none)
        let client = LessonModelClient(transport: HTTPLessonModelTransport(session: session))
        for try await event in client.runPhotoTurn(photo) {
            switch event {
            case .prepared(let board):
                let base = try #require(board)
                #expect(LessonPhotoBoard.install(base, in: &state))
            case .lesson(.stepValidated(let identity, let index, let answer)):
                #expect(state.objects.count == 3)
                let step = LessonPhotoBoard.align(answer, to: state)
                _ = LessonReducer.reduce(state: &state, event: .stepReceived(
                    identity: identity, stepIndex: index, step: step, baseRevision: state.activeTurnExpectedBaseRevision))
            default: break
            }
        }
        let step = try #require(state.currentStep)
        #expect(step.line == "BD ⊥ AC")
        LessonReducer.applyPlaybackProgress(state: &state, step: step, stepProgress: 1, opProgresses: [1])
        let scene = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false)
        #expect(scene.visibleObjects.count == 4)
        #expect(scene.visibleObjects.last?.geometry.points.first == LessonPoint(x: 80, y: 375))
    }

    @Test("两路真正并发，解题先完成也必须先交付题面，准备路不播音、不追加请求")
    func solutionFinishesFirst() async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        let stream = client.runPhotoTurn(request)
        let (board, lesson) = try await transport.awaitBothRequests()
        #expect(board.identity.turnID != lesson.identity.turnID)
        #expect(board.identity.requestID != nil && board.identity.requestID != lesson.identity.requestID)
        #expect(lesson.identity == request.identity)
        #expect(board.attachments == request.attachments && lesson.attachments == request.attachments)
        #expect(board.contextPayload == request.contextPayload && lesson.contextPayload == request.contextPayload)
        #expect(board.endpoint.resolvedOutputProtocol == .jsonlStream)
        #expect(lesson.endpoint.resolvedOutputProtocol == .toolCall)
        #expect(lesson.systemPrompt.hasPrefix(request.systemPrompt) && lesson.systemPrompt.contains("originalPoints"))
        let answer = try transport.output(for: lesson)
        let step = LessonStep(say: "先连结两点。", line: "AB")
        let expected: [LessonTransportEvent] = [
            .accepted(identity: lesson.identity, baseRevision: 0),
            .speechPreview(identity: lesson.identity, index: 0, say: step.say),
            .stepValidated(identity: lesson.identity, index: 0, step: step),
            .completed(identity: lesson.identity, totalSteps: 1)
        ]
        for event in expected { answer.yield(event) }
        answer.finish()

        let boardOutput = try transport.output(for: board)
        let drawing = LessonStep(say: "不朗读", line: "不写入", anchors: [.init(name: "A", point: .init(x: 80, y: 125))],
                                 waitForStudent: true, pauseAfterMs: 800, problemText: "第一题")
        boardOutput.yield(.streamingSpeechDelta(identity: board.identity, index: 0, partialSay: "准备草稿"))
        boardOutput.yield(.speechPreview(identity: board.identity, index: 0, say: "题面准备"))
        boardOutput.yield(.stepValidated(identity: lesson.identity, index: 0, step: step))
        boardOutput.yield(.stepValidated(identity: board.identity, index: 0, step: drawing))
        // 不手动结束此流，首条合法步骤必须主动取消剩余请求。
        var iterator = stream.makeAsyncIterator()
        guard case .prepared(let value)? = try await iterator.next() else {
            Issue.record("首个事件应为题面")
            return
        }
        let prepared = try #require(value)
        #expect(prepared.say.isEmpty && prepared.line.isEmpty && !prepared.waitForStudent)
        #expect(prepared.anchors == drawing.anchors && prepared.problemText == drawing.problemText)
        var delivered: [LessonTransportEvent] = []
        while let event = try await iterator.next() {
            if case .lesson(let value) = event { delivered.append(value) }
            else { Issue.record("不应出现第二次题面事件") }
        }
        #expect(delivered == expected)
        #expect(transport.cancelled == [board.identity.turnID])
        #expect(transport.requests.count == 2)
    }

    @Test("备图超时、失败或无有效动作都只退回一次原题，解题仍可播放", arguments: ["timeout", "error", "empty"])
    func preparationFallback(mode: String) async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        let stream = client.runPhotoTurn(request, preparationTimeout: .milliseconds(200))
        let (board, lesson) = try await transport.awaitBothRequests()
        let boardOutput = try transport.output(for: board)
        if mode == "error" { boardOutput.finish(throwing: LessonModelClientError.transportFailure("准备失败")) }
        if mode == "empty" { boardOutput.finish() }
        let answer = try transport.output(for: lesson)
        answer.yield(.stepValidated(identity: lesson.identity, index: 0, step: LessonStep(say: "继续解题")))
        answer.finish()
        var trace: [String] = []
        for try await event in stream {
            switch event {
            case .prepared(nil): trace.append("原题")
            case .lesson(.stepValidated(_, _, let step)): trace.append(step.say)
            case .lesson(.completed): trace.append("完成")
            default: Issue.record("出现额外事件")
            }
        }
        #expect(trace == ["原题", "继续解题", "完成"])
        #expect(transport.cancelled == [board.identity.turnID])
        #expect(transport.requests.count == 2)
    }

    @Test("解题错误原样透出，不等待仍未准备好的题面")
    func failurePropagates() async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        let stream = client.runPhotoTurn(request)
        let (board, lesson) = try await transport.awaitBothRequests()
        let error = LessonModelClientError.httpError(statusCode: 429, redactedMessage: "限流")
        try transport.output(for: lesson).finish(throwing: error)
        do {
            for try await event in stream {
                guard case .prepared(nil) = event else { Issue.record("解题失败后不应追加讲解"); continue }
            }
            Issue.record("解题错误应透出")
        } catch let received as LessonModelClientError {
            #expect(received == error)
        }
        #expect(transport.cancelled.contains(board.identity.turnID))
    }

    @Test("用户停止或离开后两路都取消", arguments: [true, false])
    func cancellation(explicit: Bool) async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        let stream = client.runPhotoTurn(request)
        let consumer = Task {
            do {
                for try await _ in stream { Issue.record("取消后不应启动讲解") }
            } catch {
                #expect(error as? LessonModelClientError == .cancelled || error is CancellationError)
            }
        }
        let (board, lesson) = try await transport.awaitBothRequests()
        if explicit { await client.cancel(turnID: request.identity.turnID) }
        else { consumer.cancel() }
        try await transport.wait { transport.cancelled == [board.identity.turnID, lesson.identity.turnID] }
        await consumer.value
        #expect(transport.requests.count == 2)
    }

    @Test("仅解题路保留原有一次协议纠错，备图路不重试")
    func solutionRepair() async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        let stream = client.runPhotoTurn(request)
        let (board, lesson) = try await transport.awaitBothRequests()
        let rejection = LessonStepRejection(errorCode: .missingPoint, detail: "缺少点 B", failedField: "to")
        for role in [board, lesson] {
            let output = try transport.output(for: role)
            output.yield(.stepRejected(identity: role.identity, index: 0, rejection: rejection))
            output.finish()
        }
        try await transport.wait { transport.requests.count == 3 }
        let repair = try #require(transport.requests.last)
        #expect(repair.identity.turnID == lesson.identity.turnID)
        #expect(repair.repairMessage != nil && repair.attachments.isEmpty)
        let repaired = try transport.output(for: repair)
        repaired.yield(.stepValidated(identity: repair.identity, index: 0, step: LessonStep(say: "补上 B")))
        repaired.finish()
        var steps = 0
        for try await event in stream {
            if case .lesson(.stepValidated(_, _, _)) = event { steps += 1 }
        }
        #expect(steps == 1 && transport.requests.count == 3)
    }
}

extension LessonPhotoTurnTests {
    private var parallelProblem: String {
        "如图，直线 MN∥PQ，点 B 在 MN 上，点 C 在 PQ 上，点 A、D 在 MN 上方，点 E 在射线 DB 的延长线上，且位于 MN 与 PQ 之间，连接 EC。若∠ABD∶∠DBN=4∶1，∠ACE∶∠ECP=4∶1，若∠BAC=α，求∠E。"
    }

    private var parallelAnchors: [LessonAnchorSpec] {
        [("M",55,260),("N",495,260),("P",55,390),("Q",495,390),("A",345,155),
         ("B",365,260),("C",148,390),("D",475,220),("E",90,360)].map {
            LessonAnchorSpec(name: $0.0, point: .init(x: Double($0.1), y: Double($0.2)))
        }
    }

    private var parallelDrawing: LessonStep {
        let edges = [("M","N"), ("P","Q"), ("A","B"), ("A","C"), ("D","E"), ("E","C")]
        let strokes = edges.map { a, b in
            LessonStepOperation(op: .line(from: .named(a), to: .named(b), color: .defaultBlue, dashed: false))
        }
        return LessonStep(say: "", ops: strokes, anchors: parallelAnchors, problemText: parallelProblem, hasFigure: true)
    }

    @Test("拍题只按模型图元验收，旧识别的 I、L 与题干偶然出现的角符号不产生虚构顶点")
    func visualModelIsSoleSourceOfFigure() throws {
        var source = LessonSource(kind: .photoAttachment, summary: "MNIIPQ，LDBN，LACE", ocrText: "∠ILM")
        source.photoLayout = .vectorBoard
        source.directPhoto = true
        let first = LessonStep(say: "看角 DBN。", focus: [.init(target: "∠DBN")])
        var board = parallelDrawing
        board.problemText = "图例 I、L 上的文本 ∠ILM。" + parallelProblem
        let opening = LessonPhotoBoard.opening(source: source, prepared: board, first: first)
        #expect(opening.missing == nil)
        var state = LessonState(source: source)
        #expect(LessonPhotoBoard.install(opening.board, in: &state))
        let frame = LessonReducer.buildPresentationSnapshot(from: state, showSubtitles: false)
        #expect(frame.visibleObjects.filter { $0.kind == .line }.count == 6)
        #expect(state.originalPoints == Dictionary(uniqueKeysWithValues: parallelAnchors.map { ($0.name, $0.point) }))
        #expect(!frame.visibleVertexLabels.contains { $0.name == "I" || $0.name == "L" })
        #expect(state.objects.values.allSatisfy { $0.origin == .problem })

        // 明确有图但未给出绘图动作，要让 AI 回看原图，不能猜图。
        let empty = LessonStep(say: "", problemText: parallelProblem, hasFigure: true)
        #expect(LessonPhotoBoard.opening(source: source, prepared: empty, first: LessonStep(say: "观察。")).missing != nil)
        var blank = LessonState(source: source)
        _ = LessonPhotoBoard.install(empty, in: &blank)
        #expect(blank.objects.isEmpty && blank.originalPoints.isEmpty)
        var plain = empty
        plain.hasFigure = false
        #expect(LessonPhotoBoard.opening(source: source, prepared: plain, first: LessonStep(say: "说明符号。")).missing == nil)
    }

    @Test("备图超时或格式错误时保留原图，只重试备图，不能从讲稿的文字猜图", arguments: [false, true])
    func recoverPhotoWithoutReadingStatement(timeout: Bool) async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .vectorBoard
        source.directPhoto = true
        let stream = client.runPhotoTurn(request, source: source, preparationTimeout: .milliseconds(350))
        let (board, solution) = try await transport.awaitBothRequests()
        let answer = try transport.output(for: solution)
        answer.yield(.stepValidated(identity: solution.identity, index: 0,
                                    step: LessonStep(say: "先看已知条件。", problemText: "只讲第一题。")))
        answer.finish()
        if !timeout {
            let output = try transport.output(for: board)
            output.yield(.stepRejected(identity: board.identity, index: 0,
                rejection: LessonStepRejection(errorCode: .invalidGeometry, detail: "端点缺失", failedField: "ops[1].to")))
            output.finish()
        }
        try await transport.wait { transport.requests.count == 3 }
        let retry = try #require(transport.requests.last)
        #expect(retry.repairMessage?.contains(timeout ? "超时" : "ops[1].to") == true)
        #expect(retry.attachments == request.attachments)
        #expect(retry.requiresOriginalPhoto && retry.isPhotoPreparation)
        #expect(transport.cancelled.contains(board.identity.turnID))
        try transport.output(for: retry).yield(.stepValidated(identity: retry.identity, index: 0, step: parallelDrawing))
        var received: [String] = []
        for try await event in stream {
            switch event {
            case .prepared(let result):
                #expect(result?.ops.count == 6)
                received.append("图")
            case .lesson(.stepValidated(_, _, let step)): received.append(step.say)
            default: break
            }
        }
        #expect(received == ["图", "先看已知条件。"])
        #expect(transport.requests.count == 3)
    }

    @Test("备图缺点或只有题干，保留并行解题流，重画后才按顺序公开角的高亮", arguments: [false, true])
    func repairVectorOpening(partial: Bool) async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .vectorBoard
        source.directPhoto = true
        var state = LessonState(source: source)
        var photo = request
        photo.identity = state.identity
        photo.contextPayload.originalPoints = [:]
        let stream = client.runPhotoTurn(photo, source: source)
        let (board, solution) = try await transport.awaitBothRequests()
        let lesson = try transport.output(for: solution)
        let step = LessonStep(say: "先看角 ABD 和角 DBN。", line: "∠DBN = x",
                              focus: ["∠ABD", "∠DBN", "∠ACE", "∠ECP"].map { .init(target: $0) })
        lesson.yield(.stepValidated(identity: photo.identity, index: 0, step: step))
        let incomplete = LessonStep(say: "", anchors: partial ? Array(parallelAnchors.prefix(4)) : [], problemText: parallelProblem)
        try transport.output(for: board).yield(.stepValidated(identity: board.identity, index: 0, step: incomplete))
        try await transport.wait { transport.requests.count == 3 }
        let retry = try #require(transport.requests.last)
        #expect(retry.identity.turnID != board.identity.turnID)
        #expect(retry.identity.turnID != photo.identity.turnID)
        #expect(retry.attachments == photo.attachments)
        #expect(retry.repairMessage?.contains("A") == true)
        #expect(retry.repairMessage?.contains(step.say) == false)
        #expect(retry.contextPayload.renderingErrors.contains(where: { $0.contains("A") }))
        lesson.yield(.stepValidated(identity: photo.identity, index: 1, step: LessonStep(say: "接下来。")))
        lesson.finish()
        let valid = parallelDrawing
        try transport.output(for: retry).yield(.stepValidated(identity: retry.identity, index: 0, step: valid))
        var order: [String] = []
        for try await event in stream {
            switch event {
            case .prepared(let value):
                let base = try #require(value)
                #expect(LessonPhotoBoard.install(base, in: &state))
                #expect(state.originalPoints.count == 9)
                #expect(state.objects.values.filter { $0.kind == .line }.count >= 6)
                #expect(state.objects.values.allSatisfy { $0.origin == .problem })
                #expect(state.plan.steps.isEmpty)
                order.append("底图")
            case .lesson(.stepValidated(let id, let index, let received)):
                order.append(received.say)
                let aligned = LessonPhotoBoard.align(received, to: state)
                _ = LessonReducer.reduce(state: &state, event: .stepReceived(identity: id, stepIndex: index,
                    step: aligned, baseRevision: state.activeTurnExpectedBaseRevision))
            default: break
            }
        }
        #expect(order == ["底图", step.say, "接下来。"])
        #expect(state.renderingErrors.isEmpty)
        #expect(state.plan.steps.count == 2)
        let given = try #require(state.plan.steps.first)
        let highlighted = given.syncActions.filter { $0.zone == .zoneVisual && !$0.resolvedPoints.isEmpty }
        #expect(highlighted.contains { $0.target?.contains("ABD") == true })
        #expect(transport.requests.count == 3)
    }

    @Test("两次备图仍无点时拒绝空白开讲，普通计算和已自带图形的首拍不额外补图")
    func noBlindPlayback() async throws {
        let transport = PhotoTurnTransport()
        let client = LessonModelClient(transport: transport)
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .vectorBoard
        let stream = client.runPhotoTurn(request, source: source)
        let (board, lesson) = try await transport.awaitBothRequests()
        let blank = LessonStep(say: "", problemText: "如图，△KLR 为等边三角形。")
        let answer = try transport.output(for: lesson)
        answer.yield(.speechPreview(identity: lesson.identity, index: 0, say: "不能提前播放"))
        answer.yield(.stepValidated(identity: lesson.identity, index: 0,
                                    step: LessonStep(say: "看这个三角形。", focus: [.init(target: "∠KLR")])))
        answer.finish()
        try transport.output(for: board).yield(.stepValidated(identity: board.identity, index: 0, step: blank))
        try await transport.wait { transport.requests.count == 3 }
        let retry = try #require(transport.requests.last)
        try transport.output(for: retry).yield(.stepValidated(identity: retry.identity, index: 0, step: blank))
        do {
            for try await _ in stream { Issue.record("缺图不应放行语音或板书") }
            Issue.record("未上报补图失败")
        } catch let missing as LessonPhotoBoard.MissingDiagram {
            #expect(missing.names.contains("K"))
        }
        let plain = LessonStep(say: "计算结果是三。", problemText: "1+2=?")
        #expect(LessonPhotoBoard.opening(source: source, prepared: nil, first: plain).missing == nil)
    }

    @Test("题干省略点名时，已有部分轮廓也必须检查首拍实际依赖")
    func partialOutlineNeedsReferencedPoint() throws {
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .vectorBoard
        let base = LessonStep(say: "", ops: [
            .init(op: .line(from: .named("B"), to: .named("C"), color: nil, dashed: false))
        ], anchors: [.init(name: "B", point: .init(x: 90, y: 240)),
                     .init(name: "C", point: .init(x: 340, y: 240))],
            problemText: "如图，求阴影部分的面积。")
        let first = LessonStep(say: "我们连接两个顶点。", ops: [
            .init(op: .line(from: .named("A"), to: .named("B"), color: nil, dashed: false))
        ])
        let result = LessonPhotoBoard.opening(source: source, prepared: base, first: first)
        #expect(result.missing?.names == ["A"])
        let angle = LessonStep(say: "看这个角。", focus: [.init(target: "∠ABC")])
        #expect(LessonPhotoBoard.opening(source: source, prepared: base, first: angle).missing?.names == ["A"])
        var valid = first
        valid.ops.append(.init(op: .define(name: "A", expr: .mid(.named("B"), .named("C")))))
        #expect(LessonPhotoBoard.opening(source: source, prepared: base, first: valid).missing == nil)
    }

    @Test("按依赖修正同一拍中先画线后定义点的顺序，不虚构缺失点，不越过清板")
    func forwardReferences() throws {
        var source = LessonSource(kind: .photoAttachment)
        source.photoLayout = .vectorBoard
        let ops: [LessonStepOperation] = [
            .init(op: .line(from: .named("R"), to: .named("S"), color: nil, dashed: false)),
            .init(op: .define(name: "R", expr: .coordinate(.init(x: 100, y: 90)))),
            .init(op: .define(name: "S", expr: .coordinate(.init(x: 235, y: 215))))
        ]
        let first = LessonStep(say: "连接 RS。", ops: ops, problemText: "画线段 RS")
        #expect(LessonPhotoBoard.opening(source: source, prepared: nil, first: first).missing == nil)
        var state = LessonState(source: source)
        #expect(LessonPhotoBoard.install(first, in: &state))
        #expect(state.originalPoints["R"] == LessonPoint(x: 100, y: 90))
        #expect(state.objects.values.contains { $0.kind == .line })
        var separated = first
        separated.ops.insert(.init(op: .clearAI), at: 1)
        let original = separated.ops
        LessonStepNormalizer.orderPointDefinitions(in: &separated, known: [:])
        #expect(separated.ops == original)
    }
}
