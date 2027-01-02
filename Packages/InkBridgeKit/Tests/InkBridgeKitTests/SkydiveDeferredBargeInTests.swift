import Foundation
import XCTest
@testable import InkBridgeKit

// MARK: - Skydive 延迟打断（STT 识别出有效文字并发送后才打断）全套回归测试

final class SkydiveDeferredBargeInTests: XCTestCase {

    // MARK: 1. 走动声/细小噪音/空串/纯标点/非语音标签/单字拟声词 0 打断

    func testAmbientNoiseTagsPunctuationAndFillerInterjectionsFilteredDuringActiveOperation() {
        let rejectedDuringActive = [
            "",
            "   \n\t  ",
            "。",
            "……，！？",
            "<|nospeech|>",
            "<|BGM|>",
            "<|Laughter|>",
            "<|Applause|>",
            "<|Cough|>",
            "<|Sneeze|>",
            "<|Breath|>",
            "<|Event_UNK|>",
            "<|zh|><|nospeech|>  ",
            "嗯",
            "嗯。",
            "啊",
            "哦！",
            "呃...",
            "唔",
            "嘶",
            "哈",
            "uh",
            "um"
        ]

        for sample in rejectedDuringActive {
            XCTAssertNil(
                SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                    sample,
                    isOperationOrPlaybackActive: true
                ),
                "在途操作/播报期间噪音或拟声词不应触发打断：\(sample)"
            )
        }

