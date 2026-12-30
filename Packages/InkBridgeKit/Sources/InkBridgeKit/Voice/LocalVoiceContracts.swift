import Foundation
#if canImport(NeuTTSRuntime)
import NeuTTSRuntime
#endif
#if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
import SherpaOnnxC
#endif

// MARK: - 本地语音模型标识、下载源与状态契约（Swift 6 严格并发全 Sendable）

/// 本地端侧语音模型类别（语音合成 TTS / 语音识别 ASR）。
public enum LocalVoiceModelKind: String, Codable, Hashable, Sendable, CaseIterable {
    case tts
    case asr

    public var displayName: String {
        switch self {
        case .tts: return "本地语音播报（TTS）"
        case .asr: return "本地语音识别（ASR）"
        }
    }
}

/// 墨页内置支持的本地语音模型唯一标识。
public enum LocalVoiceModelID: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// NeuTTS Mini 1 核心推理权重（Backbone + Decoder Q8_0 GGUF，约 78.54 MB，纯 CPU 即可发声）。
    case neuTTSMiniCore = "neutts-mini-1-core"
    /// NeuTTS Mini 1 可选 Apple Neural Engine CoreML 加速包（约 122 MB，与 Core 存同目录自动生效）。
    case neuTTSMiniANE = "neutts-mini-1-ane"
    /// 阿里 FunASR SenseVoice-Small int8（严格锁定 2024-07-17 官方原版，约 228.45 MiB）。
    case senseVoiceSmallInt8 = "sensevoice-small-int8-2024-07-17"

    public var id: String { rawValue }

    public var kind: LocalVoiceModelKind {
        switch self {
        case .neuTTSMiniCore, .neuTTSMiniANE:
            return .tts
        case .senseVoiceSmallInt8:
            return .asr
        }
    }

    /// 相对 `LocalVoiceModelStore.rootDirectory` 的存储子目录。
    /// `neuTTSMiniCore` 与 `neuTTSMiniANE` 共享 `TTS/neutts-mini-1`，使 CoreML 包同目录即自动生效。
    public var storageSubdirectory: String {
        switch self {
        case .neuTTSMiniCore, .neuTTSMiniANE:
            return "TTS/neutts-mini-1"
        case .senseVoiceSmallInt8:
            return "ASR/sensevoice-small-int8-2024-07-17"
        }
    }

    public var displayName: String {
        switch self {
        case .neuTTSMiniCore:
            return "NeuTTS Mini 1 核心语音包"
        case .neuTTSMiniANE:
            return "NeuTTS Mini 1 神经网络加速包"
        case .senseVoiceSmallInt8:
            return "SenseVoice-Small 抗口音语音识别"
        }
    }

    /// 是否为可选硬件加速扩展包（依赖主核心包）。
    public var isOptionalAccelerator: Bool {
        self == .neuTTSMiniANE
    }

    /// 若为加速包，返回其依赖的主核心模型标识。
    public var parentModelID: LocalVoiceModelID? {
        switch self {
        case .neuTTSMiniANE:
            return .neuTTSMiniCore
        case .neuTTSMiniCore, .senseVoiceSmallInt8:
            return nil
        }
    }
}

/// 本地语音模型下载源策略。
public enum LocalVoiceDownloadSource: Codable, Hashable, Sendable {
    /// 默认：优先官方免鉴权源或已配 HF Token 的官方源，否则走内置 SHA-256 强校验公开镜像。
    case verifiedMirror
    /// 强制直连 Hugging Face 官方仓库（NeuTTS 需用户自行在设置页填 HF Token）。
    case huggingFaceOfficial
    /// 用户自定义静态镜像根目录（须仍通过内置 SHA-256 强校验）。
    case customBaseURL(String)
    /// 从本机文件/目录离线导入（须仍通过内置 SHA-256 强校验）。
    case localImport

    private enum CodingKeys: String, CodingKey {
        case kind
        case url
    }

