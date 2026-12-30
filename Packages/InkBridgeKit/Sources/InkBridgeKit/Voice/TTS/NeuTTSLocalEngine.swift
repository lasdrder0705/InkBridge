import Foundation
#if canImport(NeuTTSRuntime)
import NeuTTSRuntime
#endif
#if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
import NeuTTS
#endif

// MARK: - NeuTTS Mini 1 本地端侧神经语音合成引擎（Swift 6 严格并发 + 流式 24kHz PCM + 精确词标 + 毫秒打断）

/// 基于 `neuphonic/neutts` v2.1.0 原生 C 运行时（`NeuTTS.xcframework`）的离线端侧神经 TTS 引擎。
///
/// 工程保障：
/// - 全部原生 `neutts_model*` / `neutts_voice*` 句柄严格由专用高优串行 `DispatchQueue` 独占访问，
///   彻底遵循 `neutts.h` 单模型串行调用约束，释放时严格先 `neutts_voice_close` 再 `neutts_model_close`；
/// - 强制 `options.telemetry = 0` 零遥测；`#if targetEnvironment(simulator)` 强制 `NEUTTS_NEURAL_ENGINE_OFF`
///   规避 Apple Silicon Simulator 上 CoreML ANE 异常；真机与 macOS 遵循 `enableNeuTTSANEAcceleration`；
/// - 通过无锁/轻量锁原子取消代际令牌，使 `cancelCurrentSynthesis()` 在毫秒内令 C 回调返回 `0` 瞬间终止推理；
/// - 超过 380 字长文本自动按句/子句界限二次分批，规避引擎单次 600 无空格字符限制，并自动拼接连续词标时间偏移；
/// - `speechRate` 倍速播放由下游 `AVAudioUnitTimePitch` / `AVAudioPlayer.rate` 统一完成，本引擎始终输出
///   1.0x 原速 24kHz 单声道 PCM 与未变速 1.0x 媒体秒词标，确保倍速与边说边画不重复换算。
public final class NeuTTSLocalEngine: LocalNeuralTTSEngineProtocol, @unchecked Sendable {

    /// 全局共享单例（供实时语音、AI 讲题与音色试听共用，避免重复加载 ~80 MB 权重）。
    public static let shared = NeuTTSLocalEngine()

    public static let outputSampleRate: Int = 24_000
    /// 单次喂入引擎的最大安全字符数（留出足够余量，远低于 `neutts.cpp` 的 600 无空格字符硬上限）。
    public static let maxBatchCharacters: Int = 360

    // MARK: - 依赖与配置覆盖（支持测试注入自定义模型目录，无须依赖 @MainActor 单例）

    private let injectedModelStore: LocalVoiceModelStore?
    private let injectedSettingsStore: UnifiedAIServiceStore?
    private let overrideModelDirectoryURL: URL?
    private let overrideANEAcceleration: Bool?
    private let overrideMathNormalization: Bool?
    private let overrideDefaultVoiceID: String?

    /// 专用高优串行队列：独占管理全部 `neutts_model*` / `neutts_voice*` 原生指针与推理调用。
    private let engineQueue = DispatchQueue(
        label: "com.inkbridge.tts.neutts.serial",
        qos: .userInitiated
    )

    /// 跨线程原子状态锁（仅保护极短的取消代际与活跃状态，绝不在持有锁时执行推理或等待队列）。
    private let controlLock = NSLock()
    private var cancelGeneration: UInt64 = 0
    private var activeSynthesisCount: Int = 0
    private var pendingUnloadOnMemoryWarning: Bool = false

