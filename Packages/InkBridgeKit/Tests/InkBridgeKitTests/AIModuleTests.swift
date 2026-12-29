import Foundation
@testable import InkBridgeKit
import XCTest

// MARK: - 可注入离线 URLProtocol 桩

private final class MockAIURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class AIModuleTests: XCTestCase {

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAIURLProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: 1. 配置与 Keychain

    func testAIConfigurationDelayClampingAndManualMode() throws {
        let fast = AIConfiguration(autoTriggerDelaySeconds: 0.1)
        XCTAssertEqual(fast.autoTriggerDelaySeconds, 0.6)
        XCTAssertEqual(fast.effectiveAutoTriggerDelay, 0.6)

        let slow = AIConfiguration(autoTriggerDelaySeconds: 9.5)
        XCTAssertEqual(slow.autoTriggerDelaySeconds, 4.0)

        let manual = AIConfiguration(triggerMode: .manualOnly, autoTriggerDelaySeconds: 1.2)
        XCTAssertNil(manual.effectiveAutoTriggerDelay)

        let encoded = try JSONEncoder().encode(manual)
        let jsonString = String(data: encoded, encoding: .utf8) ?? ""
        // 确认配置 JSON 绝不含有任何 apiKey 字段
        XCTAssertFalse(jsonString.lowercased().contains("apikey"))

        var catalog = AIConfigurationCatalog()
        XCTAssertEqual(catalog.presets.count, 3)
        catalog.upsert(manual, select: true)
        XCTAssertEqual(catalog.activeConfiguration?.id, manual.id)
    }

    func testInMemoryKeychainStoreCRUD() throws {
        let store = InMemoryAIKeychainStore()
        let account = AIConfiguration().keychainAccount

        XCTAssertNil(try store.loadAPIKey(for: account))
        try store.saveAPIKey("sk-inkbridge-secret-1", for: account)
        XCTAssertEqual(try store.loadAPIKey(for: account), "sk-inkbridge-secret-1")

        try store.saveAPIKey("sk-inkbridge-secret-2", for: account)
        XCTAssertEqual(try store.loadAPIKey(for: account), "sk-inkbridge-secret-2")

        // 传入空串自动清除密钥
        try store.saveAPIKey("   ", for: account)
        XCTAssertNil(try store.loadAPIKey(for: account))

        XCTAssertThrowsError(try store.saveAPIKey("sk-test", for: "   ")) { error in
            XCTAssertEqual(error as? AIKeychainError, .invalidAccount)
        }
    }

    // MARK: 2. 三大协议请求构造校验

    func testBuildVisionRequestsForAllThreeProviders() throws {
        let client = AIVisionClient(session: makeMockSession())
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let payload = AIVisionRequestPayload(
            imagePNGData: fakePNG,
            userInstruction: "求极值并画出函数图像",
            preferredIntent: .both
        )

        // OpenAI 兼容协议
        let openAIConfig = AIConfiguration(
            provider: .openAICompatible,
            baseURL: "https://proxy.example.com/v1/",
            model: "gpt-4o"
        )
        let openAIReq = try client.buildVisionURLRequest(configuration: openAIConfig, apiKey: "sk-openai", payload: payload)
        XCTAssertEqual(openAIReq.url?.absoluteString, "https://proxy.example.com/v1/chat/completions")
        XCTAssertEqual(openAIReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai")
        let openAIBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(openAIReq.httpBody)) as? [String: Any])
        XCTAssertEqual((openAIBody["response_format"] as? [String: String])?["type"], "json_object")
        let openAIBodyText = String(data: try XCTUnwrap(openAIReq.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(openAIBodyText.contains("data:image/png;base64,\(fakePNG.base64EncodedString())"))

        // Gemini 原生协议
        let geminiConfig = AIConfiguration(
            provider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash"
        )
        let geminiReq = try client.buildVisionURLRequest(configuration: geminiConfig, apiKey: "gem-key", payload: payload)
        XCTAssertEqual(
            geminiReq.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
        )
        XCTAssertEqual(geminiReq.value(forHTTPHeaderField: "x-goog-api-key"), "gem-key")
        let geminiBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(geminiReq.httpBody)) as? [String: Any])
        let genCfg = geminiBody["generationConfig"] as? [String: Any]
        XCTAssertEqual(genCfg?["responseMimeType"] as? String, "application/json")

        // Anthropic 兼容协议
        let claudeConfig = AIConfiguration(
            provider: .anthropicCompatible,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514"
        )
        let claudeReq = try client.buildVisionURLRequest(configuration: claudeConfig, apiKey: "sk-ant-key", payload: payload)
        XCTAssertEqual(claudeReq.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(claudeReq.value(forHTTPHeaderField: "x-api-key"), "sk-ant-key")
        XCTAssertEqual(claudeReq.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let claudeBodyText = String(data: try XCTUnwrap(claudeReq.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(claudeBodyText.contains("\"media_type\":\"image/png\""))
    }

    // MARK: 3. 响应解析与离线端到端请求 + 连通性测试

    func testResponseParserHandlesMarkdownFenceAndPreamble() throws {
        let fencedResponse = """
        以下是该题的完整解答与函数绘图规格：
        ```json
        {
          "intent": "both",
          "recognizedExpression": "f(x) = x^2 - 2x - 3",
          "steps": [
            {
              "title": "配方法化简",
              "latex": "f(x) = (x - 1)^2 - 4",
              "explanation": "配方得顶点在 $x = 1$ 处，当 $x <= 1$ 时单调递减。"
            },
            {
              "title": "求零点",
              "latex": "(x - 3)(x + 1) = 0 \\\\Rightarrow x_1 = -1,\\; x_2 = 3",
              "explanation": "与横轴交点为 $(-1, 0)$ 与 $(3, 0)$。"
            }
          ],
          "finalAnswerLatex": "f(x)_{\\\\min} = -4 \\\\; (x = 1)",
          "plotSpec": {
            "title": "二次函数图像",
            "curves": [
              { "fn": "x^2 - 2*x - 3", "label": "y = x² - 2x - 3", "color": "#1E78FF" }
            ],
            "xDomain": [-4, 6],
            "yDomain": [-6, 6],
            "keyPoints": [
              { "x": 1, "y": -4, "label": "极小值点 (1, -4)", "kind": "extremum" },
              { "x": -1, "y": 0, "label": "零点 (-1, 0)", "kind": "zero" }
            ],
            "asymptotes": [],
            "svgMarkup": "<svg viewBox=\\"0 0 100 60\\"><circle cx=\\"50\\" cy=\\"30\\" r=\\"10\\"/></svg>"
          }
        }
        ```
        """

        let parsed = try AIResponseParser.parse(rawText: fencedResponse)
        XCTAssertEqual(parsed.intent, .both)
        XCTAssertEqual(parsed.steps.count, 2)
        XCTAssertEqual(parsed.plotSpec?.curves.first?.fn, "x^2 - 2*x - 3")
        XCTAssertEqual(parsed.plotSpec?.keyPoints.count, 2)
        XCTAssertEqual(parsed.plotSpec?.xDomain, [-4, 6])
    }

    func testAIVisionClientEndToEndOfflineAndConnectionTest() async throws {
        let client = AIVisionClient(session: makeMockSession())
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47])
        let payload = AIVisionRequestPayload(imagePNGData: fakePNG)

        let innerJSON = """
        ```json
        {
          "intent": "solve",
          "recognizedExpression": "\\\\int_0^1 x^2 \\\\, dx",
          "steps": [
            { "title": "求原函数", "latex": "F(x) = \\\\frac{1}{3}x^3", "explanation": "利用幂函数积分公式。" }
          ],
          "finalAnswerLatex": "\\\\frac{1}{3}"
        }
        ```
        """

        // 模拟 Gemini 响应包
        let geminiEnvelope: [String: Any] = [
            "candidates": [
                [
                    "content": [
                        "parts": [
                            ["text": innerJSON]
                        ]
                    ]
                ]
            ]
        ]
        let geminiData = try JSONSerialization.data(withJSONObject: geminiEnvelope)

        MockAIURLProtocol.requestHandler = { req in
            let response = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, geminiData)
        }

        let geminiConfig = AIConfiguration(provider: .geminiNative)
        let result = try await client.analyze(configuration: geminiConfig, apiKey: "test-key", payload: payload)
        XCTAssertEqual(result.intent, .solve)
        XCTAssertEqual(result.finalAnswerLatex, #"\frac{1}{3}"#)

        let connOK = await client.testConnection(configuration: geminiConfig, apiKey: "test-key")
        XCTAssertTrue(connOK.isReachable)
        XCTAssertEqual(connOK.httpStatusCode, 200)
        XCTAssertGreaterThanOrEqual(connOK.latencyMilliseconds, 0)

        // 模拟 401 密钥无效
        MockAIURLProtocol.requestHandler = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data("{\"error\":\"invalid api key\"}".utf8))
        }
        let connFail = await client.testConnection(configuration: geminiConfig, apiKey: "bad-key")
        XCTAssertFalse(connFail.isReachable)
        XCTAssertEqual(connFail.httpStatusCode, 401)

