import AVFoundation
import Foundation
import XCTest
@testable import InkBridgeKit

// MARK: - 神经 TTS 零扣费门控、口语数学清洗、自动降级与端侧语音品质排序单测

final class NeuralTTSTests: XCTestCase {

    // MARK: - 测试专用 URLProtocol 拦截器（严格隔离并发请求，捕获所有出站网络调用）

    private final class MockTTSURLProtocol: URLProtocol, @unchecked Sendable {
        typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

        private static let lock = NSLock()
        nonisolated(unsafe) private static var handlersByHost: [String: Handler] = [:]
        nonisolated(unsafe) private static var recordedURLsByHost: [String: [URL]] = [:]

        static func register(host: String, handler: @escaping Handler) {
            lock.withLock {
                handlersByHost[host.lowercased()] = handler
                recordedURLsByHost[host.lowercased()] = []
            }
        }

        static func unregister(host: String) {
            lock.withLock {
                handlersByHost.removeValue(forKey: host.lowercased())
                recordedURLsByHost.removeValue(forKey: host.lowercased())
            }
        }

        static func recordedURLs(forHost host: String) -> [URL] {
            lock.withLock { recordedURLsByHost[host.lowercased()] ?? [] }
        }

        static func makeSession() -> URLSession {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [MockTTSURLProtocol.self]
            return URLSession(configuration: cfg)
        }

        override class func canInit(with request: URLRequest) -> Bool {
            guard let host = request.url?.host?.lowercased() else { return false }
            return lock.withLock { handlersByHost[host] != nil }
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let url = request.url, let host = url.host?.lowercased() else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let handler: Handler? = Self.lock.withLock {
                Self.recordedURLsByHost[host, default: []].append(url)
                return Self.handlersByHost[host]
            }
            guard let handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    client?.urlProtocol(self, didLoad: data)
                }
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    // MARK: 1. 硬性零扣费门控测试（默认 allowPaidCloudTTS == false 绝不向任何付费 TTS API 发请求）

    @MainActor
    func testDefaultZeroCostGuardNeverContactsPaidTTSAPIsEvenWhenPoolHasAllKeys() async throws {
        let hostGemini = "mock-gem-zerocost-\(UUID().uuidString.prefix(8).lowercased()).test"
        let hostOpenAI = "mock-oai-zerocost-\(UUID().uuidString.prefix(8).lowercased()).test"
        let hostDeepSeek = "mock-ds-zerocost-\(UUID().uuidString.prefix(8).lowercased()).test"
        let hostChat = "mock-kimi-zerocost-\(UUID().uuidString.prefix(8).lowercased()).test"

        defer {
            MockTTSURLProtocol.unregister(host: hostGemini)
            MockTTSURLProtocol.unregister(host: hostOpenAI)
            MockTTSURLProtocol.unregister(host: hostDeepSeek)
            MockTTSURLProtocol.unregister(host: hostChat)
        }

        let forbidHandler: MockTTSURLProtocol.Handler = { req in
            XCTFail("allowPaidCloudTTS == false 时绝不允许请求付费 TTS 接口：\(req.url?.absoluteString ?? "")")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        MockTTSURLProtocol.register(host: hostGemini, handler: forbidHandler)
        MockTTSURLProtocol.register(host: hostOpenAI, handler: forbidHandler)
        MockTTSURLProtocol.register(host: hostDeepSeek, handler: forbidHandler)
        MockTTSURLProtocol.register(host: hostChat) { req in
            let sse = """
            data: {"choices":[{"delta":{"content":"{\\"speak\\":\\"双曲线已经画好了。\\"}\\n"}}]}

            data: [DONE]

            """
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, Data(sse.utf8))
        }

        let keychain = InMemoryAIKeychainStore()
        let kimi = AIServiceProfile(
            name: "Kimi Code",
            provider: .openai,
            baseURL: "https://\(hostChat)/coding/v1",
            defaultModel: "k3.2-flash"
        )
        let gemini = AIServiceProfile(
            name: "Google Gemini 原生",
            provider: .google,
            baseURL: "https://\(hostGemini)/v1beta",
            defaultModel: "gemini-2.5-flash"
        )
        let openai = AIServiceProfile(
            name: "OpenAI",
            provider: .openai,
            baseURL: "https://\(hostOpenAI)/v1",
            defaultModel: "gpt-4o"
        )
        let deepseek = AIServiceProfile(
            name: "DeepSeek",
            provider: .deepseek,
            baseURL: "https://\(hostDeepSeek)",
            defaultModel: "deepseek-chat"
        )
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keychain)
        try store.upsertProfile(kimi, apiKey: "sk-kimi")
        try store.upsertProfile(gemini, apiKey: "AIza-gemini")
        try store.upsertProfile(openai, apiKey: "sk-openai")
        try store.upsertProfile(deepseek, apiKey: "sk-deepseek")
        store.updateRealtimeVoiceBinding {
            $0.profileID = kimi.id
            $0.enableVoicePlayback = true
            // 故意写入一个云端音色名，验证 allowPaidCloudTTS == false 时仍然绝对不会出网扣费
            $0.voiceName = "gemini:Aoede"
        }

