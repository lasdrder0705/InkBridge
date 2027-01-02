// swiftc -swift-version 5 native/Model*.swift native/{AuthoringBridges,NotebookLink,Library}.swift tests/GatewayTests.swift -o build/GatewayTests
import Foundation

// 请求在 URLProtocol 内完成。使用回环、.invalid 和同源测试地址，禁止向模型服务发出真实请求。
private final class MockModelProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case text(Int, String)
        case data([Data], length: Int?)
        case stream([Data], finish: Bool)
        case paced([Data], intervalMS: Int, finish: Bool, mime: String = "text/event-stream")
        case redirect
        case error(URLError)
        case hold
    }

    private static let lock = NSLock()
    private static var response: Response = .text(200, "{}")
    private static var pages:[Response]=[]
    private static var requests: [URLRequest] = []

    static func prepare(_ response: Response) {
        lock.withLock { self.response = response;pages=[] }
    }
    static func queue(_ replies:[Response]) {
        lock.withLock {pages=replies;response = .error(URLError(.badServerResponse))}
    }

    static var count: Int { lock.withLock { requests.count } }
    static var last: URLRequest { lock.withLock { requests.last! } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let result = Self.lock.withLock {
            Self.requests.append(request)
            return Self.pages.isEmpty ? Self.response : Self.pages.removeFirst()
        }
        let url = request.url!
        func reply(_ status: Int, _ chunks: [Data], _ length: Int?,
                   type: String = "application/json", finish: Bool = true) {
            var headers = ["Content-Type": type, "Set-Cookie": "test_cookie=mock; Path=/"]
            if let length { headers["Content-Length"] = String(length) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            if finish {client?.urlProtocolDidFinishLoading(self)}
        }
        switch result {
        case .text(let status, let body): reply(status, [Data(body.utf8)], nil)
        case .data(let chunks, let length): reply(200, chunks, length)
        case .stream(let chunks, let finish): reply(200,chunks,nil,type:"text/event-stream; charset=utf-8",finish:finish)
        case .paced(let chunks, let intervalMS, let finish, let mime):
            let headers = ["Content-Type": "\(mime); charset=utf-8"]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                for (index, chunk) in chunks.enumerated() {
                    if index > 0 { Thread.sleep(forTimeInterval: Double(intervalMS) / 1000.0) }
                    guard let self, !self.stopped else { return }
                    self.client?.urlProtocol(self, didLoad: chunk)
                }
                if finish, let self, !self.stopped { self.client?.urlProtocolDidFinishLoading(self) }
            }
        case .redirect:
            let target = URL(string: "http://127.0.0.1:9/forbidden")!
            let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        case .error(let error): client?.urlProtocol(self, didFailWithError: error)
        case .hold: break
        }
    }

    private var didStop = false
    private var stopped: Bool { Self.lock.withLock { didStop } }
    override func stopLoading() { Self.lock.withLock { didStop = true } }
}

// 模拟 iPad 切后台/半开 TCP 导致 stopLoading() 后底层迟迟不回调 didFailWithError 的场景。
private final class HalfOpenStubbornProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var startedCount = 0
    static var count: Int { lock.withLock { startedCount } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.startedCount += 1 }
        // 发送响应头后故意挂住，且 stopLoading 不上报任何错误以验证 cancelGraceTimeout 兜底
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    override func stopLoading() {
        // 故意保持静默模拟半开连接僵死
    }
}

@MainActor
private final class MemoryConnectionStore: ModelConnectionStoring {
    var data: Data?
    var fails = false
    private func check() throws {
        if fails { throw NSError(domain: "sample-fixture-123", code: 1) }
    }
    func read() throws -> Data? { try check(); return data }
    func save(_ data: Data) throws { try check(); self.data = data }
    func remove() throws { try check(); data = nil }
}

