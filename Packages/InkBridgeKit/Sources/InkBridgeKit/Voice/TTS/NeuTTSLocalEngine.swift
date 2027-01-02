import Foundation
#if canImport(NeuTTSRuntime)
import NeuTTSRuntime
#endif
#if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
import NeuTTS
#endif

// MARK: - NeuTTS Mini 1 本地端侧神经语音合成引擎（同音色英文伴侣 + 26 字母零延迟库 + 18ms 余弦无缝拼接）

/// 基于 `neuphonic/neutts` v2.1.0 原生 C 运行时（`NeuTTS.xcframework`）的离线端侧神经 TTS 引擎。
///
/// 工程保障：
/// - 全部原生 `neutts_model*` / `neutts_voice*` 句柄严格由专用高优串行 `DispatchQueue` 独占访问，
///   同时管理主中文音色（`lin`/`jun`/`wei`）与对应同音色英文伴侣（`lin_en`/`jun_en`/`wei_en`），
///   释放时严格先关闭全部 `neutts_voice*` 再关闭 `neutts_model*`；
/// - 强制 `options.telemetry = 0` 零遥测；`#if targetEnvironment(simulator)` 强制 `NEUTTS_NEURAL_ENGINE_OFF`
///   规避 Apple Silicon Simulator 上 CoreML ANE 异常；真机与 macOS 遵循 `enableNeuTTSANEAcceleration`；
/// - **同音色 26 字母零延迟内存库（Exp D1-v2 冠军方案）**：
///   在 `prepare()` 或首次遇到英文字母时，使用当前中文音色对应的同音色英文伴侣 `.mtv` 执行单次
///   英文字母名合成，按 `neutts_audio_word` 核对词名与时间，裁出 26 个 24kHz PCM 字母片段缓存；
///   `-38 dB` 温和静音修剪保护 `/f/ /s/ /x/` 清擦音不削尾，随 `unload()` / `handleMemoryWarning()` 一同释放；
/// - **中英分段 18ms 余弦无缝拼接**：
///   纯中文句直走原生流式通路零额外延迟；中英混排句按 `NeuTTSMathSpeechNormalizer.segmentForNeuTTS` 分段，
///   英文段自动对齐邻近中文段 RMS（限幅 `0.80–1.25×`）并采用 18ms（432 samples）余弦交叉淡变无缝衔接，
///   同时为中文词与每个英文字母产出单调递增、位于原文 UTF-16 坐标系的精确 `LocalTTSWordMark`；
/// - 通过原子取消代际令牌，使 `cancelCurrentSynthesis()` 在毫秒内令 C 回调返回 `0` 并立即终止剩余分段；
/// - `speechRate` 倍速播放由下游 `AVAudioUnitTimePitch` / `AVAudioPlayer.rate` 统一完成，本引擎始终输出
///   1.0x 原速 24kHz 单声道 PCM 与未变速 1.0x 媒体秒词标。
public final class NeuTTSLocalEngine: LocalNeuralTTSEngineProtocol, @unchecked Sendable {

    /// 全局共享单例（供实时语音、AI 讲题与音色试听共用，避免重复加载 ~80 MB 权重）。
    public static let shared = NeuTTSLocalEngine()

    public static let outputSampleRate: Int = 24_000
    /// 单次喂入引擎的最大安全字符数（留出足够余量，远低于 `neutts.cpp` 的 600 无空格字符硬上限）。
    public static let maxBatchCharacters: Int = 360

    /// 段交界升余弦交叉淡变时长（22ms @ 24kHz = 528 samples，落于 20~24ms 顺滑无痕区间）。
    public static let crossfadeDurationMs: Int = 22
    private static let crossfadeSampleCount: Int = (outputSampleRate * crossfadeDurationMs) / 1000
    /// 英文段响度对齐柔和限幅区间（避免过度提拉产生尖锐感或落差感）。
    public static let englishRMSGainRange: ClosedRange<Float> = 0.82...1.15
    /// 容易吞掉开头/尾音的字母用英文读名发音。只送入英文声库，不修改字幕和原文词标。
    private static let letterNames: [Character: String] = [
        "B": "bee", "C": "see", "D": "Dee", "F": "eff", "L": "ell",
        "M": "em", "N": "en", "S": "ess", "X": "ex", "Y": "why"
    ]
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let letterBankPrompt = "Letters, " + alphabet.map {
        letterNames[$0] ?? String($0)
    }.joined(separator: ", ") + ", end."
    /// 0~9 中文单数字稳态库单次合成模板（避免独立单字推理短促爆裂，词标按拼音精确对齐 `0...9`）。
    private static let digitBankPrompt: String =
        "开始，零，一，二，三，四，五，六，七，八，九，结束。"
    private static let digitBankSpecs: [(digit: Character, chinese: String, pinyin: String)] = [
        ("0", "零", "ling2"), ("1", "一", "yi1"), ("2", "二", "er4"), ("3", "三", "san1"),
        ("4", "四", "si4"), ("5", "五", "wu3"), ("6", "六", "liu4"), ("7", "七", "qi1"),
        ("8", "八", "ba1"), ("9", "九", "jiu3")
    ]
    private static let letterBankSeed: UInt64 = 42
    /// 连续不同字母之间的紧凑自然过渡气口（40ms，配合 22ms 升余弦交叉淡变与柔和底噪桥接，使 AB/CD/ABC 连贯自然无机械硬切）。
    public static let distinctInterLetterPauseMs: Int = 40
    /// 连续相同字母之间的清晰气口（78ms，如 `CC₁` 中的 `C C` 防止叠粘成单音）。
    public static let repeatedInterLetterPauseMs: Int = 78
    /// 中英边界紧凑过渡气口（38ms，保护起音与尾音同时避免生硬停顿）。
    public static let letterBoundaryPauseMs: Int = 38
    /// 连续多数字下标之间的微气口（ms）。
    private static let interDigitPauseMs: Int = 35

    // MARK: - 依赖与配置覆盖

    private let injectedModelStore: LocalVoiceModelStore?
    private let injectedSettingsStore: UnifiedAIServiceStore?
    private let overrideModelDirectoryURL: URL?
    private let overrideANEAcceleration: Bool?
    private let overrideMathNormalization: Bool?
    private let overrideDefaultVoiceID: String?

    /// 专用高优串行队列：独占管理全部 `neutts_model*` / `neutts_voice*` 原生指针与 26 字母内存库。
    private let engineQueue = DispatchQueue(
        label: "com.inkbridge.tts.neutts.serial",
        qos: .userInitiated
    )

    /// 跨线程原子状态锁（仅保护极短的取消代际与活跃状态，绝不在持有锁时执行推理或等待队列）。
    private let controlLock = NSLock()
    private var cancelGeneration: UInt64 = 0
    private var activeSynthesisCount: Int = 0
    private var pendingUnloadOnMemoryWarning: Bool = false

    // 以下原生指针与内存库状态仅允许在 `engineQueue` 内读写
    #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
    private var modelPointer: OpaquePointer?
    /// 键为主中文 ID（`"lin"`/`"jun"`/`"wei"`）或同音色英文伴侣 ID（`"lin_en"`/`"jun_en"`/`"wei_en"`）。
    private var cachedVoicePointers: [String: OpaquePointer] = [:]
    /// 按主中文音色 ID 缓存的 26 字母 24kHz Float32 PCM 零延迟库（约 0.8 MB/音色）。
    private var cachedLetterBanks: [String: [Character: [Float]]] = [:]
    /// 按主中文音色 ID 缓存的 0~9 中文单数字 24kHz Float32 PCM 稳态零延迟库（约 0.3 MB/音色）。
    private var cachedDigitBanks: [String: [Character: [Float]]] = [:]
    #endif
    private var loadedModelDirectory: URL?
    private var loadedWithANE: Bool = false

    private struct ResolvedRuntimeConfig: Sendable {
        let modelDirectory: URL?
        let enableANE: Bool
        let enableMathNormalization: Bool
        let defaultVoiceID: String
    }

    public init(
        modelStore: LocalVoiceModelStore? = nil,
        settingsStore: UnifiedAIServiceStore? = nil,
        modelDirectoryURL: URL? = nil,
        enableANEAccelerationOverride: Bool? = nil,
        enableMathNormalizationOverride: Bool? = nil,
        defaultVoiceIDOverride: String? = nil
    ) {
        self.injectedModelStore = modelStore
        self.injectedSettingsStore = settingsStore
        self.overrideModelDirectoryURL = modelDirectoryURL
        self.overrideANEAcceleration = enableANEAccelerationOverride
        self.overrideMathNormalization = enableMathNormalizationOverride
        self.overrideDefaultVoiceID = defaultVoiceIDOverride
    }

    deinit {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        cachedLetterBanks.removeAll(keepingCapacity: false)
        cachedDigitBanks.removeAll(keepingCapacity: false)
        for voicePtr in cachedVoicePointers.values {
            neutts_voice_close(voicePtr)
        }
        cachedVoicePointers.removeAll()
        if let modelPointer {
            neutts_model_close(modelPointer)
            self.modelPointer = nil
        }
        #endif
    }

    // MARK: - LocalNeuralTTSEngineProtocol

    public var isAvailable: Bool {
        get async {
            #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
            guard LocalVoiceRuntimeSupport.isNeuTTSAvailable else { return false }
            guard NeuTTSDataBundleLocator.locate() != nil else { return false }
            let cfg = await resolveRuntimeConfig()
            guard let dir = cfg.modelDirectory else { return false }
            return Self.coreModelFilesExist(in: dir)
            #else
            return false
            #endif
        }
    }

    public func prepare() async throws {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        let cfg = await resolveRuntimeConfig()
        guard let dir = cfg.modelDirectory, Self.coreModelFilesExist(in: dir) else {
            throw LocalVoiceError.modelNotInstalled(.neuTTSMiniCore)
        }
        let voiceID = Self.normalizedVoiceID(cfg.defaultVoiceID)
        try await runOnEngineQueue { [self] in
            let model = try self.ensureModelLoadedOnQueue(directory: dir, enableANE: cfg.enableANE)
            _ = try self.ensureVoiceLoadedOnQueue(model: model, requestedVoiceID: voiceID)
            _ = neutts_model_prepare(model)
            // 预热默认音色的同音色英文伴侣 26 字母库与 0~9 中文单数字稳态库，确保首句含字母/编号即 0ms 瞬出
            if cfg.enableMathNormalization {
                _ = try? self.ensureLetterBankOnQueue(model: model, primaryVoiceID: voiceID)
                _ = try? self.ensureChineseDigitBankOnQueue(model: model, primaryVoiceID: voiceID)
            }
        }
        #else
        throw LocalVoiceError.runtimeUnavailable("当前平台不支持原生 NeuTTS 推理（例如 Mac Catalyst）。")
        #endif
    }