        // 1) 默认值必须严格关闭付费云端 TTS
        XCTAssertFalse(store.bindings.realtimeVoice.allowPaidCloudTTS)

        // 2) RealtimeTransportFactory 解析出的配置不得附带任何付费 TTS 凭据
        let resolved = try RealtimeTransportFactory.resolveConfig(from: store, includeCoursewareTools: false)
        XCTAssertFalse(resolved.allowPaidCloudTTS)
        XCTAssertTrue(resolved.cloudTTSCredentials.isEmpty)

        // 3) 路由规划必须只含 .systemLocal
        let manualCreds = RealtimeTransportFactory.resolveCloudTTSCredentials(from: store)
        XCTAssertEqual(manualCreds.count, 3, "只读扫描应能识别 Gemini/OpenAI/DeepSeek 三组凭据并排除 Kimi")
        let route = NeuralTTSClient.planRoute(
            rawVoiceName: "gemini:Aoede",
            allowPaidCloudTTS: false,
            credentials: manualCreds
        )
        XCTAssertEqual(route.map(\.provider), [.systemLocal])

        // 4) 直接调用 NeuralTTSClient 也不得发任何网络请求
        let mockSession = MockTTSURLProtocol.makeSession()
        let client = NeuralTTSClient(session: mockSession)
        let cloudResult = await client.synthesizeCloudPCMBufferIfAllowed(
            text: "双曲线画好了",
            rawVoiceName: "gemini:Aoede",
            allowPaidCloudTTS: false,
            credentials: manualCreds
        )
        XCTAssertNil(cloudResult)

        // 5) 即使手动给 StreamingVoiceFallbackTransport 塞入 cloudTTSCredentials，只要 allowPaidCloudTTS == false 仍零付费请求且走端侧播报
        var forcedConfig = resolved
        forcedConfig.cloudTTSCredentials = manualCreds
        forcedConfig.allowPaidCloudTTS = false
        let transport = StreamingVoiceFallbackTransport(
            config: forcedConfig,
            session: mockSession,
            ttsClient: client
        )
        try await transport.connect()

        let collector = Task<[RealtimeEvent], Never> {
            var collected: [RealtimeEvent] = []
            for await event in transport.events {
                collected.append(event)
                if case .speakFallbackText = event { break }
            }
            return collected
        }

        await transport.sendTextUtterance("画双曲线")
        let events = await collector.value
        await transport.disconnect()

        XCTAssertTrue(events.contains { if case .speakFallbackText = $0 { return true }; return false })
        XCTAssertFalse(events.contains { if case .audioOutputPCM = $0 { return true }; return false })
        XCTAssertTrue(MockTTSURLProtocol.recordedURLs(forHost: hostGemini).isEmpty)
        XCTAssertTrue(MockTTSURLProtocol.recordedURLs(forHost: hostOpenAI).isEmpty)
        XCTAssertTrue(MockTTSURLProtocol.recordedURLs(forHost: hostDeepSeek).isEmpty)
    }

    // MARK: 2. 跨服务商凭据只读自动发现（Kimi 推理 + 开启付费后复用 Gemini/OpenAI/DeepSeek，且不改 Keychain）