@main
private struct GatewayTests {
    private static let secret = "sample-fixture-123"
    private static let base = "http://127.0.0.1:9/v1"
    private static let payload = ["body": #"{"model":"test-model","messages":[{"role":"user","content":"中文"}]}"#]

    @MainActor
    private static func rejected(_ hint: String, _ operation: () async throws -> [String: Any]) async {
        do {
            _ = try await operation()
            fatalError("未拒绝预期失败的请求，检查 \(hint)")
        } catch {
            precondition(error.localizedDescription.contains(hint), "错误提示应包含 \(hint)")
            precondition(!error.localizedDescription.contains(secret) && !String(describing: error).contains(secret))
        }
    }

    @MainActor
    private static func expectTimeout(_ expected: String, _ operation: () async throws -> [String: Any]) async {
        let before = MockModelProtocol.count
        do {
            _ = try await operation()
            fatalError("未触发预期超时 \(expected)")
        } catch ModelGatewayError.timeout(let phase) {
            precondition(phase.bridgeResponse == ["modelError": "timeout", "phase": expected])
            precondition(ModelGatewayError.timeout(phase).localizedDescription.contains("超时"))
            precondition(MockModelProtocol.count == before + 1, "超时不能在传输层悄悄重发请求")
        } catch {
            fatalError("未收到正确的超时分型 \(expected)")
        }
    }

    @MainActor
    private static func waitForStart(after count: Int) async throws {
        for _ in 0..<200 {
            if MockModelProtocol.count > count { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("模拟请求未开始")
    }

    @MainActor
    static func main() async throws {
        let gateway = ModelGateway(testProtocol: MockModelProtocol.self, responseLimit: 1024)
        func settings(_ provider: String = "openai", _ url: String = base, _ key: String = secret,
                      _ model: String = "test-model") -> [String: Any] {
            ["provider": provider, "baseURL": url, "model": model, "key": key]
        }

        await rejected("配置") { try await gateway.request(payload) }
        for (provider, expected) in [
            ("openai", "https://api.openai.com/v1"),
            ("anthropic", "https://api.anthropic.com/v1"),
            ("google", "https://generativelanguage.googleapis.com/v1beta")
        ] {
            await rejected("密钥") { try gateway.configure(settings(provider, "", "")) }
            let info = try gateway.configure(settings(provider, "", provider+"-fixture"))
            precondition(info["baseURL"] as? String == expected)
            precondition(Set(info.keys) == ["provider", "baseURL", "model", "hasKey"])
        }
        for invalid in ["http://example.invalid/v1", "http://localhost.example.invalid", "http://127.0.0.1@example.invalid",
                        "https://name:password@example.invalid", "https://example.invalid?key=bad",
                        "https://example.invalid/#x", "file:///tmp/model", "https://example.invalid:65536/v1",
                        "https://example.invalid/../api", "https://example.invalid/%2fsecret",
                        "https://example.invalid/v1\r\nX-Test: x"] {
            await rejected("地址") { try gateway.configure(settings("openai", invalid)) }
        }
        await rejected("密钥") { try gateway.configure(settings("openai", base, "fixture\r\nX-Extra: injected")) }
        for model in ["../escaped", "models/x", "x:generateContent", "x%2Fz", "x?name=1", ".", ""] {
            await rejected("模型") { try gateway.configure(settings("google", base, secret, model)) }
        }
        precondition(MockModelProtocol.count == 0)

        let info = try gateway.configure(settings("openai", base + "/chat/completions/"))
        precondition(info["baseURL"] as? String == base && info["hasKey"] as? Bool == true)
        precondition(!String(describing: info).contains(secret))
        for params: [String: Any] in [
            ["body": "{}"], ["body": "[]"], ["body": "bad"], ["body": #"{"model":"wrong"}"#],
            ["body": payload["body"]!, "url": base], ["body": payload["body"]!, "headers": ["X-Extra": "1"]],
            ["body": payload["body"]!, "method": "GET"]
        ] {
            await rejected("正文") { try await gateway.request(params) }
        }
        await rejected("过大") { try await gateway.request(["body": String(repeating: "a", count: 4 * 1024 * 1024 + 1)]) }
        precondition(MockModelProtocol.count == 0)
        MockModelProtocol.prepare(.text(200, #"{"message":"已收到"}"#))
        let success = try await gateway.request(payload)
        precondition(success["status"] as? Int == 200 && success["body"] as? String == #"{"message":"已收到"}"#)
        let first = MockModelProtocol.last
        precondition(first.httpMethod == "POST" && first.url?.absoluteString == base + "/chat/completions")
        precondition(first.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret)
        precondition(first.value(forHTTPHeaderField: "Content-Type") == "application/json")
        precondition(first.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        let generation = ModelTransfer.sessionConfiguration(for: first)
        let resourceTimeout = URLSessionConfiguration.ephemeral.timeoutIntervalForResource
        precondition(!first.httpShouldHandleCookies && first.timeoutInterval == 150)
        precondition(generation.timeoutIntervalForRequest == 150 &&
                     generation.timeoutIntervalForResource == resourceTimeout && resourceTimeout >= 24 * 3600)
        let reasoning = #"{"choices":[{"message":{"role":"assistant","reasoning_content":"检查页面布局","content":"完成"}}]}"#
        MockModelProtocol.prepare(.text(200, reasoning))
        let publicReply = try await gateway.request(payload)
        precondition(publicReply["body"] as? String == reasoning)
        MockModelProtocol.prepare(.text(200, #"{"choices":[{"message":{"reasoning_content":"\u0073ample-fixture-123"}}]}"#))
        await rejected("认证信息") { try await gateway.request(payload) }
        MockModelProtocol.prepare(.text(200, "{}"))
        let isolated = ModelGateway(testProtocol: MockModelProtocol.self)
        await rejected("配置") { try await isolated.request(payload) }

        let same = try gateway.configure(["provider": "openai", "baseURL": base, "model": "test-model"])
        precondition(same["hasKey"] as? Bool == true)
        let sameHost = try gateway.configure(settings("openai", "http://127.0.0.1:9/changed/v1"))
        precondition(sameHost["hasKey"] as? Bool == true)
        await rejected("密钥") { try gateway.configure(settings("openai", "https://example.invalid/v1")) }
        let changed = try gateway.configure(settings("openai", "https://localhost:9/v1"))
        precondition(changed["hasKey"] as? Bool == false)
        _ = try await gateway.request(payload)
        precondition(MockModelProtocol.last.value(forHTTPHeaderField: "Authorization") == nil)
        await rejected("密钥") { try gateway.configure(settings("openai", "https://example.invalid/v1", "")) }

        _ = try gateway.configure(settings("anthropic", base + "/messages/"))
        await rejected("正文") { try await gateway.request(["body": #"{"model":"other"}"#]) }
        let beforeRetry = MockModelProtocol.count
        MockModelProtocol.queue([
            .text(429, #"{"error":"限流1"}"#),
            .text(503, #"{"error":"维护中"}"#),
            .text(200, #"{"ok":true}"#)
        ])
        let recovered = try await gateway.request(payload)
        precondition(recovered["status"] as? Int == 200 && MockModelProtocol.count == beforeRetry + 3)
        MockModelProtocol.prepare(.text(429, #"{"error":"请稍后再试"}"#))
        let limited = try await gateway.request(payload)
        precondition(limited["status"] as? Int == 429 && limited["body"] as? String == #"{"error":"请稍后再试"}"#)
        let anthropic = MockModelProtocol.last
        precondition(anthropic.url?.absoluteString == base + "/messages")
        precondition(anthropic.value(forHTTPHeaderField: "x-api-key") == secret)
        precondition(anthropic.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        precondition(anthropic.value(forHTTPHeaderField: "Cookie") == nil && anthropic.value(forHTTPHeaderField: "Authorization") == nil)
        let endpoint = base + "/models/test-model:generateContent"
        let google = try gateway.configure(settings("google", endpoint, "google-fixture-key"))
        precondition(google["baseURL"] as? String == base)
        MockModelProtocol.prepare(.text(200, "{}"))
        _ = try await gateway.request(["body": #"{"contents":[]}"#])
        let googleRequest = MockModelProtocol.last
        precondition(googleRequest.url?.absoluteString == endpoint && googleRequest.url?.query == nil)
        precondition(googleRequest.value(forHTTPHeaderField: "x-goog-api-key") == "google-fixture-key")
        precondition(googleRequest.value(forHTTPHeaderField: "x-api-key") == nil)

        _ = try gateway.configure(settings())
        for response in [MockModelProtocol.Response.text(200, secret), .text(401, "Bearer " + secret),
                         .text(200, #"{"nested":["\u0073ample-fixture-123"]}"#),
                         .text(400, "%73ample-fixture-123"), .text(500, Data(secret.utf8).base64EncodedString())] {
            MockModelProtocol.prepare(response)
            await rejected("认证信息") { try await gateway.request(payload) }
        }
        MockModelProtocol.prepare(.error(URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: secret])))
        await rejected("无法连接") { try await gateway.request(payload) }
        MockModelProtocol.prepare(.error(URLError(.timedOut)))
        await expectTimeout("transport") { try await gateway.request(payload) }
        MockModelProtocol.prepare(.data([Data([0xff])], length: nil))
        await rejected("有效") { try await gateway.request(payload) }
        MockModelProtocol.prepare(.data([Data()], length: 1025))
        await rejected("过大") { try await gateway.request(payload) }
        MockModelProtocol.prepare(.data([Data(count: 900), Data(count: 130)], length: nil))
        await rejected("过大") { try await gateway.request(payload) }

        let beforeRedirect = MockModelProtocol.count
        MockModelProtocol.prepare(.redirect)
        await rejected("重定向") { try await gateway.request(payload) }
        precondition(MockModelProtocol.count == beforeRedirect + 1)
        try await streamTests(gateway)
        try await liveDisplayTests(gateway)
        try await streamWatchdogAndPhaseTests()
        try await providerStreamTests()
        try await parallelTests(gateway)
        try await workshopRunTests()
        for mode in ["cancel", "parent", "clear"] {
            let before = MockModelProtocol.count
            MockModelProtocol.prepare(.hold)
            let pending = Task { try await gateway.request(payload) }
            try await waitForStart(after: before)
            await rejected("尚未完成") { try await gateway.request(payload) }
            if mode == "cancel" { gateway.cancel() }
            else if mode == "parent" { pending.cancel() }
            else { gateway.clear() }
            await rejected("取消") { try await pending.value }
        }
        await rejected("配置") { try await gateway.request(payload) }
        print("通过模型地址、认证头、配置隔离、密钥回显、错误、大小限制、重定向及取消测试。")
        try await persistenceTests()
        try await catalogTests()
        try await unifiedProviderTests()
        try await voiceInputBridgeTests()
    }

    @MainActor
    private static func streamTests(_ gateway: ModelGateway) async throws {
        let options=["body":#"{"model":"test-model","stream":true}"#,"runID":"stream"]
        let head=": ok\r\n\r\ndata: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\r\n\r\n"
        func delta(_ value:String)->String {"data: {\"choices\":[{\"index\":0,\"delta\":{\(value)}}]}\r\n\r\n"}
        let start=head+delta(#""reasoning_content":"思考""#)
        let text=start+delta(#""content":"A😀""#)+delta(#""tool_calls":[{"index":0,"id":"id","function":{"name":"f","arguments":"{}"}}]"#)
            + delta(#""reasoning_details":[{"text":"b"},{"summary":"cd"}]"#)+"data: [DONE]\n\n"
        var counts=[Int](),times=[Int]()
        let report:ModelProgress = {count,time in counts.append(count);times.append(time)}
        // 模拟在多字节字符内部、CR/LF 中间分包，最终返回原文，期间只记录正文字节。
        MockModelProtocol.prepare(.stream(text.utf8.map{Data([$0])},finish:true))
        let reply=try await gateway.request(options,progress:report)
        precondition(reply["body"] as? String==text && counts.last=="思考A😀{}bcd".utf8.count)
        precondition(Set(times).count==1 && times[0]>=0 && zip(counts,counts.dropFirst()).allSatisfy(<))
        precondition(MockModelProtocol.last.value(forHTTPHeaderField:"Accept")?.contains("text/event-stream")==true)
        let before=counts.count
        MockModelProtocol.prepare(.text(200,#"{"choices":[{"message":{"content":"JSON"}}]}"#))
        _ = try await gateway.request(options,progress:report)
        precondition(counts.count==before)
        // 确保响应还未结束就有进度，停止后允许用同一会话立即重启。
        MockModelProtocol.prepare(.stream([Data(start.utf8)],finish:false))
        let pending=Task {try await gateway.request(options,progress:report)}
        for _ in 0..<200 where counts.count==before {try await Task.sleep(for:.milliseconds(5))}
        precondition(counts.count==before+1 && counts.last=="思考".utf8.count)
        gateway.cancel(runID:"stream")
        await rejected("取消") {try await pending.value}
        for format in [#""content":"%""#, #""reasoning_content":"%""#, #""refusal":"%""#,
                       #""reasoning_details":[{"index":1,"text":"%"}]"#,
                       #""tool_calls":[{"index":0,"function":{"arguments":"%"}}]"#] {
            let leaked=delta(format.replacingOccurrences(of:"%",with:#"\u0073ample-"#))
                + delta(#""reasoning":"其他""#)+delta(format.replacingOccurrences(of:"%",with:"fixture-123"))
            MockModelProtocol.prepare(.stream([Data(leaked.utf8)],finish:true))
            await rejected("认证信息") { try await gateway.request(options) }
        }
        MockModelProtocol.prepare(.stream([Data(count:1025)],finish:true))
        await rejected("过大") {try await gateway.request(options)}
        print("通过流式进度、分包、取消、JSON 兼容、跨事件密钥回显与大小限制测试。")
    }

    @MainActor
    private static func liveDisplayTests(_ gateway:ModelGateway) async throws {
        let options=["body":#"{"model":"test-model","stream":true}"#,"runID":"live"]
        func event(_ delta:String,_ index:Int=0)->String {
            "data: {\"choices\":[{\"index\":\(index),\"delta\":{\(delta)}}]}\r\n\r\n"
        }
        let thought=event(#""reasoning_content":"实时😀","reasoning":"重复","signature":"签名""#)
        let answer=event(#""content":"第一段""#)+event(#""content":"，第二段""#)
        let tool=event(#""tool_calls":[{"index":0,"function":{"name":"write_document","arguments":"不可显示"}}]"#)
        let details=event(#""reasoning_details":[{"type":"reasoning.encrypted","data":"不可显示"},{"index":2,"type":"reasoning.summary","summary":"摘要"}]"#)
            + event(#""reasoning_details":[{"index":2,"summary":"可见"}]"#)
        let other=event(#""content":"其他选择""#,1)+event(#""refusal":"拒绝""#)
        var result=ModelDisplayDelta(), sequences=[Int]()
        let observe:ModelDisplay={n,part in
            sequences.append(n)
            result.append(part)
        }
        // The receiver cannot wait for a final response or even a second
        // network callback to deliver the visible prefix of a paused stream.
        for (data,showThoughts,showAnswer,reasoning,content,isSummary) in [
            (thought+other+answer+tool,true,true,"实时😀","第一段，第二段",false),
            (details+answer+tool,true,false,"摘要可见","",true),
            (thought+answer+tool,false,true,"","第一段，第二段",false),
            (thought+answer+tool,false,false,"","",false)
        ] {
            result=ModelDisplayDelta()
            sequences=[]
            MockModelProtocol.prepare(.stream(data.utf8.map{Data([$0])},finish:false))
            let pending=Task {try await gateway.request(options,display:observe,showThoughts:showThoughts,showAnswer:showAnswer)}
            for _ in 0..<250 where !result.writing {try await Task.sleep(for:.milliseconds(5))}
            precondition(result.thought==reasoning && result.summary==isSummary && result.text==content)
            precondition(result.writing && sequences==Array(1...sequences.count))
            gateway.cancel(runID:"live")
            await rejected("取消") {try await pending.value}
        }
        sequences=[]
        for reply in [MockModelProtocol.Response.text(200,#"{"choices":[{"message":{"content":"一次性"}}]}"#),
                      .text(400,answer),.stream([Data(("event: error\n"+answer).utf8)],finish:true),
                      .stream([Data(("data: [DONE]\n\n"+answer).utf8)],finish:true)] {
            MockModelProtocol.prepare(reply)
            _ = try await gateway.request(options,display:observe)
        }
        try await Task.sleep(for:.milliseconds(55))
        precondition(sequences.isEmpty)

        for form in [secret,Data(secret.utf8).base64EncodedString(),"%73ample-fixt%75re-123"] {
            for split in 1..<form.count {
                var filter=ModelTextFilter(key:secret)
                let visible=try filter.take("中文 100% "+form.prefix(split))
                precondition(visible=="中文 100% ")
                do {
                    _=try filter.take(String(form.dropFirst(split)))
                    fatalError("不应显示分片回显的认证信息")
                } catch ModelGatewayError.secretEcho {}
            }
        }
        var filter=ModelTextFilter(key:secret)
        let safe=try filter.take("安全 sample-")+filter.take("正常百分数 45% ")+filter.take("正确")
        precondition(safe=="安全 sample-正常百分数 45% 正确")
        // The function arguments have a second JSON escape layer. A tool's
        // reconstructed key or value must never contain the credential.
        func call(_ arguments:String)throws->String {
            let encoded=try JSONSerialization.data(withJSONObject:arguments,options:.fragmentsAllowed)
            return "\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":"+String(decoding:encoded,as:UTF8.self)+"}}]"
        }
        for args in [#"{"html":"\u0073ample-fixture-123"}"#,#"{"nested":[{"\u0073ample-fixture-123":true}]}"#] {
            let stream=try event(call(String(args.prefix(14))))+event(call(String(args.dropFirst(14))))
            let json=try "{\"choices\":[{\"message\":{"+call(args)+"}}]}"
            for response in [MockModelProtocol.Response.stream(stream.utf8.map{Data([$0])},finish:true),.text(200,json)] {
                MockModelProtocol.prepare(response)
                await rejected("认证信息") { try await gateway.request(options,display:observe) }
            }
        }
        print("通过实时思考和正文、隐藏设置、工具与签名隔离、认证信息分包及转义、取消和迟到事件测试。")
    }

    @MainActor
    private static func streamWatchdogAndPhaseTests() async throws {
        // 1. 验证中间分片携带空字符串 finish_reason: "" 不会提前停用 live display，
        //    关闭思考展示(showThoughts=false)时仍输出 thinkingBytes/toolName/toolArgsBytes 且零泄漏思考原文。
        let emptyReasonChunks =
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"深度推导过程\"},\"finish_reason\":\"\"}]}\r\n\r\n" +
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"name\":\"write_\"}}]},\"finish_reason\":\"\"}]}\r\n\r\n" +
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"name\":\"document\",\"arguments\":\"{\\\"html\\\":\\\"<html>\"}}]},\"finish_reason\":\"\"}]}\r\n\r\n" +
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"</html>\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\r\n\r\n" +
            "data: [DONE]\r\n\r\n"
        var hiddenStream = ModelEventStream(
            provider: .openai,
            credential: ModelCredentialCheck(key: secret),
            display: ModelStreamDisplay(key: secret, showThoughts: false, showAnswer: true)
        )
        hiddenStream.consume(Data(emptyReasonChunks.utf8), final: true)
        let phase = hiddenStream.display!.drain()
        precondition(phase.thought.isEmpty && !phase.summary)
        precondition(phase.thinkingBytes == "深度推导过程".utf8.count)
        precondition(phase.writing && phase.toolName == "write_document")
        precondition(phase.toolArgsBytes == "{\"html\":\"<html></html>\"}".utf8.count)
        precondition(!hiddenStream.rejected)

        // 2. 扩展的写代码工具（replace_in_files / replace_lines / create_scaffold）也能触发 writing 态
        for toolName in ["replace_in_files", "replace_lines", "create_scaffold"] {
            var s = ModelEventStream(
                provider: .openai,
                credential: ModelCredentialCheck(key: secret),
                display: ModelStreamDisplay(key: secret, showThoughts: false, showAnswer: false)
            )
            let chunk = "data: {\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"name\":\"\(toolName)\",\"arguments\":\"{}\"}}]}}]}\r\n\r\n"
            s.consume(Data(chunk.utf8), final: true)
            let d = s.display!.drain()
            precondition(d.writing && d.toolName == toolName && d.toolArgsBytes == 2)
        }

        // 3. 隐藏思考(showThoughts=false)下若思考流中回显密钥，依然即时拦截拒绝
        let leakedHiddenThought = "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"\(secret)\"}}]}\r\n\r\n"
        var leakStream = ModelEventStream(
            provider: .openai,
            credential: ModelCredentialCheck(key: secret),
            display: ModelStreamDisplay(key: secret, showThoughts: false, showAnswer: true)
        )
        leakStream.consume(Data(leakedHiddenThought.utf8), final: true)
        precondition(leakStream.rejected)

        // 4. 真实输出停滞看门狗：空 SSE 心跳与半路卡死都必须在设定窗口内超时中断，不再无限挂起
        let fastGateway = ModelGateway(
            testProtocol: MockModelProtocol.self,
            responseLimit: 1024 * 1024,
            firstOutputTimeout: 0.08,
            streamStallTimeout: 0.08
        )
        _ = try fastGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        let streamPayload = ["body": #"{"model":"test-model","stream":true}"#, "runID": "watchdog"]

        // 4a. 仅有 SSE 注释心跳无真实输出 -> 触发首包停滞超时
        MockModelProtocol.prepare(.stream([Data(": keep-alive\r\n\r\n".utf8)], finish: false))
        await expectTimeout("first") { try await fastGateway.request(streamPayload) }
        // 部分代理把 SSE 错标成 JSON。连续心跳也不能算作首个模型输出。
        let heartbeats = Array(repeating: Data(": keep-alive\r\n\r\n".utf8), count: 30)
        MockModelProtocol.prepare(.paced(heartbeats, intervalMS: 10, finish: false, mime: "application/json"))
        await expectTimeout("first") { try await fastGateway.request(streamPayload) }

        // 4b. 输出过一段推理后中途停滞不结束 -> 触发流中途停滞超时
        let partialReasoning = "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"先思考一步\"}}]}\r\n\r\n"
        MockModelProtocol.prepare(.stream([Data(partialReasoning.utf8)], finish: false))
        await expectTimeout("stall") { try await fastGateway.request(streamPayload, showThoughts: false) }
        let objectArgs = #"{"html":"填空测试"}"#
        let objectCall = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"function\":{\"name\":\"write_document\",\"arguments\":\(objectArgs)}}]}}]}\r\n\r\n"
        var objectStream = ModelEventStream(provider: .openai, credential: ModelCredentialCheck(key: secret),
            display: ModelStreamDisplay(key: secret, showThoughts: false, showAnswer: false))
        objectStream.consume(Data(objectCall.utf8))
        precondition(objectStream.outputBytes == objectArgs.utf8.count)
        let objectDelta = objectStream.display!.drain()
        precondition(objectDelta.toolArgsBytes == objectArgs.utf8.count && objectDelta.text.isEmpty && objectDelta.writing)
        MockModelProtocol.prepare(.stream([Data(objectCall.utf8)], finish: false))
        await expectTimeout("stall") { try await fastGateway.request(streamPayload) }

        // 同一 SSE 行跨越多个超时窗口，实际数据持续到达且最后完整结束。
        // 原生只能在行结束后计入用量，不向编辑器下发任何半截工具参数。
        let longArgs = #"{"html":""# + String(repeating: "填空", count: 2048) + #""}"#
        let encoded = try JSONSerialization.data(withJSONObject: longArgs, options: .fragmentsAllowed)
        let longCall = objectCall.replacingOccurrences(of: objectArgs, with: String(decoding: encoded, as: UTF8.self)) + "data: [DONE]\n\n"
        let bytes = Data(longCall.utf8)
        let chunks = stride(from: 0, to: bytes.count, by: 1019).map { bytes[$0..<min($0 + 1019, bytes.count)] }
        let slowGateway = ModelGateway(testProtocol: MockModelProtocol.self, firstOutputTimeout: 0.16,
                                       streamStallTimeout: 0.16, maxRequestDuration: 2)
        _ = try slowGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        let before = MockModelProtocol.count
        var progressValues: [Int] = []
        MockModelProtocol.prepare(.paced(chunks, intervalMS: 35, finish: true))
        let reply = try await slowGateway.request(streamPayload, showThoughts: false, showAnswer: false,
                                                  progress: { n, _ in progressValues.append(n) })
        precondition(reply["body"] as? String == longCall && MockModelProtocol.count == before + 1)
        precondition(progressValues == [longArgs.utf8.count])

        // 4c. 慢速持续滴流不断刷新 stall 看门狗，仍受单次请求总时长上限（maxRequestDuration）硬收敛
        let totalCapGateway = ModelGateway(
            testProtocol: MockModelProtocol.self,
            responseLimit: 1024 * 1024,
            firstOutputTimeout: 0.5,
            streamStallTimeout: 0.5,
            maxRequestDuration: 0.12,
            cancelGraceTimeout: 0.05
        )
        _ = try totalCapGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        let tickChunk = Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"a\"}}]}\r\n\r\n".utf8)
        MockModelProtocol.prepare(.paced(Array(repeating: tickChunk, count: 40), intervalMS: 20, finish: false))
        await expectTimeout("duration") { try await totalCapGateway.request(streamPayload) }

        // 4d. 半开连接僵死：看门狗超时与显式 cancel(runID:) 均通过 cancelGraceTimeout 兜底在短时间内释放 continuation
        let stubbornGateway = ModelGateway(
            testProtocol: HalfOpenStubbornProtocol.self,
            responseLimit: 1024 * 1024,
            firstOutputTimeout: 0.06,
            streamStallTimeout: 0.06,
            maxRequestDuration: 5.0,
            cancelGraceTimeout: 0.05
        )
        _ = try stubbornGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        await rejected("超时") { try await stubbornGateway.request(streamPayload) }

        let cancelStubbornGateway = ModelGateway(
            testProtocol: HalfOpenStubbornProtocol.self,
            responseLimit: 1024 * 1024,
            firstOutputTimeout: 5.0,
            streamStallTimeout: 5.0,
            maxRequestDuration: 5.0,
            cancelGraceTimeout: 0.05
        )
        _ = try cancelStubbornGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        let stubbornBefore = HalfOpenStubbornProtocol.count
        let stubbornTask = Task { try await cancelStubbornGateway.request(["body": #"{"model":"test-model","stream":true}"#, "runID": "half-open"]) }
        for _ in 0..<200 where HalfOpenStubbornProtocol.count == stubbornBefore {
            try await Task.sleep(for: .milliseconds(5))
        }
        cancelStubbornGateway.cancel(runID: "half-open")
        await rejected("取消") { try await stubbornTask.value }

        // 4e. 429 重试退避 Task.sleep 期间调用 cancel(runID:)：立即取消且绝不发出下一次重试请求
        let retryGateway = ModelGateway(
            testProtocol: MockModelProtocol.self,
            responseLimit: 1024 * 1024,
            retryDelays: [.milliseconds(600), .milliseconds(600)]
        )
        _ = try retryGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        let retryBefore = MockModelProtocol.count
        MockModelProtocol.queue([
            .text(429, #"{"error":"rate_limit"}"#),
            .text(200, #"{"ok":"should_never_be_requested"}"#)
        ])
        let retryStarted = ContinuousClock.now
        let retryPending = Task { try await retryGateway.request(["body": #"{"model":"test-model"}"#, "runID": "retry-cancel"]) }
        try await waitForStart(after: retryBefore)
        try await Task.sleep(for: .milliseconds(30))
        retryGateway.cancel(runID: "retry-cancel")
        await rejected("取消") { try await retryPending.value }
        precondition(retryStarted.duration(to: .now) < .milliseconds(400), "重试退避期间 cancel(runID:) 应立即打断睡眠")
        try await Task.sleep(for: .milliseconds(40))
        precondition(MockModelProtocol.count == retryBefore + 1, "取消后绝不能再发起后续重试请求")
        precondition(retryGateway.trackedRunGenerationCountForTest == 0, "任务结束后 runGenerations 必须清零不泄漏")

        // 4f. 高并发流分片重置 armWatchdog 与 cancel(runID:) 压测：验证无未 resume 定时器释放触发 SIGTRAP，且 runGenerations 零泄漏
        let stressGateway = ModelGateway(
            testProtocol: MockModelProtocol.self,
            responseLimit: 1024 * 1024,
            firstOutputTimeout: 0.04,
            streamStallTimeout: 0.04,
            maxRequestDuration: 0.05,
            cancelGraceTimeout: 0.03
        )
        _ = try stressGateway.configure(["provider": "openai", "baseURL": base, "model": "test-model", "key": secret])
        for idx in 0..<40 {
            let runID = "stress-\(idx)"
            MockModelProtocol.prepare(.paced(Array(repeating: tickChunk, count: 30), intervalMS: 2, finish: false))
            let reqTask = Task { try await stressGateway.request(["body": #"{"model":"test-model","stream":true}"#, "runID": runID]) }
            try await Task.sleep(for: .milliseconds(idx % 7))
            stressGateway.cancel(runID: runID)
            _ = try? await reqTask.value
            // 模拟 Host.endRun 对已结束 runID 再次调用 cancel(runID:)：绝不能向 runGenerations 注入孤儿键
            stressGateway.cancel(runID: runID)
            stressGateway.cancel(runID: "never-started-\(idx)")
        }
        precondition(stressGateway.trackedRunGenerationCountForTest == 0, "高并发取消与 endRun 清理后 runGenerations 必须保持为空")

        print("通过超时分型、长工具分片、对象参数、隐藏思考、空心跳、密钥拦截、总时长上限、半开连接、取消与并发定时器测试。")
    }

    @MainActor
    private static func providerStreamTests() async throws {
        let gateway=ModelGateway(testProtocol:MockModelProtocol.self)
        let googleBody=#"{"contents":[],"stream":true}"#
        let endpoint=base+"/models/test-model:generateContent"
        let route=try ModelConfiguration(["baseURL":endpoint+"?api-version=2025-01-01","model":"test-model",
                                          "provider":"google","key":secret],previous:nil)
        let wire=try route.makeRequest(googleBody)
        precondition(wire.url?.absoluteString==base+"/models/test-model:streamGenerateContent?alt=sse&api-version=2025-01-01")
        precondition(wire.value(forHTTPHeaderField:"x-goog-api-key")==secret)
        let body=try JSONSerialization.jsonObject(with:wire.httpBody!) as? [String:Any]
        precondition(body?["stream"]==nil && body?["contents"] is [Any])
        let plain=try route.makeRequest(#"{"contents":[]}"#)
        precondition(plain.url?.absoluteString==endpoint+"?api-version=2025-01-01")

        func events(_ rows:[String])->String {rows.map{"data: "+$0+"\r\n\r\n"}.joined()}
        let responses=events([
            #"{"type":"response.reasoning_text.delta","delta":"私有内容"}"#,
            #"{"type":"response.reasoning_summary_text.delta","delta":"思😀"}"#,
            #"{"type":"response.output_text.delta","delta":"内容"}"#,
            #"{"type":"response.output_text.done","text":"不重复"}"#,
            #"{"type":"response.output_item.added","output_index":2,"item":{"type":"function_call","name":"write_document"}}"#,
            #"{"type":"response.function_call_arguments.delta","output_index":2,"delta":"{\"x\":"}"#,
            #"{"type":"response.function_call_arguments.delta","output_index":2,"delta":"1}"}"#,
            #"{"type":"response.output_item.done","output_index":2,"item":{"type":"function_call","name":"write_document","arguments":"{\"x\":1}"}}"#
        ])
        let anthropic=events([
            #"{"type":"message_start","message":{"role":"assistant","content":[]}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"redacted_thinking","data":"不显示"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"错配的增量"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"thinking","thinking":"思"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"thinking_delta","thinking":"😀"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"signature_delta","signature":"私有签名"}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"内容"}}"#,
            #"{"type":"content_block_stop","index":2}"#,
            #"{"type":"content_block_start","index":3,"content_block":{"type":"tool_use","name":"replace_text","input":{}}}"#,
            #"{"type":"content_block_delta","index":3,"delta":{"type":"input_json_delta","partial_json":"{\"x\":"}}"#,
            #"{"type":"content_block_delta","index":3,"delta":{"type":"input_json_delta","partial_json":"1}"}}"#,
            #"{"type":"content_block_stop","index":3}"#
        ])
        let google=events([
            #"{"candidates":[{"content":{"role":"user","parts":[{"text":"用户原文"}]}}]}"#,
            #"{"candidates":[{"index":0,"content":{"role":"model","parts":[{"thought":true,"text":"思😀","thoughtSignature":"私有签名"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"text":"内容"},{"inlineData":{"data":"不显示"}},{"thought":"true","text":"无效字段"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"write_file","args":{"x":1}},"thoughtSignature":"私有签名"}]}}]}"#
        ])
        let cases:[(ModelProvider,String,String,[String])]=[
            (.responses,responses,#"{"type":"response.completed","response":{"output":[]}}"#,[
                events([#"{"type":"response.completed","response":{"output":[{"type":"function_call","arguments":"{\"x\":\"\\u0073ample-fixture-123\"}"}]}}"#]),
                events([#"{"type":"response.function_call_arguments.delta","output_index":3,"delta":"{\"x\":\"\\u0073ample-"}"#,
                        #"{"type":"response.function_call_arguments.delta","output_index":4,"delta":"{}"}"#,
                        #"{"type":"response.function_call_arguments.delta","output_index":3,"delta":"fixture-123\"}"}"#])]),
            (.anthropic,anthropic,#"{"type":"message_stop"}"#,[
                events([#"{"type":"content_block_start","index":1,"content_block":{"type":"thinking","thinking":"\u0073ample-"}}"#,
                        #"{"type":"content_block_delta","index":1,"delta":{"type":"thinking_delta","thinking":"fixture-123"}}"#]),
                events([#"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","input":{}}}"#,
                        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"x\":\"\\u0073ample-"}}"#,
                        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"fixture-123\"}"}}"#])]),
            (.google,google,#"{"candidates":[{"index":0,"finishReason":"STOP"}]}"#,[
                events([#"{"candidates":[{"content":{"parts":[{"functionCall":{"args":{"\u0073ample-fixture-123":true}}}]}}]}"#]),
                events([#"{"candidates":[{"index":1,"content":{"parts":[{"text":"sample-"}]}}]}"#,
                        #"{"candidates":[{"index":0,"content":{"parts":[{"text":"干扰"}]}}]}"#,
                        #"{"candidates":[{"index":1,"content":{"parts":[{"text":"fixture-123"}]}}]}"#])])
        ]
        let foreign=events([#"{"choices":[{"delta":{"content":"错误协议","reasoning_content":"不显示"}}]}"#])
        for (provider,live,finish,leaks) in cases {
            _=try gateway.configure(["provider":provider.rawValue,"model":"test-model","baseURL":base,"key":secret])
            let options=["body":provider == .google ? googleBody : #"{"model":"test-model","stream":true}"#,"runID":"provider"]
            var shown=ModelDisplayDelta()
            let display:ModelDisplay={_,part in shown.append(part)}
            // A real URLSession is held open. Delaying the display callback
            // until end of stream must fail, even if the final body is correct.
            MockModelProtocol.prepare(.stream((foreign+live).utf8.map{Data([$0])},finish:false))
            let pending=Task {try await gateway.request(options,display:display)}
            for _ in 0..<250 where !shown.writing {try await Task.sleep(for:.milliseconds(5))}
            precondition(shown.writing && shown.thought=="思😀" && shown.text=="内容" && shown.summary==(provider != .anthropic))
            gateway.cancel(runID:"provider")
            await rejected("取消") {try await pending.value}

            let full=live+events([finish])
            var count=0
            MockModelProtocol.prepare(.stream([Data(full.utf8)],finish:true))
            let response=try await gateway.request(options,progress:{amount,_ in count=amount})
            precondition(response["body"] as? String==full && count == #"思😀内容{"x":1}"#.utf8.count)
            for (thought,answer) in [(true,false),(false,true),(false,false)] {
                let filter=ModelStreamDisplay(key:secret,showThoughts:thought,showAnswer:answer)
                var stream=ModelEventStream(provider:provider,credential:ModelCredentialCheck(key:secret),display:filter)
                stream.consume(Data((full+live).utf8),final:true)
                let result=stream.display!.drain()
                precondition(result.thought==(thought ? "思😀" : "") && result.text==(answer ? "内容" : ""))
                precondition(result.writing && stream.outputBytes==count && !stream.rejected)
            }
            for leak in leaks {
                MockModelProtocol.prepare(.stream([Data(leak.utf8)],finish:true))
                await rejected("认证信息") {try await gateway.request(options)}
            }
        }
        print("通过 Responses、Anthropic、Gemini 实时增量、字段隔离、用量、结束与认证信息拦截，以及 Gemini 流式地址测试。")
    }

    @MainActor
    private static func parallelTests(_ gateway:ModelGateway) async throws {
        let a=payload.merging(["runID":"thread-a"]) { _,id in id }
        let b=payload.merging(["runID":"thread-b"]) { _,id in id }
        for invalid:Any in ["", "  ", 0, String(repeating:"x", count:161)] {
            await rejected("正文") { try await gateway.request(["body":payload["body"]!, "runID":invalid]) }
        }
        await rejected("正文") { try await gateway.request(["body":payload["body"]!, "runID":"abc","url":base]) }
        let before=MockModelProtocol.count
        MockModelProtocol.prepare(.hold)
        let first=Task { try await gateway.request(a) }
        try await waitForStart(after:before)
        let second=Task { try await gateway.request(b) }
        try await waitForStart(after:before+1)
        let request=MockModelProtocol.last
        var body=request.httpBody ?? Data()
        if let stream=request.httpBodyStream {
            stream.open()
            defer {stream.close()}
            var data=[UInt8](repeating:0,count:4096)
            let n=stream.read(&data,maxLength:data.count)
            precondition(n>0)
            body=Data(data.prefix(n))
        }
        let wire=try JSONSerialization.jsonObject(with:body) as? [String:Any]
        precondition(wire?["model"] as? String == "test-model" && wire?["runID"]==nil)
        gateway.cancel(runID:"thread-a")
        gateway.cancel(runID:"unknown")
        let retry=Task { try await gateway.request(a) }
        try await waitForStart(after:before+2)
        await rejected("取消") { try await first.value }
        await rejected("尚未完成") { try await gateway.request(a) }
        await rejected("尚未完成") { try await gateway.request(b) }
        MockModelProtocol.prepare(.text(200, "{}"))
        let other=try await gateway.request(["body":payload["body"]!, "runID":"thread-c"])
        precondition(other["status"] as? Int == 200)
        _=try gateway.configure(["provider":"openai","model":"test-model","baseURL":base])
        await rejected("取消") { try await retry.value }
        await rejected("取消") { try await second.value }

        // 同 runID 下不同 requestID 并发隔离（并行 Critic / send_parallel 共用同一网关不触发 busy），且 cancel(runID:) 全取消
        for invalid:Any in ["", "  ", 0, String(repeating:"r", count:161)] {
            await rejected("正文") { try await gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":invalid]) }
        }
        MockModelProtocol.queue([.text(200, #"{"ok":"visual"}"#), .text(200, #"{"ok":"qa"}"#)])
        async let rVisual = gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":"req-visual"])
        async let rQA = gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":"req-qa"])
        let (visReply, qaReply) = try await (rVisual, rQA)
        precondition(visReply["status"] as? Int == 200 && qaReply["status"] as? Int == 200)
        // 同一 runID 重复相同 requestID 仍抛 busy，且 cancel(runID:) 一次取消该 runID 全部在途并发请求
        let beforeHold = MockModelProtocol.count
        MockModelProtocol.prepare(.hold)
        let hold1 = Task { try await gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":"req-1"]) }
        try await waitForStart(after: beforeHold)
        await rejected("尚未完成") { try await gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":"req-1"]) }
        let hold2 = Task { try await gateway.request(["body":payload["body"]!, "runID":"shared-critic", "requestID":"req-2"]) }
        try await waitForStart(after: beforeHold + 1)
        gateway.cancel(runID: "shared-critic")
        await rejected("取消") { try await hold1.value }
        await rejected("取消") { try await hold2.value }
        print("通过多对话并行、同 runID 多 requestID 并发隔离、单项/全量取消、立即重试、任务标识隔离和切换连接取消全部测试。")
    }

    @MainActor
    private static func workshopRunTests() async throws {
        let store = MemoryConnectionStore()
        let editor = WorkshopConnection(gateway: ModelGateway(testProtocol: MockModelProtocol.self), store: store)
        let initial: [String: Any] = ["provider":"openai", "baseURL":"https://first.invalid/v1",
                                      "model":"test-model", "key":secret, "remember":true]
        let next: [String: Any] = ["provider":"anthropic", "baseURL":"https://second.invalid/v1",
                                   "model":"other", "key":"second-fixture", "remember":true]
        let otherBody = ["body":#"{"model":"other","messages":[]}"#]
        let a = "window-a/run", b = "window-b/run", between = "window-a/other"
        editor.beginRun("check", connectionID:nil)
        let firstID = try editor.configure(initial)["connectionID"] as! String
        precondition(editor.gateway(forRun:"check", connectionID:firstID) == nil)
        editor.beginRun(a, connectionID:firstID)
        editor.beginRun(between, connectionID:firstID)
        let first = editor.gateway(forRun:a, connectionID:firstID)!
        let before = MockModelProtocol.count
        MockModelProtocol.prepare(.hold)
        let pending = Task { try await first.request(payload) }
        try await waitForStart(after:before)

        // 在另一个窗口改用不同域名、协议和密钥，前一窗口仍有一个请求在途、一个任务在两轮之间。
        let nextID = try editor.configure(next)["connectionID"] as! String
        editor.beginRun(b, connectionID:nextID)
        editor.beginRun("stale", connectionID:firstID)
        precondition(editor.gateway(forRun:"stale", connectionID:nextID) == nil)
        precondition(editor.gateway(forRun:"stale", connectionID:firstID) == nil)
        precondition(editor.gateway(forRun:a, connectionID:nextID) == nil)
        precondition(editor.gateway(forRun:b, connectionID:firstID) == nil)
        precondition(editor.gateway(forRun:a, connectionID:firstID) === first)
        let second = editor.gateway(forRun:b, connectionID:nextID)!
        let current = Task { try await second.request(otherBody) }
        try await waitForStart(after:before+1)
        let post = MockModelProtocol.last
        precondition(post.url?.absoluteString == "https://second.invalid/v1/messages")
        precondition(post.value(forHTTPHeaderField:"x-api-key") == "second-fixture")
        precondition(post.value(forHTTPHeaderField:"Authorization") == nil)
        MockModelProtocol.prepare(.text(200, "{}"))
        await rejected("尚未完成") { try await first.request(payload) }
        editor.endRun(a)
        await rejected("取消") { try await pending.value }
        await rejected("配置") { try await first.request(payload) }
        precondition(editor.gateway(forRun:a, connectionID:firstID) == nil)
        await rejected("尚未完成") { try await second.request(otherBody) }
        let old = editor.gateway(forRun:between, connectionID:firstID)!
        await rejected("正文") { try await old.request(otherBody) }
        _ = try await old.request(payload)
        let resumed = MockModelProtocol.last
        precondition(resumed.url?.absoluteString == "https://first.invalid/v1/chat/completions")
        precondition(resumed.value(forHTTPHeaderField:"Authorization") == "Bearer " + secret)
        precondition(resumed.value(forHTTPHeaderField:"x-api-key") == nil)

        MockModelProtocol.prepare(.hold)
        let original = Task { try await old.request(payload) }
        try await waitForStart(after:before+3)
        try editor.forget()
        await rejected("取消") { try await original.value }
        await rejected("取消") { try await current.value }
        precondition(store.data == nil && editor.fields == nil)
        precondition(editor.gateway(forRun:between, connectionID:firstID) == nil)
        precondition(editor.gateway(forRun:b, connectionID:nextID) == nil)
        MockModelProtocol.prepare(.text(200, "{}"))
        let freshID = try editor.configure(initial)["connectionID"] as! String
        await rejected("配置") { try await old.request(payload) }
        await rejected("配置") { try await second.request(otherBody) }
        editor.beginRun(a, connectionID:freshID)
        let last = editor.gateway(forRun:a, connectionID:freshID)!
        store.fails = true
        await rejected("移除") { try editor.forget(); return [:] }
        await rejected("配置") { try await last.request(payload) }
        precondition(editor.gateway(forRun:a, connectionID:freshID) == nil)
        precondition(MockModelProtocol.count == before+4)
        print("通过课件助手切换连接不中断、跨域隔离、拒绝过期授权、按窗口停止和清除全部任务测试。")
    }

    @MainActor
    private static func persistenceTests() async throws {
        let store = MemoryConnectionStore()
        func open() -> WorkshopConnection {
            let c = WorkshopConnection(gateway: ModelGateway(testProtocol: MockModelProtocol.self), store: store)
            c.restoreIfNeeded()
            return c
        }
        let previousCount = MockModelProtocol.count
        let editor = open()
        var args: [String: Any] = [
            "provider":"openai", "baseURL":"https://fixture.invalid/v1", "key":secret,
            "model":"test-model", "mode":"text", "tokenField":"completion", "output":4096,
            "modelsPath":"/catalog", "generationPath":"/generate", "auth":"raw",
            "info":["vision":true, "context":65536, "untrusted":secret] as [String: Any]
        ]
        let temporary = try editor.configure(args)
        precondition(temporary["remember"] as? Bool == false && store.data == nil && open().fields == nil)
        precondition(!String(describing: temporary).contains(secret))
        args["remember"] = true
        args["key"] = nil
        let saved = try editor.configure(args)
        let bytes = store.data!
        precondition(saved["remember"] as? Bool == true && saved["hasKey"] as? Bool == true)
        precondition(!String(describing: saved).contains(secret))
        let reopened = open()
        let restored = reopened.fields!
        precondition(!String(describing: restored).contains(secret) && restored["key"] == nil)
        precondition(restored["connectionID"] as? String != saved["connectionID"] as? String)
        precondition(restored["mode"] as? String == "text" && restored["output"] as? Int == 4096)
        precondition(restored["tokenField"] as? String == "completion")
        precondition((restored["info"] as? [String:Any])?["context"] as? Int == 65536)
        precondition(MockModelProtocol.count == previousCount)
        var changed = args
        changed["baseURL"] = "https://other.invalid"
        await rejected("密钥") { try reopened.configure(changed) }
        changed = args
        changed["generationPath"] = "/other-model"
        await rejected("密钥") { try reopened.configure(changed) }
        store.fails = true
        changed = args
        changed["model"] = "other-model"
        await rejected("保存") { try reopened.configure(changed) }
        await rejected("移除") { try reopened.forget(); return [:] }
        changed["remember"] = false
        await rejected("移除") { try reopened.configure(changed) }
        precondition(store.data == bytes && reopened.fields?["model"] as? String == "test-model")
        let retry = open()
        precondition(retry.fields == nil && retry.warning != nil && !retry.warning!.contains(secret))
        store.fails = false
        retry.restoreIfNeeded()
        precondition(retry.warning == nil && retry.fields?["remember"] as? Bool == true)
        MockModelProtocol.prepare(.text(200, "{}"))
        _ = try await reopened.gateway.request(payload)
        let post = MockModelProtocol.last
        precondition(post.url?.absoluteString == "https://fixture.invalid/generate")
        precondition(post.value(forHTTPHeaderField: "Authorization") == secret)
        for cap in [8192, 0, 32768, 65536, 131072] {
            args["output"] = cap
            _ = try reopened.configure(args)
            precondition(open().fields?["output"] as? Int == cap)
        }
        args["remember"] = false
        let session = try reopened.configure(args)
        precondition(store.data == nil && open().fields == nil && session["hasKey"] as? Bool == true)
        args["remember"] = true
        _ = try reopened.configure(args)
        reopened.resetSession()
        precondition(reopened.fields == nil && store.data != nil)
        reopened.restoreIfNeeded()
        try reopened.forget()
        precondition(store.data == nil && reopened.fields == nil && open().fields == nil)
        await rejected("配置") { try await reopened.gateway.request(payload) }
        var bad = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        bad["generationPath"] = "/different"
        store.data = try JSONSerialization.data(withJSONObject: bad)
        let unsafe = open()
        precondition(unsafe.fields == nil && unsafe.warning != nil)
        await rejected("配置") { try await unsafe.gateway.request(payload) }
        try unsafe.forget()
        precondition(store.data == nil && unsafe.warning == nil)
        let lan = open()
        _ = try lan.configure(["provider":"ollama", "auth":"none", "baseURL":"http://192.168.1.99:11434",
                               "model":"test-model", "remember":true])
        precondition(open().fields?["hasKey"] as? Bool == false)
        print("通过本机连接选择、无密钥回显、跨次恢复、接口绑定、失败重试和清除测试。")
    }

    @MainActor
    private static func catalogTests() async throws {
        func params(_ provider:String="openai",_ path:String="/v1",_ id:String="lookup")->[String:Any] {
            ["key":secret,"id":id,"provider":provider,"baseURL":"https://example.invalid"+path,"model":"test-01"]
        }
        func ids(_ result:[String:Any]) -> [String] {
            (result["models"] as? [[String:Any]])?.compactMap{$0["id"] as? String} ?? []
        }
        let data = #"{"data":[{"id":"test-01","display_name":"示例","supported_parameters":["tools"]}]}"#
        for (provider,input,listing,endpoint,header) in [
            ("openai","/v1/chat/completions/","/v1/models","/v1/chat/completions","Authorization"),
            ("responses","/v1/responses","/v1/models","/v1/responses","Authorization"),
            ("anthropic","/proxy/v1/messages","/proxy/v1/models","/proxy/v1/messages","x-api-key"),
            ("google","/v1beta/models/test-01:generateContent","/v1beta/models","/v1beta/models/test-01:generateContent","x-goog-api-key"),
            ("ollama","/api/chat","/api/tags","/api/chat","Authorization"),
            ("cohere","/v2/chat","/v1/models","/v2/chat","Authorization"),
            ("bedrock","/model/test-01/converse","/foundation-models","/model/test-01/converse","Authorization"),
            ("alibaba","/compatible-mode/v1","/compatible-mode/v1/models","/compatible-mode/v1/chat/completions","Authorization"),
            ("deepseek","","/models","/chat/completions","Authorization"),
            ("mistral","/v1","/v1/models","/v1/chat/completions","Authorization")
        ] {
            let g=ModelGateway(testProtocol:MockModelProtocol.self)
            let options=params(provider,input)
            MockModelProtocol.prepare(.text(200,data))
            let directory=try await g.discover(options)
            precondition(ids(directory)==["test-01"] && !String(describing:directory).contains(secret))
            let get=MockModelProtocol.last
            precondition(get.url?.path==listing && get.httpMethod=="GET" && get.httpBody==nil && get.httpBodyStream==nil,provider)
            let catalog = ModelTransfer.sessionConfiguration(for: get)
            precondition(get.timeoutInterval == 15 && catalog.timeoutIntervalForRequest == 15 &&
                         catalog.timeoutIntervalForResource == 18)
            let auth=(header=="Authorization" ? "Bearer ":"")+secret
            precondition(get.value(forHTTPHeaderField:header)==auth)
            precondition(get.url?.absoluteString.contains(secret)==false && get.value(forHTTPHeaderField:"Cookie")==nil)
            await rejected("配置"){try await g.request(payload)}
            let configured=try g.configure(options)
            precondition(!String(describing:configured).contains(secret))
            _=try await g.request(["body":#"{"model":"test-01"}"#])
            let post=MockModelProtocol.last
            precondition(post.url?.path==endpoint && post.httpMethod=="POST" && post.value(forHTTPHeaderField:header)==auth,provider)
        }
        print("通过 10 种协议的目录路径、请求路径与认证头校验。")
        let g=ModelGateway(testProtocol:MockModelProtocol.self)
        MockModelProtocol.queue([.text(200,#"{"data":[{"id":"a"}],"last_id":"a","has_more":true}"#),
                                 .text(200,#"{"data":[{"id":"a"},{"id":"b"}],"has_more":false}"#)])
        let pages=try await g.discover(params("anthropic"))
        precondition(ids(pages)==["a","b"] && MockModelProtocol.last.url?.query?.contains("after_id=a")==true)
        MockModelProtocol.queue([.text(200,#"{"models":[{"name":"models/gemini","supportedGenerationMethods":["generateContent"]},{"name":"models/embed","supportedGenerationMethods":["embedContent"]}],"nextPageToken":"ok"}"#),
                                 .text(200,#"{"models":[{"name":"models/other"}]}"#)])
        let google=try await g.discover(params("google","/v1beta"))
        precondition(ids(google)==["gemini","other"] && MockModelProtocol.last.url?.query?.contains("pageToken=ok")==true)
        MockModelProtocol.prepare(.text(200,#"{"models":[{"name":"llama:14b"},{"model":"org/vision:latest"}]}"#))
        let local=try await g.discover(["provider":"ollama","baseURL":"http://127.0.0.1:11434","id":"request"])
        precondition(ids(local)==["llama:14b","org/vision:latest"] && MockModelProtocol.last.url?.path=="/api/tags")
        MockModelProtocol.prepare(.text(200,#"{"data":[{"id":"loop"}],"has_more":true,"last_id":"loop"}"#))
        let before=MockModelProtocol.count
        let loop=try await g.discover(params())
        precondition(MockModelProtocol.count==before+2 && loop["partial"] as? Bool==true && ids(loop)==["loop"])
        MockModelProtocol.queue([.text(404,"missing"),.text(200,data)])
        let fallback=try await g.discover(params("openai",""))
        precondition(ids(fallback)==["test-01"] && MockModelProtocol.last.url?.path=="/models")
        var reuse=params("openai","")
        reuse["root"]=(fallback["service"] as? [String:Any])?["root"]
        _=try g.configure(reuse)
        MockModelProtocol.prepare(.text(200,"{}"))
        _=try await g.request(["body":#"{"model":"test-01"}"#])
        precondition(MockModelProtocol.last.url?.path=="/chat/completions")
        var azure=params("openai","/openai/deployments/math/chat/completions?api-version=2024-10-21")
        azure["auth"]="azure"
        azure["model"]="math"
        let fixed=try await g.discover(azure)
        precondition(ids(fixed)==["math"] && fixed["fixed"] as? Bool==true)
        _=try g.configure(azure)
        _=try await g.request(["body":#"{"model":"math"}"#])
        let deployment=MockModelProtocol.last
        precondition(deployment.url?.query=="api-version=2024-10-21" && deployment.value(forHTTPHeaderField:"api-key")==secret)
        print("通过分页、去重、能力过滤、目录回退、Azure 部署和 Ollama 本机模式。")
        var custom=params()
        custom["generationPath"]="/custom/chat"
        custom["modelsPath"]="/custom/directory"
        custom["auth"]="raw"
        MockModelProtocol.prepare(.text(200,#"{"data":{"models":["a","b"]}}"#))
        let customData=try await g.discover(custom)
        precondition(ids(customData)==["a","b"] && MockModelProtocol.last.url?.path=="/custom/directory")
        _=try g.configure(custom)
        _=try await g.request(["body":#"{"model":"test-01"}"#])
        precondition(MockModelProtocol.last.url?.path=="/custom/chat" && MockModelProtocol.last.value(forHTTPHeaderField:"Authorization")==secret)
        for path in ["//other.invalid/models","https://else.invalid","/../bad","/%2e/unsafe","/models?key=abc"] {
            var bad=custom;bad["modelsPath"]=path
            await rejected("地址"){try await g.discover(bad)}
        }
        var lan=params()
        lan["baseURL"]="http://192.168.10.1:1234/v1"
        await rejected("局域网"){try await g.discover(lan)}
        lan["auth"]="none";lan["key"]=""
        _=try await g.discover(lan)
        precondition(MockModelProtocol.last.value(forHTTPHeaderField:"Authorization")==nil)
        MockModelProtocol.prepare(.redirect)
        await rejected("重定向"){try await g.discover(params())}
        for (status,hint) in [(401,"认证失败"),(403,"权限"),(404,"目录"),(429,"频繁"),(503,"不可用")] {
            MockModelProtocol.prepare(.text(status,"{}"))
            await rejected(hint){try await g.discover(params())}
        }
        MockModelProtocol.prepare(.text(200,#"{"data":[{"id":"sample-fixture-123"}]}"#))
        await rejected("认证信息"){try await g.discover(params())}
        MockModelProtocol.prepare(.hold)
        let count=MockModelProtocol.count
        let pending=Task {try await g.discover(params("openai","/v1","slow"))}
        try await waitForStart(after:count)
        MockModelProtocol.prepare(.text(200,data))
        let quick=try await g.discover(params("openai","/v1","quick"))
        await rejected("取消"){try await pending.value}
        precondition(ids(quick)==["test-01"])
        _=try await g.request(["body":#"{"model":"test-01"}"#])
        precondition(MockModelProtocol.last.url?.path=="/custom/chat")
        print("通过自定义路径、错误、隐私边界、过期请求取消和查询不覆盖原连接。")
    }

    @MainActor
    private static func unifiedProviderTests() async throws {
        final class MockUnifiedProvider: InkAuthoringModelProvider {
            var authoring: [String: Any] = [
                "provider": "openai",
                "baseURL": "https://example.invalid/v1",
                "model": "author-model-v1",
                "key": "unified-author-secret",
                "auth": "bearer",
                "remember": true,
                "profileID": "prof-author",
                "profileName": "主力编程方案"
            ]
            var critic: [String: Any]? = [
                "provider": "openai",
                "baseURL": "https://example.invalid/v1",
                "model": "critic-vision-v1",
                "key": "unified-critic-secret",
                "auth": "bearer",
                "remember": true,
                "profileID": "prof-critic",
                "profileName": "视觉验收方案"
            ]
            var openedSettings = 0
            func loadAuthoringConnectionFields() -> [String: Any]? { authoring }
            func loadCriticConnectionFields() -> [String: Any]? { critic }
            func listUnifiedProfiles() -> [InkAuthoringModelProfileSummary] {
                [
                    InkAuthoringModelProfileSummary(
                        id: "prof-author", name: "主力编程方案", provider: "openai",
                        baseURL: "https://example.invalid/v1", defaultModel: "author-model-v1",
                        cachedModels: ["author-model-v1", "author-model-v2"], auth: "bearer", hasKey: true
                    ),
                    InkAuthoringModelProfileSummary(
                        id: "prof-critic", name: "视觉验收方案", provider: "openai",
                        baseURL: "https://example.invalid/v1", defaultModel: "critic-vision-v1",
                        cachedModels: ["critic-vision-v1"], auth: "bearer", hasKey: true
                    )
                ]
            }
            func selectUnifiedProfile(role: String, profileID: String, model: String?) throws -> [String: Any] {
                if role == "critic" {
                    critic?["profileID"] = profileID
                    if let model, !model.isEmpty { critic?["model"] = model }
                    return critic ?? [:]
                }
                authoring["profileID"] = profileID
                if let model, !model.isEmpty { authoring["model"] = model }
                return authoring
            }
            func saveAuthoringConnectionFields(_ fields: [String: Any]) throws {
                for (k, v) in fields { authoring[k] = v }
            }
            func openUnifiedAISettings() { openedSettings += 1 }
        }

        let provider = MockUnifiedProvider()
        let conn = WorkshopConnection(
            gateway: ModelGateway(testProtocol: MockModelProtocol.self),
            store: nil,
            unifiedProvider: { provider }
        )
        conn.restoreIfNeeded()
        precondition(conn.hasUnifiedProvider)
        precondition(conn.fields?["model"] as? String == "author-model-v1")
        precondition(!String(describing: conn.fields ?? [:]).contains("unified-author-secret"))
        precondition(conn.criticFields?["model"] as? String == "critic-vision-v1")
        precondition(!String(describing: conn.criticFields ?? [:]).contains("unified-critic-secret"))
        precondition(conn.listUnifiedProfiles().count == 2)

        // 发起双网关（主开发 + 独立视觉验收）runID 快照请求，确保密钥独立且不泄漏给 JS
        let runID = "unified-run-1"
        let authConnID = conn.fields?["connectionID"] as? String
        let criticConnID = conn.criticFields?["connectionID"] as? String
        precondition(authConnID != nil && criticConnID != nil && authConnID != criticConnID)
        conn.beginRun(runID, connectionID: authConnID)
        guard let authGW = conn.gateway(forRun: runID, connectionID: authConnID),
              let criticGW = conn.gateway(forRun: runID, connectionID: criticConnID) else {
            fatalError("双网关 runID 快照未能同时获取主开发与视觉验收网关")
        }

        MockModelProtocol.prepare(.text(200, #"{"choices":[{"message":{"content":"author ok"}}]}"#))
        let r1 = try await authGW.request(["body": #"{"model":"author-model-v1"}"#, "runID": runID])
        precondition((r1["body"] as? String)?.contains("author ok") == true)
        precondition(MockModelProtocol.last.value(forHTTPHeaderField: "Authorization") == "Bearer unified-author-secret")

        MockModelProtocol.prepare(.text(200, #"{"choices":[{"message":{"content":"critic ok"}}]}"#))
        let r2 = try await criticGW.request(["body": #"{"model":"critic-vision-v1"}"#, "runID": runID])
        precondition((r2["body"] as? String)?.contains("critic ok") == true)
        precondition(MockModelProtocol.last.value(forHTTPHeaderField: "Authorization") == "Bearer unified-critic-secret")
        conn.endRun(runID)

        // 切换统一池方案并验证开设置回调
        let switched = try conn.selectUnifiedProfile(role: "authoring", profileID: "prof-author", model: "author-model-v2")
        precondition((switched["config"] as? [String: Any])?["model"] as? String == "author-model-v2")
        conn.openUnifiedAISettings()
        precondition(provider.openedSettings == 1)
        print("通过统一模型桥接（主模型+独立视觉验收双网关快照、密钥隔离与方案切换）测试。")
    }

    @MainActor
    private static func voiceInputBridgeTests() async throws {
        final class MockVoiceProvider: InkAuthoringVoiceInputProvider {
            var recording = false
            var cancelled = 0
            var localeSeen = ""
            func startVoiceInput(
                locale: String,
                onUpdate: @escaping @MainActor @Sendable (InkAuthoringVoiceInputEvent) -> Void
            ) async throws -> InkAuthoringVoiceInputEvent {
                recording = true
                localeSeen = locale
                let partial = InkAuthoringVoiceInputEvent(recording: true, text: "帮我画一个椭圆", isFinal: false, level: 0.42, engine: "sensevoice")
                onUpdate(partial)
                return InkAuthoringVoiceInputEvent(recording: true, text: "", isFinal: false, level: 0.1, engine: "sensevoice")
            }
            func stopVoiceInput() async -> InkAuthoringVoiceInputEvent {
                recording = false
                return InkAuthoringVoiceInputEvent(recording: false, text: "帮我画一个椭圆交互演示", isFinal: true, level: 0, engine: "sensevoice")
            }
            func cancelVoiceInput() {
                recording = false
                cancelled += 1
            }
            func voiceInputStatus() async -> InkAuthoringVoiceInputEvent {
                InkAuthoringVoiceInputEvent(recording: recording, text: "", isFinal: false, level: 0, engine: "sensevoice")
            }
        }

        let mock = MockVoiceProvider()
        AuthoringBridgeHub.fallbackVoiceInputProvider = mock
        defer { AuthoringBridgeHub.fallbackVoiceInputProvider = nil }
        guard let active = AuthoringBridgeHub.activeVoiceInputProvider else {
            fatalError("未注册 fallbackVoiceInputProvider")
        }
        var pushed: [InkAuthoringVoiceInputEvent] = []
        let started = try await active.startVoiceInput(locale: "zh-CN") { pushed.append($0) }
        precondition(started.recording && started.engine == "sensevoice" && mock.localeSeen == "zh-CN")
        precondition(pushed.count == 1 && pushed[0].text == "帮我画一个椭圆" && (pushed[0].dictionary["level"] as? Double) == 0.42)
        let stopped = await active.stopVoiceInput()
        precondition(!stopped.recording && stopped.isFinal && stopped.text == "帮我画一个椭圆交互演示")
        precondition(stopped.dictionary["error"] == nil)
        active.cancelVoiceInput()
        precondition(mock.cancelled == 1)
        let status = await active.voiceInputStatus()
        precondition(!status.recording && status.engine == "sensevoice")
        print("通过神经网络语音转文字桥接协议（start/partial/stop/cancel/status）测试。")
    }
}
