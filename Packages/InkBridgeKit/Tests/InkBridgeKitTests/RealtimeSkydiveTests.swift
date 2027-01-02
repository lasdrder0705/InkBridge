import AVFoundation
import CoreGraphics
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import XCTest
@testable import InkBridgeKit

@MainActor
final class RealtimeSkydiveTests: XCTestCase {

    // MARK: 1. UnifiedAIServiceStore 第 4 槽位向下兼容与自动路由测试

    func testLegacyThreeSlotSnapshotDecodesCleanlyWithDefaultRealtimeVoiceSlot() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RealtimeSlotCompat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let googleID = UUID()
        let deepseekID = UUID()
        // 严格模拟旧版磁盘 JSON（bindings 中无 realtimeVoice 字段）
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "profiles": [
            {
              "id": "\(deepseekID.uuidString)",
              "name": "DeepSeek",
              "provider": "deepseek",
              "baseURL": "https://api.deepseek.com",
              "auth": "auto",
              "root": false,
              "defaultModel": "deepseek-chat",
              "cachedModels": ["deepseek-chat"],
              "isEnabled": true,
              "createdAt": 0,
              "updatedAt": 0
            },
            {
              "id": "\(googleID.uuidString)",
              "name": "Gemini 原生",
              "provider": "google",
              "baseURL": "https://generativelanguage.googleapis.com/v1beta",
              "auth": "auto",
              "root": false,
              "defaultModel": "gemini-2.5-flash",
              "cachedModels": ["gemini-2.5-flash"],
              "isEnabled": true,
              "createdAt": 0,
              "updatedAt": 0
            }
          ],
          "bindings": {
            "recognition": {
              "profileID": "\(deepseekID.uuidString)",
              "triggerMode": "autoAfterPause",
              "autoTriggerDelaySeconds": 1.2,
              "defaultTaskMode": "concise",
              "systemPrompt": "",
              "timeoutSeconds": 30,
              "isEnabled": true
            },
            "authoring": {
              "profileID": "\(deepseekID.uuidString)"
            },
            "critic": {}
          },
          "migration": {
            "schemaVersion": 1,
            "bucketAMigrated": true,
            "bucketBMigrated": true,
            "migratedLegacyRecognitionIDs": []
          }
        }
        """
        let storageURL = dir.appendingPathComponent("UnifiedAIProfiles.v1.json")
        try Data(legacyJSON.utf8).write(to: storageURL)

        let keychain = InMemoryAIKeychainStore()
        try keychain.saveAPIKey("sk-deepseek", for: "profile.\(deepseekID.uuidString.lowercased())")
        try keychain.saveAPIKey("AIza-gemini-live", for: "profile.\(googleID.uuidString.lowercased())")

        let store = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertFalse(store.hasCorruptDiskSnapshot)
        XCTAssertEqual(store.profiles.count, 2)
        XCTAssertTrue(store.bindings.realtimeVoice.isFollowingAuto)
        // 旧版 JSON 无 showSubtitles 字段时默认开启字幕
        XCTAssertTrue(store.bindings.realtimeVoice.showSubtitles)

        // 尊重用户配置：当前识别方案 DeepSeek 已就绪，默认不强制覆写模型，直接 0 延迟走流式通道
        XCTAssertEqual(store.resolvedRealtimeVoiceProfile()?.id, deepseekID)
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(), .streamingFallback)
        XCTAssertEqual(store.resolvedRealtimeVoiceModel(), "deepseek-chat")

        // 切换到 Google 但保持用户常规模型 gemini-2.5-flash 时，不强行硬编码覆盖模型，0 延迟走流式通道
        let selectedGoogle = try store.selectUnifiedProfile(role: "realtime-voice", profileID: googleID.uuidString, model: nil)
        XCTAssertEqual(selectedGoogle["model"] as? String, "gemini-2.5-flash")
        XCTAssertEqual(selectedGoogle["transport"] as? String, AIRealtimeVoiceTransportKind.streamingFallback.rawValue)
        XCTAssertEqual(store.resolvedRealtimeVoiceProfile()?.id, googleID)
        XCTAssertEqual(store.resolvedRealtimeVoiceModel(), "gemini-2.5-flash")
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(), .streamingFallback)

        // 仅当用户主动选用原生实时模型时，.auto 自动命中 Gemini Live
        let selectedLive = try store.selectUnifiedProfile(
            role: "realtime-voice",
            profileID: googleID.uuidString,
            model: "gemini-2.5-flash-native-audio-preview-12-2025"
        )
        XCTAssertEqual(selectedLive["transport"] as? String, AIRealtimeVoiceTransportKind.geminiLive.rawValue)
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(), .geminiLive)
        XCTAssertEqual(store.resolvedStreamingFallbackModel(), "gemini-2.5-flash")

        // 字幕开关支持随时切换并持久化
        store.updateRealtimeVoiceBinding { $0.showSubtitles = false }
        let reloaded = UnifiedAIServiceStore(storageURL: storageURL, unifiedKeychain: keychain)
        XCTAssertFalse(reloaded.bindings.realtimeVoice.showSubtitles)

        // 删除已绑定给 realtimeVoice 的方案后应自动回退且不崩溃
        try store.deleteProfile(id: googleID)
        XCTAssertNil(store.bindings.realtimeVoice.profileID)
        XCTAssertEqual(store.resolvedRealtimeVoiceProfile()?.id, deepseekID)
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(), .streamingFallback)
    }

    func testUserRealDeviceProfilesGoogleHeliumAndKimiK32AutoResolveWithoutHardcodedOverride() throws {
        let keychain = InMemoryAIKeychainStore()
        let googleHelium = AIServiceProfile(
            name: "Google Gemini",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-4-helium",
            cachedModels: ["gemini-4-helium", "gemini-2.5-flash"]
        )
        let kimiCoding = AIServiceProfile(
            name: "Kimi Code",
            provider: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            defaultModel: "k3.2-flash",
            cachedModels: ["k3.2-flash"]
        )
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keychain)
        try store.upsertProfile(googleHelium, apiKey: "AIza-user-key")
        try store.upsertProfile(kimiCoding, apiKey: "sk-kimi-key")

        // 1) Google gemini-4-helium：绝不硬编码覆盖为 native-audio，直接 0 延迟走 Google SSE 流式接口
        let googleCfg = try RealtimeTransportFactory.resolveConfig(from: store, includeCoursewareTools: false)
        XCTAssertEqual(googleCfg.model, "gemini-4-helium")
        XCTAssertEqual(googleCfg.transportKind, .streamingFallback)
        let googleReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: googleCfg,
            utterance: "写个 1+2=3",
            visualFrame: nil,
            history: []
        )
        XCTAssertEqual(
            googleReq.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-helium:streamGenerateContent?alt=sse"
        )

        // 2) Kimi api.kimi.com/coding/v1 k3.2-flash：直接走 OpenAI 兼容 /chat/completions 流式直出
        _ = try store.selectUnifiedProfile(role: "realtime-voice", profileID: kimiCoding.id.uuidString, model: nil)
        let kimiCfg = try RealtimeTransportFactory.resolveConfig(from: store, includeCoursewareTools: true)
        XCTAssertEqual(kimiCfg.model, "k3.2-flash")
        XCTAssertEqual(kimiCfg.transportKind, .streamingFallback)
        let kimiReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: kimiCfg,
            utterance: "把这页字体调大",
            visualFrame: nil,
            history: []
        )
        XCTAssertEqual(kimiReq.url?.absoluteString, "https://api.kimi.com/coding/v1/chat/completions")
        XCTAssertEqual(kimiReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-kimi-key")

        // 3) 若用户显式选择 Gemini Live 原生模型但需要自动降级，fallbackConfig 自动回到用户的 gemini-4-helium
        _ = try store.selectUnifiedProfile(
            role: "realtime-voice",
            profileID: googleHelium.id.uuidString,
            model: "gemini-2.5-flash-native-audio-preview-12-2025"
        )
        let liveCfg = try RealtimeTransportFactory.resolveConfig(from: store, includeCoursewareTools: false)
        XCTAssertEqual(liveCfg.transportKind, .geminiLive)
        let fallbackCfg = RealtimeTransportFactory.makeStreamingFallbackConfig(from: liveCfg)
        XCTAssertEqual(fallbackCfg.transportKind, .streamingFallback)
        XCTAssertEqual(fallbackCfg.model, "gemini-4-helium")
    }

    func testThirdPartyOpenAIRelayDefaultsToStreamingFallbackUnlessExplicitlyForced() throws {
        let keychain = InMemoryAIKeychainStore()
        let relay = AIServiceProfile(
            name: "硅基流动中转",
            provider: .openai,
            baseURL: "https://api.siliconflow.cn/v1",
            defaultModel: "Qwen/Qwen2.5-VL-72B-Instruct"
        )
        let store = UnifiedAIServiceStore(storageURL: nil, unifiedKeychain: keychain)
        try store.upsertProfile(relay, apiKey: "sk-relay")
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(for: relay), .streamingFallback)

        store.updateRealtimeVoiceBinding { $0.preferredTransport = .openAIRealtime }
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(for: relay), .openAIRealtime)

        let officialRegular = AIServiceProfile(
            name: "OpenAI 官方常规模型",
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o"
        )
        let officialRealtime = AIServiceProfile(
            name: "OpenAI 官方实时模型",
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-realtime"
        )
        store.updateRealtimeVoiceBinding { $0.preferredTransport = .auto }
        // 常规模型 gpt-4o 即使在官方域名也 0 延迟走流式兜底；仅实时模型 gpt-realtime 走原生 Realtime
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(for: officialRegular), .streamingFallback)
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(for: officialRealtime), .openAIRealtime)

        // 第三方 Google 中转即使填了 native-audio 模型，.auto 下也绝不误连原生 Google WS
        let googleProxy = AIServiceProfile(
            name: "Gemini 第三方中转",
            provider: .google,
            baseURL: "https://proxy.example.com/v1beta",
            defaultModel: "gemini-2.5-flash-native-audio-preview-12-2025"
        )
        XCTAssertEqual(store.resolvedRealtimeVoiceTransport(for: googleProxy), .streamingFallback)
    }

    // MARK: 2. Gemini Live & OpenAI Realtime & Streaming Fallback 协议编解码测试

    func testGeminiLiveProtocolBuildersAndServerParsing() throws {
        let config = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash-native-audio-preview-12-2025",
            apiKey: "AIza-test-key",
            includeCoursewareTools: true
        )
        let wsURL = try GeminiLiveTransport.buildWebSocketURL(baseURL: config.baseURL, apiKey: config.apiKey)
        XCTAssertEqual(wsURL.scheme, "wss")
        XCTAssertTrue(wsURL.absoluteString.contains("GenerativeService.BidiGenerateContent"))
        XCTAssertTrue(wsURL.absoluteString.contains("key=AIza-test-key"))

        let setupJSON = try GeminiLiveTransport.buildSetupPayload(config: config)
        XCTAssertTrue(setupJSON.contains("write_ink"))
        XCTAssertTrue(setupJSON.contains("draw_shape"))
        XCTAssertTrue(setupJSON.contains("courseware_live_action"))

        // 模拟服务端同时下发 PCM24k 语音块 + toolCall(write_ink)
        let pcmSample = Data([0x01, 0x02, 0x03, 0x04])
        let serverMessage = """
        {
          "serverContent": {
            "interrupted": false,
            "modelTurn": {
              "parts": [
                {
                  "inlineData": {
                    "mimeType": "audio/pcm;rate=24000",
                    "data": "\(pcmSample.base64EncodedString())"
                  }
                }
              ]
            },
            "outputTranscription": { "text": "好，帮你写上 1+2=3。" }
          },
          "toolCall": {
            "functionCalls": [
              {
                "id": "call_1",
                "name": "write_ink",
                "args": {
                  "text": "1 + 2 = 3",
                  "anchor": { "x": 520, "y": 380 },
                  "anchor_mode": "laser_right",
                  "color": "#1E4FB8"
                }
              }
            ]
          }
        }
        """
        let events = GeminiLiveTransport.parseServerMessage(serverMessage)
        XCTAssertTrue(events.contains(.audioOutputPCM(pcmSample, sampleRate: 24_000)))
        XCTAssertTrue(events.contains(.assistantTranscript(text: "好，帮你写上 1+2=3。", isFinal: false)))
        let committed = events.compactMap { event -> RealtimeCanvasAction? in
            if case .actionCommitted(_, let action) = event { return action }
            return nil
        }
        XCTAssertEqual(committed.count, 1)
        if case .writeInk(let cmd) = committed.first {
            XCTAssertEqual(cmd.text, "1 + 2 = 3")
            XCTAssertEqual(cmd.anchorMode, .laserRight)
            XCTAssertEqual(cmd.anchor?.x ?? -1, 0.52, accuracy: 0.001)
        } else {
            XCTFail("期望解析为 writeInk")
        }
    }

    func testOpenAIRealtimeProtocolBuildersAndStreamingToolCall() throws {
        let config = RealtimeSessionConfig(
            transportKind: .openAIRealtime,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-realtime",
            apiKey: "sk-test",
            includeCoursewareTools: false
        )
        let wsURL = try OpenAIRealtimeTransport.buildWebSocketURL(baseURL: config.baseURL, model: config.model)
        XCTAssertEqual(wsURL.absoluteString, "wss://api.openai.com/v1/realtime?model=gpt-realtime")

        let setupJSON = try OpenAIRealtimeTransport.buildSessionUpdatePayload(config: config)
        XCTAssertTrue(setupJSON.contains("server_vad"))
        XCTAssertTrue(setupJSON.contains("draw_axes_plot"))
        XCTAssertFalse(setupJSON.contains("courseware_live_action"))

        var names: [String: String] = [:]
        var buffers: [String: String] = [:]

        _ = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"fc_9","name":"draw_shape"}}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        let previewEvents = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"response.function_call_arguments.delta","call_id":"fc_9","delta":"{\"kind\":\"circle\""}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertEqual(previewEvents.count, 1)

        let doneEvents = OpenAIRealtimeTransport.parseServerEvent(
            ##"{"type":"response.function_call_arguments.done","call_id":"fc_9","name":"draw_shape","arguments":"{\"kind\":\"circle\",\"center\":{\"x\":500,\"y\":500},\"radius\":120,\"color\":\"#E0453A\"}"}"##,
            partialNames: &names,
            partialBuffers: &buffers
        )
        if case .actionCommitted(let callID, .drawShape(let shape))? = doneEvents.first {
            XCTAssertEqual(callID, "fc_9")
            XCTAssertEqual(shape.kind, .circle)
            XCTAssertEqual(shape.radius ?? -1, 0.12, accuracy: 0.001)
        } else {
            XCTFail("期望 OpenAI Realtime 输出 drawShape 工具提交")
        }

        // 延迟打断策略：声学 speech_started 不直接触发 .interrupted，仅显式 response.cancelled 触发
        let barge = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"input_audio_buffer.speech_started"}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertFalse(barge.contains(.interrupted))
        let cancelled = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"response.cancelled"}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(cancelled.contains(.interrupted))
    }

    func testStreamingFallbackNDJSONIncrementalParserAndSSEExtraction() throws {
        var parser = RealtimeNDJSONActionParser()
        // 故意在 JSON 中间分片切开模拟真实 SSE token 流
        let c1 = #"{"speak":"马上写。"}"# + "\n" + #"{"tool":"write_ink","text":"\\frac{1}{2} + x^2"#
        let c2 = #"","anchor":{"x":400,"y":300}}"# + "\n" + #"{"tool":"draw_shape","kind":"arrow","points":[{"x":100,"y":200},{"x":300,"y":200}]}"#

        let items1 = parser.feed(c1)
        XCTAssertEqual(items1.count, 1)
        XCTAssertEqual(items1.first?.spokenText, "马上写。")

        let items2 = parser.feed(c2)
        XCTAssertEqual(items2.count, 2)
        XCTAssertEqual(items2[0].action?.toolName, "write_ink")
        XCTAssertEqual(items2[1].action?.toolName, "draw_shape")

        // 验证三协议 SSE 文本提取
        XCTAssertEqual(
            StreamingVoiceFallbackTransport.extractTextDelta(
                fromSSEData: #"{"choices":[{"delta":{"content":"hello"}}]}"#,
                protocolKind: .deepseek
            ),
            "hello"
        )
        XCTAssertEqual(
            StreamingVoiceFallbackTransport.extractTextDelta(
                fromSSEData: #"{"type":"content_block_delta","delta":{"text":"world"}}"#,
                protocolKind: .anthropic
            ),
            "world"
        )
        XCTAssertEqual(
            StreamingVoiceFallbackTransport.extractTextDelta(
                fromSSEData: #"{"candidates":[{"content":{"parts":[{"text":"gem"}]}}]}"#,
                protocolKind: .google
            ),
            "gem"
        )

        // 验证请求构造对 DeepSeek/Anthropic 有效
        let deepseekCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .deepseek,
            baseURL: "https://api.deepseek.com",
            model: "deepseek-chat",
            apiKey: "sk-ds"
        )
        let req = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: deepseekCfg,
            utterance: "在旁边写 1+2=3",
            visualFrame: nil,
            history: []
        )
        XCTAssertEqual(req.url?.absoluteString, "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-ds")
    }

    // MARK: 3. StrokeSynthesizer 数学标准排版、SnappedShape 几何与函数曲线验证

    func testMathInkParserConvertsRawASCIIToStackedFractionScriptsAndSymbols() {
        let nodes = MathInkParser.parse("1/2 + x^2 <= \\sqrt{a_1 + b}")
        var hasFraction = false
        var hasSuperscript = false
        var hasSqrt = false
        var hasLeq = false

        func inspect(_ list: [MathInkNode]) {
            for node in list {
                switch node {
                case .fraction(let num, let den):
                    hasFraction = !num.isEmpty && !den.isEmpty
                    inspect(num); inspect(den)
                case .script(_, let sup, let sub):
                    if sup != nil { hasSuperscript = true }
                    if let sup { inspect(sup) }
                    if let sub { inspect(sub) }
                case .sqrt(let inner):
                    hasSqrt = true
                    inspect(inner)
                case .nthRoot(let idx, let rad):
                    hasSqrt = true
                    inspect(idx); inspect(rad)
                case .glyph(let c):
                    if c == "≤" { hasLeq = true }
                case .group(let inner):
                    inspect(inner)
                case .matrix(let rows, _, _, _):
                    for row in rows {
                        for cell in row { inspect(cell) }
                    }
                case .boxed(let inner):
                    inspect(inner)
                case .accent(_, let body):
                    inspect(body)
                }
            }
        }
        inspect(nodes)

        XCTAssertTrue(hasFraction, "1/2 必须转为上下分式")
        XCTAssertTrue(hasSuperscript, "x^2 必须转为上标")
        XCTAssertTrue(hasSqrt, "\\sqrt{...} 必须转为根号排版节点")
        XCTAssertTrue(hasLeq, "<= 必须转为标准 ≤ 符号")
    }

    func testStrokeSynthesizerWriteInkProducesNaturalEditableStrokesWithLaserAnchor() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let laserBox = CGRect(x: 120, y: 200, width: 180, height: 90)
        let writeZone = CGRect(x: 330, y: 200, width: 320, height: 140)
        let context = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: laserBox,
            suggestedWriteZoneInViewport: writeZone,
            defaultColorHex: "#1E4FB8"
        )

        let strokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(
                text: "1 + 2 = 3\n\\frac{3}{4}x^2",
                anchorMode: .laserRight,
                fontSizePt: 28
            )),
            context: context
        )
        XCTAssertGreaterThanOrEqual(strokes.count, 8)
        let unionBox = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        // 应落在激光圈右侧空白区内
        XCTAssertGreaterThanOrEqual(unionBox.minX, writeZone.minX - 2)
        XCTAssertLessThanOrEqual(unionBox.maxX, viewport.maxX)
        XCTAssertTrue(strokes.allSatisfy { !$0.points.isEmpty && $0.colorHex == "#1E4FB8" })
    }

    func testStrokeSynthesizerProducesSnappedShapeCompatibleRectangleAndCircle() {
        let viewport = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let context = StrokeSynthesisAnchorContext(viewportBounds: viewport)

        // 矩形：首尾与每个拐角必须是 3 个重合点（兼容 OwlLuna ShapeGeometry.straight）
        let rectStrokes = StrokeSynthesizer.synthesize(
            action: .drawShape(DrawShapeCommand(
                kind: .rect,
                points: [RealtimeNormPoint(x: 200, y: 200), RealtimeNormPoint(x: 500, y: 400)]
            )),
            context: context
        )
        XCTAssertEqual(rectStrokes.count, 1)
        let rectPts = rectStrokes[0].points.map(\.location)
        XCTAssertTrue(rectStrokes[0].isSnappedShape)
        XCTAssertGreaterThanOrEqual(rectPts.count, 16)
        // 前 3 点重合
        XCTAssertLessThan(hypot(rectPts[0].x - rectPts[1].x, rectPts[0].y - rectPts[1].y), 0.01)
        XCTAssertLessThan(hypot(rectPts[1].x - rectPts[2].x, rectPts[1].y - rectPts[2].y), 0.01)
        // 末 3 点重合且闭合回到起点
        let last = rectPts.count - 1
        XCTAssertLessThan(hypot(rectPts[last].x - rectPts[0].x, rectPts[last].y - rectPts[0].y), 0.01)

        // 圆：>= 31 点且末尾 3 点与前 3 点重合（兼容 OwlLuna ShapeGeometry.ellipse）
        let circleStrokes = StrokeSynthesizer.synthesize(
            action: .drawShape(DrawShapeCommand(
                kind: .circle,
                center: RealtimeNormPoint(x: 500, y: 500),
                radius: 0.1
            )),
            context: context
        )
        XCTAssertEqual(circleStrokes.count, 1)
        let circlePts = circleStrokes[0].points.map(\.location)
        XCTAssertTrue(circleStrokes[0].isSnappedShape)
        let n = circlePts.count - 3
        XCTAssertGreaterThanOrEqual(n, 32)
        for i in 0..<3 {
            XCTAssertLessThan(hypot(circlePts[n + i].x - circlePts[i].x, circlePts[n + i].y - circlePts[i].y), 0.01)
        }
    }

    func testStrokeSynthesizerAxesPlotAndCurveEvaluator() {
        XCTAssertEqual(MathCurveEvaluator.evaluate("y = 2x^2 - 3x + 1", x: 2) ?? -999, 3.0, accuracy: 1e-6)
        XCTAssertEqual(MathCurveEvaluator.evaluate("sin(pi/2)", x: 0) ?? -999, 1.0, accuracy: 1e-6)
        XCTAssertNil(MathCurveEvaluator.evaluate("1/x", x: 0))

        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let context = StrokeSynthesisAnchorContext(viewportBounds: viewport)
        let strokes = StrokeSynthesizer.synthesize(
            action: .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 500, y: 200, width: 420, height: 380),
                xMin: -4,
                xMax: 4,
                yMin: -4,
                yMax: 6,
                curves: [PlotCurveSpec(expr: "x^2", colorHex: "#1E78FF")],
                keyPoints: [PlotKeyPointSpec(x: 0, y: 0, label: "(0,0)")]
            )),
            context: context
        )
        // 包含双坐标轴、刻度线、轴标签、抛物线曲线和顶点标注
        XCTAssertGreaterThanOrEqual(strokes.count, 10)
    }

    func testStrokeSynthesizerCoreTextFallbackRendersCJKCharacters() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let context = StrokeSynthesisAnchorContext(viewportBounds: viewport)
        let strokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "解：x = 3", fontSizePt: 30)),
            context: context
        )
        XCTAssertGreaterThanOrEqual(strokes.count, 4, "中英数混合文本应全部合成原生笔迹")
    }

    // MARK: 4. Gemini Live 握手等待 setupComplete、握手前发送闸门与超时降级测试

    func testGeminiLiveWaitsForSetupCompleteAndGatesPreHandshakeRealtimeInput() async throws {
        let mockSocket = MockRealtimeWebSocketClient()
        let config = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash-native-audio-preview-12-2025",
            fallbackModel: "gemini-4-helium",
            apiKey: "AIza-test",
            handshakeTimeoutSeconds: 2.0
        )
        let transport = GeminiLiveTransport(config: config) { _ in mockSocket }

        let connectTask = Task {
            try await transport.connect()
        }

        // 等待 setup JSON 发出，但此时服务端尚未回 setupComplete
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(mockSocket.sentStrings.count, 1)
        XCTAssertTrue(mockSocket.sentStrings[0].contains(#""setup""#))

        // 握手完成前强行调用 sendAudioPCM 与 sendVisualFrame：绝不允许提前发 realtimeInput！
        await transport.sendAudioPCM(Data(repeating: 0x11, count: 64), sampleRate: 16_000)
        await transport.sendVisualFrame(RealtimeVisualFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            viewportSize: CGSize(width: 800, height: 600)
        ))
        XCTAssertEqual(mockSocket.sentStrings.count, 1, "setupComplete 到达前严禁发送任何 realtimeInput")

        // 服务端下发 setupComplete：connect() 返回且暂存的视觉帧立刻冲刷发出
        mockSocket.pushIncoming(.string(#"{"setupComplete":{}}"#))
        try await connectTask.value

        XCTAssertGreaterThanOrEqual(mockSocket.sentStrings.count, 2, "setupComplete 后应自动冲刷暂存视觉帧")
        XCTAssertTrue(mockSocket.sentStrings[1].contains(#""realtimeInput""#))

        // 握手完成后音频流即可正常发送
        await transport.sendAudioPCM(Data(repeating: 0x22, count: 64), sampleRate: 16_000)
        XCTAssertEqual(mockSocket.sentStrings.count, 3)

        await transport.disconnect()
    }

    func testGeminiLiveHandshakeTimeoutThrowsAndTriggersFallbackConfig() async {
        let mockSocket = MockRealtimeWebSocketClient()
        let config = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash-native-audio-preview-12-2025",
            fallbackModel: "gemini-4-helium",
            apiKey: "AIza-test",
            handshakeTimeoutSeconds: 0.12
        )
        let transport = GeminiLiveTransport(config: config) { _ in mockSocket }

        do {
            try await transport.connect()
            XCTFail("未收到 setupComplete 时应在超时后抛错")
        } catch let err as RealtimeTransportHandshakeError {
            if case .timeout(let provider, _) = err {
                XCTAssertEqual(provider, "Gemini Live")
            } else {
                XCTFail("期望 timeout 错误，实际为 \(err)")
            }
        } catch {
            XCTFail("期望 RealtimeTransportHandshakeError，实际为 \(error)")
        }
        XCTAssertTrue(mockSocket.wasCancelled, "超时后应立刻取消死链 WebSocket")

        let fallbackConfig = RealtimeTransportFactory.makeStreamingFallbackConfig(from: config)
        XCTAssertEqual(fallbackConfig.transportKind, .streamingFallback)
        XCTAssertEqual(fallbackConfig.model, "gemini-4-helium")
    }

    func testGeminiLiveHandshakeCloseCode1008ThrowsClosedBeforeReady() async {
        let mockSocket = MockRealtimeWebSocketClient()
        let config = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash-native-audio-preview-12-2025",
            fallbackModel: "gemini-2.5-flash",
            apiKey: "AIza-test",
            handshakeTimeoutSeconds: 2.0
        )
        let transport = GeminiLiveTransport(config: config) { _ in mockSocket }

        let task = Task { try await transport.connect() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        mockSocket.failReceive(
            closeCode: .policyViolation,
            reason: "models/gemini-2.5-flash-native-audio-preview-12-2025 is not found",
            error: URLError(.networkConnectionLost)
        )

        do {
            try await task.value
            XCTFail("握手前服务端 1008 关闭应抛错")
        } catch let err as RealtimeTransportHandshakeError {
            if case .closedBeforeReady(_, let code, let reason) = err {
                XCTAssertEqual(code, 1008)
                XCTAssertTrue(reason?.contains("not found") == true)
            } else {
                XCTFail("期望 closedBeforeReady，实际为 \(err)")
            }
        } catch {
            XCTFail("期望 RealtimeTransportHandshakeError，实际为 \(error)")
        }
    }

    // MARK: 5. 括号深度流式 JSON 解析器（围栏、多行、数组、嵌套包装、前置孤立引号、容错）与兜底测试

    func testBraceDepthParserHandlesMarkdownFenceMultilineArrayAndStrayQuotes() {
        var parser = RealtimeNDJSONActionParser()

        // 前置解释文字故意包含奇数个孤立双引号 `"` + Markdown ```json 围栏 + JSON 数组 + 多行格式化 + 尾逗号
        let chunk1 = """
        好的，我来写个 "3" 厘米标注，顺便画箭头：
        ```json
        [
          {
            "speak": "已经帮你写好 1+2=3 啦。"
          },
          {
            "tool": "write_ink",
            "text": "1 + 2 = 3",
            "anchor": {
              "x": 520,
              "y": 360,
            },
            "anchor_mode": "laser_right",
          },
        """
        let chunk2 = """
          {
            "actions": [
              {
                "name": "draw_shape",
                "arguments": "{\\"kind\\":\\"arrow\\",\\"points\\":[{\\"x\\":100,\\"y\\":200},{\\"x\\":300,\\"y\\":200}]}"
              }
            ]
          }
        ]
        ```
        """

        let items1 = parser.feed(chunk1)
        XCTAssertEqual(items1.count, 2, "流式到达两个完整闭合对象应零等待立刻产出")
        XCTAssertEqual(items1[0].spokenText, "已经帮你写好 1+2=3 啦。")
        XCTAssertEqual(items1[1].action?.toolName, "write_ink")

        let items2 = parser.feed(chunk2)
        XCTAssertEqual(items2.count, 1)
        XCTAssertEqual(items2[0].action?.toolName, "draw_shape")
    }

    func testFallbackActionSynthesizerHandlesSceneBAndSceneAAndHTTPErrorDetails() {
        // 场景 B：模型忘了包 write_ink JSON 只回纯文本算式 -> 自动兜底落笔
        let sceneB = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "在旁边写个 1+2=3",
            assistantText: "好的：\n1 + 2 = 3",
            includeCoursewareTools: false
        )
        if case .writeInk(let cmd)? = sceneB.action {
            XCTAssertEqual(cmd.text, "1 + 2 = 3")
        } else {
            XCTFail("场景 B 应自动补发 write_ink 兜底动作")
        }

        // 场景 A（空闲）：用户要求修改配色但模型未输出 courseware_live_action -> 自动补发 edit_current_slide
        let sceneAIdle = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把这一页标题字体调大并换深蓝配色",
            assistantText: "好的，这就为你调整配色和字号。",
            includeCoursewareTools: true,
            isHarnessBusy: false,
            currentPage: 2
        )
        if case .coursewareLiveAction(let cmd)? = sceneAIdle.action {
            XCTAssertEqual(cmd.op, .editCurrentSlide)
            XCTAssertEqual(cmd.page, 2)
        } else {
            XCTFail("场景 A 空闲时应补发 edit_current_slide")
        }

        // 场景 A（运行中）：自动切换为 steer_running
        let sceneABusy = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "增加一个可交互滑块动画",
            assistantText: "明白，正在加入滑块动画。",
            includeCoursewareTools: true,
            isHarnessBusy: true,
            currentPage: 2
        )
        if case .coursewareLiveAction(let cmd)? = sceneABusy.action {
            XCTAssertEqual(cmd.op, .steerRunning)
        } else {
            XCTFail("场景 A 忙碌时应补发 steer_running")
        }

        // HTTP 错误详情透出
        let errText = StreamingVoiceFallbackTransport.formatHTTPError(
            statusCode: 404,
            model: "gemini-4-helium",
            rawBody: #"{"error":{"message":"Model models/gemini-4-helium is not found for API version v1beta"}}"#
        )
        XCTAssertTrue(errText.contains("404"))
        XCTAssertTrue(errText.contains("gemini-4-helium"))
        XCTAssertTrue(errText.contains("not found"))
    }

    // MARK: 6. 音频格式标准化转换（48kHz 立体声 -> 16kHz 单声道 Float32）与端侧识别防重复提交/熔断测试

    func testRealtimeAudioFormatConverterConverts48kStereoVPIOTo16kMonoFloat32AndPCM16() throws {
        let hwFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let converter = try XCTUnwrap(RealtimeAudioFormatConverter(sourceFormat: hwFormat, pcm16SampleRate: 16_000))

        let inputFrames: AVAudioFrameCount = 960 // 20ms @ 48kHz
        let inputBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: hwFormat, frameCapacity: inputFrames))
        inputBuffer.frameLength = inputFrames
        let ch0 = try XCTUnwrap(inputBuffer.floatChannelData?[0])
        let ch1 = try XCTUnwrap(inputBuffer.floatChannelData?[1])
        for i in 0..<Int(inputFrames) {
            let s = sinf(2.0 * .pi * 440.0 * Float(i) / 48_000.0) * 0.5
            ch0[i] = s
            ch1[i] = s
        }

        let speechBuf = try XCTUnwrap(converter.convertToSpeechFloat32(inputBuffer))
        XCTAssertEqual(speechBuf.format.sampleRate, 16_000, accuracy: 0.1)
        XCTAssertEqual(speechBuf.format.channelCount, 1)
        XCTAssertEqual(speechBuf.format.commonFormat, .pcmFormatFloat32)
        XCTAssertFalse(speechBuf.format.isInterleaved)
        XCTAssertGreaterThan(speechBuf.frameLength, 200)

        let pcm16 = try XCTUnwrap(converter.convertToPCM16Data(inputBuffer))
        XCTAssertGreaterThan(pcm16.count, 400)
    }

    func testFallbackSpeechRecognitionCoordinatorPreventsDuplicateCommitAndTripsBreaker() {
        var coord = FallbackSpeechRecognitionCoordinator(maxConsecutiveHardFailures: 3, duplicateSuppressWindow: 1.5)
        let now = Date()

        // 1) partial -> isFinal -> 紧接着静音回调：严格只提交一次，绝不重复触发！
        let g1 = coord.beginNextGeneration()
        XCTAssertEqual(coord.handleResult(generation: g1, text: "写个 1", isFinal: false, now: now), .emitPartial("写个 1"))
        XCTAssertEqual(
            coord.handleResult(generation: g1, text: "写个 1+2=3", isFinal: true, now: now),
            .commitFinal("写个 1+2=3", restartTask: true)
        )
        // isFinal 后立刻触发的 endpointTimer / VAD 静音回调必须被彻底吞掉，不重复提交
        XCTAssertEqual(coord.commitPendingOnSilence(generation: g1, now: now), .ignore)
        XCTAssertEqual(coord.commitPendingOnSilence(generation: nil, now: now), .ignore)
        // 旧任务 cancel() 引起的尾随 error 必须被代际隔离忽略
        XCTAssertEqual(
            coord.handleError(generation: g1, domain: "kAFAssistantErrorDomain", code: 216, localizedDescription: "Cancelled", now: now),
            .ignore
        )

        // 2) 连续硬错误（如离线语音包缺失 #1101）按指数退避重试，第 3 次熔断绝不死循环
        let g2 = coord.beginNextGeneration()
        if case .retry(let d1, _) = coord.handleError(generation: g2, domain: "kAFAssistantErrorDomain", code: 1101, localizedDescription: "Offline asset unavailable", now: now) {
            XCTAssertGreaterThanOrEqual(d1, 0.5)
        } else {
            XCTFail("第 1 次硬错误应按退避延迟重试")
        }

        let g3 = coord.beginNextGeneration()
        if case .retry(let d2, _) = coord.handleError(generation: g3, domain: "kAFAssistantErrorDomain", code: 1101, localizedDescription: "Offline asset unavailable", now: now) {
            XCTAssertGreaterThan(d2, 1.0)
        } else {
            XCTFail("第 2 次硬错误应递增退避延迟")
        }

        let g4 = coord.beginNextGeneration()
        if case .tripCircuitBreaker(let reason, _) = coord.handleError(generation: g4, domain: "kAFAssistantErrorDomain", code: 1101, localizedDescription: "Offline asset unavailable", now: now) {
            XCTAssertTrue(reason.contains("1101"))
        } else {
            XCTFail("连续 3 次硬错误必须触发熔断停止重启死循环")
        }
    }

    // MARK: 7. 首 token 提速、DeepSeek ASR/TTS 快轨、dBFS VAD 护盾与 8 字首片抢跑分句测试

    func testFirstTokenThinkingDisableForDeepSeekAndGemini25AndDeepSeekSpeechRequests() throws {
        // 1) DeepSeek 实时语音轮显式关闭深度思考 thinking: { type: "disabled" }
        let dsCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .deepseek,
            baseURL: "https://api.deepseek.com",
            model: "deepseek-chat",
            apiKey: "sk-ds"
        )
        let dsReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: dsCfg,
            utterance: "写个 1+2=3",
            visualFrame: nil,
            history: []
        )
        let dsBody = try XCTUnwrap(dsReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let thinking = try XCTUnwrap(dsBody["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "disabled")

        // 2) Gemini 2.5 实时语音轮设 thinkingConfig: { thinkingBudget: 0 }，而 gemini-4-helium 不强塞未知字段
        let g25Cfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash",
            apiKey: "AIza-g"
        )
        let g25Req = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: g25Cfg,
            utterance: "写个 1+2=3",
            visualFrame: nil,
            history: []
        )
        let g25Body = try XCTUnwrap(g25Req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let g25Gen = try XCTUnwrap(g25Body["generationConfig"] as? [String: Any])
        let g25Think = try XCTUnwrap(g25Gen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(g25Think["thinkingBudget"] as? Int, 0)

        // 3) 16kHz PCM16 → 44 字节 WAV 封装 + DeepSeek ASR/TTS 请求构造 + 2 字节偶对齐
        let rawPCM = Data([0x01, 0x02, 0x03, 0x04, 0x05]) // 故意奇数长度
        let wav = RealtimeWAVEncoder.encodePCM16ToWAV(pcm16Data: rawPCM, sampleRate: 16_000, channels: 1)
        XCTAssertEqual(wav.count, 44 + 4)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav[8..<12], encoding: .ascii), "WAVE")

        let asrReq = try DeepSeekSpeechClient.buildASRRequest(baseURL: "https://api.deepseek.com/v1", apiKey: "sk-ds", wavData: wav)
        XCTAssertEqual(asrReq.url?.absoluteString, "https://api.deepseek.com/v1/tools/asr")
        XCTAssertTrue(asrReq.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)

        let ttsReq = try DeepSeekSpeechClient.buildTTSRequest(baseURL: "https://api.deepseek.com", apiKey: "sk-ds", text: "写好啦", voiceID: "stella")
        XCTAssertEqual(ttsReq.url?.absoluteString, "https://api.deepseek.com/v1/tools/tts")
        let ttsBody = try XCTUnwrap(ttsReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(ttsBody["format"] as? String, "pcm")
        XCTAssertEqual(ttsBody["filter_markdown"] as? Bool, true)

        var aligner = PCM16EvenByteAligner()
        let p1 = aligner.append(Data([0x10, 0x20, 0x30]))
        XCTAssertEqual(p1, Data([0x10, 0x20]))
        let p2 = aligner.append(Data([0x40, 0x50, 0x60]))
        XCTAssertEqual(p2, Data([0x30, 0x40, 0x50, 0x60]))
    }

    func testAcousticVADGuardsSingleFrameSpikeAnd350msAECWindowAndSpeechChunkerSplitsAt8Chars() {
        var vad = AcousticVoiceActivityDetector(
            playbackGuardMs: 350,
            normalStartHoldMs: 100,
            bargeInStartHoldMs: 180,
            endSilenceMs: 520
        )

        // 1) 单帧爆音（20ms）绝不误触发说话
        let spike = vad.process(linearRMS: 0.4, frameMs: 20, isPlayingAudio: false, playbackElapsedMs: 0)
        XCTAssertEqual(spike.event, .none)
        XCTAssertFalse(spike.isSpeaking)

        // 2) 播音初段 350ms AEC 收敛护盾内即使大音量也不触发 Barge-In，且底噪冻结不变
        let floorBeforePlayback = vad.noiseFloorDBFS
        for t in stride(from: 0, to: 320, by: 20) {
            let step = vad.process(linearRMS: 0.6, frameMs: 20, isPlayingAudio: true, playbackElapsedMs: t)
            XCTAssertEqual(step.event, .none, "350ms AEC 护盾内不得误打断")
        }
        XCTAssertEqual(vad.noiseFloorDBFS, floorBeforePlayback, accuracy: 1e-6, "播音期底噪必须冻结")

        // 3) 350ms 过后持续 180ms 强人声触发真实 Barge-In 插话
        var triggeredBargeIn = false
        for t in stride(from: 400, through: 620, by: 20) {
            let step = vad.process(linearRMS: 0.5, frameMs: 20, isPlayingAudio: true, playbackElapsedMs: t)
            if step.event == .speechStarted(overPlayback: true) {
                triggeredBargeIn = true
                break
            }
        }
        XCTAssertTrue(triggeredBargeIn, "播音稳定后持续强人声应触发 Barge-In")

        // 4) 8 字首片抢跑分句器
        var chunker = StreamingSpeechChunker(firstMinChars: 8, firstMaxChars: 18)
        XCTAssertTrue(chunker.feed("好，马上帮你").isEmpty) // 6 字不足 8 字
        let first = chunker.feed("写上答案，接下来我们画抛物线图像。")
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first.first, "好，马上帮你写上答案，")
        XCTAssertNotNil(chunker.flush())
    }

    // MARK: 8. 真机故障回归：Discrete 多声道下混非零能量、动态采样率热切换、#203 不静默吞错与桌面距离 VAD

    func testDiscreteMultiChannelAndDynamicSampleRateNeverProduceDigitalSilence() throws {
        // 模拟 iPad Pro M4 4 麦/9 麦 Discrete 布局：仅第 1 声道有真实人声，其余声道为 0
        for channelCount: UInt32 in [2, 4, 9] {
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channelCount))
            let hwFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
            let converter = try XCTUnwrap(RealtimeAudioFormatConverter(sourceFormat: hwFormat, pcm16SampleRate: 16_000))

            for batch in 0..<12 {
                let inBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: hwFormat, frameCapacity: 1024))
                inBuf.frameLength = 1024
                let channels = try XCTUnwrap(inBuf.floatChannelData)
                for ch in 0..<Int(channelCount) {
                    channels[ch].initialize(repeating: 0, count: 1024)
                }
                // 故意只在 ch1 注入 440Hz 正弦波（验证不会因为 ch0 为空或 9 声道平均而变全零静音）
                let voiceCh = channels[1]
                for i in 0..<1024 {
                    voiceCh[i] = sinf(2.0 * .pi * 440.0 * Float(batch * 1024 + i) / 48_000.0) * 0.45
                }

                let maxRMS = RealtimeAudioFormatConverter.computeMaxChannelLinearRMS(inBuf)
                XCTAssertGreaterThan(maxRMS, 0.25, "Discrete \(channelCount)ch 应跨声道检出真实电平")

                let speechBuf = try XCTUnwrap(converter.convertToSpeechFloat32(inBuf))
                XCTAssertEqual(speechBuf.format.sampleRate, 16_000, accuracy: 0.1)
                XCTAssertEqual(speechBuf.format.channelCount, 1)
                XCTAssertGreaterThan(speechBuf.frameLength, 250)
                let outRMS = RealtimeAudioFormatConverter.computeMaxChannelLinearRMS(speechBuf)
                XCTAssertGreaterThan(outRMS, 0.2, "Discrete \(channelCount)ch 转 16kHz Float32 绝不可输出全零静音 (batch \(batch))")

                let pcm16 = try XCTUnwrap(converter.convertToPCM16Data(inBuf))
                XCTAssertGreaterThan(pcm16.count, 500)
            }

            // 模拟蓝牙耳机插拔导致运行期采样率从 48kHz 热切换为 24kHz 单声道
            let switchedFmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
            let switchedBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: switchedFmt, frameCapacity: 512))
            switchedBuf.frameLength = 512
            let mono = try XCTUnwrap(switchedBuf.floatChannelData?[0])
            for i in 0..<512 {
                mono[i] = sinf(2.0 * .pi * 440.0 * Float(i) / 24_000.0) * 0.4
            }
            let afterSwitch = try XCTUnwrap(converter.convertToSpeechFloat32(switchedBuf))
            XCTAssertGreaterThan(RealtimeAudioFormatConverter.computeMaxChannelLinearRMS(afterSwitch), 0.15)
        }
    }

    func testSpeechCoordinatorDoesNotSilentlySwallowError203AndDeskDistanceVADTriggers() {
        var coord = FallbackSpeechRecognitionCoordinator(maxConsecutiveHardFailures: 2, duplicateSuppressWindow: 1.5)
        let now = Date()

        // #203（听写服务不可达）必须计入硬失败并最终触发熔断提示，绝不允许无限静默吞错
        let g1 = coord.beginNextGeneration()
        if case .retry = coord.handleError(generation: g1, domain: "kAFAssistantErrorDomain", code: 203, localizedDescription: "Retry", now: now) {
            XCTAssertEqual(coord.consecutiveHardFailures, 1)
        } else {
            XCTFail("首次 #203 应先按退避重试（以便音频引擎自动翻转离线/云端模式）")
        }

        let g2 = coord.beginNextGeneration()
        if case .tripCircuitBreaker(let reason, _) = coord.handleError(generation: g2, domain: "kAFAssistantErrorDomain", code: 203, localizedDescription: "Retry", now: now) {
            XCTAssertTrue(reason.contains("203"))
        } else {
            XCTFail("连续 #203 必须触发熔断并向用户展示明确提示")
        }

        // 桌面书写距离人声（约 -44 dBFS，linearRMS ≈ 0.0063）应能点亮声纹并触发 speechStarted
        var vad = AcousticVoiceActivityDetector(
            playbackGuardMs: 350,
            normalStartHoldMs: 100,
            bargeInStartHoldMs: 180,
            endSilenceMs: 520
        )
        var detected = false
        var peakMeter: Double = 0
        for _ in 0..<8 {
            let out = vad.process(linearRMS: 0.0063, frameMs: 20, isPlayingAudio: false, playbackElapsedMs: 0)
            peakMeter = max(peakMeter, out.meterLevel)
            if out.event == .speechStarted(overPlayback: false) {
                detected = true
            }
        }
        XCTAssertTrue(detected, "桌面距离 -44 dBFS 人声必须稳定触发 speechStarted")
        XCTAssertGreaterThan(peakMeter, 0.3, "桌面距离人声应让 4 柱声纹明显跳动")
    }

    // MARK: 9. 思考强度（Gemini 4 / Kimi k3.2-flash）、thought 块过滤、默认静默模式与点击滑动 UI 操控回归

    func testThinkingEffortForGemini4HeliumAndKimiK32AndThoughtPartFiltering() throws {
        // 1) Google gemini-4-helium 默认 off -> thinkingLevel = "minimal"，绝不空缺导致跑高思考
        let heliumCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-4-helium",
            apiKey: "AIza-test",
            thinkingEffort: .off,
            enableVoicePlayback: false
        )
        let heliumReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: heliumCfg,
            utterance: "往下滑一点",
            visualFrame: nil,
            history: []
        )
        let heliumBody = try XCTUnwrap(heliumReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let heliumGen = try XCTUnwrap(heliumBody["generationConfig"] as? [String: Any])
        let heliumThink = try XCTUnwrap(heliumGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(heliumThink["thinkingLevel"] as? String, "minimal")
        let heliumSys = try XCTUnwrap((heliumBody["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])
        XCTAssertTrue((heliumSys.first?["text"] as? String)?.contains("不要输出 speak") == true)

        // 2) Gemini SSE 中 thought == true 的思考块必须被彻底过滤，仅放行正式动作文本
        let thoughtOnlySSE = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"让我想想用户想点哪里..."}]}}]}"#
        XCTAssertNil(StreamingVoiceFallbackTransport.extractTextDelta(fromSSEData: thoughtOnlySSE, protocolKind: .google))
        let mixedSSE = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"思考中"},{"text":"{\"tool\":\"ui_action\",\"op\":\"undo\"}"}]}}]}"#
        XCTAssertEqual(
            StreamingVoiceFallbackTransport.extractTextDelta(fromSSEData: mixedSSE, protocolKind: .google),
            #"{"tool":"ui_action","op":"undo"}"#
        )

        // 3) Kimi Code k3.2-flash（不支持语音的文本/编程模型）：off/minimal/low 统一映射为 "low"，medium 映射为 "high"
        let kimiLowCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            model: "k3.2-flash",
            apiKey: "sk-kimi",
            thinkingEffort: .off,
            enableVoicePlayback: false
        )
        let kimiLowReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: kimiLowCfg,
            utterance: "点一下开始演示按钮",
            visualFrame: nil,
            history: []
        )
        let kimiLowBody = try XCTUnwrap(kimiLowReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(kimiLowBody["reasoning_effort"] as? String, "low")

        var kimiMedCfg = kimiLowCfg
        kimiMedCfg.thinkingEffort = .medium
        let kimiMedReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: kimiMedCfg,
            utterance: "推导这道题",
            visualFrame: nil,
            history: []
        )
        let kimiMedBody = try XCTUnwrap(kimiMedReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(kimiMedBody["reasoning_effort"] as? String, "high")

        // 4) 默认静默模式（enableVoicePlayback == false）+ v1/v2 升级至 v3 自动将未调整的思考档升至 .low，同时保留 v3 显式手动选择
        let legacyBindingJSON = #"{"preferredTransport":"geminiLive","enableVoicePlayback":true,"showSubtitles":true}"#
        let decodedLegacy = try JSONDecoder().decode(AIRealtimeVoiceRoleBinding.self, from: Data(legacyBindingJSON.utf8))
        XCTAssertFalse(decodedLegacy.enableVoicePlayback, "v1 升级到 v3 应默认静默直接办事")
        XCTAssertEqual(decodedLegacy.thinkingEffort, .low, "v1/v2 升级到 v3 应默认低思考以提升定位与滑块操控准确率")

        var optedOut = decodedLegacy
        optedOut.enableVoicePlayback = true
        optedOut.thinkingEffort = .off
        let reencoded = try JSONEncoder().encode(optedOut)
        let decodedV3 = try JSONDecoder().decode(AIRealtimeVoiceRoleBinding.self, from: reencoded)
        XCTAssertTrue(decodedV3.enableVoicePlayback, "v3 显式开启语音播报应被持久化保留")
        XCTAssertEqual(decodedV3.thinkingEffort, .off, "v3 显式切回关闭思考应被持久化保留")
    }

    func testUIInteractionActionsNDJSONAndFallbackChineseCommands() {
        var parser = RealtimeNDJSONActionParser()
        let stream = """
        {"tool":"ui_action","op":"tap","target":"开始演示","point":{"x":520,"y":680}}
        {"tool":"ui_action","op":"scroll","direction":"down","amount":0.6,"point":{"x":500,"y":500}}
        {"tool":"ui_action","op":"turn_page","page":3}
        {"tool":"ui_action","op":"switch_tool","tool_kind":"eraser"}
        {"tool":"ui_action","op":"undo"}
        """
        let items = parser.feed(stream)
        XCTAssertEqual(items.count, 5)
        if case .uiAction(let tap)? = items[0].action {
            XCTAssertEqual(tap.op, .tap)
            XCTAssertEqual(tap.target, "开始演示")
            XCTAssertEqual(tap.point?.x ?? -1, 0.52, accuracy: 0.001)
        } else {
            XCTFail("第 1 条应解析为 tap 动作")
        }
        if case .uiAction(let scroll)? = items[1].action {
            XCTAssertEqual(scroll.op, .scroll)
            XCTAssertEqual(scroll.direction, "down")
            XCTAssertEqual(scroll.amount ?? -1, 0.6, accuracy: 0.001)
        } else {
            XCTFail("第 2 条应解析为 scroll 动作")
        }
        if case .uiAction(let page)? = items[2].action {
            XCTAssertEqual(page.op, .turnPage)
            XCTAssertEqual(page.page, 3)
        } else {
            XCTFail("第 3 条应解析为 turnPage 动作")
        }
        if case .uiAction(let tool)? = items[3].action {
            XCTAssertEqual(tool.op, .switchTool)
            XCTAssertEqual(tool.tool, "eraser")
        } else {
            XCTFail("第 4 条应解析为 switchTool 动作")
        }
        if case .uiAction(let undo)? = items[4].action {
            XCTAssertEqual(undo.op, .undo)
        } else {
            XCTFail("第 5 条应解析为 undo 动作")
        }

        // 中文口令直接兜底推导（即使用纯文本快速模型忘记包 JSON 也能立刻点击/滑动/翻页/缩放/撤销）
        let fbScroll = RealtimeFallbackActionSynthesizer.synthesize(utterance: "往下滑一点", assistantText: "", includeCoursewareTools: false)
        if case .uiAction(let cmd)? = fbScroll.action {
            XCTAssertEqual(cmd.op, .scroll)
            XCTAssertEqual(cmd.direction, "down")
        } else {
            XCTFail("应自动推导向下滚动动作")
        }

        let fbPage = RealtimeFallbackActionSynthesizer.synthesize(utterance: "翻到第 4 页", assistantText: "", includeCoursewareTools: false)
        if case .uiAction(let cmd)? = fbPage.action {
            XCTAssertEqual(cmd.op, .turnPage)
            XCTAssertEqual(cmd.page, 4)
        } else {
            XCTFail("应自动推导跳页动作")
        }

        let fbTap = RealtimeFallbackActionSynthesizer.synthesize(utterance: "点一下显示答案按钮", assistantText: "", includeCoursewareTools: false)
        if case .uiAction(let cmd)? = fbTap.action {
            XCTAssertEqual(cmd.op, .tap)
            XCTAssertEqual(cmd.target, "显示答案")
        } else {
            XCTFail("应自动推导点击目标按钮动作")
        }

        let fbZoom = RealtimeFallbackActionSynthesizer.synthesize(utterance: "放大一点", assistantText: "", includeCoursewareTools: false)
        if case .uiAction(let cmd)? = fbZoom.action {
            XCTAssertEqual(cmd.op, .zoom)
            XCTAssertEqual(cmd.direction, "in")
        } else {
            XCTFail("应自动推导放大动作")
        }
    }

    func testNoRawJSONSpeakLeakAndCleanUnicodeSuperscriptAndChinesePunctuationStrokes() {
        // 1) 严禁把 {"speak":"对，就是这条 y=x² 的抛物线。"} 误写成带 "speak": 的画布笔迹
        let rawSpeakJSON = #"{"speak":"对，就是这条 y=x² 的抛物线。"}"#
        XCTAssertEqual(
            RealtimeFallbackActionSynthesizer.extractHumanText(from: rawSpeakJSON),
            "对，就是这条 y=x² 的抛物线。"
        )
        let conversationalFallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "是这条抛物线吗？",
            assistantText: rawSpeakJSON,
            includeCoursewareTools: false,
            alreadySpoken: true
        )
        XCTAssertNil(conversationalFallback.action, "纯口语回答且无书写意图时，严禁把对话或 JSON 误写到画布")
        XCTAssertEqual(conversationalFallback.spokenText, "对，就是这条 y=x² 的抛物线。")

        // 即便 alreadySpoken == false，纯口语解释句也不应被误判成纯公式写上画布
        let proseFallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "这是什么线",
            assistantText: rawSpeakJSON,
            includeCoursewareTools: false,
            alreadySpoken: false
        )
        XCTAssertNil(proseFallback.action, "含句号和口语词的解释句不应误判为纯公式写入画布")

        // 若模型把 {"speak":"y = x²"} 意外塞进了 write_ink.text，也必须自动清洗掉 JSON 键名
        if case .writeInk(let cleanedCmd)? = RealtimeToolSchemaRegistry.parseAction(
            toolName: "write_ink",
            arguments: ["text": #"{"speak":"y = x²"}"#]
        ) {
            XCTAssertEqual(cleanedCmd.text, "y = x²")
            XCTAssertFalse(cleanedCmd.text.contains("speak"))
        } else {
            XCTFail("应解析并清洗 write_ink.text 中的 JSON 包装")
        }

        // 2) Unicode 上下标（y=x²、a₁）必须解析为结构化 .script 节点，杜绝 PingFang 缺字留空洞
        let nodes = MathInkParser.parse("y=x²+a₁")
        var foundSup2 = false
        var foundSub1 = false
        for node in nodes {
            if case .script(_, let sup, let sub) = node {
                if sup == [.glyph("2")] { foundSup2 = true }
                if sub == [.glyph("1")] { foundSub1 = true }
            }
        }
        XCTAssertTrue(foundSup2, "y=x² 中的 Unicode ² 应自动转为结构化上标节点")
        XCTAssertTrue(foundSub1, "a₁ 中的 Unicode ₁ 应自动转为结构化下标节点")

        // 3) 中文全角标点（，。、）与引号（" “ ”）必须命中内置单线手写字库，杜绝 CoreText 轮廓放大成空心 9 / ◎ / ▯▯
        for punct: Character in ["，", "。", "、", "\"", "“", "”", "（", "）", "！", "？"] {
            let glyph = SingleStrokeGlyphLibrary.strokes(for: punct)
            XCTAssertNotNil(glyph, "标点「\(punct)」应由内置单线字库渲染")
            XCTAssertFalse(glyph?.strokes.isEmpty ?? true)
        }

        // 4) 端到端合成 "对，就是这条 y=x² 的抛物线。" 应产出饱满有效笔迹且无空白空洞
        let ctx = StrokeSynthesisAnchorContext(viewportBounds: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let strokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "对，就是这条 y=x² 的抛物线。", fontSizePt: 28)),
            context: ctx
        )
        XCTAssertGreaterThan(strokes.count, 15, "中英混排加 Unicode ² 应合成完整笔迹")
    }

    // MARK: 10. Kimi 省略 temperature、配置名称净化、语义防截断、滑块 set_value、LaTeX 整词替换与防重叠落笔回归

    func testKimiOmitsTemperatureInStreamingAndVisionRequests() throws {
        // 1) Kimi Code k3.2-flash 严禁携带 temperature=0.2（否则服务端返回 HTTP 400 invalid temperature: only 1 is allowed）
        let kimiCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            model: "k3.2-flash",
            apiKey: "sk-kimi",
            thinkingEffort: .low
        )
        let kimiReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: kimiCfg,
            utterance: "画一个三次函数的图像",
            visualFrame: nil,
            history: []
        )
        let kimiBody = try XCTUnwrap(kimiReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(kimiBody["temperature"], "Kimi k3.2-flash 请求体不得携带自定义 temperature")

        // 2) 通用 OpenAI 兼容模型在 allowTemperature=false 回退重试时必须剥离 temperature
        let genericCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            apiKey: "sk-test",
            thinkingEffort: .low
        )
        let withTempReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: genericCfg,
            utterance: "写个 1+2=3",
            visualFrame: nil,
            history: [],
            allowTemperature: true
        )
        let withTempBody = try XCTUnwrap(withTempReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNotNil(withTempBody["temperature"])

        let strippedReq = try StreamingVoiceFallbackTransport.buildStreamingRequest(
            config: genericCfg,
            utterance: "写个 1+2=3",
            visualFrame: nil,
            history: [],
            allowTemperature: false
        )
        let strippedBody = try XCTUnwrap(strippedReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(strippedBody["temperature"], "allowTemperature=false 回退路径必须剥离 temperature")

        // 3) 笔记识别视觉请求对 Kimi 同样必须省略 temperature
        var visionConfig = AIConfiguration()
        visionConfig.provider = .openAICompatible
        visionConfig.baseURL = "https://api.kimi.com/coding/v1"
        visionConfig.model = "k3.2-flash"
        let visionReq = try AIVisionClient().buildVisionURLRequest(
            configuration: visionConfig,
            apiKey: "sk-kimi",
            payload: AIVisionRequestPayload(
                imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]),
                userInstruction: "识别当前笔记"
            )
        )
        let visionBody = try XCTUnwrap(visionReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(visionBody["temperature"], "AIVisionClient 请求 Kimi 时不得下发 temperature")
    }

    func testAIProfileDisplayFormatterSanitizesLegacyNamesAndDisambiguatesDuplicates() {
        let p1 = AIServiceProfile(
            name: "OpenAI 兼容（GPT-4o / 中转）",
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o"
        )
        let p2 = AIServiceProfile(
            name: "Google Gemini 原生",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-4-helium"
        )
        let p3 = AIServiceProfile(
            name: "Anthropic Claude 兼容",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            defaultModel: "claude-sonnet-4-20250514"
        )
        let p4 = AIServiceProfile(
            name: "已找回 · Gemini",
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.5-flash"
        )
        let p5 = AIServiceProfile(
            name: "原开发模型 · api.kimi.com",
            provider: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            defaultModel: "k3.2-flash"
        )
        let pCustom = AIServiceProfile(
            name: "公司网关",
            provider: .openai,
            baseURL: "https://gw.corp.internal/v1",
            defaultModel: "gpt-4o-mini"
        )
        let all = [p1, p2, p3, p4, p5, pCustom]

        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: p1, in: all), "OpenAI")
        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: p2, in: all), "Gemini · gemini-4-helium")
        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: p3, in: all), "Claude")
        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: p4, in: all), "Gemini · gemini-2.5-flash")
        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: p5, in: all), "Kimi")
        XCTAssertEqual(AIProfileDisplayFormatter.displayName(for: pCustom, in: all), "公司网关")
        XCTAssertFalse(AIProfileDisplayFormatter.displayName(for: p5, in: all).contains("原开发模型"))
        XCTAssertFalse(AIProfileDisplayFormatter.displayName(for: p4, in: all).contains("已找回"))
    }

    func testSpeechEndpointPolicyPreventsMidSentenceChopping() {
        // 半句/未说完停顿前缀必须被识别为未完并给予更宽裕等待窗口
        for fragment in ["帮我", "在空白的地方", "倾斜角 A", "倾斜角 α", "画一个", "把"] {
            XCTAssertTrue(
                RealtimeSpeechEndpointPolicy.isLikelyIncompletePrefix(fragment),
                "「\(fragment)」应判定为未说完前缀"
            )
            XCTAssertGreaterThanOrEqual(
                RealtimeSpeechEndpointPolicy.silenceDelayMilliseconds(for: fragment, afterVADEnd: false),
                1200
            )
        }

        // 完整短口令与完整指令应快速切句提交
        for complete in ["撤销", "下一页", "放大", "把倾斜角调成70度", "在空白的地方写个曲率公式"] {
            XCTAssertFalse(
                RealtimeSpeechEndpointPolicy.isLikelyIncompletePrefix(complete),
                "「\(complete)」应判定为完整指令"
            )
            XCTAssertLessThanOrEqual(
                RealtimeSpeechEndpointPolicy.silenceDelayMilliseconds(for: complete, afterVADEnd: true),
                400
            )
        }
    }

    func testSliderSetValueDragParsingAndChineseFallbackInference() {
        var parser = RealtimeNDJSONActionParser()
        let stream = """
        {"tool":"ui_action","op":"set_value","target":"截线 c 倾角 α","value":70}
        {"tool":"ui_action","op":"set_value","target":"直线 b 偏转 δ","delta":-15,"direction":"left"}
        {"tool":"ui_action","op":"drag","point":{"x":400,"y":500},"end_point":{"x":650,"y":500}}
        """
        let items = parser.feed(stream)
        XCTAssertEqual(items.count, 3)

        if case .uiAction(let setAbs)? = items[0].action {
            XCTAssertEqual(setAbs.op, .setValue)
            XCTAssertEqual(setAbs.target, "截线 c 倾角 α")
            XCTAssertEqual(setAbs.value, "70")
        } else {
            XCTFail("应解析为 set_value 绝对值动作")
        }

        if case .uiAction(let setRel)? = items[1].action {
            XCTAssertEqual(setRel.op, .setValue)
            XCTAssertEqual(setRel.delta ?? 0, -15, accuracy: 0.001)
            XCTAssertEqual(setRel.direction, "left")
        } else {
            XCTFail("应解析为 set_value 相对增量动作")
        }

        if case .uiAction(let drag)? = items[2].action {
            XCTAssertEqual(drag.op, .drag)
            XCTAssertEqual(drag.point?.x ?? -1, 0.4, accuracy: 0.001)
            XCTAssertEqual(drag.endPoint?.x ?? -1, 0.65, accuracy: 0.001)
        } else {
            XCTFail("应解析为 drag 动作")
        }

        // 中文口令兜底推导：支持「把倾斜角调成70度」「我说调成70度」「挑成60度」「再往左调一点」
        let fbAbs = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "帮我把倾斜角调成70度",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .uiAction(let cmd)? = fbAbs.action {
            XCTAssertEqual(cmd.op, .setValue)
            XCTAssertEqual(cmd.value, "70")
            XCTAssertEqual(cmd.target, "倾斜角")
        } else {
            XCTFail("中文调节滑块口令应兜底推导为 set_value")
        }

        let fbHomophone = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "我说挑成60度",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .uiAction(let cmd)? = fbHomophone.action {
            XCTAssertEqual(cmd.op, .setValue)
            XCTAssertEqual(cmd.value, "60")
        } else {
            XCTFail("同音误听「挑成60度」也应兜底推导为 set_value")
        }

        let fbLeft = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "再往左调一点",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .uiAction(let cmd)? = fbLeft.action {
            XCTAssertEqual(cmd.op, .setValue)
            XCTAssertEqual(cmd.direction, "left")
            XCTAssertLessThan(cmd.delta ?? 0, 0)
        } else {
            XCTFail("「再往左调一点」应兜底推导为 set_value left")
        }
    }

    func testLatexWholeTokenParsingSingleBackslashRecoveryAndAntiCollisionPlacement() {
        // 1) 整词 LaTeX 替换：\kappa、\parallel、\Rightarrow、\left、\leq、\infty 绝不出现前缀误切或英文原样落笔
        let nodes1 = MathInkParser.parse(#"\kappa = \frac{1}{R}"#)
        XCTAssertTrue(nodes1.contains(.glyph("κ")), "\\kappa 必须转为 κ 符号而非字母 kappa")
        XCTAssertFalse(nodes1.contains(.glyph("k")), "不得残留英文 k")

        let nodes2 = MathInkParser.parse(#"a \parallel b \Rightarrow \angle 1 = \angle 2"#)
        XCTAssertTrue(nodes2.contains(.glyph("∥")))
        XCTAssertTrue(nodes2.contains(.glyph("⇒")))
        XCTAssertTrue(nodes2.contains(.glyph("∠")))
        XCTAssertFalse(nodes2.contains(.glyph("R")), "不得把 \\Rightarrow 写成英文 Rightarrow")

        let nodes3 = MathInkParser.parse(#"\left(x \leq \infty\right)"#)
        XCTAssertTrue(nodes3.contains(.glyph("≤")))
        XCTAssertTrue(nodes3.contains(.glyph("∞")))
        XCTAssertFalse(nodes3.contains(.glyph("f")), "\\left 不得被 \\le 前缀误切成 ≤ft")

        // 2) JSON 字符串中单反斜杠 LaTeX（如 {"tool":"write_ink","text":"\kappa = 1/R"}）也能宽松修复并还原出 κ
        var parser = RealtimeNDJSONActionParser()
        let rawSingleSlash = "{\"tool\":\"write_ink\",\"text\":\"\\kappa = \\frac{1}{R}\"}"
        let parsed = parser.feed(rawSingleSlash)
        XCTAssertEqual(parsed.count, 1)
        if case .writeInk(let cmd)? = parsed.first?.action {
            let parsedNodes = MathInkParser.parse(cmd.text)
            XCTAssertTrue(parsedNodes.contains(.glyph("κ")))
        } else {
            XCTFail("含单反斜杠 \\kappa 的 JSON 应被宽松解析为 write_ink")
        }

        // 3) 新增单线矢量字形校验
        for sym: Character in ["κ", "δ", "ε", "ρ", "⇒", "⇐", "←", "↔", "∂", "∇"] {
            XCTAssertNotNil(SingleStrokeGlyphLibrary.strokes(for: sym), "符号 \(sym) 应具备内置单线手写字形")
        }

        // 4) 防重叠落笔：在同一坐标连续写两条公式，传入首条包围盒至 avoidRects 后，第二条必须自动移位且零重叠
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let firstCtx = StrokeSynthesisAnchorContext(viewportBounds: viewport)
        let firstStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "z = x^2 + y^2", anchor: RealtimeNormPoint(x: 0.45, y: 0.30), anchorMode: .viewport, fontSizePt: 28)),
            context: firstCtx
        )
        let firstRect = firstStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(firstRect.isEmpty)

        let secondCtx = StrokeSynthesisAnchorContext(viewportBounds: viewport, avoidRects: [firstRect])
        let secondStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: #"\kappa = \frac{1}{R}"#, anchor: RealtimeNormPoint(x: 0.45, y: 0.30), anchorMode: .viewport, fontSizePt: 28)),
            context: secondCtx
        )
        let secondRect = secondStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(secondRect.isEmpty)
        XCTAssertFalse(firstRect.intersects(secondRect), "第二条公式必须自动避让第一条公式包围盒，不得叠字覆盖")
    }

    // MARK: 11. 按模型自动识别思考强度（笔记识别 + 实时语音）、真实橡皮擦、全量工具箱指令与坐标系空白区避让回归

    func testPerModelThinkingCapabilitiesAutoDetectionAndVisionClientWiring() throws {
        // 1) Gemini 4 Helium -> 极低/低/中/高；笔记识别设 .high 时下发 thinkingLevel="high"，设 .auto 时不下发
        let heliumCap = AIModelThinkingCapabilities.resolve(
            provider: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-4-helium"
        )
        XCTAssertTrue(heliumCap.supportsThinkingControl)
        XCTAssertEqual(heliumCap.supportedLevels, [.minimal, .low, .medium, .high])
        XCTAssertEqual(heliumCap.clamped(.none), .minimal)

        var heliumCfg = AIConfiguration(
            provider: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-4-helium",
            protocolKind: .google,
            thinkingEffort: .high
        )
        let heliumReq = try AIVisionClient().buildVisionURLRequest(
            configuration: heliumCfg,
            apiKey: "AIza-test",
            payload: AIVisionRequestPayload(imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]))
        )
        let heliumBody = try XCTUnwrap(heliumReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let heliumGen = try XCTUnwrap(heliumBody["generationConfig"] as? [String: Any])
        let heliumThink = try XCTUnwrap(heliumGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(heliumThink["thinkingLevel"] as? String, "high")

        heliumCfg.thinkingEffort = .auto
        let heliumAutoReq = try AIVisionClient().buildVisionURLRequest(
            configuration: heliumCfg,
            apiKey: "AIza-test",
            payload: AIVisionRequestPayload(imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]))
        )
        let heliumAutoBody = try XCTUnwrap(heliumAutoReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let heliumAutoGen = try XCTUnwrap(heliumAutoBody["generationConfig"] as? [String: Any])
        XCTAssertNil(heliumAutoGen["thinkingConfig"], "自动思考档位不应强行注入 thinkingConfig")

        // 2) Kimi Code k3.2-flash -> 仅支持 低/高/最高；设 .max 下发 reasoning_effort="max" 且省略 temperature
        let kimiCap = AIModelThinkingCapabilities.resolve(
            provider: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            model: "k3.2-flash"
        )
        XCTAssertEqual(kimiCap.supportedLevels, [.low, .high, .max])
        XCTAssertEqual(kimiCap.clamped(.none), .low)

        let kimiVisionCfg = AIConfiguration(
            provider: .openAICompatible,
            baseURL: "https://api.kimi.com/coding/v1",
            model: "k3.2-flash",
            protocolKind: .openai,
            thinkingEffort: .max
        )
        let kimiReq = try AIVisionClient().buildVisionURLRequest(
            configuration: kimiVisionCfg,
            apiKey: "sk-kimi",
            payload: AIVisionRequestPayload(imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]))
        )
        let kimiBody = try XCTUnwrap(kimiReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(kimiBody["reasoning_effort"] as? String, "max")
        XCTAssertNil(kimiBody["temperature"])

        // 3) Anthropic Claude Sonnet 4 -> 支持 关闭/低/中/高；开启思考时必须移除 temperature 并提升 max_tokens
        let claudeCap = AIModelThinkingCapabilities.resolve(
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514"
        )
        XCTAssertEqual(claudeCap.supportedLevels, [.none, .low, .medium, .high])
        let claudeCfg = AIConfiguration(
            provider: .anthropicCompatible,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514",
            protocolKind: .anthropic,
            thinkingEffort: .medium
        )
        let claudeReq = try AIVisionClient().buildVisionURLRequest(
            configuration: claudeCfg,
            apiKey: "sk-ant",
            payload: AIVisionRequestPayload(imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]))
        )
        let claudeBody = try XCTUnwrap(claudeReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNotNil(claudeBody["thinking"])
        XCTAssertNil(claudeBody["temperature"], "Anthropic 启用 thinking 时必须省略 temperature")

        // 4) 非思考模型 gpt-4o -> 自动识别为不支持思考调节，不注入 reasoning_effort
        let gpt4oCap = AIModelThinkingCapabilities.resolve(
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o"
        )
        XCTAssertFalse(gpt4oCap.supportsThinkingControl)
        XCTAssertTrue(gpt4oCap.supportedLevels.isEmpty)

        // 5) GPT-5.2 -> 含超高 xhigh；DeepSeek Chat -> 含关闭/低/高/最高
        let gpt52Cap = AIModelThinkingCapabilities.resolve(provider: .openai, baseURL: "https://api.openai.com/v1", model: "gpt-5.2")
        XCTAssertEqual(gpt52Cap.supportedLevels, [.none, .minimal, .low, .medium, .high, .xhigh])
        let dsCap = AIModelThinkingCapabilities.resolve(provider: .deepseek, baseURL: "https://api.deepseek.com", model: "deepseek-chat")
        XCTAssertEqual(dsCap.supportedLevels, [.none, .low, .high, .max])
    }

    func testEraseInkFullToolboxActionsAndPlotBlankZoneRelocation() {
        var parser = RealtimeNDJSONActionParser()
        let stream = """
        {"tool":"draw_polyline","tool_kind":"eraser","points":[{"x":700,"y":780},{"x":850,"y":780}]}
        {"tool":"erase_ink","scope":"region","bounds":{"x":650,"y":720,"w":240,"h":140}}
        {"tool":"toolbox_action","op":"add_tape","bounds":{"x":600,"y":520,"w":180,"h":36},"tape_style":"classicCream"}
        {"tool":"toolbox_action","op":"add_text_box","text":"重点：同位角相等","point":{"x":640,"y":760},"font_size":18}
        {"tool":"toolbox_action","op":"highlight","bounds":{"x":600,"y":500,"w":240,"h":24},"color":"#F2C230"}
        {"tool":"toolbox_action","op":"lasso_recolor","bounds":{"x":600,"y":700,"w":240,"h":140},"color":"#E0453A"}
        {"tool":"toolbox_action","op":"toggle_ruler","visible":true}
        {"tool":"toolbox_action","op":"laser_point","point":{"x":350,"y":420}}
        {"tool":"toolbox_action","op":"set_brush","tool_kind":"pencil","color":"#1E4FB8","width":4}
        """
        let items = parser.feed(stream)
        XCTAssertEqual(items.count, 9)

        // 1) draw_polyline 传 tool_kind=eraser 必须被拦截转换为真实 eraseInk，绝不画白线冒充擦除
        if case .eraseInk(let intercepted)? = items[0].action {
            XCTAssertEqual(intercepted.scope, .region)
            XCTAssertEqual(intercepted.points.count, 2)
        } else {
            XCTFail("draw_polyline(tool_kind=eraser) 应转为真实 erase_ink 指令")
        }

        if case .eraseInk(let regionErase)? = items[1].action {
            XCTAssertEqual(regionErase.scope, .region)
            XCTAssertNotNil(regionErase.bounds)
        } else {
            XCTFail("应解析为 erase_ink 区域擦除")
        }

        if case .toolboxAction(let tape)? = items[2].action {
            XCTAssertEqual(tape.op, .addTape)
            XCTAssertEqual(tape.tapeStyle, "classiccream")
        } else {
            XCTFail("应解析为 add_tape")
        }

        if case .toolboxAction(let textBox)? = items[3].action {
            XCTAssertEqual(textBox.op, .addTextBox)
            XCTAssertEqual(textBox.text, "重点：同位角相等")
        } else {
            XCTFail("应解析为 add_text_box")
        }

        if case .toolboxAction(let ruler)? = items[6].action {
            XCTAssertEqual(ruler.op, .toggleRuler)
            XCTAssertEqual(ruler.visible, true)
        } else {
            XCTFail("应解析为 toggle_ruler")
        }

        // 2) 中文兜底识别擦除与工具箱口令
        let fbErase = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "擦掉我画的这一个笔记",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .eraseInk(let cmd)? = fbErase.action {
            XCTAssertEqual(cmd.scope, .last)
        } else {
            XCTFail("「擦掉我画的这一个笔记」应兜底推导为真实 erase_ink")
        }

        let fbTape = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "帮我贴个胶带",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .toolboxAction(let cmd)? = fbTape.action {
            XCTAssertEqual(cmd.op, .addTape)
        } else {
            XCTFail("「帮我贴个胶带」应兜底推导为 toolbox_action.addTape")
        }

        let fbRuler = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "打开直尺",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .toolboxAction(let cmd)? = fbRuler.action {
            XCTAssertEqual(cmd.op, .toggleRuler)
            XCTAssertEqual(cmd.visible, true)
        } else {
            XCTFail("「打开直尺」应兜底推导为 toggle_ruler(true)")
        }

        // 3) 荧光笔高亮笔迹合成验证
        let vp = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let hlStrokes = StrokeSynthesizer.synthesizeHighlight(
            bounds: RealtimeNormRect(x: 0.6, y: 0.5, width: 0.25, height: 0.03),
            points: [],
            colorHex: "#F2C230",
            lineWidth: 20,
            context: StrokeSynthesisAnchorContext(viewportBounds: vp)
        )
        XCTAssertEqual(hlStrokes.count, 1)
        XCTAssertEqual(hlStrokes.first?.tool, .highlighter)

        // 4) 函数坐标系避让 HTML 正文/滑块区：模型给的 bounds 压在右侧正文上，必须自动重定位至右下角真实空白区
        let occupiedRightText = CGRect(x: 590, y: 240, width: 360, height: 340)
        let realBlankBottomRight = CGRect(x: 580, y: 600, width: 390, height: 260)
        let plotCtx = StrokeSynthesisAnchorContext(
            viewportBounds: vp,
            avoidRects: [occupiedRightText],
            preferredBlankZones: [realBlankBottomRight]
        )
        let collidingPlot = DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.58, y: 0.30, width: 0.36, height: 0.42),
            xMin: -3,
            xMax: 3,
            yMin: -4,
            yMax: 8,
            curves: [PlotCurveSpec(expr: "x^3 + 2*x^2 - x + 1", colorHex: "#1E78FF", label: "y=x^3+2x^2-x+1")]
        )
        let plotStrokes = StrokeSynthesizer.synthesize(action: .drawAxesPlot(collidingPlot), context: plotCtx)
        XCTAssertGreaterThan(plotStrokes.count, 5)
        let plotUnion = plotStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(plotUnion.isEmpty)
        let overlap = plotUnion.intersection(occupiedRightText)
        let overlapArea = (overlap.isNull || overlap.isEmpty) ? 0 : overlap.width * overlap.height
        XCTAssertLessThan(overlapArea / max(plotUnion.width * plotUnion.height, 1), 0.05, "函数坐标系必须自动避让右侧 HTML 正文/滑块区域，落入下方空白区")
    }

    // MARK: 12. Skydive 定位修复（空白红圈 laser_inside、密集红圈避让、连续书写不盖底部按钮、成组图形整体避让）与 CJK 单线骨架视觉验收

    func testLaserInsideBlankCircleVsDenseOccupiedCircleAvoidance() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 构造一张纯白背景 + 右上角画深蓝椭圆图形的测试图像，验证真实像素占用率判定
        let imgW = 512, imgH = 384
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let cgCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: imgW,
            height: imgH,
            bitsPerComponent: 8,
            bytesPerRow: imgW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        cgCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        cgCtx.fill(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        // 在右上象限（CGContext 左下原点，对应屏幕上方 y=90..290）绘制密集深色图形与文字块
        cgCtx.setFillColor(red: 0.12, green: 0.25, blue: 0.65, alpha: 1)
        cgCtx.fill(CGRect(x: 280, y: 180, width: 180, height: 140))
        let testCGImage = try XCTUnwrap(cgCtx.makeImage())

        // 场景 1：用户用红圈圈住左下角大片空白白底区域（类似录屏 00:13–00:25）
        let blankLaserBox = CGRect(x: 90, y: 420, width: 280, height: 180)
        let existingSVG = CGRect(x: 560, y: 120, width: 360, height: 280)
        let blankPixelRatio = LaserWriteZoneResolver.estimatePixelNonBlankRatio(
            in: blankLaserBox,
            viewportBounds: viewport,
            cgImage: testCGImage
        )
        XCTAssertLessThan(blankPixelRatio, 0.03, "左下空白白底区域像素占用率应接近 0")

        let blankRes = LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: blankLaserBox,
            viewportBounds: viewport,
            safeBounds: safeHTML,
            occupiedRects: [existingSVG],
            pixelNonBlankRatio: blankPixelRatio,
            utteranceHint: "写在这个圈里"
        )
        XCTAssertTrue(blankRes.isBlankTarget, "空白红圈必须识别为空白目标区")
        XCTAssertEqual(blankRes.recommendedAnchorMode, .laserInside, "空白红圈必须切换为 laser_inside，严禁无脑 laser_right")
        XCTAssertTrue(blankLaserBox.contains(blankRes.suggestedWriteZone), "laser_inside 推荐写字区必须落在红圈内部")
        XCTAssertLessThanOrEqual(blankRes.suggestedWriteZone.maxY, safeHTML.maxY + 1, "推荐写字区不得越过 HTML 底部安全界")

        // 即使模型错误地仍发 anchor_mode="laser_right"，上下文带 laserPreferredAnchorMode == .laserInside 时也必须自动收束进圈内
        let insideCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: blankLaserBox,
            suggestedWriteZoneInViewport: blankRes.suggestedWriteZone,
            avoidRects: [existingSVG],
            laserPreferredAnchorMode: blankRes.recommendedAnchorMode,
            safeContentBounds: safeHTML
        )
        let strokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "通径长 |AB| = 2b²/a", anchorMode: .laserRight, fontSizePt: 26)),
            context: insideCtx
        )
        XCTAssertGreaterThan(strokes.count, 10)
        let writtenBox = strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThanOrEqual(writtenBox.minX, blankLaserBox.minX - 2, "文字必须写在红圈内部，不得飞到红圈右侧")
        XCTAssertLessThanOrEqual(writtenBox.maxX, blankLaserBox.maxX + 6, "文字须按圈宽换行约束在红圈内")
        XCTAssertGreaterThanOrEqual(writtenBox.minY, blankLaserBox.minY - 2)
        XCTAssertLessThanOrEqual(writtenBox.maxY, safeHTML.maxY + 2)

        // 场景 2：用户圈住的是右上角已有密集公式/配图 -> 必须避让到圈外（绝不切为 laser_inside 压盖原内容）
        let denseLaserBox = CGRect(x: 560, y: 120, width: 220, height: 180)
        let densePixelRatio = LaserWriteZoneResolver.estimatePixelNonBlankRatio(
            in: denseLaserBox,
            viewportBounds: viewport,
            cgImage: testCGImage
        )
        XCTAssertGreaterThan(densePixelRatio, 0.25, "密集深色图形区域像素占用率应显著高于空白阈值")
        let denseRes = LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: denseLaserBox,
            viewportBounds: viewport,
            safeBounds: safeHTML,
            occupiedRects: [existingSVG],
            pixelNonBlankRatio: densePixelRatio,
            utteranceHint: "讲解一下这个图"
        )
        XCTAssertFalse(denseRes.isBlankTarget, "密集内容红圈不得误判为空白区")
        XCTAssertNotEqual(denseRes.recommendedAnchorMode, .laserInside, "圈住已有密集内容时必须避让到圈外")
        XCTAssertFalse(denseRes.suggestedWriteZone.intersects(denseLaserBox.insetBy(dx: 8, dy: 8)), "避让区不应覆盖圈内已有内容")
        XCTAssertLessThanOrEqual(denseRes.suggestedWriteZone.maxY, safeHTML.maxY + 1)
    }

    func testConsecutiveWritesMaintainFlowCursorAndNeverCoverBottomNavigationBar() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)
        let bottomNavLimitY = viewport.height * 0.84 // y <= 0.84，保护底部「上一题 / 下一题」按钮带

        // 模拟录屏 00:24–00:30：左下空白红圈内连续两次 write_ink（第一行公式 + 第二行定义说明）
        let blankLaserBox = CGRect(x: 90, y: 430, width: 290, height: 195)
        let resolution = LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: blankLaserBox,
            viewportBounds: viewport,
            safeBounds: safeHTML,
            occupiedRects: []
        )
        XCTAssertEqual(resolution.recommendedAnchorMode, .laserInside)

        var coordinator = RealtimeTurnLayoutCoordinator()
        coordinator.beginTurn(utterance: "把通径公式和定义写在这个圈里", sceneKey: "slide:1", activeLaserBox: blankLaserBox)

        var avoidRects: [CGRect] = [CGRect(x: 540, y: 160, width: 410, height: 320)]
        let baseCtx1 = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: blankLaserBox,
            suggestedWriteZoneInViewport: resolution.suggestedWriteZone,
            avoidRects: avoidRects,
            preferredBlankZones: [CGRect(x: 80, y: 420, width: 340, height: 200)],
            laserPreferredAnchorMode: resolution.recommendedAnchorMode,
            safeContentBounds: safeHTML
        )

        let line1Strokes = coordinator.synthesizeNext(
            action: .writeInk(WriteInkCommand(text: "通径长 |AB| = 2b²/a", anchorMode: .laserInside, fontSizePt: 26)),
            baseContext: baseCtx1,
            sceneKey: "slide:1"
        )
        let rect1 = line1Strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(rect1.isEmpty)
        XCTAssertLessThanOrEqual(rect1.maxY, bottomNavLimitY + 2, "第一行不得越过底部导航安全界")
        avoidRects.append(rect1)

        var baseCtx2 = baseCtx1
        baseCtx2.avoidRects = avoidRects
        let line2Strokes = coordinator.synthesizeNext(
            action: .writeInk(WriteInkCommand(text: "通径：过焦点的弦中，垂直长轴的弦长", anchorMode: .laserInside, fontSizePt: 24)),
            baseContext: baseCtx2,
            sceneKey: "slide:1"
        )
        let rect2 = line2Strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(rect2.isEmpty)
        XCTAssertGreaterThanOrEqual(rect2.minY, rect1.maxY - 2, "第二段必须紧跟在第一段下方顺排，不得叠字")
        XCTAssertFalse(rect1.intersects(rect2), "连续书写两段之间绝不重叠")
        XCTAssertLessThanOrEqual(rect2.maxY, bottomNavLimitY + 2, "第二段绝对禁止掉到 y > 0.84 的「上一题/下一题」按钮带上")
        XCTAssertGreaterThanOrEqual(rect2.minX, blankLaserBox.minX - 4, "第二段应保持在同一激光目标区内排布")
        XCTAssertLessThanOrEqual(rect2.maxX, blankLaserBox.maxX + 10, "第二段应按圈宽自动换行约束在目标区内")

        // 即使模型显式给出落在底部按钮带或极左/极右边缘的危险锚点，也必须被严格钳制在 x ∈ [0.04, 0.94]、y ∈ [0.06, 0.84] 安全区内
        let dangerousBottomStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(
                text: "补充说明",
                anchor: RealtimeNormPoint(x: 0.40, y: 0.90),
                anchorMode: .viewport,
                fontSizePt: 24
            )),
            context: baseCtx2
        )
        let dangerousRect = dangerousBottomStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(dangerousRect.maxY, bottomNavLimitY + 2, "显式落在底部按钮带的 write_ink 也必须被安全边界钳制")

        let defaultCtx = StrokeSynthesisAnchorContext(viewportBounds: viewport)
        let edgeLeftStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "边界", anchor: RealtimeNormPoint(x: 0.005, y: 0.01), anchorMode: .viewport, fontSizePt: 24)),
            context: defaultCtx
        )
        let edgeLeftRect = edgeLeftStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThanOrEqual(edgeLeftRect.minX, viewport.width * 0.04 - 1.5, "左边缘落笔必须收紧在 x >= 0.04 内防边缘裁切")
        XCTAssertGreaterThanOrEqual(edgeLeftRect.minY, viewport.height * 0.06 - 1.5, "顶部落笔必须收紧在 y >= 0.06 内")

        let edgeRightStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "右边缘测试", anchor: RealtimeNormPoint(x: 0.97, y: 0.50), anchorMode: .viewport, fontSizePt: 24)),
            context: defaultCtx
        )
        let edgeRightRect = edgeRightStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(edgeRightRect.maxX, viewport.width * 0.94 + 2.0, "右边缘落笔必须收紧在 x <= 0.94 内防边缘裁切消失")

        let edgeShapeStrokes = StrokeSynthesizer.synthesize(
            action: .drawShape(DrawShapeCommand(kind: .circle, center: RealtimeNormPoint(x: 0.98, y: 0.92), radius: 0.06)),
            context: defaultCtx
        )
        let edgeShapeRect = edgeShapeStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(edgeShapeRect.maxX, viewport.width * 0.94 + 2.0, "边缘绘图必须收紧在 x <= 0.94 内")
        XCTAssertLessThanOrEqual(edgeShapeRect.maxY, viewport.height * 0.84 + 2.0, "边缘绘图必须收紧在 y <= 0.84 内")
    }

    func testGroupedShapesRelocateTogetherAvoidingExistingDiagramAndPreservingRelativeGeometry() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 模拟录屏 00:08–00:11：HTML 右侧已有椭圆 SVG 配图，左下角有大片空白区
        let existingEllipseSVG = CGRect(x: 520, y: 180, width: 420, height: 280)
        let blankLowerLeft = CGRect(x: 60, y: 380, width: 420, height: 250)

        let baseCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: [existingEllipseSVG],
            preferredBlankZones: [blankLowerLeft],
            safeContentBounds: safeHTML
        )

        // 模型把新椭圆、通径红弦和焦点标注画在了原有 SVG 坐标上（x: 0.72, y: 0.42）
        let ellipseAction = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .ellipse,
            center: RealtimeNormPoint(x: 0.72, y: 0.42),
            rx: 0.14,
            ry: 0.09,
            colorHex: "#1E4FB8"
        ))
        let chordAction = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .line,
            points: [RealtimeNormPoint(x: 0.80, y: 0.35), RealtimeNormPoint(x: 0.80, y: 0.49)],
            colorHex: "#E0453A"
        ))
        let focusLabelAction = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: "F_2",
            anchor: RealtimeNormPoint(x: 0.81, y: 0.43),
            anchorMode: .viewport,
            colorHex: "#E0453A",
            fontSizePt: 20
        ))

        // 1) 流式轮次协调器（模拟真实 SSE 逐行到达）
        var coordinator = RealtimeTurnLayoutCoordinator()
        coordinator.beginTurn(utterance: "画一个椭圆并标出通径", sceneKey: "slide:1", activeLaserBox: nil)

        let sEllipse = coordinator.synthesizeNext(action: ellipseAction, baseContext: baseCtx, sceneKey: "slide:1")
        let sChord = coordinator.synthesizeNext(action: chordAction, baseContext: baseCtx, sceneKey: "slide:1")
        let sLabel = coordinator.synthesizeNext(action: focusLabelAction, baseContext: baseCtx, sceneKey: "slide:1")

        let rEllipse = sEllipse.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let rChord = sChord.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let rLabel = sLabel.reduce(CGRect.null) { $0.union($1.boundingRect) }

        // 整体必须避开原有 HTML 椭圆 SVG
        let ellipseOverlap = rEllipse.intersection(existingEllipseSVG)
        let ellipseOverlapArea = (ellipseOverlap.isNull || ellipseOverlap.isEmpty) ? 0 : ellipseOverlap.width * ellipseOverlap.height
        XCTAssertLessThan(ellipseOverlapArea / max(rEllipse.width * rEllipse.height, 1), 0.05, "新画椭圆严禁叠画在既有 HTML SVG 配图上")
        XCTAssertLessThanOrEqual(rEllipse.maxY, safeHTML.maxY + 2)

        // 通径弦与焦点标注必须随椭圆一起刚体平移，严格保持相对几何位置不拆散！
        let expectedChordOffsetX = (0.80 - 0.72) * viewport.width
        let actualChordOffsetX = rChord.midX - rEllipse.midX
        XCTAssertEqual(actualChordOffsetX, expectedChordOffsetX, accuracy: 2.0, "通径弦相对椭圆中心的水平偏移必须完全保持不变")
        XCTAssertEqual(rChord.midY, rEllipse.midY, accuracy: 2.0, "通径弦相对椭圆中心的垂直位置必须完全保持不变")
        XCTAssertTrue(rEllipse.insetBy(dx: -45, dy: -45).intersects(rLabel), "焦点标注 F_2 必须紧随椭圆一起平移到空白区，绝不滞留原图")

        // 2) 若用户明确说「在原图上标出通径」，则允许留在原图位置标注
        var overlayCoord = RealtimeTurnLayoutCoordinator()
        overlayCoord.beginTurn(utterance: "直接在原图上标出通径", sceneKey: "slide:1", activeLaserBox: nil)
        let overlayChord = overlayCoord.synthesizeNext(action: chordAction, baseContext: baseCtx, sceneKey: "slide:1")
        let rOverlay = overlayChord.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(rOverlay.midX, 0.80 * viewport.width, accuracy: 2.0, "用户明确要求在原图上标注时应尊重原图坐标")

        // 3) 批量 synthesizeGroup 接口验证
        let batchStrokes = StrokeSynthesizer.synthesizeGroup(
            actions: [ellipseAction, chordAction, focusLabelAction],
            context: baseCtx
        )
        let batchUnion = batchStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let batchOv = batchUnion.intersection(existingEllipseSVG)
        let batchOvArea = (batchOv.isNull || batchOv.isEmpty) ? 0 : batchOv.width * batchOv.height
        XCTAssertLessThan(batchOvArea / max(batchUnion.width * batchUnion.height, 1), 0.05, "synthesizeGroup 批量合成也必须整体避开已有配图")

        // 4) 第 2+ 个并入 activeGeometryGroup 的贴边图元、allowOverlay、highlighter polyline 与居中窄纸面（A4）硬边界防裁切验证
        var edgeGroupCoord = RealtimeTurnLayoutCoordinator()
        edgeGroupCoord.beginTurn(utterance: "画一个椭圆和右侧准线", sceneKey: "slide:edge", activeLaserBox: nil)
        let edgeCtx = StrokeSynthesisAnchorContext(viewportBounds: viewport, safeContentBounds: safeHTML)
        // 首个椭圆紧贴右安全界 x ≈ 0.94
        let rightEllipse = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .ellipse,
            center: RealtimeNormPoint(x: 0.84, y: 0.45),
            rx: 0.09,
            ry: 0.08
        ))
        // 第 2 个并入同组的右侧准线在 x = 0.99（若无安全区钳制会越界到 x > 0.94 甚至 > 1.0 被裁切消失）
        let rightDirectrix = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .line,
            points: [RealtimeNormPoint(x: 0.99, y: 0.35), RealtimeNormPoint(x: 0.99, y: 0.55)]
        ))
        _ = edgeGroupCoord.synthesizeNext(action: rightEllipse, baseContext: edgeCtx, sceneKey: "slide:edge")
        let sDirectrix = edgeGroupCoord.synthesizeNext(action: rightDirectrix, baseContext: edgeCtx, sceneKey: "slide:edge")
        let rDirectrix = sDirectrix.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(rDirectrix.maxX, safeHTML.maxX + 1.5, "第 2+ 个并入同组的贴边图元也必须钳制在 safeBounds 内，绝不越界被裁切")

        // 显式原图覆盖、荧光笔路径与 laserCenter 均须保底钳制在视口内缩 10pt 内
        var overlayEdgeCoord = RealtimeTurnLayoutCoordinator()
        overlayEdgeCoord.beginTurn(utterance: "在原图上画一条线", sceneKey: "slide:edge2", activeLaserBox: nil)
        let extremeOverlayLine = overlayEdgeCoord.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .line, points: [RealtimeNormPoint(x: 0.998, y: 0.995), RealtimeNormPoint(x: 1.0, y: 0.999)])),
            baseContext: edgeCtx,
            sceneKey: "slide:edge2"
        )
        let rExtremeOverlay = extremeOverlayLine.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(rExtremeOverlay.maxX, viewport.maxX - 9.5, "allowOverlay 图元不得越出视口右缘被 clipsToBounds 裁没")
        XCTAssertLessThanOrEqual(rExtremeOverlay.maxY, viewport.maxY - 9.5, "allowOverlay 图元不得越出视口下缘")

        let extremeHighlighter = StrokeSynthesizer.synthesize(
            action: .drawPolyline(DrawPolylineCommand(
                points: [RealtimeNormPoint(x: 0.001, y: 0.5), RealtimeNormPoint(x: 0.999, y: 0.5)],
                tool: .highlighter
            )),
            context: edgeCtx
        )
        let rHL = extremeHighlighter.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThanOrEqual(rHL.minX, viewport.minX + 9.5, "荧光笔路径左缘须保底钳制在视口内")
        XCTAssertLessThanOrEqual(rHL.maxX, viewport.maxX - 9.5, "荧光笔路径右缘须保底钳制在视口内")

        let laserEdgeBox = CGRect(x: viewport.maxX - 12, y: viewport.maxY - 12, width: 12, height: 12)
        let laserCenterCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: laserEdgeBox,
            safeContentBounds: safeHTML
        )
        let laserCenterStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "A = 1", anchorMode: .laserCenter, fontSizePt: 24)),
            context: laserCenterCtx
        )
        let rLC = laserCenterStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThanOrEqual(rLC.maxX, viewport.maxX - 9.5, "laserCenter 贴边书写也须保底留在视口内防被裁没")
        XCTAssertLessThanOrEqual(rLC.maxY, viewport.maxY - 9.5)

        // 横屏居中 A4 窄纸面安全区：落在纸面外桌面区域的写入必须自动收束进真实可见纸面内部
        let centeredA4Paper = CGRect(x: 240, y: 0, width: 544, height: 768)
        let paperSafe = StrokeSynthesisAnchorContext.defaultSafeBounds(in: centeredA4Paper)
        let paperCtx = StrokeSynthesisAnchorContext(viewportBounds: viewport, safeContentBounds: paperSafe)
        let offPaperWrite = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(text: "桌面边缘测试", anchor: RealtimeNormPoint(x: 0.92, y: 0.40), anchorMode: .viewport, fontSizePt: 24)),
            context: paperCtx
        )
        let rOffPaper = offPaperWrite.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThanOrEqual(rOffPaper.minX, centeredA4Paper.minX, "纸张模式落笔不得落到纸面左侧桌面外")
        XCTAssertLessThanOrEqual(rOffPaper.maxX, centeredA4Paper.maxX, "纸张模式落笔不得落到纸面右侧桌面外被 pageCanvas 裁没")
    }

    func testCJKSingleLineMedialAxisSkeletonQualityCachePerformanceAndVisualPNG() throws {
        // 1) 验证 "2b²/a" 与 "x²/a²" 现在也能自动解析为上下分式（零原始斜杠泄漏）
        let parsedFormula = MathInkParser.parse("通径长 |AB| = 2b²/a")
        let hasStackedFraction = parsedFormula.contains { node in
            if case .fraction = node { return true }
            return false
        }
        XCTAssertTrue(hasStackedFraction, "2b²/a 必须自动解析为标准上下分式节点")

        // 2) 验证 CJK 单线骨架提取非空、单线路径合理、缓存加速显著
        let sampleChars = Array("通径长过焦点的弦中垂直轴椭圆抛物线准离心率解析几何")
        CJKSkeletonGlyphEngine.shared.clearCache()

        let coldStart = CFAbsoluteTimeGetCurrent()
        for ch in sampleChars {
            let strokes = CJKSkeletonGlyphEngine.shared.normalizedStrokes(for: ch)
            XCTAssertFalse(strokes.isEmpty, "汉字「\(ch)」骨架提取不得为空")
            // 单线中轴每个汉字通常在 2~24 笔之间（远小于碎裂像素点且不为闭合空心双轮廓大圈）
            XCTAssertLessThanOrEqual(strokes.count, 32, "汉字「\(ch)」笔画不应过度碎裂")
        }
        let coldElapsedMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000.0
        XCTAssertEqual(CJKSkeletonGlyphEngine.shared.cachedGlyphCount, sampleChars.count)

        let warmStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20 {
            for ch in sampleChars {
                _ = CJKSkeletonGlyphEngine.shared.normalizedStrokes(for: ch)
            }
        }
        let warmElapsedMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000.0
        let warmPerCharUs = (warmElapsedMs * 1000.0) / Double(sampleChars.count * 20)
        XCTAssertLessThan(warmPerCharUs, 200.0, "缓存命中提取单字应为微秒级（实际 \(warmPerCharUs) µs）")
        print(String(format: "[CJK Skeleton Perf] cold_total=%.2fms (%.2fms/char), warm=%.2fµs/char",
                     coldElapsedMs, coldElapsedMs / Double(sampleChars.count), warmPerCharUs))

        // 3) 真实渲染高分辨率白底 PNG 到临时目录（或环境变量 INKBRIDGE_CJK_VERIFY_DIR）供肉眼视觉验收
        let outDirPath = ProcessInfo.processInfo.environment["INKBRIDGE_CJK_VERIFY_DIR"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("inkbridge-cjk-verify", isDirectory: true).path
        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let outURL = outDir.appendingPathComponent("cjk_verify.png")

        let canvasW = 1400
        let canvasH = 1040
        let scale: CGFloat = 2.0
        let pixW = Int(CGFloat(canvasW) * scale)
        let pixH = Int(CGFloat(canvasH) * scale)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let cg = try XCTUnwrap(CGContext(
            data: nil,
            width: pixW,
            height: pixH,
            bitsPerComponent: 8,
            bytesPerRow: pixW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // 翻转到与 UIKit / StrokeSynthesizer 一致的左上角坐标系
        cg.translateBy(x: 0, y: CGFloat(pixH))
        cg.scaleBy(x: scale, y: -scale)

        // 纯白纸底 + 淡网格线
        cg.setFillColor(red: 0.992, green: 0.990, blue: 0.984, alpha: 1.0)
        cg.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        cg.setStrokeColor(red: 0.91, green: 0.92, blue: 0.94, alpha: 1.0)
        cg.setLineWidth(0.6)
        for gx in stride(from: 40, to: canvasW, by: 40) {
            cg.move(to: CGPoint(x: gx, y: 0)); cg.addLine(to: CGPoint(x: gx, y: canvasH))
        }
        for gy in stride(from: 40, to: canvasH, by: 40) {
            cg.move(to: CGPoint(x: 0, y: gy)); cg.addLine(to: CGPoint(x: canvasW, y: gy))
        }
        cg.strokePath()

        let vp = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)
        let baseCtx = StrokeSynthesisAnchorContext(
            viewportBounds: vp,
            safeContentBounds: vp.insetBy(dx: 24, dy: 24)
        )

        let samples: [(text: String, y: Double, size: Double, color: String)] = [
            ("通径长 |AB| = 2b²/a", 0.05, 34, "#1E4FB8"),
            ("通径：过焦点的弦中，垂直长轴的弦长", 0.17, 30, "#1C1E22"),
            ("椭圆 抛物线 焦点 准线 离心率 解析几何", 0.28, 32, "#1E4FB8"),
            ("过焦点垂直长轴（24pt小字验证）", 0.39, 24, "#1C1E22"),
            ("解：x²/a² + y²/b² = 1，c = \\sqrt{a² - b²}，e = c/a ∈ (0, 1)", 0.48, 28, "#1E4FB8"),
            ("对称轴 渐近线 切线方程 向量内积 充要条件 导数单调性", 0.61, 28, "#2E6F40")
        ]

        var allRenderedStrokes: [SynthesizedStroke] = []
        for s in samples {
            let st = StrokeSynthesizer.synthesize(
                action: .writeInk(WriteInkCommand(
                    text: s.text,
                    anchor: RealtimeNormPoint(x: 0.04, y: s.y),
                    anchorMode: .viewport,
                    colorHex: s.color,
                    fontSizePt: s.size
                )),
                context: baseCtx
            )
            allRenderedStrokes.append(contentsOf: st)
        }

        // 底部左侧再渲染一个真实模拟的红圈 laser_inside 连续两行自动换行演示框
        let demoLaserBox = CGRect(x: 60, y: 740, width: 380, height: 220)
        cg.saveGState()
        cg.setStrokeColor(red: 0.92, green: 0.22, blue: 0.18, alpha: 0.85)
        cg.setLineWidth(2.4)
        cg.setLineDash(phase: 0, lengths: [8, 5])
        cg.strokeEllipse(in: demoLaserBox)
        cg.restoreGState()

        let demoRes = LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: demoLaserBox,
            viewportBounds: vp,
            safeBounds: vp.insetBy(dx: 24, dy: 24),
            occupiedRects: []
        )
        var demoCoord = RealtimeTurnLayoutCoordinator()
        demoCoord.beginTurn(utterance: "写在这个圈里", sceneKey: "verify", activeLaserBox: demoLaserBox)
        let demoCtx = StrokeSynthesisAnchorContext(
            viewportBounds: vp,
            laserBoxInViewport: demoLaserBox,
            suggestedWriteZoneInViewport: demoRes.suggestedWriteZone,
            laserPreferredAnchorMode: demoRes.recommendedAnchorMode,
            safeContentBounds: vp.insetBy(dx: 24, dy: 24)
        )
        let d1 = demoCoord.synthesizeNext(
            action: .writeInk(WriteInkCommand(text: "通径长 |AB| = 2b²/a", anchorMode: .laserRight, colorHex: "#1E4FB8", fontSizePt: 26)),
            baseContext: demoCtx,
            sceneKey: "verify"
        )
        var demoCtx2 = demoCtx
        demoCtx2.avoidRects = [d1.reduce(CGRect.null) { $0.union($1.boundingRect) }]
        let d2 = demoCoord.synthesizeNext(
            action: .writeInk(WriteInkCommand(text: "通径：过焦点的弦中，垂直长轴的弦长", anchorMode: .laserRight, colorHex: "#1C1E22", fontSizePt: 22)),
            baseContext: demoCtx2,
            sceneKey: "verify"
        )
        allRenderedStrokes.append(contentsOf: d1)
        allRenderedStrokes.append(contentsOf: d2)

        // 底部右侧放大 2.2x 细节展示关键复杂字（通 径 椭 圆 焦 垂 离 率 解）
        let detailText = "通径椭圆焦垂离率解"
        let detailStrokes = StrokeSynthesizer.synthesize(
            action: .writeInk(WriteInkCommand(
                text: detailText,
                anchor: RealtimeNormPoint(x: 0.38, y: 0.78),
                anchorMode: .viewport,
                colorHex: "#1C1E22",
                fontSizePt: 58
            )),
            context: baseCtx
        )
        allRenderedStrokes.append(contentsOf: detailStrokes)

        // 严格按 PencilKit 圆形笔触逐笔绘制所有 SynthesizedStroke
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        for stroke in allRenderedStrokes where !stroke.points.isEmpty {
            let rgb = Self.parseHexRGB(stroke.colorHex)
            cg.setStrokeColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: stroke.opacity)
            cg.setFillColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: stroke.opacity)
            if stroke.points.count == 1 {
                let pt = stroke.points[0]
                let r = max(pt.size.width * 0.5, 0.8)
                cg.fillEllipse(in: CGRect(x: pt.location.x - r, y: pt.location.y - r, width: r * 2, height: r * 2))
            } else {
                for i in 1..<stroke.points.count {
                    let a = stroke.points[i - 1], b = stroke.points[i]
                    cg.setLineWidth(max(0.8, (a.size.width + b.size.width) * 0.5))
                    cg.beginPath()
                    cg.move(to: a.location)
                    cg.addLine(to: b.location)
                    cg.strokePath()
                }
            }
        }

        let image = try XCTUnwrap(cg.makeImage())
        try Self.writePNG(image, to: outURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
    }

    // MARK: 13. 双曲线/圆锥曲线坐标系原生支持、空白红圈居中构图与跨轮「补画坐标轴」原位对齐回归测试

    func testConicPlotsNativeHyperbolaEllipseParabolaCircleAndImplicitEquations() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let ctx = StrokeSynthesisAnchorContext(viewportBounds: viewport)

        // 1) NDJSON 解析标准双曲线 conics + draw_shape(kind="hyperbola") 自动升级为带坐标轴的 draw_axes_plot
        var parser = RealtimeNDJSONActionParser()
        let stream = """
        {"tool":"draw_axes_plot","bounds":{"x":580,"y":340,"w":340,"h":220},"anchor_mode":"laser_inside","x_range":[-5,5],"y_range":[-4,4],"conics":[{"kind":"hyperbola","a":1.6,"b":1.2,"show_asymptotes":true,"show_foci":true,"color":"#1E78FF","label":"x^2/a^2 - y^2/b^2 = 1"}]}
        {"tool":"draw_shape","kind":"hyperbola","center":{"x":750,"y":450},"color":"#1E78FF"}
        {"tool":"draw_axes_plot","bounds":{"x":560,"y":320,"w":340,"h":240},"x_range":[-5,5],"y_range":[-5,5],"curves":[{"expr":"x^2/4 - y^2/4 = 1","color":"#1E78FF"}]}
        """
        let items = parser.feed(stream)
        XCTAssertEqual(items.count, 3)

        guard case .drawAxesPlot(let conicCmd)? = items[0].action else {
            return XCTFail("第 1 条应解析为 draw_axes_plot")
        }
        XCTAssertEqual(conicCmd.anchorMode, .laserInside)
        XCTAssertEqual(conicCmd.conics.count, 1)
        XCTAssertEqual(conicCmd.conics[0].kind, .hyperbola)
        XCTAssertTrue(conicCmd.conics[0].showAsymptotes)
        XCTAssertTrue(conicCmd.conics[0].showFoci)

        let conicStrokes = StrokeSynthesizer.synthesize(action: .drawAxesPlot(conicCmd), context: ctx)
        let plotRect = conicCmd.bounds.toRect(in: viewport)
        // 验证含黑色坐标轴箭头（isSnappedShape）、蓝色左右双支、灰色虚线渐近线与红色焦点
        let blackSnappedAxes = conicStrokes.filter { $0.isSnappedShape && $0.colorHex == "#1C1E22" }
        XCTAssertEqual(blackSnappedAxes.count, 2, "必须包含完整的 x 轴与 y 轴箭头")
        let blueBranches = conicStrokes.filter { $0.colorHex == "#1E78FF" && $0.points.count >= 40 }
        XCTAssertEqual(blueBranches.count, 2, "左右支双曲线应生成 2 条连续光滑分支（顶点无断口）")
        XCTAssertTrue(blueBranches.contains { $0.boundingRect.maxX < plotRect.midX }, "应包含左侧双曲线分支")
        XCTAssertTrue(blueBranches.contains { $0.boundingRect.minX > plotRect.midX }, "应包含右侧双曲线分支")
        let dashedAsymptotes = conicStrokes.filter { $0.colorHex == "#7B8794" }
        XCTAssertGreaterThanOrEqual(dashedAsymptotes.count, 4, "启用 showAsymptotes 时应生成虚线渐近线")
        let fociStrokes = conicStrokes.filter { $0.colorHex == "#E0453A" }
        XCTAssertGreaterThanOrEqual(fociStrokes.count, 2, "启用 showFoci 时应标注焦点 F1/F2")

        // 2) draw_shape(kind="hyperbola") 自动升级为带坐标轴的 draw_axes_plot，绝不再画出光秃秃无轴双曲线
        if case .drawAxesPlot(let upgraded)? = items[1].action {
            XCTAssertEqual(upgraded.conics.first?.kind, .hyperbola)
            let upgradedStrokes = StrokeSynthesizer.synthesize(action: .drawAxesPlot(upgraded), context: ctx)
            XCTAssertEqual(upgradedStrokes.filter { $0.isSnappedShape && $0.colorHex == "#1C1E22" }.count, 2)
        } else {
            XCTFail("draw_shape(kind=hyperbola) 应自动升级为带坐标轴的 draw_axes_plot")
        }

        // 3) 隐式方程曲线 curves:[{expr:"x^2/4 - y^2/4 = 1"}] 也自动渲染左右双支 + 坐标轴
        if case .drawAxesPlot(let implicitCmd)? = items[2].action {
            let implicitStrokes = StrokeSynthesizer.synthesize(action: .drawAxesPlot(implicitCmd), context: ctx)
            let implicitBlue = implicitStrokes.filter { $0.colorHex == "#1E78FF" && $0.points.count >= 40 }
            XCTAssertEqual(implicitBlue.count, 2, "隐式方程 x^2/4 - y^2/4 = 1 必须渲染出左右双支")
        } else {
            XCTFail("第 3 条应解析为 draw_axes_plot")
        }

        // 4) 验证上下双曲线、椭圆、抛物线（y^2=4x）、圆与 ± 双支显式表达式均可完整合成
        let extraConics: [PlotConicSpec] = [
            PlotConicSpec(kind: .hyperbolaVertical, a: 1.5, b: 1.2, showAsymptotes: true),
            PlotConicSpec(kind: .ellipse, a: 3.0, b: 2.0, showFoci: true),
            PlotConicSpec(kind: .parabola, orientation: "right", p: 2.0, showFoci: true),
            PlotConicSpec(kind: .circle, a: 2.5)
        ]
        for conic in extraConics {
            let st = StrokeSynthesizer.synthesize(
                action: .drawAxesPlot(DrawAxesPlotCommand(
                    bounds: RealtimeNormRect(x: 0.50, y: 0.25, width: 0.36, height: 0.36),
                    conics: [conic]
                )),
                context: ctx
            )
            XCTAssertGreaterThanOrEqual(st.count, 10, "圆锥曲线 \(conic.kind.rawValue) 必须完整渲染坐标轴与曲线")
        }

        let pmStrokes = StrokeSynthesizer.synthesize(
            action: .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.50, y: 0.25, width: 0.36, height: 0.36),
                curves: [PlotCurveSpec(expr: "y = ±sqrt(x^2 - 1)", colorHex: "#1E78FF")]
            )),
            context: ctx
        )
        XCTAssertGreaterThanOrEqual(pmStrokes.filter { $0.colorHex == "#1E78FF" }.count, 4, "y = ±sqrt(x^2 - 1) 应展开为上下左右完整分支")

        // 5) 提示词规范核查
        let sysPrompt = RealtimeToolSchemaRegistry.systemInstruction(includeCoursewareTools: false)
        XCTAssertTrue(sysPrompt.contains("draw_axes_plot"))
        XCTAssertTrue(sysPrompt.contains("双曲线"))
        XCTAssertTrue(sysPrompt.contains("last_ai_figure_box_1000"))
    }

    func testRecordedVideoTurn1AndTurn2HyperbolaLaserInsideAndFollowUpAxesSupplementation() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 严格复现录屏 v_220635.mp4 页面版面：左侧/中部 5 张课时卡片（x≈11%..58%, y≈43%..58%）+ 右侧空白区（x≈59%..96%, y≈34%..61%）
        let middleCards = CGRect(x: 112, y: 330, width: 482, height: 118)
        let topHero = CGRect(x: 112, y: 80, width: 820, height: 210)
        let bottomSection = CGRect(x: 112, y: 485, width: 820, height: 180)
        let htmlOccupied = [topHero, middleCards, bottomSection]
        let rightBlankZone = CGRect(x: 605, y: 270, width: 350, height: 195)

        // ========== Turn 1（复现 00:00–00:13）：右侧大片空白红圈 x≈57%..96%, y≈35%..60% 画双曲线 ==========
        let redLaserCircle = CGRect(x: 584, y: 269, width: 399, height: 192)
        XCTAssertTrue(LaserWriteZoneResolver.hasInsideLaserVoiceIntent("在我画的地方画双曲线"))

        let laserRes = LaserWriteZoneResolver.resolve(
            gestureKind: .circle,
            rawLaserBox: redLaserCircle,
            viewportBounds: viewport,
            safeBounds: safeHTML,
            occupiedRects: htmlOccupied,
            pixelNonBlankRatio: 0.01,
            utteranceHint: "在我画的地方画双曲线"
        )
        XCTAssertTrue(laserRes.isBlankTarget, "右侧空白红圈必须判定为空白目标区")
        XCTAssertEqual(laserRes.recommendedAnchorMode, .laserInside)

        var turn1Coord = RealtimeTurnLayoutCoordinator()
        turn1Coord.beginTurn(utterance: "在我画的地方画双曲线", sceneKey: "slide:1", activeLaserBox: redLaserCircle)
        let turn1Ctx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: redLaserCircle,
            suggestedWriteZoneInViewport: laserRes.suggestedWriteZone,
            avoidRects: htmlOccupied,
            preferredBlankZones: [rightBlankZone],
            laserPreferredAnchorMode: laserRes.recommendedAnchorMode,
            safeContentBounds: safeHTML
        )

        // 即使模型给的 bounds 偏小偏右（0.78..0.92），laser_inside 也必须将其精准居中并饱满适配在红圈内接安全框内，且自带完整坐标轴！
        let turn1Action = RealtimeCanvasAction.drawAxesPlot(DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.78, y: 0.44, width: 0.14, height: 0.11),
            xMin: -5,
            xMax: 5,
            yMin: -4,
            yMax: 4,
            conics: [PlotConicSpec(kind: .hyperbola, a: 1.6, b: 1.2, showAsymptotes: true, colorHex: "#1E78FF")],
            anchorMode: .laserInside
        ))
        let turn1Strokes = turn1Coord.synthesizeNext(action: turn1Action, baseContext: turn1Ctx, sceneKey: "slide:1")
        let turn1Union = turn1Strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(turn1Union.isEmpty)
        // 精准居中于红圈安全框，绝不偏小偏右，绝不被 avoidRects 踢出红圈
        XCTAssertEqual(turn1Union.midX, laserRes.suggestedWriteZone.midX, accuracy: 6.0, "Turn 1 双曲线坐标系必须居中对齐红圈中心 X")
        XCTAssertEqual(turn1Union.midY, laserRes.suggestedWriteZone.midY, accuracy: 6.0, "Turn 1 双曲线坐标系必须居中对齐红圈中心 Y")
        XCTAssertGreaterThanOrEqual(turn1Union.width, laserRes.suggestedWriteZone.width * 0.72, "Turn 1 图形尺寸须合理适配红圈宽度，不得缩成一团")
        XCTAssertFalse(turn1Union.intersects(middleCards), "Turn 1 图形绝不可压到中间课件卡片")
        XCTAssertEqual(turn1Strokes.filter { $0.isSnappedShape && $0.colorHex == "#1C1E22" }.count, 2, "Turn 1 必须一次性自带完整 x/y 坐标轴")
        XCTAssertEqual(turn1Strokes.filter { $0.colorHex == "#1E78FF" && $0.points.count >= 40 }.count, 2, "Turn 1 必须包含双曲线左右双支")

        // 同时验证 draw_shape 在空白红圈内即使模型给错坐标也能精准居中适配、不被 avoidRects 踢出红圈
        var shapeLaserCoord = RealtimeTurnLayoutCoordinator()
        shapeLaserCoord.beginTurn(utterance: "在红圈里画一个圆", sceneKey: "slide:1", activeLaserBox: redLaserCircle)
        let circleInLaser = shapeLaserCoord.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .circle, center: RealtimeNormPoint(x: 0.25, y: 0.25), radius: 0.04)),
            baseContext: turn1Ctx,
            sceneKey: "slide:1"
        )
        let circleLaserBox = circleInLaser.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(circleLaserBox.midX, laserRes.suggestedWriteZone.midX, accuracy: 4.0, "draw_shape 在 laser_inside 下必须居中适配在红圈内")
        XCTAssertEqual(circleLaserBox.midY, laserRes.suggestedWriteZone.midY, accuracy: 4.0)
        XCTAssertGreaterThanOrEqual(circleLaserBox.height, laserRes.suggestedWriteZone.height * 0.65, "偏小的封闭图形在红圈内应适度放大适配")

        // ========== Turn 2（精确复现 00:12–00:20 灾难场景）：首轮仅画了两条蓝色双曲线，14 秒后红圈过期，追问「补上坐标轴 / 坐标轴呢？」 ==========
        var twoTurnCoord = RealtimeTurnLayoutCoordinator()
        twoTurnCoord.beginTurn(utterance: "在我画的地方画双曲线", sceneKey: "slide:rec", activeLaserBox: nil)
        let leftArcCmd = RealtimeCanvasAction.drawPolyline(DrawPolylineCommand(
            points: [
                RealtimeNormPoint(x: 0.805, y: 0.452),
                RealtimeNormPoint(x: 0.822, y: 0.485),
                RealtimeNormPoint(x: 0.826, y: 0.514),
                RealtimeNormPoint(x: 0.822, y: 0.544),
                RealtimeNormPoint(x: 0.805, y: 0.575)
            ],
            colorHex: "#1E78FF"
        ))
        let rightArcCmd = RealtimeCanvasAction.drawPolyline(DrawPolylineCommand(
            points: [
                RealtimeNormPoint(x: 0.888, y: 0.452),
                RealtimeNormPoint(x: 0.870, y: 0.485),
                RealtimeNormPoint(x: 0.866, y: 0.514),
                RealtimeNormPoint(x: 0.870, y: 0.544),
                RealtimeNormPoint(x: 0.888, y: 0.575)
            ],
            colorHex: "#1E78FF"
        ))
        let bareCtx1 = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: htmlOccupied,
            preferredBlankZones: [rightBlankZone],
            safeContentBounds: safeHTML
        )
        let sLeft = twoTurnCoord.synthesizeNext(action: leftArcCmd, baseContext: bareCtx1, sceneKey: "slide:rec")
        let sRight = twoTurnCoord.synthesizeNext(action: rightArcCmd, baseContext: bareCtx1, sceneKey: "slide:rec")
        let hyperbolaRect = (sLeft + sRight).reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThan(hyperbolaRect.midX, viewport.width * 0.78, "首轮两条双曲线落在右侧空白区")

        // 核验跨轮图元记忆已精确捕获双曲线联合包围盒与上下文提示
        let mem = try XCTUnwrap(twoTurnCoord.recentAIFigure(for: "slide:rec"))
        XCTAssertEqual(mem.boundsInViewport.midX, hyperbolaRect.midX, accuracy: 1.5)
        XCTAssertEqual(mem.boundsInViewport.midY, hyperbolaRect.midY, accuracy: 1.5)
        XCTAssertTrue(mem.promptContextSnippet.contains("last_ai_figure_box_1000"))

        // 场景 2A：用户追问「把坐标轴补上」，激光已过期（laserBox == nil），且 avoidRects 里包含了首轮双曲线笔迹；
        // 更极端地假设模型给错坐标到屏幕正中 x=0.45（直接盖在中间卡片上）！
        var coord2A = twoTurnCoord
        coord2A.beginTurn(utterance: "把坐标轴补上", sceneKey: "slide:rec", activeLaserBox: nil)
        let turn2CtxWithHyperbolaInAvoid = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            laserBoxInViewport: nil,
            avoidRects: [
                sLeft.reduce(CGRect.null) { $0.union($1.boundingRect) },
                sRight.reduce(CGRect.null) { $0.union($1.boundingRect) }
            ] + htmlOccupied,
            preferredBlankZones: [rightBlankZone],
            safeContentBounds: safeHTML
        )
        let wrongCenterPlot = RealtimeCanvasAction.drawAxesPlot(DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.40, y: 0.40, width: 0.18, height: 0.18),
            xMin: -5,
            xMax: 5,
            yMin: -4,
            yMax: 4,
            curves: []
        ))
        let plotAxesStrokes = coord2A.synthesizeNext(
            action: wrongCenterPlot,
            baseContext: turn2CtxWithHyperbolaInAvoid,
            sceneKey: "slide:rec"
        )
        let plotAxesUnion = plotAxesStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(plotAxesUnion.midX, hyperbolaRect.midX, accuracy: 3.0, "即使模型给错坐标到屏幕正中 x=0.45，补画坐标轴也必须精准对齐右侧双曲线中心 X")
        XCTAssertEqual(plotAxesUnion.midY, hyperbolaRect.midY, accuracy: 3.0, "补画坐标轴必须精准对齐右侧双曲线中心 Y")
        XCTAssertGreaterThan(plotAxesUnion.width, hyperbolaRect.width, "补画坐标轴须合理外扩包住双曲线两支")
        XCTAssertGreaterThan(plotAxesUnion.height, hyperbolaRect.height, "补画坐标轴须合理外扩包住双曲线上下端")
        XCTAssertFalse(plotAxesUnion.intersects(middleCards), "补画坐标轴绝不允许偏飞到中间文字卡片上")

        // 场景 2B（逐帧复现 00:16「坐标轴呢？」+ 00:19 两条 draw_shape(arrow) + x/y 标签）：
        // 即使模型发来落在屏幕正中 x=0.38..0.59 的两条黑色箭头，程序也必须把它们原位居中对齐到右侧双曲线中心！
        var coord2B = twoTurnCoord
        coord2B.beginTurn(utterance: "坐标轴呢？", sceneKey: "slide:rec", activeLaserBox: nil)
        let wrongXArrow = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .arrow,
            points: [RealtimeNormPoint(x: 0.38, y: 0.55), RealtimeNormPoint(x: 0.59, y: 0.55)],
            colorHex: "#1C1E22"
        ))
        let wrongYArrow = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .arrow,
            points: [RealtimeNormPoint(x: 0.485, y: 0.62), RealtimeNormPoint(x: 0.485, y: 0.41)],
            colorHex: "#1C1E22"
        ))
        let wrongXLabel = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: "x",
            anchor: RealtimeNormPoint(x: 0.57, y: 0.56),
            anchorMode: .viewport,
            colorHex: "#1C1E22",
            fontSizePt: 18
        ))
        let sXAxis = coord2B.synthesizeNext(action: wrongXArrow, baseContext: turn2CtxWithHyperbolaInAvoid, sceneKey: "slide:rec")
        let sYAxis = coord2B.synthesizeNext(action: wrongYArrow, baseContext: turn2CtxWithHyperbolaInAvoid, sceneKey: "slide:rec")
        let sXLabel = coord2B.synthesizeNext(action: wrongXLabel, baseContext: turn2CtxWithHyperbolaInAvoid, sceneKey: "slide:rec")

        let xAxisRect = sXAxis.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let yAxisRect = sYAxis.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let xLabelRect = sXLabel.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(xAxisRect.midX, hyperbolaRect.midX, accuracy: 3.0, "draw_shape 水平 x 轴箭头必须居中穿过双曲线中心")
        XCTAssertEqual(xAxisRect.midY, hyperbolaRect.midY, accuracy: 3.0, "draw_shape 水平 x 轴高度必须精准穿过双曲线对称中心")
        XCTAssertEqual(yAxisRect.midX, hyperbolaRect.midX, accuracy: 3.0, "draw_shape 竖直 y 轴必须精准穿过双曲线两支正中")
        XCTAssertEqual(yAxisRect.midY, hyperbolaRect.midY, accuracy: 3.0)
        XCTAssertFalse(xAxisRect.intersects(middleCards), "水平 x 轴箭头绝不得落到中间卡片")
        XCTAssertFalse(yAxisRect.intersects(middleCards), "竖直 y 轴箭头绝不得落到中间卡片")
        XCTAssertGreaterThan(xLabelRect.midX, hyperbolaRect.midX, "附属标签 x 须随坐标轴一起对齐到右侧双曲线旁")

        // 场景 2C：模型本身画对了位置（就在右侧双曲线上），绝不能再被 avoidRects 推飞 300px！
        var coord2C = twoTurnCoord
        coord2C.beginTurn(utterance: "给它补上坐标轴", sceneKey: "slide:rec", activeLaserBox: nil)
        let rightXArrow = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .arrow,
            points: [
                RealtimeNormPoint(x: Double((hyperbolaRect.midX - 85) / viewport.width), y: Double(hyperbolaRect.midY / viewport.height)),
                RealtimeNormPoint(x: Double((hyperbolaRect.midX + 85) / viewport.width), y: Double(hyperbolaRect.midY / viewport.height))
            ],
            colorHex: "#1C1E22"
        ))
        let sRightX = coord2C.synthesizeNext(action: rightXArrow, baseContext: turn2CtxWithHyperbolaInAvoid, sceneKey: "slide:rec")
        let rightXRect = sRightX.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(rightXRect.midX, hyperbolaRect.midX, accuracy: 4.0, "原本画在双曲线上的坐标轴绝不得被 avoidRects 推开")
        XCTAssertEqual(rightXRect.midY, hyperbolaRect.midY, accuracy: 4.0)

        // 场景 2D：新红圈隔离保护 —— 若用户在左侧远离双曲线处画了新红圈说「这里画一个坐标系」，不得误吸附回右侧旧双曲线
        let farLeftNewLaser = CGRect(x: 80, y: 310, width: 240, height: 170)
        XCTAssertFalse(
            LaserWriteZoneResolver.shouldSupplementRecentFigure(
                utterance: "画一个坐标系",
                recentFigureBounds: hyperbolaRect,
                activeLaserBox: farLeftNewLaser
            ),
            "用户在远处画了新激光圈时不得误判为补全旧图"
        )

        // 场景 2E：兜底验证 —— 模型若忘了发工具只回口头语，RealtimeFallbackActionSynthesizer 仍能补发空坐标系供原位吸附
        let fbAxes = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "坐标轴呢？",
            assistantText: "坐标轴补上了。",
            includeCoursewareTools: false
        )
        if case .drawAxesPlot(let fbCmd)? = fbAxes.action {
            XCTAssertFalse(fbCmd.hasExplicitBounds)
            XCTAssertTrue(fbCmd.curves.isEmpty)
        } else {
            XCTFail("「坐标轴呢？」无工具返回时应兜底生成空坐标系以便吸附到上一图形")
        }
    }

    // MARK: 14. v_224448.mp4 复现：页面已有公式/文字圈出 0 像素误差 DOM 锚点贴合、10%~15% 偏差置信吸附与视口坐标一致性测试

    func testRecordedVideoV224448CirclingExistingEllipseFormulaWithLandmarkIDAndFuzzySnap() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 1:1 复现录屏 v_224448.mp4 页面 DOM 语义锚点（右侧标准方程、焦点和式、下方「容易红线」提示框，以及底部 y>0.84 的例题公式）
        let l1Heading = RealtimePageLandmark.fromBBox1000(
            id: "L1", kind: .heading,
            label: "§1.2 第一定义动画：一根细绳画椭圆",
            x0: 82, y0: 42, x1: 360, y1: 74
        )
        let l2Diagram = RealtimePageLandmark.fromBBox1000(
            id: "L2", kind: .diagram,
            label: "图 1-1 笔尖与细绳画椭圆轨迹",
            x0: 125, y0: 110, x1: 565, y1: 505
        )
        let l3EllipseFormula = RealtimePageLandmark.fromBBox1000(
            id: "L3", kind: .formula,
            label: "x^2/25.00 + y^2/16.00 = 1",
            x0: 680, y0: 560, x1: 805, y1: 615
        )
        let l4FocalDef = RealtimePageLandmark.fromBBox1000(
            id: "L4", kind: .formula,
            label: "|PF_1| + |PF_2| = 2a，其中 2a = 10.0, 2c = 6.0",
            x0: 615, y0: 630, x1: 865, y1: 676
        )
        let l5RedlineCallout = RealtimePageLandmark.fromBBox1000(
            id: "L5", kind: .callout,
            label: "容易红线：定长之和必须严格大于焦距 |F_1F_2| 才是椭圆；等于焦距是线段，小于焦距无轨迹。",
            x0: 615, y0: 692, x1: 868, y1: 760
        )
        let l6BottomExampleFormula = RealtimePageLandmark.fromBBox1000(
            id: "L6", kind: .formula,
            label: "|PF_1| + |PF_2| = 8, 2c = 8",
            x0: 190, y0: 895, x1: 385, y1: 935
        )
        let landmarks = [l1Heading, l2Diagram, l3EllipseFormula, l4FocalDef, l5RedlineCallout, l6BottomExampleFormula]

        // 所有 DOM 内容块同时存在于 avoidRects（模拟真实 occupiedHTMLViewportRects，验证红圈绝不再被 avoidRects 踢到下方空白或容易红线上！）
        let occupiedAvoidRects = landmarks.map { $0.rect(in: viewport) }
        let lowerBlank = CGRect(x: 560, y: 580, width: 200, height: 65)
        let baseCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: occupiedAvoidRects,
            preferredBlankZones: [lowerBlank],
            safeContentBounds: safeHTML,
            pageLandmarks: landmarks
        )
        let formulaRect = l3EllipseFormula.rect(in: viewport)
        let redlineRect = l5RedlineCallout.rect(in: viewport)

        // 0) 语音意图覆盖与新建图形零误判核验
        XCTAssertTrue(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("把页面上的椭圆方程圈出来"))
        XCTAssertTrue(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("圈出椭圆公式"))
        XCTAssertTrue(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("把这个公式框起来"))
        XCTAssertTrue(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("给第一定义画条下划线"))
        XCTAssertTrue(LaserWriteZoneResolver.hasExplicitOverlayVoiceIntent("把页面上的椭圆方程圈出来"))
        // 严禁把「画一个椭圆并标出通径」「在页面上画一个椭圆」「在页面空白处画一个双曲线」「在课件上画个圆」或「在我圈出来的地方画双曲线」误判为标注已有元素！
        XCTAssertFalse(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("画一个椭圆并标出通径"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("在页面上画一个椭圆"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("在页面空白处画一个双曲线"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("在课件上画个圆"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExistingContentAnnotationVoiceIntent("在我圈出来的地方画双曲线"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExplicitOverlayVoiceIntent("在页面上画一个椭圆"))
        XCTAssertFalse(LaserWriteZoneResolver.hasExplicitOverlayVoiceIntent("在页面空白处画一个双曲线"))

        // ① 场景 A：AI 传入 target_landmark_id="L3"（NDJSON 流式解析 -> 合成），红圈必须 100% 零误差套住椭圆方程四角
        var parser = RealtimeNDJSONActionParser()
        let parsedItems = parser.feed(
            ##"{"tool":"draw_shape","kind":"ellipse","target_landmark_id":"L3","target_text":"x^2/25.00 + y^2/16.00 = 1","annotate_existing":true,"color":"#E0453A","width":2.8}"## + "\n"
        )
        let actionWithID = try XCTUnwrap(parsedItems.first?.action)
        var coord1 = RealtimeTurnLayoutCoordinator()
        coord1.beginTurn(utterance: "把页面上的椭圆方程圈出来", sceneKey: "slide:ellipse", activeLaserBox: nil)
        let strokes1 = coord1.synthesizeNext(action: actionWithID, baseContext: baseCtx, sceneKey: "slide:ellipse")
        let circleRect1 = strokes1.reduce(CGRect.null) { $0.union($1.boundingRect) }

        XCTAssertEqual(circleRect1.midX, formulaRect.midX, accuracy: 1.0, "传 target_landmark_id 时红圈中心 X 必须 0 误差对齐公式中心")
        XCTAssertEqual(circleRect1.midY, formulaRect.midY, accuracy: 1.0, "传 target_landmark_id 时红圈中心 Y 必须 0 误差对齐公式中心")
        XCTAssertTrue(circleRect1.contains(formulaRect), "红圈外接框必须完整包住椭圆方程")
        // 严格验证椭圆方程 (dx/rx)^2 + (dy/ry)^2 < 1 包住公式全部 4 个顶角，不切角
        let rx1 = circleRect1.width * 0.5
        let ry1 = circleRect1.height * 0.5
        let cornerCheck1 = pow((formulaRect.width * 0.5) / rx1, 2) + pow((formulaRect.height * 0.5) / ry1, 2)
        XCTAssertLessThan(cornerCheck1, 1.0, "椭圆弧线必须严格包住公式四角，绝不切穿分子分母边角")
        XCTAssertFalse(circleRect1.intersects(redlineRect), "红圈绝不允许掉到下方「容易红线」提示框上")

        // ② 场景 B：AI 忘了传 target_landmark_id，且视觉估算坐标偏了 ~10%..16%（甚至直接落在 v_224448.mp4 偏位处 x≈57%..73%, y≈72%..79%）
        //    程序侧仍必须：禁用 avoidRects 踢走 + 数学结构置信匹配识别 x^2/25 + y^2/16 = 1（拒绝含“椭圆”字样的容易红线长文！）并精准吸附套住公式！
        let biasedOffsets: [(cx: Double, cy: Double, label: String)] = [
            (690, 665, "向下偏 10%"),
            (650, 755, "复现录屏往左下偏到 x≈57%..73%, y≈72%..79% 容易红线上")
        ]
        for sample in biasedOffsets {
            var coord2 = RealtimeTurnLayoutCoordinator()
            coord2.beginTurn(utterance: "把页面上的椭圆方程圈出来", sceneKey: "slide:ellipse", activeLaserBox: nil)
            let biasedAction = RealtimeCanvasAction.drawShape(DrawShapeCommand(
                kind: .ellipse,
                center: RealtimeNormPoint(x: sample.cx, y: sample.cy),
                rx: 0.08,
                ry: 0.035,
                colorHex: "#E0453A"
            ))
            let strokes2 = coord2.synthesizeNext(action: biasedAction, baseContext: baseCtx, sceneKey: "slide:ellipse")
            let circleRect2 = strokes2.reduce(CGRect.null) { $0.union($1.boundingRect) }
            XCTAssertEqual(circleRect2.midX, formulaRect.midX, accuracy: 1.0, "[\(sample.label)] 未传 ID 时也必须精准吸附对齐椭圆方程中心 X")
            XCTAssertEqual(circleRect2.midY, formulaRect.midY, accuracy: 1.0, "[\(sample.label)] 未传 ID 时也必须精准吸附对齐椭圆方程中心 Y")
            XCTAssertTrue(circleRect2.contains(formulaRect), "[\(sample.label)] 吸附后的红圈必须完整套住椭圆方程")
            XCTAssertFalse(circleRect2.intersects(redlineRect), "[\(sample.label)] 吸附后的红圈绝不可压到容易红线")
        }

        // ③ 场景 C：框出「容易红线」、给标题画下划线、荧光笔高亮椭圆公式、以及模型仅口头说「椭圆公式圈好了」漏发工具时的兜底补发
        var coordBox = RealtimeTurnLayoutCoordinator()
        coordBox.beginTurn(utterance: "把容易红线框出来", sceneKey: "slide:ellipse", activeLaserBox: nil)
        let boxStrokes = coordBox.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .rect, points: [RealtimeNormPoint(x: 600, y: 680), RealtimeNormPoint(x: 850, y: 740)], colorHex: "#E0453A")),
            baseContext: baseCtx,
            sceneKey: "slide:ellipse"
        )
        let boxRect = boxStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(boxRect.midX, redlineRect.midX, accuracy: 2.0, "框出容易红线时应精准命中 L5 提示框")
        XCTAssertEqual(boxRect.midY, redlineRect.midY, accuracy: 2.0)

        let resolvedHighlight = PageLandmarkResolver.resolveToolboxCommand(
            ToolboxActionCommand(op: .highlight, colorHex: "#F2C230"),
            utterance: "用荧光笔把椭圆公式高亮出来",
            landmarks: landmarks,
            viewportBounds: viewport
        )
        let hlRect = try XCTUnwrap(resolvedHighlight.bounds?.toRect(in: viewport))
        XCTAssertEqual(hlRect.midX, formulaRect.midX, accuracy: 2.0, "工具箱 highlight 应自动吸附到椭圆公式 L3")
        XCTAssertEqual(hlRect.midY, formulaRect.midY, accuracy: 2.0)

        let fallbackRes = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把页面上的椭圆公式圈出来",
            assistantText: "椭圆公式圈好了。",
            includeCoursewareTools: false,
            pageLandmarks: landmarks
        )
        if case .drawShape(let fbShape)? = fallbackRes.action {
            XCTAssertEqual(fbShape.targetLandmarkID, "L3", "模型漏发工具仅口头说圈好了时应自动兜底绑定 L3")
            XCTAssertTrue(fbShape.annotateExisting)
        } else {
            XCTFail("期望兜底补发绑定 L3 的 drawShape 圈画指令")
        }

        // ④ 场景 D：位于屏幕下部 y=0.895..0.935（> 0.84 软边界）的已有例题公式，圈出时绝不能被 defaultHTMLSafeBounds(y<=0.84) 向上顶偏！
        let bottomFormulaRect = l6BottomExampleFormula.rect(in: viewport)
        var coordBottom = RealtimeTurnLayoutCoordinator()
        coordBottom.beginTurn(utterance: "把下面例题里的公式圈出来", sceneKey: "slide:ellipse", activeLaserBox: nil)
        let bottomStrokes = coordBottom.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .ellipse, colorHex: "#E0453A", targetLandmarkID: "L6", annotateExisting: true)),
            baseContext: baseCtx,
            sceneKey: "slide:ellipse"
        )
        let bottomCircleRect = bottomStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(bottomCircleRect.midY, bottomFormulaRect.midY, accuracy: 1.5, "屏幕下部已有公式圈选绝不可被 y<=0.84 软边界顶偏")

        // ⑤ 场景 E：低置信防误吸安全阈值 —— 即使左上角存在含「空白/左上角」字样的文字锚点，用户说「把左上角空白圈一下」或「把左上角这里圈一下」也绝不误吸！
        let l7TopLeftTrap = RealtimePageLandmark.fromBBox1000(
            id: "L7", kind: .text,
            label: "左上角空白区域留作草稿演算",
            x0: 60, y0: 110, x1: 280, y1: 148
        )
        var trapCtx = baseCtx
        trapCtx.pageLandmarks = landmarks + [l7TopLeftTrap]
        for deicticUtterance in ["把左上角这里圈一下", "把左上角空白圈一下"] {
            var coordDeictic = RealtimeTurnLayoutCoordinator()
            coordDeictic.beginTurn(utterance: deicticUtterance, sceneKey: "slide:ellipse", activeLaserBox: nil)
            let deicticStrokes = coordDeictic.synthesizeNext(
                action: .drawShape(DrawShapeCommand(kind: .circle, center: RealtimeNormPoint(x: 220, y: 260), radius: 36, colorHex: "#E0453A")),
                baseContext: trapCtx,
                sceneKey: "slide:ellipse"
            )
            let deicticRect = deicticStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
            XCTAssertEqual(deicticRect.midX, 0.22 * viewport.width, accuracy: 2.0, "[\(deicticUtterance)] 不得误吸到左上含“空白/角”文字锚点或右侧公式，且不被 avoidRects 踢走")
            XCTAssertEqual(deicticRect.midY, 0.26 * viewport.height, accuracy: 2.0)
        }

        // ⑥ 场景 F：12s 内存在旧空白激光圈（laserPreferredAnchorMode == .laserInside）时，用户说「把页面上的椭圆方程圈出来」（未提“我圈的/红圈里”），
        //    仍必须走 PageLandmarkResolver 精准吸附右侧椭圆方程 L3，绝不可被旧空白激光圈拦截关进左上激光圈里！
        let staleBlankLaser = CGRect(x: 90, y: 200, width: 220, height: 150)
        var ctxWithStaleLaser = baseCtx
        ctxWithStaleLaser.laserBoxInViewport = staleBlankLaser
        ctxWithStaleLaser.suggestedWriteZoneInViewport = staleBlankLaser.insetBy(dx: 24, dy: 20)
        ctxWithStaleLaser.laserPreferredAnchorMode = .laserInside
        var coordStaleLaser = RealtimeTurnLayoutCoordinator()
        coordStaleLaser.beginTurn(utterance: "把页面上的椭圆方程圈出来", sceneKey: "slide:ellipse", activeLaserBox: staleBlankLaser)
        let staleLaserStrokes = coordStaleLaser.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .ellipse, center: RealtimeNormPoint(x: 690, y: 650), rx: 0.08, ry: 0.035, colorHex: "#E0453A")),
            baseContext: ctxWithStaleLaser,
            sceneKey: "slide:ellipse"
        )
        let staleLaserCircleRect = staleLaserStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(staleLaserCircleRect.midX, formulaRect.midX, accuracy: 1.5, "存在旧空白激光圈时圈出椭圆方程仍必须精准吸附 L3")
        XCTAssertEqual(staleLaserCircleRect.midY, formulaRect.midY, accuracy: 1.5)

        // ⑦ 场景 G：「在页面上画一个椭圆」必须仍走 avoidRects 避开原图并记录 recentAIFigure（零回归 #117 与 #133）
        var coordNewOnPage = RealtimeTurnLayoutCoordinator()
        coordNewOnPage.beginTurn(utterance: "在页面上画一个椭圆", sceneKey: "slide:new_on_page", activeLaserBox: nil)
        let newEllipseOnDiagram = coordNewOnPage.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .ellipse, center: RealtimeNormPoint(x: 345, y: 300), rx: 0.10, ry: 0.06, colorHex: "#1E4FB8")),
            baseContext: baseCtx,
            sceneKey: "slide:new_on_page"
        )
        let newEllipseRect = newEllipseOnDiagram.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertNotEqual(newEllipseRect.midX, 0.345 * viewport.width, "「在页面上画一个椭圆」压在原配图 L2 上时必须触发 avoidRects 避让")
        XCTAssertNotNil(coordNewOnPage.recentAIFigure(for: "slide:new_on_page"), "「在页面上画一个椭圆」必须正常记录 RecentAIFigureMemory 供追问补坐标轴")
    }

    func testHTMLViewportDOMCoordinateMapperZeroDriftAcrossScrollResizeAndPinchZoom() {
        let workspaceBounds = CGRect(x: 0, y: 0, width: 1024, height: 716) // 扣除顶部 52pt 经典固定工具栏后的真实 HTML 视口

        // 1) 1x 文档滚动（window.scrollY = 360）：视口左上 (0,0) 与右下 (1024,716) 严格对应 (0,0) 与 (1000,1000)，且与 InkAnchorEngine 100% 互逆
        let domOrigin = HTMLViewportDOMCoordinateMapper.mapDOMRectToViewport(
            domRectInLayoutViewport: CGRect(x: 0, y: 0, width: 100, height: 50),
            layoutViewportSize: workspaceBounds.size,
            windowScrollOffset: CGPoint(x: 0, y: 360),
            webViewBoundsSize: workspaceBounds.size,
            workspaceViewportBounds: workspaceBounds,
            nativeZoomScale: 1.0,
            nativeContentOffset: CGPoint(x: 0, y: 360)
        )
        XCTAssertEqual(domOrigin.minX, 0, accuracy: 1e-5)
        XCTAssertEqual(domOrigin.minY, 0, accuracy: 1e-5)

        let domFull = HTMLViewportDOMCoordinateMapper.mapDOMRectToVisibleNormRect(
            domRectInLayoutViewport: CGRect(x: 0, y: 0, width: 1024, height: 716),
            layoutViewportSize: workspaceBounds.size,
            windowScrollOffset: CGPoint(x: 0, y: 360),
            webViewBoundsSize: workspaceBounds.size,
            workspaceViewportBounds: workspaceBounds,
            nativeZoomScale: 1.0,
            nativeContentOffset: CGPoint(x: 0, y: 360)
        )
        XCTAssertEqual(domFull?.x ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertEqual(domFull?.y ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertEqual(domFull?.width ?? -1, 1.0, accuracy: 1e-6)
        XCTAssertEqual(domFull?.height ?? -1, 1.0, accuracy: 1e-6)

        // 2) 双指放大 1.6x 并平移（window.scrollY=200，visualViewport 额外平移 150 -> scrollView.contentOffset=(420, 560)）：
        //    验证 DOM 元素通过 HTMLViewportDOMCoordinateMapper 算出的屏幕坐标，经 InkAnchorEngine.screenToContent 转换回文档坐标后 0.000px 误差！
        let zoomScale: CGFloat = 1.6
        let contentOffset = CGPoint(x: 420, y: 560)
        let winScroll = CGPoint(x: 100, y: 200)
        // 文档真实 1x CSS 位置在 (520, 500)，则 getBoundingClientRect() 返回 (520 - 100, 500 - 200) = (420, 300)
        let domFormulaInLayoutVP = CGRect(x: 420, y: 300, width: 128, height: 42)
        let mappedInZoomedScreen = HTMLViewportDOMCoordinateMapper.mapDOMRectToViewport(
            domRectInLayoutViewport: domFormulaInLayoutVP,
            layoutViewportSize: workspaceBounds.size,
            windowScrollOffset: winScroll,
            webViewBoundsSize: workspaceBounds.size,
            workspaceViewportBounds: workspaceBounds,
            nativeZoomScale: zoomScale,
            nativeContentOffset: contentOffset
        )
        let anchorTransform = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: HTMLBridgeViewportState(scrollX: 100, scrollY: 200, isDocumentScroll: true),
            isGlobalBlackboard: false,
            nativeZoomScale: zoomScale,
            nativeContentOffset: contentOffset,
            cachedBaseContainerRect: nil,
            viewportBounds: workspaceBounds
        )
        let roundTripContentRect = mappedInZoomedScreen.applying(anchorTransform.screenToContent)
        XCTAssertEqual(roundTripContentRect.minX, 520.0, accuracy: 1e-4, "双指 1.6x 缩放下 DOM 锚点经屏幕转回内容层 X 必须 0px 误差")
        XCTAssertEqual(roundTripContentRect.minY, 500.0, accuracy: 1e-4, "双指 1.6x 缩放下 DOM 锚点经屏幕转回内容层 Y 必须 0px 误差")
        XCTAssertEqual(roundTripContentRect.width, 128.0, accuracy: 1e-4)
        XCTAssertEqual(roundTripContentRect.height, 42.0, accuracy: 1e-4)

        // 3) 100dvh 内部滚动容器（window.scrollY=0，内部容器 scrollY=480）+ Stage Manager 0.75x 窗口缩放 + <1x 橡皮筋居中偏移联合校验
        let resizedWorkspace = CGRect(x: 0, y: 0, width: 768, height: 537) // fitScale = 0.75
        let sub1xZoom: CGFloat = 0.8 * 0.75 // visualZoom=0.8, fitScale=0.75 -> nativeZoomScale=0.60
        let sub1xOffset = CGPoint(x: -76.8, y: -53.7) // <1x 居中正边距对应的负偏移
        let internalDOMRect = CGRect(x: 300, y: 220, width: 140, height: 44) // 内部容器已滚动 480px 后的 getBoundingClientRect
        let mappedSub1x = HTMLViewportDOMCoordinateMapper.mapDOMRectToViewport(
            domRectInLayoutViewport: internalDOMRect,
            layoutViewportSize: workspaceBounds.size,
            windowScrollOffset: .zero,
            webViewBoundsSize: workspaceBounds.size,
            workspaceViewportBounds: resizedWorkspace,
            nativeZoomScale: sub1xZoom,
            nativeContentOffset: sub1xOffset
        )
        let internalAnchorTransform = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: HTMLBridgeViewportState(
                scrollX: 0,
                scrollY: 480,
                containerId: "main-stage",
                containerRect: workspaceBounds,
                isDocumentScroll: false
            ),
            isGlobalBlackboard: false,
            nativeZoomScale: sub1xZoom,
            nativeContentOffset: sub1xOffset,
            cachedBaseContainerRect: workspaceBounds,
            viewportBounds: resizedWorkspace
        )
        let internalContentRect = mappedSub1x.applying(internalAnchorTransform.screenToContent)
        XCTAssertEqual(internalContentRect.minX, 300.0, accuracy: 1e-4)
        XCTAssertEqual(internalContentRect.minY, 220.0 + 480.0, accuracy: 1e-4, "100dvh 内部滚动 + Stage Manager + <1x 居中缩放下内容坐标必须 0px 闭环一致")

        // 4) 非 device-width 宽桌面视口（vw=1280, vh=960, webW=1024, webH=716, zoom=0.8）各向同性互逆校验（杜绝双重乘以 webW/vw = 0.8² = 0.64）
        let desktopLayoutVP = CGSize(width: 1280, height: 960)
        let desktopZoom: CGFloat = 0.8
        let desktopOffset = CGPoint(x: 160, y: 240)
        let desktopWinScroll = CGPoint(x: 200, y: 300) // 文档真实 1x CSS 在 (680, 560) -> getBoundingClientRect() = (480, 260)
        let desktopDOMRect = CGRect(x: 480, y: 260, width: 160, height: 50)
        let mappedDesktop = HTMLViewportDOMCoordinateMapper.mapDOMRectToViewport(
            domRectInLayoutViewport: desktopDOMRect,
            layoutViewportSize: desktopLayoutVP,
            windowScrollOffset: desktopWinScroll,
            webViewBoundsSize: workspaceBounds.size,
            workspaceViewportBounds: workspaceBounds,
            nativeZoomScale: desktopZoom,
            nativeContentOffset: desktopOffset
        )
        let desktopTransform = InkAnchorEngine.computeNativeWebViewTransform(
            viewport: HTMLBridgeViewportState(scrollX: 200, scrollY: 300, isDocumentScroll: true),
            isGlobalBlackboard: false,
            nativeZoomScale: desktopZoom,
            nativeContentOffset: desktopOffset,
            cachedBaseContainerRect: nil,
            viewportBounds: workspaceBounds
        )
        let desktopRoundTrip = mappedDesktop.applying(desktopTransform.screenToContent)
        XCTAssertEqual(desktopRoundTrip.minX, 680.0, accuracy: 1e-4, "vw=1280, webW=1024, zoom=0.8 非 device-width 课件下 X 必须与 InkAnchorEngine 严格 0px 互逆")
        XCTAssertEqual(desktopRoundTrip.minY, 560.0, accuracy: 1e-4, "vw=1280, webW=1024, zoom=0.8 非 device-width 课件下 Y 必须与 InkAnchorEngine 严格 0px 互逆")
        XCTAssertEqual(desktopRoundTrip.width, 160.0, accuracy: 1e-4)
        XCTAssertEqual(desktopRoundTrip.height, 50.0, accuracy: 1e-4)
    }

    // MARK: 15. 最大空白矩形搜索、密集 HTML 智能折行防重叠、关联主体就近落位与可揭开便签全链路回归

    func testComputeBlankZoneCandidatesFindsMaximalEmptyRectanglesWithoutPreferredSeeds() {
        let safeBounds = CGRect(x: 40, y: 60, width: 900, height: 580)
        // 构造两张主卡片（左上与左下），中间留出卡片间空隙 (y: 260..390) 与右侧留白边距 (x: 680..940)，不传任何 preferredBlankZones
        let topCard = CGRect(x: 40, y: 60, width: 620, height: 190)
        let bottomCard = CGRect(x: 40, y: 400, width: 620, height: 240)
        let obstacles = [topCard, bottomCard]

        let blanks = StrokeSynthesizer.computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: obstacles,
            seededWith: []
        )
        XCTAssertGreaterThanOrEqual(blanks.count, 2, "不传 preferredBlankZones 时也应自动算出右侧留白与卡片间空隙")

        for zone in blanks {
            XCTAssertTrue(safeBounds.insetBy(dx: -1, dy: -1).contains(zone), "空白区必须完全落在 safeBounds 内")
            for obs in obstacles {
                XCTAssertFalse(zone.intersects(obs), "空白候选区 \(zone) 严禁与障碍物 \(obs) 重叠")
            }
        }

        // 验证右侧 260pt 留白与卡片间 140pt 高空隙均被精准发现
        let hasRightMargin = blanks.contains { $0.minX >= 660 && $0.width >= 240 && $0.height >= 500 }
        let hasCardGap = blanks.contains { $0.minY >= 250 && $0.maxY <= 400 && $0.width >= 550 && $0.height >= 120 }
        XCTAssertTrue(hasRightMargin, "应精准提取右侧完整留白矩形")
        XCTAssertTrue(hasCardGap, "应精准提取两张卡片之间的完整水平空白矩形")

        // 传入关联主体靠近卡片间空隙左侧（x: 80..220, y: 200..248），卡片间空隙应排在最前
        let subjectNearGap = CGRect(x: 80, y: 200, width: 140, height: 48)
        let proxRanked = StrokeSynthesizer.computeBlankZoneCandidates(
            in: safeBounds,
            avoiding: obstacles,
            seededWith: [],
            near: subjectNearGap
        )
        let topChoice = try! XCTUnwrap(proxRanked.first)
        XCTAssertLessThanOrEqual(
            StrokeSynthesizer.rectEdgeDistance(topChoice, subjectNearGap),
            20,
            "传入关联主体时应将紧邻主体的空白区排在第 1 位"
        )
    }

    func testDenseHTMLWriteInkDiscoversNarrowBlankMarginReflowsWithZeroOverlapAndCursorAdvancesCleanly() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 密集 HTML 左侧正文铺满 x: 40..700，仅右侧留出约 240pt 窄空白边距（x: 710..962），故意不传 preferredBlankZones
        let htmlBlocks: [CGRect] = [
            CGRect(x: 42, y: 70, width: 650, height: 150),
            CGRect(x: 42, y: 235, width: 650, height: 185),
            CGRect(x: 42, y: 435, width: 650, height: 205)
        ]
        let ctx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: htmlBlocks,
            preferredBlankZones: [],
            safeContentBounds: safeHTML
        )

        // 模型初始落笔点直接撞在 HTML 正文区，且文本较长（不折行宽 > 420pt，旧版刚体平移必失败叠字）
        let longDerivation = WriteInkCommand(
            text: #"解：由椭圆方程得 c = \sqrt{a^2 - b^2} = 3，离心率 e = \frac{3}{5}"#,
            anchor: RealtimeNormPoint(x: 0.14, y: 0.28),
            anchorMode: .viewport,
            fontSizePt: 26
        )
        let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(longDerivation, context: ctx)

        XCTAssertEqual(outcome.status, .placedInBlankZone, "撞上 HTML 正文时必须自动寻找窄空白边距并重新折行落笔")
        XCTAssertFalse(outcome.crowdedNeedsStickyNote)
        XCTAssertFalse(outcome.strokes.isEmpty)
        XCTAssertTrue(safeHTML.insetBy(dx: -2, dy: -2).contains(outcome.placedBounds), "折行落笔必须完整落在 HTML 安全区内")
        XCTAssertGreaterThanOrEqual(outcome.placedBounds.minX, 692, "应精准落入右侧 240pt 窄留白边距")
        for block in htmlBlocks {
            XCTAssertFalse(outcome.placedBounds.intersects(block), "落笔区域 \(outcome.placedBounds) 必须与 HTML 正文 \(block) 严格零重叠")
        }

        // 连续两次 write_ink（WriteFlowCursor）：第一笔写在右上角小空白，其下方立刻是一块 HTML 卡片，第二笔续写前检测即将撞字应自动换至下一个干净空白区
        let upperPocketAvoids: [CGRect] = [
            CGRect(x: 42, y: 70, width: 560, height: 560),   // 左侧正文
            CGRect(x: 620, y: 175, width: 330, height: 195)  // 右侧中部 HTML 卡片（紧挨第一笔下方）
        ]
        let multiCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: upperPocketAvoids,
            preferredBlankZones: [],
            safeContentBounds: safeHTML
        )
        var coord = RealtimeTurnLayoutCoordinator()
        coord.beginTurn(utterance: "写两步结果", sceneKey: "slide:cursor_jump", activeLaserBox: nil)

        let step1 = coord.synthesizeNextWithOutcome(
            action: .writeInk(WriteInkCommand(text: "第一步：a = 5", anchor: RealtimeNormPoint(x: 0.64, y: 0.12), anchorMode: .viewport, fontSizePt: 24)),
            baseContext: multiCtx,
            sceneKey: "slide:cursor_jump"
        )
        let rect1 = step1.strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(rect1.isEmpty)
        for obs in upperPocketAvoids {
            XCTAssertFalse(rect1.intersects(obs), "第一步应落在右上角干净空白")
        }

        var step2Ctx = multiCtx
        step2Ctx.avoidRects = upperPocketAvoids + [rect1]
        let step2 = coord.synthesizeNextWithOutcome(
            action: .writeInk(WriteInkCommand(text: "第二步：b = 4, c = 3", anchorMode: .viewport, fontSizePt: 24)),
            baseContext: step2Ctx,
            sceneKey: "slide:cursor_jump"
        )
        let rect2 = step2.strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(rect2.isEmpty)
        XCTAssertFalse(rect2.intersects(rect1), "第二步不可覆盖第一步")
        for obs in upperPocketAvoids {
            XCTAssertFalse(rect2.intersects(obs), "第二步游标即将撞上中部 HTML 卡片时必须自动换到下一个干净空白区（如卡片下方空白）")
        }
    }

    func testFullScreenCrowdedHTMLWriteInkTriggersCrowdedNeedsStickyNoteWithSmartRecommendation() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 全屏排满密集 HTML 文本块（仅留极窄 ~18pt 行缝，无论怎样折行缩至 16pt 也绝对放不下多行解题过程）
        let denseBlocks: [CGRect] = [
            CGRect(x: 42, y: 68, width: 445, height: 175),
            CGRect(x: 505, y: 68, width: 452, height: 175),
            CGRect(x: 42, y: 260, width: 445, height: 175),
            CGRect(x: 505, y: 260, width: 452, height: 175),
            CGRect(x: 42, y: 452, width: 445, height: 185),
            CGRect(x: 505, y: 452, width: 452, height: 185)
        ]
        let formulaLM = RealtimePageLandmark.fromBBox1000(
            id: "L1",
            kind: .formula,
            label: "x^2/25 + y^2/16 = 1",
            x0: 540, y0: 115, x1: 760, y1: 165
        )
        let ctx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: denseBlocks,
            preferredBlankZones: [],
            safeContentBounds: safeHTML,
            pageLandmarks: [formulaLM]
        )

        let derivation = WriteInkCommand(
            text: "解：由椭圆标准方程知 a^2 = 25, b^2 = 16\n故 a = 5, b = 4\n由 c^2 = a^2 - b^2 = 9 得 c = 3\n因此离心率 e = \\frac{c}{a} = \\frac{3}{5}",
            anchorMode: .viewport,
            fontSizePt: 24,
            nearLandmarkID: "L1"
        )
        let outcome = StrokeSynthesizer.synthesizeWriteInkWithOutcome(derivation, context: ctx)

        XCTAssertEqual(outcome.status, .crowdedNeedsStickyNote, "全屏无足够空白时必须明确返回 crowdedNeedsStickyNote")
        XCTAssertTrue(outcome.crowdedNeedsStickyNote)
        let stickyRect = try! XCTUnwrap(outcome.recommendedStickyNoteRect, "拥挤时必须给出推荐便签矩形")
        XCTAssertTrue(safeHTML.insetBy(dx: -2, dy: -2).contains(stickyRect), "推荐便签必须完全位于安全可视区内")
        XCTAssertGreaterThanOrEqual(stickyRect.width, 180)
        XCTAssertGreaterThanOrEqual(stickyRect.height, 140)
        // 关联原算式 L1 应尽量保持可见（不被推荐便签压住）且距离较近
        let formulaRect = formulaLM.rect(in: viewport)
        XCTAssertFalse(stickyRect.intersects(formulaRect), "密集页推荐便签应贴在关联算式下方/侧边，尽量保持原算式清晰可见")
        XCTAssertLessThanOrEqual(StrokeSynthesizer.rectEdgeDistance(stickyRect, formulaRect), 140)
    }

    func testStickyNoteProtocolParsingHandwritingReflowAndAutoHeightExpansion() throws {
        // 1) OpenAI / Gemini Tool Schema 与系统提示词完整包含 sticky_note 与 near_landmark_id
        let openAITools = RealtimeToolSchemaRegistry.openAIToolDeclarations(includeCoursewareTools: false)
        let stickyTool = openAITools.first { ($0["name"] as? String) == "sticky_note" }
        XCTAssertNotNil(stickyTool, "OpenAI 工具声明应包含 sticky_note")
        let geminiTools = RealtimeToolSchemaRegistry.geminiFunctionDeclarations(includeCoursewareTools: false)
        XCTAssertTrue(geminiTools.contains { ($0["name"] as? String) == "sticky_note" }, "Gemini 工具声明应包含 sticky_note")
        let sysPrompt = RealtimeToolSchemaRegistry.systemInstruction(includeCoursewareTools: false)
        XCTAssertTrue(sysPrompt.contains("sticky_note"))
        XCTAssertTrue(sysPrompt.contains("near_landmark_id"))

        // 2) NDJSON 流式解析 create (含 lines 数组) / append / peel / unpeel 以及 toolbox_action 兼容写法
        var parser = RealtimeNDJSONActionParser()
        let ndjson = """
        {"tool":"sticky_note","action":"create","title":"椭圆推导","lines":["解：a = 5, b = 4","c = \\\\sqrt{a^2 - b^2} = 3","e = \\\\frac{c}{a} = \\\\frac{3}{5}"],"style":"sageMint","anchor":{"x":560,"y":280},"width":340,"height":220,"near_landmark_id":"L3"}
        {"tool":"sticky_note","action":"append","sticky_note_id":"note-1","text":"焦距 2c = 6"}
        {"tool":"sticky_note","action":"peel","sticky_note_id":"note-1"}
        {"tool":"sticky_note","action":"unpeel"}
        {"tool":"toolbox_action","op":"add_sticky_note","title":"公式总结","text":"x^2 + y^2 = r^2","style":"ivoryGrid"}
        """
        var items = parser.feed(ndjson)
        items.append(contentsOf: parser.finish())
        XCTAssertEqual(items.count, 5)

        if case .stickyNote(let createCmd)? = items[0].action {
            XCTAssertEqual(createCmd.op, .create)
            XCTAssertEqual(createCmd.title, "椭圆推导")
            XCTAssertEqual(createCmd.style, .sageMint)
            XCTAssertEqual(createCmd.nearLandmarkID, "L3")
            XCTAssertEqual(createCmd.anchor?.x ?? -1, 0.56, accuracy: 0.001)
            XCTAssertEqual(createCmd.width ?? -1, 0.34, accuracy: 0.001)
            XCTAssertEqual(createCmd.height ?? -1, 0.22, accuracy: 0.001)
            XCTAssertTrue(createCmd.text?.contains(#"\frac{3}{5}"#) == true)
        } else {
            XCTFail("第 1 条应解析为 sticky_note create")
        }

        if case .stickyNote(let appendCmd)? = items[1].action {
            XCTAssertEqual(appendCmd.op, .append)
            XCTAssertEqual(appendCmd.stickyNoteID, "note-1")
            XCTAssertEqual(appendCmd.text, "焦距 2c = 6")
        } else {
            XCTFail("第 2 条应解析为 sticky_note append")
        }

        if case .stickyNote(let peelCmd)? = items[2].action {
            XCTAssertEqual(peelCmd.op, .peel)
            XCTAssertEqual(peelCmd.stickyNoteID, "note-1")
        } else {
            XCTFail("第 3 条应解析为 sticky_note peel")
        }

        if case .stickyNote(let unpeelCmd)? = items[3].action {
            XCTAssertEqual(unpeelCmd.op, .unpeel)
            XCTAssertNil(unpeelCmd.stickyNoteID)
        } else {
            XCTFail("第 4 条应解析为 sticky_note unpeel")
        }

        if case .stickyNote(let compatCmd)? = items[4].action {
            XCTAssertEqual(compatCmd.op, .create)
            XCTAssertEqual(compatCmd.title, "公式总结")
            XCTAssertEqual(compatCmd.style, .ivoryGrid)
        } else {
            XCTFail("toolbox_action add_sticky_note 应无缝兼容解析为 stickyNote")
        }

        // 3) 语音兜底解析（揭开便签 / 盖回便签 / 贴个便签写…）
        let peelFallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把便签揭开看看底下",
            assistantText: "已揭开便签。",
            includeCoursewareTools: false
        )
        if case .stickyNote(let fb)? = peelFallback.action {
            XCTAssertEqual(fb.op, .peel)
        } else {
            XCTFail("「把便签揭开」应触发 stickyNote(.peel) 兜底")
        }

        let unpeelFallback = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把便签盖回去",
            assistantText: "已盖回便签。",
            includeCoursewareTools: false
        )
        if case .stickyNote(let fb)? = unpeelFallback.action {
            XCTAssertEqual(fb.op, .unpeel)
        } else {
            XCTFail("「把便签盖回去」应触发 stickyNote(.unpeel) 兜底")
        }

        // 4) 便签内高清中文 + 上下分式自动折行与自适应增高，以及 append 续写防重叠
        let initialNote = CGRect(x: 0, y: 0, width: 280, height: 150)
        let stepLines = """
        解：由椭圆标准方程
        \\frac{x^2}{25} + \\frac{y^2}{16} = 1
        知 a = 5，b = 4
        故 c = \\sqrt{a^2 - b^2} = 3
        离心率 e = \\frac{c}{a} = \\frac{3}{5}
        """
        let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: stepLines,
            noteRect: initialNote,
            headerHeight: 38,
            fontSizePt: 21
        )
        XCTAssertGreaterThanOrEqual(synth.strokes.count, 25, "便签内中英数与上下分式应生成高清完整笔迹")
        XCTAssertTrue(synth.didExpandHeight, "多步推导超出初始 150pt 便签高度时必须自动撑高便签")
        XCTAssertGreaterThan(synth.finalNoteRect.height, initialNote.height + 20)
        XCTAssertGreaterThanOrEqual(synth.inkBounds.minX, 0, "笔迹左侧不得越出便签边缘")
        XCTAssertLessThanOrEqual(synth.inkBounds.maxX, synth.finalNoteRect.width, "笔迹右侧不得裁切越界")
        XCTAssertGreaterThanOrEqual(synth.inkBounds.minY, 38, "笔迹顶部不得压住便签标题栏")
        XCTAssertLessThanOrEqual(synth.inkBounds.maxY, synth.finalNoteRect.height, "笔迹底部不得裁切越界")

        // 续写 append：基于 nextCursorY 紧接着往下写，零重叠且自动再增高
        let appended = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: "答：焦距 2c = 6，长轴长 2a = 10",
            noteRect: synth.finalNoteRect,
            headerHeight: 38,
            startYOffset: synth.nextCursorY,
            fontSizePt: synth.effectiveFontSize
        )
        XCTAssertFalse(appended.strokes.isEmpty)
        XCTAssertGreaterThan(appended.inkBounds.minY, synth.inkBounds.maxY + 2, "便签续写必须位于前一段笔迹下方，严禁重叠")
        XCTAssertLessThanOrEqual(appended.inkBounds.maxY, appended.finalNoteRect.height)
    }

    func testSubjectProximityPlacementKeepsEllipseNextToRelatedEquationInsteadOfFarBlank() {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // 屏幕布局（复现用户反馈场景）：
        // - 左侧是一大片远端空白 (x: 45..450, y: 70..630)
        // - 右侧顶部是标题与椭圆解析式 L3: x²/25 + y²/16 = 1 (x: 615..845, y: 130..180)
        // - 椭圆解析式正下方 (x: 560..940, y: 196..415) 有一块刚好够画椭圆的相邻空白
        // - 右侧最底部是易错提示框 (x: 560..940, y: 430..625)
        let farLeftBlank = CGRect(x: 45, y: 70, width: 405, height: 560)
        let l1Heading = RealtimePageLandmark.fromBBox1000(
            id: "L1", kind: .heading,
            label: "椭圆的标准方程与几何性质",
            x0: 560, y0: 95, x1: 910, y1: 145
        )
        let l3EllipseEq = RealtimePageLandmark.fromBBox1000(
            id: "L3", kind: .formula,
            label: "x^2/25 + y^2/16 = 1",
            x0: 600, y0: 170, x1: 825, y1: 235
        )
        let l4Callout = RealtimePageLandmark.fromBBox1000(
            id: "L4", kind: .callout,
            label: "容易红线：焦距 2c 必须严格小于长轴长 2a。",
            x0: 547, y0: 560, x1: 918, y1: 815
        )
        let landmarks = [l1Heading, l3EllipseEq, l4Callout]
        let avoidRects = landmarks.map { $0.rect(in: viewport) }
        let eqRect = l3EllipseEq.rect(in: viewport)

        let baseCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: avoidRects,
            preferredBlankZones: [farLeftBlank], // 故意只给远端左侧大空白作为种子，验证 MER + 就近引力仍优先选解析式正下方空白！
            safeContentBounds: safeHTML,
            pageLandmarks: landmarks
        )

        // 1) 调用 draw_axes_plot 画椭圆（模型初始坐标乱扔在远端左侧大空白，且未填 near_landmark_id）
        var coordPlot = RealtimeTurnLayoutCoordinator()
        coordPlot.beginTurn(utterance: "画一个椭圆", sceneKey: "slide:proximity_plot", activeLaserBox: nil)
        let plotCmd = DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.08, y: 0.20, width: 0.26, height: 0.28),
            xMin: -6, xMax: 6, yMin: -5, yMax: 5,
            conics: [PlotConicSpec(kind: .ellipse, a: 5, b: 4, showFoci: true, colorHex: "#1E78FF")]
        )
        let plotStrokes = coordPlot.synthesizeNext(
            action: .drawAxesPlot(plotCmd),
            baseContext: baseCtx,
            sceneKey: "slide:proximity_plot"
        )
        let plotRect = plotStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(plotRect.isEmpty)
        for obs in avoidRects {
            XCTAssertFalse(plotRect.intersects(obs), "画出的椭圆坐标系必须与页面文字/解析式零重叠")
        }
        let distPlotToEq = StrokeSynthesizer.rectEdgeDistance(plotRect, eqRect)
        let distPlotToLeft = abs(plotRect.midX - farLeftBlank.midX)
        XCTAssertLessThanOrEqual(distPlotToEq, 55, "画出的椭圆坐标系应紧邻右侧椭圆解析式（当前距离=\(distPlotToEq)）")
        XCTAssertLessThan(distPlotToEq, distPlotToLeft * 0.35, "到关联椭圆解析式的距离应远小于到左侧远端空白的距离")

        // 2) 调用 draw_shape(kind: .ellipse) 画椭圆（模型初始坐标也乱扔在左侧远端空白，且未填 near_landmark_id）
        var coordShape = RealtimeTurnLayoutCoordinator()
        coordShape.beginTurn(utterance: "帮我画一个椭圆示意图", sceneKey: "slide:proximity_shape", activeLaserBox: nil)
        let shapeCmd = DrawShapeCommand(
            kind: .ellipse,
            center: RealtimeNormPoint(x: 0.20, y: 0.42),
            rx: 0.10,
            ry: 0.07,
            colorHex: "#1E4FB8"
        )
        let shapeStrokes = coordShape.synthesizeNext(
            action: .drawShape(shapeCmd),
            baseContext: baseCtx,
            sceneKey: "slide:proximity_shape"
        )
        let shapeRect = shapeStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(shapeRect.isEmpty)
        for obs in avoidRects {
            XCTAssertFalse(shapeRect.intersects(obs), "几何椭圆必须与所有页面文字/解析式零重叠")
        }
        let distShapeToEq = StrokeSynthesizer.rectEdgeDistance(shapeRect, eqRect)
        XCTAssertLessThanOrEqual(distShapeToEq, 60, "几何椭圆也必须紧邻右侧椭圆解析式，而非留在远端左侧空白")
        XCTAssertGreaterThan(shapeRect.midX, 500, "椭圆应落在右侧椭圆解析式正下方/邻近区域")

        // 3) 若用户明确口述方位（如「在左上角画一个椭圆」），则尊重用户显式方位不强行拉去右侧
        var coordExplicitLeft = RealtimeTurnLayoutCoordinator()
        coordExplicitLeft.beginTurn(utterance: "在左上角画一个椭圆", sceneKey: "slide:explicit_left", activeLaserBox: nil)
        let leftShapeStrokes = coordExplicitLeft.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .ellipse, center: RealtimeNormPoint(x: 0.18, y: 0.26), rx: 0.08, ry: 0.05)),
            baseContext: baseCtx,
            sceneKey: "slide:explicit_left"
        )
        let leftRect = leftShapeStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertLessThan(leftRect.midX, 420, "用户明说在左上角画时应尊重显式方位留在左侧")
    }

    // MARK: 16. 双 AI 并行架构（视觉排版导演 AI + 单轮统一便签绑定 + 尊重 AI 位置与样式决策）全链路回归

    func testSpatialLayoutDirectorMultiProtocolRequestsJSONParsingAndTimeoutDegradation() async throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let lm = RealtimePageLandmark.fromBBox1000(
            id: "L1", kind: .formula, label: "x^2/25 + y^2/16 = 1",
            x0: 580, y0: 180, x1: 820, y1: 235
        )
        let activeNote = RealtimeActiveStickyNoteSummary(
            id: "note-uuid-1",
            title: "椭圆笔记",
            bounds: RealtimeNormRect(x: 0.52, y: 0.30, width: 0.36, height: 0.32),
            isPeeled: false,
            style: RealtimeStickyNoteStyle.warmButter.rawValue,
            remainingWriteHeightPt: 140,
            hasInk: true
        )
        let summary = SpatialLayoutSceneSummary(
            utterance: "写出椭圆离心率的完整推导步骤",
            surfaceKind: "html",
            viewportSize: viewport.size,
            safeBounds1000: [40, 85, 940, 840],
            pageLandmarks: [lm],
            occupiedBoxes1000: [[60, 100, 520, 620]],
            blankZones1000: [[540, 260, 930, 760]],
            activeStickyNotes: [activeNote],
            laserBox1000: [120, 300, 380, 520],
            laserGesture: .circle,
            laserIsBlank: true
        )
        let summaryJSON = summary.toPromptJSON()
        XCTAssertTrue(summaryJSON.contains("\"page_landmarks\""))
        XCTAssertTrue(summaryJSON.contains("\"active_sticky_notes\""))
        XCTAssertTrue(summaryJSON.contains("\"short_id\":\"S1\""))
        XCTAssertTrue(summaryJSON.contains("\"remaining_write_height_pt\":140"))
        XCTAssertTrue(summaryJSON.contains("\"blank_zones\""))

        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

        // 1) OpenAI 标准兼容模型：包含 temperature、max_tokens=450、stream=false 与 image_url
        let openAICfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o",
            apiKey: "sk-openai"
        )
        let openAIReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: openAICfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(openAIReq.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openAIReq.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai")
        let openAIBody = try XCTUnwrap(openAIReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(openAIBody["stream"] as? Bool, false)
        XCTAssertEqual(openAIBody["max_tokens"] as? Int, 450)
        XCTAssertNotNil(openAIBody["temperature"])
        let openAIMsgs = try XCTUnwrap(openAIBody["messages"] as? [[String: Any]])
        let openAIContent = try XCTUnwrap(openAIMsgs.last?["content"] as? [[String: Any]])
        XCTAssertTrue(openAIContent.contains { ($0["type"] as? String) == "image_url" })

        // 2) Kimi Code k3.2-flash：严禁携带 temperature，使用 reasoning_effort="low"、max_tokens >= 1600（防思考吃光正文）且保留视觉输入
        let kimiCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.kimi.com/coding/v1",
            model: "k3.2-flash",
            apiKey: "sk-kimi"
        )
        let kimiReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: kimiCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(kimiReq.url?.absoluteString, "https://api.kimi.com/coding/v1/chat/completions")
        let kimiBody = try XCTUnwrap(kimiReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(kimiBody["temperature"], "Kimi k3.2-flash 导演线程请求严禁下发自定义 temperature")
        XCTAssertEqual(kimiBody["reasoning_effort"] as? String, "low")
        XCTAssertGreaterThanOrEqual(kimiBody["max_tokens"] as? Int ?? 0, 1600, "开启 low 思考的 Kimi k3.2-flash 须抬高 max_tokens 防止思考 token 饿死 JSON 正文")
        XCTAssertEqual(kimiBody["stream"] as? Bool, false)

        // 2b) OpenAI o3-mini / gpt-5：须改发 max_completion_tokens（>= 1600）且绝不发 max_tokens / temperature
        let o3Cfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "o3-mini",
            apiKey: "sk-o3"
        )
        let o3Req = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: o3Cfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        let o3Body = try XCTUnwrap(o3Req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(o3Body["max_tokens"], "OpenAI 推理系列严禁下发 max_tokens 以免触发 HTTP 400")
        XCTAssertNil(o3Body["temperature"], "OpenAI 推理系列严禁下发自定义 temperature")
        XCTAssertGreaterThanOrEqual(o3Body["max_completion_tokens"] as? Int ?? 0, 1600)
        XCTAssertEqual(o3Body["reasoning_effort"] as? String, "low")

        // 3) Gemini 原生（gemini-4-helium + 原生 Live 音频模型自动回落常规模型）：:generateContent、minimal 思考预算保护 (>=1600)
        let geminiLiveCfg = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            model: "gemini-2.5-flash-native-audio-preview-12-2025",
            fallbackModel: "gemini-4-helium",
            apiKey: "AIza-gemini"
        )
        let geminiReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: geminiLiveCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(
            geminiReq.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-4-helium:generateContent"
        )
        XCTAssertEqual(geminiReq.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-gemini")
        let geminiBody = try XCTUnwrap(geminiReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let geminiGen = try XCTUnwrap(geminiBody["generationConfig"] as? [String: Any])
        XCTAssertGreaterThanOrEqual(geminiGen["maxOutputTokens"] as? Int ?? 0, 1600, "开启 minimal 思考的 Gemini 3/4 须保证输出上限不被思考吃光")
        let geminiThink = try XCTUnwrap(geminiGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(geminiThink["thinkingLevel"] as? String, "minimal")

        // 3b) Gemini 2.5 Pro（最小 thinkingBudget=1024）：maxOutputTokens 必须 >= max(1600, budget+600)，杜绝 400 / 空正文
        let gemini25ProCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent",
            model: "gemini-2.5-pro",
            apiKey: "AIza-25pro"
        )
        let gemini25ProReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: gemini25ProCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(
            gemini25ProReq.url?.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent",
            "baseURL 已含 :generateContent 时不得重复拼接"
        )
        let g25Body = try XCTUnwrap(gemini25ProReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        let g25Gen = try XCTUnwrap(g25Body["generationConfig"] as? [String: Any])
        let g25Think = try XCTUnwrap(g25Gen["thinkingConfig"] as? [String: Any])
        let g25Budget = try XCTUnwrap(g25Think["thinkingBudget"] as? Int)
        XCTAssertGreaterThan(g25Budget, 0)
        XCTAssertGreaterThanOrEqual(g25Gen["maxOutputTokens"] as? Int ?? 0, max(1600, g25Budget + 600))

        // 3c) Gemini 自定义 generationPath 与 Ollama /v1 端点防重复拼接
        let geminiOverrideCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .google,
            baseURL: "https://proxy.example.com",
            generationPath: "/custom/gemini:generateContent",
            model: "gemini-2.5-flash",
            apiKey: "AIza-override"
        )
        let geminiOverrideReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: geminiOverrideCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(geminiOverrideReq.url?.absoluteString, "https://proxy.example.com/custom/gemini:generateContent")

        let ollamaV1Cfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .ollama,
            baseURL: "http://127.0.0.1:11434/v1/",
            model: "qwen3:8b",
            apiKey: ""
        )
        let ollamaReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: ollamaV1Cfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(ollamaReq.url?.absoluteString, "http://127.0.0.1:11434/v1/chat/completions", "Ollama baseURL 已以 /v1 结尾时严禁拼出 /v1/v1/chat/completions")

        // 4) Anthropic Claude：/messages、x-api-key、max_tokens=450、不启用长 thinking、携带 base64 图像块
        let claudeCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514",
            apiKey: "sk-ant"
        )
        let claudeReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: claudeCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(claudeReq.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(claudeReq.value(forHTTPHeaderField: "x-api-key"), "sk-ant")
        let claudeBody = try XCTUnwrap(claudeReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(claudeBody["max_tokens"] as? Int, 450)
        XCTAssertEqual(claudeBody["stream"] as? Bool, false)
        XCTAssertNil(claudeBody["thinking"], "导演线程应关闭 Anthropic 长思考以极速返回")

        // 5) DeepSeek：/chat/completions、thinking.disabled、纯文本（不下发 image_url）
        let dsCfg = RealtimeSessionConfig(
            transportKind: .streamingFallback,
            protocolKind: .deepseek,
            baseURL: "https://api.deepseek.com",
            model: "deepseek-chat",
            apiKey: "sk-ds"
        )
        let dsReq = try SpatialLayoutDirectorClient.buildDirectorRequest(
            config: dsCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG
        )
        XCTAssertEqual(dsReq.url?.absoluteString, "https://api.deepseek.com/chat/completions")
        let dsBody = try XCTUnwrap(dsReq.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual((dsBody["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        let dsMsgs = try XCTUnwrap(dsBody["messages"] as? [[String: Any]])
        XCTAssertTrue(dsMsgs.last?["content"] is String, "DeepSeek 导演请求应以纯文本结构化摘要发送，不塞 image_url")

        // 6) 宽松 JSON 解析（含 <think> + Markdown ```json 代码块 + 尾逗号 + 驼峰/蛇形混排容错）
        let fencedRaw = """
        <think>页面文字密集，适合在右侧贴一张豆绿便签，用酒红钢笔写推导。</think>
        好的，排版决策如下：
        ```json
        {
          "placement_mode": "stickyNote",
          "shouldCreateStickyNote": true,
          "sticky_note_plan": {
            "rect_1000": [520, 220, 920, 620],
            "style": "sageMint",
            "title": "椭圆离心率推导",
          },
          "typography": {
            "font_size": 21,
            "line_width": 2.2,
            "pen_tool": "fountain_pen",
            "color_hex": "#8B2635",
          },
          "reason": "文字密集，右侧贴便签不遮原方程",
        }
        ```
        """
        let parsed = try XCTUnwrap(SpatialLayoutDirective.parse(fromRawText: fencedRaw))
        XCTAssertEqual(parsed.placementMode, .stickyNote)
        XCTAssertTrue(parsed.shouldCreateStickyNote)
        XCTAssertEqual(parsed.stickyNotePlan?.rect1000, [520, 220, 920, 620])
        XCTAssertEqual(parsed.stickyNotePlan?.style, .sageMint)
        XCTAssertEqual(parsed.stickyNotePlan?.title, "椭圆离心率推导")
        XCTAssertEqual(parsed.typography?.fontSize, 21)
        XCTAssertEqual(parsed.typography?.lineWidth, 2.2)
        XCTAssertEqual(parsed.typography?.penTool, .fountainPen)
        XCTAssertEqual(parsed.typography?.colorHex, "#8B2635")

        // 缺省 placement_mode 但提供 write_region_1000 时应自动容错推断为 blankCanvas；"none"/"speech_only" 明确解析为 PlacementMode.none
        let inferredBlank = try XCTUnwrap(SpatialLayoutDirective.parse(fromRawText: ##"{"write_region_1000":[100,200,450,500],"typography":{"pen_tool":"marker","color":"#2E6F40"}}"##))
        XCTAssertEqual(inferredBlank.placementMode, .blankCanvas)
        XCTAssertEqual(inferredBlank.typography?.penTool, .marker)
        let parsedNone = try XCTUnwrap(SpatialLayoutDirective.parse(fromRawText: #"{"placement_mode":"speech_only","reason":"纯语音回答"}"#))
        XCTAssertEqual(parsedNone.placementMode, SpatialLayoutDirective.PlacementMode.none)
        XCTAssertFalse(parsedNone.hasActivePlacement)

        // 7) 端到端 Mock 客户端：HTTP 400（temperature / max_tokens / effort）均先剥离或切换参数且保留视觉输入，绝不误关 sessionDisablesVision
        final class RequestRecorder: @unchecked Sendable {
            let lock = NSLock()
            var bodies: [[String: Any]] = []
            func record(_ req: URLRequest) -> Int {
                let obj = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                return lock.withLock {
                    bodies.append(obj)
                    return bodies.count
                }
            }
        }
        let recorder = RequestRecorder()
        let retryClient = SpatialLayoutDirectorClient { req in
            let n = recorder.record(req)
            let url = req.url ?? URL(string: "https://api.kimi.com/coding/v1/chat/completions")!
            if n == 1 {
                let errResp = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":{"message":"unsupported parameter: max_tokens, use max_completion_tokens"}}"#.utf8), errResp)
            }
            if n == 2 {
                let errResp = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"error":{"message":"unsupported parameter effort value"}}"#.utf8), errResp)
            }
            let okResp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let replyObj: [String: Any] = [
                "choices": [[
                    "message": [
                        "content": fencedRaw
                    ]
                ]]
            ]
            let replyData = try JSONSerialization.data(withJSONObject: replyObj)
            return (replyData, okResp)
        }
        let recovered = await retryClient.requestDirective(
            config: kimiCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG,
            timeoutSeconds: 2.0
        )
        XCTAssertEqual(recovered?.placementMode, .stickyNote)
        let recordedBodies = recorder.lock.withLock { recorder.bodies }
        XCTAssertEqual(recordedBodies.count, 3, "应先切换 max_completion_tokens、再剥离 effort 思考参数，第三次成功")
        XCTAssertNotNil(recordedBodies[1]["max_completion_tokens"], "第 2 次重试应切换为 max_completion_tokens")
        XCTAssertNil(recordedBodies[2]["reasoning_effort"], "第 3 次重试应剥离 effort 参数")
        let finalMsgs = try XCTUnwrap(recordedBodies[2]["messages"] as? [[String: Any]])
        let finalUserContent = try XCTUnwrap(finalMsgs.last?["content"] as? [[String: Any]])
        XCTAssertTrue(
            finalUserContent.contains { ($0["type"] as? String) == "image_url" },
            "参数类 HTTP 400 重试绝不可误把视觉图像输入永久关闭！"
        )

        let slowClient = SpatialLayoutDirectorClient { _ in
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let url = URL(string: "https://api.kimi.com/coding/v1/chat/completions")!
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("{}".utf8), resp)
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let timedOut = await slowClient.requestDirective(
            config: kimiCfg,
            summary: summary,
            gridAnnotatedJPEGData: sampleJPEG,
            timeoutSeconds: 0.12
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        XCTAssertNil(timedOut, "导演 AI 超过软超时应平滑降级返回 nil，绝不阻塞线程 1")
        XCTAssertLessThan(elapsed, 0.75, "软超时应快速返回而非死等 2 秒")

        // 验证导演 AI 提示词已显式包含便签内画图字段与防压标题约束
        let directorPrompt = SpatialLayoutDirectorClient.systemPrompt()
        XCTAssertTrue(directorPrompt.contains("draw_diagram_in_sticky_note"))
        XCTAssertTrue(directorPrompt.contains("plot_region_1000=null") || directorPrompt.contains("plot_region_1000"))
    }

    func testStickyNoteWithHyperbolaDiagramKeepsAllInkInsideSameNoteZeroMainCanvasLeak() throws {
        // 精确复现真机录屏 00:36-01:18 现场：
        // 页面左上角有 "SECTION 02 学·记 原书知识要点交互对照表" 标题，右侧已有便签 S1（"用便签讲解双曲线"）。
        // 用户要求「把双曲线推导写进便签并画出双曲线图像」-> 文字与双曲线必须全落入同一张便签内，主画布 0 泄漏、绝不压 SECTION 02 标题！
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let section02TitleLM = RealtimePageLandmark.fromBBox1000(
            id: "L1", kind: .heading, label: "SECTION 02 学·记 原书知识要点交互对照表",
            x0: 30, y0: 110, x1: 430, y1: 185
        )
        let section02Rect = section02TitleLM.rect(in: viewport)
        let existingStickyRect = CGRect(x: 430, y: 78, width: 345, height: 580)
        let existingNoteSummary = RealtimeActiveStickyNoteSummary(
            id: "sticky-hyperbola-S1",
            title: "用便签讲解双曲线",
            bounds: RealtimeNormRect.from(rect: existingStickyRect, in: viewport),
            isPeeled: false,
            style: "warmButter",
            remainingWriteHeightPt: 360,
            hasInk: true
        )

        let hyperbolaPlotAction = RealtimeCanvasAction.drawAxesPlot(DrawAxesPlotCommand(
            // 内容 AI 故意给了一个压在左上角 SECTION 02 标题处的错误 bounds，验证双 AI 路由绝不会让它漏到主画布！
            bounds: RealtimeNormRect(x: 0.03, y: 0.10, width: 0.28, height: 0.22),
            xMin: -6, xMax: 6, yMin: -5, yMax: 5,
            conics: [PlotConicSpec(kind: .hyperbola, a: 2, b: 1.5, showAsymptotes: true, showFoci: true, label: "x^2/4 - y^2/2.25 = 1")]
        ))

        // ===== 子场景 1：导演 AI 返回 existing_sticky_note + draw_diagram_in_sticky_note=true + plot_region_1000=null =====
        let directiveRaw = """
        {
          "placement_mode": "existing_sticky_note",
          "should_create_sticky_note": false,
          "target_sticky_note_id": "S1",
          "draw_diagram_in_sticky_note": true,
          "write_region_1000": null,
          "plot_region_1000": null,
          "typography": { "font_size": 20, "line_width": 2.0, "pen_tool": "pen", "color_hex": "#1E4FB8" },
          "reason": "推导与双曲线图均写入已有便签S1"
        }
        """
        let directive1 = try XCTUnwrap(SpatialLayoutDirective.parse(fromRawText: directiveRaw))
        XCTAssertEqual(directive1.placementMode, .existingStickyNote)
        XCTAssertEqual(directive1.targetStickyNoteID, "S1")
        XCTAssertEqual(directive1.drawDiagramInStickyNote, true)
        XCTAssertNil(directive1.plotRegion1000)

        var router1 = RealtimeDualAITurnRouter()
        router1.beginTurn()
        router1.applyLayoutDirective(directive1)

        var mainCanvasStrokesCount = 0
        var stickyBodySize = CGSize(width: existingStickyRect.width, height: existingStickyRect.height - StickyNoteAnnotation.headerHeight)
        var stickyMaxY: CGFloat = 0

        let writeAction = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: #"双曲线标准方程：\frac{x^2}{a^2} - \frac{y^2}{b^2} = 1，渐近线 y = \pm \frac{b}{a}x"#,
            anchor: RealtimeNormPoint(x: 0.05, y: 0.14),
            anchorMode: .viewport
        ))
        let rWrite = router1.routeAction(writeAction, existingNotes: [existingNoteSummary], viewportBounds: viewport)
        guard case .appendTextToStickyNote(let writeTargetID, let writeText, let writeColor, let writeFont, let writeLW, let writeTool) = rWrite else {
            return XCTFail("推导文字必须路由至已有便签 S1，实际为 \(rWrite)")
        }
        XCTAssertEqual(writeTargetID, "sticky-hyperbola-S1")
        let textSynth = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: writeText,
            noteRect: CGRect(origin: .zero, size: stickyBodySize),
            headerHeight: 0,
            fontSizePt: writeFont,
            colorHex: writeColor,
            tool: writeTool,
            lineWidth: writeLW
        )
        XCTAssertFalse(textSynth.strokes.isEmpty)
        stickyMaxY = textSynth.inkBounds.maxY
        stickyBodySize.height = max(stickyBodySize.height, textSynth.finalNoteRect.height)

        let rPlot = router1.routeAction(hyperbolaPlotAction, existingNotes: [existingNoteSummary], viewportBounds: viewport)
        guard case .appendDiagramToStickyNote(let plotTargetID, let diagAct, let diagTypo) = rPlot else {
            mainCanvasStrokesCount += 1
            return XCTFail("双曲线图像必须路由至同一便签 S1 内部，绝不可漏到主画布压住 SECTION 02！实际路由：\(rPlot)")
        }
        XCTAssertEqual(plotTargetID, "sticky-hyperbola-S1")
        let diagramSynth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
            action: diagAct,
            noteRect: CGRect(origin: .zero, size: stickyBodySize),
            headerHeight: 0,
            startYOffset: stickyMaxY + 14.0,
            typography: diagTypo
        )
        XCTAssertEqual(mainCanvasStrokesCount, 0, "主画布笔迹数必须严格为 0，绝不压 SECTION 02 标题")
        XCTAssertGreaterThan(diagramSynth.strokes.count, 10, "便签内双曲线必须完整包含坐标轴、双支曲线、渐近线与焦点")
        XCTAssertGreaterThan(diagramSynth.inkBounds.minY, textSynth.inkBounds.maxY, "便签内双曲线必须工整紧接文字下方零重叠")
        XCTAssertGreaterThanOrEqual(diagramSynth.inkBounds.minX, 0)
        XCTAssertLessThanOrEqual(diagramSynth.inkBounds.maxX, stickyBodySize.width)
        XCTAssertLessThanOrEqual(diagramSynth.inkBounds.maxY, diagramSynth.finalNoteRect.height)

        // ===== 子场景 2：即使导演 AI 对 existing_sticky_note 误把 plot_region_1000 填在 S1 内部，或导演 AI 超时返回 nil =====
        // 2a) existing_sticky_note 但误填了落在 S1 内部的 plot_region_1000（此前因 stickyNotePlan==nil 会被误判为独立外置 plotRegion！）
        let overlapDirective = SpatialLayoutDirective(
            placementMode: .existingStickyNote,
            targetStickyNoteID: "S1",
            plotRegion1000: [440, 260, 740, 560]
        )
        var router2a = RealtimeDualAITurnRouter()
        router2a.beginTurn()
        router2a.applyLayoutDirective(overlapDirective)
        let r2a = router2a.routeAction(hyperbolaPlotAction, existingNotes: [existingNoteSummary], viewportBounds: viewport)
        if case .appendDiagramToStickyNote(let tid, _, _) = r2a {
            XCTAssertEqual(tid, "sticky-hyperbola-S1")
        } else {
            XCTFail("existing_sticky_note 且 plot_region_1000 落在便签 S1 内部时，必须画进 S1 而非泄漏到主画布，实际为 \(r2a)")
        }

        // 2b) 导演 AI 超时返回 nil，但内容 AI 本轮先发了 sticky_note(append) 绑定 S1，接着发 draw_axes_plot
        var router2b = RealtimeDualAITurnRouter()
        router2b.beginTurn()
        router2b.applyLayoutDirective(nil)
        _ = router2b.routeAction(
            .stickyNote(StickyNoteActionCommand(op: .append, stickyNoteID: "sticky-hyperbola-S1", text: "焦点 F₁(-c,0), F₂(c,0)")),
            existingNotes: [existingNoteSummary],
            viewportBounds: viewport
        )
        let r2b = router2b.routeAction(hyperbolaPlotAction, existingNotes: [existingNoteSummary], viewportBounds: viewport)
        if case .appendDiagramToStickyNote(let tid, _, _) = r2b {
            XCTAssertEqual(tid, "sticky-hyperbola-S1")
        } else {
            XCTFail("导演 AI 超时降级时，只要本轮已绑定 activeTurnStickyNoteID，紧随其后的 draw_axes_plot 仍必须画进同一便签！实际为 \(r2b)")
        }

        // ===== 子场景 3：用户明确要求「便签写推导，把双曲线画在便签左边空白处」-> 忠实画在避开 SECTION 02 的 plot_region_1000 =====
        let sidePlotDirective = SpatialLayoutDirective(
            placementMode: .existingStickyNote,
            targetStickyNoteID: "S1",
            drawDiagramInStickyNote: false,
            plotRegion1000: [60, 420, 380, 720]
        )
        var router3 = RealtimeDualAITurnRouter()
        router3.beginTurn()
        router3.applyLayoutDirective(sidePlotDirective)
        let r3 = router3.routeAction(hyperbolaPlotAction, existingNotes: [existingNoteSummary], viewportBounds: viewport)
        guard case .drawOnMainCanvas(let mainAct, let mainDir) = r3 else {
            return XCTFail("导演 AI 明确 draw_diagram_in_sticky_note=false 且给出便签外 plot_region_1000 时应画在主画布指定空白处，实际为 \(r3)")
        }
        let sideCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: [section02Rect, existingStickyRect],
            pageLandmarks: [section02TitleLM],
            layoutDirective: mainDir
        )
        let sideStrokes = StrokeSynthesizer.synthesize(action: mainAct, context: sideCtx)
        let sideRect = sideStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(sideRect.isEmpty)
        XCTAssertFalse(sideRect.intersects(section02Rect), "外置 plot_region_1000 画出的双曲线绝不得压住 SECTION 02 标题")
        let expectedSideZone = try XCTUnwrap(sidePlotDirective.plotRegion(in: viewport))
        XCTAssertEqual(sideRect.midX, expectedSideZone.midX, accuracy: 12.0)
        XCTAssertEqual(sideRect.midY, expectedSideZone.midY, accuracy: 12.0)
    }

    func testSpatialLayoutGridOverlayRendererPreservesDimensionsAndProducesNonEmptyJPEG() throws {
        let imgW = 640
        let imgH = 480
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: imgW,
            height: imgH,
            bitsPerComponent: 8,
            bytesPerRow: imgW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.99, green: 0.985, blue: 0.97, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        ctx.setFillColor(red: 0.14, green: 0.24, blue: 0.56, alpha: 1.0)
        ctx.fill(CGRect(x: 360, y: 310, width: 170, height: 48))
        let baseImage = try XCTUnwrap(ctx.makeImage())
        let baseJPEG = try XCTUnwrap(SpatialLayoutGridOverlayRenderer.encodeJPEG(baseImage, quality: 0.75))

        let landmarks = [
            RealtimePageLandmark.fromBBox1000(id: "L1", kind: .formula, label: "x^2/25 + y^2/16 = 1", x0: 560, y0: 240, x1: 830, y1: 340),
            RealtimePageLandmark.fromBBox1000(id: "L2", kind: .heading, label: "椭圆标准方程", x0: 80, y0: 60, x1: 380, y1: 110)
        ]
        let stickyNotes = [
            RealtimeActiveStickyNoteSummary(
                id: "sticky-1",
                title: "草稿便签",
                bounds: RealtimeNormRect(x: 0.55, y: 0.48, width: 0.36, height: 0.32),
                isPeeled: false,
                style: "warmButter"
            )
        ]
        let laserBox = RealtimeNormRect(x: 0.12, y: 0.42, width: 0.26, height: 0.24)
        let laserPoints = [
            RealtimeNormPoint(x: 0.15, y: 0.46),
            RealtimeNormPoint(x: 0.35, y: 0.46),
            RealtimeNormPoint(x: 0.35, y: 0.64),
            RealtimeNormPoint(x: 0.15, y: 0.64),
            RealtimeNormPoint(x: 0.15, y: 0.46)
        ]
        let recentFig = RealtimeNormRect(x: 0.14, y: 0.18, width: 0.24, height: 0.20)

        let overlaidCG = try XCTUnwrap(SpatialLayoutGridOverlayRenderer.renderGridOverlay(
            baseImage: baseImage,
            pageLandmarks: landmarks,
            activeStickyNotes: stickyNotes,
            laserBox: laserBox,
            laserPoints: laserPoints,
            recentAIFigureBox: recentFig
        ))
        XCTAssertEqual(overlaidCG.width, imgW, "叠加 0..1000 网格后宽度必须与原图严格一致")
        XCTAssertEqual(overlaidCG.height, imgH, "叠加 0..1000 网格后高度必须与原图严格一致")

        let overlaidJPEG = try XCTUnwrap(SpatialLayoutGridOverlayRenderer.renderGridOverlayJPEG(
            fromJPEGData: baseJPEG,
            pageLandmarks: landmarks,
            activeStickyNotes: stickyNotes,
            laserBox: laserBox,
            laserPoints: laserPoints,
            recentAIFigureBox: recentFig
        ))
        XCTAssertGreaterThan(overlaidJPEG.count, 2000, "输出 JPEG 必须非空且包含完整网格与刻度细节")
        XCTAssertNotEqual(overlaidJPEG, baseJPEG, "叠加网格与标注后图像内容必须发生真实渲染变化")

        let decodedBack = try XCTUnwrap(SpatialLayoutGridOverlayRenderer.decodeImage(from: overlaidJPEG))
        XCTAssertEqual(decodedBack.width, imgW)
        XCTAssertEqual(decodedBack.height, imgH)
    }

    func testSameTurnEmptyStickyNoteCreateFollowedByWriteInkBindsSingleNoteWithZeroMainCanvasLeak() throws {
        // 精确复现线上顽疾：内容 AI 在同一轮先发空 sticky_note(create)，紧接着发多条不带 sticky_note_id 的 write_ink，
        // 甚至误发第二条重复 sticky_note(create) -> 必须全部自动绑定到本轮唯一便签内，0 重复便签，0 主画布泄漏！
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)

        struct SimulatedStickyNote {
            var id: String
            var title: String
            var style: RealtimeStickyNoteStyle
            var viewportRect: CGRect
            var writableSize: CGSize
            var contentInkMaxY: CGFloat
            var strokes: [SynthesizedStroke]
        }

        var notes: [SimulatedStickyNote] = []
        var mainCanvasStrokes: [SynthesizedStroke] = []
        var router = RealtimeDualAITurnRouter()
        router.beginTurn()

        func currentSummaries() -> [RealtimeActiveStickyNoteSummary] {
            notes.map { n in
                RealtimeActiveStickyNoteSummary(
                    id: n.id,
                    title: n.title,
                    bounds: RealtimeNormRect.from(rect: n.viewportRect, in: viewport),
                    isPeeled: false,
                    style: n.style.rawValue,
                    remainingWriteHeightPt: Double(max(0, n.writableSize.height - n.contentInkMaxY)),
                    hasInk: !n.strokes.isEmpty
                )
            }
        }

        let actions: [RealtimeCanvasAction] = [
            // 1) 空便签创建（无 text）
            .stickyNote(StickyNoteActionCommand(op: .create, title: "椭圆推导", style: .warmButter, text: nil)),
            // 2) 紧接一条不带 sticky_note_id 的普通 write_ink
            .writeInk(WriteInkCommand(text: "解：由椭圆标准方程得 a = 5, b = 4", anchor: RealtimeNormPoint(x: 0.15, y: 0.25), anchorMode: .viewport, fontSizePt: 26)),
            // 3) 再紧接第二条普通 write_ink
            .writeInk(WriteInkCommand(text: #"故 c = \sqrt{a^2 - b^2} = 3，e = \frac{c}{a} = \frac{3}{5}"#, anchor: RealtimeNormPoint(x: 0.15, y: 0.40), anchorMode: .viewport, fontSizePt: 26)),
            // 4) 同轮重复发 sticky_note(create) 写结论 -> 严禁建第二张便签，应自动追加至同一便签
            .stickyNote(StickyNoteActionCommand(op: .create, title: "不要重复建", text: "答：焦距 2c = 6"))
        ]

        var prevStepMaxY: CGFloat = 0
        for action in actions {
            let route = router.routeAction(action, existingNotes: currentSummaries(), viewportBounds: viewport)
            switch route {
            case .createStickyNote(let spec):
                let noteID = "note-\(notes.count + 1)"
                let rect = spec.preferredViewportRect ?? CGRect(x: 520, y: 180, width: 320, height: 180)
                let bodySize = CGSize(width: rect.width, height: max(120, rect.height - StickyNoteAnnotation.headerHeight))
                var strokes: [SynthesizedStroke] = []
                var inkMaxY: CGFloat = 0
                var finalBodyH = bodySize.height
                if let text = spec.text, !text.isEmpty {
                    let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                        text: text,
                        noteRect: CGRect(origin: .zero, size: bodySize),
                        headerHeight: 0,
                        fontSizePt: spec.fontSizePt,
                        colorHex: spec.colorHex,
                        tool: spec.penTool,
                        lineWidth: spec.lineWidth
                    )
                    strokes = synth.strokes
                    inkMaxY = synth.inkBounds.isNull ? 0 : synth.inkBounds.maxY
                    finalBodyH = synth.finalNoteRect.height
                }
                notes.append(SimulatedStickyNote(
                    id: noteID,
                    title: spec.title ?? "便签",
                    style: spec.style,
                    viewportRect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: finalBodyH + StickyNoteAnnotation.headerHeight),
                    writableSize: CGSize(width: bodySize.width, height: finalBodyH),
                    contentInkMaxY: inkMaxY,
                    strokes: strokes
                ))
                router.bindActiveTurnStickyNote(id: noteID)

            case .appendTextToStickyNote(let targetID, let text, let colorHex, let fontSizePt, let lineWidth, let penTool):
                let idx = try XCTUnwrap(notes.firstIndex(where: { $0.id == targetID }), "必须命中同轮绑定的唯一便签")
                let startY: CGFloat = notes[idx].contentInkMaxY > 1 ? (notes[idx].contentInkMaxY + 14) : 12
                let synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                    text: text,
                    noteRect: CGRect(origin: .zero, size: notes[idx].writableSize),
                    headerHeight: 0,
                    startYOffset: startY,
                    fontSizePt: fontSizePt,
                    colorHex: colorHex,
                    tool: penTool,
                    lineWidth: lineWidth
                )
                XCTAssertFalse(synth.strokes.isEmpty)
                if prevStepMaxY > 0 {
                    XCTAssertGreaterThan(synth.inkBounds.minY, prevStepMaxY + 2, "同轮后续步骤必须紧接 contentInkMaxY 往下排布，严禁叠字")
                }
                prevStepMaxY = synth.inkBounds.maxY
                notes[idx].strokes.append(contentsOf: synth.strokes)
                notes[idx].contentInkMaxY = synth.inkBounds.maxY
                notes[idx].writableSize.height = max(notes[idx].writableSize.height, synth.finalNoteRect.height)

            case .drawOnMainCanvas(let act, _):
                let s = StrokeSynthesizer.synthesize(action: act, context: StrokeSynthesisAnchorContext(viewportBounds: viewport))
                mainCanvasStrokes.append(contentsOf: s)

            default:
                XCTFail("未预期的路由结果：\(route)")
            }
        }

        XCTAssertEqual(notes.count, 1, "同轮创建空便签 + 多次 write_ink + 重复 create 必须严格只建 1 张便签，零重复便签")
        XCTAssertEqual(mainCanvasStrokes.count, 0, "普通 write_ink 必须 100% 写入同轮便签，严禁泄漏到主画布")
        XCTAssertGreaterThan(notes[0].strokes.count, 35, "全部 3 段推导笔迹必须完整落在便签内部")
        let unionLocal = notes[0].strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThanOrEqual(unionLocal.minX, 0)
        XCTAssertLessThanOrEqual(unionLocal.maxX, notes[0].writableSize.width)
        XCTAssertGreaterThanOrEqual(unionLocal.minY, 0)
        XCTAssertLessThanOrEqual(unionLocal.maxY, notes[0].writableSize.height)

        // 明确针对页面已有公式的原位标注（targetLandmarkID + annotateExisting）不被吸进便签，仍走主画布
        let explicitFormulaMark = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: "✓",
            targetLandmarkID: "L1",
            annotateExisting: true
        ))
        let markRoute = router.routeAction(explicitFormulaMark, existingNotes: currentSummaries(), viewportBounds: viewport)
        if case .drawOnMainCanvas = markRoute {
            // 符合预期
        } else {
            XCTFail("明确的页面已有公式原位标注不得被拦截进便签，实际路由为 \(markRoute)")
        }
    }

    func testSpatialLayoutDirectorAutonomousStickyNoteTypographyAndBlankCanvasExactPlacement() throws {
        let viewport = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let safeHTML = StrokeSynthesisAnchorContext.defaultHTMLSafeBounds(in: viewport)

        // ===== 场景 A：导演 AI 自主决策 sticky_note（自定义位置/尺寸/色系）+ 笔刷样式，普通 write_ink 忠实执行 =====
        let stickyDirective = SpatialLayoutDirective(
            placementMode: .stickyNote,
            shouldCreateStickyNote: true,
            stickyNotePlan: SpatialLayoutDirective.StickyNotePlan(
                rect1000: [520, 220, 920, 620],
                style: .sageMint,
                title: "导演定制便签"
            ),
            typography: SpatialLayoutDirective.Typography(
                fontSize: 21,
                lineWidth: 2.2,
                penTool: .fountainPen,
                colorHex: "#8B2635"
            ),
            reason: "页面密集，右侧贴豆绿便签"
        )

        var stickyRouter = RealtimeDualAITurnRouter()
        stickyRouter.beginTurn()
        stickyRouter.applyLayoutDirective(stickyDirective)

        // 内容 AI 只发普通 write_ink（默认蓝色 #1E4FB8、28pt、pen）
        let plainWrite1 = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: "第一步：a = 5，b = 4",
            anchor: RealtimeNormPoint(x: 0.10, y: 0.20),
            anchorMode: .viewport,
            colorHex: "#1E4FB8",
            fontSizePt: 28,
            tool: .pen
        ))
        let route1 = stickyRouter.routeAction(plainWrite1, existingNotes: [], viewportBounds: viewport)
        guard case .createStickyNote(let createSpec) = route1 else {
            return XCTFail("导演 AI 决定 sticky_note 时，普通 write_ink 必须自动创建便签并写入，实际为 \(route1)")
        }
        let expectedNoteRect = try XCTUnwrap(stickyDirective.stickyNoteRect(in: viewport))
        let actualNoteRect = try XCTUnwrap(createSpec.preferredViewportRect)
        XCTAssertEqual(actualNoteRect.minX, expectedNoteRect.minX, accuracy: 0.5)
        XCTAssertEqual(actualNoteRect.minY, expectedNoteRect.minY, accuracy: 0.5)
        XCTAssertEqual(actualNoteRect.width, expectedNoteRect.width, accuracy: 0.5)
        XCTAssertEqual(actualNoteRect.height, expectedNoteRect.height, accuracy: 0.5)
        XCTAssertEqual(createSpec.style, .sageMint)
        XCTAssertEqual(createSpec.title, "导演定制便签")
        XCTAssertEqual(createSpec.fontSizePt, 21.0, accuracy: 0.01)
        XCTAssertEqual(createSpec.lineWidth ?? -1, 2.2, accuracy: 0.01)
        XCTAssertEqual(createSpec.penTool, .fountainPen)
        XCTAssertEqual(createSpec.colorHex, "#8B2635")

        let stickyInk = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: createSpec.text ?? "",
            noteRect: CGRect(x: 0, y: 0, width: actualNoteRect.width, height: actualNoteRect.height - StickyNoteAnnotation.headerHeight),
            headerHeight: 0,
            fontSizePt: createSpec.fontSizePt,
            colorHex: createSpec.colorHex,
            tool: createSpec.penTool,
            lineWidth: createSpec.lineWidth
        )
        XCTAssertFalse(stickyInk.strokes.isEmpty)
        XCTAssertEqual(stickyInk.effectiveFontSize, 21.0, accuracy: 0.01)
        XCTAssertTrue(stickyInk.strokes.allSatisfy { $0.colorHex == "#8B2635" }, "便签笔迹必须采用导演 AI 指定的 #8B2635 墨色")
        XCTAssertTrue(stickyInk.strokes.allSatisfy { $0.tool == .fountainPen }, "便签笔迹必须采用导演 AI 指定的 fountainPen 笔刷")
        XCTAssertTrue(stickyInk.strokes.allSatisfy { abs($0.lineWidth - 2.2) < 0.01 }, "便签笔迹粗细必须忠实采用导演 AI 指定的 2.2pt，绝不被程序偷偷压细")

        // 绑定后紧跟第二条 write_ink 与一张便签内简图，均自动落入同一便签
        stickyRouter.bindActiveTurnStickyNote(id: "director-note-1")
        let noteSummary = RealtimeActiveStickyNoteSummary(
            id: "director-note-1",
            title: "导演定制便签",
            bounds: RealtimeNormRect.from(rect: actualNoteRect, in: viewport),
            isPeeled: false,
            style: "sageMint"
        )
        let plainWrite2 = RealtimeCanvasAction.writeInk(WriteInkCommand(text: "第二步：c = 3"))
        let route2 = stickyRouter.routeAction(plainWrite2, existingNotes: [noteSummary], viewportBounds: viewport)
        if case .appendTextToStickyNote(let targetID, let text, let colorHex, let fontSize, let lw, let tool) = route2 {
            XCTAssertEqual(targetID, "director-note-1")
            XCTAssertEqual(text, "第二步：c = 3")
            XCTAssertEqual(colorHex, "#8B2635")
            XCTAssertEqual(fontSize, 21.0, accuracy: 0.01)
            XCTAssertEqual(lw ?? -1, 2.2, accuracy: 0.01)
            XCTAssertEqual(tool, .fountainPen)
        } else {
            XCTFail("第二条 write_ink 必须追加到同一便签，实际为 \(route2)")
        }

        let inNotePlotAction = RealtimeCanvasAction.drawAxesPlot(DrawAxesPlotCommand(
            bounds: RealtimeNormRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3),
            xMin: -4, xMax: 4, yMin: -4, yMax: 4,
            curves: [PlotCurveSpec(expr: "x^2")]
        ))
        let routeDiagram = stickyRouter.routeAction(inNotePlotAction, existingNotes: [noteSummary], viewportBounds: viewport)
        if case .appendDiagramToStickyNote(let targetID, _, _) = routeDiagram {
            XCTAssertEqual(targetID, "director-note-1")
            let diagSynth = StrokeSynthesizer.synthesizeStickyNoteDiagram(
                action: inNotePlotAction,
                noteRect: CGRect(x: 0, y: 0, width: actualNoteRect.width, height: 300),
                startYOffset: stickyInk.nextCursorY,
                typography: stickyDirective.typography
            )
            XCTAssertGreaterThan(diagSynth.strokes.count, 5, "便签内简图必须成功合成完整坐标系与曲线")
            XCTAssertGreaterThan(diagSynth.inkBounds.minY, stickyInk.inkBounds.maxY, "便签内简图应排在文字下方零重叠")
        } else {
            XCTFail("导演 AI 未指定便签外 plotRegion 时，简图应直接路由至便签内部画布")
        }

        // ===== 场景 B：导演 AI 自主决策 blank_canvas -> 精确落入 write_region_1000 / plot_region_1000，绝不被 avoidRects 踢飞 =====
        let blankDirective = SpatialLayoutDirective(
            placementMode: .blankCanvas,
            shouldCreateStickyNote: false,
            writeRegion1000: [100, 260, 460, 560],
            plotRegion1000: [560, 280, 900, 580],
            typography: SpatialLayoutDirective.Typography(
                fontSize: 20,
                lineWidth: 2.4,
                penTool: .marker,
                colorHex: "#2E6F40"
            ),
            reason: "左右空白充裕，左侧写推导右侧画图"
        )
        let expectedWriteRegion = try XCTUnwrap(blankDirective.writeRegion(in: viewport))
        let expectedPlotRegion = try XCTUnwrap(blankDirective.plotRegion(in: viewport))

        // 故意在 avoidRects 塞入覆盖这两个区域的旧矩形并在角落放远端空白与关联主体，验证程序绝不越权把导演 AI 选好的位置踢飞！
        let hostileAvoids = [
            CGRect(x: 90, y: 250, width: 380, height: 320),
            CGRect(x: 550, y: 270, width: 360, height: 320)
        ]
        let distantBlank = CGRect(x: 45, y: 65, width: 420, height: 150)
        let distantSubject = CGRect(x: 60, y: 80, width: 200, height: 48)

        let directorCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: hostileAvoids,
            preferredBlankZones: [distantBlank],
            safeContentBounds: safeHTML,
            subjectProximityRect: distantSubject,
            layoutDirective: blankDirective
        )

        var coord = RealtimeTurnLayoutCoordinator()
        coord.beginTurn(utterance: "写出推导并画抛物线", sceneKey: "slide:director_blank", activeLaserBox: nil)

        // 连续两段 write_ink 在 write_region_1000 内顺序下排且采用导演样式
        let w1 = coord.synthesizeNextWithOutcome(
            action: .writeInk(WriteInkCommand(text: "第一步：y = x^2", anchor: RealtimeNormPoint(x: 0.70, y: 0.12), anchorMode: .viewport, colorHex: "#1E4FB8", fontSizePt: 32)),
            baseContext: directorCtx,
            sceneKey: "slide:director_blank"
        )
        let w1Rect = w1.strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertEqual(w1.writeOutcome?.status, .placedAsRequested)
        XCTAssertFalse(w1.writeOutcome?.crowdedNeedsStickyNote ?? true)
        XCTAssertGreaterThanOrEqual(w1Rect.minX, expectedWriteRegion.minX - 2, "第一段写字必须精确落在导演 AI 指定的 write_region_1000 左界内")
        XCTAssertLessThanOrEqual(w1Rect.maxX, expectedWriteRegion.maxX + 2, "第一段写字必须精确落在导演 AI 指定的 write_region_1000 右界内")
        XCTAssertGreaterThanOrEqual(w1Rect.minY, expectedWriteRegion.minY - 2)
        XCTAssertLessThanOrEqual(w1Rect.maxY, expectedWriteRegion.maxY + 2)
        XCTAssertTrue(w1.strokes.allSatisfy { $0.colorHex == "#2E6F40" && $0.tool == .marker })
        XCTAssertEqual(w1.writeOutcome?.effectiveFontSize ?? 0, 20.0, accuracy: 0.01)

        let w2 = coord.synthesizeNextWithOutcome(
            action: .writeInk(WriteInkCommand(text: "第二步：顶点在原点 (0, 0)")),
            baseContext: directorCtx,
            sceneKey: "slide:director_blank"
        )
        let w2Rect = w2.strokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThan(w2Rect.minY, w1Rect.maxY, "多段连续写字必须在 write_region_1000 内顺排向下不叠字")
        XCTAssertGreaterThanOrEqual(w2Rect.minX, expectedWriteRegion.minX - 2)
        XCTAssertLessThanOrEqual(w2Rect.maxX, expectedWriteRegion.maxX + 2)

        // draw_axes_plot 精确落入 plot_region_1000，绝不被 hostileAvoids 踢到 distantBlank！
        let plotStrokes = coord.synthesizeNext(
            action: .drawAxesPlot(DrawAxesPlotCommand(
                bounds: RealtimeNormRect(x: 0.05, y: 0.05, width: 0.25, height: 0.20),
                xMin: -4, xMax: 4, yMin: -2, yMax: 8,
                curves: [PlotCurveSpec(expr: "x^2")]
            )),
            baseContext: directorCtx,
            sceneKey: "slide:director_blank"
        )
        let plotRect = plotStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertFalse(plotRect.isEmpty)
        XCTAssertEqual(plotRect.midX, expectedPlotRegion.midX, accuracy: 12.0, "坐标系中心 X 必须忠实落在导演 AI 指定的 plot_region_1000 内，绝不被 avoidRects 踢飞")
        XCTAssertEqual(plotRect.midY, expectedPlotRegion.midY, accuracy: 12.0, "坐标系中心 Y 必须忠实落在导演 AI 指定的 plot_region_1000 内")
        XCTAssertGreaterThanOrEqual(plotRect.minX, expectedPlotRegion.minX - 8)
        XCTAssertLessThanOrEqual(plotRect.maxX, expectedPlotRegion.maxX + 8)

        // ===== 场景 C：导演 AI 指定 overlay_target -> 原位精准叠加公式，绝不踢走 =====
        let formulaLM = RealtimePageLandmark.fromBBox1000(
            id: "L3", kind: .formula, label: "x^2/25 + y^2/16 = 1",
            x0: 660, y0: 540, x1: 820, y1: 600
        )
        let overlayDir = SpatialLayoutDirective(
            placementMode: .overlayTarget,
            overlayTargetLandmarkID: "L3",
            typography: SpatialLayoutDirective.Typography(lineWidth: 3.0, penTool: .pen, colorHex: "#E0453A")
        )
        let overlayCtx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            avoidRects: [formulaLM.rect(in: viewport)],
            preferredBlankZones: [distantBlank],
            safeContentBounds: safeHTML,
            pageLandmarks: [formulaLM],
            layoutDirective: overlayDir
        )
        var overlayCoord = RealtimeTurnLayoutCoordinator()
        overlayCoord.beginTurn(utterance: "圈一下这个方程", sceneKey: "slide:dir_overlay", activeLaserBox: nil)
        let overlayStrokes = overlayCoord.synthesizeNext(
            action: .drawShape(DrawShapeCommand(kind: .ellipse, center: RealtimeNormPoint(x: 0.2, y: 0.2), rx: 0.05, ry: 0.03)),
            baseContext: overlayCtx,
            sceneKey: "slide:dir_overlay"
        )
        let overlayRect = overlayStrokes.reduce(CGRect.null) { $0.union($1.boundingRect) }
        let lmRect = formulaLM.rect(in: viewport)
        XCTAssertEqual(overlayRect.midX, lmRect.midX, accuracy: 2.0, "overlay_target 必须原位精准套住 L3 公式")
        XCTAssertEqual(overlayRect.midY, lmRect.midY, accuracy: 2.0)
        XCTAssertTrue(overlayStrokes.allSatisfy { $0.colorHex == "#E0453A" })
    }

    // MARK: - 录屏 Bug 专项回归：多边形（三角形/正方形/八边形）干净直边 + 纸张/PDF/白板视口页内坐标映射

    /// 提取 `SnappedShape` 风格笔迹中的三重角点序列与边段校验：验证角点严格为 3 重叠且全部中间采样点严格共线落在直边上。
    private static func extractSnappedPolygonEdges(from stroke: SynthesizedStroke) -> (corners: [CGPoint], maxEdgeDeviation: CGFloat, monotonicTime: Bool) {
        let pts = stroke.points
        guard pts.count >= 6 else { return ([], .infinity, false) }
        var monotonic = true
        for i in 1..<pts.count {
            if pts[i].timeOffset <= pts[i - 1].timeOffset {
                monotonic = false
                break
            }
        }
        var runs: [(pt: CGPoint, count: Int)] = []
        for p in pts {
            if let last = runs.last, hypot(last.pt.x - p.location.x, last.pt.y - p.location.y) <= 0.05 {
                runs[runs.count - 1].count += 1
            } else {
                runs.append((p.location, 1))
            }
        }
        var corners: [CGPoint] = []
        var between: [CGPoint] = []
        var maxDev: CGFloat = 0
        for run in runs {
            if run.count == 3 {
                if let from = corners.last {
                    let to = run.pt
                    let len = max(hypot(to.x - from.x, to.y - from.y), 1e-6)
                    for mid in between {
                        let cross = abs((to.y - from.y) * mid.x - (to.x - from.x) * mid.y + to.x * from.y - to.y * from.x)
                        maxDev = max(maxDev, cross / len)
                    }
                }
                corners.append(run.pt)
                between.removeAll()
            } else if run.count == 1 {
                between.append(run.pt)
            } else {
                // 非法重复点堆积（例如旧 bug 闭合时写出 7 重叠点）
                return ([], .infinity, monotonic)
            }
        }
        // 闭合多边形首尾重合：去掉闭合终点返回唯一顶点数（即边数 N）
        if corners.count >= 4,
           hypot(corners.first!.x - corners.last!.x, corners.first!.y - corners.last!.y) <= 0.05 {
            corners.removeLast()
        }
        return (corners, maxDev, monotonic)
    }

    func testRecordedVideoTrianglePolylineRendersExactThreeStraightEdgesWithoutCornerChopping() {
        let viewport = CGRect(x: 0, y: 0, width: 1376, height: 1032)
        let ctx = StrokeSynthesisAnchorContext(viewportBounds: viewport)

        // 1) 复现录屏 00:24.467：模型通过 draw_polyline 发出 4 点闭合三角形 [P0, P1, P2, P0]（起点为顶角或左下角）
        let topStartTriangle = RealtimeCanvasAction.drawPolyline(DrawPolylineCommand(
            points: [
                RealtimeNormPoint(x: 500, y: 240),
                RealtimeNormPoint(x: 640, y: 520),
                RealtimeNormPoint(x: 360, y: 520),
                RealtimeNormPoint(x: 500, y: 240)
            ],
            tool: .pen,
            colorHex: "#1E4FB8",
            lineWidth: 2.6
        ))
        let polyStrokes = StrokeSynthesizer.synthesize(action: topStartTriangle, context: ctx)
        XCTAssertEqual(polyStrokes.count, 1, "闭合三角形应合成为 1 条干净闭合直边笔迹，严禁多笔叠加")
        XCTAssertTrue(polyStrokes[0].isSnappedShape, "闭合三角形 polyline 必须升级为直边多边形，严禁 smoothPolyline 切角变形")
        let triCheck = Self.extractSnappedPolygonEdges(from: polyStrokes[0])
        XCTAssertEqual(triCheck.corners.count, 3, "三角形必须严格只有 3 个顶点与 3 条直线边")
        XCTAssertLessThan(triCheck.maxEdgeDeviation, 0.05, "三角形全部采样点必须严格落在 3 条直线边上，零曲线圆角偏移")
        XCTAssertTrue(triCheck.monotonicTime, "控制点 timeOffset 必须严格单调递增防止 PencilKit 吞并角点")

        // 2) draw_shape(kind: "triangle") 即使误传了重复闭合终点与边中点共线冗余点，也必须严格输出 3 条直线边
        let parsed = RealtimeToolSchemaRegistry.parseAction(
            toolName: "draw_shape",
            arguments: [
                "kind": "triangle",
                "points": [
                    ["x": 400, "y": 550],
                    ["x": 500, "y": 550], // 共线多余中点
                    ["x": 600, "y": 550],
                    ["x": 400, "y": 350],
                    ["x": 400, "y": 550]  // 重复闭合起点
                ],
                "color": "#1E4FB8"
            ]
        )
        XCTAssertNotNil(parsed)
        let shapeStrokes = StrokeSynthesizer.synthesize(action: parsed!, context: ctx)
        XCTAssertEqual(shapeStrokes.count, 1)
        let shapeCheck = Self.extractSnappedPolygonEdges(from: shapeStrokes[0])
        XCTAssertEqual(shapeCheck.corners.count, 3, "带冗余闭合点与共线中点的三角形也必须收敛为严格 3 条直边")
        XCTAssertLessThan(shapeCheck.maxEdgeDeviation, 0.05)
    }

    func testPolygonsTriangleSquareOctagonHexagonParseAndRenderExactCleanEdges() {
        let viewport = CGRect(x: 0, y: 0, width: 1376, height: 1032)
        let ctx = StrokeSynthesisAnchorContext(viewportBounds: viewport)

        // 1) 正三角形 / 正方形 / 正六边形 / 正八边形（含中英文 kind 与 center+radius+sides 参数）
        let cases: [(kind: String, expectedSides: Int)] = [
            ("triangle", 3),
            ("三角形", 3),
            ("square", 4),
            ("正方形", 4),
            ("pentagon", 5),
            ("hexagon", 6),
            ("octagon", 8),
            ("八边形", 8)
        ]
        for item in cases {
            let action = RealtimeToolSchemaRegistry.parseAction(
                toolName: "draw_shape",
                arguments: [
                    "kind": item.kind,
                    "center": ["x": 500, "y": 460],
                    "radius": 130,
                    "color": "#1E4FB8"
                ]
            )
            XCTAssertNotNil(action, "必须支持解析多边形类别 \(item.kind)")
            let strokes = StrokeSynthesizer.synthesize(action: action!, context: ctx)
            XCTAssertEqual(strokes.count, 1, "\(item.kind) 应输出单一干净直边图形")
            XCTAssertTrue(strokes[0].isSnappedShape)
            let check = Self.extractSnappedPolygonEdges(from: strokes[0])
            XCTAssertEqual(check.corners.count, item.expectedSides, "\(item.kind) 必须严格为 \(item.expectedSides) 条边")
            XCTAssertLessThan(check.maxEdgeDeviation, 0.05, "\(item.kind) 所有边必须为精确直线")
            XCTAssertTrue(check.monotonicTime)

            // 验证等边长（宽屏 iPad 下按 min(w, h) 计算半径，不得被压成扁椭圆）
            var edgeLengths: [CGFloat] = []
            for i in 0..<check.corners.count {
                let a = check.corners[i]
                let b = check.corners[(i + 1) % check.corners.count]
                edgeLengths.append(hypot(b.x - a.x, b.y - a.y))
            }
            let minEdge = edgeLengths.min() ?? 0
            let maxEdge = edgeLengths.max() ?? 0
            XCTAssertGreaterThan(minEdge, 25, "\(item.kind) 边长必须清晰可见")
            XCTAssertLessThan(maxEdge - minEdge, 0.5, "\(item.kind) 在 4:3 iPad 视口中各边长必须严格相等")
        }

        // 2) draw_shape(kind: "rect") 传入 4 顶点数组 [TL, TR, BR, BL] 时，绝不能因只取前两点而坍塌成高度为 0 的水平线！
        let rect4Action = RealtimeToolSchemaRegistry.parseAction(
            toolName: "draw_shape",
            arguments: [
                "kind": "rect",
                "points": [
                    ["x": 300, "y": 280],
                    ["x": 520, "y": 280],
                    ["x": 520, "y": 500],
                    ["x": 300, "y": 500]
                ]
            ]
        )!
        let rect4Strokes = StrokeSynthesizer.synthesize(action: rect4Action, context: ctx)
        XCTAssertEqual(rect4Strokes.count, 1)
        let rect4Check = Self.extractSnappedPolygonEdges(from: rect4Strokes[0])
        XCTAssertEqual(rect4Check.corners.count, 4, "4 顶点 rect/正方形必须严格保留 4 条边")
        XCTAssertGreaterThan(rect4Strokes[0].boundingRect.height, 150, "4 顶点 rect 绝不得压扁成水平线")

        // 3) draw_polyline 传入 9 点闭合八边形 [P0..P7, P0]：同样升级为严格 8 条直边（无顶部尖角 + 底部碎线变形）
        var octPts: [RealtimeNormPoint] = []
        for i in 0..<8 {
            let a = Double(i) * (2.0 * .pi / 8.0) - .pi / 2.0
            octPts.append(RealtimeNormPoint(x: 500 + cos(a) * 140, y: 450 + sin(a) * 140))
        }
        octPts.append(octPts[0])
        let octPolyStrokes = StrokeSynthesizer.synthesize(
            action: .drawPolyline(DrawPolylineCommand(points: octPts)),
            context: ctx
        )
        XCTAssertEqual(octPolyStrokes.count, 1)
        XCTAssertTrue(octPolyStrokes[0].isSnappedShape)
        let octCheck = Self.extractSnappedPolygonEdges(from: octPolyStrokes[0])
        XCTAssertEqual(octCheck.corners.count, 8, "闭合 9 点八边形 polyline 必须严格渲染为 8 条直边")
        XCTAssertLessThan(octCheck.maxEdgeDeviation, 0.05)

        // 4) 回归保护：36 点光滑红圈标注仍保持光滑自由路径，不被误折成多边形
        let circlePts = (0...36).map { i -> RealtimeNormPoint in
            let a = Double(i) / 36.0 * 2.0 * .pi
            return RealtimeNormPoint(x: 500 + cos(a) * 100, y: 450 + sin(a) * 60)
        }
        let circlePolyStrokes = StrokeSynthesizer.synthesize(
            action: .drawPolyline(DrawPolylineCommand(points: circlePts, annotateExisting: true)),
            context: ctx
        )
        XCTAssertEqual(circlePolyStrokes.count, 1)
        XCTAssertFalse(circlePolyStrokes[0].isSnappedShape, "36 点光滑标注红圈应保留平滑曲线")
    }

    func testTurnLayoutDeduplicatesRedundantPolygonEdgesPreservesSimilarTrianglesAndVertexLabels() {
        let viewport = CGRect(x: 0, y: 0, width: 1376, height: 1032)
        let directive = SpatialLayoutDirective(
            placementMode: .blankCanvas,
            writeRegion1000: [80, 120, 420, 620],
            plotRegion1000: [440, 420, 900, 820]
        )
        let ctx = StrokeSynthesisAnchorContext(
            viewportBounds: viewport,
            layoutDirective: directive
        )
        var coord = RealtimeTurnLayoutCoordinator()
        coord.beginTurn(utterance: "画一组相似三角形并介绍相似三角形的定义", sceneKey: "page:2", activeLaserBox: nil)

        // 左侧大三角形 △ABC
        let tri1 = RealtimeCanvasAction.drawPolyline(DrawPolylineCommand(
            points: [
                RealtimeNormPoint(x: 320, y: 460),
                RealtimeNormPoint(x: 240, y: 660),
                RealtimeNormPoint(x: 420, y: 660),
                RealtimeNormPoint(x: 320, y: 460)
            ]
        ))
        let s1 = coord.synthesizeNext(action: tri1, baseContext: ctx, sceneKey: "page:2")
        XCTAssertEqual(s1.count, 1)
        let r1 = s1[0].boundingRect

        // 模型冗余补发一条与 △ABC 底边完全重合的直线：必须被同轮去重拦截，绝不叠画！
        let dupEdge = RealtimeCanvasAction.drawShape(DrawShapeCommand(
            kind: .line,
            points: [RealtimeNormPoint(x: 240, y: 660), RealtimeNormPoint(x: 420, y: 660)]
        ))
        let sDup = coord.synthesizeNext(action: dupEdge, baseContext: ctx, sceneKey: "page:2")
        XCTAssertTrue(sDup.isEmpty, "与已画三角形边重合的冗余线段必须被去重跳过")

        // 右侧小三角形 △DEF（原坐标与 △ABC 左右并排，相距 > 160pt）
        let tri2 = RealtimeCanvasAction.drawPolyline(DrawPolylineCommand(
            points: [
                RealtimeNormPoint(x: 620, y: 540),
                RealtimeNormPoint(x: 580, y: 640),
                RealtimeNormPoint(x: 670, y: 640),
                RealtimeNormPoint(x: 620, y: 540)
            ]
        ))
        let s2 = coord.synthesizeNext(action: tri2, baseContext: ctx, sceneKey: "page:2")
        XCTAssertEqual(s2.count, 1)
        let r2 = s2[0].boundingRect

        // 两个相似三角形必须保持左右并排，绝不能被堆叠到同一中心！
        XCTAssertGreaterThan(r2.midX - r1.midX, 180, "第二个相似三角形不得叠画到第一个三角形中心")

        // 顶点标签 A / B 必须跟随对应三角形保留在图旁，绝不飞去左上角 writeRegion！
        let labelA = RealtimeCanvasAction.writeInk(WriteInkCommand(
            text: "A",
            anchor: RealtimeNormPoint(x: 320, y: 430),
            anchorMode: .viewport
        ))
        let sA = coord.synthesizeNext(action: labelA, baseContext: ctx, sceneKey: "page:2")
        let rA = sA.reduce(CGRect.null) { $0.union($1.boundingRect) }
        XCTAssertGreaterThan(rA.midY, 260, "顶点标签 A 必须紧随三角形，绝不飞去左上角文字区")
        XCTAssertLessThan(hypot(rA.midX - r1.midX, rA.minY - r1.minY), 180)

        // 超高多边形落入较矮安全边界时，必须等比缩放入框，绝不得把底边压扁成水平堆叠线！
        let narrowBounds = CGRect(x: 100, y: 200, width: 320, height: 140)
        let tallOct = StrokeSynthesizer.synthesize(
            action: .drawShape(DrawShapeCommand(
                kind: .polygon,
                center: RealtimeNormPoint(x: 500, y: 500),
                radius: 0.42,
                sides: 8
            )),
            context: StrokeSynthesisAnchorContext(
                viewportBounds: viewport,
                safeContentBounds: narrowBounds,
                allowOverlayOnExistingContent: true,
                canvasClipBounds: narrowBounds
            )
        )
        XCTAssertEqual(tallOct.count, 1)
        let clampedCheck = Self.extractSnappedPolygonEdges(from: tallOct[0])
        XCTAssertEqual(clampedCheck.corners.count, 8, "缩放入窄边界的八边形必须完整保留 8 个锐利顶点，严禁底部压扁")
        XCTAssertGreaterThanOrEqual(tallOct[0].boundingRect.minY, narrowBounds.minY - 1.0)
        XCTAssertLessThanOrEqual(tallOct[0].boundingRect.maxY, narrowBounds.maxY + 1.0)
    }

    func testPaperPDFAndWhiteboardViewportToPageCoordinateMappingMatchesVisibleCanvas() {
        // 1) 普通空白纸页（Letter 612×792，13 寸 iPad 横屏 bakedScale = 2.25，向下滚动 420pt）
        let blankPageFrame = CGRect(x: 16, y: 16, width: 612, height: 792)
        let blankScale: CGFloat = 2.25
        let scrollOffsetY: CGFloat = 420
        // 视口点 (688, 516) 在 contentView 中为 (688, 516 + 420) = (688, 936)
        let blankInContent = CGPoint(x: 688, y: 516 + scrollOffsetY)
        let blankPagePt = PaperViewportCoordinateMapper.contentPointToPagePoint(
            blankInContent,
            pageFrameInPagePoints: blankPageFrame,
            bakedScale: blankScale
        )
        XCTAssertEqual(blankPagePt.x, (688 - 16 * 2.25) / 2.25, accuracy: 0.001)
        XCTAssertEqual(blankPagePt.y, (936 - 16 * 2.25) / 2.25, accuracy: 0.001)
        // 验证页内坐标严格落在 612×792 页面可视区内（旧代码未除 bakedScale 会落到 (652, 900) 彻底越出 612×792 被裁切消失！）
        XCTAssertGreaterThan(blankPagePt.x, 0)
        XCTAssertLessThan(blankPagePt.x, blankPageFrame.width)
        XCTAssertGreaterThan(blankPagePt.y, 0)
        XCTAssertLessThan(blankPagePt.y, blankPageFrame.height)
        let roundTripBlank = PaperViewportCoordinateMapper.pagePointToContentPoint(
            blankPagePt,
            pageFrameInPagePoints: blankPageFrame,
            bakedScale: blankScale
        )
        XCTAssertEqual(roundTripBlank.x, blankInContent.x, accuracy: 0.001)
        XCTAssertEqual(roundTripBlank.y, blankInContent.y, accuracy: 0.001)
        XCTAssertEqual(
            PaperViewportCoordinateMapper.strokeWidthScale(bakedScale: blankScale),
            1.0 / blankScale,
            accuracy: 0.001
        )

        // 2) 多页 PDF 第 2 页（595×842，第 2 页 frame.minY = 874，bakedScale = 2.14，已滚至第 2 页中部）
        let pdfPage2Frame = CGRect(x: 16, y: 874, width: 595, height: 842)
        let pdfScale: CGFloat = 2.14
        let pdf2OriginInContentY = pdfPage2Frame.minY * pdfScale
        let pdf2InContent = CGPoint(x: 420, y: pdf2OriginInContentY + 520)
        let pdf2PagePt = PaperViewportCoordinateMapper.contentPointToPagePoint(
            pdf2InContent,
            pageFrameInPagePoints: pdfPage2Frame,
            bakedScale: pdfScale
        )
        XCTAssertGreaterThan(pdf2PagePt.x, 0)
        XCTAssertLessThan(pdf2PagePt.x, pdfPage2Frame.width)
        XCTAssertGreaterThan(pdf2PagePt.y, 0)
        XCTAssertLessThan(pdf2PagePt.y, pdfPage2Frame.height)
        XCTAssertEqual(pdf2PagePt.y, 520 / pdfScale, accuracy: 0.001)

        // 3) 无限白板（40,000×40,000 居中在 (20,000, 20,000)，bakedScale = 2.14）
        // 复现录屏 2/2 点阵白板：旧代码未除 bakedScale 落到 (~42,800, ~42,800) 直接飞出 40,000×40,000 白板边界外！
        let boardFrame = CGRect(x: 0, y: 0, width: 40_000, height: 40_000)
        let boardScale: CGFloat = 2.14
        let boardCenterInContent = CGPoint(x: 20_000 * boardScale, y: 20_000 * boardScale)
        let mappedBoardPt = PaperViewportCoordinateMapper.contentPointToPagePoint(
            boardCenterInContent,
            pageFrameInPagePoints: boardFrame,
            bakedScale: boardScale
        )
        XCTAssertEqual(mappedBoardPt.x, 20_000, accuracy: 0.001, "无限白板视口中心必须精确落回 (20000, 20000)")
        XCTAssertEqual(mappedBoardPt.y, 20_000, accuracy: 0.001)

        // 双指缩放中途（livePinchZoomScale = 1.5）：笔宽缩放应精确除以 bakedScale * pinchZoom
        XCTAssertEqual(
            PaperViewportCoordinateMapper.strokeWidthScale(bakedScale: 2.0, livePinchZoomScale: 1.5),
            1.0 / 3.0,
            accuracy: 0.001
        )
    }

    // MARK: 15. Skydive 画布操控增强（lasso_rotate / lasso_scale / erase_ink(target: "ai_all") 与用户手写保护）

    func testLassoRotateScaleAndEraseAIAllParsingAndToolDeclarations() throws {
        var parser = RealtimeNDJSONActionParser()
        let stream = """
        {"tool":"erase_ink","scope":"ai_all","target":"ai_all"}
        {"tool":"erase_ink","scope":"all","target":"ai_all"}
        {"tool":"clear_ai_ink"}
        {"tool":"toolbox_action","op":"lasso_rotate","bounds":{"x":200,"y":200,"w":240,"h":180},"angle_deg":90,"pivot":{"x":320,"y":290}}
        {"tool":"toolbox_action","op":"lasso_scale","bounds":{"x":200,"y":200,"w":240,"h":180},"scale_factor":0.65,"center":{"x":320,"y":290}}
        {"tool":"lasso_rotate","angle":-45,"bounds":{"x":100,"y":100,"w":200,"h":200}}
        {"tool":"lasso_scale","scale":9.5,"bounds":{"x":100,"y":100,"w":200,"h":200}}
        {"tool":"lasso_scale","scale_factor":0.01,"bounds":{"x":100,"y":100,"w":200,"h":200}}
        """
        let items = parser.feed(stream)
        XCTAssertEqual(items.count, 8)

        // 1) erase_ink(target: "ai_all") 与 scope="all" + target="ai_all" 均必须收拢为 .aiAll 且默认不删用户胶带/文本框
        for idx in 0..<3 {
            if case .eraseInk(let cmd)? = items[idx].action {
                XCTAssertEqual(cmd.scope, .aiAll, "第 \(idx) 条应解析为 .aiAll")
                XCTAssertEqual(cmd.target, "ai_all")
                XCTAssertFalse(cmd.includeItems, "ai_all 默认不应误删用户胶带/文本框")
            } else {
                XCTFail("第 \(idx) 条应解析为 .eraseInk(.aiAll)")
            }
        }

        // 2) toolbox_action lasso_rotate 与 pivot 兼容解析
        if case .toolboxAction(let rot)? = items[3].action {
            XCTAssertEqual(rot.op, .lassoRotate)
            XCTAssertEqual(rot.angleDeg ?? 0, 90, accuracy: 0.001)
            XCTAssertNotNil(rot.bounds)
            XCTAssertEqual(rot.point?.x ?? -1, 0.32, accuracy: 0.001)
            XCTAssertEqual(rot.point?.y ?? -1, 0.29, accuracy: 0.001)
        } else {
            XCTFail("应解析为 toolbox_action.lassoRotate")
        }

        // 3) toolbox_action lasso_scale 与 center 兼容解析
        if case .toolboxAction(let sc)? = items[4].action {
            XCTAssertEqual(sc.op, .lassoScale)
            XCTAssertEqual(sc.scaleFactor ?? 0, 0.65, accuracy: 0.001)
            XCTAssertEqual(sc.point?.x ?? -1, 0.32, accuracy: 0.001)
            XCTAssertEqual(sc.point?.y ?? -1, 0.29, accuracy: 0.001)
        } else {
            XCTFail("应解析为 toolbox_action.lassoScale")
        }

        // 4) 顶层简写 lasso_rotate / lasso_scale 及倍率安全钳制 [0.2, 4.0]
        if case .toolboxAction(let shortRot)? = items[5].action {
            XCTAssertEqual(shortRot.op, .lassoRotate)
            XCTAssertEqual(shortRot.angleDeg ?? 0, -45, accuracy: 0.001)
        } else {
            XCTFail("顶层 lasso_rotate 应解析成功")
        }
        if case .toolboxAction(let maxScale)? = items[6].action {
            XCTAssertEqual(maxScale.op, .lassoScale)
            XCTAssertEqual(maxScale.scaleFactor ?? 0, 4.0, accuracy: 0.001, "过大缩放倍率必须钳制到 4.0")
        } else {
            XCTFail("顶层 lasso_scale 应解析成功")
        }
        if case .toolboxAction(let minScale)? = items[7].action {
            XCTAssertEqual(minScale.op, .lassoScale)
            XCTAssertEqual(minScale.scaleFactor ?? 0, 0.2, accuracy: 0.001, "过小缩放倍率必须钳制到 0.2")
        } else {
            XCTFail("顶层极小 lasso_scale 应解析成功")
        }

        // 5) Codable 往返与旧版 JSON 缺字段向后兼容
        let encodedErase = try JSONEncoder().encode(EraseInkCommand(scope: .aiAll, target: "ai_all", includeItems: false))
        let decodedErase = try JSONDecoder().decode(EraseInkCommand.self, from: encodedErase)
        XCTAssertEqual(decodedErase.scope, .aiAll)
        XCTAssertEqual(decodedErase.target, "ai_all")
        XCTAssertFalse(decodedErase.includeItems)

        let legacyEraseJSON = Data(#"{"id":"e1","scope":"last","points":[],"radius":26,"includeItems":true}"#.utf8)
        let decodedLegacyErase = try JSONDecoder().decode(EraseInkCommand.self, from: legacyEraseJSON)
        XCTAssertEqual(decodedLegacyErase.scope, .last)
        XCTAssertNil(decodedLegacyErase.target)

        let encodedScale = try JSONEncoder().encode(ToolboxActionCommand(op: .lassoScale, scaleFactor: 0.75))
        let decodedScale = try JSONDecoder().decode(ToolboxActionCommand.self, from: encodedScale)
        XCTAssertEqual(decodedScale.op, .lassoScale)
        XCTAssertEqual(decodedScale.scaleFactor ?? 0, 0.75, accuracy: 0.001)

        // 6) 工具声明、系统提示词与 NDJSON 协议均已完整暴露新能力与防重叠规则
        let sysPrompt = RealtimeToolSchemaRegistry.systemInstruction(includeCoursewareTools: false)
        XCTAssertTrue(sysPrompt.contains("lasso_rotate"))
        XCTAssertTrue(sysPrompt.contains("lasso_scale"))
        XCTAssertTrue(sysPrompt.contains("ai_all"))

        let ndjsonPrompt = RealtimeToolSchemaRegistry.ndjsonFallbackDirective(enableVoicePlayback: false)
        XCTAssertTrue(ndjsonPrompt.contains("lasso_rotate"))
        XCTAssertTrue(ndjsonPrompt.contains("lasso_scale"))
        XCTAssertTrue(ndjsonPrompt.contains("ai_all"))

        let decls = RealtimeToolSchemaRegistry.openAIToolDeclarations(includeCoursewareTools: false)
        let eraseDecl = try XCTUnwrap(decls.first(where: { ($0["name"] as? String) == "erase_ink" }))
        let eraseProps = try XCTUnwrap((eraseDecl["parameters"] as? [String: Any])?["properties"] as? [String: Any])
        let eraseScopeEnum = try XCTUnwrap((eraseProps["scope"] as? [String: Any])?["enum"] as? [String])
        XCTAssertTrue(eraseScopeEnum.contains("ai_all"))
        XCTAssertNotNil(eraseProps["target"])

        let toolboxDecl = try XCTUnwrap(decls.first(where: { ($0["name"] as? String) == "toolbox_action" }))
        let toolboxProps = try XCTUnwrap((toolboxDecl["parameters"] as? [String: Any])?["properties"] as? [String: Any])
        let opEnum = try XCTUnwrap((toolboxProps["op"] as? [String: Any])?["enum"] as? [String])
        XCTAssertTrue(opEnum.contains("lasso_rotate"))
        XCTAssertTrue(opEnum.contains("lasso_scale"))
        XCTAssertNotNil(toolboxProps["angle_deg"])
        XCTAssertNotNil(toolboxProps["scale_factor"])

        // 7) 中文语音兜底识别
        let fbClearAI = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把你画的清掉，保留我写的",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .eraseInk(let cmd)? = fbClearAI.action {
            XCTAssertEqual(cmd.scope, .aiAll)
            XCTAssertEqual(cmd.target, "ai_all")
            XCTAssertFalse(cmd.includeItems)
        } else {
            XCTFail("「把你画的清掉」应兜底推导为 erase_ink(ai_all)")
        }

        let fbScale = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把刚画的缩小一半",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .toolboxAction(let cmd)? = fbScale.action {
            XCTAssertEqual(cmd.op, .lassoScale)
            XCTAssertEqual(cmd.scaleFactor ?? 0, 0.5, accuracy: 0.001)
        } else {
            XCTFail("「把刚画的缩小一半」应兜底推导为 lasso_scale(0.5)")
        }

        let fbRotate = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "把图形逆时针旋转90度",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .toolboxAction(let cmd)? = fbRotate.action {
            XCTAssertEqual(cmd.op, .lassoRotate)
            XCTAssertEqual(cmd.angleDeg ?? 0, -90, accuracy: 0.001)
        } else {
            XCTFail("「把图形逆时针旋转90度」应兜底推导为 lasso_rotate(-90)")
        }
    }

    func testLassoTransformMathAndAIOnlyStrokeFiltering() {
        let pivot = CGPoint(x: 300, y: 200)

        // 1) 顺时针旋转 90°（CoreGraphics Y 轴向下：(100, 0) -> (0, 100)），中心点不动
        let rot90 = RealtimeLassoTransformMath.rotationTransform(angleDeg: 90, around: pivot)
        let pivotAfterRot = pivot.applying(rot90)
        XCTAssertEqual(pivotAfterRot.x, pivot.x, accuracy: 0.001)
        XCTAssertEqual(pivotAfterRot.y, pivot.y, accuracy: 0.001)
        let eastAfterRot = CGPoint(x: pivot.x + 100, y: pivot.y).applying(rot90)
        XCTAssertEqual(eastAfterRot.x, pivot.x, accuracy: 0.001)
        XCTAssertEqual(eastAfterRot.y, pivot.y + 100, accuracy: 0.001)

        // 逆时针 90° 与 180°
        let rotNeg90 = RealtimeLassoTransformMath.rotationTransform(angleDeg: -90, around: pivot)
        let eastCCW = CGPoint(x: pivot.x + 100, y: pivot.y).applying(rotNeg90)
        XCTAssertEqual(eastCCW.x, pivot.x, accuracy: 0.001)
        XCTAssertEqual(eastCCW.y, pivot.y - 100, accuracy: 0.001)

        let rot180 = RealtimeLassoTransformMath.rotationTransform(angleDeg: 180, around: pivot)
        let diagAfter180 = CGPoint(x: pivot.x + 60, y: pivot.y - 40).applying(rot180)
        XCTAssertEqual(diagAfter180.x, pivot.x - 60, accuracy: 0.001)
        XCTAssertEqual(diagAfter180.y, pivot.y + 40, accuracy: 0.001)

        // 2) 等比缩放：中心点不动、半径精确缩放、异常倍率安全钳制
        let halfScale = RealtimeLassoTransformMath.scaleTransform(factor: 0.5, around: pivot)
        XCTAssertEqual(pivot.applying(halfScale).x, pivot.x, accuracy: 0.001)
        XCTAssertEqual(pivot.applying(halfScale).y, pivot.y, accuracy: 0.001)
        let scaledPt = CGPoint(x: pivot.x + 80, y: pivot.y - 40).applying(halfScale)
        XCTAssertEqual(scaledPt.x, pivot.x + 40, accuracy: 0.001)
        XCTAssertEqual(scaledPt.y, pivot.y - 20, accuracy: 0.001)

        XCTAssertEqual(RealtimeLassoTransformMath.clampedScaleFactor(0.01), 0.2, accuracy: 0.001)
        XCTAssertEqual(RealtimeLassoTransformMath.clampedScaleFactor(9.0), 4.0, accuracy: 0.001)
        XCTAssertEqual(RealtimeLassoTransformMath.clampedScaleFactor(-2.0), 1.0, accuracy: 0.001)
        XCTAssertEqual(RealtimeLassoTransformMath.clampedScaleFactor(.nan), 1.0, accuracy: 0.001)

        // 3) 锚点解析优先级：显式点 > 选中笔迹外框中心 > 选区中心
        let explicit = CGPoint(x: 123, y: 456)
        let unionRect = CGRect(x: 100, y: 100, width: 80, height: 60)
        let fallbackRect = CGRect(x: 0, y: 0, width: 400, height: 400)
        XCTAssertEqual(
            RealtimeLassoTransformMath.resolvePivot(explicitPoint: explicit, selectionUnionRect: unionRect, fallbackRect: fallbackRect),
            explicit
        )
        XCTAssertEqual(
            RealtimeLassoTransformMath.resolvePivot(explicitPoint: nil, selectionUnionRect: unionRect, fallbackRect: fallbackRect),
            CGPoint(x: 140, y: 130)
        )
        XCTAssertEqual(
            RealtimeLassoTransformMath.resolvePivot(explicitPoint: nil, selectionUnionRect: .null, fallbackRect: fallbackRect),
            CGPoint(x: 200, y: 200)
        )

        // 4) AI 专属笔迹筛选：交叉穿插的用户笔迹与 AI 笔迹，erase_ink(ai_all) 必须 100% 保留全部用户手写！
        struct FakeStroke: Equatable {
            let label: String
            let createdAt: Date
        }
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000.0)
        let user1 = FakeStroke(label: "user1", createdAt: t0)
        let ai1 = FakeStroke(label: "ai1", createdAt: t0.addingTimeInterval(1.001))
        let user2 = FakeStroke(label: "user2", createdAt: t0.addingTimeInterval(2.500))
        let ai2 = FakeStroke(label: "ai2", createdAt: t0.addingTimeInterval(3.001))
        let ai3 = FakeStroke(label: "ai3", createdAt: t0.addingTimeInterval(3.002))
        let user3 = FakeStroke(label: "user3", createdAt: t0.addingTimeInterval(4.200))
        let allStrokes = [user1, ai1, user2, ai2, ai3, user3]
        let aiTokens: Set<Date> = [ai1.createdAt, ai2.createdAt, ai3.createdAt]

        let filtered = RealtimeLassoTransformMath.filterRemovingAIStrokes(
            allStrokes,
            aiTokens: aiTokens,
            tokenOf: \.createdAt
        )
        XCTAssertEqual(filtered.removedCount, 3)
        XCTAssertEqual(filtered.kept, [user1, user2, user3], "erase_ink(target: ai_all) 必须仅删除 AI 临时笔迹，100% 保留用户手写")

        // 空 AI 指纹集合：绝不误删任何用户笔迹
        let emptyGuard = RealtimeLassoTransformMath.filterRemovingAIStrokes(
            [user1, user2, user3],
            aiTokens: [],
            tokenOf: \.createdAt
        )
        XCTAssertEqual(emptyGuard.removedCount, 0)
        XCTAssertEqual(emptyGuard.kept, [user1, user2, user3])
    }

    /// 回归测试：Skydive 便签手写（中英数、项目符号、宽分式/根号、行尾标点折行、极窄便签、多轮 append 续写及缩放内边距）
    /// 必须严格保留清晰安全的左侧留白与右侧留白，绝不因右溢钳制把每行首字推破左边距，也绝不在 append 时向上回跳叠字。
    func testStickyNoteInkGuaranteedLeftSafeMarginAcrossChineseEnglishMathNarrowAndAppend() {
        let cases: [(label: String, text: String, width: CGFloat, fontSize: CGFloat, insets: (CGFloat, CGFloat, CGFloat, CGFloat)?)] = [
            ("cn-multiline-300", "解：由已知条件得\n第一步：设 x = 2，代入原式\n第二步：y = \\frac{x^2 + 1}{2} = \\frac{5}{2}\n答：最终结果为 5/2。", 300, 21, nil),
            ("narrow-176", "解：由已知条件得，因为三角形ABC是等腰直角三角形，所以AB=BC。\n1. 设高为 h\n2. 面积 S = \\frac{1}{2}ah", 176, 21, nil),
            ("wide-formula-176", "公式：x = \\frac{-b ± \\sqrt{b^2 - 4ac}}{2a}\n代入得 x_1 = 3, x_2 = -1", 176, 21, nil),
            ("trailing-punct-210", "这是一个刚好在行尾带有逗号和句号的测试句子，后面还有继续推导，最后得出结论。", 210, 21, nil),
            ("english-240", "Step 1: Define f(x) = x^2 + 2x + 1\nStep 2: Factor (x + 1)^2 = 0\nAnswer: x = -1", 240, 21, nil),
            ("zoomed-out-insets-480", "解：缩放视图下左边距按倍率换算\n第二行：焦距 2c = 6", 480, 32, (28, 44, 36, 40))
        ]

        for item in cases {
            let noteRect = CGRect(x: 0, y: 0, width: item.width, height: 200)
            let synth: StickyNoteInkSynthesisResult
            if let ins = item.insets {
                synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                    text: item.text,
                    noteRect: noteRect,
                    headerHeight: 0,
                    contentInsets: ins,
                    fontSizePt: item.fontSize,
                    maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
                )
            } else {
                synth = StrokeSynthesizer.synthesizeStickyNoteInk(
                    text: item.text,
                    noteRect: noteRect,
                    headerHeight: 0,
                    fontSizePt: item.fontSize,
                    maxNoteHeight: StickyNoteAnnotation.maxHeight - StickyNoteAnnotation.headerHeight
                )
            }

            let expectedLeft = item.insets?.1 ?? 22.0
            let expectedRight = item.insets?.3 ?? 20.0
            XCTAssertFalse(synth.strokes.isEmpty, "[\(item.label)] 应生成有效手写笔迹")
            XCTAssertFalse(synth.inkBounds.isNull, "[\(item.label)] 包围盒不得为空")

            var globalMinX = CGFloat.greatestFiniteMagnitude
            var globalMaxX = -CGFloat.greatestFiniteMagnitude
            for stroke in synth.strokes {
                for pt in stroke.points {
                    globalMinX = min(globalMinX, pt.location.x)
                    globalMaxX = max(globalMaxX, pt.location.x)
                }
            }
            XCTAssertGreaterThanOrEqual(
                globalMinX,
                expectedLeft - 0.5,
                "[\(item.label)] 每行首字左侧留白必须 >= \(expectedLeft)pt，实际 minX=\(globalMinX)"
            )
            XCTAssertLessThanOrEqual(
                globalMaxX,
                item.width - expectedRight + 0.5,
                "[\(item.label)] 笔迹右侧不得突破安全右边距，实际 maxX=\(globalMaxX), limit=\(item.width - expectedRight)"
            )
            XCTAssertGreaterThanOrEqual(synth.inkBounds.minY, 8.0, "[\(item.label)] 首行不得侵入顶栏")
            XCTAssertLessThanOrEqual(synth.inkBounds.maxY, synth.finalNoteRect.height, "[\(item.label)] 末行不得越出便签底边")
        }

        // 多轮 append 续写（含触发水平缩放的宽分式）：必须严格保持左边距 >= 22pt 且 Y 坐标紧接 startYOffset 下方，严禁被居中拉回旧内容上叠字
        let firstRound = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: "第一步：设 a = 5, b = 4\n第二步：c = \\sqrt{a^2 - b^2} = 3",
            noteRect: CGRect(x: 0, y: 0, width: 190, height: 180),
            headerHeight: 0,
            fontSizePt: 21,
            maxNoteHeight: 928
        )
        let startY = firstRound.inkBounds.maxY + 14.0
        let secondRound = StrokeSynthesizer.synthesizeStickyNoteInk(
            text: "续写：x = \\frac{-b ± \\sqrt{b^2 - 4ac}}{2a}\n答：离心率 e = \\frac{3}{5}",
            noteRect: CGRect(x: 0, y: 0, width: 190, height: firstRound.finalNoteRect.height),
            headerHeight: 0,
            startYOffset: startY,
            fontSizePt: 21,
            maxNoteHeight: 928
        )
        XCTAssertFalse(secondRound.strokes.isEmpty)
        XCTAssertGreaterThanOrEqual(secondRound.inkBounds.minX, 21.5, "append 续写首字左侧留白必须 >= 22pt")
        XCTAssertLessThanOrEqual(secondRound.inkBounds.maxX, 190.0 - 19.5, "append 续写右侧不得越界")
        XCTAssertGreaterThanOrEqual(secondRound.inkBounds.minY, startY - 0.5, "append 续写触发宽公式缩放时严禁向上回跳覆盖首轮笔迹")
        XCTAssertGreaterThan(secondRound.inkBounds.minY, firstRound.inkBounds.maxY + 4.0)
    }

    // MARK: - Skydive 多步连续复合指令全链路测试（提示词 / 别名 / 多步容器 / 中文拆分 / Gemini & OpenAI 批量工具 / 流式兜底）

    func testMultiStepPromptDirectivesAndNavigationAliasParsing() throws {
        let sysPrompt = RealtimeToolSchemaRegistry.systemInstruction(includeCoursewareTools: false)
        XCTAssertTrue(sysPrompt.contains("多步复合连续指令"), "系统提示词必须明确要求支持多步连续指令")
        XCTAssertTrue(sysPrompt.contains("create_if_needed"), "系统提示词必须指引末页翻页自动新建页参数")
        let ndjsonPrompt = RealtimeToolSchemaRegistry.ndjsonFallbackDirective(enableVoicePlayback: false)
        XCTAssertTrue(ndjsonPrompt.contains("多步连续复合指令"))
        XCTAssertTrue(ndjsonPrompt.contains(#""direction":"new""#))

        let openAITools = RealtimeToolSchemaRegistry.openAIToolDeclarations(includeCoursewareTools: false)
        let uiTool = try XCTUnwrap(openAITools.first { ($0["name"] as? String) == "ui_action" })
        let uiParams = try XCTUnwrap(uiTool["parameters"] as? [String: Any])
        let uiProps = try XCTUnwrap(uiParams["properties"] as? [String: Any])
        let dirSchema = try XCTUnwrap(uiProps["direction"] as? [String: Any])
        let dirEnum = try XCTUnwrap(dirSchema["enum"] as? [String])
        XCTAssertTrue(dirEnum.contains("new"), "ui_action.direction schema 必须声明支持 new（新建空白页）")
        XCTAssertNotNil(uiProps["create_if_needed"], "ui_action schema 必须声明 create_if_needed 字段")

        // 验证各类高频翻页/新建页/清屏别名均能可靠解析，绝不静默丢弃前置导航动作
        let navCases: [(tool: String, args: [String: Any], check: (UIInteractionCommand) -> Bool)] = [
            ("navigate_page", ["direction": "next", "create_if_needed": true], { $0.op == .turnPage && $0.direction == "next" && $0.createIfAtEnd }),
            ("next_page", [:], { $0.op == .turnPage && $0.direction == "next" }),
            ("previous_page", [:], { $0.op == .turnPage && $0.direction == "prev" }),
            ("goto_page", ["target_page": 4], { $0.op == .turnPage && $0.page == 4 }),
            ("switch_slide", ["slide": 2], { $0.op == .turnPage && $0.page == 2 }),
            ("add_page", [:], { $0.op == .turnPage && $0.createNewPage && $0.direction == "new" }),
            ("new_page", [:], { $0.op == .turnPage && $0.createNewPage }),
            ("create_page", [:], { $0.op == .turnPage && $0.createNewPage }),
            ("insert_page", [:], { $0.op == .turnPage && $0.createNewPage }),
            ("ui_action", ["op": "turn_page", "direction": "previous"], { $0.op == .turnPage && $0.direction == "prev" }),
            ("ui_action", ["op": "turn_page", "direction": "new"], { $0.op == .turnPage && $0.createNewPage })
        ]
        for item in navCases {
            let parsed = RealtimeToolSchemaRegistry.parseAction(toolName: item.tool, arguments: item.args)
            guard case .uiAction(let cmd)? = parsed else {
                XCTFail("别名 \(item.tool) 不得返回 nil")
                continue
            }
            XCTAssertTrue(item.check(cmd), "别名 \(item.tool) 解析结果不符合预期: \(cmd)")
        }

        // clear_layer / clear_canvas 自动映射为完整清屏擦除
        let cleared = RealtimeToolSchemaRegistry.parseAction(toolName: "clear_layer", arguments: [:])
        guard case .eraseInk(let eraseCmd)? = cleared else {
            return XCTFail("clear_layer 应解析为 erase_ink(all)")
        }
        XCTAssertEqual(eraseCmd.scope, .all)
    }

    func testMultiStepNDJSONArrayWrapperAndAdjacentObjectsParsing() {
        // 1) 多行 NDJSON：先翻页再画抛物线再写顶点坐标
        var parser1 = RealtimeNDJSONActionParser()
        let ndjson = """
        {"tool":"ui_action","op":"turn_page","direction":"next","create_if_needed":true}
        {"tool":"draw_axes_plot","bounds":{"x":220,"y":200,"w":520,"h":380},"x_range":[-4,4],"y_range":[-2,8],"curves":[{"expr":"x^2","label":"y = x^2"}]}
        {"tool":"write_ink","text":"顶点 (0, 0)","anchor":{"x":580,"y":610}}
        """
        let items1 = parser1.feed(ndjson) + parser1.finish()
        let actions1 = items1.compactMap(\.action)
        XCTAssertEqual(actions1.count, 3)
        XCTAssertEqual(actions1.map(\.toolName), ["ui_action", "draw_axes_plot", "write_ink"])
        XCTAssertTrue(actions1[0].isPageSwitchNavigation)

        // 2) 顶层 JSON 数组
        var parser2 = RealtimeNDJSONActionParser()
        let arrayJSON = """
        [
          {"tool":"add_page"},
          {"tool":"draw_shape","kind":"circle","center":{"x":500,"y":420},"radius":140},
          {"tool":"write_ink","text":"r = 2","anchor":{"x":520,"y":580}}
        ]
        """
        let actions2 = (parser2.feed(arrayJSON) + parser2.finish()).compactMap(\.action)
        XCTAssertEqual(actions2.count, 3)
        if case .uiAction(let nav) = actions2[0] {
            XCTAssertTrue(nav.createNewPage)
        } else {
            XCTFail("数组第 1 项应为新建空白页")
        }
        XCTAssertEqual(actions2[1].toolName, "draw_shape")
        XCTAssertEqual(actions2[2].toolName, "write_ink")

        // 3) 包装对象 sequence / plan / operations（动作在先、口语在后）
        var parser3 = RealtimeNDJSONActionParser()
        let wrapped = """
        {"speak":"已翻页并画好抛物线","sequence":[{"tool":"navigate_page","page":5},{"tool":"draw_axes_plot","bounds":{"x":200,"y":200,"w":500,"h":360},"curves":[{"expr":"x^2"}]}]}
        """
        let items3 = parser3.feed(wrapped) + parser3.finish()
        let actions3 = items3.compactMap(\.action)
        XCTAssertEqual(actions3.count, 2)
        if case .uiAction(let nav) = actions3[0] {
            XCTAssertEqual(nav.page, 5)
        } else {
            XCTFail("sequence 第 1 步应为跳至第 5 页")
        }
        XCTAssertEqual(actions3[1].toolName, "draw_axes_plot")
        XCTAssertEqual(items3.last?.spokenText, "已翻页并画好抛物线")

        // 4) 相邻无换行 JSON 对象且中间夹杂未知无效工具，不得中断后续合法动作
        var parser4 = RealtimeNDJSONActionParser()
        let adjacent = #"{"tool":"next_page"}{"tool":"unknown_noop_xyz"}{"tool":"write_ink","text":"y = x^2"}"#
        let actions4 = (parser4.feed(adjacent) + parser4.finish()).compactMap(\.action)
        XCTAssertEqual(actions4.count, 2)
        XCTAssertEqual(actions4.map(\.toolName), ["ui_action", "write_ink"])
    }

    func testCompoundChineseUtteranceFallbackSynthesizerAndLeadingNavGuard() {
        // 1) 用户原话复现：超过 18 字的复合连续指令必须完整保留「翻页 + 画抛物线」双动作
        let res1 = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "跳转到下一页然后在新页面画一个抛物线",
            assistantText: "",
            includeCoursewareTools: false
        )
        XCTAssertEqual(res1.actions.count, 2, "复合指令必须产出 2 条有序动作而非吞掉翻页")
        if res1.actions.count == 2 {
            if case .uiAction(let nav) = res1.actions[0] {
                XCTAssertEqual(nav.op, .turnPage)
                XCTAssertEqual(nav.direction, "next")
                XCTAssertTrue(nav.createIfAtEnd, "翻到下一页并画图在末页时应允许自动新建页")
            } else {
                XCTFail("第 1 步必须是翻页动作")
            }
            XCTAssertEqual(res1.actions[1].toolName, "draw_axes_plot")
        }

        // 2) 新建空白页 → 画圆 → 写公式（3 步连续）
        let res2 = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "新建空白页然后画一个圆再写 r = 2",
            assistantText: "",
            includeCoursewareTools: false
        )
        XCTAssertEqual(res2.actions.count, 3)
        if res2.actions.count == 3 {
            if case .uiAction(let nav) = res2.actions[0] {
                XCTAssertTrue(nav.createNewPage)
            } else {
                XCTFail("第 1 步必须是新建页")
            }
            XCTAssertEqual(res2.actions[1].toolName, "draw_shape")
            if case .writeInk(let w) = res2.actions[2] {
                XCTAssertEqual(w.text, "r = 2")
            } else {
                XCTFail("第 3 步必须是写公式")
            }
        }

        // 3) 翻到第 3 页 → 清空笔迹 → 画三角形（验证擦除不再抢占吞掉前置翻页！）
        let res3 = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "翻到第3页然后清空笔迹再画一个三角形",
            assistantText: "",
            includeCoursewareTools: false
        )
        XCTAssertEqual(res3.actions.count, 3)
        if res3.actions.count == 3 {
            if case .uiAction(let nav) = res3.actions[0] {
                XCTAssertEqual(nav.op, .turnPage)
                XCTAssertEqual(nav.page, 3)
            } else {
                XCTFail("第 1 步必须是翻到第 3 页")
            }
            XCTAssertEqual(res3.actions[1].toolName, "erase_ink")
            XCTAssertEqual(res3.actions[2].toolName, "draw_shape")
        }

        // 4) 前置导航防漏守护正向 & 负向防误伤验证
        let guard1 = RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "跳转到下一页然后在新页面画一个抛物线")
        XCTAssertEqual(guard1?.op, .turnPage)
        XCTAssertEqual(guard1?.direction, "next")
        XCTAssertEqual(guard1?.createIfAtEnd, true)

        let guard2 = RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "先新建一页再写 y = x^2")
        XCTAssertEqual(guard2?.createNewPage, true)

        let guard3 = RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "翻到第五页并在上面画一个双曲线")
        XCTAssertEqual(guard3?.page, 5)

        // 负向用例绝不误触
        XCTAssertNil(RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "在这里画一个抛物线"))
        XCTAssertNil(RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "像上一页那样画一个圆"))
        XCTAssertNil(RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "把刚才画的图移到下一页"))
        XCTAssertNil(RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "先画一个圆再翻到下一页"))
        XCTAssertNil(RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: "下一页"))

        // 5) 复合口语断句策略：连接词结尾延后切句，续接词开头识别为续说
        XCTAssertTrue(RealtimeSpeechEndpointPolicy.isLikelyIncompletePrefix("跳转到下一页然后"))
        XCTAssertTrue(RealtimeSpeechEndpointPolicy.isLikelyIncompletePrefix("翻到下一页在新页面"))
        XCTAssertTrue(RealtimeSpeechEndpointPolicy.isContinuationUtterance("然后在新页面画一个抛物线"))
        XCTAssertTrue(RealtimeSpeechEndpointPolicy.isContinuationUtterance("接着在旁边写顶点坐标"))
        XCTAssertFalse(RealtimeSpeechEndpointPolicy.isContinuationUtterance("帮我画一个抛物线"))
    }

    func testGeminiLiveAndOpenAIRealtimeMultiFunctionCallsOrderedBatching() async throws {
        // 1) Gemini Live：同条 toolCall 返回 2 个 functionCalls，必须按序产出事件并打包单个 toolResponse 回传
        let geminiSocket = MockRealtimeWebSocketClient()
        let geminiConfig = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com",
            model: "gemini-2.5-flash-native-audio-preview",
            apiKey: "test-key",
            handshakeTimeoutSeconds: 2.0
        )
        let gemini = GeminiLiveTransport(config: geminiConfig, socketFactory: { _ in geminiSocket })
        geminiSocket.pushIncoming(.string(#"{"setupComplete":{}}"#))
        try await gemini.connect()

        let geminiMultiToolMsg = """
        {
          "toolCall": {
            "functionCalls": [
              {"id": "g-1", "name": "ui_action", "args": {"op": "turn_page", "direction": "next", "create_if_needed": true}},
              {"id": "g-2", "name": "draw_axes_plot", "args": {"bounds": {"x": 200, "y": 200, "w": 500, "h": 360}, "curves": [{"expr": "x^2"}]}}
            ]
          }
        }
        """
        geminiSocket.pushIncoming(.string(geminiMultiToolMsg))

        var geminiCommitted: [(String, String)] = []
        let geminiReader = Task {
            for await ev in gemini.events {
                if case .actionCommitted(let cid, let action) = ev {
                    geminiCommitted.append((cid, action.toolName))
                    if geminiCommitted.count == 2 { break }
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(80))
        geminiReader.cancel()
        XCTAssertEqual(geminiCommitted.map(\.0), ["g-1", "g-2"])
        XCTAssertEqual(geminiCommitted.map(\.1), ["ui_action", "draw_axes_plot"])

        let sentBeforeResults = geminiSocket.sentStrings.count
        await gemini.sendToolResult(callID: "g-1", outputJSON: #"{"ok":true,"page":2}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, sentBeforeResults, "同批尚有未回传的 callID，不应提前发送残缺 toolResponse")
        await gemini.sendToolResult(callID: "g-2", outputJSON: #"{"ok":true,"strokes":12}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, sentBeforeResults + 1, "批次收齐后应一次性发出合并的 toolResponse")
        let lastGeminiSent = try XCTUnwrap(geminiSocket.sentStrings.last)
        let lastGeminiRoot = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(lastGeminiSent.utf8)) as? [String: Any])
        let toolResp = try XCTUnwrap(lastGeminiRoot["toolResponse"] as? [String: Any])
        let fnResps = try XCTUnwrap(toolResp["functionResponses"] as? [[String: Any]])
        XCTAssertEqual(fnResps.compactMap { $0["id"] as? String }, ["g-1", "g-2"])
        await gemini.disconnect()

        // 2) OpenAI Realtime：单轮 response 下发 2 个 function_call，仅在全部回传且 response.done 后发送唯一一次 response.create
        let openAISocket = MockRealtimeWebSocketClient()
        let openAIConfig = RealtimeSessionConfig(
            transportKind: .openAIRealtime,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-realtime-preview",
            apiKey: "test-key",
            handshakeTimeoutSeconds: 2.0
        )
        let openAI = OpenAIRealtimeTransport(config: openAIConfig, socketFactory: { _ in openAISocket })
        openAISocket.pushIncoming(.string(#"{"type":"session.created"}"#))
        try await openAI.connect()

        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-1","name":"ui_action"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.function_call_arguments.done","call_id":"oa-1","name":"ui_action","arguments":"{\"op\":\"turn_page\",\"page\":3}"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-2","name":"write_ink"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.function_call_arguments.done","call_id":"oa-2","name":"write_ink","arguments":"{\"text\":\"y = x^2\"}"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.done"}"#))

        var openAICommitted: [(String, String)] = []
        let openAIReader = Task {
            for await ev in openAI.events {
                if case .actionCommitted(let cid, let action) = ev {
                    openAICommitted.append((cid, action.toolName))
                    if openAICommitted.count == 2 { break }
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(80))
        openAIReader.cancel()
        XCTAssertEqual(openAICommitted.map(\.0), ["oa-1", "oa-2"])
        XCTAssertEqual(openAICommitted.map(\.1), ["ui_action", "write_ink"])

        let oaSentBefore = openAISocket.sentStrings.count
        await openAI.sendToolResult(callID: "oa-1", outputJSON: #"{"ok":true,"page":3}"#)
        let afterFirst = Array(openAISocket.sentStrings.dropFirst(oaSentBefore))
        XCTAssertEqual(afterFirst.count, 1, "第 1 个工具结果回传时只能发送 function_call_output，不得提前发 response.create")
        XCTAssertTrue(afterFirst[0].contains("function_call_output"))
        XCTAssertFalse(afterFirst[0].contains("response.create"))

        await openAI.sendToolResult(callID: "oa-2", outputJSON: #"{"ok":true,"strokes":6}"#)
        let afterSecond = Array(openAISocket.sentStrings.dropFirst(oaSentBefore))
        XCTAssertEqual(afterSecond.count, 3, "第 2 个工具结果回传后才补发唯一一次 response.create")
        XCTAssertTrue(afterSecond[1].contains("function_call_output"))
        XCTAssertTrue(afterSecond[2].contains("response.create"))
        await openAI.disconnect()
    }

    func testOpenAIRealtimeCancelledFailedAndInterruptedResponseDoesNotDeadlockNextTurn() async throws {
        let openAISocket = MockRealtimeWebSocketClient()
        let openAIConfig = RealtimeSessionConfig(
            transportKind: .openAIRealtime,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-realtime-preview",
            apiKey: "test-key",
            handshakeTimeoutSeconds: 2.0
        )
        let openAI = OpenAIRealtimeTransport(config: openAIConfig, socketFactory: { _ in openAISocket })
        openAISocket.pushIncoming(.string(#"{"type":"session.created"}"#))
        try await openAI.connect()

        func verifyFreshToolTurnSendsResponseCreate(callID: String, label: String) async {
            openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
            openAISocket.pushIncoming(.string("{\"type\":\"response.output_item.added\",\"item\":{\"type\":\"function_call\",\"call_id\":\"\(callID)\",\"name\":\"ui_action\"}}"))
            openAISocket.pushIncoming(.string("{\"type\":\"response.function_call_arguments.done\",\"call_id\":\"\(callID)\",\"name\":\"ui_action\",\"arguments\":\"{\\\"op\\\":\\\"turn_page\\\",\\\"direction\\\":\\\"next\\\"}\"}"))
            openAISocket.pushIncoming(.string(#"{"type":"response.done","response":{"status":"completed"}}"#))
            try? await Task.sleep(for: .milliseconds(50))

            let before = openAISocket.sentStrings.count
            await openAI.sendToolResult(callID: callID, outputJSON: #"{"ok":true,"page":2}"#)
            let sent = Array(openAISocket.sentStrings.dropFirst(before))
            XCTAssertEqual(sent.count, 2, "\(label)：下一轮回传工具结果必须发出 function_call_output + response.create，绝不可被旧轮次锁死")
            XCTAssertTrue(sent.contains { $0.contains("function_call_output") && $0.contains(callID) })
            XCTAssertTrue(sent.contains { $0.contains("response.create") })
        }

        // 1) output_item.added 后 response.done(status:"cancelled")（未到 arguments.done）
        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-cancel-1","name":"ui_action"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.done","response":{"status":"cancelled"}}"#))
        try? await Task.sleep(for: .milliseconds(40))
        await verifyFreshToolTurnSendsResponseCreate(callID: "oa-recover-1", label: "response.done(cancelled) 恢复")

        // 2) response.failed 中断
        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-fail-1","name":"write_ink"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.failed","response":{"status":"failed"}}"#))
        try? await Task.sleep(for: .milliseconds(40))
        await verifyFreshToolTurnSendsResponseCreate(callID: "oa-recover-2", label: "response.failed 恢复")

        // 3) 服务端 VAD 打断（input_audio_buffer.speech_started）
        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-vad-1","name":"write_ink"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"input_audio_buffer.speech_started"}"#))
        try? await Task.sleep(for: .milliseconds(40))
        await verifyFreshToolTurnSendsResponseCreate(callID: "oa-recover-3", label: "speech_started 恢复")

        // 4) 客户端主动 interrupt()
        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-int-1","name":"write_ink"}}"#))
        try? await Task.sleep(for: .milliseconds(30))
        await openAI.interrupt()
        await verifyFreshToolTurnSendsResponseCreate(callID: "oa-recover-4", label: "interrupt() 恢复")

        // 5) 同一 response 内含未闭合到 arguments.done 的孤儿 item（response.done completed 时必须释放孤儿 ID）
        openAISocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-orphan","name":"write_ink"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.output_item.added","item":{"type":"function_call","call_id":"oa-good","name":"ui_action"}}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.function_call_arguments.done","call_id":"oa-good","name":"ui_action","arguments":"{\"op\":\"turn_page\",\"page\":3}"}"#))
        openAISocket.pushIncoming(.string(#"{"type":"response.done","response":{"status":"completed"}}"#))
        try? await Task.sleep(for: .milliseconds(50))
        let beforeOrphan = openAISocket.sentStrings.count
        await openAI.sendToolResult(callID: "oa-good", outputJSON: #"{"ok":true,"page":3}"#)
        let sentOrphan = Array(openAISocket.sentStrings.dropFirst(beforeOrphan))
        XCTAssertEqual(sentOrphan.count, 2, "未闭合的孤儿 output_item 不得阻止已闭合工具回传后触发 response.create")
        XCTAssertTrue(sentOrphan.contains { $0.contains("response.create") })

        await openAI.disconnect()
    }

    func testGeminiLiveToolCallCancellationAndInterruptPreventBatchHangOrLeak() async throws {
        let geminiSocket = MockRealtimeWebSocketClient()
        let geminiConfig = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com",
            model: "gemini-2.5-flash-native-audio-preview",
            apiKey: "test-key",
            handshakeTimeoutSeconds: 2.0
        )
        let gemini = GeminiLiveTransport(config: geminiConfig, socketFactory: { _ in geminiSocket })
        geminiSocket.pushIncoming(.string(#"{"setupComplete":{}}"#))
        try await gemini.connect()

        // 1) 部分取消（g-1 已回传暂存，随后服务端取消 g-2）：必须立即冲刷仅含 g-1 的 toolResponse，且晚到的 g-2 不再误发
        geminiSocket.pushIncoming(.string("""
        {"toolCall":{"functionCalls":[
          {"id":"g-c1","name":"ui_action","args":{"op":"turn_page","direction":"next"}},
          {"id":"g-c2","name":"write_ink","args":{"text":"y = x^2"}}
        ]}}
        """))
        try? await Task.sleep(for: .milliseconds(40))
        let before1 = geminiSocket.sentStrings.count
        await gemini.sendToolResult(callID: "g-c1", outputJSON: #"{"ok":true,"page":2}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, before1, "g-c2 尚未取消前暂存 g-c1")

        geminiSocket.pushIncoming(.string(#"{"toolCallCancellation":{"ids":["g-c2"]}}"#))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(geminiSocket.sentStrings.count, before1 + 1, "收到 g-c2 取消后必须立即冲刷已完成的 g-c1")
        let flushed1 = try XCTUnwrap(geminiSocket.sentStrings.last)
        XCTAssertTrue(flushed1.contains("g-c1"))
        XCTAssertFalse(flushed1.contains("g-c2"))

        // 晚到的已取消 callID 回传必须静默丢弃，不得发非法 toolResponse
        await gemini.sendToolResult(callID: "g-c2", outputJSON: #"{"ok":true}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, before1 + 1, "已取消的 g-c2 晚到回传不得发出冗余 toolResponse")

        // 2) 部分取消先于剩余工具完成到达：先取消 g-c4，随后 g-c3 完成应立刻发出单条响应
        geminiSocket.pushIncoming(.string("""
        {"toolCall":{"functionCalls":[
          {"id":"g-c3","name":"ui_action","args":{"op":"turn_page","page":3}},
          {"id":"g-c4","name":"write_ink","args":{"text":"a = 1"}}
        ]}}
        """))
        geminiSocket.pushIncoming(.string(#"{"toolCallCancellation":{"ids":["g-c4"]}}"#))
        try? await Task.sleep(for: .milliseconds(50))
        let before2 = geminiSocket.sentStrings.count
        await gemini.sendToolResult(callID: "g-c3", outputJSON: #"{"ok":true,"page":3}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, before2 + 1)
        let flushed2 = try XCTUnwrap(geminiSocket.sentStrings.last)
        XCTAssertTrue(flushed2.contains("g-c3"))
        XCTAssertFalse(flushed2.contains("g-c4"))

        // 3) serverContent.interrupted == true 与 interrupt() 均须清空残留批次且不影响后续新批次
        geminiSocket.pushIncoming(.string("""
        {"toolCall":{"functionCalls":[
          {"id":"g-b1","name":"ui_action","args":{"op":"turn_page","direction":"next"}},
          {"id":"g-b2","name":"write_ink","args":{"text":"b"}}
        ]}}
        """))
        geminiSocket.pushIncoming(.string(#"{"serverContent":{"interrupted":true}}"#))
        try? await Task.sleep(for: .milliseconds(50))
        let before3 = geminiSocket.sentStrings.count
        await gemini.sendToolResult(callID: "g-b1", outputJSON: #"{"ok":true}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, before3, "服务端打断后旧批次遗留回传必须被丢弃防泄漏")

        geminiSocket.pushIncoming(.string("""
        {"toolCall":{"functionCalls":[
          {"id":"g-b3","name":"ui_action","args":{"op":"turn_page","direction":"next"}},
          {"id":"g-b4","name":"write_ink","args":{"text":"c"}}
        ]}}
        """))
        try? await Task.sleep(for: .milliseconds(40))
        await gemini.interrupt()
        let before4 = geminiSocket.sentStrings.count
        await gemini.sendToolResult(callID: "g-b3", outputJSON: #"{"ok":true}"#)
        XCTAssertEqual(geminiSocket.sentStrings.count, before4, "客户端 interrupt() 后旧批次必须彻底清空")

        await gemini.disconnect()
    }

    func testAdversarialNegationAndCrossPageReferenceNeverTriggerFalsePageTurn() {
        let nonNavUtterances = [
            "别翻页，直接在这里画一个抛物线",
            "不要新建空白页，就在这里画一个圆",
            "别翻页直接在这里画抛物线",
            "看看下一页提到的那个公式，在这里画出来",
            "上一页那个思路，在当前页画一下",
            "看看下一页提到的那个公式在这里画出来",
            "不用翻页，在这页写 y = x^2",
            "不要跳到第3页，留在当前页画一个三角形"
        ]

        for phrase in nonNavUtterances {
            XCTAssertNil(
                RealtimeFallbackActionSynthesizer.inferLeadingNavigationAction(from: phrase),
                "对抗负样本不得误触发前置导航防漏守护：\(phrase)"
            )
            let synth = RealtimeFallbackActionSynthesizer.synthesize(
                utterance: phrase,
                assistantText: "",
                includeCoursewareTools: false
            )
            let hasTurnPage = synth.actions.contains { action in
                if case .uiAction(let cmd) = action, cmd.op == .turnPage { return true }
                return false
            }
            XCTAssertFalse(hasTurnPage, "对抗负样本不得误合成 turnPage 动作：\(phrase)")
        }

        // 同时确认画图/写字本体意图仍被正确保留
        let parabolaNeg = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "别翻页，直接在这里画一个抛物线",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .drawAxesPlot = parabolaNeg.actions.first {
            // ok
        } else {
            XCTFail("「别翻页，直接在这里画一个抛物线」应保留当前页画抛物线，实际：\(parabolaNeg.actions)")
        }

        let parabolaNoComma = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "别翻页直接在这里画抛物线",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .drawAxesPlot = parabolaNoComma.actions.first {
            // ok
        } else {
            XCTFail("「别翻页直接在这里画抛物线」应保留当前页画抛物线，实际：\(parabolaNoComma.actions)")
        }

        let circleNeg = RealtimeFallbackActionSynthesizer.synthesize(
            utterance: "不要新建空白页，就在这里画一个圆",
            assistantText: "",
            includeCoursewareTools: false
        )
        if case .drawShape(let shape) = circleNeg.actions.first {
            XCTAssertEqual(shape.kind, .circle)
        } else {
            XCTFail("「不要新建空白页，就在这里画一个圆」应保留当前页画圆，实际：\(circleNeg.actions)")
        }
    }

    // MARK: - Skydive 静音不中断与末段语音结算回归测试（Gemini Live / OpenAI Realtime / LocalStreamingASR）

    func testGeminiLiveMuteFlushesAudioStreamEndWithoutInterruptingInFlightTurn() async throws {
        let mockSocket = MockRealtimeWebSocketClient()
        let config = RealtimeSessionConfig(
            transportKind: .geminiLive,
            protocolKind: .google,
            baseURL: "https://generativelanguage.googleapis.com",
            model: "gemini-2.5-flash-native-audio-preview",
            apiKey: "test-key",
            enableVoicePlayback: false,
            handshakeTimeoutSeconds: 1.5
        )
        let transport = GeminiLiveTransport(config: config) { _ in mockSocket }

        let receivedEvents = LockedEventRecorder()
        let collector = Task {
            for await event in transport.events {
                receivedEvents.append(event)
            }
        }
        defer { collector.cancel() }

        let connectTask = Task { try await transport.connect() }
        try await Task.sleep(for: .milliseconds(30))
        mockSocket.pushIncoming(.string(#"{"setupComplete":{}}"#))
        try await connectTask.value

        // 1) 未发音频时关闭麦克风：绝不发送无意义的 audioStreamEnd
        await transport.finishAudioInputTurn()
        XCTAssertFalse(mockSocket.sentStrings.contains { $0.contains("audioStreamEnd") })

        // 2) 上行一段 PCM 语音后立刻关闭麦克风：必须主动发 realtimeInput.audioStreamEnd 且进入 .thinking，绝不发 .interrupted
        let pcm = Data(repeating: 0x1A, count: 3_200)
        await transport.sendAudioPCM(pcm, sampleRate: 16_000)
        await transport.finishAudioInputTurn()
        try await Task.sleep(for: .milliseconds(30))

        let streamEndCountAfterFirstMute = mockSocket.sentStrings.filter { $0.contains(#""audioStreamEnd":true"#) }.count
        XCTAssertEqual(streamEndCountAfterFirstMute, 1, "Gemini Live 静音瞬间必须发出一次 realtimeInput.audioStreamEnd 结算本轮音频")
        XCTAssertTrue(receivedEvents.events.contains(.stateChanged(.thinking)), "静音结算后应切入 .thinking 提示服务端开始思考")
        XCTAssertFalse(receivedEvents.events.contains(.interrupted), "关闭麦克风绝不能触发 .interrupted 打断在途思考")

        // 3) 重复调用 finishAudioInputTurn()（无新音频）应为幂等 no-op
        await transport.finishAudioInputTurn()
        XCTAssertEqual(
            mockSocket.sentStrings.filter { $0.contains(#""audioStreamEnd":true"#) }.count,
            1,
            "无新音频时不应重复发送 audioStreamEnd"
        )

        // 4) 服务端在静音期间下发工具调用并回传结果，整个响应链照常跑通
        mockSocket.pushIncoming(.string(#"{"toolCall":{"functionCalls":[{"id":"c-mute-1","name":"write_ink","args":{"text":"x+y=1","anchor":{"x":300,"y":300}}}]}}"#))
        try await Task.sleep(for: .milliseconds(30))
        let sawAction = receivedEvents.events.contains {
            if case .actionCommitted(let cid, _) = $0 { return cid == "c-mute-1" }
            return false
        }
        XCTAssertTrue(sawAction, "静音后服务端返回的 functionCalls 必须照常执行")
        await transport.sendToolResult(callID: "c-mute-1", outputJSON: #"{"ok":true}"#)
        XCTAssertTrue(mockSocket.sentStrings.contains { $0.contains("c-mute-1") && $0.contains("toolResponse") })

        // 5) 取消静音后再次说新指令并静音，应能再次触发新一轮 audioStreamEnd
        await transport.sendAudioPCM(pcm, sampleRate: 16_000)
        await transport.finishAudioInputTurn()
        XCTAssertEqual(
            mockSocket.sentStrings.filter { $0.contains(#""audioStreamEnd":true"#) }.count,
            2,
            "取消静音恢复收音后，下一轮静音应再次正常发送 audioStreamEnd"
        )

        await transport.disconnect()
    }

    func testOpenAIRealtimeMuteCommitsBufferedAudioAndRespectsInFlightResponse() async throws {
        let mockSocket = MockRealtimeWebSocketClient()
        let config = RealtimeSessionConfig(
            transportKind: .openAIRealtime,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-realtime-preview",
            apiKey: "test-key",
            enableVoicePlayback: false,
            handshakeTimeoutSeconds: 1.5
        )
        let transport = OpenAIRealtimeTransport(config: config) { _ in mockSocket }

        let receivedEvents = LockedEventRecorder()
        let collector = Task {
            for await event in transport.events {
                receivedEvents.append(event)
            }
        }
        defer { collector.cancel() }

        let connectTask = Task { try await transport.connect() }
        try await Task.sleep(for: .milliseconds(30))
        mockSocket.pushIncoming(.string(#"{"type":"session.created"}"#))
        try await connectTask.value

        // 1) 不足 100ms（< 4800 字节）微弱噪声时静音：绝不发空 commit 避免服务端报错
        await transport.sendAudioPCM(Data(repeating: 0x05, count: 800), sampleRate: 24_000)
        await transport.finishAudioInputTurn()
        XCTAssertFalse(mockSocket.sentStrings.contains { $0.contains("input_audio_buffer.commit") })

        // 2) 说完一段有效音频（>= 4800 字节）后未暂停直接静音：必须发 input_audio_buffer.commit + response.create，绝不发 response.cancel
        await transport.sendAudioPCM(Data(repeating: 0x12, count: 5_200), sampleRate: 24_000)
        await transport.finishAudioInputTurn()
        try await Task.sleep(for: .milliseconds(30))

        let commits = mockSocket.sentStrings.filter { $0.contains(#""type":"input_audio_buffer.commit""#) }
        let creates = mockSocket.sentStrings.filter { $0.contains(#""type":"response.create""#) }
        let cancels = mockSocket.sentStrings.filter { $0.contains(#""type":"response.cancel""#) }
        XCTAssertEqual(commits.count, 1, "OpenAI Realtime 静音瞬间必须提交已缓冲音频")
        XCTAssertEqual(creates.count, 1, "手动提交音频后必须附发 response.create 立即触发服务端思考")
        XCTAssertEqual(cancels.count, 0, "关闭麦克风严禁发送 response.cancel 中断响应")
        XCTAssertTrue(receivedEvents.events.contains(.stateChanged(.thinking)))

        // 3) 若服务端正在生成回复（response.created），即便此时再发音频并静音也绝不可冲突发 response.create 或 response.cancel
        mockSocket.pushIncoming(.string(#"{"type":"response.created"}"#))
        try await Task.sleep(for: .milliseconds(25))
        await transport.sendAudioPCM(Data(repeating: 0x22, count: 6_000), sampleRate: 24_000)
        await transport.finishAudioInputTurn()
        XCTAssertEqual(
            mockSocket.sentStrings.filter { $0.contains(#""type":"response.create""#) }.count,
            1,
            "已有在途响应时关闭麦克风绝不能并发再发 response.create"
        )
        XCTAssertEqual(
            mockSocket.sentStrings.filter { $0.contains(#""type":"response.cancel""#) }.count,
            0
        )

        // 4) 极罕见竞态错误 input_audio_buffer_commit_empty 与 conversation_already_has_active_response 必须被静默吸收不污染错误流
        var names: [String: String] = [:]
        var buffers: [String: String] = [:]
        let benignEmpty = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"error","error":{"code":"input_audio_buffer_commit_empty","message":"buffer too small"}}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(benignEmpty.isEmpty, "良性空提交竞态错误不应作为可见错误冒泡")
        let benignActive = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"error","error":{"code":"conversation_already_has_active_response","message":"active response in progress"}}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(benignActive.isEmpty, "静音手动 create 与服务端 VAD 毫秒级碰撞的 active_response 竞态不应冒泡打断流水线")

        await transport.disconnect()
    }

    func testLocalStreamingASRMuteFinishCurrentUtteranceFlushesPendingAndShortBurstSpeech() async {
        let mockEngine = MockMuteFlushLocalASREngine(transcript: "画一个抛物线并标出顶点")
        let session = LocalStreamingASRSession(
            engine: mockEngine,
            vadModelURL: nil,
            preRollMilliseconds: 100,
            partialIntervalMilliseconds: 2000,
            endpointSilenceMilliseconds: 1200,
            maxUtteranceSeconds: 10.0
        )

        // 1) 纯静音时关闭麦克风：finishCurrentUtterance 必须返回 nil，绝不误触发噪声识别
        let silence = [Float](repeating: 0.0005, count: 1024)
        let silenceEvents = await session.appendPCM16k(silence)
        XCTAssertTrue(silenceEvents.isEmpty)
        let muteDuringSilence = await session.finishCurrentUtterance()
        XCTAssertNil(muteDuringSilence)
        XCTAssertEqual(mockEngine.callCount, 0)

        // 2) 说完一段有效语音（远未达到 1200ms 静音断句阈值）立刻点静音：必须立刻结算并吐出 .final
        let speech = [Float](repeating: 0.25, count: 2048)
        let liveEvents = await session.appendPCM16k(speech)
        XCTAssertTrue(liveEvents.contains(.speechStarted))
        XCTAssertFalse(liveEvents.contains { if case .final = $0 { return true }; return false })

        let flushed = await session.finishCurrentUtterance()
        guard case .final(let result) = flushed else {
            return XCTFail("静音瞬间必须立即把未收口语音缓冲结算为 .final，而不是丢弃")
        }
        XCTAssertEqual(result.text, "画一个抛物线并标出顶点")
        XCTAssertEqual(mockEngine.callCount, 1)

        // 3) 极短起声（仅 1 帧高能量，未满足连续 2 帧 isInSpeech 门限）立刻点静音：同样抢救结算不丢短口令
        let shortBurst = [Float](repeating: 0.30, count: 512)
        _ = await session.appendPCM16k(shortBurst)
        let shortFlushed = await session.finishCurrentUtterance()
        guard case .final(let shortResult) = shortFlushed else {
            return XCTFail("极短口令起声后立即静音也应抢救结算")
        }
        XCTAssertEqual(shortResult.text, "画一个抛物线并标出顶点")
    }

    private final class LockedEventRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [RealtimeEvent] = []
        var events: [RealtimeEvent] { lock.withLock { _events } }
        func append(_ event: RealtimeEvent) { lock.withLock { _events.append(event) } }
    }

    private final class MockMuteFlushLocalASREngine: LocalASREngineProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _callCount = 0
        let transcript: String

        var callCount: Int { lock.withLock { _callCount } }
        var isAvailable: Bool { get async { true } }

        init(transcript: String) {
            self.transcript = transcript
        }

        func prepare() async throws {}
        func unload() async {}

        func transcribePCM16k(
            _ samples: [Float],
            language: LocalASRLanguageMode,
            contextHints: [String]
        ) async throws -> LocalASRResult {
            lock.withLock { _callCount += 1 }
            return LocalASRResult(
                text: transcript,
                rawText: transcript,
                detectedLanguage: "zh",
                tokens: [],
                durationSeconds: Double(samples.count) / 16_000.0
            )
        }

        func transcribeAudioFile(
            at url: URL,
            language: LocalASRLanguageMode,
            contextHints: [String],
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> LocalASRFileResult {
            LocalASRFileResult(
                text: transcript,
                detectedLanguage: "zh",
                tokens: [],
                audioDurationSeconds: 0.5
            )
        }
    }

    private static func parseHexRGB(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count >= 6, let val = UInt32(cleaned.prefix(6), radix: 16) else {
            return (0.12, 0.31, 0.72)
        }
        return (
            CGFloat((val >> 16) & 0xFF) / 255.0,
            CGFloat((val >> 8) & 0xFF) / 255.0,
            CGFloat(val & 0xFF) / 255.0
        )
    }

    private static func writePNG(_ cgImage: CGImage, to url: URL) throws {
        #if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "PNGExport", code: 1)
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "PNGExport", code: 2)
        }
        #else
        throw NSError(domain: "PNGExport", code: 3)
        #endif
    }
}

// MARK: - 测试用 Mock WebSocket 客户端

private final class MockRealtimeWebSocketClient: RealtimeWebSocketClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _sentStrings: [String] = []
    private var _wasCancelled = false
    private var _closeCode: URLSessionWebSocketTask.CloseCode = .invalid
    private var _closeReason: Data?
    private var incomingQueue: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var waitingReceive: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?

    var sentStrings: [String] { lock.withLock { _sentStrings } }
    var wasCancelled: Bool { lock.withLock { _wasCancelled } }
    var closeCode: URLSessionWebSocketTask.CloseCode { lock.withLock { _closeCode } }
    var closeReason: Data? { lock.withLock { _closeReason } }

    func resume() {}

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        lock.withLock {
            switch message {
            case .string(let s): _sentStrings.append(s)
            case .data(let d): _sentStrings.append(String(data: d, encoding: .utf8) ?? "")
            @unknown default: break
            }
        }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { cont in
            let immediate: Result<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
                if !incomingQueue.isEmpty {
                    return incomingQueue.removeFirst()
                }
                if _wasCancelled {
                    return .failure(CancellationError())
                }
                waitingReceive = cont
                return nil
            }
            if let immediate {
                cont.resume(with: immediate)
            }
        }
    }

    func pushIncoming(_ msg: URLSessionWebSocketTask.Message) {
        let waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            if let w = waitingReceive {
                waitingReceive = nil
                return w
            }
            incomingQueue.append(.success(msg))
            return nil
        }
        waiter?.resume(returning: msg)
    }

    func failReceive(closeCode: URLSessionWebSocketTask.CloseCode, reason: String?, error: Error) {
        let waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            _closeCode = closeCode
            _closeReason = reason?.data(using: .utf8)
            if let w = waitingReceive {
                waitingReceive = nil
                return w
            }
            incomingQueue.append(.failure(error))
            return nil
        }
        waiter?.resume(throwing: error)
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            _wasCancelled = true
            if _closeCode == .invalid { _closeCode = closeCode }
            if _closeReason == nil { _closeReason = reason }
            let w = waitingReceive
            waitingReceive = nil
            return w
        }
        waiter?.resume(throwing: CancellationError())
    }
}
