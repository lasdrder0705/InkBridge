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