    private enum KindRaw: String, Codable {
        case verifiedMirror
        case huggingFaceOfficial
        case customBaseURL
        case localImport
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let kind = try? container.decode(KindRaw.self, forKey: .kind) {
            switch kind {
            case .verifiedMirror:
                self = .verifiedMirror
            case .huggingFaceOfficial:
                self = .huggingFaceOfficial
            case .customBaseURL:
                let raw = (try? container.decodeIfPresent(String.self, forKey: .url)) ?? ""
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                self = trimmed.isEmpty ? .verifiedMirror : .customBaseURL(trimmed)
            case .localImport:
                self = .localImport
            }
            return
        }
        // 兼容纯字符串形式
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            switch raw {
            case "huggingFaceOfficial": self = .huggingFaceOfficial
            case "localImport": self = .localImport
            default: self = .verifiedMirror
            }
            return
        }
        self = .verifiedMirror
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .verifiedMirror:
            try container.encode(KindRaw.verifiedMirror, forKey: .kind)
        case .huggingFaceOfficial:
            try container.encode(KindRaw.huggingFaceOfficial, forKey: .kind)
        case .customBaseURL(let url):
            try container.encode(KindRaw.customBaseURL, forKey: .kind)
            try container.encode(url.trimmingCharacters(in: .whitespacesAndNewlines), forKey: .url)
        case .localImport:
            try container.encode(KindRaw.localImport, forKey: .kind)
        }
    }

    public var displayName: String {
        switch self {
        case .verifiedMirror: return "默认校验镜像（免登录）"
        case .huggingFaceOfficial: return "Hugging Face 官方源"
        case .customBaseURL: return "自定义镜像地址"
        case .localImport: return "本地文件夹导入"
        }
    }
}

/// 单个本地模型的实时安装与下载状态。
public enum LocalVoiceModelStatus: Equatable, Hashable, Sendable {
    case notInstalled
    case downloading(progress: Double, downloadedBytes: Int64, totalBytes: Int64, currentFile: String)
    case verifying
    case installed(installedAt: Date, diskBytes: Int64)
    case failed(String)

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }

    public var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying:
            return true
        case .notInstalled, .installed, .failed:
            return false
        }
    }

    public var progressFraction: Double? {
        if case .downloading(let progress, _, _, _) = self {
            return min(max(progress, 0.0), 1.0)
        }
        return nil
    }

    public var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// 本地语音基础设施与引擎统一错误类型。
public enum LocalVoiceError: Error, Equatable, Sendable, LocalizedError {
    case modelNotInstalled(LocalVoiceModelID)
    case runtimeUnavailable(String)
    case authenticationRequired(modelID: LocalVoiceModelID, detail: String)
    case invalidSourceURL(String)
    case httpError(statusCode: Int, url: String, detail: String)
    case checksumMismatch(file: String, expected: String, actual: String)
    case fileSizeMismatch(file: String, expected: Int64, actual: Int64)
    case incompleteLocalImport(missingFiles: [String])
    case cancelled
    case synthesisFailed(String)
    case transcriptionFailed(String)
    case audioDecodeFailed(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let id):
            return "本地模型「\(id.displayName)」尚未下载，请先在设置页下载或导入。"
        case .runtimeUnavailable(let detail):
            return "当前平台本地语音运行时不可用：\(detail)"
        case .authenticationRequired(let id, let detail):
            return "下载「\(id.displayName)」需要 Hugging Face 访问令牌（Token）：\(detail)"
        case .invalidSourceURL(let raw):
            return "无效的模型下载源地址：\(raw)"
        case .httpError(let code, _, let detail):
            return detail.isEmpty
                ? "模型下载失败（HTTP \(code)）。"
                : "模型下载失败（HTTP \(code)）：\(detail)"
        case .checksumMismatch(let file, let expected, let actual):
            return "文件「\(file)」SHA-256 校验未通过（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已自动删除损坏文件。"
        case .fileSizeMismatch(let file, let expected, let actual):
            return "文件「\(file)」字节大小不匹配（期望 \(expected) B，实际 \(actual) B），已自动删除不完整文件。"
        case .incompleteLocalImport(let missing):
            return "所选目录缺少必需模型文件：\(missing.joined(separator: "、"))。"
        case .cancelled:
            return "已取消操作。"
        case .synthesisFailed(let detail):
            return "本地语音合成失败：\(detail)"
        case .transcriptionFailed(let detail):
            return "本地语音识别失败：\(detail)"
        case .audioDecodeFailed(let detail):
            return "音频解码或重采样失败：\(detail)"
        case .ioFailed(let detail):
            return "本地模型文件读写失败：\(detail)"
        }
    }
}