    // 以下原生指针状态仅允许在 `engineQueue` 内读写
    #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
    private var modelPointer: OpaquePointer?
    private var cachedVoicePointers: [String: OpaquePointer] = [:]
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
        // deinit 时外部不再持有引用，直接安全关闭全部原生句柄（先 voice 后 model）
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
        let voiceID = cfg.defaultVoiceID
        try await runOnEngineQueue { [self] in
            let model = try self.ensureModelLoadedOnQueue(directory: dir, enableANE: cfg.enableANE)
            _ = try self.ensureVoiceLoadedOnQueue(model: model, requestedVoiceID: voiceID)
            _ = neutts_model_prepare(model)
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

    /// 响应系统内存警告：空闲时立即卸载底层模型与音色；正在合成时标记推迟到本句结束立刻释放。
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

    /// 同步诊断接口：调用原生 `neutts_normalise` 检查文本在真实中文前端中的拼音规范化结果。
    /// 若尚未加载模型，则自动按配置目录懒加载并在串行队列内安全执行。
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
        // 严禁跨语种硬读（规避 NeuTTS Issue #143）：内置中文音色始终使用 language="zh"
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
                let voice = try self.ensureVoiceLoadedOnQueue(model: model, requestedVoiceID: effectiveVoiceID)

                var globalChunkIndex = 0
                var cumulativeSamples: Int = 0

                for batch in batches {
                    if self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                        throw LocalVoiceError.cancelled
                    }

                    let normalizedBatch: NormalizedLessonSpeech
                    if cfg.enableMathNormalization && effectiveLanguage == "zh" {
                        normalizedBatch = NeuTTSMathSpeechNormalizer.normalizeForLesson(
                            batch.rawSlice,
                            target: .neuTTSChinese
                        )
                    } else {
                        normalizedBatch = NormalizedLessonSpeech(
                            rawText: batch.rawSlice,
                            spokenText: batch.rawSlice,
                            segments: []
                        )
                    }

                    let spokenForModel = normalizedBatch.spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !spokenForModel.isEmpty else { continue }

                    let bridge = StreamBridgeContext(
                        engine: self,
                        generation: myGeneration,
                        taskCancelFlag: taskCancelledFlag,
                        normalizedBatch: normalizedBatch,
                        spokenTextSubmitted: spokenForModel,
                        rawBatchUTF16Offset: batch.rawUTF16Offset,
                        timeOffsetSeconds: Double(cumulativeSamples) / Double(Self.outputSampleRate),
                        startingChunkIndex: globalChunkIndex,
                        onWordMark: onWordMark,
                        onPCM24kChunk: onPCM24kChunk
                    )

                    var streamOpts = neutts_stream_options_default()
                    streamOpts.sentences = 1

                    let status: neutts_status = spokenForModel.withCString { cText in
                        effectiveLanguage.withCString { cLang in
                            let userPtr = Unmanaged.passUnretained(bridge).toOpaque()
                            return neutts_synthesize_stream_ex(
                                model,
                                voice,
                                cText,
                                cLang,
                                0,
                                &streamOpts,
                                Self.cOnAudioCallback,
                                onWordMark != nil ? Self.cOnSourcesCallback : nil,
                                onWordMark != nil ? Self.cOnWordCallback : nil,
                                userPtr,
                                nil
                            )
                        }
                    }

                    globalChunkIndex = bridge.nextChunkIndex
                    cumulativeSamples += bridge.emittedSamples

                    if bridge.didCancelEarly || self.isGenerationCancelled(myGeneration) || taskCancelledFlag.isCancelled {
                        throw LocalVoiceError.cancelled
                    }

                    if status != NEUTTS_OK {
                        let msg = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
                        // 若整段无可朗读内容（如纯标点碎片）跳过本批，不中断整句
                        if status == NEUTTS_ERR_INVALID_ARG && msg.lowercased().contains("nothing to say") {
                            continue
                        }
                        throw LocalVoiceError.synthesisFailed("\(msg) (status=\(status.rawValue))")
                    }
                }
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
            // 优先在 [cursor + limit/2, targetEnd] 内找强句末标点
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
                // 硬切时退到非 ASCII 字母/数字边界，绝不截断 `ABC` / `f(x)` / `12.5`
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
        // 预置中文音色（lin/jun/wei）严禁传 "en" 跨语种硬读（NeuTTS Issue #143 会引发开头幻觉与截断）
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

        // 目录或 ANE 配置变更时先安全释放旧句柄（先 voice 后 model）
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

    // MARK: - 静态 nonisolated C 回调桥接（Swift 6 严防 @MainActor 隔离断言闪退）

    private final class AtomicCancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private final class StreamBridgeContext: @unchecked Sendable {
        let engine: NeuTTSLocalEngine
        let generation: UInt64
        let taskCancelFlag: AtomicCancelFlag
        let normalizedBatch: NormalizedLessonSpeech
        let spokenTextSubmitted: String
        let spokenUTF8ByteCount: Int
        let rawBatchUTF16Offset: Int
        let timeOffsetSeconds: Double
        let onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?
        let onPCM24kChunk: @Sendable (LocalTTSAudioChunk) -> Void

        var nextChunkIndex: Int
        var emittedSamples: Int = 0
        var didCancelEarly: Bool = false
        var mappedWordRanges: [LessonUTF16Range] = []

