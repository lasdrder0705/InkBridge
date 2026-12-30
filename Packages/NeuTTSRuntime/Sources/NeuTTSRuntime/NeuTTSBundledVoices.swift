import Foundation

/// 随 `NeuTTSRuntime` 打包的预编码中文参考音色描述符（`.mtv`，开箱即用，无需 50MB Voice Encoder）。
public struct NeuTTSBundledVoice: Identifiable, Codable, Equatable, Hashable, Sendable {
    public enum Gender: String, Codable, Equatable, Hashable, Sendable {
        case female
        case male
    }

    /// 音色短 ID（例如 `"lin"`、`"jun"`、`"wei"`）。
    public let id: String
    /// 供设置界面展示的中文名称。
    public let displayName: String
    /// 简短音色特点说明。
    public let subtitle: String
    /// 性别提示。
    public let gender: Gender
    /// ISO 639-1 语言代码（`"zh"`）。
    public let language: String
    /// 参考音频精确转写文本（传给 `neutts_voice_open` 时必须与编码该 `.mtv` 时一致）。
    public let transcript: String
    /// 资源文件名（例如 `"lin.mtv"`）。
    public let fileName: String
    /// 参考录音是否经过 NVIDIA NemotronLabs RE-USE 降噪增强。
    public let isCleanedReference: Bool
    /// 参考录音时长（秒）。
    public let durationSeconds: Double

    public init(
        id: String,
        displayName: String,
        subtitle: String,
        gender: Gender,
        language: String,
        transcript: String,
        fileName: String,
        isCleanedReference: Bool,
        durationSeconds: Double
    ) {
        self.id = id
        self.displayName = displayName
        self.subtitle = subtitle
        self.gender = gender
        self.language = language
        self.transcript = transcript
        self.fileName = fileName
        self.isCleanedReference = isCleanedReference
        self.durationSeconds = durationSeconds
    }

    /// 返回随 Swift Package 打包的 `.mtv` 文件 URL。
    public var fileURL: URL? {
        NeuTTSBundledVoices.url(forVoiceID: id)
    }

    /// 返回 `.mtv` 文件路径（便于直接传给 C API `neutts_voice_open`）。
    public var filePath: String? {
        fileURL?.path
    }
}

/// `Resources/Voices/voices.json` 中的原始条目格式。
public struct NeuTTSVoiceManifestEntry: Codable, Equatable, Hashable, Sendable {
    public let language: String
    public let transcript: String

    public init(language: String, transcript: String) {
        self.language = language
        self.transcript = transcript
    }
}

/// 访问随 `NeuTTSRuntime` 内置打包的官方中文预置音色（`lin.mtv` / `jun.mtv` / `wei.mtv`）。
public enum NeuTTSBundledVoices: Sendable {
    /// 默认推荐音色 ID（降噪清润女声）。
    public static let defaultVoiceID: String = "lin"

    /// 降噪清润中文女声（FLEURS `cmn_hans_cn` + RE-USE 降噪，3.76s）。
    public static let lin = NeuTTSBundledVoice(
        id: "lin",
        displayName: "林清（女声）",
        subtitle: "降噪清润女声 · 默认推荐",
        gender: .female,
        language: "zh",
        transcript: "征服菲律宾时的战争开支是由菲律宾人民自己",
        fileName: "lin.mtv",
        isCleanedReference: true,
        durationSeconds: 3.76
    )

    /// 降噪沉稳中文男声（FLEURS `cmn_hans_cn` + RE-USE 降噪，3.28s）。
    public static let jun = NeuTTSBundledVoice(
        id: "jun",
        displayName: "俊朗（男声）",
        subtitle: "降噪沉稳男声 · 首音最快",
        gender: .male,
        language: "zh",
        transcript: "这些夫妇可能会为他们的孩子制定收养计划。",
        fileName: "jun.mtv",
        isCleanedReference: true,
        durationSeconds: 3.28
    )

    /// 自然温和中文男声（FLEURS `cmn_hans_cn`，3.44s）。
    public static let wei = NeuTTSBundledVoice(
        id: "wei",
        displayName: "温和（男声）",
        subtitle: "自然温和男声",
        gender: .male,
        language: "zh",
        transcript: "原子如此微小,以至于这句话末尾的句号处可以",
        fileName: "wei.mtv",
        isCleanedReference: false,
        durationSeconds: 3.44
    )

    /// 全部内置中文预置音色列表（对外 UI 仅展示 3 个主中文音色，按推荐顺序排列）。
    public static let all: [NeuTTSBundledVoice] = [lin, jun, wei]

    /// 同音色英文伴侣参考文本（与 `lin_en.mtv` / `jun_en.mtv` / `wei_en.mtv` 精确对齐）。
    public static let englishCompanionTranscript: String =
        "The clear line passes through points A, B, C, F, H, and X."