// MARK: - 本地神经 TTS 契约（NeuTTS Mini 1）

/// 本地神经 TTS 产出的词/字级时间戳（UTF-16 坐标与原朗读文本严格对齐）。
public struct LocalTTSWordMark: Codable, Hashable, Sendable {
    public let utf16Location: Int
    public let utf16Length: Int
    public let startSeconds: Double
    public let endSeconds: Double?

    public var utf16End: Int { utf16Location + utf16Length }
    public var utf16Range: NSRange { NSRange(location: utf16Location, length: utf16Length) }

    public init(
        utf16Location: Int,
        utf16Length: Int,
        startSeconds: Double,
        endSeconds: Double? = nil
    ) {
        self.utf16Location = max(0, utf16Location)
        self.utf16Length = max(0, utf16Length)
        let clampedStart = max(0, startSeconds)
        self.startSeconds = clampedStart
        self.endSeconds = endSeconds.map { max(clampedStart, $0) }
    }

    public init(
        utf16Range: NSRange,
        startSeconds: Double,
        endSeconds: Double? = nil
    ) {
        self.init(
            utf16Location: utf16Range.location,
            utf16Length: utf16Range.length,
            startSeconds: startSeconds,
            endSeconds: endSeconds
        )
    }
}

/// 本地神经 TTS 流式输出的 24kHz 单声道 PCM 块（同时支持 Int16 LE 与可选 Float32 样本）。
public struct LocalTTSAudioChunk: Equatable, Sendable {
    public let pcm16Data: Data
    public let float32Samples: [Float]?
    public let sampleRate: Int
    public let frameCount: Int
    public let chunkIndex: Int

    public init(
        pcm16Data: Data,
        float32Samples: [Float]? = nil,
        sampleRate: Int = 24_000,
        frameCount: Int? = nil,
        chunkIndex: Int = 0
    ) {
        self.pcm16Data = pcm16Data
        self.float32Samples = float32Samples
        self.sampleRate = max(8_000, sampleRate)
        self.frameCount = frameCount ?? (pcm16Data.count / MemoryLayout<Int16>.size)
        self.chunkIndex = chunkIndex
    }

    /// 由 NeuTTS 原始 24kHz Float32 `[-1, 1]` 样本零误差量化生成标准 Int16 LE `LocalTTSAudioChunk`。
    public static func fromFloat32(
        _ samples: [Float],
        sampleRate: Int = 24_000,
        chunkIndex: Int = 0,
        retainFloat32: Bool = false
    ) -> LocalTTSAudioChunk {
        guard !samples.isEmpty else {
            return LocalTTSAudioChunk(
                pcm16Data: Data(),
                float32Samples: retainFloat32 ? [] : nil,
                sampleRate: sampleRate,
                frameCount: 0,
                chunkIndex: chunkIndex
            )
        }
        var int16Samples = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices {
            let clamped = max(-1.0, min(1.0, samples[i]))
            let scaled = clamped * Float(Int16.max)
            int16Samples[i] = Int16(clamping: Int(scaled.rounded())).littleEndian
        }
        let data = int16Samples.withUnsafeBytes { Data($0) }
        return LocalTTSAudioChunk(
            pcm16Data: data,
            float32Samples: retainFloat32 ? samples : nil,
            sampleRate: sampleRate,
            frameCount: samples.count,
            chunkIndex: chunkIndex
        )
    }
}

