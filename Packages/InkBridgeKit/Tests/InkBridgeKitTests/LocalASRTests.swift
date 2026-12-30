import AVFoundation
import Foundation
import XCTest
@testable import InkBridgeKit

// MARK: - 本地抗口音 ASR 单元测试与 SenseVoice-Small 端到端实测

final class LocalASRTests: XCTestCase {

    // MARK: - 1. MathASRPhrasePostProcessor 数学与中英混排后处理测试

    func testStripSpecialTagsAndDisabledMode() {
        let raw = "<|zh|><|NEUTRAL|><|Speech|><|withitn|>  三角形 a b c  "
        XCTAssertEqual(MathASRPhrasePostProcessor.stripSpecialTags(raw), "三角形 a b c")
        // disabled 模式仅剥离标签，不做数学改写
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process(raw, enabled: false),
            "三角形 a b c"
        )
        // enabled 模式正常规范化
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process(raw, enabled: true),
            "三角形 ABC"
        )
    }

    func testGeometryVerticesAndLowercaseLinePreservation() {
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("请画一个三角形 a b c"),
            "请画一个三角形 ABC"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("连接线段 a b 和线段 c d"),
            "连接线段 AB 和线段 CD"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("角 a b c 等于 60 度"),
            "角 ABC 等于 60 度"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("过点 p 作直线 l 的垂线"),
            "过点 P 作直线 l 的垂线"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("直线 L 平行于直线 a b"),
            "直线 l 平行于直线 AB"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("求 a b 的长度"),
            "求 AB 的长度"
        )
    }

    func testSpokenFunctionsAndCoordinatesNormalization() {
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("求 f x 的导数"),
            "求 f(x) 的导数"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("求 f括号x 的倒数"),
            "求 f(x) 的导数"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("已知 f 一撇 x 等于 2x"),
            "已知 f'(x) 等于 2x"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("把点 p 移到 3 4"),
            "把点 P 移到 (3, 4)"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("把点 p 移到 3, 4"),
            "把点 P 移到 (3, 4)"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("点 p 的坐标是负二逗号五"),
            "点 P 的坐标是 (-2, 5)"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("Sin x 加上 x 的平方"),
            "sin x 加上 x 的平方"
        )
    }

    func testContextHintsCorrectCaseAndAccentedHomophones() {
        let hints = ["P", "Q", "ABC", "l", "导数"]
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("把点批移到 3 4", contextHints: hints),
            "把点 P 移到 (3, 4)"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("把 q 向右平移", contextHints: hints),
            "把 Q 向右平移"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("求该函数的倒数", contextHints: hints),
            "求该函数的导数"
        )
        // 实测带口音音译纠错：艾弗艾克斯 / 艾克斯 / A比C / 点皮道线段 A比
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process(
                "三角形 A比C中已知艾弗艾克斯等于2倍艾克斯加3，求点皮道线段 A比的距离。",
                contextHints: hints
            ),
            "三角形 ABC中已知f(x)等于2倍x加3，求点 P 到线段 AB的距离。"
        )
    }

    func testNormalEnglishAndNonCoordinateSpeechAreNotOverCorrected() {
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("I have a book in my bag."),
            "I have a book in my bag."
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("This is an apple on the desk"),
            "This is an apple on the desk"
        )
        // 量词保护：不能把“3 个”或“三四个”误改写为坐标
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("请把三四个苹果放到桌子上"),
            "请把三四个苹果放到桌子上"
        )
        XCTAssertEqual(
            MathASRPhrasePostProcessor.process("把点 P 移到 3 个单位外"),
            "把点 P 移到 3 个单位外"
        )
    }

    // MARK: - 2. Token 词级时间戳归并单元测试

    func testWordLevelTimestampMergingForMixedChineseAndEnglishBPE() {
        let raw: [(raw: String, start: Double, explicitDuration: Double?)] = [
            ("<|zh|>", 0.0, nil),
            ("<|NEUTRAL|>", 0.0, nil),
            ("▁三", 0.10, nil),
            ("角", 0.25, nil),
            ("形", 0.40, nil),
            ("▁tri", 0.60, nil),
            ("angle", 0.72, nil),
            ("▁A", 1.00, nil),
            ("▁B", 1.20, nil)
        ]
        let tokens = SherpaSenseVoiceEngine.buildWordLevelTimestamps(
            from: raw,
            segmentDuration: 1.50,
            timeOffsetSeconds: 10.0
        )
        XCTAssertEqual(tokens.map(\.text), ["三", "角", "形", "triangle", "A", "B"])
        XCTAssertEqual(tokens[0].startSeconds, 10.10, accuracy: 0.001)
        XCTAssertEqual(tokens[3].startSeconds, 10.60, accuracy: 0.001)
        XCTAssertGreaterThan(tokens[3].durationSeconds, 0.15)
        for i in 1..<tokens.count {
            XCTAssertGreaterThanOrEqual(tokens[i].startSeconds, tokens[i - 1].startSeconds)
            XCTAssertGreaterThan(tokens[i].durationSeconds, 0)
        }
    }

    // MARK: - 3. LocalStreamingASRSession 单元测试（Mock 引擎覆盖 Pre-Roll / partial / final / reset）

    private actor MockASREngine: LocalASREngineProtocol {
        struct Call: Sendable {
            let sampleCount: Int
            let firstNonZeroSample: Float?
            let maxAbsInPreRollPrefix: Float
            let language: LocalASRLanguageMode
            let contextHints: [String]
        }

        private(set) var calls: [Call] = []
        var scriptedResponses: [String] = []
        var returnEmpty: Bool = false

        var isAvailable: Bool { true }
        func prepare() async throws {}
        func unload() async {}

        func setScriptedResponses(_ responses: [String]) {
            scriptedResponses = responses
        }

        func setReturnEmpty(_ flag: Bool) {
            returnEmpty = flag
        }

        func transcribePCM16k(
            _ samples: [Float],
            language: LocalASRLanguageMode,
            contextHints: [String]
        ) async throws -> LocalASRResult {
            let prefixLen = min(samples.count, 4800)
            let maxPre = samples.prefix(prefixLen).map { abs($0) }.max() ?? 0
            let firstNonZero = samples.first { abs($0) > 1e-6 }
            let idx = calls.count
            calls.append(
                Call(
                    sampleCount: samples.count,
                    firstNonZeroSample: firstNonZero,
                    maxAbsInPreRollPrefix: maxPre,
                    language: language,
                    contextHints: contextHints
                )
            )

            let text: String
            if returnEmpty {
                text = ""
            } else if idx < scriptedResponses.count {
                text = scriptedResponses[idx]
            } else {
                text = "已识别 \(samples.count) 采样"
            }

            return LocalASRResult(
                text: text,
                rawText: text,
                detectedLanguage: "zh",
                tokens: text.isEmpty ? [] : [
                    LocalASRTokenTimestamp(
                        text: text,
                        startSeconds: 0,
                        durationSeconds: Double(samples.count) / 16_000.0
                    )
                ],
                durationSeconds: Double(samples.count) / 16_000.0
            )
        }

        func transcribeAudioFile(
            at url: URL,
            language: LocalASRLanguageMode,
            contextHints: [String],
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> LocalASRFileResult {
            progress(1.0)
            return LocalASRFileResult(text: "", detectedLanguage: "zh", tokens: [], audioDurationSeconds: 0)
        }
    }

    func testStreamingSessionPreRollPartialAndSilenceFinalWithMockEngine() async {
        let mock = MockASREngine()
        await mock.setScriptedResponses(["三角形", "三角形 A", "三角形 ABC"])

        // vadModelURL 传 nil 走确定性能量门限分帧，精准测试 Pre-Roll、周期 partial 与静音断句
        let session = LocalStreamingASRSession(
            engine: mock,
            vadModelURL: nil,
            preRollMilliseconds: 300,
            partialIntervalMilliseconds: 550,
            endpointSilenceMilliseconds: 650,
            maxUtteranceSeconds: 15.0
        )

        var allEvents: [LocalStreamingASREvent] = []

        // 1) 400ms 低于语音门限的微弱前导信号（振幅 0.005 < 0.015），用于验证 300ms Pre-Roll 被完整保留
        let preRollAudio = [Float](repeating: 0.005, count: 6_400)
        let preEvents = await session.appendPCM16k(preRollAudio, language: .zh, contextHints: ["ABC"])
        XCTAssertTrue(preEvents.isEmpty, "低于语音门限的前导信号不应误触发开口")

        // 2) 1.3s 活跃语音（振幅 0.25 正弦波），分 100ms 块喂入，预期触发 speechStarted + 至少 2 次 partial
        let activeSpeech = makeSineWave(frequency: 440, amplitude: 0.25, durationSeconds: 1.3)
        for chunk in stride(from: 0, to: activeSpeech.count, by: 1_600) {
            let end = min(activeSpeech.count, chunk + 1_600)
            let ev = await session.appendPCM16k(Array(activeSpeech[chunk..<end]), language: .zh, contextHints: ["ABC"])
            allEvents.append(contentsOf: ev)
        }

        let isActiveBeforeSilence = await session.isSpeechActive
        XCTAssertTrue(isActiveBeforeSilence)

        // 3) 0.8s 静音尾段（> 650ms），预期自动断句发出 .final
        let trailingSilence = [Float](repeating: 0, count: 12_800)
        for chunk in stride(from: 0, to: trailingSilence.count, by: 1_600) {
            let end = min(trailingSilence.count, chunk + 1_600)
            let ev = await session.appendPCM16k(Array(trailingSilence[chunk..<end]), language: .zh, contextHints: ["ABC"])
            allEvents.append(contentsOf: ev)
        }

        let isActiveAfterSilence = await session.isSpeechActive
        XCTAssertFalse(isActiveAfterSilence)

        XCTAssertEqual(allEvents.first, .speechStarted)
        let partials = allEvents.compactMap { event -> String? in
            if case .partial(let text) = event { return text }
            return nil
        }
        XCTAssertGreaterThanOrEqual(partials.count, 2, "1.3s 语音按 550ms 周期应至少触发 2 次增量 partial")
        XCTAssertEqual(partials.first, "三角形")

        guard case .final(let finalResult) = allEvents.last else {
            return XCTFail("末尾应触发 .final 事件，实际事件序列：\(allEvents)")
        }
        XCTAssertEqual(finalResult.text, "三角形 ABC")

        // 验证 Pre-Roll 特征值 0.005 确实被带入首帧之前，未丢句首
        let recordedCalls = await mock.calls
        XCTAssertGreaterThanOrEqual(recordedCalls.count, 3)
        if let firstCall = recordedCalls.first {
            XCTAssertEqual(firstCall.firstNonZeroSample ?? 0, 0.005, accuracy: 0.0005, "Pre-Roll 首样本应保留在句首")
            XCTAssertEqual(firstCall.contextHints, ["ABC"])
        }
    }

    func testStreamingSessionFinishCurrentUtteranceResetAndEmptySpeech() async {
        let mock = MockASREngine()
        await mock.setScriptedResponses(["把点 P 移到 (3, 4)"])

        let session = LocalStreamingASRSession(
            engine: mock,
            vadModelURL: nil,
            preRollMilliseconds: 200,
            partialIntervalMilliseconds: 900,
            endpointSilenceMilliseconds: 800,
            maxUtteranceSeconds: 15.0
        )

        // 1) 未满 partialInterval 且无尾静音时手动 finishCurrentUtterance 立即收口
        let shortSpeech = makeSineWave(frequency: 330, amplitude: 0.2, durationSeconds: 0.35)
        let startEvents = await session.appendPCM16k(shortSpeech)
        XCTAssertEqual(startEvents, [.speechStarted])
        let manualFinal = await session.finishCurrentUtterance()
        guard case .final(let res) = manualFinal else {
            return XCTFail("手动收口应返回 .final，实际为 \(String(describing: manualFinal))")
        }
        XCTAssertEqual(res.text, "把点 P 移到 (3, 4)")
        let activeAfterFinish = await session.isSpeechActive
        XCTAssertFalse(activeAfterFinish)

        // 2) reset 中断进行中的发言
        _ = await session.appendPCM16k(shortSpeech)
        let activeBeforeReset = await session.isSpeechActive
        XCTAssertTrue(activeBeforeReset)
        await session.reset()
        let activeAfterReset = await session.isSpeechActive
        XCTAssertFalse(activeAfterReset)
        let finishAfterReset = await session.finishCurrentUtterance()
        XCTAssertNil(finishAfterReset)

        // 3) 仅噪声（引擎返回空文本）应发出 .speechEndedEmpty
        await mock.setReturnEmpty(true)
        _ = await session.appendPCM16k(shortSpeech)
        let emptyEvent = await session.finishCurrentUtterance()
        XCTAssertEqual(emptyEvent, .speechEndedEmpty)
    }

    // MARK: - 4. SherpaSenseVoiceEngine 缺失模型与错误边界测试

    func testEngineReportsUnavailableAndThrowsWhenModelFilesMissing() async {
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ibk-asr-missing-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let engine = SherpaSenseVoiceEngine(overrideModelDirectory: emptyDir)
        let available = await engine.isAvailable
        XCTAssertFalse(available)

        do {
            try await engine.prepare()
            XCTFail("缺少模型文件时 prepare() 必须抛 modelNotInstalled")
        } catch let err as LocalVoiceError {
            XCTAssertEqual(err, .modelNotInstalled(.senseVoiceSmallInt8))
        } catch {
            XCTFail("预期 LocalVoiceError.modelNotInstalled，实际：\(error)")
        }

        do {
            _ = try await engine.transcribePCM16k([Float](repeating: 0.1, count: 1600))
            XCTFail("缺少模型文件时 transcribePCM16k 必须抛 modelNotInstalled")
        } catch let err as LocalVoiceError {
            XCTAssertEqual(err, .modelNotInstalled(.senseVoiceSmallInt8))
        } catch {
            XCTFail("预期 LocalVoiceError.modelNotInstalled，实际：\(error)")
        }

        let missingAudio = emptyDir.appendingPathComponent("not-found.m4a")
        do {
            _ = try await engine.transcribeAudioFile(at: missingAudio)
            XCTFail("缺少音频文件时 transcribeAudioFile 必须抛 audioDecodeFailed")
        } catch let err as LocalVoiceError {
            if case .audioDecodeFailed = err {
                // OK
            } else {
                XCTFail("预期 audioDecodeFailed，实际：\(err)")
            }
        } catch {
            XCTFail("预期 LocalVoiceError.audioDecodeFailed，实际：\(error)")
        }
    }

    // MARK: - 5. 真实 SenseVoice-Small int8 (2024-07-17) 端到端识别与 Silero VAD 实测

    func testRealSenseVoicePCM16kAndMemoryLifecycle() async throws {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw XCTSkip("当前平台不包含 SherpaOnnxC 运行时。")
        }
        let modelDir = try requireRealSenseVoiceModelDirectory()
        let wavURL = try ensureRealTestWAVFile()

        let engine = SherpaSenseVoiceEngine(
            overrideModelDirectory: modelDir,
            idleUnloadSeconds: 60.0
        )
        let available = await engine.isAvailable
        XCTAssertTrue(available)

        let decoded = try SherpaSenseVoiceEngine.decodeAudioFileToPCM16k(at: wavURL)
        XCTAssertGreaterThan(decoded.samples.count, 16_000, "测试音频应超过 1 秒")

        // 先预热以测纯解码耗时与 RTF
        try await engine.prepare()
        let loadedAfterPrepare = await engine.isModelLoaded
        XCTAssertTrue(loadedAfterPrepare)

        let t0 = CFAbsoluteTimeGetCurrent()
        let result = try await engine.transcribePCM16k(
            decoded.samples,
            language: .auto,
            contextHints: ["ABC", "P", "f(x)", "导数"]
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let rtf = elapsed / max(0.01, decoded.durationSeconds)

        print("""
        [SenseVoice E2E PCM16k]
          audioDuration = \(String(format: "%.2fs", decoded.durationSeconds))
          elapsed       = \(String(format: "%.3fs", elapsed)) (RTF = \(String(format: "%.3f", rtf)))
          detectedLang  = \(result.detectedLanguage ?? "nil")
          rawText       = \(result.rawText)
          finalText     = \(result.text)
          tokenCount    = \(result.tokens.count)
        """)

        XCTAssertFalse(result.text.isEmpty, "真实 SenseVoice 识别结果不应为空")
        XCTAssertNotNil(result.detectedLanguage, "SenseVoice 应返回检测语种（如 zh）")
        XCTAssertLessThan(rtf, 1.0, "端侧 SenseVoice 推理必须快于实时（RTF < 1.0）")

        // 断言命中关键中文数学词汇、字母与数字
        let upper = result.text.uppercased()
        XCTAssertTrue(result.text.contains("三角形"), "应识别出“三角形”，实际：\(result.text)")
        XCTAssertTrue(upper.contains("A") && upper.contains("B") && upper.contains("C"), "应识别出字母 ABC，实际：\(result.text)")
        XCTAssertTrue(result.text.contains("3") || result.text.contains("三"), "应识别出数字 3，实际：\(result.text)")
        XCTAssertTrue(result.text.contains("4") || result.text.contains("四"), "应识别出数字 4，实际：\(result.text)")
        XCTAssertTrue(result.text.contains("导数") || result.text.contains("倒数"), "应识别出“导数”，实际：\(result.text)")

        // 验证内存警告卸载 + 再次自动懒加载
        await engine.handleMemoryWarning()
        let loadedAfterWarning = await engine.isModelLoaded
        XCTAssertFalse(loadedAfterWarning, "handleMemoryWarning() 后应立即卸载 ONNX 句柄")

        let secondResult = try await engine.transcribePCM16k(
            decoded.samples,
            language: .zh,
            contextHints: ["ABC", "P", "f(x)", "导数"]
        )
        XCTAssertFalse(secondResult.text.isEmpty, "内存回收后应自动重新加载并正常识别")
        let loadedAfterReload = await engine.isModelLoaded
        XCTAssertTrue(loadedAfterReload)

        await engine.unload()
        let loadedAfterUnload = await engine.isModelLoaded
        XCTAssertFalse(loadedAfterUnload)
    }

    func testRealSenseVoiceTranscribeAudioFileWAVAndM4AWithWordTimestamps() async throws {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw XCTSkip("当前平台不包含 SherpaOnnxC 运行时。")
        }
        let modelDir = try requireRealSenseVoiceModelDirectory()
        let wavURL = try ensureRealTestWAVFile()
        let m4aURL = try ensureRealTestM4AFile(from: wavURL)

        let engine = SherpaSenseVoiceEngine(
            overrideModelDirectory: modelDir,
            overrideVADModelURL: LocalVoiceBundledResources.sileroVADModelURL()
        )
        defer { Task { await engine.unload() } }

        for fileURL in [wavURL, m4aURL] {
            let progressBox = LockedProgressBox()
            let t0 = CFAbsoluteTimeGetCurrent()
            let fileResult = try await engine.transcribeAudioFile(
                at: fileURL,
                language: .auto,
                contextHints: ["ABC", "P", "f(x)", "导数"]
            ) { fraction in
                progressBox.record(fraction)
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - t0
            let rtf = elapsed / max(0.01, fileResult.audioDurationSeconds)

            print("""
            [SenseVoice E2E AudioFile: \(fileURL.lastPathComponent)]
              audioDuration = \(String(format: "%.2fs", fileResult.audioDurationSeconds))
              elapsed       = \(String(format: "%.3fs", elapsed)) (RTF = \(String(format: "%.3f", rtf)))
              text          = \(fileResult.text)
              tokenCount    = \(fileResult.tokens.count)
              sampleTokens  = \(fileResult.tokens.prefix(8).map { "\($0.text)@\(String(format: "%.2f", $0.startSeconds))s" }.joined(separator: ", "))
            """)

            XCTAssertFalse(fileResult.text.isEmpty)
            XCTAssertTrue(fileResult.text.contains("三角形"), "文件转写应命中“三角形”：\(fileResult.text)")
            XCTAssertGreaterThan(fileResult.tokens.count, 4, "应产出多个有效词级时间戳")
            XCTAssertEqual(progressBox.values.last ?? 0, 1.0, accuracy: 0.001)

            // 验证词级时间戳单调递增且落在音频总时长范围内
            for i in fileResult.tokens.indices {
                XCTAssertGreaterThan(fileResult.tokens[i].durationSeconds, 0)
                XCTAssertLessThanOrEqual(fileResult.tokens[i].startSeconds, fileResult.audioDurationSeconds + 0.5)
                if i > 0 {
                    XCTAssertGreaterThanOrEqual(
                        fileResult.tokens[i].startSeconds,
                        fileResult.tokens[i - 1].startSeconds,
                        "词级时间戳应单调非降序"
                    )
                }
            }
        }
    }

    func testRealSenseVoiceStreamingSessionEndToEndWithSileroVAD() async throws {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw XCTSkip("当前平台不包含 SherpaOnnxC 运行时。")
        }
        let modelDir = try requireRealSenseVoiceModelDirectory()
        let wavURL = try ensureRealTestWAVFile()
        let vadURL = try XCTUnwrap(LocalVoiceBundledResources.sileroVADModelURL(), "应内置 silero_vad.int8.onnx")

        let engine = SherpaSenseVoiceEngine(
            overrideModelDirectory: modelDir,
            overrideVADModelURL: vadURL
        )
        try await engine.prepare()
        defer { Task { await engine.unload() } }

        let session = LocalStreamingASRSession(
            engine: engine,
            vadModelURL: vadURL,
            preRollMilliseconds: 300,
            partialIntervalMilliseconds: 550,
            endpointSilenceMilliseconds: 650,
            maxUtteranceSeconds: 15.0
        )
        let usingSilero = await session.isUsingSileroVAD
        XCTAssertTrue(usingSilero, "应使用内置 Silero VAD v5 int8")

        let decoded = try SherpaSenseVoiceEngine.decodeAudioFileToPCM16k(at: wavURL)
        // 构造真实流式输入：0.4s 静音 + 真实语音 + 1.2s 尾静音（模拟真实麦克风 100ms 推流）
        var streamSamples: [Float] = [Float](repeating: 0, count: 6_400)
        streamSamples.append(contentsOf: decoded.samples)
        streamSamples.append(contentsOf: [Float](repeating: 0, count: 19_200))

        var events: [LocalStreamingASREvent] = []
        let chunkSize = 1_600 // 100ms @ 16kHz
        for offset in stride(from: 0, to: streamSamples.count, by: chunkSize) {
            let end = min(streamSamples.count, offset + chunkSize)
            let chunk = Array(streamSamples[offset..<end])
            let emitted = await session.appendPCM16k(
                chunk,
                language: .auto,
                contextHints: ["ABC", "P", "f(x)", "导数"]
            )
            events.append(contentsOf: emitted)
        }
        if let tail = await session.finishCurrentUtterance(
            language: .auto,
            contextHints: ["ABC", "P", "f(x)", "导数"]
        ) {
            events.append(tail)
        }

        let speechStartedCount = events.filter { $0 == .speechStarted }.count
        let partials = events.compactMap { event -> String? in
            if case .partial(let t) = event { return t }
            return nil
        }
        let finals = events.compactMap { event -> LocalASRResult? in
            if case .final(let r) = event { return r }
            return nil
        }
        let mergedFinalText = finals.map(\.text).joined()

        print("""
        [SenseVoice E2E Streaming + Silero VAD]
          speechStarted = \(speechStartedCount)
          partials(\(partials.count)) = \(partials)
          finals(\(finals.count))   = \(finals.map(\.text))
        """)

        XCTAssertGreaterThanOrEqual(speechStartedCount, 1, "应检测到语音开始 .speechStarted")
        XCTAssertGreaterThanOrEqual(partials.count, 1, "流式过程中应至少产生 1 次增量 .partial")
        XCTAssertGreaterThanOrEqual(finals.count, 1, "句末静音后应产生 .final")
        XCTAssertTrue(mergedFinalText.contains("三角形"), "流式终识文本应包含“三角形”：\(mergedFinalText)")
    }

    func testRealSenseVoiceClosedLoopOnNeuTTSSampleIfPresent() async throws {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw XCTSkip("当前平台不包含 SherpaOnnxC 运行时。")
        }
        let modelDir = try requireRealSenseVoiceModelDirectory()
        let neuTTSWav = URL(fileURLWithPath: "/tmp/neutts-verify-sample.wav")
        guard FileManager.default.fileExists(atPath: neuTTSWav.path) else {
            throw XCTSkip("未找到 /tmp/neutts-verify-sample.wav，跳过 NeuTTS→SenseVoice 闭环识别。")
        }

        let engine = SherpaSenseVoiceEngine(
            overrideModelDirectory: modelDir,
            overrideVADModelURL: LocalVoiceBundledResources.sileroVADModelURL()
        )
        defer { Task { await engine.unload() } }

        let t0 = CFAbsoluteTimeGetCurrent()
        let fileResult = try await engine.transcribeAudioFile(
            at: neuTTSWav,
            language: .auto,
            contextHints: ["ABC", "P", "f(x)", "∠ABC"]
        )
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let rtf = elapsed / max(0.01, fileResult.audioDurationSeconds)

        print("""
        [SenseVoice Closed-Loop on NeuTTS Mini 1 WAV]
          audioDuration = \(String(format: "%.2fs", fileResult.audioDurationSeconds))
          elapsed       = \(String(format: "%.3fs", elapsed)) (RTF = \(String(format: "%.3f", rtf)))
          detectedLang  = \(fileResult.detectedLanguage ?? "nil")
          text          = \(fileResult.text)
          tokenCount    = \(fileResult.tokens.count)
        """)

        XCTAssertFalse(fileResult.text.isEmpty, "NeuTTS 合成音频应被 SenseVoice 成功识别")
        XCTAssertLessThan(rtf, 1.0)
        XCTAssertGreaterThan(fileResult.tokens.count, 3)
    }

    // MARK: - 测试辅助工具

    private final class LockedProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Double] = []

        var values: [Double] {
            lock.withLock { recorded }
        }

        func record(_ v: Double) {
            lock.withLock { recorded.append(v) }
        }
    }

    private func makeSineWave(frequency: Double, amplitude: Float, durationSeconds: Double) -> [Float] {
        let count = Int(durationSeconds * 16_000.0)
        var samples = [Float](repeating: 0, count: count)
        let twoPiF = 2.0 * Double.pi * frequency / 16_000.0
        for i in 0..<count {
            samples[i] = amplitude * Float(sin(twoPiF * Double(i)))
        }
        return samples
    }

    private func requireRealSenseVoiceModelDirectory() throws -> URL {
        let candidates: [URL] = [
            ProcessInfo.processInfo.environment["SENSEVOICE_TEST_MODEL_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) },
            URL(fileURLWithPath: "/tmp/sensevoice-test-models", isDirectory: true)
        ].compactMap { $0 }

        let fm = FileManager.default
        for dir in candidates {
            let model = dir.appendingPathComponent("model.int8.onnx")
            let tokens = dir.appendingPathComponent("tokens.txt")
            if fm.fileExists(atPath: model.path), fm.fileExists(atPath: tokens.path) {
                return dir
            }
        }
        throw XCTSkip("未找到 SenseVoice 测试权重目录（/tmp/sensevoice-test-models 或 SENSEVOICE_TEST_MODEL_DIR），跳过真实推理测试。")
    }

    private func ensureRealTestWAVFile() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/asr-test-zh.wav")
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = [
            "-v", "Tingting",
            "-r", "165",
            "-o", url.path,
            "--data-format=LEI16@16000",
            "请画一个三角形 A B C，把点 P 移到 3 逗号 4，然后求 f 括号 x 的导数。"
        ]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #endif
        throw XCTSkip("未找到 /tmp/asr-test-zh.wav 且无法自动合成测试音频。")
    }

    private func ensureRealTestM4AFile(from wavURL: URL) throws -> URL {
        let m4aURL = URL(fileURLWithPath: "/tmp/asr-test-zh.m4a")
        if FileManager.default.fileExists(atPath: m4aURL.path) {
            return m4aURL
        }
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = ["-f", "m4af", "-d", "aac", wavURL.path, m4aURL.path]
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus == 0 && FileManager.default.fileExists(atPath: m4aURL.path) {
            return m4aURL
        }
        #endif
        throw XCTSkip("无法生成 /tmp/asr-test-zh.m4a。")
    }
}