    public func unload() async {
        cancelCurrentSynthesis()
        await runOnEngineQueueNoThrow { [self] in
            self.unloadNativeHandlesOnQueue()
        }
    }

    public func cancelCurrentSynthesis() {
        controlLock.withLock {
            cancelGeneration &+= 1
        }
    }

    /// 响应系统内存警告：空闲时立即卸载底层模型、音色与 26 字母缓存库；正在合成时推迟到本句结束立刻释放。
    public func handleMemoryWarning() {
        let shouldUnloadImmediately = controlLock.withLock { () -> Bool in
            if activeSynthesisCount > 0 {
                pendingUnloadOnMemoryWarning = true
                return false
            }
            pendingUnloadOnMemoryWarning = false
            return true
        }
        guard shouldUnloadImmediately else { return }
        engineQueue.async { [weak self] in
            self?.unloadNativeHandlesOnQueue()
        }
    }

    /// 同步诊断接口：调用原生 `neutts_normalise` 检查文本在真实前端中的规范化结果。
    public func normaliseForDiagnostics(_ text: String, language: String = "zh") -> String? {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fallbackDir = resolveSyncModelDirectoryFallback()
        return engineQueue.sync { () -> String? in
            if self.modelPointer == nil, let dir = fallbackDir, Self.coreModelFilesExist(in: dir) {
                let enableANE = self.overrideANEAcceleration ?? false
                _ = try? self.ensureModelLoadedOnQueue(directory: dir, enableANE: enableANE)
            }
            guard let model = self.modelPointer else { return nil }
            var outPtr: UnsafeMutablePointer<CChar>?
            let status = neutts_normalise(model, trimmed, language, &outPtr)
            guard status == NEUTTS_OK, let validPtr = outPtr else {
                return nil
            }
            defer { neutts_string_free(validPtr) }
            return String(cString: validPtr)
        }
        #else
        return nil
        #endif
    }

