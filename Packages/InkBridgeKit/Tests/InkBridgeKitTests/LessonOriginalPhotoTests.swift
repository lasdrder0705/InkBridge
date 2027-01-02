import Foundation
import Synchronization
import Testing
@testable import InkBridgeKit

@Suite("拍题原图请求与向量备图")
struct LessonOriginalPhotoTests {
    private let original = LessonImageAttachment(role: "composite", data: Data("original photo".utf8))
    private let secondary = LessonImageAttachment(role: "ink", data: Data("ink layer".utf8))
    private var request: LessonModelRequest {
        .init(identity: LessonSessionIdentity(requestID: UUID()),
              endpoint: .init(baseURL: "https://photo.invalid/v1", model: "vision", authMode: .none,
                              capabilities: .init(maxImageAttachments: 1), outputProtocol: .jsonlStream),
              apiKey: "", contextPayload: .init(material: "补充说明", question: "只讲第二小题"),
              attachments: [original, secondary], requiresOriginalPhoto: true)
    }

    @Test("各协议都保留第一张原图，包括纠错时")
    func photoOnWire() throws {
        for kind in [AIProtocolKind.openai, .responses, .google, .anthropic] {
            var photo = request
            photo.endpoint.protocolKind = kind
            for repair in [nil, "补全题图"] as [String?] {
                photo.repairMessage = repair
                let body = try #require(try HTTPLessonModelTransport.buildURLRequest(for: photo).httpBody)
                let json = String(decoding: body, as: UTF8.self)
                #expect(json.contains(original.data.base64EncodedString()))
                #expect(!json.contains(secondary.data.base64EncodedString()))
                #expect(json.contains(repair ?? "只讲第二小题"))
            }
        }
    }