        // 模拟 OpenAI 响应包
        let openAIEnvelope: [String: Any] = [
            "choices": [
                [
                    "message": [
                        "content": innerJSON
                    ]
                ]
            ]
        ]
        let openAIData = try JSONSerialization.data(withJSONObject: openAIEnvelope)
        MockAIURLProtocol.requestHandler = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, openAIData)
        }
        let openAIResult = try await client.analyze(
            configuration: AIConfiguration(provider: .openAICompatible),
            apiKey: "sk-test",
            payload: payload
        )
        XCTAssertEqual(openAIResult.finalAnswerLatex, #"\frac{1}{3}"#)

        // 模拟 Anthropic 响应包
        let anthropicEnvelope: [String: Any] = [
            "content": [
                ["type": "text", "text": innerJSON]
            ]
        ]
        let anthropicData = try JSONSerialization.data(withJSONObject: anthropicEnvelope)
        MockAIURLProtocol.requestHandler = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, anthropicData)
        }
        let anthropicResult = try await client.analyze(
            configuration: AIConfiguration(provider: .anthropicCompatible),
            apiKey: "sk-ant-test",
            payload: payload
        )
        XCTAssertEqual(anthropicResult.finalAnswerLatex, #"\frac{1}{3}"#)
    }

    // MARK: 4. 离线卡片 HTML 渲染与零原始 ASCII 数学符号校验

    func testMathCardRendererOfflineAssetsSanitizationAndZeroRawASCIIMath() {
        let result = AIAnalysisResult(
            intent: .both,
            recognizedExpression: #"y = \frac{1}{2}x^2 - 1"#,
            steps: [
                AISolutionStep(
                    title: "求导判断单调性",
                    latex: #"y' = x \ge 0 \Leftrightarrow x \ge 0"#,
                    explanation: "当 x >= 0 且 1/2 系数大于 0 时，2^n 增长更快，注意 x != -1。"
                )
            ],
            finalAnswerLatex: #"y_{\min} = -1"#,
            plotSpec: AIPlotSpec(
                title: "抛物线图像",
                curves: [AIPlotCurve(fn: "0.5*x^2 - 1", label: "y = 0.5x² - 1")],
                xDomain: [-5, 5],
                yDomain: [-3, 6],
                keyPoints: [AIPlotKeyPoint(x: 0, y: -1, label: "顶点 (0, -1)", kind: "extremum")],
                asymptotes: [AIPlotAsymptote(axis: "x", value: 0, label: "对称轴 x = 0")],
                svgMarkup: #"<svg viewBox="0 0 100 100"><script>alert(1)</script><rect onclick="evil()" width="10" height="10"/></svg>"#
            )
        )

        let html = AIMathCardRenderer.renderHTML(
            result: result,
            assetPaths: AIMathCardAssetPaths(
                katexCSSPath: "../vendor/katex/katex.min.css",
                katexJSPath: "../vendor/katex/katex.min.js",
                functionPlotJSPath: "../vendor/function-plot/function-plot.js"
            )
        )

        // 确认使用离线本地相对路径，零外网 CDN 引用
        XCTAssertTrue(html.contains("../vendor/katex/katex.min.css"))
        XCTAssertTrue(html.contains("../vendor/katex/katex.min.js"))
        XCTAssertTrue(html.contains("../vendor/function-plot/function-plot.js"))
        XCTAssertFalse(html.contains("https://cdn"))
        XCTAssertFalse(html.contains("unpkg.com"))

        // 确认恶意脚本和事件属性被剥离
        XCTAssertFalse(html.contains("alert(1)"))
        XCTAssertFalse(html.contains("onclick="))

        // 确认可见 HTML 文本区域已完成标准上下标与上下分式渲染，零原始 ASCII 数学写法泄漏
        XCTAssertTrue(html.contains(#"<span class="m-frac"><span class="m-num">1</span><span class="m-den">2</span></span>"#))
        XCTAssertTrue(html.contains(#"<sup class="m-sup">n</sup>"#))
        XCTAssertTrue(html.contains("≥"))
        XCTAssertTrue(html.contains("≠"))

        // 提取 <article> 中的纯渲染 DOM 片段（不含 data-latex 属性值与 <script>）确认无裸露 2^n / >= / != / 1/2
        let articleStart = html.range(of: "<article class=\"card\">")!.lowerBound
        let articleEnd = html.range(of: "</article>")!.upperBound
        let articleFragment = String(html[articleStart..<articleEnd])
        let withoutDataLatex = articleFragment.replacingOccurrences(
            of: #"data-latex="[^"]*""#,
            with: "",
            options: .regularExpression
        )
        XCTAssertFalse(withoutDataLatex.contains("2^n"))
        XCTAssertFalse(withoutDataLatex.contains("1/2"))
        XCTAssertFalse(withoutDataLatex.contains("&gt;="))
        XCTAssertFalse(withoutDataLatex.contains("!="))
    }

    func testPlainProseMathSubscriptsAndCodeIdentifierWhitelist() {
        let prose = "零点 x_1 = -1、数列 a_{n+1} = 2a_n、最小值 y_min、周期 T_clk、主机数 N_主机、二进制 (0.M)_2、对数 log_2(x)，同时保留代码 sys_read、i_nlink、Open_Count、ISR_A、PCB_A、TIME_WAIT 与 user_id。"
        let rendered = AIMathCardRenderer.formatInlineProseToHTML(prose)

        // 数学下标已全部标准渲染
        XCTAssertTrue(rendered.contains(#"x<sub class="m-sub">1</sub>"#))
        XCTAssertTrue(rendered.contains(#"a<sub class="m-sub">n+1</sub>"#))
        XCTAssertTrue(rendered.contains(#"a<sub class="m-sub">n</sub>"#))
        XCTAssertTrue(rendered.contains(#"y<sub class="m-sub">min</sub>"#))
        XCTAssertTrue(rendered.contains(#"T<sub class="m-sub">clk</sub>"#))
        XCTAssertTrue(rendered.contains(#"N<sub class="m-sub">主机</sub>"#))
        XCTAssertTrue(rendered.contains(#"(0.M)<sub class="m-sub">2</sub>"#))
        XCTAssertTrue(rendered.contains(#"log<sub class="m-sub">2</sub>(x)"#))

        // 真实程序/系统/硬件标识符受白名单与词法边界保护，保持原样
        XCTAssertTrue(rendered.contains("sys_read"))
        XCTAssertTrue(rendered.contains("i_nlink"))
        XCTAssertTrue(rendered.contains("Open_Count"))
        XCTAssertTrue(rendered.contains("ISR_A"))
        XCTAssertTrue(rendered.contains("PCB_A"))
        XCTAssertTrue(rendered.contains("TIME_WAIT"))
        XCTAssertTrue(rendered.contains("user_id"))
    }

    func testStrictSVGSanitizerBlocksAllXSSBypassVectorsAndPreservesGeometry() {
        // 1. 合法几何图（含本地 url(#arrow) 标记、文字与渐变）完整保留
        let safeSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 120">
          <defs><marker id="arrow" markerWidth="8" markerHeight="8" refX="4" refY="4" orient="auto"><path d="M0,0 L8,4 L0,8 Z" fill="#1E78FF"/></marker></defs>
          <line x1="10" y1="60" x2="180" y2="60" stroke="#1E78FF" stroke-width="2" marker-end="url(#arrow)"/>
          <circle cx="100" cy="60" r="24" fill="none" stroke="#181A1F"/>
          <text x="100" y="24" text-anchor="middle">O</text>
        </svg>
        """
        let cleanedSafe = AIMathCardRenderer.sanitizeSVGMarkup(safeSVG)
        XCTAssertTrue(cleanedSafe.contains("<svg"))
        XCTAssertTrue(cleanedSafe.contains("marker-end=\"url(#arrow)\""))
        XCTAssertTrue(cleanedSafe.contains("<circle"))
        XCTAssertTrue(cleanedSafe.contains(">O</text>"))

        // 2. 无引号事件属性（畸形 XML）按 fail-closed 清空
        XCTAssertEqual(AIMathCardRenderer.sanitizeSVGMarkup("<svg onload=alert(1)><rect width=10 height=10/></svg>"), "")

        // 3. 高危标签及其子树彻底剥离（foreignObject / iframe / object / embed / style / link / animate / a / image / use）
        let maliciousSVG = """
        <svg viewBox="0 0 100 100" onload="alert(1)">
          <script>alert(1)</script>
          <foreignObject width="100" height="100"><body xmlns="http://www.w3.org/1999/xhtml" onload="alert(2)">XSS</body></foreignObject>
          <iframe src="javascript:alert(3)"></iframe>
          <object data="data:text/html,&lt;script&gt;alert(4)&lt;/script&gt;"></object>
          <embed src="javascript:alert(5)"/>
          <style>body { background: url(javascript:alert(6)); }</style>
          <link href="https://evil.invalid/a.css"/>
          <animate onbegin="alert(7)" attributeName="x" from="0" to="10"/>
          <a href="&#106;avascript:alert(8)"><text x="10" y="10">click</text></a>
          <image href="data:text/html,&lt;script&gt;alert(9)&lt;/script&gt;"/>
          <rect x="5" y="5" width="20" height="20" fill="url(https://evil.invalid/p#a)" stroke="#181A1F"/>
        </svg>
        """
        let cleanedMalicious = AIMathCardRenderer.sanitizeSVGMarkup(maliciousSVG)
        XCTAssertFalse(cleanedMalicious.lowercased().contains("alert("))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("onload"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("onbegin"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("foreignobject"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("iframe"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("object"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("embed"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("<style"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("<link"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("<animate"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("javascript:"))
        XCTAssertFalse(cleanedMalicious.lowercased().contains("data:text/html"))
        XCTAssertFalse(cleanedMalicious.contains("evil.invalid"))
        // 合法几何节点保留，危险 fill 属性被剥离
        XCTAssertTrue(cleanedMalicious.contains("<rect"))
        XCTAssertTrue(cleanedMalicious.contains("stroke=\"#181A1F\""))

        // 4. 阻断 DOCTYPE / XXE 注入
        let xxeSVG = "<!DOCTYPE svg [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]><svg><text>&xxe;</text></svg>"
        XCTAssertEqual(AIMathCardRenderer.sanitizeSVGMarkup(xxeSVG), "")

        // 5. 确认函数图回退逻辑存在且提供友好中文降级文案
        let plotHTML = AIMathCardRenderer.renderHTML(
            result: AIAnalysisResult(
                intent: .plot,
                recognizedExpression: "y = x^2",
                plotSpec: AIPlotSpec(curves: [AIPlotCurve(fn: "x^2")])
            )
        )
        XCTAssertTrue(plotHTML.contains("showPlotFallback"))
        XCTAssertTrue(plotHTML.contains("函数绘制回退："))
    }

    // MARK: 5. 模型自动发现（三大协议请求构造、过滤与排序）

    func testFetchAvailableModelsForAllThreeProvidersURLNormalizationFilteringAndSorting() async throws {
        let client = AIVisionClient(session: makeMockSession())

        // 1. OpenAI 兼容协议：自动剥离尾部 /chat/completions 与 /responses 并携带 Bearer
        let openAIConfig = AIConfiguration(
            provider: .openAICompatible,
            baseURL: "https://relay.example.com/v1/chat/completions/",
            model: "gpt-4o"
        )
        let openAIReq = try client.buildListModelsURLRequest(configuration: openAIConfig, apiKey: "sk-openai-list")
        XCTAssertEqual(openAIReq.httpMethod, "GET")
        XCTAssertEqual(openAIReq.url?.absoluteString, "https://relay.example.com/v1/models")
        XCTAssertEqual(openAIReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai-list")

        let openAIRespConfig = AIConfiguration(
            provider: .openAICompatible,
            baseURL: "https://relay.example.com/v1/responses",
            model: "gpt-4o"
        )
        let openAIRespReq = try client.buildListModelsURLRequest(configuration: openAIRespConfig, apiKey: "sk-openai-list")
        XCTAssertEqual(openAIRespReq.url?.absoluteString, "https://relay.example.com/v1/models")

        let openAIModelsData = Data(#"""
        {
          "data": [
            { "id": "text-embedding-3-large", "owned_by": "openai" },
            { "id": "z-custom-model", "owned_by": "custom" },
            { "id": "gpt-4o", "owned_by": "openai" },
            { "id": "gpt-4o", "owned_by": "duplicate" },
            { "id": "deepseek-chat", "owned_by": "deepseek" }
          ]
        }
        """#.utf8)
        let parsedOpenAI = try client.parseAvailableModelsResponse(data: openAIModelsData, provider: .openAICompatible)
        XCTAssertEqual(parsedOpenAI.map(\.id), ["gpt-4o", "deepseek-chat", "z-custom-model", "text-embedding-3-large"])

        // 2. Gemini 原生协议：携带编码后的 key 与 pageSize=100，过滤 generateContent 并去掉 models/ 前缀
        let geminiConfig = AIConfiguration(
            provider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
            model: "gemini-2.5-flash"
        )
        let geminiReq = try client.buildListModelsURLRequest(configuration: geminiConfig, apiKey: "AIza+test&key=1")
        XCTAssertEqual(geminiReq.httpMethod, "GET")
        XCTAssertTrue(geminiReq.url?.absoluteString.hasPrefix("https://generativelanguage.googleapis.com/v1beta/models?") == true)
        let geminiQuery = URLComponents(url: try XCTUnwrap(geminiReq.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(geminiQuery.first(where: { $0.name == "key" })?.value, "AIza+test&key=1")
        XCTAssertEqual(geminiQuery.first(where: { $0.name == "pageSize" })?.value, "100")

        let geminiModelsData = Data(#"""
        {
          "models": [
            { "name": "models/embedding-001", "displayName": "Embedding", "supportedGenerationMethods": ["embedContent"] },
            { "name": "models/gemini-2.5-flash", "displayName": "Gemini 2.5 Flash", "supportedGenerationMethods": ["generateContent", "countTokens"] },
            { "name": "models/gemini-2.0-flash", "displayName": "Gemini 2.0 Flash", "supportedGenerationMethods": ["generateContent"] }
          ]
        }
        """#.utf8)
        let parsedGemini = try client.parseAvailableModelsResponse(data: geminiModelsData, provider: .geminiNative)
        XCTAssertEqual(parsedGemini.map(\.id), ["gemini-2.0-flash", "gemini-2.5-flash"])
        XCTAssertEqual(parsedGemini.last?.displayName, "Gemini 2.5 Flash")

        // 3. Anthropic 兼容协议：x-api-key + anthropic-version 头与端到端异步 fetchAvailableModels
        let anthropicConfig = AIConfiguration(
            provider: .anthropicCompatible,
            baseURL: "https://api.anthropic.com/v1/messages",
            model: "claude-sonnet-4-20250514"
        )
        let anthropicReq = try client.buildListModelsURLRequest(configuration: anthropicConfig, apiKey: "sk-ant-list")
        XCTAssertEqual(anthropicReq.url?.absoluteString, "https://api.anthropic.com/v1/models")
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "x-api-key"), "sk-ant-list")
        XCTAssertEqual(anthropicReq.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")

        let anthropicData = Data(#"""
        {
          "data": [
            { "id": "claude-3-haiku-20240307", "display_name": "Claude 3 Haiku" },
            { "id": "claude-sonnet-4-20250514", "display_name": "Claude Sonnet 4" }
          ]
        }
        """#.utf8)
        MockAIURLProtocol.requestHandler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, anthropicData)
        }
        let fetched = try await client.fetchAvailableModels(configuration: anthropicConfig, apiKey: "sk-ant-list")
        XCTAssertEqual(fetched.map(\.id), ["claude-sonnet-4-20250514", "claude-3-haiku-20240307"])
        XCTAssertEqual(fetched.first?.displayName, "Claude Sonnet 4")
    }

    // MARK: 6. AI 独立图像 / SVG / 表格单放资产提取与「放到页面」按钮

    func testStandaloneAssetsExtractionMarkdownTablesAndPinAssetButtons() throws {
        let rawJSON = #"""
        {
          "intent": "both",
          "recognizedExpression": "f(x) = x^2 - 2x",
          "steps": [
            {
              "title": "导数符号分析",
              "latex": "f'(x) = 2x - 2",
              "explanation": "整理区间符号如下：\n区间变化表\n| 区间 | $f'(x)$ | 单调性 |\n| --- | --- | --- |\n| x <= 1 | - | 递减 |\n| x >= 1 | + | 递增 |"
            }
          ],
          "finalAnswerLatex": "f(x)_{\\min} = -1",
          "tables": [
            {
              "title": "关键点数值表",
              "headers": ["x", "f(x) = x^2 - 2x"],
              "rows": [["0", "0"], ["1/2", "-3/4"], ["1", "-1"]]
            }
          ],
          "plotSpec": {
            "title": "二次函数与几何示意",
            "curves": [
              { "fn": "x^2 - 2*x", "label": "y = x² - 2x", "color": "#1E78FF" }
            ],
            "xDomain": [-3, 5],
            "yDomain": [-2, 6],
            "keyPoints": [
              { "x": 1, "y": -1, "label": "极小值 (1, -1)", "kind": "extremum" }
            ],
            "svgMarkup": "<svg viewBox=\"0 0 160 100\"><script>alert(1)</script><polygon onclick=\"evil()\" points=\"20,80 80,20 140,80\" fill=\"none\" stroke=\"#1E78FF\"/></svg>"
          }
        }
        """#

        let parsed = try AIResponseParser.parse(rawText: rawJSON)
        // 同时解析显式 JSON tables 与步骤中的 Markdown 管道表格
        XCTAssertEqual(parsed.tables.count, 2)
        XCTAssertEqual(parsed.tables[0].title, "关键点数值表")
        XCTAssertEqual(parsed.tables[1].headers, ["区间", "$f'(x)$", "单调性"])
        XCTAssertEqual(parsed.tables[1].rows.count, 2)

        let assets = AIMathCardRenderer.extractStandaloneAssets(from: parsed)
        XCTAssertEqual(assets.count, 4)
        XCTAssertEqual(assets.map(\.kind), [.functionPlot, .svgDiagram, .table, .table])
        XCTAssertEqual(assets[0].id, AIMathCardRenderer.functionPlotAssetID)
        XCTAssertEqual(assets[1].id, AIMathCardRenderer.svgDiagramAssetID)

        // 1. 独立函数图 HTML：自带 ResizeObserver、不含长篇解题步骤
        XCTAssertTrue(assets[0].renderedHTML.contains("ResizeObserver"))
        XCTAssertTrue(assets[0].renderedHTML.contains("functionPlot"))
        XCTAssertFalse(assets[0].renderedHTML.contains("分步推导"))

        // 2. 独立 SVG HTML：严格净化危险脚本与事件属性，自适应 100% 宽高
        XCTAssertTrue(assets[1].renderedHTML.contains("<polygon"))
        XCTAssertFalse(assets[1].renderedHTML.contains("alert(1)"))
        XCTAssertFalse(assets[1].renderedHTML.contains("onclick="))

        // 3. 独立表格 HTML：零原始 ASCII 数学符号泄漏（1/2、x^2、<=、>= 全部标准排版）
        XCTAssertTrue(assets[2].renderedHTML.contains(#"<span class="m-frac"><span class="m-num">1</span><span class="m-den">2</span></span>"#))
        XCTAssertTrue(assets[2].renderedHTML.contains(#"<sup class="m-sup">2</sup>"#))
        XCTAssertFalse(assets[2].renderedHTML.contains("1/2"))
        XCTAssertTrue(assets[3].renderedHTML.contains("≤"))
        XCTAssertTrue(assets[3].renderedHTML.contains("≥"))

        // 4. 完整卡片 HTML 渲染表格及与独立资产 ID 一一对应的「放到页面」按钮
        let fullHTML = AIMathCardRenderer.renderHTML(result: parsed)
        XCTAssertTrue(fullHTML.contains("data-action=\"pinAsset\""))
        for asset in assets {
            XCTAssertTrue(fullHTML.contains("data-asset-id=\"\(asset.id)\""))
        }
        XCTAssertTrue(fullHTML.contains("message.assetId = assetId"))
        XCTAssertTrue(fullHTML.contains("inkBridgeAICard"))
    }

    // MARK: 7. 极简直出提示词 v4、老配置自动迁移与按 taskMode 动态构造请求

    func testTaskModesAndLegacyAIConfigurationPromptAutoMigration() throws {
        XCTAssertEqual(AITaskMode.capsuleModes, [.concise, .plotOnly, .detailed, .grade, .practice])
        for mode in AITaskMode.capsuleModes {
            XCTAssertEqual(mode.capsuleLabel.count, 2)
        }
        XCTAssertEqual(AIConfiguration().defaultTaskMode, .concise)
        XCTAssertTrue(AIConfiguration.defaultSystemPrompt.contains("\"grading\""))
        XCTAssertTrue(AIConfiguration.defaultSystemPrompt.contains("\"practiceItems\""))
        XCTAssertTrue(AIConfiguration.defaultSystemPrompt.contains("\"parameters\""))
        XCTAssertTrue(AIConfiguration.defaultSystemPrompt.contains("\"svgParamBindings\""))

        // 1. 老版本配置 JSON（缺失 defaultTaskMode，携带旧版默认提示词）-> 自动回退 .concise 并无损升级至 v4
        let legacyConfigJSON = Data(#"""
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "presetName": "老版本预设",
          "provider": "openAICompatible",
          "baseURL": "https://api.openai.com/v1",
          "model": "gpt-4o",
          "triggerMode": "autoAfterPause",
          "autoTriggerDelaySeconds": 1.2,
          "systemPrompt": "你是面向数学与理工课堂的专业视觉解题与函数绘图助手。请识别用户手写笔迹：{\"recognizedExpression\":\"\",\"finalAnswerLatex\":\"\",\"plotSpec\":null}",
          "timeoutSeconds": 30,
          "isEnabled": true
        }
        """#.utf8)
        let migrated = try JSONDecoder().decode(AIConfiguration.self, from: legacyConfigJSON)
        XCTAssertEqual(migrated.defaultTaskMode, .concise)
        XCTAssertEqual(migrated.systemPrompt, AIConfiguration.defaultSystemPrompt)

        // 2. 用户自定义提示词 100% 保留，不被迁移逻辑覆写
        let customConfigJSON = Data(#"""
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "presetName": "自定义竞赛提示词",
          "provider": "geminiNative",
          "baseURL": "https://generativelanguage.googleapis.com/v1beta",
          "model": "gemini-2.5-pro",
          "triggerMode": "manualOnly",
          "autoTriggerDelaySeconds": 1.5,
          "systemPrompt": "只输出竞赛几何纯英文证明 JSON。",
          "timeoutSeconds": 45,
          "isEnabled": true
        }
        """#.utf8)
        let preserved = try JSONDecoder().decode(AIConfiguration.self, from: customConfigJSON)
        XCTAssertEqual(preserved.defaultTaskMode, .concise)
        XCTAssertEqual(preserved.systemPrompt, "只输出竞赛几何纯英文证明 JSON。")

        // 3. AIVisionClient 按 taskMode 精准设置 temperature 与简洁指令
        let client = AIVisionClient(session: makeMockSession())
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47])
        let typesetPayload = AIVisionRequestPayload(imagePNGData: fakePNG, taskMode: .typeset)
        let typesetReq = try client.buildVisionURLRequest(
            configuration: AIConfiguration(provider: .openAICompatible),
            apiKey: "sk-test",
            payload: typesetPayload
        )
        let typesetBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(typesetReq.httpBody)) as? [String: Any])
        XCTAssertEqual(typesetBody["temperature"] as? Double ?? -1, 0.05, accuracy: 1e-6)
        let bodyStr = String(data: try XCTUnwrap(typesetReq.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(bodyStr.contains("手写公式转印刷体模式"))

        let practiceReq = try client.buildVisionURLRequest(
            configuration: AIConfiguration(provider: .geminiNative),
            apiKey: "gem-key",
            payload: AIVisionRequestPayload(imagePNGData: fakePNG, taskMode: .practice)
        )
        let practiceBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(practiceReq.httpBody)) as? [String: Any])
        let genCfg = practiceBody["generationConfig"] as? [String: Any]
        XCTAssertEqual(genCfg?["temperature"] as? Double ?? -1, 0.4, accuracy: 1e-6)
    }

    // MARK: 8. 7 大初高中函数族智能自动补参、表达式预清洗与 5 点数值守卫

    func testPlotParameterizerSanitizeAndSevenMathFamiliesWithNumericalGuard() throws {
        // 1. 表达式预清洗：Unicode、隐式乘、函数名白名单保护、希腊参数转 ASCII
        XCTAssertEqual(AIPlotParameterizer.sanitizePlotFn("y = 2x² − 3x + 1"), "2*x^2-3*x+1")
        XCTAssertEqual(AIPlotParameterizer.sanitizePlotFn("f(x) = ln(x - 1) + lg(x)"), "log(x-1)+log10(x)")
        XCTAssertEqual(
            AIPlotParameterizer.sanitizePlotFn("A sin(ωx + φ)", knownParams: ["A", "omega", "phi"]),
            "A*sin(omega*x+phi)"
        )
        // 绝不把 tan / abs / sin 内的字符拆碎
        XCTAssertEqual(AIPlotParameterizer.sanitizePlotFn("2tan(x) + |x - 1|"), "2*tan(x)+abs(x-1)")

        // 2. 7 大函数族 + 通用变换兜底全覆盖 + 5 点数值等价性守卫
        let cases: [(fn: String, expectedFamily: String, expectedParamNames: [String])] = [
            ("x^2", "quadratic_vertex", ["a", "h", "k"]),
            ("x^2 - 4*x + 3", "quadratic_standard", ["a", "b", "c"]),
            ("2*x - 3", "linear", ["k", "b"]),
            ("2/(x - 1) + 3", "reciprocal", ["k", "h", "c"]),
            ("2*sin(2*x + 0.5) - 1", "trig", ["A", "omega", "phi", "k"]),
            ("2^(x - 1) + 1", "exponential", ["a", "b", "h", "k"]),
            ("e^x", "exponential", ["a", "b", "k"]),
            ("ln(x - 1) + 2", "logarithmic", ["a", "h", "k"]),
            ("x^3 - 3*x", "cubic", ["a", "c", "d"]),
            ("x^4", "power", ["a", "p", "k"]),
            ("abs(x - 2) + 1", "abs", ["a", "h", "k"]),
            ("sqrt(x + 1)", "sqrt", ["a", "h", "k"]),
            ("sin(x)/x", "transform", ["a", "h", "k"])
        ]

        for testCase in cases {
            let spec = AIPlotSpec(curves: [AIPlotCurve(fn: testCase.fn)], xDomain: [-5, 5], yDomain: [-5, 5])
            let parameterized = AIPlotParameterizer.parameterize(spec)
            XCTAssertEqual(parameterized.family, testCase.expectedFamily, "函数 \(testCase.fn) 族识别不符")
            XCTAssertTrue(parameterized.autoParameterized)
            XCTAssertEqual(parameterized.parameters.map(\.name), testCase.expectedParamNames, "函数 \(testCase.fn) 参数名不符")
            // 原 curve.fn 绝不被破坏
            XCTAssertEqual(parameterized.curves.first?.fn, testCase.fn)
            let paramFn = try XCTUnwrap(parameterized.curves.first?.parametricFn)
            XCTAssertTrue(
                AIPlotParameterizer.passesNumericalEquivalenceGuard(
                    originalFn: AIPlotParameterizer.sanitizePlotFn(testCase.fn),
                    parametricFn: paramFn,
                    parameters: parameterized.parameters,
                    xDomain: testCase.fn.contains("ln") || testCase.fn.contains("sqrt") ? [1.2, 6.0] : [-5, 5]
                ),
                "函数 \(testCase.fn) -> \(paramFn) 未通过 5 点数值等价性守卫"
            )
        }

        // 3. 显式希腊参数自动标准化为 ASCII，同时保留 LaTeX 展示 label
        let greekParam = AIPlotParameter(name: "ω", value: 2.0, min: 0.5, max: 5.0, step: 0.25)
        XCTAssertEqual(greekParam.name, "omega")
        XCTAssertEqual(greekParam.label, #"\omega"#)

        let rawPlotOnlyJSON = #"""
        {
          "intent": "plot",
          "recognizedExpression": "y = x^2",
          "summary": "开口向上的抛物线，顶点在原点 $(0, 0)$。",
          "steps": [],
          "finalAnswerLatex": "",
          "plotSpec": {
            "title": "二次函数",
            "curves": [{ "fn": "x^2" }],
            "xDomain": [-5, 5],
            "yDomain": [-2, 8]
          }
        }
        """#
        let parsed = try AIResponseParser.parse(rawText: rawPlotOnlyJSON)
        XCTAssertEqual(parsed.intent, .plot)
        XCTAssertTrue(parsed.steps.isEmpty)
        XCTAssertTrue(parsed.finalAnswerLatex.isEmpty)
        XCTAssertEqual(parsed.plotSpec?.family, "quadratic_vertex")
        XCTAssertEqual(parsed.plotSpec?.parameters.map(\.name), ["a", "h", "k"])
    }

    // MARK: 9. 零白屏 60fps 交互绘图运行时、极简卡片、批改、变式与透明印刷公式资产

    func testZeroBlankPlotRuntimeGradingPracticeAndFormulaStandaloneAssets() throws {
        // 1. 极简纯图态：关闭 card-header，空 steps/answer 零占位，零 innerHTML = ''，原生桥接 API 完整
        let plotOnlyResult = try AIResponseParser.parse(rawText: #"""
        {
          "intent": "plot",
          "recognizedExpression": "y = x^2 - 1",
          "summary": "开口向上，顶点 $(0, -1)$，对称轴 $x = 0$。",
          "steps": [],
          "finalAnswerLatex": "",
          "plotSpec": {
            "title": "抛物线探索",
            "curves": [{ "fn": "x^2 - 1", "color": "#1E78FF" }],
            "xDomain": [-5, 5],
            "yDomain": [-3, 6]
          }
        }
        """#)

        let cardHTML = AIMathCardRenderer.renderHTML(
            result: plotOnlyResult,
            includeActionBar: false,
            includeCardHeader: false,
            initialParameterValues: ["a": 2.0, "h": 1.0, "k": -2.0]
        )
        XCTAssertFalse(cardHTML.contains("<header class=\"card-header\">"))
        XCTAssertFalse(cardHTML.contains("分步推导"))
        XCTAssertFalse(cardHTML.contains("最终结果"))
        XCTAssertTrue(cardHTML.contains("layout-plot-only"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotSetResizing"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotCommitResize"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotSetLocked"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotToggleParams"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotSetParams"))
        XCTAssertTrue(cardHTML.contains("resizeSettled"))
        XCTAssertTrue(cardHTML.contains("paramStateChanged"))
        XCTAssertTrue(cardHTML.contains("drawerLayoutChanged"))
        // 严禁暴力清空 DOM 或 eval
        XCTAssertFalse(cardHTML.contains("stage.innerHTML = ''"))
        XCTAssertFalse(cardHTML.contains(".innerHTML = ''"))
        XCTAssertFalse(cardHTML.contains("eval("))

        // 独立贴页函数图继承浮卡当前参数值且默认锁定防误触
        let plotAssets = AIMathCardRenderer.extractStandaloneAssets(
            from: plotOnlyResult,
            includeFormulaAsset: true,
            parameterValues: ["a": 2.0, "h": 1.0, "k": -2.0]
        )
        XCTAssertEqual(plotAssets.map(\.kind), [.functionPlot, .formulaBlock])
        XCTAssertEqual(plotAssets[0].parameterValues?["a"], 2.0)
        XCTAssertEqual(plotAssets[0].parameterValues?["h"], 1.0)
        XCTAssertEqual(plotAssets[0].plotSpec?.parameters.first(where: { $0.name == "a" })?.value, 2.0)
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("isStandalone: true"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("ib-param-drawer is-collapsed"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("max-width: calc(100% - 158px)"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("max-height: calc(100% - 42px)"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("overflow-y: auto"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("@media (max-width: 260px)"))
        XCTAssertTrue(plotAssets[0].renderedHTML.contains("min-height: 0;"))
        XCTAssertFalse(plotAssets[0].renderedHTML.contains(".innerHTML = ''"))

        // 透明印刷体公式块
        XCTAssertEqual(plotAssets[1].kind, .formulaBlock)
        XCTAssertEqual(plotAssets[1].sourceLatex, "y = x^2 - 1")
        XCTAssertTrue(plotAssets[1].renderedHTML.contains("background: transparent"))
        XCTAssertTrue(plotAssets[1].renderedHTML.contains(#"<sup class="m-sup">2</sup>"#))

        // 2. 批改模式 + 同型变式练习 + 参数化 SVG 几何绑定
        let richJSON = #"""
        {
          "intent": "grade",
          "recognizedExpression": "2x + 3 = 7",
          "summary": "第 2 步移项未变号，已标出订正。",
          "grading": {
            "verdict": "partial",
            "summary": "移项符号出错",
            "firstErrorStepIndex": 2,
            "lineChecks": [
              { "stepIndex": 1, "status": "correct", "originalLatex": "2x + 3 = 7" },
              { "stepIndex": 2, "status": "error", "originalLatex": "2x = 7 + 3", "diagnosis": "移项时 $+3$ 应变为 $-3$，且满足 $x <= 5$。", "correctionLatex": "2x = 7 - 3 = 4" }
            ]
          },
          "practiceItems": [
            {
              "id": "p1",
              "difficulty": "basic",
              "stem": "解方程 $3x - 2 = 10$，并检验 $x >= 1$。",
              "hint": "先将常数项移到等号右侧再同除 $3$。",
              "answerLatex": "x = 4",
              "briefSolution": "$3x = 12 \\Rightarrow x = 4$。"
            }
          ],
          "plotSpec": {
            "title": "平行线截角演示",
            "svgMarkup": "<svg viewBox=\"0 0 240 160\"><line id=\"transversal\" x1=\"40\" y1=\"140\" x2=\"200\" y2=\"20\" stroke=\"#1E78FF\" stroke-width=\"2\"/><text id=\"angle-label\" x=\"130\" y=\"70\">60</text></svg>",
            "parameters": [
              { "name": "theta", "label": "\\theta", "value": 60, "min": 20, "max": 160, "step": 1, "unit": "°" }
            ],
            "svgParamBindings": [
              { "targetId": "transversal", "attribute": "transform", "expr": "rotate({{theta - 60}} 120 80)" },
              { "targetId": "angle-label", "attribute": "textContent", "expr": "{{theta}}°", "precision": 0 },
              { "targetId": "transversal", "attribute": "onload", "expr": "1" }
            ]
          }
        }
        """#

        let richParsed = try AIResponseParser.parse(rawText: richJSON)
        XCTAssertEqual(richParsed.intent, .grade)
        XCTAssertEqual(richParsed.grading?.verdict, .partial)
        XCTAssertEqual(richParsed.grading?.firstErrorStepIndex, 2)
        XCTAssertEqual(richParsed.grading?.lineChecks.count, 2)
        XCTAssertEqual(richParsed.practiceItems.count, 1)
        // 危险 SVG 绑定属性 onload 已被白名单过滤
        XCTAssertEqual(richParsed.plotSpec?.svgParamBindings.count, 2)
        XCTAssertFalse(richParsed.plotSpec?.svgParamBindings.contains(where: { $0.attribute == "onload" }) ?? true)

        let richHTML = AIMathCardRenderer.renderHTML(result: richParsed, includeCardHeader: false)
        XCTAssertTrue(richHTML.contains("grading-banner is-partial"))
        XCTAssertTrue(richHTML.contains("移项符号出错"))
        XCTAssertTrue(richHTML.contains("pinCorrectionFormula"))
        XCTAssertTrue(richHTML.contains("同型变式练习"))
        XCTAssertTrue(richHTML.contains("practice-panel is-hidden"))
        XCTAssertTrue(richHTML.contains("揭晓答案"))
        // 校验零原始 ASCII 数学符号泄漏（<=、>= 在渲染区已转标准 ≤、≥）
        let artStart = try XCTUnwrap(richHTML.range(of: "<article class=\"card\">")).lowerBound
        let artEnd = try XCTUnwrap(richHTML.range(of: "</article>")).upperBound
        let visibleDOM = String(richHTML[artStart..<artEnd]).replacingOccurrences(
            of: #"data-latex(?:-source)?="[^"]*""#,
            with: "",
            options: .regularExpression
        )
        XCTAssertFalse(visibleDOM.contains("&lt;="))
        XCTAssertFalse(visibleDOM.contains("&gt;="))
        XCTAssertTrue(visibleDOM.contains("≤"))
        XCTAssertTrue(visibleDOM.contains("≥"))

        // 独立资产包含参数化 SVG 与独立变式演练卡
        let richAssets = AIMathCardRenderer.extractStandaloneAssets(from: richParsed)
        XCTAssertEqual(richAssets.map(\.kind), [.svgDiagram, .practiceCard])
        XCTAssertTrue(richAssets[0].renderedHTML.contains("applySVGBindings"))
        XCTAssertTrue(richAssets[1].renderedHTML.contains("点击揭晓答案与解析"))
        XCTAssertTrue(richAssets[1].renderedHTML.contains("veil-body is-hidden"))
        XCTAssertTrue(richAssets[1].renderedHTML.contains("padding: 34px 14px 12px"))
        XCTAssertTrue(richAssets[1].renderedHTML.contains("class=\"p-action-row\""))
        // 确认「思路提示」按钮位于题干下方 p-action-row 左侧，避开右上角原生胶囊
        let pHeadStart = try XCTUnwrap(richAssets[1].renderedHTML.range(of: "<div class=\"p-head\">")).lowerBound
        let pStemStart = try XCTUnwrap(richAssets[1].renderedHTML.range(of: "<div class=\"p-stem\">")).lowerBound
        let pHeadHTML = String(richAssets[1].renderedHTML[pHeadStart..<pStemStart])
        XCTAssertFalse(pHeadHTML.contains("class=\"p-btn\""))
        let pActionStart = try XCTUnwrap(richAssets[1].renderedHTML.range(of: "<div class=\"p-action-row\">")).lowerBound
        let pMainEnd = try XCTUnwrap(richAssets[1].renderedHTML.range(of: "</main>")).lowerBound
        let pActionHTML = String(richAssets[1].renderedHTML[pActionStart..<pMainEnd])
        XCTAssertTrue(pActionHTML.contains("class=\"p-btn\""))
        XCTAssertTrue(pActionHTML.contains("id=\"p-answer-veil\""))
    }

    // MARK: 10. 4 曲线对比图（ln x / e^x / x² / 1/x）：全员补参、可读视域、极点断枝、默认锁定与彩色图例

    func testMultiCurveComparisonPlotParameterizationReadableDomainsAndZeroSingularityWall() throws {
        // 模拟模型输出被 e^x 拉爆 yDomain=[-10, 500] 且未填 parameters 的 4 曲线对比图
        let raw4CurveJSON = #"""
        {
          "intent": "plot",
          "recognizedExpression": "y = \\ln x,\\; y = e^x,\\; y = x^2,\\; y = \\frac{1}{x}",
          "summary": "四类基本初等函数同框对比：对数、指数、二次与反比例函数。",
          "steps": [],
          "finalAnswerLatex": "",
          "plotSpec": {
            "title": "基本初等函数对比",
            "curves": [
              { "fn": "ln(x)", "label": "y = \\ln x", "color": "#1E78FF" },
              { "fn": "e^x", "label": "y = e^x", "color": "#16A34A" },
              { "fn": "x^2", "label": "y = x^2", "color": "#EA580C" },
              { "fn": "1/x", "label": "y = \\frac{1}{x}", "color": "#DC2626" }
            ],
            "xDomain": [-10, 10],
            "yDomain": [-10, 500]
          }
        }
        """#

        let parsed = try AIResponseParser.parse(rawText: raw4CurveJSON)
        let spec = try XCTUnwrap(parsed.plotSpec)

        // 1. 可读值域归一化：绝不被 e^x 拉爆到 [-10, 500]
        XCTAssertEqual(spec.xDomain, [-6, 6])
        XCTAssertEqual(spec.yDomain, [-6, 6])

        // 2. 4 条曲线全部获得独立自动补参与函数族识别，且原 curve.fn 零破坏
        XCTAssertEqual(spec.curves.count, 4)
        XCTAssertEqual(spec.curves[0].family, "logarithmic")
        XCTAssertEqual(spec.curves[0].parameters.map(\.name), ["a", "h", "k"])
        XCTAssertEqual(spec.curves[0].fn, "ln(x)")

        XCTAssertEqual(spec.curves[1].family, "exponential")
        XCTAssertEqual(spec.curves[1].parameters.map(\.name), ["a", "b", "k"])
        XCTAssertEqual(spec.curves[1].fn, "e^x")

        XCTAssertEqual(spec.curves[2].family, "quadratic_vertex")
        XCTAssertEqual(spec.curves[2].parameters.map(\.name), ["a", "h", "k"])
        XCTAssertEqual(spec.curves[2].fn, "x^2")

        XCTAssertEqual(spec.curves[3].family, "reciprocal")
        XCTAssertEqual(spec.curves[3].parameters.map(\.name), ["k", "h", "c"])
        XCTAssertEqual(spec.curves[3].fn, "1/x")

        // 顶层 parameters 默认回填第 0 条曲线参数，向后兼容
        XCTAssertEqual(spec.parameters.map(\.name), ["a", "h", "k"])

        // 3. 浮卡渲染验证：默认全场景锁定、紧凑 192px 高度、彩色图例栏、工具条、极点断枝与 contentHeightChanged
        let cardHTML = AIMathCardRenderer.renderHTML(result: parsed, includeActionBar: false, includeCardHeader: false)
        XCTAssertTrue(cardHTML.contains("var isLocked = true;"))
        XCTAssertTrue(cardHTML.contains("height: 192px;"))
        XCTAssertTrue(cardHTML.contains("id=\"inkbridge-curve-legend\""))
        XCTAssertTrue(cardHTML.contains("id=\"inkbridge-plot-toolbar\""))
        XCTAssertTrue(cardHTML.contains("resolveCurveBranches"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotResetView"))
        XCTAssertTrue(cardHTML.contains("window.__inkBridgePlotSelectCurve"))
        XCTAssertTrue(cardHTML.contains("contentHeightChanged"))
        // 核验 d3-zoom 视域跟随、复位清空 zoomBehavior/__zoom 以及多分支唯一 D3 fn key
        XCTAssertTrue(cardHTML.contains("chartInstance.on('zoom', handleZoomDomainChange)"))
        XCTAssertTrue(cardHTML.contains("zoomBehavior.xScale = null"))
        XCTAssertTrue(cardHTML.contains("dragNode.__zoom"))
        XCTAssertTrue(cardHTML.contains("makeUniqueBranchFn"))
        XCTAssertFalse(cardHTML.contains(".innerHTML = ''"))
        XCTAssertFalse(cardHTML.contains("eval("))

        // 4. 单放多曲线图也包含彩色图例且支持透传每条曲线的已调参数（c0.* / c3.*）
        let assets = AIMathCardRenderer.extractStandaloneAssets(
            from: parsed,
            parameterValues: ["c0.h": 1.0, "c3.h": 2.0, "c3.k": 3.0]
        )
        XCTAssertEqual(assets.first?.kind, .functionPlot)
        XCTAssertEqual(assets.first?.plotSpec?.curves[0].parameters.first(where: { $0.name == "h" })?.value, 1.0)
        XCTAssertEqual(assets.first?.plotSpec?.curves[3].parameters.first(where: { $0.name == "h" })?.value, 2.0)
        XCTAssertEqual(assets.first?.plotSpec?.curves[3].parameters.first(where: { $0.name == "k" })?.value, 3.0)
        XCTAssertTrue(assets.first?.renderedHTML.contains("id=\"inkbridge-curve-legend\"") == true)
    }

    // MARK: 11. 截图 5 曲线真实 Payload 数学定界符与 SVG 标注零 $ 泄漏回归

    func testFiveCurveMathDelimiterStrippingMixedFormulaAndSVGAnnotationSanitization() throws {
        // 1. stripOuterMathDelimiters 精准剥离单公式外层定界符，同时不误伤多段混排
        XCTAssertEqual(AIMathCardRenderer.stripOuterMathDelimiters("$$x^2 + 1$$"), "x^2 + 1")
        XCTAssertEqual(AIMathCardRenderer.stripOuterMathDelimiters(#"\[y = \ln x\]"#), #"y = \ln x"#)
        XCTAssertEqual(AIMathCardRenderer.stripOuterMathDelimiters(#"\(f(x) = \frac{1}{x}\)"#), #"f(x) = \frac{1}{x}"#)
        XCTAssertEqual(AIMathCardRenderer.stripOuterMathDelimiters("$e^x$"), "e^x")
        XCTAssertEqual(AIMathCardRenderer.stripOuterMathDelimiters("$x_1 = 1$ 与 $x_2 = 2$"), "$x_1 = 1$ 与 $x_2 = 2$")

        // 2. formatInlineProseToHTML 支持 $$...$$ / \[...\] / \(...\) / $...$ 四类定界符并拦截孤立 $
        let mixedProse = #"块级公式 $$a^2 + b^2 = c^2$$、方括号 \[x \ge 0\]、圆括号 \(y \neq 1\)、行内 $z = \frac{1}{2}$ 以及异常半边 $ 符号。"#
        let formattedProse = AIMathCardRenderer.formatInlineProseToHTML(mixedProse)
        XCTAssertTrue(formattedProse.contains("data-display=\"1\" data-latex=\"a^2 + b^2 = c^2\""))
        XCTAssertTrue(formattedProse.contains("data-display=\"1\" data-latex=\"x \\ge 0\""))
        XCTAssertTrue(formattedProse.contains("class=\"inline-tex\" data-latex=\"y \\neq 1\""))
        XCTAssertTrue(formattedProse.contains("class=\"inline-tex\" data-latex=\"z = \\frac{1}{2}\""))
        let proseWithoutAttrs = formattedProse.replacingOccurrences(of: #"data-latex="[^"]*""#, with: "", options: .regularExpression)
        XCTAssertFalse(proseWithoutAttrs.contains("$"))
        XCTAssertFalse(proseWithoutAttrs.contains(#"\("#))
        XCTAssertFalse(proseWithoutAttrs.contains(#"\["#))

        // 3. 截图实拍 5 曲线真实 Payload：keyPoints 含 $(0,0)$、asymptotes 含 $x = 0$/$y = 0$/$x = \frac{1}{2}$、外包 $ 的 finalAnswerLatex、中英混排公式与含 $ 的几何 SVG
        let fiveCurveJSON = #"""
        {
          "intent": "both",
          "recognizedExpression": "$$y = x^2,\\; y = e^x,\\; y = \\ln x,\\; y = ax^3+bx+c,\\; y = \\frac{1}{x}$$",
          "summary": "五类常见函数同框对照，关注交点 $(1,1)$ 与渐近线 \\(x = \\frac{1}{2}\\)。",
          "steps": [
            {
              "title": "极值与对称性",
              "latex": "极大值 $2$，极小值 $-2$",
              "explanation": "由导数得 \\[f'(x) = 0\\] 且满足 \\(x \\ge 0\\)。"
            }
          ],
          "finalAnswerLatex": "$y_{\\min} = 0$",
          "plotSpec": {
            "title": "五曲线函数对照",
            "curves": [
              { "fn": "x^2", "label": "$y = x^2$", "color": "#1E78FF" },
              { "fn": "e^x", "label": "\\(y = e^x\\)", "color": "#16A34A" },
              { "fn": "ln(x)", "label": "$y = \\ln x$", "color": "#EA580C" },
              { "fn": "x^3 - x", "label": "$y = x^3 - x$", "color": "#7C3AED" },
              { "fn": "1/x", "label": "$y = \\frac{1}{x}$", "color": "#DC2626" }
            ],
            "xDomain": [-6, 6],
            "yDomain": [-6, 6],
            "keyPoints": [
              { "x": 0, "y": 0, "label": "顶点 $(0,0)$", "kind": "extremum" },
              { "x": 0, "y": 1, "label": "$(0,1)$", "kind": "intercept" },
              { "x": 1, "y": 0, "label": "$(1,0)$", "kind": "zero" },
              { "x": 1, "y": 1, "label": "交点 $(1,1)$", "kind": "intersection" }
            ],
            "asymptotes": [
              { "axis": "x", "value": 0, "label": "$x = 0$" },
              { "axis": "y", "value": 0, "label": "$y = 0$" },
              { "axis": "x", "value": 0.5, "label": "$x = \\frac{1}{2}$" }
            ],
            "svgMarkup": "<svg viewBox=\"0 0 120 80\"><text x=\"20\" y=\"30\">$A = 60^\\circ$</text><text x=\"60\" y=\"60\">\\(\\angle B = \\frac{1}{2}\\pi\\)</text></svg>"
          }
        }
        """#

        let parsed = try AIResponseParser.parse(rawText: fiveCurveJSON)
        let cardHTML = AIMathCardRenderer.renderHTML(result: parsed, includeActionBar: false, includeCardHeader: false)

        // 确认 <article> 可见 DOM 中彻底零 $ 泄漏、零 \( / \[ 泄漏
        let artStart = try XCTUnwrap(cardHTML.range(of: "<article class=\"card\">")).lowerBound
        let artEnd = try XCTUnwrap(cardHTML.range(of: "</article>")).upperBound
        let articleHTML = String(cardHTML[artStart..<artEnd])
        let visibleWithoutAttrs = articleHTML.replacingOccurrences(
            of: #"data-latex(?:-source)?="[^"]*""#,
            with: "",
            options: .regularExpression
        )
        XCTAssertFalse(visibleWithoutAttrs.contains("$"), "可见卡片 DOM 不应残留原始 $ 符号")
        XCTAssertFalse(visibleWithoutAttrs.contains(#"\("#))
        XCTAssertFalse(visibleWithoutAttrs.contains(#"\["#))

        // 确认外包 $$ / $ 的公式字段已剥离外层定界符再写入 data-latex
        XCTAssertTrue(articleHTML.contains(#"data-latex="y_{\min} = 0""#))
        XCTAssertFalse(articleHTML.contains(#"data-latex="$y_{\min} = 0$""#))
        // 确认中英混排 step.latex 走分段 inline-tex 渲染而非整个塞入 data-latex
        XCTAssertFalse(articleHTML.contains(#"data-latex="极大值 $2$，极小值 $-2$""#))
        XCTAssertTrue(articleHTML.contains(#"<span class="inline-tex" data-latex="2">2</span>"#))
        // 确认几何 SVG 文本中的 $A = 60^\circ$ 与 \(\angle B = \frac{1}{2}\pi\) 已转为标准 Unicode
        XCTAssertTrue(articleHTML.contains("A = 60°"))
        XCTAssertTrue(articleHTML.contains("∠ B = 1\u{2044}2π"))
        // 确认运行期同步使用 renderMixedMathToElement & formatSVGAnnotationText & 过滤坐标轴重合渐近线
        XCTAssertTrue(cardHTML.contains("renderMixedMathToElement(chip, labelText)"))
        XCTAssertTrue(cardHTML.contains("formatSVGAnnotationText"))
        XCTAssertTrue(cardHTML.contains("Math.abs(val) <= 1e-6"))

        // 确认默认提示词 Schema 示例不再给 asymptotes.label 加 $
        XCTAssertTrue(AIConfiguration.defaultSystemPrompt.contains(#""label": "x = 0""#))
        XCTAssertFalse(AIConfiguration.defaultSystemPrompt.contains(#""label": "$x = 0$""#))
    }

    // MARK: 12. 墨色亮度决定 AI 主题、暗色图例高对比与 PinnedAICard 主题持久化兼容

    func testInkColorThemeResolutionDarkLegendContrastAndPinnedCardThemeCompatibility() throws {
        // 1. 深色墨迹（L < 0.55）-> .light（白底黑字）
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.0, green: 0.0, blue: 0.0), .light)         // 纯黑
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.118, green: 0.471, blue: 1.0), .light)     // 墨页蓝 (L ≈ 0.434)
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.863, green: 0.149, blue: 0.149), .light)   // 朱红 (L ≈ 0.301)
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.02, green: 0.588, blue: 0.412), .light)    // 翠绿 (L ≈ 0.454)

        // 2. 浅色/白色墨迹（L >= 0.55）-> .dark（深底白字）
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 1.0, green: 1.0, blue: 1.0), .dark)          // 纯白
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.96, green: 0.95, blue: 0.90), .dark)       // 米白粉笔
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.996, green: 0.878, blue: 0.278), .dark)    // 亮黄 (L ≈ 0.860)
        XCTAssertEqual(AIMathCardTheme.forInkColor(red: 0.404, green: 0.847, blue: 0.996), .dark)    // 浅青 (L ≈ 0.764)

        // 3. PinnedAICard 旧档反序列化（无 cardTheme 字段）兼容并按 renderedHTML 推断主题
        let legacyDarkJSON = Data(#"""
        {
          "id": "44444444-4444-4444-4444-444444444444",
          "rect": [[10, 20], [360, 260]],
          "title": "历史暗色图卡",
          "recognizedExpressionLatex": "y = x^2",
          "finalAnswerLatex": "",
          "renderedHTML": "<html lang=\"zh-CN\" data-theme=\"dark\"></html>",
          "isCollapsed": false,
          "createdAt": 0
        }
        """#.utf8)
        let decodedLegacyDark = try JSONDecoder().decode(PinnedAICard.self, from: legacyDarkJSON)
        XCTAssertNil(decodedLegacyDark.cardTheme)
        XCTAssertEqual(decodedLegacyDark.resolvedCardTheme, .dark)

        let legacyLightJSON = Data(#"""
        {
          "id": "55555555-5555-5555-5555-555555555555",
          "rect": [[10, 20], [360, 260]],
          "title": "历史亮色图卡",
          "recognizedExpressionLatex": "y = x^2",
          "finalAnswerLatex": "",
          "renderedHTML": "<html lang=\"zh-CN\" data-theme=\"light\"></html>",
          "isCollapsed": false,
          "createdAt": 0
        }
        """#.utf8)
        let decodedLegacyLight = try JSONDecoder().decode(PinnedAICard.self, from: legacyLightJSON)
        XCTAssertNil(decodedLegacyLight.cardTheme)
        XCTAssertEqual(decodedLegacyLight.resolvedCardTheme, .light)

        // 显式 cardTheme 编码往返一致且优先于 HTML 内容
        let explicitCard = PinnedAICard(
            rect: CGRect(x: 0, y: 0, width: 320, height: 220),
            title: "显式主题卡",
            recognizedExpressionLatex: "y = e^x",
            finalAnswerLatex: "",
            renderedHTML: "<html data-theme=\"light\"></html>",
            cardTheme: .dark
        )
        let roundTrip = try JSONDecoder().decode(PinnedAICard.self, from: try JSONEncoder().encode(explicitCard))
        XCTAssertEqual(roundTrip.cardTheme, .dark)
        XCTAssertEqual(roundTrip.resolvedCardTheme, .dark)

        // 4. 暗色独立函数图完整定义 --accent-soft 且选中图例芯片有深蓝底+亮白字高对比规则
        let plotResult = AIAnalysisResult(
            intent: .plot,
            recognizedExpression: "y = x^2,\\; y = e^x",
            plotSpec: AIPlotSpec(
                title: "暗色对比图",
                curves: [
                    AIPlotCurve(fn: "x^2", label: "y = x^2", color: "#1E78FF"),
                    AIPlotCurve(fn: "e^x", label: "y = e^x", color: "#16A34A")
                ]
            )
        )
        let darkAssets = AIMathCardRenderer.extractStandaloneAssets(from: plotResult, theme: .dark)
        let darkPlotHTML = try XCTUnwrap(darkAssets.first?.renderedHTML)
        XCTAssertTrue(darkPlotHTML.contains("data-theme=\"dark\""))
        XCTAssertTrue(darkPlotHTML.contains("--accent-soft: rgba(76, 148, 255, 0.22);"))
        XCTAssertTrue(darkPlotHTML.contains("html[data-theme=\"dark\"] .ib-legend-chip.is-active"))
        XCTAssertTrue(darkPlotHTML.contains("background: rgba(76, 148, 255, 0.24);"))
        XCTAssertTrue(darkPlotHTML.contains("color: #F8FAFC;"))
    }
}