    @MainActor
    func testOptInPaidCloudTTSAutoDiscoversGeminiFromPoolWhileReasoningUsesKimi() throws {
        let keychain = InMemoryAIKeychainStore()
        let kimi = AIServiceProfile(
            name: "Kimi Code",
            provider: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            defaultModel: "k3.2-flash"
        )
        let gemini = AIServiceProfile(
            name: "Google Gemini 原生",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-4-helium"
        )
        let deepseek = AIServiceProfile(
            name: "DeepSeek",
            provider: .deepseek,
            baseURL: "https://api.deepseek.com",
            defaultModel: "deepseek-chat"
        )
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keychain)
        try store.upsertProfile(kimi, apiKey: "sk-kimi-real")
        try store.upsertProfile(gemini, apiKey: "AIza-gemini-real")
        try store.upsertProfile(deepseek, apiKey: "sk-ds-real")

        store.updateRealtimeVoiceBinding {
            $0.profileID = kimi.id
            $0.modelOverride = "k3.2-flash"
            $0.enableVoicePlayback = true
            $0.allowPaidCloudTTS = true
            $0.voiceName = "gemini:Aoede"
        }

        let cfg = try RealtimeTransportFactory.resolveConfig(from: store, includeCoursewareTools: false)
        XCTAssertEqual(cfg.model, "k3.2-flash")
        XCTAssertEqual(cfg.transportKind, .streamingFallback)
        XCTAssertTrue(cfg.allowPaidCloudTTS)
        XCTAssertEqual(cfg.cloudTTSCredentials.map(\.provider), [.gemini, .deepSeek])
        XCTAssertEqual(cfg.cloudTTSCredentials.first?.apiKey, "AIza-gemini-real")

        // 验证 Kimi 密钥和原配置丝毫未被篡改
        XCTAssertEqual(try store.loadAPIKey(for: kimi.id), "sk-kimi-real")
        XCTAssertEqual(try store.loadAPIKey(for: gemini.id), "AIza-gemini-real")
        XCTAssertEqual(store.resolvedRealtimeVoiceModel(), "k3.2-flash")