        init(
            engine: NeuTTSLocalEngine,
            generation: UInt64,
            taskCancelFlag: AtomicCancelFlag,
            normalizedBatch: NormalizedLessonSpeech,
            spokenTextSubmitted: String,
            rawBatchUTF16Offset: Int,
            timeOffsetSeconds: Double,
            startingChunkIndex: Int,
            onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
            onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
        ) {
            self.engine = engine
            self.generation = generation
            self.taskCancelFlag = taskCancelFlag
            self.normalizedBatch = normalizedBatch
            self.spokenTextSubmitted = spokenTextSubmitted
            self.spokenUTF8ByteCount = spokenTextSubmitted.utf8.count
            self.rawBatchUTF16Offset = rawBatchUTF16Offset
            self.timeOffsetSeconds = timeOffsetSeconds
            self.nextChunkIndex = startingChunkIndex
            self.onWordMark = onWordMark
            self.onPCM24kChunk = onPCM24kChunk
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

            var cleanFloats = [Float](repeating: 0, count: count)
            for idx in 0..<count {
                let s = samples[idx]
                cleanFloats[idx] = s.isFinite ? max(-1.0, min(1.0, s)) : 0.0
            }
            let chunk = LocalTTSAudioChunk.fromFloat32(
                cleanFloats,
                sampleRate: NeuTTSLocalEngine.outputSampleRate,
                chunkIndex: nextChunkIndex,
                retainFloat32: false
            )
            nextChunkIndex += 1
            emittedSamples += count
            if !chunk.pcm16Data.isEmpty {
                onPCM24kChunk(chunk)
            }
            if shouldStop() {
                didCancelEarly = true
                return 0
            }
            return 1
        }

        func handleSources(count: Int, begins: UnsafePointer<Int>?, ends: UnsafePointer<Int>?) {
            guard count > 0, let begins, let ends else { return }
            let utf8View = spokenTextSubmitted.utf8
            let utf16View = spokenTextSubmitted.utf16

            // 若 spokenTextSubmitted 是 normalizedBatch.spokenText 去除前导空白后的子串，计算前导 UTF-16 偏移
            let leadingTrimUTF16: Int = {
                guard let range = normalizedBatch.spokenText.range(of: spokenTextSubmitted) else { return 0 }
                return normalizedBatch.spokenText.utf16.distance(
                    from: normalizedBatch.spokenText.startIndex,
                    to: range.lowerBound
                )
            }()

            var ranges: [LessonUTF16Range] = []
            ranges.reserveCapacity(count)

            for i in 0..<count {
                let bByte = min(max(0, begins[i]), spokenUTF8ByteCount)
                let eByte = min(max(bByte, ends[i]), spokenUTF8ByteCount)
                let startIdx = utf8View.index(utf8View.startIndex, offsetBy: bByte)
                let endIdx = utf8View.index(utf8View.startIndex, offsetBy: eByte)
                let sUTF16Start = utf16View.distance(from: utf16View.startIndex, to: startIdx) + leadingTrimUTF16
                let sUTF16End = utf16View.distance(from: utf16View.startIndex, to: endIdx) + leadingTrimUTF16

                let rawRange: LessonUTF16Range
                if normalizedBatch.segments.isEmpty {
                    rawRange = LessonUTF16Range(
                        start: rawBatchUTF16Offset + sUTF16Start,
                        end: rawBatchUTF16Offset + max(sUTF16Start, sUTF16End)
                    )
                } else {
                    let mapped = normalizedBatch.mapSpokenRangeToRaw(
                        LessonUTF16Range(start: sUTF16Start, end: max(sUTF16Start, sUTF16End))
                    )
                    rawRange = LessonUTF16Range(
                        start: rawBatchUTF16Offset + mapped.start,
                        end: rawBatchUTF16Offset + mapped.end
                    )
                }
                ranges.append(rawRange)
            }
            mappedWordRanges = ranges
        }

        func handleWord(index: Int, startSeconds: Double, endSeconds: Double) {
            guard !shouldStop(), let onWordMark else { return }
            let startT = max(0, startSeconds + timeOffsetSeconds)
            let endT = max(startT, endSeconds + timeOffsetSeconds)
            if index >= 0 && index < mappedWordRanges.count {
                let r = mappedWordRanges[index]
                onWordMark(
                    LocalTTSWordMark(
                        utf16Location: r.start,
                        utf16Length: max(0, r.end - r.start),
                        startSeconds: startT,
                        endSeconds: endT
                    )
                )
            } else {
                onWordMark(
                    LocalTTSWordMark(
                        utf16Location: rawBatchUTF16Offset,
                        utf16Length: 0,
                        startSeconds: startT,
                        endSeconds: endT
                    )
                )
            }
        }
    }

    private nonisolated static let cOnAudioCallback: neutts_audio_callback = { samples, count, user in
        guard let samples, let user else { return 0 }
        let context = Unmanaged<StreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        return context.handleAudio(samples: samples, count: count)
    }

    private nonisolated static let cOnSourcesCallback: neutts_sources_callback = { count, begins, ends, user in
        guard let user else { return }
        let context = Unmanaged<StreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleSources(count: Int(count), begins: begins, ends: ends)
    }

    private nonisolated static let cOnWordCallback: neutts_word_callback = { index, _, startS, endS, user in
        guard let user else { return }
        let context = Unmanaged<StreamBridgeContext>.fromOpaque(user).takeUnretainedValue()
        context.handleWord(index: Int(index), startSeconds: startS, endSeconds: endS)
    }
    #endif
}
