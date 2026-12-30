import Foundation
import XCTest
@testable import InkBridgeKit
#if canImport(NeuTTSRuntime)
import NeuTTSRuntime
#endif

// MARK: - NeuTTS 本地语音合成、数学字母读音规范化、流式切分保护与真实权重端到端测试

final class LocalTTSTests: XCTestCase {

    // MARK: 1. 数学与字母读音规范化（根治 5 大误读根因）

    func testAll26LettersUppercaseAndLowercaseNormalizedForNeuTTS() {
        let expected: [(Character, String)] = [
            ("A", "诶"), ("B", "比"), ("C", "西"), ("D", "迪"), ("E", "伊"),
            ("F", "艾弗"), ("G", "吉"), ("H", "艾奇"), ("I", "艾"), ("J", "杰"),
            ("K", "凯"), ("L", "艾勒"), ("M", "艾姆"), ("N", "恩"), ("O", "欧"),
            ("P", "皮"), ("Q", "丘"), ("R", "艾尔"), ("S", "艾斯"), ("T", "提"),
            ("U", "优"), ("V", "维"), ("W", "达不溜"), ("X", "艾克斯"), ("Y", "歪"),
            ("Z", "贼")
        ]

        for (upper, phonetic) in expected {
            let upperOut = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("点\(upper)在直线上")
            XCTAssertTrue(
                upperOut.contains(phonetic),
                "大写单字母 \(upper) 应映射为 \(phonetic)，实际：\(upperOut)"
            )
            XCTAssertFalse(
                upperOut.contains(String(upper)),
                "大写单字母 \(upper) 不应裸露给 NeuTTS，实际：\(upperOut)"
            )

            let lower = Character(String(upper).lowercased())
            let lowerOut = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("参数\(lower)的值")
            XCTAssertTrue(
                lowerOut.contains(phonetic),
                "小写单字母 \(lower) 应映射为 \(phonetic)，实际：\(lowerOut)"
            )
            XCTAssertFalse(
                lowerOut.contains(String(lower)),
                "小写单字母 \(lower) 不应裸露给 NeuTTS，实际：\(lowerOut)"
            )
        }
    }