    public func synthesizeStream(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double,
        onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
        onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
    ) async throws {
        _ = speechRate // 倍速由下游 AVAudioUnitTimePitch / AVAudioPlayer 统一处理，保持 1.0x 原速 PCM 与词标

        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let cfg = await resolveRuntimeConfig()
        guard let dir = cfg.modelDirectory, Self.coreModelFilesExist(in: dir) else {
            throw LocalVoiceError.modelNotInstalled(.neuTTSMiniCore)
        }

        let effectiveVoiceID = Self.normalizedVoiceID(voiceID ?? cfg.defaultVoiceID)
        let effectiveLanguage = Self.effectiveSynthesisLanguage(requestedLanguage: language, voiceID: effectiveVoiceID)
        let batches = Self.splitIntoSafeBatches(rawText: text, maxChars: Self.maxBatchCharacters)
        guard !batches.isEmpty else { return }

        let myGeneration = controlLock.withLock { () -> UInt64 in
            activeSynthesisCount += 1
            return cancelGeneration
        }

        let taskCancelledFlag = AtomicCancelFlag()

        try await withTaskCancellationHandler {
            defer {
                let needsDeferredUnload = controlLock.withLock { () -> Bool in
                    activeSynthesisCount = max(0, activeSynthesisCount - 1)
                    if activeSynthesisCount == 0 && pendingUnloadOnMemoryWarning {
                        pendingUnloadOnMemoryWarning = false
                        return true
                    }
                    return false
                }
                if needsDeferredUnload {
                    engineQueue.async { [weak self] in
                        self?.unloadNativeHandlesOnQueue()
                    }
                }
            }

            try await runOnEngineQueue { [self] in
                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                    throw LocalVoiceError.cancelled
                }
                let model = try self.ensureModelLoadedOnQueue(directory: dir, enableANE: cfg.enableANE)
                let zhVoice = try self.ensureVoiceLoadedOnQueue(model: model, requestedVoiceID: effectiveVoiceID)

                let emitter = StreamingCrossfadeEmitter(
                    crossfadeSamples: Self.crossfadeSampleCount,
                    sampleRate: Self.outputSampleRate,
                    onPCM24kChunk: onPCM24kChunk
                )
                let rawUTF16Total = text.utf16.count
                var lastWordMarkStart: Double = 0.0

                func emitMonotonicWordMark(utf16Location: Int, utf16Length: Int, startSeconds: Double, endSeconds: Double) {
                    guard let onWordMark else { return }
                    let clampedLoc = min(max(0, utf16Location), rawUTF16Total)
                    let clampedLen = min(max(0, utf16Length), max(0, rawUTF16Total - clampedLoc))
                    let safeStart = max(lastWordMarkStart, max(0, startSeconds))
                    let safeEnd = max(safeStart + 0.01, endSeconds)
                    lastWordMarkStart = safeStart
                    onWordMark(
                        LocalTTSWordMark(
                            utf16Location: clampedLoc,
                            utf16Length: clampedLen,
                            startSeconds: safeStart,
                            endSeconds: safeEnd
                        )
                    )
                }

                for batch in batches {
                    if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                        throw LocalVoiceError.cancelled
                    }

                    // 1) 若关闭数学规范化或非中文模式，沿用原生单语直出流式通路
                    guard cfg.enableMathNormalization && effectiveLanguage == "zh" else {
                        try self.synthesizeDirectChineseBatchOnQueue(
                            model: model,
                            voice: zhVoice,
                            spoken: batch.rawSlice,
                            language: effectiveLanguage,
                            mappingSegments: [],
                            rawBatchUTF16Offset: batch.rawUTF16Offset,
                            applyPolyphoneLexicon: false,
                            myGeneration: myGeneration,
                            taskCancelFlag: taskCancelledFlag,
                            emitter: emitter,
                            emitMark: onWordMark != nil ? emitMonotonicWordMark : nil
                        )
                        continue
                    }

                    let speechSegments = NeuTTSMathSpeechNormalizer.segmentForNeuTTS(batch.rawSlice)
                    guard !speechSegments.isEmpty else { continue }

                    let hasStructuredSymbolSegment = speechSegments.contains { seg in
                        switch seg {
                        case .chinese: return false
                        case .englishLetters, .chineseDigits, .englishPhrase: return true
                        }
                    }

                    // 2) 纯中文批次（零英文字母/编号/专词）：零缓冲直通原生流式合成（最后一步注入 1:1 等长多音字纠音）
                    if !hasStructuredSymbolSegment,
                       speechSegments.count == 1,
                       case let .chinese(spoken, _, mappingSegments) = speechSegments[0] {
                        try self.synthesizeDirectChineseBatchOnQueue(
                            model: model,
                            voice: zhVoice,
                            spoken: spoken,
                            language: "zh",
                            mappingSegments: mappingSegments,
                            rawBatchUTF16Offset: batch.rawUTF16Offset,
                            applyPolyphoneLexicon: true,
                            myGeneration: myGeneration,
                            taskCancelFlag: taskCancelledFlag,
                            emitter: emitter,
                            emitMark: onWordMark != nil ? emitMonotonicWordMark : nil
                        )
                        continue
                    }

                    // 3) 中英混排/字母编号批次：按段路由 + 26 字母库 + 0~9 中文稳态数字库 + 分级气口 + RMS 对齐 + 余弦拼接
                    let hasLetters = speechSegments.contains {
                        if case .englishLetters = $0 { return true }
                        return false
                    }
                    let hasDigits = speechSegments.contains {
                        if case .chineseDigits = $0 { return true }
                        return false
                    }
                    let hasPhrases = speechSegments.contains {
                        if case .englishPhrase = $0 { return true }
                        return false
                    }

                    var letterBank: [Character: [Float]] = [:]
                    if hasLetters {
                        letterBank = (try? self.ensureLetterBankOnQueue(model: model, primaryVoiceID: effectiveVoiceID)) ?? [:]
                    }
                    var digitBank: [Character: [Float]] = [:]
                    if hasDigits {
                        digitBank = (try? self.ensureChineseDigitBankOnQueue(model: model, primaryVoiceID: effectiveVoiceID)) ?? [:]
                    }
                    let companionVoice: OpaquePointer? = (hasPhrases || (hasLetters && letterBank.count < Self.alphabet.count))
                        ? (try? self.ensureEnglishCompanionVoiceLoadedOnQueue(model: model, primaryVoiceID: effectiveVoiceID))
                        : nil

                    var previousWasMathSymbol = false

                    for (segmentIndex, segment) in speechSegments.enumerated() {
                        if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                            throw LocalVoiceError.cancelled
                        }

                        switch segment {
                        case let .chinese(spoken, _, mappingSegments):
                            try self.synthesizeMixedChineseSegmentOnQueue(
                                model: model,
                                voice: zhVoice,
                                spoken: spoken,
                                mappingSegments: mappingSegments,
                                rawBatchUTF16Offset: batch.rawUTF16Offset,
                                precededByMathSymbol: previousWasMathSymbol,
                                myGeneration: myGeneration,
                                taskCancelFlag: taskCancelledFlag,
                                emitter: emitter,
                                emitMark: onWordMark != nil ? emitMonotonicWordMark : nil
                            )
                            previousWasMathSymbol = false

                        case let .englishLetters(letters, trailingPauseMs):
                            if segmentIndex > 0, case .chinese = speechSegments[segmentIndex - 1] {
                                emitter.appendSilence(milliseconds: Self.letterBoundaryPauseMs)
                            }
                            for (idx, letterUnit) in letters.enumerated() {
                                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                                    throw LocalVoiceError.cancelled
                                }
                                // 不同字母逐个分开，重叠点名如 CC₁ 额外停顿。
                                if idx > 0 {
                                    let prevLetter = letters[idx - 1].uppercaseLetter
                                    let gapMs = (prevLetter == letterUnit.uppercaseLetter)
                                        ? Self.repeatedInterLetterPauseMs
                                        : Self.distinctInterLetterPauseMs
                                    emitter.appendSilence(milliseconds: gapMs)
                                }
                                var letterPCM: [Float]
                                if let cached = letterBank[letterUnit.uppercaseLetter], !cached.isEmpty {
                                    letterPCM = cached
                                } else if let enVoice = companionVoice {
                                    letterPCM = self.synthesizeEnglishCarrierPhraseOnQueue(
                                        model: model,
                                        englishVoice: enVoice,
                                        targetText: Self.letterNames[letterUnit.uppercaseLetter] ?? String(letterUnit.uppercaseLetter),
                                        myGeneration: myGeneration,
                                        taskCancelFlag: taskCancelledFlag
                                    )
                                } else {
                                    letterPCM = []
                                }
                                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                                    throw LocalVoiceError.cancelled
                                }
                                guard !letterPCM.isEmpty else {
                                    throw LocalVoiceError.synthesisFailed("无法合成字母 \(letterUnit.uppercaseLetter)。")
                                }
                                let softened = Self.softenEnglishTimbre(letterPCM, sampleRate: Self.outputSampleRate)
                                let scaled = emitter.scaleEnglishToReferenceRMS(softened)
                                let segStart = emitter.append(samples: scaled, isEnglish: true)
                                let segEnd = emitter.currentEndSeconds
                                emitMonotonicWordMark(
                                    utf16Location: batch.rawUTF16Offset + letterUnit.rawUTF16Range.location,
                                    utf16Length: letterUnit.rawUTF16Range.length,
                                    startSeconds: segStart,
                                    endSeconds: segEnd
                                )
                            }
                            if trailingPauseMs > 0 {
                                emitter.appendSilence(milliseconds: trailingPauseMs)
                            } else if segmentIndex + 1 < speechSegments.count, case .chinese = speechSegments[segmentIndex + 1] {
                                emitter.appendSilence(milliseconds: Self.letterBoundaryPauseMs)
                            }
                            // 仅当字母紧邻后续中文（无逗号/句号等标点停顿）时才向下一中文段传递数学符号前导标记
                            previousWasMathSymbol = (trailingPauseMs == 0)

                        case let .chineseDigits(digits, leadingPauseMs, trailingPauseMs):
                            if leadingPauseMs > 0 {
                                emitter.appendSilence(milliseconds: leadingPauseMs)
                            }
                            for (idx, digitUnit) in digits.enumerated() {
                                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                                    throw LocalVoiceError.cancelled
                                }
                                if idx > 0 {
                                    emitter.appendSilence(milliseconds: Self.interDigitPauseMs)
                                }
                                var digitPCM: [Float]
                                if let cached = digitBank[digitUnit.digit], !cached.isEmpty {
                                    digitPCM = cached
                                } else {
                                    digitPCM = self.synthesizeChineseDigitCarrierSyncOnQueue(
                                        model: model,
                                        chineseVoice: zhVoice,
                                        spokenChineseDigit: digitUnit.spokenChinese
                                    )
                                }
                                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                                    throw LocalVoiceError.cancelled
                                }
                                guard !digitPCM.isEmpty else { continue }
                                let segStart = emitter.append(samples: digitPCM, isEnglish: false)
                                let segEnd = emitter.currentEndSeconds
                                emitMonotonicWordMark(
                                    utf16Location: batch.rawUTF16Offset + digitUnit.rawUTF16Range.location,
                                    utf16Length: digitUnit.rawUTF16Range.length,
                                    startSeconds: segStart,
                                    endSeconds: segEnd
                                )
                            }
                            if trailingPauseMs > 0 {
                                emitter.appendSilence(milliseconds: trailingPauseMs)
                            }
                            // 仅当数字直连中文正文（无标点停顿，trailingPauseMs ≤ 30ms 柔和收口）时才视为紧随数学符号
                            previousWasMathSymbol = (trailingPauseMs <= NeuTTSMathSpeechNormalizer.digitToChinesePauseMs)

                        case let .englishPhrase(phrase, rawRange, trailingPauseMs):
                            guard let enVoice = companionVoice ?? (try? self.ensureEnglishCompanionVoiceLoadedOnQueue(model: model, primaryVoiceID: effectiveVoiceID)) else {
                                continue
                            }
                            let phrasePCM = self.synthesizeEnglishCarrierPhraseOnQueue(
                                model: model,
                                englishVoice: enVoice,
                                targetText: phrase,
                                myGeneration: myGeneration,
                                taskCancelFlag: taskCancelledFlag
                            )
                            if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                                throw LocalVoiceError.cancelled
                            }
                            if !phrasePCM.isEmpty {
                                let softened = Self.softenEnglishTimbre(phrasePCM, sampleRate: Self.outputSampleRate)
                                let scaled = emitter.scaleEnglishToReferenceRMS(softened)
                                let segStart = emitter.append(samples: scaled, isEnglish: true)
                                let segEnd = emitter.currentEndSeconds
                                emitMonotonicWordMark(
                                    utf16Location: batch.rawUTF16Offset + rawRange.location,
                                    utf16Length: rawRange.length,
                                    startSeconds: segStart,
                                    endSeconds: segEnd
                                )
                            }
                            if trailingPauseMs > 0 {
                                emitter.appendSilence(milliseconds: trailingPauseMs)
                            }
                            // 英文专词（如 iPad / Swift）绝非数学变量，恒置 false 防后续“为/行”误判
                            previousWasMathSymbol = false
                        }
                    }
                }

                if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                    throw LocalVoiceError.cancelled
                }
                emitter.flushFinal()
            }
        } onCancel: {
            taskCancelledFlag.cancel()
            self.cancelCurrentSynthesis()
        }
        #else
        throw LocalVoiceError.runtimeUnavailable("当前平台不支持原生 NeuTTS 推理（例如 Mac Catalyst）。")
        #endif
    }

    public func synthesizeCompletePCM24k(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double
    ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int) {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var pcm = Data()
            var marks: [LocalTTSWordMark] = []
            var sampleRate: Int = NeuTTSLocalEngine.outputSampleRate

            func appendChunk(_ chunk: LocalTTSAudioChunk) {
                lock.lock()
                pcm.append(chunk.pcm16Data)
                sampleRate = chunk.sampleRate
                lock.unlock()
            }

            func appendMark(_ mark: LocalTTSWordMark) {
                lock.lock()
                marks.append(mark)
                lock.unlock()
            }

            func snapshot() -> (Data, [LocalTTSWordMark], Int) {
                lock.lock()
                defer { lock.unlock() }
                return (pcm, marks, sampleRate)
            }
        }

        let collector = Collector()
        try await synthesizeStream(
            text: text,
            voiceID: voiceID,
            language: language,
            speechRate: speechRate,
            onWordMark: { mark in
                collector.appendMark(mark)
            },
            onPCM24kChunk: { chunk in
                collector.appendChunk(chunk)
            }
        )
        return collector.snapshot()
    }

    // MARK: - 纯函数长文本安全切批（规避 600 无空格字符限制，严格保留原 UTF-16 偏移）

    public struct TextBatch: Equatable, Sendable {
        public let rawSlice: String
        public let rawUTF16Offset: Int
    }

    public static func splitIntoSafeBatches(rawText: String, maxChars: Int = maxBatchCharacters) -> [TextBatch] {
        let limit = max(32, maxChars)
        guard !rawText.isEmpty else { return [] }
        let chars = Array(rawText)
        if chars.count <= limit {
            return [TextBatch(rawSlice: rawText, rawUTF16Offset: 0)]
        }

        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(chars.count + 1)
        var acc = 0
        for ch in chars {
            utf16Offsets.append(acc)
            acc += String(ch).utf16.count
        }
        utf16Offsets.append(acc)

        let strongDelims = Set("。！？!?；;\n")
        let softDelims = Set("，,、：:")

        var result: [TextBatch] = []
        var cursor = 0
        while cursor < chars.count {
            let remaining = chars.count - cursor
            if remaining <= limit {
                let slice = String(chars[cursor..<chars.count])
                result.append(TextBatch(rawSlice: slice, rawUTF16Offset: utf16Offsets[cursor]))
                break
            }

            let targetEnd = cursor + limit
            var cut = -1
            let searchFloor = cursor + max(16, limit / 2)
            for idx in stride(from: targetEnd - 1, through: searchFloor, by: -1) {
                if strongDelims.contains(chars[idx]) {
                    cut = idx + 1
                    break
                }
            }
            if cut < 0 {
                for idx in stride(from: targetEnd - 1, through: searchFloor, by: -1) {
                    if softDelims.contains(chars[idx]) {
                        cut = idx + 1
                        break
                    }
                }
            }
            if cut < 0 {
                cut = targetEnd
                while cut > searchFloor && isProtectedTokenInterior(chars: chars, cutIndex: cut) {
                    cut -= 1
                }
            }
            if cut <= cursor { cut = targetEnd }

            let slice = String(chars[cursor..<cut])
            result.append(TextBatch(rawSlice: slice, rawUTF16Offset: utf16Offsets[cursor]))
            cursor = cut
        }
        return result
    }

    private static func isProtectedTokenInterior(chars: [Character], cutIndex: Int) -> Bool {
        guard cutIndex > 0, cutIndex < chars.count else { return false }
        let left = chars[cutIndex - 1]
        let right = chars[cutIndex]
        let leftIsASCIIAtom = left.isASCII && (left.isLetter || left.isNumber || left == "(" || left == "_" || left == "^")
        let rightIsASCIIAtom = right.isASCII && (right.isLetter || right.isNumber || right == ")" || right == "'" || right == ".")
        return leftIsASCIIAtom && rightIsASCIIAtom
    }

    // MARK: - 内部配置解析与 C API 桥接

    private func resolveRuntimeConfig() async -> ResolvedRuntimeConfig {
        if let overrideDir = overrideModelDirectoryURL {
            return ResolvedRuntimeConfig(
                modelDirectory: overrideDir,
                enableANE: overrideANEAcceleration ?? false,
                enableMathNormalization: overrideMathNormalization ?? true,
                defaultVoiceID: overrideDefaultVoiceID ?? LocalTTSVoicePreset.defaultVoiceID
            )
        }

        let capturedModelStore = injectedModelStore
        let capturedSettingsStore = injectedSettingsStore
        let overrideANE = overrideANEAcceleration
        let overrideMath = overrideMathNormalization
        let overrideVoice = overrideDefaultVoiceID

        return await MainActor.run {
            let store = capturedModelStore ?? LocalVoiceModelStore.shared
            let settings = capturedSettingsStore ?? UnifiedAIServiceStore.shared
            let localBinding = settings.bindings.localVoice
            let installedDir = store.installedDirectoryIfReady(for: .neuTTSMiniCore)
            return ResolvedRuntimeConfig(
                modelDirectory: installedDir,
                enableANE: overrideANE ?? localBinding.enableNeuTTSANEAcceleration,
                enableMathNormalization: overrideMath ?? localBinding.enableMathLetterSpeechNormalization,
                defaultVoiceID: overrideVoice ?? localBinding.preferredNeuTTSVoiceID
            )
        }
    }

    private func resolveSyncModelDirectoryFallback() -> URL? {
        if let overrideModelDirectoryURL { return overrideModelDirectoryURL }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let candidate = appSupport
            .appendingPathComponent("InkBridge/Models", isDirectory: true)
            .appendingPathComponent(LocalVoiceModelID.neuTTSMiniCore.storageSubdirectory, isDirectory: true)
        return Self.coreModelFilesExist(in: candidate) ? candidate : nil
    }

    private static func coreModelFilesExist(in directory: URL) -> Bool {
        let fm = FileManager.default
        let backbone = directory.appendingPathComponent("neutts-backbone-q8_0.gguf").path
        let decoder = directory.appendingPathComponent("neutts-decoder-q8_0.gguf").path
        return fm.fileExists(atPath: backbone) && fm.fileExists(atPath: decoder)
    }

    private static func normalizedVoiceID(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed.hasPrefix("neutts:") {
            let key = String(trimmed.dropFirst("neutts:".count))
            return key.isEmpty ? "lin" : key
        }
        if ["lin", "jun", "wei"].contains(trimmed) {
            return trimmed
        }
        return "lin"
    }

    private static func effectiveSynthesisLanguage(requestedLanguage: String, voiceID: String) -> String {
        if ["lin", "jun", "wei"].contains(voiceID) {
            return "zh"
        }
        let lower = requestedLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("zh") || lower.isEmpty { return "zh" }
        if lower.hasPrefix("en") { return "en" }
        return "zh"
    }

    private func isGenerationCancelled(_ expectedGeneration: UInt64) -> Bool {
        controlLock.withLock { cancelGeneration != expectedGeneration }
    }

    private func runOnEngineQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            engineQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runOnEngineQueueNoThrow(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            engineQueue.async {
                work()
                continuation.resume()
            }
        }
    }

    private func unloadNativeHandlesOnQueue() {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        cachedLetterBanks.removeAll(keepingCapacity: false)
        cachedDigitBanks.removeAll(keepingCapacity: false)
        for voicePtr in cachedVoicePointers.values {
            neutts_voice_close(voicePtr)
        }
        cachedVoicePointers.removeAll(keepingCapacity: false)
        if let modelPointer {
            neutts_model_close(modelPointer)
            self.modelPointer = nil
        }
        #endif
        loadedModelDirectory = nil
        loadedWithANE = false
    }

    #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
    private func ensureModelLoadedOnQueue(directory: URL, enableANE: Bool) throws -> OpaquePointer {
        #if targetEnvironment(simulator)
        let effectiveANE = false
        #else
        let effectiveANE = enableANE
        #endif

        if let existing = modelPointer,
           loadedModelDirectory == directory,
           loadedWithANE == effectiveANE {
            return existing
        }

        unloadNativeHandlesOnQueue()

        guard let dataLocation = NeuTTSDataBundleLocator.locate() else {
            throw LocalVoiceError.runtimeUnavailable("未能在 NeuTTS.framework 中定位 neutts-data/zh_g2p.bin。")
        }

        let backbonePath = directory.appendingPathComponent("neutts-backbone-q8_0.gguf").path
        let decoderPath = directory.appendingPathComponent("neutts-decoder-q8_0.gguf").path

        var options = neutts_options_default()
        options.telemetry = 0
        #if targetEnvironment(simulator)
        options.neural_engine = Int32(NEUTTS_NEURAL_ENGINE_OFF.rawValue)
        #else
        options.neural_engine = effectiveANE
            ? Int32(NEUTTS_NEURAL_ENGINE_BACKGROUND.rawValue)
            : Int32(NEUTTS_NEURAL_ENGINE_OFF.rawValue)
        #endif

        var openedModel: OpaquePointer?
        let status: neutts_status = dataLocation.dataDirectoryPath.withCString { cDataDir in
            options.data_dir = cDataDir
            return neutts_model_open(backbonePath, decoderPath, &options, &openedModel)
        }
        guard status == NEUTTS_OK, let validModel = openedModel else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw LocalVoiceError.synthesisFailed("打开 NeuTTS 模型失败：\(err) (status=\(status.rawValue))")
        }

        self.modelPointer = validModel
        self.loadedModelDirectory = directory
        self.loadedWithANE = effectiveANE
        return validModel
    }

    private func ensureVoiceLoadedOnQueue(model: OpaquePointer, requestedVoiceID: String) throws -> OpaquePointer {
        let key = Self.normalizedVoiceID(requestedVoiceID)
        if let cached = cachedVoicePointers[key] {
            return cached
        }

        let bundledVoice = NeuTTSBundledVoices.voice(id: key) ?? NeuTTSBundledVoices.defaultVoice
        guard let voicePath = bundledVoice.filePath else {
            throw LocalVoiceError.runtimeUnavailable("未能在 NeuTTSRuntime 资源包中找到内置音色 \(bundledVoice.fileName)。")
        }

        var openedVoice: OpaquePointer?
        let status = neutts_voice_open(
            model,
            voicePath,
            bundledVoice.transcript,
            bundledVoice.language,
            &openedVoice
        )
        guard status == NEUTTS_OK, let validVoice = openedVoice else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw LocalVoiceError.synthesisFailed("加载预置音色 \(bundledVoice.id) 失败：\(err) (status=\(status.rawValue))")
        }

        cachedVoicePointers[key] = validVoice
        return validVoice
    }

    /// 加载主中文音色对应的同音色纯英文伴侣 `.mtv`（`lin_en`/`jun_en`/`wei_en`，`language = "en"`）。
    private func ensureEnglishCompanionVoiceLoadedOnQueue(model: OpaquePointer, primaryVoiceID: String) throws -> OpaquePointer {
        let primaryKey = Self.normalizedVoiceID(primaryVoiceID)
        let companion = NeuTTSBundledVoices.englishCompanionVoice(forVoiceID: primaryKey) ?? NeuTTSBundledVoices.linEnglish
        if let cached = cachedVoicePointers[companion.id] {
            return cached
        }
        guard let voicePath = companion.filePath else {
            throw LocalVoiceError.runtimeUnavailable("未能在 NeuTTSRuntime 资源包中找到同音色英文伴侣 \(companion.fileName)。")
        }

        var openedVoice: OpaquePointer?
        let status = neutts_voice_open(
            model,
            voicePath,
            companion.transcript,
            companion.language,
            &openedVoice
        )
        guard status == NEUTTS_OK, let validVoice = openedVoice else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw LocalVoiceError.synthesisFailed("加载同音色英文伴侣 \(companion.id) 失败：\(err) (status=\(status.rawValue))")
        }

        cachedVoicePointers[companion.id] = validVoice
        return validVoice
    }

    /// 只缓存词名及边界都可信的字母。缺失的词标不能让后续整排字母错位。
    private func ensureLetterBankOnQueue(model: OpaquePointer, primaryVoiceID: String) throws -> [Character: [Float]] {
        let primaryKey = Self.normalizedVoiceID(primaryVoiceID)
        if let cached = cachedLetterBanks[primaryKey], cached.count == 26 {
            return cached
        }

        let enVoice = try ensureEnglishCompanionVoiceLoadedOnQueue(model: model, primaryVoiceID: primaryKey)
        var audioPtr: OpaquePointer?
        let status: neutts_status = Self.letterBankPrompt.withCString { cText in
            "en".withCString { cLang in
                neutts_synthesize(model, enVoice, cText, cLang, Self.letterBankSeed, &audioPtr)
            }
        }
        guard status == NEUTTS_OK, let audio = audioPtr else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw LocalVoiceError.synthesisFailed("构建 26 字母零延迟库失败：\(err) (status=\(status.rawValue))")
        }
        defer { neutts_audio_free(audio) }

        var sampleCount: Int = 0
        guard let rawSamples = neutts_audio_samples(audio, &sampleCount), sampleCount > 0 else {
            throw LocalVoiceError.synthesisFailed("26 字母库合成输出为空。")
        }
        let pcm = Self.sanitizeFloats(rawSamples, count: sampleCount)
        let wordCount = Int(neutts_audio_word_count(audio))
        var words: [(start: Double, end: Double)] = []
        var labels: [String] = []
        for idx in 0..<wordCount {
            var label: UnsafePointer<CChar>?
            var a: Double = 0
            var b: Double = 0
            if neutts_audio_word(audio, Int32(idx), &label, &a, &b) == NEUTTS_OK,
               let label, a.isFinite, b.isFinite, a >= 0, b > a {
                words.append((a, b))
                labels.append(String(cString: label).trimmingCharacters(in: .punctuationCharacters).lowercased())
            }
        }

        var bank: [Character: [Float]] = [:]
        bank.reserveCapacity(26)
        for letter in Self.alphabet {
            let name = Self.letterNames[letter] ?? String(letter)
            if let i = labels.firstIndex(of: name.lowercased()), i > 0, i + 1 < words.count,
               words[i].end - words[i].start >= 0.15 {
                let cropped = Self.cropWordSpan(
                    pcm: pcm,
                    words: words,
                    firstIndex: i,
                    lastIndex: i,
                    prePadMs: 35.0,
                    postPadMs: 65.0
                )
                if cropped.count >= Self.outputSampleRate * 15 / 100, Self.computeRMS(cropped) > 0.0028 {
                    bank[letter] = cropped
                    continue
                }
            }
            let fallback = synthesizeEnglishCarrierPhraseSyncOnQueue(
                model: model,
                englishVoice: enVoice,
                targetText: name
            )
            if !fallback.isEmpty {
                bank[letter] = fallback
            }
        }

        cachedLetterBanks[primaryKey] = bank
        return bank
    }

    /// 单次合成 `"开始，零，一，二，三，四，五，六，七，八，九，结束。"` 并按拼音词标裁出 0~9 中文单数字稳态零延迟库。
    private func ensureChineseDigitBankOnQueue(model: OpaquePointer, primaryVoiceID: String) throws -> [Character: [Float]] {
        let primaryKey = Self.normalizedVoiceID(primaryVoiceID)
        if let cached = cachedDigitBanks[primaryKey], cached.count == 10 {
            return cached
        }

        let zhVoice = try ensureVoiceLoadedOnQueue(model: model, requestedVoiceID: primaryKey)
        var audioPtr: OpaquePointer?
        let status: neutts_status = Self.digitBankPrompt.withCString { cText in
            "zh".withCString { cLang in
                neutts_synthesize(model, zhVoice, cText, cLang, Self.letterBankSeed, &audioPtr)
            }
        }
        guard status == NEUTTS_OK, let audio = audioPtr else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw LocalVoiceError.synthesisFailed("构建 0~9 中文单数字稳态库失败：\(err) (status=\(status.rawValue))")
        }
        defer { neutts_audio_free(audio) }

        var sampleCount: Int = 0
        guard let rawSamples = neutts_audio_samples(audio, &sampleCount), sampleCount > 0 else {
            throw LocalVoiceError.synthesisFailed("0~9 中文单数字库合成输出为空。")
        }
        let pcm = Self.sanitizeFloats(rawSamples, count: sampleCount)
        let wordCount = Int(neutts_audio_word_count(audio))
        var words: [(start: Double, end: Double)] = []
        var wordLabels: [String] = []
        words.reserveCapacity(wordCount)
        wordLabels.reserveCapacity(wordCount)
        for idx in 0..<wordCount {
            var txtPtr: UnsafePointer<CChar>?
            var a: Double = 0
            var b: Double = 0
            if neutts_audio_word(audio, Int32(idx), &txtPtr, &a, &b) == NEUTTS_OK {
                words.append((a, b))
                let rawLabel = txtPtr.map { String(cString: $0) } ?? ""
                let cleanLabel = rawLabel.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
                wordLabels.append(cleanLabel)
            }
        }

        var bank: [Character: [Float]] = [:]
        bank.reserveCapacity(10)
        // 按词标拼音文本精确有序定位（兼容内置三音色及其他任意音色）
        var searchCursor = min(2, words.count)
        let minSteadySamples = (150 * Self.outputSampleRate) / 1000
        for spec in Self.digitBankSpecs {
            var matchedIndex: Int? = nil
            if searchCursor < wordLabels.count {
                for idx in searchCursor..<wordLabels.count {
                    if wordLabels[idx] == spec.pinyin {
                        matchedIndex = idx
                        searchCursor = idx + 1
                        break
                    }
                }
            }
            if let idx = matchedIndex {
                let cropped = Self.cropWordSpan(
                    pcm: pcm,
                    words: words,
                    firstIndex: idx,
                    lastIndex: idx,
                    prePadMs: 18.0,
                    postPadMs: 42.0
                )
                if cropped.count >= minSteadySamples {
                    bank[spec.digit] = cropped
                }
            }
        }

        // 若极少数音色某个数字过短或缺失，用稳态载体句单字补齐
        for spec in Self.digitBankSpecs where bank[spec.digit] == nil {
            let fallback = synthesizeChineseDigitCarrierSyncOnQueue(
                model: model,
                chineseVoice: zhVoice,
                spokenChineseDigit: spec.chinese
            )
            if !fallback.isEmpty {
                bank[spec.digit] = fallback
            }
        }

        cachedDigitBanks[primaryKey] = bank
        return bank
    }

    private func synthesizeChineseDigitCarrierSyncOnQueue(
        model: OpaquePointer,
        chineseVoice: OpaquePointer,
        spokenChineseDigit: String
    ) -> [Float] {
        let prompt = "数字，\(spokenChineseDigit)，结束。"
        var audioPtr: OpaquePointer?
        let status: neutts_status = prompt.withCString { cText in
            "zh".withCString { cLang in
                neutts_synthesize(model, chineseVoice, cText, cLang, Self.letterBankSeed, &audioPtr)
            }
        }
        guard status == NEUTTS_OK, let audio = audioPtr else { return [] }
        defer { neutts_audio_free(audio) }
        var sampleCount: Int = 0
        guard let rawSamples = neutts_audio_samples(audio, &sampleCount), sampleCount > 0 else { return [] }
        let pcm = Self.sanitizeFloats(rawSamples, count: sampleCount)
        let wc = Int(neutts_audio_word_count(audio))
        var words: [(start: Double, end: Double)] = []
        words.reserveCapacity(wc)
        for i in 0..<wc {
            var a: Double = 0
            var b: Double = 0
            if neutts_audio_word(audio, Int32(i), nil, &a, &b) == NEUTTS_OK {
                words.append((a, b))
            }
        }
        // "数(0) 字(1) <digit>(2) 结(3) 束(4)"
        if words.count >= 5 {
            let cropped = Self.cropWordSpan(
                pcm: pcm,
                words: words,
                firstIndex: 2,
                lastIndex: words.count - 3,
                prePadMs: 18.0,
                postPadMs: 42.0
            )
            if !cropped.isEmpty { return cropped }
        }
        return Self.trimSilence(pcm: pcm, leadKeepMs: 12, trailKeepMs: 24).trimmed
    }

    /// 用同音色英文伴侣 `.mtv` 合成单个英文短语/专词（以 `"Point <target>, next."` 保持平直中句韵律并按词标精准裁剪）。
    private func synthesizeEnglishCarrierPhraseOnQueue(
        model: OpaquePointer,
        englishVoice: OpaquePointer,
        targetText: String,
        myGeneration: UInt64,
        taskCancelFlag: AtomicCancelFlag
    ) -> [Float] {
        let cleaned = targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let prompt = "Point \(cleaned), next."

        let collector = SegmentPCMCollector(
            engine: self,
            generation: myGeneration,
            taskCancelFlag: taskCancelFlag
        )
        var audioPtr: OpaquePointer?
        var streamOpts = neutts_stream_options_default()
        streamOpts.sentences = 0

        let status: neutts_status = prompt.withCString { cText in
            "en".withCString { cLang in
                let userPtr = Unmanaged.passUnretained(collector).toOpaque()
                return neutts_synthesize_stream_ex(
                    model,
                    englishVoice,
                    cText,
                    cLang,
                    Self.letterBankSeed,
                    &streamOpts,
                    Self.cCollectAudioCallback,
                    nil,
                    nil,
                    userPtr,
                    &audioPtr
                )
            }
        }
        defer {
            if let audioPtr { neutts_audio_free(audioPtr) }
        }
        guard !collector.didCancelEarly, status == NEUTTS_OK, let audio = audioPtr else {
            return []
        }

        var sampleCount: Int = 0
        guard let rawSamples = neutts_audio_samples(audio, &sampleCount), sampleCount > 0 else {
            return []
        }
        let pcm = Self.sanitizeFloats(rawSamples, count: sampleCount)
        let wc = Int(neutts_audio_word_count(audio))
        var words: [(start: Double, end: Double)] = []
        words.reserveCapacity(wc)
        for i in 0..<wc {
            var a: Double = 0
            var b: Double = 0
            if neutts_audio_word(audio, Int32(i), nil, &a, &b) == NEUTTS_OK {
                words.append((a, b))
            }
        }
        if words.count >= 3 {
            return Self.cropWordSpan(
                pcm: pcm,
                words: words,
                firstIndex: 1,
                lastIndex: words.count - 2,
                prePadMs: 16.0,
                postPadMs: 40.0
            )
        }
        // 载体句的词标不足时不能把前后的 Point / next 也念出来。
        return []
    }

    private func synthesizeEnglishCarrierPhraseSyncOnQueue(
        model: OpaquePointer,
        englishVoice: OpaquePointer,
        targetText: String
    ) -> [Float] {
        let prompt = "Point \(targetText), next."
        var audioPtr: OpaquePointer?
        let status: neutts_status = prompt.withCString { cText in
            "en".withCString { cLang in
                neutts_synthesize(model, englishVoice, cText, cLang, Self.letterBankSeed, &audioPtr)
            }
        }
        guard status == NEUTTS_OK, let audio = audioPtr else { return [] }
        defer { neutts_audio_free(audio) }
        var sampleCount: Int = 0
        guard let rawSamples = neutts_audio_samples(audio, &sampleCount), sampleCount > 0 else { return [] }
        let pcm = Self.sanitizeFloats(rawSamples, count: sampleCount)
        let wc = Int(neutts_audio_word_count(audio))
        var words: [(start: Double, end: Double)] = []
        for i in 0..<wc {
            var a: Double = 0
            var b: Double = 0
            if neutts_audio_word(audio, Int32(i), nil, &a, &b) == NEUTTS_OK {
                words.append((a, b))
            }
        }
        if words.count >= 3 {
            return Self.cropWordSpan(pcm: pcm, words: words, firstIndex: 1, lastIndex: words.count - 2, prePadMs: 16.0, postPadMs: 40.0)
        }
        return []
    }

    /// 纯中文单段直出流式合成（零额外缓冲延迟；仅在最后一步送入原生引擎前执行 1:1 等长多音字纠音）。
    private func synthesizeDirectChineseBatchOnQueue(
        model: OpaquePointer,
        voice: OpaquePointer,
        spoken: String,
        language: String,
        mappingSegments: [LessonTextMappingSegment],
        rawBatchUTF16Offset: Int,
        applyPolyphoneLexicon: Bool,
        myGeneration: UInt64,
        taskCancelFlag: AtomicCancelFlag,
        emitter: StreamingCrossfadeEmitter,
        emitMark: ((Int, Int, Double, Double) -> Void)?
    ) throws {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let synthesisText = (applyPolyphoneLexicon && language == "zh")
            ? NeuTTSPolyphoneLexicon.applyForNeuTTS(trimmed, precededByMathSymbol: false)
            : trimmed

        // 先将之前可能残留的跨批 tail 刷新出来，保证时间起点精确
        emitter.flushFinal()
        let baseTimeOffset = emitter.currentEndSeconds

        let bridge = DirectStreamBridgeContext(
            engine: self,
            generation: myGeneration,
            taskCancelFlag: taskCancelFlag,
            fullSpokenText: spoken,
            spokenTextTrimmed: trimmed,
            spokenTextSubmitted: synthesisText,
            mappingSegments: mappingSegments,
            rawBatchUTF16Offset: rawBatchUTF16Offset,
            timeOffsetSeconds: baseTimeOffset,
            emitter: emitter,
            emitMark: emitMark
        )

        var streamOpts = neutts_stream_options_default()
        streamOpts.sentences = 1

        let status: neutts_status = synthesisText.withCString { cText in
            language.withCString { cLang in
                let userPtr = Unmanaged.passUnretained(bridge).toOpaque()
                return neutts_synthesize_stream_ex(
                    model,
                    voice,
                    cText,
                    cLang,
                    0,
                    &streamOpts,
                    Self.cDirectAudioCallback,
                    emitMark != nil ? Self.cDirectSourcesCallback : nil,
                    emitMark != nil ? Self.cDirectWordCallback : nil,
                    userPtr,
                    nil
                )
            }
        }

        if bridge.didCancelEarly || isGenerationCancelled(myGeneration) || taskCancelFlag.isCancelled {
            throw LocalVoiceError.cancelled
        }

        if status != NEUTTS_OK {
            let msg = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            if status == NEUTTS_ERR_INVALID_ARG && msg.lowercased().contains("nothing to say") {
                return
            }
            throw LocalVoiceError.synthesisFailed("\(msg) (status=\(status.rawValue))")
        }
    }

    /// 中英混排中的中文子句合成：最后一步执行 1:1 等长多音字纠音 → 收集短段 PCM → `-38 dB` 温和修剪首尾死静音 → 更新中文参考 RMS → 18ms 余弦拼接吐出 + 精确回映词标。
    private func synthesizeMixedChineseSegmentOnQueue(
        model: OpaquePointer,
        voice: OpaquePointer,
        spoken: String,
        mappingSegments: [LessonTextMappingSegment],
        rawBatchUTF16Offset: Int,
        precededByMathSymbol: Bool,
        myGeneration: UInt64,
        taskCancelFlag: AtomicCancelFlag,
        emitter: StreamingCrossfadeEmitter,
        emitMark: ((Int, Int, Double, Double) -> Void)?
    ) throws {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let synthesisText = NeuTTSPolyphoneLexicon.applyForNeuTTS(
            trimmed,
            precededByMathSymbol: precededByMathSymbol
        )

        let bridge = BufferedChineseBridgeContext(
            engine: self,
            generation: myGeneration,
            taskCancelFlag: taskCancelFlag,
            fullSpokenText: spoken,
            spokenTextTrimmed: trimmed,
            spokenTextSubmitted: synthesisText,
            mappingSegments: mappingSegments,
            rawBatchUTF16Offset: rawBatchUTF16Offset
        )

        var streamOpts = neutts_stream_options_default()
        streamOpts.sentences = 1

        let status: neutts_status = synthesisText.withCString { cText in
            "zh".withCString { cLang in
                let userPtr = Unmanaged.passUnretained(bridge).toOpaque()
                return neutts_synthesize_stream_ex(
                    model,
                    voice,
                    cText,
                    cLang,
                    Self.letterBankSeed,
                    &streamOpts,
                    Self.cBufferedAudioCallback,
                    emitMark != nil ? Self.cBufferedSourcesCallback : nil,
                    emitMark != nil ? Self.cBufferedWordCallback : nil,
                    userPtr,
                    nil
                )
            }
        }

        if bridge.didCancelEarly || isGenerationCancelled(myGeneration) || taskCancelFlag.isCancelled {
            throw LocalVoiceError.cancelled
        }

        if status != NEUTTS_OK {
            let msg = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            if status == NEUTTS_ERR_INVALID_ARG && msg.lowercased().contains("nothing to say") {
                return
            }
            throw LocalVoiceError.synthesisFailed("\(msg) (status=\(status.rawValue))")
        }

        guard !bridge.pcmBuffer.isEmpty else { return }
        let trimResult = Self.trimSilence(pcm: bridge.pcmBuffer, leadKeepMs: 12, trailKeepMs: 16)
        guard !trimResult.trimmed.isEmpty else { return }

        let segStartSeconds = emitter.append(samples: trimResult.trimmed, isEnglish: false)
        let trimmedLeadSeconds = Double(trimResult.leadTrimmedSamples) / Double(Self.outputSampleRate)

        if let emitMark {
            for w in bridge.collectedWords {
                let adjStart = max(segStartSeconds, segStartSeconds + w.startSeconds - trimmedLeadSeconds)
                let adjEnd = max(adjStart + 0.01, segStartSeconds + w.endSeconds - trimmedLeadSeconds)
                emitMark(w.rawStart, max(0, w.rawEnd - w.rawStart), adjStart, adjEnd)
            }
        }
    }

    // MARK: - DSP 音频处理辅助（-38 dB 清擦音保护裁剪 / 轻柔高频柔化去齿音 / 柔和 RMS 对齐 / 22ms 升余弦交叉淡变）

    /// 对英文伴侣合成片段执行轻柔高频柔化与去齿音滤波 + 柔和软限幅，
    /// 衰减 6~11kHz 金属电音毛刺，同时完整保留 2~5kHz 清擦音与字母辨识度，使中英同声道融合更温暖自然。
    public static func softenEnglishTimbre(_ samples: [Float], sampleRate: Int = outputSampleRate) -> [Float] {
        guard samples.count >= 4 else { return samples }
        let sr = Float(max(8_000, sampleRate))
        // 一阶低通温暖高频柔化棚（fc ≈ 4.6 kHz，仅 28% 湿声混入，约柔化高频刺耳齿音 2.5~3.5 dB）
        let cutoffHz: Float = 4_600.0
        let rc = 1.0 / (2.0 * Float.pi * cutoffHz)
        let dt = 1.0 / sr
        let alpha = dt / (rc + dt)
        let wetMix: Float = 0.28
        let dryMix: Float = 1.0 - wetMix

        var out = [Float](repeating: 0, count: samples.count)
        var lpState: Float = samples[0].isFinite ? samples[0] : 0
        for i in 0..<samples.count {
            let raw = samples[i].isFinite ? samples[i] : 0
            lpState += alpha * (raw - lpState)
            var blended = raw * dryMix + lpState * wetMix
            // 软拐点防削波饱和（> 0.88 平滑过渡至 ±0.96，杜绝硬限幅金属失真）
            let absVal = abs(blended)
            if absVal > 0.88 {
                let sign: Float = blended >= 0 ? 1.0 : -1.0
                let excess = (absVal - 0.88) / 0.12
                blended = sign * (0.88 + 0.08 * tanhf(excess))
            }
            out[i] = max(-0.96, min(0.96, blended))
        }
        return out
    }

    /// 公开纯函数 RMS 对齐工具（限幅 `0.82...1.15`），供单测与混排输出器共用。
    public static func alignEnglishRMS(_ samples: [Float], referenceChineseRMS: Float) -> [Float] {
        guard referenceChineseRMS > 0.005, !samples.isEmpty else { return samples }
        let curRMS = computeRMS(samples)
        guard curRMS > 0.005 else { return samples }
        let gain = max(englishRMSGainRange.lowerBound, min(englishRMSGainRange.upperBound, referenceChineseRMS / curRMS))
        guard abs(gain - 1.0) > 0.01 else { return samples }
        var out = samples
        for i in 0..<out.count {
            let scaled = out[i] * gain
            let absVal = abs(scaled)
            if absVal > 0.88 {
                let sign: Float = scaled >= 0 ? 1.0 : -1.0
                out[i] = sign * (0.88 + 0.08 * tanhf((absVal - 0.88) / 0.12))
            } else {
                out[i] = max(-0.96, min(0.96, scaled))
            }
        }
        return out
    }

    /// 生成极微弱的自然环境空气底噪桥接帧（约 -56 dB 相对参考电平，低通平滑），
    /// 彻底替代相邻片段之间的数字 `0.0` 真空硬切，使中英与连续字母过渡如同一轨连贯录音。
    public static func makeNaturalBridgeFloor(
        sampleCount: Int,
        referenceRMS: Float,
        seed: UInt64 = 0x5EED_CAFE_1234_5678
    ) -> [Float] {
        guard sampleCount > 0 else { return [] }
        let baseRMS = referenceRMS > 0.005 ? referenceRMS : 0.06
        // 目标振幅约为参考语音的 -56 dB（0.0016x），上限严格钳制 <= 0.00032，听感为自然空气底而零嘶声
        let targetAmp = min(0.00032, max(0.00008, baseRMS * 0.0016))
        var out = [Float](repeating: 0, count: sampleCount)
        var state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        var lp: Float = 0
        for i in 0..<sampleCount {
            // xorshift64* 确定性伪随机，零系统调用
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let rnd = state &* 0x2545_F491_4F6C_DD1D
            let unit = Float(Int64(bitPattern: rnd) >> 40) / Float(1 << 23) // [-1, 1]
            // 温和低通塑形，去除高频白噪感
            lp = lp * 0.82 + unit * 0.18
            out[i] = lp * targetAmp
        }
        return out
    }

    /// 升余弦边界交叉淡变纯函数（供输出器与单测共用验证无硬切跳变）。
    public static func raisedCosineCrossfade(tail: [Float], head: [Float], overlapSamples: Int) -> [Float] {
        let ov = min(max(0, overlapSamples), min(tail.count, head.count))
        guard ov > 0 else { return tail + head }
        let keepPrefix = tail.count - ov
        var combined: [Float] = []
        combined.reserveCapacity(tail.count + head.count - ov)
        if keepPrefix > 0 {
            combined.append(contentsOf: tail[0..<keepPrefix])
        }
        let denom = Float(max(1, ov - 1))
        for k in 0..<ov {
            let t = Float(k) / denom
            let wOut = 0.5 * (1.0 + cosf(Float.pi * t))
            let wIn = 1.0 - wOut
            combined.append(tail[keepPrefix + k] * wOut + head[k] * wIn)
        }
        if ov < head.count {
            combined.append(contentsOf: head[ov..<head.count])
        }
        return combined
    }

    private static func sanitizeFloats(_ ptr: UnsafePointer<Float>, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let s = ptr[i]
            out[i] = s.isFinite ? max(-1.0, min(1.0, s)) : 0.0
        }
        return out
    }

    private static func computeRMS(_ pcm: [Float], start: Int = 0, end: Int? = nil) -> Float {
        let a = max(0, start)
        let b = min(pcm.count, end ?? pcm.count)
        guard b > a else { return 0 }
        var sumSq: Double = 0
        for i in a..<b {
            let v = Double(pcm[i])
            sumSq += v * v
        }
        return Float(sqrt(sumSq / Double(b - a)))
    }

    /// 5ms 能量窗温和静音裁剪（`-38 dB` 相对阈值 + `0.0028` 下限，保护 `/f/ /s/ /x/` 清擦音不被削尾）。
    private static func trimSilence(
        pcm: [Float],
        leadKeepMs: Int,
        trailKeepMs: Int,
        threshRelDB: Float = -38.0,
        absFloor: Float = 0.0028
    ) -> (trimmed: [Float], leadTrimmedSamples: Int) {
        let win = 120 // 5ms @ 24kHz
        guard pcm.count >= win * 2 else { return (pcm, 0) }
        let nwin = pcm.count / win
        var env = [Float](repeating: 0, count: nwin)
        var peak: Float = 0
        for w in 0..<nwin {
            let r = computeRMS(pcm, start: w * win, end: (w + 1) * win)
            env[w] = r
            if r > peak { peak = r }
        }
        guard peak >= 1e-4 else { return (pcm, 0) }
        let thresh = max(absFloor, peak * powf(10.0, threshRelDB / 20.0))

        var firstW = 0
        while firstW < nwin && env[firstW] < thresh { firstW += 1 }
        var lastW = nwin
        while lastW > firstW && env[lastW - 1] < thresh { lastW -= 1 }
        guard firstW < lastW else { return (pcm, 0) }

        let leadSamples = (leadKeepMs * outputSampleRate) / 1000
        let trailSamples = (trailKeepMs * outputSampleRate) / 1000
        let start = max(0, firstW * win - leadSamples)
        let end = min(pcm.count, lastW * win + trailSamples)
        guard end > start else { return (pcm, 0) }
        return (Array(pcm[start..<end]), start)
    }

    private static func cropWordSpan(
        pcm: [Float],
        words: [(start: Double, end: Double)],
        firstIndex: Int,
        lastIndex: Int,
        prePadMs: Double,
        postPadMs: Double
    ) -> [Float] {
        guard !pcm.isEmpty, firstIndex >= 0, lastIndex < words.count, firstIndex <= lastIndex else {
            return []
        }
        let totalDur = Double(pcm.count) / Double(outputSampleRate)
        let t0 = words[firstIndex].start
        let t1 = words[lastIndex].end
        let minT0 = firstIndex > 0 ? (words[firstIndex - 1].end + 0.015) : 0.0
        let maxT1 = (lastIndex + 1 < words.count) ? (words[lastIndex + 1].start - 0.015) : totalDur
        var aSec = max(minT0, t0 - prePadMs / 1000.0)
        var bSec = min(maxT1, t1 + postPadMs / 1000.0)
        if bSec <= aSec {
            aSec = max(0.0, t0)
            bSec = min(totalDur, t1)
        }
        let a = min(pcm.count, max(0, Int((aSec * Double(outputSampleRate)).rounded())))
        let b = min(pcm.count, max(a, Int((bSec * Double(outputSampleRate)).rounded())))
        guard b > a else { return [] }
        let rawSlice = Array(pcm[a..<b])
        var trimmed = trimSilence(pcm: rawSlice, leadKeepMs: 12, trailKeepMs: 22).trimmed
        // 首尾 6ms 升余弦软边防裁剪爆音
        let edgeSamples = min((6 * outputSampleRate) / 1000, trimmed.count / 4)
        if edgeSamples > 1 {
            let denom = Float(edgeSamples - 1)
            for k in 0..<edgeSamples {
                let wIn = 0.5 * (1.0 - cosf(Float.pi * Float(k) / denom))
                trimmed[k] *= wIn
                trimmed[trimmed.count - 1 - k] *= wIn
            }
        }
        return trimmed
    }

    /// 流式 22ms 升余弦交叉淡变输出器（每段尾部保留 ≤22ms 缓冲，过渡段采用自然空气底噪桥接，彻底消除数字 0.0 硬切）。
    private final class StreamingCrossfadeEmitter {
        private let crossfadeSamples: Int
        private let sampleRate: Int
        private let onPCM24kChunk: @Sendable (LocalTTSAudioChunk) -> Void

        private var pendingTail: [Float] = []
        private var emittedSamples: Int = 0
        private var nextChunkIndex: Int = 0
        private var zhRMSSum: Double = 0
        private var zhRMSCount: Int = 0
        private var bridgeNoiseSeed: UInt64 = 0x5EED_CAFE_1234_5678

        var currentEndSeconds: Double {
            Double(emittedSamples + pendingTail.count) / Double(sampleRate)
        }

        private var referenceChineseRMS: Float {
            guard zhRMSCount > 0 else { return 0.06 }
            return Float(zhRMSSum / Double(zhRMSCount))
        }

        init(
            crossfadeSamples: Int,
            sampleRate: Int,
            onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
        ) {
            self.crossfadeSamples = max(1, crossfadeSamples)
            self.sampleRate = sampleRate
            self.onPCM24kChunk = onPCM24kChunk
        }

        /// 直接透传纯中文流式块（不留尾巴，确保纯中文零额外延迟）。
        func emitDirectStreamChunk(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            recordChineseRMSIfValid(samples)
            deliverToCallback(samples)
        }

        /// 将英文片段按邻近中文 RMS 柔和对齐响度（限幅 `0.82–1.15×`）。
        func scaleEnglishToReferenceRMS(_ samples: [Float]) -> [Float] {
            guard zhRMSCount > 0, !samples.isEmpty else { return samples }
            return NeuTTSLocalEngine.alignEnglishRMS(samples, referenceChineseRMS: referenceChineseRMS)
        }

        /// 追加一段音频：与上段尾部做 22ms 升余弦交叉淡变，立即吐出已确定部分并暂存末尾 ≤22ms。
        /// 返回本段在最终输出时间轴上的起始秒数。
        @discardableResult
        func append(samples: [Float], isEnglish: Bool) -> Double {
            guard !samples.isEmpty else { return currentEndSeconds }
            if !isEnglish {
                recordChineseRMSIfValid(samples)
            }

            let segmentStartSample: Int
            let combined: [Float]

            if pendingTail.isEmpty {
                segmentStartSample = emittedSamples
                combined = samples
            } else {
                let ov = min(crossfadeSamples, min(pendingTail.count, samples.count / 2))
                let keepPrefix = pendingTail.count - ov
                segmentStartSample = emittedSamples + keepPrefix
                combined = NeuTTSLocalEngine.raisedCosineCrossfade(
                    tail: pendingTail,
                    head: samples,
                    overlapSamples: ov
                )
                pendingTail.removeAll(keepingCapacity: true)
            }

            if combined.count > crossfadeSamples {
                let emitCount = combined.count - crossfadeSamples
                deliverToCallback(Array(combined[0..<emitCount]))
                pendingTail = Array(combined[emitCount..<combined.count])
            } else {
                pendingTail = combined
            }

            return Double(segmentStartSample) / Double(sampleRate)
        }

        /// 插入紧凑自然的过渡气口：与上段尾部做升余弦软淡入至极微弱自然空气底噪（绝不插入死寂数字 0.0 真空硬切），
        /// 并保留尾部桥接缓冲供下一段语音做 22ms 升余弦顺滑淡入。
        func appendSilence(milliseconds: Int) {
            guard milliseconds > 0 else { return }
            let bridgeSamples = (milliseconds * sampleRate) / 1000
            guard bridgeSamples > 0 else { return }

            bridgeNoiseSeed &+= 0x9E37_79B9_7F4A_7C15
            let floorBridge = NeuTTSLocalEngine.makeNaturalBridgeFloor(
                sampleCount: bridgeSamples,
                referenceRMS: referenceChineseRMS,
                seed: bridgeNoiseSeed
            )

            let combined: [Float]
            if pendingTail.isEmpty {
                combined = floorBridge
            } else {
                let fadeOutSamples = min(min((12 * sampleRate) / 1000, crossfadeSamples), min(pendingTail.count, floorBridge.count))
                combined = NeuTTSLocalEngine.raisedCosineCrossfade(
                    tail: pendingTail,
                    head: floorBridge,
                    overlapSamples: fadeOutSamples
                )
                pendingTail.removeAll(keepingCapacity: true)
            }

            let retainTail = min(crossfadeSamples, max((10 * sampleRate) / 1000, min(bridgeSamples, combined.count)))
            if combined.count > retainTail {
                let emitCount = combined.count - retainTail
                deliverToCallback(Array(combined[0..<emitCount]))
                pendingTail = Array(combined[emitCount..<combined.count])
            } else {
                pendingTail = combined
            }
        }

        func flushFinal() {
            guard !pendingTail.isEmpty else { return }
            let fade = min((8 * sampleRate) / 1000, pendingTail.count)
            if fade > 1 {
                let start = pendingTail.count - fade
                let denom = Float(fade - 1)
                for k in 0..<fade {
                    let w = 0.5 * (1.0 + cosf(Float.pi * Float(k) / denom))
                    pendingTail[start + k] *= w
                }
            }
            deliverToCallback(pendingTail)
            pendingTail.removeAll(keepingCapacity: true)
        }

        private func recordChineseRMSIfValid(_ samples: [Float]) {
            let r = NeuTTSLocalEngine.computeRMS(samples)
            if r > 0.005 {
                zhRMSSum += Double(r)
                zhRMSCount += 1
            }
        }

        private func deliverToCallback(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            let chunk = LocalTTSAudioChunk.fromFloat32(
                samples,
                sampleRate: sampleRate,
                chunkIndex: nextChunkIndex,
                retainFloat32: false
            )
            nextChunkIndex += 1
            emittedSamples += samples.count
            if !chunk.pcm16Data.isEmpty {
                onPCM24kChunk(chunk)
            }
        }
    }

    // MARK: - 静态 nonisolated C 回调桥接（Swift 6 严防 @MainActor 隔离断言闪退）

    private final class AtomicCancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private static func mapSourcesToRaw(
        fullSpokenText: String,
        spokenTextTrimmed: String,
        spokenTextSubmitted: String,
        mappingSegments: [LessonTextMappingSegment],
        rawBatchUTF16Offset: Int,
        count: Int,
        begins: UnsafePointer<Int>,
        ends: UnsafePointer<Int>
    ) -> [LessonUTF16Range] {
        let utf8View = spokenTextSubmitted.utf8
        let utf16View = spokenTextSubmitted.utf16
        let utf8Total = utf8View.count
        let leadingTrimUTF16: Int = {
            guard let range = fullSpokenText.range(of: spokenTextTrimmed) else { return 0 }
            return fullSpokenText.utf16.distance(from: fullSpokenText.startIndex, to: range.lowerBound)
        }()
        let dummyNormalized = NormalizedLessonSpeech(rawText: "", spokenText: fullSpokenText, segments: mappingSegments)

        var ranges: [LessonUTF16Range] = []
        ranges.reserveCapacity(count)
        for i in 0..<count {
            let bByte = min(max(0, begins[i]), utf8Total)
            let eByte = min(max(bByte, ends[i]), utf8Total)
            let startIdx = utf8View.index(utf8View.startIndex, offsetBy: bByte)
            let endIdx = utf8View.index(utf8View.startIndex, offsetBy: eByte)
            let sStart = utf16View.distance(from: utf16View.startIndex, to: startIdx) + leadingTrimUTF16
            let sEnd = utf16View.distance(from: utf16View.startIndex, to: endIdx) + leadingTrimUTF16

            if mappingSegments.isEmpty {
                ranges.append(
                    LessonUTF16Range(
                        start: rawBatchUTF16Offset + sStart,
                        end: rawBatchUTF16Offset + max(sStart, sEnd)
                    )
                )
            } else {
                let mapped = dummyNormalized.mapSpokenRangeToRaw(LessonUTF16Range(start: sStart, end: max(sStart, sEnd)))
                ranges.append(
                    LessonUTF16Range(
                        start: rawBatchUTF16Offset + mapped.start,
                        end: rawBatchUTF16Offset + mapped.end
                    )
                )
            }
        }
        return ranges
    }

    private final class SegmentPCMCollector: @unchecked Sendable {
        let engine: NeuTTSLocalEngine
        let generation: UInt64
        let taskCancelFlag: AtomicCancelFlag
        var didCancelEarly = false

        init(engine: NeuTTSLocalEngine, generation: UInt64, taskCancelFlag: AtomicCancelFlag) {
            self.engine = engine
            self.generation = generation
            self.taskCancelFlag = taskCancelFlag
        }

        func handleAudio() -> Int32 {
            if taskCancelFlag.isCancelled || engine.isGenerationCancelled(generation) {
                didCancelEarly = true
                return 0
            }
            return 1
        }
    }

    private final class DirectStreamBridgeContext: @unchecked Sendable {
        let engine: NeuTTSLocalEngine
        let generation: UInt64
        let taskCancelFlag: AtomicCancelFlag
        let fullSpokenText: String
        let spokenTextTrimmed: String
        let spokenTextSubmitted: String
        let mappingSegments: [LessonTextMappingSegment]
        let rawBatchUTF16Offset: Int
        let timeOffsetSeconds: Double
        let emitter: StreamingCrossfadeEmitter
        let emitMark: ((Int, Int, Double, Double) -> Void)?

        var didCancelEarly: Bool = false
        var mappedWordRanges: [LessonUTF16Range] = []

        init(
            engine: NeuTTSLocalEngine,
            generation: UInt64,
            taskCancelFlag: AtomicCancelFlag,
            fullSpokenText: String,
            spokenTextTrimmed: String,
            spokenTextSubmitted: String,
            mappingSegments: [LessonTextMappingSegment],
            rawBatchUTF16Offset: Int,
            timeOffsetSeconds: Double,
            emitter: StreamingCrossfadeEmitter,
            emitMark: ((Int, Int, Double, Double) -> Void)?
        ) {
            self.engine = engine
            self.generation = generation
            self.taskCancelFlag = taskCancelFlag
            self.fullSpokenText = fullSpokenText
            self.spokenTextTrimmed = spokenTextTrimmed
            self.spokenTextSubmitted = spokenTextSubmitted
            self.mappingSegments = mappingSegments
            self.rawBatchUTF16Offset = rawBatchUTF16Offset
            self.timeOffsetSeconds = timeOffsetSeconds
            self.emitter = emitter
            self.emitMark = emitMark
        }

        func shouldStop() -> Bool {
            taskCancelFlag.isCancelled || engine.isGenerationCancelled(generation)
        }

        func handleAudio(samples: UnsafePointer<Float>, count: Int) -> Int32 {
            if shouldStop() {
                didCancelEarly = true
                return 0
            }
            guard count > 0 else { return 1 }
            let clean = NeuTTSLocalEngine.sanitizeFloats(samples, count: count)
            emitter.emitDirectStreamChunk(clean)
            if shouldStop() {
                didCancelEarly = true
                return 0
            }
            return 1
        }

        func handleSources(count: Int, begins: UnsafePointer<Int>?, ends: UnsafePointer<Int>?) {
            guard count > 0, let begins, let ends else { return }
            mappedWordRanges = NeuTTSLocalEngine.mapSourcesToRaw(
                fullSpokenText: fullSpokenText,
                spokenTextTrimmed: spokenTextTrimmed,
                spokenTextSubmitted: spokenTextSubmitted,
                mappingSegments: mappingSegments,
                rawBatchUTF16Offset: rawBatchUTF16Offset,
                count: count,
                begins: begins,
                ends: ends
            )
        }

        func handleWord(index: Int, startSeconds: Double, endSeconds: Double) {
            guard !shouldStop(), let emitMark else { return }
            let startT = max(0, startSeconds + timeOffsetSeconds)
            let endT = max(startT, endSeconds + timeOffsetSeconds)
            if index >= 0 && index < mappedWordRanges.count {
                let r = mappedWordRanges[index]
                emitMark(r.start, max(0, r.end - r.start), startT, endT)
            } else {
                emitMark(rawBatchUTF16Offset, 0, startT, endT)
            }
        }
    }

    private final class BufferedChineseBridgeContext: @unchecked Sendable {
        struct RawWordTiming {
            let rawStart: Int
            let rawEnd: Int
            let startSeconds: Double
            let endSeconds: Double
        }

        let engine: NeuTTSLocalEngine
        let generation: UInt64
        let taskCancelFlag: AtomicCancelFlag
        let fullSpokenText: String
        let spokenTextTrimmed: String
        let spokenTextSubmitted: String
        let mappingSegments: [LessonTextMappingSegment]
        let rawBatchUTF16Offset: Int

        var didCancelEarly: Bool = false
        var pcmBuffer: [Float] = []
        var mappedWordRanges: [LessonUTF16Range] = []
        var collectedWords: [RawWordTiming] = []

        init(
            engine: NeuTTSLocalEngine,
            generation: UInt64,
            taskCancelFlag: AtomicCancelFlag,
            fullSpokenText: String,
            spokenTextTrimmed: String,
            spokenTextSubmitted: String,
            mappingSegments: [LessonTextMappingSegment],
            rawBatchUTF16Offset: Int
        ) {
            self.engine = engine
            self.generation = generation
            self.taskCancelFlag = taskCancelFlag
            self.fullSpokenText = fullSpokenText
            self.spokenTextTrimmed = spokenTextTrimmed
            self.spokenTextSubmitted = spokenTextSubmitted
            self.mappingSegments = mappingSegments
            self.rawBatchUTF16Offset = rawBatchUTF16Offset
        }

        func shouldStop() -> Bool {
            taskCancelFlag.isCancelled || engine.isGenerationCancelled(generation)
        }

        func handleAudio(samples: UnsafePointer<Float>, count: Int) -> Int32 {
            if shouldStop() {
                didCancelEarly = true
                return 0
            }
            guard count > 0 else { return 1 }
            pcmBuffer.reserveCapacity(pcmBuffer.count + count)
            for i in 0..<count {
                let s = samples[i]
                pcmBuffer.append(s.isFinite ? max(-1.0, min(1.0, s)) : 0.0)
            }
            if shouldStop() {
                didCancelEarly = true
                return 0
            }
            return 1
        }

        func handleSources(count: Int, begins: UnsafePointer<Int>?, ends: UnsafePointer<Int>?) {
            guard count > 0, let begins, let ends else { return }
            mappedWordRanges = NeuTTSLocalEngine.mapSourcesToRaw(
                fullSpokenText: fullSpokenText,
                spokenTextTrimmed: spokenTextTrimmed,
                spokenTextSubmitted: spokenTextSubmitted,
                mappingSegments: mappingSegments,
                rawBatchUTF16Offset: rawBatchUTF16Offset,
                count: count,
                begins: begins,
                ends: ends
            )
        }

        func handleWord(index: Int, startSeconds: Double, endSeconds: Double) {
            guard !shouldStop() else { return }
            if index >= 0 && index < mappedWordRanges.count {
                let r = mappedWordRanges[index]
                collectedWords.append(RawWordTiming(rawStart: r.start, rawEnd: r.end, startSeconds: startSeconds, endSeconds: endSeconds))
            } else {
                collectedWords.append(RawWordTiming(rawStart: rawBatchUTF16Offset, rawEnd: rawBatchUTF16Offset, startSeconds: startSeconds, endSeconds: endSeconds))
            }
        }
    }

    private nonisolated static let cCollectAudioCallback: neutts_audio_callback = { _, _, user in
        guard let user else { return 0 }
        let context = Unmanaged<SegmentPCMCollector>.fromOpaque(user).takeUnretainedValue()
        return context.handleAudio()
    }

    private nonisolated static let cDirectAudioCallback: neutts_audio_callback = { samples, count, user in
        guard let samples, let user else { return 0 }
        let context = Unmanaged<DirectStreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        return context.handleAudio(samples: samples, count: count)
    }

    private nonisolated static let cDirectSourcesCallback: neutts_sources_callback = { count, begins, ends, user in
        guard let user else { return }
        let context = Unmanaged<DirectStreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleSources(count: Int(count), begins: begins, ends: ends)
    }

    private nonisolated static let cDirectWordCallback: neutts_word_callback = { index, _, startS, endS, user in
        guard let user else { return }
        let context = Unmanaged<DirectStreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleWord(index: Int(index), startSeconds: startS, endSeconds: endS)
    }

    private nonisolated static let cBufferedAudioCallback: neutts_audio_callback = { samples, count, user in
        guard let samples, let user else { return 0 }
        let context = Unmanaged<BufferedChineseBridgeContext>.fromOpaque(user).takeUnretainedValue()
        return context.handleAudio(samples: samples, count: count)
    }

    private nonisolated static let cBufferedSourcesCallback: neutts_sources_callback = { count, begins, ends, user in
        guard let user else { return }
        let context = Unmanaged<BufferedChineseBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleSources(count: Int(count), begins: begins, ends: ends)
    }

    private nonisolated static let cBufferedWordCallback: neutts_word_callback = { index, _, startS, endS, user in
        guard let user else { return }
        let context = Unmanaged<BufferedChineseBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleWord(index: Int(index), startSeconds: startS, endSeconds: endS)
    }
    #endif
}