/// 内置 NeuTTS 中文参考音色预设（对应随包打包的 `.mtv` 参考向量）。
public struct LocalTTSVoicePreset: Identifiable, Codable, Hashable, Sendable {
    public static let defaultVoiceID = "neutts:lin"

    public let id: String
    public let voiceKey: String
    public let title: String
    public let subtitle: String
    public let language: String
    public let gender: String

    public init(
        id: String,
        voiceKey: String,
        title: String,
        subtitle: String,
        language: String = "zh",
        gender: String
    ) {
        self.id = id
        self.voiceKey = voiceKey
        self.title = title
        self.subtitle = subtitle
        self.language = language
        self.gender = gender
    }

    public static let builtInPresets: [LocalTTSVoicePreset] = [
        LocalTTSVoicePreset(
            id: "neutts:lin",
            voiceKey: "lin",
            title: "NeuTTS · 林老师（女声）",
            subtitle: "默认推荐 · 清晰自然普通话",
            language: "zh",
            gender: "female"
        ),
        LocalTTSVoicePreset(
            id: "neutts:jun",
            voiceKey: "jun",
            title: "NeuTTS · 俊老师（男声）",
            subtitle: "沉稳清晰讲解男声",
            language: "zh",
            gender: "male"
        ),
        LocalTTSVoicePreset(
            id: "neutts:wei",
            voiceKey: "wei",
            title: "NeuTTS · 伟老师（男声）",
            subtitle: "温和亲切普通话男声",
            language: "zh",
            gender: "male"
        )
    ]

    public static func preset(id rawID: String?) -> LocalTTSVoicePreset? {
        guard let trimmed = rawID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return builtInPresets.first {
            $0.id.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.voiceKey.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }
}

/// 冻结的本地神经 TTS 引擎抽象协议（供 `tts-engine-builder` 实现、`app-integrator` 接入、单测无权重 Mock）。
public protocol LocalNeuralTTSEngineProtocol: AnyObject, Sendable {
    /// 当前运行环境与权重是否均已就绪可供合成。
    var isAvailable: Bool { get async }

    /// 预加载模型与参考音色（或在用户开口说话时唤醒 ANE 以压低首音延迟）。
    func prepare() async throws

    /// 主动释放底层原生模型与音色句柄（内存警告或长时闲置时调用）。
    func unload() async

    /// 流式合成：实时回调 24kHz 单声道 PCM 音频块与 UTF-16 词标，支持随时 `cancelCurrentSynthesis()` 中断。
    func synthesizeStream(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double,
        onWordMark: (@Sendable (LocalTTSWordMark) -> Void)?,
        onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
    ) async throws

    /// 完整合成一整句 24kHz 单声道 Int16 PCM 及全量词标（供 AI 讲题同步落笔与音色试听使用）。
    func synthesizeCompletePCM24k(
        text: String,
        voiceID: String?,
        language: String,
        speechRate: Double
    ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int)

    /// 立即中断当前在途推理（无锁/原子置位，供 Barge-In 与 `stop()` 毫秒级响应）。
    func cancelCurrentSynthesis()
}

public extension LocalNeuralTTSEngineProtocol {
    func synthesizeStream(
        text: String,
        voiceID: String? = nil,
        language: String = "zh",
        speechRate: Double = 1.0,
        onWordMark: (@Sendable (LocalTTSWordMark) -> Void)? = nil,
        onPCM24kChunk: @escaping @Sendable (LocalTTSAudioChunk) -> Void
    ) async throws {
        try await synthesizeStream(
            text: text,
            voiceID: voiceID,
            language: language,
            speechRate: speechRate,
            onWordMark: onWordMark,
            onPCM24kChunk: onPCM24kChunk
        )
    }

