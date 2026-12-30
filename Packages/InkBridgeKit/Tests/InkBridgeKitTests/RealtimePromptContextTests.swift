import Foundation
import Testing
@testable import InkBridgeKit

/// 只在测试专用的 URLSession 内截获 bytes(for:)；没有任何真实网络或密钥。
private final class SkydiveTestProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [(Int, String)] = []
    nonisolated(unsafe) private static var bodies: [Data] = []

    static func session(_ script: [(Int, String)]) -> URLSession {
        lock.withLock {
            replies = script
            bodies.removeAll()
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SkydiveTestProtocol.self]
        return URLSession(configuration: config)
    }

    static func requests() throws -> [[String: Any]] {
        try lock.withLock {
            try bodies.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let (status, reply) = Self.lock.withLock {
            Self.bodies.append(body)
            return Self.replies.isEmpty ? (500, "unexpected call") : Self.replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct RealtimePromptContextTests {
    private let config = RealtimeSessionConfig(transportKind: .streamingFallback, protocolKind: .openai,
                                                baseURL: "https://skydive.invalid/v1", model: "k3.2-flash", apiKey: "")
    private let action = #"{"tool":"draw_shape","kind":"triangle","points":[{"x":350,"y":280},{"x":260,"y":460},{"x":440,"y":460}]}"#

    private func successfulReply() throws -> (Int, String) {
        let object = ["choices": [["delta": ["content": action]]]]
        let json = try JSONSerialization.data(withJSONObject: object)
        return (200, "data: \(String(decoding: json, as: UTF8.self))\n\ndata: [DONE]\n\n")
    }

    private func frame(_ turn: Int) -> RealtimeVisualFrame {
        let geometry = #"{"viewport_size":[1024,768],"visible_pages":[{"page":3,"bbox_1000":[55,0,954,1000]}],"visible_plots":[{"id":"G1","kind":"ellipse","equation":"x²/25+y²/9=1","bbox_1000":[87,255,695,887]}],"visible_polygons":[{"id":"P1","vertices_1000":[[102,833],[230,375],[457,864]]}]}"#
        let meta = RealtimeLaserContextMetadata(
            gestureKind: .point, laserBox: .init(x: 0, y: 0, width: 0, height: 0),
            suggestedWriteZone: .init(x: 0.1, y: 0.3, width: 0.5, height: 0.3),
            structuredSnippet: String(repeating: "旧笔记", count: 3_000) + "\n\(geometry)\n[last_ai_figure_box_1000: 原位置]"
        )
        return RealtimeVisualFrame(jpegData: Data("image-\(turn)".utf8),
                                   viewportSize: CGSize(width: 1024, height: 768), laserMetadata: meta)
    }

    private func send(_ turn: Int, using transport: StreamingVoiceFallbackTransport) async -> (actions: Int, error: String?) {
        var actions = 0
        var error: String?
        await transport.sendVisualFrame(frame(turn))
        await transport.sendTextUtterance("第\(turn)轮，标注椭圆")
        for await event in transport.events {
            switch event {
            case .actionCommitted: actions += 1
            case let .error(reason, _): error = reason
            case .stateChanged(.listening): return (actions, error)
            default: break
            }
        }
        return (actions, error)
    }

    @Test("多轮 Kimi 仅报 400 时，保留当前截图和完整几何，后续工具追问无需重启")
    func recoverKimiSession() async throws {
        let success = try successfulReply()
        let session = SkydiveTestProtocol.session(Array(repeating: success, count: 12)
            + [(400, "")] + Array(repeating: success, count: 20))
        defer { session.invalidateAndCancel() }
        let transport = StreamingVoiceFallbackTransport(config: config, session: session)
        for turn in 1...32 {
            let result = await send(turn, using: transport)
            #expect(result.actions == 1 && result.error == nil)
        }
        let requests = try SkydiveTestProtocol.requests()
        try #require(requests.count == 33)
        for (index, body) in requests.enumerated() {
            let turn = index < 13 ? index + 1 : index
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.count <= 14)
            #expect(messages.dropFirst().dropLast().allSatisfy { $0["content"] is String })
            let content = try #require(messages.last?["content"] as? [[String: Any]])
            let image = try #require((content.last?["image_url"] as? [String: String])?["url"])
            #expect(image == "data:image/jpeg;base64," + frame(turn).jpegData.base64EncodedString())
            let text = try #require(content.first?["text"] as? String)
            #expect(text.contains("[102,833],[230,375],[457,864]") && text.contains("x²/25+y²/9=1"))
            #expect(text.contains("visible_pages") && text.contains("last_ai_figure_box_1000"))
            #expect(text.hasSuffix("第\(turn)轮，标注椭圆"))
            if index >= 13 {
                #expect(messages.count == 2)
                #expect(text.contains("第\(turn - 1)轮") && text.contains("triangle"))
            } else if index > 0 {
                #expect(messages[messages.count - 2]["content"] as? String == action)
            }
        }
    }

    @Test("长度或历史角色报错时只恢复一次，保留思考参数和图像",
          arguments: [#"{"error":{"code":"context_length_exceeded","message":"too many tokens"}}"#,
                      #"{"error":{"message":"missing reasoning_content in assistant message at index 2"}}"#])
    func recoverExplicitError(error: String) async throws {
        let success = try successfulReply()
        let session = SkydiveTestProtocol.session([success, (400, error), success])
        defer { session.invalidateAndCancel() }
        let transport = StreamingVoiceFallbackTransport(config: config, session: session)
        _ = await send(1, using: transport)
        let result = await send(2, using: transport)
        #expect(result.actions == 1 && result.error == nil)
        let requests = try SkydiveTestProtocol.requests()
        try #require(requests.count == 3)
        let recovered = requests[2]
        #expect(recovered["reasoning_effort"] as? String == requests[1]["reasoning_effort"] as? String)
        let messages = try #require(recovered["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages.allSatisfy { $0["reasoning_content"] == nil })
        let content = try #require(messages.last?["content"] as? [[String: Any]])
        #expect(content.last?["image_url"] != nil)
        #expect((content.first?["text"] as? String)?.contains("第1轮") == true)
    }

    @Test("具体无关 400 不试错、不泄露正文、不永久关图。恢复再失败也不串联重试")
    func errorIsolation() async throws {
        let success = try successfulReply()
        let bad = #"{"error":{"message":"invalid parameter https://private.invalid sk-fixture-123 笔记原文"}}"#
        let session = SkydiveTestProtocol.session([success, (400, bad), (400, ""), (400, bad), success])
        defer { session.invalidateAndCancel() }
        let transport = StreamingVoiceFallbackTransport(config: config, session: session)
        _ = await send(1, using: transport)
        for turn in 2...3 {
            let result = await send(turn, using: transport)
            let error = try #require(result.error)
            #expect(result.actions == 0 && error.contains("400"))
            #expect(!error.contains("private") && !error.contains("sk-") && !error.contains("原文"))
            #expect(try SkydiveTestProtocol.requests().count == (turn == 2 ? 2 : 4))
        }
        let result = await send(4, using: transport)
        #expect(result.actions == 1 && result.error == nil)
        let requests = try SkydiveTestProtocol.requests()
        try #require(requests.count == 5)
        let messages = try #require(requests.last?["messages"] as? [[String: Any]])
        #expect(messages.count == 4)
        #expect(messages[1]["content"] as? String == "第1轮，标注椭圆")
        #expect((messages.last?["content"] as? [[String: Any]])?.last?["image_url"] != nil)
    }

    @Test("流内 400 已落笔时不重放，空输出不写入 assistant 历史")
    func errorAfterOutput() async throws {
        let success = try successfulReply()
        let partial = success.1.replacingOccurrences(of: "[DONE]", with: #"{"error":{"code":400,"message":"context length exceeded"}}"#)
        let thoughtOnly = #"{"choices":[{"message":{"content":"","reasoning_content":"仅推理片段"}}]}"#
        let session = SkydiveTestProtocol.session([(200, partial), (200, "data: [DONE]\n\n"), (200, thoughtOnly), success])
        defer { session.invalidateAndCancel() }
        let transport = StreamingVoiceFallbackTransport(config: config, session: session)
        let first = await send(1, using: transport)
        #expect(first.actions == 1 && first.error?.contains("400") == true)
        let second = await send(2, using: transport)
        #expect(second.actions == 0 && second.error != nil)
        let third = await send(3, using: transport)
        #expect(third.actions == 0 && third.error != nil)
        _ = await send(4, using: transport)
        let requests = try SkydiveTestProtocol.requests()
        #expect(requests.count == 4)
        #expect((requests.last?["messages"] as? [[String: Any]])?.count == 2)
    }

    @Test("仅明确不支持图片且纯文本请求成功后才关闭视觉。拒绝思考参数、单张图损坏不影响后续传图")
    func selectiveRetry() async throws {
        let success = try successfulReply()
        let session = SkydiveTestProtocol.session([
            (400, #"{"error":{"message":"unsupported parameter: reasoning_effort"}}"#), success,
            (400, #"{"error":{"message":"invalid image format"}}"#),
            (400, #"{"error":{"message":"model does not support image input"}}"#), success, success
        ])
        defer { session.invalidateAndCancel() }
        let transport = StreamingVoiceFallbackTransport(config: config, session: session)
        for turn in 1...4 {
            let result = await send(turn, using: transport)
            #expect((result.error != nil) == (turn == 2))
        }
        let requests = try SkydiveTestProtocol.requests()
        try #require(requests.count == 6)
        for (index, request) in requests.enumerated() {
            let messages = try #require(request["messages"] as? [[String: Any]])
            #expect((request["reasoning_effort"] != nil) == (index == 0))
            if index < 4 {
                #expect((messages.last?["content"] as? [[String: Any]])?.last?["image_url"] != nil)
            } else {
                #expect((messages.last?["content"] as? String)?.contains("visible_polygons") == true)
            }
        }
    }

    @Test("超长问答保留成对历史，不截断 NDJSON，几何对象保留最新图的完整坐标")
    func boundedPrompt() throws {
        var messages: [RealtimePromptContext.Message] = [("assistant", "孤立")]
        for index in 1...80 {
            let answer = String(repeating: action + "\n", count: 20)
            messages.append(("user", "第\(index)轮" + String(repeating: "追问", count: 1_000)))
            messages.append(("assistant", answer))
        }
        messages += [("user", "空响应"), ("assistant", "  ")]
        let bounded = RealtimePromptContext.history(messages)
        #expect(bounded.map(\.role) == ["user", "assistant"])
        #expect(bounded[0].text.hasPrefix("第80轮"))
        #expect(bounded[1].text.split(separator: "\n").allSatisfy { $0 == action })
        #expect(bounded.reduce(0) { $0 + $1.text.utf8.count } <= 3_840)
        let plots = (1...60).map { ["id": "G\($0)", "kind": "ellipse", "equation": "x²/25+y²/9=1"] }
        let geometry: [String: Any] = [
            "visible_plots": plots,
            "visible_polygons": [["id": "P1", "vertices_1000": [[101,209],[440,888],[509,121]]]],
            "visible_pages": [["page": 2, "bbox_1000": [10,20,697,813]]],
            "viewport_size": [1024, 768]
        ]
        let data = try JSONSerialization.data(withJSONObject: geometry)
        let snippet = RealtimePromptContext.snippet(String(decoding: data, as: UTF8.self), compact: true)
        #expect(snippet.utf8.count <= 2_200)
        let compact = try #require(JSONSerialization.jsonObject(with: Data(snippet.utf8)) as? [String: Any])
        #expect((compact["visible_plots"] as? [[String: String]])?.first?["id"] == "G1")
        #expect((compact["visible_polygons"] as? [[String: Any]])?.first?["vertices_1000"] as? [[Int]] == [[101,209],[440,888],[509,121]])
        #expect(compact["visible_pages"] != nil && compact["viewport_size"] != nil)
    }
}