    @Test("有文字也不能降级、跳过空原图或拿批注替代")
    func noSilentFallback() throws {
        var photo = request
        for attachments in [[], [LessonImageAttachment(role: "composite", data: Data()), secondary]] {
            photo.attachments = attachments
            #expect(throws: LessonModelClientError.originalPhotoUnavailable) {
                _ = try HTTPLessonModelTransport.buildURLRequest(for: photo)
            }
        }
        photo.attachments = [original]
        for capabilities in [LessonProviderCapabilities(supportsVision: false), .init(maxImageAttachments: 0)] {
            photo.endpoint.capabilities = capabilities
            #expect(throws: LessonModelClientError.visionRequiredButUnsupported(model: "vision")) {
                _ = try HTTPLessonModelTransport.buildURLRequest(for: photo)
            }
        }
    }

    @Test("拍题上下文剔除历史 OCR，保留学生文字、AI 题干和已确认点")
    func isolateOCR() {
        let p = LessonPoint(x: 15, y: 25)
        var source = LessonSource(kind: .photoAttachment, summary: "旧识别 误字", ocrText: "旧识别\n误字",
                                  sourceImagePosition: .init(x: 0, y: 0, width: 350, height: 450),
                                  anchors: [.init(name: "X", boardPoint: p, origin: .ocr),
                                            .init(name: "Y", boardPoint: p, origin: .model, needsUserConfirmation: true),
                                            .init(name: "A", boardPoint: p, origin: .ocr),
                                            .init(name: "A", boardPoint: p, origin: .userConfirmed),
                                            .init(name: "B", boardPoint: p, origin: .problem)])
        let points = ["A": p, "B": p, "X": p, "Y": p]
        func payload(_ source: LessonSource) -> LessonContextPayload {
            LessonPromptBuilder.buildContext(source: source, teachingStyle: .detailed, sceneRevision: 1,
                                             originalPoints: points, visiblePoints: points.merging(["F": p]) { $1 },
                                             pointingAt: ["A", "X"], visibleObjects: [], shownHistory: [], question: "第二题")
        }
        #expect(payload(source).sourceImage != nil)
        source.photoLayout = .vectorBoard
        let result = payload(source)
        #expect(result.sourceImage == nil)
        #expect(result.material.isEmpty)
        #expect(result.pointingAt == ["A"])
        #expect(result.originalPoints.keys.sorted() == ["A", "B"])
        #expect(result.visiblePoints.keys.sorted() == ["A", "B", "F"])
        #expect(!LessonPromptBuilder.renderUserMessage(for: result).contains("旧识别"))
        source.summary = "抄录或手填的题干"
        #expect(payload(source).material == source.summary)
        #expect(payload(source).question == "第二题")
    }

    @Test("备图允许无声的向量 JSON，解题仍要求有效说话或板书")
    func silentPreparation() throws {
        let vector = #"{"has_figure":true,"problem_text":"如图，求线段长度。","anchors":{"A":[35,95],"B":[380,95]},"ops":[["line","A","B","blue"]]}"#
        var lesson = LessonStreamDecoder()
        _ = lesson.append(text: vector, final: true)
        #expect(lesson.completedStepCount == 0)
        for raw in [vector, #"{"initial_board":\#(vector),"beats":[]}"#] {
            var decoder = LessonStreamDecoder(isPhotoPreparation: true)
            let events = decoder.append(text: String(raw.prefix(55))) + decoder.append(text: String(raw.dropFirst(55)), final: true)
            let board = try #require(events.compactMap { event -> LessonStep? in
                guard case .stepValidated(_, let step) = event else { return nil }
                return step
            }.first)
            #expect(board.say.isEmpty)
            #expect(board.hasFigure == true)
            #expect(board.anchors.count == 2)
            #expect(board.ops.count == 1)
        }
        for raw in ["{}", "已经看完题目。", #"{"say":"正在准备"}"#] {
            var decoder = LessonStreamDecoder(isPhotoPreparation: true)
            _ = decoder.append(text: raw, final: true)
            #expect(decoder.completedStepCount == 0)
        }
    }

    @Test("有图标记只接受显式布尔值，兼容首步工具响应")
    func strictFigureFlag() throws {
        for (name, literal, expected) in [("has_figure", "true", Optional(true)), ("hasFigure", "false", false),
                                           ("has_figure", "0", nil), ("has_figure", "1", nil), ("hasFigure", #""false""#, nil)] {
            let args = #"{"say":"请观察","\#(name)":\#(literal)}"#
            let outcome = LessonStepNormalizer.decodeToolCall(name: LessonPrompts.boardStepToolName, argumentsJSON: args)
            guard case .validated(let step) = outcome else { Issue.record("首拍解析失败"); return }
            #expect(step.hasFigure == expected)
        }
    }

    @Test("兼容视觉服务正式文本块，思考块不能进入画板")
    func multimodalReplyBlocks() throws {
        let parts = [["type": "thinking", "text": "忽略"], ["type": "text", "text": "上"], ["type": "output_text", "text": "下"]]
        var parser = LessonSSELineParser(protocolKind: .openai)
        for key in ["delta", "message"] {
            let data = try JSONSerialization.data(withJSONObject: ["choices": [[key: ["content": parts]]]])
            let outputs = key == "delta" ? parser.parseSSEPayload(String(decoding: data, as: UTF8.self))
                                           : parser.parseWholeResponseData(data)
            #expect(outputs.contains(.textDelta("上下")))
            #expect(!outputs.contains(.textDelta("忽略")))
        }
    }

    @Test("实际并发讲题、备图和双方各一次纠错都带同一张原图")
    func parallelRequestsAndRepairs() async throws {
        final class Fixture: URLProtocol, @unchecked Sendable {
            static let calls = Mutex<[(board: Bool, body: String)]>([])
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func stopLoading() {}

            override func startLoading() {
                var data = request.httpBody ?? Data()
                if data.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var bytes = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let count = stream.read(&bytes, maxLength: bytes.count)
                        if count <= 0 { break }
                        data.append(contentsOf: bytes.prefix(count))
                    }
                }
                guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let messages = body["messages"] as? [[String: Any]],
                      let prompt = messages.first?["content"] as? String,
                      let url = request.url else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                    return
                }
                let board = prompt == LessonPhotoBoard.preparationPrompt
                let repair = Self.calls.withLock { calls in
                    let again = calls.contains { $0.board == board }
                    calls.append((board, String(decoding: data, as: UTF8.self)))
                    return again
                }
                let step: String
                switch (board, repair) {
                case (true, false):
                    step = #"{"has_figure":true,"problem_text":"如图，已知△ABC，求∠B。"}"#
                case (true, true):
                    step = #"{"has_figure":true,"problem_text":"如图，已知△ABC，求∠B。","anchors":{"A":[80,125],"B":[80,375],"C":[405,375]},"ops":[["poly",["A","B","C"],"blue"]]}"#
                case (false, false):
                    step = #"{"say":""}"#
                case (false, true):
                    step = #"{"say":"请看三角形的角 B。","has_figure":true}"#
                }
                let content = [["type": "text", "text": step + "\n"]]
                let delta = ["choices": [["delta": ["content": content]]]]
                let json = try! JSONSerialization.data(withJSONObject: delta)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": "text/event-stream"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("data: \(String(decoding: json, as: UTF8.self))\n\ndata: [DONE]\n\n".utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
        Fixture.calls.withLock { $0.removeAll() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = LessonModelClient(transport: HTTPLessonModelTransport(session: session))
        var source = LessonSource(kind: .photoAttachment, summary: "旧识别错误", ocrText: "旧识别错误")
        source.photoLayout = .vectorBoard
        source.directPhoto = true
        var photo = request
        photo.contextPayload.material = source.summary
        photo.requiresOriginalPhoto = false  // 外部入口漏设时也要从题源推断。
        var prepared: LessonStep?
        var spoken: [LessonStep] = []
        for try await event in client.runPhotoTurn(photo, source: source, preparationTimeout: .seconds(3)) {
            switch event {
            case .prepared(let board): prepared = board
            case .lesson(.stepValidated(_, _, let step)):
                #expect(prepared != nil)
                spoken.append(step)
            default: break
            }
        }
        #expect(prepared?.anchors.count == 3)
        #expect(prepared?.ops.count == 1)
        #expect(spoken.map(\.say) == ["请看三角形的角 B。"])
        let calls = Fixture.calls.withLock { $0 }
        #expect(calls.filter(\.board).count == 2)
        #expect(calls.filter { !$0.board }.count == 2)
        for call in calls {
            #expect(call.body.contains(original.data.base64EncodedString()))
            #expect(!call.body.contains(secondary.data.base64EncodedString()))
            #expect(call.body.contains("只讲第二小题"))
            #expect(!call.body.contains("旧识别错误"))
        }
    }
}