        // 验证路由顺序：显式选 gemini:Aoede -> [gemini(Aoede), deepSeek(stella), systemLocal]
        let route = NeuralTTSClient.planRoute(
            rawVoiceName: cfg.ttsVoiceSelection,
            allowPaidCloudTTS: cfg.allowPaidCloudTTS,
            credentials: cfg.cloudTTSCredentials
        )
        XCTAssertEqual(route.map(\.provider), [.gemini, .deepSeek, .systemLocal])
        XCTAssertEqual(route.first?.voiceID, "Aoede")
    }

    // MARK: 3. 多级云端故障降级（Gemini 404 自动切 3.8-flash-tts / Gemini 失败切 OpenAI / 全部失败回退系统人声）

    func testGemini404CascadesToNewerTTSModelAndHealthFailureFallsOverToOpenAI() async throws {
        let hostGemini = "mock-gem-cascade-\(UUID().uuidString.prefix(8).lowercased()).test"
        let hostOpenAI = "mock-oai-failover-\(UUID().uuidString.prefix(8).lowercased()).test"
        defer {
            MockTTSURLProtocol.unregister(host: hostGemini)
            MockTTSURLProtocol.unregister(host: hostOpenAI)
        }

        let fakePCM = Data(repeating: 0x2A, count: 960)
        let fakeGeminiJSON = """
        {"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"audio/L16;codec=pcm;rate=24000","data":"\(fakePCM.base64EncodedString())"}}]}}]}
        """

        // 1) 模拟 gemini-2.5-flash-preview-tts 返回 404 -> 自动切到 gemini-3.8-flash-tts 成功直出 24kHz PCM
        MockTTSURLProtocol.register(host: hostGemini) { req in
            let path = req.url?.absoluteString ?? ""
            if path.contains("gemini-2.5-flash-preview-tts") {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":{"message":"model retired"}}"#.utf8))
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, Data("data: \(fakeGeminiJSON)\n\n".utf8))
        }

        let gemCred = NeuralTTSCredential(
            profileName: "Gemini",
            provider: .gemini,
            baseURL: "https://\(hostGemini)/v1beta",
            apiKey: "AIza-test"
        )
        let oaiCred = NeuralTTSCredential(
            profileName: "OpenAI",
            provider: .openAI,
            baseURL: "https://\(hostOpenAI)/v1",
            apiKey: "sk-oai-test"
        )

        let session = MockTTSURLProtocol.makeSession()
        let client = NeuralTTSClient(session: session, requestTimeoutSeconds: 2.0)

        let firstTry = await client.synthesizeCloudPCMBufferIfAllowed(
            text: "坐标轴补上了",
            rawVoiceName: "gemini:Kore",
            allowPaidCloudTTS: true,
            credentials: [gemCred, oaiCred]
        )
        XCTAssertNotNil(firstTry)
        XCTAssertEqual(firstTry?.result.provider, .gemini)
        XCTAssertEqual(firstTry?.pcm16, fakePCM)
        XCTAssertEqual(client.healthTracker.preferredGeminiModel(), "gemini-3.8-flash-tts")

        // 2) 模拟 Gemini 403 永久鉴权失败 -> 自动熔断并无缝切换至 OpenAI /audio/speech 返回 24kHz PCM
        let oaiPCM = Data(repeating: 0x3C, count: 1200)
        MockTTSURLProtocol.register(host: hostGemini) { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":{"message":"forbidden"}}"#.utf8))
        }
        MockTTSURLProtocol.register(host: hostOpenAI) { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/pcm"]
            )!
            return (resp, oaiPCM)
        }

        let failoverTry = await client.synthesizeCloudPCMBufferIfAllowed(
            text: "焦点已经标好了",
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: [gemCred, oaiCred]
        )
        XCTAssertNotNil(failoverTry)
        XCTAssertEqual(failoverTry?.result.provider, .openAI)
        XCTAssertEqual(failoverTry?.pcm16, oaiPCM)
        XCTAssertFalse(client.healthTracker.isHealthy(.gemini), "Gemini 403 后应进入熔断冷却")
        XCTAssertTrue(client.healthTracker.isHealthy(.openAI))

        // 3) 若 OpenAI 也返回 500，则合成返回 nil 以便上层无缝回退免费系统人声（绝不静音卡死）
        MockTTSURLProtocol.register(host: hostOpenAI) { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (resp, Data("server error".utf8))
        }
        let allFailed = await client.synthesizeCloudPCMBufferIfAllowed(
            text: "测试兜底",
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: [gemCred, oaiCred]
        )
        XCTAssertNil(allFailed)
    }

    // MARK: 4. 请求构造校验 & 音频头识别/WAV 解码测试

    func testCloudTTSRequestBuildersAndAudioHeaderDetection() throws {
        let gemCred = NeuralTTSCredential(
            profileName: "Gemini",
            provider: .gemini,
            baseURL: "https://generativelanguage.googleapis.com",
            apiKey: "AIza-key-123"
        )
        let gemReq = try NeuralTTSClient.buildGeminiTTSRequest(
            credential: gemCred,
            text: "双曲线画好了",
            voiceName: "Aoede"
        )
        XCTAssertEqual(
            gemReq.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-preview-tts:streamGenerateContent?alt=sse"
        )
        XCTAssertEqual(gemReq.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-key-123")
        let gemBody = try XCTUnwrap(gemReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let genCfg = try XCTUnwrap(gemBody["generationConfig"] as? [String: Any])
        XCTAssertEqual(genCfg["responseModalities"] as? [String], ["AUDIO"])

        let oaiCred = NeuralTTSCredential(
            profileName: "OpenAI",
            provider: .openAI,
            baseURL: "https://api.openai.com/v1/",
            apiKey: "sk-oai-123"
        )
        let oaiMiniReq = try NeuralTTSClient.buildOpenAITTSRequest(
            credential: oaiCred,
            text: "坐标轴补上了",
            voice: "coral",
            model: "gpt-4o-mini-tts",
            includeInstructions: true
        )
        XCTAssertEqual(oaiMiniReq.url?.absoluteString, "https://api.openai.com/v1/audio/speech")
        XCTAssertEqual(oaiMiniReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-oai-123")
        let oaiMiniBody = try XCTUnwrap(oaiMiniReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(oaiMiniBody["voice"] as? String, "coral")
        XCTAssertEqual(oaiMiniBody["response_format"] as? String, "pcm")
        XCTAssertNotNil(oaiMiniBody["instructions"])

        // tts-1 回退映射 coral -> nova 且不带 instructions
        let oaiLegacyReq = try NeuralTTSClient.buildOpenAITTSRequest(
            credential: oaiCred,
            text: "坐标轴补上了",
            voice: "coral",
            model: "tts-1",
            includeInstructions: false
        )
        let oaiLegacyBody = try XCTUnwrap(oaiLegacyReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(oaiLegacyBody["voice"] as? String, "nova")
        XCTAssertNil(oaiLegacyBody["instructions"])

        // 音频封装头识别 + WAV 零拷贝剥离
        let rawPCM = Data([0x10, 0x00, 0x20, 0x00, 0x30, 0x00, 0x40, 0x00])
        let wav = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: rawPCM, sampleRate: 24_000, channels: 1)
        XCTAssertEqual(NeuralTTSAudioDecoder.detectEncodedFileExtension(data: wav, contentType: nil), "wav")
        XCTAssertEqual(NeuralTTSAudioDecoder.detectEncodedFileExtension(data: Data([0x49, 0x44, 0x33, 0x03]), contentType: nil), "mp3")
        XCTAssertEqual(NeuralTTSAudioDecoder.detectEncodedFileExtension(data: Data([0xFF, 0xFB, 0x90, 0x00]), contentType: nil), "mp3")
        XCTAssertNil(NeuralTTSAudioDecoder.detectEncodedFileExtension(data: rawPCM, contentType: "audio/pcm"))

        let decodedWAV = try NeuralTTSAudioDecoder.decodeEncodedAudioToPCM16(data: wav, fileExtension: "wav")
        XCTAssertEqual(decodedWAV.sampleRate, 24_000)
        XCTAssertEqual(decodedWAV.pcm16, rawPCM)
        XCTAssertEqual(NeuralTTSAudioDecoder.extractSampleRate(fromMimeType: "audio/L16;codec=pcm;rate=24000"), 24_000)
        XCTAssertEqual(NeuralTTSAudioDecoder.extractSampleRate(fromMimeType: "audio/pcm;rate=16000"), 16_000)
    }

    // MARK: 5. 口语化数学朗读清洗 & XML/SSML 转义测试

    func testSpokenMathNormalizerAndXMLEscaping() {
        // 典型圆锥曲线弦长公式与不等式
        let chord = SpokenMathTextNormalizer.normalizeForSpeech("通径长 |AB| = 2b²/a，且 e = c/a >= 1。")
        XCTAssertTrue(chord.contains("AB的长度等于a分之2b的平方"), "实际输出：\(chord)")
        XCTAssertTrue(chord.contains("大于等于"), "实际输出：\(chord)")
        XCTAssertFalse(chord.contains("|"), "不应残留竖线符号：\(chord)")
        XCTAssertFalse(chord.contains(">="), "不应残留原始 ASCII 算符：\(chord)")

        // LaTeX + Markdown + 希腊字母清洗
        let latex = SpokenMathTextNormalizer.normalizeForSpeech("**结论**：$\\frac{1}{2} + x^2 \\leq \\sqrt{5}$，其中 `\\alpha = 30°`。")
        XCTAssertTrue(latex.contains("2分之1"), "实际输出：\(latex)")
        XCTAssertTrue(latex.contains("x的平方"), "实际输出：\(latex)")
        XCTAssertTrue(latex.contains("小于等于"), "实际输出：\(latex)")
        XCTAssertTrue(latex.contains("根号5"), "实际输出：\(latex)")
        XCTAssertTrue(latex.contains("阿尔法等于30度"), "实际输出：\(latex)")
        XCTAssertFalse(latex.contains("**"))
        XCTAssertFalse(latex.contains("$"))
        XCTAssertFalse(latex.contains("`"))
        XCTAssertFalse(latex.contains("\\"))

        // 保护非数学斜杠（I/O、m/s）
        let protected = SpokenMathTextNormalizer.normalizeForSpeech("速度 10 m/s，检查 I/O 吞吐。")
        XCTAssertTrue(protected.contains("m/s"), "单位 m/s 不应误转为分式：\(protected)")
        XCTAssertTrue(protected.contains("I/O"), "缩写 I/O 不应误转为分式：\(protected)")

        // XML / SSML 安全转义
        XCTAssertEqual(
            SpokenMathTextNormalizer.escapeXML(#"a < b & c > "d" 'e'"#),
            "a &lt; b &amp; c &gt; &quot;d&quot; &apos;e&apos;"
        )
    }

    // MARK: 6. 端侧中文语音品质排序与性别/指定音色优选测试

    func testLocalChineseVoiceSelectorRanksNeuralPremiumEnhancedAboveCompactAndPenalizesEloquence() {
        let compactTingting = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.voice.compact.zh-CN.Tingting",
            name: "Tingting",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.default.rawValue,
            gender: .female
        )
        let eloquenceEddy = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.eloquence.zh-CN.Eddy",
            name: "Eddy",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.default.rawValue,
            gender: .male
        )
        let enhancedTingting = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.voice.enhanced.zh-CN.Tingting",
            name: "Tingting",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.enhanced.rawValue,
            gender: .female
        )
        let premiumYue = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.voice.premium.zh-CN.Yue",
            name: "Yue",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.premium.rawValue,
            gender: .female
        )
        let enhancedMaleLimu = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.voice.enhanced.zh-CN.Li-mu",
            name: "Li-mu",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.enhanced.rawValue,
            gender: .male
        )
        let siriNeural = LocalSpeechVoiceDescriptor(
            identifier: "com.apple.ttsbundle.gryphon-neural_Linfei_zh-CN_premium",
            name: "声音2",
            language: "zh-CN",
            qualityRawValue: AVSpeechSynthesisVoiceQuality.enhanced.rawValue,
            gender: .female
        )

        let shuffled = [compactTingting, eloquenceEddy, enhancedTingting, enhancedMaleLimu, premiumYue, siriNeural]
        let ranked = LocalChineseVoiceSelector.rankChineseVoices(shuffled)

        // 严禁把 Eloquence 排入非机械池；排序应为：Siri 神经 > Premium 优质 > Enhanced 增强 > Compact 基础
        XCTAssertFalse(ranked.contains(eloquenceEddy))
        XCTAssertEqual(ranked.first?.identifier, siriNeural.identifier)
        XCTAssertEqual(ranked[1].identifier, premiumYue.identifier)
        XCTAssertEqual(ranked.last?.identifier, compactTingting.identifier)

        // 选男声时优先命中增强普通话男声 Li-mu，而非机械 Eloquence
        let pickedMale = LocalChineseVoiceSelector.selectBestDescriptor(for: .systemMale, from: shuffled)
        XCTAssertEqual(pickedMale?.identifier, enhancedMaleLimu.identifier)

        // 精确指定 system-id 时必须原样命中
        let pickedExact = LocalChineseVoiceSelector.selectBestDescriptor(
            for: .systemVoiceIdentifier(premiumYue.identifier),
            from: shuffled
        )
        XCTAssertEqual(pickedExact?.identifier, premiumYue.identifier)

        // 自然韵律：标准压缩音色语速应比旧版 1.08 更舒缓自然
        let standardProsody = LocalSpeechProsody.recommended(for: .standard)
        XCTAssertLessThan(standardProsody.rate, AVSpeechUtteranceDefaultSpeechRate * 1.0)
    }

    // MARK: 7. voiceName 与 allowPaidCloudTTS 持久化及旧快照向下兼容测试

    @MainActor
    func testVoiceNameAndAllowPaidCloudTTSPersistenceAndLegacyCompatibility() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NeuralTTSPersist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let storageURL = dir.appendingPathComponent("UnifiedAIProfiles.v1.json")

        // 1) 模拟旧版无 allowPaidCloudTTS 字段、仅含历史裸 voiceName = "Kore" 的 JSON 快照
        let legacyBindingJSON = #"{"preferredTransport":"auto","thinkingEffort":"low","voiceName":"Kore","enableVoicePlayback":true,"showSubtitles":true,"preferenceVersion":3}"#
        let decodedLegacy = try JSONDecoder().decode(AIRealtimeVoiceRoleBinding.self, from: Data(legacyBindingJSON.utf8))
        XCTAssertEqual(decodedLegacy.voiceName, "Kore")
        XCTAssertFalse(decodedLegacy.allowPaidCloudTTS, "旧配置升级默认必须关闭付费 API 语音")
        XCTAssertEqual(NeuralTTSVoiceSelection.parse(decodedLegacy.voiceName), .gemini(voiceName: "Kore"))

        // 2) 原生实时协议音色名清洗（防 system:female 透传给 Gemini Live / OpenAI Realtime）
        XCTAssertEqual(NeuralTTSVoiceSelection.sanitizedGeminiLiveVoice(from: "system:female"), "Kore")
        XCTAssertEqual(NeuralTTSVoiceSelection.sanitizedGeminiLiveVoice(from: "gemini:Aoede"), "Aoede")
        XCTAssertEqual(NeuralTTSVoiceSelection.sanitizedOpenAIRealtimeVoice(from: "system:male"), "alloy")
        XCTAssertEqual(NeuralTTSVoiceSelection.sanitizedOpenAIRealtimeVoice(from: "openai:coral"), "coral")

        // 3) 持久化落盘与重加载
        let keychain = InMemoryAIKeychainStore()
        let store = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        try store.upsertProfile(AIServiceProfile(name: "Gemini", provider: .google), apiKey: "AIza-1")
        store.updateRealtimeVoiceBinding {
            $0.voiceName = "system:male"
            $0.allowPaidCloudTTS = true
        }
        let reloaded = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertEqual(reloaded.bindings.realtimeVoice.voiceName, "system:male")
        XCTAssertTrue(reloaded.bindings.realtimeVoice.allowPaidCloudTTS)

        reloaded.updateRealtimeVoiceBinding {
            $0.allowPaidCloudTTS = false
            $0.voiceName = nil
        }
        let reloadedAgain = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertFalse(reloadedAgain.bindings.realtimeVoice.allowPaidCloudTTS)
        XCTAssertNil(reloadedAgain.bindings.realtimeVoice.voiceName)
    }

    // MARK: 8. 插话打断（Barge-In）毫秒级取消在途云端 TTS 合成测试

    func testStreamingTransportBargeInInterruptCancelsInFlightCloudTTS() async throws {
        let hostChat = "mock-chat-bargein-\(UUID().uuidString.prefix(8).lowercased()).test"
        let hostOpenAI = "mock-oai-bargein-\(UUID().uuidString.prefix(8).lowercased()).test"
        defer {
            MockTTSURLProtocol.unregister(host: hostChat)
            MockTTSURLProtocol.unregister(host: hostOpenAI)
        }

        MockTTSURLProtocol.register(host: hostChat) { req in
            let sse = """
            data: {"choices":[{"delta":{"content":"{\\"speak\\":\\"第一句正在准备播放，马上就来。\\"}\\n"}}]}

            data: [DONE]

            """
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            return (resp, Data(sse.utf8))
        }

        MockTTSURLProtocol.register(host: hostOpenAI) { req in
            // 故意延迟模拟慢速云端 TTS，给 interrupt() 留出抢占取消窗口
            Thread.sleep(forTimeInterval: 0.35)
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "audio/pcm"]
            )!
            return (resp, Data(repeating: 0x55, count: 4800))
        }

        let oaiCred = NeuralTTSCredential(
            profileName: "OpenAI",
            provider: .openAI,
            baseURL: "https://\(hostOpenAI)/v1",
            apiKey: "sk-oai"
        )
        let cfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(hostChat)/v1",
            model: "k3.2-flash",
            apiKey: "sk-kimi",
            voiceName: "openai:coral",
            ttsVoiceSelection: "openai:coral",
            enableVoicePlayback: true,
            allowPaidCloudTTS: true,
            cloudTTSCredentials: [oaiCred]
        )
        let session = MockTTSURLProtocol.makeSession()
        let transport = StreamingVoiceFallbackTransport(
            config: cfg,
            session: session,
            ttsClient: NeuralTTSClient(session: session, requestTimeoutSeconds: 2.0)
        )
        try await transport.connect()

        let eventsTask = Task<[RealtimeEvent], Never> {
            var list: [RealtimeEvent] = []
            for await event in transport.events {
                list.append(event)
                if case .stateChanged(.disconnected) = event { break }
            }
            return list
        }

        await transport.sendTextUtterance("讲解双曲线")
        try await Task.sleep(nanoseconds: 80_000_000)
        await transport.interrupt()
        try await Task.sleep(nanoseconds: 450_000_000)
        await transport.disconnect()

        let events = await eventsTask.value
        guard let interruptIdx = events.firstIndex(of: .interrupted) else {
            XCTFail("应收到 .interrupted 事件")
            return
        }
        let trailingAudio = events[(interruptIdx + 1)...].contains {
            if case .audioOutputPCM = $0 { return true }
            return false
        }
        XCTAssertFalse(trailingAudio, "Barge-In 打断后严禁再泄漏过期云端 PCM 音频块")
    }
}