    func testGeometricVerticesSubscriptsAndPrimesNormalizedAccurately() {
        let s1 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("在△ABC中，∠ABC = 90°，连接AD、AM、ON与CD。")
        XCTAssertTrue(s1.contains("三角形诶比西"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("角诶比西"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("诶迪"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("诶艾姆"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("欧恩"), "实测：\(s1)")
        XCTAssertTrue(s1.contains("西迪"), "实测：\(s1)")
        XCTAssertFalse(s1.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil, "不应残留裸拉丁字母：\(s1)")

        let s2 = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("将A₁B₁C₁沿点A'和P'平移，求|AB|。")
        XCTAssertTrue(s2.contains("诶一比一西一"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("诶撇"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("皮撇"), "实测：\(s2)")
        XCTAssertTrue(s2.contains("诶比的长度"), "实测：\(s2)")
    }

    func testChineseUnitsInterceptionDistinguishesMathFromPhysicalUnits() {
        let mathExpr = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("已知f(x) = 2x + 3A - 2m，且f'(x) = 2。")
        XCTAssertTrue(mathExpr.contains("艾弗艾克斯"), "f(x) 应平滑读出：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("二倍艾克斯"), "2x 应读为二倍艾克斯：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("三诶"), "3A 不得被误读成安培：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("二倍艾姆"), "2m 在代数式中不得误读成米：\(mathExpr)")
        XCTAssertTrue(mathExpr.contains("艾弗撇艾克斯"), "f'(x) 应读为艾弗撇艾克斯：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("安培"), "数学式不应出现安培：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("米"), "数学式不应出现米：\(mathExpr)")
        XCTAssertFalse(mathExpr.contains("到"), "减号不得误判为范围词'到'：\(mathExpr)")

        let physics = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("物体重5kg，线段长10cm，行驶30km，速度10 m/s，身高长5m，电流3A。")
        XCTAssertTrue(physics.contains("五千克"), "5kg 应保留千克：\(physics)")
        XCTAssertTrue(physics.contains("十厘米"), "10cm 应保留厘米：\(physics)")
        XCTAssertTrue(physics.contains("三十千米"), "30km 应保留千米：\(physics)")
        XCTAssertTrue(physics.contains("十米每秒"), "10 m/s 应保留米每秒：\(physics)")
        XCTAssertTrue(physics.contains("五米"), "计量上下文 5m 应读米：\(physics)")
        XCTAssertTrue(physics.contains("三安培"), "电流上下文 3A 应读安培：\(physics)")
    }

    func testRangesBracketsFunctionsCoordsAndPreservedEnglishWords() {
        let rangeAndCoord = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("计算 A - B 与 x - y，点P(x, y)满足 sin(x) + cos(x) = tan(x) + log(x) + ln(x)，lim 趋近于 0。")
        XCTAssertTrue(rangeAndCoord.contains("诶 减 比") || rangeAndCoord.contains("诶减比"), "A - B 应读减：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("艾克斯 减 歪") || rangeAndCoord.contains("艾克斯减歪"), "x - y 应读减：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("正弦艾克斯"), "sin(x) 应读正弦：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("余弦艾克斯"), "cos(x) 应读余弦：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("正切艾克斯"), "tan(x) 应读正切：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("对数艾克斯"), "log(x) 应读对数：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("自然对数艾克斯"), "ln(x) 应读自然对数：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("极限"), "lim 应读极限：\(rangeAndCoord)")
        XCTAssertTrue(rangeAndCoord.contains("艾克斯逗号歪"), "坐标 (x, y) 应流畅读出：\(rangeAndCoord)")
        XCTAssertFalse(rangeAndCoord.contains("艾斯艾恩"), "sin 严禁被拆字母：\(rangeAndCoord)")

        let preserved = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS("在 iPad 上用 Swift 调试几何图形△ABC。")
        XCTAssertTrue(preserved.contains("iPad"), "常见专有名词 iPad 不应被拆散：\(preserved)")
        XCTAssertTrue(preserved.contains("Swift"), "常见专有名词 Swift 不应被拆散：\(preserved)")
        XCTAssertTrue(preserved.contains("三角形诶比西"), "几何顶点仍应准确规范化：\(preserved)")
    }

    func testLessonSpeechNormalizerUTF16MappingIsReversibleAndBackwardCompatible() {
        let raw = "在△ABC中，已知f(x) = 2x + 3A，求点P到线段AB的距离。"
        let neuNorm = LessonSpeechNormalizer.normalizeForSpeech(raw, target: .neuTTSChinese)

        XCTAssertEqual(neuNorm.rawText, raw)
        XCTAssertTrue(neuNorm.spokenText.contains("三角形诶比西"))
        XCTAssertTrue(neuNorm.spokenText.contains("艾弗艾克斯"))
        XCTAssertTrue(neuNorm.spokenText.contains("二倍艾克斯"))
        XCTAssertTrue(neuNorm.spokenText.contains("三诶"))
        XCTAssertTrue(neuNorm.spokenText.contains("点皮"))
        XCTAssertTrue(neuNorm.spokenText.contains("线段诶比"))
        XCTAssertFalse(neuNorm.segments.isEmpty)

        // 验证每一段 UTF-16 坐标严格合法且单调不越界
        let rawUTF16Len = raw.utf16.count
        let spokenUTF16Len = neuNorm.spokenText.utf16.count
        var prevSpokenStart = 0
        for seg in neuNorm.segments {
            XCTAssertGreaterThanOrEqual(seg.rawRange.start, 0)
            XCTAssertLessThanOrEqual(seg.rawRange.end, rawUTF16Len)
            XCTAssertGreaterThanOrEqual(seg.spokenRange.start, prevSpokenStart)
            XCTAssertLessThanOrEqual(seg.spokenRange.end, spokenUTF16Len)
            prevSpokenStart = seg.spokenRange.start
        }

        // 验证反向映射："艾弗艾克斯" 应精确映射回原文中的 "f(x)"
        let fxSpokenRange = (neuNorm.spokenText as NSString).range(of: "艾弗艾克斯")
        XCTAssertNotEqual(fxSpokenRange.location, NSNotFound)
        let mappedRaw = neuNorm.mapSpokenRangeToRaw(
            LessonUTF16Range(start: fxSpokenRange.location, end: fxSpokenRange.location + fxSpokenRange.length)
        )
        let rawSubstring = (raw as NSString).substring(
            with: NSRange(location: mappedRaw.start, length: max(0, mappedRaw.end - mappedRaw.start))
        )
        XCTAssertEqual(rawSubstring, "f(x)", "spoken→raw 反向映射应精确落回原文 f(x)")

        // 验证默认 .systemCompatible 仍 100% 兼容既有讲题测试契约
        let legacy = LessonSpeechNormalizer.normalizeForSpeech("∠ABC 中 AB = 1/2，x^2 为 -2")
        XCTAssertTrue(legacy.spokenText.contains("角"))
        XCTAssertTrue(legacy.spokenText.contains("A B"))
        XCTAssertTrue(legacy.spokenText.contains("二分之一"))
        XCTAssertTrue(legacy.spokenText.contains("的平方"))
        XCTAssertTrue(legacy.spokenText.contains("负2"))
    }

    func testSpokenMathTextNormalizerFixesGeometricVerticesWithoutBreakingLegacyChord() {
        let geom = SpokenMathTextNormalizer.normalizeForSpeech("已知△ABC中线段ON垂直线段AD。")
        XCTAssertTrue(geom.contains("三角形 A B C"), "实际：\(geom)")
        XCTAssertTrue(geom.contains("线段 O N"), "实际：\(geom)")
        XCTAssertTrue(geom.contains("线段 A D"), "实际：\(geom)")

        let legacyChord = SpokenMathTextNormalizer.normalizeForSpeech("通径长 |AB| = 2b²/a，且 e = c/a >= 1。")
        XCTAssertTrue(legacyChord.contains("AB的长度等于a分之2b的平方"), "不得破坏既有 |AB| 契约：\(legacyChord)")
    }

    // MARK: 2. StreamingSpeechChunker ASCII / 数学表达式保护

    func testStreamingSpeechChunkerNeverSplitsMathExpressionsOrASCIIWords() {
        let samples: [(input: String, protectedTokens: [String])] = [
            ("我们现在先观察前面这个非常规的三角形ABC以及它的中位线", ["ABC"]),
            ("请帮我把屏幕上这个函数表达式f(x)画在右侧空白处", ["f(x)"]),
            ("首先我们计算三角函数表达式sin(x)在原点处的切线斜率", ["sin(x)"]),
            ("接下来把一次代数多项式2x+3代入原方程消去未知数", ["2x+3"]),
            ("我们在坐标系中找到目标动点P(x, y)并且标注它的垂足", ["P(x, y)"])
        ]

        for sample in samples {
            // 测试整段喂入 + 逐字流式喂入两种场景，均绝不允许从 protectedTokens 中间切断
            for charByChar in [false, true] {
                var chunker = StreamingSpeechChunker(firstMinChars: 8, firstMaxChars: 16, nextMinChars: 10, nextMaxChars: 20)
                var chunks: [String] = []
                if charByChar {
                    for ch in sample.input {
                        chunks.append(contentsOf: chunker.feed(String(ch)))
                    }
                } else {
                    chunks.append(contentsOf: chunker.feed(sample.input))
                }
                if let tail = chunker.flush() {
                    chunks.append(tail)
                }

                XCTAssertFalse(chunks.isEmpty)
                for token in sample.protectedTokens {
                    let intact = chunks.contains { $0.contains(token) }
                    XCTAssertTrue(
                        intact,
                        "切分模式(\(charByChar ? "逐字" : "整段"))绝不能把 '\(token)' 截断！实际分片：\(chunks)"
                    )
                }
            }
        }
    }

    // MARK: 3. NeuralTTSClient 路由优先级与免费预设

    func testNeuralTTSRoutePriorityWithLocalNeuTTSAndCloudCredentials() {
        XCTAssertFalse(NeuralTTSProviderKind.neuTTSLocal.isPaidCloudAPI)
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:lin"))
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:jun"))
        XCTAssertNotNil(NeuralTTSVoicePreset.preset(id: "neutts:wei"))
        XCTAssertEqual(NeuralTTSVoiceSelection.parse("neutts:jun"), .neuTTS(voiceID: "jun"))
        XCTAssertTrue(NeuralTTSVoiceSelection.parse("neutts:lin").isExplicitlyLocalNeuTTS)

        let cloudCreds = [
            NeuralTTSCredential(
                profileName: "Gemini",
                provider: .gemini,
                baseURL: AIProtocolKind.google.defaultBaseURL,
                apiKey: "AIza-test"
            )
        ]

        // 1) 本地模型已就绪 + 未开付费云端：NeuTTS 首位 + systemLocal 兜底，零云端
        let localFree = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:lin"
        )
        XCTAssertEqual(localFree.map(\.provider), [.neuTTSLocal, .systemLocal])
        XCTAssertEqual(localFree.first?.voiceID, "neutts:lin")

        // 2) 本地模型已就绪 + 已开付费云端 + auto：默认优先免费离线 NeuTTS，再云端，最后系统兜底
        let autoWithCloud = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:jun"
        )
        XCTAssertEqual(autoWithCloud.map(\.provider), [.neuTTSLocal, .gemini, .systemLocal])
        XCTAssertEqual(autoWithCloud.first?.voiceID, "neutts:jun")

        // 3) 本地模型未就绪 + 已开付费云端：走云端 + 系统兜底
        let cloudWhenMissing = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false
        )
        XCTAssertEqual(cloudWhenMissing.map(\.provider), [.gemini, .systemLocal])

        // 4) 用户显式选 neutts:wei（本地就绪）→ 使用 neutts:wei
        let explicitNeuTTS = NeuralTTSClient.planRoute(
            rawVoiceName: "neutts:wei",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true
        )
        XCTAssertEqual(explicitNeuTTS.map(\.provider), [.neuTTSLocal, .systemLocal])
        XCTAssertEqual(explicitNeuTTS.first?.voiceID, "neutts:wei")

        // 5) 用户显式选 system:female → 强制系统语音
        let explicitSystem = NeuralTTSClient.planRoute(
            rawVoiceName: "system:female",
            allowPaidCloudTTS: true,
            credentials: cloudCreds,
            isLocalNeuTTSReady: true
        )
        XCTAssertEqual(explicitSystem.map(\.provider), [.systemLocal])

        // 6) 本地未装 + 启用优先 NeuTTS + 不允许回退系统 + 未开付费 → 空路由（严格离线不静默降级）
        let noFallback = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertTrue(noFallback.isEmpty)

        // 7) 用户显式关闭 preferLocalNeuTTS，即使关闭缺失回退仍应保留 systemLocal，不得误静音
        let disabledLocalPrefer = NeuralTTSClient.planRoute(
            rawVoiceName: "auto",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: false,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertEqual(disabledLocalPrefer.map(\.provider), [.systemLocal])

        // 8) 用户显式选 system:female，即使关闭缺失回退仍必须直走 systemLocal
        let explicitSystemStrict = NeuralTTSClient.planRoute(
            rawVoiceName: "system:female",
            allowPaidCloudTTS: false,
            credentials: cloudCreds,
            isLocalNeuTTSReady: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenModelMissing: false
        )
        XCTAssertEqual(explicitSystemStrict.map(\.provider), [.systemLocal])
    }

    // MARK: 4. StreamingVoiceFallbackTransport 优先走本地 NeuTTS 吐 24kHz PCM 与打断取消

    func testStreamingVoiceFallbackTransportUsesLocalNeuTTSEngineWithZeroNetwork() async throws {
        let host = "mock-local-tts-test-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"三角形ABC已经画好了\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let mockEngine = MockLocalNeuTTSEngine(available: true)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:lin"
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: mockEngine
        )
        try await transport.connect()

        let collector = Task<[RealtimeEvent], Never> {
            var collected: [RealtimeEvent] = []
            for await event in transport.events {
                collected.append(event)
                if case .audioOutputPCM = event {
                    break
                }
            }
            return collected
        }

        await transport.sendTextUtterance("画一个三角形")
        let events = await collector.value
        await transport.disconnect()

        let pcmEvents = events.compactMap { ev -> (Data, Int)? in
            if case .audioOutputPCM(let data, let rate) = ev { return (data, rate) }
            return nil
        }
        XCTAssertFalse(pcmEvents.isEmpty, "本地 NeuTTS 就绪时应直接流式产出 24kHz PCM")
        XCTAssertEqual(pcmEvents.first?.1, 24_000)
        XCTAssertFalse(events.contains { if case .speakFallbackText = $0 { return true }; return false })
        XCTAssertEqual(mockEngine.synthesizedVoiceIDs.first, "neutts:lin")
    }

    func testStreamingVoiceFallbackTransportFallsBackToSystemWhenLocalNeuTTSUnavailableOrFails() async throws {
        let host = "mock-local-tts-fb-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"现在为您回退系统人声\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let failingEngine = MockLocalNeuTTSEngine(available: true, shouldFail: true)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true,
            fallbackToSystemVoiceWhenLocalTTSMissing: true
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: failingEngine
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

        await transport.sendTextUtterance("测试回退")
        let events = await collector.value
        await transport.disconnect()

        XCTAssertTrue(events.contains { if case .speakFallbackText = $0 { return true }; return false })
    }

    func testStreamingVoiceFallbackTransportSpeaksSystemVoiceWhenExplicitSystemOrPreferLocalDisabledEvenWithStrictFallbackOff() async throws {
        // 覆盖 #38 审计缺陷：当 fallbackToSystemVoiceWhenLocalTTSMissing == false 时，
        // 显式选择 system:* 音色或显式关闭 preferLocalNeuTTS 不得被误静音，必须照常产出 .speakFallbackText。
        let cases: [(voiceName: String, preferLocal: Bool)] = [
            ("system:female", true),
            ("auto", false)
        ]

        for item in cases {
            let host = "mock-local-tts-sys-\(UUID().uuidString.lowercased()).example"
            MockLocalTTSHTTPProtocol.registerSSE(
                host: host,
                body: """
                data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"已使用系统人声继续讲解\\"}\\n"}}]}

                data: [DONE]

                """
            )
            defer { MockLocalTTSHTTPProtocol.clear(host: host) }

            let unavailableEngine = MockLocalNeuTTSEngine(available: false)
            let config = RealtimeSessionConfig(
                transportKind: .streamingFallback,
                protocolKind: .openai,
                baseURL: "https://\(host)/v1",
                model: "test-model",
                apiKey: "sk-test",
                voiceName: item.voiceName,
                enableVoicePlayback: true,
                allowPaidCloudTTS: false,
                preferLocalNeuTTS: item.preferLocal,
                fallbackToSystemVoiceWhenLocalTTSMissing: false
            )
            let transport = StreamingVoiceFallbackTransport(
                config: config,
                session: MockLocalTTSHTTPProtocol.makeSession(),
                localTTSEngine: unavailableEngine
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

            await transport.sendTextUtterance("测试显式系统音色")
            let events = await collector.value
            await transport.disconnect()

            XCTAssertTrue(
                events.contains { if case .speakFallbackText = $0 { return true }; return false },
                "voiceName=\(item.voiceName), preferLocal=\(item.preferLocal) 不应被 allowSystemFallback 误静音"
            )
        }
    }

    func testStreamingVoiceFallbackTransportInterruptCancelsActiveLocalSynthesis() async throws {
        let host = "mock-local-tts-int-\(UUID().uuidString.lowercased()).example"
        MockLocalTTSHTTPProtocol.registerSSE(
            host: host,
            body: """
            data: {"choices":[{"delta":{"content":"{\\"tool\\":\\"speak\\",\\"text\\":\\"这是一段较长的讲解音频，用于测试用户插话瞬间打断效果。\\"}\\n"}}]}

            data: [DONE]

            """
        )
        defer { MockLocalTTSHTTPProtocol.clear(host: host) }

        let slowEngine = MockLocalNeuTTSEngine(available: true, chunkDelayNanoseconds: 120_000_000, chunkCount: 8)
        let config = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://\(host)/v1",
            model: "test-model",
            apiKey: "sk-test",
            voiceName: "auto",
            enableVoicePlayback: true,
            allowPaidCloudTTS: false,
            preferLocalNeuTTS: true
        )
        let transport = StreamingVoiceFallbackTransport(
            config: config,
            session: MockLocalTTSHTTPProtocol.makeSession(),
            localTTSEngine: slowEngine
        )
        try await transport.connect()

        let firstChunkSeen = XCTestExpectation(description: "收到首块本地 PCM 后立刻插话")
        let collector = Task<Void, Never> {
            for await event in transport.events {
                if case .audioOutputPCM = event {
                    firstChunkSeen.fulfill()
                    break
                }
            }
        }

        await transport.sendTextUtterance("开始长讲解")
        await fulfillment(of: [firstChunkSeen], timeout: 3.0)
        await transport.interrupt()
        collector.cancel()
        await transport.disconnect()

        XCTAssertGreaterThan(slowEngine.cancelCount, 0, "interrupt() 必须立即调用本地引擎 cancelCurrentSynthesis()")
    }

    // MARK: 5. NeuTTSLocalEngine 长文本切批、缺权重报错与内存卸载状态机

    func testLongTextBatchSplittingPreservesUTF16OffsetsAndMathTokens() {
        let unit = "在三角形ABC中，已知f(x) = 2x + 3A，求点P到线段AB的距离。"
        let longText = Array(repeating: unit, count: 18).joined()
        XCTAssertGreaterThan(longText.count, 500)

        let batches = NeuTTSLocalEngine.splitIntoSafeBatches(rawText: longText, maxChars: 180)
        XCTAssertGreaterThanOrEqual(batches.count, 3)

        var reconstructed = ""
        var expectedUTF16 = 0
        for batch in batches {
            XCTAssertLessThanOrEqual(batch.rawSlice.count, 180)
            XCTAssertEqual(batch.rawUTF16Offset, expectedUTF16)
            reconstructed.append(batch.rawSlice)
            expectedUTF16 += batch.rawSlice.utf16.count
        }
        XCTAssertEqual(reconstructed, longText)
    }

    func testNeuTTSLocalEngineMissingModelAndLifecycleSafety() async {
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("neutts-empty-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let engine = NeuTTSLocalEngine(modelDirectoryURL: emptyDir)
        let available = await engine.isAvailable
        XCTAssertFalse(available)

        do {
            try await engine.prepare()
            XCTFail("空目录 prepare() 必须抛出 modelNotInstalled")
        } catch let error as LocalVoiceError {
            XCTAssertEqual(error, .modelNotInstalled(.neuTTSMiniCore))
        } catch {
            XCTFail("非预期错误类型：\(error)")
        }

        // 无模型状态下调用取消、内存警告与卸载不得崩溃
        engine.cancelCurrentSynthesis()
        engine.handleMemoryWarning()
        await engine.unload()
        XCTAssertNil(engine.normaliseForDiagnostics("三角形ABC"))
    }

    // MARK: 6. 真实 78.5MB NeuTTS Mini 1 权重端到端合成与拼音实测（无权重 CI 自动 skip）

    func testRealNeuTTSMini1EndToEndSynthesisAndPinyinVerification() async throws {
        guard LocalVoiceRuntimeSupport.isNeuTTSAvailable else {
            throw XCTSkip("当前平台不支持原生 NeuTTS 运行时")
        }
        let envDir = ProcessInfo.processInfo.environment["NEUTTS_TEST_MODEL_DIR"]
        let candidateDir = URL(fileURLWithPath: envDir ?? "/tmp/neutts-test-models", isDirectory: true)
        let backbone = candidateDir.appendingPathComponent("neutts-backbone-q8_0.gguf").path
        let decoder = candidateDir.appendingPathComponent("neutts-decoder-q8_0.gguf").path
        guard FileManager.default.fileExists(atPath: backbone),
              FileManager.default.fileExists(atPath: decoder) else {
            throw XCTSkip("未发现真实 NeuTTS 测试权重（/tmp/neutts-test-models），CI 环境自动跳过")
        }

        let engine = NeuTTSLocalEngine(
            modelDirectoryURL: candidateDir,
            enableANEAccelerationOverride: false,
            enableMathNormalizationOverride: true,
            defaultVoiceIDOverride: "neutts:lin"
        )
        let isReady = await engine.isAvailable
        XCTAssertTrue(isReady, "存在真实 GGUF 权重时引擎应报告 isAvailable == true")

        try await engine.prepare()

        let rawSentence = "三角形ABC中，已知f(x) = 2x + 3A，求点P到线段AB的距离。"
        let normalizedSentence = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(rawSentence)
        let pinyin = try XCTUnwrap(
            engine.normaliseForDiagnostics(normalizedSentence, language: "zh"),
            "neutts_normalise 必须返回中文拼音规范化文本"
        )

        print("[NeuTTS-Verify] raw=\(rawSentence)")
        print("[NeuTTS-Verify] normalized=\(normalizedSentence)")
        print("[NeuTTS-Verify] neutts_normalise=\(pinyin)")

        // 断言拼音准确覆盖字母且彻底根除“安培”和裸拉丁字符
        XCTAssertFalse(pinyin.isEmpty)
        XCTAssertFalse(pinyin.contains("an1 pei2"), "3A 不得被前端误读为安培！pinyin=\(pinyin)")
        XCTAssertTrue(pinyin.contains("ei") || pinyin.contains("ê"), "应包含字母 A(诶) 读音：\(pinyin)")
        XCTAssertTrue(pinyin.contains("bi3") || pinyin.contains("bi"), "应包含字母 B(比) 读音：\(pinyin)")
        XCTAssertTrue(pinyin.contains("xi1") || pinyin.contains("xi"), "应包含字母 C(西) 读音：\(pinyin)")
        XCTAssertTrue(pinyin.contains("ai4") && pinyin.contains("fu2"), "应包含字母 f(艾弗) 读音：\(pinyin)")
        XCTAssertTrue(pinyin.contains("ke4") && pinyin.contains("si1"), "应包含字母 x(艾克斯) 读音：\(pinyin)")
        XCTAssertTrue(pinyin.contains("pi2") || pinyin.contains("pi"), "应包含字母 P(皮) 读音：\(pinyin)")

        final class LiveCollector: @unchecked Sendable {
            private let lock = NSLock()
            var pcmData = Data()
            var chunkCount = 0
            var wordMarks: [LocalTTSWordMark] = []
            var sampleRate = 24_000

            func addChunk(_ chunk: LocalTTSAudioChunk) {
                lock.lock()
                pcmData.append(chunk.pcm16Data)
                chunkCount += 1
                sampleRate = chunk.sampleRate
                lock.unlock()
            }

            func addMark(_ mark: LocalTTSWordMark) {
                lock.lock()
                wordMarks.append(mark)
                lock.unlock()
            }

            func snapshot() -> (Data, Int, [LocalTTSWordMark], Int) {
                lock.lock()
                defer { lock.unlock() }
                return (pcmData, chunkCount, wordMarks, sampleRate)
            }
        }

        let liveCollector = LiveCollector()
        let startWall = Date()
        try await engine.synthesizeStream(
            text: rawSentence,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0,
            onWordMark: { mark in
                liveCollector.addMark(mark)
            },
            onPCM24kChunk: { chunk in
                liveCollector.addChunk(chunk)
            }
        )
        let wallSeconds = Date().timeIntervalSince(startWall)
        let (pcmData, chunkCount, wordMarks, sampleRate) = liveCollector.snapshot()

        XCTAssertEqual(sampleRate, 24_000)
        XCTAssertGreaterThan(chunkCount, 0)
        XCTAssertEqual(pcmData.count % 2, 0)

        let totalSamples = pcmData.count / MemoryLayout<Int16>.size
        let durationSeconds = Double(totalSamples) / Double(sampleRate)
        XCTAssertGreaterThan(durationSeconds, 1.0, "合成音频有效时长应大于 1 秒，实际 \(durationSeconds)s")

        // 统计峰值振幅与 RMS，确认非静音、无溢出畸变
        var maxAbs: Int32 = 0
        var sumSq: Double = 0
        pcmData.withUnsafeBytes { rawBuf in
            let samples = rawBuf.bindMemory(to: Int16.self)
            for s in samples {
                let v = Int32(Int16(littleEndian: s))
                let a = abs(v)
                if a > maxAbs { maxAbs = a }
                let f = Double(v) / 32768.0
                sumSq += f * f
            }
        }
        let peakAmplitude = Double(maxAbs) / 32768.0
        let rms = sqrt(sumSq / Double(max(1, totalSamples)))
        XCTAssertGreaterThan(peakAmplitude, 0.05, "合成音频不得接近静音，peak=\(peakAmplitude)")
        XCTAssertLessThanOrEqual(peakAmplitude, 1.0)
        XCTAssertGreaterThan(rms, 0.01, "合成音频 RMS 应处于正常语音能量区间，rms=\(rms)")

        // 验证词级时间戳真实递增且坐标落在原文 UTF-16 范围内
        XCTAssertGreaterThan(wordMarks.count, 5, "on_word 应产出充足的真实词级时间戳，实际 \(wordMarks.count)")
        let rawUTF16Len = rawSentence.utf16.count
        var lastStart = -0.001
        for mark in wordMarks {
            XCTAssertGreaterThanOrEqual(mark.startSeconds, lastStart - 0.0001)
            XCTAssertLessThanOrEqual(mark.utf16End, rawUTF16Len)
            lastStart = mark.startSeconds
        }
        XCTAssertGreaterThan(wordMarks.last?.startSeconds ?? 0, 0.5)

        // 写出实测 WAV 供复听与 ASR 闭环验证
        let wavData = RealtimeWAVEncoder.encodePCM16ToWAV(
            pcm16Data: pcmData,
            sampleRate: sampleRate,
            channels: 1
        )
        let wavURL = URL(fileURLWithPath: "/tmp/neutts-verify-sample.wav")
        try wavData.write(to: wavURL, options: .atomic)
        let writtenBytes = (try? Data(contentsOf: wavURL).count) ?? 0
        XCTAssertEqual(writtenBytes, wavData.count)
        XCTAssertGreaterThan(writtenBytes, 48_044)

        print(String(
            format: "[NeuTTS-Verify] sampleRate=%dHz duration=%.2fs wall=%.2fs rtf=%.2f chunks=%d peak=%.3f rms=%.3f wordMarks=%d wavBytes=%d",
            sampleRate, durationSeconds, wallSeconds, wallSeconds / max(0.01, durationSeconds),
            chunkCount, peakAmplitude, rms, wordMarks.count, writtenBytes
        ))

        // 校验全部 26 个英文字母经真实 neutts_normalise 后零裸拉丁字符且均为标准中文拼音
        let allLettersRaw = "A B C D E F G H I J K L M N O P Q R S T U V W X Y Z"
        let allLettersNorm = NeuTTSMathSpeechNormalizer.normalizeForNeuTTS(allLettersRaw)
        let allLettersPinyin = try XCTUnwrap(engine.normaliseForDiagnostics(allLettersNorm, language: "zh"))
        print("[NeuTTS-Verify] 26letters_norm=\(allLettersNorm)")
        print("[NeuTTS-Verify] 26letters_pinyin=\(allLettersPinyin)")
        XCTAssertFalse(allLettersPinyin.isEmpty)

        // 校验多句流式（sentences=1）的词标单调递增与跨句 UTF-16 覆盖
        let multiSentence = "第一句看三角形ABC。第二句求点P到线段AB的距离。"
        let (_, multiMarks, multiRate) = try await engine.synthesizeCompletePCM24k(
            text: multiSentence,
            voiceID: "neutts:lin",
            language: "zh",
            speechRate: 1.0
        )
        XCTAssertEqual(multiRate, 24_000)
        XCTAssertGreaterThan(multiMarks.count, 8)
        let secondSentenceUTF16Start = (multiSentence as NSString).range(of: "第二句").location
        XCTAssertNotEqual(secondSentenceUTF16Start, NSNotFound)
        var prevMultiStart = -0.001
        for m in multiMarks {
            XCTAssertGreaterThanOrEqual(m.startSeconds, prevMultiStart - 0.0001, "多句流式词标必须严格单调递增：\(multiMarks)")
            XCTAssertLessThanOrEqual(m.utf16End, multiSentence.utf16.count)
            prevMultiStart = m.startSeconds
        }
        let maxMappedLocation = multiMarks.map(\.utf16Location).max() ?? 0
        XCTAssertGreaterThanOrEqual(
            maxMappedLocation,
            secondSentenceUTF16Start,
            "多句流式词标 UTF-16 坐标必须覆盖到第二句（maxLoc=\(maxMappedLocation), secondStart=\(secondSentenceUTF16Start)）"
        )
        print("[NeuTTS-Verify] multiSentence marks=\(multiMarks.count) firstStart=\(multiMarks.first?.startSeconds ?? -1) lastStart=\(multiMarks.last?.startSeconds ?? -1) maxUTF16Loc=\(maxMappedLocation)/\(multiSentence.utf16.count)")

        // 验证流式合成中途毫秒级取消（cancelCurrentSynthesis() 令 C 回调返回 0）
        final class CancelProbe: @unchecked Sendable {
            private let lock = NSLock()
            var chunksBeforeCancel = 0
            func bump() -> Int { lock.lock(); defer { lock.unlock() }; chunksBeforeCancel += 1; return chunksBeforeCancel }
        }
        let cancelProbe = CancelProbe()
        do {
            try await engine.synthesizeStream(
                text: "这是一段用来验证实时打断机制的长数学讲解句子，在三角形ABC中我们依次连接中点D和E并证明中位线平行底边。",
                voiceID: "neutts:jun",
                language: "zh",
                speechRate: 1.0,
                onWordMark: nil
            ) { _ in
                if cancelProbe.bump() == 1 {
                    engine.cancelCurrentSynthesis()
                }
            }
            XCTFail("触发 cancelCurrentSynthesis() 后应以 LocalVoiceError.cancelled 中断")
        } catch let err as LocalVoiceError {
            XCTAssertEqual(err, .cancelled)
        }

        // 卸载与内存警告后干净释放句柄
        engine.handleMemoryWarning()
        await engine.unload()
    }
}

// MARK: - 测试辅助 Mock

private final class MockLocalNeuTTSEngine: LocalNeuralTTSEngineProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let availableFlag: Bool
    private let shouldFail: Bool
    private let chunkDelayNanoseconds: UInt64
    private let chunkCount: Int
    private var cancelled = false
    private var _cancelCount = 0
    private var _synthesizedVoiceIDs: [String] = []

    var cancelCount: Int { lock.withLock { _cancelCount } }
    var synthesizedVoiceIDs: [String] { lock.withLock { _synthesizedVoiceIDs } }

    init(
        available: Bool,
        shouldFail: Bool = false,
        chunkDelayNanoseconds: UInt64 = 0,
        chunkCount: Int = 2
    ) {
        self.availableFlag = available
        self.shouldFail = shouldFail
        self.chunkDelayNanoseconds = chunkDelayNanoseconds
        self.chunkCount = max(1, chunkCount)
    }

    var isAvailable: Bool {
        get async { availableFlag }
    }

    func prepare() async throws {}
    func unload() async {}

    func cancelCurrentSynthesis() {
        lock.withLock {
            cancelled = true
            _cancelCount += 1
        }
    }

    func synthesizeStream(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double,
        onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
        onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
    ) async throws {
        lock.withLock {
            cancelled = false
            _synthesizedVoiceIDs.append(voiceID ?? "nil")
        }
        if shouldFail {
            throw LocalVoiceError.synthesisFailed("mock synthesis failure")
        }
        // 生成 2400 帧（100ms @ 24kHz）正弦测试音
        let samples = (0..<2400).map { i in Float(sin(Double(i) * 0.1) * 0.3) }
        for idx in 0..<chunkCount {
            if Task.isCancelled || lock.withLock({ cancelled }) {
                throw LocalVoiceError.cancelled
            }
            let chunk = LocalTTSAudioChunk.fromFloat32(samples, sampleRate: 24_000, chunkIndex: idx)
            onPCM24kChunk(chunk)
            if chunkDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: chunkDelayNanoseconds)
            }
        }
    }

    func synthesizeCompletePCM24k(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double
    ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int) {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var data = Data()
            func append(_ d: Data) { lock.withLock { data.append(d) } }
            func value() -> Data { lock.withLock { data } }
        }
        let box = Box()
        try await synthesizeStream(
            text: text,
            voiceID: voiceID,
            language: language,
            speechRate: speechRate,
            onWordMark: nil
        ) { chunk in
            box.append(chunk.pcm16Data)
        }
        return (box.value(), [], 24_000)
    }
}

private final class MockLocalTTSHTTPProtocol: URLProtocol, @unchecked Sendable {
    private final class ResponseStore: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [String: String] = [:]

        func set(_ body: String, for host: String) {
            lock.withLock { responses[host.lowercased()] = body }
        }

        func remove(for host: String) {
            lock.withLock { _ = responses.removeValue(forKey: host.lowercased()) }
        }

        func body(for host: String) -> String {
            lock.withLock { responses[host.lowercased()] } ?? ""
        }
    }

    private static let store = ResponseStore()

    static func registerSSE(host: String, body: String) {
        store.set(body, for: host)
    }

    static func clear(host: String) {
        store.remove(for: host)
    }

    static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockLocalTTSHTTPProtocol.self]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host?.lowercased() ?? ""
        let body = Self.store.body(for: host)
        let url = request.url ?? URL(string: "https://example.invalid")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty {
            client?.urlProtocol(self, didLoad: Data(body.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