    func synthesizeCompletePCM24k(
        text: String,
        voiceID: String? = nil,
        language: String = "zh",
        speechRate: Double = 1.0
    ) async throws -> (pcm16: Data, wordMarks: [LocalTTSWordMark], sampleRate: Int) {
        try await synthesizeCompletePCM24k(
            text: text,
            voiceID: voiceID,
            language: language,
            speechRate: speechRate
        )
    }
}

// MARK: - 本地抗口音 ASR 契约（SenseVoice-Small + Silero VAD）

/// 本地 ASR 识别语言模式（直接映射到 SenseVoice `language` 参数）。
public enum LocalASRLanguageMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// 自动识别语种（推荐默认：原生支持中/英/粤/日/韩混说与带口音普通话）。
    case auto = "auto"
    /// 优先中文普通话（含常见中英字母混说）。
    case zh = "zh"
    /// 英语。
    case en = "en"
    /// 粤语。
    case yue = "yue"
    /// 日语。
    case ja = "ja"
    /// 韩语。
    case ko = "ko"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动（中英粤混说）"
        case .zh: return "中文普通话"
        case .en: return "英语"
        case .yue: return "粤语"
        case .ja: return "日语"
        case .ko: return "韩语"
        }
    }

    public var shortDisplayName: String {
        switch self {
        case .auto: return "自动"
        case .zh: return "中文"
        case .en: return "英文"
        case .yue: return "粤语"
        case .ja: return "日语"
        case .ko: return "韩语"
        }
    }
}

/// 单个识别词/字的时间戳（用于课堂录音转写点击跳播与实时字幕对齐）。
public struct LocalASRTokenTimestamp: Codable, Hashable, Sendable {
    public let text: String
    public let startSeconds: Double
    public let durationSeconds: Double

