import Foundation

#if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
import NeuTTS
#endif

/// `NeuTTSRuntime` 底层 C 运行时的可用性与编译选项快照。
public struct NeuTTSRuntimeInfo: Equatable, Sendable {
    public let isNativeLibraryLinked: Bool
    public let libraryVersion: String?
    public let sampleRate: Int
    public let isTelemetryCompiledOut: Bool
    public let telemetryURL: String
    public let dataDirectoryPath: String?
    public let zhG2PPath: String?
    public let bundledVoiceIDs: [String]
    public let isSimulator: Bool
    public let isMacCatalyst: Bool

    public init(
        isNativeLibraryLinked: Bool,
        libraryVersion: String?,
        sampleRate: Int,
        isTelemetryCompiledOut: Bool,
        telemetryURL: String,
        dataDirectoryPath: String?,
        zhG2PPath: String?,
        bundledVoiceIDs: [String],
        isSimulator: Bool,
        isMacCatalyst: Bool
    ) {
        self.isNativeLibraryLinked = isNativeLibraryLinked
        self.libraryVersion = libraryVersion
        self.sampleRate = sampleRate
        self.isTelemetryCompiledOut = isTelemetryCompiledOut
        self.telemetryURL = telemetryURL
        self.dataDirectoryPath = dataDirectoryPath
        self.zhG2PPath = zhG2PPath
        self.bundledVoiceIDs = bundledVoiceIDs
        self.isSimulator = isSimulator
        self.isMacCatalyst = isMacCatalyst
    }

    /// 是否具备加载 GGUF 权重并运行本地合成的全部运行时前提。
    public var isReadyForModelLoading: Bool {
        isNativeLibraryLinked && dataDirectoryPath != nil && !bundledVoiceIDs.isEmpty
    }
}

/// 真实模型加载后的前端规范化诊断结果。
public struct NeuTTSNormaliseProbeResult: Equatable, Sendable {
    public let inputText: String
    public let language: String
    public let normalizedText: String
    public let supportsChinese: Bool
    public let supportsEnglish: Bool
    public let supportsJapanese: Bool

    public init(
        inputText: String,
        language: String,
        normalizedText: String,
        supportsChinese: Bool,
        supportsEnglish: Bool,
        supportsJapanese: Bool
    ) {
        self.inputText = inputText
        self.language = language
        self.normalizedText = normalizedText
        self.supportsChinese = supportsChinese
        self.supportsEnglish = supportsEnglish
        self.supportsJapanese = supportsJapanese
    }
}

/// `NeuTTSRuntime` 运行时错误。
public enum NeuTTSRuntimeError: Error, LocalizedError, Equatable, Sendable {
    case nativeLibraryUnavailable
    case missingDataDirectory
    case cAPIError(operation: String, statusCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .nativeLibraryUnavailable:
            return "当前运行环境未链接 NeuTTS 原生引擎（例如 Mac Catalyst）。"
        case .missingDataDirectory:
            return "未找到 NeuTTS 文本前端数据目录（neutts-data/zh_g2p.bin）。"
        case let .cAPIError(operation, statusCode, message):
            return "NeuTTS \(operation) 失败 (status=\(statusCode)): \(message)"
        }
    }
}

/// `NeuTTS` C API 基础可用性校验与轻量诊断入口（自动隔离 Mac Catalyst）。
public enum NeuTTSRuntimeAvailability: Sendable {
    public static let defaultSampleRate: Int = 24_000

    /// 当前目标平台是否链接了原生 `NeuTTS.xcframework`。
    public static var isAvailable: Bool {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }

    /// 检查当前运行时的版本、遥测关闭状态、`neutts-data` 定位及预置音色就绪情况。
    public static func inspect() -> NeuTTSRuntimeInfo {
        let location = NeuTTSDataBundleLocator.locate()
        let availableVoices = NeuTTSBundledVoices.all.compactMap { voice in
            voice.fileURL != nil ? voice.id : nil
        }

        #if targetEnvironment(simulator)
        let isSim = true
        #else
        let isSim = false
        #endif

        #if targetEnvironment(macCatalyst)
        let isCatalyst = true
        #else
        let isCatalyst = false
        #endif

        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        let version = neutts_version().map { String(cString: $0) }
        let telemetryURL = neutts_telemetry_url().map { String(cString: $0) } ?? ""
        let defaultOptions = neutts_options_default()
        let telemetryDisabled = (neutts_telemetry_enabled() == 0)
            && telemetryURL.isEmpty
            && (defaultOptions.telemetry == 0)
        return NeuTTSRuntimeInfo(
            isNativeLibraryLinked: true,
            libraryVersion: version,
            sampleRate: Int(NEUTTS_SAMPLE_RATE),
            isTelemetryCompiledOut: telemetryDisabled,
            telemetryURL: telemetryURL,
            dataDirectoryPath: location?.dataDirectoryPath,
            zhG2PPath: location?.zhG2PFilePath,
            bundledVoiceIDs: availableVoices,
            isSimulator: isSim,
            isMacCatalyst: isCatalyst
        )
        #else
        return NeuTTSRuntimeInfo(
            isNativeLibraryLinked: false,
            libraryVersion: nil,
            sampleRate: defaultSampleRate,
            isTelemetryCompiledOut: true,
            telemetryURL: "",
            dataDirectoryPath: location?.dataDirectoryPath,
            zhG2PPath: location?.zhG2PFilePath,
            bundledVoiceIDs: availableVoices,
            isSimulator: isSim,
            isMacCatalyst: isCatalyst
        )
        #endif
    }

