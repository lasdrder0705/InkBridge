import Foundation
import InkBridgeKit
import XCTest
@testable import OwlLuna

@MainActor
final class LocalVoiceAppIntegrationTests: XCTestCase {

    // MARK: - 无权重可控 Mock 引擎

    private final class MockLocalTTSEngine: LocalNeuralTTSEngineProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _available: Bool
        private var _pcm16: Data
        private var _wordMarks: [LocalTTSWordMark]
        private var _sampleRate: Int
        private var _errorToThrow: Error?
        private var _recordedCalls: [(text: String, voiceID: String?, language: String)] = []
        private var _cancelCount: Int = 0

        init(
            available: Bool = true,
            pcm16: Data = Data(repeating: 0x12, count: 24_000 * 2),
            wordMarks: [LocalTTSWordMark] = [],
            sampleRate: Int = 24_000,
            errorToThrow: Error? = nil
        ) {
            self._available = available
            self._pcm16 = pcm16
            self._wordMarks = wordMarks
            self._sampleRate = sampleRate
            self._errorToThrow = errorToThrow
        }

        var recordedCalls: [(text: String, voiceID: String?, language: String)] {
            lock.withLock { _recordedCalls }
        }

        var cancelCount: Int {
            lock.withLock { _cancelCount }
        }

        var isAvailable: Bool {
            get async { lock.withLock { _available } }
        }

        func prepare() async throws {}
        func unload() async {}

        func synthesizeStream(
            text: String,
            voiceID: String?,
            language: String,
            speechRate: Double,
            onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
            onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
        ) async throws {
            let snapshot = lock.withLock { () -> (Data, [LocalTTSWordMark], Int, Error?) in
                _recordedCalls.append((text, voiceID, language))
                return (_pcm16, _wordMarks, _sampleRate, _errorToThrow)
            }
            if let err = snapshot.3 { throw err }
            for mark in snapshot.1 {
                onWordMark?(mark)
            }
            if !snapshot.0.isEmpty {
                onPCM24kChunk(LocalTTSAudioChunk(pcm16Data: snapshot.0, sampleRate: snapshot.2, chunkIndex: 0))
            }
        }

        func synthesizeCompletePCM24k(
            text: String,
            voiceID: String?,
            language: String,
            speechRate: Double
        ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int) {
            let snapshot = lock.withLock { () -> (Data, [LocalTTSWordMark], Int, Error?) in
                _recordedCalls.append((text, voiceID, language))
                return (_pcm16, _wordMarks, _sampleRate, _errorToThrow)
            }
            if let err = snapshot.3 { throw err }
            return (snapshot.0, snapshot.1, snapshot.2)
        }

