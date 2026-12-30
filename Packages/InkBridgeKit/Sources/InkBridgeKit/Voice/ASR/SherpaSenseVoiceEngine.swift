import AVFoundation
import Foundation
#if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
import SherpaOnnxC
#endif

// MARK: - SenseVoice-Small int8 + Silero VAD 端侧抗口音语音识别引擎（Swift 6 严格并发安全）

/// 基于 `k2-fsa/sherpa-onnx` v2.0.4 (`SherpaOnnxC`) 与阿里官方原版 `SenseVoice-Small int8 (2024-07-17)`
/// 实现的端侧离线抗口音语音识别引擎：
/// - 原生支持带地方口音普通话、中式口音英语及中/英/粤/日/韩混排（内置 ITN 数字/标点还原）；
/// - 配合内置 `silero_vad.int8.onnx` 实现长录音自动分段（≤20s）与词级时间戳生成；
/// - 内置 120s 空闲自动回收与 `handleMemoryWarning()`，主动释放 ~400 MB 内存；
/// - 所有原生 C 句柄通过 RAII Box 隔离管理，确保 Swift 6 零数据竞争与零内存泄漏；
/// - Mac Catalyst 平台因无 `SherpaOnnxC` 切片自动返回 `.runtimeUnavailable`。
public actor SherpaSenseVoiceEngine: LocalASREngineProtocol {
    public static let shared = SherpaSenseVoiceEngine()

    public static let sampleRate: Int = 16_000
    public static let defaultIdleUnloadSeconds: TimeInterval = 120.0
    private static let vadWindowSize: Int = 512
    private static let maxSegmentSeconds: Double = 20.0
    private static let minFallbackEnergyRMS: Float = 0.0025

    // MARK: - 依赖与配置

    private let customModelStore: LocalVoiceModelStore?
    private let customSettingsStore: UnifiedAIServiceStore?
    private let overrideModelDirectory: URL?
    private let overrideVADModelURL: URL?
    private let idleUnloadSeconds: TimeInterval

    // MARK: - 运行时状态

    #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
    private var recognizerBox: NativeOfflineRecognizerBox?
    #endif
    private var loadedModelDirectory: URL?
    private var loadedLanguageWireValue: String?
    private var lastActivityDate: Date = .distantPast
    private var idleUnloadTask: Task<Void, Never>?
    private var activeInferenceCount: Int = 0
    private var pendingUnloadAfterInference: Bool = false

    public init(
        modelStore: LocalVoiceModelStore? = nil,
        settingsStore: UnifiedAIServiceStore? = nil,
        overrideModelDirectory: URL? = nil,
        overrideVADModelURL: URL? = nil,
        idleUnloadSeconds: TimeInterval = SherpaSenseVoiceEngine.defaultIdleUnloadSeconds
    ) {
        self.customModelStore = modelStore
        self.customSettingsStore = settingsStore
        self.overrideModelDirectory = overrideModelDirectory
        self.overrideVADModelURL = overrideVADModelURL
        self.idleUnloadSeconds = max(0, idleUnloadSeconds)
    }

    // MARK: - 状态探测与生命周期

    /// 当前底层 ONNX 识别器是否已加载驻留内存（供诊断与单测校验空闲回收）。
    public var isModelLoaded: Bool {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        return recognizerBox != nil
        #else
        return false
        #endif
    }

    public var isAvailable: Bool {
        get async {
            guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else { return false }
            return (await resolveModelFilesIfReady()) != nil
        }
    }

    /// 预加载默认语言模式的 SenseVoice 识别器。
    public func prepare() async throws {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw LocalVoiceError.runtimeUnavailable("当前平台不支持 SherpaOnnxC 原生语音识别运行时（Mac Catalyst 请回退系统语音识别）。")
        }
        let defaultLang = await resolvePreferredLanguageMode()
        try await ensureRecognizerLoaded(for: defaultLang)
        recordActivityAndScheduleIdleUnload()
    }

    /// 主动释放底层 ONNX 句柄，回收 ~400 MB 内存。
    public func unload() async {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        pendingUnloadAfterInference = false
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        recognizerBox = nil
        #endif
        loadedModelDirectory = nil
        loadedLanguageWireValue = nil
    }

    /// 响应系统内存警告（`UIApplication.didReceiveMemoryWarningNotification`）立即释放或推理后释放句柄。
    public func handleMemoryWarning() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        if activeInferenceCount > 0 {
            pendingUnloadAfterInference = true
            return
        }
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        recognizerBox = nil
        #endif
        loadedModelDirectory = nil
        loadedLanguageWireValue = nil
    }

    // MARK: - 16kHz Float32 PCM 单段识别

    public func transcribePCM16k(
        _ samples: [Float],
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = []
    ) async throws -> LocalASRResult {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw LocalVoiceError.runtimeUnavailable("当前平台不支持 SherpaOnnxC 本地语音识别。")
        }
        let durationSeconds = Double(samples.count) / Double(Self.sampleRate)
        guard !samples.isEmpty else {
            return LocalASRResult(
                text: "",
                rawText: "",
                detectedLanguage: nil,
                tokens: [],
                durationSeconds: 0
            )
        }

        try await ensureRecognizerLoaded(for: language)
        let enableMathPost = await resolveMathPostProcessingEnabled()

        activeInferenceCount += 1
        defer { finishInferenceCycle() }

        return try decodeLoadedRecognizer(
            samples: samples,
            durationSeconds: durationSeconds,
            timeOffsetSeconds: 0,
            contextHints: contextHints,
            enableMathPostProcessing: enableMathPost
        )
    }

    // MARK: - 任意音频文件离线分块转写（AVAudioFile + Silero VAD + 词级时间戳）

    public func transcribeAudioFile(
        at url: URL,
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = [],
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> LocalASRFileResult {
        guard LocalVoiceRuntimeSupport.isSherpaOnnxAvailable else {
            throw LocalVoiceError.runtimeUnavailable("当前平台不支持 SherpaOnnxC 本地语音识别。")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LocalVoiceError.audioDecodeFailed("音频文件不存在：\(url.lastPathComponent)")
        }

        try Task.checkCancellation()
        try await ensureRecognizerLoaded(for: language)
        let enableMathPost = await resolveMathPostProcessingEnabled()

        activeInferenceCount += 1
        defer { finishInferenceCycle() }

        progress(0.0)

        let decodedAudio = try Self.decodeAudioFileToPCM16k(at: url)
        let allSamples = decodedAudio.samples
        let audioDuration = decodedAudio.durationSeconds

        guard !allSamples.isEmpty else {
            progress(1.0)
            return LocalASRFileResult(
                text: "",
                detectedLanguage: nil,
                tokens: [],
                audioDurationSeconds: audioDuration
            )
        }

        try Task.checkCancellation()

        // 1. 优先使用内置 Silero VAD 按自然停顿切分为 ≤20s 语音段
        let vadURL = overrideVADModelURL ?? LocalVoiceBundledResources.sileroVADModelURL()
        var segments = Self.segmentAudioWithSileroVAD(samples: allSamples, vadModelURL: vadURL)

        // 2. 兜底保护：若 VAD 未切出段落但音频具备有效能量（如低音量/合成音频），按 20s 滑窗切分确保绝不漏字
        if segments.isEmpty && Self.computeRMS(allSamples) >= Self.minFallbackEnergyRMS {
            segments = Self.segmentByFixedWindows(samples: allSamples, maxWindowSeconds: Self.maxSegmentSeconds)
        }

        guard !segments.isEmpty else {
            progress(1.0)
            return LocalASRFileResult(
                text: "",
                detectedLanguage: nil,
                tokens: [],
                audioDurationSeconds: audioDuration
            )
        }

        var combinedTexts: [String] = []
        var combinedTokens: [LocalASRTokenTimestamp] = []
        var languageCounts: [String: Int] = [:]

        for (index, segment) in segments.enumerated() {
            try Task.checkCancellation()

            let segDuration = Double(segment.samples.count) / Double(Self.sampleRate)
            let result = try decodeLoadedRecognizer(
                samples: segment.samples,
                durationSeconds: segDuration,
                timeOffsetSeconds: segment.startSeconds,
                contextHints: contextHints,
                enableMathPostProcessing: enableMathPost
            )

            if !result.text.isEmpty {
                combinedTexts.append(result.text)
            }
            if !result.tokens.isEmpty {
                combinedTokens.append(contentsOf: result.tokens)
            } else if !result.text.isEmpty {
                // 若极端情况下底层未输出逐 token 时间戳，用该语音段起止时间兜底
                combinedTokens.append(
                    LocalASRTokenTimestamp(
                        text: result.text,
                        startSeconds: segment.startSeconds,
                        durationSeconds: max(0.05, segDuration)
                    )
                )
            }
            if let lang = result.detectedLanguage, !lang.isEmpty {
                languageCounts[lang, default: 0] += max(1, result.text.count)
            }

            let fraction: Double
            if audioDuration > 0 {
                let reached = min(audioDuration, segment.startSeconds + segDuration)
                let byTime = reached / audioDuration
                let byCount = Double(index + 1) / Double(segments.count)
                fraction = min(0.99, max(byTime, byCount * 0.95))
            } else {
                fraction = Double(index + 1) / Double(segments.count)
            }
            progress(fraction)
        }

        // 确保词级时间戳单调非降序
        combinedTokens.sort { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds {
                return lhs.startSeconds < rhs.startSeconds
            }
            return lhs.durationSeconds < rhs.durationSeconds
        }

        let dominantLanguage = languageCounts.max(by: { $0.value < $1.value })?.key
        let mergedText = Self.joinSegmentTexts(combinedTexts)
        progress(1.0)

        return LocalASRFileResult(
            text: mergedText,
            detectedLanguage: dominantLanguage,
            tokens: combinedTokens,
            audioDurationSeconds: audioDuration
        )
    }

    // MARK: - 内部推理核心（C API 封装与安全生命周期）

    private func finishInferenceCycle() {
        activeInferenceCount = max(0, activeInferenceCount - 1)
        if pendingUnloadAfterInference && activeInferenceCount == 0 {
            pendingUnloadAfterInference = false
            #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
            recognizerBox = nil
            #endif
            loadedModelDirectory = nil
            loadedLanguageWireValue = nil
            return
        }
        recordActivityAndScheduleIdleUnload()
    }

    private func recordActivityAndScheduleIdleUnload() {
        lastActivityDate = Date()
        idleUnloadTask?.cancel()
        guard idleUnloadSeconds > 0 else { return }
        let delay = idleUnloadSeconds
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        guard activeInferenceCount == 0 else { return }
        if Date().timeIntervalSince(lastActivityDate) >= idleUnloadSeconds {
            idleUnloadTask?.cancel()
            idleUnloadTask = nil
            #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
            recognizerBox = nil
            #endif
            loadedModelDirectory = nil
            loadedLanguageWireValue = nil
        }
    }

    private func resolvePreferredLanguageMode() async -> LocalASRLanguageMode {
        let store = customSettingsStore
        return await MainActor.run {
            let effective = store ?? UnifiedAIServiceStore.shared
            return effective.bindings.localVoice.asrLanguageMode
        }
    }

    private func resolveMathPostProcessingEnabled() async -> Bool {
        let store = customSettingsStore
        return await MainActor.run {
            let effective = store ?? UnifiedAIServiceStore.shared
            return effective.bindings.localVoice.enableASRMathPostProcessing
        }
    }

    private func resolveModelFilesIfReady() async -> (directory: URL, modelURL: URL, tokensURL: URL)? {
        let fm = FileManager.default
        if let overrideDir = overrideModelDirectory {
            let modelURL = overrideDir.appendingPathComponent("model.int8.onnx")
            let tokensURL = overrideDir.appendingPathComponent("tokens.txt")
            guard fm.fileExists(atPath: modelURL.path), fm.fileExists(atPath: tokensURL.path) else {
                return nil
            }
            return (overrideDir, modelURL, tokensURL)
        }

        let store = customModelStore
        let installedDir: URL? = await MainActor.run {
            let effective = store ?? LocalVoiceModelStore.shared
            return effective.installedDirectoryIfReady(for: .senseVoiceSmallInt8)
        }
        guard let dir = installedDir else { return nil }
        let modelURL = dir.appendingPathComponent("model.int8.onnx")
        let tokensURL = dir.appendingPathComponent("tokens.txt")
        guard fm.fileExists(atPath: modelURL.path), fm.fileExists(atPath: tokensURL.path) else {
            return nil
        }
        return (dir, modelURL, tokensURL)
    }

    private static func wireLanguageValue(for mode: LocalASRLanguageMode) -> String {
        switch mode {
        case .auto:
            // SenseVoice 官方要求 .auto 传空串 "" 自动判定中/英/粤/日/韩混说
            return ""
        case .zh, .en, .yue, .ja, .ko:
            return mode.rawValue
        }
    }

    private func ensureRecognizerLoaded(for language: LocalASRLanguageMode) async throws {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        guard let files = await resolveModelFilesIfReady() else {
            throw LocalVoiceError.modelNotInstalled(.senseVoiceSmallInt8)
        }
        let wireLang = Self.wireLanguageValue(for: language)

        if recognizerBox != nil,
           loadedModelDirectory == files.directory,
           loadedLanguageWireValue == wireLang {
            return
        }

        // 先释放旧句柄，避免切换语种时双倍内存驻留
        recognizerBox = nil
        loadedModelDirectory = nil
        loadedLanguageWireValue = nil

        let threads = Int32(min(4, max(2, ProcessInfo.processInfo.processorCount / 2)))
        let created: OpaquePointer? = files.modelURL.path.withCString { modelPtr in
            files.tokensURL.path.withCString { tokensPtr in
                wireLang.withCString { langPtr in
                    "cpu".withCString { providerPtr in
                        "greedy_search".withCString { decodingPtr in
                            "".withCString { emptyPtr in
                                var config = SherpaOnnxOfflineRecognizerConfig()
                                config.feat_config = SherpaOnnxFeatureConfig(
                                    sample_rate: Int32(Self.sampleRate),
                                    feature_dim: 80
                                )
                                config.model_config.sense_voice = SherpaOnnxOfflineSenseVoiceModelConfig(
                                    model: modelPtr,
                                    language: langPtr,
                                    use_itn: 1
                                )
                                config.model_config.tokens = tokensPtr
                                config.model_config.num_threads = threads
                                config.model_config.debug = 0
                                config.model_config.provider = providerPtr
                                config.model_config.model_type = emptyPtr
                                config.model_config.modeling_unit = emptyPtr
                                config.model_config.bpe_vocab = emptyPtr
                                config.model_config.telespeech_ctc = emptyPtr
                                config.decoding_method = decodingPtr
                                config.max_active_paths = 4
                                config.hotwords_file = emptyPtr
                                config.hotwords_score = 1.5
                                config.rule_fsts = emptyPtr
                                config.rule_fars = emptyPtr
                                config.blank_penalty = 0

                                return SherpaOnnxCreateOfflineRecognizer(&config)
                            }
                        }
                    }
                }
            }
        }

        guard let ptr = created else {
            throw LocalVoiceError.transcriptionFailed("无法初始化 SenseVoice-Small ONNX 识别器，请检查模型文件是否完整。")
        }

        recognizerBox = NativeOfflineRecognizerBox(pointer: ptr)
        loadedModelDirectory = files.directory
        loadedLanguageWireValue = wireLang
        #else
        throw LocalVoiceError.runtimeUnavailable("当前平台不支持 SherpaOnnxC 本地语音识别。")
        #endif
    }

    private func decodeLoadedRecognizer(
        samples: [Float],
        durationSeconds: Double,
        timeOffsetSeconds: Double,
        contextHints: [String],
        enableMathPostProcessing: Bool
    ) throws -> LocalASRResult {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        guard let recognizer = recognizerBox?.pointer else {
            throw LocalVoiceError.modelNotInstalled(.senseVoiceSmallInt8)
        }
        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else {
            throw LocalVoiceError.transcriptionFailed("无法创建 SenseVoice 识别流。")
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }

        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            SherpaOnnxAcceptWaveformOffline(stream, Int32(Self.sampleRate), base, Int32(buffer.count))
        }

        SherpaOnnxDecodeOfflineStream(recognizer, stream)

        guard let resultPtr = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw LocalVoiceError.transcriptionFailed("SenseVoice 解码未返回有效结果。")
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(resultPtr) }

        let pointee = resultPtr.pointee
        let rawModelText = pointee.text.map { String(cString: $0) } ?? ""
        let rawCleaned = MathASRPhrasePostProcessor.stripSpecialTags(rawModelText)
        let finalText = MathASRPhrasePostProcessor.process(
            rawModelText,
            contextHints: contextHints,
            enabled: enableMathPostProcessing
        )

        let detectedLang: String? = pointee.lang.flatMap { cStr in
            let cleaned = String(cString: cStr)
                .replacingOccurrences(of: "<|", with: "")
                .replacingOccurrences(of: "|>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }

        let tokenCount = Int(max(0, pointee.count))
        var rawTokens: [(raw: String, start: Double, explicitDuration: Double?)] = []
        rawTokens.reserveCapacity(tokenCount)

        if tokenCount > 0, let tokensArr = pointee.tokens_arr {
            let timestampsPtr = pointee.timestamps
            let durationsPtr = pointee.durations
            for i in 0..<tokenCount {
                guard let cTok = tokensArr[i] else { continue }
                let rawPiece = String(cString: cTok)
                // 跳过 SenseVoice 头部查询标签（<|zh|>, <|NEUTRAL|>, <|Speech|>, <|withitn|> 等）
                if rawPiece.hasPrefix("<|") && rawPiece.hasSuffix("|>") {
                    continue
                }
                let startSec: Double
                if let ts = timestampsPtr {
                    startSec = max(0, Double(ts[i]))
                } else {
                    startSec = durationSeconds * Double(i) / Double(max(1, tokenCount))
                }
                let durSec: Double? = durationsPtr.map { max(0, Double($0[i])) }
                rawTokens.append((raw: rawPiece, start: startSec, explicitDuration: durSec))
            }
        }

        let mergedTokens = Self.buildWordLevelTimestamps(
            from: rawTokens,
            segmentDuration: durationSeconds,
            timeOffsetSeconds: timeOffsetSeconds
        )

        return LocalASRResult(
            text: finalText,
            rawText: rawCleaned,
            detectedLanguage: detectedLang,
            tokens: mergedTokens,
            durationSeconds: durationSeconds
        )
        #else
        throw LocalVoiceError.runtimeUnavailable("当前平台不支持 SherpaOnnxC 本地语音识别。")
        #endif
    }

    // MARK: - Token → 词级时间戳归并

    /// 将 SenseVoice 原始 SentencePiece token（含英文 BPE 子词与汉字）合并为自然词级时间戳。
    internal static func buildWordLevelTimestamps(
        from rawTokens: [(raw: String, start: Double, explicitDuration: Double?)],
        segmentDuration: Double,
        timeOffsetSeconds: Double
    ) -> [LocalASRTokenTimestamp] {
        guard !rawTokens.isEmpty else { return [] }

        struct Builder {
            var text: String
            var start: Double
            var end: Double
            var isASCIIWord: Bool
        }

        var builders: [Builder] = []
        builders.reserveCapacity(rawTokens.count)

        for idx in rawTokens.indices {
            let item = rawTokens[idx]
            let hasWordBoundary = item.raw.hasPrefix("\u{2581}") || item.raw.hasPrefix(" ")
            let cleaned = MathASRPhrasePostProcessor.cleanTokenText(item.raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            let nextStart: Double = {
                if idx + 1 < rawTokens.count {
                    return max(item.start, rawTokens[idx + 1].start)
                }
                return max(item.start, segmentDuration)
            }()
            let estimatedEnd: Double
            if let explicit = item.explicitDuration, explicit > 0 {
                estimatedEnd = item.start + explicit
            } else {
                let span = nextStart - item.start
                let clamped = span > 0.01 ? min(span, 0.8) : min(max(0.06, segmentDuration - item.start), 0.35)
                estimatedEnd = item.start + max(0.04, clamped)
            }

            let isASCIILetterPiece = cleaned.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.letters.contains($0) || $0 == "'" || $0 == "-")
            }

            // 仅将同一英文单词内部的后续 BPE 字母子词（不含前导 `▁`）合并到前一个英文词，
            // 避免将相邻数字（如 `ABC` + `8`）或汉字错误拼接。
            if !hasWordBoundary,
               isASCIILetterPiece,
               var last = builders.last,
               last.isASCIIWord,
               (item.start - last.end) <= 0.35 {
                last.text += cleaned
                last.end = max(last.end, estimatedEnd)
                builders[builders.count - 1] = last
            } else {
                builders.append(
                    Builder(
                        text: cleaned,
                        start: item.start,
                        end: max(item.start + 0.04, estimatedEnd),
                        isASCIIWord: isASCIILetterPiece
                    )
                )
            }
        }

        return builders.map { b in
            LocalASRTokenTimestamp(
                text: b.text,
                startSeconds: max(0, timeOffsetSeconds + b.start),
                durationSeconds: max(0.04, b.end - b.start)
            )
        }
    }

    // MARK: - 音频文件解码与重采样（AVAudioFile → 16kHz Mono Float32）

    internal struct DecodedPCM16k: Sendable {
        let samples: [Float]
        let durationSeconds: Double
    }

    internal static func decodeAudioFileToPCM16k(at url: URL) throws -> DecodedPCM16k {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw LocalVoiceError.audioDecodeFailed("无法打开音频文件 \(url.lastPathComponent)：\(error.localizedDescription)")
        }

        let processingFormat = audioFile.processingFormat
        let sourceRate = processingFormat.sampleRate
        let sourceChannels = Int(processingFormat.channelCount)
        guard sourceRate > 0, sourceChannels > 0 else {
            throw LocalVoiceError.audioDecodeFailed("音频文件格式无效（采样率 \(sourceRate) / 声道数 \(sourceChannels)）。")
        }

        let totalFrames = audioFile.length
        let durationSeconds = Double(totalFrames) / sourceRate
        guard totalFrames > 0 else {
            return DecodedPCM16k(samples: [], durationSeconds: 0)
        }

        guard let monoSourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceRate,
            channels: 1,
            interleaved: false
        ),
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(Self.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw LocalVoiceError.audioDecodeFailed("无法构造 16kHz Float32 目标音频格式。")
        }

        let needsResample = abs(sourceRate - Double(Self.sampleRate)) >= 0.5
        let converter: AVAudioConverter?
        if needsResample {
            guard let conv = AVAudioConverter(from: monoSourceFormat, to: targetFormat) else {
                throw LocalVoiceError.audioDecodeFailed("无法创建 \(Int(sourceRate))Hz → 16000Hz 重采样器。")
            }
            converter = conv
        } else {
            converter = nil
        }

        let readChunkCapacity: AVAudioFrameCount = 16_384
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: readChunkCapacity) else {
            throw LocalVoiceError.audioDecodeFailed("无法分配音频读取缓冲区。")
        }

        let expectedOutputSamples = Int(ceil(durationSeconds * Double(Self.sampleRate))) + 1024
        var outputSamples: [Float] = []
        outputSamples.reserveCapacity(min(expectedOutputSamples, Self.sampleRate * 600))

        while audioFile.framePosition < totalFrames {
            try Task.checkCancellation()
            readBuffer.frameLength = 0
            do {
                try audioFile.read(into: readBuffer, frameCount: readChunkCapacity)
            } catch {
                throw LocalVoiceError.audioDecodeFailed("读取音频帧失败：\(error.localizedDescription)")
            }
            let framesRead = Int(readBuffer.frameLength)
            if framesRead == 0 { break }

            guard let monoBuffer = extractMonoFloat32(from: readBuffer, monoFormat: monoSourceFormat) else {
                throw LocalVoiceError.audioDecodeFailed("音频声道混合为单声道失败。")
            }

            if let converter {
                let ratio = Double(Self.sampleRate) / sourceRate
                let outCapacity = AVAudioFrameCount(max(128, Int(ceil(Double(framesRead) * ratio)) + 128))
                guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                    throw LocalVoiceError.audioDecodeFailed("无法分配重采样输出缓冲区。")
                }
                final class OneShotInput: @unchecked Sendable {
                    var consumed = false
                    let buffer: AVAudioPCMBuffer
                    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
                }
                let box = OneShotInput(monoBuffer)
                var convError: NSError?
                let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                    if box.consumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    box.consumed = true
                    outStatus.pointee = .haveData
                    return box.buffer
                }
                if status == .error || convError != nil {
                    throw LocalVoiceError.audioDecodeFailed(
                        "音频重采样失败：\(convError?.localizedDescription ?? "未知错误")"
                    )
                }
                let produced = Int(outBuffer.frameLength)
                if produced > 0, let ptr = outBuffer.floatChannelData?[0] {
                    outputSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: produced))
                }
            } else if let ptr = monoBuffer.floatChannelData?[0] {
                outputSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: framesRead))
            }
        }

        // 排空重采样器尾部残留帧
        if let converter {
            let flushCapacity: AVAudioFrameCount = 2048
            if let flushBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: flushCapacity) {
                var convError: NSError?
                let status = converter.convert(to: flushBuffer, error: &convError) { _, outStatus in
                    outStatus.pointee = .endOfStream
                    return nil
                }
                if status != .error, flushBuffer.frameLength > 0, let ptr = flushBuffer.floatChannelData?[0] {
                    outputSamples.append(
                        contentsOf: UnsafeBufferPointer(start: ptr, count: Int(flushBuffer.frameLength))
                    )
                }
            }
        }

        return DecodedPCM16k(samples: outputSamples, durationSeconds: durationSeconds)
    }

    private static func extractMonoFloat32(
        from input: AVAudioPCMBuffer,
        monoFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let frames = Int(input.frameLength)
        let channels = max(1, Int(input.format.channelCount))
        guard frames > 0,
              let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: input.frameLength),
              let dst = out.floatChannelData?[0] else {
            return nil
        }
        out.frameLength = input.frameLength

        if let floatChannels = input.floatChannelData {
            if channels == 1 {
                dst.update(from: floatChannels[0], count: frames)
                return out
            }
            let scale = 1.0 / Float(channels)
            for i in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += floatChannels[ch][i]
                }
                dst[i] = max(-1.0, min(1.0, sum * scale))
            }
            return out
        }
        return nil
    }

    // MARK: - Silero VAD 自动分段与兜底滑窗切分

    internal struct AudioSegment: Sendable {
        let startSeconds: Double
        let samples: [Float]
    }

    internal static func segmentAudioWithSileroVAD(
        samples: [Float],
        vadModelURL: URL?
    ) -> [AudioSegment] {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        guard let vadURL = vadModelURL, FileManager.default.fileExists(atPath: vadURL.path) else {
            return []
        }

        let vadHandle: OpaquePointer? = vadURL.path.withCString { modelPtr in
            "cpu".withCString { providerPtr in
                "".withCString { emptyPtr in
                    var config = SherpaOnnxVadModelConfig()
                    config.silero_vad = SherpaOnnxSileroVadModelConfig(
                        model: modelPtr,
                        threshold: 0.35,
                        min_silence_duration: 0.50,
                        min_speech_duration: 0.15,
                        window_size: Int32(Self.vadWindowSize),
                        max_speech_duration: Float(Self.maxSegmentSeconds)
                    )
                    config.ten_vad = SherpaOnnxTenVadModelConfig(
                        model: emptyPtr,
                        threshold: 0.5,
                        min_silence_duration: 0.5,
                        min_speech_duration: 0.25,
                        window_size: 256,
                        max_speech_duration: Float(Self.maxSegmentSeconds)
                    )
                    config.sample_rate = Int32(Self.sampleRate)
                    config.num_threads = 1
                    config.provider = providerPtr
                    config.debug = 0
                    return SherpaOnnxCreateVoiceActivityDetector(&config, 60.0)
                }
            }
        }

        guard let vad = vadHandle else { return [] }
        defer { SherpaOnnxDestroyVoiceActivityDetector(vad) }

        var result: [AudioSegment] = []
        let win = Self.vadWindowSize
        var offset = 0
        var lastSegmentEndSample = 0
        let prePadSamples = Self.sampleRate / 4   // 250ms 句首前置缓冲，防止 AAC/弱起音丢首字
        let postPadSamples = Self.sampleRate / 8  // 125ms 尾音缓冲

        func drainCompletedSegments() {
            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                guard let segPtr = SherpaOnnxVoiceActivityDetectorFront(vad) else {
                    SherpaOnnxVoiceActivityDetectorPop(vad)
                    break
                }
                let startSample = Int(segPtr.pointee.start)
                let count = Int(segPtr.pointee.n)
                if startSample >= 0, count > 0 {
                    let paddedStart = max(lastSegmentEndSample, startSample - prePadSamples)
                    let paddedEnd = min(samples.count, startSample + count + postPadSamples)
                    let copied: [Float]
                    let effectiveStartSample: Int
                    if paddedEnd > paddedStart {
                        copied = Array(samples[paddedStart..<paddedEnd])
                        effectiveStartSample = paddedStart
                        lastSegmentEndSample = paddedEnd
                    } else if let rawSamples = segPtr.pointee.samples {
                        copied = Array(UnsafeBufferPointer(start: rawSamples, count: count))
                        effectiveStartSample = startSample
                        lastSegmentEndSample = max(lastSegmentEndSample, startSample + count)
                    } else {
                        copied = []
                        effectiveStartSample = startSample
                    }
                    if !copied.isEmpty {
                        let startSec = Double(effectiveStartSample) / Double(Self.sampleRate)
                        // 双重保险：单段超过 20s 时再均匀切分
                        let maxSamples = Int(Self.maxSegmentSeconds * Double(Self.sampleRate))
                        if copied.count <= maxSamples {
                            result.append(AudioSegment(startSeconds: startSec, samples: copied))
                        } else {
                            var subOffset = 0
                            while subOffset < copied.count {
                                let end = min(copied.count, subOffset + maxSamples)
                                let slice = Array(copied[subOffset..<end])
                                result.append(
                                    AudioSegment(
                                        startSeconds: startSec + Double(subOffset) / Double(Self.sampleRate),
                                        samples: slice
                                    )
                                )
                                subOffset = end
                            }
                        }
                    }
                }
                SherpaOnnxDestroySpeechSegment(segPtr)
                SherpaOnnxVoiceActivityDetectorPop(vad)
            }
        }

        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while offset + win <= buf.count {
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base.advanced(by: offset), Int32(win))
                offset += win
                drainCompletedSegments()
            }
        }

        // 末尾不足 512 帧的残余补零送入 VAD，避免丢掉尾音
        if offset < samples.count {
            var padded = [Float](repeating: 0, count: win)
            let rem = samples.count - offset
            for i in 0..<rem {
                padded[i] = samples[offset + i]
            }
            padded.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, base, Int32(win))
                }
            }
        }

        SherpaOnnxVoiceActivityDetectorFlush(vad)
        drainCompletedSegments()

        return result
        #else
        return []
        #endif
    }

    internal static func segmentByFixedWindows(
        samples: [Float],
        maxWindowSeconds: Double
    ) -> [AudioSegment] {
        guard !samples.isEmpty else { return [] }
        let maxSamples = max(Self.sampleRate, Int(maxWindowSeconds * Double(Self.sampleRate)))
        var segments: [AudioSegment] = []
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + maxSamples)
            segments.append(
                AudioSegment(
                    startSeconds: Double(offset) / Double(Self.sampleRate),
                    samples: Array(samples[offset..<end])
                )
            )
            offset = end
        }
        return segments
    }

    internal static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Double = 0
        for s in samples {
            let d = Double(s)
            sumSq += d * d
        }
        return Float(sqrt(sumSq / Double(samples.count)))
    }

    private static func joinSegmentTexts(_ segments: [String]) -> String {
        let nonEmpty = segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return "" }
        var output = nonEmpty[0]
        for next in nonEmpty.dropFirst() {
            let prevEndsASCII = output.unicodeScalars.last.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) } ?? false
            let nextStartsASCII = next.unicodeScalars.first.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) } ?? false
            if prevEndsASCII && nextStartsASCII {
                output += " " + next
            } else {
                output += next
            }
        }
        return output
    }
}

// MARK: - RAII 原生句柄容器（隔离 Swift 6 actor deinit 并发边界）

#if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
private final class NativeOfflineRecognizerBox: @unchecked Sendable {
    let pointer: OpaquePointer

    init(pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        SherpaOnnxDestroyOfflineRecognizer(pointer)
    }
}
#endif