    /// 无需模型权重即可执行的 C API 边界探针：验证 `neutts_normalise(nil, ...)` 正确返回 `NEUTTS_ERR_INVALID_ARG` 及线程错误文案。
    public static func probeNormaliseNullModelGuard() throws -> (statusCode: Int32, lastError: String) {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        var outText: UnsafeMutablePointer<CChar>?
        let status = neutts_normalise(nil, "三角形ABC", "zh", &outText)
        if let outText {
            neutts_string_free(outText)
        }
        let message = neutts_last_error().map { String(cString: $0) } ?? ""
        return (Int32(status.rawValue), message)
        #else
        throw NeuTTSRuntimeError.nativeLibraryUnavailable
        #endif
    }

    /// 使用本地 GGUF 权重打开模型，校验语言支持并执行真实 `neutts_normalise` 文本前端规范化，随后干净释放资源。
    public static func normaliseWithModelFiles(
        backbonePath: String,
        decoderPath: String,
        text: String,
        language: String = "zh",
        dataDirectoryPath: String? = nil
    ) throws -> NeuTTSNormaliseProbeResult {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        guard let resolvedDataDir = dataDirectoryPath ?? NeuTTSDataBundleLocator.dataDirectoryPath() else {
            throw NeuTTSRuntimeError.missingDataDirectory
        }
        var options = neutts_options_default()
        options.telemetry = 0
        options.neural_engine = Int32(NEUTTS_NEURAL_ENGINE_OFF.rawValue)

        var model: OpaquePointer?
        let openStatus: neutts_status = resolvedDataDir.withCString { cDataDir in
            options.data_dir = cDataDir
            return neutts_model_open(backbonePath, decoderPath, &options, &model)
        }
        guard openStatus == NEUTTS_OK, let openedModel = model else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw NeuTTSRuntimeError.cAPIError(
                operation: "neutts_model_open",
                statusCode: Int32(openStatus.rawValue),
                message: err
            )
        }
        defer { neutts_model_close(openedModel) }

        let supportsZH = neutts_supports_language(openedModel, "zh") != 0
        let supportsEN = neutts_supports_language(openedModel, "en") != 0
        let supportsJA = neutts_supports_language(openedModel, "ja") != 0

        var outPtr: UnsafeMutablePointer<CChar>?
        let normStatus = neutts_normalise(openedModel, text, language, &outPtr)
        guard normStatus == NEUTTS_OK, let validOut = outPtr else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw NeuTTSRuntimeError.cAPIError(
                operation: "neutts_normalise",
                statusCode: Int32(normStatus.rawValue),
                message: err
            )
        }
        defer { neutts_string_free(validOut) }

        return NeuTTSNormaliseProbeResult(
            inputText: text,
            language: language,
            normalizedText: String(cString: validOut),
            supportsChinese: supportsZH,
            supportsEnglish: supportsEN,
            supportsJapanese: supportsJA
        )
        #else
        throw NeuTTSRuntimeError.nativeLibraryUnavailable
        #endif
    }

    /// 使用本地 GGUF 权重校验某预置中文 `.mtv` 音色可无告警打开（`neutts_voice_open_ex`）。
    public static func verifyBundledVoiceWithModelFiles(
        backbonePath: String,
        decoderPath: String,
        voice: NeuTTSBundledVoice,
        dataDirectoryPath: String? = nil
    ) throws -> UInt32 {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        guard let resolvedDataDir = dataDirectoryPath ?? NeuTTSDataBundleLocator.dataDirectoryPath() else {
            throw NeuTTSRuntimeError.missingDataDirectory
        }
        guard let voicePath = voice.filePath else {
            throw NeuTTSRuntimeError.cAPIError(
                operation: "bundled_voice_lookup",
                statusCode: Int32(NEUTTS_ERR_NOT_FOUND.rawValue),
                message: "未找到预置音色文件：\(voice.fileName)"
            )
        }
        var options = neutts_options_default()
        options.telemetry = 0
        options.neural_engine = Int32(NEUTTS_NEURAL_ENGINE_OFF.rawValue)

        var model: OpaquePointer?
        let openStatus: neutts_status = resolvedDataDir.withCString { cDataDir in
            options.data_dir = cDataDir
            return neutts_model_open(backbonePath, decoderPath, &options, &model)
        }
        guard openStatus == NEUTTS_OK, let openedModel = model else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw NeuTTSRuntimeError.cAPIError(
                operation: "neutts_model_open",
                statusCode: Int32(openStatus.rawValue),
                message: err
            )
        }
        defer { neutts_model_close(openedModel) }

        var cVoice: OpaquePointer?
        var warnings: UInt32 = 0
        let voiceStatus = neutts_voice_open_ex(
            openedModel,
            voicePath,
            voice.transcript,
            voice.language,
            &cVoice,
            &warnings
        )
        guard voiceStatus == NEUTTS_OK, let openedVoice = cVoice else {
            let err = neutts_last_error().map { String(cString: $0) } ?? "unknown error"
            throw NeuTTSRuntimeError.cAPIError(
                operation: "neutts_voice_open_ex",
                statusCode: Int32(voiceStatus.rawValue),
                message: err
            )
        }
        neutts_voice_close(openedVoice)
        return warnings
        #else
        throw NeuTTSRuntimeError.nativeLibraryUnavailable
        #endif
    }
}