    public init(text: String, startSeconds: Double, durationSeconds: Double) {
        self.text = text
        self.startSeconds = max(0, startSeconds)
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// 单段 16kHz Float32 PCM 语音识别结果。
public struct LocalASRResult: Codable, Equatable, Sendable {
    /// 经 ITN 与数学/字母后处理后的最终文本。
    public let text: String
    /// 后处理前的原始模型识别文本（便于单测与调试对比）。
    public let rawText: String
    public let detectedLanguage: String?
    public let tokens: [LocalASRTokenTimestamp]
    public let durationSeconds: Double

    public init(
        text: String,
        rawText: String? = nil,
        detectedLanguage: String? = nil,
        tokens: [LocalASRTokenTimestamp] = [],
        durationSeconds: Double = 0
    ) {
        self.text = text
        self.rawText = rawText ?? text
        self.detectedLanguage = detectedLanguage
        self.tokens = tokens
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// 完整录音文件离线分片识别结果（直接适配 `Transcript` 词级时间戳）。
public struct LocalASRFileResult: Codable, Equatable, Sendable {
    public let text: String
    public let detectedLanguage: String?
    public let tokens: [LocalASRTokenTimestamp]
    public let audioDurationSeconds: Double

    public init(
        text: String,
        detectedLanguage: String? = nil,
        tokens: [LocalASRTokenTimestamp],
        audioDurationSeconds: Double
    ) {
        self.text = text
        self.detectedLanguage = detectedLanguage
        self.tokens = tokens
        self.audioDurationSeconds = max(0, audioDurationSeconds)
    }
}

/// 冻结的本地端侧抗口音 ASR 引擎抽象协议（供 `asr-engine-builder` 实现、`app-integrator` 接入、单测无权重 Mock）。
public protocol LocalASREngineProtocol: AnyObject, Sendable {
    /// 当前运行环境与 SenseVoice 权重是否均已就绪。
    var isAvailable: Bool { get async }

    /// 懒加载 ONNX 识别器与内置 Silero VAD。
    func prepare() async throws

    /// 释放底层 ONNX 句柄回收内存（进后台或长时闲置时调用）。
    func unload() async

    /// 识别一段 16kHz 单声道 Float32 `[-1, 1]` PCM 音频（供实时语音与讲题低延迟伪流式 / 句末终识调用）。
    func transcribePCM16k(
        _ samples: [Float],
        language: LocalASRLanguageMode,
        contextHints: [String]
    ) async throws -> LocalASRResult

    /// 流式解码任意音频文件（`.m4a` / `.aac` / `.wav` 等），经 Silero VAD 分段识别并输出词级时间戳与实时进度。
    func transcribeAudioFile(
        at url: URL,
        language: LocalASRLanguageMode,
        contextHints: [String],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> LocalASRFileResult
}

public extension LocalASREngineProtocol {
    func transcribePCM16k(
        _ samples: [Float],
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = []
    ) async throws -> LocalASRResult {
        try await transcribePCM16k(samples, language: language, contextHints: contextHints)
    }

    func transcribeAudioFile(
        at url: URL,
        language: LocalASRLanguageMode = .auto,
        contextHints: [String] = [],
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> LocalASRFileResult {
        try await transcribeAudioFile(at: url, language: language, contextHints: contextHints, progress: progress)
    }
}

// MARK: - 随包内置语音资源定位与平台运行时能力探测

/// 定位随 `InkBridgeKit` 打包的离线语音基础资源（Silero VAD 等）。
public enum LocalVoiceBundledResources {
    public static let sileroVADFilename = "silero_vad.int8.onnx"
    public static let sileroVADExpectedBytes: Int64 = 212_860
    public static let sileroVADExpectedSHA256 = "c36d490aff5ab924ca6c7aeec4d8f6bd3d22db6fa17611b9c5b17eae58ac3a20"

    /// 返回随 `InkBridgeKit` 内置打包的 `silero_vad.int8.onnx` 绝对路径（零下载立即可用）。
    public static func sileroVADModelURL() -> URL? {
        if let direct = Bundle.module.url(
            forResource: "silero_vad.int8",
            withExtension: "onnx",
            subdirectory: "Voice"
        ) {
            return direct
        }
        if let fallback = Bundle.module.resourceURL?
            .appendingPathComponent("Voice", isDirectory: true)
            .appendingPathComponent(sileroVADFilename),
           FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        return nil
    }
}

/// 运行时原生依赖编译期可用性探测（隔离 Mac Catalyst 无原生切片场景）。
public enum LocalVoiceRuntimeSupport {
    /// `NeuTTS` 原生 C 运行时是否在当前构建目标可用
    /// （iOS 真机 / iOS Simulator / macOS 为 `true`；Mac Catalyst 为 `false`）。
    public static var isNeuTTSAvailable: Bool {
        #if canImport(NeuTTSRuntime)
        return NeuTTSRuntimeAvailability.isAvailable
        #else
        return false
        #endif
    }

    /// 返回当前链接的 `NeuTTS` 原生版本号（不可用平台返回 `nil`）。
    public static var neuTTSVersion: String? {
        #if canImport(NeuTTSRuntime)
        return NeuTTSRuntimeAvailability.inspect().libraryVersion
        #else
        return nil
        #endif
    }

    /// `sherpa-onnx` C API 模块（`SherpaOnnxC`，含内置静态 ONNX Runtime）是否在当前构建目标可用
    /// （iOS 真机 / iOS Simulator / macOS 为 `true`；Mac Catalyst 为 `false`）。
    public static var isSherpaOnnxAvailable: Bool {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }

    /// 返回当前链接的 `sherpa-onnx` 原生版本号（不可用平台返回 `nil`）。
    public static var sherpaOnnxVersion: String? {
        #if canImport(SherpaOnnxC) && !targetEnvironment(macCatalyst)
        guard let cStr = SherpaOnnxGetVersionStr() else { return nil }
        return String(cString: cStr)
        #else
        return nil
        #endif
    }

    /// 当前目标是否为 Mac Catalyst。
    public static var isMacCatalyst: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }
}