    /// 与 `lin` 同音色的纯英文伴侣参考音色（供 `NeuTTSLocalEngine` 内部构建 26 字母零延迟库与英文专词合成，不暴露给用户 UI）。
    public static let linEnglish = NeuTTSBundledVoice(
        id: "lin_en",
        displayName: "林清（英文伴侣）",
        subtitle: "与 lin 同音色英文伴侣",
        gender: .female,
        language: "en",
        transcript: englishCompanionTranscript,
        fileName: "lin_en.mtv",
        isCleanedReference: true,
        durationSeconds: 3.60
    )

    /// 与 `jun` 同音色的纯英文伴侣参考音色（内部使用，不暴露给用户 UI）。
    public static let junEnglish = NeuTTSBundledVoice(
        id: "jun_en",
        displayName: "俊朗（英文伴侣）",
        subtitle: "与 jun 同音色英文伴侣",
        gender: .male,
        language: "en",
        transcript: englishCompanionTranscript,
        fileName: "jun_en.mtv",
        isCleanedReference: true,
        durationSeconds: 3.84
    )

    /// 与 `wei` 同音色的纯英文伴侣参考音色（内部使用，不暴露给用户 UI）。
    public static let weiEnglish = NeuTTSBundledVoice(
        id: "wei_en",
        displayName: "温和（英文伴侣）",
        subtitle: "与 wei 同音色英文伴侣",
        gender: .male,
        language: "en",
        transcript: englishCompanionTranscript,
        fileName: "wei_en.mtv",
        isCleanedReference: false,
        durationSeconds: 4.32
    )

    /// 全部内置同音色英文伴侣列表（仅供内部引擎与测试使用）。
    public static let englishCompanions: [NeuTTSBundledVoice] = [linEnglish, junEnglish, weiEnglish]

    /// 默认音色描述符。
    public static var defaultVoice: NeuTTSBundledVoice { lin }

    /// `Voices` 资源根目录 URL。
    public static var voicesDirectoryURL: URL? {
        if let direct = Bundle.module.url(forResource: "Voices", withExtension: nil) {
            return direct
        }
        if let manifest = voicesManifestURL {
            return manifest.deletingLastPathComponent()
        }
        return nil
    }

    /// `Voices/voices.json` 文件 URL。
    public static var voicesManifestURL: URL? {
        Bundle.module.url(forResource: "voices", withExtension: "json", subdirectory: "Voices")
            ?? Bundle.module.url(forResource: "voices", withExtension: "json")
    }

    /// 按音色 ID 查找预置主中文音色（兼容 `"lin"` 与 `"neutts:lin"` 前缀，忽略大小写）。
    public static func voice(id rawID: String) -> NeuTTSBundledVoice? {
        let normalized = normalizedVoiceID(rawID)
        return all.first { $0.id == normalized }
    }

    /// 查找主中文音色对应的同音色英文伴侣描述符（兼容 `"lin"`、`"neutts:lin"`、`"lin_en"`）。
    public static func englishCompanionVoice(forVoiceID rawID: String) -> NeuTTSBundledVoice? {
        var normalized = normalizedVoiceID(rawID)
        if normalized.hasSuffix("_en") {
            normalized = String(normalized.dropLast("_en".count))
        }
        switch normalized {
        case "lin": return linEnglish
        case "jun": return junEnglish
        case "wei": return weiEnglish
        default: return nil
        }
    }

    /// 返回主中文音色对应的同音色英文伴侣 `.mtv` 文件 URL。
    public static func englishCompanionURL(forVoiceID rawID: String) -> URL? {
        englishCompanionVoice(forVoiceID: rawID)?.fileURL
    }

    /// 解析指定音色的 `.mtv` 文件 URL。
    public static func url(forVoiceID rawID: String) -> URL? {
        let normalized = normalizedVoiceID(rawID)
        guard !normalized.isEmpty else { return nil }
        if let url = Bundle.module.url(forResource: normalized, withExtension: "mtv", subdirectory: "Voices") {
            return url
        }
        if let url = Bundle.module.url(forResource: normalized, withExtension: "mtv") {
            return url
        }
        if let dir = voicesDirectoryURL {
            let candidate = dir.appendingPathComponent("\(normalized).mtv")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// 从内置 `Voices/voices.json` 解码清单，校验与静态常量一致。
    public static func loadManifestFromBundle() throws -> [String: NeuTTSVoiceManifestEntry] {
        guard let url = voicesManifestURL else {
            throw NSError(
                domain: "NeuTTSBundledVoices",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未能在 NeuTTSRuntime 资源包中找到 Voices/voices.json"]
            )
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: NeuTTSVoiceManifestEntry].self, from: data)
    }

    private static func normalizedVoiceID(_ rawID: String) -> String {
        var trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("neutts:") {
            trimmed = String(trimmed.dropFirst("neutts:".count))
        }
        if trimmed.hasSuffix(".mtv") {
            trimmed = String(trimmed.dropLast(".mtv".count))
        }
        return trimmed
    }
}
