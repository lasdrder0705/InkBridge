#if DEBUG && SWIFT_PACKAGE && os(iOS)
import Foundation
import os

/// Only the temporary notebook in AuthoringProbe can opt in. The session uses
/// no credentials and the protocol either answers in process or fails closed.
final class OfflineChatProbe: URLProtocol, @unchecked Sendable {
    private static let step = OSAllocatedUnfairLock(initialState: 0)
    private static let model = "k3.2-flash"
    private static let baseURL = "https://api.kimi.com/coding/v1"

    @MainActor
    static func connection(for storage: URL) -> WorkshopConnection? {
        let env = ProcessInfo.processInfo.environment
        let folder = storage.deletingLastPathComponent()
        guard env["INKBRIDGE_AUTHORING_LOCAL_CHECK"] == "1", env["INKBRIDGE_CHAT_CHECK"] == "1",
              storage.lastPathComponent == "drafts", folder.lastPathComponent.hasPrefix("authoring-check-"),
              folder.deletingLastPathComponent().standardizedFileURL.path == FileManager.default.temporaryDirectory.standardizedFileURL.path
        else { return nil }
        step.withLock { $0 = 0 }
        let connection = WorkshopConnection(gateway: ModelGateway(testProtocol: OfflineChatProbe.self))
        _ = try? connection.configure(["provider": "openai", "model": model, "baseURL": baseURL,
                                       "auth": "none", "output": 8192, "info": ["context": 1_048_576]])
        return connection
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var delivery: Task<Void, Never>?
    override func stopLoading() { delivery?.cancel() }

    private typealias Object = [String: Any]
    private func messages(step: Int) throws -> [Object] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while body.count <= 4 * 1024 * 1024 {
                let length = stream.read(&buffer, maxLength: buffer.count)
                if length <= 0 { break }
                body.append(buffer, count: length)
            }
        }
        guard request.httpMethod == "POST", request.url?.absoluteString == Self.baseURL + "/chat/completions",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              let input = try JSONSerialization.jsonObject(with: body) as? Object,
              input["stream"] as? Bool == true, input["model"] as? String == Self.model,
              input["reasoning_effort"] as? String == "high",
              (input["max_completion_tokens"] ?? input["max_tokens"]) as? Int == (step > 2 ? 32768 : 8192),
              let messages = input["messages"] as? [Object],
              messages.contains(where: { $0["role"] as? String == "user" && ($0["content"] as? String)?.contains("高二抛物线") == true })
        else { throw URLError(.badURL) }
        return messages
    }

    private func reply() throws -> [(Data, String?)] {
        let step = Self.step.withLock { $0 += 1; return $0 }
        let messages = try messages(step: step)
        func json(_ object: Object) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        func call(_ name: String, _ args: Object, index: Int = 0) throws -> Object {
            ["index": index, "type": "function", "id": "probe_\(step)_\(index)",
             "function": ["name": name, "arguments": try json(args)]]
        }
        var chunks: [(Data, String?)] = []
        var frames = ""
        func pause(untilVisible prefix: String) {
            chunks.append((Data(frames.utf8), prefix))
            frames = ""
        }
        func emit(_ delta: Object, _ finish: String? = nil, usage: Bool = false) throws {
            var choice: Object = ["index": 0, "delta": delta, "finish_reason": NSNull()]
            if let finish { choice["finish_reason"] = finish }
            var packet: Object = ["choices": [choice], "id": "probe-\(step)", "model": Self.model, "created": 1]
            if usage { packet["usage"] = ["prompt_tokens": 3500, "completion_tokens": step == 2 ? 8192 : 128] }
            frames += "data: \(try json(packet))\n\n"
        }
        let first = "核对模拟课件", second = "，检查页面结构。"
        try emit(["role": "assistant", "reasoning_content": step == 1 ? first : "本机模拟。"])
        switch step {
        case 1:
            pause(untilVisible: first)
            // A complete call next to a partial one must not be run early.
            var partial = try call("list_files", [:], index: 2)
            partial["function"] = ["name": "list_files", "arguments": "{"]
            try emit(["reasoning_content": second, "tool_calls": [call("inspect_project", [:]),
                call("read_source", ["start": 0, "length": 6000], index: 1), partial]])
            pause(untilVisible: first + second)
            try emit(["tool_calls": [["index": 2, "function": ["arguments": "}"]]]])
        case 2:
            guard messages.suffix(3).allSatisfy({ $0["role"] as? String == "tool" }),
                  messages.contains(where: { $0["reasoning_content"] as? String == first + second })
            else { throw URLError(.cannotParseResponse) }
            try emit(["tool_calls": [["index": 0, "type": "function", "id": "cut",
                                      "function": ["name": "write_document", "arguments": "{\"html\":\"<html><body>截断样本"]]]])
            for _ in 0..<96 {
                try emit(["tool_calls": [["index": 0, "function": ["arguments": String(repeating: "x", count: 256)]]]])
            }
        case 3:
            guard messages.contains(where: { $0["role"] as? String == "system" && ($0["content"] as? String)?.contains("上次生成中断") == true }) else {
                throw URLError(.cannotParseResponse)
            }
            let page = """
            <!doctype html><html lang="zh-CN"><head><meta charset="UTF-8">
            <meta name="viewport" content="width=device-width,initial-scale=1"><title>抛物线练习</title></head>
            <body><main><h1>抛物线 y² = 4x</h1><button id="focus">显示焦点</button><p id="answer">待揭晓</p></main></body></html>
            """
            try emit(["tool_calls": [call("write_document", ["html": page])]])
            // Keep the writer open until the actual back button is pressed.
            // All subsequent edits and the browser click run offscreen.
            pause(untilVisible: "正在编写课件代码…")
        case 4...28:
            // Keep the interactive first page visible. Exercise many small
            // edits and long tool history without any external model call.
            let group = step - 3
            var section = "<details data-practice='\(group)'><summary>第 \(group) 组练习</summary>"
            for i in 1...12 {
                let p = (group - 1) * 12 + i
                section += "<p>求抛物线 y² = \(4 * p)x 的焦点与准线。</p><details><summary>核对答案</summary>焦点为 (\(p), 0)，准线为 x = −\(p)。</details>"
            }
            let change = ["before": "</main>", "after": section + "</details></main>"]
            try emit(["tool_calls": [call("replace_text", ["changes": [change]])]])
        case 29:
            let script = "document.querySelector('#focus').onclick=()=>document.querySelector('#answer').textContent='焦点 (1, 0)'"
            try emit(["tool_calls": [call("write_file", ["revision": 26, "path": "focus.js", "content": script])]])
        case 30:
            try emit(["tool_calls": [call("run_browser", ["actions": [["op": "click", "selector": "#focus"],
                                      ["op": "text", "selector": "#answer", "text": "焦点 (1, 0)"]]])]])
        case 31:
            guard let last = messages.last, last["role"] as? String == "tool", let raw = last["content"] as? String,
                  let report = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Object,
                  report["ok"] as? Bool == true, (report["checks"] as? [Object])?.count == 2
            else { throw URLError(.cannotParseResponse) }
            try emit(["content": "本机模拟课件"])
            pause(untilVisible: "本机模拟课件")
            try emit(["content": "已完成。"])
            pause(untilVisible: "本机模拟课件已完成。")
        default:
            throw URLError(.badServerResponse)
        }
        try emit([:], step == 2 ? "length" : step == 31 ? "stop" : "tool_calls")
        // Some compatible endpoints append usage in an empty choice.
        try emit([:], usage: true)
        chunks.append((Data((frames + "data: [DONE]\n\n").utf8), nil))
        return chunks
    }

    override func startLoading() {
        do {
            let chunks = try reply()
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "text/event-stream"])
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if chunks.count == 1 {
                client?.urlProtocol(self, didLoad: chunks[0].0)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            // Do not even send the next prefix or finish marker until WebKit
            // has displayed the current one. A buffered implementation stalls.
            delivery = Task {
                let signal = Notification.Name("InkBridgeOfflineChatPrefixVisible")
                let observations = NotificationCenter.default.notifications(named: signal).makeAsyncIterator()
                for (body, prefix) in chunks {
                    guard !Task.isCancelled else { return }
                    client?.urlProtocol(self, didLoad: body)
                    if let prefix {
                        guard let event = await observations.next(), !Task.isCancelled else { return }
                        guard event.object as? String == prefix else {
                            client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                            return
                        }
                    }
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}
#endif