        func cancelCurrentSynthesis() {
            lock.withLock { _cancelCount += 1 }
        }
    }

    private final class MockLocalASREngine: LocalASREngineProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _available: Bool
        private var _fileResult: LocalASRFileResult
        private var _errorToThrow: Error?
        private var _requestedLanguages: [LocalASRLanguageMode] = []
        private var _fileCallCount: Int = 0

        init(
            available: Bool = true,
            fileResult: LocalASRFileResult = LocalASRFileResult(
                text: "三角形 ABC 中求 f(x) 的导数。",
                detectedLanguage: "zh",
                tokens: [
                    LocalASRTokenTimestamp(text: "三角形", startSeconds: 0.10, durationSeconds: 0.45),
                    LocalASRTokenTimestamp(text: "ABC", startSeconds: 0.60, durationSeconds: 0.35),
                    LocalASRTokenTimestamp(text: "中求", startSeconds: 1.00, durationSeconds: 0.30),
                    LocalASRTokenTimestamp(text: "f(x)", startSeconds: 1.35, durationSeconds: 0.40),
                    LocalASRTokenTimestamp(text: "的导数。", startSeconds: 1.80, durationSeconds: 0.50)
                ],
                audioDurationSeconds: 2.5
            ),
            errorToThrow: Error? = nil
        ) {
            self._available = available
            self._fileResult = fileResult
            self._errorToThrow = errorToThrow
        }

        var fileCallCount: Int { lock.withLock { _fileCallCount } }
        var requestedLanguages: [LocalASRLanguageMode] { lock.withLock { _requestedLanguages } }

        var isAvailable: Bool {
            get async { lock.withLock { _available } }
        }

        func prepare() async throws {}
        func unload() async {}

        func transcribePCM16k(
            _ samples: [Float],
            language: LocalASRLanguageMode,
            contextHints: [String]
        ) async throws -> LocalASRResult {
            LocalASRResult(text: "测试", detectedLanguage: "zh", durationSeconds: Double(samples.count) / 16_000.0)
        }

        func transcribeAudioFile(
            at url: URL,
            language: LocalASRLanguageMode,
            contextHints: [String],
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> LocalASRFileResult {
            let snapshot = lock.withLock { () -> (LocalASRFileResult, Error?) in
                _fileCallCount += 1
                _requestedLanguages.append(language)
                return (_fileResult, _errorToThrow)
            }
            progress(0.5)
            if let err = snapshot.1 { throw err }
            progress(1.0)
            return snapshot.0
        }
    }

    private final class SpyFallbackTranscriber: SpeechTranscribing, @unchecked Sendable {
        private let lock = NSLock()
        private var _callCount = 0
        private let result: Transcript

        init(result: Transcript = Transcript(
            locale: "zh-CN",
            words: [Transcript.Word(text: "系统回退转写", start: 0.0, duration: 0.8)]
        )) {
            self.result = result
        }

        var callCount: Int { lock.withLock { _callCount } }

        func transcribe(_ url: URL, locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
            lock.withLock { _callCount += 1 }
            progress(1.0)
            return result
        }
    }

    // MARK: - 1. LocalOnDeviceTranscriber 词级时间戳映射与语种解析

    func testLocalOnDeviceTranscriberMapsWordLevelTimestampsAndProgress() async throws {
        let mockASR = MockLocalASREngine()
        let transcriber = LocalOnDeviceTranscriber(
            engine: mockASR,
            contextHints: ["ABC", "f(x)"],
            languageModeProvider: { .auto }
        )

        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
            var snapshot: [Double] { lock.withLock { values } }
        }
        let progressBox = ProgressBox()
        let dummyURL = URL(fileURLWithPath: "/tmp/dummy-recording.m4a")

        let transcript = try await transcriber.transcribe(dummyURL, locale: Locale(identifier: "zh-CN")) { p in
            progressBox.append(p)
        }

        XCTAssertEqual(transcript.locale, "zh-CN")
        XCTAssertNil(transcript.untimed)
        XCTAssertEqual(transcript.words.count, 5)
        XCTAssertEqual(transcript.words[0].text, "三角形")
        XCTAssertEqual(transcript.words[0].start, 0.10, accuracy: 1e-4)
        XCTAssertEqual(transcript.words[1].text, "ABC")
        XCTAssertEqual(transcript.words[3].text, "f(x)")
        XCTAssertEqual(mockASR.requestedLanguages, [.auto])
        XCTAssertEqual(progressBox.snapshot, [0.5, 1.0])
    }

    func testLocalOnDeviceTranscriberSpreadsUntimedTextAndThrowsWhenEmpty() async throws {
        let untimedResult = LocalASRFileResult(
            text: "连接 AB 线段",
            detectedLanguage: "en",
            tokens: [],
            audioDurationSeconds: 6.0
        )
        let untimed = LocalOnDeviceTranscriber.makeTranscript(from: untimedResult, fallbackLocale: Locale(identifier: "zh-CN"))
        let unwrapped = try XCTUnwrap(untimed)
        XCTAssertEqual(unwrapped.locale, "en-US")
        XCTAssertEqual(unwrapped.untimed, true)
        XCTAssertEqual(unwrapped.words.map(\.text), ["连接", "AB", "线段"])
        XCTAssertEqual(unwrapped.words.map(\.start), [0.0, 2.0, 4.0])

        let emptyASR = MockLocalASREngine(
            available: true,
            fileResult: LocalASRFileResult(text: "   ", detectedLanguage: nil, tokens: [], audioDurationSeconds: 2.0)
        )
        let emptyTranscriber = LocalOnDeviceTranscriber(engine: emptyASR, languageModeProvider: { .auto })
        do {
            _ = try await emptyTranscriber.transcribe(URL(fileURLWithPath: "/tmp/empty.m4a"), locale: Locale(identifier: "zh-CN")) { _ in }
            XCTFail("空识别文本应抛出 TranscriptionError.nothingHeard")
        } catch let error as TranscriptionError {
            if case .nothingHeard = error {
                // expected
            } else {
                XCTFail("期望 .nothingHeard，实际收到：\(error)")
            }
        }
    }

    func testLocalOnDeviceTranscriberLanguageModeResolution() {
        XCTAssertEqual(
            LocalOnDeviceTranscriber.resolveLanguageMode(preferredMode: .auto, requestedLocale: Locale(identifier: "zh-CN")),
            .auto
        )
        XCTAssertEqual(
            LocalOnDeviceTranscriber.resolveLanguageMode(preferredMode: .auto, requestedLocale: Locale(identifier: "en-US")),
            .auto
        )
        XCTAssertEqual(
            LocalOnDeviceTranscriber.resolveLanguageMode(preferredMode: .auto, requestedLocale: Locale(identifier: "zh-HK")),
            .yue
        )
        XCTAssertEqual(
            LocalOnDeviceTranscriber.resolveLanguageMode(preferredMode: .auto, requestedLocale: Locale(identifier: "ja-JP")),
            .ja
        )
        XCTAssertEqual(
            LocalOnDeviceTranscriber.resolveLanguageMode(preferredMode: .zh, requestedLocale: Locale(identifier: "en-US")),
            .zh
        )
    }

    // MARK: - 2. PreferredLocalTranscriber 优先路由与降级策略

    func testPreferredLocalTranscriberPrefersSenseVoiceWhenReady() async throws {
        let mockASR = MockLocalASREngine(available: true)
        let spyFallback = SpyFallbackTranscriber()
        let router = PreferredLocalTranscriber(
            localEngine: mockASR,
            fallbackTranscriber: spyFallback,
            settingsProvider: {
                LocalVoiceSettingsBinding(
                    preferLocalSenseVoiceASR: true,
                    fallbackToSystemVoiceWhenModelMissing: true
                )
            }
        )

        let transcript = try await router.transcribe(URL(fileURLWithPath: "/tmp/test.m4a"), locale: Locale(identifier: "zh-CN")) { _ in }
        XCTAssertEqual(mockASR.fileCallCount, 1)
        XCTAssertEqual(spyFallback.callCount, 0)
        XCTAssertEqual(transcript.words.first?.text, "三角形")
    }

    func testPreferredLocalTranscriberFallsBackOrThrowsBasedOnSettingWhenModelMissing() async throws {
        let unavailableASR = MockLocalASREngine(available: false)
        let spyFallback = SpyFallbackTranscriber()

        let fallbackRouter = PreferredLocalTranscriber(
            localEngine: unavailableASR,
            fallbackTranscriber: spyFallback,
            settingsProvider: {
                LocalVoiceSettingsBinding(
                    preferLocalSenseVoiceASR: true,
                    fallbackToSystemVoiceWhenModelMissing: true
                )
            }
        )
        let fallbackTranscript = try await fallbackRouter.transcribe(URL(fileURLWithPath: "/tmp/test.m4a"), locale: Locale(identifier: "zh-CN")) { _ in }
        XCTAssertEqual(unavailableASR.fileCallCount, 0)
        XCTAssertEqual(spyFallback.callCount, 1)
        XCTAssertEqual(fallbackTranscript.words.first?.text, "系统回退转写")

        let strictRouter = PreferredLocalTranscriber(
            localEngine: unavailableASR,
            fallbackTranscriber: spyFallback,
            settingsProvider: {
                LocalVoiceSettingsBinding(
                    preferLocalSenseVoiceASR: true,
                    fallbackToSystemVoiceWhenModelMissing: false
                )
            }
        )
        do {
            _ = try await strictRouter.transcribe(URL(fileURLWithPath: "/tmp/test.m4a"), locale: Locale(identifier: "zh-CN")) { _ in }
            XCTFail("严格离线且未下载模型时必须抛出 localModelMissing")
        } catch let error as TranscriptionError {
            if case .localModelMissing(let detail) = error {
                XCTAssertTrue(detail.contains("SenseVoice-Small"))
                XCTAssertTrue(detail.contains("离线语音"))
            } else {
                XCTFail("期望 .localModelMissing，实际：\(error)")
            }
        }
        XCTAssertEqual(spyFallback.callCount, 1, "严格离线失败不应触发系统回退")
    }

    // MARK: - 3. LessonAudioPlaybackEngine NeuTTS 集成与词标回映

    func testLessonAudioPlaybackEngineUsesNeuTTSWithOriginalUTF16WordMarks() async {
        let original = "先看△ABC中f(x)=2x。"
        let nsOriginal = original as NSString
        let rangeABC = nsOriginal.range(of: "ABC")
        let rangeFX = nsOriginal.range(of: "f(x)")

        let mockMarks = [
            LocalTTSWordMark(utf16Location: 0, utf16Length: 2, startSeconds: 0.0, endSeconds: 0.25),
            LocalTTSWordMark(utf16Location: rangeABC.location, utf16Length: rangeABC.length, startSeconds: 0.35, endSeconds: 0.72),
            LocalTTSWordMark(utf16Location: rangeFX.location, utf16Length: rangeFX.length, startSeconds: 0.80, endSeconds: 1.25)
        ]
        let mockTTS = MockLocalTTSEngine(
            available: true,
            pcm16: Data(repeating: 0x05, count: 24_000 * 2 * 2), // 2.0s @ 24kHz Int16
            wordMarks: mockMarks,
            sampleRate: 24_000
        )

        let engine = LessonAudioPlaybackEngine()
        engine.allowPaidCloudTTS = false
        engine.localTTSEngine = mockTTS
        engine.localVoiceSettingsProvider = {
            LocalVoiceSettingsBinding(
                preferLocalNeuTTS: true,
                preferredNeuTTSVoiceID: "neutts:jun",
                fallbackToSystemVoiceWhenModelMissing: true
            )
        }
        engine.isLocalNeuTTSModelInstalledProvider = { true }

        let clip = await engine.prepareClip(
            originalText: original,
            spokenText: LessonSpeechNormalizer.normalizeForSpeech(original, target: .neuTTSChinese).spokenText,
            preferredVoiceID: nil,
            sessionID: UUID(),
            epoch: 1
        )

        XCTAssertTrue(clip.usedLocalNeuTTS)
        XCTAssertFalse(clip.usedPaidCloudTTS)
        XCTAssertTrue(clip.wordMarksUseOriginalTextCoordinates)
        XCTAssertEqual(clip.timingQuality, .marked)
        XCTAssertEqual(clip.sampleRate, 24_000, accuracy: 0.1)
        XCTAssertEqual(clip.pcm16Data.count, 24_000 * 2 * 2)
        XCTAssertEqual(clip.wordMarks.count, 3)
        XCTAssertEqual(clip.wordMarks[1].utf16Start, rangeABC.location)
        XCTAssertEqual(clip.wordMarks[1].utf16End, rangeABC.location + rangeABC.length)
        XCTAssertEqual(clip.wordMarks[2].utf16Start, rangeFX.location)
        XCTAssertEqual(clip.wordMarks[2].utf16End, rangeFX.location + rangeFX.length)
        XCTAssertEqual(mockTTS.recordedCalls.first?.voiceID, "neutts:jun")
        XCTAssertEqual(mockTTS.recordedCalls.first?.text, original)
    }

    func testLessonAudioPlaybackEngineHandlesMissingNeuTTSWithStrictAndFallbackModes() async {
        let missingTTS = MockLocalTTSEngine(available: false)

        // 1) 严格模式（关闭缺失回退）：返回带清晰引导的静音片段，绝不悄悄走系统语音
        let strictEngine = LessonAudioPlaybackEngine()
        strictEngine.allowPaidCloudTTS = false
        strictEngine.localTTSEngine = missingTTS
        strictEngine.localVoiceSettingsProvider = {
            LocalVoiceSettingsBinding(
                preferLocalNeuTTS: true,
                preferredNeuTTSVoiceID: "neutts:lin",
                fallbackToSystemVoiceWhenModelMissing: false
            )
        }
        strictEngine.isLocalNeuTTSModelInstalledProvider = { false }

        let strictClip = await strictEngine.prepareClip(
            originalText: "连接 AB。",
            preferredVoiceID: nil,
            sessionID: UUID(),
            epoch: 1
        )
        XCTAssertEqual(strictClip.timingQuality, .silent)
        XCTAssertFalse(strictClip.usedLocalNeuTTS)
        XCTAssertNotNil(strictClip.requiresLocalModelDownloadNotice)
        XCTAssertTrue(strictClip.requiresLocalModelDownloadNotice?.contains("78.5 MB") == true)

        // 2) 允许回退：自动回退系统人声（空 PCM + .phrase）
        let fallbackEngine = LessonAudioPlaybackEngine()
        fallbackEngine.allowPaidCloudTTS = false
        fallbackEngine.localTTSEngine = missingTTS
        fallbackEngine.localVoiceSettingsProvider = {
            LocalVoiceSettingsBinding(
                preferLocalNeuTTS: true,
                preferredNeuTTSVoiceID: "neutts:lin",
                fallbackToSystemVoiceWhenModelMissing: true
            )
        }
        fallbackEngine.isLocalNeuTTSModelInstalledProvider = { false }

        let fallbackClip = await fallbackEngine.prepareClip(
            originalText: "连接 AB。",
            preferredVoiceID: nil,
            sessionID: UUID(),
            epoch: 2
        )
        XCTAssertFalse(fallbackClip.usedLocalNeuTTS)
        XCTAssertTrue(fallbackClip.pcm16Data.isEmpty)
        XCTAssertEqual(fallbackClip.timingQuality, .phrase)
        XCTAssertNil(fallbackClip.requiresLocalModelDownloadNotice)
    }

    func testLessonAudioWordMarkMappingClampsAndPreservesMonotonicity() {
        let text = "三角形ABC"
        let mapped = LessonAudioPlaybackEngine.mapLocalTTSWordMarks(
            [
                LocalTTSWordMark(utf16Location: 0, utf16Length: 3, startSeconds: 0.2, endSeconds: 0.6),
                LocalTTSWordMark(utf16Location: 3, utf16Length: 20, startSeconds: 0.8, endSeconds: 3.5),
                // 倒退时间应被忽略
                LocalTTSWordMark(utf16Location: 4, utf16Length: 1, startSeconds: 0.4, endSeconds: 0.5)
            ],
            originalText: text,
            duration: 1.5
        )
        XCTAssertEqual(mapped.count, 2)
        XCTAssertEqual(mapped[0].utf16Start, 0)
        XCTAssertEqual(mapped[0].utf16End, 3)
        XCTAssertEqual(mapped[1].utf16Start, 3)
        XCTAssertEqual(mapped[1].utf16End, (text as NSString).length)
        XCTAssertEqual(mapped[1].until ?? 0, 1.5, accuracy: 1e-4)
    }

    // MARK: - 4. RealtimeAudioEngine 路由判定与试听回调接线

    func testRealtimeAudioEngineASRAndTTSRoutingDecisions() {
        // ASR 路由
        XCTAssertEqual(
            RealtimeAudioEngine.resolveSpeechRecognitionRoute(
                preferLocalSenseVoice: true,
                isLocalSenseVoiceAvailable: true,
                fallbackToSystemWhenMissing: false,
                strictOnDeviceOnly: true,
                hasCloudASRFallback: false
            ),
            .localSenseVoice
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveSpeechRecognitionRoute(
                preferLocalSenseVoice: true,
                isLocalSenseVoiceAvailable: false,
                fallbackToSystemWhenMissing: false,
                strictOnDeviceOnly: false,
                hasCloudASRFallback: false
            ),
            .unavailable(.localASRModelNotInstalled)
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveSpeechRecognitionRoute(
                preferLocalSenseVoice: true,
                isLocalSenseVoiceAvailable: false,
                fallbackToSystemWhenMissing: true,
                strictOnDeviceOnly: true,
                hasCloudASRFallback: false
            ),
            .systemSpeechRecognizer(strictOnDevice: true)
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveSpeechRecognitionRoute(
                preferLocalSenseVoice: false,
                isLocalSenseVoiceAvailable: true,
                fallbackToSystemWhenMissing: false,
                strictOnDeviceOnly: false,
                hasCloudASRFallback: false
            ),
            .systemSpeechRecognizer(strictOnDevice: false)
        )

        // TTS 路由
        let defaultPrefs = LocalVoiceSettingsBinding(
            preferLocalNeuTTS: true,
            preferredNeuTTSVoiceID: "neutts:lin",
            fallbackToSystemVoiceWhenModelMissing: true
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveFallbackTTSRoute(
                rawVoiceSelection: nil,
                localVoice: defaultPrefs,
                isLocalNeuTTSAvailable: true
            ),
            .localNeuTTS(voiceID: "neutts:lin")
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveFallbackTTSRoute(
                rawVoiceSelection: "neutts:wei",
                localVoice: defaultPrefs,
                isLocalNeuTTSAvailable: true
            ),
            .localNeuTTS(voiceID: "neutts:wei")
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveFallbackTTSRoute(
                rawVoiceSelection: "system:female",
                localVoice: defaultPrefs,
                isLocalNeuTTSAvailable: true
            ),
            .systemSpeech
        )
        XCTAssertEqual(
            RealtimeAudioEngine.resolveFallbackTTSRoute(
                rawVoiceSelection: nil,
                localVoice: LocalVoiceSettingsBinding(
                    preferLocalNeuTTS: true,
                    preferredNeuTTSVoiceID: "neutts:lin",
                    fallbackToSystemVoiceWhenModelMissing: false
                ),
                isLocalNeuTTSAvailable: false
            ),
            .unavailable
        )
    }

    func testAuditionPlayerRegistersDefaultSettingsHandlersAndReportsMissingModel() async {
        RealtimeVoiceAuditionPlayer.installDefaultLocalVoiceAuditionHandlers()
        XCTAssertNotNil(LocalVoiceSettingsView.defaultAuditionHandler)
        XCTAssertNotNil(LocalVoiceSettingsView.defaultStopAuditionHandler)

        let player = RealtimeVoiceAuditionPlayer()
        player.localTTSEngine = MockLocalTTSEngine(available: false)
        do {
            _ = try await player.auditionLocalNeuTTSVoice(voiceID: "neutts:lin")
            XCTFail("未安装 NeuTTS 核心语音包时试听应抛出 modelNotInstalled")
        } catch let error as LocalVoiceError {
            XCTAssertEqual(error, .modelNotInstalled(.neuTTSMiniCore))
        } catch {
            XCTFail("收到意外错误类型：\(error)")
        }
    }

    func testLessonSessionControllerSurfacesAndDeduplicatesMissingLocalModelNotice() {
        let controller = LessonSessionController(windowID: "local-voice-notice-\(UUID().uuidString)")
        let notice = "尚未下载本地 NeuTTS 语音包，请前往「设置 → 离线语音」下载。"

        controller.applyLocalVoiceDownloadNoticeIfNeeded(notice)
        XCTAssertEqual(controller.bannerErrorMessage, notice)
        XCTAssertEqual(controller.toastMessage, notice)

        // 用户关闭轻提示后，下一步若仍是相同缺模型提示，不应反复弹出 Toast
        controller.dismissToast()
        XCTAssertNil(controller.toastMessage)
        controller.applyLocalVoiceDownloadNoticeIfNeeded(notice)
        XCTAssertNil(controller.toastMessage)
        XCTAssertEqual(controller.bannerErrorMessage, notice)

        // 模型恢复可用（提示为空）时，应自动清理该过期横幅并允许未来再次提示
        controller.applyLocalVoiceDownloadNoticeIfNeeded(nil)
        XCTAssertNil(controller.bannerErrorMessage)
        controller.applyLocalVoiceDownloadNoticeIfNeeded(notice)
        XCTAssertEqual(controller.toastMessage, notice)
    }

    func testLessonAudioPlaybackEngineSplitsAdjacentGeometryLettersWithExactLiveSpeechOffsets() {
        let raw = "点A在直线MN上，∠DBN=x，∠ECP=y，∠ABN=5x，∠ACP=5y。看点F1。"
        let norm = NeuTTSMathSpeechNormalizer.normalizeForLesson(raw, target: .systemVoice)
        let prosody = LocalSpeechProsody.recommended(for: .standard)
        let fullItems = LessonAudioPlaybackEngine.buildLiveSystemSpeechItems(
            remainingText: norm.spokenText,
            startOffset: 0,
            primaryVoice: nil,
            spellingVoice: nil,
            prosody: prosody,
            playbackRate: 1.0,
            isSoundEnabled: true
        )

        let spellingItems = fullItems.filter(\.run.isSpelling)
        XCTAssertEqual(
            spellingItems.map { $0.run.text.filter(\.isLetter) },
            ["A", "M", "N", "D", "B", "N", "x", "E", "C", "P", "y", "A", "B", "N", "x", "A", "C", "P", "y", "F"]
        )

        let nsRaw = raw as NSString
        for item in spellingItems {
            XCTAssertEqual((item.utterance.speechString as NSString).length, (item.run.text as NSString).length)
            XCTAssertLessThanOrEqual(item.utterance.rate, LessonSystemSpeechRun.spellingBaseRate + 0.001)
            let mapped = norm.mapSpokenRangeToRaw(
                LessonUTF16Range(start: item.globalUTF16Offset, end: item.globalUTF16Offset + 1)
            )
            let expectedLetter = String(item.run.text.first(where: \.isLetter)!)
            XCTAssertEqual(
                nsRaw.substring(with: NSRange(location: mapped.start, length: mapped.end - mapped.start)),
                expectedLetter
            )
        }

        // 模拟暂停后从 DBN 中间字母 B 续播，验证 liveSpeechOffsets 仍与原文精确对齐
        let bItem = spellingItems.first { $0.run.spellingLetter == "B" }!
        let nsSpoken = norm.spokenText as NSString
        let resumeItems = LessonAudioPlaybackEngine.buildLiveSystemSpeechItems(
            remainingText: nsSpoken.substring(from: bItem.globalUTF16Offset),
            startOffset: bItem.globalUTF16Offset,
            primaryVoice: nil,
            spellingVoice: nil,
            prosody: prosody,
            playbackRate: 1.25,
            isSoundEnabled: true
        )
        for item in resumeItems where item.run.isSpelling {
            let mapped = norm.mapSpokenRangeToRaw(
                LessonUTF16Range(start: item.globalUTF16Offset, end: item.globalUTF16Offset + 1)
            )
            let expectedLetter = String(item.run.text.first(where: \.isLetter)!)
            XCTAssertEqual(
                nsRaw.substring(with: NSRange(location: mapped.start, length: mapped.end - mapped.start)),
                expectedLetter
            )
        }
    }
}