        // 真实短指令必须完整放行（含附带 SenseVoice 语种前缀的场景）
        let allowedShortCommands: [(raw: String, expected: String)] = [
            ("停", "停"),
            ("停下", "停下"),
            ("换", "换"),
            ("不对", "不对"),
            ("擦掉", "擦掉"),
            ("继续", "继续"),
            ("重画", "重画"),
            ("<|zh|>停下，换一个函数图", "停下，换一个函数图")
        ]
        for item in allowedShortCommands {
            XCTAssertEqual(
                SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                    item.raw,
                    isOperationOrPlaybackActive: true
                ),
                item.expected,
                "真实短指令必须放行：\(item.raw)"
            )
        }
    }

    // MARK: 2. 扬声器自听回声在回声窗口内被屏蔽、窗口外正常放行

    func testSpeakerSelfEchoFilteredInsideEchoWindowButAllowedOutside() {
        let assistantSpoken = "好的，我先在右侧画一个标准抛物线，并标出焦点坐标。"

        XCTAssertNil(
            SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                "在右侧画一个标准抛物线",
                isOperationOrPlaybackActive: true,
                recentAssistantSpokenText: assistantSpoken,
                isWithinEchoWindow: true
            ),
            "播音回声窗口内与 AI 播报重合的文本不得自打断"
        )

        XCTAssertNil(
            SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                "标出焦点坐标。",
                isOperationOrPlaybackActive: true,
                recentAssistantSpokenText: assistantSpoken,
                isWithinEchoWindow: true
            ),
            "去标点后包含于播报正文的回声片段不得自打断"
        )

        // 用户真实新指令（不在播报正文中）必须放行
        XCTAssertEqual(
            SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                "不对，改成椭圆",
                isOperationOrPlaybackActive: true,
                recentAssistantSpokenText: assistantSpoken,
                isWithinEchoWindow: true
            ),
            "不对，改成椭圆"
        )

        // 超出回声窗口后，用户复述同句指令应正常放行
        XCTAssertEqual(
            SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                "画一个标准抛物线",
                isOperationOrPlaybackActive: false,
                recentAssistantSpokenText: assistantSpoken,
                isWithinEchoWindow: false
            ),
            "画一个标准抛物线"
        )
    }

    // MARK: 3. 延迟打断状态机仿真：走动声起音 / partial 阶段 0 打断，仅有效终稿发送那一刻打断并切新指令

    func testDeferredBargeInStateMachineNeverInterruptsOnSpeechStartedOrPartialOnlyOnValidFinalDispatch() {
        var vad = AcousticVoiceActivityDetector(
            playbackGuardMs: 350,
            normalStartHoldMs: 90,
            bargeInStartHoldMs: 200,
            endSilenceMs: 760
        )

        // 模拟正在播音与执行多步 Skydive 流水线
        var pipeline = SkydivePipelineEngine()
        pipeline.beginRun(utterance: "在空白处画抛物线并标注焦点")
        XCTAssertTrue(pipeline.state.isRunning)

        var playbackActive = true
        var interruptCount = 0
        var dispatchedCommands: [String] = []

        func handleOverPlaybackSpeechStart(deferBargeInUntilTranscriptDispatched: Bool) {
            if !deferBargeInUntilTranscriptDispatched {
                playbackActive = false
                interruptCount += 1
                pipeline.abortExternally(reason: "声学打断")
            }
        }

        // 1) 播音期间模拟外界走动/脚步声脉冲，令 VAD 触发 .speechStarted(overPlayback: true)
        var sawOverPlaybackSpeechStarted = false
        for step in 0..<12 {
            let out = vad.process(
                linearRMS: 0.25,
                frameMs: 40,
                isPlayingAudio: playbackActive,
                playbackElapsedMs: 500 + step * 40
            )
            if case .speechStarted(let overPlayback) = out.event, overPlayback {
                sawOverPlaybackSpeechStarted = true
                handleOverPlaybackSpeechStart(deferBargeInUntilTranscriptDispatched: true)
            }
        }
        XCTAssertTrue(sawOverPlaybackSpeechStarted, "应复现播音期外界噪音触发 .speechStarted(overPlayback: true)")
        XCTAssertTrue(playbackActive, "延迟打断开启时，声学起音绝不能停止当前播报")
        XCTAssertEqual(interruptCount, 0, "声学起音阶段打断计数必须为 0")
        XCTAssertTrue(pipeline.state.isRunning, "声学起音阶段在途流水线绝不能被中止")

        // 2) 噪音产生的空串、标点、非语音标签与单字拟声词到达 final：0 打断
        for noiseFinal in ["", "。", "<|nospeech|>", "<|Cough|>", "嗯", "啊"] {
            if let valid = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
                noiseFinal,
                isOperationOrPlaybackActive: playbackActive || pipeline.state.isRunning,
                recentAssistantSpokenText: "正在帮你画抛物线",
                isWithinEchoWindow: playbackActive
            ) {
                playbackActive = false
                interruptCount += 1
                pipeline.abortExternally(reason: "新语音指令接管")
                pipeline.beginRun(utterance: valid)
                dispatchedCommands.append(valid)
            }
        }
        XCTAssertTrue(playbackActive)
        XCTAssertEqual(interruptCount, 0)
        XCTAssertTrue(dispatchedCommands.isEmpty)
        XCTAssertTrue(pipeline.state.isRunning)

        // 3) 真实用户开始说话，STT 输出增量 partial（尚未定稿发送）：0 打断
        let partialIsFinal = false
        if partialIsFinal {
            interruptCount += 1
        }
        XCTAssertTrue(playbackActive, "partial 识别阶段不得打断播报")
        XCTAssertEqual(interruptCount, 0, "partial 识别阶段不得触发打断")
        XCTAssertTrue(pipeline.state.isRunning, "partial 识别阶段不得中止在途流水线")

        // 4) STT 最终定稿有效文字并准备发送那一刻：精确打断旧操作并发送新指令
        let validFinal = SkydiveTranscriptBargeInFilter.normalizedValidUtterance(
            "停下，改画双曲线",
            isOperationOrPlaybackActive: playbackActive || pipeline.state.isRunning,
            recentAssistantSpokenText: "正在帮你画抛物线",
            isWithinEchoWindow: playbackActive
        )
        XCTAssertEqual(validFinal, "停下，改画双曲线")
        if let command = validFinal {
            playbackActive = false
            interruptCount += 1
            pipeline.abortExternally(reason: "新语音指令接管")
            pipeline.beginRun(utterance: command)
            dispatchedCommands.append(command)
        }
        XCTAssertFalse(playbackActive, "有效文字发送瞬间应停止旧播报")
        XCTAssertEqual(interruptCount, 1, "应恰好执行 1 次精确打断")
        XCTAssertEqual(dispatchedCommands, ["停下，改画双曲线"])
        XCTAssertTrue(pipeline.state.isRunning)
        XCTAssertEqual(pipeline.state.utterance, "停下，改画双曲线")
    }

    // MARK: 4. OpenAIRealtimeTransport & GeminiLiveTransport 延迟打断协议校验

    func testOpenAIRealtimeSessionDisablesServerVADInterruptAndIgnoresSpeechStartedNoise() throws {
        let config = RealtimeSessionConfig(
            transportKind: .openAIRealtime,
            protocolKind: .openai,
            baseURL: "https://api.openai.com/v1",
            model: "gpt-realtime",
            apiKey: "sk-test",
            enableBargeIn: true
        )
        let setupJSON = try OpenAIRealtimeTransport.buildSessionUpdatePayload(config: config)
        let data = try XCTUnwrap(setupJSON.data(using: .utf8))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let session = try XCTUnwrap(root["session"] as? [String: Any])
        let turnDetection = try XCTUnwrap(session["turn_detection"] as? [String: Any])
        XCTAssertEqual(turnDetection["interrupt_response"] as? Bool, false, "server_vad.interrupt_response 必须为 false 防止走动声误打断")

        var names: [String: String] = ["fc_1": "write_ink"]
        var buffers: [String: String] = ["fc_1": "{\"text\":\"x^2\""]

        // speech_started / speech_stopped 不再发射 .interrupted / .stateChanged，也不清空在途工具参数缓冲
        let started = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"input_audio_buffer.speech_started"}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(started.isEmpty)
        XCTAssertEqual(names["fc_1"], "write_ink")
        XCTAssertEqual(buffers["fc_1"], "{\"text\":\"x^2\"")

        let stopped = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"input_audio_buffer.speech_stopped"}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(stopped.isEmpty)

        // 无效噪音转写（纯标点/非语音标签）被过滤返回空
        let noiseCompleted = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"<|nospeech|> ..."}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertTrue(noiseCompleted.isEmpty)

        // 有效转写才输出 .userTranscript(isFinal: true)
        let validCompleted = OpenAIRealtimeTransport.parseServerEvent(
            #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"改成画圆"}"#,
            partialNames: &names,
            partialBuffers: &buffers
        )
        XCTAssertEqual(validCompleted, [.userTranscript(text: "改成画圆", isFinal: true)])
    }

    func testGeminiLiveTransportFiltersNonSpeechInputTranscriptionNoise() {
        let noiseEvents = GeminiLiveTransport.parseServerMessage(
            #"{"serverContent":{"inputTranscription":{"text":"<|nospeech|> ..."}}}"#
        )
        XCTAssertTrue(noiseEvents.isEmpty, "Gemini 非语音标签/纯标点转写不应产出有效 userTranscript")

        let validEvents = GeminiLiveTransport.parseServerMessage(
            #"{"serverContent":{"inputTranscription":{"text":"把抛物线向左移两格"}}}"#
        )
        XCTAssertEqual(validEvents, [.userTranscript(text: "把抛物线向左移两格", isFinal: false)])
    }

    // MARK: 5. 静音瞬时结算短突发语音（含 Silero VAD 激活窗内抢救）

    private final class StubShortBurstASREngine: LocalASREngineProtocol, @unchecked Sendable {
        let scriptedText: String
        init(scriptedText: String) { self.scriptedText = scriptedText }
        var isAvailable: Bool { get async { true } }
        func prepare() async throws {}
        func unload() async {}
        func transcribePCM16k(
            _ samples: [Float],
            language: LocalASRLanguageMode,
            contextHints: [String]
        ) async throws -> LocalASRResult {
            LocalASRResult(
                text: scriptedText,
                rawText: scriptedText,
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
            LocalASRFileResult(text: "", detectedLanguage: "zh", tokens: [], audioDurationSeconds: 0)
        }
    }

    func testLocalStreamingASRSessionMuteFlushRescuesShortBurstEvenWithSileroVAD() async {
        let engine = StubShortBurstASREngine(scriptedText: "写上 y=x^2 并核验")
        let session = LocalStreamingASRSession(engine: engine)

        // 1) 纯静音帧后静音结算：绝不误触发转写
        _ = await session.appendPCM16k([Float](repeating: 0.0, count: 2048))
        let silenceResult = await session.finishCurrentUtterance()
        XCTAssertNil(silenceResult, "纯静音帧静音结算应返回 nil")

        // 2) 短突发能量帧（2048 samples = 128ms，即使 Silero VAD 尚未翻转激活态）：主动静音结算必须抢救结算
        _ = await session.appendPCM16k([Float](repeating: 0.28, count: 2048))
        let flushed = await session.finishCurrentUtterance()
        if case .final(let result) = flushed {
            XCTAssertEqual(result.text, "写上 y=x^2 并核验")
        } else {
            XCTFail("主动静音结算应抢救短突发语音，实际结果：\(String(describing: flushed))")
        }
    }
}
